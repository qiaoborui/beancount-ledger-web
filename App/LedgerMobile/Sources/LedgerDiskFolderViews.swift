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
/// show it in Finder, reload, pick the editor, unlink. 存储与同步 shows
/// `section` among its own and keeps `dialogs` behind the page.
struct LocalDiskFolderSettings: DynamicProperty {
    @EnvironmentObject private var session: LedgerSession
    @AppStorage(LedgerEditorURLTemplate.defaultsKey) private var editorTemplate = ""
    @State private var choosingFolder = false
    @State private var confirmingUnlink = false
    @State private var error: String?
    @State private var busy = false
    @State private var editingCustomTemplate = false

    @MainActor init() {}
}

@MainActor
extension LocalDiskFolderSettings {
    private var isCustomTemplate: Bool {
        editingCustomTemplate || !LedgerEditorURLTemplate.presets.contains { $0.template == editorTemplate }
    }

    var dialogs: some View {
        Color.clear
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case let .success(url): Task { await link(url) }
                case let .failure(error): self.error = error.localizedDescription
                }
            }
            .confirmationDialog("取消关联这个文件夹？", isPresented: $confirmingUnlink, titleVisibility: .visible) {
                Button("保留账本和文件夹，停止同步") { Task { await unlink() } }
            } message: { Text("文件夹里的文件保持原状，账本改为只存在本机。") }
    }

    /// `held` while the page's own work runs.
    func section(held: Bool) -> LedgerUIFormSection {
        let held = held || busy
        var items: [LedgerUIFormItem] = []
        func button(_ id: String, _ title: String, _ variant: LedgerUIFormButtons.Variant, _ run: @escaping () -> Void) {
            items.append(.content(id: id, LedgerUIFormButtons(buttons: [
                .init(id: id, title: title, variant: variant, held: held, tap: LedgerUIFormAction { _ in run() }),
            ])))
        }
        if let disk = session.localDiskFolderConfiguration {
            items.append(.content(id: "disk-path", LedgerUIFormWords(text: disk.path, token: .ink, mono: true, selectable: true)))
            if let notice = session.diskFolderNotice {
                items.append(.content(id: "disk-notice", LedgerUIFormWords(
                    text: notice.message, token: notice.needsAttention ? .expense : .secondary, selectable: true)))
            }
            button("disk-folder-reveal", String(localized: "在 Finder 中显示"), .outline) {
                if let url = session.localDiskFolderURL() { LedgerDiskFolderActions.revealInFinder(url) }
            }
            button("disk-folder-reload", String(localized: "立即从磁盘重新载入"), .quiet) {
                if let id = session.currentLocalLedgerDescriptor?.id {
                    Task { await session.reloadFromDiskFolder(ledgerID: id) }
                }
            }
            items += editorItems(held: held)
            button("disk-folder-unlink", String(localized: "取消关联文件夹"), .quiet) { confirmingUnlink = true }
        } else {
            button("disk-folder-link", String(localized: "关联磁盘上的空文件夹…"), .outline) { choosingFolder = true }
        }
        if let error {
            items.append(.content(id: "disk-error", LedgerUIFormWords(text: error, token: .expense, selectable: true)))
        }
        return LedgerUIFormSection(
            id: "disk", header: String(localized: "磁盘文件夹"),
            footer: session.localDiskFolderConfiguration == nil
                ? String(localized: "账本的文件会写进这个文件夹，之后可以同时用 VS Code、Vim 等编辑器修改。在外部保存后，App 会校验并自动重新载入；两边改了同一个文件时，不会互相覆盖。")
                : String(localized: "文件夹是账本的来源。外部编辑器保存后自动校验并重新载入，校验不通过时账本保持上一版；App 里的修改会写回对应文件。"),
            items: items)
    }

    /// The presets, then a template of one's own.
    private func editorItems(held: Bool) -> [LedgerUIFormItem] {
        let presets = LedgerEditorURLTemplate.presets
        var items: [LedgerUIFormItem] = [.row(LedgerUIFormRow(
            id: "disk-folder-editor", title: String(localized: "用编辑器打开"),
            end: .picker(presets.map(\.name) + [String(localized: "自定义 URL")],
                         chosen: isCustomTemplate ? presets.count : presets.firstIndex { $0.template == editorTemplate } ?? 0),
            enabled: !held,
            choose: LedgerUIFormAction { index in
                editingCustomTemplate = index == presets.count
                if presets.indices.contains(index) { editorTemplate = presets[index].template }
            }, ruled: false))]
        if isCustomTemplate {
            let valid = LedgerEditorURLTemplate.isValid(editorTemplate)
            items.append(.content(id: "disk-folder-template", LedgerUIFormField(
                id: "disk-folder-template", placeholder: "myeditor://open?path={path}&line={line}", text: editorTemplate,
                kind: .code, mono: true, size: LedgerType.note, enabled: !held,
                insets: NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 2, trailing: 16),
                change: LedgerUIFormAction { editorTemplate = $0 })))
            items.append(.content(id: "disk-folder-template-note", LedgerUIFormWords(
                text: valid ? String(localized: "可用 {path}、{line}、{column} 和 {url}。") : String(localized: "这个模板生成不了有效的链接。"),
                token: valid ? .meta : .expense, insets: NSDirectionalEdgeInsets(top: 2, leading: 16, bottom: 15, trailing: 16))))
        }
        return items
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
