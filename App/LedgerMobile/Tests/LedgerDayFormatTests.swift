import XCTest
@testable import LedgerMobile

final class LedgerDayFormatTests: XCTestCase {
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    private let utc = TimeZone(identifier: "UTC")!

    func testFormatsTheDayInTheGivenTimeZone() {
        // 2026-08-31T20:00:00Z is already 1 September in Shanghai.
        let instant = Date(timeIntervalSince1970: 1_788_206_400)
        XCTAssertEqual(LedgerDayFormat.string(from: instant, timeZone: utc), "2026-08-31")
        XCTAssertEqual(LedgerDayFormat.string(from: instant, timeZone: shanghai), "2026-09-01")
    }

    func testRoundTripsAndUsesGregorianDigitsWhateverTheDeviceCalendar() throws {
        let date = try XCTUnwrap(LedgerDayFormat.date(from: "2026-02-28", timeZone: shanghai))
        XCTAssertEqual(LedgerDayFormat.string(from: date, timeZone: shanghai), "2026-02-28")
        XCTAssertEqual(LedgerDayFormat.formatter().calendar.identifier, .gregorian)
        XCTAssertEqual(LedgerDayFormat.formatter().locale.identifier, "en_US_POSIX")
    }

    func testStrictFormatterRejectsImpossibleDays() {
        XCTAssertNil(LedgerDayFormat.formatter(timeZone: utc, strict: true).date(from: "2026-02-30"))
        XCTAssertNil(LedgerDayFormat.date(from: "not a day"))
    }
}
