import SwiftUI

/// Picks one category or account. Categories are the 分类管理 page's round
/// tiles, accounts are rows with their balances; a search lists both with
/// their paths. 常用 leads both, and each group lists its most used first.
struct LedgerAccountPicker: View {
    private typealias Family = LedgerAccountChoices.Family

    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    /// Draws a close button, for a picker that is a sheet of its own.
    var closes = false
    let title: String
    let accounts: [LedgerAccountChoice]
    @Binding var selection: String

    /// Read once as the page opens, so nothing moves under the finger.
    @State private var history = ManualEntryHistory()
    @State private var query = ""
    @State private var chosenFamily: Family?
    @State private var showingAddAccount = false
    @State private var showingAddCategory = false
    /// Where the page opens, found as it does: a pick moves nothing.
    @State private var opens: LedgerUIFormPlace?
    @State private var opened = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Without the hidden accounts, except one already chosen.
    private var offered: [LedgerAccountChoice] {
        LedgerAccountChoices.offered(accounts, ledger: session.ledger?.accounts ?? [], selecting: selection)
    }

    private var family: Family { chosenFamily ?? LedgerAccountChoices.family(selecting: selection, in: accounts) }
    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let known = Dictionary((session.ledger?.accounts ?? []).map { ($0.account, $0) }, uniquingKeysWith: { first, _ in first })
        let families = LedgerAccountChoices.families(offered)
        VStack(spacing: 0) {
            VStack(spacing: LedgerSpace.medium) {
                LedgerUIFormContentHost(content: LedgerUISearchBox(
                    id: "account-choice-search",
                    placeholder: family == .account ? String(localized: "搜索账户名称或路径") : String(localized: "搜索分类名称或路径"),
                    text: query, submit: .search, change: LedgerUIFormAction { query = $0 }))
                if families.count > 1, !hasQuery {
                    LedgerUIFormContentHost(content: LedgerUISegmentsBar(
                        titles: families.map(Self.title), identifiers: families.map { "account-choice-family-\($0.rawValue)" },
                        chosen: families.firstIndex(of: family) ?? 0, choose: LedgerUIFormAction { chosenFamily = families[$0] }))
                        // Another set of pages has other segments.
                        .id(families)
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.vertical, LedgerSpace.small)
            LedgerUIFormPage(style: .picker, sections: [
                LedgerUIFormSection(id: "choices", items: hasQuery ? results(known) : browse(known)),
            ], opens: opens)
        }
        .onAppear {
            guard !opened else { return }
            opened = true
            history = ManualEntryHistoryCache.current(session)
            opens = place(known)
        }
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BalancedPalette.page)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if closes {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("关闭")
                        .accessibilityIdentifier("account-choice-close")
                }
            }
            if !session.isReadOnlyLedger {
                ToolbarItem(placement: .topBarTrailing) { addMenu }
            }
        }
        // For the next opening, when no page has read it yet.
        .task { if !ManualEntryHistoryCache.holds(session) { _ = await ManualEntryHistoryCache.reload(session) } }
        .sheet(isPresented: $showingAddAccount) { AddAccountView().ledgerPrivacyProtectedSheet() }
        .sheet(isPresented: $showingAddCategory) {
            AddCategoryView(initialKind: family.kind ?? .expense).ledgerPrivacyProtectedSheet()
        }
    }

    private static func title(_ family: Family) -> String {
        switch family {
        case .expense: String(localized: "支出")
        case .income: String(localized: "收入")
        case .account: String(localized: "账户")
        }
    }

    // MARK: Bars

    private var addMenu: some View {
        Menu {
            Button { showingAddCategory = true } label: {
                Label(family == .income ? "新建收入分类" : "新建支出分类", systemImage: "tag")
            }
            Button { showingAddAccount = true } label: { Label("新建账户", systemImage: "building.columns") }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("新建账户或分类")
    }

    // MARK: Pages

    private var frequent: [LedgerAccountChoice] {
        LedgerAccountChoices.frequent(offered.filter { $0.active && Family($0.account) == family },
                                      history: history, limit: family.kind == nil ? 5 : 8)
    }

    private func browse(_ known: [String: LedgerAccount]) -> [LedgerUIFormItem] {
        let shown = offered.filter { Family($0.account) == family }
        let open = shown.filter(\.active)
        let closed = shown.filter { !$0.active }
        let frequent = self.frequent
        var items: [LedgerUIFormItem] = []
        if shown.isEmpty {
            items.append(empty(String(localized: "暂无可选项"), detail: String(localized: "点击右上角 + 新建。")))
        } else if let kind = family.kind {
            if !frequent.isEmpty {
                items.append(label("frequent", String(localized: "常用")))
                items.append(grid("frequent", frequent.map { tile(category($0, known), kind: kind, frequent: true) }))
            }
            for group in LedgerCategoryList.groups(open.map { category($0, known) }, kind: kind) {
                items.append(label("group-" + group.id, group.title))
                items.append(grid("group-" + group.id, history.ranked(group.rows).map { tile($0, kind: kind) }))
            }
        } else {
            if !frequent.isEmpty {
                items.append(label("frequent", String(localized: "常用")))
                items += rows(frequent, known, frequent: true)
            }
            for group in LedgerAccountChoices.groups(history.ranked(open, path: \.account)) {
                items.append(label("group-" + group.id, AccountGroupSymbol.title(for: group.id)))
                items += rows(group.choices, known)
            }
        }
        if !closed.isEmpty {
            items.append(label("closed", String(localized: "已停用")))
            items += rows(closed, known, dimmed: true)
        }
        return items
    }

    private func results(_ known: [String: LedgerAccount]) -> [LedgerUIFormItem] {
        let found = LedgerAccountChoices.matching(query, in: offered)
        guard !found.isEmpty else {
            return [empty(String(localized: "没有匹配的结果"), detail: String(localized: "换个名称或路径试试，也可以点右上角 + 新建。"))]
        }
        return rows(found, known, showsPath: true, over: LedgerSpace.medium)
    }

    /// The current choice, unless it is in 常用: that is on screen as the page opens.
    private func place(_ known: [String: LedgerAccount]) -> LedgerUIFormPlace? {
        guard !selection.isEmpty, !frequent.contains(where: { $0.account == selection }),
              let choice = offered.first(where: { $0.account == selection }) else { return nil }
        guard choice.active, let kind = family.kind else { return LedgerUIFormPlace(item: selection) }
        let open = offered.filter { $0.active && Family($0.account) == family }.map { category($0, known) }
        let group = LedgerCategoryList.groups(open, kind: kind).first { $0.rows.contains { $0.account == selection } }
        return group.map { LedgerUIFormPlace(item: "grid-group-\($0.id)", view: Self.identifier(selection, frequent: false)) }
    }

    private func empty(_ title: String, detail: String) -> LedgerUIFormItem {
        .content(id: "empty", LedgerUIEmptyNote(symbol: "magnifyingglass", title: title, detail: detail, side: LedgerSpace.page))
    }

    private func label(_ id: String, _ text: String) -> LedgerUIFormItem { .content(id: "label-" + id, LedgerUIPickerLabel(text: text)) }

    private func grid(_ id: String, _ tiles: [LedgerUITile]) -> LedgerUIFormItem {
        .content(id: "grid-" + id, LedgerUITileGrid(tiles: tiles, large: dynamicTypeSize.isAccessibilitySize, side: LedgerSpace.page))
    }

    // MARK: Choices

    /// The ledger's own account, for its symbol, under the name the caller gave.
    private func category(_ choice: LedgerAccountChoice, _ known: [String: LedgerAccount]) -> LedgerAccount {
        LedgerAccount(account: choice.account, openDate: "", closeDate: nil, currency: "", alias: nil, label: choice.title,
                      group: choice.group, active: choice.active, metadata: known[choice.account]?.metadata)
    }

    private func tile(_ account: LedgerAccount, kind: CategoryKind, frequent: Bool = false) -> LedgerUITile {
        LedgerUITile(id: Self.identifier(account.account, frequent: frequent),
                     symbol: outlineGlyph(LedgerCategoryList.icon(for: account, kind: kind)), title: account.label,
                     style: account.account == selection ? .selected : .plain, tap: LedgerUIFormAction { pick(account.account) })
    }

    private func rows(_ choices: [LedgerAccountChoice], _ known: [String: LedgerAccount], showsPath: Bool = false,
                      frequent: Bool = false, dimmed: Bool = false, over: CGFloat = 0) -> [LedgerUIFormItem] {
        choices.enumerated().map { index, choice -> LedgerUIFormItem in
            let first = index == 0
            return .content(id: (frequent ? "frequent-" : "") + choice.account, LedgerUIPickerRow(
                id: Self.identifier(choice.account, frequent: frequent), symbol: symbol(choice, known), title: choice.title,
                path: showsPath ? choice.account : nil, balance: balance(choice.account), selected: choice.account == selection,
                first: first, last: index == choices.count - 1, dimmed: dimmed, over: first ? over : 0,
                tap: LedgerUIFormAction { pick(choice.account) }))
        }
    }

    private static func identifier(_ account: String, frequent: Bool) -> String {
        (frequent ? "account-choice-frequent-" : "account-choice-") + account
    }

    private func pick(_ account: String) {
        LedgerFeedback.selection()
        selection = account
        dismiss()
    }

    private func symbol(_ choice: LedgerAccountChoice, _ known: [String: LedgerAccount]) -> String {
        guard let kind = Family(choice.account).kind else {
            let symbol = ManualEntryView.symbol(choice.account)
            return symbol == "folder" ? AccountGroupSymbol.symbol(for: choice.group) : symbol
        }
        return outlineGlyph(LedgerCategoryList.icon(for: category(choice, known), kind: kind))
    }

    /// An account's balance in its first currency that is not empty; nothing
    /// for a category, or while amounts are hidden.
    private func balance(_ account: String) -> String? {
        guard session.amountsVisible, Family(account) == .account,
              let row = session.ledger?.accountBalances.first(where: { $0.account == account && $0.amount != 0 })
        else { return nil }
        let amount = MoneyText.format(minorUnits: abs(row.amount), currency: row.currency)
        if account.hasPrefix("Liabilities:"), row.amount < 0 { return String(localized: "欠 \(amount)") }
        return (row.amount < 0 ? "−" : "") + amount
    }
}
