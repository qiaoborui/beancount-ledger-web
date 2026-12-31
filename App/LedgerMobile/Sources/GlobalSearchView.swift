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
    @StateObject private var menuActions = LedgerTransactionActionModel()
    @State private var opened: Opened?

    /// The result whose page is pushed, with what that page needs.
    private enum Opened: Hashable {
        case destination(LedgerDestination)
        case account(String, currency: String)
        case tag(String)
        case transaction(LedgerOpenedTransaction)
        case document(OpenedDocument)
    }
    private struct OpenedDocument: Hashable {
        let document: LedgerImportDocument

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.document.id == rhs.document.id }
        func hash(into hasher: inout Hasher) { hasher.combine(document.id) }
    }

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
            LedgerUIListPage(make: { GlobalSearchController() }, update: { controller in
                controller.actions = GlobalSearchActions(
                    open: { open($0) },
                    retry: { Task { await load(forceRefresh: true) } },
                    retryDocuments: { Task { await load() } },
                    clearRecent: { session.clearRecentGlobalSearches() },
                    turn: { localPageIndex += $0 },
                    more: { limit += 50 },
                    menu: { [menuActions, session] in menuActions.menu(for: $0, session: session) })
                controller.onRefresh = { await load(forceRefresh: true) }
                controller.show(entries, textSize: LedgerTextSizeOverride.scaledValue(100, style: .body), typeSize: dynamicTypeSize)
            })
        }
        .modifier(LedgerTransactionActionPresenter(model: menuActions))
        .navigationDestination(item: $opened) { page(for: $0).toolbar(.visible, for: .navigationBar) }
        .navigationTitle("搜索")
        .tint(BalancedPalette.fill)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(usesNativeSearchTab || drawsOwnField ? .hidden : .automatic, for: .navigationBar)
        .background(BalancedPalette.page)
        .task(id: DocumentRequest(readable: session.isLocal ? localReadable : true,
            revision: session.localTransactionPresentationRevision, invalidation: session.localGlobalSearchInvalidation)) {
            if !session.isLocal || localReadable { await load() }
        }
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

    // MARK: Rows

    private typealias Entry = LedgerUIEntry<GlobalSearchItem, GlobalSearchContent>

    /// The search ran to its end and found nothing.
    private var foundNothing: Bool {
        results.isEmpty && !loading && !localSearching && errorMessage == nil && documentError == nil
            && (!session.isLocal || (localSearchCompleted &&
                ((session.globalSearchScope != .all && session.globalSearchScope != .documents) || documentsLoaded)))
    }

    /// The page's rows, top to bottom.
    private var entries: [Entry] {
        var entries: [Entry] = []
        // Only with nothing to show: above results it would push them down.
        if (loading || localSearching) && hasSearch && results.isEmpty { entries.append(.init(item: .loading, content: .loading(String(localized: "正在搜索…")))) }
        if let errorMessage {
            entries.append(.init(item: .message, content: .message(errorMessage, retry: String(localized: "重新加载"))))
        }
        if let documentError {
            entries.append(.init(item: .documentMessage, content: .message(documentError, retry: String(localized: "重新加载文件"))))
        }
        if !hasSearch {
            entries += startEntries
        } else if foundNothing {
            entries.append(.init(item: .empty, content: .blank(
                title: String(localized: "没有符合条件的结果"),
                detail: query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? String(localized: "试试其他搜索范围或筛选条件。")
                    : String(localized: "未找到“\(query)”的匹配结果，试试其他关键词。"))))
        } else {
            entries += resultEntries + transactionEntries + documentEntries
        }
        for index in entries.indices.dropFirst() {
            guard case .heading(let section, let aside, _) = entries[index].content else { continue }
            entries[index].content = .heading(section, aside: aside, gap: GlobalSearchMetrics.sectionGap)
        }
        return entries
    }

    /// What was searched before, and what the field takes: examples of its
    /// syntax, not controls.
    private var startEntries: [Entry] {
        var entries: [Entry] = []
        if session.recentGlobalSearches.isEmpty {
            entries.append(.init(item: .start, content: .blank(
                title: String(localized: "搜索整个账本"), detail: String(localized: "查找流水、账户、标签和文件"))))
        } else {
            entries.append(heading(.recent))
            entries += session.recentGlobalSearches.map { Entry(item: .recent($0), content: .recent($0)) }
        }
        entries.append(heading(.hints))
        let hints: [(label: String, value: String, mono: Bool)] = [
            (String(localized: "商户与摘要"), String(localized: "任意文字"), false),
            (String(localized: "账户"), "Assets:Bank:CMB", true),
            (String(localized: "标签"), String(localized: "#装修"), false),
            (String(localized: "金额"), "38.5", true),
            (String(localized: "日期"), "2026-03", false),
        ]
        entries += hints.map { Entry(item: .hint($0.label), content: .hint(label: $0.label, value: $0.value, mono: $0.mono)) }
        return entries
    }

    private var resultEntries: [Entry] {
        var entries: [Entry] = []
        if !results.destinations.isEmpty {
            entries.append(heading(.destinations))
            entries += results.destinations.map {
                Entry(item: .destination($0), content: .line(.init(symbol: $0.systemImage, title: $0.title)))
            }
        }
        if !results.accounts.isEmpty {
            entries.append(heading(.accounts, count: results.accounts.count))
            entries += results.accounts.map { Entry(item: .account($0.account, wide: columns), content: content($0)) }
        }
        if !results.tags.isEmpty {
            entries.append(heading(.tags))
            entries += results.tags.map {
                Entry(item: .tag($0), content: .line(.init(symbol: "number", title: $0, identifier: "global-search-tag-" + $0,
                                                           enabled: !(session.isLocal && localSearching))))
            }
        }
        return entries
    }

    private var transactionEntries: [Entry] {
        guard !results.transactions.isEmpty else { return [] }
        var entries = [heading(.transactions, count: localWindow?.result.matchedCount ?? results.transactions.count)]
        if columns {
            entries.append(.init(item: .columnTitles, content: .columnTitles([
                .init(text: String(localized: "日期"), face: .noteMedium, token: .meta, width: GlobalSearchColumns.date),
                .init(text: String(localized: "收款方"), face: .noteMedium, token: .meta),
                .init(text: String(localized: "分类"), face: .noteMedium, token: .meta, width: GlobalSearchColumns.category),
                .init(text: String(localized: "账户"), face: .noteMedium, token: .meta, width: GlobalSearchColumns.accounts),
                .init(text: String(localized: "金额"), face: .noteMedium, token: .meta, width: GlobalSearchColumns.amount, trailing: true),
            ])))
        }
        let labels = TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        entries += results.transactions.prefix(session.isLocal ? 100 : limit).map { transaction in
            Entry(item: .transaction(transaction.id, wide: columns), content: .transaction(content(transaction, labels: labels)))
        }
        if session.isLocal {
            entries.append(.init(item: .pages, content: .pages(
                index: localPageIndex, back: localPageIndex > 0 && !localSearching,
                forward: localWindow?.continuation != nil && !localSearching)))
        } else if results.transactions.count > limit {
            entries.append(.init(item: .more, content: .more))
        }
        return entries
    }

    private var documentEntries: [Entry] {
        guard !results.documents.isEmpty else { return [] }
        return [heading(.documents, count: results.documents.count)]
            + results.documents.map { Entry(item: .document($0.id, wide: columns), content: content($0)) }
    }

    private func content(_ account: LedgerAccount) -> GlobalSearchContent {
        guard columns else { return .line(.init(title: account.label, detail: account.account)) }
        return .columns([
            .init(text: account.label, face: .body, token: .ink, width: GlobalSearchColumns.name),
            .init(text: account.account, face: .mono, token: .meta, middle: true),
            .init(text: account.currency, face: .mono, token: .meta, width: GlobalSearchColumns.amount, trailing: true),
        ], chevron: true)
    }

    private func content(_ document: LedgerImportDocument) -> GlobalSearchContent {
        let name = document.name ?? String(localized: "账单归档")
        guard columns else { return .line(.init(title: name, detail: document.path ?? "", short: true)) }
        return .columns([
            .init(text: name, face: .body, token: .ink, width: GlobalSearchColumns.name),
            .init(text: document.provider ?? String(localized: "其他"), face: .note, token: .secondary, width: GlobalSearchColumns.category),
            .init(text: document.path ?? "", face: .mono, token: .meta, middle: true),
            .init(text: LedgerImportHistory.coverageText(document), face: .note, token: .meta, width: GlobalSearchColumns.coverage, trailing: true),
        ], chevron: true)
    }

    private func heading(_ section: GlobalSearchSection, count: Int? = nil) -> Entry {
        .init(item: .heading(section), content: .heading(section, aside: count.map { String(localized: "\($0) 条") }))
    }

    private func content(_ transaction: LedgerTransaction, labels: [String: String]) -> GlobalSearchContent.Transaction {
        .init(transaction, labels: labels, amountsVisible: session.amountsVisible,
              columns: columns ? table(transaction, labels: labels) : nil,
              preparing: menuActions.preparingID == transaction.id, enabled: !(session.isLocal && localSearching))
    }

    /// A transaction as one line of columns, the way 流水's table reads it:
    /// the date with its weekday, payee over note and tags, category, money
    /// flow, and the amount with the table's sign, colour and masking.
    private func table(_ transaction: LedgerTransaction, labels: [String: String]) -> [GlobalSearchContent.Column] {
        let row = TransactionTableRow(transaction: transaction, sequence: 0, accountLabels: labels)
        let sign = row.kind == .expense ? "−" : row.kind == .income ? "+" : ""
        let amount = session.amountsVisible
            ? sign + MoneyText.format(minorUnits: abs(row.signedMinorUnits), currency: row.currency,
                                      showsCurrency: row.currency != (session.ledger?.valuationCurrency ?? "CNY"))
            : "••••••"
        return [
            .init(text: TransactionLedgerTable.dateLabel(row.date), face: .note, token: .secondary, width: GlobalSearchColumns.date,
                  spoken: TransactionDateHeaderFormatter.format(row.date)),
            .init(text: row.payee, face: .body, token: .ink, detail: [row.note, row.tagText].filter { !$0.isEmpty }.joined(separator: "  ")),
            .init(text: row.isRefund ? String(localized: "退款") + " · " + row.category : row.category, face: .note, token: .secondary,
                  width: GlobalSearchColumns.category),
            .init(text: row.accounts, face: .note, token: .secondary, width: GlobalSearchColumns.accounts, middle: true),
            .init(text: amount, face: .strong, token: row.kind == .income ? .income : .ink, width: GlobalSearchColumns.amount, trailing: true,
                  spoken: session.amountsVisible ? amount : String(localized: "金额已隐藏")),
        ]
    }

    // MARK: Opening a result

    private func open(_ item: GlobalSearchItem) {
        switch item {
        case .recent(let text):
            query = text
            session.recordGlobalSearch(text)
            return
        case .destination(let destination): opened = .destination(destination)
        case .account(let path, _):
            guard let account = results.accounts.first(where: { $0.account == path }) else { return }
            opened = .account(path, currency: detailCurrency(for: account))
        case .tag(let tag): opened = .tag(tag)
        case .transaction(let id, _):
            guard let transaction = results.transactions.first(where: { $0.id == id }) else { return }
            opened = .transaction(LedgerOpenedTransaction(transaction: transaction))
        case .document(let id, _):
            guard let document = results.documents.first(where: { $0.id == id }) else { return }
            opened = .document(OpenedDocument(document: document))
        default: return
        }
        session.recordGlobalSearch(query)
    }

    @ViewBuilder
    private func page(for opened: Opened) -> some View {
        switch opened {
        case .destination(let destination): LedgerDestinationView(destination: destination)
        case .account(let path, let currency): AccountDetailView(account: path, currency: currency)
        case .tag(let tag):
            if session.isLocal {
                LocalSearchTagTransactionsView(tag: tag, filters: session.globalSearchFilters)
            } else {
                RemoteSearchTagTransactionsView(tag: tag, filters: session.globalSearchFilters)
            }
        case .transaction(let opened): TransactionDetailView(transaction: opened.transaction)
        case .document(let opened): GlobalSearchDocumentPage(document: opened.document)
        }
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

    /// An account opened without a constraint currency has an empty
    /// `currency`; show the one it holds, as an account link does.
    private func detailCurrency(for account: LedgerAccount) -> String {
        if case let .resolved(target)? = session.ledger?.resolveExternalAccount(account.account, currency: account.currency) {
            return target.currency
        }
        return account.currency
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

/// The transactions under a tag, drawn as the results are.
private struct SearchTagList: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let transactions: [LedgerTransaction]
    /// Over the transactions, and under them.
    var before: [LedgerUIEntry<GlobalSearchItem, GlobalSearchContent>] = []
    var after: [LedgerUIEntry<GlobalSearchItem, GlobalSearchContent>] = []
    var enabled = true
    var retry: () -> Void = {}
    var turn: (Int) -> Void = { _ in }
    @StateObject private var menuActions = LedgerTransactionActionModel()
    @State private var opened: LedgerOpenedTransaction?

    var body: some View {
        LedgerUIListPage(make: { GlobalSearchController() }, update: { controller in
            controller.actions = GlobalSearchActions(
                open: { item in
                    guard case .transaction(let id, _) = item, let transaction = transactions.first(where: { $0.id == id }) else { return }
                    opened = LedgerOpenedTransaction(transaction: transaction)
                },
                retry: retry, turn: turn,
                menu: { [menuActions, session] in menuActions.menu(for: $0, session: session) })
            controller.show(before + rows + after, textSize: LedgerTextSizeOverride.scaledValue(100, style: .body), typeSize: dynamicTypeSize)
        })
        .modifier(LedgerTransactionActionPresenter(model: menuActions))
        .navigationDestination(item: $opened) { TransactionDetailView(transaction: $0.transaction) }
    }

    private var rows: [LedgerUIEntry<GlobalSearchItem, GlobalSearchContent>] {
        let labels = TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        return transactions.map { transaction in
            .init(item: .transaction(transaction.id, wide: false), content: .transaction(.init(
                transaction, labels: labels, amountsVisible: session.amountsVisible,
                preparing: menuActions.preparingID == transaction.id, enabled: enabled)))
        }
    }
}

/// Every transaction of a server's ledger under a tag, within the filters.
private struct RemoteSearchTagTransactionsView: View {
    @EnvironmentObject private var session: LedgerSession
    let tag: String
    let filters: LedgerGlobalSearchFilters

    var body: some View {
        SearchTagList(transactions: session.visibleGlobalTransactions.filter { ($0.tags ?? []).contains(tag) && filters.includes($0) })
            .navigationTitle("#" + tag)
            .terminalNativeChrome()
    }
}

/// An imported statement: what it is, and the way to its import.
private struct GlobalSearchDocumentPage: View {
    let document: LedgerImportDocument
    @State private var history = false

    var body: some View {
        LedgerUIFormPage(style: .system, sections: [LedgerUIFormSection(id: "document", items: items)])
            .navigationTitle("导入文件")
            .navigationDestination(isPresented: $history) { ImportHistoryView() }
    }

    private var items: [LedgerUIFormItem] {
        func fact(_ id: String, _ title: String, _ value: String) -> LedgerUIFormItem {
            .row(LedgerUIFormRow(id: "search-document-" + id, title: title, value: value))
        }
        var items = [
            fact("name", String(localized: "文件"), document.name ?? String(localized: "账单归档")),
            fact("provider", String(localized: "渠道"), document.provider ?? String(localized: "其他")),
            fact("coverage", String(localized: "覆盖日期"), LedgerImportHistory.coverageText(document)),
        ]
        if let path = document.path { items.append(.content(id: "path", LedgerUIFormWords(
            text: path, token: .ink, selectable: true, insets: NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20)), ruled: true)) }
        items.append(.row(LedgerUIFormRow(id: "search-document-history", title: String(localized: "查看导入记录"), end: .disclosure,
                                          tap: LedgerUIFormAction { history = true })))
        return items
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
    private var before: [LedgerUIEntry<GlobalSearchItem, GlobalSearchContent>] {
        var entries: [LedgerUIEntry<GlobalSearchItem, GlobalSearchContent>] = []
        if loading, window == nil { entries.append(.init(item: .loading, content: .loading(String(localized: "正在读取标签流水…")))) }
        if let errorMessage { entries.append(.init(item: .message, content: .message(errorMessage, retry: String(localized: "重试")))) }
        if let window {
            entries.append(.init(item: .heading(.transactions), content: .heading(.transactions, aside: String(localized: "\(window.result.matchedCount) 条"))))
        }
        return entries
    }

    var body: some View {
        SearchTagList(
            transactions: window?.result.transactions ?? [], before: before,
            after: window.map { window in
                [.init(item: .pages, content: .pages(index: pageIndex, back: pageIndex > 0 && !loading, forward: window.continuation != nil && !loading))]
            } ?? [],
            enabled: !loading, retry: { reload += 1 }, turn: { pageIndex += $0 })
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
    /// The days a file covers, at the row's end.
    static let coverage: CGFloat = 170
}

private struct GlobalSearchFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LedgerGlobalSearchFilters
    @State private var limitsDates: Bool
    @State private var start: Date
    @State private var end: Date
    @State private var choosing: Choosing?
    let scope: LedgerGlobalSearchScope
    let accounts: [LedgerAccount]
    let tags: [String]
    let apply: (LedgerGlobalSearchFilters) -> Void

    /// The page that a filter is picked on.
    private enum Choosing: Hashable { case account, tag }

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
            LedgerUIFormPage(style: .sheet, sections: sections)
            .navigationDestination(item: $choosing) { choices($0) }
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

    private var sections: [LedgerUIFormSection] {
        var sections: [LedgerUIFormSection] = []
        func choice(_ id: String, _ title: String, _ value: String, _ page: Choosing) -> LedgerUIFormSection {
            LedgerUIFormSection(id: id, header: title, items: [
                .row(LedgerUIFormRow(id: "global-search-\(id)-filter", title: title, value: value, end: .disclosure,
                                     tap: LedgerUIFormAction { choosing = page }, least: 52 + 1 / 3)),
            ])
        }
        if scope != .documents {
            sections.append(choice("account", String(localized: "账户"), accounts.first { $0.account == draft.account }.map(Self.name)
                ?? draft.account ?? String(localized: "全部账户"), .account))
        }
        if scope == .all || scope == .transactions {
            sections.append(choice("tag", String(localized: "标签"), draft.tag.map { "#" + $0 } ?? String(localized: "全部标签"), .tag))
        }
        if scope != .accounts {
            var items: [LedgerUIFormItem] = [
                .row(LedgerUIFormRow(id: "global-search-date-filter", title: String(localized: "限定日期"), end: .systemToggle(limitsDates),
                                     set: LedgerUIFormAction { limitsDates = $0 })),
            ]
            if limitsDates {
                items += [
                    .row(LedgerUIFormRow(id: "global-search-start", title: String(localized: "开始"), end: .day(start), pick: LedgerUIFormAction { start = $0 })),
                    .row(LedgerUIFormRow(id: "global-search-end", title: String(localized: "结束"), end: .day(end), pick: LedgerUIFormAction { end = $0 },
                                         earliest: start)),
                ]
            }
            sections.append(LedgerUIFormSection(id: "dates", header: String(localized: "日期"),
                                                footer: String(localized: "日期包含开始与结束当天，文件按账单覆盖日期匹配。"), items: items))
        }
        sections.append(LedgerUIFormSection(id: "clear", items: [
            .row(LedgerUIFormRow(id: "global-search-clear-filters", title: String(localized: "清除全部筛选"), token: .expense, tap: LedgerUIFormAction {
                draft = .init()
                limitsDates = false
            }, least: 52 + 1 / 3, stock: true)),
        ]))
        return sections
    }

    private static func name(_ account: LedgerAccount) -> String { account.label + " · " + account.account }

    /// Everything, or one of what there is, ticked.
    private func choices(_ page: Choosing) -> some View {
        let names: [String], values: [String], chosen: String?
        switch page {
        case .account: (names, values, chosen) = (accounts.map(Self.name), accounts.map(\.account), draft.account)
        case .tag: (names, values, chosen) = (tags.map { "#" + $0 }, tags, draft.tag)
        }
        func row(_ title: String, _ value: String?) -> LedgerUIFormItem {
            .row(LedgerUIFormRow(id: "global-search-choice-" + (value ?? "all"), title: title, end: value == chosen ? .symbol("checkmark", .fill) : .none,
                                 tap: LedgerUIFormAction {
                                     if page == .account { draft.account = value } else { draft.tag = value }
                                     choosing = nil
                                 }, least: 52 + 1 / 3))
        }
        return LedgerUIFormPage(style: .sheet, sections: [
            LedgerUIFormSection(id: "choices", items: [row(page == .account ? String(localized: "全部账户") : String(localized: "全部标签"), nil)]
                + zip(names, values).map { row($0, $1) }),
        ])
        .navigationTitle(page == .account ? "账户" : "标签")
        .navigationBarTitleDisplayMode(.inline)
        .terminalNativeChrome()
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
