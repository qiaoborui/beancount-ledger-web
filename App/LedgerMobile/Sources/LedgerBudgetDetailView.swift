import SwiftUI

/// One budget: what is left, what the amount is made of, how the last periods
/// went, and what the money went to. A tap on an earlier period shows it.
struct LedgerBudgetDetailView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
    @State private var opened: LedgerTransaction?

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
        LedgerUIFormPage(style: Self.style, identifier: "budget-detail", sections: [LedgerUIFormSection(id: "budget", items: items)],
                         host: { _ in AnyView(unpriced) })
        .frame(maxWidth: LedgerLayout.readableContentWidth)
        .frame(maxWidth: .infinity)
        .background(BalancedPalette.page.ignoresSafeArea())
        .ledgerToast($errorMessage)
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
        .modifier(LedgerDocumentPush(value: $opened) { TransactionDetailView(transaction: $0) })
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

    // MARK: Content

    private static var style: LedgerUIFormStyle {
        var style = LedgerUIFormStyle.page
        style.top = 0
        style.foot = LedgerSpace.section
        return style
    }

    private static func insets(top: CGFloat = 0, bottom: CGFloat = 0) -> NSDirectionalEdgeInsets {
        NSDirectionalEdgeInsets(top: top, leading: LedgerSpace.page, bottom: bottom, trailing: LedgerSpace.page)
    }

    private var items: [LedgerUIFormItem] {
        guard readable else { return [] }
        if gone {
            return [.content(id: "gone", LedgerUIEmptyNote(
                symbol: "gauge.with.dots.needle.33percent", title: String(localized: "这条预算已经没有了"), detail: String(localized: "可以在预算页重新加上。")))]
        }
        let names = LedgerBudgetNames(session)
        let head = LedgerUIFormItem.content(id: "head", LedgerUIBudgetHead(
            label: label, remaining: LedgerUIEventMoney(net: MoneyText.magnitude(line.remaining), currency: line.currency, visible: session.amountsVisible),
            note: note, used: String(localized: "已用 \(figure(line.used))"), total: String(localized: "共 \(figure(line.limit))"),
            progress: LedgerUIBudgetProgress(entry, visible: session.amountsVisible), insets: Self.insets(top: LedgerSpace.medium)))
        return [head] + (line.unpriced > 0 ? [.hosted(id: "unpriced")] : []) + composition(names) + history + breakdown(names) + recent(names)
    }

    private var unpriced: some View {
        StatusBanner(message: String(localized: "有 \(line.unpriced) 笔没有到 \(line.currency) 的汇率，没有算在内。"), style: .pending)
            .padding(.top, LedgerSpace.medium)
    }

    private func heading(_ id: String, _ title: String, trailing: String? = nil, bottom: CGFloat = LedgerSpace.medium) -> LedgerUIFormItem {
        .content(id: id, LedgerUIEventHeading(title: title, trailing: trailing, insets: Self.insets(top: 28, bottom: bottom)))
    }

    private func card(_ id: String, _ rows: [LedgerUICardItem]) -> LedgerUIFormItem {
        .content(id: id, LedgerUICardRows(items: rows, insets: Self.insets(), large: dynamicTypeSize.isAccessibilitySize))
    }

    // MARK: The period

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
    private func composition(_ names: LedgerBudgetNames) -> [LedgerUIFormItem] {
        let composed = line.carried != 0 || !line.adjustments.isEmpty
        var items: [LedgerUIFormItem] = []
        if composed {
            var rows = [amountRow("each", LedgerBudgetText.every(line.period), figure(line.amount))]
            if line.carried != 0 {
                rows.append(amountRow("carried", line.carried > 0 ? String(localized: "上期剩的") : String(localized: "上期超出的"), signed(line.carried)))
            }
            rows += line.adjustments.enumerated().map { amountRow("adjustment-\($0.offset)", title($0.element), signed($0.element.amount)) }
            items = [heading("composition-heading", String(localized: "这 \(figure(line.limit)) 是这样来的")), card("composition", rows)]
        }
        if editable, line.state != .ended {
            var buttons = [LedgerUIBudgetButtons.Button(id: "budget-adjust", title: String(localized: "这一期加减"))]
            if !givers.isEmpty { buttons.append(LedgerUIBudgetButtons.Button(id: "budget-move", title: String(localized: "从别的预算挪"))) }
            items.append(.content(id: composed ? "adjust-under" : "adjust", LedgerUIBudgetButtons(
                buttons: buttons, insets: Self.insets(top: composed ? LedgerSpace.small : LedgerSpace.page), tap: LedgerUIFormAction { id in
                    adjusting = LedgerBudgetAdjustRequest(line: now.line, givers: id == "budget-move" ? givers : [], sources: report.sources)
                })))
        }
        return items
    }

    private func title(_ item: LedgerBudgetAdjustment) -> String {
        guard let other = item.with else { return String(localized: "\(LedgerEventText.monthDay(item.date))加减") }
        let names = LedgerBudgetNames(session)
        let name = report.budgets.first { $0.key == other }.map { names.title($0) } ?? names.title(other)
        return item.amount < 0 ? String(localized: "挪给\(name)") : String(localized: "从\(name)挪来")
    }

    private func amountRow(_ id: String, _ title: String, _ value: String) -> LedgerUICardItem {
        .entry(LedgerUICardEntry(id: "budget-amount-" + id, title: title, value: value, strong: false))
    }

    /// Budgets with something to give in the same currency.
    private var givers: [LedgerBudgetLine] {
        report.budgets.filter { $0.key != key && $0.currency == line.currency && $0.state == .current && $0.remaining > 0 }
    }

    // MARK: Periods

    private var history: [LedgerUIFormItem] {
        let spans = now.line.periods.filter { !report.firstMonth.isEmpty && $0.end.prefix(7) >= report.firstMonth[...] }
        guard now.line.period != .once, spans.count > 1 else { return [] }
        let before = spans.dropLast().filter { $0.limit != nil }, over = before.filter(\.isOver).count
        let trailing = before.isEmpty ? nil : over == 0 ? String(localized: "前 \(before.count) 期都没超")
            : String(localized: "前 \(before.count) 期超了 \(over) 次")
        return [heading("history-heading", String(localized: "前几期"), trailing: trailing, bottom: 0),
                .content(id: "history", LedgerUIBudgetPeriods(periods: periods(spans), insets: Self.insets(top: LedgerSpace.small), choose: LedgerUIFormAction { start in
                    day = start == now.line.start ? nil : start
                }))]
    }

    private func periods(_ spans: [LedgerBudgetSpan]) -> [LedgerUIBudgetPeriods.Period] {
        let top = Double(max(spans.map { max($0.used, $0.limit ?? 0) }.max() ?? 0, 1))
        let budget = now.line, selection = day ?? budget.start
        func figure(_ minorUnits: Int) -> String {
            LedgerBudgetText.figure(minorUnits, currency: budget.currency, home: report.currency, visible: session.amountsVisible)
        }
        return spans.map { span -> LedgerUIBudgetPeriods.Period in
            let label = LedgerBudgetText.short(span, budget.period), used = figure(span.used), selected = span.start == selection
            return LedgerUIBudgetPeriods.Period(
                id: span.start, label: label, figure: selected || span.isOver ? used : nil, used: Double(max(0, span.used)) / top,
                limit: span.limit.map { Double(max(0, $0)) / top }, over: span.isOver, selected: selected,
                spoken: span.limit.map { String(localized: "\(label)，已用 \(used)，共 \(figure($0))") } ?? String(localized: "\(label)，已用 \(used)"))
        }
    }

    private func breakdown(_ names: LedgerBudgetNames) -> [LedgerUIFormItem] {
        guard line.parts.count > 1 || line.parts.first.map({ $0.account != line.key }) ?? false else { return [] }
        return [heading("parts-heading", String(localized: "花在哪"), trailing: String(localized: "\(line.count) 笔")),
                card("parts", line.parts.map { part in
                    amountRow(part.account, part.account == line.key ? String(localized: "没细分的") : names.title(part.account), figure(part.amount))
                })]
    }

    // MARK: Transactions

    private func recent(_ names: LedgerBudgetNames) -> [LedgerUIFormItem] {
        var items: [LedgerUIFormItem] = [.content(id: "recent", LedgerUIBudgetRecent(
            hasMore: !showsAll && transactions.count > Self.preview, insets: Self.insets(top: LedgerSpace.card),
            showAll: LedgerUIFormAction { showsAll = true }))]
        if loaded, transactions.isEmpty {
            items.append(.content(id: "nothing", LedgerUIFormWords(text: String(localized: "这一期还没有流水。"), insets: Self.insets())))
        }
        return items + (showsAll ? transactions : Array(transactions.prefix(Self.preview))).map { transaction in
            .content(id: "transaction-" + transaction.id, row(transaction, names))
        }
    }

    private func row(_ transaction: LedgerTransaction, _ names: LedgerBudgetNames) -> LedgerUIBudgetTransaction {
        // Only this budget's part of a split transaction.
        let inside = transaction.postings.filter { line.covers(account: $0.account) }
        let currency = inside.first?.currency ?? line.currency
        let spent = inside.filter { ($0.currency ?? line.currency) == currency }.reduce(0) { $0 + $1.amount }
        let funding = transaction.postings.first { $0.account.hasPrefix("Assets:") || $0.account.hasPrefix("Liabilities:") }
        return LedgerUIBudgetTransaction(
            id: transaction.id, title: TransactionPresentation(transaction: transaction).title,
            detail: [LedgerEventText.monthDay(transaction.date), funding.map { names.title($0.account) }].compactMap { $0 }.joined(separator: " · "),
            amount: LedgerUIEventFigure(minorUnits: MoneyText.magnitude(spent), currency: currency, prefix: spent < 0 ? "+" : "−",
                                        token: spent < 0 ? .income : .ink, showsCurrency: currency != report.currency, visible: session.amountsVisible),
            insets: Self.insets(), tap: LedgerUIFormAction { opened = transaction })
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
