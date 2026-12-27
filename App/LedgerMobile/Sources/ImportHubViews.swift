import SwiftUI

// The parts of the import page (`ImportHistoryView`): what waits for the
// person, one tile per channel, and the pages behind them.

/// Where the import page's tiles and rows lead.
enum ImportHubRoute: Hashable, Identifiable {
    /// Every archived bill, or one channel's.
    case archive(provider: String?)
    case guide

    var id: Self { self }
}

/// The unfinished review: how many entries wait, and how far it is.
struct ImportDraftCard: View {
    let draft: LedgerImportDraft
    let disabled: Bool
    let onContinue: () -> Void

    var body: some View {
        let queue = ImportReviewQueue(entries: draft.reviewedEntries, included: draft.includedEntryIDs)
        let total = draft.includedEntryIDs.count
        let pending = queue.pendingIDs.count
        Button(action: onContinue) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: LedgerSpace.medium) {
                    ImportHubGlyph(systemImage: channel?.systemImage ?? LedgerImportChannel.genericImage)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(pending: pending))
                            .balancedFont(size: LedgerType.title, weight: .semibold, relativeTo: .title2)
                            .foregroundStyle(BalancedPalette.ink)
                        Text(detail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    Text("继续")
                        .balancedFont(size: LedgerType.body, weight: .semibold)
                        .foregroundStyle(BalancedPalette.onFill)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(BalancedPalette.fill, in: Capsule())
                        .fixedSize()
                }
                if draft.preview != nil, total > 0 {
                    ImportHubBar(progress: Double(total - pending) / Double(total), color: BalancedPalette.ink)
                        .padding(.top, LedgerSpace.card)
                    HStack {
                        Text("\(total - pending) 笔已就绪")
                        Spacer(minLength: LedgerSpace.small)
                        Text("共 \(total) 笔")
                    }
                    .balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(BalancedPalette.meta)
                    .padding(.top, LedgerSpace.small)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("import-continue-draft")
    }

    private var channel: LedgerImportChannel? {
        draft.preview.map { LedgerImportChannelRegistry.current.display($0.provider) }
    }

    private func title(pending: Int) -> String {
        if draft.preview == nil { return String(localized: "还没解析") }
        return pending == 0 ? String(localized: "可以写入了") : String(localized: "\(pending) 笔待确认")
    }

    private var detail: String {
        guard let preview = draft.preview, let channel else { return draft.fileName }
        return [channel.label, ImportDateText.range(preview.dateStart, preview.dateEnd)]
            .compactMap(\.self).joined(separator: "，")
    }
}

/// A row's symbol on a round ground.
struct ImportHubGlyph: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 16))
            .foregroundStyle(BalancedPalette.ink)
            .frame(width: 36, height: 36)
            .background(BalancedPalette.well, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A 4pt bar on the grey of a card.
struct ImportHubBar: View {
    let progress: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(BalancedPalette.edge)
                .overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: proxy.size.width * min(1, max(0, progress)))
                }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// A channel with a bill: how long ago its last one ends. The bar is full,
/// and red with the days, once a new bill is due.
struct ImportChannelTile: View {
    let status: LedgerImportChannelStatus
    let action: () -> Void

    private var late: Bool { (status.daysSinceCoverage ?? 0) > ImportChannelTiles.dueDays }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: LedgerSpace.small) {
                    Image(systemName: status.provider.systemImage).font(.system(size: 15)).frame(width: 20)
                        .accessibilityHidden(true)
                    Text(status.provider.label).balancedFont(size: LedgerType.body).lineLimit(1).minimumScaleFactor(0.8)
                }
                .foregroundStyle(BalancedPalette.ink)
                Spacer(minLength: LedgerSpace.section)
                HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.tight) {
                    Text(age)
                        .balancedFont(size: LedgerType.title, weight: .semibold, relativeTo: .title2)
                        .foregroundStyle(late ? BalancedPalette.expense : BalancedPalette.ink)
                    Spacer(minLength: 0)
                    if let day = status.document.flatMap(LedgerImportHistory.coverageDate) {
                        Text(ImportDateText.day(day)).balancedFont(size: LedgerType.note)
                            .foregroundStyle(BalancedPalette.meta)
                    }
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                ImportHubBar(progress: ImportChannelTiles.progress(status),
                             color: late ? BalancedPalette.expense : BalancedPalette.ink)
                    .padding(.top, 10)
            }
            .padding(LedgerSpace.card)
            .frame(maxWidth: .infinity, minHeight: 116, alignment: .leading)
            .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("查看这个渠道的归档账单")
        .accessibilityIdentifier("import-provider-\(status.provider.id)")
    }

    private var age: String {
        guard let days = status.daysSinceCoverage else { return String(localized: "日期未知") }
        return days == 0 ? String(localized: "今天") : String(localized: "\(days) 天前")
    }
}

/// The channels with no bill yet, in one outlined tile.
struct ImportOtherChannelsTile: View {
    let channels: [LedgerImportChannel]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: LedgerSpace.small) {
                    Image(systemName: "plus").font(.system(size: 15)).frame(width: 20).accessibilityHidden(true)
                    Text("其他渠道").balancedFont(size: LedgerType.body)
                }
                .foregroundStyle(BalancedPalette.ink)
                Spacer(minLength: LedgerSpace.section)
                Text(channels.map(\.compactLabel).joined(separator: String(localized: "、")))
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.meta)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(LedgerSpace.card)
            .frame(maxWidth: .infinity, minHeight: 116, alignment: .leading)
            .overlay {
                RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous).strokeBorder(BalancedPalette.edge, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("查看怎么导出账单")
        .accessibilityIdentifier("import-other-channels")
    }
}

/// The archived bills, newest first.
struct ImportArchivePage: View {
    /// One channel's bills; nil lists all.
    let provider: String?
    let documents: [LedgerImportDocument]

    private var shown: [LedgerImportDocument] {
        guard let provider else { return documents }
        return documents.filter { LedgerImportChannelRegistry.current.providerID(of: $0) == provider }
    }

    var body: some View {
        List {
            ForEach(shown) { document in
                ImportDocumentRow(document: document)
                    .listRowBackground(BalancedPalette.page)
                    .listRowSeparatorTint(BalancedPalette.rule)
            }
        }
        .ledgerReadingList()
        .overlay {
            if shown.isEmpty {
                Text("导入账单后，归档文件会显示在这里。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        }
        .privacySensitive()
        .accessibilityIdentifier("import-archive")
        .ledgerNavigation(provider.map { LedgerImportChannelRegistry.current.display($0).label } ?? String(localized: "归档"),
                          isRoot: false, showsSync: false)
    }
}

private struct ImportDocumentRow: View {
    let document: LedgerImportDocument

    /// The bill's channel; a channel no longer offered keeps its row, marked.
    private var provider: LedgerImportChannel? {
        LedgerImportChannelRegistry.current.providerID(of: document).map(LedgerImportChannelRegistry.current.display)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(provider?.label ?? String(localized: "其他渠道")).balancedFont(size: LedgerType.body, weight: .medium)
                    .foregroundStyle(BalancedPalette.ink)
                if provider?.enabled == false {
                    Text("渠道已移除").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
                Text(LedgerImportHistory.coverageText(document)).balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(BalancedPalette.meta)
            }
            Text(document.name ?? String(localized: "账单归档文件")).balancedFont(size: LedgerType.note)
                .foregroundStyle(BalancedPalette.meta).lineLimit(2)
            HStack(spacing: 8) {
                Text(LedgerImportHistory.fullArchivedText(document))
                if let size = LedgerImportHistory.fileSizeText(document) {
                    Text("·")
                    Text(size)
                }
            }
            .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("import-document-\(document.id)")
    }
}

/// Where each app exports its bill, and what files the import takes.
struct ImportExportGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerCard {
                row(String(localized: "支付宝 · CSV"), String(localized: "我的 → 账单 → 开具交易流水证明"), first: true)
                row(String(localized: "微信支付 · XLSX"), String(localized: "我 → 服务 → 钱包 → 账单 → 下载账单"))
                row(String(localized: "银行流水 · PDF / 压缩包 · ZIP"), String(localized: "网银导出的对账单；加密压缩包在解析时输入密码"))
                row(String(localized: "Beancount · .bean"), String(localized: "保留原始分录、注释和元数据，直接追加交易"))
            }
            Text("支持 CSV、Excel、PDF、邮件、ZIP 和 OFX 等银行格式，最大 10MB。账单先生成预览，确认后才写入账本。")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("import-first-guide")
    }

    private func row(_ title: String, _ detail: String, first: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Text(detail).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, LedgerSpace.card)
        .padding(.vertical, LedgerSpace.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { if !first { BalancedPalette.rule.frame(height: 0.5) } }
        .accessibilityElement(children: .combine)
    }
}

struct ImportGuidePage: View {
    var body: some View {
        ScrollView {
            ImportExportGuide()
                .padding(LedgerSpace.page)
                .ledgerAdaptivePageWidth()
        }
        .background(BalancedPalette.page)
        .ledgerNavigation(String(localized: "从哪里导出"), isRoot: false, showsSync: false)
    }
}
