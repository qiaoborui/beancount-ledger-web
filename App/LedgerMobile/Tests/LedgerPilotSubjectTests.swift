import XCTest
@testable import LedgerMobile

/// 问 Pilot: what the question carries from the page it is asked on.
final class LedgerPilotSubjectTests: XCTestCase {
    private func transaction(_ payee: String, date: String = "2026-06-01", line: Int = 12) -> LedgerTransaction {
        LedgerTransaction(date: date, payee: payee, narration: "午饭",
                          postings: [LedgerPosting(account: "Expenses:Food", amount: 2500, currency: "CNY"),
                                     LedgerPosting(account: "Assets:Cash", amount: -2500, currency: "CNY")],
                          source: TransactionSource(file: "transactions/2026/06.bean", line: line, hash: "h"))
    }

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
