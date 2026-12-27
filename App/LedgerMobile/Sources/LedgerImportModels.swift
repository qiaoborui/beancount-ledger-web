import Foundation

struct LedgerImportProviderInfo: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let detail: String
    let extensions: [String]
    let accept: String
    let engine: String?
}

enum LedgerMobileImportCapabilities {
    static let supportsAutomaticEmailImport = false

    static let supportedManualFileExtensions = [
        ".csv", ".tsv", ".txt", ".xlsx", ".xls", ".pdf", ".eml", ".html", ".htm",
        ".ofx", ".qfx", ".qbo", ".qif", ".xml", ".sta", ".mt940", ".940", ".zip",
    ]

    /// Pictures can be picked so the app can say what to do with them.
    static let imageExtensions: Set<String> = [".png", ".jpg", ".jpeg", ".heic", ".heif", ".webp"]

    private static let supportedManualFileExtensionSet = Set(supportedManualFileExtensions)

    static func fileImportProviders(from providers: [LedgerImportProviderInfo]) -> [LedgerImportProviderInfo] {
        providers.filter { $0.id != "gmail-auto" && $0.engine != "gmail" }
    }

    static func supportedExtensions(from providers: [LedgerImportProviderInfo]) -> Set<String> {
        let providerExtensions = normalizedExtensions(providers.flatMap(\.extensions))
            .filter(supportedManualFileExtensionSet.contains)
        return providers.isEmpty
            ? supportedManualFileExtensionSet
            : Set(providerExtensions).union([".zip"])
    }

    private static func normalizedExtensions(_ values: [String]) -> [String] {
        Array(Set(values.map { value in
            let normalized = value.lowercased()
            return normalized.hasPrefix(".") ? normalized : "." + normalized
        })).sorted()
    }
}

struct LedgerGmailStatus: Decodable, Equatable, Sendable {
    let configured: Bool
    let deliveryMode: String
    let connected: Bool
    let email: String?
    let label: String?
    let watchExpiration: Int64?
    let lastSyncAt: String?
    let lastError: String?
    let allowedSenders: [String]
    let oauthRedirectURL: String?

    private enum CodingKeys: String, CodingKey {
        case configured
        case deliveryMode
        case connected
        case email
        case label
        case watchExpiration
        case lastSyncAt
        case lastError
        case allowedSenders
        case oauthRedirectURL = "oauthRedirectUrl"
    }

    var usesServerPush: Bool { deliveryMode.lowercased() == "webhook" }
}

struct LedgerGmailPendingImport: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let importID: String?
    let messageID: String
    let threadID: String?
    let sender: String
    let subject: String
    let receivedAt: String
    let filename: String
    let provider: String?
    let candidateCount: Int
    let status: String
    let error: String?
    let createdAt: String
    let updatedAt: String

    private enum CodingKeys: String, CodingKey {
        case id
        case importID = "importId"
        case messageID = "messageId"
        case threadID = "threadId"
        case sender
        case subject
        case receivedAt
        case filename
        case provider
        case candidateCount
        case status
        case error
        case createdAt
        case updatedAt
    }

    var isReviewable: Bool { status == "ready" }
    var isRetryable: Bool { status == "failed" }
    var isVisible: Bool { status != "committed" && status != "dismissed" }
}

struct LedgerGmailPendingDetail: Decodable, Equatable, Sendable {
    let item: LedgerGmailPendingImport
    let preview: LedgerImportPreview?
}

struct LedgerGmailConnectResponse: Decodable, Equatable, Sendable {
    let url: URL
}

struct LedgerGmailSyncResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let processed: Int?
    let retryPending: Bool?
    let item: LedgerGmailPendingImport?
}

struct LedgerGmailOAuthResult: Equatable, Sendable {
    enum Status: String, Equatable, Sendable {
        case connected
        case error
    }

    let id: UUID
    let status: Status
    let reason: String?
}

enum LedgerImportCommitFailureDisposition: Equatable {
    case failed
    case outcomeUnknown

    init(error: Error) {
        guard let apiError = error as? LedgerAPIError else {
            self = .failed
            return
        }
        switch apiError {
        case .transport, .decoding, .invalidResponse:
            self = .outcomeUnknown
        case .incompatibleServer, .server:
            self = .failed
        }
    }
}

enum LedgerImportCommitReconciliation {
    static func archivedDocument(
        importID: String,
        in documents: [LedgerImportDocument]
    ) -> LedgerImportDocument? {
        let suffix = "-" + importID
        return documents.first { document in
            let filename = document.name ?? document.path.map { ($0 as NSString).lastPathComponent }
            guard let filename else { return false }
            return (filename as NSString).deletingPathExtension.hasSuffix(suffix)
        }
    }
}

struct LedgerImportSelectedFile: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let data: Data

    init(id: UUID = UUID(), name: String, data: Data) {
        self.id = id
        self.name = name
        self.data = data
    }

    var fileExtension: String {
        let value = (name as NSString).pathExtension.lowercased()
        return value.isEmpty ? "" : "." + value
    }

    var isZIP: Bool { fileExtension == ".zip" }
    /// A ZIP, a PDF, or an email with either attached can have a password.
    var canBeLocked: Bool { [".zip", ".pdf", ".eml"].contains(fileExtension) }
    /// A screenshot or photo of a bill, which only Pilot can read.
    var isImage: Bool { LedgerMobileImportCapabilities.imageExtensions.contains(fileExtension) }
}

enum LedgerImportFileValidationError: LocalizedError, Equatable {
    case empty
    case notRegularFile
    case tooLarge
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .empty:
            String(localized: "账单文件为空")
        case .notRegularFile:
            String(localized: "请选择单个账单文件")
        case .tooLarge:
            String(localized: "账单文件超过 10MB")
        case let .unsupported(fileExtension):
            String(localized: "暂不支持 \(fileExtension.isEmpty ? String(localized: "该文件类型") : fileExtension)")
        }
    }
}

enum LedgerImportFileValidator {
    static let maximumBytes = 10 * 1024 * 1024

    static func validate(
        name: String,
        byteCount: Int,
        providers: [LedgerImportProviderInfo]
    ) throws {
        guard byteCount > 0 else { throw LedgerImportFileValidationError.empty }
        guard byteCount <= maximumBytes else { throw LedgerImportFileValidationError.tooLarge }
        let rawExtension = (name as NSString).pathExtension.lowercased()
        let fileExtension = rawExtension.isEmpty ? "" : "." + rawExtension
        let supported = LedgerMobileImportCapabilities.supportedExtensions(from: providers)
        guard supported.contains(fileExtension) || fileExtension == ".bean"
                || LedgerMobileImportCapabilities.imageExtensions.contains(fileExtension) else {
            throw LedgerImportFileValidationError.unsupported(fileExtension)
        }
    }
}

struct LedgerImportProviderDetection: Codable, Equatable, Sendable {
    let provider: String
    let reason: String
    let confidence: String
}

struct LedgerImportPosting: Codable, Equatable, Identifiable, Sendable {
    let account: String
    let amount: String
    let currency: String
    let priceKind: String?
    let priceAmount: String?
    let priceCurrency: String?

    var id: String {
        [account, amount, currency, priceKind, priceAmount, priceCurrency]
            .compactMap { $0 }
            .joined(separator: ":")
    }
}

struct LedgerImportEntry: Codable, Equatable, Identifiable, Sendable {
    static let maximumEditableMainAmount = 9_000_000_000_000_000.0

    let id: String
    let date: String
    var flag: String
    let payee: String
    let narration: String
    let source: String?
    let orderID: String?
    let merchantID: String?
    let payTime: String?
    let method: String?
    let transactionType: String?
    let status: String?
    let type: String?
    let categoryAccount: String
    let fundingAccount: String
    let amount: Double
    let currency: String
    var tags: [String]? = nil
    let metadata: [String: String]
    let postings: [LedgerImportPosting]
    /// Set by the server when a bank row is probably a purchase already in the
    /// ledger; such entries start unchecked.
    var duplicateHint: LedgerImportDuplicateHint? = nil
    /// The wallet or card `fundingAccount` stands for, and the one at the
    /// other end of a transfer, as the bill names them.
    var instrument: String? = nil
    var counterInstrument: String? = nil
    /// Set when the engine suggested the account instead of being told it:
    /// `history`, `bill`, `card` or `name`.
    var categoryBasis: String? = nil
    var fundingBasis: String? = nil

    /// What the bill calls the wallet or card that pays or receives.
    var paymentMethod: String {
        (instrument ?? method ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The hints of `entry`, an earlier version of this one. An account the
    /// person changed is no longer a suggestion.
    func keepingHints(of entry: LedgerImportEntry) -> LedgerImportEntry {
        var copy = self
        copy.instrument = entry.instrument
        copy.counterInstrument = entry.counterInstrument
        copy.categoryBasis = categoryAccount == entry.categoryAccount ? entry.categoryBasis : nil
        copy.fundingBasis = fundingAccount == entry.fundingAccount ? entry.fundingBasis : nil
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case date
        case flag
        case payee
        case narration
        case source
        case orderID = "orderId"
        case merchantID = "merchantId"
        case payTime
        case method
        case transactionType = "txType"
        case status
        case type
        case categoryAccount
        case fundingAccount
        case amount
        case currency
        case tags
        case metadata
        case postings
        case duplicateHint
        case instrument
        case counterInstrument
        case categoryBasis
        case fundingBasis
    }

    var supportsMainAmountEditing: Bool {
        guard postings.count == 2,
              categoryAccount != fundingAccount,
              postings.allSatisfy({ posting in
                  posting.currency == currency
                      && posting.priceKind == nil
                      && posting.priceAmount == nil
                      && posting.priceCurrency == nil
                      && Double(posting.amount) != nil
                      && Self.hasAtMostTwoFractionDigits(posting.amount)
              }) else { return false }
        let accounts = Set(postings.map(\.account))
        return accounts.contains(categoryAccount) && accounts.contains(fundingAccount)
    }

    func applyingReviewEdits(
        date: String,
        flag: String,
        payee: String,
        narration: String,
        amount: Double,
        categoryAccount: String,
        fundingAccount: String,
        tags: [String]? = nil
    ) -> LedgerImportEntry {
        let categoryIndex = postings.firstIndex { $0.account == self.categoryAccount }
        let fundingIndex = postings.firstIndex { $0.account == self.fundingAccount }
        var updatedPostings = postings.map { posting in
            posting.replacing(
                account: posting.account == self.categoryAccount
                    ? categoryAccount
                    : posting.account == self.fundingAccount
                        ? fundingAccount
                        : posting.account
            )
        }
        var updatedAmount = self.amount

        if supportsMainAmountEditing,
           amount.isFinite,
           amount > 0,
           amount <= Self.maximumEditableMainAmount,
           let categoryIndex,
           let fundingIndex,
           let originalFundingAmount = Double(postings[fundingIndex].amount) {
            let fundingSign = originalFundingAmount < 0 ? -1.0 : 1.0
            let fundingAmount = fundingSign * amount
            updatedPostings[fundingIndex] = updatedPostings[fundingIndex].replacing(
                amount: Self.decimalText(fundingAmount)
            )
            updatedPostings[categoryIndex] = updatedPostings[categoryIndex].replacing(
                amount: Self.decimalText(-fundingAmount)
            )
            updatedAmount = amount
        }

        return LedgerImportEntry(
            id: id,
            date: date,
            flag: flag,
            payee: payee.trimmingCharacters(in: .whitespacesAndNewlines),
            narration: narration.trimmingCharacters(in: .whitespacesAndNewlines),
            source: source,
            orderID: orderID,
            merchantID: merchantID,
            payTime: payTime,
            method: method,
            transactionType: transactionType,
            status: status,
            type: type,
            categoryAccount: categoryAccount,
            fundingAccount: fundingAccount,
            amount: updatedAmount,
            currency: currency,
            tags: tags ?? self.tags,
            metadata: metadata,
            postings: updatedPostings
        ).keepingHints(of: self)
    }

    func applyingTags(_ rawTags: [String]) -> LedgerImportEntry {
        LedgerImportEntry(
            id: id,
            date: date,
            flag: flag,
            payee: payee,
            narration: narration,
            source: source,
            orderID: orderID,
            merchantID: merchantID,
            payTime: payTime,
            method: method,
            transactionType: transactionType,
            status: status,
            type: type,
            categoryAccount: categoryAccount,
            fundingAccount: fundingAccount,
            amount: amount,
            currency: currency,
            tags: rawTags,
            metadata: metadata,
            postings: postings
        ).keepingHints(of: self)
    }

    private static func decimalText(_ value: Double) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func hasAtMostTwoFractionDigits(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let unsigned = trimmed.first == "-" || trimmed.first == "+" ? trimmed.dropFirst() : trimmed[...]
        let components = unsigned.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count <= 2,
              let whole = components.first,
              !whole.isEmpty,
              whole.allSatisfy(\.isWholeNumber) else { return false }
        guard components.count == 2 else { return true }
        let fraction = components[1]
        return (1...2).contains(fraction.count) && fraction.allSatisfy(\.isWholeNumber)
    }
}

extension LedgerImportPosting {
    func replacing(account: String? = nil, amount: String? = nil) -> LedgerImportPosting {
        LedgerImportPosting(
            account: account ?? self.account,
            amount: amount ?? self.amount,
            currency: currency,
            priceKind: priceKind,
            priceAmount: priceAmount,
            priceCurrency: priceCurrency
        )
    }
}

struct LedgerImportPreview: Codable, Equatable, Sendable {
    let importID: String
    let provider: String
    let providerDetection: LedgerImportProviderDetection
    let originalFilename: String
    let dedupReport: String
    let entries: [LedgerImportEntry]
    let candidateCount: Int
    let rawRowCount: Int
    let filteredRowCount: Int
    let generatedCount: Int
    let excludedRowCount: Int
    let skippedDuplicateCount: Int
    let dateStart: String?
    let dateEnd: String?
    let warnings: [String]
    /// Bank rows matched to existing entries: committing writes their post date
    /// onto those entries instead of importing the row.
    var postDateFills: [LedgerImportPostDateFill]? = nil

    /// Entries checked when a review starts: probable duplicates begin unchecked.
    var defaultIncludedEntryIDs: Set<String> {
        Set(entries.filter { $0.duplicateHint == nil }.map(\.id))
    }

    private enum CodingKeys: String, CodingKey {
        case importID = "importId"
        case provider
        case providerDetection
        case originalFilename
        case dedupReport
        case entries
        case candidateCount
        case rawRowCount
        case filteredRowCount
        case generatedCount
        case excludedRowCount
        case skippedDuplicateCount
        case dateStart
        case dateEnd
        case warnings
        case postDateFills
    }
}

struct LedgerImportDuplicateHint: Codable, Equatable, Sendable {
    let reason: String
    let date: String
    let payee: String
    let narration: String
    let amount: String
    let currency: String
    let source: String?

    var summary: String {
        let name = payee.isEmpty ? narration : payee
        let amountText = amount.hasPrefix("-") ? String(amount.dropFirst()) : amount
        let existing = "\(date) \(name) \(amountText) \(currency)"
        if reason == "ambiguous" {
            return String(localized: "可能与 \(existing) 是同一笔（有多条同金额候选，未自动匹配）")
        }
        let origin = source.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "已有分录")
        return String(localized: "可能与\(origin)的 \(existing) 是同一笔（金额略有差异）")
    }
}

struct LedgerImportPostDateFill: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let date: String
    let payee: String
    let narration: String
    let account: String
    let amount: String
    let currency: String
    let postDate: String
    let bankDate: String
    let bankPayee: String
}

/// Scan of archived HSBC HK statements for post dates the ledger lacks.
struct LedgerPostDateBackfill: Decodable, Equatable, Sendable {
    struct Entry: Decodable, Equatable, Sendable {
        let date: String
        let payee: String
        let narration: String
        let amount: String
        let currency: String
        let postDate: String?
        let source: String?
        let file: String
        let line: Int
    }

    struct Review: Decodable, Equatable, Sendable {
        let bankDate: String
        let postDate: String
        let bankPayee: String
        let amount: String
        let currency: String
        let hint: LedgerImportDuplicateHint
    }

    struct DuplicatePair: Decodable, Equatable, Sendable {
        let bank: Entry
        let existing: Entry
        let amountDiff: String
    }

    let documents: Int
    let bankRows: Int
    let missingPostDate: Int
    let fills: [LedgerImportPostDateFill]
    let reviews: [Review]
    let possibleDuplicates: [DuplicatePair]
    let warnings: [String]
}

struct LedgerPostDateBackfillApplyResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let count: Int
    let readModelPending: Bool?
    let indexGitSHA: String?
}

struct LedgerImportCommitRequest: Encodable, Equatable, Sendable {
    let importID: String
    let provider: String
    let entries: [LedgerImportEntry]
    /// Preview post date fills the person declined.
    var excludedPostDateFills: [String]? = nil
    /// Accounts chosen for payment methods, used again for the next bill.
    var rememberedAccounts: [ImportRememberedRule]? = nil

    private enum CodingKeys: String, CodingKey {
        case importID = "importId"
        case provider
        case entries
        case excludedPostDateFills
        case rememberedAccounts
    }
}

struct LedgerImportCommitResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let outputFile: String?
    let includeFile: String?
    let documentFile: String?
    let count: Int
    var postDateFillCount: Int? = nil
    /// Entries left out because the ledger already had them once their
    /// account was chosen.
    var skippedDuplicateCount: Int? = nil
    let beanText: String?
    let readModelPending: Bool?
    let indexGitSHA: String?
    let runtimeCleanupError: String?
    let gmailPendingStatusWarning: String?
}

struct LedgerIndexInfo: Decodable, Equatable, Sendable {
    let enabled: Bool
    let active: Bool?
    let gitSHA: String?
    let indexedAt: String?
    let requestCompleted: Bool?
}

enum LedgerImportIndexPhase: Equatable, Sendable {
    case indexing
    case indexed
}

struct LedgerImportIndexProgress: Equatable, Sendable {
    let providerLabel: String
    let entryCount: Int
    let phase: LedgerImportIndexPhase
}
