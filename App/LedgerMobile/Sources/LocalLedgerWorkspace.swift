import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Owns an app-private, local-first Beancount workspace.
///
/// Each committed revision is an immutable generation. `current.json` is the
/// atomic pointer to the active generation, so readers never observe a partial
/// multi-file write. This type deliberately has no App Group entry point: full
/// ledger files stay in the main application's container.
/// POSIX metadata for one path.
///
/// Several call sites only need the file type, size and permission bits.
/// `FileManager.attributesOfItem` costs about eleven times more than `lstat`
/// because it also lists and fetches extended attributes — on iOS the file
/// protection class lives there. Tree walks call this once per file, so the
/// difference compounds.
struct PosixStat {
    let mode: mode_t
    let size: Int
    let modified: Date
    /// Raw nanosecond timestamps and inode, for change detection that a
    /// `Date` (double precision) would round away. Zero where unavailable.
    var inode: UInt64 = 0
    var modifiedNanos: Int64 = 0
    var changedNanos: Int64 = 0

    /// True when two stats of the same path prove the file was not written
    /// between them: a content write updates `mtime` and `ctime`, an atomic
    /// replace changes the inode, and `ctime` cannot be set from user space.
    func isUnchanged(since earlier: PosixStat) -> Bool {
        inode != 0 && inode == earlier.inode && size == earlier.size
            && mode == earlier.mode && modifiedNanos == earlier.modifiedNanos
            && changedNanos == earlier.changedNanos
    }

    var isDirectory: Bool { (mode & S_IFMT) == S_IFDIR }
    var isRegularFile: Bool { (mode & S_IFMT) == S_IFREG }
    var isSymbolicLink: Bool { (mode & S_IFMT) == S_IFLNK }
    var isExecutable: Bool { (mode & 0o111) != 0 }

    static func at(_ url: URL) throws -> PosixStat {
        #if canImport(Darwin)
        var status = stat()
        guard lstat(url.path, &status) == 0 else { throw CocoaError(.fileReadUnknown) }
        let seconds = TimeInterval(status.st_mtimespec.tv_sec)
        let fraction = TimeInterval(status.st_mtimespec.tv_nsec) / 1_000_000_000
        return PosixStat(mode: status.st_mode, size: Int(status.st_size),
            modified: Date(timeIntervalSince1970: seconds + fraction),
            inode: UInt64(status.st_ino),
            modifiedNanos: Int64(status.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(status.st_mtimespec.tv_nsec),
            changedNanos: Int64(status.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(status.st_ctimespec.tv_nsec))
        #else
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let type = attributes[.type] as? FileAttributeType
        let mode: mode_t = type == .typeDirectory ? S_IFDIR
            : type == .typeSymbolicLink ? S_IFLNK
            : S_IFREG
        return PosixStat(mode: mode | mode_t(permissions),
            size: (attributes[.size] as? NSNumber)?.intValue ?? 0,
            modified: attributes[.modificationDate] as? Date ?? .distantPast)
        #endif
    }
}

actor LocalLedgerWorkspace {
    typealias Validator = @Sendable (URL) async throws -> Void

    private static let copyBufferSize = 256 * 1024
    private static let maximumRevisionBytes = 1024 * 1024
    private static let revisionFileName = "revision.json"
    private static let committedMarkerName = ".committed"
    private static let consumedImportMarkerName = ".consumed-import"
    nonisolated static let importPreviewRetention: TimeInterval = 24 * 60 * 60

    /// Bounds a generation, counting directories as entries as well as files.
    struct TreeLimits: Sendable {
        var maximumEntries = 10_000
        var maximumBytes = 256 * 1024 * 1024
        var maximumDepth = 32
    }

    private struct TreeBudget {
        let limits: TreeLimits
        var entries = 0
        var bytes = 0

        mutating func addEntry(_ path: String) throws {
            guard entries < limits.maximumEntries,
                  path.split(separator: "/").count <= limits.maximumDepth else {
                throw WorkspaceError.treeLimitExceeded
            }
            entries += 1
        }

        mutating func addBytes(_ count: Int) throws {
            guard count >= 0, count <= limits.maximumBytes - bytes else {
                throw WorkspaceError.treeLimitExceeded
            }
            bytes += count
        }
    }

    struct Revision: Codable, Equatable, Sendable {
        static let schemaVersion = 1

        let version: Int
        let id: UUID
        let parentID: UUID?
        let createdAt: Date
        let changedPaths: [String]

        init(id: UUID, parentID: UUID?, createdAt: Date, changedPaths: [String]) {
            version = Self.schemaVersion
            self.id = id
            self.parentID = parentID
            self.createdAt = createdAt
            self.changedPaths = changedPaths
        }
    }

    struct Change: Equatable, Sendable {
        enum Operation: Equatable, Sendable {
            case write(Data)
            case remove
        }

        let relativePath: String
        let operation: Operation

        static func write(_ data: Data, to relativePath: String) -> Self {
            Self(relativePath: relativePath, operation: .write(data))
        }

        static func remove(_ relativePath: String) -> Self {
            Self(relativePath: relativePath, operation: .remove)
        }
    }

    enum WorkspaceError: LocalizedError, Equatable {
        case invalidRoot
        case invalidSource
        case invalidRelativePath(String)
        case duplicateRelativePath(String)
        case symbolicLink(String)
        case unsupportedItem(String)
        case transactionInProgress
        case missingRevision
        case corruptRevision
        case staleRevision
        case treeLimitExceeded
        case revisionTooLarge

        var errorDescription: String? {
            switch self {
            case .invalidRoot:
                String(localized: "无法创建本地账本目录")
            case .invalidSource:
                String(localized: "请选择有效的账本目录")
            case let .invalidRelativePath(path):
                String(localized: "账本路径无效：\(path)")
            case let .duplicateRelativePath(path):
                String(localized: "同一次修改包含重复路径：\(path)")
            case let .symbolicLink(path):
                String(localized: "本地账本不接受符号链接：\(path)")
            case let .unsupportedItem(path):
                String(localized: "本地账本只接受目录和普通文件：\(path)")
            case .transactionInProgress:
                String(localized: "本地账本正在保存另一项修改")
            case .missingRevision:
                String(localized: "本地账本还没有可用版本")
            case .corruptRevision:
                String(localized: "本地账本版本信息已损坏")
            case .staleRevision:
                String(localized: "账本已更新，请刷新预览后再确认修改")
            case .treeLimitExceeded:
                String(localized: "账本目录的文件数量、总大小或层级超过限制")
            case .revisionTooLarge:
                String(localized: "本次修改的版本信息超过大小限制")
            }
        }
    }

    nonisolated let rootDirectory: URL

    /// How regular files were staged since this workspace was created.
    struct CopyStatistics: Equatable, Sendable {
        var cloned = 0
        var copied = 0
    }
    private(set) var copyStatistics = CopyStatistics()

    private let fileManager: FileManager
    private let generationsDirectory: URL
    private let stagingDirectory: URL
    private let currentRevisionFile: URL
    private let copyEntryHook: @Sendable (String) throws -> Void
    private let treeLimits: TreeLimits
    private let usesFileCloning: Bool
    private var transactionInProgress = false
    private var transactionLockHeld = false
    #if canImport(Darwin)
    private var transactionLockDescriptor: Int32?
    #endif

    init(
        rootDirectory: URL,
        fileManager: FileManager = FileManager(),
        treeLimits: TreeLimits = TreeLimits(),
        usesFileCloning: Bool = true,
        copyEntryHook: @escaping @Sendable (String) throws -> Void = { _ in }
    ) {
        self.usesFileCloning = usesFileCloning
        let root = rootDirectory.standardizedFileURL
        self.fileManager = fileManager
        self.rootDirectory = root
        generationsDirectory = root.appendingPathComponent("generations", isDirectory: true)
        stagingDirectory = root.appendingPathComponent("staging", isDirectory: true)
        currentRevisionFile = root.appendingPathComponent("current.json", isDirectory: false)
        self.copyEntryHook = copyEntryHook
        self.treeLimits = treeLimits
    }

    /// Creates a workspace in Application Support/Ledgers/<ledger-id>.
    static func appManaged(ledgerID: UUID) throws -> LocalLedgerWorkspace {
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return LocalLedgerWorkspace(
            rootDirectory: applicationSupport
                .appendingPathComponent("Ledgers", isDirectory: true)
                .appendingPathComponent(ledgerID.uuidString, isDirectory: true)
        )
    }

    /// Creates the first empty generation, or returns the existing revision.
    @discardableResult
    func create() throws -> Revision {
        try beginTransaction()
        defer { endTransaction() }
        try prepareLayout()
        try acquireTransactionLock()
        try removeAbandonedStages()
        if let current = try loadCurrentRevisionIfPresent() {
            return current
        }

        let stage = try makeStage()
        defer { removeIfPresent(stage) }
        let workspace = stage.appendingPathComponent("workspace", isDirectory: true)
        try createProtectedDirectory(workspace)
        return try finalize(stage: stage, parentID: nil, changedPaths: [])
    }

    /// Imports a directory into a fresh generation after validation succeeds.
    /// A nil expected revision requires an empty workspace; replacement requires
    /// the revision used to prepare the user's preview.
    @discardableResult
    func importLedger(
        from sourceDirectory: URL,
        expectedRevisionID: UUID? = nil,
        validator: Validator
    ) async throws -> Revision {
        try beginTransaction()
        defer { endTransaction() }
        try prepareLayout()
        try acquireTransactionLock()
        try removeAbandonedStages()
        let source = try validatedSourceDirectory(sourceDirectory)
        guard !isDescendant(rootDirectory, of: source),
              !isDescendant(source, of: rootDirectory) else {
            throw WorkspaceError.invalidSource
        }
        let sourceIdentity = try directoryIdentity(at: source)

        let parent = try loadCurrentRevisionIfPresent()
        guard parent?.id == expectedRevisionID else { throw WorkspaceError.staleRevision }
        let stage = try makeStage()
        defer { removeIfPresent(stage) }
        let workspace = stage.appendingPathComponent("workspace", isDirectory: true)
        try createProtectedDirectory(workspace)
        _ = try copyDirectoryContents(
            from: source,
            to: workspace,
            sourceRoot: source,
            expectedSourceIdentity: sourceIdentity,
            requiresExternalSource: true
        )
        try Task.checkCancellation()
        try await validator(workspace)
        try Task.checkCancellation()
        let importedPaths = try validateTree(at: workspace)
        try protectTree(at: workspace)
        return try finalize(stage: stage, parentID: parent?.id, changedPaths: importedPaths)
    }

    /// Applies all changes to a private staging copy and switches generations
    /// only after the complete staged ledger passes validation.
    /// A nil expected revision requires an empty workspace.
    @discardableResult
    func commit(
        expectedRevisionID: UUID? = nil,
        changes: [Change],
        consumingImportID: String? = nil,
        mutateStage: Validator? = nil,
        validator: Validator
    ) async throws -> Revision {
        try beginTransaction()
        defer { endTransaction() }
        try prepareLayout()
        try acquireTransactionLock()
        try removeAbandonedStages()
        if let consumingImportID { try validateImportID(consumingImportID) }
        let parent = try loadCurrentRevisionIfPresent()
        guard parent?.id == expectedRevisionID else { throw WorkspaceError.staleRevision }
        let normalizedChanges = try validatedChanges(changes)
        let stage = try makeStage()
        defer { removeIfPresent(stage) }
        let workspace = stage.appendingPathComponent("workspace", isDirectory: true)
        var baseline: [String: PosixStat] = [:]

        if let parent {
            let currentWorkspace = try workspaceLocation(for: parent)
            let sourceIdentity = try directoryIdentity(at: currentWorkspace)
            try createProtectedDirectory(workspace)
            baseline = try copyDirectoryContents(
                from: currentWorkspace,
                to: workspace,
                sourceRoot: currentWorkspace,
                expectedSourceIdentity: sourceIdentity,
                requiresExternalSource: false,
                recordsFiles: mutateStage != nil
            )
        } else {
            try createProtectedDirectory(workspace)
        }

        for change in normalizedChanges {
            try Task.checkCancellation()
            try apply(change, in: workspace)
        }
        if let mutateStage {
            try await mutateStage(workspace)
            try Task.checkCancellation()
        }
        try await validator(workspace)
        try Task.checkCancellation()
        let finalStats = try validateTreeStats(at: workspace)
        var changedPaths = Set(normalizedChanges.map(\.relativePath))
        if mutateStage != nil {
            if let parent {
                let previous = try workspaceLocation(for: parent)
                for path in changeCandidates(baseline: baseline, final: finalStats) {
                    if baseline[path] == nil || finalStats[path] == nil {
                        changedPaths.insert(path)
                        continue
                    }
                    let oldFile = try secureDescendant(path, of: previous, allowMissingLeaf: false)
                    let newFile = try secureDescendant(path, of: workspace, allowMissingLeaf: false)
                    let executionChanged = try isExecutable(oldFile) != isExecutable(newFile)
                    if !fileManager.contentsEqual(atPath: oldFile.path, andPath: newFile.path)
                        || executionChanged {
                        changedPaths.insert(path)
                    }
                }
            } else {
                changedPaths.formUnion(finalStats.keys)
            }
        }
        try protectTree(at: workspace)
        return try finalize(
            stage: stage,
            parentID: parent?.id,
            changedPaths: changedPaths.sorted(),
            consumingImportID: consumingImportID
        )
    }

    struct PreparedFiles: Sendable {
        struct File: Sendable, Identifiable {
            var id: String { path }
            let path: String
            let before: Data?
            let after: Data?
        }
        let revisionID: UUID
        let files: [File]
        var changes: [Change] {
            files.map { file in file.after.map { .write($0, to: file.path) } ?? .remove(file.path) }
        }
    }

    /// Run the same local writer and canonical validator as commit, without
    /// publishing. Only exact byte changes leave this private staging copy.
    /// Callers perform inference before entering this operation.
    func prepare(expectedRevisionID: UUID, mutateStage: Validator,
                 validator: Validator) async throws -> PreparedFiles {
        try beginTransaction()
        defer { endTransaction() }
        try prepareLayout()
        try acquireTransactionLock()
        try removeAbandonedStages()
        let parent = try requiredCurrentRevision()
        guard parent.id == expectedRevisionID else { throw WorkspaceError.staleRevision }
        // `requiredCurrentRevision` already validated this immutable tree; the
        // copy below re-checks every entry as it walks it.
        let previous = try workspaceLocation(for: parent)
        let stage = try makeStage()
        defer { removeIfPresent(stage) }
        let workspace = stage.appendingPathComponent("workspace", isDirectory: true)
        try createProtectedDirectory(workspace)
        let baseline = try copyDirectoryContents(from: previous, to: workspace, sourceRoot: previous,
            expectedSourceIdentity: directoryIdentity(at: previous), requiresExternalSource: false,
            recordsFiles: true)
        try await mutateStage(workspace)
        try Task.checkCancellation()
        // Validated once here; the tree is final, and its stats double as the
        // change-detection snapshot.
        let newStats = try validateTreeStats(at: workspace)
        try await validator(workspace)
        try Task.checkCancellation()
        let candidates = changeCandidates(baseline: baseline, final: newStats)
        var files: [PreparedFiles.File] = []
        var previewBytes = 0
        for path in candidates {
            let inOld = baseline[path] != nil
            let inNew = newStats[path] != nil
            if inOld, inNew,
               fileManager.contentsEqual(atPath: try secureDescendant(path, of: previous, allowMissingLeaf: false).path,
                                         andPath: try secureDescendant(path, of: workspace, allowMissingLeaf: false).path) { continue }
            let before = try inOld
                ? readRegularFile(at: secureDescendant(path, of: previous, allowMissingLeaf: false), displayPath: path) : nil
            let after = try inNew
                ? readRegularFile(at: secureDescendant(path, of: workspace, allowMissingLeaf: false), displayPath: path) : nil
            if before != after {
                previewBytes += (before?.count ?? 0) + (after?.count ?? 0)
                guard previewBytes <= 64 * 1024 * 1024 else { throw WorkspaceError.treeLimitExceeded }
                files.append(.init(path: path, before: before, after: after))
            }
        }
        return PreparedFiles(revisionID: parent.id, files: files)
    }

    /// Paths whose content may differ between the parent generation and the
    /// final stage, sorted. Generations are immutable and the stage starts as a
    /// byte-equal copy, so a file whose stat still matches the post-copy
    /// snapshot was never written and is skipped without reading it.
    private func changeCandidates(baseline: [String: PosixStat], final: [String: PosixStat]) -> [String] {
        var candidates: [String] = []
        for (path, base) in baseline {
            if let now = final[path], now.isUnchanged(since: base) { continue }
            candidates.append(path)
        }
        for path in final.keys where baseline[path] == nil { candidates.append(path) }
        return candidates.sorted()
    }

    /// Preview creation shares the cross-instance write lock with publication
    /// and retention cleanup. Ordinary snapshot reads remain concurrent.
    func withImportPreviewSnapshot<Value: Sendable>(
        _ operation: @Sendable (Revision, URL) async throws -> Value
    ) async throws -> Value {
        try beginTransaction()
        defer { endTransaction() }
        try prepareLayout()
        try acquireTransactionLock()
        try removeAbandonedStages()
        let revision = try requiredCurrentRevision()
        return try await operation(revision, workspaceURL(for: revision))
    }

    func maintainImportRuntime(now: Date = Date()) throws {
        try beginTransaction()
        defer { endTransaction() }
        try prepareLayout()
        try acquireTransactionLock()
        try maintainImportRuntimeLocked(now: now)
    }

    func currentRevision() throws -> Revision? {
        try prepareLayout()
        return try loadCurrentRevisionIfPresent()
    }

    /// Pins one immutable generation for the duration of `operation`.
    /// Consumers should derive their read model inside this scope and avoid
    /// retaining the filesystem URL after the operation returns.
    func withCurrentSnapshot<Value: Sendable>(
        _ operation: @Sendable (Revision, URL) async throws -> Value
    ) async throws -> Value {
        let revision = try requiredCurrentRevision()
        // requiredCurrentRevision validated this immutable tree in this actor turn.
        // Recheck its directory boundaries without repeating the full traversal.
        let workspace = try workspaceLocation(for: revision)
        return try await operation(revision, workspace)
    }

    /// `withCurrentSnapshot` for the next page of a read whose first page
    /// validated the generation. Walking the tree again for every page of a
    /// large ledger took longer than reading the pages.
    func withCurrentSnapshot<Value: Sendable>(
        continuing revisionID: UUID,
        _ operation: @Sendable (Revision, URL) async throws -> Value
    ) async throws -> Value {
        guard let revision = pointedRevision(), revision.id == revisionID else {
            return try await withCurrentSnapshot(operation)
        }
        return try await operation(revision, workspaceLocation(for: revision))
    }

    /// Whether `revisionID` is still the current one. Reads only the pointer;
    /// `currentRevision` also validates the generation's files.
    func isCurrentRevision(_ revisionID: UUID) throws -> Bool {
        if let revision = pointedRevision() { return revision.id == revisionID }
        return try currentRevision()?.id == revisionID
    }

    private func pointedRevision() -> Revision? {
        guard (try? itemKindIfPresent(at: currentRevisionFile)) == .regularFile else { return nil }
        return try? decodedRevision(at: currentRevisionFile, expectedID: nil)
    }

    /// Copies the current generation into runtime/agent/<id>/workspace, a
    /// private tree the ledger Agent edits freely. It is never published:
    /// a change reaches the ledger only through `prepare` and `commit`.
    /// Making a draft again with the same id replaces it.
    func makeAgentDraft(id: UUID) throws -> (revision: Revision, root: URL) {
        let revision = try requiredCurrentRevision()
        let previous = try workspaceLocation(for: revision)
        let container = try agentDraftDirectory(id)
        removeIfPresent(container)
        let workspace = container.appendingPathComponent("workspace", isDirectory: true)
        do {
            try createProtectedDirectory(workspace)
            _ = try copyDirectoryContents(from: previous, to: workspace, sourceRoot: previous,
                expectedSourceIdentity: directoryIdentity(at: previous), requiresExternalSource: false)
        } catch {
            removeIfPresent(container)
            throw error
        }
        return (revision, workspace)
    }

    /// The committed tree of a revision, read-only: an Agent draft's common
    /// ancestor when it is merged onto a ledger that moved on. Every
    /// generation is immutable and kept, so it can be read without the lock.
    func committedTree(revisionID: UUID) throws -> URL {
        try prepareLayout()
        let workspace = generationDirectory(for: revisionID).appendingPathComponent("workspace", isDirectory: true)
        guard try itemKindIfPresent(at: workspace) == .directory else { throw WorkspaceError.missingRevision }
        return workspace
    }

    func removeAgentDraft(id: UUID) {
        guard let container = try? agentDraftDirectory(id) else { return }
        removeIfPresent(container)
    }

    /// Drafts of conversations the app never closed, such as when it was
    /// terminated mid-chat; `live` are the ones conversations still hold.
    func removeAgentDrafts(olderThan cutoff: Date, except live: Set<UUID> = []) {
        guard let parent = try? importRuntimeDirectory("runtime/agent"),
              let drafts = try? fileManager.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { return }
        for draft in drafts {
            guard let id = UUID(uuidString: draft.lastPathComponent), !live.contains(id) else { continue }
            guard let modified = try? PosixStat.at(draft).modified, modified < cutoff else { continue }
            removeIfPresent(draft)
        }
    }

    /// Saves one Agent conversation as runtime/agent-history/<id>.json. The
    /// runtime directory is outside every generation, so history never enters
    /// a commit, a backup or Git sync.
    func saveAgentConversation(id: UUID, data: Data) throws {
        let directory = try importRuntimeDirectory("runtime/agent-history")
        try createProtectedDirectory(directory)
        let file = directory.appendingPathComponent(id.uuidString + ".json")
        if let kind = try itemKindIfPresent(at: file), kind != .regularFile { throw WorkspaceError.unsupportedItem(file.lastPathComponent) }
        try data.write(to: file, options: .atomic)
        try protect(file)
    }

    /// Every saved conversation's bytes; unreadable entries are skipped.
    func agentConversations() -> [Data] {
        guard let directory = try? importRuntimeDirectory("runtime/agent-history"),
              let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.compactMap { name -> Data? in
            guard name.hasSuffix(".json"), UUID(uuidString: String(name.dropLast(5))) != nil else { return nil }
            let file = directory.appendingPathComponent(name)
            guard (try? itemKindIfPresent(at: file)) == .regularFile else { return nil }
            return try? Data(contentsOf: file)
        }
    }

    func removeAgentConversation(id: UUID) {
        removeAgentAttachments(id: id)
        guard let directory = try? importRuntimeDirectory("runtime/agent-history") else { return }
        removeIfPresent(directory.appendingPathComponent(id.uuidString + ".json"))
        removeIfPresent(directory.appendingPathComponent(id.uuidString + ".transcript"))
        removeAgentBranchTranscripts(id: id, keeping: [])
    }

    /// runtime/agent-attachments/<id>: the files attached to one Agent
    /// conversation. Like the history it lives outside every generation, so
    /// a statement never enters a commit, a backup or Git sync.
    func agentAttachmentDirectory(id: UUID) throws -> URL {
        let directory = try importRuntimeDirectory("runtime/agent-attachments/" + id.uuidString)
        try createProtectedDirectory(directory)
        return directory
    }

    /// Where `agentAttachmentDirectory(id:)` keeps a conversation's files,
    /// without creating it.
    nonisolated func agentAttachmentLocation(id: UUID) -> URL {
        rootDirectory.appendingPathComponent("runtime/agent-attachments/" + id.uuidString, isDirectory: true)
    }

    /// Applies the workspace's file protection to what was just attached.
    func protectAgentAttachments(id: UUID) throws {
        let directory = try importRuntimeDirectory("runtime/agent-attachments/" + id.uuidString)
        guard try itemKindIfPresent(at: directory) == .directory else { return }
        try protectTree(at: directory)
    }

    func removeAgentAttachments(id: UUID) {
        guard let directory = try? importRuntimeDirectory("runtime/agent-attachments/" + id.uuidString) else { return }
        removeIfPresent(directory)
    }

    /// Drops the attachments of conversations that no longer exist, such as
    /// files picked in a conversation that was never sent.
    func removeAgentAttachments(keeping ids: Set<UUID>) {
        guard let parent = try? importRuntimeDirectory("runtime/agent-attachments"),
              let names = try? fileManager.contentsOfDirectory(atPath: parent.path) else { return }
        for name in names {
            guard let id = UUID(uuidString: name), !ids.contains(id) else { continue }
            removeIfPresent(parent.appendingPathComponent(name))
        }
    }

    /// The model-facing transcript of a saved conversation, kept beside it
    /// so listing the history never reads the (much larger) transcripts.
    func saveAgentTranscript(id: UUID, data: Data) throws {
        let directory = try importRuntimeDirectory("runtime/agent-history")
        try createProtectedDirectory(directory)
        let file = directory.appendingPathComponent(id.uuidString + ".transcript")
        if let kind = try itemKindIfPresent(at: file), kind != .regularFile { throw WorkspaceError.unsupportedItem(file.lastPathComponent) }
        try data.write(to: file, options: .atomic)
        try protect(file)
    }

    func agentTranscript(id: UUID) -> Data? {
        guard let directory = try? importRuntimeDirectory("runtime/agent-history") else { return nil }
        let file = directory.appendingPathComponent(id.uuidString + ".transcript")
        guard (try? itemKindIfPresent(at: file)) == .regularFile else { return nil }
        return try? Data(contentsOf: file)
    }

    /// The transcript of one version of a conversation that is not on
    /// screen, as runtime/agent-history/<id>.<leaf>.transcript, where <leaf>
    /// is the version's last message. The history listing reads only .json.
    func saveAgentBranchTranscript(id: UUID, leaf: UUID, data: Data) throws {
        let directory = try importRuntimeDirectory("runtime/agent-history")
        try createProtectedDirectory(directory)
        let file = directory.appendingPathComponent(id.uuidString + "." + leaf.uuidString + ".transcript")
        if let kind = try itemKindIfPresent(at: file), kind != .regularFile { throw WorkspaceError.unsupportedItem(file.lastPathComponent) }
        try data.write(to: file, options: .atomic)
        try protect(file)
    }

    func agentBranchTranscript(id: UUID, leaf: UUID) -> Data? {
        guard let directory = try? importRuntimeDirectory("runtime/agent-history") else { return nil }
        let file = directory.appendingPathComponent(id.uuidString + "." + leaf.uuidString + ".transcript")
        guard (try? itemKindIfPresent(at: file)) == .regularFile else { return nil }
        return try? Data(contentsOf: file)
    }

    /// Drops a conversation's version transcripts other than those of
    /// `leaves`: versions that grew past their old last message, or whose
    /// transcript became the one on screen.
    func removeAgentBranchTranscripts(id: UUID, keeping leaves: Set<UUID>) {
        guard let directory = try? importRuntimeDirectory("runtime/agent-history"),
              let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        let prefix = id.uuidString + ".", suffix = ".transcript"
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(suffix) {
            let middle = name.dropFirst(prefix.count).dropLast(suffix.count)
            guard let leaf = UUID(uuidString: String(middle)), !leaves.contains(leaf) else { continue }
            removeIfPresent(directory.appendingPathComponent(name))
        }
    }

    func removeAgentConversations() {
        if let attachments = try? importRuntimeDirectory("runtime/agent-attachments") { removeIfPresent(attachments) }
        guard let directory = try? importRuntimeDirectory("runtime/agent-history") else { return }
        removeIfPresent(directory)
    }

    /// runtime/agent-memory/: the ledger Agent's memory folder
    /// (`LedgerAgentMemoryLayout`), MEMORY.md and topic files, which every
    /// turn reads and its memory tools change. Like the history it stays
    /// outside every generation, so it never enters a ledger commit or a
    /// backup; it syncs through the assistant's iCloud folder and the Git
    /// repository's own agent-memory branch.
    nonisolated var agentMemoryLocation: URL {
        rootDirectory.appendingPathComponent("runtime/" + LedgerAgentMemoryLayout.directory, isDirectory: true)
    }

    /// runtime/agent-memory.md, the single memory.md of earlier versions.
    nonisolated var legacyAgentMemoryLocation: URL {
        rootDirectory.appendingPathComponent("runtime/" + LedgerAgentMemoryLayout.legacyFile, isDirectory: false)
    }

    /// The memory folder exists before a turn may write there. A memory.md
    /// of an earlier version becomes MEMORY.md; when both exist the native
    /// core merges them on the next turn.
    func prepareAgentMemory() throws -> URL {
        try createProtectedDirectory(try importRuntimeDirectory("runtime"))
        let folder = try importRuntimeDirectory("runtime/" + LedgerAgentMemoryLayout.directory)
        try createProtectedDirectory(folder)
        let index = folder.appendingPathComponent(LedgerAgentMemoryLayout.indexName)
        if try itemKindIfPresent(at: legacyAgentMemoryLocation) == .regularFile, try itemKindIfPresent(at: index) == nil {
            try fileManager.moveItem(at: legacyAgentMemoryLocation, to: index)
            try protect(index)
        }
        return folder
    }

    /// Every memory file, path → content.
    func agentMemoryFiles() -> [String: String] {
        guard let folder = try? prepareAgentMemory() else { return [:] }
        return LedgerAgentMemoryLayout.load(folder)
    }

    /// The whole memory as one text, for digests and the tool-free assists.
    func agentMemory() -> String {
        LedgerAgentMemoryLayout.digestText(agentMemoryFiles())
    }

    /// Replaces one memory file as the user edited it; empty text removes it.
    func saveAgentMemoryFile(_ path: String, text: String) throws {
        guard let path = LedgerAgentMemoryLayout.clean(path) else { throw WorkspaceError.unsupportedItem(path) }
        let folder = try prepareAgentMemory()
        let file = folder.appendingPathComponent(path, isDirectory: false)
        let content = LedgerAgentMemoryLayout.normalize(text)
        guard !content.isEmpty else {
            removeIfPresent(file)
            // A folder the file leaves empty goes too.
            var parent = file.deletingLastPathComponent()
            while parent.standardizedFileURL.path != folder.standardizedFileURL.path,
                  (try? fileManager.contentsOfDirectory(atPath: parent.path))?.isEmpty == true {
                removeIfPresent(parent)
                parent = parent.deletingLastPathComponent()
            }
            return
        }
        if let kind = try itemKindIfPresent(at: file), kind != .regularFile { throw WorkspaceError.unsupportedItem(path) }
        try createProtectedDirectory(file.deletingLastPathComponent())
        try Data(content.utf8).write(to: file, options: .atomic)
        try protect(file)
    }

    /// Removes the whole memory.
    func clearAgentMemory() {
        removeIfPresent(legacyAgentMemoryLocation)
        guard let folder = try? prepareAgentMemory() else { return }
        for path in LedgerAgentMemoryLayout.load(folder).keys {
            try? saveAgentMemoryFile(path, text: "")
        }
    }

    /// runtime/agent-artifacts/<id>.json: the pages the assistant built to
    /// keep. Like the history they stay outside every generation, so they
    /// never enter a commit, a backup or Git sync; the assistant's cloud
    /// folder carries them to other devices.
    func agentArtifacts() -> [Data] {
        guard let directory = try? importRuntimeDirectory("runtime/agent-artifacts"),
              let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.compactMap { name -> Data? in
            guard name.hasSuffix(".json"), LedgerAgentArtifactSpec.isValidID(String(name.dropLast(5))) else { return nil }
            let file = directory.appendingPathComponent(name)
            guard (try? itemKindIfPresent(at: file)) == .regularFile else { return nil }
            return try? Data(contentsOf: file)
        }
    }

    func agentArtifact(id: String) -> Data? {
        guard LedgerAgentArtifactSpec.isValidID(id),
              let directory = try? importRuntimeDirectory("runtime/agent-artifacts") else { return nil }
        let file = directory.appendingPathComponent(id + ".json")
        guard (try? itemKindIfPresent(at: file)) == .regularFile else { return nil }
        return try? Data(contentsOf: file)
    }

    func saveAgentArtifact(id: String, data: Data) throws {
        guard LedgerAgentArtifactSpec.isValidID(id) else { throw WorkspaceError.unsupportedItem(id) }
        let directory = try importRuntimeDirectory("runtime/agent-artifacts")
        try createProtectedDirectory(directory)
        let file = directory.appendingPathComponent(id + ".json")
        if let kind = try itemKindIfPresent(at: file), kind != .regularFile { throw WorkspaceError.unsupportedItem(file.lastPathComponent) }
        try data.write(to: file, options: .atomic)
        try protect(file)
    }

    func removeAgentArtifact(id: String) {
        guard LedgerAgentArtifactSpec.isValidID(id),
              let directory = try? importRuntimeDirectory("runtime/agent-artifacts") else { return }
        removeIfPresent(directory.appendingPathComponent(id + ".json"))
    }

    /// Applies the workspace's file protection to memory files the native
    /// core just wrote.
    func protectAgentMemory() {
        guard (try? itemKindIfPresent(at: agentMemoryLocation)) == .directory else { return }
        try? protectTree(at: agentMemoryLocation)
    }

    /// runtime/agent-starters.json: the saved 试试 suggestions.
    func agentStarters() -> Data? { runtimeFile("agent-starters.json") }

    func saveAgentStarters(_ data: Data) throws { try saveRuntimeFile("agent-starters.json", data) }

    /// runtime/agent-starter-dislikes.json: the suggestions the user marked
    /// 不喜欢, newest first. Kept on this device, like the suggestions.
    func agentStarterDislikes() -> [String] {
        runtimeFile("agent-starter-dislikes.json").flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    /// Remembers a disliked suggestion and takes it out of the saved ones.
    func dislikeAgentStarter(_ question: String) throws {
        let dislikes = LedgerAgentStarterDislikes.adding(question, to: agentStarterDislikes())
        try saveRuntimeFile("agent-starter-dislikes.json", JSONEncoder().encode(dislikes))
        guard let data = agentStarters(),
              var cache = try? LedgerAgentAssistCoding.decoder.decode(LedgerAgentStarterCache.self, from: data) else { return }
        cache.suggestions.removeAll { $0 == question }
        try saveAgentStarters(LedgerAgentAssistCoding.encoder.encode(cache))
    }

    func clearAgentStarterDislikes() throws {
        try saveRuntimeFile("agent-starter-dislikes.json", JSONEncoder().encode([String]()))
    }

    private func runtimeFile(_ name: String) -> Data? {
        guard let file = try? importRuntimeDirectory("runtime").appendingPathComponent(name),
              (try? itemKindIfPresent(at: file)) == .regularFile else { return nil }
        return try? Data(contentsOf: file)
    }

    private func saveRuntimeFile(_ name: String, _ data: Data) throws {
        let directory = try importRuntimeDirectory("runtime")
        try createProtectedDirectory(directory)
        let file = directory.appendingPathComponent(name)
        if let kind = try itemKindIfPresent(at: file), kind != .regularFile { throw WorkspaceError.unsupportedItem(file.lastPathComponent) }
        try data.write(to: file, options: .atomic)
        try protect(file)
    }

    /// runtime/, ready for an assistant data sync. The sync reads it from
    /// outside the actor; its writes come back through `applyAgentSync`.
    func prepareAgentSyncRuntime() throws -> URL {
        let runtime = try importRuntimeDirectory("runtime")
        try createProtectedDirectory(runtime)
        try createProtectedDirectory(try importRuntimeDirectory("runtime/agent-sync"))
        return runtime
    }

    /// Writes what an assistant data sync pulled, between this actor's own
    /// saves, and gives it the workspace's file protection.
    func applyAgentSync(_ changes: [LedgerAgentSyncLocalChange]) -> Set<String> {
        guard let runtime = try? importRuntimeDirectory("runtime") else { return [] }
        let applied = LedgerAgentSyncEngine.applyLocally(changes, runtime: runtime)
        for directory in ["runtime/agent-history", "runtime/agent-attachments"] {
            guard let url = try? importRuntimeDirectory(directory), (try? itemKindIfPresent(at: url)) == .directory else { continue }
            try? protectTree(at: url)
        }
        protectAgentMemory()
        return applied
    }

    private func agentDraftDirectory(_ id: UUID) throws -> URL {
        try importRuntimeDirectory("runtime/agent/" + id.uuidString)
    }

    private func requiredCurrentRevision() throws -> Revision {
        try prepareLayout()
        guard let revision = try loadCurrentRevisionIfPresent() else {
            throw WorkspaceError.missingRevision
        }
        return revision
    }

    /// The workspace a revision was published as. Publication has just written
    /// and validated this generation, so only its directory boundaries are
    /// rechecked instead of walking and validating the whole tree again.
    func publishedWorkspaceRoot(for revision: Revision) throws -> URL {
        try workspaceLocation(for: revision)
    }

    func readFile(at relativePath: String) throws -> Data {
        try readFileSnapshot(at: relativePath).data
    }

    /// Reads bytes and their revision under one actor turn, with the same path
    /// and regular-file checks used by writes.
    func readFileSnapshot(at relativePath: String) throws -> (revision: Revision, data: Data) {
        let path = try validatedRelativePath(relativePath)
        let revision = try requiredCurrentRevision()
        let workspace = try workspaceURL(for: revision)
        let file = try secureDescendant(path, of: workspace, allowMissingLeaf: false)
        guard try itemKind(at: file) == .regularFile else {
            throw WorkspaceError.unsupportedItem(path)
        }
        return (revision, try readRegularFile(at: file, displayPath: path))
    }

    // MARK: - Layout and revision pointer

    /// True once the three workspace directories are known to exist with the
    /// right protection class.
    private var layoutPrepared = false

    /// Verifies the layout once per actor instance.
    ///
    /// This runs from every `currentRevision()` and `requiredCurrentRevision()`,
    /// and each entry costs three `lstat` + three `setAttributes` calls. Read
    /// paths such as a paged scan call `currentRevision()` once per page, so the
    /// repeated verification dominated file-system time during profiling. The
    /// directories are created once and are not removed by this class, so a
    /// cached positive result stays valid; anything that removes them resets it.
    private func prepareLayout() throws {
        guard rootDirectory.isFileURL else { throw WorkspaceError.invalidRoot }
        if layoutPrepared { return }
        try createProtectedDirectory(rootDirectory)
        try createProtectedDirectory(generationsDirectory)
        try createProtectedDirectory(stagingDirectory)
        layoutPrepared = true
    }

    private func beginTransaction() throws {
        guard !transactionInProgress else { throw WorkspaceError.transactionInProgress }
        transactionInProgress = true
    }

    private func endTransaction() {
        releaseTransactionLock()
        transactionInProgress = false
    }

    private func releaseTransactionLock() {
        #if canImport(Darwin)
        if let descriptor = transactionLockDescriptor {
            flock(descriptor, LOCK_UN)
            close(descriptor)
            transactionLockDescriptor = nil
        }
        #endif
        transactionLockHeld = false
    }

    private func acquireTransactionLock() throws {
        guard !transactionLockHeld else { throw WorkspaceError.transactionInProgress }
        #if canImport(Darwin)
        let lock = rootDirectory.appendingPathComponent(".workspace.lock")
        let descriptor = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw WorkspaceError.invalidRoot }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw WorkspaceError.transactionInProgress
        }
        do {
            try protect(lock)
        } catch {
            flock(descriptor, LOCK_UN)
            close(descriptor)
            throw error
        }
        transactionLockDescriptor = descriptor
        #endif
        transactionLockHeld = true
    }

    private func removeAbandonedStages() throws {
        try maintainImportRuntimeLocked(now: Date())
        for item in try fileManager.contentsOfDirectory(
            at: stagingDirectory,
            includingPropertiesForKeys: nil
        ) where UUID(uuidString: item.lastPathComponent) != nil {
            try fileManager.removeItem(at: item)
        }
        for item in try fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: nil
        ) {
            guard item.lastPathComponent.hasPrefix(".current-"),
                  item.pathExtension == "json",
                  try itemKind(at: item) == .regularFile else { continue }
            try fileManager.removeItem(at: item)
        }
    }

    private func makeStage() throws -> URL {
        let stage = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try createProtectedDirectory(stage)
        return stage
    }

    private func finalize(stage: URL, parentID: UUID?, changedPaths: [String],
                          consumingImportID: String? = nil) throws -> Revision {
        let revision = Revision(
            id: UUID(),
            parentID: parentID,
            createdAt: Date(),
            changedPaths: changedPaths
        )
        let generation = generationDirectory(for: revision.id)
        guard !fileManager.fileExists(atPath: generation.path) else {
            throw WorkspaceError.corruptRevision
        }

        // Runtime is a sibling of the staged ledger, never revision content.
        try removeRuntimeDirectoryIfPresent(stage.appendingPathComponent("runtime"))
        if let consumingImportID {
            try Data(consumingImportID.utf8).write(
                to: stage.appendingPathComponent(Self.consumedImportMarkerName), options: .atomic)
        }
        try writeRevisionMetadata(revision, in: stage)
        try synchronizeTree(at: stage)
        try Task.checkCancellation()
        try fileManager.moveItem(at: stage, to: generation)
        do {
            try synchronizeDirectory(generationsDirectory)
            try writeCurrentRevision(revision)
        } catch {
            try? fileManager.removeItem(at: generation)
            try? synchronizeDirectory(generationsDirectory)
            throw error
        }
        // `current.json` publication is the commit point. Recovery only trusts
        // generations carrying this post-publication marker.
        try? writeCommittedMarker(for: revision.id, in: generation)
        // Publication succeeded. Cleanup failures retain a durable retry marker
        // and must never turn a successful financial write into a failed reply.
        try? consumeImportRuntime(in: generation)
        return revision
    }

    private func validateImportID(_ id: String) throws {
        guard !id.isEmpty, id.utf8.count <= 128,
              id.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw WorkspaceError.invalidRelativePath(id)
        }
    }

    private func removeRuntimeDirectoryIfPresent(_ directory: URL) throws {
        guard let kind = try itemKindIfPresent(at: directory) else { return }
        guard kind == .directory else { throw WorkspaceError.unsupportedItem(directory.lastPathComponent) }
        _ = try validateRuntimeTree(at: directory)
        try fileManager.removeItem(at: directory)
    }

    /// Cleanup checks item types without applying ledger content quotas. Raw
    /// uploads can exceed the ledger's size while remaining safe to remove.
    /// Return the latest modification, including nested directories, for TTL.
    private func validateRuntimeTree(at root: URL) throws -> Date {
        var pending = [root]
        var latest = Date.distantPast
        while let item = pending.popLast() {
            switch try itemKind(at: item) {
            case .directory:
                pending.append(contentsOf: try fileManager.contentsOfDirectory(at: item,
                    includingPropertiesForKeys: nil))
            case .regularFile:
                break
            case .symbolicLink:
                throw WorkspaceError.symbolicLink(item.path)
            default:
                throw WorkspaceError.unsupportedItem(item.path)
            }
            let modified = try PosixStat.at(item).modified
            latest = max(latest, modified ?? .distantFuture)
        }
        return latest
    }

    /// Internal runtime paths have a fixed layout, independent of a ledger's
    /// configurable entry-path depth limit. Every existing ancestor is checked.
    private func importRuntimeDirectory(_ path: String) throws -> URL {
        var directory = rootDirectory
        for component in path.split(separator: "/") {
            directory.appendPathComponent(String(component), isDirectory: true)
            if let kind = try itemKindIfPresent(at: directory), kind != .directory {
                throw WorkspaceError.unsupportedItem(path)
            }
        }
        return directory
    }

    private func consumeImportRuntime(in generation: URL) throws {
        let marker = generation.appendingPathComponent(Self.consumedImportMarkerName)
        guard try itemKindIfPresent(at: marker) == .regularFile else { return }
        let bytes = try readRegularFile(at: marker, displayPath: Self.consumedImportMarkerName)
        guard bytes.count <= 128, let id = String(data: bytes, encoding: .utf8) else {
            throw WorkspaceError.corruptRevision
        }
        try validateImportID(id)
        for prefix in ["runtime/imports/", "runtime/scratch/imports/"] {
            let directory = try importRuntimeDirectory(prefix + id)
            try removeRuntimeDirectoryIfPresent(directory)
        }
        try fileManager.removeItem(at: marker)
    }

    private func maintainImportRuntimeLocked(now: Date) throws {
        // Only generated UUID containers qualify. The immutable workspace tree
        // and every historical revision are retained in full.
        for generation in try fileManager.contentsOfDirectory(at: generationsDirectory, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: generation.lastPathComponent),
                  (try? itemKind(at: generation)) == .directory,
                  (try? hasCommittedMarker(for: id, in: generation)) == true else { continue }
            try? removeRuntimeDirectoryIfPresent(generation.appendingPathComponent("runtime"))
            try? consumeImportRuntime(in: generation)
        }
        let cutoff = now.addingTimeInterval(-Self.importPreviewRetention)
        for prefix in ["runtime/imports", "runtime/scratch/imports"] {
            let parent = try importRuntimeDirectory(prefix)
            guard try itemKindIfPresent(at: parent) == .directory else { continue }
            for directory in try fileManager.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
                guard (try? validateImportID(directory.lastPathComponent)) != nil,
                      (try? itemKind(at: directory)) == .directory,
                      let latestModification = try? validateRuntimeTree(at: directory),
                      latestModification < cutoff else { continue }
                try removeRuntimeDirectoryIfPresent(directory)
            }
        }
    }

    private func writeRevisionMetadata(_ revision: Revision, in generation: URL) throws {
        let metadata = generation.appendingPathComponent(Self.revisionFileName)
        try encodedRevision(revision).write(to: metadata)
        try protect(metadata)
    }

    private func writeCurrentRevision(_ revision: Revision) throws {
        let pending = rootDirectory.appendingPathComponent(
            ".current-" + UUID().uuidString + ".json",
            isDirectory: false
        )
        defer { removeIfPresent(pending) }
        try encodedRevision(revision).write(to: pending)
        try protect(pending)
        try synchronizeFile(pending)
        #if canImport(Darwin)
        guard rename(pending.path, currentRevisionFile.path) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        #else
        if fileManager.fileExists(atPath: currentRevisionFile.path) {
            _ = try fileManager.replaceItemAt(currentRevisionFile, withItemAt: pending)
        } else {
            try fileManager.moveItem(at: pending, to: currentRevisionFile)
        }
        #endif
        // The rename above is the commit point. A directory fsync improves
        // crash durability; any post-rename failure leaves a valid pointer.
        try? synchronizeDirectory(rootDirectory)
    }

    private func writeCommittedMarker(for revisionID: UUID, in generation: URL) throws {
        let marker = generation.appendingPathComponent(Self.committedMarkerName)
        if try hasCommittedMarker(for: revisionID, in: generation) { return }
        let pending = generation.appendingPathComponent(".committed-" + UUID().uuidString)
        defer { removeIfPresent(pending) }
        try Data(revisionID.uuidString.utf8).write(to: pending)
        try protect(pending)
        try synchronizeFile(pending)
        #if canImport(Darwin)
        guard rename(pending.path, marker.path) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        #else
        if fileManager.fileExists(atPath: marker.path) {
            _ = try fileManager.replaceItemAt(marker, withItemAt: pending)
        } else {
            try fileManager.moveItem(at: pending, to: marker)
        }
        #endif
        try? synchronizeDirectory(generation)
    }

    private func hasCommittedMarker(for revisionID: UUID, in generation: URL) throws -> Bool {
        let marker = generation.appendingPathComponent(Self.committedMarkerName)
        guard try itemKindIfPresent(at: marker) == .regularFile else { return false }
        let data = try readRegularFile(at: marker, displayPath: marker.path, maximumBytes: 64)
        return String(data: data, encoding: .utf8) == revisionID.uuidString
    }

    private func loadCurrentRevisionIfPresent() throws -> Revision? {
        let initial = try readCurrentPointer()
        if case let .valid(revision) = initial {
            if transactionLockHeld {
                try? writeCommittedMarker(for: revision.id, in: generationDirectory(for: revision.id))
            }
            return revision
        }

        let acquiredForRecovery = !transactionLockHeld
        if acquiredForRecovery {
            try acquireTransactionLock()
        }
        defer {
            if acquiredForRecovery { releaseTransactionLock() }
        }

        // Another workspace instance may have published while this caller was
        // acquiring the root lock. Its pointer is authoritative.
        let locked = try readCurrentPointer()
        if case let .valid(revision) = locked {
            try? writeCommittedMarker(for: revision.id, in: generationDirectory(for: revision.id))
            return revision
        }
        if let recovered = try recoverCurrentRevision() {
            try writeCurrentRevision(recovered)
            return recovered
        }
        guard case .missing = locked else { throw WorkspaceError.corruptRevision }
        return nil
    }

    private enum CurrentPointer {
        case missing
        case invalid
        case valid(Revision)
    }

    private func readCurrentPointer() throws -> CurrentPointer {
        guard let pointerKind = try itemKindIfPresent(at: currentRevisionFile) else {
            return .missing
        }
        guard pointerKind == .regularFile else { return .invalid }
        do {
            let revision = try decodedRevision(at: currentRevisionFile, expectedID: nil)
            try validateStoredRevision(revision)
            return .valid(revision)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .invalid
        }
    }

    private func recoverCurrentRevision() throws -> Revision? {
        var revisions: [Revision] = []
        for generation in try fileManager.contentsOfDirectory(
            at: generationsDirectory,
            includingPropertiesForKeys: nil
        ) {
            guard let expectedID = UUID(uuidString: generation.lastPathComponent),
                  (try? itemKind(at: generation)) == .directory,
                  (try? hasCommittedMarker(for: expectedID, in: generation)) == true else { continue }
            let metadata = generation.appendingPathComponent(Self.revisionFileName)
            do {
                let revision = try decodedRevision(at: metadata, expectedID: expectedID)
                try validateStoredRevision(revision)
                revisions.append(revision)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
        guard !revisions.isEmpty else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: revisions.map { ($0.id, $0) })

        for revision in revisions {
            var visited = Set<UUID>()
            var cursor: Revision? = revision
            while let current = cursor {
                guard visited.insert(current.id).inserted else {
                    throw WorkspaceError.corruptRevision
                }
                cursor = current.parentID.flatMap { byID[$0] }
            }
        }

        let referencedParents = Set(revisions.compactMap { revision in
            revision.parentID.flatMap { byID[$0]?.id }
        })
        let heads = revisions.filter { !referencedParents.contains($0.id) }
        guard heads.count == 1 else { throw WorkspaceError.corruptRevision }
        return heads[0]
    }

    private func decodedRevision(at url: URL, expectedID: UUID?) throws -> Revision {
        guard try itemKind(at: url) == .regularFile else {
            throw WorkspaceError.corruptRevision
        }
        let data = try readRegularFile(
            at: url,
            displayPath: url.lastPathComponent,
            maximumBytes: Self.maximumRevisionBytes
        )
        let revision = try JSONDecoder().decode(Revision.self, from: data)
        guard expectedID == nil || revision.id == expectedID else {
            throw WorkspaceError.corruptRevision
        }
        try validateRevisionMetadata(revision)
        return revision
    }

    private func validateRevisionMetadata(_ revision: Revision) throws {
        guard revision.version == Revision.schemaVersion,
              revision.parentID != revision.id,
              revision.changedPaths == revision.changedPaths.sorted() else {
            throw WorkspaceError.corruptRevision
        }
        var aliases = Set<String>()
        for path in revision.changedPaths {
            let validated = try validatedRelativePath(path)
            guard aliases.insert(canonicalPathKey(validated)).inserted else {
                throw WorkspaceError.corruptRevision
            }
        }
    }

    private func validateStoredRevision(_ revision: Revision) throws {
        _ = try workspaceURL(for: revision)
        let metadata = generationDirectory(for: revision.id)
            .appendingPathComponent(Self.revisionFileName)
        if try itemKindIfPresent(at: metadata) != nil {
            let stored = try decodedRevision(at: metadata, expectedID: revision.id)
            guard stored == revision else { throw WorkspaceError.corruptRevision }
        }
    }

    private func encodedRevision(_ revision: Revision) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(revision)
        guard data.count <= Self.maximumRevisionBytes else { throw WorkspaceError.revisionTooLarge }
        return data
    }

    private func generationDirectory(for revisionID: UUID) -> URL {
        generationsDirectory.appendingPathComponent(revisionID.uuidString, isDirectory: true)
    }

    private func workspaceURL(for revision: Revision) throws -> URL {
        let workspace = try workspaceLocation(for: revision)
        _ = try validateTree(at: workspace)
        return workspace
    }

    private func workspaceLocation(for revision: Revision) throws -> URL {
        let generation = generationDirectory(for: revision.id)
        guard try itemKind(at: generation) == .directory else {
            throw WorkspaceError.corruptRevision
        }
        let workspace = generation.appendingPathComponent("workspace", isDirectory: true)
        guard try itemKind(at: workspace) == .directory else {
            throw WorkspaceError.corruptRevision
        }
        return workspace
    }

    // MARK: - Changes and paths

    private func validatedChanges(_ changes: [Change]) throws -> [Change] {
        var seen = Set<String>()
        var budget = TreeBudget(limits: treeLimits)
        return try changes.map { change in
            let path = try validatedRelativePath(change.relativePath)
            try budget.addEntry(path)
            if case let .write(data) = change.operation { try budget.addBytes(data.count) }
            guard seen.insert(canonicalPathKey(path)).inserted else {
                throw WorkspaceError.duplicateRelativePath(path)
            }
            return Change(relativePath: path, operation: change.operation)
        }
    }

    // Keep the explicit scalar call: the bound Foundation method misclassifies
    // ASCII names on physical iOS 27 (24A437) with Xcode 27 Release builds.
    private func validatedRelativePath(_ path: String) throws -> String {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.contains("\\"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw WorkspaceError.invalidRelativePath(path)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard components.allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255
        }), components.count <= treeLimits.maximumDepth,
            components.joined(separator: "/") == path else {
            throw WorkspaceError.invalidRelativePath(path)
        }
        return path
    }

    private func canonicalPathKey(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false)
            .map {
                String($0)
                    .precomposedStringWithCanonicalMapping
                    .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    .precomposedStringWithCanonicalMapping
            }
            .joined(separator: "/")
    }

    private func secureDescendant(
        _ relativePath: String,
        of root: URL,
        allowMissingLeaf: Bool
    ) throws -> URL {
        let path = try validatedRelativePath(relativePath)
        let components = path.split(separator: "/").map(String.init)
        var candidate = root
        for (index, component) in components.enumerated() {
            candidate.appendPathComponent(component, isDirectory: false)
            let isLeaf = index == components.count - 1
            guard let kind = try itemKindIfPresent(at: candidate) else {
                if isLeaf && allowMissingLeaf { return candidate }
                if !isLeaf && allowMissingLeaf { continue }
                throw WorkspaceError.unsupportedItem(path)
            }
            if kind == .symbolicLink {
                throw WorkspaceError.symbolicLink(path)
            }
            if !isLeaf && kind != .directory {
                throw WorkspaceError.unsupportedItem(path)
            }
        }
        return candidate
    }

    private func apply(_ change: Change, in workspace: URL) throws {
        let destination = try secureDescendant(change.relativePath, of: workspace, allowMissingLeaf: true)
        switch change.operation {
        case let .write(data):
            let parent = destination.deletingLastPathComponent()
            try createProtectedDirectory(parent)
            if let kind = try itemKindIfPresent(at: destination), kind != .regularFile {
                if kind == .symbolicLink { throw WorkspaceError.symbolicLink(change.relativePath) }
                throw WorkspaceError.unsupportedItem(change.relativePath)
            }
            let executable = try itemKindIfPresent(at: destination) == .regularFile ? isExecutable(destination) : false
            try data.write(to: destination, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: executable ? 0o700 : 0o600], ofItemAtPath: destination.path)
            try protect(destination)
        case .remove:
            guard let kind = try itemKindIfPresent(at: destination) else { return }
            if kind == .symbolicLink { throw WorkspaceError.symbolicLink(change.relativePath) }
            guard kind == .regularFile else {
                throw WorkspaceError.unsupportedItem(change.relativePath)
            }
            try fileManager.removeItem(at: destination)
        }
    }

    // MARK: - Safe tree copying

    private func validatedSourceDirectory(_ source: URL) throws -> URL {
        guard source.isFileURL else { throw WorkspaceError.invalidSource }
        let standardized = source.standardizedFileURL
        guard try itemKind(at: standardized) == .directory else {
            throw WorkspaceError.invalidSource
        }
        return standardized
    }

    /// Stages `source` into `destination`. When `recordsFiles` is set, returns
    /// every staged regular file's relative path with its stat taken right after
    /// staging — the baseline later used to detect files a mutation touched.
    private func copyDirectoryContents(
        from source: URL,
        to destination: URL,
        sourceRoot: URL,
        expectedSourceIdentity: FileIdentity,
        requiresExternalSource: Bool,
        recordsFiles: Bool = false
    ) throws -> [String: PosixStat] {
        var budget = TreeBudget(limits: treeLimits)
        #if canImport(Darwin)
        let descriptor = open(source.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw WorkspaceError.invalidSource }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0,
              fileIdentity(status) == expectedSourceIdentity,
              status.st_mode & S_IFMT == S_IFDIR,
              let pinnedSource = fileURL(for: descriptor) else {
            throw WorkspaceError.invalidSource
        }
        if requiresExternalSource,
           isDescendant(rootDirectory, of: pinnedSource)
            || isDescendant(pinnedSource, of: rootDirectory) {
            throw WorkspaceError.invalidSource
        }
        var aliases = Set<String>()
        var recorded: [String: PosixStat] = [:]
        try copyDirectoryContents(
            fromDirectoryDescriptor: descriptor,
            to: destination,
            relativePrefix: "",
            aliases: &aliases,
            budget: &budget,
            recordsFiles: recordsFiles,
            recorded: &recorded
        )
        return recorded
        #else
        guard try directoryIdentity(at: source) == expectedSourceIdentity else {
            throw WorkspaceError.invalidSource
        }
        var recorded: [String: PosixStat] = [:]
        try copyDirectoryContentsByPath(from: source, to: destination, sourceRoot: sourceRoot,
            budget: &budget, recordsFiles: recordsFiles, recorded: &recorded)
        return recorded
        #endif
    }

    #if canImport(Darwin)
    private func copyDirectoryContents(
        fromDirectoryDescriptor directoryDescriptor: Int32,
        to destination: URL,
        relativePrefix: String,
        aliases: inout Set<String>,
        budget: inout TreeBudget,
        recordsFiles: Bool,
        recorded: inout [String: PosixStat]
    ) throws {
        try Task.checkCancellation()
        for name in try directoryEntryNames(directoryDescriptor, maximumEntries: treeLimits.maximumEntries - budget.entries) {
            try Task.checkCancellation()
            let relativePath = relativePrefix.isEmpty ? name : relativePrefix + "/" + name
            try budget.addEntry(relativePath)
            _ = try validatedRelativePath(relativePath)
            guard aliases.insert(canonicalPathKey(relativePath)).inserted else {
                throw WorkspaceError.duplicateRelativePath(relativePath)
            }
            try copyEntryHook(relativePath)
            let childDescriptor = openat(
                directoryDescriptor,
                name,
                O_RDONLY | O_NOFOLLOW | O_NONBLOCK
            )
            guard childDescriptor >= 0 else {
                if errno == ELOOP { throw WorkspaceError.symbolicLink(relativePath) }
                throw WorkspaceError.invalidSource
            }
            var status = stat()
            guard fstat(childDescriptor, &status) == 0 else {
                close(childDescriptor)
                throw WorkspaceError.invalidSource
            }
            let target = destination.appendingPathComponent(name)
            switch status.st_mode & S_IFMT {
            case S_IFDIR:
                defer { close(childDescriptor) }
                try createProtectedDirectory(target)
                try copyDirectoryContents(
                    fromDirectoryDescriptor: childDescriptor,
                    to: target,
                    relativePrefix: relativePath,
                    aliases: &aliases,
                    budget: &budget,
                    recordsFiles: recordsFiles,
                    recorded: &recorded
                )
            case S_IFREG:
                let executable = status.st_mode & (S_IXUSR | S_IXGRP | S_IXOTH) != 0
                var cloned = false
                if usesFileCloning, cloneRegularFile(fromDescriptor: childDescriptor, to: target,
                    size: Int(status.st_size), executable: executable, budget: &budget) {
                    close(childDescriptor)
                    cloned = true
                    copyStatistics.cloned += 1
                } else {
                    try copyRegularFile(fromDescriptor: childDescriptor, to: target,
                        executable: executable, budget: &budget)
                    copyStatistics.copied += 1
                }
                try protectFile(target, modeAlreadySet: cloned)
                if recordsFiles { recorded[relativePath] = try PosixStat.at(target) }
            default:
                close(childDescriptor)
                throw WorkspaceError.unsupportedItem(relativePath)
            }
        }
    }

    private func directoryEntryNames(_ directoryDescriptor: Int32, maximumEntries: Int) throws -> [String] {
        let streamDescriptor = openat(directoryDescriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard streamDescriptor >= 0, let directory = fdopendir(streamDescriptor) else {
            if streamDescriptor >= 0 { close(streamDescriptor) }
            throw WorkspaceError.invalidSource
        }
        defer { closedir(directory) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                if errno != 0 { throw WorkspaceError.invalidSource }
                break
            }
            let length = Int(entry.pointee.d_namlen)
            let data = withUnsafeBytes(of: entry.pointee.d_name) { Data($0.prefix(length)) }
            guard let name = String(data: data, encoding: .utf8) else {
                throw WorkspaceError.invalidSource
            }
            if name != "." && name != ".." {
                guard names.count < maximumEntries else { throw WorkspaceError.treeLimitExceeded }
                names.append(name)
            }
        }
        return names.sorted()
    }

    private func fileURL(for descriptor: Int32) -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let result = buffer.withUnsafeMutableBufferPointer { pointer in
            fcntl(descriptor, F_GETPATH, pointer.baseAddress!)
        }
        guard result == 0 else { return nil }
        let end = buffer.firstIndex(of: 0) ?? buffer.endIndex
        let bytes = buffer[..<end].map { UInt8(bitPattern: $0) }
        guard let path = String(bytes: bytes, encoding: .utf8) else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    /// Copy-on-write clone of an immutable generation's file (APFS). Returns
    /// false, leaving nothing behind and the descriptor open, when the volume or
    /// file cannot be cloned; the caller then byte-copies. A clone shares extents
    /// but is a distinct inode, so a later in-place write to the staged file
    /// never reaches the parent generation (unlike a hard link).
    private func cloneRegularFile(
        fromDescriptor sourceDescriptor: Int32,
        to destination: URL,
        size: Int,
        executable: Bool,
        budget: inout TreeBudget
    ) -> Bool {
        guard size >= 0, size <= budget.limits.maximumBytes - budget.bytes,
              fclonefileat(sourceDescriptor, AT_FDCWD, destination.path, 0) == 0 else { return false }
        guard chmod(destination.path, executable ? S_IRUSR | S_IWUSR | S_IXUSR : S_IRUSR | S_IWUSR) == 0,
              (try? budget.addBytes(size)) != nil else {
            unlink(destination.path)
            return false
        }
        return true
    }

    private func copyRegularFile(
        fromDescriptor sourceDescriptor: Int32,
        to destination: URL,
        executable: Bool,
        budget: inout TreeBudget
    ) throws {
        let destinationDescriptor = open(
            destination.path,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
            S_IRUSR | S_IWUSR
        )
        guard destinationDescriptor >= 0 else {
            close(sourceDescriptor)
            throw CocoaError(.fileWriteUnknown)
        }
        let input = FileHandle(fileDescriptor: sourceDescriptor, closeOnDealloc: true)
        let output = FileHandle(fileDescriptor: destinationDescriptor, closeOnDealloc: true)
        defer {
            try? input.close()
            try? output.close()
        }
        while true {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: Self.copyBufferSize), !chunk.isEmpty else { break }
            try budget.addBytes(chunk.count)
            try output.write(contentsOf: chunk)
        }
        guard fchmod(destinationDescriptor, executable ? S_IRUSR | S_IWUSR | S_IXUSR : S_IRUSR | S_IWUSR) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        try output.synchronize()
    }
    #else
    private func copyDirectoryContentsByPath(
        from source: URL, to destination: URL, sourceRoot: URL, budget: inout TreeBudget,
        recordsFiles: Bool, recorded: inout [String: PosixStat]
    ) throws {
        try Task.checkCancellation()
        guard try itemKind(at: source) == .directory,
              isDescendant(source.resolvingSymlinksInPath(), of: sourceRoot.resolvingSymlinksInPath()) else {
            throw WorkspaceError.symbolicLink(source.path)
        }
        for item in try fileManager.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: nil,
            options: []
        ).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            try Task.checkCancellation()
            let relativePath = String(item.path.dropFirst(sourceRoot.path.count + 1))
            try budget.addEntry(relativePath)
            let target = destination.appendingPathComponent(item.lastPathComponent)
            switch try itemKind(at: item) {
            case .directory:
                try createProtectedDirectory(target)
                try copyDirectoryContentsByPath(from: item, to: target, sourceRoot: sourceRoot,
                    budget: &budget, recordsFiles: recordsFiles, recorded: &recorded)
            case .regularFile:
                let executable = try isExecutable(item)
                let input = try FileHandle(forReadingFrom: item)
                defer { try? input.close() }
                fileManager.createFile(atPath: target.path, contents: nil)
                let output = try FileHandle(forWritingTo: target)
                defer { try? output.close() }
                while let chunk = try input.read(upToCount: Self.copyBufferSize), !chunk.isEmpty {
                    try Task.checkCancellation()
                    try budget.addBytes(chunk.count)
                    try output.write(contentsOf: chunk)
                }
                try fileManager.setAttributes([.posixPermissions: executable ? 0o700 : 0o600], ofItemAtPath: target.path)
                try protect(target)
                copyStatistics.copied += 1
                if recordsFiles { recorded[relativePath] = try PosixStat.at(target) }
            case .symbolicLink:
                throw WorkspaceError.symbolicLink(item.path)
            case .other:
                throw WorkspaceError.unsupportedItem(item.path)
            }
        }
    }
    #endif

    @discardableResult
    private func validateTree(at directory: URL) throws -> [String] {
        try validateTreeStats(at: directory).keys.sorted()
    }

    /// Same checks as `validateTree`, keeping each regular file's stat.
    private func validateTreeStats(at directory: URL) throws -> [String: PosixStat] {
        var aliases = Set<String>()
        var budget = TreeBudget(limits: treeLimits)
        var stats: [String: PosixStat] = [:]
        try validateTree(at: directory, relativePrefix: "", aliases: &aliases, budget: &budget, stats: &stats)
        return stats
    }

    private func validateTree(
        at directory: URL,
        relativePrefix: String,
        aliases: inout Set<String>,
        budget: inout TreeBudget,
        stats: inout [String: PosixStat]
    ) throws {
        try Task.checkCancellation()
        guard try itemKind(at: directory) == .directory else {
            throw WorkspaceError.unsupportedItem(relativePrefix)
        }
        // Each name read once: the sort compared `lastPathComponent`s, which
        // were rebuilt on every comparison.
        let items = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        ).map { (name: $0.lastPathComponent, url: $0) }.sorted { $0.name < $1.name }
        for (name, item) in items {
            try Task.checkCancellation()
            let relativePath = relativePrefix.isEmpty ? name : relativePrefix + "/" + name
            try budget.addEntry(relativePath)
            _ = try validatedRelativePath(relativePath)
            guard aliases.insert(canonicalPathKey(relativePath)).inserted else {
                throw WorkspaceError.duplicateRelativePath(relativePath)
            }
            // One lstat gives both the kind and the file's stat; asking for
            // each apart was half of every walk.
            let (kind, known) = try entry(at: item)
            switch kind {
            case .directory:
                try validateTree(
                    at: item,
                    relativePrefix: relativePath,
                    aliases: &aliases,
                    budget: &budget,
                    stats: &stats
                )
            case .regularFile:
                let stat = try known ?? PosixStat.at(item)
                guard stat.size >= 0 else { throw WorkspaceError.treeLimitExceeded }
                try budget.addBytes(stat.size)
                stats[relativePath] = stat
            case .symbolicLink:
                throw WorkspaceError.symbolicLink(relativePath)
            case .other:
                throw WorkspaceError.unsupportedItem(relativePath)
            }
        }
    }

    private func protectTree(at directory: URL) throws {
        try Task.checkCancellation()
        try protect(directory)
        for item in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            try Task.checkCancellation()
            switch try itemKind(at: item) {
            case .directory:
                try protectTree(at: item)
            case .regularFile:
                try protect(item)
            case .symbolicLink:
                throw WorkspaceError.symbolicLink(item.path)
            case .other:
                throw WorkspaceError.unsupportedItem(item.path)
            }
        }
    }

    private func synchronizeTree(at item: URL) throws {
        try Task.checkCancellation()
        switch try itemKind(at: item) {
        case .directory:
            for child in try fileManager.contentsOfDirectory(at: item, includingPropertiesForKeys: nil) {
                try synchronizeTree(at: child)
            }
            try synchronizeDirectory(item)
        case .regularFile:
            try synchronizeFile(item)
        case .symbolicLink:
            throw WorkspaceError.symbolicLink(item.path)
        case .other:
            throw WorkspaceError.unsupportedItem(item.path)
        }
    }

    private func synchronizeFile(_ file: URL) throws {
        #if canImport(Darwin)
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw CocoaError(.fileWriteUnknown) }
        #endif
    }

    private func synchronizeDirectory(_ directory: URL) throws {
        #if canImport(Darwin)
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw CocoaError(.fileWriteUnknown) }
        #endif
    }

    // MARK: - Filesystem primitives

    private struct FileIdentity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    private func directoryIdentity(at url: URL) throws -> FileIdentity {
        #if canImport(Darwin)
        var status = stat()
        guard lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else {
            throw WorkspaceError.invalidSource
        }
        return fileIdentity(status)
        #else
        guard try itemKind(at: url) == .directory else { throw WorkspaceError.invalidSource }
        return FileIdentity(device: 0, inode: UInt64(bitPattern: Int64(url.standardizedFileURL.path.hashValue)))
        #endif
    }

    #if canImport(Darwin)
    private func fileIdentity(_ status: stat) -> FileIdentity {
        FileIdentity(
            device: UInt64(bitPattern: Int64(status.st_dev)),
            inode: UInt64(status.st_ino)
        )
    }
    #endif

    private enum ItemKind {
        case directory
        case regularFile
        case symbolicLink
        case other
    }

    /// What `itemKind(at:)` says of an item, with its stat where one lstat
    /// gives both; an item that cannot be read fails as `itemKind` fails.
    private func entry(at url: URL) throws -> (ItemKind, PosixStat?) {
        #if canImport(Darwin)
        guard let stat = try? PosixStat.at(url) else { return (try itemKind(at: url), nil) }
        let kind: ItemKind = stat.isDirectory ? .directory
            : stat.isRegularFile ? .regularFile
            : stat.isSymbolicLink ? .symbolicLink
            : .other
        return (kind, stat)
        #else
        return (try itemKind(at: url), nil)
        #endif
    }

    private func itemKind(at url: URL) throws -> ItemKind {
        guard let kind = try itemKindIfPresent(at: url) else {
            throw WorkspaceError.unsupportedItem(url.path)
        }
        return kind
    }

    private func itemKindIfPresent(at url: URL) throws -> ItemKind? {
        #if canImport(Darwin)
        var status = stat()
        if lstat(url.path, &status) != 0 {
            if errno == ENOENT { return nil }
            throw CocoaError(.fileReadUnknown)
        }
        switch status.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFREG: return .regularFile
        case S_IFLNK: return .symbolicLink
        default: return .other
        }
        #else
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        if values.isSymbolicLink == true { return .symbolicLink }
        if values.isDirectory == true { return .directory }
        if values.isRegularFile == true { return .regularFile }
        return .other
        #endif
    }

    private func readRegularFile(
        at url: URL,
        displayPath: String,
        maximumBytes: Int? = nil
    ) throws -> Data {
        #if canImport(Darwin)
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw WorkspaceError.symbolicLink(displayPath) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            throw WorkspaceError.unsupportedItem(displayPath)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        if let maximumBytes {
            let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
            guard data.count <= maximumBytes else { throw WorkspaceError.corruptRevision }
            return data
        }
        return try handle.readToEnd() ?? Data()
        #else
        guard try itemKind(at: url) == .regularFile else {
            throw WorkspaceError.unsupportedItem(displayPath)
        }
        let data = try Data(contentsOf: url)
        if let maximumBytes, data.count > maximumBytes { throw WorkspaceError.corruptRevision }
        return data
        #endif
    }

    private func createProtectedDirectory(_ directory: URL) throws {
        if let kind = try itemKindIfPresent(at: directory) {
            if kind == .symbolicLink { throw WorkspaceError.symbolicLink(directory.path) }
            guard kind == .directory else { throw WorkspaceError.invalidRoot }
        } else {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try protect(directory)
    }

    /// `protect` for a regular file whose permission bits were just set by the
    /// caller (cloning applies them with `chmod`): only the data-protection
    /// class remains, so skip the two `lstat`s and the second `setAttributes`.
    private func protectFile(_ url: URL, modeAlreadySet: Bool) throws {
        guard modeAlreadySet else { return try protect(url) }
        #if os(iOS)
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
    }

    private func protect(_ url: URL) throws {
        let mode = try itemKind(at: url) == .directory || isExecutable(url) ? 0o700 : 0o600
        try fileManager.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        #if os(iOS)
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
    }

    private func isExecutable(_ url: URL) throws -> Bool {
        try PosixStat.at(url).isExecutable
    }

    private func removeIfPresent(_ url: URL) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        try? fileManager.removeItem(at: url)
    }

    private func isDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
        let ancestorPath = ancestor.resolvingSymlinksInPath().standardizedFileURL.path
        let candidatePath = candidate.resolvingSymlinksInPath().standardizedFileURL.path
        return candidatePath == ancestorPath || candidatePath.hasPrefix(ancestorPath + "/")
    }
}
