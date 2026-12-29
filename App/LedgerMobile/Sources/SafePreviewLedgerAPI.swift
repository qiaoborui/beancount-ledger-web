import Foundation

extension LedgerSession {
    static func appSession(processInfo: ProcessInfo = .processInfo) -> LedgerSession {
        #if DEBUG && targetEnvironment(simulator)
        // UI automation exercises the real local runtimes in a dedicated sandbox.
        // Authentication bypass exists only in simulator builds and only for this
        // UUID-scoped test catalog, never the user's Application Support ledgers.
        if processInfo.arguments.contains("--local-ui-testing"),
           let rawID = processInfo.environment["LEDGER_LOCAL_TEST_ID"], let id = UUID(uuidString: rawID),
           let defaults = UserDefaults(suiteName: "ledger-local-ui-\(id.uuidString)") {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("LocalUITest-\(id.uuidString)")
            let catalog: LocalLedgerCatalog
            if processInfo.arguments.contains("--local-sync-ui-testing") {
                catalog = LocalLedgerCatalog(rootDirectory: root,
                    gitTransport: LocalUITestGitTransport(rootDirectory: root),
                    gitCredentials: LocalUITestGitCredentials())
            } else {
                catalog = LocalLedgerCatalog(rootDirectory: root)
            }
            return LedgerSession(repositoryFactory: { _ in throw LocalLedgerError.runtimeUnavailable },
                localOnly: true,
                localCatalog: catalog, localAuthenticator: LocalUITestAuthenticator(),
                defaults: defaults, widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: "ledger-local-ui-widget-\(id.uuidString)"),
                widgetCredentialStore: LocalUITestWidgetStore())
        }
        #endif
        #if DEBUG
        if processInfo.environment["XCTestConfigurationFilePath"] != nil,
           !processInfo.arguments.contains("--safe-preview") {
            let suite = "ledger-test-host-\(UUID().uuidString)"
            return LedgerSession(repositoryFactory: { _ in throw LocalLedgerError.runtimeUnavailable },
                defaults: UserDefaults(suiteName: suite)!,
                widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: suite + "-widget"),
                widgetCredentialStore: LocalUITestWidgetStore())
        }
        if processInfo.arguments.contains("--safe-preview") {
            let suiteName = "ledger-mobile-safe-preview"
            let defaults = UserDefaults(suiteName: suiteName) ?? .standard
            defaults.removePersistentDomain(forName: suiteName)
            defaults.set("https://preview.ledger.invalid", forKey: "ledger.mobile.server-origin")
            if processInfo.arguments.contains("--safe-shared-import") {
                let inbox = try? LedgerSharedImportInbox.appInbox()
                for item in (try? inbox?.items()) ?? [] { try? inbox?.remove(item) }
                let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("shared-preview.csv")
                try? Data("date,payee,amount\n2026-08-28,Safe preview,12.00".utf8).write(to: fixture)
                _ = try? inbox?.enqueue(fileURL: fixture)
                try? FileManager.default.removeItem(at: fixture)
            }
            let previewNow = ISO8601DateFormatter().date(from: "2026-08-31T12:00:00Z")!
            return LedgerSession(api: SafePreviewLedgerAPI(), defaults: defaults, ledgerNow: { previewNow })
        }
        #endif
        return LedgerSession(showsStorageChoice: true, localOnly: true, automaticLocalSyncServicesEnabled: true)
    }
}

#if DEBUG && targetEnvironment(simulator)
@MainActor
private final class LocalUITestAuthenticator: LocalLedgerAuthenticating {
    let isAvailable = true
    func authenticate() async throws {
        if let raw = ProcessInfo.processInfo.environment["LEDGER_TEST_UNLOCK_DELAY"], let delay = Double(raw) {
            try await Task.sleep(for: .seconds(delay))
        }
    }
}

/// Deterministic Git exchange for toolbar UI tests. This transport has no network
/// implementation and accepts only the UUID-scoped simulator fixture directory.
private actor LocalUITestGitTransport: LocalGitTransport {
    private let rootDirectory: URL
    private var commits: [String: [String: Data]] = [:]
    private var parents: [String: String] = [:]
    private var head = ""

    init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory.resolvingSymlinksInPath().standardizedFileURL
    }

    func dispatch(_ request: LocalGitRequest) async throws -> Data {
        guard request.url == "https://example.invalid/ledger.git" else {
            throw LocalStorageError.gitFailure("UI fixture accepts only its example.invalid repository")
        }
        _ = try fixtureDirectory(request.storageRoot)
        // Keep each fetch pending across XCUI's post-tap idle wait and first
        // accessibility snapshot, including a second sync with no commit to push.
        // This delay exists only in the explicitly requested simulator transport.
        if request.operation == "fetch" { try await Task.sleep(for: .seconds(8)) }
        switch request.operation {
        case "fetch":
            return try JSONSerialization.data(withJSONObject: ["remoteHead": head, "branchExists": !head.isEmpty])
        case "commit":
            let directory = try fixtureDirectory(request.directory)
            guard let enumerator = FileManager.default.enumerator(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
                throw LocalStorageError.gitFailure("UI fixture snapshot unavailable")
            }
            var files: [String: Data] = [:]
            while let file = enumerator.nextObject() as? URL {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { throw LocalStorageError.unsafeFile(file.lastPathComponent) }
                if values.isRegularFile == true {
                    let relative = String(file.standardizedFileURL.path.dropFirst(directory.path.count + 1))
                    files[relative] = try Data(contentsOf: file)
                }
            }
            let commit = UUID().uuidString
            commits[commit] = files
            parents[commit] = request.parent ?? ""
            return try JSONSerialization.data(withJSONObject: ["commit": commit])
        case "push":
            guard let commit = request.commit, commits[commit] != nil,
                  request.expectedRemoteHead == head, parents[commit] == head else {
                throw LocalStorageError.gitFailure("UI fixture remote changed")
            }
            head = commit
            return try JSONSerialization.data(withJSONObject: ["remoteHead": head])
        case "export":
            let directory = try fixtureDirectory(request.directory)
            guard let commit = request.commit, let files = commits[commit] else {
                throw LocalStorageError.gitFailure("UI fixture commit unavailable")
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for (path, data) in files {
                let target = directory.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target)
            }
            return Data("{}".utf8)
        default:
            throw LocalStorageError.gitFailure("Unsupported UI fixture Git operation")
        }
    }

    private func fixtureDirectory(_ path: String?) throws -> URL {
        guard let path else { throw LocalStorageError.gitFailure("Missing UI fixture directory") }
        let directory = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        guard directory.path.hasPrefix(rootDirectory.path + "/") else {
            throw LocalStorageError.unsafeFile("Outside UI fixture directory")
        }
        return directory
    }
}

private final class LocalUITestGitCredentials: LocalGitCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID: LocalGitCredential] = [:]
    func load(for id: UUID) throws -> LocalGitCredential? { lock.withLock { values[id] } }
    func save(_ credential: LocalGitCredential, for id: UUID) throws { lock.withLock { values[id] = credential } }
    func remove(for id: UUID) throws { _ = lock.withLock { values.removeValue(forKey: id) } }
}
#endif
#if DEBUG
private final class LocalUITestWidgetStore: LedgerWidgetCredentialStoring, @unchecked Sendable {
    let isAvailable = false
    func load() throws -> LedgerWidgetCredential? { nil }
    func save(_ credential: LedgerWidgetCredential) throws { }
    func suspend() throws { }
    func pendingRevocation() throws -> LedgerWidgetCredential? { nil }
    func completeRevocation(deviceID: String) throws { }
}
#endif

#if DEBUG
private actor SafePreviewLedgerAPI: LedgerAPI {
    private var history: [BQLHistoryRecord] = []
    private var committedImportDocument: LedgerImportDocument?
    private var importCommitAttempts = 0
    private var gmailConnected = true
    private var gmailPending = SafePreviewLedgerData.gmailPendingImports
    private var deletedTransactions: Set<String> = []
    private var transactionEntries: [String: LedgerTransactionEntry] = [:]
    private var transactionTags: [String: [String]] = [:]

    func health(baseURL: URL) async throws -> HealthStatus {
        HealthStatus(
            apiVersion: 1,
            capabilities: ["full-backend", "cookie-auth", HealthStatus.accountPeriodBalancesCapability]
        )
    }

    func authStatus(baseURL: URL) async throws -> AuthStatus {
        AuthStatus(authenticated: true, sensitiveUnlocked: true, authDisabled: false)
    }

    func passkeyStatus(baseURL: URL) async throws -> PasskeyStatus {
        PasskeyStatus(registered: false, count: 0)
    }

    func passkeyLoginOptions(baseURL: URL) async throws -> PasskeyRequestOptions {
        throw LedgerAPIError.incompatibleServer("安全预览不提供通行密钥")
    }

    func verifyPasskey(baseURL: URL, assertion: PasskeyAssertion) async throws {}
    func login(baseURL: URL, password: String) async throws {}

    func registerQuickUnlock(baseURL: URL, deviceName: String, mode: String) async throws -> QuickUnlockCredential {
        QuickUnlockCredential(deviceID: "safe-preview", token: "safe-preview")
    }

    func verifyQuickUnlock(baseURL: URL, credential: QuickUnlockCredential) async throws {}
    func revokeQuickUnlock(baseURL: URL, deviceID: String) async throws {}
    func revokeWidgetQuickUnlock(baseURL: URL, credential: LedgerWidgetCredential) async throws {}

    func bootstrap(
        baseURL: URL,
        start: String,
        end: String,
        today: String,
        valuationCurrency: String
    ) async throws -> LedgerBootstrap {
        let payload = SafePreviewLedgerData.bootstrap(
            start: start,
            end: end,
            today: today,
            valuationCurrency: valuationCurrency
        )
        let transactions = payload.transactions.filter { !deletedTransactions.contains(transactionKey($0.source)) }.map { transaction in
            let key = transactionKey(transaction.source)
            let edited = transactionEntries[key].map { transaction.projecting(entry: $0) } ?? transaction
            return edited.projecting(addingTags: transactionTags[key] ?? [])
        }
        return payload.replacingTransactions(with: transactions)
    }

    func globalTransactions(baseURL: URL) async throws -> LedgerGlobalTransactions {
        let payload = try await bootstrap(baseURL: baseURL, start: "0001-01-01", end: "9999-12-31", today: "2026-08-31", valuationCurrency: "CNY")
        return LedgerGlobalTransactions(transactions: payload.transactions, sensitiveUnlocked: true)
    }

    func accountDetail(baseURL: URL, account: String, currency: String, start: String, end: String) async throws -> LedgerAccountDetail {
        SafePreviewLedgerData.accountDetail(account: account, currency: currency, start: start, end: end)
    }

    func reconciliation(baseURL: URL, start: String, end: String) async throws -> LedgerReconciliationResponse {
        SafePreviewLedgerData.reconciliation(start: start, end: end)
    }

    func reconcile(baseURL: URL, request: LedgerReconcileRequest) async throws -> LedgerReconciliationResult {
        SafePreviewLedgerData.reconcile(request: request)
    }

    func accountStatuses(baseURL: URL) async throws -> [LedgerAccountStatus] {
        SafePreviewLedgerData.accountStatuses
    }

    func importDocuments(baseURL: URL) async throws -> [LedgerImportDocument] {
        if let committedImportDocument {
            return [committedImportDocument] + SafePreviewLedgerData.importDocuments
        }
        return SafePreviewLedgerData.importDocuments
    }

    func importProviders(baseURL: URL) async throws -> [LedgerImportProviderInfo] {
        SafePreviewLedgerData.importProviders
    }

    func gmailStatus(baseURL: URL) async throws -> LedgerGmailStatus {
        LedgerGmailStatus(
            configured: true,
            deliveryMode: "webhook",
            connected: gmailConnected,
            email: gmailConnected ? "ledger.preview@gmail.com" : nil,
            label: "Bills",
            watchExpiration: 1_788_768_000_000,
            lastSyncAt: "2026-08-31T14:30:00Z",
            lastError: nil,
            allowedSenders: ["statement@example.com"],
            oauthRedirectURL: "https://preview.ledger.invalid/api/integrations/gmail/callback"
        )
    }

    func gmailConnect(baseURL: URL) async throws -> LedgerGmailConnectResponse {
        LedgerGmailConnectResponse(url: URL(string: "https://accounts.google.com/o/oauth2/auth?state=ios.safe-preview")!)
    }

    func gmailSync(baseURL: URL, pendingID: String?) async throws -> LedgerGmailSyncResult {
        if let pendingID,
           let index = gmailPending.firstIndex(where: { $0.id == pendingID }),
           gmailPending[index].isRetryable {
            let failed = gmailPending[index]
            gmailPending[index] = LedgerGmailPendingImport(
                id: failed.id,
                importID: failed.importID,
                messageID: failed.messageID,
                threadID: failed.threadID,
                sender: failed.sender,
                subject: failed.subject,
                receivedAt: failed.receivedAt,
                filename: failed.filename,
                provider: "wechat",
                candidateCount: 2,
                status: "ready",
                error: nil,
                createdAt: failed.createdAt,
                updatedAt: "2026-08-31T14:30:00Z"
            )
        }
        return LedgerGmailSyncResult(ok: true, processed: pendingID == nil ? 1 : nil, retryPending: false, item: nil)
    }

    func gmailDisconnect(baseURL: URL) async throws {
        gmailConnected = false
    }

    func gmailPendingImports(baseURL: URL) async throws -> [LedgerGmailPendingImport] {
        gmailPending
    }

    func gmailPendingImport(baseURL: URL, id: String) async throws -> LedgerGmailPendingDetail {
        guard let item = gmailPending.first(where: { $0.id == id }) else {
            throw LedgerAPIError.server(status: 404, message: "待核对账单不存在")
        }
        return LedgerGmailPendingDetail(
            item: item,
            preview: item.isReviewable
                ? SafePreviewLedgerData.importPreview(filename: item.filename, provider: item.provider ?? "wechat")
                : nil
        )
    }

    func dismissGmailPendingImport(baseURL: URL, id: String) async throws {
        gmailPending.removeAll { $0.id == id }
    }

    nonisolated func gmailPendingEvents(baseURL: URL) -> AsyncThrowingStream<Void, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(())
        }
    }

    func previewImport(
        baseURL: URL,
        file: LedgerImportSelectedFile,
        provider: String?,
        alipayFundRounding: Bool,
        archivePassword: String
    ) async throws -> LedgerImportPreview {
        SafePreviewLedgerData.importPreview(
            filename: file.name,
            provider: provider ?? "wechat"
        )
    }

    func commitImport(
        baseURL: URL,
        request: LedgerImportCommitRequest
    ) async throws -> LedgerImportCommitResult {
        importCommitAttempts += 1
        if ProcessInfo.processInfo.arguments.contains("--safe-import-observe-commit") {
            try await Task.sleep(nanoseconds: 3_000_000_000)
        }
        if ProcessInfo.processInfo.arguments.contains("--safe-import-fail-first-commit"),
           importCommitAttempts == 1 {
            throw LedgerAPIError.incompatibleServer("安全预览模拟保存失败")
        }
        committedImportDocument = LedgerImportDocument(
            path: "transactions/2026/documents/imports/2026-08-01_2026-08-30-\(request.provider)-\(request.importID).xlsx",
            name: "2026-08-01_2026-08-30-\(request.provider)-\(request.importID).xlsx",
            year: "2026",
            ext: ".xlsx",
            provider: request.provider,
            dateStart: "2026-08-01",
            dateEnd: "2026-08-30",
            size: 118_640,
            modTime: "2026-08-31T14:30:00Z"
        )
        if ProcessInfo.processInfo.arguments.contains("--safe-import-lose-success-response") {
            throw LedgerAPIError.transport("安全预览模拟响应中断")
        }
        return LedgerImportCommitResult(
            ok: true,
            outputFile: "transactions/2026/imports/2026-08-01_2026-08-30-\(request.provider).bean",
            includeFile: "transactions/2026/08.bean",
            documentFile: committedImportDocument?.path,
            count: request.entries.count,
            beanText: nil,
            readModelPending: true,
            indexGitSHA: "safe-preview-indexed",
            runtimeCleanupError: nil,
            gmailPendingStatusWarning: nil
        )
    }

    func updateTransaction(
        baseURL: URL,
        source: TransactionSource,
        entry: LedgerTransactionEntry
    ) async throws {
        try await delayTransactionWriteIfRequested()
        transactionEntries[transactionKey(source)] = entry
    }

    func deleteTransaction(baseURL: URL, source: TransactionSource, reason: String) async throws {
        try await delayTransactionWriteIfRequested()
        deletedTransactions.insert(transactionKey(source))
    }

    func addTransactionTags(
        baseURL: URL,
        sources: [TransactionSource],
        tags: [String]
    ) async throws {
        try await delayTransactionWriteIfRequested()
        for source in sources {
            let key = transactionKey(source)
            var merged = transactionTags[key] ?? []
            for tag in tags where !merged.contains(tag) { merged.append(tag) }
            transactionTags[key] = merged
        }
    }

    func addAccount(baseURL: URL, input: LedgerAccountInput) async throws {
        try await delayTransactionWriteIfRequested()
    }

    private func delayTransactionWriteIfRequested() async throws {
        guard ProcessInfo.processInfo.arguments.contains("--safe-slow-transaction-write") else { return }
        // Keep pending UI observable across the system toolbar animation in UI tests.
        try await Task.sleep(nanoseconds: 3_000_000_000)
    }

    private func transactionKey(_ source: TransactionSource) -> String {
        "\(source.file):\(source.line)"
    }

    func indexInfo(baseURL: URL, targetGitSHA: String?) async throws -> LedgerIndexInfo {
        if targetGitSHA == nil,
           ProcessInfo.processInfo.arguments.contains("--safe-import-block-index-baseline") {
            try await Task.sleep(nanoseconds: 30_000_000_000)
        }
        let currentGitSHA = committedImportDocument == nil ? "safe-preview-baseline" : "safe-preview-indexed"
        return LedgerIndexInfo(
            enabled: true,
            active: true,
            gitSHA: currentGitSHA,
            indexedAt: "2026-08-31T14:30:00Z",
            requestCompleted: targetGitSHA == nil ? nil : targetGitSHA == currentGitSHA
        )
    }

    func dashboard(baseURL: URL, start: String, end: String, valuationCurrency: String) async throws -> LedgerDashboard {
        SafePreviewLedgerData.dashboard(start: start, end: end, valuationCurrency: valuationCurrency)
    }

    func incomeStatement(baseURL: URL, start: String, end: String, valuationCurrency: String) async throws -> LedgerIncomeStatement {
        SafePreviewLedgerData.incomeStatement(start: start, end: end, valuationCurrency: valuationCurrency)
    }

    func portfolio(baseURL: URL, valuationCurrency: String, today: String) async throws -> LedgerPortfolio {
        SafePreviewLedgerData.portfolio(valuationCurrency: valuationCurrency, today: today)
    }

    func runBQL(baseURL: URL, query: String, valuationCurrency: String) async throws -> BQLResult {
        SafePreviewLedgerData.bqlResult(query: query, valuationCurrency: valuationCurrency)
    }

    func bqlHistory(baseURL: URL) async throws -> [BQLHistoryRecord] {
        history
    }

    func saveBQLHistory(baseURL: URL, query: String) async throws -> BQLHistoryRecord {
        let now = ISO8601DateFormatter().string(from: Date())
        let existing = history.first { $0.query == query }
        let record = BQLHistoryRecord(
            id: existing?.id ?? "safe-preview-history",
            query: query,
            title: existing?.title ?? "月度分类支出",
            titleSource: existing?.titleSource ?? "fallback",
            createdAt: existing?.createdAt ?? now,
            lastRunAt: now,
            runCount: (existing?.runCount ?? 0) + 1
        )
        history.removeAll { $0.id == record.id }
        history.insert(record, at: 0)
        return record
    }

    func generateBQLHistoryTitle(baseURL: URL, id: String) async throws -> BQLHistoryRecord {
        guard let index = history.firstIndex(where: { $0.id == id }) else {
            throw LedgerAPIError.server(status: 404, message: "Query history not found")
        }
        let current = history[index]
        let updated = BQLHistoryRecord(
            id: current.id,
            query: current.query,
            title: "月度分类支出",
            titleSource: "ai",
            createdAt: current.createdAt,
            lastRunAt: current.lastRunAt,
            runCount: current.runCount
        )
        history[index] = updated
        return updated
    }

    func renameBQLHistory(baseURL: URL, id: String, title: String) async throws -> BQLHistoryRecord {
        guard let index = history.firstIndex(where: { $0.id == id }) else {
            throw LedgerAPIError.server(status: 404, message: "Query history not found")
        }
        let current = history[index]
        let updated = BQLHistoryRecord(
            id: current.id,
            query: current.query,
            title: title,
            titleSource: "manual",
            createdAt: current.createdAt,
            lastRunAt: current.lastRunAt,
            runCount: current.runCount
        )
        history[index] = updated
        return updated
    }

    func deleteBQLHistory(baseURL: URL, id: String) async throws {
        history.removeAll { $0.id == id }
    }

    func lock(baseURL: URL) async throws {}
    func logout(baseURL: URL) async throws {}
}

private enum SafePreviewLedgerData {
    static let commodities = ["CNY", "USD", "EUR", "HKD", "GBP", "JPY", "QQQ"]

    static let prices = [
        LedgerPrice(date: "2026-03-31", currency: "USD", amount: 726, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-04-30", currency: "USD", amount: 721, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-05-31", currency: "USD", amount: 718, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-06-30", currency: "USD", amount: 716, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-07-31", currency: "USD", amount: 714, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-08-29", currency: "USD", amount: 713, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-03-31", currency: "EUR", amount: 781, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-04-30", currency: "EUR", amount: 789, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-05-31", currency: "EUR", amount: 785, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-06-30", currency: "EUR", amount: 779, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-07-31", currency: "EUR", amount: 774, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-08-29", currency: "EUR", amount: 776, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-03-31", currency: "HKD", amount: 93, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-04-30", currency: "HKD", amount: 92, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-05-31", currency: "HKD", amount: 92, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-06-30", currency: "HKD", amount: 91, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-07-31", currency: "HKD", amount: 91, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-08-29", currency: "HKD", amount: 91, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-03-31", currency: "JPY", amount: 5, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-04-30", currency: "JPY", amount: 5, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-05-31", currency: "JPY", amount: 5, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-06-30", currency: "JPY", amount: 5, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-07-31", currency: "JPY", amount: 5, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-08-29", currency: "JPY", amount: 5, quoteCurrency: "CNY"),
        LedgerPrice(date: "2026-08-29", currency: "QQQ", amount: 41_825, quoteCurrency: "USD"),
    ]

    static let accounts = [
        LedgerAccount(account: "Assets:Bank:Daily", openDate: "2024-01-01", closeDate: nil, currency: "CNY", alias: "日常账户", label: "日常账户", group: "cash", active: true),
        LedgerAccount(account: "Assets:Bank:FamilyEducationReserve", openDate: "2024-01-01", closeDate: nil, currency: "CNY", alias: "家庭长期储备与教育基金（含海外留学与应急资金）", label: "家庭长期储备与教育基金", group: "wealth", active: true),
        LedgerAccount(account: "Assets:Investments:IndexFund", openDate: "2024-01-01", closeDate: nil, currency: "CNY", alias: "全球指数基金", label: "全球指数基金", group: "wealth", active: true),
        LedgerAccount(account: "Assets:Cash:USD", openDate: "2024-03-15", closeDate: nil, currency: "USD", alias: "美元备用金", label: "美元备用金", group: "cash", active: true),
        LedgerAccount(account: "Liabilities:CreditCard", openDate: "2024-01-01", closeDate: nil, currency: "CNY", alias: "信用卡", label: "信用卡", group: "credit", active: true),
        LedgerAccount(account: "Expenses:Education:Books", openDate: "2024-01-01", closeDate: nil, currency: "CNY", alias: "图书", label: "图书", group: "expense", active: true),
        LedgerAccount(account: "Expenses:Food:Groceries", openDate: "2024-01-01", closeDate: nil, currency: "CNY", alias: "食材", label: "食材", group: "expense", active: true),
        LedgerAccount(account: "Expenses:Food:Dining", openDate: "2024-01-01", closeDate: nil, currency: "CNY", alias: "餐饮", label: "餐饮", group: "expense", active: true),
    ]

    static let balances = [
        AccountBalance(account: "Assets:Bank:Daily", currency: "CNY", amount: 8_756_432, valuationCurrency: "CNY", valuation: 8_756_432, valuationMissing: false),
        AccountBalance(account: "Assets:Bank:FamilyEducationReserve", currency: "CNY", amount: 128_763_450, valuationCurrency: "CNY", valuation: 128_763_450, valuationMissing: false),
        AccountBalance(account: "Assets:Investments:IndexFund", currency: "CNY", amount: 12_345_678_900, valuationCurrency: "CNY", valuation: 12_345_678_900, valuationMissing: false),
        AccountBalance(account: "Assets:Cash:USD", currency: "USD", amount: 42_875, valuationCurrency: "CNY", valuation: 305_984, valuationMissing: false),
        AccountBalance(account: "Liabilities:CreditCard", currency: "CNY", amount: -289_900, valuationCurrency: "CNY", valuation: -289_900, valuationMissing: false),
    ]

    static let transactions = [
        transaction(date: "2026-08-28", payee: "城市书房", narration: "年度阅读计划", postings: [("Expenses:Education:Books", 32_800, "CNY"), ("Liabilities:CreditCard", -32_800, "CNY")], line: 88, tags: ["learning"]),
        transaction(date: "2026-08-26", payee: "青禾市场", narration: "周末食材", postings: [("Expenses:Food:Groceries", 18_680, "CNY"), ("Assets:Bank:Daily", -18_680, "CNY")], line: 76),
        transaction(date: "2026-08-24", payee: "全球指数基金", narration: "月度定投", postings: [("Assets:Investments:IndexFund", 1_500_000, "CNY"), ("Assets:Bank:Daily", -1_500_000, "CNY")], line: 69, tags: ["investment"]),
        transaction(date: "2026-08-21", payee: "云端出行", narration: "差旅交通", postings: [("Expenses:Transport:Public", 57_600, "CNY"), ("Liabilities:CreditCard", -57_600, "CNY")], line: 61, tags: ["travel", "trip-2026-shanghai"]),
        transaction(date: "2026-08-18", payee: "工资", narration: "八月薪资", postings: [("Assets:Bank:Daily", 4_800_000, "CNY"), ("Income:Salary", -4_800_000, "CNY")], line: 52),
        transaction(date: "2026-08-15", payee: "教育储备", narration: "家庭长期计划转入", postings: [("Assets:Bank:FamilyEducationReserve", 2_000_000, "CNY"), ("Assets:Bank:Daily", -2_000_000, "CNY")], line: 44),
        transaction(date: "2026-08-12", payee: "山岚咖啡", narration: "朋友聚会", postings: [("Expenses:Food:Dining", 23_600, "CNY"), ("Assets:Bank:Daily", -23_600, "CNY")], line: 37, tags: ["trip-2026-shanghai"]),
        transaction(date: "2026-08-09", payee: "房屋租金", narration: "八月房租", postings: [("Expenses:Housing:Rent", 380_000, "CNY"), ("Assets:Bank:Daily", -380_000, "CNY")], line: 29),
        transaction(date: "2026-08-06", payee: "差旅报销", narration: "七月差旅", postings: [("Assets:Bank:Daily", 250_000, "CNY"), ("Income:Reimbursement", -250_000, "CNY")], line: 21, tags: ["reimbursement"]),
        transaction(date: "2026-08-03", payee: "海岸生鲜", narration: "家庭采购", postings: [("Expenses:Food:Groceries", 42_500, "CNY"), ("Liabilities:CreditCard", -42_500, "CNY")], line: 14, tags: ["trip-2026-shanghai"]),
        transaction(date: "2026-07-12", payee: "教育储备", narration: "暑期计划转入", postings: [("Assets:Bank:FamilyEducationReserve", 1_580_000, "CNY"), ("Assets:Bank:Daily", -1_580_000, "CNY")], line: 118),
        transaction(date: "2026-06-18", payee: "教育储备", narration: "家庭奖金转入", postings: [("Assets:Bank:FamilyEducationReserve", 2_360_000, "CNY"), ("Assets:Bank:Daily", -2_360_000, "CNY")], line: 96),
        transaction(date: "2026-05-09", payee: "教育储备", narration: "五月定期转入", postings: [("Assets:Bank:FamilyEducationReserve", 1_260_000, "CNY"), ("Assets:Bank:Daily", -1_260_000, "CNY")], line: 73),
        transaction(date: "2026-04-16", payee: "教育储备", narration: "春季计划转入", postings: [("Assets:Bank:FamilyEducationReserve", 1_880_000, "CNY"), ("Assets:Bank:Daily", -1_880_000, "CNY")], line: 51),
        transaction(date: "2026-03-08", payee: "教育储备", narration: "年度储备启动", postings: [("Assets:Bank:FamilyEducationReserve", 3_420_000, "CNY"), ("Assets:Bank:Daily", -3_420_000, "CNY")], line: 27),
    ] + (ProcessInfo.processInfo.arguments.contains("--pending-ui-testing") ? pendingTransactions : [])

    /// Rows for 待整理, which the preview's own ledger has none of.
    private static let pendingTransactions = [
        transaction(date: "2026-08-27", payee: "街角小店", narration: "", postings: [("Expenses:Unknown", 4_580, "CNY"), ("Assets:Bank:Daily", -4_580, "CNY")], line: 201),
        transaction(date: "2026-08-27", payee: "商户", narration: "", postings: [("Expenses:Food:Dining", 12_900, "CNY"), ("Liabilities:CreditCard", -12_900, "CNY")], line: 202),
        transaction(date: "2026-08-20", payee: "一家名字特别特别长的线上综合生活超市旗舰店", narration: "核对金额", postings: [("Expenses:Food:Groceries", 1_234_567, "CNY"), ("Liabilities:CreditCard", -1_234_567, "CNY")], line: 203, tags: ["待确认"]),
        transaction(date: "2026-08-11", payee: "退回款", narration: "", postings: [("Assets:Bank:Daily", 30_000, "CNY"), ("Income:Unknown", -30_000, "CNY")], line: 204),
    ]

    static let reconciliationRows = [
        LedgerReconciliationRow(
            account: "Assets:Bank:Daily",
            alias: "日常账户",
            label: "日常账户",
            currency: "CNY",
            ledgerBalance: 8_756_432,
            status: "pending",
            lastAssertion: LedgerBalanceAssertion(date: "2026-08-01", account: "Assets:Bank:Daily", amount: 8_000_000, currency: "CNY")
        ),
        LedgerReconciliationRow(
            account: "Assets:Bank:FamilyEducationReserve",
            alias: "家庭长期储备与教育基金",
            label: "家庭长期储备与教育基金",
            currency: "CNY",
            ledgerBalance: 128_763_450,
            status: "asserted",
            lastAssertion: LedgerBalanceAssertion(date: "2026-08-15", account: "Assets:Bank:FamilyEducationReserve", amount: 128_763_450, currency: "CNY")
        ),
        LedgerReconciliationRow(
            account: "Liabilities:CreditCard",
            alias: "信用卡",
            label: "信用卡",
            currency: "CNY",
            ledgerBalance: -289_900,
            status: "pending",
            lastAssertion: nil
        ),
        LedgerReconciliationRow(
            account: "Assets:Cash:USD",
            alias: "美元备用金",
            label: "美元备用金",
            currency: "USD",
            ledgerBalance: 42_875,
            status: "asserted",
            lastAssertion: LedgerBalanceAssertion(date: "2026-08-01", account: "Assets:Cash:USD", amount: 42_875, currency: "USD")
        )
    ]

    static let accountStatuses = [
        LedgerAccountStatus(account: "Assets:Bank:Daily", status: "yellow", lastEntryDate: "2026-08-26", lastEntryType: "transaction", assertionAmount: 8_000_000, computedBalance: 8_000_000,
                            assertionDate: "2026-08-10", assertionCurrency: "CNY", transactionsSince: 5),
        LedgerAccountStatus(account: "Assets:Bank:FamilyEducationReserve", status: "green", lastEntryDate: "2026-08-15", lastEntryType: "balance", assertionAmount: 128_763_450, computedBalance: 128_763_450,
                            assertionDate: "2026-08-16", assertionCurrency: "CNY", transactionsSince: 0),
        LedgerAccountStatus(account: "Liabilities:CreditCard", status: "red", lastEntryDate: "2026-08-28", lastEntryType: "transaction", assertionAmount: -200_000, computedBalance: -203_250,
                            assertionDate: "2026-08-10", assertionCurrency: "CNY", transactionsSince: 2),
        LedgerAccountStatus(account: "Assets:Cash:USD", status: "yellow", lastEntryDate: "2026-08-01", lastEntryType: "transaction", assertionAmount: nil, computedBalance: nil,
                            transactionsSince: 1)
    ]

    /// The preview asserts what its own rows add up to on the status's date,
    /// less the status's difference.
    private static func accountAssertions(account: String, rows: [LedgerAccountDetailRow], base: Int, closing: Int,
                                          start: String, end: String) -> LedgerAccountAssertions {
        guard let status = accountStatuses.first(where: { $0.account == account }), let date = status.assertionDate,
              date <= end else {
            return LedgerAccountAssertions(rows: [], latest: nil, transactionsSince: rows.count, changeSince: 0)
        }
        let computed = rows.last { $0.date < date }?.balance ?? base
        let latest = LedgerCheckedAssertion(date: date, amount: computed - (status.computedBalance ?? 0) + (status.assertionAmount ?? 0),
                                            computedBalance: computed)
        return LedgerAccountAssertions(rows: date >= start ? [latest] : [], latest: latest,
                                       transactionsSince: rows.filter { $0.date >= date && $0.date < end }.count,
                                       changeSince: closing - computed)
    }

    static func reconciliation(start: String, end: String) -> LedgerReconciliationResponse {
        LedgerReconciliationResponse(
            start: start,
            end: end,
            monthPrefix: String(start.prefix(7)),
            rows: reconciliationRows
        )
    }

    static func reconcile(request: LedgerReconcileRequest) -> LedgerReconciliationResult {
        let actual = Int((Double(request.actualAmount) ?? 0) * 100)
        let ledgerBal = balances.first(where: { $0.account == request.account })?.amount ?? 0
        let diff = actual - ledgerBal
        return LedgerReconciliationResult(
            ok: true,
            ledgerBalance: ledgerBal,
            actual: actual,
            diff: diff,
            beanText: "\(request.balanceDate) balance \(request.account) \(request.actualAmount) CNY"
        )
    }

    static let importDocuments = [
        LedgerImportDocument(
            path: "transactions/2026/documents/imports/ccb-credit-2026-08.eml",
            name: "ccb-credit-2026-08.eml",
            year: "2026",
            ext: ".eml",
            provider: "ccb-credit",
            dateStart: "2026-08-01",
            dateEnd: "2026-08-31",
            size: 212_480,
            modTime: "2026-09-01T08:00:00Z"
        ),
        LedgerImportDocument(
            path: "transactions/2026/documents/imports/alipay-2026-08.csv",
            name: "alipay-2026-08.csv",
            year: "2026",
            ext: ".csv",
            provider: "alipay",
            dateStart: "2026-08-01",
            dateEnd: "2026-08-28",
            size: 184_320,
            modTime: "2026-08-29T08:00:00Z"
        ),
        LedgerImportDocument(
            path: "transactions/2026/documents/imports/wechat-2026-08.xlsx",
            name: "wechat-2026-08.xlsx",
            year: "2026",
            ext: ".xlsx",
            provider: "wechat",
            dateStart: "2026-08-01",
            dateEnd: "2026-08-25",
            size: 96_420,
            modTime: "2026-08-26T09:12:00Z"
        ),
        LedgerImportDocument(
            path: "transactions/2026/documents/imports/cmb-2026-07.pdf",
            name: "cmb-2026-07.pdf",
            year: "2026",
            ext: ".pdf",
            provider: "cmb",
            dateStart: "2026-07-01",
            dateEnd: "2026-07-31",
            size: 428_910,
            modTime: "2026-08-03T07:30:00Z"
        ),
        LedgerImportDocument(
            path: "transactions/2026/documents/imports/alipay-2026-07.csv",
            name: "alipay-2026-07.csv",
            year: "2026",
            ext: ".csv",
            provider: "alipay",
            dateStart: "2026-07-01",
            dateEnd: "2026-07-31",
            size: 172_840,
            modTime: "2026-08-01T08:00:00Z"
        ),
    ]

    static let importProviders = [
        LedgerImportProviderInfo(
            id: "alipay",
            label: "支付宝",
            detail: "CSV 账单，支持基金补差选项",
            extensions: [".csv"],
            accept: ".csv",
            engine: "deg-module"
        ),
        LedgerImportProviderInfo(
            id: "wechat",
            label: "微信支付",
            detail: "微信支付导出的明细表",
            extensions: [".xlsx", ".xls"],
            accept: ".xlsx,.xls",
            engine: "deg-module"
        ),
        LedgerImportProviderInfo(
            id: "cmb",
            label: "招商银行信用卡",
            detail: "信用卡 PDF 或已转换 CSV",
            extensions: [".pdf", ".csv"],
            accept: ".pdf,.csv",
            engine: "deg-module"
        ),
        LedgerImportProviderInfo(
            id: "gmail-auto",
            label: "Gmail 自动账单",
            detail: "自动同步邮件账单",
            extensions: [".eml"],
            accept: ".eml",
            engine: "gmail"
        ),
    ]

    static let gmailReadyPendingImport = LedgerGmailPendingImport(
        id: "safe-gmail-ready",
        importID: "safe-gmail-import",
        messageID: "safe-message-ready",
        threadID: "safe-thread-ready",
        sender: "statement@example.com",
        subject: "八月信用卡电子账单",
        receivedAt: "2026-08-31T14:20:00Z",
        filename: "statement-2026-08.xlsx",
        provider: "wechat",
        candidateCount: 2,
        status: "ready",
        error: nil,
        createdAt: "2026-08-31T14:20:00Z",
        updatedAt: "2026-08-31T14:30:00Z"
    )

    static let gmailPendingImports = [
        gmailReadyPendingImport,
        LedgerGmailPendingImport(
            id: "safe-gmail-failed",
            importID: "safe-gmail-failed-import",
            messageID: "safe-message-failed",
            threadID: nil,
            sender: "alerts@example.com",
            subject: "待重试账单",
            receivedAt: "2026-08-30T09:00:00Z",
            filename: "failed-statement.pdf",
            provider: nil,
            candidateCount: 0,
            status: "failed",
            error: "附件暂时无法下载，可重新处理或忽略。",
            createdAt: "2026-08-30T09:00:00Z",
            updatedAt: "2026-08-30T09:01:00Z"
        ),
    ]

    static func importPreview(filename: String, provider: String) -> LedgerImportPreview {
        let resolvedProvider = LedgerImportChannelRegistry.current.channel(provider) == nil ? "wechat" : provider
        let entries = [
            LedgerImportEntry(
                id: "safe-import-1",
                date: "2026-08-28",
                flag: "*",
                payee: "城市书房",
                narration: "年度阅读计划",
                source: "wechat",
                orderID: "safe-order-1",
                merchantID: nil,
                payTime: "2026-08-28 20:16:00",
                method: "零钱",
                transactionType: "支出",
                status: "支付成功",
                type: nil,
                categoryAccount: "Expenses:Education:Books",
                fundingAccount: "Assets:Bank:Daily",
                amount: 328,
                currency: "CNY",
                tags: ["learning"],
                metadata: ["orderId": "safe-order-1"],
                postings: [
                    LedgerImportPosting(account: "Expenses:Education:Books", amount: "328.00", currency: "CNY", priceKind: nil, priceAmount: nil, priceCurrency: nil),
                    LedgerImportPosting(account: "Assets:Bank:Daily", amount: "-328.00", currency: "CNY", priceKind: nil, priceAmount: nil, priceCurrency: nil),
                ]
            ),
            LedgerImportEntry(
                id: "safe-import-2",
                date: "2026-08-30",
                flag: "*",
                payee: "青禾市场",
                narration: "周末食材",
                source: "wechat",
                orderID: "safe-order-2",
                merchantID: nil,
                payTime: "2026-08-30 11:42:00",
                method: "银行卡",
                transactionType: "支出",
                status: "支付成功",
                type: nil,
                categoryAccount: "Expenses:Food:Groceries",
                fundingAccount: "Liabilities:CreditCard",
                amount: 186.8,
                currency: "CNY",
                metadata: ["orderId": "safe-order-2"],
                postings: [
                    LedgerImportPosting(account: "Expenses:Food:Groceries", amount: "186.80", currency: "CNY", priceKind: nil, priceAmount: nil, priceCurrency: nil),
                    LedgerImportPosting(account: "Liabilities:CreditCard", amount: "-186.80", currency: "CNY", priceKind: nil, priceAmount: nil, priceCurrency: nil),
                ]
            ),
        ]
        return LedgerImportPreview(
            importID: "safe-import-preview",
            provider: resolvedProvider,
            providerDetection: LedgerImportProviderDetection(
                provider: resolvedProvider,
                reason: "文件结构与微信支付账单一致",
                confidence: "high"
            ),
            originalFilename: filename,
            dedupReport: "生成 3 条，跳过 1 条已存在，待写入 2 条。",
            entries: entries,
            candidateCount: entries.count,
            rawRowCount: 4,
            filteredRowCount: 3,
            generatedCount: 3,
            excludedRowCount: 1,
            skippedDuplicateCount: 1,
            dateStart: "2026-08-01",
            dateEnd: "2026-08-30",
            warnings: ["已跳过 1 条重复交易。"]
        )
    }

    /// The sample transactions before August carry no spending, so those months
    /// take fixed totals, like the hand-written net-worth series beside them.
    private static let earlierMonthExpenses = [
        "2026-03": 612_040, "2026-04": 734_800, "2026-05": 518_650, "2026-06": 890_230, "2026-07": 645_510,
    ]

    /// Mirrors the server's window: up to twelve months ending at the month of
    /// the period's last day (or today's, if earlier), from the first sample month.
    private static func monthlyExpenseTrend(end: String, today: String, valuationCurrency: String) -> [LedgerMonthlyExpensePoint] {
        let calendar = LedgerDateRange.calendar
        guard let first = transactions.map(\.date).min().flatMap({ LedgerDateRange.parse(String($0.prefix(7)) + "-01") }),
              let lastDay = LedgerDateRange.parse(end).flatMap({ calendar.date(byAdding: .day, value: -1, to: $0) })
        else { return [] }
        let anchor = LedgerDateRange.parse(today).map { min($0, lastDay) } ?? lastDay
        guard let anchorMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: anchor)) else { return [] }
        let months = (0..<12).reversed().compactMap { calendar.date(byAdding: .month, value: -$0, to: anchorMonth) }.filter { $0 >= first }
        return months.map { month in
            let key = String(LedgerDateRange.format(month).prefix(7))
            let expenseCNY = (earlierMonthExpenses[key] ?? 0) + transactions.filter { $0.date.hasPrefix(key) }.reduce(0) { total, transaction in
                total + transaction.postings.filter { $0.account.hasPrefix("Expenses:") }.reduce(0) { $0 + $1.amount }
            }
            return LedgerMonthlyExpensePoint(month: key, expense: converted(expenseCNY, from: "CNY", to: valuationCurrency) ?? 0)
        }
    }

    static func bootstrap(
        start: String,
        end: String,
        today: String,
        valuationCurrency rawValuationCurrency: String
    ) -> LedgerBootstrap {
        let requested = rawValuationCurrency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let valuationCurrency = commodities.contains(requested) ? requested : "CNY"
        let visible = transactions.filter { $0.date >= start && $0.date < end }
        let incomeCNY = visible.reduce(0) { total, transaction in
            total + transaction.postings.filter { $0.account.hasPrefix("Income:") }.reduce(0) { $0 + max(0, -$1.amount) }
        }
        let expenseCNY = max(0, visible.reduce(0) { total, transaction in
            total + transaction.postings.filter { $0.account.hasPrefix("Expenses:") }.reduce(0) { $0 + $1.amount }
        })
        let income = converted(incomeCNY, from: "CNY", to: valuationCurrency) ?? 0
        let expense = converted(expenseCNY, from: "CNY", to: valuationCurrency) ?? 0
        let comparisons = periodComparisons(
            start: start,
            end: end,
            today: today,
            valuationCurrency: valuationCurrency,
            income: income,
            expense: expense,
            currentAvailable: !visible.isEmpty
        )
        let valuedBalances = balances.map { balance in
            let valuation = converted(balance.amount, from: balance.currency, to: valuationCurrency)
            let changes = transactions.flatMap { transaction in
                transaction.postings
                    .filter { $0.account == balance.account && ($0.currency ?? "CNY") == balance.currency }
                    .map { (transaction.date, $0.amount) }
            }
            let baseAmount = balance.amount - changes.reduce(0) { $0 + $1.1 }
            let openingAmount = baseAmount + changes.filter { $0.0 < start }.reduce(0) { $0 + $1.1 }
            let closingAmount = baseAmount + changes.filter { $0.0 < end }.reduce(0) { $0 + $1.1 }
            let openingValuation = converted(openingAmount, from: balance.currency, to: valuationCurrency)
            let closingValuation = converted(closingAmount, from: balance.currency, to: valuationCurrency)
            return AccountBalance(
                account: balance.account,
                currency: balance.currency,
                amount: balance.amount,
                valuationCurrency: valuationCurrency,
                valuation: valuation ?? 0,
                valuationMissing: valuation == nil,
                openingAmount: openingAmount,
                closingAmount: closingAmount,
                periodChange: closingAmount - openingAmount,
                openingValuation: openingValuation ?? 0,
                closingValuation: closingValuation ?? 0,
                periodValuationChange: (closingValuation ?? 0) - (openingValuation ?? 0),
                periodValuationMissing: openingValuation == nil || closingValuation == nil,
                periodAvailable: true
            )
        }
        let netWorthRows = dashboard(start: start, end: end, valuationCurrency: valuationCurrency).netWorthSeries
        // The dashboard series is month-labelled; the accounts trend needs real
        // days so its 1月…全部 windows can cut it. Reuse the same points on their
        // month ends instead of inventing a second history.
        let netWorthTrend = netWorthRows.compactMap { row -> LedgerNetWorthPoint? in
            guard let month = LedgerDateRange.parse(row.date + "-01"),
                  let monthEnd = LedgerDateRange.calendar.date(byAdding: DateComponents(month: 1, day: -1), to: month)
            else { return nil }
            return LedgerNetWorthPoint(date: LedgerDateRange.format(monthEnd),
                assets: row.assets, liabilities: row.liabilities, netWorth: row.netWorth)
        }
        let monthlyExpenseTrend = monthlyExpenseTrend(end: end, today: today, valuationCurrency: valuationCurrency)
        let latest = netWorthRows.last
        let previous = netWorthRows.dropLast().last
        let monthChange = latest.flatMap { latest in previous.map { latest.netWorth - $0.netWorth } }
        let emptyDelta = LedgerNetWorthDelta(baseline: nil, change: nil, changeRatio: nil)
        let statement = incomeStatement(start: start, end: end, valuationCurrency: valuationCurrency)
        // One card, owed what its balance row says; the bill cycle containing
        // previewNow (2026-08-31) at the server's default days 18 and 5.
        let creditCards = accounts.filter { $0.group == "credit" }.map { account in
            LedgerCreditCard(account: account.account, alias: account.alias, label: account.label,
                outstanding: max(0, -(valuedBalances.first { $0.account == account.account }?.valuation ?? 0)),
                periodSpend: statement.topPaymentAccounts.first { $0.account == account.account }?.amount ?? 0,
                billCycleSpend: 32_800, statementDate: "2026-09-18", dueDate: "2026-10-05")
        }
        return LedgerBootstrap(
            start: start,
            end: end,
            summary: LedgerSummary(currency: valuationCurrency, income: income, expense: expense, net: income - expense),
            comparisons: comparisons,
            accountBalances: valuedBalances,
            netWorthHistory: netWorthRows,
            netWorthTrend: netWorthTrend,
            monthlyExpenseTrend: monthlyExpenseTrend,
            monthEndNetWorth: netWorthRows,
            netWorthWindows: LedgerNetWorthWindows(
                latest: latest,
                previousMonthEnd: previous,
                monthChange: monthChange,
                sixMonth: emptyDelta,
                twelveMonth: emptyDelta
            ),
            creditCards: creditCards,
            transactions: visible,
            reconciliationRows: reconciliationRows,
            accounts: accounts,
            commodities: commodities,
            prices: prices,
            valuationCurrency: valuationCurrency,
            incomeStatement: LedgerPeriodIncomeStatement(income: statement.income, totalIncome: statement.totalIncome,
                                                         topPayees: statement.topPayees),
            accountStatuses: accountStatuses,
            sensitiveUnlocked: true
        )
    }

    private static func periodComparisons(
        start: String,
        end: String,
        today: String,
        valuationCurrency: String,
        income: Int,
        expense: Int,
        currentAvailable: Bool
    ) -> LedgerPeriodComparisons? {
        guard let startDate = previewDate(start),
              previewCalendar.component(.day, from: startDate) == 1,
              let expectedEnd = previewCalendar.date(byAdding: .month, value: 1, to: startDate),
              previewDateString(expectedEnd) == end,
              let exclusiveEnd = previewDate(end),
              let fullCurrentEnd = previewCalendar.date(byAdding: .day, value: -1, to: exclusiveEnd),
              let monthStart = previewCalendar.date(byAdding: .month, value: -1, to: startDate),
              let yearStart = previewCalendar.date(byAdding: .year, value: -1, to: startDate) else {
            return nil
        }

        let todayDate = previewDate(today)
        let currentEnd: Date
        if let todayDate, todayDate >= startDate, todayDate < exclusiveEnd {
            currentEnd = todayDate
        } else {
            currentEnd = fullCurrentEnd
        }
        let correspondingDay = previewCalendar.component(.day, from: currentEnd)
        let currentRange = LedgerComparisonDateRange(start: start, end: previewDateString(currentEnd))
        let monthRange = comparisonRange(start: monthStart, correspondingDay: correspondingDay)
        let yearRange = comparisonRange(start: yearStart, correspondingDay: correspondingDay)

        func value(_ amount: Int) -> Int {
            converted(amount, from: "CNY", to: valuationCurrency) ?? 0
        }

        func comparison(
            current: Int?,
            baseline: Int?,
            baselineRange: LedgerComparisonDateRange
        ) -> LedgerPeriodComparison {
            let delta = current.flatMap { currentValue in
                baseline.map { currentValue - $0 }
            }
            let percentage = delta.flatMap { deltaValue in
                baseline.flatMap { baselineValue in
                    baselineValue == 0 ? nil : Double(deltaValue) / Double(abs(baselineValue))
                }
            }
            return LedgerPeriodComparison(
                currentRange: currentRange,
                baselineRange: baselineRange,
                current: current,
                baseline: baseline,
                delta: delta,
                percentage: percentage
            )
        }

        let currentIncome = currentAvailable ? income : nil
        let currentExpense = currentAvailable ? expense : nil
        let knownAugust = start == "2026-08-01"

        return LedgerPeriodComparisons(
            income: LedgerMetricPeriodComparisons(
                monthOverMonth: comparison(
                    current: currentIncome,
                    baseline: knownAugust ? value(4_820_000) : nil,
                    baselineRange: monthRange
                ),
                yearOverYear: comparison(
                    current: currentIncome,
                    baseline: knownAugust ? value(4_450_000) : nil,
                    baselineRange: yearRange
                )
            ),
            expense: LedgerMetricPeriodComparisons(
                monthOverMonth: comparison(
                    current: currentExpense,
                    baseline: knownAugust ? value(628_000) : nil,
                    baselineRange: monthRange
                ),
                yearOverYear: comparison(
                    current: currentExpense,
                    baseline: knownAugust ? value(610_000) : nil,
                    baselineRange: yearRange
                )
            ),
            totalAssets: nil
        )
    }

    private static func comparisonRange(
        start: Date,
        correspondingDay: Int
    ) -> LedgerComparisonDateRange {
        let lastDay = previewCalendar.range(of: .day, in: .month, for: start)?.count ?? correspondingDay
        let endDay = min(correspondingDay, lastDay)
        let end = previewCalendar.date(bySetting: .day, value: endDay, of: start) ?? start
        return LedgerComparisonDateRange(start: previewDateString(start), end: previewDateString(end))
    }

    private static var previewCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private static func previewDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = previewCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = previewCalendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }

    private static func previewDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = previewCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = previewCalendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func converted(_ amount: Int, from currency: String, to valuationCurrency: String) -> Int? {
        CurrencyAnalysis.latestRate(currency: currency, targetCurrency: valuationCurrency, prices: prices)
            .map { Int((Double(amount) * $0.rate).rounded()) }
    }

    static func accountDetail(account: String, currency: String, start: String, end: String) -> LedgerAccountDetail {
        let metadata = accounts.first { $0.account == account }
        let balance = balances.first { $0.account == account && $0.currency == currency }
        let matching = transactions
            .sorted { $0.date < $1.date }
            .compactMap { transaction -> (LedgerTransaction, Int)? in
                guard let posting = transaction.postings.first(where: {
                    $0.account == account && ($0.currency ?? "CNY") == currency
                }) else { return nil }
                return (transaction, posting.amount)
            }
        let currentBalance = balance?.amount ?? 0
        var runningBalance = currentBalance - matching.reduce(0) { $0 + $1.1 }
        let allRows = matching.map { transaction, change in
            runningBalance += change
            return LedgerAccountDetailRow(
                date: transaction.date,
                payee: transaction.payee,
                narration: transaction.narration,
                change: change,
                balance: runningBalance,
                transaction: transaction
            )
        }
        let openingBalance = allRows.last(where: { $0.date < start })?.balance ?? 0
        let closingBalance = allRows.last(where: { $0.date < end })?.balance ?? 0
        let rows = allRows.filter { $0.date >= start && $0.date < end }
        return LedgerAccountDetail(
            account: account,
            label: metadata?.label ?? account,
            alias: metadata?.alias,
            group: metadata?.group ?? "asset",
            active: metadata?.active ?? true,
            currency: currency,
            currentBalance: currentBalance,
            rows: rows,
            start: start,
            end: end,
            openingBalance: openingBalance,
            closingBalance: closingBalance,
            periodChange: closingBalance - openingBalance,
            assertions: accountAssertions(account: account, rows: allRows, base: allRows.first.map { $0.balance - $0.change } ?? currentBalance,
                                          closing: closingBalance, start: start, end: end)
        )
    }

    static func dashboard(start: String, end: String, valuationCurrency rawValuationCurrency: String) -> LedgerDashboard {
        let valuationCurrency = normalizedValuationCurrency(rawValuationCurrency)
        let fx = CurrencyAnalysis.latestRate(currency: "CNY", targetCurrency: valuationCurrency, prices: prices)?.rate ?? 0
        func value(_ amount: Int) -> Int { Int((Double(amount) * fx).rounded()) }
        return LedgerDashboard(
            start: start,
            end: end,
            currency: valuationCurrency,
            kpis: LedgerDashboardKPI(
                assets: value(1_415_200_366),
                liabilities: value(289_900),
                netWorth: value(1_414_910_466),
                income: value(5_050_000),
                expense: value(555_180),
                net: value(4_494_820),
                savingsRate: 0.8901
            ),
            netWorthSeries: [
                LedgerNetWorthPoint(date: "2026-03", assets: value(1_218_400_000), liabilities: value(342_800), netWorth: value(1_218_057_200)),
                LedgerNetWorthPoint(date: "2026-04", assets: value(1_267_900_000), liabilities: value(318_600), netWorth: value(1_267_581_400)),
                LedgerNetWorthPoint(date: "2026-05", assets: value(1_301_500_000), liabilities: value(301_200), netWorth: value(1_301_198_800)),
                LedgerNetWorthPoint(date: "2026-06", assets: value(1_344_700_000), liabilities: value(295_700), netWorth: value(1_344_404_300)),
                LedgerNetWorthPoint(date: "2026-07", assets: value(1_376_800_000), liabilities: value(310_400), netWorth: value(1_376_489_600)),
                LedgerNetWorthPoint(date: "2026-08", assets: value(1_415_200_366), liabilities: value(289_900), netWorth: value(1_414_910_466)),
            ],
            // A one-month range buckets by day on the server ("08-01"…).
            cashflowSeries: (1...31).map { day in
                let income = day == 10 ? 5_000_000 : (day % 9 == 0 ? 12_000 : 0)
                let expense = 8_000 + (day * 3_517) % 31_000
                return LedgerCashflowPoint(month: String(format: "08-%02d", day), income: value(income),
                    expense: value(expense), net: value(income - expense))
            },
            categorySeries: [
                LedgerCategorySeries(account: "Expenses:Housing", alias: "居住", label: "居住", total: value(380_000), values: []),
                LedgerCategorySeries(account: "Expenses:Education", alias: "教育", label: "教育", total: value(32_800), values: []),
                LedgerCategorySeries(account: "Expenses:Food", alias: "餐饮", label: "餐饮", total: value(84_780), values: []),
                LedgerCategorySeries(account: "Expenses:Transport", alias: "交通", label: "交通", total: value(57_600), values: []),
            ],
            topPayees: [
                LedgerPayeeAnalytics(payee: "房屋租金", amount: value(380_000), txCount: 1),
                LedgerPayeeAnalytics(payee: "云端出行", amount: value(57_600), txCount: 1),
            ],
            topPaymentAccounts: [
                LedgerAccountAnalytics(account: "Assets:Bank:Daily", alias: "日常账户", label: "日常账户", amount: value(445_780), txCount: 5),
            ],
            anomalies: [
                LedgerDashboardAnomaly(date: "2026-08-28", payee: "城市书房", narration: "年度阅读计划", account: "Expenses:Education:Books", amount: value(32_800), source: "transactions/2026/08.bean:88"),
            ]
        )
    }

    static func incomeStatement(start: String, end: String, valuationCurrency rawValuationCurrency: String) -> LedgerIncomeStatement {
        let valuationCurrency = normalizedValuationCurrency(rawValuationCurrency)
        let fx = CurrencyAnalysis.latestRate(currency: "CNY", targetCurrency: valuationCurrency, prices: prices)?.rate ?? 0
        func value(_ amount: Int) -> Int { Int((Double(amount) * fx).rounded()) }
        return LedgerIncomeStatement(
            start: start,
            end: end,
            income: [
                LedgerIncomeNode(account: "Income:Salary", alias: "工资", label: "工资", amount: value(4_800_000), children: [], depth: 0, txCount: 1),
                LedgerIncomeNode(account: "Income:Reimbursement", alias: "报销", label: "报销", amount: value(250_000), children: [], depth: 0, txCount: 1),
            ],
            expense: [
                LedgerIncomeNode(account: "Expenses:Housing", alias: "居住", label: "居住", amount: value(380_000), children: [], depth: 0, txCount: 1),
                LedgerIncomeNode(account: "Expenses:Food", alias: "餐饮", label: "餐饮", amount: value(84_780), children: [], depth: 0, txCount: 3),
                LedgerIncomeNode(account: "Expenses:Transport", alias: "交通", label: "交通", amount: value(57_600), children: [], depth: 0, txCount: 1),
                LedgerIncomeNode(account: "Expenses:Education", alias: "教育", label: "教育", amount: value(32_800), children: [], depth: 0, txCount: 1),
            ],
            totalIncome: value(5_050_000),
            totalExpense: value(555_180),
            // Mirrors the `expense` nodes above and the August transactions, so
            // 支出构成 sums to totalExpense and its shares match 概览 (68.4%, not 68.5%).
            expenseAnalytics: [
                LedgerExpenseCategoryAnalytics(
                    account: "Expenses:Housing",
                    alias: "居住",
                    label: "居住",
                    amount: value(380_000),
                    txCount: 1,
                    share: 0.684463,
                    previousAmount: value(380_000),
                    changeRatio: 0,
                    topPayees: [LedgerPayeeAnalytics(payee: "房屋租金", amount: value(380_000), txCount: 1)]
                ),
                LedgerExpenseCategoryAnalytics(
                    account: "Expenses:Food",
                    alias: "餐饮",
                    label: "餐饮",
                    amount: value(84_780),
                    txCount: 3,
                    share: 0.152708,
                    previousAmount: 0,
                    changeRatio: nil,
                    topPayees: [LedgerPayeeAnalytics(payee: "海岸生鲜", amount: value(42_500), txCount: 1), LedgerPayeeAnalytics(payee: "山岚咖啡", amount: value(23_600), txCount: 1), LedgerPayeeAnalytics(payee: "青禾市场", amount: value(18_680), txCount: 1)]
                ),
                LedgerExpenseCategoryAnalytics(
                    account: "Expenses:Transport",
                    alias: "交通",
                    label: "交通",
                    amount: value(57_600),
                    txCount: 1,
                    share: 0.103750,
                    previousAmount: 0,
                    changeRatio: nil,
                    topPayees: [LedgerPayeeAnalytics(payee: "云端出行", amount: value(57_600), txCount: 1)]
                ),
                LedgerExpenseCategoryAnalytics(
                    account: "Expenses:Education",
                    alias: "教育",
                    label: "教育",
                    amount: value(32_800),
                    txCount: 1,
                    share: 0.059080,
                    previousAmount: 0,
                    changeRatio: nil,
                    topPayees: [LedgerPayeeAnalytics(payee: "城市书房", amount: value(32_800), txCount: 1)]
                ),
            ],
            topPayees: [
                LedgerPayeeAnalytics(payee: "房屋租金", amount: value(380_000), txCount: 1),
                LedgerPayeeAnalytics(payee: "云端出行", amount: value(57_600), txCount: 1),
                LedgerPayeeAnalytics(payee: "海岸生鲜", amount: value(42_500), txCount: 1),
                LedgerPayeeAnalytics(payee: "城市书房", amount: value(32_800), txCount: 1),
                LedgerPayeeAnalytics(payee: "山岚咖啡", amount: value(23_600), txCount: 1),
                LedgerPayeeAnalytics(payee: "青禾市场", amount: value(18_680), txCount: 1),
            ],
            topPaymentAccounts: [
                LedgerAccountAnalytics(account: "Assets:Bank:Daily", alias: "日常账户", label: "日常账户", amount: value(422_280), txCount: 3),
                LedgerAccountAnalytics(account: "Liabilities:CreditCard", alias: "信用卡", label: "信用卡", amount: value(132_900), txCount: 3),
            ],
            netIncome: value(4_494_820),
            valuationCurrency: valuationCurrency
        )
    }

    private static func normalizedValuationCurrency(_ raw: String) -> String {
        let requested = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return commodities.contains(requested) ? requested : "CNY"
    }

    /// Invented holdings in two currencies, with one that has no exchange rate.
    static func portfolio(valuationCurrency: String, today: String) -> LedgerPortfolio {
        let currency = normalizedValuationCurrency(valuationCurrency)
        let end = LedgerDateRange.parse(today) ?? Date()
        func day(_ daysAgo: Int) -> String {
            LedgerDateRange.format(LedgerDateRange.calendar.date(byAdding: .day, value: -daysAgo, to: end) ?? end)
        }
        // Rates into CNY; anything else falls back to one to one.
        let toCNY = ["CNY": 1.0, "USD": 7.02]
        func rate(_ from: String) -> Double { (toCNY[from] ?? 1) / (toCNY[currency] ?? 1) }

        func asset(_ commodity: String, _ name: String, in priced: String, quantity: Double, price: Double, bought: Double,
                   boughtRate: Double, account: String, label: String, valued: Bool = true) -> LedgerPortfolioAsset {
            let (now, then) = (rate(priced), rate(priced) * boughtRate)
            let nativeValue = Int((quantity * price * 100).rounded()), nativeCost = Int((quantity * bought * 100).rounded())
            let value = Int((Double(nativeValue) * now).rounded()), cost = Int((Double(nativeCost) * then).rounded())
            let priceGain = Int((Double(nativeValue - nativeCost) * now).rounded())
            let figures = LedgerPortfolioFigures(
                quantity: quantity, nativeValue: nativeValue, nativeCost: nativeCost, value: valued ? value : nil,
                cost: valued ? cost : nil, gain: valued ? value - cost : nil, priceGain: valued ? priceGain : nil,
                fxGain: valued ? value - cost - priceGain : nil)
            return LedgerPortfolioAsset(
                figures: figures, commodity: commodity, name: name,
                price: LedgerPortfolioQuote(date: today, amount: price, currency: priced), missing: valued ? nil : .rate,
                realized: nil, closedAt: nil,
                positions: [LedgerPortfolioPosition(figures: figures, account: account, label: label)],
                lots: [LedgerPortfolioLot(figures: figures, date: day(300), account: account, label: label,
                                          unitCost: bought, costCurrency: priced)],
                priceHistory: (0...52).map { week in
                    let part = Double(week) / 52
                    let wave = week == 52 ? 0 : sin(part * 19) * 0.03
                    return LedgerPortfolioPrice(date: day((52 - week) * 7), amount: bought + (price - bought) * part + price * wave)
                })
        }
        let valued = [
            asset("VT", "全球股票指数", in: "USD", quantity: 823.47, price: 117.37, bought: 98.34, boughtRate: 1.02,
                  account: "Assets:Broker:Overseas", label: "海外券商"),
            asset("BND", "全球债券指数", in: "USD", quantity: 695.18, price: 73.42, bought: 74.6, boughtRate: 1.02,
                  account: "Assets:Broker:Overseas", label: "海外券商"),
            asset("FUND300", "宽基指数基金", in: "CNY", quantity: 86_000, price: 1.62, bought: 1.48, boughtRate: 1,
                  account: "Assets:Broker:Domestic", label: "国内基金"),
        ].sorted { ($0.figures.value ?? 0) > ($1.figures.value ?? 0) }
        let value = valued.reduce(0) { $0 + ($1.figures.value ?? 0) }, cost = valued.reduce(0) { $0 + ($1.figures.cost ?? 0) }
        let priceGain = valued.reduce(0) { $0 + ($1.figures.priceGain ?? 0) }
        return LedgerPortfolio(
            currency: currency, currencies: [currency] + ["CNY", "USD"].filter { $0 != currency }, pricedAt: today,
            rates: ["CNY", "USD"].filter { $0 != currency }.map { LedgerPortfolioRate(currency: $0, rate: rate($0), date: today) },
            totals: LedgerPortfolioTotals(value: value, cost: cost, gain: value - cost, priceGain: priceGain,
                                          fxGain: value - cost - priceGain, realized: Int(286_400 * rate("CNY")), unvalued: 1, costMissing: 0),
            holdings: valued + [asset("JPFUND", "日本股票基金", in: "JPY", quantity: 320, price: 2_140, bought: 1_980, boughtRate: 1,
                                      account: "Assets:Broker:Overseas", label: "海外券商", valued: false)],
            closed: [],
            history: (0...52).map { week in
                let part = Double(week) / 52
                let put = Double(cost) * (week < 13 ? 0.6 : week < 30 ? 0.8 : 1)
                let gain = Double(value - cost) * part + (week == 52 ? 0 : sin(part * 23) * put * 0.035)
                return LedgerPortfolioPoint(date: day((52 - week) * 7), value: Int(put + gain), gain: Int(gain))
            })
    }

    static func bqlResult(query: String, valuationCurrency: String) -> BQLResult {
        BQLResult(
            columns: [
                BQLColumn(name: "month", type: "date"),
                BQLColumn(name: "account", type: "string"),
                BQLColumn(name: "total", type: "money"),
            ],
            rows: [
                [.string("2026-08"), .string("Expenses:Housing:Rent"), .number(380_000)],
                [.string("2026-08"), .string("Expenses:Food:Groceries"), .number(61_180)],
                [.string("2026-08"), .string("Expenses:Transport:Public"), .number(57_600)],
                [.string("2026-08"), .string("Expenses:Education:Books"), .number(32_800)],
            ],
            query: query,
            warnings: ["安全预览使用确定性示例数据"],
            valuationCurrency: valuationCurrency,
            limit: 100,
            rowCount: 4
        )
    }

    private static func transaction(
        date: String,
        payee: String,
        narration: String,
        postings: [(String, Int, String)],
        line: Int,
        tags: [String]? = nil
    ) -> LedgerTransaction {
        let editablePostings = postings.map {
            LedgerTransactionEntryPosting(
                account: $0.0,
                amount: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double($0.1) / 100),
                currency: $0.2
            )
        }
        return LedgerTransaction(
            date: date,
            payee: payee,
            narration: narration,
            tags: tags,
            postings: postings.map { LedgerPosting(account: $0.0, amount: $0.1, currency: $0.2) },
            editableEntry: LedgerTransactionEntry(
                date: date,
                payee: payee,
                narration: narration,
                metadata: [:],
                tags: tags ?? [],
                postings: editablePostings
            ),
            source: TransactionSource(file: "transactions/2026/08.bean", line: line, hash: "safe-preview-\(line)", gitSHA: "preview")
        )
    }
}
#endif
