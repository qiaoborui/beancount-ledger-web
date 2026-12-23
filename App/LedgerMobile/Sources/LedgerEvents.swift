import Foundation

// 事件: the names and dates of tags, kept in the ledger as `custom "event"`
// directives in `events.bean`.
//
//     2026-03-28 custom "event" "tokyo-trip"
//       name: "东京"
//       start: 2026-03-28
//       end: 2026-04-02
//
// The tag on the transactions says what belongs to an event; the directive
// only names it and says when it was. `kind: "tag"` instead of the dates marks
// a tag that runs on (待报销, 健身). A tag without a directive is still
// listed: whether it is an event, and when it was, is guessed from its days.

enum LedgerEventKind: String, CaseIterable, Sendable {
    /// Has a first and a last day.
    case event
    /// 长期标签: not counted between two dates.
    case tag

    var title: String {
        switch self {
        case .event: String(localized: "事件")
        case .tag: String(localized: "长期标签")
        }
    }
}

// MARK: - Days

/// Calendar days as plain numbers, so counting them never meets a time zone.
enum LedgerEventDay {
    /// Days since 1970-01-01; nil unless `text` is a real yyyy-MM-dd day.
    static func number(_ text: String) -> Int? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              text.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), day >= 1, day <= daysIn(month: month, year: year) else { return nil }
        let shifted = month <= 2 ? year - 1 : year
        let era = (shifted >= 0 ? shifted : shifted - 399) / 400
        let yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    static func text(_ number: Int) -> String {
        let shifted = number + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth + (shiftedMonth < 10 ? 3 : -9)
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// Both ends counted: a one-day event is 1.
    static func count(from start: String, through end: String) -> Int? {
        guard let first = number(start), let last = number(end) else { return nil }
        return last - first + 1
    }

    static func year(_ text: String) -> Int { Int(text.prefix(4)) ?? 0 }

    private static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }
}

// MARK: - Amounts

/// What was spent in one currency. Currencies are never added together.
struct EventTagAmount: Codable, Equatable, Identifiable, Sendable {
    let currency: String
    /// Expenses, less refunds.
    var spend = 0
    /// What came in as income.
    var income = 0

    var id: String { currency }
    var net: Int { Self.subtract(spend, income) }

    static func add(_ a: Int, _ b: Int) -> Int {
        let (value, overflow) = a.addingReportingOverflow(b)
        return overflow ? (b > 0 ? .max : .min) : value
    }

    static func subtract(_ a: Int, _ b: Int) -> Int {
        let (value, overflow) = a.subtractingReportingOverflow(b)
        return overflow ? (b > 0 ? .min : .max) : value
    }

    /// One transaction's amounts by currency; currencies without a posting
    /// under Expenses or Income are left out.
    static func of(_ postings: [LedgerPosting]) -> [EventTagAmount] {
        var amounts: [EventTagAmount] = []
        for posting in postings {
            let isExpense = posting.account.hasPrefix("Expenses:")
            guard isExpense || posting.account.hasPrefix("Income:") else { continue }
            let currency = posting.currency.flatMap { $0.isEmpty ? nil : $0 } ?? "CNY"
            var entry = EventTagAmount(currency: currency)
            if isExpense { entry.spend = posting.amount } else { entry.income = subtract(0, posting.amount) }
            merge(entry, into: &amounts)
        }
        return amounts
    }

    static func merge(_ entry: EventTagAmount, into amounts: inout [EventTagAmount]) {
        if let index = amounts.firstIndex(where: { $0.currency == entry.currency }) {
            amounts[index].spend = add(amounts[index].spend, entry.spend)
            amounts[index].income = add(amounts[index].income, entry.income)
        } else {
            amounts.append(entry)
        }
    }

    /// `preferred` (the ledger's own currency) first, the others by name.
    static func ordered(_ amounts: [EventTagAmount], preferred: String?) -> [EventTagAmount] {
        amounts.sorted {
            if ($0.currency == preferred) != ($1.currency == preferred) { return $0.currency == preferred }
            return $0.currency < $1.currency
        }
    }
}

/// One day of a tag.
struct EventTagDay: Codable, Equatable, Sendable {
    let date: String
    var count: Int
    var amounts: [EventTagAmount]

    func spend(_ currency: String) -> Int { amounts.first { $0.currency == currency }?.spend ?? 0 }
}

/// Collects one tag's days and amounts, for the native scans and for the rows
/// of a remote ledger alike. Past `dayLimit` days the days are let go and only
/// the totals stay: such a tag is not an event.
struct EventTagDayTally {
    private let dayLimit: Int
    private var days: [String: EventTagDay] = [:]
    private var totals: [EventTagAmount] = []
    private(set) var droppedDays = false

    init(dayLimit: Int = 1_000) { self.dayLimit = dayLimit }

    var dayCount: Int { days.count }

    /// Returns how many days it now holds more than before, so a caller can
    /// bound all its tags together.
    @discardableResult
    mutating func add(date: String, amounts: [EventTagAmount]) -> Int {
        for amount in amounts { EventTagAmount.merge(amount, into: &totals) }
        guard !droppedDays else { return 0 }
        let before = days.count
        var day = days[date] ?? EventTagDay(date: date, count: 0, amounts: [])
        day.count += 1
        for amount in amounts { EventTagAmount.merge(amount, into: &day.amounts) }
        days[date] = day
        if days.count > dayLimit { dropDays() }
        return days.count - before
    }

    mutating func dropDays() {
        days = [:]
        droppedDays = true
    }

    var amounts: [EventTagAmount] { totals.sorted { $0.currency < $1.currency } }
    /// Oldest first.
    var sortedDays: [EventTagDay] {
        days.values.map { day in
            var day = day
            day.amounts.sort { $0.currency < $1.currency }
            return day
        }.sorted { $0.date < $1.date }
    }
}

/// One category's spending in one currency.
struct EventTagCategoryAmount: Equatable, Identifiable, Sendable {
    let account: String
    let label: String
    let currency: String
    let amount: Int

    var id: String { account + "\u{1F}" + currency }

    /// The categories of `transactions` that cost something, largest first.
    static func of(_ transactions: [LedgerTransaction], labels: [String: String]) -> [EventTagCategoryAmount] {
        var totals: [Key: Int] = [:]
        for posting in transactions.lazy.flatMap(\.postings) where posting.account.hasPrefix("Expenses:") {
            let key = Key(posting)
            totals[key] = EventTagAmount.add(totals[key] ?? 0, posting.amount)
        }
        return sorted(totals, labels: labels)
    }

    struct Key: Hashable, Sendable {
        let account: String
        let currency: String

        init(_ posting: LedgerPosting) {
            account = posting.account
            currency = posting.currency.flatMap { $0.isEmpty ? nil : $0 } ?? "CNY"
        }
    }

    static func sorted(_ totals: [Key: Int], labels: [String: String]) -> [EventTagCategoryAmount] {
        totals.compactMap { key, amount in
            guard amount > 0 else { return nil }
            return EventTagCategoryAmount(account: key.account,
                label: labels[key.account] ?? key.account.replacingOccurrences(of: "Expenses:", with: ""),
                currency: key.currency, amount: amount)
        }
        .sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
    }
}

// MARK: - Directive

/// What the ledger says about a tag.
struct LedgerEventRecord: Equatable, Identifiable, Sendable {
    var tag: String
    /// Empty shows the tag itself.
    var name = ""
    /// nil only for a directive that gives neither a kind nor dates.
    var kind: LedgerEventKind?
    var start: String?
    /// nil for an event that has not ended.
    var end: String?
    /// The directive's own date; an event is dated by its start.
    var date: String
    /// Lines of the directive this app does not know, kept as written.
    var unknownLines: [String] = []

    var id: String { tag }

    func validate() throws {
        guard LedgerTagRules.isValid(tag) else { throw LedgerTagValidationError.invalid(tag) }
        guard LedgerEventDay.number(date) != nil else { throw LedgerEventError.invalidDates }
        guard kind == .event else { return }
        guard let start, let first = LedgerEventDay.number(start) else { throw LedgerEventError.invalidDates }
        guard let end else { return }
        guard let last = LedgerEventDay.number(end), last >= first else { throw LedgerEventError.invalidDates }
    }
}

enum LedgerEventError: LocalizedError, Equatable {
    case invalidDates, tagTaken(String), missing

    var errorDescription: String? {
        switch self {
        case .invalidDates: String(localized: "结束日期不能早于开始日期。")
        case let .tagTaken(tag): String(localized: "#\(tag) 已经是一个事件，请直接编辑它。")
        case .missing: String(localized: "这个事件已经不在账本里。")
        }
    }
}

/// `events.bean`. Lines that are not an event directive stay as they are.
struct LedgerEventsFile: Equatable, Sendable {
    static let path = "events.bean"

    private(set) var lines: [String]

    init(text: String = "") {
        // "\r\n" is one Character in Swift, so it has to go before splitting.
        lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while lines.last?.isEmpty == true { lines.removeLast() }
    }

    var text: String { lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n" }

    /// One per tag; the last directive of a tag counts.
    var records: [LedgerEventRecord] {
        var seen: Set<String> = []
        return blocks.compactMap(\.record).reversed().filter { seen.insert($0.tag).inserted }.reversed()
    }

    /// Event directives whose fields cannot be read, e.g. after an edit by hand.
    var unreadableCount: Int { blocks.filter { $0.record == nil }.count }

    /// Replaces the tag's directive, or adds one at the end.
    mutating func save(_ record: LedgerEventRecord) throws {
        try record.validate()
        let written = Self.directive(record)
        if let block = blocks.last(where: { $0.record?.tag == record.tag }) {
            lines.replaceSubrange(block.range, with: written)
        } else {
            if lines.last?.isEmpty == false { lines.append("") }
            lines += written
        }
    }

    mutating func remove(tag: String) throws {
        guard blocks.contains(where: { $0.record?.tag == tag }) else { throw LedgerEventError.missing }
        // Every one of the tag, or an older directive would come back.
        while let block = blocks.last(where: { $0.record?.tag == tag }) {
            lines.removeSubrange(block.range)
            // The blank line that separated it goes with it.
            let index = block.range.lowerBound
            if index > 0, lines[index - 1].isEmpty, index >= lines.count || lines[index].isEmpty { lines.remove(at: index - 1) }
        }
    }

    /// The lines `save` writes, for the editor's preview.
    static func directive(_ record: LedgerEventRecord) -> [String] {
        let isEvent = record.kind == .event
        var lines = ["\(isEvent ? record.start ?? record.date : record.date) custom \"event\" \(quoted(record.tag))"]
        if !record.name.isEmpty { lines.append("  name: \(quoted(record.name))") }
        if isEvent {
            if let start = record.start { lines.append("  start: \(start)") }
            if let end = record.end { lines.append("  end: \(end)") }
        } else if let kind = record.kind {
            lines.append("  kind: \(quoted(kind.rawValue))")
        }
        return lines + record.unknownLines
    }

    // MARK: Reading

    private struct Block {
        let range: Range<Int>
        let record: LedgerEventRecord?
    }

    private var blocks: [Block] {
        let header = #/^(\d{4}-\d{2}-\d{2})\s+custom\s+"event"(.*)$/#
        var found: [Block] = []
        var index = 0
        while index < lines.count {
            guard let match = lines[index].wholeMatch(of: header) else { index += 1; continue }
            var end = index + 1
            while end < lines.count, lines[end].first?.isWhitespace == true,
                  !lines[end].allSatisfy(\.isWhitespace) { end += 1 }
            found.append(Block(range: index..<end,
                               record: Self.record(date: String(match.1), values: match.2, body: lines[(index + 1)..<end])))
            index = end
        }
        return found
    }

    private static func record(date: String, values: Substring, body: ArraySlice<String>) -> LedgerEventRecord? {
        var rest = values
        guard let tag = string(&rest), !tag.isEmpty else { return nil }
        let field = #/^\s+([a-z][A-Za-z0-9_-]*):\s*(.*)$/#
        var fields: [String: String] = [:]
        var unknown: [String] = []
        for line in body {
            guard let match = line.wholeMatch(of: field), known.contains(String(match.1)) else {
                unknown.append(line)
                continue
            }
            fields[String(match.1)] = value(match.2)
        }
        var kind: LedgerEventKind?
        if let written = fields["kind"] {
            guard let known = LedgerEventKind(rawValue: written) else { return nil }
            kind = known
        } else if fields["start"] != nil {
            kind = .event
        }
        let record = LedgerEventRecord(tag: tag, name: fields["name"] ?? "", kind: kind,
            start: kind == .event ? fields["start"] ?? date : nil,
            end: kind == .event ? fields["end"] : nil, date: date, unknownLines: unknown)
        return (try? record.validate()) == nil ? nil : record
    }

    private static let known: Set<String> = ["name", "kind", "start", "end"]

    /// Takes one quoted Beancount string off the front of `rest`.
    private static func string(_ rest: inout Substring) -> String? {
        rest = rest.drop(while: \.isWhitespace)
        guard rest.first == "\"" else { return nil }
        rest.removeFirst()
        var result = ""
        while let character = rest.popFirst() {
            if character == "\"" { return result }
            if character == "\\", let escaped = rest.popFirst() {
                result.append(escaped == "n" ? "\n" : escaped == "t" ? "\t" : escaped)
            } else {
                result.append(character)
            }
        }
        return nil
    }

    /// A field's value: a string without its quotes, or the bare words
    /// without a trailing comment.
    private static func value(_ raw: Substring) -> String {
        var rest = raw
        if raw.first == "\"" { return string(&rest) ?? "" }
        return raw.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
    }

    private static func quoted(_ text: String) -> String {
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
        return "\"" + line.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// The event directives of one ledger revision.
struct LedgerEventsSnapshot: Equatable, Sendable {
    var revisionID: UUID
    var records: [LedgerEventRecord]
    var unreadableCount: Int
}

// MARK: - Guessing

/// Reads an unnamed tag's days the way a person would: a trip is a few days
/// in a row with a booking or two before it, a running tag is spread out.
enum LedgerEventGuess {
    /// Days without a transaction that a stay may still contain.
    static let largestGap = 4
    /// A run longer than this is a habit, not an event.
    static let longestRun = 120

    /// The densest run of days: split where nothing happened for a while,
    /// then the run with the most days, the most transactions, the latest.
    static func range(_ days: [EventTagDay]) -> (start: String, end: String)? {
        guard let run = densestRun(days), let first = run.first, let last = run.last else { return nil }
        return (first.date, last.date)
    }

    static func kind(_ days: [EventTagDay]) -> LedgerEventKind {
        guard let run = densestRun(days), let first = run.first, let last = run.last,
              let length = LedgerEventDay.count(from: first.date, through: last.date), length <= longestRun,
              // Most of what happened, happened then.
              run.count * 2 >= days.count,
              // One purchase does not make an event.
              run.count >= 2 || run.reduce(0, { $0 + $1.count }) >= 3 else { return .tag }
        return .event
    }

    private static func densestRun(_ days: [EventTagDay]) -> ArraySlice<EventTagDay>? {
        var runs: [ArraySlice<EventTagDay>] = []
        var start = 0
        for index in days.indices.dropFirst() {
            guard let previous = LedgerEventDay.number(days[index - 1].date),
                  let current = LedgerEventDay.number(days[index].date) else { return nil }
            if current - previous > largestGap { runs.append(days[start..<index]); start = index }
        }
        if !days.isEmpty { runs.append(days[start...]) }
        return runs.max { a, b in
            if a.count != b.count { return a.count < b.count }
            let left = a.reduce(0) { $0 + $1.count }, right = b.reduce(0) { $0 + $1.count }
            return left == right ? (a.last?.date ?? "") < (b.last?.date ?? "") : left < right
        }
    }

    /// 出发前 and 途中 only read right for a journey; a move or a renovation
    /// has a 开始前.
    static func isTrip(tag: String, name: String) -> Bool {
        let words = Set(tag.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["trip", "travel", "tour", "vacation", "holiday", "journey", "flight", "lvxing", "chuchai"]) { return true }
        return ["旅", "游", "出差", "度假", "之行", "自驾", "滑雪", "回家"].contains { name.contains($0) || tag.contains($0) }
    }
}

// MARK: - Event

/// A tag with its name, dates and money, as the list and its page show it.
struct LedgerEvent: Equatable, Identifiable, Sendable {
    enum Phase: Equatable, Sendable { case before, during, after }

    let tag: String
    let name: String
    let kind: LedgerEventKind
    let start: String?
    /// nil for a 长期标签, or an event that has not ended.
    let end: String?
    /// The dates come from the transactions, not from the ledger.
    let isGuessed: Bool
    let record: LedgerEventRecord?
    let transactionCount: Int
    /// The ledger's own currency first.
    let amounts: [EventTagAmount]
    /// Oldest first; empty for a tag with too many to be an event.
    let days: [EventTagDay]
    let firstDate: String?
    let lastDate: String?

    var id: String { tag }
    var isTrip: Bool { LedgerEventGuess.isTrip(tag: tag, name: name) }
    var year: Int? { kind == .event ? start.map(LedgerEventDay.year) : nil }

    init(tag: String, summary: EventTagSummary?, record: LedgerEventRecord?, preferredCurrency: String? = nil) {
        self.tag = tag
        self.record = record
        name = record.flatMap { $0.name.isEmpty ? nil : $0.name } ?? tag
        days = summary?.days ?? []
        transactionCount = summary?.transactionCount ?? 0
        amounts = EventTagAmount.ordered(summary?.amounts ?? [], preferred: preferredCurrency)
        firstDate = summary?.startDate
        lastDate = summary?.endDate
        kind = record?.kind ?? LedgerEventGuess.kind(days)
        if kind == .event, let start = record?.start {
            self.start = start
            end = record?.end
            isGuessed = false
        } else if kind == .event, let range = LedgerEventGuess.range(days) {
            start = range.start
            end = range.end
            isGuessed = true
        } else {
            start = nil
            end = nil
            isGuessed = false
        }
    }

    func amount(_ currency: String) -> EventTagAmount {
        amounts.first { $0.currency == currency } ?? EventTagAmount(currency: currency)
    }

    func isUpcoming(today: String) -> Bool { start.map { $0 > today } ?? false }
    /// A guessed event ends with its last transaction, so it is only under way
    /// while that is today.
    func isOngoing(today: String) -> Bool {
        guard let start, start <= today else { return false }
        return end.map { $0 >= today } ?? true
    }

    /// The last day there is something to show for: today while it lasts.
    func lastShownDay(today: String) -> String? {
        guard let start else { return nil }
        guard let end else { return max(start, today) }
        return isOngoing(today: today) ? today : end
    }

    /// Its whole length; for one that has not ended, up to today.
    func length(today: String) -> Int? {
        guard let start else { return nil }
        return LedgerEventDay.count(from: start, through: end ?? max(start, today))
    }

    /// The days that have passed, which the daily average is over.
    func elapsedDays(today: String) -> Int {
        guard let start, !isUpcoming(today: today), let last = lastShownDay(today: today) else { return 0 }
        return LedgerEventDay.count(from: start, through: last) ?? 0
    }

    func phase(of date: String) -> Phase {
        guard let start else { return .during }
        if date < start { return .before }
        if let end, date > end { return .after }
        return .during
    }

    /// 1 on the first day; nil outside the event.
    func dayNumber(of date: String) -> Int? {
        guard let start, phase(of: date) == .during else { return nil }
        return LedgerEventDay.count(from: start, through: date)
    }

    func spend(_ phase: Phase, currency: String) -> Int {
        days.filter { self.phase(of: $0.date) == phase }.reduce(0) { EventTagAmount.add($0, $1.spend(currency)) }
    }

    /// Only what was spent during the event, over the days of it that passed.
    func dailyAverage(_ currency: String, today: String) -> Int? {
        let elapsed = elapsedDays(today: today)
        guard elapsed > 0 else { return nil }
        return spend(.during, currency: currency) / elapsed
    }
}

/// Every tag of the ledger, sorted into events and 长期标签.
struct LedgerEventCatalog: Equatable, Sendable {
    /// Latest start first.
    let events: [LedgerEvent]
    /// Most recently used first.
    let tags: [LedgerEvent]

    init(summaries: [EventTagSummary], records: [LedgerEventRecord], preferredCurrency: String? = nil) {
        let byTag = Dictionary(summaries.map { ($0.tag, $0) }, uniquingKeysWith: { first, _ in first })
        let recordByTag = Dictionary(records.map { ($0.tag, $0) }, uniquingKeysWith: { _, last in last })
        let all = Set(byTag.keys).union(recordByTag.keys).map {
            LedgerEvent(tag: $0, summary: byTag[$0], record: recordByTag[$0], preferredCurrency: preferredCurrency)
        }
        events = all.filter { $0.start != nil }.sorted {
            $0.start == $1.start ? $0.tag < $1.tag : ($0.start ?? "") > ($1.start ?? "")
        }
        tags = all.filter { $0.start == nil }.sorted {
            $0.lastDate == $1.lastDate ? $0.tag < $1.tag : ($0.lastDate ?? "") > ($1.lastDate ?? "")
        }
    }

    var isEmpty: Bool { events.isEmpty && tags.isEmpty }

    func events(in year: Int) -> [LedgerEvent] { events.filter { $0.year == year } }

    /// The years the page can turn to: from the first event to the last, and
    /// this year.
    func years(today: String) -> ClosedRange<Int> {
        let present = events.compactMap(\.year) + [LedgerEventDay.year(today)]
        return (present.min() ?? 0)...(present.max() ?? 0)
    }

    /// This year, or the last one with an event.
    func startingYear(today: String) -> Int {
        let current = LedgerEventDay.year(today)
        if events.isEmpty || !events(in: current).isEmpty { return current }
        return events.compactMap(\.year).filter { $0 < current }.max() ?? events.compactMap(\.year).min() ?? current
    }

    static func totals(_ events: [LedgerEvent], preferred: String?) -> [EventTagAmount] {
        var totals: [EventTagAmount] = []
        for amount in events.flatMap(\.amounts) { EventTagAmount.merge(amount, into: &totals) }
        return EventTagAmount.ordered(totals, preferred: preferred)
    }

    /// Events and tags whose name or tag contains `query`.
    func matching(_ query: String) -> [LedgerEvent] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "#", with: "")
        guard !words.isEmpty else { return events + tags }
        return (events + tags).filter { $0.name.lowercased().contains(words) || $0.tag.lowercased().contains(words) }
    }
}

// MARK: - Charts

/// The year as a skyline: each event stands where it was, as wide as it was
/// long and as tall as it cost.
enum LedgerEventSkyline {
    struct Bar: Equatable, Identifiable {
        let id: String
        var x: Double
        let width: Double
        let height: Double
        var center: Double { x + width / 2 }
    }

    static let narrowest = 10.0
    static let gap = 3.0

    static func bars(_ events: [LedgerEvent], year: Int, currency: String, today: String,
                     width: Double, height: Double) -> [Bar] {
        guard let first = LedgerEventDay.number(String(format: "%04d-01-01", year)),
              let next = LedgerEventDay.number(String(format: "%04d-01-01", year + 1)), width > 0 else { return [] }
        let perDay = width / Double(next - first)
        let shown = events.filter { $0.year == year }.sorted { ($0.start ?? "") < ($1.start ?? "") }
        let largest = max(1, shown.map { $0.amount(currency).net }.max() ?? 1)
        let minimum = max(2, min(narrowest, width / Double(max(1, shown.count)) - gap / 2))
        var bars = shown.compactMap { event -> Bar? in
            guard let start = event.start.flatMap(LedgerEventDay.number),
                  let end = (event.end ?? event.lastShownDay(today: today)).flatMap(LedgerEventDay.number) else { return nil }
            let days = Double(min(end, next - 1) - start + 1)
            let barWidth = max(minimum, days * perDay)
            let center = (Double(start - first) + days / 2) * perDay
            let spent = event.amount(currency).net
            return Bar(id: event.tag, x: min(max(0, center - barWidth / 2), width - barWidth), width: barWidth,
                       height: spent > 0 ? max(3, height * Double(spent) / Double(largest)) : 2)
        }
        // Short events a few days apart would cover each other at their least
        // width, so those move aside; a long one stays behind what it contains.
        let narrow = bars.indices.filter { bars[$0].width <= minimum * 2 }
        for (left, right) in zip(narrow, narrow.dropFirst()) {
            bars[right].x = max(bars[right].x, bars[left].x + bars[left].width + gap / 2)
        }
        var limit = width
        for index in narrow.reversed() {
            bars[index].x = min(bars[index].x, limit - bars[index].width)
            limit = bars[index].x - gap / 2
        }
        return bars
    }

    /// The bar a tap at `x` means: the narrowest one under it, else the nearest.
    static func hit(_ bars: [Bar], x: Double) -> String? {
        let under = bars.filter { $0.x - 2 <= x && x <= $0.x + $0.width + 2 }
        return (under.min { $0.width < $1.width } ?? bars.min { abs($0.center - x) < abs($1.center - x) })?.id
    }
}

/// An event's days, joined into weeks or months when there are too many to
/// tell apart.
enum LedgerEventRhythm {
    enum Unit: Equatable { case day, week, month }

    struct Column: Equatable, Identifiable {
        let start: String
        let end: String
        let spend: Int
        let count: Int
        var id: String { start }
    }

    static func unit(days: Int) -> Unit { days <= 31 ? .day : days <= 182 ? .week : .month }

    /// Every column between the first and the last, also the empty ones.
    static func columns(_ days: [EventTagDay], from start: String, through end: String,
                        unit: Unit, currency: String) -> [Column] {
        guard let first = LedgerEventDay.number(start), let last = LedgerEventDay.number(end), first <= last,
              last - first < 40_000 else { return [] }
        var bounds: [(String, String)] = []
        var cursor = first
        while cursor <= last {
            let next: Int
            switch unit {
            case .day: next = cursor + 1
            case .week: next = cursor + 7
            case .month:
                let text = LedgerEventDay.text(cursor)
                let year = LedgerEventDay.year(text), month = Int(text.dropFirst(5).prefix(2)) ?? 1
                next = LedgerEventDay.number(String(format: "%04d-%02d-01", month == 12 ? year + 1 : year, month % 12 + 1)) ?? last + 1
            }
            bounds.append((LedgerEventDay.text(cursor), LedgerEventDay.text(min(next - 1, last))))
            cursor = next
        }
        var index = days.startIndex
        return bounds.map { from, to in
            while index < days.endIndex, days[index].date < from { index += 1 }
            var spend = 0, count = 0
            while index < days.endIndex, days[index].date <= to {
                spend = EventTagAmount.add(spend, days[index].spend(currency))
                count += days[index].count
                index += 1
            }
            return Column(start: from, end: to, spend: spend, count: count)
        }
    }
}

// MARK: - Diary

/// The rows and documents of an event by day: one group before it, one for
/// each day, one after it.
struct LedgerEventDiaryGroup: Equatable, Identifiable {
    enum Kind: Equatable { case before, day(number: Int?), after }

    let kind: Kind
    /// The first and last day in the group; the same for one day.
    let first: String
    let last: String
    let transactions: [LedgerTransaction]
    let documents: [LedgerDocument]

    var id: String {
        switch kind {
        case .before: "before"
        case .day: first
        case .after: "after"
        }
    }

    /// `transactions` is one page, newest first. The only page reads as a
    /// diary, from the beginning; one of several keeps the newest first, so
    /// the pages follow each other. A document of a day that is on another
    /// page is left to that page.
    static func groups(_ event: LedgerEvent, transactions: [LedgerTransaction], documents: [LedgerDocument],
                       isWhole: Bool) -> [LedgerEventDiaryGroup] {
        var documents = documents
        if !isWhole {
            guard let newest = transactions.first?.date, let oldest = transactions.last?.date else { return [] }
            documents = documents.filter { $0.date >= oldest && $0.date <= newest }
        }
        let rows = isWhole ? transactions.reversed() : transactions
        var byDay: [String: (rows: [LedgerTransaction], documents: [LedgerDocument])] = [:]
        for row in rows { byDay[key(row.date, event), default: ([], [])].rows.append(row) }
        for document in documents.sorted(by: { $0.date < $1.date }) {
            byDay[key(document.date, event), default: ([], [])].documents.append(document)
        }
        let groups = byDay.map { key, value -> LedgerEventDiaryGroup in
            let dates = value.rows.map(\.date) + value.documents.map(\.date)
            let kind: Kind = key == "before" ? .before : key == "after" ? .after : .day(number: event.dayNumber(of: key))
            return LedgerEventDiaryGroup(kind: kind, first: dates.min() ?? key, last: dates.max() ?? key,
                                         transactions: value.rows, documents: value.documents)
        }
        return groups.sorted { isWhole ? $0.first < $1.first : $0.first > $1.first }
    }

    private static func key(_ date: String, _ event: LedgerEvent) -> String {
        guard event.start != nil else { return date }
        switch event.phase(of: date) {
        case .before: return "before"
        case .during: return date
        case .after: return "after"
        }
    }

    /// From the complete days rather than the page's rows, so a day cut by a
    /// page still shows what it cost.
    func spend(_ event: LedgerEvent, currency: String) -> Int {
        switch kind {
        case .before: event.spend(.before, currency: currency)
        case .after: event.spend(.after, currency: currency)
        case .day: event.days.first { $0.date == first }?.spend(currency) ?? 0
        }
    }
}
