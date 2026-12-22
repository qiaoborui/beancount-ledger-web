import SwiftUI

/// 周期记账: rent, subscriptions, salary. What is due waits at the top until
/// it is recorded (through the change preview) or skipped; nothing is written
/// by itself. The rules live in the ledger (`LedgerRecurring.swift`).
struct LedgerRecurringView: View {
    @EnvironmentObject private var session: LedgerSession

    @State private var snapshot: LedgerRecurringSnapshot?
    @State private var errorMessage: String?
    @State private var editor: EditorTarget?
    @State private var recording: RecordTarget?
    @State private var preview: PreparedBookkeepingChange?
    @State private var preparing = false

    private struct EditorTarget: Identifiable {
        let id = UUID()
        let rule: LedgerRecurringRule?
    }

    private struct RecordTarget: Identifiable {
        let rule: LedgerRecurringRule
        let period: String
        var id: String { rule.id + period }
    }

    private struct LoadKey: Equatable {
        let revision: UUID?
        let ready: Bool
    }

    private var today: String { LedgerDateRange.today(now: session.now) }
    private var writable: Bool { !session.isReadOnlyLedger }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let errorMessage {
                    StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.top, 6)
                }
                if let snapshot { content(snapshot) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.fill)
        .accessibilityIdentifier("recurring-list")
        .terminalPageChrome(String(localized: "周期记账"), isRoot: false, showsSync: false, actions: AnyView(
            Button { editor = EditorTarget(rule: nil) } label: {
                Image(systemName: "plus").font(.system(size: 16)).frame(width: 44, height: 44)
                    .foregroundStyle(BalancedPalette.ink)
            }
            .disabled(!writable || snapshot == nil)
            .accessibilityLabel("新建周期账单")
            .accessibilityIdentifier("recurring-add")
        ))
        .task(id: LoadKey(revision: session.localTransactionPresentationRevision,
                          ready: session.phase == .ready && !session.privacyShielded)) { await load() }
        .sheet(item: $editor, onDismiss: { Task { await load() } }) { target in
            LedgerRecurringEditor(rule: target.rule, session: session).ledgerPrivacyProtectedSheet()
        }
        .sheet(item: $recording, onDismiss: { Task { await load() } }) { target in
            LedgerRecurringRecordSheet(rule: target.rule, period: target.period).ledgerPrivacyProtectedSheet()
        }
        .fullScreenCover(item: $preview, onDismiss: { Task { await load() } }) { preview in
            BookkeepingPreviewView(preview: preview) { _ in }
        }
    }

    @ViewBuilder private func content(_ snapshot: LedgerRecurringSnapshot) -> some View {
        let rules = LedgerRecurringSchedule.sorted(snapshot.rules)
        let records = LedgerRecurringSchedule.dueRecords(rules, today: today)
        if snapshot.unreadableCount > 0 {
            StatusBanner(message: String(localized: "有 \(snapshot.unreadableCount) 条周期账单的写法无法识别，请在账本文件 recurring.bean 里检查。"),
                         style: .pending).padding(.top, 6)
        }
        if rules.isEmpty {
            emptyState
        } else {
            if !records.isEmpty { dueCard(rules, records: records) }
            LedgerCardLabel(text: String(localized: "全部周期账单"), trailing: "\(rules.count)")
            LedgerCard {
                ForEach(rules) { rule in
                    Button { editor = EditorTarget(rule: rule) } label: { row(rule) }
                        .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
                        .disabled(!writable)
                        .accessibilityIdentifier("recurring-rule-\(rule.name)")
                }
            }
            LedgerRecurringReminderCard()
        }
    }

    private func dueCard(_ rules: [LedgerRecurringRule], records: [LedgerRecurringRecord]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerCardLabel(text: String(localized: "待记账"), trailing: String(localized: "\(records.count) 笔"))
                .accessibilityIdentifier("recurring-due-label")
            LedgerCard {
                ForEach(rules) { rule in
                    let periods = LedgerRecurringSchedule.due(rule, today: today)
                    if let period = periods.first {
                        Button { recording = RecordTarget(rule: rule, period: period) } label: {
                            LedgerCardRow(systemImage: rule.kind.systemImage, title: rule.name,
                                          detail: Self.dueDetail(period, more: periods.count - 1)) { amount(rule) }
                        }
                        .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
                        .disabled(!writable)
                        .accessibilityIdentifier("recurring-due-\(rule.name)")
                    }
                }
            }
            if records.count > 1, writable {
                Button { Task { await prepare(records) } } label: {
                    PrimaryButtonLabel(title: String(localized: "全部记账（\(records.count) 笔）"), loading: preparing)
                }
                .buttonStyle(.plain)
                .disabled(preparing)
                .padding(.top, 12)
                .accessibilityIdentifier("recurring-record-all")
            }
        }
    }

    private static func dueDetail(_ period: String, more: Int) -> String {
        let day = LedgerRecurringText.day(period)
        return more > 0 ? String(localized: "\(day) 到期 · 另有 \(more) 期") : String(localized: "\(day) 到期")
    }

    private func row(_ rule: LedgerRecurringRule) -> some View {
        let finished = LedgerRecurringSchedule.isFinished(rule)
        let state = finished ? String(localized: "已结束") : rule.paused ? String(localized: "已暂停")
            : String(localized: "下次 \(LedgerRecurringText.day(rule.next))")
        return LedgerCardRow(systemImage: rule.kind.systemImage, title: rule.name,
                             detail: LedgerRecurringText.frequency(rule) + " · " + state,
                             dimmed: finished || rule.paused) { amount(rule) }
    }

    private func amount(_ rule: LedgerRecurringRule) -> some View {
        Text(session.amountsVisible ? "\(rule.amount) \(rule.currency)" : "••••••")
            .balancedFont(size: LedgerType.body, weight: .medium)
            .monospacedDigit()
            .foregroundStyle(rule.kind == .income ? BalancedPalette.income : BalancedPalette.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityLabel(session.amountsVisible ? "\(rule.amount) \(rule.currency)" : String(localized: "金额已隐藏"))
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            BalancedEmptyState(glyph: "repeat", title: String(localized: "还没有周期账单"),
                detail: String(localized: "房租、订阅、工资这类定期收支，设好一次，到期后确认就能入账。"))
            if writable {
                Button { editor = EditorTarget(rule: nil) } label: {
                    Text("新建周期账单").balancedFont(size: LedgerType.body, weight: .semibold)
                        .foregroundStyle(BalancedPalette.onFill)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(BalancedPalette.fill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("recurring-empty-add")
            }
        }
    }

    private func load() async {
        guard session.phase == .ready, !session.privacyShielded else { return }
        do {
            snapshot = try await session.recurringRules()
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func prepare(_ records: [LedgerRecurringRecord]) async {
        guard !preparing, let repository = session.localRepository else { return }
        preparing = true
        defer { preparing = false }
        do {
            preview = try await repository.prepareRecurring(records)
        } catch {
            errorMessage = error.localizedDescription
            await load()
        }
    }
}

/// 到期提醒, on the page it is about; the setting is kept with 设置 › 提醒.
private struct LedgerRecurringReminderCard: View {
    @ObservedObject private var reminders = LedgerLocalReminders.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerCardLabel(text: String(localized: "提醒"))
            LedgerCard {
                VStack(spacing: 8) {
                    Toggle(isOn: Binding(get: { reminders.settings.recurring.isEnabled },
                                         set: { value in reminders.update { $0.recurring.isEnabled = value } })) {
                        Text("到期提醒").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("recurring-reminder-toggle")
                    if reminders.settings.recurring.isEnabled {
                        DatePicker(selection: time, displayedComponents: .hourAndMinute) {
                            Text("时间").balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("recurring-reminder-time")
                        if reminders.permission == .denied {
                            Button {
                                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                            } label: {
                                Text("通知已关闭，去系统设置打开").balancedFont(size: LedgerType.note)
                                    .foregroundStyle(BalancedPalette.expense)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, LedgerSpace.card)
                .padding(.vertical, 4)
            }
        }
        .task { await reminders.refreshPermission() }
    }

    private var time: Binding<Date> {
        Binding {
            let time = reminders.settings.recurring.time
            return Calendar.current.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: Date()) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            reminders.update { $0.recurring.time = LedgerReminderTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0) }
        }
    }
}

/// The overview's one line about recurring entries, only while some are due.
struct LedgerRecurringDueRow: View {
    let session: LedgerSession
    /// Changes with the ledger revision and the day.
    let refreshKey: String
    @State private var count = 0

    var body: some View {
        VStack(spacing: 0) {
            if count > 0 {
                Button { session.recurringPresented = true } label: {
                    LedgerCard {
                        LedgerCardRow(systemImage: "repeat", title: String(localized: "\(count) 笔周期账单待记账"))
                    }
                }
                .buttonStyle(LedgerCardPressStyle(cornerRadius: LedgerRound.card))
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .accessibilityIdentifier("overview-recurring-due")
            }
        }
        .task(id: refreshKey) {
            guard session.isLocal, let snapshot = try? await session.recurringRules() else { return }
            count = LedgerRecurringSchedule.dueRecords(snapshot.rules, today: LedgerDateRange.today(now: session.now)).count
        }
    }
}

/// One due period: check the amount and day, then the change preview; or skip it.
private struct LedgerRecurringRecordSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let rule: LedgerRecurringRule
    let period: String

    @State private var amount: String
    @State private var date: Date
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var preview: PreparedBookkeepingChange?
    @State private var skipping = false
    @FocusState private var editing: Bool

    init(rule: LedgerRecurringRule, period: String) {
        self.rule = rule
        self.period = period
        _amount = State(initialValue: rule.amount)
        _date = State(initialValue: LedgerDateRange.parse(period) ?? Date())
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let errorMessage {
                        StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.bottom, 8)
                    }
                    LedgerCardLabel(text: String(localized: "\(LedgerRecurringText.day(period)) 这一期"))
                    LedgerCard {
                        LedgerRecurringField(title: String(localized: "金额")) {
                            TextField("0.00", text: $amount)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .focused($editing)
                                .accessibilityIdentifier("recurring-record-amount")
                            Text(rule.currency).foregroundStyle(BalancedPalette.meta)
                        }
                        LedgerRecurringField(title: String(localized: "入账日期")) {
                            DatePicker("入账日期", selection: $date, displayedComponents: .date).labelsHidden().recurringControlSize()
                                .accessibilityIdentifier("recurring-record-date")
                        }
                        LedgerCardRow(systemImage: nil, title: accountName(rule.fromAccount) + " → " + accountName(rule.toAccount)) {
                            EmptyView()
                        }
                    }
                    Button { Task { await prepare() } } label: {
                        PrimaryButtonLabel(title: String(localized: "预览并记账"), loading: busy)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .padding(.top, 20)
                    .accessibilityIdentifier("recurring-record-preview")
                    Button { skipping = true } label: {
                        Text("跳过这一期").balancedFont(size: LedgerType.body, weight: .medium)
                            .foregroundStyle(BalancedPalette.ink)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .padding(.top, 8)
                    .accessibilityIdentifier("recurring-record-skip")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .navigationTitle(rule.name)
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { editing = false }
                }
            }
            .alert("跳过这一期？", isPresented: $skipping) {
                Button("跳过", role: .destructive) { Task { await skip() } }
                    .accessibilityIdentifier("recurring-skip-confirm")
                Button("取消", role: .cancel) { }
            } message: {
                Text("不会记账，下次到期日顺延到下一期。")
            }
        }
        .interactiveDismissDisabled(busy)
        .fullScreenCover(item: $preview) { preview in
            BookkeepingPreviewView(preview: preview) { _ in dismiss() }
        }
    }

    private func accountName(_ account: String) -> String {
        session.ledger?.accounts.first { $0.account == account }?.displayLabel ?? account
    }

    private func prepare() async {
        guard !busy, let repository = session.localRepository else { return }
        editing = false
        busy = true
        defer { busy = false }
        do {
            guard let value = LedgerRecurringText.amount(amount) else {
                throw BookkeepingError.reviewRequired(String(localized: "请填写大于 0 的金额。"))
            }
            preview = try await repository.prepareRecurring([
                LedgerRecurringRecord(ruleID: rule.id, period: period, date: LedgerDateRange.format(date), amount: value),
            ])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func skip() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let id = rule.id, period = period
            try await session.editRecurring { try $0.advance(id: id, past: period) }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Creates or changes a recurring entry.
private struct LedgerRecurringEditor: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let rule: LedgerRecurringRule?

    @State private var kind: LedgerRecurringKind
    @State private var name: String
    @State private var payee: String
    @State private var amount: String
    @State private var currency: String
    @State private var from: String
    @State private var to: String
    @State private var unit: LedgerRecurringUnit
    @State private var interval: Int
    @State private var date: Date
    @State private var ends: Bool
    @State private var until: Date
    @State private var paused: Bool
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var deleting = false
    @FocusState private var editing: Bool

    init(rule: LedgerRecurringRule?, session: LedgerSession) {
        self.rule = rule
        let accounts = session.ledger?.accounts ?? []
        let funding = accounts.filter { $0.active && $0.account.hasPrefix("Assets:") }.map(\.account)
        let next = rule.flatMap { LedgerDateRange.parse($0.next) } ?? session.now
        _kind = State(initialValue: rule?.kind ?? .expense)
        _name = State(initialValue: rule?.name ?? "")
        _payee = State(initialValue: rule?.payee ?? "")
        _amount = State(initialValue: rule?.amount ?? "")
        _currency = State(initialValue: rule?.currency ?? TransactionEditorView.defaultCurrency(
            valuation: session.ledger?.valuationCurrency, commodities: session.ledger?.commodities ?? []))
        _from = State(initialValue: rule?.fromAccount ?? TransactionEditorView.defaultFundingAccount(funding))
        _to = State(initialValue: rule?.toAccount ?? "")
        _unit = State(initialValue: rule?.unit ?? .month)
        _interval = State(initialValue: rule?.interval ?? 1)
        _date = State(initialValue: next)
        _ends = State(initialValue: rule?.until != nil)
        _until = State(initialValue: rule?.until.flatMap(LedgerDateRange.parse)
            ?? Calendar.current.date(byAdding: .year, value: 1, to: next) ?? next)
        _paused = State(initialValue: rule?.paused ?? false)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let errorMessage {
                        StatusBanner(message: errorMessage) { self.errorMessage = nil }.padding(.bottom, 8)
                    }
                    LedgerCard(padding: 12) {
                        LedgerCardSegments(options: LedgerRecurringKind.allCases, selection: $kind, title: \.title,
                                           identifier: { "recurring-kind-\($0.rawValue)" })
                    }
                    .padding(.top, 6)
                    entryCard
                    scheduleCard
                    if rule != nil {
                        Button { deleting = true } label: {
                            Text("删除周期账单").balancedFont(size: LedgerType.body, weight: .medium)
                                .foregroundStyle(BalancedPalette.expense)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .padding(.top, 20)
                        .accessibilityIdentifier("recurring-delete")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .navigationTitle(rule == nil ? "新建周期账单" : "编辑周期账单")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(busy).accessibilityIdentifier("recurring-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "正在保存..." : "保存") { Task { await save() } }
                        .fontWeight(.semibold)
                        .disabled(busy)
                        .accessibilityIdentifier("recurring-save")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { editing = false }
                }
            }
            .onChange(of: kind) { _, kind in
                // An account the new kind cannot use is asked for again.
                if !kind.allowsFrom(from) { from = "" }
                if !kind.allowsTo(to) { to = "" }
            }
            .alert("删除这个周期账单？", isPresented: $deleting) {
                Button("删除", role: .destructive) { Task { await delete() } }
                    .accessibilityIdentifier("recurring-delete-confirm")
                Button("取消", role: .cancel) { }
            } message: {
                Text("已经记入账本的交易会保留。")
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private var entryCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerCardLabel(text: String(localized: "账单"))
            LedgerCard {
                LedgerRecurringField(title: String(localized: "名称")) {
                    TextField("例如：房租", text: $name)
                        .multilineTextAlignment(.trailing)
                        .focused($editing)
                        .accessibilityIdentifier("recurring-name")
                }
                LedgerRecurringField(title: String(localized: "金额")) {
                    TextField("0.00", text: $amount)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .focused($editing)
                        .accessibilityIdentifier("recurring-amount")
                }
                LedgerRecurringField(title: String(localized: "币种")) {
                    TextField("CNY", text: $currency)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .focused($editing)
                        .accessibilityIdentifier("recurring-currency")
                }
                accountRow(kind.fromTitle, selection: $from, allows: kind.allowsFrom, identifier: "recurring-from")
                accountRow(kind.toTitle, selection: $to, allows: kind.allowsTo, identifier: "recurring-to")
                LedgerRecurringField(title: String(localized: "交易对方")) {
                    TextField("可不填", text: $payee)
                        .multilineTextAlignment(.trailing)
                        .focused($editing)
                        .accessibilityIdentifier("recurring-payee")
                }
            }
        }
    }

    private var scheduleCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerCardLabel(text: String(localized: "周期"))
            LedgerCard {
                LedgerCardSegments(options: LedgerRecurringUnit.allCases, selection: $unit, title: \.title,
                                   identifier: { "recurring-unit-\($0.rawValue)" })
                    .padding(12)
                LedgerRecurringField(title: LedgerRecurringText.frequency(unit, interval: interval)) {
                    Stepper("间隔", value: $interval, in: 1...999).labelsHidden()
                        .accessibilityIdentifier("recurring-interval")
                }
                LedgerRecurringField(title: rule == nil ? String(localized: "首次日期") : String(localized: "下次日期")) {
                    DatePicker("日期", selection: $date, displayedComponents: .date).labelsHidden().recurringControlSize()
                        .accessibilityIdentifier("recurring-date")
                }
                LedgerRecurringField(title: String(localized: "设置结束日期")) {
                    Toggle("设置结束日期", isOn: $ends).labelsHidden().accessibilityIdentifier("recurring-ends")
                }
                if ends {
                    LedgerRecurringField(title: String(localized: "结束日期")) {
                        DatePicker("结束日期", selection: $until, displayedComponents: .date).labelsHidden().recurringControlSize()
                            .accessibilityIdentifier("recurring-until")
                    }
                }
                if rule != nil {
                    LedgerRecurringField(title: String(localized: "暂停")) {
                        Toggle("暂停", isOn: $paused).labelsHidden().accessibilityIdentifier("recurring-paused")
                    }
                }
            }
            Text(scheduleNote).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .padding(.horizontal, 16).padding(.top, 8)
                .accessibilityIdentifier("recurring-schedule-note")
        }
    }

    private var scheduleNote: String {
        let due = LedgerRecurringSchedule.due(draft, today: LedgerDateRange.today(now: session.now)).count
        return due > 0 ? String(localized: "保存后有 \(due) 期待记账。到期后由你确认入账，不会自动写入。")
            : String(localized: "到期后由你确认入账，不会自动写入。")
    }

    private func accountRow(_ title: String, selection: Binding<String>, allows: @escaping (String) -> Bool,
                            identifier: String) -> some View {
        let accounts = session.ledger?.accounts ?? []
        return NavigationLink {
            LedgerAccountPicker(title: title, accounts: accounts.filter { $0.active && allows($0.account) }
                .sorted { $0.displayLabel.localizedStandardCompare($1.displayLabel) == .orderedAscending }
                .map { LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active) },
                selection: selection)
        } label: {
            LedgerRecurringField(title: title) {
                Text(accounts.first { $0.account == selection.wrappedValue }?.displayLabel
                     ?? (selection.wrappedValue.isEmpty ? String(localized: "请选择") : selection.wrappedValue))
                    .foregroundStyle(selection.wrappedValue.isEmpty ? BalancedPalette.meta : BalancedPalette.ink)
                    .lineLimit(1)
                LedgerCardChevron()
            }
        }
        .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
        .navigationLinkIndicatorVisibility(.hidden)
        .accessibilityIdentifier(identifier)
    }

    /// The rule the form describes. An unchanged schedule keeps its anchor
    /// (the 31st stays the 31st after a short month); a changed one starts
    /// again from the chosen day.
    private var draft: LedgerRecurringRule {
        let day = LedgerDateRange.format(date)
        let sameSchedule = rule.map { $0.next == day && $0.unit == unit && $0.interval == interval } ?? false
        return LedgerRecurringRule(id: rule?.id ?? "", name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            start: sameSchedule ? rule?.start ?? day : day, unit: unit, interval: interval, next: day,
            until: ends ? LedgerDateRange.format(until) : nil, paused: paused,
            amount: LedgerRecurringText.amount(amount) ?? "",
            currency: currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            fromAccount: from, toAccount: to, payee: payee.trimmingCharacters(in: .whitespacesAndNewlines),
            unknownLines: rule?.unknownLines ?? [])
    }

    private func save() async {
        guard !busy else { return }
        editing = false
        var saved = draft
        if saved.id.isEmpty { saved.id = LedgerRecurringRule.newID() }
        let original = rule, result = saved
        await write {
            try result.validate()
            // The rule moved on or went away while the form was open.
            if let original, !$0.rules.contains(original) { throw BookkeepingError.expiredPreview }
            $0.save(result)
        }
    }

    private func delete() async {
        guard let id = rule?.id else { return }
        await write { $0.remove(id: id) }
    }

    private func write(_ change: @escaping @Sendable (inout LedgerRecurringFile) throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await session.editRecurring(change)
            LedgerFeedback.selection()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// A form row: its name, and the control at the end.
private struct LedgerRecurringField<Control: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    @ViewBuilder var control: Control

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Text(title).fontWeight(.medium).foregroundStyle(BalancedPalette.ink).layoutPriority(1)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                control
            }
        }
        .balancedFont(size: LedgerType.body)
        .padding(.horizontal, LedgerSpace.card)
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .overlay(alignment: .top) {
            BalancedPalette.rule.frame(height: 0.5).padding(.horizontal, LedgerSpace.card).offset(y: -0.5)
        }
        .contentShape(Rectangle())
    }
}

private extension View {
    /// The system's date button does not wrap: at the largest text sizes it is
    /// wider than the screen and pushes the whole form past both edges.
    func recurringControlSize() -> some View { dynamicTypeSize(...DynamicTypeSize.accessibility1) }
}

private enum LedgerRecurringText {
    /// "1月5日", with the year when it is not this one.
    static func day(_ text: String) -> String {
        guard let date = LedgerDateRange.parse(text) else { return text }
        return Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
            ? LedgerDateLabel.monthDay(date) : LedgerDateLabel.yearMonthDay(date)
    }

    static func frequency(_ rule: LedgerRecurringRule) -> String { frequency(rule.unit, interval: rule.interval) }

    static func frequency(_ unit: LedgerRecurringUnit, interval: Int) -> String {
        guard interval > 1 else { return unit.title }
        switch unit {
        case .day: return String(localized: "每 \(interval) 天")
        case .week: return String(localized: "每 \(interval) 周")
        case .month: return String(localized: "每 \(interval) 个月")
        case .year: return String(localized: "每 \(interval) 年")
        }
    }

    /// A typed amount as Beancount reads it; nil unless it is above zero. A
    /// decimal pad types a comma in some regions.
    static func amount(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.contains("."), value.filter({ $0 == "," }).count == 1,
           Locale.current.decimalSeparator == "," { value = value.replacingOccurrences(of: ",", with: ".") }
        value = value.replacingOccurrences(of: ",", with: "")
        guard let number = ExactBookkeepingAmount.parse(value), number > 0 else { return nil }
        return value
    }
}

private extension LedgerRecurringUnit {
    var title: String {
        switch self {
        case .day: String(localized: "每天")
        case .week: String(localized: "每周")
        case .month: String(localized: "每月")
        case .year: String(localized: "每年")
        }
    }
}

private extension LedgerRecurringKind {
    var title: String {
        switch self {
        case .expense: String(localized: "支出")
        case .income: String(localized: "收入")
        case .transfer: String(localized: "转账")
        }
    }

    var systemImage: String {
        switch self {
        case .expense: "arrow.up.right"
        case .income: "arrow.down.left"
        case .transfer: "arrow.left.arrow.right"
        }
    }

    var fromTitle: String {
        switch self {
        case .expense: String(localized: "付款账户")
        case .income: String(localized: "收入分类")
        case .transfer: String(localized: "转出账户")
        }
    }

    var toTitle: String {
        switch self {
        case .expense: String(localized: "支出分类")
        case .income: String(localized: "收款账户")
        case .transfer: String(localized: "转入账户")
        }
    }
}
