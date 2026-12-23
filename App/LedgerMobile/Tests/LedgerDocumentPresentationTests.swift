import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerDocumentPresentationTests: XCTestCase {
    private let labels = ["Expenses:Home:Moving": "搬家", "Liabilities:Card": "信用卡"]

    private func document(_ date: String, _ account: String = "Expenses:Home:Moving", _ file: String = "发票.pdf",
                          tags: [String] = [], line: Int? = 1, exists: Bool = true,
                          transactions: [LedgerDocumentTransaction] = []) -> LedgerDocument {
        LedgerDocument(date: date, account: account,
                       path: "documents/\(account.replacingOccurrences(of: ":", with: "/"))/\(date).\(file)",
                       tags: tags, links: [], sourceFile: line == nil ? nil : "main.bean", sourceLine: line,
                       exists: exists, bytes: 1, transactions: transactions)
    }

    private func transaction(_ date: String, _ minor: Int, payee: String = "安心搬家", line: Int = 1) -> LedgerTransaction {
        LedgerTransaction(date: date, payee: payee, narration: "", postings: [
            LedgerPosting(account: "Liabilities:Card", amount: -minor, currency: "CNY"),
            LedgerPosting(account: "Expenses:Home:Moving", amount: minor, currency: "CNY"),
        ], source: TransactionSource(file: "main.bean", line: line, hash: "h\(line)", gitSHA: nil))
    }

    // MARK: Names

    func testFileNameLosesItsDateAndExtension() {
        let dated = LedgerDocumentFileName(path: "documents/Expenses/Home/2026-10-18.搬家发票.v2.pdf")
        XCTAssertEqual(dated.date, "2026-10-18")
        XCTAssertEqual(dated.name, "搬家发票.v2")
        XCTAssertEqual(dated.fileExtension, "pdf")
        XCTAssertEqual(LedgerDocumentFileName(path: "体检报告.pdf").name, "体检报告")
        XCTAssertNil(LedgerDocumentFileName(path: "体检报告.pdf").date)
        XCTAssertNil(LedgerDocumentFileName(path: "2026-13-40.x.pdf").date)
        XCTAssertEqual(LedgerDocumentFileName(path: "2026-10-18.pdf").name, "2026-10-18")
    }

    func testSanitizedNameCannotLeaveItsFolderOrItsQuotes() {
        XCTAssertEqual(LedgerDocumentFileName.sanitized("../a/b\"c\n"), "a b c")
        XCTAssertEqual(LedgerDocumentFileName.sanitized(" .隐藏 "), "隐藏")
        XCTAssertEqual(LedgerDocumentFileName.sanitized("//"), "")
    }

    func testHiddenAmountsLeaveTheRestOfAName() {
        XCTAssertEqual(LedgerDocumentPresentation.hidingAmounts("发票 ¥2,680.00"), "发票 ••••")
        XCTAssertEqual(LedgerDocumentPresentation.hidingAmounts("报销380.5"), "报销••••")
        XCTAssertEqual(LedgerDocumentPresentation.hidingAmounts("押金3000元"), "押金••••元")
        XCTAssertEqual(LedgerDocumentPresentation.hidingAmounts("工资单 11 月"), "工资单 11 月")
        XCTAssertEqual(LedgerDocumentPresentation.hidingAmounts("2026.10.18 合同"), "2026.10.18 合同")
    }

    // MARK: Lists

    func testMonthsAreNewestFirstAndNameAnotherYear() {
        let months = LedgerDocumentPresentation.months([
            document("2026-10-02"), document("2025-12-31"), document("2026-10-18"),
        ])
        XCTAssertEqual(months.map(\.id), ["2026-10", "2025-12"])
        XCTAssertEqual(months[0].documents.map(\.date), ["2026-10-18", "2026-10-02"])
        XCTAssertFalse(months[0].title(today: "2026-12-23").contains("2026"))
        XCTAssertTrue(months[1].title(today: "2026-12-23").contains("2025"))
    }

    func testFoldersGroupByAccountKindWithTheLatestFirst() {
        let groups = LedgerDocumentPresentation.folderGroups([
            document("2026-10-02", "Expenses:Rent"), document("2026-11-02", "Expenses:Home:Moving"),
            document("2026-09-02", "Expenses:Rent"), document("2026-01-02", "Liabilities:Card"),
            document("2026-01-02", "Equity:Opening"),
        ])
        XCTAssertEqual(groups.map(\.kind), [.balance, .expense, .other])
        XCTAssertEqual(groups[1].folders.map(\.account), ["Expenses:Home:Moving", "Expenses:Rent"])
        XCTAssertEqual(groups[1].count, 3)
    }

    func testKindFilterAndSearch() {
        let related = LedgerDocumentTransaction(source: transaction("2026-10-18", 1).source, date: "2026-10-18",
                                                payee: "安心搬家", narration: "包装")
        let all = [document("2026-10-18", tags: ["moving"], transactions: [related]),
                   document("2026-10-19", "Liabilities:Card", "账单.csv"), document("2026-10-20", "Expenses:Rent", "照片.HEIC")]
        XCTAssertEqual(LedgerDocumentPresentation.kindCounts(all).map(\.kind), [.pdf, .image, .table])
        func dates(_ kind: LedgerDocumentKind?, _ query: String) -> [String] {
            LedgerDocumentPresentation.filtered(all, kind: kind, query: query, labels: labels).map(\.date)
        }
        XCTAssertEqual(dates(.image, ""), ["2026-10-20"])
        XCTAssertEqual(dates(nil, "信用卡"), ["2026-10-19"])
        XCTAssertEqual(dates(nil, "#moving 包装"), ["2026-10-18"])
        XCTAssertEqual(dates(.table, "moving"), [])
    }

    func testDetailPrefersTheRelationOverTheTag() {
        let related = LedgerDocumentTransaction(source: transaction("2026-10-18", 1).source, date: "", payee: "", narration: "")
        XCTAssertEqual(LedgerDocumentPresentation.detail(document("2026-10-18", tags: ["moving"]), labels: labels), "搬家 · #moving")
        XCTAssertEqual(LedgerDocumentPresentation.detail(document("2026-10-18", tags: ["moving"], transactions: [related]), labels: labels),
                       "搬家 · 关联 1 笔")
        XCTAssertEqual(LedgerDocumentPresentation.shortDate("2026-12-05", today: "2026-12-23"), "12/5")
        XCTAssertEqual(LedgerDocumentPresentation.shortDate("2025-12-05", today: "2026-12-23"), "2025/12/5")
    }

    func testDocumentIsFoundAgainAfterItsLineMoved() {
        let old = document("2026-10-18", line: 4)
        let moved = LedgerDocument(date: "2026-10-20", account: "Expenses:Rent", path: old.path, tags: [], links: [],
                                   sourceFile: "main.bean", sourceLine: 9, exists: true, bytes: 1, transactions: [])
        let snapshot = LedgerDocumentsSnapshot(revisionID: UUID(), documents: [document("2026-10-19"), moved], unregistered: [])
        XCTAssertEqual(LedgerDocumentPresentation.current(old, in: snapshot), moved)
        XCTAssertNil(LedgerDocumentPresentation.current(document("2026-10-01"), in: snapshot))
    }

    // MARK: Recognition

    func testTotalComesBeforeOtherAmounts() {
        let facts = LedgerDocumentFacts(text: """
        电子发票 No. 20261018123
        开票日期：2026年10月18日
        搬运服务\t2,300.00
        包装材料\t¥3,380.00
        税率 6.00%
        合计\t¥2,680.00
        """)
        XCTAssertEqual(facts.amounts.first, 268_000)
        XCTAssertEqual(facts.amounts, [268_000, 338_000, 230_000])
        XCTAssertEqual(facts.date, "2026-10-18")
    }

    func testDatesAreNotAmountsAndATotalMayBeOnTheNextLine() {
        XCTAssertEqual(LedgerDocumentFacts(text: "2026.10.18\n数量 3").amounts, [])
        XCTAssertEqual(LedgerDocumentFacts(text: "2026.10.18").date, "2026-10-18")
        XCTAssertEqual(LedgerDocumentFacts(text: "实付\n¥88\n99.00").amounts.first, 8_800)
        XCTAssertNil(LedgerDocumentFacts(text: "2026-02-31").date)
    }

    func testSuggestionTakesTheNearestDay() {
        let rows = [transaction("2026-10-17", 268_000, line: 1), transaction("2026-10-10", 268_000, line: 2),
                    transaction("2026-10-18", 268_001, line: 3)]
        let found = LedgerDocumentPresentation.suggestion(.init(amounts: [999, 268_000], date: "2026-10-18"), in: rows)
        XCTAssertEqual(found?.transaction.source.line, 1)
        XCTAssertEqual(found?.amount, 268_000)
        XCTAssertNil(LedgerDocumentPresentation.suggestion(.init(amounts: [268_000], date: "2026-01-01"), in: rows))
    }

    func testATieIsOnlyBrokenByAPayeeInTheFile() {
        let rows = [transaction("2026-10-18", 5_000, payee: "蓝鸟咖啡", line: 1), transaction("2026-10-18", 5_000, payee: "街角书店", line: 2)]
        XCTAssertNil(LedgerDocumentPresentation.suggestion(.init(amounts: [5_000], date: "2026-10-18"), in: rows))
        let named = LedgerDocumentPresentation.suggestion(.init(amounts: [5_000], date: "2026-10-18", text: "街角书店 收据"), in: rows)
        XCTAssertEqual(named?.transaction.source.line, 2)
    }

    func testTransactionIsFoundAgainAfterItGotALink() {
        let old = transaction("2026-10-18", 5_000, line: 10)
        let rows = [transaction("2026-10-18", 5_000, line: 40), transaction("2026-10-18", 5_000, line: 12), transaction("2026-10-18", 1, line: 10)]
        XCTAssertEqual(LedgerDocumentPresentation.current(old, in: rows)?.source.line, 12)
        XCTAssertEqual(LedgerDocumentPresentation.account(for: old), "Expenses:Home:Moving")
    }
}
