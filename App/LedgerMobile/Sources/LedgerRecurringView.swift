import SwiftUI
import UIKit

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
    @ObservedObject private var reminders = LedgerLocalReminders.shared
    @Environment(\.openURL) private var openURL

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
        LedgerUICardFormPage(identifier: "recurring-list", margin: 20, parts: snapshot.map(parts) ?? [], host: { id in
            AnyView(hosted(id))
        })
        .ledgerToast($errorMessage)
        .task { await reminders.refreshPermission() }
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

    /// The views the page still takes from SwiftUI.
    @ViewBuilder private func hosted(_ id: String) -> some View {
        if id == "empty" {
            BalancedEmptyState(glyph: "repeat", title: String(localized: "还没有周期账单"),
                detail: String(localized: "房租、订阅、工资这类定期收支，设好一次，到期后确认就能入账。"))
        } else if let count = snapshot?.unreadableCount {
            StatusBanner(message: String(localized: "有 \(count) 条周期账单的写法无法识别，请在账本文件 recurring.bean 里检查。"),
                         style: .pending).padding(.top, 6)
        }
    }

    private func parts(_ snapshot: LedgerRecurringSnapshot) -> [LedgerUICardPart] {
        let rules = LedgerRecurringSchedule.sorted(snapshot.rules)
        var parts: [LedgerUICardPart] = []
        if snapshot.unreadableCount > 0 { parts.append(.hosted(id: "unreadable", key: "\(snapshot.unreadableCount)")) }
        guard !rules.isEmpty else {
            parts.append(.hosted(id: "empty"))
            if writable {
                parts.append(.capsule(id: "recurring-empty-add", title: String(localized: "新建周期账单"), tap: LedgerUIFormAction {
                    editor = EditorTarget(rule: nil)
                }))
            }
            return parts
        }
        parts += dueParts(rules, records: LedgerRecurringSchedule.dueRecords(rules, today: today))
        parts.append(.label(String(localized: "全部周期账单"), trailing: "\(rules.count)"))
        parts.append(.card(id: "rules", rules.map(row)))
        return parts + reminderParts
    }

    private func dueParts(_ rules: [LedgerRecurringRule], records: [LedgerRecurringRecord]) -> [LedgerUICardPart] {
        guard !records.isEmpty else { return [] }
        let rows: [LedgerUICardItem] = rules.compactMap { rule in
            let periods = LedgerRecurringSchedule.due(rule, today: today)
            guard let period = periods.first else { return nil }
            return entry(rule, id: "recurring-due-\(rule.name)", detail: Self.dueDetail(period, more: periods.count - 1)) {
                recording = RecordTarget(rule: rule, period: period)
            }
        }
        var parts: [LedgerUICardPart] = [
            .label(String(localized: "待记账"), trailing: String(localized: "\(records.count) 笔"), identifier: "recurring-due-label"),
            .card(id: "due", rows),
        ]
        if records.count > 1, writable {
            parts.append(.primary(id: "recurring-record-all", title: String(localized: "全部记账（\(records.count) 笔）"), busy: preparing,
                                  tap: LedgerUIFormAction { Task { await prepare(records) } }))
        }
        return parts
    }

    /// 到期提醒, on the page it is about; the setting is kept with 设置 › 提醒.
    private var reminderParts: [LedgerUICardPart] {
        let settings = reminders.settings.recurring
        var items: [LedgerUICardItem] = [.field(LedgerUICardField(
            id: "recurring-reminder-toggle", title: String(localized: "到期提醒"), control: .toggle(settings.isEnabled), bare: true,
            set: LedgerUIFormAction { value in reminders.update { $0.recurring.isEnabled = value } }))]
        if settings.isEnabled {
            let time = Calendar.current.date(bySettingHour: settings.time.hour, minute: settings.time.minute, second: 0, of: Date()) ?? Date()
            items.append(.field(LedgerUICardField(
                id: "recurring-reminder-time", title: String(localized: "时间"), control: .time(time), bare: true,
                pick: LedgerUIFormAction { date in
                    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                    reminders.update { $0.recurring.time = LedgerReminderTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0) }
                })))
            if reminders.permission == .denied {
                items.append(.link(id: "recurring-reminder-denied", title: String(localized: "通知已关闭，去系统设置打开"), token: .expense,
                                   tap: LedgerUIFormAction {
                                       if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                                   }))
            }
        }
        return [.label(String(localized: "提醒")), .card(id: "reminder", items, inset: 4, spacing: 8)]
    }

    private static func dueDetail(_ period: String, more: Int) -> String {
        let day = LedgerRecurringText.day(period)
        return more > 0 ? String(localized: "\(day) 到期 · 另有 \(more) 期") : String(localized: "\(day) 到期")
    }

    private func row(_ rule: LedgerRecurringRule) -> LedgerUICardItem {
        let finished = LedgerRecurringSchedule.isFinished(rule)
        let state = finished ? String(localized: "已结束") : rule.paused ? String(localized: "已暂停")
            : String(localized: "下次 \(LedgerRecurringText.day(rule.next))")
        return entry(rule, id: "recurring-rule-\(rule.name)", detail: LedgerRecurringText.frequency(rule) + " · " + state,
                     dimmed: finished || rule.paused) { editor = EditorTarget(rule: rule) }
    }

    private func entry(_ rule: LedgerRecurringRule, id: String, detail: String, dimmed: Bool = false,
                       _ open: @escaping () -> Void) -> LedgerUICardItem {
        let amount = "\(rule.amount) \(rule.currency)"
        return .entry(LedgerUICardEntry(
            id: id, symbol: rule.kind.systemImage, title: rule.name, detail: detail, dimmed: dimmed,
            value: session.amountsVisible ? amount : "••••••", spokenValue: session.amountsVisible ? amount : String(localized: "金额已隐藏"),
            token: rule.kind == .income ? .income : .ink, enabled: writable, tap: LedgerUIFormAction(open)))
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

    init(rule: LedgerRecurringRule, period: String) {
        self.rule = rule
        self.period = period
        _amount = State(initialValue: rule.amount)
        _date = State(initialValue: LedgerDateRange.parse(period) ?? Date())
    }

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(parts: parts)
            .ledgerToast($errorMessage)
            .navigationTitle(rule.name)
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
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

    private var parts: [LedgerUICardPart] {
        [
            .label(String(localized: "\(LedgerRecurringText.day(period)) 这一期")),
            .card(id: "record", [
                .field(LedgerUICardField(id: "recurring-record-amount", title: String(localized: "金额"),
                                         control: .text(amount, placeholder: "0.00", kind: .amount, suffix: rule.currency),
                                         write: LedgerUIFormAction { amount = $0 })),
                .field(LedgerUICardField(id: "recurring-record-date", title: String(localized: "入账日期"), control: .date(date),
                                         pick: LedgerUIFormAction { date = $0 })),
                .entry(LedgerUICardEntry(id: "recurring-record-accounts",
                                         title: accountName(rule.fromAccount) + " → " + accountName(rule.toAccount))),
            ]),
            .primary(id: "recurring-record-preview", title: String(localized: "预览并记账"), busy: busy, gap: 20,
                     tap: LedgerUIFormAction { Task { await prepare() } }),
            .plain(id: "recurring-record-skip", title: String(localized: "跳过这一期"), enabled: !busy, tap: LedgerUIFormAction { skipping = true }),
        ]
    }

    private func accountName(_ account: String) -> String {
        session.ledger?.accounts.first { $0.account == account }?.displayLabel ?? account
    }

    private func prepare() async {
        guard !busy, let repository = session.localRepository else { return }
        LedgerUI.endEditing()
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
    @State private var picking: Side?

    init(rule: LedgerRecurringRule?, session: LedgerSession) {
        self.rule = rule
        let accounts = session.ledger?.accounts ?? []
        let funding = accounts.filter { $0.active && $0.account.hasPrefix("Assets:") }.map(\.account)
        let next = rule.flatMap { LedgerDateRange.parse($0.next) } ?? session.now
        _kind = State(initialValue: rule?.kind ?? .expense)
        _name = State(initialValue: rule?.name ?? "")
        _payee = State(initialValue: rule?.payee ?? "")
        _amount = State(initialValue: rule?.amount ?? "")
        _currency = State(initialValue: rule?.currency ?? ManualEntryDefaults.currency(
            valuation: session.ledger?.valuationCurrency, commodities: session.ledger?.commodities ?? []))
        _from = State(initialValue: rule?.fromAccount ?? ManualEntryDefaults.funding(funding))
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
            LedgerUICardFormPage(top: 6, parts: parts)
            .ledgerToast($errorMessage)
            .navigationDestination(item: $picking) { side in accountPicker(side) }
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

    private enum Side: Hashable { case from, to }

    private var parts: [LedgerUICardPart] {
        var parts: [LedgerUICardPart] = [
            .card(id: "kind", [choice("recurring-kind", LedgerRecurringKind.allCases, $kind, title: \.title)]),
            .label(String(localized: "账单")),
            .card(id: "entry", entryItems),
            .label(String(localized: "周期")),
            .card(id: "schedule", scheduleItems),
            .note(id: "recurring-schedule-note", scheduleNote),
        ]
        if rule != nil {
            parts.append(.plain(id: "recurring-delete", title: String(localized: "删除周期账单"), token: .expense, enabled: !busy, gap: 20,
                                tap: LedgerUIFormAction { deleting = true }))
        }
        return parts
    }

    private func choice<Value: RawRepresentable & Equatable>(_ id: String, _ values: [Value], _ selection: Binding<Value>,
                                                             title: (Value) -> String) -> LedgerUICardItem where Value.RawValue == String {
        .choice(LedgerUICardChoice(id: id, titles: values.map(title), identifiers: values.map { "\(id)-\($0.rawValue)" },
                                   chosen: values.firstIndex(of: selection.wrappedValue) ?? 0,
                                   choose: LedgerUIFormAction { selection.wrappedValue = values[$0] }))
    }

    private func text(_ id: String, _ title: String, _ placeholder: String, _ text: Binding<String>,
                      _ kind: LedgerUIFormField.Kind = .words) -> LedgerUICardItem {
        .field(LedgerUICardField(id: id, title: title, control: .text(text.wrappedValue, placeholder: placeholder, kind: kind),
                                 write: LedgerUIFormAction { text.wrappedValue = $0 }))
    }

    private func day(_ id: String, _ title: String, _ date: Binding<Date>) -> LedgerUICardItem {
        .field(LedgerUICardField(id: id, title: title, control: .date(date.wrappedValue), pick: LedgerUIFormAction { date.wrappedValue = $0 }))
    }

    private func toggle(_ id: String, _ title: String, _ on: Binding<Bool>) -> LedgerUICardItem {
        .field(LedgerUICardField(id: id, title: title, control: .toggle(on.wrappedValue), set: LedgerUIFormAction { on.wrappedValue = $0 }))
    }

    private var entryItems: [LedgerUICardItem] {
        [
            text("recurring-name", String(localized: "名称"), String(localized: "例如：房租"), $name),
            text("recurring-amount", String(localized: "金额"), "0.00", $amount, .amount),
            text("recurring-currency", String(localized: "币种"), "CNY", $currency, .capitals),
            account("recurring-from", kind.fromTitle, from, .from),
            account("recurring-to", kind.toTitle, to, .to),
            text("recurring-payee", String(localized: "交易对方"), String(localized: "可不填"), $payee),
        ]
    }

    private var scheduleItems: [LedgerUICardItem] {
        var items: [LedgerUICardItem] = [
            choice("recurring-unit", LedgerRecurringUnit.allCases, $unit, title: \.title),
            .field(LedgerUICardField(id: "recurring-interval", title: LedgerRecurringText.frequency(unit, interval: interval),
                                     control: .stepper(interval, 1...999), step: LedgerUIFormAction { interval = $0 })),
            day("recurring-date", rule == nil ? String(localized: "首次日期") : String(localized: "下次日期"), $date),
            toggle("recurring-ends", String(localized: "设置结束日期"), $ends),
        ]
        if ends { items.append(day("recurring-until", String(localized: "结束日期"), $until)) }
        if rule != nil { items.append(toggle("recurring-paused", String(localized: "暂停"), $paused)) }
        return items
    }

    private var scheduleNote: String {
        let due = LedgerRecurringSchedule.due(draft, today: LedgerDateRange.today(now: session.now)).count
        return due > 0 ? String(localized: "保存后有 \(due) 期待记账。到期后由你确认入账，不会自动写入。")
            : String(localized: "到期后由你确认入账，不会自动写入。")
    }

    private func account(_ id: String, _ title: String, _ account: String, _ side: Side) -> LedgerUICardItem {
        let label = session.ledger?.accounts.first { $0.account == account }?.displayLabel
            ?? (account.isEmpty ? String(localized: "请选择") : account)
        return .field(LedgerUICardField(id: id, title: title, control: .open(label, chosen: !account.isEmpty),
                                        tap: LedgerUIFormAction { picking = side }))
    }

    private func accountPicker(_ side: Side) -> some View {
        let allows = side == .from ? kind.allowsFrom : kind.allowsTo
        return LedgerAccountPicker(title: side == .from ? kind.fromTitle : kind.toTitle,
            accounts: (session.ledger?.accounts ?? []).filter { $0.active && allows($0.account) }
                .sorted { $0.displayLabel.localizedStandardCompare($1.displayLabel) == .orderedAscending }
                .map { LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active) },
            selection: side == .from ? $from : $to)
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
        LedgerUI.endEditing()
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

extension View {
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
