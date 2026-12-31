#if os(iOS)
import Foundation
import UIKit
@preconcurrency import UserNotifications

/// What a contributing feature builds its reminders from.
struct LedgerReminderContext {
    let now: Date
    let calendar: Calendar
    let settings: LedgerReminderSettings
    let session: LedgerSession
}

/// Schedules the local reminders: 记账提醒, 导入账单提醒 and what other
/// features contribute (周期记账). Only for a local ledger, only with local
/// notifications, nothing over the network.
///
/// `reschedule()` rebuilds the whole pending set from the settings
/// (`LedgerReminderPlanner`); it is idempotent and runs when the settings
/// change, when the app comes to the front, and when the presented ledger
/// revision moves (a write, an import, a sync). Taps arrive through
/// `LedgerNotificationDelegate` and open `ledger://` links.
@MainActor
final class LedgerLocalReminders: ObservableObject {
    static let shared = LedgerLocalReminders()

    typealias Provider = @MainActor (LedgerReminderContext) async -> LedgerReminderContribution

    enum Permission: Equatable, Sendable {
        case notDetermined
        case allowed
        case denied
    }

    @Published private(set) var settings: LedgerReminderSettings
    @Published private(set) var permission: Permission = .notDetermined

    /// Opens a `ledger://` link; set by the app once its session exists. A
    /// tap that cold-starts the app waits here until then.
    var open: ((URL) -> Void)? {
        didSet {
            guard let url = pendingURL, let open else { return }
            pendingURL = nil
            open(url)
        }
    }

    private var pendingURL: URL?
    private var providers: [String: Provider] = [:]
    private weak var session: LedgerSession?
    private var running: Task<Void, Never>?
    private var rerun = false
    private let defaults: UserDefaults
    private static let lastRecordedDayKey = "ledger.reminders.last-recorded-day"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = LedgerReminderSettings.load(from: defaults)
    }

    // MARK: Integration points

    func attach(_ session: LedgerSession) {
        self.session = session
        reschedule()
    }

    /// Adds a feature's reminders to every reschedule. Registering the same
    /// source again replaces its provider.
    func register(source: String, provider: @escaping Provider) {
        providers[source] = provider
        reschedule()
    }

    var categories: Set<UNNotificationCategory> {
        typealias N = LedgerReminderNotification
        let record = UNNotificationAction(identifier: N.recordAction, title: String(localized: "记一笔"), options: [.foreground])
        let agent = UNNotificationAction(identifier: N.agentAction, title: String(localized: "问 Pilot"), options: [.foreground])
        let imports = UNNotificationAction(identifier: N.importAction, title: String(localized: "导入账单"), options: [.foreground])
        return [
            UNNotificationCategory(identifier: N.bookkeepingCategory, actions: [record, agent], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: N.importCategory, actions: [imports], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: N.plainCategory, actions: [], intentIdentifiers: [], options: []),
        ]
    }

    /// A tap on a reminder or one of its buttons.
    func route(_ url: URL) {
        if let open { open(url) } else { pendingURL = url }
    }

    // MARK: Settings

    /// Changes the settings. Turning a reminder on asks for notification
    /// permission the first time.
    func update(_ change: (inout LedgerReminderSettings) -> Void) {
        let before = settings
        var next = settings
        change(&next)
        guard next != before else { return }
        settings = next
        next.save(to: defaults)
        let switchedOn = (next.bookkeeping.isEnabled && !before.bookkeeping.isEnabled)
            || (next.imports.isEnabled && !before.imports.isEnabled)
            || (next.recurring.isEnabled && !before.recurring.isEnabled)
            || (next.budget.isEnabled && !before.budget.isEnabled)
            || (next.cashFlow.isEnabled && !before.cashFlow.isEnabled)
        Task {
            if switchedOn { await requestPermissionIfNeeded() }
            reschedule()
        }
    }

    func refreshPermission() async {
        let status = await withCheckedContinuation { (continuation: CheckedContinuation<UNAuthorizationStatus, Never>) in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
        let next: Permission
        switch status {
        case .notDetermined: next = .notDetermined
        case .denied: next = .denied
        default: next = .allowed
        }
        if permission != next { permission = next }
    }

    private func requestPermissionIfNeeded() async {
        await refreshPermission()
        guard permission == .notDetermined else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                continuation.resume()
            }
        }
        await refreshPermission()
    }

    // MARK: Scheduling

    /// Rebuilds the pending reminders. Calls while one runs coalesce into one
    /// more run after it.
    func reschedule() {
        guard running == nil else {
            rerun = true
            return
        }
        running = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.rerun = false
                await self.apply()
            } while self.rerun
            self.running = nil
        }
    }

    private func apply() async {
        // Before the session knows its ledger, leave what is pending alone.
        guard let session, let location = session.location else { return }
        await refreshPermission()
        let ours = await pendingIdentifiers()
        guard case .local = location, permission == .allowed else {
            remove(ours)
            return
        }
        let now = Date()
        let calendar = Calendar.current
        let current = settings
        var recordedToday = false
        if current.bookkeeping.isEnabled, current.bookkeeping.skipsRecordedDays {
            let today = LedgerDateRange.today(now: now)
            // A locked ledger cannot be read: fall back to the last day a read
            // found recorded, so a reschedule before unlocking does not bring
            // back a reminder that was already skipped.
            if let found = await session.localHasTransactions(on: today) {
                recordedToday = found
                if found { defaults.set(today, forKey: Self.lastRecordedDayKey) }
            } else {
                recordedToday = defaults.string(forKey: Self.lastRecordedDayKey) == today
            }
        }
        let context = LedgerReminderContext(now: now, calendar: calendar, settings: current, session: session)
        var contributions: [LedgerReminderContribution] = []
        for source in providers.keys.sorted() {
            guard let provider = providers[source] else { continue }
            contributions.append(await provider(context))
        }
        // The ledger may have changed under the reads above.
        guard self.session === session, session.location == location else { return }
        let plan = LedgerReminderPlanner.plan(settings: current, now: now, calendar: calendar,
            recordedToday: recordedToday, contributions: contributions)
        submit(plan, replacing: ours, calendar: calendar)
        if recordedToday { clearDeliveredBookkeeping() }
        if current.budget.isEnabled { await alertBudgets(session, now: now) }
    }

    /// 超支提醒: the ledger has moved or the app came to the front, so see
    /// whether a budget went over since the last look, and say so right away.
    private func alertBudgets(_ session: LedgerSession, now: Date) async {
        guard case let .local(id) = session.location, !session.isDemoMode,
              // A locked ledger cannot be read; unlocking it comes back here.
              let overview = try? await session.budget(),
              session.location == .local(id) else { return }
        let key = Self.budgetStateKey + id.uuidString
        let kept = defaults.data(forKey: key)
        let last = kept.flatMap { try? JSONDecoder().decode(LedgerBudgetAlerts.State.self, from: $0) }
        let (state, fresh) = LedgerBudgetAlerts.look(at: overview, last: last)
        if state != last { defaults.set(try? JSONEncoder().encode(state), forKey: key) }
        // What an earlier version kept cannot be read, and is no first look.
        guard fresh > 0, kept == nil || last != nil else { return }
        add(LedgerBudgetAlerts.occurrence(count: fresh, now: now), trigger: nil)
    }

    private static let budgetStateKey = "ledger.reminders.budget-state."

    private func pendingIdentifiers() async -> [String] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[String], Never>) in
            UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
                continuation.resume(returning: requests.map(\.identifier)
                    .filter { $0.hasPrefix(LedgerReminderNotification.identifierPrefix) })
            }
        }
    }

    private func remove(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private func submit(_ plan: [LedgerReminderOccurrence], replacing pending: [String], calendar: Calendar) {
        let planned = Set(plan.map(\.id))
        remove(pending.filter { !planned.contains($0) })
        for occurrence in plan {
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: occurrence.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            // The same identifier replaces the pending request, so a reschedule
            // also refreshes wording that changed.
            add(occurrence, trigger: trigger)
        }
    }

    /// Without a trigger the notification is delivered at once.
    private func add(_ occurrence: LedgerReminderOccurrence, trigger: UNNotificationTrigger?) {
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: occurrence.id, content: Self.content(occurrence), trigger: trigger),
            withCompletionHandler: nil)
    }

    private static func content(_ occurrence: LedgerReminderOccurrence) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = occurrence.title
        content.body = occurrence.body
        content.sound = .default
        content.threadIdentifier = LedgerReminderNotification.thread
        content.categoryIdentifier = occurrence.categoryIdentifier
        content.userInfo = [LedgerReminderNotification.urlKey: occurrence.url.absoluteString]
        return content
    }

    /// Once today has a transaction, a 记账提醒 still in the list is old news.
    private func clearDeliveredBookkeeping() {
        let prefix = LedgerReminderNotification.identifierPrefix + LedgerReminderKind.bookkeeping.rawValue + "."
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) }
            guard !ids.isEmpty else { return }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        }
    }
}

/// Connects 周期记账 to the scheduler: reads the ledger's rules on every
/// reschedule, so a rule added, recorded or synced in moves its reminder.
@MainActor
enum LedgerRecurringReminderProvider {
    /// Registers the provider once, at launch.
    static func install() {
        LedgerLocalReminders.shared.register(source: LedgerRecurringReminders.source) { context in
            let settings = context.settings.recurring
            guard settings.isEnabled, case let .local(id) = context.session.location else { return .init() }
            let key = daysKey + id.uuidString
            // A locked ledger cannot be read: keep to the days last read, so
            // opening the app without unlocking does not drop the reminders.
            let days: [String: Int]
            if let snapshot = try? await context.session.recurringRules() {
                days = LedgerRecurringReminders.dueDays(snapshot.rules, today: LedgerDateRange.today(now: context.now))
                UserDefaults.standard.set(days, forKey: key)
            } else {
                days = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
            }
            return LedgerRecurringReminders.contribution(days: days, time: settings.time,
                now: context.now, calendar: context.calendar)
        }
    }

    private static let daysKey = "ledger.reminders.recurring-days."
}

/// Connects 现金流 to the scheduler: looks a month ahead on every reschedule,
/// so an entry, a sync or a new line moves the notification or takes it away.
@MainActor
enum LedgerCashFlowReminderProvider {
    /// Registers the provider once, at launch.
    static func install() {
        LedgerLocalReminders.shared.register(source: LedgerCashFlowReminders.source) { context in
            guard context.settings.cashFlow.isEnabled, !context.session.isDemoMode,
                  case let .local(id) = context.session.location else { return .init() }
            let key = stateKey + id.uuidString
            var state = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(LedgerCashFlowReminders.State.self, from: $0) }
            // A locked ledger cannot be read: keep to what the last look found.
            if let report = try? await context.session.cashFlow() {
                let forecast = LedgerCashFlowForecast(report, settings: context.session.cashFlowSettings, span: LedgerCashFlowReminders.span)
                state = LedgerCashFlowReminders.next(dip: forecast.line == nil ? nil : forecast.dip?.date, last: state,
                                                     now: context.now, calendar: context.calendar)
                UserDefaults.standard.set(state.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
            }
            return LedgerCashFlowReminders.contribution(state, now: context.now)
        }
    }

    private static let stateKey = "ledger.reminders.cash-flow-state."
}

/// The app's one notification center delegate. Pilot notifications are
/// recognized by their thread and open the Agent screen as before; reminders
/// by their category, and open the link of the button or notification tapped.
@MainActor
final class LedgerNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LedgerNotificationDelegate()

    /// At launch, before it ends, so a tap that started the app is delivered.
    static func install() {
        let center = UNUserNotificationCenter.current()
        center.delegate = shared
        center.setNotificationCategories(LedgerLocalReminders.shared.categories)
    }

    // The completion-handler forms on purpose, not the `async` ones: the
    // bridged `async` method finishes off the main thread here (it is
    // nonisolated), and UIKit's handler for a tap throws "Call must be made on
    // main thread" when it is called there. That crashed a tap on a Pilot
    // notification in 1.4.28.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        // Read what the tap needs here, so only plain values cross to the main thread.
        let content = response.notification.request.content
        let isAgent = content.threadIdentifier == LedgerAgentNotifications.thread
        let conversation = isAgent ? LedgerAgentNotifications.conversation(in: content.userInfo) : nil
        let reminderURL = LedgerReminderNotification.isReminder(categoryIdentifier: content.categoryIdentifier)
            ? LedgerReminderNotification.url(forAction: response.actionIdentifier, userInfo: content.userInfo)
            : nil
        Self.onMain({
            if isAgent {
                LedgerCrashLog.shared.record("收到 Pilot 通知")
                LedgerAgentNotifications.shared.route(conversation: conversation)
            } else if let reminderURL {
                LedgerLocalReminders.shared.route(reminderURL)
            }
        }, then: completionHandler)
    }

    /// In the app, the banner still shows: away from the Agent screen for the
    /// assistant, and anywhere for a reminder.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler:
                                                @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    /// Runs `work`, then `completion`, both on the main thread: at once when
    /// called there (UIKit delivers taps on it, also during a cold launch), and
    /// otherwise on the main queue, never on the calling thread.
    nonisolated static func onMain(_ work: @escaping @MainActor @Sendable () -> Void,
                                   then completion: @escaping () -> Void) {
        nonisolated(unsafe) let completion = completion
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
            completion()
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { work() }
                completion()
            }
        }
    }
}
#endif
