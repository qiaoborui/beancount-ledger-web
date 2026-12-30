import SwiftUI

// The pages behind the import page (`ImportHistoryView`), and what its parts
// (`LedgerImportKit`) say.

/// Where the import page's tiles and rows lead.
enum ImportHubRoute: Hashable, Identifiable {
    /// Every archived bill, or one channel's.
    case archive(provider: String?)
    case guide

    var id: Self { self }
}

extension NSDirectionalEdgeInsets {
    /// The margins of 导入 and its guide, wider on an iPad.
    static func importPage(regular: Bool, top: CGFloat = 0, bottom: CGFloat = 0) -> NSDirectionalEdgeInsets {
        let side = LedgerSpace.page + (regular ? LedgerLayout.regularPagePadding : 0)
        return NSDirectionalEdgeInsets(top: top, leading: side, bottom: bottom, trailing: side)
    }
}

extension LedgerUIImportPending.Draft {
    init(_ draft: LedgerImportDraft, open: @escaping () -> Void) {
        let pending = ImportReviewQueue(entries: draft.reviewedEntries, included: draft.includedEntryIDs).pendingIDs.count
        let channel = draft.preview.map { LedgerImportChannelRegistry.current.display($0.provider) }
        symbol = channel?.systemImage ?? LedgerImportChannel.genericImage
        total = draft.includedEntryIDs.count
        if let preview = draft.preview, let channel {
            title = pending == 0 ? String(localized: "可以写入了") : String(localized: "\(pending) 笔待确认")
            detail = [channel.label, ImportDateText.range(preview.dateStart, preview.dateEnd)].compactMap(\.self).joined(separator: "，")
            ready = draft.includedEntryIDs.count - pending
        } else {
            title = String(localized: "还没解析")
            detail = draft.fileName
        }
        tap = LedgerUIFormAction { open() }
    }
}

extension LedgerUIImportTiles.Tile {
    init(_ status: LedgerImportChannelStatus, open: @escaping () -> Void) {
        id = status.provider.id
        symbol = status.provider.systemImage
        title = status.provider.label
        age = switch status.daysSinceCoverage {
        case .none: String(localized: "日期未知")
        case .some(0): String(localized: "今天")
        case let .some(days): String(localized: "\(days) 天前")
        }
        day = status.document.flatMap(LedgerImportHistory.coverageDate).map(ImportDateText.day)
        late = (status.daysSinceCoverage ?? 0) > ImportChannelTiles.dueDays
        progress = ImportChannelTiles.progress(status)
        tap = LedgerUIFormAction { open() }
    }
}

extension LedgerUIImportDocument {
    init(_ document: LedgerImportDocument, insets: NSDirectionalEdgeInsets) {
        let registry = LedgerImportChannelRegistry.current
        let provider = registry.providerID(of: document).map(registry.display)
        self.init(
            id: document.id, channel: provider?.label ?? String(localized: "其他渠道"), removed: provider?.enabled == false,
            coverage: LedgerImportHistory.coverageText(document), name: document.name ?? String(localized: "账单归档文件"),
            archived: LedgerImportHistory.fullArchivedText(document), size: LedgerImportHistory.fileSizeText(document),
            insets: insets)
    }
}

/// The archived bills, newest first.
struct ImportArchivePage: View {
    /// One channel's bills; nil lists all.
    let provider: String?
    let documents: [LedgerImportDocument]
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var style: LedgerUIFormStyle {
        var style = LedgerUIFormStyle.plain
        style.top = LedgerLayout.pageTopInset
        // Only the wider page has a hairline over its first row.
        style.capped = horizontalSizeClass == .regular
        return style
    }

    private var shown: [LedgerImportDocument] {
        guard let provider else { return documents }
        return documents.filter { LedgerImportChannelRegistry.current.providerID(of: $0) == provider }
    }

    var body: some View {
        let style = style
        // The list's own room over and under a row, and eight points of the row's.
        let insets = NSDirectionalEdgeInsets(top: style.pad + 8, leading: style.side,
                                             bottom: style.pad + 8, trailing: style.side)
        LedgerUIFormPage(style: style, identifier: "import-archive", sections: [
            LedgerUIFormSection(id: "archive", items: shown.map { document in
                .content(id: document.id, LedgerUIImportDocument(document, insets: insets), ruled: true)
            }),
        ])
        .overlay {
            if shown.isEmpty {
                Text("导入账单后，归档文件会显示在这里。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        }
        .privacySensitive()
        .ledgerNavigation(provider.map { LedgerImportChannelRegistry.current.display($0).label } ?? String(localized: "归档"),
                          isRoot: false, showsSync: false)
    }
}

struct ImportGuidePage: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.page
        style.top = LedgerSpace.page
        style.foot = LedgerSpace.page
        return style
    }()

    var body: some View {
        LedgerUIFormPage(style: Self.style, sections: [LedgerUIFormSection(id: "guide", items: [
            .content(id: "guide", LedgerUIImportGuide(insets: .importPage(regular: horizontalSizeClass == .regular))),
        ])])
        .ledgerNavigation(String(localized: "从哪里导出"), isRoot: false, showsSync: false)
    }
}
