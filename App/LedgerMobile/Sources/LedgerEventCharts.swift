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
