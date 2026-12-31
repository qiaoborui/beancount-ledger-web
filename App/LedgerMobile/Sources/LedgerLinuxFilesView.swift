#if os(iOS)
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// 文件 — the built-in Linux's file system, browsed from the App. The guest's
/// /root is an ordinary folder (Application Support/Linux/home) mounted into
/// the machine, so it is listed directly, booted or not. Everything else lives
/// in the machine's disk image and is listed, read and changed through the
/// running machine, which this boots when such a folder is opened.
///
/// Symbolic links are shown with their target and never followed.
struct LedgerLinuxFilesView: View {
    /// The guest path, "/" for the root.
    var path: String = "/root"

    @State private var entries: [Entry] = []
    @State private var error: String?
    @State private var loading = true
    @State private var preview: URL?
    @State private var importing = false
    @State private var naming = false
    @State private var newName = ""
    @State private var deleting: Entry?
    @State private var opened: Entry?
    /// Handed on to the folders pushed from here, so they keep this page's bar.
    @Environment(\.ledgerBarlessPush) private var barless

    struct Entry: Identifiable, Hashable {
        enum Kind { case folder, file, link(String), other }
        let name: String
        /// The file on the host, for /root and below; nil inside the disk image.
        let url: URL?
        let guestPath: String
        let kind: Kind
        let size: Int64
        let modified: Date?
        var id: String { name }

        static func == (a: Entry, b: Entry) -> Bool { a.name == b.name }
        func hash(into hasher: inout Hasher) { hasher.combine(name) }
    }

    private var machine: LedgerLinuxMachine { .shared }
    /// The host folder for this path, when it is /root or below it.
    private var directory: URL? { Self.hostDirectory(for: path) }

    private nonisolated static func hostDirectory(for path: String) -> URL? {
        let home = LedgerLinuxMachine.shared.home
        if path == "/root" { return home }
        guard path.hasPrefix("/root/") else { return nil }
        return home.appendingPathComponent(String(path.dropFirst("/root/".count)), isDirectory: true)
    }

    var body: some View {
        LedgerLinuxInstallGate { files }
    }

    private var files: some View {
        LedgerUIFormPage(style: style, refresh: { await load() }, sections: sections)
        .ledgerToast($error)
        .ledgerSubpageChrome(path == "/" ? "/" : (path as NSString).lastPathComponent, actions: AnyView(
            Menu {
                Button("导入文件", systemImage: "square.and.arrow.down") { importing = true }
                Button("新建文件夹", systemImage: "folder.badge.plus") {
                    newName = ""
                    naming = true
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18))
                    .foregroundStyle(BalancedPalette.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多")
            .accessibilityIdentifier("ledger-linux-files-menu")
        ))
        .quickLookPreview($preview)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importFiles(urls)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .alert("新建文件夹", isPresented: $naming) {
            TextField("名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("创建") { createFolder() }
        }
        .confirmationDialog(deleting.map { String(localized: "删除“\($0.name)”？") } ?? "", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let deleting { remove(deleting) }
                deleting = nil
            }
        } message: {
            Text("从内置 Linux 里删除，不能撤销。")
        }
        .navigationDestination(item: $opened) { folder in
            LedgerLinuxFilesView(path: child(folder.name))
                .environment(\.ledgerBarlessPush, barless)
        }
        .task(id: path) { await load() }
    }

    /// The system's cards, on the page's ground where the bar is the app's.
    private var style: LedgerUIFormStyle {
        var style = LedgerUIFormStyle.system
        style.paper = barless
        style.leastRow = 52 + 1 / 3
        style.leastTap = style.leastRow
        style.pad = 15
        style.top = 35
        style.footerPad = 6 + 1 / 3
        return style
    }

    private var sections: [LedgerUIFormSection] {
        var sections: [LedgerUIFormSection] = []
        if !loading, entries.isEmpty, error == nil {
            sections.append(LedgerUIFormSection(id: "empty", items: [
                .row(LedgerUIFormRow(id: "ledger-linux-files-empty", title: String(localized: "空文件夹"), token: .meta)),
            ]))
        }
        let footer = path == "/root" ? String(localized: "这是内置 Linux 里的 /root，终端打开时就在这里。导入的文件放进当前文件夹。") : nil
        if !entries.isEmpty || footer != nil {
            sections.append(LedgerUIFormSection(id: "files", footer: footer, items: entries.map { .row(row($0)) }, footStyle: .body))
        }
        return sections
    }

    private func row(_ entry: Entry) -> LedgerUIFormRow {
        var row = LedgerUIFormRow(id: "ledger-linux-file-\(entry.name)", title: entry.name, delete: LedgerUIFormAction { deleting = entry },
                                  holds: true, labelled: true, stock: true, tinted: true)
        switch entry.kind {
        case .folder:
            row.icon = "folder"
            row.end = .disclosure
            row.tap = LedgerUIFormAction { opened = entry }
        case .file:
            row.icon = "doc"
            row.value = ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
            row.share = entry.url
            row.tap = LedgerUIFormAction { open(entry) }
        case .link(let target):
            row.icon = "arrow.turn.down.right"
            row.value = target
            row.brief = true
        case .other:
            row.icon = "questionmark.square"
            row.token = .meta
        }
        return row
    }

    private func child(_ name: String) -> String {
        path == "/" ? "/" + name : path + "/" + name
    }

    private func load() async {
        let path = path
        let installed = machine.isInstalled
        let result: Result<[Entry], Error> = await Task.detached(priority: .userInitiated) {
            do {
                if !installed { try LedgerLinuxMachine.shared.installIfNeeded() }
                if let directory = Self.hostDirectory(for: path) {
                    try FileManager.default.createDirectory(at: LedgerLinuxMachine.shared.home, withIntermediateDirectories: true)
                    return .success(try Self.list(directory, guestPath: path))
                }
                try LedgerLinuxMachine.shared.boot()
                return .success(try Self.listGuest(path))
            } catch {
                return .failure(error)
            }
        }.value
        loading = false
        switch result {
        case .success(let list):
            entries = list
        case .failure(let failure):
            entries = []
            error = failure.localizedDescription
        }
    }

    private nonisolated static func sorted(_ entries: [Entry]) -> [Entry] {
        entries.sorted { lhs, rhs in
            let lhsFolder: Bool
            if case .folder = lhs.kind { lhsFolder = true } else { lhsFolder = false }
            let rhsFolder: Bool
            if case .folder = rhs.kind { rhsFolder = true } else { rhsFolder = false }
            if lhsFolder != rhsFolder { return lhsFolder }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private nonisolated static func join(_ path: String, _ name: String) -> String {
        path == "/" ? "/" + name : path + "/" + name
    }

    /// Lists a host folder without following links: attributes are the link's own.
    private nonisolated static func list(_ directory: URL, guestPath: String) throws -> [Entry] {
        let manager = FileManager.default
        let names = try manager.contentsOfDirectory(atPath: directory.path)
        var entries: [Entry] = []
        for name in names {
            let url = directory.appendingPathComponent(name)
            guard let attributes = try? manager.attributesOfItem(atPath: url.path) else { continue }
            let type = attributes[.type] as? FileAttributeType
            let kind: Entry.Kind
            switch type {
            case .typeDirectory?: kind = .folder
            case .typeRegular?: kind = .file
            case .typeSymbolicLink?: kind = .link((try? manager.destinationOfSymbolicLink(atPath: url.path)) ?? "")
            default: kind = .other
            }
            entries.append(Entry(name: name, url: url, guestPath: join(guestPath, name), kind: kind,
                                 size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                                 modified: attributes[.modificationDate] as? Date))
        }
        return sorted(entries)
    }

    private nonisolated static func listGuest(_ path: String) throws -> [Entry] {
        #if canImport(SwiptermKit)
        let items = try LedgerLinuxEngine.listDirectory(path)
        return sorted(items.map { item in
            let kind: Entry.Kind
            switch item.mode & 0o170000 {
            case 0o040000: kind = .folder
            case 0o100000: kind = .file
            case 0o120000: kind = .link(item.linkTarget)
            default: kind = .other
            }
            return Entry(name: item.name, url: nil, guestPath: join(path, item.name), kind: kind,
                         size: item.size, modified: item.modified)
        })
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    /// Previews a file: on the host as it is, from the disk image as a copy.
    private func open(_ entry: Entry) {
        if let url = entry.url {
            preview = url
            return
        }
        let guestPath = entry.guestPath
        Task {
            let result: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    #if canImport(SwiptermKit)
                    let fileSystem = try LedgerLinuxEngine.fileSystem()
                    let data = try LedgerLinuxEngine.blocking { try await fileSystem.contents(of: guestPath) }
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("linux-preview-\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let copy = folder.appendingPathComponent((guestPath as NSString).lastPathComponent)
                    try data.write(to: copy)
                    return copy
                    #else
                    throw CocoaError(.featureUnsupported)
                    #endif
                }
            }.value
            switch result {
            case .success(let url): preview = url
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }

    private func importFiles(_ urls: [URL]) {
        let manager = FileManager.default
        var failures: [String] = []
        let existing = Set(entries.map(\.name))
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var name = url.lastPathComponent
            var counter = 2
            while existing.contains(name) || (directory.map { manager.fileExists(atPath: $0.appendingPathComponent(name).path) } ?? false) {
                let base = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension
                name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
                counter += 1
            }
            do {
                if let directory {
                    try manager.copyItem(at: url, to: directory.appendingPathComponent(name))
                } else {
                    try writeGuest(Self.join(path, name), contents: Data(contentsOf: url))
                }
            } catch {
                failures.append(url.lastPathComponent)
            }
        }
        if !failures.isEmpty {
            error = String(localized: "没能导入：\(failures.joined(separator: "、"))")
        }
        Task { await load() }
    }

    private func writeGuest(_ guestPath: String, contents: Data) throws {
        #if canImport(SwiptermKit)
        let fileSystem = try LedgerLinuxEngine.fileSystem()
        try LedgerLinuxEngine.blocking { try await fileSystem.writeFile(guestPath, contents: contents) }
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    private func createFolder() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return }
        do {
            if let directory {
                try FileManager.default.createDirectory(at: directory.appendingPathComponent(name, isDirectory: true),
                                                        withIntermediateDirectories: false)
            } else {
                #if canImport(SwiptermKit)
                let fileSystem = try LedgerLinuxEngine.fileSystem()
                let target = Self.join(path, name)
                try LedgerLinuxEngine.blocking { try await fileSystem.createDirectory(target, withIntermediateDirectories: false) }
                #endif
            }
        } catch {
            self.error = error.localizedDescription
        }
        Task { await load() }
    }

    private func remove(_ entry: Entry) {
        do {
            if let url = entry.url {
                try FileManager.default.removeItem(at: url)
            } else {
                #if canImport(SwiptermKit)
                let result = try LedgerLinuxEngine.capture("rm -rf -- \(LedgerLinuxEngine.quoted(entry.guestPath))")
                if result.exitCode != 0 { throw LedgerLinuxEngine.Failure(message: result.output) }
                #endif
            }
        } catch {
            self.error = error.localizedDescription
        }
        Task { await load() }
    }
}
#endif
