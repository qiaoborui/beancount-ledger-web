import SwiftUI
import UIKit

private enum TransactionEditorError: LocalizedError {
    case payeeRequired
    case metadataInvalid
    case metadataKeyInvalid(String)
    case postingsRequired
    case accountRequired(Int)
    case amountInvalid(Int)
    case currencyInvalid(Int)

    var errorDescription: String? {
        switch self {
        case .payeeRequired: String(localized: "请输入交易说明或交易对方")
        case .metadataInvalid: String(localized: "元数据需要使用 JSON 对象格式")
        case let .metadataKeyInvalid(key): String(localized: "元数据键 \(key) 格式无效")
        case .postingsRequired: String(localized: "交易至少需要两条分录")
        case let .accountRequired(index): String(localized: "第 \(index + 1) 条分录缺少账户")
        case let .amountInvalid(index): String(localized: "第 \(index + 1) 条分录金额格式无效")
        case let .currencyInvalid(index): String(localized: "第 \(index + 1) 条分录币种格式无效")
        }
    }
}

struct TransactionEditorView: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var preparedBookkeeping: PreparedBookkeepingChange?
    /// The entry behind `preparedBookkeeping`, for the saved notice.
    @State private var preparedEntry: LedgerTransactionEntry?
    @Environment(\.dismiss) private var dismiss

    enum EditorMode {
        case fast
        case advanced
    }

    let transaction: LedgerTransaction?
    let accounts: [LedgerAccount]
    let commodities: [String]
    let onSave: (LedgerTransactionEntry) async throws -> Void
    private var requiresAdvancedEditor = false
    /// A new entry with nothing prefilled. The advanced form still needs
    /// placeholder postings, but the fast editor picks its own defaults
    /// (common category, last-used funding account) instead of whichever
    /// Expenses/Assets account happens to sort first. Cleared once postings
    /// carry the user's work, so 极速 never throws that work away.
    @State private var fastEditorStartsBlank = false

    @State private var mode: EditorMode
    @State private var date: Date
    @State private var payee: String
    @State private var narration: String
    @State private var tagsText: String
    @State private var metadataText: String
    @State private var postings: [EditableTransactionPosting]
    @State private var errorMessage: String?
    @State private var saving = false
    @State private var failureFeedback = 0
    @State private var initialDraft: Draft?
    @State private var discardPresented = false
    @State private var newEntryPreview: EntryPreview?
    @FocusState private var keyboardFocused: Bool

    init(
        transaction: LedgerTransaction,
        accounts: [LedgerAccount],
        commodities: [String],
        initialMode: EditorMode? = nil,
        requiresAdvancedEditor: Bool = false,
        onSave: @escaping (LedgerTransactionEntry) async throws -> Void
    ) {
        let baseline = transaction.editableEntry
        self.transaction = transaction
        self.accounts = accounts
        self.commodities = commodities
        self.onSave = onSave
        self.requiresAdvancedEditor = requiresAdvancedEditor

        let initialPostings = baseline?.postings.map(Self.editablePosting) ?? transaction.postings.map {
            EditableTransactionPosting(
                account: $0.account,
                amount: Self.decimalText($0.amount),
                currency: $0.currency ?? "CNY"
            )
        }
        // The fast editor rebuilds every posting from one keypad amount, so an
        // entry it cannot reproduce (a refund, cost/price, mixed currencies)
        // opens in the advanced form instead of being rewritten on save.
        let fastFits = Self.fastEditorRepresents(initialPostings)
        _mode = State(initialValue: (requiresAdvancedEditor || !fastFits) ? .advanced : (initialMode ?? .fast))

        _date = State(initialValue: Self.parseDate(baseline?.date ?? transaction.date) ?? Date())
        _payee = State(initialValue: baseline?.payee ?? transaction.payee)
        _narration = State(initialValue: baseline?.narration ?? transaction.narration)
        _tagsText = State(initialValue: (baseline?.tags ?? transaction.tags ?? []).joined(separator: " "))
        _metadataText = State(initialValue: Self.metadataText(baseline?.metadata ?? transaction.metadata ?? [:]))
        _postings = State(initialValue: initialPostings)
    }

    init(
        accounts: [LedgerAccount],
        commodities: [String],
        initialMode: EditorMode? = nil,
        prefillPayee: String = "",
        prefillNarration: String = "",
        prefillTags: [String] = [],
        prefillPostings: [EditableTransactionPosting]? = nil,
        onSave: @escaping (LedgerTransactionEntry) async throws -> Void
    ) {
        self.transaction = nil
        self.accounts = accounts
        self.commodities = commodities
        self.onSave = onSave
        // 再记一笔 of a refund or an investment entry must not become a plain
        // expense or transfer, so it starts in the advanced form.
        let fastFits = Self.fastEditorRepresents(prefillPostings ?? [])
        _mode = State(initialValue: fastFits ? (initialMode ?? .fast) : .advanced)
        _date = State(initialValue: Date())
        _payee = State(initialValue: prefillPayee)
        _narration = State(initialValue: prefillNarration)
        _tagsText = State(initialValue: prefillTags.joined(separator: " "))
        _metadataText = State(initialValue: "{}")
        if let prefillPostings, !prefillPostings.isEmpty {
            _postings = State(initialValue: prefillPostings)
        } else {
            _fastEditorStartsBlank = State(initialValue: prefillPayee.isEmpty && prefillNarration.isEmpty)
            _postings = State(initialValue: [
                EditableTransactionPosting(account: accounts.first(where: { $0.active && $0.account.hasPrefix("Expenses:") })?.account ?? "Expenses:Other", amount: "", currency: Self.defaultCurrency(valuation: nil, commodities: commodities)),
                EditableTransactionPosting(account: accounts.first(where: { $0.active && $0.account.hasPrefix("Assets:") })?.account ?? "Assets:Cash", amount: "", currency: "")
            ])
        }
    }

    /// The currency a blank entry starts in. `commodities` is sorted, so its
    /// first entry is often a ticker like AAPL; prefer the ledger's valuation
    /// currency, then a common fiat code the ledger declares, then CNY.
    static func defaultCurrency(valuation: String?, commodities: [String]) -> String {
        LedgerShortcutEntryBuilder.defaultCurrency(valuation: valuation, commodities: commodities)
    }

    private struct Draft: Equatable {
        let date: Date
        let payee: String
        let narration: String
        let tags: String
        let metadata: String
        let postings: [EditableTransactionPosting]
    }

    private struct EntryPreview: Identifiable {
        let id = UUID()
        let entry: LedgerTransactionEntry
    }

    private var currentDraft: Draft {
        Draft(date: date, payee: payee, narration: narration, tags: tagsText,
              metadata: metadataText, postings: postings)
    }

    private var hasChanges: Bool {
        initialDraft.map { $0 != currentDraft } ?? false
    }

    private func requestDismiss() {
        guard !saving else { return }
        keyboardFocused = false
        if hasChanges { discardPresented = true } else { dismiss() }
    }

    private var accountChoices: [LedgerAccount] {
        accounts.sorted { left, right in
            if left.active != right.active { return left.active && !right.active }
            return left.displayLabel.localizedStandardCompare(right.displayLabel) == .orderedAscending
        }
    }

    var body: some View {
        Group {
            if mode == .fast {
                CookieFastTransactionEditorBody(
                    transaction: transaction,
                    accounts: accounts,
                    commodities: commodities,
                    initialDate: date,
                    initialPayee: payee,
                    initialNarration: narration,
                    initialTags: tagsText,
                    initialPostings: fastEditorStartsBlank ? [] : postings,
                    onSave: onSave,
                    onSwitchToAdvanced: { newDate, newPayee, newNarration, newPostings in
                        date = newDate
                        payee = newPayee
                        narration = newNarration
                        if !newPostings.isEmpty {
                            postings = newPostings
                            // These now hold the fast editor's amount and accounts.
                            fastEditorStartsBlank = false
                        }
                        withLedgerAnimation(LedgerMotion.disclose) {
                            mode = .advanced
                        }
                    }
                )
            } else {
                advancedFormView
            }
        }
        .fullScreenCover(item: $preparedBookkeeping) { preview in
            BookkeepingPreviewView(preview: preview, islandNotice: .entries(preparedEntry.map { [$0] } ?? [])) { _ in dismiss() }
        }
    }

    private var advancedFormView: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section { StatusBanner(message: errorMessage) { self.errorMessage = nil } }
                }
                Section("交易信息") {
                    TextField("交易对方", text: $payee)
                        .focused($keyboardFocused)
                        .accessibilityIdentifier("transaction-edit-payee")
                    TextField("说明", text: $narration)
                        .focused($keyboardFocused)
                        .accessibilityIdentifier("transaction-edit-narration")

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            quickDateChip(title: String(localized: "今天"), targetDate: Date())
                            quickDateChip(
                                title: String(localized: "昨天"),
                                targetDate: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
                            )
                            quickDateChip(
                                title: String(localized: "前天"),
                                targetDate: Calendar.current.date(byAdding: .day, value: -2, to: Date()) ?? Date()
                            )
                        }
                        .padding(.top, 2)

                        DatePicker("日期", selection: $date, displayedComponents: .date)
                    }
                }
                Section {
                    TextField("空格或逗号分隔", text: $tagsText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($keyboardFocused)
                        .accessibilityIdentifier("transaction-edit-tags")
                } header: {
                    Text("标签")
                } footer: {
                    Text("最多 50 个标签")
                }
                ForEach(postings.indices, id: \.self) { index in
                    Section("分录 \(index + 1)") {
                        NavigationLink {
                            LedgerAccountPicker(
                                title: String(localized: "选择账户"),
                                accounts: accountChoices.map {
                                    LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active)
                                },
                                selection: $postings[index].account
                            )
                        } label: {
                            LabeledContent("账户", value: postings[index].account)
                                .font(.subheadline)
                        }
                        TextField("账户路径", text: $postings[index].account)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($keyboardFocused)
                            .accessibilityIdentifier("transaction-edit-posting-account-\(index)")
                        LabeledContent("金额") {
                            TextField("0.00", text: $postings[index].amount)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .keyboardType(.numbersAndPunctuation)
                                .focused($keyboardFocused)
                                .accessibilityIdentifier("transaction-edit-posting-amount-\(index)")
                        }
                        LabeledContent("币种") {
                            TextField("CNY", text: $postings[index].currency)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .focused($keyboardFocused)
                                .accessibilityIdentifier("transaction-edit-posting-currency-\(index)")
                        }
                        if postings.count > 2 {
                            Button("删除分录", role: .destructive) { postings.remove(at: index) }
                        }
                    }
                }
                Section {
                    Button("添加分录") {
                        postings.append(EditableTransactionPosting(account: "", amount: "0.00", currency: Self.defaultCurrency(
                            valuation: session.ledger?.valuationCurrency, commodities: commodities)))
                    }
                }
                Section {
                    DisclosureGroup("元数据") {
                        TextEditor(text: $metadataText)
                            .font(.footnote.monospaced())
                            .frame(minHeight: 130)
                            .focused($keyboardFocused)
                            .accessibilityIdentifier("transaction-edit-metadata")
                    }
                } footer: {
                    Text("保存时会检查分录平衡与账本格式。")
                }
            }
            .disabled(saving)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(transaction == nil ? "记一笔 (高级)" : "编辑交易 (高级)")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: requestDismiss).disabled(saving)
                        .accessibilityIdentifier("transaction-edit-cancel")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("极速") {
                        LedgerFeedback.light()
                        // Postings edited here are the user's work, not placeholders.
                        if let initial = initialDraft?.postings, postings != initial {
                            fastEditorStartsBlank = false
                        }
                        withLedgerAnimation(LedgerMotion.disclose) {
                            mode = .fast
                        }
                    }
                    .font(.system(size: 15, weight: .medium))
                    .disabled(saving || requiresAdvancedEditor || !Self.fastEditorRepresents(postings))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if saving { ProgressView() } else { Text(transaction == nil ? "预览" : "保存") }
                    }
                    .disabled(saving)
                    .accessibilityLabel(saving ? "正在验证并保存" : (transaction == nil ? "预览" : "保存修改"))
                    .accessibilityIdentifier("transaction-edit-save")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { keyboardFocused = false }
                }
            }
        }
        .onAppear { if initialDraft == nil { initialDraft = currentDraft } }
        .interactiveDismissDisabled(saving || hasChanges)
        .alert("放弃未保存的修改？", isPresented: $discardPresented) {
            Button("放弃修改", role: .destructive) { dismiss() }
                .accessibilityIdentifier("transaction-edit-discard")
            Button("继续编辑", role: .cancel) { }
                .accessibilityIdentifier("transaction-edit-continue")
        } message: {
            Text("已修改的内容会保留，直到保存或确认放弃。")
        }
        .sensoryFeedback(.error, trigger: failureFeedback)
        .sheet(item: $newEntryPreview) { preview in
            let entry = preview.entry
            NavigationStack {
                List {
                    Section("确认交易") {
                        LabeledContent("日期", value: entry.date)
                        LabeledContent("交易对方", value: entry.payee)
                        LabeledContent("说明", value: entry.narration)
                        ForEach(Array(entry.postings.enumerated()), id: \.offset) { _, posting in
                            LabeledContent(posting.account, value: posting.amount.isEmpty ? String(localized: "自动配平") : "\(posting.amount) \(posting.currency)")
                                .font(.subheadline.monospaced())
                        }
                        if !entry.tags.isEmpty { Text(entry.tags.map { "#" + $0 }.joined(separator: " ")) }
                        if !entry.metadata.isEmpty { Text(Self.metadataText(entry.metadata)).font(.footnote.monospaced()) }
                    }
                }
                .navigationTitle("交易预览")
                .terminalNativeChrome()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("返回编辑") { newEntryPreview = nil }.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(saving ? "正在校验" : "确认保存") { Task { await commitNewEntry(entry) } }
                            .disabled(saving).accessibilityIdentifier("transaction-create-confirm")
                    }
                }
            }
            .interactiveDismissDisabled(saving)
        }
        .privacySensitive()
    }

    static func decimalText(_ minorUnits: Int) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(minorUnits) / 100)
    }

    static func editablePosting(_ posting: LedgerTransactionEntryPosting) -> EditableTransactionPosting {
        EditableTransactionPosting(
            account: posting.account,
            amount: posting.amount,
            currency: posting.currency,
            flag: posting.flag,
            costKind: posting.costKind,
            costAmount: posting.costAmount,
            costCurrency: posting.costCurrency,
            costSpec: posting.costSpec,
            priceKind: posting.priceKind,
            priceAmount: posting.priceAmount,
            priceCurrency: posting.priceCurrency
        )
    }

    /// 再记一笔 copies the exact amounts and cost/price of the source entry, and
    /// falls back to its two-decimal projection only when there is no entry.
    /// Posting flags mark the original's review state and are not copied.
    static func duplicatePostings(of transaction: LedgerTransaction) -> [EditableTransactionPosting] {
        if let entry = transaction.editableEntry, !entry.postings.isEmpty {
            return entry.postings.map {
                EditableTransactionPosting(
                    account: $0.account,
                    amount: $0.amount,
                    currency: $0.currency,
                    costKind: $0.costKind,
                    costAmount: $0.costAmount,
                    costCurrency: $0.costCurrency,
                    costSpec: $0.costSpec,
                    priceKind: $0.priceKind,
                    priceAmount: $0.priceAmount,
                    priceCurrency: $0.priceCurrency
                )
            }
        }
        return transaction.postings.map {
            EditableTransactionPosting(
                account: $0.account,
                amount: decimalText($0.amount),
                currency: $0.currency ?? "CNY"
            )
        }
    }

    static func duplicateTags(of transaction: LedgerTransaction) -> [String] {
        transaction.editableEntry?.tags ?? transaction.tags ?? []
    }

    /// Whether the fast editor can load these postings and save them back
    /// unchanged. It keeps one unsigned keypad amount with two decimals in one
    /// currency, writes Expenses as positive and Income as negative, and has no
    /// cost or price fields.
    static func fastEditorRepresents(_ postings: [EditableTransactionPosting]) -> Bool {
        if postings.contains(where: { $0.costKind != nil || $0.costSpec != nil || $0.priceKind != nil }) {
            return false
        }
        let currencies = Set(postings.map { $0.currency.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        if currencies.count > 1 { return false }
        for posting in postings {
            let amount = posting.amount.trimmingCharacters(in: .whitespaces)
            if amount.isEmpty {
                // Split mode writes the keypad into an elided posting as 0.
                if postings.count > 2 { return false }
                continue
            }
            guard ExactBookkeepingAmount.parse(amount) != nil else { return false }
            if let dot = amount.firstIndex(of: ".") {
                let fraction = amount[amount.index(after: dot)...].reversed().drop(while: { $0 == "0" })
                if fraction.count > 2 { return false }
            }
        }
        guard postings.count == 2 else { return true }

        // An elided amount balances the other posting.
        func signedAmount(_ index: Int) -> Decimal {
            if let own = ExactBookkeepingAmount.parse(postings[index].amount.trimmingCharacters(in: .whitespaces)) {
                return own
            }
            let other = ExactBookkeepingAmount.parse(postings[1 - index].amount.trimmingCharacters(in: .whitespaces)) ?? 0
            return -other
        }
        // Same precedence as the fast editor's setup: an Expenses posting
        // makes it an expense, otherwise an Income posting makes it income.
        if let expense = postings.firstIndex(where: { $0.account.hasPrefix("Expenses:") }) {
            return signedAmount(expense) >= 0
        }
        if let income = postings.firstIndex(where: { $0.account.hasPrefix("Income:") }) {
            return signedAmount(income) <= 0
        }
        return true
    }

    /// For each new posting, the index of the original posting it continues:
    /// the same account first, then the one original left over when exactly
    /// one new posting is unmatched (a changed category or funding account).
    static func matchedPostingIndices(newAccounts: [String], originalAccounts: [String]) -> [Int?] {
        var used = Set<Int>()
        var matches: [Int?] = newAccounts.map { account -> Int? in
            guard let index = originalAccounts.indices.first(where: { !used.contains($0) && originalAccounts[$0] == account }) else {
                return nil
            }
            used.insert(index)
            return index
        }
        let unmatched = matches.indices.filter { matches[$0] == nil }
        let unused = originalAccounts.indices.filter { !used.contains($0) }
        if unmatched.count == 1, unused.count == 1 {
            matches[unmatched[0]] = unused[0]
        }
        return matches
    }

    private func save() async {
        guard !saving else { return }
        keyboardFocused = false
        do {
            let entry = try makeEntry()
            if transaction == nil {
                if let repository = session.localRepository {
                    saving = true
                    preparedEntry = entry
                    preparedBookkeeping = try await repository.prepareBookkeeping(.manual(entry))
                    saving = false
                } else {
                    newEntryPreview = EntryPreview(entry: entry)
                }
                return
            }
            saving = true
            try await onSave(entry)
            dismiss()
        } catch {
            errorMessage = String(localized: "保存失败，账本保留原版本：\(error.localizedDescription)")
            failureFeedback &+= 1
        }
        saving = false
    }

    private func commitNewEntry(_ entry: LedgerTransactionEntry) async {
        guard !saving else { return }
        saving = true
        do {
            try await onSave(entry)
            newEntryPreview = nil
            dismiss()
        } catch {
            newEntryPreview = nil
            errorMessage = error.localizedDescription
            failureFeedback &+= 1
        }
        saving = false
    }

    private func makeEntry() throws -> LedgerTransactionEntry {
        let cleanedPayee = payee.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedNarration = narration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedPayee.isEmpty || !cleanedNarration.isEmpty else { throw TransactionEditorError.payeeRequired }
        let tags = tagsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? []
            : try LedgerTagRules.parse(tagsText)
        let metadata = try Self.parseMetadata(metadataText)
        for key in metadata.keys where key.range(of: "^[a-z][a-zA-Z0-9_-]*$", options: .regularExpression) == nil {
            throw TransactionEditorError.metadataKeyInvalid(key)
        }
        guard postings.count >= 2 else { throw TransactionEditorError.postingsRequired }
        let cleanedPostings = try postings.enumerated().map { index, posting in
            let account = posting.account.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !account.isEmpty else { throw TransactionEditorError.accountRequired(index) }
            let amount = posting.amount.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawCurrency = posting.currency.trimmingCharacters(in: .whitespacesAndNewlines)
            if amount.isEmpty, rawCurrency.isEmpty {
                return LedgerTransactionEntryPosting(
                    account: account,
                    flag: posting.flag,
                    amount: "",
                    currency: "",
                    costKind: posting.costKind,
                    costAmount: posting.costAmount,
                    costCurrency: posting.costCurrency,
                    costSpec: posting.costSpec,
                    priceKind: posting.priceKind,
                    priceAmount: posting.priceAmount,
                    priceCurrency: posting.priceCurrency
                )
            }
            guard TransactionAmountParser.minorUnits(amount) != nil else { throw TransactionEditorError.amountInvalid(index) }
            let currency = rawCurrency.uppercased()
            guard currency.range(of: "^[A-Z][A-Z0-9._-]*$", options: .regularExpression) != nil else {
                throw TransactionEditorError.currencyInvalid(index)
            }
            return LedgerTransactionEntryPosting(
                account: account,
                flag: posting.flag,
                amount: amount,
                currency: currency,
                costKind: posting.costKind,
                costAmount: posting.costAmount,
                costCurrency: posting.costCurrency,
                costSpec: posting.costSpec,
                priceKind: posting.priceKind,
                priceAmount: posting.priceAmount,
                priceCurrency: posting.priceCurrency
            )
        }
        return LedgerTransactionEntry(
            date: Self.formatDate(date),
            flag: transaction?.editableEntry?.flag,
            payee: cleanedPayee,
            narration: cleanedNarration,
            metadata: metadata,
            tags: tags,
            links: transaction?.editableEntry?.links ?? [],
            postings: cleanedPostings
        )
    }

    private func quickDateChip(title: String, targetDate: Date) -> some View {
        let isSelected = Calendar.current.isDate(date, inSameDayAs: targetDate)
        return Button {
            LedgerFeedback.selection()
            withLedgerAnimation(LedgerMotion.segment) {
                date = targetDate
            }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium, design: .monospaced))
                .foregroundStyle(isSelected ? Color(uiColor: .systemBackground) : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? Color.primary : Color(uiColor: .tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.sm))
        }
        .buttonStyle(.plain)
    }

    // Built once: the date pickers read these bindings on every render.
    private static let dayFormatter = LedgerDayFormat.formatter()

    private static func parseDate(_ raw: String) -> Date? {
        let formatter = Self.dayFormatter
        return formatter.date(from: raw)
    }

    private static func formatDate(_ date: Date) -> String {
        let formatter = Self.dayFormatter
        return formatter.string(from: date)
    }

    private static func metadataText(_ metadata: [String: LedgerMetadataValue]) -> String {
        guard !metadata.isEmpty,
              let data = try? JSONEncoder().encode(metadata),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return "{}"
        }
        return String(decoding: pretty, as: UTF8.self)
    }

    private static func parseMetadata(_ raw: String) throws -> [String: LedgerMetadataValue] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        do {
            return try JSONDecoder().decode([String: LedgerMetadataValue].self, from: Data(trimmed.utf8))
        } catch {
            throw TransactionEditorError.metadataInvalid
        }
    }
}
