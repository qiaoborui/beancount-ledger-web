import Foundation

// What the 现金流 page draws, worked out once for a report, the user's choices
// and a span. Dragging along the chart only looks days up in it.

/// The balance as one smooth line through every day's figure. Between two days
/// it never goes past either of them, so the line shows no low or high that the
/// forecast does not have.
struct LedgerCashFlowCurve: Equatable, Sendable {
    /// The offset of `values[0]`.
    let first: Int
    let values: [Double]
    /// The slope at each day.
    let slopes: [Double]

    init(first: Int, values: [Double]) {
        self.first = first
        self.values = values
        let steps = zip(values, values.dropFirst()).map { $1 - $0 }
        slopes = values.indices.map { index in
            guard !steps.isEmpty else { return 0 }
            let before = steps[max(0, index - 1)], after = steps[min(steps.count - 1, index)]
            return before * after <= 0 ? 0 : 2 * before * after / (before + after)
        }
    }

    init(_ days: [LedgerCashFlowForecast.Day]) {
        self.init(first: days.first?.offset ?? 0, values: days.map { Double($0.balance) })
    }

    var last: Int { first + values.count - 1 }

    /// The height of the line at a point in time.
    func value(at day: Double) -> Double {
        guard values.count > 1 else { return values.first ?? 0 }
        let place = min(Double(values.count - 1), max(0, day - Double(first)))
        let index = min(values.count - 2, Int(place))
        let share = place - Double(index), rest = 1 - share
        return rest * rest * (1 + 2 * share) * values[index] + share * rest * rest * slopes[index]
            + share * share * (3 - 2 * share) * values[index + 1] - share * share * rest * slopes[index + 1]
    }
}

/// The part of the curve in view.
struct LedgerCashFlowViewport: Equatable, Sendable {
    var first: Double
    var last: Double
    var low: Double
    var high: Double
}

/// Where the money of a span goes.
struct LedgerCashFlowSummary: Equatable, Sendable {
    let income: Int
    /// Bills and everything else expected to go out on a day.
    let fixed: Int
    /// Everyday spending.
    let spending: Int
}

/// One day with something expected on it.
struct LedgerCashFlowGroup: Equatable, Identifiable, Sendable {
    let day: LedgerCashFlowForecast.Day
    let items: [LedgerCashFlowItem]
    /// The first of its month in the list.
    let startsMonth: Bool

    var id: Int { day.offset }
}

/// A sum named on the chart.
struct LedgerCashFlowTag: Equatable, Identifiable, Sendable {
    let offset: Int
    let balance: Int
    let name: String

    var id: Int { offset }
}

/// A class, so that views holding one are not drawn again for an equal copy.
final class LedgerCashFlowScreen: Sendable {
    let report: LedgerCashFlowReport
    let forecast: LedgerCashFlowForecast
    /// All 90 days whatever the span, so that a longer one draws out of it.
    let curve: LedgerCashFlowCurve
    let viewport: LedgerCashFlowViewport
    let summary: LedgerCashFlowSummary
    let groups: [LedgerCashFlowGroup]
    let tags: [LedgerCashFlowTag]
    /// The largest balance in the list, for the length of its bars.
    let highest: Int

    init(_ report: LedgerCashFlowReport, settings: LedgerCashFlowSettings, span: Int) {
        let widest = LedgerCashFlowForecast(report, settings: settings, span: LedgerCashFlowForecast.spans.max() ?? span)
        let forecast = LedgerCashFlowForecast(report, settings: settings, span: span)
        self.report = report
        self.forecast = forecast
        curve = LedgerCashFlowCurve(widest.past + widest.days)
        viewport = Self.viewport(forecast)
        let amounts = forecast.items.map(\.amount)
        summary = LedgerCashFlowSummary(income: amounts.filter { $0 > 0 }.reduce(0, +), fixed: -amounts.filter { $0 < 0 }.reduce(0, +),
                                        spending: forecast.daily.reduce(0, +))
        let items = Dictionary(grouping: forecast.items, by: \.date)
        var month = ""
        groups = forecast.days.compactMap { day in
            guard let items = items[day.date] else { return nil }
            defer { month = String(day.date.prefix(7)) }
            return LedgerCashFlowGroup(day: day, items: items, startsMonth: !day.date.hasPrefix(month) || month.isEmpty)
        }
        highest = max(1, groups.map(\.day.balance).max() ?? 1)
        tags = Self.tags(groups, span: span)
    }

    private static func viewport(_ forecast: LedgerCashFlowForecast) -> LedgerCashFlowViewport {
        let days = forecast.past + forecast.days
        let values = days.map { Double($0.balance) } + (forecast.line.map { [Double($0)] } ?? [])
        let low = values.min() ?? 0, high = values.max() ?? 1
        let room = high > low ? high - low : max(abs(high) * 0.02, 1)
        return LedgerCashFlowViewport(first: Double(days.first?.offset ?? 0), last: Double(days.last?.offset ?? 1),
                                      low: low - room * 0.09, high: high + room * 0.05)
    }

    /// The large sums coming in, far enough apart to be read.
    private static func tags(_ groups: [LedgerCashFlowGroup], span: Int) -> [LedgerCashFlowTag] {
        let incomes = groups.compactMap { group in
            group.items.filter { $0.amount > 0 }.max { $0.amount < $1.amount }.map { (day: group.day, item: $0) }
        }
        let largest = incomes.map(\.item.amount).max() ?? 0
        var tags: [LedgerCashFlowTag] = []
        for income in incomes where income.item.amount * 2 >= largest {
            if let last = tags.last, income.day.offset - last.offset < span / 5 { continue }
            tags.append(LedgerCashFlowTag(offset: income.day.offset, balance: income.day.balance, name: income.item.name))
        }
        return tags
    }
}
