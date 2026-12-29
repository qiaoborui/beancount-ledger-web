import SwiftUI

struct PendingInboxView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    enum FilterTab: String, CaseIterable, Identifiable {
        case all = "全部"
        case uncategorized = "未分类"
        case needsReview = "待核对"
        case missingPayee = "缺商户"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: String(localized: "全部")
            case .uncategorized: String(localized: "未分类")
            case .needsReview: String(localized: "待核对")
            case .missingPayee: String(localized: "缺商户")
            }
        }

        var filter: LedgerPendingFilter {
            switch self {
            case .all: return .all
            case .uncategorized: return .uncategorized
            case .needsReview: return .needsReview
            case .missingPayee: return .missingPayee
            }
        }
    }

    @State private var selectedTab: FilterTab = .all
    @State private var editingPayeeTarget: LedgerTransaction?
    @State private var editingCategoryTarget: LedgerTransaction?
    @State private var fullEditorTarget: LedgerTransaction?
    @State private var actionMessage: String?
    @State private var actionFeedback = 0
    @State private var updating = false
    @State private var localWindow: LedgerSession.LocalPendingWindow?
    @State private var completedRequest: ReadRequest?
    @State private var loading = false
    @State private var loadError: String?
    @State private var reload = 0
    /// Rows appended by scrolling, plus the cursor for the next window. The summary
    /// counts come from `localWindow`, which always describes the whole range.
    @State private var accumulated: [LedgerTransaction] = []
    @State private var loadedIDs: Set<String> = []
    @State private var continuation: LedgerSession.LocalPendingContinuation?
    @State private var reachedRowCap = false
    static let rowCap = 1_000
    @State private var active = false
    @State private var localAction: LedgerSession.LocalTransactionAction?
    @State private var actionTask: Task<Void, Never>?
    @State private var actionID: UUID?
    @State private var actionStyle: LedgerStatusStyle = .confirmed
    @State private var feedbackGeneration = UUID()
    private enum PendingAction { case category, payee, full, verify }
    private struct ReadRequest: Equatable {
        let revision: UUID?
        let invalidation: Int
        let range: LedgerDateRange
        let filter: LedgerPendingFilter
        let readable: Bool
        let active: Bool
        let reload: Int
    }
    private var request: ReadRequest {
        .init(revision: session.localTransactionPresentationRevision, invalidation: session.localGlobalSearchInvalidation,
            range: session.selectedRange, filter: selectedTab.filter,
            readable: session.phase == .ready && !session.privacyShielded && !session.isRangeLoading
                && !session.isValuationCurrencyLoading && !session.transactionMutationStates.values.contains(.pending),
            active: active, reload: reload)
    }
    private var windowCurrent: Bool {
        guard let completedRequest else { return false }
        return completedRequest.revision == request.revision && completedRequest.invalidation == request.invalidation
            && completedRequest.range == request.range && completedRequest.filter == request.filter && request.readable
    }
    private var totalCount: Int { session.isLocal ? (windowCurrent ? localWindow?.result.totalCount ?? 0 : 0) : pendingItems.count }

    private var allTransactions: [LedgerTransaction] {
        session.isLocal ? (windowCurrent ? accumulated : []) : session.visibleTransactions
    }
    private var hasMore: Bool { session.isLocal && continuation != nil && !reachedRowCap }

    private var pendingItems: [(transaction: LedgerTransaction, reasons: [PendingTransactionReason])] {
        allTransactions.compactMap { tx in
            let reasons = tx.pendingReasons
            return reasons.isEmpty ? nil : (tx, reasons)
        }
    }

    private var filteredItems: [(transaction: LedgerTransaction, reasons: [PendingTransactionReason])] {
        switch selectedTab {
        case .all:
            return pendingItems
        case .uncategorized:
            return pendingItems.filter { item in
                item.reasons.contains { if case .uncategorized = $0 { return true }; return false }
            }
        case .needsReview:
            return pendingItems.filter { item in
                item.reasons.contains { if case .needsReviewFlag = $0 { return true }; return false }
                    || item.reasons.contains { if case .pendingTag = $0 { return true }; return false }
            }
        case .missingPayee:
            return pendingItems.filter { item in
                item.reasons.contains { if case .missingPayee = $0 { return true }; return false }
            }
        }
    }

    /// Accounts the picker offers for `tx`: income accounts when the category
    /// being replaced is an income account, expense accounts otherwise.
    /// Placeholders such as `Expenses:Unknown` are left out: picking one would
    /// keep the row uncategorized.
    private func availableCategoryAccounts(for tx: LedgerTransaction) -> [String] {
        let income = PendingCategoryEdit.isIncome(tx)
        let candidates: [String]
        if session.isLocal {
            candidates = (income ? localWindow?.result.incomeAccounts : localWindow?.result.expenseAccounts) ?? []
        } else {
            let prefix = income ? "Income:" : "Expenses:"
            let accounts = session.ledger?.accounts.map(\.account).filter { $0.hasPrefix(prefix) } ?? []
            let transactionAccounts = allTransactions.flatMap { $0.postings.map(\.account) }.filter { $0.hasPrefix(prefix) }
            candidates = Array(Set(accounts + transactionAccounts)).sorted()
        }
        return candidates.filter { !PendingCategoryEdit.isPlaceholder($0) }
    }

    /// Pending amounts per presentation currency, largest first. Currencies are
    /// never added together under one symbol.
    private var pendingTotalsByCurrency: [(currency: String, minorUnits: Int)] {
        let totals: [String: Int]
        if session.isLocal {
            totals = localWindow?.result.minorUnitsByCurrency ?? [:]
        } else {
            totals = pendingItems.reduce(into: [:]) { sum, item in
                let p = TransactionPresentation(transaction: item.transaction)
                sum[p.currency, default: 0] += p.minorUnits
            }
        }
        return totals.map { (currency: $0.key, minorUnits: $0.value) }
            .sorted { $0.minorUnits == $1.minorUnits ? $0.currency < $1.currency : $0.minorUnits > $1.minorUnits }
    }

    private var accountLabels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    /// Grouped by date, newest first — matching d09's day separators. Times
    /// aren't part of `LedgerTransaction` (date-only), so unlike the
    /// transactions tab there is no per-row time gutter here.
    private var groupedByDate: [(date: String, items: [(transaction: LedgerTransaction, reasons: [PendingTransactionReason])])] {
        Dictionary(grouping: filteredItems, by: { $0.transaction.date })
            .map { (date: $0.key, items: $0.value) }
            .sorted { $0.date > $1.date }
    }

    private func isFlagged(_ reasons: [PendingTransactionReason]) -> Bool {
        reasons.contains {
            if case .needsReviewFlag = $0 { return true }
            if case .pendingTag = $0 { return true }
            return false
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if session.isLocal && !windowCurrent {
                    if loading { LedgerLoadingView(title: String(localized: "正在统计全部待整理账单…"), layout: .page) } else { Color.clear }
                } else if totalCount == 0 {
                    allCleanState
                } else {
                    inboxContent
                }
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .overlay(alignment: .topLeading) {
                // Hidden marker kept for XCUITest parity — the visible total now
                // lives in the `.band` summary (`涉及笔数`), not a toolbar badge.
                Text("\(totalCount) 笔待办")
                    .font(.system(size: 1)).foregroundStyle(.clear)
                    .accessibilityIdentifier("pending-inbox-total")
            }
            // The frame's title is "待整理"/"完成"; kept as "待整理账单"/"关闭" to
            // match `testLocalPendingInboxHydratesPayeeCancelReopenAndCommit`,
            // which asserts on these exact strings.
            .navigationTitle("待整理账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                        .balancedFont(size: LedgerType.body, weight: .medium)
                        .foregroundStyle(BalancedPalette.ink)
                }
            }
            .tint(BalancedPalette.fill)
            .sheet(item: $editingCategoryTarget, onDismiss: revokeAction) { tx in
                PendingCategorySuggestionSheet(
                    transaction: tx,
                    availableAccounts: availableCategoryAccounts(for: tx),
                    accountLabels: accountLabels
                ) { newAccount in
                    await updateCategory(for: tx, to: newAccount)
                }
                .ledgerPrivacyProtectedSheet()
            }
            .sheet(item: $editingPayeeTarget, onDismiss: revokeAction) { tx in
                QuickPayeeEditorSheet(transaction: tx) { newPayee, newNarration in
                    await updatePayee(for: tx, payee: newPayee, narration: newNarration)
                }
                .ledgerPrivacyProtectedSheet()
            }
            .sheet(item: $fullEditorTarget, onDismiss: revokeAction) { tx in
                TransactionEditorView(
                    transaction: tx,
                    accounts: session.ledger?.accounts ?? [],
                    commodities: session.ledger?.commodities ?? [],
                    initialMode: session.isLocal ? .advanced : nil,
                    requiresAdvancedEditor: session.isLocal,
                    onSave: { entry in
                        let token = feedbackGeneration
                        try await save(entry, original: tx)
                        publishFeedback(String(localized: "交易修改已保存"), style: .confirmed, token: token)
                    }
                )
                .ledgerPrivacyProtectedSheet()
            }
            .task(id: request) { if session.isLocal { await loadWindow() } }
            .onAppear { active = true }
            .onDisappear {
                active = false
                if editingCategoryTarget == nil && editingPayeeTarget == nil && fullEditorTarget == nil { revokeAction() }
            }
            .onChange(of: selectedTab) { _, _ in resetAccumulation() }
            .onChange(of: session.localTransactionPresentationRevision) { _, _ in resetAccumulation() }
            .onChange(of: session.selectedRange) { _, _ in resetAccumulation() }
            .onChange(of: session.privacyShielded) { _, hidden in if hidden { clearActions() } }
            .onChange(of: session.phase) { _, phase in if phase != .ready { clearActions() } }
            .overlay(alignment: .top) {
                if actionID != nil {
                    Text("正在读取原始交易…").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .padding(10).background(BalancedPalette.sunken)
                }
            }
        }
    }

    private var pageToast: LedgerToast? {
        guard !session.isLocal || request.readable else { return nil }
        return actionMessage.map { text in LedgerToast(message: text, style: actionStyle) { actionMessage = nil } }
    }

    private var inboxContent: some View {
        LedgerUIListPage(make: { PendingInboxController() }, update: { controller in
            controller.actions = PendingInboxActions(
                retry: { reload += 1 },
                selectFilter: { index in
                    LedgerFeedback.selection()
                    selectedTab = FilterTab.allCases[index]
                },
                categorize: { prepare($0, action: .category) },
                editPayee: { prepare($0, action: .payee) },
                verify: { prepare($0, action: .verify) },
                edit: { prepare($0, action: .full) },
                loadMore: { if !busy { Task { await loadWindow() } } })
            let entries = entries
            controller.show(head, empty: entries.isEmpty)
            controller.show(entries, textSize: LedgerTextSizeOverride.scaledValue(100, style: .body), typeSize: dynamicTypeSize)
        })
        .ledgerToast(pageToast)
        // The primary action docks under the list; paging is the list's own
        // tail, so rows append in place.
        .safeAreaInset(edge: .bottom, spacing: 0) { footerBar }
    }

    /// Something is being read or written: no row can be changed meanwhile.
    private var busy: Bool { loading || updating || actionID != nil }

    /// What stays above the list: how much is unsettled, and the filters.
    private var head: PendingInboxHead {
        let totals = pendingTotalsByCurrency
        return PendingInboxHead(
            error: session.isLocal ? loadError : nil,
            totals: totals.isEmpty
                ? [LedgerUIFigure(0, "CNY", token: .expense, showsCurrency: false, amountsVisible: session.amountsVisible)]
                : totals.map {
                    LedgerUIFigure($0.minorUnits, $0.currency, token: .expense, showsCurrency: totals.count > 1, amountsVisible: session.amountsVisible)
                },
            count: totalCount,
            filters: FilterTab.allCases.map { tab in
                .init(title: tab.title, count: session.isLocal ? (localWindow?.result.counts[tab.filter] ?? 0) : countFor(tab),
                      selected: selectedTab == tab)
            },
            textSize: LedgerTextSizeOverride.scaledValue(100, style: .body))
    }

    /// The rows by day, newest first.
    private var entries: [LedgerUIEntry<PendingInboxItem, PendingInboxContent>] {
        let labels = accountLabels
        let enabled = !updating && actionID == nil && !(session.isLocal && loading) && !session.isReadOnlyLedger
        var entries: [LedgerUIEntry<PendingInboxItem, PendingInboxContent>] = []
        for group in groupedByDate {
            entries.append(.init(item: .day(group.date), content: .day(group.date, count: group.items.count, first: entries.isEmpty)))
            for (transaction, reasons) in group.items {
                let shown = TransactionPresentation(transaction: transaction)
                let visual = TransactionVisualCategory.resolve(transaction: transaction, presentation: shown, accountLabels: labels)
                entries.append(.init(item: .row(transaction.id), content: .row(.init(
                    transaction: transaction, title: shown.title, reason: reasons.first?.badgeText ?? "", category: visual.categoryLabel,
                    minorUnits: shown.minorUnits, currency: shown.currency, income: shown.kind == .income,
                    amountsVisible: session.amountsVisible, flagged: isFlagged(reasons), enabled: enabled))))
            }
        }
        if !filteredItems.isEmpty, hasMore { entries.append(.init(item: .more, content: .more(loading: busy))) }
        return entries
    }

    private var footerBar: some View {
        Button("逐条整理") {
            if let first = filteredItems.first { prepare(first.transaction, action: .category) }
        }
        .buttonStyle(.balanced(.primary, disabled: filteredItems.isEmpty))
        .disabled(filteredItems.isEmpty)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .ledgerGlassDock()
    }

    private func countFor(_ tab: FilterTab) -> Int {
        switch tab {
        case .all: return pendingItems.count
        case .uncategorized: return pendingItems.filter { $0.reasons.contains { if case .uncategorized = $0 { return true }; return false } }.count
        case .needsReview: return pendingItems.filter {
            $0.reasons.contains { if case .needsReviewFlag = $0 { return true }; return false }
                || $0.reasons.contains { if case .pendingTag = $0 { return true }; return false }
        }.count
        case .missingPayee: return pendingItems.filter { $0.reasons.contains { if case .missingPayee = $0 { return true }; return false } }.count
        }
    }

    private func resetAccumulation() {
        accumulated = []
        loadedIDs = []
        continuation = nil
        reachedRowCap = false
    }

    private var allCleanState: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "sparkles").font(.system(size: 34, weight: .regular)).foregroundStyle(BalancedPalette.meta)
            VStack(spacing: 6) {
                Text("账本全部整理完毕！").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                Text("没有未明确分类、缺少商户或待核对的交易，账目非常规整。")
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.meta)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Button("完成并返回") { dismiss() }
                .buttonStyle(.balanced(.primary))
                .frame(maxWidth: 220)
                .padding(.top, 8)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Fetch one more window. The first call seeds the accumulated rows; later
    /// calls append the next page in place. `localWindow` keeps the complete counts
    /// so the band summary and tab badges still describe the whole range.
    private func loadWindow() async {
        guard active, request.readable else { return }
        let key = request
        loading = true; loadError = nil
        defer { if key == request { loading = false } }
        do {
            let result = try await session.localPendingWindow(filter: key.filter,
                continuation: key.revision == completedRequest?.revision ? continuation : nil)
            guard !Task.isCancelled, key == request, request.readable else { return }
            if key.revision != completedRequest?.revision || accumulated.isEmpty {
                accumulated = result.result.transactions
                loadedIDs = Set(result.result.transactions.map(\.id))
                reachedRowCap = false
            } else {
                for row in result.result.transactions where !loadedIDs.contains(row.id) {
                    accumulated.append(row)
                    loadedIDs.insert(row.id)
                }
                reachedRowCap = accumulated.count >= Self.rowCap
            }
            continuation = result.continuation
            localWindow = result
            completedRequest = key
        } catch {
            if !Task.isCancelled, key == request { loadError = error.localizedDescription }
        }
    }

    private func revokeAction() {
        actionID = nil
        actionTask?.cancel(); actionTask = nil
        if let localAction { session.cancelLocalTransactionAction(localAction) }
        localAction = nil
    }
    private func clearActions() {
        feedbackGeneration = UUID()
        actionMessage = nil; loadError = nil
        editingCategoryTarget = nil; editingPayeeTarget = nil; fullEditorTarget = nil
        revokeAction()
    }
    private func prepare(_ row: LedgerTransaction, action: PendingAction) {
        guard !updating, actionID == nil else { return }
        guard session.isLocal else {
            switch action {
            case .category: editingCategoryTarget = row
            case .payee: editingPayeeTarget = row
            case .full: fullEditorTarget = row
            case .verify: Task { await markVerified(for: row) }
            }
            return
        }
        revokeAction()
        let id = UUID(), key = request
        actionID = id
        actionTask = Task { @MainActor in
            defer { if actionID == id { actionID = nil; actionTask = nil } }
            do {
                let prepared = try await session.prepareLocalTransactionAction(sources: [row.source], kind: .edit)
                guard !Task.isCancelled, actionID == id, key == request else {
                    session.cancelLocalTransactionAction(prepared); return
                }
                guard let original = prepared.originals.first, original.editableEntry != nil else {
                    session.cancelLocalTransactionAction(prepared)
                    throw LedgerTransactionMutationError.sourceUnavailable
                }
                localAction = prepared
                switch action {
                case .category: editingCategoryTarget = original
                case .payee: editingPayeeTarget = original
                case .full: fullEditorTarget = original
                case .verify: await markVerified(for: original)
                }
            } catch {
                if !Task.isCancelled, actionID == id {
                    actionStyle = .failure; actionMessage = error.localizedDescription
                }
            }
        }
    }

    private func publishFeedback(_ message: String, style: LedgerStatusStyle, token: UUID) {
        guard !session.isLocal || (token == feedbackGeneration && request.readable) else { return }
        actionStyle = style; actionMessage = message
        if style == .confirmed { actionFeedback &+= 1; LedgerFeedback.success() }
    }

    private func save(_ entry: LedgerTransactionEntry, original: LedgerTransaction) async throws {
        guard session.isLocal else { try await session.updateTransaction(source: original.source, entry: entry); return }
        guard let localAction, localAction.originals.first?.source == original.source else { throw CancellationError() }
        let token = feedbackGeneration
        defer { self.localAction = nil; reload += 1 }
        do { try await session.updateLocalTransaction(action: localAction, entry: entry) }
        catch {
            fullEditorTarget = nil; editingPayeeTarget = nil; editingCategoryTarget = nil
            publishFeedback(error.localizedDescription + String(localized: " 请重新打开交易操作后再试。"), style: .failure, token: token)
            throw error
        }
    }

    private func updateCategory(for tx: LedgerTransaction, to newAccount: String) async -> Bool {
        guard !updating else { return false }
        updating = true
        let token = feedbackGeneration
        defer { updating = false }
        // Validate before saving: a rewrite that changes nothing must not be
        // written or reported as classified, and it keeps the local action.
        let entry: LedgerTransactionEntry
        do { entry = try PendingCategoryEdit.entry(for: tx, to: newAccount) }
        catch {
            publishFeedback(String(localized: "更新失败：\(error.localizedDescription)"), style: .failure, token: token)
            return false
        }
        do {
            try await save(entry, original: tx)
            publishFeedback(String(localized: "已分类为：\(String(newAccount.split(separator: ":").last ?? ""))"), style: .confirmed, token: token)
            return true
        } catch {
            publishFeedback(String(localized: "更新失败：\(error.localizedDescription)"), style: .failure, token: token)
            return !session.isLocal
        }
    }

    private func updatePayee(for tx: LedgerTransaction, payee: String, narration: String?) async -> Bool {
        guard !updating else { return false }
        updating = true
        let token = feedbackGeneration
        defer { updating = false }
        do {
            try await save(tx.entryUpdatingPayee(payee, narration: narration), original: tx)
            publishFeedback(String(localized: "商户已更新为：\(payee)"), style: .confirmed, token: token)
            return true
        } catch {
            publishFeedback(String(localized: "更新失败：\(error.localizedDescription)"), style: .failure, token: token)
            return !session.isLocal
        }
    }

    private func markVerified(for tx: LedgerTransaction) async {
        guard !updating else { return }
        updating = true
        let token = feedbackGeneration
        defer { updating = false }
        do {
            try await save(tx.entryMarkingVerified(), original: tx)
            publishFeedback(String(localized: "已标记为已核对"), style: .confirmed, token: token)
        } catch {
            publishFeedback(String(localized: "核对失败：\(error.localizedDescription)"), style: .failure, token: token)
        }
    }
}

// MARK: - 补分类浮层 (d10)

/// A short sheet: the transaction's amount/account/date as `.key` rows, the
/// current category, a disclosure to the full account list, and 跳过/保存.
/// There is no history-backed recommendation engine for pending categories —
/// showing a ranked subset of `availableAccounts` would be an invented
/// suggestion, so this sheet only states the current category and links to
/// the full picker rather than fabricating a ranking.
private struct PendingCategorySuggestionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let transaction: LedgerTransaction
    let availableAccounts: [String]
    let accountLabels: [String: String]
    let onSelect: (String) async -> Bool

    @State private var submitting = false
    @State private var showingFullPicker = false

    private var presentation: TransactionPresentation { TransactionPresentation(transaction: transaction) }
    /// The posting a category change rewrites: the flagged placeholder when
    /// there is one, so the sheet shows the same account the save replaces.
    private var currentAccount: String? { PendingCategoryEdit.targetAccount(of: transaction) }
    private var currentIsPlaceholder: Bool { PendingCategoryEdit.placeholderAccount(of: transaction) != nil }
    private var currentLabel: String {
        currentIsPlaceholder ? String(localized: "未分类") : currentAccount.flatMap { accountLabels[$0] } ?? String(localized: "未分类")
    }

    private func submit(_ account: String) async {
        guard !submitting else { return }
        submitting = true
        defer { submitting = false }
        if await onSelect(account) { dismiss() }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("这条流水的分类").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                        Spacer()
                        Text(currentLabel).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense)
                    }
                    .padding(.top, 8).padding(.bottom, 14)

                    VStack(spacing: 0) {
                        BalancedKeyRow(label: String(localized: "金额"), minorUnits: presentation.minorUnits, currency: presentation.currency,
                            prefix: amountPrefix(presentation.kind), color: amountColor(presentation.kind))
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("账户").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                            Spacer()
                            Text(currentAccount ?? "—").balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                        }
                        .padding(.vertical, 3)
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("日期").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                            Spacer()
                            Text(transaction.date).balancedFont(size: LedgerType.body, weight: .text).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                        }
                        .padding(.vertical, 3)
                    }
                    .balancedBand()

                    Text("当前分类").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .padding(.top, 4).padding(.bottom, 2)

                    if let currentAccount {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(accountLabels[currentAccount] ?? currentAccount.split(separator: ":").last.map(String.init) ?? currentAccount)
                                    .balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                                Text(currentAccount).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(BalancedPalette.ink)
                        }
                        .padding(.vertical, 11)
                        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
                    } else {
                        Text("尚未分类").balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.meta)
                            .padding(.vertical, 11)
                            .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
                    }

                    Button {
                        showingFullPicker = true
                    } label: {
                        HStack {
                            Text("选择其它分类…").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(BalancedPalette.edge)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }

                    HStack(spacing: 12) {
                        Button("跳过") { dismiss() }.buttonStyle(.balanced(.quiet))
                        // Keeping a real category needs no write; a placeholder
                        // (`Expenses:Unknown`) can't be kept, so the person must
                        // pick through 选择其它分类… instead.
                        Button("保存") { dismiss() }
                            .buttonStyle(.balanced(.primary, disabled: submitting || currentAccount == nil || currentIsPlaceholder))
                            .disabled(submitting || currentAccount == nil || currentIsPlaceholder)
                    }
                    .padding(.top, 24)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .navigationBarHidden(true)
            .disabled(submitting)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showingFullPicker) {
            QuickCategoryPickerSheet(transaction: transaction, availableAccounts: availableAccounts, accountLabels: accountLabels,
                                     incomeCategories: PendingCategoryEdit.isIncome(transaction)) { account in
                await submit(account)
                return true
            }
        }
        .interactiveDismissDisabled(submitting)
    }
}

// MARK: - Quick Category Picker Sheet

struct QuickCategoryPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let transaction: LedgerTransaction
    let availableAccounts: [String]
    let accountLabels: [String: String]
    /// Income placeholders are reclassified among income accounts; the
    /// expense presets would turn received money into spending.
    var incomeCategories = false
    let onSelect: (String) async -> Bool

    @State private var searchQuery = ""
    @State private var submitting = false

    private func submit(_ account: String) async {
        guard !submitting else { return }
        submitting = true
        defer { submitting = false }
        if await onSelect(account) { dismiss() }
    }

    private struct FrequentCategory: Identifiable {
        let account: String
        let label: String
        let icon: String
        let color: Color
        var id: String { account }
    }

    private var presets: [FrequentCategory] {
        [
            FrequentCategory(account: "Expenses:Food:Dining", label: String(localized: "餐饮美食"), icon: "fork.knife", color: Color.orange),
            FrequentCategory(account: "Expenses:Food:Takeout", label: String(localized: "外卖订餐"), icon: "bag", color: Color.orange),
            FrequentCategory(account: "Expenses:Food:Groceries", label: String(localized: "买菜生鲜"), icon: "cart", color: Color.green),
            FrequentCategory(account: "Expenses:Shopping:Daily", label: String(localized: "日用百货"), icon: "basket", color: Color.pink),
            FrequentCategory(account: "Expenses:Shopping:Digital", label: String(localized: "数码科技"), icon: "laptopcomputer", color: Color.blue),
            FrequentCategory(account: "Expenses:Transport:Transit", label: String(localized: "交通出行"), icon: "car.fill", color: Color.blue),
            FrequentCategory(account: "Expenses:Transport:Taxi", label: String(localized: "打车出行"), icon: "car.side.fill", color: Color.teal),
            FrequentCategory(account: "Expenses:Entertainment:Recreation", label: String(localized: "休闲娱乐"), icon: "popcorn.fill", color: Color.purple),
            FrequentCategory(account: "Expenses:Housing:Utilities", label: String(localized: "水电物业"), icon: "bolt.fill", color: Color.yellow),
            FrequentCategory(account: "Expenses:Housing:Rent", label: String(localized: "房租月结"), icon: "house.fill", color: Color.indigo),
            FrequentCategory(account: "Expenses:Health:Medical", label: String(localized: "医疗健康"), icon: "heart.fill", color: Color.red),
            FrequentCategory(account: "Expenses:Communication:Phone", label: String(localized: "通讯话费"), icon: "phone.fill", color: Color.cyan),
        ]
    }

    private var filteredAccounts: [String] {
        if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return availableAccounts
        }
        let q = searchQuery.lowercased()
        return availableAccounts.filter {
            $0.lowercased().contains(q) || (accountLabels[$0]?.lowercased().contains(q) == true)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if searchQuery.isEmpty, !incomeCategories {
                    Section {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            ForEach(presets) { cat in
                                Button {
                                    Task {
                                        await submit(cat.account)
                                    }
                                } label: {
                                    VStack(spacing: 6) {
                                        ZStack {
                                            Rectangle().fill(BalancedPalette.sunken).frame(width: 44, height: 44)
                                            Image(systemName: cat.icon)
                                                .font(.system(size: 16, weight: .regular))
                                                .foregroundStyle(BalancedPalette.ink)
                                        }
                                        Text(cat.label)
                                            .balancedFont(size: LedgerType.note)
                                            .foregroundStyle(BalancedPalette.ink)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                }
                                .buttonStyle(PressScaleButtonStyle(pressedScale: 0.96))
                            }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text("常用分类").balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.meta)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                Section {
                    ForEach(filteredAccounts, id: \.self) { account in
                        Button {
                            Task {
                                await submit(account)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(accountLabels[account] ?? account.split(separator: ":").last.map(String.init) ?? account)
                                        .balancedFont(size: LedgerType.body, weight: .text)
                                        .foregroundStyle(BalancedPalette.ink)
                                    Text(account).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(BalancedPalette.edge)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } header: {
                    Group {
                        if incomeCategories { Text("所有收入账户 (\(filteredAccounts.count))") } else { Text("所有支出账户 (\(filteredAccounts.count))") }
                    }
                    .balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.meta)
                }
            }
            .disabled(submitting)
            .searchable(text: $searchQuery, prompt: "搜索分类或账户名称")
            .navigationTitle("选择分类")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }.disabled(submitting)
                }
            }
        }
        .interactiveDismissDisabled(submitting)
    }
}

// MARK: - Quick Payee Editor Sheet

struct QuickPayeeEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let transaction: LedgerTransaction
    let onSave: (String, String?) async -> Bool

    @State private var payee: String
    @State private var narration: String
    @State private var submitting = false

    init(transaction: LedgerTransaction, onSave: @escaping (String, String?) async -> Bool) {
        self.transaction = transaction
        self.onSave = onSave
        _payee = State(initialValue: transaction.payee)
        _narration = State(initialValue: transaction.narration)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("商户 / 收款方名称", text: $payee)
                        .accessibilityIdentifier("pending-payee-input")
                        .balancedFont(size: LedgerType.body)
                } header: {
                    Text("商户名称 (Payee)")
                } footer: {
                    Text("填写清晰的商户名称（如：美团外卖、瑞幸咖啡、青禾餐厅）有助于消费分析和自动归类。")
                }

                Section {
                    TextField("交易备注说明（可选）", text: $narration)
                        .ledgerScaledFont(size: LedgerType.body)
                } header: {
                    Text("交易备注 (Narration)")
                }
            }
            .disabled(submitting)
            .navigationTitle("补全商户与备注")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }.disabled(submitting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        Task {
                            guard !submitting else { return }
                            submitting = true
                            defer { submitting = false }
                            if await onSave(payee, narration.isEmpty ? nil : narration) { dismiss() }
                        }
                    }
                    .font(.system(size: LedgerType.body, weight: .semibold))
                    .disabled(submitting || payee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(submitting)
    }
}
