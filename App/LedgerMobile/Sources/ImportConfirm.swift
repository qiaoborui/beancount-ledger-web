import Foundation

// What the import's 逐笔确认 and 写入前 pages edit and add up, free of UIKit so
// the package tests cover it. The pages are `ImportConfirmView` and
// `ImportWriteSummaryView`.

/// One imported entry as the confirm page edits it: money going 从 an account
/// 到 another, as on 记一笔. The bill decides which way the money went; the
/// person decides the two accounts, which may both hold money (a transfer).
struct ImportConfirmDraft: Equatable, Sendable {
    enum Side: Equatable, Sendable {
        case from, to
        var other: Side { self == .from ? .to : .from }
    }

    let entry: LedgerImportEntry
    /// The bill's own account received the money.
    let moneyIn: Bool
    private(set) var kind: ManualEntryKind
    /// The two sides' accounts; empty while one is still to be chosen.
    private(set) var category: String
    private(set) var funding: String
    private var swapped = false

    init(entry: LedgerImportEntry) {
        self.entry = entry
        moneyIn = Self.receivesMoney(entry)
        kind = Self.kind(of: entry)
        category = ImportReviewQueue.isMissingAccount(entry.categoryAccount) ? "" : entry.categoryAccount
        funding = ImportReviewQueue.isMissingAccount(entry.fundingAccount) ? "" : entry.fundingAccount
    }

    static func receivesMoney(_ entry: LedgerImportEntry) -> Bool {
        let posting = entry.postings.first { $0.account == entry.fundingAccount }
        return posting.flatMap { Double($0.amount) }.map { $0 > 0 } ?? false
    }

    /// An expense, income or a transfer, by where the entry goes; while that
    /// is not known, by which way the money went.
    static func kind(of entry: LedgerImportEntry) -> ManualEntryKind {
        let account = entry.categoryAccount
        if account.hasPrefix("Expenses:"), !ImportReviewQueue.isMissingAccount(account) { return .expense }
        if account.hasPrefix("Income:") { return .income }
        // The engine's placeholder for the other end of a transfer.
        if account.hasPrefix("Assets:Unknown") { return .transfer }
        if ImportEntryAccounts.isFunding(account), !ImportReviewQueue.isMissingAccount(account) { return .transfer }
        return receivesMoney(entry) ? .income : .expense
    }

    /// The side the bill's own account is on.
    var fundingSide: Side { moneyIn ? .to : .from }

    func account(_ side: Side) -> String { side == fundingSide ? funding : category }

    /// The categories a side picks from; nil when it picks an account.
    func categories(_ side: Side) -> CategoryKind? { side == fundingSide ? nil : kind.category }

    var missingSide: Side? {
        if category.isEmpty { return fundingSide.other }
        return funding.isEmpty ? fundingSide : nil
    }

    var isComplete: Bool { missingSide == nil && category != funding && ImportEntryAccounts.isFunding(funding) }

    mutating func select(_ kind: ManualEntryKind) {
        guard kind != self.kind else { return }
        if swapped { swap() }
        self.kind = kind
        // Coming back to a kind brings back the category the bill came with.
        let original = entry.categoryAccount
        let suits = kind.category.map { original.hasPrefix($0.rawValue + ":") } ?? ImportEntryAccounts.isFunding(original)
        category = suits && !ImportReviewQueue.isMissingAccount(original) && original != funding ? original : ""
    }

    /// Sets one side. An account cannot be on both, so a transfer's other side
    /// is asked for again when it held the same one.
    mutating func pick(_ account: String, _ side: Side) {
        if side == fundingSide {
            funding = account
            if category == account { category = "" }
        } else {
            category = account
            if funding == account { funding = "" }
        }
    }

    mutating func swap() {
        guard kind == .transfer, !category.isEmpty, !funding.isEmpty else { return }
        (category, funding) = (funding, category)
        swapped.toggle()
    }

    /// The entry with the chosen accounts; nil while a side is missing or when
    /// the entry's postings cannot be told apart.
    var result: LedgerImportEntry? {
        guard isComplete, entry.categoryAccount != entry.fundingAccount else { return nil }
        // Seeing the entry and confirming it is the check `!` asks for.
        var entry = entry
        entry.flag = "*"
        if category == entry.categoryAccount, funding == entry.fundingAccount { return entry }
        if let simple = ImportEntryAccounts.applying(category: category, funding: funding, to: entry,
                                                     allowed: [category, funding]) { return simple }
        return entry.applyingReviewEdits(date: entry.date, flag: entry.flag, payee: entry.payee, narration: entry.narration,
                                         amount: entry.amount, categoryAccount: category, fundingAccount: funding)
    }
}

/// The entries one pass of 逐笔确认 goes through. The list is fixed when the
/// pass starts, so its count does not move while entries are settled.
struct ImportConfirmQueue: Equatable, Sendable {
    let ids: [String]
    private(set) var index = 0

    /// Nil when nothing waits for the person.
    init?(pending: [String]) {
        guard !pending.isEmpty else { return nil }
        ids = pending
    }

    var current: String { ids[index] }
    var isLast: Bool { index == ids.count - 1 }

    /// Moves on to the next entry that still waits; false when none is left.
    /// One skipped earlier stays behind and is not asked for again.
    mutating func advance(pending: [String]) -> Bool {
        let waiting = Set(pending)
        guard let next = ids.indices.first(where: { $0 > index && waiting.contains(ids[$0]) }) else { return false }
        index = next
        return true
    }
}

extension LedgerImportEntry {
    /// Where the engine took the accounts from when it only suggested them;
    /// nil when the person or a rule chose them, or one is still missing.
    var suggestionText: String? {
        var parts: [String] = []
        if !ImportReviewQueue.isMissingAccount(categoryAccount), let categoryBasis {
            switch categoryBasis {
            case "history": parts.append(String(localized: "分类按以前的记录"))
            case "bill": parts.append(String(localized: "分类按账单里的类别"))
            default: parts.append(String(localized: "对方账户按卡号或名称匹配"))
            }
        }
        if !ImportReviewQueue.isMissingAccount(fundingAccount), fundingBasis == "card" || fundingBasis == "name" {
            parts.append(String(localized: "付款账户按卡号或名称匹配"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension ImportFundingMapping {
    /// The entries paid with the same method as `entry` that also lack a
    /// payment account, `entry` itself left out.
    static func sharingMissingMethod(with entry: LedgerImportEntry, in entries: [LedgerImportEntry]) -> [String] {
        let method = entry.paymentMethod
        guard !method.isEmpty, ImportReviewQueue.isMissingAccount(entry.fundingAccount) else { return [] }
        return entries.filter {
            $0.id != entry.id && ImportReviewQueue.isMissingAccount($0.fundingAccount)
                && $0.paymentMethod == method
        }.map(\.id)
    }

    /// The other entries of the same merchant that also lack a category and
    /// move money the same way.
    static func sharingMissingCategory(with entry: LedgerImportEntry, in entries: [LedgerImportEntry]) -> [String] {
        let payee = entry.payee.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payee.isEmpty, payee != "/", ImportReviewQueue.isMissingAccount(entry.categoryAccount) else { return [] }
        return entries.filter {
            $0.id != entry.id && $0.categoryAccount == entry.categoryAccount
                && $0.counterInstrument == entry.counterInstrument
                && $0.payee.trimmingCharacters(in: .whitespacesAndNewlines) == payee
                && ImportConfirmDraft.receivesMoney($0) == ImportConfirmDraft.receivesMoney(entry)
        }.map(\.id)
    }
}

/// What the checked entries add up to, for the page before writing.
struct ImportWriteSummary: Equatable, Sendable {
    struct Line: Identifiable, Equatable, Sendable {
        /// The category; empty for spending that has none yet.
        let account: String
        var count: Int
        var minorUnits: Int

        var id: String { account }
    }

    struct Total: Equatable, Sendable {
        var count = 0
        var minorUnits = 0
    }

    /// The currency most entries are in; the lines and totals count only it.
    let currency: String
    /// Spending by category, largest first, with refunds taken off.
    private(set) var categories: [Line] = []
    private(set) var income = Total()
    /// Money between the person's own accounts, in no other total.
    private(set) var transfers = Total()
    /// Entries in other currencies, gross.
    private(set) var others: [Line] = []
    let count: Int

    var expense: Int { categories.reduce(0) { $0 + $1.minorUnits } }

    init(_ entries: [LedgerImportEntry]) {
        count = entries.count
        func code(_ entry: LedgerImportEntry) -> String { entry.currency.isEmpty ? "CNY" : entry.currency }
        let uses = Dictionary(grouping: entries, by: code).mapValues(\.count)
        currency = uses.min { ($1.value, $0.key) < ($0.value, $1.key) }?.key ?? "CNY"
        var spending: [String: Total] = [:]
        var foreign: [String: Total] = [:]
        for entry in entries {
            let amount = Int((entry.amount * 100).rounded())
            guard code(entry) == currency else {
                foreign[code(entry), default: Total()].add(amount)
                continue
            }
            let moneyIn = ImportConfirmDraft.receivesMoney(entry)
            switch ImportConfirmDraft.kind(of: entry) {
            case .transfer: transfers.add(amount)
            case .income: income.add(moneyIn ? amount : -amount)
            case .expense:
                let account = ImportReviewQueue.isMissingAccount(entry.categoryAccount) ? "" : entry.categoryAccount
                spending[account, default: Total()].add(moneyIn ? -amount : amount)
            }
        }
        categories = Self.lines(spending)
        others = Self.lines(foreign)
    }

    private static func lines(_ totals: [String: Total]) -> [Line] {
        totals.map { Line(account: $0.key, count: $0.value.count, minorUnits: $0.value.minorUnits) }
            .sorted { ($1.minorUnits, $0.account) < ($0.minorUnits, $1.account) }
    }

    /// Each line's part of the spending bar, for the lines above zero. The
    /// bar has `limit` parts at most; the last one holds the rest.
    func shares(limit: Int) -> [Double] {
        let amounts = categories.map(\.minorUnits).filter { $0 > 0 }
        let total = Double(amounts.reduce(0, +))
        guard total > 0, limit > 0 else { return [] }
        var parts = amounts.prefix(limit).map { Double($0) / total }
        if amounts.count > limit { parts[limit - 1] += Double(amounts.dropFirst(limit).reduce(0, +)) / total }
        return parts
    }
}

extension ImportWriteSummary.Total {
    fileprivate mutating func add(_ amount: Int) {
        count += 1
        minorUnits += amount
    }
}

/// The dates of a bill (`yyyy-MM-dd`) as the import pages print them.
enum ImportDateText {
    static func day(_ raw: String) -> String {
        date(raw).map(LedgerDateLabel.monthDay) ?? raw
    }

    static func range(_ start: String?, _ end: String?) -> String? {
        guard let last = end ?? start else { return nil }
        guard let first = start, first != last else { return day(last) }
        return String(localized: "\(day(first))至\(day(last))")
    }

    private static func date(_ raw: String) -> Date? {
        let parts = raw.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// The import page's channel tiles: the channels with a bill, longest ago
/// first, and the rest in one tile.
struct ImportChannelTiles: Equatable, Sendable {
    /// A channel whose last bill ends more than this many days ago is late.
    static let dueDays = 35

    let recorded: [LedgerImportChannelStatus]
    let others: [LedgerImportChannelStatus]

    init(_ statuses: [LedgerImportChannelStatus]) {
        recorded = statuses.filter { $0.document != nil && $0.freshness != .removed }
            .sorted { ($0.daysSinceCoverage ?? -1) > ($1.daysSinceCoverage ?? -1) }
        others = statuses.filter { $0.document == nil && $0.freshness != .removed }
    }

    static func progress(_ status: LedgerImportChannelStatus) -> Double {
        min(1, Double(status.daysSinceCoverage ?? 0) / Double(dueDays))
    }
}
