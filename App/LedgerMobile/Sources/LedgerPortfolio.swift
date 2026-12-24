import Foundation

/// What the ledger holds, valued in one currency (`/api/ledger/portfolio`).
/// Money is in hundredths of its currency; every price and rate is the
/// ledger's own.
struct LedgerPortfolio: Equatable, Sendable {
    let currency: String
    /// The currencies the page can be shown in, the chosen one first.
    let currencies: [String]
    /// The newest price among the open holdings.
    let pricedAt: String?
    let rates: [LedgerPortfolioRate]
    let totals: LedgerPortfolioTotals
    let holdings: [LedgerPortfolioAsset]
    let closed: [LedgerPortfolioAsset]
    let history: [LedgerPortfolioPoint]
}

/// How much of the portfolio's currency one `currency` buys.
struct LedgerPortfolioRate: Decodable, Equatable, Sendable {
    let currency: String
    let rate: Double
    let date: String?
}

struct LedgerPortfolioTotals: Decodable, Equatable, Sendable {
    let value: Int
    let cost: Int
    let gain: Int?
    /// Both nil when a purchase day's exchange rate is unknown.
    let priceGain: Int?
    let fxGain: Int?
    let realized: Int?
    /// Holdings left out of `value` for want of a price or a rate.
    let unvalued: Int
    /// Holdings in `value` whose cost is unknown, left out of the gain.
    let costMissing: Int

    var gainRatio: Double? { LedgerPortfolio.ratio(gain, of: cost) }
}

/// A holding, an account's part of it or one purchase, in the currency it is
/// priced in (`native…`) and in the portfolio's.
struct LedgerPortfolioFigures: Decodable, Equatable, Sendable {
    let quantity: Double
    var nativeValue: Int?
    var nativeCost: Int?
    var value: Int?
    var cost: Int?
    var gain: Int?
    var priceGain: Int?
    var fxGain: Int?

    var gainRatio: Double? { LedgerPortfolio.ratio(gain, of: cost) }
    var nativeGain: Int? {
        guard let nativeValue, let nativeCost else { return nil }
        return nativeValue - nativeCost
    }
    var nativeGainRatio: Double? { LedgerPortfolio.ratio(nativeGain, of: nativeCost) }
}

struct LedgerPortfolioQuote: Decodable, Equatable, Sendable {
    let date: String
    let amount: Double
    let currency: String
}

struct LedgerPortfolioAsset: Equatable, Identifiable, Sendable {
    /// Why a holding has no value in the portfolio's currency.
    enum Missing: String, Sendable { case price, rate }

    let figures: LedgerPortfolioFigures
    let commodity: String
    let name: String
    let price: LedgerPortfolioQuote?
    let missing: Missing?
    let realized: Int?
    let closedAt: String?
    let positions: [LedgerPortfolioPosition]
    let lots: [LedgerPortfolioLot]
    let priceHistory: [LedgerPortfolioPrice]

    var id: String { commodity }
    var title: String { name.isEmpty ? commodity : name }

    /// Average cost of one unit in the price's currency.
    var averageCost: Double? {
        guard let cost = figures.nativeCost, figures.quantity != 0 else { return nil }
        return Double(cost) / 100 / figures.quantity
    }

    /// The exchange rate the holding was bought at on average, and today's.
    var exchangeRates: (bought: Double, now: Double)? {
        guard let cost = figures.cost, let nativeCost = figures.nativeCost, nativeCost != 0,
              let value = figures.value, let nativeValue = figures.nativeValue, nativeValue != 0 else { return nil }
        return (Double(cost) / Double(nativeCost), Double(value) / Double(nativeValue))
    }
}

struct LedgerPortfolioPosition: Equatable, Identifiable, Sendable {
    let figures: LedgerPortfolioFigures
    let account: String
    let label: String
    var id: String { account }
    var title: String { label.isEmpty ? account : label }
}

struct LedgerPortfolioLot: Equatable, Sendable {
    let figures: LedgerPortfolioFigures
    let date: String
    let account: String
    let label: String
    let unitCost: Double?
    let costCurrency: String?
}

struct LedgerPortfolioPrice: Decodable, Equatable, Sendable {
    let date: String
    let amount: Double
}

/// The portfolio at the end of a day.
struct LedgerPortfolioPoint: Decodable, Equatable, Identifiable, Sendable {
    let date: String
    let value: Int
    let gain: Int
    /// What had been put in.
    var cost: Int { value - gain }
    var id: String { date }
}

// MARK: Decoding

/// Go writes an empty slice as null in places; both read as empty.
private extension KeyedDecodingContainer {
    func list<T: Decodable>(_ key: Key) throws -> [T] { try decodeIfPresent([T].self, forKey: key) ?? [] }
}

extension LedgerPortfolio: Decodable {
    private enum CodingKeys: String, CodingKey { case currency, currencies, pricedAt, rates, totals, holdings, closed, history }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(currency: try container.decode(String.self, forKey: .currency),
                  currencies: try container.list(.currencies),
                  pricedAt: try container.decodeIfPresent(String.self, forKey: .pricedAt),
                  rates: try container.list(.rates),
                  totals: try container.decode(LedgerPortfolioTotals.self, forKey: .totals),
                  holdings: try container.list(.holdings),
                  closed: try container.list(.closed),
                  history: try container.list(.history))
    }
}

extension LedgerPortfolioAsset: Decodable {
    private enum CodingKeys: String, CodingKey { case commodity, name, price, missing, realized, closedAt, positions, lots, priceHistory }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(figures: try LedgerPortfolioFigures(from: decoder),
                  commodity: try container.decode(String.self, forKey: .commodity),
                  name: try container.decodeIfPresent(String.self, forKey: .name) ?? "",
                  price: try container.decodeIfPresent(LedgerPortfolioQuote.self, forKey: .price),
                  missing: try container.decodeIfPresent(String.self, forKey: .missing).flatMap(Missing.init),
                  realized: try container.decodeIfPresent(Int.self, forKey: .realized),
                  closedAt: try container.decodeIfPresent(String.self, forKey: .closedAt),
                  positions: try container.list(.positions),
                  lots: try container.list(.lots),
                  priceHistory: try container.list(.priceHistory))
    }
}

extension LedgerPortfolioPosition: Decodable {
    private enum CodingKeys: String, CodingKey { case account, label }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(figures: try LedgerPortfolioFigures(from: decoder),
                  account: try container.decode(String.self, forKey: .account),
                  label: try container.decodeIfPresent(String.self, forKey: .label) ?? "")
    }
}

extension LedgerPortfolioLot: Decodable {
    private enum CodingKeys: String, CodingKey { case date, account, label, unitCost, costCurrency }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(figures: try LedgerPortfolioFigures(from: decoder),
                  date: try container.decode(String.self, forKey: .date),
                  account: try container.decode(String.self, forKey: .account),
                  label: try container.decodeIfPresent(String.self, forKey: .label) ?? "",
                  unitCost: try container.decodeIfPresent(Double.self, forKey: .unitCost),
                  costCurrency: try container.decodeIfPresent(String.self, forKey: .costCurrency))
    }
}

// MARK: Holdings as the page lists them

enum LedgerPortfolioGrouping: String, CaseIterable, Sendable {
    case asset, currency, account
}

/// One line of 持仓: a holding, or an account's part of one.
struct LedgerPortfolioRow: Equatable, Identifiable {
    let id: String
    let asset: LedgerPortfolioAsset
    let figures: LedgerPortfolioFigures
    /// The figures print in the holding's own currency.
    let native: Bool

    var currencyAmount: Int? { native ? figures.nativeValue : figures.value }
    var gain: Int? { native ? figures.nativeGain : figures.gain }
    var gainRatio: Double? { native ? figures.nativeGainRatio : figures.gainRatio }
    var cost: Int? { native ? figures.nativeCost : figures.cost }
    func currency(in portfolio: LedgerPortfolio) -> String { native ? asset.price?.currency ?? portfolio.currency : portfolio.currency }
}

struct LedgerPortfolioGroup: Equatable, Identifiable {
    /// The currency or the account; empty for the one group of 品种.
    let id: String
    let title: String
    /// The rows' value in the portfolio's currency.
    let value: Int
    /// The rows' value in the group's own currency (币种 only).
    let nativeValue: Int?
    let rows: [LedgerPortfolioRow]
}

extension LedgerPortfolio {
    var isEmpty: Bool { holdings.isEmpty && closed.isEmpty }
    /// Holdings the total leaves out.
    var unvalued: [LedgerPortfolioAsset] { holdings.filter { $0.figures.value == nil } }
    /// Something is priced in another currency than the portfolio's.
    var hasForeignHoldings: Bool { holdings.contains { $0.price != nil && $0.price?.currency != currency } }

    func rate(of currency: String) -> LedgerPortfolioRate? { rates.first { $0.currency == currency } }

    func share(of value: Int?) -> Double? {
        guard let value, totals.value > 0 else { return nil }
        return Double(value) / Double(totals.value)
    }

    static func ratio(_ gain: Int?, of cost: Int?) -> Double? {
        guard let gain, let cost, cost > 0 else { return nil }
        return Double(gain) / Double(cost)
    }

    /// The valued holdings, largest first; groups are ordered by their value.
    /// 币种 always prints a holding's own currency, the others when `native`.
    func groups(by grouping: LedgerPortfolioGrouping, native: Bool) -> [LedgerPortfolioGroup] {
        let valued = holdings.filter { $0.figures.value != nil }
        guard !valued.isEmpty else { return [] }
        switch grouping {
        case .asset:
            let rows = valued.map { LedgerPortfolioRow(id: $0.commodity, asset: $0, figures: $0.figures, native: native) }
            return [LedgerPortfolioGroup(id: "", title: "", value: totals.value, nativeValue: nil, rows: rows)]
        case .currency:
            return grouped(valued.map { asset in
                (asset.price?.currency ?? currency, asset.price?.currency ?? currency,
                 LedgerPortfolioRow(id: asset.commodity, asset: asset, figures: asset.figures, native: true))
            }, nativeTotal: true)
        case .account:
            return grouped(valued.flatMap { asset in
                asset.positions.map { position in
                    (position.account, position.title,
                     LedgerPortfolioRow(id: position.account + "\u{0}" + asset.commodity, asset: asset,
                                        figures: position.figures, native: native))
                }
            }, nativeTotal: false)
        }
    }

    private func grouped(_ rows: [(key: String, title: String, row: LedgerPortfolioRow)], nativeTotal: Bool) -> [LedgerPortfolioGroup] {
        Dictionary(grouping: rows) { $0.key }.map { key, members in
            let sorted = members.map(\.row).sorted { left, right in
                let (a, b) = (left.figures.value ?? 0, right.figures.value ?? 0)
                return a == b ? left.id < right.id : a > b
            }
            return LedgerPortfolioGroup(
                id: key, title: members[0].title, value: sorted.reduce(0) { $0 + ($1.figures.value ?? 0) },
                nativeValue: nativeTotal ? sorted.reduce(0) { $0 + ($1.figures.nativeValue ?? 0) } : nil, rows: sorted)
        }
        .sorted { $0.value == $1.value ? $0.id < $1.id : $0.value > $1.value }
    }
}

// MARK: Charts

/// How far back a chart looks.
enum LedgerPortfolioSpan: String, CaseIterable, Sendable {
    case threeMonths, sixMonths, year, all

    /// The first day shown when the chart ends on `end`; nil shows everything.
    func start(end: String) -> Int? {
        let days: Int
        switch self {
        case .threeMonths: days = 92
        case .sixMonths: days = 183
        case .year: days = 366
        case .all: return nil
        }
        return LedgerDayNumber.of(end).map { $0 - days }
    }

    /// The points since the span began. The last one before it comes along when
    /// a single point, or none, would be left to draw.
    func slice<Point>(_ points: [Point], end: String, date: (Point) -> String) -> [Point] {
        guard let start = start(end: end),
              let first = points.firstIndex(where: { (LedgerDayNumber.of(date($0)) ?? .min) >= start }) else {
            return self == .all ? points : Array(points.suffix(2))
        }
        return points.count - first < 2 ? Array(points.suffix(2)) : Array(points[first...])
    }
}

/// Days since 1970-01-01 of a YYYY-MM-DD date, without a formatter: a page of
/// sparklines reads thousands of them.
enum LedgerDayNumber {
    static func of(_ date: String) -> Int? {
        let parts = date.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        let shifted = month <= 2 ? year - 1 : year
        let era = (shifted >= 0 ? shifted : shifted - 399) / 400
        let yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }
}

/// A day of the 市值 / 投入 chart, on a numeric axis of days.
struct LedgerPortfolioChartPoint: Equatable {
    let day: Double
    let value: Double
    let cost: Double
}

/// A stretch where the value stays on one side of what was put in.
struct LedgerPortfolioGap: Equatable, Identifiable {
    let id: Int
    let isGain: Bool
    var points: [LedgerPortfolioChartPoint]
}

enum LedgerPortfolioChart {
    static func points(_ history: [LedgerPortfolioPoint]) -> [LedgerPortfolioChartPoint] {
        history.compactMap { point in
            LedgerDayNumber.of(point.date).map {
                LedgerPortfolioChartPoint(day: Double($0), value: Double(point.value), cost: Double(point.cost))
            }
        }
    }

    /// The area between the two lines, cut where they cross so each stretch
    /// takes one colour.
    static func gaps(_ points: [LedgerPortfolioChartPoint]) -> [LedgerPortfolioGap] {
        guard var last = points.first else { return [] }
        var gaps = [LedgerPortfolioGap(id: 0, isGain: last.value >= last.cost, points: [last])]
        for point in points.dropFirst() {
            let (before, after) = (last.value - last.cost, point.value - point.cost)
            if (after >= 0) != gaps[gaps.count - 1].isGain {
                let part = before == after ? 0 : before / (before - after)
                let level = last.value + (point.value - last.value) * part
                let crossing = LedgerPortfolioChartPoint(day: last.day + (point.day - last.day) * part, value: level, cost: level)
                gaps[gaps.count - 1].points.append(crossing)
                gaps.append(LedgerPortfolioGap(id: gaps.count, isGain: after >= 0, points: [crossing]))
            }
            gaps[gaps.count - 1].points.append(point)
            last = point
        }
        return gaps
    }

    /// The y axis: every value with a little air, never a flat line's zero span.
    static func domain(_ values: [Double]) -> ClosedRange<Double> {
        guard let low = values.min(), let high = values.max() else { return 0...1 }
        let pad = high > low ? (high - low) * 0.08 : max(abs(high) * 0.01, 1)
        return (low - pad)...(high + pad)
    }

    /// The history index closest to a day.
    static func nearest(_ day: Double, in points: [LedgerPortfolioChartPoint]) -> Int? {
        points.indices.min { abs(points[$0].day - day) < abs(points[$1].day - day) }
    }

    /// A holding's last year of prices in a unit square, y up; empty with
    /// fewer than two prices.
    static func sparkline(_ prices: [LedgerPortfolioPrice]) -> [(x: Double, y: Double)] {
        guard let end = prices.last?.date else { return [] }
        let shown = LedgerPortfolioSpan.year.slice(prices, end: end, date: \.date).compactMap { price in
            LedgerDayNumber.of(price.date).map { (day: Double($0), amount: price.amount) }
        }
        guard shown.count > 1, let first = shown.first, let last = shown.last, last.day > first.day else { return [] }
        let amounts = shown.map(\.amount)
        let (low, high) = (amounts.min() ?? 0, amounts.max() ?? 0)
        return shown.map { point in
            (x: (point.day - first.day) / (last.day - first.day), y: high > low ? (point.amount - low) / (high - low) : 0.5)
        }
    }
}
