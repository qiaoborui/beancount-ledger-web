import Foundation
import XCTest
@testable import LedgerMobile

/// The built-in Linux as the assistant's bash tool uses it, on a real machine.
/// Off by default: it builds a disk image and boots. Run with
/// TEST_RUNNER_LEDGER_LINUX_BENCH=1 (scripts/build-linux-ios.sh fetches the
/// root filesystem it needs).
final class LedgerLinuxEngineTests: XCTestCase {
    private var workspace: URL!

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["LEDGER_LINUX_BENCH"] == "1" else {
            throw XCTSkip("set TEST_RUNNER_LEDGER_LINUX_BENCH=1 to run the built-in Linux")
        }
        let machine = LedgerLinuxMachine.shared
        if !machine.isInstalled {
            let archive = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../../server/.build/linux-ios/alpine-minirootfs.tar.gz").standardizedFileURL
            try FileManager.default.createDirectory(at: machine.directory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: machine.downloadedArchive)
            try FileManager.default.copyItem(at: archive, to: machine.downloadedArchive)
            try machine.installIfNeeded()
        }
        try machine.boot()
        workspace = FileManager.default.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let workspace { try? FileManager.default.removeItem(at: workspace) }
    }

    private func run(_ command: String, id: String = UUID().uuidString, timeout: Int = 60, maxOutput: Int = 65536) throws -> [String: Any] {
        try Self.run(command, in: workspace.path, id: id, timeout: timeout, maxOutput: maxOutput)
    }

    private static func run(_ command: String, in workspace: String, id: String = UUID().uuidString, timeout: Int = 60, maxOutput: Int = 65536) throws -> [String: Any] {
        let request: [String: Any] = ["id": id, "workspace": workspace, "command": command,
                                      "timeoutSeconds": timeout, "maxOutputBytes": maxOutput]
        let answer = LedgerLinuxMachine.shared.run(String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])
    }

    func testExitCodeAndBothStreamsComeBack() throws {
        let result = try run("echo out; echo err >&2; exit 3")
        XCTAssertEqual(result["exitCode"] as? Int, 3)
        XCTAssertEqual(result["output"] as? String, "out\nerr\n")
    }

    func testTheCommandSeesAPipeNotATerminalAndNoInput() throws {
        let result = try run("[ -t 1 ] && echo tty || echo pipe; cat; echo done")
        XCTAssertEqual(result["output"] as? String, "pipe\ndone\n")
    }

    func testTheWorkspaceIsTheDraftFolder() throws {
        try Data("hello\n".utf8).write(to: workspace.appendingPathComponent("in.txt"))
        let result = try run("pwd; cat in.txt; echo made > out.txt")
        XCTAssertEqual(result["output"] as? String, "/workspace\nhello\n")
        XCTAssertEqual(try String(contentsOf: workspace.appendingPathComponent("out.txt"), encoding: .utf8), "made\n")
    }

    func testATimeoutKillsEverythingTheCommandStarted() throws {
        let start = Date()
        let result = try run("sleep 300 & sleep 300 & echo started; wait", timeout: 2)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(result["timedOut"] as? Bool, true)
        XCTAssertEqual(result["exitCode"] as? Int, 137)
        XCTAssertEqual(result["output"] as? String, "started\n")
        let left = try run("ps -o comm | grep -c '^sleep$' || true")
        XCTAssertEqual(left["output"] as? String, "0\n")
    }

    func testCancelStopsTheRun() throws {
        let id = UUID().uuidString
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { LedgerLinuxMachine.shared.cancel(id) }
        let start = Date()
        let result = try run("sleep 300", id: id, timeout: 120)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(result["cancelled"] as? Bool, true)
        XCTAssertEqual(result["exitCode"] as? Int, 137)
    }

    func testLongOutputKeepsTheStartAndTheEnd() throws {
        let result = try run("seq 1 100000", maxOutput: 1000)
        XCTAssertEqual(result["truncated"] as? Bool, true)
        XCTAssertEqual(result["outputBytes"] as? Int, 588895)
        let output = try XCTUnwrap(result["output"] as? String)
        XCTAssertTrue(output.hasPrefix("1\n2\n3\n"))
        XCTAssertTrue(output.hasSuffix("99999\n100000\n"))
        XCTAssertTrue(output.contains("…（中间省略）…"))
    }

    func testRootIsTheHostHomeFolder() throws {
        let name = "probe-\(UUID().uuidString)"
        _ = try run("echo hi > /root/\(name)")
        let file = LedgerLinuxMachine.shared.home.appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "hi\n")
    }

    func testATerminalRunsALoginShell() throws {
        let output = LockedData()
        let opened = expectation(description: "prompt answered")
        let id = try LedgerLinuxEngine.openTerminal(cols: 80, rows: 24, output: { data in
            output.append(data)
            if output.string.contains("marker-42") { opened.fulfill() }
        }, exit: { _ in })
        defer { LedgerLinuxEngine.closeTerminal(id) }
        XCTAssertTrue(LedgerLinuxEngine.writeTerminal(id, Data("echo marker-$((6*7))\n".utf8)))
        wait(for: [opened], timeout: 20)
    }

    func testEachConversationGetsItsOwnWorkspace() throws {
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        try Data("first\n".utf8).write(to: workspace.appendingPathComponent("which"))
        try Data("second\n".utf8).write(to: other.appendingPathComponent("which"))
        XCTAssertEqual(try run("cat which")["output"] as? String, "first\n")
        let first = workspace
        workspace = other
        XCTAssertEqual(try run("cat which")["output"] as? String, "second\n")
        workspace = first
        XCTAssertEqual(try run("cat which")["output"] as? String, "first\n")
        workspace = other
    }

    func testRunsWhileATerminalIsOpen() throws {
        let id = try LedgerLinuxEngine.openTerminal(cols: 80, rows: 24, output: { _ in }, exit: { _ in })
        defer { LedgerLinuxEngine.closeTerminal(id) }
        _ = LedgerLinuxEngine.writeTerminal(id, Data("while true; do sleep 1; done\n".utf8))
        XCTAssertEqual(try run("echo alongside")["output"] as? String, "alongside\n")
    }

    func testManyRunsLeakNothing() throws {
        for i in 0 ..< 100 {
            XCTAssertEqual(try run("echo \(i)")["output"] as? String, "\(i)\n")
        }
        let open = try run("ls /proc/self/fd | wc -l; ls /dev/pts | wc -l")
        let counts = (open["output"] as? String ?? "").split(separator: "\n").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        XCTAssertEqual(counts.count, 2)
        XCTAssertLessThan(counts.last ?? 99, 10, "pseudo-terminals left open: \(open)")
    }

    func testTheFileManagerSeesAndChangesTheDiskImage() throws {
        let fileSystem = try LedgerLinuxEngine.fileSystem()
        let folder = "/opt/fm-\(UUID().uuidString.prefix(8))"
        try LedgerLinuxEngine.blocking { try await fileSystem.createDirectory(folder, withIntermediateDirectories: true) }
        try LedgerLinuxEngine.blocking { try await fileSystem.writeFile(folder + "/a b|c.txt", contents: Data("你好\n".utf8)) }
        _ = try run("ln -s /etc/os-release \(folder)/link && mkdir \(folder)/sub")
        let items = try LedgerLinuxEngine.listDirectory(folder)
        XCTAssertEqual(items.map(\.name).sorted(), ["a b|c.txt", "link", "sub"])
        let file = try XCTUnwrap(items.first { $0.name == "a b|c.txt" })
        XCTAssertEqual(file.mode & 0o170000, 0o100000)
        XCTAssertEqual(file.size, 7)
        XCTAssertEqual(items.first { $0.name == "link" }?.linkTarget, "/etc/os-release")
        XCTAssertEqual(items.first { $0.name == "sub" }.map { $0.mode & 0o170000 }, 0o040000)
        let data = try LedgerLinuxEngine.blocking { try await fileSystem.contents(of: folder + "/a b|c.txt") }
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "你好\n")
        XCTAssertFalse(try LedgerLinuxEngine.listDirectory("/").isEmpty)
        let removed = try LedgerLinuxEngine.capture("rm -rf -- \(LedgerLinuxEngine.quoted(folder))")
        XCTAssertEqual(removed.exitCode, 0)
        XCTAssertThrowsError(try LedgerLinuxEngine.listDirectory(folder))
    }

    func testUnicodeAndBinaryLookingOutput() throws {
        let result = try run("printf '中文 ✅ émoji 🎉\\ttab\\n'")
        XCTAssertEqual(result["output"] as? String, "中文 ✅ émoji 🎉\ttab\n")
    }

    func testLargeOutputIsFastAndCounted() throws {
        let start = Date()
        let result = try run("head -c 20000000 /dev/zero | tr '\\0' x", maxOutput: 1000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 30)
        XCTAssertEqual(result["outputBytes"] as? Int, 20_000_000)
        XCTAssertEqual(result["exitCode"] as? Int, 0)
    }

    func testConcurrentRunsAreSerialized() throws {
        let group = DispatchGroup()
        let outputs = LockedStrings()
        let path = workspace.path
        for i in 0 ..< 4 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                if let result = try? Self.run("sleep 0.2; echo \(i)", in: path) { outputs.append(result["output"] as? String ?? "") }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 60), .success)
        XCTAssertEqual(outputs.values.sorted(), ["0\n", "1\n", "2\n", "3\n"])
    }

    /// Two launches: the first writes and then dies without shutting down
    /// (TEST_RUNNER_LEDGER_LINUX_PHASE=write), the second checks the disk
    /// image still boots and kept what was synced (=check).
    func testTheDiskSurvivesAnAbruptExit() throws {
        switch ProcessInfo.processInfo.environment["LEDGER_LINUX_PHASE"] {
        case "write":
            _ = try run("echo kept > /var/persist-marker && sync")
            // Leave a write in flight when the process dies.
            let path = workspace.path
            DispatchQueue.global().async { _ = try? Self.run("while true; do date >> /var/churn; done", in: path, timeout: 600) }
            Thread.sleep(forTimeInterval: 2)
            exit(0)
        case "check":
            XCTAssertEqual(try run("cat /var/persist-marker")["output"] as? String, "kept\n")
            // Unsynced writes may be lost, as on a power cut; the file system
            // must still be usable.
            XCTAssertEqual(try run("cat /var/churn > /dev/null 2>&1; echo new > /var/after-crash && cat /var/after-crash && rm /var/after-crash")["output"] as? String, "new\n")
            XCTAssertEqual(try run("rm -f /var/persist-marker /var/churn; echo ok")["output"] as? String, "ok\n")
        default:
            throw XCTSkip("two-launch test; set TEST_RUNNER_LEDGER_LINUX_PHASE")
        }
    }

    /// A command keeps going, or picks up again, when the App goes to the
    /// background and comes back. Something outside sends it away and back
    /// while this runs (TEST_RUNNER_LEDGER_LINUX_PHASE=background).
    func testACommandOutlivesTheBackground() throws {
        guard ProcessInfo.processInfo.environment["LEDGER_LINUX_PHASE"] == "background" else {
            throw XCTSkip("needs something to send the App to the background; set TEST_RUNNER_LEDGER_LINUX_PHASE")
        }
        print("LEDGER_BACKGROUND_READY")
        let start = Date()
        let result = try run("for i in $(seq 20); do sleep 1; done; echo done", timeout: 300)
        print("LEDGER_BACKGROUND_SECONDS \(Date().timeIntervalSince(start))")
        XCTAssertEqual(result["output"] as? String, "done\n")
        XCTAssertEqual(result["exitCode"] as? Int, 0)
        XCTAssertEqual(try run("echo alive")["output"] as? String, "alive\n")
    }

    private final class LockedStrings: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func append(_ item: String) { lock.withLock { items.append(item) } }
        var values: [String] { lock.withLock { items } }
    }

    private final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var fulfilled = false
        func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
        var string: String {
            lock.withLock {
                // Fulfil once: the marker shows in the echo of the input too.
                let text = String(decoding: data, as: UTF8.self)
                let lines = text.components(separatedBy: "\n").filter { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "marker-42" }
                if lines.isEmpty || fulfilled { return "" }
                fulfilled = true
                return "marker-42"
            }
        }
    }
}
