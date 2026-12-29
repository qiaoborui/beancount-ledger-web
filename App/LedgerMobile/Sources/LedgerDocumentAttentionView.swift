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
        LedgerUIFormPage(style: Self.style, identifier: "documents-attention-list",
                         sections: [LedgerUIFormSection(id: "documents", items: items)], host: { id in AnyView(hosted(id)) })
        .allowsHitTesting(!busy)
        .ledgerToast(snapshot == nil ? nil : errorMessage) { errorMessage = nil }
        .background(BalancedPalette.page.ignoresSafeArea())
        .overlay { if busy { ProgressView().controlSize(.large) } }
        .terminalPageChrome(String(localized: "待处理"), isRoot: false, showsSync: false)
        .task(id: LedgerDocumentLoadKey(session)) {
            // The sheet's own change shows once it is away (`onDismiss`), not under it.
            if registering == nil { await load() }
        }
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

    private static var style: LedgerUIFormStyle {
        var style = LedgerUIFormStyle.page
        style.top = 0
        return style
    }

    private func shown(_ text: String) -> String { session.amountsVisible ? text : LedgerDocumentPresentation.hidingAmounts(text) }

    private var items: [LedgerUIFormItem] {
        guard let snapshot, !session.privacyShielded else { return [.hosted(id: errorMessage == nil ? "loading" : "error")] }
        guard snapshot.attentionCount > 0 else {
            return [.content(id: "done", LedgerUIDocumentNothing(id: "documents-attention-done", emblem: .check, title: String(localized: "都处理好了")))]
        }
        var items: [LedgerUIFormItem] = []
        if !snapshot.unregistered.isEmpty {
            items.append(.content(id: "loose", LedgerUIDocumentHeading(
                title: String(localized: "没有登记"), trailing: String(localized: "文件在 documents 里，账本没有记录"))))
            items += snapshot.unregistered.map { loose($0, last: $0.id == snapshot.unregistered.last?.id) }
        }
        if !snapshot.missing.isEmpty {
            items.append(.content(id: "missing", LedgerUIDocumentHeading(
                title: String(localized: "找不到文件"), trailing: String(localized: "账本校验会报错"))))
            items += snapshot.missing.map { lost($0, last: $0.id == snapshot.missing.last?.id) }
        }
        return items
    }

    @ViewBuilder private func hosted(_ id: String) -> some View {
        if id == "error" {
            EventReportErrorPanel(title: String(localized: "附件没有读出来"), detail: errorMessage ?? "",
                                  action: String(localized: "重试")) { Task { await load() } }
        } else {
            LedgerLoadingView(title: String(localized: "正在读取附件"))
        }
    }

    private func loose(_ file: LedgerUnregisteredDocument, last: Bool) -> LedgerUIFormItem {
        let name = (file.path as NSString).lastPathComponent
        return .content(id: "loose-" + file.id, LedgerUIDocumentLoose(
            id: name, paper: LedgerUIDocumentPaper(.ledger(file.file), in: session), name: shown(name), detail: looseDetail(file), ruled: !last,
            register: writable ? LedgerUIFormAction { registering = file } : nil))
    }

    private func looseDetail(_ file: LedgerUnregisteredDocument) -> String {
        guard let date = file.suggestedDate else { return String(localized: "文件名没有日期，需要补") }
        let day = LedgerDocumentPresentation.longDate(date)
        guard let account = file.suggestedAccount else { return day }
        return LedgerDocumentPresentation.accountLabel(account, labels: labels) + " · " + day
    }

    private func lost(_ document: LedgerDocument, last: Bool) -> LedgerUIFormItem {
        .content(id: "missing-" + document.id, LedgerUIDocumentLost(
            id: document.name, paper: LedgerUIDocumentPaper(.init(document), in: session), name: shown(document.name),
            detail: LedgerDocumentPresentation.accountLabel(document.account, labels: labels) + " · " + LedgerDocumentPresentation.longDate(document.date),
            path: shown(document.path), ruled: !last,
            choose: writable ? LedgerUIFormAction { source in
                restoring = document
                origin = source
            } : nil,
            remove: writable && document.isWritten ? LedgerUIFormAction { removing = document } : nil))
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
