import SwiftUI

/// 分类管理: the ledger's expense or income categories as grids of symbols, one
/// card per subject. A tap on a category edits it, a card's 添加 opens a new
/// one there, and Pilot takes the changes that move transactions.
struct CategoriesManagementView: View {
    /// The one sheet over the page. Changing it swaps the sheet, so the editor
    /// can hand a category to Pilot's.
    enum Panel: Identifiable {
        case add(CategorySectionPreset?)
        case edit(LedgerAccount)
        case pilot(LedgerAccount?)

        var id: String {
            switch self {
            case let .add(section): "add-\(section?.id ?? "")"
            case let .edit(account): "edit-\(account.account)"
            case let .pilot(account): "pilot-\(account?.account ?? "")"
            }
        }
    }

    @EnvironmentObject private var session: LedgerSession
    @State private var selectedKind: CategoryKind = .expense
    @State private var panel: Panel?
    @State private var searchText: String = ""
    @State private var showsClosed = false
    @FocusState private var searchFocused: Bool

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let matching = LedgerCategoryList.accounts(session.ledger?.accounts ?? [], kind: selectedKind, query: searchText)
        let groups = LedgerCategoryList.groups(matching.filter(\.active), kind: selectedKind)
        let closed = matching.filter { !$0.active }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                searchField
                    .padding(.top, 6)
                LedgerCardSegments(options: CategoryKind.allCases, selection: $selectedKind, title: \.title,
                                   identifier: { "category-kind-\($0.rawValue)" })
                    .padding(.top, 12)
                if !isSearching, session.agentIsTab, !session.isReadOnlyLedger {
                    pilotCard.padding(.top, 16)
                }

                if matching.isEmpty {
                    emptyState
                } else {
                    ForEach(groups) { group in
                        LedgerCardLabel(text: group.title, trailing: "\(group.rows.count)")
                        CategoryGridCard {
                            ForEach(group.rows, id: \.account) { account in tile(account) }
                            if !isSearching, !session.isReadOnlyLedger { addTile(group) }
                        }
                    }
                    if !closed.isEmpty { closedSection(closed) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("categories-list")
        .terminalPageChrome(String(localized: "分类管理"), isRoot: false, actions: AnyView(
            Button { panel = .add(nil) } label: {
                Image(systemName: "plus").font(.system(size: 16)).frame(width: 44, height: 44)
                    .foregroundStyle(BalancedPalette.ink)
            }
            .disabled(session.isReadOnlyLedger)
            .accessibilityLabel("新建分类")
            .accessibilityIdentifier("category-add")
        ))
        // A field still focused under the sheet takes the keyboard back when it
        // closes, and would carry it to Pilot's page.
        .onChange(of: panel?.id) { _, id in if id != nil { searchFocused = false } }
        .sheet(item: $panel) { panel in
            sheet(panel).ledgerPrivacyProtectedSheet()
        }
    }

    @ViewBuilder private func sheet(_ panel: Panel) -> some View {
        switch panel {
        case let .add(section):
            AddCategoryView(initialKind: selectedKind, initialSection: section)
        case let .edit(account):
            CategoryEditorView(account: account, kind: selectedKind,
                               onAskPilot: session.agentIsTab ? { self.panel = .pilot(account) } : nil)
        case let .pilot(account):
            CategoryPilotSheet(account: account, kind: selectedKind, onSend: askPilot)
        }
    }

    /// Pilot's page comes forward once the sheet is gone.
    private func askPilot(_ question: String) {
        panel = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            session.askAgent(question)
        }
    }

    // MARK: Pieces

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(BalancedPalette.meta)
                .accessibilityHidden(true)
            TextField("搜索分类名称或路径", text: $searchText)
                .balancedFont(size: LedgerType.body)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($searchFocused)
                .accessibilityIdentifier("category-search")
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(BalancedPalette.edge)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, searchText.isEmpty ? 14 : 0)
        .frame(minHeight: 44)
        .background(LedgerCardPalette.well, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
    }

    private var pilotCard: some View {
        Button { panel = .pilot(nil) } label: {
            HStack(spacing: 14) {
                LedgerMascotView(size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("让 Pilot 帮你改分类").balancedFont(size: LedgerType.body, weight: .semibold)
                        .foregroundStyle(BalancedPalette.ink)
                    Text("合并、移动、拆分，说一句就行").balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.meta)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                LedgerCardChevron()
            }
            .padding(.horizontal, LedgerSpace.card)
            .padding(.vertical, 14)
            .ledgerCardSurface(cornerRadius: LedgerRound.card)
            .contentShape(Rectangle())
        }
        .buttonStyle(LedgerCardPressStyle(cornerRadius: LedgerRound.card))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("category-ask-pilot")
    }

    private func tile(_ account: LedgerAccount) -> some View {
        Button { panel = .edit(account) } label: {
            CategoryTile(systemImage: LedgerCategoryList.icon(for: account, kind: selectedKind), title: account.label)
        }
        .buttonStyle(CategoryTilePressStyle())
        .accessibilityHint("编辑名称和图标")
        .accessibilityIdentifier("category-row-\(account.account)")
    }

    private func addTile(_ group: LedgerCategoryGroup) -> some View {
        Button { panel = .add(LedgerCategoryList.newCategorySection(for: group, kind: selectedKind)) } label: {
            CategoryTile(systemImage: "plus", title: String(localized: "添加"), style: .outline)
        }
        .buttonStyle(CategoryTilePressStyle())
        .accessibilityLabel("在\(group.title)中新建分类")
        .accessibilityIdentifier("category-add-in-\(group.section)")
    }

    /// Closed categories stay out of the grids, folded at the page's end; a
    /// search opens them, so it never finds something it does not show.
    @ViewBuilder private func closedSection(_ closed: [LedgerAccount]) -> some View {
        let open = showsClosed || isSearching
        Button { withAnimation(.easeOut(duration: 0.2)) { showsClosed.toggle() } } label: {
            HStack(spacing: 6) {
                Text("已停用").balancedFont(size: LedgerType.note)
                Text(verbatim: "\(closed.count)").balancedFont(size: LedgerType.note).monospacedDigit()
                Spacer(minLength: 8)
                if !isSearching {
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(BalancedPalette.meta)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isSearching)
        .padding(.top, 14)
        .accessibilityValue(open ? Text("已展开") : Text("已收起"))
        .accessibilityIdentifier("category-closed-toggle")
        if open {
            CategoryGridCard {
                ForEach(closed, id: \.account) { account in tile(account).opacity(0.5) }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            BalancedEmptyState(
                glyph: "tag.slash",
                title: String(localized: "暂无分类"),
                detail: isSearching ? String(localized: "未找到匹配的分类。") : String(localized: "点击右上角 + 添加新分类。"))
            if !isSearching, !session.isReadOnlyLedger {
                Button { panel = .add(nil) } label: { CategoryCapsuleLabel(text: String(localized: "新建分类")) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("category-empty-add")
            }
        }
        .padding(.bottom, 24)
    }
}

// MARK: - Shared pieces

/// A card holding a grid of category tiles; a list of rows at accessibility
/// text sizes, where a name has no room under a symbol.
struct CategoryGridCard<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder var content: Content

    var body: some View {
        LedgerCard(padding: 12) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 4) { content }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 4, alignment: .top)],
                          alignment: .leading, spacing: 8) { content }
            }
        }
    }
}

/// A category as its symbol in a round well over its name.
struct CategoryTile: View {
    enum Style { case plain, selected, outline }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let systemImage: String
    let title: String
    var style = Style.plain

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 14) {
                    CategoryIconCircle(systemImage: systemImage, style: style)
                    Text(title).balancedFont(size: LedgerType.body).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(spacing: 7) {
                    CategoryIconCircle(systemImage: systemImage, style: style)
                    Text(title)
                        .balancedFont(size: LedgerType.note, weight: style == .selected ? .semibold : .regular)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.9)
                }
            }
        }
        .foregroundStyle(style == .outline ? BalancedPalette.meta : BalancedPalette.ink)
        .frame(maxWidth: .infinity, minHeight: 44)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

struct CategoryIconCircle: View {
    let systemImage: String
    var style = CategoryTile.Style.plain
    var size: CGFloat = 50

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.38, weight: .regular))
            .foregroundStyle(style == .selected ? BalancedPalette.onFill : style == .outline ? BalancedPalette.meta : BalancedPalette.ink)
            .frame(width: size, height: size)
            .background {
                switch style {
                case .plain: Circle().fill(LedgerCardPalette.well)
                case .selected: Circle().fill(BalancedPalette.fill)
                case .outline: Circle().strokeBorder(BalancedPalette.edge, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .accessibilityHidden(true)
    }
}

/// A tile sinks a little under the finger; the grid draws no row fill.
struct CategoryTilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The page's primary action, a filled capsule.
struct CategoryCapsuleLabel: View {
    let text: String
    var wide = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(text).balancedFont(size: LedgerType.body, weight: .semibold)
            .foregroundStyle(isEnabled ? BalancedPalette.onFill : BalancedPalette.meta)
            .padding(.horizontal, 20)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: wide ? 50 : 44)
            .background(isEnabled ? BalancedPalette.fill : LedgerCardPalette.well, in: Capsule())
            .contentShape(Capsule())
    }
}
