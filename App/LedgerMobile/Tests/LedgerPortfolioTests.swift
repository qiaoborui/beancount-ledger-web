import XCTest
@testable import LedgerMobile

/// Invented holdings throughout.
final class LedgerPortfolioTests: XCTestCase {
    private func figures(_ quantity: Double = 10, native: Int?, nativeCost: Int? = nil, value: Int?, cost: Int? = nil) -> LedgerPortfolioFigures {
        LedgerPortfolioFigures(quantity: quantity, nativeValue: native, nativeCost: nativeCost, value: value, cost: cost,
                               gain: value.flatMap { value in cost.map { value - $0 } })
    }

    private func asset(_ commodity: String, currency: String?, _ figures: LedgerPortfolioFigures,
                       accounts: [(String, LedgerPortfolioFigures)] = [], prices: [LedgerPortfolioPrice] = []) -> LedgerPortfolioAsset {
        LedgerPortfolioAsset(figures: figures, commodity: commodity, name: "",
                             price: currency.map { LedgerPortfolioQuote(date: "2026-08-28", amount: 1, currency: $0) },
                             missing: figures.value == nil ? (currency == nil ? .price : .rate) : nil, realized: nil, closedAt: nil,
                             positions: accounts.map { LedgerPortfolioPosition(figures: $0.1, account: $0.0, label: "") },
                             lots: [], priceHistory: prices)
    }

    private func portfolio(_ holdings: [LedgerPortfolioAsset]) -> LedgerPortfolio {
        let value = holdings.reduce(0) { $0 + ($1.figures.value ?? 0) }
        return LedgerPortfolio(
            currency: "CNY", currencies: ["CNY", "USD"], pricedAt: nil, rates: [],
            totals: LedgerPortfolioTotals(value: value, cost: 0, gain: nil, priceGain: nil, fxGain: nil, realized: nil, unvalued: 0, costMissing: 0),
            holdings: holdings, closed: [], history: [])
    }

    private var sample: LedgerPortfolio {
        portfolio([
            asset("WORLD", currency: "USD", figures(native: 1_000, nativeCost: 800, value: 7_000, cost: 5_600),
                  accounts: [("Assets:B", figures(8, native: 800, value: 5_600)), ("Assets:A", figures(2, native: 200, value: 1_400))]),
            asset("HOME", currency: "CNY", figures(native: 4_000, nativeCost: 5_000, value: 4_000, cost: 5_000),
                  accounts: [("Assets:A", figures(native: 4_000, value: 4_000))]),
            asset("BOND", currency: "USD", figures(native: 100, value: 700), accounts: [("Assets:B", figures(native: 100, value: 700))]),
            asset("YEN", currency: "JPY", figures(native: 9_000, value: nil)),
            asset("PRIVATE", currency: nil, figures(native: nil, value: nil)),
        ])
    }

    func testAssetsStayInOneGroupAndLeaveOutTheUnvalued() {
        let groups = sample.groups(by: .asset, native: false)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].rows.map(\.asset.commodity), ["WORLD", "HOME", "BOND"])
        XCTAssertEqual(groups[0].rows[0].currencyAmount, 7_000)
        XCTAssertEqual(groups[0].rows[0].gain, 1_400)
        XCTAssertEqual(sample.unvalued.map(\.commodity), ["YEN", "PRIVATE"])
        XCTAssertEqual(portfolio([asset("PRIVATE", currency: nil, figures(native: nil, value: nil))]).groups(by: .asset, native: false), [])
    }

    func testCurrencyGroupsAlwaysPrintTheirOwnCurrency() {
        let groups = sample.groups(by: .currency, native: false)
        XCTAssertEqual(groups.map(\.id), ["USD", "CNY"])
        XCTAssertEqual(groups[0].value, 7_700)
        XCTAssertEqual(groups[0].nativeValue, 1_100)
        XCTAssertEqual(groups[0].rows[0].currencyAmount, 1_000)
        XCTAssertEqual(groups[0].rows[0].gainRatio ?? 0, 0.25, accuracy: 0.0001)
        XCTAssertEqual(groups[0].rows[0].currency(in: sample), "USD")
    }

    func testAccountGroupsSplitAHoldingByAccount() {
        let groups = sample.groups(by: .account, native: true)
        XCTAssertEqual(groups.map(\.id), ["Assets:B", "Assets:A"])
        XCTAssertEqual(groups.map(\.value), [6_300, 5_400])
        XCTAssertEqual(groups[1].rows.map(\.asset.commodity), ["HOME", "WORLD"])
        XCTAssertEqual(groups[1].rows[1].currencyAmount, 200)
        XCTAssertNil(groups[1].rows[1].gainRatio)
        XCTAssertEqual(Set(groups.flatMap(\.rows).map(\.id)).count, 4)
    }

    func testRatiosAndRatesNeedAPositiveCost() {
        XCTAssertNil(LedgerPortfolio.ratio(100, of: 0))
        XCTAssertNil(LedgerPortfolio.ratio(nil, of: 100))
        XCTAssertEqual(LedgerPortfolio.ratio(-25, of: 100) ?? 0, -0.25, accuracy: 0.0001)
        let world = sample.holdings[0]
        XCTAssertEqual(world.averageCost ?? 0, 0.8, accuracy: 0.0001)
        XCTAssertEqual(world.exchangeRates?.bought ?? 0, 7, accuracy: 0.0001)
        XCTAssertNil(sample.holdings[2].exchangeRates)
        XCTAssertTrue(sample.hasForeignHoldings)
    }

    func testDayNumbers() {
        XCTAssertEqual(LedgerDayNumber.of("1970-01-01"), 0)
        XCTAssertEqual(LedgerDayNumber.of("2000-03-01"), 11_017)
        XCTAssertEqual((LedgerDayNumber.of("2028-03-01") ?? 0) - (LedgerDayNumber.of("2028-02-28") ?? 0), 2)
        XCTAssertNil(LedgerDayNumber.of("2026-13-01"))
        XCTAssertNil(LedgerDayNumber.of("today"))
    }

    func testSpanKeepsAtLeastTwoPoints() {
        let points = ["2025-01-31", "2026-05-01", "2026-08-01", "2026-08-30"].map { LedgerPortfolioPoint(date: $0, value: 1, gain: 0) }
        func dates(_ span: LedgerPortfolioSpan, _ points: [LedgerPortfolioPoint]) -> [String] {
            span.slice(points, end: "2026-08-30", date: \.date).map(\.date)
        }
        XCTAssertEqual(dates(.threeMonths, points), ["2026-08-01", "2026-08-30"])
        XCTAssertEqual(dates(.year, points).count, 3)
        XCTAssertEqual(dates(.all, points).count, 4)
        XCTAssertEqual(dates(.threeMonths, [points[0], points[3]]), ["2025-01-31", "2026-08-30"])
        XCTAssertEqual(dates(.year, []), [])
    }

    func testGapsAreCutWhereTheLinesCross() {
        func point(_ day: Double, _ value: Double, _ cost: Double) -> LedgerPortfolioChartPoint {
            LedgerPortfolioChartPoint(day: day, value: value, cost: cost)
        }
        let gaps = LedgerPortfolioChart.gaps([point(0, 100, 100), point(10, 120, 100), point(20, 80, 100), point(30, 70, 100)])
        XCTAssertEqual(gaps.map(\.isGain), [true, false])
        XCTAssertEqual(gaps[0].points.last, point(15, 100, 100))
        XCTAssertEqual(gaps[1].points.first, point(15, 100, 100))
        XCTAssertEqual(gaps[1].points.count, 3)
        XCTAssertEqual(LedgerPortfolioChart.gaps([]), [])
    }

    func testGapMeetsWhereTheCostLineMovesToo() {
        let gaps = LedgerPortfolioChart.gaps([
            LedgerPortfolioChartPoint(day: 0, value: 110, cost: 100), LedgerPortfolioChartPoint(day: 10, value: 190, cost: 200),
        ])
        XCTAssertEqual(gaps[0].points.last, LedgerPortfolioChartPoint(day: 5, value: 150, cost: 150))
    }

    func testDomainAndNearest() {
        XCTAssertEqual(LedgerPortfolioChart.domain([0, 100]), -8...108)
        XCTAssertGreaterThan(LedgerPortfolioChart.domain([5, 5]).upperBound, 5)
        let points = [0.0, 7, 14].map { LedgerPortfolioChartPoint(day: $0, value: 0, cost: 0) }
        XCTAssertEqual(LedgerPortfolioChart.nearest(9, in: points), 1)
        XCTAssertNil(LedgerPortfolioChart.nearest(9, in: []))
    }

    func testSparklineCoversTheLastYear() {
        func price(_ date: String, _ amount: Double) -> LedgerPortfolioPrice { LedgerPortfolioPrice(date: date, amount: amount) }
        let line = LedgerPortfolioChart.sparkline([price("2020-01-01", 900), price("2026-01-01", 10), price("2026-01-11", 20), price("2026-01-21", 15)])
        XCTAssertEqual(line.map(\.x), [0, 0.5, 1])
        XCTAssertEqual(line.map(\.y), [0, 1, 0.5])
        XCTAssertEqual(LedgerPortfolioChart.sparkline([price("2026-01-01", 3), price("2026-02-01", 3)]).map(\.y), [0.5, 0.5])
        XCTAssertTrue(LedgerPortfolioChart.sparkline([price("2026-01-01", 10)]).isEmpty)
    }
}
