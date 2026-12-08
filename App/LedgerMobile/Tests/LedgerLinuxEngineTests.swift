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
        let request: [String: Any] = ["id": id, "workspace": workspace.path, "command": command,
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
