import Charts
import SwiftUI

/// 现金流: the balance of the everyday accounts over the next months, what it
/// falls to, and what makes it. Pushed from 更多, on a local ledger.
struct LedgerCashFlowView: View {
    @EnvironmentObject private var session: LedgerSession
    @StateObject private var model = LedgerCashFlowModel()
    @AppStorage("ledger.cash-flow.span") private var span = 30
    /// Days from today of the one under the finger, or last under it.
    @State private var selected: Int?
    @State private var editing: LedgerCashFlowEditRequest?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !session.cashFlowReadable {
                    EmptyView()
                } else if let report = model.report {
                    if report.counted.isEmpty { empty } else { content(report) }
                } else if model.errorMessage == nil {
                    LedgerLoadingView(title: String(localized: "正在估算现金流…"))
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
        .accessibilityIdentifier("cash-flow-page")
        .ledgerSubpageChrome(String(localized: "现金流"), actions: AnyView(actions))
        .environment(\.ledgerBarlessPush, true)
        .modifier(LedgerCashFlowReading(model: model))
        .sheet(item: $editing) { request in
            LedgerCashFlowEditor(request: request).ledgerPrivacyProtectedSheet()
        }
        .onChange(of: span) { _, _ in selected = nil }
        .onChange(of: model.report?.date) { _, _ in selected = nil }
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

    @ViewBuilder private func content(_ report: LedgerCashFlowReport) -> some View {
        let forecast = LedgerCashFlowForecast(report, settings: session.cashFlowSettings, span: span)
        let day = selected.flatMap(forecast.day)
        hero(forecast, day: day)
        LedgerCashFlowChart(forecast: forecast, visible: session.amountsVisible, selected: $selected)
            .padding(.top, LedgerSpace.medium)
        LedgerCardSegments(options: LedgerCashFlowForecast.spans, selection: $span, title: { String(localized: "\($0) 天") },
                           identifier: { "cash-flow-span-\($0)" })
            .padding(.top, LedgerSpace.card)
        if let day { changes(on: day, forecast, report) } else { coming(forecast, report) }
        basisRow(report, forecast)
    }

    private func hero(_ forecast: LedgerCashFlowForecast, day: LedgerCashFlowForecast.Day?) -> some View {
        let shown = day ?? forecast.lowest
        let short = shown.balance < forecast.floor
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(LedgerCashFlowText.title(shown, isLowest: day == nil))
                Spacer(minLength: LedgerSpace.small)
                if shown.offset > 0 { Text("估算") }
            }
            .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            Text(figure(shown.balance, forecast)).balancedFont(size: LedgerType.hero, weight: .medium).monospacedDigit()
                .foregroundStyle(short ? BalancedPalette.expense : BalancedPalette.ink)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(LedgerCashFlowText.note(shown, forecast, recovery: day == nil ? forecast.recovery : nil) { figure($0, forecast) })
                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, LedgerSpace.medium)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cash-flow-hero")
    }

    private func figure(_ minorUnits: Int, _ forecast: LedgerCashFlowForecast) -> String {
        LedgerCashFlowText.figure(minorUnits, currency: forecast.currency, visible: session.amountsVisible)
    }

    // MARK: Lists

    @ViewBuilder private func coming(_ forecast: LedgerCashFlowForecast, _ report: LedgerCashFlowReport) -> some View {
        LedgerEventHeading(title: String(localized: "接下来")).padding(.top, LedgerSpace.section).padding(.bottom, LedgerSpace.medium)
        if forecast.items.isEmpty {
            Text("还没有能预计的进出，只算了日常花销。记下周期账单，或者点右上角加一笔。")
                .balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            LedgerCard {
                ForEach(Array(forecast.items.enumerated()), id: \.offset) { index, item in
                    // The day's balance once, on its last row.
                    let isLast = index + 1 == forecast.items.count || forecast.items[index + 1].date != item.date
                    row(item, report, detail: LedgerCashFlowText.date(item.date) + String(localized: "，") + LedgerCashFlowText.source(item),
                        left: isLast ? forecast.days.first { $0.date == item.date }?.balance : nil)
                }
            }
        }
    }

    @ViewBuilder private func changes(on day: LedgerCashFlowForecast.Day, _ forecast: LedgerCashFlowForecast,
                                      _ report: LedgerCashFlowReport) -> some View {
        HStack(alignment: .firstTextBaseline) {
            LedgerEventHeading(title: String(localized: "\(LedgerEventText.monthDay(day.date))进出"))
            Button { selected = nil } label: {
                Text("看全部").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cash-flow-show-all")
        }
        .padding(.top, LedgerSpace.page)
        let items = forecast.items(on: day.date), spending = forecast.spending(on: day)
        LedgerCard {
            if day.offset > 0 {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    row(item, report, detail: LedgerCashFlowText.source(item), left: nil)
                }
                if spending != 0 || items.isEmpty {
                    LedgerCardRow(systemImage: nil, title: String(localized: "日常花销"), detail: LedgerCashFlowText.daily(report.daily)) {
                        amount(-spending, currency: report.currency)
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                LedgerCardRow(systemImage: nil, title: String(localized: "当天进出合计"), detail: String(localized: "账本里已经记下的")) {
                    amount(forecast.change(on: day) ?? 0, currency: report.currency)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private func row(_ item: LedgerCashFlowItem, _ report: LedgerCashFlowReport, detail: String, left: Int?) -> some View {
        let label = LedgerCardRow(systemImage: nil, title: item.name, detail: detail) {
            VStack(alignment: .trailing, spacing: 2) {
                amount(item.amount, currency: report.currency)
                if let left {
                    Text("余 \(LedgerCashFlowText.figure(left, currency: report.currency, visible: session.amountsVisible))")
                        .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                }
            }
            .lineLimit(1)
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
        if item.source == .planned, session.canEditCashFlow, let planned = report.planned.first(where: { $0.id == item.key }) {
            Button { editing = LedgerCashFlowEditRequest(report: report, planned: planned) } label: { label }
                .buttonStyle(.plain)
                .accessibilityHint("编辑这一笔")
                .accessibilityIdentifier("cash-flow-planned-row")
        } else {
            label
        }
    }

    private func amount(_ minorUnits: Int, currency: String) -> some View {
        Text(LedgerCashFlowText.signed(minorUnits, currency: currency, visible: session.amountsVisible))
            .balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit()
            .foregroundStyle(minorUnits > 0 ? BalancedPalette.income : BalancedPalette.ink)
    }

    private func basisRow(_ report: LedgerCashFlowReport, _ forecast: LedgerCashFlowForecast) -> some View {
        let accounts = String(localized: "\(report.counted.count) 个现金账户")
        let line = forecast.line.map { String(localized: "安全线 \(figure($0, forecast))") } ?? String(localized: "没设安全线")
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

// MARK: - Reading

/// The report the page and 怎么算的 share.
@MainActor
final class LedgerCashFlowModel: ObservableObject {
    @Published private(set) var report: LedgerCashFlowReport?
    @Published var errorMessage: String?
    @Published private(set) var attempt = 0

    func retry() {
        errorMessage = nil
        attempt += 1
    }

    func load(_ session: LedgerSession) async {
        guard session.cashFlowReadable else { return }
        do {
            let next = try await session.cashFlow()
            guard !Task.isCancelled else { return }
            report = next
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

// MARK: - Chart

/// The balance: solid for the days that were, dashed for the ones to come, and
/// red under the line.
private struct LedgerCashFlowChart: View {
    let forecast: LedgerCashFlowForecast
    let visible: Bool
    @Binding var selected: Int?
    @State private var touched: Double?

    private var all: [LedgerCashFlowForecast.Day] { forecast.past + forecast.days }
    private var first: Int { all.first?.offset ?? 0 }
    private var last: Int { all.last?.offset ?? 1 }
    private var domain: ClosedRange<Double> {
        LedgerPortfolioChart.domain(all.map { Double($0.balance) } + (forecast.line.map { [Double($0)] } ?? []))
    }

    var body: some View {
        VStack(spacing: 6) {
            chart.frame(height: 190)
            dates
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("余额走势")
        .accessibilityValue(spoken)
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1 : -1
            selected = min(last, max(first, (selected ?? 0) + step))
        }
        .accessibilityIdentifier("cash-flow-chart")
    }

    private var chart: some View {
        Chart {
            if let line = forecast.line {
                RuleMark(y: .value("安全线", Double(line)))
                    .foregroundStyle(BalancedPalette.chartMuted)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [1, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("安全线 \(LedgerCashFlowText.figure(line, currency: forecast.currency, visible: visible))")
                            .balancedFont(size: LedgerType.tiny).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                    }
            }
            ForEach(LedgerCashFlowStretch.of(forecast)) { stretch in
                ForEach(Array(stretch.points.enumerated()), id: \.offset) { _, point in
                    LineMark(x: .value("日期", point.day), y: .value("余额", point.balance), series: .value("区间", "\(stretch.id)"))
                        .foregroundStyle(stretch.isShort ? BalancedPalette.expense : BalancedPalette.chartAccent)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: stretch.isForecast ? .butt : .round, lineJoin: .round,
                                               dash: stretch.isForecast ? [5, 3] : []))
                }
            }
            marks
        }
        .chartXScale(domain: Double(first)...Double(last))
        .chartYScale(domain: domain)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartXSelection(value: $touched)
        .onChange(of: touched) { _, day in
            // The day stays chosen when the finger is lifted.
            guard let day else { return }
            let next = min(last, max(first, Int(day.rounded())))
            if next != selected {
                selected = next
                LedgerFeedback.selection()
            }
        }
        .ledgerChartReveal("cash-flow")
        .privacySensitive()
    }

    @ChartContentBuilder private var marks: some ChartContent {
        PointMark(x: .value("日期", 0.0), y: .value("余额", Double(forecast.days[0].balance)))
            .foregroundStyle(BalancedPalette.chartAccent)
            .symbolSize(40)
        if let selected, let day = forecast.day(selected) {
            RuleMark(x: .value("日期", Double(day.offset)))
                .foregroundStyle(BalancedPalette.ruleStrong)
                .lineStyle(StrokeStyle(lineWidth: 1))
            point(day)
        } else if forecast.lowest.offset > 0 {
            point(forecast.lowest)
        }
    }

    private func point(_ day: LedgerCashFlowForecast.Day) -> some ChartContent {
        PointMark(x: .value("日期", Double(day.offset)), y: .value("余额", Double(day.balance)))
            .foregroundStyle(day.balance < forecast.floor ? BalancedPalette.expense : BalancedPalette.chartAccent)
            .symbolSize(56)
    }

    /// 今天 under its dot, then the middle and the last day.
    private var dates: some View {
        GeometryReader { proxy in
            let place = { (offset: Int) in proxy.size.width * CGFloat(offset - first) / CGFloat(max(1, last - first)) }
            ZStack(alignment: .topLeading) {
                Text("今天").position(x: place(0), y: 7)
                Text(LedgerEventText.monthDay(forecast.days[last / 2].date)).position(x: place(last / 2), y: 7)
                Text(LedgerEventText.monthDay(forecast.days[last].date)).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .balancedFont(size: LedgerType.tiny).monospacedDigit().foregroundStyle(BalancedPalette.meta)
        .lineLimit(1)
        .frame(height: 14)
    }

    private var spoken: String {
        let day = selected.flatMap(forecast.day) ?? forecast.lowest
        return LedgerCashFlowText.title(day, isLowest: selected == nil) + " "
            + LedgerCashFlowText.figure(day.balance, currency: forecast.currency, visible: visible)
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

    static func daily(_ daily: LedgerCashFlowDaily) -> String {
        daily.byBudget ? String(localized: "按预算和近 \(daily.history) 天的平均") : String(localized: "近 \(daily.history) 天的平均")
    }
}
