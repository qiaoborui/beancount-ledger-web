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
        List {
            Section {
                if let errorMessage {
                    errorRow(errorMessage) {
                        if session.isLocal { reload += 1 } else { Task { await load() } }
                    }
                } else if let count, count == 0 {
                    emptyState
                } else {
                    totalBlock
                    weekStrip
                    if detent == .large, let categories, categories.count > 1 {
                        categorySplit(categories)
                    }
                }
                if session.isLocal, let summaryError {
                    errorRow(String(localized: "支出汇总读取失败：\(summaryError)")) { reload += 1 }
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(BalancedPalette.page)

            if loading && transactions.isEmpty && errorMessage == nil {
                Section { skeleton }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(BalancedPalette.page)
            }

            if !transactions.isEmpty {
                Section {
                    ForEach(transactions) { transaction in
                        NavigationLink {
                            TransactionDetailView(transaction: transaction, snapshotOnly: true)
                        } label: {
                            TransactionRow(transaction: transaction, accountLabels: accountLabels)
                        }
                        .accessibilityIdentifier("transaction-row-\(transaction.source.line)")
                        .disabled(session.isLocal && loading)
                    }
                } header: {
                    if let count {
                        TerminalSectionLabel(text: String(localized: "全部支出 · \(count) 笔"))
                            .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 4, trailing: 20))
                    }
                }
                .listRowBackground(BalancedPalette.page)
            }

            if session.isLocal, windowMatchesScope, let window, displayedPage > 0 || !window.isComplete {
                pager(window)
            }

            if count != 0 && errorMessage == nil {
                Section { actions }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(BalancedPalette.page)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .contentMargins(.top, 0, for: .scrollContent)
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
        .refreshable {
            if session.isLocal { page = 0; reload += 1 } else { await load() }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 0) {
            dayButton(-1, systemImage: "chevron.left", label: String(localized: "前一天"), identifier: "day-sheet-previous")
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(LedgerDateLabel.monthDay(date)) \(LedgerDateLabel.weekday(date))")
                    .balancedFont(size: LedgerType.title, weight: .semibold, relativeTo: .title2)
                    .foregroundStyle(BalancedPalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(verbatim: headerMeta)
                    .font(.system(size: LedgerType.note).monospacedDigit())
                    .foregroundStyle(BalancedPalette.meta)
                    .lineLimit(1)
            }
            .padding(.leading, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("day-sheet-title")
            dayButton(1, systemImage: "chevron.right", label: String(localized: "后一天"), identifier: "day-sheet-next")
            Button {
                LedgerFeedback.selection()
                session.toggleAmounts()
            } label: {
                Image(systemName: session.amountsVisible ? "eye.slash" : "eye")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(BalancedPalette.secondary)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(session.amountsVisible ? String(localized: "隐藏金额") : String(localized: "显示金额"))
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BalancedPalette.secondary)
                    .frame(width: 30, height: 30)
                    .background(BalancedPalette.sunken, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
            .accessibilityIdentifier("day-sheet-close")
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .padding(.top, 16)
        .padding(.bottom, 2)
    }

    private var headerMeta: String {
        guard let count else { return day }
        return count == 0 ? String(localized: "\(day) · 无支出") : String(localized: "\(day) · \(count) 笔支出")
    }

    private func dayButton(_ delta: Int, systemImage: String, label: String, identifier: String) -> some View {
        let target = shifted(delta)
        let enabled = target.map { $0 <= today } ?? false
        return Button {
            guard let target else { return }
            LedgerFeedback.light()
            day = target
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? BalancedPalette.ink : BalancedPalette.ruleStrong)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private func shifted(_ delta: Int) -> String? {
        calendar.date(byAdding: .day, value: delta, to: date).map(LedgerDateRange.format)
    }

    // MARK: - Total, average and week

    private var totalBlock: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom) {
                Group {
                    if let total {
                        (Text(verbatim: currencySymbol).font(.system(size: LedgerType.body)).foregroundStyle(BalancedPalette.meta)
                            + Text(verbatim: figure(total)).foregroundStyle(BalancedPalette.expense))
                    } else {
                        Text(verbatim: "—").foregroundStyle(BalancedPalette.meta)
                    }
                }
                .balancedFont(size: LedgerType.hero, weight: .medium, relativeTo: .largeTitle)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityIdentifier("day-sheet-total")
                Spacer(minLength: 12)
                if let comparison = averageComparison {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("本月日均 \(figure(comparison.average))")
                        Text(comparison.text)
                    }
                    .balancedFont(size: LedgerType.note, relativeTo: .caption)
                    .foregroundStyle(BalancedPalette.secondary)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                }
            }
            // The double rule: this day's column is closed.
            VStack(spacing: 2) {
                BalancedPalette.ink.frame(height: 1)
                BalancedPalette.ink.frame(height: 1)
            }
            .padding(.top, 12)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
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

    private var weekStrip: some View {
        let days = weekDays.map(LedgerDateRange.format)
        let values = days.map { context[$0]?.expense ?? 0 }
        let peak = max(1, values.max() ?? 1)
        let loaded = contextSpan.map { $0.start <= (days.first ?? day) && $0.end >= (days.last ?? day) } ?? false
        return HStack(alignment: .bottom, spacing: 4) {
            ForEach(Array(days.enumerated()), id: \.element) { index, key in
                let selected = key == day
                let future = key > today
                let value = values[index]
                Button {
                    guard !selected else { return }
                    LedgerFeedback.selection()
                    day = key
                } label: {
                    VStack(spacing: 5) {
                        Spacer(minLength: 0)
                        Group {
                            if future {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(BalancedPalette.ruleStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                    .frame(height: 10)
                            } else if !loaded || value == 0 {
                                BalancedPalette.rule.frame(height: 2)
                            } else {
                                UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3, style: .continuous)
                                    .fill(selected ? BalancedPalette.expense : BalancedPalette.ruleStrong)
                                    .frame(height: max(3, 58 * CGFloat(value) / CGFloat(peak)))
                            }
                        }
                        .frame(width: 20)
                        VStack(spacing: 3) {
                            Text(verbatim: weekLabel(key))
                                .balancedFont(size: LedgerType.tiny, weight: selected ? .semibold : .regular, relativeTo: .caption2)
                                .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.meta)
                                .lineLimit(1)
                                .fixedSize()
                            Rectangle().fill(selected ? BalancedPalette.ink : .clear).frame(width: 14, height: 2)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 92)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(future)
                .accessibilityLabel(Text(weekAccessibilityLabel(key, value: loaded ? value : nil)))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("day-sheet-week-\(key)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 4)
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

    private func categorySplit(_ rows: [(label: String, minorUnits: Int)]) -> some View {
        let shades = [BalancedPalette.ink, BalancedPalette.secondary, BalancedPalette.meta, BalancedPalette.ruleStrong]
        var parts = Array(rows.prefix(3))
        let rest = rows.dropFirst(3).reduce(0) { $0 &+ $1.minorUnits }
        if rest > 0 { parts.append((label: String(localized: "其他"), minorUnits: rest)) }
        let sum = max(1, parts.reduce(0) { $0 &+ $1.minorUnits })
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                        shades[index].frame(width: max(2, (proxy.size.width - CGFloat(parts.count - 1) * 2) * CGFloat(part.minorUnits) / CGFloat(sum)))
                    }
                }
            }
            .frame(height: 8)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            FlowLegend(items: parts.enumerated().map { index, part in
                (color: shades[index], text: "\(part.label) \(figure(part.minorUnits))")
            })
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(parts.map { "\($0.label) \(figure($0.minorUnits))" }.joined(separator: "，")))
        .accessibilityIdentifier("day-sheet-categories")
    }

    // MARK: - States and actions

    private var emptyState: some View {
        VStack(spacing: 4) {
            Text("这一天没有花钱")
                .balancedFont(size: LedgerType.body, weight: .medium)
                .foregroundStyle(BalancedPalette.ink)
            Text("收入和转账不在这里显示")
                .balancedFont(size: LedgerType.note, relativeTo: .caption)
                .foregroundStyle(BalancedPalette.meta)
            actions.padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 26)
        .padding(.bottom, 8)
        .accessibilityIdentifier("day-sheet-empty")
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach([1.0, 0.8, 0.64], id: \.self) { width in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(BalancedPalette.sunken)
                    .frame(height: 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scaleEffect(x: width, anchor: .leading)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .accessibilityLabel("正在读取当天支出")
    }

    private func errorRow(_ message: String, retry: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            BalancedPalette.expense.frame(width: 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("读取失败").balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.ink)
                Text(message).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                Button("重试", action: retry)
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.ink)
                    .underline()
                    .buttonStyle(.plain)
            }
            .padding(.vertical, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            actionButton(String(localized: "在流水中打开这一天"), identifier: "day-sheet-open-transactions") {
                Task { await session.openTransactions(onDay: day) }
            }
            if session.isLocal {
                actionButton(String(localized: "记一笔"), identifier: "day-sheet-record") {
                    session.recordTransaction(onDay: day)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 20)
    }

    private func actionButton(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            LedgerFeedback.selection()
            action()
        } label: {
            Text(title)
                .balancedFont(size: LedgerType.body)
                .foregroundStyle(BalancedPalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay {
                    RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous).strokeBorder(BalancedPalette.edge, lineWidth: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    /// Only for a day with more than one window of rows.
    private func pager(_ window: LocalTransactionWindow.Window) -> some View {
        HStack {
            Button("上一页") {
                let target = max(0, displayedPage - 1)
                if page == target { reload += 1 } else { page = target }
            }
            .disabled(displayedPage == 0 || loading)
            Spacer()
            Text("第 \(displayedPage + 1) 页").foregroundStyle(BalancedPalette.meta).accessibilityIdentifier("widget-day-page")
            Spacer()
            Button("下一页") {
                let target = displayedPage + 1
                if page == target { reload += 1 } else { page = target }
            }
            .disabled(window.isComplete || loading)
        }
        .balancedFont(size: LedgerType.note)
        .foregroundStyle(BalancedPalette.ink)
        .buttonStyle(.borderless)
        .listRowBackground(Color.clear)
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

/// Swatches and labels that wrap onto a second line when they must.
private struct FlowLegend: View {
    let items: [(color: Color, text: String)]

    var body: some View {
        FlowLayout(spacing: 14, lineSpacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(item.color).frame(width: 8, height: 8)
                    Text(verbatim: item.text)
                        .balancedFont(size: LedgerType.note, relativeTo: .caption)
                        .foregroundStyle(BalancedPalette.secondary)
                        .monospacedDigit()
                }
            }
        }
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + lineSpacing; line = 0 }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, size.height)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + lineSpacing; line = 0 }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
