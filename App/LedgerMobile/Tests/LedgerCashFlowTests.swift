import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerCashFlowTests: XCTestCase {
    private func item(_ date: String, _ amount: Int, _ source: LedgerCashFlowItem.Source = .recurring, key: String = "k") -> LedgerCashFlowItem {
        LedgerCashFlowItem(date: date, name: "Item", amount: amount, source: source, key: key)
    }

    private func report(past: [Int] = [1_200, 1_000], _ flows: [LedgerCashFlowItem], daily: Int = 0) -> LedgerCashFlowReport {
        LedgerCashFlowReport(date: "2026-12-28", currency: "CNY", accounts: [], past: past, flows: flows, cards: [], found: [], planned: [],
                             daily: LedgerCashFlowDaily(days: Array(repeating: daily, count: 90), parts: [], history: 90), ignored: 0)
    }

    private func settings(line: Int? = nil) -> LedgerCashFlowSettings { LedgerCashFlowSettings(line: line, lineCurrency: "CNY") }

    // MARK: Forecast

    func testTheBalanceRunsThroughEveryFlowAndDay() {
        let forecast = LedgerCashFlowForecast(report([item("2026-12-30", -500), item("2027-01-02", 2_000), item("2027-02-20", -9_000)], daily: 10),
                                              settings: settings(line: 600), span: 30)
        XCTAssertEqual(forecast.days.count, 31)
        XCTAssertEqual(forecast.days.prefix(6).map(\.balance), [1_000, 990, 480, 470, 460, 2_450])
        XCTAssertEqual(forecast.lowest.date, "2027-01-01")
        XCTAssertTrue(forecast.isShort)
        XCTAssertEqual(forecast.dip?.date, "2026-12-30")
        XCTAssertEqual(forecast.recovery?.date, "2027-01-02")
        XCTAssertEqual(forecast.items.count, 2, "what is past the span is left out")
        XCTAssertEqual(forecast.past.map(\.date), ["2026-12-27"])
        XCTAssertEqual(forecast.change(on: forecast.days[0]), -200)
        XCTAssertEqual(forecast.spending(on: forecast.days[1]), 10)
        XCTAssertEqual(forecast.day(-1)?.balance, 1_200)
        XCTAssertNil(forecast.day(31))
    }

    func testWithoutALineItWarnsOnlyBelowZero() {
        let flows = [item("2026-12-30", -900)]
        XCTAssertFalse(LedgerCashFlowForecast(report(flows), settings: settings(), span: 30).isShort)
        XCTAssertTrue(LedgerCashFlowForecast(report(flows + flows), settings: settings(), span: 30).isShort)
        // A line in another currency says nothing about this one.
        XCTAssertNil(LedgerCashFlowForecast(report(flows), settings: LedgerCashFlowSettings(line: 500, lineCurrency: "USD"), span: 30).line)
        // Under the line already: there is no day it goes under.
        XCTAssertNil(LedgerCashFlowForecast(report(flows), settings: settings(line: 5_000), span: 30).dip)
    }

    func testSkippedAndReplacedSumsAreLeftOut() {
        let flows = [item("2026-12-30", -100, .found, key: "gym"), item("2026-12-31", -200, .planned, key: "a")]
        var chosen = settings()
        chosen.skipped = ["gym", "a"]
        XCTAssertEqual(LedgerCashFlowForecast(report(flows), settings: chosen, span: 30).items.map(\.key), ["a"])
        let moved = LedgerCashFlowForecast(report(flows), settings: settings(), span: 30, extra: item("2026-12-29", -700, .planned, key: "a"))
        XCTAssertEqual(moved.items.map(\.amount), [-700, -100])
        XCTAssertEqual(moved.lowest.balance, 200)
        // One that is late is taken for tomorrow.
        let late = LedgerCashFlowForecast(report(flows), settings: settings(), span: 30, extra: item("2026-12-20", -700, .planned, key: "a"))
        XCTAssertEqual(late.items.first?.date, "2026-12-29")
    }

    // MARK: What the page draws

    func testTheCurveKeepsToTheDays() {
        let curve = LedgerCashFlowCurve(first: -1, values: [100, 100, 40, 400, 390])
        XCTAssertEqual((-1...3).map { curve.value(at: Double($0)) }, [100, 100, 40, 400, 390])
        for step in 0..<40 {
            let day = -1 + Double(step) / 10, index = step / 10
            let ends = [curve.values[index], curve.values[index + 1]].sorted()
            XCTAssertTrue((ends[0] - 0.001...ends[1] + 0.001).contains(curve.value(at: day)), "past its days at \(day)")
        }
        // Outside the days it stays at the nearest one.
        XCTAssertEqual(curve.value(at: -9), 100)
        XCTAssertEqual(curve.value(at: 9), 390)
        XCTAssertEqual(LedgerCashFlowCurve(first: 0, values: [7]).value(at: 3), 7)
    }

    func testTheScreenSumsAndGroupsTheSpan() {
        let flows = [item("2026-12-30", -500), item("2026-12-30", 2_000), item("2027-01-02", 1_900), item("2027-01-20", 300), item("2027-02-20", -9_000)]
        let screen = LedgerCashFlowScreen(report(flows, daily: 10), settings: settings(line: 600), span: 30)
        XCTAssertEqual(screen.summary, LedgerCashFlowSummary(income: 4_200, fixed: 500, spending: 300))
        XCTAssertEqual(screen.groups.map(\.id), [2, 5, 23])
        XCTAssertEqual(screen.groups.map(\.items.count), [2, 1, 1])
        XCTAssertEqual(screen.groups.map(\.startsMonth), [true, true, false])
        XCTAssertEqual(screen.tags.map(\.offset), [2], "a name needs room, and a small sum has none")
        XCTAssertEqual(screen.highest, screen.groups.map(\.day.balance).max())
        // Every span has the same curve, and its own view of it.
        let longest = LedgerCashFlowScreen(report(flows, daily: 10), settings: settings(line: 600), span: 90)
        XCTAssertEqual(screen.curve, longest.curve)
        XCTAssertEqual(screen.curve.last, 90)
        XCTAssertEqual([screen.viewport.first, screen.viewport.last, longest.viewport.last], [-1, 30, 90])
        XCTAssertLessThan(screen.viewport.low, 600)
        XCTAssertLessThan(longest.viewport.low, screen.viewport.low)
    }

    func testReportDecodesWhatTheEngineSends() throws {
        let json = #"""
        {"date":"2026-12-28","currency":"CNY","accounts":[{"account":"Assets:Cash","label":"现金","balance":5,"counted":true}],"past":[5],
        "flows":[{"date":"2026-12-29","name":"Card","amount":-3,"source":"card","key":"Liabilities:Card","basis":"billed","due":"2026-12-25"},
        {"date":"2027-01-01","name":"Rent","amount":-3,"source":"recurring","key":"r"}],
        "cards":[{"account":"Liabilities:Card","label":"Card","dueDay":5,"dueFrom":"default","counted":true}],
        "found":[{"key":"k","name":"Video","account":"Expenses:Fun","amount":-25,"day":5}],
        "planned":[{"id":"a","name":"Trip","date":"2027-01-05","yearly":false,"currency":"CNY","amount":-9,"added":"","state":"waiting"}],
        "daily":{"days":[1,2],"parts":[{"budget":"","name":"","accounts":[],"amount":1}],"history":90},"ignored":1}
        """#
        let report = try JSONDecoder().decode(LedgerCashFlowReport.self, from: Data(json.utf8))
        XCTAssertEqual(report.flows[0].basis, .billed)
        XCTAssertEqual(report.cards[0].dueFrom, .default)
        XCTAssertFalse(report.daily.byBudget)
        XCTAssertEqual(LedgerCashFlowDraft(report.planned[0]).signed, -9)
    }

    func testSettingsAreKeptForEachLedger() throws {
        let suite = "LedgerCashFlowTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = UUID()
        let chosen = LedgerCashFlowSettings(line: 400_000, lineCurrency: "CNY", accounts: ["Assets:Cash"], skipped: ["gym"])
        chosen.save(ledger, defaults: defaults)
        XCTAssertEqual(LedgerCashFlowSettings.load(ledger, defaults: defaults), chosen)
        XCTAssertEqual(LedgerCashFlowSettings.load(UUID(), defaults: defaults), LedgerCashFlowSettings())
    }

    // MARK: File

    private var insurance: LedgerCashFlowDraft {
        LedgerCashFlowDraft(id: "a1", name: " Car \"A\"\n insurance ", amount: 260_000, currency: "CNY", date: "2027-01-28", yearly: true, added: "2026-12-28")
    }

    func testPlannedEntriesAreAddedChangedAndRemovedInPlace() throws {
        var file = LedgerCashFlowFile(text: "; mine\n")
        try file.save(insurance, replacing: false)
        let bonus = LedgerCashFlowDraft(id: "b2", name: "Bonus", amount: 50, currency: "CNY", isIncome: true, date: "2027-02-01")
        try file.save(bonus, replacing: false)
        XCTAssertEqual(file.text, """
        ; mine
        2027-01-28 custom "cash-flow" "a1" "Car \\"A\\" insurance" -2600.00 CNY
          added: 2026-12-28
          every: "1 year"
        2027-02-01 custom "cash-flow" "b2" "Bonus" 0.50 CNY

        """)
        var changed = insurance
        (changed.name, changed.date, changed.yearly) = ("Insurance", "2027-01-30", false)
        file = LedgerCashFlowFile(text: file.text.replacingOccurrences(of: "  added:", with: "  note: \"by hand\"\n  added:"))
        try file.save(changed, replacing: true)
        XCTAssertEqual(file.lines[1...4], ["2027-01-30 custom \"cash-flow\" \"a1\" \"Insurance\" -2600.00 CNY", "  added: 2026-12-28", "  note: \"by hand\"",
                                           "2027-02-01 custom \"cash-flow\" \"b2\" \"Bonus\" 0.50 CNY"])
        try file.remove(id: "a1")
        XCTAssertEqual(file.lines.count, 2)
        XCTAssertThrowsError(try file.remove(id: "a1")) { XCTAssertEqual($0 as? LedgerCashFlowFile.Failure, .missing) }
        XCTAssertThrowsError(try file.save(insurance, replacing: true))
    }

    func testADraftNeedsANameAnAmountAndADay() {
        XCTAssertTrue(insurance.isComplete)
        for change: (inout LedgerCashFlowDraft) -> Void in [{ $0.name = " \n" }, { $0.amount = 0 }, { $0.date = "" }] {
            var draft = insurance
            change(&draft)
            XCTAssertFalse(draft.isComplete)
        }
    }

    // MARK: Reminder

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = LedgerDateRange.parse("2026-12-28").map { TimeZone.current.secondsFromGMT(for: $0) }.flatMap { TimeZone(secondsFromGMT: $0) } ?? .current
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))! }

    func testOneNoticeThreeDaysBeforeTheDip() {
        typealias Reminders = LedgerCashFlowReminders
        let state = Reminders.next(dip: "2026-12-31", last: nil, now: date(20, 12), calendar: calendar)
        XCTAssertEqual(state, .init(dip: "2026-12-31", fire: date(28, 9)))
        let occurrences = Reminders.contribution(state, now: date(20, 12)).occurrences
        XCTAssertEqual(occurrences.map(\.fireDate), [date(28, 9)])
        XCTAssertEqual(occurrences.first.flatMap { LedgerExternalRoute.parse($0.url) }, .cashFlow)
        // It moves with the forecast until it was sent, and goes when the dip does.
        XCTAssertEqual(Reminders.next(dip: "2026-12-30", last: state, now: date(21, 12), calendar: calendar)?.fire, date(27, 9))
        XCTAssertNil(Reminders.next(dip: nil, last: state, now: date(21, 12), calendar: calendar))
        // Sent: the same dip, a day or two off, is not told again.
        XCTAssertEqual(Reminders.next(dip: "2026-12-30", last: state, now: date(28, 10), calendar: calendar), state)
        XCTAssertEqual(Reminders.next(dip: nil, last: state, now: date(28, 10), calendar: calendar), state)
        XCTAssertTrue(Reminders.contribution(state, now: date(28, 10)).occurrences.isEmpty)
        // Another dip is news.
        XCTAssertEqual(Reminders.next(dip: "2027-01-20", last: state, now: date(28, 10), calendar: calendar)?.dip, "2027-01-20")
        // Found late: at the next nine o'clock.
        XCTAssertEqual(Reminders.next(dip: "2026-12-30", last: nil, now: date(28, 10), calendar: calendar)?.fire, date(29, 9))
        XCTAssertEqual(Reminders.next(dip: "2026-12-30", last: nil, now: date(28, 8), calendar: calendar)?.fire, date(28, 9))
    }

    // MARK: Repository

    private actor Engine: LocalLedgerEngine {
        func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data { Data("{}".utf8) }
    }

    func testSavingWritesTheAppsFileAndIncludesIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CashFlow-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let catalog = LocalLedgerCatalog(rootDirectory: root, engine: Engine(), validator: { _, _ in })
        let repository = catalog.repository(for: try await catalog.create(name: "Cash flow fixture"))
        let current = try await repository.workspace.currentRevision()
        let main = "include \"transactions/2026/12.bean\"\n"
        _ = try await repository.workspace.commit(expectedRevisionID: current?.id, changes: [
            .write(Data(main.utf8), to: "main.bean"), .write(Data(), to: "transactions/2026/12.bean"),
        ]) { _ in }
        let draft = LedgerCashFlowDraft(id: "a1", name: "Trip", amount: 100, currency: "CNY", date: "2027-01-28")
        try await repository.editCashFlow { try $0.save(draft, replacing: false) }
        let texts = try await repository.workspace.withCurrentSnapshot { _, root in
            try ["main.bean", "cash-flow.bean"].map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }
        }
        XCTAssertEqual(texts, [main + "include \"cash-flow.bean\"\n", "2027-01-28 custom \"cash-flow\" \"a1\" \"Trip\" -1.00 CNY\n"])
    }
}
