import SwiftUI

/// 添加附件: a picked file, the transaction it belongs to, where it is filed,
/// and the exact text that goes into the ledger. Registering a file already in
/// the documents folder is the same page without the file choice.
struct LedgerDocumentAddSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let base: LedgerDocumentDraft?
    private let existing: LedgerUnregisteredDocument?
    private let firstOrigin: LedgerDocumentOrigin?
    private let onAdded: () -> Void

    private enum Relation { case suggested, chosen, none }

    @State private var origin: LedgerDocumentOrigin?
    @State private var started = false
    @State private var file: LedgerPickedDocument?
    @State private var importing = false
    @State private var name: String
    @State private var values: LedgerDocumentValues
    /// Fields the user (or the page this came from) set: suggestions leave them alone.
    @State private var settled: Set<LedgerDocumentField>
    @State private var relation = Relation.suggested
    @State private var transaction: LedgerTransaction?
    @State private var recognizedAmount: Int?
    @State private var reading = false
    /// Whether the file itself said the date; a transaction then does not change it.
    @State private var fileHasDate = false
    @State private var editing: LedgerDocumentField?
    @State private var choosingTransaction = false
    @State private var preview: Shown?
    @State private var previewError: String?
    @State private var saving = false
    @State private var errorMessage: String?

    /// The text on screen and the draft it was made from.
    private struct Shown: Equatable {
        let draft: LedgerDocumentDraft
        let text: LedgerDocumentWritePreview
    }

    init(origin: LedgerDocumentOrigin, base: LedgerDocumentDraft? = nil, onAdded: @escaping () -> Void = {}) {
        self.init(base: base, existing: nil, origin: origin, onAdded: onAdded)
    }

    init(existing: LedgerUnregisteredDocument, onAdded: @escaping () -> Void = {}) {
        self.init(base: nil, existing: existing, origin: nil, onAdded: onAdded)
    }

    private init(base: LedgerDocumentDraft?, existing: LedgerUnregisteredDocument?, origin: LedgerDocumentOrigin?,
                 onAdded: @escaping () -> Void) {
        self.base = base
        self.existing = existing
        firstOrigin = origin
        self.onAdded = onAdded
        let values = LedgerDocumentValues(account: base?.account ?? existing?.suggestedAccount ?? "",
                                          date: base?.date ?? existing?.suggestedDate ?? "", tags: base?.tags ?? [])
        var settled: Set<LedgerDocumentField> = []
        if !values.account.isEmpty { settled.insert(.account) }
        if !values.tags.isEmpty { settled.insert(.tags) }
        if existing?.suggestedDate != nil { settled.insert(.date) }
        _name = State(initialValue: existing.map { LedgerDocumentFileName(path: $0.path).name } ?? base?.name ?? "")
        _values = State(initialValue: values)
        _settled = State(initialValue: settled)
    }

    private var hasFile: Bool { file != nil || existing != nil }
    private var fileExtension: String {
        LedgerDocumentFileName(path: existing?.path ?? file?.url.path ?? "").fileExtension
    }
    private var bytes: Int { existing?.bytes ?? file?.bytes ?? 0 }
    private var transactionSource: TransactionSource? {
        relation == .none ? nil : transaction?.source ?? base?.transaction
    }

    private var draft: LedgerDocumentDraft? {
        let clean = LedgerDocumentFileName.sanitized(name)
        guard hasFile, !clean.isEmpty, !values.account.isEmpty, !values.date.isEmpty else { return nil }
        return LedgerDocumentDraft(name: clean, fileExtension: fileExtension, account: values.account, date: values.date,
                                   tags: values.tags, transaction: transactionSource)
    }

    private var ready: Bool { draft != nil && preview?.draft == draft && !saving }

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(margin: LedgerSpace.page, top: LedgerSpace.medium, bottom: LedgerSpace.medium, parts: parts, dock: dock, docks: true,
                                 host: { id in AnyView(hosted(id)) })
                .ledgerAdaptivePageWidth()
                .allowsHitTesting(!saving)
                .background(BalancedPalette.page.ignoresSafeArea())
                .ledgerToast($errorMessage)
            .navigationTitle(existing == nil ? "添加附件" : "登记附件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        file?.discard()
                        dismiss()
                    } label: { Image(systemName: "xmark") }
                        .disabled(saving)
                        .accessibilityLabel("取消")
                        .accessibilityIdentifier("documents-add-cancel")
                }
            }
        }
        .tint(BalancedPalette.ink)
        .interactiveDismissDisabled(saving || file != nil)
        .ledgerDocumentImporter($origin, busy: $importing, onPick: picked)
        .task { await start() }
        .task(id: draft) { await refreshPreview() }
        .sheet(item: $editing) { field in
            LedgerDocumentFieldSheet(field: field, values: values) { changed in
                settled.insert(field)
                values = changed
            }
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $choosingTransaction) {
            LedgerDocumentTransactionPicker(selected: transactionSource) { choose($0) }.ledgerPrivacyProtectedSheet()
        }
        .accessibilityIdentifier("documents-add-sheet")
    }

    // MARK: Pieces

    private var parts: [LedgerUICardPart] {
        guard hasFile else {
            guard !importing else { return [.hosted(id: "importing")] }
            return [.content(id: "choose", LedgerUIDocumentOffer(
                id: "documents-add-choose", title: String(localized: "选择文件"), detail: String(localized: "PDF、图片、表格等，最大 25 MB"),
                large: large, choose: LedgerUIFormAction { origin = $0 }))]
        }
        let source = existing.map { LedgerDocumentFileSource.ledger($0.file) } ?? .picked(file?.url ?? URL(fileURLWithPath: "/"))
        let chosen = LedgerUICardPart.content(id: "file", LedgerUIDocumentChosen(
            paper: LedgerUIDocumentPaper(source, in: session), name: name, detail: fileDetail,
            rename: existing == nil ? LedgerUIFormAction { name = $0 } : nil, replace: existing == nil ? LedgerUIFormAction { origin = $0 } : nil))
        return [chosen] + relationParts + [
            .content(id: "fields", LedgerUIDocumentFields(values, in: session, editable: true, large: large) { editing = $0 }, gap: LedgerSpace.section),
            .content(id: "writing", LedgerUIDocumentWriting(state: writing, stale: preview != nil && preview?.draft != draft), gap: LedgerSpace.card),
        ]
    }

    private var large: Bool { dynamicTypeSize.isAccessibilitySize }

    private func hosted(_ id: String) -> some View {
        LedgerLoadingView(title: id == "importing" ? String(localized: "正在读取文件") : String(localized: "正在识别金额和日期"))
    }

    private var fileDetail: String {
        let kind = LedgerDocumentKind(fileExtension: fileExtension)
        let type = kind == .other && !fileExtension.isEmpty ? fileExtension.uppercased() : kind.title
        return type + " · " + LedgerDocumentPresentation.size(bytes)
    }

    private var relationParts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = [.content(id: "relation", LedgerUIDocumentHeading(
            title: String(localized: "关联交易"), trailing: relationNote, bottom: LedgerSpace.small, side: 0))]
        if let transaction, relation != .none {
            parts.append(.content(id: "transaction", LedgerUIDocumentTransaction(
                transaction, id: "documents-add-transaction", in: session, selected: true, large: large)))
        } else if transactionSource != nil {
            parts.append(.content(id: "opened", LedgerUIFormWords(
                text: String(localized: "会关联到打开的这笔交易"), token: .ink, insets: .zero, size: LedgerType.body)))
        }
        if reading { parts.append(.hosted(id: "reading")) }
        parts.append(.content(id: "choose-transaction", LedgerUIDocumentLine(
            id: "documents-add-choose-transaction",
            title: transactionSource == nil ? String(localized: "选择交易，或只挂在账户上") : String(localized: "选其他交易，或只挂在账户上"),
            tap: LedgerUIFormAction { choosingTransaction = true })))
        return parts
    }

    private var relationNote: String? {
        guard relation == .suggested, transaction != nil, let recognizedAmount else {
            return transactionSource == nil && !reading ? String(localized: "没有关联") : nil
        }
        guard session.amountsVisible, let transaction else { return String(localized: "按识别出的金额找到") }
        let amount = MoneyText.format(minorUnits: recognizedAmount, currency: TransactionPresentation(transaction: transaction).currency)
        return String(localized: "按识别出的 \(amount) 找到")
    }

    private var writing: LedgerUIDocumentWriting.State {
        guard let shown = preview else { return previewError.map { LedgerUIDocumentWriting.State.failed($0) } ?? .waiting(missingFieldNote) }
        let also = shown.text.addedLink.map { link -> String in
            let caret = link.hasPrefix("^") ? link : "^" + link
            guard let transaction else { return String(localized: "这笔交易也会加上 \(caret)") }
            return String(localized: "「\(TransactionPresentation(transaction: transaction).title)」这笔交易也会加上 \(caret)")
        }
        return .text(into: shown.text.sourceFile, directive: directive(shown.text), also: also)
    }

    private var missingFieldNote: String {
        if LedgerDocumentFileName.sanitized(name).isEmpty { return String(localized: "填好名称后，这里会显示写入账本的内容。") }
        if values.account.isEmpty { return String(localized: "选好账户后，这里会显示写入账本的内容。") }
        if values.date.isEmpty { return String(localized: "选好日期后，这里会显示写入账本的内容。") }
        return String(localized: "正在生成写入内容")
    }

    private func directive(_ text: LedgerDocumentWritePreview) -> String {
        session.amountsVisible ? text.directive : LedgerDocumentPresentation.hidingAmounts(text.directive)
    }

    private var dock: LedgerUICardDock? {
        guard hasFile else { return nil }
        return LedgerUICardDock(id: "documents-add-save", title: existing == nil ? String(localized: "添加到账本") : String(localized: "登记到账本"),
                                enabled: ready, busy: saving, fades: true, tap: LedgerUIFormAction { Task { await save() } })
    }

    // MARK: Work

    private func start() async {
        guard !started else { return }
        started = true
        LedgerDocumentIntake.discardLeftovers()
        if let source = base?.transaction { transaction = await openedTransaction(source) }
        if let existing {
            guard let url = try? await session.documentFile(path: existing.path) else { return }
            await read(url)
        } else {
            origin = firstOrigin
        }
    }

    private func openedTransaction(_ source: TransactionSource) async -> LedgerTransaction? {
        if case let .visible(known) = session.transactionResolution(for: source) { return known }
        return try? await session.localTransactionDetail(source: source)
    }

    private func picked(_ result: Result<LedgerPickedDocument, Error>) {
        switch result {
        case let .failure(error):
            // Closing a picker is not a failure.
            if (error as? CocoaError)?.code != .userCancelled, !(error is CancellationError) {
                errorMessage = error.localizedDescription
            }
        case let .success(picked):
            errorMessage = nil
            file?.discard()
            file = picked
            let parts = LedgerDocumentFileName(path: picked.url.path)
            name = parts.name
            fileHasDate = parts.date != nil
            if !settled.contains(.date) {
                values.date = parts.date ?? base?.date ?? LedgerDateRange.today(now: session.now)
            }
            Task { await read(picked.url) }
        }
    }

    /// Finds the file's transaction by the total and the day printed on it.
    /// Opened from a transaction there is nothing to look for.
    private func read(_ url: URL) async {
        guard base?.transaction == nil, relation == .suggested else { return }
        transaction = nil
        recognizedAmount = nil
        reading = true
        var facts = await LedgerDocumentIntake.read(url)
        guard existing != nil || file?.url == url else { return }
        defer { reading = false }
        if facts.date == nil { facts.date = LedgerDocumentFileName(path: url.path).date }
        fileHasDate = facts.date != nil
        if let date = facts.date, !settled.contains(.date) { values.date = date }
        guard !facts.amounts.isEmpty else { return }
        let rows = await candidates(facts)
        guard existing != nil || file?.url == url, relation == .suggested,
              let found = LedgerDocumentPresentation.suggestion(facts, in: rows) else { return }
        recognizedAmount = found.amount
        relate(to: found.transaction)
    }

    private func candidates(_ facts: LedgerDocumentFacts) async -> [LedgerTransaction] {
        var filters = LedgerGlobalSearchFilters()
        var query = ""
        if let date = facts.date, let days = LedgerDocumentPresentation.searchDays(around: date) {
            filters.startDate = days.start
            filters.endDate = days.end
        } else if let amount = facts.amounts.first {
            query = String(format: "%.2f", Double(amount) / 100)
        }
        let window = try? await session.localGlobalSearchWindow(query: query, scope: .transactions, filters: filters,
                                                                limits: .init(rows: 1_000))
        return window?.result.transactions ?? []
    }

    /// Takes over what the transaction says about fields nobody has set.
    private func relate(to found: LedgerTransaction) {
        transaction = found
        if !settled.contains(.account), let account = LedgerDocumentPresentation.account(for: found) { values.account = account }
        if !settled.contains(.date), !fileHasDate { values.date = found.date }
        if !settled.contains(.tags) { values.tags = found.tags ?? [] }
    }

    private func choose(_ found: LedgerTransaction?) {
        reading = false
        guard let found else {
            relation = .none
            transaction = nil
            return
        }
        relation = .chosen
        relate(to: found)
    }

    private func refreshPreview() async {
        guard let draft else { preview = nil; previewError = nil; return }
        guard preview?.draft != draft else { return }
        do {
            // Typing a name changes the draft on every key.
            try await Task.sleep(for: .milliseconds(250))
            let text = try await session.previewDocument(draft, existing: existing)
            try Task.checkCancellation()
            preview = Shown(draft: draft, text: text)
            previewError = nil
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            preview = nil
            previewError = error.localizedDescription
        }
    }

    private func save() async {
        guard ready, let draft else { return }
        LedgerUI.endEditing()
        saving = true
        defer { saving = false }
        do {
            if let existing {
                try await session.registerDocument(draft, existing: existing)
            } else if let file {
                try await session.addDocument(draft, file: file.url)
            }
            file?.discard()
            LedgerFeedback.light()
            onAdded()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            LedgerFeedback.error()
        }
    }
}

/// Picks the transaction a document belongs to, or none.
private struct LedgerDocumentTransactionPicker: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let selected: TransactionSource?
    let onChoose: (LedgerTransaction?) -> Void

    @State private var query = ""
    @State private var rows: [LedgerTransaction]?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            LedgerUIFormPage(style: Self.style, sections: [LedgerUIFormSection(id: "transactions", items: items)], host: { id in AnyView(hosted(id)) })
                .ledgerAdaptivePageWidth()
                .background(BalancedPalette.page.ignoresSafeArea())
            .navigationTitle("选择交易")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .tint(BalancedPalette.ink)
        .task(id: query) { await search() }
    }

    private static var style: LedgerUIFormStyle {
        var style = LedgerUIFormStyle.page
        style.top = LedgerSpace.page
        style.foot = LedgerSpace.page
        return style
    }

    /// Under each, the room to the next.
    private static let insets = NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page, bottom: LedgerSpace.small, trailing: LedgerSpace.page)

    private var items: [LedgerUIFormItem] {
        var items: [LedgerUIFormItem] = [
            .content(id: "search", LedgerUIEventSearch(
                identifier: "documents-transaction-search", placeholder: String(localized: "搜索商户、备注、账户或金额"), text: query, height: 40,
                inset: LedgerSpace.medium, side: LedgerSpace.page, clears: true, begins: false, bottom: LedgerSpace.small,
                change: LedgerUIFormAction { query = $0 })),
            .content(id: "none", LedgerUIDocumentUnrelated(chosen: selected == nil, large: dynamicTypeSize.isAccessibilitySize, insets: Self.insets,
                                                           tap: LedgerUIFormAction { finish(nil) })),
        ]
        guard let rows else { return items + [.hosted(id: errorMessage == nil ? "loading" : "error")] }
        if rows.isEmpty {
            items.append(.content(id: "no-match", LedgerUIFormWords(
                text: String(localized: "没有匹配的交易"), insets: NSDirectionalEdgeInsets(top: LedgerSpace.section, leading: LedgerSpace.page, bottom: 0,
                                                                                   trailing: LedgerSpace.page), size: LedgerType.body, centered: true)))
        }
        items += rows.map { row in
            LedgerUIFormItem.content(id: "row-" + row.id, LedgerUIDocumentTransaction(
                row, id: "documents-transaction-row", in: session, selected: row.source == selected, large: dynamicTypeSize.isAccessibilitySize,
                insets: Self.insets) { finish(row) })
        }
        if rows.count == 100 {
            items.append(.content(id: "more", LedgerUIFormWords(
                text: String(localized: "只显示最近 100 笔，可以搜索更早的交易。"),
                insets: NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page + LedgerSpace.card, bottom: 0, trailing: LedgerSpace.page + LedgerSpace.card))))
        }
        return items
    }

    @ViewBuilder private func hosted(_ id: String) -> some View {
        if id == "error" {
            EventReportErrorPanel(title: String(localized: "交易没有读出来"), detail: errorMessage ?? "",
                                  action: String(localized: "重试")) { Task { await search() } }
        } else {
            LedgerLoadingView(title: String(localized: "正在读取交易"))
        }
    }

    private func finish(_ transaction: LedgerTransaction?) {
        onChoose(transaction)
        dismiss()
    }

    private func search() async {
        do {
            if rows != nil { try await Task.sleep(for: .milliseconds(250)) }
            let window = try await session.localGlobalSearchWindow(query: query, scope: .transactions, filters: .init())
            try Task.checkCancellation()
            rows = window.result.transactions
            errorMessage = nil
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            rows = nil
            errorMessage = error.localizedDescription
        }
    }
}
