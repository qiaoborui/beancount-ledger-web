import QuickLook
import SwiftUI

/// One document: its preview, the transactions that share its link, and the
/// account, date and tags its directive carries.
struct LedgerDocumentDetailView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var document: LedgerDocument
    @State private var file: URL?
    @State private var fileError: String?
    @State private var transactions: [String: LedgerTransaction] = [:]
    @State private var opened: LedgerTransaction?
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
        LedgerUICardFormPage(identifier: "documents-detail", margin: LedgerSpace.page, top: 6, bottom: 24, parts: parts)
        .ledgerToast($errorMessage)
        .overlay { if busy { ProgressView().controlSize(.large) } }
        .terminalPageChrome(name, isRoot: false, showsSync: false, actions: AnyView(actions))
        .task(id: LedgerDocumentLoadKey(session)) {
            await load()
            await loadTransactions()
        }
        .modifier(LedgerDocumentPush(value: $opened) { TransactionDetailView(transaction: $0) })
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

    // MARK: Parts

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = [.content(id: "preview", LedgerUIDocumentPanel(
            state: preview, name: name, session: session, reveal: LedgerUIFormAction { session.toggleAmounts() },
            enlarge: LedgerUIFormAction { fullScreen = $0 }))]
        if !document.transactions.isEmpty { parts += related }
        parts.append(.content(id: "fields", LedgerUIDocumentFields(
            LedgerDocumentValues(account: document.account, date: document.date, tags: document.tags), in: session,
            tagNote: String(localized: "也出现在同名标签的事件里"), editable: editable, large: dynamicTypeSize.isAccessibilitySize) { editing = $0 },
            gap: LedgerSpace.card))
        let sides = NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card)
        parts.append(.content(id: "path", LedgerUIFormWords(
            text: shown(document.path) + (document.bytes.map { " · " + LedgerDocumentPresentation.size($0) } ?? ""),
            mono: true, selectable: true, insets: sides), gap: LedgerSpace.card))
        if !document.isWritten {
            parts.append(.content(id: "unwritten", LedgerUIFormWords(
                text: String(localized: "由 option \"documents\" 自动收录，没有单独的记录，所以不能在这里修改。"), insets: sides), gap: LedgerSpace.tight))
        }
        return parts
    }

    private var preview: LedgerUIDocumentPanel.State {
        if !document.exists { return .lost }
        if !session.amountsVisible { return .hidden }
        if let file { return .file(file, document.kind) }
        return fileError.map { LedgerUIDocumentPanel.State.failed($0) } ?? .loading
    }

    private var related: [LedgerUICardPart] {
        let count = document.transactions.count
        let heading = LedgerUICardPart.content(id: "related", LedgerUIDocumentHeading(
            title: String(localized: "关联交易"), trailing: count > 1 ? String(localized: "\(count) 笔") : nil,
            bottom: LedgerSpace.medium, side: 0))
        return [heading] + document.transactions.enumerated().map { index, reference -> LedgerUICardPart in
            let id = "documents-transaction-" + reference.id, gap = index == 0 ? 0 : LedgerSpace.small
            guard let transaction = transactions[reference.id] else {
                return .card(id: id, [.entry(LedgerUICardEntry(
                    id: "unread-" + reference.id,
                    title: [reference.payee, reference.narration].first { !$0.isEmpty } ?? String(localized: "未命名交易"),
                    detail: LedgerDocumentPresentation.longDate(reference.date)))], gap: gap)
            }
            return .content(id: id, LedgerUIDocumentTransaction(
                transaction, id: id, in: session, large: dynamicTypeSize.isAccessibilitySize) { opened = transaction }, gap: gap)
        }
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
