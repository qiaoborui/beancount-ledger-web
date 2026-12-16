import Foundation
import XCTest
@testable import LedgerMobile

final class TransactionTableTests: XCTestCase {
    // MARK: Fixtures (invented)

    private func transaction(_ date: String, payee: String = "", narration: String = "",
                             tags: [String] = [], line: Int,
                             postings: [(String, String)], withEntry: Bool = true) -> LedgerTransaction {
        let entry = LedgerTransactionEntry(
            date: date, payee: payee, narration: narration, metadata: ["note": .string("keep")], tags: tags,
            links: ["trip-link"],
            postings: postings.map { LedgerTransactionEntryPosting(account: $0.0, amount: $0.1, currency: "CNY") })
        return LedgerTransaction(
            date: date, payee: payee, narration: narration, tags: tags.isEmpty ? nil : tags,
            postings: postings.map {
                LedgerPosting(account: $0.0, amount: Self.minorUnits($0.1), currency: "CNY")
            },
            editableEntry: withEntry ? entry : nil,
            source: TransactionSource(file: "ledger/2026-03.bean", line: line, hash: "hash-\(line)"))
    }

    private static func minorUnits(_ amount: String) -> Int {
        NSDecimalNumber(string: amount).multiplying(by: 100).intValue
    }

    private var lunch: LedgerTransaction {
        transaction("2026-03-02", payee: "示例面馆", narration: "午饭", tags: ["work"], line: 10,
                    postings: [("Expenses:Food:Dining", "32.50"), ("Assets:Bank:Demo", "-32.50")])
    }
    private var salary: LedgerTransaction {
        transaction("2026-03-01", payee: "示例公司", narration: "工资", line: 4,
                    postings: [("Assets:Bank:Demo", "8000.00"), ("Income:Salary", "-8000.00")])
    }
    private var transfer: LedgerTransaction {
        transaction("2026-03-02", narration: "还卡", line: 20,
                    postings: [("Liabilities:Card:Demo", "500.00"), ("Assets:Bank:Demo", "-500.00")])
    }
    private var split: LedgerTransaction {
        transaction("2026-03-03", payee: "示例超市", tags: ["home", "work"], line: 30,
                    postings: [("Expenses:Food:Groceries", "40.00"), ("Expenses:Home:Supplies", "10.00"),
                               ("Assets:Bank:Demo", "-50.00")])
    }

    // MARK: Rows and sorting

    func testRowsFlattenFieldsAndSignAmounts() {
        let rows = TransactionTableSorting.rows([lunch, salary, transfer],
            accountLabels: ["Assets:Bank:Demo": "示例银行", "Expenses:Food:Dining": "餐饮"])
        let byPayee = Dictionary(uniqueKeysWithValues: rows.map { ($0.payee, $0) })
        let lunchRow = byPayee["示例面馆"]!
        XCTAssertEqual(lunchRow.note, "午饭")
        XCTAssertEqual(lunchRow.signedMinorUnits, -3250)
        XCTAssertEqual(lunchRow.accounts, "示例银行 → 餐饮")
        XCTAssertEqual(lunchRow.category, "餐饮")
        XCTAssertEqual(lunchRow.tagText, "#work")
        XCTAssertEqual(byPayee["示例公司"]!.signedMinorUnits, 800000)
        // A narration-only transfer shows its narration as the title and no note.
        let transferRow = byPayee["还卡"]!
        XCTAssertEqual(transferRow.note, "")
        XCTAssertEqual(transferRow.kind, .transfer)
        XCTAssertEqual(transferRow.signedMinorUnits, 50000)
        XCTAssertEqual(transferRow.accounts, "示例银行 → Demo")
    }

    func testDefaultOrderIsNewestDayFirstKeepingWindowOrderWithinADay() {
        let rows = TransactionTableSorting.rows([salary, lunch, transfer], accountLabels: [:])
        XCTAssertEqual(rows.map(\.transaction.source.line), [10, 20, 4])
        XCTAssertEqual(rows.map(\.sequence), [0, 1, 2])
    }

    func testSortingByAmountAndDateBreaksTiesByListOrder() {
        let rows = TransactionTableSorting.rows([lunch, salary, transfer, split], accountLabels: [:])
        let byAmount = TransactionTableSorting.sorted(rows, using: [KeyPathComparator(\.signedMinorUnits)])
        XCTAssertEqual(byAmount.map(\.signedMinorUnits), [-5000, -3250, 50000, 800000])
        let oldestFirst = TransactionTableSorting.sorted(rows, using: [KeyPathComparator(\.date, order: .forward)])
        XCTAssertEqual(oldestFirst.map(\.transaction.source.line), [4, 10, 20, 30])
        let newestFirst = TransactionTableSorting.sorted(rows, using: [KeyPathComparator(\.date, order: .reverse)])
        // Same-day rows keep the list's order (10 before 20) in either direction.
        XCTAssertEqual(newestFirst.map(\.transaction.source.line), [30, 10, 20, 4])
    }

    func testDayStartsMarkOnlyTheFirstRowOfEachDay() {
        let rows = TransactionTableSorting.rows([lunch, transfer, salary], accountLabels: [:])
        let starts = TransactionTableSorting.dayStarts(rows)
        XCTAssertEqual(Set(rows.filter { starts.contains($0.id) }.map(\.transaction.source.line)), [10, 4])
    }

    // MARK: TSV

    func testTSVHasHeaderTabSeparatedCellsAndPlainDecimals() {
        let noisy = transaction("2026-03-04", payee: "示例\t书店", narration: "第一行\n第二行", line: 40,
                                postings: [("Expenses:Books", "1234.05"), ("Assets:Bank:Demo", "-1234.05")])
        let rows = TransactionTableSorting.rows([noisy, salary], accountLabels: [:])
        let lines = TransactionTableTSV.text(rows, amountsVisible: true).split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(lines.count, 4) // header, two rows, trailing newline
        XCTAssertEqual(lines[0].split(separator: "\t").count, TransactionTableTSV.header.count)
        let first = lines[1].split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(first.count, 8)
        XCTAssertEqual(first[0], "2026-03-04")
        XCTAssertEqual(first[1], "示例 书店")
        XCTAssertEqual(first[2], "第一行 第二行")
        XCTAssertEqual(first[6], "-1234.05")
        XCTAssertEqual(first[7], "CNY")
        XCTAssertEqual(lines[2].split(separator: "\t", omittingEmptySubsequences: false).map(String.init)[6], "8000.00")
    }

    func testTSVMasksHiddenAmounts() {
        let rows = TransactionTableSorting.rows([lunch], accountLabels: [:])
        let text = TransactionTableTSV.text(rows, amountsVisible: false)
        XCTAssertFalse(text.contains("32.50"))
        XCTAssertFalse(text.contains("3250"))
        XCTAssertTrue(text.contains("示例面馆"))
    }

    func testDecimalFormatting() {
        XCTAssertEqual(TransactionTableTSV.decimal(0), "0.00")
        XCTAssertEqual(TransactionTableTSV.decimal(5), "0.05")
        XCTAssertEqual(TransactionTableTSV.decimal(-120), "-1.20")
        XCTAssertEqual(TransactionTableTSV.decimal(123_456_789), "1234567.89")
    }

    // MARK: Batch plans

    func testCategoryEditMovesTheOneCategoryOnItsOwnSideOnly() {
        let plan = TransactionBatchPlan.make([lunch, salary, transfer, split], edit: .category("Expenses:Food:Takeout"))
        XCTAssertEqual(plan.changes.map(\.original.source.line), [10])
        let entry = plan.changes[0].entry
        XCTAssertEqual(entry.postings.map(\.account), ["Expenses:Food:Takeout", "Assets:Bank:Demo"])
        XCTAssertEqual(entry.postings.map(\.amount), ["32.50", "-32.50"])
        // Everything else on the entry is kept.
        XCTAssertEqual(entry.payee, "示例面馆")
        XCTAssertEqual(entry.narration, "午饭")
        XCTAssertEqual(entry.tags, ["work"])
        XCTAssertEqual(entry.links, ["trip-link"])
        XCTAssertEqual(entry.metadata["note"], .string("keep"))
        XCTAssertEqual(entry.date, "2026-03-02")
        let reasons = Dictionary(uniqueKeysWithValues: plan.skipped.map { ($0.original.source.line, $0.reason) })
        XCTAssertEqual(reasons, [4: .otherSide, 20: .transfer, 30: .multipleCategories])
    }

    func testCategoryEditSkipsUnchangedAndUneditable() {
        let uneditable = transaction("2026-03-02", payee: "示例面馆", line: 11,
                                 postings: [("Expenses:Food:Dining", "1.00"), ("Assets:Bank:Demo", "-1.00")], withEntry: false)
        let plan = TransactionBatchPlan.make([lunch, uneditable], edit: .category("Expenses:Food:Dining"))
        XCTAssertTrue(plan.changes.isEmpty)
        XCTAssertEqual(plan.skippedCount(.unchanged), 1)
        XCTAssertEqual(plan.skippedCount(.notEditable), 1)
    }

    func testIncomeCategoryEdit() {
        let plan = TransactionBatchPlan.make([salary, lunch], edit: .category("Income:Bonus"))
        XCTAssertEqual(plan.changes.count, 1)
        XCTAssertEqual(plan.changes[0].entry.postings.map(\.account), ["Assets:Bank:Demo", "Income:Bonus"])
        XCTAssertEqual(plan.skipped.map(\.reason), [.otherSide])
    }

    func testPayeeEditTrimsAndSkipsUnchanged() {
        let plan = TransactionBatchPlan.make([lunch, salary], edit: .payee("  示例公司 \n"))
        XCTAssertEqual(plan.changes.map(\.original.source.line), [10])
        XCTAssertEqual(plan.changes[0].entry.payee, "示例公司")
        XCTAssertEqual(plan.changes[0].entry.postings, lunch.editableEntry?.postings)
        XCTAssertEqual(plan.skipped.map(\.reason), [.unchanged])
    }

    func testRemoveTagsKeepsOtherTags() {
        let plan = TransactionBatchPlan.make([split, lunch, salary], edit: .removeTags(["#work"]))
        XCTAssertEqual(plan.changes.map(\.original.source.line), [30, 10])
        XCTAssertEqual(plan.changes[0].entry.tags, ["home"])
        XCTAssertEqual(plan.changes[1].entry.tags, [])
        XCTAssertEqual(plan.skipped.map(\.reason), [.unchanged])
    }

    func testPreviewMatchesPlanForLoadedRows() {
        let rows = [lunch, salary, transfer, split]
        let preview = TransactionBatchPlan.preview(rows, edit: .category("Expenses:Food:Takeout"))
        let plan = TransactionBatchPlan.make(rows, edit: .category("Expenses:Food:Takeout"))
        XCTAssertEqual(preview.changes, plan.changes.count)
        XCTAssertEqual(preview.skipped, plan.skipped.count)
    }

    func testCategoryTargetValidation() {
        XCTAssertTrue(TransactionBatchPlan.isValidCategoryTarget("Expenses:Food"))
        XCTAssertTrue(TransactionBatchPlan.isValidCategoryTarget("Income:Salary"))
        XCTAssertFalse(TransactionBatchPlan.isValidCategoryTarget("Expenses"))
        XCTAssertFalse(TransactionBatchPlan.isValidCategoryTarget("Assets:Bank:Demo"))
    }
}
