import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerDocumentsTests: XCTestCase {
    // MARK: Text

    func testDirectiveKeepsWhatARewriteDoesNotChange() throws {
        let text = "; head\r\n2026-10-18 document Expenses:Food \"a \\\"b\\\";#c.pdf\"  #old ^doc-1 ; note\r\n  key: 1\r\n; tail"
        let changed = LedgerDocumentText.changing(line: 2, of: text) {
            var directive = $0
            directive.date = "2026-10-19"
            directive.tags = ["trip"]
            return directive
        }
        XCTAssertEqual(changed, "; head\r\n2026-10-19 document Expenses:Food \"a \\\"b\\\";#c.pdf\" #trip ^doc-1 ; note\r\n  key: 1\r\n; tail")
        XCTAssertNil(LedgerDocumentText.changing(line: 1, of: text) { $0 })
        XCTAssertNil(LedgerDocumentText.changing(line: 9, of: text) { $0 })
    }

    func testRemovingADirectiveTakesItsMetadataAndOneBlankLine() {
        let text = "; a\n\n2026-10-18 document A:B \"x.pdf\"\n  key: 1\n\n; b\n"
        XCTAssertEqual(LedgerDocumentText.changing(line: 3, of: text) { _ in nil }, "; a\n\n; b\n")
        XCTAssertEqual(LedgerDocumentText.changing(line: 1, of: "2026-10-18 document A:B \"x.pdf\"\n; b\n") { _ in nil }, "; b\n")
        let last = "; a\n" + LedgerDocumentText.appending("2026-10-18 document A:B \"x.pdf\"", to: "")
        XCTAssertEqual(LedgerDocumentText.changing(line: 2, of: last) { _ in nil }, "; a\n")
    }

    func testLinksGoOnTheHeaderBeforeItsComment() {
        let text = "\n2026-10-18 * \"Shop; #1\" \"Two\nlines ^no\" #tag ; why ^no\n  A:B  1 CNY\n"
        XCTAssertEqual(LedgerDocumentText.link(ofTransactionAt: 2, in: text), "")
        XCTAssertEqual(LedgerDocumentText.addingLink("doc-1", toTransactionAt: 2, of: text),
                       "\n2026-10-18 * \"Shop; #1\" \"Two\nlines ^no\" #tag ^doc-1 ; why ^no\n  A:B  1 CNY\n")
        XCTAssertEqual(LedgerDocumentText.addingLink("doc-1", toTransactionAt: 1, of: "2026-10-18 ! \"x\"\r\n  A:B 1 CNY\r\n"),
                       "2026-10-18 ! \"x\" ^doc-1\r\n  A:B 1 CNY\r\n")
        XCTAssertEqual(LedgerDocumentText.link(ofTransactionAt: 1, in: "2026-10-18 * \"x\" ^trip ^doc-2"), "doc-2")
        XCTAssertEqual(LedgerDocumentText.link(ofTransactionAt: 1, in: "2026-10-18 * \"x\" ^trip ^more"), "trip")
        XCTAssertNil(LedgerDocumentText.link(ofTransactionAt: 1, in: "2026-10-18 open A:B"))
        XCTAssertNil(LedgerDocumentText.link(ofTransactionAt: 0, in: "2026-10-18 * \"x\""))
        XCTAssertNil(LedgerDocumentText.link(ofTransactionAt: 7, in: "2026-10-18 * \"x\""))
    }

    func testNewLinksCountPastTheUsedOnes() {
        XCTAssertEqual(LedgerDocumentText.newLink(date: "2026-10-18", in: []), "doc-20261018-1")
        XCTAssertEqual(LedgerDocumentText.newLink(date: "2026-10-18", in: ["^doc-20261018-2 ^doc-20261019-8", "^doc-20261018-10"]),
                       "doc-20261018-11")
    }

    func testFileNamesAreSafeEverywhere() {
        func name(_ name: String, _ ext: String = "PDF", copy: Int = 1) -> String {
            LedgerDocumentText.fileName(date: "2026-10-18", name: name, fileExtension: ext, copy: copy)
        }
        XCTAssertEqual(name("搬家发票"), "2026-10-18.搬家发票.pdf")
        XCTAssertEqual(name("搬家发票", copy: 2), "2026-10-18.搬家发票-2.pdf")
        XCTAssertEqual(name("../a/b\\c:\"d\"\n"), "2026-10-18.-a-b-c--d--.pdf")
        XCTAssertEqual(name("2026-10-18.scan.pdf"), "2026-10-18.scan.pdf")
        XCTAssertEqual(name(" . ", ""), "2026-10-18.附件")
        XCTAssertLessThanOrEqual(name(String(repeating: "长", count: 400), copy: 12).utf8.count, 255)
        XCTAssertEqual(LedgerDocumentText.date(ofFileName: "2026-10-18.x.pdf"), "2026-10-18")
        XCTAssertNil(LedgerDocumentText.date(ofFileName: "2026-13-18.x.pdf"))
        XCTAssertNil(LedgerDocumentText.date(ofFileName: "scan.pdf"))
    }

    // MARK: Repository

    /// Lists the documents written in the tree, like the Go engine, from
    /// one-line directives with a path relative to their file.
    private actor Engine: LocalLedgerEngine {
        private var discovered: [[String: Any]] = []

        func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data {
            if request.path == "/api/ledger/transactions/detail" {
                throw LocalLedgerError.operationFailed("transaction source changed")
            }
            guard request.path == "/api/ledger/documents", !request.staging else { return Data("{}".utf8) }
            let root = URL(fileURLWithPath: request.workspaceRoot)
            var documents: [[String: Any]] = [], transactions: [(String, Int, String)] = [], roots: [String] = []
            for path in FileManager.default.subpaths(atPath: root.path) ?? [] where path.hasSuffix(".bean") {
                let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
                for (index, line) in LedgerDocumentText.lines(text).enumerated() {
                    if line.hasPrefix("option \"documents\"") { roots.append(String(line.split(separator: "\"")[3])) }
                    if line.contains(" * ") { transactions.append((path, index + 1, line)) }
                    guard let directive = LedgerDocumentText.Directive(line: line) else { continue }
                    let folder = root.appendingPathComponent(path).deletingLastPathComponent()
                    let file = URL(fileURLWithPath: folder.path + "/" + directive.quotedPath.dropFirst().dropLast()).standardizedFileURL
                    documents.append(["date": directive.date, "account": directive.account,
                        "path": String(file.path.dropFirst(root.standardizedFileURL.path.count + 1)),
                        "tags": directive.tags, "links": directive.links, "sourceFile": path, "sourceLine": index + 1])
                }
            }
            for index in documents.indices {
                let links = documents[index]["links"] as? [String] ?? []
                documents[index]["transactions"] = transactions.filter { row in links.contains { row.2.contains("^" + $0) } }
                    .map { ["source": ["file": $0.0, "line": $0.1], "date": "2026-10-18", "payee": "", "narration": "Move"] as [String: Any] }
            }
            return try JSONSerialization.data(withJSONObject: ["documents": documents + discovered, "roots": roots,
                "accounts": ["Assets:Cash", "Expenses:Home:Moving"]])
        }

        func discover(_ path: String) {
            discovered.append(["date": "2026-01-01", "account": "Assets:Cash", "path": path, "tags": [], "links": [], "transactions": []])
        }
    }

    private static let base = "2026-01-01 open Assets:Cash\n2026-01-01 open Expenses:Home:Moving\n"
    private static let pdf = Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF, 0xFE, 0x0D, 0x0A, 0x80])

    private func repository(main: String, files: [String: Data] = [:],
                            engine: Engine = Engine()) async throws -> LocalLedgerRepository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Documents-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let catalog = LocalLedgerCatalog(rootDirectory: root, engine: engine, validator: { _, _ in })
        let repository = catalog.repository(for: try await catalog.create(name: "Documents fixture"))
        let current = try await repository.workspace.currentRevision()
        _ = try await repository.workspace.commit(expectedRevisionID: current?.id,
            changes: [.write(Data(main.utf8), to: "main.bean")] + files.map { .write($0.value, to: $0.key) }) { _ in }
        return repository
    }

    private func text(_ path: String, _ repository: LocalLedgerRepository) async throws -> String {
        String(decoding: try await repository.workspace.readFileSnapshot(at: path).data, as: UTF8.self)
    }

    private func draft(_ name: String = "搬家发票", tags: [String] = ["moving"], transaction: TransactionSource? = nil) -> LedgerDocumentDraft {
        .init(name: name, fileExtension: "pdf", account: "Expenses:Home:Moving", date: "2026-10-18", tags: tags, transaction: transaction)
    }

    func testAddingWritesTheFileTheDirectiveAndTheLinkAtOnce() async throws {
        let main = Self.base + "include \"transactions/2026/09.bean\"\n2026-10-18 * \"Move\"\n  Assets:Cash  -1 CNY\n  Expenses:Home:Moving\n"
        let repository = try await repository(main: main, files: ["transactions/2026/09.bean": Data()])
        let before = try await repository.documents()
        XCTAssertEqual(before.documents, [])
        XCTAssertEqual(before.unregistered, [])

        let source = TransactionSource(file: "main.bean", line: 4, hash: nil)
        let preview = try await repository.previewDocument(draft(transaction: source))
        XCTAssertEqual(preview, LedgerDocumentWritePreview(path: "documents/Expenses/Home/Moving/2026-10-18.搬家发票.pdf",
            sourceFile: "transactions/2026/10.bean",
            directive: "2026-10-18 document Expenses:Home:Moving \"../../documents/Expenses/Home/Moving/2026-10-18.搬家发票.pdf\" #moving ^doc-20261018-1",
            addedLink: "doc-20261018-1"))
        let untouched = try await repository.documents()
        XCTAssertEqual(untouched, before)

        try await repository.addDocument(draft(transaction: source), data: Self.pdf)
        let month = try await text(preview.sourceFile, repository)
        XCTAssertEqual(month, "; 2026-10 交易记录\n\n\(preview.directive)\n")
        let entry = try await text("main.bean", repository)
        XCTAssertTrue(entry.contains("2026-10-18 * \"Move\" ^doc-20261018-1\n"))
        XCTAssertTrue(entry.hasSuffix("include \"transactions/2026/10.bean\"\n"))
        let snapshot = try await repository.documents()
        XCTAssertNotEqual(snapshot.revisionID, before.revisionID)
        let document = try XCTUnwrap(snapshot.documents.first)
        XCTAssertEqual(snapshot.documents.count, 1)
        XCTAssertTrue(document.exists)
        XCTAssertEqual(document.bytes, Self.pdf.count)
        XCTAssertNotNil(document.modified)
        XCTAssertEqual(snapshot.files, [document.file])
        XCTAssertEqual(snapshot.documents(for: source), [document])
        XCTAssertEqual(snapshot.documents(tag: "moving"), [document])
        XCTAssertEqual(snapshot.attentionCount, 0)
        let copy = try await repository.documentFile(path: document.path)
        XCTAssertEqual(try Data(contentsOf: copy), Self.pdf)
        XCTAssertEqual(copy.lastPathComponent, "2026-10-18.搬家发票.pdf")

        // The same name again, for a transaction that now has a link.
        let second = try await repository.previewDocument(draft(transaction: source))
        XCTAssertEqual(second.path, "documents/Expenses/Home/Moving/2026-10-18.搬家发票-2.pdf")
        XCTAssertNil(second.addedLink)
        XCTAssertTrue(second.directive.hasSuffix("^doc-20261018-1"))
    }

    func testAUsersOwnLayoutKeepsAttachmentsInTheAppsFolder() async throws {
        let repository = try await repository(main: Self.base)
        try await repository.addDocument(draft(tags: []), data: Self.pdf)
        let snapshot = try await repository.documents()
        XCTAssertEqual(snapshot.documents.map(\.path), ["beanpilot/documents/Expenses/Home/Moving/2026-10-18.搬家发票.pdf"])
        XCTAssertEqual(snapshot.documents.first?.sourceFile, "beanpilot/transactions/2026/10.bean")
        XCTAssertEqual(snapshot.documents.first?.exists, true)
        let main = try await text("main.bean", repository)
        XCTAssertEqual(main, Self.base + "include \"beanpilot/index.bean\"\n")
        let index = try await text("beanpilot/index.bean", repository)
        XCTAssertTrue(index.hasSuffix("include \"transactions/2026/10.bean\"\n"))
    }

    func testUnregisteredFilesAreFoundAndRegisteredInPlace() async throws {
        let bill = "transactions/2026/documents/imports/2026-09-01_2026-09-30-alipay-1.csv"
        let path = "documents/Assets/Cash/2026-09-02.receipt.pdf"
        let repository = try await repository(main: Self.base + "include \"transactions/2026/09.bean\"\n", files: [
            "transactions/2026/09.bean": Data("2026-09-30 document Assets:Cash \"documents/imports/2026-09-01_2026-09-30-alipay-1.csv\"\n".utf8),
            bill: Self.pdf, "transactions/2026/documents/imports/other.csv": Self.pdf,
            path: Self.pdf, "documents/.hidden": Self.pdf, "documents/note.bean": Data(), "documents/misc/scan.jpg": Self.pdf])
        let before = try await repository.documents()
        XCTAssertEqual(before.documents.map(\.path), [bill])
        XCTAssertTrue(before.unregistered.allSatisfy { $0.modified != nil })
        var undated = before.unregistered
        for index in undated.indices { undated[index].modified = nil }
        XCTAssertEqual(undated, [
            .init(path: path, bytes: Self.pdf.count, suggestedDate: "2026-09-02", suggestedAccount: "Assets:Cash"),
            .init(path: "documents/misc/scan.jpg", bytes: Self.pdf.count, suggestedDate: nil, suggestedAccount: nil),
        ])
        try await repository.registerDocument(draft(tags: []), existing: path)
        let after = try await repository.documents()
        XCTAssertEqual(after.documents.map(\.path), [path, bill])
        XCTAssertEqual(after.unregistered.map(\.path), ["documents/misc/scan.jpg"])
        do {
            try await repository.registerDocument(draft(), existing: path)
            XCTFail("Registered a file twice")
        } catch { XCTAssertEqual(error as? LocalLedgerWorkspace.WorkspaceError, .staleRevision) }
    }

    func testMissingFilesCanBeRestoredUpdatedAndRemoved() async throws {
        let repository = try await repository(main: Self.base
            + "2026-02-01 document Assets:Cash \"docs/a.pdf\" #x ^keep\n2026-02-02 document Assets:Cash \"docs/b.pdf\"\n")
        var snapshot = try await repository.documents()
        XCTAssertEqual(snapshot.missing.map(\.path), ["docs/b.pdf", "docs/a.pdf"])
        let first = snapshot.documents[1]
        try await repository.restoreDocument(first, data: Self.pdf)
        snapshot = try await repository.documents()
        XCTAssertEqual(snapshot.missing.map(\.path), ["docs/b.pdf"])
        do {
            try await repository.restoreDocument(first, data: Self.pdf)
            XCTFail("Overwrote a file")
        } catch { }

        try await repository.updateDocument(first, date: "2026-03-01", account: "Expenses:Home:Moving", tags: ["#y", "y"])
        let main = try await text("main.bean", repository)
        XCTAssertTrue(main.contains("2026-03-01 document Expenses:Home:Moving \"docs/a.pdf\" #y ^keep\n"))
        // `first` is no longer what the ledger says.
        do {
            try await repository.removeDocument(first, deletingFile: true)
            XCTFail("Removed a document that changed")
        } catch { XCTAssertEqual(error as? LocalLedgerWorkspace.WorkspaceError, .staleRevision) }

        snapshot = try await repository.documents()
        try await repository.removeDocument(snapshot.documents[1], deletingFile: true)
        try await repository.removeDocument(snapshot.documents[0], deletingFile: true)
        let end = try await repository.documents()
        XCTAssertEqual(end.documents, [])
        let cleaned = try await text("main.bean", repository)
        XCTAssertEqual(cleaned, Self.base)
        let gone = try? await repository.workspace.readFileSnapshot(at: "docs/a.pdf")
        XCTAssertNil(gone)
    }

    func testAFileTwoDirectivesNameSurvivesOneRemoval() async throws {
        let repository = try await repository(main: Self.base
            + "2026-02-01 document Assets:Cash \"docs/a.pdf\"\n2026-02-02 document Expenses:Home:Moving \"docs/a.pdf\"\n",
            files: ["docs/a.pdf": Self.pdf])
        let before = try await repository.documents()
        try await repository.removeDocument(before.documents[0], deletingFile: true)
        let after = try await repository.documents()
        XCTAssertEqual(after.documents.count, 1)
        XCTAssertEqual(after.missing, [])
    }

    func testDocumentsOptionFilesNeedNoDirective() async throws {
        let engine = Engine()
        await engine.discover("docs/Assets/Cash/2026-01-01.gone.pdf")
        let path = "docs/Assets/Cash/2026-01-02.new.pdf"
        let repository = try await repository(main: "option \"documents\" \"docs\"\n" + Self.base,
            files: [path: Self.pdf, "docs/Assets/Other/2026-01-03.unknown.pdf": Self.pdf, "docs/readme.txt": Self.pdf], engine: engine)
        // The cached model may be older than the files: one it found is gone
        // and one it would find is new.
        let snapshot = try await repository.documents()
        XCTAssertEqual(snapshot.documents.map(\.path), [path])
        XCTAssertNil(snapshot.documents.first?.sourceFile)
        XCTAssertEqual(snapshot.unregistered.map(\.path), ["docs/Assets/Other/2026-01-03.unknown.pdf"])

        do {
            try await repository.removeDocument(snapshot.documents[0], deletingFile: false)
            XCTFail("There is no directive to remove")
        } catch { }
        try await repository.updateDocument(snapshot.documents[0], date: "2026-01-04", account: "Assets:Cash", tags: ["t"])
        let updated = try await repository.documents()
        XCTAssertEqual(updated.documents.map(\.path), [path])
        XCTAssertEqual(updated.documents.first?.tags, ["t"])
        XCTAssertNotNil(updated.documents.first?.sourceFile)
        try await repository.removeDocument(updated.documents[0], deletingFile: true)
        let end = try await repository.documents()
        XCTAssertEqual(end.documents, [])
    }

    func testRefusedWritesPublishNothing() async throws {
        let repository = try await repository(main: Self.base + "2026-10-18 * \"Move\"\n")
        let before = try await repository.documents().revisionID
        func refuses(_ message: String, _ body: () async throws -> Void) async {
            do { try await body(); XCTFail(message) } catch { }
        }
        await refuses("size") { try await repository.addDocument(self.draft(), data: Data(count: 25 * 1024 * 1024 + 1)) }
        await refuses("tag") { try await repository.addDocument(self.draft(tags: ["a b"]), data: Self.pdf) }
        await refuses("changed transaction") {
            try await repository.addDocument(self.draft(transaction: .init(file: "main.bean", line: 3, hash: "old")), data: Self.pdf)
        }
        await refuses("not a transaction") {
            try await repository.addDocument(self.draft(transaction: .init(file: "main.bean", line: 1, hash: nil)), data: Self.pdf)
        }
        await refuses("outside the ledger") {
            try await repository.addDocument(self.draft(transaction: .init(file: "../main.bean", line: 1, hash: nil)), data: Self.pdf)
        }
        var bad = draft()
        bad.account = "Expenses:../x"
        await refuses("account") { try await repository.addDocument(bad, data: Self.pdf) }
        bad = draft()
        bad.date = "2026-02-30"
        await refuses("date") { try await repository.addDocument(bad, data: Self.pdf) }
        bad = draft()
        bad.fileExtension = "tmp"
        await refuses("scratch file") { try await repository.addDocument(bad, data: Self.pdf) }
        let after = try await repository.documents().revisionID
        XCTAssertEqual(after, before)
    }
}
