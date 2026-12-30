import Foundation
#if canImport(SwiptermKit)
import SwiptermKernel
import SwiptermKit
#endif

/// The engine under the App's built-in Linux: SwiptermKit, which runs a real
/// Linux kernel (its own `swipterm` architecture, compiled into the App and run
/// natively) with the guest's user space on an emulated AArch64 CPU. The root
/// filesystem is an ext4 disk image built from Alpine's mini root filesystem.
///
/// Callers are plain threads (Go's, or detached work), so every entry point
/// blocks; the async SwiptermKit calls are bridged here.
enum LedgerLinuxEngine {
    struct RunResult {
        var exitCode: Int32 = 0
        var timedOut = false
        var cancelled = false
        var truncated = false
        var outputBytes: Int64 = 0
        var output = ""
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    #if canImport(SwiptermKit)
    static var jitEnabled: Bool { LinuxRuntime.isJITEnabled }
    #endif

    static var jitEnabledDescription: String {
        #if canImport(SwiptermKit)
        return jitEnabled ? "on" : "off"
        #else
        return "n/a"
        #endif
    }

    static var available: Bool {
        #if canImport(SwiptermKit)
        return true
        #else
        return false
        #endif
    }

    /// Runs `body` on a fresh task and waits for it. Never call it on the main thread.
    static func blocking<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do { box.value = .success(try await body()) } catch { box.value = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.value!.get()
    }

    private final class ResultBox<T>: @unchecked Sendable {
        var value: Result<T, Error>?
    }

    #if canImport(SwiptermKit)
    // MARK: Root image

    static func isInstalled(root: URL) -> Bool { LinuxRootImage.isInstalled(at: root) }

    /// Builds the disk image at `root` from a root filesystem archive.
    static func buildRoot(at root: URL, from archive: URL, files: [String: Data]) throws {
        try blocking {
            let builder = try LinuxRootImageBuilder(root: root)
            try await builder.add(.archive(at: archive), progress: { _ in })
            for (path, contents) in files.sorted(by: { $0.key < $1.key }) {
                try builder.write(contents, to: path)
            }
            try await builder.finish()
        }
    }

    // MARK: Machine

    private static let state = State()

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var runtime: LinuxRuntime?
        var halted = false
        var running: Running?
        var terminals: [Int32: Terminal] = [:]
        var nextTerminal: Int32 = 1
        /// The host folder at /workspace, kept mounted between runs.
        var mountedWorkspace: String?
    }

    /// Whether the machine has booted and has not halted.
    static var running: Bool { state.lock.withLock { state.runtime != nil && !state.halted } }

    /// Boots the machine with `home`, a host folder, mounted at /root.
    static func boot(root: URL, home: URL) throws {
        if state.lock.withLock({ state.runtime != nil }) { throw Failure(message: "already booted") }
        // JIT needs executable memory, which only a sideloaded build attached
        // to a debugger (or the simulator) gets on iOS, and a MAP_JIT region
        // on a Mac (com.apple.security.cs.allow-jit, project.yml); off unless
        // asked for.
        if ProcessInfo.processInfo.environment["LEDGER_LINUX_JIT"] == "1" {
            do {
                if !LinuxRuntime.isJITPrepared { try blocking { try await LinuxRuntime.prepareJIT { _ in } } }
                LinuxRuntime.isJITEnabled = true
            } catch {
                LinuxRuntime.isJITEnabled = false
            }
        } else {
            LinuxRuntime.isJITEnabled = false
        }
        let configuration = LinuxRuntime.Configuration(
            root: root,
            initMode: .managed,
            kernel: .native(.swipterm),
            hostname: "ledger",
            blocksDevicePairing: true,
            haltHandler: { _ in state.lock.withLock { state.halted = true } }
        )
        let runtime = try blocking {
            let runtime = try await LinuxRuntime.boot(configuration) { _ in }
            try await runtime.mount(home, at: "/root", readOnly: false)
            return runtime
        }
        state.lock.withLock { state.runtime = runtime }
    }

    private static func currentRuntime() throws -> LinuxRuntime {
        guard let runtime = state.lock.withLock({ state.halted ? nil : state.runtime }) else {
            throw Failure(message: "the machine is not running")
        }
        return runtime
    }

    static let environment = [
        "PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
        "HOME": "/root",
        "TERM": "dumb",
        "LANG": "C.UTF-8",
    ]

    // MARK: Runs

    /// The run in progress, for cancel().
    private final class Running: @unchecked Sendable {
        let lock = NSLock()
        var cancelled = false
        var onCancel: (() -> Void)?

        func cancel() {
            let action = lock.withLock { () -> (() -> Void)? in
                cancelled = true
                return onCancel
            }
            action?()
        }
    }

    /// What a run printed: the first and the last `limit / 2` bytes.
    private final class Capture: @unchecked Sendable {
        let lock = NSLock()
        let headLimit: Int
        let tailLimit: Int
        var head = Data()
        var tail = Data()
        var total: Int64 = 0

        init(limit: Int) {
            headLimit = max(limit / 2, 0)
            tailLimit = max(limit - headLimit, 0)
        }

        func append(_ data: Data) {
            lock.withLock {
                total += Int64(data.count)
                var rest = data[...]
                if head.count < headLimit {
                    let take = rest.prefix(headLimit - head.count)
                    head.append(contentsOf: take)
                    rest = rest.dropFirst(take.count)
                }
                guard !rest.isEmpty, tailLimit > 0 else { return }
                tail.append(contentsOf: rest)
                if tail.count > tailLimit { tail.removeFirst(tail.count - tailLimit) }
            }
        }
    }

    /// The command's stdout and stderr go through a pipe to `cat`, so the
    /// command sees a pipe, not a terminal, as it did on the old engine; only
    /// `cat` writes to the pseudo-terminal the output is read from. The
    /// wrapper leads its own session (SwiptermKit gives a process on a
    /// terminal one), and records its id so a timeout or cancel can kill the
    /// whole group. `stty -onlcr` keeps the terminal from turning each newline
    /// into CR LF, so what comes back is byte for byte what was printed.
    private static let wrapper = #"stty -onlcr </dev/tty 2>/dev/null; echo $$ > "$2"; trap 'rm -f "$2"' EXIT; set -o pipefail; /bin/sh -c "$1" </dev/null 2>&1 | cat"#

    static func run(workspace: String, command: String, timeoutMilliseconds: Int, maxOutput: Int) throws -> RunResult {
        let runtime = try currentRuntime()
        let running = Running()
        state.lock.withLock { state.running = running }
        defer { state.lock.withLock { state.running = nil } }
        return try blocking {
            try await run(runtime, running: running, workspace: workspace, command: command,
                          timeout: timeoutMilliseconds, maxOutput: maxOutput)
        }
    }

    static func cancel() {
        let running = state.lock.withLock { state.running }
        running?.cancel()
    }

    private enum Ending: Sendable {
        case exited(ProcessTermination)
        case timedOut
        case cancelled
    }

    private static func run(_ runtime: LinuxRuntime, running: Running, workspace: String?, command: String,
                            timeout: Int, maxOutput: Int) async throws -> RunResult {
        if let workspace {
            let resolved = URL(fileURLWithPath: workspace).resolvingSymlinksInPath()
            if state.lock.withLock({ state.mountedWorkspace }) != resolved.path {
                if state.lock.withLock({ state.mountedWorkspace }) != nil { try? await runtime.unmount(at: "/workspace") }
                state.lock.withLock { state.mountedWorkspace = nil }
                try await runtime.mount(resolved, at: "/workspace", readOnly: false)
                state.lock.withLock { state.mountedWorkspace = resolved.path }
            }
        }
        let pidFile = "/tmp/.ledger-run-\(UUID().uuidString).pid"
        let terminal = try await runtime.makeTerminal(size: TerminalSize(columns: 200, rows: 50))
        let capture = Capture(limit: maxOutput)
        let reader = Task.detached {
            for await chunk in terminal.output { capture.append(chunk) }
        }
        let process: LinuxProcess
        do {
            process = try await runtime.spawn(LinuxProcess.Configuration(
                executablePath: "/bin/sh",
                arguments: ["-c", wrapper, "sh", command, pidFile],
                environment: environment,
                workingDirectory: workspace == nil ? "/" : "/workspace",
                standardInput: .null,
                standardOutput: .terminal(terminal),
                standardError: .terminal(terminal)
            ))
        } catch {
            terminal.close()
            reader.cancel()
            throw error
        }

        let (endings, continuation) = AsyncStream<Ending>.makeStream()
        let waiter = Task.detached { continuation.yield(.exited(await process.termination)) }
        let timer = Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(max(timeout, 1)) * 1_000_000)
            if !Task.isCancelled { continuation.yield(.timedOut) }
        }
        let alreadyCancelled = running.lock.withLock { () -> Bool in
            running.onCancel = { continuation.yield(.cancelled) }
            return running.cancelled
        }
        if alreadyCancelled { continuation.yield(.cancelled) }

        var result = RunResult()
        var termination: ProcessTermination?
        var iterator = endings.makeAsyncIterator()
        switch await iterator.next() {
        case .exited(let value)?:
            termination = value
        case .timedOut?:
            result.timedOut = true
        case .cancelled?:
            result.cancelled = true
        case nil:
            break
        }
        timer.cancel()
        if termination == nil {
            await killGroup(runtime, pidFile: pidFile)
            try? process.send(.kill)
            termination = await process.termination
            await removeFile(runtime, pidFile)
        }
        _ = waiter
        // `cat` has exited with the wrapper, so what is left to read is
        // already in the terminal; give the reader a moment for it.
        await firstOf({ await reader.value }, { try? await Task.sleep(nanoseconds: 500_000_000) })
        terminal.close()
        reader.cancel()

        switch termination {
        case .exited(let code)?:
            result.exitCode = (result.timedOut || result.cancelled) ? 137 : code
        case .signaled(let signal)?:
            result.exitCode = 128 + signal.rawValue
        case nil:
            result.exitCode = 137
        }
        capture.lock.withLock {
            result.outputBytes = capture.total
            result.truncated = capture.total > Int64(capture.head.count + capture.tail.count)
            var bytes = capture.head
            if result.truncated { bytes.append(Data("\n…（中间省略）…\n".utf8)) }
            bytes.append(capture.tail)
            result.output = String(decoding: bytes, as: UTF8.self)
        }
        return result
    }

    /// Waits until either finishes; the other is left to end on its own.
    private static func firstOf(_ a: @escaping @Sendable () async -> Void, _ b: @escaping @Sendable () async -> Void) async {
        let (signal, continuation) = AsyncStream<Void>.makeStream()
        Task.detached { await a(); continuation.yield() }
        Task.detached { await b(); continuation.yield() }
        var iterator = signal.makeAsyncIterator()
        _ = await iterator.next()
    }

    private static func killGroup(_ runtime: LinuxRuntime, pidFile: String) async {
        let killer = try? await runtime.spawn(LinuxProcess.Configuration(
            executablePath: "/bin/sh",
            arguments: ["-c", #"kill -9 -"$(cat "$1")" 2>/dev/null"#, "sh", pidFile],
            environment: environment
        ))
        _ = await killer?.termination
    }

    private static func removeFile(_ runtime: LinuxRuntime, _ path: String) async {
        try? await runtime.fileSystem.removeFile(path)
    }

    // MARK: Terminals

    private final class Terminal: @unchecked Sendable {
        let terminal: LinuxTerminal
        var process: LinuxProcess?
        var reader: Task<Void, Never>?

        init(terminal: LinuxTerminal) { self.terminal = terminal }
    }

    /// Opens a login shell in /root. `output` and `exit` are called off the
    /// main thread; `exit` once, when the shell ends.
    static func openTerminal(cols: Int, rows: Int, output: @escaping @Sendable (Data) -> Void,
                             exit: @escaping @Sendable (Int32) -> Void) throws -> Int32 {
        let runtime = try currentRuntime()
        let size = TerminalSize(columns: UInt16(clamping: cols), rows: UInt16(clamping: rows))
        let terminal = try blocking { try await runtime.makeTerminal(size: size) }
        let entry = Terminal(terminal: terminal)
        let id = state.lock.withLock { () -> Int32 in
            let id = state.nextTerminal
            state.nextTerminal += 1
            state.terminals[id] = entry
            return id
        }
        do {
            let process = try blocking {
                try await runtime.login(user: "root", on: terminal, workingDirectory: "/root",
                                        environment: ["TERM": "xterm-256color", "LANG": "C.UTF-8"])
            }
            entry.process = process
            entry.reader = Task.detached {
                for await chunk in terminal.output { output(chunk) }
            }
            Task.detached {
                let termination = await process.termination
                await entry.reader?.value
                let removed = state.lock.withLock { state.terminals.removeValue(forKey: id) != nil }
                guard removed else { return }
                switch termination {
                case .exited(let code): exit(code)
                case .signaled(let signal): exit(128 + signal.rawValue)
                }
            }
            return id
        } catch {
            state.lock.withLock { _ = state.terminals.removeValue(forKey: id) }
            terminal.close()
            throw error
        }
    }

    static func writeTerminal(_ id: Int32, _ data: Data) -> Bool {
        guard let entry = state.lock.withLock({ state.terminals[id] }) else { return false }
        _ = try? blocking { await entry.terminal.write(data) }
        return true
    }

    static func resizeTerminal(_ id: Int32, cols: Int, rows: Int) {
        guard let entry = state.lock.withLock({ state.terminals[id] }) else { return }
        entry.terminal.resize(TerminalSize(columns: UInt16(clamping: cols), rows: UInt16(clamping: rows)))
    }

    /// Hangs up and kills the shell; its exit callback does not run.
    static func closeTerminal(_ id: Int32) {
        guard let entry = state.lock.withLock({ state.terminals.removeValue(forKey: id) }) else { return }
        try? entry.process?.send(.kill)
        entry.terminal.close()
        entry.reader?.cancel()
    }

    // MARK: Files

    /// The guest's file system, for the file manager. Boots nothing: the
    /// machine must be running.
    static func fileSystem() throws -> LinuxFileSystem { try currentRuntime().fileSystem }

    struct DirectoryItem: Equatable {
        var name: String
        var mode: UInt32
        var size: Int64
        var modified: Date?
        var linkTarget: String
    }

    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Lists a folder of the running machine without following links. The
    /// guest prints one line per entry, "mode in hex|size|mtime|link
    /// target|name", the name last so it may hold "|".
    static func listDirectory(_ path: String) throws -> [DirectoryItem] {
        let script = """
        cd -- \(quoted(path)) || exit 1
        for f in * .*; do
          case $f in .|..) continue;; esac
          [ -e "$f" ] || [ -L "$f" ] || continue
          printf '%s|%s|%s\\n' "$(stat -c '%f|%s|%Y' -- "$f")" "$(readlink -- "$f")" "$f"
        done
        """
        let result = try capture(script)
        guard result.exitCode == 0 else {
            throw Failure(message: result.output.isEmpty ? String(localized: "打不开这个文件夹。") : result.output)
        }
        return result.output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "|", maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count == 5, let mode = UInt32(fields[0], radix: 16) else { return nil }
            return DirectoryItem(name: String(fields[4]), mode: mode, size: Int64(fields[1]) ?? 0,
                                 modified: Double(fields[2]).map { Date(timeIntervalSince1970: $0) },
                                 linkTarget: String(fields[3]))
        }
    }

    /// Runs a short command and answers its output, for listings.
    static func capture(_ command: String) throws -> RunResult {
        let runtime = try currentRuntime()
        return try blocking {
            try await run(runtime, running: Running(), workspace: nil, command: command,
                          timeout: 30_000, maxOutput: 4 << 20)
        }
    }
    #else
    static var running: Bool { false }
    #endif
}
