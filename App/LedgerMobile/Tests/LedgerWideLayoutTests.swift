import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerWideLayoutTests: XCTestCase {
    // MARK: Breakpoints

    func testPhoneNeverSplitsOrWidens() {
        // An iPhone in landscape can be wider than the breakpoints.
        XCTAssertFalse(LedgerWideLayout.splitsAccounts(width: 932, isPhone: true))
        XCTAssertEqual(LedgerWideLayout.columns(contentWidth: 1_000, isPhone: true), 1)
        XCTAssertFalse(LedgerWideLayout.usesColumns(contentWidth: 900, isPhone: true))
        XCTAssertFalse(LedgerWideLayout.accountDetailSideBySide(paneWidth: 1_000, isPhone: true))
    }

    func testAccountsSplitFromNineHundredPoints() {
        XCTAssertFalse(LedgerWideLayout.splitsAccounts(width: 0, isPhone: false))
        XCTAssertFalse(LedgerWideLayout.splitsAccounts(width: 899, isPhone: false))
        XCTAssertTrue(LedgerWideLayout.splitsAccounts(width: 900, isPhone: false))
    }

    func testAccountListWidthStaysWithinBounds() {
        XCTAssertEqual(LedgerWideLayout.accountListWidth(pageWidth: 900), 300)
        XCTAssertEqual(LedgerWideLayout.accountListWidth(pageWidth: 1_100), 330)
        XCTAssertEqual(LedgerWideLayout.accountListWidth(pageWidth: 2_000), 360)
    }

    func testReportColumnsNeedTheReadableColumn() {
        XCTAssertEqual(LedgerWideLayout.columns(contentWidth: nil, isPhone: false), 1)
        XCTAssertEqual(LedgerWideLayout.columns(contentWidth: 959, isPhone: false), 1)
        XCTAssertEqual(LedgerWideLayout.columns(contentWidth: 960, isPhone: false), 2)
    }

    func testColumnsRowsFromSevenHundredTwentyPoints() {
        XCTAssertFalse(LedgerWideLayout.usesColumns(contentWidth: nil, isPhone: false))
        XCTAssertFalse(LedgerWideLayout.usesColumns(contentWidth: 719, isPhone: false))
        XCTAssertTrue(LedgerWideLayout.usesColumns(contentWidth: 720, isPhone: false))
    }

    func testSearchColumnsFromNineHundredPoints() {
        XCTAssertFalse(LedgerWideLayout.usesSearchColumns(contentWidth: 1_000, isPhone: true))
        XCTAssertFalse(LedgerWideLayout.usesSearchColumns(contentWidth: nil, isPhone: false))
        XCTAssertFalse(LedgerWideLayout.usesSearchColumns(contentWidth: 899, isPhone: false))
        XCTAssertTrue(LedgerWideLayout.usesSearchColumns(contentWidth: 900, isPhone: false))
    }

    func testAccountDetailSideBySide() {
        XCTAssertFalse(LedgerWideLayout.accountDetailSideBySide(paneWidth: 819, isPhone: false))
        XCTAssertTrue(LedgerWideLayout.accountDetailSideBySide(paneWidth: 820, isPhone: false))
    }

    // MARK: Holdings table (invented figures)

    private func holding(_ commodity: String, name: String = "", quantity: Double = 10,
                         cost: Int?, market: Int?, accounts: Int = 1) -> LedgerInvestmentHolding {
        LedgerInvestmentHolding(commodity: commodity, commodityName: name, totalQuantity: quantity, averageCost: nil,
                                totalCostValueCny: cost, totalMarketValueCny: market, accountCount: accounts,
                                realizedPnlCny: nil)
    }

    private func summary(_ holdings: [LedgerInvestmentHolding], total: Int) -> LedgerInvestmentSummary {
        LedgerInvestmentSummary(totalMarketValueCny: total, realizedPnlCny: nil, holdings: holdings,
                                positions: [], updatedAt: nil)
    }

    func testRowDerivesProfitRatioAndShare() {
        let row = InvestmentHoldingTableRow(
            holding: holding("FUNDA", name: "示例指数基金", cost: 80_000, market: 100_000), totalMarketValue: 400_000)
        XCTAssertEqual(row.name, "示例指数基金")
        XCTAssertEqual(row.symbol, "FUNDA")
        XCTAssertEqual(row.profit, 20_000)
        XCTAssertEqual(row.profitRatio ?? 0, 0.25, accuracy: 0.0001)
        XCTAssertEqual(row.share ?? 0, 0.25, accuracy: 0.0001)
    }

    func testRowWithoutCostOrValuationLeavesDerivedFiguresEmpty() {
        let noCost = InvestmentHoldingTableRow(holding: holding("STKB", cost: nil, market: 5_000), totalMarketValue: 10_000)
        XCTAssertEqual(noCost.name, "STKB")
        XCTAssertEqual(noCost.symbol, "")
        XCTAssertNil(noCost.profit)
        XCTAssertNil(noCost.profitRatio)
        XCTAssertEqual(noCost.share ?? 0, 0.5, accuracy: 0.0001)

        let noValue = InvestmentHoldingTableRow(holding: holding("STKC", cost: 3_000, market: nil), totalMarketValue: 10_000)
        XCTAssertNil(noValue.profit)
        XCTAssertNil(noValue.share)

        let zeroCost = InvestmentHoldingTableRow(holding: holding("GIFT", cost: 0, market: 1_000), totalMarketValue: 0)
        XCTAssertEqual(zeroCost.profit, 1_000)
        XCTAssertNil(zeroCost.profitRatio)
        XCTAssertNil(zeroCost.share)
    }

    func testRowsSortByMarketValueThenName() {
        let rows = InvestmentHoldingTableRow.rows(summary([
            holding("SMALL", cost: 100, market: 1_000),
            holding("NOVAL2", cost: 100, market: nil),
            holding("BIG", cost: 100, market: 9_000),
            holding("NOVAL1", cost: 100, market: nil),
        ], total: 10_000))
        XCTAssertEqual(rows.map(\.id), ["BIG", "SMALL", "NOVAL1", "NOVAL2"])
    }

    func testAllocationFoldsTheRestIntoOneShare() {
        let rows = InvestmentHoldingTableRow.rows(summary([
            holding("A", cost: nil, market: 5_000),
            holding("B", cost: nil, market: 3_000),
            holding("C", cost: nil, market: 1_500),
            holding("D", cost: nil, market: 500),
            holding("E", cost: nil, market: nil),
        ], total: 10_000))
        let allocation = InvestmentHoldingTableRow.allocation(rows, limit: 2)
        XCTAssertEqual(allocation.shown.map(\.id), ["A", "B"])
        XCTAssertEqual(allocation.remainder ?? 0, 0.2, accuracy: 0.0001)

        XCTAssertNil(InvestmentHoldingTableRow.allocation(rows, limit: 6).remainder)
    }
}
