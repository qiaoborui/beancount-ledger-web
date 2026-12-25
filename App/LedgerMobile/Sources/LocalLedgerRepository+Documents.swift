import Foundation

/// 附件 in a local ledger. The engine lists the `document` entries; the files
/// themselves, and those no entry names, are read from the generation's tree.
extension LocalLedgerRepository {
    static let maximumDocumentBytes = 25 * 1024 * 1024
    private static let documentsFolder = "documents"

    /// `/api/ledger/documents`.
    private struct DocumentList: Decodable {
        struct Entry: Decodable {
            let date: String
            let account: String
            let path: String
            let tags: [String]
            let links: [String]
            let sourceFile: String?
            let sourceLine: Int?
            let transactions: [LedgerDocumentTransaction]
        }
        let documents: [Entry]
        let roots: [String]
        let accounts: [String]
    }

    /// What one write does, worked out on the revision it is committed to.
    private struct DocumentPlan: Sendable {
        let revisionID: UUID
        let preview: LedgerDocumentWritePreview
        /// Whose header gets `preview.addedLink`.
        let transaction: TransactionSource?
    }

    // MARK: Reading

    func documents() async throws -> LedgerDocumentsSnapshot {
        try await withDocumentList { try Self.documentsSnapshot(revisionID: $0, root: $1, response: $2) }
    }

    /// A copy of a document's file under its own name. The generation it is
    /// read from may be cleaned up while a preview or share is still open.
    func documentFile(path: String) async throws -> URL {
        let data = try await workspace.readFileSnapshot(at: path).data
        let files = FileManager.default
        let parent = files.temporaryDirectory.appendingPathComponent("LedgerDocuments", isDirectory: true)
        for old in (try? files.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let created = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate
            if let created, Date().timeIntervalSince(created) > 60 * 60 { try? files.removeItem(at: old) }
        }
        let folder = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent((path as NSString).lastPathComponent)
        #if os(iOS)
        try data.write(to: copy, options: .completeFileProtectionUnlessOpen)
        #else
        try data.write(to: copy)
        #endif
        return copy
    }

    private static func documentsSnapshot(revisionID: UUID, root: URL,
                                          response: LocalLedgerResponse) throws -> LedgerDocumentsSnapshot {
        let list = try response.decode(DocumentList.self)
        var documents = list.documents.compactMap { entry -> LedgerDocument? in
            let file = fileVersion(entry.path, in: root)
            // The read model is cached by the .bean files alone, so a file
            // Beancount found by itself may be gone; nothing records it then.
            if entry.sourceFile == nil, file == nil { return nil }
            return LedgerDocument(date: entry.date, account: entry.account, path: entry.path, tags: entry.tags,
                links: entry.links, sourceFile: entry.sourceFile, sourceLine: entry.sourceLine,
                exists: file != nil, bytes: file?.bytes, modified: file?.modified, transactions: entry.transactions)
        }
        let named = Set(documents.map { LedgerDocumentText.key($0.path) })
        let accounts = Set(list.accounts)
        let folders = [documentsFolder, LedgerAppLayout.directory + "/" + documentsFolder]
        var unregistered: [String: LedgerUnregisteredDocument] = [:]
        for folder in Set(folders + list.roots) {
            let isRoot = list.roots.contains(folder)
            for file in files(under: folder, in: root) where !named.contains(LedgerDocumentText.key(file.path)) {
                let path = file.path, bytes = file.bytes ?? 0
                let inner = folder == "." ? path : String(path.dropFirst(folder.count + 1))
                let name = (path as NSString).lastPathComponent
                let account = inner.split(separator: "/").dropLast().joined(separator: ":")
                let known = accounts.contains(account) ? account : nil
                let date = LedgerDocumentText.date(ofFileName: name)
                if isRoot, let known, let date, name.dropFirst(10).first == "." {
                    // Beancount finds this one on the next load.
                    unregistered[path] = nil
                    if !documents.contains(where: { $0.path == path }) {
                        documents.append(LedgerDocument(date: date, account: known, path: path, tags: [], links: [],
                            sourceFile: nil, sourceLine: nil, exists: true, bytes: bytes, modified: file.modified, transactions: []))
                    }
                } else if folders.contains(folder) || date != nil, !documents.contains(where: { $0.path == path }) {
                    // A root may be the ledger itself, so elsewhere only a
                    // dated file counts as an attachment.
                    if unregistered[path]?.suggestedAccount == nil {
                        unregistered[path] = .init(path: path, bytes: bytes, modified: file.modified,
                                                    suggestedDate: date, suggestedAccount: known)
                    }
                }
            }
        }
        return LedgerDocumentsSnapshot(revisionID: revisionID,
            documents: documents.sorted { $0.date == $1.date ? $0.path < $1.path : $0.date > $1.date },
            unregistered: unregistered.values.sorted { $0.path < $1.path })
    }

    /// Regular files under `folder`, without hidden ones, ledger sources and
    /// the archived bills of the import flow.
    private static func files(under folder: String, in root: URL) -> [LedgerDocumentFileVersion] {
        let base = folder == "." ? root : root.appendingPathComponent(folder)
        guard let enumerator = FileManager.default.enumerator(atPath: base.path) else { return [] }
        var result: [LedgerDocumentFileVersion] = []
        while let inner = enumerator.nextObject() as? String {
            if (inner as NSString).lastPathComponent.hasPrefix(".") {
                enumerator.skipDescendants()
                continue
            }
            let path = folder == "." ? inner : folder + "/" + inner
            if path.range(of: #"(^|/)transactions/\d{4}/documents/imports(/|$)"#, options: .regularExpression) != nil {
                enumerator.skipDescendants()
                continue
            }
            guard enumerator.fileAttributes?[.type] as? FileAttributeType == .typeRegular,
                  !["bean", "beancount"].contains((path as NSString).pathExtension.lowercased()) else { continue }
            result.append(.init(path: path, bytes: (enumerator.fileAttributes?[.size] as? NSNumber)?.intValue ?? 0,
                                modified: enumerator.fileAttributes?[.modificationDate] as? Date))
        }
        return result
    }

    private static func fileVersion(_ path: String, in root: URL) -> LedgerDocumentFileVersion? {
        guard let url = try? documentURL(path, in: root),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return .init(path: path, bytes: (attributes[.size] as? NSNumber)?.intValue ?? 0,
                     modified: attributes[.modificationDate] as? Date)
    }

    private static func documentURL(_ path: String, in root: URL) throws -> URL {
        guard !path.contains("\0"), path.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw LocalLedgerWorkspace.WorkspaceError.invalidRelativePath(path)
        }
        return root.appendingPathComponent(path)
    }

    // MARK: Writing

    func previewDocument(_ draft: LedgerDocumentDraft, existing path: String? = nil) async throws -> LedgerDocumentWritePreview {
        try await plan(draft, existing: path).preview
    }

    func addDocument(_ draft: LedgerDocumentDraft, data: Data) async throws {
        try Self.checkSize(data)
        let plan = try await plan(draft, existing: nil), entrypoint = descriptor.entrypoint
        try await commitFileChange(expecting: plan.revisionID) { root in
            try Self.writeNewFile(data, to: plan.preview.path, in: root)
            try Self.apply(plan, in: root, entrypoint: entrypoint)
        }
    }

    func registerDocument(_ draft: LedgerDocumentDraft, existing path: String) async throws {
        let plan = try await plan(draft, existing: path), entrypoint = descriptor.entrypoint
        try await commitFileChange(expecting: plan.revisionID) { root in
            try Self.apply(plan, in: root, entrypoint: entrypoint)
        }
    }

    func updateDocument(_ document: LedgerDocument, date: String, account: String, tags: [String]) async throws {
        let tags = try Self.cleanTags(tags)
        try Self.check(date: date, account: account)
        let (revisionID, current, _) = try await locate(document)
        guard let file = current.sourceFile, let line = current.sourceLine else {
            // `option "documents"` found it: writing a directive takes over.
            return try await registerDocument(.init(name: "", fileExtension: "", account: account, date: date, tags: tags),
                                              existing: current.path)
        }
        try await commitFileChange(expecting: revisionID) { root in
            try Self.changeDirective(file: file, line: line, in: root) { directive in
                var directive = directive
                directive.date = date
                directive.account = account
                directive.tags = tags
                return directive
            }
        }
    }

    func restoreDocument(_ document: LedgerDocument, data: Data) async throws {
        try Self.checkSize(data)
        let (revisionID, current, _) = try await locate(document)
        try await commitFileChange(expecting: revisionID) { root in
            try Self.writeNewFile(data, to: current.path, in: root)
        }
    }

    func removeDocument(_ document: LedgerDocument, deletingFile: Bool) async throws {
        let (revisionID, current, others) = try await locate(document)
        // Another directive for the same file would lose it.
        let isShared = others.contains { LedgerDocumentText.key($0.path) == LedgerDocumentText.key(current.path) }
        guard current.sourceFile != nil || deletingFile else {
            throw LocalLedgerError.operationFailed(String(localized: "账本按 documents 选项自动收录这个文件，删除文件后才会移除"))
        }
        try await commitFileChange(expecting: revisionID) { root in
            if let file = current.sourceFile, let line = current.sourceLine {
                try Self.changeDirective(file: file, line: line, in: root) { _ in nil }
            }
            if deletingFile, !isShared, current.exists {
                try FileManager.default.removeItem(at: Self.documentURL(current.path, in: root))
            }
        }
    }

    /// `document` as the current revision has it, and every other one. A
    /// write elsewhere may have moved its line since the page read it.
    private func locate(_ document: LedgerDocument) async throws -> (UUID, LedgerDocument, [LedgerDocument]) {
        let snapshot = try await documents()
        func isSame(_ other: LedgerDocument) -> Bool {
            other.path == document.path && other.sourceFile == document.sourceFile && other.date == document.date
                && other.account == document.account && other.tags == document.tags && other.links == document.links
        }
        let matches = snapshot.documents.indices.filter { isSame(snapshot.documents[$0]) }
        guard let index = matches.first(where: { snapshot.documents[$0].sourceLine == document.sourceLine })
                ?? (matches.count == 1 ? matches.first : nil) else {
            throw LocalLedgerWorkspace.WorkspaceError.staleRevision
        }
        var others = snapshot.documents
        let current = others.remove(at: index)
        return (snapshot.revisionID, current, others)
    }

    private func plan(_ draft: LedgerDocumentDraft, existing: String?) async throws -> DocumentPlan {
        let tags = try Self.cleanTags(draft.tags)
        try Self.check(date: draft.date, account: draft.account)
        guard let revisionID = try await workspace.currentRevision()?.id else { throw LocalLedgerError.previewRequired }
        if let source = draft.transaction, source.hash != nil {
            // The engine refuses a source whose text changed since it was read.
            _ = try await transactionDetail(source: source, expectedRevisionID: revisionID)
        }
        let entrypoint = descriptor.entrypoint
        return try await withDocumentList { current, root, response in
            guard current == revisionID else { throw LocalLedgerWorkspace.WorkspaceError.staleRevision }
            let documents = try Self.documentsSnapshot(revisionID: current, root: root, response: response).documents
            let entryText = (try? String(contentsOf: root.appendingPathComponent(entrypoint), encoding: .utf8)) ?? ""
            let path: String
            if let existing {
                guard Self.fileVersion(existing, in: root) != nil,
                      !existing.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                      !documents.contains(where: { $0.sourceFile != nil && $0.path == existing }) else {
                    throw LocalLedgerWorkspace.WorkspaceError.staleRevision
                }
                path = existing
            } else {
                path = Self.newPath(for: draft, entryText: entryText, documents: documents, root: root)
                // A folder on this device skips such files, which would then
                // read as deleted there.
                guard DiskFolderPaths.isTracked(path) else {
                    throw LocalLedgerError.operationFailed(String(localized: "账本不保存这种临时文件，请换一个文件"))
                }
            }
            let month = LedgerAppLayout.place("transactions/\(draft.date.prefix(4))/\(draft.date.dropFirst(5).prefix(2)).bean",
                                              entryText: entryText)
            var link: String?, addedLink: String?
            if let source = draft.transaction {
                let text = try Self.source(source.file, in: root)
                guard let present = LedgerDocumentText.link(ofTransactionAt: source.line, in: text) else {
                    throw LocalLedgerWorkspace.WorkspaceError.staleRevision
                }
                if present.isEmpty {
                    addedLink = LedgerDocumentText.newLink(date: draft.date, in: Self.sources(in: root))
                }
                link = addedLink ?? present
            }
            let directive = LedgerDocumentText.Directive(date: draft.date, account: draft.account,
                path: LedgerAppLayout.relative(path, from: month), tags: tags, links: link.map { [$0] } ?? [])
            return DocumentPlan(revisionID: current,
                preview: .init(path: path, sourceFile: month, directive: directive.text, addedLink: addedLink),
                transaction: draft.transaction)
        }
    }

    private static func newPath(for draft: LedgerDocumentDraft, entryText: String, documents: [LedgerDocument],
                                root: URL) -> String {
        let folder = LedgerAppLayout.place(documentsFolder + "/" + draft.account.replacingOccurrences(of: ":", with: "/"),
                                           entryText: entryText)
        // A missing document's place stays free for its own file.
        var taken = Set(documents.map { LedgerDocumentText.key($0.path) })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? [] {
            taken.insert(LedgerDocumentText.key(folder + "/" + name))
        }
        var copy = 1
        while true {
            let path = folder + "/" + LedgerDocumentText.fileName(date: draft.date, name: draft.name,
                                                                  fileExtension: draft.fileExtension, copy: copy)
            if !taken.contains(LedgerDocumentText.key(path)) { return path }
            copy += 1
        }
    }

    private static func apply(_ plan: DocumentPlan, in root: URL, entrypoint: String) throws {
        if let link = plan.preview.addedLink, let source = plan.transaction {
            guard let text = LedgerDocumentText.addingLink(link, toTransactionAt: source.line,
                                                           of: try Self.source(source.file, in: root)) else {
                throw LocalLedgerWorkspace.WorkspaceError.staleRevision
            }
            try Data(text.utf8).write(to: documentURL(source.file, in: root))
        }
        let month = plan.preview.sourceFile, url = try documentURL(month, in: root)
        var text = ""
        if FileManager.default.fileExists(atPath: url.path) {
            text = try source(month, in: root)
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Ledger content, the same line the engine writes; not UI text.
            let date = plan.preview.directive.prefix(7)
            text = "; \(date) 交易记录\n"
        }
        try Data(LedgerDocumentText.appending(plan.preview.directive, to: text).utf8).write(to: url)
        if month.hasPrefix(LedgerAppLayout.directory + "/") {
            try LedgerAppLayout.include(month, root: root, entrypoint: entrypoint)
        } else {
            try LedgerAppLayout.appendInclude(of: month, to: entrypoint, root: root)
        }
    }

    private static func changeDirective(file: String, line: Int, in root: URL,
                                        _ change: (LedgerDocumentText.Directive) -> LedgerDocumentText.Directive?) throws {
        guard let text = LedgerDocumentText.changing(line: line, of: try source(file, in: root), change) else {
            throw LocalLedgerError.operationFailed(String(localized: "这条附件记录的写法无法自动修改，请在账本文件中编辑"))
        }
        try Data(text.utf8).write(to: documentURL(file, in: root))
    }

    private static func writeNewFile(_ data: Data, to path: String, in root: URL) throws {
        let url = try documentURL(path, in: root)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw LocalLedgerError.operationFailed(String(localized: "账本里已经有这个文件：\(path)"))
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .withoutOverwriting)
    }

    private static func source(_ file: String, in root: URL) throws -> String {
        guard let text = String(data: try Data(contentsOf: documentURL(file, in: root)), encoding: .utf8) else {
            throw LocalLedgerError.invalidConfiguration(String(localized: "文件需要使用 UTF-8 编码"))
        }
        return text
    }

    /// Every ledger source, to see which links are taken.
    private static func sources(in root: URL) -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: root.path) else { return [] }
        return enumerator.compactMap { $0 as? String }
            .filter { $0.hasSuffix(".bean") || $0.hasSuffix(".beancount") }
            .compactMap { try? source($0, in: root) }
    }

    private static func check(date: String, account: String) throws {
        guard LedgerWidgetLink.isValidDay(date) else {
            throw LocalLedgerError.operationFailed(String(localized: "附件日期无效"))
        }
        let parts = account.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count > 1, parts.allSatisfy({ part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
        }) else { throw LocalLedgerError.operationFailed(String(localized: "请选择附件所属的账户")) }
    }

    private static func cleanTags(_ tags: [String]) throws -> [String] {
        var result: [String] = []
        for tag in tags {
            let tag = tag.trimmingCharacters(in: .whitespaces).drop { $0 == "#" }
            guard tag.range(of: ##"^[^\s"#^;(){},|~*]+$"##, options: .regularExpression) != nil else {
                throw LocalLedgerError.operationFailed(String(localized: "标签不能为空，也不能包含空格或特殊符号"))
            }
            if !result.contains(String(tag)) { result.append(String(tag)) }
        }
        return result
    }

    static func checkSize(_ data: Data) throws {
        guard data.count <= maximumDocumentBytes else {
            throw LocalLedgerError.operationFailed(String(localized: "附件不能超过 25 MB"))
        }
    }
}
