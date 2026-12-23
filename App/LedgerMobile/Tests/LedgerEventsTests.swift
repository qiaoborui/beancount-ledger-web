import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerEventsTests: XCTestCase {
    private func row(_ line: Int, _ date: String, tag: String = "tokyo-trip", expense: Int = 100, currency: String = "CNY",
                     income: Int = 0, account: String = "Expenses:Food") -> LedgerTransaction {
        .init(date: date, payee: "Synthetic \(line)", narration: "", tags: [tag],
              postings: [.init(account: account, amount: expense, currency: currency),
                         .init(account: "Income:Other", amount: -income, currency: "CNY")],
              source: .init(file: "fixture.bean", line: line))
    }

    /// Two bookings in February and six days at the end of March.
    private var trip: [LedgerTransaction] {
        [row(1, "2026-02-11", expense: 5_000), row(2, "2026-02-14", expense: 3_000)]
            + (0..<6).map { row(3 + $0, LedgerEventDay.text(LedgerEventDay.number("2026-03-28")! + $0), expense: 100 * ($0 + 1)) }
    }

    private func event(_ rows: [LedgerTransaction], record: LedgerEventRecord? = nil, preferred: String? = "CNY") -> LedgerEvent {
        let tag = record?.tag ?? "tokyo-trip"
        return LedgerEvent(tag: tag, summary: EventTagCalculator.summarizeAllTags(from: rows).first { $0.tag == tag },
                           record: record, preferredCurrency: preferred)
    }

    private func record(_ tag: String = "tokyo-trip", name: String = "东京", start: String? = "2026-03-28",
                        end: String? = "2026-04-02") -> LedgerEventRecord {
        LedgerEventRecord(tag: tag, name: name, kind: .event, start: start, end: end, date: start ?? "2026-01-01")
    }

    // MARK: Days

    func testDayNumbersMatchTheCalendarAndAreStrict() {
        for text in ["1970-01-01", "2000-02-29", "2026-03-01", "2026-12-31", "1969-12-31", "0001-01-01", "9999-12-31"] {
            XCTAssertEqual(LedgerEventDay.number(text).map(LedgerEventDay.text), text)
        }
        XCTAssertEqual(LedgerEventDay.number("1970-01-02"), 1)
        XCTAssertEqual(LedgerEventDay.count(from: "2026-03-28", through: "2026-04-02"), 6)
        XCTAssertEqual(LedgerEventDay.count(from: "2024-02-28", through: "2024-03-01"), 3)
        for bad in ["2026-02-29", "2026-2-03", "2026-13-01", "20260203", "", "2026-02-03x", "+026-02-03"] {
            XCTAssertNil(LedgerEventDay.number(bad), bad)
        }
    }

    // MARK: File

    func testDirectiveIsWrittenAsDesignedAndReadBack() throws {
        var file = LedgerEventsFile()
        try file.save(record())
        XCTAssertEqual(file.text, """
        2026-03-28 custom "event" "tokyo-trip"
          name: "东京"
          start: 2026-03-28
          end: 2026-04-02

        """)
        XCTAssertEqual(LedgerEventsFile(text: file.text).records, [record()])

        var long = LedgerEventRecord(tag: "fitness", name: #"健 "身" \"#, kind: .tag, date: "2026-01-05")
        try file.save(long)
        XCTAssertEqual(LedgerEventsFile(text: file.text).records, [record(), long])
        long.name = ""
        XCTAssertEqual(LedgerEventsFile.directive(long), [#"2026-01-05 custom "event" "fitness""#, #"  kind: "tag""#])
    }

    func testAnEventWithoutAnEndAndOneWithOnlyAName() throws {
        let file = LedgerEventsFile(text: """
        2026-12-19 custom "event" "ski"
          start: 2026-12-19
        2026-05-01 custom "event" "work"
          name: "工作" ; written by hand
        """.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(file.records, [
            LedgerEventRecord(tag: "ski", kind: .event, start: "2026-12-19", date: "2026-12-19"),
            LedgerEventRecord(tag: "work", name: "工作", date: "2026-05-01"),
        ])
    }

    func testOtherLinesAreKept() throws {
        let text = """
        ; my events
        2026-03-28 custom "event" "tokyo-trip"
          name: "Tokyo"
          start: 2026-03-28
          end: 2026-04-02
          budget: 9000 CNY

        2026-01-01 custom "budget" "x"
        2026-01-01 custom "event" "broken"
          start: 2026-02-31
        """
        var file = LedgerEventsFile(text: text)
        XCTAssertEqual(file.unreadableCount, 1)
        var changed = try XCTUnwrap(file.records.first)
        XCTAssertEqual(changed.unknownLines, ["  budget: 9000 CNY"])
        changed.name = "东京"
        try file.save(changed)
        XCTAssertEqual(file.text, text.replacingOccurrences(of: "Tokyo", with: "东京") + "\n")
        try file.remove(tag: "tokyo-trip")
        XCTAssertEqual(file.text, """
        ; my events

        2026-01-01 custom "budget" "x"
        2026-01-01 custom "event" "broken"
          start: 2026-02-31

        """)
        XCTAssertThrowsError(try file.remove(tag: "tokyo-trip")) { XCTAssertEqual($0 as? LedgerEventError, .missing) }
    }

    func testTheLastDirectiveOfATagCountsAndRemovingTakesAll() throws {
        var file = LedgerEventsFile(text: """
        2026-01-01 custom "event" "a"
          name: "old"
        2026-01-02 custom "event" "b"
        2026-01-03 custom "event" "a"
          name: "new"
        """)
        XCTAssertEqual(file.records.map(\.tag), ["b", "a"])
        XCTAssertEqual(file.records.last?.name, "new")
        try file.remove(tag: "a")
        XCTAssertEqual(file.records.map(\.tag), ["b"])
    }

    func testAWrongRecordIsNotWritten() {
        var file = LedgerEventsFile()
        XCTAssertThrowsError(try file.save(record(end: "2026-03-27")))
        XCTAssertThrowsError(try file.save(record(start: nil)))
        XCTAssertThrowsError(try file.save(record("东京")))
        XCTAssertEqual(file.text, "")
    }

    // MARK: Guessing

    func testATripIsGuessedFromItsDensestDays() throws {
        let guessed = event(trip)
        XCTAssertEqual(guessed.kind, .event)
        XCTAssertTrue(guessed.isGuessed)
        XCTAssertEqual(guessed.start, "2026-03-28")
        XCTAssertEqual(guessed.end, "2026-04-02")
        XCTAssertEqual(guessed.name, "tokyo-trip")
        XCTAssertEqual(guessed.year, 2026)
    }

    func testRunningTagsAreNotEvents() {
        let monthly = (1...12).map { row($0, String(format: "2026-%02d-05", $0)) }
        XCTAssertEqual(event(monthly).kind, .tag)
        XCTAssertNil(event(monthly).start)
        let daily = (0..<200).map { row($0, LedgerEventDay.text(LedgerEventDay.number("2026-01-01")! + $0)) }
        XCTAssertEqual(event(daily).kind, .tag)
        XCTAssertEqual(event([row(1, "2026-01-05")]).kind, .tag)
        XCTAssertEqual(event((1...3).map { row($0, "2026-01-05") }).kind, .event)
        XCTAssertEqual(LedgerEventGuess.kind([]), .tag)
        XCTAssertNil(LedgerEventGuess.range([]))
    }

    func testTheLedgerDecidesOverTheGuess() {
        var long = record()
        long.kind = .tag
        XCTAssertNil(event(trip, record: long).start)
        let named = event(trip, record: LedgerEventRecord(tag: "tokyo-trip", name: "东京", date: "2026-01-01"))
        XCTAssertEqual(named.name, "东京")
        XCTAssertTrue(named.isGuessed)
        let set = event(trip, record: record(start: "2026-03-30", end: "2026-03-31"))
        XCTAssertEqual(set.start, "2026-03-30")
        XCTAssertFalse(set.isGuessed)
    }

    func testOnlyJourneysDepart() {
        XCTAssertTrue(LedgerEventGuess.isTrip(tag: "tokyo-trip", name: "东京"))
        XCTAssertTrue(LedgerEventGuess.isTrip(tag: "a", name: "春节回家"))
        XCTAssertFalse(LedgerEventGuess.isTrip(tag: "moving", name: "搬家"))
        XCTAssertFalse(LedgerEventGuess.isTrip(tag: "stripe", name: "stripe"))
    }

    // MARK: Money

    func testWhatCameBeforeIsOutsideTheDailyAverage() {
        let rows = trip + [row(20, "2026-04-20", expense: 70)]
        let event = event(rows, record: record())
        XCTAssertEqual(event.spend(.before, currency: "CNY"), 8_000)
        XCTAssertEqual(event.spend(.during, currency: "CNY"), 2_100)
        XCTAssertEqual(event.spend(.after, currency: "CNY"), 70)
        XCTAssertEqual(event.dailyAverage("CNY", today: "2026-12-23"), 350)
        XCTAssertEqual(event.amount("CNY").net, 10_170)
        XCTAssertEqual(event.dayNumber(of: "2026-03-30"), 3)
        XCTAssertNil(event.dayNumber(of: "2026-02-11"))
    }

    func testAnEventUnderWayCountsTheDaysThatPassed() {
        let rows = [row(1, "2026-12-19", tag: "ski", expense: 400), row(2, "2026-12-20", tag: "ski", expense: 600)]
        let planned = event(rows, record: record("ski", start: "2026-12-19", end: "2026-12-28"))
        XCTAssertTrue(planned.isOngoing(today: "2026-12-23"))
        XCTAssertEqual(planned.dailyAverage("CNY", today: "2026-12-23"), 200)
        XCTAssertEqual(planned.length(today: "2026-12-23"), 10)
        let open = event(rows, record: record("ski", start: "2026-12-19", end: nil))
        XCTAssertTrue(open.isOngoing(today: "2027-03-01"))
        XCTAssertEqual(open.length(today: "2026-12-23"), 5)
        XCTAssertEqual(open.phase(of: "2027-01-01"), .during)
        let future = event([], record: record("ski", start: "2027-01-05", end: "2027-01-08"))
        XCTAssertTrue(future.isUpcoming(today: "2026-12-23"))
        XCTAssertNil(future.dailyAverage("CNY", today: "2026-12-23"))
        XCTAssertEqual(future.amounts, [])
    }

    func testCurrenciesStayApart() throws {
        let rows = [row(1, "2026-03-28", expense: 100, income: 30), row(2, "2026-03-28", expense: 9_000, currency: "JPY"),
                    row(3, "2026-03-29", expense: -20)]
        let event = event(rows)
        XCTAssertEqual(event.amounts, [EventTagAmount(currency: "CNY", spend: 80, income: 30), EventTagAmount(currency: "JPY", spend: 9_000)])
        XCTAssertEqual(self.event(rows, preferred: "JPY").amounts.map(\.currency), ["JPY", "CNY"])
        XCTAssertEqual(event.spend(.during, currency: "JPY"), 9_000)
        let totals = LedgerEventCatalog.totals([event, event], preferred: "CNY")
        XCTAssertEqual(totals.map(\.net), [100, 18_000])
        XCTAssertEqual(EventTagCategoryAmount.of(rows, labels: ["Expenses:Food": "餐饮"]).map { "\($0.label) \($0.currency) \($0.amount)" },
                       ["餐饮 JPY 9000", "餐饮 CNY 80"])
    }

    func testTheNativeScansAgreeWithTheRowsOfARemoteLedger() throws {
        let rows = (trip + [row(30, "2026-03-29", expense: 12, currency: "JPY", income: 5), row(31, "2026-01-01", tag: "other")])
            .sorted { $0.date > $1.date }
        let first = LedgerTransactionPage(revision: "r", transactions: Array(rows.prefix(4)), nextCursor: "n", sensitiveUnlocked: true)
        let rest = LedgerTransactionPage(revision: "r", transactions: Array(rows.dropFirst(4)), nextCursor: nil, sensitiveUnlocked: true)
        var list = try LocalEventTagSummaryScan(revision: "r")
        XCTAssertNil(try list.consume(first, requestedCursor: nil))
        let summaries = try XCTUnwrap(list.consume(rest, requestedCursor: "n"))
        let expected = EventTagCalculator.summarizeAllTags(from: rows)
        XCTAssertEqual(summaries.sorted { $0.tag < $1.tag }, expected.sorted { $0.tag < $1.tag })
        var report = try LocalEventTagReportScan(revision: "r", tag: "tokyo-trip")
        XCTAssertNil(try report.consume(first, requestedCursor: nil))
        let result = try XCTUnwrap(report.consume(rest, requestedCursor: "n"))
        XCTAssertEqual(result.summary, expected.first { $0.tag == "tokyo-trip" })
        XCTAssertEqual(result.categoryAmounts, EventTagCategoryAmount.of(rows.filter { $0.tags == ["tokyo-trip"] }, labels: [:]))
    }

    func testTooManyDaysLeaveTheTotals() throws {
        let rows = (0..<9).map { row($0, LedgerEventDay.text(LedgerEventDay.number("2026-01-09")! - $0), tag: $0 < 4 ? "a" : "b") }
        let page = LedgerTransactionPage(revision: "r", transactions: rows, nextCursor: nil, sensitiveUnlocked: true)
        var perTag = try LocalEventTagSummaryScan(revision: "r", limits: .init(daysPerTag: 4))
        let byTag = try XCTUnwrap(perTag.consume(page, requestedCursor: nil))
        XCTAssertEqual(byTag.map(\.days.count), [4, 0])
        XCTAssertEqual(byTag.map { $0.amounts.first?.spend }, [400, 500])
        var together = try LocalEventTagSummaryScan(revision: "r", limits: .init(days: 6))
        XCTAssertEqual(try together.consume(page, requestedCursor: nil)?.map(\.days.count), [4, 0])
    }

    // MARK: Catalog

    func testCatalogKeepsAnEventBeforeItsFirstTransactionAndFindsItsYear() {
        let rows = trip + (1...12).map { row(100 + $0, String(format: "2026-%02d-05", $0), tag: "fitness") }
        let catalog = LedgerEventCatalog(summaries: EventTagCalculator.summarizeAllTags(from: rows),
            records: [record("newyear", name: "跨年", start: "2024-12-30", end: "2025-01-02")])
        XCTAssertEqual(catalog.events.map(\.tag), ["tokyo-trip", "newyear"])
        XCTAssertEqual(catalog.tags.map(\.tag), ["fitness"])
        XCTAssertEqual(catalog.events(in: 2024).map(\.tag), ["newyear"])
        XCTAssertEqual(catalog.events(in: 2025), [])
        XCTAssertEqual(catalog.years(today: "2027-01-01"), 2024...2027)
        XCTAssertEqual(catalog.startingYear(today: "2027-01-01"), 2026)
        XCTAssertEqual(catalog.startingYear(today: "2026-01-01"), 2026)
        XCTAssertEqual(catalog.matching("跨").map(\.tag), ["newyear"])
        XCTAssertEqual(catalog.matching("#FIT").map(\.tag), ["fitness"])
        let empty = LedgerEventCatalog(summaries: [], records: [])
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.startingYear(today: "2026-05-01"), 2026)
        XCTAssertEqual(empty.years(today: "2026-05-01"), 2026...2026)
    }

    // MARK: Charts

    private func dated(_ tag: String, _ start: String, _ end: String?, expense: Int) -> LedgerEvent {
        event([row(1, start, tag: tag, expense: expense)], record: record(tag, start: start, end: end))
    }

    func testSkylineStandsAtTheDatesAndShortNeighboursDoNotCover() throws {
        let events = [dated("a", "2026-01-01", "2026-01-02", expense: 100), dated("b", "2026-01-04", "2026-01-05", expense: 400),
                      dated("long", "2026-05-01", "2026-07-31", expense: 200), dated("end", "2026-12-30", "2027-01-20", expense: 0),
                      dated("other", "2025-03-01", "2025-03-02", expense: 900)]
        let bars = LedgerEventSkyline.bars(events, year: 2026, currency: "CNY", today: "2026-08-01", width: 365, height: 100)
        XCTAssertEqual(bars.map(\.id), ["a", "b", "long", "end"])
        XCTAssertEqual(bars.map(\.height), [25, 100, 50, 2])
        XCTAssertEqual(bars[2].width, 92)
        XCTAssertEqual(bars[2].x, 120)
        XCTAssertGreaterThanOrEqual(bars[0].x, 0)
        XCTAssertGreaterThanOrEqual(bars[1].x, bars[0].x + bars[0].width)
        XCTAssertLessThanOrEqual(bars[3].x + bars[3].width, 365)
        XCTAssertEqual(LedgerEventSkyline.hit(bars, x: 160), "long")
        XCTAssertEqual(LedgerEventSkyline.hit(bars, x: 300), "end")
        XCTAssertNil(LedgerEventSkyline.hit([], x: 0))
    }

    func testManyEventsStayInsideTheChart() {
        let events = (0..<60).map { dated("e\($0)", LedgerEventDay.text(LedgerEventDay.number("2026-12-01")! + $0 % 30), nil, expense: 1) }
        let bars = LedgerEventSkyline.bars(events, year: 2026, currency: "CNY", today: "2026-12-31", width: 300, height: 80)
        XCTAssertEqual(bars.count, 60)
        XCTAssertTrue(bars.allSatisfy { $0.x > -1 && $0.x + $0.width <= 300.001 && $0.width > 0 })
    }

    func testRhythmFillsEmptyDaysAndJoinsLongEvents() {
        let days = event(trip).days
        let daily = LedgerEventRhythm.columns(days, from: "2026-03-27", through: "2026-03-30", unit: .day, currency: "CNY")
        XCTAssertEqual(daily.map(\.spend), [0, 100, 200, 300])
        let months = LedgerEventRhythm.columns(days, from: "2026-02-10", through: "2026-04-10", unit: .month, currency: "CNY")
        XCTAssertEqual(months.map(\.start), ["2026-02-10", "2026-03-01", "2026-04-01"])
        XCTAssertEqual(months.map(\.end), ["2026-02-28", "2026-03-31", "2026-04-10"])
        XCTAssertEqual(months.map(\.spend), [8_000, 1_000, 1_100])
        XCTAssertEqual(months.map(\.count), [2, 4, 2])
        let weeks = LedgerEventRhythm.columns(days, from: "2026-03-28", through: "2026-04-05", unit: .week, currency: "CNY")
        XCTAssertEqual(weeks.map(\.end), ["2026-04-03", "2026-04-05"])
        XCTAssertEqual([6, 31, 32, 182, 183].map(LedgerEventRhythm.unit), [.day, .day, .week, .week, .month])
    }

    // MARK: Diary

    private func document(_ date: String) -> LedgerDocument {
        LedgerDocument(date: date, account: "Expenses:Food", path: "documents/\(date).pdf", tags: ["tokyo-trip"], links: [],
                       sourceFile: nil, sourceLine: nil, exists: true, bytes: 1, transactions: [])
    }

    func testDiaryReadsFromTheBeginningWithEachDaysDocuments() throws {
        let rows = trip + [row(20, "2026-04-20")]
        let event = event(rows, record: record())
        let groups = LedgerEventDiaryGroup.groups(event, transactions: rows.sorted { $0.date > $1.date },
            documents: [document("2026-02-13"), document("2026-03-29"), document("2026-05-01")], isWhole: true)
        XCTAssertEqual(groups.map(\.id), ["before", "2026-03-28", "2026-03-29", "2026-03-30", "2026-03-31", "2026-04-01", "2026-04-02", "after"])
        XCTAssertEqual(groups[0].transactions.map(\.date), ["2026-02-11", "2026-02-14"])
        XCTAssertEqual(groups[0].documents.count, 1)
        XCTAssertEqual(groups[2].documents.count, 1)
        XCTAssertEqual(groups[2].kind, .day(number: 2))
        XCTAssertEqual(groups[0].spend(event, currency: "CNY"), 8_000)
        XCTAssertEqual(groups[7].last, "2026-05-01")
    }

    func testAPageOfALongDiaryStaysNewestFirstAndKeepsWholeTotals() {
        let event = event(trip, record: record())
        let page = Array(trip.sorted { $0.date > $1.date }.prefix(3))
        let groups = LedgerEventDiaryGroup.groups(event, transactions: page, documents: [document("2026-02-13"), document("2026-04-01")], isWhole: false)
        XCTAssertEqual(groups.map(\.id), ["2026-04-02", "2026-04-01", "2026-03-31"])
        XCTAssertEqual(groups[1].documents.count, 1)
        XCTAssertEqual(groups[0].spend(event, currency: "CNY"), 600)
        XCTAssertEqual(LedgerEventDiaryGroup.groups(event, transactions: [], documents: [document("2026-04-01")], isWhole: false), [])
    }

    func testATagsDiaryHasNoDayNumbers() {
        var long = record()
        long.kind = .tag
        let groups = LedgerEventDiaryGroup.groups(event(trip, record: long), transactions: trip.reversed(), documents: [], isWhole: true)
        XCTAssertEqual(groups.count, 8)
        XCTAssertTrue(groups.allSatisfy { $0.kind == .day(number: nil) })
    }

    // MARK: Repository

    private actor IdleEngine: LocalLedgerEngine {
        func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data { Data("{}".utf8) }
    }

    private func repository() async throws -> LocalLedgerRepository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Events-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let catalog = LocalLedgerCatalog(rootDirectory: root, engine: IdleEngine(), validator: { _, _ in })
        return catalog.repository(for: try await catalog.create(name: "Events fixture"))
    }

    func testAnEventIsWrittenIncludedAndRemovedInOneRevisionEach() async throws {
        let repository = try await repository()
        let empty = try await repository.events()
        XCTAssertEqual(empty.records, [])
        try await repository.saveEvent(record(), isNew: true)
        let saved = try await repository.events()
        XCTAssertEqual(saved.records, [record()])
        XCTAssertNotEqual(saved.revisionID, empty.revisionID)
        let index = try await repository.readFile(path: "beanpilot/index.bean")
        XCTAssertTrue(index.text.contains(#"include "events.bean""#))
        do {
            try await repository.saveEvent(record(name: "again"), isNew: true)
            XCTFail("A second event took the tag")
        } catch { XCTAssertEqual(error as? LedgerEventError, .tagTaken("tokyo-trip")) }
        let unchanged = try await repository.events()
        XCTAssertEqual(unchanged, saved)
        try await repository.saveEvent(record(name: "东京 2026"))
        let renamed = try await repository.events()
        XCTAssertEqual(renamed.records.map(\.name), ["东京 2026"])
        try await repository.removeEvent(tag: "tokyo-trip")
        let removed = try await repository.events()
        XCTAssertEqual(removed.records, [])
        let after = try await repository.readFile(path: "beanpilot/index.bean")
        XCTAssertEqual(after.text.components(separatedBy: #"include "events.bean""#).count, 2)
    }
}
