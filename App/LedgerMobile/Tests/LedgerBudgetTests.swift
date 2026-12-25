import XCTest
@testable import LedgerMobile

/// 预算: what the page counts from the engine's reply, and how a change is
/// written into the ledger's files.
final class LedgerBudgetTests: XCTestCase {
    private func line(_ account: String, _ amount: Int, _ spending: [Int], valued: Bool = true, currency: String = "CNY") -> LedgerBudgetLine {
        LedgerBudgetLine(account: account, amount: amount, valued: valued, number: LedgerBudgetInput.number(minorUnits: amount),
                         nativeCurrency: currency, spending: spending)
    }

    private func report(_ budgets: [LedgerBudgetLine], accounts: [LedgerBudgetSpending] = [], firstMonth: String = "2025-01") -> LedgerBudgetReport {
        LedgerBudgetReport(month: "2026-12", currency: "CNY", months: ["2026-07", "2026-08", "2026-09", "2026-10", "2026-11", "2026-12"],
                           firstMonth: firstMonth, budgets: budgets, unbudgeted: [], accounts: accounts, projected: nil, sources: [], ignored: 0)
    }

    private func rule(_ name: String, _ amount: String, to account: String, start: String, next: String,
                      unit: LedgerRecurringUnit = .month) -> LedgerRecurringRule {
        LedgerRecurringRule(id: name, name: name, start: start, unit: unit, next: next, amount: amount, currency: "CNY",
                            fromAccount: "Assets:Bank", toAccount: account)
    }

    // MARK: Months

    func testMonthArithmetic() {
        XCTAssertEqual(LedgerBudgetMonth.shifted("2026-12", by: 1), "2027-01")
        XCTAssertEqual(LedgerBudgetMonth.shifted("2026-01", by: -1), "2025-12")
        XCTAssertEqual(LedgerBudgetMonth.last("2028-02"), "2028-02-29")
        XCTAssertEqual(LedgerBudgetMonth.last("2026-12"), "2026-12-31")
    }

    // MARK: The page

    func testFixedBudgetsAreTheOnesRecurringEntriesFill() throws {
        let budgets = [line("Expenses:Home", 450000, [450000]), line("Expenses:Food", 240000, [196200]),
                       line("Expenses:Subscriptions", 20000, [16800])]
        let rules = [rule("Rent", "4500", to: "Expenses:Home:Rent", start: "2025-01-01", next: "2027-01-01"),
                     rule("Music", "168", to: "Expenses:Subscriptions", start: "2025-01-31", next: "2026-12-31"),
                     rule("Fruit", "100", to: "Expenses:Food", start: "2025-01-05", next: "2027-01-05")]
        let overview = LedgerBudgetOverview(report: report(budgets), rules: rules, today: "2026-12-24")
        XCTAssertEqual(overview.everyday.map(\.account), ["Expenses:Food"])
        XCTAssertEqual(overview.fixed.map(\.line.account), ["Expenses:Home", "Expenses:Subscriptions"])
        XCTAssertEqual(overview.fixed.map(\.paid), ["2026-12-01", nil])
        XCTAssertEqual(overview.fixed.map(\.pending), [0, 1])
        XCTAssertEqual(overview.fixed.first?.ruleNames, ["Rent"])
    }

    func testAWeeklyEntryCountsEveryPeriodOfTheMonthAndALaterOneNone() {
        let budgets = [line("Expenses:Class", 40000, [0]), line("Expenses:Gym", 10000, [0])]
        let rules = [rule("Class", "100", to: "Expenses:Class", start: "2026-12-01", next: "2026-12-15", unit: .week),
                     rule("Gym", "100", to: "Expenses:Gym", start: "2027-01-01", next: "2027-01-01")]
        let overview = LedgerBudgetOverview(report: report(budgets), rules: rules, today: "2026-12-10")
        XCTAssertEqual(overview.fixed.map(\.line.account), ["Expenses:Class"])
        XCTAssertEqual(overview.fixed.first?.pending, 3) // 15, 22, 29
        XCTAssertEqual(overview.fixed.first?.paid, "2026-12-08")
    }

    func testWhatIsLeftADayLeavesOutWhatFixedEntriesStillNeed() {
        let budgets = [line("Expenses:Food", 100000, [20000]), line("Expenses:Home", 450000, [0])]
        let rules = [rule("Rent", "4500", to: "Expenses:Home", start: "2025-01-28", next: "2026-12-28")]
        let overview = LedgerBudgetOverview(report: report(budgets), rules: rules, today: "2026-12-24")
        XCTAssertEqual(overview.remaining, 530000)
        XCTAssertEqual(overview.daysLeft, 8)
        XCTAssertEqual(overview.perDay, 10000)
        XCTAssertEqual(try XCTUnwrap(overview.progress), 24.0 / 31, accuracy: 0.0001)
    }

    func testAPastMonthHasNoTodayAndAnUnpricedBudgetIsNotAddedUp() {
        let budgets = [line("Expenses:Food", 100000, [120000]), line("Expenses:Trip", 0, [5000], valued: false, currency: "XYZ"),
                       line("Expenses:Fun", 50000, [10000])]
        let overview = LedgerBudgetOverview(report: report(budgets), rules: [], today: "2027-01-02")
        XCTAssertNil(overview.progress)
        XCTAssertNil(overview.perDay)
        XCTAssertEqual(overview.total, 150000)
        XCTAssertEqual(overview.used, 130000)
        XCTAssertEqual(overview.everyday.map(\.account), ["Expenses:Food", "Expenses:Fun", "Expenses:Trip"])
        XCTAssertTrue(overview.everyday[0].isOver)
        XCTAssertFalse(overview.everyday[2].isOver)
    }

    func testAttentionIsWhatIsOverThenWhatIsAheadOfTheDays() {
        let budgets = [line("Expenses:Food", 100000, [90000]), line("Expenses:Fun", 50000, [60000]), line("Expenses:Gift", 20000, [2000]),
                       line("Expenses:Home", 450000, [470000]), line("Expenses:Trip", 0, [5000], valued: false, currency: "XYZ")]
        let rules = [rule("Rent", "4500", to: "Expenses:Home", start: "2025-01-01", next: "2027-01-01")]
        let overview = LedgerBudgetOverview(report: report(budgets), rules: rules, today: "2026-12-16")
        XCTAssertEqual(overview.ranked.map(\.account), ["Expenses:Home", "Expenses:Fun", "Expenses:Food", "Expenses:Gift"])
        XCTAssertEqual(overview.attention.map(\.account), ["Expenses:Home", "Expenses:Fun", "Expenses:Food"])
    }

    func testTheOverviewCardFollowsTheShownRange() {
        func shown(_ range: LedgerDateRange) -> String? { LedgerBudgetMonth.shown(in: range, today: "2026-12-24") }
        XCTAssertEqual(shown(.month(year: 2026, month: 12)), "2026-12")
        XCTAssertEqual(shown(.month(year: 2026, month: 10)), "2026-10")
        XCTAssertNil(shown(.month(year: 2027, month: 1)))
        XCTAssertEqual(shown(.year(year: 2026)), "2026-12")
        XCTAssertNil(shown(.quarter(year: 2026, quarter: 3)))
    }

    // MARK: 超支提醒

    func testAnAlertComesOnceWhenSpendingTakesABudgetOver() {
        func look(_ budgets: [LedgerBudgetLine], after last: LedgerBudgetAlerts.State?) -> (state: LedgerBudgetAlerts.State, fresh: Int) {
            LedgerBudgetAlerts.look(at: LedgerBudgetOverview(report: report(budgets), rules: [], today: "2026-12-24"), last: last)
        }
        let under = look([line("Expenses:Food", 100000, [90000]), line("Expenses:Fun", 50000, [50000])], after: nil)
        XCTAssertEqual(under.fresh, 0)
        let over = look([line("Expenses:Food", 100000, [100001]), line("Expenses:Fun", 50000, [50000])], after: under.state)
        XCTAssertEqual(over.fresh, 1)
        // More spending on the same one is not said again.
        let more = look([line("Expenses:Food", 100000, [120000]), line("Expenses:Fun", 50000, [50000])], after: over.state)
        XCTAssertEqual(more.fresh, 0)
        // A refund brings it back under; the next time over is news.
        let back = look([line("Expenses:Food", 100000, [99000])], after: more.state)
        XCTAssertEqual(look([line("Expenses:Food", 100000, [101000])], after: back.state).fresh, 1)
        // A budget cut below what is spent, or a new one already over, is the user's own doing.
        XCTAssertEqual(look([line("Expenses:Food", 80000, [90000]), line("Expenses:New", 100, [200])], after: under.state).fresh, 0)
        // A new month, or the first look, says what is over.
        let old = LedgerBudgetAlerts.State(month: "2026-11", used: [:], over: ["Expenses:Food"])
        XCTAssertEqual(look([line("Expenses:Food", 100000, [120000])], after: old).fresh, 1)
    }

    func testTheAlertNamesNoCategoryAndOpensTheBudget() {
        let occurrence = LedgerBudgetAlerts.occurrence(count: 2, now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertTrue(occurrence.body.contains("2"))
        XCTAssertTrue(occurrence.id.hasPrefix(LedgerReminderNotification.identifierPrefix))
        XCTAssertEqual(LedgerExternalRoute.parse(occurrence.url), .budget)
    }

    // MARK: Widget

    func testTheWidgetWorksOutTheDayItself() throws {
        let budgets = [line("Expenses:Food", 100000, [20000]), line("Expenses:Home", 450000, [0]), line("Expenses:Fun", 50000, [60000])]
        let rules = [rule("Rent", "4500", to: "Expenses:Home", start: "2025-01-28", next: "2026-12-28")]
        let overview = LedgerBudgetOverview(report: report(budgets), rules: rules, today: "2026-12-24")
        let widget = LedgerWidgetSnapshotBuilder.budget(overview, accounts: [])
        XCTAssertEqual(widget.categories.map(\.account), ["Expenses:Fun", "Expenses:Food"])
        XCTAssertEqual(widget.reserved, 450000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func day(_ text: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: text + "T12:00:00Z")) }
        XCTAssertEqual(widget.perDay(now: try day("2026-12-24"), calendar: calendar), overview.perDay)
        XCTAssertEqual(widget.perDay(now: try day("2026-12-31"), calendar: calendar), 70000)
        XCTAssertNil(widget.perDay(now: try day("2027-01-01"), calendar: calendar))
    }

    func testSuggestionsAreRoundedAveragesOfFirstLevelCategories() {
        let accounts = [LedgerBudgetSpending(account: "Expenses:Food", spending: [0, 0, 240000, 230100, 250000, 99]),
                        LedgerBudgetSpending(account: "Expenses:Food:Lunch", spending: [0, 0, 100, 100, 100, 99]),
                        LedgerBudgetSpending(account: "Expenses:Fun", spending: [0, 0, 0, 44000, 45000, 99]),
                        LedgerBudgetSpending(account: "Expenses:New", spending: [0, 0, 0, 0, 0, 5000])]
        XCTAssertEqual(report([], accounts: accounts).suggestions,
                       [.init(account: "Expenses:Food", amount: 250000), .init(account: "Expenses:Fun", amount: 30000)])
        // Months before the ledger began are not zeros.
        XCTAssertEqual(report([], accounts: accounts, firstMonth: "2026-10").suggestions.last, .init(account: "Expenses:Fun", amount: 45000))
        XCTAssertEqual(report([], accounts: accounts, firstMonth: "2026-12").suggestions, [])
    }

    func testBreakdownLeavesOutNestedBudgetsAndNamesTheRest() {
        let food = line("Expenses:Food", 240000, [0, 0, 0, 0, 0, 90000])
        let accounts = [LedgerBudgetSpending(account: "Expenses:Food", spending: [100000]),
                        LedgerBudgetSpending(account: "Expenses:Food:Out", spending: [70000]),
                        LedgerBudgetSpending(account: "Expenses:Food:Out:Coffee", spending: [10000]),
                        LedgerBudgetSpending(account: "Expenses:Food:Market", spending: [25000])]
        let report = report([food, line("Expenses:Food:Out:Coffee", 5000, [10000])], accounts: accounts)
        XCTAssertEqual(report.breakdown(of: food).map(\.account), ["Expenses:Food:Out", "Expenses:Food:Market", "Expenses:Food"])
        XCTAssertEqual(report.breakdown(of: food).map(\.current), [60000, 25000, 5000])
    }

    // MARK: Amounts

    func testTypedAmounts() {
        XCTAssertEqual(LedgerBudgetInput.number("2,400", decimalSeparator: "."), "2400.00")
        XCTAssertEqual(LedgerBudgetInput.number("12,5", decimalSeparator: ","), "12.50")
        XCTAssertEqual(LedgerBudgetInput.number(" "), "0.00")
        XCTAssertNil(LedgerBudgetInput.number("-5"))
        XCTAssertNil(LedgerBudgetInput.number("abc"))
        XCTAssertEqual(LedgerBudgetInput.field("2400.00"), "2400")
        XCTAssertEqual(LedgerBudgetInput.field("12.5"), "12.50")
    }

    // MARK: Files

    private let target = LedgerBudgetFile.path

    private func change(_ account: String, _ number: String, was previous: String? = nil) -> LedgerBudgetChange {
        LedgerBudgetChange(account: account, number: number, currency: "CNY", previous: previous.map { .init(number: $0, currency: "CNY") })
    }

    private func apply(_ changes: [LedgerBudgetChange], _ scope: LedgerBudgetScope, to texts: [String: String]) -> [String: String] {
        var files = texts.mapValues { LedgerBudgetFile(text: $0) }
        LedgerBudgetFile.apply(changes, month: "2026-12", scope: scope, files: &files, target: target)
        return files.mapValues(\.text)
    }

    func testOnwardReplacesThisMonthAndLaterAndKeepsTheRest() {
        let main = """
        ; mine
        2026-01-01 custom "budget" Expenses:Food "monthly" 2000.00 CNY
        2026-12-15 custom "budget" Expenses:Food "monthly" 2100.00 CNY ; note
          kept: "with it"
        2026/12/01 custom "budget" Expenses:Food:Lunch "monthly" 500.00 CNY
        2027-01-01 custom "budget" Expenses:Food "monthly" 2200.00 CNY
        2026-12-01 custom "budget" Expenses:Food "yearly" 9000.00 CNY

        """
        let result = apply([change("Expenses:Food", "2400.00", was: "2100.00")], .onward, to: ["main.bean": main, target: ""])
        XCTAssertEqual(result["main.bean"], """
        ; mine
        2026-01-01 custom "budget" Expenses:Food "monthly" 2000.00 CNY
        2026/12/01 custom "budget" Expenses:Food:Lunch "monthly" 500.00 CNY
        2026-12-01 custom "budget" Expenses:Food "yearly" 9000.00 CNY

        """)
        XCTAssertEqual(result[target], "2026-12-01 custom \"budget\" Expenses:Food \"monthly\" 2400.00 CNY\n")
    }

    func testOneMonthGoesBackTheMonthAfter() {
        let before = "2026-01-01 custom \"budget\" Expenses:Food \"monthly\" 2000.00 CNY\n"
        let once = apply([change("Expenses:Food", "2400.00", was: "2000.00"), change("Expenses:Gift", "300.00")], .month, to: [target: before])
        XCTAssertEqual(once[target], before + """
        2026-12-01 custom "budget" Expenses:Food "monthly" 2400.00 CNY
        2027-01-01 custom "budget" Expenses:Food "monthly" 2000.00 CNY
        2026-12-01 custom "budget" Expenses:Gift "monthly" 300.00 CNY
        2027-01-01 custom "budget" Expenses:Gift "monthly" 0.00 CNY

        """)
        // Again: January keeps the amount from before both changes.
        let twice = apply([change("Expenses:Food", "2600.00", was: "2400.00")], .month, to: [target: once[target] ?? ""])
        XCTAssertEqual(twice[target]?.components(separatedBy: "2027-01-01 custom \"budget\" Expenses:Food \"monthly\" 2000.00 CNY").count, 2)
        XCTAssertFalse(twice[target]?.contains("2400.00") ?? true)
    }

    func testLineEndingsStay() {
        var file = LedgerBudgetFile(text: "; a\r\n; b")
        file.append(month: "2026-12", account: "Expenses:Food", number: "1.00", currency: "CNY")
        XCTAssertEqual(file.text, "; a\r\n; b\r\n2026-12-01 custom \"budget\" Expenses:Food \"monthly\" 1.00 CNY\r\n")
    }

    // MARK: Repository

    private actor Engine: LocalLedgerEngine {
        func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data { Data("{}".utf8) }
    }

    func testSavingWritesTheAppsFileIncludesItAndChangesOnesByHandInPlace() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Budget-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let catalog = LocalLedgerCatalog(rootDirectory: root, engine: Engine(), validator: { _, _ in })
        let repository = catalog.repository(for: try await catalog.create(name: "Budget fixture"))
        let current = try await repository.workspace.currentRevision()
        let main = "include \"transactions/2026/12.bean\"\ninclude \"plan.bean\"\n"
        _ = try await repository.workspace.commit(expectedRevisionID: current?.id, changes: [
            .write(Data(main.utf8), to: "main.bean"), .write(Data(), to: "transactions/2026/12.bean"),
            .write(Data("; plan\n2026-12-01 custom \"budget\" Expenses:Food \"monthly\" 1.00 CNY\n".utf8), to: "plan.bean"),
        ]) { _ in }
        try await repository.saveBudgets([change("Expenses:Food", "2400.00", was: "1.00")], month: "2026-12", scope: .onward,
                                         sources: ["plan.bean", "../outside.bean"])
        let texts = try await repository.workspace.withCurrentSnapshot { _, root in
            try ["main.bean", "plan.bean", "budgets.bean"].map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }
        }
        XCTAssertEqual(texts, [main + "include \"budgets.bean\"\n", "; plan\n",
                               "2026-12-01 custom \"budget\" Expenses:Food \"monthly\" 2400.00 CNY\n"])
    }
}
