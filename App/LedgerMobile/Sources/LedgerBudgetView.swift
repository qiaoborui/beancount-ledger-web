import SwiftUI

/// 预算: one card for each budget with what is left of its period. The one put
/// first is the largest. Pushed from 更多, on a local ledger.
struct LedgerBudgetView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var overview: LedgerBudgetOverview?
    @State private var errorMessage: String?
    @State private var editing: LedgerBudgetEditRequest?
    @State private var tidying: LedgerBudgetTidyRequest?
    @State private var saving = false
    @State private var retry = 0

    private var today: String { LedgerDateRange.today(now: session.now) }
    private var readable: Bool { session.phase == .ready && !session.privacyShielded }
    private var readKey: String {
        "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)/\(session.ledger?.valuationCurrency ?? "")/\(today)/\(session.pinnedBudget ?? "")/\(retry)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LedgerSpace.small) {
                if !readable {
                    EmptyView()
                } else if let overview {
                    if overview.report.ignored > 0 {
                        StatusBanner(message: String(localized: "账本里有 \(overview.report.ignored) 条预算读不懂，没有算在内。"), style: .pending)
                            .padding(.top, 6)
                    }
                    if overview.report.budgets.isEmpty { empty(overview) } else { content(overview) }
                } else if errorMessage == nil {
                    LedgerLoadingView(title: String(localized: "正在计算预算…"))
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.bottom, LedgerSpace.section)
            .frame(maxWidth: LedgerLayout.readableContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .ledgerToast(errorMessage.map { text in
            LedgerToast(message: text, action: .init(title: String(localized: "重试")) { errorMessage = nil; retry += 1 },
                        canDismiss: overview != nil) { errorMessage = nil }
        })
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("budget-page")
        .ledgerSubpageChrome(String(localized: "预算"), actions: AnyView(actions))
        .environment(\.ledgerBarlessPush, true)
        .task(id: readKey) { await load() }
        .sheet(item: $editing) { request in
            LedgerBudgetEditor(request: request).ledgerPrivacyProtectedSheet()
        }
        .sheet(item: $tidying) { request in
            LedgerBudgetTidyView(request: request).ledgerPrivacyProtectedSheet()
        }
    }

    @ViewBuilder private var actions: some View {
        if let overview, session.canEditBudgets {
            Button { editing = LedgerBudgetEditRequest(report: overview.report) } label: {
                Image(systemName: "plus").font(.system(size: 17)).frame(width: 44, height: 44).foregroundStyle(BalancedPalette.ink)
            }
            .accessibilityLabel("新预算")
            .accessibilityIdentifier("budget-add")
        }
    }

    // MARK: Content

    @ViewBuilder private func content(_ overview: LedgerBudgetOverview) -> some View {
        let home = overview.report.currency
        tidyRow(overview)
        if let lead = overview.lead {
            NavigationLink { LedgerBudgetDetailView(entry: lead, report: overview.report) } label: { LedgerBudgetLeadCard(entry: lead, home: home) }
                .buttonStyle(LedgerCardPressStyle(cornerRadius: LedgerRound.card))
                .accessibilityIdentifier("budget-row-" + lead.id)
        }
        grid {
            ForEach(overview.others + overview.upcoming) { tile($0, overview.report) }
            if session.canEditBudgets { addTile(overview.report) }
        }
        unbudgeted(overview.report)
        if overview.others.contains(where: { $0.mark != nil }) || overview.lead?.mark != nil {
            Text("竖线是今天。条越过竖线，就是花得比日子快。").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        if !overview.ended.isEmpty {
            LedgerEventHeading(title: String(localized: "已结束")).padding(.top, LedgerSpace.page).padding(.bottom, 4)
            grid { ForEach(overview.ended) { tile($0, overview.report) } }
        }
    }

    private func grid(@ViewBuilder _ content: () -> some View) -> some View {
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: LedgerSpace.small), count: columns),
                         spacing: LedgerSpace.small, content: content)
    }

    private func tile(_ entry: LedgerBudgetEntry, _ report: LedgerBudgetReport) -> some View {
        NavigationLink { LedgerBudgetDetailView(entry: entry, report: report) } label: { LedgerBudgetTile(entry: entry, home: report.currency) }
            .buttonStyle(LedgerCardPressStyle(cornerRadius: LedgerRound.card))
            .accessibilityIdentifier("budget-row-" + entry.id)
    }

    private func addTile(_ report: LedgerBudgetReport) -> some View {
        Button { editing = LedgerBudgetEditRequest(report: report) } label: {
            VStack(spacing: LedgerSpace.small) {
                Image(systemName: "plus").font(.system(size: 18)).accessibilityHidden(true)
                Text("新预算").balancedFont(size: LedgerType.body, weight: .medium)
            }
            .foregroundStyle(BalancedPalette.ink)
            .frame(maxWidth: .infinity, minHeight: LedgerBudgetTile.height)
            .overlay { RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous).strokeBorder(BalancedPalette.ruleStrong) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("budget-add-tile")
    }

    @ViewBuilder private func tidyRow(_ overview: LedgerBudgetOverview) -> some View {
        let groups = session.canEditBudgets && !session.declinedBudgetTidy ? LedgerBudgetMerge.groups(overview.report) : []
        if !groups.isEmpty {
            let count = overview.report.budgets.count
            Button { tidying = LedgerBudgetTidyRequest(report: overview.report, groups: groups) } label: {
                LedgerCard {
                    LedgerCardRow(systemImage: nil, title: String(localized: "\(count) 条预算可以合成 \(LedgerBudgetTidyRequest.count(count, merging: groups)) 条"),
                                  detail: String(localized: "按大类合起来，少几条要看的"))
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("budget-tidy")
        }
    }

    @ViewBuilder private func unbudgeted(_ report: LedgerBudgetReport) -> some View {
        if let first = report.unbudgeted.first {
            let name = LedgerBudgetNames(session).title(first.account), count = report.unbudgeted.count
            NavigationLink { LedgerBudgetUnbudgetedView(report: report) } label: {
                LedgerCard {
                    LedgerCardRow(systemImage: nil, title: String(localized: "没有预算管的支出"),
                                  detail: count == 1 ? String(localized: "本月，\(name)") : String(localized: "本月，\(name)等 \(count) 类")) {
                        HStack(spacing: 6) {
                            Text(LedgerBudgetText.figure(report.unbudgeted.reduce(0) { $0 + $1.amount }, currency: report.currency,
                                                         home: report.currency, visible: session.amountsVisible))
                                .balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                            LedgerCardChevron()
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("budget-unbudgeted")
        }
    }

    // MARK: First use

    @ViewBuilder private func empty(_ overview: LedgerBudgetOverview) -> some View {
        let report = overview.report, suggestions = report.suggestions
        if suggestions.isEmpty {
            VStack(spacing: 4) {
                BalancedEmptyState(glyph: "gauge.with.dots.needle.33percent", title: String(localized: "还没有预算"),
                                   detail: String(localized: "给常花钱的地方定个上限，这里会告诉你花得快不快。"))
                if session.canEditBudgets { fillIn(report, title: String(localized: "新预算"), prominent: true) }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("先按平时的花法来一份").balancedFont(size: LedgerType.title, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                Text("下面是近 3 个月每类的月均，凑成了整数。用它开始，之后随时能改。")
                    .balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, LedgerSpace.section)
            .padding(.bottom, LedgerSpace.small)
            let names = LedgerBudgetNames(session)
            LedgerCard {
                ForEach(suggestions) { item in
                    LedgerCardRow(systemImage: names.icon(item.account), title: names.title(item.account)) {
                        Text(LedgerBudgetText.figure(item.amount, currency: report.currency, home: report.currency, visible: session.amountsVisible))
                            .balancedFont(size: LedgerType.body).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if session.canEditBudgets {
                Button { Task { await accept(report) } } label: {
                    PrimaryButtonLabel(title: String(localized: "就用这份"), loading: saving)
                }
                .buttonStyle(.plain)
                .disabled(saving)
                .padding(.top, LedgerSpace.card)
                .accessibilityIdentifier("budget-accept")
                fillIn(report, title: String(localized: "自己填"), prominent: false).disabled(saving)
            }
        }
    }

    private func fillIn(_ report: LedgerBudgetReport, title: String, prominent: Bool) -> some View {
        Button { editing = LedgerBudgetEditRequest(report: report) } label: {
            Text(title).balancedFont(size: LedgerType.body, weight: prominent ? .semibold : .medium)
                .foregroundStyle(prominent ? BalancedPalette.onFill : BalancedPalette.ink)
                .padding(.horizontal, 20)
                .frame(minHeight: 44)
                .background(prominent ? BalancedPalette.fill : .clear, in: Capsule())
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("budget-fill-in")
    }

    private func accept(_ report: LedgerBudgetReport) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await session.saveBudgets(report.suggestions.map { item in
                var draft = LedgerBudgetDraft(currency: report.currency)
                draft.accounts = [item.account]
                draft.amount = item.amount
                return .save(draft, replacing: nil)
            }, sources: report.sources)
            LedgerFeedback.selection()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Reading

    private func load() async {
        guard readable else { return }
        do {
            let next = try await session.budget()
            guard !Task.isCancelled else { return }
            overview = next
            errorMessage = nil
        } catch is CancellationError {
            // A newer read or a lock took its place.
        } catch {
            guard !Task.isCancelled else { return }
            overview = nil
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Cards

/// The budget put first.
private struct LedgerBudgetLeadCard: View {
    @EnvironmentObject private var session: LedgerSession
    let entry: LedgerBudgetEntry
    let home: String

    private var line: LedgerBudgetLine { entry.line }

    private func figure(_ minorUnits: Int) -> String {
        LedgerBudgetText.figure(minorUnits, currency: line.currency, home: home, visible: session.amountsVisible)
    }

    var body: some View {
        let names = LedgerBudgetNames(session)
        LedgerCard(padding: LedgerSpace.card) {
            VStack(alignment: .leading, spacing: LedgerSpace.medium) {
                HStack(spacing: LedgerSpace.small) {
                    Image(systemName: names.icon(line)).font(.system(size: 17)).frame(width: 24).accessibilityHidden(true)
                    Text(names.title(line)).balancedFont(size: LedgerType.body, weight: .medium).lineLimit(1)
                    Spacer(minLength: LedgerSpace.small)
                    Text(LedgerBudgetText.when(entry)).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(1)
                }
                .foregroundStyle(BalancedPalette.ink)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(line.isOver ? "超" : "剩").balancedFont(size: LedgerType.body)
                    Text(figure(MoneyText.magnitude(line.remaining))).balancedFont(size: LedgerType.hero, weight: .medium).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Spacer(minLength: LedgerSpace.small)
                    if let note = LedgerBudgetText.pace(entry, figure: { figure($0) }) {
                        Text(note).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta).lineLimit(1)
                    }
                }
                .foregroundStyle(line.isOver ? BalancedPalette.expense : BalancedPalette.ink)
                LedgerBudgetBar(entry: entry, height: 6, visible: session.amountsVisible)
                HStack {
                    Text("已用 \(figure(line.used))")
                    Spacer(minLength: LedgerSpace.small)
                    Text("共 \(figure(line.limit))")
                }
                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One of the others, two to a row.
private struct LedgerBudgetTile: View {
    static let height: CGFloat = 134

    @EnvironmentObject private var session: LedgerSession
    let entry: LedgerBudgetEntry
    let home: String

    private var line: LedgerBudgetLine { entry.line }

    private func figure(_ minorUnits: Int) -> String {
        LedgerBudgetText.figure(minorUnits, currency: line.currency, home: home, visible: session.amountsVisible)
    }

    private var note: String {
        if line.state == .upcoming { return String(localized: "到 \(LedgerEventText.monthDay(line.end))") }
        let total = String(localized: "共 \(figure(line.limit))")
        if line.state == .ended { return total }
        if let fixed = entry.fixed {
            return total + String(localized: "，") + (LedgerBudgetText.fixed(fixed) ?? String(localized: "固定支出"))
        }
        if line.carried != 0 { return total + String(localized: "，") + LedgerBudgetText.carried(line) }
        return total + String(localized: "，") + String(localized: "还有 \(entry.daysLeft ?? 0) 天")
    }

    var body: some View {
        let names = LedgerBudgetNames(session)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: names.icon(line)).font(.system(size: 15)).frame(width: 22).accessibilityHidden(true)
                Text(names.title(line)).balancedFont(size: LedgerType.body, weight: .medium).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 4)
                Text(line.period == .once ? LedgerEventText.short(line.start) : LedgerBudgetText.every(line.period))
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(1).fixedSize()
            }
            .foregroundStyle(BalancedPalette.ink)
            Spacer(minLength: LedgerSpace.small)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if line.state != .upcoming { Text(line.isOver ? "超" : "剩").balancedFont(size: LedgerType.body) }
                Text(figure(line.state == .upcoming ? line.limit : MoneyText.magnitude(line.remaining)))
                    .balancedFont(size: LedgerType.title, weight: .medium).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            }
            .foregroundStyle(line.isOver ? BalancedPalette.expense : BalancedPalette.ink)
            Text(note).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta).lineLimit(1).minimumScaleFactor(0.8)
            LedgerBudgetBar(entry: entry, height: 4, visible: session.amountsVisible).padding(.top, 6)
        }
        .padding(LedgerSpace.card)
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
        .background(LedgerCardPalette.surface, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Spent of the budget, with a mark at today unless it keeps no pace.
struct LedgerBudgetBar: View {
    let entry: LedgerBudgetEntry
    var height: CGFloat = 6
    var visible = true

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(BalancedPalette.ruleStrong).frame(height: height)
                Capsule().fill(entry.line.isOver ? BalancedPalette.expense : BalancedPalette.chartAccent)
                    .frame(width: visible ? proxy.size.width * min(1, entry.line.ratio) : 0, height: height)
                if let mark = entry.mark {
                    Capsule().fill(BalancedPalette.ink).frame(width: 2, height: height + 8)
                        .offset(x: min(proxy.size.width * mark, proxy.size.width - 2))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: height + 8)
        .accessibilityHidden(true)
    }
}

// MARK: - Words

/// Budgets and categories by the name and symbol they have elsewhere.
@MainActor
struct LedgerBudgetNames {
    private let accounts: [LedgerAccount]

    init(_ session: LedgerSession) { accounts = session.ledger?.accounts ?? [] }

    func title(_ line: LedgerBudgetLine) -> String { LedgerBudgetName.title(line, accounts: accounts) }
    func title(_ path: String) -> String { LedgerBudgetName.title(path, accounts: accounts) }

    func icon(_ line: LedgerBudgetLine) -> String {
        if line.period == .once { return "suitcase" }
        return line.accounts.first.map { icon($0) } ?? (line.tags.isEmpty ? line.paidFrom.isEmpty ? "square.grid.2x2" : "creditcard" : "tag")
    }

    func icon(_ path: String) -> String {
        accounts.first { $0.account == path }.map { LedgerCategoryList.icon(for: $0, kind: .expense) }
            ?? LedgerCategoryList.icon(forAccount: path, kind: .expense)
    }

    /// What a budget says it covers when it is not given a name.
    func suggestion(_ draft: LedgerBudgetDraft) -> String {
        let parts = draft.accounts.isEmpty ? draft.tags.isEmpty ? draft.paidFrom.map { title($0) } : draft.tags : draft.accounts.map { title($0) }
        let name = parts.isEmpty ? String(localized: "所有支出") : parts.prefix(3).joined(separator: "、")
        return LedgerBudgetDraft.cleaned(name: name)
    }

    /// Open expense accounts, and the first-level categories over them.
    func categories(besides taken: [String]) -> [LedgerAccountChoice] {
        let open = accounts.filter { $0.active && $0.account.hasPrefix("Expenses:") }
        let known = Set(open.map(\.account))
        let parents = Set(open.map { $0.account.split(separator: ":").prefix(2).joined(separator: ":") }).subtracting(known)
        return choices(open, besides: taken)
            + parents.subtracting(taken).sorted().map { LedgerAccountChoice(account: $0, label: title($0), group: "", active: true) }
    }

    func payingAccounts(besides taken: [String]) -> [LedgerAccountChoice] {
        choices(accounts.filter { $0.active && ($0.account.hasPrefix("Assets:") || $0.account.hasPrefix("Liabilities:")) }, besides: taken)
    }

    private func choices(_ accounts: [LedgerAccount], besides taken: [String]) -> [LedgerAccountChoice] {
        accounts.filter { !taken.contains($0.account) }
            .map { LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: true) }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
}

enum LedgerBudgetText {
    /// A whole amount, with its currency only when it is not the page's.
    static func figure(_ minorUnits: Int, currency: String, home: String, visible: Bool) -> String {
        guard visible else { return "••••" }
        return MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: currency != home, maximumFractionDigits: 0)
            .replacingOccurrences(of: "-", with: "−")
    }

    static func every(_ period: LedgerBudgetPeriod) -> String {
        switch period {
        case .weekly: String(localized: "每周")
        case .monthly: String(localized: "每月")
        case .quarterly: String(localized: "每季")
        case .yearly: String(localized: "每年")
        case .once: String(localized: "一段时间")
        }
    }

    static func this(_ period: LedgerBudgetPeriod) -> String {
        switch period {
        case .weekly: String(localized: "本周")
        case .monthly: String(localized: "本月")
        case .quarterly: String(localized: "本季")
        case .yearly: String(localized: "今年")
        case .once: String(localized: "这段时间")
        }
    }

    /// "每月，还有 8 天"
    static func when(_ entry: LedgerBudgetEntry) -> String {
        guard let left = entry.daysLeft else { return LedgerEventText.range(entry.line.start, entry.line.end) }
        return String(localized: "\(every(entry.line.period))，还有 \(left) 天")
    }

    /// What a day can have, or where the recurring entries are.
    static func pace(_ entry: LedgerBudgetEntry, figure: (Int) -> String) -> String? {
        if let fixed = entry.fixed { return self.fixed(fixed) }
        guard !entry.line.isOver, let perDay = entry.perDay else { return nil }
        return String(localized: "每天可花 \(figure(perDay))")
    }

    static func fixed(_ fixed: LedgerBudgetFixed) -> String? {
        fixed.pending > 0 ? String(localized: "还有 \(fixed.pending) 笔没记")
            : fixed.paid.map { String(localized: "\(LedgerEventText.monthDay($0))已付") }
    }

    static func carried(_ line: LedgerBudgetLine) -> String {
        line.carried < 0 ? String(localized: "已扣上期超出的") : String(localized: "含上期剩的")
    }

    /// The label under a bar: "12月", "Q4", "12/21", "2026".
    static func short(_ span: LedgerBudgetSpan, _ period: LedgerBudgetPeriod) -> String {
        switch period {
        case .monthly: LedgerDateLabel.month(number: month(span))
        case .quarterly: "Q\((month(span) + 2) / 3)"
        case .yearly: String(span.start.prefix(4))
        case .weekly, .once: LedgerEventText.short(span.start)
        }
    }

    private static func month(_ span: LedgerBudgetSpan) -> Int { Int(span.start.dropFirst(5).prefix(2)) ?? 1 }

    /// The period in full: "2026年12月", "12月21日 – 12月27日".
    static func name(of line: LedgerBudgetLine) -> String {
        guard line.period == .monthly, let date = LedgerDateRange.parse(line.start) else { return LedgerEventText.range(line.start, line.end) }
        return LedgerDateLabel.yearMonth(date)
    }
}
