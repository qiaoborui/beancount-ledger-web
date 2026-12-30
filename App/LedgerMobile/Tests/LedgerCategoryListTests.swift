import XCTest
@testable import LedgerMobile

/// What the 分类管理 page lists: which accounts, in which groups, with which symbols.
final class LedgerCategoryListTests: XCTestCase {
    private func account(_ path: String, label: String? = nil, alias: String? = nil, active: Bool = true,
                         icon: String? = nil) -> LedgerAccount {
        LedgerAccount(account: path, openDate: "2020-01-01", closeDate: active ? nil : "2024-01-01", currency: "CNY",
                      alias: alias, label: label ?? String(path.split(separator: ":").last ?? ""),
                      group: String(path.split(separator: ":").first ?? ""), active: active,
                      metadata: icon.map { .init(icon: $0) })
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

    func testGroupsFollowThePresetsThenThePath() {
        let expenses = LedgerCategoryList.accounts(ledger, kind: .expense, query: "")
        let groups = LedgerCategoryList.groups(expenses, kind: .expense)
        // A category directly under the root has no heading of its own.
        XCTAssertEqual(groups.map(\.section), ["Food", "Custom", ""])
        XCTAssertEqual(groups[0].rows.map(\.account), ["Expenses:Food:Dining", "Expenses:Food:Takeaway"])
        XCTAssertEqual(groups[2].rows.map(\.account), ["Expenses:Other"])
        XCTAssertTrue(LedgerCategoryList.groups([], kind: .income).isEmpty)
    }

    func testAFlatLedgerIsOneGroupAndASubjectOfItsOwnUsesItsName() {
        let flat = LedgerCategoryList.groups([account("Expenses:Gym"), account("Expenses:Food")], kind: .expense)
        XCTAssertEqual(flat.map(\.section), [""])
        XCTAssertEqual(flat[0].rows.map(\.account), ["Expenses:Food", "Expenses:Gym"])
        let own = LedgerCategoryList.groups([account("Expenses:Baby", label: "育儿"), account("Expenses:Baby:Milk")], kind: .expense)
        XCTAssertEqual(own.map(\.title), ["育儿"])
        XCTAssertEqual(LedgerCategoryList.newCategorySection(for: own[0], kind: .expense)?.rootAccount, "Expenses:Baby")
        XCTAssertNil(LedgerCategoryList.newCategorySection(for: flat[0], kind: .expense))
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

    func testAPickedIconWinsAndAnUnknownOneIsIgnored() {
        XCTAssertEqual(LedgerCategoryList.icon(for: account("Expenses:Food:Takeaway", icon: "gift.fill"), kind: .expense), "gift.fill")
        XCTAssertEqual(LedgerCategoryList.icon(for: account("Expenses:Custom:X", label: "杂", icon: "http://icon"), kind: .expense),
                       LedgerCategoryList.fallbackIcon)
        XCTAssertEqual(LedgerCategoryList.icon(for: account("Expenses:Custom:Gym", label: "私教课"), kind: .expense), "dumbbell.fill")
    }

    func testSuggestionReadsWordsNotLetters() {
        XCTAssertEqual(CategoryIconCatalog.suggestion(for: "Pet food"), "pawprint.fill")
        XCTAssertNil(CategoryIconCatalog.suggestion(for: "Team carpet"))
        XCTAssertNil(CategoryIconCatalog.suggestion(for: ""))
    }

    func testEditWritesOnlyWhatChanged() {
        let takeaway = account("Expenses:Food:Takeaway", label: "外卖", alias: "外卖/Takeaway")
        let icon = LedgerCategoryList.icon(for: takeaway, kind: .expense)
        XCTAssertNil(LedgerCategoryList.edit(takeaway, name: " 外卖 ", icon: icon, kind: .expense, date: "2026-01-02"))
        // What follows the label in the alias stays.
        XCTAssertEqual(LedgerCategoryList.edit(takeaway, name: "点外卖", icon: icon, kind: .expense, date: "2026-01-02"),
                       LedgerAccountOperation(kind: .update, date: "2026-01-02", account: "Expenses:Food:Takeaway", alias: "点外卖/Takeaway"))
        XCTAssertEqual(LedgerCategoryList.edit(takeaway, name: "外卖", icon: "tag", kind: .expense, date: "2026-01-02"),
                       LedgerAccountOperation(kind: .update, date: "2026-01-02", account: "Expenses:Food:Takeaway", icon: "tag"))
        XCTAssertFalse(LedgerCategoryList.isValidName("a/b"))
        XCTAssertFalse(LedgerCategoryList.isValidName("  "))
    }

    func testPilotQuestionSurvivesTheLinkThatCarriesIt() throws {
        let question = LedgerCategoryList.pilotQuestion("合并 A&B + C=D？", about: account("Expenses:Food:Dining", label: "堂食"))
        XCTAssertTrue(question.contains("Expenses:Food:Dining"))
        let url = try XCTUnwrap(LedgerExternalRoute.agentURL(question: question))
        XCTAssertEqual(LedgerExternalRoute.parse(url), .agent(question))
        let long = LedgerCategoryList.pilotQuestion(String(repeating: "长", count: 5_000), about: nil)
        XCTAssertNotNil(LedgerExternalRoute.agentURL(question: long).flatMap(LedgerExternalRoute.parse))
    }

    func testAnIconOfAnotherTypeDoesNotFailTheLedger() throws {
        func decode(_ metadata: String) throws -> LedgerAccount {
            try JSONDecoder().decode(LedgerAccount.self, from: Data("""
            {"account":"Expenses:Food","openDate":"2020-01-01","closeDate":null,"currency":"","alias":null,
             "label":"Food","group":"expense","active":true\(metadata)}
            """.utf8))
        }
        XCTAssertNil(try decode("").icon)
        XCTAssertNil(try decode(#","metadata":{"icon":5,"lineno":3}"#).icon)
        XCTAssertEqual(try decode(#","metadata":{"icon":"tag","lineno":3}"#).icon, "tag")
    }

    func testOnlyAnAssetOrADebtCanBeHidden() throws {
        func decode(_ account: String, _ hidden: String) throws -> LedgerAccount {
            try JSONDecoder().decode(LedgerAccount.self, from: Data("""
            {"account":"\(account)","openDate":"2020-01-01","closeDate":null,"currency":"","alias":null,
             "label":"A","group":"cash","active":true,"metadata":{"icon":"tag","hidden":\(hidden)}}
            """.utf8))
        }
        XCTAssertTrue(try decode("Assets:Old", "true").isHidden)
        XCTAssertTrue(try decode("Liabilities:Card", "true").isHidden)
        XCTAssertFalse(try decode("Assets:Old", "false").isHidden)
        XCTAssertFalse(try decode("Expenses:Food", "true").isHidden)
        // A value of another type is no reason to lose the icon beside it.
        let odd = try decode("Assets:Old", "5")
        XCTAssertFalse(odd.isHidden)
        XCTAssertEqual(odd.icon, "tag")
    }

    func testAnOperationSaysHiddenOnlyWhenItChangesIt() throws {
        func json(_ operation: LedgerAccountOperation) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(operation)) as? [String: Any])
        }
        XCTAssertNil(try json(.init(kind: .update, date: "2026-01-02", account: "Assets:Old", icon: "tag"))["hidden"])
        XCTAssertEqual(try json(.init(kind: .update, date: "2026-01-02", account: "Assets:Old", hidden: false))["hidden"] as? Bool, false)
    }
}
