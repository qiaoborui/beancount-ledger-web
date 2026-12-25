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
    @FocusState private var focused: Field?

    private enum Field { case name, amount }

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
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let errorMessage { StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.bottom, LedgerSpace.medium) }
                    header
                    periodCard
                    scopeCard
                    if draft.period != .once { rolloverCard }
                    alertCard
                }
                .padding(.horizontal, LedgerSpace.page)
                .padding(.top, 6)
                .padding(.bottom, LedgerSpace.section)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .safeAreaInset(edge: .bottom) {
                // The keyboard's 完成 floats over this place.
                if focused == nil {
                    Button { Task { await save() } } label: { PrimaryButtonLabel(title: String(localized: "保存"), loading: busy) }
                        .buttonStyle(.plain)
                        .disabled(!canSave)
                        .opacity(canSave || busy ? 1 : 0.4)
                        .padding(.horizontal, LedgerSpace.page)
                        .padding(.vertical, LedgerSpace.small)
                        .background(BalancedPalette.page)
                        .accessibilityIdentifier("budget-save")
                }
            }
            .navigationTitle(request.line == nil ? "新预算" : "编辑预算")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.disabled(busy)
                        .accessibilityLabel("取消").accessibilityIdentifier("budget-cancel")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focused = nil }
                }
            }
            .sheet(item: $picking) { picker($0).ledgerPrivacyProtectedSheet() }
        }
        .interactiveDismissDisabled(busy)
        .onAppear(perform: prepare)
    }

    private func changed(_ filled: LedgerBudgetDraft) -> Bool {
        guard let line = request.line else { return true }
        var before = LedgerBudgetDraft(line)
        before.separate = filled.separate
        return before != filled
    }

    // MARK: Name and amount

    private var header: some View {
        VStack(spacing: 2) {
            TextField(suggestion, text: $draft.name)
                .balancedFont(size: LedgerType.title, weight: .semibold)
                .multilineTextAlignment(.center)
                .focused($focused, equals: .name)
                .submitLabel(.done)
                .frame(minHeight: 44)
                .accessibilityLabel("名称")
                .accessibilityIdentifier("budget-name")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Menu {
                    Picker("币种", selection: $draft.currency) {
                        ForEach(currencies, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                } label: {
                    Text(verbatim: MoneyText.currencySymbol(for: draft.currency)).balancedFont(size: LedgerType.title, weight: .medium)
                        .foregroundStyle(BalancedPalette.ink)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(String(localized: "币种，当前为\(draft.currency)"))
                .accessibilityIdentifier("budget-currency")
                TextField("0", text: $amount)
                    .keyboardType(.decimalPad)
                    .balancedFont(size: LedgerType.hero, weight: .medium).monospacedDigit()
                    .fixedSize()
                    .focused($focused, equals: .amount)
                    .foregroundStyle(LedgerBudgetInput.minorUnits(amount) == nil ? BalancedPalette.expense : BalancedPalette.ink)
                    .accessibilityLabel("金额")
                    .accessibilityIdentifier("budget-amount")
                // As wide as the currency, so the number stays in the middle.
                Color.clear.frame(width: 44, height: 1)
            }
            if let usual {
                Button { amount = LedgerBudgetInput.field(minorUnits: LedgerBudgetReport.rounded(usual)) } label: {
                    Text("按平时的花法，\(LedgerBudgetText.every(draft.period))大约 \(LedgerBudgetText.figure(usual, currency: report.currency, home: report.currency, visible: session.amountsVisible))")
                        .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("用这个金额")
                .accessibilityIdentifier("budget-usual")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, LedgerSpace.page)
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

    private var periodCard: some View {
        LedgerCard {
            LedgerCardSegments(options: LedgerBudgetPeriod.allCases, selection: $draft.period, title: LedgerBudgetText.every,
                               identifier: { "budget-period-\($0.rawValue)" })
                .padding(LedgerSpace.medium)
            if draft.period == .once {
                LedgerCardField(title: String(localized: "开始")) {
                    DatePicker("开始", selection: $start, displayedComponents: .date).labelsHidden().recurringControlSize()
                        .onChange(of: start) { _, day in until = max(until, day) }
                        .accessibilityIdentifier("budget-start")
                }
                LedgerCardField(title: String(localized: "结束")) {
                    DatePicker("结束", selection: $until, in: start..., displayedComponents: .date).labelsHidden().recurringControlSize()
                        .accessibilityIdentifier("budget-until")
                }
            }
        }
    }

    // MARK: Scope

    private var scopeCard: some View {
        let names = LedgerBudgetNames(session)
        return VStack(alignment: .leading, spacing: 0) {
            LedgerEventHeading(title: String(localized: "算哪些支出"),
                               trailing: draft.accounts.isEmpty ? String(localized: "不选就是所有分类") : String(localized: "选几个都行"))
                .padding(.top, 28).padding(.bottom, LedgerSpace.medium)
            LedgerCard {
                LedgerBudgetFlow(spacing: LedgerSpace.small) {
                    ForEach(draft.accounts, id: \.self) { account in
                        chip(names.title(account)) { draft.accounts.removeAll { $0 == account } }
                    }
                    Button { focused = nil; picking = .category } label: { chipLabel(String(localized: "加分类"), systemImage: "plus") }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("budget-add-category")
                }
                .padding(LedgerSpace.medium)
                scopeRow(String(localized: "标签"), value: draft.tags.map { "#" + $0 }.joined(separator: " "), id: "budget-tags") { picking = .tags }
                if draft.paidFrom.isEmpty {
                    scopeRow(String(localized: "付款账户"), value: "", id: "budget-paid-from") { picking = .payingAccount }
                } else {
                    VStack(alignment: .leading, spacing: LedgerSpace.small) {
                        Text("付款账户").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                        LedgerBudgetFlow(spacing: LedgerSpace.small) {
                            ForEach(draft.paidFrom, id: \.self) { account in
                                chip(names.title(account)) { draft.paidFrom.removeAll { $0 == account } }
                            }
                            Button { focused = nil; picking = .payingAccount } label: { chipLabel(String(localized: "加账户"), systemImage: "plus") }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("budget-paid-from")
                        }
                    }
                    .padding(LedgerSpace.medium)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5).padding(.horizontal, LedgerSpace.card) }
                }
            }
        }
    }

    private func scopeRow(_ title: String, value: String, id: String, action: @escaping () -> Void) -> some View {
        Button { focused = nil; action() } label: {
            LedgerCardRow(systemImage: nil, title: title) {
                HStack(spacing: 6) {
                    Text(value.isEmpty ? String(localized: "不限") : value).balancedFont(size: LedgerType.note)
                        .foregroundStyle(value.isEmpty ? BalancedPalette.secondary : BalancedPalette.ink).lineLimit(1)
                    LedgerCardChevron()
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func chip(_ title: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) { chipLabel(title, systemImage: "xmark") }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "去掉\(title)"))
    }

    private func chipLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Text(title).balancedFont(size: LedgerType.note, weight: .medium).lineLimit(1)
            Image(systemName: systemImage).font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
        }
        .foregroundStyle(BalancedPalette.ink)
        .padding(.horizontal, 12)
        .frame(minHeight: 34)
        .background(LedgerCardPalette.well, in: Capsule())
        .frame(minHeight: 44)
        .contentShape(Rectangle())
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
            ManualEntryTagSheet(tags: $draft.tags, known: ManualEntryHistoryCache.current(session).tags)
        }
    }

    private func add(_ account: String, to list: WritableKeyPath<LedgerBudgetDraft, [String]>, prefixes: [String]) {
        guard prefixes.contains(where: account.hasPrefix), !draft[keyPath: list].contains(account) else { return }
        draft[keyPath: list].append(account)
    }

    // MARK: Rollover and alert

    private var rolloverCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerEventHeading(title: String(localized: "到期以后")).padding(.top, 28).padding(.bottom, LedgerSpace.medium)
            LedgerCard {
                toggle(String(localized: "没花完的留到下一期"), isOn: $draft.carryLeft, identifier: "budget-carry-left")
                toggle(String(localized: "超出的从下一期扣"), isOn: $draft.carryOver, identifier: "budget-carry-over")
            }
        }
    }

    /// The app's own switch: the system's white knob is lost on the light fill
    /// of dark mode.
    private func toggle(_ title: String, isOn: Binding<Bool>, identifier: String) -> some View {
        LedgerCardField(title: title) {
            Toggle(isOn: isOn) { EmptyView() }.toggleStyle(BalancedToggleStyle())
                .accessibilityLabel(title).accessibilityIdentifier(identifier)
        }
    }

    private var alertCard: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.small) {
            LedgerCard {
                toggle(String(localized: "超支时提醒"), isOn: Binding(get: { alert }, set: { alert = $0; alertChanged = true }),
                       identifier: "budget-alert")
            }
            if alert, !reminders.settings.budget.isEnabled {
                Text("超支提醒现在是关的。保存后会打开，别的预算超支也会提醒。").balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.meta).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, LedgerSpace.card)
            } else if alert, reminders.permission == .denied {
                LedgerReminderDeniedButton().padding(.horizontal, LedgerSpace.card)
            }
        }
        .padding(.top, draft.period == .once ? 28 : LedgerSpace.small)
        .task { await reminders.refreshPermission() }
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
        } else {
            focused = .amount
        }
    }

    private func save() async {
        guard canSave else { return }
        let draft = filled
        focused = nil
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

/// Chips that wrap to the next line.
private struct LedgerBudgetFlow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let placed = place(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? placed.size.width, height: placed.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, place(subviews, width: bounds.width).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { (x, y, line) = (0, y + line, 0) }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, size.height)
        }
        return (frames, CGSize(width: widest, height: y + line))
    }
}
