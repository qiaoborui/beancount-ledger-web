import Foundation

/// 附件 on the open local ledger. Every write is one validated revision that is
/// then presented, like `editRecurring`.
extension LedgerSession {
    func documents() async throws -> LedgerDocumentsSnapshot {
        throw LedgerRepositoryError.capabilityUnavailable("documents")
    }

    /// A readable URL of a document's file, for previews and sharing.
    func documentFile(path: String) async throws -> URL {
        throw LedgerRepositoryError.capabilityUnavailable("documents")
    }

    func previewDocument(_ draft: LedgerDocumentDraft) async throws -> LedgerDocumentWritePreview {
        throw LedgerRepositoryError.capabilityUnavailable("documents")
    }

    /// Copies `file` into the ledger and writes its directive.
    func addDocument(_ draft: LedgerDocumentDraft, file: URL) async throws {
        throw LedgerRepositoryError.capabilityUnavailable("documents")
    }

    /// Writes a directive for a file that is already in the documents folder.
    func registerDocument(_ draft: LedgerDocumentDraft, existing: LedgerUnregisteredDocument) async throws {
        throw LedgerRepositoryError.capabilityUnavailable("documents")
    }

    /// Rewrites a document's directive (date, account, tags); the file stays in place.
    func updateDocument(_ document: LedgerDocument, date: String, account: String, tags: [String]) async throws {
        throw LedgerRepositoryError.capabilityUnavailable("documents")
    }

    /// Puts `file` where a missing document's directive expects it.
    func restoreDocument(_ document: LedgerDocument, file: URL) async throws {
        throw LedgerRepositoryError.capabilityUnavailable("documents")
    }

    /// Removes the directive, and the file too when asked.
    func removeDocument(_ document: LedgerDocument, deletingFile: Bool) async throws {
        throw LedgerRepositoryError.capabilityUnavailable("documents")
    }
}
