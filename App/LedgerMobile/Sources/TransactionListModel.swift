import Combine
import Foundation

/// Whether 流水 is reading its next window. Its own object, so only the tail
/// of the list redraws when a read starts or ends (see
/// `LedgerSession.localTransactionAppend`).
@MainActor
final class LocalTransactionAppendState: ObservableObject {
    @Published private(set) var isLoading = false

    func set(_ loading: Bool) {
        if isLoading != loading { isLoading = loading }
    }
}

/// One day of 流水 with the heading text worked out once, when the day enters
/// the list.
struct TransactionDaySection: Identifiable, Equatable {
    let date: String
    /// `09/23`, or the raw date when it cannot be read.
    let monthDay: String
    let weekday: String
    var transactions: [LedgerTransaction]

    var id: String { date }
}

/// The list's rows in days: newest day first, the given order within a day.
struct TransactionDaySections: Equatable {
    private(set) var days: [TransactionDaySection] = []

    init(_ rows: [LedgerTransaction] = []) { append(rows) }

    /// Adds later rows without touching the days already there. A window
    /// normally continues the last day or starts older ones; any other date
    /// is still put where it belongs.
    mutating func append(_ rows: [LedgerTransaction]) {
        guard !rows.isEmpty else { return }
        let weekdays = LedgerDateLabel.shortWeekdaySymbols
        for row in rows {
            if let last = days.indices.last, days[last].date == row.date {
                days[last].transactions.append(row)
                continue
            }
            // First day that is not newer than this row's.
            var low = 0, high = days.count
            while low < high {
                let middle = (low + high) / 2
                if days[middle].date > row.date { low = middle + 1 } else { high = middle }
            }
            if low < days.count, days[low].date == row.date {
                days[low].transactions.append(row)
            } else {
                let label = Self.label(row.date, weekdays: weekdays)
                days.insert(.init(date: row.date, monthDay: label.monthDay, weekday: label.weekday, transactions: [row]), at: low)
            }
        }
    }

    /// `2026-09-23` → `09/23` and the weekday. Plain arithmetic: building a
    /// `DateFormatter` per day heading took most of the time of a page append.
    static func label(_ raw: String, weekdays: [String]) -> (monthDay: String, weekday: String) {
        let bytes = Array(raw.utf8)
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for byte in bytes[range] {
                guard (48...57).contains(byte) else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        let dash = UInt8(ascii: "-")
        guard weekdays.count == 7, bytes.count == 10, bytes[4] == dash, bytes[7] == dash,
              let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              // The calendar is Julian before late 1582.
              year >= 1600, (1...12).contains(month) else { return parsedLabel(raw) }
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...lengths[month - 1]).contains(day) else { return parsedLabel(raw) }
        // Sakamoto's day of the week, 0 = Sunday.
        let offsets = [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4]
        let y = month < 3 ? year - 1 : year
        let weekday = (y + y / 4 - y / 100 + y / 400 + offsets[month - 1] + day) % 7
        let monthDay = String(raw.dropFirst(5)).replacingOccurrences(of: "-", with: "/")
        return (monthDay, weekdays[weekday])
    }

    /// Any other spelling goes through the formatter; unreadable text is shown as it is.
    private static func parsedLabel(_ raw: String) -> (monthDay: String, weekday: String) {
        guard let date = LedgerDateRange.parse(raw) else { return (raw, "") }
        let parts = LedgerDateRange.calendar.dateComponents([.month, .day, .weekday], from: date)
        guard let month = parts.month, let day = parts.day, let weekday = parts.weekday else { return (raw, "") }
        return (String(format: "%02d/%02d", month, day), LedgerDateLabel.weekday(number: weekday))
    }
}

/// What 流水 draws, derived from the loaded rows. The page's body runs again on
/// every session change, so this answers from memory when nothing changed and
/// handles only the new rows when a window was appended.
@MainActor
final class TransactionListCache {
    /// Rows left below the reader when more must be in place at once: several
    /// screens, so even a fast scroll does not reach the end first.
    static let lookahead = 60
    /// Rows left below the reader when the next ones are read. They are added
    /// while the list is at rest, or at `lookahead` if it never rests.
    static let runwayTarget = 400
    /// Windows read together: the whole list, up to the session's row cap. Each
    /// addition makes the List lay out every loaded day again, so one large
    /// addition at rest costs less than several, and none is left for the scroll.
    static let windowsPerRead = 10
    /// How long the list must be still before rows are added under it.
    static let quietPause: Duration = .milliseconds(120)

    struct Content {
        var rows: [LedgerTransaction] = []
        var sections = TransactionDaySections()
    }

    private struct Key: Equatable {
        /// `LedgerSession.localTransactionRowsGeneration`; nil for rows that are
        /// never appended to, which are compared instead.
        let generation: Int?
        let filter: LedgerTransactionFilter
        let hidden: Set<LedgerTransaction.ID>
    }

    private var key: Key?
    private var source: [LedgerTransaction] = []
    private(set) var content = Content()
    private var version = 0

    func content(source rows: [LedgerTransaction], generation: Int?, filter: LedgerTransactionFilter,
                 hidden: Set<LedgerTransaction.ID> = []) -> Content {
        let next = Key(generation: generation, filter: filter, hidden: hidden)
        let sameList = key == next && (generation != nil ? rows.count >= source.count : rows == source)
        if sameList, rows.count == source.count { return content }
        let fresh = sameList ? rows.dropFirst(source.count) : rows[...]
        let shown = fresh.filter { filter.matches($0) && (hidden.isEmpty || !hidden.contains($0.id)) }
        if !sameList {
            content = Content()
            positions = [:]
            furthest = -1
        }
        for row in shown { positions[row.id] = positions.count }
        content.rows += shown
        content.sections.append(shown)
        if !sameList { version &+= 1 }
        key = next
        source = rows
        return content
    }

    // MARK: Reading ahead

    private var positions: [LedgerTransaction.ID: Int] = [:]
    private var furthest = -1
    private var quietSince: ContinuousClock.Instant?
    private var rowsNeededNow = false

    /// Loaded rows below the furthest one that has been on screen.
    var runway: Int { content.rows.count - 1 - furthest }

    /// Notes a row coming on screen; true when the next rows should be read.
    func rowAppeared(_ id: LedgerTransaction.ID) -> Bool {
        if let position = positions[id] { furthest = max(furthest, position) }
        return runway < Self.runwayTarget
    }

    /// Never called where the system does not report scrolling (before iOS 18):
    /// rows are then added at `lookahead`.
    func scrollChanged(atRest: Bool) { quietSince = atRest ? .now : nil }

    /// Adds rows that are being held back without waiting for a rest.
    func releaseRows() { rowsNeededNow = true }

    /// Holds rows already read until adding them cannot interrupt a scroll, or
    /// until the reader is close enough to the end to need them.
    func waitUntilRowsCanBeAdded() async {
        rowsNeededNow = false
        while runway > Self.lookahead, !rowsNeededNow, !Task.isCancelled {
            if let quietSince, quietSince.duration(to: .now) >= Self.quietPause { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: Table

    private struct TableKey: Equatable {
        let version: Int
        let labels: Int
    }

    private var tableKey: TableKey?
    /// The table's rows in the list's own order.
    private var tableBase: [TransactionTableRow] = []
    private var tableOrder: [KeyPathComparator<TransactionTableRow>] = []
    private var tableSorted: [TransactionTableRow] = []

    static let defaultTableOrder = [KeyPathComparator(\TransactionTableRow.date, order: .reverse)]

    /// The current content as table rows in `order`.
    func tableRows(accountLabels: [String: String], order: [KeyPathComparator<TransactionTableRow>]) -> [TransactionTableRow] {
        let next = TableKey(version: version, labels: TransactionCategoryPresentation.labelsVersion(accountLabels))
        let rows = content.rows
        var changed = tableKey != next || tableBase.count != rows.count
        if changed {
            let fresh = rows.dropFirst(tableBase.count)
            if tableKey == next, Self.continues(fresh, after: tableBase.last?.date) {
                tableBase += fresh.enumerated().map {
                    TransactionTableRow(transaction: $0.element, sequence: tableBase.count + $0.offset, accountLabels: accountLabels)
                }
            } else {
                tableBase = TransactionTableSorting.rows(rows, accountLabels: accountLabels)
            }
            tableKey = next
        }
        if tableOrder != order { changed = true; tableOrder = order }
        if changed {
            // The base already is newest day first with ties in list order.
            tableSorted = order == Self.defaultTableOrder ? tableBase : TransactionTableSorting.sorted(tableBase, using: order)
        }
        return tableSorted
    }

    private static func continues(_ rows: ArraySlice<LedgerTransaction>, after date: String?) -> Bool {
        guard var previous = date else { return false }
        for row in rows {
            if row.date > previous { return false }
            previous = row.date
        }
        return true
    }
}
