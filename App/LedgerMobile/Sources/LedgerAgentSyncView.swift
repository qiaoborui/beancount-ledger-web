#if os(iOS)
import SwiftUI

/// iCloud 同步 — keeps the assistant's history and memory.md in the app's
/// iCloud container (or a folder the user picks on builds without it), so
/// deleting the app loses nothing and other devices see the same
/// conversations. See `LedgerAgentCloudSync`.
struct LedgerAgentSyncView: View {
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var sync = LedgerAgentCloudSync.shared
    @State private var choosingFolder = false
    @State private var confirmingStop = false
    @State private var linking: LedgerAgentSyncLayout.LedgerInfo?
    @State private var iCloudAvailable: Bool?

    var body: some View {
        LedgerUIFormPage(style: .sheet, sections: sections)
        .ledgerToast(sync.error) {}
        .navigationTitle("iCloud 同步")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .task {
            if let repository = session.localRepository { sync.attach(repository) }
            iCloudAvailable = await LedgerICloud.available()
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { sync.choose(folder: url) }
        }
        .confirmationDialog("停止同步？", isPresented: $confirmingStop, titleVisibility: .visible) {
            Button("停止同步", role: .destructive) { sync.turnOff() }
        } message: {
            Text("本机和云盘文件夹里的记录都会保留，只是不再互相更新。")
        }
        .confirmationDialog("合并这个账本的 Pilot 数据？", isPresented: Binding(
            get: { linking != nil }, set: { if !$0 { linking = nil } }), titleVisibility: .visible, presenting: linking) { ledger in
            Button("合并到当前账本") { sync.link(to: ledger.key) }
        } message: { ledger in
            Text("「\(ledger.name)」的聊天记录和记忆会和当前账本的合并，以后两边用同一份。")
        }
    }

    // MARK: Rows

    private var sections: [LedgerUIFormSection] {
        var sections: [LedgerUIFormSection] = []
        if sync.isOn {
            sections.append(state)
            if !sync.otherLedgers.isEmpty { sections.append(others) }
            sections.append(LedgerUIFormSection(id: "stop", items: [
                button("ledger-agent-sync-stop", String(localized: "停止同步"), token: .expense) { confirmingStop = true },
            ]))
        } else {
            if iCloudAvailable == true {
                sections.append(LedgerUIFormSection(
                    id: "icloud",
                    footer: String(localized: "聊天记录、记忆和产物会自动存一份到你的 iCloud，删掉 App 也不会丢；重装或换设备后登录同一个 Apple 账户，回到这里开启就能找回，几台设备会合并成同一份记录。"),
                    items: [button("ledger-agent-sync-icloud", String(localized: "开启 iCloud 同步")) { Task { await sync.useICloud() } }]))
            }
            sections.append(LedgerUIFormSection(
                id: "folder",
                footer: iCloudAvailable == true
                    ? String(localized: "用旧版本选过 iCloud 云盘文件夹的，可以继续选同一个文件夹。")
                    : String(localized: "在 iCloud 云盘里新建或选一个文件夹，比如「Pilot」。之后聊天记录、记忆和产物会自动存一份到那里，删掉 App 也不会丢；重装后回到这里选同一个文件夹就能找回。别的设备选同一个文件夹，会合并成同一份记录。"),
                items: [button("ledger-agent-sync-choose", String(localized: "选择 iCloud 云盘文件夹")) { choosingFolder = true }]))
        }
        sections.append(LedgerUIFormSection(id: "what", header: String(localized: "同步的内容"), items: [
            what("records", "checkmark.circle", String(localized: "聊天记录、附件和 memory.md")),
            what("choices", "checkmark.circle", String(localized: "模型选择、收藏和各项开关")),
            what("keys", "lock", String(localized: "API key 只在本机钥匙串，不会上传")),
        ]))
        return sections.map(\.listed)
    }

    private var state: LedgerUIFormSection {
        LedgerUIFormSection(
            id: "state", header: "iCloud",
            footer: String(localized: "回到 App、每段对话保存后都会自动同步。附件是你发给 Pilot 的账单和图片，关掉后只同步对话、记忆和产物。"),
            items: [
                .row(LedgerUIFormRow(id: "ledger-agent-sync-place", title: sync.usesICloud ? String(localized: "位置") : String(localized: "文件夹"),
                                     value: sync.folderName ?? String(localized: "无法访问"))),
                .row(LedgerUIFormRow(id: "ledger-agent-sync-last", title: String(localized: "上次同步"), value: lastSyncedText)),
                button("ledger-agent-sync-now", String(localized: "立即同步"), end: sync.running ? .spinner : .none, enabled: !sync.running) {
                    Task { await sync.syncNow() }
                },
                .row(LedgerUIFormRow(id: "ledger-agent-sync-attachments", title: String(localized: "同步附件"), end: .systemToggle(sync.includesAttachments),
                                     set: LedgerUIFormAction { sync.includesAttachments = $0 })),
            ])
    }

    private var others: LedgerUIFormSection {
        LedgerUIFormSection(
            id: "others", header: String(localized: "云盘里的其他账本"),
            footer: String(localized: "重装后账本换了名字或仓库地址时，点一下原来的账本，就会把它的聊天记录和记忆合并到当前账本。"),
            items: sync.otherLedgers.map { ledger in
                .row(LedgerUIFormRow(id: "ledger-agent-sync-other-\(ledger.id)", title: ledger.name, detail: otherLedgerDetail(ledger),
                                     tap: LedgerUIFormAction { linking = ledger }, least: Self.least, stock: true))
            })
    }

    private static let least = LedgerUIFormStyle.plain.leastRow

    private func button(_ id: String, _ title: String, token: LedgerThemeToken = .fill, end: LedgerUIFormRow.End = .none, enabled: Bool = true,
                        tap: @escaping () -> Void) -> LedgerUIFormItem {
        .row(LedgerUIFormRow(id: id, title: title, end: end, token: token, enabled: enabled, tap: LedgerUIFormAction { tap() }, least: Self.least, stock: true))
    }

    private func what(_ id: String, _ symbol: String, _ title: String) -> LedgerUIFormItem {
        .row(LedgerUIFormRow(id: "ledger-agent-sync-\(id)", icon: symbol, title: title, labelled: true, stock: true))
    }

    private var lastSyncedText: String {
        if sync.running { return String(localized: "正在同步") }
        guard let date = sync.lastSynced else { return String(localized: "还没有同步") }
        return date.formatted(.relative(presentation: .named))
    }

    private func otherLedgerDetail(_ ledger: LedgerAgentSyncLayout.LedgerInfo) -> String {
        let date = ledger.updatedAt.formatted(date: .abbreviated, time: .shortened)
        guard let device = ledger.deviceName, !device.isEmpty else { return date }
        return device + " · " + date
    }
}
#endif
