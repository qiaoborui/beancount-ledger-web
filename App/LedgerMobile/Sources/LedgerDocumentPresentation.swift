import Foundation

// What the 附件 pages show, worked out from the snapshot without any view.

enum LedgerDocumentKind: String, CaseIterable, Sendable {
    case pdf, image, table, other

    init(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "pdf": self = .pdf
        case let ext where LedgerAgentAttachments.imageExtensions.contains(ext): self = .image
        case "csv", "tsv", "xlsx", "xlsm", "xls", "numbers", "ods": self = .table
        default: self = .other
        }
    }

    init(path: String) { self.init(fileExtension: (path as NSString).pathExtension) }

    var title: String {
        switch self {
        case .pdf: "PDF"
        case .image: String(localized: "图片")
        case .table: String(localized: "表格")
        case .other: String(localized: "其他")
        }
    }
}

/// A document file's name taken apart: `2026-10-18.搬家发票.pdf`.
struct LedgerDocumentFileName: Equatable, Sendable {
    /// The `YYYY-MM-DD` prefix; nil when there is none or it is no real day.
    let date: String?
    /// The name without the date and the extension.
    let name: String
    let fileExtension: String

    init(path: String) {
        let file = (path as NSString).lastPathComponent
        fileExtension = (file as NSString).pathExtension
        let stem = (file as NSString).deletingPathExtension
        let prefix = String(stem.prefix(10))
        guard prefix.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              LedgerDateRange.parse(prefix) != nil else {
            date = nil
            name = stem.isEmpty ? file : stem
            return
        }
        date = prefix
        let rest = stem.dropFirst(10).drop { ".-_ ".contains($0) }
        name = rest.isEmpty ? stem : String(rest)
    }

    /// A display name that can be part of a file name and of a quoted string
    /// in the ledger: no separators, quotes, control characters or leading dots.
    static func sanitized(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:\"").union(.controlCharacters).union(.newlines)
        let cleaned = raw.components(separatedBy: forbidden).joined(separator: " ")
        return String(cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespaces)).prefix(80))
    }
}

struct LedgerDocumentMonth: Identifiable, Equatable {
    /// `YYYY-MM`.
    let id: String
    let documents: [LedgerDocument]

    /// The month, with its year when that is not the current one.
    func title(today: String) -> String {
        guard let date = LedgerDateRange.parse(id + "-01") else { return id }
        return id.prefix(4) == today.prefix(4) ? LedgerDateLabel.month(date) : LedgerDateLabel.yearMonth(date)
    }
}

struct LedgerDocumentFolder: Identifiable, Equatable {
    let account: String
    /// Newest first.
    let documents: [LedgerDocument]
    var id: String { account }
}

struct LedgerDocumentFolderGroup: Identifiable, Equatable {
    enum Kind: String, CaseIterable { case balance, income, expense, other }
    let kind: Kind
    let folders: [LedgerDocumentFolder]

    var id: Kind { kind }
    var count: Int { folders.reduce(0) { $0 + $1.documents.count } }
    var title: String {
        switch kind {
        case .balance: String(localized: "资产与信用")
        case .income: String(localized: "收入")
        case .expense: String(localized: "支出")
        case .other: String(localized: "其他")
        }
    }
}

extension LedgerDocument {
    var kind: LedgerDocumentKind { LedgerDocumentKind(path: path) }
    var name: String { LedgerDocumentFileName(path: path).name }
    /// Only a directive written in the ledger can be changed or removed;
    /// `option "documents"` finds the others by itself.
    var isWritten: Bool { sourceFile != nil && sourceLine != nil }
}

enum LedgerDocumentPresentation {
    static let maximumBytes = LedgerAgentAttachments.maximumBytes

    // MARK: List

    /// The types present, most common first in the fixed order of the chips.
    static func kindCounts(_ documents: [LedgerDocument]) -> [(kind: LedgerDocumentKind, count: Int)] {
        let counts = Dictionary(grouping: documents, by: \.kind).mapValues(\.count)
        return LedgerDocumentKind.allCases.compactMap { kind in counts[kind].map { (kind, $0) } }
    }

    static func filtered(_ documents: [LedgerDocument], kind: LedgerDocumentKind?, query: String,
                         labels: [String: String]) -> [LedgerDocument] {
        let blank = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return documents.filter { document in
            guard kind == nil || document.kind == kind else { return false }
            guard !blank else { return true }
            let text = [document.path, document.date, document.account, labels[document.account] ?? ""]
                + document.tags.map { "#" + $0 } + document.transactions.flatMap { [$0.payee, $0.narration] }
            return LedgerGlobalSearch.matches(text.joined(separator: " "), query: query)
        }
    }

    /// Newest month first; documents keep the order they came in.
    static func months(_ documents: [LedgerDocument]) -> [LedgerDocumentMonth] {
        Dictionary(grouping: documents) { String($0.date.prefix(7)) }
            .map { LedgerDocumentMonth(id: $0.key, documents: $0.value.sorted(by: newer)) }
            .sorted { $0.id > $1.id }
    }

    /// Accounts by kind, the one used most recently first.
    static func folderGroups(_ documents: [LedgerDocument]) -> [LedgerDocumentFolderGroup] {
        let folders = Dictionary(grouping: documents, by: \.account)
            .map { LedgerDocumentFolder(account: $0.key, documents: $0.value.sorted(by: newer)) }
            .sorted { lhs, rhs in
                let (left, right) = (lhs.documents.first?.date ?? "", rhs.documents.first?.date ?? "")
                return left == right ? lhs.account < rhs.account : left > right
            }
        let grouped = Dictionary(grouping: folders) { groupKind($0.account) }
        return LedgerDocumentFolderGroup.Kind.allCases.compactMap { kind in
            grouped[kind].map { LedgerDocumentFolderGroup(kind: kind, folders: $0) }
        }
    }

    private static func groupKind(_ account: String) -> LedgerDocumentFolderGroup.Kind {
        switch account.split(separator: ":").first {
        case "Assets", "Liabilities": .balance
        case "Income": .income
        case "Expenses": .expense
        default: .other
        }
    }

    private static func newer(_ lhs: LedgerDocument, _ rhs: LedgerDocument) -> Bool {
        lhs.date == rhs.date ? lhs.path < rhs.path : lhs.date > rhs.date
    }

    /// The document after the ledger changed: the same directive, or the one
    /// that names the same file when lines moved.
    static func current(_ document: LedgerDocument, in snapshot: LedgerDocumentsSnapshot) -> LedgerDocument? {
        let same = snapshot.documents.filter { $0.path == document.path }
        return same.first { $0.id == document.id }
            ?? same.filter { $0.sourceFile == document.sourceFile }
                .min { abs(($0.sourceLine ?? 0) - (document.sourceLine ?? 0)) < abs(($1.sourceLine ?? 0) - (document.sourceLine ?? 0)) }
            ?? same.first
    }

    // MARK: Text

    /// "12/19", with the year in front when that is not the current one.
    static func shortDate(_ raw: String, today: String) -> String {
        let parts = raw.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return raw }
        let day = "\(parts[1])/\(parts[2])"
        return raw.prefix(4) == today.prefix(4) ? day : "\(parts[0])/" + day
    }

    static func longDate(_ raw: String) -> String {
        LedgerDateRange.parse(raw).map(LedgerDateLabel.yearMonthDay) ?? raw
    }

    static func accountLabel(_ account: String, labels: [String: String]) -> String {
        if let label = labels[account], !label.isEmpty { return label }
        return account.split(separator: ":").last.map(String.init) ?? account
    }

    /// "住宿 · 关联 1 笔", or the first tag when no transaction shares a link.
    static func detail(_ document: LedgerDocument, labels: [String: String]) -> String {
        var parts = [accountLabel(document.account, labels: labels)]
        if !document.transactions.isEmpty {
            parts.append(String(localized: "关联 \(document.transactions.count) 笔"))
        } else if let tag = document.tags.first {
            parts.append("#" + tag)
        }
        return parts.joined(separator: " · ")
    }

    static func attentionDetail(_ snapshot: LedgerDocumentsSnapshot) -> String {
        let (loose, missing) = (snapshot.unregistered.count, snapshot.missing.count)
        if missing == 0 { return String(localized: "\(loose) 个文件没有登记") }
        if loose == 0 { return String(localized: "\(missing) 条记录找不到文件") }
        return String(localized: "\(loose) 个文件没有登记，\(missing) 条记录找不到文件")
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// A name as shown while amounts are hidden: file names often carry one.
    static func hidingAmounts(_ text: String) -> String {
        text.replacingOccurrences(of: #"[¥￥$€£]\s*\d[\d,]*(?:\.\d+)?|(?<![\d.])\d[\d,]*\.\d{1,2}(?![\d.])|\d[\d,]*(?:\.\d+)?(?=元)"#,
                                  with: "••••", options: .regularExpression)
    }

    // MARK: Adding

    /// The account a document of this transaction belongs to: the category it
    /// was spent on or earned from, or its first account.
    static func account(for transaction: LedgerTransaction) -> String? {
        let categories = transaction.postings.filter {
            $0.account.hasPrefix("Expenses:") || $0.account.hasPrefix("Income:")
        }
        return categories.max { abs($0.amount) < abs($1.amount) }?.account ?? transaction.postings.first?.account
    }

    /// The same transaction after a write moved its line or changed its hash
    /// (adding a document gives it a link).
    static func current(_ transaction: LedgerTransaction, in rows: [LedgerTransaction]) -> LedgerTransaction? {
        rows.filter {
            $0.source.file == transaction.source.file && $0.date == transaction.date && $0.payee == transaction.payee
                && $0.narration == transaction.narration && $0.postings == transaction.postings
        }
        .min { abs($0.source.line - transaction.source.line) < abs($1.source.line - transaction.source.line) }
    }

    /// The one transaction a file is about: the recognized amounts are tried
    /// in order, and the nearest day wins. Two equally near ones are told apart
    /// by a payee the file mentions; otherwise nothing is suggested.
    static func suggestion(_ facts: LedgerDocumentFacts, in rows: [LedgerTransaction],
                           maximumDays: Int = 31) -> (transaction: LedgerTransaction, amount: Int)? {
        for amount in facts.amounts {
            let matches: [(row: LedgerTransaction, days: Int)] = rows.compactMap { row in
                guard row.postings.contains(where: { $0.amount.magnitude == amount.magnitude }) else { return nil }
                guard let date = facts.date else { return (row, 0) }
                guard let days = days(from: date, to: row.date), days <= maximumDays else { return nil }
                return (row, days)
            }
            guard let nearest = matches.map(\.days).min() else { continue }
            let best = matches.filter { $0.days == nearest }.map(\.row)
            if best.count == 1 { return (best[0], amount) }
            let named = best.filter { row in
                [row.payee, row.narration].contains { $0.count >= 2 && facts.text.localizedCaseInsensitiveContains($0) }
            }
            return named.count == 1 ? (named[0], amount) : nil
        }
        return nil
    }

    private static func days(from start: String, to end: String) -> Int? {
        guard let first = LedgerDateRange.parse(start), let last = LedgerDateRange.parse(end) else { return nil }
        return LedgerDateRange.calendar.dateComponents([.day], from: first, to: last).day.map(abs)
    }

    /// The days to look for a transaction in, around the file's own date.
    static func searchDays(around date: String, days: Int = 31) -> (start: String, end: String)? {
        guard let day = LedgerDateRange.parse(date),
              let start = LedgerDateRange.calendar.date(byAdding: .day, value: -days, to: day),
              let end = LedgerDateRange.calendar.date(byAdding: .day, value: days, to: day) else { return nil }
        return (LedgerDateRange.format(start), LedgerDateRange.format(end))
    }
}

/// What the device read from a file.
struct LedgerDocumentFacts: Equatable, Sendable {
    /// In minor units, the likeliest total first.
    var amounts: [Int] = []
    var date: String?
    var text = ""

    init(amounts: [Int] = [], date: String? = nil, text: String = "") {
        self.amounts = amounts
        self.date = date
        self.text = text
    }

    init(text: String) {
        self.text = text
        let lines = text.components(separatedBy: .newlines)
        amounts = Self.amounts(in: lines)
        date = Self.date(in: lines)
    }

    /// The words before a total, the surest first.
    private static let totals = ["价税合计", "实付", "应付", "合计", "总计", "总额", "total", "amount due", "金额"]

    private static func amounts(in lines: [String]) -> [Int] {
        var found: [(minor: Int, rank: Int)] = []
        for (index, line) in lines.enumerated() {
            let lowered = line.lowercased()
            let rank = totals.firstIndex { lowered.contains($0) }
            var values = values(in: line)
            // A receipt may set the figure under its word.
            if rank != nil, values.isEmpty, index + 1 < lines.count { values = Self.values(in: lines[index + 1]) }
            for value in values {
                found.append((value.minor, rank ?? (value.symbol ? totals.count : totals.count + 1)))
            }
        }
        var seen = Set<Int>()
        return found.sorted { $0.rank == $1.rank ? $0.minor > $1.minor : $0.rank < $1.rank }
            .compactMap { seen.insert($0.minor).inserted ? $0.minor : nil }
            .prefix(8).map { $0 }
    }

    private static func values(in line: String) -> [(minor: Int, symbol: Bool)] {
        let pattern = #"([¥￥$€£]\s*)?(?<![\d.,])(\d{1,3}(?:,\d{3})+(?:\.\d{1,2})?|\d+(?:\.\d{1,2})?)(?![\d%]|[.,]\d)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let text = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: text.length)).compactMap { match in
            let symbol = match.range(at: 1).location != NSNotFound
            let raw = text.substring(with: match.range(at: 2)).replacingOccurrences(of: ",", with: "")
            // A bare whole number is a quantity, a page or an invoice number.
            guard symbol || raw.range(of: #"\.\d{2}$"#, options: .regularExpression) != nil,
                  let value = ExactBookkeepingAmount.parse(raw), value > 0, value < 1_000_000_000 else { return nil }
            return (NSDecimalNumber(decimal: value * 100).intValue, symbol)
        }
    }

    private static func date(in lines: [String]) -> String? {
        let named = lines.filter { line in ["日期", "时间", "date"].contains { line.lowercased().contains($0) } }
        for line in named + lines {
            if let date = date(in: line) { return date }
        }
        return nil
    }

    private static func date(in line: String) -> String? {
        let pattern = #"(?<!\d)(20\d{2})\s*[-./年]\s*(\d{1,2})\s*[-./月]\s*(\d{1,2})(?!\d)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let text = line as NSString
        for match in regex.matches(in: line, range: NSRange(location: 0, length: text.length)) {
            let parts = (1...3).compactMap { Int(text.substring(with: match.range(at: $0))) }
            guard parts.count == 3 else { continue }
            let raw = String(format: "%04d-%02d-%02d", parts[0], parts[1], parts[2])
            if let day = LedgerDateRange.parse(raw), LedgerDateRange.format(day) == raw { return raw }
        }
        return nil
    }
}
