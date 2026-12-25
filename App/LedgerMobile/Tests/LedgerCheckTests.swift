import XCTest
@testable import LedgerMobile

/// 账本体检 and 问 Pilot: the engine's findings as the page groups them, and
/// what Pilot is asked.
final class LedgerCheckTests: XCTestCase {
    private func transaction(_ payee: String, date: String = "2026-06-01", line: Int = 12) -> LedgerTransaction {
        LedgerTransaction(date: date, payee: payee, narration: "午饭",
                          postings: [LedgerPosting(account: "Expenses:Food", amount: 2500, currency: "CNY"),
                                     LedgerPosting(account: "Assets:Cash", amount: -2500, currency: "CNY")],
                          source: TransactionSource(file: "transactions/2026/06.bean", line: line, hash: "h"))
    }

    private func duplicate(_ id: String, payee: String = "Cafe") -> LedgerCheckFinding {
        LedgerCheckFinding(id: id, kind: .duplicate, date: "2026-06-02", account: "Assets:Cash", currency: "CNY", amount: -2500,
                           transactions: [transaction(payee), transaction(payee, date: "2026-06-02", line: 20)])
    }

    /// The reply as `local_check.go` encodes it.
    func testTheEnginesReplyDecodes() throws {
        let json = """
        {"today":"2026-06-30","since":"2026-01-01","checked":8,"counts":{"recurring":1,"uncategorized":60},"findings":[
          {"id":"recurring:a","kind":"recurring","date":"2026-05-31","account":"Expenses:Rent","currency":"CNY","amount":350000,
           "compared":0,"transactions":[],"rule":{"id":"rent","name":"房租","start":"2026-05-31","interval":1,"unit":"month",
           "next":"2026-05-31","amount":"3500.00","currency":"CNY","from":"Assets:Bank","to":"Expenses:Rent"},
           "periods":["2026-05-31","2026-06-30"]},
          {"id":"uncategorized:b","kind":"uncategorized","date":"2026-06-02","account":"Expenses:Unknown","currency":"CNY",
           "amount":1000,"compared":0,"transactions":[{"date":"2026-06-02","payee":"Shop","narration":"","postings":[],
           "source":{"file":"main.bean","line":3}}]}]}
        """
        let report = try JSONDecoder().decode(LedgerCheckReport.self, from: Data(json.utf8))
        XCTAssertEqual(report.findings.map(\.kind), [.recurring, .uncategorized])
        XCTAssertEqual(report.findings[0].title { $0 }, "房租")
        XCTAssertEqual(report.findings[1].title { $0 }, "Shop")
        XCTAssertEqual(report.unlisted(.uncategorized), 59)
        XCTAssertEqual(report.unlisted(.duplicate), 0)
        XCTAssertTrue(report.findings[0].question(amounts: true).contains("rent"))
    }

    func testDismissedFindingsLeaveTheListAndComeBack() throws {
        let suite = "LedgerCheckTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let report = LedgerCheckReport(today: "2026-06-30", since: "2026-01-01", checked: 4,
                                       findings: [duplicate("a"), duplicate("b")], counts: ["duplicate": 2])
        let dismissals = LedgerCheckDismissals(defaults: defaults, ledgerID: "one")
        dismissals.dismiss("a")
        dismissals.dismiss("a")
        XCTAssertEqual(dismissals.ids, ["a"])
        XCTAssertEqual(LedgerCheckDismissals(defaults: defaults, ledgerID: "two").ids, [])
        XCTAssertEqual(report.groups(ignoring: Set(dismissals.ids)).first?.findings.map(\.id), ["b"])
        XCTAssertTrue(report.groups(ignoring: ["a", "b"]).isEmpty)
        dismissals.restore()
        XCTAssertEqual(dismissals.ids, [])
    }

    func testAFindingNamesItsEntriesAndHidesAmounts() {
        let shown = duplicate("a").question(amounts: true)
        XCTAssertTrue(shown.contains("transactions/2026/06.bean:12"))
        XCTAssertTrue(shown.contains("transactions/2026/06.bean:20"))
        XCTAssertTrue(shown.contains("25"))
        let hidden = duplicate("a").question(amounts: false)
        XCTAssertFalse(hidden.contains("25"))
        XCTAssertTrue(hidden.contains("Expenses:Food"))
    }

    func testManyFindingsFitTheLink() {
        let findings = (0..<80).map { duplicate("\($0)", payee: String(repeating: "很长的商户名", count: 20)) }
        let question = LedgerCheckQuestion.fix(findings, amounts: true)
        XCTAssertLessThanOrEqual(question.utf8.count, LedgerCheckQuestion.maximumBytes)
        XCTAssertTrue(question.contains("check_ledger"))
        XCTAssertFalse(LedgerCheckQuestion.fix(duplicate("a"), amounts: true).contains("check_ledger"))
    }

    // MARK: 问 Pilot

    func testAPageQuestionCarriesWhatThePageShows() {
        let subject = LedgerPilotSubject.transaction(transaction("Cafe"))
        let question = subject.question("  这笔对吗？ ", amounts: true)
        XCTAssertTrue(question.hasPrefix("这笔对吗？\n\n"))
        XCTAssertTrue(question.contains("transactions/2026/06.bean:12"))
        XCTAssertFalse(subject.question("?", amounts: false).contains("25"))
        let account = LedgerPilotSubject.account(account: "Assets:Cash", label: "现金", currency: "CNY")
        XCTAssertTrue(account.question("?", amounts: true).contains("Assets:Cash"))
        XCTAssertNotEqual(account.examples.first?.text,
                          LedgerPilotSubject.account(account: "Expenses:Food", label: "餐饮", currency: "CNY").examples.first?.text)
    }

    func testABillEntryIsSentWithItsPaymentMethodAndTheAmountOnlyWhenShown() {
        let entry = LedgerImportEntry(
            id: "1", date: "2026-06-18", flag: "*", payee: "商户", narration: "", source: "wechat", orderID: nil,
            merchantID: nil, payTime: nil, method: "零钱", transactionType: nil, status: nil, type: nil,
            categoryAccount: "", fundingAccount: "Assets:WeChat", amount: 37.5, currency: "CNY", metadata: [:], postings: [])
        let subject = LedgerPilotSubject.importEntry(entry)
        XCTAssertTrue(subject.question("?", amounts: true).contains("37.5"))
        let hidden = subject.question("?", amounts: false)
        XCTAssertFalse(hidden.contains("37.5"))
        XCTAssertTrue(hidden.contains("零钱"))
    }

    func testTheLongestPageQuestionFitsTheLink() {
        let question = LedgerPilotSubject.transaction(transaction(String(repeating: "店", count: 500)))
            .question(String(repeating: "问", count: 2_000), amounts: true)
        XCTAssertLessThanOrEqual(question.utf8.count, 4_000)
    }
}
