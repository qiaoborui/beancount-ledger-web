import XCTest
@testable import LedgerMobile

final class ImportFundingMappingTests: XCTestCase {
    // MARK: Grouping

    func testGroupsEntriesByPaymentMethodLargestFirst() {
        let entries = [
            entry("a", method: "余额宝", funding: "Assets:Unknown"),
            entry("b", method: "招商银行储蓄卡(1234)", funding: "Assets:Bank:CMB"),
            entry("c", method: "招商银行储蓄卡(1234)", funding: "Assets:Bank:CMB"),
            entry("d", method: nil, funding: "Assets:Bank:CMB"),
        ]
        let groups = ImportFundingMapping.groups(entries)
        XCTAssertEqual(groups.map(\.method), ["招商银行储蓄卡(1234)", "余额宝", ""])
        XCTAssertEqual(groups[0].entryIDs, ["b", "c"])
        XCTAssertEqual(groups[0].account, "Assets:Bank:CMB")
    }

    func testAccountIsTheOneMostEntriesBookTo() {
        let entries = [
            entry("a", method: "零钱", funding: "Assets:Wallet:WeChat:LingQian"),
            entry("b", method: "零钱", funding: "Assets:Bank:CMB"),
            entry("c", method: "零钱", funding: "Assets:Bank:CMB"),
        ]
        XCTAssertEqual(ImportFundingMapping.groups(entries).first?.account, "Assets:Bank:CMB")
    }

    func testNeedsAttentionWhenTheAccountIsMissingOrNotOpen() {
        let open: Set<String> = ["Assets:Bank:CMB"]
        func group(_ account: String) -> ImportFundingGroup {
            ImportFundingGroup(method: "x", entryIDs: ["a"], account: account)
        }
        XCTAssertFalse(ImportFundingMapping.needsAttention(group("Assets:Bank:CMB"), open: open))
        XCTAssertTrue(ImportFundingMapping.needsAttention(group("Assets:Wallet:Alipay:YuEBao"), open: open))
        XCTAssertTrue(ImportFundingMapping.needsAttention(group("Assets:Unknown"), open: open))
        XCTAssertTrue(ImportFundingMapping.needsAttention(group(""), open: open))
    }

    // MARK: Suggestions

    func testSuggestsWalletsByName() {
        let yuebao = ImportFundingMapping.suggestion(forMethod: "余额宝", provider: "alipay")
        XCTAssertEqual(yuebao?.account, "Assets:Wallet:Alipay:YuEBao")
        let huabei = ImportFundingMapping.suggestion(forMethod: "花呗", provider: "alipay")
        XCTAssertEqual(huabei?.account, "Liabilities:CreditCard:Huabei")
        XCTAssertEqual(ImportFundingMapping.suggestion(forMethod: "零钱", provider: "wechat")?.account,
                       "Assets:Wallet:WeChat:LingQian")
        XCTAssertEqual(ImportFundingMapping.suggestion(forMethod: "零钱通", provider: "wechat")?.account,
                       "Assets:Wallet:WeChat:LingQianTong")
    }

    func testBalanceMeansAlipayOnlyInAnAlipayBill() {
        XCTAssertEqual(ImportFundingMapping.suggestion(forMethod: "余额", provider: "alipay")?.account,
                       "Assets:Wallet:Alipay:Balance")
        XCTAssertNil(ImportFundingMapping.suggestion(forMethod: "余额", provider: "wechat"))
    }

    func testSuggestsACardAccountWithItsNumber() throws {
        let debit = try XCTUnwrap(ImportFundingMapping.suggestion(forMethod: "招商银行储蓄卡(1234)", provider: "alipay"))
        XCTAssertEqual(debit.account, "Assets:Bank:CMB:1234")
        XCTAssertEqual(debit.baseAccount, "Assets:Bank:CMB")
        XCTAssertEqual(debit.alias, "招商银行储蓄卡 1234")

        let credit = try XCTUnwrap(ImportFundingMapping.suggestion(forMethod: "中信银行信用卡（5678）", provider: "alipay"))
        XCTAssertEqual(credit.account, "Liabilities:CreditCard:CITIC:5678")

        let wechat = try XCTUnwrap(ImportFundingMapping.suggestion(forMethod: "招商银行(1234)", provider: "wechat"))
        XCTAssertEqual(wechat.account, "Assets:Bank:CMB:1234")
    }

    func testUnrecognisedMethodsGetNoSuggestion() {
        XCTAssertNil(ImportFundingMapping.suggestion(forMethod: "", provider: "alipay"))
        XCTAssertNil(ImportFundingMapping.suggestion(forMethod: "/", provider: "wechat"))
        XCTAssertNil(ImportFundingMapping.suggestion(forMethod: "商家红包", provider: "wechat"))
    }

    func testFindsTheLedgersOwnAccountForASuggestion() throws {
        let suggestion = try XCTUnwrap(ImportFundingMapping.suggestion(forMethod: "招商银行储蓄卡(1234)", provider: "alipay"))
        XCTAssertEqual(ImportFundingMapping.existingAccount(for: suggestion, open: ["Assets:Bank:CMB:1234", "Assets:Bank:CMB"]),
                       "Assets:Bank:CMB:1234")
        XCTAssertEqual(ImportFundingMapping.existingAccount(for: suggestion, open: ["Assets:Bank:CMB"]), "Assets:Bank:CMB")
        XCTAssertNil(ImportFundingMapping.existingAccount(for: suggestion, open: ["Assets:Bank:ICBC"]))
    }

    // MARK: Applying

    func testApplyingRebooksTheGroupAndSkipsComplexEntries() {
        let simple = entry("a", method: "余额宝", funding: "Assets:Unknown")
        let split = LedgerImportEntry(
            id: "b", date: "2026-08-01", flag: "*", payee: "b", narration: "", source: "alipay", orderID: nil,
            merchantID: nil, payTime: nil, method: "余额宝", transactionType: nil, status: nil, type: nil,
            categoryAccount: "Expenses:Food", fundingAccount: "Assets:Unknown", amount: 10, currency: "CNY", tags: nil,
            metadata: [:],
            postings: [posting("Assets:Unknown", "-6.00"), posting("Assets:Other", "-4.00"), posting("Expenses:Food", "10.00")])
        let group = ImportFundingGroup(method: "余额宝", entryIDs: ["a", "b"], account: "Assets:Unknown")
        let result = ImportFundingMapping.applying(account: "Assets:Wallet:Alipay:YuEBao", to: group, entries: [simple, split])
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(result.entries[0].fundingAccount, "Assets:Wallet:Alipay:YuEBao")
        XCTAssertEqual(result.entries[0].postings.map(\.account), ["Assets:Wallet:Alipay:YuEBao", "Expenses:Food"])
        XCTAssertEqual(result.entries[1], split)
    }

    // MARK: Opening accounts

    func testOpensTheFundingAccountsTheLedgerLacksDatedAtTheEarliestEntry() {
        let written = [
            entry("a", method: "余额宝", funding: "Assets:Wallet:Alipay:YuEBao", date: "2026-08-09"),
            entry("b", method: "余额宝", funding: "Assets:Wallet:Alipay:YuEBao", date: "2026-08-02"),
            entry("c", method: "储蓄卡", funding: "Assets:Bank:CMB", date: "2026-08-05"),
            entry("d", method: nil, funding: "Assets:Unknown", date: "2026-08-05"),
        ]
        let openings = ImportFundingMapping.openings(
            written: written, open: ["Assets:Bank:CMB"], aliases: ["Assets:Wallet:Alipay:YuEBao": "余额宝"])
        XCTAssertEqual(openings, [LedgerAccountInput(date: "2026-08-02", account: "Assets:Wallet:Alipay:YuEBao",
                                                     alias: "余额宝", currency: "CNY")])
    }

    func testAnAccountWithoutAChosenNameKeepsItsLastSegment() {
        let written = [entry("a", method: nil, funding: "Assets:Bank:Foo")]
        XCTAssertEqual(ImportFundingMapping.openings(written: written, open: [], aliases: [:]).first?.alias, "Foo")
    }

    func testRemembersOnlyHandMappedMethodsStillInUse() {
        let written = [entry("a", method: "余额宝", funding: "Assets:Wallet:Alipay:YuEBao")]
        let rules = ImportFundingMapping.remembered(
            mappings: ["余额宝": "Assets:Wallet:Alipay:YuEBao", "花呗": "Liabilities:CreditCard:Huabei", "": "Assets:Cash"],
            written: written)
        XCTAssertEqual(rules, [ImportRememberedRule(method: "余额宝", account: "Assets:Wallet:Alipay:YuEBao")])
    }

    // MARK: Hints

    func testABillWithoutAMethodIsGroupedByItsCard() {
        var first = entry("a", method: nil, funding: "Assets:Unknown")
        first.instrument = "建设银行信用卡(7720)"
        var second = entry("b", method: nil, funding: "Assets:Unknown")
        second.instrument = "建设银行信用卡(7720)"
        XCTAssertEqual(ImportFundingMapping.groups([first, second]).map(\.method), ["建设银行信用卡(7720)"])
        XCTAssertEqual(ImportFundingMapping.sharingMissingMethod(with: first, in: [first, second]), ["b"])
    }

    func testRemembersTheOtherEndOfATransfer() {
        let written = [entry("a", method: "零钱", funding: "Assets:WeChat", category: "Assets:Bank:CMB")]
        XCTAssertEqual(ImportFundingMapping.remembered(mappings: ["招商银行(1234)": "Assets:Bank:CMB"], written: written),
                       [ImportRememberedRule(method: "招商银行(1234)", account: "Assets:Bank:CMB")])
    }

    func testHintsSurviveEditsUntilTheirAccountChanges() throws {
        var original = entry("a", method: "余额宝", funding: "Assets:YuEBao")
        original.instrument = "余额宝"
        original.categoryBasis = "history"
        original.fundingBasis = "name"
        XCTAssertNotNil(original.suggestionText)
        let edited = try XCTUnwrap(ImportEntryAccounts.applying(
            category: "Expenses:Fun", funding: "Assets:YuEBao", to: original, allowed: ["Expenses:Fun"]))
        XCTAssertEqual(edited.instrument, "余额宝")
        XCTAssertNil(edited.categoryBasis)
        XCTAssertEqual(edited.fundingBasis, "name")
        XCTAssertEqual(original.applyingTags(["trip"]).categoryBasis, "history")
    }

    func testAPlaceholderTransferOpensAsATransfer() {
        let transfer = entry("a", method: "零钱", funding: "Assets:WeChat", category: "Assets:Unknown:Transfer")
        XCTAssertEqual(ImportConfirmDraft(entry: transfer).kind, .transfer)
    }

    func testOneCategoryAnswersEveryEntryOfTheMerchant() {
        let first = entry("a", method: nil, funding: "Assets:Cash", category: "Expenses:Unknown", payee: "咖啡店")
        let same = entry("b", method: nil, funding: "Assets:Cash", category: "Expenses:Unknown", payee: "咖啡店")
        let other = entry("c", method: nil, funding: "Assets:Cash", category: "Expenses:Unknown", payee: "书店")
        let settled = entry("d", method: nil, funding: "Assets:Cash", category: "Expenses:Food", payee: "咖啡店")
        XCTAssertEqual(ImportFundingMapping.sharingMissingCategory(with: first, in: [first, same, other, settled]), ["b"])
    }

    // MARK: Fixtures

    private func posting(_ account: String, _ amount: String) -> LedgerImportPosting {
        LedgerImportPosting(account: account, amount: amount, currency: "CNY", priceKind: nil, priceAmount: nil, priceCurrency: nil)
    }

    private func entry(_ id: String, method: String?, funding: String, date: String = "2026-08-01",
                       category: String = "Expenses:Food", payee: String? = nil) -> LedgerImportEntry {
        LedgerImportEntry(
            id: id, date: date, flag: "*", payee: payee ?? id, narration: "", source: "alipay", orderID: nil, merchantID: nil,
            payTime: nil, method: method, transactionType: nil, status: nil, type: nil,
            categoryAccount: category, fundingAccount: funding, amount: 10, currency: "CNY", tags: nil,
            metadata: [:], postings: [posting(funding, "-10.00"), posting(category, "10.00")])
    }
}
