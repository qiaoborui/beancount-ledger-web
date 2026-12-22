import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var reminders = LedgerLocalReminders.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var compactTabConfigurationPresented = false
    /// 启动时打开; read once, written through `LedgerLaunchPage.store`.
    @State private var launchPage = LedgerLaunchPage.stored()
    @State private var overviewSectionsPresented = false
    /// Re-read on appear: the report settings screen saves to UserDefaults.
    @State private var reportSettings = LedgerReportSettings.load()
    @State private var editingCurrentLedger = false
    @State private var confirmingDeleteCurrent = false
    @State private var showingLockIntervalPicker = false
    @State private var showingLanguagePicker = false
    @State private var appLanguage = LedgerAppLanguage.current()
    @State private var languageChangePending = false
    @State private var replayingIntro = false
    var isRoot = true

    var body: some View {
        List {
            if let error = session.errorMessage {
                Section { StatusBanner(message: error, onDismiss: session.dismissError) }
            }
            if session.isDemoMode { demoSection }
            Section {
                if session.agentIsTab {
                    launchPageRow
                }
                // A Mac window always has the sidebar, never the bottom tab bar.
                #if !targetEnvironment(macCatalyst)
                SettingsRow(icon: "dock.rectangle", title: String(localized: "底部标签栏"), value: compactTabSummary) {
                    compactTabConfigurationPresented = true
                }
                .accessibilityIdentifier("settings-compact-tabs")
                #endif
                SettingsRow(icon: "square.grid.2x2", title: String(localized: "首页模块"), value: String(localized: "已显示 \(session.overviewSections.count)/\(OverviewSection.allCases.count)")) {
                    overviewSectionsPresented = true
                }
                .accessibilityIdentifier("settings-overview-sections")
            } header: { TerminalSectionLabel(text: String(localized: "导航")).listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)) }

            Section {
                SettingsRow(icon: "globe", title: String(localized: "语言"), value: appLanguage.title) {
                    showingLanguagePicker = true
                }
                .accessibilityIdentifier("settings-app-language")
            } header: {
                TerminalSectionLabel(text: String(localized: "语言")).listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            } footer: {
                if languageChangePending {
                    Text("完全退出并重新打开应用后生效。小组件和分享扩展跟随系统语言。")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .listRowBackground(BalancedPalette.page)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
            }
            // 文字与界面大小: on a Mac and an iPad (LedgerTextSizeCenter).
            if LedgerTextSizeCenter.isOffered {
                Section {
                    LedgerTextSizePicker()
                        .padding(.vertical, 8)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowBackground(BalancedPalette.sunken)
                } header: {
                    TerminalSectionLabel(text: String(localized: "显示")).listRowBackground(BalancedPalette.page)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
            }
            Section {
                if session.isLocal {
                    Toggle(isOn: Binding(
                        get: { session.localPrivacyProtectionEnabled },
                        set: { enabled in Task { await session.setLocalPrivacyProtectionEnabled(enabled) } }
                    )) {
                        // "设备密码" is Chinese, so it takes no space; "Face ID 保护" keeps one.
                        SettingsRowLabel(icon: session.unlockKind == .unavailable ? "lock.shield" : "faceid", title: session.unlockKind == .unavailable ? String(localized: "设备密码保护") : String(localized: "\(session.biometricTitle) 保护"), detail: String(localized: "打开账本时验证身份"))
                    }
                    .disabled(session.isBiometricSettingBusy || session.isAuthenticationBusy)
                    .accessibilityIdentifier("settings-local-authentication")
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(BalancedPalette.sunken)
                    Toggle(isOn: Binding(
                        get: { session.localPrivacyCoverEnabled },
                        set: { session.setLocalPrivacyCoverEnabled($0) }
                    )) {
                        SettingsRowLabel(icon: "eye.slash", title: String(localized: "隐私遮罩"), detail: String(localized: "切换应用时遮住内容"))
                    }
                    .disabled(session.isBiometricSettingBusy || session.isAuthenticationBusy)
                    .accessibilityIdentifier("settings-local-privacy-cover")
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(BalancedPalette.sunken)
                    Toggle(isOn: Binding(
                        get: { session.shortcutRecordingEnabled },
                        set: { enabled in Task { await session.setShortcutRecordingEnabled(enabled) } }
                    )) {
                        SettingsRowLabel(icon: "bolt", title: String(localized: "快捷指令记账"), detail: String(localized: "不打开 App 直接记入本账本，并标记为待核对"))
                    }
                    .disabled(session.isBiometricSettingBusy || session.isAuthenticationBusy)
                    .accessibilityIdentifier("settings-shortcut-recording")
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(BalancedPalette.sunken)
                } else {
                    SettingsRowLabel(icon: "lock.shield", title: String(localized: "使用设备密码或生物识别解锁"), detail: nil)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowBackground(BalancedPalette.sunken)
                }

                if session.localPrivacyProtectionEnabled {
                    SettingsRow(icon: "lock", title: String(localized: "自动锁定"), value: lockIntervalBinding.wrappedValue.title) {
                        showingLockIntervalPicker = true
                    }
                    Button {
                        Task { await session.lock() }
                    } label: {
                        SettingsIconLabel(icon: "lock.fill", title: String(localized: "立即锁定"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(BalancedPalette.sunken)
                }
            } header: {
                TerminalSectionLabel(text: String(localized: "隐私与安全")).listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            } footer: {
                Text(session.isLocal
                    ? "身份验证控制打开账本时的验证；隐私遮罩控制切换应用时是否遮住账本。两个开关互不影响，仅用于当前账本。"
                    : "打开账本需要验证身份，切换应用时隐藏账本。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            }
            if session.isLocal {
                Section {
                    SettingsNavRow(icon: "bell", title: String(localized: "记账提醒"), value: reminders.settings.bookkeepingSummary) {
                        LedgerRemindersSettingsView()
                    }
                    .accessibilityIdentifier("settings-bookkeeping-reminder")
                    SettingsNavRow(icon: "tray.and.arrow.down", title: String(localized: "导入账单提醒"), value: reminders.settings.importSummary) {
                        LedgerRemindersSettingsView()
                    }
                    .accessibilityIdentifier("settings-import-reminder")
                    if session.isLocal {
                        SettingsNavRow(icon: "doc.text.below.ecg", title: String(localized: "周报 / 月报"), value: reportSettings.summary) {
                            LedgerReportSettingsView(showsDone: false)
                        }
                        .accessibilityIdentifier("settings-reports")
                    }
                    if reminders.permission == .denied, reminders.settings.anyEnabled || (session.isLocal && reportSettings.anyEnabled) {
                        Text("通知已关闭，去系统设置打开")
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense)
                            .listRowBackground(BalancedPalette.page)
                            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 0, trailing: 20))
                    }
                } header: { TerminalSectionLabel(text: String(localized: "提醒")).listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)) }
                Section {
                    // 演示模式 keeps the files (they show what a Beancount
                    // ledger is) but not the pages that name the user's
                    // folders, remotes and backups.
                    if !session.isDemoMode {
                        SettingsRow(icon: "pencil", title: String(localized: "名称"), value: session.localLedgerName, showsChevron: false) {
                            editingCurrentLedger = true
                        }
                        .accessibilityIdentifier("settings-edit-current-ledger")
                    }
                    SettingsNavRow(icon: "folder", title: String(localized: "浏览、编辑与导出文件")) { LocalLedgerFilesView() }
                        .accessibilityIdentifier("settings-local-files")
                    if !session.isDemoMode {
                        SettingsNavRow(icon: "icloud", title: String(localized: "存储与同步")) { LocalLedgerStorageView() }
                            .accessibilityIdentifier("local-storage-settings")
                        SettingsNavRow(icon: "externaldrive", title: String(localized: "备份与恢复"), value: LedgerBackupFolder.current?.displayName ?? String(localized: "未设置")) { LocalLedgerBackupView() }
                            .accessibilityIdentifier("local-backup-settings")
                    }
                } header: { TerminalSectionLabel(text: String(localized: "本地账本")).listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)) }
                if !session.isDemoMode { ledgerActionsSection }
            }
            if session.isLocal, !session.isDemoMode, LedgerDemoMode.bundled != nil {
                Section {
                    Button { Task { await session.enterDemoMode() } } label: {
                        SettingsIconLabel(icon: "theatermasks", title: String(localized: "演示模式"),
                                          detail: String(localized: "用虚构的账本和 AI 记录展示全部功能"))
                    }
                    .buttonStyle(.plain)
                    .disabled(session.isLocalOperationBusy || session.isAuthenticationBusy)
                    .accessibilityIdentifier("settings-enter-demo")
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(BalancedPalette.sunken)
                } header: {
                    TerminalSectionLabel(text: String(localized: "演示")).listRowBackground(BalancedPalette.page)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                } footer: {
                    Text("给别人展示时用：只显示演示账本，看不到你的账本、同步和备份，小组件也不更新。退出需要验证身份，演示中的改动会全部丢弃。")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .listRowBackground(BalancedPalette.page)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
            }
            Section {
                SettingsNavRow(icon: "stethoscope", title: String(localized: "诊断")) { LedgerCrashLogView() }
                    .accessibilityIdentifier("settings-diagnostics")
            } header: {
                TerminalSectionLabel(text: String(localized: "诊断")).listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            } footer: {
                Text("遇到意外退出时，这里保留最近的崩溃日志，可以复制或分享给开发者。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            }
            Section {
                Button { replayingIntro = true } label: {
                    SettingsIconLabel(icon: "play.circle", title: String(localized: "重新观看介绍"),
                                      detail: String(localized: "首次打开时的功能介绍"))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings-replay-intro")
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(BalancedPalette.sunken)
                SettingsNavRow(icon: "heart.text.square", title: String(localized: "开源许可与致谢")) {
                    AcknowledgementsView()
                }
                .accessibilityIdentifier("settings-acknowledgements")
                HStack(spacing: 12) {
                    SettingsIcon(name: "info.circle")
                    Text("版本").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        // The build is the same for local and remote sessions;
                        // a "本地版" prefix mislabelled remote connections.
                        Text(verbatim: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))")
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        // Stamped at build time by scripts/stamp-ios-build-commit.sh.
                        if let commit = Bundle.main.object(forInfoDictionaryKey: "LedgerGitCommit") as? String {
                            Text(commit).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                                .textSelection(.enabled)
                                .accessibilityLabel("构建提交 \(commit)")
                        }
                    }
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("settings-app-version")
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(BalancedPalette.sunken)
            }
        }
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
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        // 素白: inset groups on grey wells with hairlines that start at the
        // titles, the way the mockups draw settings.
        .listStyle(.insetGrouped)
        .listSectionSpacing(20)
        .contentMargins(.top, 12, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 52)
        // On an iPad or a Mac: one centred column of grouped rows, the width
        // of a Mac settings window, rather than rows stretched to the edges.
        .ledgerNavigation(String(localized: "设置"), isRoot: isRoot,
                          readableWidth: LedgerWideLayout.settingsContentWidth)
        .onAppear { reportSettings = LedgerReportSettings.load() }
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
        .toggleStyle(BalancedToggleStyle())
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

    private var ledgerActionsSection: some View {
        Section {
            Button { session.chooseLedger() } label: {
                SettingsIconLabel(icon: "arrow.left.arrow.right", title: String(localized: "切换账本"))
            }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(BalancedPalette.sunken)
            Button {
                confirmingDeleteCurrent = true
            } label: {
                SettingsIconLabel(icon: "trash", title: String(localized: "删除当前账本"),
                                  detail: String(localized: "永久抹除所有本地数据"), tint: BalancedPalette.expense)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings-delete-current-ledger")
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(BalancedPalette.sunken)
        } footer: {
            Text("小组件会在本地账本更新后显示新的摘要。切换账本会保留文件；删除账本将永久抹除所有本地数据。")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .listRowBackground(BalancedPalette.page)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
    }

    /// First in 演示模式, so whoever shows the demo finds the way out.
    private var demoSection: some View {
        Section {
            Button { Task { await session.exitDemoMode() } } label: {
                SettingsIconLabel(icon: "rectangle.portrait.and.arrow.right", title: String(localized: "退出演示模式"),
                                  detail: String(localized: "验证身份后回到你的账本，演示中的改动全部丢弃"))
            }
            .buttonStyle(.plain)
            .disabled(session.isLocalOperationBusy || session.isAuthenticationBusy)
            .accessibilityIdentifier("settings-exit-demo")
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(BalancedPalette.sunken)
        } header: {
            TerminalSectionLabel(text: String(localized: "演示模式")).listRowBackground(BalancedPalette.page)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
    }

    private var lockIntervalBinding: Binding<LedgerLockInterval> {
        Binding(
            get: { session.lockInterval },
            set: session.setLockInterval
        )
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
            List {
                Section {
                    ForEach(destinations) { destination in
                        HStack(spacing: 12) {
                            Image(systemName: destination.systemImage)
                                .font(.system(size: 15))
                                .foregroundStyle(BalancedPalette.ink)
                                .frame(width: 24)
                            Text(destination.title)
                                .balancedFont(size: LedgerType.body, weight: .text)
                                .foregroundStyle(BalancedPalette.ink)
                            Spacer(minLength: 8)
                            Button {
                                remove(destination)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(destinations.count > 1 ? BalancedPalette.expense : BalancedPalette.meta)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(destinations.count <= 1)
                            .accessibilityLabel("移除\(destination.title)")
                            .accessibilityIdentifier("compact-tab-remove-\(destination.rawValue)")
                        }
                        .frame(minHeight: 44)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    .onMove { source, destination in
                        destinations.move(fromOffsets: source, toOffset: destination)
                    }
                } header: {
                    TerminalSectionLabel(text: String(localized: "已显示 \(destinations.count)/\(LedgerDestination.compactTabLimit)"))
                        .listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                } footer: {
                    Text(agentIsTab
                         ? String(localized: "拖动右侧排序控件调整显示顺序。底栏最左边固定是 Pilot，最右边固定是“更多”。")
                         : String(localized: "拖动右侧排序控件调整显示顺序，底栏固定保留“更多”和右侧的浮出按钮。"))
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                }

                Section {
                    ForEach(availableDestinations) { destination in
                        Button {
                            add(destination)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: destination.systemImage)
                                    .font(.system(size: 15))
                                    .foregroundStyle(BalancedPalette.ink)
                                    .frame(width: 24)
                                Text(destination.title)
                                    .balancedFont(size: LedgerType.body)
                                    .foregroundStyle(BalancedPalette.ink)
                                Spacer(minLength: 8)
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(BalancedPalette.ink)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(destinations.count >= LedgerDestination.compactTabLimit)
                        .accessibilityIdentifier("compact-tab-add-\(destination.rawValue)")
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                } header: { TerminalSectionLabel(text: String(localized: "可添加")).listRowBackground(BalancedPalette.page)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)) }

                Section {
                    Button("恢复默认") {
                        destinations = LedgerDestination.defaultCompactTabs
                    }
                    .balancedFont(size: LedgerType.body)
                    .foregroundStyle(BalancedPalette.ink)
                    .accessibilityIdentifier("compact-tab-reset")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .accessibilityIdentifier("compact-tab-list")
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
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
    /// The List's reorder controls, everywhere but a Mac (OverviewReorderStack).
    #if targetEnvironment(macCatalyst)
    @State private var editMode: EditMode = .inactive
    #else
    @State private var editMode: EditMode = .active
    #endif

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
            List {
                Section {
                    #if targetEnvironment(macCatalyst)
                    // A Mac's pointer never starts the List's reorder drag, so the
                    // rows sit in one stack with grips of their own.
                    OverviewReorderStack(entries: $entries) { entry in shownRow(entry) }
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 8))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    #else
                    ForEach(entries) { entry in
                        shownRow(entry)
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    .onMove { source, destination in
                        entries.move(fromOffsets: source, toOffset: destination)
                    }
                    #endif
                } header: {
                    TerminalSectionLabel(text: String(localized: "已显示 \(shownSections)/\(OverviewSection.allCases.count)"))
                        .listRowBackground(BalancedPalette.page)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                } footer: {
                    Text("拖动右侧排序控件调整顺序。本期没有数据的模块会自动隐藏。让 Pilot 做的图表和产物也能放到首页，跟着时间范围更新。")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .listRowBackground(BalancedPalette.page)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                }

                if !hiddenEntries.isEmpty {
                    Section {
                        ForEach(hiddenEntries) { entry in
                            Button {
                                if !entries.contains(entry) { entries.append(entry) }
                            } label: {
                                HStack(spacing: 12) {
                                    label(entry)
                                    Spacer(minLength: 8)
                                    Image(systemName: "plus.circle.fill")
                                        .font(.system(size: 17, weight: .medium))
                                        .foregroundStyle(BalancedPalette.ink)
                                }
                                .frame(minHeight: 48)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("overview-section-add-\(entry.rawValue)")
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    } header: { TerminalSectionLabel(text: String(localized: "可添加")).listRowBackground(BalancedPalette.page)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)) }
                }

                Section {
                    Button("恢复默认") {
                        entries = OverviewEntry.defaultEntries
                    }
                    .balancedFont(size: LedgerType.body)
                    .foregroundStyle(BalancedPalette.ink)
                    .accessibilityIdentifier("overview-section-reset")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .accessibilityIdentifier("overview-section-list")
            .environment(\.editMode, $editMode)
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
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

    /// A shown section: its label and the button that hides it.
    private func shownRow(_ entry: OverviewEntry) -> some View {
        HStack(spacing: 12) {
            label(entry)
            Spacer(minLength: 8)
            Button {
                guard entries.count > 1 else { return }
                entries.removeAll { $0 == entry }
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(entries.count > 1 ? BalancedPalette.expense : BalancedPalette.meta)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(entries.count <= 1)
            .accessibilityLabel("隐藏\(title(entry))")
            .accessibilityIdentifier("overview-section-remove-\(entry.rawValue)")
        }
        .frame(minHeight: 48)
    }

    private func label(_ entry: OverviewEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.section?.systemImage ?? "rectangle.stack")
                .font(.system(size: 15))
                .foregroundStyle(BalancedPalette.ink)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(entry)).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                Text(detail(entry)).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 自定义首页's shown sections on a Mac. The List's reorder controls (edit
/// mode and `onMove`) never start a drag under a pointer there, so the rows
/// sit in one List row and each grip takes a plain drag instead: the dragged
/// row follows the pointer and trades places with a neighbour once it is
/// past half of it. 上移 / 下移 are in each row's context menu and its
/// accessibility actions as well.
private struct OverviewReorderStack<Row: View>: View {
    @Binding var entries: [OverviewEntry]
    @ViewBuilder let row: (OverviewEntry) -> Row
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragged: OverviewEntry?
    /// The dragged row's distance from its current slot.
    @State private var offset: CGFloat = 0
    /// How far the dragged row's slot has moved since the drag began.
    @State private var slotShift: CGFloat = 0
    @State private var heights: [OverviewEntry: CGFloat] = [:]

    private static var fallbackHeight: CGFloat { 52 }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(entries) { entry in
                let isDragged = dragged == entry
                HStack(spacing: 4) {
                    row(entry)
                    grip(entry)
                }
                .background(isDragged ? BalancedPalette.sunken : Color.clear,
                            in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
                .offset(y: isDragged ? offset : 0)
                .zIndex(isDragged ? 1 : 0)
                // The dragged row's slot jumps with each trade while its offset
                // takes the jump back, so it must not animate.
                .transaction { if isDragged { $0.animation = nil } }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[entry] = $0 }
                .contextMenu {
                    Button("上移", systemImage: "arrow.up") { move(entry, by: -1) }
                        .disabled(entries.first == entry)
                    Button("下移", systemImage: "arrow.down") { move(entry, by: 1) }
                        .disabled(entries.last == entry)
                }
                .accessibilityAction(named: Text("上移")) { move(entry, by: -1) }
                .accessibilityAction(named: Text("下移")) { move(entry, by: 1) }
            }
        }
    }

    private func grip(_ entry: OverviewEntry) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(BalancedPalette.meta)
            .frame(width: 36, height: 44)
            .contentShape(Rectangle())
            // Global space: the grip itself moves as rows trade places.
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in drag(entry, translation: value.translation.height) }
                    .onEnded { _ in endDrag() }
            )
            .accessibilityHidden(true)
            .accessibilityIdentifier("overview-section-grip-\(entry.rawValue)")
    }

    private func height(_ entry: OverviewEntry) -> CGFloat {
        heights[entry] ?? Self.fallbackHeight
    }

    private func drag(_ entry: OverviewEntry, translation: CGFloat) {
        if dragged != entry {
            dragged = entry
            slotShift = 0
        }
        guard var index = entries.firstIndex(of: entry) else { return }
        var distance = translation - slotShift
        var reordered = entries
        while distance > 0, index + 1 < reordered.count, distance > height(reordered[index + 1]) / 2 {
            let step = height(reordered[index + 1])
            reordered.swapAt(index, index + 1)
            slotShift += step
            distance -= step
            index += 1
        }
        while distance < 0, index > 0, -distance > height(reordered[index - 1]) / 2 {
            let step = height(reordered[index - 1])
            reordered.swapAt(index, index - 1)
            slotShift -= step
            distance += step
            index -= 1
        }
        if reordered != entries {
            withAnimation(reduceMotion ? nil : LedgerMotion.segment) { entries = reordered }
        }
        offset = distance
    }

    private func endDrag() {
        withAnimation(reduceMotion ? nil : LedgerMotion.segment) {
            dragged = nil
            offset = 0
        }
        slotShift = 0
    }

    private func move(_ entry: OverviewEntry, by step: Int) {
        guard let index = entries.firstIndex(of: entry) else { return }
        let target = index + step
        guard entries.indices.contains(target) else { return }
        withAnimation(reduceMotion ? nil : LedgerMotion.segment) { entries.swapAt(index, target) }
    }
}

/// `.row row--tap` with a trailing `--ink-3` value and an `--edge` chevron —
/// the settings rows that open a picker or editor (底部标签栏, 自动锁定, 名称).
private extension SettingsView {
    /// The bar's tabs as the row lists them; Pilot is always first where it runs.
    var compactTabSummary: String {
        let tabs = (session.agentIsTab ? [LedgerDestination.agent] : []) + session.compactTabDestinations
        return tabs.map(\.barTitle).joined(separator: String(localized: "、"))
    }

    /// 启动时打开: Pilot or 账本, as a menu on the row.
    var launchPageRow: some View {
        Menu {
            Picker(selection: Binding(get: { launchPage }, set: { page in
                launchPage = page
                page.store()
            })) {
                ForEach(LedgerLaunchPage.allCases) { page in
                    Text(page.title).tag(page)
                }
            } label: {
                Text("启动时打开")
            }
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(name: "arrow.up.forward.app")
                Text("启动时打开").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                Spacer(minLength: 8)
                Text(launchPage.title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(BalancedPalette.meta)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(BalancedPalette.sunken)
        .accessibilityIdentifier("settings-launch-page")
        .accessibilityValue(launchPage.title)
    }
}

private struct SettingsRow: View {
    var icon: String? = nil
    let title: String
    let value: String
    var showsChevron = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let icon { SettingsIcon(name: icon) }
                Text(title).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                Spacer(minLength: 8)
                Text(value).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .lineLimit(1)
                    .multilineTextAlignment(.trailing)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(BalancedPalette.meta)
                }
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(BalancedPalette.sunken)
    }
}

/// `.row` title/sub pair used as a `Toggle` label — the row itself carries no
/// affordance, so it gets no chevron and no rule (the toggle rows share one).
private struct SettingsRowLabel: View {
    var icon: String? = nil
    let title: String
    let detail: String?

    var body: some View {
        SettingsIconLabel(icon: icon, title: title, detail: detail)
    }
}

/// A `.row row--tap` that pushes a destination, with an optional trailing
/// value (`已启用`, a model id in mono) before the `--edge` chevron.
private struct SettingsNavRow<Destination: View>: View {
    var icon: String? = nil
    let title: String
    var value: String?
    var valueMono = false
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        // The pages settings opens use the system bar without the page
        // chrome's column, so they keep the same centred column here.
        NavigationLink { destination().ledgerReadableWidth(LedgerWideLayout.settingsContentWidth) } label: {
            HStack(spacing: 12) {
                if let icon { SettingsIcon(name: icon) }
                Text(title).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                Spacer(minLength: 8)
                if let value {
                    if valueMono {
                        Text(value).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    } else {
                        Text(value).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BalancedPalette.meta)
            }
            .frame(minHeight: 48)
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(BalancedPalette.sunken)
    }
}

/// The 素白 settings glyph: a monochrome SF Symbol in a fixed 26pt column so
/// every title lines up and the row hairline starts at the title.
private struct SettingsIcon: View {
    let name: String
    var tint: Color = BalancedPalette.secondary

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .regular))
            .foregroundStyle(tint)
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)
    }
}

/// An icon, a 16pt title and an optional detail line, for rows that are a
/// toggle's label or a plain button.
private struct SettingsIconLabel: View {
    let icon: String?
    let title: String
    var detail: String?
    var tint: Color = BalancedPalette.ink

    var body: some View {
        HStack(spacing: 12) {
            if let icon { SettingsIcon(name: icon, tint: tint == BalancedPalette.ink ? BalancedPalette.secondary : tint) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).balancedFont(size: LedgerType.body).foregroundStyle(tint)
                if let detail {
                    Text(detail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
    }
}
