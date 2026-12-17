import CryptoKit
import Foundation

/// A ledger whose source of truth is a plain Beancount folder on disk, edited
/// side by side with an external editor (VS Code, Vim, Zed, …). The app keeps
/// its usual private, validated generations as a mirror of that folder:
/// external edits are imported as a new generation after the normal
/// validation, and the app's own commits are written back file by file.
///
/// Unlike `LocalFolderSyncConfiguration` there is no snapshot layout: the
/// folder holds the ledger's files exactly as an editor sees them.
struct LocalDiskFolderConfiguration: Codable, Equatable, Hashable, Sendable {
    /// Names the sync state of this link (`DiskFolderLocalStorage`).
    let id: UUID
    /// Security-scoped bookmark to the folder (`DiskFolderLocation.makeBookmark`).
    let bookmark: Data
    let folderName: String
    /// The folder's path when the link was made, for display and as a
    /// fallback when the bookmark no longer resolves.
    let path: String
}

/// Which files in the folder belong to the ledger. Hidden items (`.git`,
/// `.vscode`, `.DS_Store`, Vim's `.x.swp`) and editor scratch files never
/// enter the ledger, and the app never writes or deletes them.
enum DiskFolderPaths {
    static let ignoredDirectories: Set<String> = ["node_modules", "__pycache__"]

    static func isTracked(_ relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for component in components {
            if component.isEmpty || component == "." || component == ".." || component.hasPrefix(".") { return false }
            if ignoredDirectories.contains(String(component)) { return false }
        }
        guard let name = components.last.map(String.init) else { return false }
        // Vim probes a directory by creating "4913"; Emacs autosaves as #name#.
        if name == "4913" || (name.hasPrefix("#") && name.hasSuffix("#")) { return false }
        for suffix in ["~", ".swp", ".swo", ".swx", ".tmp", ".crswap", ".orig", ".rej"] where name.hasSuffix(suffix) {
            return false
        }
        return true
    }

    /// A transaction's `source.file` as a path inside the folder. Local
    /// engines report paths relative to the workspace; an absolute path into
    /// a generation is cut at its `workspace/` directory.
    static func relativeSourcePath(_ file: String) -> String? {
        var path = file
        if path.hasPrefix("/") {
            guard let range = path.range(of: "/workspace/", options: .backwards) else { return nil }
            path = String(path[range.upperBound...])
        }
        guard !path.isEmpty, !path.contains("\0"), !path.contains("\\") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return path
    }

    /// The ledger's entry file among the folder's tracked files: `main.bean`
    /// or `ledger.bean` when present, else the only `.bean` file at the top
    /// level. Nil when the choice is not obvious.
    static func entrypoint(among paths: [String]) -> String? {
        let set = Set(paths)
        for candidate in ["main.bean", "ledger.bean"] where set.contains(candidate) {
            return candidate
        }
        let topLevel = paths.filter { !$0.contains("/") && $0.hasSuffix(".bean") }
        return topLevel.count == 1 ? topLevel[0] : nil
    }
}

/// Three-way decisions between the folder (`disk`), the app's committed
/// generation (`local`) and the content both last agreed on (`base`). Values
/// are content digests; a missing key is a missing file.
enum DiskFolderReconcile {
    struct Plan: Equatable, Sendable {
        /// Changed by the app only: write to (or delete from) the folder.
        var toExport: [String] = []
        /// Changed in the folder only: bring into a new generation.
        var toImport: [String] = []
        /// Changed on both sides to different content: never overwritten.
        var conflicts: [String] = []
        /// Already equal on both sides; the base just records it.
        var settled: [String] = []

        var isQuiet: Bool { toExport.isEmpty && toImport.isEmpty && conflicts.isEmpty }
    }

    static func plan(base: [String: String], local: [String: String], disk: [String: String]) -> Plan {
        var plan = Plan()
        let paths = Set(base.keys).union(local.keys).union(disk.keys).sorted()
        for path in paths {
            let b = base[path], l = local[path], d = disk[path]
            if l == d {
                if b != l { plan.settled.append(path) }
            } else if l == b {
                plan.toImport.append(path)
            } else if d == b {
                plan.toExport.append(path)
            } else {
                plan.conflicts.append(path)
            }
        }
        return plan
    }

    /// The base after resolving `paths` in favour of one side: keeping the
    /// app's version makes the folder's content the base (so the app's side
    /// exports); keeping the folder's makes the app's content the base (so the
    /// folder's side imports).
    static func resolving(_ paths: [String], keepingLocal: Bool, base: [String: String],
                          local: [String: String], disk: [String: String]) -> [String: String] {
        var base = base
        for path in paths {
            base[path] = keepingLocal ? disk[path] : local[path]
        }
        return base
    }
}

/// Content digests and cheap change stamps for files.
enum DiskFolderDigest {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Size, inode and nanosecond times: equal stamps mean the file was not
    /// written in between (`PosixStat.isUnchanged`).
    struct Stamp: Equatable, Hashable, Sendable {
        let size: Int
        let inode: UInt64
        let modifiedNanos: Int64
        let changedNanos: Int64

        init(_ stat: PosixStat) {
            size = stat.size
            inode = stat.inode
            modifiedNanos = stat.modifiedNanos
            changedNanos = stat.changedNanos
        }

        init(size: Int, inode: UInt64, modifiedNanos: Int64, changedNanos: Int64) {
            self.size = size
            self.inode = inode
            self.modifiedNanos = modifiedNanos
            self.changedNanos = changedNanos
        }
    }

    /// Tracked regular files under `folder` with their stamps. Symbolic links
    /// and hidden items are skipped. An iCloud placeholder (`.name.icloud`) of
    /// a tracked file throws `notDownloaded` instead of reading as a deleted
    /// file, and asks iCloud for it. Throws `treeLimitExceeded` beyond `limit`.
    static func stamps(in folder: URL, limit: Int = 10_000) throws -> [String: Stamp] {
        let root = folder.standardizedFileURL
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
            options: [.skipsPackageDescendants]) else { return [:] }
        var result: [String: Stamp] = [:]
        var placeholders: [String] = []
        // The enumerator may spell /var as /private/var, or the other way round.
        let base = root.path.hasSuffix("/") ? String(root.path.dropLast()) : root.path
        let prefixes = [base, base.hasPrefix("/private/") ? String(base.dropFirst("/private".count)) : "/private" + base]
            .map { $0 + "/" }
        while let url = enumerator.nextObject() as? URL {
            let path = url.standardizedFileURL.path
            guard let prefix = prefixes.first(where: { path.hasPrefix($0) }) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            let name = url.lastPathComponent
            guard let stat = try? PosixStat.at(url) else { continue }
            if stat.isDirectory {
                if name.hasPrefix(".") || DiskFolderPaths.ignoredDirectories.contains(name) { enumerator.skipDescendants() }
                continue
            }
            if name.hasPrefix("."), name.hasSuffix(".icloud"), stat.isRegularFile {
                let real = String(name.dropFirst().dropLast(".icloud".count))
                let directory = (relative as NSString).deletingLastPathComponent
                let realPath = directory.isEmpty ? real : directory + "/" + real
                if DiskFolderPaths.isTracked(realPath) {
                    placeholders.append(realPath)
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url.deletingLastPathComponent().appendingPathComponent(real))
                }
                continue
            }
            guard stat.isRegularFile, DiskFolderPaths.isTracked(relative) else { continue }
            result[relative] = Stamp(stat)
            if result.count > limit { throw LocalStorageError.treeLimitExceeded }
        }
        if let first = placeholders.sorted().first { throw DiskFolderError.notDownloaded(first) }
        return result
    }
}

/// Turns a burst of file events into one reload. Every event pushes the
/// deadline to `quietInterval` after it, but never past `maximumDelay` after
/// the first pending event, so a long save storm still reloads. Events that
/// arrive while the app writes to the folder itself are not dropped: they
/// wait until the suppression ends, so an external edit made in that window
/// still gets its reload, and the app's own writes cost one quiet check.
struct DiskChangeDebouncer: Equatable, Sendable {
    var quietInterval: TimeInterval = 0.35
    var maximumDelay: TimeInterval = 2
    private(set) var firstPending: Date?
    private(set) var lastEvent: Date?
    private(set) var suppressedUntil: Date?

    init(quietInterval: TimeInterval = 0.35, maximumDelay: TimeInterval = 2) {
        self.quietInterval = quietInterval
        self.maximumDelay = maximumDelay
    }

    var hasPending: Bool { firstPending != nil }

    mutating func record(at date: Date) {
        if firstPending == nil { firstPending = date }
        lastEvent = date
    }

    mutating func suppress(until date: Date) {
        suppressedUntil = max(suppressedUntil ?? .distantPast, date)
    }

    /// When the pending events should be handled; nil with nothing pending.
    var deadline: Date? {
        guard let firstPending, let lastEvent else { return nil }
        let settled = min(lastEvent.addingTimeInterval(quietInterval), firstPending.addingTimeInterval(maximumDelay))
        if let suppressedUntil, suppressedUntil > settled { return suppressedUntil }
        return settled
    }

    /// True, and clears the pending events, once `now` reaches the deadline.
    mutating func fire(at now: Date) -> Bool {
        guard let deadline, now >= deadline else { return false }
        firstPending = nil
        lastEvent = nil
        if let suppressedUntil, suppressedUntil <= now { self.suppressedUntil = nil }
        return true
    }
}

/// Opens a ledger file in an external editor at a line. The template is a URL
/// with `{path}` (the file's absolute path, percent-encoded), `{line}` and
/// `{column}`; `{url}` is the whole `file://` URL. An empty template opens the
/// file with the system's default app.
enum LedgerEditorURLTemplate {
    static let defaultsKey = "ledger.disk-folder.editor-url-template"

    struct Preset: Identifiable, Equatable, Sendable {
        var id: String { template }
        let name: String
        let template: String
    }

    static let presets: [Preset] = [
        Preset(name: String(localized: "系统默认应用"), template: ""),
        Preset(name: "VS Code", template: "vscode://file/{path}:{line}:{column}"),
        Preset(name: "Cursor", template: "cursor://file/{path}:{line}:{column}"),
        Preset(name: "Zed", template: "zed://file/{path}:{line}:{column}"),
        Preset(name: "Sublime Text", template: "subl://open?url={url}&line={line}"),
    ]

    /// Characters left as they are in `{path}`: path separators and unreserved
    /// characters. Everything else, `&`, `?`, `#`, spaces and non-ASCII, is encoded.
    private static let pathAllowed = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
    private static let queryValueAllowed = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/:")

    /// The editor URL, or nil when the template is empty or does not make a
    /// URL with a scheme. Plain web URLs are refused so a file path never
    /// leaves the computer.
    static func expand(_ template: String, path: String, line: Int?, column: Int? = nil) -> URL? {
        let template = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !template.isEmpty, path.hasPrefix("/") else { return nil }
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? path
        let fileURL = URL(fileURLWithPath: path).absoluteString
        let encodedURL = fileURL.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? fileURL
        // `vscode://file/{path}` with an absolute path would read `file//Users/…`.
        var text = template.replacingOccurrences(of: "/{path}", with: "{path}")
        if line == nil {
            // `…{path}:{line}:{column}` opens the file itself without a line.
            text = text.replacingOccurrences(of: ":{line}:{column}", with: "")
            text = text.replacingOccurrences(of: ":{line}", with: "")
        }
        if column == nil { text = text.replacingOccurrences(of: ":{column}", with: "") }
        text = text.replacingOccurrences(of: "{path}", with: encodedPath)
            .replacingOccurrences(of: "{url}", with: encodedURL)
            .replacingOccurrences(of: "{line}", with: String(max(1, line ?? 1)))
            .replacingOccurrences(of: "{column}", with: String(max(1, column ?? 1)))
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), !scheme.isEmpty,
              scheme != "http", scheme != "https", scheme != "javascript" else { return nil }
        return url
    }

    /// Whether `template` is empty (default app) or expands for a sample file.
    static func isValid(_ template: String) -> Bool {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || expand(trimmed, path: "/tmp/ledger/main.bean", line: 1) != nil
    }
}

/// Validation messages name files by their path inside the staging copy the
/// validator ran on; the folder's user knows them by their relative path.
enum DiskFolderMessages {
    static func relativize(_ message: String, root: URL) -> String {
        var message = message
        let paths = Set([root.path, root.standardizedFileURL.path, root.resolvingSymlinksInPath().path].flatMap { path in
            path.hasPrefix("/private/") ? [path, String(path.dropFirst("/private".count))] : [path, "/private" + path]
        })
        for path in paths.sorted(by: { $0.count > $1.count }) {
            message = message.replacingOccurrences(of: path + "/", with: "")
        }
        return message
    }

    /// `file:line` locations at the start of validation lines, for display.
    static func locations(in message: String) -> [DiskFolderSourceLocation] {
        message.split(separator: "\n").compactMap { line in
            guard let space = line.firstIndex(of: " ") else { return nil }
            let head = line[..<space]
            guard let colon = head.lastIndex(of: ":"), colon > head.startIndex,
                  let number = Int(head[head.index(after: colon)...]) else { return nil }
            return DiskFolderSourceLocation(file: String(head[..<colon]), line: number)
        }
    }

    /// Names a few files, then counts the rest.
    static func fileList(_ paths: [String], limit: Int = 3) -> String {
        let shown = paths.prefix(limit).joined(separator: String(localized: "、"))
        return paths.count > limit ? String(localized: "\(shown) 等 \(paths.count) 个文件") : shown
    }
}

struct DiskFolderSourceLocation: Hashable, Sendable {
    let file: String
    let line: Int
}

/// The quiet line the app shows about its linked Beancount folder.
struct LedgerDiskFolderNotice: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// External edits were validated and are now the ledger.
        case reloaded
        /// An external edit fails validation; the ledger stays on its last valid version.
        case invalid
        /// The same file changed in the folder and in the app.
        case conflict
        /// The folder cannot be read.
        case unavailable
    }

    let kind: Kind
    let message: String
    let date: Date

    var locations: [DiskFolderSourceLocation] { kind == .invalid ? DiskFolderMessages.locations(in: message) : [] }
    var needsAttention: Bool { kind != .reloaded }

    /// Nil when the pass changed nothing worth saying (the app's own writes).
    static func make(imported: [String], conflicts: [String], failure: String?, at date: Date) -> LedgerDiskFolderNotice? {
        if let failure {
            return LedgerDiskFolderNotice(kind: .invalid, message: failure, date: date)
        }
        if !conflicts.isEmpty {
            return LedgerDiskFolderNotice(kind: .conflict, message: String(localized:
                "\(DiskFolderMessages.fileList(conflicts)) 在磁盘和 App 里都改过，App 暂不写入。请在“存储与同步”里选择保留哪一边。"),
                date: date)
        }
        if !imported.isEmpty {
            return LedgerDiskFolderNotice(kind: .reloaded,
                message: String(localized: "已从磁盘重新载入：\(DiskFolderMessages.fileList(imported))"), date: date)
        }
        return nil
    }
}
