import Foundation

/// The Pilot history as a Mac's popover lists it: the conversations that
/// match the search, in sections by when they were last used (已置顶, 今天,
/// 昨天, 过去 7 天, 更早 — this month folds into 更早, so a short list is not
/// cut into five headings), each with a short time beside its name, and the
/// order ↑ and ↓ walk. Worked out without UIKit, so it is tested on its own.
struct LedgerAgentHistoryListing: Equatable, Sendable {
    enum Section: Hashable, CaseIterable, Sendable {
        case pinned, today, yesterday, week, earlier

        var title: String {
            switch self {
            case .pinned: String(localized: "已置顶")
            case .today: String(localized: "今天")
            case .yesterday: String(localized: "昨天")
            case .week: String(localized: "过去 7 天")
            case .earlier: String(localized: "更早")
            }
        }
    }

    struct Group: Equatable, Sendable {
        let section: Section
        let items: [LedgerAgentSavedConversation]
    }

    /// Non-empty sections, in the order above.
    let groups: [Group]
    /// Whether anything was saved at all, search aside.
    let hasHistory: Bool

    /// Every listed conversation, top to bottom: the order ↑ and ↓ walk.
    var order: [UUID] { groups.flatMap { $0.items.map(\.id) } }

    var isEmpty: Bool { groups.isEmpty }

    init(_ items: [LedgerAgentSavedConversation], query: String, now: Date = Date(),
         calendar: Calendar = .current) {
        hasHistory = !items.isEmpty
        let matching = items.filter { $0.matches(query) }
        var bySection: [Section: [LedgerAgentSavedConversation]] = [:]
        for group in LedgerAgentHistoryGroup.grouping(matching, now: now, calendar: calendar) {
            let section: Section = switch group.kind {
            case .pinned: .pinned
            case .today: .today
            case .yesterday: .yesterday
            case .week: .week
            case .month, .earlier: .earlier
            }
            // This month's come before the rest of 更早, both newest first.
            bySection[section, default: []] += group.items
        }
        groups = Section.allCases.compactMap { section in
            bySection[section].map { Group(section: section, items: $0) }
        }
    }

    /// How a row names when its conversation was last used.
    enum TimeStyle: Equatable, Sendable {
        /// Today or yesterday (the heading says which): 14:05.
        case time
        /// Within the last week: 周三.
        case weekday
        /// Earlier this year: 11月3日.
        case monthDay
        /// Another year: 2025/11/3.
        case date
    }

    static func timeStyle(of date: Date, now: Date, calendar: Calendar) -> TimeStyle {
        let today = calendar.startOfDay(for: now)
        if calendar.isDate(date, inSameDayAs: now) { return .time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
           calendar.isDate(date, inSameDayAs: yesterday) { return .time }
        if let weekAgo = calendar.date(byAdding: .day, value: -7, to: today), date >= weekAgo, date < today {
            return .weekday
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return .monthDay }
        return .date
    }

    /// The short time beside a row's name, in the locale's own pattern.
    static func shortTime(of date: Date, now: Date = Date(), calendar: Calendar = .current,
                          locale: Locale = .current) -> String {
        TimeFormatter(calendar: calendar, locale: locale).string(of: date, now: now)
    }

    /// `shortTime` for many rows: one formatter per pattern, not per row.
    final class TimeFormatter {
        private let calendar: Calendar
        private let locale: Locale
        private var formatters: [TimeStyle: DateFormatter] = [:]

        init(calendar: Calendar = .current, locale: Locale = .current) {
            self.calendar = calendar
            self.locale = locale
        }

        func string(of date: Date, now: Date) -> String {
            let style = LedgerAgentHistoryListing.timeStyle(of: date, now: now, calendar: calendar)
            if let formatter = formatters[style] { return formatter.string(from: date) }
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = locale
            let template = switch style {
            case .time: "jmm"
            case .weekday: "EEE"
            case .monthDay: "MMMd"
            case .date: "yMd"
            }
            formatter.setLocalizedDateFormatFromTemplate(template)
            formatters[style] = formatter
            return formatter.string(from: date)
        }
    }

    /// The row ↑ (`by` -1) or ↓ (`by` 1) of `current`: from nothing, ↓ picks
    /// the first and ↑ the last; the ends stay put; a row no longer listed
    /// starts over as from nothing.
    static func step(from current: UUID?, by delta: Int, in order: [UUID]) -> UUID? {
        guard !order.isEmpty else { return nil }
        guard let current, let index = order.firstIndex(of: current) else {
            return delta < 0 ? order.last : order.first
        }
        return order[min(max(index + delta, 0), order.count - 1)]
    }

    /// The row the keyboard starts on when the list opens or a search
    /// changes it: the conversation on screen if it is listed, else the
    /// first; while searching, always the first match.
    static func initialCursor(current: UUID, searching: Bool, in order: [UUID]) -> UUID? {
        if !searching, order.contains(current) { return current }
        return order.first
    }
}

/// One row of the conversation column, as plain values: built from the
/// saved history by `LedgerAgentHistoryColumnContent.init(_:query:…)`, or
/// written out directly (the column's snapshot test).
struct LedgerAgentHistoryEntry: Equatable, Identifiable, Sendable {
    let id: UUID
    var title: String
    /// The last reply, on one line.
    var preview: String
    /// 14:05, 周三, 11月3日 (`LedgerAgentHistoryListing.shortTime`).
    var time: String
    /// The conversation on screen.
    var current = false
    var pinned = false
    /// Answering now.
    var running = false
    /// A change on its card was never written.
    var unwritten = false
}

/// What the conversation column lists: sections of rows, and how many are
/// saved (rows none, saved some: nothing matched the search). Equatable, so
/// the column is drawn again only when a row changed.
struct LedgerAgentHistoryColumnContent: Equatable, Sendable {
    struct Group: Equatable, Identifiable, Sendable {
        let section: LedgerAgentHistoryListing.Section
        var entries: [LedgerAgentHistoryEntry]
        var id: LedgerAgentHistoryListing.Section { section }
    }

    var groups: [Group]
    /// Saved conversations, search aside.
    var total: Int

    static let empty = Self(groups: [], total: 0)

    var hasHistory: Bool { total > 0 }
    var isEmpty: Bool { groups.isEmpty }
    /// Every listed row, top to bottom: the order ↑ and ↓ walk.
    var order: [UUID] { groups.flatMap { $0.entries.map(\.id) } }

    init(groups: [Group], total: Int) {
        self.groups = groups
        self.total = total
    }

    init(_ items: [LedgerAgentSavedConversation], query: String, current: UUID, running: Set<UUID>,
         now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) {
        let listing = LedgerAgentHistoryListing(items, query: query, now: now, calendar: calendar)
        let times = LedgerAgentHistoryListing.TimeFormatter(calendar: calendar, locale: locale)
        total = items.count
        groups = listing.groups.map { group in
            Group(section: group.section, entries: group.items.map { item in
                LedgerAgentHistoryEntry(
                    id: item.id, title: item.title, preview: item.summary,
                    time: times.string(of: item.lastActive, now: now),
                    current: item.id == current, pinned: item.pinnedAt != nil,
                    running: running.contains(item.id), unwritten: item.unwrittenChange)
            })
        }
    }
}
