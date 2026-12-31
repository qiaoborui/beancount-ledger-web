import CryptoKit
import Foundation

/// The engine's `/api/ledger/append` reply: `{"ok":true,"beanText":…}`.
struct LocalAppendResult: Decodable, Sendable {
    let beanText: String?
}

struct LocalLedgerFileDraft: Sendable {
    let path: String
    let text: String
    let revisionID: UUID
}

actor LocalLedgerRepository: LedgerRepository {
    nonisolated static let didSaveNotification = Notification.Name("LedgerLocalRevisionSaved")
    nonisolated let descriptor: LocalLedgerDescriptor
    nonisolated let workspace: LocalLedgerWorkspace
    nonisolated let storage: any LogicalLocalStorage
    private let engine: any LocalLedgerEngine
    private let validator: LocalLedgerCatalog.Validator
    /// Publication validator for writes: it also retains the validated stage
    /// model so the commit can promote it instead of importing it again.
    private let writeValidator: LocalLedgerCatalog.Validator
    /// Validator for versions that arrive by synchronization, which may make
    /// the ledger read-only; the two above refuse to.
    private let syncValidator: LocalLedgerCatalog.Validator
    /// The unsupported plugins of the last revision that was asked about.
    /// Derived from the revision's files, never stored.
    private var pluginCheck: (revisionID: UUID, plugins: [String])?
    private(set) var presentedRevisionID: UUID?
    private var importRevisionIDs: [String: UUID] = [:]
    /// Revision a post date backfill scan read; apply writes against it.
    private var postDateBackfillRevisionID: UUID?
    private var importPreviewDates: [String: Date] = [:]
    private let importAuthorizationURL: URL
    private var lastRuntimeMaintenance: Date?
    private struct PreparedOperation: Sendable {
        let preview: PreparedBookkeepingChange
        let importID: String?
        let result: LocalLedgerResponse?
    }
    private var preparedOperations: [UUID: PreparedOperation] = [:]
    /// Agent changes `writeAgentDraft` committed, by review id: the
    /// generation each was written on and the one it made. Taken once.
    private var agentWrites: [UUID: (parent: UUID, revision: UUID)] = [:]
    /// The drafts conversations hold, which the sweep of old ones leaves.
    private var openAgentDrafts: Set<UUID> = []
    /// Conversations answering at once review and write their drafts one at a
    /// time, in the order they asked; see `serializingAgentChange`.
    private var agentChangeRunning = false
    private var agentChangeWaiters: [CheckedContinuation<Void, Never>] = []

    init(descriptor: LocalLedgerDescriptor, workspace: LocalLedgerWorkspace,
         engine: any LocalLedgerEngine = EmbeddedLocalLedgerEngine.shared,
         validator: @escaping LocalLedgerCatalog.Validator = { root, entry in
             try await EmbeddedBeancountValidator.shared.validate(workspace: root, entryFile: entry)
         },
         writeValidator: LocalLedgerCatalog.Validator? = nil,
         syncValidator: LocalLedgerCatalog.Validator? = nil) {
        self.descriptor = descriptor
        self.workspace = workspace
        self.storage = DeviceLocalStorage(workspace: workspace)
        self.engine = engine
        self.validator = validator
        self.writeValidator = writeValidator ?? validator
        self.syncValidator = syncValidator ?? validator
        importAuthorizationURL = Self.importAuthorizationURL(for: descriptor.id)
        let restored = Self.loadImportAuthorizations(from: importAuthorizationURL)
        importRevisionIDs = restored.revisions
        importPreviewDates = restored.dates
    }

    init(descriptor: LocalLedgerDescriptor, storage: any LogicalLocalStorage,
         engine: any LocalLedgerEngine = EmbeddedLocalLedgerEngine.shared,
         validator: @escaping LocalLedgerCatalog.Validator,
         writeValidator: LocalLedgerCatalog.Validator? = nil,
         syncValidator: LocalLedgerCatalog.Validator? = nil) {
        self.descriptor = descriptor
        self.storage = storage
        self.workspace = storage.workspace
        self.engine = engine
        self.validator = validator
        self.writeValidator = writeValidator ?? validator
        self.syncValidator = syncValidator ?? validator
        importAuthorizationURL = Self.importAuthorizationURL(for: descriptor.id)
        let restored = Self.loadImportAuthorizations(from: importAuthorizationURL)
        importRevisionIDs = restored.revisions
        importPreviewDates = restored.dates
    }

    private struct PersistedImportAuthorization: Codable {
        let revisionID: UUID
        let createdAt: Date
    }

    private static func importAuthorizationURL(for ledgerID: UUID) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("LedgerMobile/ImportAuthorizations", isDirectory: true)
            .appendingPathComponent(ledgerID.uuidString + ".json")
    }

    private static func loadImportAuthorizations(from url: URL) -> (revisions: [String: UUID], dates: [String: Date]) {
        guard let data = try? Data(contentsOf: url),
              let persisted = try? JSONDecoder().decode([String: PersistedImportAuthorization].self, from: data) else {
            return ([:], [:])
        }
        let now = Date()
        var revisions: [String: UUID] = [:]
        var dates: [String: Date] = [:]
        for (importID, authorization) in persisted
            where now.timeIntervalSince(authorization.createdAt) < LocalLedgerWorkspace.importPreviewRetention {
            revisions[importID] = authorization.revisionID
            dates[importID] = authorization.createdAt
        }
        return (revisions, dates)
    }

    private func persistImportAuthorizations() {
        var persisted: [String: PersistedImportAuthorization] = [:]
        let now = Date()
        for (importID, revisionID) in importRevisionIDs {
            guard let createdAt = importPreviewDates[importID],
                  now.timeIntervalSince(createdAt) < LocalLedgerWorkspace.importPreviewRetention else { continue }
            persisted[importID] = PersistedImportAuthorization(revisionID: revisionID, createdAt: createdAt)
        }
        do {
            try FileManager.default.createDirectory(
                at: importAuthorizationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(persisted)
            try data.write(to: importAuthorizationURL, options: .ledgerProtected)
        } catch {
            // The in-memory authorization remains valid for the current process.
        }
    }

    /// The plugins of the current version that this app does not run. Any
    /// makes the ledger read-only until a version without them arrives.
    func unsupportedPlugins() async throws -> [String] {
        let known = pluginCheck, engine = engine, entrypoint = descriptor.entrypoint
        guard try await workspace.currentRevision() != nil else { return [] }
        let check: (revisionID: UUID, plugins: [String]) = try await workspace.withCurrentSnapshot { revision, root in
            if let known, known.revisionID == revision.id { return known }
            return (revision.id, try await engine.unsupportedPlugins(workspace: root, entrypoint: entrypoint))
        }
        pluginCheck = check
        return check.plugins
    }

    private func rememberPlugins(of page: LocalBootstrapPage, revisionID: UUID) {
        if let plugins = page.unsupportedPlugins { pluginCheck = (revisionID, plugins) }
    }

    /// Every write in this app starts here. The staged tree is validated
    /// without unsupported plugins as well, but only this check keeps a write
    /// from being the one that takes the plugin's line out.
    private func ensureWritable() async throws {
        let plugins = try await unsupportedPlugins()
        guard plugins.isEmpty else { throw LocalLedgerError.readOnly(plugins: plugins) }
    }

    func storageStatus() async throws -> LocalStorageSyncStatus { try await storage.status() }
    func synchronize() async throws -> LocalStorageSyncStatus {
        let validate = syncValidator, entry = descriptor.entrypoint
        return try await storage.synchronize { root in try await validate(root, entry) }
    }
    func resolveSyncConflicts(keepingLocal: Bool) async throws -> LocalStorageSyncStatus {
        let validate = syncValidator, entry = descriptor.entrypoint
        return try await storage.resolveConflicts(keepingLocal: keepingLocal) { root in try await validate(root, entry) }
    }
    func exportSyncConflictVersions() async throws -> URL { try await storage.exportConflictVersions() }
    /// Merges the assistant's memory folder with the Git repository's
    /// agent-memory branch; nil when the ledger does not sync with Git.
    func syncAgentMemory(folder: URL) async throws -> LedgerAgentMemorySyncResult? {
        try await storage.syncAgentMemory(folder: folder)
    }

    func bootstrap(start: String, end: String, today: String, valuationCurrency: String) async throws -> LedgerBootstrap {
        try await bootstrapSnapshot(start: start, end: end, today: today, valuationCurrency: valuationCurrency).payload
    }

    /// Default native bootstrap contract for local sessions. Legacy bootstrap
    /// remains complete for explicit compatibility callers.
    func bootstrapPage(start: String, end: String, today: String, valuationCurrency: String,
                       limit: Int = LocalTransactionWindow.listPageRows, expectedRevisionID: UUID) async throws -> LocalBootstrapPage {
        guard (1...500).contains(limit), LedgerWidgetLink.isValidDay(start),
              LedgerWidgetLink.isValidDay(end), LedgerWidgetLink.isValidDay(today), start < end else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "启动分页参数无效"))
        }
        try Task.checkCancellation()
        let query = ["start": start, "end": end, "today": today,
            "valuationCurrency": valuationCurrency, "limit": String(limit)]
        let cache = bootstrapPageCache(limit: limit)
        if let restored = try await workspace.withCurrentSnapshot({ revision, _ in
            revision.id == expectedRevisionID ? cache.loadPage(revisionID: revision.id, query: query) : nil
        }) {
            try Task.checkCancellation()
            try Self.validateBootstrapPage(restored, start: start, end: end, limit: limit)
            let current = try await workspace.currentRevision()
            try Task.checkCancellation()
            guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
            presentedRevisionID = expectedRevisionID
            rememberPlugins(of: restored, revisionID: expectedRevisionID)
            return restored
        }
        let (_, response) = try await readSnapshot("/api/ledger/bootstrap/page", query: query,
            expectedRevisionID: expectedRevisionID)
        try Task.checkCancellation()
        let result = try response.decodeBootstrapPage()
        try Self.validateBootstrapPage(result, start: start, end: end, limit: limit)
        let current = try await workspace.currentRevision()
        try Task.checkCancellation()
        guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        if let data = try? response.resultData() { cache.save(data, revisionID: expectedRevisionID, query: query) }
        presentedRevisionID = expectedRevisionID
        rememberPlugins(of: result, revisionID: expectedRevisionID)
        return result
    }

    private var eventReports: [(key: EventReportKey, result: LocalEventTagReportScan.Result)] = []

    private func bootstrapPageCache(limit: Int) -> BootstrapPresentationCache {
        // Widget one-row pages must not evict the app's validated startup page.
        let suffix = limit == LocalTransactionWindow.listPageRows ? "" : "-\(limit)"
        return BootstrapPresentationCache(ledgerID: descriptor.id, entrypoint: descriptor.entrypoint,
            directory: workspace.rootDirectory.appendingPathComponent(".bootstrap-page-presentation\(suffix)", isDirectory: true),
            legacyURL: workspace.rootDirectory.appendingPathComponent(".bootstrap-page-presentation\(suffix).json"))
    }

    struct CachedStartupPresentation: Sendable {
        let revisionID: UUID
        let page: LocalBootstrapPage
        let categories: LedgerOverviewCategories?
    }

    /// Read both cold-start projections under one validated snapshot, then recheck
    /// publication once. Never mix revisions or skip the workspace path checks.
    func cachedStartupPresentation(start: String, end: String, today: String,
        valuationCurrency: String, limit: Int = LocalTransactionWindow.listPageRows) async throws -> CachedStartupPresentation? {
        guard (1...500).contains(limit), LedgerWidgetLink.isValidDay(start),
              LedgerWidgetLink.isValidDay(end), LedgerWidgetLink.isValidDay(today), start < end else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "启动分页参数无效"))
        }
        try Task.checkCancellation()
        let query = ["start": start, "end": end, "today": today,
            "valuationCurrency": valuationCurrency, "limit": String(limit)]
        let pageCache = bootstrapPageCache(limit: limit)
        let categoriesCache = overviewCache
        let restored = try await workspace.withCurrentSnapshot { revision, _ -> CachedStartupPresentation? in
            guard let page = pageCache.loadPage(revisionID: revision.id, query: query) else { return nil }
            try Self.validateBootstrapPage(page, start: start, end: end, limit: limit)
            var categories = categoriesCache.loadOverview(revisionID: revision.id,
                query: Self.overviewQuery(start: start, end: end, valuationCurrency: valuationCurrency))
            if let cached = categories {
                do { try Self.validateOverviewCategories(cached, start: start, end: end) }
                catch { categories = nil } // Rebuild a damaged secondary projection after first paint.
            }
            return CachedStartupPresentation(revisionID: revision.id, page: page, categories: categories)
        }
        try Task.checkCancellation()
        guard let restored else { return nil }
        let current = try await workspace.currentRevision()
        try Task.checkCancellation()
        guard current?.id == restored.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        presentedRevisionID = restored.revisionID
        rememberPlugins(of: restored.page, revisionID: restored.revisionID)
        return restored
    }

    private static func validateBootstrapPage(_ result: LocalBootstrapPage,
        start: String, end: String, limit: Int) throws {
        guard result.bootstrap.start == start, result.bootstrap.end == end,
              result.bootstrap.sensitiveUnlocked, result.transactionPage.sensitiveUnlocked,
              result.bootstrap.transactions.isEmpty,
              result.transactionPage.transactions.count <= limit,
              result.transactionPage.revision.isEmpty == false,
              result.transactionPage.nextCursor.map({ !$0.isEmpty && $0.utf8.count <= 1_024 }) ?? true,
              result.transactionPage.nextCursor == nil || !result.transactionPage.transactions.isEmpty,
              result.transactionPage.transactions.allSatisfy({ row in
                  LedgerWidgetLink.isValidDay(row.date) && row.date >= start && row.date < end && row.editableEntry == nil
              }) else {
            throw LocalLedgerError.operationFailed(String(localized: "启动分页响应无效"))
        }
    }

    /// Return the revision that produced the presentation, including when a writer
    /// publishes a new generation while the engine is reading the pinned snapshot.
    func bootstrapSnapshot(start: String, end: String, today: String, valuationCurrency: String) async throws
        -> (revisionID: UUID, payload: LedgerBootstrap) {
        var query = range(start, end, valuationCurrency)
        query["today"] = today
        let cacheQuery = query
        let cache = BootstrapPresentationCache(ledgerID: descriptor.id, entrypoint: descriptor.entrypoint,
            directory: workspace.rootDirectory.appendingPathComponent(".bootstrap-presentation", isDirectory: true),
            legacyURL: workspace.rootDirectory.appendingPathComponent(".bootstrap-presentation.json"))
        if let restored = try await workspace.withCurrentSnapshot({ revision, _ in
            cache.load(revisionID: revision.id, query: cacheQuery)
        }) {
            presentedRevisionID = restored.revisionID
            return (restored.revisionID, restored.payload)
        }
        let (revisionID, data) = try await readSnapshot("/api/ledger/bootstrap", query: query)
        let payload = try data.decode(LedgerBootstrap.self)
        presentedRevisionID = revisionID
        if payload.sensitiveUnlocked, let cachedData = try? data.resultData() {
            cache.save(cachedData, revisionID: revisionID, query: query)
        }
        return (revisionID, payload)
    }
    func homeReport(start: String, end: String, valuationCurrency: String) async throws -> LedgerHomeReport {
        try await read("/api/ledger/home-report", query: range(start, end, valuationCurrency))
    }
    /// Additive native page API. Callers must keep cursor and query together and
    /// restart after a revision conflict; it is not an all-history response.
    func transactionPage(start: String = "0001-01-01", end: String = "9999-12-31",
                         query: String = "", cursor: String? = nil, limit: Int = 100,
                         account: String? = nil, tag: String? = nil, kind: String? = nil) async throws -> LedgerTransactionPage {
        guard (1...500).contains(limit) else { throw LocalLedgerError.invalidConfiguration(String(localized: "分页数量必须为 1 到 500")) }
        var parameters = ["start": start, "end": end, "q": query, "limit": String(limit)]
        parameters["cursor"] = cursor
        parameters["account"] = account
        parameters["tag"] = tag
        parameters["kind"] = kind
        let (revision, response) = try await readSnapshot("/api/ledger/transactions/page", query: parameters)
        let page = try response.decodeTransactionPage()
        presentedRevisionID = revision
        return page
    }

    /// `/api/ledger/budget` of the current generation, a read that never
    /// advances the presentation revision.
    func budgetResponse(_ query: [String: String]) async throws -> LocalLedgerResponse {
        try await readSnapshot("/api/ledger/budget", query: query).1
    }

    /// `/api/ledger/cash-flow`, a read like `budgetResponse`.
    func cashFlowResponse(_ query: [String: String]) async throws -> LocalLedgerResponse {
        try await readSnapshot("/api/ledger/cash-flow", query: query).1
    }

    /// The newest transactions of a range, of one account when it is given,
    /// for a preview.
    func previewTransactions(account: String?, start: String, end: String, limit: Int) async throws -> [LedgerTransaction] {
        var query = ["start": start, "end": end, "q": "", "limit": String(limit)]
        query["account"] = account
        return try await readSnapshot("/api/ledger/transactions/page", query: query).1.decodeTransactionPage().transactions
    }

    /// Raw date-range candidates; filtering belongs exclusively to the Swift reducer.
    /// This read never advances the presentation revision that authorizes writes.
    func candidatePage(start: String, end: String, cursor: String? = nil, prefilter: LocalSearchPrefilter? = nil,
                       limit: Int = 500, expectedRevisionID: UUID) async throws -> LedgerTransactionPage {
        try await nativeCandidatePage(dialect: "native-candidates-v1", prefilter: prefilter, start: start, end: end,
            cursor: cursor, limit: limit, expectedRevisionID: expectedRevisionID)
    }

    /// Only candidates with a tag, or with `tag`: a ledger is mostly rows
    /// without one, which the event totals would read for nothing.
    func taggedCandidatePage(tag: String? = nil, start: String, end: String, cursor: String? = nil, limit: Int = 500,
                             expectedRevisionID: UUID) async throws -> LedgerTransactionPage {
        try await nativeCandidatePage(dialect: "native-tagged-candidates-v1", tag: tag, start: start, end: end,
            cursor: cursor, limit: limit, expectedRevisionID: expectedRevisionID)
    }

    /// Global-search evidence includes every metadata key/value. Matching and
    /// date+ID result ordering still belong to LedgerGlobalSearch, not this page.
    func searchCandidatePage(start: String = "0001-01-01", end: String = "9999-12-31",
                             prefilter: LocalSearchPrefilter? = nil, cursor: String? = nil, limit: Int = 500,
                             expectedRevisionID: UUID) async throws -> LedgerTransactionPage {
        try await nativeCandidatePage(dialect: "native-search-candidates-v1", prefilter: prefilter, start: start, end: end,
            cursor: cursor, limit: limit, expectedRevisionID: expectedRevisionID)
    }

    /// Exact pending classifier evidence without rich editor drafts. The other
    /// candidate dialects deliberately do not carry this source-entry evidence.
    func pendingCandidatePage(start: String, end: String, cursor: String? = nil, limit: Int = 500,
                              expectedRevisionID: UUID) async throws -> LedgerTransactionPage {
        let page = try await nativeCandidatePage(dialect: "native-pending-candidates-v1", start: start, end: end,
            cursor: cursor, limit: limit, expectedRevisionID: expectedRevisionID)
        guard page.transactions.allSatisfy({ $0.pendingReviewFlag != nil && $0.editableEntry == nil }) else {
            throw LocalLedgerError.operationFailed(String(localized: "待整理分页缺少审核依据"))
        }
        return page
    }

    private func nativeCandidatePage(dialect: String, tag: String? = nil, prefilter: LocalSearchPrefilter? = nil,
                                     start: String, end: String, cursor: String?, limit: Int,
                                     expectedRevisionID: UUID) async throws -> LedgerTransactionPage {
        guard (1...500).contains(limit),
              cursor.map({ !$0.isEmpty && $0.utf8.count <= 1_024 }) ?? true else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "候选分页参数无效"))
        }
        var query = ["dialect": dialect, "start": start, "end": end, "limit": String(limit)]
        query["cursor"] = cursor
        query["tag"] = tag
        query["prefilter"] = try prefilter?.wireValue()
        try Task.checkCancellation()
        let (_, response) = try await readSnapshot("/api/ledger/transactions/page", query: query,
                                                  expectedRevisionID: expectedRevisionID, continuing: cursor != nil)
        try Task.checkCancellation()
        let page = try response.decodeTransactionPage(maximumBytes: 1 << 20)
        guard page.sensitiveUnlocked else {
            throw LedgerAPIError.server(status: 423, message: String(localized: "账本敏感数据已锁定"))
        }
        guard !page.revision.isEmpty, page.transactions.count <= limit,
              page.nextCursor.map({ !$0.isEmpty && $0.utf8.count <= 1_024 && $0 != cursor }) ?? true else {
            throw LocalLedgerError.operationFailed(String(localized: "候选分页响应无效"))
        }
        // Pinning keeps the generation readable, not current: a writer can commit
        // while the engine is suspended, including on the very last page.
        try Task.checkCancellation()
        let isCurrent = try await workspace.isCurrentRevision(expectedRevisionID)
        try Task.checkCancellation()
        guard isCurrent else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return page
    }

    func scanTransactions(start: String, end: String, filter: LedgerTransactionFilter,
                          expectedRevisionID: UUID, limits: LocalTransactionScan.Limits = .init()) async throws
        -> LocalTransactionScan.Result {
        try await scanTransactions(start: start, end: end, filter: filter, expectedRevisionID: expectedRevisionID,
                                   limits: limits, prefilter: nil)
    }

    /// With a prefilter, the result's range facts cover only the rows read.
    private func scanTransactions(start: String, end: String, filter: LedgerTransactionFilter,
                                  expectedRevisionID: UUID, limits: LocalTransactionScan.Limits,
                                  prefilter: LocalSearchPrefilter?) async throws -> LocalTransactionScan.Result {
        var scan: LocalTransactionScan?
        var cursor: String?
        while true {
            try Task.checkCancellation()
            let page = try await candidatePage(start: start, end: end, cursor: cursor, prefilter: prefilter,
                                               expectedRevisionID: expectedRevisionID)
            try Task.checkCancellation()
            if scan == nil {
                scan = try LocalTransactionScan(expectedRevision: page.revision, filter: filter, limits: limits)
            }
            if let result = try scan?.consume(page, requestedCursor: cursor) {
                try Task.checkCancellation()
                let current = try await workspace.currentRevision()
                try Task.checkCancellation()
                guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                // Session/request guards still own publication after this async return.
                return result
            }
            // Empty/nonmatching pages are not EOF; follow the raw continuation.
            cursor = scan?.nextCursor
        }
    }

    /// What `scanTransactions` returns without its rows. The engine adds up
    /// everything but the text query, whose matches are still decided here from
    /// the rows that could contain it. Any answer the engine cannot vouch for
    /// is counted again by the scan, which also reports the error if there is one.
    func transactionSummary(start: String, end: String, filter: LedgerTransactionFilter,
                            expectedRevisionID: UUID) async throws -> LocalTransactionScan.Result {
        let limits = LocalTransactionScan.Limits(maxVisibleCount: 0)
        let hasQuery = filter.query.contains { !$0.isWhitespace }
        // With a query, only the range's own facts: row count, accounts and tags.
        guard let totals = try await transactionTotals(start: start, end: end, filter: hasQuery ? .init() : filter,
                                                       expectedRevisionID: expectedRevisionID) else {
            return try await scanTransactions(start: start, end: end, filter: filter,
                                              expectedRevisionID: expectedRevisionID, limits: limits)
        }
        guard hasQuery else { return totals }
        let matches = try await scanTransactions(start: start, end: end, filter: filter, expectedRevisionID: expectedRevisionID,
                                                 limits: limits, prefilter: .init(listQuery: filter.query))
        return LocalTransactionScan.Result(revision: matches.revision, fullRangeCount: totals.fullRangeCount,
            matchedCount: matches.matchedCount, visibleTransactions: [], visibleAccountedBytes: 0,
            stateAccountedBytes: matches.stateAccountedBytes, availableAccounts: totals.availableAccounts,
            availableTags: totals.availableTags, days: matches.days, kindCounts: matches.kindCounts,
            categories: matches.categories)
    }

    private func transactionTotals(start: String, end: String, filter: LedgerTransactionFilter,
                                   expectedRevisionID: UUID) async throws -> LocalTransactionScan.Result? {
        guard filter.tags.count <= 100 else { return nil }
        var query = ["start": start, "end": end, "kind": filter.kind.rawValue]
        query["account"] = filter.account
        if !filter.tags.isEmpty {
            query["tags"] = String(decoding: try JSONEncoder().encode(filter.tags.sorted()), as: UTF8.self)
        }
        return try await engineTotals("/api/ledger/transactions/totals", query: query, expectedRevisionID: expectedRevisionID) {
            try $0.decode(LocalTransactionTotals.self).result(filter: filter)
        }
    }

    /// nil when the engine declines, fails or answers with something the scan
    /// would read differently; the caller then scans.
    private func engineTotals<Value: Sendable>(_ path: String, query: [String: String], expectedRevisionID: UUID,
        read: (LocalLedgerResponse) throws -> Value?) async throws -> Value? {
        try Task.checkCancellation()
        let value: Value?
        do {
            let (_, response) = try await readSnapshot(path, query: query, expectedRevisionID: expectedRevisionID)
            value = try read(response)
        } catch {
            try Task.checkCancellation()
            return nil
        }
        try Task.checkCancellation()
        guard try await workspace.isCurrentRevision(expectedRevisionID) else {
            throw LocalLedgerWorkspace.WorkspaceError.staleRevision
        }
        return value
    }

    /// Complete selection facts from unfiltered candidates, not the UI window.
    /// Does not advance mutable write-presentation authority or retain rows.
    func selectionFacts(start: String, end: String, filter: LedgerTransactionFilter,
                        selectedIDs: Set<String>, blockedIDs: Set<String>, expectedRevisionID: UUID) async throws
        -> LocalTransactionSelectionScan.Result {
        try await scanSelectionFacts(start: start, end: end, expectedRevisionID: expectedRevisionID) { revision in
            try LocalTransactionSelectionScan(revision: revision, filter: filter,
                selectedIDs: selectedIDs, blockedIDs: blockedIDs)
        }
    }

    func selectionFacts(start: String, end: String, filter: LedgerTransactionFilter,
                        selection: LocalTransactionSelection, blockedIDs: Set<String>, expectedRevisionID: UUID) async throws
        -> LocalTransactionSelectionScan.Result {
        guard selection.revisionID == expectedRevisionID, selection.start == start, selection.end == end else {
            throw LocalLedgerWorkspace.WorkspaceError.staleRevision
        }
        return try await scanSelectionFacts(start: start, end: end, expectedRevisionID: expectedRevisionID) { revision in
            try LocalTransactionSelectionScan(revision: revision, filter: filter,
                selection: selection, blockedIDs: blockedIDs)
        }
    }

    private func scanSelectionFacts(start: String, end: String, expectedRevisionID: UUID,
        makeScan: (String) throws -> LocalTransactionSelectionScan) async throws -> LocalTransactionSelectionScan.Result {
        var scan: LocalTransactionSelectionScan?
        var cursor: String?
        while true {
            try Task.checkCancellation()
            let page = try await candidatePage(start: start, end: end, cursor: cursor,
                expectedRevisionID: expectedRevisionID)
            try Task.checkCancellation()
            if scan == nil {
                scan = try makeScan(page.revision)
            }
            if let result = try scan?.consume(page, requestedCursor: cursor) {
                let current = try await workspace.currentRevision()
                try Task.checkCancellation()
                guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                return result
            }
            cursor = page.nextCursor
        }
    }

    func pendingWindow(start: String, end: String, filter: LedgerPendingFilter, offset: Int,
                       declaredAccounts: [String], nativeRevision: String? = nil,
                       expectedRevisionID: UUID) async throws -> LocalPendingScan.Result {
        var scan: LocalPendingScan?
        var cursor: String?
        while true {
            try Task.checkCancellation()
            let page = try await pendingCandidatePage(start: start, end: end, cursor: cursor, expectedRevisionID: expectedRevisionID)
            try Task.checkCancellation()
            if scan == nil {
                if let nativeRevision, nativeRevision != page.revision { throw LocalLedgerError.staleTransactionCursor }
                scan = try LocalPendingScan(revision: page.revision, filter: filter, offset: offset, declaredAccounts: declaredAccounts)
            }
            if let result = try scan?.consume(page, requestedCursor: cursor) {
                let current = try await workspace.currentRevision()
                try Task.checkCancellation()
                guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                return result
            }
            cursor = page.nextCursor
        }
    }

    /// Read again only when the ledger changes: the result of a version is kept
    /// on disk, so a reopened app shows its events without loading the model.
    func eventTagSummaries(start: String, end: String, expectedRevisionID: UUID) async throws -> [EventTagSummary] {
        // Bump "v" when the summary or its meaning changes.
        let query = ["start": start, "end": end, "v": "1"], cache = derivedCache("event-tags")
        if let kept = cache.loadValue([EventTagSummary].self, revisionID: expectedRevisionID, query: query),
           try await workspace.currentRevision()?.id == expectedRevisionID { return kept }
        let counted = try await engineTotals("/api/ledger/transactions/event-tags", query: ["start": start, "end": end],
                                             expectedRevisionID: expectedRevisionID) {
            try $0.decode(LocalEventTagTotals.self).summaries()
        }
        let result: [EventTagSummary]
        if let counted {
            result = counted
        } else {
            result = try await scanEventTagSummaries(start: start, end: end, expectedRevisionID: expectedRevisionID)
        }
        if let data = try? JSONEncoder().encode(result) { cache.save(data, revisionID: expectedRevisionID, query: query) }
        return result
    }

    private func derivedCache(_ name: String) -> BootstrapPresentationCache {
        BootstrapPresentationCache(ledgerID: descriptor.id, entrypoint: descriptor.entrypoint,
            directory: workspace.rootDirectory.appendingPathComponent(".\(name)-presentation", isDirectory: true), legacyURL: nil)
    }

    func scanEventTagSummaries(start: String, end: String, expectedRevisionID: UUID) async throws -> [EventTagSummary] {
        var scan: LocalEventTagSummaryScan?
        var cursor: String?
        while true {
            try Task.checkCancellation()
            let page = try await taggedCandidatePage(start: start, end: end, cursor: cursor, expectedRevisionID: expectedRevisionID)
            try Task.checkCancellation()
            if scan == nil { scan = try LocalEventTagSummaryScan(revision: page.revision) }
            if let result = try scan?.consume(page, requestedCursor: cursor) {
                let current = try await workspace.currentRevision()
                try Task.checkCancellation()
                guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                return result
            }
            cursor = page.nextCursor
        }
    }

    /// Going back and forth between events reads each once per version.
    func eventTagReport(tag: String, start: String, end: String, accountLabels: [String: String],
                        expectedRevisionID: UUID) async throws -> LocalEventTagReportScan.Result {
        let key = EventReportKey(tag: tag, start: start, end: end, accountLabels: accountLabels, revisionID: expectedRevisionID)
        if let kept = eventReports.first(where: { $0.key == key })?.result,
           try await workspace.currentRevision()?.id == expectedRevisionID { return kept }
        let result = try await scanEventTagReport(tag: tag, start: start, end: end, accountLabels: accountLabels,
                                                  expectedRevisionID: expectedRevisionID)
        eventReports.removeAll { $0.key.revisionID != expectedRevisionID || $0.key == key }
        eventReports.append((key, result))
        if eventReports.count > 12 { eventReports.removeFirst() }
        return result
    }

    private struct EventReportKey: Equatable {
        let tag: String, start: String, end: String
        let accountLabels: [String: String]
        let revisionID: UUID
    }

    private func scanEventTagReport(tag: String, start: String, end: String, accountLabels: [String: String],
                                    expectedRevisionID: UUID) async throws -> LocalEventTagReportScan.Result {
        var scan: LocalEventTagReportScan?
        var cursor: String?
        while true {
            try Task.checkCancellation()
            let page = try await taggedCandidatePage(tag: tag, start: start, end: end, cursor: cursor, expectedRevisionID: expectedRevisionID)
            try Task.checkCancellation()
            if scan == nil {
                scan = try LocalEventTagReportScan(revision: page.revision, tag: tag, accountLabels: accountLabels)
            }
            if let result = try scan?.consume(page, requestedCursor: cursor) {
                let current = try await workspace.currentRevision()
                try Task.checkCancellation()
                guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                return result
            }
            cursor = page.nextCursor
        }
    }

    /// Pinned additive account page. Complete balances/counts do not make the
    /// rows complete; callers must keep chart aggregation independent of windows.
    func accountPage(account: String, currency: String, start: String, end: String,
                     cursor: String? = nil, limit: Int = 100, order: LedgerAccountPageOrder = .asc,
                     expectedRevisionID: UUID) async throws -> LedgerAccountPage {
        guard !account.isEmpty, !currency.isEmpty, (1...500).contains(limit),
              cursor.map({ !$0.isEmpty && $0.utf8.count <= 1_024 }) ?? true else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "账户分页参数无效"))
        }
        var query = ["account": account, "currency": currency, "start": start, "end": end, "limit": String(limit)]
        query["cursor"] = cursor
        if order == .desc { query["order"] = order.rawValue }
        try Task.checkCancellation()
        let (_, response) = try await readSnapshot("/api/ledger/accounts/detail/page", query: query,
            expectedRevisionID: expectedRevisionID, continuing: cursor != nil)
        try Task.checkCancellation()
        let page = try response.decodeAccountPage()
        guard page.sensitiveUnlocked else { throw LedgerAPIError.server(status: 423, message: String(localized: "账本敏感数据已锁定")) }
        let detail = page.detail
        guard !page.revision.isEmpty, detail.account == account, detail.currency == currency,
              detail.start ?? "" == start, detail.end ?? "" == end,
              detail.rows.count <= limit, page.rowCount >= detail.rows.count,
              let opening = detail.openingBalance, let closing = detail.closingBalance, let change = detail.periodChange,
              page.nextCursor.map({ !$0.isEmpty && $0.utf8.count <= 1_024 && $0 != cursor }) ?? true,
              page.nextCursor == nil || (!detail.rows.isEmpty && page.rowCount > detail.rows.count) else {
            throw LocalLedgerError.operationFailed(String(localized: "账户分页响应无效"))
        }
        if cursor == nil {
            guard (page.nextCursor != nil) == (page.rowCount > detail.rows.count),
                  page.rowCount == 0 || !detail.rows.isEmpty else {
                throw LocalLedgerError.operationFailed(String(localized: "账户首页流水不完整"))
            }
            if let first = detail.rows.first {
                if order == .asc {
                    let (balance, overflow) = opening.addingReportingOverflow(first.change)
                    guard !overflow, balance == first.balance else { throw LocalLedgerError.operationFailed(String(localized: "账户期初流水余额不一致")) }
                } else if first.balance != closing { throw LocalLedgerError.operationFailed(String(localized: "账户期末流水余额不一致")) }
            }
        }
        if page.nextCursor == nil, let last = detail.rows.last {
            if order == .asc {
                guard last.balance == closing else { throw LocalLedgerError.operationFailed(String(localized: "账户期末流水余额不一致")) }
            } else {
                let (balance, overflow) = last.balance.subtractingReportingOverflow(last.change)
                guard !overflow, balance == opening else { throw LocalLedgerError.operationFailed(String(localized: "账户期初流水余额不一致")) }
            }
        }
        if page.rowCount == 0 {
            guard opening == closing, detail.rows.isEmpty, page.nextCursor == nil else {
                throw LocalLedgerError.operationFailed(String(localized: "空账户期间余额不一致"))
            }
        }
        let (calculated, overflow) = closing.subtractingReportingOverflow(opening)
        guard !overflow, calculated == change else { throw LocalLedgerError.operationFailed(String(localized: "账户期间余额不一致")) }
        var previous: LedgerAccountDetailRow?
        var ids: Set<String> = []
        for row in detail.rows {
            guard row.date == row.transaction.date, row.payee == row.transaction.payee,
                  row.narration == row.transaction.narration, ids.insert(row.id).inserted,
                  start.isEmpty || (row.date >= start && row.date < end),
                  previous.map({ order == .asc ? $0.date <= row.date : $0.date >= row.date }) ?? true else {
                throw LocalLedgerError.operationFailed(String(localized: "账户分页流水不一致"))
            }
            if let previous {
                let (balance, overflow) = order == .asc
                    ? previous.balance.addingReportingOverflow(row.change)
                    : previous.balance.subtractingReportingOverflow(previous.change)
                guard !overflow, balance == row.balance else { throw LocalLedgerError.operationFailed(String(localized: "账户流水余额不一致")) }
            }
            previous = row
        }
        try Task.checkCancellation()
        let isCurrent = try await workspace.isCurrentRevision(expectedRevisionID)
        try Task.checkCancellation()
        guard isCurrent else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return page
    }

    func accountTrend(account: String, currency: String, range: LedgerDateRange,
                      expectedRevisionID: UUID) async throws -> LocalAccountTrendScan.Result {
        var scan: LocalAccountTrendScan?
        var cursor: String?
        let end = range.queryEndExclusive
        while true {
            try Task.checkCancellation()
            let page = try await accountPage(account: account, currency: currency, start: range.start, end: end,
                cursor: cursor, limit: 500, expectedRevisionID: expectedRevisionID)
            try Task.checkCancellation()
            if scan == nil {
                scan = try LocalAccountTrendScan(range: range, account: account, currency: currency, revision: page.revision)
            }
            if let result = try scan?.consume(page, requestedCursor: cursor) {
                let current = try await workspace.currentRevision()
                try Task.checkCancellation()
                guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                return result
            }
            cursor = page.nextCursor
        }
    }

    /// Complete full-history scan, retaining only a bounded globally sorted window.
    /// Continuations must be bound by the session to the same query/account context.
    func globalSearchWindow(query: String, accounts: [LedgerAccount], scope: LedgerGlobalSearchScope,
                            filters: LedgerGlobalSearchFilters, after: LocalGlobalSearchScan.Anchor? = nil,
                            nativeRevision: String? = nil, expectedRevisionID: UUID,
                            limits: LocalGlobalSearchScan.Limits = .init()) async throws -> LocalGlobalSearchScan.Result {
        let prefilter = LocalSearchPrefilter(query: query, accounts: accounts, scope: scope, filters: filters)
        var scan: LocalGlobalSearchScan?
        var cursor: String?
        while true {
            try Task.checkCancellation()
            let page = try await searchCandidatePage(prefilter: prefilter, cursor: cursor, expectedRevisionID: expectedRevisionID)
            try Task.checkCancellation()
            if scan == nil {
                if let nativeRevision, nativeRevision != page.revision {
                    throw LocalGlobalSearchScan.ScanError.revisionMismatch
                }
                scan = try LocalGlobalSearchScan(revision: page.revision, query: query, accounts: accounts,
                    scope: scope, filters: filters, after: after, limits: limits)
            }
            if let result = try scan?.consume(page, requestedCursor: cursor) {
                let current = try await workspace.currentRevision()
                try Task.checkCancellation()
                guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                return result
            }
            cursor = page.nextCursor
        }
    }

    /// The native model revision is opaque; the workspace UUID is the bootstrap
    /// pairing boundary. Check it inside the pinned snapshot, not in a prior read.
    func overviewCategories(start: String, end: String, expectedRevisionID: UUID,
                            valuationCurrency: String? = nil) async throws -> LedgerOverviewCategories {
        let cache = overviewCache
        let query = Self.overviewQuery(start: start, end: end, valuationCurrency: valuationCurrency)
        let (_, response) = try await readSnapshot("/api/ledger/overview/categories",
            query: query, expectedRevisionID: expectedRevisionID)
        let result = try response.decode(LedgerOverviewCategories.self)
        try Self.validateOverviewCategories(result, start: start, end: end)
        // A pinned caller may legitimately finish after a writer publishes. Keep
        // that response for the caller, but never cache it as the current view.
        let current = try? await workspace.currentRevision()
        if !Task.isCancelled, current?.id == expectedRevisionID,
           let data = try? response.resultData() {
            cache.save(data, revisionID: expectedRevisionID, query: query)
        }
        return result
    }

    /// Category totals are valued in the bootstrap's valuation currency, so the
    /// currency is part of the request and of the cache key. Keys without it
    /// belong to engines that summed raw minor units and are never read again.
    static func overviewQuery(start: String, end: String, valuationCurrency: String?) -> [String: String] {
        var query = ["start": start, "end": end]
        if let valuationCurrency, !valuationCurrency.isEmpty { query["valuationCurrency"] = valuationCurrency }
        return query
    }

    func cachedOverviewCategories(start: String, end: String, expectedRevisionID: UUID,
                                  valuationCurrency: String? = nil) async throws -> LedgerOverviewCategories? {
        let cache = overviewCache
        let query = Self.overviewQuery(start: start, end: end, valuationCurrency: valuationCurrency)
        let result = try await workspace.withCurrentSnapshot { revision, _ in
            revision.id == expectedRevisionID
                ? cache.loadOverview(revisionID: revision.id, query: query) : nil
        }
        try Task.checkCancellation()
        guard let result else { return nil }
        try Self.validateOverviewCategories(result, start: start, end: end)
        let current = try await workspace.currentRevision()
        try Task.checkCancellation()
        guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return result
    }

    private var overviewCache: BootstrapPresentationCache {
        BootstrapPresentationCache(ledgerID: descriptor.id, entrypoint: descriptor.entrypoint,
            directory: workspace.rootDirectory.appendingPathComponent(".overview-categories-presentation", isDirectory: true),
            legacyURL: workspace.rootDirectory.appendingPathComponent(".overview-categories-presentation.json"))
    }

    private static func validateOverviewCategories(_ result: LedgerOverviewCategories,
                                                   start: String, end: String) throws {
        guard result.sensitiveUnlocked else {
            throw LedgerAPIError.server(status: 423, message: String(localized: "账本敏感数据已锁定"))
        }
        guard result.start == start, result.end == end, !result.revision.isEmpty,
              result.categories.count <= 4, result.positiveTotalMinorUnits >= 0,
              result.categories.isEmpty == (result.positiveTotalMinorUnits == 0),
              Set(result.categories.map(\.label)).count == result.categories.count,
              result.categories.allSatisfy({ $0.totalMinorUnits > 0
                  && $0.totalMinorUnits <= result.positiveTotalMinorUnits
                  && $0.positiveTransactionCount > 0 }) else {
            throw LocalLedgerError.operationFailed(String(localized: "概览汇总响应无效"))
        }
    }

    func transactionDetail(source: TransactionSource) async throws -> LedgerTransaction {
        try await read("/api/ledger/transactions/detail", query: ["file": source.file, "line": String(source.line), "hash": source.hash ?? ""])
    }

    /// Bare detail transport has no sensitiveUnlocked flag: authentication belongs
    /// to the owning session, which must discard results on lock/workspace changes.
    /// Unlike presentation reads, this pinned read never authorizes later writes.
    func transactionDetail(source: TransactionSource, expectedRevisionID: UUID) async throws -> LedgerTransaction {
        try Task.checkCancellation()
        guard !source.file.isEmpty, !source.file.hasPrefix("/"),
              !source.file.contains("\\"), !source.file.contains("\0"),
              source.line >= 0, let hash = source.hash, !hash.isEmpty else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "交易来源无效"))
        }
        var depth = 0
        for component in source.file.split(separator: "/") where component != "." {
            depth += component == ".." ? -1 : 1
            guard depth >= 0 else { throw LocalLedgerError.invalidConfiguration(String(localized: "交易来源无效")) }
        }
        let (_, response) = try await readSnapshot("/api/ledger/transactions/detail",
            query: ["file": source.file, "line": String(source.line), "hash": hash],
            expectedRevisionID: expectedRevisionID)
        try Task.checkCancellation()
        let detail = try response.decode(LedgerTransaction.self)
        guard detail.source == source else { throw LocalLedgerError.staleTransactionCursor }
        let current = try await workspace.currentRevision()
        try Task.checkCancellation()
        guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return detail
    }

    /// Additive reader only, not production UI wiring. The provider checks freshness
    /// after each new page read; it is NOT called when serving cached rows. The owner
    /// must explicitly invalidate the window on revision, workspace or lock changes
    /// and discard already returned windows. Authentication belongs to that session.
    /// `tag` leaves out rows without it before they are read; the filter still decides.
    func makeTransactionWindow(start: String, end: String, tag: String? = nil, filter: LedgerTransactionFilter = .init(),
                               expectedRevisionID: UUID, limits: LocalTransactionWindow.Limits = .init(),
                               checkpoint: LocalTransactionWindow.Checkpoint? = nil) async throws -> LocalTransactionWindow {
        try Task.checkCancellation()
        let current = try await workspace.currentRevision()
        try Task.checkCancellation()
        guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        let workspaceID = descriptor.id
        let scope = [workspaceID.uuidString, expectedRevisionID.uuidString, start, end, tag ?? ""].joined(separator: "|")
        return try LocalTransactionWindow(workspaceID: workspaceID, scope: scope, filter: filter, limits: limits,
                                          checkpoint: checkpoint) { request in
            guard request.workspaceID == workspaceID else {
                throw LocalTransactionWindow.WindowError.invalidConfiguration
            }
            let page = if let tag {
                try await self.taggedCandidatePage(tag: tag, start: start, end: end, cursor: request.cursor,
                                                   limit: request.limit, expectedRevisionID: expectedRevisionID)
            } else {
                try await self.candidatePage(start: start, end: end, cursor: request.cursor,
                                             limit: request.limit, expectedRevisionID: expectedRevisionID)
            }
            try Task.checkCancellation()
            if let expected = request.expectedRevision, page.revision != expected {
                throw LocalTransactionWindow.WindowError.revisionMismatch
            }
            return page
        }
    }

    func classificationHistoryPage(cursor: String?) async throws -> LedgerTransactionPage {
        var query = ["limit": "500"]
        query["cursor"] = cursor
        let (_, response) = try await readSnapshot("/api/ledger/transactions/history-page", query: query)
        return try response.decodeTransactionPage()
    }

    func globalTransactions() async throws -> LedgerGlobalTransactions {
        try await read("/api/ledger/transactions", query: ["start": "0001-01-01", "end": "9999-12-31"])
    }
    /// Explicit legacy all-history read for callers not yet migrated. Pin both
    /// sides of the read and never advance write authority from a delayed result.
    func globalTransactions(expectedRevisionID: UUID) async throws -> LedgerGlobalTransactions {
        try Task.checkCancellation()
        let (_, response) = try await readSnapshot("/api/ledger/transactions",
            query: ["start": "0001-01-01", "end": "9999-12-31"], expectedRevisionID: expectedRevisionID)
        try Task.checkCancellation()
        let payload = try response.decode(LedgerGlobalTransactions.self)
        guard payload.sensitiveUnlocked else { throw LedgerAPIError.server(status: 423, message: String(localized: "账本敏感数据已锁定")) }
        let current = try await workspace.currentRevision()
        try Task.checkCancellation()
        guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return payload
    }
    func importDocuments() async throws -> [LedgerImportDocument] {
        let result: LedgerImportDocumentsResponse = try await read("/api/ledger/imports/documents")
        return result.documents
    }
    func importProviders() async throws -> [LedgerImportProviderInfo] {
        struct Response: Decodable { let providers: [LedgerImportProviderInfo] }
        let result: Response = try await read("/api/ledger/imports/providers")
        return result.providers
    }
    func previewImport(file: LedgerImportSelectedFile, provider: String?, alipayFundRounding: Bool,
                       archivePassword: String) async throws -> LedgerImportPreview {
        try await previewImport(file: file, provider: provider, alipayFundRounding: alipayFundRounding,
                                archivePassword: archivePassword, columns: nil)
    }
    /// `columns` are the ones the person confirmed for a table seen for the
    /// first time; committing the import remembers them.
    func previewImport(file: LedgerImportSelectedFile, provider: String?, alipayFundRounding: Bool,
                       archivePassword: String, columns: LedgerImportTableColumns?) async throws -> LedgerImportPreview {
        var body: [String: BQLCell] = ["provider": .string(provider ?? ""),
            "alipayFundRounding": .bool(alipayFundRounding), "archivePassword": .string(archivePassword)]
        if let columns { body["columns"] = try json(columns) }
        let (revision, data) = try await readSnapshot("/api/ledger/imports/preview", method: "POST", body: .object(body),
            importFile: .init(name: file.name, data: file.data))
        let result = try data.decode(LedgerImportPreview.self)
        presentedRevisionID = revision
        importRevisionIDs[result.importID] = revision
        importPreviewDates[result.importID] = Date()
        persistImportAuthorizations()
        return result
    }
    func importTableChoice(file: LedgerImportSelectedFile,
                           columns: LedgerImportTableColumns?) async throws -> LedgerImportTableChoice {
        let body: [String: BQLCell] = try columns.map { ["columns": try json($0)] } ?? [:]
        let (_, data) = try await readSnapshot("/api/ledger/imports/columns", method: "POST", body: .object(body),
            importFile: .init(name: file.name, data: file.data))
        return try data.decode(LedgerImportTableChoice.self)
    }
    func postDateBackfill() async throws -> LedgerPostDateBackfill {
        let (revision, data) = try await readSnapshot("/api/ledger/imports/post-date-backfill", method: "POST",
            body: .object([:]))
        let result = try data.decode(LedgerPostDateBackfill.self)
        presentedRevisionID = revision
        postDateBackfillRevisionID = revision
        return result
    }
    /// Stages the selected fills for the change preview, like a bill import.
    func preparePostDateBackfill(fillIDs: [String]) async throws -> PreparedBookkeepingChange {
        try await ensureWritable()
        guard let expected = postDateBackfillRevisionID else { throw LocalLedgerError.previewRequired }
        return try await prepare(draftRevision: UUID(), expected: expected, operations: [
            ("/api/ledger/imports/post-date-backfill/apply", .object(["fillIds": .array(fillIDs.map { .string($0) })])),
        ])
    }
    func applyPostDateBackfill(fillIDs: [String]) async throws -> LedgerPostDateBackfillApplyResult {
        try await ensureWritable()
        guard let expected = postDateBackfillRevisionID else { throw LocalLedgerError.previewRequired }
        let result: LedgerPostDateBackfillApplyResult = try await mutate("/api/ledger/imports/post-date-backfill/apply",
            method: "POST", body: .object(["fillIds": .array(fillIDs.map { .string($0) })]), expected: expected)
        postDateBackfillRevisionID = nil
        return result
    }
    func commitImport(request: LedgerImportCommitRequest) async throws -> LedgerImportCommitResult {
        try await ensureWritable()
        guard let expected = importRevisionIDs[request.importID] else { throw LocalLedgerError.previewRequired }
        guard let created = importPreviewDates[request.importID],
              Date().timeIntervalSince(created) < LocalLedgerWorkspace.importPreviewRetention else {
            importRevisionIDs.removeValue(forKey: request.importID)
            importPreviewDates.removeValue(forKey: request.importID)
            persistImportAuthorizations()
            throw LocalLedgerError.previewRequired
        }
        let result: LedgerImportCommitResult = try await mutate("/api/ledger/imports/commit", method: "POST",
            body: json(request), expected: expected, consumingImportID: request.importID)
        importRevisionIDs.removeValue(forKey: request.importID)
        importPreviewDates.removeValue(forKey: request.importID)
        persistImportAuthorizations()
        return result
    }
    /// Complete account snapshot with independent wire/count limits. Does not
    /// advance the revision that authorizes writes; no legacy fallback on error.
    func reconciliationSnapshot(start: String, end: String, expectedRevisionID: UUID) async throws -> LocalReconciliationSnapshot {
        guard LedgerWidgetLink.isValidDay(start), LedgerWidgetLink.isValidDay(end), start < end else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "对账日期范围无效"))
        }
        try Task.checkCancellation()
        let (_, response) = try await readSnapshot("/api/ledger/reconciliation/snapshot",
            query: ["start": start, "end": end], expectedRevisionID: expectedRevisionID)
        try Task.checkCancellation()
        let result = try response.decodeReconciliationSnapshot()
        guard result.sensitiveUnlocked else { throw LedgerAPIError.server(status: 423, message: String(localized: "账本敏感数据已锁定")) }
        guard !result.revision.isEmpty, result.start == start, result.end == end,
              result.monthPrefix == String(start.prefix(7)), result.rows.count <= 10_000,
              result.rows.allSatisfy({ row in
                  (row.account.hasPrefix("Assets:") || row.account.hasPrefix("Liabilities:"))
                    && !row.currency.isEmpty && ["pending", "asserted"].contains(row.status)
                    && (row.statusError != nil)
                    && (row.snapshotStatus.map { status in
                        status.account == row.account && ["red", "green", "yellow", "grey"].contains(status.status)
                            && row.statusError == status.hasIssue
                    } ?? false)
                    && (row.lastAssertion.map { assertion in
                        assertion.account == row.account && LedgerWidgetLink.isValidDay(assertion.date)
                    } ?? true)
              }) else { throw LocalLedgerError.operationFailed(String(localized: "对账快照响应无效")) }
        let current = try await workspace.currentRevision()
        try Task.checkCancellation()
        guard current?.id == expectedRevisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return result
    }

    func reconciliation(start: String, end: String) async throws -> LedgerReconciliationResponse {
        try await read("/api/ledger/reconciliation", query: ["start": start, "end": end])
    }
    func reconcile(request: LedgerReconcileRequest) async throws -> LedgerReconciliationResult {
        try await mutate("/api/ledger/reconciliation", method: "POST", body: json(request))
    }
    /// Read-only preview of the balance `reconcile` diffs against; like the
    /// reconciliation snapshot it does not advance the revision that authorizes writes.
    func reconciliationBalance(account: String, date: String) async throws -> LedgerReconciliationBalance {
        let (_, response) = try await readSnapshot("/api/ledger/reconciliation/balance",
            query: ["account": account, "date": date])
        return try response.decode(LedgerReconciliationBalance.self)
    }
    func updateTransaction(source: TransactionSource, entry: LedgerTransactionEntry) async throws {
        let _: BQLCell = try await mutate("/api/ledger/transactions", method: "PUT",
            body: json(LedgerTransactionUpdateRequest(source: source, entry: entry)))
    }
    func deleteTransaction(source: TransactionSource, reason: String) async throws {
        let _: BQLCell = try await mutate("/api/ledger/transactions", method: "DELETE",
            body: json(LedgerTransactionDeleteRequest(source: source, reason: reason)))
    }
    func addTransactionTags(sources: [TransactionSource], tags: [String]) async throws {
        let _: BQLCell = try await mutate("/api/ledger/transactions/tags", method: "POST",
            body: json(LedgerTransactionTagsRequest(sources: sources, tags: tags)))
    }
    /// A receipt names the generation actually committed by this operation, not
    /// whichever revision a concurrent read later assigned to presentedRevisionID.
    /// It is confirmation evidence only, never authority for another write.
    struct TransactionCommitReceipt: Sendable, Equatable {
        let ledgerID: UUID
        let baseRevisionID: UUID
        let revisionID: UUID
        fileprivate init(ledgerID: UUID, baseRevisionID: UUID, revisionID: UUID) {
            self.ledgerID = ledgerID; self.baseRevisionID = baseRevisionID; self.revisionID = revisionID
        }
    }

    @discardableResult
    func updateTransaction(source: TransactionSource, entry: LedgerTransactionEntry, expectedRevisionID: UUID) async throws -> TransactionCommitReceipt {
        let committed: CommittedResult<BQLCell> = try await mutateWithRevision("/api/ledger/transactions", method: "PUT",
            body: json(LedgerTransactionUpdateRequest(source: source, entry: entry)), expected: expectedRevisionID)
        return TransactionCommitReceipt(ledgerID: descriptor.id, baseRevisionID: expectedRevisionID, revisionID: committed.revision.id)
    }
    @discardableResult
    func deleteTransaction(source: TransactionSource, reason: String, expectedRevisionID: UUID) async throws -> TransactionCommitReceipt {
        let committed: CommittedResult<BQLCell> = try await mutateWithRevision("/api/ledger/transactions", method: "DELETE",
            body: json(LedgerTransactionDeleteRequest(source: source, reason: reason)), expected: expectedRevisionID)
        return TransactionCommitReceipt(ledgerID: descriptor.id, baseRevisionID: expectedRevisionID, revisionID: committed.revision.id)
    }
    @discardableResult
    func addTransactionTags(sources: [TransactionSource], tags: [String], expectedRevisionID: UUID) async throws -> TransactionCommitReceipt {
        let committed: CommittedResult<BQLCell> = try await mutateWithRevision("/api/ledger/transactions/tags", method: "POST",
            body: json(LedgerTransactionTagsRequest(sources: sources, tags: tags)), expected: expectedRevisionID)
        return TransactionCommitReceipt(ledgerID: descriptor.id, baseRevisionID: expectedRevisionID, revisionID: committed.revision.id)
    }
    /// One transaction of a batch the wide-screen table writes as a single
    /// revision: an edit (the same PUT as a single edit) or a deletion (the
    /// same DELETE, which comments the original out).
    enum TransactionBatchOperation: Sendable {
        case update(TransactionSource, LedgerTransactionEntry)
        case delete(TransactionSource, reason: String)

        var source: TransactionSource {
            switch self {
            case let .update(source, _), let .delete(source, _): source
            }
        }
    }

    /// Applies every operation to one staging copy and publishes them as one
    /// revision after the whole staged ledger validates, so a batch either
    /// lands complete or not at all. Operations run bottom-up within a file:
    /// a deletion adds a comment line and an edit may change the block's
    /// length, which would move the rows above it in the file otherwise. The
    /// writer finds a moved block by its hash as well.
    @discardableResult
    func applyTransactionBatch(_ operations: [TransactionBatchOperation],
                               expectedRevisionID: UUID) async throws -> TransactionCommitReceipt {
        guard !operations.isEmpty else { throw LocalLedgerError.operationFailed(String(localized: "没有要写入的修改")) }
        let ordered = operations.sorted { lhs, rhs in
            if lhs.source.file != rhs.source.file { return lhs.source.file < rhs.source.file }
            return lhs.source.line > rhs.source.line
        }
        let requests: [(method: String, body: BQLCell)] = try ordered.map { operation in
            switch operation {
            case let .update(source, entry):
                return ("PUT", try json(LedgerTransactionUpdateRequest(source: source, entry: entry)))
            case let .delete(source, reason):
                return ("DELETE", try json(LedgerTransactionDeleteRequest(source: source, reason: reason)))
            }
        }
        try await ensureWritable()
        let engine = engine, validator = writeValidator, entrypoint = descriptor.entrypoint
        let runtimeRoot = workspace.rootDirectory.appendingPathComponent("runtime").path
        let revision: LocalLedgerWorkspace.Revision
        do {
            revision = try await workspace.commit(expectedRevisionID: expectedRevisionID, changes: [], mutateStage: { root in
                for request in requests {
                    let data = try await engine.response(.init(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                        entrypoint: entrypoint, method: request.method, path: "/api/ledger/transactions",
                        body: request.body, staging: true))
                    // Decode before publication; malformed replies cannot produce a successful financial write.
                    _ = try data.decode(BQLCell.self)
                }
            }, validator: { root in try await validator(root, entrypoint) })
        } catch {
            await discardRetainedStageModel()
            throw error
        }
        await promotePublishedGeneration(revision)
        presentedRevisionID = revision.id
        await storage.didCommit(revision)
        NotificationCenter.default.post(name: Self.didSaveNotification, object: descriptor.id)
        return TransactionCommitReceipt(ledgerID: descriptor.id, baseRevisionID: expectedRevisionID, revisionID: revision.id)
    }

    // MARK: 周期记账

    func recurringRules() async throws -> LedgerRecurringSnapshot {
        let entrypoint = descriptor.entrypoint
        return try await workspace.withCurrentSnapshot { revision, root in
            let file = try Self.recurringFile(in: root, entrypoint: entrypoint).file
            return LedgerRecurringSnapshot(revisionID: revision.id, rules: file.rules, unreadableCount: file.unreadableCount)
        }
    }

    private static func recurringFile(in root: URL, entrypoint: String) throws -> (path: String, file: LedgerRecurringFile) {
        let (path, text) = try appFile(LedgerRecurringFile.path, in: root, entrypoint: entrypoint)
        return (path, LedgerRecurringFile(text: text))
    }

    private static func changeRecurring(in root: URL, entrypoint: String,
                                        _ change: (inout LedgerRecurringFile) throws -> Void) throws {
        try changeAppFile(LedgerRecurringFile.path, in: root, entrypoint: entrypoint) { text in
            var file = LedgerRecurringFile(text: text)
            try change(&file)
            return file.text
        }
    }

    /// Where a file of the app's own is, or goes when there is none yet: the
    /// ledger root, or the app's subtree in a ledger the user laid out
    /// themselves. A file already at the other place wins, so a changed layout
    /// never hides it.
    private static func appFile(_ name: String, in root: URL, entrypoint: String) throws -> (path: String, text: String) {
        let entryText = (try? String(contentsOf: root.appendingPathComponent(entrypoint), encoding: .utf8)) ?? ""
        let placed = LedgerAppLayout.place(name, entryText: entryText)
        for path in [placed, name, LedgerAppLayout.directory + "/" + name] {
            let url = root.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else {
                throw LocalLedgerError.invalidConfiguration(String(localized: "文件需要使用 UTF-8 编码"))
            }
            return (path, text)
        }
        return (placed, "")
    }

    /// Rewrites such a file and makes sure the ledger includes it.
    static func changeAppFile(_ name: String, in root: URL, entrypoint: String, _ change: (String) throws -> String) throws {
        let (path, text) = try appFile(name, in: root, entrypoint: entrypoint)
        let changed = try change(text)
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(changed.utf8).write(to: url)
        if path.hasPrefix(LedgerAppLayout.directory + "/") {
            try LedgerAppLayout.include(path, root: root, entrypoint: entrypoint)
        } else {
            try LedgerAppLayout.appendInclude(of: path, to: entrypoint, root: root)
        }
    }

    /// Changes the rules as one validated revision. `change` runs on the
    /// newest rules and throws when what it was made for is gone.
    func editRecurring(_ change: @escaping @Sendable (inout LedgerRecurringFile) throws -> Void) async throws {
        let entrypoint = descriptor.entrypoint
        try await commitStage { root in
            try Self.changeRecurring(in: root, entrypoint: entrypoint, change)
        }
    }

    /// `commitFileChange` on the newest revision.
    func commitStage(_ mutate: @escaping @Sendable (URL) throws -> Void) async throws {
        guard let current = try await workspace.currentRevision() else { throw LocalLedgerError.previewRequired }
        try await commitFileChange(expecting: current.id, mutate)
    }

    /// Publishes `change`, made to a private copy of the ledger's files, as
    /// one validated revision.
    func commitFileChange(expecting revisionID: UUID, _ change: @escaping @Sendable (URL) throws -> Void) async throws {
        try await ensureWritable()
        let validator = writeValidator, entrypoint = descriptor.entrypoint
        let revision: LocalLedgerWorkspace.Revision
        do {
            revision = try await workspace.commit(expectedRevisionID: revisionID, changes: [], mutateStage: { root in
                try change(root)
            }, validator: { root in try await validator(root, entrypoint) })
        } catch {
            await discardRetainedStageModel()
            throw error
        }
        await promotePublishedGeneration(revision)
        presentedRevisionID = revision.id
        await storage.didCommit(revision)
        NotificationCenter.default.post(name: Self.didSaveNotification, object: descriptor.id)
    }

    // MARK: 附件

    /// The engine's document list (`/api/ledger/documents`) of the current
    /// generation, handed over with that generation's files.
    func withDocumentList<Value: Sendable>(
        _ body: @escaping @Sendable (_ revisionID: UUID, _ root: URL, _ response: LocalLedgerResponse) throws -> Value
    ) async throws -> Value {
        guard try await workspace.currentRevision() != nil else { throw LocalLedgerError.previewRequired }
        let engine = engine, entrypoint = descriptor.entrypoint
        let runtimeRoot = workspace.rootDirectory.appendingPathComponent("runtime").path
        // A version's records never change, only the files beside them, which
        // `body` looks at each time. Bump "v" when the reply changes.
        let cache = derivedCache("documents"), query = ["v": "1"]
        return try await workspace.withCurrentSnapshot { revision, root in
            if let kept = cache.loadPayload(revisionID: revision.id, query: query),
               let value = try? body(revision.id, root, LocalLedgerResponse(result: kept)) { return value }
            let response = try await engine.response(.init(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                entrypoint: entrypoint, method: "GET", path: "/api/ledger/documents"))
            let value = try body(revision.id, root, response)
            if let data = try? response.resultData() { cache.save(data, revisionID: revision.id, query: query) }
            return value
        }
    }

    /// The transactions of `records` and the moved `next` of their rules, as
    /// one change to confirm. Records of a rule must follow its schedule from
    /// the period it is waiting on.
    func prepareRecurring(_ records: [LedgerRecurringRecord]) async throws -> PreparedBookkeepingChange {
        guard let revision = try await workspace.currentRevision() else { throw LocalLedgerError.previewRequired }
        let entrypoint = descriptor.entrypoint
        var file = try await workspace.withCurrentSnapshot { _, root in
            try Self.recurringFile(in: root, entrypoint: entrypoint).file
        }
        let entries = try records.map { try $0.entry(file.advance(id: $0.ruleID, past: $0.period)) }
        let draft = BookkeepingDraft(records: entries, evidence: [])
        try draft.validate()
        // The stage is a copy of `revision`, or preparing fails as stale.
        return try await prepare(draftRevision: draft.revision, expected: revision.id,
            operations: entries.map { ("/api/ledger/append", try json($0)) }, finishing: { root in
                try Self.changeRecurring(in: root, entrypoint: entrypoint) { file in
                    for record in records { try file.advance(id: record.ruleID, past: record.period) }
                }
            })
    }

    func addTransaction(entry: LedgerTransactionEntry) async throws {
        let _: BQLCell = try await mutate("/api/ledger/append", method: "POST", body: json(entry))
    }

    func prepareBookkeeping(_ draft: BookkeepingDraft) async throws -> PreparedBookkeepingChange {
        try draft.validate()
        guard let revision = try await workspace.currentRevision() else { throw LocalLedgerError.previewRequired }
        let bodies = try draft.records.map { try json($0) }
        return try await prepare(draftRevision: draft.revision, expected: revision.id,
            operations: bodies.map { ("/api/ledger/append", $0) })
    }

    func prepareImport(_ request: LedgerImportCommitRequest,
                       additions: ImportAdditions = .init()) async throws -> PreparedBookkeepingChange {
        guard let expected = importRevisionIDs[request.importID], let date = importPreviewDates[request.importID],
              Date().timeIntervalSince(date) < LocalLedgerWorkspace.importPreviewRetention else {
            throw LocalLedgerError.previewRequired
        }
        // Archive-only imports deliberately have no transaction records.
        if !request.entries.isEmpty { try BookkeepingDraft.imported(request.entries).validate() }
        var request = request
        if !additions.rules.isEmpty { request.rememberedAccounts = additions.rules }
        return try await prepare(draftRevision: UUID(), expected: expected,
            operations: try openingOperations(additions) + [("/api/ledger/imports/commit", try json(request))],
            importID: request.importID)
    }

    /// The accounts an import opens go first, so the entries that follow book
    /// to accounts the staged ledger already has.
    private func openingOperations(_ additions: ImportAdditions) throws -> [(String, BQLCell)] {
        try additions.openings.map { ("/api/ledger/accounts", try json($0)) }
    }

    func prepareBeanTransactions(_ text: String) async throws -> PreparedBookkeepingChange {
        try await ensureWritable()
        let count = try BeanTransactionParser.transactionCount(text)
        guard let revision = try await workspace.currentRevision() else { throw LocalLedgerError.previewRequired }
        let evidence = BookkeepingDraft.Evidence.make(.beancount, original: text)
        let validator = validator, entrypoint = descriptor.entrypoint
        let files = try await workspace.prepare(expectedRevisionID: revision.id, mutateStage: { root in
            let main = root.appendingPathComponent(entrypoint)
            guard FileManager.default.fileExists(atPath: main.path) else {
                throw BookkeepingError.reviewRequired(String(localized: "未找到入口文件：\(entrypoint)"))
            }
            let raw = try Data(contentsOf: main)
            guard let content = String(data: raw, encoding: .utf8) else {
                throw BookkeepingError.reviewRequired(String(localized: "入口文件编码异常"))
            }
            // A ledger the user laid out themselves gets the pasted entries in
            // the app's subtree; the entry file only gains its include.
            let managed = LedgerAppLayout.isManaged(entryText: content)
            let target = managed ? LedgerAppLayout.directory + "/pasted.bean" : entrypoint
            let targetURL = root.appendingPathComponent(target)
            let existing = managed ? ((try? String(contentsOf: targetURL, encoding: .utf8)) ?? "") : content
            let marker = "; import-fingerprint: " + evidence.fingerprint
            if content.contains(marker) || existing.contains(marker) {
                throw BookkeepingError.reviewRequired(String(localized: "相同交易内容已导入，请核对现有记录。"))
            }
            var next = existing
            if !next.isEmpty {
                if !next.hasSuffix("\n") { next += "\n" }
                next += "\n"
            }
            next += marker + "\n" + text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            if managed {
                try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try Data(next.utf8).write(to: targetURL)
            if managed { try LedgerAppLayout.include(target, root: root, entrypoint: entrypoint) }
        }, validator: { root in try await validator(root, entrypoint) })
        let preview = PreparedBookkeepingChange(id: UUID(), ledgerID: descriptor.id, draftRevision: UUID(),
            files: files, createdAt: Date(), entryCount: count)
        if preparedOperations.count >= 4 { preparedOperations.removeAll() }
        preparedOperations[preview.id] = .init(preview: preview, importID: nil, result: nil)
        return preview
    }

    private func prepare(draftRevision: UUID, expected: UUID, operations: [(String, BQLCell)],
                         importID: String? = nil,
                         finishing: (@Sendable (URL) throws -> Void)? = nil) async throws -> PreparedBookkeepingChange {
        try await ensureWritable()
        let engine = engine, validator = validator, entrypoint = descriptor.entrypoint
        let runtimeRoot = workspace.rootDirectory.appendingPathComponent("runtime").path
        let box = ResultBox()
        let decodesImportResult = importID != nil
        let files = try await workspace.prepare(expectedRevisionID: expected, mutateStage: { root in
            for (path, body) in operations {
                let data = try await engine.response(.init(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                    entrypoint: entrypoint, method: "POST", path: path, body: body, staging: true))
                // Only the import commit answers with an import result; the
                // accounts opened before it answer like any other write.
                if decodesImportResult, path == "/api/ledger/imports/commit" { _ = try data.decode(LedgerImportCommitResult.self) }
                else { _ = try data.decode(BQLCell.self) }
                if path != "/api/ledger/accounts" { await box.set(data) }
            }
            try finishing?(root)
        }, validator: { root in try await validator(root, entrypoint) })
        let preview = PreparedBookkeepingChange(id: UUID(), ledgerID: descriptor.id,
            draftRevision: draftRevision, files: files, createdAt: Date())
        preparedOperations = preparedOperations.filter { Date().timeIntervalSince($0.value.preview.createdAt) < 900 }
        // Bound retained source/attachment bytes; previews are cheap to regenerate.
        if preparedOperations.count >= 4 { preparedOperations.removeAll() }
        preparedOperations[preview.id] = .init(preview: preview, importID: importID, result: await box.data)
        return preview
    }

    func discardPrepared(_ preview: PreparedBookkeepingChange) async {
        preparedOperations.removeValue(forKey: preview.id)
        // A preview never retains a stage model, but a commit that failed after
        // validation may have left one behind; drop it so it cannot be promoted
        // for a different tree later.
        await discardRetainedStageModel()
    }

    /// Offers the just-published generation to the engine so it can promote the
    /// stage model the write validator retained. Best effort: a failure leaves
    /// the generation to register through the full path on its first read.
    private func promotePublishedGeneration(_ revision: LocalLedgerWorkspace.Revision) async {
        // The write validator refused any unsupported plugin in this version.
        pluginCheck = (revision.id, [])
        guard let generation = try? await workspace.publishedWorkspaceRoot(for: revision) else {
            await discardRetainedStageModel()
            return
        }
        await engine.promoteRetainedStageModel(ledgerRoot: workspace.rootDirectory,
            runtimeRoot: workspace.rootDirectory.appendingPathComponent("runtime"),
            entrypoint: descriptor.entrypoint, generationRoot: generation)
    }

    private func discardRetainedStageModel() async {
        await engine.discardRetainedStageModel(ledgerRoot: workspace.rootDirectory,
            entrypoint: descriptor.entrypoint)
    }

    /// The opaque token resolves to repository-owned bytes. Confirming never
    /// reruns inference or rendering against a different source revision.
    func commitPrepared(_ preview: PreparedBookkeepingChange) async throws -> LedgerImportCommitResult? {
        guard let operation = preparedOperations.removeValue(forKey: preview.id),
              preview.ledgerID == descriptor.id, Date().timeIntervalSince(operation.preview.createdAt) < 900 else {
            throw BookkeepingError.expiredPreview
        }
        try await ensureWritable()
        let validator = writeValidator, entrypoint = descriptor.entrypoint
        let revision: LocalLedgerWorkspace.Revision
        do {
            revision = try await workspace.commit(expectedRevisionID: operation.preview.files.revisionID,
                changes: operation.preview.files.changes, consumingImportID: operation.importID,
                validator: { root in try await validator(root, entrypoint) })
        } catch {
            await discardRetainedStageModel()
            throw error
        }
        await promotePublishedGeneration(revision)
        presentedRevisionID = revision.id
        if let importID = operation.importID {
            importRevisionIDs.removeValue(forKey: importID)
            importPreviewDates.removeValue(forKey: importID)
        }
        await storage.didCommit(revision)
        NotificationCenter.default.post(name: Self.didSaveNotification, object: descriptor.id)
        if operation.importID != nil, let result = operation.result {
            return try result.decode(LedgerImportCommitResult.self)
        }
        return nil
    }
    func addAccount(input: LedgerAccountInput) async throws {
        let _: BQLCell = try await mutate("/api/ledger/accounts", method: "POST", body: json(input))
    }
    func applyAccountOperations(_ operations: [LedgerAccountOperation]) async throws {
        let _: BQLCell = try await mutate("/api/ledger/accounts/operations", method: "POST",
                                          body: json(LedgerAccountOperationsRequest(operations: operations)))
    }
    /// Opens `accounts` and appends `entry` as one revision. Separate commits
    /// left the account behind when the opening balance failed validation, so
    /// saving again wrote a duplicate `open`.
    func addAccounts(_ accounts: [LedgerAccountInput], openingEntry entry: LedgerTransactionEntry?) async throws {
        var bodies = try accounts.map { ("/api/ledger/accounts", try json($0)) }
        if let entry { bodies.append(("/api/ledger/append", try json(entry))) }
        try await ensureWritable()
        guard let revisionID = presentedRevisionID else { throw LocalLedgerError.previewRequired }
        let operations = bodies
        let engine = engine, validator = writeValidator, entrypoint = descriptor.entrypoint
        let runtimeRoot = workspace.rootDirectory.appendingPathComponent("runtime").path
        let revision: LocalLedgerWorkspace.Revision
        do {
            revision = try await workspace.commit(expectedRevisionID: revisionID, changes: [], mutateStage: { root in
                for (path, body) in operations {
                    let data = try await engine.response(.init(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                        entrypoint: entrypoint, method: "POST", path: path, body: body, staging: true))
                    _ = try data.decode(BQLCell.self)
                }
            }, validator: { root in try await validator(root, entrypoint) })
        } catch {
            await discardRetainedStageModel()
            throw error
        }
        await promotePublishedGeneration(revision)
        presentedRevisionID = revision.id
        await storage.didCommit(revision)
        NotificationCenter.default.post(name: Self.didSaveNotification, object: descriptor.id)
    }
    /// Headless append for Shortcuts: opens `openingAccounts` and appends
    /// `entry` as one revision pinned to `expectedRevisionID`. It validates
    /// with the plain validator and never promotes a retained stage model,
    /// because the session's repository for the same ledger retains its own
    /// and promotion runs outside the workspace lock.
    func appendTransaction(_ entry: LedgerTransactionEntry, openingAccounts: [LedgerAccountInput],
                           expectedRevisionID: UUID) async throws -> (receipt: TransactionCommitReceipt, beanText: String?) {
        var bodies = try openingAccounts.map { ("/api/ledger/accounts", try json($0)) }
        bodies.append(("/api/ledger/append", try json(entry)))
        let operations = bodies
        try await ensureWritable()
        let engine = engine, validator = validator, entrypoint = descriptor.entrypoint
        let runtimeRoot = workspace.rootDirectory.appendingPathComponent("runtime").path
        let box = ResultBox()
        let revision = try await workspace.commit(expectedRevisionID: expectedRevisionID, changes: [], mutateStage: { root in
            for (path, body) in operations {
                let data = try await engine.response(.init(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                    entrypoint: entrypoint, method: "POST", path: path, body: body, staging: true))
                // Decode before publication; malformed replies cannot produce a successful financial write.
                if path == "/api/ledger/append" {
                    _ = try data.decode(LocalAppendResult.self)
                    await box.set(data)
                } else {
                    _ = try data.decode(BQLCell.self)
                }
            }
        }, validator: { root in try await validator(root, entrypoint) })
        presentedRevisionID = revision.id
        await storage.didCommit(revision)
        NotificationCenter.default.post(name: Self.didSaveNotification, object: descriptor.id)
        let beanText = try await box.data?.decode(LocalAppendResult.self).beanText
        return (TransactionCommitReceipt(ledgerID: descriptor.id, baseRevisionID: expectedRevisionID,
            revisionID: revision.id), beanText)
    }
    func indexInfo(targetGitSHA: String?) async throws -> LedgerIndexInfo {
        try await read("/api/ledger/index-info")
    }
    func accountDetail(account: String, currency: String, start: String, end: String) async throws -> LedgerAccountDetail {
        try await read("/api/ledger/accounts/detail", query: ["account": account, "currency": currency, "start": start, "end": end])
    }
    func dashboard(start: String, end: String, valuationCurrency: String) async throws -> LedgerDashboard {
        try await read("/api/ledger/dashboard", query: range(start, end, valuationCurrency))
    }
    func incomeStatement(start: String, end: String, valuationCurrency: String) async throws -> LedgerIncomeStatement {
        try await read("/api/ledger/income-statement", query: range(start, end, valuationCurrency))
    }
    func portfolio(valuationCurrency: String, today: String) async throws -> LedgerPortfolio {
        try await read("/api/ledger/portfolio", query: ["valuationCurrency": valuationCurrency, "today": today])
    }
    func runBQL(query: String, valuationCurrency: String) async throws -> BQLResult {
        try await read("/api/ledger/bql", method: "POST",
            body: .object(["query": .string(query), "valuationCurrency": .string(valuationCurrency)]))
    }

    func files() async throws -> [String] {
        try await workspace.withCurrentSnapshot { _, root in
            let root = root.resolvingSymlinksInPath().standardizedFileURL
            guard let enumerator = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
            var paths: [String] = []
            while let url = enumerator.nextObject() as? URL {
                guard url.pathExtension == "bean" else { continue }
                if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                    let normalized = url.standardizedFileURL
                    guard normalized.path.hasPrefix(root.path + "/") else {
                        throw LocalLedgerError.invalidConfiguration(String(localized: "文件路径超出当前账本"))
                    }
                    paths.append(String(normalized.path.dropFirst(root.path.count + 1)))
                }
            }
            return paths.sorted()
        }
    }
    func readFile(path: String) async throws -> LocalLedgerFileDraft {
        try validBeanPath(path)
        let snapshot = try await workspace.readFileSnapshot(at: path)
        guard let text = String(data: snapshot.data, encoding: .utf8) else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "文件需要使用 UTF-8 编码"))
        }
        return LocalLedgerFileDraft(path: path, text: text, revisionID: snapshot.revision.id)
    }
    func saveFile(_ draft: LocalLedgerFileDraft, text: String) async throws {
        try validBeanPath(draft.path)
        try await ensureWritable()
        let validator = writeValidator, entry = descriptor.entrypoint
        let revision: LocalLedgerWorkspace.Revision
        do {
            revision = try await workspace.commit(expectedRevisionID: draft.revisionID,
                changes: [.write(Data(text.utf8), to: draft.path)]) { root in
                    try await validator(root, entry)
                }
        } catch {
            await discardRetainedStageModel()
            throw error
        }
        await promotePublishedGeneration(revision)
        presentedRevisionID = revision.id
        await storage.didCommit(revision)
        NotificationCenter.default.post(name: Self.didSaveNotification, object: descriptor.id)
    }
    /// Replaces the whole tree with an extracted backup as one new revision.
    /// The usual canonical validation gates publication, and a revision saved
    /// after the user confirmed the restore makes it fail as stale.
    func restoreBackup(from directory: URL, expectedRevisionID: UUID?) async throws {
        let entry = descriptor.entrypoint
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(entry).path) else {
            throw LedgerBackupError.entrypointMissing(entry)
        }
        try await ensureWritable()
        let validator = writeValidator
        let revision: LocalLedgerWorkspace.Revision
        do {
            revision = try await workspace.importLedger(from: directory, expectedRevisionID: expectedRevisionID) { root in
                try await validator(root, entry)
            }
        } catch {
            await discardRetainedStageModel()
            throw error
        }
        await promotePublishedGeneration(revision)
        presentedRevisionID = revision.id
        await storage.didCommit(revision)
        NotificationCenter.default.post(name: Self.didSaveNotification, object: descriptor.id)
    }

    func exportLedger() async throws -> URL {
        try await workspace.withCurrentSnapshot { _, root in
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("LedgerExport-" + UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.copyItem(at: root, to: destination)
                // A ledger share contains financial files. Imported Git config,
                // reflogs and object history stay in the original local workspace.
                guard let enumerator = FileManager.default.enumerator(at: destination,
                    includingPropertiesForKeys: nil) else {
                    throw LocalLedgerError.operationFailed(String(localized: "无法读取账本导出目录"))
                }
                var metadata: [URL] = []
                while let url = enumerator.nextObject() as? URL {
                    if url.lastPathComponent.caseInsensitiveCompare(".git") == .orderedSame {
                        metadata.append(url)
                        enumerator.skipDescendants()
                        continue
                    }
                    #if os(iOS)
                    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
                    #endif
                }
                for url in metadata { try FileManager.default.removeItem(at: url) }
                #if os(iOS)
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: destination.path)
                #endif
                return destination
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }
    }

    // Query history is device-local UI state, kept outside immutable ledger generations.
    func bqlHistory() async throws -> [BQLHistoryRecord] {
        let url = historyURL
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([BQLHistoryRecord].self, from: Data(contentsOf: url))
    }
    func saveBQLHistory(query: String) async throws -> BQLHistoryRecord {
        var records = try await bqlHistory()
        let now = ISO8601DateFormatter().string(from: Date())
        let old = records.first { $0.query == query }
        let record = BQLHistoryRecord(id: old?.id ?? UUID().uuidString, query: query,
            title: old?.title ?? String(query.prefix(60)), titleSource: old?.titleSource ?? "local",
            createdAt: old?.createdAt ?? now, lastRunAt: now, runCount: (old?.runCount ?? 0) + 1)
        records.removeAll { $0.id == record.id }
        records.insert(record, at: 0)
        try saveHistory(Array(records.prefix(200)))
        return record
    }
    func generateBQLHistoryTitle(id: String) async throws -> BQLHistoryRecord {
        guard let record = try await bqlHistory().first(where: { $0.id == id }) else {
            throw LocalLedgerError.operationFailed(String(localized: "查询记录已移除"))
        }
        return try await renameBQLHistory(id: id, title: String(record.query.prefix(60)))
    }
    func renameBQLHistory(id: String, title: String) async throws -> BQLHistoryRecord {
        var records = try await bqlHistory()
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw LocalLedgerError.operationFailed(String(localized: "查询记录已移除"))
        }
        let old = records[index]
        let record = BQLHistoryRecord(id: old.id, query: old.query, title: title, titleSource: "manual",
            createdAt: old.createdAt, lastRunAt: old.lastRunAt, runCount: old.runCount)
        records[index] = record
        try saveHistory(records)
        return record
    }
    func deleteBQLHistory(id: String) async throws {
        try saveHistory(try await bqlHistory().filter { $0.id != id })
    }

    private var historyURL: URL { workspace.rootDirectory.appendingPathComponent("runtime/bql-history.json") }
    private func saveHistory(_ records: [BQLHistoryRecord]) throws {
        try FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try JSONEncoder().encode(records).write(to: historyURL, options: .ledgerProtectedUntilFirstUserAuthentication)
        #else
        try JSONEncoder().encode(records).write(to: historyURL, options: .atomic)
        #endif
    }
    private func range(_ start: String, _ end: String, _ currency: String) -> [String: String] {
        ["start": start, "end": end, "valuationCurrency": currency]
    }
    private func json<T: Encodable>(_ value: T) throws -> BQLCell {
        try JSONDecoder().decode(BQLCell.self, from: JSONEncoder().encode(value))
    }
    private func validBeanPath(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasSuffix(".bean"), !path.contains("\\"), !path.contains("\0"),
            parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "请选择账本内的 .bean 文件"))
        }
    }
    private func read<T: Decodable>(_ path: String, method: String = "GET", query: [String: String] = [:],
        body: BQLCell? = nil, importFile: LocalLedgerEngineRequest.ImportFile? = nil) async throws -> T {
        let (revision, data) = try await readSnapshot(path, method: method, query: query, body: body, importFile: importFile)
        let result = try data.decode(T.self)
        presentedRevisionID = revision
        return result
    }
    /// Runs one on-device Agent turn against the current committed generation.
    /// The Agent reads through its query tools; with a draft it also edits that
    /// private copy, and never stages or publishes. A stopped task cancels the
    /// native turn.
    func runAgentTurn(message: String, history: [LedgerAgentTurnRequest.HistoryEntry],
                      choice: LedgerAgentModelChoice, apiKey: String, sensitiveUnlocked: Bool,
                      thinking: LedgerAgentThinking? = nil, draft: URL? = nil, transcript: String? = nil,
                      conversationID: UUID? = nil, attachments: [LedgerAgentAttachment.Payload] = [],
                      usesMemory: Bool = false, contextWindow: Int? = nil, maxOutputTokens: Int? = nil,
                      disabledSkills: [String] = [],
                      appSettings: LedgerAgentAppSettings? = nil,
                      runner: LedgerAgentRunner = .native,
                      onStep: LedgerAgentSteps.Handler? = nil) async throws -> LedgerAgentTurnResponse {
        if draft != nil { LedgerAgentChecker.install() }
        let engine = engine, entrypoint = descriptor.entrypoint
        let runtimeRoot = workspace.rootDirectory.appendingPathComponent("runtime").path
        // A memory that cannot be prepared costs the turn its memory, not the turn.
        let memoryPath: String?
        if usesMemory { memoryPath = try? await workspace.prepareAgentMemory().path } else { memoryPath = nil }
        let memoryWorkspace = workspace
        defer { if memoryPath != nil { Task { await memoryWorkspace.protectAgentMemory() } } }
        return try await workspace.withCurrentSnapshot { _, root in
            let model = LocalLedgerEngineRequest(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                entrypoint: entrypoint, method: "GET", path: "/api/ledger/version")
            // The first turn after launch parses the whole ledger here.
            onStep?(.loadingLedger)
            var handle = try await engine.committedModelHandle(for: model, replacing: nil)
            // One retry: the core may have evicted the model since it was cached.
            for attempt in 0..<2 {
                let turnID = UUID().uuidString
                let request = LedgerAgentTurnRequest(turnId: turnID, workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                    entrypoint: entrypoint, modelHandle: handle, sensitiveUnlocked: sensitiveUnlocked,
                    provider: choice.provider, model: choice.model, apiKey: apiKey,
                    custom: choice.isCustom ? choice.custom : nil, thinking: thinking?.rawValue,
                    history: history, message: message,
                    scratchRoot: draft?.path, transcript: transcript,
                    conversationId: conversationID?.uuidString,
                    attachments: attachments.isEmpty ? nil : attachments,
                    memoryPath: memoryPath, streamEvents: onStep != nil ? true : nil, contextWindow: contextWindow,
                    maxOutputTokens: maxOutputTokens, disabledSkills: disabledSkills.isEmpty ? nil : disabledSkills,
                    appSettings: appSettings)
                let encoded = try JSONEncoder().encode(request)
                if let onStep {
                    onStep(.startingLoop)
                    LedgerAgentSteps.observe(turnID, onStep)
                }
                defer { LedgerAgentSteps.stop(turnID) }
                let data = try await withTaskCancellationHandler {
                    try await runner.run(encoded)
                } onCancel: { runner.cancel(turnID) }
                // A stopped turn still returns what it wrote so far and a
                // transcript ending on it; anything else after a stop is
                // dropped as before.
                let response: LedgerAgentTurnResponse
                do { response = try JSONDecoder().decode(LedgerAgentTurnResponse.self, from: data) } catch {
                    try Task.checkCancellation()
                    throw error
                }
                if Task.isCancelled {
                    guard response.cancelled == true else { throw CancellationError() }
                    return response
                }
                guard response.modelUnavailable == true, attempt == 0 else { return response }
                handle = try await engine.committedModelHandle(for: model, replacing: handle)
            }
            throw LedgerAgentError.failed(String(localized: "账本模型暂时不可用，请稍后重试"))
        }
    }

    /// Questions to suggest before anything is asked, drawn from this and
    /// last month, the latest transactions, memory.md and recent questions, away from the
    /// kinds of question the user disliked.
    func agentStarterSuggestions(choice: LedgerAgentModelChoice, apiKey: String, recent: [String], usesMemory: Bool,
                                 count: Int = 4, assistant: LedgerAgentAssistant = .native) async throws -> [String] {
        let engine = engine, entrypoint = descriptor.entrypoint
        let runtimeRoot = workspace.rootDirectory.appendingPathComponent("runtime").path
        let memoryPath = usesMemory ? workspace.agentMemoryLocation.path : nil
        let disliked = await workspace.agentStarterDislikes()
        return try await workspace.withCurrentSnapshot { _, root in
            let model = LocalLedgerEngineRequest(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                entrypoint: entrypoint, method: "GET", path: "/api/ledger/version")
            let handle = try await engine.committedModelHandle(for: model, replacing: nil)
            let request = LedgerAgentAssistRequest(workspaceRoot: root.path, runtimeRoot: runtimeRoot, entrypoint: entrypoint,
                modelHandle: handle, provider: choice.provider, model: choice.model, apiKey: apiKey,
                custom: choice.isCustom ? choice.custom : nil, memoryPath: memoryPath,
                recent: recent.isEmpty ? nil : recent, disliked: disliked.isEmpty ? nil : disliked, count: count)
            let data = try await assistant.suggest(try JSONEncoder().encode(request))
            return try LedgerAgentAssistant.decode(data).suggestions ?? []
        }
    }

    /// The likely next questions after the last answer, most likely first.
    func agentNextSuggestions(history: [LedgerAgentTurnRequest.HistoryEntry], choice: LedgerAgentModelChoice, apiKey: String,
                              usesMemory: Bool, assistant: LedgerAgentAssistant = .native) async throws -> [String] {
        let request = LedgerAgentAssistRequest(provider: choice.provider, model: choice.model, apiKey: apiKey,
            custom: choice.isCustom ? choice.custom : nil,
            memoryPath: usesMemory ? workspace.agentMemoryLocation.path : nil, history: history)
        let data = try await assistant.suggest(try JSONEncoder().encode(request))
        return try LedgerAgentAssistant.decode(data).suggestions ?? []
    }

    /// A short name for a conversation, from its first two exchanges.
    func agentSessionTitle(history: [LedgerAgentTurnRequest.HistoryEntry], choice: LedgerAgentModelChoice, apiKey: String,
                           assistant: LedgerAgentAssistant = .native) async throws -> String {
        let request = LedgerAgentAssistRequest(provider: choice.provider, model: choice.model, apiKey: apiKey,
            custom: choice.isCustom ? choice.custom : nil, history: history)
        let data = try await assistant.title(try JSONEncoder().encode(request))
        guard let title = try LedgerAgentAssistant.decode(data).title, !title.isEmpty else {
            throw LedgerAgentError.failed(String(localized: "模型没有给出标题"))
        }
        return title
    }

    /// A short recap of a conversation, one point per line.
    func agentRecap(history: [LedgerAgentTurnRequest.HistoryEntry], choice: LedgerAgentModelChoice, apiKey: String,
                    assistant: LedgerAgentAssistant = .native) async throws -> String {
        let request = LedgerAgentAssistRequest(provider: choice.provider, model: choice.model, apiKey: apiKey,
            custom: choice.isCustom ? choice.custom : nil, history: history)
        let data = try await assistant.recap(try JSONEncoder().encode(request))
        guard let recap = try LedgerAgentAssistant.decode(data).recap, !recap.isEmpty else {
            throw LedgerAgentError.failed(String(localized: "模型没有写出回顾"))
        }
        return recap
    }

    /// What decides whether saved starter suggestions are still current.
    func agentStarterState() async -> (revisionID: String?, memoryDigest: Int) {
        let revision = try? await workspace.currentRevision()?.id.uuidString
        return (revision, LedgerAgentStarterCache.digest(await workspace.agentMemory()))
    }

    /// A private copy of the current ledger for one Agent conversation. A
    /// read-only ledger gives none, which leaves the turn without write tools.
    func openAgentDraft() async throws -> LedgerAgentDraft {
        try await ensureWritable()
        await workspace.removeAgentDrafts(olderThan: Date().addingTimeInterval(-24 * 60 * 60), except: openAgentDrafts)
        let id = UUID()
        let (revision, root) = try await workspace.makeAgentDraft(id: id)
        openAgentDrafts.insert(id)
        return LedgerAgentDraft(id: id, root: root, baseRevisionID: revision.id)
    }

    func closeAgentDraft(_ draft: LedgerAgentDraft) async {
        openAgentDrafts.remove(draft.id)
        await workspace.removeAgentDraft(id: draft.id)
    }

    /// Runs one conversation's review, write or undo once those asked for
    /// before it are done. The workspace refuses a second transaction rather
    /// than queueing it, so one held by something else (an entry being saved,
    /// a sync) is tried again for a while before its error is shown.
    private func serializingAgentChange<T: Sendable>(_ change: () async throws -> T) async throws -> T {
        if agentChangeRunning {
            await withCheckedContinuation { agentChangeWaiters.append($0) }
        } else {
            agentChangeRunning = true
        }
        // The next in line takes over without the flag ever dropping.
        defer {
            if agentChangeWaiters.isEmpty { agentChangeRunning = false } else { agentChangeWaiters.removeFirst().resume() }
        }
        let deadline = Date().addingTimeInterval(Self.agentChangePatience)
        while true {
            try Task.checkCancellation()
            do {
                return try await change()
            } catch LocalLedgerWorkspace.WorkspaceError.transactionInProgress where Date() < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private static let agentChangePatience: TimeInterval = 15

    /// Stages the draft over the current ledger and validates the result,
    /// exactly like any other prepared write. A draft copied from the current
    /// generation is mirrored as it is; one copied from an older generation is
    /// merged onto the current one (`LedgerAgentMerge`), so commits made in the
    /// meantime are kept, and only changes to the same lines are refused.
    /// nil when the draft matches the ledger.
    func reviewAgentDraft(_ draft: LedgerAgentDraft) async throws -> LedgerAgentReview? {
        try await serializingAgentChange { try await prepareAgentReview(draft) }
    }

    private func prepareAgentReview(_ draft: LedgerAgentDraft) async throws -> LedgerAgentReview? {
        try await ensureWritable()
        let validator = validator, entrypoint = descriptor.entrypoint, source = draft.root
        var prepared: LocalLedgerWorkspace.PreparedFiles?
        // Another commit can land between reading the revision and staging it.
        for attempt in 0..<3 where prepared == nil {
            let current = try await workspace.currentRevision()?.id ?? draft.baseRevisionID
            var base: URL?
            if current != draft.baseRevisionID { base = try await workspace.committedTree(revisionID: draft.baseRevisionID) }
            let ancestor = base
            do {
                prepared = try await workspace.prepare(expectedRevisionID: current, mutateStage: { stage in
                    guard let base = ancestor else { return try LedgerAgentDraftMirror.apply(from: source, to: stage) }
                    let plan = try LedgerAgentMerge.plan(base: base, draft: source, current: stage)
                    guard plan.conflicts.isEmpty else { throw LedgerAgentEditError.conflict(plan.conflicts) }
                    try LedgerAgentMerge.apply(plan.changes, to: stage)
                }, validator: { root in try await validator(root, entrypoint) })
            } catch LocalLedgerWorkspace.WorkspaceError.staleRevision where attempt < 2 {
                continue
            } catch let error as LedgerAgentEditError {
                throw error
            } catch let error as LocalLedgerWorkspace.WorkspaceError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw LedgerAgentEditError.invalid(error.localizedDescription)
            }
        }
        guard let files = prepared else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        guard !files.files.isEmpty else { return nil }
        let preview = PreparedBookkeepingChange(id: UUID(), ledgerID: descriptor.id, draftRevision: UUID(),
            files: files, createdAt: Date())
        preparedOperations = preparedOperations.filter { Date().timeIntervalSince($0.value.preview.createdAt) < 900 }
        // Only the oldest goes: the others can be cards of other conversations.
        // A card whose prepared change is gone is prepared again on writing.
        while preparedOperations.count >= 4,
              let oldest = preparedOperations.min(by: { $0.value.preview.createdAt < $1.value.preview.createdAt }) {
            preparedOperations.removeValue(forKey: oldest.key)
        }
        preparedOperations[preview.id] = .init(preview: preview, importID: nil, result: nil)
        let texts = files.files.filter { LedgerAgentChangeSummary.readsAsLedgerText($0.path) }.map { file in
            LedgerAgentChangeSummary.FileText(path: file.path, before: file.before.flatMap { String(data: $0, encoding: .utf8) },
                                              after: file.after.flatMap { String(data: $0, encoding: .utf8) })
        }
        let summary = await Task.detached(priority: .userInitiated) { LedgerAgentChangeSummary.summarize(texts) }.value
        return LedgerAgentReview(id: preview.id, files: files.files.map {
            LedgerAgentFileDiff(path: $0.path, before: $0.before, after: $0.after)
        }, summary: summary)
    }

    /// Commits a reviewed draft through the validated, atomic write path, and
    /// returns the draft rebased on the new generation. When the ledger moved
    /// on after the card was prepared (or the card outlived its prepared
    /// change), the draft is merged onto the current ledger again and written
    /// if that merge is clean.
    func writeAgentDraft(_ review: LedgerAgentReview, draft: LedgerAgentDraft) async throws -> LedgerAgentDraft {
        try await serializingAgentChange { try await commitAgentReview(review, draft: draft) }
    }

    private func commitAgentReview(_ review: LedgerAgentReview, draft: LedgerAgentDraft) async throws -> LedgerAgentDraft {
        var operation = preparedOperations[review.id].flatMap {
            Date().timeIntervalSince($0.preview.createdAt) < 900 ? $0 : nil
        }
        for attempt in 0..<2 {
            if operation == nil {
                // Nothing left to write: the ledger already holds the change.
                guard let fresh = try await prepareAgentReview(draft) else { return try await refreshAgentDraft(draft) }
                operation = preparedOperations[fresh.id]
            }
            guard let prepared = operation else { throw BookkeepingError.expiredPreview }
            do {
                _ = try await commitPrepared(prepared.preview)
            } catch LocalLedgerWorkspace.WorkspaceError.staleRevision where attempt == 0 {
                operation = nil
                continue
            }
            if let written = presentedRevisionID {
                if agentWrites.count >= 32 { agentWrites.removeAll() }
                agentWrites[review.id] = (prepared.preview.files.revisionID, written)
            }
            guard prepared.preview.files.revisionID == draft.baseRevisionID else {
                // Merged onto commits the draft does not have: copy the result.
                return try await refreshAgentDraft(draft)
            }
            guard let revision = presentedRevisionID else { throw LocalLedgerError.previewRequired }
            return LedgerAgentDraft(id: draft.id, root: draft.root, baseRevisionID: revision)
        }
        throw LocalLedgerWorkspace.WorkspaceError.staleRevision
    }

    /// The generations a change `writeAgentDraft` committed was written on
    /// and made, for undoing it later.
    func agentWrite(for review: LedgerAgentReview) -> (parent: UUID, revision: UUID)? {
        agentWrites.removeValue(forKey: review.id)
    }

    /// What the commit from `parent` to `revision` did to the transactions of
    /// `files`: their text in the two committed trees, read by the embedded
    /// parser. Only ledger text is read; a file too large for the parser is
    /// counted as skipped.
    func agentChangeSummary(parent: UUID, revision: UUID, files: [String]) async -> LedgerAgentChangeSummary? {
        guard let before = try? await workspace.committedTree(revisionID: parent),
              let after = try? await workspace.committedTree(revisionID: revision) else { return nil }
        let texts = files.filter(LedgerAgentChangeSummary.readsAsLedgerText).map { path in
            LedgerAgentChangeSummary.FileText(path: path, before: Self.text(of: path, in: before), after: Self.text(of: path, in: after))
        }
        return await Task.detached(priority: .utility) { LedgerAgentChangeSummary.summarize(texts) }.value
    }

    private static func text(of path: String, in tree: URL) -> String? {
        guard let data = try? Data(contentsOf: tree.appendingPathComponent(path)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Reverses one written Agent change on top of the current ledger, as a
    /// new validated commit: the change from `parent` to `revision` is
    /// replayed backwards with the same three-way merge a draft uses, so
    /// commits made since are kept and only edits to the same lines refuse.
    /// Nothing is committed when the ledger already reads as before.
    func undoAgentWrite(_ record: LedgerAgentWriteRecord) async throws {
        try await serializingAgentChange { try await revertAgentWrite(record) }
    }

    private func revertAgentWrite(_ record: LedgerAgentWriteRecord) async throws {
        try await ensureWritable()
        let before = try await workspace.committedTree(revisionID: record.parent)
        let after = try await workspace.committedTree(revisionID: record.revision)
        let validator = validator, entrypoint = descriptor.entrypoint
        for attempt in 0..<3 {
            guard let current = try await workspace.currentRevision()?.id else { throw LocalLedgerError.previewRequired }
            let files: LocalLedgerWorkspace.PreparedFiles
            do {
                files = try await workspace.prepare(expectedRevisionID: current, mutateStage: { stage in
                    let plan = try LedgerAgentMerge.plan(base: after, draft: before, current: stage)
                    guard plan.conflicts.isEmpty else { throw LedgerAgentEditError.conflict(plan.conflicts) }
                    try LedgerAgentMerge.apply(plan.changes, to: stage)
                }, validator: { root in try await validator(root, entrypoint) })
            } catch LocalLedgerWorkspace.WorkspaceError.staleRevision where attempt < 2 {
                continue
            } catch let error as LedgerAgentEditError {
                throw error
            } catch let error as LocalLedgerWorkspace.WorkspaceError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw LedgerAgentEditError.invalid(error.localizedDescription)
            }
            guard !files.files.isEmpty else { return }
            let preview = PreparedBookkeepingChange(id: UUID(), ledgerID: descriptor.id, draftRevision: UUID(),
                files: files, createdAt: Date())
            preparedOperations[preview.id] = .init(preview: preview, importID: nil, result: nil)
            do {
                _ = try await commitPrepared(preview)
                return
            } catch LocalLedgerWorkspace.WorkspaceError.staleRevision where attempt < 2 {
                continue
            }
        }
        throw LocalLedgerWorkspace.WorkspaceError.staleRevision
    }

    /// Carries the draft's own changes over every commit made since it was
    /// copied: the draft becomes the current ledger plus those changes. A file
    /// whose changes conflict takes the ledger's content and is returned.
    func rebaseAgentDraft(_ draft: LedgerAgentDraft) async throws -> (LedgerAgentDraft, dropped: [String]) {
        guard let current = try await workspace.currentRevision(), current.id != draft.baseRevisionID else { return (draft, []) }
        let base = try await workspace.committedTree(revisionID: draft.baseRevisionID)
        let theirs = try await workspace.committedTree(revisionID: current.id)
        let plan = try LedgerAgentMerge.plan(base: base, draft: draft.root, current: theirs)
        try LedgerAgentDraftMirror.apply(from: theirs, to: draft.root)
        try LedgerAgentMerge.apply(plan.changes, to: draft.root)
        return (LedgerAgentDraft(id: draft.id, root: draft.root, baseRevisionID: current.id), plan.conflicts)
    }

    private func refreshAgentDraft(_ draft: LedgerAgentDraft) async throws -> LedgerAgentDraft {
        let (revision, root) = try await workspace.makeAgentDraft(id: draft.id)
        return LedgerAgentDraft(id: draft.id, root: root, baseRevisionID: revision.id)
    }

    /// Drops a reviewed change and refreshes the draft from the current ledger.
    func discardAgentDraft(_ review: LedgerAgentReview?, draft: LedgerAgentDraft) async throws -> LedgerAgentDraft {
        if let review, let operation = preparedOperations[review.id] { await discardPrepared(operation.preview) }
        let (revision, root) = try await workspace.makeAgentDraft(id: draft.id)
        return LedgerAgentDraft(id: draft.id, root: root, baseRevisionID: revision.id)
    }

    private func readSnapshot(_ path: String, method: String = "GET", query: [String: String] = [:],
        body: BQLCell? = nil, importFile: LocalLedgerEngineRequest.ImportFile? = nil,
        expectedRevisionID: UUID? = nil, continuing: Bool = false) async throws -> (UUID, LocalLedgerResponse) {
        let now = Date()
        if lastRuntimeMaintenance.map({ now.timeIntervalSince($0) >= 60 * 60 }) ?? true {
            // Opportunistic maintenance also runs for read-only app sessions.
            // An active write/preview owns the lock; ordinary reads still proceed.
            if (try? await workspace.maintainImportRuntime(now: now)) != nil {
                lastRuntimeMaintenance = now
            }
            for (id, created) in importPreviewDates where now.timeIntervalSince(created) >= LocalLedgerWorkspace.importPreviewRetention {
                importPreviewDates.removeValue(forKey: id)
                importRevisionIDs.removeValue(forKey: id)
            }
        }
        let engine = engine, entrypoint = descriptor.entrypoint
        let runtimeRoot = workspace.rootDirectory.appendingPathComponent("runtime").path
        let operation: @Sendable (LocalLedgerWorkspace.Revision, URL) async throws -> (UUID, LocalLedgerResponse) = { revision, root in
            if let expectedRevisionID, revision.id != expectedRevisionID {
                throw LocalLedgerWorkspace.WorkspaceError.staleRevision
            }
            let data = try await engine.response(.init(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                entrypoint: entrypoint, method: method, path: path, query: query, body: body, importFile: importFile))
            return (revision.id, data)
        }
        // Both generate statements in the import runtime, which retention
        // cleanup must not sweep mid-run.
        if path == "/api/ledger/imports/preview" || path == "/api/ledger/imports/post-date-backfill" {
            return try await workspace.withImportPreviewSnapshot(operation)
        }
        // The engine only issues a cursor after a first page, which validated
        // the generation.
        if continuing, let expectedRevisionID {
            return try await workspace.withCurrentSnapshot(continuing: expectedRevisionID, operation)
        }
        return try await workspace.withCurrentSnapshot(operation)
    }
    private actor ResultBox {
        var data: LocalLedgerResponse?
        func set(_ value: LocalLedgerResponse) { data = value }
    }
    private struct CommittedResult<T: Sendable>: Sendable {
        let value: T
        let revision: LocalLedgerWorkspace.Revision
    }

    private func mutate<T: Decodable & Sendable>(_ path: String, method: String, body: BQLCell,
        expected: UUID? = nil, consumingImportID: String? = nil) async throws -> T {
        let committed: CommittedResult<T> = try await mutateWithRevision(path, method: method, body: body,
            expected: expected, consumingImportID: consumingImportID)
        return committed.value
    }

    private func mutateWithRevision<T: Decodable & Sendable>(_ path: String, method: String, body: BQLCell,
        expected: UUID? = nil, consumingImportID: String? = nil) async throws -> CommittedResult<T> {
        try await ensureWritable()
        guard let revisionID = expected ?? presentedRevisionID else { throw LocalLedgerError.previewRequired }
        let engine = engine, validator = writeValidator, entrypoint = descriptor.entrypoint
        let runtimeRoot = workspace.rootDirectory.appendingPathComponent("runtime").path
        let box = ResultBox()
        let revision: LocalLedgerWorkspace.Revision
        do {
            revision = try await workspace.commit(expectedRevisionID: revisionID, changes: [],
                consumingImportID: consumingImportID, mutateStage: { root in
                let data = try await engine.response(.init(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                    entrypoint: entrypoint, method: method, path: path, body: body, staging: true))
                // Decode before publication; malformed replies cannot produce a successful financial write.
                _ = try data.decode(T.self)
                await box.set(data)
            }, validator: { root in try await validator(root, entrypoint) })
        } catch {
            await discardRetainedStageModel()
            throw error
        }
        await promotePublishedGeneration(revision)
        guard let data = await box.data else { throw LocalLedgerError.operationFailed(String(localized: "本地修改缺少结果")) }
        presentedRevisionID = revision.id
        await storage.didCommit(revision)
        NotificationCenter.default.post(name: Self.didSaveNotification, object: descriptor.id)
        return CommittedResult(value: try data.decode(T.self), revision: revision)
    }
}

/// A derived presentation of one immutable generation. A reopened app can show
/// authenticated local content without starting Python or rebuilding analytics.
/// Date, range, currency, entrypoint and cache-contract changes require a fresh read.
private struct BootstrapPresentationCache: Sendable {
    let ledgerID: UUID
    let entrypoint: String
    /// Directory holding one file per query. A single slot would make every
    /// range switch a guaranteed miss, and prefetching a neighbour would evict
    /// the page that is currently on screen.
    let directory: URL
    let legacyURL: URL?
    private static let maximumBytes = 16 * 1_024 * 1_024
    private static let maximumSlots = 3
    // Bump this when the bootstrap read model changes incompatibly. A signing
    // build number alone does not change the cached financial projection.
    // 2: valuations use the exact price decimal instead of whole cents.
    private static let formatVersion = 2
    private static let applicationVersion = ["CFBundleShortVersionString", "CFBundleVersion"]
        .map { Bundle.main.object(forInfoDictionaryKey: $0) as? String ?? "development" }
        .joined(separator: "/")

    private static func compatibleApplicationVersion(_ stored: String) -> Bool {
        if stored == applicationVersion { return true }
        let current = applicationVersion.split(separator: "/", omittingEmptySubsequences: false)
        let cached = stored.split(separator: "/", omittingEmptySubsequences: false)
        return current.count == 2 && cached.count == 2 && current[0] == cached[0]
            && Int(cached[1]) != nil
    }

    private struct Record: Codable {
        let formatVersion: Int
        let applicationVersion: String
        let ledgerID: UUID
        let revisionID: UUID
        let entrypoint: String
        let query: [String: String]
        let payload: Data
    }

    /// File for one exact query. The digest keeps the name stable across runs
    /// while separating the current range from a prefetched neighbour.
    private func fileURL(for query: [String: String]) -> URL {
        let canonical = query.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
        var hasher = SHA256()
        hasher.update(data: Data(canonical.utf8))
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("page-\(digest.prefix(32)).json")
    }

    struct Restored: Sendable {
        let revisionID: UUID
        let payload: LedgerBootstrap
    }

    func load(revisionID: UUID, query: [String: String]) -> Restored? {
        // The workspace has checked its managed root and current generation.
        // Cache failures are misses, so damaged or unsupported data is rebuilt.
        guard let data = cachedRecordData(for: query),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.formatVersion == Self.formatVersion,
              Self.compatibleApplicationVersion(record.applicationVersion),
              record.ledgerID == ledgerID, record.revisionID == revisionID,
              record.entrypoint == entrypoint, record.query == query,
              let payload = try? JSONDecoder().decode(LedgerBootstrap.self, from: record.payload),
              payload.sensitiveUnlocked else { return nil }
        return Restored(revisionID: revisionID, payload: payload)
    }

    func loadPage(revisionID: UUID, query: [String: String]) -> LocalBootstrapPage? {
        guard let data = cachedRecordData(for: query),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.formatVersion == Self.formatVersion,
              Self.compatibleApplicationVersion(record.applicationVersion),
              record.ledgerID == ledgerID, record.revisionID == revisionID,
              record.entrypoint == entrypoint, record.query == query,
              record.payload.count <= (1 << 20),
              let payload = try? JSONDecoder().decode(LocalBootstrapPage.self, from: record.payload),
              payload.bootstrap.sensitiveUnlocked else { return nil }
        return payload
    }

    func loadOverview(revisionID: UUID, query: [String: String]) -> LedgerOverviewCategories? {
        guard let data = cachedRecordData(for: query),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.formatVersion == Self.formatVersion,
              Self.compatibleApplicationVersion(record.applicationVersion),
              record.ledgerID == ledgerID, record.revisionID == revisionID,
              record.entrypoint == entrypoint, record.query == query,
              record.payload.count <= (1 << 20),
              let payload = try? JSONDecoder().decode(LedgerOverviewCategories.self, from: record.payload),
              payload.sensitiveUnlocked else { return nil }
        return payload
    }

    func loadValue<Value: Decodable>(_ type: Value.Type, revisionID: UUID, query: [String: String]) -> Value? {
        loadPayload(revisionID: revisionID, query: query).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    func loadPayload(revisionID: UUID, query: [String: String]) -> Data? {
        guard let data = cachedRecordData(for: query),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.formatVersion == Self.formatVersion,
              Self.compatibleApplicationVersion(record.applicationVersion),
              record.ledgerID == ledgerID, record.revisionID == revisionID,
              record.entrypoint == entrypoint, record.query == query else { return nil }
        return record.payload
    }

    func save(_ payload: Data, revisionID: UUID, query: [String: String]) {
        guard payload.count <= Self.maximumBytes else { return }
        if let stat = try? PosixStat.at(directory), !stat.isDirectory { return }
        let record = Record(formatVersion: Self.formatVersion, applicationVersion: Self.applicationVersion,
            ledgerID: ledgerID, revisionID: revisionID, entrypoint: entrypoint, query: query, payload: payload)
        guard let data = try? JSONEncoder().encode(record), data.count <= Self.maximumBytes else { return }
        let target = fileURL(for: query)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #if os(iOS)
            try data.write(to: target, options: .ledgerProtected)
            #else
            try data.write(to: target, options: .atomic)
            #endif
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            var cacheURL = target
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try cacheURL.setResourceValues(values)
            trim(keeping: target)
        } catch {
            // This disposable read model never determines financial write success.
        }
    }

    /// Reads the record for this query, falling back to the single-file layout an
    /// older build wrote so an upgrade keeps its startup page.
    private func cachedRecordData(for query: [String: String]) -> Data? {
        if let data = Self.readBounded(fileURL(for: query)) { return data }
        guard let legacyURL else { return nil }
        return Self.readBounded(legacyURL)
    }

    private static func readBounded(_ url: URL) -> Data? {
        guard let stat = try? PosixStat.at(url), stat.isRegularFile,
              stat.size <= maximumBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    /// Keeps the current page plus a small window of prefetched neighbours.
    private func trim(keeping current: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let pages = items.filter { $0.lastPathComponent.hasPrefix("page-") }
        guard pages.count > Self.maximumSlots else { return }
        let ordered = pages.sorted { lhs, rhs in
            let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return left > right
        }
        for page in ordered.dropFirst(Self.maximumSlots) where page != current {
            try? FileManager.default.removeItem(at: page)
        }
    }
}
