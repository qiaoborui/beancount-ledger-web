import Foundation

// 附件: the ledger's Beancount `document` directives and the files they name.
//
//     2026-10-18 document Expenses:Home:Moving "documents/Expenses/Home/Moving/2026-10-18.搬家发票.pdf" #moving ^doc-20261018-1
//
// A transaction is related to a document by a shared `^link`, an event by a
// shared `#tag`. Files under `option "documents"` that no directive names are
// found by Beancount itself and have no source line.

/// A transaction that shares a link with a document.
struct LedgerDocumentTransaction: Codable, Equatable, Identifiable, Sendable {
    let source: TransactionSource
    let date: String
    let payee: String
    let narration: String

    var id: String { "\(source.file):\(source.line)" }
}

struct LedgerDocument: Codable, Equatable, Identifiable, Sendable {
    let date: String
    let account: String
    /// The file, relative to the ledger root.
    let path: String
    let tags: [String]
    let links: [String]
    /// Where the directive is written; nil when `option "documents"` found the file.
    let sourceFile: String?
    let sourceLine: Int?
    let exists: Bool
    let bytes: Int?
    let transactions: [LedgerDocumentTransaction]

    var id: String { "\(sourceFile ?? ""):\(sourceLine ?? 0):\(path)" }
}

/// A file in the documents folder that the ledger has no record of.
struct LedgerUnregisteredDocument: Codable, Equatable, Identifiable, Sendable {
    let path: String
    let bytes: Int
    /// From the `YYYY-MM-DD.` prefix of the name and the folder, when they say.
    let suggestedDate: String?
    let suggestedAccount: String?

    var id: String { path }
}

struct LedgerDocumentsSnapshot: Equatable, Sendable {
    var revisionID: UUID
    /// Newest first.
    var documents: [LedgerDocument]
    var unregistered: [LedgerUnregisteredDocument]

    var missing: [LedgerDocument] { documents.filter { !$0.exists } }
    var attentionCount: Int { missing.count + unregistered.count }

    func documents(tag: String) -> [LedgerDocument] { documents.filter { $0.tags.contains(tag) } }
    func documents(for source: TransactionSource) -> [LedgerDocument] {
        documents.filter { $0.transactions.contains { $0.source.file == source.file && $0.source.line == source.line } }
    }
}

/// What the user fills in to add a file or to register one already there.
struct LedgerDocumentDraft: Equatable, Sendable {
    /// The display name, without the date prefix or extension.
    var name: String
    var fileExtension: String
    var account: String
    var date: String
    var tags: [String] = []
    /// The transaction it belongs to; it gets the document's `^link` too.
    var transaction: TransactionSource?
}

/// Exactly what adding a draft writes, for the page's 写入账本 preview.
struct LedgerDocumentWritePreview: Equatable, Sendable {
    /// The file's place, relative to the ledger root.
    let path: String
    /// The `.bean` file the directive goes to.
    let sourceFile: String
    let directive: String
    /// The link added to the transaction; nil when there is none or it has one already.
    let addedLink: String?
}
