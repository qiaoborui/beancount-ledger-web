import SwiftUI

/// 现金流: the balance of the everyday accounts from three months back to a year
/// ahead, what it falls to, and what makes it. Pushed from 更多, on a local
/// ledger.
///
/// The page itself does not observe the cursor: sliding along the days redraws
/// the figure, and the panel and the list only when the month changes.
struct LedgerCashFlowView: View {
    @EnvironmentObject private var session: LedgerSession
    @StateObject private var model = LedgerCashFlowModel()
    @State private var cursor = LedgerCashFlowCursor()
    @State private var editing: LedgerCashFlowEditRequest?

    private static let top = "cash-flow-top"

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !session.cashFlowReadable {
                        EmptyView()
                    } else if let screen = model.screen(session.cashFlowSettings) {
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
        LedgerCashFlowTimeline(screen: screen, cursor: cursor)
            .frame(height: 226)
            // Out to the page's edges: the days come from before and go on.
            .padding(.horizontal, -LedgerSpace.page)
            .privacySensitive()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("余额走势")
            .modifier(LedgerCashFlowSpoken(screen: screen, visible: session.amountsVisible, cursor: cursor))
            .accessibilityIdentifier("cash-flow-chart")
        LedgerCashFlowPanel(screen: screen, visible: session.amountsVisible, cursor: cursor, month: cursor.month)
            .padding(.top, LedgerSpace.medium)
        LedgerCashFlowList(screen: screen, visible: session.amountsVisible, canEdit: session.canEditCashFlow, cursor: cursor, month: cursor.month) { group, item in
            if session.canEditCashFlow, item.source == .planned, let planned = screen.report.planned.first(where: { $0.id == item.key }) {
                editing = LedgerCashFlowEditRequest(report: screen.report, planned: planned)
            } else {
                cursor.go(group.day.offset)
                withLedgerAnimation(LedgerMotion.stage) { scroll.scrollTo(Self.top, anchor: .top) }
            }
        }
        .padding(.top, LedgerSpace.card)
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

/// The day in the middle for VoiceOver, which steps through them.
private struct LedgerCashFlowSpoken: ViewModifier {
    let screen: LedgerCashFlowScreen
    let visible: Bool
    @ObservedObject var cursor: LedgerCashFlowCursor

    func body(content: Content) -> some View {
        let day = screen.day(cursor.day)
        content
            .accessibilityValue(LedgerCashFlowText.title(day, in: screen) + " "
                + LedgerCashFlowText.figure(day.balance, currency: screen.report.currency, visible: visible))
            .accessibilityAdjustableAction { cursor.go(cursor.day + ($0 == .increment ? 1 : -1)) }
    }
}

// MARK: - Figure

/// The day in the middle: what is left, and what comes in and goes out on it.
/// Its height is the same for every day.
private struct LedgerCashFlowHero: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let screen: LedgerCashFlowScreen
    let visible: Bool
    @ObservedObject var cursor: LedgerCashFlowCursor

    var body: some View {
        let day = screen.day(cursor.day)
        let isShort = day.balance < screen.forecast.floor
        let lines = typeSize.isAccessibilitySize ? 2 : 1
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(LedgerCashFlowText.title(day, in: screen))
                    .monospacedDigit().foregroundStyle(BalancedPalette.meta).lineLimit(lines, reservesSpace: true)
                Spacer(minLength: LedgerSpace.small)
                jump
            }
            .balancedFont(size: LedgerType.note)
            VStack(alignment: .leading, spacing: 2) {
                Text(LedgerCashFlowText.figure(day.balance, currency: screen.report.currency, visible: visible))
                    .balancedFont(size: LedgerType.entry, weight: .medium).monospacedDigit()
                    .foregroundStyle(isShort ? BalancedPalette.expense : BalancedPalette.ink)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    // In a fling the digits only change: rolls would pile up.
                    .contentTransition(reduceMotion || !cursor.isSlow ? .identity : .numericText(value: Double(day.balance)))
                    .animation(reduceMotion || !cursor.isSlow ? nil : LedgerMotion.entry, value: day.balance)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(isShort ? BalancedPalette.expense : BalancedPalette.income).frame(width: 7, height: 7)
                    Text(LedgerCashFlowText.note(day, in: screen, visible: visible))
                        .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.secondary)
                        .lineLimit(lines, reservesSpace: true).truncationMode(.tail)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cash-flow-hero")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, LedgerSpace.small)
    }

    /// To the low point, and from there to today.
    @ViewBuilder private var jump: some View {
        let lowest = screen.lowest.offset, isThere = cursor.day == lowest
        if lowest != 0 || !isThere {
            Button { cursor.go(isThere ? 0 : lowest) } label: {
                Text(isThere || lowest == 0 ? String(localized: "回到今天") : String(localized: "看最低点"))
                    .foregroundStyle(BalancedPalette.meta).lineLimit(1).fixedSize()
                    .padding(.vertical, LedgerSpace.card).padding(.leading, LedgerSpace.card)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -LedgerSpace.card)
            .accessibilityIdentifier("cash-flow-jump")
        }
    }
}

// MARK: - Month

/// What the month in the middle comes to, and the way to the ones beside it.
private struct LedgerCashFlowPanel: View {
    let screen: LedgerCashFlowScreen
    let visible: Bool
    let cursor: LedgerCashFlowCursor
    @ObservedObject var month: LedgerCashFlowCursor.Month

    var body: some View {
        let index = min(month.index ?? screen.month(of: 0), screen.months.count - 1), shown = screen.months[index]
        LedgerCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    step("chevron.left", String(localized: "上个月"), to: index - 1)
                    Text(LedgerCashFlowText.month(shown.id + "-01", withYear: true))
                        .balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                        .frame(minWidth: 40)
                    step("chevron.right", String(localized: "下个月"), to: index + 1)
                    Spacer(minLength: LedgerSpace.small)
                    Text(shown.days.upperBound > 0 ? String(localized: "月底预计剩 \(figure(shown.left))") : String(localized: "月底剩 \(figure(shown.left))"))
                        .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                        .minimumScaleFactor(0.8)
                        .padding(.trailing, LedgerSpace.card)
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: LedgerSpace.medium) {
                    HStack(alignment: .top, spacing: LedgerSpace.small) {
                        sum(String(localized: "进来"), shown.income, BalancedPalette.income)
                        sum(String(localized: "固定要付"), -shown.fixed, BalancedPalette.ink)
                        sum(String(localized: "日常花销"), -shown.spending, BalancedPalette.ink)
                    }
                    LedgerCashFlowShares(amounts: [shown.income, shown.fixed, max(0, shown.spending)],
                                         colors: [BalancedPalette.income, BalancedPalette.fill, BalancedPalette.edge])
                        .frame(height: 8)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, LedgerSpace.card)
                .padding(.bottom, LedgerSpace.card)
            }
        }
        .accessibilityIdentifier("cash-flow-month")
    }

    private func step(_ systemImage: String, _ label: String, to index: Int) -> some View {
        let isThere = screen.months.indices.contains(index)
        return Button {
            LedgerFeedback.selection()
            cursor.go(screen.months[index].days.lowerBound)
        } label: {
            Image(systemName: systemImage).font(.system(size: 13, weight: .medium)).foregroundStyle(BalancedPalette.meta)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isThere)
        .opacity(isThere ? 1 : 0.3)
        .accessibilityLabel(label)
    }

    private func figure(_ minorUnits: Int) -> String {
        LedgerCashFlowText.figure(minorUnits, currency: screen.report.currency, visible: visible)
    }

    private func sum(_ title: String, _ minorUnits: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Text(LedgerCashFlowText.signed(minorUnits, currency: screen.report.currency, visible: visible))
                .balancedFont(size: LedgerType.title, weight: .medium).monospacedDigit().foregroundStyle(color)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Sums side by side, as long as they are large.
private struct LedgerCashFlowShares: View {
    let amounts: [Int]
    let colors: [Color]

    var body: some View {
        let total = max(1, amounts.reduce(0, +))
        GeometryReader { proxy in
            HStack(spacing: 3) {
                ForEach(amounts.indices, id: \.self) { index in
                    Capsule().fill(colors[index])
                        .frame(width: max(0, (proxy.size.width - 6) * CGFloat(amounts[index]) / CGFloat(total)))
                }
            }
            .ledgerAnimation(LedgerMotion.value, value: amounts)
        }
    }
}

/// The days of the month with something on them, and what is left after each.
private struct LedgerCashFlowList: View {
    let screen: LedgerCashFlowScreen
    let visible: Bool
    let canEdit: Bool
    let cursor: LedgerCashFlowCursor
    @ObservedObject var month: LedgerCashFlowCursor.Month
    let open: (LedgerCashFlowGroup, LedgerCashFlowItem) -> Void

    var body: some View {
        let shown = screen.months[min(month.index ?? screen.month(of: 0), screen.months.count - 1)]
        VStack(alignment: .leading, spacing: 0) {
            if shown.groups.isEmpty {
                Text(shown.days.upperBound > 0 ? String(localized: "这个月还没有能预计的进出，只算了日常花销。记下周期账单，或者点右上角加一笔。")
                        : String(localized: "这个月只有日常花销。"))
                    .balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(shown.groups) { group in
                day(group, isFirst: group.id == shown.groups.first?.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func day(_ group: LedgerCashFlowGroup, isFirst: Bool) -> some View {
        let isShort = group.day.balance < screen.forecast.floor
        return HStack(alignment: .top, spacing: 0) {
            LedgerCashFlowDayMark(day: group.day, isShort: isShort, cursor: cursor)
                .frame(width: 52, alignment: .leading)
                .padding(.top, LedgerSpace.medium)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                    row(item, group)
                }
                Text("余 \(LedgerCashFlowText.figure(group.day.balance, currency: screen.report.currency, visible: visible))")
                    .balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(isShort ? BalancedPalette.expense : BalancedPalette.meta)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.bottom, LedgerSpace.medium)
            }
            .overlay(alignment: .top) {
                if !isFirst { Rectangle().fill(BalancedPalette.rule).frame(height: 0.5) }
            }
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
}

/// The date beside a day's rows, on a disc while it is the one in the middle.
private struct LedgerCashFlowDayMark: View {
    let day: LedgerCashFlowForecast.Day
    let isShort: Bool
    @ObservedObject var cursor: LedgerCashFlowCursor

    var body: some View {
        let isPicked = cursor.day == day.offset
        VStack(spacing: 2) {
            Text(verbatim: LedgerCashFlowText.dayOfMonth(day.date))
                .balancedFont(size: LedgerType.title, weight: .medium).monospacedDigit()
                .foregroundStyle(isPicked ? BalancedPalette.onFill : isShort ? BalancedPalette.expense : BalancedPalette.ink)
                .frame(width: 32, height: 32)
                .background(isPicked ? (isShort ? BalancedPalette.expense : BalancedPalette.fill) : .clear, in: Circle())
            Text(LedgerEventText.weekday(day.date)).balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .frame(width: 32)
        .padding(.leading, -6)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Reading

/// The report the page and 怎么算的 share.
@MainActor
final class LedgerCashFlowModel: ObservableObject {
    @Published private(set) var report: LedgerCashFlowReport?
    @Published var errorMessage: String?
    @Published private(set) var attempt = 0
    private var known: (settings: LedgerCashFlowSettings, screen: LedgerCashFlowScreen)?

    /// What the page draws, worked out once for a report and the choices,
    /// however often the page is.
    func screen(_ settings: LedgerCashFlowSettings) -> LedgerCashFlowScreen? {
        guard let report else { return nil }
        if let known, known.settings == settings { return known.screen }
        let screen = LedgerCashFlowScreen(report, settings: settings)
        known = (settings, screen)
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
                known = nil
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

    /// "1月"; the first of a year says which one where that is asked for.
    static func month(_ day: String, withYear: Bool = false) -> String {
        guard let date = LedgerDateRange.parse(day) else { return "" }
        return withYear && day.dropFirst(5).hasPrefix("01") ? LedgerDateLabel.yearMonth(date) : LedgerDateLabel.month(date)
    }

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

    static func title(_ day: LedgerCashFlowForecast.Day, in screen: LedgerCashFlowScreen) -> String {
        if day.offset == screen.lowest.offset {
            return day.offset == 0 ? String(localized: "最低就是今天") : String(localized: "最低会到，\(date(day.date))")
        }
        switch day.offset {
        case 0: return String(localized: "今天")
        case ..<0: return String(localized: "\(date(day.date))，剩")
        case ...LedgerCashFlowScreen.sure: return String(localized: "\(date(day.date))，预计剩")
        default: return String(localized: "\(date(day.date))，粗估剩")
        }
    }

    /// What the day has, or how far it is from the line.
    static func note(_ day: LedgerCashFlowForecast.Day, in screen: LedgerCashFlowScreen, visible: Bool) -> String {
        let currency = screen.report.currency, forecast = screen.forecast
        let items = screen.items(on: day.offset)
        if !items.isEmpty {
            let named = items.prefix(2).map { $0.name + " " + signed($0.amount, currency: currency, visible: visible) }
                .joined(separator: String(localized: "，"))
            return items.count > 2 ? String(localized: "\(named)，共 \(items.count) 笔") : named
        }
        let gap = figure(MoneyText.magnitude(day.balance - forecast.floor), currency: currency, visible: visible)
        guard day.balance < forecast.floor else {
            return forecast.line == nil ? String(localized: "还没设安全线，可以在“怎么算的”里设") : String(localized: "比安全线多 \(gap)")
        }
        let short = forecast.line == nil ? String(localized: "差 \(gap)") : String(localized: "比安全线少 \(gap)")
        guard let recovery = forecast.recovery(after: day) else { return short }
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
