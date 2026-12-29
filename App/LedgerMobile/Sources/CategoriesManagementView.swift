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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedKind: CategoryKind = .expense
    @State private var panel: Panel?
    @State private var searchText: String = ""
    @State private var showsClosed = false

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        LedgerUICardFormPage(identifier: "categories-list", margin: 20, top: 6, bottom: 32, parts: parts)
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
        .onChange(of: panel?.id) { _, id in if id != nil { LedgerUI.endEditing() } }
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
        session.askAgentAfterDismissal(question)
    }

    // MARK: Pieces

    private var parts: [LedgerUICardPart] {
        let matching = LedgerCategoryList.accounts(session.ledger?.accounts ?? [], kind: selectedKind, query: searchText)
        let closed = matching.filter { !$0.active }
        var parts: [LedgerUICardPart] = [
            .content(id: "search", LedgerUISearchBox(id: "category-search", placeholder: String(localized: "搜索分类名称或路径"), text: searchText,
                                                     change: LedgerUIFormAction { searchText = $0 })),
            .content(id: "kind", LedgerUISegmentsBar.kinds($selectedKind, identifier: "category-kind-"), gap: 12),
        ]
        if !isSearching, session.agentIsTab, !session.isReadOnlyLedger {
            parts.append(.content(id: "pilot", LedgerUIPilotCard(
                id: "category-ask-pilot", title: String(localized: "让 Pilot 帮你改分类"), detail: String(localized: "合并、移动、拆分，说一句就行"),
                tap: LedgerUIFormAction { panel = .pilot(nil) }), gap: 16))
        }
        guard !matching.isEmpty else { return parts + emptyParts }
        for group in LedgerCategoryList.groups(matching.filter(\.active), kind: selectedKind) {
            var tiles = group.rows.map { tile($0) }
            if !isSearching, !session.isReadOnlyLedger { tiles.append(addTile(group)) }
            parts.append(.label(group.title, trailing: "\(group.rows.count)", identifier: "category-group-\(group.section)"))
            parts.append(.content(id: "grid-\(group.section)", LedgerUITileGrid(tiles: tiles, large: dynamicTypeSize.isAccessibilitySize)))
        }
        return closed.isEmpty ? parts : parts + closedParts(closed)
    }

    private func tile(_ account: LedgerAccount) -> LedgerUITile {
        LedgerUITile(id: "category-row-\(account.account)", symbol: LedgerCategoryList.icon(for: account, kind: selectedKind), title: account.label,
                     dimmed: !account.active, hint: String(localized: "编辑名称和图标"), tap: LedgerUIFormAction { panel = .edit(account) })
    }

    private func addTile(_ group: LedgerCategoryGroup) -> LedgerUITile {
        LedgerUITile(id: "category-add-in-\(group.section)", symbol: "plus", title: String(localized: "添加"), style: .outline,
                     spoken: String(localized: "在\(group.title)中新建分类"), tap: LedgerUIFormAction {
                         panel = .add(LedgerCategoryList.newCategorySection(for: group, kind: selectedKind))
                     })
    }

    /// Closed categories stay out of the grids, folded at the page's end; a
    /// search opens them, so it never finds something it does not show.
    private func closedParts(_ closed: [LedgerAccount]) -> [LedgerUICardPart] {
        let open = showsClosed || isSearching
        let fold = LedgerUIFold(id: "category-closed-toggle", title: String(localized: "已停用"), count: closed.count, open: open, folds: !isSearching,
                                tap: LedgerUIFormAction { showsClosed.toggle() })
        guard open else { return [.content(id: "closed", fold, gap: 14)] }
        return [.content(id: "closed", fold, gap: 14),
                .content(id: "closed-grid", LedgerUITileGrid(tiles: closed.map { tile($0) }, large: dynamicTypeSize.isAccessibilitySize))]
    }

    private var emptyParts: [LedgerUICardPart] {
        let note = LedgerUIEmptyNote(symbol: "tag.slash", title: String(localized: "暂无分类"),
                                     detail: isSearching ? String(localized: "未找到匹配的分类。") : String(localized: "点击右上角 + 添加新分类。"))
        guard !isSearching, !session.isReadOnlyLedger else { return [.content(id: "empty", note)] }
        return [.content(id: "empty", note), .capsule(id: "category-empty-add", title: String(localized: "新建分类"), tap: LedgerUIFormAction { panel = .add(nil) })]
    }
}

extension LedgerUISegmentsBar {
    /// 支出 / 收入.
    static func kinds(_ kind: Binding<CategoryKind>, identifier: String) -> LedgerUISegmentsBar {
        let kinds = CategoryKind.allCases
        return LedgerUISegmentsBar(titles: kinds.map(\.title), identifiers: kinds.map { identifier + $0.rawValue },
                                   chosen: kinds.firstIndex(of: kind.wrappedValue) ?? 0,
                                   choose: LedgerUIFormAction { kind.wrappedValue = kinds[$0] })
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
