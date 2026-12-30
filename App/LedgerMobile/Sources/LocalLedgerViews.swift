import SwiftUI
import UniformTypeIdentifiers

/// The library opens local workspaces, independent of their storage provider.
struct LedgerLibraryView: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var showingWizard = false
    @State private var showingAIOnboarding = false
    @State private var creating = false
    @State private var importing = false
    @State private var addingGit = false
    @State private var restoringBackup = false
    @State private var joiningFolder = false
    @State private var joiningICloud = false
    @State private var openingDiskFolder = false
    @State private var editingLedger: LocalLedgerDescriptor?
    @State private var deletingLedger: LocalLedgerDescriptor?
    @State private var confirmingDelete = false

    var body: some View {
        NavigationStack {
            LedgerUIFormPage(style: .banded, sections: sections)
            .background(importers)
            .ledgerToast(session.errorMessage, onDismiss: session.dismissError)
            .terminalPageChrome(String(localized: "账本"), isRoot: true, showsTimeRange: false, showsSync: false)
            .disabled(session.isLocalOperationBusy)
            .task { await session.refreshLocalLedgers() }
            .sheet(isPresented: $showingWizard) { OnboardingWizardView() }
            .fullScreenCover(isPresented: $showingAIOnboarding) { LedgerSetupView(onClose: { showingAIOnboarding = false }) }
            .sheet(isPresented: $creating) { LocalLedgerSetupView(importing: false) }
            .sheet(isPresented: $importing) { LocalLedgerSetupView(importing: true) }
            .sheet(isPresented: $addingGit) { GitLedgerSetupView() }
            .sheet(isPresented: $joiningICloud) {
                ICloudJoinSheet { joiningFolder = true }
            }
            .fileImporter(isPresented: $restoringBackup, allowedContentTypes: [.item]) { result in
                switch result {
                case let .success(url): Task { await session.restoreLedgerBackupAsNew(fileAt: url) }
                case let .failure(error): session.errorMessage = error.localizedDescription
                }
            }
            .sheet(item: $editingLedger) { ledger in
                EditLedgerSheet(ledger: ledger)
            }
            .confirmationDialog("确定删除账本？", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("永久删除账本", role: .destructive) {
                    if let ledger = deletingLedger {
                        Task {
                            try? await session.deleteLocalLedger(ledger)
                            deletingLedger = nil
                        }
                    }
                }
                Button("取消", role: .cancel) {
                    deletingLedger = nil
                }
            } message: {
                Text("将永久删除账本“\(deletingLedger?.name ?? "")”及其所有本地文件与配置，此操作不可恢复。")
            }
        }
    }

    /// A page has one importer of its own, which is the backups': the others each need a view.
    private var importers: some View {
        ZStack {
            Color.clear
                .fileImporter(isPresented: $joiningFolder, allowedContentTypes: [.folder]) { result in
                    switch result {
                    case let .success(url): Task { await session.importFolderLedger(url) }
                    case let .failure(error): session.errorMessage = error.localizedDescription
                    }
                }
            #if targetEnvironment(macCatalyst)
            Color.clear
                .fileImporter(isPresented: $openingDiskFolder, allowedContentTypes: [.folder]) { result in
                    switch result {
                    case let .success(url): Task { await session.openDiskFolderLedger(url) }
                    case let .failure(error): session.errorMessage = error.localizedDescription
                    }
                }
            #endif
        }
    }

    // MARK: The page's sections

    private var ready: Bool { !session.isLocalOperationBusy }

    private var sections: [LedgerUIFormSection] {
        var sections = [startSection, actionSection]
        if !session.localLedgers.isEmpty {
            sections.append(LedgerUIFormSection(id: "ledgers", header: String(localized: "本地账本"), items: session.localLedgers.map(entry), plainlyHeaded: true))
        }
        if session.isLocalOperationBusy {
            sections.append(LedgerUIFormSection(id: "busy", items: [
                .content(id: "busy", LedgerUILibraryWait(text: String(localized: "正在打开账本")), ruled: true),
            ], ground: .systemBackground))
        }
        sections.append(LedgerUIFormSection(id: "note", items: [
            .content(id: "note", LedgerUIFormWords(
                text: String(localized: "查询、统计、校验与保存都在本机执行。存储提供方只负责版本交换。"),
                insets: NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20), least: LedgerUIFormStyle.banded.leastRow)),
        ]))
        return sections
    }

    private var startSection: LedgerUIFormSection {
        LedgerUIFormSection(id: "start", items: [
            .content(id: "start", LedgerUILibraryStart(
                title: String(localized: "AI 开账"), note: String(localized: "聊几句就好"),
                detail: String(localized: "告诉 Pilot 你用哪些卡和钱包、主要的收支，它会搭好账户、分类和期初余额。确认后才创建，数据只存放在本设备。"),
                buttons: [
                    .init(id: "local-ledger-open-ai-onboarding", title: String(localized: "开始 AI 开账"), variant: .primary, held: !ready,
                          tap: LedgerUIFormAction { _ in showingAIOnboarding = true }),
                    .init(id: "local-ledger-open-wizard", title: String(localized: "手动开账向导"), held: !ready,
                          tap: LedgerUIFormAction { _ in showingWizard = true }),
                ])),
        ])
    }

    private var actionSection: LedgerUIFormSection {
        func row(_ id: String, _ title: String, _ detail: String, _ run: @escaping () -> Void) -> LedgerUIFormItem {
            .content(id: id, LedgerUIFormEntry(id: id, title: title, detail: detail, chevron: true, enabled: ready, library: true, tap: LedgerUIFormAction { run() }))
        }
        var items = [
            row("local-ledger-create", String(localized: "新建本地账本"), String(localized: "从零开始，自己写账户")) { creating = true },
            row("local-ledger-import", String(localized: "导入账本文件夹"), String(localized: "已有 .bean 文件，直接接管")) { importing = true },
        ]
        #if targetEnvironment(macCatalyst)
        items.append(row("local-ledger-open-disk-folder", String(localized: "打开 Beancount 文件夹"),
                         String(localized: "文件夹就是账本，可同时用 VS Code 等编辑器修改")) { openingDiskFolder = true })
        #endif
        items += [
            row("local-ledger-add-git", String(localized: "从 Git 添加账本"), String(localized: "用仓库做版本交换，多设备共用")) { addingGit = true },
            row("local-ledger-join-folder", String(localized: "从 iCloud 加入账本"), String(localized: "另一台设备已开启 iCloud 同步的账本")) { joiningICloud = true },
            row("local-ledger-restore-backup", String(localized: "从备份恢复"), String(localized: "选择 iCloud 云盘或“文件”中的 .ledgerbackup")) { restoringBackup = true },
        ]
        return LedgerUIFormSection(id: "actions", header: String(localized: "快速操作"), items: items)
    }

    private func entry(_ ledger: LocalLedgerDescriptor) -> LedgerUIFormItem {
        let place = ledger.disk != nil ? String(localized: "磁盘文件夹")
            : ledger.folder?.isICloudContainer == true ? String(localized: "iCloud 同步")
            : ledger.folder != nil ? String(localized: "iCloud 云盘文件夹同步")
            : ledger.git != nil ? String(localized: "Git 同步") : String(localized: "仅本机")
        return .content(id: ledger.id.uuidString, LedgerUILibraryLedger(
            key: ledger.id.uuidString, name: ledger.name, place: place, file: ledger.entrypoint, enabled: ready,
            open: LedgerUIFormAction { Task { await session.openLocalLedger(ledger) } },
            edit: LedgerUIFormAction { editingLedger = ledger },
            remove: LedgerUIFormAction {
                deletingLedger = ledger
                confirmingDelete = true
            }))
    }
}

struct LocalLedgerSetupView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let importing: Bool
    @State private var name = String(localized: "我的账本")
    @State private var currency = "CNY"
    @State private var entrypoint = "main.bean"
    @State private var selectingFolder = false
    @State private var showingWizard = false
    @State private var showingAIOnboarding = false

    var body: some View {
        NavigationStack {
            LedgerUIFormPage(style: .plain, sections: sections)
            .ledgerToast(session.errorMessage, onDismiss: session.dismissError)
            .navigationTitle(importing ? "导入本地账本" : "新建本地账本")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(session.isLocalOperationBusy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(importing ? "选择文件夹" : "创建") {
                        if importing { selectingFolder = true }
                        else {
                            Task {
                                await session.createLocalLedger(name: name, currency: currency)
                                if session.phase == .ready { dismiss() }
                            }
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.isLocalOperationBusy)
                    .accessibilityIdentifier("local-ledger-confirm-create")
                }
            }
            .overlay {
                if session.isLocalOperationBusy {
                    ProgressView("正在校验账本")
                        .tint(BalancedPalette.fill)
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.ink)
                        .padding(16)
                        .background(BalancedPalette.page)
                }
            }
            .interactiveDismissDisabled(session.isLocalOperationBusy)
            .fileImporter(isPresented: $selectingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case let .success(url):
                    Task {
                        await session.importLocalLedger(from: url, name: name, entrypoint: entrypoint)
                        if session.phase == .ready { dismiss() }
                    }
                case let .failure(error): session.errorMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $showingWizard) {
                OnboardingWizardView()
            }
            .fullScreenCover(isPresented: $showingAIOnboarding) { LedgerSetupView(onClose: { showingAIOnboarding = false }) }
            .onChange(of: session.phase) { _, newPhase in
                if newPhase == .ready { dismiss() }
            }
        }
    }

    private var sections: [LedgerUIFormSection] {
        var sections: [LedgerUIFormSection] = []
        if !importing {
            sections.append(LedgerUIFormSection(id: "ways", items: [
                .content(id: "ai", LedgerUIFormEntry(
                    id: "local-ledger-setup-ai-onboarding", title: String(localized: "用 AI 开账（推荐）"),
                    detail: String(localized: "和 Pilot 聊几句，按你的账户和习惯搭好账本"), chevron: true, library: true,
                    tap: LedgerUIFormAction { showingAIOnboarding = true })),
                .content(id: "wizard", LedgerUIFormEntry(
                    title: String(localized: "手动开账向导"), detail: String(localized: "可视化配置微信、支付宝、银行卡与日常分类"), chevron: true, library: true,
                    tap: LedgerUIFormAction { showingWizard = true })),
            ]))
        }
        let second = importing
            ? LedgerUIFormField(id: "local-ledger-entrypoint", placeholder: String(localized: "入口文件"), text: entrypoint, kind: .code,
                                mono: true, size: LedgerType.note, change: LedgerUIFormAction { entrypoint = $0 })
            : LedgerUIFormField(id: "local-ledger-currency", placeholder: String(localized: "主要币种"), text: currency, kind: .capitals,
                                change: LedgerUIFormAction { currency = $0 })
        sections.append(LedgerUIFormSection(id: "basics", header: String(localized: "账本信息"), items: [
            .content(id: "name", LedgerUIFormField(id: "local-ledger-name", placeholder: String(localized: "名称"), text: name,
                                                   change: LedgerUIFormAction { name = $0 }), ruled: true),
            .content(id: "second", second, ruled: true),
        ], ground: .systemBackground))
        sections.append(LedgerUIFormSection(
            id: "place",
            footer: importing ? String(localized: "选择包含入口文件及 include 文件的完整文件夹。导入时会在本机校验账本。")
                : String(localized: "创建空账本和常用账户。之后可直接编辑 .bean 文件、记账或导入账单。"),
            items: [.content(id: "place", LedgerUIFormWords(text: String(localized: "存储在这台设备 · 生物识别保护"), token: .secondary, least: 22 + 1 / 3), ruled: true)],
            ground: .systemBackground))
        return sections
    }
}

struct LocalLedgerFilesView: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var files: [String] = []
    @State private var exportURL: URL?
    @State private var error: String?
    @State private var opened: String?

    var body: some View {
        LedgerUIFormPage(style: .plain, sections: sections)
        .navigationDestination(item: $opened) { LocalLedgerFileEditor(path: $0) }
        .navigationTitle("本地文件")
        .terminalNativeChrome()
        .task {
            do { files = try await session.localRepository?.files() ?? [] }
            catch { self.error = error.localizedDescription }
        }
    }

    private var sections: [LedgerUIFormSection] {
        var sections: [LedgerUIFormSection] = []
        if let error {
            sections.append(LedgerUIFormSection(id: "error", items: [
                .content(id: "error", LedgerUIFormWords(text: error, token: .expense), ruled: true),
            ], ground: .systemBackground))
        }
        sections.append(LedgerUIFormSection(id: "files", header: String(localized: "账本文件"), items: files.map { path in
            .content(id: "file-\(path)", LedgerUIFormEntry(title: path, monoTitle: true, chevron: true,
                                                          tap: LedgerUIFormAction { opened = path }))
        }))
        var items: [LedgerUIFormItem] = [.content(id: "prepare", LedgerUIFormButtons(buttons: [.init(
            id: "local-files-prepare-export", title: String(localized: "准备导出账本"), tap: LedgerUIFormAction { _ in
                Task {
                    do { exportURL = try await session.localRepository?.exportLedger() }
                    catch { self.error = error.localizedDescription }
                }
            })]))]
        if let exportURL {
            items.append(.content(id: "export", LedgerUIFormButtons(buttons: [.init(
                id: "local-files-export", title: String(localized: "导出账本文件夹"), symbol: "square.and.arrow.up",
                tap: LedgerUIFormAction { LedgerUI.share([exportURL], from: $0) })])))
        }
        sections.append(LedgerUIFormSection(id: "export", footer: String(localized: "共 \(files.count) 个文件。改动会先校验再落盘，失败时回滚到上一个可用版本。"),
                                            items: items))
        return sections
    }
}

private struct LocalLedgerFileEditor: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let path: String
    @State private var draft: LocalLedgerFileDraft?
    @State private var text = ""
    @State private var saving = false
    @State private var error: String?
    @State private var confirming = false

    var body: some View {
        LedgerUIKitPage(make: { LedgerUITextEditorController(identifier: "local-ledger-file-editor") }, update: { controller in
            controller.onChange = { text = $0 }
            controller.show(text, editable: draft != nil && !saving && !session.isReadOnlyLedger, typeSize: dynamicTypeSize)
        })
            .ledgerToast($error)
        .navigationTitle(path)
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "正在校验" : "保存") { confirming = true }
                    .disabled(draft == nil || saving || text == draft?.text || session.isReadOnlyLedger)
                    .accessibilityIdentifier("local-ledger-file-save")
            }
        }
        .confirmationDialog("保存当前编辑内容？", isPresented: $confirming, titleVisibility: .visible) {
            Button("校验并保存") { Task { await save() } }
            Button("继续编辑", role: .cancel) { }
        } message: { Text("将校验完整账本后保存新的本地版本。校验失败会保留上一版本及当前编辑内容。") }
        .task {
            do {
                draft = try await session.localRepository?.readFile(path: path)
                text = draft?.text ?? ""
            } catch { self.error = error.localizedDescription }
        }
        .privacySensitive()
    }

    private func save() async {
        guard let draft, let repository = session.localRepository else { return }
        saving = true
        defer { saving = false }
        do {
            try await repository.saveFile(draft, text: text)
            self.draft = try await repository.readFile(path: path)
            await session.refresh()
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

struct EditLedgerSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    let ledger: LocalLedgerDescriptor
    var onDeleted: (() -> Void)? = nil

    @State private var name: String
    @State private var entrypoint: String
    @State private var saving = false
    @State private var confirmingDelete = false
    @State private var error: String?

    init(ledger: LocalLedgerDescriptor, onDeleted: (() -> Void)? = nil) {
        self.ledger = ledger
        self.onDeleted = onDeleted
        _name = State(initialValue: ledger.name)
        _entrypoint = State(initialValue: ledger.entrypoint)
    }

    private var hasChanges: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEntry = entrypoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return (!trimmedName.isEmpty && trimmedName != ledger.name) ||
               (!trimmedEntry.isEmpty && trimmedEntry != ledger.entrypoint)
    }

    var body: some View {
        NavigationStack {
            LedgerUIFormPage(style: .plain, sections: sections)
            .ledgerToast($error)
            .navigationTitle("编辑账本")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .disabled(!hasChanges || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                    .accessibilityIdentifier("edit-ledger-save")
                }
            }
            .confirmationDialog("确定删除账本“\(ledger.name)”？", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("永久删除账本", role: .destructive) {
                    Task { await deleteLedger() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("此操作将永久删除该账本在本机存储的所有数据文件与配置，无法恢复。")
            }
            .overlay {
                if saving {
                    ProgressView("正在保存修改")
                        .tint(BalancedPalette.fill)
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.ink)
                        .padding(16)
                        .background(BalancedPalette.page)
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private var sections: [LedgerUIFormSection] {
        func row(_ title: String, _ value: String, mono: Bool = false) -> LedgerUIFormItem {
            .content(id: title, LedgerUIFormFact(title: title, value: value, mono: mono), ruled: true)
        }
        let storage = ledger.disk != nil ? String(localized: "磁盘文件夹")
            : ledger.folder?.isICloudContainer == true ? String(localized: "iCloud 同步")
            : ledger.folder != nil ? String(localized: "iCloud 云盘文件夹同步")
            : ledger.git == nil ? String(localized: "本机独立存储") : String(localized: "Git 仓库协同")
        return [
            LedgerUIFormSection(
                id: "basics", header: String(localized: "基本信息"), footer: String(localized: "入口文件通常为 main.bean，需位于账本根目录下。"),
                items: [
                    .content(id: "name", LedgerUIFormField(id: "edit-ledger-name", placeholder: String(localized: "账本名称"), text: name,
                                                           change: LedgerUIFormAction { name = $0 }), ruled: true),
                    .content(id: "entrypoint", LedgerUIFormField(
                        id: "edit-ledger-entrypoint", placeholder: String(localized: "入口文件"), text: entrypoint, kind: .code,
                        mono: true, size: LedgerType.note, change: LedgerUIFormAction { entrypoint = $0 }), ruled: true),
                ], ground: .systemBackground),
            LedgerUIFormSection(id: "facts", header: String(localized: "账本属性"), items: [
                row(String(localized: "存储方式"), storage),
                row(String(localized: "创建时间"), ledger.createdAt.formatted(date: .abbreviated, time: .shortened)),
                row(String(localized: "账本标识"), String(ledger.id.uuidString.prefix(8)), mono: true),
            ], ground: .systemBackground),
            LedgerUIFormSection(id: "delete", footer: String(localized: "删除操作将永久清空此账本在本机的所有数据文件，不可撤销。"), items: [
                .content(id: "delete", LedgerUIFormButtons(buttons: [
                    .init(id: "edit-ledger-delete", title: String(localized: "删除此账本"), variant: .risk,
                          tap: LedgerUIFormAction { _ in confirmingDelete = true }),
                ])),
            ]),
        ]
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            try await session.updateLocalLedger(ledger, name: name, entrypoint: entrypoint)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func deleteLedger() async {
        saving = true
        defer { saving = false }
        do {
            try await session.deleteLocalLedger(ledger)
            onDeleted?()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Lists the ledgers other devices keep in the app's iCloud container and
/// adds the one tapped. Builds without iCloud (SideStore), or a ledger set up
/// in a picked iCloud Drive folder, go through `pickFolder` instead.
struct ICloudJoinSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    /// Opens the folder picker; called after this sheet is gone.
    let pickFolder: () -> Void
    @State private var available: Bool?
    @State private var ledgers: [LedgerICloud.SharedLedger] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            LedgerUIFormPage(style: .plain, refresh: { await reload() }, sections: sections)
            .navigationTitle("从 iCloud 加入")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .overlay {
                if session.isLocalOperationBusy {
                    ProgressView("正在下载并校验账本")
                        .tint(BalancedPalette.fill)
                        .padding(16)
                        .background(BalancedPalette.page)
                }
            }
            .interactiveDismissDisabled(session.isLocalOperationBusy)
            .task { await reload() }
        }
    }

    private var sections: [LedgerUIFormSection] {
        func words(_ id: String, _ text: String, _ token: LedgerThemeToken = .secondary) -> LedgerUIFormSection {
            LedgerUIFormSection(id: id, items: [.content(id: id, LedgerUIFormWords(text: text, token: token, least: 22 + 1 / 3), ruled: true)]).listed
        }
        var sections: [LedgerUIFormSection] = []
        if available == false {
            sections.append(words("unavailable", String(localized: "这个版本或这台设备现在用不了 App 的 iCloud 空间。请确认已登录 Apple 账户，并在“设置 › Apple 账户 › iCloud”里允许本 App 使用 iCloud 云盘。也可以选择 iCloud 云盘里的同步文件夹。")))
        } else if loading {
            sections.append(LedgerUIFormSection(id: "loading", items: [
                .content(id: "loading", LedgerUILibraryWait(text: String(localized: "正在读取 iCloud")), ruled: true),
            ]).listed)
        } else if ledgers.isEmpty {
            sections.append(words("empty", String(localized: "iCloud 里还没有其他设备的账本。在那台设备的“设置 › 存储与同步”里开启 iCloud 同步，等几秒再回来刷新。")))
        } else {
            sections.append(LedgerUIFormSection(id: "ledgers", header: String(localized: "iCloud 里的账本"), items: ledgers.map { ledger in
                .row(LedgerUIFormRow(id: "icloud-ledger-\(ledger.id)", title: ledger.name, detail: detail(ledger),
                                     tap: LedgerUIFormAction {
                                         guard !session.isLocalOperationBusy else { return }
                                         Task {
                                             await session.importICloudLedger(folder: ledger.folder)
                                             if session.phase == .ready, session.errorMessage == nil { dismiss() }
                                         }
                                     }))
            }).listed)
        }
        if let error = session.errorMessage { sections.append(words("error", error, .expense)) }
        sections.append(LedgerUIFormSection(
            id: "folder", footer: String(localized: "用旧版本在 iCloud 云盘里选过同步文件夹的账本，从这里选同一个文件夹加入。"),
            items: [
                .content(id: "folder", LedgerUIFormButtons(buttons: [
                    .init(id: "local-icloud-pick-folder", title: String(localized: "选择 iCloud 云盘文件夹"), variant: .quiet, tap: LedgerUIFormAction { _ in
                        dismiss()
                        // The picker cannot open while this sheet is still on screen.
                        Task { try? await Task.sleep(for: .milliseconds(450)); pickFolder() }
                    }),
                ]), ruled: true),
            ]).listed)
        return sections
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        let ok = await LedgerICloud.available()
        available = ok
        guard ok else { return }
        let joined = session.localICloudFolders
        ledgers = await LedgerICloud.sharedLedgersAsync().filter { !joined.contains($0.folder) }
    }

    private func detail(_ ledger: LedgerICloud.SharedLedger) -> String {
        var parts: [String] = []
        if let device = ledger.devices.first, !device.isEmpty { parts.append(device) }
        if let date = ledger.updatedAt { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        parts.append(ledger.entrypoint)
        return parts.joined(separator: " · ")
    }
}
