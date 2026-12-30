import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var session: LedgerSession
    var isRoot = true

    /// The session publishes far more than the page is drawn from (the
    /// assistant's state, sync, sheets), and every one of those used to work
    /// the page out again, spending categories and rankings included, even
    /// under Pilot. The page is drawn again only when what it shows changes.
    var body: some View {
        OverviewPage(session: session, isRoot: isRoot, inputs: OverviewPage.Inputs(session))
            .equatable()
    }
}

/// Hands on the width the page's chrome leaves, which only a view inside the
/// chrome can read.
private struct OverviewWidth<Content: View>: View {
    @ViewBuilder let content: (CGFloat?) -> Content
    @Environment(\.ledgerReadableContentWidth) private var contentWidth

    var body: some View { content(contentWidth) }
}

private struct OverviewPage: View, Equatable {
    /// Read, not observed: `inputs` says when to draw again.
    let session: LedgerSession
    var isRoot = true
    let inputs: Inputs
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var shelf = LedgerAgentArtifactShelf.shared
    @State private var comparisonDetails: OverviewComparisonDetails?
    @State private var customizing = false
    @State private var trendChoice = LedgerOverviewTrendChoice()
    /// Recurring entries that are due.
    @State private var due = 0
    @State private var budgets: LedgerBudgetOverview?
    /// The latest version of each artifact pinned to the page; nil for one that is gone.
    @State private var artifacts: [String: LedgerAgentArtifactSpec?] = [:]
    @State private var presented: LedgerAgentArtifactSpec?

    /// Everything of the session the page shows.
    struct Inputs: Equatable {
        let generation: Int
        let error: String?
        let entries: [OverviewEntry]
        let isLocal: Bool
        let amountsVisible: Bool
        let range: LedgerDateRange
        let rangeLoading: Bool
        let categoriesError: String?
        let today: String

        @MainActor init(_ session: LedgerSession) {
            generation = session.overviewGeneration
            error = session.errorMessage
            entries = session.overviewEntries
            isLocal = session.isLocal
            amountsVisible = session.amountsVisible
            range = session.selectedRange
            rangeLoading = session.isRangeLoading
            categoriesError = session.localOverviewCategoriesError
            today = LedgerDateRange.today(now: session.now)
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.inputs == rhs.inputs && lhs.isRoot == rhs.isRoot && lhs.session === rhs.session
    }

    /// One item for all of it, so a chart or an artifact keeps what it shows
    /// while it is out of sight.
    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.page
        style.top = 0
        return style
    }()

    var body: some View {
        OverviewWidth { contentWidth in
            LedgerUIFormPage(style: Self.style, identifier: "overview-page",
                             refresh: { [session] in await Task { await session.refresh() }.value },
                             sections: [LedgerUIFormSection(id: "overview", items: items(contentWidth))])
        }
        .ledgerToast(session.errorMessage, onDismiss: session.dismissError)
        .background(BalancedPalette.page)
        .terminalPageChrome(String(localized: "财务概览"), compactTitle: String(localized: "概览"), isRoot: isRoot, showsTimeRange: true,
                            actions: AnyView(HStack(spacing: 0) {
                                customizeButton
                                LedgerQuickEntryButton(accessibilityID: "overview-quick-entry")
                            }),
                            // Wide enough for two columns of sections.
                            readableWidth: LedgerLayout.regularContentWidth,
                            macActions: macActions)
        .task(id: "\(inputs.generation)|\(inputs.today)") {
            guard inputs.isLocal, let snapshot = try? await session.recurringRules() else { return }
            due = LedgerRecurringSchedule.dueRecords(snapshot.rules, today: inputs.today).count
        }
        .task(id: budgetKey) {
            guard budgetKey != nil, let next = try? await session.budget(), !Task.isCancelled else { return }
            budgets = next
        }
        .task(id: "\(shelf.revision)|" + pinned.joined(separator: "|")) { await loadArtifacts() }
        .sheet(item: $comparisonDetails) { details in
            NavigationStack {
                LedgerUIFormPage(style: .rows, sections: comparisonSections(details))
                    .navigationTitle("\(details.title) · 比较口径").terminalNativeChrome()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { comparisonDetails = nil } } }
            }.ledgerPrivacyProtectedSheet()
        }
        .fullScreenCover(isPresented: Binding(get: { presented != nil }, set: { if !$0 { presented = nil } })) {
            if let presented { artifactScreen(presented) }
        }
        .sheet(isPresented: $customizing) {
            OverviewSectionConfigurationView(initialEntries: session.overviewEntries) { entries in
                session.setOverviewEntries(entries)
            }
            .ledgerPrivacyProtectedSheet()
        }
    }

    /// The bar's buttons, in the Mac window's toolbar.
    private var macActions: [LedgerMacToolbarButton] {
        let customize = $customizing
        var buttons = [LedgerMacToolbarButton(id: "overview-customize", symbol: "slider.horizontal.3",
                                              label: String(localized: "自定义首页"), action: {
                                                  LedgerFeedback.light()
                                                  customize.wrappedValue = true
                                              })]
        if session.isLocal, !session.isReadOnlyLedger { buttons.append(.record) }
        return buttons
    }

    private var customizeButton: some View {
        Button {
            LedgerFeedback.light()
            customizing = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(BalancedPalette.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("自定义首页")
        .accessibilityIdentifier("overview-customize")
    }

    // MARK: Order

    /// The page's sections in the order 自定义首页 keeps: one column at most
    /// `readableContentWidth` wide, or, once an iPad or Mac window gives the
    /// page `twoColumnMinWidth`, two columns filled left, right, left… so the
    /// order still reads across and then down. A section with nothing to show
    /// draws nothing in either layout.
    private func items(_ contentWidth: CGFloat?) -> [LedgerUIFormItem] {
        var items: [LedgerUIFormItem] = []
        if inputs.isLocal, due > 0 {
            items.append(.content(id: "due", LedgerUICardRows(items: [.entry(LedgerUICardEntry(
                id: "overview-recurring-due", symbol: "repeat", title: String(localized: "\(due) 笔周期账单待记账"), chevron: true,
                tap: LedgerUIFormAction { session.recurringPresented = true }))],
                insets: Self.inset(bottom: LedgerSpace.medium), large: dynamicTypeSize.isAccessibilitySize)))
        }
        guard let ledger = session.ledger else {
            items.append(.content(id: "empty", LedgerUIEmptyNote(
                symbol: "chart.line.uptrend.xyaxis", title: String(localized: "暂无财务数据"),
                detail: String(localized: "下拉刷新重新读取账本。"), side: LedgerSpace.page)))
            return items
        }
        let labels = TransactionCategoryPresentation.accountLabels(ledger.accounts)
        let blocks = inputs.entries.map { parts(of: $0, ledger: ledger, labels: labels) }
        if let contentWidth, contentWidth >= LedgerLayout.twoColumnMinWidth {
            let sides = [0, 1].map { side in blocks.indices.filter { $0 % 2 == side }.flatMap { blocks[$0] } }
            items.append(.content(id: "sections", LedgerUIReportColumns(leading: sides[0], trailing: sides[1], insets: .zero)))
        } else {
            let side = max(0, ((contentWidth ?? 0) - LedgerLayout.readableContentWidth) / 2)
            items.append(.content(id: "sections", LedgerUIReportColumns(
                leading: blocks.flatMap { $0 }, insets: NSDirectionalEdgeInsets(top: 0, leading: side, bottom: 0, trailing: side))))
        }
        return items
    }

    private static func inset(top: CGFloat = 0, bottom: CGFloat = 0) -> NSDirectionalEdgeInsets {
        NSDirectionalEdgeInsets(top: top, leading: LedgerSpace.page, bottom: bottom, trailing: LedgerSpace.page)
    }

    private func parts(of entry: OverviewEntry, ledger: LedgerBootstrap, labels: [String: String]) -> [LedgerUIReportPart] {
        let contents: [LedgerUIReportPart] = switch entry {
        case let .section(section): self.contents(of: section, ledger: ledger, labels: labels)
        case let .artifact(id): artifactContents(id)
        }
        return contents.map { LedgerUIReportPart(entry.rawValue + "-" + $0.id, $0.content) }
    }

    /// One block of the page, in the order the device keeps. Blocks with nothing
    /// to say for the period (no cards, a locked income tree, one currency) draw nothing.
    private func contents(of section: OverviewSection, ledger: LedgerBootstrap, labels: [String: String]) -> [LedgerUIReportPart] {
        switch section {
        case .retention:
            return retention(ledger)
        case .budget:
            guard budgetKey != nil, let budgets, let content = LedgerUIOverviewBudget(
                budgets, session: session, visible: inputs.amountsVisible, insets: Self.inset(),
                open: { session.budgetRequest = LedgerBudgetRequest() }) else { return [] }
            return [LedgerUIReportPart("budget", content)]
        case .periodStats:
            return periodStats(ledger)
        case .spendingTrend:
            // An older server sends no trend; the module stays out rather than claim an empty ledger.
            guard !ledger.monthlyExpenseTrend.isEmpty else { return [] }
            return [LedgerUIReportPart("chart", LedgerUIOverviewTrend(
                points: ledger.monthlyExpenseTrend, forecast: ledger.monthlyExpenseForecast,
                words: LedgerOverviewTrendWords(currency: ledger.summary.currency, visible: inputs.amountsVisible),
                today: session.now, range: inputs.range, loading: inputs.rangeLoading, choice: trendChoice, insets: Self.inset(),
                open: LedgerUIFormAction { range in Task { await session.applyRange(range) } }))]
        case .spendingCategories:
            return spending(session.isLocal
                ? localSpendingCategories(accountLabels: labels, fallbackCurrency: ledger.summary.currency)
                : spendingCategories(from: ledger.transactions, prices: ledger.prices,
                                     currency: ledger.summary.currency, accountLabels: labels))
        case .creditCards:
            guard let summary = OverviewCreditCardSummary(cards: ledger.creditCards, today: inputs.today) else { return [] }
            return creditCards(summary, currency: ledger.valuationCurrency)
        case .topPayees:
            guard let shares = OverviewRankedShares.payees(ledger.incomeStatement) else { return [] }
            return ranked(String(localized: "商户排行"), shares, currency: ledger.valuationCurrency, showsTotal: false) { row in
                row.count.map { String(localized: "\($0) 笔") } ?? ""
            }
        case .incomeBreakdown:
            guard let shares = OverviewRankedShares.income(ledger.incomeStatement) else { return [] }
            return ranked(String(localized: "收入构成"), shares, currency: ledger.valuationCurrency, showsTotal: true) { percent($0.share) }
        case .balanceSheet:
            let totals = periodBalanceSheet(ledger)?.closing ?? ledger.balanceSheetTotals
            guard totals.assets != 0 || totals.liabilities != 0 else { return [] }
            return balanceSheet(totals, currency: ledger.valuationCurrency)
        case .currencyExposure:
            guard let exposure = OverviewCurrencyExposure(balances: ledger.accountBalances, closing: periodBalanceSheet(ledger) != nil) else { return [] }
            return currencyExposure(exposure, currency: ledger.valuationCurrency)
        }
    }

    // MARK: Figures

    private func money(_ minorUnits: Int, _ currency: String, prefix: String = "") -> String {
        inputs.amountsVisible ? prefix + MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: false) : "••••••"
    }

    /// The same with a true minus.
    private func signed(_ minorUnits: Int, _ currency: String) -> String {
        money(abs(minorUnits), currency, prefix: minorUnits < 0 ? "−" : "")
    }

    /// A share is a ratio, so it hides with the amounts.
    private func percent(_ share: Double) -> String { inputs.amountsVisible ? String(format: "%.1f%%", share * 100) : "—" }

    private func head(_ title: String, _ aside: String? = nil) -> LedgerUIReportPart {
        LedgerUIReportPart("head", LedgerUIEventHeading(title: title, trailing: aside, insets: Self.inset(top: LedgerSpace.section, bottom: LedgerSpace.medium)))
    }

    // MARK: Settlement blocks (design batch 1 `.settle` / `.band`, glass palette in docs/design/ios-balanced/home-glass.html)

    /// The page's one headline: the period's net retention (收入 − 支出), the
    /// retention rate (净结余 ÷ 收入) beneath it, then the retention bar and
    /// the two terms, itemised.
    private func retention(_ ledger: LedgerBootstrap) -> [LedgerUIReportPart] {
        let income = max(ledger.summary.income, 0), net = ledger.summary.net, currency = ledger.summary.currency, visible = inputs.amountsVisible
        let rate: Double? = income == 0 ? nil : Double(net) / Double(income)
        let sign = net < 0 ? "−" : ""
        let words = !visible ? "••••" : rate.map { String(format: "%.1f%%", $0 * 100).replacingOccurrences(of: "-", with: "−") } ?? "—"
        // Nothing earned or spent: an all-expense bar would claim spending.
        let kept: Double? = income == 0 && ledger.summary.expense <= 0 ? nil : min(max(rate ?? 0, 0), 1)
        return [
            LedgerUIReportPart("hero", LedgerUIOverviewHero(
                prefix: visible ? sign : "", symbol: visible ? MoneyText.currencySymbol(for: currency) : nil, amount: money(abs(net), currency),
                token: net >= 0 ? .income : .expense,
                // Hidden amounts read as 金额已隐藏, as everywhere else, not as a row of dots.
                spoken: visible ? sign + MoneyText.format(minorUnits: abs(net), currency: currency) : String(localized: "金额已隐藏"),
                rate: String(localized: "留存率") + " " + words, kept: kept, insets: Self.inset())),
            LedgerUIReportPart("income", LedgerUIOverviewLine(title: String(localized: "收入"), amount: money(ledger.summary.income, currency),
                                            look: .settled, insets: Self.inset())),
            LedgerUIReportPart("expense", LedgerUIOverviewLine(title: String(localized: "支出"), amount: money(ledger.summary.expense, currency),
                                             look: .settled, insets: Self.inset())),
        ]
    }

    /// The period's own balance sheet, under the same condition the accounts
    /// page uses for its 期末 figures.
    private func periodBalanceSheet(_ ledger: LedgerBootstrap) -> PeriodBalanceSheet? {
        session.accountPeriodBalancesAvailable ? ledger.periodBalanceSheet : nil
    }

    /// 本期指标: six figures drawn from data the page already holds (bootstrap
    /// summary, comparisons, account balances, the category aggregate), so the
    /// grid appears with the page and never shows a loading state of its own.
    private func periodStats(_ ledger: LedgerBootstrap) -> [LedgerUIReportPart] {
        let range = inputs.range, currency = ledger.summary.currency
        let transactionStats = session.overviewTransactionStats
        let balanceSheet = periodBalanceSheet(ledger)
        // A month opens on the previous month end; any other period only on its own start.
        let sinceMonthEnd = balanceSheet == nil || range.preset == .month
        let stats = OverviewPeriodStats(start: range.start, end: range.end, today: inputs.today,
            summary: ledger.summary, comparisons: ledger.comparisons, netWorthWindows: ledger.netWorthWindows,
            balanceSheet: balanceSheet, transactionCount: transactionStats?.transactionCount)
        let baseline = stats.isInProgress ? String(localized: "比上月同期") : String(localized: "比上月")
        let yearBaseline = stats.isInProgress ? String(localized: "比去年同期") : String(localized: "比去年同月")
        let expense = ledger.comparisons.map { (String(localized: "支出"), $0.expense) }
        let income = ledger.comparisons.map { (String(localized: "收入"), $0.income) }
        let highest = transactionStats?.highestExpense
        func row(_ id: String, _ tiles: LedgerUIOverviewTiles.Tile...) -> LedgerUIReportPart {
            LedgerUIReportPart(id, LedgerUIOverviewTiles(tiles: tiles, insets: Self.inset()))
        }
        return [
            head(String(localized: "本期指标")),
            row("daily", tile(String(localized: "日均支出"), stats.dailyExpense.map { money($0, currency) }, daysCaption(stats)),
                tile(String(localized: "记账笔数"), stats.transactionCount.map { String(localized: "\($0) 笔") }, countCaption(stats))),
            row("months",
                comparisonTile(String(localized: "支出环比"), stats.expenseMonthOverMonth, baseline: baseline, currency: currency, details: expense),
                comparisonTile(String(localized: "收入环比"), stats.incomeMonthOverMonth, baseline: baseline, currency: currency, details: income)),
            row("years",
                comparisonTile(String(localized: "支出同比"), stats.expenseYearOverYear, baseline: yearBaseline, currency: currency, details: expense),
                comparisonTile(String(localized: "收入同比"), stats.incomeYearOverYear, baseline: yearBaseline, currency: currency, details: income)),
            row("worth", tile(String(localized: "最大一笔"), highest.map { money($0.minorUnits, currency) }, highest?.title ?? String(localized: "本期暂无支出")),
                tile(String(localized: "净资产"), stats.netWorth.map { signed($0, currency) }, worthCaption(stats, currency, sinceMonthEnd: sinceMonthEnd))),
        ]
    }

    private func daysCaption(_ stats: OverviewPeriodStats) -> String {
        guard let days = stats.elapsedDays else { return String(localized: "期间未开始") }
        return stats.isInProgress ? String(localized: "已过 \(days) 天") : String(localized: "共 \(days) 天")
    }

    private func countCaption(_ stats: OverviewPeriodStats) -> String {
        guard let count = stats.transactionCount, let days = stats.elapsedDays, days > 0 else { return String(localized: "本期交易") }
        return String(localized: "日均 \(String(format: "%.1f", Double(count) / Double(days))) 笔")
    }

    private func worthCaption(_ stats: OverviewPeriodStats, _ currency: String, sinceMonthEnd: Bool) -> String {
        guard let change = stats.netWorthChange else {
            return sinceMonthEnd ? String(localized: "暂无上月末数据") : String(localized: "暂无期初数据")
        }
        guard inputs.amountsVisible else {
            return sinceMonthEnd ? String(localized: "较上月末 ••••") : String(localized: "较期初 ••••")
        }
        let text = Self.delta(change, currency)
        return sinceMonthEnd ? String(localized: "较上月末 \(text)") : String(localized: "较期初 \(text)")
    }

    private static func delta(_ change: Int, _ currency: String) -> String {
        (change > 0 ? "+" : change < 0 ? "−" : "") + MoneyText.format(minorUnits: abs(change), currency: currency, showsCurrency: false)
    }

    /// A figure the period does not have is a quiet dash.
    private func tile(_ title: String, _ value: String?, _ caption: String) -> LedgerUIOverviewTiles.Tile {
        .init(title: title, value: value ?? "—", token: value == nil ? .meta : .ink, caption: caption)
    }

    /// A change in percent over the delta in money. Opens the 比较口径 sheet,
    /// which spells out both ranges and the year-over-year figure.
    private func comparisonTile(_ title: String, _ comparison: LedgerPeriodComparison?, baseline: String,
                                currency: String, details: (String, LedgerMetricPeriodComparisons)?) -> LedgerUIOverviewTiles.Tile {
        guard let comparison else { return tile(title, nil, String(localized: "暂无可比数据")) }
        var shown = tile(title, nil, String(localized: "暂无可比数据"))
        if !inputs.amountsVisible {
            shown.value = "••••"
            shown.token = .ink
        } else if let percentage = comparison.percentage {
            shown.value = Self.change(percentage)
            shown.token = .ink
        } else {
            shown.value = String(localized: "基期为零")
        }
        if let delta = comparison.delta {
            shown.caption = inputs.amountsVisible ? baseline + " " + Self.delta(delta, currency) : baseline
        }
        if let details {
            shown.tap = LedgerUIFormAction {
                comparisonDetails = OverviewComparisonDetails(title: details.0, comparisons: details.1, currency: currency)
            }
        }
        return shown
    }

    private static func change(_ ratio: Double) -> String { String(format: "%+.1f%%", ratio * 100).replacingOccurrences(of: "-", with: "−") }

    // MARK: Tables

    private func spending(_ breakdown: OverviewSpendingBreakdown) -> [LedgerUIReportPart] {
        let categories = breakdown.categories, currency = breakdown.currency, title = String(localized: "支出分类")
        guard !categories.isEmpty else {
            let words = inputs.categoriesError
                ?? (session.isLocal && session.localOverviewCategories == nil ? String(localized: "正在读取支出排行…") : String(localized: "所选范围暂无支出"))
            return [head(title), LedgerUIReportPart("empty", LedgerUIFormWords(text: words, insets: Self.inset(top: 4, bottom: 12)))]
        }
        let columns = LedgerUIOverviewLine(title: String(localized: "分类"), amount: String(localized: "金额"), share: String(localized: "占比"),
                                           look: .columns, insets: Self.inset())
        return [head(title, money(breakdown.totalMinorUnits, currency) + " " + currency), LedgerUIReportPart("columns", columns)] + categories.map { item -> LedgerUIReportPart in
            LedgerUIReportPart("row-" + item.id, LedgerUIOverviewLine(title: item.label, amount: money(item.totalMinorUnits, currency), share: percent(item.percentage),
                                                    look: .over, insets: Self.inset()))
        }
    }

    private func creditCards(_ summary: OverviewCreditCardSummary, currency: String) -> [LedgerUIReportPart] {
        [head(String(localized: "信用卡待还"), money(summary.totalOutstanding, currency))] + summary.rows.map { row -> LedgerUIReportPart in
            let owed = row.card.outstanding, urgent = owed > 0 && (row.daysUntilDue ?? .max) <= 3
            return LedgerUIReportPart("row-" + row.id, LedgerUIOverviewLine(
                title: row.card.alias ?? row.card.label, caption: dueCaption(row), captionToken: urgent ? .expense : .meta,
                amount: money(owed, currency), token: owed > 0 ? .ink : .meta, look: .under, insets: Self.inset()))
        }
    }

    private func dueCaption(_ row: OverviewCreditCardSummary.Row) -> String {
        var parts: [String] = []
        if let due = LedgerDateRange.parse(row.card.dueDate) {
            parts.append(String(localized: "还款日 \(LedgerDateLabel.monthDay(due))"))
        }
        if row.card.outstanding > 0, let days = row.daysUntilDue {
            parts.append(days > 0 ? String(localized: "还有 \(days) 天")
                : days == 0 ? String(localized: "今天到期") : String(localized: "逾期 \(-days) 天"))
        } else if row.card.outstanding == 0 {
            parts.append(String(localized: "已还清"))
        }
        return parts.joined(separator: " · ")
    }

    private func ranked(_ title: String, _ shares: OverviewRankedShares, currency: String, showsTotal: Bool,
                        trailing: (OverviewRankedShares.Row) -> String) -> [LedgerUIReportPart] {
        [head(title, showsTotal ? money(shares.total, currency) : nil)] + shares.rows.map { row -> LedgerUIReportPart in
            LedgerUIReportPart("row-" + row.id, LedgerUIOverviewLine(title: row.label, amount: money(row.amount, currency), share: trailing(row),
                                                   look: .under, insets: Self.inset()))
        }
    }

    private func balanceSheet(_ totals: BalanceSheetTotals, currency: String) -> [LedgerUIReportPart] {
        let visible = inputs.amountsVisible
        let ratio: Double? = totals.assets > 0 ? Double(max(totals.liabilities, 0)) / Double(totals.assets) : nil
        let worth = visible ? signed(totals.netWorth, currency) : "••••"
        let debt = ratio == nil ? String(localized: "负债率 —") : visible
            ? String(localized: "负债率 \(String(format: "%.1f%%", (ratio ?? 0) * 100))") : String(localized: "负债率 ••••")
        var contents = [head(String(localized: "资产与负债")), LedgerUIReportPart("totals", LedgerUIOverviewTiles(tiles: [
            tile(String(localized: "总资产"), signed(totals.assets, currency), String(localized: "净资产 \(worth)")),
            tile(String(localized: "总负债"), signed(totals.liabilities, currency), debt),
        ], insets: Self.inset()))]
        // Debt against assets: the expense share is what the assets already owe.
        if let ratio { contents.append(LedgerUIReportPart("bar", LedgerUIOverviewBar(look: .ratio(min(ratio, 1)), insets: Self.inset(top: 2, bottom: 10)))) }
        return contents
    }

    private func currencyExposure(_ exposure: OverviewCurrencyExposure, currency: String) -> [LedgerUIReportPart] {
        var contents = [
            head(String(localized: "币种分布"), money(exposure.total, currency)),
            LedgerUIReportPart("bar", LedgerUIOverviewBar(look: .shares(exposure.slices.map(\.share)), insets: Self.inset(top: 2, bottom: 12))),
        ]
        contents += exposure.slices.map { slice -> LedgerUIReportPart in
            LedgerUIReportPart("row-" + slice.id, LedgerUIOverviewLine(
                title: slice.currency, aside: LedgerLocale.current.localizedString(forCurrencyCode: slice.currency),
                amount: money(slice.valuation, currency), share: percent(slice.share), look: .under, insets: Self.inset()))
        }
        if !exposure.unvaluedCurrencies.isEmpty {
            let names = exposure.unvaluedCurrencies.joined(separator: String(localized: "、"))
            contents.append(LedgerUIReportPart("unvalued", LedgerUIFormWords(text: String(localized: "未计入缺少汇率的 \(names)"), insets: Self.inset(top: 8, bottom: 4))))
        }
        return contents
    }

    // MARK: 比较口径

    /// The rows run from edge to edge, each part under its heading.
    private func comparisonSections(_ details: OverviewComparisonDetails) -> [LedgerUIFormSection] {
        let month = details.comparisons.monthOverMonth, year = details.comparisons.yearOverYear
        func section(_ id: String, _ title: String, _ rows: [(String, LedgerUIOverviewBasis.Value)]) -> LedgerUIFormSection {
            var items = [LedgerUIFormItem.content(id: id, LedgerUIOverviewBasis(title: title, heading: true, ends: id == "period"))]
            for (index, row) in rows.enumerated() {
                items.append(.content(id: "\(id)-\(index)", LedgerUIOverviewBasis(
                    title: row.0, value: row.1, ends: index == rows.count - 1, last: id == "basis")))
            }
            return LedgerUIFormSection(id: id, items: items)
        }
        func compared(_ id: String, _ title: String, _ value: LedgerPeriodComparison) -> LedgerUIFormSection {
            var rows: [(String, LedgerUIOverviewBasis.Value)] = [
                (String(localized: "对比 \(value.baselineRange.start) 至 \(value.baselineRange.end)"), .none),
            ]
            func add(_ title: String, _ amount: Int?, sign: Bool = false) {
                guard let amount else { return }
                rows.append((title, .amount(money(amount, details.currency, prefix: sign && amount > 0 ? "+" : "")
                        .replacingOccurrences(of: "-", with: "−"))))
            }
            add(String(localized: "本期"), value.current)
            add(String(localized: "基期"), value.baseline)
            add(String(localized: "变化金额"), value.delta, sign: true)
            rows.append((String(localized: "变化率"), .words(changeText(value))))
            return section(id, title, rows)
        }
        return [
            section("period", String(localized: "当前期间"), [
                (String(localized: "\(month.currentRange.start) 至 \(month.currentRange.end)"), .none),
            ]),
            compared("month", String(localized: "环比"), month),
            compared("year", String(localized: "同比"), year),
            section("basis", String(localized: "计算口径"), [
                (String(localized: "变化金额 = 本期 − 基期；变化率 = 变化金额 ÷ 基期绝对值。基期为零时不计算变化率。结余 = 收入 − 支出，转账不计收支。"), .none),
            ]),
        ]
    }

    private func changeText(_ comparison: LedgerPeriodComparison) -> String {
        guard inputs.amountsVisible else { return "••••" }
        guard comparison.delta != nil else { return String(localized: "暂无数据") }
        return comparison.percentage.map(Self.change) ?? String(localized: "基期为零")
    }

    // MARK: What is read for the page

    /// What the budgets are read again for; nil where the page shows none.
    private var budgetKey: String? {
        guard inputs.isLocal, inputs.range.start <= inputs.today, inputs.today <= inputs.range.end,
              inputs.entries.contains(.section(.budget)) else { return nil }
        return "\(inputs.generation)|\(inputs.today)|\(session.pinnedBudget ?? "")"
    }

    /// The artifacts the user pinned to the page.
    private var pinned: [String] {
        inputs.entries.compactMap { if case let .artifact(id) = $0 { id } else { nil } }
    }

    private func loadArtifacts() async {
        guard let repository = session.localRepository else { return }
        for id in pinned {
            let data = await repository.workspace.agentArtifact(id: id)
            guard !Task.isCancelled else { return }
            guard let data, let record = LedgerAgentArtifactRecord.decode(data), let latest = record.latest,
                  let spec = LedgerAgentArtifactSpec(json: latest.spec), !spec.isHTML else {
                artifacts[id] = .some(nil)
                continue
            }
            artifacts[id] = spec
        }
    }

    /// An artifact pinned to the page: its latest version, drawn with live
    /// data for the page's time range, under its title. The title opens it
    /// full screen, with its versions and 继续修改 in the assistant.
    private func artifactContents(_ id: String) -> [LedgerUIReportPart] {
        guard let read = artifacts[id] else { return [] }
        guard let spec = read else {
            // A pin whose artifact was deleted says so rather than vanish
            // without a trace; 自定义首页 takes it off.
            return [LedgerUIReportPart("missing", LedgerUIFormWords(text: String(localized: "首页上的一个产物已经删除，可以在「自定义首页」里移除。"),
                                                  insets: Self.inset(top: 20, bottom: 4)))]
        }
        let visible = inputs.amountsVisible, refreshKey = session.liveVisualRefreshKey
        return [
            LedgerUIReportPart("title", LedgerUIOverviewArtifactTitle(id: id, title: spec.title, insets: Self.inset(top: 26, bottom: 10),
                                                    tap: LedgerUIFormAction { presented = spec })),
            LedgerUIReportPart("page", LedgerUIOverviewHosted(key: [refreshKey, "\(visible)", spec.json].joined(separator: "|"), insets: Self.inset()) {
                AnyView(LedgerAgentArtifactNativePage(spec: spec, session: session, refreshKey: refreshKey,
                                                      onAsk: { question in session.askAgent(question) })
                    .blur(radius: visible ? 0 : 10)
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
                    .overlay {
                        if !visible {
                            Text("金额已隐藏").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                    })
            }),
        ]
    }

    private func artifactScreen(_ spec: LedgerAgentArtifactSpec) -> some View {
        LedgerAgentArtifactScreen(artifact: spec, onClose: { presented = nil },
                                  onAsk: { question in
                                      presented = nil
                                      session.askAgent(question)
                                  },
                                  onRevise: { spec in
                                      presented = nil
                                      session.askAgent(String(localized: "我想修改产物「\(spec.title)」（id: \(spec.id)），先问我要改哪里。"))
                                  })
            .ledgerPrivacyProtectedSheet()
    }

    // MARK: Spending

    /// The engine lists the top four categories but values shares and the header
    /// against every category, so the header is its full total, not the rows' sum.
    private func localSpendingCategories(accountLabels: [String: String], fallbackCurrency: String) -> OverviewSpendingBreakdown {
        guard let response = session.localOverviewCategories,
              response.positiveTotalMinorUnits > 0 else {
            return OverviewSpendingBreakdown(categories: [], totalMinorUnits: 0, currency: fallbackCurrency)
        }
        let categories = response.categories.sorted {
            $0.totalMinorUnits == $1.totalMinorUnits
                ? $0.label < $1.label : $0.totalMinorUnits > $1.totalMinorUnits
        }.map { item in
            let visual = TransactionVisualCategory.resolve(
                transaction: item.representative,
                presentation: TransactionPresentation(transaction: item.representative),
                accountLabels: accountLabels)
            return OverviewCategorySpending(id: item.label, label: item.label,
                iconName: visual.iconName, color: visual.color,
                totalMinorUnits: item.totalMinorUnits, count: max(1, item.positiveTransactionCount),
                percentage: Double(item.totalMinorUnits) / Double(response.positiveTotalMinorUnits))
        }
        return OverviewSpendingBreakdown(categories: categories, totalMinorUnits: response.positiveTotalMinorUnits,
                                         currency: response.currency ?? fallbackCurrency)
    }

    /// Postings are valued into the summary currency the way the server values
    /// the 支出 row, so a JPY hotel is not shown as the same number of yuan.
    private func spendingCategories(
        from transactions: [LedgerTransaction],
        prices: [LedgerPrice],
        currency: String,
        accountLabels: [String: String]
    ) -> OverviewSpendingBreakdown {
        let valuation = LedgerPriceValuation(prices: prices)
        var categoryTotals: [String: (label: String, icon: String, color: Color, amount: Int, count: Int)] = [:]

        for tx in transactions {
            let expensePostings = tx.postings.filter { $0.account.hasPrefix("Expenses:") && $0.amount != 0 }
            guard !expensePostings.isEmpty else { continue }
            let presentation = TransactionPresentation(transaction: tx)
            let visual = TransactionVisualCategory.resolve(
                transaction: tx,
                presentation: presentation,
                accountLabels: accountLabels
            )
            // A posting without a price path counts as zero, as in the server summary.
            let txExpense = expensePostings.reduce(0) {
                $0 &+ (valuation.value($1.amount, currency: $1.currency, in: currency) ?? 0)
            }

            if var existing = categoryTotals[visual.categoryLabel] {
                existing.amount += txExpense
                if txExpense > 0 {
                    existing.count += 1
                }
                categoryTotals[visual.categoryLabel] = existing
            } else {
                categoryTotals[visual.categoryLabel] = (
                    label: visual.categoryLabel,
                    icon: visual.iconName,
                    color: visual.color,
                    amount: txExpense,
                    count: txExpense > 0 ? 1 : 0
                )
            }
        }

        let positiveCategories = categoryTotals.values.filter { $0.amount > 0 }
        let overallExpense = positiveCategories.reduce(0) { $0 + $1.amount }
        guard overallExpense > 0 else {
            return OverviewSpendingBreakdown(categories: [], totalMinorUnits: 0, currency: currency)
        }

        let categories = positiveCategories
            .sorted { $0.amount == $1.amount ? $0.label < $1.label : $0.amount > $1.amount }
            .map { item in
                OverviewCategorySpending(
                    id: item.label,
                    label: item.label,
                    iconName: item.icon,
                    color: item.color,
                    totalMinorUnits: item.amount,
                    count: max(1, item.count),
                    percentage: Double(item.amount) / Double(overallExpense)
                )
            }
        return OverviewSpendingBreakdown(categories: categories, totalMinorUnits: overallExpense, currency: currency)
    }
}

private struct OverviewSpendingBreakdown {
    let categories: [OverviewCategorySpending]
    /// Header total: every positive category, including any the list leaves out.
    let totalMinorUnits: Int
    let currency: String
}

/// The words and figures of 支出趋势.
struct LedgerOverviewTrendWords: Equatable {
    var currency: String
    var visible: Bool

    func money(_ minorUnits: Int) -> String {
        MoneyText.currencySymbol(for: currency) + MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: false)
    }

    /// Chart labels are a scale, not a figure: no cents, compact once it reaches 万.
    func compact(_ minorUnits: Int) -> String {
        abs(minorUnits) >= 1_000_000
            ? MoneyText.formatCompact(minorUnits: minorUnits, currency: currency)
            : MoneyText.format(minorUnits: minorUnits, currency: currency, maximumFractionDigits: 0)
    }

    func isInProgress(_ bar: OverviewExpenseTrend.Bar, in trend: OverviewExpenseTrend) -> Bool {
        trend.progress != nil && bar == trend.bars.last
    }

    /// Beside the month's figure.
    func caption(_ bar: OverviewExpenseTrend.Bar, in trend: OverviewExpenseTrend) -> String {
        if let progress = trend.progress, isInProgress(bar, in: trend) {
            return String(localized: "\(LedgerDateLabel.month(number: bar.month))至今 · 第 \(progress.day)/\(progress.days) 天")
        }
        return Self.yearMonth(year: bar.year, month: bar.month)
    }

    /// Where the month is heading, and how it stands to the mean.
    func detail(_ bar: OverviewExpenseTrend.Bar, in trend: OverviewExpenseTrend) -> (pace: String?, change: String?) {
        guard visible else { return (nil, nil) }
        let change = trend.change(of: bar).map(Self.change)
        guard isInProgress(bar, in: trend), let projected = bar.projected else { return (nil, change) }
        return (trend.forecast == nil ? String(localized: "按当前节奏约 \(money(projected))") : String(localized: "预计全月约 \(money(projected))"), change)
    }

    /// Under the chart.
    func notes(_ trend: OverviewExpenseTrend) -> String {
        var notes: [String] = []
        if let average = trend.average, average > 0 {
            let months = trend.progress == nil ? trend.bars.count : trend.bars.count - 1
            notes.append(String(localized: "近 \(months) 月均值") + " " + (visible ? money(average) : "••••"))
        }
        if trend.bars.last?.projected != nil {
            notes.append(trend.forecast == nil ? String(localized: "虚线框为外推") : String(localized: "虚线框为预估"))
        }
        return notes.joined(separator: " · ")
    }

    func spoken(_ bar: OverviewExpenseTrend.Bar, in trend: OverviewExpenseTrend) -> String {
        guard visible else { return String(localized: "金额已隐藏") }
        var parts = [String(localized: "支出 \(MoneyText.format(minorUnits: bar.expense, currency: currency))")]
        if isInProgress(bar, in: trend), let projected = bar.projected {
            parts.append(String(localized: "预计全月约 \(MoneyText.format(minorUnits: projected, currency: currency))"))
        }
        if let change = trend.change(of: bar) { parts.append(Self.change(change)) }
        return parts.joined(separator: "，")
    }

    /// What the engine counted once instead of running forward, e.g.
    /// 含计划「迪士尼门票」¥1,200 · 大额 1 笔不外推. Nil when the estimate is the
    /// daily pace alone.
    func basis(_ forecast: LedgerMonthlyExpenseForecast?) -> String? {
        guard visible, let forecast else { return nil }
        var parts: [String] = []
        if forecast.planned.count == 1, let item = forecast.planned.first {
            parts.append(String(localized: "含计划「\(item.label)」\(money(item.amount))"))
        } else if forecast.planned.count > 1 {
            parts.append(String(localized: "含 \(forecast.planned.count) 笔计划 \(money(forecast.plannedTotal))"))
        }
        if forecast.recurringRemaining > 0 {
            parts.append(String(localized: "待付固定支出 \(money(forecast.recurringRemaining))"))
        }
        if forecast.oneOffCount > 0 {
            parts.append(String(localized: "大额 \(forecast.oneOffCount) 笔不外推"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func change(_ change: Double) -> String {
        let percent = Int((abs(change) * 100).rounded())
        if percent == 0 { return String(localized: "与均值持平") }
        return change > 0 ? String(localized: "高于均值 \(percent)%") : String(localized: "低于均值 \(percent)%")
    }

    static func yearMonth(year: Int, month: Int) -> String {
        guard let date = LedgerDateRange.calendar.date(from: DateComponents(year: year, month: month, day: 1)) else { return "\(year)-\(month)" }
        return date.formatted(.dateTime.year().month(.wide).locale(LedgerLocale.current))
    }
}

private struct OverviewCategorySpending: Identifiable {
    let id: String
    let label: String
    let iconName: String
    let color: Color
    let totalMinorUnits: Int
    let count: Int
    let percentage: Double
}

private struct OverviewComparisonDetails: Identifiable { var id: String { title }; let title: String; let comparisons: LedgerMetricPeriodComparisons; let currency: String }
