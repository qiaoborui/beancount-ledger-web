import SwiftUI

// MARK: - Event Report Status Components

/// Text action shared by the status rows: Balanced `.link` (ink-2 text over a
/// 1px strong rule), never an accent-coloured button.
private struct EventReportLink: View {
    let title: String
    let perform: () -> Void

    var body: some View {
        Button(action: perform) {
            Text(title).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.secondary)
                .padding(.bottom, 2)
                .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Error row: title, detail and a retry link. No status colour or card.
struct EventReportErrorPanel: View {
    let title: String
    let detail: String
    let action: String
    let perform: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
            Text(detail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
            EventReportLink(title: action, perform: perform)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 14)
        .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
    }
}

// MARK: - Event Report Share Sheet

struct EventReportShareSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let report: EventTagReport
    /// Complete all-history transaction count. The local `report.transactions`
    /// array is only the first bounded page, so the preview must say so.
    var completeTransactionCount: Int?

    @State private var copiedFeedback = false

    private var previewIsPartial: Bool {
        guard let completeTransactionCount else { return false }
        return completeTransactionCount > report.transactions.count
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                LedgerUICardFormPage(top: 16, bottom: 20, parts: parts(width: proxy.size.width - 32))
            }
            .background(BalancedPalette.page)
            .navigationTitle("事件核算单导出")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func parts(width: CGFloat) -> [LedgerUICardPart] {
        let shareTitle = previewIsPartial
            ? String(localized: "分享 / 保存结算单长图（前 \(report.transactions.count) 笔）")
            : String(localized: "分享 / 保存结算单长图")
        let copyTitle = previewIsPartial ? String(localized: "复制 Markdown 预览清单") : String(localized: "复制 Markdown 文本清单")
        var parts: [LedgerUICardPart] = [
            .content(id: "card", LedgerUIShareCard(kind: .event(report, width: width, ratio: LedgerScaledFontModifier.ratio(min(dynamicTypeSize, .xxxLarge)),
                                                                amountsVisible: session.amountsVisible))),
        ]
        if previewIsPartial, let completeTransactionCount {
            parts.append(.content(id: "partial", LedgerUIFormWords(
                text: String(localized: "长图与文本仅含前 \(report.transactions.count) 笔，共 \(completeTransactionCount) 笔。完整清单请用「导出完整 Markdown 文件」。"),
                insets: NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)), gap: 32))
        }
        parts.append(.content(id: "share", LedgerUIShareButton(title: shareTitle, symbol: "square.and.arrow.up", primary: true,
                                                               tap: LedgerUIFormAction { share(from: $0) }), gap: previewIsPartial ? 16 : 32))
        parts.append(.content(id: "copy", LedgerUIShareButton(title: copiedFeedback ? String(localized: "已复制文本明细") : copyTitle,
                                                              symbol: copiedFeedback ? "checkmark" : "doc.on.doc", primary: false,
                                                              tap: LedgerUIFormAction { _ in copyMarkdown() }), gap: 10))
        return parts
    }

    private func share(from source: UIView) {
        // At the usual text size, whatever the page's is.
        let image = LedgerUIShareCard.picture(.event(report, width: 380, ratio: 1, amountsVisible: session.amountsVisible),
                                              scale: UIScreen.main.scale)
        LedgerUI.share([image], from: source)
    }

    private func copyMarkdown() {
        var lines: [String] = []
        lines.append(String(localized: "# 事件核算报告：#\(report.tag)"))
        if let s = report.startDate, let e = report.endDate {
            lines.append(String(localized: "时间跨度：\(s) ~ \(e)（共 \(report.daysCount) 天）"))
        }
        lines.append(String(localized: "净支出：\(MoneyText.format(minorUnits: report.netSpend, currency: report.currency))"))
        lines.append(String(localized: "总支出：\(MoneyText.format(minorUnits: report.totalExpense, currency: report.currency))，收入/退款：\(MoneyText.format(minorUnits: report.totalIncome, currency: report.currency))"))
        lines.append(String(localized: "日均消费：\(MoneyText.format(minorUnits: report.dailyAverage, currency: report.currency))"))
        lines.append("")
        lines.append(String(localized: "## 分类支出"))
        for cat in report.categoryBreakdown {
            lines.append(String(localized: "- \(cat.label)：\(MoneyText.format(minorUnits: cat.amount, currency: report.currency)) (\(String(format: "%.1f%%", cat.percentage * 100)))"))
        }
        lines.append("")
        lines.append(String(localized: "## 交易清单 (\(report.transactions.count) 笔)"))
        for tx in report.transactions {
            let p = TransactionPresentation(transaction: tx)
            lines.append("- \(tx.date) | \(p.title) | \(amountPrefix(p.kind))\(MoneyText.format(minorUnits: p.minorUnits, currency: p.currency))")
        }

        UIPasteboard.general.string = lines.joined(separator: "\n")
        copiedFeedback = true
        LedgerFeedback.success()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            copiedFeedback = false
        }
    }
}
