import Foundation
import Combine
#if canImport(WidgetKit)
import WidgetKit
#endif
#if canImport(UIKit)
import UIKit
#endif

enum LedgerLockInterval: Int, CaseIterable, Equatable, Sendable, Identifiable {
    case immediately = 0
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case thirtyMinutes = 1_800

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .immediately: String(localized: "立即")
        case .oneMinute: String(localized: "1 分钟")
        case .fiveMinutes: String(localized: "5 分钟")
        case .fifteenMinutes: String(localized: "15 分钟")
        case .thirtyMinutes: String(localized: "30 分钟")
        }
    }
}

enum LedgerTransactionMutationPhase: Equatable, Sendable {
    case pending
    case confirmed
    case failed(String)

    var blocksFurtherWrites: Bool {
        switch self {
        case .pending, .confirmed: true
        case .failed: false
        }
    }
}

enum LedgerTransactionMutationError: LocalizedError, Equatable {
    case sourceUnavailable
    case alreadyInProgress

    var errorDescription: String? {
        switch self {
        case .sourceUnavailable:
            String(localized: "找不到这笔交易的最新账本来源，请刷新后重试。")
        case .alreadyInProgress:
            String(localized: "这笔交易正在由服务器确认，请等待同步完成后再试。")
        }
    }
}

enum LedgerTransactionResolution: Equatable {
    case visible(LedgerTransaction)
    case unloaded // Local absence from a UI window is not evidence of deletion.
    case unavailable
}

private struct LedgerTransactionMutation {
    enum Kind {
        case edit(LedgerTransactionEntry)
        case addTags([String])
        case delete
    }

    let operationID: UUID
    let original: LedgerTransaction
    let projected: LedgerTransaction
    let kind: Kind
    var phase: LedgerTransactionMutationPhase
    var commitReceipt: LocalLedgerRepository.TransactionCommitReceipt? = nil
}

@MainActor
final class LedgerSession: ObservableObject {
    nonisolated static let passkeyRelyingPartyID = "beancount.borry.org"
    /// Native passkeys need the `webcredentials:` associated domain, which only
    /// the retired remote server login used. The local-only app ships without
    /// Associated Domains, so the native ceremony stays off.
    nonisolated static var nativePasskeyEnabledForCurrentBuild: Bool { false }

    enum Phase: Equatable {
        case configuration
        case checking
        case locked(authenticated: Bool)
        case ready
    }

    @Published private(set) var phase: Phase {
        didSet { if phase == .ready, oldValue != .ready { updateDiskFolderWatching() } }
    }
    @Published private(set) var ledger: LedgerBootstrap? { didSet { overviewGeneration &+= 1 } }
    @Published private(set) var localOverviewCategories: LedgerOverviewCategories? { didSet { overviewGeneration &+= 1 } }
    /// Counts changes to what 概览 is drawn from (the ledger and its local
    /// categories), so the page can tell them from the many other changes
    /// this object publishes (`OverviewView`).
    private(set) var overviewGeneration = 0
    @Published private(set) var isLocalOverviewCategoriesLoading = false
    private struct AnalysisCacheKey: Hashable {
        let kind: LedgerAnalysisResourceKind
        let start: String
        let end: String
        let currency: String
        let generation: Int
        let localRevision: UUID?
    }
    private var analysisCache: [AnalysisCacheKey: LedgerAnalysisResource] = [:]
    /// Last resource shown per kind and range. Survives refreshes (which bump
    /// the generation) so analysis pages open on the previous result while a
    /// fresh one loads; cleared only with the session itself.
    private struct AnalysisDisplayKey: Hashable {
        let kind: LedgerAnalysisResourceKind
        let context: URL
        let start: String
        let end: String
        let currency: String
    }
    private var analysisDisplayCache: [AnalysisDisplayKey: LedgerAnalysisResource] = [:]
    private struct WidgetPublishKey: Equatable {
        let context: URL
        let revisionID: UUID
        let currency: String
        let today: String
    }
    private var lastWidgetPublish: WidgetPublishKey?
    private struct WidgetPublishRequest {
        let ledger: LedgerBootstrap
        let contextURL: URL
        let valuationCurrency: String
        let generation: Int
        let localRevisionID: UUID?
    }
    /// The newest local publish still waiting out its debounce, if any.
    private var pendingWidgetPublish: WidgetPublishRequest?
    private var pendingWidgetPublishTask: Task<Void, Never>?
    /// Trailing debounce for local widget publication. A save, its refresh and
    /// any follow-up refresh each reload the ledger; only the last one needs the
    /// five reports. Internal so tests can shorten it.
    static var localWidgetPublishDebounceNanoseconds: UInt64 = 2_500_000_000
    /// Default timing for automatic local Git synchronization. Internal so
    /// tests can shorten the save debounce without waiting two real seconds.
    static var localAutoSyncTiming = LocalLedgerAutoSyncCoordinator.Timing()
    private var analysisPrefetchTask: Task<Void, Never>?
    private var analysisInFlight: [AnalysisCacheKey: Task<LedgerAnalysisResource, Error>] = [:]
    @Published private(set) var localOverviewCategoriesError: String?
    var overviewTransactionStats: OverviewTransactionStats? {
        guard let ledger else { return nil }
        return OverviewTransactionStats(isLocal: isLocal, aggregate: localOverviewCategories,
            transactions: ledger.transactions)
    }

    private var overviewCategoriesGeneration = 0
    private var overviewCategoriesRevisionID: UUID?
    private var overviewSaveObserver: AnyCancellable?
    @Published private(set) var location: LedgerLocation?
    @Published private(set) var localSyncStatus: LocalStorageSyncStatus?
    @Published private(set) var localAutomaticSyncEnabled = true
    private let automaticLocalSyncServicesEnabled: Bool
    private var localSyncCoordinator: LocalLedgerAutoSyncCoordinator?
    private var localSaveObserver: AnyCancellable?
    private var iCloudObserver: UUID?
    /// The open ledger's linked Beancount folder (`LocalDiskFolderConfiguration`).
    private var diskFolderWatcher: DiskFolderWatcher?
    private var diskFolderWatcherKey: String?
    private var diskFolderObserver: AnyCancellable?
    private var diskFolderReloadRunning = false
    private var diskFolderReloadAgain = false
    /// The quiet line about the linked folder: reloaded, or why not.
    @Published private(set) var diskFolderNotice: LedgerDiskFolderNotice?
    private var localNetworkAvailable = true
    private var backgroundLocalSyncTask: Task<Bool, Never>?
    private static let backgroundGitAuthorizationKey = "ledger.mobile.background-git-authorization"
    private static let automaticSyncDisabledPrefix = "ledger.mobile.auto-sync-disabled."
    private static let automaticSyncPausedPrefix = "ledger.mobile.auto-sync-paused."
    var serverURL: URL? {
        guard case let .remote(url) = location else { return nil }
        return url
    }
    /// Identity for per-ledger preferences and request lifetime checks. Local
    /// identities never enter URLSession; repository dispatch uses the typed UUID.
    private var contextURL: URL? {
        switch location {
        case let .remote(url): url
        case let .local(id): URL(string: "ledger-local://\(id.uuidString.lowercased())")
        case nil: nil
        }
    }
    var isLocal: Bool {
        if case .local = location { return true }
        return false
    }
    /// Pilot runs on the local ledger only. Where it does, it is the first
    /// tab of the bar (`LedgerIconTabBar`) and the page a cold launch can
    /// land on (`LedgerLaunchPage`).
    var agentIsTab: Bool { isLocal }
    var currentLocalLedgerDescriptor: LocalLedgerDescriptor? {
        guard case let .local(id) = location else { return nil }
        return localLedgers.first(where: { $0.id == id })
    }
    @Published private(set) var localLedgers: [LocalLedgerDescriptor] = []
    /// The 演示模式 ledger while the demo is open (`LedgerDemoMode`). The
    /// library then lists it alone, and hides it otherwise.
    @Published private(set) var demoLedgerID: UUID?
    var isDemoMode: Bool { demoLedgerID != nil }
    /// Whether the catalog has been read at least once, so an empty
    /// `localLedgers` means no ledger rather than not known yet.
    @Published private(set) var localLedgersLoaded = false
    @Published private(set) var localLedgerName = String(localized: "本地账本")
    @Published private(set) var isLocalOperationBusy = false
    @Published var serverInput: String
    @Published var password = ""
    @Published var errorMessage: String?
    @Published var amountsVisible = false
    @Published var primaryDestinationID = "overview"
    @Published var pendingTransactionFilter: LedgerTransactionFilter?
    @Published private(set) var pendingWidgetExpenseDay: String?
    @Published private(set) var compactTabDestinations = LedgerDestination.defaultCompactTabs
    /// A request to show Pilot, from an external route, a shortcut or a
    /// report. The shell answers it by selecting the assistant's tab (or its
    /// page in the iPad sidebar) and sets it back to false.
    @Published var agentPresented = false
    /// True while a full-screen assistant is on screen. The assistant is a
    /// tab now, so nothing sets it; the routes that wait for it still read it.
    @Published var agentSheetOnScreen = false
    /// True while AI 开账's sheet is up. Its 确认创建 hands the fresh ledger to
    /// the assistant, which can only be covered in once this sheet is gone.
    @Published var aiOnboardingOnScreen = false
    /// The overview's blocks in display order, built-in sections and pinned
    /// artifacts; one list per device, like the tabs.
    @Published private(set) var overviewEntries = OverviewEntry.defaultEntries
    /// The built-in sections the overview shows, in order.
    var overviewSections: [OverviewSection] { overviewEntries.compactMap(\.section) }
    @Published private(set) var selectedRange: LedgerDateRange {
        didSet { if selectedRange != oldValue { resetLocalTransactionWindow() } }
    }
    @Published private(set) var draftRange: LedgerDateRange
    @Published private(set) var isRangeLoading = false
    @Published private(set) var isValuationCurrencyLoading = false
    @Published private(set) var accountPeriodBalancesAvailable = false
    @Published var rangePickerPresented = false
    @Published private(set) var passkeyAvailable = false
    @Published private(set) var privacyShielded = true {
        didSet { if privacyShielded { resetLocalTransactionWindow(); discardLocalEvents() } }
    }
    @Published private(set) var privacyCoverArmed = false
    @Published private(set) var isAuthenticationBusy = false
    @Published private(set) var isBiometricSettingBusy = false
    /// The one on-device ledger Shortcuts may write to, chosen with an
    /// authenticated opt-in. Independent of the active ledger.
    @Published private(set) var shortcutRecordingLedgerID: String?
    @Published private var localAuthenticationDisabledLedgers: Set<String> = []
    @Published private var localPrivacyCoverPreferences: [String: Bool] = [:]
    @Published private(set) var isWidgetRefreshBusy = false
    @Published private(set) var lockInterval: LedgerLockInterval = .fiveMinutes
    @Published private(set) var importIndexProgress: LedgerImportIndexProgress?
    @Published private(set) var gmailOAuthResult: LedgerGmailOAuthResult?
    @Published private(set) var transactionMutationStates: [String: LedgerTransactionMutationPhase] = [:]
    @Published private(set) var widgetRefreshStatus: LedgerWidgetRefreshStatus

    private let repositoryFactory: LedgerRepositoryFactory
    private let localCatalog: LocalLedgerCatalog?
    private let localAuthenticator: any LocalLedgerAuthenticating
    let localOnly: Bool
    @Published private(set) var isStorageSyncBusy = false
    private var repositories: [LedgerLocation: any LedgerRepository] = [:]
    private let biometricStore: any BiometricCredentialStore
    private let passkeyAuthenticator: any PasskeyAuthenticating
    private let widgetSnapshotStore: LedgerWidgetSnapshotStore
    private let widgetCredentialStore: any LedgerWidgetCredentialStoring
    private let widgetRefreshStatusStore: LedgerWidgetRefreshStatusStore
    private var widgetRefreshStatusObserver: LedgerWidgetRefreshStatusObserver?
    private let importIndexActivity: ImportIndexActivityCoordinator
    private let defaults: UserDefaults
    private let ledgerNow: () -> Date
    /// The clock ranges are cut on; previews and tests pin it.
    var now: Date { ledgerNow() }
    private var applicationActive = true
    private var applicationBackground = false
    private var localAuthenticationForegroundWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    /// Device authentication succeeded while its own system sheet still holds the
    /// scene inactive. Until the next scene change that inactive scene counts as
    /// active, so the ledger appears behind the dismissing Face ID sheet rather
    /// than after it. A background visit ends it like any other scene change.
    @Published private(set) var authenticationRevealsInactiveScene = false
    /// The scene may show ledger content: it is active, or the authentication
    /// sheet that just succeeded is the only thing keeping it inactive.
    private var sceneReadable: Bool { applicationActive || authenticationRevealsInactiveScene }
    private var automaticUnlockAttempted = false
    /// Cold-launch read of the startup presentation that runs while the system
    /// authentication sheet is up. Its result stays private to this object and is
    /// only handed to `loadLedger` after authentication succeeded, so nothing is
    /// published, rendered or shielded differently while the ledger is locked.
    private struct LocalStartupPrefetch {
        enum Result: Sendable {
            case cached(LocalLedgerRepository.CachedStartupPresentation)
            case page(revisionID: UUID, LocalBootstrapPage)
        }
        let repository: LocalLedgerRepository
        let start: String
        let end: String
        let today: String
        let valuationCurrency: String
        let task: Task<Result?, Never>
    }
    private var localStartupPrefetch: LocalStartupPrefetch?
    private var systemAuthenticationInProgress = false
    private var requestGeneration = 0
    /// Read by the extensions in other files; only this file changes it.
    private(set) var sessionEpoch = 0
    fileprivate struct LocalPresentation: Equatable, Sendable {
        let ledgerID: UUID
        let revisionID: UUID?
        let today: String
        /// Plugins the shown version declares and this app does not run.
        var unsupportedPlugins: [String] = []
    }
    private var localPresentation: LocalPresentation? {
        didSet {
            guard localPresentation != oldValue else { return }
            presentedLocalRevisionID = localPresentation?.revisionID
            let plugins = localPresentation?.unsupportedPlugins ?? []
            if plugins != unsupportedPlugins { unsupportedPlugins = plugins }
            // A newer revision of the same ledger re-reads the same list, so the
            // rows stay until its first window replaces them. Another ledger, or
            // none, owns different rows.
            if let localPresentation, localPresentation.ledgerID == oldValue?.ledgerID {
                cancelLocalTransactionReaders()
            } else {
                resetLocalTransactionWindow()
                discardLocalEvents()
            }
        }
    }

    var localTransactionPresentationRevision: UUID? { localPresentation?.revisionID }
    /// The ledger and revision an interactive visual's queries read; its
    /// results are not reused for another.
    var agentProgramLedger: String {
        "\(defaults.string(forKey: Self.activeLocalLedgerKey) ?? "")|\(localPresentation?.revisionID?.uuidString ?? "")"
    }

    /// A local session locked over the presentation it keeps in memory (the same
    /// condition `restoreRetainedLocalLedger` unlocks into). The shell stays
    /// mounted under the lock surface so an unlock reveals it instead of
    /// rebuilding every tab; nothing in it is readable until `phase == .ready`.
    var retainsLockedPresentation: Bool {
        guard case .locked = phase, case let .local(id) = location,
              localPresentation?.ledgerID == id, let ledger, ledger.sensitiveUnlocked else { return false }
        return true
    }
    @Published private(set) var localTransactionReloadID = 0

    // Bounded reads. These do not replace bootstrap/global arrays or grant
    // mutation authority. Only the caller of localTransactionDetail holds detail.
    /// Rows currently shown by the scrolling list. Each fetch appends one bounded
    /// window; the array is capped so a long scroll cannot grow without bound.
    @Published private(set) var localTransactionAccumulatedRows: [LedgerTransaction] = []
    /// Changes when the rows are replaced or cleared, never when a window is
    /// appended, so the list can extend what it derived from the earlier rows.
    private(set) var localTransactionRowsGeneration = 0
    /// True while another window is available from the reader.
    var localTransactionHasMore: Bool { localTransactionWindow?.continuation != nil && !localTransactionReachedRowCap }
    /// True once the list hit its retained-row cap; further windows are not appended.
    @Published private(set) var localTransactionReachedRowCap = false
    var localTransactionRows: [LedgerTransaction] {
        guard isLocal, phase == .ready, !privacyShielded, sceneReadable else { return [] }
        return localTransactionAccumulatedRows
    }
    @Published private(set) var localTransactionWindow: LocalTransactionWindow.Window?
    private var localTransactionAccumulatedIDs: Set<String> = []
    var localBootstrapTransactions: [LedgerTransaction] {
        guard isLocal, phase == .ready, !privacyShielded, sceneReadable,
              !isRangeLoading, !isValuationCurrencyLoading,
              !transactionMutations.values.contains(where: { $0.phase == .pending }),
              localPresentation?.revisionID != nil else { return [] }
        return ledger?.transactions ?? []
    }
    /// A first window (or a replay of one) is being read, or the next one is.
    var isLocalTransactionWindowLoading: Bool { isLocalTransactionFirstWindowLoading || localTransactionAppend.isLoading }
    @Published private var isLocalTransactionFirstWindowLoading = false
    /// Reading the next window. Published on its own object: only the list's tail
    /// shows it, and announcing it on the session re-rendered every page that
    /// observes the session in the middle of a scroll.
    let localTransactionAppend = LocalTransactionAppendState()
    @Published private(set) var localTransactionWindowError: String?
    @Published private(set) var localTransactionSummary: LocalTransactionScan.Result?
    @Published private(set) var isLocalTransactionSummaryLoading = false
    @Published private(set) var localTransactionSummaryError: String?
    private var transactionSummaryTask: Task<Void, Never>?
    /// Finished full-range summaries, newest first and one per ledger, range and
    /// filter, so a list that was already counted (or warmed after load) opens
    /// with its counts. Rows are dropped; only counts and facets are kept.
    @Published private var localTransactionSummaryCache: [CachedTransactionSummary] = []
    private var transactionSummaryPrefetch: (ledgerID: UUID, revisionID: UUID, range: LedgerDateRange, task: Task<Void, Never>)?
    private static let transactionSummaryCacheLimit = 8
    private var transactionWindowFilter = LedgerTransactionFilter()
    private var transactionWindowLimits = LocalTransactionWindow.Limits()
    /// Window generation of a first-window read still in flight, so a second
    /// caller for the same list joins it instead of revoking and restarting it.
    private var firstWindowGeneration: Int?
    private var transactionWindowAnchors = LocalTransactionWindow.Anchors()
    @Published private(set) var localTransactionWindowIndex = 0
    private var transactionWindowReader: LocalTransactionWindow?
    private var transactionWindowContext: LocalReadContext?
    private var transactionWindowGeneration = 0
    private var transactionWindowTask: Task<Void, Never>?
    private var transactionDetailTask: Task<LedgerTransaction, Error>?
    private var localTransactionActionID: UUID?
    private var transactionShareTask: Task<LocalTransactionShareExport, Error>?
    private var transactionShareID: UUID?
    private var transactionShareExport: LocalTransactionShareExport?
    private var transactionSelectionTask: Task<LocalTransactionSelectionScan.Result, Error>?
    private var transactionSelectionID: UUID?
    @Published private(set) var localGlobalSearchInvalidation = 0
    private var globalSearchTask: Task<LocalGlobalSearchScan.Result, Error>?
    private var globalSearchRequestID: UUID?
    private var localSearchSequence: LocalSearchSequence?

    private var accountPageTask: Task<LedgerAccountPage, Error>?
    private var accountPageRequestID: UUID?
    private var accountTrendTask: Task<LocalAccountTrendScan.Result, Error>?
    private var accountTrendRequestID: UUID?
    private var accountReadSequence: AccountReadSequence?

    /// All of history, whatever the list of transactions shows, so a filter or
    /// another month keeps it. After a write it stays until the new one is read.
    @Published private(set) var localEventTagSummaries: [EventTagSummary]?
    private var eventTagSummaryRevision: UUID?
    private var eventTagSummaryReading: UUID?
    /// The names and dates last read, for pages that open before their own read.
    @Published private(set) var localEvents: LedgerEventsSnapshot?
    private var eventPrefetch: Task<Void, Never>?
    @Published private(set) var localEventTagSummaryError: String?
    @Published private(set) var isLocalEventTagSummaryLoading = false
    private var eventTagSummaryTask: Task<Void, Never>?
    private var eventTagSummaryID: UUID?
    private var eventReportTask: Task<LocalEventTagReportScan.Result, Error>?
    private var eventReportID: UUID?
    private var eventWindowTask: Task<LocalTransactionWindow.Window, Error>?
    private var eventWindowID: UUID?
    private var eventExportTask: Task<LocalEventReportExport, Error>?
    private var eventExportID: UUID?
    private var eventExport: LocalEventReportExport?
    /// Events and projects are independent accounting units, not a slice of the
    /// selected browsing range. Their reads deliberately span all history; only
    /// the surrounding analysis pages honour `selectedRange`.
    private static let allHistoryEventRange = (start: "0001-01-01", end: "9999-12-31")

    private var widgetWindowTask: Task<LocalTransactionWindow.Window, Error>?
    private var widgetWindowRequestID: UUID?
    private var widgetSummaryTask: Task<LocalTransactionScan.Result, Error>?
    private var widgetSummaryRequestID: UUID?

    private var pendingWindowTask: Task<LocalPendingScan.Result, Error>?
    private var pendingWindowID: UUID?
    private var pendingReadSequence: PendingReadSequence?
    private struct PendingReadSequence {
        let id: UUID
        let context: LocalReadContext
        let filter: LedgerPendingFilter
        let accounts: [LedgerAccount]
    }
    struct LocalPendingContinuation: Sendable {
        fileprivate let sequenceID: UUID
        fileprivate let revision: String
        fileprivate let offset: Int
    }
    struct LocalPendingWindow: Sendable {
        let result: LocalPendingScan.Result
        let continuation: LocalPendingContinuation?
    }

    private struct AccountReadSequence {
        let id: UUID
        let context: LocalReadContext
        let account: String
        let currency: String
        let order: LedgerAccountPageOrder
    }
    struct LocalAccountContinuation: Sendable {
        fileprivate let sequenceID: UUID
        fileprivate let revision: String
        fileprivate let cursor: String
        fileprivate let header: LedgerAccountDetail
        fileprivate let count: Int
        fileprivate let consumed: Int
        fileprivate let lastBalance: Int
        fileprivate let lastChange: Int
        fileprivate let lastDate: String
    }
    struct LocalAccountWindow: Sendable {
        let page: LedgerAccountPage
        let continuation: LocalAccountContinuation?
    }

    private struct AccountPresentationKey: Hashable {
        let account: String
        let currency: String
        let revision: UUID
        let start: String
        let end: String
    }
    // Bounded display snapshots. Opaque paging continuations are never reused.
    private var accountDetailCache: [AccountPresentationKey: LedgerAccountDetail] = [:]
    private var accountTrendCache: [AccountPresentationKey: LocalAccountTrendScan.Result] = [:]
    private func accountPresentationKey(account: String, currency: String) -> AccountPresentationKey? {
        guard isLocal, phase == .ready, !privacyShielded, let revision = localTransactionPresentationRevision else { return nil }
        return AccountPresentationKey(account: account, currency: currency, revision: revision,
            start: selectedRange.start, end: selectedRange.end)
    }
    func cachedLocalAccountDetail(account: String, currency: String) -> LedgerAccountDetail? {
        guard let key = accountPresentationKey(account: account, currency: currency) else { return nil }
        return accountDetailCache[key]
    }
    func cachedLocalAccountTrend(account: String, currency: String) -> LocalAccountTrendScan.Result? {
        guard let key = accountPresentationKey(account: account, currency: currency) else { return nil }
        return accountTrendCache[key]
    }

    private struct LocalSearchSequence {
        let id: UUID
        let context: LocalReadContext
        let query: String
        let scope: LedgerGlobalSearchScope
        let filters: LedgerGlobalSearchFilters
        let accounts: [LedgerAccount]
    }
    struct LocalSearchContinuation: Sendable {
        fileprivate let sequenceID: UUID
        fileprivate let nativeRevision: String
        fileprivate let anchor: LocalGlobalSearchScan.Anchor
    }
    struct LocalSearchWindow: Sendable {
        let result: LocalGlobalSearchScan.Result
        let continuation: LocalSearchContinuation?
    }

    enum LocalTransactionActionKind: Sendable { case edit, delete, addTags }

    /// Caller-owned exact originals, never an all-history session detail cache.
    /// The opaque nonce is single-use and revocable independently of this value.
    struct LocalTransactionAction: Sendable {
        let kind: LocalTransactionActionKind
        let originals: [LedgerTransaction]
        fileprivate let id: UUID
        fileprivate let context: LocalReadContext
        fileprivate init(kind: LocalTransactionActionKind, originals: [LedgerTransaction],
                         id: UUID, context: LocalReadContext) {
            self.kind = kind
            self.originals = originals
            self.id = id
            self.context = context
        }
    }

    fileprivate struct LocalReadContext: Sendable {
        let generation: Int
        let request: Int
        let epoch: Int
        let presentation: LocalPresentation
        let revisionID: UUID
        let range: LedgerDateRange
        /// A read that serves no particular list survives window resets; it is
        /// still bound to the request, ledger, revision, range and privacy state.
        var windowScoped = true
    }
    private struct CachedTransactionSummary {
        let ledgerID: UUID
        let revisionID: UUID
        let range: LedgerDateRange
        let filter: LedgerTransactionFilter
        let result: LocalTransactionScan.Result
    }
    private var localResumeTask: Task<Void, Never>?
    private var localResumeID: UUID?
    private var importIndexTask: Task<Void, Never>?
    private var importIndexGeneration = 0
    private var importIndexRestoreInFlight = false
    private var transactionMutations: [String: LedgerTransactionMutation] = [:]
    private var transactionMutationAliases: [String: String] = [:]
    private var transactionReconciliationTask: Task<Void, Never>?
    private var transactionReconciliationID: UUID?
    private var transactionReconciliationRequested = false
    private var widgetCredentialRegistrationInFlight = false
    private static let serverKey = "ledger.mobile.server-origin"
    private static let activeLocalLedgerKey = "ledger.mobile.active-local-ledger"
    private static let demoLedgerKey = "ledger.mobile.demo-ledger"
    /// The ledger 演示模式 was entered from, opened again on leaving it.
    private static let demoReturnLedgerKey = "ledger.mobile.demo-return-ledger"
    nonisolated private static let storageModeKey = "ledger.mobile.storage-mode"
    private static let locallyLockedOriginsKey = "ledger.mobile.locally-locked-origins"
    private static let lockIntervalsKey = "ledger.mobile.lock-intervals"
    private static let localPrivacyCoverKey = "ledger.mobile.local-privacy-cover"
    private static let localAuthenticationDisabledKey = "ledger.mobile.local-authentication-disabled"
    nonisolated private static let shortcutRecordingLedgerKey = "ledger.mobile.shortcut-recording-ledger"
    nonisolated private static let valuationCurrenciesKey = "ledger.mobile.valuation-currencies"
    nonisolated private static let investmentCurrenciesKey = "ledger.mobile.investment-currencies"
    private static let backgroundDatesKey = "ledger.mobile.background-dates"
    private static let gmailOAuthStatesKey = "ledger.mobile.gmail-oauth-states"
    private static let compactTabsKey = LedgerAgentAppSettings.Keys.compactTabs
    private static let overviewSectionsKey = LedgerAgentAppSettings.Keys.overviewSections
    private static let sessionCookieName = "ledger_session"
    private static let sensitiveCookieName = "ledger_sensitive_until"

    init(
        api: (any LedgerAPI)? = nil,
        repositoryFactory: LedgerRepositoryFactory? = nil,
        showsStorageChoice: Bool = false,
        localOnly: Bool = false,
        automaticLocalSyncServicesEnabled: Bool = false,
        localCatalog: LocalLedgerCatalog? = nil,
        localAuthenticator: (any LocalLedgerAuthenticating)? = nil,
        defaults: UserDefaults = .standard,
        biometricStore: (any BiometricCredentialStore)? = nil,
        passkeyAuthenticator: (any PasskeyAuthenticating)? = nil,
        widgetSnapshotStore: LedgerWidgetSnapshotStore = .shared,
        widgetCredentialStore: (any LedgerWidgetCredentialStoring)? = nil,
        widgetRefreshStatusStore: LedgerWidgetRefreshStatusStore? = nil,
        importIndexActivity: ImportIndexActivityCoordinator = ImportIndexActivityCoordinator(),
        ledgerNow: @escaping () -> Date = Date.init
    ) {
        let initialRange = LedgerDateRange.current(.month, now: ledgerNow())
        selectedRange = initialRange
        draftRange = initialRange
        self.defaults = defaults
        shortcutRecordingLedgerID = defaults.string(forKey: Self.shortcutRecordingLedgerKey)
        demoLedgerID = defaults.string(forKey: Self.demoLedgerKey).flatMap(UUID.init(uuidString:))
        let disabledAuthentication = Set(defaults.stringArray(forKey: Self.localAuthenticationDisabledKey) ?? [])
        localAuthenticationDisabledLedgers = disabledAuthentication
        // Preserve the behavior of installed versions that coupled the two settings.
        if let saved = defaults.dictionary(forKey: Self.localPrivacyCoverKey) as? [String: Bool] {
            localPrivacyCoverPreferences = saved
        } else {
            let migratedCover = Dictionary(uniqueKeysWithValues:
                disabledAuthentication.map { ($0, false) })
            localPrivacyCoverPreferences = migratedCover
            defaults.set(migratedCover, forKey: Self.localPrivacyCoverKey)
        }
        self.localOnly = localOnly
        self.automaticLocalSyncServicesEnabled = automaticLocalSyncServicesEnabled
        self.localCatalog = localCatalog ?? (api == nil && repositoryFactory == nil ? try? LocalLedgerCatalog.appManaged() : nil)
        self.localAuthenticator = localAuthenticator ?? SystemLocalLedgerAuthenticator()
        self.ledgerNow = ledgerNow
        self.biometricStore = biometricStore ?? SystemBiometricCredentialStore()
        self.passkeyAuthenticator = passkeyAuthenticator ?? SystemPasskeyAuthenticationService()
        self.widgetSnapshotStore = widgetSnapshotStore
        self.widgetCredentialStore = widgetCredentialStore ?? SystemLedgerWidgetCredentialStore()
        let resolvedWidgetRefreshStatusStore = widgetRefreshStatusStore
            ?? LedgerWidgetRefreshStatusStore(suiteName: widgetSnapshotStore.suiteName)
        self.widgetRefreshStatusStore = resolvedWidgetRefreshStatusStore
        widgetRefreshStatus = resolvedWidgetRefreshStatusStore.load()
            ?? LedgerWidgetRefreshStatus(phase: .waitingForBiometrics)
        self.importIndexActivity = importIndexActivity

        if let initialTab = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--initial-tab=") })?.replacingOccurrences(of: "--initial-tab=", with: "") {
            primaryDestinationID = initialTab
        }

        if localOnly {
            // Production local-only composition has no HTTP client or remote
            // repository factory. Providers own their own explicit sync transport.
            self.repositoryFactory = { location in
                throw LedgerRepositoryError.unsupportedLocation(location)
            }
        } else if let repositoryFactory {
            self.repositoryFactory = repositoryFactory
        } else {
            let resolvedAPI: any LedgerAPI
            if let api {
                resolvedAPI = api
            } else {
                let configuration = URLSessionConfiguration.default
                configuration.httpCookieStorage = .shared
                configuration.httpShouldSetCookies = true
                configuration.timeoutIntervalForRequest = 20
                configuration.timeoutIntervalForResource = 40
                resolvedAPI = LedgerAPIClient(session: URLSession(configuration: configuration))
            }
            self.repositoryFactory = { location in
                guard case let .remote(baseURL) = location else {
                    throw LedgerRepositoryError.unsupportedLocation(location)
                }
                return RemoteLedgerRepository(api: resolvedAPI, baseURL: baseURL)
            }
        }

        let stored = defaults.string(forKey: Self.serverKey) ?? ""
        if showsStorageChoice, defaults.string(forKey: Self.storageModeKey) == nil,
           defaults.string(forKey: Self.activeLocalLedgerKey) == nil {
            defaults.set("library", forKey: Self.storageModeKey)
        }
        compactTabDestinations = Self.storedCompactTabs(in: defaults)
        overviewEntries = OverviewEntry.stored(defaults.stringArray(forKey: Self.overviewSectionsKey))
        let normalized = try? ServerConfiguration.normalize(stored)
        serverInput = stored
        location = localOnly ? nil : normalized.map(LedgerLocation.remote)
        phase = localOnly || normalized == nil ? .configuration : .checking
        if let storedID = defaults.string(forKey: Self.activeLocalLedgerKey), let id = UUID(uuidString: storedID) {
            location = .local(id)
            phase = .checking
        } else if defaults.string(forKey: Self.storageModeKey) == "library" {
            location = nil
            phase = .configuration
        }
        privacyShielded = false
        if case .remote = location, let normalized {
            lockInterval = storedLockInterval(for: normalized)
            if isLocallyLocked(normalized) || shouldLockAfterBackground(for: normalized) {
                setLocallyLocked(true, for: normalized)
                clearBackgroundDate(for: normalized)
                phase = .locked(authenticated: true)
            }
        }
        // Aggregate invalidation is independent of optional automatic Git sync.
        overviewSaveObserver = NotificationCenter.default.publisher(for: LocalLedgerRepository.didSaveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let id = notification.object as? UUID else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.location == .local(id), let repository = self.localRepository else { return }
                    let epoch = self.sessionEpoch, request = self.requestGeneration
                    let presentation = self.localPresentation
                    let revision = try? await repository.workspace.currentRevision()
                    guard self.sessionEpoch == epoch, self.requestGeneration == request,
                          self.localPresentation == presentation, self.location == .local(id),
                          self.phase == .ready,
                          revision?.id != self.localPresentation?.revisionID else { return }
                    // Another surface committed a revision this session has not
                    // presented, and nothing here re-reads it until the next
                    // refresh. Rows from the old revision would stay interactive.
                    self.resetLocalTransactionWindow()
                    self.invalidateOverviewCategories()
                    self.localOverviewCategoriesError = String(localized: "账本已更新，请刷新概览汇总")
                }
            }
        widgetRefreshStatusObserver = LedgerWidgetRefreshStatusObserver(
            store: resolvedWidgetRefreshStatusStore
        ) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.applicationActive else { return }
                self.refreshWidgetRefreshStatus()
            }
        }
    }

    var biometricKind: LedgerBiometricKind {
        biometricStore.biometricKind
    }

    var localPrivacyProtectionEnabled: Bool {
        guard case let .local(id) = location else { return true }
        return requiresLocalAuthentication(for: id)
    }

    var localPrivacyCoverEnabled: Bool {
        guard case let .local(id) = location else { return true }
        return localPrivacyCoverPreferences[id.uuidString] ?? true
    }

    func setLocalPrivacyCoverEnabled(_ enabled: Bool) {
        guard case let .local(id) = location, phase == .ready,
              !isAuthenticationBusy, !isBiometricSettingBusy else { return }
        localPrivacyCoverPreferences[id.uuidString] = enabled
        defaults.set(localPrivacyCoverPreferences, forKey: Self.localPrivacyCoverKey)
        if !enabled {
            privacyShielded = false
        }
    }

    private func requiresLocalAuthentication(for id: UUID) -> Bool {
        !localAuthenticationDisabledLedgers.contains(id.uuidString)
    }

    func setLocalPrivacyProtectionEnabled(_ enabled: Bool) async {
        guard case let .local(id) = location, let contextURL, phase == .ready,
              enabled != localPrivacyProtectionEnabled, !isBiometricSettingBusy,
              !isAuthenticationBusy, !isLocalOperationBusy else { return }
        isBiometricSettingBusy = true
        defer { isBiometricSettingBusy = false }
        let epoch = sessionEpoch, expectedLocation = location
        errorMessage = nil
        do {
            // Authenticate the settings change even when ordinary entry is disabled.
            try await authenticateLocalLedger(epoch: epoch, location: expectedLocation)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            guard phase == .ready else { return }
            if enabled { localAuthenticationDisabledLedgers.remove(id.uuidString) }
            else { localAuthenticationDisabledLedgers.insert(id.uuidString) }
            defaults.set(localAuthenticationDisabledLedgers.sorted(), forKey: Self.localAuthenticationDisabledKey)
            setLocallyLocked(false, for: contextURL)
            clearBackgroundDate(for: contextURL)
            privacyShielded = false
            amountsVisible = true
        } catch {
            if location == expectedLocation { errorMessage = error.localizedDescription }
        }
    }

    var shortcutRecordingEnabled: Bool {
        guard case let .local(id) = location else { return false }
        return id.uuidString == shortcutRecordingLedgerID
    }

    /// Lets Shortcuts write into the current local ledger without opening the
    /// app. Turning it on authenticates even when ordinary entry does not, and
    /// prepares file protection so locked-device writes work after the first
    /// unlock. Turning it off needs no prompt.
    func setShortcutRecordingEnabled(_ enabled: Bool) async {
        guard case let .local(id) = location, phase == .ready, enabled != shortcutRecordingEnabled,
              !isBiometricSettingBusy, !isAuthenticationBusy, !isLocalOperationBusy else { return }
        isBiometricSettingBusy = true
        defer { isBiometricSettingBusy = false }
        let epoch = sessionEpoch, expectedLocation = location
        errorMessage = nil
        guard enabled else {
            defaults.removeObject(forKey: Self.shortcutRecordingLedgerKey)
            shortcutRecordingLedgerID = nil
            return
        }
        do {
            try await authenticateLocalLedger(epoch: epoch, location: expectedLocation)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            guard let repository = localRepository, repository.descriptor.id == id else { return }
            try await LocalLedgerBackgroundProtection.prepareForBackgroundSync(
                rootDirectory: repository.workspace.rootDirectory, configurationID: nil)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            guard phase == .ready else { return }
            // One target only: enabling here replaces any previous ledger.
            defaults.set(id.uuidString, forKey: Self.shortcutRecordingLedgerKey)
            shortcutRecordingLedgerID = id.uuidString
        } catch {
            if location == expectedLocation { errorMessage = error.localizedDescription }
        }
    }

    /// The Shortcuts target as the intent process sees it, read straight from
    /// defaults so it works without a session.
    nonisolated static func shortcutTarget(defaults: UserDefaults = .standard) -> LedgerShortcutTarget {
        if let stored = defaults.string(forKey: shortcutRecordingLedgerKey), let id = UUID(uuidString: stored) {
            return .local(id: id, valuationCurrency: storedValuationCurrency(
                origin: "ledger-local://" + id.uuidString.lowercased(), defaults: defaults))
        }
        return .none(remoteMode: defaults.string(forKey: storageModeKey) == "remote")
    }

    /// After a Shortcuts commit. A foreground session on that ledger refreshes
    /// onto the new revision; otherwise the widget is republished headlessly,
    /// but only where a snapshot already exists and the ledger is not locked,
    /// so it never shows more than it already did.
    func shortcutRecordCommitted(ledgerID: UUID, catalog: LocalLedgerCatalog) async {
        guard location == .local(ledgerID) else { return }
        if phase == .ready && applicationActive {
            scheduleLocalResumeRefresh()
            return
        }
        let origin = URL(string: "ledger-local://" + ledgerID.uuidString.lowercased())!
        let epoch = sessionEpoch
        guard widgetSnapshotStore.load() != nil, !isLocallyLocked(origin),
              let descriptor = try? await catalog.list().first(where: { $0.id == ledgerID }) else { return }
        let publication = try? await LocalLedgerWidgetPublisher.refreshReportingChange(
            repository: catalog.repository(for: descriptor),
            valuationCurrency: Self.storedValuationCurrency(origin: origin.absoluteString, defaults: defaults),
            store: widgetSnapshotStore, now: ledgerNow()) {
                !Task.isCancelled && self.sessionEpoch == epoch && self.location == .local(ledgerID)
                    && self.widgetSnapshotStore.load() != nil && !self.isLocallyLocked(origin)
            }
        if publication?.changed == true {
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
    }

    /// What opens the current ledger. A local one asks for the device's
    /// biometrics even while they are locked out or switched off.
    var unlockKind: LedgerBiometricKind {
        let kind = biometricKind
        return isLocal && kind == .unavailable ? SystemBiometricCredentialStore.hardwareKind : kind
    }

    var biometricTitle: String {
        let kind = unlockKind
        if isLocal, kind == .unavailable { return String(localized: "设备密码") }
        return kind.title
    }

    var biometricSystemImage: String {
        let kind = unlockKind
        if isLocal, kind == .unavailable { return "lock.shield" }
        return kind == .touchID ? "touchid" : "faceid"
    }

    var hasBiometricUnlock: Bool {
        if isLocal { return localAuthenticator.isAvailable }
        guard let contextURL else { return false }
        return biometricKind != .unavailable && biometricStore.containsCredential(for: contextURL)
    }

    var canUseBiometricUnlock: Bool {
        if isLocal { return localAuthenticator.isAvailable }
        guard let contextURL else { return false }
        return hasBiometricUnlock && isLocallyLocked(contextURL)
    }

    func start() async {
        if isLocal {
            guard phase == .checking else { return }
            let epoch = sessionEpoch
            let expectedLocation = location
            await refreshLocalLedgers()
            guard !Task.isCancelled, sessionEpoch == epoch, location == expectedLocation else { return }
            // Read the ledger while Face ID is on screen instead of after it.
            // Authentication used to gate the whole load, so the unlock cost was
            // the system sheet plus a full cold read in sequence.
            beginLocalStartupPrefetchIfNeeded()
            // Keep the startup surface mounted during automatic authentication.
            // A rejected attempt exposes the manual unlock screen in the catch path.
            await automaticallyUnlockIfNeeded()
            return
        }
        await refreshLocalLedgers()
        if phase == .checking, hasBiometricUnlock, let contextURL {
            lockLocally(for: contextURL)
        }
        await resume()
        await automaticallyUnlockIfNeeded()
    }

    func resume() async {
        if isLocal {
            await unlockLocalLedger()
            return
        }
        guard phase == .checking, let contextURL else { return }
        lockInterval = storedLockInterval(for: contextURL)
        if isLocallyLocked(contextURL) || shouldLockAfterBackground(for: contextURL) {
            setLocallyLocked(true, for: contextURL)
            clearBackgroundDate(for: contextURL)
            amountsVisible = false
            privacyShielded = !applicationActive
            phase = .locked(authenticated: true)
            return
        }
        await checkSession(at: contextURL, generation: requestGeneration)
    }

    func saveServer() async {
        guard !localOnly else {
            errorMessage = String(localized: "此版本使用本地账本，请选择本地目录或 Git 存储。")
            return
        }
        guard case .configuration = phase else { return }
        do {
            let normalized = try ServerConfiguration.normalize(serverInput)
            if contextURL != normalized { resetGlobalSearch() }
            location = .remote(normalized)
            defaults.removeObject(forKey: Self.activeLocalLedgerKey)
            defaults.set("remote", forKey: Self.storageModeKey)
            serverInput = normalized.absoluteString
            errorMessage = nil
            phase = .checking
            let generation = invalidateSession()
            await checkSession(at: normalized, generation: generation, persistOrigin: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshLocalLedgers() async {
        guard let localCatalog else { localLedgersLoaded = true; return }
        do {
            localLedgers = visibleLedgers(try await localCatalog.list())
            localLedgersLoaded = true
            if case let .local(id) = location, let descriptor = localLedgers.first(where: { $0.id == id }) {
                localLedgerName = descriptor.name
            }
            localAutomaticSyncEnabled = localSyncConfigurationID.map {
                !defaults.bool(forKey: Self.automaticSyncDisabledPrefix + $0.uuidString)
            } ?? true
            updateLocalSyncEligibility()
            updateDiskFolderWatching()
        } catch {
            // An unreadable catalog still counts as read: the setup page
            // can show the error instead of a blank screen.
            localLedgersLoaded = true
            errorMessage = error.localizedDescription
        }
    }

    /// Inside 演示模式 only the demo ledger; outside it every ledger but that one.
    private func visibleLedgers(_ ledgers: [LocalLedgerDescriptor]) -> [LocalLedgerDescriptor] {
        guard let demo = demoLedgerID else { return ledgers }
        return ledgers.filter { ($0.id == demo) == isDemoMode }
    }

    /// Opens 演示模式: a fresh copy of the bundled demo ledger, moved forward
    /// to today, with the assistant's conversations, artifacts and memory
    /// seeded beside it. The ledger on screen is opened again on leaving.
    /// Entering needs no authentication: nothing of the user's is shown.
    func enterDemoMode(from source: URL? = LedgerDemoMode.bundled) async {
        guard !isDemoMode, !isLocalOperationBusy, !isAuthenticationBusy, let localCatalog, let source else { return }
        isLocalOperationBusy = true
        errorMessage = nil
        let epoch = sessionEpoch
        let expectedLocation = location
        defer { isLocalOperationBusy = false }
        var imported: LocalLedgerDescriptor?
        do {
            let copy = try await Task.detached { try LedgerDemoMode.prepare(from: source) }.value
            defer { try? FileManager.default.removeItem(at: copy) }
            let texts = try await Task.detached { try LedgerDemoMode.ledgerTexts(in: copy) }.value
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            let descriptor = try await localCatalog.importLedger(from: copy, name: String(localized: "演示账本"), entrypoint: "main.bean")
            imported = descriptor
            let seed = await Task.detached { LedgerDemoMode.seed(ledgerTexts: texts) }.value
            try await LedgerDemoMode.write(seed, to: localCatalog.workspace(for: descriptor))
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            if case let .local(id) = location {
                defaults.set(id.uuidString, forKey: Self.demoReturnLedgerKey)
            } else {
                defaults.removeObject(forKey: Self.demoReturnLedgerKey)
            }
            defaults.set(descriptor.id.uuidString, forKey: Self.demoLedgerKey)
            demoLedgerID = descriptor.id
            // The demo opens without Face ID and without the privacy cover:
            // it holds nothing to hide, and leaving it asks for Face ID anyway.
            setDemoLedgerProtection(descriptor.id, protected: false)
            await refreshLocalLedgers()
            try await activateLocalLedger(descriptor)
        } catch {
            if !isDemoMode, let imported { try? await localCatalog.delete(ledgerID: imported.id) }
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
        }
    }

    /// 演示模式 from the app icon's menu. A cold launch is still opening the
    /// last ledger (and may be asking for Face ID), so this waits for that
    /// to settle first; a busy session would make either call do nothing.
    func openDemoModeFromShortcut(entering: Bool) async {
        for _ in 0..<150 {
            if phase != .checking, !isLocalOperationBusy, !isAuthenticationBusy { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard entering != isDemoMode else { return }
        if entering { await enterDemoMode() } else { await exitDemoMode() }
    }

    /// Leaves 演示模式 after the owner authenticates, so whoever holds the
    /// phone cannot reach the real ledgers. The demo ledger and everything
    /// done in it are deleted; the next demo starts fresh.
    func exitDemoMode() async {
        guard let demo = demoLedgerID, !isLocalOperationBusy, !isAuthenticationBusy, let localCatalog else { return }
        isLocalOperationBusy = true
        errorMessage = nil
        let epoch = sessionEpoch
        let expectedLocation = location
        defer { isLocalOperationBusy = false }
        do {
            try await authenticateLocalLedger(epoch: epoch, location: expectedLocation)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
        } catch {
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
            return
        }
        let returnID = defaults.string(forKey: Self.demoReturnLedgerKey).flatMap(UUID.init(uuidString:))
        demoLedgerID = nil
        defaults.removeObject(forKey: Self.demoLedgerKey)
        defaults.removeObject(forKey: Self.demoReturnLedgerKey)
        await refreshLocalLedgers()
        if let returnID, let descriptor = localLedgers.first(where: { $0.id == returnID }) {
            do { try await activateLocalLedger(descriptor) } catch {
                if !(error is CancellationError) { errorMessage = error.localizedDescription }
            }
        } else {
            chooseLedger()
        }
        try? await localCatalog.delete(ledgerID: demo)
        repositories.removeValue(forKey: .local(demo))
        setDemoLedgerProtection(demo, protected: true)
        if defaults.string(forKey: Self.shortcutRecordingLedgerKey) == demo.uuidString {
            defaults.removeObject(forKey: Self.shortcutRecordingLedgerKey)
            shortcutRecordingLedgerID = nil
        }
        await refreshLocalLedgers()
    }

    /// Turns authentication and the privacy cover off for the demo ledger, or
    /// drops those entries again once it is gone.
    private func setDemoLedgerProtection(_ id: UUID, protected: Bool) {
        if protected {
            localAuthenticationDisabledLedgers.remove(id.uuidString)
            localPrivacyCoverPreferences[id.uuidString] = nil
        } else {
            localAuthenticationDisabledLedgers.insert(id.uuidString)
            localPrivacyCoverPreferences[id.uuidString] = false
        }
        defaults.set(localAuthenticationDisabledLedgers.sorted(), forKey: Self.localAuthenticationDisabledKey)
        defaults.set(localPrivacyCoverPreferences, forKey: Self.localPrivacyCoverKey)
    }

    func createLocalLedger(name: String, currency: String) async {
        await createCustomLocalLedger(name: name, currency: currency, accounts: [], categories: [])
    }

    func createCustomLocalLedger(
        name: String,
        currency: String,
        accounts: [OnboardingAccountSelection],
        categories: [OnboardingCategorySelection],
        openingDate: String? = nil,
        layout: LocalLedgerCatalog.CustomLayout = .single,
        importChannels: [String] = [],
        greets: Bool = true
    ) async {
        guard !isLocalOperationBusy, !isAuthenticationBusy, let localCatalog else { return }
        isLocalOperationBusy = true
        errorMessage = nil
        let epoch = sessionEpoch
        let expectedLocation = location
        defer { isLocalOperationBusy = false }
        do {
            try await authenticateLocalLedger(epoch: epoch, location: expectedLocation)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            let descriptor = try await localCatalog.createCustom(
                name: name,
                currency: currency,
                accounts: accounts,
                categories: categories,
                openingDate: openingDate,
                layout: layout,
                importChannels: importChannels
            )
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            await refreshLocalLedgers()
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            try await activateLocalLedger(descriptor)
            if greets { greetFirstLedger(descriptor, .created(name: descriptor.name, currency: currency)) }
        } catch is CancellationError { } catch { errorMessage = error.localizedDescription }
    }

    func importLocalLedger(from directory: URL, name: String, entrypoint: String) async {
        guard !isLocalOperationBusy, !isAuthenticationBusy, let localCatalog else { return }
        isLocalOperationBusy = true
        errorMessage = nil
        let epoch = sessionEpoch
        let expectedLocation = location
        defer { isLocalOperationBusy = false }
        let granted = directory.startAccessingSecurityScopedResource()
        defer { if granted { directory.stopAccessingSecurityScopedResource() } }
        do {
            try await authenticateLocalLedger(epoch: epoch, location: expectedLocation)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            let descriptor = try await localCatalog.importLedger(from: directory, name: name, entrypoint: entrypoint)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            await refreshLocalLedgers()
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            try await activateLocalLedger(descriptor)
            greetFirstLedger(descriptor, .imported(name: descriptor.name))
        } catch is CancellationError { } catch { errorMessage = error.localizedDescription }
    }

    func openLocalLedger(_ descriptor: LocalLedgerDescriptor) async {
        guard !isLocalOperationBusy, !isAuthenticationBusy else { return }
        isLocalOperationBusy = true
        errorMessage = nil
        let epoch = sessionEpoch
        let expectedLocation = location
        defer { isLocalOperationBusy = false }
        do {
            if requiresLocalAuthentication(for: descriptor.id) {
                try await authenticateLocalLedger(epoch: epoch, location: expectedLocation)
            }
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            try await activateLocalLedger(descriptor)
        } catch is CancellationError { } catch { errorMessage = error.localizedDescription }
    }

    @discardableResult
    func updateLocalLedger(_ descriptor: LocalLedgerDescriptor, name: String, entrypoint: String? = nil) async throws -> LocalLedgerDescriptor {
        guard let localCatalog else { throw LedgerRepositoryError.capabilityUnavailable("local storage") }
        isLocalOperationBusy = true
        errorMessage = nil
        defer { isLocalOperationBusy = false }
        do {
            let updated = try await localCatalog.update(ledgerID: descriptor.id, name: name, entrypoint: entrypoint)
            if case let .local(id) = location, id == descriptor.id {
                localLedgerName = updated.name
                repositories[.local(descriptor.id)] = localCatalog.repository(for: updated)
            }
            await refreshLocalLedgers()
            return updated
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    func deleteLocalLedger(_ descriptor: LocalLedgerDescriptor) async throws {
        guard let localCatalog else { throw LedgerRepositoryError.capabilityUnavailable("local storage") }
        isLocalOperationBusy = true
        errorMessage = nil
        defer { isLocalOperationBusy = false }
        do {
            try await localCatalog.delete(ledgerID: descriptor.id)
            repositories.removeValue(forKey: .local(descriptor.id))
            if defaults.string(forKey: Self.activeLocalLedgerKey) == descriptor.id.uuidString {
                defaults.removeObject(forKey: Self.activeLocalLedgerKey)
            }
            if defaults.string(forKey: Self.shortcutRecordingLedgerKey) == descriptor.id.uuidString {
                defaults.removeObject(forKey: Self.shortcutRecordingLedgerKey)
                shortcutRecordingLedgerID = nil
            }
            if case let .local(id) = location, id == descriptor.id {
                chooseLedger()
            }
            await refreshLocalLedgers()
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    /// `revealsWhileInactive` is for unlocking: the ledger then opens behind the
    /// dismissing system sheet. Creating, importing and opening a ledger still
    /// wait for the active scene.
    private func authenticateLocalLedger(epoch: Int, location expectedLocation: LedgerLocation?,
                                         revealsWhileInactive: Bool = false) async throws {
        let previousAuthenticationBusy = isAuthenticationBusy
        let previousSystemAuthentication = systemAuthenticationInProgress
        isAuthenticationBusy = true
        systemAuthenticationInProgress = true
        defer {
            isAuthenticationBusy = previousAuthenticationBusy
            systemAuthenticationInProgress = previousSystemAuthentication
        }
        try await localAuthenticator.authenticate()
        guard sessionEpoch == epoch, location == expectedLocation, !applicationBackground else { throw CancellationError() }
        // LocalAuthentication answers while its sheet is still dismissing and the
        // scene is inactive. An unlock opens the ledger now, behind the fading
        // sheet: waiting for the active scene event kept the cover up for the
        // whole dismissal. A background visit ends that reveal and, like a context
        // change, cancels the operation.
        if !applicationActive, revealsWhileInactive {
            authenticationRevealsInactiveScene = true
        } else if !applicationActive {
            // Other operations stay pending until the active scene event, without
            // opening data while inactive. A background visit or context change
            // cancels the waiter.
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                    else { localAuthenticationForegroundWaiters[id] = continuation }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.localAuthenticationForegroundWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
                }
            }
        }
        try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
    }

    private func finishLocalAuthenticationForegroundWaiters(cancelled: Bool) {
        let waiters = localAuthenticationForegroundWaiters.values
        localAuthenticationForegroundWaiters.removeAll()
        for waiter in waiters {
            if cancelled { waiter.resume(throwing: CancellationError()) }
            else { waiter.resume() }
        }
    }

    private func requireCurrentLocalOperation(epoch: Int, location expectedLocation: LedgerLocation?) throws {
        try Task.checkCancellation()
        guard sceneReadable, sessionEpoch == epoch, location == expectedLocation else { throw CancellationError() }
    }

    private func activateLocalLedger(_ descriptor: LocalLedgerDescriptor,
                                     deferDerivedRefreshes: Bool = false) async throws {
        guard let localCatalog else { throw LedgerRepositoryError.capabilityUnavailable("local storage") }
        let generation = invalidateSession()
        stopImportIndexTracking()
        clearTransactionMutations()
        suspendWidgetCredential(allowRemoteRevocation: false)
        clearWidgetSnapshot()
        ledger = nil
        localPresentation = nil
        location = .local(descriptor.id)
        localLedgerName = descriptor.name
        if let prefetched = localStartupPrefetch?.repository, prefetched.descriptor == descriptor {
            // The startup read ran against this instance; keep it so `loadLedger`
            // can adopt that read instead of repeating it.
            repositories[.local(descriptor.id)] = prefetched
        } else {
            localStartupPrefetch?.task.cancel()
            localStartupPrefetch = nil
            repositories[.local(descriptor.id)] = localCatalog.repository(for: descriptor)
        }
        defaults.set(descriptor.id.uuidString, forKey: Self.activeLocalLedgerKey)
        defaults.set("local", forKey: Self.storageModeKey)
        passkeyAvailable = false
        accountPeriodBalancesAvailable = true
        phase = .checking
        guard let contextURL else { return }
        lockInterval = storedLockInterval(for: contextURL)
        setLocallyLocked(false, for: contextURL)
        clearBackgroundDate(for: contextURL)
        do {
            try await loadLedger(from: contextURL, generation: generation,
                deferLocalDerivedRefreshes: deferDerivedRefreshes)
            await prepareLocalAutomaticSync()
        } catch {
            guard generation == requestGeneration else { throw error }
            phase = .locked(authenticated: true)
            throw error
        }
    }

    func unlockLocalLedger() async {
        guard isLocal, !isAuthenticationBusy, applicationActive else { return }
        let coldStartup = phase == .checking
        isAuthenticationBusy = true
        systemAuthenticationInProgress = true
        errorMessage = nil
        let epoch = sessionEpoch
        let expectedLocation = location
        defer {
            isAuthenticationBusy = false
            systemAuthenticationInProgress = false
        }
        do {
            if localPrivacyProtectionEnabled {
                try await authenticateLocalLedger(epoch: epoch, location: expectedLocation,
                                                  revealsWhileInactive: true)
            }
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            if restoreRetainedLocalLedger() { return }
            // `start()` listed the catalog moments ago; only a later unlock rereads it.
            let listed = location.flatMap { current in localLedgers.first { LedgerLocation.local($0.id) == current } }
            if !coldStartup || listed == nil {
                await refreshLocalLedgers()
                try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            }
            guard case let .local(id) = location,
                  let descriptor = localLedgers.first(where: { $0.id == id }) else {
                throw LedgerRepositoryError.capabilityUnavailable(String(localized: "找不到本地账本，请重新选择"))
            }
            try await activateLocalLedger(descriptor, deferDerivedRefreshes: coldStartup)
        } catch {
            if expectedLocation == location {
                phase = .locked(authenticated: true)
                errorMessage = error.localizedDescription
            }
        }
    }

    /// A locked local session retains its current presentation only in memory.
    /// This path is reached after successful device authentication and the epoch check.
    private func restoreRetainedLocalLedger() -> Bool {
        guard case let .local(id) = location, localPresentation?.ledgerID == id,
              let ledger, ledger.sensitiveUnlocked, let contextURL else { return false }
        _ = invalidateRequests()
        setLocallyLocked(false, for: contextURL)
        clearBackgroundDate(for: contextURL)
        // Authentication just succeeded; the scene is returning to active even if
        // `applicationActive` hasn't been updated yet by the parallel scenePhase task.
        // Unconditionally show amounts and drop the privacy shield so the app reveals
        // content without a flash on Face ID / Touch ID unlock.
        amountsVisible = true
        privacyShielded = false
        phase = .ready
        scheduleLocalResumeRefresh(prepareAutomaticSync: true)
        return true
    }

    private func scheduleLocalResumeRefresh(prepareAutomaticSync: Bool = false) {
        guard let repository = localRepository, let presentation = localPresentation,
              presentation.ledgerID == repository.descriptor.id else { return }
        localResumeTask?.cancel()
        let id = UUID(), epoch = sessionEpoch, expectedLocation = location
        localResumeID = id
        localResumeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.localResumeID == id { self.localResumeTask = nil; self.localResumeID = nil }
            }
            do {
                let revision = try await repository.workspace.currentRevision()
                guard !Task.isCancelled, self.sessionEpoch == epoch, self.location == expectedLocation,
                      self.sceneReadable, self.phase == .ready else { return }
                if presentation.revisionID == nil || presentation.revisionID != revision?.id
                    || presentation.today != LedgerDateRange.today(now: self.ledgerNow()) {
                    await self.refresh()
                } else {
                    await self.ensureLocalOverviewCategories()
                }
                guard !Task.isCancelled, self.sessionEpoch == epoch, self.location == expectedLocation,
                      self.sceneReadable, self.phase == .ready else { return }
                if prepareAutomaticSync { await self.prepareLocalAutomaticSync() }
            } catch {
                guard !Task.isCancelled, self.sessionEpoch == epoch, self.location == expectedLocation,
                      self.phase == .ready else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Leaves files, history and remote login credentials intact while changing
    /// the active context. This is also the local-mode equivalent of logout.
    func chooseLedger() {
        defaults.removeObject(forKey: Self.backgroundGitAuthorizationKey)
        LocalLedgerBackgroundSyncService.shared.setEnabled(false)
        _ = invalidateSession()
        localStartupPrefetch?.task.cancel()
        localStartupPrefetch = nil
        stopImportIndexTracking()
        clearTransactionMutations()
        resetGlobalSearch()
        suspendWidgetCredential()
        clearWidgetSnapshot()
        pendingWidgetExpenseDay = nil
        deferredWidgetExpenseDay = nil
        pendingExternalRoute = nil
        revealsBackgroundAgent = false
        agentPresented = false
        agentSheetOnScreen = false
        externalAccount = nil
        ledger = nil
        localPresentation = nil
        location = nil
        amountsVisible = false
        password = ""
        errorMessage = nil
        defaults.removeObject(forKey: Self.activeLocalLedgerKey)
        defaults.set("library", forKey: Self.storageModeKey)
        phase = .configuration
    }

    var localRepository: LocalLedgerRepository? {
        guard isLocal else { return nil }
        return (try? activeRepository) as? LocalLedgerRepository
    }

    /// The local ledger revision on screen; nil for a remote or closed ledger.
    /// It moves after every write, import and sync, so local reminders
    /// reschedule when it does.
    @Published private(set) var presentedLocalRevisionID: UUID?
    /// Plugins the open ledger declares and this app does not run. Derived
    /// from the version on screen, so it clears when one without them arrives.
    @Published private(set) var unsupportedPlugins: [String] = []
    /// The ledger can only be viewed. Pages disable their write actions by
    /// this; the repository refuses every write on its own.
    var isReadOnlyLedger: Bool { !unsupportedPlugins.isEmpty }
    /// What every page says about a read-only ledger, under its bar.
    var readOnlyNotice: String? {
        guard isReadOnlyLedger, phase == .ready, !privacyShielded else { return nil }
        return String(localized: "只读：插件 \(LedgerPluginNames.short(unsupportedPlugins)) 没有运行，结果可能与 Beancount 不同")
    }
    func blocksWrites(to transaction: LedgerTransaction) -> Bool {
        isReadOnlyLedger || transactionMutationPhase(for: transaction)?.blocksFurtherWrites == true
    }

    /// Whether the open local ledger has a transaction dated `day`
    /// (yyyy-MM-dd), entered in the app or imported. nil when it cannot tell:
    /// a remote or locked ledger, or a read that failed. The read does not
    /// change which revision writes are checked against.
    func localHasTransactions(on day: String) async -> Bool? {
        guard phase == .ready, let repository = localRepository,
              let revisionID = try? await repository.workspace.currentRevision()?.id,
              let page = try? await repository.candidatePage(start: day, end: LedgerWidgetDates.adding(1, to: day),
                  limit: 1, expectedRevisionID: revisionID) else { return nil }
        return !page.transactions.isEmpty
    }

    var localGitConfiguration: LocalGitConfiguration? {
        guard case let .local(id) = location else { return nil }
        return localLedgers.first(where: { $0.id == id })?.git
    }

    var localFolderConfiguration: LocalFolderSyncConfiguration? {
        guard case let .local(id) = location else { return nil }
        return localLedgers.first(where: { $0.id == id })?.folder
    }

    /// True when the open ledger exchanges versions with Git or an iCloud Drive folder.
    var hasLocalRemoteSync: Bool { localSyncConfigurationID != nil }

    private var localSyncConfigurationID: UUID? {
        guard case let .local(id) = location else { return nil }
        return localLedgers.first(where: { $0.id == id })?.syncConfigurationID
    }

    private static func syncMode(of descriptor: LocalLedgerDescriptor?) -> LocalStorageSyncStatus.Mode {
        if descriptor?.disk != nil { return .disk }
        if descriptor?.folder != nil { return .folder }
        return descriptor?.git == nil ? .device : .git
    }

    static var localDeviceName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }

    /// Adds the ledger shared in an iCloud Drive folder by another device.
    func importFolderLedger(_ url: URL) async {
        guard !isLocalOperationBusy, !isAuthenticationBusy, let localCatalog else { return }
        isLocalOperationBusy = true
        errorMessage = nil
        let epoch = sessionEpoch
        let expectedLocation = location
        defer { isLocalOperationBusy = false }
        do {
            try await authenticateLocalLedger(epoch: epoch, location: expectedLocation)
            let descriptor = try await localCatalog.importFolder(url, deviceName: Self.localDeviceName)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            await refreshLocalLedgers()
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            try await activateLocalLedger(descriptor)
            greetFirstLedger(descriptor, .imported(name: descriptor.name))
        } catch is CancellationError { } catch { errorMessage = error.localizedDescription }
    }

    /// Adds a ledger that another device keeps in the app's iCloud container.
    func importICloudLedger(folder: String) async {
        guard !isLocalOperationBusy, !isAuthenticationBusy, let localCatalog else { return }
        isLocalOperationBusy = true
        errorMessage = nil
        let epoch = sessionEpoch
        let expectedLocation = location
        defer { isLocalOperationBusy = false }
        do {
            try await authenticateLocalLedger(epoch: epoch, location: expectedLocation)
            let descriptor = try await localCatalog.importICloud(folder: folder, deviceName: Self.localDeviceName)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            await refreshLocalLedgers()
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            try await activateLocalLedger(descriptor)
            // The assistant's history follows the ledger to this device.
            LedgerAgentCloudSync.shared.turnOnICloudIfAvailable()
            greetFirstLedger(descriptor, .imported(name: descriptor.name))
        } catch is CancellationError { } catch { errorMessage = error.localizedDescription }
    }

    /// The iCloud container folders of ledgers already in the library.
    var localICloudFolders: Set<String> { Set(localLedgers.compactMap { $0.folder?.container }) }

    /// Syncs the open ledger through the app's iCloud container.
    func configureLocalICloud() async throws {
        try await configureLocalFolderSync { catalog, id in
            try await catalog.configureICloud(ledgerID: id, deviceName: Self.localDeviceName)
        }
        LedgerAgentCloudSync.shared.turnOnICloudIfAvailable()
    }

    func configureLocalFolder(_ url: URL) async throws {
        try await configureLocalFolderSync { catalog, id in
            try await catalog.configureFolder(ledgerID: id, folder: url, deviceName: Self.localDeviceName)
        }
    }

    private func configureLocalFolderSync(
        _ configure: (LocalLedgerCatalog, UUID) async throws -> LocalLedgerDescriptor
    ) async throws {
        guard phase == .ready, applicationActive, !isStorageSyncBusy, case let .local(id) = location, let localCatalog else {
            throw LocalLedgerError.operationFailed(String(localized: "请先解锁本地账本，等待当前同步结束。"))
        }
        isStorageSyncBusy = true
        defer { isStorageSyncBusy = false }
        let epoch = sessionEpoch
        let descriptor = try await configure(localCatalog, id)
        try requireCurrentLocalOperation(epoch: epoch, location: .local(id))
        repositories[.local(id)] = localCatalog.repository(for: descriptor)
        await refreshLocalLedgers()
        if let configurationID = descriptor.syncConfigurationID {
            defaults.removeObject(forKey: Self.automaticSyncPausedPrefix + configurationID.uuidString)
        }
        localSyncCoordinator?.resume()
        await prepareLocalAutomaticSync()
    }

    func disconnectLocalFolder() async throws {
        guard phase == .ready, applicationActive, !isStorageSyncBusy, case let .local(id) = location, let localCatalog else {
            throw LocalLedgerError.operationFailed(String(localized: "请先解锁本地账本，等待当前同步结束。"))
        }
        isStorageSyncBusy = true
        defer { isStorageSyncBusy = false }
        let epoch = sessionEpoch
        let descriptor = try await localCatalog.disconnectFolder(ledgerID: id)
        try requireCurrentLocalOperation(epoch: epoch, location: .local(id))
        repositories[.local(id)] = localCatalog.repository(for: descriptor)
        defaults.removeObject(forKey: Self.backgroundGitAuthorizationKey)
        localSyncCoordinator?.setEligible(false)
        LocalLedgerBackgroundSyncService.shared.setEnabled(false)
        localSyncStatus = nil
        await refreshLocalLedgers()
    }

    func importGitLedger(repositoryURL: String, branch: String, name: String,
                         entrypoint: String, credential: LocalGitCredential?) async {
        guard !isLocalOperationBusy, !isAuthenticationBusy, let localCatalog else { return }
        isLocalOperationBusy = true
        errorMessage = nil
        let epoch = sessionEpoch
        let expectedLocation = location
        defer { isLocalOperationBusy = false }
        do {
            try await authenticateLocalLedger(epoch: epoch, location: expectedLocation)
            let descriptor = try await localCatalog.importGit(repositoryURL: repositoryURL, branch: branch,
                name: name, entrypoint: entrypoint, credential: credential)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            await refreshLocalLedgers()
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            try await activateLocalLedger(descriptor)
        } catch is CancellationError { } catch { errorMessage = error.localizedDescription }
    }

    func configureLocalGit(repositoryURL: String, branch: String, credential: LocalGitCredential?) async throws {
        guard phase == .ready, applicationActive, !isStorageSyncBusy, case let .local(id) = location, let localCatalog else {
            throw LocalLedgerError.operationFailed(String(localized: "请先解锁本地账本，等待当前同步结束。"))
        }
        isStorageSyncBusy = true
        defer { isStorageSyncBusy = false }
        let epoch = sessionEpoch
        let descriptor = try await localCatalog.configureGit(ledgerID: id, repositoryURL: repositoryURL,
            branch: branch, credential: credential)
        try requireCurrentLocalOperation(epoch: epoch, location: .local(id))
        repositories[.local(id)] = localCatalog.repository(for: descriptor)
        await refreshLocalLedgers()
        defaults.removeObject(forKey: Self.automaticSyncPausedPrefix + (descriptor.git?.id.uuidString ?? ""))
        localSyncCoordinator?.resume()
        await prepareLocalAutomaticSync()
    }

    func disconnectLocalGit() async throws {
        guard phase == .ready, applicationActive, !isStorageSyncBusy, case let .local(id) = location, let localCatalog else {
            throw LocalLedgerError.operationFailed(String(localized: "请先解锁本地账本，等待当前同步结束。"))
        }
        isStorageSyncBusy = true
        defer { isStorageSyncBusy = false }
        let epoch = sessionEpoch
        let descriptor = try await localCatalog.disconnectGit(ledgerID: id)
        try requireCurrentLocalOperation(epoch: epoch, location: .local(id))
        repositories[.local(id)] = localCatalog.repository(for: descriptor)
        defaults.removeObject(forKey: Self.backgroundGitAuthorizationKey)
        localSyncCoordinator?.setEligible(false)
        LocalLedgerBackgroundSyncService.shared.setEnabled(false)
        localSyncStatus = nil
        await refreshLocalLedgers()
    }

    func synchronizeLocalStorage() async throws -> LocalStorageSyncStatus {
        guard phase == .ready, applicationActive, !isStorageSyncBusy, let repository = localRepository else {
            throw LocalLedgerError.operationFailed(String(localized: "请先解锁本地账本，等待当前同步结束。"))
        }
        isStorageSyncBusy = true
        let epoch = sessionEpoch
        let expectedLocation = location
        var succeeded = false
        defer {
            isStorageSyncBusy = false
            if succeeded, epoch == sessionEpoch, location == expectedLocation {
                updateLocalSyncEligibility()
                localSyncCoordinator?.resume()
            }
        }
        let previousRevisionID = await repository.presentedRevisionID
        let status: LocalStorageSyncStatus
        do {
            status = try await repository.synchronize()
        } catch {
            guard epoch == sessionEpoch, location == expectedLocation else { throw error }
            let latest = try? await repository.storageStatus()
            guard epoch == sessionEpoch, location == expectedLocation else { throw error }
            if latest?.phase == .conflicted {
                localSyncStatus = latest
            } else {
                localSyncStatus = .init(mode: latest?.mode ?? Self.syncMode(of: repository.descriptor),
                    phase: .failed, lastSyncedAt: latest?.lastSyncedAt, baseCommit: latest?.baseCommit,
                    message: latest?.message ?? error.localizedDescription)
            }
            throw error
        }
        guard epoch == sessionEpoch, location == expectedLocation else { throw CancellationError() }
        localSyncStatus = status
        if let configurationID = localSyncConfigurationID {
            defaults.removeObject(forKey: Self.automaticSyncPausedPrefix + configurationID.uuidString)
        }
        succeeded = true
        let currentRevisionID = try? await repository.workspace.currentRevision()?.id
        if epoch == sessionEpoch, location == expectedLocation, phase == .ready, applicationActive {
            if previousRevisionID == nil || previousRevisionID != currentRevisionID {
                await refresh()
            }
        }
        return status
    }

    func resolveLocalStorageConflicts(keepingLocal: Bool) async throws -> LocalStorageSyncStatus {
        guard phase == .ready, applicationActive, !isStorageSyncBusy, let repository = localRepository else {
            throw LocalLedgerError.operationFailed(String(localized: "请先解锁本地账本，等待当前同步结束。"))
        }
        isStorageSyncBusy = true
        let epoch = sessionEpoch
        let expectedLocation = location
        var succeeded = false
        defer {
            isStorageSyncBusy = false
            if succeeded, epoch == sessionEpoch, location == expectedLocation {
                updateLocalSyncEligibility()
                localSyncCoordinator?.resume()
            }
        }
        let status = try await repository.resolveSyncConflicts(keepingLocal: keepingLocal)
        guard epoch == sessionEpoch, location == expectedLocation else { throw CancellationError() }
        localSyncStatus = status
        if let configurationID = localSyncConfigurationID {
            defaults.removeObject(forKey: Self.automaticSyncPausedPrefix + configurationID.uuidString)
        }
        succeeded = true
        if epoch == sessionEpoch, location == expectedLocation, phase == .ready, applicationActive {
            await refresh()
        }
        return status
    }

    /// Production opts in explicitly; fixture sessions never start network work.
    func startLocalAutomaticSyncServices() {
        guard automaticLocalSyncServicesEnabled, localSyncCoordinator == nil else { return }
        localSyncCoordinator = LocalLedgerAutoSyncCoordinator(timing: Self.localAutoSyncTiming) { [weak self] in
            guard let self else { return .paused }
            return await self.runAutomaticLocalSync(background: false)
        }
        localSaveObserver = NotificationCenter.default.publisher(for: LocalLedgerRepository.didSaveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let id = notification.object as? UUID else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.location == .local(id) else { return }
                    let epoch = self.sessionEpoch
                    let status = try? await self.localRepository?.storageStatus()
                    guard self.sessionEpoch == epoch, self.location == .local(id) else { return }
                    self.localSyncStatus = status
                    self.localSyncCoordinator?.localChangesSaved()
                }
            }
        // Another device's new head in the open ledger's iCloud folder syncs
        // right away instead of at the next periodic sync.
        iCloudObserver = LedgerICloudMonitor.shared.observe { [weak self] paths in
            // Assistant files only, never the ledger.json each sync rewrites,
            // so this device's own sync does not wake itself in a loop.
            let assistant = "/" + LedgerICloud.assistantName + "/" + LedgerAgentSyncLayout.ledgersName + "/"
            if LedgerAgentCloudSync.shared.usesICloud,
               paths.contains(where: { $0.contains(assistant) && $0.contains("/" + LedgerAgentSyncLayout.filesName + "/") }) {
                LedgerAgentCloudSync.shared.remoteChanged()
            }
            guard let self, let folder = self.localFolderConfiguration, let container = folder.container else { return }
            let devices = "/" + LedgerICloud.ledgersName + "/" + container + "/" + FolderSyncLayout.devicesName + "/"
            let own = folder.id.uuidString + ".json"
            if paths.contains(where: { $0.contains(devices) && !$0.hasSuffix(own) }) {
                self.localSyncCoordinator?.requestSync()
            }
        }
        updateLocalSyncEligibility()
    }

    /// Platform connectivity is supplied by the app entry point. Fixture sessions
    /// can drive this boundary without depending on the simulator host's network.
    func updateLocalSyncNetworkAvailability(_ reachable: Bool) {
        guard automaticLocalSyncServicesEnabled else { return }
        let restored = reachable && !localNetworkAvailable
        localNetworkAvailable = reachable
        updateLocalSyncEligibility()
        if restored { localSyncCoordinator?.networkRestored() }
    }

    func setLocalAutomaticSyncEnabled(_ enabled: Bool) async {
        guard let configurationID = localSyncConfigurationID else { return }
        defaults.set(!enabled, forKey: Self.automaticSyncDisabledPrefix + configurationID.uuidString)
        localAutomaticSyncEnabled = enabled
        if enabled {
            defaults.removeObject(forKey: Self.automaticSyncPausedPrefix + configurationID.uuidString)
            await prepareLocalAutomaticSync()
            localSyncCoordinator?.resume()
        } else {
            backgroundLocalSyncTask?.cancel()
        }
        updateLocalSyncEligibility()
    }

    private func prepareLocalAutomaticSync() async {
        guard automaticLocalSyncServicesEnabled, let repository = localRepository,
              repository.descriptor.syncConfigurationID != nil, phase == .ready else { return }
        startLocalAutomaticSyncServices()
        let epoch = sessionEpoch
        let authorization = backgroundAuthorization(for: repository.descriptor)
        do {
            if defaults.string(forKey: Self.backgroundGitAuthorizationKey) != authorization {
                // Folder sync has no Keychain credential; only the workspace needs preparing.
                try await LocalLedgerBackgroundProtection.prepareForBackgroundSync(
                    rootDirectory: repository.workspace.rootDirectory,
                    configurationID: repository.descriptor.git?.id)
            }
            let status = try await repository.storageStatus()
            guard epoch == sessionEpoch, location == .local(repository.descriptor.id), phase == .ready else { return }
            defaults.set(authorization, forKey: Self.backgroundGitAuthorizationKey)
            localSyncStatus = status
            localSyncCoordinator?.resume()
            updateLocalSyncEligibility()
        } catch {
            guard epoch == sessionEpoch else { return }
            localSyncStatus = .init(mode: Self.syncMode(of: repository.descriptor), phase: .failed,
                message: String(localized: "后台同步准备失败：\(error.localizedDescription)"))
        }
    }

    private func backgroundAuthorization(for descriptor: LocalLedgerDescriptor) -> String {
        descriptor.id.uuidString + ":" + (descriptor.syncConfigurationID?.uuidString ?? "")
    }

    private func allowsAutomaticSync(_ descriptor: LocalLedgerDescriptor) -> Bool {
        guard automaticLocalSyncServicesEnabled, let configurationID = descriptor.syncConfigurationID else { return false }
        return defaults.string(forKey: Self.activeLocalLedgerKey) == descriptor.id.uuidString
            && defaults.string(forKey: Self.backgroundGitAuthorizationKey) == backgroundAuthorization(for: descriptor)
            && !defaults.bool(forKey: Self.automaticSyncDisabledPrefix + configurationID.uuidString)
            && !defaults.bool(forKey: Self.automaticSyncPausedPrefix + configurationID.uuidString)
    }

    private func updateLocalSyncEligibility() {
        guard automaticLocalSyncServicesEnabled else { return }
        let descriptor = localLedgers.first { location == .local($0.id) }
        let authorized = descriptor.map(allowsAutomaticSync) ?? false
        // Folder sync writes to the local iCloud Drive copy, which uploads on its own once online.
        let reachable = localNetworkAvailable || descriptor?.folder != nil
        localSyncCoordinator?.setEligible(authorized && applicationActive && phase == .ready && reachable)
        // A process started in the background (a shortcut, a system task) gets
        // here before it has read the catalog. Not knowing the ledger yet must
        // not cancel the runs already asked for: only a visit would ask again.
        if descriptor == nil, case .local = location { return }
        LocalLedgerBackgroundSyncService.shared.setEnabled(authorized)
    }

    /// Called by BGTaskScheduler on warm and cold launches; never unlocks the UI.
    func performBackgroundLocalSync() async -> Bool {
        guard automaticLocalSyncServicesEnabled else { return false }
        // A cold background launch also reports its scene as backgrounded, and
        // that flush can be running already: this run is the same one.
        if let running = backgroundLocalSyncTask {
            return await withTaskCancellationHandler { await running.value } onCancel: { running.cancel() }
        }
        let work = Task { @MainActor [weak self] in
            guard let self else { return false }
            return await self.runAutomaticLocalSync(background: true) == .success
        }
        backgroundLocalSyncTask = work
        defer { backgroundLocalSyncTask = nil }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    #if os(iOS)
    /// Flushes any pending sync right as the app transitions to the background.
    /// Obtains a short background execution assertion from iOS so writes and pushes finish.
    func flushBackgroundLocalSyncIfNeeded() async {
        guard automaticLocalSyncServicesEnabled, isLocal else { return }
        let descriptor = localLedgers.first { location == .local($0.id) }
        guard let descriptor, allowsAutomaticSync(descriptor) else { return }

        var backgroundTaskID = UIBackgroundTaskIdentifier.invalid
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "ledger.flush-local-sync") {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }

        _ = await performBackgroundLocalSync()

        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }
    #endif

    private func runAutomaticLocalSync(background: Bool) async -> LocalLedgerAutoSyncCoordinator.Outcome {
        if isStorageSyncBusy && background {
            // Give any concurrent foreground save/sync up to 2 seconds to finish yielding.
            for _ in 0..<20 {
                if !isStorageSyncBusy { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        guard !Task.isCancelled, !isStorageSyncBusy, let localCatalog else { return .retryableFailure }
        if !background, (!applicationActive || phase != .ready) { return .retryableFailure }
        isStorageSyncBusy = true
        defer { isStorageSyncBusy = false }
        let epoch = sessionEpoch
        var descriptor: LocalLedgerDescriptor?
        var repository: LocalLedgerRepository?
        do {
            let ledgers = try await localCatalog.list()
            guard !Task.isCancelled, epoch == sessionEpoch else { return .retryableFailure }
            localLedgers = visibleLedgers(ledgers)
            guard let active = ledgers.first(where: { allowsAutomaticSync($0) }) else {
                LocalLedgerBackgroundSyncService.shared.setEnabled(false)
                return .paused
            }
            descriptor = active
            LocalLedgerBackgroundSyncService.shared.setEnabled(true)
            let current = localCatalog.repository(for: active)
            repository = current
            let previous = try await current.storageStatus()
            if previous.phase == .conflicted { throw LocalStorageError.conflicts(previous.conflictPaths) }
            try Task.checkCancellation()
            guard epoch == sessionEpoch, allowsAutomaticSync(active) else { return .paused }
            if location == .local(active.id) {
                localSyncStatus = .init(mode: Self.syncMode(of: active), phase: .synchronizing,
                    lastSyncedAt: previous.lastSyncedAt, baseCommit: previous.baseCommit)
            }
            if background, let shown = widgetSnapshotStore.load(),
               !shown.covers(today: LedgerDateRange.today(now: ledgerNow())) {
                // A new day needs no network, and a slow or failing exchange can
                // use up the time the system gave this run.
                _ = try? await publishSyncedWidget(of: active, repository: current,
                    revisionID: try await current.workspace.currentRevision()?.id, epoch: epoch, confirming: false)
                try Task.checkCancellation()
                guard epoch == sessionEpoch, allowsAutomaticSync(active) else { return .paused }
            }
            let status = try await current.synchronize()
            try Task.checkCancellation()
            guard epoch == sessionEpoch, allowsAutomaticSync(active) else { return .paused }
            if location == .local(active.id) { localSyncStatus = status }
            let currentRevisionID = try await current.workspace.currentRevision()?.id
            let published = try await publishSyncedWidget(of: active, repository: current,
                revisionID: currentRevisionID, epoch: epoch, confirming: background)
            // Only reload the presented ledger when the exchange actually moved
            // it. A push after a local save advances `baseCommit` but leaves the
            // workspace revision alone, and the save already refreshed onto that
            // revision; only a pull or merge commits a new one. `baseCommit`
            // stays a sync-status detail.
            let presented = location == .local(active.id)
            if presented, !background, epoch == sessionEpoch, phase == .ready, applicationActive,
               Self.automaticSyncRequiresRefresh(currentRevisionID: currentRevisionID,
                   presentedRevisionID: localPresentation?.revisionID) {
                await refresh()
            }
            guard !Task.isCancelled, epoch == sessionEpoch else { return .retryableFailure }
            LocalLedgerBackgroundSyncService.shared.setEnabled(allowsAutomaticSync(active))
            // Writes made during fetch/push remain pending and get another attempt.
            return status.phase == .pending || !published ? .retryableFailure : .success
        } catch {
            guard !Task.isCancelled, epoch == sessionEpoch else { return .retryableFailure }
            let status = try? await repository?.storageStatus()
            guard !Task.isCancelled, epoch == sessionEpoch else { return .retryableFailure }
            if repository != nil { localSyncStatus = status }
            let pause = Self.automaticSyncRequiresAttention(error)
            if let configurationID = descriptor?.syncConfigurationID, pause {
                defaults.set(true, forKey: Self.automaticSyncPausedPrefix + configurationID.uuidString)
                LocalLedgerBackgroundSyncService.shared.setEnabled(false)
            }
            if let descriptor, location == .local(descriptor.id), localSyncStatus?.phase != .conflicted {
                localSyncStatus = .init(mode: Self.syncMode(of: descriptor), phase: .failed,
                    lastSyncedAt: localSyncStatus?.lastSyncedAt, baseCommit: localSyncStatus?.baseCommit,
                    message: error.localizedDescription)
            }
            return pause ? .paused : .retryableFailure
        }
    }

    /// Rebuilding the widget costs five reports, and this runs on every periodic
    /// tick, so a snapshot of this revision and this day stays. `confirming`
    /// then moves only the time it shows: the exchange found nothing newer.
    private func publishSyncedWidget(of descriptor: LocalLedgerDescriptor, repository: LocalLedgerRepository,
                                     revisionID: UUID?, epoch: Int, confirming: Bool) async throws -> Bool {
        let now = ledgerNow()
        let today = LedgerDateRange.today(now: now)
        var published = true
        var changed = false
        if let revisionID, widgetSnapshotStore.isCurrent(revisionID: revisionID, today: today) {
            if confirming {
                changed = try widgetSnapshotStore.confirmCurrent(revisionID: revisionID, today: today, now: now)
            }
        } else {
            let origin = URL(string: "ledger-local://" + descriptor.id.uuidString.lowercased())!
            (published, changed) = try await LocalLedgerWidgetPublisher.refreshReportingChange(repository: repository,
                valuationCurrency: storedValuationCurrency(for: origin), store: widgetSnapshotStore, now: now) {
                    !Task.isCancelled && self.sessionEpoch == epoch && self.allowsAutomaticSync(descriptor)
                }
        }
        #if canImport(WidgetKit)
        if changed { WidgetCenter.shared.reloadAllTimelines() }
        #endif
        return published
    }

    /// The presentation is keyed by workspace revision, so a sync needs a reload
    /// exactly when the workspace now sits on a revision nobody has presented.
    nonisolated static func automaticSyncRequiresRefresh(currentRevisionID: UUID?, presentedRevisionID: UUID?) -> Bool {
        guard let currentRevisionID else { return false }
        return currentRevisionID != presentedRevisionID
    }

    static func automaticSyncRequiresAttention(_ error: Error) -> Bool {
        if let error = error as? LocalStorageError {
            switch error {
            case .conflicts, .invalidGitConfiguration, .unsafeFile, .treeLimitExceeded,
                 .corruptSyncState, .emptyRepository, .emptySyncFolder, .gitUnavailable: return true
            case .synchronizationInProgress: return false
            case .gitFailure: break
            }
        }
        if let failure = error as? LocalGitTransportFailure { return failure.requiresAttention }
        if error is EmbeddedBeancountValidator.ValidationError { return true }
        return false
    }

    /// The open local ledger's recurring entries.
    func recurringRules() async throws -> LedgerRecurringSnapshot {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("recurring entries")
        }
        return try await localRepository.recurringRules()
    }

    /// Adds, changes, skips a period of or deletes a recurring entry in one
    /// validated change, then presents the new revision.
    func editRecurring(_ change: @escaping @Sendable (inout LedgerRecurringFile) throws -> Void) async throws {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("local writes")
        }
        let epoch = sessionEpoch
        try await localRepository.editRecurring(change)
        guard epoch == sessionEpoch else { throw CancellationError() }
        await refresh()
    }

    func addLocalTransaction(_ entry: LedgerTransactionEntry) async throws {
        guard phase == .ready, let localRepository else {
            throw LedgerRepositoryError.capabilityUnavailable("local writes")
        }
        let epoch = sessionEpoch
        cancelLocalTransactionReaders()
        do {
            try await localRepository.addTransaction(entry: entry)
        } catch {
            // Nothing was appended, so no refresh follows; the list still needs
            // a signal to re-read the window the line above revoked.
            if epoch == sessionEpoch { localTransactionReloadID &+= 1 }
            throw error
        }
        guard epoch == sessionEpoch else { throw CancellationError() }
        LedgerSaveNotices.post(String(localized: "已记账"))
        // The refresh owns the reload signal: a new revision changes the list's
        // request key, a same-revision refresh bumps it. Bumping here as well
        // restarted the list's window read a second time after every save.
        let reloadID = localTransactionReloadID
        let presentedRevision = localPresentation?.revisionID
        await refresh()
        if epoch == sessionEpoch, localTransactionReloadID == reloadID,
           localPresentation?.revisionID == presentedRevision {
            localTransactionReloadID &+= 1
        }
    }

    func addAccount(
        account: String,
        alias: String,
        currency: String,
        date: String,
        openingBalance: String? = nil
    ) async throws {
        guard phase == .ready else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        let input = LedgerAccountInput(date: date, account: account, alias: alias, currency: currency)
        let epoch = sessionEpoch
        if let localRepository {
            var balanceDecimal: Decimal?
            if let raw = openingBalance?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                guard let parsed = Self.parseOpeningBalance(raw) else {
                    throw LocalLedgerError.invalidConfiguration(String(localized: "期初余额格式无法识别，请输入数字，例如 1000.50"))
                }
                balanceDecimal = parsed
            }
            var accounts = [input]
            var entry: LedgerTransactionEntry?
            if let balanceDecimal, balanceDecimal != 0 {
                let equity = "Equity:Opening-Balances"
                // Only onboarding-created ledgers open the equity account; an
                // imported ledger needs it opened alongside the new account, at
                // inception so later backdated opening balances still validate.
                let equityIsOpen = ledger?.accounts.contains(where: { $0.account == equity }) ?? false
                if !equityIsOpen {
                    accounts.insert(LedgerAccountInput(date: "1970-01-01", account: equity, alias: "", currency: ""), at: 0)
                }
                let isLiability = account.hasPrefix("Liabilities:")
                let isPositive = balanceDecimal > 0
                let accountAmount = isLiability ? (isPositive ? "-\(balanceDecimal)" : "\(abs(balanceDecimal))") : "\(balanceDecimal)"
                let equityAmount = isLiability ? "\(balanceDecimal)" : (isPositive ? "-\(balanceDecimal)" : "\(abs(balanceDecimal))")
                entry = LedgerTransactionEntry(
                    date: date,
                    flag: "*",
                    payee: "",
                    narration: String(localized: "期初余额"),
                    tags: [],
                    links: [],
                    postings: [
                        LedgerTransactionEntryPosting(account: account, amount: accountAmount, currency: currency),
                        LedgerTransactionEntryPosting(account: equity, amount: equityAmount, currency: currency)
                    ]
                )
            }
            // One revision: a rejected opening balance leaves no `open` behind,
            // so saving again cannot write a duplicate.
            try await localRepository.addAccounts(accounts, openingEntry: entry)
            guard epoch == sessionEpoch else { throw CancellationError() }
        } else {
            _ = try await performSensitiveRequest { repository in
                try await repository.addAccount(input: input)
            }
        }
        await refresh()
    }

    /// Renames, redraws, closes or reopens accounts the ledger already has, as
    /// one validated write.
    func applyAccountOperations(_ operations: [LedgerAccountOperation]) async throws {
        guard phase == .ready else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        let epoch = sessionEpoch
        if let localRepository {
            try await localRepository.applyAccountOperations(operations)
            guard epoch == sessionEpoch else { throw CancellationError() }
        } else {
            _ = try await performSensitiveRequest { repository in
                try await repository.applyAccountOperations(operations)
            }
        }
        await refresh()
    }

    /// Only the ledger on this device leaves hidden accounts out.
    var canHideAccounts: Bool { isLocal && !isReadOnlyLedger }

    /// Takes an account off the pages and out of the statistics, or brings it back.
    func setAccountHidden(_ hidden: Bool, account: String) async throws {
        try await applyAccountOperations([
            LedgerAccountOperation(kind: .update, date: LedgerDateRange.today(now: ledgerNow()), account: account, hidden: hidden),
        ])
    }

    /// Reads an opening balance typed on a `.decimalPad`, which shows the
    /// locale's decimal separator ("12,50" in de_DE). Anything that is not a
    /// plain number returns nil instead of a truncated prefix.
    nonisolated static func parseOpeningBalance(_ raw: String, locale: Locale = .current) -> Decimal? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let separator = locale.decimalSeparator, separator != "." {
            text = text.replacingOccurrences(of: separator, with: ".")
        }
        guard text.range(of: #"^-?([0-9]+(\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil else {
            return nil
        }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    func reconcileAccount(
        account: String,
        actualAmount: String,
        balanceDate: String,
        adjustmentDate: String
    ) async throws -> LedgerReconciliationResult {
        guard phase == .ready else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        let request = LedgerReconcileRequest(
            account: account,
            actualAmount: actualAmount,
            balanceDate: balanceDate,
            adjustmentDate: adjustmentDate
        )
        let result = try await performSensitiveRequest { repository in
            try await repository.reconcile(request: request)
        }
        await refresh()
        return result
    }

    /// The balance a reconciliation write on `date` diffs against, computed by
    /// the same server/core code as the write so the form's 差异 matches it.
    func reconciliationBalance(account: String, date: String) async throws -> LedgerReconciliationBalance {
        try await performSensitiveRequest(validatesRequestGeneration: false) { repository in
            try await repository.reconciliationBalance(account: account, date: date)
        }
    }

    func localReconciliationRows(start: String, end: String) async throws -> [LedgerReconciliationRow] {
        try Task.checkCancellation()
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        let snapshot = try await repository.reconciliationSnapshot(start: start, end: end, expectedRevisionID: context.revisionID)
        try validateLocalRead(context)
        let current = try await repository.workspace.currentRevision()
        try validateLocalRead(context)
        guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return snapshot.rows
    }

    func fetchReconciliationRows(start: String, end: String) async throws -> [LedgerReconciliationRow] {
        guard phase == .ready else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        let response = try await performSensitiveRequest { repository in
            try await repository.reconciliation(start: start, end: end)
        }
        return response.rows
    }

    func accountStatus(for account: String) -> LedgerAccountStatus? {
        ledger?.accountStatuses.first { $0.account == account }
    }

    func reconciliationRow(for account: String) -> LedgerReconciliationRow? {
        ledger?.reconciliationRows.first { $0.account == account }
    }

    func login() async {
        guard case let .locked(authenticated) = phase,
              let contextURL,
              !isAuthenticationBusy else { return }
        let candidate = password
        guard !candidate.isEmpty else {
            errorMessage = String(localized: "请输入账本密码")
            return
        }

        let generation = invalidateSession()
        isAuthenticationBusy = true
        defer { isAuthenticationBusy = false }
        errorMessage = nil
        do {
            try await remoteRepository(at: contextURL).login(password: candidate)
            guard generation == requestGeneration else {
                clearAuthenticationCookies(for: contextURL)
                return
            }
            password = ""
            try await loadLedger(from: contextURL, generation: generation)
            guard generation == requestGeneration, phase == .ready else { return }
            setLocallyLocked(false, for: contextURL)
            if let ledger {
                await ensureWidgetCredential(for: contextURL, valuationCurrency: ledger.valuationCurrency)
            }
        } catch {
            guard generation == requestGeneration else { return }
            password = ""
            errorMessage = error.localizedDescription
            phase = .locked(authenticated: authenticated)
        }
    }

    func loginWithPasskey() async {
        guard case let .locked(authenticated) = phase,
              let contextURL,
              passkeyAvailable,
              isTrustedNativePasskeyOrigin(contextURL),
              !isAuthenticationBusy else { return }
        let generation = invalidateSession()
        isAuthenticationBusy = true
        defer { isAuthenticationBusy = false }
        errorMessage = nil
        do {
            let repository = try remoteRepository(at: contextURL)
            let options = try await repository.passkeyLoginOptions()
            let assertion: PasskeyAssertion
            systemAuthenticationInProgress = true
            do {
                defer { systemAuthenticationInProgress = false }
                assertion = try await passkeyAuthenticator.authenticate(
                    options: options,
                    relyingPartyID: Self.passkeyRelyingPartyID
                )
            }
            try await repository.verifyPasskey(assertion: assertion)
            guard generation == requestGeneration else {
                clearAuthenticationCookies(for: contextURL)
                return
            }
            try await loadLedger(from: contextURL, generation: generation)
            guard generation == requestGeneration, phase == .ready else { return }
            setLocallyLocked(false, for: contextURL)
            if let ledger {
                await ensureWidgetCredential(for: contextURL, valuationCurrency: ledger.valuationCurrency)
            }
        } catch {
            guard generation == requestGeneration else { return }
            errorMessage = error.localizedDescription
            phase = .locked(authenticated: authenticated)
        }
    }

    func automaticallyUnlockIfNeeded() async {
        defer {
            // The shield kept up on return for this attempt gives way to the
            // unlock page once the attempt is over (or was never made) and the
            // ledger is still locked.
            if isLocal, case .locked = phase, applicationActive, !isAuthenticationBusy { privacyShielded = false }
        }
        let localStartup = isLocal && phase == .checking
        let awaitsAutomaticUnlock = phase == .locked(authenticated: true)
            || phase == .locked(authenticated: false) || localStartup
        guard applicationActive, awaitsAutomaticUnlock, canUseBiometricUnlock || localStartup,
              !automaticUnlockAttempted, !isAuthenticationBusy,
              !systemAuthenticationInProgress else { return }
        automaticUnlockAttempted = true
        await unlockWithBiometrics()
    }

    func unlockWithBiometrics() async {
        if isLocal {
            await unlockLocalLedger()
            return
        }
        guard case let .locked(authenticated) = phase,
              let contextURL,
              canUseBiometricUnlock,
              !isAuthenticationBusy else { return }
        automaticUnlockAttempted = true
        let generation = invalidateSession()
        isAuthenticationBusy = true
        defer { isAuthenticationBusy = false }
        errorMessage = nil
        do {
            let credential: QuickUnlockCredential
            systemAuthenticationInProgress = true
            do {
                defer { systemAuthenticationInProgress = false }
                credential = try await biometricStore.readCredential(
                    for: contextURL,
                    reason: String(localized: "使用 \(biometricTitle) 解锁账本金额")
                )
            }
            guard generation == requestGeneration else { return }
            let usesLocalMarker = credential.deviceID == "local-biometric"
            if ledger != nil {
                setLocallyLocked(false, for: contextURL)
                // Authentication just succeeded; unconditionally reveal content even if
                // applicationActive hasn't updated yet from the parallel scenePhase task.
                amountsVisible = true
                privacyShielded = false
                phase = .ready
            }

            var requiresCredentialMigration = usesLocalMarker
            var quickUnlockFailed = false
            if !usesLocalMarker {
                do {
                    try await remoteRepository(at: contextURL).verifyQuickUnlock(credential: credential)
                    guard generation == requestGeneration else {
                        clearAuthenticationCookies(for: contextURL)
                        return
                    }
                } catch {
                    guard generation == requestGeneration else { return }
                    quickUnlockFailed = true
                    requiresCredentialMigration = true
                }
            }

            var serverAccessConfirmed = false
            if ledger != nil {
                if applicationActive {
                    serverAccessConfirmed = await refreshAfterBiometricUnlock()
                }
            } else {
                try await loadLedger(from: contextURL, generation: generation)
                serverAccessConfirmed = phase == .ready
                if serverAccessConfirmed {
                    setLocallyLocked(false, for: contextURL)
                }
            }
            if case .locked = phase {
                setLocallyLocked(true, for: contextURL)
                if quickUnlockFailed {
                    errorMessage = String(localized: "Face ID 已通过，但服务器会话已过期，请输入密码重新连接")
                }
            } else {
                if requiresCredentialMigration, serverAccessConfirmed {
                    await migrateLocalBiometricCredential(
                        for: contextURL,
                        replacingDeviceID: usesLocalMarker ? nil : credential.deviceID
                    )
                } else if quickUnlockFailed {
                    errorMessage = String(localized: "Face ID 已解锁本机数据；服务器暂未同步，刷新后可使用密码重新连接")
                }
                if serverAccessConfirmed, phase == .ready, let ledger {
                    await ensureWidgetCredential(for: contextURL, valuationCurrency: ledger.valuationCurrency)
                }
            }
        } catch {
            guard generation == requestGeneration else { return }
            setLocallyLocked(true, for: contextURL)
            errorMessage = error.localizedDescription
            phase = .locked(authenticated: authenticated)
        }
    }

    func setBiometricUnlockEnabled(_ enabled: Bool) async {
        guard phase == .ready, let contextURL, !isBiometricSettingBusy else { return }
        guard enabled != hasBiometricUnlock else { return }
        isBiometricSettingBusy = true
        errorMessage = nil
        defer { isBiometricSettingBusy = false }

        if enabled {
            do {
                let repository = try remoteRepository(at: contextURL)
                let credential = try await repository.registerQuickUnlock(
                    deviceName: "Ledger iOS · \(biometricTitle)",
                    mode: "text"
                )
                guard phase == .ready, self.contextURL == contextURL else {
                    try? await repository.revokeQuickUnlock(deviceID: credential.deviceID)
                    return
                }
                do {
                    try biometricStore.save(credential, for: contextURL)
                } catch {
                    try? await repository.revokeQuickUnlock(deviceID: credential.deviceID)
                    throw error
                }
                if let ledger {
                    await ensureWidgetCredential(for: contextURL, valuationCurrency: ledger.valuationCurrency)
                }
            } catch {
                errorMessage = String(localized: "\(biometricTitle) 启用失败：\(error.localizedDescription)")
            }
            return
        }

        do {
            systemAuthenticationInProgress = true
            let credential: QuickUnlockCredential
            do {
                defer { systemAuthenticationInProgress = false }
                credential = try await biometricStore.readCredential(
                    for: contextURL,
                    reason: String(localized: "验证后停用 \(biometricTitle) 快速解锁")
                )
            }
            guard phase == .ready, self.contextURL == contextURL else { return }
            if widgetCredentialStore.isAvailable,
               let widgetCredential = try widgetCredentialStore.load(),
               widgetCredential.serverOrigin == contextURL.absoluteString {
                try await remoteRepository(at: contextURL).revokeQuickUnlock(deviceID: widgetCredential.deviceID)
                try widgetCredentialStore.suspend()
                try widgetCredentialStore.completeRevocation(deviceID: widgetCredential.deviceID)
                clearWidgetSnapshot()
            }
            if credential.deviceID != "local-biometric" {
                try await remoteRepository(at: contextURL).revokeQuickUnlock(deviceID: credential.deviceID)
                guard phase == .ready, self.contextURL == contextURL else { return }
            }
            biometricStore.deleteCredential(for: contextURL)
            recordWidgetRefreshStatus(.waitingForBiometrics)
        } catch {
            errorMessage = String(localized: "\(biometricTitle) 停用失败：\(error.localizedDescription)")
        }
    }

    func refreshWidgetRefreshStatus() {
        if !hasBiometricUnlock {
            widgetRefreshStatus = LedgerWidgetRefreshStatus(
                phase: .waitingForBiometrics,
                lastAttemptAt: widgetRefreshStatus.lastAttemptAt,
                lastSuccessAt: widgetRefreshStatus.lastSuccessAt
            )
            return
        }
        if let stored = widgetRefreshStatusStore.load() {
            widgetRefreshStatus = stored
        }
    }

    func retryWidgetBackgroundRefresh() async {
        guard phase == .ready,
              let contextURL,
              let ledger,
              !isWidgetRefreshBusy else { return }
        isWidgetRefreshBusy = true
        defer { isWidgetRefreshBusy = false }

        await ensureWidgetCredential(for: contextURL, valuationCurrency: ledger.valuationCurrency)
        refreshWidgetRefreshStatus()
        guard (try? widgetCredentialStore.load()) != nil else { return }

        let loader = LedgerWidgetTimelineLoader(
            credentialStore: widgetCredentialStore,
            snapshotStore: widgetSnapshotStore,
            statusStore: widgetRefreshStatusStore
        )
        _ = await loader.load(now: ledgerNow(), forceRefresh: true)
        refreshWidgetRefreshStatus()
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    func setLockInterval(_ interval: LedgerLockInterval) {
        guard let contextURL else { return }
        lockInterval = interval
        var intervals = defaults.dictionary(forKey: Self.lockIntervalsKey) as? [String: Int] ?? [:]
        intervals[contextURL.absoluteString] = interval.rawValue
        defaults.set(intervals, forKey: Self.lockIntervalsKey)
    }

    func refresh() async {
        _ = await refreshWithResult()
    }

    private func refreshWithResult() async -> Bool {
        guard phase == .ready, let contextURL, !isRangeLoading, !isValuationCurrencyLoading else { return false }
        let generation = invalidateRequests(preservingOverviewCategories: true, keepingTransactionRows: true)
        let presentedRevision = localPresentation?.revisionID
        // A newer revision already changes the list's request key. Signal only a
        // same-revision refresh, so one refresh restarts the window read once.
        defer {
            if generation == requestGeneration,
               localPresentation == nil || localPresentation?.revisionID == presentedRevision,
               !(isLocal && localTransactionWindow != nil) {
                localTransactionReloadID &+= 1
            }
        }
        do {
            try await loadLedger(from: contextURL, generation: generation)
            guard generation == requestGeneration else { return false }
            errorMessage = nil
            return true
        } catch {
            guard generation == requestGeneration, !Task.isCancelled,
                  !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return false }
            errorMessage = error.localizedDescription
            handleBootstrapSessionError(error, contextURL: contextURL)
            return false
        }
    }

    private func refreshAfterBiometricUnlock() async -> Bool {
        guard phase == .ready, let contextURL, !isRangeLoading, !isValuationCurrencyLoading else { return false }
        let generation = invalidateRequests()
        defer { if generation == requestGeneration { localTransactionReloadID &+= 1 } }
        do {
            try await loadLedger(
                from: contextURL,
                generation: generation,
                preserveCachedLedgerOnSensitiveLock: true
            )
            guard generation == requestGeneration else { return false }
            errorMessage = nil
            return true
        } catch {
            guard generation == requestGeneration else { return false }
            errorMessage = String(localized: "Face ID 已解锁本机数据；服务器同步失败：\(error.localizedDescription)")
            return false
        }
    }

    func setValuationCurrency(_ rawCurrency: String) async {
        guard let contextURL, phase == .ready, !isRangeLoading else { return }
        let currency = rawCurrency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !currency.isEmpty, currency != ledger?.valuationCurrency else { return }

        let generation = invalidateRequests()
        isValuationCurrencyLoading = true
        errorMessage = nil
        do {
            try await loadLedger(
                from: contextURL,
                generation: generation,
                valuationCurrency: currency
            )
            guard generation == requestGeneration else { return }
            isValuationCurrencyLoading = false
            startTransactionReconciliationIfNeeded()
        } catch {
            guard generation == requestGeneration else { return }
            isValuationCurrencyLoading = false
            handleBootstrapSessionError(error, contextURL: contextURL)
            startTransactionReconciliationIfNeeded()
        }
    }

    func accountDetail(for account: String, currency: String) async throws -> LedgerAccountDetail {
        guard phase == .ready, let contextURL else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        let generation = requestGeneration
        let range = selectedRange
        do {
            let detail = try await repository(at: contextURL).accountDetail(
                account: account,
                currency: currency,
                start: range.start,
                end: range.queryEndExclusive
            )
            guard generation == requestGeneration,
                  self.contextURL == contextURL,
                  phase == .ready else {
                throw CancellationError()
            }
            if accountPeriodBalancesAvailable && detail.hasPeriodBalances(start: range.start, end: range.queryEndExclusive) {
                return detail
            }
            return detail.filteredForLegacyServer(
                start: range.start,
                endExclusive: range.queryEndExclusive
            )
        } catch let error as LedgerAPIError {
            if case let .server(status, _) = error,
               status == 423,
               generation == requestGeneration,
               self.contextURL == contextURL,
               phase == .ready {
                clearSensitiveCookie(for: contextURL)
                ledger = nil
                amountsVisible = false
                phase = .locked(authenticated: true)
            }
            throw error
        }
    }

    var analysisPresentationID: Int { requestGeneration }

    /// What a report covers: the selected period in the ledger's currency, or
    /// for 投资 today's holdings in the page's own.
    private func analysisScope(_ kind: LedgerAnalysisResourceKind, contextURL: URL) -> (start: String, end: String, currency: String) {
        switch kind {
        case .incomeExpense:
            (selectedRange.start, selectedRange.queryEndExclusive,
             ledger?.valuationCurrency ?? storedValuationCurrency(for: contextURL))
        case .investments:
            ("", LedgerDateRange.today(now: ledgerNow()), investmentCurrency)
        }
    }

    /// The currency 投资 adds its holdings up in, kept per ledger. Until one is
    /// picked it follows the ledger's own.
    var investmentCurrency: String {
        let ledgerCurrency = ledger?.valuationCurrency ?? contextURL.map { storedValuationCurrency(for: $0) } ?? "CNY"
        guard let origin = contextURL?.absoluteString,
              let picked = (defaults.dictionary(forKey: Self.investmentCurrenciesKey) as? [String: String])?[origin] else {
            return ledgerCurrency
        }
        return picked
    }

    func setInvestmentCurrency(_ currency: String) {
        guard let origin = contextURL?.absoluteString, currency != investmentCurrency else { return }
        objectWillChange.send()
        var picked = defaults.dictionary(forKey: Self.investmentCurrenciesKey) as? [String: String] ?? [:]
        picked[origin] = currency
        defaults.set(picked, forKey: Self.investmentCurrenciesKey)
    }

    func analysisResource(_ kind: LedgerAnalysisResourceKind, forceRefresh: Bool = false) async throws -> LedgerAnalysisResource {
        guard phase == .ready, !privacyShielded, let contextURL else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        let generation = requestGeneration
        let range = selectedRange
        let scope = analysisScope(kind, contextURL: contextURL)
        let valuationCurrency = scope.currency
        let cacheKey = AnalysisCacheKey(kind: kind, start: scope.start, end: scope.end,
            currency: valuationCurrency, generation: generation, localRevision: localTransactionPresentationRevision)
        if !forceRefresh, let cached = analysisCache[cacheKey] { return cached }
        // The background prefetch and the page can ask for the same resource
        // at once; join the request already in flight instead of repeating it.
        if !forceRefresh, let pending = analysisInFlight[cacheKey] { return try await pending.value }
        let task = Task { @MainActor in
            try await self.fetchAnalysisResource(kind, cacheKey: cacheKey, contextURL: contextURL,
                range: range, valuationCurrency: valuationCurrency, generation: generation)
        }
        analysisInFlight[cacheKey] = task
        defer { if analysisInFlight[cacheKey] == task { analysisInFlight[cacheKey] = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private func fetchAnalysisResource(_ kind: LedgerAnalysisResourceKind, cacheKey: AnalysisCacheKey,
                                       contextURL: URL, range: LedgerDateRange, valuationCurrency: String,
                                       generation: Int) async throws -> LedgerAnalysisResource {
        do {
            let repository = try repository(at: contextURL)
            let resource: LedgerAnalysisResource
            switch kind {
            case .incomeExpense:
                async let dashboard = repository.dashboard(
                    start: range.start,
                    end: range.queryEndExclusive,
                    valuationCurrency: valuationCurrency
                )
                async let statement = repository.incomeStatement(
                    start: range.start,
                    end: range.queryEndExclusive,
                    valuationCurrency: valuationCurrency
                )
                let (dashboardValue, statementValue) = try await (dashboard, statement)
                resource = .incomeExpense(
                    LedgerIncomeExpenseAnalysis(
                        dashboard: dashboardValue,
                        statement: statementValue
                    )
                )
            case .investments:
                resource = .investments(try await repository.portfolio(
                    valuationCurrency: valuationCurrency, today: cacheKey.end))
            }
            guard generation == requestGeneration,
                  self.contextURL == contextURL,
                  phase == .ready, !privacyShielded else {
                throw CancellationError()
            }
            // Only the current presentation's resource kinds are retained.
            analysisCache = analysisCache.filter { $0.key.generation == generation && $0.key.localRevision == cacheKey.localRevision }
            analysisCache[cacheKey] = resource
            let displayKey = AnalysisDisplayKey(kind: kind, context: contextURL, start: cacheKey.start,
                end: cacheKey.end, currency: valuationCurrency)
            // Bounded: both kinds for the current range plus a few recent ranges.
            if analysisDisplayCache.count >= 9 { analysisDisplayCache.removeAll() }
            analysisDisplayCache[displayKey] = resource
            return resource
        } catch let error as LedgerAPIError {
            if case let .server(status, _) = error,
               status == 423,
               generation == requestGeneration,
               self.contextURL == contextURL,
               phase == .ready {
                clearSensitiveCookie(for: contextURL)
                ledger = nil
                amountsVisible = false
                phase = .locked(authenticated: true)
            }
            throw error
        }
    }

    func cachedAnalysisResource(_ kind: LedgerAnalysisResourceKind) -> LedgerAnalysisResource? {
        guard phase == .ready, !privacyShielded, let contextURL else { return nil }
        let scope = analysisScope(kind, contextURL: contextURL)
        let key = AnalysisCacheKey(kind: kind, start: scope.start, end: scope.end,
            currency: scope.currency, generation: requestGeneration, localRevision: localTransactionPresentationRevision)
        if let current = analysisCache[key] { return current }
        // Possibly one refresh old; the page replaces it as soon as the
        // current generation's resource arrives.
        return analysisDisplayCache[AnalysisDisplayKey(kind: kind, context: contextURL, start: scope.start,
            end: scope.end, currency: scope.currency)]
    }

    /// Warms income/expense for the selected range at low priority after the
    /// ledger loads, so the page opens on data instead of a spinner.
    private func prefetchAnalysis() {
        analysisPrefetchTask?.cancel()
        let generation = requestGeneration
        analysisPrefetchTask = Task(priority: .utility) { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled, generation == self.requestGeneration,
                  self.phase == .ready, !self.privacyShielded else { return }
            _ = try? await self.analysisResource(.incomeExpense)
        }
    }

    func importDocuments() async throws -> [LedgerImportDocument] {
        try await performSensitiveRequest { repository in
            try await repository.importDocuments()
        }
    }

    func importProviders() async throws -> [LedgerImportProviderInfo] {
        try await performSensitiveRequest { repository in
            try await repository.importProviders()
        }
    }

    func gmailAutomation() async throws -> (LedgerGmailStatus, [LedgerGmailPendingImport]) {
        try await performGmailRequest { repository in
            async let status = repository.gmailStatus()
            async let pending = repository.gmailPendingImports()
            return try await (status, pending)
        }
    }

    func connectGmail() async throws -> URL {
        let url = try await performGmailRequest { repository in
            let response = try await repository.gmailConnect()
            return response.url
        }
        guard let contextURL,
              let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
              .first(where: { $0.name == "state" })?.value,
              !state.isEmpty else {
            throw LedgerAPIError.invalidResponse
        }
        storePendingGmailOAuthState(state, for: contextURL)
        gmailOAuthResult = nil
        return url
    }

    func syncGmail(pendingID: String? = nil) async throws -> LedgerGmailSyncResult {
        try await performGmailRequest { repository in
            try await repository.gmailSync(pendingID: pendingID)
        }
    }

    func disconnectGmail() async throws {
        try await performGmailRequest { repository in
            try await repository.gmailDisconnect()
        }
        if let contextURL { clearPendingGmailOAuthState(for: contextURL) }
        gmailOAuthResult = nil
    }

    func gmailPendingImport(id: String) async throws -> LedgerGmailPendingDetail {
        try await performGmailRequest { repository in
            try await repository.gmailPendingImport(id: id)
        }
    }

    func dismissGmailPendingImport(id: String) async throws {
        try await performGmailRequest { repository in
            try await repository.dismissGmailPendingImport(id: id)
        }
    }

    func gmailPendingEvents() throws -> AsyncThrowingStream<Void, Error> {
        guard phase == .ready, let contextURL else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        return try remoteRepository(at: contextURL).gmailPendingEvents()
    }

    func previewImport(
        file: LedgerImportSelectedFile,
        provider: String?,
        alipayFundRounding: Bool,
        archivePassword: String,
        columns: LedgerImportTableColumns? = nil
    ) async throws -> LedgerImportPreview {
        return try await performSensitiveRequest { repository in
            if let columns {
                guard let local = repository as? LocalLedgerRepository else { throw LedgerImportTableColumns.unavailable }
                return try await local.previewImport(file: file, provider: provider, alipayFundRounding: alipayFundRounding,
                                                     archivePassword: archivePassword, columns: columns)
            }
            return try await repository.previewImport(
                file: file,
                provider: provider,
                alipayFundRounding: alipayFundRounding,
                archivePassword: archivePassword
            )
        }
    }

    /// The columns of a bank's table and how its first rows read with them:
    /// LedgerCore's own guess, or `columns`. Throws for a file that is not a
    /// table, or that a channel already knows.
    func importTableChoice(file: LedgerImportSelectedFile,
                           columns: LedgerImportTableColumns? = nil) async throws -> LedgerImportTableChoice {
        try await performSensitiveRequest { repository in
            guard let local = repository as? LocalLedgerRepository else { throw LedgerImportTableColumns.unavailable }
            return try await local.importTableChoice(file: file, columns: columns)
        }
    }

    func commitImport(
        preview: LedgerImportPreview,
        entries: [LedgerImportEntry],
        excludedPostDateFills: [String] = []
    ) async throws -> LedgerImportCommitResult {
        let result = try await performSensitiveRequest { repository in
            try await repository.commitImport(
                request: LedgerImportCommitRequest(
                    importID: preview.importID,
                    provider: preview.provider,
                    entries: entries,
                    excludedPostDateFills: excludedPostDateFills.isEmpty ? nil : excludedPostDateFills
                )
            )
        }
        LedgerSaveNotices.post(String(localized: "已导入"))
        return result
    }

    func postDateBackfill() async throws -> LedgerPostDateBackfill {
        try await performSensitiveRequest { repository in
            try await repository.postDateBackfill()
        }
    }

    func applyPostDateBackfill(fillIDs: [String]) async throws -> LedgerPostDateBackfillApplyResult {
        try await performSensitiveRequest { repository in
            try await repository.applyPostDateBackfill(fillIDs: fillIDs)
        }
    }

    func updateTransaction(
        source: TransactionSource,
        entry: LedgerTransactionEntry
    ) async throws {
        if isLocal {
            let action = try await prepareLocalTransactionAction(sources: [source], kind: .edit)
            try await updateLocalTransaction(action: action, entry: entry)
            return
        }
        guard phase == .ready, contextURL != nil else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        guard let original = knownTransaction(source) else {
            throw LedgerTransactionMutationError.sourceUnavailable
        }
        let operationID = UUID()
        let key = Self.transactionMutationKey(source)
        try beginTransactionMutation(
            key: key,
            mutation: LedgerTransactionMutation(
                operationID: operationID,
                original: original,
                projected: original.projecting(entry: entry),
                kind: .edit(entry),
                phase: .pending
            )
        )

        do {
            try await performSensitiveRequest(validatesRequestGeneration: false) { repository in
                try await repository.updateTransaction(source: source, entry: entry)
            }
            confirmTransactionMutations(keys: [key], operationID: operationID)
            scheduleTransactionReconciliation()
        } catch {
            failTransactionMutations(keys: [key], operationID: operationID, error: error)
            throw error
        }
    }

    func deleteTransaction(source: TransactionSource, reason: String) async throws {
        if isLocal {
            let action = try await prepareLocalTransactionAction(sources: [source], kind: .delete)
            try await deleteLocalTransaction(action: action, reason: reason)
            return
        }
        guard phase == .ready, contextURL != nil else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        guard source.hash?.isEmpty == false,
              let original = knownTransaction(source) else {
            throw LedgerTransactionMutationError.sourceUnavailable
        }
        let operationID = UUID()
        let key = Self.transactionMutationKey(source)
        try beginTransactionMutation(key: key, mutation: LedgerTransactionMutation(
            operationID: operationID, original: original, projected: original,
            kind: .delete, phase: .pending
        ))
        do {
            try await performSensitiveRequest(validatesRequestGeneration: false) { repository in
                try await repository.deleteTransaction(source: source, reason: reason)
            }
            confirmTransactionMutations(keys: [key], operationID: operationID)
            scheduleTransactionReconciliation()
        } catch {
            failTransactionMutations(keys: [key], operationID: operationID, error: error)
            throw error
        }
    }

    private func isConfirmedDeletion(_ source: TransactionSource) -> Bool {
        guard let mutation = transactionMutations[Self.transactionMutationKey(source)],
              case .delete = mutation.kind, mutation.phase == .confirmed else { return false }
        return true
    }

    func addTransactionTags(
        sources: [TransactionSource],
        tags: [String]
    ) async throws {
        if isLocal {
            let action = try await prepareLocalTransactionAction(sources: sources, kind: .addTags)
            try await addLocalTransactionTags(action: action, tags: tags)
            return
        }
        guard phase == .ready, contextURL != nil else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        let originals = sources.compactMap { source in
            knownTransaction(source)
        }
        guard originals.count == sources.count else {
            throw LedgerTransactionMutationError.sourceUnavailable
        }
        let operationID = UUID()
        let keys = sources.map(Self.transactionMutationKey)
        guard Set(keys).count == keys.count else {
            throw LedgerTransactionMutationError.sourceUnavailable
        }
        guard !keys.contains(where: { transactionMutations[$0]?.phase.blocksFurtherWrites == true }) else {
            throw LedgerTransactionMutationError.alreadyInProgress
        }
        var pendingStates = transactionMutationStates
        for original in originals {
            let key = Self.transactionMutationKey(original.source)
            try beginTransactionMutation(
                key: key,
                mutation: LedgerTransactionMutation(
                    operationID: operationID,
                    original: original,
                    projected: original.projecting(addingTags: tags),
                    kind: .addTags(tags),
                    phase: .pending
                ),
                publishing: false
            )
            pendingStates[key] = .pending
        }
        if isLocal {
            resetLocalTransactionWindow()
            invalidateOverviewCategories()
        }
        if pendingStates != transactionMutationStates { transactionMutationStates = pendingStates }

        do {
            try await performSensitiveRequest(validatesRequestGeneration: false) { repository in
                try await repository.addTransactionTags(sources: sources, tags: tags)
            }
            confirmTransactionMutations(keys: keys, operationID: operationID)
            scheduleTransactionReconciliation()
        } catch {
            failTransactionMutations(keys: keys, operationID: operationID, error: error)
            throw error
        }
    }

    func transactionMutationPhase(for transaction: LedgerTransaction) -> LedgerTransactionMutationPhase? {
        let key = Self.transactionMutationKey(transaction.source)
        let mutationKey = transactionMutationAliases[key] ?? key
        return transactionMutationStates[mutationKey]
    }

    @Published private(set) var globalTransactions: [LedgerTransaction] = []
    private var globalTransactionsLoadedAt: Date?
    private var localGlobalTransactionsRevision: UUID?
    var hasCachedGlobalTransactions: Bool { globalTransactionsLoadedAt != nil }

    func loadGlobalTransactions(forceRefresh: Bool = false) async throws {
        let payload: LedgerGlobalTransactions
        if isLocal {
            let context = try localReadContext()
            guard let repository = localRepository else { throw CancellationError() }
            if !forceRefresh, localGlobalTransactionsRevision == context.revisionID,
               let loadedAt = globalTransactionsLoadedAt, Date().timeIntervalSince(loadedAt) < 60 {
                let current = try await repository.workspace.currentRevision()
                try validateLocalRead(context)
                guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                return
            }
            payload = try await repository.globalTransactions(expectedRevisionID: context.revisionID)
            try validateLocalRead(context)
            let current = try await repository.workspace.currentRevision()
            try validateLocalRead(context)
            guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
            localGlobalTransactionsRevision = context.revisionID
        } else {
            if !forceRefresh, phase == .ready,
               let loadedAt = globalTransactionsLoadedAt, Date().timeIntervalSince(loadedAt) < 60 { return }
            payload = try await performSensitiveRequest(validatesRequestGeneration: false) { repository in
                let payload = try await repository.globalTransactions()
                guard payload.sensitiveUnlocked else {
                    throw LedgerAPIError.server(status: 423, message: String(localized: "服务器敏感数据已锁定"))
                }
                return payload
            }
        }
        try Task.checkCancellation()
        if !isLocal { reconcileTransactionMutations(in: payload.transactions) }
        globalTransactions = payload.transactions
        globalTransactionsLoadedAt = Date()
        if let ledger {
            self.ledger = ledger.replacingTransactions(with: payload.transactions.filter {
                $0.date >= selectedRange.start && $0.date < selectedRange.queryEndExclusive
            })
        }
    }

    var visibleGlobalTransactions: [LedgerTransaction] {
        projected(globalTransactions)
    }

    private func knownTransaction(_ source: TransactionSource) -> LedgerTransaction? {
        ledger?.transactions.first(where: { $0.source == source })
            ?? globalTransactions.first(where: { $0.source == source })
    }

    var visibleTransactions: [LedgerTransaction] {
        projected(ledger?.transactions ?? [])
    }

    /// Filters confirmed deletions and applies pending/confirmed overlays.
    ///
    /// Both steps key off `transactionMutationKey`, which builds a string per
    /// row. When nothing is deleted or mutated — the overwhelmingly common case
    /// — the input is returned untouched instead of allocating a copy and
    /// rebuilding every key.
    private func projected(_ transactions: [LedgerTransaction]) -> [LedgerTransaction] {
        guard !transactionMutations.isEmpty || !transactionMutationStates.isEmpty else { return transactions }
        return transactions
            .filter { !isConfirmedDeletion($0.source) }
            .map(projectedTransaction)
    }

    func visibleTransaction(matching source: TransactionSource) -> LedgerTransaction? {
        guard case let .visible(transaction) = transactionResolution(for: source) else { return nil }
        return transaction
    }

    func transactionResolution(for source: TransactionSource) -> LedgerTransactionResolution {
        if isConfirmedDeletion(source) { return .unavailable }
        if let transaction = knownTransaction(source) {
            return .visible(projectedTransaction(transaction))
        }
        let key = Self.transactionMutationKey(source)
        guard let mutation = transactionMutations[key] else { return isLocal ? .unloaded : .unavailable }
        switch mutation.phase {
        case .pending, .confirmed:
            return .visible(mutation.projected)
        case .failed:
            return isLocal ? .unloaded : .unavailable
        }
    }

    private func beginTransactionMutation(
        key: String,
        mutation: LedgerTransactionMutation
    ) throws {
        try beginTransactionMutation(key: key, mutation: mutation, publishing: true)
    }

    /// `publishing: false` lets a bulk caller register every row first and then
    /// invalidate the derived reads once. Resetting the window per row made a
    /// 200-row tag operation rebuild the list and overview 200 times.
    private func beginTransactionMutation(
        key: String,
        mutation: LedgerTransactionMutation,
        publishing: Bool
    ) throws {
        if transactionMutations[key]?.phase.blocksFurtherWrites == true {
            throw LedgerTransactionMutationError.alreadyInProgress
        }
        // A mutation clears the rows rather than keeping them like a refresh:
        // the list renders raw window rows, so a kept row would show the
        // pre-edit content, or a deleted row, until the re-read replaced it.
        if publishing, isLocal {
            resetLocalTransactionWindow()
            invalidateOverviewCategories()
        }
        transactionMutations[key] = mutation
        if publishing {
            transactionMutationStates[key] = .pending
        }
    }

    private func confirmTransactionMutations(keys: [String], operationID: UUID,
        receipt: LocalLedgerRepository.TransactionCommitReceipt? = nil) {
        // Publishing per key would invalidate every observing view once per row
        // and flap the `contains(.pending)` request keys that gate list, search
        // and account reads. Mutate a copy, then publish once.
        var states = transactionMutationStates
        for key in keys {
            guard var mutation = transactionMutations[key], mutation.operationID == operationID else { continue }
            mutation.phase = .confirmed
            mutation.commitReceipt = receipt
            transactionMutations[key] = mutation
            states[key] = .confirmed
        }
        if states != transactionMutationStates { transactionMutationStates = states }
        if receipt != nil { retirePublishedLocalCommitReceipts() }
    }

    /// A receipt is proof of a validated local commit, but not proof that the
    /// currently displayed generation includes it. Retire only against the exact
    /// published revision, independent of month/page presence. Newer unknown
    /// generations remain conservative until separately reconciled.
    private func retirePublishedLocalCommitReceipts() {
        guard let presentation = localPresentation, let revision = presentation.revisionID,
              location == .local(presentation.ledgerID) else { return }
        let keys = transactionMutations.compactMap { key, mutation -> String? in
            guard mutation.phase == .confirmed, let receipt = mutation.commitReceipt,
                  receipt.ledgerID == presentation.ledgerID, receipt.revisionID == revision else { return nil }
            return key
        }
        guard !keys.isEmpty else { return }
        let retired = Set(keys)
        var states = transactionMutationStates
        for key in keys {
            transactionMutations.removeValue(forKey: key)
            states.removeValue(forKey: key)
        }
        transactionMutationAliases = transactionMutationAliases.filter { !retired.contains($0.value) }
        if states != transactionMutationStates { transactionMutationStates = states }
        // A legacy all-history cache may still contain a cross-month original.
        // Do not expose it when its overlay is retired; local search owns bounded
        // fresh reads and explicit legacy consumers may reload if needed.
        globalTransactions = []
        globalTransactionsLoadedAt = nil
        localGlobalTransactionsRevision = nil
    }

    private func failTransactionMutations(keys: [String], operationID: UUID, error: Error) {
        let message = error.localizedDescription
        var states = transactionMutationStates
        for key in keys {
            guard var mutation = transactionMutations[key], mutation.operationID == operationID else { continue }
            mutation.phase = .failed(message)
            transactionMutations[key] = mutation
            states[key] = .failed(message)
        }
        if states != transactionMutationStates { transactionMutationStates = states }
    }

    private func projectedTransaction(_ transaction: LedgerTransaction) -> LedgerTransaction {
        let key = Self.transactionMutationKey(transaction.source)
        let mutationKey = transactionMutationAliases[key] ?? key
        guard let mutation = transactionMutations[mutationKey] else { return transaction }
        switch mutation.phase {
        case .pending, .confirmed:
            return mutation.projected
        case .failed:
            return transaction
        }
    }

    private func reconcileTransactionMutations(in serverTransactions: [LedgerTransaction], start: String = "0001-01-01", end: String = "9999-12-31") {
        var reconciledKeys: [String] = []

        for (key, mutation) in transactionMutations {
            // Receipt-backed confirmation is not reconciled from a potentially
            // partial transaction list. Only exact published-generation evidence
            // can retire it, including changes moved outside the current month.
            if mutation.commitReceipt != nil { continue }
            guard mutation.original.date >= start, mutation.original.date < end,
                  mutation.projected.date >= start, mutation.projected.date < end else { continue }
            switch mutation.phase {
            case .failed:
                if !serverTransactions.contains(where: { $0.source == mutation.original.source }) {
                    reconciledKeys.append(key)
                }
                continue
            case .confirmed:
                if let satisfied = mutation.uniqueSatisfiedTransaction(in: serverTransactions) {
                    transactionMutationAliases[Self.transactionMutationKey(satisfied.source)] = key
                    reconciledKeys.append(key)
                    continue
                }
                guard serverTransactions.contains(where: { $0.source == mutation.original.source }) else {
                    reconciledKeys.append(key)
                    continue
                }
            case .pending:
                if let satisfied = mutation.uniqueSatisfiedTransaction(in: serverTransactions) {
                    transactionMutationAliases[Self.transactionMutationKey(satisfied.source)] = key
                }
                continue
            }
        }

        for key in reconciledKeys {
            transactionMutations.removeValue(forKey: key)
            transactionMutationStates.removeValue(forKey: key)
            transactionMutationAliases = transactionMutationAliases.filter { $0.value != key }
        }
    }

    private func scheduleTransactionReconciliation() {
        transactionReconciliationRequested = true
        startTransactionReconciliationIfNeeded()
    }

    private func startTransactionReconciliationIfNeeded() {
        guard transactionReconciliationRequested,
              transactionReconciliationTask == nil,
              phase == .ready,
              contextURL != nil,
              !isRangeLoading,
              !isValuationCurrencyLoading else { return }
        let reconciliationID = UUID()
        transactionReconciliationID = reconciliationID
        transactionReconciliationTask = Task { [weak self] in
            guard let self else { return }
            while self.transactionReconciliationID == reconciliationID,
                  self.transactionReconciliationRequested,
                  self.phase == .ready,
                  self.contextURL != nil,
                  !self.isRangeLoading,
                  !self.isValuationCurrencyLoading {
                self.transactionReconciliationRequested = false
                await self.refresh()
            }
            if self.transactionReconciliationID == reconciliationID {
                self.transactionReconciliationTask = nil
                self.transactionReconciliationID = nil
                self.startTransactionReconciliationIfNeeded()
            }
        }
    }

    private func clearTransactionMutations() {
        transactionReconciliationTask?.cancel()
        transactionReconciliationTask = nil
        transactionReconciliationID = nil
        transactionReconciliationRequested = false
        transactionMutations.removeAll()
        transactionMutationStates.removeAll()
        transactionMutationAliases.removeAll()
    }

    private static func transactionMutationKey(_ source: TransactionSource) -> String {
        "\(source.gitSHA ?? "local"):\(source.file):\(source.line):\(source.hash ?? "")"
    }

    private func migrateLocalBiometricCredential(
        for contextURL: URL,
        replacingDeviceID: String? = nil
    ) async {
        do {
            let repository = try remoteRepository(at: contextURL)
            let credential = try await repository.registerQuickUnlock(
                deviceName: "Ledger iOS · \(biometricTitle)",
                mode: "text"
            )
            guard phase == .ready, self.contextURL == contextURL else {
                try? await repository.revokeQuickUnlock(deviceID: credential.deviceID)
                return
            }
            do {
                try biometricStore.save(credential, for: contextURL)
            } catch {
                try? await repository.revokeQuickUnlock(deviceID: credential.deviceID)
                throw error
            }
            if let replacingDeviceID, replacingDeviceID != credential.deviceID {
                try? await repository.revokeQuickUnlock(deviceID: replacingDeviceID)
            }
        } catch {
            guard phase == .ready, self.contextURL == contextURL else { return }
            errorMessage = String(localized: "\(biometricTitle) 快速解锁升级失败，请保持登录后重试")
        }
    }

    private func ensureWidgetCredential(for contextURL: URL, valuationCurrency: String) async {
        guard contextURL.scheme == "https", !isLocal else { return }
        guard phase == .ready,
              self.contextURL == contextURL,
              !widgetCredentialRegistrationInFlight else { return }
        guard hasBiometricUnlock else {
            recordWidgetRefreshStatus(.waitingForBiometrics)
            return
        }
        guard widgetCredentialStore.isAvailable else {
            recordWidgetRefreshStatus(.storageUnavailable)
            return
        }

        await Self.revokePendingWidgetCredential(
            using: { try self.repository(at: $0) },
            store: widgetCredentialStore
        )
        do {
            if try widgetCredentialStore.pendingRevocation() != nil {
                recordWidgetRefreshStatus(.authorizationRejected)
                return
            }
        } catch {
            recordWidgetRefreshStatus(.storageUnavailable)
            return
        }

        do {
            if let existing = try widgetCredentialStore.load() {
                if existing.serverOrigin == contextURL.absoluteString,
                   !Self.widgetCredentialNeedsRotation(existing, now: ledgerNow()) {
                    let updated = existing.updating(valuationCurrency: valuationCurrency, enabled: true)
                    if updated != existing {
                        try widgetCredentialStore.save(updated)
                    }
                    let currentPhase = widgetRefreshStatusStore.load()?.phase
                    if currentPhase == nil
                        || currentPhase == .waitingForBiometrics
                        || currentPhase == .provisioning
                        || currentPhase == .credentialUnavailable
                        || currentPhase == .authorizationRejected
                        || currentPhase == .storageUnavailable {
                        recordWidgetRefreshStatus(.ready)
                    } else {
                        refreshWidgetRefreshStatus()
                    }
                    return
                }
                try widgetCredentialStore.suspend()
                await Self.revokePendingWidgetCredential(
                    using: { try self.repository(at: $0) },
                    store: widgetCredentialStore
                )
                if try widgetCredentialStore.pendingRevocation() != nil {
                    recordWidgetRefreshStatus(.authorizationRejected)
                    return
                }
            }
        } catch {
            recordWidgetRefreshStatus(.storageUnavailable)
            return
        }

        widgetCredentialRegistrationInFlight = true
        defer { widgetCredentialRegistrationInFlight = false }
        recordWidgetRefreshStatus(.provisioning)
        do {
            let repository = try remoteRepository(at: contextURL)
            let credential = try await repository.registerQuickUnlock(
                deviceName: "Ledger Widget",
                mode: "widget"
            )
            guard phase == .ready, self.contextURL == contextURL else {
                try? await repository.revokeQuickUnlock(deviceID: credential.deviceID)
                return
            }
            do {
                try widgetCredentialStore.save(
                    LedgerWidgetCredential(
                        serverOrigin: contextURL.absoluteString,
                        deviceID: credential.deviceID,
                        token: credential.token,
                        valuationCurrency: valuationCurrency,
                        enabled: true,
                        expiresAt: credential.expiresAt ?? Self.widgetCredentialFallbackExpiration(now: ledgerNow())
                    )
                )
                recordWidgetRefreshStatus(.ready)
                #if canImport(WidgetKit)
                WidgetCenter.shared.reloadAllTimelines()
                #endif
            } catch {
                try? await repository.revokeQuickUnlock(deviceID: credential.deviceID)
                recordWidgetRefreshStatus(.storageUnavailable)
            }
        } catch {
            let failure = Self.widgetRefreshFailure(for: error)
            recordWidgetRefreshStatus(failure.phase, httpStatus: failure.httpStatus)
        }
    }

    private func recordWidgetRefreshStatus(
        _ phase: LedgerWidgetRefreshPhase,
        attemptedAt: Date? = nil,
        succeededAt: Date? = nil,
        httpStatus: Int? = nil
    ) {
        do {
            try widgetRefreshStatusStore.record(
                phase,
                attemptedAt: attemptedAt,
                succeededAt: succeededAt,
                httpStatus: httpStatus
            )
            widgetRefreshStatus = widgetRefreshStatusStore.load()
                ?? LedgerWidgetRefreshStatus(phase: phase, httpStatus: httpStatus)
        } catch {
            widgetRefreshStatus = LedgerWidgetRefreshStatus(
                phase: .storageUnavailable,
                lastAttemptAt: attemptedAt ?? widgetRefreshStatus.lastAttemptAt,
                lastSuccessAt: succeededAt ?? widgetRefreshStatus.lastSuccessAt
            )
        }
    }

    private static func widgetRefreshFailure(
        for error: Error
    ) -> (phase: LedgerWidgetRefreshPhase, httpStatus: Int?) {
        guard let apiError = error as? LedgerAPIError else {
            return (.networkUnavailable, nil)
        }
        switch apiError {
        case let .server(status, _):
            return (.httpFailure(status), status)
        case .incompatibleServer:
            return (.serverOutdated, nil)
        case .transport:
            return (.networkUnavailable, nil)
        case .invalidResponse, .decoding:
            return (.invalidResponse, nil)
        }
    }

    private func suspendWidgetCredential(allowRemoteRevocation: Bool = true) {
        let shouldRevoke = allowRemoteRevocation && !isLocal
        let repositoryFactory: LedgerRepositoryFactory = { try self.repository(at: $0) }
        let store = widgetCredentialStore
        let currentCredential = try? store.load()
        do {
            try store.suspend()
        } catch {
            guard shouldRevoke else {
                recordWidgetRefreshStatus(.storageUnavailable)
                return
            }
            guard let currentCredential,
                  let contextURL = URL(string: currentCredential.serverOrigin) else { return }
            guard let repository = try? remoteRepository(at: contextURL) else { return }
            Task {
                await Self.revokeWidgetCredential(
                    using: repository,
                    store: store,
                    credential: currentCredential
                )
            }
            return
        }
        guard shouldRevoke else { return }
        Task {
            await Self.revokePendingWidgetCredential(using: repositoryFactory, store: store)
        }
    }

    private static func revokeWidgetCredential(
        using repository: any LedgerRemoteQuickUnlock,
        store: any LedgerWidgetCredentialStoring,
        credential: LedgerWidgetCredential
    ) async {
        do {
            try await repository.revokeWidgetQuickUnlock(credential: credential)
        } catch let error as LedgerAPIError {
            guard case let .server(status, _) = error, status == 401 else { return }
        } catch {
            return
        }
        try? store.completeRevocation(deviceID: credential.deviceID)
    }

    private static func revokePendingWidgetCredential(
        using repositoryFactory: LedgerRepositoryFactory,
        store: any LedgerWidgetCredentialStoring
    ) async {
        let credential: LedgerWidgetCredential
        do {
            guard let pending = try store.pendingRevocation() else { return }
            credential = pending
        } catch {
            return
        }
        guard let contextURL = URL(string: credential.serverOrigin) else { return }
        do {
            guard let repository = try repositoryFactory(.remote(contextURL)) as? any LedgerRemoteQuickUnlock else {
                return
            }
            try await repository.revokeWidgetQuickUnlock(credential: credential)
        } catch let error as LedgerAPIError {
            guard case let .server(status, _) = error, status == 401 else { return }
        } catch {
            return
        }
        try? store.completeRevocation(deviceID: credential.deviceID)
    }

    private static func widgetCredentialNeedsRotation(_ credential: LedgerWidgetCredential, now: Date) -> Bool {
        guard let rawExpiration = credential.expiresAt,
              let expiration = ISO8601DateFormatter().date(from: rawExpiration) else {
            return true
        }
        return expiration.timeIntervalSince(now) <= 14 * 24 * 60 * 60
    }

    private static func widgetCredentialFallbackExpiration(now: Date) -> String {
        ISO8601DateFormatter().string(from: now.addingTimeInterval(90 * 24 * 60 * 60))
    }

    func indexInfo(targetGitSHA: String? = nil) async throws -> LedgerIndexInfo {
        try await performSensitiveRequest { repository in
            try await repository.indexInfo(targetGitSHA: targetGitSHA)
        }
    }

    func startImportIndexTracking(
        result: LedgerImportCommitResult,
        providerLabel: String,
        baselineGitSHA: String?
    ) {
        importIndexGeneration &+= 1
        let trackingGeneration = importIndexGeneration
        importIndexTask?.cancel()
        importIndexTask = nil
        let targetGitSHA = normalizedGitSHA(result.indexGitSHA)
        let baseline = normalizedGitSHA(baselineGitSHA)
        if result.readModelPending == true, targetGitSHA == nil, baseline == nil {
            importIndexProgress = nil
            Task { await importIndexActivity.end(immediately: true) }
            return
        }
        importIndexProgress = LedgerImportIndexProgress(
            providerLabel: providerLabel,
            entryCount: result.count,
            phase: result.readModelPending == true ? .indexing : .indexed
        )

        guard result.readModelPending == true else {
            Task { await importIndexActivity.end(immediately: true) }
            return
        }

        beginImportIndexPolling(
            providerLabel: providerLabel,
            entryCount: result.count,
            targetGitSHA: targetGitSHA,
            baselineGitSHA: baseline,
            startsActivity: true,
            trackingGeneration: trackingGeneration
        )
    }

    func runBQL(query: String) async throws -> BQLResult {
        let currency = ledger?.valuationCurrency ?? "CNY"
        return try await performSensitiveRequest { repository in
            try await repository.runBQL(
                query: query,
                valuationCurrency: currency
            )
        }
    }

    func loadBQLHistory() async throws -> [BQLHistoryRecord] {
        try await performSensitiveRequest { repository in
            try await repository.bqlHistory()
        }
    }

    func saveBQLHistory(query: String) async throws -> BQLHistoryRecord {
        try await performSensitiveRequest { repository in
            try await repository.saveBQLHistory(query: query)
        }
    }

    func generateBQLHistoryTitle(id: String) async throws -> BQLHistoryRecord {
        try await performSensitiveRequest { repository in
            try await repository.generateBQLHistoryTitle(id: id)
        }
    }

    func renameBQLHistory(id: String, title: String) async throws -> BQLHistoryRecord {
        try await performSensitiveRequest { repository in
            try await repository.renameBQLHistory(id: id, title: title)
        }
    }

    func deleteBQLHistory(id: String) async throws {
        try await performSensitiveRequest { repository in
            try await repository.deleteBQLHistory(id: id)
        }
    }

    func presentRangePicker() {
        draftRange = selectedRange
        rangePickerPresented = true
    }

    func dismissRangePicker() {
        rangePickerPresented = false
    }

    func selectDraftPreset(_ preset: LedgerDateRangePreset) {
        guard preset != .custom else { return }
        draftRange = LedgerDateRange.current(preset, now: ledgerNow())
    }

    func moveDraftRange(by delta: Int) {
        draftRange = draftRange.shiftedBySpan(delta)
    }

    func updateDraftStart(_ date: Date) {
        draftRange = LedgerDateRange.custom(start: date, end: max(date, draftRange.endDate))
    }

    func updateDraftEnd(_ date: Date) {
        draftRange = LedgerDateRange.custom(start: min(date, draftRange.startDate), end: date)
    }

    func setDraftRange(_ range: LedgerDateRange) {
        draftRange = range
    }

    func applyDraftRange() async {
        let range = draftRange
        rangePickerPresented = false
        await applyRange(range)
    }

    func moveRange(by delta: Int) async {
        guard selectedRange.preset != .custom else { return }
        await applyRange(selectedRange.shifted(by: delta))
    }

    func applyRange(_ range: LedgerDateRange) async {
        guard let contextURL, phase == .ready, !isRangeLoading, !isValuationCurrencyLoading else { return }
        let generation = invalidateRequests()
        isRangeLoading = true
        errorMessage = nil
        do {
            try await loadLedger(
                from: contextURL,
                generation: generation,
                range: range
            )
            guard generation == requestGeneration else { return }
            isRangeLoading = false
            startTransactionReconciliationIfNeeded()
            prefetchNeighbouringRanges(around: range, generation: generation, contextURL: contextURL)
        } catch {
            guard generation == requestGeneration else { return }
            isRangeLoading = false
            errorMessage = error.localizedDescription
            startTransactionReconciliationIfNeeded()
        }
    }

    /// Warms the page cache for the ranges a user is most likely to move to next,
    /// so the following switch renders from disk instead of waiting for a round
    /// trip. Purely speculative: failures are ignored and it never publishes.
    private func prefetchNeighbouringRanges(around range: LedgerDateRange, generation: Int, contextURL: URL) {
        guard let local = localRepository, isLocal else { return }
        let currency = storedValuationCurrency(for: contextURL)
        let today = LedgerDateRange.today(now: ledgerNow())
        Task(priority: .utility) { [weak self] in
            guard let revision = try? await local.workspace.currentRevision() else { return }
            for delta in [1, -1] {
                guard let self else { return }
                if Task.isCancelled { return }
                await MainActor.run {
                    guard generation == self.requestGeneration, self.phase == .ready else { return }
                }
                let neighbour = range.shifted(by: delta)
                _ = try? await local.bootstrapPage(start: neighbour.start,
                    end: neighbour.queryEndExclusive, today: today,
                    valuationCurrency: currency, expectedRevisionID: revision.id)
            }
        }
    }

    func lock() async {
        guard let contextURL else { return }
        if isLocal {
            defaults.removeObject(forKey: Self.backgroundGitAuthorizationKey)
            LocalLedgerBackgroundSyncService.shared.setEnabled(false)
        }
        clearBackgroundDate(for: contextURL)
        lockLocally(for: contextURL)
    }

    func logout() {
        if isLocal { chooseLedger(); return }
        guard let contextURL else { return }
        pendingWidgetExpenseDay = nil
        deferredWidgetExpenseDay = nil
        pendingExternalRoute = nil
        revealsBackgroundAgent = false
        agentPresented = false
        agentSheetOnScreen = false
        externalAccount = nil
        resetGlobalSearch()
        _ = invalidateSession()
        stopImportIndexTracking()
        suspendWidgetCredential()
        clearWidgetSnapshot()
        clearAuthenticationCookies(for: contextURL)
        setLocallyLocked(false, for: contextURL)
        clearBackgroundDate(for: contextURL)
        clearPendingGmailOAuthState(for: contextURL)
        gmailOAuthResult = nil
        clearTransactionMutations()
        ledger = nil
        password = ""
        amountsVisible = false
        isRangeLoading = false
        isValuationCurrencyLoading = false
        rangePickerPresented = false
        privacyShielded = false
        phase = .locked(authenticated: false)
    }

    func changeServer() {
        pendingWidgetExpenseDay = nil
        deferredWidgetExpenseDay = nil
        resetGlobalSearch()
        pendingExternalRoute = nil
        revealsBackgroundAgent = false
        agentPresented = false
        agentSheetOnScreen = false
        externalAccount = nil
        let previousServerURL = contextURL
        _ = invalidateSession()
        stopImportIndexTracking()
        suspendWidgetCredential()
        clearWidgetSnapshot()
        if let previousServerURL {
            biometricStore.deleteCredential(for: previousServerURL)
            clearAuthenticationCookies(for: previousServerURL)
            setLocallyLocked(false, for: previousServerURL)
            clearBackgroundDate(for: previousServerURL)
            clearPendingGmailOAuthState(for: previousServerURL)
        }
        gmailOAuthResult = nil
        clearTransactionMutations()
        defaults.removeObject(forKey: Self.serverKey)
        defaults.removeObject(forKey: Self.activeLocalLedgerKey)
        ledger = nil
        location = nil
        serverInput = ""
        password = ""
        errorMessage = nil
        amountsVisible = false
        let initialRange = LedgerDateRange.current(.month, now: ledgerNow())
        selectedRange = initialRange
        draftRange = initialRange
        isRangeLoading = false
        isValuationCurrencyLoading = false
        rangePickerPresented = false
        passkeyAvailable = false
        accountPeriodBalancesAvailable = false
        lockInterval = .fiveMinutes
        privacyShielded = false
        phase = .configuration
    }

    func updateActivity(isActive: Bool, isBackground: Bool) async {
        defer { updateLocalSyncEligibility() }
        let wasActive = applicationActive
        let revealedByAuthentication = authenticationRevealsInactiveScene
        authenticationRevealsInactiveScene = false
        applicationActive = isActive
        applicationBackground = isBackground
        if !isActive || isBackground {
            flushPendingWidgetPublish()
            resetLocalTransactionWindow()
        } else if !wasActive {
            // Leaving the foreground dropped the list window, but the transactions
            // page keys its reload on revision/range/filter/readability, none of
            // which change when no privacy cover was shown. Signal a reload so the
            // page re-reads instead of showing an empty range.
            localTransactionReloadID &+= 1
        }
        if isBackground {
            if isLocalOperationBusy || (isLocal && isAuthenticationBusy) { _ = invalidateSession() }
            finishLocalAuthenticationForegroundWaiters(cancelled: true)
        } else if isActive {
            finishLocalAuthenticationForegroundWaiters(cancelled: false)
            // Whatever the editor did while the app was away is read now.
            if !wasActive { diskFolderWatcher?.poke() }
            // Pilot data in the iCloud Drive folder, if the user turned it on.
            if phase == .ready, !isDemoMode, let repository = localRepository { LedgerAgentCloudSync.shared.attach(repository) }
        }
        if !isActive {
            // System authentication (Face ID / Touch ID) briefly deactivates
            // the scene while the sheet is presented. Skip shielding during that transient
            // inactive period so the privacy cover does not flash in and back out on unlock.
            if localPrivacyCoverEnabled && (privacyCoverArmed || isBackground) && !systemAuthenticationInProgress {
                privacyShielded = true
                privacyCoverArmed = true
                amountsVisible = false
            }
            guard isBackground, let contextURL else { return }
            automaticUnlockAttempted = false
            recordBackgroundDate(for: contextURL)
            if localPrivacyProtectionEnabled && lockInterval == .immediately {
                lockLocally(for: contextURL)
            }
            return
        }

        refreshWidgetRefreshStatus()

        guard let contextURL else {
            privacyShielded = false
            return
        }
        if shouldLockAfterBackground(for: contextURL) {
            lockLocally(for: contextURL)
        }
        clearBackgroundDate(for: contextURL)
        amountsVisible = phase == .ready
        // A local ledger that locked on return keeps the shield over its retained
        // shell and any open sheet until the automatic unlock that follows has
        // answered. Dropping it here showed the last page, then the unlock page,
        // before Face ID even appeared.
        privacyShielded = awaitsLocalAutomaticUnlock
        privacyCoverArmed = true
        guard !wasActive, phase == .ready, !systemAuthenticationInProgress else { return }
        Task { await restoreImportIndexTrackingIfNeeded() }
        // The unlock that revealed the ledger behind the authentication sheet
        // already scheduled its own resume refresh.
        guard !revealedByAuthentication else { return }
        if isLocal { scheduleLocalResumeRefresh() }
        else { await refresh() }
    }

    func presentsPrivacyCover(sceneIsActive: Bool) -> Bool {
        localPrivacyCoverEnabled && privacyCoverArmed
            && ((!sceneIsActive && !authenticationRevealsInactiveScene) || privacyShielded)
    }

    /// A local ledger locked over its retained presentation whose automatic
    /// device authentication has not been tried since it came back.
    private var awaitsLocalAutomaticUnlock: Bool {
        isLocal && retainsLockedPresentation && !automaticUnlockAttempted
            && !isAuthenticationBusy && localAuthenticator.isAvailable
    }

    func toggleAmounts() {
        amountsVisible.toggle()
    }

    func setCompactTabDestinations(_ destinations: [LedgerDestination]) {
        let normalized = LedgerDestination.normalizedCompactTabs(destinations)
        compactTabDestinations = normalized
        defaults.set(normalized.map(\.rawValue), forKey: Self.compactTabsKey)
    }

    private static func storedCompactTabs(in defaults: UserDefaults) -> [LedgerDestination] {
        guard let rawValues = defaults.stringArray(forKey: compactTabsKey) else {
            return LedgerDestination.defaultCompactTabs
        }
        return LedgerDestination.migratedCompactTabs(rawValues.compactMap(LedgerDestination.init(rawValue:)))
    }

    /// Shows these built-in sections and no pinned artifacts.
    func setOverviewSections(_ sections: [OverviewSection]) {
        setOverviewEntries(OverviewSection.normalized(sections).map(OverviewEntry.section))
    }

    func setOverviewEntries(_ entries: [OverviewEntry]) {
        let normalized = OverviewEntry.normalized(entries)
        overviewEntries = normalized
        defaults.set(normalized.map(\.rawValue), forKey: Self.overviewSectionsKey)
    }

    @Published private(set) var sharedImportRevision = 0

    func receiveSharedFile(_ url: URL) async {
        do {
            try await Task.detached(priority: .userInitiated) {
                _ = try LedgerSharedImportInbox.appInbox().enqueue(fileURL: url)
            }.value
            sharedImportRevision += 1
            primaryDestinationID = LedgerDestination.imports.rawValue
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Bumped each time the app comes to the front with files the share
    /// sheet sent to Pilot, so an assistant already on screen takes them.
    @Published private(set) var sharedAgentRevision = 0

    /// Files shared to Pilot from the share sheet open the assistant, which
    /// takes them into a new conversation. They wait in their inbox until a
    /// local ledger is open; another link that is already waiting goes first.
    func receiveSharedAgentFilesIfAny() async {
        guard isLocal else { return }
        let waiting = await Task.detached(priority: .userInitiated) {
            LedgerSharedImportInbox.hasAgentDeliveries()
        }.value
        guard waiting else { return }
        sharedAgentRevision += 1
        if !agentPresented, pendingExternalRoute == nil {
            LedgerCrashLog.shared.record("分享给 Pilot：打开 Pilot")
            openWidgetURL(URL(string: "ledger://agent")!)
        }
    }

    @Published private(set) var pendingExternalRoute: LedgerExternalRouteRequest?
    /// The one route whose deferral is already in the crash log, so a view
    /// update that re-applies it does not push older breadcrumbs out.
    private var deferredRouteNote: UUID?
    /// The route currently being applied, so two triggers cannot run it twice
    /// while one is suspended in a range load.
    private var applyingExternalRouteID: UUID?
    /// Set by the assistant's completion notification: that tap should reveal
    /// the conversation whose turn ended, not whatever is on screen. A plain
    /// `ledger://agent` link keeps the current conversation.
    private var revealsBackgroundAgent = false
    /// The conversation that notification was about, when it says.
    private var revealedConversation: UUID?
    /// A widget day that arrived while the scene was inactive; it becomes the
    /// sheet's request once the scene is active again.
    private var deferredWidgetExpenseDay: String?
    /// A question for the ledger assistant that arrived from Siri, a
    /// shortcut or a ledger://agent?q= link, until the assistant takes it.
    @Published private(set) var pendingAgentQuestion: LedgerAgentPendingQuestion?

    /// An entry form a widget or home screen quick action asked for, shown
    /// over whichever page is open once the ledger is ready.
    @Published var quickEntry: LedgerQuickEntryRequest?
    /// 周期记账 as a sheet over the current tab, from a reminder or the overview.
    @Published var recurringPresented = false
    /// 预算 as a sheet over the current tab, from its widget, a reminder or the overview.
    @Published var budgetRequest: LedgerBudgetRequest?
    @Published var cashFlowRequest: LedgerCashFlowRequest?
    func takePendingAgentQuestion() -> String? {
        defer { pendingAgentQuestion = nil }
        return pendingAgentQuestion?.text
    }
    @Published var externalAccount: LedgerExternalAccount?
    @Published var globalSearchQuery = ""
    @Published var globalSearchScope: LedgerGlobalSearchScope = .all
    @Published var globalSearchFilters = LedgerGlobalSearchFilters()
    @Published private(set) var recentGlobalSearches: [String] = []

    func recordGlobalSearch(_ query: String) {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 500 else { return }
        let locale = Locale(identifier: "en_US_POSIX")
        let key = value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
        recentGlobalSearches.removeAll {
            $0.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale) == key
        }
        recentGlobalSearches.insert(value, at: 0)
        recentGlobalSearches = Array(recentGlobalSearches.prefix(10))
    }

    func clearRecentGlobalSearches() { recentGlobalSearches = [] }

    private func resetGlobalSearch() {
        globalSearchQuery = ""
        globalSearchScope = .all
        globalSearchFilters = LedgerGlobalSearchFilters()
        clearRecentGlobalSearches()
    }

    private func prepareExternalSearch(_ query: String) {
        globalSearchScope = .all
        globalSearchFilters = LedgerGlobalSearchFilters()
        if globalSearchQuery != query { globalSearchQuery = query }
    }

    func applyPendingExternalRoute() async {
        if applicationActive, let day = deferredWidgetExpenseDay {
            deferredWidgetExpenseDay = nil
            pendingWidgetExpenseDay = day
        }
        guard phase == .ready, !isRangeLoading, !isValuationCurrencyLoading,
              let request = pendingExternalRoute else { return }
        guard applyingExternalRouteID != request.id else { return }
        applyingExternalRouteID = request.id
        defer { if applyingExternalRouteID == request.id { applyingExternalRouteID = nil } }
        // A notification tap can arrive while iOS is still bringing the scene
        // forward. Presentations requested then collide with the background
        // snapshot/state-restoration transaction UIKit runs as the app goes to
        // the background (SIGABRT in `_updateSnapshotAndStateRestoration…`),
        // so every route waits for an active scene. The app re-applies pending
        // routes when the scene becomes active, which also means one tap is
        // handled once: the pending request is the only state and is cleared
        // when it is applied.
        guard applicationActive else {
            noteDeferredRoute(request)
            return
        }
        // Another sheet or cover (a widget day, a quick entry) in
        // front of the shell makes a second presentation fail; wait for it to
        // close, then this runs again.
        if request.route.opensAgent, !agentPresented {
            guard !agentSheetOnScreen,
                  !recurringPresented, budgetRequest == nil, cashFlowRequest == nil, quickEntry == nil,
                  pendingWidgetExpenseDay == nil else {
                noteDeferredRoute(request)
                return
            }
        }
        deferredRouteNote = nil
        LedgerCrashLog.shared.record("route applying \(crashRouteLabel(request.route)) active=\(applicationActive) agent=\(agentPresented) sheet=\(agentSheetOnScreen)")
        switch request.route {
        case let .page(destination):
            if destination == .agent {
                // Only the completion notification reveals the background
                // conversation; a widget or shortcut link keeps the one on
                // screen. Either way this runs on the active, ready path.
                if revealsBackgroundAgent {
                    revealsBackgroundAgent = false
                    LedgerAgentSessions.shared.showBackground(revealedConversation)
                }
                LedgerCrashLog.shared.record("外部路由：打开 Pilot")
                agentPresented = true
            }
        case let .account(path, currency):
            switch ledger?.resolveExternalAccount(path, currency: currency) {
            case let .resolved(target):
                externalAccount = LedgerExternalAccount(account: target.account, currency: target.currency)
            case let .missingCurrency(account):
                errorMessage = ledger?.sensitiveUnlocked == false
                    ? String(localized: "账本敏感数据已锁定")
                    : String(localized: "无法确定账户 \(account) 的币种")
            case let .missingAccount(account):
                errorMessage = String(localized: "当前账本中找不到账户 \(account)")
            case nil:
                errorMessage = String(localized: "当前账本中找不到这个账户")
            }
        case let .transactions(day):
            if let date = LedgerExternalRoute.date(day) {
                await applyRange(.custom(start: date, end: date))
            }
        case let .search(query):
            prepareExternalSearch(query)
        case let .agent(question):
            LedgerCrashLog.shared.record("外部路由：打开 Pilot")
            pendingAgentQuestion = LedgerAgentPendingQuestion(text: question)
            agentPresented = true
        case .recurring:
            // The rules live in the on-device ledger only.
            if isLocal {
                budgetRequest = nil
                cashFlowRequest = nil
                recurringPresented = true
            } else {
                errorMessage = String(localized: "周期记账仅支持本机账本")
            }
        case .budget:
            if isLocal {
                cashFlowRequest = nil
                budgetRequest = LedgerBudgetRequest()
            } else {
                errorMessage = String(localized: "预算仅支持本机账本")
            }
        case .cashFlow:
            if isLocal {
                budgetRequest = nil
                cashFlowRequest = LedgerCashFlowRequest()
            } else {
                errorMessage = String(localized: "现金流仅支持本机账本")
            }
        case .record:
            // The entry form writes through the local repository only.
            if isLocal {
                presentQuickEntry()
            } else {
                errorMessage = String(localized: "快速记账仅支持本机账本")
            }
        }
        if pendingExternalRoute?.id == request.id { pendingExternalRoute = nil }
    }

    func openWidgetURL(_ url: URL) {
        applyWidgetURL(url, revealsBackground: false)
    }

    /// A tap on the assistant's completion notification: open the assistant
    /// and reveal the conversation whose turn just ended. It goes through the
    /// same ready + active route as every other link.
    func openAgentFromNotification(conversation: UUID? = nil) {
        revealedConversation = conversation
        applyWidgetURL(URL(string: "ledger://agent")!, revealsBackground: true)
    }

    /// Opens Pilot with what it can do once the device's first ledger is open.
    /// Someone adding another ledger has met Pilot already, and a UI test
    /// fixture expects the ledger's tabs.
    private func greetFirstLedger(_ descriptor: LocalLedgerDescriptor, _ opening: LedgerAgentOpening) {
        guard phase == .ready, localLedgers.map(\.id) == [descriptor.id], !LedgerAgentLaunch.isFixture else { return }
        openAgent(with: opening)
    }

    /// Opens Pilot with a greeting the app wrote, once the sheets before it
    /// are gone. AI 开账 calls this as it creates the ledger: the onboarding
    /// sheet is dismissing then, and a cover asked for during that dismissal
    /// stays closed while thinking it is open, so this waits for a quiet
    /// moment instead of presenting into the dismissal.
    func openAgent(with opening: LedgerAgentOpening) {
        LedgerAgentSessions.shared.pendingOpening = opening
        LedgerAgentSessions.shared.pendingOpeningLedger = localRepository?.descriptor.id
        guard !agentPresented else { return }
        let epoch = sessionEpoch
        Task { @MainActor [weak self] in
            for _ in 0..<30 {
                guard let self, self.sessionEpoch == epoch else { return }
                if !self.aiOnboardingOnScreen { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            // The sheet's own dismissal animation runs after it disappears.
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, self.sessionEpoch == epoch, self.phase == .ready, !self.agentPresented else { return }
            self.agentPresented = true
        }
    }

    private func applyWidgetURL(_ url: URL, revealsBackground: Bool) {
        guard url.scheme?.lowercased() == "ledger" else { return }
        let route = LedgerExternalRoute.parse(url)
        // The assistant opens as a sheet over the current tab once the ledger
        // is ready (`applyPendingExternalRoute`); any other page closes it, so
        // a link in one of its replies shows the page it names.
        if let route, route.opensAgent {
            revealsBackgroundAgent = revealsBackground
            pendingWidgetExpenseDay = nil
            pendingExternalRoute = LedgerExternalRouteRequest(route: route)
            return
        }
        revealsBackgroundAgent = false
        agentPresented = false
        // 周期记账 and 预算 are sheets over the current tab, so the tab stays.
        if let route, route.opensOverCurrentTab {
            pendingWidgetExpenseDay = nil
            pendingExternalRoute = LedgerExternalRouteRequest(route: route)
            return
        }
        if url.host?.lowercased() == "transactions",
           let day = LedgerWidgetLink.expenseDay(from: url) {
            pendingExternalRoute = nil
            if applicationActive {
                pendingWidgetExpenseDay = day
            } else {
                // A sheet requested while the scene is inactive would race the
                // background snapshot; keep the day until the scene is active.
                pendingWidgetExpenseDay = nil
                deferredWidgetExpenseDay = day
            }
            return
        }
        if url.host?.lowercased() != "gmail-import" {
            guard let route else { return }
            if case let .search(query) = route, phase == .ready { prepareExternalSearch(query) }
            pendingWidgetExpenseDay = nil
            primaryDestinationID = route.destination.rawValue
            pendingExternalRoute = LedgerExternalRouteRequest(route: route)
            return
        }
        switch url.host?.lowercased() {
        case "gmail-import":
            primaryDestinationID = "imports"
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let contextURL,
                  let returnedState = query.first(where: { $0.name == "state" })?.value,
                  consumePendingGmailOAuthState(returnedState, for: contextURL) else { return }
            let statusValue = query.first(where: { $0.name == "gmail" })?.value ?? ""
            let status = LedgerGmailOAuthResult.Status(rawValue: statusValue) ?? .error
            let reasonValue = query.first(where: { $0.name == "reason" })?.value
            let reason = ["cancelled", "callback_failed"].contains(reasonValue ?? "") ? reasonValue : nil
            gmailOAuthResult = LedgerGmailOAuthResult(
                id: UUID(),
                status: status,
                reason: reason
            )
        case "overview":
            pendingWidgetExpenseDay = nil
            primaryDestinationID = "overview"
        default:
            break
        }
    }

    var canPresentWidgetDay: Bool {
        pendingWidgetExpenseDay != nil && phase == .ready && !agentSheetOnScreen
            && !isAuthenticationBusy
    }

    func dismissWidgetDay() {
        pendingWidgetExpenseDay = nil
        // A route that waited for this sheet now has a free screen.
        Task { await applyPendingExternalRoute() }
    }

    /// The route without its question, query or account: a breadcrumb may
    /// name where the app was going, never what the user asked or holds.
    private func crashRouteLabel(_ route: LedgerExternalRoute) -> String {
        switch route {
        case let .page(destination): return "page:\(destination.rawValue)"
        case .account: return "account"
        case .transactions: return "transactions"
        case .search: return "search"
        case .agent: return "agent"
        case .recurring: return "recurring"
        case .budget: return "budget"
        case .cashFlow: return "cash-flow"
        case .record: return "record"
        }
    }

    private func noteDeferredRoute(_ request: LedgerExternalRouteRequest) {
        guard deferredRouteNote != request.id else { return }
        deferredRouteNote = request.id
        LedgerCrashLog.shared.record("route deferred \(crashRouteLabel(request.route)) active=\(applicationActive) agent=\(agentPresented) sheet=\(agentSheetOnScreen) other=\(recurringPresented || budgetRequest != nil || cashFlowRequest != nil || quickEntry != nil || pendingWidgetExpenseDay != nil)")
    }

    func navigateToTransactions(
        kind: TransactionKindFilter = .all,
        account: String? = nil,
        tag: String? = nil,
        query: String = ""
    ) {
        var filter = LedgerTransactionFilter()
        filter.kind = kind
        filter.account = account
        if let tag, !tag.isEmpty { filter.tags = [tag] }
        filter.query = query
        self.pendingTransactionFilter = filter
        self.primaryDestinationID = LedgerDestination.transactions.rawValue
    }

    /// Read-only Widget drill-down: its day never changes the main range or
    /// bootstrap. A caller owns only one <=100-row window, with replay for older
    /// windows rather than accumulating history. Complete counts load separately.
    func localWidgetDayWindow(_ day: String, index: Int = 0) async throws -> LocalTransactionWindow.Window {
        guard LedgerWidgetLink.isValidDay(day), (0..<10_000).contains(index) else {
            throw LedgerAPIError.incompatibleServer(String(localized: "无效的消费日期或分页"))
        }
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        let dayRange = LedgerDateRange(start: day, end: day, preset: .custom)
        widgetWindowTask?.cancel()
        let id = UUID(); widgetWindowRequestID = id
        let task = Task { @MainActor [self] in
            try validateLocalRead(context)
            let reader = try await repository.makeTransactionWindow(start: day, end: dayRange.queryEndExclusive,
                filter: .init(kind: .expense), expectedRevisionID: context.revisionID, limits: .init(maxRows: 100))
            do {
                var window = try await reader.nextWindow()
                if index > 0 {
                    for _ in 0..<index {
                        try validateLocalRead(context)
                        guard !window.isComplete else { throw LocalLedgerError.operationFailed(String(localized: "支出分页已变化，请返回第一页")) }
                        window = try await reader.nextWindow()
                    }
                }
                await reader.invalidate()
                return window
            } catch {
                await reader.invalidate()
                throw error
            }
        }
        widgetWindowTask = task
        defer { if widgetWindowRequestID == id { widgetWindowTask = nil; widgetWindowRequestID = nil } }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try validateLocalRead(context)
        guard widgetWindowRequestID == id else { throw CancellationError() }
        let current = try await repository.workspace.currentRevision()
        try validateLocalRead(context)
        guard widgetWindowRequestID == id else { throw CancellationError() }
        guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return result
    }

    func localWidgetDaySummary(_ day: String) async throws -> LocalTransactionScan.Result {
        guard LedgerWidgetLink.isValidDay(day) else { throw LedgerAPIError.incompatibleServer(String(localized: "无效的消费日期")) }
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        let dayRange = LedgerDateRange(start: day, end: day, preset: .custom)
        widgetSummaryTask?.cancel()
        let id = UUID(); widgetSummaryRequestID = id
        let task = Task { @MainActor [self] in
            try validateLocalRead(context)
            return try await repository.transactionSummary(start: day, end: dayRange.queryEndExclusive,
                filter: .init(kind: .expense), expectedRevisionID: context.revisionID)
        }
        widgetSummaryTask = task
        defer { if widgetSummaryRequestID == id { widgetSummaryTask = nil; widgetSummaryRequestID = nil } }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try validateLocalRead(context)
        guard widgetSummaryRequestID == id else { throw CancellationError() }
        let current = try await repository.workspace.currentRevision()
        try validateLocalRead(context)
        guard widgetSummaryRequestID == id else { throw CancellationError() }
        guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return result
    }

    /// Spending per day in `start...end` (inclusive), for the range sheet's
    /// month figures and the day sheet's week. Read-only: it never touches the
    /// selected range or the loaded ledger. Days without expense are absent.
    func expenseByDay(start: String, end: String) async throws -> [String: LedgerDayExpense] {
        guard LedgerDateRange.parse(start) != nil, LedgerDateRange.parse(end) != nil, start <= end else {
            throw LedgerAPIError.incompatibleServer(String(localized: "无效的日期范围"))
        }
        let range = LedgerDateRange(start: start, end: end, preset: .custom)
        if isLocal {
            let context = try localReadContext()
            guard let repository = localRepository else { throw CancellationError() }
            try validateLocalRead(context)
            let result = try await repository.transactionSummary(start: start, end: range.queryEndExclusive,
                filter: .init(kind: .expense), expectedRevisionID: context.revisionID)
            try validateLocalRead(context)
            var days: [String: LedgerDayExpense] = [:]
            for day in result.days where day.matchedCount > 0 {
                days[day.date] = LedgerDayExpense(expense: day.expenseTotal, count: day.matchedCount)
            }
            return days
        }
        let today = LedgerDateRange.today(now: ledgerNow())
        let currency = ledger?.valuationCurrency ?? "CNY"
        let payload = try await performSensitiveRequest(validatesRequestGeneration: false) { repository in
            try await repository.bootstrap(start: range.start, end: range.queryEndExclusive, today: today, valuationCurrency: currency)
        }
        guard payload.sensitiveUnlocked else {
            throw LedgerAPIError.server(status: 423, message: String(localized: "服务器敏感数据已锁定"))
        }
        var days: [String: LedgerDayExpense] = [:]
        for transaction in payload.transactions where transaction.date >= start && transaction.date <= end {
            let presentation = TransactionPresentation(transaction: transaction)
            guard presentation.kind == .expense else { continue }
            var day = days[transaction.date] ?? LedgerDayExpense(expense: 0, count: 0)
            day.expense &+= presentation.minorUnits == Int.min ? Int.max : abs(presentation.minorUnits)
            day.count += 1
            days[transaction.date] = day
        }
        return days
    }

    /// 在流水中打开这一天: the day becomes the selected range, on 流水.
    func openTransactions(onDay day: String) async {
        guard LedgerWidgetLink.isValidDay(day) else { return }
        dismissWidgetDay()
        primaryDestinationID = LedgerDestination.transactions.rawValue
        await applyRange(LedgerDateRange(start: day, end: day, preset: .custom))
    }

    /// 记一笔 from the day sheet: the editor opens dated that day, once the
    /// sheet has gone (two sheets cannot rise from the root at once).
    func recordTransaction(onDay day: String) {
        guard LedgerWidgetLink.isValidDay(day) else { return }
        dismissWidgetDay()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            presentQuickEntry(date: day)
        }
    }

    /// Opens the entry form, or says why a read-only ledger takes no entry.
    func presentQuickEntry(date: String? = nil) {
        guard !isReadOnlyLedger else {
            errorMessage = LocalLedgerError.readOnly(plugins: unsupportedPlugins).localizedDescription
            return
        }
        quickEntry = LedgerQuickEntryRequest(kind: .record, date: date)
    }

    /// A day drill-down owns its payload and never replaces the global range or ledger.
    func widgetDayLedger(_ day: String) async throws -> LedgerBootstrap {
        guard LedgerWidgetLink.isValidDay(day) else {
            throw LedgerAPIError.incompatibleServer(String(localized: "无效的消费日期"))
        }
        let range = LedgerDateRange(start: day, end: day, preset: .custom)
        let today = LedgerDateRange.today(now: ledgerNow())
        let currency = ledger?.valuationCurrency ?? "CNY"
        return try await performSensitiveRequest(validatesRequestGeneration: false) { repository in
            let payload = try await repository.bootstrap(
                start: range.start, end: range.queryEndExclusive,
                today: today, valuationCurrency: currency
            )
            guard payload.sensitiveUnlocked else {
                throw LedgerAPIError.server(status: 423, message: String(localized: "服务器敏感数据已锁定"))
            }
            return payload
        }
    }

    func consumeGmailOAuthResult(id: UUID) {
        guard gmailOAuthResult?.id == id else { return }
        gmailOAuthResult = nil
    }

    func dismissError() {
        errorMessage = nil
    }

    private func checkSession(at contextURL: URL, generation: Int, persistOrigin: Bool = false) async {
        errorMessage = nil
        do {
            let repository = try remoteRepository(at: contextURL)
            let health = try await repository.health()
            try health.validateForMobileClient()
            let auth = try await repository.authStatus()
            let passkeyStatus = isTrustedNativePasskeyOrigin(contextURL)
                ? try? await repository.passkeyStatus()
                : nil
            guard generation == requestGeneration else { return }
            accountPeriodBalancesAvailable = health.supportsAccountPeriodBalances
            privacyShielded = !applicationActive
            if persistOrigin {
                defaults.set(contextURL.absoluteString, forKey: Self.serverKey)
            }
            passkeyAvailable = passkeyStatus?.registered == true
            lockInterval = storedLockInterval(for: contextURL)
            clearBackgroundDate(for: contextURL)
            if isLocallyLocked(contextURL) {
                ledger = nil
                amountsVisible = false
                phase = .locked(authenticated: true)
            } else if auth.authDisabled {
                setLocallyLocked(false, for: contextURL)
                try await loadLedger(from: contextURL, generation: generation)
            } else if auth.authenticated && auth.sensitiveUnlocked {
                try await loadLedger(from: contextURL, generation: generation)
            } else {
                phase = .locked(authenticated: auth.authenticated)
            }
        } catch {
            guard generation == requestGeneration else { return }
            errorMessage = error.localizedDescription
            ledger = nil
            amountsVisible = false
            privacyShielded = false
            phase = .configuration
        }
    }

    /// Starts the cold-launch read for the active local ledger when its open is
    /// gated by device authentication. The read only touches the repository actor;
    /// the session's published state is unchanged until `loadLedger` adopts it.
    private func beginLocalStartupPrefetchIfNeeded() {
        guard localStartupPrefetch == nil, let localCatalog, let contextURL,
              case let .local(id) = location, localPrivacyProtectionEnabled,
              let descriptor = localLedgers.first(where: { $0.id == id }) else { return }
        let repository = localCatalog.repository(for: descriptor)
        let range = selectedRange
        let start = range.start, end = range.queryEndExclusive
        let today = LedgerDateRange.today(now: ledgerNow())
        let currency = storedValuationCurrency(for: contextURL)
        let task = Task<LocalStartupPrefetch.Result?, Never>(priority: .userInitiated) {
            do {
                if let cached = try await repository.cachedStartupPresentation(start: start, end: end,
                    today: today, valuationCurrency: currency) {
                    return .cached(cached)
                }
                guard let revision = try await repository.workspace.currentRevision() else { return nil }
                let page = try await repository.bootstrapPage(start: start, end: end, today: today,
                    valuationCurrency: currency, expectedRevisionID: revision.id)
                return .page(revisionID: revision.id, page)
            } catch {
                // Any failure falls back to the ordinary read after authentication.
                return nil
            }
        }
        localStartupPrefetch = LocalStartupPrefetch(repository: repository, start: start, end: end,
            today: today, valuationCurrency: currency, task: task)
    }

    /// Hands over a finished (or still running) startup read once, provided it was
    /// made for this repository and query and its revision is still current.
    private func takeLocalStartupPrefetch(for repository: LocalLedgerRepository, start: String, end: String,
                                          today: String, valuationCurrency: String) async -> LocalStartupPrefetch.Result? {
        guard let prefetch = localStartupPrefetch else { return nil }
        localStartupPrefetch = nil
        guard prefetch.repository === repository, prefetch.start == start, prefetch.end == end,
              prefetch.today == today, prefetch.valuationCurrency == valuationCurrency else {
            prefetch.task.cancel()
            return nil
        }
        guard let result = await prefetch.task.value else { return nil }
        let revisionID: UUID
        switch result {
        case let .cached(presentation): revisionID = presentation.revisionID
        case let .page(id, _): revisionID = id
        }
        // A sync or write may have published a newer generation while the sheet was up.
        guard (try? await repository.workspace.currentRevision())?.id == revisionID else { return nil }
        return result
    }

    private func loadLedger(
        from contextURL: URL,
        generation: Int,
        range: LedgerDateRange? = nil,
        valuationCurrency: String? = nil,
        preserveCachedLedgerOnSensitiveLock: Bool = false,
        deferLocalDerivedRefreshes: Bool = false
    ) async throws {
        let targetRange = range ?? selectedRange
        let targetCurrency = valuationCurrency ?? storedValuationCurrency(for: contextURL)
        let source = try repository(at: contextURL)
        let local = source as? LocalLedgerRepository
        let today = LedgerDateRange.today(now: ledgerNow())
        let payload: LedgerBootstrap
        let presentationRevision: UUID?
        var plugins: [String] = []
        var restoredStartup: LocalLedgerRepository.CachedStartupPresentation?
        var prefetchedPage: (revisionID: UUID, page: LocalBootstrapPage)?
        if let local {
            switch await takeLocalStartupPrefetch(for: local, start: targetRange.start,
                end: targetRange.queryEndExclusive, today: today, valuationCurrency: targetCurrency) {
            case let .cached(presentation)?: restoredStartup = presentation
            case let .page(revisionID, page)?: prefetchedPage = (revisionID, page)
            case nil: break
            }
            guard generation == requestGeneration else { return }
        }
        if let local, deferLocalDerivedRefreshes, restoredStartup == nil, prefetchedPage == nil {
            restoredStartup = try await local.cachedStartupPresentation(start: targetRange.start,
                end: targetRange.queryEndExclusive, today: today, valuationCurrency: targetCurrency)
        }
        if let restoredStartup {
            payload = restoredStartup.page.bootstrap.replacingTransactions(with: restoredStartup.page.transactionPage.transactions)
            presentationRevision = restoredStartup.revisionID
            plugins = restoredStartup.page.unsupportedPlugins ?? []
        } else if let prefetchedPage {
            payload = prefetchedPage.page.bootstrap.replacingTransactions(with: prefetchedPage.page.transactionPage.transactions)
            presentationRevision = prefetchedPage.revisionID
            plugins = prefetchedPage.page.unsupportedPlugins ?? []
        } else if let local {
            guard let revision = try await local.workspace.currentRevision() else {
                throw LocalLedgerError.operationFailed(String(localized: "账本版本尚未就绪"))
            }
            let page = try await local.bootstrapPage(start: targetRange.start,
                end: targetRange.queryEndExclusive, today: today, valuationCurrency: targetCurrency,
                expectedRevisionID: revision.id)
            payload = page.bootstrap.replacingTransactions(with: page.transactionPage.transactions)
            presentationRevision = revision.id
            plugins = page.unsupportedPlugins ?? []
        } else {
            payload = try await source.bootstrap(start: targetRange.start,
                end: targetRange.queryEndExclusive, today: today, valuationCurrency: targetCurrency)
            presentationRevision = nil
        }
        guard generation == requestGeneration else { return }
        guard payload.sensitiveUnlocked else {
            if preserveCachedLedgerOnSensitiveLock, ledger != nil {
                throw LedgerAPIError.server(status: 423, message: String(localized: "服务器敏感数据已锁定"))
            }
            _ = invalidateSession()
            clearTransactionMutations()
            ledger = nil
            amountsVisible = false
            phase = .locked(authenticated: true)
            return
        }
        if local != nil {
            // A previous explicit full-history share must not remain a default
            // session cache after a bounded bootstrap or a revision change.
            globalTransactions = []
            globalTransactionsLoadedAt = nil
            localGlobalTransactionsRevision = nil
        } else if !globalTransactions.isEmpty {
            globalTransactions.removeAll { transaction in
                if payload.transactions.contains(where: { $0.source == transaction.source }) { return true }
                let key = Self.transactionMutationKey(transaction.source)
                if let mutation = transactionMutations[transactionMutationAliases[key] ?? key],
                   mutation.phase.blocksFurtherWrites {
                    if case .delete = mutation.kind, mutation.phase == .confirmed {
                        return transaction.date >= targetRange.start && transaction.date < targetRange.queryEndExclusive
                    }
                    return mutation.uniqueSatisfiedTransaction(in: payload.transactions) != nil
                }
                return transaction.date >= targetRange.start && transaction.date < targetRange.queryEndExclusive
            }
            globalTransactions.append(contentsOf: payload.transactions)
        }
        if local == nil {
            reconcileTransactionMutations(in: payload.transactions, start: targetRange.start, end: targetRange.queryEndExclusive)
        }
        if let restoredStartup {
            invalidateOverviewCategories()
            localOverviewCategories = restoredStartup.categories
            overviewCategoriesRevisionID = restoredStartup.categories == nil ? nil : restoredStartup.revisionID
        } else if let local, let revisionID = presentationRevision {
            let matches = overviewCategoriesRevisionID == revisionID
                && localOverviewCategories?.start == targetRange.start
                && localOverviewCategories?.end == targetRange.queryEndExclusive
            if !matches {
                invalidateOverviewCategories()
                let cached = try? await local.cachedOverviewCategories(start: targetRange.start,
                    end: targetRange.queryEndExclusive, expectedRevisionID: revisionID,
                    valuationCurrency: targetCurrency)
                guard generation == requestGeneration else { return }
                let current = try await local.workspace.currentRevision()
                guard generation == requestGeneration, current?.id == revisionID else {
                    throw LocalLedgerWorkspace.WorkspaceError.staleRevision
                }
                localOverviewCategories = cached
                overviewCategoriesRevisionID = cached == nil ? nil : revisionID
            }
        }
        ledger = payload
        localPresentation = local.map {
            LocalPresentation(ledgerID: $0.descriptor.id,
                revisionID: presentationRevision, today: today, unsupportedPlugins: plugins)
        }
        if local != nil { retirePublishedLocalCommitReceipts() }
        storeValuationCurrency(payload.valuationCurrency, for: contextURL)
        selectedRange = targetRange
        amountsVisible = sceneReadable
        privacyShielded = !sceneReadable
        if let route = pendingExternalRoute?.route, case let .search(query) = route {
            prepareExternalSearch(query)
        }
        phase = .ready
        Task { await restoreImportIndexTrackingIfNeeded() }
        if local != nil, deferLocalDerivedRefreshes {
            let epoch = sessionEpoch, expectedLocation = location
            Task(priority: .utility) { @MainActor [weak self] in
                await Task.yield()
                guard let self, generation == self.requestGeneration,
                      epoch == self.sessionEpoch, expectedLocation == self.location,
                      self.phase == .ready else { return }
                await self.refreshLocalOverviewCategories()
                guard generation == self.requestGeneration, epoch == self.sessionEpoch,
                      expectedLocation == self.location, self.phase == .ready else { return }
                self.prefetchAnalysis()
                self.prefetchLocalTransactionSummary()
                self.prefetchLocalEvents()
                self.scheduleLocalWidgetPublish(.init(ledger: payload, contextURL: contextURL,
                    valuationCurrency: payload.valuationCurrency, generation: generation,
                    localRevisionID: presentationRevision))
            }
        } else {
            if local != nil { await refreshLocalOverviewCategories() }
            guard generation == requestGeneration else { return }
            if local != nil {
                // A local ledger can publish its widget snapshot off the critical
                // path: the snapshot is derived from the same generation that is
                // already displayed. Awaiting it here made every cold launch and
                // every unlock wait on five reports plus a Keychain read before
                // `loadLedger` returned. It is debounced so a burst of reloads
                // (save, refresh, sync) builds it once, after everything else.
                scheduleLocalWidgetPublish(.init(ledger: payload, contextURL: contextURL,
                    valuationCurrency: payload.valuationCurrency, generation: generation,
                    localRevisionID: presentationRevision))
            } else {
                await publishWidgetSnapshot(
                    ledger: payload,
                    contextURL: contextURL,
                    valuationCurrency: payload.valuationCurrency,
                    generation: generation,
                    localRevisionID: nil
                )
            }
            prefetchAnalysis()
            prefetchLocalTransactionSummary()
            prefetchLocalEvents()
        }
    }

    /// Fast enough to feel immediate for a short index, capped so a stalled one
    /// does not keep the radio busy.
    static var importIndexPollInitialInterval = Duration.milliseconds(500)
    static var importIndexPollMaximumInterval = Duration.seconds(8)

    private func beginImportIndexPolling(
        providerLabel: String,
        entryCount: Int,
        targetGitSHA: String?,
        baselineGitSHA: String?,
        startsActivity: Bool,
        trackingGeneration: Int
    ) {
        importIndexTask = Task { [weak self] in
            guard let self else { return }
            if startsActivity {
                await self.importIndexActivity.start(
                    providerLabel: providerLabel,
                    entryCount: entryCount,
                    targetGitSHA: targetGitSHA,
                    baselineGitSHA: baselineGitSHA
                )
            }
            guard !Task.isCancelled, self.importIndexGeneration == trackingGeneration else { return }
            var attempts = 0
            // Poll quickly at first so a short index is reported promptly, then
            // back off. A fixed one-second cadence spent up to 600 requests over
            // ten minutes on an index that was not moving.
            var interval = Self.importIndexPollInitialInterval
            while !Task.isCancelled, attempts < 600 {
                attempts += 1
                let info = try? await self.indexInfo(targetGitSHA: targetGitSHA)
                guard !Task.isCancelled, self.importIndexGeneration == trackingGeneration else { return }
                if let info,
                   self.indexHasAdvanced(
                       info,
                       targetGitSHA: targetGitSHA,
                       baselineGitSHA: baselineGitSHA
                   ) {
                    self.importIndexProgress = LedgerImportIndexProgress(
                        providerLabel: providerLabel,
                        entryCount: entryCount,
                        phase: .indexed
                    )
                    await self.importIndexActivity.complete()
                    if self.importIndexGeneration == trackingGeneration {
                        self.importIndexTask = nil
                    }
                    return
                }
                if attempts.isMultiple(of: 20) {
                    await self.importIndexActivity.updateIndexing()
                }
                try? await Task.sleep(for: interval)
                interval = min(interval * 2, Self.importIndexPollMaximumInterval)
            }
            if self.importIndexGeneration == trackingGeneration {
                self.importIndexTask = nil
            }
        }
    }

    private func restoreImportIndexTrackingIfNeeded() async {
        guard applicationActive, phase == .ready, importIndexTask == nil,
              !importIndexRestoreInFlight else { return }
        importIndexRestoreInFlight = true
        let trackingGeneration = importIndexGeneration
        defer { importIndexRestoreInFlight = false }
        guard let pending = await importIndexActivity.restorePending(),
              trackingGeneration == importIndexGeneration else { return }
        if pending.phase == "indexed" {
            await importIndexActivity.complete()
            return
        }
        let targetGitSHA = normalizedGitSHA(pending.targetGitSHA)
        let baselineGitSHA = normalizedGitSHA(pending.baselineGitSHA)
        guard targetGitSHA != nil || baselineGitSHA != nil else {
            await importIndexActivity.end(immediately: true)
            return
        }
        importIndexProgress = LedgerImportIndexProgress(
            providerLabel: pending.providerLabel,
            entryCount: pending.entryCount,
            phase: .indexing
        )
        beginImportIndexPolling(
            providerLabel: pending.providerLabel,
            entryCount: pending.entryCount,
            targetGitSHA: targetGitSHA,
            baselineGitSHA: baselineGitSHA,
            startsActivity: false,
            trackingGeneration: trackingGeneration
        )
    }

    private func indexHasAdvanced(
        _ info: LedgerIndexInfo,
        targetGitSHA: String?,
        baselineGitSHA: String?
    ) -> Bool {
        guard info.enabled, info.active == true else { return false }
        if info.requestCompleted == true {
            return true
        }
        guard let current = normalizedGitSHA(info.gitSHA) else { return false }
        if let targetGitSHA {
            return current.caseInsensitiveCompare(targetGitSHA) == .orderedSame
        }
        if let baselineGitSHA {
            return current.caseInsensitiveCompare(baselineGitSHA) != .orderedSame
        }
        return false
    }

    private func normalizedGitSHA(_ value: String?) -> String? {
        let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let normalized, !normalized.isEmpty else { return nil }
        return normalized
    }

    private func stopImportIndexTracking() {
        importIndexGeneration &+= 1
        importIndexTask?.cancel()
        importIndexTask = nil
        importIndexProgress = nil
        Task { await importIndexActivity.end(immediately: true) }
    }

    /// Replace any waiting local publish with this one and restart the wait.
    /// A publish already running is left alone; it ends well inside this
    /// request's debounce, so the newer snapshot is written last.
    ///
    /// The wait is checked against the ledger and revision, not the request
    /// generation: a pull-to-refresh or range change in the window that then
    /// fails must not drop the last good snapshot with nothing to replace it.
    private func scheduleLocalWidgetPublish(_ request: WidgetPublishRequest) {
        pendingWidgetPublish = request
        pendingWidgetPublishTask?.cancel()
        pendingWidgetPublishTask = nil
        // A reload finishing after the app left the foreground would sleep in a
        // suspended process; the transition's own flush already ran.
        guard applicationActive, !applicationBackground else {
            flushPendingWidgetPublish()
            return
        }
        let delay = Self.localWidgetPublishDebounceNanoseconds
        pendingWidgetPublishTask = Task(priority: .utility) { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, let request = self.pendingWidgetPublish else { return }
            self.pendingWidgetPublish = nil
            self.pendingWidgetPublishTask = nil
            guard self.contextURL == request.contextURL, self.phase == .ready,
                  request.localRevisionID == self.localPresentation?.revisionID else { return }
            await self.publishWidgetSnapshot(ledger: request.ledger, contextURL: request.contextURL,
                valuationCurrency: request.valuationCurrency, generation: request.generation,
                localRevisionID: request.localRevisionID, pinnedToGeneration: false)
        }
    }

    /// Publish a waiting local snapshot now instead of after its debounce. The
    /// app is leaving the foreground or locking, and either can retire the
    /// generation the request was pinned to, so the flushed publish is checked
    /// against its ledger only. Its data is what the screen already showed.
    func flushPendingWidgetPublish() {
        guard let request = pendingWidgetPublish else { return }
        pendingWidgetPublish = nil
        pendingWidgetPublishTask?.cancel()
        pendingWidgetPublishTask = nil
        Task { @MainActor [weak self] in
            #if canImport(UIKit)
            var backgroundTaskID = UIBackgroundTaskIdentifier.invalid
            backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "ledger.flush-widget") {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
                backgroundTaskID = .invalid
            }
            #endif
            await self?.publishWidgetSnapshot(ledger: request.ledger, contextURL: request.contextURL,
                valuationCurrency: request.valuationCurrency, generation: request.generation,
                localRevisionID: request.localRevisionID, pinnedToGeneration: false)
            #if canImport(UIKit)
            if backgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
                backgroundTaskID = .invalid
            }
            #endif
        }
    }

    /// True while a local widget publish is waiting out its debounce.
    var hasPendingWidgetPublish: Bool { pendingWidgetPublish != nil }

    private func publishWidgetSnapshot(
        ledger: LedgerBootstrap,
        contextURL: URL,
        valuationCurrency: String,
        generation: Int,
        localRevisionID: UUID? = nil,
        pinnedToGeneration: Bool = true
    ) async {
        // The home screen keeps no demo numbers; it shows the real ledger
        // again once 演示模式 ends.
        guard !isDemoMode else { return }
        let widgetRefreshAttemptAt = ledgerNow()
        let month = LedgerDateRange.current(.month, now: widgetRefreshAttemptAt)
        let today = LedgerDateRange.today(now: widgetRefreshAttemptAt)
        let weekStart = LedgerWidgetDates.weekStart(today)
        // Range changes and pull-to-refresh reload the ledger, but the widget
        // shows fixed windows (today, week, month, year). For a local ledger at
        // the same revision, currency and day it would rebuild the same snapshot
        // from five more reports.
        let publishKey = localRevisionID.map {
            WidgetPublishKey(context: contextURL, revisionID: $0, currency: valuationCurrency, today: today)
        }
        if let publishKey, publishKey == lastWidgetPublish { return }
        guard let repository = try? repository(at: contextURL) else { return }
        async let weekRequest: LedgerHomeReport? = try? await repository.homeReport(
            start: weekStart, end: LedgerWidgetDates.adding(7, to: weekStart),
            valuationCurrency: valuationCurrency
        )
        async let yearRequest: LedgerHomeReport? = try? await repository.homeReport(
            start: String(today.prefix(4)) + "-01-01",
            end: String((Int(today.prefix(4)) ?? 2026) + 1) + "-01-01", valuationCurrency: valuationCurrency
        )
        async let historyRequest: LedgerHomeReport? = try? await repository.homeReport(
            start: LedgerWidgetDates.adding(-77, to: weekStart),
            end: LedgerWidgetDates.adding(1, to: today), valuationCurrency: valuationCurrency
        )
        async let reportRequest: LedgerHomeReport? = try? await repository.homeReport(
            start: month.start,
            end: month.queryEndExclusive,
            valuationCurrency: valuationCurrency
        )
        async let importDocumentsRequest: [LedgerImportDocument]? = try? await repository.importDocuments()
        let localRepository = repository as? LocalLedgerRepository
        async let budgetRequest: LedgerBudgetOverview? = try? await localRepository?.budgetOverview(
            day: today, today: today, currency: valuationCurrency
        )
        let (report, importDocuments, week, year, history) = await (reportRequest, importDocumentsRequest, weekRequest, yearRequest, historyRequest)
        let budget = await budgetRequest
        // A flushed publish outlives a lock that lands while it runs, but never
        // a logout or a switch to another ledger.
        func stillCurrent() -> Bool {
            guard self.contextURL == contextURL else { return false }
            if pinnedToGeneration { return generation == requestGeneration && phase == .ready }
            switch phase {
            case .ready, .locked: return true
            default: return false
            }
        }
        guard self.contextURL == contextURL, !pinnedToGeneration || generation == requestGeneration else {
            return
        }
        await ensureWidgetCredential(for: contextURL, valuationCurrency: valuationCurrency)
        // Credential registration can suspend while the user ends or locks this session.
        guard stillCurrent() else {
            return
        }
        guard let report else {
            return
        }
        let freshSnapshot = LedgerWidgetSnapshotBuilder.make(
            report: report,
            ledger: ledger,
            importDocuments: importDocuments ?? [],
            importsUpdatedAt: importDocuments == nil ? nil : Date()
        )
        var snapshot: LedgerWidgetSnapshot
        if importDocuments == nil, let previous = widgetSnapshotStore.load() {
            snapshot = LedgerWidgetSnapshot(
                updatedAt: freshSnapshot.updatedAt,
                expense: freshSnapshot.expense,
                accounts: freshSnapshot.accounts,
                imports: previous.imports,
                importsUpdatedAt: previous.importsUpdatedAt
            )
        } else {
            snapshot = freshSnapshot
        }
        if let week, let year, let history {
            snapshot.insights = LedgerWidgetExpenseInsights(
                updatedAt: ISO8601DateFormatter().string(from: widgetRefreshAttemptAt),
                week: LedgerWidgetSnapshotBuilder.make(report: week, ledger: ledger).expense,
                year: LedgerWidgetSnapshotBuilder.make(report: year, ledger: ledger).expense,
                history: LedgerWidgetSnapshotBuilder.make(report: history, ledger: ledger).expense
            )
        } else if let previous = widgetSnapshotStore.load()?.insights, previous.history.currency == report.currency {
            snapshot.insights = previous
        }
        snapshot.budget = budget.map { LedgerWidgetSnapshotBuilder.budget($0, accounts: ledger.accounts) }
        guard (try? widgetSnapshotStore.saveIfNewer(
            snapshot,
            attemptedAt: widgetRefreshAttemptAt
        )) != nil else { return }
        // Only a complete publish may be skipped next time.
        if importDocuments != nil, week != nil, year != nil, history != nil { lastWidgetPublish = publishKey }
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    private func clearWidgetSnapshot() {
        lastWidgetPublish = nil
        widgetSnapshotStore.clear()
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    private func handleBootstrapSessionError(_ error: Error, contextURL: URL) {
        errorMessage = error.localizedDescription
        guard let apiError = error as? LedgerAPIError,
              case let .server(status, _) = apiError,
              status == 401 || status == 423 else { return }
        _ = invalidateSession()
        clearTransactionMutations()
        ledger = nil
        amountsVisible = false
        if status == 401 {
            clearAuthenticationCookies(for: contextURL)
            setLocallyLocked(false, for: contextURL)
            phase = .locked(authenticated: false)
        } else {
            clearSensitiveCookie(for: contextURL)
            phase = .locked(authenticated: true)
        }
    }

    private func storedValuationCurrency(for contextURL: URL) -> String {
        Self.storedValuationCurrency(origin: contextURL.absoluteString, defaults: defaults)
    }

    nonisolated static func storedValuationCurrency(origin: String, defaults: UserDefaults) -> String {
        let currencies = defaults.dictionary(forKey: valuationCurrenciesKey) as? [String: String]
        let stored = currencies?[origin]?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let stored, !stored.isEmpty { return stored }
        return "CNY"
    }

    private func storeValuationCurrency(_ currency: String, for contextURL: URL) {
        let normalized = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { return }
        var currencies = defaults.dictionary(forKey: Self.valuationCurrenciesKey) as? [String: String] ?? [:]
        currencies[contextURL.absoluteString] = normalized
        defaults.set(currencies, forKey: Self.valuationCurrenciesKey)
    }

    private func storePendingGmailOAuthState(_ state: String, for contextURL: URL) {
        var states = pendingGmailOAuthStates()
        var values = states[contextURL.absoluteString] ?? []
        values.removeAll { $0 == state }
        values.append(state)
        states[contextURL.absoluteString] = Array(values.suffix(8))
        savePendingGmailOAuthStates(states)
    }

    private func consumePendingGmailOAuthState(_ state: String, for contextURL: URL) -> Bool {
        var states = pendingGmailOAuthStates()
        guard var values = states[contextURL.absoluteString],
              let index = values.firstIndex(of: state) else { return false }
        values.remove(at: index)
        if values.isEmpty {
            states.removeValue(forKey: contextURL.absoluteString)
        } else {
            states[contextURL.absoluteString] = values
        }
        savePendingGmailOAuthStates(states)
        return true
    }

    private func clearPendingGmailOAuthState(for contextURL: URL) {
        var states = pendingGmailOAuthStates()
        states.removeValue(forKey: contextURL.absoluteString)
        savePendingGmailOAuthStates(states)
    }

    private func pendingGmailOAuthStates() -> [String: [String]] {
        guard let data = defaults.data(forKey: Self.gmailOAuthStatesKey),
              let states = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }
        return states
    }

    private func savePendingGmailOAuthStates(_ states: [String: [String]]) {
        if states.isEmpty {
            defaults.removeObject(forKey: Self.gmailOAuthStatesKey)
        } else if let data = try? JSONEncoder().encode(states) {
            defaults.set(data, forKey: Self.gmailOAuthStatesKey)
        }
    }

    /// Each location retains one repository for this session's lifetime.
    func repository(at location: LedgerLocation) throws -> any LedgerRepository {
        if localOnly, case .remote = location {
            throw LedgerRepositoryError.unsupportedLocation(location)
        }
        if let cached = repositories[location] { return cached }
        let repository = try repositoryFactory(location)
        repositories[location] = repository
        return repository
    }

    var activeRepository: (any LedgerRepository)? {
        get throws {
            guard let location else { return nil }
            return try repository(at: location)
        }
    }

    private func repository(at contextURL: URL) throws -> any LedgerRepository {
        if contextURL.scheme == "ledger-local", let host = contextURL.host, let id = UUID(uuidString: host) {
            return try repository(at: .local(id))
        }
        return try repository(at: .remote(contextURL))
    }

    private func remoteRepository(at contextURL: URL) throws -> any RemoteLedgerCapabilities {
        guard let remote = try repository(at: contextURL) as? any RemoteLedgerCapabilities else {
            throw LedgerRepositoryError.capabilityUnavailable("remote services")
        }
        return remote
    }

    private func performGmailRequest<Value: Sendable>(
        _ operation: @Sendable (any LedgerRemoteGmail) async throws -> Value
    ) async throws -> Value {
        try await performSensitiveRequest { repository in
            guard let gmail = repository as? any LedgerRemoteGmail else {
                throw LedgerRepositoryError.capabilityUnavailable("Gmail")
            }
            return try await operation(gmail)
        }
    }

    private func performSensitiveRequest<Value: Sendable>(
        validatesRequestGeneration: Bool = true,
        _ operation: @Sendable (any LedgerRepository) async throws -> Value
    ) async throws -> Value {
        guard phase == .ready, let contextURL else {
            throw LedgerAPIError.incompatibleServer(String(localized: "当前账本会话不可用"))
        }
        let generation = requestGeneration
        let epoch = sessionEpoch
        do {
            let value = try await operation(repository(at: contextURL))
            guard (!validatesRequestGeneration || generation == requestGeneration),
                  epoch == sessionEpoch,
                  self.contextURL == contextURL,
                  phase == .ready else {
                throw CancellationError()
            }
            return value
        } catch let error as LedgerAPIError {
            if case let .server(status, _) = error,
               status == 401 || status == 423,
               (!validatesRequestGeneration || generation == requestGeneration),
               epoch == sessionEpoch,
                self.contextURL == contextURL,
                phase == .ready {
                _ = invalidateSession()
                clearTransactionMutations()
                ledger = nil
                amountsVisible = false
                if status == 401 {
                    clearAuthenticationCookies(for: contextURL)
                    setLocallyLocked(false, for: contextURL)
                    phase = .locked(authenticated: false)
                } else {
                    clearSensitiveCookie(for: contextURL)
                    phase = .locked(authenticated: true)
                }
            }
            throw error
        }
    }

    /// Revoke every reader and drop the rows on screen. Use when the rows no
    /// longer describe what the user asked for: another filter, range or ledger,
    /// a privacy shield, or the app leaving the foreground.
    func resetLocalTransactionWindow() {
        cancelLocalTransactionReaders()
        clearLocalTransactionRows()
    }

    /// Revoke every reader but keep the rows on screen, marked stale by the nil
    /// window (no continuation, so nothing appends onto them). The next first
    /// window replaces them in one assignment. Use when the same list is about to
    /// be re-read at a newer revision: a refresh or an appended transaction.
    ///
    /// Revocation is synchronous on the session actor. Reader cleanup may run
    /// later; generation checks, not actor-task ordering, prevent late publication.
    func cancelLocalTransactionReaders() {
        pendingWindowID = nil
        pendingWindowTask?.cancel(); pendingWindowTask = nil
        pendingReadSequence = nil
        discardLocalEventReportExport()
        eventWindowID = nil
        eventWindowTask?.cancel(); eventWindowTask = nil
        eventReportID = nil
        eventReportTask?.cancel(); eventReportTask = nil
        widgetWindowRequestID = nil
        widgetWindowTask?.cancel(); widgetWindowTask = nil
        widgetSummaryRequestID = nil
        widgetSummaryTask?.cancel(); widgetSummaryTask = nil
        accountPageRequestID = nil
        accountPageTask?.cancel(); accountPageTask = nil
        accountTrendRequestID = nil
        accountTrendTask?.cancel(); accountTrendTask = nil
        accountReadSequence = nil
        localGlobalSearchInvalidation &+= 1
        globalSearchTask?.cancel()
        globalSearchTask = nil
        globalSearchRequestID = nil
        localSearchSequence = nil
        transactionSelectionID = nil
        transactionSelectionTask?.cancel()
        transactionSelectionTask = nil
        discardLocalTransactionShare()
        localTransactionActionID = nil
        transactionWindowGeneration &+= 1
        transactionSummaryTask?.cancel()
        transactionSummaryTask = nil
        localTransactionSummary = nil
        isLocalTransactionSummaryLoading = false
        localTransactionSummaryError = nil
        transactionWindowAnchors.removeAll()
        localTransactionWindowIndex = 0
        transactionWindowTask?.cancel()
        transactionWindowTask = nil
        transactionDetailTask?.cancel()
        transactionDetailTask = nil
        let reader = transactionWindowReader
        transactionWindowReader = nil
        transactionWindowContext = nil
        localTransactionWindow = nil
        isLocalTransactionFirstWindowLoading = false
        localTransactionAppend.set(false)
        localTransactionWindowError = nil
        if let reader { Task { await reader.invalidate() } }
    }

    /// Another ledger, or a shielded one.
    private func discardLocalEvents() {
        eventPrefetch?.cancel(); eventPrefetch = nil
        eventTagSummaryID = nil
        eventTagSummaryTask?.cancel(); eventTagSummaryTask = nil
        eventTagSummaryRevision = nil
        if localEventTagSummaries != nil { localEventTagSummaries = nil }
        if localEvents != nil { localEvents = nil }
        localEventTagSummaryError = nil; isLocalEventTagSummaryLoading = false
    }

    func keepLocalEvents(_ snapshot: LedgerEventsSnapshot) {
        if localEvents != snapshot { localEvents = snapshot }
    }

    /// Reads what 事件 and 附件 show before they are opened. A version already
    /// read comes from disk; after a write the model is loaded anyway.
    private func prefetchLocalEvents() {
        eventPrefetch?.cancel()
        guard Self.prefetchesLocalTransactionSummary, isLocal else { return }
        eventPrefetch = Task(priority: .utility) { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            _ = try? await self.events()
            guard !Task.isCancelled else { return }
            await self.loadLocalEventTagSummaries()
            guard !Task.isCancelled else { return }
            _ = try? await self.documents()
        }
    }

    private func clearLocalTransactionRows() {
        localTransactionRowsGeneration &+= 1
        if !localTransactionAccumulatedRows.isEmpty { localTransactionAccumulatedRows = [] }
        localTransactionAccumulatedIDs = []
        localTransactionReachedRowCap = false
    }

    private func localReadContext() throws -> LocalReadContext {
        guard let presentation = localPresentation, let revision = presentation.revisionID else {
            throw CancellationError()
        }
        let context = LocalReadContext(generation: transactionWindowGeneration,
            request: requestGeneration, epoch: sessionEpoch, presentation: presentation,
            revisionID: revision, range: selectedRange)
        try validateLocalRead(context)
        return context
    }

    /// Use on both sides of every suspension, including cached-window reads and
    /// the final workspace revision lookup. No await may follow final validation
    /// before publication/return to the caller. Confirmed overlays may outlive a
    /// monthly refresh; revision-verified native rows, not those overlays, own reads.
    private func validateLocalRead(_ context: LocalReadContext) throws {
        try Task.checkCancellation()
        guard !context.windowScoped || context.generation == transactionWindowGeneration,
              context.request == requestGeneration, context.epoch == sessionEpoch,
              location == .local(context.presentation.ledgerID),
              localPresentation == context.presentation, selectedRange == context.range,
              phase == .ready, !privacyShielded, sceneReadable, !applicationBackground,
              !isRangeLoading, !isValuationCurrencyLoading,
              !transactionMutations.values.contains(where: { $0.phase == .pending }) else {
            throw CancellationError()
        }
    }

    /// Reuse the published page while its read context and filter remain valid.
    func ensureLocalTransactionWindow(filter: LedgerTransactionFilter = .init(),
                                      limits: LocalTransactionWindow.Limits = .init()) async {
        if localTransactionWindow != nil, transactionWindowReader != nil,
           transactionWindowFilter == filter, transactionWindowLimits == limits,
           let context = transactionWindowContext,
           (try? validateLocalRead(context)) != nil {
            return
        }
        // Every invalidation advances the window generation, so a first read
        // started at this generation is still a valid read of this list. Wait for
        // it without cancelling it: another caller owns it.
        if let task = transactionWindowTask, firstWindowGeneration == transactionWindowGeneration,
           transactionWindowFilter == filter, transactionWindowLimits == limits {
            await task.value
            if localTransactionWindow != nil || localTransactionWindowError != nil || Task.isCancelled { return }
        }
        await loadLocalTransactionWindow(filter: filter, limits: limits)
    }

    /// Explicitly reload the first window, including after a retry.
    func loadLocalTransactionWindow(filter: LedgerTransactionFilter = .init(),
                                    limits: LocalTransactionWindow.Limits = .init()) async {
        guard !Task.isCancelled else { return }
        // Re-reading the same list keeps its rows until the first window lands;
        // a different filter or page size means the rows on screen are wrong now.
        if filter == transactionWindowFilter, limits == transactionWindowLimits {
            cancelLocalTransactionReaders()
        } else {
            resetLocalTransactionWindow()
        }
        transactionWindowFilter = filter
        transactionWindowLimits = limits
        guard let context = try? localReadContext(), let repository = localRepository else { return }
        if localTransactionSummary == nil, let cached = cachedLocalTransactionSummary(context: context, filter: filter) {
            localTransactionSummary = cached
        }
        firstWindowGeneration = context.generation
        await runLocalTransactionWindow(context: context, repository: repository, filter: filter, limits: limits)
        if firstWindowGeneration == context.generation { firstWindowGeneration = nil }
    }

    /// Append the next bounded window to the rows already on screen. This is the
    /// infinite-scroll entry point: rows accumulate up to the window accumulator
    /// cap, then the reader stops appending and reports that more remain.
    /// Concurrent calls are no-ops and cannot overwrite the active read.
    /// `windows` are read together and appended in one update. `beforePublishing`
    /// may hold the rows back; the read is checked again after it returns.
    func loadNextLocalTransactionWindow(windows: Int = 1,
                                        beforePublishing: (@MainActor () async -> Void)? = nil) async {
        guard !Task.isCancelled, !isLocalTransactionWindowLoading,
              localTransactionWindow?.continuation != nil,
              localTransactionAccumulatedRows.count < Self.localTransactionRowCap,
              let context = transactionWindowContext, let repository = localRepository,
              (try? validateLocalRead(context)) != nil else { return }
        await runLocalTransactionWindow(context: context, repository: repository,
            targetIndex: localTransactionWindowIndex + 1, append: true,
            windows: windows, beforePublishing: beforePublishing)
    }

    /// Reload the previous window in place. Used when the reader is restored from a
    /// checkpoint; scrolling lists normally only move forward.
    func loadPreviousLocalTransactionWindow() async {
        guard !Task.isCancelled, !isLocalTransactionWindowLoading,
              localTransactionWindowIndex > 0,
              let context = transactionWindowContext, let repository = localRepository,
              (try? validateLocalRead(context)) != nil else { return }
        await runLocalTransactionWindow(context: context, repository: repository,
            filter: transactionWindowFilter, limits: transactionWindowLimits,
            targetIndex: localTransactionWindowIndex - 1, replay: true)
    }

    /// Complete counts/facets/day totals independently of scroll position.
    /// No visible rows are retained by this scan and nothing is published before
    /// EOF. Errors stay separate from the currently usable bounded list window.
    func loadLocalTransactionSummary() async {
        guard !Task.isCancelled, !isLocalTransactionSummaryLoading,
              localTransactionSummary == nil,
              let context = transactionWindowContext, let repository = localRepository,
              (try? validateLocalRead(context)) != nil else { return }
        let filter = transactionWindowFilter
        if let cached = cachedLocalTransactionSummary(context: context, filter: filter) {
            localTransactionSummary = cached
            return
        }
        // The warm-up after load is already counting this exact list: wait for it
        // rather than scanning the range a second time.
        let prefetch = transactionSummaryPrefetch.flatMap {
            filter == LedgerTransactionFilter() && $0.ledgerID == context.presentation.ledgerID
                && $0.revisionID == context.revisionID && $0.range == context.range ? $0.task : nil
        }
        isLocalTransactionSummaryLoading = true
        localTransactionSummaryError = nil
        let task = Task { @MainActor [self] in
            defer {
                if context.generation == transactionWindowGeneration {
                    isLocalTransactionSummaryLoading = false
                    transactionSummaryTask = nil
                }
            }
            do {
                if let prefetch {
                    await prefetch.value
                    try validateLocalRead(context)
                    if let cached = cachedLocalTransactionSummary(context: context, filter: filter) {
                        localTransactionSummary = cached
                        return
                    }
                }
                try validateLocalRead(context)
                let result = try await repository.transactionSummary(start: context.range.start,
                    end: context.range.queryEndExclusive, filter: filter,
                    expectedRevisionID: context.revisionID)
                try validateLocalRead(context)
                let revision = try await repository.workspace.currentRevision()
                try validateLocalRead(context)
                guard revision?.id == context.revisionID else {
                    throw LocalLedgerWorkspace.WorkspaceError.staleRevision
                }
                localTransactionSummary = result
                cacheLocalTransactionSummary(result, context: context, filter: filter)
            } catch {
                guard context.generation == transactionWindowGeneration else { return }
                if localTransactionSummary == nil, !(error is CancellationError) && !Task.isCancelled {
                    localTransactionSummaryError = error.localizedDescription
                }
            }
        }
        transactionSummaryTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Counts the unfiltered list for the selected range at low priority after the
    /// ledger loads, so the transactions page opens with its count and tab counts
    /// instead of counting in front of the user.
    private func prefetchLocalTransactionSummary() {
        transactionSummaryPrefetch?.task.cancel()
        transactionSummaryPrefetch = nil
        guard Self.prefetchesLocalTransactionSummary, isLocal, let repository = localRepository, var context = try? localReadContext() else { return }
        context.windowScoped = false
        let filter = LedgerTransactionFilter()
        guard cachedLocalTransactionSummary(context: context, filter: filter) == nil else { return }
        let task = Task(priority: .utility) { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            do {
                try self.validateLocalRead(context)
                let result = try await repository.transactionSummary(start: context.range.start,
                    end: context.range.queryEndExclusive, filter: filter,
                    expectedRevisionID: context.revisionID)
                try self.validateLocalRead(context)
                let revision = try await repository.workspace.currentRevision()
                try self.validateLocalRead(context)
                guard revision?.id == context.revisionID else { return }
                self.cacheLocalTransactionSummary(result, context: context, filter: filter)
            } catch {}
        }
        transactionSummaryPrefetch = (context.presentation.ledgerID, context.revisionID, context.range, task)
    }

    private func cachedLocalTransactionSummary(context: LocalReadContext,
                                               filter: LedgerTransactionFilter) -> LocalTransactionScan.Result? {
        localTransactionSummaryCache.first {
            $0.ledgerID == context.presentation.ledgerID && $0.revisionID == context.revisionID
                && $0.range == context.range && $0.filter == filter
        }?.result
    }

    private func cacheLocalTransactionSummary(_ result: LocalTransactionScan.Result, context: LocalReadContext,
                                              filter: LedgerTransactionFilter) {
        let entry = CachedTransactionSummary(ledgerID: context.presentation.ledgerID,
            revisionID: context.revisionID, range: context.range, filter: filter, result: result.withoutVisibleRows)
        var cache = localTransactionSummaryCache.filter {
            !($0.ledgerID == entry.ledgerID && $0.range == entry.range && $0.filter == entry.filter)
        }
        cache.insert(entry, at: 0)
        localTransactionSummaryCache = Array(cache.prefix(Self.transactionSummaryCacheLimit))
    }

    /// Every tab's count for the list's filter, from the newest summary of this
    /// ledger and range. The scan counts tabs without the kind filter, so any
    /// tab's summary serves all of them. While a save is being re-counted it may
    /// describe the previous revision, like the rows kept on screen meanwhile.
    func localTransactionKindCountsHint(for filter: LedgerTransactionFilter) -> LocalTransactionScan.KindCounts? {
        guard isLocal, phase == .ready, !privacyShielded, let presentation = localPresentation else { return nil }
        let matches = localTransactionSummaryCache.filter {
            $0.ledgerID == presentation.ledgerID && $0.range == selectedRange
                && $0.filter.kindAgnostic == filter.kindAgnostic
        }
        return (matches.first { $0.revisionID == presentation.revisionID } ?? matches.first)?.result.kindCounts
    }

    /// Off only in tests that count page reads or assert an uncounted list.
    static var prefetchesLocalTransactionSummary = true

    /// Rows kept on screen for the scrolling list, so a long scroll cannot grow the
    /// accumulator without bound. Internal so tests can exercise the cap cheaply.
    static var localTransactionRowCap = 1_000

    private func runLocalTransactionWindow(context: LocalReadContext, repository: LocalLedgerRepository,
        filter: LedgerTransactionFilter = .init(), limits: LocalTransactionWindow.Limits = .init(),
        targetIndex: Int = 0, replay: Bool = false, append: Bool = false,
        windows: Int = 1, beforePublishing: (@MainActor () async -> Void)? = nil) async {
        if append { localTransactionAppend.set(true) } else { isLocalTransactionFirstWindowLoading = true }
        if localTransactionWindowError != nil { localTransactionWindowError = nil }
        let task = Task { @MainActor [self] in
            defer {
                if context.generation == transactionWindowGeneration {
                    if append { localTransactionAppend.set(false) } else { isLocalTransactionFirstWindowLoading = false }
                    transactionWindowTask = nil
                }
            }
            do {
                try validateLocalRead(context)
                let reader: LocalTransactionWindow
                let checkpoint = replay && targetIndex > 0 ? transactionWindowAnchors.checkpoint(for: targetIndex) : nil
                var replayIndex = checkpoint == nil ? 0 : targetIndex
                if replay, let old = transactionWindowReader {
                    transactionWindowReader = nil
                    await old.invalidate()
                    try validateLocalRead(context)
                }
                if let existing = transactionWindowReader {
                    reader = existing
                } else {
                    reader = try await repository.makeTransactionWindow(start: context.range.start,
                        end: context.range.queryEndExclusive, filter: filter,
                        expectedRevisionID: context.revisionID, limits: limits, checkpoint: checkpoint)
                    do { try validateLocalRead(context) }
                    catch {
                        Task { await reader.invalidate() }
                        throw error
                    }
                    transactionWindowReader = reader
                    transactionWindowContext = context
                }
                try validateLocalRead(context)
                var window = try await reader.nextWindow()
                try validateLocalRead(context)
                if replay {
                    while replayIndex < targetIndex {
                        guard let continuation = window.continuation else {
                            throw LocalTransactionWindow.WindowError.invalidCheckpoint
                        }
                        transactionWindowAnchors.insert(continuation, for: replayIndex + 1)
                        window = try await reader.nextWindow()
                        try validateLocalRead(context)
                        replayIndex += 1
                    }
                }
                var rows = window.transactions
                var lastIndex = targetIndex
                while append, lastIndex - targetIndex + 1 < windows, let continuation = window.continuation,
                      localTransactionAccumulatedRows.count + rows.count < Self.localTransactionRowCap {
                    lastIndex += 1
                    transactionWindowAnchors.insert(continuation, for: lastIndex)
                    window = try await reader.nextWindow()
                    try validateLocalRead(context)
                    rows += window.transactions
                }
                if let beforePublishing {
                    await beforePublishing()
                    try validateLocalRead(context)
                }
                // A cached candidate page bypasses the repository provider. Always
                // check the workspace again, even at EOF, before publishing it.
                let revision = try await repository.workspace.currentRevision()
                try validateLocalRead(context)
                guard revision?.id == context.revisionID else {
                    throw LocalLedgerWorkspace.WorkspaceError.staleRevision
                }
                if let continuation = window.continuation {
                    transactionWindowAnchors.insert(continuation, for: lastIndex + 1)
                }
                if append {
                    // Append the window in order. Duplicate ids cannot occur on the
                    // normal path (strict cursor + revision checks); filtering them
                    // only guards a retried identical window from doubling rows.
                    // One assignment for the window: each mutation of a published
                    // array copies all of it and notifies every observer.
                    let added = rows.filter { localTransactionAccumulatedIDs.insert($0.id).inserted }
                    if !added.isEmpty { localTransactionAccumulatedRows += added }
                    let reachedCap = localTransactionAccumulatedRows.count >= Self.localTransactionRowCap
                    if reachedCap != localTransactionReachedRowCap { localTransactionReachedRowCap = reachedCap }
                } else {
                    localTransactionRowsGeneration &+= 1
                    localTransactionAccumulatedRows = window.transactions
                    localTransactionAccumulatedIDs = Set(window.transactions.map(\.id))
                    localTransactionReachedRowCap = false
                }
                localTransactionWindowIndex = lastIndex
                localTransactionWindow = window // complete summary exists only at EOF
                if let summary = window.summary {
                    localTransactionSummary = summary
                    cacheLocalTransactionSummary(summary, context: context, filter: transactionWindowFilter)
                    localTransactionSummaryError = nil
                    transactionSummaryTask?.cancel()
                    transactionSummaryTask = nil
                    isLocalTransactionSummaryLoading = false
                }
            } catch {
                guard context.generation == transactionWindowGeneration else { return }
                let cancelled = error is CancellationError || Task.isCancelled
                // A cancelled re-read leaves the previous rows; a failed one must
                // not keep showing them beside the error.
                if cancelled { cancelLocalTransactionReaders() } else { resetLocalTransactionWindow() }
                if !cancelled { localTransactionWindowError = error.localizedDescription }
            }
        }
        transactionWindowTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Hydrate an exact, revision-verified original for a caller-owned operation.
    /// Deliberately does NOT seed knownTransaction, resolution, or any detail cache.
    /// Wiring this into editing requires a separate mutation-authority migration.
    func localTransactionDetail(source: TransactionSource) async throws -> LedgerTransaction {
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        guard transactionDetailTask == nil else { throw LocalTransactionWindow.WindowError.busy }
        let task = Task { @MainActor [self] in
            try validateLocalRead(context)
            let detail = try await repository.transactionDetail(source: source, expectedRevisionID: context.revisionID)
            try validateLocalRead(context)
            return detail
        }
        transactionDetailTask = task
        defer {
            if context.generation == transactionWindowGeneration { transactionDetailTask = nil }
        }
        let detail = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        // The caller may resume after a lifecycle/revision change even if the
        // child finished. The final freshness check belongs to the returning task.
        try validateLocalRead(context)
        let revision = try await repository.workspace.currentRevision()
        try validateLocalRead(context)
        guard revision?.id == context.revisionID else {
            throw LocalLedgerWorkspace.WorkspaceError.staleRevision
        }
        return detail
    }

    /// Report history remains independent of complete aggregates. Keep only a
    /// bounded window; replay earlier pages instead of collecting every tagged row.
    /// Reads all history so a tag spanning several months is never clipped.
    func localEventTagWindow(_ tag: String, index: Int = 0) async throws -> LocalTransactionWindow.Window {
        guard (0..<10_000).contains(index) else { throw LocalLedgerError.invalidConfiguration(String(localized: "事件分页无效")) }
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        eventWindowTask?.cancel()
        let id = UUID(); eventWindowID = id
        let task = Task { @MainActor [self] in
            try validateLocalRead(context)
            let reader = try await repository.makeTransactionWindow(start: Self.allHistoryEventRange.start,
                end: Self.allHistoryEventRange.end, tag: tag, filter: .init(tags: [tag]),
                expectedRevisionID: context.revisionID, limits: .init(maxRows: 100))
            do {
                var window = try await reader.nextWindow()
                if index > 0 {
                    for _ in 0..<index {
                        try validateLocalRead(context)
                        guard !window.isComplete else { throw LocalLedgerError.operationFailed(String(localized: "事件分页已变化，请返回第一页")) }
                        window = try await reader.nextWindow()
                    }
                }
                await reader.invalidate()
                return window
            } catch {
                await reader.invalidate()
                throw error
            }
        }
        eventWindowTask = task
        defer { if eventWindowID == id { eventWindowTask = nil; eventWindowID = nil } }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try validateLocalRead(context)
        guard eventWindowID == id else { throw CancellationError() }
        let current = try await repository.workspace.currentRevision()
        try validateLocalRead(context)
        guard eventWindowID == id else { throw CancellationError() }
        guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return result
    }

    /// Complete report aggregates are caller-owned and independent of the
    /// paginated transaction list. Never hydrate an all-history report array.
    /// The aggregate itself is all-history, so an event is never under-counted.
    func localEventTagReport(_ tag: String) async throws -> LocalEventTagReportScan.Result {
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        let accounts = ledger?.accounts ?? []
        let labels = TransactionCategoryPresentation.accountLabels(accounts)
        eventReportTask?.cancel()
        let id = UUID(); eventReportID = id
        let task = Task { @MainActor [self] in
            try validateLocalRead(context)
            return try await repository.eventTagReport(tag: tag, start: Self.allHistoryEventRange.start,
                end: Self.allHistoryEventRange.end, accountLabels: labels, expectedRevisionID: context.revisionID)
        }
        eventReportTask = task
        defer { if eventReportID == id { eventReportTask = nil; eventReportID = nil } }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try validateLocalRead(context)
        guard eventReportID == id, ledger?.accounts ?? [] == accounts else { throw CancellationError() }
        let current = try await repository.workspace.currentRevision()
        try validateLocalRead(context)
        guard eventReportID == id, ledger?.accounts ?? [] == accounts else { throw CancellationError() }
        guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return result
    }

    /// All-history bounded summaries shared by the event list and analysis card.
    /// A second visible consumer joins, rather than superseding, the scan.
    func loadLocalEventTagSummaries(force: Bool = false) async {
        guard isLocal, !Task.isCancelled else { return }
        do {
            var context = try localReadContext()
            context.windowScoped = false
            guard let repository = localRepository else { throw CancellationError() }
            if localEventTagSummaries != nil, eventTagSummaryRevision == context.revisionID, !force {
                let current = try await repository.workspace.currentRevision()
                try validateLocalRead(context)
                guard current?.id == context.revisionID else {
                    localEventTagSummaries = nil
                    localEventTagSummaryError = String(localized: "账本已变化，请刷新后重试。")
                    return
                }
                return
            }
            if let running = eventTagSummaryTask, eventTagSummaryReading == context.revisionID, !force {
                await running.value
                return
            }
            eventTagSummaryTask?.cancel()
            let id = UUID(); eventTagSummaryID = id
            eventTagSummaryReading = context.revisionID
            isLocalEventTagSummaryLoading = true; localEventTagSummaryError = nil
            // The session-owned task publishes and cleans up even if every view
            // waiter disappears. Only context invalidation/force cancels shared work.
            let task = Task { @MainActor [self, context] in
                defer {
                    if eventTagSummaryID == id {
                        isLocalEventTagSummaryLoading = false
                        eventTagSummaryTask = nil; eventTagSummaryID = nil
                    }
                }
                do {
                    try validateLocalRead(context)
                    let result = try await repository.eventTagSummaries(start: Self.allHistoryEventRange.start,
                        end: Self.allHistoryEventRange.end, expectedRevisionID: context.revisionID)
                    try validateLocalRead(context)
                    guard eventTagSummaryID == id else { return }
                    let current = try await repository.workspace.currentRevision()
                    try validateLocalRead(context)
                    guard eventTagSummaryID == id else { return }
                    guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                    eventTagSummaryRevision = context.revisionID
                    localEventTagSummaries = result
                    localEventTagSummaryError = nil
                } catch {
                    if eventTagSummaryID == id {
                        localEventTagSummaries = nil
                        if !(error is CancellationError) { localEventTagSummaryError = error.localizedDescription }
                    }
                }
            }
            eventTagSummaryTask = task
            await task.value
        } catch { /* Unreadable contexts publish no financial state. */ }
    }

    /// Account windows and the complete chart have independent tasks. Neither
    /// may publish into legacy arrays or infer missing/deleted history from a page.
    func localAccountWindow(account: String, currency: String,
                            continuation: LocalAccountContinuation? = nil,
                            limit: Int = 100, order: LedgerAccountPageOrder = .asc) async throws -> LocalAccountWindow {
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        let sequence: AccountReadSequence
        if let continuation {
            guard let existing = accountReadSequence, existing.id == continuation.sequenceID,
                  existing.account == account, existing.currency == currency, existing.order == order else { throw CancellationError() }
            try validateLocalRead(existing.context)
            sequence = existing
        } else {
            sequence = AccountReadSequence(id: UUID(), context: context, account: account, currency: currency, order: order)
            accountReadSequence = sequence
        }
        accountPageTask?.cancel()
        let id = UUID(); accountPageRequestID = id
        let task = Task { @MainActor [self] in
            try validateLocalRead(sequence.context)
            return try await repository.accountPage(account: account, currency: currency,
                start: context.range.start, end: context.range.queryEndExclusive,
                cursor: continuation?.cursor, limit: limit, order: order, expectedRevisionID: context.revisionID)
        }
        accountPageTask = task
        defer { if accountPageRequestID == id { accountPageTask = nil; accountPageRequestID = nil } }
        let page = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try validateLocalRead(sequence.context)
        guard accountPageRequestID == id, accountReadSequence?.id == sequence.id else { throw CancellationError() }
        var header = page.detail
        // This small immutable header is carried by one opaque continuation.
        header = LedgerAccountDetail(account: header.account, label: header.label, alias: header.alias,
            group: header.group, active: header.active, currency: header.currency, currentBalance: header.currentBalance,
            rows: [], start: header.start, end: header.end, openingBalance: header.openingBalance,
            closingBalance: header.closingBalance, periodChange: header.periodChange)
        let consumed = try LocalTransactionScan.add(continuation?.consumed ?? 0, page.detail.rows.count)
        guard consumed <= page.rowCount, (page.nextCursor != nil) == (consumed < page.rowCount) else {
            throw LocalLedgerError.operationFailed(String(localized: "账户分页总数不一致"))
        }
        if let continuation {
            guard page.revision == continuation.revision, page.rowCount == continuation.count,
                  header == continuation.header, let first = page.detail.rows.first,
                  (order == .asc ? continuation.lastDate <= first.date : continuation.lastDate >= first.date) else { throw LocalLedgerError.operationFailed(String(localized: "账户分页上下文已变化")) }
            let (balance, overflow) = order == .asc
                ? continuation.lastBalance.addingReportingOverflow(first.change)
                : continuation.lastBalance.subtractingReportingOverflow(continuation.lastChange)
            guard !overflow, balance == first.balance else { throw LocalLedgerError.operationFailed(String(localized: "账户分页余额不连续")) }
        }
        let current = try await repository.workspace.currentRevision()
        try validateLocalRead(sequence.context)
        guard accountPageRequestID == id, accountReadSequence?.id == sequence.id else { throw CancellationError() }
        guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        let next: LocalAccountContinuation?
        if let cursor = page.nextCursor, let last = page.detail.rows.last {
            next = LocalAccountContinuation(sequenceID: sequence.id, revision: page.revision, cursor: cursor,
                header: header, count: page.rowCount, consumed: consumed, lastBalance: last.balance, lastChange: last.change, lastDate: last.date)
        } else { next = nil }
        if continuation == nil, order == .desc,
           let key = accountPresentationKey(account: account, currency: currency) {
            if accountDetailCache[key] == nil, accountDetailCache.count >= 8 { accountDetailCache.removeAll() }
            accountDetailCache[key] = page.detail
        }
        return LocalAccountWindow(page: page, continuation: next)
    }

    func localAccountTrend(account: String, currency: String, forceRefresh: Bool = false) async throws -> LocalAccountTrendScan.Result {
        let context = try localReadContext()
        if !forceRefresh, let cached = cachedLocalAccountTrend(account: account, currency: currency) { return cached }
        guard let repository = localRepository else { throw CancellationError() }
        accountTrendTask?.cancel()
        let id = UUID(); accountTrendRequestID = id
        let task = Task { @MainActor [self] in
            try validateLocalRead(context)
            return try await repository.accountTrend(account: account, currency: currency,
                range: context.range, expectedRevisionID: context.revisionID)
        }
        accountTrendTask = task
        defer { if accountTrendRequestID == id { accountTrendTask = nil; accountTrendRequestID = nil } }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try validateLocalRead(context)
        guard accountTrendRequestID == id else { throw CancellationError() }
        let current = try await repository.workspace.currentRevision()
        try validateLocalRead(context)
        guard accountTrendRequestID == id else { throw CancellationError() }
        guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        if let key = accountPresentationKey(account: account, currency: currency) {
            if accountTrendCache[key] == nil, accountTrendCache.count >= 8 { accountTrendCache.removeAll() }
            accountTrendCache[key] = result
        }
        return result
    }

    /// Range-complete inbox facts with one bounded row window. Continuations
    /// bind filter, account choices, native model and the session read context.
    func localPendingWindow(filter: LedgerPendingFilter = .all,
                            continuation: LocalPendingContinuation? = nil) async throws -> LocalPendingWindow {
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        let accounts = ledger?.accounts ?? []
        let sequence: PendingReadSequence
        if let continuation {
            guard let existing = pendingReadSequence, existing.id == continuation.sequenceID,
                  existing.filter == filter, existing.accounts == accounts else { throw CancellationError() }
            try validateLocalRead(existing.context)
            sequence = existing
        } else {
            sequence = PendingReadSequence(id: UUID(), context: context, filter: filter, accounts: accounts)
            pendingReadSequence = sequence
        }
        pendingWindowTask?.cancel()
        let id = UUID(); pendingWindowID = id
        let task = Task { @MainActor [self] in
            try validateLocalRead(sequence.context)
            return try await repository.pendingWindow(start: context.range.start, end: context.range.queryEndExclusive,
                filter: filter, offset: continuation?.offset ?? 0, declaredAccounts: accounts.map(\.account),
                nativeRevision: continuation?.revision, expectedRevisionID: context.revisionID)
        }
        pendingWindowTask = task
        defer { if pendingWindowID == id { pendingWindowTask = nil; pendingWindowID = nil } }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try validateLocalRead(sequence.context)
        guard pendingWindowID == id, pendingReadSequence?.id == sequence.id,
              ledger?.accounts ?? [] == accounts else { throw CancellationError() }
        let current = try await repository.workspace.currentRevision()
        try validateLocalRead(sequence.context)
        guard pendingWindowID == id, pendingReadSequence?.id == sequence.id,
              ledger?.accounts ?? [] == accounts else { throw CancellationError() }
        guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return LocalPendingWindow(result: result, continuation: result.nextOffset.map {
            LocalPendingContinuation(sequenceID: sequence.id, revision: result.revision, offset: $0)
        })
    }

    /// Caller owns one bounded result; this never seeds legacy global arrays or
    /// reconciles deletion from a partial window. Continuations are opaque and
    /// bind account labels, filters, scope, query, native model and read context.
    func localGlobalSearchWindow(query: String, scope: LedgerGlobalSearchScope,
                                 filters: LedgerGlobalSearchFilters,
                                 continuation: LocalSearchContinuation? = nil,
                                 limits: LocalGlobalSearchScan.Limits = .init()) async throws -> LocalSearchWindow {
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        let accounts = ledger?.accounts ?? []
        let sequence: LocalSearchSequence
        if let continuation {
            guard let existing = localSearchSequence, existing.id == continuation.sequenceID,
                  existing.query == query, existing.scope == scope, existing.filters == filters,
                  existing.accounts == accounts else { throw CancellationError() }
            try validateLocalRead(existing.context)
            sequence = existing
        } else {
            sequence = LocalSearchSequence(id: UUID(), context: context, query: query,
                scope: scope, filters: filters, accounts: accounts)
            localSearchSequence = sequence
        }
        globalSearchTask?.cancel()
        let id = UUID()
        globalSearchRequestID = id
        let task = Task { @MainActor [self] in
            try validateLocalRead(sequence.context)
            return try await repository.globalSearchWindow(query: query, accounts: accounts,
                scope: scope, filters: filters, after: continuation?.anchor,
                nativeRevision: continuation?.nativeRevision, expectedRevisionID: context.revisionID, limits: limits)
        }
        globalSearchTask = task
        defer {
            if globalSearchRequestID == id { globalSearchTask = nil; globalSearchRequestID = nil }
        }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try validateLocalRead(sequence.context)
        guard globalSearchRequestID == id, localSearchSequence?.id == sequence.id,
              ledger?.accounts ?? [] == accounts else { throw CancellationError() }
        let current = try await repository.workspace.currentRevision()
        try validateLocalRead(sequence.context)
        guard globalSearchRequestID == id, localSearchSequence?.id == sequence.id,
              ledger?.accounts ?? [] == accounts else { throw CancellationError() }
        guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return LocalSearchWindow(result: result, continuation: result.continuation.map {
            LocalSearchContinuation(sequenceID: sequence.id, nativeRevision: result.revision, anchor: $0)
        })
    }

    /// Caller-owned complete facts. Every new selection request supersedes the
    /// previous one; the UI must also compare its captured selection before use.
    func localTransactionSelectionFacts(filter: LedgerTransactionFilter,
                                        selectedIDs: Set<String>) async throws -> LocalTransactionSelectionScan.Result {
        try await localTransactionSelectionFacts(filter: filter, request: .ids(selectedIDs))
    }

    func localTransactionSelectionFacts(filter: LedgerTransactionFilter,
                                        selection: LocalTransactionSelection) async throws -> LocalTransactionSelectionScan.Result {
        try await localTransactionSelectionFacts(filter: filter, request: .selection(selection))
    }

    private enum LocalSelectionRequest: Sendable {
        case ids(Set<String>)
        case selection(LocalTransactionSelection)
    }

    private func localTransactionSelectionFacts(filter: LedgerTransactionFilter,
        request: LocalSelectionRequest) async throws -> LocalTransactionSelectionScan.Result {
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        transactionSelectionTask?.cancel()
        let id = UUID()
        transactionSelectionID = id
        let blocked = Set(transactionMutations.values.filter { $0.phase.blocksFurtherWrites }.map { $0.original.id })
        let task = Task { @MainActor [self] in
            try validateLocalRead(context)
            let result: LocalTransactionSelectionScan.Result
            switch request {
            case .ids(let selectedIDs):
                result = try await repository.selectionFacts(start: context.range.start,
                    end: context.range.queryEndExclusive, filter: filter, selectedIDs: selectedIDs,
                    blockedIDs: blocked, expectedRevisionID: context.revisionID)
            case .selection(let selection):
                result = try await repository.selectionFacts(start: context.range.start,
                    end: context.range.queryEndExclusive, filter: filter, selection: selection,
                    blockedIDs: blocked, expectedRevisionID: context.revisionID)
            }
            try validateLocalRead(context)
            guard transactionSelectionID == id else { throw CancellationError() }
            return result
        }
        transactionSelectionTask = task
        defer {
            if transactionSelectionID == id { transactionSelectionTask = nil; transactionSelectionID = nil }
        }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try validateLocalRead(context)
        guard transactionSelectionID == id else { throw CancellationError() }
        let current = try await repository.workspace.currentRevision()
        try validateLocalRead(context)
        guard transactionSelectionID == id else { throw CancellationError() }
        guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
        return result
    }

    func discardLocalEventReportExport(_ export: LocalEventReportExport? = nil) {
        if let export, eventExport !== export { export.discard(); return }
        eventExportID = nil
        eventExportTask?.cancel(); eventExportTask = nil
        eventExport?.discard(); eventExport = nil
    }

    func prepareLocalEventReportExport(_ tag: String) async throws -> LocalEventReportExport {
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        let accounts = ledger?.accounts ?? []
        let labels = TransactionCategoryPresentation.accountLabels(accounts)
        discardLocalEventReportExport()
        let id = UUID(); eventExportID = id
        let task = Task { @MainActor [self] in
            try await LocalEventReportExport.prepare(repository: repository, tag: tag,
                start: Self.allHistoryEventRange.start, end: Self.allHistoryEventRange.end,
                expectedRevisionID: context.revisionID, accountLabels: labels,
                parentDirectory: FileManager.default.temporaryDirectory.resolvingSymlinksInPath(),
                adopt: { self.eventExport = $0 }) {
                    try self.validateLocalRead(context)
                    guard self.eventExportID == id, self.ledger?.accounts ?? [] == accounts else { throw CancellationError() }
                }
        }
        eventExportTask = task
        do {
            let export = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            do {
                try validateLocalRead(context)
                guard eventExportID == id, ledger?.accounts ?? [] == accounts else { throw CancellationError() }
                let current = try await repository.workspace.currentRevision()
                try validateLocalRead(context)
                guard eventExportID == id, ledger?.accounts ?? [] == accounts else { throw CancellationError() }
                guard current?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
            } catch { export.discard(); throw error }
            eventExport = export
            eventExportTask = nil
            return export
        } catch {
            if eventExportID == id { discardLocalEventReportExport() }
            throw error
        }
    }

    /// Retain at most one export, revoking its file synchronously whenever the
    /// session's read context is invalidated. The caller must also discard on
    /// share-sheet dismissal; retaining an old URL never keeps its file alive.
    func discardLocalTransactionShare(_ export: LocalTransactionShareExport? = nil) {
        if let export, transactionShareExport !== export {
            export.discard()
            return
        }
        transactionShareID = nil
        transactionShareTask?.cancel()
        transactionShareTask = nil
        transactionShareExport?.discard()
        transactionShareExport = nil
    }

    func prepareLocalTransactionShare(filter: LedgerTransactionFilter,
                                      selectedIDs: Set<String>?) async throws -> LocalTransactionShareExport {
        try await prepareLocalTransactionShare(filter: filter, request: .ids(selectedIDs))
    }

    func prepareLocalTransactionShare(filter: LedgerTransactionFilter,
                                      selection: LocalTransactionSelection) async throws -> LocalTransactionShareExport {
        try await prepareLocalTransactionShare(filter: filter, request: .selection(selection))
    }

    private enum LocalShareRequest: Sendable {
        case ids(Set<String>?)
        case selection(LocalTransactionSelection)
    }

    private func prepareLocalTransactionShare(filter: LedgerTransactionFilter,
        request: LocalShareRequest) async throws -> LocalTransactionShareExport {
        let context = try localReadContext()
        guard let repository = localRepository else { throw CancellationError() }
        // Serial ownership: a new explicit share revokes the previous file/task.
        discardLocalTransactionShare()
        let id = UUID()
        transactionShareID = id
        let currency = ledger?.valuationCurrency ?? "CNY"
        let labels = TransactionCategoryPresentation.accountLabels(ledger?.accounts ?? [])
        let task = Task { @MainActor [self] in
            let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            let validate: @MainActor () throws -> Void = {
                try self.validateLocalRead(context)
                guard self.transactionShareID == id else { throw CancellationError() }
            }
            switch request {
            case .ids(let selectedIDs):
                return try await LocalTransactionShareExport.prepare(repository: repository,
                    start: context.range.start, end: context.range.queryEndExclusive,
                    filter: filter, selectedIDs: selectedIDs, expectedRevisionID: context.revisionID,
                    currency: currency, accountLabels: labels, parentDirectory: directory,
                    adopt: { export in self.transactionShareExport = export }, validate: validate)
            case .selection(let selection):
                return try await LocalTransactionShareExport.prepare(repository: repository,
                    start: context.range.start, end: context.range.queryEndExclusive,
                    filter: filter, selection: selection, expectedRevisionID: context.revisionID,
                    currency: currency, accountLabels: labels, parentDirectory: directory,
                    adopt: { export in self.transactionShareExport = export }, validate: validate)
            }
        }
        transactionShareTask = task
        do {
            let export = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            do {
                try validateLocalRead(context)
                guard transactionShareID == id else { throw CancellationError() }
                let revision = try await repository.workspace.currentRevision()
                try validateLocalRead(context)
                guard transactionShareID == id else { throw CancellationError() }
                guard revision?.id == context.revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
            } catch { export.discard(); throw error }
            transactionShareExport = export
            transactionShareTask = nil
            return export
        } catch {
            if transactionShareID == id { discardLocalTransactionShare() }
            throw error
        }
    }

    /// An explicit user action hydrates exact sources from a pinned revision.
    /// A newer completed preparation supersedes prior authority. While hydration
    /// is busy, reject a second preparation without revoking the in-flight one.
    /// No partial batch is authorized.
    func prepareLocalTransactionAction(sources: [TransactionSource],
                                       kind: LocalTransactionActionKind,
                                       allowsBatch: Bool = false) async throws -> LocalTransactionAction {
        let context = try localReadContext()
        // Several edits or deletions are authorized only for the batch path,
        // which writes them as one revision (`performLocalTransactionBatch`).
        guard !sources.isEmpty,
              kind == .addTags || sources.count == 1
                || (allowsBatch && sources.count <= TransactionBatchPlan.maximumCount),
              Set(sources.map(Self.transactionMutationKey)).count == sources.count,
              sources.allSatisfy({ $0.hash?.isEmpty == false }) else {
            throw LedgerTransactionMutationError.sourceUnavailable
        }
        guard transactionDetailTask == nil else { throw LocalTransactionWindow.WindowError.busy }
        let id = UUID()
        localTransactionActionID = id
        do {
            var originals: [LedgerTransaction] = []
            for source in sources {
                try validateLocalRead(context)
                guard localTransactionActionID == id else { throw CancellationError() }
                guard transactionMutations[Self.transactionMutationKey(source)]?.phase.blocksFurtherWrites != true else {
                    throw LedgerTransactionMutationError.alreadyInProgress
                }
                let original = try await localTransactionDetail(source: source)
                try validateLocalRead(context)
                guard localTransactionActionID == id else { throw CancellationError() }
                originals.append(original)
            }
            return LocalTransactionAction(kind: kind, originals: originals, id: id, context: context)
        } catch {
            if localTransactionActionID == id { localTransactionActionID = nil }
            throw error
        }
    }

    func cancelLocalTransactionAction(_ action: LocalTransactionAction) {
        if localTransactionActionID == action.id { localTransactionActionID = nil }
    }

    func updateLocalTransaction(action: LocalTransactionAction, entry: LedgerTransactionEntry) async throws {
        // A batch action would otherwise write this entry over its first original only.
        guard action.originals.count == 1 else { throw LedgerTransactionMutationError.sourceUnavailable }
        try await performLocalTransactionAction(action, kind: .edit, mutation: .edit(entry))
    }

    func deleteLocalTransaction(action: LocalTransactionAction, reason: String) async throws {
        guard action.originals.count == 1 else { throw LedgerTransactionMutationError.sourceUnavailable }
        try await performLocalTransactionAction(action, kind: .delete, mutation: .delete, reason: reason)
    }

    /// The wide-screen table's 改分类 / 改收款方 / 去标签: hydrates the exact
    /// originals from the pinned revision, plans each edit on its editable
    /// entry (`TransactionBatchPlan`) and writes every change as one
    /// validated revision. Rows the edit does not apply to are left alone and
    /// reported in the returned plan; nothing is written when none apply.
    @discardableResult
    func applyTransactionBatchEdit(_ edit: TransactionBatchEdit,
                                   to sources: [TransactionSource]) async throws -> TransactionBatchPlan {
        guard isLocal else {
            throw LedgerAPIError.incompatibleServer(String(localized: "批量修改只支持本机账本"))
        }
        guard sources.count <= TransactionBatchPlan.maximumCount else { throw TransactionBatchPlan.BatchError.tooMany }
        let action = try await prepareLocalTransactionAction(sources: sources, kind: .edit, allowsBatch: true)
        let plan = TransactionBatchPlan.make(action.originals, edit: edit)
        guard !plan.changes.isEmpty else {
            cancelLocalTransactionAction(action)
            return plan
        }
        do {
            try await performLocalTransactionBatch(action, kind: .edit,
                items: plan.changes.map { LocalTransactionBatchItem.edit($0.original, $0.entry) })
        } catch {
            cancelLocalTransactionAction(action)
            throw error
        }
        return plan
    }

    /// Deletes several transactions as one validated revision, each commented
    /// out with the same reason, like a single deletion.
    func deleteTransactions(_ sources: [TransactionSource], reason: String) async throws {
        guard isLocal else {
            throw LedgerAPIError.incompatibleServer(String(localized: "批量删除只支持本机账本"))
        }
        guard sources.count <= TransactionBatchPlan.maximumCount else { throw TransactionBatchPlan.BatchError.tooMany }
        let action = try await prepareLocalTransactionAction(sources: sources, kind: .delete, allowsBatch: true)
        do {
            try await performLocalTransactionBatch(action, kind: .delete,
                items: action.originals.map { LocalTransactionBatchItem.delete($0) }, reason: reason)
        } catch {
            cancelLocalTransactionAction(action)
            throw error
        }
    }

    private enum LocalTransactionBatchItem {
        case edit(LedgerTransaction, LedgerTransactionEntry)
        case delete(LedgerTransaction)

        var original: LedgerTransaction {
            switch self {
            case let .edit(original, _): original
            case let .delete(original): original
            }
        }
    }

    /// `performLocalTransactionAction` for several originals: the same
    /// authority checks and optimistic overlays, published once, and one
    /// repository commit for the whole batch.
    private func performLocalTransactionBatch(_ action: LocalTransactionAction, kind: LocalTransactionActionKind,
                                              items: [LocalTransactionBatchItem], reason: String = "") async throws {
        func validate() throws {
            try validateLocalRead(action.context)
            guard localTransactionActionID == action.id, action.kind == kind else { throw CancellationError() }
        }
        try validate()
        let authorized = Set(action.originals.map { Self.transactionMutationKey($0.source) })
        let keys = items.map { Self.transactionMutationKey($0.original.source) }
        guard !items.isEmpty, Set(keys).count == keys.count, keys.allSatisfy({ authorized.contains($0) }) else {
            throw LedgerTransactionMutationError.sourceUnavailable
        }
        guard let repository = localRepository else { throw CancellationError() }
        let revision = try await repository.workspace.currentRevision()
        try validate()
        guard revision?.id == action.context.revisionID else {
            localTransactionActionID = nil
            throw LocalLedgerWorkspace.WorkspaceError.staleRevision
        }
        // Validate the entire batch before changing any optimistic overlay.
        guard !keys.contains(where: { transactionMutations[$0]?.phase.blocksFurtherWrites == true }) else {
            throw LedgerTransactionMutationError.alreadyInProgress
        }
        localTransactionActionID = nil // Consume BEFORE begin resets the window generation.
        let operationID = UUID()
        var pendingStates = transactionMutationStates
        var operations: [LocalLedgerRepository.TransactionBatchOperation] = []
        for item in items {
            let mutation: LedgerTransactionMutation
            switch item {
            case let .edit(original, entry):
                mutation = LedgerTransactionMutation(operationID: operationID, original: original,
                    projected: original.projecting(entry: entry), kind: .edit(entry), phase: .pending)
                operations.append(.update(original.source, entry))
            case let .delete(original):
                mutation = LedgerTransactionMutation(operationID: operationID, original: original,
                    projected: original, kind: .delete, phase: .pending)
                operations.append(.delete(original.source, reason: reason))
            }
            let key = Self.transactionMutationKey(item.original.source)
            try beginTransactionMutation(key: key, mutation: mutation, publishing: false)
            pendingStates[key] = .pending
        }
        resetLocalTransactionWindow()
        invalidateOverviewCategories()
        if pendingStates != transactionMutationStates { transactionMutationStates = pendingStates }
        let batch = operations
        do {
            let receipt: LocalLedgerRepository.TransactionCommitReceipt = try await performSensitiveRequest(validatesRequestGeneration: false) { _ in
                // Never use mutable presentedRevisionID as the authority for this action.
                try await repository.applyTransactionBatch(batch, expectedRevisionID: action.context.revisionID)
            }
            confirmTransactionMutations(keys: keys, operationID: operationID, receipt: receipt)
            scheduleTransactionReconciliation()
        } catch {
            failTransactionMutations(keys: keys, operationID: operationID, error: error)
            throw error
        }
    }

    func addLocalTransactionTags(action: LocalTransactionAction, tags: [String]) async throws {
        try await performLocalTransactionAction(action, kind: .addTags, mutation: .addTags(tags))
    }

    private func performLocalTransactionAction(_ action: LocalTransactionAction,
        kind: LocalTransactionActionKind, mutation: LedgerTransactionMutation.Kind, reason: String = "") async throws {
        func validate() throws {
            try validateLocalRead(action.context)
            guard localTransactionActionID == action.id, action.kind == kind else { throw CancellationError() }
        }
        try validate()
        guard let repository = localRepository else { throw CancellationError() }
        let revision = try await repository.workspace.currentRevision()
        try validate()
        guard revision?.id == action.context.revisionID else {
            localTransactionActionID = nil
            throw LocalLedgerWorkspace.WorkspaceError.staleRevision
        }
        let sources = action.originals.map(\.source)
        let keys = sources.map(Self.transactionMutationKey)
        // Validate the entire batch before changing any optimistic overlay.
        guard !keys.contains(where: { transactionMutations[$0]?.phase.blocksFurtherWrites == true }) else {
            throw LedgerTransactionMutationError.alreadyInProgress
        }
        localTransactionActionID = nil // Consume BEFORE begin resets the window generation.
        let operationID = UUID()
        var pendingStates = transactionMutationStates
        for original in action.originals {
            let projected: LedgerTransaction
            switch mutation {
            case .edit(let entry): projected = original.projecting(entry: entry)
            case .delete: projected = original
            case .addTags(let tags): projected = original.projecting(addingTags: tags)
            }
            let key = Self.transactionMutationKey(original.source)
            try beginTransactionMutation(key: key,
                mutation: LedgerTransactionMutation(operationID: operationID, original: original,
                    projected: projected, kind: mutation, phase: .pending),
                publishing: false)
            pendingStates[key] = .pending
        }
        // Invalidate and publish once for the whole batch. Doing it per row made a
        // 200-row tag operation rebuild the window and overview 200 times.
        if isLocal {
            resetLocalTransactionWindow()
            invalidateOverviewCategories()
        }
        if pendingStates != transactionMutationStates { transactionMutationStates = pendingStates }
        do {
            let receipt: LocalLedgerRepository.TransactionCommitReceipt = try await performSensitiveRequest(validatesRequestGeneration: false) { _ in
                // Never use mutable presentedRevisionID as the authority for this action.
                switch mutation {
                case .edit(let entry):
                    return try await repository.updateTransaction(source: sources[0], entry: entry,
                        expectedRevisionID: action.context.revisionID)
                case .delete:
                    return try await repository.deleteTransaction(source: sources[0], reason: reason,
                        expectedRevisionID: action.context.revisionID)
                case .addTags(let tags):
                    return try await repository.addTransactionTags(sources: sources, tags: tags,
                        expectedRevisionID: action.context.revisionID)
                }
            }
            confirmTransactionMutations(keys: keys, operationID: operationID, receipt: receipt)
            scheduleTransactionReconciliation()
        } catch {
            failTransactionMutations(keys: keys, operationID: operationID, error: error)
            throw error
        }
    }

    private func invalidateOverviewCategories() {
        overviewCategoriesGeneration &+= 1
        overviewCategoriesRevisionID = nil
        localOverviewCategories = nil
        localOverviewCategoriesError = nil
        isLocalOverviewCategoriesLoading = false
    }

    /// Never substitute bootstrap/global transaction arrays for a failed local
    /// aggregate: those arrays will eventually be independently bounded.
    func ensureLocalOverviewCategories() async {
        if phase == .ready, let aggregate = localOverviewCategories,
           overviewCategoriesRevisionID == localPresentation?.revisionID,
           localPresentation?.revisionID != nil,
           aggregate.start == selectedRange.start,
           aggregate.end == selectedRange.queryEndExclusive {
            return
        }
        await refreshLocalOverviewCategories()
    }

    func refreshLocalOverviewCategories() async {
        guard phase == .ready, let repository = localRepository,
              let presentation = localPresentation,
              presentation.ledgerID == repository.descriptor.id,
              let revisionID = presentation.revisionID else { return }
        let matches = overviewCategoriesRevisionID == revisionID
            && localOverviewCategories?.start == selectedRange.start
            && localOverviewCategories?.end == selectedRange.queryEndExclusive
        if !matches { invalidateOverviewCategories() }
        else {
            overviewCategoriesGeneration &+= 1
            localOverviewCategoriesError = nil
        }
        let token = overviewCategoriesGeneration, generation = requestGeneration
        let epoch = sessionEpoch, expectedLocation = location, range = selectedRange
        isLocalOverviewCategoriesLoading = true
        func isCurrent() -> Bool {
            token == overviewCategoriesGeneration && generation == requestGeneration
                && epoch == sessionEpoch && location == expectedLocation && phase == .ready
                && selectedRange == range && localPresentation?.revisionID == revisionID
        }
        defer { if isCurrent() { isLocalOverviewCategoriesLoading = false } }
        do {
            let result = try await repository.overviewCategories(start: range.start,
                end: range.queryEndExclusive, expectedRevisionID: revisionID,
                valuationCurrency: ledger?.valuationCurrency)
            // A writer may have published while the pinned engine read was suspended.
            let current = try await repository.workspace.currentRevision()
            guard isCurrent(), !Task.isCancelled else { return }
            guard current?.id == revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
            localOverviewCategories = result
            overviewCategoriesRevisionID = revisionID
        } catch {
            guard isCurrent(), !Task.isCancelled, !(error is CancellationError) else { return }
            if case LocalLedgerWorkspace.WorkspaceError.staleRevision = error {
                localOverviewCategories = nil
                overviewCategoriesRevisionID = nil
            }
            localOverviewCategoriesError = error.localizedDescription
        }
    }

    @discardableResult
    private func invalidateRequests(preservingOverviewCategories: Bool = false,
                                    keepingTransactionRows: Bool = false) -> Int {
        analysisCache.removeAll()
        analysisInFlight.removeAll()
        accountDetailCache.removeAll()
        accountTrendCache.removeAll()
        if keepingTransactionRows { cancelLocalTransactionReaders() } else { resetLocalTransactionWindow() }
        if preservingOverviewCategories {
            // A refresh replaces the current snapshot only after a successful read.
            // Supersede pending category reads without blanking the same-context UI.
            overviewCategoriesGeneration &+= 1
            localOverviewCategoriesError = nil
            isLocalOverviewCategoriesLoading = false
        } else {
            invalidateOverviewCategories()
        }
        requestGeneration &+= 1
        return requestGeneration
    }

    @discardableResult
    private func invalidateSession() -> Int {
        analysisDisplayCache.removeAll()
        lastWidgetPublish = nil
        // A lock flushes first; anything still waiting belongs to a session
        // that is ending.
        pendingWidgetPublishTask?.cancel()
        pendingWidgetPublishTask = nil
        pendingWidgetPublish = nil
        analysisPrefetchTask?.cancel()
        analysisPrefetchTask = nil
        localResumeTask?.cancel()
        localResumeTask = nil
        localResumeID = nil
        localSyncCoordinator?.setEligible(false)
        backgroundLocalSyncTask?.cancel()
        localSyncStatus = nil
        finishLocalAuthenticationForegroundWaiters(cancelled: true)
        globalTransactions = []
        globalTransactionsLoadedAt = nil
        localGlobalTransactionsRevision = nil
        sessionEpoch &+= 1
        return invalidateRequests()
    }

    private func clearAuthenticationCookies(for contextURL: URL) {
        clearCookies(named: [Self.sessionCookieName, Self.sensitiveCookieName], for: contextURL)
    }

    private func clearSensitiveCookie(for contextURL: URL) {
        clearCookies(named: [Self.sensitiveCookieName], for: contextURL)
    }

    private func clearCookies(named names: Set<String>, for contextURL: URL) {
        guard contextURL.scheme == "https" else { return }
        guard let host = contextURL.host else { return }
        for cookie in HTTPCookieStorage.shared.cookies ?? [] {
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if names.contains(cookie.name), host == domain || host.hasSuffix(".\(domain)") {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
    }

    private func isLocallyLocked(_ contextURL: URL) -> Bool {
        Set(defaults.stringArray(forKey: Self.locallyLockedOriginsKey) ?? []).contains(contextURL.absoluteString)
    }

    private func setLocallyLocked(_ locked: Bool, for contextURL: URL) {
        var origins = Set(defaults.stringArray(forKey: Self.locallyLockedOriginsKey) ?? [])
        if locked {
            origins.insert(contextURL.absoluteString)
        } else {
            origins.remove(contextURL.absoluteString)
        }
        defaults.set(origins.sorted(), forKey: Self.locallyLockedOriginsKey)
    }

    private func storedLockInterval(for contextURL: URL) -> LedgerLockInterval {
        let intervals = defaults.dictionary(forKey: Self.lockIntervalsKey) as? [String: Int]
        guard let rawValue = intervals?[contextURL.absoluteString],
              let interval = LedgerLockInterval(rawValue: rawValue) else {
            return .fiveMinutes
        }
        return interval
    }

    private func isTrustedNativePasskeyOrigin(_ contextURL: URL) -> Bool {
        nativePasskeyEnabled
            && contextURL.scheme?.lowercased() == "https"
            && contextURL.host?.lowercased() == Self.passkeyRelyingPartyID
            && contextURL.port == nil
    }

    private var nativePasskeyEnabled: Bool {
        Self.nativePasskeyEnabledForCurrentBuild
    }

    private func recordBackgroundDate(for contextURL: URL, now: Date? = nil) {
        var dates = defaults.dictionary(forKey: Self.backgroundDatesKey) as? [String: Double] ?? [:]
        guard dates[contextURL.absoluteString] == nil else { return }
        dates[contextURL.absoluteString] = (now ?? ledgerNow()).timeIntervalSince1970
        defaults.set(dates, forKey: Self.backgroundDatesKey)
    }

    private func clearBackgroundDate(for contextURL: URL) {
        var dates = defaults.dictionary(forKey: Self.backgroundDatesKey) as? [String: Double] ?? [:]
        dates.removeValue(forKey: contextURL.absoluteString)
        defaults.set(dates, forKey: Self.backgroundDatesKey)
    }

    private func shouldLockAfterBackground(for contextURL: URL, now: Date? = nil) -> Bool {
        if isLocal && !localPrivacyProtectionEnabled { return false }
        let dates = defaults.dictionary(forKey: Self.backgroundDatesKey) as? [String: Double]
        guard let timestamp = dates?[contextURL.absoluteString] else { return false }
        let elapsed = max(0, (now ?? ledgerNow()).timeIntervalSince1970 - timestamp)
        return elapsed >= TimeInterval(storedLockInterval(for: contextURL).rawValue)
    }

    private func lockLocally(for contextURL: URL) {
        guard self.contextURL == contextURL else { return }
        guard localPrivacyProtectionEnabled else { return }
        if case .locked = phase { return }
        // A local ledger still opening sits behind its startup cover and opens only
        // through authentication. A background date left by a process the system
        // ended would otherwise lock it here on a cold launch, trading that cover
        // for the unlock page and the startup read for a full reload.
        if isLocal, phase == .checking { return }
        flushPendingWidgetPublish()
        _ = invalidateSession()
        stopImportIndexTracking()
        setLocallyLocked(true, for: contextURL)
        clearTransactionMutations()
        amountsVisible = false
        isRangeLoading = false
        isValuationCurrencyLoading = false
        rangePickerPresented = false
        phase = .locked(authenticated: true)
    }

}

private extension LedgerTransactionMutation {
    func uniqueSatisfiedTransaction(in transactions: [LedgerTransaction]) -> LedgerTransaction? {
        let matches = transactions.filter { isSatisfied(by: $0) }
        return matches.count == 1 ? matches[0] : nil
    }

    private func isSatisfied(by transaction: LedgerTransaction) -> Bool {
        guard transaction.source.file == original.source.file else { return false }
        switch kind {
        case let .edit(entry):
            return transaction.represents(entry)
        case .addTags:
            return transaction.hasSameVisibleContent(as: projected)
        case .delete:
            return false
        }
    }
}

extension LedgerBootstrap {
    func replacingTransactions(with transactions: [LedgerTransaction]) -> LedgerBootstrap {
        LedgerBootstrap(
            start: start,
            end: end,
            summary: summary,
            comparisons: comparisons,
            accountBalances: accountBalances,
            netWorthHistory: netWorthHistory,
            netWorthTrend: netWorthTrend,
            monthlyExpenseTrend: monthlyExpenseTrend,
            monthlyExpenseForecast: monthlyExpenseForecast,
            monthEndNetWorth: monthEndNetWorth,
            netWorthWindows: netWorthWindows,
            creditCards: creditCards,
            transactions: transactions,
            reconciliationRows: reconciliationRows,
            accounts: accounts,
            commodities: commodities,
            prices: prices,
            valuationCurrency: valuationCurrency,
            incomeStatement: incomeStatement,
            accountStatuses: accountStatuses,
            sensitiveUnlocked: sensitiveUnlocked
        )
    }
}

extension LedgerTransaction {
    fileprivate func hasSameVisibleContent(as other: LedgerTransaction) -> Bool {
        date == other.date
            && payee == other.payee
            && narration == other.narration
            && metadata == other.metadata
            && tags == other.tags
            && postings == other.postings
            && editableEntry == other.editableEntry
    }

    func projecting(entry: LedgerTransactionEntry) -> LedgerTransaction {
        LedgerTransaction(
            date: entry.date,
            payee: entry.payee,
            narration: entry.narration,
            metadata: entry.metadata.isEmpty ? nil : entry.metadata,
            tags: entry.tags.isEmpty ? nil : entry.tags,
            postings: entry.postings.map { posting in
                LedgerPosting(
                    account: posting.account,
                    amount: Self.minorUnits(posting.amount) ?? 0,
                    currency: posting.currency.isEmpty ? nil : posting.currency
                )
            },
            editableEntry: entry,
            source: source
        )
    }

    func projecting(addingTags tags: [String]) -> LedgerTransaction {
        var mergedTags = self.tags ?? []
        for tag in tags where !mergedTags.contains(tag) {
            mergedTags.append(tag)
        }
        return LedgerTransaction(
            date: date,
            payee: payee,
            narration: narration,
            metadata: metadata,
            tags: mergedTags.isEmpty ? nil : mergedTags,
            postings: postings,
            editableEntry: editableEntry.map { entry in
                LedgerTransactionEntry(
                    date: entry.date,
                    flag: entry.flag,
                    payee: entry.payee,
                    narration: entry.narration,
                    metadata: entry.metadata,
                    tags: mergedTags,
                    links: entry.links,
                    postings: entry.postings
                )
            },
            source: source
        )
    }

    func represents(_ entry: LedgerTransactionEntry) -> Bool {
        if editableEntry == entry { return true }
        guard date == entry.date,
              payee == entry.payee,
              narration == entry.narration,
              metadata ?? [:] == entry.metadata,
              tags ?? [] == entry.tags,
              postings.count == entry.postings.count else { return false }

        return zip(postings, entry.postings).allSatisfy { posting, edited in
            posting.account == edited.account
                && posting.amount == Self.minorUnits(edited.amount)
                && (posting.currency ?? "CNY") == edited.currency
        }
    }

    static func minorUnits(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 128,
              trimmed.range(of: "^[+-]?\\d+(\\.\\d*)?$", options: .regularExpression) != nil,
              let decimal = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let number = NSDecimalNumber(decimal: decimal * 100)
        guard number != .notANumber else { return nil }
        return number.rounding(accordingToBehavior: NSDecimalNumberHandler(
            roundingMode: .plain,
            scale: 0,
            raiseOnExactness: false,
            raiseOnOverflow: false,
            raiseOnUnderflow: false,
            raiseOnDivideByZero: false
        )).intValue
    }
}

private extension LedgerTransactionFilter {
    var kindAgnostic: LedgerTransactionFilter {
        var filter = self
        filter.kind = .all
        return filter
    }
}

private extension LocalTransactionScan.Result {
    /// The counts and facets without the visible prefix, for keeping in memory.
    var withoutVisibleRows: Self {
        Self(revision: revision, fullRangeCount: fullRangeCount, matchedCount: matchedCount,
             visibleTransactions: [], visibleAccountedBytes: 0, stateAccountedBytes: stateAccountedBytes,
             availableAccounts: availableAccounts, availableTags: availableTags, days: days,
             kindCounts: kindCounts, categories: categories)
    }
}

// MARK: - Linked Beancount folder

extension LedgerSession {
    /// The open ledger's linked Beancount folder, if it has one.
    var localDiskFolderConfiguration: LocalDiskFolderConfiguration? {
        guard case let .local(id) = location else { return nil }
        return localLedgers.first(where: { $0.id == id })?.disk
    }

    /// The linked folder, resolved from its bookmark.
    func localDiskFolderURL() -> URL? {
        guard let disk = localDiskFolderConfiguration else { return nil }
        return try? DiskFolderLocation.configured(disk).resolve()
    }

    /// A ledger file (a transaction's `source.file`) inside the linked folder.
    func localDiskFileURL(for sourceFile: String) -> URL? {
        guard let folder = localDiskFolderURL(), let path = DiskFolderPaths.relativeSourcePath(sourceFile) else { return nil }
        return folder.appendingPathComponent(path)
    }

    /// Adds a Beancount folder on disk as a new ledger and opens it.
    func openDiskFolderLedger(_ url: URL) async {
        guard !isLocalOperationBusy, !isAuthenticationBusy, let localCatalog else { return }
        isLocalOperationBusy = true
        errorMessage = nil
        let epoch = sessionEpoch
        let expectedLocation = location
        defer { isLocalOperationBusy = false }
        do {
            try await authenticateLocalLedger(epoch: epoch, location: expectedLocation)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            let descriptor = try await localCatalog.openDiskFolder(url)
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            await refreshLocalLedgers()
            try requireCurrentLocalOperation(epoch: epoch, location: expectedLocation)
            try await activateLocalLedger(descriptor)
        } catch is CancellationError { } catch { errorMessage = error.localizedDescription }
    }

    /// Makes an empty folder the open ledger's source of truth and writes the
    /// ledger's files into it.
    func linkLocalDiskFolder(_ url: URL) async throws {
        guard phase == .ready, !isStorageSyncBusy, case let .local(id) = location, let localCatalog else {
            throw LocalLedgerError.operationFailed(String(localized: "请先解锁本地账本，等待当前同步结束。"))
        }
        isStorageSyncBusy = true
        defer { isStorageSyncBusy = false }
        let epoch = sessionEpoch
        let descriptor = try await localCatalog.linkDiskFolder(ledgerID: id, folder: url)
        guard epoch == sessionEpoch, location == .local(id) else { throw CancellationError() }
        repositories[.local(id)] = localCatalog.repository(for: descriptor)
        await refreshLocalLedgers()
        if let repository = localRepository {
            localSyncStatus = try await repository.synchronize()
        }
    }

    /// Stops using the linked folder; its files and the ledger both stay.
    func unlinkLocalDiskFolder() async throws {
        guard phase == .ready, !isStorageSyncBusy, case let .local(id) = location, let localCatalog else {
            throw LocalLedgerError.operationFailed(String(localized: "请先解锁本地账本，等待当前同步结束。"))
        }
        isStorageSyncBusy = true
        defer { isStorageSyncBusy = false }
        let epoch = sessionEpoch
        let descriptor = try await localCatalog.unlinkDiskFolder(ledgerID: id)
        guard epoch == sessionEpoch, location == .local(id) else { throw CancellationError() }
        repositories[.local(id)] = localCatalog.repository(for: descriptor)
        diskFolderNotice = nil
        localSyncStatus = nil
        await refreshLocalLedgers()
    }

    /// Starts watching the open ledger's linked folder, or stops when there
    /// is none. A watcher already running for the same link is poked, which
    /// catches up on whatever changed while the ledger was locked.
    func updateDiskFolderWatching() {
        let descriptor = currentLocalLedgerDescriptor
        guard let descriptor, let disk = descriptor.disk, phase == .ready else {
            if descriptor?.disk == nil { stopDiskFolderWatching() }
            return
        }
        let key = descriptor.id.uuidString + ":" + disk.id.uuidString
        if diskFolderWatcherKey == key, let diskFolderWatcher {
            diskFolderWatcher.poke()
            return
        }
        stopDiskFolderWatching()
        guard let folder = try? DiskFolderLocation.configured(disk).resolve() else {
            diskFolderNotice = LedgerDiskFolderNotice(kind: .unavailable,
                message: LedgerBackupError.folderUnavailable.localizedDescription, date: ledgerNow())
            return
        }
        let ledgerID = descriptor.id
        let watcher = DiskFolderWatcher(folder: folder, configurationID: disk.id) { [weak self] in
            Task { @MainActor [weak self] in await self?.reloadFromDiskFolder(ledgerID: ledgerID) }
        }
        diskFolderWatcher = watcher
        diskFolderWatcherKey = key
        diskFolderObserver = NotificationCenter.default.publisher(for: DiskFolderLocalStorage.didReconcileNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let id = notification.object as? UUID, id == ledgerID else { return }
                Task { @MainActor [weak self] in await self?.reloadFromDiskFolder(ledgerID: ledgerID) }
            }
        watcher.start()
        // The folder may have changed while the app was closed.
        Task { @MainActor [weak self] in await self?.reloadFromDiskFolder(ledgerID: ledgerID) }
    }

    private func stopDiskFolderWatching() {
        diskFolderWatcher?.stop()
        diskFolderWatcher = nil
        diskFolderWatcherKey = nil
        diskFolderObserver = nil
    }

    /// One pass between the linked folder and the ledger: external edits are
    /// validated and become the ledger, the app's writes reach the folder.
    /// The ledger on screen reloads only when its revision moved, so the
    /// app's own writes never reload it.
    func reloadFromDiskFolder(ledgerID: UUID) async {
        guard location == .local(ledgerID), phase == .ready, !applicationBackground,
              let repository = localRepository, let storage = repository.storage as? DiskFolderLocalStorage else {
            if location != .local(ledgerID) { stopDiskFolderWatching() }
            return
        }
        if diskFolderReloadRunning {
            diskFolderReloadAgain = true
            return
        }
        diskFolderReloadRunning = true
        defer { diskFolderReloadRunning = false }
        let epoch = sessionEpoch
        repeat {
            diskFolderReloadAgain = false
            var notice: LedgerDiskFolderNotice?
            do {
                let outcome = try await storage.reconcile()
                notice = LedgerDiskFolderNotice.make(imported: outcome.imported, conflicts: outcome.conflicts,
                    failure: outcome.failure, at: ledgerNow())
            } catch is CancellationError {
                return
            } catch {
                notice = LedgerDiskFolderNotice(kind: .unavailable, message: error.localizedDescription, date: ledgerNow())
            }
            guard epoch == sessionEpoch, location == .local(ledgerID) else { return }
            let status = try? await repository.storageStatus()
            guard epoch == sessionEpoch, location == .local(ledgerID) else { return }
            if let status { localSyncStatus = status }
            if let notice {
                diskFolderNotice = notice
            } else if status?.phase == .synced, diskFolderNotice?.needsAttention == true {
                // The editor fixed what was wrong.
                diskFolderNotice = nil
            }
            let current = try? await repository.workspace.currentRevision()?.id
            guard epoch == sessionEpoch, location == .local(ledgerID) else { return }
            if phase == .ready, Self.automaticSyncRequiresRefresh(currentRevisionID: current,
                                                                  presentedRevisionID: localPresentation?.revisionID) {
                await refresh()
            }
        } while diskFolderReloadAgain && epoch == sessionEpoch && location == .local(ledgerID)
    }

    func dismissDiskFolderNotice() { diskFolderNotice = nil }
}
