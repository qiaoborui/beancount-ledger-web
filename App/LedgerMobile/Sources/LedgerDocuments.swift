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
    /// When the file was last written.
    var modified: Date?
    let transactions: [LedgerDocumentTransaction]

    var id: String { "\(sourceFile ?? ""):\(sourceLine ?? 0):\(path)" }
    var file: LedgerDocumentFileVersion { .init(path: path, bytes: bytes, modified: modified) }
}

/// A file in the documents folder that the ledger has no record of.
struct LedgerUnregisteredDocument: Codable, Equatable, Identifiable, Sendable {
    let path: String
    let bytes: Int
    var modified: Date?
    /// From the `YYYY-MM-DD.` prefix of the name and the folder, when they say.
    let suggestedDate: String?
    let suggestedAccount: String?

    var id: String { path }
    var file: LedgerDocumentFileVersion { .init(path: path, bytes: bytes, modified: modified) }
}

struct LedgerDocumentsSnapshot: Equatable, Sendable {
    var revisionID: UUID
    /// Newest first.
    var documents: [LedgerDocument]
    var unregistered: [LedgerUnregisteredDocument]

    /// Every attachment file that is there, recorded or not.
    var files: [LedgerDocumentFileVersion] { documents.filter(\.exists).map(\.file) + unregistered.map(\.file) }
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

/// The text and names 附件 writes into a ledger.
enum LedgerDocumentText {
    /// A `document` directive's first line, taken apart so that a rewrite
    /// keeps what it does not change.
    struct Directive: Equatable {
        var date: String
        var account: String
        /// With its quotes and escapes.
        var quotedPath: String
        var tags: [String]
        var links: [String]
        /// From the `;`, or empty.
        var comment: String

        init(date: String, account: String, path: String, tags: [String], links: [String]) {
            self.date = date
            self.account = account
            quotedPath = "\"" + path.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"") + "\""
            self.tags = tags
            self.links = links
            comment = ""
        }

        init?(line: String) {
            let pattern = #"^(\d{4}[-/]\d{1,2}[-/]\d{1,2})[ \t]+document[ \t]+([^\s"]+)[ \t]*("(?:[^"\\]|\\.)*")([^;]*)(;.*)?$"#
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
            func group(_ index: Int) -> String { Range(match.range(at: index), in: line).map { String(line[$0]) } ?? "" }
            date = group(1)
            account = group(2)
            quotedPath = group(3)
            let marks = group(4).split(whereSeparator: \.isWhitespace)
            tags = marks.filter { $0.hasPrefix("#") }.map { String($0.dropFirst()) }
            links = marks.filter { $0.hasPrefix("^") }.map { String($0.dropFirst()) }
            comment = group(5)
        }

        var text: String {
            ([date, "document", account, quotedPath] + tags.map { "#" + $0 } + links.map { "^" + $0 }
                + (comment.isEmpty ? [] : [comment])).joined(separator: " ")
        }
    }

    // MARK: Lines

    /// Lines without their `\n`; a `\r` stays on its line. Swift takes "\r\n"
    /// as one character, so this works on bytes.
    static func lines(_ text: String) -> [String] {
        text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func splitReturn(_ line: String) -> (text: String, ending: String) {
        line.utf8.last == 13 ? (String(decoding: line.utf8.dropLast(), as: UTF8.self), "\r") : (line, "")
    }

    /// `text` with the directive on `line` (1-based) replaced, or removed
    /// with its metadata when `change` returns nil. Nil when the line is not a
    /// document directive.
    static func changing(line: Int, of text: String, _ change: (Directive) -> Directive?) -> String? {
        var lines = lines(text)
        guard lines.indices.contains(line - 1) else { return nil }
        let (content, ending) = splitReturn(lines[line - 1])
        guard let directive = Directive(line: content) else { return nil }
        if let changed = change(directive) {
            lines[line - 1] = changed.text + ending
            return lines.joined(separator: "\n")
        }
        func isBlank(_ index: Int) -> Bool { lines[index].allSatisfy(\.isWhitespace) }
        var end = line
        while end < lines.count, let first = lines[end].first, first == " " || first == "\t", !isBlank(end) { end += 1 }
        // One of the two blank lines that would now meet goes as well.
        if end < lines.count, isBlank(end), line == 1 || isBlank(line - 2) { end += 1 }
        lines.removeSubrange((line - 1)..<end)
        return lines.joined(separator: "\n")
    }

    /// Appends a directive after a blank line, as the engine appends entries.
    static func appending(_ directive: String, to text: String) -> String {
        let separator = text.isEmpty ? "" : text.utf8.last == 10 ? "\n" : "\n\n"
        return text + separator + directive + "\n"
    }

    // MARK: Links

    private static let linkPattern = ##"\^[^\s"#^;]+"##

    /// The header of the transaction on `line`: the links written on it and
    /// where the next one goes, before any comment. A narration may span
    /// lines, so the header ends at the first line break outside quotes.
    private static func transactionHeader(line: Int, of text: String) -> (links: [String], insertion: Int)? {
        let bytes = Array(text.utf8)
        var start = 0
        for _ in 1..<max(line, 1) {
            guard let next = bytes[start...].firstIndex(of: 10) else { return nil }
            start = next + 1
        }
        guard line > 0, start < bytes.count else { return nil }
        var index = start, quoted = false, bare: [UInt8] = []
        while index < bytes.count {
            let byte = bytes[index]
            if quoted {
                if byte == 92 { index += 1 } else if byte == 34 { quoted = false }
            } else if byte == 34 {
                quoted = true
                bare.append(32)
            } else if byte == 10 || byte == 59 {
                break
            } else {
                bare.append(byte)
            }
            index += 1
        }
        let header = String(decoding: bare, as: UTF8.self)
        guard !quoted, header.range(of: #"^\d{4}[-/]\d{1,2}[-/]\d{1,2}[ \t]+(txn|[*!&#?%A-Z])([ \t\r]|$)"#,
                                    options: .regularExpression) != nil else { return nil }
        var insertion = min(index, bytes.count)
        while insertion > start, [32, 9, 13].contains(bytes[insertion - 1]) { insertion -= 1 }
        var links: [String] = [], rest = header[...]
        while let range = rest.range(of: linkPattern, options: .regularExpression) {
            links.append(String(rest[range].dropFirst()))
            rest = rest[range.upperBound...]
        }
        return (links, insertion)
    }

    /// The link a document shares with the transaction on `line`: one made
    /// for a document if it has one, else its first. An empty string when it
    /// has none; nil when the line is not a transaction.
    static func link(ofTransactionAt line: Int, in text: String) -> String? {
        guard let links = transactionHeader(line: line, of: text)?.links else { return nil }
        return links.first { $0.hasPrefix("doc-") } ?? links.first ?? ""
    }

    static func addingLink(_ link: String, toTransactionAt line: Int, of text: String) -> String? {
        guard let header = transactionHeader(line: line, of: text) else { return nil }
        let bytes = Array(text.utf8)
        return String(decoding: bytes[..<header.insertion] + Array(" ^\(link)".utf8) + bytes[header.insertion...], as: UTF8.self)
    }

    /// `doc-YYYYMMDD-n` with the first `n` past every one the ledger uses.
    static func newLink(date: String, in texts: [String]) -> String {
        let prefix = "doc-" + date.replacingOccurrences(of: "-", with: "") + "-"
        var last = 0
        for text in texts {
            var rest = text[...]
            while let range = rest.range(of: "^" + prefix) {
                rest = rest[range.upperBound...]
                last = max(last, Int(rest.prefix { $0.isASCII && $0.isNumber }) ?? 0)
            }
        }
        return prefix + String(last + 1)
    }

    // MARK: Names

    /// `<date>.<name>.<ext>`, safe in every place a ledger is kept (Git,
    /// iCloud, a folder on another system) and at most 255 bytes long.
    static func fileName(date: String, name: String, fileExtension: String, copy: Int = 1) -> String {
        let suffix = fileExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(16)
        var clean = String(String.UnicodeScalarView(name.precomposedStringWithCanonicalMapping.unicodeScalars.map { scalar in
            let unsafe = "/\\:\"*?<>|".unicodeScalars.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)
            return unsafe ? "-" : scalar
        }))
        if !suffix.isEmpty, clean.lowercased().hasSuffix("." + suffix) { clean = String(clean.dropLast(suffix.count + 1)) }
        if clean.hasPrefix(date) { clean = String(clean.dropFirst(date.count)) }
        clean = clean.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        while clean.utf8.count > 180 { clean.removeLast() }
        // Ledger content, not UI text.
        if clean.isEmpty { clean = "附件" }
        return "\(date).\(clean)" + (copy > 1 ? "-\(copy)" : "") + (suffix.isEmpty ? "" : ".\(suffix)")
    }

    /// The `YYYY-MM-DD` a file name starts with.
    static func date(ofFileName name: String) -> String? {
        let day = String(name.prefix(10))
        guard LedgerWidgetLink.isValidDay(day), let next = name.dropFirst(10).first, !next.isNumber else { return nil }
        return day
    }

    /// Paths that a file system may take for the same file.
    static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
}
