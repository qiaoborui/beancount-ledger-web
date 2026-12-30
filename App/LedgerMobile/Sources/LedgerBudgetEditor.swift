import SwiftUI

struct LedgerBudgetEditRequest: Identifiable {
    let id = UUID()
    let report: LedgerBudgetReport
    /// The budget to change; nil makes a new one.
    var line: LedgerBudgetLine?
    /// A category to begin a new one with.
    var account: String?
}

/// One budget: how much, how often it starts over, and what it covers.
struct LedgerBudgetEditor: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var reminders = LedgerLocalReminders.shared
    let request: LedgerBudgetEditRequest
    /// The key it is saved under.
    var onSave: (String) -> Void = { _ in }

    private enum Picking: Identifiable {
        case category, tags, payingAccount
        var id: Self { self }
    }

    @State private var draft: LedgerBudgetDraft
    @State private var amount = ""
    @State private var start = Date()
    @State private var until = Date()
    @State private var alert = false
    @State private var alertChanged = false
    @State private var picking: Picking?
    @State private var prepared = false
    @State private var busy = false
    @State private var errorMessage: String?

    private var report: LedgerBudgetReport { request.report }

    init(request: LedgerBudgetEditRequest, onSave: @escaping (String) -> Void = { _ in }) {
        self.request = request
        self.onSave = onSave
        _draft = State(initialValue: request.line.map { LedgerBudgetDraft($0) } ?? LedgerBudgetDraft(currency: request.report.currency))
    }

    /// The draft with the fields that are typed or picked apart from it.
    private var filled: LedgerBudgetDraft {
        var filled = draft
        filled.amount = LedgerBudgetInput.minorUnits(amount) ?? 0
        filled.name = LedgerBudgetDraft.cleaned(name: draft.name)
        filled.separate = separate
        if filled.isPlan, filled.name.isEmpty { filled.name = suggestion }
        if filled.period == .once { (filled.start, filled.until) = (LedgerDateRange.format(start), LedgerDateRange.format(until)) }
        if alertChanged { filled.alert = alert }
        return filled
    }

    /// The one category picked has a budget already, such as a monthly one
    /// beside this weekly one.
    private var separate: Bool {
        draft.accounts.count == 1 && report.budgets.contains { $0.key == draft.accounts[0] && $0.key != request.line?.key }
    }

    private var suggestion: String {
        let name = LedgerBudgetNames(session).suggestion(draft)
        return separate && draft.period != .once ? LedgerBudgetText.every(draft.period) + name : name
    }

    private var canSave: Bool {
        !busy && filled.problem == nil && (changed(filled) || alertChanged)
    }

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(margin: LedgerSpace.page, top: 6, bottom: LedgerSpace.section + LedgerSpace.small, parts: parts, dock: LedgerUICardDock(
                // Over the keyboard too, which comes up by itself.
                id: "budget-save", title: String(localized: "保存"), enabled: canSave || busy, busy: busy, rides: true,
                tap: LedgerUIFormAction { Task { await save() } }), host: { _ in AnyView(LedgerReminderDeniedButton().padding(.horizontal, LedgerSpace.card)) })
            .ledgerToast($errorMessage)
            .navigationTitle(request.line == nil ? "新预算" : "编辑预算")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.disabled(busy)
                        .accessibilityLabel("取消").accessibilityIdentifier("budget-cancel")
                }
            }
            .sheet(item: $picking) { picker($0).ledgerPrivacyProtectedSheet() }
        }
        .interactiveDismissDisabled(busy)
        .onAppear(perform: prepare)
        .onChange(of: start) { _, day in until = max(until, day) }
        .task { await reminders.refreshPermission() }
    }

    private func changed(_ filled: LedgerBudgetDraft) -> Bool {
        guard let line = request.line else { return true }
        var before = LedgerBudgetDraft(line)
        before.separate = filled.separate
        return before != filled
    }

    // MARK: Content

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = [
            .content(id: "header", header),
            .card(id: "period", period),
            heading("scope-heading", String(localized: "算哪些支出"),
                    trailing: draft.accounts.isEmpty ? String(localized: "不选就是所有分类") : String(localized: "选几个都行")),
            .content(id: "scope", scope),
        ]
        if draft.period != .once {
            parts.append(heading("rollover-heading", String(localized: "到期以后")))
            parts.append(.card(id: "rollover", [
                toggle(String(localized: "没花完的留到下一期"), draft.carryLeft, id: "budget-carry-left") { draft.carryLeft = $0 },
                toggle(String(localized: "超出的从下一期扣"), draft.carryOver, id: "budget-carry-over") { draft.carryOver = $0 },
            ]))
        }
        parts.append(.card(id: "alert", [toggle(String(localized: "超支时提醒"), alert, id: "budget-alert") {
            alert = $0
            alertChanged = true
        }], gap: draft.period == .once ? 28 : LedgerSpace.small))
        if alert, !reminders.settings.budget.isEnabled {
            parts.append(.content(id: "alert-off", LedgerUIFormWords(
                text: String(localized: "超支提醒现在是关的。保存后会打开，别的预算超支也会提醒。"),
                insets: NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card)), gap: LedgerSpace.small))
        } else if alert, reminders.permission == .denied {
            parts.append(.hosted(id: "alert-denied", gap: LedgerSpace.small))
        }
        return parts
    }

    private func heading(_ id: String, _ title: String, trailing: String? = nil) -> LedgerUICardPart {
        .content(id: id, LedgerUIEventHeading(title: title, trailing: trailing, insets: NSDirectionalEdgeInsets(
            top: 28, leading: 0, bottom: LedgerSpace.medium, trailing: 0)))
    }

    private func toggle(_ title: String, _ on: Bool, id: String, set: @escaping (Bool) -> Void) -> LedgerUICardItem {
        .field(LedgerUICardField(id: id, title: title, control: .toggle(on), own: true, set: LedgerUIFormAction(set)))
    }

    // MARK: Name and amount

    private var header: LedgerUIBudgetAmount {
        LedgerUIBudgetAmount(
            name: draft.name, suggestion: suggestion, amount: amount, valid: LedgerBudgetInput.minorUnits(amount) != nil,
            currency: draft.currency, currencies: currencies,
            usual: usual.map { usual in
                let figure = LedgerBudgetText.figure(usual, currency: report.currency, home: report.currency, visible: session.amountsVisible)
                return String(localized: "按平时的花法，\(LedgerBudgetText.every(draft.period))大约 \(figure)")
            },
            begins: request.line == nil && request.account == nil ? .amount : nil,
            rename: LedgerUIFormAction { draft.name = $0 }, write: LedgerUIFormAction { amount = $0 },
            choose: LedgerUIFormAction { draft.currency = $0 },
            useUsual: LedgerUIFormAction {
                if let usual { amount = LedgerBudgetInput.field(minorUnits: LedgerBudgetReport.rounded(usual)) }
            })
    }

    private var currencies: [String] {
        let known = session.ledger?.commodities.filter { !$0.isEmpty } ?? []
        return known.contains(draft.currency) ? known : [draft.currency] + known
    }

    /// What the categories usually cost in a period, from the last months.
    private var usual: Int? {
        guard draft.period != .once, draft.tags.isEmpty, draft.paidFrom.isEmpty, draft.currency == report.currency, !draft.accounts.isEmpty,
              let monthly = report.average(accounts: draft.accounts), monthly > 0 else { return nil }
        switch draft.period {
        case .weekly: return monthly * 12 / 52
        case .quarterly: return monthly * 3
        case .yearly: return monthly * 12
        case .monthly, .once: return monthly
        }
    }

    private var period: [LedgerUICardItem] {
        let periods = LedgerBudgetPeriod.allCases
        var items: [LedgerUICardItem] = [.choice(LedgerUICardChoice(
            id: "budget-period", titles: periods.map(LedgerBudgetText.every), identifiers: periods.map { "budget-period-\($0.rawValue)" },
            chosen: periods.firstIndex(of: draft.period) ?? 0, choose: LedgerUIFormAction { draft.period = periods[$0] }))]
        guard draft.period == .once else { return items }
        items.append(.field(LedgerUICardField(id: "budget-start", title: String(localized: "开始"), control: .date(start),
                                              pick: LedgerUIFormAction { start = $0 })))
        items.append(.field(LedgerUICardField(id: "budget-until", title: String(localized: "结束"), control: .date(until), earliest: start,
                                              pick: LedgerUIFormAction { until = $0 })))
        return items
    }

    // MARK: Scope

    private var scope: LedgerUIBudgetScope {
        let names = LedgerBudgetNames(session)
        func chips(_ accounts: [String]) -> [LedgerUIBudgetScope.Chip] { accounts.map { LedgerUIBudgetScope.Chip(account: $0, title: names.title($0)) } }
        return LedgerUIBudgetScope(
            categories: chips(draft.accounts), tags: draft.tags.map { "#" + $0 }.joined(separator: " "), accounts: chips(draft.paidFrom),
            large: dynamicTypeSize.isAccessibilitySize,
            removeCategory: LedgerUIFormAction { account in draft.accounts.removeAll { $0 == account } },
            removeAccount: LedgerUIFormAction { account in draft.paidFrom.removeAll { $0 == account } },
            pick: LedgerUIFormAction { pick in
                LedgerUI.endEditing()
                picking = switch pick {
                case .category: .category
                case .tags: .tags
                case .payingAccount: .payingAccount
                }
            })
    }

    @ViewBuilder private func picker(_ picking: Picking) -> some View {
        let names = LedgerBudgetNames(session)
        switch picking {
        case .category:
            NavigationStack {
                LedgerAccountPicker(closes: true, title: String(localized: "加分类"), accounts: names.categories(besides: draft.accounts),
                    selection: Binding(get: { "" }, set: { add($0, to: \.accounts, prefixes: ["Expenses:"]) }))
            }
        case .payingAccount:
            NavigationStack {
                LedgerAccountPicker(closes: true, title: String(localized: "付款账户"), accounts: names.payingAccounts(besides: draft.paidFrom),
                    selection: Binding(get: { "" }, set: { add($0, to: \.paidFrom, prefixes: ["Assets:", "Liabilities:"]) }))
            }
        case .tags:
            ManualEntryTagSheet(tags: $draft.tags, known: ManualEntryHistoryCache.current(session).tags, inked: true)
        }
    }

    private func add(_ account: String, to list: WritableKeyPath<LedgerBudgetDraft, [String]>, prefixes: [String]) {
        guard prefixes.contains(where: account.hasPrefix), !draft[keyPath: list].contains(account) else { return }
        draft[keyPath: list].append(account)
    }

    // MARK: Changes

    private func prepare() {
        guard !prepared else { return }
        prepared = true
        alert = draft.alert && reminders.settings.budget.isEnabled
        start = LedgerDateRange.parse(draft.start) ?? session.now
        until = LedgerDateRange.parse(draft.until) ?? session.now.addingTimeInterval(7 * 86_400)
        if request.line != nil {
            amount = LedgerBudgetInput.field(minorUnits: draft.amount)
        } else if let account = request.account {
            draft.accounts = [account]
            if let usual { amount = LedgerBudgetInput.field(minorUnits: LedgerBudgetReport.rounded(usual)) }
        }
    }

    private func save() async {
        guard canSave else { return }
        let draft = filled
        LedgerUI.endEditing()
        busy = true
        defer { busy = false }
        do {
            if changed(draft) {
                try await session.saveBudgets([.save(draft, replacing: request.line?.key)], sources: report.sources)
            }
            if alertChanged, alert, !reminders.settings.budget.isEnabled { reminders.update { $0.budget.isEnabled = true } }
            LedgerFeedback.selection()
            onSave(draft.key)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
