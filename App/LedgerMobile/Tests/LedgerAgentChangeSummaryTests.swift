import XCTest
@testable import LedgerMobile

final class LedgerAgentChangeSummaryTests: XCTestCase {
    static let labels = ["Expenses:Food": "餐饮", "Expenses:Transport": "交通", "Income:Salary": "工资"]

    private static func snapshot(_ date: String, _ payee: String, _ narration: String, category: String,
                                 cents: Int, funding: String = "Assets:Cash") -> LedgerAgentChangeSummary.Snapshot {
        .init(date: date, payee: payee, narration: narration, tags: nil, postings: [
            LedgerPosting(account: category, amount: cents, currency: "CNY"),
            LedgerPosting(account: funding, amount: -cents, currency: "CNY"),
        ])
    }

    private static func item(_ id: Int, _ snapshot: LedgerAgentChangeSummary.Snapshot, change: LedgerAgentChangeSummary.Change = .added,
                             previous: LedgerAgentChangeSummary.Snapshot? = nil) -> LedgerAgentChangeSummary.Item {
        .init(id: id, change: change, snapshot: snapshot, previous: previous)
    }

    /// Three meals and two rides, as a commit that added them reads.
    static let fiveExpenses: LedgerAgentChangeSummary = {
        let items = [
            item(0, snapshot("2026-12-01", "麦当劳", "午餐", category: "Expenses:Food", cents: 3500)),
            item(1, snapshot("2026-12-01", "滴滴", "打车", category: "Expenses:Transport", cents: 1850)),
            item(2, snapshot("2026-12-02", "星巴克", "咖啡", category: "Expenses:Food", cents: 2800)),
            item(3, snapshot("2026-12-02", "地铁", "", category: "Expenses:Transport", cents: 600)),
            item(4, snapshot("2026-12-03", "海底捞", "晚餐", category: "Expenses:Food", cents: 24000)),
        ]
        return LedgerAgentChangeSummary(added: 5, modified: 0, removed: 0, items: items, other: [], skippedFiles: 0)
    }()

    func testHeadlineAndBreakdownNameHowManyAndWhichCategories() {
        let summary = Self.fiveExpenses
        XCTAssertEqual(summary.headline, "新增 5 笔")
        XCTAssertEqual(summary.breakdown(.added, labels: Self.labels), "餐饮 3、交通 2")
        XCTAssertEqual(summary.breakdown(.removed, labels: Self.labels), "")
        XCTAssertEqual(summary.accessibilitySummary(labels: Self.labels), "新增 5 笔，餐饮 3、交通 2")
        XCTAssertFalse(summary.isEmpty)
    }

    func testRowsCarryDateTitleAmountAndFriendlyCategory() throws {
        let rows = Self.fiveExpenses.rows(labels: Self.labels)
        XCTAssertEqual(rows.count, 5)
        let first = try XCTUnwrap(rows.first)
        XCTAssertEqual(first.date, "2026-12-01")
        XCTAssertEqual(first.title, "麦当劳")
        XCTAssertTrue(first.amount.contains("35.00"), first.amount)
        XCTAssertEqual(first.category, LedgerCategoryLabel(account: "Expenses:Food", labels: Self.labels))
        XCTAssertEqual(first.category.text, "餐饮")
        XCTAssertFalse(first.category.isUncategorized)
        XCTAssertFalse(first.isIncome)
        // Without a name the person gave the account, the path says it.
        XCTAssertEqual(Self.fiveExpenses.rows(labels: [:])[1].category.text, "Transport")
    }

    func testUncategorizedIsNamedAndCountedLast() throws {
        let items = [
            Self.item(0, Self.snapshot("2026-12-01", "神秘商户", "", category: "Expenses:Unknown", cents: 1000)),
            Self.item(1, Self.snapshot("2026-12-01", "麦当劳", "", category: "Expenses:Food", cents: 3500)),
            Self.item(2, Self.snapshot("2026-12-02", "星巴克", "", category: "Expenses:Food", cents: 2800)),
            Self.item(3, Self.snapshot("2026-12-02", "无账户", "", category: "", cents: 500)),
        ]
        let summary = LedgerAgentChangeSummary(added: 4, modified: 0, removed: 0, items: items, other: [], skippedFiles: 0)
        let counts = summary.categoryCounts(.added, labels: Self.labels)
        XCTAssertEqual(counts.map(\.label.text), ["餐饮", "未分类"])
        XCTAssertEqual(counts.map(\.count), [2, 2])
        XCTAssertTrue(try XCTUnwrap(counts.last).label.isUncategorized)
        XCTAssertEqual(summary.breakdown(.added, labels: Self.labels), "餐饮 2、未分类 2")
        XCTAssertTrue(summary.rows(labels: Self.labels)[0].category.isUncategorized)
    }

    /// The list to check categories by: what has none first, then by size,
    /// each payee named once.
    func testGroupsPutUncategorizedFirstAndNameEachPayeeOnce() {
        let items = [
            Self.item(0, Self.snapshot("2026-12-01", "滴滴", "", category: "Expenses:Transport", cents: 1850)),
            Self.item(1, Self.snapshot("2026-12-01", "星巴克", "", category: "Expenses:Food", cents: 2800)),
            Self.item(2, Self.snapshot("2026-12-02", "麦当劳", "", category: "Expenses:Food", cents: 3500)),
            Self.item(3, Self.snapshot("2026-12-02", "星巴克", "", category: "Expenses:Food", cents: 2800)),
            Self.item(4, Self.snapshot("2026-12-03", "神秘商户", "", category: "Expenses:Unknown", cents: 1000)),
        ]
        let groups = LedgerAgentChangeSummary(added: 5, modified: 0, removed: 0, items: items, other: [], skippedFiles: 0)
            .groups(labels: Self.labels)
        XCTAssertEqual(groups.map(\.category.text), ["未分类", "餐饮", "交通"])
        XCTAssertEqual(groups.map(\.rows.count), [1, 3, 1])
        XCTAssertEqual(groups[1].payees(), "星巴克 ×2、麦当劳")
        XCTAssertEqual(groups[1].payees(limit: 1), "星巴克 ×2 等")
    }

    func testGroupsKeepEditsApartFromAdditions() {
        let food = Self.snapshot("2026-12-01", "麦当劳", "", category: "Expenses:Food", cents: 3500)
        let summary = LedgerAgentChangeSummary(added: 1, modified: 1, removed: 0, items: [
            Self.item(0, food, change: .modified, previous: food), Self.item(1, food),
        ], other: [], skippedFiles: 0)
        XCTAssertEqual(summary.groups(labels: Self.labels).map(\.change), [.modified, .added])
    }

    func testPlaceholderAccountsAreUncategorized() {
        for account in [nil, "", "Expenses:Unknown", "Expenses:Uncategorized", "expenses:UNKNOWN:Misc"] as [String?] {
            let label = LedgerCategoryLabel(account: account, labels: [:])
            XCTAssertTrue(label.isUncategorized, "\(account ?? "nil")")
            XCTAssertEqual(label.text, "未分类")
        }
        XCTAssertEqual(LedgerCategoryLabel(account: "Expenses:Food:Lunch", labels: [:]).text, "Food › Lunch")
        XCTAssertEqual(LedgerCategoryLabel(account: "Expenses:Food", labels: ["Expenses:Food": "  餐饮 "]).text, "餐饮")
    }

    func testAnEditShowsWhatItWasBefore() throws {
        let before = Self.snapshot("2026-12-01", "麦当劳", "午餐", category: "Expenses:Food", cents: 3500)
        let after = Self.snapshot("2026-12-01", "麦当劳", "午餐", category: "Expenses:Transport", cents: 2600)
        let summary = LedgerAgentChangeSummary(added: 0, modified: 1, removed: 0,
                                               items: [Self.item(0, after, change: .modified, previous: before)], other: [], skippedFiles: 0)
        XCTAssertEqual(summary.headline, "修改 1 笔")
        let row = try XCTUnwrap(summary.rows(labels: Self.labels).first)
        XCTAssertEqual(row.category.text, "交通")
        let was = try XCTUnwrap(row.was)
        XCTAssertTrue(was.hasPrefix("餐饮 · "), was)
        XCTAssertTrue(was.contains("35.00"), was)
    }

    func testMixedChangesAndOtherDirectives() {
        let removed = Self.item(0, Self.snapshot("2026-11-30", "旧账", "", category: "Expenses:Food", cents: 100), change: .removed)
        let summary = LedgerAgentChangeSummary(
            added: 5, modified: 0, removed: 1, items: Self.fiveExpenses.items + [removed],
            other: [.init(kind: "open", added: 2, removed: 0), .init(kind: "price", added: 0, removed: 1)], skippedFiles: 0)
        XCTAssertEqual(summary.headline, "新增 5 笔 · 删除 1 笔")
        XCTAssertEqual(summary.otherText, "开户 +2、价格 −1")
        XCTAssertEqual(summary.transactionCount, 6)
        XCTAssertEqual(summary.omitted, 0)
        // Only directives: still something to say, though no transaction.
        let onlyAccounts = LedgerAgentChangeSummary(added: 0, modified: 0, removed: 0, items: [],
                                                    other: [.init(kind: "open", added: 1, removed: 0)], skippedFiles: 0)
        XCTAssertFalse(onlyAccounts.isEmpty)
        XCTAssertEqual(onlyAccounts.headline, "")
        XCTAssertTrue(LedgerAgentChangeSummary.empty.isEmpty)
    }

    func testDecodesTheParsersAnswer() throws {
        let json = """
        {"version":1,"operation":"change-summary","ok":true,"diagnostics":[],"result":{
          "added":[{"file":"main.bean","line":9,"date":"2026-12-02","payee":"滴滴","narration":"打车","postings":[
            {"account":"Expenses:Transport","amount":1850,"currency":"CNY"},{"account":"Assets:Cash","amount":0}]}],
          "removed":[],
          "modified":[{"before":{"file":"main.bean","line":5,"date":"2026-12-01","payee":"麦当劳","narration":"午餐","postings":[
              {"account":"Expenses:Food","amount":3500,"currency":"CNY"},{"account":"Assets:Cash","amount":0}]},
            "after":{"file":"main.bean","line":5,"date":"2026-12-01","payee":"麦当劳","narration":"午餐","postings":[
              {"account":"Expenses:Transport","amount":3500,"currency":"CNY"},{"account":"Assets:Cash","amount":0}]}}],
          "other":[{"kind":"open","added":1,"removed":0}],
          "skipped":["big.bean"]}}
        """
        let summary = try XCTUnwrap(LedgerAgentChangeSummary.decode(Data(json.utf8)))
        XCTAssertEqual(summary.added, 1)
        XCTAssertEqual(summary.modified, 1)
        XCTAssertEqual(summary.removed, 0)
        XCTAssertEqual(summary.skippedFiles, 1)
        // Edits come first, then additions.
        XCTAssertEqual(summary.items.map(\.change), [.modified, .added])
        XCTAssertEqual(summary.items.map(\.id), [0, 1])
        XCTAssertEqual(summary.items[1].snapshot.postings.first?.account, "Expenses:Transport")
        XCTAssertEqual(summary.items[0].previous?.postings.first?.account, "Expenses:Food")
        XCTAssertEqual(summary.rows(labels: Self.labels)[1].category.text, "交通")
        XCTAssertEqual(summary.other, [.init(kind: "open", added: 1, removed: 0)])
    }

    func testAnErrorAnswerGivesNoSummary() {
        XCTAssertNil(LedgerAgentChangeSummary.decode(Data(#"{"version":1,"ok":false,"diagnostics":[]}"#.utf8)))
        XCTAssertNil(LedgerAgentChangeSummary.decode(Data("not json".utf8)))
    }

    func testOnlyTheFirstItemsAreKeptButTheCountsAreTrue() throws {
        let transactions = (0..<150).map {
            #"{"file":"a.bean","line":\#($0),"date":"2026-12-01","payee":"p\#($0)","narration":"","postings":[{"account":"Expenses:Food","amount":100,"currency":"CNY"},{"account":"Assets:Cash","amount":0}]}"#
        }.joined(separator: ",")
        let json = #"{"version":1,"ok":true,"diagnostics":[],"result":{"added":[\#(transactions)],"removed":[],"modified":[],"other":[],"skipped":[]}}"#
        let summary = try XCTUnwrap(LedgerAgentChangeSummary.decode(Data(json.utf8)))
        XCTAssertEqual(summary.added, 150)
        XCTAssertEqual(summary.items.count, LedgerAgentChangeSummary.maximumItems)
        XCTAssertEqual(summary.omitted, 50)
        XCTAssertEqual(summary.headline, "新增 150 笔")
    }

    func testAttachmentsAreNotParsedAndSummarizeNothing() {
        XCTAssertTrue(LedgerAgentChangeSummary.readsAsLedgerText("2026/12.bean"))
        XCTAssertTrue(LedgerAgentChangeSummary.readsAsLedgerText("main.BEANCOUNT"))
        XCTAssertFalse(LedgerAgentChangeSummary.readsAsLedgerText("documents/statements/a.pdf"))
        let summary = LedgerAgentChangeSummary.summarize([.init(path: "documents/a.pdf", before: nil, after: "x")])
        XCTAssertEqual(summary, LedgerAgentChangeSummary.empty)
    }

    func testTheWriteRecordKeepsTheSummaryAndOldRecordsStillLoad() throws {
        let record = LedgerAgentWriteRecord(parent: UUID(), revision: UUID(), files: ["main.bean"], writtenAt: Date(),
                                            summary: Self.fiveExpenses)
        let decoded = try JSONDecoder().decode(LedgerAgentWriteRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded, record)
        // A record saved before summaries existed has no such key.
        let old = #"{"parent":"\#(UUID().uuidString)","revision":"\#(UUID().uuidString)","files":["main.bean"],"writtenAt":0}"#
        let legacy = try JSONDecoder().decode(LedgerAgentWriteRecord.self, from: Data(old.utf8))
        XCTAssertNil(legacy.summary)
        XCTAssertEqual(legacy.files, ["main.bean"])
    }

    // MARK: The assistant's tables

    private func table(_ titles: [String]) -> LedgerAgentVisual.Table {
        .init(title: nil, columns: titles.map { .init(title: $0, numeric: $0 == "金额") }, rows: [], sortable: false)
    }

    func testATransactionTableWithoutACategoryColumnIsFlagged() {
        XCTAssertTrue(table(["日期", "商家", "金额"]).listsTransactions)
        XCTAssertTrue(table(["日期", "商家", "金额"]).lacksCategoryColumn)
        XCTAssertFalse(table(["日期", "商家", "金额", "分类"]).lacksCategoryColumn)
        XCTAssertFalse(table(["Date", "Payee", "Amount", "Category"]).lacksCategoryColumn)
        XCTAssertFalse(table(["日期", "摘要", "金额", "类别"]).lacksCategoryColumn)
        // A table that is not a transaction list is left alone.
        XCTAssertFalse(table(["月份", "支出"]).lacksCategoryColumn)
        XCTAssertFalse(table(["分类", "金额"]).lacksCategoryColumn)
    }
}
