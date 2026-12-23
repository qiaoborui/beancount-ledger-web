import SwiftUI

/// 添加附件: a picked file, the transaction it belongs to, where it is filed,
/// and the exact text that goes into the ledger. Registering a file already in
/// the documents folder is the same page without the file choice.
struct LedgerDocumentAddSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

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
    @FocusState private var nameFocused: Bool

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
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let errorMessage {
                        StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.bottom, LedgerSpace.medium)
                    }
                    fileRow
                    if hasFile {
                        relationSection
                        LedgerDocumentFieldsCard(values: values, editable: true) { editing = $0 }
                            .padding(.top, LedgerSpace.section)
                        previewCard.padding(.top, LedgerSpace.card)
                    }
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.vertical, LedgerSpace.medium)
                .ledgerAdaptivePageWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(saving)
            .background(BalancedPalette.page)
            .safeAreaInset(edge: .bottom) { if hasFile { saveButton } }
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

    @ViewBuilder private var fileRow: some View {
        if hasFile {
            HStack(spacing: 14) {
                LedgerDocumentThumbnail(source: existing.map { .ledger(path: $0.path, bytes: $0.bytes) }
                                            ?? .picked(file?.url ?? URL(fileURLWithPath: "/")),
                                        width: 56, height: 70, cornerRadius: 9)
                VStack(alignment: .leading, spacing: 2) {
                    if existing == nil {
                        TextField("附件名称", text: $name)
                            .balancedFont(size: LedgerType.body, weight: .medium)
                            .foregroundStyle(BalancedPalette.ink)
                            .focused($nameFocused)
                            .submitLabel(.done)
                            .frame(minHeight: 32)
                            .accessibilityLabel("附件名称")
                            .accessibilityIdentifier("documents-add-name")
                    } else {
                        Text(name).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    }
                    Text(fileDetail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if existing == nil {
                    LedgerDocumentOriginMenu { origin = $0 } label: { LedgerDocumentPill(title: String(localized: "更换")) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("documents-add-replace")
                }
            }
        } else if importing {
            EventReportLoadingPanel(title: String(localized: "正在读取文件"))
        } else {
            LedgerDocumentOriginMenu { origin = $0 } label: {
                LedgerCard {
                    LedgerCardRow(systemImage: "paperclip", title: String(localized: "选择文件"),
                                  detail: String(localized: "PDF、图片、表格等，最大 25 MB")) { LedgerCardChevron() }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("documents-add-choose")
        }
    }

    private var fileDetail: String {
        let kind = LedgerDocumentKind(fileExtension: fileExtension)
        let type = kind == .other && !fileExtension.isEmpty ? fileExtension.uppercased() : kind.title
        return type + " · " + LedgerDocumentPresentation.size(bytes)
    }

    @ViewBuilder private var relationSection: some View {
        LedgerDocumentHeading(title: String(localized: "关联交易"), trailing: relationNote)
            .padding(.top, 28)
            .padding(.bottom, LedgerSpace.small)
        if let transaction, relation != .none {
            LedgerDocumentTransactionCard(transaction: transaction, selected: true)
                .accessibilityIdentifier("documents-add-transaction")
        } else if transactionSource != nil {
            Text("会关联到打开的这笔交易").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
        }
        if reading {
            EventReportLoadingPanel(title: String(localized: "正在识别金额和日期"))
        }
        Button { choosingTransaction = true } label: {
            Text(transactionSource == nil ? "选择交易，或只挂在账户上" : "选其他交易，或只挂在账户上")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                .padding(.horizontal, LedgerSpace.card)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("documents-add-choose-transaction")
    }

    private var relationNote: String? {
        guard relation == .suggested, transaction != nil, let recognizedAmount else {
            return transactionSource == nil && !reading ? String(localized: "没有关联") : nil
        }
        guard session.amountsVisible, let transaction else { return String(localized: "按识别出的金额找到") }
        let amount = MoneyText.format(minorUnits: recognizedAmount, currency: TransactionPresentation(transaction: transaction).currency)
        return String(localized: "按识别出的 \(amount) 找到")
    }

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.small) {
            if let shown = preview {
                Text("写入 \(shown.text.sourceFile)").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                Text(directive(shown.text)).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.ink)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("documents-add-directive")
                if let link = shown.text.addedLink {
                    let caret = link.hasPrefix("^") ? link : "^" + link
                    if let transaction {
                        Text("「\(TransactionPresentation(transaction: transaction).title)」这笔交易也会加上 \(caret)")
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    } else {
                        Text("这笔交易也会加上 \(caret)").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    }
                }
            } else if let previewError {
                Text(previewError).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense)
                    .accessibilityIdentifier("documents-add-preview-error")
            } else {
                Text(missingFieldNote).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        }
        .padding(LedgerSpace.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ledgerCardSurface(cornerRadius: LedgerRound.card)
        .opacity(preview == nil || preview?.draft == draft ? 1 : 0.5)
    }

    private var missingFieldNote: String {
        if LedgerDocumentFileName.sanitized(name).isEmpty { return String(localized: "填好名称后，这里会显示写入账本的内容。") }
        if values.account.isEmpty { return String(localized: "选好账户后，这里会显示写入账本的内容。") }
        if values.date.isEmpty { return String(localized: "选好日期后，这里会显示写入账本的内容。") }
        return String(localized: "正在生成写入内容")
    }

    /// A registered file stays where it is, whatever place a new one would get.
    private func directive(_ text: LedgerDocumentWritePreview) -> String {
        let written = existing.map { text.directive.replacingOccurrences(of: text.path, with: $0.path) } ?? text.directive
        return session.amountsVisible ? written : LedgerDocumentPresentation.hidingAmounts(written)
    }

    private var saveButton: some View {
        Button { Task { await save() } } label: {
            Text(existing == nil ? "添加到账本" : "登记到账本")
                .balancedFont(size: LedgerType.body, weight: .semibold)
                .opacity(saving ? 0 : 1)
                .overlay { if saving { ProgressView().tint(BalancedPalette.onFill) } }
                .foregroundStyle(BalancedPalette.onFill)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(BalancedPalette.fill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(ready || saving ? 1 : 0.35)
        .disabled(!ready)
        .accessibilityIdentifier("documents-add-save")
        .padding(.horizontal, LedgerSpace.page)
        .padding(.vertical, LedgerSpace.small)
        .ledgerAdaptivePageWidth()
        .background(BalancedPalette.page)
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
            let text = try await session.previewDocument(draft)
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
        nameFocused = false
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

    let selected: TransactionSource?
    let onChoose: (LedgerTransaction?) -> Void

    @State private var query = ""
    @State private var rows: [LedgerTransaction]?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: LedgerSpace.small) {
                    LedgerAgentSearchField(prompt: "搜索商户、备注、账户或金额", text: $query, identifier: "documents-transaction-search")
                    Button { finish(nil) } label: {
                        LedgerCard {
                            LedgerCardRow(systemImage: nil, title: String(localized: "只挂在账户上"),
                                          detail: String(localized: "不关联任何交易")) {
                                if selected == nil {
                                    Image(systemName: "checkmark").font(.system(size: 14)).foregroundStyle(BalancedPalette.ink)
                                }
                            }
                        }
                    }
                    .buttonStyle(LedgerCardPressStyle(cornerRadius: LedgerRound.card))
                    .accessibilityIdentifier("documents-transaction-none")
                    results
                }
                .padding(LedgerSpace.page)
                .ledgerAdaptivePageWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .navigationTitle("选择交易")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .tint(BalancedPalette.ink)
        .task(id: query) { await search() }
    }

    @ViewBuilder private var results: some View {
        if let rows {
            if rows.isEmpty {
                Text("没有匹配的交易").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.meta)
                    .frame(maxWidth: .infinity).padding(.top, LedgerSpace.section)
            }
            ForEach(rows) { row in
                Button { finish(row) } label: { LedgerDocumentTransactionCard(transaction: row, selected: row.source == selected) }
                    .buttonStyle(LedgerCardPressStyle(cornerRadius: LedgerRound.card))
                    .accessibilityIdentifier("documents-transaction-row")
            }
            if rows.count == 100 {
                Text("只显示最近 100 笔，可以搜索更早的交易。").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .padding(.horizontal, LedgerSpace.card)
            }
        } else if let errorMessage {
            EventReportErrorPanel(title: String(localized: "交易没有读出来"), detail: errorMessage,
                                  action: String(localized: "重试")) { Task { await search() } }
        } else {
            EventReportLoadingPanel(title: String(localized: "正在读取交易"))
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
