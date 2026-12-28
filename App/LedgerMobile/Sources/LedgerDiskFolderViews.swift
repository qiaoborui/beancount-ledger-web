import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Finder and editor hand-offs for a ledger linked to a Beancount folder on
/// disk (`LocalDiskFolderConfiguration`). Mac Catalyst has no AppKit, so
/// Finder is reached through `NSWorkspace` by name when it is there, and
/// through opening the enclosing folder otherwise.
@MainActor
enum LedgerDiskFolderActions {
    /// Shows `url` selected in a Finder window; a folder opens as itself.
    static func revealInFinder(_ url: URL) {
        #if targetEnvironment(macCatalyst)
        // A class object is an NSObject too, so KVC reaches +sharedWorkspace.
        let workspaceClass = NSClassFromString("NSWorkspace").map { $0 as AnyObject } as? NSObject
        if let workspace = workspaceClass?.value(forKey: "sharedWorkspace") as? NSObject {
            let selector = NSSelectorFromString("activateFileViewerSelectingURLs:")
            if workspace.responds(to: selector) {
                _ = workspace.perform(selector, with: [url] as NSArray)
                return
            }
        }
        #endif
        let folder = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        UIApplication.shared.open(folder)
    }

    /// Opens a ledger file at `line` with the editor URL template from
    /// settings, else with the file's default app, else shows it in Finder.
    static func openInEditor(_ fileURL: URL, line: Int?) async {
        let template = UserDefaults.standard.string(forKey: LedgerEditorURLTemplate.defaultsKey) ?? ""
        if let url = LedgerEditorURLTemplate.expand(template, path: fileURL.path, line: line),
           await UIApplication.shared.open(url) {
            return
        }
        if await UIApplication.shared.open(fileURL) { return }
        revealInFinder(fileURL)
    }

    /// `LedgerDiskFolderSourceMenuItems` for a UIKit menu: none off a Mac or
    /// without a linked folder.
    static func sourceMenuItems(_ source: TransactionSource, session: LedgerSession) -> [UIMenuElement] {
        #if targetEnvironment(macCatalyst)
        guard session.localDiskFolderConfiguration != nil, let url = session.localDiskFileURL(for: source.file) else { return [] }
        let edit = UIAction(title: String(localized: "用编辑器打开"),
                            image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { _ in
            Task { await openInEditor(url, line: source.line) }
        }
        edit.accessibilityIdentifier = "transaction-open-in-editor"
        let reveal = UIAction(title: String(localized: "在 Finder 中显示"), image: UIImage(systemName: "folder")) { _ in
            revealInFinder(url)
        }
        reveal.accessibilityIdentifier = "transaction-reveal-in-finder"
        return [edit, reveal]
        #else
        return []
        #endif
    }
}

/// 在 Finder 中显示 and 用编辑器打开 for one transaction's source line. Shown
/// on a Mac only, and only for a ledger linked to a folder on disk.
struct LedgerDiskFolderSourceMenuItems: View {
    @EnvironmentObject private var session: LedgerSession
    let source: TransactionSource

    var body: some View {
        #if targetEnvironment(macCatalyst)
        if session.localDiskFolderConfiguration != nil, let url = session.localDiskFileURL(for: source.file) {
            Button("用编辑器打开", systemImage: "chevron.left.forwardslash.chevron.right") {
                Task { await LedgerDiskFolderActions.openInEditor(url, line: source.line) }
            }
            .accessibilityIdentifier("transaction-open-in-editor")
            Button("在 Finder 中显示", systemImage: "folder") {
                LedgerDiskFolderActions.revealInFinder(url)
            }
            .accessibilityIdentifier("transaction-reveal-in-finder")
        }
        #endif
    }
}

/// The linked folder's lasting problems (an external edit that fails
/// validation, a conflict, a folder that went away) as a toast with the
/// first `file:line` one click from the editor. A successful reload is only
/// a passing save-style toast.
struct LedgerDiskFolderNoticeOverlay: View {
    @EnvironmentObject private var session: LedgerSession

    private var toast: LedgerToast? {
        guard let notice = session.diskFolderNotice, notice.needsAttention, session.phase == .ready else { return nil }
        return LedgerToast(message: notice.message, action: editorAction(notice))
    }

    var body: some View {
        LedgerShellToastFoot {
            LedgerToastStage(toast: toast, identifier: "disk-folder-notice", close: session.dismissDiskFolderNotice)
        }
        .allowsHitTesting(toast != nil)
        .onChange(of: session.diskFolderNotice) { _, notice in
            if let notice, notice.kind == .reloaded { LedgerSaveNotices.post(notice.message) }
        }
    }

    private func editorAction(_ notice: LedgerDiskFolderNotice) -> LedgerToast.Action? {
        #if targetEnvironment(macCatalyst)
        guard let first = notice.locations.first, let url = session.localDiskFileURL(for: first.file) else { return nil }
        return LedgerToast.Action(title: String(localized: "用编辑器打开 \(first.file):\(first.line)")) {
            Task { await LedgerDiskFolderActions.openInEditor(url, line: first.line) }
        }
        #else
        return nil
        #endif
    }
}

/// Storage settings for a linked Beancount folder: link an empty folder,
/// show it in Finder, reload, pick the editor, unlink.
struct LocalDiskFolderSettingsSection: View {
    @EnvironmentObject private var session: LedgerSession
    @AppStorage(LedgerEditorURLTemplate.defaultsKey) private var editorTemplate = ""
    @State private var choosingFolder = false
    @State private var confirmingUnlink = false
    @State private var error: String?
    @State private var busy = false
    @State private var editingCustomTemplate = false

    private var isCustomTemplate: Bool {
        editingCustomTemplate || !LedgerEditorURLTemplate.presets.contains { $0.template == editorTemplate }
    }

    var body: some View {
        Section {
            if let disk = session.localDiskFolderConfiguration {
                Text(disk.path)
                    .balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.ink)
                    .textSelection(.enabled)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                if let notice = session.diskFolderNotice {
                    Text(notice.message)
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(notice.needsAttention ? BalancedPalette.expense : BalancedPalette.secondary)
                        .textSelection(.enabled)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                Button("在 Finder 中显示") {
                    if let url = session.localDiskFolderURL() { LedgerDiskFolderActions.revealInFinder(url) }
                }
                .buttonStyle(.balanced(.outline))
                .accessibilityIdentifier("disk-folder-reveal")
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                Button("立即从磁盘重新载入") {
                    if let id = session.currentLocalLedgerDescriptor?.id {
                        Task { await session.reloadFromDiskFolder(ledgerID: id) }
                    }
                }
                .buttonStyle(.balanced(.quiet))
                .accessibilityIdentifier("disk-folder-reload")
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                editorPicker
                Button("取消关联文件夹") { confirmingUnlink = true }
                    .buttonStyle(.balanced(.quiet))
                    .accessibilityIdentifier("disk-folder-unlink")
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            } else {
                Button("关联磁盘上的空文件夹…") { choosingFolder = true }
                    .buttonStyle(.balanced(.outline))
                    .accessibilityIdentifier("disk-folder-link")
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                        switch result {
                        case let .success(url): Task { await link(url) }
                        case let .failure(error): self.error = error.localizedDescription
                        }
                    }
            }
            if let error {
                Text(error).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense).textSelection(.enabled)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        } header: {
            TerminalSectionLabel(text: String(localized: "磁盘文件夹")).listRowBackground(BalancedPalette.page)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
        } footer: {
            Text(session.localDiskFolderConfiguration == nil
                 ? String(localized: "账本的文件会写进这个文件夹，之后可以同时用 VS Code、Vim 等编辑器修改。在外部保存后，App 会校验并自动重新载入；两边改了同一个文件时，不会互相覆盖。")
                 : String(localized: "文件夹是账本的来源。外部编辑器保存后自动校验并重新载入，校验不通过时账本保持上一版；App 里的修改会写回对应文件。"))
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .listRowBackground(BalancedPalette.page)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
        }
        .disabled(busy)
        .confirmationDialog("取消关联这个文件夹？", isPresented: $confirmingUnlink, titleVisibility: .visible) {
            Button("保留账本和文件夹，停止同步") { Task { await unlink() } }
        } message: { Text("文件夹里的文件保持原状，账本改为只存在本机。") }
    }

    @ViewBuilder
    private var editorPicker: some View {
        Picker("用编辑器打开", selection: Binding(
            get: { isCustomTemplate ? "custom" : editorTemplate },
            set: { value in
                editingCustomTemplate = value == "custom"
                if value != "custom" { editorTemplate = value }
            }
        )) {
            ForEach(LedgerEditorURLTemplate.presets) { preset in
                Text(preset.name).tag(preset.template)
            }
            Text("自定义 URL").tag("custom")
        }
        .balancedFont(size: LedgerType.body)
        .accessibilityIdentifier("disk-folder-editor")
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
        if isCustomTemplate {
            VStack(alignment: .leading, spacing: 4) {
                TextField("myeditor://open?path={path}&line={line}", text: $editorTemplate)
                    .balancedMono(size: LedgerType.note)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Text(LedgerEditorURLTemplate.isValid(editorTemplate)
                     ? String(localized: "可用 {path}、{line}、{column} 和 {url}。")
                     : String(localized: "这个模板生成不了有效的链接。"))
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(LedgerEditorURLTemplate.isValid(editorTemplate) ? BalancedPalette.meta : BalancedPalette.expense)
            }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
    }

    private func link(_ url: URL) async {
        busy = true
        defer { busy = false }
        do {
            try await session.linkLocalDiskFolder(url)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func unlink() async {
        busy = true
        defer { busy = false }
        do {
            try await session.unlinkLocalDiskFolder()
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
