import SwiftUI

/// One category's budget: what is left, how the last months went, and what
/// the money went to.
struct LedgerBudgetDetailView: View {
    @EnvironmentObject private var session: LedgerSession
    let account: String
    /// As the page before it read it; this one reads its own after a change,
    /// since a covered page does not.
    private let opened: LedgerBudgetOverview
    @State private var latest: LedgerBudgetOverview?

    private static let preview = 5
    /// The engine's largest page.
    private static let everything = 500

    @State private var transactions: [LedgerTransaction] = []
    @State private var showsAll = false
    @State private var loaded = false
    @State private var editing: LedgerBudgetEditRequest?

    init(account: String, overview: LedgerBudgetOverview) {
        self.account = account
        opened = overview
    }

    private var overview: LedgerBudgetOverview { latest ?? opened }
    private var report: LedgerBudgetReport { overview.report }
    private var line: LedgerBudgetLine? { report.budgets.first { $0.account == account } }
    private var readable: Bool { session.phase == .ready && !session.privacyShielded }
    private var readKey: String {
        "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)/\(report.month)/\(showsAll)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if readable {
                    if let line {
                        header(line)
                        if line.valued { bar(line).padding(.top, LedgerSpace.card) }
                        history(line)
                        breakdown(line)
                    } else {
                        BalancedEmptyState(glyph: "gauge.with.dots.needle.33percent", title: String(localized: "这一类没有预算了"),
                                           detail: String(localized: "可以在预算页重新加上。"))
                    }
                    recent
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.bottom, LedgerSpace.section)
            .frame(maxWidth: LedgerLayout.readableContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("budget-detail")
        .ledgerSubpageChrome(LedgerBudgetNames(session).title(account), actions: AnyView(actions))
        .environment(\.ledgerBarlessPush, true)
        .task(id: readKey) { await load() }
        .sheet(item: $editing) { request in
            LedgerBudgetEditor(overview: request.overview, seeds: request.seeds, focus: account).ledgerPrivacyProtectedSheet()
        }
    }

    @ViewBuilder private var actions: some View {
        if overview.day != nil, line != nil {
            Button { editing = LedgerBudgetEditRequest(overview: overview) } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 16)).frame(width: 44, height: 44)
                    .foregroundStyle(BalancedPalette.ink)
            }
            .disabled(!session.canEditBudgets)
            .accessibilityLabel("编辑预算")
            .accessibilityIdentifier("budget-detail-edit")
        }
    }

    private func figure(_ minorUnits: Int) -> String {
        LedgerBudgetText.figure(minorUnits, currency: report.currency, visible: session.amountsVisible)
    }

    // MARK: This month

    private func header(_ line: LedgerBudgetLine) -> some View {
        let current = overview.day != nil
        let label = !line.valued ? String(localized: "已用")
            : line.isOver ? (current ? String(localized: "本月超出") : String(localized: "这个月超出"))
            : current ? String(localized: "本月还能花") : String(localized: "这个月省下")
        return VStack(alignment: .leading, spacing: 2) {
            Text(label).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            BalancedAmount(minorUnits: MoneyText.magnitude(line.valued ? line.remaining : line.used), currency: report.currency,
                           size: LedgerType.hero, color: line.isOver ? BalancedPalette.expense : BalancedPalette.ink,
                           showsCurrency: true, currencyScale: 0.62)
            Text(note(line)).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
        }
        .padding(.top, LedgerSpace.medium)
        .accessibilityElement(children: .combine)
    }

    private func note(_ line: LedgerBudgetLine) -> String {
        guard line.valued else {
            return String(localized: "预算 \(LedgerBudgetText.amount(line, visible: session.amountsVisible))，账本里没有它的汇率")
        }
        guard let left = overview.daysLeft else {
            return String(localized: "平均每天 \(figure(line.used / overview.days))")
        }
        return line.isOver ? String(localized: "还有 \(left) 天")
            : String(localized: "还有 \(left) 天，平均每天 \(figure(max(0, line.remaining) / left))")
    }

    private func bar(_ line: LedgerBudgetLine) -> some View {
        VStack(spacing: 6) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(BalancedPalette.ruleStrong)
                    Capsule().fill(line.isOver ? BalancedPalette.expense : BalancedPalette.ink)
                        .frame(width: proxy.size.width * min(1, line.ratio))
                }
            }
            .frame(height: 6)
            HStack {
                Text("已用 \(figure(line.used))")
                Spacer(minLength: LedgerSpace.small)
                Text("预算 \(figure(line.amount))")
            }
            .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Months

    @ViewBuilder private func history(_ line: LedgerBudgetLine) -> some View {
        let past = zip(report.months, line.spending).dropLast().filter { !report.firstMonth.isEmpty && $0.0 >= report.firstMonth }
        let over = past.filter { line.valued && $0.1 > line.amount }.count
        LedgerEventHeading(title: String(localized: "近 6 个月"),
                           trailing: past.isEmpty || !line.valued ? nil
                               : over == 0 ? String(localized: "前 \(past.count) 个月都没超") : String(localized: "前 \(past.count) 个月超了 \(over) 次"))
            .padding(.top, 28)
        LedgerBudgetMonthsChart(months: report.months, spending: line.spending, budget: line.valued ? line.amount : nil,
                                currency: report.currency)
            .padding(.top, LedgerSpace.small)
        if line.valued {
            Text("虚线是现在的预算。").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).padding(.top, 6)
        }
    }

    @ViewBuilder private func breakdown(_ line: LedgerBudgetLine) -> some View {
        let parts = report.breakdown(of: line)
        if !parts.isEmpty {
            let names = LedgerBudgetNames(session)
            LedgerEventHeading(title: String(localized: "花在哪")).padding(.top, 28).padding(.bottom, LedgerSpace.medium)
            LedgerCard {
                ForEach(parts) { part in
                    LedgerCardRow(systemImage: nil, title: part.account == account ? String(localized: "没细分的") : names.title(part.account)) {
                        Text(figure(part.current)).balancedFont(size: LedgerType.body).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: Transactions

    @ViewBuilder private var recent: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("最近流水").balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: LedgerSpace.small)
            if !showsAll, transactions.count > Self.preview {
                Button { showsAll = true } label: {
                    Text("全部").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("budget-all-transactions")
            }
        }
        .frame(minHeight: 44)
        .padding(.top, LedgerSpace.card)
        if loaded, transactions.isEmpty {
            Text("这个月还没有流水。").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
        }
        LazyVStack(spacing: 0) {
            ForEach(showsAll ? transactions : Array(transactions.prefix(Self.preview))) { transaction in
                NavigationLink { TransactionDetailView(transaction: transaction) } label: { row(transaction) }
                    .buttonStyle(LedgerCardPressStyle())
                    .accessibilityIdentifier("budget-transaction-" + transaction.id)
            }
        }
    }

    private func row(_ transaction: LedgerTransaction) -> some View {
        let presentation = TransactionPresentation(transaction: transaction)
        // Only this category's part of a split transaction.
        let inside = transaction.postings.filter { $0.account == account || $0.account.hasPrefix(account + ":") }
        let currency = inside.first?.currency ?? report.currency
        let spent = inside.filter { ($0.currency ?? report.currency) == currency }.reduce(0) { $0 + $1.amount }
        let funding = transaction.postings.first { $0.account.hasPrefix("Assets:") || $0.account.hasPrefix("Liabilities:") }
        return HStack(spacing: LedgerSpace.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text(presentation.title).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                Text([LedgerEventText.monthDay(transaction.date), funding.map { LedgerBudgetNames(session).title($0.account) }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            BalancedAmount(minorUnits: MoneyText.magnitude(spent), currency: currency,
                           color: spent < 0 ? BalancedPalette.income : BalancedPalette.ink, prefix: spent < 0 ? "+" : "−",
                           showsCurrency: currency != report.currency)
                .layoutPriority(1)
        }
        .padding(.vertical, 10)
        .frame(minHeight: 56)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        guard readable else { return }
        if let next = try? await session.budget(month: report.month), !Task.isCancelled { latest = next }
        // One more than shown tells whether there is more.
        let limit = showsAll ? Self.everything : Self.preview + 1
        guard let found = try? await session.budgetTransactions(account: account, month: report.month, limit: limit),
              !Task.isCancelled else { return }
        transactions = found
        loaded = true
    }
}

/// Six months of one category against its budget. Only months over it, and
/// the shown one, say their figure.
private struct LedgerBudgetMonthsChart: View {
    @EnvironmentObject private var session: LedgerSession
    let months: [String]
    let spending: [Int]
    let budget: Int?
    let currency: String

    private static let height: CGFloat = 110
    /// Room above the tallest bar for its figure.
    private static let headroom: CGFloat = 18

    private var top: Double { Double(max(spending.max() ?? 0, budget ?? 0, 1)) }

    private func height(_ value: Int) -> CGFloat { Self.height * CGFloat(Double(max(0, value)) / top) }

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(Array(zip(months, spending).enumerated()), id: \.offset) { index, item in
                    let last = index == months.count - 1, over = budget.map { item.1 > $0 } ?? false
                    VStack(spacing: 4) {
                        if last || over {
                            Text(LedgerBudgetText.figure(item.1, currency: currency, visible: session.amountsVisible))
                                .balancedFont(size: LedgerType.tiny).monospacedDigit()
                                .foregroundStyle(over ? BalancedPalette.expense : BalancedPalette.meta)
                                .lineLimit(1).minimumScaleFactor(0.6)
                                .padding(.horizontal, 2)
                                .background(BalancedPalette.page)
                        }
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(last ? BalancedPalette.ink : BalancedPalette.ruleStrong)
                            .frame(height: max(2, height(item.1)))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: Self.height + Self.headroom, alignment: .bottom)
            .background(alignment: .bottom) {
                if let budget {
                    LedgerBudgetRule().stroke(BalancedPalette.edge, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .frame(height: 1)
                        .offset(y: -height(budget))
                }
            }
            HStack(spacing: 10) {
                ForEach(Array(months.enumerated()), id: \.offset) { index, month in
                    Text(LedgerBudgetText.monthNumber(month))
                        .balancedFont(size: LedgerType.tiny, weight: index == months.count - 1 ? .semibold : .regular)
                        .foregroundStyle(index == months.count - 1 ? BalancedPalette.ink : BalancedPalette.meta)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(zip(months, spending).map {
            LedgerBudgetText.monthNumber($0.0) + " " + LedgerBudgetText.figure($0.1, currency: currency, visible: session.amountsVisible)
        }.joined(separator: ", "))
    }
}

private struct LedgerBudgetRule: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}
