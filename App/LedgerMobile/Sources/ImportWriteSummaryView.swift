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

    private static let shades: [Double] = [1, 0.78, 0.6, 0.45, 0.32, 0.2]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            if pendingCount > 0 { pendingCard }
            if !summary.categories.isEmpty { categoryCard }
            otherCard
            Text(notes).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
        .padding(.horizontal, LedgerSpace.page)
        .padding(.bottom, LedgerSpace.page)
    }

    // MARK: Head

    private var head: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(summary.categories.isEmpty ? title : String(localized: "\(title)，支出"))
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            HStack(alignment: .lastTextBaseline, spacing: 0) {
                if summary.categories.isEmpty {
                    figure(summary.count == 0 ? String(localized: "只归档账单") : String(localized: "\(summary.count) 笔"))
                } else {
                    Text(ManualEntryDefaults.currencySymbol(summary.currency))
                        .balancedFont(size: LedgerType.title, weight: .medium, relativeTo: .title2)
                        .foregroundStyle(BalancedPalette.ink)
                    figure(money(summary.expense))
                }
            }
            if !summary.categories.isEmpty { bar }
        }
        .padding(.top, LedgerSpace.small)
        .padding(.bottom, LedgerSpace.card)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("import-write-summary")
    }

    private func figure(_ text: String) -> some View {
        Text(text)
            .balancedFont(size: LedgerType.hero, weight: .medium, relativeTo: .largeTitle)
            .monospacedDigit()
            .foregroundStyle(BalancedPalette.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    @ViewBuilder
    private var bar: some View {
        let shares = summary.shares(limit: Self.shades.count)
        if !shares.isEmpty {
            GeometryReader { proxy in
                let width = proxy.size.width - CGFloat(shares.count - 1) * 2
                HStack(spacing: 2) {
                    ForEach(Array(shares.enumerated()), id: \.offset) { index, share in
                        shade(index).frame(width: max(2, width * share))
                    }
                }
            }
            .frame(height: 12)
            .clipShape(Capsule())
            .padding(.top, 14)
            .accessibilityHidden(true)
        }
    }

    private func shade(_ index: Int) -> Color {
        BalancedPalette.ink.opacity(Self.shades[min(index, Self.shades.count - 1)])
    }

    // MARK: Cards

    private var pendingCard: some View {
        HStack(spacing: LedgerSpace.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text("还有 \(pendingCount) 笔待确认").balancedFont(size: LedgerType.body, weight: .semibold)
                    .foregroundStyle(BalancedPalette.ink)
                Text("现在写入会留在「待整理」").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
            Spacer(minLength: 0)
            Button("继续", action: onContinue)
                .buttonStyle(.balanced(.primary))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("import-continue-confirm")
        }
        .ledgerCard(padding: LedgerSpace.card)
        .padding(.bottom, LedgerSpace.small)
    }

    private var categoryCard: some View {
        LedgerCard {
            ForEach(Array(summary.categories.enumerated()), id: \.element.id) { index, line in
                row(first: index == 0) {
                    Circle().fill(shade(index)).frame(width: 7, height: 7).accessibilityHidden(true)
                    name(line.account.isEmpty ? String(localized: "未分类") : label(line.account),
                         detail: String(localized: "\(line.count) 笔"))
                    Spacer(minLength: LedgerSpace.small)
                    value(money(line.minorUnits))
                }
            }
        }
        .padding(.bottom, LedgerSpace.small)
    }

    /// The rows after the spending; each knows whether it is the first.
    @ViewBuilder
    private var otherCard: some View {
        let kinds = OtherRow.allCases.filter(shows)
        if !kinds.isEmpty || !summary.others.isEmpty {
            LedgerCard {
                ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                    otherRow(kind, first: index == 0)
                }
                ForEach(Array(summary.others.enumerated()), id: \.element.id) { index, line in
                    row(first: kinds.isEmpty && index == 0) {
                        name(line.account, detail: String(localized: "\(line.count) 笔"))
                        Spacer(minLength: LedgerSpace.small)
                        value(MoneyText.format(minorUnits: line.minorUnits, currency: line.account))
                    }
                }
            }
        }
    }

    private enum OtherRow: CaseIterable { case transfer, income, funding, postDate, warnings }

    private func shows(_ kind: OtherRow) -> Bool {
        switch kind {
        case .transfer: summary.transfers.count > 0
        case .income: summary.income.count > 0
        case .funding: !fundingNames.isEmpty
        case .postDate: postDateFillCount > 0
        case .warnings: warningCount > 0
        }
    }

    @ViewBuilder
    private func otherRow(_ kind: OtherRow, first: Bool) -> some View {
        switch kind {
        case .transfer:
            row(first: first) {
                name(String(localized: "转账"), detail: String(localized: "\(summary.transfers.count) 笔，不算支出"))
                Spacer(minLength: LedgerSpace.small)
                value(money(summary.transfers.minorUnits))
            }
        case .income:
            row(first: first) {
                name(String(localized: "收入"), detail: String(localized: "\(summary.income.count) 笔"))
                Spacer(minLength: LedgerSpace.small)
                value((summary.income.minorUnits > 0 ? "+" : "") + money(summary.income.minorUnits), color: BalancedPalette.income)
            }
        case .funding:
            link(String(localized: "付款账户"), detail: fundingDetail, first: first, identifier: "import-open-funding", action: onOpenFunding)
        case .postDate:
            link(String(localized: "补写记账日"), detail: String(localized: "\(postDateFillCount) 笔已有交易"), first: first,
                 identifier: "import-open-post-dates", action: onOpenList)
        case .warnings:
            link(String(localized: "核对提示"), detail: String(localized: "\(warningCount) 条"), first: first,
                 identifier: "import-open-warnings", action: onOpenList)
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

    // MARK: Rows

    private func row<Content: View>(first: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) { content() }
            .padding(.horizontal, LedgerSpace.card)
            .frame(maxWidth: .infinity, minHeight: 48)
            .overlay(alignment: .top) { if !first { BalancedPalette.rule.frame(height: 0.5) } }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }

    private func link(_ title: String, detail: String, first: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            row(first: first) {
                name(title, detail: detail)
                Spacer(minLength: LedgerSpace.small)
                LedgerCardChevron()
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func name(_ title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.small) {
            Text(title).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
            Text(detail).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
        }
        .lineLimit(1)
    }

    private func value(_ text: String, color: Color = BalancedPalette.ink) -> some View {
        Text(text).balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1).fixedSize()
    }

    private func money(_ minorUnits: Int) -> String {
        MoneyText.format(minorUnits: minorUnits, currency: summary.currency, showsCurrency: false)
    }
}
