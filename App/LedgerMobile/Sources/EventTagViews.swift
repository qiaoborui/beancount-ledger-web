import SwiftUI
import Charts

// MARK: - Event Tag List View

struct EventTagListView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    enum SortOrder: String, CaseIterable, Identifiable {
        case recent = "最新活跃"
        case spend = "消费最高"
        case count = "交易最多"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .recent: String(localized: "最新活跃")
            case .spend: String(localized: "消费最高")
            case .count: String(localized: "交易最多")
            }
        }
    }

    @State private var sortOrder: SortOrder = .recent
    @State private var searchQuery = ""
    @State private var selectedTag: String?

    private var allTransactions: [LedgerTransaction] {
        session.visibleTransactions
    }

    private var accountLabels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    private var tagSummaries: [EventTagSummary] {
        if session.isLocal { return session.localEventTagSummaries ?? [] }
        return EventTagCalculator.summarizeAllTags(from: allTransactions, accountLabels: accountLabels)
    }
    private var readKey: String {
        "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)/\(session.isRangeLoading)/\(session.isValuationCurrencyLoading)/\(session.transactionMutationStates.values.contains(.pending))"
    }

    private var filteredSummaries: [EventTagSummary] {
        var list = tagSummaries
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let q = searchQuery.lowercased()
            list = list.filter { $0.tag.lowercased().contains(q) }
        }

        switch sortOrder {
        case .recent:
            return list.sorted { ($0.endDate ?? "") > ($1.endDate ?? "") }
        case .spend:
            return list.sorted { $0.netSpend > $1.netSpend }
        case .count:
            return list.sorted { $0.transactionCount > $1.transactionCount }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if session.isLocal, let error = session.localEventTagSummaryError {
                    ContentUnavailableView("标签汇总读取失败", systemImage: "exclamationmark.triangle", description: Text(error))
                    Button("重试") { Task { await session.loadLocalEventTagSummaries(force: true) } }
                } else if session.isLocal && session.localEventTagSummaries == nil {
                    ProgressView("正在统计全部标签…")
                } else if tagSummaries.isEmpty {
                    emptyState
                } else {
                    content
                }
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .task(id: readKey) { if session.isLocal { await session.loadLocalEventTagSummaries() } }
            .navigationTitle("事件与项目核算")
            .navigationBarTitleDisplayMode(.inline)
            .tint(BalancedPalette.fill)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }.balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { selectedTag != nil },
                set: { if !$0 { selectedTag = nil } }
            )) {
                if let tag = selectedTag {
                    EventTagReportView(tag: tag)
                }
            }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            // `.mark` sort strip — chroma stays off; selection is weight + underline.
            HStack(spacing: 18) {
                ForEach(SortOrder.allCases) { order in
                    Button {
                        LedgerFeedback.selection()
                        withLedgerAnimation(LedgerMotion.segment) { sortOrder = order }
                    } label: {
                        BalancedMark(title: order.title, selected: sortOrder == order, size: LedgerType.note)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(sortOrder == order ? .isSelected : [])
                }
                Spacer()
                Text("\(filteredSummaries.count) 个标签")
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
            .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
            .padding(.horizontal, 20)
            .padding(.top, 8)

            List {
                ForEach(filteredSummaries) { summary in
                    Button {
                        selectedTag = summary.tag
                    } label: {
                        EventTagSummaryRow(summary: summary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("event-tag-summary-" + summary.tag)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .searchable(text: $searchQuery, prompt: "搜索标签名称")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "tag").font(.system(size: 32, weight: .regular)).foregroundStyle(BalancedPalette.meta)
            VStack(spacing: 6) {
                Text("暂无事件或标签").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                Text("为交易添加标签（如 #2026-日本旅行、#装修、#搬家），即可在这里生成独立项目核算与报表。")
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.meta)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Event Tag Summary Row

/// `.row`: `#tag` + count, amount in `--out` (spend), a meta line below with
/// the date span and daily average. No card, no border, no chroma on the tag.
private struct EventTagSummaryRow: View {
    let summary: EventTagSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 6) {
                    Text("#" + summary.tag).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                    Text("\(summary.transactionCount) 笔").balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                }
                Spacer()
                BalancedAmount(minorUnits: summary.netSpend, currency: summary.currency, size: LedgerType.body, color: BalancedPalette.expense, showsCurrency: true, currencyScale: 0.78)
            }

            HStack {
                if let start = summary.startDate, let end = summary.endDate {
                    Text((start == end ? start : "\(start) ~ \(end)") + String(localized: " · \(summary.daysCount)天"))
                        .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                }
                Spacer()
                if summary.daysCount > 1 && summary.netSpend > 0 {
                    Text("日均 \(MoneyText.format(minorUnits: summary.dailyAverage, currency: summary.currency))")
                        .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                }
            }
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .contentShape(Rectangle())
    }
}

// MARK: - Event Tag Report View (独立核算报表详情)

struct EventTagReportView: View {
    @EnvironmentObject private var session: LedgerSession
    let tag: String

    @State private var sharePresented = false
    @State private var selectedDailyDate: String? = nil
    @State private var aggregate: LocalEventTagReportScan.Result?
    @State private var selectedTransaction: LedgerTransaction?
    @State private var window: LocalTransactionWindow.Window?
    @State private var aggregateScope: ReadScope?
    @State private var windowScope: ReadScope?
    @State private var aggregateError: String?
    @State private var windowError: String?
    @State private var windowLoading = false
    @State private var active = false
    @State private var page = 0
    @State private var displayedPage = 0
    @State private var reload = 0
    @State private var export: LocalEventReportExport?
    @State private var exportOwner: LocalEventReportExport?
    @State private var exportTask: Task<Void, Never>?
    @State private var exportID: UUID?
    @State private var exportError: String?

    private struct ReadScope: Equatable {
        let tag: String
        let revision: UUID?
        let invalidation: Int
        let range: LedgerDateRange
        let readable: Bool
        let reload: Int
    }
    private struct ReadRequest: Equatable {
        let scope: ReadScope
        let active: Bool
        let page: Int
    }
    private var scope: ReadScope {
        .init(tag: tag, revision: session.localTransactionPresentationRevision,
            invalidation: session.localGlobalSearchInvalidation, range: session.selectedRange,
            readable: session.phase == .ready && !session.privacyShielded && !session.isRangeLoading
                && !session.isValuationCurrencyLoading && !session.transactionMutationStates.values.contains(.pending),
            reload: reload)
    }
    private var request: ReadRequest { .init(scope: scope, active: active, page: page) }
    private var aggregateRequest: ReadRequest { .init(scope: scope, active: active, page: 0) }
    private var aggregateCurrent: Bool { aggregate != nil && aggregateScope == scope && scope.readable }
    private var windowCurrent: Bool { window != nil && windowScope == scope && scope.readable }
    private var completeCount: Int { session.isLocal ? (aggregate?.summary.transactionCount ?? 0) : report.transactions.count }

    private var allTransactions: [LedgerTransaction] {
        session.visibleTransactions
    }

    private var accountLabels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    private var report: EventTagReport {
        guard session.isLocal else {
            return EventTagCalculator.generateReport(tag: tag, from: allTransactions, accountLabels: accountLabels)
        }
        // Only the row window is partial. Totals, categories and daily rhythm
        // are complete EOF aggregates; no caller exports this as a full report.
        let summary = aggregate?.summary
        return EventTagReport(tag: tag, transactions: windowCurrent ? (window?.transactions ?? []) : [],
            totalExpense: summary?.totalExpense ?? 0, totalIncome: summary?.totalIncome ?? 0,
            netSpend: summary?.netSpend ?? 0, currency: summary?.currency ?? "CNY",
            startDate: summary?.startDate, endDate: summary?.endDate,
            daysCount: summary?.daysCount ?? 0, dailyAverage: summary?.dailyAverage ?? 0,
            categoryBreakdown: aggregate?.categoryBreakdown ?? [], dailySeries: aggregate?.dailySeries ?? [])
    }

    private var groupedTransactions: [(date: String, transactions: [LedgerTransaction])] {
        Dictionary(grouping: report.transactions, by: \.date)
            .map { (date: $0.key, transactions: $0.value) }
            .sorted { $0.date > $1.date }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if session.isLocal, let aggregateError, aggregateCurrent {
                    EventReportInlineNotice(text: String(localized: "事件汇总刷新失败：") + aggregateError, action: String(localized: "重试")) { reload += 1 }
                }
                if !session.isLocal || aggregateCurrent {
                    eventHeroCard
                    if !report.categoryBreakdown.isEmpty { categoryBreakdownCard }
                    if report.dailySeries.count > 1 { dailyRhythmCard }
                } else if let aggregateError {
                    EventReportErrorPanel(title: String(localized: "事件汇总读取失败"), detail: aggregateError, action: String(localized: "重试汇总")) { reload += 1 }
                } else {
                    EventReportLoadingPanel(title: String(localized: "正在核算完整事件…"))
                }
                if session.isLocal {
                    if windowCurrent {
                        transactionsSection
                        paginationControls
                    } else if let windowError {
                        EventReportErrorPanel(title: String(localized: "事件流水读取失败"), detail: windowError, action: String(localized: "重试流水")) { reload += 1 }
                    } else {
                        EventReportLoadingPanel(title: String(localized: "正在读取事件流水…"))
                    }
                } else {
                    transactionsSection
                }
                if let message = exportError {
                    EventReportErrorPanel(title: String(localized: "完整事件文件生成失败"), detail: message, action: String(localized: "关闭")) { exportError = nil }
                }
                if exportID != nil { EventReportLoadingPanel(title: String(localized: "正在生成完整事件文件…")) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(BalancedPalette.page)
        .navigationTitle("#\(tag)")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if session.isLocal {
                    Menu {
                        Button("导出完整 Markdown 文件", action: prepareExport)
                            .disabled(exportID != nil || !scope.readable)
                        Button("图片与剪贴板导出") { sharePresented = true }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .accessibilityIdentifier("event-report-export-menu")
                    .disabled(!scope.readable)
                } else {
                    Button { sharePresented = true } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
            }
        }
        .sheet(isPresented: $sharePresented) {
            // Totals and category shares always come from the complete aggregate.
            // The local transaction list is a bounded window, so the sheet labels
            // it as a preview and points at the complete Markdown file export.
            EventReportShareSheet(report: report, accountLabels: accountLabels,
                completeTransactionCount: session.isLocal ? aggregate?.summary.transactionCount : nil)
                .ledgerPrivacyProtectedSheet()
        }
        .sheet(item: $export, onDismiss: cancelExport) { value in
            NavigationStack {
                VStack(spacing: 16) {
                    Text("完整事件 Markdown").font(.headline)
                    Text("共 \(value.count) 笔流水，包含全部分类与核算结果。")
                    ShareLink(item: value.url) { Label("分享完整文件", systemImage: "square.and.arrow.up") }
                        .accessibilityIdentifier("event-report-file-share")
                }
                .padding()
                .navigationTitle("事件文件导出")
                .terminalNativeChrome()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { export = nil } } }
            }
            .ledgerPrivacyProtectedSheet()
        }
        .navigationDestination(isPresented: Binding(
            get: { selectedTransaction != nil },
            set: { if !$0 { selectedTransaction = nil } }
        )) {
            if let selectedTransaction { TransactionDetailView(transaction: selectedTransaction) }
        }
        .task(id: aggregateRequest) { if session.isLocal { await loadAggregate() } }
        .task(id: request) { if session.isLocal { await loadWindow() } }
        .onAppear { active = true }
        .onDisappear {
            active = false
            if export == nil { cancelExport() }
        }
        .onChange(of: scope) { _, value in
            cancelExport()
            if !value.readable {
                aggregate = nil; window = nil; aggregateScope = nil; windowScope = nil
                sharePresented = false
            }
        }
        .onChange(of: tag) { _, _ in page = 0; displayedPage = 0; selectedDailyDate = nil }
        .onChange(of: session.selectedRange) { _, _ in page = 0; displayedPage = 0; selectedDailyDate = nil }
        .onChange(of: session.localTransactionPresentationRevision) { _, _ in page = 0; displayedPage = 0 }
    }

    private func loadAggregate() async {
        guard active, scope.readable else { return }
        let key = aggregateRequest
        aggregateError = nil
        do {
            let result = try await session.localEventTagReport(tag)
            guard !Task.isCancelled, key == aggregateRequest, scope.readable else { return }
            aggregate = result; aggregateScope = key.scope
        } catch {
            if !Task.isCancelled, key == aggregateRequest { aggregateError = error.localizedDescription }
        }
    }
    private func loadWindow() async {
        guard active, scope.readable else { return }
        let key = request
        windowLoading = true; windowError = nil
        defer { if key == request { windowLoading = false } }
        do {
            let result = try await session.localEventTagWindow(tag, index: key.page)
            guard !Task.isCancelled, key == request, scope.readable else { return }
            window = result; windowScope = key.scope; displayedPage = key.page
        } catch {
            if !Task.isCancelled, key == request { windowError = error.localizedDescription }
        }
    }
    private func cancelExport() {
        exportID = nil
        exportTask?.cancel(); exportTask = nil
        if let exportOwner { session.discardLocalEventReportExport(exportOwner) }
        exportOwner = nil; export = nil
    }
    private func prepareExport() {
        guard session.isLocal, scope.readable, exportID == nil else { return }
        cancelExport()
        let id = UUID(), captured = scope
        exportID = id; exportError = nil
        exportTask = Task { @MainActor in
            defer { if exportID == id { exportID = nil; exportTask = nil } }
            do {
                let result = try await session.prepareLocalEventReportExport(tag)
                guard !Task.isCancelled, exportID == id, captured == scope else {
                    session.discardLocalEventReportExport(result); return
                }
                exportOwner = result; export = result
            } catch {
                if !Task.isCancelled, exportID == id { exportError = error.localizedDescription }
            }
        }
    }

    private var paginationControls: some View {
        HStack {
            Button("上一页") {
                let target = max(0, displayedPage - 1)
                if page == target { reload += 1 } else { page = target }
            }.disabled(displayedPage == 0 || windowLoading)
            Spacer()
            Text("第 \(displayedPage + 1) 页").font(.footnote)
                .accessibilityIdentifier("event-report-page")
            Spacer()
            Button("下一页") {
                let target = displayedPage + 1
                if page == target { reload += 1 } else { page = target }
            }.disabled(window?.isComplete != false || windowLoading)
        }
    }

    private var eventHeroCard: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.isLocal ? "事件独立核算 · 全部时间" : "事件独立核算")
                        .ledgerScaledFont(size: LedgerType.note, weight: .semibold)
                        .foregroundStyle(BalancedPalette.secondary)
                    Text("#" + tag)
                        .ledgerScaledFont(size: LedgerType.title, weight: .semibold)
                        .foregroundStyle(BalancedPalette.ink)
                }
                Spacer()
                Text("\(completeCount) 笔流水")
                    .accessibilityIdentifier("event-report-count")
                    .font(.system(size: LedgerType.note, weight: .semibold).monospacedDigit())
                    .foregroundStyle(BalancedPalette.ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(BalancedPalette.ink.opacity(0.12), in: RoundedRectangle(cornerRadius: LedgerRadius.sm))
            }

            VStack(spacing: 4) {
                Text("净支出金额")
                    .ledgerScaledFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.secondary)
                AmountLabel(
                    minorUnits: report.netSpend,
                    currency: report.currency,
                    font: .system(size: LedgerType.hero, weight: .semibold).monospacedDigit(),
                    color: BalancedPalette.expense
                )
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)

            Divider()

            // Sub-metrics grid
            HStack(spacing: 0) {
                metricColumn(
                    title: String(localized: "总支出"),
                    value: MoneyText.format(minorUnits: report.totalExpense, currency: report.currency),
                    color: BalancedPalette.expense
                )
                Divider().frame(height: 30)
                metricColumn(
                    title: String(localized: "收入 / 退款"),
                    value: MoneyText.format(minorUnits: report.totalIncome, currency: report.currency),
                    color: BalancedPalette.income
                )
                Divider().frame(height: 30)
                metricColumn(
                    title: String(localized: "日均开销"),
                    value: MoneyText.format(minorUnits: report.dailyAverage, currency: report.currency),
                    color: BalancedPalette.ink
                )
            }

            if let s = report.startDate, let e = report.endDate {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.system(size: 11))
                    Text(s == e ? s : String(localized: "\(s) 至 \(e)"))
                        .font(.system(size: LedgerType.note).monospacedDigit())
                    Text("· 共 \(report.daysCount) 天")
                        .ledgerScaledFont(size: LedgerType.note)
                }
                .foregroundStyle(BalancedPalette.secondary)
                .padding(.top, 2)
            }
        }
        .padding(16)
        .background(BalancedPalette.sunken)
        .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous)
                .stroke(BalancedPalette.edge, lineWidth: 0.8)
        )
    }

    private func metricColumn(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(title)
                .ledgerScaledFont(size: LedgerType.note)
                .foregroundStyle(BalancedPalette.secondary)
            Text(value)
                .font(.system(size: LedgerType.note, weight: .semibold).monospacedDigit())
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity)
    }

    private var categoryBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("分类构成占比")
                    .ledgerScaledFont(size: LedgerType.body, weight: .semibold)
                    .foregroundStyle(BalancedPalette.ink)
                Spacer()
                Text("\(report.categoryBreakdown.count) 个分类")
                    .ledgerScaledFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.secondary)
            }

            VStack(spacing: 10) {
                ForEach(report.categoryBreakdown) { cat in
                    VStack(spacing: 5) {
                        HStack {
                            Text(cat.label)
                                .ledgerScaledFont(size: LedgerType.body, weight: .medium)
                                .foregroundStyle(BalancedPalette.ink)
                            Spacer()
                            Text(String(format: "%.1f%%", cat.percentage * 100))
                                .font(.system(size: LedgerType.note, weight: .semibold).monospacedDigit())
                                .foregroundStyle(BalancedPalette.secondary)
                            Text(MoneyText.format(minorUnits: cat.amount, currency: report.currency))
                                .font(.system(size: LedgerType.body, weight: .semibold).monospacedDigit())
                                .foregroundStyle(BalancedPalette.ink)
                        }

                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: LedgerRadius.sm)
                                    .fill(Color(uiColor: .tertiarySystemFill))
                                    .frame(height: 6)
                                RoundedRectangle(cornerRadius: LedgerRadius.sm)
                                    .fill(BalancedPalette.chartAccent)
                                    .frame(width: max(4, proxy.size.width * CGFloat(cat.percentage)), height: 6)
                            }
                        }
                        .frame(height: 6)
                    }
                }
            }
        }
        .padding(16)
        .background(BalancedPalette.sunken)
        .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous)
                .stroke(BalancedPalette.edge, lineWidth: 0.8)
        )
    }

    private var dailyRhythmCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("每日支出节奏")
                    .ledgerScaledFont(size: LedgerType.body, weight: .semibold)
                    .foregroundStyle(BalancedPalette.ink)
                Spacer()
                if let selectedDate = selectedDailyDate,
                   let point = report.dailySeries.first(where: { $0.date == selectedDate }) {
                    Text("\(formatShortDate(selectedDate)) · \(MoneyText.format(minorUnits: point.amount, currency: report.currency))")
                        .font(.system(size: LedgerType.note, weight: .semibold).monospacedDigit())
                        .foregroundStyle(BalancedPalette.ink)
                } else {
                    Text("共 \(report.dailySeries.count) 天有消费")
                        .ledgerScaledFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.secondary)
                }
            }

            Chart(report.dailySeries) { point in
                let isSelected = selectedDailyDate == point.date
                BarMark(
                    x: .value("日期", point.date),
                    y: .value("金额", Double(point.amount) / 100.0)
                )
                .foregroundStyle(
                    isSelected
                        ? BalancedPalette.chartAccent
                        : (selectedDailyDate == nil ? BalancedPalette.chartAccent : BalancedPalette.chartAccent.opacity(0.45))
                )
                .cornerRadius(4)
            }
            .frame(height: 120)
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisValueLabel {
                        if let intVal = value.as(Double.self) {
                            Text("¥\(Int(intVal))")
                                .ledgerScaledFont(size: LedgerType.tiny)
                                .foregroundStyle(BalancedPalette.secondary)
                        }
                    }
                }
            }
            .chartXAxis {
                let tickDates = xAxisLabels(for: report.dailySeries)
                AxisMarks(values: tickDates) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .foregroundStyle(BalancedPalette.rule)
                    AxisTick().foregroundStyle(BalancedPalette.ruleStrong)
                    AxisValueLabel {
                        if let dateStr = value.as(String.self) {
                            Text(formatShortDate(dateStr))
                                .font(.system(size: LedgerType.tiny, weight: .medium).monospacedDigit())
                                .foregroundStyle(BalancedPalette.secondary)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    guard let plotFrame = proxy.plotFrame else { return }
                                    let frame = geometry[plotFrame]
                                    let x = value.location.x - frame.minX
                                    guard x >= 0, x <= frame.width,
                                          let dateStr: String = proxy.value(atX: x) else { return }
                                    selectedDailyDate = dateStr
                                }
                        )
                }
            }
        }
        .padding(16)
        .background(BalancedPalette.sunken)
        .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous)
                .stroke(BalancedPalette.edge, lineWidth: 0.8)
        )
    }

    private func xAxisLabels(for points: [EventTagDailyPoint]) -> [String] {
        guard !points.isEmpty else { return [] }
        if points.count <= 5 {
            return points.map(\.date)
        }
        let count = 5
        let last = Double(points.count - 1)
        var selected: [String] = []
        for offset in 0..<count {
            let index = Int((Double(offset) * last / Double(count - 1)).rounded())
            let date = points[index].date
            if !selected.contains(date) {
                selected.append(date)
            }
        }
        return selected
    }

    private func formatShortDate(_ dateStr: String) -> String {
        let parts = dateStr.split(separator: "-")
        if parts.count == 3 {
            let m = Int(parts[1]) ?? 0
            let d = Int(parts[2]) ?? 0
            return "\(m)/\(d)"
        }
        return String(dateStr.suffix(5))
    }

    private var transactionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("交易明细")
                .ledgerScaledFont(size: LedgerType.body, weight: .semibold)
                .foregroundStyle(BalancedPalette.ink)
                .padding(.horizontal, 4)

            VStack(spacing: 8) {
                ForEach(groupedTransactions, id: \.date) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(TransactionDateHeaderFormatter.format(group.date))
                            .ledgerScaledFont(size: LedgerType.note, weight: .semibold)
                            .foregroundStyle(BalancedPalette.secondary)
                            .padding(.horizontal, 8)
                            .padding(.top, 4)

                        VStack(spacing: 0) {
                            ForEach(group.transactions) { tx in
                                Button {
                                    selectedTransaction = tx
                                } label: {
                                    TransactionRow(transaction: tx, accountLabels: accountLabels)
                                }
                                .buttonStyle(.plain)
                                .disabled(session.isLocal && windowLoading)
                                .accessibilityIdentifier("event-report-row-" + tx.id)
                                .padding(.horizontal, 12)

                                if tx.id != group.transactions.last?.id {
                                    Divider().padding(.leading, 62)
                                }
                            }
                        }
                        .background(BalancedPalette.sunken)
                        .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous)
                                .stroke(BalancedPalette.edge, lineWidth: 0.8)
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Event Report Status Components

/// Text action shared by the status rows: Balanced `.link` (ink-2 text over a
/// 1px strong rule), never an accent-coloured button.
private struct EventReportLink: View {
    let title: String
    let perform: () -> Void

    var body: some View {
        Button(action: perform) {
            Text(title).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.secondary)
                .padding(.bottom, 2)
                .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One stable loading row. A plain inline `ProgressView` sat above the scroll
/// content and shifted layout as it appeared, disappeared and duplicated.
struct EventReportLoadingPanel: View {
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).tint(BalancedPalette.meta)
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .frame(minHeight: 44)
        .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }
}

/// Inline retry affordance for a stale-but-usable aggregate.
struct EventReportInlineNotice: View {
    let text: String
    var action: String? = nil
    var perform: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let action, let perform { EventReportLink(title: action, perform: perform) }
        }
        .padding(.vertical, 6)
    }
}

/// Error row: title, detail and a retry link. No status colour or card.
struct EventReportErrorPanel: View {
    let title: String
    let detail: String
    let action: String
    let perform: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
            Text(detail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
            EventReportLink(title: action, perform: perform)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 14)
        .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
    }
}

// MARK: - Event Report Share Sheet

struct EventReportShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    let report: EventTagReport
    let accountLabels: [String: String]
    /// Complete all-history transaction count. The local `report.transactions`
    /// array is only the first bounded page, so the preview must say so.
    var completeTransactionCount: Int? = nil

    @State private var renderedImage: UIImage?
    @State private var isRendering = false
    @State private var copiedFeedback = false

    private var previewIsPartial: Bool {
        guard let completeTransactionCount else { return false }
        return completeTransactionCount > report.transactions.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Export Card Preview
                    EventReportShareCard(report: report, accountLabels: accountLabels)
                        .padding(16)

                    if previewIsPartial, let completeTransactionCount {
                        EventReportInlineNotice(
                            text: String(localized: "长图与文本仅含前 \(report.transactions.count) 笔，共 \(completeTransactionCount) 笔。完整清单请用「导出完整 Markdown 文件」。"))
                            .padding(.horizontal, 16)
                    }

                    // Action buttons
                    VStack(spacing: 10) {
                        Button {
                            renderAndShare()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "square.and.arrow.up")
                                Text(previewIsPartial ? "分享 / 保存结算单长图（前 \(report.transactions.count) 笔）" : "分享 / 保存结算单长图")
                            }
                            .font(.system(size: LedgerType.body, weight: .semibold))
                            .foregroundStyle(BalancedPalette.onFill)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(BalancedPalette.fill, in: RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
                        }
                        .buttonStyle(PressScaleButtonStyle())

                        Button {
                            copyMarkdown()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                                Text(copiedFeedback ? "已复制文本明细" : (previewIsPartial ? "复制 Markdown 预览清单" : "复制 Markdown 文本清单"))
                            }
                            .font(.system(size: LedgerType.body, weight: .medium))
                            .foregroundStyle(BalancedPalette.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
            .background(BalancedPalette.page)
            .navigationTitle("事件核算单导出")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    @MainActor
    private func renderAndShare() {
        let card = EventReportShareCard(report: report, accountLabels: accountLabels)
            .frame(width: 380)
            .background(Color(uiColor: .systemBackground))
        let renderer = ImageRenderer(content: card)
        renderer.scale = UIScreen.main.scale
        if let uiImage = renderer.uiImage {
            let activityVC = UIActivityViewController(activityItems: [uiImage], applicationActivities: nil)
            if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
               let rootVC = windowScene.windows.first?.rootViewController {
                var topVC = rootVC
                while let presented = topVC.presentedViewController {
                    topVC = presented
                }
                topVC.present(activityVC, animated: true)
            }
        }
    }

    private func copyMarkdown() {
        var lines: [String] = []
        lines.append(String(localized: "# 事件核算报告：#\(report.tag)"))
        if let s = report.startDate, let e = report.endDate {
            lines.append(String(localized: "时间跨度：\(s) ~ \(e)（共 \(report.daysCount) 天）"))
        }
        lines.append(String(localized: "净支出：\(MoneyText.format(minorUnits: report.netSpend, currency: report.currency))"))
        lines.append(String(localized: "总支出：\(MoneyText.format(minorUnits: report.totalExpense, currency: report.currency))，收入/退款：\(MoneyText.format(minorUnits: report.totalIncome, currency: report.currency))"))
        lines.append(String(localized: "日均消费：\(MoneyText.format(minorUnits: report.dailyAverage, currency: report.currency))"))
        lines.append("")
        lines.append(String(localized: "## 分类支出"))
        for cat in report.categoryBreakdown {
            lines.append(String(localized: "- \(cat.label)：\(MoneyText.format(minorUnits: cat.amount, currency: report.currency)) (\(String(format: "%.1f%%", cat.percentage * 100)))"))
        }
        lines.append("")
        lines.append(String(localized: "## 交易清单 (\(report.transactions.count) 笔)"))
        for tx in report.transactions {
            let p = TransactionPresentation(transaction: tx)
            lines.append("- \(tx.date) | \(p.title) | \(amountPrefix(p.kind))\(MoneyText.format(minorUnits: p.minorUnits, currency: p.currency))")
        }

        UIPasteboard.general.string = lines.joined(separator: "\n")
        copiedFeedback = true
        LedgerFeedback.success()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            copiedFeedback = false
        }
    }
}

// MARK: - Event Report Share Card (结算长图卡片)

struct EventReportShareCard: View {
    let report: EventTagReport
    let accountLabels: [String: String]

    var body: some View {
        VStack(spacing: 0) {
            // Receipt Header Notch
            VStack(spacing: 12) {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "tag.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(BalancedPalette.ink)
                        Text("#" + report.tag)
                            .ledgerScaledFont(size: LedgerType.body, weight: .semibold)
                            .foregroundStyle(BalancedPalette.ink)
                    }
                    Spacer()
                    Text("事件财务结算单")
                        .ledgerScaledFont(size: LedgerType.note, weight: .medium)
                        .foregroundStyle(BalancedPalette.secondary)
                }

                VStack(spacing: 4) {
                    Text("结算总支出")
                        .ledgerScaledFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.secondary)
                    AmountLabel(
                        minorUnits: report.netSpend,
                        currency: report.currency,
                        font: .system(size: LedgerType.hero, weight: .semibold).monospacedDigit(),
                        color: BalancedPalette.expense
                    )
                }
                .padding(.vertical, 4)

                // Date & Days
                if let s = report.startDate, let e = report.endDate {
                    Text(s == e ? s : String(localized: "\(s) 至 \(e) · 共 \(report.daysCount) 天 · 日均 \(MoneyText.format(minorUnits: report.dailyAverage, currency: report.currency))"))
                        .font(.system(size: LedgerType.note).monospacedDigit())
                        .foregroundStyle(BalancedPalette.secondary)
                }
            }
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            // Receipt Jagged Divider
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 0.8)

            // Category Breakdown Section
            if !report.categoryBreakdown.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("分类构成")
                        .ledgerScaledFont(size: LedgerType.note, weight: .semibold)
                        .foregroundStyle(BalancedPalette.secondary)

                    ForEach(Array(report.categoryBreakdown.prefix(5))) { cat in
                        HStack {
                            Text(cat.label)
                                .ledgerScaledFont(size: LedgerType.note, weight: .medium)
                                .foregroundStyle(BalancedPalette.ink)
                            Spacer()
                            Text(String(format: "%.1f%%", cat.percentage * 100))
                                .font(.system(size: LedgerType.note, weight: .semibold).monospacedDigit())
                                .foregroundStyle(BalancedPalette.secondary)
                            Text(MoneyText.format(minorUnits: cat.amount, currency: report.currency))
                                .font(.system(size: LedgerType.note, weight: .semibold).monospacedDigit())
                                .foregroundStyle(BalancedPalette.ink)
                        }
                    }
                }
                .padding(18)
                .background(Color(uiColor: .secondarySystemGroupedBackground))

                Rectangle()
                    .fill(Color(uiColor: .separator))
                    .frame(height: 0.8)
            }

            // Key Transactions Preview
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("精选流水")
                        .ledgerScaledFont(size: LedgerType.note, weight: .semibold)
                        .foregroundStyle(BalancedPalette.secondary)
                    Spacer()
                    Text("共 \(report.transactions.count) 笔")
                        .ledgerScaledFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.secondary)
                }

                ForEach(Array(report.transactions.prefix(6))) { tx in
                    let p = TransactionPresentation(transaction: tx)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.title)
                                .ledgerScaledFont(size: LedgerType.note, weight: .medium)
                                .foregroundStyle(BalancedPalette.ink)
                                .lineLimit(1)
                            Text(tx.date)
                                .ledgerScaledFont(size: LedgerType.note)
                                .foregroundStyle(BalancedPalette.secondary)
                        }
                        Spacer()
                        AmountLabel(
                            minorUnits: p.minorUnits,
                            currency: p.currency,
                            prefix: amountPrefix(p.kind),
                            font: .system(size: LedgerType.note, weight: .semibold).monospacedDigit(),
                            color: amountColor(p.kind)
                        )
                    }
                }
            }
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            // Footer
            VStack(spacing: 4) {
                Rectangle()
                    .fill(Color(uiColor: .separator))
                    .frame(height: 0.8)
                HStack {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 10))
                        Text("Beancount Ledger Web")
                            .ledgerScaledFont(size: LedgerType.note, weight: .medium)
                    }
                    .foregroundStyle(BalancedPalette.secondary)
                    Spacer()
                    Text(Date().formatted(.dateTime.year().month().day()))
                        .ledgerScaledFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.secondary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground))
        }
        .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous)
                .stroke(BalancedPalette.edge, lineWidth: 1)
        )

    }
}
