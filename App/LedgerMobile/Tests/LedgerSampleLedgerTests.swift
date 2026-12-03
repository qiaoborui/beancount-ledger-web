import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerSampleLedgerTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func day(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter.date(from: text)!
    }

    func testNewestMonthBecomesTodaysMonth() {
        let ledger = "2026-01-01 open Assets:Cash CNY\n\n2026-07-31 * \"超市\"\n  Assets:Cash -1 CNY\n"
        XCTAssertEqual(LedgerSampleLedger.monthsToShift([ledger], today: day("2026-12-04"), calendar: calendar), 5)
        XCTAssertEqual(LedgerSampleLedger.monthsToShift([ledger], today: day("2026-07-02"), calendar: calendar), 0)
        XCTAssertEqual(LedgerSampleLedger.monthsToShift([ledger], today: day("2026-03-02"), calendar: calendar), 0, "never moves back")
    }

    func testDatedLinesMoveAndMonthEndsClamp() {
        let ledger = """
        option "title" "示例"
        2026-01-31 open Assets:Cash CNY
        2026-07-31 * "超市" "2026-07-31 不动"
          Assets:Cash  -1 CNY
        2026-08-31 balance Assets:Cash -1 CNY
        """
        let moved = LedgerSampleLedger.shifted(ledger, months: 1)
        XCTAssertEqual(moved, """
        option "title" "示例"
        2026-02-28 open Assets:Cash CNY
        2026-08-31 * "超市" "2026-07-31 不动"
          Assets:Cash  -1 CNY
        2026-09-30 balance Assets:Cash -1 CNY
        """)
        XCTAssertTrue(LedgerSampleLedger.shifted("2026-11-15 price USD 7 CNY", months: 2).hasPrefix("2027-01-15 "))
    }

    func testPreparedCopyEndsThisMonthAndLeavesTheSourceAlone() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("sample-src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("transactions"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        try "include \"transactions/*.bean\"\n2026-01-01 open Assets:Cash CNY\n".write(to: source.appendingPathComponent("main.bean"), atomically: true, encoding: .utf8)
        try "2026-07-31 * \"x\"\n".write(to: source.appendingPathComponent("transactions/07.bean"), atomically: true, encoding: .utf8)
        let copy = try LedgerSampleLedger.prepare(from: source, today: day("2026-12-04"), calendar: calendar)
        defer { try? FileManager.default.removeItem(at: copy) }
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("transactions/07.bean"), encoding: .utf8), "2026-12-31 * \"x\"\n")
        XCTAssertTrue(try String(contentsOf: copy.appendingPathComponent("main.bean"), encoding: .utf8).contains("2026-06-01 open"))
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("transactions/07.bean"), encoding: .utf8), "2026-07-31 * \"x\"\n")
    }
}
