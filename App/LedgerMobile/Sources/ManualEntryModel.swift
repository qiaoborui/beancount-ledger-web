import Foundation

// What 记一笔 edits, free of UIKit so the package tests cover it. The page
// (`ManualEntryView`) draws a `ManualEntryDraft`: one amount moving from an
// account to another, or to several. Entries that shape cannot hold are edited
// posting by posting (`ManualEntryPostingsView`).

enum ManualEntryKind: String, CaseIterable, Identifiable, Sendable {
    case expense, income, transfer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .expense: String(localized: "支出")
        case .income: String(localized: "收入")
        case .transfer: String(localized: "转账")
        }
    }

    /// The categories the entry picks from; a transfer has none.
    var category: CategoryKind? {
        switch self {
        case .expense: .expense
        case .income: .income
        case .transfer: nil
        }
    }
}

// MARK: - Keypad

/// The amount as typed, which may be a sum such as `86+42`.
struct ManualEntryKeypad: Equatable, Sendable {
    private(set) var expression = "0"

    init() {}

    /// Starts from a posting's amount, without its sign.
    init(amount: String) {
        for character in amount where character != "-" && character != "+" { appendDigit(String(character)) }
    }

    init(value: Decimal) {
        self.init(amount: ExactBookkeepingAmount.text(abs(value)))
    }

    var displayText: String { expression }

    /// The amount, with an operator still waiting for its number left out.
    var value: Decimal { evaluate(expression) ?? 0 }

    /// Whether there is a sum to work out: an operator with a number after it.
    var isCalculationPending: Bool {
        guard let last = expression.last, !Self.isOperator(last) else { return false }
        return expression.dropFirst().contains(where: Self.isOperator)
    }

    mutating func appendDigit(_ digit: String) {
        let current = expression.split(omittingEmptySubsequences: false, whereSeparator: Self.isOperator).last ?? ""
        if digit == "." {
            guard !current.contains(".") else { return }
            expression += current.isEmpty ? "0." : "."
            return
        }
        if let dot = current.firstIndex(of: "."), current[dot...].count > 2 { return }
        if current == "0" { expression.removeLast() }
        expression += digit
    }

    mutating func appendOperator(_ symbol: String) {
        if isCalculationPending { evaluateToResult() }
        if let last = expression.last, Self.isOperator(last) { expression.removeLast() }
        expression += symbol
    }

    mutating func deleteLast() {
        expression.removeLast()
        if expression.isEmpty || expression == "-" { expression = "0" }
    }

    mutating func clear() { expression = "0" }

    mutating func evaluateToResult() { expression = ExactBookkeepingAmount.text(value) }

    private static func isOperator(_ character: Character) -> Bool { character == "+" || character == "-" }

    private func evaluate(_ text: String) -> Decimal? {
        var total: Decimal = 0
        var sign: Decimal = 1
        var number = ""
        for character in text {
            guard Self.isOperator(character) else { number.append(character); continue }
            if let value = ExactBookkeepingAmount.parse(number) { total += sign * value }
            sign = character == "-" ? -1 : 1
            number = ""
        }
        if let value = ExactBookkeepingAmount.parse(number) { total += sign * value }
        return total
    }
}

// MARK: - Postings

struct EditableTransactionPosting: Identifiable, Equatable, Sendable {
    let id: UUID
    var account: String
    var amount: String
    var currency: String
    var flag: String?
    var costKind: String?
    var costAmount: String?
    var costCurrency: String?
    var costSpec: String?
    var priceKind: String?
    var priceAmount: String?
    var priceCurrency: String?

    init(
        id: UUID = UUID(),
        account: String,
        amount: String,
        currency: String,
        flag: String? = nil,
        costKind: String? = nil,
        costAmount: String? = nil,
        costCurrency: String? = nil,
        costSpec: String? = nil,
        priceKind: String? = nil,
        priceAmount: String? = nil,
        priceCurrency: String? = nil
    ) {
        self.id = id
        self.account = account
        self.amount = amount
        self.currency = currency
        self.flag = flag
        self.costKind = costKind
        self.costAmount = costAmount
        self.costCurrency = costCurrency
        self.costSpec = costSpec
        self.priceKind = priceKind
        self.priceAmount = priceAmount
        self.priceCurrency = priceCurrency
    }

    init(_ posting: LedgerTransactionEntryPosting) {
        self.init(account: posting.account, amount: posting.amount, currency: posting.currency, flag: posting.flag,
                  costKind: posting.costKind, costAmount: posting.costAmount, costCurrency: posting.costCurrency,
                  costSpec: posting.costSpec, priceKind: posting.priceKind, priceAmount: posting.priceAmount,
                  priceCurrency: posting.priceCurrency)
    }

    var entryPosting: LedgerTransactionEntryPosting {
        LedgerTransactionEntryPosting(account: account, flag: flag, amount: amount, currency: currency,
                                      costKind: costKind, costAmount: costAmount, costCurrency: costCurrency,
                                      costSpec: costSpec, priceKind: priceKind, priceAmount: priceAmount,
                                      priceCurrency: priceCurrency)
    }

    var hasCostOrPrice: Bool { costAmount != nil || costSpec != nil || costKind != nil || priceAmount != nil || priceKind != nil }

    /// What the posting adds to the balance: its cost, else its price, else
    /// its own amount. nil when the text does not say (an empty amount, or a
    /// lot picked by its cost).
    var weight: (amount: Decimal, currency: String)? {
        guard let units = ExactBookkeepingAmount.parse(amount.trimmingCharacters(in: .whitespaces)) else { return nil }
        func priced(_ each: String, _ kind: String?, _ currency: String) -> (Decimal, String)? {
            guard let each = ExactBookkeepingAmount.parse(each) else { return nil }
            return (kind == "total" ? (units < 0 ? -each : each) : units * each, currency)
        }
        if let costSpec, !costSpec.isEmpty {
            let pattern = /\{\s*([0-9.]+)\s+([A-Z][A-Z0-9._-]*)\s*(?:,[^{}]*)?\}/
            guard let match = costSpec.wholeMatch(of: pattern) else { return nil }
            return priced(String(match.1), nil, String(match.2))
        }
        if let costAmount, let costCurrency { return priced(costAmount, costKind, costCurrency) }
        if let priceAmount, let priceCurrency { return priced(priceAmount, priceKind, priceCurrency) }
        return (units, currency.trimmingCharacters(in: .whitespaces))
    }
}

enum ManualEntryPostings {
    enum Balance: Equatable {
        case balanced
        /// One posting has no amount and takes what is left, per currency.
        case automatic(index: Int, amounts: [String: Decimal])
        case off([String: Decimal])
        /// Not decided here; saving checks it.
        case unknown
    }

    static func balance(_ postings: [EditableTransactionPosting]) -> Balance {
        let empty = postings.indices.filter { postings[$0].amount.trimmingCharacters(in: .whitespaces).isEmpty }
        guard postings.count >= 2, empty.count <= 1 else { return .unknown }
        var sums: [String: Decimal] = [:]
        for index in postings.indices where !empty.contains(index) {
            guard let weight = postings[index].weight else { return .unknown }
            sums[weight.currency, default: 0] += weight.amount
        }
        let left = sums.filter { abs($0.value) >= Decimal(string: "0.005")! }.mapValues { -$0 }
        if let index = empty.first { return .automatic(index: index, amounts: left) }
        return left.isEmpty ? .balanced : .off(left)
    }

    /// For each new posting, the index of the original posting it continues:
    /// the same account first, then the one original left over when exactly
    /// one new posting is unmatched (a changed category or funding account).
    static func matchedIndices(newAccounts: [String], originalAccounts: [String]) -> [Int?] {
        var used = Set<Int>()
        var matches: [Int?] = newAccounts.map { account -> Int? in
            guard let index = originalAccounts.indices.first(where: { !used.contains($0) && originalAccounts[$0] == account }) else {
                return nil
            }
            used.insert(index)
            return index
        }
        let unmatched = matches.indices.filter { matches[$0] == nil }
        let unused = originalAccounts.indices.filter { !used.contains($0) }
        if unmatched.count == 1, unused.count == 1 { matches[unmatched[0]] = unused[0] }
        return matches
    }

    /// 再记一笔 copies the exact amounts and cost/price of the source entry, and
    /// falls back to its two-decimal projection only when there is no entry.
    /// Posting flags mark the original's review state and are not copied.
    static func duplicate(of transaction: LedgerTransaction) -> [EditableTransactionPosting] {
        guard let entry = transaction.editableEntry, !entry.postings.isEmpty else { return projected(transaction) }
        return entry.postings.map {
            var posting = EditableTransactionPosting($0)
            posting.flag = nil
            return posting
        }
    }

    static func projected(_ transaction: LedgerTransaction) -> [EditableTransactionPosting] {
        transaction.postings.map {
            EditableTransactionPosting(
                account: $0.account,
                amount: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double($0.amount) / 100),
                currency: $0.currency ?? "CNY")
        }
    }
}

// MARK: - Draft

/// One amount from an account to another. The side with the category (the
/// destination, for a transfer) can be split over several accounts; the last
/// of them takes what the others leave, so a split always balances.
struct ManualEntryDraft: Equatable, Sendable {
    struct Item: Identifiable, Equatable, Sendable {
        let id: UUID
        var account: String
        /// Not read for the last item, which takes the remainder.
        var keypad: ManualEntryKeypad

        init(id: UUID = UUID(), account: String = "", keypad: ManualEntryKeypad = .init()) {
            self.id = id
            self.account = account
            self.keypad = keypad
        }
    }

    enum Problem: Error, Equatable {
        case amount, category, funding, sameAccount
        case itemAccount(Int), itemAmount(Int), remainder
    }

    var kind = ManualEntryKind.expense
    var total = ManualEntryKeypad()
    var currency = "CNY"
    /// What pays an expense or receives income.
    var funding = ""
    var expense = ""
    var income = ""
    var source = ""
    var target = ""
    /// Empty, or at least two.
    private(set) var items: [Item] = []
    /// Where the posting of the undivided side was in the loaded entry, so
    /// saving keeps the order. nil puts it last.
    private var wholeSideIndex: Int?

    init() {}

    var isSplit: Bool { !items.isEmpty }

    /// The account on the side that can be split.
    var dividedAccount: String {
        get {
            switch kind {
            case .expense: expense
            case .income: income
            case .transfer: target
            }
        }
        set {
            switch kind {
            case .expense: expense = newValue
            case .income: income = newValue
            case .transfer: target = newValue
            }
        }
    }

    /// The account on the other side.
    var wholeAccount: String {
        get { kind == .transfer ? source : funding }
        set { if kind == .transfer { source = newValue } else { funding = newValue } }
    }

    mutating func select(_ kind: ManualEntryKind) {
        guard kind != self.kind else { return }
        items = []
        self.kind = kind
    }

    /// Picks one side of a transfer. Picking the other side's account swaps them.
    mutating func pick(_ account: String, dividedSide: Bool) {
        let previous = dividedSide ? dividedAccount : wholeAccount
        if kind == .transfer, !isSplit, account == (dividedSide ? source : target) {
            if dividedSide { source = previous } else { target = previous }
        }
        if dividedSide { dividedAccount = account } else { wholeAccount = account }
    }

    // MARK: Splitting

    func amount(ofItem index: Int) -> Decimal {
        guard index == items.count - 1 else { return items[index].keypad.value }
        return total.value - items.dropLast().reduce(0) { $0 + $1.keypad.value }
    }

    mutating func split() {
        guard !isSplit else { return }
        items = [Item(account: dividedAccount), Item()]
    }

    /// Adds an item ahead of the last, which goes on taking the remainder.
    /// Returns its index.
    mutating func addItem() -> Int {
        items.insert(Item(), at: items.count - 1)
        return items.count - 2
    }

    /// Removing one of two leaves an ordinary entry to the other's account.
    mutating func removeItem(_ index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
        if items.count == 1 {
            if !items[0].account.isEmpty { dividedAccount = items[0].account }
            items = []
        }
    }

    mutating func merge() {
        if let account = items.first?.account, !account.isEmpty { dividedAccount = account }
        items = []
    }

    mutating func setAccount(_ account: String, ofItem index: Int) {
        guard items.indices.contains(index) else { return }
        items[index].account = account
    }

    mutating func editItem(_ index: Int, _ edit: (inout ManualEntryKeypad) -> Void) {
        guard items.indices.contains(index) else { return }
        edit(&items[index].keypad)
    }

    // MARK: Postings

    /// Why the draft cannot be saved yet.
    var problem: Problem? {
        guard total.value > 0 else { return .amount }
        if wholeAccount.isEmpty { return .funding }
        guard isSplit else {
            if dividedAccount.isEmpty { return kind == .transfer ? .funding : .category }
            return wholeAccount == dividedAccount ? .sameAccount : nil
        }
        for index in items.indices {
            if items[index].account.isEmpty { return .itemAccount(index) }
            if items[index].account == wholeAccount { return .sameAccount }
            if amount(ofItem: index) <= 0 { return index == items.count - 1 ? .remainder : .itemAmount(index) }
        }
        return nil
    }

    var postings: [EditableTransactionPosting] {
        func posting(_ account: String, _ amount: Decimal) -> EditableTransactionPosting {
            EditableTransactionPosting(account: account, amount: amount == 0 ? "" : ExactBookkeepingAmount.text(amount),
                                       currency: currency)
        }
        let sign: Decimal = kind == .income ? -1 : 1
        var result = isSplit
            ? items.indices.map { posting(items[$0].account, sign * amount(ofItem: $0)) }
            : [posting(dividedAccount, sign * total.value)]
        result.insert(posting(wholeAccount, -sign * total.value), at: min(wholeSideIndex ?? result.count, result.count))
        return result
    }

    /// Loads postings this page can save back unchanged, else nil: amounts of
    /// two decimals in one currency, no cost or price, one posting against the
    /// others, and the direction its accounts imply (a refund has the other).
    init?(postings: [EditableTransactionPosting]) {
        guard postings.count >= 2, !postings.contains(where: \.hasCostOrPrice) else { return nil }
        let currencies = Set(postings.map { $0.currency.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        guard currencies.count <= 1 else { return nil }

        var amounts: [Decimal?] = []
        for posting in postings {
            let text = posting.amount.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { amounts.append(nil); continue }
            guard let amount = ExactBookkeepingAmount.parse(text) else { return nil }
            var scaled = amount * 100
            var whole = Decimal()
            NSDecimalRound(&whole, &scaled, 0, .plain)
            guard whole == scaled else { return nil }
            amounts.append(amount)
        }
        // An elided amount balances the other posting; in a longer entry it
        // stays elided, which only the posting view can keep.
        if postings.count == 2 {
            if amounts[0] == nil { amounts[0] = amounts[1].map { -$0 } }
            if amounts[1] == nil { amounts[1] = amounts[0].map { -$0 } }
        }
        let known = amounts.compactMap { $0 }
        guard known.count == postings.count || known.isEmpty, known.reduce(0, +) == 0 else { return nil }

        func has(_ index: Int, _ prefix: String) -> Bool { postings[index].account.hasPrefix(prefix) }
        let all = Array(postings.indices)
        let whole: Int
        if known.isEmpty || known.allSatisfy({ $0 == 0 }) {
            guard postings.count == 2 else { return nil }
            whole = all.first { !has($0, "Expenses:") && !has($0, "Income:") } ?? 1
            kind = has(1 - whole, "Expenses:") ? .expense : has(1 - whole, "Income:") ? .income : .transfer
        } else if postings.count == 2 {
            if let index = all.first(where: { has($0, "Expenses:") }) {
                guard known[index] > 0 else { return nil }
                (kind, whole) = (.expense, 1 - index)
            } else if let index = all.first(where: { has($0, "Income:") }) {
                guard known[index] < 0 else { return nil }
                (kind, whole) = (.income, 1 - index)
            } else {
                (kind, whole) = (.transfer, known[0] < 0 ? 0 : 1)
            }
        } else {
            guard !known.contains(0) else { return nil }
            let negative = all.filter { known[$0] < 0 }
            let positive = all.filter { known[$0] > 0 }
            guard let alone = negative.count == 1 ? negative.first : positive.count == 1 ? positive.first : nil,
                  !has(alone, "Expenses:"), !has(alone, "Income:") else { return nil }
            let others = all.filter { $0 != alone }
            whole = alone
            if negative.count == 1 {
                guard !others.contains(where: { has($0, "Income:") }) else { return nil }
                kind = others.contains { has($0, "Expenses:") } ? .expense : .transfer
            } else {
                guard others.allSatisfy({ has($0, "Income:") }) else { return nil }
                kind = .income
            }
        }

        wholeSideIndex = whole
        currency = currencies.first ?? "CNY"
        wholeAccount = postings[whole].account
        let others = all.filter { $0 != whole }
        dividedAccount = postings[others[0]].account
        if !known.isEmpty { total = ManualEntryKeypad(value: known[whole]) }
        if others.count > 1 {
            items = others.map { Item(account: postings[$0].account, keypad: ManualEntryKeypad(value: known[$0])) }
        }
    }
}

// MARK: - Details

/// What both views edit beside the postings.
struct ManualEntryDetails: Equatable, Sendable {
    struct Field: Identifiable, Equatable, Sendable {
        let id: UUID
        var key: String
        var text: String
        /// The value read from the ledger, kept when the text is not changed
        /// so a number or a truth value does not become text.
        private let original: LedgerMetadataValue?

        init(id: UUID = UUID(), key: String = "", value: LedgerMetadataValue? = nil) {
            self.id = id
            self.key = key
            self.original = value
            text = value.map(Self.text) ?? ""
        }

        var value: LedgerMetadataValue {
            if let original, Self.text(original) == text { return original }
            return .string(text)
        }

        private static func text(_ value: LedgerMetadataValue) -> String {
            switch value {
            case .null: ""
            case let .string(text): text
            case let .number(number): number.formatted(.number.grouping(.never).precision(.fractionLength(0...10))
                .locale(Locale(identifier: "en_US_POSIX")))
            case let .bool(flag): flag ? "TRUE" : "FALSE"
            }
        }
    }

    var date = Date()
    var payee = ""
    var narration = ""
    var tags: [String] = []
    var metadata: [Field] = []

    static func fields(_ metadata: [String: LedgerMetadataValue]) -> [Field] {
        metadata.sorted { $0.key < $1.key }.map { Field(key: $0.key, value: $0.value) }
    }

    /// The first key Beancount would refuse, or one used twice.
    var invalidMetadataKey: String? {
        var seen = Set<String>()
        return metadata.first {
            $0.key.range(of: "^[a-z][a-zA-Z0-9_-]*$", options: .regularExpression) == nil || !seen.insert($0.key).inserted
        }?.key
    }

    var metadataValues: [String: LedgerMetadataValue] {
        Dictionary(metadata.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
    }
}

// MARK: - History

/// What past entries say about the next one: which accounts are used most, and
/// how each merchant was recorded last.
struct ManualEntryHistory: Equatable, Sendable {
    struct Merchant: Identifiable, Equatable, Sendable {
        let payee: String
        let kind: ManualEntryKind
        /// The category and funding account of its latest entry.
        var category: String
        var funding: String
        var date: String
        var count: Int

        var id: String { kind.rawValue + payee }
    }

    /// Entries each account is in, of all those read and of the last 90 days.
    private(set) var uses: [String: Int] = [:]
    private(set) var recentUses: [String: Int] = [:]
    private(set) var merchants: [Merchant] = []
    /// Most used first.
    private(set) var tags: [String] = []

    init(_ transactions: [LedgerTransaction] = [], now: Date = .now) {
        let since = Self.day(now.addingTimeInterval(-90 * 86_400))
        var found: [String: Merchant] = [:]
        var tagUses: [String: Int] = [:]
        for transaction in transactions {
            for account in Set(transaction.postings.map(\.account)) {
                uses[account, default: 0] += 1
                if transaction.date >= since { recentUses[account, default: 0] += 1 }
            }
            for tag in transaction.tags ?? [] { tagUses[tag, default: 0] += 1 }
            let payee = transaction.payee.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !payee.isEmpty, transaction.postings.count == 2 else { continue }
            let first = transaction.postings[0], second = transaction.postings[1]
            guard let (kind, category, funding) = Self.route(first, second) ?? Self.route(second, first) else { continue }
            var merchant = Merchant(payee: payee, kind: kind, category: category, funding: funding,
                                    date: transaction.date, count: 1)
            if let known = found[merchant.id] {
                if known.date >= merchant.date { merchant = known }
                merchant.count = known.count + 1
            }
            found[merchant.id] = merchant
        }
        merchants = found.values.sorted { ($1.count, $1.date, $0.payee) < ($0.count, $0.date, $1.payee) }
        tags = tagUses.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    }

    private static func route(_ category: LedgerPosting, _ funding: LedgerPosting) -> (ManualEntryKind, String, String)? {
        guard !funding.account.hasPrefix("Expenses:"), !funding.account.hasPrefix("Income:") else { return nil }
        if category.account.hasPrefix("Expenses:"), category.amount > 0 { return (.expense, category.account, funding.account) }
        if category.account.hasPrefix("Income:"), category.amount < 0 { return (.income, category.account, funding.account) }
        return nil
    }

    private static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// `accounts`, the most used lately first, then the most used before; the
    /// rest keep their order.
    func ranked(_ accounts: [LedgerAccount]) -> [LedgerAccount] { ranked(accounts, path: \.account) }

    func ranked<Choice>(_ choices: [Choice], path: (Choice) -> String) -> [Choice] {
        choices.enumerated().map { offset, choice in
            let path = path(choice)
            return (choice, recentUses[path] ?? 0, uses[path] ?? 0, offset)
        }
        .sorted { ($1.1, $1.2, $0.3) < ($0.1, $0.2, $1.3) }
        .map(\.0)
    }

    /// Merchants for what is typed so far: names that start with it, then
    /// names that contain it, each most used first.
    func merchants(matching text: String, kind: ManualEntryKind, limit: Int) -> [Merchant] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ofKind = merchants.filter { $0.kind == kind }
        guard !text.isEmpty else { return Array(ofKind.prefix(limit)) }
        let starting = ofKind.filter { $0.payee.lowercased().hasPrefix(text) }
        let containing = ofKind.filter { !$0.payee.lowercased().hasPrefix(text) && $0.payee.lowercased().contains(text) }
        return Array((starting + containing).prefix(limit))
    }
}

// MARK: - Defaults

enum ManualEntryDefaults {
    /// The currency a blank entry starts in. `commodities` is sorted, so its
    /// first entry is often a ticker like AAPL; prefer the ledger's valuation
    /// currency, then a common fiat code the ledger declares, then CNY.
    static func currency(valuation: String?, commodities: [String]) -> String {
        LedgerShortcutEntryBuilder.defaultCurrency(valuation: valuation, commodities: commodities)
    }

    static func currencySymbol(_ code: String) -> String {
        switch code {
        case "CNY", "RMB", "JPY": "¥"
        case "USD": "$"
        case "EUR": "€"
        case "GBP": "£"
        case "HKD": "HK$"
        default: code
        }
    }

    /// The funding account a blank entry starts with. It is always one of the
    /// ledger's own accounts, preferring a payment account; a ledger without
    /// any gets an empty value, which saving reports instead of writing it.
    static func funding(_ accounts: [String]) -> String {
        accounts.first { $0.contains("Wechat") || $0.contains("Alipay") || $0.contains("Bank") } ?? accounts.first ?? ""
    }

    /// Another of the ledger's accounts to transfer to, or empty.
    static func transferTarget(_ accounts: [String], source: String) -> String {
        accounts.first { $0 != source } ?? ""
    }
}

/// The account the last expense or income was paid from or into, so the next
/// entry starts there instead of on a guessed asset account.
enum ManualEntryFundingMemory {
    private static let key = "ledger.fastEntry.lastFundingAccount"

    static func load(validAccounts: Set<String>, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key).flatMap { validAccounts.contains($0) ? $0 : nil }
    }

    static func save(_ account: String, defaults: UserDefaults = .standard) {
        guard !account.isEmpty else { return }
        defaults.set(account, forKey: key)
    }

    /// The stored account unchecked; Shortcuts validates it against its ledger.
    static func rawValue(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key)
    }
}

/// Remembers the last transfer route so new transfers start from the accounts
/// the user actually moves money between instead of the first asset account.
enum ManualEntryTransferMemory {
    private static let sourceKey = "ledger.fastEntry.lastTransferSource"
    private static let targetKey = "ledger.fastEntry.lastTransferTarget"

    static func load(validAccounts: Set<String>, defaults: UserDefaults = .standard) -> (source: String?, target: String?) {
        let source = defaults.string(forKey: sourceKey).flatMap { validAccounts.contains($0) ? $0 : nil }
        var target = defaults.string(forKey: targetKey).flatMap { validAccounts.contains($0) ? $0 : nil }
        if target == source { target = nil }
        return (source, target)
    }

    static func save(source: String, target: String, defaults: UserDefaults = .standard) {
        guard !source.isEmpty, !target.isEmpty, source != target else { return }
        defaults.set(source, forKey: sourceKey)
        defaults.set(target, forKey: targetKey)
    }
}
