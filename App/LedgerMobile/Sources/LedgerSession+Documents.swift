import Foundation

/// 附件 on the open local ledger. Every write is one validated revision that is
/// then presented, like `editRecurring`.
extension LedgerSession {
    private func documentRepository() throws -> LocalLedgerRepository {
        guard phase == .ready, let localRepository else { throw LedgerRepositoryError.capabilityUnavailable("documents") }
        return localRepository
    }

    /// Runs `operation` and drops its result when the ledger was locked or
    /// switched meanwhile.
    private func withDocuments<Value: Sendable>(
        _ operation: (LocalLedgerRepository) async throws -> Value
    ) async throws -> Value {
        let repository = try documentRepository()
        let value = try await operation(repository)
        guard phase == .ready, localRepository === repository else { throw CancellationError() }
        return value
    }

    func documents() async throws -> LedgerDocumentsSnapshot {
        try await withDocuments { try await $0.documents() }
    }

    /// A readable URL of a document's file, for previews and sharing.
    func documentFile(path: String) async throws -> URL {
        try await withDocuments { try await $0.documentFile(path: path) }
    }

    /// What `addDocument` writes, or `registerDocument` for a file already there.
    func previewDocument(_ draft: LedgerDocumentDraft,
                         existing: LedgerUnregisteredDocument? = nil) async throws -> LedgerDocumentWritePreview {
        try await withDocuments { try await $0.previewDocument(draft, existing: existing?.path) }
    }

    /// Copies `file` into the ledger and writes its directive.
    func addDocument(_ draft: LedgerDocumentDraft, file: URL) async throws {
        let data = try await Self.documentData(at: file)
        try await withDocuments { try await $0.addDocument(draft, data: data) }
        await refresh()
    }

    /// Writes a directive for a file that is already in the documents folder.
    func registerDocument(_ draft: LedgerDocumentDraft, existing: LedgerUnregisteredDocument) async throws {
        try await withDocuments { try await $0.registerDocument(draft, existing: existing.path) }
        await refresh()
    }

    /// Rewrites a document's directive (date, account, tags); the file stays in place.
    func updateDocument(_ document: LedgerDocument, date: String, account: String, tags: [String]) async throws {
        try await withDocuments { try await $0.updateDocument(document, date: date, account: account, tags: tags) }
        await refresh()
    }

    /// Puts `file` where a missing document's directive expects it.
    func restoreDocument(_ document: LedgerDocument, file: URL) async throws {
        let data = try await Self.documentData(at: file)
        try await withDocuments { try await $0.restoreDocument(document, data: data) }
        await refresh()
    }

    /// Removes the directive, and the file too when asked.
    func removeDocument(_ document: LedgerDocument, deletingFile: Bool) async throws {
        try await withDocuments { try await $0.removeDocument(document, deletingFile: deletingFile) }
        await refresh()
    }

    /// Reads a picked file, which may be outside the sandbox, off the main
    /// actor. The size is checked first so a huge file is never loaded.
    private nonisolated static func documentData(at file: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            if let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size > LocalLedgerRepository.maximumDocumentBytes {
                throw LocalLedgerError.operationFailed(String(localized: "附件不能超过 25 MB"))
            }
            let data = try Data(contentsOf: file)
            try LocalLedgerRepository.checkSize(data)
            return data
        }.value
    }
}
