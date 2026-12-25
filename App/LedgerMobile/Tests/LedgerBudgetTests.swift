import XCTest
@testable import LedgerMobile

/// 预算: what the page counts from the engine's reply, and how a change is
/// written into the ledger's files.
final class LedgerBudgetTests: XCTestCase {
    private func line(_ key: String, _ limit: Int, _ used: Int, period: LedgerBudgetPeriod = .monthly, start: String = "2026-12-01",
                      end: String = "2026-12-31", state: LedgerBudgetLine.State = .current, alert: Bool = true) -> LedgerBudgetLine {
        LedgerBudgetLine(key: key, plan: !key.hasPrefix("Expenses:"), name: key.hasPrefix("Expenses:") ? "" : key,
                         accounts: key.hasPrefix("Expenses:") ? [key] : [], period: period, start: start, end: end, state: state,
                         number: LedgerBudgetInput.number(minorUnits: limit), currency: "CNY", amount: limit, alert: alert, limit: limit, used: used)
    }

    private func report(_ budgets: [LedgerBudgetLine], accounts: [LedgerBudgetSpending] = [], firstMonth: String = "2025-01") -> LedgerBudgetReport {
        LedgerBudgetReport(date: "2026-12-24", currency: "CNY", months: ["2026-07", "2026-08", "2026-09", "2026-10", "2026-11", "2026-12"],
                           firstMonth: firstMonth, budgets: budgets, unbudgeted: [], accounts: accounts, sources: [], ignored: 0)
    }

    private func overview(_ budgets: [LedgerBudgetLine], rules: [LedgerRecurringRule] = [], today: String = "2026-12-24",
                          pinned: String? = nil) -> LedgerBudgetOverview {
        LedgerBudgetOverview(report: report(budgets), rules: rules, today: today, pinned: pinned)
    }

    private func rule(_ name: String, _ amount: String, to account: String, start: String, next: String,
                      unit: LedgerRecurringUnit = .month) -> LedgerRecurringRule {
        LedgerRecurringRule(id: name, name: name, start: start, unit: unit, next: next, amount: amount, currency: "CNY",
                            fromAccount: "Assets:Bank", toAccount: account)
    }

    // MARK: Periods

    func testPeriods() {
        func range(_ period: LedgerBudgetPeriod, _ day: String) -> [String] { [period.range(containing: day).start, period.range(containing: day).end] }
        XCTAssertEqual(range(.weekly, "2026-12-27"), ["2026-12-21", "2026-12-27"]) // a Sunday
        XCTAssertEqual(range(.monthly, "2028-02-10"), ["2028-02-01", "2028-02-29"])
        XCTAssertEqual(range(.monthly, "2026-12-10"), ["2026-12-01", "2026-12-31"])
        XCTAssertEqual(range(.quarterly, "2026-08-31"), ["2026-07-01", "2026-09-30"])
        XCTAssertEqual(range(.yearly, "2026-08-31"), ["2026-01-01", "2026-12-31"])
    }

    // MARK: The page

    func testFixedBudgetsAreTheOnesRecurringEntriesFill() throws {
        let rules = [rule("Rent", "4500", to: "Expenses:Home:Rent", start: "2025-01-01", next: "2027-01-01"),
                     rule("Music", "168", to: "Expenses:Subscriptions", start: "2025-01-31", next: "2026-12-31"),
                     rule("Class", "100", to: "Expenses:Class", start: "2026-12-01", next: "2026-12-15", unit: .week),
                     rule("Gym", "100", to: "Expenses:Gym", start: "2027-01-01", next: "2027-01-01"),
                     rule("Fruit", "100", to: "Expenses:Food", start: "2025-01-05", next: "2027-01-05")]
        func fixed(_ line: LedgerBudgetLine) -> LedgerBudgetFixed? { .of(line, rules: rules) }
        XCTAssertEqual(fixed(line("Expenses:Home", 450000, 0)), .init(ruleNames: ["Rent"], pending: 0, paid: "2026-12-01"))
        XCTAssertEqual(fixed(line("Expenses:Subscriptions", 20000, 0)), .init(ruleNames: ["Music"], pending: 1, paid: nil))
        XCTAssertEqual(fixed(line("Expenses:Class", 50000, 0)), .init(ruleNames: ["Class"], pending: 3, paid: "2026-12-08"))
        XCTAssertNil(fixed(line("Expenses:Gym", 10000, 0)))
        XCTAssertNil(fixed(line("Expenses:Food", 240000, 0)))
        XCTAssertNil(fixed(line("Expenses:Home", 1_350_000, 0, period: .quarterly, start: "2027-10-01", end: "2027-12-31"))?.paid)
        XCTAssertEqual(fixed(line("Expenses:Home", 1_350_000, 0, period: .quarterly, start: "2026-10-01"))?.pending, 0)
    }

    func testTheDayWithinAPeriod() throws {
        let week = LedgerBudgetEntry(line: line("打车", 12000, 5000, period: .weekly, start: "2026-12-21", end: "2026-12-27"), fixed: nil, today: "2026-12-24")
        XCTAssertEqual(week.daysLeft, 4)
        XCTAssertEqual(week.perDay, 1750)
        XCTAssertEqual(try XCTUnwrap(week.mark), 4.0 / 7, accuracy: 0.0001)
        XCTAssertFalse(week.needsAttention)
        let rent = LedgerBudgetEntry(line: line("Expenses:Home", 450000, 450000), fixed: .init(ruleNames: [], pending: 0, paid: nil), today: "2026-12-02")
        XCTAssertNil(rent.mark)
        XCTAssertFalse(rent.needsAttention)
        let later = LedgerBudgetEntry(line: line("香港", 400000, 0, period: .once, start: "2026-12-27", state: .upcoming), fixed: nil, today: "2026-12-24")
        XCTAssertNil(later.daysLeft)
    }

    func testTheLargestMonthlyBudgetLeadsUnlessOneIsPinned() {
        let budgets = [line("Expenses:Food", 240000, 100000), line("Expenses:Fun", 50000, 60000), line("Expenses:Gift", 20000, 18000),
                       line("数码", 600000, 100, period: .yearly, start: "2026-01-01"),
                       line("香港", 400000, 0, period: .once, start: "2026-12-27", state: .upcoming),
                       line("东京", 400000, 0, period: .once, start: "2026-10-01", end: "2026-10-05", state: .ended)]
        let shown = overview(budgets)
        XCTAssertEqual(shown.lead?.id, "Expenses:Food")
        XCTAssertEqual(shown.others.map(\.id), ["Expenses:Fun", "Expenses:Gift", "数码"])
        XCTAssertEqual(shown.attention.map(\.id), ["Expenses:Fun", "Expenses:Gift"])
        XCTAssertEqual(shown.upcoming.map(\.id), ["香港"])
        XCTAssertEqual(shown.ended.map(\.id), ["东京"])
        XCTAssertEqual(overview(budgets, pinned: "Expenses:Gift").lead?.id, "Expenses:Gift")
        // One that is over, or gone, cannot lead.
        XCTAssertEqual(overview(budgets, pinned: "东京").lead?.id, "Expenses:Food")
    }

    func testMonthlySubcategoriesCanBeMerged() {
        var named = line("Expenses:Fun:Games", 100, 0)
        named.name = "游戏"
        let groups = LedgerBudgetMerge.groups(report([
            line("Expenses:Food:Lunch", 100000, 0), line("Expenses:Food:Coffee", 20000, 0), line("Expenses:Home:Water", 5000, 0),
            line("Expenses:Gift", 10000, 0), line("Expenses:Gift:Wedding", 10000, 0), line("Expenses:Gift:Birthday", 10000, 0),
            named, line("Expenses:Fun:Films", 100, 0),
        ]))
        XCTAssertEqual(groups.map(\.account), ["Expenses:Food"])
        XCTAssertEqual(groups.first?.amount, 120000)
    }

    func testAnEntryCountsByTagAccountAndCategory() {
        func entry(_ account: String, tags: [String], from: String) -> LedgerTransaction {
            LedgerTransaction(date: "2026-12-02", payee: "", narration: "", tags: tags,
                              postings: [LedgerPosting(account: account, amount: 100, currency: "CNY"), LedgerPosting(account: from, amount: -100, currency: "CNY")],
                              source: .init(file: "a.bean", line: 1))
        }
        var trip = line("旅行", 100, 0)
        trip.tags = ["trip"]
        trip.paidFrom = ["Liabilities:Card"]
        XCTAssertTrue(trip.takes(entry("Expenses:Food", tags: ["#trip"], from: "Liabilities:Card:Gold")))
        XCTAssertFalse(trip.takes(entry("Expenses:Food", tags: [], from: "Liabilities:Card")))
        XCTAssertFalse(trip.takes(entry("Expenses:Food", tags: ["trip"], from: "Assets:Cash")))
        XCTAssertFalse(line("Expenses:Food", 1, 0).takes(entry("Expenses:Foodie", tags: [], from: "Assets:Cash")))
    }

    // MARK: 超支提醒

    func testAnAlertComesOnceWhenSpendingTakesABudgetOver() {
        func look(_ budgets: [LedgerBudgetLine], after last: LedgerBudgetAlerts.State?) -> (state: LedgerBudgetAlerts.State, fresh: Int) {
            LedgerBudgetAlerts.look(at: overview(budgets), last: last)
        }
        let under = look([line("Expenses:Food", 100000, 90000), line("Expenses:Fun", 50000, 50000)], after: nil)
        XCTAssertEqual(under.fresh, 0)
        let over = look([line("Expenses:Food", 100000, 100001), line("Expenses:Fun", 50000, 50000)], after: under.state)
        XCTAssertEqual(over.fresh, 1)
        // More spending on the same one is not said again.
        let more = look([line("Expenses:Food", 100000, 120000), line("Expenses:Fun", 50000, 50000)], after: over.state)
        XCTAssertEqual(more.fresh, 0)
        // A refund brings it back under; the next time over is news.
        let back = look([line("Expenses:Food", 100000, 99000)], after: more.state)
        XCTAssertEqual(look([line("Expenses:Food", 100000, 101000)], after: back.state).fresh, 1)
        // A budget cut below what is spent, a new one already over, or one with its alert off is not news.
        XCTAssertEqual(look([line("Expenses:Food", 80000, 90000), line("Expenses:New", 100, 200)], after: under.state).fresh, 0)
        XCTAssertEqual(look([line("Expenses:Food", 100000, 120000, alert: false)], after: under.state).fresh, 0)
        // A new period, or the first look, says what is over.
        let old = LedgerBudgetAlerts.State(budgets: ["Expenses:Food": .init(start: "2026-11-01", used: 200000, over: true)])
        XCTAssertEqual(look([line("Expenses:Food", 100000, 120000)], after: old).fresh, 1)
        XCTAssertEqual(look([line("Expenses:Food", 100000, 120000)], after: nil).fresh, 1)
    }

    func testTheAlertNamesNoCategoryAndOpensTheBudget() {
        let occurrence = LedgerBudgetAlerts.occurrence(count: 2, now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertTrue(occurrence.body.contains("2"))
        XCTAssertTrue(occurrence.id.hasPrefix(LedgerReminderNotification.identifierPrefix))
        XCTAssertEqual(LedgerExternalRoute.parse(occurrence.url), .budget)
    }

    // MARK: Widget

    func testTheWidgetWorksOutTheDayItself() throws {
        let shown = overview([line("Expenses:Food", 240000, 100000), line("打车", 12000, 5000, period: .weekly, start: "2026-12-21", end: "2026-12-27")])
        let widget = LedgerWidgetSnapshotBuilder.budget(shown, accounts: [])
        XCTAssertEqual(widget.items.map(\.key), ["Expenses:Food", "打车"])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func day(_ text: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: text + "T12:00:00Z")) }
        XCTAssertEqual(widget.items[0].perDay(now: try day("2026-12-24"), calendar: calendar), shown.lead?.perDay)
        XCTAssertEqual(widget.items[0].perDay(now: try day("2026-12-31"), calendar: calendar), 140000)
        XCTAssertEqual(widget.current(now: try day("2026-12-28"), calendar: calendar).map(\.key), ["Expenses:Food"])
        XCTAssertTrue(widget.current(now: try day("2027-01-01"), calendar: calendar).isEmpty)
    }

    // MARK: Suggestions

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
        // One inside another counts once.
        XCTAssertEqual(report([], accounts: accounts).average(accounts: ["Expenses:Food:Lunch", "Expenses:Food", "Expenses:Fun"]), 269699)
        XCTAssertNil(report([], accounts: accounts).average(accounts: []))
    }

    // MARK: Amounts

    func testTypedAmounts() {
        XCTAssertEqual(LedgerBudgetInput.minorUnits("2,400", decimalSeparator: "."), 240000)
        XCTAssertEqual(LedgerBudgetInput.minorUnits("12,5", decimalSeparator: ","), 1250)
        XCTAssertEqual(LedgerBudgetInput.minorUnits(" "), 0)
        XCTAssertNil(LedgerBudgetInput.minorUnits("-5"))
        XCTAssertNil(LedgerBudgetInput.minorUnits("abc"))
        XCTAssertEqual(LedgerBudgetInput.field(minorUnits: 240000), "2400")
        XCTAssertEqual(LedgerBudgetInput.field(minorUnits: 1250), "12.50")
        XCTAssertEqual(LedgerBudgetInput.number(minorUnits: -5), "-0.05")
    }

    // MARK: Files

    private let target = LedgerBudgetFile.path

    private func draft(_ accounts: [String], _ amount: Int, name: String = "", period: LedgerBudgetPeriod = .monthly) -> LedgerBudgetDraft {
        var draft = LedgerBudgetDraft(currency: "CNY")
        (draft.accounts, draft.amount, draft.name, draft.period) = (accounts, amount, name, period)
        return draft
    }

    private func apply(_ changes: [LedgerBudgetChange], to texts: [String: String]) throws -> [String: String] {
        var files = LedgerBudgetFiles(texts.mapValues { LedgerBudgetFile(text: $0) }, target: target)
        try files.apply(changes, today: "2026-12-24")
        return files.files.mapValues(\.text)
    }

    func testSavingReplacesThisPeriodAndLaterAndKeepsTheRest() throws {
        let main = """
        ; mine
        2026-01-01 custom "budget" Expenses:Food "monthly" 2000.00 CNY
        2026-12-15 custom "budget" Expenses:Food "monthly" 2100.00 CNY ; note
          kept: "with it"
          name: "吃"
        2026/12/01 custom "budget" Expenses:Food:Lunch "monthly" 500.00 CNY
        2027-01-01 custom "budget" Expenses:Food "monthly" 0.00 CNY
        2026-12-02 custom "budget-adjust" "Expenses:Food" 80.00 CNY

        """
        var food = draft(["Expenses:Food"], 240000, name: "吃饭")
        (food.carryLeft, food.alert) = (true, false)
        let result = try apply([.save(food, replacing: "Expenses:Food")], to: ["main.bean": main])
        XCTAssertEqual(result["main.bean"], """
        ; mine
        2026-01-01 custom "budget" Expenses:Food "monthly" 2000.00 CNY
        2026/12/01 custom "budget" Expenses:Food:Lunch "monthly" 500.00 CNY
        2026-12-02 custom "budget-adjust" "Expenses:Food" 80.00 CNY

        """)
        XCTAssertEqual(result[target], """
        2026-12-01 custom "budget" Expenses:Food "monthly" 2400.00 CNY
          name: "吃饭"
          rollover: "left"
          alert: FALSE
          kept: "with it"

        """)
    }

    func testAPlanIsWrittenRenamedAndEnded() throws {
        var trip = draft(["Expenses:Food", "Expenses:Hotel"], 400000, name: "香港", period: .once)
        (trip.currency, trip.start, trip.until, trip.tags, trip.paidFrom) = ("HKD", "2026-12-27", "2026-12-31", ["hk"], ["Liabilities:Card"])
        let written = try apply([.save(trip, replacing: nil), .adjust("香港", amount: 5000, day: "2026-12-27", from: nil)], to: [:])
        XCTAssertEqual(written[target], """
        2026-12-27 custom "budget-plan" "香港" "once" 4000.00 HKD
          until: 2026-12-31
          accounts: "Expenses:Food Expenses:Hotel"
          tags: "hk"
          paid-from: "Liabilities:Card"
        2026-12-27 custom "budget-adjust" "香港" 50.00 HKD

        """)
        trip.name = "HK"
        let renamed = try apply([.save(trip, replacing: "香港")], to: written)
        XCTAssertFalse(renamed[target]?.contains("香港") ?? true)
        XCTAssertTrue(renamed[target]?.contains("\"budget-adjust\" \"HK\" 50.00 HKD") ?? false)
        XCTAssertThrowsError(try apply([.save(trip, replacing: nil)], to: renamed)) {
            XCTAssertEqual($0 as? LedgerBudgetFiles.Failure, .taken("HK"))
        }
        XCTAssertFalse(try apply([.end("HK")], to: renamed)[target]?.contains("budget-plan") ?? true)
        XCTAssertThrowsError(try apply([.end("香港")], to: renamed))
    }

    func testACategoryThatBecomesAPlanEndsAndHandsOverItsAdjustments() throws {
        let before = """
        2026-01-01 custom "budget" Expenses:Food "monthly" 2000.00 CNY
        2026-11-02 custom "budget-adjust" "Expenses:Food" 10.00 CNY
        2026-12-02 custom "budget-adjust" "Expenses:Food" 80.00 CNY

        """
        let result = try apply([.save(draft(["Expenses:Food", "Expenses:Fun"], 200000, name: "吃喝"), replacing: "Expenses:Food")], to: [target: before])
        XCTAssertEqual(result[target], """
        2026-01-01 custom "budget" Expenses:Food "monthly" 2000.00 CNY
        2026-11-02 custom "budget-adjust" "Expenses:Food" 10.00 CNY
        2026-12-02 custom "budget-adjust" "吃喝" 80.00 CNY
        2026-12-01 custom "budget" Expenses:Food "monthly" 0.00 CNY
        2026-12-01 custom "budget-plan" "吃喝" "monthly" 2000.00 CNY
          accounts: "Expenses:Food Expenses:Fun"

        """)
    }

    func testASecondBudgetOfACategoryGoesByItsName() throws {
        let before = "2026-01-01 custom \"budget\" Expenses:Food \"monthly\" 2000.00 CNY\n"
        var weekly = draft(["Expenses:Food"], 50000, name: "每周吃饭", period: .weekly)
        XCTAssertThrowsError(try apply([.save(weekly, replacing: nil)], to: [target: before]))
        weekly.separate = true
        XCTAssertEqual(try apply([.save(weekly, replacing: nil)], to: [target: before])[target], before + """
        2026-12-21 custom "budget-plan" "每周吃饭" "weekly" 500.00 CNY
          accounts: "Expenses:Food"

        """)
    }

    func testMovingAndMerging() throws {
        let before = """
        2026-01-01 custom "budget" Expenses:Food:Lunch "monthly" 100.00 CNY
        2026-12-01 custom "budget" Expenses:Food:Coffee "monthly" 50.00 CNY

        """
        let moved = try apply([.adjust("Expenses:Food:Lunch", amount: 1050, day: "2026-12-24", from: "Expenses:Food:Coffee")], to: [target: before])
        XCTAssertEqual(moved[target], before + """
        2026-12-24 custom "budget-adjust" "Expenses:Food:Coffee" -10.50 CNY
          with: "Expenses:Food:Lunch"
        2026-12-24 custom "budget-adjust" "Expenses:Food:Lunch" 10.50 CNY
          with: "Expenses:Food:Coffee"

        """)
        let merge = LedgerBudgetMerge(account: "Expenses:Food", currency: "CNY",
                                      lines: [line("Expenses:Food:Lunch", 10000, 0), line("Expenses:Food:Coffee", 5000, 0)])
        XCTAssertEqual(try apply([.merge(merge)], to: [target: before])[target], """
        2026-01-01 custom "budget" Expenses:Food:Lunch "monthly" 100.00 CNY
        2026-12-01 custom "budget" Expenses:Food:Lunch "monthly" 0.00 CNY
        2026-12-01 custom "budget" Expenses:Food "monthly" 150.00 CNY

        """)
    }

    func testDeletingTakesItsAdjustmentsAndGivesBackWhatItGot() throws {
        let kept = """
        2026-01-01 custom "budget" Expenses:Food "monthly" 500.00 CNY
        2026-11-02 custom "budget-adjust" "Expenses:Food" -5.00 CNY
          with: "Expenses:Home"

        """
        let changed = try apply([.adjust("Expenses:Home", amount: 10000, day: "2026-12-24", from: nil),
                                 .adjust("Expenses:Home", amount: 5000, day: "2026-12-24", from: "Expenses:Food"),
                                 .adjust("Expenses:Food", amount: 700, day: "2026-12-24", from: "Expenses:Home"),
                                 .end("Expenses:Home")],
                                to: [target: kept + "2026-12-01 custom \"budget\" Expenses:Home \"monthly\" 650.00 CNY\n"])
        // What it gave to another stays there.
        XCTAssertEqual(changed[target], kept + """
        2026-12-24 custom "budget-adjust" "Expenses:Food" 7.00 CNY
          with: "Expenses:Home"

        """)
    }

    func testMergingKeepsAdjustments() throws {
        let before = """
        2026-12-01 custom "budget" Expenses:Food:Lunch "monthly" 100.00 CNY
        2026-12-01 custom "budget" Expenses:Food:Coffee "monthly" 50.00 CNY

        """
        let merge = LedgerBudgetMerge(account: "Expenses:Food", currency: "CNY",
                                      lines: [line("Expenses:Food:Lunch", 10000, 0), line("Expenses:Food:Coffee", 5000, 0)])
        let merged = try apply([.adjust("Expenses:Food:Lunch", amount: 1000, day: "2026-12-24", from: "Expenses:Food:Coffee"),
                                .adjust("Expenses:Food:Lunch", amount: 2000, day: "2026-12-24", from: nil), .merge(merge)], to: [target: before])
        XCTAssertEqual(merged[target], """
        2026-12-24 custom "budget-adjust" "Expenses:Food" 20.00 CNY
        2026-12-01 custom "budget" Expenses:Food "monthly" 150.00 CNY

        """)
    }

    func testDraftsSayWhatIsMissing() {
        XCTAssertNil(draft(["Expenses:Food"], 1).problem)
        XCTAssertEqual(draft(["Expenses:Food"], 0).problem, .amount)
        XCTAssertEqual(draft([], 1).problem, .name)
        XCTAssertEqual(draft([], 1, name: "a:b").problem, .name)
        XCTAssertEqual(draft([], 1, name: "旅行", period: .once).problem, .days)
        XCTAssertEqual(LedgerBudgetDraft.cleaned(name: " \"a\":b\n"), "ab")
    }

    func testLineEndingsStay() throws {
        XCTAssertEqual(try apply([.save(draft(["Expenses:Food"], 100), replacing: nil)], to: [target: "; a\r\n; b"])[target],
                       "; a\r\n; b\r\n2026-12-01 custom \"budget\" Expenses:Food \"monthly\" 1.00 CNY\r\n")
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
        try await repository.saveBudgets([.save(draft(["Expenses:Food"], 240000), replacing: "Expenses:Food")], today: "2026-12-24",
                                         sources: ["plan.bean", "../outside.bean"])
        let texts = try await repository.workspace.withCurrentSnapshot { _, root in
            try ["main.bean", "plan.bean", "budgets.bean"].map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }
        }
        XCTAssertEqual(texts, [main + "include \"budgets.bean\"\n", "; plan\n",
                               "2026-12-01 custom \"budget\" Expenses:Food \"monthly\" 2400.00 CNY\n"])
    }
}
