import SwiftUI

/// 机构与银行选择弹窗：支持按拼音/名称快速检索，分类浏览国有行、股份制银行、电子钱包、信用卡及海外账户。
struct InstitutionPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    var onSelect: (AccountPresetItem) -> Void
    var onSelectCustom: (() -> Void)? = nil

    private var searchResults: [AccountPresetItem] {
        AccountPresets.search(query: searchText)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if searchText.isEmpty { groups } else { results }
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .searchable(text: $searchText, prompt: "搜索银行、钱包、拼音或代码 (如 CMB)")
            .navigationTitle("选择机构与银行")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var groups: some View {
        if let onSelectCustom {
            LedgerCard {
                Button {
                    dismiss()
                    onSelectCustom()
                } label: {
                    LedgerCardRow(systemImage: "square.and.pencil", title: String(localized: "自定义机构或名称"),
                                  detail: String(localized: "输入任意机构、非标银行或特定卡号"))
                }
                .buttonStyle(LedgerCardPressStyle())
            }
            .padding(.top, 8)
        }
        ForEach(InstitutionGroup.allCases) { group in
            let items = AccountPresets.presets(for: group)
            if !items.isEmpty {
                LedgerCardLabel(text: group.title)
                card(items)
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        if searchResults.isEmpty {
            BalancedEmptyState(glyph: "magnifyingglass", title: String(localized: "未找到匹配的预设机构"),
                               detail: String(localized: "换个关键词，或直接输入机构名称。"))
            if let onSelectCustom {
                Button("使用自定义名称") {
                    dismiss()
                    onSelectCustom()
                }
                .buttonStyle(.balanced(.primary))
                .frame(maxWidth: .infinity)
            }
        } else {
            LedgerCardLabel(text: String(localized: "搜索结果 (\(searchResults.count))"))
            card(searchResults)
        }
    }

    private func card(_ items: [AccountPresetItem]) -> some View {
        LedgerCard {
            ForEach(items) { item in
                Button {
                    LedgerFeedback.selection()
                    onSelect(item)
                    dismiss()
                } label: {
                    LedgerCardRow(systemImage: item.icon, title: item.name, detail: item.defaultAccount) {
                        if let currency = item.suggestedCurrency { LedgerStatusPill(text: currency) }
                    }
                }
                .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
            }
        }
    }
}
