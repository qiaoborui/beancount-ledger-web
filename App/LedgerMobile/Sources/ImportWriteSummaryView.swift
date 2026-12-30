import SwiftUI

/// What is about to be written: the spending by category, then what is not
/// spending, then what else the import touches. The write button is the flow's.
struct ImportWriteSummaryView: View {
    let title: String
    let summary: ImportWriteSummary
    let pendingCount: Int
    /// Payment accounts in use, and how many of them the import creates.
    let fundingNames: [String]
    let newAccountCount: Int
    let postDateFillCount: Int
    let warningCount: Int
    let duplicateCount: Int
    let uncheckedCount: Int
    let label: (String) -> String
    let onContinue: () -> Void
    let onOpenFunding: () -> Void
    let onOpenList: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isEnabled) private var isEnabled

    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.page
        style.top = 0
        style.foot = LedgerSpace.page
        return style
    }()

    var body: some View {
        LedgerUIFormPage(style: Self.style, identifier: "native-import-preview", sections: [LedgerUIFormSection(id: "summary", items: items)])
        .ledgerListInPlace()
    }

    private func insets(top: CGFloat = 0, bottom: CGFloat = 0) -> NSDirectionalEdgeInsets {
        .importPage(regular: horizontalSizeClass == .regular, top: top, bottom: bottom)
    }

    private var items: [LedgerUIFormItem] {
        var items: [LedgerUIFormItem] = [.content(id: "total", total)]
        if pendingCount > 0 {
            items.append(.content(id: "waiting", LedgerUIImportWaiting(
                title: String(localized: "还有 \(pendingCount) 笔待确认"), detail: String(localized: "现在写入会留在「待整理」"), enabled: isEnabled,
                insets: insets(bottom: LedgerSpace.small), tap: LedgerUIFormAction { onContinue() })))
        }
        if !summary.categories.isEmpty {
            items.append(.content(id: "categories", LedgerUIImportLines(lines: categoryLines, insets: insets(bottom: LedgerSpace.small))))
        }
        if !otherLines.isEmpty { items.append(.content(id: "others", LedgerUIImportLines(lines: otherLines, enabled: isEnabled, insets: insets()))) }
        if !notes.isEmpty { items.append(.content(id: "notes", LedgerUIFormWords(text: notes, insets: insets(top: 10)))) }
        return items
    }

    private var total: LedgerUIImportTotal {
        let spent = !summary.categories.isEmpty
        return LedgerUIImportTotal(
            title: spent ? String(localized: "\(title)，支出") : title,
            symbol: spent ? ManualEntryDefaults.currencySymbol(summary.currency) : nil,
            figure: spent ? money(summary.expense)
                : summary.count == 0 ? String(localized: "只归档账单") : String(localized: "\(summary.count) 笔"),
            shares: spent ? summary.shares(limit: LedgerUIImportTotal.shades.count) : [],
            insets: insets(top: LedgerSpace.small, bottom: LedgerSpace.card))
    }

    private var categoryLines: [LedgerUIImportLines.Line] {
        summary.categories.enumerated().map { index, line in
            LedgerUIImportLines.Line(id: "category-\(line.account)", shade: index,
                                     title: line.account.isEmpty ? String(localized: "未分类") : label(line.account),
                                     detail: String(localized: "\(line.count) 笔"), value: money(line.minorUnits))
        }
    }

    /// The rows after the spending.
    private var otherLines: [LedgerUIImportLines.Line] {
        var lines: [LedgerUIImportLines.Line] = []
        if summary.transfers.count > 0 {
            lines.append(.init(id: "transfers", title: String(localized: "转账"),
                               detail: String(localized: "\(summary.transfers.count) 笔，不算支出"), value: money(summary.transfers.minorUnits)))
        }
        if summary.income.count > 0 {
            lines.append(.init(id: "income", title: String(localized: "收入"), detail: String(localized: "\(summary.income.count) 笔"),
                               value: (summary.income.minorUnits > 0 ? "+" : "") + money(summary.income.minorUnits), token: .income))
        }
        if !fundingNames.isEmpty {
            lines.append(.init(id: "import-open-funding", title: String(localized: "付款账户"), detail: fundingDetail,
                               tap: LedgerUIFormAction { onOpenFunding() }))
        }
        if postDateFillCount > 0 {
            lines.append(.init(id: "import-open-post-dates", title: String(localized: "补写记账日"),
                               detail: String(localized: "\(postDateFillCount) 笔已有交易"), tap: LedgerUIFormAction { onOpenList() }))
        }
        if warningCount > 0 {
            lines.append(.init(id: "import-open-warnings", title: String(localized: "核对提示"),
                               detail: String(localized: "\(warningCount) 条"), tap: LedgerUIFormAction { onOpenList() }))
        }
        return lines + summary.others.map { line in
            LedgerUIImportLines.Line(id: "other-\(line.account)", title: line.account, detail: String(localized: "\(line.count) 笔"),
                                     value: MoneyText.format(minorUnits: line.minorUnits, currency: line.account))
        }
    }

    private var fundingDetail: String {
        newAccountCount > 0 ? String(localized: "\(newAccountCount) 个写入时新建")
            : fundingNames.joined(separator: String(localized: "、"))
    }

    private var notes: String {
        var parts: [String] = []
        if duplicateCount > 0 { parts.append(String(localized: "另有 \(duplicateCount) 笔账本里已有，不会重复导入。")) }
        if uncheckedCount > 0 { parts.append(String(localized: "\(uncheckedCount) 笔没有勾选，不会写入。")) }
        if summary.count == 0 { parts.append(String(localized: "不写入交易时，只归档原始账单。")) }
        return parts.joined(separator: " ")
    }

    private func money(_ minorUnits: Int) -> String {
        MoneyText.format(minorUnits: minorUnits, currency: summary.currency, showsCurrency: false)
    }
}
