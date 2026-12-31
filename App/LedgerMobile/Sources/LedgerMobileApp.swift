import SwiftUI

@main
struct LedgerMobileApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(LedgerBackgroundAppDelegate.self) private var backgroundDelegate
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var session: LedgerSession
    #if os(iOS)
    private let quickActions = LedgerQuickActionCenter.shared
    #endif
    @State private var didStartSession = false

    init() {
        // Before anything reads the environment: `--env KEY=VALUE` from an
        // e2e test launch (debug simulator builds only).
        UITestLaunchEnvironment.apply()
        // As early as possible: a crash during launch or the first ledger read
        // then still has the launch breadcrumb and the version in its report.
        LedgerCrashLog.shared.install()
        #if os(iOS)
        // Empty unless built with LEDGER_PERF_PROBE.
        LedgerMotionProbe.shared.start()
        // Chinese and emoji fallback faces, loaded before the first reply.
        LedgerFontWarmup.start()
        #endif
        // Hands the assistant its bash tool; the machine itself boots on the
        // first command.
        LedgerLinuxMachine.install()
        // The Pilot purchases: what the user owns, and renewals made
        // while the App was closed.
        LedgerAssistantStore.shared.start()
        // Drops the API keys of the removed smart classification and
        // 一句话记账 features, once.
        RemovedFeatureCredentials.purgeOnce()
        let session = LedgerSession.appSession()
        _session = StateObject(wrappedValue: session)
        #if os(iOS)
        LedgerSheetSession.current = session
        #endif
        LocalLedgerBackgroundSyncService.shared.configure { [weak session] in
            let synced = await session?.performBackgroundLocalSync() ?? false
            #if os(iOS)
            // Extends the reminders' two-week horizon without a visit.
            LedgerLocalReminders.shared.reschedule()
            #endif
            return synced
        }
        LedgerShortcutRecordingHost.shared.configure { [weak session] id, catalog in
            await session?.shortcutRecordCommitted(ledgerID: id, catalog: catalog)
        }
        LocalLedgerBackgroundSyncService.shared.startMonitoring { [weak session] reachable in
            session?.updateLocalSyncNetworkAvailability(reachable)
        }
        #if os(iOS)
        LedgerAgentNotifications.shared.open = { [weak session] conversation in
            // Only hand the tap to the route; the assistant's cover (and the
            // background conversation it reveals) waits for an active scene and
            // a ready ledger, where `applyPendingExternalRoute` presents it once.
            LedgerCrashLog.shared.record("Pilot 通知：打开")
            session?.openAgentFromNotification(conversation: conversation)
        }
        // 记账提醒 and 导入账单提醒 open their pages like a widget link.
        LedgerLocalReminders.shared.open = { [weak session] url in
            session?.openWidgetURL(url)
        }
        LedgerLocalReminders.shared.attach(session)
        LedgerRecurringReminderProvider.install()
        LedgerCashFlowReminderProvider.install()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .ledgerSoftTopEdge()
                // UI tests that capture the dark appearance: a simulator's
                // own appearance cannot be relied on from the test runner.
                .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("--ui-test-dark") ? .dark : nil)
                #if os(iOS)
                // 文字与界面大小 (设置 › 显示, ⌘+ ⌘- ⌘0).
                .ledgerTextSize()
                #endif
                .environmentObject(session)
                .task {
                    session.startLocalAutomaticSyncServices()
                    await session.updateActivity(
                        isActive: scenePhase == .active,
                        isBackground: scenePhase == .background
                    )
                    await session.start()
                    didStartSession = true
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    LedgerCrashLog.shared.record("scene \(phase)")
                    // System authentication briefly makes the scene inactive. Its task must
                    // survive that transition, and only a real background visit rearms it.
                    Task {
                        await session.updateActivity(
                            isActive: phase == .active,
                            isBackground: phase == .background
                        )
                        // The initial active callback runs alongside the startup task.
                        // `start()` owns cold-launch authentication; only later foreground
                        // transitions need a second automatic-unlock attempt.
                        if didStartSession {
                            await session.automaticallyUnlockIfNeeded()
                        }
                        if phase == .active {
                            // A key the keychain could not read while the
                            // phone was locked is readable now.
                            LedgerAgentSettings.shared.refreshKeyState()
                            // Files the share sheet sent to Pilot open it,
                            // through the same route as a link.
                            await session.receiveSharedAgentFilesIfAny()
                            // A notification tap that cold-started or resumed the
                            // app waited for an active scene before presenting the
                            // assistant; apply it now that the scene is active.
                            await session.applyPendingExternalRoute()
                            #if os(iOS)
                            LedgerLocalReminders.shared.reschedule()
                            #endif
                            await session.runAutomaticLedgerBackupIfDue()
                            await session.updateExchangeRatesIfDue()
                        }
                        #if os(iOS)
                        if phase == .background {
                            await session.flushBackgroundLocalSyncIfNeeded()
                        }
                        #endif
                    }
                }
                .onChange(of: session.phase) { _, phase in
                    // Unlocking finishes after the scene became active.
                    if phase == .ready, scenePhase == .active {
                        Task {
                            await session.runAutomaticLedgerBackupIfDue()
                            await session.updateExchangeRatesIfDue()
                        }
                    }
                    #if os(iOS)
                    // 智能跳过 can only read the ledger once it is unlocked.
                    if phase == .ready { LedgerLocalReminders.shared.reschedule() }
                    #endif
                }
                #if os(iOS)
                // A write, an import, a sync or another ledger.
                .onChange(of: session.presentedLocalRevisionID) { _, _ in
                    LedgerLocalReminders.shared.reschedule()
                }
                #endif
                .onOpenURL { url in
                    if url.isFileURL {
                        Task { await session.receiveSharedFile(url) }
                    } else {
                        session.openWidgetURL(url)
                    }
                }
                #if os(iOS)
                // A long press on the app icon: opened like a widget link, so
                // the same unlock-then-run path applies.
                .onReceive(quickActions.$pending) { url in
                    guard let url else { return }
                    quickActions.pending = nil
                    session.openWidgetURL(url)
                }
                .onReceive(quickActions.$pendingDemo) { entering in
                    guard let entering else { return }
                    quickActions.pendingDemo = nil
                    Task { await session.openDemoModeFromShortcut(entering: entering) }
                }
                .onChange(of: session.isDemoMode, initial: true) { _, inDemo in
                    quickActions.installShortcutItems(inDemo: inDemo)
                }
                // A Mac's window draws no title over the pages' own bars.
                .onAppear {
                    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                        LedgerMacTitlebar.shared.hideTitle(in: scene)
                    }
                }
                #endif
        }
        #if os(iOS)
        // 显示/隐藏边栏 (⌃⌘S), ⌘K, ⌘N, ⌘1…⌘9 and the rest in the menu bar
        // and on an iPad's keyboard.
        .commands {
            LedgerSidebarCommands()
            LedgerKeyboardCommands()
            LedgerTextSizeCommands()
        }
        #endif
    }
}
