import XCTest
@testable import LedgerMobile

final class ImportConfirmTests: XCTestCase {
    func testAnExpenseWithoutACategoryAsksForWhereItWent() throws {
        var draft = ImportConfirmDraft(entry: entry(category: "Expenses:Unknown"))
        XCTAssertEqual(draft.kind, .expense)
        XCTAssertEqual(draft.missingSide, .to)
        XCTAssertEqual(draft.categories(.to), .expense)
        XCTAssertNil(draft.categories(.from))
        XCTAssertNil(draft.result)

        draft.pick("Expenses:Food", .to)
        let result = try XCTUnwrap(draft.result)
        XCTAssertEqual(result.categoryAccount, "Expenses:Food")
        XCTAssertEqual(result.postings.map(\.account), ["Expenses:Food", "Assets:Wallet"])
        XCTAssertEqual(result.postings.map(\.amount), ["10.00", "-10.00"])
    }

    func testAnExpenseCanTurnIntoATransferBetweenTwoAccounts() throws {
        var draft = ImportConfirmDraft(entry: entry(category: "Expenses:Unknown"))
        draft.select(.transfer)
        XCTAssertNil(draft.categories(.to))
        draft.pick("Assets:Bank", .to)
        XCTAssertEqual(ImportConfirmDraft.kind(of: try XCTUnwrap(draft.result)), .transfer)

        draft.swap()
        let swapped = try XCTUnwrap(draft.result)
        XCTAssertEqual(draft.account(.from), "Assets:Bank")
        XCTAssertEqual(swapped.postings.first { $0.account == "Assets:Bank" }?.amount, "-10.00")

        // Leaving the transfer gives the bill's account its own side back.
        draft.select(.expense)
        XCTAssertEqual(draft.account(.from), "Assets:Wallet")
        XCTAssertEqual(draft.missingSide, .to)
    }

    func testATransferNeverKeepsOneAccountOnBothSides() {
        var draft = ImportConfirmDraft(entry: entry(category: "Assets:Bank"))
        XCTAssertEqual(draft.kind, .transfer)
        draft.pick("Assets:Bank", .from)
        XCTAssertEqual(draft.missingSide, .to)
        XCTAssertFalse(draft.isComplete)
    }

    func testMoneyInPutsTheBillsAccountOnTheReceivingSide() throws {
        var draft = ImportConfirmDraft(entry: entry(category: "Income:Unknown", moneyIn: true))
        XCTAssertEqual(draft.kind, .income)
        XCTAssertEqual(draft.account(.to), "Assets:Wallet")
        XCTAssertEqual(draft.missingSide, .from)
        // A refund: an expense that came back.
        draft.select(.expense)
        draft.pick("Expenses:Food", .from)
        XCTAssertEqual(try XCTUnwrap(draft.result).postings.map(\.amount), ["-10.00", "10.00"])
    }

    func testAMissingPaymentAccountIsAskedForAndFoundInItsMethod() throws {
        let entries = [
            entry("a", category: "Expenses:Food", funding: "Assets:Unknown", method: "亲属卡"),
            entry("b", category: "Expenses:Food", funding: "Assets:Unknown", method: "亲属卡"),
            entry("c", category: "Expenses:Food", method: "亲属卡"),
            entry("d", category: "Expenses:Food", funding: "Assets:Unknown", method: "零钱"),
        ]
        var draft = ImportConfirmDraft(entry: entries[0])
        XCTAssertEqual(draft.missingSide, .from)
        XCTAssertEqual(ImportFundingMapping.sharingMissingMethod(with: entries[0], in: entries), ["b"])
        XCTAssertEqual(ImportFundingMapping.sharingMissingMethod(with: entries[2], in: entries), [])
        draft.pick("Assets:Bank", .from)
        XCTAssertEqual(try XCTUnwrap(draft.result).fundingAccount, "Assets:Bank")
    }

    func testComingBackToAKindBringsBackItsCategory() {
        var draft = ImportConfirmDraft(entry: entry(category: "Expenses:Food"))
        draft.select(.transfer)
        XCTAssertEqual(draft.account(.to), "")
        draft.select(.expense)
        XCTAssertEqual(draft.account(.to), "Expenses:Food")
        XCTAssertEqual(draft.result, draft.entry)
    }

    /// An amount read out of a PDF waits for the person even with both accounts
    /// known, and confirming it is the check.
    func testConfirmingAnEntryReadFromAPDFClearsItsMark() throws {
        var read = entry(category: "Expenses:Food")
        XCTAssertFalse(ImportReviewQueue.needsPerson(read))
        read.flag = "!"
        XCTAssertEqual(ImportReviewQueue(entries: [read], included: [read.id]).pendingIDs, [read.id])
        let confirmed = try XCTUnwrap(ImportConfirmDraft(entry: read).result)
        XCTAssertEqual(confirmed.flag, "*")
        XCTAssertFalse(ImportReviewQueue.needsPerson(confirmed))
    }

    func testTheQueueKeepsItsCountAndLeavesSkippedEntriesBehind() throws {
        XCTAssertNil(ImportConfirmQueue(pending: []))
        var queue = try XCTUnwrap(ImportConfirmQueue(pending: ["a", "b", "c"]))
        // "a" is skipped and "b" was settled along with it.
        XCTAssertTrue(queue.advance(pending: ["a", "c"]))
        XCTAssertEqual(queue.current, "c")
        XCTAssertEqual(queue.ids.count, 3)
        XCTAssertTrue(queue.isLast)
        XCTAssertFalse(queue.advance(pending: ["a"]))
    }

    func testTheSummaryKeepsTransfersOutOfSpending() {
        let summary = ImportWriteSummary([
            entry("a", category: "Expenses:Food", amount: 30),
            entry("b", category: "Expenses:Food", amount: 5, moneyIn: true),
            entry("c", category: "Expenses:Unknown", amount: 75),
            entry("d", category: "Assets:Bank", amount: 2000),
            entry("e", category: "Income:Other", amount: 88, moneyIn: true),
            entry("f", category: "Expenses:Food", amount: 3, currency: "USD"),
        ])
        XCTAssertEqual(summary.currency, "CNY")
        XCTAssertEqual(summary.count, 6)
        XCTAssertEqual(summary.expense, 10_000)
        XCTAssertEqual(summary.categories.map(\.account), ["", "Expenses:Food"])
        XCTAssertEqual(summary.categories.map(\.count), [1, 2])
        XCTAssertEqual(summary.transfers.minorUnits, 200_000)
        XCTAssertEqual(summary.income.minorUnits, 8_800)
        XCTAssertEqual(summary.others.map(\.account), ["USD"])
        XCTAssertEqual(summary.shares(limit: 6), [0.75, 0.25])
        XCTAssertEqual(summary.shares(limit: 1), [1])
        XCTAssertEqual(ImportWriteSummary([]).shares(limit: 6), [])
    }

    func testDatesPrintAsOneRange() {
        XCTAssertEqual(ImportDateText.range("2026-12-01", "2026-12-22"), "12月1日至12月22日")
        XCTAssertEqual(ImportDateText.range(nil, "2026-12-22"), "12月22日")
        XCTAssertNil(ImportDateText.range(nil, nil))
        XCTAssertEqual(ImportDateText.day("someday"), "someday")
    }

    func testTilesListRecordedChannelsLongestAgoFirst() throws {
        let documents = [document("wechat", end: "2026-11-30"), document("alipay", end: "2026-11-12")]
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-24T00:00:00Z"))
        let tiles = ImportChannelTiles(LedgerImportHistory.channelStatuses(documents: documents, referenceDate: day))
        XCTAssertEqual(tiles.recorded.map(\.id), ["alipay", "wechat"])
        XCTAssertEqual(tiles.recorded.map(\.daysSinceCoverage), [42, 24])
        XCTAssertEqual(ImportChannelTiles.progress(tiles.recorded[0]), 1)
        XCTAssertFalse(tiles.others.isEmpty)
        XCTAssertFalse(tiles.others.contains { ["alipay", "wechat"].contains($0.id) })
    }

    private func document(_ provider: String, end: String) -> LedgerImportDocument {
        LedgerImportDocument(path: "\(provider).csv", name: "\(provider).csv", year: "2026", ext: ".csv", provider: provider,
                             dateStart: "2026-11-01", dateEnd: end, size: 1, modTime: "2026-12-01T00:00:00Z")
    }

    private func entry(_ id: String = "a", category: String, funding: String = "Assets:Wallet", amount: Double = 10,
                       moneyIn: Bool = false, method: String? = nil, currency: String = "CNY") -> LedgerImportEntry {
        let text = String(format: "%.2f", amount)
        return LedgerImportEntry(
            id: id, date: "2026-12-18", flag: "*", payee: "商户", narration: "", source: "wechat", orderID: nil,
            merchantID: nil, payTime: nil, method: method, transactionType: nil, status: nil, type: nil,
            categoryAccount: category, fundingAccount: funding, amount: amount, currency: currency, metadata: [:],
            postings: [
                posting(category, moneyIn ? "-" + text : text, currency), posting(funding, moneyIn ? text : "-" + text, currency),
            ])
    }

    private func posting(_ account: String, _ amount: String, _ currency: String) -> LedgerImportPosting {
        LedgerImportPosting(account: account, amount: amount, currency: currency, priceKind: nil, priceAmount: nil, priceCurrency: nil)
    }
}
