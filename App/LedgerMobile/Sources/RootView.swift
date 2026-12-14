import SwiftUI
import UIKit

struct RootView: View {
    @State private var showsLaunchAnimation = true
    /// The privacy cover, when it lifts, hands over to a settled launch
    /// cover (`LedgerLaunchView(settled:)`).
    @State private var liftsPrivacyCover = false
    /// The first-run introduction has been seen or skipped. It never shows
    /// to UI test fixtures, which expect the setup conversation directly.
    @AppStorage("LedgerIntroSeen") private var introSeen = false
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if DEBUG
    @State private var testingTagReport: String? = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--open-tag-report=") })?.replacingOccurrences(of: "--open-tag-report=", with: "")
    @State private var testingPendingInbox = false
    @State private var testingPaginationReady = false
    @State private var testingEventTags: Bool = ProcessInfo.processInfo.arguments.contains("--open-event-tags")
    @State private var testingTransactionDetail: Bool = ProcessInfo.processInfo.arguments.contains("--open-transaction-detail")
    @State private var testingCreateTransaction: Bool = ProcessInfo.processInfo.arguments.contains("--open-create-transaction")
    @State private var testingTransactionShare: Bool = ProcessInfo.processInfo.arguments.contains("--open-transaction-share")
    @State private var testingReconciliation: Bool = ProcessInfo.processInfo.arguments.contains("--open-reconciliation")
    @State private var testingSingleReconcile: Bool = ProcessInfo.processInfo.arguments.contains("--open-single-reconcile")
    @State private var testingAccountDetail: Bool = ProcessInfo.processInfo.arguments.contains("--open-account-detail")
    #endif

    var body: some View {
        ZStack {
            BalancedPalette.page.ignoresSafeArea()

            ZStack {
                // One `if` keeps the shell's identity across ready → locked → ready.
                // A locked local session that retains its presentation keeps the
                // shell mounted under the opaque lock surface, so unlocking shows it
                // at once instead of rebuilding every tab and re-reading each page.
                if session.phase == .ready || session.retainsLockedPresentation {
                    MainTabView()
                        .accessibilityHidden(session.phase != .ready)
                        .allowsHitTesting(session.phase == .ready)
                }
                switch session.phase {
                case .configuration:
                    // With no ledger on the device the assistant greets the
                    // user and sets one up; the library is for choosing
                    // among ledgers. Until the catalog has been read once
                    // neither shows, so the library does not flash first.
                    if !session.localLedgersLoaded {
                        BalancedPalette.page.ignoresSafeArea()
                            .task { await session.refreshLocalLedgers() }
                    } else if session.localLedgers.isEmpty {
                        if showsIntro {
                            LedgerIntroView {
                                withLedgerAnimation(.smooth(duration: 0.5)) { introSeen = true }
                            }
                            .transition(.ledgerIntroBlur)
                        } else {
                            LedgerSetupView()
                                .transition(.opacity)
                        }
                    } else {
                        LedgerLibraryView()
                    }
                case .checking:
                    // A search deep link can arrive before authentication finishes. Keep native
                    // search controllers unmounted until the ready shell has a stable lifetime.
                    // The local ledger's startup cover is layered below rather than living here,
                    // so it can animate away when the first authenticated frame arrives.
                    Group {
                        if !session.isLocal { ProgressView("正在连接账本") }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case let .locked(authenticated):
                    LoginView(authenticated: authenticated)
                        .background(BalancedPalette.page.ignoresSafeArea())
                case .ready:
                    EmptyView()
                }

            }
            .accessibilityHidden(showsLaunchAnimation || coverVisible)
            .allowsHitTesting(!showsLaunchAnimation && !coverVisible)

            // The cover gets its own animation scope so only its own presence
            // animates. Animating `session.phase` instead cross-fades the cover,
            // toolbar and populated list as one, which is why the local path had
            // animation disabled and cut into the ledger with no transition at all.
            ZStack {
                if coverVisible {
                    PrivacyCover()
                        .transition(coverTransition)
                }
                // Mount the privacy shield before launch fades, avoiding a flash
                // of the ledger chooser or protected content during loading.
                if showsLaunchAnimation {
                    LedgerLaunchView(contentReady: session.phase != .checking && !coverVisible,
                                     coverPending: coverVisible,
                                     expectsGreeting: launchLandsOnGreeting) {
                        showsLaunchAnimation = false
                    }
                } else if liftsPrivacyCover, !coverVisible {
                    // The privacy cover hands over in the frame it goes to a
                    // settled launch cover showing the same brand, which
                    // lands 豆豆 on 账本助手's greeting the way a cold launch
                    // does, or leaves as the cover did.
                    LedgerLaunchView(settled: true,
                                     contentReady: session.phase != .checking,
                                     expectsGreeting: session.primaryDestinationID == LedgerDestination.agent.rawValue) {
                        liftsPrivacyCover = false
                    }
                }
            }
            .zIndex(1)
            .animation(
                showsLaunchAnimation || liftsPrivacyCover || reduceMotion
                    ? nil : .easeOut(duration: LedgerLaunchTiming.exitDuration),
                value: coverVisible
            )
            .onChange(of: coverVisible) { _, visible in
                // Armed while the cover is up, so the lift is in place in the
                // very frame the cover leaves.
                if visible, !showsLaunchAnimation, !reduceMotion { liftsPrivacyCover = true }
            }

            // Saved-change confirmation over the whole shell. No `zIndex`:
            // the banner must stay below the privacy cover and the launch
            // view, which sit on the animation scope above.
            LedgerSaveToastOverlay()
        }
        // Balanced has no accent colour (docs/design/ios-balanced/README.md):
        // every native control that doesn't set its own explicit tint — a
        // system alert, a default-styled toolbar button, a List disclosure
        // chevron — falls back to this root tint. `BalancedPalette.ink` is
        // the retired terminal-design accent; leaving it here is what put a
        // stray blue glyph at the bottom-left edge of d09/d10 screenshots
        // (the DEBUG-only testing buttons in the `#if targetEnvironment(simulator)`
        // overlay below pick up whatever tint is active and have no
        // foregroundStyle override of their own).
        .tint(BalancedPalette.ink)
        // Remote startup cross-fades its connecting surface into the shell. The
        // local path is excluded here because it presents one authenticated frame;
        // its cover lifts on the scope above instead.
        .animation(session.isLocal || reduceMotion ? nil : LedgerMotion.segment, value: session.phase)
        .onChange(of: session.phase) { _, phase in
            // Unmounting the shell used to take its sheets, alerts and pickers with
            // it. A retained shell must drop them itself, or they would stay above
            // the lock surface (not every sheet carries the privacy cover).
            guard case .locked = phase, session.retainsLockedPresentation else { return }
            LedgerPresentedControllers.dismissAll()
        }
        .onAppear {
            if let tab = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--tab=") })?.replacingOccurrences(of: "--tab=", with: "") {
                session.primaryDestinationID = tab
            }
        }
        .sheet(isPresented: Binding(
            get: { session.canPresentWidgetDay },
            set: { presented in
                if !presented, session.phase == .ready { session.dismissWidgetDay() }
            }
        )) {
            if let day = session.pendingWidgetExpenseDay {
                NavigationStack {
                    WidgetDayTransactionsView(day: day)
                }
                .id(day)
                .ledgerPrivacyProtectedSheet()
            }
        }
        #if DEBUG
        #if targetEnvironment(simulator)
        // The testing buttons live in the bottom-left corner, which is exactly
        // where a presented sheet's rounded corner is: at 20pt gutter the
        // sheet does not cover x=0, so a label that draws wider than its own
        // hit box leaks a sliver of blue glyph through the corner gap in
        // d09/d10 screenshots. Two things were wrong — the overlay is applied
        // *outside* the `.tint(BalancedPalette.ink)` above, so its default
        // button style still drew in the system accent; and the label had no
        // frame, so it drew outside its own hit box. Give each button a real
        // 44×44 hit target with a clear label and its own ink tint.
        .overlay(alignment: .bottomLeading) {
            if ProcessInfo.processInfo.arguments.contains("--local-ui-testing"),
               ProcessInfo.processInfo.arguments.contains("--pagination-ui-testing"), session.phase != .ready {
                Button {
                    Task {
                        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Pagination-" + UUID().uuidString)
                        do {
                            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                            defer { try? FileManager.default.removeItem(at: directory) }
                            var text = "2000-01-01 open Assets:Bank:International:DailySpendingAccount CNY\n2000-01-01 open Expenses:Food CNY\n\n"
                            for index in 1...292 {
                                text += "\(LedgerDateRange.today()) * \"Pagination \(index)\" \"Synthetic\"\n  Expenses:Food 1 CNY\n  Assets:Bank:International:DailySpendingAccount -1 CNY\n\n"
                            }
                            try text.write(to: directory.appendingPathComponent("main.bean"), atomically: true, encoding: .utf8)
                            await session.importLocalLedger(from: directory, name: "Pagination fixture", entrypoint: "main.bean")
                            testingPaginationReady = session.phase == .ready
                        } catch { session.errorMessage = error.localizedDescription }
                    }
                } label: {
                    Text("测试分页账本").foregroundStyle(.clear)
                        .frame(width: 44, height: 44, alignment: .leading)
                }
                .accessibilityIdentifier("test-import-pagination-ledger")
                .tint(BalancedPalette.ink)
            }
            if testingPaginationReady {
                Text("Fixture ready").font(.system(size: 1)).foregroundStyle(.clear).accessibilityIdentifier("pagination-fixture-ready")
            }
            if ProcessInfo.processInfo.arguments.contains("--local-ui-testing"),
               ProcessInfo.processInfo.arguments.contains("--pending-ui-testing"), session.phase == .ready {
                Button { testingPendingInbox = true } label: {
                    Text("测试待整理入口").foregroundStyle(.clear)
                        .frame(width: 44, height: 44, alignment: .leading)
                }
                .accessibilityIdentifier("test-open-pending-inbox")
                .tint(BalancedPalette.ink)
            }
        }
        .sheet(isPresented: $testingPendingInbox) {
            PendingInboxView().ledgerPrivacyProtectedSheet()
        }
        #endif
        .sheet(isPresented: $testingEventTags) {
            EventTagListView()
                .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: Binding(
            get: { testingTagReport != nil },
            set: { if !$0 { testingTagReport = nil } }
        )) {
            if let tag = testingTagReport {
                NavigationStack {
                    EventTagReportView(tag: tag)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("关闭") { testingTagReport = nil }
                            }
                        }
                }
                .ledgerPrivacyProtectedSheet()
            }
        }
        .sheet(isPresented: $testingTransactionDetail) {
            if let tx = session.visibleTransactions.first ?? session.ledger?.transactions.first {
                NavigationStack {
                    TransactionDetailView(transaction: tx)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("关闭") { testingTransactionDetail = false }
                            }
                        }
                }
                .ledgerPrivacyProtectedSheet()
            }
        }
        .sheet(isPresented: $testingCreateTransaction) {
            TransactionEditorView(
                accounts: session.ledger?.accounts ?? [],
                commodities: session.ledger?.commodities ?? []
            ) { entry in
                try await session.addLocalTransaction(entry)
            }
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $testingTransactionShare) {
            if let tx = session.visibleTransactions.first ?? session.ledger?.transactions.first {
                TransactionShareSheet(
                    transactions: [tx],
                    currency: tx.postings.first?.currency ?? session.ledger?.valuationCurrency ?? "CNY",
                    accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
                )
                .ledgerPrivacyProtectedSheet()
            }
        }
        .sheet(isPresented: $testingReconciliation) {
            NavigationStack {
                ReconciliationView()
            }
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $testingSingleReconcile) {
            SingleAccountReconciliationSheet(
                account: "Assets:Bank:Daily",
                label: String(localized: "日常账户"),
                currency: "CNY"
            )
        }
        .sheet(isPresented: $testingAccountDetail) {
            NavigationStack {
                AccountDetailView(account: "Assets:Bank:Daily", currency: "CNY")
            }
            .ledgerPrivacyProtectedSheet()
        }
        #endif
    }

    /// True while the local ledger loads behind the startup cover. This is the
    /// cover's first-frame case, so it is the one that plays the entrance reveal.
    private var isStartupCover: Bool {
        session.isLocal && session.phase == .checking
    }

    private var showsIntro: Bool {
        !introSeen && LedgerMotion.allowsAmbientMotion
    }

    /// The cover is on screen for the local ledger's load and whenever the
    /// session shields its content. It sits above the phase switch so that its
    /// exit animates on its own terms; animating the phase instead drags the
    /// cover, toolbar and populated list through one cross-fade, which is why
    /// the local path had animation switched off and cut in with nothing at all.
    /// The first page after the cover has 豆豆's greeting: the welcome
    /// before any ledger, or a local ledger opening on 账本助手, which the
    /// tab view picks from 启动时打开 only once it appears, after the cover
    /// has to decide how to leave.
    private var launchLandsOnGreeting: Bool {
        if session.phase == .configuration { return true }
        guard session.agentIsTab else { return false }
        if session.primaryDestinationID == LedgerDestination.agent.rawValue { return true }
        return LedgerLaunchPage.stored().destination(tabs: session.compactTabDestinations) == .agent
    }

    private var coverVisible: Bool {
        isStartupCover || session.presentsPrivacyCover(sceneIsActive: scenePhase == .active)
    }

    /// The cover snaps in — it is either the app's first frame or a shield that
    /// must not fade over the content it is hiding — and lifts with a short fade
    /// and a slight swell, so the ledger appears to rise out from behind it.
    private var coverTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .asymmetric(
            insertion: .identity,
            removal: .opacity.combined(with: .scale(scale: LedgerMotion.Cover.exitScale))
        )
    }
}

/// Privacy surface shown until authenticated content is ready.
struct PrivacyCover: View {
    var body: some View {
        ZStack {
            BalancedPalette.page.ignoresSafeArea()
            LedgerLaunchBrand()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("敏感数据已隐藏")
        .accessibilityIdentifier("ledger-privacy-cover")
    }
}

struct ServerConfigurationView: View {
    @EnvironmentObject private var session: LedgerSession
    @FocusState private var serverFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 16) {
                        LedgerBrandMark(size: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("你的个人账本").font(.title2.weight(.semibold))
                            Text("连接服务器，随时查看与整理收支。").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 12)
                }
                Section {
                    TextField("https://ledger.example.com", text: $session.serverInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .submitLabel(.continue)
                        .focused($serverFocused)
                        .onSubmit { Task { await session.saveServer() } }
                } header: {
                    Text("服务器地址")
                } footer: {
                    Text("输入 Ledger 服务器的 HTTPS 地址。验证连接后即可登录。")
                }
                if let error = session.errorMessage {
                    Section { StatusBanner(message: error, onDismiss: session.dismissError) }
                }
                Section {
                    Button("验证并继续") {
                        serverFocused = false
                        Task { await session.saveServer() }
                    }
                    .disabled(session.serverInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("欢迎使用 BeanPilot")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
        }
    }
}

/// `.empty` — the locked state shows no ledger content at all, not even the
/// ledger name's account figures. A 1px-stroke lock glyph, a title, one
/// sentence, then the unlock actions as a `.btn` stack (primary first).
private struct LoginView: View {
    @EnvironmentObject private var session: LedgerSession
    @FocusState private var passwordFocused: Bool
    @State private var showingPasswordField = false
    let authenticated: Bool

    private var ledgerTitle: String {
        session.isLocal ? session.localLedgerName : (session.serverURL?.host ?? "Ledger")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Spacer()
                VStack(spacing: 0) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(BalancedPalette.meta)
                        .padding(.bottom, 20)
                    Text(ledgerTitle)
                        .balancedFont(size: 19, weight: .medium)
                        .foregroundStyle(BalancedPalette.ink)
                        .padding(.bottom, 6)
                    Text(authenticated ? "验证身份后即可继续查看。账本内容在此之前不会出现在屏幕上。" : "使用账本密码或已启用的解锁方式登录。")
                        .balancedFont(size: 13.5)
                        .foregroundStyle(BalancedPalette.meta)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 260)
                }
                Spacer()

                if session.isAuthenticationBusy {
                    ProgressView("正在安全恢复账本")
                        .balancedFont(size: 13)
                        .foregroundStyle(BalancedPalette.meta)
                        .padding(.bottom, 12)
                }
                if let error = session.errorMessage {
                    StatusBanner(message: error, onDismiss: session.dismissError)
                        .padding(.bottom, 12)
                }

                VStack(spacing: 10) {
                    if session.canUseBiometricUnlock {
                        Button("使用 \(session.biometricTitle) 解锁") {
                            passwordFocused = false
                            Task { await session.unlockWithBiometrics() }
                        }
                        .buttonStyle(.balanced(.primary))
                        .disabled(session.isAuthenticationBusy)
                    }
                    if session.passkeyAvailable {
                        Button(authenticated ? "使用通行密钥解锁" : "使用通行密钥登录") {
                            passwordFocused = false
                            Task { await session.loginWithPasskey() }
                        }
                        .buttonStyle(.balanced(session.canUseBiometricUnlock ? .outline : .primary))
                        .disabled(session.isAuthenticationBusy)
                    }
                    if !session.isLocal {
                        if showingPasswordField || !(session.canUseBiometricUnlock || session.passkeyAvailable) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("账本密码").balancedFont(size: 12.5).foregroundStyle(BalancedPalette.meta)
                                SecureField("输入密码", text: $session.password)
                                    .balancedFont(size: 15)
                                    .textContentType(.password)
                                    .submitLabel(.go)
                                    .focused($passwordFocused)
                                    .onSubmit { Task { await session.login() } }
                                    .padding(.vertical, 10)
                                    .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
                            }
                            .padding(.bottom, 4)
                            Button(authenticated ? "使用密码解锁" : "登录") {
                                passwordFocused = false
                                Task { await session.login() }
                            }
                            .buttonStyle(.balanced(.outline))
                            .disabled(session.password.isEmpty || session.isAuthenticationBusy)
                        } else {
                            Button("使用密码") { showingPasswordField = true; passwordFocused = true }
                                .buttonStyle(.balanced(.quiet))
                                .disabled(session.isAuthenticationBusy)
                        }
                    }
                    Button("选择其他账本") { session.chooseLedger() }
                        .buttonStyle(.balanced(.quiet))
                        .disabled(session.isAuthenticationBusy)
                }
                .padding(.bottom, 18)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(authenticated ? "账本已锁定" : "登录 Ledger")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct MainTabView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var moreDestination: LedgerDestination?
    /// The app has chosen the page a cold launch lands on; a shell rebuilt
    /// after a lock or a size change keeps the page it had.
    @MainActor private static var launchHandled = false

    private var selection: Binding<LedgerDestination> {
        Binding(
            get: { LedgerDestination.stored(session.primaryDestinationID) },
            set: { session.primaryDestinationID = $0.rawValue }
        )
    }

    /// 账本助手 is the first tab where it can run (a local ledger); the tab
    /// bar is then the app's own icon bar.
    private var agentIsTab: Bool { session.agentIsTab }

    /// The configured tabs shown in the system bar of a remote ledger, where
    /// search keeps its floating button and isn't drawn twice.
    private var barDestinations: [LedgerDestination] {
        session.compactTabDestinations.filter { $0 != .search }
    }

    private var directDestinations: [LedgerDestination] {
        LedgerDestination.compactDirectDestinations(session.compactTabDestinations, agentIsTab: agentIsTab)
    }

    private var compactSelection: Binding<LedgerDestination> {
        Binding(
            get: {
                LedgerDestination.stored(session.primaryDestinationID)
                    .compactSelection(in: directDestinations)
            },
            set: { destination in
                let overflow = moreDestination.flatMap {
                    $0.isCompactOverflow(in: directDestinations) ? $0 : nil
                }
                session.primaryDestinationID = destination == .settings
                    ? (overflow ?? .settings).rawValue
                    : destination.rawValue
            }
        )
    }

    private var iconBar: LedgerIconTabBarModel {
        let selection = compactSelection
        return LedgerIconTabBarModel(
            destinations: LedgerDestination.iconBarDestinations(session.compactTabDestinations),
            selection: selection.wrappedValue,
            select: { selection.wrappedValue = $0 },
            perform: { [session] item in
                if let url = item.url {
                    session.openWidgetURL(url)
                } else if item == .newConversation {
                    // The row has selected 账本助手; its page shows the new one.
                    LedgerAgentSessions.shared.startNew()
                }
            })
    }

    private func quickEntryBinding(_ kind: LedgerQuickEntryRequest.Kind) -> Binding<LedgerQuickEntryRequest?> {
        Binding(
            get: { session.quickEntry?.kind == kind && !session.agentSheetOnScreen ? session.quickEntry : nil },
            set: {
                if $0 == nil, session.quickEntry?.kind == kind {
                    session.quickEntry = nil
                    // A route waiting for this sheet can present now.
                    Task { await session.applyPendingExternalRoute() }
                }
            }
        )
    }

    private var reportBinding: Binding<LedgerReportRequest?> {
        Binding(
            get: { session.agentSheetOnScreen || session.quickEntry != nil ? nil : session.reportRequest },
            set: {
                if $0 == nil {
                    session.reportRequest = nil
                    // A route waiting for this sheet can present now.
                    Task { await session.applyPendingExternalRoute() }
                }
            }
        )
    }

    /// Every request for the assistant (a shortcut, a notification, a link,
    /// a report's 问账本助手) selects its page: the first tab on a phone, its
    /// row in the iPad sidebar, its page in 更多 on a remote ledger.
    private func routeAgent() {
        guard session.agentPresented else { return }
        session.agentPresented = false
        session.primaryDestinationID = LedgerDestination.agent.rawValue
    }

    /// Where the assistant is a tab, a link to it (问助手 on a widget, a
    /// Control Center button, a notification) selects that tab the moment
    /// it arrives. The route itself waits for a ready ledger and an active
    /// scene, and a cold launch used to show 概览 until then and slide
    /// across; now the shell is on 账本助手 from its first frame and the
    /// route only hands over the question or the conversation.
    private func selectAgentForPendingRoute() {
        guard agentIsTab, session.pendingExternalRoute?.route.opensAgent == true,
              session.primaryDestinationID != LedgerDestination.agent.rawValue else { return }
        session.primaryDestinationID = LedgerDestination.agent.rawValue
    }

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                LedgerRegularShell(selection: selection)
            } else if agentIsTab {
                iconTabs
            } else {
                if #available(iOS 26.0, *) {
                    nativeTabs.tabBarMinimizeBehavior(.onScrollDown)
                } else {
                    compactTabs
                }
            }
        }
        .ledgerTimeRangeSheet()
        // 记一笔 from the 快捷入口 widget or the app icon menu.
        .sheet(item: quickEntryBinding(.record)) { request in
            TransactionEditorView(
                accounts: session.ledger?.accounts ?? [],
                commodities: session.ledger?.commodities ?? [],
                initialDate: request.date.flatMap(LedgerDateRange.parse)
            ) { entry in
                try await session.addLocalTransaction(entry)
            }
            .ledgerPrivacyProtectedSheet()
        }
        // 周报 / 月报 from a report notification or a ledger://report link.
        .sheet(item: reportBinding) { request in
            NavigationStack {
                LedgerReportView(initialTarget: request.target, onClose: { session.reportRequest = nil })
            }
            .ledgerPrivacyProtectedSheet()
        }
        .onChange(of: session.primaryDestinationID, initial: true) { _, _ in
            LedgerCrashLog.shared.updateContext(ledgerMode: session.isLocal ? "本机" : "远程",
                                                page: session.primaryDestinationID)
        }
        .onChange(of: session.agentPresented, initial: true) { _, _ in routeAgent() }
        // AI native: a cold launch lands on 账本助手 from its first frame, the
        // way a chat app opens on its chat, unless 启动时打开 says 账本.
        // Synchronous, so the launch cover lifts onto the chosen page rather
        // than onto 概览 switching to it.
        .onAppear { chooseLaunchPage() }
        .onChange(of: session.isLocal) { _, local in
            // A link that arrived before the ledger was known.
            selectAgentForPendingRoute()
            LedgerCrashLog.shared.updateContext(ledgerMode: local ? "本机" : "远程",
                                                page: session.primaryDestinationID)
        }
        .onChange(of: session.pendingExternalRoute?.id, initial: true) { _, _ in selectAgentForPendingRoute() }
        .task(id: session.pendingExternalRoute?.id) { await session.applyPendingExternalRoute() }
        // A notification tap that resumed the app waits for an active scene
        // before its route presents anything.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await session.applyPendingExternalRoute() } }
        }
        // The shell now outlives a lock, so a route that arrived while locked is
        // applied on unlock rather than on the next mount.
        .onChange(of: session.phase) { _, phase in
            if phase == .ready { Task { await session.applyPendingExternalRoute() } }
        }
        .onChange(of: session.isRangeLoading) { _, loading in
            if !loading { Task { await session.applyPendingExternalRoute() } }
        }
        .onChange(of: session.compactTabDestinations) { _, destinations in
            if let moreDestination, destinations.contains(moreDestination) {
                self.moreDestination = nil
            }
        }
    }

    private func chooseLaunchPage() {
        guard !Self.launchHandled else { return }
        Self.launchHandled = true
        // A launch from a link to the assistant lands on it, whatever
        // 启动时打开 says. The link itself reaches `onOpenURL` only after
        // this first frame; the scene's connection options said so before.
        #if os(iOS)
        let launchOpensAgent = LedgerQuickActionCenter.shared.launchOpensAgent
        #else
        let launchOpensAgent = false
        #endif
        if launchOpensAgent || session.pendingExternalRoute?.route.opensAgent == true {
            if agentIsTab { session.primaryDestinationID = LedgerDestination.agent.rawValue }
            return
        }
        // Not when the launch came with somewhere else to go (a widget, a
        // notification, a quick entry), nor for a UI test fixture.
        guard agentIsTab, session.pendingExternalRoute == nil, session.quickEntry == nil,
              session.reportRequest == nil, !LedgerAgentLaunch.isFixture else { return }
        let page = LedgerLaunchPage.stored().destination(tabs: session.compactTabDestinations)
        session.primaryDestinationID = page.rawValue
    }

    /// A local ledger on a phone: 账本助手 first, the chosen tabs, 更多, under
    /// one icon bar over every page (`LedgerIconTabs`), which stays on the
    /// pages they push, as the system bar did.
    private var iconTabs: some View {
        LedgerIconTabs(model: iconBar) { destination in
            switch destination {
            case .settings:
                NavigationStack { MoreView(overflowDestination: $moreDestination) }
            default:
                NavigationStack { LedgerDestinationView(destination: destination, isRoot: true) }
            }
        }
    }

    /// A remote ledger, where the assistant can't run: the system tab bar
    /// with search's floating button.
    @available(iOS 26.0, *)
    private var nativeTabs: some View {
        TabView(selection: compactSelection) {
            ForEach(barDestinations) { destination in
                Tab(destination.barTitle, systemImage: destination.systemImage, value: destination) {
                    NavigationStack { LedgerDestinationView(destination: destination, isRoot: true) }
                }
            }
            Tab("更多", systemImage: "ellipsis", value: LedgerDestination.settings) {
                NavigationStack { MoreView(overflowDestination: $moreDestination) }
            }
            Tab("搜索", systemImage: "magnifyingglass", value: LedgerDestination.search, role: Self.searchTabRole) {
                NavigationStack { SearchTabRoot() }
            }
        }
    }

    /// iOS 26 detaches a search-role tab by itself. Built with the iOS 27 SDK it stays
    /// inside the bar, and only the prominent role sets a tab apart.
    @available(iOS 26.0, *)
    private static var searchTabRole: TabRole {
        if #available(iOS 27.0, *) { .prominent } else { .search }
    }

    private var compactTabs: some View {
        TabView(selection: compactSelection) {
            ForEach(barDestinations) { destination in
                NavigationStack {
                    LedgerDestinationView(destination: destination, isRoot: true)
                }
                .tabItem { Label(destination.barTitle, systemImage: destination.systemImage) }
                .tag(destination)
            }
            NavigationStack { MoreView(overflowDestination: $moreDestination) }
                .tabItem { Label("更多", systemImage: "ellipsis") }
                .tag(LedgerDestination.settings)
            NavigationStack { GlobalSearchPage() }
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(LedgerDestination.search)
        }
    }
}

/// Root of search's floating button, where 账本助手 can't take it. A prominent tab no
/// longer hands its field to the tab bar, so on iOS 27 search keeps the field in its
/// own navigation bar.
@available(iOS 26.0, *)
private struct SearchTabRoot: View {
    var body: some View {
        if #available(iOS 27.0, *) { GlobalSearchPage() } else { GlobalSearchTabPage() }
    }
}

struct LedgerDestinationView: View {
    let destination: LedgerDestination
    var isRoot = false

    var body: some View {
        switch destination {
        case .overview: OverviewView(isRoot: isRoot)
        case .incomeExpense: LedgerAnalysisView(kind: .incomeExpense, isRoot: isRoot)
        case .investments: LedgerAnalysisView(kind: .investments, isRoot: isRoot)
        case .query: BQLQueryView(isRoot: isRoot)
        case .agent: LedgerAgentView(isRoot: isRoot)
        case .imports: ImportHistoryView(isRoot: isRoot)
        case .transactions: TransactionsView(isRoot: isRoot)
        case .accounts: AccountsView(isRoot: isRoot)
        case .settings: SettingsView(isRoot: isRoot)
        case .search: GlobalSearchPage()
        }
    }
}

private struct LedgerRegularShell: View {
    @Binding var selection: LedgerDestination
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    /// The sidebar row the selection pill is on. The sidebar moves it to the
    /// selected row; held here, outside the split view that `.id(selection)`
    /// rebuilds, it is still on the page just left when a new sidebar
    /// appears, however the page changed (a sidebar row, a row's 搜索, a
    /// widget link or a notification).
    @State private var pill: LedgerDestination?

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            LedgerSidebar(selection: selection, pill: $pill) { selection = $0 }
            .accessibilityIdentifier("ledger-sidebar")
            .navigationTitle("BeanPilot")
            .modifier(LedgerSidebarChrome())
            .navigationBarTitleDisplayMode(.inline)
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            NavigationStack {
                LedgerDestinationView(destination: selection, isRoot: true)
            }
        }
        .navigationSplitViewStyle(.balanced)
        // SplitView also owns a UIKit navigation container for view-based pushes.
        // Recreate that container while retaining visibility in this shell's state.
        .id(selection)
    }
}

struct RootView_Previews: PreviewProvider {
    static var previews: some View {
        RootView()
            .environmentObject(LedgerSession(defaults: UserDefaults(suiteName: "preview-config")!))
    }
}

/// Dismisses everything the app presented (sheets, alerts, pickers) in every
/// window, without animation, so nothing stays above the lock surface.
@MainActor
enum LedgerPresentedControllers {
    static func dismissAll() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                guard let root = window.rootViewController, root.presentedViewController != nil else { continue }
                root.dismiss(animated: false)
            }
        }
    }
}
