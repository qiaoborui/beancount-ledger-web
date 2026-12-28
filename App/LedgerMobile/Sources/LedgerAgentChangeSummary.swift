import Foundation
#if canImport(LedgerCore)
import LedgerCore
#endif

/// How a category (the Expenses or Income account of a transaction) reads on
/// screen: the same friendly name the transaction list uses, and whether the
/// transaction has no real category yet. Shared by every table or card that
/// lists transactions, so none of them invents its own naming.
struct LedgerCategoryLabel: Equatable, Sendable {
    let text: String
    /// No category chosen, or a placeholder such as Expenses:Unknown.
    let isUncategorized: Bool

    init(account: String?, labels: [String: String] = [:]) {
        let account = account?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if Self.isPlaceholder(account) {
            self.init(text: String(localized: "未分类"), isUncategorized: true)
        } else {
            self.init(text: TransactionCategoryPresentation(key: .category(account), accountLabels: labels).label, isUncategorized: false)
        }
    }

    init(key: TransactionCategoryKey, labels: [String: String] = [:]) {
        switch key {
        case let .category(account):
            self.init(account: account, labels: labels)
        case .uncategorized:
            self.init(account: nil, labels: labels)
        case .multiple, .transfer, .equity:
            self.init(text: TransactionCategoryPresentation(key: key, accountLabels: labels).label, isUncategorized: false)
        }
    }

    private init(text: String, isUncategorized: Bool) {
        self.text = text
        self.isUncategorized = isUncategorized
    }

    /// An empty account, or one the importer left as a stand-in.
    static func isPlaceholder(_ account: String) -> Bool {
        let lowered = account.lowercased()
        return lowered.isEmpty || lowered.contains("unknown") || lowered.contains("uncategorized")
    }
}

/// What a ledger change the assistant wrote did to the transactions, read from
/// the committed files before and after it (never from what the model says), so
/// the card under the answer can tell how many transactions were added, edited
/// or removed, and what category each one went to.
struct LedgerAgentChangeSummary: Codable, Equatable, Sendable {
    enum Change: String, Codable, Sendable { case added, modified, removed }

    /// The part of a transaction the card shows.
    struct Snapshot: Codable, Equatable, Sendable {
        var date: String
        var payee: String
        var narration: String
        var tags: [String]?
        var postings: [LedgerPosting]

        var transaction: LedgerTransaction {
            LedgerTransaction(date: date, payee: payee, narration: narration, tags: tags, postings: postings,
                              source: TransactionSource(file: "", line: 0))
        }
    }

    struct Item: Codable, Equatable, Identifiable, Sendable {
        let id: Int
        let change: Change
        /// The transaction as the ledger holds it now; for a removal, as it was.
        var snapshot: Snapshot
        /// An edited transaction as it was before.
        var previous: Snapshot?
    }

    /// Directives that are not transactions, such as accounts opened.
    struct Directives: Codable, Equatable, Sendable {
        let kind: String
        let added: Int
        let removed: Int
    }

    var added: Int
    var modified: Int
    var removed: Int
    /// The first `maximumItems` changes: edits, then additions, then removals.
    var items: [Item]
    var other: [Directives]
    /// Files that could not be read as ledger text (too large, say).
    var skippedFiles: Int

    static let maximumItems = 100

    var transactionCount: Int { added + modified + removed }
    var omitted: Int { max(0, transactionCount - items.count) }
    /// Nothing to say: the change touched no transaction and no directive.
    var isEmpty: Bool { transactionCount == 0 && other.isEmpty }

    func items(_ change: Change) -> [Item] { items.filter { $0.change == change } }

    func count(_ change: Change) -> Int {
        switch change {
        case .added: added
        case .modified: modified
        case .removed: removed
        }
    }

    // MARK: Reading

    /// What one change did, ready to draw.
    struct Row: Equatable, Identifiable, Sendable {
        let id: Int
        let change: Change
        let date: String
        let title: String
        let amount: String
        let isIncome: Bool
        let category: LedgerCategoryLabel
        /// For an edit, what the category and amount were before.
        let was: String?
    }

    func rows(labels: [String: String]) -> [Row] {
        items.map { row($0, labels: labels) }
    }

    func row(_ item: Item, labels: [String: String]) -> Row {
        let transaction = item.snapshot.transaction
        let presentation = TransactionPresentation(transaction: transaction)
        let category = LedgerCategoryLabel(key: TransactionCategoryKey(transaction: transaction), labels: labels)
        return Row(id: item.id, change: item.change, date: item.snapshot.date, title: presentation.title,
                   amount: Self.amount(presentation), isIncome: presentation.kind == .income, category: category,
                   was: item.previous.flatMap { Self.was($0, now: item.snapshot, labels: labels) })
    }

    static func amount(_ presentation: TransactionPresentation) -> String {
        MoneyText.format(minorUnits: presentation.minorUnits, currency: presentation.currency)
    }

    /// What an edit changed, in a few words: the category and the amount, as
    /// they were. nil when neither changed (the date or the text did).
    private static func was(_ previous: Snapshot, now: Snapshot, labels: [String: String]) -> String? {
        let before = previous.transaction, after = now.transaction
        let oldCategory = LedgerCategoryLabel(key: TransactionCategoryKey(transaction: before), labels: labels)
        let newCategory = LedgerCategoryLabel(key: TransactionCategoryKey(transaction: after), labels: labels)
        let oldPresentation = TransactionPresentation(transaction: before)
        let newPresentation = TransactionPresentation(transaction: after)
        var parts: [String] = []
        if oldCategory != newCategory { parts.append(oldCategory.text) }
        if oldPresentation.minorUnits != newPresentation.minorUnits || oldPresentation.currency != newPresentation.currency {
            parts.append(amount(oldPresentation))
        }
        if parts.isEmpty, previous.date != now.date { parts.append(previous.date) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The changes of one kind that share a category.
    struct Group: Equatable, Sendable {
        let change: Change
        let category: LedgerCategoryLabel
        var rows: [Row]

        /// Who they were with, each name once: 麦当劳 ×2、星巴克. Past `limit`
        /// names it ends in 等; the full list is a tap away.
        func payees(limit: Int = 8) -> String {
            var counts: [String: Int] = [:]
            var names: [String] = []
            for row in rows {
                if counts[row.title] == nil { names.append(row.title) }
                counts[row.title, default: 0] += 1
            }
            let shown = names.prefix(limit).map { name in
                let count = counts[name] ?? 1
                return count > 1 ? "\(name) ×\(count)" : name
            }.joined(separator: String(localized: "、"))
            return names.count > limit ? String(localized: "\(shown) 等") : shown
        }
    }

    /// The listed changes by kind and category, for checking where each one
    /// went: uncategorized first, as those need the person, then the largest.
    func groups(labels: [String: String]) -> [Group] {
        var groups: [Group] = []
        for row in rows(labels: labels) {
            if let index = groups.firstIndex(where: { $0.change == row.change && $0.category == row.category }) {
                groups[index].rows.append(row)
            } else {
                groups.append(Group(change: row.change, category: row.category, rows: [row]))
            }
        }
        return groups.enumerated().sorted {
            let (a, b) = ($0.element, $1.element)
            if a.category.isUncategorized != b.category.isUncategorized { return a.category.isUncategorized }
            return a.rows.count == b.rows.count ? $0.offset < $1.offset : a.rows.count > b.rows.count
        }.map(\.element)
    }

    /// The changed transactions of one kind, counted per category, most first:
    /// 餐饮 3、交通 2. Uncategorized ones are counted last and always named.
    func categoryCounts(_ change: Change, labels: [String: String]) -> [(label: LedgerCategoryLabel, count: Int)] {
        var counts: [String: (label: LedgerCategoryLabel, count: Int)] = [:]
        var order: [String] = []
        for item in items(change) {
            let label = row(item, labels: labels).category
            if counts[label.text] == nil { order.append(label.text) }
            counts[label.text, default: (label, 0)].count += 1
        }
        let ranked = order.enumerated().compactMap { index, key in counts[key].map { (index, $0) } }
        return ranked.sorted {
            if $0.1.label.isUncategorized != $1.1.label.isUncategorized { return !$0.1.label.isUncategorized }
            return $0.1.count == $1.1.count ? $0.0 < $1.0 : $0.1.count > $1.1.count
        }.map(\.1)
    }

    /// 餐饮 3、交通 2 for one kind of change; empty when there is none.
    func breakdown(_ change: Change, labels: [String: String]) -> String {
        categoryCounts(change, labels: labels)
            .map { "\($0.label.text) \($0.count)" }
            .joined(separator: String(localized: "、"))
    }

    /// 新增 5 笔 · 修改 1 笔 · 删除 2 笔: only the kinds that happened.
    var headline: String {
        var parts: [String] = []
        if added > 0 { parts.append(String(localized: "新增 \(added) 笔")) }
        if modified > 0 { parts.append(String(localized: "修改 \(modified) 笔")) }
        if removed > 0 { parts.append(String(localized: "删除 \(removed) 笔")) }
        return parts.joined(separator: " · ")
    }

    /// 开户 2 个、价格 1 条: the directives besides transactions.
    var otherText: String? {
        let parts = other.compactMap { directives -> String? in
            let name = Self.directiveName(directives.kind)
            var pieces: [String] = []
            if directives.added > 0 { pieces.append("+\(directives.added)") }
            if directives.removed > 0 { pieces.append("−\(directives.removed)") }
            return pieces.isEmpty ? nil : name + " " + pieces.joined(separator: " ")
        }
        return parts.isEmpty ? nil : parts.joined(separator: String(localized: "、"))
    }

    static func directiveName(_ kind: String) -> String {
        switch kind {
        case "open": String(localized: "开户")
        case "close": String(localized: "关户")
        case "price": String(localized: "价格")
        case "balance": String(localized: "余额断言")
        case "commodity": String(localized: "币种")
        case "note": String(localized: "备注")
        case "document": String(localized: "附件")
        default: String(localized: "其他条目")
        }
    }

    /// The spoken form of the whole summary.
    func accessibilitySummary(labels: [String: String]) -> String {
        var parts = [headline]
        for change in [Change.added, .modified, .removed] where count(change) > 0 {
            let text = breakdown(change, labels: labels)
            if !text.isEmpty { parts.append(text) }
        }
        if let otherText { parts.append(otherText) }
        return parts.filter { !$0.isEmpty }.joined(separator: "，")
    }
}

// MARK: - From the Go parser

extension LedgerAgentChangeSummary {
    /// One changed file's text before and after; nil is "not there".
    struct FileText: Sendable {
        let path: String
        let before: String?
        let after: String?
    }

    /// Ledger text files only: attachments and other binaries have nothing to
    /// parse.
    static func readsAsLedgerText(_ path: String) -> Bool {
        let lowered = path.lowercased()
        return lowered.hasSuffix(".bean") || lowered.hasSuffix(".beancount")
    }

    /// Asks the embedded parser what the files' change did. nil when this build
    /// has no parser or the answer is not usable; the card then falls back to
    /// the file count.
    static func summarize(_ files: [FileText]) -> LedgerAgentChangeSummary? {
        let relevant = files.filter { readsAsLedgerText($0.path) }
        guard !relevant.isEmpty else { return LedgerAgentChangeSummary.empty }
        #if canImport(LedgerCore)
        struct File: Encodable { let path: String; let before: String?; let after: String? }
        struct Request: Encodable { let version = 1; let files: [File] }
        let request = Request(files: relevant.map { File(path: $0.path, before: $0.before, after: $0.after) })
        guard let data = try? JSONEncoder().encode(request) else { return nil }
        return decode(Data(MobilecoreChangeSummaryJSON(String(decoding: data, as: UTF8.self)).utf8))
        #else
        return nil
        #endif
    }

    static let empty = LedgerAgentChangeSummary(added: 0, modified: 0, removed: 0, items: [], other: [], skippedFiles: 0)

    /// Reads `ChangeSummaryJSON`'s answer. nil for an error answer.
    static func decode(_ data: Data) -> LedgerAgentChangeSummary? {
        struct Posting: Decodable { let account: String; let amount: Int; let currency: String? }
        struct Transaction: Decodable {
            let date: String
            let payee: String
            let narration: String
            let tags: [String]?
            let postings: [Posting]

            var snapshot: Snapshot {
                Snapshot(date: date, payee: payee, narration: narration, tags: tags,
                         postings: postings.map { LedgerPosting(account: $0.account, amount: $0.amount, currency: $0.currency) })
            }
        }
        struct Edit: Decodable { let before: Transaction; let after: Transaction }
        struct Result: Decodable {
            let added: [Transaction]
            let removed: [Transaction]
            let modified: [Edit]
            let other: [Directives]
            let skipped: [String]
        }
        struct Response: Decodable { let ok: Bool; let result: Result? }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), response.ok, let result = response.result else { return nil }
        // Edits first: they are what the person most needs to look at.
        var items: [Item] = []
        for edit in result.modified { items.append(Item(id: items.count, change: .modified, snapshot: edit.after.snapshot, previous: edit.before.snapshot)) }
        for transaction in result.added { items.append(Item(id: items.count, change: .added, snapshot: transaction.snapshot, previous: nil)) }
        for transaction in result.removed { items.append(Item(id: items.count, change: .removed, snapshot: transaction.snapshot, previous: nil)) }
        return LedgerAgentChangeSummary(added: result.added.count, modified: result.modified.count, removed: result.removed.count,
                                        items: Array(items.prefix(maximumItems)), other: result.other, skippedFiles: result.skipped.count)
    }
}
