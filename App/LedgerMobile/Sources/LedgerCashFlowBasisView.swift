import SwiftUI

/// 怎么算的: the line, the accounts, and everything the forecast is made of.
struct LedgerCashFlowBasisView: View {
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject var model: LedgerCashFlowModel
    @ObservedObject private var reminders = LedgerLocalReminders.shared
    @State private var line = ""
    @State private var editing: LedgerCashFlowEditRequest?
    @FocusState private var typing: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if session.cashFlowReadable, let report = model.report {
                    lineCard(report)
                    accountsCard(report)
                    cardsCard(report)
                    fixedCard(report)
                    plannedCard(report)
                    dailyCard(report)
                }
            }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.bottom, LedgerSpace.section)
            .frame(maxWidth: LedgerLayout.readableContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("cash-flow-basis-page")
        .ledgerSubpageChrome(String(localized: "怎么算的"))
        .environment(\.ledgerBarlessPush, true)
        .modifier(LedgerCashFlowReading(model: model))
        .sheet(item: $editing) { request in
            LedgerCashFlowEditor(request: request).ledgerPrivacyProtectedSheet()
        }
        .task { await reminders.refreshPermission() }
        // The balance goes under another line now.
        .onDisappear {
            if let report = model.report { keepLine(report) }
            if reminders.settings.cashFlow.isEnabled { reminders.reschedule() }
        }
    }

    private func heading(_ title: String, trailing: String? = nil) -> some View {
        LedgerEventHeading(title: title, trailing: trailing).padding(.top, 28).padding(.bottom, LedgerSpace.medium)
    }

    private func note(_ text: String) -> some View {
        Text(text).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, LedgerSpace.card).padding(.top, LedgerSpace.small)
    }

    private func figure(_ minorUnits: Int, _ report: LedgerCashFlowReport) -> String {
        LedgerCashFlowText.figure(minorUnits, currency: report.currency, visible: session.amountsVisible)
    }

    private func value(_ text: String) -> some View {
        Text(text).balancedFont(size: LedgerType.body).monospacedDigit().foregroundStyle(BalancedPalette.ink).lineLimit(1).fixedSize()
    }

    // MARK: The line

    private func lineCard(_ report: LedgerCashFlowReport) -> some View {
        let set = session.cashFlowSettings.line(in: report.currency)
        return VStack(alignment: .leading, spacing: 0) {
            LedgerCard {
                LedgerCardField(title: String(localized: "安全线")) {
                    Text(verbatim: MoneyText.currencySymbol(for: report.currency)).foregroundStyle(BalancedPalette.meta)
                    TextField("没设", text: $line)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .fixedSize()
                        .focused($typing)
                        .accessibilityLabel("安全线")
                        .accessibilityIdentifier("cash-flow-line")
                }
                LedgerCardRow(systemImage: nil, title: String(localized: "要低于安全线时提醒"), detail: String(localized: "提前 3 天，早上 9 点")) {
                    Toggle(isOn: Binding(get: { set != nil && reminders.settings.cashFlow.isEnabled },
                                         set: { on in reminders.update { $0.cashFlow.isEnabled = on } })) { EmptyView() }
                        .toggleStyle(BalancedToggleStyle())
                        .fixedSize()
                        .disabled(set == nil)
                        .accessibilityLabel("要低于安全线时提醒")
                        .accessibilityIdentifier("cash-flow-alert")
                }
            }
            if set != nil, reminders.settings.cashFlow.isEnabled, reminders.permission == .denied {
                LedgerReminderDeniedButton().padding(.horizontal, LedgerSpace.card).padding(.top, LedgerSpace.small)
            } else if set == nil {
                note(String(localized: "你希望账上至少留多少钱。设了才会画线和提醒。"))
            }
        }
        .padding(.top, LedgerSpace.small)
        .onAppear { if line.isEmpty, let set { line = LedgerBudgetInput.field(minorUnits: set) } }
        // Not on every key: each change redraws whatever shows the session.
        .task(id: line) {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            keepLine(report)
        }
    }

    private func keepLine(_ report: LedgerCashFlowReport) {
        var settings = session.cashFlowSettings
        guard let amount = LedgerBudgetInput.minorUnits(line), amount != settings.line(in: report.currency) ?? 0 else { return }
        settings.line = amount > 0 ? amount : nil
        settings.lineCurrency = report.currency
        session.cashFlowSettings = settings
    }

    // MARK: Accounts

    private func accountsCard(_ report: LedgerCashFlowReport) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(String(localized: "从哪些钱算起"),
                    trailing: String(localized: "现在共 \(figure(report.counted.reduce(0) { $0 + $1.balance }, report))"))
            LedgerCard {
                ForEach(report.accounts) { account in
                    Button { toggle(account, report) } label: {
                        LedgerCardRow(systemImage: nil, title: account.label, dimmed: !account.counted) {
                            HStack(spacing: LedgerSpace.medium) {
                                value(figure(account.balance, report))
                                Image(systemName: account.counted ? "checkmark.circle.fill" : "circle").font(.system(size: 19))
                                    .foregroundStyle(account.counted ? BalancedPalette.fill : BalancedPalette.edge)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(account.counted ? .isSelected : [])
                    .accessibilityIdentifier("cash-flow-account-" + account.account)
                }
            }
        }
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

    @ViewBuilder private func cardsCard(_ report: LedgerCashFlowReport) -> some View {
        if !report.cards.isEmpty {
            heading(String(localized: "信用卡账单"))
            LedgerCard {
                ForEach(report.cards) { card in
                    LedgerCardRow(systemImage: nil, title: card.label, detail: cardNote(card), dimmed: !card.counted) {
                        value(String(localized: "每月 \(card.dueDay) 日"))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            note(String(localized: "刷卡花的钱在还款日才算，不算进日常花销，免得算两遍。"))
        }
    }

    private func cardNote(_ card: LedgerCashFlowCard) -> String? {
        guard card.counted else { return String(localized: "用没算进来的账户还，不计") }
        switch card.dueFrom {
        case .ledger: return nil
        case .history: return String(localized: "没填还款日，按以前还款的日子估的")
        case .default: return String(localized: "没填还款日，先按 5 日算")
        }
    }

    @ViewBuilder private func fixedCard(_ report: LedgerCashFlowReport) -> some View {
        let rules = Set(report.flows.filter { $0.source == .recurring }.map(\.key)).count
        heading(String(localized: "固定的进出"))
        LedgerCard {
            NavigationLink { LedgerRecurringView() } label: {
                LedgerCardRow(systemImage: nil, title: String(localized: "周期记账"),
                              detail: rules == 0 ? String(localized: "90 天里没有") : String(localized: "90 天里有 \(rules) 项"))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cash-flow-recurring")
            ForEach(report.found) { item in
                LedgerCardRow(systemImage: nil, title: item.name, detail: String(localized: "每月 \(item.day) 日左右，\(LedgerCashFlowText.signed(item.amount, currency: report.currency, visible: session.amountsVisible))"),
                              dimmed: session.cashFlowSettings.skipped.contains(item.key)) {
                    Toggle(isOn: Binding(get: { !session.cashFlowSettings.skipped.contains(item.key) }, set: { on in
                        if on { session.cashFlowSettings.skipped.remove(item.key) } else { session.cashFlowSettings.skipped.insert(item.key) }
                    })) { EmptyView() }
                        .toggleStyle(BalancedToggleStyle())
                        .fixedSize()
                        .accessibilityLabel(Text(verbatim: item.name))
                }
            }
        }
        if !report.found.isEmpty { note(String(localized: "带开关的是从流水里认出来的：连着三个月都有，金额差不多。不对就关掉。")) }
    }

    @ViewBuilder private func plannedCard(_ report: LedgerCashFlowReport) -> some View {
        if !report.planned.isEmpty || report.ignored > 0 {
            heading(String(localized: "你加的"))
            if !report.planned.isEmpty {
                LedgerCard {
                    ForEach(report.planned) { planned in
                        Button { editing = LedgerCashFlowEditRequest(report: report, planned: planned) } label: {
                            LedgerCardRow(systemImage: nil, title: planned.name, detail: detail(planned), dimmed: planned.state != .waiting) {
                                value((planned.amount > 0 ? "+" : "") + LedgerBudgetText.figure(planned.amount, currency: planned.currency,
                                                                                              home: report.currency, visible: session.amountsVisible))
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!session.canEditCashFlow)
                        .accessibilityIdentifier("cash-flow-planned")
                    }
                }
            }
            if report.ignored > 0 { note(String(localized: "cash-flow.bean 里有 \(report.ignored) 条读不懂，没有算。")) }
        }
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

    private func dailyCard(_ report: LedgerCashFlowReport) -> some View {
        let names = LedgerBudgetNames(session)
        return VStack(alignment: .leading, spacing: 0) {
            heading(String(localized: "日常花销"), trailing: String(localized: "每天 \(figure(report.daily.days.first ?? 0, report))"))
            LedgerCard {
                if report.daily.parts.isEmpty {
                    LedgerCardRow(systemImage: nil, title: String(localized: "近 \(report.daily.history) 天没有直接付的花销")) { EmptyView() }
                }
                ForEach(Array(report.daily.parts.enumerated()), id: \.offset) { _, part in
                    LedgerCardRow(systemImage: nil, title: part.budget.isEmpty ? String(localized: "其他") : part.name.isEmpty ? names.title(part.accounts.first ?? part.budget) : part.name,
                                  detail: part.until.map { String(localized: "预算没花完的，摊到 \(LedgerEventText.monthDay($0))") }
                                      ?? String(localized: "近 \(report.daily.history) 天的平均，去掉了大额的")) {
                        value(figure(part.amount, report))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            note(String(localized: "只算直接从上面这些账户付的。固定的进出不在里面。"))
        }
    }
}
