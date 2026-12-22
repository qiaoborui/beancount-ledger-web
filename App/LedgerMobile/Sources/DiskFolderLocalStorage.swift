import Foundation

/// Resolves a linked Beancount folder. Tests inject a plain directory.
struct DiskFolderLocation: Sendable {
    let resolve: @Sendable () throws -> URL

    static func directory(_ url: URL) -> DiskFolderLocation { DiskFolderLocation { url } }

    /// The bookmark first; the recorded path when the bookmark no longer
    /// resolves but the folder is still there (an unsandboxed Mac build).
    static func configured(_ configuration: LocalDiskFolderConfiguration) -> DiskFolderLocation {
        let bookmark = configuration.bookmark, path = configuration.path
        return DiskFolderLocation {
            var stale = false
            if !bookmark.isEmpty,
               let url = try? URL(resolvingBookmarkData: bookmark, options: resolutionOptions,
                                  relativeTo: nil, bookmarkDataIsStale: &stale) {
                return url
            }
            var isDirectory: ObjCBool = false
            if !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            throw LedgerBackupError.folderUnavailable
        }
    }

    /// Call while the picker's security scope is active. A Mac build keeps a
    /// security-scoped bookmark, so the folder reopens after relaunch even
    /// when the app runs sandboxed.
    static func makeBookmark(for url: URL) throws -> Data {
        #if os(macOS) || targetEnvironment(macCatalyst)
        try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    private static var resolutionOptions: URL.BookmarkResolutionOptions {
        #if os(macOS) || targetEnvironment(macCatalyst)
        .withSecurityScope
        #else
        []
        #endif
    }
}

enum DiskFolderError: LocalizedError, Equatable {
    /// The folder's edit does not pass the ledger's validation; the message
    /// names files by their path inside the folder.
    case validation(String)
    case noEntrypoint
    case notEmpty
    /// An iCloud Drive file of the folder is not on this Mac yet.
    case notDownloaded(String)

    var errorDescription: String? {
        switch self {
        case let .validation(message): String(localized: "磁盘上的修改未通过校验，账本保持上一版：\n\(message)")
        case .noEntrypoint: String(localized: "没有找到入口文件。请在文件夹顶层放一个 main.bean，或只保留一个 .bean 文件。")
        case .notEmpty: String(localized: "这个文件夹里已有账本文件。请选择空文件夹，或在账本库用“打开 Beancount 文件夹”添加它。")
        case let .notDownloaded(path): String(localized: "\(path) 还在 iCloud 云盘里，尚未下载到本机。下载完成后会自动重新载入。")
        }
    }
}

/// Keeps a ledger's private generations and a Beancount folder on disk in
/// step (`LocalDiskFolderConfiguration`).
///
/// Every pass compares three digests per file: the folder's, the current
/// generation's, and the base both last agreed on (`DiskFolderReconcile`).
/// - A file changed only in the folder (an editor save, `git checkout`) is
///   imported through `workspace.commit`, so the same staging and canonical
///   validation gate it as any write. A failing edit leaves the ledger on its
///   last valid generation and reports the validator's `file:line` messages.
/// - A file changed only in the app is written to the folder, coordinated,
///   after checking right before the write that the folder still holds the
///   base content.
/// - A file changed on both sides is never overwritten: it is reported as a
///   conflict and waits for `resolveConflicts`.
/// The app's own writes leave the folder equal to the base, so the watcher's
/// next pass finds nothing to do and nothing reloads in a loop.
actor DiskFolderLocalStorage: LogicalLocalStorage {
    /// Posted with the link's configuration ID right before the app writes
    /// into the folder, so a watcher can defer the events that write causes.
    nonisolated static let willWriteNotification = Notification.Name("LedgerDiskFolderWillWrite")
    /// Posted with the ledger ID after a pass that `didCommit` ran imported
    /// files or found conflicts, which nobody else would present.
    nonisolated static let didReconcileNotification = Notification.Name("LedgerDiskFolderDidReconcile")

    struct Outcome: Equatable, Sendable {
        var imported: [String] = []
        var exported: [String] = []
        var conflicts: [String] = []
        /// The folder's edit failed validation (relative `file:line` messages).
        var failure: String?
        /// The generation an import published.
        var revisionID: UUID?

        var changedLedger: Bool { revisionID != nil }
    }

    nonisolated let workspace: LocalLedgerWorkspace
    nonisolated let configuration: LocalDiskFolderConfiguration
    nonisolated let ledgerID: UUID
    private let entrypoint: String
    private let location: DiskFolderLocation
    private let validator: @Sendable (URL, String) async throws -> Void
    private let publishRefusal: LocalPublishRefusal
    private let stateURL: URL
    private let now: @Sendable () -> Date

    private struct State: Codable {
        var version = 1
        /// Content digest per tracked path that the folder and the app last agreed on.
        var base: [String: String] = [:]
        var syncedRevisionID: UUID?
        var lastSyncedAt: Date?
        var failure: String?
        var conflictPaths: [String] = []
    }

    private struct DiskEntry {
        let stamp: DiskFolderDigest.Stamp
        let digest: String
    }
    private var diskCache: [String: DiskEntry] = [:]
    private var localCache: (revisionID: UUID, digests: [String: String])?
    /// The folder digests of the last import that failed validation, so an
    /// unchanged broken edit is not validated again on every event.
    private var failedImport: (digests: [String: String], message: String)?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(workspace: LocalLedgerWorkspace, configuration: LocalDiskFolderConfiguration, ledgerID: UUID,
         entrypoint: String, location: DiskFolderLocation? = nil,
         publishRefusal: @escaping LocalPublishRefusal = { _ in nil },
         validator: @escaping @Sendable (URL, String) async throws -> Void,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.workspace = workspace
        self.configuration = configuration
        self.ledgerID = ledgerID
        self.entrypoint = entrypoint
        self.location = location ?? .configured(configuration)
        self.validator = validator
        self.publishRefusal = publishRefusal
        self.now = now
        stateURL = workspace.rootDirectory.appendingPathComponent("disk-folder", isDirectory: true)
            .appendingPathComponent(configuration.id.uuidString + ".json")
    }

    // MARK: LogicalLocalStorage

    func didCommit(_ revision: LocalLedgerWorkspace.Revision) async {
        guard let outcome = try? await reconcile() else { return }
        if outcome.changedLedger || !outcome.conflicts.isEmpty || outcome.failure != nil {
            NotificationCenter.default.post(name: Self.didReconcileNotification, object: ledgerID)
        }
    }

    func status() async throws -> LocalStorageSyncStatus {
        let state = try loadState()
        let current = try await workspace.currentRevision()
        let phase: LocalStorageSyncStatus.Phase
        if busy { phase = .synchronizing }
        else if !state.conflictPaths.isEmpty { phase = .conflicted }
        else if state.failure != nil { phase = .failed }
        else if let current, state.syncedRevisionID == current.id { phase = .synced }
        else { phase = .pending }
        return .init(mode: .disk, phase: phase, lastSyncedAt: state.lastSyncedAt,
            conflictPaths: state.conflictPaths, message: state.failure)
    }

    func synchronize(validator: @escaping LocalLedgerWorkspace.Validator) async throws -> LocalStorageSyncStatus {
        _ = try await reconcile(validating: validator)
        return try await status()
    }

    /// Keeping the app's version writes it over the folder's; keeping the
    /// folder's imports it, validated. Either way the base is moved so the
    /// ordinary pass does the work.
    func resolveConflicts(keepingLocal: Bool,
                          validator: @escaping LocalLedgerWorkspace.Validator) async throws -> LocalStorageSyncStatus {
        try await moveBaseForResolution(keepingLocal: keepingLocal)
        let outcome = try await reconcile(validating: validator)
        if let failure = outcome.failure { throw DiskFolderError.validation(failure) }
        return try await status()
    }

    private func moveBaseForResolution(keepingLocal: Bool) async throws {
        await acquire()
        defer { release() }
        var state = try loadState()
        guard !state.conflictPaths.isEmpty else {
            throw LocalStorageError.gitFailure(String(localized: "当前账本没有待处理的同步冲突"))
        }
        let folder = try location.resolve()
        let granted = folder.startAccessingSecurityScopedResource()
        defer { if granted { folder.stopAccessingSecurityScopedResource() } }
        guard let current = try await workspace.currentRevision() else { throw LocalStorageError.emptySyncFolder }
        let local = try await localDigests(for: current)
        let disk = try diskDigests(in: folder)
        state.base = DiskFolderReconcile.resolving(state.conflictPaths, keepingLocal: keepingLocal,
            base: state.base, local: local, disk: disk)
        state.conflictPaths = []
        failedImport = nil
        try saveState(state)
    }

    /// Both sides of each conflicting file, under `app/` and `folder/`.
    func exportConflictVersions() async throws -> URL {
        let state = try loadState()
        guard !state.conflictPaths.isEmpty else {
            throw LocalStorageError.gitFailure(String(localized: "当前账本没有待处理的同步冲突"))
        }
        let folder = try location.resolve()
        let granted = folder.startAccessingSecurityScopedResource()
        defer { if granted { folder.stopAccessingSecurityScopedResource() } }
        let stamp = ISO8601DateFormatter().string(from: now()).replacingOccurrences(of: ":", with: "-")
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent(String(localized: "冲突文件") + "-" + stamp, isDirectory: true)
        let paths = state.conflictPaths
        let appVersions: [String: Data] = try await workspace.withCurrentSnapshot { _, root in
            var result: [String: Data] = [:]
            for path in paths {
                let url = root.appendingPathComponent(path)
                if FileManager.default.fileExists(atPath: url.path) { result[path] = try Data(contentsOf: url) }
            }
            return result
        }
        for path in paths {
            if let data = appVersions[path] {
                let target = output.appendingPathComponent("app").appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
            }
            let source = folder.appendingPathComponent(path)
            if FileManager.default.fileExists(atPath: source.path) {
                let target = output.appendingPathComponent("folder").appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FolderFiles.read(source).write(to: target, options: .atomic)
            }
        }
        return output
    }

    // MARK: Linking

    /// Records that the folder and the current generation agree on every
    /// file `digests` lists: the folder a new ledger was imported from.
    func adoptBase(_ digests: [String: String]) async throws {
        await acquire()
        defer { release() }
        var state = State()
        state.base = digests
        state.syncedRevisionID = try await workspace.currentRevision()?.id
        state.lastSyncedAt = now()
        try saveState(state)
    }

    // MARK: Reconcile

    /// One pass in both directions. Serialized: a pass that arrives while
    /// another runs waits for it, then sees its result.
    func reconcile(validating override: LocalLedgerWorkspace.Validator? = nil) async throws -> Outcome {
        await acquire()
        defer { release() }
        let entry = entrypoint, validate = validator
        let check: LocalLedgerWorkspace.Validator
        if let override { check = override } else { check = { root in try await validate(root, entry) } }
        let folder = try location.resolve()
        let granted = folder.startAccessingSecurityScopedResource()
        defer { if granted { folder.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            var state = try loadState()
            state.failure = LedgerBackupError.folderUnavailable.localizedDescription
            try saveState(state)
            throw LedgerBackupError.folderUnavailable
        }
        // A commit landing between reading the generation and importing makes
        // the import stale; the next attempt sees that commit.
        var attempt = 0
        while true {
            attempt += 1
            do {
                return try await pass(folder: folder, validator: check)
            } catch LocalLedgerWorkspace.WorkspaceError.staleRevision where attempt < 3 {
                continue
            } catch DiskFolderPassRestart.folderChanged where attempt < 3 {
                continue
            }
        }
    }

    private enum DiskFolderPassRestart: LocalizedError {
        case folderChanged
        var errorDescription: String? { String(localized: "磁盘上的文件还在变化，稍后会自动重新载入") }
    }

    private func pass(folder: URL, validator: @escaping LocalLedgerWorkspace.Validator) async throws -> Outcome {
        var state = try loadState()
        guard let current = try await workspace.currentRevision() else { throw LocalStorageError.emptySyncFolder }
        let local = try await localDigests(for: current)
        let disk = try diskDigests(in: folder)
        let plan = DiskFolderReconcile.plan(base: state.base, local: local, disk: disk)
        var outcome = Outcome()
        for path in plan.settled { state.base[path] = local[path] }
        // Conflicts the user resolved by editing one side to match the other
        // settle on their own.
        state.conflictPaths = plan.conflicts
        outcome.conflicts = plan.conflicts

        // The folder only ever moves from one app revision to the next, so a
        // conflict holds every export back until it is resolved.
        var exportFailure: String?
        var refusedExport = false
        if plan.conflicts.isEmpty, !plan.toExport.isEmpty {
            let refuse = publishRefusal, revisionID = current.id
            exportFailure = try await workspace.withCurrentSnapshot { revision, root in
                guard revision.id == revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                return await refuse(root)
            }
            refusedExport = exportFailure != nil
        }
        if plan.conflicts.isEmpty, !plan.toExport.isEmpty, !refusedExport {
            let paths = plan.toExport
            let revisionID = current.id
            let contents: [String: Data] = try await workspace.withCurrentSnapshot { revision, root in
                guard revision.id == revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
                var result: [String: Data] = [:]
                for path in paths {
                    let url = root.appendingPathComponent(path)
                    if FileManager.default.fileExists(atPath: url.path) { result[path] = try Data(contentsOf: url) }
                }
                return result
            }
            NotificationCenter.default.post(name: Self.willWriteNotification, object: configuration.id)
            for path in paths {
                do {
                    let written = try write(path, data: contents[path], expecting: state.base[path], in: folder)
                    if written {
                        state.base[path] = local[path]
                        outcome.exported.append(path)
                        diskCache[path] = nil
                    } else {
                        state.conflictPaths.append(path)
                        outcome.conflicts.append(path)
                    }
                } catch {
                    exportFailure = error.localizedDescription
                    break
                }
            }
        }

        var importFailure: String?
        let importPaths = plan.toImport
        if !importPaths.isEmpty {
            let wanted = Dictionary(uniqueKeysWithValues: importPaths.map { ($0, disk[$0] ?? "") })
            if let failedImport, failedImport.digests == wanted {
                importFailure = failedImport.message
            } else {
                var changes: [LocalLedgerWorkspace.Change] = []
                for path in importPaths {
                    let url = folder.appendingPathComponent(path)
                    guard let expected = disk[path] else { changes.append(.remove(path)); continue }
                    let data = try FolderFiles.read(url)
                    // The editor saved again after the scan: start over on what is there now.
                    guard DiskFolderDigest.sha256(data) == expected else {
                        diskCache[path] = nil
                        throw DiskFolderPassRestart.folderChanged
                    }
                    changes.append(.write(data, to: path))
                }
                do {
                    let revision = try await workspace.commit(expectedRevisionID: current.id, changes: changes) { root in
                        do { try await validator(root) } catch {
                            throw DiskFolderError.validation(DiskFolderMessages.relativize(error.localizedDescription, root: root))
                        }
                    }
                    for path in importPaths { state.base[path] = disk[path] }
                    outcome.imported = importPaths
                    outcome.revisionID = revision.id
                    failedImport = nil
                } catch DiskFolderError.validation(let message) {
                    failedImport = (wanted, message)
                    importFailure = message
                } catch let error as LocalLedgerWorkspace.WorkspaceError where error == .staleRevision {
                    try saveState(state)
                    throw error
                } catch let error as LocalLedgerWorkspace.WorkspaceError where error == .transactionInProgress {
                    // An in-app save holds the workspace; try again once it is done.
                    try saveState(state)
                    try await Task.sleep(nanoseconds: 300_000_000)
                    throw DiskFolderPassRestart.folderChanged
                } catch {
                    importFailure = error.localizedDescription
                }
            }
        } else {
            failedImport = nil
        }

        outcome.failure = importFailure ?? exportFailure
        state.failure = outcome.failure
        let finalRevision = try await workspace.currentRevision()
        if state.conflictPaths.isEmpty, outcome.failure == nil {
            state.syncedRevisionID = finalRevision?.id
            state.lastSyncedAt = now()
        }
        try saveState(state)
        if refusedExport, outcome.changedLedger {
            // The imported edit may have removed the plugin that held the
            // app's own changes back, and no event would follow it.
            var next = try await pass(folder: folder, validator: validator)
            next.imported = outcome.imported + next.imported
            next.revisionID = next.revisionID ?? outcome.revisionID
            return next
        }
        return outcome
    }

    /// Writes (or deletes, for nil `data`) one file if the folder still holds
    /// `expected`. False when someone else changed it first.
    private func write(_ path: String, data: Data?, expecting expected: String?, in folder: URL) throws -> Bool {
        let url = folder.appendingPathComponent(path)
        var coordinationError: NSError?
        var bodyError: Error?
        var written = false
        let options: NSFileCoordinator.WritingOptions = data == nil ? .forDeleting : .forReplacing
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: options,
                                                         error: &coordinationError) { url in
            do {
                let manager = FileManager.default
                let present = manager.fileExists(atPath: url.path)
                var actual: String?
                if present { actual = DiskFolderDigest.sha256(try Data(contentsOf: url)) }
                guard actual == expected else { return }
                if let data {
                    try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                } else if present {
                    try manager.removeItem(at: url)
                }
                written = true
            } catch { bodyError = error }
        }
        if let bodyError { throw bodyError }
        if let coordinationError { throw coordinationError }
        return written
    }

    // MARK: Digests

    private func diskDigests(in folder: URL) throws -> [String: String] {
        let stamps = try DiskFolderDigest.stamps(in: folder)
        var digests: [String: String] = [:]
        var cache: [String: DiskEntry] = [:]
        for (path, stamp) in stamps {
            if let entry = diskCache[path], entry.stamp == stamp {
                digests[path] = entry.digest
                cache[path] = entry
                continue
            }
            // A file that cannot be read must not look deleted.
            let data = try Data(contentsOf: folder.appendingPathComponent(path))
            let digest = DiskFolderDigest.sha256(data)
            digests[path] = digest
            cache[path] = DiskEntry(stamp: stamp, digest: digest)
        }
        diskCache = cache
        return digests
    }

    /// Tracked files of `revision`. Generations are immutable, so a child of
    /// the cached revision only rehashes the paths it changed.
    private func localDigests(for revision: LocalLedgerWorkspace.Revision) async throws -> [String: String] {
        if let localCache, localCache.revisionID == revision.id { return localCache.digests }
        let parent = localCache.flatMap { $0.revisionID == revision.parentID ? $0.digests : nil }
        let revisionID = revision.id
        let digests: [String: String] = try await workspace.withCurrentSnapshot { current, root in
            guard current.id == revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
            if var digests = parent {
                for path in current.changedPaths {
                    let url = root.appendingPathComponent(path)
                    if DiskFolderPaths.isTracked(path), FileManager.default.fileExists(atPath: url.path) {
                        let data = try Data(contentsOf: url)
                        digests[path] = DiskFolderDigest.sha256(data)
                    } else {
                        digests[path] = nil
                    }
                }
                // A whole-tree import (a restored backup) lists only the files
                // it has, not the ones it dropped.
                for path in Array(digests.keys)
                where !FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) {
                    digests[path] = nil
                }
                return digests
            }
            var digests: [String: String] = [:]
            for (path, _) in try DiskFolderDigest.stamps(in: root) {
                let data = try Data(contentsOf: root.appendingPathComponent(path))
                digests[path] = DiskFolderDigest.sha256(data)
            }
            return digests
        }
        localCache = (revisionID, digests)
        return digests
    }

    // MARK: State

    private func loadState() throws -> State {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return State() }
        do {
            let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))
            guard state.version == 1 else { throw LocalStorageError.corruptSyncState }
            return state
        } catch { throw LocalStorageError.corruptSyncState }
    }

    private func saveState(_ state: State) throws {
        try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try JSONEncoder().encode(state).write(to: stateURL, options: .ledgerProtectedUntilFirstUserAuthentication)
        #else
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        #endif
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    /// Hands the pass to the next waiter, or frees it.
    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}
