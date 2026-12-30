import SwiftUI
import UniformTypeIdentifiers

struct ImportHistoryView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var session: LedgerSession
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
    @State private var providers: [LedgerImportProviderInfo] = []
    @State private var fileImporterPresented = false
    @State private var activeImportFile: LedgerImportSelectedFile?
    @State private var importDraft: LedgerImportDraft?
    @State private var route: ImportHubRoute?
    @State private var isReadingFile = false
    @State private var debugImportFlowPresented = false
    @State private var postDateBackfillPresented = false
    /// The page's bottom safe area outside the import dock.
    @State private var pageBottomInset: CGFloat = 0

    private static let supportedFileTypes = (LedgerMobileImportCapabilities.supportedManualFileExtensions
        + LedgerMobileImportCapabilities.imageExtensions.sorted())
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
        .terminalPageChrome(String(localized: "导入"), isRoot: isRoot, actions: AnyView(moreMenu))
        .navigationDestination(item: $route) { route in
            switch route {
            case let .archive(provider): ImportArchivePage(provider: provider, documents: sortedDocuments)
            case .guide: ImportGuidePage()
            }
        }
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
            guard updatedPhase == .active else { return }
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

    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.page
        style.top = LedgerLayout.pageTopInset
        style.foot = LedgerLayout.pageTopInset
        return style
    }()

    private var content: some View {
        LedgerUIFormPage(style: Self.style, identifier: "import-history-content", refresh: { await refreshAll(replacingContent: false) },
                         sections: [LedgerUIFormSection(id: "import", items: items)])
            .ledgerToast($errorMessage)
            .background(BalancedPalette.page)
            .privacySensitive()
            .safeAreaInset(edge: .bottom, spacing: 0) { importDock }
            // Read outside the dock's own inset, so the dock's height never
            // feeds back into it.
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { pageBottomInset = $0 }
    }

    private func insets(top: CGFloat = 0, bottom: CGFloat = 0) -> NSDirectionalEdgeInsets {
        .importPage(regular: horizontalSizeClass == .regular, top: top, bottom: bottom)
    }

    /// What waits, then how long ago each channel's last bill was, then the
    /// archive.
    private var items: [LedgerUIFormItem] {
        var items: [LedgerUIFormItem] = []
        if hasPendingWork { items.append(.content(id: "pending", pending)) }
        if !sortedDocuments.isEmpty {
            items += channels
            items.append(.content(id: "archive", LedgerUIImportArchive(
                count: sortedDocuments.count, insets: insets(top: LedgerSpace.small),
                tap: LedgerUIFormAction { route = .archive(provider: nil) })))
        } else if !hasPendingWork {
            items.append(.content(id: "guide", LedgerUIImportGuide(welcomes: true, insets: insets())))
        }
        return items
    }

    private var pending: LedgerUIImportPending {
        LedgerUIImportPending(
            draft: importDraft.map { draft in
                LedgerUIImportPending.Draft(draft) { activeImportFile = draft.selectedFile }
            },
            problem: sharedInboxError,
            files: sharedItems.map { item in
                LedgerUIImportPending.File(
                    id: "\(item.id)", name: item.name,
                    open: LedgerUIFormAction { Task { await reviewSharedItem(item) } },
                    remove: LedgerUIFormAction { sharedItemToRemove = item })
            },
            enabled: !(isReadingFile || session.isReadOnlyLedger), insets: insets(bottom: LedgerSpace.section))
    }

    /// A tile per channel, the longest ago first.
    private var channels: [LedgerUIFormItem] {
        let tiles = ImportChannelTiles(statuses)
        let others = tiles.others.map(\.provider.compactLabel).joined(separator: String(localized: "、"))
        return [
            .content(id: "coverage", LedgerUIImportHeading(
                title: String(localized: "距上次账单"), aside: String(localized: "超过 \(ImportChannelTiles.dueDays) 天标红"),
                identifier: "import-channel-coverage", insets: insets(bottom: LedgerSpace.medium))),
            .content(id: "tiles", LedgerUIImportTiles(
                tiles: tiles.recorded.map { status in
                    LedgerUIImportTiles.Tile(status) { route = .archive(provider: status.provider.id) }
                },
                others: tiles.others.isEmpty ? nil : .init(names: others, tap: LedgerUIFormAction { route = .guide }),
                across: dynamicTypeSize.isAccessibilitySize ? 1 : 2, insets: insets())),
        ]
    }

    private var moreMenu: some View {
        Menu {
            if !postDateBackfillChannels.isEmpty {
                Button("补写记账日", systemImage: "calendar.badge.clock") { postDateBackfillPresented = true }
                    .accessibilityIdentifier("import-post-date-backfill")
            }
            Button("从哪里导出", systemImage: "questionmark.circle") { route = .guide }
                .accessibilityIdentifier("import-open-guide")
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18)).foregroundStyle(BalancedPalette.ink)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("更多操作")
        .accessibilityIdentifier("import-more")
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

    /// The open channels that declare post-date backfill and have an archived
    /// statement: older card entries from other channels can take their bank
    /// post date from it.
    private var postDateBackfillChannels: [LedgerImportChannel] {
        let registry = LedgerImportChannelRegistry.current
        let archived = Set(documents.compactMap { registry.providerID(of: $0) })
        return registry.enabledChannels.filter { $0.has(.postDateBackfill) && archived.contains($0.id) }
    }

    /// The channels come from the app's own registry, never the server.
    private func loadProviders() async {
        providers = LedgerImportChannelRegistry.current.enabledChannels.map(\.info)
    }

    private func refreshAll(replacingContent: Bool) async {
        async let history: Void = load(replacingContent: replacingContent)
        async let providerInfo: Void = loadProviders()
        _ = await (history, providerInfo)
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
        errorMessage = nil
        defer { isLoading = false }

        do {
            let updated = try await session.importDocuments()
            guard !Task.isCancelled else { return }
            documents = updated
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// The import page's dock.
private enum ImportCardLayout {
    /// Between the dock and the icon bar under it.
    static let dockGap: CGFloat = 12
}
