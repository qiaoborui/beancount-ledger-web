import SwiftUI

/// Dates and lines the event pages share.
enum LedgerEventText {
    /// "3/28", for the narrow date columns.
    static func short(_ text: String) -> String {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? "\(parts[1])/\(parts[2])" : text
    }

    /// "2026年3月28日 – 4月2日"; the second year only when it is another one.
    static func range(_ start: String, _ end: String?) -> String {
        guard let first = LedgerDateRange.parse(start) else { return start }
        let from = LedgerDateLabel.yearMonthDay(first)
        guard let end, end != start, let last = LedgerDateRange.parse(end) else { return from }
        return from + " – " + (LedgerEventDay.year(start) == LedgerEventDay.year(end)
            ? LedgerDateLabel.monthDay(last) : LedgerDateLabel.yearMonthDay(last))
    }

    static func monthDay(_ text: String) -> String { LedgerDateRange.parse(text).map(LedgerDateLabel.monthDay) ?? text }
    static func weekday(_ text: String) -> String { LedgerDateRange.parse(text).map(LedgerDateLabel.weekday) ?? "" }

    static func before(_ event: LedgerEvent) -> String {
        event.isTrip ? String(localized: "出发前") : String(localized: "开始前")
    }

    static func during(_ event: LedgerEvent) -> String {
        event.isTrip ? String(localized: "途中") : String(localized: "期间")
    }

    static func after(_ event: LedgerEvent) -> String {
        event.isTrip ? String(localized: "回来后") : String(localized: "结束后")
    }

    /// "6 天 · 16 笔", "进行中 · 第 5 天 · 9 笔", "还有 12 天 · 2 笔".
    static func detail(_ event: LedgerEvent, today: String) -> String {
        let count = String(localized: "\(event.transactionCount) 笔")
        guard let start = event.start else { return "\(event.tag) · \(count)" }
        if event.isUpcoming(today: today) {
            let days = (LedgerEventDay.count(from: today, through: start) ?? 1) - 1
            return String(localized: "还有 \(days) 天") + " · " + count
        }
        if event.isOngoing(today: today) {
            return String(localized: "进行中 · 第 \(event.elapsedDays(today: today)) 天") + " · " + count
        }
        return String(localized: "\(event.length(today: today) ?? 1) 天") + " · " + count
    }
}

/// An event's or a period's money: what it cost, or in green what it brought in.
struct LedgerEventAmount: View {
    let net: Int
    let currency: String
    var size: CGFloat = LedgerType.body
    var color: Color = BalancedPalette.ink
    var showsCurrency = false
    var currencyScale: CGFloat?

    var body: some View {
        BalancedAmount(minorUnits: MoneyText.magnitude(net), currency: currency, size: size,
                       color: net < 0 ? BalancedPalette.income : color, prefix: net < 0 ? "+" : "",
                       showsCurrency: showsCurrency, currencyScale: currencyScale)
    }
}

/// A section's title with a note at the end.
struct LedgerEventHeading: View {
    let title: String
    var trailing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
            Spacer(minLength: LedgerSpace.small)
            if let trailing {
                Text(trailing).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
