import SwiftUI

/// 机构与银行选择弹窗：支持按拼音/名称快速检索，分类浏览国有行、股份制银行、电子钱包、信用卡及海外账户。
struct InstitutionPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var searchText = ""

    var onSelect: (AccountPresetItem) -> Void
    var onSelectCustom: (() -> Void)? = nil

    private var searchResults: [AccountPresetItem] {
        AccountPresets.search(query: searchText)
    }

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(margin: LedgerSpace.page, parts: searchText.isEmpty ? groups : results)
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

    private var groups: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = []
        if onSelectCustom != nil {
            // The first part starts at the page's top: this one keeps some room over it.
            parts.append(.content(id: "top", LedgerUILine(text: "")))
            parts.append(.content(id: "custom", LedgerUIPickerCard(
                rows: [.init(symbol: "square.and.pencil", title: String(localized: "自定义机构或名称"),
                             detail: String(localized: "输入任意机构、非标银行或特定卡号"), chevron: true)],
                large: dynamicTypeSize.isAccessibilitySize, pick: LedgerUIFormAction { _ in custom() }), gap: 8))
        }
        for group in InstitutionGroup.allCases {
            let items = AccountPresets.presets(for: group)
            if !items.isEmpty { parts += [.label(group.title), card("group-\(group.id)", items)] }
        }
        return parts
    }

    private var results: [LedgerUICardPart] {
        let found = searchResults
        guard found.isEmpty else {
            return [.label(String(localized: "搜索结果 (\(found.count))"), identifier: "institution-results"), card("results", found)]
        }
        let note = LedgerUICardPart.content(id: "empty", LedgerUIEmptyNote(
            symbol: "magnifyingglass", title: String(localized: "未找到匹配的预设机构"), detail: String(localized: "换个关键词，或直接输入机构名称。")))
        guard onSelectCustom != nil else { return [note] }
        return [note, .content(id: "custom-name", LedgerUIFormButtons(
            buttons: [.init(id: "institution-custom-name", title: String(localized: "使用自定义名称"), variant: .primary,
                            tap: LedgerUIFormAction { _ in custom() })], insets: .zero))]
    }

    private func custom() {
        dismiss()
        onSelectCustom?()
    }

    private func card(_ id: String, _ items: [AccountPresetItem]) -> LedgerUICardPart {
        .content(id: id, LedgerUIPickerCard(
            rows: items.map { .init(symbol: $0.icon, title: $0.name, detail: $0.defaultAccount, pill: $0.suggestedCurrency) },
            large: dynamicTypeSize.isAccessibilitySize, pick: LedgerUIFormAction { index in
                LedgerFeedback.selection()
                onSelect(items[index])
                dismiss()
            }))
    }
}
