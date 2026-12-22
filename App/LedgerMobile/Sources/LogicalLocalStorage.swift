import Foundation

struct LocalStorageSyncStatus: Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case device, git, folder, disk }
    enum Phase: String, Codable, Sendable { case localOnly, pending, synchronizing, synced, conflicted, failed }
    let mode: Mode
    let phase: Phase
    var lastSyncedAt: Date? = nil
    var baseCommit: String? = nil
    var conflictPaths: [String] = []
    var message: String? = nil
}

/// Presentation shared by the toolbar and its deterministic state tests.
struct LocalSyncPresentation: Equatable {
    enum Action: Equatable { case synchronize, storageSettings }
    enum Indicator: Equatable { case local, syncing, synced, pending, attention }
    let title: String
    let indicator: Indicator
    let isBusy: Bool
    let needsAttention: Bool
    let action: Action

    init(status: LocalStorageSyncStatus?, hasGit: Bool, busy: Bool, automaticEnabled: Bool) {
        // The live execution slot owns interactivity. A cancelled operation can
        // leave a persisted synchronizing label until the next status refresh.
        isBusy = busy
        needsAttention = status?.phase == .failed || status?.phase == .conflicted
        action = !hasGit || status?.phase == .conflicted ? .storageSettings : .synchronize
        if isBusy {
            title = String(localized: "正在同步")
            indicator = .syncing
        } else if status?.mode == .disk {
            // A linked Beancount folder: writes land in the folder, external
            // edits reload on their own; the button opens storage settings.
            switch status?.phase {
            case .conflicted:
                title = String(localized: "磁盘文件冲突")
                indicator = .attention
            case .failed:
                title = String(localized: "磁盘上的修改未通过校验")
                indicator = .attention
            case .synchronizing:
                title = String(localized: "正在读取磁盘文件夹")
                indicator = .syncing
            case .synced:
                title = String(localized: "已与磁盘文件夹一致")
                indicator = .synced
            default:
                title = String(localized: "等待写入磁盘文件夹")
                indicator = .pending
            }
        } else if !hasGit {
            title = String(localized: "已保存到本机")
            indicator = .local
        } else {
            switch status?.phase {
            case .conflicted:
                title = String(localized: "同步冲突")
                indicator = .attention
            case .failed:
                title = String(localized: "同步失败")
                indicator = .attention
            case .synced:
                title = automaticEnabled ? String(localized: "已同步") : String(localized: "已同步，自动同步已暂停")
                indicator = automaticEnabled ? .synced : .local
            default:
                title = String(localized: "等待同步")
                indicator = .pending
            }
        }
    }
}

/// Why the tree at the given root must not leave this device, or nil when it
/// may. A read-only ledger still receives changes; what it has not published
/// stays here until a version without the unsupported plugin arrives.
typealias LocalPublishRefusal = @Sendable (URL) async -> String?

/// Every provider exposes the same device-private, immutable ledger workspace.
/// Network synchronization is an explicit operation, separate from local writes.
protocol LogicalLocalStorage: Sendable {
    var workspace: LocalLedgerWorkspace { get }
    func didCommit(_ revision: LocalLedgerWorkspace.Revision) async
    func status() async throws -> LocalStorageSyncStatus
    func synchronize(validator: @escaping LocalLedgerWorkspace.Validator) async throws -> LocalStorageSyncStatus
    func resolveConflicts(keepingLocal: Bool, validator: @escaping LocalLedgerWorkspace.Validator) async throws -> LocalStorageSyncStatus
    func exportConflictVersions() async throws -> URL
    /// Merges the assistant's memory folder with the repository's
    /// agent-memory branch; nil when the ledger is not synced with Git.
    func syncAgentMemory(folder: URL) async throws -> LedgerAgentMemorySyncResult?
}

extension LogicalLocalStorage {
    func resolveConflicts(keepingLocal: Bool, validator: @escaping LocalLedgerWorkspace.Validator) async throws -> LocalStorageSyncStatus {
        throw LocalStorageError.gitFailure(String(localized: "当前账本没有待处理的同步冲突"))
    }
    func exportConflictVersions() async throws -> URL {
        throw LocalStorageError.gitFailure(String(localized: "当前账本没有待处理的同步冲突"))
    }
    func syncAgentMemory(folder: URL) async throws -> LedgerAgentMemorySyncResult? { nil }
}

enum LocalStorageError: LocalizedError, Equatable {
    case invalidGitConfiguration(String)
    case synchronizationInProgress
    case conflicts([String])
    case emptyRepository
    case emptySyncFolder
    case unsafeFile(String)
    case treeLimitExceeded
    case corruptSyncState
    case gitUnavailable
    case gitFailure(String)

    var errorDescription: String? {
        switch self {
        case let .invalidGitConfiguration(message), let .gitFailure(message): message
        case .synchronizationInProgress: String(localized: "账本正在同步，请稍候")
        case let .conflicts(paths): String(localized: "这些文件在本机和远端均有修改：\(paths.joined(separator: String(localized: "、")))。两边内容已保留，请处理冲突后再同步。")
        case .emptyRepository: String(localized: "该分支尚无账本，请先新建本地账本再连接仓库")
        case .emptySyncFolder: String(localized: "这个文件夹里还没有同步的账本。请先在已有账本的设备上开启 iCloud 同步，等待上传完成后再试。")
        case let .unsafeFile(path): String(localized: "同步目录包含不受支持的路径或文件：\(path)")
        case .treeLimitExceeded: String(localized: "同步目录超过文件数量、大小或层级限制")
        case .corruptSyncState: String(localized: "同步记录已损坏，请重新配置仓库连接；本地账本仍然可用")
        case .gitUnavailable: String(localized: "此版本缺少设备端 Git 同步引擎")
        }
    }
}

struct LocalGitConfiguration: Codable, Equatable, Hashable, Sendable {
    let id: UUID
    let repositoryURL: URL
    let branch: String

    init(id: UUID = UUID(), repositoryURL: String, branch: String = "main") throws {
        guard let components = URLComponents(string: repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines)),
            components.scheme?.lowercased() == "https", components.host?.isEmpty == false,
            components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
            let url = components.url else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "请填写 HTTPS Git 仓库地址，凭据填写在独立字段中"))
        }
        let branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty, branch.count <= 200,
              !branch.hasPrefix("/"), !branch.hasSuffix("/"), !branch.hasSuffix("."),
              !branch.contains(".."), !branch.contains("@{"), !branch.contains("//"),
              branch != "@", branch.split(separator: "/").allSatisfy({ !$0.hasPrefix(".") && !$0.hasSuffix(".lock") }),
              branch.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 && !"~^:?*[\\".unicodeScalars.contains($0) }) else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "请输入有效的 Git 分支名称"))
        }
        self.id = id
        self.repositoryURL = url
        self.branch = branch
    }
}
