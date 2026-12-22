import SwiftUI

struct GlobalSearchPage: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #if targetEnvironment(macCatalyst)
    @ObservedObject private var sidebar = LedgerSidebarCommand.shared
    #endif
    @State private var macPlacement = LedgerMacWindowPlacement.unknown

    /// On a Mac the page names itself in the window's toolbar and draws no
    /// navigation bar, so the field and its scopes sit at the top of the
    /// page instead of in the bar's drawer (`LedgerMacWindowToolbar.swift`).
    private var inWindowToolbar: Bool {
        #if targetEnvironment(macCatalyst)
        LedgerMacTitlebar.pageUsesWindowToolbar(isRoot: true, sizeClass: horizontalSizeClass,
                                                sidebarAvailable: sidebar.available, placement: macPlacement)
        #else
        false
        #endif
    }

    var body: some View {
        page.ledgerMacWindowToolbar(
            inWindowToolbar ? LedgerMacToolbarPage(title: session.privacyShielded ? nil : String(localized: "搜索"), buttons: []) : nil,
            placement: $macPlacement)
    }

    @ViewBuilder private var page: some View {
        if inWindowToolbar {
            GlobalSearchView(query: $session.globalSearchQuery, drawsOwnField: true)
                .ledgerReadableWidth(LedgerWideLayout.searchContentWidth)
        } else {
            GlobalSearchView(query: $session.globalSearchQuery)
                // Wide enough for results as columns (GlobalSearchView.columns).
                .ledgerReadableWidth(LedgerWideLayout.searchContentWidth)
                .searchable(text: $session.globalSearchQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索整个账本")
                .searchScopes($session.globalSearchScope, activation: .onSearchPresentation) {
                    ForEach(LedgerGlobalSearchScope.allCases) { scope in Text(scope.title).tag(scope) }
                }
                .onSubmit(of: .search) { session.recordGlobalSearch(session.globalSearchQuery) }
                // ⌘F focuses the field.
                .ledgerSearchFindTarget()
        }
    }
}

/// Root of the iOS 26 search tab: the system places the field in the floating tab bar,
/// and the page draws its own title and scope picker instead of a navigation bar.
@available(iOS 26.0, *)
struct GlobalSearchTabPage: View {
    @EnvironmentObject private var session: LedgerSession
    var body: some View {
        GlobalSearchView(query: $session.globalSearchQuery, usesNativeSearchTab: true)
            .ledgerReadableWidth(LedgerWideLayout.searchContentWidth)
            .searchable(text: $session.globalSearchQuery, prompt: "搜索整个账本")
            .onSubmit(of: .search) { session.recordGlobalSearch(session.globalSearchQuery) }
    }
}

struct GlobalSearchView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.ledgerReadableContentWidth) private var contentWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var query: String
    // Native search owns the bottom field; show the root directly without a transient title bar.
    var usesNativeSearchTab = false
    /// The page draws the field and its scopes itself, under no navigation
    /// bar (a Mac, whose window toolbar names the page).
    var drawsOwnField = false
    @State private var documents: [LedgerImportDocument] = []
    @State private var results = LedgerSearchResults()
    @State private var loading = false
    @State private var activeLoadID: UUID?
    @State private var errorMessage: String?
    @State private var revision = 0
    @State private var limit = 50
    @State private var filtersPresented = false
    @State private var localWindow: LedgerSession.LocalSearchWindow?
    @State private var localTags: [String]?
    @State private var localPageIndex = 0
    @State private var localSearchID: UUID?
    @State private var localSearching = false
    @State private var viewActive = false
    @State private var localSearchCompleted = false
    @State private var completedSearchRequest: SearchRequest?
    @State private var documentError: String?
    @State private var documentsLoaded = false

    private var localReadable: Bool {
        session.isLocal && session.phase == .ready && !session.privacyShielded
            && !session.isRangeLoading && !session.isValuationCurrencyLoading
            && !session.transactionMutationStates.values.contains(.pending)
    }
    private var searchRequest: SearchRequest {
        .init(query: query, scope: session.globalSearchScope, filters: session.globalSearchFilters,
              revision: revision, localRevision: session.localTransactionPresentationRevision,
              reload: session.localTransactionReloadID, readable: localReadable, page: localPageIndex,
              invalidation: session.localGlobalSearchInvalidation, active: viewActive)
    }

    private var hasSearch: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || session.globalSearchScope != .all || !session.globalSearchFilters.isEmpty
    }

    /// An iPad or a Mac column wide enough for results as aligned columns:
    /// transactions read date · payee · category · accounts · amount under a
    /// column header, accounts and files put their path in its own column.
    /// Accessibility text sizes keep the two-line rows.
    private var columns: Bool {
        LedgerWideLayout.usesSearchColumns(contentWidth: contentWidth, isPhone: LedgerWideLayout.isPhone)
            && !dynamicTypeSize.isAccessibilitySize
    }

    private var allTags: [String] {
        session.isLocal ? (localTags ?? []) : Set(session.visibleGlobalTransactions.flatMap { $0.tags ?? [] }).sorted()
    }

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            List {
                if (loading || localSearching) && hasSearch {
                    ProgressView("正在搜索…").accessibilityIdentifier("global-search-loading")
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        Button("重新加载") { Task { await load(forceRefresh: true) } }.buttonStyle(.balanced(.quiet))
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                if let documentError {
                    Section {
                        Text(documentError).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        Button("重新加载文件") { Task { await load() } }.buttonStyle(.balanced(.quiet))
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                if !hasSearch {
                    if !session.recentGlobalSearches.isEmpty {
                        LedgerScrollingSection {
                            ForEach(session.recentGlobalSearches, id: \.self) { recent in
                                Button {
                                    query = recent
                                    session.recordGlobalSearch(recent)
                                } label: {
                                    HStack {
                                        Text(recent).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(BalancedPalette.edge)
                                    }
                                    .frame(minHeight: 44)
                                }
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
                            }
                        } header: {
                            HStack {
                                Text("最近搜索").balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.meta)
                                Spacer()
                                Button("清除") { session.clearRecentGlobalSearches() }
                                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                            }
                            .textCase(nil)
                        }
                        .listRowBackground(Color.clear)
                    } else {
                        BalancedEmptyState(glyph: "magnifyingglass", title: String(localized: "搜索整个账本"), detail: String(localized: "查找流水、账户、标签和文件"))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    LedgerScrollingSection {
                        searchHintRow(label: String(localized: "商户与摘要"), value: String(localized: "任意文字"))
                        searchHintRow(label: String(localized: "账户"), value: "Assets:Bank:CMB", valueMono: true)
                        searchHintRow(label: String(localized: "标签"), value: String(localized: "#装修"))
                        searchHintRow(label: String(localized: "金额"), value: "38.5", valueMono: true)
                        searchHintRow(label: String(localized: "日期"), value: "2026-03")
                    } header: { searchSectionHeader(String(localized: "可以搜什么")) }
                    .listRowBackground(Color.clear)
                } else if results.isEmpty && !loading && !localSearching && errorMessage == nil && documentError == nil
                            && (!session.isLocal || (localSearchCompleted &&
                                ((session.globalSearchScope != .all && session.globalSearchScope != .documents) || documentsLoaded))) {
                    BalancedEmptyState(
                        glyph: "magnifyingglass",
                        title: String(localized: "没有符合条件的结果"),
                        detail: query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? String(localized: "试试其他搜索范围或筛选条件。")
                             : String(localized: "未找到“\(query)”的匹配结果，试试其他关键词。")
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    if !results.destinations.isEmpty {
                        LedgerScrollingSection {
                            ForEach(results.destinations) { destination in
                                NavigationLink { LedgerDestinationView(destination: destination).toolbar(.visible, for: .navigationBar).onAppear(perform: recordResultOpen) } label: {
                                    Label(destination.title, systemImage: destination.systemImage)
                                        .balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                                }
                            }
                        } header: { searchSectionHeader(String(localized: "功能")) }
                    .listRowBackground(Color.clear)
                    }
                    if !results.accounts.isEmpty {
                        LedgerScrollingSection {
                            ForEach(results.accounts, id: \.account) { account in
                                NavigationLink { AccountDetailView(account: account.account, currency: detailCurrency(for: account)).toolbar(.visible, for: .navigationBar).onAppear(perform: recordResultOpen) } label: {
                                    if columns {
                                        HStack(alignment: .firstTextBaseline, spacing: GlobalSearchColumns.spacing) {
                                            Text(account.label).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                                                .lineLimit(1)
                                                .frame(width: GlobalSearchColumns.name, alignment: .leading)
                                            Text(account.account).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                                                .lineLimit(1).truncationMode(.middle)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            Text(account.currency).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                                                .frame(width: GlobalSearchColumns.amount, alignment: .trailing)
                                        }
                                        .frame(minHeight: 36)
                                    } else {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(account.label).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                                            Text(account.account).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                                        }
                                    }
                                }
                            }
                        } header: { searchSectionHeader(String(localized: "账户"), aside: String(localized: "\(results.accounts.count) 条")) }
                    .listRowBackground(Color.clear)
                    }
                    if !results.tags.isEmpty {
                        LedgerScrollingSection {
                            ForEach(results.tags, id: \.self) { tag in
                                NavigationLink {
                                    if session.isLocal {
                                        LocalSearchTagTransactionsView(tag: tag, filters: session.globalSearchFilters)
                                            .onAppear(perform: recordResultOpen)
                                    } else {
                                        List(session.visibleGlobalTransactions.filter { ($0.tags ?? []).contains(tag) && session.globalSearchFilters.includes($0) }) { transaction in
                                            transactionLink(transaction)
                                        }
                                        .navigationTitle("#" + tag)
                                        .terminalNativeChrome()
                                        .onAppear(perform: recordResultOpen)
                                        .toolbar(.visible, for: .navigationBar)
                                    }
                                } label: {
                                    Label(tag, systemImage: "number").balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                                }
                                .accessibilityIdentifier("global-search-tag-" + tag)
                                .disabled(session.isLocal && localSearching)
                            }
                        } header: { searchSectionHeader(String(localized: "标签")) }
                    .listRowBackground(Color.clear)
                    }
                    if !results.transactions.isEmpty {
                        LedgerScrollingSection {
                            if columns {
                                GlobalSearchColumnsHeader()
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                            ForEach(results.transactions.prefix(session.isLocal ? 100 : limit)) { transaction in
                                transactionLink(transaction).disabled(session.isLocal && localSearching)
                            }
                            if session.isLocal {
                                HStack {
                                    Button("上一页") { localPageIndex -= 1 }
                                        .buttonStyle(.balanced(.quiet))
                                        .disabled(localPageIndex == 0 || localSearching)
                                    Spacer()
                                    Text("第 \(localPageIndex + 1) 页").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                                    Spacer()
                                    Button("下一页") { localPageIndex += 1 }
                                        .buttonStyle(.balanced(.quiet))
                                        .disabled(localWindow?.continuation == nil || localSearching)
                                }
                            } else if results.transactions.count > limit {
                                Button("显示更多流水") { limit += 50 }.buttonStyle(.balanced(.quiet))
                            }
                        } header: { searchSectionHeader(String(localized: "流水"), aside: String(localized: "\(localWindow?.result.matchedCount ?? results.transactions.count) 条")) }
                    .listRowBackground(Color.clear)
                    }
                    if !results.documents.isEmpty {
                        LedgerScrollingSection {
                            ForEach(results.documents) { document in
                                NavigationLink {
                                    List {
                                        LabeledContent(String(localized: "文件"), value: document.name ?? String(localized: "账单归档"))
                                        LabeledContent(String(localized: "渠道"), value: document.provider ?? String(localized: "其他"))
                                        LabeledContent("覆盖日期", value: LedgerImportHistory.coverageText(document))
                                        if let path = document.path { Text(path).font(.footnote).textSelection(.enabled) }
                                        NavigationLink("查看导入记录") { ImportHistoryView() }
                                    }.navigationTitle("导入文件")
                                        .onAppear(perform: recordResultOpen)
                                        .toolbar(.visible, for: .navigationBar)
                                } label: {
                                    if columns {
                                        HStack(alignment: .firstTextBaseline, spacing: GlobalSearchColumns.spacing) {
                                            Text(document.name ?? String(localized: "账单归档")).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                                                .lineLimit(1)
                                                .frame(width: GlobalSearchColumns.name, alignment: .leading)
                                            Text(document.provider ?? String(localized: "其他")).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                                                .lineLimit(1)
                                                .frame(width: GlobalSearchColumns.category, alignment: .leading)
                                            Text(document.path ?? "").balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                                                .lineLimit(1).truncationMode(.middle)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            Text(LedgerImportHistory.coverageText(document)).balancedFont(size: LedgerType.note).monospacedDigit()
                                                .foregroundStyle(BalancedPalette.meta).lineLimit(1)
                                                .fixedSize()
                                        }
                                        .frame(minHeight: 36)
                                    } else {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(document.name ?? String(localized: "账单归档")).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                                            Text(document.path ?? "").balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(1)
                                        }
                                    }
                                }
                            }
                        } header: { searchSectionHeader(String(localized: "导入文件"), aside: String(localized: "\(results.documents.count) 条")) }
                    .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .contentMargins(.top, 0, for: .scrollContent)
            .scrollContentBackground(.hidden)
        }
        .navigationTitle("搜索")
        .tint(BalancedPalette.fill)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(usesNativeSearchTab || drawsOwnField ? .hidden : .automatic, for: .navigationBar)
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .scrollDismissesKeyboard(.interactively)
        .task(id: DocumentRequest(readable: session.isLocal ? localReadable : true,
            revision: session.localTransactionPresentationRevision, invalidation: session.localGlobalSearchInvalidation)) {
            if !session.isLocal || localReadable { await load() }
        }
        .refreshable { await load(forceRefresh: true) }
        .task(id: searchRequest) { await search() }
        .onAppear { viewActive = true }
        .onDisappear { viewActive = false }
        .onChange(of: documents) { _, _ in
            if session.isLocal && localReadable { updateLocalAuxiliaryResults() }
        }
        .onChange(of: query) { _, _ in localPageIndex = 0 }
        .onChange(of: session.globalSearchFilters) { _, _ in localPageIndex = 0 }
        .onChange(of: session.localTransactionPresentationRevision) { _, _ in localPageIndex = 0 }
        .onChange(of: localReadable) { _, readable in
            if session.isLocal && !readable {
                clearLocalSearch()
                if session.privacyShielded || session.phase != .ready {
                    activeLoadID = nil; documents = []; documentError = nil; documentsLoaded = false; loading = false
                }
            }
        }
        .sheet(isPresented: $filtersPresented) {
            GlobalSearchFilterSheet(filters: session.globalSearchFilters, scope: session.globalSearchScope,
                                    accounts: session.ledger?.accounts ?? [], tags: allTags) { filters in
                session.globalSearchFilters = filters
            }
            .ledgerPrivacyProtectedSheet()
        }
        .onChange(of: session.globalSearchScope) { _, scope in
            localPageIndex = 0
            if scope == .accounts {
                session.globalSearchFilters.tag = nil
                session.globalSearchFilters.startDate = nil
                session.globalSearchFilters.endDate = nil
            } else if scope == .documents {
                session.globalSearchFilters.account = nil
                session.globalSearchFilters.tag = nil
            }
        }
        .onChange(of: session.globalTransactions) { _, _ in revision += 1 }
        .onChange(of: session.transactionMutationStates) { _, _ in revision += 1 }
    }

    /// `.txn` row for search results: no icon tile, Plex tabular amount in
    /// direction colour with a scaled `¥`, full-column rule — mirrors
    /// `BalancedLedgerTransactionRow` (TransactionViews.swift), which is
    /// private to that file.
    private func transactionLink(_ transaction: LedgerTransaction) -> some View {
        NavigationLink { TransactionDetailView(transaction: transaction).toolbar(.visible, for: .navigationBar).onAppear(perform: recordResultOpen) } label: {
            let accountLabels = TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
            if columns {
                GlobalSearchTransactionColumnsRow(
                    row: TransactionTableRow(transaction: transaction, sequence: 0, accountLabels: accountLabels),
                    ledgerCurrency: session.ledger?.valuationCurrency ?? "CNY")
            } else {
                GlobalSearchTransactionRow(transaction: transaction, accountLabels: accountLabels)
            }
        }
        // `.txn` carries no disclosure chevron in the design — the row is the
        // tap target, the amount is the right edge.
        .navigationLinkIndicatorVisibility(.hidden)
        .accessibilityIdentifier("transaction-row-\(transaction.source.line)")
        .ledgerTransactionActions(transaction)
    }

    private func load(forceRefresh: Bool = false) async {
        // Native search can reattach while the previous appearance task is cancelling.
        // Let the latest appearance take over instead of skipping it behind a busy flag.
        let loadID = UUID()
        activeLoadID = loadID
        let documentContext = DocumentRequest(readable: session.isLocal ? localReadable : true,
            revision: session.localTransactionPresentationRevision, invalidation: session.localGlobalSearchInvalidation)
        documentsLoaded = false
        loading = session.isLocal || !session.hasCachedGlobalTransactions
        if !session.isLocal { errorMessage = nil }
        documentError = nil
        defer {
            if activeLoadID == loadID {
                loading = false
                activeLoadID = nil
                if !session.isLocal { revision += 1 }
            }
        }
        if !session.isLocal {
            do { try await session.loadGlobalTransactions(forceRefresh: forceRefresh) }
            catch is CancellationError { return }
            catch { if activeLoadID == loadID { errorMessage = String(localized: "流水加载失败：") + error.localizedDescription } }
        } else if forceRefresh {
            localPageIndex = 0
            revision += 1
        }
        guard activeLoadID == loadID, !Task.isCancelled else { return }
        do {
            let loadedDocuments = try await session.importDocuments()
            guard activeLoadID == loadID, !Task.isCancelled else { return }
            if session.isLocal {
                guard localReadable, documentContext == DocumentRequest(readable: localReadable,
                    revision: session.localTransactionPresentationRevision, invalidation: session.localGlobalSearchInvalidation) else { return }
            }
            documents = loadedDocuments
            documentsLoaded = true
        }
        catch is CancellationError {
            if session.isLocal, !Task.isCancelled, activeLoadID == loadID, localReadable {
                documentError = String(localized: "文件读取已中断，请重新加载文件。")
            }
            return
        }
        catch {
            if activeLoadID == loadID {
                if session.isLocal {
                    documents = []
                    documentError = String(localized: "导入文件加载失败：") + error.localizedDescription
                } else {
                    errorMessage = [errorMessage, String(localized: "导入文件加载失败：") + error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
                }
            }
        }
    }

    private func search() async {
        if session.isLocal { await searchLocal(); return }
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        let query = query
        let transactions = session.visibleGlobalTransactions
        let accounts = session.ledger?.accounts ?? []
        let documents = documents
        let scope = session.globalSearchScope
        let filters = session.globalSearchFilters
        let result = await Task.detached(priority: .userInitiated) {
            LedgerGlobalSearch.search(query, transactions: transactions, accounts: accounts, documents: documents, scope: scope, filters: filters)
        }.value
        guard !Task.isCancelled else { return }
        results = result
        limit = 50
    }

    private func clearLocalSearch() {
        localSearchID = nil
        localSearching = false
        localWindow = nil
        localTags = nil
        localSearchCompleted = false
        completedSearchRequest = nil
        results = LedgerSearchResults()
    }

    private func updateLocalAuxiliaryResults() {
        let auxiliary = LedgerGlobalSearch.search(query, transactions: [], accounts: session.ledger?.accounts ?? [],
            documents: documents, scope: session.globalSearchScope, filters: session.globalSearchFilters)
        results.accounts = auxiliary.accounts
        results.documents = auxiliary.documents
        results.destinations = auxiliary.destinations
    }

    private func searchLocal() async {
        guard viewActive else { return }
        guard localReadable else { clearLocalSearch(); return }
        localSearchCompleted = false
        updateLocalAuxiliaryResults()
        let id = UUID(), request = searchRequest
        localSearchID = id
        localSearching = true
        defer { if localSearchID == id { localSearching = false } }
        do {
            try await Task.sleep(for: .milliseconds(180))
            var previous = completedSearchRequest
            previous?.page = request.page
            let advance = previous == request && completedSearchRequest?.page == request.page - 1
                && localWindow?.continuation != nil
            var window: LedgerSession.LocalSearchWindow
            if advance, let continuation = localWindow?.continuation {
                window = try await session.localGlobalSearchWindow(query: request.query, scope: request.scope,
                    filters: request.filters, continuation: continuation)
            } else {
                window = try await session.localGlobalSearchWindow(query: request.query, scope: request.scope, filters: request.filters)
            }
            // Forward uses one scan and the current continuation. Backward or
            // invalidated anchors replay without retaining old transaction windows.
            if request.page > 0 && !advance {
                for index in 0..<request.page {
                    guard let continuation = window.continuation else {
                        if !Task.isCancelled, localSearchID == id, request == searchRequest { localPageIndex = index }
                        return
                    }
                    window = try await session.localGlobalSearchWindow(query: request.query, scope: request.scope,
                        filters: request.filters, continuation: continuation)
                }
            }
            guard !Task.isCancelled, localSearchID == id, request == searchRequest, localReadable else { return }
            var combined = LedgerGlobalSearch.search(request.query, transactions: [],
                accounts: session.ledger?.accounts ?? [], documents: documents, scope: request.scope, filters: request.filters)
            combined.transactions = window.result.transactions
            combined.tags = window.result.tags
            results = combined
            localWindow = window
            localTags = window.result.availableTags
            localSearchCompleted = true
            completedSearchRequest = request
            errorMessage = nil
        } catch is CancellationError {
            if !Task.isCancelled, localSearchID == id, request == searchRequest, viewActive {
                errorMessage = String(localized: "搜索已中断，请重新加载。")
            }
        }
        catch {
            if !Task.isCancelled, localSearchID == id, request == searchRequest {
                localWindow = nil
                results.transactions = []
                results.tags = []
                localTags = nil
                errorMessage = String(localized: "搜索失败：") + error.localizedDescription
            }
        }
    }

    private func recordResultOpen() { session.recordGlobalSearch(query) }

    /// An account opened without a constraint currency has an empty
    /// `currency`; show the one it holds, as an account link does.
    private func detailCurrency(for account: LedgerAccount) -> String {
        if case let .resolved(target)? = session.ledger?.resolveExternalAccount(account.account, currency: account.currency) {
            return target.currency
        }
        return account.currency
    }

    private func searchSectionHeader(_ text: String, aside: String? = nil) -> some View {
        BalancedSectionLabel(text: text, aside: aside).textCase(nil)
    }

    /// A `.key`-style example row in the "可以搜什么" list (d05): a label and a
    /// sample value, read-only — it documents what the query syntax accepts,
    /// not a control.
    private func searchHintRow(label: String, value: String, valueMono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
            Spacer()
            Group {
                if valueMono {
                    Text(value).balancedMono(size: LedgerType.note)
                } else {
                    Text(value).balancedFont(size: LedgerType.body)
                }
            }
            .foregroundStyle(BalancedPalette.ink)
        }
        .padding(.vertical, 5)
    }

    private var searchHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if usesNativeSearchTab {
                    Text("搜索").font(.largeTitle.bold())
                }
                if drawsOwnField {
                    ownField
                } else {
                    Spacer()
                }
                Button { filtersPresented = true } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 17, weight: .regular))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(session.globalSearchFilters.isEmpty ? BalancedPalette.secondary : BalancedPalette.ink)
                .accessibilityLabel("筛选")
                .accessibilityValue(session.globalSearchFilters.isEmpty ? "全部日期" : "\(session.globalSearchFilters.count) 项条件")
                .accessibilityIdentifier("global-search-filters")
                .disabled(session.isLocal && localTags == nil)
            }
            if usesNativeSearchTab || drawsOwnField {
                Picker("搜索范围", selection: $session.globalSearchScope) {
                    ForEach(LedgerGlobalSearchScope.allCases) { scope in Text(scope.title).tag(scope) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("global-search-scopes")
            }
            if !session.globalSearchFilters.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        if let account = session.globalSearchFilters.account {
                            filterChip(session.ledger?.accounts.first { $0.account == account }?.label ?? account) {
                                session.globalSearchFilters.account = nil
                            }
                        }
                        if let tag = session.globalSearchFilters.tag {
                            filterChip("#" + tag) { session.globalSearchFilters.tag = nil }
                        }
                        if session.globalSearchFilters.hasDateRange {
                            filterChip((session.globalSearchFilters.startDate ?? String(localized: "最早")) + String(localized: " 至 ") + (session.globalSearchFilters.endDate ?? String(localized: "最新"))) {
                                session.globalSearchFilters.startDate = nil
                                session.globalSearchFilters.endDate = nil
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    /// The field of a page under no navigation bar (`drawsOwnField`). ⌘F
    /// focuses it.
    private var ownField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(BalancedPalette.secondary)
            TextField("搜索整个账本", text: $query)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .onSubmit { session.recordGlobalSearch(query) }
                .ledgerFindTarget()
                .accessibilityIdentifier("global-search-field")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(BalancedPalette.meta)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous).fill(BalancedPalette.sunken))
        .overlay(RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous).stroke(BalancedPalette.rule, lineWidth: 0.5))
    }

    private func filterChip(_ title: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) { Label(title, systemImage: "xmark.circle.fill").font(.body) }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityLabel("移除筛选：\(title)")
    }

    private struct DocumentRequest: Equatable {
        let readable: Bool
        let revision: UUID?
        let invalidation: Int
    }
    private struct SearchRequest: Equatable {
        let query: String
        let scope: LedgerGlobalSearchScope
        let filters: LedgerGlobalSearchFilters
        let revision: Int
        let localRevision: UUID?
        let reload: Int
        let readable: Bool
        var page: Int
        let invalidation: Int
        let active: Bool
    }
}

private struct LocalSearchTagTransactionsView: View {
    @EnvironmentObject private var session: LedgerSession
    let tag: String
    let filters: LedgerGlobalSearchFilters
    @State private var window: LedgerSession.LocalSearchWindow?
    @State private var pageIndex = 0
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var reload = 0
    @State private var viewActive = false
    private var readable: Bool {
        session.phase == .ready && !session.privacyShielded && !session.isRangeLoading
            && !session.isValuationCurrencyLoading && !session.transactionMutationStates.values.contains(.pending)
    }
    private struct RequestKey: Equatable {
        let revision: UUID?
        let invalidation: Int
        let readable: Bool
        let page: Int
        let reload: Int
        let tag: String
        let filters: LedgerGlobalSearchFilters
        let active: Bool
    }
    private var key: RequestKey {
        .init(revision: session.localTransactionPresentationRevision, invalidation: session.localGlobalSearchInvalidation,
            readable: readable, page: pageIndex, reload: reload, tag: tag, filters: filters, active: viewActive)
    }
    var body: some View {
        List {
            if loading { ProgressView("正在读取标签流水…") }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.secondary)
                Button("重试") { reload += 1 }
            }
            if let window {
                Section("流水 · \(window.result.matchedCount)") {
                    ForEach(window.result.transactions) { transaction in
                        NavigationLink {
                            TransactionDetailView(transaction: transaction)
                        } label: {
                            GlobalSearchTransactionRow(transaction: transaction,
                                accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? []))
                        }
                        .ledgerTransactionActions(transaction)
                        .disabled(loading)
                    }
                    HStack {
                        Button("上一页") { pageIndex -= 1 }.disabled(pageIndex == 0 || loading)
                        Spacer()
                        Text("第 \(pageIndex + 1) 页").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("下一页") { pageIndex += 1 }.disabled(window.continuation == nil || loading)
                    }
                }
            }
        }
        .navigationTitle("#" + tag)
        .terminalNativeChrome()
        .toolbar(.visible, for: .navigationBar)
        .task(id: key) { await load() }
        .onAppear { viewActive = true }
        .onDisappear { viewActive = false }
        .onChange(of: readable) { _, allowed in if !allowed { window = nil; errorMessage = nil } }
        .onChange(of: session.localTransactionPresentationRevision) { _, _ in pageIndex = 0 }
    }
    private func load() async {
        guard viewActive else { return }
        guard readable else { window = nil; loading = false; return }
        errorMessage = nil
        let captured = key
        loading = true
        defer { if captured == key { loading = false } }
        do {
            var narrowed = filters
            narrowed.tag = tag
            var result = try await session.localGlobalSearchWindow(query: "", scope: .transactions, filters: narrowed)
            if captured.page > 0 {
                for index in 0..<captured.page {
                    guard let continuation = result.continuation else {
                        if !Task.isCancelled, captured == key { pageIndex = index }
                        return
                    }
                    result = try await session.localGlobalSearchWindow(query: "", scope: .transactions,
                        filters: narrowed, continuation: continuation)
                }
            }
            guard !Task.isCancelled, captured == key, readable else { return }
            window = result
        } catch is CancellationError {
            if !Task.isCancelled, captured == key { errorMessage = String(localized: "读取已中断，请重试。") }
        }
        catch { if !Task.isCancelled, captured == key { errorMessage = error.localizedDescription } }
    }
}

/// `.txn` row for search results (d06): a 34pt `MM-DD` lede gutter, payee over
/// category/tag metadata, amount right-aligned in direction colour with a
/// scaled `¥` — no icon tile, no mono amount, no disclosure chevron.
/// Equivalent to `BalancedLedgerTransactionRow` in TransactionViews.swift,
/// which is private to that file and has no date gutter (it is grouped under a
/// `.daysep` instead).
private struct GlobalSearchTransactionRow: View {
    let transaction: LedgerTransaction
    let accountLabels: [String: String]

    private var presentation: TransactionPresentation { TransactionPresentation(transaction: transaction) }
    private var visual: TransactionVisualCategory {
        TransactionVisualCategory.resolve(transaction: transaction, presentation: presentation, accountLabels: accountLabels)
    }

    /// `03-28` — the design's `.lede` column drops the year from `yyyy-MM-dd`.
    private var ledeDate: String {
        let parts = transaction.date.split(separator: "-")
        guard parts.count == 3 else { return transaction.date }
        return "\(parts[1])-\(parts[2])"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(ledeDate)
                .balancedFont(size: LedgerType.note)
                .monospacedDigit()
                .foregroundStyle(BalancedPalette.meta)
                .padding(.top, 2)
                .frame(width: 34, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(presentation.title).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                HStack(spacing: 6) {
                    Text(visual.categoryLabel).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    ForEach(transaction.tags ?? [], id: \.self) { tag in
                        Text("#" + tag).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    }
                }
            }
            Spacer(minLength: 8)
            BalancedAmount(
                minorUnits: presentation.minorUnits,
                currency: presentation.currency,
                size: LedgerType.body,
                color: presentation.kind == .income ? BalancedPalette.income : presentation.kind == .expense ? BalancedPalette.ink : BalancedPalette.ink,
                showsCurrency: true,
                currencyScale: 0.78
            )
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .contentShape(Rectangle())
    }
}

/// Column widths of search results on a wide page (`GlobalSearchView.columns`).
/// The payee column takes what is left, so the amount column stays one
/// right-hand edge however long a payee is.
enum GlobalSearchColumns {
    static let spacing: CGFloat = 14
    static let date: CGFloat = 96
    static let category: CGFloat = 120
    static let accounts: CGFloat = 200
    static let amount: CGFloat = 120
    /// An account's or a file's name, before its path.
    static let name: CGFloat = 240
}

/// The column titles above transaction results on a wide page.
private struct GlobalSearchColumnsHeader: View {
    var body: some View {
        HStack(spacing: GlobalSearchColumns.spacing) {
            title("日期").frame(width: GlobalSearchColumns.date, alignment: .leading)
            title("收款方").frame(maxWidth: .infinity, alignment: .leading)
            title("分类").frame(width: GlobalSearchColumns.category, alignment: .leading)
            title("账户").frame(width: GlobalSearchColumns.accounts, alignment: .leading)
            title("金额").frame(width: GlobalSearchColumns.amount, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .accessibilityHidden(true)
    }

    private func title(_ key: LocalizedStringKey) -> some View {
        Text(key).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.meta).lineLimit(1)
    }
}

/// A transaction result as one line of columns, the way 流水's table reads
/// it (`TransactionTableRow`): the date with its weekday, payee with the
/// note and tags beneath, category, money flow, and a right-aligned
/// tabular amount with the list's sign, income colour and masking.
private struct GlobalSearchTransactionColumnsRow: View {
    @EnvironmentObject private var session: LedgerSession
    let row: TransactionTableRow
    let ledgerCurrency: String

    private var amountText: String {
        guard session.amountsVisible else { return "••••••" }
        let sign = row.kind == .expense ? "−" : row.kind == .income ? "+" : ""
        return sign + MoneyText.format(minorUnits: abs(row.signedMinorUnits), currency: row.currency,
                                       showsCurrency: row.currency != ledgerCurrency)
    }

    private var detail: String {
        [row.note, row.tagText].filter { !$0.isEmpty }.joined(separator: "  ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: GlobalSearchColumns.spacing) {
            Text(TransactionLedgerTable.dateLabel(row.date))
                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.secondary)
                .lineLimit(1)
                .frame(width: GlobalSearchColumns.date, alignment: .leading)
                .accessibilityLabel(TransactionDateHeaderFormatter.format(row.date))
            VStack(alignment: .leading, spacing: 3) {
                Text(row.payee).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                if !detail.isEmpty {
                    Text(detail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.isRefund ? String(localized: "退款") + " · " + row.category : row.category)
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary).lineLimit(1)
                .frame(width: GlobalSearchColumns.category, alignment: .leading)
            Text(row.accounts)
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary).lineLimit(1)
                .truncationMode(.middle)
                .frame(width: GlobalSearchColumns.accounts, alignment: .leading)
            Text(amountText)
                .font(BalancedWeight.medium.font(size: LedgerType.body, relativeTo: .body))
                .monospacedDigit()
                .foregroundStyle(row.kind == .income ? BalancedPalette.income : BalancedPalette.ink)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: GlobalSearchColumns.amount, alignment: .trailing)
                .accessibilityLabel(session.amountsVisible ? amountText : String(localized: "金额已隐藏"))
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct GlobalSearchFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LedgerGlobalSearchFilters
    @State private var limitsDates: Bool
    @State private var start: Date
    @State private var end: Date
    let scope: LedgerGlobalSearchScope
    let accounts: [LedgerAccount]
    let tags: [String]
    let apply: (LedgerGlobalSearchFilters) -> Void

    init(filters: LedgerGlobalSearchFilters, scope: LedgerGlobalSearchScope, accounts: [LedgerAccount], tags: [String], apply: @escaping (LedgerGlobalSearchFilters) -> Void) {
        _draft = State(initialValue: filters)
        _limitsDates = State(initialValue: filters.hasDateRange)
        _start = State(initialValue: Self.parse(filters.startDate) ?? Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date())
        _end = State(initialValue: Self.parse(filters.endDate) ?? Date())
        self.scope = scope
        self.accounts = accounts
        self.tags = tags
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            List {
                if scope != .documents {
                    Section("账户") {
                        Picker("账户", selection: $draft.account) {
                            Text("全部账户").tag(String?.none)
                            ForEach(accounts, id: \.account) { account in
                                Text(account.label + " · " + account.account).tag(Optional(account.account))
                            }
                        }
                        .pickerStyle(.navigationLink)
                        .accessibilityIdentifier("global-search-account-filter")
                    }
                }
                if scope == .all || scope == .transactions {
                    Section("标签") {
                        Picker("标签", selection: $draft.tag) {
                            Text("全部标签").tag(String?.none)
                            ForEach(tags, id: \.self) { tag in Text("#" + tag).tag(Optional(tag)) }
                        }
                        .pickerStyle(.navigationLink)
                        .accessibilityIdentifier("global-search-tag-filter")
                    }
                }
                if scope != .accounts {
                    Section {
                        Toggle("限定日期", isOn: $limitsDates)
                            .accessibilityIdentifier("global-search-date-filter")
                        if limitsDates {
                            DatePicker("开始", selection: $start, displayedComponents: .date)
                            DatePicker("结束", selection: $end, in: start..., displayedComponents: .date)
                        }
                    } header: { Text("日期") } footer: {
                        Text("日期包含开始与结束当天，文件按账单覆盖日期匹配。")
                    }
                }
                Section {
                    Button("清除全部筛选", role: .destructive) {
                        draft = .init()
                        limitsDates = false
                    }
                }
            }
            .navigationTitle("筛选搜索结果")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        draft.startDate = limitsDates ? Self.format(start) : nil
                        draft.endDate = limitsDates ? Self.format(end) : nil
                        apply(draft)
                        dismiss()
                    }
                    .accessibilityIdentifier("global-search-apply-filters")
                }
            }
            .onChange(of: start) { _, value in if end < value { end = value } }
        }
    }

    // Built once: the date pickers read these bindings on every render.
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func parse(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = Self.dayFormatter
        return formatter.date(from: text)
    }

    private static func format(_ date: Date) -> String {
        let formatter = Self.dayFormatter
        return formatter.string(from: date)
    }
}
