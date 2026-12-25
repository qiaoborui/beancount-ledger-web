import SwiftUI

/// One budget: what is left, what the amount is made of, how the last periods
/// went, and what the money went to. A tap on an earlier period shows it.
struct LedgerBudgetDetailView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    /// As the page before it read it; this one reads its own after a change,
    /// since a covered page does not.
    private let opened: LedgerBudgetEntry

    private static let preview = 5
    /// The engine's largest page.
    private static let everything = 500

    @State private var key: String
    @State private var current: LedgerBudgetEntry?
    @State private var report: LedgerBudgetReport
    /// An earlier period, by its first day.
    @State private var past: LedgerBudgetEntry?
    @State private var day: String?
    @State private var gone = false
    @State private var transactions: [LedgerTransaction] = []
    @State private var showsAll = false
    @State private var loaded = false
    @State private var editing: LedgerBudgetEditRequest?
    @State private var adjusting: LedgerBudgetAdjustRequest?
    @State private var deleting = false
    @State private var busy = false
    @State private var errorMessage: String?

    init(entry: LedgerBudgetEntry, report: LedgerBudgetReport) {
        opened = entry
        _key = State(initialValue: entry.id)
        _report = State(initialValue: report)
    }

    private var now: LedgerBudgetEntry { current ?? opened }
    private var entry: LedgerBudgetEntry { past ?? now }
    private var line: LedgerBudgetLine { entry.line }
    private var readable: Bool { session.phase == .ready && !session.privacyShielded }
    private var editable: Bool { session.canEditBudgets && past == nil && !gone }
    private var readKey: String {
        "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)/\(key)/\(day ?? "")/\(showsAll)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let errorMessage { StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.top, 6) }
                if readable, gone {
                    BalancedEmptyState(glyph: "gauge.with.dots.needle.33percent", title: String(localized: "这条预算已经没有了"),
                                       detail: String(localized: "可以在预算页重新加上。"))
                } else if readable {
                    header
                    LedgerBudgetBar(entry: entry, height: 8, visible: session.amountsVisible).padding(.top, LedgerSpace.card)
                    HStack {
                        Text("已用 \(figure(line.used))")
                        Spacer(minLength: LedgerSpace.small)
                        Text("共 \(figure(line.limit))")
                    }
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                    .padding(.top, 6)
                    if line.unpriced > 0 {
                        StatusBanner(message: String(localized: "有 \(line.unpriced) 笔没有到 \(line.currency) 的汇率，没有算在内。"), style: .pending)
                            .padding(.top, LedgerSpace.medium)
                    }
                    composition
                    history
                    breakdown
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
        .ledgerSubpageChrome(LedgerBudgetNames(session).title(now.line), actions: AnyView(actions))
        .environment(\.ledgerBarlessPush, true)
        .task(id: readKey) { await load() }
        .sheet(item: $editing) { request in
            LedgerBudgetEditor(request: request) { key = $0 }.ledgerPrivacyProtectedSheet()
        }
        .sheet(item: $adjusting) { request in
            LedgerBudgetAdjustView(request: request).ledgerPrivacyProtectedSheet()
        }
        .confirmationDialog("删除这条预算？", isPresented: $deleting, titleVisibility: .visible) {
            Button("删除", role: .destructive) { Task { await delete() } }
        } message: {
            Text("从这一期起不再有这条预算，以前的记录不变。")
        }
    }

    @ViewBuilder private var actions: some View {
        if editable {
            Menu {
                Button("编辑", systemImage: "slider.horizontal.3") {
                    editing = LedgerBudgetEditRequest(report: report, line: now.line)
                }
                if now.line.state == .current {
                    if session.pinnedBudget == key {
                        Button("不再置顶", systemImage: "pin.slash") { session.pinnedBudget = nil }
                    } else {
                        Button("放在最前面", systemImage: "pin") { session.pinnedBudget = key }
                    }
                }
                Button("删除", systemImage: "trash", role: .destructive) { deleting = true }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 17)).frame(width: 44, height: 44).foregroundStyle(BalancedPalette.ink)
                    .contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel("编辑或删除")
            .accessibilityIdentifier("budget-detail-more")
        }
    }

    private func figure(_ minorUnits: Int) -> String {
        LedgerBudgetText.figure(minorUnits, currency: line.currency, home: report.currency, visible: session.amountsVisible)
    }

    private func signed(_ minorUnits: Int) -> String {
        (minorUnits < 0 ? "−" : "+") + figure(MoneyText.magnitude(minorUnits))
    }

    // MARK: The period

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            BalancedAmount(minorUnits: MoneyText.magnitude(line.remaining), currency: line.currency, size: LedgerType.hero,
                           color: line.isOver ? BalancedPalette.expense : BalancedPalette.ink, showsCurrency: true, currencyScale: 0.62)
            Text(note).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
        }
        .padding(.top, LedgerSpace.medium)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("budget-remaining")
    }

    private var label: String {
        let period = past == nil ? LedgerBudgetText.this(line.period) : LedgerBudgetText.name(of: line)
        if line.isOver { return String(localized: "\(period)超出") }
        return past == nil && line.state != .ended ? String(localized: "\(period)还剩") : String(localized: "\(period)省下")
    }

    private var note: String {
        if line.state == .upcoming { return LedgerEventText.range(line.start, line.end) }
        guard let left = entry.daysLeft else { return String(localized: "\(line.count) 笔支出") }
        let days = String(localized: "还有 \(left) 天")
        return LedgerBudgetText.pace(entry, figure: { figure($0) }).map { days + String(localized: "，") + $0 } ?? days
    }

    /// Shown only when the amount is more than the period's own.
    @ViewBuilder private var composition: some View {
        if line.carried != 0 || !line.adjustments.isEmpty {
            LedgerEventHeading(title: String(localized: "这 \(figure(line.limit)) 是这样来的")).padding(.top, 28).padding(.bottom, LedgerSpace.medium)
            LedgerCard {
                amountRow(LedgerBudgetText.every(line.period), figure(line.amount))
                if line.carried != 0 {
                    amountRow(line.carried > 0 ? String(localized: "上期剩的") : String(localized: "上期超出的"), signed(line.carried))
                }
                ForEach(Array(line.adjustments.enumerated()), id: \.offset) { _, item in amountRow(title(item), signed(item.amount)) }
            }
        }
        if editable, line.state != .ended {
            HStack(spacing: LedgerSpace.small) {
                adjustButton(String(localized: "这一期加减"), move: false)
                if !givers.isEmpty { adjustButton(String(localized: "从别的预算挪"), move: true) }
            }
            .padding(.top, line.carried != 0 || !line.adjustments.isEmpty ? LedgerSpace.small : LedgerSpace.page)
        }
    }

    private func title(_ item: LedgerBudgetAdjustment) -> String {
        guard let other = item.with else { return String(localized: "\(LedgerEventText.monthDay(item.date))加减") }
        let names = LedgerBudgetNames(session)
        let name = report.budgets.first { $0.key == other }.map { names.title($0) } ?? names.title(other)
        return item.amount < 0 ? String(localized: "挪给\(name)") : String(localized: "从\(name)挪来")
    }

    private func amountRow(_ title: String, _ value: String) -> some View {
        LedgerCardRow(systemImage: nil, title: title) {
            Text(value).balancedFont(size: LedgerType.body).monospacedDigit().foregroundStyle(BalancedPalette.ink)
        }
        .accessibilityElement(children: .combine)
    }

    /// Budgets with something to give in the same currency.
    private var givers: [LedgerBudgetLine] {
        report.budgets.filter { $0.key != key && $0.currency == line.currency && $0.state == .current && $0.remaining > 0 }
    }

    private func adjustButton(_ title: String, move: Bool) -> some View {
        Button {
            adjusting = LedgerBudgetAdjustRequest(line: now.line, givers: move ? givers : [], sources: report.sources)
        } label: {
            Text(title).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(LedgerCardPalette.surface, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(move ? "budget-move" : "budget-adjust")
    }

    // MARK: Periods

    @ViewBuilder private var history: some View {
        let spans = now.line.periods.filter { !report.firstMonth.isEmpty && $0.end.prefix(7) >= report.firstMonth[...] }
        if now.line.period != .once, spans.count > 1 {
            let before = spans.dropLast().filter { $0.limit != nil }, over = before.filter(\.isOver).count
            LedgerEventHeading(title: String(localized: "前几期"),
                               trailing: before.isEmpty ? nil : over == 0 ? String(localized: "前 \(before.count) 期都没超")
                                   : String(localized: "前 \(before.count) 期超了 \(over) 次"))
                .padding(.top, 28)
            LedgerBudgetPeriodsChart(line: now.line, spans: spans, home: report.currency, selection: day ?? now.line.start) { start in
                day = start == now.line.start ? nil : start
            }
            .padding(.top, LedgerSpace.small)
        }
    }

    @ViewBuilder private var breakdown: some View {
        if line.parts.count > 1 || line.parts.first.map({ $0.account != line.key }) ?? false {
            let names = LedgerBudgetNames(session)
            LedgerEventHeading(title: String(localized: "花在哪"), trailing: String(localized: "\(line.count) 笔"))
                .padding(.top, 28).padding(.bottom, LedgerSpace.medium)
            LedgerCard {
                ForEach(line.parts) { part in
                    amountRow(part.account == line.key ? String(localized: "没细分的") : names.title(part.account), figure(part.amount))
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
            Text("这一期还没有流水。").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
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
        // Only this budget's part of a split transaction.
        let inside = transaction.postings.filter { line.covers(account: $0.account) }
        let currency = inside.first?.currency ?? line.currency
        let spent = inside.filter { ($0.currency ?? line.currency) == currency }.reduce(0) { $0 + $1.amount }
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

    // MARK: Changes

    private func load() async {
        guard readable, !busy else { return }
        if let next = try? await session.budget(), !Task.isCancelled {
            report = next.report
            current = next.entry(key)
            gone = current == nil
        }
        if let day {
            // An earlier period reads as it was then.
            guard let then = try? await session.budget(on: day), !Task.isCancelled else { return }
            past = then.entry(key)
            if past == nil { self.day = nil }
        } else {
            past = nil
        }
        guard !gone else { return }
        // One more than shown tells whether there is more.
        guard let found = try? await session.budgetTransactions(line, limit: showsAll ? Self.everything : Self.preview + 1),
              !Task.isCancelled else { return }
        transactions = found
        loaded = true
    }

    private func delete() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await session.saveBudgets([.end(key)], sources: report.sources)
            LedgerFeedback.selection()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// The last periods against the limit each had. Only periods over it, and the
/// selected one, say their figure.
private struct LedgerBudgetPeriodsChart: View {
    @EnvironmentObject private var session: LedgerSession
    let line: LedgerBudgetLine
    let spans: [LedgerBudgetSpan]
    let home: String
    /// The first day of the period shown above.
    let selection: String
    let select: (String) -> Void

    private static let height: CGFloat = 100
    /// Room above the tallest bar for its figure.
    private static let headroom: CGFloat = 20

    private var top: Double { Double(max(spans.map { max($0.used, $0.limit ?? 0) }.max() ?? 0, 1)) }

    private func height(_ value: Int) -> CGFloat { Self.height * CGFloat(Double(max(0, value)) / top) }

    private func figure(_ minorUnits: Int) -> String {
        LedgerBudgetText.figure(minorUnits, currency: line.currency, home: home, visible: session.amountsVisible)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(spans) { span in
                    Button { select(span.start) } label: { bar(span).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        // It had no such budget then, so there is nothing to show.
                        .disabled(span.limit == nil)
                        .accessibilityLabel(label(span))
                        .accessibilityAddTraits(span.start == selection ? .isSelected : [])
                }
            }
            Text("短横是那一期的额度。点一条看那一期。").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
        }
    }

    private func bar(_ span: LedgerBudgetSpan) -> some View {
        let selected = span.start == selection
        return VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                Color.clear
                VStack(spacing: 4) {
                    if selected || span.isOver {
                        Text(figure(span.used)).balancedFont(size: LedgerType.tiny).monospacedDigit()
                            .foregroundStyle(span.isOver ? BalancedPalette.expense : BalancedPalette.meta)
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(span.isOver ? BalancedPalette.expense : selected ? BalancedPalette.chartAccent : BalancedPalette.ruleStrong)
                        .frame(height: max(2, height(span.used)))
                }
                if let limit = span.limit {
                    Rectangle().fill(BalancedPalette.ink).frame(height: 1.5).offset(y: -height(limit))
                }
            }
            .frame(height: Self.height + Self.headroom)
            Text(LedgerBudgetText.short(span, line.period))
                .balancedFont(size: LedgerType.tiny, weight: selected ? .semibold : .regular)
                .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.meta)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
    }

    private func label(_ span: LedgerBudgetSpan) -> String {
        let period = LedgerBudgetText.short(span, line.period), used = figure(span.used)
        return span.limit.map { String(localized: "\(period)，已用 \(used)，共 \(figure($0))") } ?? String(localized: "\(period)，已用 \(used)")
    }
}
