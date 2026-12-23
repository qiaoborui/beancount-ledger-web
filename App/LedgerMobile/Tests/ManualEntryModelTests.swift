import XCTest
@testable import LedgerMobile

final class ManualEntryModelTests: XCTestCase {
    private func posting(_ account: String, _ amount: String, _ currency: String = "CNY") -> EditableTransactionPosting {
        EditableTransactionPosting(account: account, amount: amount, currency: currency)
    }

    private func keypad(_ keys: String) -> ManualEntryKeypad {
        var keypad = ManualEntryKeypad()
        for key in keys {
            if key == "+" || key == "-" { keypad.appendOperator(String(key)) } else { keypad.appendDigit(String(key)) }
        }
        return keypad
    }

    private func lines(_ draft: ManualEntryDraft) -> [String] {
        draft.postings.map { "\($0.account) \($0.amount) \($0.currency)" }
    }

    // MARK: Keypad

    func testKeypadAddsAndSubtracts() {
        var pad = keypad("12.5")
        XCTAssertEqual(pad.displayText, "12.5")
        XCTAssertFalse(pad.isCalculationPending)
        pad = keypad("12.5+7.5")
        XCTAssertEqual(pad.displayText, "12.5+7.5")
        XCTAssertTrue(pad.isCalculationPending)
        XCTAssertEqual(pad.value, 20)
        pad.evaluateToResult()
        XCTAssertEqual(pad.displayText, "20")

        // A second operator works out the first; a trailing one is left out.
        XCTAssertEqual(keypad("50-20+").displayText, "30+")
        XCTAssertEqual(keypad("50-20+").value, 30)
        XCTAssertFalse(keypad("50-20+").isCalculationPending)
        XCTAssertEqual(keypad("50+-").displayText, "50-")
        XCTAssertEqual(keypad("5-8").value, -3)
        XCTAssertEqual(keypad("5-8+10").value, 7)
    }

    func testKeypadKeepsTwoDecimalsAndDeletes() {
        XCTAssertEqual(keypad("0012.3456").displayText, "12.34")
        XCTAssertEqual(keypad("1..5").displayText, "1.5")
        XCTAssertEqual(keypad(".5").displayText, "0.5")
        XCTAssertEqual(keypad("8+.5").value, Decimal(string: "8.5"))
        var pad = keypad("50")
        pad.deleteLast()
        XCTAssertEqual(pad.displayText, "5")
        pad.deleteLast()
        XCTAssertEqual(pad.displayText, "0")
        pad.deleteLast()
        XCTAssertEqual(pad.displayText, "0")
        pad = keypad("12+3")
        pad.clear()
        XCTAssertEqual(pad, ManualEntryKeypad())
    }

    // MARK: Draft

    func testPostingsOfEachKind() {
        var draft = ManualEntryDraft()
        draft.total = keypad("38.5")
        (draft.funding, draft.expense, draft.income) = ("Liabilities:Card", "Expenses:Food", "Income:Salary")
        (draft.source, draft.target) = ("Assets:Bank", "Liabilities:Card")
        XCTAssertNil(draft.problem)
        XCTAssertEqual(lines(draft), ["Expenses:Food 38.5 CNY", "Liabilities:Card -38.5 CNY"])
        draft.select(.income)
        XCTAssertEqual(lines(draft), ["Income:Salary -38.5 CNY", "Liabilities:Card 38.5 CNY"])
        draft.select(.transfer)
        XCTAssertEqual(lines(draft), ["Liabilities:Card 38.5 CNY", "Assets:Bank -38.5 CNY"])
    }

    func testPickingTheOtherSideOfATransferSwaps() {
        var draft = ManualEntryDraft()
        draft.select(.transfer)
        (draft.source, draft.target) = ("Assets:A", "Assets:B")
        draft.pick("Assets:B", dividedSide: false)
        XCTAssertEqual([draft.source, draft.target], ["Assets:B", "Assets:A"])
        draft.pick("Assets:B", dividedSide: true)
        XCTAssertEqual([draft.source, draft.target], ["Assets:A", "Assets:B"])
        draft.pick("Assets:C", dividedSide: true)
        XCTAssertEqual([draft.source, draft.target], ["Assets:A", "Assets:C"])
    }

    func testMissingPartsAreAskedForInsteadOfGuessed() {
        var draft = ManualEntryDraft()
        XCTAssertEqual(draft.problem, .amount)
        draft.total = keypad("5-8")
        XCTAssertEqual(draft.problem, .amount)
        draft.total = keypad("5")
        XCTAssertEqual(draft.problem, .funding)
        draft.funding = "Assets:Cash"
        XCTAssertEqual(draft.problem, .category)
        draft.expense = "Assets:Cash"
        XCTAssertEqual(draft.problem, .sameAccount)
    }

    func testTheLastSplitItemTakesTheRemainder() {
        var draft = ManualEntryDraft()
        draft.total = keypad("128")
        (draft.funding, draft.expense) = ("Liabilities:Card", "Expenses:Food")
        draft.split()
        XCTAssertEqual(draft.items.map(\.account), ["Expenses:Food", ""])
        draft.editItem(0) { $0 = keypad("86") }
        XCTAssertEqual(draft.amount(ofItem: 1), 42)
        XCTAssertEqual(draft.problem, .itemAccount(1))
        draft.setAccount("Assets:Receivable", ofItem: 1)
        XCTAssertNil(draft.problem)

        // A new item goes ahead of the remainder.
        let added = draft.addItem()
        XCTAssertEqual(added, 1)
        draft.setAccount("Expenses:Drinks", ofItem: added)
        XCTAssertEqual(draft.problem, .itemAmount(1))
        draft.editItem(added) { $0 = keypad("12.5") }
        XCTAssertEqual(lines(draft), ["Expenses:Food 86 CNY", "Expenses:Drinks 12.5 CNY",
                                      "Assets:Receivable 29.5 CNY", "Liabilities:Card -128 CNY"])
        XCTAssertEqual(ManualEntryPostings.balance(draft.postings), .balanced)

        // Changing the total only moves the remainder.
        draft.total = keypad("98.5")
        XCTAssertEqual(draft.problem, .remainder)
        draft.removeItem(added)
        XCTAssertEqual(draft.amount(ofItem: 1), Decimal(string: "12.5"))
        // Removing down to one makes it an ordinary entry again.
        draft.removeItem(0)
        XCTAssertFalse(draft.isSplit)
        XCTAssertEqual(draft.expense, "Assets:Receivable")
        XCTAssertEqual(lines(draft), ["Assets:Receivable 98.5 CNY", "Liabilities:Card -98.5 CNY"])
    }

    // MARK: Loading

    func testLoadsWhatItCanSaveBack() throws {
        let entries = [
            [posting("Expenses:Food", "30"), posting("Assets:Alipay", "-30")],
            [posting("Assets:Alipay", "-30"), posting("Expenses:Food", "30")],
            [posting("Income:Salary", "-100"), posting("Assets:Bank", "100")],
            [posting("Assets:Bank", "-5"), posting("Assets:Alipay", "5")],
            [posting("Expenses:Food", "86"), posting("Liabilities:Card", "-128"), posting("Assets:Receivable", "42")],
            [posting("Income:Salary", "-100"), posting("Income:Bonus", "-20.5"), posting("Assets:Bank", "120.5")]
        ]
        for postings in entries {
            let draft = try XCTUnwrap(ManualEntryDraft(postings: postings))
            XCTAssertNil(draft.problem)
            XCTAssertEqual(lines(draft), postings.map { "\($0.account) \($0.amount) \($0.currency)" })
        }
        // An elided amount is the other posting's.
        let elided = try XCTUnwrap(ManualEntryDraft(postings: [posting("Assets:Alipay", "-30"), posting("Expenses:Food", "", "")]))
        XCTAssertEqual(elided.kind, .expense)
        XCTAssertEqual(lines(elided), ["Assets:Alipay -30 CNY", "Expenses:Food 30 CNY"])
        XCTAssertEqual(ManualEntryDraft(postings: [posting("Expenses:Food", "12.500"), posting("Assets:A", "-12.500")])?.total.displayText, "12.5")
        // Accounts chosen, amount still to come.
        let blank = try XCTUnwrap(ManualEntryDraft(postings: [posting("Assets:A", ""), posting("Expenses:Food", "")]))
        XCTAssertEqual([blank.funding, blank.expense], ["Assets:A", "Expenses:Food"])
        XCTAssertEqual(blank.total.value, 0)
    }

    func testDeclinesEntriesItWouldRewrite() {
        var stock = posting("Assets:Broker", "2", "AAPL")
        (stock.costKind, stock.costAmount, stock.costCurrency) = ("unit", "150", "USD")
        let declined = [
            // A refund and a reversed income would flip direction on save.
            [posting("Expenses:Food", "-30"), posting("Assets:Alipay", "30")],
            [posting("Assets:Alipay", "30"), posting("Expenses:Food", "", "")],
            [posting("Income:Salary", "100"), posting("Assets:Bank", "-100")],
            // The keypad keeps two decimals and one currency.
            [posting("Expenses:Food", "1.234"), posting("Assets:Alipay", "-1.234")],
            [posting("Assets:Broker", "0.5", "BTC"), posting("Assets:Bank", "-30000")],
            [stock, posting("Assets:Bank", "-300", "USD")],
            // An elided amount in a longer entry stays elided.
            [posting("Expenses:Food", "10"), posting("Expenses:Fun", "20"), posting("Assets:Bank", "", "")],
            // Two against two, a discount booked as income, and one out of balance.
            [posting("Expenses:A", "10"), posting("Expenses:B", "20"), posting("Assets:A", "-15"), posting("Assets:B", "-15")],
            [posting("Expenses:A", "30"), posting("Income:Cashback", "-5"), posting("Assets:B", "-25")],
            [posting("Expenses:A", "30"), posting("Assets:B", "-25")],
            [posting("Expenses:A", "30")]
        ]
        for postings in declined { XCTAssertNil(ManualEntryDraft(postings: postings), "\(postings.map(\.account))") }
    }

    // MARK: Postings

    func testPostingMatchingFollowsAccountsThenTheOneLeftOver() {
        func matched(_ new: [String], _ original: [String]) -> [Int?] {
            ManualEntryPostings.matchedIndices(newAccounts: new, originalAccounts: original)
        }
        XCTAssertEqual(matched(["Expenses:Food", "Assets:Alipay"], ["Assets:Alipay", "Expenses:Food"]), [1, 0])
        // A changed category still continues the original expense posting.
        XCTAssertEqual(matched(["Expenses:Transport", "Assets:Alipay"], ["Expenses:Food", "Assets:Alipay"]), [0, 1])
        XCTAssertEqual(matched(["Expenses:Transport", "Assets:Bank"], ["Expenses:Food", "Assets:Alipay"]), [nil, nil])
        XCTAssertEqual(matched(["Expenses:Food", "Assets:Alipay"], []), [nil, nil])
    }

    func testBalanceCountsCostAndPrice() {
        var stock = posting("Assets:Broker", "100", "510300")
        (stock.costKind, stock.costAmount, stock.costCurrency) = ("unit", "4.012", "CNY")
        let fee = posting("Expenses:Fee", "5")
        XCTAssertEqual(ManualEntryPostings.balance([stock, fee, posting("Assets:Bank", "-406.20")]), .balanced)
        XCTAssertEqual(ManualEntryPostings.balance([stock, fee, posting("Assets:Bank", "-400")]), .off(["CNY": Decimal(string: "-6.2")!]))
        XCTAssertEqual(ManualEntryPostings.balance([stock, fee, posting("Assets:Bank", "")]),
                       .automatic(index: 2, amounts: ["CNY": Decimal(string: "-406.2")!]))
        var exchanged = posting("Assets:USD", "-100", "USD")
        (exchanged.priceKind, exchanged.priceAmount, exchanged.priceCurrency) = ("total", "720", "CNY")
        XCTAssertEqual(ManualEntryPostings.balance([exchanged, posting("Assets:Bank", "720")]), .balanced)
        var lot = posting("Assets:Broker", "-2", "AAPL")
        lot.costSpec = "{150.00 USD, 2026-01-02}"
        XCTAssertEqual(ManualEntryPostings.balance([lot, posting("Assets:Bank", "300", "USD")]), .balanced)
        lot.costSpec = "{}"
        XCTAssertEqual(ManualEntryPostings.balance([lot, posting("Assets:Bank", "300", "USD")]), .unknown)
        XCTAssertEqual(ManualEntryPostings.balance([fee]), .unknown)
    }

    func testDuplicateCopiesExactAmountsAndCostButNotFlags() {
        let entry = LedgerTransactionEntry(
            date: "2026-11-01", flag: "!", narration: "买入", metadata: ["orderId": .string("A1")],
            tags: ["invest"], links: ["trade-1"],
            postings: [
                LedgerTransactionEntryPosting(account: "Assets:Broker", flag: "!", amount: "0.125", currency: "BTC",
                                              costKind: "unit", costAmount: "40000", costCurrency: "USD"),
                LedgerTransactionEntryPosting(account: "Assets:Bank", amount: "-5000", currency: "USD")
            ])
        let transaction = LedgerTransaction(
            date: "2026-11-01", payee: "", narration: "买入", tags: ["invest"],
            postings: [LedgerPosting(account: "Assets:Broker", amount: 13, currency: "BTC"),
                       LedgerPosting(account: "Assets:Bank", amount: -500000, currency: "USD")],
            editableEntry: entry, source: TransactionSource(file: "transactions/2026/11.bean", line: 1))
        let postings = ManualEntryPostings.duplicate(of: transaction)
        XCTAssertEqual(postings.map(\.amount), ["0.125", "-5000"])
        XCTAssertEqual(postings.first?.costAmount, "40000")
        XCTAssertNil(postings.first?.flag)

        // Without an editable entry the two-decimal projection is all there is.
        let projected = LedgerTransaction(
            date: "2026-11-01", payee: "店", narration: "午饭",
            postings: [LedgerPosting(account: "Expenses:Food", amount: 3000, currency: "CNY"),
                       LedgerPosting(account: "Assets:Alipay", amount: -3000, currency: nil)],
            source: TransactionSource(file: "transactions/2026/11.bean", line: 9))
        XCTAssertEqual(ManualEntryPostings.duplicate(of: projected).map(\.amount), ["30.00", "-30.00"])
        XCTAssertEqual(ManualEntryPostings.duplicate(of: projected).map(\.currency), ["CNY", "CNY"])
    }

    func testMetadataKeepsItsTypeUntilItsTextChanges() {
        var details = ManualEntryDetails()
        details.metadata = ManualEntryDetails.fields(["rate": .number(7.25), "shared": .bool(true), "orderId": .string("A1")])
        XCTAssertEqual(details.metadata.map(\.text), ["A1", "7.25", "TRUE"])
        XCTAssertEqual(details.metadataValues["rate"], .number(7.25))
        XCTAssertEqual(details.metadataValues["shared"], .bool(true))
        details.metadata[1].text = "7.3"
        XCTAssertEqual(details.metadataValues["rate"], .string("7.3"))
        XCTAssertNil(details.invalidMetadataKey)
        details.metadata.append(.init(key: "orderId"))
        XCTAssertEqual(details.invalidMetadataKey, "orderId")
        details.metadata[3].key = "Bad key"
        XCTAssertEqual(details.invalidMetadataKey, "Bad key")
    }

    // MARK: History

    func testHistoryRanksAccountsAndRemembersMerchants() {
        func transaction(_ date: String, _ payee: String, _ category: String, _ funding: String, _ amount: Int) -> LedgerTransaction {
            LedgerTransaction(date: date, payee: payee, narration: "", tags: ["demo"],
                              postings: [LedgerPosting(account: category, amount: amount, currency: "CNY"),
                                         LedgerPosting(account: funding, amount: -amount, currency: "CNY")],
                              source: TransactionSource(file: "a.bean", line: 1))
        }
        let history = ManualEntryHistory([
            transaction("2026-12-03", "示例咖啡", "Expenses:Drinks", "Assets:Wallet", 1800),
            transaction("2026-12-01", "示例咖啡", "Expenses:Food", "Liabilities:Card", 2000),
            transaction("2026-12-02", "咖啡示例", "Expenses:Food", "Liabilities:Card", 2000),
            transaction("2026-12-02", "示例公司", "Income:Salary", "Assets:Bank", -900000),
            // A refund says nothing about where the merchant's spending goes.
            transaction("2026-12-05", "示例咖啡", "Expenses:Other", "Assets:Bank", -1800)
        ])
        XCTAssertEqual(history.merchants(matching: "示例", kind: .expense, limit: 4).map(\.payee), ["示例咖啡", "咖啡示例"])
        let coffee = history.merchants(matching: "", kind: .expense, limit: 1).first
        XCTAssertEqual(coffee?.count, 2)
        XCTAssertEqual(coffee?.category, "Expenses:Drinks")
        XCTAssertEqual(coffee?.funding, "Assets:Wallet")
        XCTAssertEqual(history.merchants(matching: "", kind: .income, limit: 4).map(\.payee), ["示例公司"])
        XCTAssertEqual(history.tags, ["demo"])
        XCTAssertEqual(history.uses["Expenses:Food"], 2)
    }

    // MARK: Defaults

    func testFundingMemoryRestoresOnlyAccountsStillInTheLedger() throws {
        let suite = "ManualEntryMemoryTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(ManualEntryFundingMemory.load(validAccounts: ["Assets:Alipay"], defaults: defaults))
        ManualEntryFundingMemory.save("Liabilities:Card", defaults: defaults)
        ManualEntryFundingMemory.save("", defaults: defaults)
        XCTAssertEqual(ManualEntryFundingMemory.load(validAccounts: ["Assets:Alipay", "Liabilities:Card"], defaults: defaults),
                       "Liabilities:Card")
        // A closed or renamed account falls back to the page's own default.
        XCTAssertNil(ManualEntryFundingMemory.load(validAccounts: ["Assets:Alipay"], defaults: defaults))

        ManualEntryTransferMemory.save(source: "Assets:A", target: "Assets:A", defaults: defaults)
        XCTAssertNil(ManualEntryTransferMemory.load(validAccounts: ["Assets:A"], defaults: defaults).source)
        ManualEntryTransferMemory.save(source: "Assets:A", target: "Assets:B", defaults: defaults)
        let route = ManualEntryTransferMemory.load(validAccounts: ["Assets:B"], defaults: defaults)
        XCTAssertNil(route.source)
        XCTAssertEqual(route.target, "Assets:B")
    }

    func testDefaultsComeFromTheLedger() {
        // `commodities` is sorted, so its first is often a ticker.
        let commodities = ["AAPL", "CNY", "TSLA", "USD"]
        XCTAssertEqual(ManualEntryDefaults.currency(valuation: "USD", commodities: commodities), "USD")
        XCTAssertEqual(ManualEntryDefaults.currency(valuation: nil, commodities: commodities), "CNY")
        XCTAssertEqual(ManualEntryDefaults.currency(valuation: "", commodities: ["AAPL", "HKD"]), "HKD")
        XCTAssertEqual(ManualEntryDefaults.currency(valuation: nil, commodities: ["AAPL"]), "CNY")
        // An empty ledger gets no made-up account; saving asks for one instead.
        XCTAssertEqual(ManualEntryDefaults.funding([]), "")
        XCTAssertEqual(ManualEntryDefaults.transferTarget([], source: ""), "")
        let custom = ["Assets:Demo:Checking", "Assets:Demo:Savings"]
        XCTAssertEqual(ManualEntryDefaults.funding(custom), custom[0])
        XCTAssertEqual(ManualEntryDefaults.transferTarget(custom, source: custom[0]), custom[1])
        // Existing ledgers keep preferring a payment account.
        XCTAssertEqual(ManualEntryDefaults.funding(["Assets:Cash", "Assets:CN:Bank:Demo"]), "Assets:CN:Bank:Demo")
        XCTAssertEqual(["CNY", "JPY", "USD", "EUR", "GBP", "HKD", "CAD"].map(ManualEntryDefaults.currencySymbol),
                       ["¥", "¥", "$", "€", "£", "HK$", "CAD"])
    }
}
