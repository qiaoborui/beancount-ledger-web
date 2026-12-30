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
    @State private var opened: Opened?
    @State private var unbudgeted: LedgerBudgetReport?

    /// A budget to push, with the report it was read in.
    private struct Opened {
        let entry: LedgerBudgetEntry
        let report: LedgerBudgetReport
    }

    private var today: String { LedgerDateRange.today(now: session.now) }
    private var readable: Bool { session.phase == .ready && !session.privacyShielded }
    private var readKey: String {
        "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)/\(session.ledger?.valuationCurrency ?? "")/\(today)/\(session.pinnedBudget ?? "")/\(retry)"
    }

    var body: some View {
        LedgerUICardFormPage(identifier: "budget-page", margin: LedgerSpace.page, bottom: LedgerSpace.section, parts: parts,
                             host: { id in AnyView(hosted(id)) })
        .frame(maxWidth: LedgerLayout.readableContentWidth)
        .frame(maxWidth: .infinity)
        .background(BalancedPalette.page.ignoresSafeArea())
        .ledgerToast(errorMessage.map { text in
            LedgerToast(message: text, action: .init(title: String(localized: "重试")) { errorMessage = nil; retry += 1 },
                        canDismiss: overview != nil) { errorMessage = nil }
        })
        .ledgerSubpageChrome(String(localized: "预算"), actions: AnyView(actions))
        .environment(\.ledgerBarlessPush, true)
        .task(id: readKey) { await load() }
        .sheet(item: $editing) { request in
            LedgerBudgetEditor(request: request).ledgerPrivacyProtectedSheet()
        }
        .sheet(item: $tidying) { request in
            LedgerBudgetTidyView(request: request).ledgerPrivacyProtectedSheet()
        }
        .modifier(LedgerDocumentPush(value: $opened) { LedgerBudgetDetailView(entry: $0.entry, report: $0.report) })
        .modifier(LedgerDocumentPush(value: $unbudgeted) { LedgerBudgetUnbudgetedView(report: $0) })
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

    private var parts: [LedgerUICardPart] {
        guard readable else { return [] }
        guard let overview else { return errorMessage == nil ? [.hosted(id: "loading")] : [] }
        var parts: [LedgerUICardPart] = []
        if overview.report.ignored > 0 { parts.append(.hosted(id: "ignored", key: "\(overview.report.ignored)")) }
        return parts + (overview.report.budgets.isEmpty ? empty(overview.report) : content(overview))
    }

    /// What the kit does not draw: the states of reading the ledger.
    @ViewBuilder private func hosted(_ id: String) -> some View {
        if id == "ignored" {
            StatusBanner(message: String(localized: "账本里有 \(overview?.report.ignored ?? 0) 条预算读不懂，没有算在内。"), style: .pending)
                .padding(.top, 6)
        } else {
            LedgerLoadingView(title: String(localized: "正在计算预算…"))
        }
    }

    private func content(_ overview: LedgerBudgetOverview) -> [LedgerUICardPart] {
        let report = overview.report, names = LedgerBudgetNames(session)
        var parts = tidyParts(report)
        if let lead = overview.lead { parts.append(.content(id: "lead", card(lead, report, names), gap: LedgerSpace.small)) }
        let tiles = (overview.others + overview.upcoming).map { tile($0, report, names) }
        if !tiles.isEmpty || session.canEditBudgets {
            let add = session.canEditBudgets ? LedgerUIFormAction<Void> { editing = LedgerBudgetEditRequest(report: report) } : nil
            parts.append(.content(id: "tiles", grid(tiles, of: overview, add: add), gap: LedgerSpace.small))
        }
        parts += unbudgetedParts(report, names)
        if overview.others.contains(where: { $0.mark != nil }) || overview.lead?.mark != nil {
            parts.append(.content(id: "today", LedgerUIFormWords(text: String(localized: "竖线是今天。条越过竖线，就是花得比日子快。"), insets: .zero),
                                  gap: LedgerSpace.medium))
        }
        if !overview.ended.isEmpty {
            parts.append(.content(id: "ended-heading", LedgerUIEventHeading(
                title: String(localized: "已结束"),
                insets: NSDirectionalEdgeInsets(top: LedgerSpace.page, leading: 0, bottom: 4, trailing: 0)), gap: LedgerSpace.small))
            parts.append(.content(id: "ended", grid(overview.ended.map { tile($0, report, names) }, of: overview, add: nil), gap: LedgerSpace.small))
        }
        return parts
    }

    private func grid(_ tiles: [LedgerUIBudgetTiles.Tile], of overview: LedgerBudgetOverview, add: LedgerUIFormAction<Void>?) -> LedgerUIBudgetTiles {
        LedgerUIBudgetTiles(tiles: tiles, large: dynamicTypeSize.isAccessibilitySize, open: LedgerUIFormAction { id in
            guard let entry = (overview.others + overview.upcoming + overview.ended).first(where: { $0.id == id }) else { return }
            opened = Opened(entry: entry, report: overview.report)
        }, add: add)
    }

    private func figure(_ minorUnits: Int, _ line: LedgerBudgetLine, _ report: LedgerBudgetReport) -> String {
        LedgerBudgetText.figure(minorUnits, currency: line.currency, home: report.currency, visible: session.amountsVisible)
    }

    private func card(_ entry: LedgerBudgetEntry, _ report: LedgerBudgetReport, _ names: LedgerBudgetNames) -> LedgerUIBudgetLead {
        let line = entry.line
        return LedgerUIBudgetLead(
            id: entry.id, symbol: names.icon(line), title: names.title(line), when: LedgerBudgetText.when(entry),
            word: line.isOver ? String(localized: "超") : String(localized: "剩"),
            figure: figure(MoneyText.magnitude(line.remaining), line, report),
            note: LedgerBudgetText.pace(entry, figure: { figure($0, line, report) }),
            used: String(localized: "已用 \(figure(line.used, line, report))"), total: String(localized: "共 \(figure(line.limit, line, report))"),
            progress: LedgerUIBudgetProgress(entry, visible: session.amountsVisible),
            tap: LedgerUIFormAction { opened = Opened(entry: entry, report: report) })
    }

    private func tile(_ entry: LedgerBudgetEntry, _ report: LedgerBudgetReport, _ names: LedgerBudgetNames) -> LedgerUIBudgetTiles.Tile {
        let line = entry.line, upcoming = line.state == .upcoming
        return LedgerUIBudgetTiles.Tile(
            id: entry.id, symbol: names.icon(line), title: names.title(line),
            period: line.period == .once ? LedgerEventText.short(line.start) : LedgerBudgetText.every(line.period),
            word: upcoming ? nil : line.isOver ? String(localized: "超") : String(localized: "剩"),
            figure: figure(upcoming ? line.limit : MoneyText.magnitude(line.remaining), line, report), note: note(entry, report),
            progress: LedgerUIBudgetProgress(entry, visible: session.amountsVisible))
    }

    private func note(_ entry: LedgerBudgetEntry, _ report: LedgerBudgetReport) -> String {
        let line = entry.line
        if line.state == .upcoming { return String(localized: "到 \(LedgerEventText.monthDay(line.end))") }
        let total = String(localized: "共 \(figure(line.limit, line, report))")
        if line.state == .ended { return total }
        if let fixed = entry.fixed {
            return total + String(localized: "，") + (LedgerBudgetText.fixed(fixed) ?? String(localized: "固定支出"))
        }
        if line.carried != 0 { return total + String(localized: "，") + LedgerBudgetText.carried(line) }
        return total + String(localized: "，") + String(localized: "还有 \(entry.daysLeft ?? 0) 天")
    }

    private func tidyParts(_ report: LedgerBudgetReport) -> [LedgerUICardPart] {
        let groups = session.canEditBudgets && !session.declinedBudgetTidy ? LedgerBudgetMerge.groups(report) : []
        guard !groups.isEmpty else { return [] }
        let count = report.budgets.count
        return [.card(id: "tidy", [.entry(LedgerUICardEntry(
            id: "budget-tidy", title: String(localized: "\(count) 条预算可以合成 \(LedgerBudgetTidyRequest.count(count, merging: groups)) 条"),
            detail: String(localized: "按大类合起来，少几条要看的"), chevron: true,
            tap: LedgerUIFormAction { tidying = LedgerBudgetTidyRequest(report: report, groups: groups) }))], gap: LedgerSpace.small)]
    }

    private func unbudgetedParts(_ report: LedgerBudgetReport, _ names: LedgerBudgetNames) -> [LedgerUICardPart] {
        guard let first = report.unbudgeted.first else { return [] }
        let name = names.title(first.account), count = report.unbudgeted.count
        return [.card(id: "unbudgeted", [.entry(LedgerUICardEntry(
            id: "budget-unbudgeted", title: String(localized: "没有预算管的支出"),
            detail: count == 1 ? String(localized: "本月，\(name)") : String(localized: "本月，\(name)等 \(count) 类"),
            value: LedgerBudgetText.figure(report.unbudgeted.reduce(0) { $0 + $1.amount }, currency: report.currency,
                                           home: report.currency, visible: session.amountsVisible),
            chevron: true, spacing: 6, tap: LedgerUIFormAction { unbudgeted = report }))], gap: LedgerSpace.small)]
    }

    // MARK: First use

    private func empty(_ report: LedgerBudgetReport) -> [LedgerUICardPart] {
        let fillIn = LedgerUIFormAction<Void> { editing = LedgerBudgetEditRequest(report: report) }
        if report.suggestions.isEmpty {
            let note = LedgerUICardPart.content(id: "empty", LedgerUIEmptyNote(
                symbol: "gauge.with.dots.needle.33percent", title: String(localized: "还没有预算"),
                detail: String(localized: "给常花钱的地方定个上限，这里会告诉你花得快不快。")), gap: LedgerSpace.small)
            return [note] + (session.canEditBudgets ? [.capsule(id: "budget-fill-in", title: String(localized: "新预算"), tap: fillIn)] : [])
        }
        let names = LedgerBudgetNames(session)
        let rows = report.suggestions.map { item in
            LedgerUICardItem.entry(LedgerUICardEntry(
                id: "suggestion-" + item.account, symbol: names.icon(item.account), title: names.title(item.account),
                value: LedgerBudgetText.figure(item.amount, currency: report.currency, home: report.currency, visible: session.amountsVisible),
                strong: false))
        }
        var parts: [LedgerUICardPart] = [
            .content(id: "intro", LedgerUIBudgetIntro(
                title: String(localized: "先按平时的花法来一份"), detail: String(localized: "下面是近 3 个月每类的月均，凑成了整数。用它开始，之后随时能改。"),
                insets: NSDirectionalEdgeInsets(top: LedgerSpace.section, leading: 0, bottom: LedgerSpace.small, trailing: 0)), gap: LedgerSpace.small),
            .card(id: "suggestions", rows, gap: LedgerSpace.small),
        ]
        if session.canEditBudgets {
            parts.append(.primary(id: "budget-accept", title: String(localized: "就用这份"), busy: saving, gap: LedgerSpace.small + LedgerSpace.card,
                                  tap: LedgerUIFormAction { Task { await accept(report) } }))
            parts.append(.plain(id: "budget-fill-in", title: String(localized: "自己填"), enabled: !saving, tap: fillIn))
        }
        return parts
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

// MARK: - The bar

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
