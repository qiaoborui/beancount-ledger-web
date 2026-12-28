import SwiftUI

/// 现金流: the balance of the everyday accounts over the next months, what it
/// falls to, and what makes it. Pushed from 更多, on a local ledger.
///
/// The page itself does not observe the cursor: a finger on the chart redraws
/// the pointer, the figure and the panel, never the line or the list.
struct LedgerCashFlowView: View {
    @EnvironmentObject private var session: LedgerSession
    @StateObject private var model = LedgerCashFlowModel()
    @AppStorage("ledger.cash-flow.span") private var span = 30
    @State private var cursor = LedgerCashFlowCursor()
    @State private var editing: LedgerCashFlowEditRequest?

    private static let top = "cash-flow-top"

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !session.cashFlowReadable {
                        EmptyView()
                    } else if let screen = model.screen(session.cashFlowSettings, span: span) {
                        if screen.report.counted.isEmpty { empty } else { content(screen, scroll) }
                    } else if model.errorMessage == nil {
                        LedgerLoadingView(title: String(localized: "正在估算现金流…"))
                    }
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.bottom, LedgerSpace.section)
                .frame(maxWidth: LedgerLayout.readableContentWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("cash-flow-page")
        .ledgerSubpageChrome(String(localized: "现金流"), actions: AnyView(actions))
        .environment(\.ledgerBarlessPush, true)
        .modifier(LedgerCashFlowReading(model: model))
        .sheet(item: $editing) { request in
            LedgerCashFlowEditor(request: request).ledgerPrivacyProtectedSheet()
        }
        .onChange(of: span) { _, _ in cursor.rest() }
        .onChange(of: model.report?.date) { _, _ in cursor.rest() }
    }

    @ViewBuilder private var actions: some View {
        if let report = model.report, session.canEditCashFlow {
            Button { editing = LedgerCashFlowEditRequest(report: report) } label: {
                Image(systemName: "plus").font(.system(size: 17)).frame(width: 44, height: 44).foregroundStyle(BalancedPalette.ink)
            }
            .accessibilityLabel("加一笔预计")
            .accessibilityIdentifier("cash-flow-add")
        }
    }

    private var empty: some View {
        BalancedEmptyState(glyph: "chart.line.downtrend.xyaxis", title: String(localized: "还没有现金账户"),
                           detail: String(localized: "账本里有了现金、银行卡或余额宝这样的账户，这里就能估算接下来的余额。"))
    }

    // MARK: Content

    @ViewBuilder private func content(_ screen: LedgerCashFlowScreen, _ scroll: ScrollViewProxy) -> some View {
        LedgerCashFlowHero(screen: screen, visible: session.amountsVisible, cursor: cursor).id(Self.top)
        LedgerCashFlowChart(screen: screen, visible: session.amountsVisible, cursor: cursor)
            // Out to the page's edges: the line comes from before and goes on.
            .padding(.horizontal, -LedgerSpace.page)
        LedgerCardSegments(options: LedgerCashFlowForecast.spans, selection: $span, title: { String(localized: "\($0) 天") },
                           identifier: { "cash-flow-span-\($0)" }, slides: true)
            .padding(.top, LedgerSpace.medium)
        LedgerCashFlowPanel(screen: screen, visible: session.amountsVisible, cursor: cursor)
            .padding(.top, LedgerSpace.medium)
        LedgerEventHeading(title: String(localized: "接下来")).padding(.top, LedgerSpace.section)
        LedgerCashFlowList(screen: screen, visible: session.amountsVisible, canEdit: session.canEditCashFlow) { group, item in
            if session.canEditCashFlow, item.source == .planned, let planned = screen.report.planned.first(where: { $0.id == item.key }) {
                editing = LedgerCashFlowEditRequest(report: screen.report, planned: planned)
            } else {
                cursor.pick(group.day.offset, in: screen)
                withLedgerAnimation(LedgerMotion.stage) { scroll.scrollTo(Self.top, anchor: .top) }
            }
        }
        .transaction(value: span) { $0.animation = nil }
        basisRow(screen)
    }

    private func basisRow(_ screen: LedgerCashFlowScreen) -> some View {
        let accounts = String(localized: "\(screen.report.counted.count) 个现金账户")
        let line = screen.forecast.line.map {
            String(localized: "安全线 \(LedgerCashFlowText.figure($0, currency: screen.report.currency, visible: session.amountsVisible))")
        } ?? String(localized: "没设安全线")
        return NavigationLink { LedgerCashFlowBasisView(model: model) } label: {
            LedgerCard {
                LedgerCardRow(systemImage: nil, title: String(localized: "怎么算的"), detail: accounts + String(localized: "，") + line)
            }
        }
        .buttonStyle(.plain)
        .padding(.top, LedgerSpace.page)
        .accessibilityIdentifier("cash-flow-basis")
    }
}

// MARK: - Figure

/// The lowest balance ahead, or the day under the finger. Its height is the
/// same for every day.
private struct LedgerCashFlowHero: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let screen: LedgerCashFlowScreen
    let visible: Bool
    @ObservedObject var cursor: LedgerCashFlowCursor

    var body: some View {
        let forecast = screen.forecast
        let picked = cursor.day.flatMap(forecast.day)
        let day = picked ?? forecast.lowest
        let isShort = day.balance < forecast.floor
        let lines = typeSize.isAccessibilitySize ? 2 : 1
        VStack(alignment: .leading, spacing: 2) {
            Text(LedgerCashFlowText.title(day, isLowest: picked == nil))
                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                .lineLimit(lines, reservesSpace: true)
            Text(figure(day.balance)).balancedFont(size: LedgerType.entry, weight: .medium).monospacedDigit()
                .foregroundStyle(isShort ? BalancedPalette.expense : BalancedPalette.ink)
                .lineLimit(1).minimumScaleFactor(0.5)
                .ledgerRollingAmount(day.balance)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(isShort ? BalancedPalette.expense : BalancedPalette.income).frame(width: 7, height: 7)
                Text(LedgerCashFlowText.note(day, forecast, recovery: picked == nil ? forecast.recovery : nil, figure: figure))
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.secondary)
                    .lineLimit(lines, reservesSpace: true).minimumScaleFactor(0.8)
            }
        }
        .ledgerAnimation(LedgerMotion.value, value: isShort)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, LedgerSpace.medium)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cash-flow-hero")
    }

    private func figure(_ minorUnits: Int) -> String {
        LedgerCashFlowText.figure(minorUnits, currency: screen.forecast.currency, visible: visible)
    }
}

// MARK: - Panel

/// What the span comes to, or what the day under the finger has. Both keep
/// their place, so nothing below moves when one takes over from the other.
private struct LedgerCashFlowPanel: View {
    let screen: LedgerCashFlowScreen
    let visible: Bool
    @ObservedObject var cursor: LedgerCashFlowCursor

    private static let rows = 3
    private var forecast: LedgerCashFlowForecast { screen.forecast }

    var body: some View {
        let day = cursor.day.flatMap(forecast.day)
        LedgerCard(padding: LedgerSpace.card) {
            ZStack(alignment: .topLeading) {
                summary.opacity(day == nil ? 1 : 0).accessibilityHidden(day != nil)
                changes(day ?? forecast.days[0]).opacity(day == nil ? 0 : 1).accessibilityHidden(day == nil)
            }
            .ledgerAnimation(LedgerMotion.swap, value: day == nil)
        }
        .accessibilityIdentifier("cash-flow-panel")
    }

    private func heading(_ title: String, trailing: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
            Spacer(minLength: LedgerSpace.small)
            Text(trailing).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    // MARK: The span

    private var summary: some View {
        let sums = screen.summary, last = forecast.days[forecast.days.count - 1]
        return VStack(alignment: .leading, spacing: LedgerSpace.medium) {
            heading(String(localized: "这 \(forecast.days.count - 1) 天"),
                    trailing: String(localized: "到 \(LedgerEventText.monthDay(last.date))剩 \(figure(last.balance))"))
            HStack(alignment: .top, spacing: LedgerSpace.small) {
                sum(String(localized: "进来"), sums.income, BalancedPalette.income)
                sum(String(localized: "固定要付"), -sums.fixed, BalancedPalette.ink)
                sum(String(localized: "日常花销"), -sums.spending, BalancedPalette.ink)
            }
            LedgerCashFlowShares(parts: [(sums.income, BalancedPalette.income), (sums.fixed, BalancedPalette.chartAccent),
                                         (max(0, sums.spending), BalancedPalette.chartMuted)])
                .frame(height: 8)
                .accessibilityHidden(true)
        }
    }

    private func sum(_ title: String, _ minorUnits: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Text(LedgerCashFlowText.signed(minorUnits, currency: forecast.currency, visible: visible))
                .balancedFont(size: LedgerType.title, weight: .medium).monospacedDigit().foregroundStyle(color)
                .ledgerRollingAmount(minorUnits)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: One day

    private struct Change {
        let systemImage: String
        let name: String
        let amount: Int
    }

    private func changes(_ day: LedgerCashFlowForecast.Day) -> some View {
        let all = changes(on: day)
        let shown = all.count > Self.rows ? Array(all.prefix(Self.rows - 1)) : all
        return VStack(alignment: .leading, spacing: LedgerSpace.small) {
            heading(String(localized: "\(LedgerEventText.monthDay(day.date))进出"), trailing: signed(all.reduce(0) { $0 + $1.amount }))
            ForEach(0..<Self.rows, id: \.self) { index in
                Group {
                    if shown.indices.contains(index) {
                        row(shown[index])
                    } else {
                        let more = index == shown.count && all.count > shown.count
                        Text(more ? String(localized: "还有 \(all.count - shown.count) 笔") : " ")
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                            .accessibilityHidden(!more)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
            }
        }
    }

    private func changes(on day: LedgerCashFlowForecast.Day) -> [Change] {
        guard day.offset > 0 else {
            return [Change(systemImage: "book.closed", name: String(localized: "账本里已经记下的"), amount: forecast.change(on: day) ?? 0)]
        }
        let items = forecast.items(on: day.date).map { Change(systemImage: LedgerCashFlowText.icon($0), name: $0.name, amount: $0.amount) }
        let spending = forecast.spending(on: day)
        return spending == 0 && !items.isEmpty ? items
            : items + [Change(systemImage: "fork.knife", name: String(localized: "日常花销"), amount: -spending)]
    }

    private func row(_ change: Change) -> some View {
        HStack(spacing: LedgerSpace.small) {
            Image(systemName: change.systemImage).font(.system(size: 14)).frame(width: 20)
                .foregroundStyle(BalancedPalette.secondary).accessibilityHidden(true)
            Text(change.name).foregroundStyle(BalancedPalette.ink)
            Spacer(minLength: LedgerSpace.small)
            Text(signed(change.amount)).balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit()
                .foregroundStyle(change.amount > 0 ? BalancedPalette.income : BalancedPalette.ink)
                .layoutPriority(1)
        }
        .balancedFont(size: LedgerType.body)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func figure(_ minorUnits: Int) -> String {
        LedgerCashFlowText.figure(minorUnits, currency: forecast.currency, visible: visible)
    }

    private func signed(_ minorUnits: Int) -> String {
        LedgerCashFlowText.signed(minorUnits, currency: forecast.currency, visible: visible)
    }
}

/// Sums side by side, as long as they are large.
private struct LedgerCashFlowShares: View {
    let parts: [(amount: Int, color: Color)]

    var body: some View {
        let total = max(1, parts.reduce(0) { $0 + $1.amount })
        GeometryReader { proxy in
            HStack(spacing: 3) {
                ForEach(parts.indices, id: \.self) { index in
                    Capsule().fill(parts[index].color)
                        .frame(width: max(0, (proxy.size.width - 6) * CGFloat(parts[index].amount) / CGFloat(total)))
                }
            }
            .ledgerAnimation(LedgerMotion.reveal, value: parts.map(\.amount))
        }
    }
}

// MARK: - List

/// The days something is expected on, with what is left after each.
private struct LedgerCashFlowList: View {
    let screen: LedgerCashFlowScreen
    let visible: Bool
    let canEdit: Bool
    let open: (LedgerCashFlowGroup, LedgerCashFlowItem) -> Void

    var body: some View {
        if screen.groups.isEmpty {
            Text("还没有能预计的进出，只算了日常花销。记下周期账单，或者点右上角加一笔。")
                .balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, LedgerSpace.medium)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(screen.groups) { group in
                    if group.startsMonth {
                        Text(LedgerCashFlowText.month(group.day.date))
                            .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                            .padding(.top, LedgerSpace.card).padding(.bottom, LedgerSpace.small)
                    }
                    day(group)
                }
            }
        }
    }

    private func day(_ group: LedgerCashFlowGroup) -> some View {
        let isShort = group.day.balance < screen.forecast.floor
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: LedgerCashFlowText.dayOfMonth(group.day.date))
                    .balancedFont(size: LedgerType.title, weight: .medium).monospacedDigit()
                    .foregroundStyle(isShort ? BalancedPalette.expense : BalancedPalette.ink)
                Text(LedgerEventText.weekday(group.day.date)).balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: 44, alignment: .leading)
            .padding(.top, LedgerSpace.medium)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                    row(item, group)
                }
                left(group.day.balance, isShort: isShort)
            }
            .overlay(alignment: .top) { Rectangle().fill(BalancedPalette.rule).frame(height: 0.5) }
        }
    }

    private func row(_ item: LedgerCashFlowItem, _ group: LedgerCashFlowGroup) -> some View {
        let edits = canEdit && item.source == .planned
        return Button { open(group, item) } label: {
            HStack(spacing: LedgerSpace.medium) {
                LedgerIconWell(systemImage: LedgerCashFlowText.icon(item)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    Text(LedgerCashFlowText.source(item)).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
                .lineLimit(2)
                Spacer(minLength: LedgerSpace.small)
                Text(LedgerCashFlowText.signed(item.amount, currency: screen.report.currency, visible: visible))
                    .balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit()
                    .foregroundStyle(item.amount > 0 ? BalancedPalette.income : BalancedPalette.ink)
                    .lineLimit(1).fixedSize()
            }
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(LedgerCardPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(edits ? String(localized: "编辑这一笔") : String(localized: "在走势上看这一天"))
        .accessibilityIdentifier(edits ? "cash-flow-planned-row" : "cash-flow-row")
    }

    /// The balance at the end of the day, as a bar against the best day's.
    private func left(_ balance: Int, isShort: Bool) -> some View {
        HStack(spacing: LedgerSpace.small) {
            Capsule().fill(LedgerCardPalette.well)
                .overlay {
                    Capsule().fill(isShort ? BalancedPalette.expense : BalancedPalette.chartMuted)
                        .scaleEffect(x: min(1, max(0.03, CGFloat(balance) / CGFloat(screen.highest))), anchor: .leading)
                }
                .clipShape(Capsule())
                .frame(height: 3)
                .accessibilityHidden(true)
            Text("余 \(LedgerCashFlowText.figure(balance, currency: screen.report.currency, visible: visible))")
                .balancedFont(size: LedgerType.note).monospacedDigit()
                .foregroundStyle(isShort ? BalancedPalette.expense : BalancedPalette.meta)
                .lineLimit(1).fixedSize()
        }
        .padding(.leading, 34 + LedgerSpace.medium)
        .padding(.bottom, LedgerSpace.medium)
    }
}

// MARK: - Reading

/// The report the page and 怎么算的 share.
@MainActor
final class LedgerCashFlowModel: ObservableObject {
    @Published private(set) var report: LedgerCashFlowReport?
    @Published var errorMessage: String?
    @Published private(set) var attempt = 0
    /// What the page draws, by span, for `settings`.
    private var screens: [Int: LedgerCashFlowScreen] = [:]
    private var settings = LedgerCashFlowSettings()

    /// Worked out once for a report, the choices and a span, however often the
    /// page is drawn.
    func screen(_ settings: LedgerCashFlowSettings, span: Int) -> LedgerCashFlowScreen? {
        guard let report else { return nil }
        if settings != self.settings {
            self.settings = settings
            screens = [:]
        }
        if let known = screens[span] { return known }
        let screen = LedgerCashFlowScreen(report, settings: settings, span: span)
        screens[span] = screen
        return screen
    }

    func retry() {
        errorMessage = nil
        attempt += 1
    }

    func load(_ session: LedgerSession) async {
        guard session.cashFlowReadable else { return }
        do {
            let next = try await session.cashFlow()
            guard !Task.isCancelled else { return }
            if next != report {
                screens = [:]
                report = next
            }
            errorMessage = nil
        } catch is CancellationError {
            // A newer read or a lock took its place.
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

extension LedgerSession {
    var cashFlowReadable: Bool { phase == .ready && !privacyShielded }
}

/// Reads again when the ledger, the day or the counted accounts change.
struct LedgerCashFlowReading: ViewModifier {
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject var model: LedgerCashFlowModel

    private var key: String {
        "\(session.localGlobalSearchInvalidation)/\(session.cashFlowReadable)/\(session.ledger?.valuationCurrency ?? "")/"
            + "\(LedgerDateRange.today(now: session.now))/\(session.cashFlowSettings.accounts.joined(separator: " "))/\(model.attempt)"
    }

    func body(content: Content) -> some View {
        content
            .ledgerToast(model.errorMessage.map { text in
                LedgerToast(message: text, action: .init(title: String(localized: "重试")) { model.retry() },
                            canDismiss: model.report != nil) { model.errorMessage = nil }
            })
            .task(id: key) { await model.load(session) }
    }
}

// MARK: - Words

enum LedgerCashFlowText {
    /// Whole amounts: an estimate has no cents.
    static func figure(_ minorUnits: Int, currency: String, visible: Bool) -> String {
        LedgerBudgetText.figure(minorUnits, currency: currency, home: currency, visible: visible)
    }

    static func signed(_ minorUnits: Int, currency: String, visible: Bool) -> String {
        (visible && minorUnits > 0 ? "+" : "") + figure(minorUnits, currency: currency, visible: visible)
    }

    /// "1月"
    static func month(_ day: String) -> String { LedgerDateRange.parse(day).map(LedgerDateLabel.month) ?? "" }

    /// "10"
    static func dayOfMonth(_ day: String) -> String { Int(day.suffix(2)).map(String.init) ?? day }

    static func icon(_ item: LedgerCashFlowItem) -> String {
        if item.source == .card { return "creditcard" }
        if let known = CategoryIconCatalog.suggestion(for: item.name) { return known }
        if item.amount > 0 { return "banknote" }
        return item.source == .planned || item.source == .ledger ? "calendar" : "repeat"
    }

    /// "1月10日 周日"
    static func date(_ day: String) -> String { LedgerEventText.monthDay(day) + " " + LedgerEventText.weekday(day) }

    static func title(_ day: LedgerCashFlowForecast.Day, isLowest: Bool) -> String {
        if isLowest { return day.offset == 0 ? String(localized: "最低就是今天") : String(localized: "最低会到，\(date(day.date))") }
        if day.offset == 0 { return String(localized: "今天") }
        return day.offset > 0 ? String(localized: "\(date(day.date))，预计剩") : String(localized: "\(date(day.date))，剩")
    }

    static func note(_ day: LedgerCashFlowForecast.Day, _ forecast: LedgerCashFlowForecast, recovery: LedgerCashFlowForecast.Day?,
                     figure: (Int) -> String) -> String {
        let gap = figure(MoneyText.magnitude(day.balance - forecast.floor))
        guard day.balance < forecast.floor else {
            return forecast.line == nil ? String(localized: "还没设安全线，可以在“怎么算的”里设") : String(localized: "比安全线多 \(gap)")
        }
        let short = forecast.line == nil ? String(localized: "差 \(gap)") : String(localized: "比安全线少 \(gap)")
        guard let recovery else { return short }
        return short + String(localized: "，") + String(localized: "\(LedgerEventText.monthDay(recovery.date))回来")
    }

    static func source(_ item: LedgerCashFlowItem) -> String {
        if let due = item.due { return String(localized: "本该 \(LedgerEventText.monthDay(due))，账本里还没有") }
        switch item.source {
        case .card:
            switch item.basis {
            case .open: return String(localized: "信用卡，还没出账，按已刷的算")
            case .usual: return String(localized: "信用卡，按平时的算")
            case .billed, nil: return String(localized: "信用卡账单")
            }
        case .recurring: return String(localized: "周期记账")
        case .found: return String(localized: "从流水里认出来的")
        case .planned: return String(localized: "你加的")
        case .ledger: return String(localized: "已经记在账本里")
        }
    }
}
