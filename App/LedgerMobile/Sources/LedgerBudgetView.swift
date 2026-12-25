import SwiftUI

/// 预算: what is left this month, then one band per category with a line at
/// today running through them all. A band past the line is spent faster than
/// the days go by. Pushed from 更多, on a local ledger.
struct LedgerBudgetView: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var month: String?
    @State private var overview: LedgerBudgetOverview?
    @State private var errorMessage: String?
    @State private var editing: LedgerBudgetEditRequest?
    @State private var saving = false
    @State private var retry = 0

    init(month: String? = nil) { _month = State(initialValue: month) }

    private var today: String { LedgerDateRange.today(now: session.now) }
    private var thisMonth: String { LedgerBudgetMonth.of(today) }
    private var shown: String { month ?? thisMonth }
    private var readable: Bool { session.phase == .ready && !session.privacyShielded }
    private var readKey: String {
        "\(session.localGlobalSearchInvalidation)/\(session.phase)/\(session.privacyShielded)/\(session.ledger?.valuationCurrency ?? "")/\(shown)/\(today)/\(retry)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let errorMessage {
                    StatusBanner(message: errorMessage) { self.errorMessage = nil; retry += 1 }.padding(.top, 6)
                }
                if !readable {
                    EmptyView()
                } else if let overview {
                    if overview.report.ignored > 0 {
                        StatusBanner(message: String(localized: "有 \(overview.report.ignored) 条预算不是按月的支出预算，没有算在内。"), style: .pending)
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
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("budget-page")
        .ledgerSubpageChrome(String(localized: "预算"), actions: AnyView(actions))
        .environment(\.ledgerBarlessPush, true)
        .task(id: readKey) { await load() }
        .sheet(item: $editing) { request in
            LedgerBudgetEditor(overview: request.overview, seeds: request.seeds).ledgerPrivacyProtectedSheet()
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            Menu {
                Picker("月份", selection: Binding(get: { shown }, set: { month = $0 == thisMonth ? nil : $0 })) {
                    ForEach(months, id: \.self) { Text(LedgerBudgetText.month($0, relativeTo: today)).tag($0) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(LedgerBudgetText.month(shown, relativeTo: today)).balancedFont(size: LedgerType.note, weight: .medium)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(BalancedPalette.ink)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(BalancedPalette.sunken, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(String(localized: "选择月份，当前为\(LedgerBudgetText.month(shown, relativeTo: today))"))
            .accessibilityIdentifier("budget-month")
            // Past months keep the budgets they had.
            if shown == thisMonth, let overview, overview.report.month == shown, !overview.report.budgets.isEmpty {
                Button { editing = LedgerBudgetEditRequest(overview: overview) } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 16)).frame(width: 44, height: 44)
                        .foregroundStyle(BalancedPalette.ink)
                }
                .disabled(!session.canEditBudgets)
                .accessibilityLabel("编辑预算")
                .accessibilityIdentifier("budget-edit")
            }
        }
    }

    /// This month and up to a year back, as far as the ledger goes.
    private var months: [String] {
        let first = overview?.report.firstMonth ?? ""
        return (0..<12).map { LedgerBudgetMonth.shifted(thisMonth, by: -$0) }
            .filter { $0 == thisMonth || $0 == shown || !first.isEmpty && $0 >= first }
    }

    // MARK: Content

    @ViewBuilder private func content(_ overview: LedgerBudgetOverview) -> some View {
        header(overview)
        LedgerBudgetFigures(items: figures(overview)).padding(.top, LedgerSpace.card)
        if !overview.everyday.isEmpty {
            LedgerEventHeading(title: String(localized: "日常"), trailing: pair(LedgerBudgetOverview.sum(overview.everyday)))
                .padding(.top, 28)
                .padding(.bottom, LedgerSpace.medium)
            LedgerBudgetBands(overview: overview)
        }
        if !overview.fixed.isEmpty {
            LedgerEventHeading(title: String(localized: "固定"), trailing: pair(LedgerBudgetOverview.sum(overview.fixed.map(\.line))))
                .padding(.top, 28)
                .padding(.bottom, LedgerSpace.medium)
            LedgerCard {
                ForEach(overview.fixed, id: \.line.account) { fixed in
                    NavigationLink { LedgerBudgetDetailView(account: fixed.line.account, overview: overview) } label: {
                        fixedRow(fixed)
                    }
                    .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
                    .accessibilityIdentifier("budget-row-" + fixed.line.account)
                }
            }
        }
        unbudgeted(overview)
        if overview.day != nil { LedgerBudgetReminderCard().padding(.top, LedgerSpace.medium) }
    }

    private func header(_ overview: LedgerBudgetOverview) -> some View {
        let over = overview.remaining < 0, current = overview.day != nil
        let label = current
            ? over ? String(localized: "本月超出") : String(localized: "本月还能花")
            : over ? String(localized: "这个月超出") : String(localized: "这个月省下")
        return VStack(alignment: .leading, spacing: 2) {
            Text(label).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            BalancedAmount(minorUnits: MoneyText.magnitude(overview.remaining), currency: overview.report.currency, size: LedgerType.hero,
                           color: over ? BalancedPalette.expense : BalancedPalette.ink, showsCurrency: true, currencyScale: 0.62)
            Text("已用 \(figure(overview.used))，预算 \(figure(overview.total))")
                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
        }
        .padding(.top, LedgerSpace.medium)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("budget-remaining")
    }

    private func figures(_ overview: LedgerBudgetOverview) -> [LedgerBudgetFigures.Item] {
        if let left = overview.daysLeft, let perDay = overview.perDay {
            var items = [LedgerBudgetFigures.Item(title: String(localized: "每天可花"), value: figure(perDay)),
                         .init(title: String(localized: "还有"), value: String(localized: "\(left) 天"))]
            if let projected = overview.report.projected {
                items.append(.init(title: String(localized: "月底预计"), value: figure(projected), alert: projected > overview.total))
            }
            return items
        }
        let over = overview.report.budgets.filter(\.isOver).count
        return [.init(title: String(localized: "平均每天"), value: figure(overview.used / overview.days)),
                .init(title: String(localized: "超出预算"), value: String(localized: "\(over) 类"), alert: over > 0),
                .init(title: String(localized: "没设预算的"), value: figure(overview.report.unbudgeted.reduce(0) { $0 + $1.current }))]
    }

    private func fixedRow(_ fixed: LedgerBudgetFixed) -> some View {
        let names = LedgerBudgetNames(session), line = fixed.line
        let detail = fixed.pending > 0 ? String(localized: "还有 \(fixed.pending) 笔没记")
            : fixed.paid.map { String(localized: "\(LedgerEventText.monthDay($0))已付") }
        return LedgerCardRow(systemImage: names.icon(line.account), title: names.title(line.account), detail: detail) {
            HStack(spacing: 4) {
                Text(figure(line.used)).foregroundStyle(line.isOver ? BalancedPalette.expense : BalancedPalette.ink)
                Text(verbatim: "/ " + LedgerBudgetText.amount(line, visible: session.amountsVisible)).foregroundStyle(BalancedPalette.meta)
            }
            .balancedFont(size: LedgerType.body).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func unbudgeted(_ overview: LedgerBudgetOverview) -> some View {
        let items = overview.report.unbudgeted.sorted { $0.current > $1.current }
        if !items.isEmpty {
            let names = LedgerBudgetNames(session)
            let total = figure(items.reduce(0) { $0 + $1.current })
            let text = items.count == 1 ? String(localized: "\(names.title(items[0].account))没设预算，花了 \(total)，不算在内")
                : String(localized: "\(names.title(items[0].account))等 \(items.count) 类没设预算，花了 \(total)，不算在内")
            HStack(spacing: LedgerSpace.medium) {
                Text(text).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if overview.day != nil, session.canEditBudgets {
                    Button {
                        editing = LedgerBudgetEditRequest(overview: overview, seeds: items.map { item in
                            .init(account: item.account, minorUnits: overview.report.average(item.spending).map(LedgerBudgetReport.rounded) ?? 0)
                        })
                    } label: {
                        HStack(spacing: 3) {
                            Text("加预算").balancedFont(size: LedgerType.note, weight: .medium)
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(BalancedPalette.ink)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("budget-add-unbudgeted")
                }
            }
            .padding(.top, LedgerSpace.medium)
        }
    }

    // MARK: First use

    @ViewBuilder private func empty(_ overview: LedgerBudgetOverview) -> some View {
        let suggestions = overview.report.suggestions
        if overview.day == nil {
            BalancedEmptyState(glyph: "gauge.with.dots.needle.33percent", title: String(localized: "这个月没有预算"),
                               detail: String(localized: "回到本月可以设一份。"))
        } else if suggestions.isEmpty {
            VStack(spacing: 4) {
                BalancedEmptyState(glyph: "gauge.with.dots.needle.33percent", title: String(localized: "还没有预算"),
                                   detail: String(localized: "给常花钱的分类各定一个每月上限，这里会告诉你花得快不快。"))
                if session.canEditBudgets { fillIn(overview, title: String(localized: "设置预算"), prominent: true) }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("先按平时的花法来一份").balancedFont(size: LedgerType.title, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                Text("下面是近 3 个月每类的月均，凑成了整数。用它开始，之后随时能改。")
                    .balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, LedgerSpace.section)
            .padding(.bottom, LedgerSpace.card)
            let names = LedgerBudgetNames(session)
            LedgerCard {
                ForEach(suggestions) { item in
                    LedgerCardRow(systemImage: names.icon(item.account), title: names.title(item.account)) {
                        Text(figure(item.amount)).balancedFont(size: LedgerType.body).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                    }
                    .accessibilityElement(children: .combine)
                }
                LedgerCardRow(systemImage: nil, title: String(localized: "每月合计")) {
                    Text(figure(suggestions.reduce(0) { $0 + $1.amount }))
                        .balancedFont(size: LedgerType.body, weight: .semibold).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                }
                .accessibilityElement(children: .combine)
            }
            if session.canEditBudgets {
                Button { Task { await accept(overview) } } label: {
                    PrimaryButtonLabel(title: String(localized: "就用这份"), loading: saving)
                }
                .buttonStyle(.plain)
                .disabled(saving)
                .padding(.top, 24)
                .accessibilityIdentifier("budget-accept")
                fillIn(overview, title: String(localized: "自己填"), prominent: false).disabled(saving)
            }
        }
    }

    private func fillIn(_ overview: LedgerBudgetOverview, title: String, prominent: Bool) -> some View {
        Button {
            editing = LedgerBudgetEditRequest(overview: overview, seeds: overview.report.suggestions.map {
                .init(account: $0.account, minorUnits: 0)
            })
        } label: {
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

    private func accept(_ overview: LedgerBudgetOverview) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await session.saveBudgets(overview.report.suggestions.map {
                LedgerBudgetChange(account: $0.account, number: LedgerBudgetInput.number(minorUnits: $0.amount), currency: overview.report.currency)
            }, month: overview.report.month, scope: .onward, sources: overview.report.sources)
            LedgerFeedback.selection()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Reading

    private func figure(_ minorUnits: Int) -> String {
        LedgerBudgetText.figure(minorUnits, currency: overview?.report.currency ?? "CNY", visible: session.amountsVisible)
    }

    private func pair(_ sum: (used: Int, amount: Int)) -> String { figure(sum.used) + " / " + figure(sum.amount) }

    private func load() async {
        guard readable else { return }
        do {
            let next = try await session.budget(month: shown)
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

struct LedgerBudgetEditRequest: Identifiable {
    struct Seed: Equatable {
        let account: String
        /// 0 leaves the field empty.
        let minorUnits: Int
    }

    let id = UUID()
    let overview: LedgerBudgetOverview
    /// Rows for categories without a budget.
    var seeds: [Seed] = []
}

// MARK: - Parts

/// Up to three figures between two rules.
struct LedgerBudgetFigures: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    struct Item: Identifiable {
        let title: String
        let value: String
        var alert = false
        var id: String { title }
    }

    let items: [Item]

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: LedgerSpace.small)) : AnyLayout(HStackLayout(spacing: LedgerSpace.small))
        layout {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    Text(item.value).balancedFont(size: LedgerType.title).monospacedDigit()
                        .foregroundStyle(item.alert ? BalancedPalette.expense : BalancedPalette.ink)
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, LedgerSpace.medium)
        .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 1) }
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 1) }
    }
}

/// The everyday categories as bands filled to what is spent, and today's line.
private struct LedgerBudgetBands: View {
    let overview: LedgerBudgetOverview
    private static let gap: CGFloat = 6
    private static let lineWidth: CGFloat = 1.5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let progress = overview.progress, let day = overview.day { label(progress, day: day) }
            VStack(spacing: Self.gap) {
                ForEach(overview.everyday) { line in
                    NavigationLink { LedgerBudgetDetailView(account: line.account, overview: overview) } label: {
                        LedgerBudgetBandText(line: line, currency: overview.report.currency)
                            .background { ground(line) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(LedgerCardPressStyle(pressedFill: .clear))
                    .accessibilityIdentifier("budget-row-" + line.account)
                }
            }
            if overview.progress != nil {
                Text("色块越过竖线，就是花得比日子快。").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .padding(.top, 10)
            }
        }
    }

    /// The band, its fill, and this row's stretch of the line. The line lies
    /// under the row's words and reaches over the gap to the next row's.
    private func ground(_ line: LedgerBudgetLine) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(BalancedPalette.sunken)
                Rectangle().fill(line.isOver ? BalancedPalette.expense.opacity(0.16) : BalancedPalette.ruleStrong)
                    .frame(width: proxy.size.width * min(1, line.ratio))
            }
            .clipShape(RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
            if let progress = overview.progress {
                Rectangle().fill(BalancedPalette.ink)
                    .frame(width: Self.lineWidth, height: proxy.size.height + Self.gap)
                    .offset(x: Self.x(progress, in: proxy.size.width), y: -Self.gap)
            }
        }
        .accessibilityHidden(true)
    }

    /// Kept off the corners on the first and last days.
    private static func x(_ progress: Double, in width: CGFloat) -> CGFloat {
        min(max(width * progress, 2), width - 2) - lineWidth / 2
    }

    private func label(_ progress: Double, day: Int) -> some View {
        Text("今天 \(day)日").balancedFont(size: LedgerType.tiny, weight: .medium).monospacedDigit()
            .foregroundStyle(BalancedPalette.onFill)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(BalancedPalette.fill, in: Capsule())
            .modifier(LedgerBudgetCentered(progress: progress))
            .padding(.bottom, Self.gap)
            .accessibilityLabel(String(localized: "这个月过了 \(progress.formatted(.percent.precision(.fractionLength(0)).locale(LedgerLocale.current)))"))
    }
}

/// Centres its content on a share of the width, without leaving it.
private struct LedgerBudgetCentered: ViewModifier {
    let progress: Double

    func body(content: Content) -> some View {
        Centered(progress: progress) { content }
    }

    private struct Centered: Layout {
        let progress: Double

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
            return CGSize(width: proposal.width ?? size.width, height: size.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            guard let view = subviews.first else { return }
            let width = view.sizeThatFits(.unspecified).width
            let x = min(max(bounds.width * progress - width / 2, 0), max(0, bounds.width - width))
            view.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY), proposal: .unspecified)
        }
    }
}

private struct LedgerBudgetBandText: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let line: LedgerBudgetLine
    let currency: String

    private var trailing: String {
        guard line.valued else { return String(localized: "没有汇率") }
        let amount = LedgerBudgetText.figure(MoneyText.magnitude(line.remaining), currency: currency, visible: session.amountsVisible)
        return line.isOver ? String(localized: "超 \(amount)") : String(localized: "剩 \(amount)")
    }

    var body: some View {
        let names = LedgerBudgetNames(session), large = dynamicTypeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: LedgerSpace.medium))
        layout {
            if !large {
                Image(systemName: names.icon(line.account)).font(.system(size: 17)).foregroundStyle(BalancedPalette.ink)
                    .frame(width: 26)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(names.title(line.account)).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                Text(verbatim: LedgerBudgetText.figure(line.used, currency: currency, visible: session.amountsVisible)
                     + " / " + LedgerBudgetText.amount(line, visible: session.amountsVisible))
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.secondary)
            }
            .lineLimit(large ? nil : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(trailing).balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit()
                .foregroundStyle(line.isOver ? BalancedPalette.expense : BalancedPalette.ink)
                .lineLimit(1)
                .layoutPriority(1)
        }
        .padding(.horizontal, LedgerSpace.medium)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// 超支提醒, on the page it is about; the setting is kept with 设置 › 提醒.
private struct LedgerBudgetReminderCard: View {
    @ObservedObject private var reminders = LedgerLocalReminders.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerCardLabel(text: String(localized: "提醒"))
            LedgerCard {
                VStack(alignment: .leading, spacing: 0) {
                    Toggle(isOn: Binding(get: { reminders.settings.budget.isEnabled },
                                         set: { value in reminders.update { $0.budget.isEnabled = value } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("超支提醒").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                            Text("记账或导入后，有分类超出预算就通知一次").balancedFont(size: LedgerType.note)
                                .foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("budget-reminder-toggle")
                    if reminders.settings.budget.isEnabled, reminders.permission == .denied { LedgerReminderDeniedButton() }
                }
                .padding(.horizontal, LedgerSpace.card)
                .padding(.vertical, 8)
            }
        }
        .task { await reminders.refreshPermission() }
    }
}

/// Categories by the name and symbol they have elsewhere.
@MainActor
struct LedgerBudgetNames {
    private let accounts: [LedgerAccount]

    init(_ session: LedgerSession) { accounts = session.ledger?.accounts ?? [] }

    func title(_ path: String) -> String { LedgerBudgetName.title(path, accounts: accounts) }

    func icon(_ path: String) -> String {
        accounts.first { $0.account == path }.map { LedgerCategoryList.icon(for: $0, kind: .expense) }
            ?? LedgerCategoryList.icon(forAccount: path, kind: .expense)
    }

    /// What can be given a budget: open expense accounts, and the first-level
    /// categories over them.
    func choices(besides taken: Set<String>) -> [LedgerAccountChoice] {
        let open = accounts.filter { $0.active && $0.account.hasPrefix("Expenses:") }
        let known = Set(open.map(\.account))
        let parents = Set(open.map { $0.account.split(separator: ":").prefix(2).joined(separator: ":") }).subtracting(known)
        return (open.map { LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: true) }
            + parents.map { LedgerAccountChoice(account: $0, label: title($0), group: "", active: true) })
            .filter { !taken.contains($0.account) }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
}

enum LedgerBudgetText {
    /// A whole amount without its currency: the page is in one.
    static func figure(_ minorUnits: Int, currency: String, visible: Bool) -> String {
        guard visible else { return "••••" }
        return MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: false, maximumFractionDigits: 0)
            .replacingOccurrences(of: "-", with: "−")
    }

    /// The budget itself, as written when it is not in the page's currency
    /// and has no price.
    static func amount(_ line: LedgerBudgetLine, visible: Bool) -> String {
        guard visible else { return "••••" }
        return line.valued ? figure(line.amount, currency: line.nativeCurrency, visible: true)
            : LedgerBudgetInput.field(line.number) + " " + line.nativeCurrency
    }

    /// "12月", with the year when it is not today's.
    static func month(_ month: String, relativeTo today: String) -> String {
        guard let date = LedgerDateRange.parse(LedgerBudgetMonth.first(month)) else { return month }
        return month.prefix(4) == today.prefix(4) ? LedgerDateLabel.month(date) : LedgerDateLabel.yearMonth(date)
    }

    static func monthNumber(_ month: String) -> String { LedgerDateLabel.month(number: Int(month.suffix(2)) ?? 1) }
}
