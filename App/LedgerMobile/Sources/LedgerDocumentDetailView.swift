import PDFKit
import QuickLook
import SwiftUI

/// One document: its preview, the transactions that share its link, and the
/// account, date and tags its directive carries.
struct LedgerDocumentDetailView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    @State private var document: LedgerDocument
    @State private var file: URL?
    @State private var fileError: String?
    @State private var transactions: [String: LedgerTransaction] = [:]
    @State private var editing: LedgerDocumentField?
    @State private var fullScreen: URL?
    @State private var origin: LedgerDocumentOrigin?
    @State private var removalPresented = false
    @State private var busy = false
    @State private var leaving = false
    @State private var errorMessage: String?

    init(document: LedgerDocument) { _document = State(initialValue: document) }

    private var writable: Bool { !session.isReadOnlyLedger }
    private var editable: Bool { writable && document.isWritten && !busy }
    private var name: String { shown(document.name) }

    private func shown(_ text: String) -> String {
        session.amountsVisible ? text : LedgerDocumentPresentation.hidingAmounts(text)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let errorMessage {
                    StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.bottom, LedgerSpace.medium)
                }
                previewPanel
                if !document.transactions.isEmpty { related }
                LedgerDocumentFieldsCard(
                    values: LedgerDocumentValues(account: document.account, date: document.date, tags: document.tags),
                    tagNote: String(localized: "也出现在同名标签的事件里"), editable: editable) { editing = $0 }
                    .padding(.top, LedgerSpace.card)
                source
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.top, 6)
            .padding(.bottom, 24)
        }
        .background(BalancedPalette.page)
        .overlay { if busy { ProgressView().controlSize(.large) } }
        .accessibilityIdentifier("documents-detail")
        .terminalPageChrome(name, isRoot: false, showsSync: false, actions: AnyView(actions))
        .task(id: LedgerDocumentLoadKey(session)) {
            await load()
            await loadTransactions()
        }
        .quickLookPreview($fullScreen)
        .onChange(of: session.privacyShielded) { _, shielded in if shielded { fullScreen = nil } }
        .onChange(of: session.amountsVisible) { _, visible in if !visible { fullScreen = nil } }
        .sheet(item: $editing) { field in
            LedgerDocumentFieldSheet(field: field, values: LedgerDocumentValues(account: document.account, date: document.date,
                                                                                tags: document.tags)) { changed in
                Task { await update(changed) }
            }
            .ledgerPrivacyProtectedSheet()
        }
        .ledgerDocumentImporter($origin, busy: $busy) { result in Task { await restore(result) } }
        .confirmationDialog("移除「\(name)」？", isPresented: $removalPresented, titleVisibility: .visible) {
            Button("只移除记录，保留文件", role: .destructive) { Task { await remove(deletingFile: false) } }
                .accessibilityIdentifier("documents-remove-record")
            if document.exists {
                Button("移除记录并删除文件", role: .destructive) { Task { await remove(deletingFile: true) } }
                    .accessibilityIdentifier("documents-remove-file")
            }
        } message: {
            Text("保留的文件会留在 documents 文件夹里，之后可以在「待处理」重新登记。")
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 0) {
            if let file {
                ShareLink(item: file) { icon("square.and.arrow.up") }
                    .accessibilityLabel("分享附件")
                    .accessibilityIdentifier("documents-share")
            }
            if writable, document.isWritten {
                Menu {
                    if !document.exists {
                        Menu("重新选择文件") {
                            ForEach(LedgerDocumentOrigin.available) { choice in
                                Button(choice.title, systemImage: choice.systemImage) { origin = choice }
                            }
                        }
                    }
                    Button("移除附件", systemImage: "trash", role: .destructive) { removalPresented = true }
                        .accessibilityIdentifier("documents-remove")
                } label: { icon("ellipsis") }
                    .disabled(busy)
                    .accessibilityLabel("更多操作")
                    .accessibilityIdentifier("documents-more")
            }
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 16)).frame(width: 44, height: 44)
            .foregroundStyle(BalancedPalette.ink)
            .contentShape(Rectangle())
    }

    // MARK: Preview

    private var previewPanel: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if !document.exists {
                    note("exclamationmark.circle", String(localized: "找不到文件"), color: BalancedPalette.expense)
                } else if !session.amountsVisible {
                    VStack(spacing: LedgerSpace.small) {
                        note("eye.slash", String(localized: "金额已隐藏，附件内容也不显示"), color: BalancedPalette.meta)
                        Button("显示金额") { session.toggleAmounts() }.buttonStyle(.balanced(.quiet))
                            .accessibilityIdentifier("documents-reveal")
                    }
                } else if let file {
                    LedgerDocumentFilePreview(url: file, kind: document.kind)
                        .padding(LedgerSpace.card)
                        .accessibilityLabel(String(localized: "\(name) 的预览"))
                } else if let fileError {
                    note("exclamationmark.circle", fileError, color: BalancedPalette.expense)
                } else {
                    LedgerLoadingView(title: String(localized: "正在读取文件"), layout: .page)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if document.exists, session.amountsVisible, let file {
                Button { fullScreen = file } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 14, weight: .medium))
                        .foregroundStyle(BalancedPalette.ink)
                        .frame(width: 44, height: 44)
                        .background(BalancedPalette.page, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(LedgerSpace.medium)
                .accessibilityLabel("全屏查看")
                .accessibilityIdentifier("documents-full-screen")
            }
        }
        .frame(height: 300)
        .background(LedgerCardPalette.well)
        .clipShape(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
    }

    private func note(_ symbol: String, _ text: String, color: Color) -> some View {
        VStack(spacing: LedgerSpace.small) {
            Image(systemName: symbol).font(.system(size: 22)).accessibilityHidden(true)
            Text(text).balancedFont(size: LedgerType.note).multilineTextAlignment(.center)
        }
        .foregroundStyle(color)
        .padding(LedgerSpace.page)
    }

    // MARK: Relations

    private var related: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.small) {
            LedgerDocumentHeading(title: String(localized: "关联交易"),
                                  trailing: document.transactions.count > 1 ? String(localized: "\(document.transactions.count) 笔") : nil)
                .padding(.bottom, LedgerSpace.tight)
            ForEach(document.transactions) { reference in
                if let transaction = transactions[reference.id] {
                    NavigationLink { TransactionDetailView(transaction: transaction) } label: {
                        LedgerDocumentTransactionCard(transaction: transaction)
                    }
                    .buttonStyle(LedgerCardPressStyle(cornerRadius: LedgerRound.card))
                    .accessibilityIdentifier("documents-transaction-\(reference.id)")
                } else {
                    LedgerCard {
                        LedgerCardRow(systemImage: nil,
                                      title: [reference.payee, reference.narration].first { !$0.isEmpty } ?? String(localized: "未命名交易"),
                                      detail: LedgerDocumentPresentation.longDate(reference.date)) { EmptyView() }
                    }
                }
            }
        }
        .padding(.top, 28)
    }

    private var source: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.tight) {
            Text(shown(document.path) + (document.bytes.map { " · " + LedgerDocumentPresentation.size($0) } ?? ""))
                .balancedMono(size: LedgerType.note)
                .textSelection(.enabled)
            if !document.isWritten {
                Text("由 option \"documents\" 自动收录，没有单独的记录，所以不能在这里修改。").balancedFont(size: LedgerType.note)
            }
        }
        .foregroundStyle(BalancedPalette.meta)
        .padding(.horizontal, LedgerSpace.card)
        .padding(.top, LedgerSpace.card)
    }

    // MARK: Work

    private func load() async {
        guard session.phase == .ready, !session.privacyShielded else { return }
        do {
            let snapshot = try await session.documents()
            guard let current = LedgerDocumentPresentation.current(document, in: snapshot) else { leave(); return }
            document = current
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
        await loadFile()
    }

    private func loadFile() async {
        guard document.exists else { file = nil; return }
        do {
            file = try await session.documentFile(path: document.path)
            fileError = nil
        } catch is CancellationError {
        } catch {
            file = nil
            fileError = error.localizedDescription
        }
    }

    /// One after another: the session reads a single transaction at a time.
    private func loadTransactions() async {
        for reference in document.transactions.prefix(20) {
            guard let found = try? await session.localTransactionDetail(source: reference.source), !Task.isCancelled else { continue }
            transactions[reference.id] = found
        }
    }

    private func update(_ values: LedgerDocumentValues) async {
        await write {
            try await session.updateDocument(document, date: values.date, account: values.account, tags: values.tags)
            await load()
        }
    }

    private func restore(_ result: Result<LedgerPickedDocument, Error>) async {
        await write {
            let picked = try result.get()
            defer { picked.discard() }
            try LedgerDocumentRestore.check(picked, for: document)
            try await session.restoreDocument(document, file: picked.url)
            await load()
        }
    }

    private func remove(deletingFile: Bool) async {
        await write {
            try await session.removeDocument(document, deletingFile: deletingFile)
            leave()
        }
    }

    /// Once: the read after a removal also finds the document gone.
    private func leave() {
        guard !leaving else { return }
        leaving = true
        dismiss()
    }

    private func write(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await work()
            errorMessage = nil
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
            LedgerFeedback.error()
        }
    }
}

/// The file itself, fitted into the panel: PDF pages scroll, a photo is drawn
/// at screen size, and anything else shows its Quick Look thumbnail.
private struct LedgerDocumentFilePreview: View {
    let url: URL
    let kind: LedgerDocumentKind
    @State private var image: UIImage?

    var body: some View {
        Group {
            switch kind {
            case .pdf: LedgerDocumentPDFView(url: url)
            case .image:
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else {
                    LedgerLoadingView(title: String(localized: "正在读取文件"), layout: .page)
                }
            case .table, .other:
                LedgerDocumentThumbnail(source: .picked(url), width: 200, height: 260, cornerRadius: 9)
            }
        }
        .task(id: url) {
            guard kind == .image else { return }
            let url = url
            image = await Task.detached(priority: .userInitiated) {
                (try? Data(contentsOf: url, options: .mappedIfSafe))
                    .flatMap { LedgerAgentAttachments.downscaledImage($0) }
                    .map { UIImage(cgImage: $0.cgImage) }
            }.value
        }
    }
}

private struct LedgerDocumentPDFView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .clear
        view.pageShadowsEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        context.coordinator.loading?.cancel()
        context.coordinator.loading = Task { [weak view] in
            let data = await Task.detached(priority: .userInitiated) { [url] in try? Data(contentsOf: url, options: .mappedIfSafe) }.value
            guard !Task.isCancelled, let view, let data else { return }
            view.document = PDFDocument(data: data)
            view.autoScales = true
        }
    }

    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) { coordinator.loading?.cancel() }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        var url: URL?
        var loading: Task<Void, Never>?
    }
}
