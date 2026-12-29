import SwiftUI
import UniformTypeIdentifiers

/// Snapshot backups of the open ledger in a user-chosen folder, normally in
/// iCloud Drive. Unlike Git storage this does not exchange versions: each
/// backup is a complete, immutable copy that can be restored on any device.
struct LocalLedgerBackupView: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var folder = LedgerBackupFolder.current
    @State private var backups: [LedgerBackupEntry] = []
    @State private var automatic = true
    @State private var lastBackup: Date?
    @State private var choosingFolder = false
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?
    @State private var selected: LedgerBackupEntry?

    private var ledgerID: UUID? { session.currentLocalLedgerDescriptor?.id }
    private var ownBackups: [LedgerBackupEntry] { backups.filter { $0.ledgerID == ledgerID } }
    private var otherBackups: [LedgerBackupEntry] { backups.filter { $0.ledgerID != ledgerID } }

    private var held: Bool { busy || session.isStorageSyncBusy || session.isLocalOperationBusy }

    var body: some View {
        LedgerUIFormPage(style: .banded, refresh: { await reload() }, sections: sections)
        .overlay {
            if busy {
                ProgressView("正在处理备份")
                    .tint(BalancedPalette.fill)
                    .balancedFont(size: LedgerType.note)
                    .padding(16)
                    .background(BalancedPalette.page)
            }
        }
        .navigationTitle("备份与恢复")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case let .success(url):
                do {
                    folder = try LedgerBackupFolder.select(url)
                    error = nil
                    Task { await reload() }
                } catch { self.error = error.localizedDescription }
            case let .failure(error): self.error = error.localizedDescription
            }
        }
        .confirmationDialog(selected.map(dialogTitle) ?? "", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), titleVisibility: .visible, presenting: selected) { entry in
            Button("恢复为新账本") { Task { await restoreAsNew(entry) } }
            Button("替换当前账本", role: .destructive) { Task { await restoreCurrent(entry) } }
                .disabled(session.isReadOnlyLedger)
        } message: { _ in
            Text("恢复为新账本不会改动当前账本。替换会先把“\(session.localLedgerName)”的当前内容备份到同一文件夹，再用所选备份替换全部文件。")
        }
        .privacySensitive()
    }

    // MARK: The page's sections

    private var sections: [LedgerUIFormSection] {
        var sections = [LedgerUIFormSection(
            id: "summary",
            footer: String(localized: "备份是整个账本目录的完整快照，保存为单个 .ledgerbackup 文件。建议在“文件”中选择 iCloud 云盘里的文件夹，由 iCloud 负责上传和多设备可见。"),
            items: [.content(id: "summary", LedgerUIFormKeys(pairs: [
                .init(label: String(localized: "账本"), value: session.localLedgerName),
                .init(label: String(localized: "备份文件夹"), value: folder?.displayName ?? String(localized: "未选择")),
                .init(label: String(localized: "自动备份"), value: folder == nil ? "—" : (automatic ? String(localized: "每天一次") : String(localized: "已关闭"))),
                .init(label: String(localized: "最近备份"), value: lastBackup.map(Self.time) ?? String(localized: "暂无")),
            ], insets: NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 18, trailing: 20)))])]
        if let error {
            sections.append(LedgerUIFormSection(id: "error", items: [
                .content(id: "error", LedgerUIFormWords(text: error, token: .expense, selectable: true), ruled: true),
            ], ground: .systemBackground))
        } else if let notice {
            sections.append(LedgerUIFormSection(id: "notice", items: [
                .content(id: "notice", LedgerUIFormWords(text: notice, token: .secondary), ruled: true),
            ], ground: .systemBackground))
        }
        sections.append(actionSection)
        if folder != nil {
            sections.append(backupSection("own", title: String(localized: "本账本的备份"), entries: ownBackups, empty: String(localized: "还没有备份")))
            if !otherBackups.isEmpty {
                sections.append(backupSection("other", title: String(localized: "其他账本或设备的备份"), entries: otherBackups, empty: nil))
            }
        }
        sections.append(LedgerUIFormSection(id: "about", items: [.content(id: "about", LedgerUIFormWords(
            text: String(localized: "iCloud 云盘中的备份未做额外加密；开启 iCloud 高级数据保护后由 Apple 端到端加密。恢复前会先备份当前账本，恢复内容需通过完整账本校验才会生效。已连接 Git 的账本恢复后会作为一次本地修改同步到远端；若远端同时有修改，会进入现有的冲突处理。"),
            insets: Self.edgeToEdge, least: 52 + 1 / 3))]))
        return sections
    }

    private static let edgeToEdge = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)

    private static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: LedgerLocale.current))
    }

    private var actionSection: LedgerUIFormSection {
        var items: [LedgerUIFormItem] = [.content(id: "choose", LedgerUIFormButtons(buttons: [.init(
            id: "local-backup-choose-folder", title: folder == nil ? String(localized: "选择备份文件夹") : String(localized: "更换备份文件夹"),
            variant: folder == nil ? .primary : .quiet, held: held, tap: LedgerUIFormAction { _ in choosingFolder = true })]))]
        if folder != nil {
            items.append(.content(id: "now", LedgerUIFormButtons(buttons: [.init(
                id: "local-backup-now", title: String(localized: "立即备份"), held: held,
                tap: LedgerUIFormAction { _ in Task { await backupNow() } })])))
            items.append(.row(LedgerUIFormRow(
                id: "local-backup-automatic", title: String(localized: "自动备份"), end: .toggle(automatic), enabled: !held,
                set: LedgerUIFormAction { enabled in
                    automatic = enabled
                    if let ledgerID { LedgerBackupFolder.setAutomatic(enabled, for: ledgerID) }
                }, ruled: false, least: 61)))
        }
        return LedgerUIFormSection(id: "actions", footer: String(localized: "自动备份在打开并解锁账本时运行，每天最多一次；内容未变化时不会重复写入。每个账本保留最近 30 份。"),
                                   items: items)
    }

    private func backupSection(_ id: String, title: String, entries: [LedgerBackupEntry], empty: String?) -> LedgerUIFormSection {
        var items: [LedgerUIFormItem] = []
        if entries.isEmpty, let empty {
            items.append(.content(id: "\(id)-empty", LedgerUIFormWords(text: empty, insets: Self.edgeToEdge, least: 52 + 1 / 3)))
        }
        for entry in entries {
            items.append(.content(id: "\(id)-\(entry.id)", LedgerUIFormEntry(
                title: Self.time(entry.createdAt),
                detail: entry.ledgerID == ledgerID ? entry.digestPrefix : "\(entry.ledgerName) · \(entry.digestPrefix)", monoDetail: true,
                value: entry.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) },
                enabled: !held, tap: LedgerUIFormAction { selected = entry })))
        }
        return LedgerUIFormSection(id: id, header: title, items: items)
    }

    private func dialogTitle(_ entry: LedgerBackupEntry) -> String {
        "\(entry.ledgerName) · \(Self.time(entry.createdAt))"
    }

    private func reload() async {
        folder = LedgerBackupFolder.current
        if let ledgerID {
            automatic = LedgerBackupFolder.automaticEnabled(for: ledgerID)
            lastBackup = LedgerBackupFolder.lastBackup(for: ledgerID)
        }
        guard folder != nil else { backups = []; return }
        do {
            backups = try await session.listLedgerBackups()
            if let newest = ownBackups.first?.createdAt, lastBackup.map({ newest > $0 }) ?? true { lastBackup = newest }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func backupNow() async {
        busy = true
        defer { busy = false }
        do {
            switch try await session.backupCurrentLocalLedger() {
            case .created: notice = String(localized: "已备份到“\(folder?.displayName ?? "")”")
            case .unchanged: notice = String(localized: "账本内容与已有备份相同，无需重复备份")
            }
            error = nil
            await reload()
        } catch { self.error = error.localizedDescription }
    }

    private func restoreCurrent(_ entry: LedgerBackupEntry) async {
        busy = true
        defer { busy = false }
        do {
            try await session.restoreCurrentLocalLedger(from: entry)
            notice = String(localized: "已恢复 \(dialogTitle(entry))")
            error = nil
            await reload()
        } catch { self.error = error.localizedDescription; await reload() }
    }

    private func restoreAsNew(_ entry: LedgerBackupEntry) async {
        busy = true
        defer { busy = false }
        await session.restoreLedgerBackupAsNew(entry)
        if let message = session.errorMessage { error = message }
    }
}
