import SwiftUI
import UIKit

/// 设置 › 提醒: 记账提醒 and 导入账单提醒, for a local ledger.
struct LedgerRemindersSettingsView: View {
    @ObservedObject private var reminders = LedgerLocalReminders.shared
    @Environment(\.openURL) private var openURL

    private var settings: LedgerReminderSettings { reminders.settings }

    var body: some View {
        LedgerUIFormPage(style: .plain, sections: sections)
        .terminalNativeChrome()
        .navigationTitle("提醒")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reminders.refreshPermission() }
    }

    private var sections: [LedgerUIFormSection] {
        var sections: [LedgerUIFormSection] = []
        if reminders.permission == .denied {
            sections.append(LedgerUIFormSection(id: "denied", items: [.row(LedgerUIFormRow(
                id: "reminders-open-system-settings", title: String(localized: "通知已关闭"),
                detail: String(localized: "去系统设置打开，提醒才会出现。"), end: .symbol("arrow.up.forward.app", .edge), token: .expense,
                tap: LedgerUIFormAction {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }))]))
        }
        return sections + [bookkeepingSection, importSection]
    }

    private func toggle(_ id: String, _ title: String, detail: String? = nil,
                        _ keyPath: WritableKeyPath<LedgerReminderSettings, Bool>) -> LedgerUIFormItem {
        .row(LedgerUIFormRow(id: id, title: title, detail: detail, end: .systemToggle(settings[keyPath: keyPath]),
                             set: LedgerUIFormAction { value in reminders.update { $0[keyPath: keyPath] = value } }))
    }

    private func time(_ id: String, _ keyPath: WritableKeyPath<LedgerReminderSettings, LedgerReminderTime>) -> LedgerUIFormItem {
        let time = settings[keyPath: keyPath]
        let date = Calendar.current.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: Date()) ?? Date()
        return .row(LedgerUIFormRow(id: id, title: String(localized: "时间"), end: .time(date), pick: LedgerUIFormAction { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            reminders.update { $0[keyPath: keyPath] = LedgerReminderTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0) }
        }))
    }

    private func picker(_ id: String, _ title: String, _ choices: [String], chosen: Int, _ choose: @escaping (Int) -> Void) -> LedgerUIFormItem {
        .row(LedgerUIFormRow(id: id, title: title, end: .picker(choices, chosen: chosen), choose: LedgerUIFormAction(choose)))
    }

    // MARK: 记账提醒

    private var bookkeepingSection: LedgerUIFormSection {
        var items = [toggle("reminders-bookkeeping-toggle", String(localized: "记账提醒"), \.bookkeeping.isEnabled)]
        if settings.bookkeeping.isEnabled {
            items.append(time("reminders-bookkeeping-time", \.bookkeeping.time))
            let choices: [RepeatChoice] = [.daily, .weekdays, .custom]
            items.append(picker("reminders-bookkeeping-repeat", String(localized: "重复"),
                                [String(localized: "每天"), String(localized: "工作日"), String(localized: "自定义")],
                                chosen: choices.firstIndex(of: repeatChoice.wrappedValue) ?? 0) { repeatChoice.wrappedValue = choices[$0] })
            if case let .custom(days) = settings.bookkeeping.repeats { items.append(weekdayChips(selected: days)) }
            items.append(toggle("reminders-bookkeeping-skip", String(localized: "智能跳过"),
                                detail: String(localized: "今天已经有记录（记的或导入的）就不再提醒"), \.bookkeeping.skipsRecordedDays))
        }
        return LedgerUIFormSection(
            id: "bookkeeping", header: String(localized: "记账"),
            footer: settings.bookkeeping.isEnabled && settings.bookkeeping.repeats.days.isEmpty
                ? String(localized: "至少选一天，提醒才会出现。")
                : String(localized: "到点提醒「今天的账记了吗？」，可以直接点「记一笔」或「问 Pilot」。"),
            items: items)
    }

    private enum RepeatChoice: Hashable { case daily, weekdays, custom }

    private var repeatChoice: Binding<RepeatChoice> {
        Binding {
            switch settings.bookkeeping.repeats {
            case .daily: .daily
            case .weekdays: .weekdays
            case .custom: .custom
            }
        } set: { choice in
            reminders.update { settings in
                switch choice {
                case .daily: settings.bookkeeping.repeats = .daily
                case .weekdays: settings.bookkeeping.repeats = .weekdays
                case .custom:
                    guard case .custom = settings.bookkeeping.repeats else {
                        settings.bookkeeping.repeats = .custom(settings.bookkeeping.repeats.days)
                        return
                    }
                }
            }
        }
    }

    /// Monday first, as the week reads in Chinese.
    private static let weekdayOrder = [2, 3, 4, 5, 6, 7, 1]

    private static func weekdayName(_ weekday: Int) -> String {
        switch weekday {
        case 1: String(localized: "周日")
        case 2: String(localized: "周一")
        case 3: String(localized: "周二")
        case 4: String(localized: "周三")
        case 5: String(localized: "周四")
        case 6: String(localized: "周五")
        default: String(localized: "周六")
        }
    }

    private func weekdayChips(selected: Set<Int>) -> LedgerUIFormItem {
        .content(id: "reminders-bookkeeping-weekdays", LedgerUIFormChips(
            chips: Self.weekdayOrder.map { .init(title: Self.weekdayName($0), on: selected.contains($0)) },
            toggle: LedgerUIFormAction { index in
                let weekday = Self.weekdayOrder[index]
                reminders.update { settings in
                    var days = settings.bookkeeping.repeats.days
                    if days.contains(weekday) { days.remove(weekday) } else { days.insert(weekday) }
                    settings.bookkeeping.repeats = .custom(days)
                }
            }), ruled: true)
    }

    // MARK: 导入账单提醒

    private var importSection: LedgerUIFormSection {
        var items = [toggle("reminders-import-toggle", String(localized: "导入账单提醒"), \.imports.isEnabled)]
        if settings.imports.isEnabled {
            items.append(picker("reminders-import-cadence", String(localized: "频率"), [String(localized: "每周"), String(localized: "每月")],
                                chosen: importCadenceKind.wrappedValue ? 1 : 0) { importCadenceKind.wrappedValue = $0 == 1 })
            switch settings.imports.cadence {
            case let .weekly(weekday):
                items.append(picker("reminders-import-weekday", String(localized: "星期"), Self.weekdayOrder.map(Self.weekdayName),
                                    chosen: Self.weekdayOrder.firstIndex(of: weekday) ?? 0) { index in
                    reminders.update { $0.imports.cadence = .weekly(weekday: Self.weekdayOrder[index]) }
                })
            case let .monthly(day):
                // The 1st to the 28th, then the last day.
                let tag = Self.dayTag(day)
                items.append(picker("reminders-import-day", String(localized: "日期"),
                                    (1...28).map { String(localized: "\($0) 号") } + [String(localized: "月末")],
                                    chosen: tag == 0 ? 28 : tag - 1) { index in
                    reminders.update { $0.imports.cadence = .monthly(index == 28 ? .last : .day(index + 1)) }
                })
            }
            items.append(time("reminders-import-time", \.imports.time))
        }
        return LedgerUIFormSection(id: "import", header: String(localized: "导入账单"),
                                   footer: String(localized: "到点提醒把微信 / 支付宝账单导进来，点「导入账单」直接打开导入页。"), items: items)
    }

    private static func dayTag(_ day: LedgerReminderMonthDay) -> Int {
        switch day {
        case let .day(value): value
        case .last: 0
        }
    }

    /// false for weekly, true for monthly.
    private var importCadenceKind: Binding<Bool> {
        Binding {
            if case .monthly = settings.imports.cadence { return true }
            return false
        } set: { monthly in
            reminders.update { settings in
                switch (settings.imports.cadence, monthly) {
                case (.weekly, true): settings.imports.cadence = .monthly(.day(1))
                case (.monthly, false): settings.imports.cadence = .weekly(weekday: 1)
                default: break
                }
            }
        }
    }

}

/// Under a reminder's switch on another page while notifications are off.
struct LedgerReminderDeniedButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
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

extension LedgerReminderSettings {
    /// The 设置 row's value: the time when on, else 未开启.
    var bookkeepingSummary: String {
        bookkeeping.isEnabled ? bookkeeping.time.text : String(localized: "未开启")
    }

    var importSummary: String {
        guard imports.isEnabled else { return String(localized: "未开启") }
        switch imports.cadence {
        case .weekly: return String(localized: "每周 \(imports.time.text)")
        case .monthly: return String(localized: "每月 \(imports.time.text)")
        }
    }
}
