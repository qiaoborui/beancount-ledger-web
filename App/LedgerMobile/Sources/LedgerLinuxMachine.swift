import CryptoKit
import Foundation
#if canImport(LedgerCore)
import LedgerCore
#endif

/// The App's built-in Linux, where the assistant's `bash` tool runs: an Alpine
/// root filesystem on a Linux machine run by SwiptermKit inside this process
/// (see LedgerLinuxEngine). The conversation's draft is mounted at /workspace
/// for each command, and /root is the host folder `home`; nothing else of the
/// App's files is visible to the guest.
///
/// The root filesystem is not part of the App: the user downloads it when they
/// choose to (Pilot 设置 → 内置 Linux, 终端, Linux 文件), from Alpine's own
/// mirror, checked against the SHA-256 pinned here, and it is written into a
/// disk image in Application Support/Linux, kept out of backups. Until then the assistant
/// has no bash tool. The machine boots on the first command and lives until
/// the App ends.
final class LedgerLinuxMachine: @unchecked Sendable {
    static let shared = LedgerLinuxMachine()

    /// Whether the assistant gets the `bash` tool. On by default.
    static let enabledKey = "ledger.agent.linux"
    /// Set by 重置 while the machine is running; the reset happens at the next
    /// launch, before anything could boot it.
    static let pendingResetKey = "ledger.agent.linux.pending-reset"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Alpine's mini root filesystem for aarch64, as scripts/build-linux-ios.sh
    /// pins it: the version and the SHA-256 of the release's own .sha256 file.
    static let rootfsURL = URL(string: "https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/aarch64/alpine-minirootfs-3.22.8-aarch64.tar.gz")!
    static let rootfsSHA256 = "36091efacd083c1cf5a8c837272530bff4fc72db1fbfdef559f52de0d890bca4"
    /// About what the download costs, for the button that starts it.
    static let rootfsApproximateBytes: Int64 = 4_000_000

    /// Whether this build carries the engine.
    static var engineAvailable: Bool { LedgerLinuxEngine.available }

    let directory: URL
    /// The disk image and its metadata (SwiptermKit's root).
    var root: URL { directory.appendingPathComponent("root", isDirectory: true) }
    /// The guest's /root, an ordinary folder the file manager lists directly.
    var home: URL { directory.appendingPathComponent("home", isDirectory: true) }
    /// Where the iSH engine of earlier versions unpacked its tree.
    private var legacyTree: URL { directory.appendingPathComponent("alpine", isDirectory: true) }

    private let lock = NSLock()
    /// One command at a time, from the request to the result.
    private let gate = NSLock()
    /// Unpacking and booting, which the assistant and the terminal may both
    /// ask for at once.
    private let bootLock = NSLock()
    private var bootAttempted = false
    private var bootError: String?
    private var activeID: String?
    private var cancelledIDs: Set<String> = []

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        directory = support.appendingPathComponent("Linux", isDirectory: true)
    }

    // MARK: Settings

    /// Called once at launch: carries out a pending reset and hands the native
    /// assistant the runner when the tool is on.
    static func install() {
        if UserDefaults.standard.bool(forKey: pendingResetKey) {
            UserDefaults.standard.removeObject(forKey: pendingResetKey)
            try? FileManager.default.removeItem(at: shared.directory)
        }
        applyRunner()
    }

    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: enabledKey)
        applyRunner()
    }

    private static func applyRunner() {
        #if canImport(LedgerCore)
        // The tool exists only once the user has downloaded the system.
        MobileagentSetLinuxRunner(isEnabled && engineAvailable && shared.isInstalled ? Bridge() : nil)
        #endif
    }

    /// Whether the machine has booted in this process.
    var hasBooted: Bool { lock.withLock { bootAttempted && bootError == nil } }

    var isInstalled: Bool {
        #if canImport(SwiptermKit)
        return LedgerLinuxEngine.isInstalled(root: root)
        #else
        return false
        #endif
    }

    /// Removes the unpacked system now, or at the next launch when the
    /// machine is running. Answers whether it had to wait.
    @discardableResult
    func reset() -> Bool {
        let running = lock.withLock { bootAttempted }
        if running {
            UserDefaults.standard.set(true, forKey: Self.pendingResetKey)
            return true
        }
        try? FileManager.default.removeItem(at: directory)
        Self.applyRunner()
        return false
    }

    /// Bytes the unpacked system takes on disk.
    func diskUsage() -> Int64 {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey],
                                                         options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    // MARK: Install and boot

    private enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self {
            case .message(let text): text
            }
        }
    }

    /// Where a downloaded root filesystem waits to be unpacked.
    var downloadedArchive: URL { directory.appendingPathComponent("alpine-minirootfs.tar.gz") }

    /// Downloads the root filesystem, checks it, unpacks it and hands the
    /// assistant its bash tool. Only on the user's request.
    func download(session: URLSession = .shared) async throws {
        if isInstalled { return }
        let (temporary, response) = try await session.download(from: Self.rootfsURL)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure.message(String(localized: "下载内置 Linux 失败，请检查网络后重试。"))
        }
        try Self.verify(archiveAt: temporary)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? manager.removeItem(at: downloadedArchive)
        try manager.moveItem(at: temporary, to: downloadedArchive)
        try await Task.detached { try self.installIfNeeded() }.value
        Self.applyRunner()
    }

    /// Refuses a file that is not exactly the pinned release.
    static func verify(archiveAt url: URL) throws {
        let digest = SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))
        guard digest.map({ String(format: "%02x", $0) }).joined() == rootfsSHA256 else {
            throw Failure.message(String(localized: "下载的内置 Linux 校验不通过，已丢弃。"))
        }
    }

    /// Writes the downloaded root filesystem into a disk image if that is not
    /// there yet. The image is built in a fresh directory that is moved into
    /// place only when it is complete, so an interrupted build leaves nothing
    /// half-made; the archive is removed once used.
    func installIfNeeded() throws {
        if isInstalled { return }
        let archive = downloadedArchive
        guard FileManager.default.fileExists(atPath: archive.path) else {
            throw Failure.message(String(localized: "还没有下载内置 Linux。在 Pilot 设置 → 内置 Linux 里下载后再用。"))
        }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        try? manager.removeItem(at: legacyTree)
        try manager.createDirectory(at: home, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent("root.partial-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        #if canImport(SwiptermKit)
        do {
            // The guest resolves names itself; a minirootfs has no resolver set.
            try LedgerLinuxEngine.buildRoot(at: staging, from: archive, files: [
                "/etc/resolv.conf": Data("nameserver 223.5.5.5\nnameserver 1.1.1.1\n".utf8),
            ])
        } catch {
            throw Failure.message(String(localized: "内置 Linux 解包失败：\(error.localizedDescription)"))
        }
        #else
        throw Failure.message(String(localized: "这个版本的 App 没有带内置 Linux。"))
        #endif
        try? manager.removeItem(at: root)
        try manager.moveItem(at: staging, to: root)
        try? manager.removeItem(at: archive)
    }

    /// Unpacks and boots on first use. A failed boot is remembered: the
    /// engine cannot boot twice in one process.
    /// Unpacks and boots if that has not happened yet, for the terminal and
    /// the file manager. Blocks; call it off the main thread.
    func boot() throws {
        try ensureBooted()
    }

    private func ensureBooted() throws {
        bootLock.lock()
        defer { bootLock.unlock() }
        if let error = lock.withLock({ bootAttempted ? (bootError ?? "") : nil }) {
            if !error.isEmpty { throw Failure.message(error) }
            if !LedgerLinuxEngine.running {
                throw Failure.message(String(localized: "内置 Linux 已经停止，重新打开 App 后再试。"))
            }
            return
        }
        try installIfNeeded()
        #if canImport(SwiptermKit)
        var failure: String?
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try LedgerLinuxEngine.boot(root: root, home: home)
        } catch {
            failure = String(localized: "内置 Linux 启动失败（\(error.localizedDescription)）。")
        }
        lock.withLock {
            bootAttempted = true
            bootError = failure
        }
        if let failure { throw Failure.message(failure) }
        #else
        throw Failure.message(String(localized: "这台设备上没有内置 Linux。"))
        #endif
    }

    // MARK: Running

    private struct Request: Decodable {
        var id: String
        var workspace: String
        var command: String
        var timeoutSeconds: Int
        var maxOutputBytes: Int
    }

    private struct RunResult: Encodable {
        var exitCode = 0
        var output = ""
        var outputBytes: Int64 = 0
        var truncated = false
        var timedOut = false
        var cancelled = false
        var error: String?
    }

    /// Runs one command for the native assistant and answers in JSON. Called
    /// on a Go thread, which it blocks until the command ends.
    func run(_ requestJSON: String) -> String {
        let result: RunResult
        if let request = try? JSONDecoder().decode(Request.self, from: Data(requestJSON.utf8)) {
            result = run(request)
        } else {
            result = RunResult(exitCode: -1, error: "bad request")
        }
        let data = (try? JSONEncoder().encode(result)) ?? Data(#"{"error":"encode"}"#.utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private func run(_ request: Request) -> RunResult {
        gate.lock()
        defer { gate.unlock() }
        let cancelledEarly = lock.withLock { () -> Bool in
            if cancelledIDs.remove(request.id) != nil { return true }
            activeID = request.id
            return false
        }
        if cancelledEarly { return RunResult(exitCode: 137, cancelled: true) }
        defer { lock.withLock { activeID = nil } }
        do {
            try ensureBooted()
        } catch {
            return RunResult(exitCode: -1, error: error.localizedDescription)
        }
        #if canImport(SwiptermKit)
        let raw: LedgerLinuxEngine.RunResult
        do {
            raw = try LedgerLinuxEngine.run(workspace: request.workspace, command: request.command,
                                            timeoutMilliseconds: request.timeoutSeconds * 1000,
                                            maxOutput: request.maxOutputBytes)
        } catch {
            return RunResult(exitCode: -1, error: String(localized: "内置 Linux 没能运行这条命令（\(error.localizedDescription)）。"))
        }
        var result = RunResult()
        result.exitCode = Int(raw.exitCode)
        result.timedOut = raw.timedOut
        result.cancelled = raw.cancelled
        result.truncated = raw.truncated
        result.outputBytes = raw.outputBytes
        result.output = raw.output
        return result
        #else
        return RunResult(exitCode: -1, error: String(localized: "这台设备上没有内置 Linux。"))
        #endif
    }

    /// Stops the command with this id, or keeps it from starting.
    func cancel(_ id: String) {
        let active = lock.withLock { () -> Bool in
            if activeID == id { return true }
            cancelledIDs.insert(id)
            return false
        }
        #if canImport(SwiptermKit)
        if active { LedgerLinuxEngine.cancel() }
        #endif
    }

    #if canImport(LedgerCore)
    /// Called on Go threads, never on the main thread.
    private final class Bridge: NSObject, MobileagentLinuxRunnerProtocol {
        func run(_ requestJSON: String?) -> String {
            LedgerLinuxMachine.shared.run(requestJSON ?? "")
        }

        func cancel(_ id: String?) {
            LedgerLinuxMachine.shared.cancel(id ?? "")
        }
    }
    #endif
}
