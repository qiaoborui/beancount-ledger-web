import Foundation

/// One top-level subject of the 分类管理 page and the categories under it.
struct LedgerCategoryGroup: Identifiable, Equatable, Sendable {
    /// The subject's first path segment under 支出 / 收入, such as `Food`.
    let section: String
    let rows: [LedgerAccount]

    var id: String { section }
}

/// What the 分类管理 page lists: the ledger's `Expenses:` or `Income:`
/// accounts, filtered by a search, grouped by their first-level subject, with
/// the symbol and heading each group and row borrows from the presets.
enum LedgerCategoryList {
    static let fallbackIcon = "tag"

    /// The accounts of `kind` that match `query` by label, path or alias.
    static func accounts(_ accounts: [LedgerAccount], kind: CategoryKind, query: String) -> [LedgerAccount] {
        let prefix = kind.rawValue + ":"
        let ofKind = accounts.filter { $0.account.hasPrefix(prefix) }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return ofKind }
        return ofKind.filter {
            $0.label.localizedCaseInsensitiveContains(query)
                || $0.account.localizedCaseInsensitiveContains(query)
                || ($0.alias?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    /// `accounts` grouped by first-level subject, groups and rows in path order.
    static func groups(_ accounts: [LedgerAccount], kind: CategoryKind) -> [LedgerCategoryGroup] {
        let prefix = kind.rawValue + ":"
        var grouped: [String: [LedgerAccount]] = [:]
        for account in accounts {
            let top = String(account.account.dropFirst(prefix.count).split(separator: ":").first ?? "Other")
            grouped[top, default: []].append(account)
        }
        return grouped.keys.sorted().map { key in
            LedgerCategoryGroup(section: key, rows: grouped[key, default: []].sorted { $0.account < $1.account })
        }
    }

    private static func preset(_ section: String, kind: CategoryKind) -> CategorySectionPreset? {
        CategoryPresets.sections(for: kind).first { $0.code == section }
    }

    /// The preset's name for a subject the presets know (餐饮美食), else the path segment.
    static func title(forSection section: String, kind: CategoryKind) -> String {
        preset(section, kind: kind)?.name ?? section
    }

    /// The symbol of a category: its preset item's, else its subject's, else a tag.
    static func icon(forAccount account: String, kind: CategoryKind) -> String {
        let parts = account.dropFirst(kind.rawValue.count + 1).split(separator: ":").map(String.init)
        guard let section = parts.first, let preset = preset(section, kind: kind) else { return fallbackIcon }
        if parts.count > 1, let item = preset.items.first(where: { $0.code == parts[1] }) { return item.icon }
        return preset.icon
    }
}
