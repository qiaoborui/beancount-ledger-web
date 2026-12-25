import Foundation

// 预算, as plain values and pure functions.
//
// Budgets are directives in the ledger itself; server/internal/app/local_budget.go
// describes them and counts the spending (`/api/ledger/budget`), and
// LedgerBudgetFile.swift writes them. Every budget has its own scope, period
// and currency, and counts by itself: one entry may count toward several.

/// The period a budget starts over with; `once` is a range of days.
enum LedgerBudgetPeriod: String, Codable, CaseIterable, Sendable {
    case weekly, monthly, quarterly, yearly, once

    /// The first and last day of the period `day` is in; `once` has none of
    /// its own. A week begins on Monday, as the engine counts.
    func range(containing day: String) -> (start: String, end: String) {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return (day, day) }
        func months(from first: Int, count: Int) -> (String, String) {
            let start = String(format: "%04d-%02d-01", parts[0], first)
            let next = first + count > 12 ? String(format: "%04d-01-01", parts[0] + 1) : String(format: "%04d-%02d-01", parts[0], first + count)
            return (start, LedgerWidgetDates.adding(-1, to: next))
        }
        switch self {
        case .weekly:
            let start = LedgerWidgetDates.weekStart(day)
            return (start, LedgerWidgetDates.adding(6, to: start))
        case .monthly: return months(from: parts[1], count: 1)
        case .quarterly: return months(from: (parts[1] - 1) / 3 * 3 + 1, count: 3)
        case .yearly: return months(from: 1, count: 12)
        case .once: return (day, day)
        }
    }
}

/// What was spent under an account in each month of the reply, oldest first.
struct LedgerBudgetSpending: Codable, Equatable, Identifiable, Sendable {
    let account: String
    let spending: [Int]

    var id: String { account }
}

struct LedgerBudgetPart: Codable, Equatable, Identifiable, Sendable {
    let account: String
    let amount: Int

    var id: String { account }
}

struct LedgerBudgetAdjustment: Codable, Equatable, Sendable {
    let date: String
    let amount: Int
    /// The budget it was moved from or to.
    var with: String?
}

struct LedgerBudgetSpan: Codable, Equatable, Identifiable, Sendable {
    let start: String
    let end: String
    /// nil when the budget was not there, or was another.
    let limit: Int?
    let used: Int

    var id: String { start }
    var isOver: Bool { limit.map { used > $0 } ?? false }
}

/// One budget in the period shown, in its own currency.
struct LedgerBudgetLine: Codable, Equatable, Identifiable, Sendable {
    enum State: String, Codable, Sendable { case current, upcoming, ended }

    /// The account of a plain budget, the name of a plan.
    let key: String
    var plan = false
    /// Empty for a category that has no name of its own here.
    var name = ""
    /// None is all spending.
    var accounts: [String] = []
    var tags: [String] = []
    var paidFrom: [String] = []
    let period: LedgerBudgetPeriod
    let start: String
    let end: String
    var state = State.current
    /// The amount of a period as written, and in minor units.
    let number: String
    let currency: String
    let amount: Int
    var carryLeft = false
    var carryOver = false
    var alert = true
    /// The amount with what the last period left and the adjustments.
    let limit: Int
    var carried = 0
    var adjustments: [LedgerBudgetAdjustment] = []
    let used: Int
    var count = 0
    /// Entries left out for want of a price.
    var unpriced = 0
    /// Up to this one, oldest first.
    var periods: [LedgerBudgetSpan] = []
    var parts: [LedgerBudgetPart] = []

    var id: String { key }
    var remaining: Int { limit - used }
    var isOver: Bool { used > limit }
    /// Spent of the budget, 0 and up; more than 1 when it is over.
    var ratio: Double { limit > 0 ? max(0, Double(used) / Double(limit)) : isOver ? 2 : 0 }
    var adjusted: Int { adjustments.reduce(0) { $0 + $1.amount } }

    func covers(account: String) -> Bool { account.hasPrefix("Expenses:") && (accounts.isEmpty || Self.contains(accounts, account)) }

    /// Whether an entry of the period counts, as the engine tells.
    func takes(_ transaction: LedgerTransaction) -> Bool {
        (tags.isEmpty || LedgerTagRules.normalized(transaction.tags ?? []).contains { tags.contains($0) })
            && (paidFrom.isEmpty || transaction.postings.contains { Self.contains(paidFrom, $0.account) })
            && transaction.postings.contains { covers(account: $0.account) }
    }

    static func contains(_ parents: [String], _ account: String) -> Bool {
        parents.contains { account == $0 || account.hasPrefix($0 + ":") }
    }
}

struct LedgerBudgetSuggestion: Equatable, Identifiable, Sendable {
    let account: String
    let amount: Int

    var id: String { account }
}

/// The engine's reply for one day.
struct LedgerBudgetReport: Codable, Equatable, Sendable {
    let date: String
    /// Of `unbudgeted` and `accounts`; every budget has its own.
    let currency: String
    let months: [String]
    let firstMonth: String
    let budgets: [LedgerBudgetLine]
    /// What no budget covers this month, by first-level category.
    let unbudgeted: [LedgerBudgetPart]
    /// Every category with spending, its subcategories included.
    let accounts: [LedgerBudgetSpending]
    let sources: [String]
    let ignored: Int

    /// The average of up to three months before the shown one, as far back as
    /// the ledger goes; nil without a whole month to go by.
    func average(_ spending: [Int]) -> Int? {
        let known = zip(months, spending).dropLast().suffix(3)
            .filter { !firstMonth.isEmpty && $0.0 >= firstMonth }.map(\.1)
        guard !known.isEmpty else { return nil }
        return max(0, known.reduce(0, +) / known.count)
    }

    /// Of several categories; one inside another counts once.
    func average(accounts picked: [String]) -> Int? {
        let outer = picked.filter { account in !picked.contains { account.hasPrefix($0 + ":") } }
        let averages = Set(outer).compactMap { account in
            average(accounts.first { $0.account == account }?.spending ?? months.map { _ in 0 })
        }
        return averages.isEmpty ? nil : averages.reduce(0, +)
    }

    /// A first set of budgets: what each first-level category usually costs,
    /// rounded, largest first.
    var suggestions: [LedgerBudgetSuggestion] {
        accounts.filter { $0.account.split(separator: ":").count == 2 }
            .compactMap { item in average(item.spending).map { LedgerBudgetSuggestion(account: item.account, amount: Self.rounded($0)) } }
            .filter { $0.amount > 0 }
            .sorted { ($1.amount, $0.account) < ($0.amount, $1.account) }
    }

    /// To the next 10, 50 or 100, by size: a budget is a round figure.
    static func rounded(_ minorUnits: Int) -> Int {
        guard minorUnits > 0 else { return 0 }
        let step = minorUnits < 100_00 ? 10_00 : minorUnits < 1000_00 ? 50_00 : 100_00
        return (minorUnits + step - 1) / step * step
    }
}

/// A budget that recurring entries fill: rent, subscriptions. It is spent on
/// its day rather than along the period, so it has no pace to keep.
struct LedgerBudgetFixed: Equatable, Sendable {
    let ruleNames: [String]
    /// Entries of the period not recorded yet.
    let pending: Int
    /// The last recorded day of the period.
    let paid: String?

    /// Recurring entries that come to this share of a budget make it fixed.
    static let share = 0.8

    static func of(_ line: LedgerBudgetLine, rules: [LedgerRecurringRule]) -> LedgerBudgetFixed? {
        guard line.tags.isEmpty, !line.accounts.isEmpty, line.amount > 0 else { return nil }
        var total: Decimal = 0, names: [String] = [], pending = 0, paid: String?
        for rule in rules where rule.kind == .expense && !rule.paused && rule.currency == line.currency && line.covers(account: rule.toAccount) {
            guard line.paidFrom.isEmpty || LedgerBudgetLine.contains(line.paidFrom, rule.fromAccount) else { continue }
            var days: [String] = []
            var day = rule.start >= line.start ? rule.start
                : LedgerRecurringSchedule.period(after: LedgerWidgetDates.adding(-1, to: line.start), of: rule)
            while let current = day, current <= min(line.end, rule.until ?? line.end), days.count < 366 {
                days.append(current)
                day = LedgerRecurringSchedule.period(after: current, of: rule)
            }
            guard !days.isEmpty else { continue }
            total += (ExactBookkeepingAmount.parse(rule.amount) ?? 0) * Decimal(days.count)
            names.append(rule.name)
            pending += days.filter { $0 >= rule.next }.count
            if let recorded = days.last(where: { $0 < rule.next }) { paid = max(paid ?? "", recorded) }
        }
        guard NSDecimalNumber(decimal: total * 100 / Decimal(line.amount)).doubleValue >= share else { return nil }
        return LedgerBudgetFixed(ruleNames: names, pending: pending, paid: paid)
    }
}

/// A budget with where today falls in it.
struct LedgerBudgetEntry: Equatable, Identifiable, Sendable {
    let line: LedgerBudgetLine
    let fixed: LedgerBudgetFixed?
    let today: String

    var id: String { line.key }

    /// The day of the period, from 1, and how many it has.
    private var position: (day: Int, days: Int)? {
        guard line.start <= today, today <= line.end, let first = LedgerWidgetDates.date(line.start),
              let last = LedgerWidgetDates.date(line.end), let now = LedgerWidgetDates.date(today) else { return nil }
        func days(_ date: Date) -> Int { Int((date.timeIntervalSince(first) / 86_400).rounded()) + 1 }
        return (days(now), days(last))
    }

    /// Today counts: it can still be spent on.
    var daysLeft: Int? { position.map { $0.days - $0.day + 1 } }
    /// How far the period has come, today included; nil out of the period.
    var progress: Double? { position.map { Double($0.day) / Double($0.days) } }
    /// The day's mark on a bar, which a fixed budget has no use for.
    var mark: Double? { fixed == nil ? progress : nil }
    var perDay: Int? { fixed == nil ? daysLeft.map { max(0, line.remaining) / $0 } : nil }
    /// Spent faster than the days go by, or over.
    var needsAttention: Bool { line.state == .current && (line.isOver || mark.map { line.ratio > $0 } ?? false) }
}

/// The budgets of a day as the page shows them.
struct LedgerBudgetOverview: Equatable, Sendable {
    let report: LedgerBudgetReport
    let today: String
    /// The one at the top of the page, on the overview and in the widget.
    let lead: LedgerBudgetEntry?
    /// The others in progress: over first, then by how much of each is spent.
    let others: [LedgerBudgetEntry]
    let upcoming: [LedgerBudgetEntry]
    let ended: [LedgerBudgetEntry]

    /// `pinned` is the key the user chose to lead; else it is the largest
    /// monthly one, which most spending goes through.
    init(report: LedgerBudgetReport, rules: [LedgerRecurringRule], today: String, pinned: String? = nil) {
        self.report = report
        self.today = today
        let entries = report.budgets.map { LedgerBudgetEntry(line: $0, fixed: .of($0, rules: rules), today: today) }
        let current = entries.filter { $0.line.state == .current }
        func weight(_ entry: LedgerBudgetEntry) -> (Int, Int, Int) {
            (entry.fixed == nil ? 1 : 0, entry.line.period == .monthly && entry.line.currency == report.currency ? 1 : 0, entry.line.limit)
        }
        let lead = current.first { $0.id == pinned } ?? current.max { weight($0) < weight($1) }
        self.lead = lead
        others = current.filter { $0.id != lead?.id }.sorted {
            if $0.line.isOver != $1.line.isOver { return $0.line.isOver }
            if ($0.fixed == nil) != ($1.fixed == nil) { return $0.fixed == nil }
            return ($1.line.ratio, $0.id) < ($0.line.ratio, $1.id)
        }
        upcoming = entries.filter { $0.line.state == .upcoming }.sorted { ($0.line.start, $0.id) < ($1.line.start, $1.id) }
        ended = entries.filter { $0.line.state == .ended }.sorted { ($1.line.end, $0.id) < ($0.line.end, $1.id) }
    }

    func entry(_ key: String) -> LedgerBudgetEntry? {
        ([lead].compactMap { $0 } + others + upcoming + ended).first { $0.id == key }
    }

    /// What is over, or spent faster than the days go by, besides the lead.
    var attention: [LedgerBudgetEntry] { others.filter(\.needsAttention) }
}

/// The budget put first, kept on the device for one ledger, and whether the
/// offer to merge budgets was turned down.
enum LedgerBudgetPreference {
    static func pinned(_ ledger: UUID, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: "ledger.budget.pinned." + ledger.uuidString)
    }

    static func pin(_ key: String?, _ ledger: UUID, defaults: UserDefaults = .standard) {
        defaults.set(key, forKey: "ledger.budget.pinned." + ledger.uuidString)
    }

    static func declinedTidy(_ ledger: UUID, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: "ledger.budget.tidy-declined." + ledger.uuidString)
    }

    static func declineTidy(_ ledger: UUID, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: "ledger.budget.tidy-declined." + ledger.uuidString)
    }
}

/// Monthly budgets of subcategories that could be one of the category over
/// them, from when a budget could only cover one category each.
struct LedgerBudgetMerge: Equatable, Identifiable, Sendable {
    let account: String
    let currency: String
    let lines: [LedgerBudgetLine]

    var id: String { account + " " + currency }
    var amount: Int { lines.reduce(0) { $0 + $1.amount } }

    static func groups(_ report: LedgerBudgetReport) -> [LedgerBudgetMerge] {
        let taken = Set(report.budgets.map(\.key))
        let plain = report.budgets.filter {
            !$0.plan && $0.period == .monthly && $0.name.isEmpty && !$0.carryLeft && !$0.carryOver && $0.adjustments.isEmpty
                && $0.key.split(separator: ":").count >= 3
        }
        let groups = Dictionary(grouping: plain) { $0.key.split(separator: ":").prefix(2).joined(separator: ":") }
        // One nested in another would be counted twice, and one key holds one currency.
        return groups.compactMap { account, lines in
            guard !taken.contains(account), lines.count > 1, Set(lines.map(\.currency)).count == 1,
                  !lines.contains(where: { line in lines.contains { line.key.hasPrefix($0.key + ":") } }) else { return nil }
            return LedgerBudgetMerge(account: account, currency: lines[0].currency, lines: lines)
        }.sorted { ($1.amount, $0.account) < ($0.amount, $1.account) }
    }
}

/// 超支提醒: says so once when spending takes a budget over.
enum LedgerBudgetAlerts {
    static let url = URL(string: "ledger://budget")!

    /// What was known at the last look, kept on the device for one ledger.
    struct State: Codable, Equatable, Sendable {
        struct Budget: Codable, Equatable, Sendable {
            let start: String
            let used: Int
            let over: Bool
        }

        let budgets: [String: Budget]
    }

    /// The new state, and how many budgets went over since the last look. A
    /// budget set below what is already spent is the user's own doing and not
    /// news; one that comes back under and goes over again is.
    static func look(at overview: LedgerBudgetOverview, last: State?) -> (state: State, fresh: Int) {
        let lines = overview.report.budgets.filter { $0.alert && $0.state == .current }
        let state = State(budgets: Dictionary(lines.map { ($0.key, .init(start: $0.start, used: $0.used, over: $0.isOver && $0.used > 0)) },
                                              uniquingKeysWith: { first, _ in first }))
        let fresh = state.budgets.filter { key, budget in
            guard budget.over else { return false }
            guard let last else { return true }
            guard let before = last.budgets[key] else { return false }
            return before.start != budget.start || !before.over && budget.used > before.used
        }
        return (state, fresh.count)
    }

    /// No names or amounts, since a notification shows on a locked phone.
    static func occurrence(count: Int, now: Date) -> LedgerReminderOccurrence {
        LedgerReminderOccurrence(kind: .budget, fireDate: now, title: String(localized: "预算超支了"),
            body: String(localized: "有 \(count) 条预算超支了。"),
            categoryIdentifier: LedgerReminderNotification.plainCategory, url: url)
    }
}

/// A budget by its own name, or its category by the name it has elsewhere. A
/// first-level category often has no account of its own.
enum LedgerBudgetName {
    static func title(_ line: LedgerBudgetLine, accounts: [LedgerAccount]) -> String {
        line.name.isEmpty ? title(line.key, accounts: accounts) : line.name
    }

    static func title(_ path: String, accounts: [LedgerAccount]) -> String {
        if let account = accounts.first(where: { $0.account == path }) {
            return LedgerAccountChoice(account: path, label: account.displayLabel, group: account.group, active: account.active).title
        }
        let parts = path.split(separator: ":")
        return parts.count == 2 ? LedgerCategoryList.title(forSection: String(parts[1]), kind: .expense)
            : parts.last.map(String.init) ?? path
    }
}

/// A typed budget amount. A decimal pad types a comma in some regions.
enum LedgerBudgetInput {
    static func minorUnits(_ text: String, decimalSeparator: String? = Locale.current.decimalSeparator) -> Int? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return 0 }
        if !value.contains("."), value.filter({ $0 == "," }).count == 1, decimalSeparator == "," {
            value = value.replacingOccurrences(of: ",", with: ".")
        }
        value = value.replacingOccurrences(of: ",", with: "")
        guard let amount = ExactBookkeepingAmount.parse(value), amount >= 0, amount < 1_000_000_000_000 else { return nil }
        return NSDecimalNumber(decimal: amount * 100).rounding(accordingToBehavior: nil).intValue
    }

    /// As Beancount reads it, two decimals.
    static func number(minorUnits: Int) -> String {
        let magnitude = abs(minorUnits)
        return (minorUnits < 0 ? "-" : "") + String(format: "%d.%02d", magnitude / 100, magnitude % 100)
    }

    /// For a text field: no thousands separator, no ".00".
    static func field(minorUnits: Int) -> String {
        minorUnits % 100 == 0 ? String(minorUnits / 100) : number(minorUnits: minorUnits)
    }
}
