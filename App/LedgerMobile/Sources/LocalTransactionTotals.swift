import Foundation

/// The engine's totals for a date range. It compares names byte by byte while
/// Swift compares characters, so the answer is used only when both agree on
/// every name in it.
struct LocalTransactionTotals: Decodable {
    struct Day: Decodable {
        let date: String
        let count: Int, signedExpense: Int, income: Int, expense: Int
        let transfer: Bool
    }
    struct Category: Decodable {
        let kind: String
        let account: String?, from: String?, to: String?
        let count: Int, total: Int

        var key: TransactionCategoryKey? {
            switch kind {
            case "multiple": .multiple
            case "category": account.map { .category($0) }
            case "transfer": .transfer(from: from, to: to)
            case "equity": .equity
            case "uncategorized": .uncategorized
            default: nil
            }
        }
    }
    let revision: String
    let complete: Bool
    let sensitiveUnlocked: Bool
    let fullRangeCount: Int
    let accounts: [String]?, tags: [String]?
    let expense: Int, income: Int, transfer: Int
    let days: [Day]?
    let categories: [Category]?

    func result(filter: LedgerTransactionFilter) -> LocalTransactionScan.Result? {
        guard complete, sensitiveUnlocked, !revision.isEmpty, let accounts, let tags, let days, let categories,
              (accounts + tags + filter.tags).allSatisfy(Self.comparesByByte),
              accounts.allSatisfy(Self.hasPlainRoot),
              filter.account.map({ prefix in
                  Self.comparesByByte(prefix) && accounts.allSatisfy { Self.agreesOnPrefix($0, prefix + ":") }
              }) ?? true else { return nil }
        var found: [LocalTransactionScan.Category] = []
        for category in categories {
            guard let key = category.key else { return nil }
            found.append(.init(key: key, matchedCount: category.count, total: category.total))
        }
        return LocalTransactionScan.Result(
            revision: revision, fullRangeCount: fullRangeCount, matchedCount: days.reduce(0) { $0 + $1.count },
            visibleTransactions: [], visibleAccountedBytes: 0, stateAccountedBytes: 0,
            availableAccounts: accounts.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            availableTags: tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            days: days.map {
                .init(date: $0.date, matchedCount: $0.count, signedExpense: $0.signedExpense,
                      incomeTotal: $0.income, expenseTotal: $0.expense, hasTransfer: $0.transfer)
            },
            kindCounts: .init(all: expense + income + transfer, expense: expense, income: income, transfer: transfer),
            categories: found.sorted { $0.total > $1.total })
    }

    /// Two such strings are equal in Swift only if their bytes are.
    static func comparesByByte(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 < 0x80 } || text.utf8.elementsEqual(text.precomposedStringWithCanonicalMapping.utf8)
    }

    static func agreesOnPrefix(_ text: String, _ prefix: String) -> Bool {
        text.hasPrefix(prefix) == text.utf8.starts(with: prefix.utf8)
    }

    private static func hasPlainRoot(_ account: String) -> Bool {
        ["Expenses:", "Income:", "Assets:", "Liabilities:", "Equity:"].allSatisfy { agreesOnPrefix(account, $0) }
    }
}

/// The engine's totals for every tag.
struct LocalEventTagTotals: Decodable {
    struct Tag: Decodable {
        let tag: String
        let count: Int, expense: Int, income: Int
        let currency: String, start: String, end: String
        let amounts: [EventTagAmount]
        let days: [EventTagDay]
    }
    let revision: String
    let complete: Bool
    let sensitiveUnlocked: Bool
    let tags: [Tag]?

    func summaries() throws -> [EventTagSummary]? {
        guard complete, sensitiveUnlocked, !revision.isEmpty, let tags,
              tags.allSatisfy({ tag in
                  LocalTransactionTotals.comparesByByte(tag.tag)
                      && tag.amounts.allSatisfy { $0.currency.utf8.allSatisfy { $0 < 0x80 } }
              }) else { return nil }
        return LocalEventTagSummaryScan.sorted(try tags.map {
            try LocalEventTagSummaryScan.summary(tag: $0.tag, count: $0.count, expense: $0.expense, income: $0.income,
                currency: $0.currency, start: $0.start, end: $0.end, amounts: $0.amounts, days: $0.days)
        })
    }
}
