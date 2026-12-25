import Foundation

struct LedgerPrice: Codable, Equatable, Sendable {
    let date: String
    let currency: String
    /// Whole quote-currency cents. Valuation uses `amountValue` when it is known.
    let amount: Int
    let quoteCurrency: String
    /// Exact decimal from the price directive. `amount` rounds a sub-cent rate
    /// such as `price JPY 0.0478 CNY` to 5, or `price IDR 0.00045 CNY` to 0.
    /// Absent from older servers and from the Postgres read model.
    var amountValue: String? = nil

    /// Quote-currency units for one `currency`, from the exact decimal when known.
    var rate: Double {
        if let amountValue, let value = Double(amountValue), value.isFinite { return value }
        return Double(amount) / 100
    }
}

enum CurrencyRateSource: String, Equatable, Sendable {
    case base
    case direct
    case inverse
    case bridge
}

struct CurrencyRateInfo: Equatable, Sendable {
    let rate: Double
    let date: String?
    let source: CurrencyRateSource
}

enum CurrencyAnalysis {
    static func latestRate(
        currency: String,
        targetCurrency: String,
        prices: [LedgerPrice]
    ) -> CurrencyRateInfo? {
        latestRate(
            currency: currency,
            targetCurrency: targetCurrency,
            index: PriceIndex(prices: prices)
        )
    }

    private static func latestRate(
        currency: String,
        targetCurrency: String,
        index: PriceIndex
    ) -> CurrencyRateInfo? {
        if currency == targetCurrency {
            return CurrencyRateInfo(rate: 1, date: nil, source: .base)
        }
        if let pair = pairRate(currency: currency, targetCurrency: targetCurrency, index: index) {
            return pair
        }
        guard currency != "CNY", targetCurrency != "CNY",
              let currencyToCNY = pairRate(currency: currency, targetCurrency: "CNY", index: index),
              let targetToCNY = pairRate(currency: targetCurrency, targetCurrency: "CNY", index: index),
              targetToCNY.rate != 0 else { return nil }
        return CurrencyRateInfo(
            rate: currencyToCNY.rate / targetToCNY.rate,
            date: latestDate(currencyToCNY.date, targetToCNY.date),
            source: .bridge
        )
    }

    private static func pairRate(
        currency: String,
        targetCurrency: String,
        index: PriceIndex
    ) -> CurrencyRateInfo? {
        // A zero rate is not a price: fall through to the inverse pair instead.
        if let direct = index.latest(currency: currency, quoteCurrency: targetCurrency), direct.rate != 0 {
            return CurrencyRateInfo(rate: direct.rate, date: direct.date, source: .direct)
        }
        guard let inverse = index.latest(currency: targetCurrency, quoteCurrency: currency),
              inverse.rate != 0 else { return nil }
        return CurrencyRateInfo(rate: 1 / inverse.rate, date: inverse.date, source: .inverse)
    }

    private struct PairKey: Hashable, Sendable {
        let currency: String
        let quoteCurrency: String
    }

    private struct PriceIndex: Sendable {
        let series: [PairKey: [LedgerPrice]]

        init(prices: [LedgerPrice]) {
            var byPairAndDate: [PairKey: [String: LedgerPrice]] = [:]
            for price in prices {
                let pair = PairKey(currency: price.currency, quoteCurrency: price.quoteCurrency)
                byPairAndDate[pair, default: [:]][price.date] = price
            }
            series = byPairAndDate.mapValues { pricesByDate in
                pricesByDate.values.sorted { $0.date < $1.date }
            }
        }

        func latest(currency: String, quoteCurrency: String) -> LedgerPrice? {
            series[PairKey(currency: currency, quoteCurrency: quoteCurrency)]?.last
        }
    }

    private static func latestDate(_ lhs: String?, _ rhs: String?) -> String? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return max(lhs, rhs)
    }
}

/// Port of the server's `PriceIndex.Valuation` (server/internal/app/ledger.go):
/// the latest exact price per pair, direct, then inverse, then a walk through
/// the other pairs, with the truncating integer arithmetic of Go's `priceRate`
/// (server/internal/app/price_rate.go). Client-side totals valued here add up
/// to the server's converted summary instead of mixing currencies. Keep the two
/// in step, so they agree to the minor unit.
struct LedgerPriceValuation: Sendable {
    private struct Pair: Hashable, Sendable {
        let base: String
        let quote: String
    }

    private let latest: [Pair: LedgerPriceRate]
    private let pairs: [Pair]

    init(prices: [LedgerPrice]) {
        var latest: [Pair: LedgerPrice] = [:]
        for price in prices {
            let pair = Pair(base: Self.normalized(price.currency), quote: Self.normalized(price.quoteCurrency))
            // Go keeps the last row of a date-sorted series; equal dates keep the later row.
            if let existing = latest[pair], existing.date > price.date { continue }
            latest[pair] = price
        }
        self.latest = latest.mapValues { LedgerPriceRate($0) }
        // Go sorts "base\0quote" keys bytewise, which orders by base, then quote.
        pairs = latest.keys.sorted { lhs, rhs in
            lhs.base == rhs.base
                ? lhs.quote.utf8.lexicographicallyPrecedes(rhs.quote.utf8)
                : lhs.base.utf8.lexicographicallyPrecedes(rhs.base.utf8)
        }
    }

    /// `minorUnits` of `currency` in `targetCurrency`, or nil without a price path.
    func value(_ minorUnits: Int, currency: String?, in targetCurrency: String) -> Int? {
        value(minorUnits, Self.normalized(currency), Self.normalized(targetCurrency), seen: [])
    }

    private func value(_ amount: Int, _ currency: String, _ target: String, seen: Set<String>) -> Int? {
        if currency == target { return amount }
        if let rate = latest[Pair(base: currency, quote: target)] {
            return rate.convert(amount)
        }
        if let rate = latest[Pair(base: target, quote: currency)], rate.units != 0 {
            return rate.invert(amount)
        }
        guard !seen.contains(currency) else { return nil }
        var seen = seen
        seen.insert(currency)
        for pair in pairs {
            guard let rate = latest[pair] else { continue }
            if pair.base == currency, let through = rate.convert(amount),
               let converted = value(through, pair.quote, target, seen: seen) {
                return converted
            }
            if pair.quote == currency, let through = rate.invert(amount),
               let converted = value(through, pair.base, target, seen: seen) {
                return converted
            }
        }
        return nil
    }

    /// Mirrors Go `normalizeValuationCurrency`: trimmed, uppercased, CNY when empty.
    private static func normalized(_ currency: String?) -> String {
        let value = (currency ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return value.isEmpty ? "CNY" : value
    }
}

/// Port of Go's `priceRate`: a price as the exact fraction units/scale of the
/// quote currency for one unit of the base.
struct LedgerPriceRate: Equatable, Sendable {
    let units: Int
    let scale: Int

    init(units: Int, scale: Int) {
        self.units = units
        self.scale = scale
    }

    /// The directive's decimal, or the whole-cent amount when it is unknown.
    init(_ price: LedgerPrice) {
        self = price.amountValue.flatMap(Self.init(decimal:)) ?? Self(units: price.amount, scale: 100)
    }

    /// Nil unless `text` is a plain decimal whose digits fit in 18 places;
    /// fraction digits past that are cut.
    init?(decimal text: String) {
        let negative = text.hasPrefix("-")
        let digits = text.hasPrefix("-") || text.hasPrefix("+") ? text.dropFirst() : text[...]
        let parts = digits.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let whole = parts[0].drop { $0 == "0" }
        var fraction = parts.count > 1 ? parts[1] : ""
        guard !(parts[0].isEmpty && fraction.isEmpty), whole.count <= 18,
              (whole + fraction).utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        fraction = fraction.prefix(18 - whole.count)
        while fraction.last == "0" { fraction.removeLast() }
        guard let value = Int("0" + whole + fraction) else { return nil }
        units = negative ? -value : value
        scale = fraction.reduce(1) { scale, _ in scale * 10 }
    }

    /// `amount` of the base in the quote currency; nil when it does not fit.
    func convert(_ amount: Int) -> Int? { Self.scaled(amount, by: units, over: scale) }

    /// `amount` of the quote in the base currency; nil for a zero rate.
    func invert(_ amount: Int) -> Int? { Self.scaled(amount, by: scale, over: units) }

    /// amount * multiplier / divisor through 128 bits, truncated toward zero.
    private static func scaled(_ amount: Int, by multiplier: Int, over divisor: Int) -> Int? {
        guard divisor != 0 else { return nil }
        let product = amount.magnitude.multipliedFullWidth(by: multiplier.magnitude)
        guard product.high < divisor.magnitude else { return nil }
        let quotient = divisor.magnitude.dividingFullWidth(product).quotient
        guard quotient <= UInt(Int.max) else { return nil }
        let negative = ((amount < 0) != (multiplier < 0)) != (divisor < 0)
        return negative ? -Int(quotient) : Int(quotient)
    }
}
