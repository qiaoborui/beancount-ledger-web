import XCTest
@testable import LedgerMobile

/// What the 分类管理 page lists: which accounts, in which groups, with which symbols.
final class LedgerCategoryListTests: XCTestCase {
    private func account(_ path: String, label: String? = nil, alias: String? = nil, active: Bool = true) -> LedgerAccount {
        LedgerAccount(account: path, openDate: "2020-01-01", closeDate: active ? nil : "2024-01-01", currency: "CNY",
                      alias: alias, label: label ?? String(path.split(separator: ":").last ?? ""),
                      group: String(path.split(separator: ":").first ?? ""), active: active)
    }

    private var ledger: [LedgerAccount] {
        [
            account("Assets:Cash"),
            account("Expenses:Food:Takeaway", label: "外卖订餐", alias: "外卖订餐"),
            account("Expenses:Food:Dining", label: "堂食餐饮"),
            account("Expenses:Custom:Gym", label: "私教课", active: false),
            account("Expenses:Other", label: "其他支出"),
            account("Income:Career:Salary", label: "工资薪金"),
        ]
    }

    func testAccountsKeepOnlyTheChosenKind() {
        XCTAssertEqual(LedgerCategoryList.accounts(ledger, kind: .expense, query: "").count, 4)
        XCTAssertEqual(LedgerCategoryList.accounts(ledger, kind: .income, query: "  ").map(\.account), ["Income:Career:Salary"])
    }

    func testSearchMatchesLabelPathAndAlias() {
        XCTAssertEqual(LedgerCategoryList.accounts(ledger, kind: .expense, query: "私教").map(\.account), ["Expenses:Custom:Gym"])
        XCTAssertEqual(LedgerCategoryList.accounts(ledger, kind: .expense, query: "takeaway").map(\.account), ["Expenses:Food:Takeaway"])
        XCTAssertEqual(LedgerCategoryList.accounts(ledger, kind: .expense, query: "外卖").map(\.account), ["Expenses:Food:Takeaway"])
        XCTAssertTrue(LedgerCategoryList.accounts(ledger, kind: .expense, query: "不存在").isEmpty)
    }

    func testGroupsFollowFirstLevelSubjectInPathOrder() {
        let expenses = LedgerCategoryList.accounts(ledger, kind: .expense, query: "")
        let groups = LedgerCategoryList.groups(expenses, kind: .expense)
        XCTAssertEqual(groups.map(\.section), ["Custom", "Food", "Other"])
        XCTAssertEqual(groups[1].rows.map(\.account), ["Expenses:Food:Dining", "Expenses:Food:Takeaway"])
        // A category directly under the root is its own group.
        XCTAssertEqual(groups[2].rows.map(\.account), ["Expenses:Other"])
        XCTAssertTrue(LedgerCategoryList.groups([], kind: .income).isEmpty)
    }

    func testGroupTitleUsesThePresetNameOnlyForKnownSubjects() {
        XCTAssertEqual(LedgerCategoryList.title(forSection: "Food", kind: .expense),
                       CategoryPresets.sections(for: .expense).first { $0.code == "Food" }?.name)
        XCTAssertEqual(LedgerCategoryList.title(forSection: "Custom", kind: .expense), "Custom")
        // Presets are per kind: Career is an income subject.
        XCTAssertEqual(LedgerCategoryList.title(forSection: "Career", kind: .expense), "Career")
    }

    func testIconPrefersTheItemThenTheSubjectThenATag() {
        let food = CategoryPresets.sections(for: .expense).first { $0.code == "Food" }!
        let takeaway = food.items.first { $0.code == "Takeaway" }!
        XCTAssertEqual(LedgerCategoryList.icon(forAccount: "Expenses:Food:Takeaway", kind: .expense), takeaway.icon)
        XCTAssertEqual(LedgerCategoryList.icon(forAccount: "Expenses:Food:Mine", kind: .expense), food.icon)
        XCTAssertEqual(LedgerCategoryList.icon(forAccount: "Expenses:Food", kind: .expense), food.icon)
        XCTAssertEqual(LedgerCategoryList.icon(forAccount: "Expenses:Custom:Gym", kind: .expense), LedgerCategoryList.fallbackIcon)
    }
}
