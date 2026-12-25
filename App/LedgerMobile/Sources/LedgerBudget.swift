import Foundation

// 预算, as plain values and pure functions.
//
// A budget is Fava's directive, kept in the ledger itself:
//
//     2026-12-01 custom "budget" Expenses:Food "monthly" 2400.00 CNY
//
// It holds from its month on, until a later one for the same account; an
// amount of 0 ends it. The engine reads the budgets from any file and counts
// the spending (`/api/ledger/budget`); the app writes them to `budgets.bean`.

/// What was spent under an account in each month of the reply, oldest first.
struct LedgerBudgetSpending: Codable, Equatable, Identifiable, Sendable {
    let account: String
    let spending: [Int]

    var id: String { account }
    var current: Int { spending.last ?? 0 }
}

struct LedgerBudgetLine: Codable, Equatable, Identifiable, Sendable {
    let account: String
    /// In the reply's currency; `number` and `nativeCurrency` are as written.
    /// `valued` is false when no price leads from one to the other.
    let amount: Int
    let valued: Bool
    let number: String
    let nativeCurrency: String
    let spending: [Int]

    var id: String { account }
    var used: Int { spending.last ?? 0 }
    var remaining: Int { amount - used }
    var isOver: Bool { valued && used > amount }
    /// Spent of the budget, 0 and up; more than 1 when it is over.
    var ratio: Double { valued && amount > 0 ? max(0, Double(used) / Double(amount)) : 0 }
}

struct LedgerBudgetSuggestion: Equatable, Identifiable, Sendable {
    let account: String
    let amount: Int

    var id: String { account }
}

/// The engine's reply for one month.
struct LedgerBudgetReport: Codable, Equatable, Sendable {
    let month: String
    let currency: String
    let months: [String]
    let firstMonth: String
    let budgets: [LedgerBudgetLine]
    /// What no budget covers, by first-level category.
    let unbudgeted: [LedgerBudgetSpending]
    /// Every category with spending, its subcategories included.
    let accounts: [LedgerBudgetSpending]
    let projected: Int?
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

    func average(account: String) -> Int? {
        average(accounts.first { $0.account == account }?.spending ?? months.map { _ in 0 })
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

    /// Where a budgeted account's money went this month, by the level below
    /// it, largest first. What has a budget of its own is not in it, and what
    /// was booked on the account itself comes under its own name.
    func breakdown(of line: LedgerBudgetLine) -> [LedgerBudgetSpending] {
        let prefix = line.account + ":", depth = line.account.split(separator: ":").count + 1
        let nested = budgets.filter { $0.account.hasPrefix(prefix) }
        let children = accounts.filter { $0.account.hasPrefix(prefix) && $0.account.split(separator: ":").count == depth }
            .map { child in
                let own = nested.filter { $0.account == child.account || $0.account.hasPrefix(child.account + ":") }
                    .reduce(0) { $0 + $1.used }
                return LedgerBudgetSpending(account: child.account, spending: [child.current - own])
            }
            .filter { $0.current != 0 }
        let direct = line.used - children.reduce(0) { $0 + $1.current }
        let all = children + (direct != 0 && !children.isEmpty ? [LedgerBudgetSpending(account: line.account, spending: [direct])] : [])
        return all.sorted { ($1.current, $0.account) < ($0.current, $1.account) }
    }
}

/// `yyyy-MM` arithmetic.
enum LedgerBudgetMonth {
    static func of(_ day: String) -> String { String(day.prefix(7)) }

    static func shifted(_ month: String, by offset: Int) -> String {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return month }
        let index = parts[0] * 12 + parts[1] - 1 + offset
        return String(format: "%04d-%02d", index / 12, index % 12 + 1)
    }

    static func first(_ month: String) -> String { month + "-01" }

    static func days(_ month: String) -> Int {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return 30 }
        return LedgerDateRange.month(year: parts[0], month: parts[1]).dayCount
    }

    static func last(_ month: String) -> String { month + String(format: "-%02d", days(month)) }

    /// The month the overview's card is about: the one the page shows, or
    /// this one inside a longer range; nil when there is no budget to speak of.
    static func shown(in range: LedgerDateRange, today: String) -> String? {
        if range.preset == .month { return of(range.start) <= of(today) ? of(range.start) : nil }
        return range.start <= today && today <= range.end ? of(today) : nil
    }
}

/// A budget that recurring entries fill: rent, subscriptions. It is spent on
/// its day rather than along the month, so it has no pace to keep.
struct LedgerBudgetFixed: Equatable, Sendable {
    let line: LedgerBudgetLine
    let ruleNames: [String]
    /// Periods of the month not recorded yet.
    let pending: Int
    /// The last recorded day of the month.
    let paid: String?

    /// Recurring entries that come to this share of a budget make it fixed.
    static let share = 0.8

    static func of(_ line: LedgerBudgetLine, budgets: [LedgerBudgetLine], rules: [LedgerRecurringRule], month: String) -> LedgerBudgetFixed? {
        let first = LedgerBudgetMonth.first(month), last = LedgerBudgetMonth.last(month)
        var total: Decimal = 0, names: [String] = [], pending = 0, paid: String?
        for rule in rules where rule.kind == .expense && !rule.paused && rule.currency == line.nativeCurrency {
            // The nearest budget above the account, as the engine counts.
            let owner = budgets.filter { rule.toAccount == $0.account || rule.toAccount.hasPrefix($0.account + ":") }
                .max { $0.account.count < $1.account.count }
            guard owner?.account == line.account else { continue }
            var periods: [String] = []
            var day = rule.start >= first ? rule.start : LedgerRecurringSchedule.date(first)
                .flatMap { LedgerRecurringSchedule.period(after: LedgerRecurringSchedule.text($0.addingTimeInterval(-86_400)), of: rule) }
            while let current = day, current <= min(last, rule.until ?? last), periods.count < 31 {
                periods.append(current)
                day = LedgerRecurringSchedule.period(after: current, of: rule)
            }
            guard !periods.isEmpty else { continue }
            total += (ExactBookkeepingAmount.parse(rule.amount) ?? 0) * Decimal(periods.count)
            names.append(rule.name)
            pending += periods.filter { $0 >= rule.next }.count
            if let recorded = periods.last(where: { $0 < rule.next }) { paid = max(paid ?? "", recorded) }
        }
        guard let budget = ExactBookkeepingAmount.parse(line.number), budget > 0,
              NSDecimalNumber(decimal: total / budget).doubleValue >= share else { return nil }
        return LedgerBudgetFixed(line: line, ruleNames: names, pending: pending, paid: paid)
    }
}

/// One month as the page shows it.
struct LedgerBudgetOverview: Equatable, Sendable {
    let report: LedgerBudgetReport
    /// By how much of each is spent, the most first.
    let everyday: [LedgerBudgetLine]
    let fixed: [LedgerBudgetFixed]
    let total: Int
    let used: Int
    /// The day of the month in progress, else nil.
    let day: Int?
    let days: Int

    init(report: LedgerBudgetReport, rules: [LedgerRecurringRule], today: String) {
        self.report = report
        fixed = report.budgets.compactMap { .of($0, budgets: report.budgets, rules: rules, month: report.month) }
            .sorted { ($1.line.amount, $0.line.account) < ($0.line.amount, $1.line.account) }
        let fixedAccounts = Set(fixed.map(\.line.account))
        everyday = report.budgets.filter { !fixedAccounts.contains($0.account) }
            .sorted { ($1.ratio, $0.account) < ($0.ratio, $1.account) }
        // A budget without a price is listed, but can't be added up.
        let valued = report.budgets.filter(\.valued)
        total = valued.reduce(0) { $0 + $1.amount }
        used = valued.reduce(0) { $0 + $1.used }
        day = LedgerBudgetMonth.of(today) == report.month ? Int(today.suffix(2)) : nil
        days = LedgerBudgetMonth.days(report.month)
    }

    var remaining: Int { total - used }
    /// Today counts: it can still be spent on.
    var daysLeft: Int? { day.map { max(1, days - $0 + 1) } }
    /// How far the month has come, today included.
    var progress: Double? { day.map { Double($0) / Double(days) } }

    /// What can be spent a day until the month ends. What is set aside for
    /// fixed entries is not up for spending.
    var perDay: Int? {
        daysLeft.map { max(0, remaining - reserved) / $0 }
    }

    /// What fixed entries still need this month.
    var reserved: Int { fixed.filter(\.line.valued).reduce(0) { $0 + max(0, $1.line.remaining) } }

    /// The budgets that are over, by how much, then the everyday ones by how
    /// much of each is spent.
    var ranked: [LedgerBudgetLine] {
        report.budgets.filter(\.isOver).sorted { ($0.remaining, $0.account) < ($1.remaining, $1.account) }
            + everyday.filter { $0.valued && !$0.isOver }
    }

    /// What is over, or spent faster than the days go by.
    var attention: [LedgerBudgetLine] {
        ranked.filter { line in line.isOver || progress.map { line.ratio > $0 } ?? false }
    }

    static func sum(_ lines: [LedgerBudgetLine]) -> (used: Int, amount: Int) {
        lines.filter(\.valued).reduce((0, 0)) { ($0.0 + $1.used, $0.1 + $1.amount) }
    }
}

/// 超支提醒: says so once when spending takes a budget over.
enum LedgerBudgetAlerts {
    static let url = URL(string: "ledger://budget")!

    /// What was known at the last look, kept on the device for one ledger.
    struct State: Codable, Equatable, Sendable {
        let month: String
        let used: [String: Int]
        let over: Set<String>
    }

    /// The new state, and how many budgets went over since the last look. A
    /// budget set below what is already spent is the user's own doing and not
    /// news; one that comes back under and goes over again is.
    static func look(at overview: LedgerBudgetOverview, last: State?) -> (state: State, fresh: Int) {
        let budgets = overview.report.budgets.filter(\.valued), month = overview.report.month
        let state = State(month: month, used: Dictionary(uniqueKeysWithValues: budgets.map { ($0.account, $0.used) }),
                          over: Set(budgets.filter(\.isOver).map(\.account)))
        guard let last, last.month == month else { return (state, state.over.count) }
        let fresh = state.over.subtracting(last.over).filter { account in
            last.used[account].map { state.used[account, default: 0] > $0 } ?? false
        }
        return (state, fresh.count)
    }

    /// No names or amounts, since a notification shows on a locked phone.
    static func occurrence(count: Int, now: Date) -> LedgerReminderOccurrence {
        LedgerReminderOccurrence(kind: .budget, fireDate: now, title: String(localized: "预算超支了"),
            body: String(localized: "有 \(count) 类支出超出了本月预算。"),
            categoryIdentifier: LedgerReminderNotification.plainCategory, url: url)
    }
}

/// A category by the name it has elsewhere. A first-level category often has
/// no account of its own.
enum LedgerBudgetName {
    static func title(_ path: String, accounts: [LedgerAccount]) -> String {
        if let account = accounts.first(where: { $0.account == path }) {
            return LedgerAccountChoice(account: path, label: account.displayLabel, group: account.group, active: account.active).title
        }
        let parts = path.split(separator: ":")
        return parts.count == 2 ? LedgerCategoryList.title(forSection: String(parts[1]), kind: .expense)
            : parts.last.map(String.init) ?? path
    }
}

// MARK: - Writing

/// A new amount for one account; "0" ends its budget.
struct LedgerBudgetChange: Equatable, Sendable {
    let account: String
    let number: String
    let currency: String
    /// What is in force before the change, put back after 只改这个月.
    var previous: Amount?

    struct Amount: Equatable, Sendable {
        let number: String
        let currency: String
    }
}

enum LedgerBudgetScope: String, CaseIterable, Sendable {
    /// From this month on.
    case onward
    /// This month alone.
    case month
}

/// A typed budget amount. A decimal pad types a comma in some regions.
enum LedgerBudgetInput {
    /// As Beancount reads it, two decimals; empty is "0.00". nil when it is
    /// not an amount.
    static func number(_ text: String, decimalSeparator: String? = Locale.current.decimalSeparator) -> String? {
        guard let units = minorUnits(text, decimalSeparator: decimalSeparator) else { return nil }
        return number(minorUnits: units)
    }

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

    static func number(minorUnits: Int) -> String {
        String(format: "%d.%02d", minorUnits / 100, minorUnits % 100)
    }

    /// For a text field: no thousands separator, no ".00".
    static func field(_ number: String) -> String {
        guard let units = minorUnits(number, decimalSeparator: ".") else { return number }
        return units % 100 == 0 ? String(units / 100) : self.number(minorUnits: units)
    }
}

/// A ledger file as text and the budgets in it. Edits touch only the
/// directives they are about; comments and anything else stay.
struct LedgerBudgetFile: Equatable, Sendable {
    static let path = "budgets.bean"

    private(set) var lines: [String]
    /// The file's own line ending, kept when it is written back.
    private let newline: String

    init(text: String = "") {
        newline = text.contains("\r\n") ? "\r\n" : "\n"
        lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.last?.isEmpty == true { lines.removeLast() }
    }

    var text: String { lines.isEmpty ? "" : lines.joined(separator: newline) + newline }

    struct Directive: Equatable, Sendable {
        let range: Range<Int>
        let month: String
        let account: String
    }

    /// The monthly budgets of the file, the metadata under them included.
    var directives: [Directive] {
        let header = #/^(\d{4})[-\/](\d{1,2})[-\/]\d{1,2}\s+custom\s+"budget"\s+(Expenses:[^\s"]+)\s+"monthly"\s.*$/#
        var found: [Directive] = [], index = 0
        while index < lines.count {
            guard let match = lines[index].wholeMatch(of: header), let month = Int(match.2) else { index += 1; continue }
            var end = index + 1
            while end < lines.count, lines[end].first?.isWhitespace == true,
                  !lines[end].allSatisfy(\.isWhitespace) { end += 1 }
            found.append(Directive(range: index..<end, month: "\(match.1)-" + String(format: "%02d", month), account: String(match.3)))
            index = end
        }
        return found
    }

    mutating func remove(where matches: (Directive) -> Bool) {
        for directive in directives.reversed() where matches(directive) { lines.removeSubrange(directive.range) }
    }

    mutating func append(month: String, account: String, number: String, currency: String) {
        lines.append("\(LedgerBudgetMonth.first(month)) custom \"budget\" \(account) \"monthly\" \(number) \(currency)")
    }

    /// Writes `changes` from `month` on, or for it alone. `files` holds every
    /// file with budgets, and the new lines go to `target`, one of them.
    static func apply(_ changes: [LedgerBudgetChange], month: String, scope: LedgerBudgetScope,
                      files: inout [String: LedgerBudgetFile], target: String) {
        let next = LedgerBudgetMonth.shifted(month, by: 1)
        for change in changes {
            let resumes = files.values.contains { $0.directives.contains { $0.account == change.account && $0.month == next } }
            for path in files.keys {
                files[path]?.remove {
                    $0.account == change.account && ($0.month == month || scope == .onward && $0.month > month)
                }
            }
            files[target, default: LedgerBudgetFile()]
                .append(month: month, account: change.account, number: change.number, currency: change.currency)
            // The month after goes back to what it was, unless it has its own.
            if scope == .month, !resumes {
                files[target]?.append(month: next, account: change.account, number: change.previous?.number ?? "0.00",
                                      currency: change.previous?.currency ?? change.currency)
            }
        }
    }
}
