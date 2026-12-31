#if os(iOS)
@preconcurrency import BackgroundTasks
import Foundation
import UIKit
@preconcurrency import UserNotifications
#if !targetEnvironment(macCatalyst)
import ActivityKit
#endif

/// Keeps a Pilot turn running after the user leaves the app, and says how
/// it ended.
///
/// iOS gives an app that moves to the background about 30 seconds, and a turn
/// can take minutes. Three things hold it, strongest first:
///
/// - Silent audio (`LedgerAgentKeepAlive`, on unless the user turns it off):
///   an app that plays audio is not suspended, so the turn runs to the end
///   with the phone locked. A call can interrupt it; it comes back after.
/// - On iOS 26, a `BGContinuedProcessingTask`: the user started the turn, so
///   the system shows its progress on the Lock Screen and in the Dynamic
///   Island. The system expires a task that stops reporting progress, so a
///   heartbeat moves it along between the loop's own steps.
/// - The ordinary background grace time, with a Live Activity of our own
///   where the continued task is unavailable or was expired.
///
/// When everything holding the turn is gone, the turn is interrupted rather
/// than left to fail on a dead connection: the question returns, the draft
/// keeps what was already changed, and the Agent screen sends it again when
/// the user comes back. The heartbeat also notices when iOS froze the app
/// anyway, so a request that died with the freeze counts as an interruption
/// too.
///
/// Several conversations can answer at once. They share the audio, the
/// continued task, the grace time and the Live Activity, which are held from
/// the first turn's start to the last one's end; each turn keeps its own
/// steps and its own reason for an interruption.
///
/// A turn that ends while its conversation is not in front of the user posts
/// a local notification; tapping it opens that conversation.
@MainActor
final class LedgerAgentBackgroundRun {
    static let shared = LedgerAgentBackgroundRun()

    /// Continued tasks are registered per turn under this wildcard prefix,
    /// which Info.plist permits.
    static let taskPrefix = "com.qiaoborui.ledger.mobile.agent."
    /// A heartbeat later than this means the app was frozen in between.
    static let suspensionGap: TimeInterval = 20
    /// After a freeze, a turn that reports nothing for this long is taken to
    /// have lost its connection, and is interrupted so it can start again
    /// instead of waiting out the network timeout.
    static let signOfLifeLimit: TimeInterval = 45

    /// Set from the ledger's privacy protection: the Lock Screen and
    /// notifications then say only that the assistant is working or done.
    var concealsContent = false
    /// Set from the assistant's settings: hold turns with silent audio.
    var keepsAwake = true
    /// The latest turn of each conversation, kept after it ended for the
    /// reason it was interrupted.
    private var turns: [UUID: Turn] = [:]
    private var running: [Turn] { turns.values.filter(\.running).sorted { $0.startedAt < $1.startedAt } }
    /// How long an answer runs before notification permission is asked for.
    static let notificationAskDelay: Duration = .seconds(8)
    private var grace: UIBackgroundTaskIdentifier = .invalid
    /// When the first of the turns now running started.
    private var startedAt = Date()
    /// Steps of the turns now running.
    private var steps: Int { running.reduce(0) { $0 + $1.steps } }
    private var heartbeat: Task<Void, Never>?
    private var continued: AnyObject?
    private var continuedID: String?
    private let keepAlive = LedgerAgentKeepAlive.shared
    #if !targetEnvironment(macCatalyst)
    private var activity: ActivityHandle?
    #endif

    /// One conversation's turn, from its start to its end; the conversation
    /// reports to it.
    @MainActor
    final class Turn: LedgerAgentLifecycle {
        private unowned let run: LedgerAgentBackgroundRun
        fileprivate private(set) weak var conversation: LedgerAgentConversation?
        fileprivate private(set) var running = false
        fileprivate private(set) var startedAt = Date()
        fileprivate private(set) var question = ""
        fileprivate private(set) var steps = 0
        /// Why the turn was interrupted; nil when it was not.
        fileprivate(set) var interruptionCause: String?
        /// Whether iOS froze the app at some point during the turn.
        fileprivate(set) var turnWasSuspended = false
        /// When the heartbeat found the app had been frozen, until the turn
        /// reports a step again.
        fileprivate var thawedAt: Date?

        fileprivate init(run: LedgerAgentBackgroundRun, conversation: LedgerAgentConversation) {
            self.run = run
            self.conversation = conversation
        }

        func turnStarted(question: String, conversation: LedgerAgentConversation) {
            self.question = question
            startedAt = Date()
            steps = 0
            interruptionCause = nil
            turnWasSuspended = false
            thawedAt = nil
            let first = run.running.isEmpty
            running = true
            run.started(self, first: first)
        }

        func turnStepped(_ step: LedgerAgentStep, count: Int) {
            guard running else { return }
            steps = count
            thawedAt = nil
            run.stepped(self, step)
        }

        func turnEnded(_ ending: LedgerAgentTurnEnding) {
            guard running else { return }
            running = false
            run.ended(self, ending)
        }

        /// The system wants the background time back.
        fileprivate func expire(_ cause: String) {
            if interruptionCause == nil { interruptionCause = cause }
            if let conversation, conversation.isRunning { conversation.interrupt() }
            // Its conversation is gone, or no longer reports here.
            if running { turnEnded(.stopped) }
        }
    }

    /// What a conversation reports its turns to. The conversation holds it
    /// weakly; it lives here.
    func turn(for conversation: LedgerAgentConversation) -> Turn {
        if let turn = turns[conversation.id], turn.conversation === conversation { return turn }
        turns = turns.filter { $0.value.running || $0.value.conversation != nil }
        let turn = Turn(run: self, conversation: conversation)
        turns[conversation.id] = turn
        return turn
    }

    /// Why the conversation's last turn was interrupted, for the screen.
    func interruptionCause(of id: UUID) -> String? { turns[id]?.interruptionCause }

    private func started(_ turn: Turn, first: Bool) {
        // Asked only once an answer runs long enough that the user may leave
        // and want word when it is done; a quick answer never interrupts
        // itself with the system prompt.
        let turnStart = turn.startedAt
        Task { @MainActor [weak turn] in
            try? await Task.sleep(for: Self.notificationAskDelay)
            guard let turn, turn.running, turn.startedAt == turnStart else { return }
            LedgerAgentNotifications.shared.requestAuthorizationIfNeeded()
        }
        let subtitle = concealsContent ? String(localized: "正在处理你的问题") : turn.question
        guard first else {
            // What holds the turns already running holds this one too. The
            // audio may have been lost since, and can start again only while
            // the app is in front, as it is now.
            if keepsAwake { keepAlive.start() }
            show(subtitle)
            return
        }
        finishHolding()
        endActivity(nil, immediately: true)
        startedAt = turn.startedAt
        // Started here, while the app is in front: iOS does not start new
        // playback for an app already in the background.
        if keepsAwake {
            keepAlive.onLost = { [weak self] in self?.keepAliveLost() }
            keepAlive.onRegained = nil
            keepAlive.start()
        }
        holdGrace()
        startHeartbeat()
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *), submitContinued(subtitle: subtitle) { return }
        #endif
        startActivity()
    }

    private func stepped(_ turn: Turn, _ step: LedgerAgentStep) {
        let detail = !concealsContent ? step.title
            : turn.steps == 0 ? String(localized: "正在准备") : String(localized: "正在处理（第 \(turn.steps) 步）")
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
            advanceProgress(task, stepped: true)
        }
        #endif
        show(detail)
    }

    /// Puts what a turn is doing on the Lock Screen, and how many are
    /// running when it is not the only one.
    private func show(_ detail: String) {
        let count = running.count
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
            task.updateTitle(count > 1 ? String(localized: "Pilot 正在处理 \(count) 个对话") : String(localized: "Pilot 正在处理"),
                             subtitle: detail)
        }
        #endif
        let line = count > 1 ? String(localized: "\(count) 个对话 · \(detail)") : detail
        updateActivity(.init(phase: .running, detail: line, steps: steps))
    }

    private func ended(_ turn: Turn, _ ending: LedgerAgentTurnEnding) {
        let conversation = turn.conversation
        let seen = UIApplication.shared.applicationState == .active && conversation?.isOnScreen == true
        LedgerCrashLog.shared.record("assistant turn ended \(Self.crashLabel(ending)) seen=\(seen)")
        if ending == .interrupted, turn.interruptionCause == nil {
            turn.interruptionCause = String(localized: "App 在后台的时间用完了")
        }
        let summary = Self.summary(ending, concealed: concealsContent, cause: turn.interruptionCause)
        if !seen, ending != .stopped {
            LedgerAgentNotifications.shared.post(title: summary.title, subtitle: concealsContent ? nil : turn.question,
                                                 body: summary.body, conversation: conversation?.id)
        }
        // The others go on under the same holding.
        if let next = running.last {
            show(concealsContent ? String(localized: "正在处理你的问题") : next.question)
            return
        }
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
            task.updateTitle(summary.title, subtitle: summary.body)
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: summary.phase == .answered || summary.phase == .review)
            continued = nil
            continuedID = nil
        }
        #endif
        if let phase = summary.phase {
            endActivity(.init(phase: phase, detail: summary.body, steps: turn.steps), immediately: seen)
        } else {
            endActivity(nil, immediately: true)
        }
        finishHolding()
    }

    /// The ending without its reply, count or failure text: a breadcrumb must
    /// never carry what the assistant answered.
    private static func crashLabel(_ ending: LedgerAgentTurnEnding) -> String {
        switch ending {
        case .answered: return "answered"
        case .changeReady: return "changeReady"
        case .failed: return "failed"
        case .interrupted: return "interrupted"
        case .stopped: return "stopped"
        }
    }

    /// The conversation is in front of the user: what the Lock Screen and the
    /// notification list said about it is now old news.
    func conversationSeen(_ id: UUID) {
        if running.isEmpty { endActivity(nil, immediately: true) }
        LedgerAgentNotifications.shared.clearDelivered(conversation: id)
    }

    /// Whatever is left of the background grace time. Asked again when the
    /// silent audio is lost in the background, which leaves only this.
    private func holdGrace() {
        guard grace == .invalid else { return }
        grace = UIApplication.shared.beginBackgroundTask(withName: "ledger.agent-turn") { [weak self] in
            MainActor.assumeIsolated { self?.graceExpired() }
        }
    }

    /// The grace time is spent. Silent audio or a continued task keeps the
    /// app running on its own, so only a turn without either has to stop.
    private func graceExpired() {
        if grace != .invalid {
            UIApplication.shared.endBackgroundTask(grace)
            grace = .invalid
        }
        guard !running.isEmpty, continued == nil, !keepAlive.isHolding else { return }
        expire(String(localized: "App 在后台的时间用完了"))
    }

    /// A call or another app took the audio session.
    private func keepAliveLost() {
        guard !running.isEmpty else { return }
        if continued == nil { holdGrace() }
        for turn in running { turn.interruptionCause = String(localized: "后台保活被来电或其他 App 的声音打断") }
        keepAlive.onRegained = { [weak self] in
            // Back in time: the turns never stopped.
            for turn in self?.running ?? [] { turn.interruptionCause = nil }
        }
    }

    /// The system wants the background time back.
    private func expire(_ cause: String) {
        for turn in running { turn.expire(cause) }
    }

    /// Ticks every two seconds while a turn runs: it keeps a continued task's
    /// progress moving, and a tick that comes far too late means iOS froze the
    /// app in between, whatever was meant to hold it.
    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !self.running.isEmpty, !Task.isCancelled else { return }
                let now = Date()
                if now.timeIntervalSince(last) > Self.suspensionGap {
                    for turn in self.running {
                        turn.turnWasSuspended = true
                        turn.thawedAt = now
                        if turn.interruptionCause == nil {
                            turn.interruptionCause = String(localized: "App 在后台被系统暂停，连接断开了")
                        }
                    }
                }
                last = now
                for turn in self.running {
                    guard let thawed = turn.thawedAt, now.timeIntervalSince(thawed) > Self.signOfLifeLimit else { continue }
                    turn.thawedAt = nil
                    turn.expire(String(localized: "App 在后台被系统暂停，连接断开了"))
                }
                // The last of them ended here, and with it this heartbeat.
                if self.running.isEmpty { return }
                #if !targetEnvironment(macCatalyst)
                if #available(iOS 26.0, *), let task = self.continued as? BGContinuedProcessingTask {
                    self.advanceProgress(task, stepped: false)
                }
                #endif
            }
        }
    }

    private func finishHolding() {
        heartbeat?.cancel()
        heartbeat = nil
        keepAlive.onLost = nil
        keepAlive.onRegained = nil
        keepAlive.stop()
        if let continuedID {
            #if !targetEnvironment(macCatalyst)
            if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
                task.setTaskCompleted(success: false)
            } else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: continuedID)
            }
            #else
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: continuedID)
            #endif
        }
        continued = nil
        continuedID = nil
        if grace != .invalid {
            UIApplication.shared.endBackgroundTask(grace)
            grace = .invalid
        }
    }

    #if !targetEnvironment(macCatalyst)
    // MARK: Continued processing (iOS 26)

    /// Asks for a continued task that starts now; false when the system
    /// refuses, so the turn falls back to grace time and a Live Activity.
    @available(iOS 26.0, *)
    private func submitContinued(subtitle: String) -> Bool {
        let identifier = Self.taskPrefix + UUID().uuidString
        let box = TaskBox()
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            box.task = task
            MainActor.assumeIsolated { LedgerAgentBackgroundRun.shared.attach(box, identifier: identifier) }
        }
        guard registered else { return false }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier,
            title: String(localized: "Pilot 正在处理"), subtitle: subtitle)
        request.strategy = .fail
        do { try BGTaskScheduler.shared.submit(request) } catch { return false }
        continuedID = identifier
        return true
    }

    @available(iOS 26.0, *)
    private func attach(_ box: TaskBox, identifier: String) {
        guard let task = box.task as? BGContinuedProcessingTask else {
            box.task?.setTaskCompleted(success: false)
            return
        }
        // A turn that already ended, or a later turn's task.
        guard identifier == continuedID else {
            task.setTaskCompleted(success: false)
            return
        }
        continued = task
        task.expirationHandler = {
            Task { @MainActor in
                guard LedgerAgentBackgroundRun.shared.continuedID == identifier else { return }
                LedgerAgentBackgroundRun.shared.continuedExpired()
            }
        }
        task.progress.totalUnitCount = Self.progressUnits
        task.progress.completedUnitCount = 0
    }

    /// The system ended the continued task early. With the silent audio
    /// still playing the turn goes on, shown by a Live Activity instead.
    @available(iOS 26.0, *)
    private func continuedExpired() {
        guard !running.isEmpty else { return }
        guard keepAlive.isHolding else {
            expire(String(localized: "系统收回了后台处理时间"))
            return
        }
        (continued as? BGContinuedProcessingTask)?.setTaskCompleted(success: false)
        continued = nil
        continuedID = nil
        startActivity()
        updateActivity(.init(phase: .running, detail: String(localized: "正在后台继续处理"), steps: steps))
    }

    /// Fine enough that the bar can keep moving for hours.
    static let progressUnits: Int64 = 1_000_000

    /// Progress the loop cannot measure: it approaches the end over the
    /// turn's ten-minute limit, and each step takes a fifteenth of what is
    /// left. It must never stand still, because the system expires a
    /// continued task whose progress stops: the old 1000-unit bar reached its
    /// cap after a few dozen steps and froze there. Every tick still takes a
    /// sliver of what is left, so the bar creeps on however long it runs.
    @available(iOS 26.0, *)
    private func advanceProgress(_ task: BGContinuedProcessingTask, stepped: Bool) {
        let elapsed = Date().timeIntervalSince(startedAt)
        let total = task.progress.totalUnitCount
        let done = task.progress.completedUnitCount
        let target = Int64(Double(total) * 0.97 * (1 - exp(-elapsed / 180)))
        let minimum = max(1, (total - done) / (stepped ? 15 : 600))
        task.progress.completedUnitCount = min(max(done + minimum, target), total - 1)
    }

    /// Carries the task the launch handler gets to the main actor, where it
    /// is only ever used.
    private final class TaskBox: @unchecked Sendable {
        var task: BGTask?
    }
    #endif

    // MARK: Live Activity (fallback)

    private func startActivity() {
        #if !targetEnvironment(macCatalyst)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = LedgerAgentActivityAttributes.ContentState(
            phase: .running, detail: String(localized: "正在思考"), steps: 0)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(4 * 60))
        if let started = try? Activity.request(attributes: LedgerAgentActivityAttributes(startedAt: startedAt),
                                               content: content) {
            activity = ActivityHandle(activity: started)
        }
        #endif
    }

    private func updateActivity(_ state: LedgerAgentActivityAttributes.ContentState) {
        #if !targetEnvironment(macCatalyst)
        guard let activity else { return }
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(4 * 60))
        Task { await activity.update(content) }
        #endif
    }

    private func endActivity(_ state: LedgerAgentActivityAttributes.ContentState?, immediately: Bool) {
        #if !targetEnvironment(macCatalyst)
        var handles = Activity<LedgerAgentActivityAttributes>.activities.map(ActivityHandle.init)
        if let activity, handles.isEmpty { handles.append(activity) }
        activity = nil
        let content = state.map { ActivityContent(state: $0, staleDate: nil) }
        // A result the user has not seen stays on the Lock Screen until they
        // open the app, or for at most the system's four hours.
        let policy: ActivityUIDismissalPolicy = immediately ? .immediate : .default
        for handle in handles {
            Task { await handle.end(content, dismissalPolicy: policy) }
        }
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    /// ActivityKit's handle is not Sendable; it is only touched from here.
    private struct ActivityHandle: @unchecked Sendable {
        let activity: Activity<LedgerAgentActivityAttributes>
        func update(_ content: ActivityContent<LedgerAgentActivityAttributes.ContentState>) async {
            await activity.update(content)
        }
        func end(_ content: ActivityContent<LedgerAgentActivityAttributes.ContentState>?,
                 dismissalPolicy: ActivityUIDismissalPolicy) async {
            await activity.end(content, dismissalPolicy: dismissalPolicy)
        }
    }
    #endif

    // MARK: Wording

    struct Summary: Equatable {
        let title: String
        let body: String
        /// nil when there is nothing left to show, after a stop.
        let phase: LedgerAgentActivityAttributes.ContentState.Phase?
    }

    static func summary(_ ending: LedgerAgentTurnEnding, concealed: Bool, cause: String? = nil) -> Summary {
        switch ending {
        case let .answered(reply):
            let body = concealed ? String(localized: "打开 App 查看回答") : snippet(reply)
            return .init(title: String(localized: "Pilot 已回答"), body: body, phase: .answered)
        case let .changeReady(_, files):
            return .init(title: String(localized: "Pilot 改好了草稿"),
                         body: String(localized: "\(files) 个文件的改动等你确认后写入账本"), phase: .review)
        case let .failed(message):
            let body = concealed ? String(localized: "打开 App 查看原因，问题还在输入框里") : snippet(message)
            return .init(title: String(localized: "Pilot 没能完成"), body: body, phase: .failed)
        case .interrupted:
            let reason = cause ?? String(localized: "App 在后台的时间用完了")
            return .init(title: String(localized: "Pilot 被中断"),
                         body: reason + String(localized: "。回到 App 会自动接着做，草稿里的改动会保留。"),
                         phase: .interrupted)
        case .stopped:
            return .init(title: String(localized: "Pilot 已停止"), body: "", phase: nil)
        }
    }

    /// The first lines of a Markdown reply, as plain text that fits a banner.
    static func snippet(_ text: String, limit: Int = 140) -> String {
        let plain = text
            .split(whereSeparator: \.isNewline)
            .map { line in
                line.trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "#>-*| "))
                    .replacingOccurrences(of: "**", with: "")
                    .replacingOccurrences(of: "`", with: "")
            }
            .filter { !$0.isEmpty && !$0.allSatisfy { "-:| ".contains($0) } }
            .joined(separator: " ")
        guard plain.count > limit else { return plain }
        return String(plain.prefix(limit)) + "…"
    }
}

/// Local notifications for turns that end off screen. Taps arrive through
/// `LedgerNotificationDelegate`, set at launch so a tap that cold-starts the
/// app still opens the Agent screen.
@MainActor
final class LedgerAgentNotifications {
    static let shared = LedgerAgentNotifications()
    nonisolated static let thread = "ledger-agent"

    /// Opens the Agent screen on the conversation a notification was about,
    /// nil when it does not say; set by the app once its session exists.
    var open: ((UUID?) -> Void)? {
        didSet {
            guard let pending = pendingOpen, let open else { return }
            pendingOpen = nil
            open(pending.conversation)
        }
    }
    private struct PendingOpen { let conversation: UUID? }
    /// A tap that came before `open` was set.
    private var pendingOpen: PendingOpen?
    nonisolated private static let conversationKey = "conversation"
    private var askedForAuthorization = false

    func requestAuthorizationIfNeeded() {
        guard !askedForAuthorization else { return }
        askedForAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// `subtitle` is the question, which tells apart the conversations that
    /// answer at once.
    func post(title: String, subtitle: String?, body: String, conversation: UUID?) {
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle { content.subtitle = LedgerAgentBackgroundRun.snippet(subtitle, limit: 60) }
        if let conversation { content.userInfo = [Self.conversationKey: conversation.uuidString] }
        content.body = body
        content.sound = .default
        content.threadIdentifier = Self.thread
        let request = UNNotificationRequest(identifier: Self.thread + "." + UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    /// The conversation a notification is about, nil for one that does not say.
    nonisolated static func conversation(in userInfo: [AnyHashable: Any]) -> UUID? {
        (userInfo[conversationKey] as? String).flatMap(UUID.init(uuidString:))
    }

    /// Removes what the notification list says about a conversation, and what
    /// does not name one.
    func clearDelivered(conversation id: UUID) {
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request).filter { request in
                guard request.content.threadIdentifier == Self.thread else { return false }
                let about = Self.conversation(in: request.content.userInfo)
                return about == nil || about == id
            }.map(\.identifier)
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    /// A tap on one of this thread's notifications.
    func route(conversation: UUID?) {
        LedgerCrashLog.shared.record("Pilot 通知：路由")
        if let open { open(conversation) } else { pendingOpen = PendingOpen(conversation: conversation) }
    }
}
#endif
