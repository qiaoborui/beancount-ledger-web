import Charts
import SwiftUI

/// `.sechead` — plain 15/600 heading with a right-aligned aside, no numbered
/// prefix. A private copy of `OverviewView`'s section head (that one stays
/// file-private there) so this report can stay self-contained.
@MainActor
private func balancedSechead(_ title: String, aside: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 14) {
        Text(title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
        Spacer(minLength: 0)
        Text(aside).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
    }.padding(EdgeInsets(top: 26, leading: 20, bottom: 10, trailing: 20))
}

/// `.metric` cell: label, 22/500 tabular value, sub caption. Two per row with
/// a shared rule grid, matching `.metrics` / `.metric` in styles.css.
private struct BalancedAnalysisMetric: View {
    @EnvironmentObject private var session: LedgerSession
    let title: String
    let minorUnits: Int
    let currency: String
    var prefix = ""
    var color: Color = BalancedPalette.ink
    var sub = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Text(session.amountsVisible ? prefix + MoneyText.format(minorUnits: abs(minorUnits), currency: currency, showsCurrency: false) : "••••••")
                .font(BalancedWeight.medium.font(size: LedgerType.title, relativeTo: .title2))
                .tracking(-0.44).monospacedDigit().foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
            Text(sub).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
        }
        .padding(EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// `.tbl` — a category/payee/account table: right-aligned `.amt` at 500
/// weight, a fixed-width `.share` column, an optional totals row in `--sunken`.
private struct BalancedAnalysisTable: View {
    @EnvironmentObject private var session: LedgerSession
    struct Row: Identifiable { let id: String; let label: String; let detail: String; let minorUnits: Int; let share: Double?; var action: (() -> Void)? = nil }
    let rows: [Row]
    let currency: String
    var total: (label: String, minorUnits: Int)? = nil

    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                let content = HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.label).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(amountText(row.minorUnits))
                        .balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit().foregroundStyle(BalancedPalette.ink).lineLimit(1)
                    if let share = row.share {
                        Text(session.amountsVisible ? String(format: "%.1f%%", share * 100) : "—")
                            .balancedFont(size: LedgerType.body).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                            .frame(width: 54, alignment: .trailing)
                    }
                }
                .padding(EdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20))
                .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
                .contentShape(Rectangle())
                if let action = row.action {
                    Button(action: action) { content }.buttonStyle(.plain)
                } else { content }
            }
            if let total {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(total.label).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                    Spacer(minLength: 8)
                    Text(amountText(total.minorUnits)).balancedFont(size: LedgerType.body, weight: .semibold).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                    // Same as each row: the share column is a ratio, so it hides with the amounts.
                    Text(session.amountsVisible ? "100%" : "—").balancedFont(size: LedgerType.body, weight: .semibold).monospacedDigit().foregroundStyle(BalancedPalette.secondary)
                        .frame(width: 54, alignment: .trailing)
                }
                .padding(EdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20))
                .background(BalancedPalette.sunken)
            }
        }
    }

    private func amountText(_ minorUnits: Int) -> String {
        session.amountsVisible ? MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: false) : "••••••"
    }
}

/// Design batch 1, 收支分析 (b05 light · 月度收支, b06 dark · 分类与商户). KPI
/// grid, two charts with ink/--out opposed colours, category tables with a
/// share column, and the largest expenses under 最大几笔 — the mock's prose
/// insights ("本月支出低于前三月均值…") have no backing data source.
struct TerminalIncomeExpenseReport: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.ledgerReadableContentWidth) private var contentWidth
    let data: LedgerIncomeExpenseAnalysis
    @State private var incomeCategories = false
    @State private var showsAllAccounts = false
    @State private var showsMonthlyData = false
    @State private var eventRecords: [LedgerEventRecord] = []

    private var statement: LedgerIncomeStatement { data.statement }
    private var currency: String { statement.valuationCurrency }
    private var dayCount: Int {
        guard let start = LedgerDateRange.parse(data.dashboard.start), let end = LedgerDateRange.parse(data.dashboard.end) else { return 1 }
        let diff = LedgerDateRange.calendar.dateComponents([.day], from: start, to: end).day ?? 0
        return max(1, diff)
    }
    private var dailyAverageExpense: Int { statement.totalExpense / dayCount }
    /// An iPad or a Mac column wide enough for two columns of sections
    /// (`LedgerWideColumns`): the KPIs run in one row and the charts grow.
    private var wide: Bool {
        LedgerWideLayout.columns(contentWidth: contentWidth, isPhone: LedgerWideLayout.isPhone) == 2
    }
    private var netColor: Color { statement.netIncome >= 0 ? BalancedPalette.income : BalancedPalette.expense }
    private var netPrefix: String { statement.netIncome >= 0 ? "+" : "−" }
    private var events: [EventTagSummary] {
        if session.isLocal { return session.localEventTagSummaries ?? [] }
        return EventTagCalculator.summarizeAllTags(from: session.visibleTransactions,
            accountLabels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? []))
    }
    private var eventReadKey: String {
        "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)/\(session.isRangeLoading)/\(session.isValuationCurrencyLoading)/\(session.transactionMutationStates.values.contains(.pending))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // b05/b06 order: KPI grid, two charts, 收支分类, 支出商户, 资金来源,
            // (收入来源 — omitted, see below), 最大几笔, then 事件.
            //
            // On a wide iPad or Mac column the sections pair up, charts beside
            // the breakdown they explain; one column stacks each pair's
            // leading side first, which is the order above.
            metricsGrid
            LedgerWideColumns(spacing: 8) {
                monthlyChart
                netTrendChart
            } trailing: {
                categorySection
                payeesSection
                fundingSection
            }
            // b06 also tables a 收入来源 (deposit accounts income lands in) —
            // the API exposes only income by category account, not by the
            // destination asset account, so that table is omitted rather than
            // approximated.
            LedgerWideColumns(spacing: 8) {
                largestSection
            } trailing: {
                eventsSection
            }
        }
        .padding(.horizontal, horizontalSizeClass == .regular ? 0 : -20)
        .task(id: eventReadKey) {
            guard session.isLocal else { return }
            eventRecords = (try? await session.events().records) ?? []
            await session.loadLocalEventTagSummaries()
        }
    }

    // MARK: KPI grid (`.metrics`)

    @ViewBuilder private var metricsGrid: some View {
        if wide {
            // One row of four, the way a desktop report reads its totals.
            HStack(spacing: 0) {
                BalancedAnalysisMetric(title: String(localized: "收入"), minorUnits: statement.totalIncome, currency: currency, sub: currency + String(localized: " · 所选区间"))
                    .overlay(alignment: .trailing) { BalancedPalette.rule.frame(width: 1) }
                BalancedAnalysisMetric(title: String(localized: "支出"), minorUnits: statement.totalExpense, currency: currency, sub: currency + String(localized: " · 所选区间"))
                    .overlay(alignment: .trailing) { BalancedPalette.rule.frame(width: 1) }
                BalancedAnalysisMetric(title: String(localized: "净结余"), minorUnits: statement.netIncome, currency: currency, prefix: netPrefix, color: netColor, sub: String(localized: "收入 − 支出"))
                    .overlay(alignment: .trailing) { BalancedPalette.rule.frame(width: 1) }
                BalancedAnalysisMetric(title: String(localized: "日均支出"), minorUnits: dailyAverageExpense, currency: currency, sub: String(localized: "\(dayCount) 天"))
            }
            .fixedSize(horizontal: false, vertical: true)
            .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
        } else {
            compactMetricsGrid
        }
    }

    private var compactMetricsGrid: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                BalancedAnalysisMetric(title: String(localized: "收入"), minorUnits: statement.totalIncome, currency: currency, sub: currency + String(localized: " · 所选区间"))
                    .overlay(alignment: .trailing) { BalancedPalette.rule.frame(width: 1) }
                BalancedAnalysisMetric(title: String(localized: "支出"), minorUnits: statement.totalExpense, currency: currency, sub: currency + String(localized: " · 所选区间"))
            }.overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
            HStack(spacing: 0) {
                BalancedAnalysisMetric(title: String(localized: "净结余"), minorUnits: statement.netIncome, currency: currency, prefix: netPrefix, color: netColor, sub: String(localized: "收入 − 支出"))
                    .overlay(alignment: .trailing) { BalancedPalette.rule.frame(width: 1) }
                BalancedAnalysisMetric(title: String(localized: "日均支出"), minorUnits: dailyAverageExpense, currency: currency, sub: String(localized: "\(dayCount) 天"))
            }
        }
        .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
    }

    // MARK: Charts (`.chart`, `.chart-foot`, `.disclose`)

    private var monthlyChart: some View {
        let points = data.dashboard.cashflowSeries
        return VStack(alignment: .leading, spacing: 0) {
            balancedSechead(BalancedBucketAxis.title(points.map(\.month)), aside: currency)
            if !session.amountsVisible {
                Text("金额已隐藏").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).frame(maxWidth: .infinity, minHeight: 140)
            } else if points.isEmpty {
                Text("所选范围暂无趋势数据").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .padding(EdgeInsets(top: 4, leading: 20, bottom: 16, trailing: 20))
            } else {
                Chart(points) { point in
                    BarMark(x: .value("月份", point.month), y: .value("收入", Double(point.income) / 100))
                        .position(by: .value("类别", "收入")).foregroundStyle(BalancedPalette.chartAccent)
                    BarMark(x: .value("月份", point.month), y: .value("支出", Double(point.expense) / 100))
                        .position(by: .value("类别", "支出")).foregroundStyle(BalancedPalette.chartMuted)
                }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(BalancedPalette.rule)
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text(amount.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(LedgerLocale.current)))
                                .balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                } }
                .chartXAxis { BalancedBucketAxis.marks(for: points.map(\.month)) }
                .chartLegend(.hidden)
                .frame(height: wide ? 220 : 156)
                .padding(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                .accessibilityLabel(BalancedBucketAxis.title(points.map(\.month))).accessibilityIdentifier("balanced-cashflow-chart")
                HStack(spacing: 20) {
                    legendKey(String(localized: "收入"), color: BalancedPalette.chartAccent)
                    legendKey(String(localized: "支出"), color: BalancedPalette.chartMuted)
                }.padding(EdgeInsets(top: 10, leading: 20, bottom: 6, trailing: 20))
                Text(BalancedBucketAxis.footnote(points.map(\.month))).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .padding(EdgeInsets(top: 0, leading: 20, bottom: 4, trailing: 20))
                Button { showsMonthlyData.toggle() } label: {
                    HStack {
                        Text("查看数据").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(BalancedPalette.edge)
                            .rotationEffect(.degrees(showsMonthlyData ? 90 : 0))
                    }
                    .padding(EdgeInsets(top: 13, leading: 20, bottom: 13, trailing: 20)).frame(minHeight: 44)
                    .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(.isButton)
                if showsMonthlyData {
                    ForEach(points) { point in monthlyDataRow(point) }
                }
            }
        }
        // Beside 收支分类 its rule starts the row as that section's does.
        .overlay(alignment: .top) { if wide { BalancedPalette.rule.frame(height: 0.5) } }
    }

    private var netTrendChart: some View {
        let points = data.dashboard.cashflowSeries
        return VStack(alignment: .leading, spacing: 0) {
            balancedSechead(String(localized: "净结余趋势"), aside: currency)
            if !session.amountsVisible {
                Text("金额已隐藏").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).frame(maxWidth: .infinity, minHeight: 120)
            } else if points.isEmpty {
                Text("所选范围暂无趋势数据").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .padding(EdgeInsets(top: 4, leading: 20, bottom: 16, trailing: 20))
            } else {
                Chart(points) { point in
                    LineMark(x: .value("月份", point.month), y: .value("净结余", Double(point.net) / 100))
                        .foregroundStyle(BalancedPalette.chartAccent).lineStyle(StrokeStyle(lineWidth: 1.6))
                    PointMark(x: .value("月份", point.month), y: .value("净结余", Double(point.net) / 100))
                        .foregroundStyle(BalancedPalette.chartAccent).symbolSize(16)
                }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(BalancedPalette.rule)
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text(amount.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(LedgerLocale.current)))
                                .balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                } }
                .chartXAxis { BalancedBucketAxis.marks(for: points.map(\.month)) }
                .chartLegend(.hidden)
                .frame(height: wide ? 180 : 136)
                .padding(EdgeInsets(top: 4, leading: 20, bottom: 16, trailing: 20))
                .accessibilityLabel("净结余趋势").accessibilityIdentifier("balanced-net-chart")
            }
        }.overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
    }

    private func legendKey(_ label: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(color).frame(width: 9, height: 9)
            Text(label).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
        }
    }

    private func monthlyDataRow(_ point: LedgerCashflowPoint) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(point.month).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
            Spacer(minLength: 0)
            Text(session.amountsVisible ? "+" + MoneyText.format(minorUnits: point.income, currency: currency, showsCurrency: false) : "••••••")
                .balancedFont(size: LedgerType.note, weight: .medium).monospacedDigit().foregroundStyle(BalancedPalette.ink)
            Text(session.amountsVisible ? "−" + MoneyText.format(minorUnits: point.expense, currency: currency, showsCurrency: false) : "••••••")
                .balancedFont(size: LedgerType.note, weight: .medium).monospacedDigit().foregroundStyle(BalancedPalette.expense)
        }
        .padding(EdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20))
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
    }

    // MARK: Tables (`.tbl`)

    /// 收支分类: the largest categories of one side with their shares, and
    /// 展开全部账户 for that side's whole account tree.
    private var categorySection: some View {
        let nodes = incomeCategories ? statement.income : statement.expense
        let total = incomeCategories ? statement.totalIncome : statement.totalExpense
        let rows = categoryRows
        return VStack(alignment: .leading, spacing: 0) {
            balancedSechead(String(localized: "收支分类"), aside: currency)
            HStack(spacing: 22) {
                categoryTab(String(localized: "支出"), income: false)
                categoryTab(String(localized: "收入"), income: true)
            }.padding(.horizontal, 20).overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
            if rows.isEmpty && nodes.isEmpty {
                empty(incomeCategories ? String(localized: "所选区间暂无收入") : String(localized: "所选区间暂无支出"))
            } else {
                if showsAllAccounts {
                    accountNodes(nodes, kind: incomeCategories ? .income : .expense)
                } else {
                    BalancedAnalysisTable(rows: rows, currency: currency, total: (String(localized: "合计"), total))
                }
                if showsAllAccounts || flatten(nodes).count > rows.count {
                    Button(showsAllAccounts ? "收起" : "展开全部账户") { showsAllAccounts.toggle() }
                        .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.ink).frame(minHeight: 44)
                        .padding(.horizontal, 20)
                        .accessibilityIdentifier("analysis-category-expand")
                }
            }
        }.overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
    }

    private var categoryRows: [BalancedAnalysisTable.Row] {
        if incomeCategories {
            return statement.income.sorted { $0.amount > $1.amount }.prefix(5).map { node in
                .init(id: node.id, label: node.label, detail: String(localized: "\(node.txCount) 笔"), minorUnits: node.amount,
                    share: share(node.amount, total: statement.totalIncome),
                    action: { session.navigateToTransactions(kind: .income, account: node.account) })
            }
        }
        return statement.expenseAnalytics.prefix(5).map { item in
            .init(id: item.id, label: item.label, detail: String(localized: "\(item.txCount) 笔"), minorUnits: item.amount,
                share: item.share ?? share(item.amount, total: statement.totalExpense),
                action: { session.navigateToTransactions(kind: .expense, account: item.account) })
        }
    }

    private var payeesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            balancedSechead(String(localized: "支出商户"), aside: String(localized: "按金额"))
            if statement.topPayees.isEmpty {
                empty(String(localized: "暂无商户数据"))
            } else {
                BalancedAnalysisTable(rows: statement.topPayees.prefix(6).map { item in
                    .init(id: item.id, label: item.payee, detail: String(localized: "\(item.txCount) 笔"), minorUnits: item.amount, share: share(item.amount, total: statement.totalExpense),
                        action: { session.navigateToTransactions(query: item.payee) })
                }, currency: currency)
            }
        }.overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
    }

    private var fundingSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            balancedSechead(String(localized: "资金来源"), aside: String(localized: "支出账户"))
            if statement.topPaymentAccounts.isEmpty {
                empty(String(localized: "暂无支出账户数据"))
            } else {
                BalancedAnalysisTable(rows: statement.topPaymentAccounts.prefix(6).map { item in
                    .init(id: item.id, label: item.label, detail: String(localized: "\(item.txCount) 笔"), minorUnits: item.amount, share: share(item.amount, total: statement.totalExpense),
                        action: { session.navigateToTransactions(account: item.account) })
                }, currency: currency)
            }
        }.overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
    }

    /// The last few events, each opening its page, and the way to all of them.
    private var eventsSection: some View {
        let catalog = LedgerEventCatalog(summaries: events, records: session.localEvents?.records ?? eventRecords, preferredCurrency: currency)
        return VStack(alignment: .leading, spacing: 0) {
            balancedSechead(String(localized: "事件"), aside: String(localized: "独立核算"))
            if session.isLocal, let error = session.localEventTagSummaryError {
                Text(error).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).padding(.horizontal, 20)
                Button("重试事件汇总") { Task { await session.loadLocalEventTagSummaries(force: true) } }
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.ink).padding(.horizontal, 20).frame(minHeight: 44)
            } else if session.isLocal && session.localEventTagSummaries == nil {
                LedgerLoadingView(title: String(localized: "正在统计事件…")).padding(.horizontal, 20).padding(.vertical, 12)
            } else if catalog.events.isEmpty {
                empty(String(localized: "还没有事件"))
            }
            ForEach(catalog.events.prefix(3)) { event in
                NavigationLink { EventTagReportView(tag: event.tag, barless: true) } label: {
                    LedgerEventRow(event: event, currency: currency, today: LedgerDateRange.today(now: session.now))
                        .padding(.horizontal, 20)
                        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            NavigationLink { EventTagListView() } label: {
                HStack(spacing: LedgerSpace.small) {
                    Text("查看全部事件")
                    Spacer(minLength: 0)
                    LedgerCardChevron()
                }
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.ink).frame(minHeight: 44)
                .padding(.horizontal, 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("analysis-all-events")
        }.overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
    }

    /// The range's largest expenses: what the dashboard calls anomalies is its
    /// expense postings by amount.
    private var largestSection: some View {
        let largest = data.dashboard.anomalies
        return VStack(alignment: .leading, spacing: 0) {
            balancedSechead(String(localized: "最大几笔"), aside: String(localized: "按金额"))
            if largest.isEmpty {
                empty(String(localized: "所选区间暂无支出"))
            } else {
                ForEach(largest.prefix(6)) { item in
                    Button { session.navigateToTransactions(account: item.account) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.payee.isEmpty ? item.narration : item.payee)
                                .balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                            Text(item.date + " · " + (session.amountsVisible ? MoneyText.format(minorUnits: item.amount, currency: data.dashboard.currency, showsCurrency: false) : "••••••"))
                                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20)).frame(minHeight: 52)
                        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
    }

    // MARK: Helpers

    private func share(_ amount: Int, total: Int) -> Double? {
        guard total > 0 else { return nil }
        return Double(amount) / Double(total)
    }
    private func categoryTab(_ label: String, income: Bool) -> some View {
        Button { incomeCategories = income } label: {
            Text(label).balancedFont(size: LedgerType.body, weight: incomeCategories == income ? .semibold : .regular)
                .foregroundStyle(incomeCategories == income ? BalancedPalette.ink : BalancedPalette.meta)
                .frame(minHeight: 44)
                .overlay(alignment: .bottom) {
                    if incomeCategories == income { BalancedPalette.ink.frame(height: 2) }
                }
        }.buttonStyle(.plain).accessibilityAddTraits(incomeCategories == income ? .isSelected : [])
    }
    private func flatten(_ nodes: [LedgerIncomeNode]) -> [LedgerIncomeNode] {
        nodes.flatMap { [$0] + flatten($0.children) }
    }
    private func accountNodes(_ nodes: [LedgerIncomeNode], kind: TransactionKindFilter) -> some View {
        ForEach(flatten(nodes)) { node in
            Button { session.navigateToTransactions(kind: kind, account: node.account) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.label).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                        Text(node.account).balancedMono(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(session.amountsVisible ? MoneyText.format(minorUnits: node.amount, currency: currency, showsCurrency: false) : "••••••")
                        .balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                }
                .padding(EdgeInsets(top: 11, leading: 20 + CGFloat(min(node.depth, 3)) * 12, bottom: 11, trailing: 20))
                .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
    private func empty(_ title: String) -> some View {
        Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            .padding(EdgeInsets(top: 4, leading: 20, bottom: 16, trailing: 20))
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
