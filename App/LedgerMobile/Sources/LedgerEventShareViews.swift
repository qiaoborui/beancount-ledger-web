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

/// One stable loading row. A plain inline `ProgressView` sat above the scroll
/// content and shifted layout as it appeared, disappeared and duplicated.
struct EventReportLoadingPanel: View {
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).tint(BalancedPalette.meta)
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .frame(minHeight: 44)
        .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }
}

/// Inline retry affordance for a stale-but-usable aggregate.
struct EventReportInlineNotice: View {
    let text: String
    var action: String? = nil
    var perform: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let action, let perform { EventReportLink(title: action, perform: perform) }
        }
        .padding(.vertical, 6)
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
    @Environment(\.dismiss) private var dismiss
    let report: EventTagReport
    let accountLabels: [String: String]
    /// Complete all-history transaction count. The local `report.transactions`
    /// array is only the first bounded page, so the preview must say so.
    var completeTransactionCount: Int? = nil

    @State private var renderedImage: UIImage?
    @State private var isRendering = false
    @State private var copiedFeedback = false

    private var previewIsPartial: Bool {
        guard let completeTransactionCount else { return false }
        return completeTransactionCount > report.transactions.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Export Card Preview
                    EventReportShareCard(report: report, accountLabels: accountLabels)
                        .padding(16)

                    if previewIsPartial, let completeTransactionCount {
                        EventReportInlineNotice(
                            text: String(localized: "长图与文本仅含前 \(report.transactions.count) 笔，共 \(completeTransactionCount) 笔。完整清单请用「导出完整 Markdown 文件」。"))
                            .padding(.horizontal, 16)
                    }

                    // Action buttons
                    VStack(spacing: 10) {
                        Button {
                            renderAndShare()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "square.and.arrow.up")
                                Text(previewIsPartial ? "分享 / 保存结算单长图（前 \(report.transactions.count) 笔）" : "分享 / 保存结算单长图")
                            }
                            .font(.system(size: LedgerType.body, weight: .semibold))
                            .foregroundStyle(BalancedPalette.onFill)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(BalancedPalette.fill, in: RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
                        }
                        .buttonStyle(PressScaleButtonStyle())

                        Button {
                            copyMarkdown()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                                Text(copiedFeedback ? "已复制文本明细" : (previewIsPartial ? "复制 Markdown 预览清单" : "复制 Markdown 文本清单"))
                            }
                            .font(.system(size: LedgerType.body, weight: .medium))
                            .foregroundStyle(BalancedPalette.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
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

    @MainActor
    private func renderAndShare() {
        let card = EventReportShareCard(report: report, accountLabels: accountLabels)
            .frame(width: 380)
            .background(Color(uiColor: .systemBackground))
        let renderer = ImageRenderer(content: card)
        renderer.scale = UIScreen.main.scale
        if let uiImage = renderer.uiImage {
            let activityVC = UIActivityViewController(activityItems: [uiImage], applicationActivities: nil)
            if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
               let rootVC = windowScene.windows.first?.rootViewController {
                var topVC = rootVC
                while let presented = topVC.presentedViewController {
                    topVC = presented
                }
                topVC.present(activityVC, animated: true)
            }
        }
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

// MARK: - Event Report Share Card (结算长图卡片)

struct EventReportShareCard: View {
    let report: EventTagReport
    let accountLabels: [String: String]

    var body: some View {
        VStack(spacing: 0) {
            // Receipt Header Notch
            VStack(spacing: 12) {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "tag.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(BalancedPalette.ink)
                        Text("#" + report.tag)
                            .ledgerScaledFont(size: LedgerType.body, weight: .semibold)
                            .foregroundStyle(BalancedPalette.ink)
                    }
                    Spacer()
                    Text("事件财务结算单")
                        .ledgerScaledFont(size: LedgerType.note, weight: .medium)
                        .foregroundStyle(BalancedPalette.secondary)
                }

                VStack(spacing: 4) {
                    Text("结算总支出")
                        .ledgerScaledFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.secondary)
                    AmountLabel(
                        minorUnits: report.netSpend,
                        currency: report.currency,
                        font: .system(size: LedgerType.hero, weight: .semibold).monospacedDigit(),
                        color: BalancedPalette.expense
                    )
                }
                .padding(.vertical, 4)

                // Date & Days
                if let s = report.startDate, let e = report.endDate {
                    Text(s == e ? s : String(localized: "\(s) 至 \(e) · 共 \(report.daysCount) 天 · 日均 \(MoneyText.format(minorUnits: report.dailyAverage, currency: report.currency))"))
                        .font(.system(size: LedgerType.note).monospacedDigit())
                        .foregroundStyle(BalancedPalette.secondary)
                }
            }
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            // Receipt Jagged Divider
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 0.8)

            // Category Breakdown Section
            if !report.categoryBreakdown.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("分类构成")
                        .ledgerScaledFont(size: LedgerType.note, weight: .semibold)
                        .foregroundStyle(BalancedPalette.secondary)

                    ForEach(Array(report.categoryBreakdown.prefix(5))) { cat in
                        HStack {
                            Text(cat.label)
                                .ledgerScaledFont(size: LedgerType.note, weight: .medium)
                                .foregroundStyle(BalancedPalette.ink)
                            Spacer()
                            Text(String(format: "%.1f%%", cat.percentage * 100))
                                .font(.system(size: LedgerType.note, weight: .semibold).monospacedDigit())
                                .foregroundStyle(BalancedPalette.secondary)
                            Text(MoneyText.format(minorUnits: cat.amount, currency: report.currency))
                                .font(.system(size: LedgerType.note, weight: .semibold).monospacedDigit())
                                .foregroundStyle(BalancedPalette.ink)
                        }
                    }
                }
                .padding(18)
                .background(Color(uiColor: .secondarySystemGroupedBackground))

                Rectangle()
                    .fill(Color(uiColor: .separator))
                    .frame(height: 0.8)
            }

            // Key Transactions Preview
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("精选流水")
                        .ledgerScaledFont(size: LedgerType.note, weight: .semibold)
                        .foregroundStyle(BalancedPalette.secondary)
                    Spacer()
                    Text("共 \(report.transactions.count) 笔")
                        .ledgerScaledFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.secondary)
                }

                ForEach(Array(report.transactions.prefix(6))) { tx in
                    let p = TransactionPresentation(transaction: tx)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.title)
                                .ledgerScaledFont(size: LedgerType.note, weight: .medium)
                                .foregroundStyle(BalancedPalette.ink)
                                .lineLimit(1)
                            Text(tx.date)
                                .ledgerScaledFont(size: LedgerType.note)
                                .foregroundStyle(BalancedPalette.secondary)
                        }
                        Spacer()
                        AmountLabel(
                            minorUnits: p.minorUnits,
                            currency: p.currency,
                            prefix: amountPrefix(p.kind),
                            font: .system(size: LedgerType.note, weight: .semibold).monospacedDigit(),
                            color: amountColor(p.kind)
                        )
                    }
                }
            }
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            // Footer
            VStack(spacing: 4) {
                Rectangle()
                    .fill(Color(uiColor: .separator))
                    .frame(height: 0.8)
                HStack {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 10))
                        Text("Beancount Ledger Web")
                            .ledgerScaledFont(size: LedgerType.note, weight: .medium)
                    }
                    .foregroundStyle(BalancedPalette.secondary)
                    Spacer()
                    Text(Date().formatted(.dateTime.year().month().day()))
                        .ledgerScaledFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.secondary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground))
        }
        .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous)
                .stroke(BalancedPalette.edge, lineWidth: 1)
        )

    }
}
