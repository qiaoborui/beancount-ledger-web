import Charts
import SwiftUI

/// Design batch 1, 收支分析 (b05 light · 月度收支, b06 dark · 分类与商户). KPI
/// grid, two charts with ink/--out opposed colours, category tables with a
/// share column, and the largest expenses under 最大几笔 — the mock's prose
/// insights ("本月支出低于前三月均值…") have no backing data source.
struct TerminalIncomeExpenseReport: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.ledgerReadableContentWidth) private var contentWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let data: LedgerIncomeExpenseAnalysis
    let refresh: () async -> Void
    @State private var incomeCategories = false
    @State private var showsAllAccounts = false
    @State private var showsMonthlyData = false
    @State private var eventRecords: [LedgerEventRecord] = []
    /// The event whose page is open.
    @State private var opened: String?
    @State private var showsEvents = false

    private var statement: LedgerIncomeStatement { data.statement }
    private var currency: String { statement.valuationCurrency }
    private var visible: Bool { session.amountsVisible }
    private var points: [LedgerCashflowPoint] { data.dashboard.cashflowSeries }
    private var dayCount: Int {
        guard let start = LedgerDateRange.parse(data.dashboard.start), let end = LedgerDateRange.parse(data.dashboard.end) else { return 1 }
        let diff = LedgerDateRange.calendar.dateComponents([.day], from: start, to: end).day ?? 0
        return max(1, diff)
    }
    /// An iPad or a Mac column wide enough for two columns of sections: the KPIs run in one row and the charts grow.
    private var wide: Bool {
        LedgerWideLayout.columns(contentWidth: contentWidth, isPhone: LedgerWideLayout.isPhone) == 2
    }
    private var events: [EventTagSummary] {
        if session.isLocal { return session.localEventTagSummaries ?? [] }
        return EventTagCalculator.summarizeAllTags(from: session.visibleTransactions,
            accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? []))
    }
    private var eventReadKey: String {
        "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)/\(session.isRangeLoading)/\(session.isValuationCurrencyLoading)/\(session.transactionMutationStates.values.contains(.pending))"
    }

    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.page
        style.top = 0
        return style
    }()

    var body: some View {
        LedgerUIFormPage(style: Self.style, identifier: "analysis-content-incomeExpense", refresh: refresh,
                         sections: [LedgerUIFormSection(id: "report", items: items)])
        .modifier(LedgerDocumentPush(value: $opened) { EventTagReportView(tag: $0, barless: true) })
        .navigationDestination(isPresented: $showsEvents) { EventTagListView() }
        .task(id: eventReadKey) {
            guard session.isLocal else { return }
            eventRecords = (try? await session.events().records) ?? []
            await session.loadLocalEventTagSummaries()
        }
    }

    // MARK: Order

    /// b05/b06 order: KPI grid, two charts, 收支分类, 支出商户, 资金来源,
    /// (收入来源 — omitted, see below), 最大几笔, then 事件.
    ///
    /// On a wide iPad or Mac column the sections pair up, charts beside the
    /// breakdown they explain; one column stacks each pair's leading side
    /// first, which is the order above.
    ///
    /// b06 also tables a 收入来源 (deposit accounts income lands in) — the API
    /// exposes only income by category account, not by the destination asset
    /// account, so that table is omitted rather than approximated.
    private var items: [LedgerUIFormItem] {
        let charts = flowParts + netParts, tables = categoryParts + payeeParts + fundingParts
        let totals = LedgerUIFormItem.content(id: "metrics", LedgerUIReportMetrics(metrics: metrics, across: wide ? 4 : 2, insets: margin))
        guard wide else {
            let parts = charts + tables + largestParts + eventParts
            return [totals] + parts.map { LedgerUIFormItem.content(id: $0.id, $0.content) }
        }
        return [
            totals,
            .content(id: "charts", LedgerUIReportColumns(leading: charts, trailing: tables, insets: margin)),
            .content(id: "events", LedgerUIReportColumns(leading: largestParts, trailing: eventParts, insets: margin)),
        ]
    }

    /// The page's own margins, which its hairlines keep to.
    private var margin: NSDirectionalEdgeInsets {
        let side = horizontalSizeClass == .regular ? LedgerLayout.regularPagePadding : 0
        return NSDirectionalEdgeInsets(top: 0, leading: side, bottom: 0, trailing: side)
    }

    /// The same for a section, which two columns are already set in by.
    private var edge: NSDirectionalEdgeInsets { wide ? .zero : margin }

    private func text(_ top: CGFloat, _ bottom: CGFloat) -> NSDirectionalEdgeInsets {
        NSDirectionalEdgeInsets(top: top, leading: edge.leading + LedgerSpace.page, bottom: bottom, trailing: edge.trailing + LedgerSpace.page)
    }

    private func heading(_ id: String, _ title: String, _ aside: String, ruled: Bool = true) -> LedgerUIReportPart {
        LedgerUIReportPart(id, LedgerUIReportHeading(title: title, aside: aside, ruled: ruled, insets: edge))
    }

    private func empty(_ id: String, _ title: String) -> LedgerUIReportPart {
        LedgerUIReportPart(id, LedgerUIFormWords(text: title, insets: text(4, 16)))
    }

    private func money(_ minorUnits: Int, _ currency: String, prefix: String = "") -> String {
        visible ? prefix + MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: false) : "••••••"
    }

    // MARK: KPI grid (`.metrics`)

    private var metrics: [LedgerUIReportMetrics.Metric] {
        let net = statement.netIncome, range = currency + String(localized: " · 所选区间")
        return [
            .init(title: String(localized: "收入"), amount: money(abs(statement.totalIncome), currency), note: range),
            .init(title: String(localized: "支出"), amount: money(abs(statement.totalExpense), currency), note: range),
            .init(title: String(localized: "净结余"), amount: money(abs(net), currency, prefix: net >= 0 ? "+" : "−"),
                  token: net >= 0 ? .income : .expense, note: String(localized: "收入 − 支出")),
            .init(title: String(localized: "日均支出"), amount: money(abs(statement.totalExpense / dayCount), currency),
                  note: String(localized: "\(dayCount) 天")),
        ]
    }

    // MARK: Charts (`.chart`, `.chart-foot`, `.disclose`)

    private var flowParts: [LedgerUIReportPart] {
        let months = points.map(\.month)
        // Beside 收支分类 its rule starts the row as that section's does.
        let head = heading("flow", BalancedBucketAxis.title(months), currency, ruled: wide)
        guard visible else { return [head, masked("flow-hidden", least: 140)] }
        guard !points.isEmpty else { return [head, empty("flow-empty", String(localized: "所选范围暂无趋势数据"))] }
        var parts = [
            head,
            LedgerUIReportPart("flow-chart", LedgerUIReportChart(key: points, height: wide ? 220 : 156, insets: text(4, 8)) {
                AnyView(BalancedCashflowChart(points: $0))
            }),
            LedgerUIReportPart("flow-keys", LedgerUIReportKeys(
                entries: [.init(title: String(localized: "收入"), token: .chartAccent), .init(title: String(localized: "支出"), token: .chartMuted)],
                note: BalancedBucketAxis.footnote(months), insets: edge)),
            LedgerUIReportPart("flow-data", LedgerUIReportLink(
                title: String(localized: "查看数据"), look: .fold(open: showsMonthlyData), insets: edge,
                tap: LedgerUIFormAction { showsMonthlyData.toggle() })),
        ]
        guard showsMonthlyData else { return parts }
        parts += points.map { point in
            LedgerUIReportPart("flow-data-" + point.id, LedgerUIReportLine(
                title: point.month,
                figures: [.init(text: money(point.income, currency, prefix: "+"), size: LedgerType.note),
                          .init(text: money(point.expense, currency, prefix: "−"), token: .expense, size: LedgerType.note)],
                look: .data, insets: edge))
        }
        return parts
    }

    private var netParts: [LedgerUIReportPart] {
        let head = heading("net", String(localized: "净结余趋势"), currency)
        guard visible else { return [head, masked("net-hidden", least: 120)] }
        guard !points.isEmpty else { return [head, empty("net-empty", String(localized: "所选范围暂无趋势数据"))] }
        return [head, LedgerUIReportPart("net-chart", LedgerUIReportChart(key: points, height: wide ? 180 : 136, insets: text(4, 16)) {
            AnyView(BalancedNetChart(points: $0))
        })]
    }

    private func masked(_ id: String, least: CGFloat) -> LedgerUIReportPart {
        LedgerUIReportPart(id, LedgerUIFormWords(text: String(localized: "金额已隐藏"), insets: text(0, 0), least: least, centered: true))
    }

    // MARK: Tables (`.tbl`)

    /// A name, what it came to and its share of the whole.
    private func line(_ id: String, _ title: String, _ amount: Int, share: Double?, look: LedgerUIReportLine.Look = .plain,
                      tap: LedgerUIFormAction<Void>? = nil) -> LedgerUIReportPart {
        var figures = [LedgerUIReportLine.Figure(text: money(amount, currency))]
        if let share {
            // A share is a ratio, so it hides with the amounts.
            let words = !visible ? "—" : look == .total ? "100%" : String(format: "%.1f%%", share * 100)
            figures.append(.init(text: words, token: look == .total ? .secondary : .meta, strong: false, width: 54))
        }
        return LedgerUIReportPart(id, LedgerUIReportLine(title: title, figures: figures, look: look, insets: edge, tap: tap))
    }

    /// 收支分类: the largest categories of one side with their shares, and
    /// 展开全部账户 for that side's whole account tree.
    private var categoryParts: [LedgerUIReportPart] {
        let nodes = incomeCategories ? statement.income : statement.expense
        let total = incomeCategories ? statement.totalIncome : statement.totalExpense
        let rows = categoryRows, accounts = flatten(nodes)
        var parts = [
            heading("categories", String(localized: "收支分类"), currency),
            LedgerUIReportPart("categories-side", LedgerUIReportTabs(
                titles: [String(localized: "支出"), String(localized: "收入")], chosen: incomeCategories ? 1 : 0, insets: edge,
                choose: LedgerUIFormAction { incomeCategories = $0 == 1 })),
        ]
        guard !rows.isEmpty || !nodes.isEmpty else {
            return parts + [empty("categories-empty", incomeCategories ? String(localized: "所选区间暂无收入") : String(localized: "所选区间暂无支出"))]
        }
        if showsAllAccounts {
            let kind: TransactionKindFilter = incomeCategories ? .income : .expense
            parts += accounts.map { node in
                LedgerUIReportPart("account-" + node.id, LedgerUIReportLine(
                    title: node.label, caption: node.account, mono: true, figures: [.init(text: money(node.amount, currency))],
                    indent: CGFloat(min(node.depth, 3)) * 12, insets: edge,
                    tap: LedgerUIFormAction { session.navigateToTransactions(kind: kind, account: node.account) }))
            }
        } else {
            parts += rows
            parts.append(line("categories-total", String(localized: "合计"), total, share: 1, look: .total))
        }
        if showsAllAccounts || accounts.count > rows.count {
            parts.append(LedgerUIReportPart("categories-expand", LedgerUIReportLink(
                title: showsAllAccounts ? String(localized: "收起") : String(localized: "展开全部账户"), look: .words,
                identifier: "analysis-category-expand", insets: edge, tap: LedgerUIFormAction { showsAllAccounts.toggle() })))
        }
        return parts
    }

    private var categoryRows: [LedgerUIReportPart] {
        if incomeCategories {
            return statement.income.sorted { $0.amount > $1.amount }.prefix(5).map { node in
                line("category-" + node.id, node.label, node.amount, share: share(node.amount, total: statement.totalIncome),
                     tap: LedgerUIFormAction { session.navigateToTransactions(kind: .income, account: node.account) })
            }
        }
        return statement.expenseAnalytics.prefix(5).map { item in
            line("category-" + item.id, item.label, item.amount, share: item.share ?? share(item.amount, total: statement.totalExpense),
                 tap: LedgerUIFormAction { session.navigateToTransactions(kind: .expense, account: item.account) })
        }
    }

    private var payeeParts: [LedgerUIReportPart] {
        let head = heading("payees", String(localized: "支出商户"), String(localized: "按金额"))
        guard !statement.topPayees.isEmpty else { return [head, empty("payees-empty", String(localized: "暂无商户数据"))] }
        return [head] + statement.topPayees.prefix(6).map { item in
            line("payee-" + item.id, item.payee, item.amount, share: share(item.amount, total: statement.totalExpense),
                 tap: LedgerUIFormAction { session.navigateToTransactions(query: item.payee) })
        }
    }

    private var fundingParts: [LedgerUIReportPart] {
        let head = heading("funding", String(localized: "资金来源"), String(localized: "支出账户"))
        guard !statement.topPaymentAccounts.isEmpty else { return [head, empty("funding-empty", String(localized: "暂无支出账户数据"))] }
        return [head] + statement.topPaymentAccounts.prefix(6).map { item in
            line("funding-" + item.id, item.label, item.amount, share: share(item.amount, total: statement.totalExpense),
                 tap: LedgerUIFormAction { session.navigateToTransactions(account: item.account) })
        }
    }

    /// The range's largest expenses: what the dashboard calls anomalies is its
    /// expense postings by amount.
    private var largestParts: [LedgerUIReportPart] {
        let head = heading("largest", String(localized: "最大几笔"), String(localized: "按金额")), largest = data.dashboard.anomalies
        guard !largest.isEmpty else { return [head, empty("largest-empty", String(localized: "所选区间暂无支出"))] }
        return [head] + largest.prefix(6).enumerated().map { index, item in
            LedgerUIReportPart("largest-\(index)", LedgerUIReportLine(
                title: item.payee.isEmpty ? item.narration : item.payee, caption: item.date + " · " + money(item.amount, data.dashboard.currency),
                figures: [], pad: 14, least: 52, insets: edge,
                tap: LedgerUIFormAction { session.navigateToTransactions(account: item.account) }))
        }
    }

    // MARK: 事件

    /// The last few events, each opening its page, and the way to all of them.
    private var eventParts: [LedgerUIReportPart] {
        let catalog = LedgerEventCatalog(summaries: events, records: session.localEvents?.records ?? eventRecords, preferredCurrency: currency)
        var parts = [heading("events", String(localized: "事件"), String(localized: "独立核算"))]
        if session.isLocal, let error = session.localEventTagSummaryError {
            parts.append(LedgerUIReportPart("events-error", LedgerUIFormWords(text: error, insets: text(0, 0))))
            parts.append(LedgerUIReportPart("events-retry", LedgerUIReportLink(
                title: String(localized: "重试事件汇总"), look: .words, insets: edge,
                tap: LedgerUIFormAction { Task { await session.loadLocalEventTagSummaries(force: true) } })))
        } else if session.isLocal && session.localEventTagSummaries == nil {
            parts.append(LedgerUIReportPart("events-loading", LedgerUIReportLoading(title: String(localized: "正在统计事件…"), insets: text(12, 12))))
        } else if catalog.events.isEmpty {
            parts.append(empty("events-empty", String(localized: "还没有事件")))
        }
        let today = LedgerDateRange.today(now: session.now)
        parts += catalog.events.prefix(3).map { event -> LedgerUIReportPart in
            let row = LedgerUIEventRow(event, currency: currency, today: today, visible: visible, chosen: false,
                                       large: dynamicTypeSize.isAccessibilitySize) { opened = event.tag }
            return LedgerUIReportPart("event-" + event.id, LedgerUIReportInset(part: LedgerUIReportPart("row", row), insets: edge))
        }
        parts.append(LedgerUIReportPart("events-all", LedgerUIReportLink(
            title: String(localized: "查看全部事件"), look: .onward, identifier: "analysis-all-events", insets: edge,
            tap: LedgerUIFormAction { showsEvents = true })))
        return parts
    }

    // MARK: Helpers

    private func share(_ amount: Int, total: Int) -> Double? {
        guard total > 0 else { return nil }
        return Double(amount) / Double(total)
    }

    private func flatten(_ nodes: [LedgerIncomeNode]) -> [LedgerIncomeNode] {
        nodes.flatMap { [$0] + flatten($0.children) }
    }
}

/// 收入 and 支出 beside each other for each stretch of the range.
private struct BalancedCashflowChart: View {
    let points: [LedgerCashflowPoint]

    var body: some View {
        Chart(points) { point in
            BarMark(x: .value("月份", point.month), y: .value("收入", Double(point.income) / 100))
                .position(by: .value("类别", "收入")).foregroundStyle(BalancedPalette.chartAccent)
            BarMark(x: .value("月份", point.month), y: .value("支出", Double(point.expense) / 100))
                .position(by: .value("类别", "支出")).foregroundStyle(BalancedPalette.chartMuted)
        }
        .chartYAxis { BalancedBucketAxis.amounts }
        .chartXAxis { BalancedBucketAxis.marks(for: points.map(\.month)) }
        .chartLegend(.hidden)
        .accessibilityLabel(BalancedBucketAxis.title(points.map(\.month))).accessibilityIdentifier("balanced-cashflow-chart")
    }
}

/// What was left over, stretch by stretch.
private struct BalancedNetChart: View {
    let points: [LedgerCashflowPoint]

    var body: some View {
        Chart(points) { point in
            LineMark(x: .value("月份", point.month), y: .value("净结余", Double(point.net) / 100))
                .foregroundStyle(BalancedPalette.chartAccent).lineStyle(StrokeStyle(lineWidth: 1.6))
            PointMark(x: .value("月份", point.month), y: .value("净结余", Double(point.net) / 100))
                .foregroundStyle(BalancedPalette.chartAccent).symbolSize(16)
        }
        .chartYAxis { BalancedBucketAxis.amounts }
        .chartXAxis { BalancedBucketAxis.marks(for: points.map(\.month)) }
        .chartLegend(.hidden)
        .accessibilityLabel("净结余趋势").accessibilityIdentifier("balanced-net-chart")
    }
}

/// Axis for the income/expense series. The server buckets by day (≤45
/// days, "08-01"), week ("08-01~08-07"), month ("2026-08") or quarter
/// ("2026-Q1"). `.automatic` printed every daily "08-01" label in the system
/// face or dropped arbitrary months. Labels now thin to an even stride and
/// read "8/1", "8月" or "26 Q1", with the year at January or where the range
/// starts in another year.
@MainActor
extension BalancedBucketAxis {
    /// A few amounts beside the plot, in short.
    @AxisContentBuilder
    static var amounts: some AxisContent {
        AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
            AxisGridLine().foregroundStyle(BalancedPalette.rule)
            AxisValueLabel {
                if let amount = value.as(Double.self) {
                    Text(amount.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(LedgerLocale.current)))
                        .balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta)
                }
            }
        }
    }

    @AxisContentBuilder
    static func marks(for labels: [String]) -> some AxisContent {
        let shown = labelled(labels)
        let years = Set(labels.compactMap { $0.split(separator: "-").first }.filter { $0.count == 4 })
        // A category axis ignores an explicit `values:` list and labels every
        // bucket, so unlabelled buckets render an empty label instead.
        AxisMarks { value in
            AxisValueLabel(centered: true, collisionResolution: .disabled) {
                if let raw = value.as(String.self), shown.contains(raw) {
                    Text(label(raw, showsYear: years.count > 1 && raw == shown.first))
                        .balancedFont(size: LedgerType.tiny).monospacedDigit()
                        .foregroundStyle(BalancedPalette.secondary).fixedSize()
                }
            }
        }
    }
}
