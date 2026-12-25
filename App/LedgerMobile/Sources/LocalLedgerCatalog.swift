import Foundation

struct LocalLedgerDescriptor: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let entrypoint: String
    let createdAt: Date
    let git: LocalGitConfiguration?
    /// Set instead of `git` for a ledger synced through an iCloud Drive folder.
    let folder: LocalFolderSyncConfiguration?
    /// Set, alone, for a ledger whose source of truth is a Beancount folder on
    /// disk that an external editor works in too (`DiskFolderLocalStorage`).
    let disk: LocalDiskFolderConfiguration?

    init(id: UUID, name: String, entrypoint: String, createdAt: Date, git: LocalGitConfiguration? = nil,
         folder: LocalFolderSyncConfiguration? = nil, disk: LocalDiskFolderConfiguration? = nil) {
        self.id = id
        self.name = name
        self.entrypoint = entrypoint
        self.createdAt = createdAt
        self.git = git
        self.folder = folder
        self.disk = disk
    }

    /// Names this ledger's sync state and automatic-sync preferences.
    var syncConfigurationID: UUID? { git?.id ?? folder?.id }
}

public struct OnboardingAccountSelection: Codable, Equatable, Sendable {
    public let name: String
    public let account: String
    public let currency: String
    public let initialBalance: String?
    public let isLiability: Bool
    /// The last four digits of a bank or credit card, which Alipay and WeChat
    /// bills name a card by.
    public let tail: String
    /// The wallets this card is linked to (`alipay`, `wechat`); nil when the
    /// person was not asked, which leaves the import configurations on their
    /// default of the first card of each kind.
    public let payVia: [String]?

    public init(name: String, account: String, currency: String = "CNY", initialBalance: String? = nil, isLiability: Bool = false,
                tail: String = "", payVia: [String]? = nil) {
        self.name = name
        self.account = account
        self.currency = currency
        self.initialBalance = initialBalance
        self.isLiability = isLiability
        self.tail = tail
        self.payVia = payVia
    }
}

public struct OnboardingCategorySelection: Codable, Equatable, Sendable {
    public let name: String
    public let account: String
    public let currency: String

    public init(name: String, account: String, currency: String = "CNY") {
        self.name = name
        self.account = account
        self.currency = currency
    }
}

actor LocalLedgerCatalog {
    typealias Validator = @Sendable (URL, String) async throws -> Void
    nonisolated let rootDirectory: URL
    private let validator: Validator
    private let usesCanonicalStreamCache: Bool
    private let engine: any LocalLedgerEngine
    private let gitTransport: any LocalGitTransport
    private let gitCredentials: any LocalGitCredentialStoring
    /// Tests resolve folder configurations to plain directories.
    private let folderLocation: (@Sendable (LocalFolderSyncConfiguration) -> FolderSyncLocation)?
    /// `Documents/Ledgers` in the app's iCloud container; tests pass a plain directory.
    private let iCloudLedgers: @Sendable () -> URL?
    /// Tests resolve linked Beancount folders to plain directories.
    private let diskLocation: (@Sendable (LocalDiskFolderConfiguration) -> DiskFolderLocation)?

    init(rootDirectory: URL, engine: any LocalLedgerEngine = EmbeddedLocalLedgerEngine.shared,
         gitTransport: any LocalGitTransport = EmbeddedLocalGitTransport(),
         gitCredentials: any LocalGitCredentialStoring = DeviceLocalGitCredentialStore(),
         folderLocation: (@Sendable (LocalFolderSyncConfiguration) -> FolderSyncLocation)? = nil,
         iCloudLedgers: @escaping @Sendable () -> URL? = { LedgerICloud.ledgersDirectory() },
         diskLocation: (@Sendable (LocalDiskFolderConfiguration) -> DiskFolderLocation)? = nil,
         validator: Validator? = nil) {
        self.rootDirectory = rootDirectory.standardizedFileURL
        self.engine = engine
        // Only the default canonical validator may be replaced by the cached
        // export path; an injected validator always runs as given.
        usesCanonicalStreamCache = validator == nil
        self.validator = validator ?? { root, entry in
            try await EmbeddedBeancountValidator.shared.validate(workspace: root, entryFile: entry)
        }
        self.gitTransport = gitTransport
        self.gitCredentials = gitCredentials
        self.folderLocation = folderLocation
        self.iCloudLedgers = iCloudLedgers
        self.diskLocation = diskLocation
    }

    static func appManaged() throws -> LocalLedgerCatalog {
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        return LocalLedgerCatalog(rootDirectory: support.appendingPathComponent("Ledgers", isDirectory: true))
    }

    func list() throws -> [LocalLedgerDescriptor] {
        guard FileManager.default.fileExists(atPath: rootDirectory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: rootDirectory,
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]).compactMap { directory in
                guard UUID(uuidString: directory.lastPathComponent) != nil else { return nil }
                let descriptorURL = directory.appendingPathComponent("ledger.json")
                guard FileManager.default.fileExists(atPath: descriptorURL.path) else { return nil }
                let descriptor = try JSONDecoder().decode(LocalLedgerDescriptor.self, from: Data(contentsOf: descriptorURL))
                guard descriptor.id.uuidString == directory.lastPathComponent else {
                    throw LocalLedgerError.invalidConfiguration(String(localized: "本地账本目录标识不一致"))
                }
                return descriptor
            }.sorted { $0.createdAt < $1.createdAt }
    }

    nonisolated func repository(for descriptor: LocalLedgerDescriptor) -> LocalLedgerRepository {
        LocalLedgerRepository(descriptor: descriptor, storage: storage(for: descriptor),
            engine: engine, validator: publicationValidator(for: descriptor, writing: true),
            // Only write commits retain the validated stage model for promotion;
            // sync and catalog imports keep the plain validation path.
            writeValidator: publicationValidator(for: descriptor, writing: true, retainingStage: true),
            // A synced version may use unsupported plugins: it opens read-only.
            syncValidator: publicationValidator(for: descriptor))
    }

    private nonisolated func storage(for descriptor: LocalLedgerDescriptor) -> any LogicalLocalStorage {
        let workspace = LocalLedgerWorkspace(rootDirectory: rootDirectory.appendingPathComponent(descriptor.id.uuidString))
        let engine = engine, entrypoint = descriptor.entrypoint
        let refusal: LocalPublishRefusal = { root in
            guard let plugins = try? await engine.unsupportedPlugins(workspace: root, entrypoint: entrypoint),
                  !plugins.isEmpty else { return nil }
            return String(localized: "账本使用了本机不支持的插件 \(LedgerPluginNames.list(plugins))，目前只读，本机改动不会上传。仍会接收其他设备的更新。")
        }
        if let disk = descriptor.disk {
            return DiskFolderLocalStorage(workspace: workspace, configuration: disk, ledgerID: descriptor.id,
                entrypoint: descriptor.entrypoint, location: diskLocation?(disk),
                publishRefusal: refusal, validator: publicationValidator(for: descriptor))
        }
        if let git = descriptor.git {
            return GitLocalStorage(workspace: workspace, configuration: git, transport: gitTransport,
                credentials: gitCredentials, publishRefusal: refusal)
        }
        if let folder = descriptor.folder {
            let location = folderLocation?(folder) ?? folder.container.map { FolderSyncLocation.iCloud($0, root: iCloudLedgers) }
            return FolderLocalStorage(workspace: workspace, configuration: folder, ledger: descriptor,
                location: location, publishRefusal: refusal)
        }
        return DeviceLocalStorage(workspace: workspace)
    }

    /// Connects a ledger to a folder returned by the system folder picker. The
    /// session schedules synchronization after publication.
    func configureFolder(ledgerID: UUID, folder url: URL, deviceName: String) throws -> LocalLedgerDescriptor {
        guard let old = try list().first(where: { $0.id == ledgerID }) else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "找不到要配置的本地账本"))
        }
        guard old.git == nil else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "请先断开 Git 同步，再改用 iCloud 云盘同步"))
        }
        guard old.disk == nil else { throw LocalStorageError.invalidGitConfiguration(Self.diskLinkedMessage) }
        let folder = try makeFolderConfiguration(url, deviceName: deviceName) { marker in
            if let marker, marker.entrypoint != old.entrypoint {
                throw LocalStorageError.invalidGitConfiguration(String(localized: "该同步文件夹属于入口文件为 \(marker.entrypoint) 的账本"))
            }
        }
        let updated = LocalLedgerDescriptor(id: old.id, name: old.name, entrypoint: old.entrypoint,
            createdAt: old.createdAt, folder: folder)
        try persist(updated)
        return updated
    }

    func disconnectFolder(ledgerID: UUID) throws -> LocalLedgerDescriptor {
        guard let old = try list().first(where: { $0.id == ledgerID }) else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "找不到要配置的本地账本"))
        }
        let updated = LocalLedgerDescriptor(id: old.id, name: old.name, entrypoint: old.entrypoint,
            createdAt: old.createdAt, git: old.git)
        try persist(updated)
        return updated
    }

    /// Moves a ledger's sync into its own new folder in the app's iCloud
    /// container. The folder is named after the ledger's ID, which is unique,
    /// and other devices find it by the marker inside.
    func configureICloud(ledgerID: UUID, deviceName: String) throws -> LocalLedgerDescriptor {
        guard let old = try list().first(where: { $0.id == ledgerID }) else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "找不到要配置的本地账本"))
        }
        guard old.git == nil else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "请先断开 Git 同步，再改用 iCloud 同步"))
        }
        guard old.disk == nil else { throw LocalStorageError.invalidGitConfiguration(Self.diskLinkedMessage) }
        if let current = old.folder, current.isICloudContainer { return old }
        guard iCloudLedgers() != nil else { throw LedgerBackupError.iCloudUnavailable }
        let folder = LocalFolderSyncConfiguration(id: UUID(), bookmark: Data(), folderName: "iCloud",
            deviceName: deviceName, container: old.id.uuidString.lowercased())
        let updated = LocalLedgerDescriptor(id: old.id, name: old.name, entrypoint: old.entrypoint,
            createdAt: old.createdAt, folder: folder)
        try persist(updated)
        return updated
    }

    /// Adds a ledger another device keeps in the app's iCloud container.
    func importICloud(folder name: String, deviceName: String) async throws -> LocalLedgerDescriptor {
        guard LedgerICloud.isValidFolderName(name), let root = iCloudLedgers() else {
            throw LedgerBackupError.iCloudUnavailable
        }
        if try list().contains(where: { $0.folder?.container == name }) {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "这个 iCloud 账本已经在账本库里了"))
        }
        guard let marker = try FolderSyncLayout.readMarker(in: root.appendingPathComponent(name, isDirectory: true)) else {
            throw LocalStorageError.emptySyncFolder
        }
        let folder = LocalFolderSyncConfiguration(id: UUID(), bookmark: Data(), folderName: "iCloud",
            deviceName: deviceName, container: name)
        return try await addFolderLedger(folder, marker: marker)
    }

    /// Adds the ledger another device shares in `url` as a new local ledger.
    func importFolder(_ url: URL, deviceName: String) async throws -> LocalLedgerDescriptor {
        var found: FolderSyncLayout.Marker?
        let folder = try makeFolderConfiguration(url, deviceName: deviceName) { marker in
            guard let marker else { throw LocalStorageError.emptySyncFolder }
            found = marker
        }
        guard let marker = found else { throw LocalStorageError.emptySyncFolder }
        return try await addFolderLedger(folder, marker: marker)
    }

    private func addFolderLedger(_ folder: LocalFolderSyncConfiguration,
                                 marker: FolderSyncLayout.Marker) async throws -> LocalLedgerDescriptor {
        let names = Set(try list().map(\.name))
        let name = names.contains(marker.ledgerName) ? String(marker.ledgerName.prefix(110)) + String(localized: "（iCloud）") : marker.ledgerName
        let plain = try makeDescriptor(name: name, entrypoint: marker.entrypoint)
        let descriptor = LocalLedgerDescriptor(id: plain.id, name: plain.name, entrypoint: plain.entrypoint,
            createdAt: plain.createdAt, folder: folder)
        let provider = storage(for: descriptor)
        let validate = publicationValidator(for: descriptor)
        do {
            _ = try await provider.synchronize { root in try await validate(root, descriptor.entrypoint) }
            try Task.checkCancellation()
            try persist(descriptor)
            return descriptor
        } catch {
            try? FileManager.default.removeItem(at: rootDirectory.appendingPathComponent(descriptor.id.uuidString))
            throw error
        }
    }

    private func makeFolderConfiguration(_ url: URL, deviceName: String,
                                         check: (FolderSyncLayout.Marker?) throws -> Void) throws -> LocalFolderSyncConfiguration {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: url.path) else { throw LedgerBackupError.folderUnavailable }
        try check(FolderSyncLayout.readMarker(in: url))
        let bookmark = try FolderSyncLocation.makeBookmark(for: url)
        return LocalFolderSyncConfiguration(id: UUID(), bookmark: bookmark,
            folderName: FileManager.default.displayName(atPath: url.path), deviceName: deviceName)
    }

    nonisolated static let diskLinkedMessage = String(localized: "这个账本已关联磁盘上的 Beancount 文件夹，请先在存储设置里取消关联")

    /// Adds the Beancount folder at `url` as a new ledger whose source of
    /// truth stays that folder (`DiskFolderLocalStorage`). Its tracked files
    /// are copied and validated like any import; the folder is only read.
    /// The entry file defaults to `DiskFolderPaths.entrypoint`.
    func openDiskFolder(_ url: URL, name: String? = nil, entrypoint: String? = nil) async throws -> LocalLedgerDescriptor {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw LedgerBackupError.folderUnavailable
        }
        let folderPath = url.standardizedFileURL.path
        if try list().contains(where: { $0.disk?.path == folderPath }) {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "这个文件夹已经在账本库里了"))
        }
        let stamps = try DiskFolderDigest.stamps(in: url)
        guard let entry = entrypoint ?? DiskFolderPaths.entrypoint(among: Array(stamps.keys)),
              stamps[entry] != nil else { throw DiskFolderError.noEntrypoint }
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("disk-folder-import-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        var digests: [String: String] = [:]
        for path in stamps.keys.sorted() {
            let data = try FolderFiles.read(url.appendingPathComponent(path))
            let target = staging.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            digests[path] = DiskFolderDigest.sha256(data)
        }
        let folderName = FileManager.default.displayName(atPath: url.path)
        let plain = try makeDescriptor(name: String((name ?? folderName).prefix(120)), entrypoint: entry)
        let disk = LocalDiskFolderConfiguration(id: UUID(), bookmark: try DiskFolderLocation.makeBookmark(for: url),
            folderName: folderName, path: folderPath)
        let descriptor = LocalLedgerDescriptor(id: plain.id, name: plain.name, entrypoint: plain.entrypoint,
            createdAt: plain.createdAt, disk: disk)
        let validate = publicationValidator(for: descriptor)
        let entrypointPath = descriptor.entrypoint
        do {
            try await workspace(for: descriptor).importLedger(from: staging) { root in
                do { try await validate(root, entrypointPath) } catch {
                    throw DiskFolderError.validation(DiskFolderMessages.relativize(error.localizedDescription, root: root))
                }
            }
            guard let provider = self.storage(for: descriptor) as? DiskFolderLocalStorage else {
                throw LocalStorageError.corruptSyncState
            }
            try await provider.adoptBase(digests)
            try persist(descriptor)
            return descriptor
        } catch {
            try? FileManager.default.removeItem(at: rootDirectory.appendingPathComponent(descriptor.id.uuidString))
            throw error
        }
    }

    /// Makes an empty folder (hidden items such as `.git` aside) the source of
    /// truth of an existing ledger. The session's first pass writes the
    /// ledger's files into it.
    func linkDiskFolder(ledgerID: UUID, folder url: URL) throws -> LocalLedgerDescriptor {
        guard let old = try list().first(where: { $0.id == ledgerID }) else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "找不到要配置的本地账本"))
        }
        guard old.git == nil, old.folder == nil else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "请先断开 Git 或 iCloud 同步，再关联磁盘文件夹"))
        }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw LedgerBackupError.folderUnavailable
        }
        guard try DiskFolderDigest.stamps(in: url).isEmpty else { throw DiskFolderError.notEmpty }
        let disk = LocalDiskFolderConfiguration(id: UUID(), bookmark: try DiskFolderLocation.makeBookmark(for: url),
            folderName: FileManager.default.displayName(atPath: url.path), path: url.standardizedFileURL.path)
        let updated = LocalLedgerDescriptor(id: old.id, name: old.name, entrypoint: old.entrypoint,
            createdAt: old.createdAt, disk: disk)
        try persist(updated)
        return updated
    }

    /// Stops using the folder. The folder's files and the ledger both stay.
    func unlinkDiskFolder(ledgerID: UUID) throws -> LocalLedgerDescriptor {
        guard let old = try list().first(where: { $0.id == ledgerID }) else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "找不到要配置的本地账本"))
        }
        let updated = LocalLedgerDescriptor(id: old.id, name: old.name, entrypoint: old.entrypoint, createdAt: old.createdAt)
        try persist(updated)
        if let disk = old.disk {
            try? FileManager.default.removeItem(at: rootDirectory.appendingPathComponent(old.id.uuidString)
                .appendingPathComponent("disk-folder", isDirectory: true)
                .appendingPathComponent(disk.id.uuidString + ".json"))
        }
        return updated
    }

    /// Saves configuration; the session schedules synchronization after publication.
    func configureGit(ledgerID: UUID, repositoryURL: String, branch: String = "main",
                      credential: LocalGitCredential? = nil) throws -> LocalLedgerDescriptor {
        guard let old = try list().first(where: { $0.id == ledgerID }) else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "找不到要配置的本地账本"))
        }
        guard old.folder == nil else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "请先关闭 iCloud 同步，再连接 Git 仓库"))
        }
        guard old.disk == nil else { throw LocalStorageError.invalidGitConfiguration(Self.diskLinkedMessage) }
        let candidate = try LocalGitConfiguration(repositoryURL: repositoryURL, branch: branch)
        let git: LocalGitConfiguration
        if let current = old.git, current.repositoryURL == candidate.repositoryURL, current.branch == candidate.branch {
            git = current
        } else { git = candidate }
        if let credential { try gitCredentials.save(credential, for: git.id) }
        let updated = LocalLedgerDescriptor(id: old.id, name: old.name, entrypoint: old.entrypoint, createdAt: old.createdAt, git: git)
        try persist(updated)
        return updated
    }

    func disconnectGit(ledgerID: UUID) throws -> LocalLedgerDescriptor {
        guard let old = try list().first(where: { $0.id == ledgerID }) else {
            throw LocalStorageError.invalidGitConfiguration(String(localized: "找不到要配置的本地账本"))
        }
        if let git = old.git { try gitCredentials.remove(for: git.id) }
        let updated = LocalLedgerDescriptor(id: old.id, name: old.name, entrypoint: old.entrypoint,
            createdAt: old.createdAt, folder: old.folder)
        try persist(updated)
        return updated
    }

    /// Delete a local ledger by ID and removes its workspace directory and associated credentials.
    func delete(ledgerID: UUID) throws {
        if let existing = try? list().first(where: { $0.id == ledgerID }), let git = existing.git {
            try? gitCredentials.remove(for: git.id)
        }
        let directory = rootDirectory.appendingPathComponent(ledgerID.uuidString)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        Task { await LedgerDocumentThumbnailStore.shared.remove(ledgerID: ledgerID) }
    }

    /// Updates an existing ledger's name and/or entrypoint.
    @discardableResult
    func update(ledgerID: UUID, name: String, entrypoint: String? = nil) async throws -> LocalLedgerDescriptor {
        guard let old = try list().first(where: { $0.id == ledgerID }) else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "找不到指定的本地账本"))
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.count <= 120, !trimmedName.contains("\n"), !trimmedName.contains("\r") else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "账本名称需要为 1–120 个字符"))
        }

        let targetEntrypoint: String
        if let entrypoint, entrypoint.trimmingCharacters(in: .whitespacesAndNewlines) != old.entrypoint {
            let trimmedEntry = entrypoint.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmedEntry.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  !trimmedEntry.contains("\\"), !trimmedEntry.contains("\0"), trimmedEntry.hasSuffix(".bean") else {
                throw LocalLedgerError.invalidConfiguration(String(localized: "请选择账本目录内的 .bean 入口文件"))
            }
            targetEntrypoint = trimmedEntry
        } else {
            targetEntrypoint = old.entrypoint
        }

        let updated = LocalLedgerDescriptor(
            id: old.id,
            name: trimmedName,
            entrypoint: targetEntrypoint,
            createdAt: old.createdAt,
            git: old.git,
            folder: old.folder,
            disk: old.disk
        )

        if targetEntrypoint != old.entrypoint {
            // The ledger's files live in the current immutable generation,
            // not directly under the ledger's directory.
            let validate = publicationValidator(for: updated)
            try await workspace(for: old).withCurrentSnapshot { _, root in
                guard FileManager.default.fileExists(atPath: root.appendingPathComponent(targetEntrypoint).path) else {
                    throw LocalLedgerError.invalidConfiguration(String(localized: "入口文件 \(targetEntrypoint) 在账本目录中不存在"))
                }
                try await validate(root, targetEntrypoint)
            }
        }

        try persist(updated)
        return updated
    }

    /// Importing a populated branch only downloads: the local and fetched trees
    /// are identical, so the provider has no commit to push.
    func importGit(repositoryURL: String, branch: String = "main", name: String,
                   entrypoint: String = "main.bean", credential: LocalGitCredential? = nil) async throws -> LocalLedgerDescriptor {
        let plain = try makeDescriptor(name: name, entrypoint: entrypoint)
        let git = try LocalGitConfiguration(repositoryURL: repositoryURL, branch: branch)
        let descriptor = LocalLedgerDescriptor(id: plain.id, name: plain.name, entrypoint: plain.entrypoint,
            createdAt: plain.createdAt, git: git)
        let provider = storage(for: descriptor)
        let validate = publicationValidator(for: descriptor)
        do {
            if let credential { try gitCredentials.save(credential, for: git.id) }
            _ = try await provider.synchronize { root in try await validate(root, descriptor.entrypoint) }
            try Task.checkCancellation()
            try persist(descriptor)
            return descriptor
        } catch {
            // This UUID was allocated for this import and has never been
            // published in the catalog. Existing ledger roots stay untouched.
            try? gitCredentials.remove(for: git.id)
            try? FileManager.default.removeItem(at: rootDirectory.appendingPathComponent(descriptor.id.uuidString))
            throw error
        }
    }

    func create(name: String, currency: String = "CNY") async throws -> LocalLedgerDescriptor {
        try await createCustom(name: name, currency: currency, accounts: [], categories: [])
    }

    func createCustom(
        name: String,
        currency: String = "CNY",
        accounts: [OnboardingAccountSelection] = [],
        categories: [OnboardingCategorySelection] = [],
        openingDate: String? = nil,
        layout: CustomLayout = .single,
        importChannels: [String] = []
    ) async throws -> LocalLedgerDescriptor {
        // Beancount currencies end in a letter or digit.
        guard currency.range(of: "^[A-Z]([A-Z0-9._-]{0,22}[A-Z0-9])?$", options: .regularExpression) != nil else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "请输入有效的币种代码"))
        }
        if let openingDate, openingDate.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) == nil
            || openingDate < "1970-01-01" {
            throw LocalLedgerError.invalidConfiguration(String(localized: "期初日期无效"))
        }
        let descriptor = try makeDescriptor(name: name, entrypoint: "main.bean")
        let workspace = workspace(for: descriptor)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let files = Self.customLedgerFiles(title: descriptor.name, currency: currency, accounts: accounts,
                                           categories: categories, openingDate: openingDate ?? formatter.string(from: Date()),
                                           layout: layout, importChannels: importChannels)
        let validate = publicationValidator(for: descriptor)
        let changes: [LocalLedgerWorkspace.Change] = files.map { .write(Data($0.content.utf8), to: $0.path) }

        try await workspace.commit(changes: changes) { root in
            try await validate(root, descriptor.entrypoint)
        }
        try persist(descriptor)
        return descriptor
    }

    /// How a new ledger's directives are laid out: one `main.bean`, or
    /// `main.bean` with the options and includes, `accounts.bean` with the
    /// commodities and accounts, and `opening.bean` with opening balances.
    /// Later transactions go to `beanpilot/transactions/YYYY/MM.bean` either
    /// way (see `LedgerAppLayout`).
    enum CustomLayout: Sendable {
        case single, split
    }

    struct LedgerFile: Equatable, Sendable, Identifiable {
        let path: String
        let content: String
        var id: String { path }
    }

    /// The files a new custom ledger starts with. `importChannels` picks the
    /// import configurations written up front: Alipay and WeChat when they
    /// are among them, or both when none was chosen; other providers get
    /// their configuration when first used.
    nonisolated static func customLedgerFiles(
        title: String,
        currency: String,
        accounts: [OnboardingAccountSelection],
        categories: [OnboardingCategorySelection],
        openingDate: String,
        layout: CustomLayout,
        importChannels: [String] = []
    ) -> [LedgerFile] {
        var header: [String] = []
        header.append("option \"title\" \"\(escapeString(title))\"")
        header.append("option \"operating_currency\" \"\(currency)\"")
        header.append("")

        var structure: [String] = []
        var allCurrencies = Set<String>()
        allCurrencies.insert(currency)
        for a in accounts {
            if !a.currency.isEmpty { allCurrencies.insert(a.currency) }
        }
        for c in categories {
            if !c.currency.isEmpty { allCurrencies.insert(c.currency) }
        }
        for cur in allCurrencies.sorted() {
            structure.append("1970-01-01 commodity \(cur)")
        }
        structure.append("")

        structure.append("1970-01-01 open Equity:Opening-Balances")
        structure.append(String(localized: "  alias: \"期初余额\""))

        let effectiveAccounts = accounts.isEmpty ? [
            OnboardingAccountSelection(name: String(localized: "现金"), account: "Assets:Cash", currency: currency),
            OnboardingAccountSelection(name: String(localized: "银行存款"), account: "Assets:Bank", currency: currency),
            OnboardingAccountSelection(name: String(localized: "信用卡"), account: "Liabilities:CreditCard", currency: currency, isLiability: true)
        ] : accounts

        for a in effectiveAccounts {
            structure.append("1970-01-01 open \(a.account) \(a.currency)")
            if !a.name.isEmpty {
                structure.append("  alias: \"\(escapeString(a.name))\"")
            }
        }
        structure.append("")

        var effectiveCategories = categories.isEmpty ? [
            OnboardingCategorySelection(name: String(localized: "工资收入"), account: "Income:Salary", currency: currency),
            OnboardingCategorySelection(name: String(localized: "餐饮美食"), account: "Expenses:Food", currency: currency),
            OnboardingCategorySelection(name: String(localized: "交通出行"), account: "Expenses:Transport", currency: currency),
            OnboardingCategorySelection(name: String(localized: "其他支出"), account: "Expenses:Other", currency: currency)
        ] : categories
        // The import configurations fall back to these two, so every new
        // ledger opens them.
        for (name, account) in [(String(localized: "其他支出"), LedgerImportTemplates.otherExpense),
                                (String(localized: "其他收入"), LedgerImportTemplates.otherIncome)]
        where !effectiveCategories.contains(where: { $0.account == account }) {
            let taken = effectiveCategories.contains { $0.name == name }
            effectiveCategories.append(OnboardingCategorySelection(name: taken ? name + String(localized: "（默认）") : name,
                                                                   account: account, currency: currency))
        }

        // A category takes every currency the ledger holds, so spending from
        // a foreign-currency account is not rejected by its open constraint.
        for c in effectiveCategories {
            let currencies = [c.currency].filter { !$0.isEmpty } + allCurrencies.sorted().filter { $0 != c.currency }
            structure.append("1970-01-01 open \(c.account) \(currencies.joined(separator: ","))")
            if !c.name.isEmpty {
                structure.append("  alias: \"\(escapeString(c.name))\"")
            }
        }
        structure.append("")

        var opening: [String] = []
        for acct in effectiveAccounts {
            guard let raw = acct.initialBalance?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
                  let dec = Decimal(string: raw), dec > 0 else { continue }
            let formatted = openingAmount(dec)
            if acct.isLiability {
                opening.append(String(localized: "\(openingDate) * \"期初余额\" \"初始化账户欠款 - \(escapeString(acct.name))\""))
                opening.append("  \(acct.account)  -\(formatted) \(acct.currency)")
                opening.append("  Equity:Opening-Balances  \(formatted) \(acct.currency)")
            } else {
                opening.append(String(localized: "\(openingDate) * \"期初余额\" \"初始化账户余额 - \(escapeString(acct.name))\""))
                opening.append("  \(acct.account)  \(formatted) \(acct.currency)")
                opening.append("  Equity:Opening-Balances  -\(formatted) \(acct.currency)")
            }
            opening.append("")
        }

        var files: [LedgerFile] = []
        switch layout {
        case .single:
            files.append(LedgerFile(path: "main.bean", content: (header + structure + opening).joined(separator: "\n") + "\n"))
        case .split:
            var main = header
            main.append("include \"accounts.bean\"")
            if !opening.isEmpty { main.append("include \"opening.bean\"") }
            files.append(LedgerFile(path: "main.bean", content: main.joined(separator: "\n") + "\n"))
            files.append(LedgerFile(path: "accounts.bean", content: structure.joined(separator: "\n") + "\n"))
            if !opening.isEmpty {
                files.append(LedgerFile(path: "opening.bean", content: opening.joined(separator: "\n") + "\n"))
            }
        }

        let importAccounts = effectiveAccounts.map {
            LedgerImportTemplates.Account(account: $0.account, currency: $0.currency, name: $0.name, tail: $0.tail, payVia: $0.payVia)
        }
        for config in LedgerImportTemplates.configs(channels: importChannels, currency: currency, accounts: importAccounts,
                                                    categories: effectiveCategories.map(\.account)) {
            files.append(LedgerFile(path: config.path, content: config.content))
        }
        return files
    }

    /// An opening balance with two decimals, rounded in decimal: going through
    /// `Double` could print a large balance a cent off.
    nonisolated static func openingAmount(_ value: Decimal) -> String {
        var source = value, rounded = Decimal()
        NSDecimalRound(&rounded, &source, 2, .plain)
        let plain = NSDecimalNumber(decimal: rounded).description(withLocale: Locale(identifier: "en_US_POSIX"))
        let parts = plain.split(separator: ".", maxSplits: 1)
        let fraction = parts.count > 1 ? String(parts[1]) : ""
        return parts[0] + "." + fraction.padding(toLength: 2, withPad: "0", startingAt: 0)
    }

    func importLedger(from directory: URL, name: String, entrypoint: String = "main.bean") async throws -> LocalLedgerDescriptor {
        let descriptor = try makeDescriptor(name: name, entrypoint: entrypoint)
        let validate = publicationValidator(for: descriptor)
        #if os(iOS) || os(macOS)
        let access = directory.startAccessingSecurityScopedResource()
        defer { if access { directory.stopAccessingSecurityScopedResource() } }
        #endif
        try await workspace(for: descriptor).importLedger(from: directory) { root in
            try await validate(root, descriptor.entrypoint)
        }
        try persist(descriptor)
        return descriptor
    }

    func workspace(for descriptor: LocalLedgerDescriptor) -> LocalLedgerWorkspace {
        LocalLedgerWorkspace(rootDirectory: rootDirectory.appendingPathComponent(descriptor.id.uuidString))
    }

    /// Canonical validity and the application's read limits must both hold
    /// before an immutable generation becomes the active ledger.
    /// `retainingStage` additionally registers the validated stage model so the
    /// publication can promote it instead of importing the stream once more.
    /// `writing` is for a change made in this app, which must not introduce a
    /// plugin the app does not run; opening, importing and syncing may.
    private nonisolated func publicationValidator(for descriptor: LocalLedgerDescriptor, writing: Bool = false,
                                                  retainingStage: Bool = false) -> Validator {
        let canonical = validator, engine = engine
        let cached = usesCanonicalStreamCache ? engine as? EmbeddedLocalLedgerEngine : nil
        // Use the workspace's exact normalized path for both sides of the
        // bridge. iOS temporary URLs can spell /var as /private/var.
        let workspace = LocalLedgerWorkspace(rootDirectory: rootDirectory.appendingPathComponent(descriptor.id.uuidString))
        let runtimeRoot = workspace.rootDirectory.appendingPathComponent("runtime").path
        return { root, entry in
            if let cached {
                // `model-source` inside validateCanonical runs the same Go
                // workspace confinement and source walk as /api/ledger/version,
                // without registering (ingesting) a model just to read it.
                try await cached.validateCanonical(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                    entrypoint: entry, retainForPromotion: retainingStage, requiringSupportedPlugins: writing)
                return
            }
            try await canonical(root, entry)
            _ = try await engine.dispatch(.init(workspaceRoot: root.path, runtimeRoot: runtimeRoot,
                entrypoint: entry, method: "GET", path: "/api/ledger/version"))
        }
    }

    private func makeDescriptor(name: String, entrypoint: String) throws -> LocalLedgerDescriptor {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120, !name.contains("\n"), !name.contains("\r") else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "账本名称需要为 1–120 个字符"))
        }
        let parts = entrypoint.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !entrypoint.contains("\\"), !entrypoint.contains("\0"), entrypoint.hasSuffix(".bean") else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "请选择账本目录内的 .bean 入口文件"))
        }
        return LocalLedgerDescriptor(id: UUID(), name: name, entrypoint: entrypoint, createdAt: Date())
    }

    private func persist(_ descriptor: LocalLedgerDescriptor) throws {
        let destination = rootDirectory.appendingPathComponent(descriptor.id.uuidString).appendingPathComponent("ledger.json")
        #if os(iOS)
        try JSONEncoder().encode(descriptor).write(to: destination, options: .ledgerProtectedUntilFirstUserAuthentication)
        #else
        try JSONEncoder().encode(descriptor).write(to: destination, options: .atomic)
        #endif
    }

    nonisolated static func escapeString(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
