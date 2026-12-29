import SwiftUI

/// A page 设置 pushes.
private enum SettingsPage: Hashable {
    case reminders, files, prices, storage, backup, diagnostics, acknowledgements
}

struct SettingsView: View {
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var reminders = LedgerLocalReminders.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var compactTabConfigurationPresented = false
    /// 启动时打开; read once, written through `LedgerLaunchPage.store`.
    @State private var launchPage = LedgerLaunchPage.stored()
    @State private var overviewSectionsPresented = false
    /// Re-read on appear: the report settings screen saves to UserDefaults.
    @State private var editingCurrentLedger = false
    @State private var confirmingDeleteCurrent = false
    @State private var showingLockIntervalPicker = false
    @State private var showingLanguagePicker = false
    @State private var appLanguage = LedgerAppLanguage.current()
    @State private var languageChangePending = false
    @State private var replayingIntro = false
    @State private var opened: SettingsPage?
    var isRoot = true

    var body: some View {
        LedgerUIFormPage(sections: sections, host: { _ in AnyView(LedgerTextSizePicker().padding(.vertical, 8)) })
        .background(BalancedPalette.page.ignoresSafeArea())
        // The pages settings opens use the system bar without the page
        // chrome's column, so they keep the same centred column here.
        .navigationDestination(item: $opened) { page in
            self.page(page).ledgerReadableWidth(LedgerWideLayout.settingsContentWidth)
        }
        .ledgerToast(session.errorMessage, onDismiss: session.dismissError)
        .fullScreenCover(isPresented: $replayingIntro) {
            LedgerIntroView { replayingIntro = false }
        }
        .confirmationDialog("自动锁定", isPresented: $showingLockIntervalPicker, titleVisibility: .visible) {
            ForEach(LedgerLockInterval.allCases) { interval in
                Button(interval.title) { session.setLockInterval(interval) }
            }
        }
        .confirmationDialog("语言", isPresented: $showingLanguagePicker, titleVisibility: .visible) {
            ForEach(LedgerAppLanguage.allCases) { language in
                Button(language.title) {
                    guard language != appLanguage else { return }
                    language.apply()
                    appLanguage = language
                    languageChangePending = true
                }
            }
        }
        // On an iPad or a Mac: one centred column of grouped rows, the width
        // of a Mac settings window, rather than rows stretched to the edges.
        .ledgerNavigation(String(localized: "设置"), isRoot: isRoot,
                          readableWidth: LedgerWideLayout.settingsContentWidth)
        .sheet(isPresented: $overviewSectionsPresented) {
            OverviewSectionConfigurationView(initialEntries: session.overviewEntries) { entries in
                session.setOverviewEntries(entries)
            }
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $compactTabConfigurationPresented) {
            CompactTabConfigurationView(initialDestinations: session.compactTabDestinations,
                                        agentIsTab: session.agentIsTab) { destinations in
                session.setCompactTabDestinations(destinations)
            }
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $editingCurrentLedger) {
            if let current = session.currentLocalLedgerDescriptor {
                EditLedgerSheet(ledger: current)
            }
        }
        .confirmationDialog("确定删除当前账本“\(session.localLedgerName)”？", isPresented: $confirmingDeleteCurrent, titleVisibility: .visible) {
            Button("永久删除账本", role: .destructive) {
                if let current = session.currentLocalLedgerDescriptor {
                    Task {
                        try? await session.deleteLocalLedger(current)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作将永久删除该账本在此设备上的所有文件、交易与配置，且不可恢复。")
        }
    }

    private var biometricDetail: String {
        if session.biometricKind == .unavailable {
            return String(localized: "请先在系统设置中配置生物识别")
        }
        return session.hasBiometricUnlock
            ? String(localized: "使用生物识别快速解锁账本")
            : String(localized: "启用后可在这台设备上快速解锁")
    }

    private var widgetRefreshStatusTitle: String {
        if !session.hasBiometricUnlock { return String(localized: "等待\(session.biometricTitle)") }
        switch session.widgetRefreshStatus.phase {
        case .waitingForBiometrics:
            return String(localized: "等待启用")
        case .provisioning:
            return String(localized: "正在配置")
        case .ready:
            return String(localized: "已就绪")
        case .refreshing:
            return String(localized: "正在刷新")
        case .success:
            return String(localized: "运行正常")
        case .credentialUnavailable:
            return String(localized: "凭据缺失")
        case .authorizationRejected:
            return String(localized: "凭据已失效")
        case .serverOutdated:
            return String(localized: "服务端待更新")
        case .serverUnavailable:
            return String(localized: "服务端异常")
        case .invalidConfiguration:
            return String(localized: "配置异常")
        case .invalidResponse:
            return String(localized: "响应异常")
        case .networkUnavailable:
            return String(localized: "网络异常")
        case .storageUnavailable:
            return String(localized: "安全存储异常")
        }
    }

    private var widgetRefreshDetail: String {
        if !session.hasBiometricUnlock {
            return String(localized: "启用\(session.biometricTitle)后可更新小组件")
        }
        switch session.widgetRefreshStatus.phase {
        case .waitingForBiometrics:
            return String(localized: "启用设备生物识别后自动配置")
        case .provisioning:
            return String(localized: "正在启用后台刷新")
        case .ready:
            return String(localized: "已启用后台更新，点按立即刷新")
        case .refreshing:
            return String(localized: "正在从 Ledger Web 获取最新小组件快照")
        case .success:
            if let date = session.widgetRefreshStatus.lastSuccessAt {
                return String(localized: "上次成功：\(date.formatted(date: .abbreviated, time: .shortened))")
            }
            return String(localized: "最近一次后台刷新成功")
        case .credentialUnavailable:
            return String(localized: "后台刷新尚未启用，点按重试")
        case .authorizationRejected:
            return String(localized: "完成身份验证后点按轮换凭据")
        case .serverOutdated:
            return String(localized: "Ledger Web 需要部署小组件快照接口")
        case .serverUnavailable:
            if let status = session.widgetRefreshStatus.httpStatus {
                return String(localized: "服务端返回 HTTP \(status)；点按重试")
            }
            return String(localized: "服务端暂时无法处理小组件刷新")
        case .invalidConfiguration:
            return String(localized: "服务器地址需要使用有效的 HTTPS Origin")
        case .invalidResponse:
            return String(localized: "服务端返回了小组件无法识别的数据")
        case .networkUnavailable:
            return String(localized: "检查网络后点按重试")
        case .storageUnavailable:
            return String(localized: "App 与小组件无法访问共享 Keychain 或 App Group")
        }
    }

    private var widgetRefreshStatusColor: Color {
        switch session.widgetRefreshStatus.phase {
        case .ready, .success:
            BalancedPalette.income
        case .provisioning, .refreshing:
            BalancedPalette.ink
        case .waitingForBiometrics, .credentialUnavailable:
            BalancedPalette.secondary
        case .authorizationRejected, .serverOutdated, .serverUnavailable,
             .invalidConfiguration, .invalidResponse, .networkUnavailable, .storageUnavailable:
            BalancedPalette.expense
        }
    }
}

private struct CompactTabConfigurationView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var destinations: [LedgerDestination]

    /// Pilot is the bar's fixed first tab (a local ledger).
    let agentIsTab: Bool
    let onSave: ([LedgerDestination]) -> Void

    init(
        initialDestinations: [LedgerDestination],
        agentIsTab: Bool,
        onSave: @escaping ([LedgerDestination]) -> Void
    ) {
        _destinations = State(initialValue: LedgerDestination.normalizedCompactTabs(initialDestinations))
        self.agentIsTab = agentIsTab
        self.onSave = onSave
    }

    private var availableDestinations: [LedgerDestination] {
        LedgerDestination.compactTabCandidates.filter { !destinations.contains($0) }
    }

    var body: some View {
        NavigationStack {
            LedgerUIArrangePage(identifier: "compact-tab-list", arrangement: arrangement, actions: LedgerUIArrangeActions(
                order: { order in destinations = order.compactMap(LedgerDestination.init(rawValue:)) },
                remove: { id in if let destination = LedgerDestination(rawValue: id) { remove(destination) } },
                add: { id in if let destination = LedgerDestination(rawValue: id) { add(destination) } },
                reset: { destinations = LedgerDestination.defaultCompactTabs }))
            .navigationTitle("底部标签栏")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)

            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(destinations)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("compact-tab-save")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var arrangement: LedgerUIArrangement {
        LedgerUIArrangement(
            heading: String(localized: "已显示 \(destinations.count)/\(LedgerDestination.compactTabLimit)"),
            footnote: agentIsTab
                ? String(localized: "拖动右侧排序控件调整显示顺序。底栏最左边固定是 Pilot，最右边固定是“更多”。")
                : String(localized: "拖动右侧排序控件调整显示顺序，底栏固定保留“更多”和右侧的浮出按钮。"),
            shown: destinations.map { row($0, verb: "remove") }, hidden: availableDestinations.map { row($0, verb: "add") },
            takesMore: destinations.count < LedgerDestination.compactTabLimit, resetIdentifier: "compact-tab-reset")
    }

    private func row(_ destination: LedgerDestination, verb: String) -> LedgerUIArrangeRow {
        LedgerUIArrangeRow(id: destination.rawValue, symbol: destination.systemImage, title: destination.title,
                           identifier: "compact-tab-\(verb)-\(destination.rawValue)", spoken: String(localized: "移除\(destination.title)"))
    }

    private func add(_ destination: LedgerDestination) {
        guard destinations.count < LedgerDestination.compactTabLimit,
              !destinations.contains(destination),
              destination != .settings else { return }
        destinations.append(destination)
    }

    private func remove(_ destination: LedgerDestination) {
        guard destinations.count > 1 else { return }
        destinations.removeAll { $0 == destination }
    }
}

/// 自定义首页: which overview blocks show and in what order. Opened from the
/// overview's toolbar and from 设置 › 首页模块; one list per device.
struct OverviewSectionConfigurationView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: LedgerSession
    @State private var entries: [OverviewEntry]
    /// Saved native artifacts, newest first, by id: what can be pinned.
    @State private var artifacts: [LedgerAgentArtifactRecord] = []

    let onSave: ([OverviewEntry]) -> Void

    init(initialEntries: [OverviewEntry], onSave: @escaping ([OverviewEntry]) -> Void) {
        _entries = State(initialValue: OverviewEntry.normalized(initialEntries))
        self.onSave = onSave
    }

    private var hiddenEntries: [OverviewEntry] {
        let sections = OverviewSection.allCases.map(OverviewEntry.section)
        let pinnable = artifacts.map { OverviewEntry.artifact($0.id) }
        return (sections + pinnable).filter { !entries.contains($0) }
    }

    private var shownSections: Int { entries.filter { $0.section != nil }.count }

    var body: some View {
        NavigationStack {
            LedgerUIArrangePage(identifier: "overview-section-list", arrangement: arrangement, actions: LedgerUIArrangeActions(
                order: { order in entries = order.compactMap { id in entries.first { $0.rawValue == id } } },
                remove: { id in if entries.count > 1 { entries.removeAll { $0.rawValue == id } } },
                add: { id in
                    if let entry = hiddenEntries.first(where: { $0.rawValue == id }) { entries.append(entry) }
                },
                reset: { entries = OverviewEntry.defaultEntries }))
            .navigationTitle("自定义首页")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(entries)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("overview-section-save")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task { await loadArtifacts() }
    }

    private func loadArtifacts() async {
        guard let repository = session.localRepository else { return }
        let records = await repository.workspace.agentArtifacts().compactMap(LedgerAgentArtifactRecord.decode)
        artifacts = records.filter { record in
            record.latest.flatMap { LedgerAgentArtifactSpec(json: $0.spec) }.map { !$0.isHTML } ?? false
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    private func title(_ entry: OverviewEntry) -> String {
        switch entry {
        case let .section(section): section.title
        case let .artifact(id): artifacts.first { $0.id == id }?.title ?? String(localized: "已删除的产物")
        }
    }

    private func detail(_ entry: OverviewEntry) -> String {
        switch entry {
        case let .section(section): section.detail
        case let .artifact(id): artifacts.first { $0.id == id }?.summary ?? String(localized: "产物")
        }
    }

    private var arrangement: LedgerUIArrangement {
        LedgerUIArrangement(
            heading: String(localized: "已显示 \(shownSections)/\(OverviewSection.allCases.count)"),
            footnote: String(localized: "拖动右侧排序控件调整顺序。本期没有数据的模块会自动隐藏。让 Pilot 做的图表和产物也能放到首页，跟着时间范围更新。"),
            shown: entries.map { row($0, verb: "remove") }, hidden: hiddenEntries.map { row($0, verb: "add") },
            resetIdentifier: "overview-section-reset", least: 48)
    }

    private func row(_ entry: OverviewEntry, verb: String) -> LedgerUIArrangeRow {
        LedgerUIArrangeRow(id: entry.rawValue, symbol: entry.section?.systemImage ?? "rectangle.stack", title: title(entry), detail: detail(entry),
                           identifier: "overview-section-\(verb)-\(entry.rawValue)", spoken: String(localized: "隐藏\(title(entry))"))
    }
}

private extension SettingsView {
    /// The bar's tabs as the row lists them; Pilot is always first where it runs.
    var compactTabSummary: String {
        let tabs = (session.agentIsTab ? [LedgerDestination.agent] : []) + session.compactTabDestinations
        return tabs.map(\.barTitle).joined(separator: String(localized: "、"))
    }

    @ViewBuilder func page(_ page: SettingsPage) -> some View {
        switch page {
        case .reminders: LedgerRemindersSettingsView()
        case .files: LocalLedgerFilesView()
        case .prices: LedgerPricesView()
        case .storage: LocalLedgerStorageView()
        case .backup: LocalLedgerBackupView()
        case .diagnostics: LedgerCrashLogView()
        case .acknowledgements: AcknowledgementsView()
        }
    }

    // MARK: The page's sections

    var sections: [LedgerUIFormSection] {
        var sections: [LedgerUIFormSection] = []
        // First in 演示模式, so whoever shows the demo finds the way out.
        if session.isDemoMode { sections.append(demoSection) }
        sections += [navigationSection, languageSection]
        // 文字与界面大小: on a Mac and an iPad (LedgerTextSizeCenter).
        if LedgerTextSizeCenter.isOffered {
            sections.append(LedgerUIFormSection(id: "display", header: String(localized: "显示"), items: [.hosted(id: "text-size")]))
        }
        sections.append(privacySection)
        if session.isLocal {
            sections += [remindersSection, ledgerSection]
            if !session.isDemoMode {
                sections.append(ledgerActionsSection)
                if LedgerDemoMode.bundled != nil { sections.append(enterDemoSection) }
            }
        }
        return sections + [diagnosticsSection, aboutSection]
    }

    func open(_ page: SettingsPage) -> LedgerUIFormAction<Void> { LedgerUIFormAction { opened = page } }

    var demoSection: LedgerUIFormSection {
        LedgerUIFormSection(id: "demo", header: String(localized: "演示模式"), items: [.row(LedgerUIFormRow(
            id: "settings-exit-demo", icon: "rectangle.portrait.and.arrow.right", title: String(localized: "退出演示模式"),
            detail: String(localized: "验证身份后回到你的账本，演示中的改动全部丢弃"),
            enabled: !session.isLocalOperationBusy && !session.isAuthenticationBusy,
            tap: LedgerUIFormAction { Task { await session.exitDemoMode() } }))])
    }

    var enterDemoSection: LedgerUIFormSection {
        LedgerUIFormSection(
            id: "enter-demo", header: String(localized: "演示"),
            footer: String(localized: "给别人展示时用：只显示演示账本，看不到你的账本、同步和备份，小组件也不更新。退出需要验证身份，演示中的改动会全部丢弃。"),
            items: [.row(LedgerUIFormRow(
                id: "settings-enter-demo", icon: "theatermasks", title: String(localized: "演示模式"),
                detail: String(localized: "用虚构的账本和 AI 记录展示全部功能"),
                enabled: !session.isLocalOperationBusy && !session.isAuthenticationBusy,
                tap: LedgerUIFormAction { Task { await session.enterDemoMode() } }))])
    }

    var navigationSection: LedgerUIFormSection {
        var items: [LedgerUIFormItem] = []
        if session.agentIsTab {
            // 启动时打开: Pilot or 账本, as a menu on the row.
            let pages = LedgerLaunchPage.allCases
            items.append(.row(LedgerUIFormRow(
                id: "settings-launch-page", icon: "arrow.up.forward.app", title: String(localized: "启动时打开"), value: launchPage.title,
                end: .menu(pages.map(\.title), chosen: pages.firstIndex(of: launchPage) ?? 0),
                choose: LedgerUIFormAction { index in
                    launchPage = pages[index]
                    pages[index].store()
                })))
        }
        // A Mac window always has the sidebar, never the bottom tab bar.
        #if !targetEnvironment(macCatalyst)
        items.append(.row(LedgerUIFormRow(
            id: "settings-compact-tabs", icon: "dock.rectangle", title: String(localized: "底部标签栏"), value: compactTabSummary,
            end: .chevron, tap: LedgerUIFormAction { compactTabConfigurationPresented = true })))
        #endif
        items.append(.row(LedgerUIFormRow(
            id: "settings-overview-sections", icon: "square.grid.2x2", title: String(localized: "首页模块"),
            value: String(localized: "已显示 \(session.overviewSections.count)/\(OverviewSection.allCases.count)"),
            end: .chevron, tap: LedgerUIFormAction { overviewSectionsPresented = true })))
        return LedgerUIFormSection(id: "navigation", header: String(localized: "导航"), items: items)
    }

    var languageSection: LedgerUIFormSection {
        LedgerUIFormSection(
            id: "language", header: String(localized: "语言"),
            footer: languageChangePending ? String(localized: "完全退出并重新打开应用后生效。小组件和分享扩展跟随系统语言。") : nil,
            items: [.row(LedgerUIFormRow(id: "settings-app-language", icon: "globe", title: String(localized: "语言"), value: appLanguage.title,
                                         end: .chevron, tap: LedgerUIFormAction { showingLanguagePicker = true }))])
    }

    var privacySection: LedgerUIFormSection {
        var items: [LedgerUIFormItem] = []
        let enabled = !session.isBiometricSettingBusy && !session.isAuthenticationBusy
        if session.isLocal {
            let noFace = session.unlockKind == .unavailable
            items = [
                .row(LedgerUIFormRow(
                    id: "settings-local-authentication", icon: noFace ? "lock.shield" : "faceid",
                    // "设备密码" is Chinese, so it takes no space; "Face ID 保护" keeps one.
                    title: noFace ? String(localized: "设备密码保护") : String(localized: "\(session.biometricTitle) 保护"),
                    detail: String(localized: "打开账本时验证身份"), end: .toggle(session.localPrivacyProtectionEnabled), enabled: enabled,
                    set: LedgerUIFormAction { on in Task { await session.setLocalPrivacyProtectionEnabled(on) } })),
                .row(LedgerUIFormRow(
                    id: "settings-local-privacy-cover", icon: "eye.slash", title: String(localized: "隐私遮罩"),
                    detail: String(localized: "切换应用时遮住内容"), end: .toggle(session.localPrivacyCoverEnabled), enabled: enabled,
                    set: LedgerUIFormAction { session.setLocalPrivacyCoverEnabled($0) })),
                .row(LedgerUIFormRow(
                    id: "settings-shortcut-recording", icon: "bolt", title: String(localized: "快捷指令记账"),
                    detail: String(localized: "不打开 App 直接记入本账本，并标记为待核对"), end: .toggle(session.shortcutRecordingEnabled), enabled: enabled,
                    set: LedgerUIFormAction { on in Task { await session.setShortcutRecordingEnabled(on) } })),
            ]
        } else {
            items = [.row(LedgerUIFormRow(id: "settings-device-unlock", icon: "lock.shield", title: String(localized: "使用设备密码或生物识别解锁")))]
        }
        if session.localPrivacyProtectionEnabled {
            items += [
                .row(LedgerUIFormRow(id: "settings-lock-interval", icon: "lock", title: String(localized: "自动锁定"), value: session.lockInterval.title,
                                     end: .chevron, tap: LedgerUIFormAction { showingLockIntervalPicker = true })),
                .row(LedgerUIFormRow(id: "settings-lock-now", icon: "lock.fill", title: String(localized: "立即锁定"),
                                     tap: LedgerUIFormAction { Task { await session.lock() } })),
            ]
        }
        return LedgerUIFormSection(
            id: "privacy", header: String(localized: "隐私与安全"),
            footer: session.isLocal
                ? String(localized: "身份验证控制打开账本时的验证；隐私遮罩控制切换应用时是否遮住账本。两个开关互不影响，仅用于当前账本。")
                : String(localized: "打开账本需要验证身份，切换应用时隐藏账本。"),
            items: items)
    }

    var remindersSection: LedgerUIFormSection {
        var items: [LedgerUIFormItem] = [
            .row(LedgerUIFormRow(id: "settings-bookkeeping-reminder", icon: "bell", title: String(localized: "记账提醒"),
                                 value: reminders.settings.bookkeepingSummary, end: .chevron, tap: open(.reminders))),
            .row(LedgerUIFormRow(id: "settings-import-reminder", icon: "tray.and.arrow.down", title: String(localized: "导入账单提醒"),
                                 value: reminders.settings.importSummary, end: .chevron, tap: open(.reminders))),
        ]
        if reminders.permission == .denied, reminders.settings.anyEnabled {
            items.append(.note(id: "reminders-denied", text: String(localized: "通知已关闭，去系统设置打开"), token: .expense))
        }
        return LedgerUIFormSection(id: "reminders", header: String(localized: "提醒"), items: items)
    }

    /// 演示模式 keeps the files (they show what a Beancount ledger is) but not
    /// the pages that name the user's folders, remotes and backups.
    var ledgerSection: LedgerUIFormSection {
        var items: [LedgerUIFormItem] = []
        if !session.isDemoMode {
            items.append(.row(LedgerUIFormRow(id: "settings-edit-current-ledger", icon: "pencil", title: String(localized: "名称"),
                                              value: session.localLedgerName, tap: LedgerUIFormAction { editingCurrentLedger = true })))
        }
        items += [
            .row(LedgerUIFormRow(id: "settings-local-files", icon: "folder", title: String(localized: "浏览、编辑与导出文件"),
                                 end: .chevron, tap: open(.files))),
            .row(LedgerUIFormRow(id: "settings-prices", icon: "arrow.left.arrow.right", title: String(localized: "汇率与价格"),
                                 end: .chevron, tap: open(.prices))),
        ]
        if !session.isDemoMode {
            items += [
                .row(LedgerUIFormRow(id: "local-storage-settings", icon: "icloud", title: String(localized: "存储与同步"),
                                     end: .chevron, tap: open(.storage))),
                .row(LedgerUIFormRow(id: "local-backup-settings", icon: "externaldrive", title: String(localized: "备份与恢复"),
                                     value: LedgerBackupFolder.current?.displayName ?? String(localized: "未设置"),
                                     end: .chevron, tap: open(.backup))),
            ]
        }
        return LedgerUIFormSection(id: "ledger", header: String(localized: "本地账本"), items: items)
    }

    var ledgerActionsSection: LedgerUIFormSection {
        LedgerUIFormSection(
            id: "ledger-actions", footer: String(localized: "小组件会在本地账本更新后显示新的摘要。切换账本会保留文件；删除账本将永久抹除所有本地数据。"),
            items: [
                .row(LedgerUIFormRow(id: "settings-switch-ledger", icon: "arrow.left.arrow.right", title: String(localized: "切换账本"),
                                     tap: LedgerUIFormAction { session.chooseLedger() })),
                .row(LedgerUIFormRow(id: "settings-delete-current-ledger", icon: "trash", title: String(localized: "删除当前账本"),
                                     detail: String(localized: "永久抹除所有本地数据"), token: .expense,
                                     tap: LedgerUIFormAction { confirmingDeleteCurrent = true })),
            ])
    }

    var diagnosticsSection: LedgerUIFormSection {
        LedgerUIFormSection(
            id: "diagnostics", header: String(localized: "诊断"),
            footer: String(localized: "遇到意外退出时，这里保留最近的崩溃日志，可以复制或分享给开发者。"),
            items: [.row(LedgerUIFormRow(id: "settings-diagnostics", icon: "stethoscope", title: String(localized: "诊断"),
                                         end: .chevron, tap: open(.diagnostics)))])
    }

    var aboutSection: LedgerUIFormSection {
        // The build is the same for local and remote sessions; a "本地版"
        // prefix mislabelled remote connections.
        func info(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }
        let version = "\(info("CFBundleShortVersionString") ?? "?") (\(info("CFBundleVersion") ?? "?"))"
        return LedgerUIFormSection(id: "about", items: [
            .row(LedgerUIFormRow(id: "settings-replay-intro", icon: "play.circle", title: String(localized: "重新观看介绍"),
                                 detail: String(localized: "首次打开时的功能介绍"), tap: LedgerUIFormAction { replayingIntro = true })),
            .row(LedgerUIFormRow(id: "settings-acknowledgements", icon: "heart.text.square", title: String(localized: "开源许可与致谢"),
                                 end: .chevron, tap: open(.acknowledgements))),
            // Stamped at build time by scripts/stamp-ios-build-commit.sh.
            .row(LedgerUIFormRow(id: "settings-app-version", icon: "info.circle", title: String(localized: "版本"), value: version,
                                 end: .stamp(info("LedgerGitCommit")))),
        ])
    }
}
