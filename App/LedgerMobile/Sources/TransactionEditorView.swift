import SwiftUI

/// 记一笔 and 编辑交易. One draft behind two views: the keypad page
/// (`ManualEntryView`) for an amount going from one account to another, and
/// the posting view (`ManualEntryPostingsView`) for everything else.
struct TransactionEditorView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    enum EditorMode {
        case fast
        case advanced
    }

    private let transaction: LedgerTransaction?
    private let accounts: [LedgerAccount]
    private let commodities: [String]
    private let requiresAdvancedEditor: Bool
    private let onSave: (LedgerTransactionEntry) async throws -> Void
    /// What the sheet opened with.
    private let initialPostings: [EditableTransactionPosting]
    private let initialDetails: ManualEntryDetails

    @State private var mode: EditorMode
    @State private var details: ManualEntryDetails
    @State private var draft: ManualEntryDraft
    @State private var postings: [EditableTransactionPosting]
    /// The draft with its defaults filled in, and the postings the posting
    /// view opened with: what a change is measured against.
    @State private var openedDraft: ManualEntryDraft?
    @State private var openedPostings: [EditableTransactionPosting]
    @State private var ranking = ManualEntryHistory()
    @State private var history = ManualEntryHistory()

    @State private var saving = false
    @State private var errorMessage: String?
    @State private var failureFeedback = 0
    @State private var discardPresented = false
    @State private var confirmation: ManualEntryConfirmation?

    init(
        transaction: LedgerTransaction,
        accounts: [LedgerAccount],
        commodities: [String],
        initialMode: EditorMode? = nil,
        requiresAdvancedEditor: Bool = false,
        onSave: @escaping (LedgerTransactionEntry) async throws -> Void
    ) {
        let entry = transaction.editableEntry
        var details = ManualEntryDetails()
        details.date = Self.dayFormatter.date(from: entry?.date ?? transaction.date) ?? Date()
        details.payee = entry?.payee ?? transaction.payee
        details.narration = entry?.narration ?? transaction.narration
        details.tags = entry?.tags ?? transaction.tags ?? []
        details.metadata = ManualEntryDetails.fields(entry?.metadata ?? transaction.metadata ?? [:])
        self.init(
            transaction: transaction, accounts: accounts, commodities: commodities, mode: initialMode,
            requiresAdvancedEditor: requiresAdvancedEditor, details: details,
            postings: entry?.postings.map(EditableTransactionPosting.init) ?? ManualEntryPostings.projected(transaction),
            onSave: onSave)
    }

    init(
        accounts: [LedgerAccount],
        commodities: [String],
        initialMode: EditorMode? = nil,
        prefillPayee: String = "",
        prefillNarration: String = "",
        prefillTags: [String] = [],
        prefillPostings: [EditableTransactionPosting]? = nil,
        initialDate: Date? = nil,
        onSave: @escaping (LedgerTransactionEntry) async throws -> Void
    ) {
        var details = ManualEntryDetails()
        details.date = initialDate ?? Date()
        details.payee = prefillPayee
        details.narration = prefillNarration
        details.tags = prefillTags
        self.init(transaction: nil, accounts: accounts, commodities: commodities, mode: initialMode,
                  requiresAdvancedEditor: false, details: details, postings: prefillPostings ?? [], onSave: onSave)
    }

    private init(transaction: LedgerTransaction?, accounts: [LedgerAccount], commodities: [String], mode: EditorMode?,
                 requiresAdvancedEditor: Bool, details: ManualEntryDetails, postings: [EditableTransactionPosting],
                 onSave: @escaping (LedgerTransactionEntry) async throws -> Void) {
        self.transaction = transaction
        self.accounts = accounts
        self.commodities = commodities
        self.requiresAdvancedEditor = requiresAdvancedEditor
        self.onSave = onSave
        initialPostings = postings
        initialDetails = details
        // An entry the keypad page cannot save back unchanged (a refund, a
        // cost, two currencies) opens posting by posting.
        let draft = postings.isEmpty ? ManualEntryDraft() : ManualEntryDraft(postings: postings)
        _mode = State(initialValue: requiresAdvancedEditor || draft == nil ? .advanced : (mode ?? .fast))
        _draft = State(initialValue: draft ?? ManualEntryDraft())
        _details = State(initialValue: details)
        _postings = State(initialValue: postings)
        _openedPostings = State(initialValue: postings)
    }

    var body: some View {
        editor
        .background(BalancedPalette.page.ignoresSafeArea())
        .onAppear(perform: prepare)
        .task { await loadHistory() }
        .interactiveDismissDisabled(saving || hasChanges)
        .alert(transaction == nil ? "放弃这笔记录？" : "放弃未保存的修改？", isPresented: $discardPresented) {
            Button(transaction == nil ? "放弃" : "放弃修改", role: .destructive, action: discard)
                .accessibilityIdentifier("transaction-edit-discard")
            Button("继续编辑", role: .cancel) { }
                .accessibilityIdentifier("transaction-edit-continue")
        } message: {
            Text("已修改的内容会保留，直到保存或确认放弃。")
        }
        .sensoryFeedback(.error, trigger: failureFeedback)
        .sheet(item: $confirmation) { confirmation in
            ManualEntryConfirmView(confirmation: confirmation, onSave: onSave) { dismiss() }
                .ledgerPrivacyProtectedSheet()
        }
        .privacySensitive()
    }

    @ViewBuilder
    private var editor: some View {
        switch mode {
        case .fast:
            ManualEntryView(
                isNew: transaction == nil, accounts: accounts, commodities: commodities,
                ranking: ranking, history: history,
                draft: $draft, details: $details, errorMessage: $errorMessage, saving: saving,
                onCancel: requestDismiss, onSave: { Task { await save() } }, onShowPostings: showPostings)
        case .advanced:
            ManualEntryPostingsView(
                isNew: transaction == nil, accounts: accounts, history: history,
                defaultCurrency: ManualEntryDefaults.currency(valuation: session.ledger?.valuationCurrency, commodities: commodities),
                postings: $postings, details: $details, errorMessage: $errorMessage, saving: saving,
                onShowKeypad: keypadAction,
                onCancel: requestDismiss, onSave: { Task { await save() } })
        }
    }

    // MARK: Opening

    private func prepare() {
        guard openedDraft == nil else { return }
        history = ManualEntryHistoryCache.current(session)
        ranking = history
        fillDefaults()
        openedDraft = draft
    }

    private func fillDefaults() {
        let active = accounts.filter(\.active)
        let money = history.ranked(active.filter(ManualEntryView.holdsMoney)).map(\.account)
        let valid = Set(money)
        if initialPostings.isEmpty {
            draft.currency = ManualEntryDefaults.currency(valuation: session.ledger?.valuationCurrency, commodities: commodities)
        }
        func firstCategory(_ prefix: String) -> String {
            history.ranked(active.filter { $0.account.hasPrefix(prefix) }).first?.account ?? ""
        }
        if draft.expense.isEmpty { draft.expense = firstCategory("Expenses:") }
        if draft.income.isEmpty { draft.income = firstCategory("Income:") }
        if draft.funding.isEmpty {
            draft.funding = ManualEntryFundingMemory.load(validAccounts: valid) ?? ManualEntryDefaults.funding(money)
        }
        if draft.source.isEmpty, draft.target.isEmpty {
            let remembered = ManualEntryTransferMemory.load(validAccounts: valid)
            draft.source = remembered.source ?? draft.funding
            draft.target = remembered.target ?? ""
        }
        if draft.target.isEmpty || draft.target == draft.source {
            draft.target = ManualEntryDefaults.transferTarget(money, source: draft.source)
        }
    }

    /// Reads the latest entries once per opening. The order of the accounts on
    /// screen is settled by then, so they serve this page's merchant
    /// suggestions and the next opening's order.
    private func loadHistory() async {
        guard let loaded = await ManualEntryHistoryCache.reload(session), !Task.isCancelled else { return }
        history = loaded
    }

    // MARK: Views

    private var canShowKeypad: Bool {
        !requiresAdvancedEditor && (postings == openedPostings && openedPostings.isEmpty || ManualEntryDraft(postings: postings) != nil)
    }

    private var keypadAction: (() -> Void)? {
        guard canShowKeypad else { return nil }
        return { showKeypad() }
    }

    private func showPostings() {
        // An untouched draft shows the entry as it was written.
        if draft != openedDraft || postings.isEmpty {
            postings = draft.postings
            openedPostings = postings
        }
        errorMessage = nil
        withLedgerAnimation(LedgerMotion.disclose) { mode = .advanced }
    }

    private func showKeypad() {
        if postings != openedPostings, let changed = ManualEntryDraft(postings: postings) {
            draft = changed
            fillDefaults()
        }
        errorMessage = nil
        withLedgerAnimation(LedgerMotion.disclose) { mode = .fast }
    }

    private var hasChanges: Bool {
        guard let openedDraft else { return false }
        return details != initialDetails || draft != openedDraft || (mode == .advanced && postings != openedPostings)
    }

    private func requestDismiss() {
        guard !saving else { return }
        if hasChanges { discardPresented = true } else { dismiss() }
    }

    /// Resets before closing: reopening while the sheet still slides away
    /// brings this same view back, which must not show what was discarded.
    private func discard() {
        details = initialDetails
        draft = openedDraft ?? draft
        postings = initialPostings
        openedPostings = initialPostings
        if initialPostings.isEmpty { mode = .fast }
        errorMessage = nil
        dismiss()
    }

    // MARK: Saving

    private func save() async {
        guard !saving else { return }
        errorMessage = nil
        do {
            let entry = try mode == .fast ? entryFromDraft() : entryFromPostings()
            saving = true
            defer { saving = false }
            guard transaction == nil else {
                try await onSave(entry)
                LedgerFeedback.success()
                dismiss()
                return
            }
            var preview: PreparedBookkeepingChange?
            if let repository = session.localRepository {
                preview = try await repository.prepareBookkeeping(.manual(entry))
            }
            if mode == .fast { remember() }
            confirmation = ManualEntryConfirmation(entry: entry, preview: preview, route: mode == .fast ? route : nil)
        } catch {
            errorMessage = error is ManualEntryError
                ? error.localizedDescription
                : String(localized: "保存失败，账本保留原版本：\(error.localizedDescription)")
            failureFeedback &+= 1
        }
    }

    private func remember() {
        if draft.kind == .transfer {
            if !draft.isSplit { ManualEntryTransferMemory.save(source: draft.source, target: draft.target) }
        } else {
            ManualEntryFundingMemory.save(draft.funding)
        }
    }

    private var route: ManualEntryConfirmation.Route {
        let divided = draft.isSplit
            ? LedgerPluginNames.short(draft.items.map { label($0.account) }) : label(draft.dividedAccount)
        let whole = label(draft.wholeAccount)
        return draft.kind == .income
            ? .init(amount: draft.total.value, currency: draft.currency, from: divided, to: whole)
            : .init(amount: draft.total.value, currency: draft.currency, from: whole, to: divided)
    }

    private func label(_ account: String) -> String { ManualEntryView.label(account, in: accounts) }

    private func entryFromDraft() throws -> LedgerTransactionEntry {
        draft.total.evaluateToResult()
        if let problem = draft.problem { throw ManualEntryError.draft(problem, draft.kind) }
        return try entry(draft.postings, narration: narrationForDraft)
    }

    /// Without a payee or a note the entry is named after its category, and
    /// one named that way follows a change of category.
    private var narrationForDraft: String {
        let payee = details.payee.trimmingCharacters(in: .whitespacesAndNewlines)
        let narration = details.narration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard payee.isEmpty else { return narration }
        let followed = openedDraft.map { !initialPostings.isEmpty && narration == generatedName($0) } ?? false
        return narration.isEmpty || followed ? generatedName(draft) : narration
    }

    private func generatedName(_ draft: ManualEntryDraft) -> String {
        if draft.isSplit { return String(localized: "拆分账单") }
        return draft.kind == .transfer ? String(localized: "转账") : label(draft.dividedAccount)
    }

    private func entryFromPostings() throws -> LedgerTransactionEntry {
        let narration = details.narration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !narration.isEmpty || !details.payee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ManualEntryError.payeeRequired
        }
        guard postings.count >= 2 else { throw ManualEntryError.postingsRequired }
        var cleaned = postings
        for index in cleaned.indices {
            cleaned[index].account = cleaned[index].account.trimmingCharacters(in: .whitespacesAndNewlines)
            cleaned[index].amount = cleaned[index].amount.trimmingCharacters(in: .whitespacesAndNewlines)
            cleaned[index].currency = cleaned[index].currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !cleaned[index].account.isEmpty else { throw ManualEntryError.accountRequired(index) }
            if cleaned[index].amount.isEmpty {
                // Beancount works the amount out, and takes no currency alone.
                cleaned[index].currency = ""
                continue
            }
            guard ExactBookkeepingAmount.parse(cleaned[index].amount) != nil else { throw ManualEntryError.amountInvalid(index) }
            guard cleaned[index].currency.range(of: "^[A-Z][A-Z0-9._-]*$", options: .regularExpression) != nil else {
                throw ManualEntryError.currencyInvalid(index)
            }
        }
        return try entry(cleaned, narration: narration)
    }

    /// An edit keeps what the keypad page does not show: metadata such as the
    /// import keys orderId and statementHash, ^links, and posting flags.
    /// Dropping them would let the next import of the same bill add the
    /// transaction again.
    private func entry(_ postings: [EditableTransactionPosting], narration: String) throws -> LedgerTransactionEntry {
        if let key = details.invalidMetadataKey { throw ManualEntryError.metadataKeyInvalid(key) }
        let original = transaction?.editableEntry
        let originalPostings = original?.postings ?? []
        let matches = ManualEntryPostings.matchedIndices(
            newAccounts: postings.map(\.account), originalAccounts: originalPostings.map(\.account))
        let written = zip(postings, matches).map { posting, match in
            var posting = posting
            if posting.flag == nil, let match { posting.flag = originalPostings[match].flag }
            return posting.entryPosting
        }
        return LedgerTransactionEntry(
            date: Self.dayFormatter.string(from: details.date),
            flag: original?.flag,
            payee: details.payee.trimmingCharacters(in: .whitespacesAndNewlines),
            narration: narration,
            metadata: details.metadataValues,
            tags: details.tags,
            links: original?.links ?? [],
            postings: written)
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

enum ManualEntryError: LocalizedError {
    case draft(ManualEntryDraft.Problem, ManualEntryKind)
    case payeeRequired
    case metadataKeyInvalid(String)
    case postingsRequired
    case accountRequired(Int)
    case amountInvalid(Int)
    case currencyInvalid(Int)

    var errorDescription: String? {
        switch self {
        case let .draft(problem, kind): Self.text(problem, kind)
        case .payeeRequired: String(localized: "请输入交易说明或交易对方")
        case let .metadataKeyInvalid(key): String(localized: "元数据键 \(key) 格式无效")
        case .postingsRequired: String(localized: "交易至少需要两条分录")
        case let .accountRequired(index): String(localized: "第 \(index + 1) 条分录缺少账户")
        case let .amountInvalid(index): String(localized: "第 \(index + 1) 条分录金额格式无效")
        case let .currencyInvalid(index): String(localized: "第 \(index + 1) 条分录币种格式无效")
        }
    }

    private static func text(_ problem: ManualEntryDraft.Problem, _ kind: ManualEntryKind) -> String {
        switch problem {
        case .amount: String(localized: "请输入有效金额")
        case .category: String(localized: "请先选择分类")
        case .funding: String(localized: "请先选择账户；账本里没有的话，可以在「全部账户」中添加")
        case .sameAccount: kind == .transfer
            ? String(localized: "转出和转入账户不能相同") : String(localized: "两边不能是同一个账户")
        case let .itemAccount(index): String(localized: "请为第 \(index + 1) 项选择去处")
        case let .itemAmount(index): String(localized: "请输入第 \(index + 1) 项的金额")
        case .remainder: String(localized: "各项加起来已经达到总额，最后一项没有余下的金额")
        }
    }
}

/// The last history read of each ledger, so the page opens with its accounts
/// already in order instead of reordering them under the user's finger.
@MainActor
enum ManualEntryHistoryCache {
    private static var stored: (ledger: UUID, history: ManualEntryHistory)?

    static func holds(_ session: LedgerSession) -> Bool {
        stored != nil && stored?.ledger == session.localRepository?.descriptor.id
    }

    /// The last read, else what the entries already loaded tell.
    static func current(_ session: LedgerSession) -> ManualEntryHistory {
        if holds(session), let stored { return stored.history }
        return ManualEntryHistory(session.ledger?.transactions ?? [])
    }

    static func reload(_ session: LedgerSession) async -> ManualEntryHistory? {
        guard let repository = session.localRepository,
              let page = try? await repository.classificationHistoryPage(cursor: nil) else { return nil }
        let history = ManualEntryHistory(page.transactions)
        stored = (repository.descriptor.id, history)
        return history
    }
}
