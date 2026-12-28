import Foundation

// What the 现金流 page draws, worked out once for a report and the user's
// choices. Sliding along the days only looks them up in it.

/// One day with something on it besides everyday spending.
struct LedgerCashFlowGroup: Equatable, Identifiable, Sendable {
    let day: LedgerCashFlowForecast.Day
    let items: [LedgerCashFlowItem]

    var id: Int { day.offset }
}

/// A calendar month, or the part of it in reach.
struct LedgerCashFlowMonth: Equatable, Identifiable, Sendable {
    /// "2027-01"
    let id: String
    /// Days from today.
    let days: ClosedRange<Int>
    let income: Int
    /// Bills, transfers and everything else that goes out by itself.
    let fixed: Int
    /// Everyday spending. It can be negative: a refund.
    let spending: Int
    /// The balance at its end.
    let left: Int
    let groups: [LedgerCashFlowGroup]
}

/// A class, so that views holding one are not drawn again for an equal copy.
final class LedgerCashFlowScreen: Sendable {
    /// How far the lowest day is looked for: until about the next two paydays.
    static let near = 45
    /// Past these many days the averages say more than the bills.
    static let sure = 90

    let report: LedgerCashFlowReport
    let forecast: LedgerCashFlowForecast
    /// Every day, the oldest first.
    let days: [LedgerCashFlowForecast.Day]
    let months: [LedgerCashFlowMonth]
    /// The low point the page opens at.
    let lowest: LedgerCashFlowForecast.Day
    private let items: [Int: [LedgerCashFlowItem]]

    var first: Int { days[0].offset }
    var last: Int { days[days.count - 1].offset }

    init(_ report: LedgerCashFlowReport, settings: LedgerCashFlowSettings) {
        let forecast = LedgerCashFlowForecast(report, settings: settings, span: report.daily.days.count)
        let days = forecast.past + forecast.days
        self.report = report
        self.forecast = forecast
        self.days = days
        lowest = forecast.lowest(within: Self.near)
        let byDate = Dictionary(grouping: report.passed + forecast.items, by: \.date)
        var items: [Int: [LedgerCashFlowItem]] = [:]
        for day in days { items[day.offset] = byDate[day.date] }
        self.items = items

        var months: [LedgerCashFlowMonth] = [], start = 0
        for index in days.indices where index + 1 == days.count || days[index + 1].date.prefix(7) != days[index].date.prefix(7) {
            let span = days[start...index]
            let groups = span.compactMap { day in items[day.offset].map { LedgerCashFlowGroup(day: day, items: $0) } }
            let amounts = groups.flatMap(\.items).map(\.amount)
            months.append(LedgerCashFlowMonth(id: String(days[index].date.prefix(7)), days: days[start].offset...days[index].offset,
                income: amounts.filter { $0 > 0 }.reduce(0, +), fixed: -amounts.filter { $0 < 0 }.reduce(0, +),
                spending: span.reduce(0) { $0 + Self.spending(on: $1, forecast, items[$1.offset] ?? []) }, left: days[index].balance, groups: groups))
            start = index + 1
        }
        self.months = months
    }

    /// Before today it is what the day's own items leave of its change.
    private static func spending(on day: LedgerCashFlowForecast.Day, _ forecast: LedgerCashFlowForecast, _ items: [LedgerCashFlowItem]) -> Int {
        guard day.offset <= 0 else { return forecast.spending(on: day) }
        return forecast.change(on: day).map { items.reduce(0) { $0 + $1.amount } - $0 } ?? 0
    }

    func day(_ offset: Int) -> LedgerCashFlowForecast.Day { days[min(days.count - 1, max(0, offset - first))] }

    func items(on offset: Int) -> [LedgerCashFlowItem] { items[offset] ?? [] }

    /// The index of the month a day is in.
    func month(of offset: Int) -> Int {
        months.firstIndex { $0.days.contains(offset) } ?? (offset < first ? 0 : months.count - 1)
    }
}
