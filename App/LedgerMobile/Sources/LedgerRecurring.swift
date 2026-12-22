import Foundation

// 周期记账, as plain values and pure functions.
//
// A recurring entry (rent, a subscription, salary) is a rule kept in the
// ledger itself, one Beancount `custom` directive per rule in
// `recurring.bean`, so it syncs, backs up and can be edited like the rest:
//
//     2026-01-31 custom "recurring" "3f2a9c1e" "房租"
//       every: "1 month"
//       next: 2026-02-28
//       amount: 3500.00 CNY
//       from-account: Assets:Bank
//       to-account: Expenses:Rent
//
// The directive's date is the schedule's anchor and `next` the first period
// not recorded or skipped yet. Nothing is ever written by itself: a due
// period waits until the user records it (through the change preview, in the
// same change that moves `next`) or skips it.

enum LedgerRecurringUnit: String, CaseIterable, Identifiable, Sendable {
    case day, week, month, year

    var id: String { rawValue }

    var component: Calendar.Component {
        switch self {
        case .day, .week: .day
        case .month: .month
        case .year: .year
        }
    }

    /// How many `component`s one unit is.
    var factor: Int { self == .week ? 7 : 1 }
}

/// What a rule books. It follows from the two accounts, never stored.
enum LedgerRecurringKind: String, CaseIterable, Identifiable, Sendable {
    case expense, income, transfer

    var id: String { rawValue }

    static func of(from: String, to: String) -> Self {
        if from.hasPrefix("Income:") { return .income }
        return to.hasPrefix("Expenses:") ? .expense : .transfer
    }

    /// Whether `account` may be the money's origin / destination.
    func allowsFrom(_ account: String) -> Bool {
        self == .income ? account.hasPrefix("Income:") : Self.isFunding(account)
    }

    func allowsTo(_ account: String) -> Bool {
        self == .expense ? account.hasPrefix("Expenses:") : Self.isFunding(account)
    }

    private static func isFunding(_ account: String) -> Bool {
        account.hasPrefix("Assets:") || account.hasPrefix("Liabilities:")
    }
}

struct LedgerRecurringRule: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    /// The schedule's anchor, `yyyy-MM-dd`. Every period counts from it, so a
    /// rule on the 31st falls on the 28th in February and the 31st in March.
    var start: String
    var unit: LedgerRecurringUnit = .month
    var interval = 1
    /// The first period not recorded or skipped yet.
    var next: String
    /// The last day a period may fall on; nil goes on forever.
    var until: String?
    var paused = false
    /// A positive decimal as text, the way every amount reaches Beancount.
    var amount: String
    var currency: String
    var fromAccount: String
    var toAccount: String
    var payee = ""
    /// Metadata lines of the directive this version does not know, kept as written.
    var unknownLines: [String] = []

    var kind: LedgerRecurringKind { .of(from: fromAccount, to: toAccount) }

    static func newID() -> String { String(UUID().uuidString.lowercased().prefix(8)) }

    func validate() throws {
        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw BookkeepingError.reviewRequired(message) }
        }
        try require(!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, String(localized: "请填写名称。"))
        try require((ExactBookkeepingAmount.parse(amount) ?? 0) > 0, String(localized: "请填写大于 0 的金额。"))
        try require(!fromAccount.isEmpty && !toAccount.isEmpty && fromAccount != toAccount,
                    String(localized: "请选择两个不同的账户。"))
        try require(!currency.isEmpty, String(localized: "请填写币种。"))
        try require((1...999).contains(interval), String(localized: "间隔要在 1 到 999 之间。"))
        try require(LedgerRecurringSchedule.date(start) != nil && LedgerRecurringSchedule.date(next) != nil,
                    String(localized: "请选择日期。"))
        if let until {
            try require(LedgerRecurringSchedule.date(until) != nil && until >= start,
                        String(localized: "结束日期不能早于开始日期。"))
        }
    }
}

/// Date arithmetic on `yyyy-MM-dd` days, in one fixed calendar so a time zone
/// or daylight saving change never moves a period.
enum LedgerRecurringSchedule {
    /// The most periods listed for one rule, and written in one change.
    static let maximumDue = 100

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    static func date(_ text: String) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.utf8.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              self.text(date) == text else { return nil }
        return date
    }

    static func text(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The first period strictly after `day`.
    static func period(after day: String, of rule: LedgerRecurringRule) -> String? {
        guard let start = date(rule.start), let day = date(day), rule.interval > 0 else { return nil }
        if day < start { return rule.start }
        let step = rule.interval * rule.unit.factor
        let elapsed = calendar.dateComponents([rule.unit.component], from: start, to: day)
            .value(for: rule.unit.component) ?? 0
        // A clamped month end can count one short, so begin one step early.
        var index = max(0, elapsed / step - 1)
        while let candidate = calendar.date(byAdding: rule.unit.component, value: index * step, to: start) {
            if candidate > day { return text(candidate) }
            index += 1
        }
        return nil
    }

    /// The periods waiting to be recorded on `today`, oldest first.
    static func due(_ rule: LedgerRecurringRule, today: String, limit: Int = maximumDue) -> [String] {
        guard !rule.paused else { return [] }
        let last = min(today, rule.until ?? today)
        var periods: [String] = []
        var day: String? = rule.next
        while let current = day, current <= last, periods.count < limit {
            periods.append(current)
            day = period(after: current, of: rule)
        }
        return periods
    }

    static func isFinished(_ rule: LedgerRecurringRule) -> Bool {
        rule.until.map { rule.next > $0 } ?? false
    }

    /// Rules with something to record first, then by their next day, then the
    /// paused and the finished ones.
    static func sorted(_ rules: [LedgerRecurringRule]) -> [LedgerRecurringRule] {
        func rank(_ rule: LedgerRecurringRule) -> Int { isFinished(rule) ? 2 : rule.paused ? 1 : 0 }
        return rules.sorted { left, right in
            if rank(left) != rank(right) { return rank(left) < rank(right) }
            if left.next != right.next { return left.next < right.next }
            return left.id < right.id
        }
    }

    /// The due periods of every rule as records, oldest first, at most
    /// `maximumDue`. The cut keeps each rule's periods in order.
    static func dueRecords(_ rules: [LedgerRecurringRule], today: String) -> [LedgerRecurringRecord] {
        let all = rules.flatMap { rule in
            due(rule, today: today).map {
                LedgerRecurringRecord(ruleID: rule.id, period: $0, date: $0, amount: rule.amount)
            }
        }
        return Array(all.sorted { ($0.period, $0.ruleID) < ($1.period, $1.ruleID) }.prefix(maximumDue))
    }
}

/// One period of a rule to write: usually as planned, or with the day and
/// amount the user corrected.
struct LedgerRecurringRecord: Equatable, Sendable {
    let ruleID: String
    let period: String
    var date: String
    var amount: String

    /// The metadata key that links a transaction to its rule.
    static let metadataKey = "recurring"

    func entry(_ rule: LedgerRecurringRule) -> LedgerTransactionEntry {
        let positive = amount.hasPrefix("+") ? String(amount.dropFirst()) : amount
        return LedgerTransactionEntry(date: date, flag: "*", payee: rule.payee, narration: rule.name,
            metadata: [Self.metadataKey: .string(rule.id)],
            postings: [
                .init(account: rule.toAccount, amount: positive, currency: rule.currency),
                .init(account: rule.fromAccount, amount: "-" + positive, currency: rule.currency),
            ])
    }
}

/// `recurring.bean` as text and the rules in it. Edits replace only the
/// directive they are about; comments and anything else in the file stay.
struct LedgerRecurringFile: Equatable, Sendable {
    static let path = "recurring.bean"

    private(set) var lines: [String]

    init(text: String = "") {
        // "\r\n" is one Character in Swift, so it has to go before splitting.
        lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while lines.last?.isEmpty == true { lines.removeLast() }
    }

    var text: String { lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n" }

    var rules: [LedgerRecurringRule] { blocks.compactMap(\.rule) }

    /// Recurring directives whose fields cannot be read, e.g. after an edit by hand.
    var unreadableCount: Int { blocks.filter { $0.rule == nil }.count }

    /// Replaces the rule with the same id, or adds it at the end.
    mutating func save(_ rule: LedgerRecurringRule) {
        let written = Self.directive(rule)
        if let block = blocks.first(where: { $0.rule?.id == rule.id }) {
            lines.replaceSubrange(block.range, with: written)
        } else {
            if lines.last?.isEmpty == false { lines.append("") }
            lines += written
        }
    }

    mutating func remove(id: String) {
        guard let block = blocks.first(where: { $0.rule?.id == id }) else { return }
        lines.removeSubrange(block.range)
        // The blank line that separated it goes with it.
        let index = block.range.lowerBound
        if index > 0, lines[index - 1].isEmpty, index >= lines.count || lines[index].isEmpty { lines.remove(at: index - 1) }
    }

    /// Moves a rule past `period`, which must be the one it is waiting on: a
    /// ledger that moved on since the page was read is never recorded twice.
    @discardableResult
    mutating func advance(id: String, past period: String) throws -> LedgerRecurringRule {
        guard var rule = rules.first(where: { $0.id == id }), rule.next == period,
              let next = LedgerRecurringSchedule.period(after: period, of: rule) else {
            throw BookkeepingError.expiredPreview
        }
        let before = rule
        rule.next = next
        save(rule)
        return before
    }

    // MARK: Reading

    private struct Block {
        let range: Range<Int>
        let rule: LedgerRecurringRule?
    }

    private var blocks: [Block] {
        let header = #/^(\d{4}-\d{2}-\d{2})\s+custom\s+"recurring"(.*)$/#
        var found: [Block] = []
        var index = 0
        while index < lines.count {
            guard let match = lines[index].wholeMatch(of: header) else { index += 1; continue }
            var end = index + 1
            while end < lines.count, lines[end].first?.isWhitespace == true,
                  !lines[end].allSatisfy(\.isWhitespace) { end += 1 }
            found.append(Block(range: index..<end,
                               rule: Self.rule(date: String(match.1), values: match.2, body: lines[(index + 1)..<end])))
            index = end
        }
        return found
    }

    private static func rule(date: String, values: Substring, body: ArraySlice<String>) -> LedgerRecurringRule? {
        var rest = values
        guard let id = string(&rest), !id.isEmpty, let name = string(&rest),
              LedgerRecurringSchedule.date(date) != nil else { return nil }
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
        let every = (fields["every"] ?? "").split(separator: " ")
        let amount = (fields["amount"] ?? "").split(separator: " ")
        guard every.count == 2, let interval = Int(every[0]), let unit = LedgerRecurringUnit(rawValue: String(every[1])),
              amount.count == 2, let from = fields["from-account"], let to = fields["to-account"] else { return nil }
        let rule = LedgerRecurringRule(id: id, name: name, start: date, unit: unit, interval: interval,
            next: fields["next"] ?? date, until: fields["until"], paused: fields["paused"] == "TRUE",
            // Beancount numbers may group thousands.
            amount: amount[0].replacingOccurrences(of: ",", with: ""), currency: String(amount[1]),
            fromAccount: from, toAccount: to, payee: fields["payee"] ?? "", unknownLines: unknown)
        return (try? rule.validate()) == nil ? nil : rule
    }

    private static let known: Set<String> = ["every", "next", "until", "paused", "amount", "from-account", "to-account", "payee"]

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

    // MARK: Writing

    private static func directive(_ rule: LedgerRecurringRule) -> [String] {
        var lines = ["\(rule.start) custom \"recurring\" \(quoted(rule.id)) \(quoted(rule.name))"]
        lines.append("  every: \"\(rule.interval) \(rule.unit.rawValue)\"")
        lines.append("  next: \(rule.next)")
        if let until = rule.until { lines.append("  until: \(until)") }
        if rule.paused { lines.append("  paused: TRUE") }
        lines.append("  amount: \(rule.amount) \(rule.currency)")
        lines.append("  from-account: \(rule.fromAccount)")
        lines.append("  to-account: \(rule.toAccount)")
        if !rule.payee.isEmpty { lines.append("  payee: \(quoted(rule.payee))") }
        return lines + rule.unknownLines
    }

    private static func quoted(_ text: String) -> String {
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
        return "\"" + line.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// The rules of one ledger revision, as the page shows them.
struct LedgerRecurringSnapshot: Equatable, Sendable {
    var revisionID: UUID
    var rules: [LedgerRecurringRule]
    var unreadableCount: Int
}

enum LedgerRecurringReminders {
    static let source = "recurring"
    static let url = URL(string: "ledger://recurring")!
    /// How many due days ahead are kept pending.
    static let horizon = 12

    /// How many entries fall on each coming due day; what is overdue counts
    /// as `today`. Only days and counts, so it can be kept outside the ledger.
    static func dueDays(_ rules: [LedgerRecurringRule], today: String) -> [String: Int] {
        var counts: [String: Int] = [:]
        for rule in rules where !rule.paused {
            if !LedgerRecurringSchedule.due(rule, today: today, limit: 1).isEmpty { counts[today, default: 0] += 1 }
            var day = rule.next > today ? rule.next : LedgerRecurringSchedule.period(after: today, of: rule)
            for _ in 0..<horizon {
                guard let current = day, current <= rule.until ?? current else { break }
                counts[current, default: 0] += 1
                day = LedgerRecurringSchedule.period(after: current, of: rule)
            }
        }
        return counts
    }

    /// One reminder a day with something due, at the set time; no amounts or
    /// names, since a notification shows on a locked phone. What is already
    /// overdue is asked about once more, at the next occurrence of the time.
    static func contribution(days: [String: Int], time: LedgerReminderTime,
                             now: Date, calendar: Calendar) -> LedgerReminderContribution {
        let today = LedgerDateRange.today(now: now)
        // Days read earlier may have passed since.
        let counts = Dictionary(days.map { (max($0.key, today), $0.value) }, uniquingKeysWith: +)
        var occurrences: [LedgerReminderOccurrence] = []
        for (day, count) in counts.sorted(by: { $0.key < $1.key }).prefix(horizon) {
            guard let date = LedgerDateRange.parse(day),
                  var fire = LedgerReminderPlanner.at(time, on: date, calendar: calendar) else { continue }
            if fire <= now {
                guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: fire) else { continue }
                fire = tomorrow
            }
            // Something overdue moved onto a day that has its own reminder.
            if let last = occurrences.last, last.fireDate == fire { continue }
            occurrences.append(LedgerReminderOccurrence(kind: .recurring, fireDate: fire,
                title: String(localized: "周期账单到期了"),
                body: String(localized: "有 \(count) 笔周期账单等你确认入账。"),
                categoryIdentifier: LedgerReminderNotification.plainCategory, url: url))
        }
        return LedgerReminderContribution(occurrences: occurrences)
    }
}
