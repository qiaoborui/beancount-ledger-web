import Foundation
#if canImport(os)
import os
#endif
#if os(iOS)
import UIKit
import Network
@preconcurrency import BackgroundTasks
import UserNotifications
#endif

/// OS scheduling only. The session owns authorization, synchronization and snapshots.
@MainActor
final class LocalLedgerBackgroundSyncService {
    static let shared = LocalLedgerBackgroundSyncService()
    nonisolated static let processingTaskIdentifier = "com.qiaoborui.ledger.mobile.local-sync"
    nonisolated static let appRefreshTaskIdentifier = "com.qiaoborui.ledger.mobile.refresh"
    nonisolated static var taskIdentifier: String { processingTaskIdentifier }

    private static let lastRunDateKey = "ledger.mobile.background-sync.last-run-date"
    private static let lastRunKindKey = "ledger.mobile.background-sync.last-run-kind"
    private static let lastRunSuccessKey = "ledger.mobile.background-sync.last-run-success"
    private static let runCountKey = "ledger.mobile.background-sync.run-count"
    #if canImport(os)
    private static let logger = Logger(subsystem: "app.beancount.ledger", category: "background-sync")
    #endif

    private var operation: (@MainActor @Sendable () async -> Bool)?
    /// nil until this process has looked at the ledger: requests an earlier
    /// process left with the system still stand.
    private(set) var schedulingEnabled: Bool?
    private var schedulingGeneration = UUID()
    #if os(iOS)
    private var monitor: NWPathMonitor?
    private var registered = false
    #endif

    enum BackgroundTaskKind: String, Sendable {
        case appRefresh = "后台刷新"
        case processing = "夜间维护"

        var title: String {
            switch self {
            case .appRefresh: String(localized: "后台刷新")
            case .processing: String(localized: "夜间维护")
            }
        }
    }

    struct ExecutionSummary: Equatable, Sendable {
        let date: Date
        let kind: String
        let success: Bool
        let runCount: Int
    }

    #if os(iOS)
    /// Off in 设置 › 通用 › 后台 App 刷新, or by Low Power Mode: the system then
    /// never wakes the app, so widgets wait for the next visit.
    var systemAllowsBackgroundRefresh: Bool { UIApplication.shared.backgroundRefreshStatus == .available }
    #endif

    /// The last run the system started on its own, not one from using the app.
    var lastExecutionSummary: ExecutionSummary? {
        let defaults = UserDefaults.standard
        let time = defaults.double(forKey: Self.lastRunDateKey)
        guard time > 0 else { return nil }
        // Earlier versions also recorded the sync on leaving the app here.
        guard let kind = defaults.string(forKey: Self.lastRunKindKey)
            .flatMap(BackgroundTaskKind.init(rawValue:))?.title else { return nil }
        let success = defaults.bool(forKey: Self.lastRunSuccessKey)
        let count = defaults.integer(forKey: Self.runCountKey)
        return ExecutionSummary(
            date: Date(timeIntervalSince1970: time),
            kind: kind,
            success: success,
            runCount: count
        )
    }

    func recordExecution(kind: BackgroundTaskKind, success: Bool) {
        let defaults = UserDefaults.standard
        defaults.set(Date().timeIntervalSince1970, forKey: Self.lastRunDateKey)
        defaults.set(kind.rawValue, forKey: Self.lastRunKindKey)
        defaults.set(success, forKey: Self.lastRunSuccessKey)
        let count = defaults.integer(forKey: Self.runCountKey) + 1
        defaults.set(count, forKey: Self.runCountKey)
    }

    func configure(operation: @escaping @MainActor @Sendable () async -> Bool) {
        self.operation = operation
    }

    func startMonitoring(networkChanged: @escaping @MainActor @Sendable (Bool) -> Void) {
        #if os(iOS)
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let reachable = path.status == .satisfied
            Task { @MainActor in networkChanged(reachable) }
        }
        monitor.start(queue: DispatchQueue(label: "ledger.local-sync.network"))
        self.monitor = monitor
        #endif
    }

    func register() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard !registered else { return }
        let registeredRefresh = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.appRefreshTaskIdentifier,
            using: .main
        ) { task in
            Task { @MainActor in Self.shared.execute(task, kind: .appRefresh) }
        }
        let registeredProcessing = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.processingTaskIdentifier,
            using: .main
        ) { task in
            Task { @MainActor in Self.shared.execute(task, kind: .processing) }
        }
        registered = registeredRefresh || registeredProcessing
        #endif
    }

    func setEnabled(_ enabled: Bool) {
        if schedulingEnabled != enabled { schedulingGeneration = UUID() }
        schedulingEnabled = enabled
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if enabled {
            schedule()
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.appRefreshTaskIdentifier)
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.processingTaskIdentifier)
        }
        #endif
    }

    func schedule() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard schedulingEnabled == true, registered else { return }
        let generation = schedulingGeneration
        BGTaskScheduler.shared.getPendingTaskRequests { requests in
            let refreshPending = requests.contains { $0.identifier == Self.appRefreshTaskIdentifier }
            let processingPending = requests.contains { $0.identifier == Self.processingTaskIdentifier }
            Task { @MainActor in
                guard self.schedulingEnabled == true, self.schedulingGeneration == generation else { return }

                // 1. Opportunistic daytime BGAppRefreshTask (typical iOS Background App Refresh)
                if !refreshPending {
                    let refreshRequest = BGAppRefreshTaskRequest(identifier: Self.appRefreshTaskIdentifier)
                    // Earliest opportunity: 15 minutes
                    refreshRequest.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
                    do {
                        try BGTaskScheduler.shared.submit(refreshRequest)
                    } catch {
                        #if canImport(os)
                        Self.logger.error("Failed to submit app refresh task: \(error.localizedDescription, privacy: .public)")
                        #endif
                    }
                }

                // 2. Idle / Charging BGProcessingTask (maintenance)
                if !processingPending {
                    let processingRequest = BGProcessingTaskRequest(identifier: Self.processingTaskIdentifier)
                    processingRequest.requiresNetworkConnectivity = true
                    processingRequest.requiresExternalPower = false
                    // Earliest opportunity: 60 minutes
                    processingRequest.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
                    do {
                        try BGTaskScheduler.shared.submit(processingRequest)
                    } catch {
                        #if canImport(os)
                        Self.logger.error("Failed to submit processing task: \(error.localizedDescription, privacy: .public)")
                        #endif
                    }
                }
            }
        }
        #endif
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    private func execute(_ task: BGTask, kind: BackgroundTaskKind) {
        // On a cold background launch, authorization is checked from persisted
        // configuration by operation, independently of the foreground UI phase.
        // Ask for the next run before this one works: nothing after a run that
        // crashes or is ended by the system would. Only an allowed ledger gets
        // a run, and the operation turns scheduling off if that has changed.
        if schedulingEnabled == nil { schedulingEnabled = true }
        schedule()
        guard let operation else { task.setTaskCompleted(success: false); return }
        let work = Task { @MainActor in await operation() }
        var finished = false
        func finish(success: Bool) {
            guard !finished else { return }
            finished = true
            task.expirationHandler = nil
            recordExecution(kind: kind, success: success)
            task.setTaskCompleted(success: success)
        }
        // Validation and Git may not stop at once, and the system ends an app
        // that has not answered soon after this, so answer without waiting.
        let expire: @MainActor @Sendable () -> Void = { finish(success: false) }
        // The system may call this off the main queue.
        task.expirationHandler = { @Sendable in
            work.cancel()
            Task { @MainActor in expire() }
        }
        Task { @MainActor in
            let success = await work.value
            finish(success: success && !work.isCancelled)
        }
    }
    #endif
}

#if os(iOS)
final class LedgerBackgroundAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        LocalLedgerBackgroundSyncService.shared.register()
        // Before launch ends, so a tap on a notification that started the app is delivered.
        LedgerNotificationDelegate.install()
        // The Go heap shares this process's jetsam budget with Python, the
        // canonical stream buffers and Swift, so cap it from the memory that is
        // actually available before the first ledger is registered.
        EmbeddedLocalLedgerEngine.configureNativeMemoryLimitFromSystem()
        return true
    }

    /// Drop idle ledger models while the current ledger keeps serving. Idle
    /// ledgers re-register from their immutable generation on next use.
    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        EmbeddedLocalLedgerEngine.handleMemoryPressure()
    }
}
#endif
