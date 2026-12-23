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
    @FocusState private var searching: Bool

    private var family: Family { chosenFamily ?? LedgerAccountChoices.family(selecting: selection, in: accounts) }
    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let known = Dictionary((session.ledger?.accounts ?? []).map { ($0.account, $0) }, uniquingKeysWith: { first, _ in first })
        let families = LedgerAccountChoices.families(accounts)
        VStack(spacing: 0) {
            VStack(spacing: LedgerSpace.medium) {
                searchField
                if families.count > 1, !hasQuery {
                    LedgerCardSegments(options: families, selection: Binding(get: { family }, set: { chosenFamily = $0 }),
                                       title: Self.title, identifier: { "account-choice-family-\($0.rawValue)" })
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.vertical, LedgerSpace.small)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if hasQuery { results(known) } else { browse(known) }
                    }
                    .padding(.horizontal, LedgerSpace.page)
                    .padding(.bottom, LedgerSpace.section)
                }
                .scrollDismissesKeyboard(.immediately)
                .onAppear {
                    history = ManualEntryHistoryCache.current(session)
                    // A choice already in 常用 is on screen as the page opens.
                    if !selection.isEmpty, !frequent.contains(where: { $0.account == selection }) {
                        proxy.scrollTo(selection, anchor: .center)
                    }
                }
            }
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

    private var searchField: some View {
        HStack(spacing: LedgerSpace.small) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(BalancedPalette.meta)
                .accessibilityHidden(true)
            TextField(family == .account ? "搜索账户名称或路径" : "搜索分类名称或路径", text: $query)
                .balancedFont(size: LedgerType.body)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searching)
                .accessibilityIdentifier("account-choice-search")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(BalancedPalette.edge)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, query.isEmpty ? 14 : 0)
        .frame(minHeight: 44)
        .background(LedgerCardPalette.well, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
    }

    // MARK: Pages

    private var frequent: [LedgerAccountChoice] {
        LedgerAccountChoices.frequent(accounts.filter { $0.active && Family($0.account) == family },
                                      history: history, limit: family.kind == nil ? 5 : 8)
    }

    @ViewBuilder
    private func browse(_ known: [String: LedgerAccount]) -> some View {
        let shown = accounts.filter { Family($0.account) == family }
        let open = shown.filter(\.active)
        let closed = shown.filter { !$0.active }
        if shown.isEmpty {
            empty(String(localized: "暂无可选项"), detail: String(localized: "点击右上角 + 新建。"))
        } else if let kind = family.kind {
            if !frequent.isEmpty {
                LedgerCardLabel(text: String(localized: "常用"))
                CategoryGridCard {
                    ForEach(frequent) { tile(category($0, known), kind: kind, frequent: true) }
                }
            }
            ForEach(LedgerCategoryList.groups(open.map { category($0, known) }, kind: kind)) { group in
                LedgerCardLabel(text: group.title)
                CategoryGridCard {
                    ForEach(history.ranked(group.rows), id: \.account) { tile($0, kind: kind) }
                }
            }
        } else {
            if !frequent.isEmpty {
                LedgerCardLabel(text: String(localized: "常用"))
                rows(frequent, known, showsPath: false, frequent: true)
            }
            ForEach(LedgerAccountChoices.groups(history.ranked(open, path: \.account))) { group in
                LedgerCardLabel(text: AccountGroupSymbol.title(for: group.id))
                rows(group.choices, known, showsPath: false)
            }
        }
        if !closed.isEmpty {
            LedgerCardLabel(text: String(localized: "已停用"))
            rows(closed, known, showsPath: false).opacity(0.6)
        }
    }

    @ViewBuilder
    private func results(_ known: [String: LedgerAccount]) -> some View {
        let found = LedgerAccountChoices.matching(query, in: accounts)
        if found.isEmpty {
            empty(String(localized: "没有匹配的结果"), detail: String(localized: "换个名称或路径试试，也可以点右上角 + 新建。"))
        } else {
            rows(found, known, showsPath: true).padding(.top, LedgerSpace.medium)
        }
    }

    private func empty(_ title: String, detail: String) -> some View {
        BalancedEmptyState(glyph: "magnifyingglass", title: title, detail: detail).frame(maxWidth: .infinity)
    }

    // MARK: Choices

    /// The ledger's own account, for its symbol, under the name the caller gave.
    private func category(_ choice: LedgerAccountChoice, _ known: [String: LedgerAccount]) -> LedgerAccount {
        LedgerAccount(account: choice.account, openDate: "", closeDate: nil, currency: "", alias: nil, label: choice.title,
                      group: choice.group, active: choice.active, metadata: known[choice.account]?.metadata)
    }

    private func tile(_ account: LedgerAccount, kind: CategoryKind, frequent: Bool = false) -> some View {
        let selected = account.account == selection
        return Button { pick(account.account) } label: {
            CategoryTile(systemImage: outlineGlyph(LedgerCategoryList.icon(for: account, kind: kind)), title: account.label,
                         style: selected ? .selected : .plain)
        }
        .buttonStyle(CategoryTilePressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(Self.identifier(account.account, frequent: frequent))
        .id(frequent ? "frequent-" + account.account : account.account)
    }

    private func rows(_ choices: [LedgerAccountChoice], _ known: [String: LedgerAccount], showsPath: Bool,
                      frequent: Bool = false) -> some View {
        LedgerCard {
            LazyVStack(spacing: 0) {
                ForEach(choices) { choice in
                    row(choice, known, showsPath: showsPath, frequent: frequent)
                        .overlay(alignment: .top) {
                            if choice.id != choices.first?.id {
                                BalancedPalette.rule.frame(height: 0.5).padding(.leading, 64)
                            }
                        }
                }
            }
        }
    }

    private func row(_ choice: LedgerAccountChoice, _ known: [String: LedgerAccount], showsPath: Bool,
                     frequent: Bool) -> some View {
        let selected = choice.account == selection
        return Button { pick(choice.account) } label: {
            HStack(spacing: LedgerSpace.medium) {
                CategoryIconCircle(systemImage: symbol(choice, known), style: selected ? .selected : .plain, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.title).balancedFont(size: LedgerType.body, weight: selected ? .semibold : .medium)
                        .foregroundStyle(BalancedPalette.ink)
                        .lineLimit(2)
                    if showsPath {
                        Text(choice.account).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                            .lineLimit(2)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let balance = balance(choice.account) {
                    Text(balance).balancedFont(size: LedgerType.body).monospacedDigit()
                        .foregroundStyle(BalancedPalette.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(BalancedPalette.ink)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, LedgerSpace.card)
            .padding(.vertical, 10)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(Self.identifier(choice.account, frequent: frequent))
        .id(frequent ? "frequent-" + choice.account : choice.account)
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
