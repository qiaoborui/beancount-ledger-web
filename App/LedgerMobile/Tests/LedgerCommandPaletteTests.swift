import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerCommandPaletteTests: XCTestCase {
    private let local = LedgerCommandContext(ready: true, isLocal: true, canSync: true, sidebarAvailable: true)

    private func account(_ path: String, label: String, alias: String? = nil, active: Bool = true) -> LedgerAccount {
        LedgerAccount(account: path, openDate: "2020-01-01", closeDate: active ? nil : "2024-01-01", currency: "CNY",
                      alias: alias, label: label, group: "assets", active: active)
    }

    private func titles(_ query: String, context: LedgerCommandContext? = nil,
                        accounts: [LedgerAccount] = []) -> [String] {
        LedgerCommandPaletteCatalog.results(
            query: query, commands: LedgerCommandPaletteCatalog.commands(context: context ?? local),
            accounts: LedgerCommandPaletteCatalog.accountItems(accounts)).map(\.title)
    }

    func testNumberedPagesFollowTheSidebarWithoutSettings() {
        XCTAssertEqual(LedgerKeyboardShortcuts.numberedPages,
                       [.overview, .transactions, .accounts, .incomeExpense, .investments,
                        .search, .imports, .query, .agent])
        XCTAssertEqual(Array(LedgerDestination.sidebarSections.joined()).last, .settings)
        XCTAssertEqual(Set(LedgerDestination.sidebarSections.joined()), Set(LedgerDestination.allCases))
    }

    func testShortcutHints() {
        XCTAssertEqual(LedgerKeyboardShortcuts.hint(for: .page(.overview)), "⌘1")
        XCTAssertEqual(LedgerKeyboardShortcuts.hint(for: .page(.agent)), "⌘9")
        XCTAssertEqual(LedgerKeyboardShortcuts.hint(for: .page(.settings)), "⌘,")
        XCTAssertEqual(LedgerKeyboardShortcuts.hint(for: .record), "⌘N")
        XCTAssertEqual(LedgerKeyboardShortcuts.hint(for: .sync), "⌘R")
        XCTAssertNil(LedgerKeyboardShortcuts.hint(for: .search("x")))
    }

    func testEmptyQueryListsActionsThenEveryPage() {
        let items = LedgerCommandPaletteCatalog.commands(context: local)
        XCTAssertEqual(titles(""), items.map(\.title))
        XCTAssertEqual(items.first?.action, .record)
        let pages = items.compactMap { item -> LedgerDestination? in
            if case let .page(destination) = item.action { return destination }
            return nil
        }
        XCTAssertEqual(pages, Array(LedgerDestination.sidebarSections.joined()))
    }

    func testRemoteLedgerOffersNeitherRecordNorAssistant() {
        let remote = LedgerCommandContext(ready: true, isLocal: false, canSync: true, sidebarAvailable: false)
        let actions = LedgerCommandPaletteCatalog.commands(context: remote).map(\.action)
        XCTAssertFalse(actions.contains(.record))
        XCTAssertFalse(actions.contains(.newConversation))
        XCTAssertFalse(actions.contains(.page(.agent)))
        XCTAssertFalse(actions.contains(.toggleSidebar))
        XCTAssertTrue(actions.contains(.sync))
        let deviceOnly = LedgerCommandContext(ready: true, isLocal: true, canSync: false, sidebarAvailable: true)
        XCTAssertFalse(LedgerCommandPaletteCatalog.commands(context: deviceOnly).map(\.action).contains(.sync))
    }

    func testTitlePrefixRanksFirstAndSearchRowComesLast() {
        let results = titles("交易")
        XCTAssertEqual(results.first, LedgerDestination.transactions.title)
        XCTAssertEqual(results.last, "在账本中搜索“交易”")
    }

    func testEnglishKeywordsAndPinyinFindChinesePages() {
        XCTAssertEqual(titles("settings").first, LedgerDestination.settings.title)
        XCTAssertEqual(titles("Accounts").first, LedgerDestination.accounts.title)
        // 交易账本 by its pinyin initials and by its syllables.
        XCTAssertEqual(titles("jyzb").first, LedgerDestination.transactions.title)
        XCTAssertEqual(titles("jiaoyi").first, LedgerDestination.transactions.title)
    }

    func testAccountsMatchAfterCommandsAndSkipClosedOnes() {
        let accounts = [
            account("Assets:Bank:Checking", label: "招商银行", alias: "CMB"),
            account("Assets:Bank:Old", label: "旧银行卡", active: false),
        ]
        let results = LedgerCommandPaletteCatalog.results(
            query: "cmb", commands: LedgerCommandPaletteCatalog.commands(context: local),
            accounts: LedgerCommandPaletteCatalog.accountItems(accounts))
        XCTAssertEqual(results.first?.action, .account("Assets:Bank:Checking", currency: "CNY"))
        XCTAssertFalse(titles("银行", accounts: accounts).contains("旧银行卡"))
        XCTAssertTrue(titles("银行", accounts: accounts).contains("招商银行"))
    }

    func testAccountRowsAreCapped() {
        let accounts = (0..<20).map { account("Expenses:Food:Item\($0)", label: "餐饮 \($0)") }
        let rows = LedgerCommandPaletteCatalog.results(
            query: "餐饮", commands: [], accounts: LedgerCommandPaletteCatalog.accountItems(accounts))
        XCTAssertEqual(rows.count, LedgerCommandPaletteCatalog.accountLimit + 1)
        XCTAssertEqual(rows.first?.title, "餐饮 0", "equal scores keep the ledger's order")
    }

    func testNothingMatchingStillOffersTheLedgerSearch() {
        let results = LedgerCommandPaletteCatalog.results(
            query: "  星巴克  ", commands: LedgerCommandPaletteCatalog.commands(context: local), accounts: [])
        XCTAssertEqual(results.map(\.action), [.search("星巴克")])
    }
}
