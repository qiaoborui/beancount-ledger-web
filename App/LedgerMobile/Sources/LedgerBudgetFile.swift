import Foundation

// Writing 预算 into the ledger: `budgets.bean`, or the file a budget written by
// hand is in. server/internal/app/local_budget.go describes the directives, and
// server/mobileagent/planning_budget.go writes the same ones for Pilot.

/// A budget as the editor fills it in.
struct LedgerBudgetDraft: Equatable, Sendable {
    var name = ""
    /// Minor units of a whole period.
    var amount = 0
    var currency: String
    var period = LedgerBudgetPeriod.monthly
    /// The days of a `once` budget.
    var start = ""
    var until = ""
    var accounts: [String] = []
    var tags: [String] = []
    var paidFrom: [String] = []
    var carryLeft = false
    var carryOver = false
    var alert = true
    /// Its one category has another budget, so it goes by its name.
    var separate = false

    init(currency: String) { self.currency = currency }

    init(_ line: LedgerBudgetLine) {
        name = line.name
        amount = line.amount
        currency = line.currency
        period = line.period
        if line.period == .once { (start, until) = (line.start, line.end) }
        (accounts, tags, paidFrom) = (line.accounts, line.tags, line.paidFrom)
        (carryLeft, carryOver, alert) = (line.carryLeft, line.carryOver, line.alert)
    }

    /// Fava knows a budget of one category; what it cannot say is a plan.
    var isPlan: Bool { separate || accounts.count != 1 || !tags.isEmpty || !paidFrom.isEmpty || period == .once }
    var key: String { isPlan ? name : accounts[0] }

    enum Problem: Equatable { case amount, name, days }

    /// What keeps it from being saved.
    var problem: Problem? {
        if amount <= 0 { return .amount }
        if isPlan && name.isEmpty || Self.cleaned(name: name) != name { return .name }
        if period == .once, start.isEmpty || until < start { return .days }
        return nil
    }

    /// Without what a directive's text or key cannot have.
    static func cleaned(name: String) -> String {
        name.filter { !"\"\\:\n\r".contains($0) }.trimmingCharacters(in: .whitespaces)
    }
}

enum LedgerBudgetChange: Equatable, Sendable {
    /// A new budget, or `replacing` by its key from this period on.
    case save(LedgerBudgetDraft, replacing: String?)
    /// No budget from this period on.
    case end(String)
    /// More or less for the period `day` is in; `from` gives it up.
    case adjust(String, amount: Int, day: String, from: String?)
    /// One budget for the category over several, which end.
    case merge(LedgerBudgetMerge)
}

/// A ledger file as text and the budgets in it. Edits touch only the
/// directives they are about; comments and anything else stay.
struct LedgerBudgetFile: Equatable, Sendable {
    static let path = "budgets.bean"

    fileprivate(set) var lines: [String]
    /// The file's own line ending, kept when it is written back.
    private let newline: String

    init(text: String = "") {
        newline = text.contains("\r\n") ? "\r\n" : "\n"
        lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.last?.isEmpty == true { lines.removeLast() }
    }

    var text: String { lines.isEmpty ? "" : lines.joined(separator: newline) + newline }

    struct Directive: Equatable, Sendable {
        enum Kind: String, Sendable { case budget, plan = "budget-plan", adjust = "budget-adjust" }

        let range: Range<Int>
        let kind: Kind
        let date: String
        let key: String
        /// nil for an adjustment, or one the engine does not count.
        let period: LedgerBudgetPeriod?
        let number: String
        let currency: String
        /// The other budget of a move.
        let with: String?
        /// Metadata this app does not write, as it stands.
        let extra: [String]

        var isZero: Bool { number.allSatisfy { "0.,".contains($0) } }
    }

    var directives: [Directive] {
        let header = #/^(\d{4})[-\/](\d{1,2})[-\/](\d{1,2})\s+custom\s+"(budget|budget-plan|budget-adjust)"\s+(.*)$/#
        let known: Set<String> = ["name", "until", "accounts", "tags", "paid-from", "rollover", "alert", "with"]
        var found: [Directive] = [], index = 0
        while index < lines.count {
            guard let match = lines[index].wholeMatch(of: header), let month = Int(match.2), let day = Int(match.3),
                  let kind = Directive.Kind(rawValue: String(match.4)) else { index += 1; continue }
            var end = index + 1
            while end < lines.count, lines[end].first?.isWhitespace == true, !lines[end].allSatisfy(\.isWhitespace) { end += 1 }
            var values = Self.values(match.5)
            let range = index..<end
            index = end
            guard values.count == (kind == .adjust ? 3 : 4) else { continue }
            let period = kind == .adjust ? nil : LedgerBudgetPeriod(rawValue: values.remove(at: 1))
            found.append(Directive(range: range, kind: kind, date: "\(match.1)-" + String(format: "%02d-%02d", month, day), key: values[0],
                                   period: period, number: values[1], currency: values[2],
                                   with: lines[range.dropFirst()].first { Self.metadataKey($0) == "with" }.flatMap {
                                       $0.firstMatch(of: #/:\s*"([^"]*)"/#).map { String($0.1) }
                                   },
                                   extra: lines[range.dropFirst()].filter { !known.contains(Self.metadataKey($0)) }))
        }
        return found
    }

    /// The values of a line up to its comment, without quotes.
    private static func values(_ text: Substring) -> [String] {
        text.matches(of: #/"((?:[^"\\]|\\.)*)"|;.*|[^\s"]+/#).map { match in match.1.map(String.init) ?? String(match.0) }
            .prefix { !$0.hasPrefix(";") }.map { $0 }
    }

    private static func metadataKey(_ line: String) -> String {
        line.split(separator: ":", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    mutating func remove(where matches: (Directive) -> Bool) {
        for directive in directives.reversed() where matches(directive) { lines.removeSubrange(directive.range) }
    }

    /// Gives adjustments from a day on, and every directive of a renamed plan,
    /// the new key.
    mutating func rekey(_ old: String, to new: String, from day: String, plans: Bool) {
        for directive in directives {
            let renamed = directive.kind == .adjust ? directive.date >= day : directive.kind == .plan && plans
            for index in directive.range {
                let isHeader = index == directive.range.lowerBound
                guard isHeader ? renamed && directive.key == old : directive.kind == .adjust && renamed && Self.metadataKey(lines[index]) == "with",
                      let range = lines[index].range(of: "\"\(old)\"") else { continue }
                lines[index].replaceSubrange(range, with: "\"\(new)\"")
            }
        }
    }
}

/// Every file of a ledger with budgets in it, and the one new directives go to.
struct LedgerBudgetFiles: Equatable, Sendable {
    var files: [String: LedgerBudgetFile]
    let target: String

    enum Failure: LocalizedError, Equatable {
        case taken(String), missing

        var errorDescription: String? {
            switch self {
            case let .taken(key): String(localized: "已经有一条“\(key)”的预算了，改那一条，或者换个名称。")
            case .missing: String(localized: "这条预算已经不在账本里了，返回预算页再看看。")
            }
        }
    }

    init(_ files: [String: LedgerBudgetFile], target: String) {
        self.files = files
        self.target = target
        if files[target] == nil { self.files[target] = LedgerBudgetFile() }
    }

    mutating func apply(_ changes: [LedgerBudgetChange], today: String) throws {
        for change in changes {
            switch change {
            case let .save(draft, replacing): try save(draft, replacing: replacing, today: today)
            case let .end(key):
                let budget = try current(key, on: today)
                end(budget, today: today)
                dropAdjustments(of: budget, today: today)
            case let .adjust(key, amount, day, from): try adjust(key, amount: amount, day: day, from: from)
            case let .merge(merge):
                for line in merge.lines {
                    let budget = try current(line.key, on: today)
                    end(budget, today: today)
                    for path in files.keys { files[path]?.rekey(budget.key, to: merge.account, from: Self.start(budget, today: today), plans: false) }
                }
                // What moved between them stays within the one they became.
                for path in files.keys { files[path]?.remove { $0.kind == .adjust && $0.key == merge.account && $0.with == merge.account } }
                var draft = LedgerBudgetDraft(currency: merge.currency)
                draft.accounts = [merge.account]
                draft.amount = merge.amount
                try save(draft, replacing: nil, today: today)
            }
        }
    }

    private var all: [LedgerBudgetFile.Directive] {
        files.sorted { $0.key < $1.key }.flatMap(\.value.directives).filter { $0.kind != .adjust }
    }

    /// The directive in force on a day.
    private func find(_ key: String, on day: String) -> LedgerBudgetFile.Directive? {
        let found = all.filter { directive in
            directive.key == key && directive.period.map { $0 == .once || directive.date <= $0.range(containing: day).end } ?? false
        }.enumerated().max { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }?.element
        return found?.isZero == true ? nil : found
    }

    private func current(_ key: String, on day: String) throws -> LedgerBudgetFile.Directive {
        guard let found = find(key, on: day) else { throw Failure.missing }
        return found
    }

    private mutating func remove(where matches: (LedgerBudgetFile.Directive) -> Bool) {
        for path in files.keys { files[path]?.remove { $0.kind != .adjust && matches($0) } }
    }

    /// The first day of the period a budget is in; all of its days for `once`.
    private static func start(_ budget: LedgerBudgetFile.Directive, today: String) -> String {
        budget.period.map { $0 == .once ? "" : $0.range(containing: today).start } ?? today
    }

    /// Without the adjustments of a budget that ended, so that a new one does
    /// not get them; what it was given goes back where that period still runs.
    private mutating func dropAdjustments(of budget: LedgerBudgetFile.Directive, today: String) {
        let own = Self.start(budget, today: today)
        let givers = Set(files.values.flatMap(\.directives).filter { $0.kind == .adjust && $0.with == budget.key }.map(\.key))
        let starts = givers.reduce(into: [String: String]()) { starts, key in
            starts[key] = find(key, on: today).map { Self.start($0, today: today) }
        }
        for path in files.keys {
            files[path]?.remove { item in
                guard item.kind == .adjust else { return false }
                if item.key == budget.key { return item.date >= own }
                return item.with == budget.key && item.number.hasPrefix("-") && starts[item.key].map { item.date >= $0 } ?? false
            }
        }
    }

    private mutating func append(_ lines: [String]) { files[target]?.lines.append(contentsOf: lines) }

    // MARK: Changes

    private mutating func save(_ draft: LedgerBudgetDraft, replacing: String?, today: String) throws {
        let old = try replacing.map { try current($0, on: today) }
        let start = draft.period == .once ? draft.start : draft.period.range(containing: today).start
        if old?.key != draft.key {
            guard find(draft.key, on: today) == nil else { throw Failure.taken(draft.key) }
            if let old, old.kind == .plan, draft.isPlan {
                // A new name is the same budget, its past included.
                for path in files.keys { files[path]?.rekey(old.key, to: draft.key, from: "", plans: true) }
            } else if let old, let period = old.period {
                end(old, today: today)
                for path in files.keys { files[path]?.rekey(old.key, to: draft.key, from: period.range(containing: today).start, plans: false) }
            }
        }
        remove { $0.key == draft.key && ($0.period == .once || $0.date >= start) }
        append(Self.lines(draft, date: start) + (old?.extra ?? []))
    }

    /// Ends a budget with this period, keeping the ones before.
    private mutating func end(_ budget: LedgerBudgetFile.Directive, today: String) {
        guard let period = budget.period else { return }
        let start = period.range(containing: today).start
        remove { $0.key == budget.key && (period == .once || $0.period == .once || $0.date >= start) }
        guard all.contains(where: { $0.key == budget.key }) else { return }
        append([Self.header(budget.kind, key: budget.key, date: start, period: period, amount: 0, currency: budget.currency)])
    }

    private mutating func adjust(_ key: String, amount: Int, day: String, from: String?) throws {
        let budget = try current(key, on: day)
        if let from {
            let giver = try current(from, on: day)
            guard giver.currency == budget.currency else { throw Failure.missing }
            append(Self.adjustment(from, amount: -amount, currency: giver.currency, day: day, with: key))
        }
        append(Self.adjustment(key, amount: amount, currency: budget.currency, day: day, with: from))
    }

    // MARK: Text

    private static func adjustment(_ key: String, amount: Int, currency: String, day: String, with other: String?) -> [String] {
        ["\(day) custom \"budget-adjust\" \"\(key)\" \(LedgerBudgetInput.number(minorUnits: amount)) \(currency)"]
            + (other.map { ["  with: \"\($0)\""] } ?? [])
    }

    private static func header(_ kind: LedgerBudgetFile.Directive.Kind, key: String, date: String, period: LedgerBudgetPeriod,
                               amount: Int, currency: String) -> String {
        "\(date) custom \"\(kind.rawValue)\" \(kind == .plan ? "\"\(key)\"" : key) \"\(period.rawValue)\" "
            + LedgerBudgetInput.number(minorUnits: amount) + " " + currency
    }

    private static func lines(_ draft: LedgerBudgetDraft, date: String) -> [String] {
        var lines = [header(draft.isPlan ? .plan : .budget, key: draft.key, date: date, period: draft.period, amount: draft.amount,
                            currency: draft.currency)]
        func quoted(_ key: String, _ value: String) {
            if !value.isEmpty { lines.append("  \(key): \"\(value)\"") }
        }
        if draft.isPlan {
            if draft.period == .once { lines.append("  until: \(draft.until)") }
            quoted("accounts", draft.accounts.joined(separator: " "))
            quoted("tags", draft.tags.joined(separator: " "))
            quoted("paid-from", draft.paidFrom.joined(separator: " "))
        } else {
            quoted("name", draft.name)
        }
        if draft.period != .once {
            if draft.carryLeft, draft.carryOver { lines.append("  rollover: TRUE") } else {
                quoted("rollover", draft.carryLeft ? "left" : draft.carryOver ? "over" : "")
            }
        }
        if !draft.alert { lines.append("  alert: FALSE") }
        return lines
    }
}
