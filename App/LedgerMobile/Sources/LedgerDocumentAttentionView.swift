import SwiftUI

/// 附件 › 待处理: files no directive names, and directives whose file is gone.
struct LedgerDocumentAttentionView: View {
    @EnvironmentObject private var session: LedgerSession

    @State private var snapshot: LedgerDocumentsSnapshot?
    @State private var errorMessage: String?
    @State private var registering: LedgerUnregisteredDocument?
    @State private var restoring: LedgerDocument?
    @State private var origin: LedgerDocumentOrigin?
    @State private var removing: LedgerDocument?
    @State private var busy = false

    private var writable: Bool { !session.isReadOnlyLedger }
    private var labels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let errorMessage, snapshot != nil {
                    StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.top, 6)
                }
                if let snapshot, !session.privacyShielded {
                    if snapshot.attentionCount == 0 { done } else { content(snapshot) }
                } else if let errorMessage {
                    EventReportErrorPanel(title: String(localized: "附件没有读出来"), detail: errorMessage,
                                          action: String(localized: "重试")) { Task { await load() } }
                } else {
                    EventReportLoadingPanel(title: String(localized: "正在读取附件"))
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.bottom, 24)
            .disabled(busy)
        }
        .background(BalancedPalette.page)
        .overlay { if busy { ProgressView().controlSize(.large) } }
        .accessibilityIdentifier("documents-attention-list")
        .terminalPageChrome(String(localized: "待处理"), isRoot: false, showsSync: false)
        .task(id: LedgerDocumentLoadKey(session)) { await load() }
        .sheet(item: $registering, onDismiss: { Task { await load() } }) { file in
            LedgerDocumentAddSheet(existing: file).ledgerPrivacyProtectedSheet()
        }
        .ledgerDocumentImporter($origin, busy: $busy) { result in
            guard let document = restoring else {
                if case let .success(picked) = result { picked.discard() }
                return
            }
            restoring = nil
            Task { await restore(document, with: result) }
        }
        .confirmationDialog("删除这条记录？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { document in
            Button("删除记录", role: .destructive) { Task { await remove(document) } }
                .accessibilityIdentifier("documents-missing-remove-confirm")
        } message: { document in
            Text("会从 \(document.sourceFile ?? "") 删掉「\(session.amountsVisible ? document.name : LedgerDocumentPresentation.hidingAmounts(document.name))」这条附件记录，相关交易保留。")
        }
    }

    @ViewBuilder private func content(_ snapshot: LedgerDocumentsSnapshot) -> some View {
        if !snapshot.unregistered.isEmpty {
            LedgerDocumentHeading(title: String(localized: "没有登记"), trailing: String(localized: "文件在 documents 里，账本没有记录"))
                .padding(.top, 28).padding(.bottom, LedgerSpace.tight)
            ForEach(snapshot.unregistered) { file in
                looseRow(file).overlay(alignment: .bottom) {
                    if file.id != snapshot.unregistered.last?.id { BalancedPalette.rule.frame(height: 0.5) }
                }
            }
        }
        if !snapshot.missing.isEmpty {
            LedgerDocumentHeading(title: String(localized: "找不到文件"), trailing: String(localized: "账本校验会报错"))
                .padding(.top, 28).padding(.bottom, LedgerSpace.tight)
            ForEach(snapshot.missing) { document in
                missingRow(document).overlay(alignment: .bottom) {
                    if document.id != snapshot.missing.last?.id { BalancedPalette.rule.frame(height: 0.5) }
                }
            }
        }
    }

    private func looseRow(_ file: LedgerUnregisteredDocument) -> some View {
        let name = (file.path as NSString).lastPathComponent
        return HStack(spacing: 14) {
            LedgerDocumentThumbnail(source: .ledger(path: file.path, bytes: file.bytes))
            VStack(alignment: .leading, spacing: 2) {
                Text(session.amountsVisible ? name : LedgerDocumentPresentation.hidingAmounts(name))
                    .balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                Text(looseDetail(file)).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if writable {
                Button { registering = file } label: { LedgerDocumentPill(title: String(localized: "登记")) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("登记 \(session.amountsVisible ? name : LedgerDocumentPresentation.hidingAmounts(name))")
                    .accessibilityIdentifier("documents-register-\(name)")
            }
        }
        .padding(.vertical, LedgerSpace.small)
    }

    private func looseDetail(_ file: LedgerUnregisteredDocument) -> String {
        guard let date = file.suggestedDate else { return String(localized: "文件名没有日期，需要补") }
        let day = LedgerDocumentPresentation.longDate(date)
        guard let account = file.suggestedAccount else { return day }
        return LedgerDocumentPresentation.accountLabel(account, labels: labels) + " · " + day
    }

    private func missingRow(_ document: LedgerDocument) -> some View {
        VStack(alignment: .leading, spacing: LedgerSpace.small) {
            HStack(alignment: .top, spacing: 14) {
                LedgerDocumentThumbnail(source: .init(document))
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.amountsVisible ? document.name : LedgerDocumentPresentation.hidingAmounts(document.name))
                        .balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    Text(LedgerDocumentPresentation.accountLabel(document.account, labels: labels) + " · "
                         + LedgerDocumentPresentation.longDate(document.date))
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    Text(session.amountsVisible ? document.path : LedgerDocumentPresentation.hidingAmounts(document.path))
                        .balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .padding(.top, LedgerSpace.tight)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            if writable {
                HStack(spacing: LedgerSpace.small) {
                    LedgerDocumentOriginMenu {
                        restoring = document
                        origin = $0
                    } label: {
                        LedgerDocumentPill(title: String(localized: "重新选择文件"), fill: BalancedPalette.sunken, expands: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("documents-missing-choose-\(document.name)")
                    if document.isWritten {
                        Button { removing = document } label: {
                            LedgerDocumentPill(title: String(localized: "删除这条记录"), fill: BalancedPalette.sunken, expands: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("documents-missing-remove-\(document.name)")
                    }
                }
            }
        }
        .padding(.vertical, LedgerSpace.medium)
    }

    private var done: some View {
        VStack(spacing: LedgerSpace.small) {
            Image(systemName: "checkmark").font(.system(size: 22)).foregroundStyle(BalancedPalette.ink).accessibilityHidden(true)
            Text("都处理好了").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 96)
        .accessibilityIdentifier("documents-attention-done")
    }

    private func load() async {
        guard session.phase == .ready, !session.privacyShielded else { return }
        do {
            snapshot = try await session.documents()
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func restore(_ document: LedgerDocument, with result: Result<LedgerPickedDocument, Error>) async {
        busy = true
        defer { busy = false }
        do {
            let picked = try result.get()
            defer { picked.discard() }
            try LedgerDocumentRestore.check(picked, for: document)
            try await session.restoreDocument(document, file: picked.url)
            errorMessage = nil
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ document: LedgerDocument) async {
        busy = true
        defer { busy = false }
        do {
            try await session.removeDocument(document, deletingFile: false)
            errorMessage = nil
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

enum LedgerDocumentRestore {
    /// The directive keeps its path, so a file of another type would open wrongly.
    static func check(_ picked: LedgerPickedDocument, for document: LedgerDocument) throws {
        let expected = LedgerDocumentFileName(path: document.path).fileExtension.lowercased()
        let chosen = picked.url.pathExtension.lowercased()
        let same = expected == chosen || Set([expected, chosen]) == ["jpg", "jpeg"]
            || Set([expected, chosen]) == ["heic", "heif"] || Set([expected, chosen]) == ["tif", "tiff"]
        guard same else { throw LedgerDocumentRestoreError.otherType(expected: expected, chosen: chosen) }
    }
}

enum LedgerDocumentRestoreError: LocalizedError {
    case otherType(expected: String, chosen: String)

    var errorDescription: String? {
        switch self {
        case let .otherType(expected, chosen):
            String(localized: "这条记录要的是 \(expected.uppercased()) 文件，选的是 \(chosen.uppercased())。请换一个，或删除记录后重新添加。")
        }
    }
}
