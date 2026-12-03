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

    func testNewestEntryBecomesToday() {
        let ledger = "2026-01-01 open Assets:Cash CNY\n\n2026-07-31 * \"超市\"\n  Assets:Cash -1 CNY\n"
        XCTAssertEqual(LedgerSampleLedger.daysToShift([ledger], today: day("2026-12-04"), calendar: calendar), 126)
        XCTAssertEqual(LedgerSampleLedger.daysToShift([ledger], today: day("2026-07-31"), calendar: calendar), 0)
        XCTAssertEqual(LedgerSampleLedger.daysToShift([ledger], today: day("2026-03-02"), calendar: calendar), 0, "never moves back")
    }

    func testDatedLinesMoveByTheSameDaysAndNothingElseChanges() {
        let ledger = """
        option "title" "示例"
        2026-01-31 open Assets:Cash CNY
        2026-07-31 * "超市" "2026-07-31 不动"
          Assets:Cash  -1 CNY
        2026-08-01 balance Assets:Cash -1 CNY
        """
        XCTAssertEqual(LedgerSampleLedger.shifted(ledger, days: 126), """
        option "title" "示例"
        2026-06-06 open Assets:Cash CNY
        2026-12-04 * "超市" "2026-07-31 不动"
          Assets:Cash  -1 CNY
        2026-12-05 balance Assets:Cash -1 CNY
        """)
        // Across a leap day and a year end.
        XCTAssertTrue(LedgerSampleLedger.shifted("2027-12-31 price USD 7 CNY", days: 60).hasPrefix("2028-02-29 "))
    }

    func testDayNumbersRoundTrip() {
        for (y, m, d) in [(1970, 1, 1), (2000, 2, 29), (2026, 12, 4), (2100, 3, 1)] {
            let n = LedgerSampleLedger.dayNumber(year: y, month: m, day: d)
            XCTAssertTrue(LedgerSampleLedger.civilDate(n) == (y, m, d), "\(y)-\(m)-\(d)")
        }
        XCTAssertEqual(LedgerSampleLedger.dayNumber(year: 1970, month: 1, day: 1), 0)
    }

    func testPreparedCopyEndsTodayAndLeavesTheSourceAlone() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("sample-src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("transactions"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        try "include \"transactions/*.bean\"\n2026-01-01 open Assets:Cash CNY\n".write(to: source.appendingPathComponent("main.bean"), atomically: true, encoding: .utf8)
        try "2026-07-31 * \"x\"\n".write(to: source.appendingPathComponent("transactions/07.bean"), atomically: true, encoding: .utf8)
        let copy = try LedgerSampleLedger.prepare(from: source, today: day("2026-12-04"), calendar: calendar)
        defer { try? FileManager.default.removeItem(at: copy) }
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("transactions/07.bean"), encoding: .utf8), "2026-12-04 * \"x\"\n")
        XCTAssertTrue(try String(contentsOf: copy.appendingPathComponent("main.bean"), encoding: .utf8).contains("2026-05-07 open"))
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("transactions/07.bean"), encoding: .utf8), "2026-07-31 * \"x\"\n")
    }

    func testTheSampleFollowsTheAppLanguage() {
        XCTAssertEqual(LedgerSampleLedger.folderName(forLanguage: "zh-Hans"), "preview-ledger")
        XCTAssertEqual(LedgerSampleLedger.folderName(forLanguage: "zh-Hant-HK"), "preview-ledger")
        XCTAssertEqual(LedgerSampleLedger.folderName(forLanguage: "en"), "sample-ledger-en")
        XCTAssertEqual(LedgerSampleLedger.folderName(forLanguage: "ja"), "sample-ledger-en")
    }
}
