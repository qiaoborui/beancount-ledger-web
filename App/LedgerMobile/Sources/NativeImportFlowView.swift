import PDFKit
import SwiftUI

struct NativeImportFlowView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let file: LedgerImportSelectedFile
    let providers: [LedgerImportProviderInfo]
    let onCommitted: (LedgerImportCommitResult) -> Void
    private let startsWithPreview: Bool
    /// The file may be locked: a ZIP cannot tell, a PDF can.
    private let needsPassword: Bool

    @State private var providerOverride: String?
    @State private var alipayFundRounding = false
    @State private var archivePassword = ""
    @State private var preview: LedgerImportPreview?
    @State private var reviewedEntries: [LedgerImportEntry] = []
    @State private var includedEntryIDs: Set<String> = []
    @State private var excludedPostDateFillIDs: Set<String> = []
    @State private var reviewFilter: ImportReviewFilter?
    @State private var bulkTagInput = ""
    @State private var bulkCategory = ""
    @State private var bulkFunding = ""
    /// Display names of the accounts the person chose to create from the
    /// payment-method list; they are opened only when the import is written.
    @State private var fundingAliases: [String: String] = [:]
    /// Payment methods the person mapped by hand, remembered with the import.
    @State private var fundingMappings: [String: String] = [:]
    @State private var rememberFundingMappings = true
    @State private var fundingPickerMethod: String?
    /// The pass of 逐笔确认 on screen; nil shows the page before writing.
    @State private var confirmQueue: ImportConfirmQueue?
    /// The last pass, which 返回 on the page before writing goes back to.
    @State private var finishedQueue: ImportConfirmQueue?
    /// The page opened over the review: every entry, or the payment accounts.
    @State private var route: ImportReviewRoute?
    @State private var ranking = ManualEntryHistory()
    @State private var batchSheetPresented = false
    @State private var parseOptionsPresented = false
    @State private var parseOptionsDetent = PresentationDetent.medium
    @State private var parseOptionsApplied = false
    @State private var optionsBeforeSheet: (provider: String?, rounding: Bool)?
    @State private var pendingInboxPresented = false
    @State private var autoStartAttempted = false
    @State private var committedEntries: [LedgerImportEntry] = []
    @State private var editingEntry: LedgerImportEntry?
    @State private var commitResult: LedgerImportCommitResult?
    @State private var errorMessage: String?
    /// The columns to confirm for a table seen for the first time, and the
    /// ones the person confirmed.
    @State private var tableChoice: LedgerImportTableChoice?
    @State private var tableColumns: LedgerImportTableColumns?
    @State private var isPreparing = false
    @State private var isCommitting = false
    @State private var confirmationPresented = false
    @State private var preparedBookkeeping: PreparedBookkeepingChange?
    @State private var cleanupWarningDismissed = false
    @State private var commitErrorMessage: String?
    @State private var commitOutcomeNeedsReconciliation = false
    @State private var commitWasReconciled = false
    @State private var editedEntryStatus: String?
    @State private var editSaveFeedback = 0
    @State private var failureFeedback = 0
    @State private var pendingExit: ImportExitAction?
    @State private var warningsExpanded = false
    @State private var completionRevealTrigger = false
    @State private var completionReveal = LedgerUIImportClosing.Reveal()

    private enum ImportExitAction { case close, preparation }

    /// Which page of the flow is on screen. Derived from the existing state so
    /// it cannot drift from it; only used to animate between pages.
    private enum ImportStage: Hashable { case preparation, parsing, columns, confirm(Int), review, completion }

    private enum ImportReviewRoute: String, Identifiable, Hashable {
        case entries, funding
        var id: String { rawValue }
    }

    private var stage: ImportStage {
        if commitResult != nil { return .completion }
        if preview != nil { return confirmQueue.map { .confirm($0.index) } ?? .review }
        if showsParsing { return .parsing }
        return tableChoice == nil ? .preparation : .columns
    }

    init(
        file: LedgerImportSelectedFile,
        providers: [LedgerImportProviderInfo],
        onCommitted: @escaping (LedgerImportCommitResult) -> Void
    ) {
        self.file = file
        self.providers = providers
        self.onCommitted = onCommitted
        startsWithPreview = false
        needsPassword = file.isZIP || (file.fileExtension == ".pdf" && PDFDocument(data: file.data)?.isLocked == true)
    }

    init(
        preview: LedgerImportPreview,
        providers: [LedgerImportProviderInfo],
        onCommitted: @escaping (LedgerImportCommitResult) -> Void
    ) {
        file = LedgerImportSelectedFile(name: preview.originalFilename, data: Data())
        self.providers = providers
        self.onCommitted = onCommitted
        startsWithPreview = true
        needsPassword = false
        _preview = State(initialValue: preview)
        _reviewedEntries = State(initialValue: preview.entries)
        _includedEntryIDs = State(initialValue: preview.defaultIncludedEntryIDs)
        _confirmQueue = State(initialValue: ImportConfirmQueue(pending: ImportReviewQueue(
            entries: preview.entries, included: preview.defaultIncludedEntryIDs).pendingIDs))
    }

    private var selectedEntries: [LedgerImportEntry] {
        reviewedEntries.filter { includedEntryIDs.contains($0.id) }
    }

    private var currentTitle: String {
        if commitResult != nil { return String(localized: "导入完成") }
        if preview != nil {
            if let confirmQueue { return "\(confirmQueue.index + 1) / \(confirmQueue.ids.count)" }
            if commitOutcomeNeedsReconciliation { return String(localized: "核对保存结果") }
            return reviewQueue.pendingIDs.isEmpty ? String(localized: "可以写入了") : String(localized: "写入账本")
        }
        return tableChoice != nil && !showsParsing ? String(localized: "确认各列") : String(localized: "导入账单")
    }

    private var hasReviewChanges: Bool {
        guard let preview, commitResult == nil else { return false }
        return reviewedEntries != preview.entries
            || includedEntryIDs != preview.defaultIncludedEntryIDs
            || !excludedPostDateFillIDs.isEmpty
            || !bulkTagInput.isEmpty
            || commitOutcomeNeedsReconciliation
    }

    private var hasDraftChanges: Bool {
        guard commitResult == nil else { return false }
        return hasReviewChanges || providerOverride != nil || alipayFundRounding || !archivePassword.isEmpty
    }

    private var exitConfirmationTitle: String {
        if commitOutcomeNeedsReconciliation { return String(localized: "离开保存结果核对？") }
        return pendingExit == .preparation ? String(localized: "重新生成预览？") : String(localized: "离开核对？")
    }

    private var exitConfirmationDetail: String {
        if commitOutcomeNeedsReconciliation {
            return String(localized: "账本可能已完成写入。离开后请先查看导入记录，确认结果再继续操作。")
        }
        if pendingExit == .preparation {
            return String(localized: "按新的解析选项重新生成预览，本次核对修改会清除。")
        }
        return canKeepDraft
            ? String(localized: "保留草稿后，可以从导入页继续核对。原始账单文件保留。")
            : String(localized: "本次尚未提交的设置和核对修改将被清除，原始账单文件保留。")
    }

    /// File-backed reviews persist as a draft; a Gmail preview has no file to reopen,
    /// and drafts are stored per local ledger, so a remote ledger cannot keep one.
    private var canKeepDraft: Bool {
        !startsWithPreview && !file.data.isEmpty && preview != nil && !commitOutcomeNeedsReconciliation
            && session.currentLocalLedgerDescriptor != nil
    }

    private var reviewQueue: ImportReviewQueue {
        ImportReviewQueue(entries: reviewedEntries, included: includedEntryIDs)
    }

    private var activeFilter: ImportReviewFilter {
        reviewFilter ?? reviewQueue.defaultFilter
    }

    /// Parsing starts on its own unless the file needs something first: a ZIP
    /// or a locked PDF may need its password, and a failed attempt waits for the person.
    private var showsParsing: Bool {
        isPreparing || (!autoStartAttempted && !startsWithPreview && !needsPassword && errorMessage == nil)
    }

    /// A locked bill attached to an email only shows once it was opened.
    private var takesPassword: Bool {
        needsPassword || (file.fileExtension == ".eml" && errorMessage != nil)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let commitResult {
                    completionView(commitResult)
                        .transition(LedgerMotion.stageTransition)
                } else if let preview {
                    reviewView(preview)
                        .transition(LedgerMotion.stageTransition)
                } else if showsParsing {
                    parsingView
                        .transition(LedgerMotion.stageTransition)
                } else if let tableChoice {
                    ImportTableColumnsView(file: file, choice: tableChoice) { columns in
                        tableColumns = columns
                        Task { await generatePreview() }
                    }
                    .transition(LedgerMotion.stageTransition)
                } else {
                    preparationView
                        .transition(LedgerMotion.stageTransition)
                }
            }
            .ledgerAnimation(LedgerMotion.stage, value: stage)
            .background(BalancedPalette.page)
            .alert(exitConfirmationTitle, isPresented: Binding(
                get: { pendingExit != nil },
                set: { if !$0 { pendingExit = nil } }
            ), presenting: pendingExit) { action in
                if action == .close, canKeepDraft {
                    Button("保留草稿") {
                        pendingExit = nil
                        persistDraft()
                        dismiss()
                    }
                    .accessibilityIdentifier("import-exit-keep-draft")
                }
                Button(commitOutcomeNeedsReconciliation ? "离开核对" : (action == .preparation ? "重新生成" : "放弃修改"),
                       role: .destructive) {
                    pendingExit = nil
                    discardDraft()
                    performExit(action)
                }
                Button("继续编辑", role: .cancel) {
                    if action == .preparation { restoreParseOptions() }
                    pendingExit = nil
                }
            } message: { _ in
                Text(exitConfirmationDetail)
            }
            .navigationTitle(currentTitle)
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $route) { route in
                if let preview { reviewPage(route, preview: preview) }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if preview != nil, commitResult == nil {
                        if confirmQueue == nil, let finishedQueue, !commitOutcomeNeedsReconciliation {
                            Button("返回", systemImage: "chevron.left") {
                                withLedgerAnimation(LedgerMotion.stage) { confirmQueue = finishedQueue }
                            }
                            .labelStyle(.iconOnly)
                            .disabled(isCommitting)
                            .accessibilityIdentifier("import-confirm-back")
                        } else {
                            Button("关闭", systemImage: "xmark") { requestExit(.close) }
                                .labelStyle(.iconOnly)
                                .disabled(isCommitting)
                                .accessibilityIdentifier("import-close")
                        }
                    } else if commitResult == nil {
                        Button("取消") { requestExit(.close) }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if preview != nil, commitResult == nil {
                        Button("全部交易", systemImage: "list.bullet") { route = .entries }
                            .labelStyle(.iconOnly)
                            .disabled(isCommitting)
                            .accessibilityIdentifier("import-open-list")
                    }
                }
            }
        }
        .interactiveDismissDisabled(isCommitting || hasDraftChanges)
        .privacySensitive()
        .alert("确认写入账本？", isPresented: $confirmationPresented) {
            Button(commitActionTitle) {
                startCommit()
            }
            Button("继续核对", role: .cancel) {}
        } message: {
            Text(commitConfirmationDetail)
        }
        .sheet(item: $editingEntry) { entry in
            ImportEntryEditor(
                entry: entry,
                accounts: importAccountChoices(for: entry),
                position: editorPosition(for: entry.id),
                onSave: { updated in
                    applyEditedEntry(updated)
                },
                onSaveAndNext: { updated in
                    // The saved entry may leave the filter, so find its successor first.
                    let next = nextEditorID(from: entry.id, offset: 1)
                    applyEditedEntry(updated)
                    openEditor(next)
                },
                onStep: { offset in
                    openEditor(nextEditorID(from: entry.id, offset: offset))
                }
            )
            .id(entry.id)
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $batchSheetPresented) {
            batchSheet
                .presentationDetents([.medium, .large])
                .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $parseOptionsPresented, onDismiss: {
            if !parseOptionsApplied { restoreParseOptions() }
        }) {
            parseOptionsSheet
                .presentationDetents([.medium, .large], selection: $parseOptionsDetent)
                .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $pendingInboxPresented) {
            PendingInboxView()
                .environmentObject(session)
                .ledgerPrivacyProtectedSheet()
        }
        .sheet(item: $preparedBookkeeping) { prepared in
            BookkeepingPreviewView(preview: prepared, entryCount: committedEntries.count) { result in
                guard let result else { return }
                commitResult = result
                discardDraft()
                onCommitted(result)
            }
        }
        .sensoryFeedback(.success, trigger: editSaveFeedback)
        .sensoryFeedback(.error, trigger: failureFeedback)
        .ledgerPrivacyProtectedSheet()
        .task {
            restoreDraftIfAvailable()
            await startPreviewIfNeeded()
        }
        .task {
            ranking = ManualEntryHistoryCache.current(session)
            if !ManualEntryHistoryCache.holds(session), let loaded = await ManualEntryHistoryCache.reload(session) { ranking = loaded }
        }
        .onChange(of: commitResult) { _, result in if result != nil { route = nil } }
        .onChange(of: route) { _, route in
            // The entry on screen may have been settled or left out in the list.
            if route == nil, let queue = confirmQueue, finishedQueue == nil, !reviewQueue.pendingIDs.contains(queue.current) {
                advanceConfirming()
            }
        }
        .onChange(of: providerOverride) { _, _ in persistDraft() }
        .onChange(of: alipayFundRounding) { _, _ in persistDraft() }
        .onChange(of: reviewFilter) { _, _ in persistDraft() }
    }

    private var importDraftStore: LedgerImportDraftStore { .shared }

    private func restoreDraftIfAvailable() {
        guard !startsWithPreview, preview == nil,
              let ledgerID = session.currentLocalLedgerDescriptor?.id,
              let draft = importDraftStore.load(ledgerID: ledgerID),
              draft.fileID == file.id else { return }
        providerOverride = draft.providerOverride
        alipayFundRounding = draft.alipayFundRounding
        preview = draft.preview
        reviewedEntries = draft.reviewedEntries
        includedEntryIDs = draft.includedEntryIDs
        excludedPostDateFillIDs = draft.excludedPostDateFillIDs
        startConfirming()
    }

    private func persistDraft() {
        guard commitResult == nil,
              let ledgerID = session.currentLocalLedgerDescriptor?.id,
              !file.data.isEmpty else { return }
        let draft = LedgerImportDraft(
            ledgerID: ledgerID,
            file: file,
            providerOverride: providerOverride,
            alipayFundRounding: alipayFundRounding,
            preview: preview,
            reviewedEntries: reviewedEntries,
            includedEntryIDs: includedEntryIDs,
            excludedPostDateFillIDs: excludedPostDateFillIDs
        )
        try? importDraftStore.save(draft)
    }

    private func discardDraft() {
        guard let ledgerID = session.currentLocalLedgerDescriptor?.id else { return }
        importDraftStore.remove(ledgerID: ledgerID)
    }

    private func requestExit(_ action: ImportExitAction) {
        guard !isCommitting else { return }
        let needsConfirmation = action == .preparation ? hasReviewChanges : hasDraftChanges
        if needsConfirmation {
            pendingExit = action
        } else {
            discardDraft()
            performExit(action)
        }
    }

    /// `.close` leaves the flow (a running parse is cancelled with the view);
    /// `.preparation` drops the review and parses again with the current options.
    private func performExit(_ action: ImportExitAction) {
        guard !isCommitting else { return }
        if action == .close {
            dismiss()
        } else {
            route = nil
            confirmQueue = nil
            finishedQueue = nil
            preview = nil
            reviewedEntries = []
            includedEntryIDs = []
            excludedPostDateFillIDs = []
            reviewFilter = nil
            bulkTagInput = ""
            errorMessage = nil
            commitErrorMessage = nil
            commitOutcomeNeedsReconciliation = false
            commitWasReconciled = false
            editedEntryStatus = nil
            optionsBeforeSheet = nil
            Task { await generatePreview() }
        }
    }

    private func restoreParseOptions() {
        guard let optionsBeforeSheet else { return }
        providerOverride = optionsBeforeSheet.provider
        alipayFundRounding = optionsBeforeSheet.rounding
        self.optionsBeforeSheet = nil
    }

    private func startPreviewIfNeeded() async {
        guard !autoStartAttempted, !startsWithPreview, preview == nil, !needsPassword, !file.data.isEmpty else { return }
        autoStartAttempted = true
        await generatePreview()
    }

    /// The file being imported, as the head of the parsing and input steps.
    private var fileHead: LedgerUIFormSection {
        LedgerUIFormSection(id: "file", items: [
            .content(id: "file", LedgerUIImportNote(title: file.name, detail: fileSizeText, figures: true), ruled: true),
        ])
    }

    /// Picking a file starts parsing straight away; this page names what the
    /// one parse call is checking, without inventing progress it can't report.
    private var parsingView: some View {
        LedgerUIFormPage(style: .plain, identifier: "native-import-parsing", sections: [
            fileHead.listed,
            LedgerUIFormSection(id: "steps", footer: String(localized: "离开这一页会停止解析，原始账单文件保留。"), items: [
                parsingStep(String(localized: "读取文件"), detail: fileSizeText, step: .done),
                parsingStep(String(localized: "识别渠道并解析交易"),
                            detail: providerOverride.map { String(localized: "指定渠道 · \(providerLabel($0))") }
                                ?? String(localized: "自动识别 · 可在核对页改选渠道"),
                            step: .running),
                parsingStep(String(localized: "与账本比对重复"), detail: String(localized: "同日同额的交易默认排除"), step: .waiting),
            ], rule: 50, closing: 50).listed,
        ])
        .ledgerListInPlace()
    }

    private func parsingStep(_ title: String, detail: String, step: LedgerUIImportNote.Step) -> LedgerUIFormItem {
        .content(id: title, LedgerUIImportNote(step: step, title: title, detail: detail), ruled: true)
    }

    /// Only reached when parsing can't go on by itself: a ZIP or PDF that
    /// may need its password, or a failed attempt. The options the old preparation page
    /// always showed live here and in the review page's 解析选项.
    private var preparationView: some View {
        var sections = [fileHead]
        if let errorMessage { sections.append(failureSection(errorMessage)) }
        if takesPassword {
            sections.append(LedgerUIFormSection(
                id: "password", header: String(localized: "账单密码"), footer: String(localized: "没有密码就留空。密码只用来打开这份账单，不会保存。"), items: [
                    .content(id: "password", LedgerUIFormField(
                        id: "import-archive-password", placeholder: String(localized: "输入账单密码"), text: archivePassword, kind: .secret,
                        change: LedgerUIFormAction { archivePassword = $0 }), ruled: true),
                ]))
        }
        if !file.isImage { sections += parseOptions }
        return LedgerUIFormPage(style: .plain, identifier: "native-import-preparation", sections: sections.map(\.listed))
        .ledgerListInPlace()
        .allowsHitTesting(!isPreparing)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !file.isImage {
                Button {
                    Task { await generatePreview() }
                } label: {
                    Text(errorMessage == nil ? "继续解析" : "重新解析")
                }
                .buttonStyle(.balanced(.primary, disabled: isPreparing))
                .disabled(isPreparing)
                .accessibilityIdentifier("import-generate-preview")
                .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
                .ledgerGlassDock()
            }
        }
    }

    private func failureSection(_ message: String) -> LedgerUIFormSection {
        var section = LedgerUIFormSection(id: "failure", items: [
            .content(id: "failure", LedgerUIImportNote(
                title: String(localized: "没能生成预览"), strong: true, detail: message, plain: true,
                hint: file.isImage ? nil : String(localized: "检查文件或手动指定渠道后重试。"), identifier: "import-preview-error"), ruled: true),
        ])
        if canHandToPilot {
            section.footer = String(localized: "文件会发给你设置的模型。读出的交易先给你核对，确认后才写入。")
            section.items.append(.row(LedgerUIFormRow(id: "import-hand-to-pilot", icon: "sparkles", title: String(localized: "交给 Pilot 读"), token: .fill,
                                                      tap: LedgerUIFormAction { Task { await handToPilot() } },
                                                      labelled: true, least: LedgerUIFormStyle.plain.leastRow)))
        }
        return section
    }

    // MARK: 交给 Pilot

    /// Pilot is only ever an offer, for a file the app could not read itself,
    /// and only once the person has set a model up.
    private var canHandToPilot: Bool {
        session.localRepository != nil && LedgerAgentSettings.shared.isReady
            && LedgerSharedImportInbox.agentExtensions.contains(String(file.fileExtension.dropFirst()))
    }

    /// Goes the way a file shared to Pilot goes: a new conversation with the
    /// file attached and the request sent.
    private func handToPilot() async {
        let file = file
        let note = String(localized: "请把这份账单里的每一笔交易读出来，日期、金额、商户都以原文为准，看不清的标出来问我。先核对账本里有没有记过，再整理成草稿让我确认。")
        do {
            try await Task.detached(priority: .userInitiated) {
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + file.fileExtension)
                defer { try? FileManager.default.removeItem(at: copy) }
                try file.data.write(to: copy, options: .completeFileProtection)
                _ = try LedgerSharedImportInbox.appInbox(.agent).enqueue(fileURL: copy, originalName: file.name, note: note)
            }.value
            discardDraft()
            dismiss()
            // Pilot opens once this sheet is gone.
            try? await Task.sleep(for: .milliseconds(450))
            await session.receiveSharedAgentFilesIfAny()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Channel and Alipay rounding: shared by the input step and the review
    /// page's 解析选项 sheet.
    private var parseOptions: [LedgerUIFormSection] {
        let known = LedgerMobileImportCapabilities.fileImportProviders(from: providers)
        var sections = [
            LedgerUIFormSection(id: "channel", header: String(localized: "解析选项"), footer: selectedProviderDetail, items: [
                .row(LedgerUIFormRow(
                    id: "import-provider-menu", title: String(localized: "账单渠道"),
                    end: .picker([String(localized: "自动识别")] + known.map(\.label),
                                 chosen: known.firstIndex { $0.id == providerOverride }.map { $0 + 1 } ?? 0),
                    choose: LedgerUIFormAction { providerOverride = $0 == 0 ? nil : known[$0 - 1].id })),
            ]),
        ]
        if providerOverride.map({ LedgerImportChannelRegistry.current.channel($0)?.has(.fundRounding) == true }) ?? true {
            sections.append(LedgerUIFormSection(id: "rounding", footer: String(localized: "仅在确认该基金定投需要补 0.01 时开启。"), items: [
                .row(LedgerUIFormRow(id: "import-fund-rounding", title: String(localized: "支付宝基金 9.99 → 10.00 补差"),
                                     end: .toggle(alipayFundRounding), set: LedgerUIFormAction { alipayFundRounding = $0 }, least: 61)),
            ]))
        }
        return sections
    }

    /// One list without gaps, whose rows let the glass of a low sheet through.
    private static let sheetStyle: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.plain
        style.gap = 0
        return style
    }()

    private var parseOptionsSheet: some View {
        let sections = parseOptions + columnsAgain
        return NavigationStack {
            LedgerUIFormPage(style: Self.sheetStyle, sections: parseOptionsDetent == .large ? sections.map(\.listed) : sections)
            .background(BalancedPalette.page)
            .navigationTitle("解析选项")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("会按新的选项重新生成预览，本次核对修改会清除。")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    HStack(spacing: 10) {
                        Button("取消") { parseOptionsPresented = false }
                            .buttonStyle(.balanced(.outline))
                        Button("重新生成预览") {
                            parseOptionsApplied = true
                            parseOptionsPresented = false
                            requestExit(.preparation)
                        }
                        .buttonStyle(.balanced(.primary))
                        .accessibilityIdentifier("import-parse-options-apply")
                    }
                }
                .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
                .ledgerGlassDock()
            }
        }
    }

    /// For a table whose columns came out wrong.
    private var columnsAgain: [LedgerUIFormSection] {
        guard preview?.provider == LedgerImportChannel.tableID, session.localRepository != nil else { return [] }
        return [LedgerUIFormSection(id: "columns", footer: String(localized: "日期、金额或正负读错时用。本次核对修改会清除。"), items: [
            .row(LedgerUIFormRow(id: "import-choose-columns", title: String(localized: "重新选择各列"), token: .fill,
                                 tap: LedgerUIFormAction {
                                     parseOptionsPresented = false
                                     Task { await chooseColumnsAgain() }
                                 }, least: LedgerUIFormStyle.plain.leastRow)),
        ])]
    }

    private func friendlyAccountLabel(_ account: String) -> String {
        if account.isEmpty { return String(localized: "待指定账户") }
        if let match = session.ledger?.accounts.first(where: { $0.account == account }) {
            if let alias = match.alias, !alias.isEmpty { return alias }
            if !match.label.isEmpty { return match.label }
        }
        return account.split(separator: ":").last.map(String.init) ?? account
    }

    // MARK: 付款账户

    /// The ledger's accounts that are open: the ones an import can book to
    /// without creating anything.
    private var openAccountSet: Set<String> {
        Set((session.ledger?.accounts ?? []).filter(\.active).map(\.account))
    }

    private var fundingGroups: [ImportFundingGroup] {
        ImportFundingMapping.groups(reviewedEntries).filter { $0.entryIDs.contains(where: includedEntryIDs.contains) }
    }

    /// Where each payment method in the bill books to. Wallets and cards the
    /// ledger does not have are created here, with the import, instead of
    /// being opened before any bill needs them.
    private func fundingPage(_ preview: LedgerImportPreview) -> some View {
        let open = openAccountSet
        let groups = fundingGroups
        var items: [LedgerUIFormItem] = groups.map { group in
            .content(id: "method-\(group.method)", fundingRow(group, provider: preview.provider, open: open), ruled: true)
        }
        if canRememberFunding(preview), groups.contains(where: { !$0.method.isEmpty }) {
            items.append(.row(LedgerUIFormRow(id: "import-funding-remember", title: String(localized: "记住这些对应关系"),
                                              end: .systemToggle(rememberFundingMappings),
                                              set: LedgerUIFormAction { rememberFundingMappings = $0 })))
        }
        return LedgerUIFormPage(style: Self.listStyle, identifier: "import-funding", sections: [
            LedgerUIFormSection(id: "funding", footer: String(localized: "新建的账户在你写入账单时才会开立，放弃导入不会留下空账户。"), items: items).listed,
        ])
        .ledgerToast($errorMessage)
        .allowsHitTesting(!isCommitting)
        .sheet(isPresented: Binding(get: { fundingPickerMethod != nil }, set: { if !$0 { fundingPickerMethod = nil } })) {
            fundingPicker
        }
    }

    /// A plain list under the page's own bar.
    private static let listStyle: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.plain
        style.top = LedgerLayout.pageTopInset
        return style
    }()

    private var fundingPicker: some View {
        NavigationStack {
            LedgerAccountPicker(title: String(localized: "选择付款账户"), accounts: bulkFundingChoices,
                                selection: Binding(get: { "" }, set: { pickFunding($0) }))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { fundingPickerMethod = nil } }
                }
        }
    }

    /// At once, while the method is known: the picker closes itself with the choice.
    private func pickFunding(_ account: String) {
        guard !account.isEmpty, let method = fundingPickerMethod,
              let group = ImportFundingMapping.groups(reviewedEntries).first(where: { $0.method == method }) else { return }
        chooseFunding(account, alias: nil, for: group)
    }

    private func canRememberFunding(_ preview: LedgerImportPreview) -> Bool {
        session.localRepository != nil
    }

    private func fundingRow(_ group: ImportFundingGroup, provider: String, open: Set<String>) -> LedgerUIImportFunding {
        let suggestion = ImportFundingMapping.suggestion(forMethod: group.method, provider: provider)
        let existing = suggestion.flatMap { ImportFundingMapping.existingAccount(for: $0, open: open) }
        var choices: [LedgerUIImportFunding.Choice] = []
        if let suggestion, existing == nil {
            choices.append(.init(title: String(localized: "新建「\(suggestion.alias)」"), tap: LedgerUIFormAction {
                chooseFunding(suggestion.account, alias: suggestion.alias, for: group)
            }))
        }
        if let existing, existing != group.account {
            choices.append(.init(title: String(localized: "使用「\(friendlyAccountLabel(existing))」"), tap: LedgerUIFormAction {
                chooseFunding(existing, alias: nil, for: group)
            }))
        }
        choices.append(.init(title: String(localized: "选择已有账户…"), tap: LedgerUIFormAction { fundingPickerMethod = group.method }))
        return LedgerUIImportFunding(
            method: group.method, title: group.method.isEmpty ? String(localized: "未标注付款方式") : group.method,
            detail: fundingDetail(group, open: open), waits: ImportFundingMapping.needsAttention(group, open: open), choices: choices)
    }

    private func fundingDetail(_ group: ImportFundingGroup, open: Set<String>) -> String {
        let account = group.account
        let label: String
        if ImportReviewQueue.isMissingAccount(account) {
            label = String(localized: "待指定账户")
        } else if open.contains(account) {
            label = friendlyAccountLabel(account)
        } else {
            let name = fundingAliases[account] ?? account.split(separator: ":").last.map(String.init) ?? account
            label = String(localized: "\(name)（将新建）")
        }
        return String(localized: "\(group.count) 笔 · \(label)")
    }

    /// Books every entry of the group to `account`, creating it with the
    /// import when the ledger lacks it.
    private func chooseFunding(_ account: String, alias: String?, for group: ImportFundingGroup) {
        if let alias { fundingAliases[account] = alias }
        let result = ImportFundingMapping.applying(account: account, to: group, entries: reviewedEntries)
        reviewedEntries = result.entries
        if !group.method.isEmpty { fundingMappings[group.method] = account }
        errorMessage = result.skipped == 0 ? nil
            : String(localized: "\(result.skipped) 笔包含复杂分录，付款账户没有修改，请逐笔编辑。")
        editedEntryStatus = String(localized: "已为 \(group.count - result.skipped) 笔交易设置付款账户")
        editSaveFeedback &+= 1
        persistDraft()
    }

    /// What this import writes besides its entries: the accounts it opens and
    /// the payment-method rules it remembers.
    private func fundingAdditions(preview: LedgerImportPreview, written: [LedgerImportEntry]) -> ImportAdditions {
        var additions = ImportAdditions(openings: ImportFundingMapping.openings(
            written: written, open: openAccountSet, aliases: fundingAliases))
        if rememberFundingMappings, canRememberFunding(preview) {
            additions.rules = ImportFundingMapping.remembered(mappings: fundingMappings, written: written)
        }
        return additions
    }

    // MARK: 核对

    /// The entries that wait for the person one by one, then what will be
    /// written. Every entry is one tap away in the list (`entriesPage`).
    @ViewBuilder
    private func reviewView(_ preview: LedgerImportPreview) -> some View {
        if let queue = confirmQueue, let entry = reviewedEntries.first(where: { $0.id == queue.current }) {
            ImportConfirmView(
                entry: entry, queue: queue, ranking: ranking,
                suggestion: newAccountSuggestion(for: entry, provider: preview.provider),
                sharedCount: ImportFundingMapping.sharingMissingMethod(with: entry, in: selectedEntries).count,
                label: fundingLabel,
                onEdit: { editingEntry = entry },
                onExclude: { exclude(entry) },
                onSkip: { advanceConfirming() },
                onLeave: canKeepDraft ? {
                    persistDraft()
                    dismiss()
                } : nil,
                onConfirm: { confirm($0, sharesAccount: $1, provider: preview.provider) }
            )
            // The page keeps what is chosen; another entry, or this one edited
            // in its form, starts it over.
            .id([entry.id, entry.categoryAccount, entry.fundingAccount])
        } else {
            writeView(preview)
        }
    }

    private func writeView(_ preview: LedgerImportPreview) -> some View {
        let open = openAccountSet
        let accounts = fundingGroups.map(\.account).filter { !ImportReviewQueue.isMissingAccount($0) }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return ImportWriteSummaryView(
            title: [providerLabel(preview.provider), ImportDateText.range(preview.dateStart, preview.dateEnd)]
                .compactMap(\.self).joined(separator: "，"),
            summary: ImportWriteSummary(selectedEntries),
            pendingCount: reviewQueue.pendingIDs.count,
            fundingNames: accounts.map(fundingLabel)
                + (fundingGroups.contains { ImportReviewQueue.isMissingAccount($0.account) } ? [fundingLabel("")] : []),
            newAccountCount: accounts.filter { !open.contains($0) }.count,
            postDateFillCount: (preview.postDateFills ?? []).filter { !excludedPostDateFillIDs.contains($0.id) }.count,
            warningCount: preview.warnings.count,
            duplicateCount: preview.skippedDuplicateCount,
            uncheckedCount: reviewedEntries.count - selectedEntries.count,
            label: friendlyAccountLabel,
            onContinue: { startConfirming() },
            onOpenFunding: { route = .funding },
            onOpenList: { warningsExpanded = !preview.warnings.isEmpty; route = .entries }
        )
        .ledgerToast($errorMessage)
        .disabled(isCommitting)
        .allowsHitTesting(!isCommitting)
        .safeAreaInset(edge: .bottom, spacing: 0) { commitBar(preview, identifier: "import-write") }
    }

    @ViewBuilder
    private func reviewPage(_ route: ImportReviewRoute, preview: LedgerImportPreview) -> some View {
        switch route {
        case .entries:
            entriesPage(preview)
                .navigationTitle("核对交易")
                .navigationBarTitleDisplayMode(.inline)
                .terminalNativeChrome()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { parseOptionsButton }
                }
        case .funding:
            fundingPage(preview)
                .navigationTitle("付款账户")
                .navigationBarTitleDisplayMode(.inline)
                .terminalNativeChrome()
        }
    }

    @ViewBuilder
    private var parseOptionsButton: some View {
        if !startsWithPreview, !file.data.isEmpty {
            Button {
                optionsBeforeSheet = (providerOverride, alipayFundRounding)
                parseOptionsApplied = false
                parseOptionsDetent = .medium
                parseOptionsPresented = true
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .disabled(isCommitting)
            .accessibilityLabel("解析选项")
            .accessibilityIdentifier("import-parse-options")
        }
    }

    private func startConfirming() {
        finishedQueue = nil
        withLedgerAnimation(LedgerMotion.stage) { confirmQueue = ImportConfirmQueue(pending: reviewQueue.pendingIDs) }
    }

    /// The next entry that waits, or the page before writing when none does.
    private func advanceConfirming() {
        guard var queue = confirmQueue else { return }
        let found = queue.advance(pending: reviewQueue.pendingIDs)
        if !found { finishedQueue = queue }
        withLedgerAnimation(LedgerMotion.stage) { confirmQueue = found ? queue : nil }
    }

    private func exclude(_ entry: LedgerImportEntry) {
        includedEntryIDs.remove(entry.id)
        persistDraft()
        advanceConfirming()
    }

    private func confirm(_ updated: LedgerImportEntry, sharesAccount: Bool, provider: String) {
        guard let index = reviewedEntries.firstIndex(where: { $0.id == updated.id }) else { return }
        let entry = reviewedEntries[index]
        let account = updated.fundingAccount
        let shared = sharesAccount ? ImportFundingMapping.sharingMissingMethod(with: entry, in: selectedEntries) : []
        let sameMerchant = ImportFundingMapping.sharingMissingCategory(with: entry, in: selectedEntries)
        let method = entry.paymentMethod
        if ImportReviewQueue.isMissingAccount(entry.fundingAccount) {
            if let suggestion = newAccountSuggestion(for: entry, provider: provider), suggestion.account == account {
                fundingAliases[account] = suggestion.alias
            }
            // An account chosen for this one entry only says nothing of the method.
            let others = ImportFundingMapping.sharingMissingMethod(with: entry, in: selectedEntries)
            if !method.isEmpty, sharesAccount || others.isEmpty { fundingMappings[method] = account }
        }
        if let other = entry.counterInstrument, !other.isEmpty, ImportReviewQueue.isMissingAccount(entry.categoryAccount),
           ImportEntryAccounts.isFunding(updated.categoryAccount) {
            fundingMappings[other] = updated.categoryAccount
        }
        reviewedEntries[index] = updated
        // It was left out when 返回 came back to it.
        includedEntryIDs.insert(updated.id)
        for index in reviewedEntries.indices where shared.contains(reviewedEntries[index].id) {
            let other = reviewedEntries[index]
            if let booked = ImportEntryAccounts.applying(category: other.categoryAccount, funding: account, to: other,
                                                         allowed: [account]) { reviewedEntries[index] = booked }
        }
        for index in reviewedEntries.indices where sameMerchant.contains(reviewedEntries[index].id) {
            let other = reviewedEntries[index]
            if var booked = ImportEntryAccounts.applying(category: updated.categoryAccount, funding: other.fundingAccount, to: other,
                                                         allowed: [updated.categoryAccount]) {
                booked.categoryBasis = "history"
                reviewedEntries[index] = booked
            }
        }
        persistDraft()
        LedgerFeedback.light()
        advanceConfirming()
    }

    /// The wallet or card a payment method names, when the entry has no
    /// account and the ledger has none for it.
    private func newAccountSuggestion(for entry: LedgerImportEntry, provider: String) -> ImportFundingMapping.Suggestion? {
        guard ImportReviewQueue.isMissingAccount(entry.fundingAccount),
              let suggestion = ImportFundingMapping.suggestion(forMethod: entry.paymentMethod, provider: provider),
              ImportFundingMapping.existingAccount(for: suggestion, open: openAccountSet) == nil else { return nil }
        return suggestion
    }

    /// An account's name, also before the import has created it.
    private func fundingLabel(_ account: String) -> String { fundingAliases[account] ?? friendlyAccountLabel(account) }

    private func entriesPage(_ preview: LedgerImportPreview) -> some View {
        let queue = reviewQueue
        let filter = reviewFilter ?? queue.defaultFilter
        return List {
            previewSummary(preview)
            postDateFillSection(preview)
            reviewFilterBar(queue, selected: filter)
            entrySection(filter, ids: queue.ids(for: filter))
        }
        .ledgerToast($errorMessage)
        .ledgerReadingList()
        .contentMargins(.top, LedgerLayout.pageTopInset, for: .scrollContent)
        .tint(BalancedPalette.fill)
        .disabled(isCommitting)
        .accessibilityIdentifier("import-entries")
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { commitBar(preview, identifier: "import-commit") }
    }

    /// `.settle` filter-result block (b15/b16): 已勾选 N/M, 勾选金额合计, 重复已
    /// 跳过, 将写入 — the one verified total on this screen. Dedup, warnings
    /// and detection detail fold into one disclosure under it.
    private func previewSummary(_ preview: LedgerImportPreview) -> some View {
        let currency = reviewedEntries.first?.currency ?? "CNY"
        let selectedTotals = ImportReviewTotals.byCurrency(selectedEntries)
        return Section {
            LedgerUIFormContentHost(content: LedgerUIImportSettled(
                headline: providerLabel(preview.provider) + " · " + importRangeText(preview),
                aside: String(localized: "已勾选 \(selectedEntries.count) / \(reviewedEntries.count)"),
                lines: [
                    .init(title: String(localized: "勾选金额合计"), value: totalsText(selectedTotals, fallbackCurrency: currency)),
                    .init(title: String(localized: "重复，已跳过"), value: "\(preview.skippedDuplicateCount)" + String(localized: " 行")),
                ],
                title: String(localized: "将写入"), value: String(localized: "\(selectedEntries.count) 笔"),
                top: 18, bottom: 16, headRoom: 14, lastRoom: 14, identifier: "import-preview-summary"))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            DisclosureGroup(isExpanded: $warningsExpanded) {
                if preview.skippedDuplicateCount > 0, !preview.dedupReport.isEmpty {
                    Text(preview.dedupReport).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                kvRow(String(localized: "识别渠道"), providerLabel(preview.provider))
                kvRow(String(localized: "交易区间"), importRangeText(preview))
                kvRow(String(localized: "候选交易"), String(localized: "\(preview.candidateCount) 条"))
                if preview.skippedDuplicateCount > 0 { kvRow(String(localized: "已跳过重复"), String(localized: "\(preview.skippedDuplicateCount) 条")) }
                if !preview.providerDetection.reason.isEmpty {
                    Text(preview.providerDetection.reason).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
                ForEach(Array(preview.warnings.enumerated()), id: \.offset) { _, warning in
                    Text(warning).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.ink)
                        .fixedSize(horizontal: false, vertical: true).padding(.vertical, 2)
                }
            } label: {
                Text(previewDetailTitle(preview)).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
            }
            .tint(BalancedPalette.fill)
            .listRowBackground(BalancedPalette.page)
            .accessibilityIdentifier("import-preview-details")
        }
    }

    private func previewDetailTitle(_ preview: LedgerImportPreview) -> String {
        var parts: [String] = []
        if preview.skippedDuplicateCount > 0 {
            parts.append(String(localized: "\(preview.skippedDuplicateCount) 行与账本重复，已跳过"))
        }
        if !preview.warnings.isEmpty {
            parts.append(String(localized: "\(preview.warnings.count) 条核对提示"))
        }
        return parts.isEmpty ? String(localized: "解析详情") : parts.joined(separator: " · ")
    }

    /// Per-currency totals on one line. A single currency keeps the bare
    /// figure; several each carry their own symbol.
    private func totalsText(_ totals: [(currency: String, minorUnits: Int)], fallbackCurrency: String) -> String {
        guard totals.count > 1 else {
            return MoneyText.format(minorUnits: totals.first?.minorUnits ?? 0, currency: totals.first?.currency ?? fallbackCurrency, showsCurrency: false)
        }
        return totals.map { MoneyText.format(minorUnits: $0.minorUnits, currency: $0.currency) }.joined(separator: " · ")
    }

    private func kvRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Spacer()
            Text(value).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
        }
    }

    /// 待确认 / 已就绪 / 未勾选 / 全部 as one glass segment: the page opens on
    /// the entries that need the person, so the rest can be written as they are.
    private func reviewFilterBar(_ queue: ImportReviewQueue, selected: ImportReviewFilter) -> some View {
        Section {
            HStack(spacing: 2) {
                ForEach(ImportReviewFilter.allCases) { filter in
                    let isSelected = filter == selected
                    Button {
                        reviewFilter = filter
                    } label: {
                        HStack(spacing: 4) {
                            Text(filter.title).balancedFont(size: LedgerType.body, weight: isSelected ? .semibold : .regular)
                            Text("\(queue.count(for: filter))").balancedFont(size: LedgerType.note).monospacedDigit()
                                .foregroundStyle(BalancedPalette.meta)
                        }
                        .foregroundStyle(isSelected ? BalancedPalette.ink : BalancedPalette.meta)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background {
                            if isSelected { Capsule().fill(BalancedPalette.ink.opacity(0.08)) }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("import-filter-\(filter.rawValue)")
                }
            }
            .padding(3)
            .ledgerGlassField()
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private func entrySection(_ filter: ImportReviewFilter, ids: [String]) -> some View {
        let entriesByID = Dictionary(reviewedEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Section {
            if ids.isEmpty {
                Text(emptyFilterText(filter))
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 18)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("import-filter-empty")
            }
            ForEach(ids, id: \.self) { id in
                if let entry = entriesByID[id] {
                    ImportEntryReviewRow(
                        entry: entry,
                        included: includedEntryIDs.contains(entry.id),
                        category: LedgerCategoryLabel(account: entry.categoryAccount, labels: categoryLabels),
                        attention: attentionText(for: entry),
                        onToggle: { toggle(entry.id) },
                        onEdit: { editingEntry = entry }
                    )
                    .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 16))
                }
            }
        } footer: {
            Text("点按勾选框决定是否写入；点按一行其余位置打开编辑。")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .padding(.top, 8)
        }
    }

    private var categoryLabels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    private func emptyFilterText(_ filter: ImportReviewFilter) -> String {
        switch filter {
        case .pending: String(localized: "没有需要确认的交易，可以直接写入。")
        case .ready: String(localized: "还没有已就绪的交易。先处理待确认的几笔。")
        case .unchecked: String(localized: "所有交易都已勾选。")
        case .all: String(localized: "这份账单没有可导入的交易。不勾选任何交易时，只归档原始账单。")
        }
    }

    /// Why an included entry still waits for the person, in the order they'd fix it.
    private func attentionText(for entry: LedgerImportEntry) -> String? {
        guard includedEntryIDs.contains(entry.id) else { return nil }
        if ImportReviewQueue.isMissingAccount(entry.categoryAccount) { return String(localized: "缺少分类") }
        if ImportReviewQueue.isMissingAccount(entry.fundingAccount) { return String(localized: "缺少付款账户") }
        if entry.flag == "!" { return String(localized: "请对照原文核对金额") }
        return nil
    }

    private var batchTargetIDs: Set<String> {
        Set(reviewQueue.ids(for: activeFilter)).intersection(includedEntryIDs)
    }

    /// The ledger's own asset and liability accounts, including ones the
    /// person created: an import maps its payment side onto any of them.
    private var bulkFundingChoices: [LedgerAccountChoice] {
        (session.ledger?.accounts ?? [])
            .filter { ImportEntryAccounts.isFunding($0.account) }
            .map { account in
                LedgerAccountChoice(account: account.account,
                                    label: account.alias?.isEmpty == false ? account.alias! : account.label,
                                    group: account.group, active: account.active)
            }
    }

    private var bulkCategoryChoices: [LedgerAccountChoice] {
        (session.ledger?.accounts ?? [])
            .filter { $0.account.hasPrefix("Expenses:") || $0.account.hasPrefix("Income:") }
            .map { account in
                LedgerAccountChoice(account: account.account,
                                    label: account.alias?.isEmpty == false ? account.alias! : account.label,
                                    group: account.group, active: account.active)
            }
    }

    /// One selection model: batch edits act on the entries that are checked
    /// for writing within the current filter.
    private var batchSheet: some View {
        let targets = batchTargetIDs
        let uncheckedCount = reviewedEntries.count - includedEntryIDs.count
        return NavigationStack {
            List {
                Section {
                    TextField("travel, trip-2026", text: $bulkTagInput)
                        .balancedFont(size: LedgerType.body)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("import-bulk-tag-input")
                    HStack(spacing: 10) {
                        Button("添加标签") { applyBulkTags(mode: .add, to: targets) }
                            .buttonStyle(.balanced(.primary, disabled: targets.isEmpty))
                            .disabled(targets.isEmpty)
                            .accessibilityIdentifier("import-bulk-tag-add")
                        Button("移除标签") { applyBulkTags(mode: .remove, to: targets) }
                            .buttonStyle(.balanced(.outline, disabled: targets.isEmpty))
                            .disabled(targets.isEmpty)
                            .accessibilityIdentifier("import-bulk-tag-remove")
                    }
                    .listRowSeparator(.hidden)
                } header: {
                    TerminalSectionLabel(text: String(localized: "标签")).listRowBackground(BalancedPalette.page)
                } footer: {
                    Text("作用于「\(activeFilter.title)」里已勾选的 \(targets.count) 笔。")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }

                Section {
                    NavigationLink {
                        LedgerAccountPicker(title: String(localized: "选择分类账户"), accounts: bulkCategoryChoices, selection: $bulkCategory)
                    } label: {
                        batchRowLabel(String(localized: "统一设置分类"),
                                      String(localized: "为这 \(targets.count) 笔选择同一个分类账户"))
                    }
                    .disabled(targets.isEmpty)
                    .accessibilityIdentifier("import-bulk-category")
                    NavigationLink {
                        LedgerAccountPicker(title: String(localized: "选择资金账户"), accounts: bulkFundingChoices, selection: $bulkFunding)
                    } label: {
                        batchRowLabel(String(localized: "统一设置资金账户"),
                                      String(localized: "这 \(targets.count) 笔从同一个账户付款或入账"))
                    }
                    .disabled(targets.isEmpty || bulkFundingChoices.isEmpty)
                    .accessibilityIdentifier("import-bulk-funding")
                    Button {
                        includedEntryIDs = Set(reviewedEntries.map(\.id))
                        persistDraft()
                    } label: {
                        batchRowLabel(String(localized: "全部勾选"), String(localized: "把 \(uncheckedCount) 笔未勾选的也加入写入"))
                    }
                    .disabled(uncheckedCount == 0)
                    .accessibilityIdentifier("import-select-all")
                    Button {
                        includedEntryIDs = []
                        persistDraft()
                    } label: {
                        batchRowLabel(String(localized: "全部取消勾选"), String(localized: "不写入交易时，只归档原始账单"))
                    }
                    .disabled(includedEntryIDs.isEmpty)
                    .accessibilityIdentifier("import-deselect-all")
                } header: {
                    TerminalSectionLabel(text: String(localized: "也可以")).listRowBackground(BalancedPalette.page)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("批量修改")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { batchSheetPresented = false }
                        .accessibilityIdentifier("import-batch-done")
                }
            }
            .onChange(of: bulkCategory) { _, account in
                applyBulkCategory(account, to: targets)
            }
            .onChange(of: bulkFunding) { _, account in
                applyBulkFunding(account, to: targets)
            }
        }
    }

    private func batchRowLabel(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
            Text(detail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// `.sheet-actions` on glass: status lines above 批量… and the write action.
    /// The write button stays enabled on an empty selection: 仅归档账单 is a
    /// real, supported action.
    /// `identifier` tells the two bars apart while one page slides over the other.
    private func commitBar(_ preview: LedgerImportPreview, identifier: String) -> some View {
        VStack(spacing: 10) {
            if let editedEntryStatus {
                Text(editedEntryStatus).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("import-edit-saved-status")
            }
            if let commitErrorMessage {
                VStack(alignment: .leading, spacing: 3) {
                    Text(commitOutcomeNeedsReconciliation ? "保存结果待确认" : "保存没有完成")
                        .balancedFont(size: LedgerType.note, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                    Text(commitErrorMessage).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("import-commit-error")
            }
            HStack(spacing: 10) {
                if !commitOutcomeNeedsReconciliation {
                    Button("批量") { batchSheetPresented = true }
                        .buttonStyle(.balanced(.outline, disabled: isCommitting))
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(isCommitting)
                        .accessibilityIdentifier(identifier == "import-commit" ? "import-batch" : "\(identifier)-batch")
                }

                Button {
                    if commitOutcomeNeedsReconciliation {
                        startCommitReconciliation()
                    } else {
                        if session.localRepository != nil { Task { await prepareLocalImport() } }
                        else { confirmationPresented = true }
                    }
                } label: {
                    ZStack {
                        Text(commitButtonLabel).opacity(isCommitting ? 0 : 1).lineLimit(1).minimumScaleFactor(0.8)
                        if isCommitting { ProgressView().tint(BalancedPalette.onFill) }
                    }
                }
                .buttonStyle(.balanced(.primary))
                .disabled(isCommitting)
                .accessibilityLabel(commitButtonTitle)
                .accessibilityValue(commitButtonAccessibilityValue)
                .accessibilityHint(commitButtonAccessibilityHint)
                .accessibilityIdentifier(identifier)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
        .ledgerGlassDock()
    }

    /// Plays the completion reveal once, after the write sheet has started to
    /// leave so the reveal is not spent behind it. Keyframe animators hold their
    /// final value, so a later re-appearance keeps the page drawn.
    private func revealCompletionIfReady() {
        guard !completionStartsDrawn, !completionRevealTrigger, commitResult != nil, preparedBookkeeping == nil else { return }
        completionRevealTrigger = true
    }

    /// UI-test fixtures (see `LedgerMotion.allowsAmbientMotion`) assert the
    /// heading the moment the page exists, so they get the drawn page directly.
    private var completionStartsDrawn: Bool { reduceMotion || !LedgerMotion.allowsAmbientMotion }

    /// The written batch as a closed account: the double rule, the totals the
    /// person just confirmed, then where to go next.
    private func completionView(_ result: LedgerImportCommitResult) -> some View {
        LedgerUIFormPage(style: Self.completionStyle, identifier: "native-import-complete",
                         sections: [LedgerUIFormSection(id: "written", items: completionItems(result))], host: { id in
            AnyView(StatusBanner(message: (id == "cleanup" ? result.runtimeCleanupError : result.gmailPendingStatusWarning) ?? "") {
                cleanupWarningDismissed = true
            }.padding(.top, 12))
        })
        .ledgerListInPlace()
        .padding(.horizontal, horizontalSizeClass == .regular ? LedgerLayout.regularPagePadding : 0)
        .background(BalancedPalette.page)
        .onAppear(perform: revealCompletionIfReady)
        .onChange(of: preparedBookkeeping == nil) { _, _ in revealCompletionIfReady() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("完成") { dismiss() }
                .buttonStyle(.balanced(.primary))
                .accessibilityIdentifier("import-finish")
                .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
                .ledgerGlassDock()
        }
    }

    private static let completionStyle: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.page
        style.top = 0
        return style
    }()

    private func completionItems(_ result: LedgerImportCommitResult) -> [LedgerUIFormItem] {
        var items: [LedgerUIFormItem] = [.content(id: "closing", completionHead(result))]
        if result.count > 0 { items.append(.content(id: "settled", completionFigures(result))) }
        if result.readModelPending == true, let progress = session.importIndexProgress {
            let indexed = progress.phase == .indexed
            items.append(.content(id: "index", LedgerUIImportOutcome(
                title: indexed ? String(localized: "索引已完成") : String(localized: "正在更新索引"),
                detail: indexed ? String(localized: "最新数据已经可以查询。") : String(localized: "系统允许实时活动时会显示在灵动岛。"),
                busy: !indexed, identifier: "import-index-progress")))
        }
        if let documentFile = result.documentFile {
            items.append(.content(id: "document", LedgerUIImportOutcome(
                title: String(localized: "归档位置"), detail: URL(fileURLWithPath: documentFile).lastPathComponent, mono: true)))
        }
        if !cleanupWarningDismissed {
            if result.runtimeCleanupError != nil { items.append(.hosted(id: "cleanup")) }
            if result.gmailPendingStatusWarning != nil { items.append(.hosted(id: "gmail")) }
        }
        let unclassified = committedEntries.filter { ImportReviewQueue.isMissingAccount($0.categoryAccount) }.count
        if unclassified > 0 {
            items.append(.content(id: "next", LedgerUIFormWords(text: String(localized: "接下来"),
                                                                insets: NSDirectionalEdgeInsets(top: 24, leading: 20, bottom: 6, trailing: 20))))
            items.append(.content(id: "unclassified", LedgerUIImportOutcome(
                title: String(localized: "整理 \(unclassified) 笔未分类"), detail: String(localized: "这批里分类仍是 Unknown 的交易"), least: 48,
                identifier: "import-open-pending", value: String(localized: "待整理"), tap: LedgerUIFormAction { pendingInboxPresented = true })))
        }
        return items
    }

    private func completionHead(_ result: LedgerImportCommitResult) -> LedgerUIImportClosing {
        var lines = [LedgerUIImportClosing.Line(text: completionDetail(result))]
        if let fills = result.postDateFillCount, fills > 0 {
            lines.append(.init(text: String(localized: "另为 \(fills) 笔已有交易补写了记账日。"), identifier: "import-post-date-fill-count"))
        }
        if let skipped = result.skippedDuplicateCount, skipped > 0 {
            lines.append(.init(text: String(localized: "\(skipped) 笔账本里已经有了，没有重复写入。"), identifier: "import-skipped-duplicate-count"))
        }
        return LedgerUIImportClosing(
            title: result.count == 0 ? String(localized: "账单已归档") : String(localized: "已写入 \(result.count) 条交易"),
            lines: lines, drawn: completionStartsDrawn || completionRevealTrigger,
            reveal: completionStartsDrawn ? nil : completionReveal)
    }

    private func completionFigures(_ result: LedgerImportCommitResult) -> LedgerUIImportSettled {
        let currency = committedEntries.first?.currency ?? reviewedEntries.first?.currency ?? "CNY"
        var lines: [LedgerUIImportSettled.Line] = []
        if !committedEntries.isEmpty {
            lines.append(.init(title: String(localized: "写入金额合计"),
                               value: totalsText(ImportReviewTotals.byCurrency(committedEntries), fallbackCurrency: currency)))
            if reviewedEntries.count > committedEntries.count {
                lines.append(.init(title: String(localized: "未写入"), value: "\(reviewedEntries.count - committedEntries.count)" + String(localized: " 笔")))
            }
        }
        if let preview, preview.skippedDuplicateCount > 0 {
            lines.append(.init(title: String(localized: "重复，已跳过"), value: "\(preview.skippedDuplicateCount)" + String(localized: " 行")))
        }
        return LedgerUIImportSettled(
            headline: preview.map { providerLabel($0.provider) + " · " + importRangeText($0) }, lines: lines,
            title: String(localized: "写入"), value: String(localized: "\(result.count) 笔"), top: 16, bottom: 14, headRoom: 10, lastRoom: 12)
    }

    private func completionDetail(_ result: LedgerImportCommitResult) -> String {
        if commitWasReconciled {
            return String(localized: "保存响应中断，但已通过导入归档确认账本写入完成。")
        }
        guard result.readModelPending == true else { return String(localized: "账本和导入记录已经更新。") }
        return session.importIndexProgress?.phase == .indexed
            ? String(localized: "账本写入和索引更新已经完成。")
            : String(localized: "账本写入完成，正在等待索引更新。")
    }

    private func importAccountChoices(for entry: LedgerImportEntry) -> [LedgerAccountChoice] {
        var choices = Dictionary(uniqueKeysWithValues: (session.ledger?.accounts ?? []).map { account in
            (
                account.account,
                LedgerAccountChoice(
                    account: account.account,
                    label: account.alias?.isEmpty == false ? account.alias! : account.label,
                    group: account.group,
                    active: account.active
                )
            )
        })
        let currentAccounts = Set(
            entry.postings.map(\.account) + [entry.categoryAccount, entry.fundingAccount]
        )
        for account in currentAccounts where choices[account] == nil {
            choices[account] = LedgerAccountChoice(
                account: account,
                label: account.split(separator: ":").last.map(String.init) ?? account,
                group: "current",
                active: true
            )
        }
        return choices.values.sorted { left, right in
            if left.active != right.active { return left.active && !right.active }
            let labelOrder = left.label.localizedStandardCompare(right.label)
            return labelOrder == .orderedSame
                ? left.account.localizedStandardCompare(right.account) == .orderedAscending
                : labelOrder == .orderedAscending
        }
    }

    private func applyEditedEntry(_ updated: LedgerImportEntry) {
        guard let index = reviewedEntries.firstIndex(where: { $0.id == updated.id }) else { return }
        reviewedEntries[index] = updated
        let name = updated.payee.trimmingCharacters(in: .whitespacesAndNewlines)
        editedEntryStatus = String(localized: "\(name.isEmpty ? String(localized: "这条交易") : "“\(name)”")的修改已保存到本次预览")
        editSaveFeedback &+= 1
        persistDraft()
    }

    private var selectedProviderDetail: String {
        guard let providerOverride else { return String(localized: "根据文件名和账单结构选择渠道") }
        return providers.first(where: { $0.id == providerOverride })?.detail ?? String(localized: "使用指定渠道生成预览")
    }

    private var fileSizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file)
    }

    private var commitActionTitle: String {
        selectedEntries.isEmpty ? String(localized: "仅归档账单") : String(localized: "写入 \(selectedEntries.count) 条交易")
    }

    /// `commitButtonTitle` as the button prints it, shorter for the usual write.
    private var commitButtonLabel: String {
        guard commitButtonTitle == commitActionTitle, !selectedEntries.isEmpty else { return commitButtonTitle }
        return String(localized: "写入 \(selectedEntries.count) 笔")
    }

    private var commitButtonTitle: String {
        if isCommitting {
            return commitOutcomeNeedsReconciliation ? String(localized: "正在核对保存结果") : String(localized: "正在验证并写入账本")
        }
        if commitOutcomeNeedsReconciliation { return String(localized: "重新检查保存结果") }
        return commitErrorMessage == nil ? commitActionTitle : String(localized: "重试保存")
    }

    private var commitButtonAccessibilityValue: String {
        if isCommitting { return String(localized: "处理中") }
        if commitOutcomeNeedsReconciliation { return String(localized: "保存结果待确认") }
        return commitErrorMessage == nil ? String(localized: "可以提交") : String(localized: "上次保存失败")
    }

    private var commitButtonAccessibilityHint: String {
        if isCommitting { return String(localized: "请稍候，完成后会显示保存结果") }
        if commitOutcomeNeedsReconciliation { return String(localized: "只检查导入归档，不会再次提交") }
        return String(localized: "保存前会再次校验预览与账本")
    }

    private var commitConfirmationDetail: String {
        if selectedEntries.isEmpty {
            return String(localized: "原始账单会进入归档记录，交易账本保持不变。")
        }
        return String(localized: "将在这台设备校验预览和账本，写入 \(selectedEntries.count) 条交易。")
    }

    private func providerLabel(_ id: String) -> String {
        providers.first(where: { $0.id == id })?.label
            ?? LedgerImportChannelRegistry.current.display(id).label
    }

    private func confidenceText(_ confidence: String) -> String {
        switch confidence {
        case "high": String(localized: "高置信度")
        case "medium": String(localized: "中等置信度")
        default: String(localized: "需要重点核对")
        }
    }

    private func importRangeText(_ preview: LedgerImportPreview) -> String {
        if let start = preview.dateStart, let end = preview.dateEnd, start != end {
            return String(localized: "\(start) 至 \(end)")
        }
        return preview.dateEnd ?? preview.dateStart ?? String(localized: "日期范围未知")
    }

    /// Fill ids to decline, limited to the preview's own fills; nil when none.
    private func declinedPostDateFills(_ preview: LedgerImportPreview) -> [String]? {
        let declined = (preview.postDateFills ?? []).map(\.id).filter { excludedPostDateFillIDs.contains($0) }
        return declined.isEmpty ? nil : declined
    }

    private func togglePostDateFill(_ id: String) {
        if excludedPostDateFillIDs.contains(id) {
            excludedPostDateFillIDs.remove(id)
        } else {
            excludedPostDateFillIDs.insert(id)
        }
        persistDraft()
    }

    /// Bank rows the server matched to existing Alipay/WeChat entries: their post
    /// date is written onto those entries, so they never appear as new rows.
    @ViewBuilder
    private func postDateFillSection(_ preview: LedgerImportPreview) -> some View {
        let fills = preview.postDateFills ?? []
        if !fills.isEmpty {
            let included = fills.filter { !excludedPostDateFillIDs.contains($0.id) }.count
            Section {
                ForEach(fills) { fill in
                    ImportPostDateFillRow(fill: fill, included: !excludedPostDateFillIDs.contains(fill.id)) {
                        togglePostDateFill(fill.id)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 16))
                }
            } header: {
                TerminalSectionLabel(text: String(localized: "补写记账日 \(included) / \(fills.count)"))
                    .listRowBackground(BalancedPalette.page)
            } footer: {
                Text("这些银行行与账本里已有的支付宝/微信/美团分录金额一致，写入时只把记账日补到已有分录上，不新增交易。取消勾选则跳过补写。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("import-post-date-fills")
        }
    }

    private func toggle(_ id: String) {
        if includedEntryIDs.contains(id) {
            includedEntryIDs.remove(id)
        } else {
            includedEntryIDs.insert(id)
        }
        persistDraft()
    }

    private func applyBulkTags(mode: ImportBulkTagMode, to ids: Set<String>) {
        guard !ids.isEmpty else { return }
        do {
            reviewedEntries = try ImportBulkEdit.applyingTags(bulkTagInput, mode: mode, to: reviewedEntries, ids: ids)
            bulkTagInput = ""
            errorMessage = nil
            editedEntryStatus = mode == .add
                ? String(localized: "已为 \(ids.count) 笔交易添加标签")
                : String(localized: "已从 \(ids.count) 笔交易移除标签")
            editSaveFeedback &+= 1
            persistDraft()
        } catch {
            errorMessage = error.localizedDescription
            failureFeedback &+= 1
        }
    }

    private func applyBulkCategory(_ account: String, to ids: Set<String>) {
        guard !account.isEmpty else { return }
        var skipped = 0
        for index in reviewedEntries.indices where ids.contains(reviewedEntries[index].id) {
            let entry = reviewedEntries[index]
            let allowed = importAccountChoices(for: entry).map(\.account)
            if let updated = ImportEntryAccounts.applying(category: account, funding: entry.fundingAccount,
                                                          to: entry, allowed: allowed) {
                reviewedEntries[index] = updated
            } else {
                skipped += 1
            }
        }
        bulkCategory = ""
        errorMessage = skipped == 0 ? nil
            : String(localized: "\(skipped) 笔包含复杂分录或账户冲突，分类没有修改，请逐笔编辑。")
        editedEntryStatus = String(localized: "已为 \(ids.count - skipped) 笔交易设置分类")
        persistDraft()
    }

    private func applyBulkFunding(_ account: String, to ids: Set<String>) {
        guard !account.isEmpty else { return }
        var skipped = 0
        for index in reviewedEntries.indices where ids.contains(reviewedEntries[index].id) {
            let entry = reviewedEntries[index]
            let allowed = importAccountChoices(for: entry).map(\.account)
            if let updated = ImportEntryAccounts.applying(category: entry.categoryAccount, funding: account,
                                                          to: entry, allowed: allowed) {
                reviewedEntries[index] = updated
            } else {
                skipped += 1
            }
        }
        bulkFunding = ""
        errorMessage = skipped == 0 ? nil
            : String(localized: "\(skipped) 笔包含复杂分录或账户冲突，资金账户没有修改，请逐笔编辑。")
        editedEntryStatus = String(localized: "已为 \(ids.count - skipped) 笔交易设置资金账户")
        persistDraft()
    }

    /// Previous / next within the filter the editor was opened from, so the
    /// person can work through 待确认 without returning to the list.
    private func editorPosition(for id: String) -> ImportEditorPosition? {
        // Opened from 逐笔确认, the page itself goes from entry to entry.
        guard route == .entries, let position = reviewQueue.position(of: id, in: activeFilter) else { return nil }
        return ImportEditorPosition(title: activeFilter.title, index: position.index, count: position.count)
    }

    private func nextEditorID(from id: String, offset: Int) -> String? {
        let queue = reviewQueue
        if let neighbor = queue.neighbor(of: id, in: activeFilter, offset: offset) { return neighbor }
        return offset > 0 ? queue.ids(for: activeFilter).first { $0 != id } : nil
    }

    /// Replacing the sheet's item swaps the editor in place; nil closes it.
    private func openEditor(_ id: String?) {
        editingEntry = id.flatMap { id in reviewedEntries.first { $0.id == id } }
    }

    private func generatePreview() async {
        guard !isPreparing else { return }
        guard !file.isImage else {
            errorMessage = String(localized: "截图和照片没法直接导入。请改用银行导出的 CSV、Excel 或文字版 PDF；设置好模型后，也可以交给 Pilot 读。")
            return
        }
        isPreparing = true
        errorMessage = nil
        defer { isPreparing = false }
        do {
            let updated = try await session.previewImport(
                file: file,
                provider: providerOverride,
                alipayFundRounding: alipayFundRounding,
                archivePassword: archivePassword,
                columns: mayBeTable ? tableColumns : nil
            )
            guard !Task.isCancelled else { return }
            tableChoice = nil
            archivePassword = ""
            preview = updated
            reviewedEntries = updated.entries
            includedEntryIDs = updated.defaultIncludedEntryIDs
            startConfirming()
            excludedPostDateFillIDs = []
            reviewFilter = nil
            bulkTagInput = ""
            commitErrorMessage = nil
            commitOutcomeNeedsReconciliation = false
            commitWasReconciled = false
            editedEntryStatus = nil
            persistDraft()
        } catch is CancellationError {
            return
        } catch {
            if tableColumns == nil, let choice = await unknownTable() {
                guard !Task.isCancelled else { return }
                tableChoice = choice
                return
            }
            tableChoice = nil
            tableColumns = nil
            archivePassword = ""
            errorMessage = error.localizedDescription
            failureFeedback &+= 1
        }
    }

    private var mayBeTable: Bool {
        LedgerImportTableChoice.fileExtensions.contains(file.fileExtension)
            && (providerOverride == nil || providerOverride == LedgerImportChannel.tableID)
    }

    /// The columns to confirm, when the file did not import because it is a
    /// table no channel knows.
    private func unknownTable() async -> LedgerImportTableChoice? {
        guard session.localRepository != nil, mayBeTable,
              let choice = try? await session.importTableChoice(file: file), !choice.recognized else { return nil }
        return choice
    }

    /// 重新选择各列: a table already confirmed, or read by a layout the app
    /// knows, that came out wrong.
    private func chooseColumnsAgain() async {
        guard let choice = try? await session.importTableChoice(file: file, columns: tableColumns) else { return }
        route = nil
        confirmQueue = nil
        finishedQueue = nil
        preview = nil
        tableChoice = choice
    }

    private func prepareLocalImport() async {
        guard let preview, let repository = session.localRepository, !isCommitting,
              session.phase == .ready, !session.privacyShielded else { return }
        let entries = selectedEntries
        committedEntries = entries
        isCommitting = true
        commitErrorMessage = nil
        defer { isCommitting = false }
        do {
            let prepared = try await repository.prepareImport(.init(importID: preview.importID,
                provider: preview.provider, entries: entries, excludedPostDateFills: declinedPostDateFills(preview)),
                additions: fundingAdditions(preview: preview, written: entries))
            guard !Task.isCancelled, session.phase == .ready, !session.privacyShielded,
                  session.currentLocalLedgerDescriptor?.id == repository.descriptor.id, selectedEntries == entries else {
                await repository.discardPrepared(prepared); return
            }
            preparedBookkeeping = prepared
        } catch { commitErrorMessage = error.localizedDescription }
    }

    private func startCommit() {
        guard let preview, !isCommitting else { return }
        let entries = selectedEntries
        committedEntries = entries
        isCommitting = true
        commitErrorMessage = nil
        commitOutcomeNeedsReconciliation = false
        Task { await commit(preview: preview, entries: entries) }
    }

    private func commit(preview: LedgerImportPreview, entries: [LedgerImportEntry]) async {
        defer { isCommitting = false }
        do {
            // A server ledger has no staged change to open the accounts in, so
            // they are opened just before the entries that need them.
            if session.localRepository == nil {
                for opening in fundingAdditions(preview: preview, written: entries).openings {
                    try await session.addAccount(account: opening.account, alias: opening.alias,
                                                 currency: opening.currency, date: opening.date)
                }
            }
            let result = try await session.commitImport(preview: preview, entries: entries,
                excludedPostDateFills: declinedPostDateFills(preview) ?? [])
            guard !Task.isCancelled else { return }
            commitResult = result
            discardDraft()
            session.startImportIndexTracking(
                result: result,
                providerLabel: providerLabel(preview.provider),
                baselineGitSHA: nil
            )
            onCommitted(result)
        } catch is CancellationError {
            return
        } catch {
            if LedgerImportCommitFailureDisposition(error: error) == .outcomeUnknown {
                await reconcileCommit(preview: preview, entries: entries)
            } else {
                commitErrorMessage = String(localized: "保存失败：\(error.localizedDescription) 你的核对修改仍在，可重试。")
                failureFeedback &+= 1
            }
        }
    }

    private func startCommitReconciliation() {
        guard let preview, !isCommitting else { return }
        let entries = selectedEntries
        isCommitting = true
        Task {
            await reconcileCommit(preview: preview, entries: entries)
            isCommitting = false
        }
    }

    private func reconcileCommit(preview: LedgerImportPreview, entries: [LedgerImportEntry]) async {
        let documents = try? await session.importDocuments()
        guard !Task.isCancelled else { return }
        if let document = documents.flatMap({
            LedgerImportCommitReconciliation.archivedDocument(importID: preview.importID, in: $0)
        }) {
            let result = LedgerImportCommitResult(
                ok: true,
                outputFile: nil,
                includeFile: nil,
                documentFile: document.path,
                count: entries.count,
                beanText: nil,
                readModelPending: nil,
                indexGitSHA: nil,
                runtimeCleanupError: nil,
                gmailPendingStatusWarning: nil
            )
            commitWasReconciled = true
            commitOutcomeNeedsReconciliation = false
            commitErrorMessage = nil
            commitResult = result
            discardDraft()
            onCommitted(result)
            return
        }
        commitOutcomeNeedsReconciliation = true
        commitErrorMessage = String(localized: "保存结果待确认：操作已中断，请先重新检查导入归档，再继续记账。")
        failureFeedback &+= 1
    }
}

private enum ImportEditorField: Hashable {
    case payee
    case narration
    case tags
    case amount
}

private struct ImportEntryEditor: View {
    @Environment(\.dismiss) private var dismiss

    let entry: LedgerImportEntry
    let accounts: [LedgerAccountChoice]
    let position: ImportEditorPosition?
    let onSave: (LedgerImportEntry) -> Void
    let onSaveAndNext: ((LedgerImportEntry) -> Void)?
    let onStep: (Int) -> Void

    @State private var date: Date
    @State private var flag: String
    @State private var payee: String
    @State private var narration: String
    @State private var tagsText: String
    @State private var amountText: String
    @State private var fundingAccount: String
    @State private var categoryAccount: String
    @State private var discardConfirmationPresented = false
    @FocusState private var focusedField: ImportEditorField?

    init(
        entry: LedgerImportEntry,
        accounts: [LedgerAccountChoice],
        position: ImportEditorPosition? = nil,
        onSave: @escaping (LedgerImportEntry) -> Void,
        onSaveAndNext: ((LedgerImportEntry) -> Void)? = nil,
        onStep: @escaping (Int) -> Void = { _ in }
    ) {
        self.entry = entry
        self.accounts = accounts
        self.position = position
        self.onSave = onSave
        self.onSaveAndNext = onSaveAndNext
        self.onStep = onStep
        _date = State(initialValue: Self.parseDate(entry.date) ?? Date())
        _flag = State(initialValue: entry.flag == "!" ? "!" : "*")
        _payee = State(initialValue: entry.payee)
        _narration = State(initialValue: entry.narration)
        _tagsText = State(initialValue: (entry.tags ?? []).joined(separator: " "))
        _amountText = State(initialValue: Self.amountText(
            entry.amount,
            fixedToMinorUnits: entry.supportsMainAmountEditing
        ))
        _fundingAccount = State(initialValue: entry.fundingAccount)
        _categoryAccount = State(initialValue: entry.categoryAccount)
    }

    private var parsedAmount: Double? {
        let normalized = amountText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        let components = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count <= 2,
              components.last.map({ $0.count <= 2 }) ?? true,
              let value = Double(normalized),
              value.isFinite,
              value > 0,
              value <= LedgerImportEntry.maximumEditableMainAmount else { return nil }
        return value
    }

    private var canSave: Bool {
        !fundingAccount.isEmpty
            && !categoryAccount.isEmpty
            && fundingAccount != categoryAccount
            && (!entry.supportsMainAmountEditing || parsedAmount != nil)
            && parsedTags != nil
    }

    private var parsedTags: [String]? {
        if tagsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        return try? LedgerTagRules.parse(tagsText)
    }

    private var hasChanges: Bool {
        Self.formatDate(date) != entry.date
            || flag != (entry.flag == "!" ? "!" : "*")
            || payee != entry.payee
            || narration != entry.narration
            || tagsText != (entry.tags ?? []).joined(separator: " ")
            || amountText != Self.amountText(entry.amount, fixedToMinorUnits: entry.supportsMainAmountEditing)
            || fundingAccount != entry.fundingAccount
            || categoryAccount != entry.categoryAccount
    }

    private var entryList: some View {
        List {
            if let position, position.count > 1 {
                Section {
                    queueHeader(position)
                }
                .listRowBackground(Color.clear)
            }
            Section("交易信息") {
                TextField("商家", text: $payee)
                    .textContentType(.organizationName)
                    .focused($focusedField, equals: .payee)
                    .accessibilityIdentifier("import-edit-payee")
                    .id(ImportEditorField.payee)
                TextField("标题", text: $narration)
                    .focused($focusedField, equals: .narration)
                    .accessibilityIdentifier("import-edit-narration")
                    .id(ImportEditorField.narration)
                DatePicker("日期", selection: $date, displayedComponents: .date)
                Picker("状态", selection: $flag) {
                    Text("已确认").tag("*")
                    Text("待核对").tag("!")
                }
            }
            Section {
                NavigationLink {
                    LedgerAccountPicker(title: String(localized: "选择来源账户"), accounts: accounts, selection: $fundingAccount)
                } label: {
                    LabeledContent("来源账户", value: accountChoice(fundingAccount).label)
                }
                .accessibilityIdentifier("import-edit-source-account")

                NavigationLink {
                    LedgerAccountPicker(title: String(localized: "选择目标账户"), accounts: accounts, selection: $categoryAccount)
                } label: {
                    LabeledContent("目标账户", value: accountChoice(categoryAccount).label)
                }
                .accessibilityIdentifier("import-edit-target-account")

                if fundingAccount == categoryAccount {
                    Text("来源账户和目标账户需使用不同账户。").foregroundStyle(BalancedPalette.expense)
                }
            } header: {
                Text("资金流向")
            }
            Section {
                LabeledContent(entry.currency) {
                    TextField("0.00", text: $amountText)
                        .font(.title2.monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.decimalPad)
                        .disabled(!entry.supportsMainAmountEditing)
                        .focused($focusedField, equals: .amount)
                        .accessibilityIdentifier("import-edit-amount")
                }
                .id(ImportEditorField.amount)
            } header: {
                Text("金额")
            } footer: {
                if entry.supportsMainAmountEditing {
                    Text(parsedAmount == nil ? "请输入大于 0 且最多两位小数的金额。" : "金额会同步应用到来源与目标分录。")
                        .foregroundStyle(parsedAmount == nil ? BalancedPalette.expense : BalancedPalette.secondary)
                } else {
                    Text("该交易包含拆分、多币种或价格信息，当前保留原分录金额。")
                }
            }
            Section {
                TextField("空格或逗号分隔", text: $tagsText)
                    // Tags are ASCII only; a Pinyin keyboard would hold them as uncommitted marked text.
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .tags)
                    .accessibilityIdentifier("import-edit-tags")
                    .id(ImportEditorField.tags)
            } header: {
                Text("标签")
            } footer: {
                if parsedTags == nil {
                    Text("标签仅支持字母、数字、下划线和连字符，单个最长 64 个字符。")
                        .foregroundStyle(BalancedPalette.expense)
                } else {
                    Text("保存后返回核对，确认导入时才会写入账本。")
                }
            }
            Section {
                if let method = entry.method, !method.isEmpty {
                    LabeledContent("支付方式", value: method)
                }
                if let orderID = entry.orderID, !orderID.isEmpty {
                    LabeledContent("订单号") {
                        Text(orderID).balancedMono(size: LedgerType.note).textSelection(.enabled)
                    }
                }
                ForEach(Array(entry.postings.enumerated()), id: \.offset) { _, posting in
                    LabeledContent {
                        Text(posting.amount + " " + posting.currency).monospacedDigit()
                    } label: {
                        Text(posting.account).balancedMono(size: LedgerType.note).textSelection(.enabled)
                    }
                }
            } header: {
                Text("原始账单")
            }
        }
        .accessibilityIdentifier("import-edit-content")
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                entryList
                    // The keyboard's own avoidance ignores the bar below, so a
                    // focused 标签 ended up under it or under the keys. Scroll
                    // once the keyboard is up, and when focus moves under it.
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                        reveal(focusedField, in: proxy)
                    }
                    .onChange(of: focusedField) { previous, field in
                        if previous != nil { reveal(field, in: proxy) }
                    }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let position, position.count > 1, onSaveAndNext != nil {
                    HStack(spacing: 10) {
                        Button("跳过") { onStep(1) }
                            .buttonStyle(.balanced(.outline, disabled: hasChanges))
                            .disabled(hasChanges)
                            .accessibilityIdentifier("import-edit-skip")
                        Button("保存，下一条", action: saveAndNext)
                            .buttonStyle(.balanced(.primary, disabled: !canSave))
                            .disabled(!canSave)
                            .accessibilityIdentifier("import-edit-save-next")
                    }
                    .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
                    .ledgerGlassDock()
                }
            }
            .navigationTitle("编辑交易")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: requestDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存修改", action: save)
                        .disabled(!canSave)
                        .accessibilityIdentifier("import-edit-save")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focusedField = nil }
                        .accessibilityIdentifier("import-edit-keyboard-done")
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(hasChanges)
        .alert("放弃交易修改？", isPresented: $discardConfirmationPresented) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("这条交易将保留打开编辑页时的内容。")
        }
    }

    private func reveal(_ field: ImportEditorField?, in proxy: ScrollViewProxy) {
        guard let field else { return }
        withLedgerAnimation(LedgerMotion.disclose) { proxy.scrollTo(field, anchor: .center) }
    }

    /// 待确认 2 / 5 with previous / next. Moving away is blocked while this
    /// entry has unsaved edits, so nothing is dropped silently.
    private func queueHeader(_ position: ImportEditorPosition) -> some View {
        HStack(spacing: 12) {
            Text("\(position.title) \(position.index) / \(position.count)")
                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button { onStep(-1) } label: {
                    Image(systemName: "chevron.up").frame(width: 40, height: 36)
                }
                .disabled(hasChanges || position.index <= 1)
                .accessibilityLabel("上一条")
                .accessibilityIdentifier("import-edit-previous")
                Button { onStep(1) } label: {
                    Image(systemName: "chevron.down").frame(width: 40, height: 36)
                }
                .disabled(hasChanges || position.index >= position.count)
                .accessibilityLabel("下一条")
                .accessibilityIdentifier("import-edit-next")
            }
            .buttonStyle(.plain)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(BalancedPalette.ink)
            .ledgerGlassControl()
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 0))
    }

    private func saveAndNext() {
        guard canSave, let onSaveAndNext else { return }
        focusedField = nil
        onSaveAndNext(reviewedEntry)
    }

    private var reviewedEntry: LedgerImportEntry {
        entry.applyingReviewEdits(
            date: Self.formatDate(date),
            flag: flag,
            payee: payee,
            narration: narration,
            amount: parsedAmount ?? entry.amount,
            categoryAccount: categoryAccount,
            fundingAccount: fundingAccount,
            tags: parsedTags ?? entry.tags ?? []
        )
    }

    private func requestDismiss() {
        focusedField = nil
        if hasChanges { discardConfirmationPresented = true }
        else { dismiss() }
    }

    private func save() {
        guard canSave else { return }
        focusedField = nil
        onSave(reviewedEntry)
        dismiss()
    }

    private func accountChoice(_ account: String) -> LedgerAccountChoice {
        accounts.first(where: { $0.account == account })
            ?? LedgerAccountChoice(account: account, label: account, group: "current", active: true)
    }

    private static func parseDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }

    private static func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func amountText(_ amount: Double, fixedToMinorUnits: Bool) -> String {
        if fixedToMinorUnits {
            return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), amount)
        }
        return String(amount)
    }
}

struct ImportEditorPosition: Equatable {
    let title: String
    let index: Int
    let count: Int
}

/// `.imp` — a flat checkbox box, who/meta/cat stacked left, amount right.
/// An entry that still needs the person says why in ink; a tap opens the
/// editor. Excluded rows dim to ink-3 rather than drawing a status colour.
private struct ImportEntryReviewRow: View {
    let entry: LedgerImportEntry
    let included: Bool
    let category: LedgerCategoryLabel
    let attention: String?
    let onToggle: () -> Void
    let onEdit: () -> Void

    private var payeeText: String {
        entry.payee.isEmpty ? String(localized: "未命名交易") : entry.payee
    }

    private var metaText: String {
        let detail = [entry.method, entry.narration.isEmpty ? nil : entry.narration]
            .compactMap { $0 }.filter { !$0.isEmpty }.first ?? String(localized: "无摘要")
        return "\(entry.date) · \(detail)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: onToggle) {
                ZStack {
                    Rectangle().fill(included ? BalancedPalette.ink : Color.clear)
                    Rectangle().stroke(included ? BalancedPalette.ink : BalancedPalette.edge, lineWidth: 1)
                }
                .frame(width: 18, height: 18)
                .frame(width: 44, height: 44)
                // A clear fill is not hit-tested, so an excluded entry would
                // only respond on its 1pt border without an explicit shape.
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(included ? "排除 \(payeeText)" : "包含 \(payeeText)")
            .accessibilityIdentifier("import-entry-toggle-\(entry.id)")

            VStack(alignment: .leading, spacing: 0) {
                Button(action: onEdit) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(payeeText)
                                .balancedFont(size: LedgerType.body, weight: .medium)
                                .foregroundStyle(included ? BalancedPalette.ink : BalancedPalette.meta)
                                .lineLimit(1)
                            Text(metaText)
                                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                                .lineLimit(1)
                            // Wraps with the text size instead of cutting the
                            // category off; a missing one is outlined.
                            LedgerCategoryTag(label: category, identifier: "import-entry-category-\(entry.id)")
                            if let suggestion = entry.suggestionText {
                                Text(suggestion)
                                    .balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("import-entry-suggestion-\(entry.id)")
                            }
                            if let tags = entry.tags, !tags.isEmpty {
                                Text(tags.prefix(2).map { "#\($0)" }.joined(separator: " "))
                                    .balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta).lineLimit(1)
                            }
                            if let hint = entry.duplicateHint {
                                Text(hint.summary)
                                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.top, 2)
                                    .accessibilityIdentifier("import-entry-duplicate-hint-\(entry.id)")
                            }
                            if let attention {
                                HStack(spacing: 6) {
                                    Circle().stroke(BalancedPalette.ink, lineWidth: 1.5).frame(width: 6, height: 6)
                                    Text(attention).balancedFont(size: LedgerType.note, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.top, 2)
                                .accessibilityIdentifier("import-entry-attention-\(entry.id)")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(importAmountText(entry))
                            .font(BalancedWeight.medium.font(size: LedgerType.body, relativeTo: .body))
                            .monospacedDigit().foregroundStyle(included ? BalancedPalette.ink : BalancedPalette.meta)
                            .lineLimit(1).fixedSize()
                    }
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("打开编辑")
                .accessibilityIdentifier("import-entry-edit-\(entry.id)")
            }
        }
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
    }

    private func importAmountText(_ entry: LedgerImportEntry) -> String {
        let minorUnits = Int((entry.amount * 100).rounded())
        // Direction comes from the funding posting, as the ledger will record it:
        // money leaving the funding account is "−", money entering it is "+".
        let fundingAmount = entry.postings.first { $0.account == entry.fundingAccount }.flatMap { Double($0.amount) } ?? 0
        let sign = fundingAmount < 0 ? "−" : fundingAmount > 0 ? "+" : ""
        return sign + MoneyText.format(minorUnits: minorUnits, currency: entry.currency, showsCurrency: false)
    }
}

/// One matched bank row: the existing entry it belongs to and the post date
/// the commit writes onto it. Same flat checkbox as the entry rows.
struct ImportPostDateFillRow: View {
    let fill: LedgerImportPostDateFill
    let included: Bool
    let onToggle: () -> Void

    private var payeeText: String {
        let name = fill.payee.isEmpty ? fill.narration : fill.payee
        return name.isEmpty ? String(localized: "未命名交易") : name
    }

    private var amountText: String {
        let unsigned = fill.amount.hasPrefix("-") ? String(fill.amount.dropFirst()) : fill.amount
        return "\(unsigned) \(fill.currency)"
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Rectangle().fill(included ? BalancedPalette.ink : Color.clear)
                    Rectangle().stroke(included ? BalancedPalette.ink : BalancedPalette.edge, lineWidth: 1)
                }
                .frame(width: 18, height: 18)
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(payeeText)
                        .balancedFont(size: LedgerType.body, weight: .medium)
                        .foregroundStyle(included ? BalancedPalette.ink : BalancedPalette.meta)
                        .lineLimit(1)
                    Text("\(fill.date) · 银行 \(fill.bankPayee)")
                        .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                        .lineLimit(1)
                    Text("记账日 \(fill.postDate)")
                        .balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(amountText)
                    .font(BalancedWeight.medium.font(size: LedgerType.body, relativeTo: .body))
                    .monospacedDigit().foregroundStyle(included ? BalancedPalette.ink : BalancedPalette.meta)
                    .lineLimit(1).fixedSize()
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(included ? "跳过为 \(payeeText) 补写记账日" : "为 \(payeeText) 补写记账日")
        .accessibilityIdentifier("import-post-date-fill-\(fill.id)")
    }
}
