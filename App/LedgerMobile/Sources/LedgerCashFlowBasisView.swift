import SwiftUI

/// 怎么算的: the line, the accounts, and everything the forecast is made of.
struct LedgerCashFlowBasisView: View {
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject var model: LedgerCashFlowModel
    @ObservedObject private var reminders = LedgerLocalReminders.shared
    @State private var line = ""
    /// The saved line is in the field: before that it says nothing.
    @State private var lineRead = false
    @State private var showsRecurring = false
    @State private var editing: LedgerCashFlowEditRequest?

    var body: some View {
        LedgerUICardFormPage(identifier: "cash-flow-basis-page", margin: LedgerSpace.page, top: LedgerSpace.small, bottom: LedgerSpace.section,
                             parts: parts, host: { _ in AnyView(LedgerReminderDeniedButton().padding(.horizontal, LedgerSpace.card)) })
        .frame(maxWidth: LedgerLayout.readableContentWidth)
        .frame(maxWidth: .infinity)
        .background(BalancedPalette.page.ignoresSafeArea())
        .ledgerSubpageChrome(String(localized: "怎么算的"))
        .environment(\.ledgerBarlessPush, true)
        .modifier(LedgerCashFlowReading(model: model))
        .sheet(item: $editing) { request in
            LedgerCashFlowEditor(request: request).ledgerPrivacyProtectedSheet()
        }
        .navigationDestination(isPresented: $showsRecurring) { LedgerRecurringView() }
        .task { await reminders.refreshPermission() }
        .onAppear(perform: readLine)
        .onChange(of: model.report != nil) { readLine() }
        // Not on every key: each change redraws whatever shows the session.
        .task(id: line) {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            if let report = model.report { keepLine(report) }
        }
        // The balance goes under another line now.
        .onDisappear {
            if let report = model.report { keepLine(report) }
            if reminders.settings.cashFlow.isEnabled { reminders.reschedule() }
        }
    }

    private var parts: [LedgerUICardPart] {
        guard session.cashFlowReadable, let report = model.report else { return [] }
        return lineCard(report) + accountsCard(report) + cardsCard(report) + fixedCard(report) + plannedCard(report) + dailyCard(report)
    }

    private func heading(_ id: String, _ title: String, trailing: String? = nil) -> LedgerUICardPart {
        .content(id: id + "-heading", LedgerUIEventHeading(title: title, trailing: trailing, insets: NSDirectionalEdgeInsets(
            top: 28, leading: 0, bottom: LedgerSpace.medium, trailing: 0)))
    }

    private func note(_ id: String, _ text: String) -> LedgerUICardPart {
        .content(id: id + "-note", LedgerUIFormWords(text: text, insets: NSDirectionalEdgeInsets(
            top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card)), gap: LedgerSpace.small)
    }

    private func figure(_ minorUnits: Int, _ report: LedgerCashFlowReport) -> String {
        LedgerCashFlowText.figure(minorUnits, currency: report.currency, visible: session.amountsVisible)
    }

    // MARK: The line

    private func lineCard(_ report: LedgerCashFlowReport) -> [LedgerUICardPart] {
        let set = session.cashFlowSettings.line(in: report.currency), alerts = set != nil && reminders.settings.cashFlow.isEnabled
        let card = LedgerUICardPart.card(id: "line", [
            .field(LedgerUICardField(id: "cash-flow-line", title: String(localized: "安全线"),
                                     control: .text(line, placeholder: String(localized: "没设"), kind: .amount),
                                     unit: MoneyText.currencySymbol(for: report.currency), write: LedgerUIFormAction { line = $0 })),
            .entry(LedgerUICardEntry(id: "cash-flow-alert", title: String(localized: "要低于安全线时提醒"), detail: String(localized: "提前 3 天，早上 9 点"),
                                     enabled: set != nil, on: alerts,
                                     set: LedgerUIFormAction { on in reminders.update { $0.cashFlow.isEnabled = on } })),
        ])
        if alerts, reminders.permission == .denied { return [card, .hosted(id: "denied", gap: LedgerSpace.small)] }
        return set == nil ? [card, note("line", String(localized: "你希望账上至少留多少钱。设了才会画线和提醒。"))] : [card]
    }

    private func readLine() {
        guard !lineRead, let report = model.report else { return }
        lineRead = true
        if let set = session.cashFlowSettings.line(in: report.currency) { line = LedgerBudgetInput.field(minorUnits: set) }
    }

    private func keepLine(_ report: LedgerCashFlowReport) {
        var settings = session.cashFlowSettings
        guard lineRead, let amount = LedgerBudgetInput.minorUnits(line), amount != settings.line(in: report.currency) ?? 0 else { return }
        settings.line = amount > 0 ? amount : nil
        settings.lineCurrency = report.currency
        session.cashFlowSettings = settings
    }

    // MARK: Accounts

    private func accountsCard(_ report: LedgerCashFlowReport) -> [LedgerUICardPart] {
        [
            heading("accounts", String(localized: "从哪些钱算起"),
                    trailing: String(localized: "现在共 \(figure(report.counted.reduce(0) { $0 + $1.balance }, report))")),
            .card(id: "accounts", report.accounts.map { account -> LedgerUICardItem in
                .entry(LedgerUICardEntry(
                    id: "cash-flow-account-" + account.account, title: account.label, dimmed: !account.counted, value: figure(account.balance, report),
                    strong: false,
                    mark: LedgerUICardEntry.Mark(symbol: account.counted ? "checkmark.circle.fill" : "circle", size: 19, token: account.counted ? .fill : .edge),
                    selected: account.counted, tap: LedgerUIFormAction { toggle(account, report) }))
            }),
        ]
    }

    private func toggle(_ account: LedgerCashFlowAccount, _ report: LedgerCashFlowReport) {
        var counted = report.counted.map(\.account)
        if account.counted { counted.removeAll { $0 == account.account } } else { counted.append(account.account) }
        // With none left there is nothing to forecast.
        guard !counted.isEmpty else { return }
        LedgerFeedback.selection()
        session.cashFlowSettings.accounts = counted
    }

    // MARK: What is expected

    private func cardsCard(_ report: LedgerCashFlowReport) -> [LedgerUICardPart] {
        guard !report.cards.isEmpty else { return [] }
        return [
            heading("cards", String(localized: "信用卡账单")),
            .card(id: "cards", report.cards.enumerated().map { index, card -> LedgerUICardItem in
                .entry(LedgerUICardEntry(id: "cash-flow-card-\(index)", title: card.label, detail: cardNote(card), dimmed: !card.counted,
                                         value: String(localized: "每月 \(card.dueDay) 日"), strong: false))
            }),
            note("cards", String(localized: "刷卡花的钱在还款日才算，不算进日常花销，免得算两遍。")),
        ]
    }

    private func cardNote(_ card: LedgerCashFlowCard) -> String? {
        guard card.counted else { return String(localized: "用没算进来的账户还，不计") }
        switch card.dueFrom {
        case .ledger: return nil
        case .history: return String(localized: "没填还款日，按以前还款的日子估的")
        case .default: return String(localized: "没填还款日，先按 5 日算")
        }
    }

    private func fixedCard(_ report: LedgerCashFlowReport) -> [LedgerUICardPart] {
        let rules = Set(report.flows.filter { $0.source == .recurring }.map(\.key)).count
        let recurring = LedgerUICardItem.entry(LedgerUICardEntry(
            id: "cash-flow-recurring", title: String(localized: "周期记账"),
            detail: rules == 0 ? String(localized: "一年里没有") : String(localized: "一年里有 \(rules) 项"), chevron: true,
            tap: LedgerUIFormAction { showsRecurring = true }))
        let found = report.found.map { item -> LedgerUICardItem in
            let amount = LedgerCashFlowText.signed(item.amount, currency: report.currency, visible: session.amountsVisible)
            let skipped = session.cashFlowSettings.skipped.contains(item.key)
            return .entry(LedgerUICardEntry(
                id: "cash-flow-found-" + item.key, title: item.name, detail: String(localized: "每月 \(item.day) 日左右，\(amount)"), dimmed: skipped,
                on: !skipped, set: LedgerUIFormAction { on in
                    if on { session.cashFlowSettings.skipped.remove(item.key) } else { session.cashFlowSettings.skipped.insert(item.key) }
                }))
        }
        let parts = [heading("fixed", String(localized: "固定的进出")), LedgerUICardPart.card(id: "fixed", [recurring] + found)]
        return parts + (found.isEmpty ? [] : [note("fixed", String(localized: "带开关的是从流水里认出来的：连着三个月都有，金额差不多。不对就关掉。"))])
    }

    private func plannedCard(_ report: LedgerCashFlowReport) -> [LedgerUICardPart] {
        guard !report.planned.isEmpty || report.ignored > 0 else { return [] }
        var parts = [heading("planned", String(localized: "你加的"))]
        if !report.planned.isEmpty {
            parts.append(.card(id: "planned", report.planned.map { planned -> LedgerUICardItem in
                let amount = LedgerBudgetText.figure(planned.amount, currency: planned.currency, home: report.currency, visible: session.amountsVisible)
                return .entry(LedgerUICardEntry(
                    id: "cash-flow-planned-" + planned.id, title: planned.name, detail: detail(planned), dimmed: planned.state != .waiting,
                    value: (planned.amount > 0 ? "+" : "") + amount, strong: false, enabled: session.canEditCashFlow,
                    tap: LedgerUIFormAction { editing = LedgerCashFlowEditRequest(report: report, planned: planned) }))
            }))
        }
        if report.ignored > 0 { parts.append(note("planned", String(localized: "cash-flow.bean 里有 \(report.ignored) 条读不懂，没有算。"))) }
        return parts
    }

    private func detail(_ planned: LedgerCashFlowPlanned) -> String {
        let day = (planned.yearly ? String(localized: "每年") + " " : "") + LedgerEventText.monthDay(planned.date)
        switch planned.state {
        case .waiting: return day
        case .done: return day + String(localized: "，") + String(localized: "已经记下了")
        case .past: return day + String(localized: "，") + String(localized: "过期了，没有算")
        }
    }

    // MARK: Everyday spending

    private func dailyCard(_ report: LedgerCashFlowReport) -> [LedgerUICardPart] {
        let names = LedgerBudgetNames(session)
        let average = String(localized: "近 \(report.daily.history) 天的平均，去掉了大额的")
        let rows = report.daily.parts.enumerated().map { index, part -> LedgerUICardItem in
            let title = part.budget.isEmpty ? String(localized: "其他")
                : part.name.isEmpty ? names.title(part.accounts.first ?? part.budget) : part.name
            return .entry(LedgerUICardEntry(
                id: "cash-flow-daily-\(index)", title: title,
                detail: part.until.map { String(localized: "预算没花完的，摊到 \(LedgerEventText.monthDay($0))") } ?? average,
                value: figure(part.amount, report), strong: false))
        }
        let none = LedgerUICardItem.entry(LedgerUICardEntry(
            id: "cash-flow-daily-none", title: String(localized: "近 \(report.daily.history) 天没有直接付的花销")))
        return [
            heading("daily", String(localized: "日常花销"), trailing: String(localized: "每天 \(figure(report.daily.days.first ?? 0, report))")),
            .card(id: "daily", rows.isEmpty ? [none] : rows),
            note("daily", String(localized: "只算直接从上面这些账户付的。固定的进出不在里面。")),
        ]
    }
}
