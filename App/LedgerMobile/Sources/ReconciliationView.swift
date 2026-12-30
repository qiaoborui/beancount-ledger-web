import SwiftUI

enum ReconciliationStatusFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case pending = "待对账"
    case error = "异常"
    case asserted = "已核平"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "全部")
        case .pending: String(localized: "待对账")
        case .error: String(localized: "异常")
        case .asserted: String(localized: "已核平")
        }
    }
}

enum LedgerReconciliationDates {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func string(from date: Date) -> String {
        formatter.string(from: date)
    }

    static func date(from string: String) -> Date? {
        formatter.date(from: string)
    }

    static func todayString() -> String {
        formatter.string(from: Date())
    }

    static func previousDay(from dateString: String) -> String {
        guard let d = date(from: dateString),
              let prev = Calendar(identifier: .gregorian).date(byAdding: .day, value: -1, to: d) else {
            return dateString
        }
        return formatter.string(from: prev)
    }
}

extension LedgerAccountStatus {
    var statusColor: Color {
        switch status {
        case "green": BalancedPalette.income
        case "red": BalancedPalette.expense
        case "yellow": BalancedPalette.ink
        default: BalancedPalette.secondary.opacity(0.6)
        }
    }

    var statusLabel: String {
        switch status {
        case "green": String(localized: "已核平")
        case "red": String(localized: "异常")
        case "yellow": String(localized: "待对账")
        default: String(localized: "未断言")
        }
    }

    var statusIcon: String {
        switch status {
        case "green": "checkmark.circle.fill"
        case "red": "exclamationmark.circle.fill"
        case "yellow": "clock.arrow.circlepath"
        default: "circle.dashed"
        }
    }
}

// MARK: - 全账户对账工作台

struct ReconciliationView: View {
    @EnvironmentObject private var session: LedgerSession

    @State private var selectedStatus: ReconciliationStatusFilter = .all
    @State private var searchText = ""
    @State private var opened: OpenedRow?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The account whose form is pushed, as it was when it was tapped.
    private struct OpenedRow: Hashable {
        let row: LedgerReconciliationRow
        let status: LedgerAccountStatus?

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.row.account == rhs.row.account }
        func hash(into hasher: inout Hasher) { hasher.combine(row.account) }
    }
    @State private var successFeedback = 0
    @State private var successMessage: String?
    @State private var isRefreshing = false

    private func refreshState() {
        Task { isRefreshing = true; await session.refresh(); isRefreshing = false }
    }
    @State private var localRows: [LedgerReconciliationRow]?
    @State private var localError: String?
    @State private var completedLocalReadKey: String?
    @State private var localReadID = UUID()
    @State private var localReadLoading = false
    private var localReadable: Bool {
        session.isLocal && session.phase == .ready && !session.privacyShielded && !session.isRangeLoading
            && !session.isValuationCurrencyLoading && !session.transactionMutationStates.values.contains(.pending)
    }
    private var localReadKey: String {
        "\(session.localTransactionPresentationRevision?.uuidString ?? "")/\(session.localGlobalSearchInvalidation)/\(session.selectedRange.start)/\(session.selectedRange.end)/\(localReadable)"
    }

    private var localRowsCurrent: Bool {
        localReadable && !localReadLoading && completedLocalReadKey == localReadKey && localRows != nil
    }
    private func status(for row: LedgerReconciliationRow) -> LedgerAccountStatus? {
        session.isLocal ? row.snapshotStatus : session.accountStatus(for: row.account)
    }

    var isRoot = false

    private var allRows: [LedgerReconciliationRow] {
        if session.isLocal { return localRowsCurrent ? (localRows ?? []) : [] }
        if let rows = session.ledger?.reconciliationRows, !rows.isEmpty {
            return rows
        }
        // Fallback to building rows from account balances if reconciliationRows is empty
        guard let ledger = session.ledger else { return [] }
        return ledger.accounts.compactMap { acct -> LedgerReconciliationRow? in
            guard acct.active, !acct.isHidden, (acct.account.hasPrefix("Assets:") || acct.account.hasPrefix("Liabilities:")) else { return nil }
            let bal = ledger.accountBalances.first { $0.account == acct.account }?.amount ?? 0
            let status = session.accountStatus(for: acct.account)
            return LedgerReconciliationRow(
                account: acct.account,
                alias: acct.alias,
                label: acct.label,
                currency: acct.currency,
                ledgerBalance: bal,
                status: status?.isReconciled == true ? "asserted" : "pending",
                lastAssertion: status?.assertionAmount.map {
                    LedgerBalanceAssertion(date: status?.lastEntryDate ?? "", account: acct.account, amount: $0, currency: acct.currency)
                }
            )
        }
    }

    private var filteredRows: [LedgerReconciliationRow] {
        allRows.filter { row in
            let state = row.reconciliationState(status: status(for: row))
            switch selectedStatus {
            case .all:
                break
            case .pending:
                if state != .pending { return false }
            case .error:
                if state != .error { return false }
            case .asserted:
                if state != .asserted { return false }
            }
            if !searchText.isEmpty {
                let q = searchText.lowercased()
                let match = row.label.lowercased().contains(q)
                    || row.account.lowercased().contains(q)
                    || (row.alias?.lowercased().contains(q) ?? false)
                if !match { return false }
            }
            return true
        }
    }

    /// `资产` then `负债`, matching d11 — a simple binary split is enough to
    /// group the flat row list the way the frame does.
    private var groupedRows: [(title: String, rows: [LedgerReconciliationRow])] {
        let asset = filteredRows.filter { !$0.account.hasPrefix("Liabilities:") }
        let liability = filteredRows.filter { $0.account.hasPrefix("Liabilities:") }
        var groups: [(String, [LedgerReconciliationRow])] = []
        if !asset.isEmpty { groups.append((String(localized: "资产"), asset)) }
        if !liability.isEmpty { groups.append((String(localized: "负债"), liability)) }
        return groups
    }

    private var summaryMetrics: (total: Int, asserted: Int, pending: Int, error: Int) {
        let total = allRows.count
        var asserted = 0
        var pending = 0
        var error = 0
        for row in allRows {
            switch row.reconciliationState(status: status(for: row)) {
            case .error: error += 1
            case .asserted: asserted += 1
            case .pending: pending += 1
            }
        }
        return (total, asserted, pending, error)
    }

    /// The counts are known; until then they show a dash, never a zero.
    private var countsReady: Bool { !session.isLocal || localRowsCurrent }

    private func count(for filter: ReconciliationStatusFilter) -> Int {
        switch filter {
        case .all: allRows.count
        case .pending: summaryMetrics.pending
        case .error: summaryMetrics.error
        case .asserted: summaryMetrics.asserted
        }
    }

    var body: some View {
        LedgerUIListPage(make: { ReconciliationListController() }, update: { controller in
            let rows = Dictionary(allRows.map { ($0.account, $0) }, uniquingKeysWith: { first, _ in first })
            controller.actions = ReconciliationListActions(
                selectFilter: { index in
                    LedgerFeedback.selection()
                    selectedStatus = ReconciliationStatusFilter.allCases[index]
                },
                retry: { Task { await loadLocalRows() } },
                open: { path in
                    if let row = rows[path] { opened = OpenedRow(row: row, status: status(for: row)) }
                })
            controller.show(entries, textSize: LedgerTextSizeOverride.scaledValue(100, style: .body), typeSize: dynamicTypeSize)
        })
        .ledgerToast($successMessage, style: .confirmed)
        .background(BalancedPalette.page)
        .navigationDestination(item: $opened) { opened in
            ReconciliationAccountDetailPage(row: opened.row, accountStatus: opened.status, onReconcileSuccess: handleReconcileSuccess)
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索账户名或路径")
        .terminalPageChrome(String(localized: "对账"), isRoot: isRoot, showsSync: false, actions: AnyView(
            Button {
                refreshState()
            } label: {
                if isRefreshing {
                    ProgressView().tint(BalancedPalette.fill).frame(width: 44, height: 44)
                } else {
                    Image(systemName: "arrow.clockwise").font(.system(size: 18)).foregroundStyle(BalancedPalette.ink).frame(width: 44, height: 44)
                }
            }
            .accessibilityLabel("刷新对账状态")
        ), macActions: [LedgerMacToolbarButton(id: "reconciliation-refresh", symbol: "arrow.clockwise",
                                               label: String(localized: "刷新对账状态"), action: { refreshState() },
                                               enabled: !isRefreshing)])
        .sensoryFeedback(.success, trigger: successFeedback)
        .task(id: localReadKey) { await loadLocalRows() }
        .onChange(of: localReadable) { _, allowed in
            if session.isLocal && !allowed {
                localReadID = UUID(); localRows = nil; completedLocalReadKey = nil
                localError = nil; localReadLoading = false; successMessage = nil
            }
        }
    }

    /// The list's rows, top to bottom.
    private var entries: [LedgerUIEntry<ReconciliationListItem, ReconciliationListContent>] {
        let metrics = summaryMetrics, ready = countsReady
        var entries: [LedgerUIEntry<ReconciliationListItem, ReconciliationListContent>] = [
            .init(item: .summary, content: .summary([
                .init(title: String(localized: "已核平"), count: ready ? metrics.asserted : nil, token: .income),
                .init(title: String(localized: "待对账"), count: ready ? metrics.pending : nil, token: .ink),
                .init(title: String(localized: "异常"), count: ready ? metrics.error : nil, token: .expense),
            ])),
            .init(item: .filters, content: .filters(ReconciliationStatusFilter.allCases.map { filter in
                .init(title: filter.title, count: ready ? count(for: filter) : nil, selected: selectedStatus == filter,
                      identifier: "reconciliation-filter-\(filter.rawValue)")
            })),
        ]
        if localReadable, let localError {
            entries.append(.init(item: .message, content: .message(String(localized: "对账读取失败：\(localError)"))))
        } else if session.isLocal && !localRowsCurrent {
            entries.append(.init(item: .loading, content: .loading))
        } else if filteredRows.isEmpty {
            entries.append(.init(item: .empty, content: .empty(
                allRows.isEmpty ? String(localized: "暂无可对账账户") : String(localized: "没有匹配的账户"))))
        } else {
            for group in groupedRows {
                entries.append(.init(item: .group(group.title), content: .group(title: group.title, count: group.rows.count)))
                entries += group.rows.map { .init(item: .account($0.account), content: .account(account($0))) }
            }
        }
        return entries
    }

    /// The account over its standing, as 账户's list reads, and its balance at
    /// the right: in ink, `expense` only for an unresolved discrepancy.
    private func account(_ row: LedgerReconciliationRow) -> ReconciliationListContent.Account {
        let status = status(for: row), standing = row.standing(status: status)
        let currency = row.currency.isEmpty ? "CNY" : row.currency
        return .init(path: row.account, title: row.label, symbol: standing.symbol, token: standing.token,
                     standing: standing.text(currency: currency, amountsVisible: session.amountsVisible),
                     balance: LedgerUIFigure(row.ledgerBalance, currency, token: row.reconciliationState(status: status) == .error ? .expense : .ink,
                                             showsCurrency: currency != session.ledger?.valuationCurrency, amountsVisible: session.amountsVisible))
    }

    private func handleReconcileSuccess(_ message: String) {
        guard !session.isLocal || localReadable else { return }
        successFeedback += 1
        successMessage = message
    }

    private func loadLocalRows() async {
        guard localReadable else {
            localReadID = UUID(); localRows = nil; completedLocalReadKey = nil
            localError = nil; localReadLoading = false; return
        }
        let key = localReadKey
        let id = UUID(); localReadID = id; localReadLoading = true; localRows = nil; localError = nil
        defer { if localReadID == id { localReadLoading = false } }
        do {
            let rows = try await session.localReconciliationRows(start: session.selectedRange.start, end: session.selectedRange.queryEndExclusive)
            guard !Task.isCancelled, localReadID == id, key == localReadKey, localReadable else { return }
            localRows = rows; completedLocalReadKey = key; localError = nil
        } catch {
            if !Task.isCancelled, localReadID == id, key == localReadKey { localError = error.localizedDescription; localRows = nil }
        }
    }
}

/// A pushed destination wrapping the reconcile form in the list's own chrome
/// (back chevron + account label as the title, per d12).
private struct ReconciliationAccountDetailPage: View {
    let row: LedgerReconciliationRow
    let accountStatus: LedgerAccountStatus?
    let onReconcileSuccess: (String) -> Void

    var body: some View {
        ReconciliationFormBody(row: row, accountStatus: accountStatus, onReconcileSuccess: onReconcileSuccess)
            .id("\(row.account)-\(row.ledgerBalance)")
        .background(BalancedPalette.page)
        .terminalPageChrome(row.label, isRoot: false, showsSync: false)
    }
}

// MARK: - 单账户对账表单 (d12)

/// Shared by the pushed detail page and the modal sheet: 账本余额/实际余额/差异 as
/// `.key` rows, 断言后余额 closes the column with the real `.settle` double rule
/// (the book and the counted balance now agree), the 实际余额/对账日期 fields, the
/// beancount preview in mono, and the 稍后/写入断言 button pair.
struct ReconciliationFormBody: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let row: LedgerReconciliationRow
    let accountStatus: LedgerAccountStatus?
    let onReconcileSuccess: (String) -> Void

    /// Seeded at init, not `.onAppear` — a `List`/`ScrollView` row's `.onAppear`
    /// is not a reliable place to seed `@State`, and leaving it empty makes the
    /// field (and the derived 差异) read as a full payoff to zero on first frame.
    @State private var actualAmount: String
    @State private var balanceDate: String = LedgerReconciliationDates.todayString()
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    /// The balance the write diffs against for `balanceDate` — only transactions
    /// before that day, which `row.ledgerBalance` (all-time) is not. Until it
    /// arrives the form cannot show the 差异 the write will produce, so
    /// submission waits for it.
    @State private var asOfBalance: LedgerReconciliationBalance?
    /// A server without the as-of endpoint still diffs on its own side; the form
    /// then falls back to the all-time balance, as it did before.
    @State private var asOfUnsupported = false
    @State private var asOfError: String?
    @State private var asOfReload = 0
    /// The figure seeded into 实际余额. It follows the as-of balance only while
    /// the field still holds it untouched.
    @State private var seededAmount: String

    init(row: LedgerReconciliationRow, accountStatus: LedgerAccountStatus?, onReconcileSuccess: @escaping (String) -> Void) {
        self.row = row
        self.accountStatus = accountStatus
        self.onReconcileSuccess = onReconcileSuccess
        let seed = Self.amountText(row.ledgerBalance)
        _actualAmount = State(initialValue: seed)
        _seededAmount = State(initialValue: seed)
    }

    private static func amountText(_ minorUnits: Int) -> String {
        String(format: "%.2f", Double(minorUnits) / 100.0)
    }

    private var currency: String { row.currency.isEmpty ? "CNY" : row.currency }

    private var actualCents: Int? {
        let trimmed = actualAmount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let d = Double(trimmed) else { return nil }
        return Int(round(d * 100))
    }

    /// 账本余额 as the write will see it on `balanceDate`.
    private var bookBalance: Int? {
        if let asOfBalance, asOfBalance.date == balanceDate { return asOfBalance.ledgerBalance }
        return asOfUnsupported ? row.ledgerBalance : nil
    }

    private var diffCents: Int? {
        guard let actual = actualCents, let book = bookBalance else { return nil }
        return actual - book
    }

    /// Explains why 账本余额 differs from the list's balance: transactions on
    /// or after the reconcile date are not part of it.
    private var asOfHint: String? {
        guard let asOfBalance, asOfBalance.date == balanceDate, asOfBalance.ledgerBalance != row.ledgerBalance else { return nil }
        return String(localized: "账本余额只计入 \(balanceDate) 之前的流水。如果实际余额已包含当天的流水，请把对账日期改为次日。")
    }

    private var adjustmentDate: String { LedgerReconciliationDates.previousDay(from: balanceDate) }

    /// Mirrors the server's `reconciliationAdjustment` (reconciliation.go): the
    /// adjustment target depends on the account's actual `group` metadata, not
    /// on a guess from the account path's spelling.
    private var adjustmentTargetAccount: String {
        let isWealth = session.ledger?.accounts.first { $0.account == row.account }?.group == "wealth"
        guard isWealth else { return "Equity:Balance-Adjustments" }
        return (diffCents ?? 0) > 0 ? "Income:Other" : "Expenses:Unknown"
    }

    /// Describes what the write actually does — no adjustment entry at all
    /// when the figures already agree, and the real target account (not a
    /// fixed placeholder) when one is written.
    private var noteText: String {
        if bookBalance == nil {
            return asOfError ?? String(localized: "正在读取对账日期的账本余额…")
        }
        guard let diff = diffCents, diff != 0 else {
            return String(localized: "账实一致，仅写入余额断言，不记任何调整分录。")
        }
        return String(localized: "差异会记成一笔 \(adjustmentTargetAccount) 的调整分录，不会改动已有流水。")
    }

    private var previewLines: [String] {
        guard let diff = diffCents else { return [] }
        if diff == 0 {
            return ["\(balanceDate) balance \(row.account) \(actualAmount) \(currency)"]
        }
        let sign = diff > 0 ? "+" : ""
        return [
            "\(adjustmentDate) * \"余额差额调整\"",
            "  \(row.account)  \(sign)\(MoneyText.format(minorUnits: diff, currency: currency, showsCurrency: false))",
            "  \(adjustmentTargetAccount)  \(diff > 0 ? "-" : "+")\(MoneyText.format(minorUnits: abs(diff), currency: currency, showsCurrency: false))",
            "\(balanceDate) balance \(row.account) \(actualAmount) \(currency)"
        ]
    }

    private var content: ReconciliationFormContent {
        let diff = diffCents ?? 0
        return ReconciliationFormContent(
            account: row.account, currency: currency, amountsVisible: session.amountsVisible,
            keys: [
                .init(title: String(localized: "账本余额"), minorUnits: bookBalance ?? row.ledgerBalance, token: bookBalance == nil ? .meta : .ink),
                .init(title: String(localized: "实际余额"), minorUnits: actualCents ?? row.ledgerBalance),
                .init(title: String(localized: "差异"), minorUnits: abs(diff), prefix: diff > 0 ? "+" : diff < 0 ? "−" : "",
                      token: diff == 0 ? .meta : diff > 0 ? .income : .expense),
            ],
            total: .init(title: String(localized: "断言后余额"), minorUnits: actualCents ?? row.ledgerBalance),
            note: noteText, hint: asOfHint, showsRetry: asOfError != nil, amount: actualAmount, date: balanceDate,
            preview: previewLines, error: errorMessage, submitting: isSubmitting,
            canSubmit: diffCents != nil && !isSubmitting && !session.isReadOnlyLedger,
            textSize: LedgerTextSizeOverride.scaledValue(100, style: .body))
    }

    var body: some View {
        let _ = dynamicTypeSize
        LedgerUIKitPage(make: { ReconciliationFormController() }, update: { controller in
            controller.actions = ReconciliationFormActions(
                amount: { actualAmount = $0 },
                date: { balanceDate = $0 },
                retry: { asOfReload += 1 },
                later: { dismiss() },
                submit: { Task { await submit() } })
            controller.show(content)
        })
        .task(id: "\(balanceDate)/\(asOfReload)") { await loadAsOfBalance() }
    }

    private func loadAsOfBalance() async {
        let date = balanceDate
        asOfError = nil
        do {
            let balance = try await session.reconciliationBalance(account: row.account, date: date)
            guard !Task.isCancelled, date == balanceDate else { return }
            asOfBalance = balance
            if actualAmount == seededAmount {
                let seed = Self.amountText(balance.ledgerBalance)
                actualAmount = seed
                seededAmount = seed
            }
        } catch {
            guard !Task.isCancelled, date == balanceDate else { return }
            if Self.isUnsupported(error) {
                asOfUnsupported = true
            } else {
                asOfError = error.localizedDescription
            }
        }
    }

    /// An older server (404) or a preview/remote API without the endpoint.
    private static func isUnsupported(_ error: Error) -> Bool {
        if let apiError = error as? LedgerAPIError {
            switch apiError {
            case .incompatibleServer: return true
            case let .server(status, _): return status == 404
            default: return false
            }
        }
        if let repositoryError = error as? LedgerRepositoryError, case .capabilityUnavailable = repositoryError {
            return true
        }
        return false
    }

    private func submit() async {
        guard diffCents != nil else { return }
        isSubmitting = true
        errorMessage = nil
        do {
            let result = try await session.reconcileAccount(
                account: row.account,
                actualAmount: actualAmount,
                balanceDate: balanceDate,
                adjustmentDate: adjustmentDate
            )
            isSubmitting = false
            // Report what the server wrote, not what the form predicted.
            let msg = result.diff == 0 ? String(localized: "\(row.label) 余额断言已成功记录！") : String(localized: "\(row.label) 平账调整与断言已成功写入！")
            onReconcileSuccess(msg)
            dismiss()
        } catch {
            isSubmitting = false
            errorMessage = error.localizedDescription
            LedgerFeedback.warning()
        }
    }
}

// MARK: - 单账户对账专用弹窗

struct SingleAccountReconciliationSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    let account: String
    let label: String?
    let currency: String?

    @State private var localRow: LedgerReconciliationRow?
    @State private var completedKey: String?
    @State private var readID = UUID()
    @State private var readError: String?
    @State private var reload = 0
    private var readable: Bool {
        session.phase == .ready && !session.privacyShielded && !session.isRangeLoading
            && !session.isValuationCurrencyLoading && !session.transactionMutationStates.values.contains(.pending)
    }
    private var readKey: String {
        "\(account)/\(session.localTransactionPresentationRevision?.uuidString ?? "")/\(session.localGlobalSearchInvalidation)/\(session.selectedRange.start)/\(session.selectedRange.end)/\(readable)/\(reload)"
    }
    private var resolvedRow: LedgerReconciliationRow {
        if let existing = session.reconciliationRow(for: account) {
            return existing
        }
        let bal = session.ledger?.accountBalances.first { $0.account == account }?.amount ?? 0
        return LedgerReconciliationRow(
            account: account,
            alias: label,
            label: label ?? account.split(separator: ":").last.map(String.init) ?? account,
            currency: currency ?? "CNY",
            ledgerBalance: bal,
            status: "pending",
            lastAssertion: nil
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if !session.isLocal {
                    form(resolvedRow, status: session.accountStatus(for: account))
                } else if readable, completedKey == readKey, let localRow {
                    form(localRow, status: localRow.snapshotStatus)
                } else {
                    ScrollView {
                        if readable, let readError {
                            Text(readError).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).padding(20)
                            Button("重试") { reload += 1 }.buttonStyle(.balanced(.quiet)).padding(.horizontal, 20)
                        } else {
                            LedgerLoadingView(title: String(localized: "正在读取账户对账快照…")).padding(20)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .navigationTitle("校对余额")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .tint(BalancedPalette.fill)
        .ledgerPrivacyProtectedSheet()
        .task(id: readKey) { if session.isLocal { await loadSnapshot() } }
        .onChange(of: readable) { _, allowed in
            if session.isLocal && !allowed { readID = UUID(); localRow = nil; completedKey = nil; readError = nil }
        }
    }

    private func form(_ row: LedgerReconciliationRow, status: LedgerAccountStatus?) -> some View {
        ReconciliationFormBody(row: row, accountStatus: status, onReconcileSuccess: { _ in dismiss() })
            .id("\(row.account)-\(row.ledgerBalance)")
    }

    private func loadSnapshot() async {
        let id = UUID(), key = readKey
        readID = id; localRow = nil; completedKey = nil; readError = nil
        guard readable else { return }
        do {
            let rows = try await session.localReconciliationRows(start: session.selectedRange.start, end: session.selectedRange.queryEndExclusive)
            guard !Task.isCancelled, readID == id, key == readKey, readable else { return }
            guard let row = rows.first(where: { $0.account == account }) else {
                readError = String(localized: "当前账本中没有可对账的此账户。"); return
            }
            localRow = row; completedKey = key
        } catch {
            if !Task.isCancelled, readID == id, key == readKey, readable { readError = error.localizedDescription }
        }
    }
}
