import SwiftUI

/// 分类管理: the ledger's expense or income categories on rounded cards, one
/// card per first-level subject, the way 更多 and Pilot 设置 set their rows.
struct CategoriesManagementView: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var selectedKind: CategoryKind = .expense
    @State private var showingAddCategory: Bool = false
    @State private var searchText: String = ""

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var matchingAccounts: [LedgerAccount] {
        LedgerCategoryList.accounts(session.ledger?.accounts ?? [], kind: selectedKind, query: searchText)
    }

    var body: some View {
        let matching = matchingAccounts
        let groups = LedgerCategoryList.groups(matching, kind: selectedKind)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                searchField
                    .padding(.top, 6)
                LedgerCard(padding: 12) {
                    LedgerCardSegments(options: CategoryKind.allCases, selection: $selectedKind, title: \.title,
                                       identifier: { "category-kind-\($0.rawValue)" })
                }
                .padding(.top, 12)

                if groups.isEmpty {
                    emptyState
                } else {
                    // Rows have no swipe or tap action; do not promise one here.
                    Text(isSearching
                        ? "找到 \(matching.count) 个匹配的\(selectedKind.title)。"
                        : "共 \(matching.count) 个\(selectedKind.title)，按一级科目分组。")
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.meta)
                        .padding(.horizontal, 6)
                        .padding(.top, 14)
                        .accessibilityIdentifier("category-summary")
                    ForEach(groups) { group in
                        LedgerCardLabel(text: LedgerCategoryList.title(forSection: group.section, kind: selectedKind),
                                        trailing: "\(group.rows.count)")
                        LedgerCard {
                            ForEach(group.rows, id: \.account) { account in row(account) }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("categories-list")
        .terminalPageChrome(String(localized: "分类管理"), isRoot: false, actions: AnyView(
            Button { showingAddCategory = true } label: {
                Image(systemName: "plus").font(.system(size: 16)).frame(width: 44, height: 44)
                    .foregroundStyle(BalancedPalette.ink)
            }
            .disabled(session.isReadOnlyLedger)
            .accessibilityLabel("新建分类")
            .accessibilityIdentifier("category-add")
        ))
        .sheet(isPresented: $showingAddCategory) {
            AddCategoryView(initialKind: selectedKind)
                .ledgerPrivacyProtectedSheet()
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(BalancedPalette.meta)
                .accessibilityHidden(true)
            TextField("搜索分类名称或路径", text: $searchText)
                .balancedFont(size: LedgerType.body)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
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

    /// A category: its symbol, name, and path; a closed one is dimmed and tagged.
    private func row(_ account: LedgerAccount) -> some View {
        // No chevron: the row has no destination to open.
        LedgerCardRow(systemImage: LedgerCategoryList.icon(forAccount: account.account, kind: selectedKind),
                      title: account.label, detail: account.account, dimmed: !account.active) {
            if !account.active { LedgerStatusPill(text: String(localized: "已停用")) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("category-row-\(account.account)")
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            BalancedEmptyState(
                glyph: "tag.slash",
                title: String(localized: "暂无分类"),
                detail: isSearching ? String(localized: "未找到匹配的分类。") : String(localized: "点击右上角 + 添加新分类。"))
            if !isSearching {
                Button { showingAddCategory = true } label: {
                    Text("新建分类").balancedFont(size: LedgerType.body, weight: .semibold)
                        .foregroundStyle(BalancedPalette.onFill)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(BalancedPalette.fill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("category-empty-add")
            }
        }
        .padding(.bottom, 24)
    }
}
