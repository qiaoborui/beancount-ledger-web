import Foundation

/// One row of 流水's wide-screen table (an iPad or a Mac window wide enough
/// for columns): the transaction's own fields, flattened once so sorting,
/// copying and drawing read the same values.
struct TransactionTableRow: Identifiable, Equatable {
    let id: LedgerTransaction.ID
    /// Position in the list's own order (newest day first, the window's order
    /// within a day). Breaks ties, so a sort never shuffles equal rows.
    let sequence: Int
    let date: String
    /// The payee, or the narration when there is none (`TransactionPresentation.title`).
    let payee: String
    /// The narration when the payee column already shows the payee.
    let note: String
    /// Money flow by posting sign: what paid → what received.
    let accounts: String
    let category: String
    let tags: [String]
    let kind: TransactionKind
    let isRefund: Bool
    /// Expense negative, income positive, a transfer its unsigned size.
    let signedMinorUnits: Int
    let currency: String
    let transaction: LedgerTransaction

    var tagText: String { tags.map { "#" + $0 }.joined(separator: " ") }

    init(transaction: LedgerTransaction, sequence: Int, accountLabels: [String: String]) {
        let presentation = TransactionPresentation(transaction: transaction)
        id = transaction.id
        self.sequence = sequence
        date = transaction.date
        payee = presentation.title
        note = transaction.payee.isEmpty ? "" : transaction.narration
        kind = presentation.kind
        isRefund = presentation.isRefund
        currency = presentation.currency
        switch presentation.kind {
        case .expense: signedMinorUnits = -abs(presentation.minorUnits)
        case .income: signedMinorUnits = abs(presentation.minorUnits)
        case .transfer: signedMinorUnits = abs(presentation.minorUnits)
        }
        category = presentation.kind == .transfer
            ? String(localized: "转账")
            : TransactionCategoryPresentation(transaction: transaction, accountLabels: accountLabels).label
        tags = transaction.tags ?? []
        accounts = Self.flow(transaction.postings, accountLabels: accountLabels)
        self.transaction = transaction
    }

    static func accountName(_ account: String, accountLabels: [String: String]) -> String {
        let label = accountLabels[account]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !label.isEmpty, label != account { return label }
        return account.split(separator: ":").last.map(String.init) ?? account
    }

    /// The sign of each posting decides the direction, never the order the
    /// postings were written in (as the detail page's money flow does).
    static func flow(_ postings: [LedgerPosting], accountLabels: [String: String]) -> String {
        func names(_ selected: [LedgerPosting]) -> String {
            var seen: [String] = []
            for posting in selected {
                let name = accountName(posting.account, accountLabels: accountLabels)
                if !seen.contains(name) { seen.append(name) }
            }
            return seen.joined(separator: "、")
        }
        let from = names(postings.filter { $0.amount < 0 })
        let to = names(postings.filter { $0.amount > 0 })
        if from.isEmpty { return to }
        if to.isEmpty { return from }
        return from + " → " + to
    }
}

enum TransactionTableSorting {
    /// The list's order: newest day first, and the given order within a day.
    static func rows(_ transactions: [LedgerTransaction], accountLabels: [String: String]) -> [TransactionTableRow] {
        transactions.enumerated()
            .sorted { lhs, rhs in
                lhs.element.date != rhs.element.date ? lhs.element.date > rhs.element.date : lhs.offset < rhs.offset
            }
            .enumerated()
            .map { TransactionTableRow(transaction: $0.element.element, sequence: $0.offset, accountLabels: accountLabels) }
    }

    /// The table's sort, with the list's order breaking every tie.
    static func sorted(_ rows: [TransactionTableRow],
                       using order: [KeyPathComparator<TransactionTableRow>]) -> [TransactionTableRow] {
        rows.sorted(using: order + [KeyPathComparator(\TransactionTableRow.sequence)])
    }

    /// Rows that begin a day in the given order: the date column prints the
    /// day plainly there and faintly on the rows that repeat it, so a table
    /// sorted by date still reads in days.
    static func dayStarts(_ rows: [TransactionTableRow]) -> Set<TransactionTableRow.ID> {
        var starts: Set<TransactionTableRow.ID> = []
        var previous: String?
        for row in rows {
            if row.date != previous { starts.insert(row.id) }
            previous = row.date
        }
        return starts
    }
}

/// ⌘C on the table: tab-separated text with a header row, which Numbers and
/// Excel paste as cells. Amounts are plain decimals with a minus for
/// spending, so the pasted column sums; hidden amounts stay hidden.
enum TransactionTableTSV {
    static var header: [String] {
        [String(localized: "日期"), String(localized: "收款方"), String(localized: "备注"), String(localized: "账户"),
         String(localized: "分类"), String(localized: "标签"), String(localized: "金额"), String(localized: "币种")]
    }

    static func text(_ rows: [TransactionTableRow], amountsVisible: Bool) -> String {
        var lines = [header.joined(separator: "\t")]
        for row in rows {
            let amount = amountsVisible ? decimal(row.signedMinorUnits) : String(localized: "金额已隐藏")
            lines.append([row.date, row.payee, row.note, row.accounts, row.category, row.tagText, amount, row.currency]
                .map(field).joined(separator: "\t"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// `-1234.50` for -123450 minor units: no grouping, always two places.
    static func decimal(_ minorUnits: Int) -> String {
        let sign = minorUnits < 0 ? "-" : ""
        let magnitude = minorUnits.magnitude
        let fraction = magnitude % 100
        return sign + String(magnitude / 100) + "." + (fraction < 10 ? "0" : "") + String(fraction)
    }

    /// A cell cannot hold the separators: tabs and line breaks become spaces.
    static func field(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
    }
}

/// An edit the table applies to every selected transaction.
enum TransactionBatchEdit: Equatable, Sendable {
    /// Moves the one expense or income account to this one (same side only).
    case category(String)
    case payee(String)
    case removeTags([String])
}

/// What a batch edit does to each transaction, worked out on the exact
/// editable entries the session hydrated. Only `changes` are written, as one
/// revision; the rest are reported back.
struct TransactionBatchPlan: Equatable {
    /// The same bound as a batch tag operation.
    static let maximumCount = TransactionTagSelectionRules.maximumCount

    enum BatchError: LocalizedError, Equatable {
        case tooMany

        var errorDescription: String? {
            switch self {
            case .tooMany: String(localized: "一次最多处理 \(TransactionBatchPlan.maximumCount) 笔交易。")
            }
        }
    }

    enum SkipReason: Equatable, Hashable {
        /// No editable entry (the app cannot rewrite it losslessly).
        case notEditable
        /// No expense or income account to change.
        case transfer
        /// More than one expense or income account.
        case multipleCategories
        /// An expense where an income category was chosen, or the reverse.
        case otherSide
        case unchanged
    }

    struct Change: Equatable {
        let original: LedgerTransaction
        let entry: LedgerTransactionEntry
    }

    struct Skip: Equatable {
        let original: LedgerTransaction
        let reason: SkipReason
    }

    var changes: [Change] = []
    var skipped: [Skip] = []

    func skippedCount(_ reason: SkipReason) -> Int {
        skipped.lazy.filter { $0.reason == reason }.count
    }

    static func make(_ originals: [LedgerTransaction], edit: TransactionBatchEdit) -> TransactionBatchPlan {
        var plan = TransactionBatchPlan()
        for original in originals {
            guard let entry = original.editableEntry else {
                plan.skipped.append(Skip(original: original, reason: .notEditable))
                continue
            }
            switch apply(edit, to: entry) {
            case let .success(next): plan.changes.append(Change(original: original, entry: next))
            case let .failure(reason): plan.skipped.append(Skip(original: original, reason: reason.reason))
            }
        }
        return plan
    }

    /// The preview before hydration, from the rows on screen: which would
    /// change and which would be skipped, by the same rules as `apply`.
    static func preview(_ transactions: [LedgerTransaction], edit: TransactionBatchEdit) -> (changes: Int, skipped: Int) {
        var changes = 0
        for transaction in transactions {
            let reason = outcome(edit, accounts: transaction.postings.map(\.account),
                                 payee: transaction.payee, tags: transaction.tags ?? [])
            if reason == nil { changes += 1 }
        }
        return (changes, transactions.count - changes)
    }

    struct Failure: Error, Equatable { let reason: SkipReason }

    static func apply(_ edit: TransactionBatchEdit, to entry: LedgerTransactionEntry) -> Result<LedgerTransactionEntry, Failure> {
        if let reason = outcome(edit, accounts: entry.postings.map(\.account), payee: entry.payee, tags: entry.tags) {
            return .failure(Failure(reason: reason))
        }
        switch edit {
        case let .category(target):
            let postings = entry.postings.map { posting in
                guard isCategory(posting.account) else { return posting }
                return LedgerTransactionEntryPosting(
                    account: target, flag: posting.flag, amount: posting.amount, currency: posting.currency,
                    costKind: posting.costKind, costAmount: posting.costAmount, costCurrency: posting.costCurrency,
                    costSpec: posting.costSpec, priceKind: posting.priceKind, priceAmount: posting.priceAmount,
                    priceCurrency: posting.priceCurrency)
            }
            return .success(entry.replacing(payee: entry.payee, tags: entry.tags, postings: postings))
        case let .payee(payee):
            return .success(entry.replacing(payee: normalizedPayee(payee), tags: entry.tags, postings: entry.postings))
        case let .removeTags(tags):
            let removed = Set(LedgerTagRules.normalized(tags))
            return .success(entry.replacing(payee: entry.payee, tags: entry.tags.filter { !removed.contains($0) },
                                            postings: entry.postings))
        }
    }

    /// nil when the edit changes this transaction, else why it is skipped.
    static func outcome(_ edit: TransactionBatchEdit, accounts: [String], payee: String, tags: [String]) -> SkipReason? {
        switch edit {
        case let .category(target):
            var categories: [String] = []
            for account in accounts where isCategory(account) && !categories.contains(account) {
                categories.append(account)
            }
            guard let current = categories.first else { return .transfer }
            guard categories.count == 1 else { return .multipleCategories }
            guard side(current) == side(target) else { return .otherSide }
            return current == target ? .unchanged : nil
        case let .payee(newPayee):
            return normalizedPayee(newPayee) == payee ? .unchanged : nil
        case let .removeTags(removed):
            let set = Set(LedgerTagRules.normalized(removed))
            return tags.contains(where: set.contains) ? nil : .unchanged
        }
    }

    static func isCategory(_ account: String) -> Bool {
        account.hasPrefix("Expenses:") || account.hasPrefix("Income:")
    }

    /// A target a category edit accepts: an expense or income account below the root.
    static func isValidCategoryTarget(_ account: String) -> Bool {
        isCategory(account) && account.split(separator: ":").count >= 2
    }

    private static func side(_ account: String) -> Substring {
        account.split(separator: ":").first ?? ""
    }

    static func normalizedPayee(_ payee: String) -> String {
        payee.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension LedgerTransactionEntry {
    /// The same entry with a new payee, tags and postings; date, flag,
    /// narration, metadata and links stay as they were.
    func replacing(payee: String, tags: [String], postings: [LedgerTransactionEntryPosting]) -> LedgerTransactionEntry {
        LedgerTransactionEntry(date: date, flag: flag, payee: payee, narration: narration, metadata: metadata,
                               tags: tags, links: links, postings: postings)
    }
}
