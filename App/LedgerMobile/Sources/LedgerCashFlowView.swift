import SwiftUI

/// 现金流: the balance of the everyday accounts from three months back to a year
/// ahead, what it falls to, and what makes it. Pushed from 更多, on a local
/// ledger.
///
/// The page itself does not observe the cursor: sliding along the days redraws
/// the figure, and the panel and the list only when the month changes.
struct LedgerCashFlowView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var model = LedgerCashFlowModel()
    @State private var cursor = LedgerCashFlowCursor()
    @State private var editing: LedgerCashFlowEditRequest?
    @State private var showsBasis = false

    var body: some View {
        LedgerUICardFormPage(identifier: "cash-flow-page", margin: LedgerSpace.page, bottom: LedgerSpace.section, parts: parts,
                             host: { _ in AnyView(LedgerLoadingView(title: String(localized: "正在估算现金流…"))) })
        .frame(maxWidth: LedgerLayout.readableContentWidth)
        .frame(maxWidth: .infinity)
        .background(BalancedPalette.page.ignoresSafeArea())
        .ledgerSubpageChrome(String(localized: "现金流"), actions: AnyView(actions))
        .environment(\.ledgerBarlessPush, true)
        .modifier(LedgerCashFlowReading(model: model))
        .sheet(item: $editing) { request in
            LedgerCashFlowEditor(request: request).ledgerPrivacyProtectedSheet()
        }
        .navigationDestination(isPresented: $showsBasis) { LedgerCashFlowBasisView(model: model) }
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

    // MARK: Content

    private var parts: [LedgerUICardPart] {
        guard session.cashFlowReadable else { return [] }
        guard let screen = model.screen(session.cashFlowSettings) else { return model.errorMessage == nil ? [.hosted(id: "loading")] : [] }
        if screen.report.counted.isEmpty {
            return [.content(id: "empty", LedgerUIEmptyNote(
                symbol: "chart.line.downtrend.xyaxis", title: String(localized: "还没有现金账户"),
                detail: String(localized: "账本里有了现金、银行卡或余额宝这样的账户，这里就能估算接下来的余额。")))]
        }
        let visible = session.amountsVisible, large = dynamicTypeSize.isAccessibilitySize
        return [
            .content(id: "hero", LedgerUICashFlowHero(screen: screen, visible: visible, large: large, cursor: cursor)),
            .content(id: "timeline", LedgerUICashFlowTimeline(screen: screen, visible: visible, cursor: cursor)),
            .content(id: "month", LedgerUICashFlowMonth(screen: screen, visible: visible, cursor: cursor), gap: LedgerSpace.medium),
            .content(id: "days", LedgerUICashFlowDays(screen: screen, visible: visible, editable: session.canEditCashFlow, cursor: cursor,
                                                      edit: LedgerUIFormAction { item in
                guard let planned = screen.report.planned.first(where: { $0.id == item.key }) else { return }
                editing = LedgerCashFlowEditRequest(report: screen.report, planned: planned)
            }), gap: LedgerSpace.card),
            .card(id: "basis", [.entry(basis(screen))], gap: LedgerSpace.page),
        ]
    }

    private func basis(_ screen: LedgerCashFlowScreen) -> LedgerUICardEntry {
        let accounts = String(localized: "\(screen.report.counted.count) 个现金账户")
        let line = screen.forecast.line.map {
            String(localized: "安全线 \(LedgerCashFlowText.figure($0, currency: screen.report.currency, visible: session.amountsVisible))")
        } ?? String(localized: "没设安全线")
        return LedgerUICardEntry(id: "cash-flow-basis", title: String(localized: "怎么算的"), detail: accounts + String(localized: "，") + line,
                                 chevron: true, tap: LedgerUIFormAction { showsBasis = true })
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
