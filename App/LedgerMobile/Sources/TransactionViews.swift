import SwiftUI
import UIKit

enum TransactionAmountParser {
    static func minorUnits(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 128,
              trimmed.range(of: "^[+-]?\\d+(\\.\\d*)?$", options: .regularExpression) != nil,
              let decimal = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let number = NSDecimalNumber(decimal: decimal * 100)
        guard number != .notANumber else { return nil }
        return number.rounding(accordingToBehavior: NSDecimalNumberHandler(
            roundingMode: .plain,
            scale: 0,
            raiseOnExactness: false,
            raiseOnOverflow: false,
            raiseOnUnderflow: false,
            raiseOnDivideByZero: false
        )).intValue
    }
}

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

private struct LedgerTransactionActions: ViewModifier {
    @EnvironmentObject private var session: LedgerSession
    let transaction: LedgerTransaction
    @State private var action: Action?
    @State private var confirmationFeedback = 0
    @State private var preparation: Task<Void, Never>?
    @State private var preparationID: UUID?
    @State private var preparationError: String?
    @State private var localAuthority: LedgerSession.LocalTransactionAction?

    private enum Kind { case edit, tags, delete, share }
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
            && session.transactionMutationPhase(for: transaction)?.blocksFurtherWrites != true
    }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button("分享交易", systemImage: "square.and.arrow.up") { present(.share) }
                    .disabled(resolved == nil)
                    .accessibilityIdentifier("transaction-context-share")
                Button("编辑", systemImage: "pencil") { present(.edit) }
                    .disabled(resolved.map { !canWrite($0) || (!session.isLocal && $0.editableEntry == nil) } ?? true)
                    .accessibilityIdentifier("transaction-context-edit")
                Button("复制摘要", systemImage: "doc.on.doc", action: copySummary)
                    .disabled(resolved == nil)
                    .accessibilityIdentifier("transaction-context-copy")
                Button("添加标签", systemImage: "tag") { present(.tags) }
                    .disabled(resolved.map { !canWrite($0) } ?? true)
                    .accessibilityIdentifier("transaction-context-tags")
                Divider()
                Button("删除", systemImage: "trash", role: .destructive) { present(.delete) }
                    .disabled(resolved.map { !canWrite($0) } ?? true)
                    .accessibilityIdentifier("transaction-context-delete")
            }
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
                    case .share: return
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
        if session.isLocal {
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

/// `.seg` — natural-width tabs with a 22px gap, left aligned (not stretched),
/// horizontally scrollable when they overflow. Selected = ink, 600 weight, a
/// 2px ink underline on that tab only; unselected tabs stay ink-3.
private struct BalancedTransactionFilterBar: View {
    @Binding var kindFilter: TransactionKindFilter
    /// nil while the full-range counts are still being computed.
    let counts: [TransactionKindFilter: Int]?

    var body: some View {
        if LedgerGlass.isAvailable {
            glassSegments
        } else {
            underlinedTabs
        }
    }

    private func countText(_ filter: TransactionKindFilter) -> String {
        counts.map { "\($0[filter, default: 0])" } ?? "…"
    }

    /// iOS 26: the same four filters as one glass capsule; the selection is a
    /// faint ink plate inside the glass instead of an underline.
    private var glassSegments: some View {
        HStack(spacing: 2) {
            ForEach(TransactionKindFilter.allCases) { filter in
                let selected = kindFilter == filter
                Button { kindFilter = filter } label: {
                    HStack(spacing: 4) {
                        Text(filter.title).balancedFont(size: 14.5, weight: selected ? .semibold : .regular)
                        Text(countText(filter)).balancedFont(size: 11.5).monospacedDigit()
                    }
                    .lineLimit(1)
                    .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.meta)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background { if selected { Capsule().fill(BalancedPalette.ink.opacity(0.08)) } }
                    .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .frame(minHeight: 44)
        .ledgerGlassControl()
        .accessibilityIdentifier("transaction-kind-filter")
    }

    private var underlinedTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                ForEach(TransactionKindFilter.allCases) { filter in
                    Button { kindFilter = filter } label: {
                        HStack(spacing: 4) {
                            Text(filter.title).balancedFont(size: 14.5, weight: kindFilter == filter ? .semibold : .regular)
                            Text(countText(filter))
                                .balancedFont(size: 11.5).monospacedDigit()
                        }
                        .foregroundStyle(kindFilter == filter ? BalancedPalette.ink : BalancedPalette.meta)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if kindFilter == filter { BalancedPalette.ink.frame(height: 2) }
                        }
                    }.buttonStyle(.plain).accessibilityAddTraits(kindFilter == filter ? .isSelected : [])
                }
            }
        }
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 1) }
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
        case .expense: BalancedPalette.expense
        case .all, .transfer: BalancedPalette.ink
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("筛选结果").balancedFont(size: 12.5, weight: .medium).foregroundStyle(BalancedPalette.secondary)
                Spacer(minLength: 12)
                Text("\(count) 笔").balancedFont(size: 12.5).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }.padding(.bottom, 10)
            VStack(spacing: 0) {
                ForEach(rows, id: \.label) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(row.label).balancedFont(size: 15).foregroundStyle(BalancedPalette.secondary)
                        Spacer(minLength: 8)
                        // No `.minimumScaleFactor` here: inside a List row it can lock
                        // onto an incorrect (far too small) scale from an early
                        // measurement pass. These strings are short and always fit.
                        Text(session.amountsVisible ? sign + MoneyText.format(minorUnits: abs(row.minorUnits), currency: currency, showsCurrency: false) : "••••••")
                            .font(BalancedWeight.text.font(size: 15, relativeTo: .body))
                            .monospacedDigit().foregroundStyle(BalancedPalette.ink).lineLimit(1).fixedSize()
                            .ledgerRollingAmount(row.minorUnits)
                    }.padding(.vertical, 6)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("合计").balancedFont(size: 13).foregroundStyle(BalancedPalette.meta)
                Spacer(minLength: 8)
                // `.settle-total dd`: 30/500/-0.025em, same as OverviewView's settle total.
                // Rolls like AmountLabel; BalancedAmount itself is not used because its
                // `.minimumScaleFactor` mismeasures inside List rows (see above).
                Text(session.amountsVisible ? sign + MoneyText.format(minorUnits: abs(total), currency: currency, showsCurrency: false) : "••••••")
                    .font(BalancedWeight.medium.font(size: 30, relativeTo: .title))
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

/// `.daysep` — date (bold, ink-2) + weekday (ink-3) on the left, the day's
/// kind summary (if any), then a 1px rule that grows to fill the rest of the
/// row inline — not a separate rule drawn under the whole header.
private struct BalancedTransactionDayHeader: View {
    let date: String
    let weekday: String
    let summary: BalancedDaySummary

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            (Text(date).font(BalancedWeight.semibold.font(size: 12.5, relativeTo: .caption)).foregroundColor(BalancedPalette.secondary)
             + Text(" " + weekday).font(BalancedWeight.regular.font(size: 12.5, relativeTo: .caption)).foregroundColor(BalancedPalette.meta))
                .monospacedDigit()
            if !summary.text.isEmpty {
                Text(summary.text).balancedFont(size: 12.5).monospacedDigit().foregroundStyle(BalancedPalette.secondary)
                    .ledgerRollingAmount(summary.minorUnits)
            }
            BalancedPalette.rule.frame(height: 1)
        }
        .frame(minHeight: 20)
        .padding(.top, 20)
        .padding(.bottom, 6)
        .textCase(nil)
    }
}

/// A day's kind summary and the figure it rolls on when the full-range scan
/// lands or a save changes the day. `minorUnits` is 0 for the transfer note.
private struct BalancedDaySummary {
    static let empty = BalancedDaySummary(text: "", minorUnits: 0)
    let text: String
    let minorUnits: Int
}

private struct BalancedLedgerTransactionRow: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let transaction: LedgerTransaction
    let accountLabels: [String: String]
    let accountCurrency: String

    private var presentation: TransactionPresentation { TransactionPresentation(transaction: transaction) }
    private var visual: TransactionVisualCategory {
        TransactionVisualCategory.resolve(transaction: transaction, presentation: presentation, accountLabels: accountLabels)
    }

    private var transferPath: String? {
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
    private var amountText: String {
        guard session.amountsVisible else { return "••••••" }
        let sign = presentation.kind == .expense ? "−" : presentation.kind == .income ? "+" : ""
        return sign + MoneyText.format(minorUnits: abs(presentation.minorUnits), currency: presentation.currency, showsCurrency: presentation.currency != accountCurrency)
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(presentation.title).balancedFont(size: 15.5, weight: .text)
                    .foregroundStyle(BalancedPalette.ink).lineLimit(2)
                if let transferPath {
                    Text(transferPath).balancedMono(size: 11.5).foregroundStyle(BalancedPalette.meta).lineLimit(2)
                } else {
                    Text(presentation.subtitle).balancedFont(size: 12.5).foregroundStyle(BalancedPalette.meta).lineLimit(2)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                // `.txn .val .amt`: 15.5/500, tabular. Only income is drawn in
                // colour; expense and transfers stay ink and carry their meaning
                // in the sign — batch 1's opposed-pair rule.
                Text(amountText)
                    .font(BalancedWeight.medium.font(size: 15.5, relativeTo: .body))
                    .monospacedDigit()
                    .foregroundStyle(presentation.kind == .income ? BalancedPalette.income : BalancedPalette.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .accessibilityIdentifier("transaction-card-amount-\(transaction.source.line)")
                Text(presentation.isRefund ? String(localized: "退款") : presentation.kind == .transfer ? String(localized: "转账") : visual.categoryLabel).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                    .accessibilityIdentifier("transaction-category-\(transaction.source.line)")
            }
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 1) }
        .contentShape(Rectangle())
    }
}

struct TransactionsView: View {
    static let localWindowLimits = LocalTransactionWindow.Limits(maxRows: LocalTransactionWindow.listPageRows)

    @EnvironmentObject private var session: LedgerSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filters = LedgerTransactionFilter()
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

    private var displayedTransactions: [LedgerTransaction] {
        if session.isLocal {
            return hidingConfirmedDeletions((session.localTransactionAccumulatedRows.isEmpty
                ? session.localBootstrapTransactions
                : session.localTransactionAccumulatedRows)
                .filter(filters.matches))
        }
        return filteredTransactions
    }

    /// Remote rows already drop a confirmed deletion through the session's
    /// projection; local rows come from windows and bootstrap pages read before
    /// the write, so they are filtered here until the next generation (which no
    /// longer has the row) lands.
    private func hidingConfirmedDeletions(_ rows: [LedgerTransaction]) -> [LedgerTransaction] {
        guard session.transactionMutationStates.values.contains(.confirmed) else { return rows }
        return rows.filter { !isHiddenConfirmedDeletion($0) }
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


    private func balancedDate(_ raw: String) -> (date: String, weekday: String) {
        guard let date = LedgerDateRange.parse(raw) else { return (raw, "") }
        let components = LedgerDateRange.calendar.dateComponents([.month, .day, .weekday], from: date)
        guard let month = components.month, let day = components.day, let weekday = components.weekday else { return (raw, "") }
        return (String(format: "%02d/%02d", month, day), LedgerDateLabel.weekday(number: weekday))
    }

    /// Only shown in the unfiltered (全部) tab — once a kind filter narrows the
    /// list the per-day total is redundant with the settle block above it.
    ///
    /// Local lists load lazily, so a day can be split across windows; prefer the
    /// full-range day totals from the summary scan when they exist.
    private func balancedDaySummary(_ transactions: [LedgerTransaction], day: LocalTransactionScan.Day? = nil) -> BalancedDaySummary {
        guard filters.kind == .all else { return .empty }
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
        let currency = session.ledger?.summary.currency ?? "CNY"
        func figure(_ minorUnits: Int) -> String {
            session.amountsVisible ? MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: false) : "••••••"
        }
        if income > 0 { return .init(text: String(localized: "收入 \(figure(income))"), minorUnits: income) }
        if expense > 0 { return .init(text: String(localized: "支出 \(figure(expense))"), minorUnits: expense) }
        return transfers ? .init(text: String(localized: "转账，不计收支"), minorUnits: 0) : .empty
    }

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
        let displayed = displayedTransactions
        // A remote list's displayed rows already are the filtered rows; a local
        // list never shows the remote footer. Filtering again per body was waste.
        let filtered = session.isLocal ? [] : displayed
        let count: Int? = session.isLocal
            ? session.localTransactionSummary?.matchedCount ?? session.localTransactionKindCountsHint(for: filters)?[filters.kind]
            : displayed.count
        let grouped = Dictionary(grouping: displayed, by: \.date)
            .map { (date: $0.key, transactions: $0.value) }
            .sorted { $0.date > $1.date }
        let kindCounts = displayedKindCounts
        let filterSettle = balancedFilterSettle(displayed, accountLabels: labels)
        let summaryDays: [String: LocalTransactionScan.Day] = session.isLocal
            ? Dictionary(session.localTransactionSummary?.days.map { ($0.date, $0) } ?? [], uniquingKeysWith: { first, _ in first })
            : [:]
        let hiddenDeletions = hiddenConfirmedDeletionIDs
        // Same condition as the loading row below. Keyed on the placeholder, not on
        // `isAwaitingRows`, which is also true while a page is appended.
        let showsPlaceholder = displayed.isEmpty && isAwaitingRows
        return List {
            Section {
                VStack(spacing: 0) {
                    HStack(spacing: 9) {
                        Image(systemName: "magnifyingglass").font(.system(size: 15))
                        TextField("商户、备注或标签", text: $searchText)
                            .balancedFont(size: 14.5).autocorrectionDisabled()
                            .accessibilityIdentifier("transaction-quick-search")
                        if !searchText.isEmpty {
                            Button { searchText = ""; filters.query = "" } label: { Image(systemName: "xmark.circle") }
                                .frame(width: 44, height: 44).accessibilityLabel("清除流水搜索")
                        }
                    }
                    .foregroundStyle(BalancedPalette.meta).padding(.horizontal, 12)
                    .frame(minHeight: 40).ledgerGlassField()
                    .padding(.bottom, 14)
                    BalancedTransactionFilterBar(kindFilter: $filters.kind, counts: kindCounts)
                    HStack {
                        Text((filters.account.flatMap { labels[$0] ?? $0 } ?? String(localized: "全部账户")) + " · " + (count.map { String(localized: "\($0) 笔") } ?? String(localized: "统计中")))
                            .balancedFont(size: 12.5).foregroundStyle(BalancedPalette.meta)
                        Spacer(minLength: 8)
                        Button("筛选", systemImage: "line.3.horizontal.decrease") { filterPresented = true }
                            .balancedFont(size: 12.5).foregroundStyle(BalancedPalette.ink).frame(minHeight: 44)
                    }
                    .padding(.top, 10)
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
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(BalancedPalette.meta)
                        Text("正在读取流水…")
                    }
                    .balancedFont(size: 12.5)
                    .foregroundStyle(BalancedPalette.meta)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("transaction-list-loading")
                    .transition(.opacity)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if displayed.isEmpty && (!session.isLocal || !session.localTransactionHasMore) {
                ContentUnavailableView(
                    filters.query.isEmpty && activeStructuredFilterCount == 0 ? "所选范围暂无流水" : "没有匹配的交易",
                    systemImage: "list.bullet.rectangle",
                    description: Text("调整时间范围或搜索条件。")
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
                    infiniteScrollFooter
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            ForEach(grouped, id: \.date) { group in
                let parts = balancedDate(group.date)
                Section {
                    ForEach(group.transactions) { transaction in
                        transactionRow(for: transaction, accountLabels: labels)
                    }
                } header: {
                    BalancedTransactionDayHeader(date: parts.date, weekday: parts.weekday, summary: balancedDaySummary(group.transactions, day: summaryDays[group.date]))
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(BalancedPalette.page)
            }
            if !displayed.isEmpty {
                Section {
                    if session.isLocal && session.localTransactionHasMore {
                        infiniteScrollFooter
                    } else {
                        Text(balancedListFootnote(count: displayed.count))
                            .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                            .padding(.top, 12).padding(.bottom, 20)
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if !session.isLocal && !filtered.isEmpty {
                Section {
                    Text("\(filtered.count) / \(transactions.count) 笔")
                        .balancedFont(size: 12.5).monospacedDigit()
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

    /// Tail of the scrolling list. Appearing on screen appends the next bounded
    /// window; the row is also a button so a stalled fetch has an explicit retry.
    /// Because windows are appended (never replaced), the reading position holds.
    private var infiniteScrollFooter: some View {
        let loading = session.isLocalTransactionWindowLoading
        return Button {
            guard !loading else { return }
            Task { await session.loadNextLocalTransactionWindow() }
        } label: {
            HStack(spacing: 8) {
                if loading {
                    ProgressView().controlSize(.small).tint(BalancedPalette.meta)
                    Text("正在加载更多流水…")
                } else {
                    Image(systemName: "arrow.down.circle").font(.system(size: 14))
                    Text("继续加载")
                }
            }
            .balancedFont(size: 12)
            .foregroundStyle(BalancedPalette.meta)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .onAppear {
            guard session.localTransactionHasMore, !session.isLocalTransactionWindowLoading else { return }
            Task { await session.loadNextLocalTransactionWindow() }
        }
        .accessibilityIdentifier("transaction-load-more")
        .accessibilityLabel(loading ? "正在加载更多流水" : "继续加载更多流水")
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

    private var navigationContent: some View {
        // No ScrollViewReader: appended windows extend the list in place, so the
        // reading position never resets when more rows arrive.
        transactionList
        .listStyle(.plain)
        .listSectionSpacing(0)
        .tint(TerminalPalette.accent)
        .terminalPageChrome(String(localized: "流水"), isRoot: isRoot, showsTimeRange: true, actions: AnyView(transactionActions), balanced: true)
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
                .font(.system(size: 13)).frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("完成多选")
        } else if actionRequestID != nil {
            ProgressView().frame(width: 44, height: 44).accessibilityLabel("准备交易操作")
        } else {
            LedgerQuickEntryButton(accessibilityID: "transaction-create-local")
            Menu {
                Button("筛选交易", systemImage: "line.3.horizontal.decrease") { filterPresented = true }
                Button("多选流水", systemImage: "checkmark.circle") { beginSelection() }
                    .accessibilityIdentifier("transaction-tag-selection")
                if session.isLocal {
                    Button("存储与同步", systemImage: "internaldrive") { storagePresented = true }
                        .accessibilityIdentifier("transaction-storage")
                }
                Button("事件与项目核算", systemImage: "tag") { eventTagListPresented = true }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 18)).frame(width: 44, height: 44)
                    .foregroundStyle(TerminalPalette.accent)
            }
            .accessibilityLabel("流水操作")
            .accessibilityIdentifier("transaction-actions")
        }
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
                    prefillTags: TransactionEditorView.duplicateTags(of: transaction),
                    prefillPostings: TransactionEditorView.duplicatePostings(of: transaction),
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
                EventTagListView()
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
            .task(id: selectionReadKey) { await loadSelectionFacts(selectionReadKey) }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if isSelecting {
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
                clearListActionPresentation()
                if session.isLocal { endSelection() }
            }
        }
        .onChange(of: session.phase) { _, phase in
            if phase != .ready {
                clearListActionPresentation()
                if session.isLocal { endSelection() }
            }
        }
        .sensoryFeedback(.success, trigger: confirmationFeedback)
        .sensoryFeedback(.selection, trigger: selectionFeedback)
    }

    @ViewBuilder
    private func transactionRow(for transaction: LedgerTransaction,
                                accountLabels: [String: String]) -> some View {
        if isSelecting {
            let isSelected = session.isLocal
                ? (currentLocalSelection?.contains(transaction) ?? false)
                : selectedTransactionIDs.contains(transaction.id)
            Button {
                toggleSelection(transaction)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .foregroundStyle(TerminalPalette.accent)
                        .accessibilityIdentifier("transaction-card-selection-\(transaction.source.line)")
                    BalancedLedgerTransactionRow(transaction: transaction, accountLabels: accountLabels,
                        accountCurrency: session.ledger?.valuationCurrency ?? "CNY")
                }
            }
            .buttonStyle(.plain)
            .listRowBackground(isSelected ? TerminalPalette.panel : TerminalPalette.page)
            .accessibilityIdentifier("transaction-select-row-\(transaction.source.line)")
            .accessibilityValue(isSelected ? "已选择" : "未选择")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            NavigationLink {
                TransactionDetailView(transaction: transaction)
            } label: {
                let phase = session.transactionMutationPhase(for: transaction)
                VStack(alignment: .leading, spacing: 0) {
                    BalancedLedgerTransactionRow(transaction: transaction, accountLabels: accountLabels,
                        accountCurrency: session.ledger?.valuationCurrency ?? "CNY")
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
            .listRowBackground(TerminalPalette.page)
            .ledgerTransactionActions(transaction)
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    LedgerFeedback.light()
                    singleShareTarget = transaction
                } label: {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
                .tint(LedgerPalette.cobalt)

                if session.isLocal {
                    Button {
                        LedgerFeedback.light()
                        duplicateTarget = transaction
                    } label: {
                        Label("再记一笔", systemImage: "plus.square.on.square")
                    }
                    .tint(LedgerPalette.gold)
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
                    || session.transactionMutationPhase(for: transaction)?.blocksFurtherWrites == true)

                if session.isLocal {
                    Button {
                        LedgerFeedback.light()
                        prepareListAction([transaction], kind: .edit)
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    .tint(.orange)
                    .disabled(transaction.source.hash?.isEmpty != false
                        || session.transactionMutationPhase(for: transaction)?.blocksFurtherWrites == true)
                }

                Button {
                    beginSelection(with: transaction)
                } label: {
                    Label("多选", systemImage: "checklist")
                }
                .tint(LedgerPalette.cobalt)
            }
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
            && session.transactionMutationPhase(for: transaction)?.blocksFurtherWrites != true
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

/// Widget drill-down stays separate from the main list's time range and search state.
struct WidgetDayTransactionsView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let day: String
    @State private var payload: LedgerBootstrap?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var window: LocalTransactionWindow.Window?
    @State private var summary: LocalTransactionScan.Result?
    @State private var summaryError: String?
    @State private var page = 0
    @State private var displayedPage = 0
    @State private var reload = 0
    @State private var active = false
    @State private var summaryLoading = false
    private struct Request: Equatable {
        let day: String
        let revision: UUID?
        let invalidation: Int
        let readable: Bool
        let active: Bool
        let reload: Int
        var page: Int
    }
    private var readable: Bool {
        session.phase == .ready && !session.privacyShielded && !session.isRangeLoading
            && !session.isValuationCurrencyLoading && !session.transactionMutationStates.values.contains(.pending)
    }
    private var request: Request {
        .init(day: day, revision: session.localTransactionPresentationRevision,
            invalidation: session.localGlobalSearchInvalidation, readable: readable, active: active, reload: reload, page: page)
    }
    private var summaryRequest: Request { var key = request; key.page = 0; return key }
    @State private var completedSummary: Request?
    @State private var completedWindow: Request?
    private var windowMatchesScope: Bool {
        guard let completedWindow else { return false }
        return completedWindow.day == request.day && completedWindow.revision == request.revision
            && completedWindow.invalidation == request.invalidation && readable
    }

    private var transactions: [LedgerTransaction] {
        if session.isLocal { return windowMatchesScope ? (window?.transactions ?? []) : [] }
        return (payload?.transactions ?? []).filter {
            $0.date == day && LedgerTransactionFilter(kind: .expense).matches($0)
        }
    }

    var body: some View {
        List {
            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.secondary)
                    Button("重试") {
                        if session.isLocal { reload += 1 } else { Task { await load() } }
                    }
                }
            }
            if session.isLocal, let summaryError {
                Text("支出汇总读取失败：\(summaryError)").foregroundStyle(.secondary)
                Button("重试汇总") { reload += 1 }
            }
            if loading && transactions.isEmpty {
                ProgressView("正在读取当天支出")
            } else if transactions.isEmpty && errorMessage == nil && (!session.isLocal || (window != nil && windowMatchesScope)) {
                ContentUnavailableView("当天暂无支出", systemImage: "calendar", description: Text(day))
            }
            Section {
                ForEach(transactions) { transaction in
                    NavigationLink {
                        TransactionDetailView(transaction: transaction, snapshotOnly: true)
                    } label: {
                        TransactionRow(
                            transaction: transaction,
                            accountLabels: TransactionCategoryPresentation.accountLabels(session.isLocal ? (session.ledger?.accounts ?? []) : (payload?.accounts ?? []))
                        )
                    }
                    .accessibilityIdentifier("transaction-row-\(transaction.source.line)")
                    .disabled(session.isLocal && loading)
                }
            } header: {
                Group {
                    if session.isLocal {
                        if completedSummary == summaryRequest, let summary { TerminalSectionLabel(text: String(localized: "全部支出 · \(summary.matchedCount) 笔")) }
                        else if summaryLoading { TerminalSectionLabel(text: String(localized: "正在统计全部支出…")) }
                    } else if !transactions.isEmpty { TerminalSectionLabel(text: String(localized: "全部支出 · \(transactions.count) 笔")) }
                }
                .listRowBackground(BalancedPalette.page)
            }
            if session.isLocal, windowMatchesScope, let window {
                HStack {
                    Button("上一页") {
                        let target = max(0, displayedPage - 1)
                        if page == target { reload += 1 } else { page = target }
                    }
                    .balancedFont(size: 13.5)
                    .foregroundStyle(BalancedPalette.ink)
                    .disabled(displayedPage == 0 || loading)
                    Spacer()
                    Text("第 \(displayedPage + 1) 页").balancedFont(size: 12).foregroundStyle(BalancedPalette.meta).accessibilityIdentifier("widget-day-page")
                    Spacer()
                    Button("下一页") {
                        let target = displayedPage + 1
                        if page == target { reload += 1 } else { page = target }
                    }
                    .balancedFont(size: 13.5)
                    .foregroundStyle(BalancedPalette.ink)
                    .disabled(window.isComplete || loading)
                }
                .listRowBackground(Color.clear)
            }
        }
        .ledgerReadingList()
        .navigationTitle("\(day) 支出")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
            }
            ToolbarItem(placement: .topBarLeading) { PrivacyToolbarButton() }
        }
        .task(id: request) {
            if session.isLocal { await loadLocalWindow() }
            else { await load() }
        }
        .task(id: summaryRequest) { if session.isLocal { await loadLocalSummary() } }
        .onAppear { active = true }
        .onDisappear { active = false }
        .onChange(of: readable) { _, allowed in
            if session.isLocal && !allowed { window = nil; completedWindow = nil; summary = nil; completedSummary = nil }
        }
        .onChange(of: session.localTransactionPresentationRevision) { _, _ in page = 0; displayedPage = 0 }
        .onChange(of: day) { _, _ in page = 0; displayedPage = 0 }
        .refreshable {
            if session.isLocal { page = 0; reload += 1 } else { await load() }
        }
    }

    private func loadLocalWindow() async {
        guard active, readable else { return }
        let key = request
        loading = true; errorMessage = nil
        defer { if key == request { loading = false } }
        do {
            let result = try await session.localWidgetDayWindow(day, index: key.page)
            guard !Task.isCancelled, key == request, readable else { return }
            window = result; completedWindow = key; displayedPage = key.page
        } catch {
            if !Task.isCancelled, key == request { errorMessage = error.localizedDescription }
        }
    }

    private func loadLocalSummary() async {
        guard active, readable else { return }
        let key = summaryRequest
        summaryLoading = true; summaryError = nil
        defer { if key == summaryRequest { summaryLoading = false } }
        do {
            let result = try await session.localWidgetDaySummary(day)
            guard !Task.isCancelled, key == summaryRequest, readable else { return }
            summary = result; completedSummary = key
        } catch {
            if !Task.isCancelled, key == summaryRequest {
                summary = nil; completedSummary = nil; summaryError = error.localizedDescription
            }
        }
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        do {
            let result = try await session.widgetDayLedger(day)
            try Task.checkCancellation()
            payload = result
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        loading = false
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
                .balancedFont(size: 12.5, weight: .medium)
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
                    .balancedFont(size: 12.5)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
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
                if !facetsReady {
                    Section {
                        if let facetsError {
                            StatusBanner(message: facetsError, onDismiss: {})
                            Button("重新读取筛选项") { onRetryFacets?() }
                        } else { ProgressView("正在读取完整范围筛选项") }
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
                            .balancedFont(size: 15)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    if !facetsReady && availableTags.isEmpty && tags.isEmpty {
                        Text("完整标签列表尚未读取").balancedFont(size: 13.5).foregroundStyle(BalancedPalette.meta)
                    } else if availableTags.isEmpty, tags.isEmpty {
                        Text("当前范围没有标签")
                            .balancedFont(size: 13.5).foregroundStyle(BalancedPalette.meta)
                    } else if displayedTags.isEmpty {
                        Text("没有匹配标签")
                            .balancedFont(size: 13.5).foregroundStyle(BalancedPalette.meta)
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
                                    Text("#\(tag)").balancedFont(size: 15).foregroundStyle(BalancedPalette.ink)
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
                        Text("标签").balancedFont(size: 12.5, weight: .medium).foregroundStyle(BalancedPalette.meta)
                        if !tags.isEmpty {
                            Text("已选 \(tags.count)").balancedFont(size: 12.5).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    .listRowBackground(BalancedPalette.page)
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("选择多个标签时，显示包含其中任一标签的交易。")
                            .balancedFont(size: 12.5).foregroundStyle(BalancedPalette.meta)
                        if let onOpenEventReports {
                            Button {
                                onDone()
                                onOpenEventReports()
                            } label: {
                                Text("打开事件与项目独立核算看板")
                                    .balancedFont(size: 13, weight: .medium)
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
        .tint(LedgerPalette.cobalt)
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
                .font(.system(.caption, design: .default, weight: .semibold))
                .foregroundStyle(LedgerPalette.cobalt)
                .frame(minWidth: 44, minHeight: 40)
                .disabled(!canToggleAll || totalCount == 0)

            VStack(alignment: .leading, spacing: 2) {
                Text(isCounting ? "正在统计已选" : "已选 \(selectedCount) 笔")
                    .font(.system(.caption, design: .default, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LedgerPalette.ink)
                Text("当前可选 \(totalCount) 笔")
                    .font(.system(.caption2, design: .default).monospacedDigit())
                    .foregroundStyle(LedgerPalette.secondary)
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
            .foregroundStyle(selectedCount > 0 ? LedgerPalette.cobalt : LedgerPalette.secondary)
            .padding(.horizontal, 10)
            .frame(minHeight: 38)
            .background(LedgerPalette.cobalt.opacity(selectedCount > 0 ? 0.12 : 0.06))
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
            .foregroundStyle(LedgerPalette.onBrand)
            .padding(.horizontal, 12)
            .frame(minHeight: 38)
            .background(selectedCount > 0 ? LedgerPalette.cobalt : LedgerPalette.secondary.opacity(0.35))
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
                        .balancedFont(size: 12.5)
                        .foregroundStyle(BalancedPalette.meta)
                        .padding(.top, 2)
                        .padding(.bottom, 14)

                    HStack {
                        Text("将添加到")
                            .balancedFont(size: 14)
                            .foregroundStyle(BalancedPalette.secondary)
                        Spacer()
                        Text("\(selectedCount) 条流水")
                            .balancedFont(size: 14, weight: .text)
                            .monospacedDigit()
                            .foregroundStyle(BalancedPalette.ink)
                    }
                    .frame(minHeight: 44)
                    .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 1) }

                    if !typedTags.isEmpty {
                        BalancedSectionLabel(text: String(localized: "将应用"))
                        ForEach(typedTags, id: \.self) { tag in
                            HStack {
                                Text("#" + tag)
                                    .balancedFont(size: 15, weight: .text)
                                    .foregroundStyle(BalancedPalette.ink)
                                Spacer()
                                Image(systemName: "checkmark")
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundStyle(BalancedPalette.ink)
                            }
                            .frame(minHeight: 44)
                            .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 1) }
                        }
                    }

                    BalancedSectionLabel(text: String(localized: "新建标签"))
                    TextField("#", text: $input)
                        .balancedMono(size: 15)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(BalancedPalette.ink)
                        .padding(.vertical, 10)
                        .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
                        .accessibilityIdentifier("transaction-bulk-tag-input")

                    if let errorMessage {
                        Text(errorMessage)
                            .balancedFont(size: 12.5)
                            .foregroundStyle(BalancedPalette.expense)
                            .padding(.top, 8)
                    }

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
                    .padding(.top, 24)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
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

func amountPrefix(_ kind: TransactionKind) -> String {
    switch kind {
    case .expense: return "−"
    case .income: return "+"
    case .transfer: return ""
    }
}

func amountColor(_ kind: TransactionKind) -> Color {
    switch kind {
    case .expense: return LedgerPalette.expense
    case .income: return LedgerPalette.income
    case .transfer: return LedgerPalette.gold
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
