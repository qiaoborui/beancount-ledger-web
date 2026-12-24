import SwiftUI
import UniformTypeIdentifiers

struct ImportHistoryView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// Set under a local ledger's icon bar (`LedgerIconTabs`).
    @Environment(\.ledgerIconTabBar) private var iconTabBar

    var isRoot = false

    @State private var sharedItems: [LedgerSharedImportInbox.Item] = []
    @State private var activeSharedItem: LedgerSharedImportInbox.Item?
    @State private var sharedItemToRemove: LedgerSharedImportInbox.Item?
    @State private var sharedInboxError: String?
    @State private var documents: [LedgerImportDocument] = []
    @State private var errorMessage: String?
    @State private var isLoading = true
    @State private var isRefreshing = false
    @State private var loadedAt: Date?
    @State private var providers: [LedgerImportProviderInfo] = []
    @State private var fileImporterPresented = false
    @State private var activeImportFile: LedgerImportSelectedFile?
    @State private var importDraft: LedgerImportDraft?
    @State private var showsAllDocuments = false
    @State private var isReadingFile = false
    @State private var debugImportFlowPresented = false
    @State private var postDateBackfillPresented = false
    @State private var gmailStatus: LedgerGmailStatus?
    @State private var gmailPending: [LedgerGmailPendingImport] = []
    @State private var gmailErrorMessage: String?
    @State private var gmailResultMessage: String?
    @State private var isLoadingGmail = true
    @State private var gmailAction: GmailAction?
    @State private var gmailReview: GmailImportReview?
    @State private var disconnectConfirmationPresented = false
    @State private var pendingToDismiss: LedgerGmailPendingImport?
    @State private var gmailRealtimeConnected = false
    @State private var handledGmailOAuthResultID: UUID?
    @State private var gmailLoadGeneration = 0
    /// The page's bottom safe area outside the import dock.
    @State private var pageBottomInset: CGFloat = 0

    private static let supportedFileTypes = LedgerMobileImportCapabilities.supportedManualFileExtensions
        .compactMap { UTType(filenameExtension: String($0.dropFirst())) }

    private var statuses: [LedgerImportChannelStatus] {
        LedgerImportHistory.channelStatuses(documents: documents)
    }

    private var sortedDocuments: [LedgerImportDocument] {
        LedgerImportHistory.sortedDocuments(documents)
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if isLoading && documents.isEmpty && sharedItems.isEmpty {
                    loadingState
                } else if documents.isEmpty && sharedItems.isEmpty, let errorMessage {
                    failureState(errorMessage)
                } else {
                    content
                }
            }
        }
        .background(BalancedPalette.page)
        .ledgerNavigation(String(localized: "导入"), isRoot: isRoot)
        .fileImporter(
            isPresented: $fileImporterPresented,
            allowedContentTypes: Self.supportedFileTypes + [UTType(filenameExtension: "bean", conformingTo: .plainText)!],
            allowsMultipleSelection: false
        ) { result in
            Task { await handleFileSelection(result) }
        }
        .sheet(item: $activeImportFile, onDismiss: {
            activeSharedItem = nil
            loadImportDraft()
        }) { file in
            if file.fileExtension == ".bean" {
                BeanTransactionImportView(file: file) {
                    let completedItem = activeSharedItem
                    Task {
                        if let completedItem { await removeSharedItem(completedItem) }
                        await load(replacingContent: false)
                    }
                }.environmentObject(session)
            } else {
                NativeImportFlowView(file: file, providers: providers) { _ in
                    let completedItem = activeSharedItem
                    Task {
                        if let completedItem { await removeSharedItem(completedItem) }
                        await load(replacingContent: false)
                    }
                }
                .environmentObject(session)
            }
        }
        .sheet(isPresented: $postDateBackfillPresented) {
            PostDateBackfillView {
                Task { await load(replacingContent: false) }
            }
            .environmentObject(session)
        }
        .sheet(item: $gmailReview) { review in
            NativeImportFlowView(preview: review.preview, providers: providers) { _ in
                Task { await refreshAll(replacingContent: false) }
            }
            .environmentObject(session)
        }
        .confirmationDialog(
            "断开 Gmail？",
            isPresented: $disconnectConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("断开 Gmail", role: .destructive) {
                Task { await disconnectGmail() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("服务器会撤销授权并停止接收新邮件；已有导入记录和账本内容不会删除。")
        }
        .confirmationDialog(
            "忽略这封账单？",
            isPresented: Binding(
                get: { pendingToDismiss != nil },
                set: { if !$0 { pendingToDismiss = nil } }
            ),
            presenting: pendingToDismiss
        ) { item in
            Button("忽略账单", role: .destructive) {
                Task { await dismissPending(item) }
            }
            Button("取消", role: .cancel) { pendingToDismiss = nil }
        } message: { item in
            Text("“\(pendingTitle(item))”会从待核对列表移除，不会写入账本。")
        }
        .confirmationDialog("移除待导入文件？", isPresented: Binding(
            get: { sharedItemToRemove != nil },
            set: { if !$0 { sharedItemToRemove = nil } }
        ), presenting: sharedItemToRemove) { item in
            Button("移除副本", role: .destructive) {
                Task { await removeSharedItem(item) }
                sharedItemToRemove = nil
            }
            Button("取消", role: .cancel) { sharedItemToRemove = nil }
        } message: { _ in
            Text("仅移除 BeanPilot 中的待导入副本，原始文件保留。")
        }
        .onChange(of: session.sharedImportRevision) { _, _ in Task { await loadSharedInbox() } }
        .task {
            await loadSharedInbox()
            await refreshAll(replacingContent: true)
            // Read after the archive list loads so an already-committed draft is dropped, not offered.
            loadImportDraft()
            presentDebugImportFlowIfNeeded()
        }
        .onChange(of: scenePhase) { _, updatedPhase in
            guard updatedPhase == .active else {
                gmailRealtimeConnected = false
                return
            }
            Task {
                loadImportDraft()
                await loadSharedInbox()
            }
        }
    }

    private var loadingState: some View {
        LedgerLoadingView(title: String(localized: "正在整理导入记录"), layout: .page)
    }

    private func failureState(_ message: String) -> some View {
        VStack(spacing: 20) {
            EmptyLedgerState(
                icon: "tray.and.arrow.down",
                title: String(localized: "导入记录加载失败"),
                detail: message
            )
            Button("重新加载") {
                Task { await refreshAll(replacingContent: true) }
            }
            .buttonStyle(.balanced(.primary))
        }
    }

    private var hasPendingWork: Bool {
        importDraft != nil || !sharedItems.isEmpty || sharedInboxError != nil
    }

    /// Every block of the page is its own card on the `sunken` grey of the
    /// 素白 wells (`DESIGN.md`), with its heading and notes set outside it on
    /// the page.
    private var content: some View {
        List {
            Group {
                if let errorMessage {
                    Section {
                        StatusBanner(message: errorMessage) { self.errorMessage = nil }
                    }
                }
                pendingSection
                if sortedDocuments.isEmpty && !hasPendingWork {
                    firstImportGuide
                } else {
                    channelSection
                    historySection
                    postDateBackfillSection
                }
                Section {} footer: {
                    Text("支持 CSV、Excel、PDF、邮件和 ZIP，最大 10MB。账单先生成预览，确认后才写入账本。")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
            }
            .listRowBackground(BalancedPalette.sunken)
            .listRowSeparatorTint(BalancedPalette.rule)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(ImportCardLayout.sectionSpacing)
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .contentMargins(.top, LedgerLayout.pageTopInset, for: .scrollContent)
        .tint(BalancedPalette.fill)
        .refreshable { await refreshAll(replacingContent: false) }
        .privacySensitive()
        .accessibilityIdentifier("import-history-content")
        .safeAreaInset(edge: .bottom, spacing: 0) { importDock }
        // Read outside the dock's own inset, so the dock's height never
        // feeds back into it.
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { pageBottomInset = $0 }
    }

    /// Room under the dock for the icon bar. The bar is a safe-area inset on
    /// the tab's navigation stack, but a page pushed onto that stack is not
    /// always laid out inside it: the dock then sat on the home-indicator
    /// inset, right under the bar. When the page's bottom inset is shorter
    /// than the bar, it does not include the bar, and the dock makes the room
    /// itself; when it already does, nothing is added.
    private var iconTabBarClearance: CGFloat {
        guard iconTabBar != nil, pageBottomInset < LedgerIconTabBar.height else { return 0 }
        return LedgerIconTabBar.height + ImportCardLayout.dockGap
    }

    /// The one primary action, docked on glass so it stays reachable however
    /// far the archive scrolls.
    private var importDock: some View {
        VStack(spacing: 0) {
            importButton
            Color.clear.frame(height: iconTabBarClearance)
        }
    }

    private var importButton: some View {
        Button {
            fileImporterPresented = true
        } label: {
            HStack(spacing: 8) {
                if isReadingFile { ProgressView().controlSize(.small).tint(BalancedPalette.onFill) }
                Text(isReadingFile ? "正在读取文件..." : "选择账单文件")
            }
        }
        .buttonStyle(.balanced(.primary, disabled: isReadingFile || session.isReadOnlyLedger))
        .disabled(isReadingFile || session.isReadOnlyLedger)
        .accessibilityIdentifier("import-select-file")
        .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
        .ledgerGlassDock()
    }

    /// 待处理: an unfinished review and files shared from other apps, in one list.
    @ViewBuilder
    private var pendingSection: some View {
        if hasPendingWork {
            Section {
                if let importDraft {
                    Button {
                        activeImportFile = importDraft.selectedFile
                    } label: {
                        pendingRow(title: importDraft.preview == nil
                                       ? String(localized: "继续导入 · \(importDraft.fileName)")
                                       : String(localized: "继续核对 · \(importDraft.fileName)"),
                                   detail: draftDetail(importDraft),
                                   value: importDraft.savedAt.formatted(date: .omitted, time: .shortened))
                    }
                    .buttonStyle(.plain)
                    .disabled(isReadingFile || session.isReadOnlyLedger)
                    .accessibilityIdentifier("import-continue-draft")
                }
                if let sharedInboxError {
                    Text(sharedInboxError).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
                ForEach(sharedItems) { item in
                    HStack(spacing: 8) {
                        Button { Task { await reviewSharedItem(item) } } label: {
                            pendingRow(title: item.name, detail: String(localized: "从其他 App 分享"), value: String(localized: "核对"))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("shared-import-review-\(item.name)")
                        .disabled(isReadingFile || session.isReadOnlyLedger)
                        Button { sharedItemToRemove = item } label: {
                            Image(systemName: "trash").font(.system(size: 14)).foregroundStyle(BalancedPalette.meta)
                        }
                        .frame(width: 44, height: 44)
                        .buttonStyle(.plain)
                        .accessibilityLabel("移除待导入文件")
                    }
                }
            } header: {
                TerminalSectionLabel(text: String(localized: "待处理")).importCardHeader()
            }
        }
    }

    private func pendingRow(title: String, detail: String, value: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                Text(detail).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(value).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            LedgerCardChevron()
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private func draftDetail(_ draft: LedgerImportDraft) -> String {
        guard let preview = draft.preview else { return String(localized: "尚未生成预览") }
        let included = draft.includedEntryIDs.count
        return String(localized: "\(LedgerImportChannelRegistry.current.display(preview.provider).label) · 已勾选 \(included) / \(draft.reviewedEntries.count) 笔")
    }

    /// First run: what can be imported and where each app exports it.
    private var firstImportGuide: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("还没有导入过账单").balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                Text("从支付宝或微信导出账单，用系统分享发到 BeanPilot，或在下面选择文件。账单会先生成预览，核对后才写入。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 10)
            .listRowSeparator(.hidden)
            guideRow(String(localized: "支付宝 · CSV"), String(localized: "我的 → 账单 → 开具交易流水证明"))
            guideRow(String(localized: "微信支付 · XLSX"), String(localized: "我 → 服务 → 钱包 → 账单 → 下载账单"))
            guideRow(String(localized: "银行流水 · PDF / 压缩包 · ZIP"), String(localized: "网银导出的对账单；加密压缩包在解析时输入密码"))
            guideRow(String(localized: "Beancount · .bean"), String(localized: "保留原始分录、注释和元数据，直接追加交易"))
        } header: {
            TerminalSectionLabel(text: String(localized: "从哪里导出")).importCardHeader()
        }
        .accessibilityIdentifier("import-first-guide")
    }

    private func guideRow(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Text(detail).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    /// An unfinished review is offered as a 待处理 row instead of reopening by
    /// itself; a draft whose import already reached the archive is dropped.
    private func loadImportDraft() {
        guard activeImportFile == nil, let ledgerID = session.currentLocalLedgerDescriptor?.id else { return }
        guard let draft = LedgerImportDraftStore.shared.load(ledgerID: ledgerID) else {
            importDraft = nil
            return
        }
        if let importID = draft.preview?.importID,
           LedgerImportCommitReconciliation.archivedDocument(importID: importID, in: documents) != nil {
            LedgerImportDraftStore.shared.remove(ledgerID: ledgerID)
            importDraft = nil
            return
        }
        importDraft = draft
    }

    private func loadSharedInbox() async {
        // Files shared from other apps are the user's own bills, kept for
        // every ledger; 演示模式 does not list them.
        guard !session.isDemoMode else {
            sharedItems = []
            return
        }
        do {
            let items = try await Task.detached { try LedgerSharedImportInbox.appInbox().items() }.value
            guard !Task.isCancelled else { return }
            sharedItems = items
            sharedInboxError = nil
        } catch { sharedInboxError = error.localizedDescription }
    }

    private func reviewSharedItem(_ item: LedgerSharedImportInbox.Item) async {
        guard !isReadingFile else { return }
        isReadingFile = true
        defer { isReadingFile = false }
        do {
            let data = try await Task.detached(priority: .userInitiated) { try LedgerSharedImportInbox.appInbox().read(item) }.value
            try LedgerImportFileValidator.validate(name: item.name, byteCount: data.count, providers: providers)
            guard !Task.isCancelled, session.phase == .ready else { return }
            activeSharedItem = item
            activeImportFile = LedgerImportSelectedFile(name: item.name, data: data)
        } catch { sharedInboxError = error.localizedDescription }
    }

    private func removeSharedItem(_ item: LedgerSharedImportInbox.Item) async {
        do {
            try await Task.detached { try LedgerSharedImportInbox.appInbox().remove(item) }.value
            await loadSharedInbox()
        } catch { sharedInboxError = error.localizedDescription }
    }

    private var gmailAutomationSection: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.small) {
            SectionHeading(title: String(localized: "Gmail 自动账单"), detail: gmailSectionDetail)
            LedgerCard {
                VStack(spacing: 0) {
                    gmailStatusContent

                    if !visibleGmailPending.isEmpty {
                        Divider().overlay(BalancedPalette.rule)
                        VStack(spacing: 0) {
                            ForEach(Array(visibleGmailPending.enumerated()), id: \.element.id) { index, item in
                                gmailPendingRow(item)
                                if index < visibleGmailPending.count - 1 {
                                    Divider().overlay(BalancedPalette.rule).padding(.leading, 64)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var gmailStatusContent: some View {
        if isLoadingGmail, gmailStatus == nil {
            HStack(spacing: LedgerSpace.medium) {
                ProgressView().tint(BalancedPalette.fill)
                Text("正在检查 Gmail 自动导入")
                    .balancedFont(size: LedgerType.body, weight: .medium)
                    .foregroundStyle(BalancedPalette.secondary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .padding(LedgerSpace.card)
            .accessibilityElement(children: .combine)
            .accessibilityValue("处理中")
        } else if let status = gmailStatus {
            VStack(alignment: .leading, spacing: LedgerSpace.medium) {
                HStack(alignment: .center, spacing: LedgerSpace.medium) {
                    Image(systemName: status.connected ? "envelope.badge.fill" : "envelope.badge")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(status.connected ? BalancedPalette.income : BalancedPalette.ink)
                        .frame(width: 44, height: 44)
                        .background((status.connected ? BalancedPalette.income : BalancedPalette.ink).opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(gmailStatusTitle(status))
                            .balancedFont(size: LedgerType.body, weight: .semibold)
                            .foregroundStyle(BalancedPalette.ink)
                            .lineLimit(2)
                        Text(gmailDeliveryDetail(status))
                            .balancedFont(size: LedgerType.note)
                            .foregroundStyle(BalancedPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if status.connected, isLoadingGmail {
                        ProgressView()
                            .controlSize(.small)
                            .tint(BalancedPalette.fill)
                            .accessibilityLabel("正在刷新 Gmail 状态")
                    }
                }

                if let lastError = status.lastError, !lastError.isEmpty {
                    Label(lastError, systemImage: "exclamationmark.triangle.fill")
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.expense)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let gmailErrorMessage {
                    Label(gmailErrorMessage, systemImage: "wifi.exclamationmark")
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.expense)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("gmail-action-error")
                }
                if let gmailResultMessage {
                    Label(gmailResultMessage, systemImage: "checkmark.circle.fill")
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.income)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("gmail-action-result")
                }

                gmailActions(status)
            }
            .padding(LedgerSpace.card)
        } else {
            VStack(alignment: .leading, spacing: LedgerSpace.medium) {
                Label("Gmail 自动导入暂不可用", systemImage: "envelope.badge")
                    .balancedFont(size: LedgerType.body, weight: .semibold)
                    .foregroundStyle(BalancedPalette.ink)
                Text(gmailErrorMessage ?? String(localized: "请更新服务器后重试，文件导入和已有导入记录不受影响。"))
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重新检查") {
                    Task { await loadGmail(replacingContent: true) }
                }
                .balancedFont(size: LedgerType.body, weight: .semibold)
                .foregroundStyle(BalancedPalette.ink)
                .frame(minHeight: 44)
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityIdentifier("gmail-reload")
            }
            .padding(LedgerSpace.card)
        }
    }

    @ViewBuilder
    private func gmailActions(_ status: LedgerGmailStatus) -> some View {
        if !status.configured {
            Text("请先在服务器配置 Google OAuth；App 不会在设备上保存 Gmail 凭据。")
                .balancedFont(size: LedgerType.note)
                .foregroundStyle(BalancedPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityIdentifier("gmail-not-configured")
        } else if !status.connected {
            Button {
                Task { await connectGmail() }
            } label: {
                PrimaryButtonLabel(title: String(localized: "连接 Gmail"), loading: gmailAction == .connect)
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(gmailAction != nil)
            .opacity(gmailAction == nil ? 1 : 0.72)
            .accessibilityValue(gmailAction == .connect ? "处理中" : "未连接")
            .accessibilityIdentifier("gmail-connect")
        } else {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: LedgerSpace.small))
                : AnyLayout(HStackLayout(spacing: LedgerSpace.small))
            layout {
                gmailSyncButton
                gmailDisconnectButton
            }
        }
    }

    private var gmailSyncButton: some View {
        Button {
            Task { await syncGmail() }
        } label: {
            HStack(spacing: LedgerSpace.small) {
                if gmailAction == .sync {
                    ProgressView().controlSize(.small).tint(BalancedPalette.onFill)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
                Text(gmailAction == .sync ? "正在同步" : "立即同步")
            }
            .balancedFont(size: LedgerType.body, weight: .semibold)
            .foregroundStyle(BalancedPalette.onFill)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(BalancedPalette.fill)
            .clipShape(RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(gmailAction != nil)
        .opacity(gmailAction == nil ? 1 : 0.72)
        .accessibilityValue(gmailAction == .sync ? "处理中" : "可以同步")
        .accessibilityIdentifier("gmail-sync")
    }

    private var gmailDisconnectButton: some View {
        Button(role: .destructive) {
            disconnectConfirmationPresented = true
        } label: {
            HStack(spacing: LedgerSpace.small) {
                if gmailAction == .disconnect {
                    ProgressView().controlSize(.small).tint(BalancedPalette.expense)
                }
                Text(gmailAction == .disconnect ? "正在断开" : "断开")
            }
            .balancedFont(size: LedgerType.body, weight: .semibold)
            .foregroundStyle(BalancedPalette.expense)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(BalancedPalette.expense.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(gmailAction != nil)
        .accessibilityValue(gmailAction == .disconnect ? "处理中" : "已连接")
        .accessibilityIdentifier("gmail-disconnect")
    }

    private func gmailPendingRow(_ item: LedgerGmailPendingImport) -> some View {
        HStack(alignment: .center, spacing: LedgerSpace.medium) {
            Image(systemName: gmailPendingIcon(item))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(gmailPendingColor(item))
                .frame(width: 36, height: 36)
                .background(gmailPendingColor(item).opacity(0.11))
                .clipShape(RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(pendingTitle(item))
                    .balancedFont(size: LedgerType.body, weight: .semibold)
                    .foregroundStyle(BalancedPalette.ink)
                    .lineLimit(2)
                Text(gmailPendingDetail(item))
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(item.isRetryable ? BalancedPalette.expense : BalancedPalette.secondary)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            gmailPendingActions(item)
        }
        .padding(LedgerSpace.card)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gmail-pending-\(item.id)")
    }

    @ViewBuilder
    private func gmailPendingActions(_ item: LedgerGmailPendingImport) -> some View {
        if item.isReviewable {
            Button {
                Task { await openPending(item) }
            } label: {
                Group {
                    if gmailAction == .pending(item.id) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(BalancedPalette.fill)
                    } else {
                        Text("核对")
                    }
                }
                .balancedFont(size: LedgerType.body, weight: .semibold)
                .foregroundStyle(BalancedPalette.ink)
                .frame(minWidth: 52, minHeight: 44)
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(gmailAction != nil)
            .accessibilityValue(gmailAction == .pending(item.id) ? "处理中" : "可以核对")
            .accessibilityIdentifier("gmail-review-\(item.id)")
        } else if item.isRetryable {
            Menu {
                Button("重新处理") { Task { await retryPending(item) } }
                Button("忽略", role: .destructive) { pendingToDismiss = item }
            } label: {
                Image(systemName: gmailAction == .pending(item.id) ? "hourglass" : "ellipsis.circle")
                    .font(.system(size: 19))
                    .foregroundStyle(BalancedPalette.ink)
                    .frame(width: 44, height: 44)
            }
            .disabled(gmailAction != nil)
            .accessibilityLabel("处理失败账单")
            .accessibilityIdentifier("gmail-failed-menu-\(item.id)")
        } else {
            ProgressView()
                .controlSize(.small)
                .tint(BalancedPalette.fill)
                .frame(width: 44, height: 44)
                .accessibilityLabel("账单处理中")
                .accessibilityValue("处理中")
        }
    }

    private func summaryTitle(recorded: Int, needsUpdate: Int) -> String {
        if recorded == 0 { return String(localized: "还没有导入记录") }
        if needsUpdate > 0 { return String(localized: "\(needsUpdate) 个渠道建议更新") }
        return String(localized: "已归档渠道都在建议周期内")
    }

    /// Every channel with its freshness dot, listed outright instead of folded.
    private var channelSection: some View {
        let recorded = statuses.filter { $0.document != nil }
        let needsUpdate = recorded.filter { $0.freshness == .attention || $0.freshness == .overdue }.count
        return Section {
            ForEach(statuses) { status in
                ImportChannelRow(status: status)
            }
        } header: {
            HStack {
                TerminalSectionLabel(text: String(localized: "渠道 · \(summaryTitle(recorded: recorded.count, needsUpdate: needsUpdate))"))
                Spacer(minLength: 0)
                if isRefreshing {
                    ProgressView().controlSize(.small).accessibilityLabel("正在刷新导入记录")
                }
            }
            .importCardHeader()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("import-channel-coverage")
        } footer: {
            if let loadedAt {
                Text("检查于 \(loadedAt.formatted(date: .omitted, time: .shortened))")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        }
    }

    private static let collapsedDocumentCount = 2

    /// The open channels that declare post-date backfill and have an archived
    /// statement: older card entries from other channels can take their bank
    /// post date from it.
    private var postDateBackfillChannels: [LedgerImportChannel] {
        let registry = LedgerImportChannelRegistry.current
        let archived = Set(documents.compactMap { registry.providerID(of: $0) })
        return registry.enabledChannels.filter { $0.has(.postDateBackfill) && archived.contains($0.id) }
    }

    @ViewBuilder
    private var postDateBackfillSection: some View {
        let channels = postDateBackfillChannels
        if !channels.isEmpty {
            Section {
                Button {
                    postDateBackfillPresented = true
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("补写记账日").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                            Text("从已归档的\(channels.map(\.compactLabel).joined(separator: String(localized: "、")))账单为其他渠道的分录补上记账日，并检查重复记账。")
                                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        LedgerCardChevron()
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("import-post-date-backfill")
            }
        }
    }

    @ViewBuilder
    private var historySection: some View {
        Section {
            if sortedDocuments.isEmpty {
                Text("导入账单后，归档文件会显示在这里。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .padding(.vertical, 8)
            } else {
                let shown = showsAllDocuments ? sortedDocuments : Array(sortedDocuments.prefix(Self.collapsedDocumentCount))
                ForEach(shown) { document in
                    ImportDocumentRow(document: document)
                }
                if sortedDocuments.count > Self.collapsedDocumentCount {
                    Button(showsAllDocuments ? "收起归档记录" : "查看全部 \(sortedDocuments.count) 条归档") {
                        showsAllDocuments.toggle()
                    }
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.secondary)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("import-documents-toggle")
                }
            }
        } header: {
            TerminalSectionLabel(text: String(localized: "归档记录 · \(sortedDocuments.count)")).importCardHeader()
        }
    }

    /// The channels come from the app's own registry, never the server: a
    /// device-parsed channel is offered only for a ledger on this device.
    private func loadProviders() async {
        providers = LedgerImportChannelRegistry.current.importableChannels(onDevice: session.isLocal).map(\.info)
    }

    private var visibleGmailPending: [LedgerGmailPendingImport] {
        gmailPending.filter(\.isVisible)
    }

    private var gmailSectionDetail: String {
        guard let status = gmailStatus else { return String(localized: "服务器处理，App 前台实时更新") }
        guard status.connected else { return status.configured ? String(localized: "等待连接") : String(localized: "需要服务器配置") }
        let count = visibleGmailPending.count
        return count == 0 ? String(localized: "暂无待核对") : String(localized: "\(count) 封待处理")
    }

    private var gmailEventTaskID: String {
        let phase = scenePhase == .active ? "active" : "inactive"
        return "\(gmailStatus?.connected == true)-\(phase)"
    }

    private func gmailStatusTitle(_ status: LedgerGmailStatus) -> String {
        if status.connected {
            return status.email.map { String(localized: "已连接 \($0)") } ?? String(localized: "Gmail 已连接")
        }
        return status.configured ? String(localized: "连接后自动识别账单邮件") : String(localized: "服务器尚未配置 Gmail")
    }

    private func gmailDeliveryDetail(_ status: LedgerGmailStatus) -> String {
        guard status.connected else {
            return String(localized: "授权由服务器保管，账单仍需在 App 中预览确认。")
        }
        if status.usesServerPush {
            return gmailRealtimeConnected
                ? String(localized: "Gmail 推送 · 当前页面已实时连接")
                : String(localized: "Gmail 推送 · 正在连接实时更新")
        }
        return String(localized: "服务器轮询 · 可点“立即同步”，当前页面仍会实时接收处理结果")
    }

    private func gmailPendingIcon(_ item: LedgerGmailPendingImport) -> String {
        if item.isReviewable { return "doc.text.magnifyingglass" }
        if item.isRetryable { return "exclamationmark.arrow.triangle.2.circlepath" }
        return "hourglass"
    }

    private func gmailPendingColor(_ item: LedgerGmailPendingImport) -> Color {
        if item.isReviewable { return BalancedPalette.ink }
        if item.isRetryable { return BalancedPalette.expense }
        return BalancedPalette.ink
    }

    private func pendingTitle(_ item: LedgerGmailPendingImport) -> String {
        let subject = item.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        if !subject.isEmpty { return subject }
        let filename = item.filename.trimmingCharacters(in: .whitespacesAndNewlines)
        return filename.isEmpty ? String(localized: "邮件账单") : filename
    }

    private func gmailPendingDetail(_ item: LedgerGmailPendingImport) -> String {
        if item.isRetryable, let error = item.error, !error.isEmpty { return error }
        if item.isReviewable {
            let source = item.sender.isEmpty ? item.filename : item.sender
            return String(localized: "\(source) · \(item.candidateCount) 条候选交易")
        }
        return String(localized: "服务器正在解析、去重并生成预览")
    }

    private func refreshAll(replacingContent: Bool) async {
        async let history: Void = load(replacingContent: replacingContent)
        async let providerInfo: Void = loadProviders()
        _ = await (history, providerInfo)
    }

    private func loadGmail(replacingContent: Bool) async {
        guard !session.isLocal else { isLoadingGmail = false; return }
        gmailLoadGeneration += 1
        let generation = gmailLoadGeneration
        if replacingContent || gmailStatus == nil { isLoadingGmail = true }
        defer {
            if generation == gmailLoadGeneration { isLoadingGmail = false }
        }
        do {
            let (status, pending) = try await session.gmailAutomation()
            guard !Task.isCancelled, generation == gmailLoadGeneration else { return }
            gmailStatus = status
            gmailPending = pending
            gmailErrorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation == gmailLoadGeneration else { return }
            if gmailStatus == nil { gmailPending = [] }
            gmailErrorMessage = error.localizedDescription
        }
    }

    private func connectGmail() async {
        guard gmailAction == nil else { return }
        gmailAction = .connect
        gmailErrorMessage = nil
        gmailResultMessage = nil
        defer { gmailAction = nil }
        do {
            let url = try await session.connectGmail()
            guard !Task.isCancelled else { return }
            openURL(url)
            gmailResultMessage = String(localized: "已打开 Google 授权；完成后返回 App，将自动检查连接状态。")
        } catch is CancellationError {
            return
        } catch {
            gmailErrorMessage = error.localizedDescription
        }
    }

    private func applyGmailOAuthResult(_ result: LedgerGmailOAuthResult?) async {
        guard let result, handledGmailOAuthResultID != result.id else { return }
        handledGmailOAuthResultID = result.id
        session.consumeGmailOAuthResult(id: result.id)
        switch result.status {
        case .connected:
            await loadGmail(replacingContent: false)
            if gmailStatus?.connected == true {
                gmailErrorMessage = nil
                gmailResultMessage = String(localized: "Gmail 授权成功，正在接收自动账单。")
            } else {
                gmailResultMessage = nil
                gmailErrorMessage = String(localized: "授权回调已返回，但服务器尚未确认连接；请刷新后重试。")
            }
        case .error:
            gmailResultMessage = nil
            gmailErrorMessage = result.reason == "cancelled"
                ? String(localized: "Google 授权已取消，未更改 Gmail 连接。")
                : String(localized: "Google 授权未完成，请重新连接。")
        }
    }

    private func syncGmail() async {
        guard gmailAction == nil else { return }
        gmailAction = .sync
        gmailErrorMessage = nil
        gmailResultMessage = nil
        defer { gmailAction = nil }
        do {
            let result = try await session.syncGmail()
            gmailResultMessage = result.retryPending == true
                ? String(localized: "同步已接收，服务器会继续重试临时失败的邮件。")
                : String(localized: "同步完成，处理了 \(result.processed ?? 0) 个邮件事件。")
            await loadGmail(replacingContent: false)
        } catch is CancellationError {
            return
        } catch {
            gmailErrorMessage = error.localizedDescription
        }
    }

    private func disconnectGmail() async {
        guard gmailAction == nil else { return }
        gmailAction = .disconnect
        gmailErrorMessage = nil
        gmailResultMessage = nil
        defer { gmailAction = nil }
        do {
            try await session.disconnectGmail()
            gmailRealtimeConnected = false
            gmailResultMessage = String(localized: "Gmail 已断开；已有导入记录保持不变。")
            await loadGmail(replacingContent: false)
        } catch is CancellationError {
            return
        } catch {
            gmailErrorMessage = error.localizedDescription
        }
    }

    private func openPending(_ item: LedgerGmailPendingImport) async {
        guard gmailAction == nil else { return }
        gmailAction = .pending(item.id)
        gmailErrorMessage = nil
        defer { gmailAction = nil }
        do {
            let detail = try await session.gmailPendingImport(id: item.id)
            guard let preview = detail.preview else {
                gmailErrorMessage = String(localized: "这封邮件尚未生成可核对的预览，请稍后重试。")
                return
            }
            gmailReview = GmailImportReview(itemID: detail.item.id, preview: preview)
        } catch is CancellationError {
            return
        } catch {
            gmailErrorMessage = error.localizedDescription
        }
    }

    private func retryPending(_ item: LedgerGmailPendingImport) async {
        guard gmailAction == nil else { return }
        gmailAction = .pending(item.id)
        gmailErrorMessage = nil
        gmailResultMessage = nil
        defer { gmailAction = nil }
        do {
            _ = try await session.syncGmail(pendingID: item.id)
            gmailResultMessage = String(localized: "已重新处理“\(pendingTitle(item))”。")
            await loadGmail(replacingContent: false)
        } catch is CancellationError {
            return
        } catch {
            gmailErrorMessage = error.localizedDescription
        }
    }

    private func dismissPending(_ item: LedgerGmailPendingImport) async {
        guard gmailAction == nil else { return }
        pendingToDismiss = nil
        gmailAction = .pending(item.id)
        gmailErrorMessage = nil
        gmailResultMessage = nil
        defer { gmailAction = nil }
        do {
            try await session.dismissGmailPendingImport(id: item.id)
            gmailResultMessage = String(localized: "已忽略“\(pendingTitle(item))”，未写入账本。")
            await loadGmail(replacingContent: false)
        } catch is CancellationError {
            return
        } catch {
            gmailErrorMessage = error.localizedDescription
        }
    }

    private func listenForGmailPendingEvents() async {
        guard !session.isLocal else { return }
        guard scenePhase == .active, gmailStatus?.connected == true else {
            gmailRealtimeConnected = false
            return
        }
        var reconnectDelay: UInt64 = 1_000_000_000
        while !Task.isCancelled, scenePhase == .active, gmailStatus?.connected == true {
            do {
                let events = try session.gmailPendingEvents()
                for try await _ in events {
                    guard !Task.isCancelled else { return }
                    gmailRealtimeConnected = true
                    reconnectDelay = 1_000_000_000
                    await loadGmail(replacingContent: false)
                }
            } catch is CancellationError {
                return
            } catch {
                // Transient stream failures reconnect below without replacing actionable content.
            }
            gmailRealtimeConnected = false
            guard !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: reconnectDelay)
            reconnectDelay = min(reconnectDelay * 2, 30_000_000_000)
        }
        gmailRealtimeConnected = false
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) async {
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            isReadingFile = true
            errorMessage = nil
            defer { isReadingFile = false }
            do {
                let file = try await Self.readImportFile(at: url, providers: providers)
                guard !Task.isCancelled else { return }
                activeSharedItem = nil
                activeImportFile = file
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        case let .failure(error):
            if (error as NSError).code != NSUserCancelledError {
                errorMessage = error.localizedDescription
            }
        }
    }

    private static func readImportFile(
        at url: URL,
        providers: [LedgerImportProviderInfo]
    ) async throws -> LedgerImportSelectedFile {
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope { url.stopAccessingSecurityScopedResource() }
        }
        return try await Task.detached(priority: .userInitiated) {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile != false else {
                throw LedgerImportFileValidationError.notRegularFile
            }
            if let byteCount = values.fileSize {
                try LedgerImportFileValidator.validate(
                    name: url.lastPathComponent,
                    byteCount: byteCount,
                    providers: providers
                )
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            try LedgerImportFileValidator.validate(
                name: url.lastPathComponent,
                byteCount: data.count,
                providers: providers
            )
            return LedgerImportSelectedFile(name: url.lastPathComponent, data: data)
        }.value
    }

    private func presentDebugImportFlowIfNeeded() {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--safe-import-flow"),
              !debugImportFlowPresented else { return }
        debugImportFlowPresented = true
        activeImportFile = LedgerImportSelectedFile(
            name: "wechat-2026-08.xlsx",
            data: Data("safe import preview".utf8)
        )
        #endif
    }

    private func load(replacingContent: Bool) async {
        if replacingContent { isLoading = true }
        isRefreshing = !replacingContent
        errorMessage = nil
        defer {
            isLoading = false
            isRefreshing = false
        }

        do {
            let updated = try await session.importDocuments()
            guard !Task.isCancelled else { return }
            documents = updated
            loadedAt = Date()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private enum GmailAction: Equatable {
    case connect
    case sync
    case disconnect
    case pending(String)
}

private struct GmailImportReview: Identifiable {
    let itemID: String
    let preview: LedgerImportPreview

    var id: String { itemID }
}

private struct ImportChannelRow: View {
    let status: LedgerImportChannelStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: status.provider.systemImage)
                .font(.system(size: 13)).foregroundStyle(BalancedPalette.meta).frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(status.provider.label).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                Text(channelDetail).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // The freshness dot is the one documented exception to "no
            // status colours" (it mirrors the sync indicator's dot): it
            // carries channel state, not decoration — but it stays a plain
            // dot + ink-toned label, never a filled pill.
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 6, height: 6)
                Text(status.freshness.title).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.secondary)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("import-provider-\(status.provider.id)")
    }

    private var channelDetail: String {
        if status.freshness == .removed {
            let coverage = status.document.map(LedgerImportHistory.coverageText) ?? ""
            return coverage.isEmpty ? String(localized: "归档记录保留") : String(localized: "\(coverage) · 归档记录保留")
        }
        guard let document = status.document else { return String(localized: "完成首次导入后会显示覆盖日期") }
        let coverage = LedgerImportHistory.coverageText(document)
        if let days = status.daysSinceCoverage {
            return String(localized: "\(coverage) · 距今 \(days) 天")
        }
        return coverage
    }

    private var statusColor: Color {
        switch status.freshness {
        case .overdue: BalancedPalette.expense
        case .attention: BalancedPalette.expense
        case .current: BalancedPalette.income
        case .missing, .removed: BalancedPalette.edge
        }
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
                Text(provider?.label ?? String(localized: "其他渠道")).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                if provider?.enabled == false {
                    Text("渠道已移除").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
                Text(LedgerImportHistory.coverageText(document)).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
            Text(document.name ?? String(localized: "账单归档文件")).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(2)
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

/// The import page's cards.
private enum ImportCardLayout {
    /// Between two cards.
    static let sectionSpacing: CGFloat = 20
    /// Between the dock and the icon bar under it.
    static let dockGap: CGFloat = 12
}

private extension View {
    /// A card's heading on the page above it, in the page's own case.
    func importCardHeader() -> some View {
        textCase(nil)
    }
}
