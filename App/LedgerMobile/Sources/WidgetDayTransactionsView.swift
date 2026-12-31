import SwiftUI

/// One day's spending, opened from a widget or a heatmap link. It stays
/// separate from the main list's time range and search state: the day, its
/// rows and its week are its own reads. Opens at half height; the arrows and
/// the week's bars move between days without closing it.
struct WidgetDayTransactionsView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @State private var day: String
    @State private var detent: PresentationDetent = .medium

    // The day's rows: a server payload, or local windows of up to 100.
    @State private var payload: LedgerBootstrap?
    @State private var payloadDay: String?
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
    @State private var completedSummary: Request?
    @State private var completedWindow: Request?
    @State private var opened: LedgerOpenedTransaction?

    /// Spending around the day: its week and its month, for the bars and the
    /// daily average. Kept while the day moves inside the span it covers.
    @State private var context: [String: LedgerDayExpense] = [:]
    @State private var contextSpan: ContextSpan?

    init(day: String) {
        _day = State(initialValue: day)
    }

    private struct Request: Equatable {
        let day: String
        let revision: UUID?
        let invalidation: Int
        let readable: Bool
        let active: Bool
        let reload: Int
        var page: Int
    }

    private struct ContextSpan: Equatable {
        let start: String
        let end: String
        let revision: UUID?
        let invalidation: Int
        func covers(_ other: ContextSpan) -> Bool {
            start <= other.start && end >= other.end && revision == other.revision && invalidation == other.invalidation
        }
    }

    private var calendar: Calendar {
        var calendar = LedgerDateRange.calendar
        calendar.firstWeekday = 2
        return calendar
    }

    private var date: Date { LedgerDateRange.parse(day) ?? session.now }
    private var today: String { LedgerDateRange.today(now: session.now) }
    private var currency: String { session.ledger?.summary.currency ?? "CNY" }

    private var readable: Bool {
        session.phase == .ready && !session.privacyShielded && !session.isRangeLoading
            && !session.isValuationCurrencyLoading && !session.transactionMutationStates.values.contains(.pending)
    }
    private var request: Request {
        .init(day: day, revision: session.localTransactionPresentationRevision,
            invalidation: session.localGlobalSearchInvalidation, readable: readable, active: active, reload: reload, page: page)
    }
    private var summaryRequest: Request { var key = request; key.page = 0; return key }
    private var windowMatchesScope: Bool {
        guard let completedWindow else { return false }
        return completedWindow.day == request.day && completedWindow.revision == request.revision
            && completedWindow.invalidation == request.invalidation && readable
    }

    private var transactions: [LedgerTransaction] {
        if session.isLocal { return windowMatchesScope ? (window?.transactions ?? []) : [] }
        guard payloadDay == day else { return [] }
        return (payload?.transactions ?? []).filter {
            $0.date == day && LedgerTransactionFilter(kind: .expense).matches($0)
        }
    }

    private var accountLabels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.isLocal ? (session.ledger?.accounts ?? []) : (payload?.accounts ?? []))
    }

    /// The day's categories, largest first, by their leaf name.
    private var categories: [(label: String, minorUnits: Int)]? {
        var totals: [String: Int] = [:]
        if session.isLocal {
            guard completedSummary?.day == day, let summary else { return nil }
            for category in summary.categories {
                let label = TransactionCategoryPresentation(key: category.key, accountLabels: accountLabels).label
                totals[Self.leaf(label), default: 0] &+= category.total
            }
        } else {
            guard payloadDay == day else { return nil }
            for transaction in transactions {
                let presentation = TransactionPresentation(transaction: transaction)
                let visual = TransactionVisualCategory.resolve(transaction: transaction, presentation: presentation, accountLabels: accountLabels)
                totals[Self.leaf(visual.categoryLabel), default: 0] &+= abs(presentation.minorUnits)
            }
        }
        return totals.map { (label: $0.key, minorUnits: $0.value) }.sorted {
            $0.minorUnits != $1.minorUnits ? $0.minorUnits > $1.minorUnits : $0.label < $1.label
        }
    }

    private static func leaf(_ label: String) -> String {
        label.split(separator: "›").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? label
    }

    private var total: Int? { categories?.reduce(0) { $0 &+ $1.minorUnits } }
    private var count: Int? {
        if session.isLocal { return completedSummary?.day == day ? summary?.matchedCount : nil }
        return payloadDay == day ? transactions.count : nil
    }

    var body: some View {
        LedgerUIFormPage(style: Self.style, refresh: {
            if session.isLocal { page = 0; reload += 1 } else { await load() }
        }, sections: sections)
        // The day stays named while its rows scroll.
        .safeAreaInset(edge: .top, spacing: 0) { header.background(BalancedPalette.page) }
        .toolbar(.hidden, for: .navigationBar)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationContentInteraction(.resizes)
        .presentationDragIndicator(.visible)
        .task(id: request) {
            if session.isLocal { await loadLocalWindow() } else { await load() }
        }
        .task(id: summaryRequest) { if session.isLocal { await loadLocalSummary() } }
        .task(id: contextRequest) { await loadContext() }
        .onAppear { active = true }
        .onDisappear { active = false }
        .onChange(of: readable) { _, allowed in
            if session.isLocal && !allowed { window = nil; completedWindow = nil; summary = nil; completedSummary = nil }
        }
        .onChange(of: session.localTransactionPresentationRevision) { _, _ in page = 0; displayedPage = 0 }
        .onChange(of: day) { _, _ in page = 0; displayedPage = 0; errorMessage = nil; summaryError = nil }
        .navigationDestination(item: $opened) { TransactionDetailView(transaction: $0.transaction, snapshotOnly: true) }
    }

    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.rows
        style.foot = 0
        return style
    }()

    private var sections: [LedgerUIFormSection] {
        var parts: [LedgerUIFormItem] = []
        func add(_ id: String, _ content: any LedgerUIFormContent) { parts.append(.content(id: id, content)) }
        if let errorMessage {
            add("error", LedgerUIDayError(message: errorMessage, retry: LedgerUIFormAction {
                if session.isLocal { reload += 1 } else { Task { await load() } }
            }))
        } else if let count, count == 0 {
            add("empty", LedgerUIDayEmpty())
            add("actions", actions)
        } else {
            add("total", totalBlock)
            add("week", weekStrip)
            if detent == .large, let categories, categories.count > 1 { add("split", categorySplit(categories)) }
        }
        if session.isLocal, let summaryError {
            add("summary-error", LedgerUIDayError(message: String(localized: "支出汇总读取失败：\(summaryError)"), retry: LedgerUIFormAction { reload += 1 }))
        }
        if loading, transactions.isEmpty, errorMessage == nil { add("skeleton", LedgerUIDaySkeleton()) }
        if !transactions.isEmpty {
            if let count {
                add("heading", LedgerUIFormWords(text: String(localized: "全部支出 · \(count) 笔"),
                                                 insets: NSDirectionalEdgeInsets(top: 33 + 2 / 3, leading: 20, bottom: 4.5 + 1 / 3, trailing: 20)))
            }
            for transaction in transactions { add("row-\(transaction.id)", row(transaction)) }
        }
        if session.isLocal, windowMatchesScope, let window, displayedPage > 0 || !window.isComplete {
            add("pager", LedgerUIDayPager(page: displayedPage + 1, before: displayedPage > 0 && !loading, after: !window.isComplete && !loading,
                                          step: LedgerUIFormAction { delta in
                let target = max(0, displayedPage + delta)
                if page == target { reload += 1 } else { page = target }
            }))
        }
        if count != 0, errorMessage == nil { add("actions", actions) }
        return [LedgerUIFormSection(id: "day", items: parts)]
    }

    private func row(_ transaction: LedgerTransaction) -> LedgerUIDayEntry {
        let presentation = TransactionPresentation(transaction: transaction)
        let visual = TransactionVisualCategory.resolve(transaction: transaction, presentation: presentation, accountLabels: accountLabels)
        let prefix = amountPrefix(presentation.kind)
        let figure = LedgerUIFigure(presentation.minorUnits, presentation.currency, prefix: prefix, token: presentation.kind == .income ? .income : .ink,
                                    amountsVisible: session.amountsVisible)
        let short = prefix + MoneyText.formatCompact(minorUnits: presentation.minorUnits, currency: presentation.currency).replacingOccurrences(of: "-", with: "−")
        return LedgerUIDayEntry(
            line: transaction.source.line, symbol: visual.iconName, color: UIColor(visual.color), title: presentation.title,
            category: TransactionCategoryPresentation(transaction: transaction, accountLabels: accountLabels).label,
            note: transaction.payee.isEmpty ? "" : transaction.narration, tags: transaction.tags ?? [], figure: figure,
            short: session.amountsVisible ? short : figure.text, enabled: !(session.isLocal && loading),
            tap: LedgerUIFormAction { opened = LedgerOpenedTransaction(transaction: transaction) })
    }

    // MARK: - Header

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var header: some View {
        LedgerUIFormContentHost(content: LedgerUIDayHead(
            title: "\(LedgerDateLabel.monthDay(date)) \(LedgerDateLabel.weekday(date))", meta: headerMeta,
            later: shifted(1).map { $0 <= today } ?? false, amountsVisible: session.amountsVisible,
            step: LedgerUIFormAction { delta in
                guard let target = shifted(delta), target <= today else { return }
                LedgerFeedback.light()
                day = target
            },
            toggle: LedgerUIFormAction {
                LedgerFeedback.selection()
                session.toggleAmounts()
            },
            close: LedgerUIFormAction { dismiss() }))
        .id(dynamicTypeSize)
    }

    private var headerMeta: String {
        guard let count else { return day }
        return count == 0 ? String(localized: "\(day) · 无支出") : String(localized: "\(day) · \(count) 笔支出")
    }

    private func shifted(_ delta: Int) -> String? {
        calendar.date(byAdding: .day, value: delta, to: date).map(LedgerDateRange.format)
    }

    // MARK: - Total, average and week

    private var totalBlock: LedgerUIDayTotal {
        LedgerUIDayTotal(symbol: currencySymbol, figure: total.map(figure), average: averageComparison.map {
            [String(localized: "本月日均 \(figure($0.average))"), $0.text]
        } ?? [])
    }

    private var currencySymbol: String {
        let formatted = MoneyText.format(minorUnits: 0, currency: currency)
        let symbol = formatted.filter { !$0.isNumber && $0 != "." && $0 != "," && !$0.isWhitespace }
        return symbol.isEmpty ? "" : symbol + " "
    }

    /// The month's daily average up to today (the whole month once it is
    /// over), against this day's spending.
    private var averageComparison: (average: Int, text: String)? {
        guard let total, let span = monthSpan, contextSpan.map({ $0.start <= span.start && $0.end >= span.end }) == true else { return nil }
        let end = min(span.end, today)
        guard end >= span.start else { return nil }
        let days = LedgerDateRange(start: span.start, end: end, preset: .custom).dayCount
        let sum = context.filter { $0.key >= span.start && $0.key <= end }.reduce(0) { $0 &+ $1.value.expense }
        let average = sum / max(1, days)
        let delta = total - average
        if delta == 0 { return (average, String(localized: "与日均持平")) }
        return (average, delta > 0 ? String(localized: "多花 \(figure(delta))") : String(localized: "少花 \(figure(-delta))"))
    }

    private var weekDays: [Date] {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { return [] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    private var weekStrip: LedgerUIDayWeek {
        let days = weekDays.map(LedgerDateRange.format)
        let values = days.map { context[$0]?.expense ?? 0 }
        let peak = max(1, values.max() ?? 1)
        let loaded = contextSpan.map { $0.start <= (days.first ?? day) && $0.end >= (days.last ?? day) } ?? false
        return LedgerUIDayWeek(days: zip(days, values).map { key, value in
            .init(id: key, label: weekLabel(key),
                  bar: key > today ? .ahead : !loaded || value == 0 ? .none : .share(CGFloat(value) / CGFloat(peak)),
                  selected: key == day, spoken: weekAccessibilityLabel(key, value: loaded ? value : nil))
        }, pick: LedgerUIFormAction { key in
            LedgerFeedback.selection()
            day = key
        })
    }

    /// "五 14": the weekday without 周, then the day of the month.
    private func weekLabel(_ key: String) -> String {
        guard let date = LedgerDateRange.parse(key) else { return key }
        let weekday = LedgerDateLabel.weekday(date).replacingOccurrences(of: "周", with: "")
        return "\(weekday) \(calendar.component(.day, from: date))"
    }

    private func weekAccessibilityLabel(_ key: String, value: Int?) -> String {
        guard let date = LedgerDateRange.parse(key) else { return key }
        let name = "\(LedgerDateLabel.monthDay(date)) \(LedgerDateLabel.weekday(date))"
        guard let value, session.amountsVisible else { return name }
        return String(localized: "\(name)，支出 \(MoneyText.format(minorUnits: value, currency: currency))")
    }

    // MARK: - Categories

    private func categorySplit(_ rows: [(label: String, minorUnits: Int)]) -> LedgerUIDaySplit {
        let shades: [LedgerThemeToken] = [.ink, .secondary, .meta, .ruleStrong]
        var parts = Array(rows.prefix(3))
        let rest = rows.dropFirst(3).reduce(0) { $0 &+ $1.minorUnits }
        if rest > 0 { parts.append((label: String(localized: "其他"), minorUnits: rest)) }
        return LedgerUIDaySplit(parts: zip(parts, shades).map { .init(text: "\($0.label) \(figure($0.minorUnits))", amount: $0.minorUnits, token: $1) })
    }

    // MARK: - Actions

    private var actions: LedgerUIDayActions {
        var actions = [LedgerUIDayActions.Action(id: "day-sheet-open-transactions", title: String(localized: "在流水中打开这一天"), tap: LedgerUIFormAction {
            LedgerFeedback.selection()
            Task { await session.openTransactions(onDay: day) }
        })]
        if session.isLocal {
            actions.append(.init(id: "day-sheet-record", title: String(localized: "记一笔"), tap: LedgerUIFormAction {
                LedgerFeedback.selection()
                session.recordTransaction(onDay: day)
            }))
        }
        return LedgerUIDayActions(actions: actions)
    }

    private func figure(_ minorUnits: Int) -> String {
        session.amountsVisible ? MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: false) : "••••••"
    }

    // MARK: - Loading

    private var monthSpan: (start: String, end: String)? {
        guard let interval = calendar.dateInterval(of: .month, for: date),
              let last = calendar.date(byAdding: .day, value: -1, to: interval.end) else { return nil }
        return (LedgerDateRange.format(interval.start), LedgerDateRange.format(last))
    }

    /// The day's week and month together, so one read serves both.
    private var contextRequest: ContextSpan? {
        let week = weekDays.map(LedgerDateRange.format)
        guard readable, active, let month = monthSpan, let first = week.first, let last = week.last else { return nil }
        return ContextSpan(start: min(first, month.start), end: max(last, month.end),
                           revision: session.localTransactionPresentationRevision,
                           invalidation: session.localGlobalSearchInvalidation)
    }

    private func loadContext() async {
        guard let wanted = contextRequest else { return }
        if let contextSpan, contextSpan.covers(wanted) { return }
        guard let days = try? await session.expenseByDay(start: wanted.start, end: wanted.end), !Task.isCancelled else { return }
        context = days
        contextSpan = wanted
    }

    private func loadLocalWindow() async {
        guard active, readable else { return }
        let key = request
        loading = true; errorMessage = nil
        defer { if key == request { loading = false } }
        do {
            let result = try await session.localWidgetDayWindow(key.day, index: key.page)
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
            let result = try await session.localWidgetDaySummary(key.day)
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
        let requested = day
        loading = true
        errorMessage = nil
        do {
            let result = try await session.widgetDayLedger(requested)
            try Task.checkCancellation()
            guard requested == day else { return }
            payload = result
            payloadDay = requested
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requested == day else { return }
            errorMessage = error.localizedDescription
        }
        loading = false
    }
}
