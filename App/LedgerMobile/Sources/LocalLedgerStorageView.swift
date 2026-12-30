import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LocalLedgerStorageView: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var status: LocalStorageSyncStatus?
    @State private var repositoryURL = ""
    @State private var branch = "main"
    @State private var username = ""
    @State private var token = ""
    @State private var error: String?
    @State private var busy = false
    @State private var confirmingSync = false
    @State private var confirmingDisconnect = false
    @State private var conflictChoice: Bool?
    @State private var confirmingResolution = false
    @State private var conflictExport: URL?
    @State private var choosingFolder = false
    /// Whether the app's iCloud container is reachable; nil while checking.
    @State private var iCloudAvailable: Bool?
    private var disk = LocalDiskFolderSettings()

    private var usesICloudContainer: Bool { session.localFolderConfiguration?.isICloudContainer == true }

    private var providerTitle: String {
        if session.localDiskFolderConfiguration != nil { return String(localized: "磁盘文件夹") }
        if usesICloudContainer { return "iCloud" }
        if session.localFolderConfiguration != nil { return String(localized: "iCloud 云盘文件夹") }
        return session.localGitConfiguration == nil ? String(localized: "本机目录") : String(localized: "Git 工作区")
    }

    private var matchesConfiguration: Bool {
        guard let config = session.localGitConfiguration else { return false }
        return repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines) == config.repositoryURL.absoluteString
            && branch.trimmingCharacters(in: .whitespacesAndNewlines) == config.branch
            && token.isEmpty
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    /// Widgets move without a visit only when the system runs the app, so say
    /// when it last did, or that it is not allowed to.
    private var backgroundRefreshRow: LedgerUIFormKeys.Pair {
        let service = LocalLedgerBackgroundSyncService.shared
        let label = String(localized: "后台刷新")
        guard service.systemAllowsBackgroundRefresh else {
            return .init(label: label, value: String(localized: "系统设置里已关闭"), token: .expense, lines: 0)
        }
        guard let last = service.lastExecutionSummary else {
            return .init(label: label, value: String(localized: "系统还没有运行过"), lines: 0)
        }
        let time = last.date.formatted(date: .numeric, time: .shortened)
        return .init(label: label, value: last.success ? time : String(localized: "\(time) 未完成"), lines: 0)
    }
    #endif

    var body: some View {
        LedgerUIFormPage(style: .banded, refresh: { await reloadStatus() }, sections: sections)
        .background(disk.dialogs)
        .navigationTitle("存储与同步")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let config = session.localGitConfiguration {
                repositoryURL = config.repositoryURL.absoluteString
                branch = config.branch
            }
            await reloadStatus()
            iCloudAvailable = await LedgerICloud.available()
        }
        .onChange(of: session.localSyncStatus) { _, value in
            if let value { status = value }
        }
        .confirmationDialog("同步这个 Git 工作区？", isPresented: $confirmingSync, titleVisibility: .visible) {
            Button("拉取、校验并推送") { Task { await synchronize() } }
        } message: { Text("\(repositoryURL)\n分支：\(branch)\n本地和远端已保存的变更将交换并校验。") }
        .confirmationDialog(session.localFolderConfiguration != nil ? Text("关闭 iCloud 同步？") : Text("改用本机存储？"),
                            isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            if session.localFolderConfiguration != nil {
                Button("保留本地账本并停止同步") { Task { await disconnect() } }
            } else {
                Button("保留本地账本并断开 Git") { Task { await disconnect() } }
            }
        } message: {
            if session.localFolderConfiguration != nil {
                Text("账本文件和本地历史会保留。iCloud 里的那份保持原状，其他设备仍可继续用它同步。")
            } else {
                Text("账本文件和本地历史会保留。远端仓库保持原状。")
            }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case let .success(url): Task { await connectFolder(url) }
            case let .failure(error): self.error = error.localizedDescription
            }
        }
        .confirmationDialog("确认处理上面列出的冲突文件？", isPresented: $confirmingResolution, titleVisibility: .visible) {
            Button(conflictChoice == true
                   ? (usesDiskFolder ? LocalizedStringKey("写回 App 里的版本并校验") : LocalizedStringKey("保留本机版本并校验"))
                   : (usesDiskFolder ? LocalizedStringKey("载入磁盘上的版本并校验") : LocalizedStringKey("采用远端版本并校验"))) {
                if let choice = conflictChoice { Task { await resolveConflicts(keepingLocal: choice) } }
            }
        } message: { Text("选择将应用于上面列出的所有冲突文件。通过完整账本校验后保存为本地新版本；开启自动同步时会继续上传。") }
        .privacySensitive()
    }

    // MARK: The page's sections

    private var held: Bool { busy || session.isStorageSyncBusy }

    private var sections: [LedgerUIFormSection] {
        var sections = [summarySection]
        if let message = error ?? status?.message {
            sections.append(LedgerUIFormSection(id: "message", items: [
                .content(id: "message", LedgerUIFormWords(text: message, token: error == nil ? .secondary : .expense, selectable: true), ruled: true),
            ], ground: .systemBackground))
        }
        if let paths = status?.conflictPaths, !paths.isEmpty { sections.append(conflictSection(paths)) }
        if showsDiskFolderSection { sections.append(disk.section(held: held)) }
        if session.localGitConfiguration == nil, !usesDiskFolder { sections.append(iCloudSection) }
        if session.localFolderConfiguration == nil, !usesDiskFolder { sections.append(gitSection) }
        if session.hasLocalRemoteSync { sections.append(syncSection) }
        return sections
    }

    private func button(_ id: String, _ title: String, _ variant: LedgerUIFormButtons.Variant = .outline, symbol: String? = nil, enabled: Bool = true,
                        _ run: @escaping (UIView) -> Void) -> LedgerUIFormItem {
        .content(id: id, LedgerUIFormButtons(buttons: [
            .init(id: id, title: title, symbol: symbol, variant: variant, enabled: enabled, held: held, tap: LedgerUIFormAction(run)),
        ]))
    }

    private var summarySection: LedgerUIFormSection {
        func pair(_ label: String, _ value: String, token: LedgerThemeToken = .ink, mono: Bool = false) -> LedgerUIFormKeys.Pair {
            .init(label: label, value: value, token: token, mono: mono, lines: 0)
        }
        var pairs = [pair(String(localized: "账本"), session.localLedgerName), pair(String(localized: "存储提供方"), providerTitle)]
        if let folder = session.localFolderConfiguration, !folder.isICloudContainer {
            pairs.append(pair(String(localized: "同步文件夹"), folder.folderName))
        }
        pairs.append(pair(String(localized: "状态"), statusTitle, token: statusToken))
        if let date = status?.lastSyncedAt { pairs.append(pair(String(localized: "最近同步"), date.formatted())) }
        if let commit = status?.baseCommit { pairs.append(pair(String(localized: "同步版本"), String(commit.prefix(12)), mono: true)) }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if session.hasLocalRemoteSync, session.localAutomaticSyncEnabled { pairs.append(backgroundRefreshRow) }
        #endif
        return LedgerUIFormSection(id: "summary", footer: String(localized: "查询、统计、校验和保存都在本机执行。存储提供方负责版本交换，离线时仍可继续使用账本。"),
                                   items: [.content(id: "summary", LedgerUIFormKeys(pairs: pairs, insets: NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 18, trailing: 20)))])
    }

    private func conflictSection(_ paths: [String]) -> LedgerUIFormSection {
        var items: [LedgerUIFormItem] = paths.map { path in
            .content(id: "conflict-\(path)", LedgerUIFormWords(
                text: path, token: .ink, mono: true, selectable: true,
                insets: NSDirectionalEdgeInsets(top: 4 + 1 / 6, leading: 20, bottom: 4 + 1 / 6, trailing: 20), least: 44, underlined: true))
        }
        items.append(button("conflict-keep-local", usesDiskFolder ? String(localized: "保留 App 里的版本") : String(localized: "保留这些文件的本机版本")) { _ in
            conflictChoice = true
            confirmingResolution = true
        })
        items.append(button("conflict-keep-remote", usesDiskFolder ? String(localized: "采用磁盘上的版本") : String(localized: "采用这些文件的远端版本")) { _ in
            conflictChoice = false
            confirmingResolution = true
        })
        items.append(button("conflict-export", String(localized: "导出两边版本供检查"), .quiet) { _ in Task { await exportConflicts() } })
        if let conflictExport {
            items.append(button("conflict-share", String(localized: "分享冲突文件"), .quiet, symbol: "square.and.arrow.up") { LedgerUI.share([conflictExport], from: $0) })
        }
        return LedgerUIFormSection(id: "conflicts", header: String(localized: "需要处理的文件"), items: items)
    }

    private var iCloudSection: LedgerUIFormSection {
        var items: [LedgerUIFormItem] = []
        if session.localFolderConfiguration == nil {
            if iCloudAvailable == true {
                items.append(button("local-icloud-connect", String(localized: "开启 iCloud 同步"), .primary) { _ in Task { await connectICloud() } })
            }
            items.append(button("local-folder-choose", String(localized: "选择 iCloud 云盘文件夹"),
                                iCloudAvailable == true ? .quiet : .primary) { _ in choosingFolder = true })
        } else {
            items.append(button("local-folder-disconnect", usesICloudContainer ? String(localized: "关闭 iCloud 同步") : String(localized: "关闭 iCloud 云盘同步"),
                                .quiet) { _ in confirmingDisconnect = true })
        }
        return LedgerUIFormSection(id: "icloud", header: String(localized: "iCloud 同步"), footer: iCloudFooter, items: items)
    }

    private var gitSection: LedgerUIFormSection {
        func field(_ id: String, _ label: String, _ placeholder: String, _ text: Binding<String>, _ kind: LedgerUIFormField.Kind,
                   mono: Bool = true, top: CGFloat = 0, bottom: CGFloat = 10) -> LedgerUIFormItem {
            .content(id: id, LedgerUIFormField(
                id: id, label: label, placeholder: placeholder, text: text.wrappedValue, kind: kind, mono: mono, underlined: true, enabled: !held,
                insets: NSDirectionalEdgeInsets(top: top, leading: 20, bottom: bottom, trailing: 20),
                change: LedgerUIFormAction { text.wrappedValue = $0 }))
        }
        return LedgerUIFormSection(
            id: "git", header: String(localized: "Git 存储"),
            footer: String(localized: "填写 HTTPS 仓库地址。令牌仅存于此设备的钥匙串。保存后将按自动同步设置交换本地与远端变更，请确认仓库和分支。"),
            items: [
                field("local-git-url", String(localized: "仓库地址"), "https://git.example.com/owner/ledger.git", $repositoryURL, .address, top: 8),
                field("local-git-branch", String(localized: "分支"), String(localized: "分支"), $branch, .code),
                field("local-git-username", String(localized: "Git 用户名（可选）"), String(localized: "Git 用户名（可选）"), $username, .code, mono: false),
                field("local-git-token", String(localized: "访问令牌"), String(localized: "访问令牌（留空保留已有凭据）"), $token, .secret, bottom: 12),
                button("local-git-save", String(localized: "保存存储设置"), enabled: !repositoryURL.isEmpty && !branch.isEmpty) { _ in
                    Task { await saveConfiguration() }
                },
            ])
    }

    private var syncSection: LedgerUIFormSection {
        var items: [LedgerUIFormItem] = [
            .row(LedgerUIFormRow(
                id: "local-git-auto-sync", title: String(localized: "自动同步"), end: .toggle(session.localAutomaticSyncEnabled), enabled: !held,
                set: LedgerUIFormAction { enabled in
                    Task { await session.setLocalAutomaticSyncEnabled(enabled); await reloadStatus() }
                }, ruled: false, least: 61)),
            button("local-git-sync", String(localized: "立即同步"), enabled: canSynchronize) { _ in
                if session.localFolderConfiguration != nil { Task { await synchronize() } } else { confirmingSync = true }
            },
        ]
        if session.localGitConfiguration != nil {
            items.append(button("local-git-disconnect", String(localized: "改用本机存储"), .quiet) { _ in confirmingDisconnect = true })
        }
        return LedgerUIFormSection(
            id: "sync", footer: String(localized: "保存后自动同步，联网及回到前台时自动重试。后台同步由 iOS 调度；设备首次解锁后可在锁屏时运行。冲突或凭据失效时暂停，账本仍保存在本机。"),
            items: items)
    }

    private var usesDiskFolder: Bool { session.localDiskFolderConfiguration != nil }

    /// Linking a folder on disk is a Mac feature; a linked ledger shows its
    /// section everywhere so it can be unlinked.
    private var showsDiskFolderSection: Bool {
        #if targetEnvironment(macCatalyst)
        return usesDiskFolder || (session.localGitConfiguration == nil && session.localFolderConfiguration == nil)
        #else
        return usesDiskFolder
        #endif
    }

    private var statusTitle: String {
        if busy || session.isStorageSyncBusy { return String(localized: "正在处理") }
        if status?.phase == .failed, session.isReadOnlyLedger { return String(localized: "只读 · 本机改动未上传") }
        if usesDiskFolder {
            switch status?.phase {
            case .synced: return String(localized: "与磁盘文件夹一致")
            case .pending: return String(localized: "等待写入磁盘文件夹")
            case .synchronizing: return String(localized: "正在读取磁盘文件夹")
            case .conflicted: return String(localized: "需要处理冲突")
            case .failed: return String(localized: "磁盘上的修改未通过校验")
            case .localOnly, nil: break
            }
        }
        switch status?.phase {
        case .localOnly: return String(localized: "已保存到本机")
        case .pending: return String(localized: "本机可用 · 等待同步")
        case .synchronizing: return String(localized: "正在同步")
        case .synced: return String(localized: "已同步备份")
        case .conflicted: return String(localized: "需要处理冲突")
        case .failed: return String(localized: "同步失败 · 本机可用")
        case nil: return String(localized: "读取状态中")
        }
    }

    /// Direction is spent sparingly here: `--in` once sync is verified
    /// complete, `--out` only while it is paused or broken — never for an
    /// in-progress or merely local state.
    private var statusToken: LedgerThemeToken {
        if busy || session.isStorageSyncBusy { return .ink }
        switch status?.phase {
        case .synced: return .income
        case .conflicted, .failed: return .expense
        default: return .ink
        }
    }

    private var canSynchronize: Bool {
        session.localFolderConfiguration != nil || matchesConfiguration
    }

    private var iCloudFooter: String {
        if usesICloudContainer {
            return String(localized: "账本存在你的 iCloud 里，登录同一个 Apple 账户的设备在账本库选“从 iCloud 加入账本”即可共用。每次保存后自动上传，另一台设备改了会在几秒内拉下来；两台设备改了同一笔时，会在这里让你选择保留哪一边。")
        }
        if session.localFolderConfiguration != nil {
            return String(localized: "账本通过你选的 iCloud 云盘文件夹同步。其他设备在账本库中选“从 iCloud 加入账本”，再选同一个文件夹即可。")
        }
        if iCloudAvailable == true {
            return String(localized: "开启后账本存进你的 iCloud，不用选文件夹；其他设备在账本库选“从 iCloud 加入账本”。用旧版本在 iCloud 云盘选过同步文件夹的，可以继续选那个文件夹。")
        }
        return String(localized: "在“文件”中新建或选择一个 iCloud 云盘文件夹，每个账本单独使用一个。其他设备在账本库中选“从 iCloud 加入账本”并选同一个文件夹即可多设备同步。两台设备改了同一个文件时，会在这里让你选择保留哪一边。")
    }

    private func connectICloud() async {
        busy = true
        defer { busy = false }
        do {
            try await session.configureLocalICloud()
            error = nil
            await reloadStatus()
        } catch { self.error = error.localizedDescription }
    }

    private func connectFolder(_ url: URL) async {
        busy = true
        defer { busy = false }
        do {
            try await session.configureLocalFolder(url)
            error = nil
            await reloadStatus()
        } catch { self.error = error.localizedDescription }
    }

    private func reloadStatus() async {
        do { status = try await session.localRepository?.storageStatus() }
        catch { self.error = error.localizedDescription }
    }

    private func saveConfiguration() async {
        busy = true
        defer { busy = false }
        do {
            let credential = token.isEmpty ? nil : LocalGitCredential(username: username.isEmpty ? "git" : username, token: token)
            try await session.configureLocalGit(repositoryURL: repositoryURL, branch: branch, credential: credential)
            token = ""
            if let config = session.localGitConfiguration { repositoryURL = config.repositoryURL.absoluteString; branch = config.branch }
            error = nil
            await reloadStatus()
        } catch { self.error = error.localizedDescription }
    }

    private func synchronize() async {
        do { status = try await session.synchronizeLocalStorage(); error = nil }
        catch { self.error = error.localizedDescription; await reloadStatus() }
    }

    private func disconnect() async {
        busy = true
        defer { busy = false }
        do {
            if session.localFolderConfiguration != nil {
                try await session.disconnectLocalFolder()
            } else {
                try await session.disconnectLocalGit()
            }
            repositoryURL = ""; token = ""; username = ""; conflictExport = nil
            error = nil
            await reloadStatus()
        } catch { self.error = error.localizedDescription }
    }

    private func exportConflicts() async {
        do { conflictExport = try await session.localRepository?.exportSyncConflictVersions() }
        catch { self.error = error.localizedDescription }
    }

    private func resolveConflicts(keepingLocal: Bool) async {
        busy = true
        defer { busy = false }
        do {
            status = try await session.resolveLocalStorageConflicts(keepingLocal: keepingLocal)
            error = nil
        } catch { self.error = error.localizedDescription; await reloadStatus() }
    }
}

struct GitLedgerSetupView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @State private var name = String(localized: "我的账本")
    @State private var repositoryURL = ""
    @State private var branch = "main"
    @State private var entrypoint = "main.bean"
    @State private var username = ""
    @State private var token = ""
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            LedgerUIFormPage(style: Self.style, sections: sections)
            .navigationTitle("添加 Git 账本")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { operation?.cancel(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        operation = Task {
                            let credential = token.isEmpty ? nil : LocalGitCredential(username: username.isEmpty ? "git" : username, token: token)
                            await session.importGitLedger(repositoryURL: repositoryURL, branch: branch,
                                name: name, entrypoint: entrypoint, credential: credential)
                            if session.phase == .ready { token = ""; dismiss() }
                        }
                    }
                    .disabled(session.isLocalOperationBusy || repositoryURL.isEmpty || name.isEmpty || branch.isEmpty || entrypoint.isEmpty)
                }
            }
            .interactiveDismissDisabled(session.isLocalOperationBusy)
            .onDisappear { operation?.cancel(); token = "" }
        }
    }

    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.plain
        style.captionSide = 20
        style.leastHeader = 26
        style.headerPad = 0
        return style
    }()

    private var sections: [LedgerUIFormSection] {
        func field(_ id: String, _ prompt: String, _ text: Binding<String>, _ kind: LedgerUIFormField.Kind = .code, mono: Bool = true) -> LedgerUIFormItem {
            .content(id: id, LedgerUIFormField(
                id: id, placeholder: prompt, text: text.wrappedValue, kind: kind, mono: mono, size: mono ? LedgerType.note : LedgerType.body,
                change: LedgerUIFormAction { text.wrappedValue = $0 }), ruled: true)
        }
        var sections = [
            LedgerUIFormSection(id: "ledger", header: String(localized: "账本"), items: [
                field("local-git-clone-name", String(localized: "名称"), $name, .words, mono: false),
                field("local-git-clone-entrypoint", String(localized: "入口文件"), $entrypoint),
            ]),
            LedgerUIFormSection(id: "repository", header: String(localized: "Git 仓库"), items: [
                field("local-git-clone-url", String(localized: "HTTPS 仓库地址"), $repositoryURL, .address),
                field("local-git-clone-branch", String(localized: "分支"), $branch),
                field("local-git-clone-username", String(localized: "Git 用户名（可选）"), $username, mono: false),
                field("local-git-clone-token", String(localized: "访问令牌（私有仓库）"), $token, .secret),
            ]),
            LedgerUIFormSection(id: "note", items: [
                .content(id: "note", LedgerUIFormWords(text: String(localized: "下载工作区并在此设备上校验。之后所有账本功能都使用本地文件；本次添加只读取远端仓库。"), least: 22 + 1 / 3), ruled: true),
            ]),
        ]
        if let error = session.errorMessage {
            sections.append(LedgerUIFormSection(id: "error", items: [.content(id: "error", LedgerUIFormWords(text: error, token: .expense, least: 22 + 1 / 3), ruled: true)]))
        }
        if session.isLocalOperationBusy {
            sections.append(LedgerUIFormSection(id: "busy", items: [
                .content(id: "busy", LedgerUILibraryWait(text: String(localized: "正在下载并校验工作区")), ruled: true),
            ]))
        }
        return sections.map(\.listed)
    }
}
