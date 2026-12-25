import SwiftUI
import UIKit

enum TransactionDateHeaderFormatter {
    static func format(_ dateString: String) -> String {
        guard let date = LedgerDateRange.parse(dateString) else { return dateString }
        let cal = LedgerDateRange.calendar
        let now = Date()

        let isToday = cal.isDateInToday(date)
        let isYesterday = cal.isDateInYesterday(date)

        let comp = cal.dateComponents([.year, .weekday], from: date)
        let currentYear = cal.component(.year, from: now)

        guard let weekday = comp.weekday, weekday >= 1 && weekday <= 7 else {
            return dateString
        }

        let weekdayStr = LedgerDateLabel.weekday(number: weekday)

        if isToday {
            return String(localized: "今天 · \(LedgerDateLabel.monthDay(date))")
        } else if isYesterday {
            return String(localized: "昨天 · \(LedgerDateLabel.monthDay(date))")
        } else if comp.year == currentYear {
            return "\(LedgerDateLabel.monthDay(date)) · \(weekdayStr)"
        } else {
            return "\(LedgerDateLabel.yearMonthDay(date)) · \(weekdayStr)"
        }
    }
}

extension View {
    func ledgerTransactionActions(_ transaction: LedgerTransaction) -> some View {
        modifier(LedgerTransactionActions(transaction: transaction))
    }
}

/// Copies the same human-readable fields shown in the ledger, without source or metadata.
enum LedgerTransactionCopySummary {
    static func text(for transaction: LedgerTransaction, accounts: [LedgerAccount], amountsVisible: Bool) -> String {
        let presentation = TransactionPresentation(transaction: transaction)
        let labels = TransactionCategoryPresentation.accountLabels(accounts)
        let amount = amountsVisible
            ? amountPrefix(presentation.kind) + MoneyText.format(minorUnits: presentation.minorUnits, currency: presentation.currency)
            : String(localized: "金额已隐藏")
        var lines = [transaction.date, presentation.title]
        if !presentation.subtitle.isEmpty { lines.append(presentation.subtitle) }
        lines.append(amount)
        let accountNames = transaction.postings.map { labels[$0.account] ?? $0.account }
        lines.append(accountNames.joined(separator: " · "))
        if let tags = transaction.tags, !tags.isEmpty { lines.append(tags.map { "#" + $0 }.joined(separator: " ")) }
        return lines.joined(separator: "\n")
    }
}

/// Menu items built when the menu opens. A row's modifier runs for every row
/// that scrolls in, and finding the row's current transaction searches every
/// loaded one.
private struct LedgerDeferredMenu<Items: View>: View {
    @ViewBuilder let items: () -> Items
    var body: some View { items() }
}

private struct LedgerTransactionActions: ViewModifier {
    @EnvironmentObject private var session: LedgerSession
    let transaction: LedgerTransaction
    @State private var action: Action?
    @State private var confirmationFeedback = 0
    @State private var preparation: Task<Void, Never>?
    @State private var preparationID: UUID?
    @State private var preparationError: String?
    @State private var localAuthority: LedgerSession.LocalTransactionAction?

    private enum Kind { case edit, tags, delete, share, ask }
    private struct Action: Identifiable {
        let id = UUID()
        let kind: Kind
        let transaction: LedgerTransaction
        var authority: LedgerSession.LocalTransactionAction? = nil
    }

    private var resolved: LedgerTransaction? {
        guard session.phase == .ready, !session.privacyShielded else { return nil }
        switch session.transactionResolution(for: transaction.source) {
        case .visible(let current): return current
        case .unloaded: return session.isLocal ? transaction : nil
        case .unavailable: return nil
        }
    }

    private func canWrite(_ transaction: LedgerTransaction) -> Bool {
        transaction.source.hash?.isEmpty == false
            && !session.blocksWrites(to: transaction)
    }

    func body(content: Content) -> some View {
        content
            .contextMenu { LedgerDeferredMenu { menuItems } }
            .overlay(alignment: .trailing) {
                if preparationID != nil { ProgressView().accessibilityLabel("正在读取交易") }
            }
            .alert("无法读取交易", isPresented: Binding(
                get: { preparationError != nil }, set: { if !$0 { preparationError = nil } }
            )) { Button("好", role: .cancel) { preparationError = nil } }
            message: { Text(preparationError ?? "") }
            .sheet(item: $action, onDismiss: cancelPreparation) { action in
                actionSheet(action).ledgerPrivacyProtectedSheet()
            }
            .onDisappear {
                // A presenter can disappear during full-screen sheet adaptation.
                // Presented authority belongs to the sheet, not presenter visibility.
                if action == nil { cancelPreparation() }
            }
            .onChange(of: session.privacyShielded) { _, hidden in
                if hidden { action = nil; cancelPreparation() }
            }
            .onChange(of: session.phase) { _, phase in
                if phase != .ready { action = nil; cancelPreparation() }
            }
            .sensoryFeedback(.success, trigger: confirmationFeedback)
    }

    @ViewBuilder
    private var menuItems: some View {
        let current = resolved
        let writable = current.map(canWrite) ?? false
        Button("分享交易", systemImage: "square.and.arrow.up") { present(.share) }
            .disabled(current == nil)
            .accessibilityIdentifier("transaction-context-share")
        Button("编辑", systemImage: "pencil") { present(.edit) }
            .disabled(!writable || (!session.isLocal && current?.editableEntry == nil))
            .accessibilityIdentifier("transaction-context-edit")
        Button("复制摘要", systemImage: "doc.on.doc", action: copySummary)
            .disabled(current == nil)
            .accessibilityIdentifier("transaction-context-copy")
        Button("添加标签", systemImage: "tag") { present(.tags) }
            .disabled(!writable)
            .accessibilityIdentifier("transaction-context-tags")
        if session.agentIsTab {
            Button("问 Pilot", systemImage: "sparkles") { present(.ask) }
                .disabled(current == nil)
                .accessibilityIdentifier("transaction-context-pilot")
        }
        LedgerDiskFolderSourceMenuItems(source: transaction.source)
        Divider()
        Button("删除", systemImage: "trash", role: .destructive) { present(.delete) }
            .disabled(!writable)
            .accessibilityIdentifier("transaction-context-delete")
    }

    @ViewBuilder
    private func actionSheet(_ action: Action) -> some View {
        switch action.kind {
        case .share:
            TransactionShareSheet(
                transactions: [action.transaction],
                currency: session.ledger?.valuationCurrency ?? "CNY",
                accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
            )
            .environmentObject(session)
        case .edit:
            TransactionEditorView(
                transaction: action.transaction,
                accounts: session.ledger?.accounts ?? [],
                commodities: session.ledger?.commodities ?? []
            ) { entry in
                if let authority = action.authority {
                    do { try await session.updateLocalTransaction(action: authority, entry: entry) }
                    catch { endFailedAction(error); throw error }
                } else {
                    try await session.updateTransaction(source: action.transaction.source, entry: entry)
                }
                confirmationFeedback &+= 1
            }
        case .tags:
            TransactionTagEditorSheet(selectedCount: 1) { tags in
                if let authority = action.authority {
                    do { try await session.addLocalTransactionTags(action: authority, tags: tags) }
                    catch { endFailedAction(error); throw error }
                } else {
                    try await session.addTransactionTags(sources: [action.transaction.source], tags: tags)
                }
                confirmationFeedback &+= 1
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        case .ask:
            LedgerPilotSubjectSheet(subject: .transaction(action.transaction)) { self.action = nil }
        case .delete:
            TransactionDeleteSheet(transaction: action.transaction, localAction: action.authority,
                onFailed: { error in
                    if action.authority != nil { endFailedAction(error) }
                }, onDeleted: { confirmationFeedback &+= 1 })
        }
    }

    private func endFailedAction(_ error: Error) {
        // A submitted nonce is consumed even after rollback. Never offer a retry
        // that silently borrows authority for a potentially newer original.
        action = nil
        cancelPreparation()
        preparationError = error.localizedDescription + String(localized: " 请重新打开交易操作，核对最新内容后再试。")
    }

    private func cancelPreparation() {
        preparationID = nil
        preparation?.cancel()
        preparation = nil
        if let localAuthority { session.cancelLocalTransactionAction(localAuthority) }
        localAuthority = nil
    }

    private func present(_ kind: Kind) {
        guard preparationID == nil, let current = resolved else { return }
        if kind == .ask {
            action = Action(kind: kind, transaction: current)
            return
        }
        if kind != .share && !canWrite(current) { return }
        guard session.isLocal else {
            if case .edit = kind, current.editableEntry == nil { return }
            action = Action(kind: kind, transaction: current)
            return
        }
        cancelPreparation()
        let id = UUID()
        preparationID = id
        preparation = Task { @MainActor in
            do {
                let detail: LedgerTransaction
                let authority: LedgerSession.LocalTransactionAction?
                if kind == .share {
                    detail = try await session.localTransactionDetail(source: current.source)
                    authority = nil
                } else {
                    let actionKind: LedgerSession.LocalTransactionActionKind
                    switch kind {
                    case .edit: actionKind = .edit
                    case .tags: actionKind = .addTags
                    case .delete: actionKind = .delete
                    case .share, .ask: return
                    }
                    let prepared = try await session.prepareLocalTransactionAction(
                        sources: [current.source], kind: actionKind)
                    authority = prepared
                    detail = prepared.originals[0]
                }
                guard !Task.isCancelled, preparationID == id else {
                    if let authority { session.cancelLocalTransactionAction(authority) }
                    return
                }
                if kind == .edit, detail.editableEntry == nil {
                    if let authority { session.cancelLocalTransactionAction(authority) }
                    throw LedgerTransactionMutationError.sourceUnavailable
                }
                localAuthority = authority
                action = Action(kind: kind, transaction: detail, authority: authority)
            } catch {
                if !Task.isCancelled, preparationID == id { preparationError = error.localizedDescription }
            }
            if preparationID == id { preparationID = nil; preparation = nil }
        }
    }

    private func copySummary() {
        guard let current = resolved else { return }
        let text = LedgerTransactionCopySummary.text(
            for: current, accounts: session.ledger?.accounts ?? [], amountsVisible: session.amountsVisible
        )
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [
            .localOnly: true,
            .expirationDate: Date().addingTimeInterval(120)
        ])
        confirmationFeedback &+= 1
    }
}

/// Records a transaction in one tap from a page header. The fast editor used
/// to sit behind the 流水 overflow menu, three taps from the overview.
struct LedgerQuickEntryButton: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var presented = false
    var accessibilityID = "quick-entry"

    var body: some View {
        if session.isLocal, !session.isReadOnlyLedger {
            Button {
                LedgerFeedback.light()
                presented = true
            } label: {
                // `.iconbtn`: a bare glyph in a 44pt target, like the sync
                // button beside it. Balanced has no filled or accent controls
                // in the app bar.
                Image(systemName: "plus")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(BalancedPalette.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("记一笔")
            .accessibilityIdentifier(accessibilityID)
            .sheet(isPresented: $presented) {
                TransactionEditorView(
                    accounts: session.ledger?.accounts ?? [],
                    commodities: session.ledger?.commodities ?? []
                ) { entry in
                    try await session.addLocalTransaction(entry)
                }
                .ledgerPrivacyProtectedSheet()
            }
        }
    }
}

/// The kinds as `LedgerFilterTab`s, left aligned, scrolling when they overflow.
private struct BalancedTransactionFilterBar: View {
    @Binding var kindFilter: TransactionKindFilter
    /// nil while the full-range counts are still being computed.
    let counts: [TransactionKindFilter: Int]?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 24) {
                ForEach(TransactionKindFilter.allCases) { filter in
                    Button { kindFilter = filter } label: {
                        LedgerFilterTab(title: filter.title, count: counts.map { $0[filter, default: 0] }, selected: kindFilter == filter)
                    }.buttonStyle(.plain).accessibilityAddTraits(kindFilter == filter ? .isSelected : [])
                }
            }
        }
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .accessibilityIdentifier("transaction-kind-filter")
    }
}

/// `.settle` filter-result block (b04) — shown in place of the per-day kind
/// summary once a kind filter narrows the list: rows grouped by category in
/// ink, a single coloured total (the opposed-pair exception for the one
/// verified sum on screen).
private struct BalancedTransactionFilterSettle: View {
    @EnvironmentObject private var session: LedgerSession
    let kind: TransactionKindFilter
    let rows: [(label: String, minorUnits: Int)]
    let total: Int
    let count: Int
    let currency: String

    private var sign: String { kind == .expense ? "−" : kind == .income ? "+" : "" }
    private var totalColor: Color {
        switch kind {
        case .income: BalancedPalette.income
        case .expense: BalancedPalette.ink
        case .all, .transfer: BalancedPalette.ink
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("筛选结果").balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.secondary)
                Spacer(minLength: 12)
                Text("\(count) 笔").balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }.padding(.bottom, 10)
            VStack(spacing: 0) {
                ForEach(rows, id: \.label) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(row.label).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
                        Spacer(minLength: 8)
                        // No `.minimumScaleFactor` here: inside a List row it can lock
                        // onto an incorrect (far too small) scale from an early
                        // measurement pass. These strings are short and always fit.
                        Text(session.amountsVisible ? sign + MoneyText.format(minorUnits: abs(row.minorUnits), currency: currency, showsCurrency: false) : "••••••")
                            .font(BalancedWeight.text.font(size: LedgerType.body, relativeTo: .body))
                            .monospacedDigit().foregroundStyle(BalancedPalette.ink).lineLimit(1).fixedSize()
                            .ledgerRollingAmount(row.minorUnits)
                    }.padding(.vertical, 6)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("合计").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                Spacer(minLength: 8)
                // `.settle-total dd`: 30/500/-0.025em, same as OverviewView's settle total.
                // Rolls like AmountLabel; BalancedAmount itself is not used because its
                // `.minimumScaleFactor` mismeasures inside List rows (see above).
                Text(session.amountsVisible ? sign + MoneyText.format(minorUnits: abs(total), currency: currency, showsCurrency: false) : "••••••")
                    .font(BalancedWeight.medium.font(size: LedgerType.hero, relativeTo: .title))
                    .tracking(-0.75).monospacedDigit().foregroundStyle(totalColor).lineLimit(1).fixedSize()
                    .ledgerRollingAmount(total)
            }
            .padding(.top, 14)
            .overlay(alignment: .top) { BalancedPalette.ink.frame(height: 1) }
        }
        .padding(EdgeInsets(top: 18, leading: 20, bottom: 16, trailing: 20))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BalancedPalette.sunken)
    }
}

/// A day's heading: its date and weekday, the day's kind summary (if any) at
/// the trailing end, and a hairline under both.
private struct BalancedTransactionDayHeader: View {
    let section: TransactionDaySection
    /// The day's totals over the full range; nil until that scan finishes.
    let day: LocalTransactionScan.Day?
    let showsSummary: Bool
    let currency: String
    let amountsVisible: Bool

    var body: some View {
        // Worked out here, not by the list: the list makes a header for every
        // loaded day on each update, and only the ones on screen need a total.
        let summary = showsSummary
            ? BalancedDaySummary(section.transactions, day: day, currency: currency, amountsVisible: amountsVisible)
            : .empty
        HStack(alignment: .center, spacing: 10) {
            Text(section.monthDay + " " + section.weekday).balancedFont(size: LedgerType.note).monospacedDigit()
                .foregroundStyle(BalancedPalette.secondary)
            Spacer(minLength: 8)
            if !summary.text.isEmpty {
                Text(summary.text).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.secondary)
                    .ledgerRollingAmount(summary.minorUnits)
            }
        }
        .frame(minHeight: 20)
        .padding(.top, 20)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .textCase(nil)
    }
}

/// A day's kind summary and the figure it rolls on when the full-range scan
/// lands or a save changes the day. `minorUnits` is 0 for the transfer note.
private struct BalancedDaySummary {
    static let empty = BalancedDaySummary(text: "", minorUnits: 0)
    let text: String
    let minorUnits: Int

    private init(text: String, minorUnits: Int) {
        self.text = text
        self.minorUnits = minorUnits
    }

    /// Local lists load lazily, so a day can be split across windows; prefer the
    /// full-range day totals from the summary scan when they exist.
    init(_ transactions: [LedgerTransaction], day: LocalTransactionScan.Day?, currency: String, amountsVisible: Bool) {
        var income = day?.incomeTotal ?? 0
        var expense = day?.expenseTotal ?? 0
        var transfers = day?.hasTransfer ?? false
        for transaction in transactions where day == nil {
            let presentation = TransactionPresentation(transaction: transaction)
            switch presentation.kind {
            case .income: income += abs(presentation.minorUnits)
            case .expense: expense += abs(presentation.minorUnits)
            case .transfer: transfers = true
            }
        }
        // Masked with the row amounts, so hiding amounts hides the day totals too.
        func figure(_ minorUnits: Int) -> String {
            amountsVisible ? MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: false) : "••••••"
        }
        if income > 0 {
            self.init(text: String(localized: "收入 \(figure(income))"), minorUnits: income)
        } else if expense > 0 {
            self.init(text: String(localized: "支出 \(figure(expense))"), minorUnits: expense)
        } else {
            self = transfers ? .init(text: String(localized: "转账，不计收支"), minorUnits: 0) : .empty
        }
    }
}

private struct BalancedLedgerTransactionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let transaction: LedgerTransaction
    let accountLabels: [String: String]
    let accountCurrency: String
    let amountsVisible: Bool

    private func transferPath(_ presentation: TransactionPresentation) -> String? {
        guard presentation.kind == .transfer else { return nil }
        // Same source as the detail page's money flow: the sign of each posting
        // decides the direction, never the order the postings were written in.
        let flow = TransactionMoneyFlow.build(transaction: transaction, accountLabels: accountLabels, defaultCurrency: accountCurrency)
        guard !flow.fromLegs.isEmpty, !flow.toLegs.isEmpty else { return nil }
        let from = flow.fromLegs.map(\.label).joined(separator: "、")
        let to = flow.toLegs.map(\.label).joined(separator: "、")
        return from + " → " + to
    }

    /// No currency symbol on row amounts — only a settle total carries one.
    private func amountText(_ presentation: TransactionPresentation) -> String {
        guard amountsVisible else { return "••••••" }
        let sign = presentation.kind == .expense ? "−" : presentation.kind == .income ? "+" : ""
        return sign + MoneyText.format(minorUnits: abs(presentation.minorUnits), currency: presentation.currency, showsCurrency: presentation.currency != accountCurrency)
    }

    var body: some View {
        let presentation = TransactionPresentation(transaction: transaction)
        let visual = TransactionVisualCategory.resolve(transaction: transaction, presentation: presentation, accountLabels: accountLabels)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(presentation.title).balancedFont(size: LedgerType.body, weight: .medium)
                    .foregroundStyle(BalancedPalette.ink).lineLimit(2)
                if let transferPath = transferPath(presentation) {
                    Text(transferPath).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(2)
                } else {
                    Text(presentation.subtitle).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(2)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                // `.txn .val .amt`: 15.5/500, tabular. Only income is drawn in
                // colour; expense and transfers stay ink and carry their meaning
                // in the sign — batch 1's opposed-pair rule.
                Text(amountText(presentation))
                    .font(BalancedWeight.medium.font(size: LedgerType.body, relativeTo: .body))
                    .monospacedDigit()
                    .foregroundStyle(presentation.kind == .income ? BalancedPalette.income : BalancedPalette.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .accessibilityIdentifier("transaction-card-amount-\(transaction.source.line)")
                Text(presentation.isRefund ? String(localized: "退款") : presentation.kind == .transfer ? String(localized: "转账") : visual.categoryLabel).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .accessibilityIdentifier("transaction-category-\(transaction.source.line)")
            }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .contentShape(Rectangle())
    }
}

/// Tail of the scrolling list. The rows before it normally asked for the next
/// window already; appearing on screen asks again, and the row is also a button
/// so a stalled fetch has an explicit retry. Windows are appended (never
/// replaced), so the reading position holds.
private struct TransactionInfiniteScrollFooter: View {
    @ObservedObject var append: LocalTransactionAppendState
    let loadMore: () -> Void

    var body: some View {
        let loading = append.isLoading
        Button(action: loadMore) {
            HStack(spacing: 8) {
                if loading {
                    ProgressView().controlSize(.small).tint(BalancedPalette.meta)
                    Text("正在加载更多流水…")
                } else {
                    Image(systemName: "arrow.down.circle").font(.system(size: 14))
                    Text("继续加载")
                }
            }
            .balancedFont(size: LedgerType.note)
            .foregroundStyle(BalancedPalette.meta)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .onAppear(perform: loadMore)
        .accessibilityIdentifier("transaction-load-more")
        .accessibilityLabel(loading ? "正在加载更多流水" : "继续加载更多流水")
    }
}

/// Reports whether the list is at rest, where the system says (iOS 18).
private struct TransactionScrollRest: ViewModifier {
    let changed: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onAppear { changed(true) }
                .onScrollPhaseChange { _, phase in changed(phase == .idle) }
        } else {
            content
        }
    }
}

/// The wide-screen table's 继续加载, under the rows.
private struct TransactionTableLoadMoreButton: View {
    @ObservedObject var append: LocalTransactionAppendState
    let loadMore: () -> Void

    var body: some View {
        let loading = append.isLoading
        Button(action: loadMore) {
            HStack(spacing: 6) {
                if loading { ProgressView().controlSize(.small) }
                Text(loading ? String(localized: "正在加载更多流水…") : String(localized: "继续加载"))
            }
        }
        .buttonStyle(.plain)
        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.ink)
        .disabled(loading)
        .accessibilityIdentifier("transaction-load-more")
    }
}

struct TransactionsView: View {
    static let localWindowLimits = LocalTransactionWindow.Limits(maxRows: LocalTransactionWindow.listPageRows)

    @EnvironmentObject private var session: LedgerSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filters = LedgerTransactionFilter()
    @State private var listCache = TransactionListCache()
    /// What the search field shows. `filters.query` follows it after a pause, so
    /// each keystroke does not re-filter the rows and restart the window read.
    @State private var searchText = ""
    static let searchDebounceNanoseconds: UInt64 = 250_000_000
    @State private var filterPresented = false
    @State private var storagePresented = false
    @State private var duplicateTarget: LedgerTransaction?
    @State private var editingTarget: LedgerTransaction?
    @State private var deletionTarget: LedgerTransaction?
    @State private var isSelecting = false
    @State private var selectedTransactionIDs: Set<String> = []
    @State private var localSelection: LocalTransactionSelection?
    @State private var localSelectionFacts: LocalTransactionSelectionScan.Result?
    @State private var batchSharePresented = false
    @State private var singleShareTarget: LedgerTransaction?
    @State private var tagEditorPresented = false
    @State private var eventTagListPresented = false
    @State private var actionMessage: String?
    @State private var actionMessageStyle: LedgerStatusStyle = .failure
    @State private var confirmationFeedback = 0
    @State private var selectionFeedback = 0
    @State private var localAction: LedgerSession.LocalTransactionAction?
    @State private var actionTask: Task<Void, Never>?
    @State private var actionRequestID: UUID?
    @State private var preparingTags = false
    @State private var exportTask: Task<Void, Never>?
    @State private var exportRequestID: UUID?
    @State private var preparingLegacyShare = false
    @State private var fileExport: LocalTransactionShareExport?
    @State private var fileExportOwner: LocalTransactionShareExport?
    /// Whether the page is wide enough for the table (`tableMinimumWidth`).
    @State private var pageFitsTable = false
    @State private var tableSelection: Set<LedgerTransaction.ID> = []
    @State private var tableSortOrder = TransactionListCache.defaultTableOrder
    @State private var tableEditMode: EditMode = .inactive
    @State private var tableBatch: TransactionTableBatchRequest?
    @State private var openedTransactionID: LedgerTransaction.ID?
    @State private var openedTransaction: LedgerTransaction?

    /// From this width an iPad or a Mac window shows 流水 as a table with
    /// columns (`TransactionLedgerTable`) instead of the two-line list.
    nonisolated static let tableMinimumWidth: CGFloat = 900

    /// The table, on an iPad or a Mac with a regular width of at least
    /// `tableMinimumWidth`. An iPhone always keeps the list.
    private var usesTable: Bool {
        UIDevice.current.userInterfaceIdiom != .phone
            && horizontalSizeClass == .regular
            && pageFitsTable
    }

    private struct WindowRequestKey: Equatable {
        let revision: UUID?
        let reload: Int
        let range: LedgerDateRange
        let filter: LedgerTransactionFilter
        let readable: Bool
    }

    private var windowRequestKey: WindowRequestKey {
        .init(revision: session.localTransactionPresentationRevision, reload: session.localTransactionReloadID, range: session.selectedRange,
              filter: filters, readable: session.isLocal && session.phase == .ready && !session.privacyShielded
                && !session.isRangeLoading && !session.isValuationCurrencyLoading
                && !session.transactionMutationStates.values.contains(.pending))
    }

    private struct SelectionReadKey: Equatable {
        let selection: LocalTransactionSelection?
        let filter: LedgerTransactionFilter
        let readable: Bool
    }

    private var selectionReadKey: SelectionReadKey {
        .init(selection: isSelecting && session.isLocal ? localSelection : nil,
              filter: filters, readable: windowRequestKey.readable)
    }

    private var currentLocalSelection: LocalTransactionSelection? {
        guard let localSelection,
              localSelection.revisionID == session.localTransactionPresentationRevision,
              localSelection.start == session.selectedRange.start,
              localSelection.end == session.selectedRange.queryEndExclusive else { return nil }
        return localSelection
    }

    private var displayedTransactions: [LedgerTransaction] { listContent.rows }

    /// The rows on screen and their days. Remote rows already drop a confirmed
    /// deletion through the session's projection; local rows come from windows
    /// and bootstrap pages read before the write, so they are filtered here until
    /// the next generation (which no longer has the row) lands.
    private var listContent: TransactionListCache.Content { listContent(hiding: hiddenConfirmedDeletionIDs) }

    private func listContent(hiding hidden: Set<LedgerTransaction.ID>) -> TransactionListCache.Content {
        guard session.isLocal else {
            return listCache.content(source: transactions, generation: nil, filter: filters)
        }
        let windows = session.localTransactionAccumulatedRows
        return windows.isEmpty
            ? listCache.content(source: session.localBootstrapTransactions, generation: nil, filter: filters, hidden: hidden)
            : listCache.content(source: windows, generation: session.localTransactionRowsGeneration, filter: filters, hidden: hidden)
    }

    private func isHiddenConfirmedDeletion(_ row: LedgerTransaction) -> Bool {
        guard session.transactionMutationPhase(for: row) == .confirmed,
              case .unavailable = session.transactionResolution(for: row.source) else { return false }
        return true
    }

    /// Local rows a confirmed deletion is hiding. Only these drive the list's
    /// delete animation: other confirmed writes (an edit, a 200-row tag add)
    /// update their rows in place, and page appends never animate.
    private var hiddenConfirmedDeletionIDs: Set<LedgerTransaction.ID> {
        guard session.isLocal, session.transactionMutationStates.values.contains(.confirmed) else { return [] }
        let rows = session.localTransactionAccumulatedRows.isEmpty
            ? session.localBootstrapTransactions
            : session.localTransactionAccumulatedRows
        return Set(rows.lazy.filter(isHiddenConfirmedDeletion).map(\.id))
    }

    /// Same scope as `displayedTransactions` but ignores the active kind
    /// filter (search/account/tags still apply) — used only to compute the
    /// `.seg` tab counts, which must stay stable as the kind tab changes
    /// rather than collapsing to the active tab's own count.
    private var kindAgnosticDisplayedTransactions: [LedgerTransaction] {
        var kindAgnostic = filters
        kindAgnostic.kind = .all
        if session.isLocal {
            return (session.localTransactionAccumulatedRows.isEmpty
                ? session.localBootstrapTransactions
                : session.localTransactionAccumulatedRows)
                .filter(kindAgnostic.matches)
        }
        return transactions.filter(kindAgnostic.matches)
    }

    /// True while the rows for the current range are still being read, so an
    /// empty list means "not loaded yet" rather than "no transactions". The empty
    /// state is shown only after a read finished (or failed) with nothing to show.
    private var isAwaitingRows: Bool {
        if session.isRangeLoading || session.isValuationCurrencyLoading { return true }
        guard session.isLocal else { return false }
        if session.isLocalTransactionWindowLoading { return true }
        // Before the first window of this range/filter lands (the read task has not
        // started yet, or a reset just cleared it), there is nothing to judge.
        return session.localTransactionWindow == nil && session.localTransactionWindowError == nil
            && session.phase == .ready && !session.privacyShielded
    }

    private var transactions: [LedgerTransaction] {
        session.visibleTransactions
    }

    private var filteredTransactions: [LedgerTransaction] {
        transactions.filter(filters.matches)
    }

    private var availableAccounts: [String] {
        if session.isLocal { return session.localTransactionSummary?.availableAccounts ?? [] }
        return Array(Set(transactions.flatMap { $0.postings.map(\.account) }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var availableTags: [String] {
        if session.isLocal { return session.localTransactionSummary?.availableTags ?? [] }
        return Array(Set(transactions.flatMap { $0.tags ?? [] }.filter { !$0.isEmpty }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var activeStructuredFilterCount: Int {
        (filters.kind == .all ? 0 : 1)
            + (filters.account == nil ? 0 : 1)
            + (filters.tags.isEmpty ? 0 : 1)
    }

    /// Local lists load lazily, so tab counts come from the full-range scan, not
    /// from the windows scrolled so far. nil while that scan is still running.
    private var displayedKindCounts: [TransactionKindFilter: Int]? {
        guard session.isLocal else { return balancedKindCounts(for: kindAgnosticDisplayedTransactions) }
        // The local window is read with the kind filter applied, so its rows
        // cannot produce counts for the other tabs either.
        guard let counts = session.localTransactionSummary?.kindCounts
                ?? session.localTransactionKindCountsHint(for: filters) else { return nil }
        return Dictionary(uniqueKeysWithValues: TransactionKindFilter.allCases.map { ($0, counts[$0]) })
    }

    private func balancedKindCounts(for transactions: [LedgerTransaction]) -> [TransactionKindFilter: Int] {
        var counts = Dictionary(uniqueKeysWithValues: TransactionKindFilter.allCases.map { ($0, 0) })
        for transaction in transactions {
            counts[.all, default: 0] += 1
            switch TransactionPresentation(transaction: transaction).kind {
            case .expense: counts[.expense, default: 0] += 1
            case .income: counts[.income, default: 0] += 1
            case .transfer: counts[.transfer, default: 0] += 1
            }
        }
        return counts
    }

    var isRoot = true


    /// `.settle` filter-result block (b04) — only once a kind filter narrows
    /// the list. Rows group by the leaf category within the current range.
    private func balancedFilterSettle(_ transactions: [LedgerTransaction], accountLabels: [String: String]) -> (rows: [(label: String, minorUnits: Int)], total: Int, count: Int)? {
        guard filters.kind != .all else { return nil }
        if session.isLocal {
            // Loaded rows are only the windows scrolled so far; totals must come
            // from the full-range scan, so show nothing until it finishes.
            guard let summary = session.localTransactionSummary else { return nil }
            return balancedFilterSettle(summary, accountLabels: accountLabels)
        }
        return balancedFilterSettleRows(transactions, accountLabels: accountLabels)
    }

    private func balancedFilterSettle(_ summary: LocalTransactionScan.Result, accountLabels: [String: String]) -> (rows: [(label: String, minorUnits: Int)], total: Int, count: Int)? {
        guard summary.matchedCount > 0 else { return nil }
        var totals: [String: Int] = [:]
        var total = 0
        for category in summary.categories {
            let label = TransactionCategoryPresentation(key: category.key, accountLabels: accountLabels).label
            let leaf = label.split(separator: "›").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? label
            totals[leaf, default: 0] &+= category.total
            total &+= category.total
        }
        let rows = totals.map { (label: $0.key, minorUnits: $0.value) }.sorted { lhs, rhs in
            if lhs.minorUnits != rhs.minorUnits { return lhs.minorUnits > rhs.minorUnits }
            return lhs.label < rhs.label
        }
        return (rows, total, summary.matchedCount)
    }

    private func balancedFilterSettleRows(_ transactions: [LedgerTransaction], accountLabels: [String: String]) -> (rows: [(label: String, minorUnits: Int)], total: Int, count: Int)? {
        guard !transactions.isEmpty else { return nil }
        var totals: [String: Int] = [:]
        var order: [String] = []
        var total = 0
        for transaction in transactions {
            let presentation = TransactionPresentation(transaction: transaction)
            let visual = TransactionVisualCategory.resolve(transaction: transaction, presentation: presentation, accountLabels: accountLabels)
            let parts = visual.categoryLabel.split(separator: "›")
            let leaf: String
            if let lastPart = parts.last {
                leaf = lastPart.trimmingCharacters(in: .whitespaces)
            } else {
                leaf = visual.categoryLabel
            }
            let amount = abs(presentation.minorUnits)
            if totals[leaf] == nil { order.append(leaf) }
            totals[leaf, default: 0] += amount
            total += amount
        }
        var rows: [(label: String, minorUnits: Int)] = []
        for label in order { rows.append((label: label, minorUnits: totals[label] ?? 0)) }
        rows.sort { lhs, rhs in
            if lhs.minorUnits != rhs.minorUnits { return lhs.minorUnits > rhs.minorUnits }
            return lhs.label < rhs.label
        }
        return (rows, total, transactions.count)
    }

    private var selectedTransactions: [LedgerTransaction] {
        if session.isLocal {
            guard let selection = currentLocalSelection else { return [] }
            return session.visibleGlobalTransactions.filter { filters.matches($0) && selection.contains($0) }
        }
        return filteredTransactions.filter { selectedTransactionIDs.contains($0.id) }
    }

    private var selectedCount: Int {
        session.isLocal
            ? (localSelectionFacts?.selectedCount ?? currentLocalSelection?.explicitSelectedCount ?? 0)
            : selectedTransactionIDs.count
    }

    private var allVisibleSelected: Bool {
        if session.isLocal { return localSelectionFacts?.allMatchingSelected ?? false }
        return !filteredTransactions.isEmpty && filteredTransactions.allSatisfy { selectedTransactionIDs.contains($0.id) }
    }

    private func toggleAllVisible() {
        if session.isLocal {
            guard var selection = currentLocalSelection,
                  selection.explicitSelectedCount != nil || localSelectionFacts != nil,
                  (session.localTransactionSummary?.matchedCount ?? 0) > 0 else { return }
            selection.setAll(matching: filters, selected: !allVisibleSelected)
            localSelection = selection
            localSelectionFacts = nil
            selectionFeedback &+= 1
            return
        }
        if allVisibleSelected {
            selectedTransactionIDs.removeAll()
        } else {
            selectedTransactionIDs = Set(filteredTransactions.map(\.id))
        }
        selectionFeedback &+= 1
    }

    private func toggleSelection(_ transaction: LedgerTransaction) {
        LedgerFeedback.selection()
        if session.isLocal {
            guard var selection = currentLocalSelection else { return }
            selection.toggle(transaction)
            localSelection = selection
            localSelectionFacts = nil
            return
        }
        if selectedTransactionIDs.contains(transaction.id) {
            selectedTransactionIDs.remove(transaction.id)
        } else {
            selectedTransactionIDs.insert(transaction.id)
        }
    }

    private func beginSelection(with transaction: LedgerTransaction? = nil) {
        if session.isLocal {
            guard let revision = session.localTransactionPresentationRevision else {
                actionMessageStyle = .failure
                actionMessage = String(localized: "账本版本尚未就绪，请刷新后重试。")
                return
            }
            var selection = LocalTransactionSelection(revisionID: revision,
                start: session.selectedRange.start, end: session.selectedRange.queryEndExclusive)
            if let transaction { selection.set(transaction, selected: true) }
            localSelection = selection
            localSelectionFacts = nil
        } else {
            selectedTransactionIDs = Set(transaction.map { [$0.id] } ?? [])
        }
        isSelecting = true
    }

    private func endSelection() {
        isSelecting = false
        localSelection = nil
        localSelectionFacts = nil
        selectedTransactionIDs.removeAll()
    }

    private func loadSelectionFacts(_ key: SelectionReadKey) async {
        localSelectionFacts = nil
        guard key.readable, let selection = key.selection, selection.hasDecisions,
              currentLocalSelection == selection else { return }
        do {
            let facts = try await session.localTransactionSelectionFacts(filter: key.filter, selection: selection)
            guard !Task.isCancelled, selectionReadKey == key else { return }
            localSelectionFacts = facts
        } catch {
            guard !Task.isCancelled, selectionReadKey == key else { return }
            actionMessageStyle = .failure
            actionMessage = error.localizedDescription
        }
    }

    private var accountLabels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    private var transactionList: some View {
        let labels = accountLabels
        let hiddenDeletions = hiddenConfirmedDeletionIDs
        let content = listContent(hiding: hiddenDeletions)
        let displayed = content.rows
        // A remote list's displayed rows already are the filtered rows; a local
        // list never shows the remote footer. Filtering again per body was waste.
        let filtered = session.isLocal ? [] : displayed
        let kindCounts = displayedKindCounts
        let filterSettle = balancedFilterSettle(displayed, accountLabels: labels)
        let summaryDays: [String: LocalTransactionScan.Day] = session.isLocal
            ? Dictionary(session.localTransactionSummary?.days.map { ($0.date, $0) } ?? [], uniquingKeysWith: { first, _ in first })
            : [:]
        let headerCurrency = session.ledger?.summary.currency ?? "CNY"
        // Same condition as the loading row below. Keyed on the placeholder, not on
        // `isAwaitingRows`, which is also true while a page is appended.
        let showsPlaceholder = displayed.isEmpty && isAwaitingRows
        return List {
            Section {
                VStack(spacing: 0) {
                    HStack(spacing: 9) {
                        Image(systemName: "magnifyingglass").font(.system(size: 15))
                        TextField("商户、备注或标签", text: $searchText)
                            .balancedFont(size: LedgerType.body).autocorrectionDisabled()
                            .accessibilityIdentifier("transaction-quick-search")
                            // ⌘F (LedgerKeyboardCommands.swift).
                            .ledgerFindTarget()
                        if !searchText.isEmpty {
                            Button { searchText = ""; filters.query = "" } label: { Image(systemName: "xmark.circle") }
                                .frame(width: 44, height: 44).accessibilityLabel("清除流水搜索")
                        }
                    }
                    .foregroundStyle(BalancedPalette.meta).padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
                    .padding(.bottom, 8)
                    HStack(spacing: 8) {
                        BalancedTransactionFilterBar(kindFilter: $filters.kind, counts: kindCounts)
                        Button("筛选", systemImage: "line.3.horizontal.decrease") { filterPresented = true }
                            .labelStyle(.iconOnly).font(.system(size: 17))
                            .foregroundStyle(BalancedPalette.ink).buttonStyle(.plain)
                            .frame(width: 36, height: 44, alignment: .trailing).contentShape(Rectangle())
                    }
                }
                .padding(.top, 4)
                .id("transaction-list-top")
            }
            .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if let filterSettle {
                Section {
                    BalancedTransactionFilterSettle(kind: filters.kind, rows: filterSettle.rows, total: filterSettle.total,
                        count: filterSettle.count, currency: session.ledger?.summary.currency ?? "CNY")
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if activeStructuredFilterCount > (filters.kind == .all ? 0 : 1) {
                Section {
                    TransactionFilterChips(filters: $filters)
                }
            }
            if let error = session.errorMessage {
                Section { StatusBanner(message: error, onDismiss: session.dismissError) }
            }
            if let actionMessage {
                Section {
                    StatusBanner(message: actionMessage, style: actionMessageStyle) { self.actionMessage = nil }
                }
            }
            if session.isLocal {
                if let error = session.localTransactionWindowError {
                    Section {
                        StatusBanner(message: error, onDismiss: {})
                        Button("重新读取流水") { Task { await loadWindow() } }
                    }
                }
                if let error = session.localTransactionSummaryError {
                    Section {
                        StatusBanner(message: error, onDismiss: {})
                        Button("重新统计完整范围") { Task { await session.loadLocalTransactionSummary() } }
                    }
                }
            }
            if showsPlaceholder {
                Section {
                    LedgerLoadingView(title: String(localized: "正在读取流水…"), layout: .page)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("transaction-list-loading")
                    .transition(.opacity)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if displayed.isEmpty && (!session.isLocal || !session.localTransactionHasMore) {
                BalancedEmptyState(
                    glyph: "list.bullet.rectangle",
                    title: filters.query.isEmpty && activeStructuredFilterCount == 0 ? String(localized: "所选范围暂无流水") : String(localized: "没有匹配的交易"),
                    detail: String(localized: "调整时间范围或搜索条件。")
                )
                // Sit on the page paper like the loading row above, without the
                // plain list's white row fill and inset separator.
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if displayed.isEmpty && !isAwaitingRows && session.isLocal && session.localTransactionHasMore {
                // The current window matched nothing but the reader still has rows to
                // check, so keep the spinner reachable instead of stranding the list.
                Section {
                    TransactionInfiniteScrollFooter(append: session.localTransactionAppend, loadMore: loadMoreRows)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            ForEach(content.sections.days) { group in
                // On a Mac the day heading scrolls with its rows (see LedgerScrollingSection).
                LedgerScrollingSection {
                    // The mode is chosen per day, not per row: a row that could be one
                    // of two views makes the List build every loaded row on each
                    // update just to count them.
                    if isSelecting {
                        ForEach(group.transactions) { transaction in
                            selectableRow(for: transaction, accountLabels: labels)
                                .onAppear { rowAppeared(transaction) }
                        }
                    } else {
                        ForEach(group.transactions) { transaction in
                            transactionRow(for: transaction, accountLabels: labels)
                                .onAppear { rowAppeared(transaction) }
                        }
                    }
                } header: {
                    // Only in the unfiltered (全部) tab: once a kind filter narrows the
                    // list the day total is redundant with the settle block above it.
                    BalancedTransactionDayHeader(section: group, day: summaryDays[group.date], showsSummary: filters.kind == .all,
                        currency: headerCurrency, amountsVisible: session.amountsVisible)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(BalancedPalette.page)
            }
            if !displayed.isEmpty {
                Section {
                    if session.isLocal && session.localTransactionHasMore {
                        TransactionInfiniteScrollFooter(append: session.localTransactionAppend, loadMore: loadMoreRows)
                    } else {
                        Text(balancedListFootnote(count: displayed.count))
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                            .padding(.top, 12).padding(.bottom, 20)
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if !session.isLocal && !filtered.isEmpty {
                Section {
                    Text("\(filtered.count) / \(transactions.count) 笔")
                        .balancedFont(size: LedgerType.note).monospacedDigit()
                        .foregroundStyle(BalancedPalette.meta)
                }
                .listRowBackground(Color.clear)
            }
        }
        // Rows landing cross-fade over the loading placeholder. Clearing the list
        // (a range or filter reset) stays instant, so a 1,000-row window is never
        // animated out, and appending a page to rows already shown is not animated.
        .animation(reduceMotion || showsPlaceholder ? nil : LedgerMotion.segment, value: showsPlaceholder)
        // A confirmed deletion leaves through the List's own delete animation.
        // Retiring the last receipt (when the next generation lands) is instant.
        .animation(reduceMotion || hiddenDeletions.isEmpty ? nil : LedgerMotion.value, value: hiddenDeletions)
    }

    /// Appends the next window at once: the footer, and the table's last rows.
    /// The session ignores a request while another read runs; rows that read is
    /// holding back are added now.
    private func loadMoreRows() {
        guard session.isLocal, session.localTransactionHasMore else { return }
        listCache.releaseRows()
        guard !session.isLocalTransactionWindowLoading else { return }
        Task { await session.loadNextLocalTransactionWindow() }
    }

    /// Reads well ahead of the reader and adds the rows while the list is at
    /// rest (see `TransactionListCache`), so a scroll neither waits nor stutters.
    private func rowAppeared(_ transaction: LedgerTransaction) {
        if listCache.rowAppeared(transaction.id) { readAhead() }
    }

    private func readAhead() {
        guard !usesTable, session.isLocal, session.localTransactionHasMore,
              listCache.runway < TransactionListCache.runwayTarget, !session.isLocalTransactionWindowLoading else { return }
        let cache = listCache
        Task {
            await session.loadNextLocalTransactionWindow(windows: TransactionListCache.windowsPerRead) {
                await cache.waitUntilRowsCanBeAdded()
            }
        }
    }

    /// `.note` under the list — the filtered tab points at the settle block
    /// above it instead of repeating the "fully loaded" footnote.
    private func balancedListFootnote(count: Int) -> String {
        guard filters.kind == .all else { return String(localized: "筛选只作用于当前区间，其余账目未被隐藏。") }
        if session.isLocal, session.localTransactionReachedRowCap {
            return String(localized: "已加载 \(count) 笔，收窄时间范围可以看得更远。长按查看更多操作，左滑可多选或删除，右滑可分享。")
        }
        return String(localized: "已全部加载 \(count) 笔。长按查看更多操作，左滑可多选或删除，右滑可分享。")
    }

    @ViewBuilder
    private var pageContent: some View {
        if usesTable {
            transactionTable
        } else {
            // No ScrollViewReader: appended windows extend the list in place, so the
            // reading position never resets when more rows arrive.
            transactionList
                .listStyle(.plain)
                .listSectionSpacing(0)
                .tint(BalancedPalette.fill)
                .modifier(TransactionScrollRest { [listCache] in listCache.scrollChanged(atRest: $0) })
        }
    }

    // MARK: - Wide-screen table

    /// The loaded rows in the table's sort. Sorting reorders what is loaded;
    /// scrolling to the end still reads the next window.
    private var tableRows: [TransactionTableRow] {
        _ = listContent
        return listCache.tableRows(accountLabels: accountLabels, order: tableSortOrder)
    }

    /// Sheets the list presents; the table's keys stay quiet under them.
    private var anyListSheetPresented: Bool {
        storagePresented || filterPresented || eventTagListPresented || tagEditorPresented || batchSharePresented
            || duplicateTarget != nil || editingTarget != nil || deletionTarget != nil
            || singleShareTarget != nil || fileExport != nil
    }

    private var tableCanWrite: Bool {
        session.isLocal && session.phase == .ready && !session.privacyShielded && !session.isReadOnlyLedger
    }

    private func clearTablePresentation() {
        tableBatch = nil
        tableSelection.removeAll()
        tableEditMode = .inactive
    }

    private var transactionTable: some View {
        let labels = accountLabels
        let rows = tableRows
        let selectedRows = rows.filter { tableSelection.contains($0.id) }
        let currency = session.ledger?.valuationCurrency ?? "CNY"
        return VStack(spacing: 0) {
            tableHeader(labels: labels, selectedRows: selectedRows, currency: currency)
            if rows.isEmpty {
                tableEmptyState
            } else {
                TransactionLedgerTable(
                    rows: rows,
                    selection: $tableSelection,
                    sortOrder: $tableSortOrder,
                    editMode: $tableEditMode,
                    accountCurrency: currency,
                    canWrite: tableCanWrite,
                    onAction: { action, ids in performTableAction(action, ids: ids) },
                    onReachEnd: loadMoreRows
                )
            }
            tableFooter(loadedCount: rows.count)
        }
        .background(BalancedPalette.page)
    }

    private func tableHeader(labels: [String: String], selectedRows: [TransactionTableRow], currency: String) -> some View {
        let count: Int? = session.isLocal
            ? session.localTransactionSummary?.matchedCount ?? session.localTransactionKindCountsHint(for: filters)?[filters.kind]
            : displayedTransactions.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 18) {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").font(.system(size: 14))
                    TextField("商户、备注或标签", text: $searchText)
                        .balancedFont(size: LedgerType.body).autocorrectionDisabled()
                        .accessibilityIdentifier("transaction-quick-search")
                    if !searchText.isEmpty {
                        Button { searchText = ""; filters.query = "" } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清除流水搜索")
                    }
                }
                .foregroundStyle(BalancedPalette.meta).padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
                .frame(maxWidth: 320)
                BalancedTransactionFilterBar(kindFilter: $filters.kind, counts: displayedKindCounts)
                    .frame(maxWidth: 420)
                Spacer(minLength: 8)
                Text((filters.account.flatMap { labels[$0] ?? $0 } ?? String(localized: "全部账户")) + " · "
                     + (count.map { String(localized: "\($0) 笔") } ?? String(localized: "统计中")))
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                    .lineLimit(1)
                Button("筛选", systemImage: "line.3.horizontal.decrease") { filterPresented = true }
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.ink)
                    .buttonStyle(.plain)
                Button(tableEditMode.isEditing ? String(localized: "完成") : String(localized: "选择")) {
                    tableEditMode = tableEditMode.isEditing ? .inactive : .active
                    if !tableEditMode.isEditing { tableSelection.removeAll() }
                }
                .balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.ink)
                .buttonStyle(.plain)
                .accessibilityIdentifier("transaction-table-select-mode")
            }
            if activeStructuredFilterCount > (filters.kind == .all ? 0 : 1) {
                TransactionFilterChips(filters: $filters)
            }
            if let error = session.errorMessage {
                StatusBanner(message: error, onDismiss: session.dismissError)
            }
            if let actionMessage {
                StatusBanner(message: actionMessage, style: actionMessageStyle) { self.actionMessage = nil }
            }
            if session.isLocal, let error = session.localTransactionWindowError {
                HStack {
                    StatusBanner(message: error, onDismiss: {})
                    Button("重新读取流水") { Task { await loadWindow() } }
                }
            }
            if session.isLocal, let error = session.localTransactionSummaryError {
                HStack {
                    StatusBanner(message: error, onDismiss: {})
                    Button("重新统计完整范围") { Task { await session.loadLocalTransactionSummary() } }
                }
            }
            if !selectedRows.isEmpty {
                TransactionTableSelectionBar(
                    rows: selectedRows,
                    accountCurrency: currency,
                    canWrite: tableCanWrite,
                    onAction: { performTableAction($0, ids: tableSelection) },
                    onClear: { tableSelection.removeAll() }
                )
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .animation(reduceMotion ? nil : LedgerMotion.segment, value: selectedRows.isEmpty)
    }

    @ViewBuilder
    private var tableEmptyState: some View {
        if isAwaitingRows {
            LedgerLoadingView(title: String(localized: "正在读取流水…"), layout: .page)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("transaction-list-loading")
        } else {
            BalancedEmptyState(
                glyph: "list.bullet.rectangle",
                title: filters.query.isEmpty && activeStructuredFilterCount == 0 ? String(localized: "所选范围暂无流水") : String(localized: "没有匹配的交易"),
                detail: String(localized: "调整时间范围或搜索条件。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Loaded count, the next window, and what a sort covers.
    private func tableFooter(loadedCount: Int) -> some View {
        let hasMore = session.isLocal && session.localTransactionHasMore
        return HStack(spacing: 12) {
            Text(hasMore
                 ? String(localized: "已加载 \(loadedCount) 笔，排序和全选只作用于已加载的流水")
                 : String(localized: "已全部加载 \(loadedCount) 笔"))
                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            Spacer(minLength: 8)
            if hasMore {
                TransactionTableLoadMoreButton(append: session.localTransactionAppend, loadMore: loadMoreRows)
            }
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 36)
        .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
    }

    /// One entry point for the selection bar, the context menu and the keys.
    private func performTableAction(_ action: TransactionTableAction, ids: Set<LedgerTransaction.ID>) {
        guard !ids.isEmpty, session.phase == .ready, !session.privacyShielded else { return }
        let rows = tableRows.filter { ids.contains($0.id) }
        guard !rows.isEmpty else { return }
        switch action {
        case .open:
            guard rows.count == 1 else { return }
            openedTransaction = rows[0].transaction
            openedTransactionID = rows[0].id
        case .copy:
            let text = TransactionTableTSV.text(rows, amountsVisible: session.amountsVisible)
            UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(120)
            ])
            confirmationFeedback &+= 1
            actionMessageStyle = .confirmed
            actionMessage = String(localized: "已复制 \(rows.count) 笔流水，可粘贴到 Numbers 或 Excel。")
        case .category, .payee, .addTags, .removeTags, .delete:
            guard tableCanWrite else { return }
            let eligible = rows.map(\.transaction).filter(isTagEligible)
            guard !eligible.isEmpty else {
                actionMessageStyle = .failure
                actionMessage = String(localized: "所选交易缺少并发校验信息或正在保存，暂无法修改。")
                return
            }
            guard eligible.count <= TransactionBatchPlan.maximumCount else {
                actionMessageStyle = .failure
                actionMessage = TransactionBatchPlan.BatchError.tooMany.localizedDescription
                return
            }
            let kind: TransactionTableBatchRequest.Kind
            switch action {
            case .category: kind = .category
            case .payee: kind = .payee
            case .addTags: kind = .addTags
            case .removeTags: kind = .removeTags
            default: kind = .delete
            }
            tableBatch = TransactionTableBatchRequest(kind: kind, transactions: eligible)
        }
    }

    private var navigationContent: some View {
        pageContent
        // The table uses the whole width for its columns; the list keeps the
        // readable column.
        .terminalPageChrome(String(localized: "流水"), isRoot: isRoot, showsTimeRange: true, actions: AnyView(transactionActions),
                            readableWidth: usesTable ? nil : LedgerLayout.readableContentWidth,
                            macActions: transactionMacActions)
        .navigationDestination(item: $openedTransactionID) { id in
            if let transaction = openedTransaction, transaction.id == id {
                TransactionDetailView(transaction: transaction)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await session.refresh() }
        .task(id: windowRequestKey) {
            if windowRequestKey.readable { await loadWindow(reuseCurrent: true) }
        }
        .task(id: searchText) {
            guard searchText != filters.query else { return }
            try? await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
            guard !Task.isCancelled else { return }
            filters.query = searchText
        }
        // Filters set elsewhere (a deep link, a cleared filter) win over the field.
        .onChange(of: filters.query) { _, query in
            if query != searchText { searchText = query }
        }
    }

    @ViewBuilder
    private var transactionActions: some View {
        if isSelecting {
            Button("完成") { endSelection() }
                .font(.system(size: LedgerType.note)).frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("完成多选")
        } else if actionRequestID != nil {
            ProgressView().frame(width: 44, height: 44).accessibilityLabel("准备交易操作")
        } else {
            LedgerQuickEntryButton(accessibilityID: "transaction-create-local")
            Menu {
                Button("筛选交易", systemImage: "line.3.horizontal.decrease") { filterPresented = true }
                Button("多选流水", systemImage: "checkmark.circle") {
                    // The table selects in place; the list enters its selection mode.
                    if usesTable { tableEditMode = .active } else { beginSelection() }
                }
                    .accessibilityIdentifier("transaction-tag-selection")
                if session.isLocal {
                    Button("存储与同步", systemImage: "internaldrive") { storagePresented = true }
                        .accessibilityIdentifier("transaction-storage")
                }
                Button("事件", systemImage: "flag") { eventTagListPresented = true }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18)).frame(width: 44, height: 44)
                    .foregroundStyle(BalancedPalette.ink)
            }
            .accessibilityLabel("流水操作")
            .accessibilityIdentifier("transaction-actions")
        }
    }

    /// `transactionActions` in the Mac window's toolbar: 记一笔 and the
    /// actions menu, or 完成 while the list selects.
    private var transactionMacActions: [LedgerMacToolbarButton] {
        if isSelecting {
            return [LedgerMacToolbarButton(id: "transactions-done", symbol: "checkmark", label: String(localized: "完成多选"),
                                           action: { endSelection() }, title: String(localized: "完成"))]
        }
        var buttons: [LedgerMacToolbarButton] = []
        if session.isLocal, !session.isReadOnlyLedger { buttons.append(.record) }
        let filter = $filterPresented
        let storage = $storagePresented
        let events = $eventTagListPresented
        let tableEdit = $tableEditMode
        let table = usesTable
        let local = session.isLocal
        buttons.append(LedgerMacToolbarButton(
            id: "transactions-more", symbol: "ellipsis.circle", label: String(localized: "流水操作"),
            menuKey: "\(table)|\(local)",
            menu: {
                var items: [UIMenuElement] = [
                    UIAction(title: String(localized: "筛选交易"), image: UIImage(systemName: "line.3.horizontal.decrease")) { _ in
                        filter.wrappedValue = true
                    },
                    UIAction(title: String(localized: "多选流水"), image: UIImage(systemName: "checkmark.circle")) { _ in
                        // The table selects in place; the list enters its selection mode.
                        if table { tableEdit.wrappedValue = .active } else { beginSelection() }
                    },
                ]
                if local {
                    items.append(UIAction(title: String(localized: "存储与同步"), image: UIImage(systemName: "internaldrive")) { _ in
                        storage.wrappedValue = true
                    })
                }
                items.append(UIAction(title: String(localized: "事件"), image: UIImage(systemName: "flag")) { _ in
                    events.wrappedValue = true
                })
                return items
            },
            enabled: actionRequestID == nil))
        return buttons
    }

    private var presentedContent: some View {
        navigationContent
            .sheet(isPresented: $storagePresented) {
                LedgerStorageSheet().ledgerPrivacyProtectedSheet()
            }
            .sheet(item: $duplicateTarget) { transaction in
                TransactionEditorView(
                    accounts: session.ledger?.accounts ?? [],
                    commodities: session.ledger?.commodities ?? [],
                    prefillPayee: transaction.payee,
                    prefillNarration: transaction.narration,
                    prefillTags: transaction.editableEntry?.tags ?? transaction.tags ?? [],
                    prefillPostings: ManualEntryPostings.duplicate(of: transaction),
                    onSave: { entry in
                        try await session.addLocalTransaction(entry)
                        actionMessage = String(localized: "已复制并记录新流水")
                        actionMessageStyle = .confirmed
                        confirmationFeedback &+= 1
                    }
                )
                .ledgerPrivacyProtectedSheet()
            }
            .sheet(item: $editingTarget, onDismiss: revokeListAction) { transaction in
                TransactionEditorView(
                    transaction: transaction,
                    accounts: session.ledger?.accounts ?? [],
                    commodities: session.ledger?.commodities ?? [],
                    onSave: { entry in
                        if session.isLocal {
                            guard let localAction else { throw CancellationError() }
                            do { try await session.updateLocalTransaction(action: localAction, entry: entry) }
                            catch { failListAction(error); throw error }
                        } else {
                            try await session.updateTransaction(source: transaction.source, entry: entry)
                        }
                        actionMessage = String(localized: "交易修改已保存")
                        actionMessageStyle = .confirmed
                        confirmationFeedback &+= 1
                    }
                )
                .ledgerPrivacyProtectedSheet()
            }
            .sheet(item: $deletionTarget, onDismiss: revokeListAction) { transaction in
                TransactionDeleteSheet(transaction: transaction, localAction: localAction,
                    onFailed: { error in if localAction != nil { failListAction(error) } }) {
                    actionMessage = String(localized: "交易已从账本删除")
                    actionMessageStyle = .confirmed
                    confirmationFeedback &+= 1
                }
                .ledgerPrivacyProtectedSheet()
            }
            .sheet(isPresented: $filterPresented) {
                TransactionFilterSheet(
                    kind: $filters.kind,
                    account: $filters.account,
                    tags: $filters.tags,
                    accounts: availableAccounts,
                    availableTags: availableTags,
                    onDone: { filterPresented = false },
                    onOpenEventReports: { eventTagListPresented = true },
                    facetsReady: !session.isLocal || session.localTransactionSummary != nil,
                    facetsError: session.isLocal ? session.localTransactionSummaryError : nil,
                    onRetryFacets: { Task { await session.loadLocalTransactionSummary() } }
                )
                .ledgerPrivacyProtectedSheet()
            }
            .sheet(isPresented: $eventTagListPresented) {
                EventTagListSheet()
                    .ledgerPrivacyProtectedSheet()
            }
            .sheet(isPresented: $tagEditorPresented, onDismiss: revokeListAction) {
                TransactionTagEditorSheet(
                    selectedCount: localAction?.originals.count ?? selectedCount,
                    onApply: { tags in
                        try await applyTags(tags)
                    }
                )
                .ledgerPrivacyProtectedSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $batchSharePresented) {
                TransactionShareSheet(
                    transactions: selectedTransactions,
                    currency: session.ledger?.valuationCurrency ?? "CNY",
                    accountLabels: accountLabels
                )
                .environmentObject(session)
                .ledgerPrivacyProtectedSheet()
            }
            .sheet(item: $fileExport, onDismiss: cancelFileExport) { export in
                TransactionTextExportSheet(export: export)
                    .environmentObject(session)
                    .ledgerPrivacyProtectedSheet()
            }
            .sheet(item: $singleShareTarget) { tx in
                TransactionShareSheet(
                    transactions: [tx],
                    currency: session.ledger?.valuationCurrency ?? "CNY",
                    accountLabels: accountLabels
                )
                .environmentObject(session)
                .ledgerPrivacyProtectedSheet()
            }
    }

    var body: some View {
        presentedContent
            .sheet(item: $tableBatch) { request in
                TransactionTableBatchSheet(request: request) { message in
                    tableSelection.removeAll()
                    tableEditMode = .inactive
                    actionMessageStyle = .confirmed
                    actionMessage = message
                    confirmationFeedback &+= 1
                }
                .environmentObject(session)
                .ledgerPrivacyProtectedSheet()
            }
            .background {
                if usesTable {
                    TransactionTableKeyCommands(
                        enabled: tableBatch == nil && !anyListSheetPresented && session.phase == .ready
                            && !session.privacyShielded,
                        selectionCount: tableSelection.count,
                        onSelectAll: { tableSelection = Set(displayedTransactions.map(\.id)) },
                        onCopy: { performTableAction(.copy, ids: tableSelection) },
                        onDelete: { performTableAction(.delete, ids: tableSelection) },
                        onOpen: { performTableAction(.open, ids: tableSelection) },
                        onClear: { tableSelection.removeAll() }
                    )
                }
            }
            // Measured by a background view rather than on this chain: an
            // `onGeometryChange` wrapping the sheets' presenter rebuilt the
            // open tag sheet when a write began, which lost what was typed.
            .background {
                Color.clear
                    .onGeometryChange(for: Bool.self) { $0.size.width >= Self.tableMinimumWidth } action: { pageFitsTable = $0 }
            }
            .onChange(of: usesTable) { _, table in
                // Each layout has its own selection; switching drops the other's.
                if table { endSelection(); listCache.releaseRows() } else { tableSelection.removeAll(); tableEditMode = .inactive }
            }
            .onChange(of: windowRequestKey) { _, _ in
                // A new range, filter or generation replaces the rows the
                // selection named.
                tableSelection.removeAll()
            }
            .task(id: selectionReadKey) { await loadSelectionFacts(selectionReadKey) }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if isSelecting && !usesTable {
                        TransactionBatchActionBar(
                            selectedCount: selectedCount,
                            totalCount: session.isLocal ? (session.localTransactionSummary?.matchedCount ?? 0) : filteredTransactions.count,
                            allSelected: allVisibleSelected,
                            allSelectedTitle: session.isLocal ? String(localized: "取消当前") : String(localized: "清空"),
                            isCounting: session.isLocal && currentLocalSelection?.hasDecisions == true
                                && currentLocalSelection?.explicitSelectedCount == nil && localSelectionFacts == nil,
                            canToggleAll: !session.isLocal || (session.localTransactionSummary != nil
                                && (currentLocalSelection?.explicitSelectedCount != nil || localSelectionFacts != nil)),
                            onToggleAll: toggleAllVisible,
                            onAddTags: handleAddTags,
                            onShare: handleShare,
                            onExport: session.isLocal ? { prepareFileExport() } : nil,
                            isExporting: exportRequestID != nil || preparingLegacyShare
                        )
                    }
                }
            }
            .onChange(of: session.isLocal ? [] : transactions.map(\.id)) { _, ids in
                if !session.isLocal { selectedTransactionIDs.formIntersection(ids) }
            }
            .onChange(of: session.localTransactionPresentationRevision) { _, _ in
                if session.isLocal && isSelecting {
                    endSelection()
                    actionMessageStyle = .failure
                    actionMessage = String(localized: "账本已更新，多选已清空，请重新选择。")
                }
            }
            .onChange(of: session.selectedRange) { _, _ in
                if session.isLocal && isSelecting {
                    endSelection()
                    actionMessageStyle = .failure
                    actionMessage = String(localized: "时间范围已更改，多选已清空，请重新选择。")
                }
            }
            .onChange(of: selectionReadKey) { _, _ in localSelectionFacts = nil }
            .onChange(of: session.pendingTransactionFilter) { _, newFilter in
                if let newFilter {
                    filters = newFilter
                    session.pendingTransactionFilter = nil
                }
            }
            .onAppear {
                if let pending = session.pendingTransactionFilter {
                    filters = pending
                    session.pendingTransactionFilter = nil
                }
            }
        .onChange(of: windowRequestKey) { _, _ in
            cancelFileExport()
            if preparingTags { revokeListAction() }
        }
        .onChange(of: selectedTransactionIDs) { _, _ in
            cancelFileExport()
            if preparingTags { revokeListAction() }
        }
        .onChange(of: localSelection) { _, _ in
            cancelFileExport()
            if preparingTags { revokeListAction() }
        }
        .onChange(of: isSelecting) { _, selected in
            if !selected { cancelFileExport() }
            if !selected && preparingTags { revokeListAction() }
        }
        .onDisappear {
            if editingTarget == nil && deletionTarget == nil && !tagEditorPresented { revokeListAction() }
            if fileExport == nil { cancelFileExport() }
        }
        .onChange(of: session.privacyShielded) { _, hidden in
            if hidden {
                clearListActionPresentation(); clearTablePresentation()
                if session.isLocal { endSelection() }
            }
        }
        .onChange(of: session.phase) { _, phase in
            if phase != .ready {
                clearListActionPresentation(); clearTablePresentation()
                if session.isLocal { endSelection() }
            }
        }
        .sensoryFeedback(.success, trigger: confirmationFeedback)
        .sensoryFeedback(.selection, trigger: selectionFeedback)
    }

    private func selectableRow(for transaction: LedgerTransaction,
                               accountLabels: [String: String]) -> some View {
        let isSelected = session.isLocal
            ? (currentLocalSelection?.contains(transaction) ?? false)
            : selectedTransactionIDs.contains(transaction.id)
        return Button {
            toggleSelection(transaction)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(BalancedPalette.ink)
                    .accessibilityIdentifier("transaction-card-selection-\(transaction.source.line)")
                BalancedLedgerTransactionRow(transaction: transaction, accountLabels: accountLabels,
                    accountCurrency: session.ledger?.valuationCurrency ?? "CNY", amountsVisible: session.amountsVisible)
            }
        }
        .buttonStyle(.plain)
        .listRowBackground(isSelected ? BalancedPalette.sunken : BalancedPalette.page)
        .accessibilityIdentifier("transaction-select-row-\(transaction.source.line)")
        .accessibilityValue(isSelected ? "已选择" : "未选择")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func transactionRow(for transaction: LedgerTransaction,
                                accountLabels: [String: String]) -> some View {
        NavigationLink {
            TransactionDetailView(transaction: transaction)
        } label: {
            let phase = session.transactionMutationPhase(for: transaction)
            VStack(alignment: .leading, spacing: 0) {
                BalancedLedgerTransactionRow(transaction: transaction, accountLabels: accountLabels,
                    accountCurrency: session.ledger?.valuationCurrency ?? "CNY", amountsVisible: session.amountsVisible)
                if let phase {
                    TransactionMutationBadge(phase: phase)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .ledgerAnimation(LedgerMotion.value, value: phase)
        }
        .buttonStyle(.plain)
        .navigationLinkIndicatorVisibility(.hidden)
        .accessibilityIdentifier("transaction-row-\(transaction.source.line)")
        .listRowBackground(BalancedPalette.page)
        .ledgerTransactionActions(transaction)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                LedgerFeedback.light()
                singleShareTarget = transaction
            } label: {
                Label("分享", systemImage: "square.and.arrow.up")
            }
            .tint(BalancedPalette.fill)

            if session.isLocal {
                Button {
                    LedgerFeedback.light()
                    duplicateTarget = transaction
                } label: {
                    Label("再记一笔", systemImage: "plus.square.on.square")
                }
                .tint(BalancedPalette.fill)
                .disabled(session.isReadOnlyLedger)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                if session.isLocal { prepareListAction([transaction], kind: .delete) }
                else { deletionTarget = transaction }
            } label: {
                Label("删除", systemImage: "trash")
            }
            .disabled(transaction.source.hash?.isEmpty != false
                || session.blocksWrites(to: transaction))

            if session.isLocal {
                Button {
                    LedgerFeedback.light()
                    prepareListAction([transaction], kind: .edit)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
                .tint(.orange)
                .disabled(transaction.source.hash?.isEmpty != false
                    || session.blocksWrites(to: transaction))
            }

            Button {
                beginSelection(with: transaction)
            } label: {
                Label("多选", systemImage: "checklist")
            }
            .tint(BalancedPalette.fill)
        }
    }

    private func loadWindow(reuseCurrent: Bool = false) async {
        guard session.isLocal, session.phase == .ready, !session.privacyShielded else { return }
        if reuseCurrent {
            await session.ensureLocalTransactionWindow(filter: filters, limits: Self.localWindowLimits)
        } else {
            await session.loadLocalTransactionWindow(filter: filters, limits: Self.localWindowLimits)
        }
        guard !Task.isCancelled else { return }
        await session.loadLocalTransactionSummary()
        guard !Task.isCancelled else { return }
        readAhead()
    }

    private func revokeListAction() {
        preparingTags = false
        actionRequestID = nil
        actionTask?.cancel()
        actionTask = nil
        if let localAction { session.cancelLocalTransactionAction(localAction) }
        localAction = nil
    }

    private func clearListActionPresentation() {
        editingTarget = nil
        deletionTarget = nil
        tagEditorPresented = false
        revokeListAction()
    }

    private func failListAction(_ error: Error) {
        clearListActionPresentation()
        actionMessageStyle = .failure
        actionMessage = error.localizedDescription + String(localized: " 请重新打开交易操作，核对最新内容后再试。")
    }

    private func prepareListAction(_ rows: [LedgerTransaction], kind: LedgerSession.LocalTransactionActionKind) {
        guard actionRequestID == nil, !rows.isEmpty else { return }
        revokeListAction()
        let id = UUID()
        let selection = selectedTransactionIDs
        preparingTags = kind == .addTags
        actionRequestID = id
        actionTask = Task { @MainActor in
            do {
                let prepared = try await session.prepareLocalTransactionAction(sources: rows.map(\.source), kind: kind)
                guard !Task.isCancelled, actionRequestID == id,
                      kind != .addTags || TransactionTagSelectionRules.canPresentPreparedBatch(
                        captured: selection, current: selectedTransactionIDs, isSelecting: isSelecting) else {
                    session.cancelLocalTransactionAction(prepared)
                    return
                }
                if kind == .edit, prepared.originals[0].editableEntry == nil {
                    session.cancelLocalTransactionAction(prepared)
                    throw LedgerTransactionMutationError.sourceUnavailable
                }
                localAction = prepared
                switch kind {
                case .edit: editingTarget = prepared.originals[0]
                case .delete: deletionTarget = prepared.originals[0]
                case .addTags: tagEditorPresented = true
                }
            } catch {
                if !Task.isCancelled, actionRequestID == id {
                    actionMessageStyle = .failure
                    actionMessage = error.localizedDescription
                }
            }
            if actionRequestID == id { preparingTags = false; actionRequestID = nil; actionTask = nil }
        }
    }

    private func isTagEligible(_ transaction: LedgerTransaction) -> Bool {
        transaction.source.hash?.isEmpty == false
            && !session.blocksWrites(to: transaction)
    }

    private func prepareLocalSelectedTags() {
        guard actionRequestID == nil, isSelecting, selectedCount > 0,
              let selection = currentLocalSelection else { return }
        revokeListAction()
        let id = UUID(), key = windowRequestKey
        preparingTags = true
        actionRequestID = id
        actionTask = Task { @MainActor in
            defer {
                if actionRequestID == id { preparingTags = false; actionRequestID = nil; actionTask = nil }
            }
            @MainActor func stillCurrent() -> Bool {
                !Task.isCancelled && actionRequestID == id && windowRequestKey == key
                    && isSelecting && currentLocalSelection == selection
            }
            do {
                let facts = try await session.localTransactionSelectionFacts(filter: key.filter, selection: selection)
                guard stillCurrent() else { return }
                let sources = try facts.sourcesForTagPreparation()
                let prepared = try await session.prepareLocalTransactionAction(sources: sources, kind: .addTags)
                guard stillCurrent() else {
                    session.cancelLocalTransactionAction(prepared)
                    return
                }
                localAction = prepared
                tagEditorPresented = true
            } catch {
                if stillCurrent() {
                    actionMessageStyle = .failure
                    actionMessage = error.localizedDescription
                }
            }
        }
    }

    private func handleAddTags() {
        if session.isLocal { prepareLocalSelectedTags(); return }
        let eligible = selectedTransactions.filter(isTagEligible)
        if eligible.isEmpty {
            actionMessageStyle = .failure
            actionMessage = String(localized: "所选交易缺少并发校验信息，暂无法添加标签。")
            return
        }
        if eligible.count > TransactionTagSelectionRules.maximumCount {
            actionMessageStyle = .failure
            actionMessage = String(localized: "一次最多为 \(TransactionTagSelectionRules.maximumCount) 笔交易添加标签。")
            return
        }
        tagEditorPresented = true
    }

    private func cancelFileExport() {
        exportRequestID = nil
        exportTask?.cancel()
        exportTask = nil
        if let fileExportOwner { session.discardLocalTransactionShare(fileExportOwner) }
        fileExportOwner = nil
        fileExport = nil
    }

    private func prepareFileExport() {
        guard session.isLocal, isSelecting, selectedCount > 0, exportRequestID == nil,
              let selection = currentLocalSelection else { return }
        cancelFileExport()
        let id = UUID(), key = windowRequestKey
        exportRequestID = id
        exportTask = Task { @MainActor in
            do {
                let export = try await session.prepareLocalTransactionShare(filter: key.filter, selection: selection)
                guard !Task.isCancelled, exportRequestID == id, windowRequestKey == key,
                      isSelecting, currentLocalSelection == selection else {
                    session.discardLocalTransactionShare(export)
                    return
                }
                fileExportOwner = export
                fileExport = export
            } catch {
                if !Task.isCancelled, exportRequestID == id {
                    actionMessageStyle = .failure
                    actionMessage = error.localizedDescription
                }
            }
            if exportRequestID == id { exportRequestID = nil; exportTask = nil }
        }
    }

    private func handleShare() {
        guard selectedCount > 0 else { return }
        LedgerFeedback.light()
        if session.isLocal {
            guard let selection = currentLocalSelection, !preparingLegacyShare else { return }
            preparingLegacyShare = true
            let key = windowRequestKey
            Task { @MainActor in
                defer { preparingLegacyShare = false }
                do {
                    try await session.loadGlobalTransactions()
                    guard isSelecting, currentLocalSelection == selection, windowRequestKey == key else { return }
                    batchSharePresented = true
                } catch {
                    guard isSelecting, currentLocalSelection == selection, windowRequestKey == key else { return }
                    actionMessageStyle = .failure
                    actionMessage = error.localizedDescription
                }
            }
            return
        }
        batchSharePresented = true
    }

    private func applyTags(_ tags: [String]) async throws {
        let appliedCount: Int
        if session.isLocal {
            guard let localAction else { throw CancellationError() }
            appliedCount = localAction.originals.count
            do { try await session.addLocalTransactionTags(action: localAction, tags: tags) }
            catch { failListAction(error); throw error }
        } else {
            let selected = transactions.filter { selectedTransactionIDs.contains($0.id) && isTagEligible($0) }
            guard !selected.isEmpty else { throw LedgerTagValidationError.empty }
            appliedCount = selected.count
            try await session.addTransactionTags(sources: selected.map(\.source), tags: tags)
        }
        endSelection()
        confirmationFeedback &+= 1
        actionMessageStyle = .confirmed
        actionMessage = String(localized: "已验证，并为 \(appliedCount) 条交易添加标签。")
    }
}

private struct TransactionFilterChips: View {
    @Binding var filters: LedgerTransactionFilter

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LedgerSpacing.sm) {
                if filters.kind != .all {
                    filterChip(title: filters.kind.title) {
                        filters.kind = .all
                    }
                }
                if let account = filters.account {
                    filterChip(title: account.split(separator: ":").last.map(String.init) ?? account) {
                        filters.account = nil
                    }
                }
                ForEach(filters.tags.sorted(), id: \.self) { tag in
                    filterChip(title: "#\(tag)") {
                        filters.tags.remove(tag)
                    }
                }
                Button("清除筛选") {
                    filters.kind = .all
                    filters.account = nil
                    filters.tags.removeAll()
                }
                .balancedFont(size: LedgerType.note, weight: .medium)
                .foregroundStyle(BalancedPalette.ink)
                .frame(minHeight: 32)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, LedgerSpacing.lg)
        }
    }

    /// `.mark` — an underline, no filled pill.
    private func filterChip(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .balancedFont(size: LedgerType.note)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(BalancedPalette.secondary)
            .padding(.bottom, 6)
            .frame(minHeight: 32, alignment: .bottom)
            .overlay(alignment: .bottom) { BalancedPalette.ink.frame(height: 2) }
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel("移除筛选：\(title)")
    }
}

private struct TransactionFilterSheet: View {
    @Binding var kind: TransactionKindFilter
    @Binding var account: String?
    @Binding var tags: Set<String>
    let accounts: [String]
    let availableTags: [String]
    let onDone: () -> Void
    var onOpenEventReports: (() -> Void)? = nil
    var facetsReady = true
    var facetsError: String? = nil
    var onRetryFacets: (() -> Void)? = nil

    private var pickerAccounts: [String] {
        Array(Set(accounts).union(account.map { [$0] } ?? [])).sorted()
    }

    @State private var tagQuery = ""

    private var displayedTags: [String] {
        let allTags = Array(Set(availableTags).union(tags))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let query = tagQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !query.isEmpty else { return allTags }
        return allTags.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !facetsReady, let facetsError {
                    Section {
                        StatusBanner(message: facetsError, onDismiss: {})
                        Button("重新读取筛选项") { onRetryFacets?() }
                    }
                }
                Section {
                    Picker("交易类型", selection: $kind) {
                        ForEach(TransactionKindFilter.allCases) { filter in
                            Text(filter.title).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                } header: { TerminalSectionLabel(text: String(localized: "交易类型")).listRowBackground(BalancedPalette.page) }

                Section {
                    Picker("账户", selection: $account) {
                        Text("全部账户").tag(Optional<String>.none)
                        ForEach(pickerAccounts, id: \.self) { value in
                            Text(value).tag(Optional(value))
                        }
                    }
                } header: { TerminalSectionLabel(text: String(localized: "账户")).listRowBackground(BalancedPalette.page) }

                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(BalancedPalette.meta)
                        TextField("搜索标签", text: $tagQuery)
                            .balancedFont(size: LedgerType.body)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    if !facetsReady, facetsError == nil, availableTags.isEmpty, tags.isEmpty {
                        // Where the tags appear, so the pickers above stay put.
                        LedgerLoadingView(title: String(localized: "正在读取完整范围筛选项"))
                    } else if !facetsReady && availableTags.isEmpty && tags.isEmpty {
                        Text("完整标签列表尚未读取").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    } else if availableTags.isEmpty, tags.isEmpty {
                        Text("当前范围没有标签")
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    } else if displayedTags.isEmpty {
                        Text("没有匹配标签")
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    } else {
                        ForEach(displayedTags, id: \.self) { tag in
                            Button {
                                if tags.contains(tag) {
                                    tags.remove(tag)
                                } else {
                                    tags.insert(tag)
                                }
                            } label: {
                                HStack {
                                    Text("#\(tag)").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                                    Spacer()
                                    if tags.contains(tag) {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(BalancedPalette.ink)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("transaction-tag-filter-\(tag)")
                            .accessibilityValue(tags.contains(tag) ? "已选择" : "未选择")
                        }
                    }
                } header: {
                    HStack {
                        Text("标签").balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.meta)
                        if !tags.isEmpty {
                            Text("已选 \(tags.count)").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    .listRowBackground(BalancedPalette.page)
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("选择多个标签时，显示包含其中任一标签的交易。")
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        if let onOpenEventReports {
                            Button {
                                onDone()
                                onOpenEventReports()
                            } label: {
                                Text("查看全部事件")
                                    .balancedFont(size: LedgerType.note, weight: .medium)
                                    .foregroundStyle(BalancedPalette.ink)
                                    .padding(.bottom, 1)
                                    .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
                            }
                            .padding(.top, 2)
                        }
                    }
                    .listRowBackground(BalancedPalette.page)
                }

                if kind != .all || account != nil || !tags.isEmpty {
                    Section {
                        Button("重置筛选") {
                            kind = .all
                            account = nil
                            tags.removeAll()
                        }
                        .buttonStyle(.balanced(.risk))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .navigationTitle("筛选交易")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: onDone)
                        .fontWeight(.semibold)
                }
            }
        }
        .tint(BalancedPalette.fill)
    }
}

struct TransactionContextLine: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let transaction: LedgerTransaction
    let accountLabels: [String: String]

    var body: some View {
        let category = TransactionCategoryPresentation(transaction: transaction, accountLabels: accountLabels).label
        let note = transaction.payee.isEmpty ? "" : transaction.narration
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 4))
        layout {
            Text(category)
                .ledgerScaledFont(size: LedgerType.note, weight: .medium)
                .foregroundStyle(BalancedPalette.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .layoutPriority(1)
                .accessibilityIdentifier("transaction-category-\(transaction.source.line)")
            if !note.isEmpty {
                Text("· \(note)")
                    .ledgerScaledFont(size: LedgerType.note)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let tags = transaction.tags, !tags.isEmpty {
                Image(systemName: "tag")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel(tags.map { "#\($0)" }.joined(separator: " "))
            }
        }
    }
}

struct TransactionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let transaction: LedgerTransaction
    let accountLabels: [String: String]
    let selectionState: Bool?
    let mutationPhase: LedgerTransactionMutationPhase?

    init(
        transaction: LedgerTransaction,
        accountLabels: [String: String] = [:],
        selectionState: Bool? = nil,
        mutationPhase: LedgerTransactionMutationPhase? = nil
    ) {
        self.transaction = transaction
        self.accountLabels = accountLabels
        self.selectionState = selectionState
        self.mutationPhase = mutationPhase
    }

    private var presentation: TransactionPresentation {
        TransactionPresentation(transaction: transaction)
    }

    private var headingLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
    }

    private var categoryVisual: TransactionVisualCategory {
        TransactionVisualCategory.resolve(
            transaction: transaction,
            presentation: presentation,
            accountLabels: accountLabels
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous)
                    .fill(categoryVisual.color.opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: categoryVisual.iconName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(categoryVisual.color)
            }

            VStack(alignment: .leading, spacing: 4) {
                headingLayout {
                    Text(presentation.title)
                        .ledgerScaledFont(size: LedgerType.body, weight: .medium)
                        .foregroundStyle(BalancedPalette.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    AmountLabel(
                        minorUnits: presentation.minorUnits,
                        currency: presentation.currency,
                        prefix: amountPrefix(presentation.kind),
                        font: .system(size: LedgerType.body, weight: .semibold).monospacedDigit(),
                        color: amountColor(presentation.kind)
                    )
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityIdentifier("transaction-card-amount-\(transaction.source.line)")

                    if let selectionState {
                        Image(systemName: selectionState ? "checkmark.circle.fill" : "circle")
                            .font(.system(.title2, design: .default, weight: .semibold))
                            .foregroundStyle(selectionState ? BalancedPalette.ink : BalancedPalette.secondary)
                            .frame(width: 28, height: 28)
                            .accessibilityIdentifier("transaction-card-selection-\(transaction.source.line)")
                    }
                }

                TransactionContextLine(transaction: transaction, accountLabels: accountLabels)

                if let mutationPhase {
                    TransactionMutationBadge(phase: mutationPhase)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, LedgerLayout.rowVerticalInset)
        .contentShape(Rectangle())
    }
}

private struct TransactionMutationBadge: View {
    let phase: LedgerTransactionMutationPhase

    private var presentation: (title: String, image: String, color: Color) {
        switch phase {
        case .pending: (String(localized: "正在验证并保存"), "clock.arrow.circlepath", BalancedPalette.ink)
        case .confirmed: (String(localized: "已保存 · 正在更新"), "checkmark.circle", BalancedPalette.income)
        case .failed: (String(localized: "未保存 · 已恢复"), "arrow.uturn.backward.circle", BalancedPalette.expense)
        }
    }

    var body: some View {
        Label(presentation.title, systemImage: presentation.image)
            .font(.system(.caption2, design: .default, weight: .semibold))
            .foregroundStyle(presentation.color)
            .contentTransition(.opacity)
            .accessibilityIdentifier("transaction-mutation-state")
    }
}

private struct TransactionBatchActionBar: View {
    let selectedCount: Int
    let totalCount: Int
    let allSelected: Bool
    var allSelectedTitle = String(localized: "清空")
    var isCounting = false
    var canToggleAll = true
    let onToggleAll: () -> Void
    let onAddTags: () -> Void
    let onShare: () -> Void
    var onExport: (() -> Void)? = nil
    var isExporting = false

    var body: some View {
        HStack(spacing: LedgerSpacing.sm) {
            Button(allSelected ? allSelectedTitle : String(localized: "全选")) { onToggleAll() }
                .font(.system(.footnote, design: .default, weight: .semibold))
                .foregroundStyle(BalancedPalette.ink)
                .frame(minWidth: 44, minHeight: 40)
                .disabled(!canToggleAll || totalCount == 0)

            VStack(alignment: .leading, spacing: 2) {
                Text(isCounting ? "正在统计已选" : "已选 \(selectedCount) 笔")
                    .font(.system(.footnote, design: .default, weight: .semibold).monospacedDigit())
                    .foregroundStyle(BalancedPalette.ink)
                Text("当前可选 \(totalCount) 笔")
                    .font(.system(.caption2, design: .default).monospacedDigit())
                    .foregroundStyle(BalancedPalette.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onAddTags) {
                HStack(spacing: 3) {
                    Image(systemName: "tag")
                        .font(.system(size: 11, weight: .semibold))
                    Text("标签")
                }
            }
            .font(.system(.footnote, design: .default, weight: .semibold))
            .foregroundStyle(selectedCount > 0 ? BalancedPalette.ink : BalancedPalette.secondary)
            .padding(.horizontal, 10)
            .frame(minHeight: 38)
            .background(BalancedPalette.ink.opacity(selectedCount > 0 ? 0.12 : 0.06))
            .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.md, style: .continuous))
            .disabled(selectedCount == 0)
            .accessibilityLabel("添加标签")
            .accessibilityIdentifier("transaction-bulk-tag-trigger")

            Menu {
                Button("合并分享（长图与文字）", action: onShare)
                if let onExport { Button("导出完整文字文件", action: onExport).disabled(isExporting) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                    if isExporting { ProgressView().tint(.white) } else { Text("分享") }
                }
            } primaryAction: { onShare() }
            .font(.system(.footnote, design: .default, weight: .semibold))
            .foregroundStyle(BalancedPalette.onFill)
            .padding(.horizontal, 12)
            .frame(minHeight: 38)
            .background(selectedCount > 0 ? BalancedPalette.fill : BalancedPalette.secondary.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.md, style: .continuous))
            .disabled(selectedCount == 0)
            .accessibilityLabel("合并分享")
            .accessibilityIdentifier("transaction-batch-share")
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .buttonStyle(PressScaleButtonStyle())
        .padding(.horizontal, LedgerSpacing.lg)
        .padding(.vertical, LedgerSpacing.sm)
        .ledgerFloatingActionSurface()
    }
}

/// d20 look: a `.note`, the batch it applies to, then the tags as `.row`s
/// carrying a `.tag`-style mark. Restyle only — the sheet still takes a
/// free-text tag list from the field below, exactly as before; the frame's
/// per-tag counts would need a data source this sheet does not have.
private struct TransactionTagEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let selectedCount: Int
    let onApply: ([String]) async throws -> Void

    @State private var input = ""
    @State private var errorMessage: String?
    @State private var applying = false
    @State private var failureFeedback = 0

    /// The tags typed so far, so the field's contents read as rows while typing.
    private var typedTags: [String] {
        (try? LedgerTagRules.parse(input)) ?? []
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("使用空格或逗号分隔多个标签。选中的标签会加到这批流水上，用来做跨月的事件报表。")
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.meta)
                        .padding(.top, 2)
                        .padding(.bottom, 14)

                    HStack {
                        Text("将添加到")
                            .balancedFont(size: LedgerType.note)
                            .foregroundStyle(BalancedPalette.secondary)
                        Spacer()
                        Text("\(selectedCount) 条流水")
                            .balancedFont(size: LedgerType.body, weight: .text)
                            .monospacedDigit()
                            .foregroundStyle(BalancedPalette.ink)
                    }
                    .frame(minHeight: 44)
                    .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }

                    if !typedTags.isEmpty {
                        BalancedSectionLabel(text: String(localized: "将应用"))
                        ForEach(typedTags, id: \.self) { tag in
                            HStack {
                                Text("#" + tag)
                                    .balancedFont(size: LedgerType.body, weight: .text)
                                    .foregroundStyle(BalancedPalette.ink)
                                Spacer()
                                Image(systemName: "checkmark")
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundStyle(BalancedPalette.ink)
                            }
                            .frame(minHeight: 44)
                            .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
                        }
                    }

                    BalancedSectionLabel(text: String(localized: "新建标签"))
                    TextField("#", text: $input)
                        .balancedMono(size: LedgerType.body)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        // Tags are letters, digits, - and _ only; a pinyin
                        // keyboard would only compose text they cannot hold.
                        .keyboardType(.asciiCapable)
                        .submitLabel(.done)
                        .onSubmit {
                            guard !applying, !typedTags.isEmpty else { return }
                            Task { await apply() }
                        }
                        .foregroundStyle(BalancedPalette.ink)
                        .padding(.vertical, 10)
                        .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
                        .accessibilityIdentifier("transaction-bulk-tag-input")

                    if let errorMessage {
                        Text(errorMessage)
                            .balancedFont(size: LedgerType.note)
                            .foregroundStyle(BalancedPalette.expense)
                            .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            // Pinned under the content and above the keyboard: inside the
            // scroll view the keyboard covered 应用, and a tap there typed a
            // letter into the tag instead.
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button("取消") { dismiss() }
                        .buttonStyle(.balanced(.quiet))
                        .disabled(applying)
                    Button(applying ? "正在验证标签" : "应用 \(typedTags.count) 个标签") {
                        Task { await apply() }
                    }
                    .buttonStyle(.balanced(.primary, disabled: applying || typedTags.isEmpty))
                    .disabled(applying || typedTags.isEmpty)
                    .accessibilityIdentifier("transaction-bulk-tag-apply")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(BalancedPalette.page)
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .navigationTitle(selectedCount == 1 ? "添加标签" : "批量添加标签")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled(applying)
        .sensoryFeedback(.error, trigger: failureFeedback)
    }

    private func apply() async {
        guard !applying else { return }
        do {
            let tags = try LedgerTagRules.parse(input)
            applying = true
            try await onApply(tags)
            dismiss()
        } catch {
            errorMessage = String(localized: "添加失败，已恢复原有显示。请检查后重试：\(error.localizedDescription)")
            failureFeedback &+= 1
        }
        applying = false
    }
}

struct TransactionMoneyFlowLeg: Identifiable, Sendable {
    let id: String
    let account: String
    let label: String
    let iconName: String
    let iconColor: Color
    let amount: Int
    let currency: String
}

struct TransactionMoneyFlow: Sendable {
    let fromLegs: [TransactionMoneyFlowLeg]
    let toLegs: [TransactionMoneyFlowLeg]

    static func build(
        transaction: LedgerTransaction,
        accountLabels: [String: String],
        defaultCurrency: String
    ) -> TransactionMoneyFlow {
        var outflows: [TransactionMoneyFlowLeg] = []
        var inflows: [TransactionMoneyFlowLeg] = []
        for (index, posting) in transaction.postings.enumerated() where posting.amount != 0 {
            let alias = accountLabels[posting.account].flatMap { $0 == posting.account ? nil : $0 }
            let label = alias ?? posting.account.split(separator: ":").last.map(String.init) ?? posting.account
            let visual = TransactionVisualCategory.resolve(account: posting.account, label: label)
            let leg = TransactionMoneyFlowLeg(
                id: "\(posting.account)-\(index)", account: posting.account, label: label,
                iconName: visual.iconName, iconColor: visual.color,
                amount: posting.amount, currency: posting.currency ?? defaultCurrency)
            if posting.amount < 0 { outflows.append(leg) }
            else { inflows.append(leg) }
        }
        return TransactionMoneyFlow(fromLegs: outflows, toLegs: inflows)
    }
}

/// Stable columns for both simple and split transactions. Each leg keeps its
/// own currency; unrelated currencies must never be added into a flow total.
struct TransactionMoneyFlowView: View {
    let flow: TransactionMoneyFlow
    var compact: Bool = false
    var isShareReceipt: Bool = false
    @State private var selectedLeg: TransactionMoneyFlowLeg?

    var body: some View {
        if !flow.fromLegs.isEmpty || !flow.toLegs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("资金流向").balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.meta)
                HStack(alignment: .top, spacing: 12) {
                    column(String(localized: "来源"), legs: flow.fromLegs)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(BalancedPalette.edge)
                        .padding(.top, 38)
                        .accessibilityHidden(true)
                    column(String(localized: "去向"), legs: flow.toLegs)
                }
            }
            .accessibilityIdentifier("transaction-money-flow")
            .sheet(item: $selectedLeg) { leg in
                NavigationStack {
                    List {
                        Section {
                            Text(leg.label).balancedFont(size: LedgerType.body)
                            Text(leg.account).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).textSelection(.enabled)
                        } header: { TerminalSectionLabel(text: String(localized: "账户")) }
                        Section {
                            AmountLabel(minorUnits: leg.amount, currency: leg.currency,
                                font: BalancedWeight.text.font(size: LedgerType.body))
                                .monospacedDigit()
                        } header: { TerminalSectionLabel(text: String(localized: "本笔金额")) }
                    }
                    .navigationTitle("资金分录")
                    .terminalNativeChrome()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { selectedLeg = nil }
                    } }
                }
                .presentationDetents([.medium, .large])
                .ledgerPrivacyProtectedSheet()
            }
        }
    }

    private func column(_ title: String, legs: [TransactionMoneyFlowLeg]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            ForEach(legs) { leg in
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: outlineGlyph(leg.iconName))
                        .font(.system(size: 15, weight: .regular))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(BalancedPalette.ink)
                        .frame(width: 28, height: 28)
                        .overlay {
                            Circle().stroke(BalancedPalette.edge, lineWidth: 1)
                        }
                    Text(leg.label)
                        .balancedFont(size: LedgerType.body, weight: .medium)
                        .foregroundStyle(BalancedPalette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(leg.account)
                        .balancedMono(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.meta)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Group {
                        if isShareReceipt {
                            // ImageRenderer has no LedgerSession environment. Explicit exports
                            // use the same standalone amount presentation as the receipt header.
                            ShareAmountText(minorUnits: leg.amount, currency: leg.currency,
                                font: BalancedWeight.medium.font(size: LedgerType.body))
                        } else {
                            AmountLabel(minorUnits: leg.amount, currency: leg.currency,
                                font: BalancedWeight.medium.font(size: LedgerType.body),
                                color: BalancedPalette.ink)
                        }
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .contentShape(Rectangle())
                .onTapGesture { if !compact { selectedLeg = leg } }
                .accessibilityAddTraits(compact ? [] : .isButton)
                .accessibilityHint(compact ? "" : "查看账户全称与金额")
            }
            if legs.isEmpty {
                Text("无对应分录").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

struct TransactionDetailView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    @State private var transaction: LedgerTransaction
    @State private var editorPresented = false
    @State private var deletionPresented = false
    @State private var duplicatePresented = false
    @State private var savedMessage: String?
    @State private var confirmationFeedback = 0
    @State private var confirmedEntry: LedgerTransactionEntry?
    @State private var confirmedSourceFile: String?
    @State private var sourceUnavailable = false
    @State private var sharePresented = false
    @State private var selectedEventTag: String?
    @State private var detailTask: Task<Void, Never>?
    @State private var detailRequestID: UUID?
    @State private var localAction: LedgerSession.LocalTransactionAction?
    @State private var detailError: String?
    @State private var localEditCompleted = false
    /// nil until they are read, or when this ledger has no 附件.
    @State private var documents: [LedgerDocument]?
    @State private var asksPilot = false
    private let snapshotOnly: Bool

    init(transaction: LedgerTransaction, snapshotOnly: Bool = false) {
        _transaction = State(initialValue: transaction)
        self.snapshotOnly = snapshotOnly
    }

    private var presentation: TransactionPresentation {
        TransactionPresentation(transaction: transaction)
    }

    private var categoryVisual: TransactionVisualCategory {
        TransactionVisualCategory.resolve(
            transaction: transaction,
            presentation: presentation,
            accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let savedMessage {
                    StatusBanner(message: savedMessage, style: .confirmed) { self.savedMessage = nil }
                        .padding(.bottom, 12)
                }

                if transaction.isPendingReview {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(BalancedPalette.expense)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("待核对交易").balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.expense)
                            Text(transaction.pendingReasons.map(\.label).joined(separator: " · "))
                                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                        Spacer()
                    }
                    .padding(.bottom, 16)
                }

                // Hero: kind + date, amount, title, money flow, info rows — one `.band`.
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(categoryVisual.categoryLabel).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                            Text(transaction.date).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                        Spacer()
                        BalancedTag(text: kindBadgeText(presentation), kind: {
                            switch presentation.kind {
                            case .expense: .pending
                            case .income: .ok
                            case .transfer: .neutral
                            }
                        }())
                    }
                    .padding(.bottom, 16)

                    VStack(spacing: 4) {
                        AmountLabel(
                            minorUnits: presentation.minorUnits,
                            currency: presentation.currency,
                            prefix: amountPrefix(presentation.kind),
                            font: BalancedWeight.medium.font(size: LedgerType.hero),
                            color: amountColor(presentation.kind)
                        )
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                        Text(presentation.title)
                            .balancedFont(size: LedgerType.body, weight: .medium)
                            .foregroundStyle(BalancedPalette.ink)
                            .multilineTextAlignment(.center)

                        if !presentation.subtitle.isEmpty {
                            Text(presentation.subtitle)
                                .balancedFont(size: LedgerType.note)
                                .foregroundStyle(BalancedPalette.meta)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.bottom, 10)

                    BalancedPalette.rule.frame(height: 0.5).padding(.bottom, 14)

                    // Money Flow
                    let moneyFlow = TransactionMoneyFlow.build(
                        transaction: transaction,
                        accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? []),
                        defaultCurrency: session.ledger?.valuationCurrency ?? "CNY"
                    )
                    TransactionMoneyFlowView(flow: moneyFlow)
                        .padding(.bottom, 14)

                    BalancedPalette.rule.frame(height: 0.5).padding(.bottom, 10)

                    // Info Rows
                    VStack(spacing: 10) {
                        receiptInfoRow(title: String(localized: "交易时间"), value: TransactionDateHeaderFormatter.format(transaction.date))

                        if let tags = transaction.tags, !tags.isEmpty {
                            HStack(alignment: .center) {
                                Text("交易标签").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                                Spacer()
                                HStack(spacing: 10) {
                                    ForEach(tags, id: \.self) { tag in
                                        Button {
                                            selectedEventTag = tag
                                        } label: {
                                            Text("#\(tag)")
                                                .balancedFont(size: LedgerType.note)
                                                .foregroundStyle(BalancedPalette.ink)
                                                .padding(.bottom, 1)
                                                .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
                                        }
                                        .buttonStyle(PressScaleButtonStyle(pressedScale: 0.96))
                                    }
                                }
                            }
                        }
                    }
                }
                .balancedBand(lead: true)
                .padding(.bottom, 18)

                if let documents, !documents.isEmpty || documentDraft != nil {
                    LedgerDocumentStrip(documents: documents, draft: documentDraft) {
                        Task { await followAddedDocument() }
                    }
                    .padding(.bottom, 18)
                }

                // Double Entry Breakdown
                BalancedSectionLabel(text: String(localized: "复式分录"), aside: nil)
                HStack {
                    Spacer()
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                        Text("借贷平衡").balancedFont(size: LedgerType.note)
                    }
                    .foregroundStyle(BalancedPalette.income)
                }
                .padding(.bottom, 4)
                VStack(spacing: 0) {
                    ForEach(Array(transaction.postings.enumerated()), id: \.offset) { index, posting in
                        NavigationLink {
                            AccountDetailView(account: posting.account, currency: posting.currency ?? presentation.currency)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(accountLabel(posting.account))
                                        .balancedFont(size: LedgerType.body, weight: .text)
                                        .foregroundStyle(BalancedPalette.ink)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(posting.account).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(1)
                                }
                                Spacer()
                                AmountLabel(
                                    minorUnits: abs(posting.amount),
                                    currency: posting.currency ?? presentation.currency,
                                    prefix: posting.amount < 0 ? "−" : "",
                                    font: BalancedWeight.text.font(size: LedgerType.body),
                                    color: BalancedPalette.ink
                                )
                                .monospacedDigit()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(BalancedPalette.edge)
                            }
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
                    }
                }
                .padding(.bottom, 18)

                // Ledger File Source
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(transaction.source.file):\(transaction.source.line)")
                            .balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                            .textSelection(.enabled)
                        if let h = transaction.source.hash, !h.isEmpty {
                            Text("哈希指纹 \(h.prefix(12))").balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                        #if targetEnvironment(macCatalyst)
                        if session.localDiskFolderConfiguration != nil,
                           let url = session.localDiskFileURL(for: transaction.source.file) {
                            HStack(spacing: 8) {
                                Button("用编辑器打开") {
                                    Task { await LedgerDiskFolderActions.openInEditor(url, line: transaction.source.line) }
                                }
                                Button("在 Finder 中显示") { LedgerDiskFolderActions.revealInFinder(url) }
                            }
                            .buttonStyle(.balanced(.quiet))
                            .padding(.top, 4)
                        }
                        #endif
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                } label: {
                    Text("账本源码来源").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                }
                .balancedBand()
                .padding(.bottom, 18)

                if !snapshotOnly, session.agentIsTab {
                    LedgerAskPilotRow(title: String(localized: "问 Pilot 这笔交易")) { asksPilot = true }
                        .padding(.bottom, 18)
                }

                // Bottom Action Buttons
                if !snapshotOnly {
                    HStack(spacing: 10) {
                        Button {
                            LedgerFeedback.light()
                            sharePresented = true
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 16, weight: .medium))
                                .frame(width: 48, height: 48)
                        }
                        .buttonStyle(.balanced(.outline))
                        .accessibilityLabel("分享记账凭证")

                        Button("再记一笔") {
                            LedgerFeedback.light()
                            duplicatePresented = true
                        }
                        .buttonStyle(.balanced(.outline, disabled: session.isReadOnlyLedger))
                        .disabled(session.isReadOnlyLedger)

                        Button("编辑交易") {
                            LedgerFeedback.light()
                            prepareAction(.edit)
                        }
                        .buttonStyle(.balanced(.primary, disabled:
                            transaction.source.hash?.isEmpty != false
                                || (!session.isLocal && transaction.editableEntry == nil)
                                || sourceUnavailable || detailRequestID != nil
                                || session.blocksWrites(to: transaction)
                        ))
                        .disabled(
                            transaction.source.hash?.isEmpty != false
                                || (!session.isLocal && transaction.editableEntry == nil)
                                || sourceUnavailable || detailRequestID != nil
                                || session.blocksWrites(to: transaction)
                        )
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .ledgerAdaptivePageWidth()
        }
        .background(BalancedPalette.page)
        .accessibilityHidden(sourceUnavailable)
        .overlay {
            if sourceUnavailable {
                ContentUnavailableView {
                    Label("交易来源已变化", systemImage: "arrow.triangle.branch")
                } description: {
                    Text("交易版本已变化。账本原数据已保留，请返回流水列表重新打开。")
                } actions: {
                    Button("返回流水列表") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(BalancedPalette.page)
            }
        }
        .navigationTitle("交易详情")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    LedgerFeedback.light()
                    sharePresented = true
                } label: {
                    Label("分享凭证", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("transaction-share")
            }
            if !snapshotOnly {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) { prepareAction(.delete) } label: {
                        Label("删除交易", systemImage: "trash")
                    }
                    .disabled(transaction.source.hash?.isEmpty != false || sourceUnavailable || detailRequestID != nil
                        || session.blocksWrites(to: transaction))
                    .accessibilityIdentifier("transaction-delete")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") { prepareAction(.edit) }
                        .fontWeight(.semibold)
                        .disabled(
                            transaction.source.hash?.isEmpty != false
                                || (!session.isLocal && transaction.editableEntry == nil)
                                || sourceUnavailable || detailRequestID != nil
                                || session.blocksWrites(to: transaction)
                        )
                        .accessibilityIdentifier("transaction-edit")
                }
            }
        }
        .sheet(isPresented: $sharePresented) {
            TransactionShareSheet(
                transactions: [transaction],
                currency: session.ledger?.valuationCurrency ?? presentation.currency,
                accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
            )
            .environmentObject(session)
            .ledgerPrivacyProtectedSheet()
        }
        .ledgerAskPilot(isPresented: $asksPilot, about: .transaction(transaction))
        .sheet(isPresented: $deletionPresented, onDismiss: revokeAction) {
            TransactionDeleteSheet(transaction: transaction, localAction: localAction,
                onFailed: { error in if localAction != nil { finishFailedAction(error) } },
                onDeleted: { dismiss() })
                .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $duplicatePresented) {
            TransactionEditorView(
                accounts: session.ledger?.accounts ?? [],
                commodities: session.ledger?.commodities ?? [],
                prefillPayee: transaction.payee,
                prefillNarration: transaction.narration,
                prefillTags: transaction.editableEntry?.tags ?? transaction.tags ?? [],
                prefillPostings: ManualEntryPostings.duplicate(of: transaction),
                onSave: { entry in
                    try await session.addLocalTransaction(entry)
                }
            )
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $editorPresented, onDismiss: revokeAction) {
            TransactionEditorView(
                transaction: transaction,
                accounts: session.ledger?.accounts ?? [],
                commodities: session.ledger?.commodities ?? [],
                onSave: { entry in
                    let sourceFile = transaction.source.file
                    if session.isLocal {
                        guard let localAction else { throw CancellationError() }
                        do { try await session.updateLocalTransaction(action: localAction, entry: entry) }
                        catch { finishFailedAction(error); throw error }
                        // The original source is consumed. Never hydrate or offer
                        // another action against its optimistic projection while
                        // range-independent replacement resolution is unavailable.
                        localEditCompleted = true
                        editorPresented = false
                        dismiss()
                        return
                    } else {
                        try await session.updateTransaction(source: transaction.source, entry: entry)
                    }
                    confirmedEntry = entry
                    confirmedSourceFile = sourceFile
                    transaction = transaction.projecting(entry: entry)
                    synchronizeTransaction(with: session.ledger)
                    confirmationFeedback &+= 1
                    savedMessage = String(localized: "已验证并保存，正在更新账本。")
                }
            )
            .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: Binding(
            get: { selectedEventTag != nil },
            set: { if !$0 { selectedEventTag = nil } }
        )) {
            if let tag = selectedEventTag {
                NavigationStack {
                    EventTagReportView(tag: tag)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("关闭") { selectedEventTag = nil }
                            }
                        }
                }
                .ledgerPrivacyProtectedSheet()
            }
        }
        // Resolution reads the session, so observe values after @Published's willSet emission.
        .onChange(of: session.ledger?.transactions, initial: true) { _, _ in
            synchronizeTransaction(with: session.ledger)
        }
        .onChange(of: session.transactionMutationStates) { _, _ in
            synchronizeTransaction(with: session.ledger)
        }
        .task { await hydrateDetail() }
        .task(id: DocumentsKey(load: LedgerDocumentLoadKey(session), file: transaction.source.file,
                               line: transaction.source.line)) { await loadDocuments() }
        .onDisappear {
            if !editorPresented && !deletionPresented { cancelDetail(); revokeAction() }
        }
        .onChange(of: session.privacyShielded) { _, hidden in
            if hidden { editorPresented = false; deletionPresented = false; cancelDetail(); revokeAction() }
        }
        .onChange(of: session.phase) { _, phase in
            if phase != .ready { editorPresented = false; deletionPresented = false; cancelDetail(); revokeAction() }
        }
        .alert("交易操作未完成", isPresented: Binding(
            get: { detailError != nil }, set: { if !$0 { detailError = nil } }
        )) { Button("好", role: .cancel) { detailError = nil } }
        message: { Text(detailError ?? "") }
        .sensoryFeedback(.success, trigger: confirmationFeedback)
    }

    private struct DocumentsKey: Equatable {
        let load: LedgerDocumentLoadKey
        let file: String
        let line: Int
    }

    /// What 添加 on this page starts from; nil where nothing can be written.
    private var documentDraft: LedgerDocumentDraft? {
        guard !session.isReadOnlyLedger, !sourceUnavailable, transaction.source.hash?.isEmpty == false,
              !session.blocksWrites(to: transaction),
              let account = LedgerDocumentPresentation.account(for: transaction) else { return nil }
        return LedgerDocumentDraft(name: "", fileExtension: "", account: account, date: transaction.date,
                                   tags: transaction.tags ?? [], transaction: transaction.source)
    }

    private func loadDocuments() async {
        guard session.isLocal, !snapshotOnly, session.phase == .ready, !session.privacyShielded else { return }
        do {
            documents = try await session.documents().documents(for: transaction.source)
        } catch is CancellationError {
        } catch {
            // The 附件 page explains what is wrong; this one stays about the transaction.
            documents = nil
        }
    }

    /// Adding a document gives the transaction a link, so its line and hash
    /// change: take over the new version instead of keeping one that can no
    /// longer be edited.
    private func followAddedDocument() async {
        let filters = LedgerGlobalSearchFilters(startDate: transaction.date, endDate: transaction.date)
        if let window = try? await session.localGlobalSearchWindow(query: "", scope: .transactions, filters: filters,
                                                                   limits: .init(rows: 1_000)),
           let current = LedgerDocumentPresentation.current(transaction, in: window.result.transactions) {
            transaction = current
            await hydrateDetail()
        }
        await loadDocuments()
    }

    private func revokeAction() {
        if let localAction { session.cancelLocalTransactionAction(localAction) }
        localAction = nil
    }

    private func cancelDetail() {
        detailRequestID = nil
        detailTask?.cancel()
        detailTask = nil
    }

    private func finishFailedAction(_ error: Error) {
        editorPresented = false
        deletionPresented = false
        revokeAction()
        detailError = error.localizedDescription + String(localized: " 请重新打开交易操作，核对最新内容后再试。")
    }

    private func hydrateDetail() async {
        guard session.isLocal, !localEditCompleted, detailRequestID == nil,
              !session.blocksWrites(to: transaction) else { return }
        let id = UUID()
        detailRequestID = id
        defer { if detailRequestID == id { detailRequestID = nil } }
        do {
            let detail = try await session.localTransactionDetail(source: transaction.source)
            guard !Task.isCancelled, detailRequestID == id else { return }
            transaction = detail
            sourceUnavailable = false
        } catch {
            if !Task.isCancelled, detailRequestID == id {
                detailError = error.localizedDescription
            }
        }
    }

    private func prepareAction(_ kind: LedgerSession.LocalTransactionActionKind) {
        guard !snapshotOnly, detailRequestID == nil else { return }
        guard session.isLocal else {
            if kind == .edit { editorPresented = true } else { deletionPresented = true }
            return
        }
        revokeAction()
        let id = UUID()
        detailRequestID = id
        detailTask = Task { @MainActor in
            do {
                let prepared = try await session.prepareLocalTransactionAction(sources: [transaction.source], kind: kind)
                guard !Task.isCancelled, detailRequestID == id else {
                    session.cancelLocalTransactionAction(prepared)
                    return
                }
                let detail = prepared.originals[0]
                if kind == .edit, detail.editableEntry == nil {
                    session.cancelLocalTransactionAction(prepared)
                    throw LedgerTransactionMutationError.sourceUnavailable
                }
                transaction = detail
                localAction = prepared
                if kind == .edit { editorPresented = true } else { deletionPresented = true }
            } catch {
                if !Task.isCancelled, detailRequestID == id { detailError = error.localizedDescription }
            }
            if detailRequestID == id { detailRequestID = nil; detailTask = nil }
        }
    }

    private func receiptInfoRow(title: String, value: String) -> some View {
        HStack {
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Spacer()
            Text(value).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.ink)
        }
    }

    private func kindBadgeText(_ presentation: TransactionPresentation) -> String {
        if presentation.isRefund {
            return String(localized: "退款")
        }
        switch presentation.kind {
        case .expense: return String(localized: "支出")
        case .income: return String(localized: "收入")
        case .transfer: return String(localized: "转账")
        }
    }

    private func accountLabel(_ path: String) -> String {
        session.ledger?.accounts.first(where: { $0.account == path })?.displayLabel ?? path
    }

    private func synchronizeTransaction(with ledger: LedgerBootstrap?) {
        guard !snapshotOnly, let ledger else { return }
        if case let .visible(resolved) = session.transactionResolution(for: transaction.source) {
            transaction = resolved
            sourceUnavailable = false
            return
        }
        if let confirmedEntry, let confirmedSourceFile {
            let matches = ledger.transactions.filter {
                $0.source.file == confirmedSourceFile && $0.represents(confirmedEntry)
            }
            if matches.count == 1 {
                transaction = matches[0]
                self.confirmedEntry = nil
                self.confirmedSourceFile = nil
                sourceUnavailable = false
                return
            }
        }
        // An evicted/not-yet-loaded local row needs explicit detail hydration,
        // not a false deletion conclusion from the session's current arrays.
        if case .unloaded = session.transactionResolution(for: transaction.source) { return }
        sourceUnavailable = true
    }
}

private struct TransactionDeleteSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let transaction: LedgerTransaction
    var localAction: LedgerSession.LocalTransactionAction? = nil
    var onFailed: ((Error) -> Void)? = nil
    let onDeleted: () -> Void
    @State private var reason = ""
    @State private var isDeleting = false
    @State private var failureFeedback = 0
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TransactionRow(transaction: transaction)
                } header: {
                    TerminalSectionLabel(text: String(localized: "确认删除这笔交易")).listRowBackground(BalancedPalette.page)
                } footer: {
                    Text("确认后从流水和统计中移除，原交易会作为注释保留在账本文件中。")
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .listRowBackground(BalancedPalette.page)
                }
                Section {
                    TextField("例如：重复导入", text: $reason, axis: .vertical)
                        .balancedFont(size: LedgerType.body)
                        .lineLimit(2...4)
                } header: { TerminalSectionLabel(text: String(localized: "删除原因（可选）")).listRowBackground(BalancedPalette.page) }
                if let errorMessage {
                    Section { StatusBanner(message: errorMessage) { self.errorMessage = nil } }
                }
                Section {
                    Button {
                        isDeleting = true
                        errorMessage = nil
                        Task {
                            do {
                                let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                                if let localAction {
                                    try await session.deleteLocalTransaction(action: localAction, reason: trimmedReason)
                                } else {
                                    try await session.deleteTransaction(source: transaction.source, reason: trimmedReason)
                                }
                                dismiss()
                                onDeleted()
                            } catch {
                                errorMessage = error.localizedDescription
                                failureFeedback &+= 1
                                onFailed?(error)
                            }
                            isDeleting = false
                        }
                    } label: {
                        HStack {
                            Text("确认删除")
                            if isDeleting { Spacer(); ProgressView() }
                        }
                    }
                    .buttonStyle(.balanced(.risk))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("transaction-delete-confirm")
                }
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .disabled(isDeleting)
            .navigationTitle("删除交易")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isDeleting)
                }
            }
        }
        .interactiveDismissDisabled(isDeleting)
        .sensoryFeedback(.error, trigger: failureFeedback)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

func amountPrefix(_ kind: TransactionKind) -> String {
    switch kind {
    case .expense: return "−"
    case .income: return "+"
    case .transfer: return ""
    }
}

func amountColor(_ kind: TransactionKind) -> Color {
    switch kind {
    case .expense: return BalancedPalette.ink
    case .income: return BalancedPalette.income
    case .transfer: return BalancedPalette.ink
    }
}

/// Category/account preset data bakes in filled SF Symbol names
/// (`cart.fill`, `house.fill`, …) for the terminal design's chroma icon
/// tiles. Balanced reserves chroma for direction only and draws every
/// glyph as a 1px stroke, so every call site here strips the `.fill`
/// suffix rather than touching the shared preset data other screens still
/// render filled.
func outlineGlyph(_ name: String) -> String {
    name.hasSuffix(".fill") ? String(name.dropLast(5)) : name
}
