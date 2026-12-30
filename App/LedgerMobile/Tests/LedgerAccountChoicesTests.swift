import XCTest
@testable import LedgerMobile

final class LedgerAccountChoicesTests: XCTestCase {
    private func choice(_ path: String, _ label: String = "", group: String = "") -> LedgerAccountChoice {
        LedgerAccountChoice(account: path, label: label, group: group, active: true)
    }

    private var choices: [LedgerAccountChoice] {
        [
            choice("Assets:Broker", "证券", group: "wealth"),
            choice("Assets:Odd", "杂项", group: "current"),
            choice("Assets:Wallet", "钱包/Wallet", group: "cash"),
            choice("Expenses:Food", "餐饮", group: "expense"),
        ]
    }

    func testOpensOnTheSelectionsFamilyElseTheFirst() {
        XCTAssertEqual(LedgerAccountChoices.families(choices), [.expense, .account])
        XCTAssertEqual(LedgerAccountChoices.family(selecting: "", in: choices), .expense)
        XCTAssertEqual(LedgerAccountChoices.family(selecting: "Assets:Wallet", in: choices), .account)
        XCTAssertEqual(LedgerAccountChoices.family(selecting: "Income:Gone", in: choices), .expense)
        XCTAssertEqual(LedgerAccountChoices.family(selecting: "", in: []), .account)
    }

    func testAccountsGroupInOrderAndKeepUnknownGroups() {
        let groups = LedgerAccountChoices.groups(choices.filter { $0.account.hasPrefix("Assets:") })
        XCTAssertEqual(groups.map(\.id), ["cash", "wealth", "other"])
        XCTAssertEqual(groups.last?.choices.map(\.account), ["Assets:Odd"])
    }

    func testSearchMatchesTheWholeAliasAndPathAcrossFamilies() {
        XCTAssertEqual(LedgerAccountChoices.matching(" wallet ", in: choices).map(\.account), ["Assets:Wallet"])
        XCTAssertEqual(LedgerAccountChoices.matching("餐", in: choices).map(\.account), ["Expenses:Food"])
        XCTAssertEqual(LedgerAccountChoices.matching(" ", in: choices).count, 4)
    }

    func testAHiddenAccountIsOfferedOnlyWhileChosen() {
        let ledger = ["Assets:Broker", "Assets:Wallet"].map { path in
            LedgerAccount(account: path, openDate: "2026-01-01", closeDate: nil, currency: "CNY", alias: nil, label: path,
                          group: "cash", active: true, metadata: .init(icon: nil, hidden: path == "Assets:Wallet"))
        }
        XCTAssertFalse(LedgerAccountChoices.offered(choices, ledger: ledger, selecting: "").contains { $0.account == "Assets:Wallet" })
        XCTAssertEqual(LedgerAccountChoices.offered(choices, ledger: ledger, selecting: "Assets:Wallet"), choices)
    }

    func testTitleIsTheAliasBeforeTheSlashOrThePathsEnd() {
        XCTAssertEqual(choices[2].title, "钱包")
        XCTAssertEqual(choice("Assets:Bank:Daily").title, "Daily")
    }

    private func transaction(_ date: String, _ account: String) throws -> LedgerTransaction {
        try JSONDecoder().decode(LedgerTransaction.self, from: Data("""
        {"id":"\(UUID().uuidString)","date":"\(date)","flag":"*","payee":"","narration":"","postings":[{"account":"\(account)","amount":100,"currency":"CNY"}],"source":{"file":"main.bean","line":1}}
        """.utf8))
    }

    func testFrequentPutsRecentUseBeforeOldUse() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-06-30T12:00:00Z"))
        let history = ManualEntryHistory(try [
            transaction("2025-01-01", "Assets:Broker"), transaction("2025-01-02", "Assets:Broker"),
            transaction("2026-06-01", "Assets:Wallet"), transaction("2025-01-03", "Expenses:Food"),
        ], now: now)
        XCTAssertEqual(LedgerAccountChoices.frequent(choices, history: history, limit: 3).map(\.account),
                       ["Assets:Wallet", "Assets:Broker", "Expenses:Food"])
        // An unused choice is never 常用, and a short list needs none.
        XCTAssertFalse(LedgerAccountChoices.frequent(choices, history: history, limit: 3).contains { $0.account == "Assets:Odd" })
        XCTAssertTrue(LedgerAccountChoices.frequent(choices, history: history, limit: 4).isEmpty)
    }
}
