import Foundation
import XCTest
@testable import LedgerMobile

/// Times the built-in Linux end to end, through the same entry point the
/// assistant's bash tool uses, so one file measures whichever engine the build
/// carries. Off by default: it unpacks a fresh system and runs for minutes.
///
///     TEST_RUNNER_LEDGER_LINUX_BENCH=1 xcodebuild test ... \
///       -only-testing:LedgerMobileTests/LedgerLinuxBenchmarkTests
///
/// TEST_RUNNER_LEDGER_LINUX_BENCH_OUT names a JSON file for the results;
/// TEST_RUNNER_LEDGER_LINUX_BENCH_NETWORK=1 adds the apk and Python cases.
final class LedgerLinuxBenchmarkTests: XCTestCase {
    private struct Case {
        var name: String
        var command: String
        var repeats = 2
    }

    private struct Sample: Encodable {
        var name: String
        var seconds: [Double]
        var best: Double
        var exitCode: Int
        var output: String
    }

    private static let cases: [Case] = [
        Case(name: "noop", command: "true", repeats: 5),
        Case(name: "sh_loop_100k", command: "i=0; while [ $i -lt 100000 ]; do i=$((i+1)); done; echo $i"),
        Case(name: "awk_cpu_3m", command: "awk 'BEGIN{s=0; for(i=0;i<3000000;i++) s+=i%7; print s}'"),
        Case(name: "spawn_300", command: "for i in $(seq 300); do /bin/true; done; echo ok"),
        Case(name: "sha256_64m", command: "dd if=/dev/zero bs=1048576 count=64 2>/dev/null | sha256sum"),
        Case(name: "gzip_seq_2m", command: "seq 1 2000000 > /tmp/seq.txt && gzip -c /tmp/seq.txt | wc -c && rm /tmp/seq.txt"),
        Case(name: "small_files_2000",
             command: "rm -rf /tmp/sf && mkdir /tmp/sf && cd /tmp/sf && for i in $(seq 2000); do echo $i > f$i; done && tar cf /tmp/sf.tar . && ls | wc -l && rm -rf /tmp/sf /tmp/sf.tar"),
        Case(name: "workspace_io_500",
             command: "for i in $(seq 500); do echo $i > /workspace/w$i; done; cat /workspace/w* | wc -l; rm /workspace/w*"),
    ]

    private static let networkCases: [Case] = [
        Case(name: "apk_add_python3", command: "apk add --no-progress -q python3 && python3 --version", repeats: 1),
        Case(name: "python_start", command: "python3 -c pass", repeats: 3),
        Case(name: "python_cpu", command: "python3 -c 'print(sum(i*i for i in range(2000000)))'"),
        Case(name: "python_json",
             command: "python3 -c 'import json; d=[{\"i\":i,\"s\":str(i)*5} for i in range(200000)]; print(len(json.loads(json.dumps(d))))'"),
    ]

    func testBenchmark() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["LEDGER_LINUX_BENCH"] == "1" else {
            throw XCTSkip("set TEST_RUNNER_LEDGER_LINUX_BENCH=1 to run the built-in Linux benchmark")
        }
        guard LedgerLinuxMachine.engineAvailable else { throw XCTSkip("this build carries no Linux engine") }
        let machine = LedgerLinuxMachine.shared
        XCTAssertFalse(machine.hasBooted)

        let archive = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../server/.build/linux-ios/alpine-minirootfs.tar.gz").standardizedFileURL
        guard FileManager.default.fileExists(atPath: archive.path) else {
            throw XCTSkip("run scripts/build-linux-ios.sh first: \(archive.path) is missing")
        }
        machine.reset()
        try FileManager.default.createDirectory(at: machine.directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: archive, to: machine.downloadedArchive)

        var samples: [Sample] = []
        var clock = Date()
        try machine.installIfNeeded()
        let install = Date().timeIntervalSince(clock)
        samples.append(Sample(name: "install", seconds: [install], best: install, exitCode: 0, output: ""))

        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        func run(_ command: String) throws -> (Double, [String: Any]) {
            let request: [String: Any] = ["id": UUID().uuidString, "workspace": workspace.path, "command": command,
                                          "timeoutSeconds": 900, "maxOutputBytes": 4096]
            let json = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
            let start = Date()
            let answer = machine.run(json)
            let seconds = Date().timeIntervalSince(start)
            let result = try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any] ?? [:]
            return (seconds, result)
        }

        clock = Date()
        let (_, first) = try run("uname -a; cat /etc/alpine-release")
        let boot = Date().timeIntervalSince(clock)
        XCTAssertEqual(first["exitCode"] as? Int, 0, "\(first)")
        samples.append(Sample(name: "boot_first_command", seconds: [boot], best: boot, exitCode: first["exitCode"] as? Int ?? -1,
                              output: (first["output"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)))
        print("LEDGER_BENCH jit=\(LedgerLinuxEngine.jitEnabledDescription)")
        print("LEDGER_BENCH boot_first_command \(String(format: "%.3f", boot)) \(first["output"] ?? "")")

        var cases = Self.cases
        if environment["LEDGER_LINUX_BENCH_NETWORK"] == "1" { cases += Self.networkCases }
        for item in cases {
            var times: [Double] = []
            var last: [String: Any] = [:]
            for _ in 0 ..< item.repeats {
                let (seconds, result) = try run(item.command)
                times.append(seconds)
                last = result
            }
            let code = last["exitCode"] as? Int ?? -1
            let output = (last["output"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertEqual(code, 0, "\(item.name): \(last)")
            let sample = Sample(name: item.name, seconds: times, best: times.min() ?? 0, exitCode: code, output: String(output.suffix(200)))
            samples.append(sample)
            print("LEDGER_BENCH \(item.name) \(String(format: "%.3f", sample.best)) \(times.map { String(format: "%.3f", $0) }) exit=\(code) \(sample.output.prefix(80))")
        }

        if let path = environment["LEDGER_LINUX_BENCH_OUT"] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(samples).write(to: URL(fileURLWithPath: path))
        }
    }
}
