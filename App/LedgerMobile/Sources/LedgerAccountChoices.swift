import Foundation

struct LedgerAccountChoice: Identifiable, Equatable {
    let account: String
    let label: String
    let group: String
    let active: Bool

    var id: String { account }

    /// The name shown: an alias may carry more after a "/".
    var title: String {
        let first = label.split(separator: "/").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return first.isEmpty ? account.split(separator: ":").last.map(String.init) ?? account : first
    }
}

/// How the account picker divides what it offers: one page each for spending
/// and income categories and for accounts, the accounts under their groups.
enum LedgerAccountChoices {
    enum Family: String, CaseIterable, Hashable {
        case expense, income, account

        init(_ path: String) {
            self = path.hasPrefix("Expenses:") ? .expense : path.hasPrefix("Income:") ? .income : .account
        }

        var kind: CategoryKind? {
            switch self {
            case .expense: .expense
            case .income: .income
            case .account: nil
            }
        }
    }

    struct Group: Identifiable, Equatable {
        let id: String
        let choices: [LedgerAccountChoice]
    }

    /// What a picker lists: a hidden account only while it is the one chosen.
    static func offered(_ choices: [LedgerAccountChoice], ledger: [LedgerAccount], selecting selection: String) -> [LedgerAccountChoice] {
        let hidden = Set(ledger.filter(\.isHidden).map(\.account)).subtracting([selection])
        return hidden.isEmpty ? choices : choices.filter { !hidden.contains($0.account) }
    }

    static func families(_ choices: [LedgerAccountChoice]) -> [Family] {
        let present = Set(choices.map { Family($0.account) })
        return Family.allCases.filter(present.contains)
    }

    /// The page to open on: the current choice's, else the first there is.
    static func family(selecting selection: String, in choices: [LedgerAccountChoice]) -> Family {
        choices.contains { $0.account == selection } ? Family(selection) : families(choices).first ?? .account
    }

    static func matching(_ query: String, in choices: [LedgerAccountChoice]) -> [LedgerAccountChoice] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return choices }
        return choices.filter {
            $0.label.localizedCaseInsensitiveContains(query) || $0.account.localizedCaseInsensitiveContains(query)
        }
    }

    private static let order = ["cash", "credit", "liability", "wealth", "receivable", "asset", "equity"]

    /// What 常用 leads the page with: the choices used at all, most used
    /// first; none while everything there is fits on a screen anyway.
    static func frequent(_ choices: [LedgerAccountChoice], history: ManualEntryHistory, limit: Int) -> [LedgerAccountChoice] {
        guard choices.count > limit else { return [] }
        let used = choices.filter { history.uses[$0.account] != nil }
        return Array(history.ranked(used, path: \.account).prefix(limit))
    }

    /// Open accounts by group, what is paid with daily first; a group the app has no name for comes last.
    static func groups(_ choices: [LedgerAccountChoice]) -> [Group] {
        let grouped = Dictionary(grouping: choices) { order.contains($0.group) ? $0.group : "other" }
        return (order + ["other"]).compactMap { id in grouped[id].map { Group(id: id, choices: $0) } }
    }
}
