import Foundation
import XCTest
@testable import LedgerMobile

/// A ledger linked to a Beancount folder on disk: the pure decisions
/// (`DiskFolderReconcile`, `DiskChangeDebouncer`, `LedgerEditorURLTemplate`)
/// and `DiskFolderLocalStorage` against a real workspace and folder.
final class DiskFolderSyncTests: XCTestCase {
    // MARK: Three-way decisions

    func testPlanSortsEachPathIntoOneDecision() {
        let base = ["main.bean": "a", "food.bean": "f", "old.bean": "o", "both.bean": "b", "same.bean": "s"]
        let local = ["main.bean": "a2", "food.bean": "f", "both.bean": "b-app", "same.bean": "s2", "new-app.bean": "n"]
        let disk = ["main.bean": "a", "food.bean": "f2", "both.bean": "b-disk", "same.bean": "s2", "old.bean": "o",
                    "new-disk.bean": "d"]

        let plan = DiskFolderReconcile.plan(base: base, local: local, disk: disk)

        // The app changed main.bean, added new-app.bean and deleted old.bean.
        XCTAssertEqual(plan.toExport, ["main.bean", "new-app.bean", "old.bean"])
        // The editor changed food.bean and added new-disk.bean.
        XCTAssertEqual(plan.toImport, ["food.bean", "new-disk.bean"])
        XCTAssertEqual(plan.conflicts, ["both.bean"])
        // Both sides made the same edit: only the base moves.
        XCTAssertEqual(plan.settled, ["same.bean"])
        XCTAssertFalse(plan.isQuiet)
    }

    func testPlanIsQuietWhenFolderMatchesTheApp() {
        let digests = ["main.bean": "a", "accounts.bean": "b"]
        XCTAssertTrue(DiskFolderReconcile.plan(base: digests, local: digests, disk: digests).isQuiet)
        // A file both sides deleted leaves only the base to forget.
        let plan = DiskFolderReconcile.plan(base: ["gone.bean": "g"], local: [:], disk: [:])
        XCTAssertTrue(plan.isQuiet)
        XCTAssertEqual(plan.settled, ["gone.bean"])
    }

    func testFirstLinkToAnEmptyFolderExportsEverything() {
        let plan = DiskFolderReconcile.plan(base: [:], local: ["main.bean": "a", "accounts.bean": "b"], disk: [:])
        XCTAssertEqual(plan.toExport, ["accounts.bean", "main.bean"])
        XCTAssertTrue(plan.toImport.isEmpty)
    }

    func testResolvingMovesTheBaseToTheChosenSide() {
        let base = ["both.bean": "b"], local = ["both.bean": "b-app"], disk = ["both.bean": "b-disk"]

        let keepApp = DiskFolderReconcile.resolving(["both.bean"], keepingLocal: true, base: base, local: local, disk: disk)
        XCTAssertEqual(DiskFolderReconcile.plan(base: keepApp, local: local, disk: disk).toExport, ["both.bean"])

        let keepDisk = DiskFolderReconcile.resolving(["both.bean"], keepingLocal: false, base: base, local: local, disk: disk)
        XCTAssertEqual(DiskFolderReconcile.plan(base: keepDisk, local: local, disk: disk).toImport, ["both.bean"])
    }

    // MARK: Paths

    func testTrackedPathsSkipHiddenItemsAndEditorScratchFiles() {
        for path in ["main.bean", "2026/12.bean", "imports/alipay-config.yaml", "documents/receipt.pdf"] {
            XCTAssertTrue(DiskFolderPaths.isTracked(path), path)
        }
        for path in [".git/HEAD", ".vscode/settings.json", ".DS_Store", ".main.bean.swp", "main.bean~", "4913",
                     "#main.bean#", "node_modules/x/index.js", "notes/.hidden/a.bean", "main.bean.orig", "", "a//b.bean"] {
            XCTAssertFalse(DiskFolderPaths.isTracked(path), path)
        }
    }

    func testSourcePathsAndEntrypoint() {
        XCTAssertEqual(DiskFolderPaths.relativeSourcePath("main.bean"), "main.bean")
        XCTAssertEqual(DiskFolderPaths.relativeSourcePath("/var/x/generations/abc/workspace/2026/12.bean"), "2026/12.bean")
        XCTAssertNil(DiskFolderPaths.relativeSourcePath("../outside.bean"))
        XCTAssertNil(DiskFolderPaths.relativeSourcePath("/etc/passwd"))

        XCTAssertEqual(DiskFolderPaths.entrypoint(among: ["accounts.bean", "main.bean"]), "main.bean")
        XCTAssertEqual(DiskFolderPaths.entrypoint(among: ["home.bean", "2026/01.bean"]), "home.bean")
        XCTAssertNil(DiskFolderPaths.entrypoint(among: ["a.bean", "b.bean"]))
        XCTAssertNil(DiskFolderPaths.entrypoint(among: ["README.md"]))
    }

    // MARK: Debounce

    func testDebouncerWaitsForQuietButNotForever() {
        let start = Date(timeIntervalSince1970: 1_000)
        var debouncer = DiskChangeDebouncer(quietInterval: 0.3, maximumDelay: 1)
        XCTAssertNil(debouncer.deadline)

        debouncer.record(at: start)
        XCTAssertEqual(debouncer.deadline, start.addingTimeInterval(0.3))
        XCTAssertFalse(debouncer.fire(at: start.addingTimeInterval(0.2)))

        // A save storm keeps pushing the deadline, up to the maximum delay.
        for step in 1...8 { debouncer.record(at: start.addingTimeInterval(Double(step) * 0.2)) }
        XCTAssertEqual(debouncer.deadline, start.addingTimeInterval(1))
        XCTAssertTrue(debouncer.fire(at: start.addingTimeInterval(1)))
        XCTAssertFalse(debouncer.hasPending)
        XCTAssertFalse(debouncer.fire(at: start.addingTimeInterval(5)))
    }

    func testDebouncerDefersEventsDuringTheAppsOwnWrites() {
        let start = Date(timeIntervalSince1970: 2_000)
        var debouncer = DiskChangeDebouncer(quietInterval: 0.3, maximumDelay: 1)
        debouncer.suppress(until: start.addingTimeInterval(1.5))
        debouncer.record(at: start.addingTimeInterval(0.1))
        // The event is kept, not dropped: it fires once the write window ends.
        XCTAssertEqual(debouncer.deadline, start.addingTimeInterval(1.5))
        XCTAssertFalse(debouncer.fire(at: start.addingTimeInterval(1)))
        XCTAssertTrue(debouncer.fire(at: start.addingTimeInterval(1.5)))
        XCTAssertNil(debouncer.suppressedUntil)
    }

    // MARK: Editor URLs

    func testEditorTemplateExpansion() {
        let path = "/tmp/Ledger Files/账本/main.bean"
        XCTAssertEqual(LedgerEditorURLTemplate.expand("vscode://file/{path}:{line}:{column}", path: path, line: 42)?.absoluteString,
                       "vscode://file/tmp/Ledger%20Files/%E8%B4%A6%E6%9C%AC/main.bean:42")
        XCTAssertEqual(LedgerEditorURLTemplate.expand("vscode://file/{path}:{line}:{column}", path: "/tmp/a.bean", line: 42, column: 5)?.absoluteString,
                       "vscode://file/tmp/a.bean:42:5")
        XCTAssertEqual(LedgerEditorURLTemplate.expand("zed://file/{path}:{line}", path: "/tmp/a.bean", line: 7)?.absoluteString,
                       "zed://file/tmp/a.bean:7")
        // Without a line the editor just opens the file.
        XCTAssertEqual(LedgerEditorURLTemplate.expand("vscode://file/{path}:{line}:{column}", path: "/tmp/a.bean", line: nil)?.absoluteString,
                       "vscode://file/tmp/a.bean")
        XCTAssertEqual(LedgerEditorURLTemplate.expand("subl://open?url={url}&line={line}", path: "/tmp/a&b.bean", line: 3)?.absoluteString,
                       "subl://open?url=file:///tmp/a%26b.bean&line=3")
        // An ampersand in a path never splits a query.
        XCTAssertEqual(LedgerEditorURLTemplate.expand("x://open?path={path}&line={line}", path: "/tmp/a&b.bean", line: 3)?.absoluteString,
                       "x://open?path=/tmp/a%26b.bean&line=3")

        XCTAssertNil(LedgerEditorURLTemplate.expand("", path: "/tmp/a.bean", line: 1))
        XCTAssertNil(LedgerEditorURLTemplate.expand("https://example.com/?f={path}", path: "/tmp/a.bean", line: 1))
        XCTAssertNil(LedgerEditorURLTemplate.expand("{path}", path: "/tmp/a.bean", line: 1))
        XCTAssertNil(LedgerEditorURLTemplate.expand("vscode://file/{path}", path: "relative.bean", line: 1))

        XCTAssertTrue(LedgerEditorURLTemplate.isValid(""))
        for preset in LedgerEditorURLTemplate.presets { XCTAssertTrue(LedgerEditorURLTemplate.isValid(preset.template), preset.name) }
        XCTAssertFalse(LedgerEditorURLTemplate.isValid("not a url {path}"))
    }

    // MARK: Messages

    func testValidationMessagesNameFilesInsideTheFolder() {
        let stage = URL(fileURLWithPath: "/var/folders/x/T/ledger/staging/abc/workspace", isDirectory: true)
        let raw = "/private/var/folders/x/T/ledger/staging/abc/workspace/2026/12.bean:14 Invalid amount\n"
            + "/var/folders/x/T/ledger/staging/abc/workspace/main.bean:3 Unknown account"
        let message = DiskFolderMessages.relativize(raw, root: stage)
        XCTAssertEqual(message, "2026/12.bean:14 Invalid amount\nmain.bean:3 Unknown account")
        XCTAssertEqual(DiskFolderMessages.locations(in: message),
                       [DiskFolderSourceLocation(file: "2026/12.bean", line: 14), DiskFolderSourceLocation(file: "main.bean", line: 3)])
        XCTAssertEqual(DiskFolderMessages.locations(in: "no location here"), [])
    }

    func testNoticeSaysWhatThePassDid() {
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertNil(LedgerDiskFolderNotice.make(imported: [], conflicts: [], failure: nil, at: date))
        let reloaded = LedgerDiskFolderNotice.make(imported: ["main.bean"], conflicts: [], failure: nil, at: date)
        XCTAssertEqual(reloaded?.kind, .reloaded)
        XCTAssertEqual(reloaded?.needsAttention, false)
        XCTAssertTrue(reloaded?.message.contains("main.bean") == true)
        XCTAssertEqual(LedgerDiskFolderNotice.make(imported: [], conflicts: ["a.bean"], failure: nil, at: date)?.kind, .conflict)
        let invalid = LedgerDiskFolderNotice.make(imported: ["a.bean"], conflicts: [], failure: "a.bean:2 bad", at: date)
        XCTAssertEqual(invalid?.kind, .invalid)
        XCTAssertEqual(invalid?.locations, [DiskFolderSourceLocation(file: "a.bean", line: 2)])
    }

    // MARK: Storage

    private struct Linked {
        let workspace: LocalLedgerWorkspace
        let folder: URL
        let storage: DiskFolderLocalStorage
    }

    /// Fails a ledger whose entry file contains `ERROR`, naming the line the
    /// way the real validator does: the staging path, then `:line`.
    private let validator: @Sendable (URL, String) async throws -> Void = { root, entry in
        let text = try String(contentsOf: root.appendingPathComponent(entry), encoding: .utf8)
        if let index = text.split(separator: "\n", omittingEmptySubsequences: false).firstIndex(where: { $0.contains("ERROR") }) {
            throw EmbeddedBeancountValidator.ValidationError(message: root.appendingPathComponent(entry).path + ":\(index + 1) bad entry")
        }
    }

    private func linked(_ files: [String: String]) async throws -> Linked {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("DiskFolderSyncTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let workspace = LocalLedgerWorkspace(rootDirectory: root.appendingPathComponent("ledger", isDirectory: true))
        try await workspace.commit(changes: files.map { LocalLedgerWorkspace.Change.write(Data($0.value.utf8), to: $0.key) }) { _ in }
        let folder = root.appendingPathComponent("Ledger Folder", isDirectory: true)
        for (path, text) in files { try write(text, to: path, in: folder) }
        let configuration = LocalDiskFolderConfiguration(id: UUID(), bookmark: Data(), folderName: "Ledger Folder", path: folder.path)
        let storage = DiskFolderLocalStorage(workspace: workspace, configuration: configuration, ledgerID: UUID(),
            entrypoint: "main.bean", location: .directory(folder), validator: validator)
        try await storage.adoptBase(files.mapValues { DiskFolderDigest.sha256(Data($0.utf8)) })
        return Linked(workspace: workspace, folder: folder, storage: storage)
    }

    private func write(_ text: String, to path: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    private func read(_ path: String, in folder: URL) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
    }

    private func ledgerFile(_ path: String, _ linked: Linked) async throws -> String? {
        try await linked.workspace.withCurrentSnapshot { _, root in
            let url = root.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try String(contentsOf: url, encoding: .utf8)
        }
    }

    private func appEdit(_ files: [String: String?], _ linked: Linked) async throws {
        let current = try await linked.workspace.currentRevision()
        let revision = try await linked.workspace.commit(expectedRevisionID: current?.id, changes: files.map { path, text in
            text.map { LocalLedgerWorkspace.Change.write(Data($0.utf8), to: path) } ?? .remove(path)
        }) { _ in }
        await linked.storage.didCommit(revision)
    }

    func testExternalEditIsValidatedAndBecomesTheLedger() async throws {
        let linked = try await linked(["main.bean": "include \"food.bean\"\n", "food.bean": "; lunch\n"])
        let before = try await linked.workspace.currentRevision()?.id

        try write("; lunch\n; dinner\n", to: "food.bean", in: linked.folder)
        try write("; new\n", to: "2026/12.bean", in: linked.folder)
        try write("scratch", to: ".food.bean.swp", in: linked.folder)
        let outcome = try await linked.storage.reconcile()

        XCTAssertEqual(outcome.imported, ["2026/12.bean", "food.bean"])
        XCTAssertNil(outcome.failure)
        XCTAssertNotNil(outcome.revisionID)
        let value1 = try await linked.workspace.currentRevision()?.id
        XCTAssertNotEqual(value1, before)
        let value2 = try await ledgerFile("food.bean", linked)
        XCTAssertEqual(value2, "; lunch\n; dinner\n")
        let value3 = try await ledgerFile("2026/12.bean", linked)
        XCTAssertEqual(value3, "; new\n")
        let value4 = try await ledgerFile(".food.bean.swp", linked)
        XCTAssertNil(value4)
        let value5 = try await linked.storage.status().phase
        XCTAssertEqual(value5, .synced)

        // Nothing changed since: the next pass is quiet and publishes nothing.
        let quiet = try await linked.storage.reconcile()
        XCTAssertEqual(quiet, DiskFolderLocalStorage.Outcome())
    }

    func testExternalDeletionIsImported() async throws {
        let linked = try await linked(["main.bean": "; main\n", "old.bean": "; old\n"])
        try FileManager.default.removeItem(at: linked.folder.appendingPathComponent("old.bean"))
        let outcome = try await linked.storage.reconcile()
        XCTAssertEqual(outcome.imported, ["old.bean"])
        let value6 = try await ledgerFile("old.bean", linked)
        XCTAssertNil(value6)
    }

    func testInvalidExternalEditKeepsTheLastValidLedger() async throws {
        let linked = try await linked(["main.bean": "; ok\n"])
        let before = try await linked.workspace.currentRevision()?.id

        try write("; ok\nERROR here\n", to: "main.bean", in: linked.folder)
        let outcome = try await linked.storage.reconcile()

        XCTAssertEqual(outcome.failure, "main.bean:2 bad entry")
        XCTAssertTrue(outcome.imported.isEmpty)
        let value7 = try await linked.workspace.currentRevision()?.id
        XCTAssertEqual(value7, before)
        let value8 = try await ledgerFile("main.bean", linked)
        XCTAssertEqual(value8, "; ok\n")
        let status = try await linked.storage.status()
        XCTAssertEqual(status.phase, .failed)
        XCTAssertEqual(status.message, "main.bean:2 bad entry")
        // The broken file on disk is left alone.
        XCTAssertEqual(try read("main.bean", in: linked.folder), "; ok\nERROR here\n")

        // Fixing it in the editor brings the ledger forward again.
        try write("; ok\n; fixed\n", to: "main.bean", in: linked.folder)
        let fixed = try await linked.storage.reconcile()
        XCTAssertNil(fixed.failure)
        XCTAssertEqual(fixed.imported, ["main.bean"])
        let value9 = try await linked.storage.status().phase
        XCTAssertEqual(value9, .synced)
    }

    func testAppWritesReachTheFolderAndDoNotReloadThemselves() async throws {
        let linked = try await linked(["main.bean": "; main\n", "food.bean": "; food\n", "old.bean": "; old\n"])

        try await appEdit(["food.bean": "; food\n; coffee\n", "2026/12.bean": "; december\n", "old.bean": nil], linked)

        XCTAssertEqual(try read("food.bean", in: linked.folder), "; food\n; coffee\n")
        XCTAssertEqual(try read("2026/12.bean", in: linked.folder), "; december\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: linked.folder.appendingPathComponent("old.bean").path))
        let revision = try await linked.workspace.currentRevision()?.id
        let value10 = try await linked.storage.status().phase
        XCTAssertEqual(value10, .synced)

        // The watcher's pass after the app's own write finds nothing to do.
        let quiet = try await linked.storage.reconcile()
        XCTAssertTrue(quiet.imported.isEmpty && quiet.exported.isEmpty && quiet.conflicts.isEmpty)
        let value11 = try await linked.workspace.currentRevision()?.id
        XCTAssertEqual(value11, revision)
    }

    func testBinaryFilesCrossBothWaysUnchanged() async throws {
        let linked = try await linked(["main.bean": "; main\n"])
        let bytes = Data((0...255).map { UInt8($0) } + [0x0D, 0x0A, 0x00, 0xFF, 0xFE])
        let mine = "documents/Assets/Cash/2026-01-02.收据.pdf", theirs = "documents/Assets/Cash/2026-01-03.scan.jpg"
        let current = try await linked.workspace.currentRevision()
        let revision = try await linked.workspace.commit(expectedRevisionID: current?.id, changes: [.write(bytes, to: mine)]) { _ in }
        await linked.storage.didCommit(revision)
        XCTAssertEqual(try Data(contentsOf: linked.folder.appendingPathComponent(mine)), bytes)

        try bytes.write(to: linked.folder.appendingPathComponent(theirs))
        let outcome = try await linked.storage.reconcile()
        XCTAssertEqual(outcome.imported, [theirs])
        let imported = try await linked.workspace.readFileSnapshot(at: theirs).data
        XCTAssertEqual(imported, bytes)
    }

    func testChangesToDifferentFilesMergeBothWays() async throws {
        let linked = try await linked(["main.bean": "; main\n", "food.bean": "; food\n", "rent.bean": "; rent\n"])

        // The editor saved rent.bean before the watcher's pass ran; the app writes food.bean.
        try write("; rent\n; december\n", to: "rent.bean", in: linked.folder)
        try await appEdit(["food.bean": "; food\n; tea\n"], linked)

        XCTAssertEqual(try read("food.bean", in: linked.folder), "; food\n; tea\n")
        XCTAssertEqual(try read("rent.bean", in: linked.folder), "; rent\n; december\n")
        let value12 = try await ledgerFile("rent.bean", linked)
        XCTAssertEqual(value12, "; rent\n; december\n")
        let value13 = try await ledgerFile("food.bean", linked)
        XCTAssertEqual(value13, "; food\n; tea\n")
        let value14 = try await linked.storage.status().phase
        XCTAssertEqual(value14, .synced)
    }

    func testSameFileChangedOnBothSidesIsNeverOverwritten() async throws {
        let linked = try await linked(["main.bean": "; main\n", "food.bean": "; food\n"])

        try write("; food\n; from the editor\n", to: "food.bean", in: linked.folder)
        try await appEdit(["food.bean": "; food\n; from the app\n"], linked)

        XCTAssertEqual(try read("food.bean", in: linked.folder), "; food\n; from the editor\n")
        let value15 = try await ledgerFile("food.bean", linked)
        XCTAssertEqual(value15, "; food\n; from the app\n")
        let status = try await linked.storage.status()
        XCTAssertEqual(status.phase, .conflicted)
        XCTAssertEqual(status.conflictPaths, ["food.bean"])

        let export = try await linked.storage.exportConflictVersions()
        XCTAssertEqual(try read("app/food.bean", in: export), "; food\n; from the app\n")
        XCTAssertEqual(try read("folder/food.bean", in: export), "; food\n; from the editor\n")

        // Keeping the folder's version imports it, validated.
        let resolved = try await linked.storage.resolveConflicts(keepingLocal: false) { _ in }
        XCTAssertEqual(resolved.phase, .synced)
        let value16 = try await ledgerFile("food.bean", linked)
        XCTAssertEqual(value16, "; food\n; from the editor\n")
    }

    func testKeepingTheAppsVersionWritesItOverTheFolder() async throws {
        let linked = try await linked(["main.bean": "; main\n", "food.bean": "; food\n"])
        try write("; food\n; from the editor\n", to: "food.bean", in: linked.folder)
        try await appEdit(["food.bean": "; food\n; from the app\n"], linked)

        let resolved = try await linked.storage.resolveConflicts(keepingLocal: true) { _ in }

        XCTAssertEqual(resolved.phase, .synced)
        XCTAssertEqual(try read("food.bean", in: linked.folder), "; food\n; from the app\n")
    }

    func testUnchangedFolderAfterRelaunchIsQuiet() async throws {
        let linked = try await linked(["main.bean": "; main\n"])
        // A second storage on the same state, as after a relaunch.
        let relaunched = DiskFolderLocalStorage(workspace: linked.workspace, configuration: linked.storage.configuration,
            ledgerID: linked.storage.ledgerID, entrypoint: "main.bean", location: .directory(linked.folder), validator: validator)
        let outcome = try await relaunched.reconcile()
        XCTAssertEqual(outcome, DiskFolderLocalStorage.Outcome())
        let value17 = try await relaunched.status().mode
        XCTAssertEqual(value17, .disk)
    }
}
