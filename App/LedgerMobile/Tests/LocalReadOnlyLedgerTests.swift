import Foundation
import XCTest
@testable import LedgerMobile

/// A ledger that declares a plugin this app does not run opens, and refuses
/// every write until a version without the plugin arrives.
final class LocalReadOnlyLedgerTests: XCTestCase {
    private static let plugin = "plugin \"invented.interest\"\n"
    private static let source = TransactionSource(file: "main.bean", line: 1, hash: "fixture")
    private static let entry = LedgerTransactionEntry(date: "2026-09-23", payee: "Fixture", narration: "Lunch", postings: [
        .init(account: "Expenses:Food", amount: "1", currency: "CNY"),
        .init(account: "Assets:Cash", amount: "-1", currency: "CNY")])

    /// Reads the plugins out of main.bean, and answers every staged write.
    private actor Engine: LocalLedgerEngine {
        private(set) var writes = 0
        func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data {
            guard request.staging else { return Data("{}".utf8) }
            writes += 1
            let url = URL(fileURLWithPath: request.workspaceRoot).appendingPathComponent(request.entrypoint)
            let text = try String(contentsOf: url, encoding: .utf8)
            try Data((text + "; written \(writes)\n").utf8).write(to: url)
            return Data(#"{"ok":true}"#.utf8)
        }
        func unsupportedPlugins(workspace: URL, entrypoint: String) async throws -> [String] {
            let text = try String(contentsOf: workspace.appendingPathComponent(entrypoint), encoding: .utf8)
            return text.contains("invented.interest") ? ["invented.interest"] : []
        }
    }

    private actor Git: LocalGitTransport {
        private var commits: [String: [String: Data]]
        private var head = "one"
        private(set) var pushes = 0
        init(_ text: String) { commits = ["one": ["main.bean": Data(text.utf8)]] }
        func set(_ name: String, _ files: [String: String]) {
            head = name
            commits[name] = files.mapValues { Data($0.utf8) }
        }
        func dispatch(_ request: LocalGitRequest) async throws -> Data {
            switch request.operation {
            case "fetch":
                return try JSONSerialization.data(withJSONObject: ["remoteHead": head, "branchExists": true])
            case "export":
                let directory = URL(fileURLWithPath: try XCTUnwrap(request.directory))
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                for (path, data) in try XCTUnwrap(commits[try XCTUnwrap(request.commit)]) {
                    try data.write(to: directory.appendingPathComponent(path))
                }
                return Data("{}".utf8)
            case "commit":
                let directory = URL(fileURLWithPath: try XCTUnwrap(request.directory)), commit = UUID().uuidString
                commits[commit] = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    .reduce(into: [:]) { $0[$1.lastPathComponent] = try Data(contentsOf: $1) }
                return try JSONSerialization.data(withJSONObject: ["commit": commit])
            case "push":
                pushes += 1
                head = try XCTUnwrap(request.commit)
                return try JSONSerialization.data(withJSONObject: ["remoteHead": head])
            default: throw LocalStorageError.gitFailure("unexpected test operation")
            }
        }
    }

    private struct Credentials: LocalGitCredentialStoring {
        func load(for id: UUID) throws -> LocalGitCredential? { nil }
        func save(_ credential: LocalGitCredential, for id: UUID) throws { }
        func remove(for id: UUID) throws { }
    }

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("LocalReadOnlyLedgerTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func repository(_ text: String) async throws -> (LocalLedgerRepository, LocalLedgerWorkspace, Engine) {
        let workspace = LocalLedgerWorkspace(rootDirectory: try directory())
        try await workspace.commit(changes: [.write(Data(text.utf8), to: "main.bean")]) { _ in }
        let engine = Engine()
        return (LocalLedgerRepository(descriptor: .init(id: UUID(), name: "Fixture", entrypoint: "main.bean", createdAt: Date()),
                                      workspace: workspace, engine: engine, validator: { _, _ in }), workspace, engine)
    }

    private func revisionID(_ workspace: LocalLedgerWorkspace) async throws -> UUID {
        let revision = try await workspace.currentRevision()
        return try XCTUnwrap(revision).id
    }

    private typealias Write = (name: String, run: (LocalLedgerRepository, UUID) async throws -> Void)

    private func writes(backup: URL) -> [Write] {
        let source = Self.source, entry = Self.entry
        let account = LedgerAccountInput(date: "2026-01-01", account: "Assets:New", alias: "", currency: "CNY")
        return [
            ("add", { r, _ in try await r.addTransaction(entry: entry) }),
            ("edit", { r, _ in try await r.updateTransaction(source: source, entry: entry) }),
            ("edit pinned", { r, id in try await r.updateTransaction(source: source, entry: entry, expectedRevisionID: id) }),
            ("delete", { r, _ in try await r.deleteTransaction(source: source, reason: "Fixture") }),
            ("delete pinned", { r, id in try await r.deleteTransaction(source: source, reason: "Fixture", expectedRevisionID: id) }),
            ("bulk", { r, id in try await r.applyTransactionBatch([.delete(source, reason: "Fixture")], expectedRevisionID: id) }),
            ("tags", { r, _ in try await r.addTransactionTags(sources: [source], tags: ["trip"]) }),
            ("tags pinned", { r, id in try await r.addTransactionTags(sources: [source], tags: ["trip"], expectedRevisionID: id) }),
            ("import", { r, _ in _ = try await r.commitImport(request: .init(importID: "one", provider: "alipay", entries: [])) }),
            ("backfill preview", { r, _ in _ = try await r.preparePostDateBackfill(fillIDs: ["one"]) }),
            ("backfill", { r, _ in _ = try await r.applyPostDateBackfill(fillIDs: ["one"]) }),
            ("reconcile", { r, _ in _ = try await r.reconcile(request: .init(account: "Assets:Cash", actualAmount: "1",
                balanceDate: "2026-09-23", adjustmentDate: "2026-09-22")) }),
            ("account", { r, _ in try await r.addAccount(input: account) }),
            ("accounts", { r, _ in try await r.addAccounts([account], openingEntry: entry) }),
            ("shortcut", { r, id in _ = try await r.appendTransaction(entry, openingAccounts: [account], expectedRevisionID: id) }),
            ("bookkeeping", { r, _ in _ = try await r.prepareBookkeeping(.manual(entry)) }),
            ("bean text", { r, _ in _ = try await r.prepareBeanTransactions("""
                2026-09-23 * "Fixture" "Lunch"
                  Expenses:Food  1 CNY
                  Assets:Cash  -1 CNY
                """) }),
            ("file editor", { r, _ in
                let draft = try await r.readFile(path: "main.bean")
                try await r.saveFile(draft, text: "; the plugin line is gone\n")
            }),
            ("restore", { r, id in try await r.restoreBackup(from: backup, expectedRevisionID: id) }),
            ("agent draft", { r, _ in _ = try await r.openAgentDraft() }),
            ("agent review", { r, id in _ = try await r.reviewAgentDraft(.init(id: UUID(), root: backup, baseRevisionID: id)) }),
            ("agent undo", { r, id in try await r.undoAgentWrite(.init(parent: id, revision: id, files: [], writtenAt: Date())) }),
        ]
    }

    func testEveryWriterIsRefusedAndTheLedgerStaysAsItWas() async throws {
        let backup = try directory()
        try Data("; backup\n".utf8).write(to: backup.appendingPathComponent("main.bean"))
        let (repository, workspace, engine) = try await repository(Self.plugin)
        let plugins = try await repository.unsupportedPlugins()
        XCTAssertEqual(plugins, ["invented.interest"])
        let before = try await revisionID(workspace)
        for write in writes(backup: backup) {
            do {
                try await write.run(repository, before)
                XCTFail("\(write.name) was accepted")
            } catch {
                XCTAssertEqual(error as? LocalLedgerError, .readOnly(plugins: ["invented.interest"]), write.name)
                XCTAssertTrue(error.localizedDescription.contains("invented.interest"), write.name)
            }
        }
        let after = try await revisionID(workspace), dispatched = await engine.writes
        XCTAssertEqual(after, before)
        XCTAssertEqual(dispatched, 0)
        let text = try await repository.readFile(path: "main.bean").text
        XCTAssertEqual(text, Self.plugin)
    }

    /// A change prepared while the ledger was writable does not get in later.
    func testPreparedChangeIsRefusedOnceTheLedgerIsReadOnly() async throws {
        let (repository, workspace, _) = try await repository("; writable\n")
        let prepared = try await repository.prepareBookkeeping(.manual(Self.entry))
        try await workspace.commit(expectedRevisionID: try await revisionID(workspace),
                                   changes: [.write(Data(Self.plugin.utf8), to: "main.bean")]) { _ in }
        do {
            _ = try await repository.commitPrepared(prepared)
            XCTFail("a prepared change was written")
        } catch { XCTAssertEqual(error as? LocalLedgerError, .readOnly(plugins: ["invented.interest"])) }
    }

    func testLedgerWithoutUnsupportedPluginsStaysWritableAndStateFollowsContent() async throws {
        let (repository, workspace, engine) = try await repository("plugin \"beancount.plugins.auto_accounts\"\n")
        let none = try await repository.unsupportedPlugins()
        XCTAssertEqual(none, [])
        try await repository.deleteTransaction(source: Self.source, reason: "Fixture",
                                               expectedRevisionID: try await revisionID(workspace))
        let first = await engine.writes
        XCTAssertEqual(first, 1)

        for (text, expected) in [(Self.plugin, ["invented.interest"]), ("; gone\n", [])] {
            try await workspace.commit(expectedRevisionID: try await revisionID(workspace),
                                       changes: [.write(Data(text.utf8), to: "main.bean")]) { _ in }
            let plugins = try await repository.unsupportedPlugins()
            XCTAssertEqual(plugins, expected)
        }
        try await repository.deleteTransaction(source: Self.source, reason: "Fixture",
                                               expectedRevisionID: try await revisionID(workspace))
        let second = await engine.writes
        XCTAssertEqual(second, 2)
    }

    // MARK: Synchronization

    func testGitBringsThePluginInHoldsLocalChangesBackAndClearsWhenItIsGone() async throws {
        let git = Git("; base\n")
        let catalog = LocalLedgerCatalog(rootDirectory: try directory(), engine: Engine(), gitTransport: git,
                                         gitCredentials: Credentials(), validator: { _, _ in })
        let descriptor = try await catalog.importGit(repositoryURL: "https://git.example.com/ledger.git", name: "Git ledger")
        let repository = catalog.repository(for: descriptor)
        // A change made here before the plugin arrived.
        try await repository.saveFile(try await repository.readFile(path: "main.bean"), text: "; base\n; mine\n")
        await git.set("two", ["main.bean": "; base\n", "other.bean": "; other\n"])
        _ = try await repository.synchronize()
        let pushes = await git.pushes
        XCTAssertEqual(pushes, 1)

        await git.set("three", ["main.bean": Self.plugin])
        let pulled = try await repository.synchronize()
        XCTAssertEqual(pulled.phase, .synced)
        let plugins = try await repository.unsupportedPlugins()
        XCTAssertEqual(plugins, ["invented.interest"])

        // A pending change under the plugin stays here, with the reason.
        let revision = try await repository.workspace.currentRevision()
        try await repository.workspace.commit(expectedRevisionID: revision?.id,
            changes: [.write(Data("; local\n".utf8), to: "local.bean")]) { _ in }
        let held = try await repository.synchronize()
        XCTAssertEqual(held.phase, .failed)
        XCTAssertTrue(held.message?.contains("invented.interest") == true, held.message ?? "no message")
        let heldPushes = await git.pushes
        XCTAssertEqual(heldPushes, 1)

        await git.set("four", ["main.bean": "; plugin removed\n"])
        let cleared = try await repository.synchronize()
        XCTAssertEqual(cleared.phase, .synced)
        let none = try await repository.unsupportedPlugins()
        XCTAssertEqual(none, [])
        let finalPushes = await git.pushes
        XCTAssertEqual(finalPushes, 2, "the change held back is published once writing is back")
        try await repository.saveFile(try await repository.readFile(path: "main.bean"), text: "; writable\n")
    }

    func testSharedFolderReceivesButDoesNotPublish() async throws {
        let root = try directory(), folder = root.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ledger = LocalLedgerDescriptor(id: UUID(), name: "Fixture", entrypoint: "main.bean", createdAt: Date())
        let refusal: LocalPublishRefusal = { root in
            let text = (try? String(contentsOf: root.appendingPathComponent("main.bean"), encoding: .utf8)) ?? ""
            return text.contains("invented.interest") ? "held back" : nil
        }
        let accept: LocalPublishRefusal = { _ in nil }
        func device(_ name: String, refusing: Bool) -> (LocalLedgerWorkspace, FolderLocalStorage) {
            let workspace = LocalLedgerWorkspace(rootDirectory: root.appendingPathComponent(name))
            return (workspace, FolderLocalStorage(workspace: workspace,
                configuration: .init(id: UUID(), bookmark: Data(), folderName: "shared", deviceName: name),
                ledger: ledger, location: .directory(folder), publishRefusal: refusing ? refusal : accept))
        }
        let (mac, macStorage) = device("mac", refusing: false), (phone, phoneStorage) = device("phone", refusing: true)
        try await mac.commit(changes: [.write(Data(Self.plugin.utf8), to: "main.bean")]) { _ in }
        _ = try await macStorage.synchronize { _ in }
        let joined = try await phoneStorage.synchronize { _ in }
        XCTAssertEqual(joined.phase, .synced, "a version another device published is only received")

        try await phone.commit(expectedRevisionID: try await revisionID(phone),
                               changes: [.write(Data("; mine\n".utf8), to: "mine.bean")]) { _ in }
        let held = try await phoneStorage.synchronize { _ in }
        XCTAssertEqual(held.phase, .failed)
        XCTAssertEqual(held.message, "held back")

        try await mac.commit(expectedRevisionID: try await revisionID(mac),
                             changes: [.write(Data("; plugin removed\n".utf8), to: "main.bean")]) { _ in }
        _ = try await macStorage.synchronize { _ in }
        let cleared = try await phoneStorage.synchronize { _ in }
        XCTAssertEqual(cleared.phase, .synced)
        _ = try await macStorage.synchronize { _ in }
        let mine = try await mac.withCurrentSnapshot { _, root in
            FileManager.default.fileExists(atPath: root.appendingPathComponent("mine.bean").path)
        }
        XCTAssertTrue(mine)
    }

    func testLinkedFolderIsReadButNotWritten() async throws {
        let root = try directory(), folder = root.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let main = folder.appendingPathComponent("main.bean")
        try Data("; base\n".utf8).write(to: main)
        let workspace = LocalLedgerWorkspace(rootDirectory: root.appendingPathComponent("ledger"))
        try await workspace.commit(changes: [.write(Data("; base\n".utf8), to: "main.bean")]) { _ in }
        let storage = DiskFolderLocalStorage(workspace: workspace,
            configuration: .init(id: UUID(), bookmark: Data(), folderName: "folder", path: folder.path),
            ledgerID: UUID(), entrypoint: "main.bean", location: .directory(folder),
            publishRefusal: { root in
                let text = (try? String(contentsOf: root.appendingPathComponent("main.bean"), encoding: .utf8)) ?? ""
                return text.contains("invented.interest") ? "held back" : nil
            }, validator: { _, _ in })
        try await storage.adoptBase(["main.bean": DiskFolderDigest.sha256(Data("; base\n".utf8))])

        try Data(Self.plugin.utf8).write(to: main)
        let opened = try await storage.reconcile()
        XCTAssertEqual(opened.imported, ["main.bean"])
        try await workspace.commit(expectedRevisionID: try await revisionID(workspace),
                                   changes: [.write(Data("; mine\n".utf8), to: "mine.bean")]) { _ in }
        _ = try await storage.reconcile()
        let held = try await storage.status()
        XCTAssertEqual(held.phase, .failed)
        XCTAssertEqual(held.message, "held back")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mine.bean").path))

        try Data("; plugin removed\n".utf8).write(to: main)
        _ = try await storage.reconcile()
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mine.bean").path))
        let cleared = try await storage.status().phase
        XCTAssertEqual(cleared, .synced)
    }

    func testNoticeNamesAFewPlugins() {
        XCTAssertEqual(LedgerPluginNames.short(["a.b"]), "a.b")
        XCTAssertEqual(LedgerPluginNames.short(["a", "b", "c", "d"]).contains("d"), false)
        XCTAssertTrue(LedgerPluginNames.short(["a", "b", "c", "d"]).contains("4"))
        XCTAssertTrue(LedgerPluginNames.list(["a", "b", "c", "d"]).contains("d"))
    }

    func testStreamCacheRemembersThePlugins() throws {
        let root = try directory(), stream = root.appendingPathComponent("one.records")
        try Data("{}\n".utf8).write(to: stream)
        let version = String(repeating: "ab", count: 32)
        let cache = LocalCanonicalStreamCache(runtimeRoot: root, fingerprint: "build")
        XCTAssertNil(cache.unsupportedPlugins(version))
        cache.store(stream, sourceVersion: version, descriptor: .init(version: 1, entries: 1, bytes: 3,
            sha256: String(repeating: "0", count: 64), unsupportedPlugins: ["invented.interest"]))
        XCTAssertEqual(LocalCanonicalStreamCache(runtimeRoot: root, fingerprint: "build").unsupportedPlugins(version),
                       ["invented.interest"])
    }
}
