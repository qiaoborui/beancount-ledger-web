#if os(iOS)
import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// What the chat page asks UIKit to put over itself.
enum LedgerAgentChatPresentation {
    /// Pilot 设置; `modelOnly` opens 模型与密钥 alone.
    case settings(modelOnly: Bool)
    case unlock
    case memory
    case files
    case photos
    case camera
    case draftPreview(PreparedBookkeepingChange)
    case attachmentPreview(URL, title: String)
    case rename(LedgerAgentRenameTarget)
    case confirm(LedgerAgentBranchConfirmation)
    case notice(title: String, message: String)
}

enum LedgerAgentBranchAction {
    case regenerate(UUID)
    case edit(UUID, String)
    case switchVersion(UUID, Int)
    case latestAnswer(UUID)
}

struct LedgerAgentBranchConfirmation: Identifiable {
    let id = UUID()
    let action: LedgerAgentBranchAction
    let warning: LedgerAgentBranchWarning

    var title: String {
        warning.contains(.written) ? String(localized: "已写入的改动不会撤销") : String(localized: "丢弃未确认的草稿？")
    }

    var message: String {
        var lines: [String] = []
        if warning.contains(.written) {
            let written = switch action {
            case .regenerate: String(localized: "这些回答已写入账本，重新生成不会撤销写入。可以先在对应回答上撤销。")
            case .edit: String(localized: "这些回答已写入账本，编辑后重新发送不会撤销写入。可以先在对应回答上撤销。")
            case .switchVersion, .latestAnswer:
                String(localized: "这些回答已写入账本，切换版本不会撤销写入。可以先在对应回答上撤销。")
            }
            lines.append(written)
        }
        if warning.contains(.unreviewedDraft) {
            lines.append(String(localized: "停止的回答可能在草稿里留下了没有确认过的改动，继续会丢弃草稿，账本不变。"))
        }
        return lines.joined(separator: "\n\n")
    }
}

enum LedgerAgentVoiceMode: Equatable {
    case idle
    /// The finger is down and has not yet stayed long enough to be a hold.
    case pressing
    case dock
    case hold
    /// A finger is on the resting field: the microphone is already open,
    /// out of sight, so a hold loses no first word; lifting soon is a tap
    /// and drops what was heard.
    case fieldPressing
    /// Held from the field rather than the microphone button.
    case fieldHold
}

enum LedgerAgentAttachPick {
    case file(URL)
    /// A photo chosen in the library; its bytes are read while attaching.
    case photo(NSItemProvider, index: Int)
    /// An image dragged in from Photos or another app: only its bytes are
    /// available, with no file on disk to copy.
    case imageData(Data, suggestedName: String)
    case inbox(LedgerSharedImportInbox.Item)
    /// A file another app shared straight to Pilot.
    case shared(LedgerSharedImportInbox.Item)
}

/// Pilot's page, apart from how it is drawn: the draft, the voice and
/// attachment flows, the branch confirmations and everything the page does
/// with the conversation. The UIKit controller (`LedgerAgentChatController`)
/// draws it and the SwiftUI rows read from and call into it; nothing here
/// touches a view.
@MainActor
final class LedgerAgentChatModel: ObservableObject {
    let session: LedgerSession
    let sessions = LedgerAgentSessions.shared
    let settings = LedgerAgentSettings.shared
    let starters = LedgerAgentStarters.shared
    let drawer: LedgerAgentDrawerState
    let mascots: LedgerAgentMascotDock
    let voice = LedgerAgentVoiceRecorder()
    let listModel = LedgerAgentListModel()

    var conversation: LedgerAgentConversation { sessions.current }

    // MARK: What the controller tells the model

    /// The controller puts what the model asks for on screen.
    var present: (LedgerAgentChatPresentation) -> Void = { _ in }
    /// Gives the composer's field the focus or takes it away.
    var setFieldFocus: (Bool) -> Void = { _ in }
    /// The field has the focus; set by the controller as it changes.
    @Published var composerFocused = false
    /// The app is in front.
    var sceneActive = true
    /// False while another tab is in front of this one.
    var tabSelected = true

    // MARK: Composer

    @Published var draft = "" {
        didSet { if oldValue != draft { draftChanged(old: oldValue, new: draft) } }
    }
    @Published var editing: UUID?
    private var draftBeforeEdit = ""
    /// A touch on the model chip's row holds the dock open for its menu.
    @Published var rowPinned = false
    /// Shift-Return on a hardware keyboard asked for the newline the field is
    /// about to get, so it is not read as Return.
    var newlineRequested = false

    // MARK: Conversation page

    @Published var confirming: LedgerAgentBranchConfirmation?
    @Published var crashReport: String?
    @Published var attaching = false
    @Published var attachError: String?
    @Published var inboxItems: [LedgerSharedImportInbox.Item] = []
    /// A drag from another app hovers the conversation.
    @Published var dropTargeted = false
    /// Counts copies, for the haptic.
    @Published var copies = 0
    /// When the empty state last read the clock for its greeting.
    @Published var greetingNow = Date()
    /// 豆豆 over the greeting hops after a tap, for its hop's length.
    @Published var mascotCheer = false
    /// When a key was last typed, for 豆豆 on the greeting.
    @Published var typingNudge: Date?
    private var lastKeyAt = Date.distantPast
    /// When the app last left the screen, for a recap on a long absence.
    private var awaySince: Date?
    let firstAppearance = LedgerAgentFirstAppearance()
    private(set) var revision = LedgerAgentRevision()

    // MARK: Voice

    @Published var voiceMode: LedgerAgentVoiceMode = .idle
    private var voiceBase = ""
    private var voicePress: Date?
    private var fieldPress: FieldPress?

    private struct FieldPress {
        let id = UUID()
        /// The finger travelled before the hold began: a swipe, not a press.
        var moved = false
        /// The hold began, so lifting is not a tap.
        var held = false
    }

    // MARK: Lifetime

    private var bag = Set<AnyCancellable>()
    private var conversationBag = Set<AnyCancellable>()
    private var boundConversation: UUID?

    init(session: LedgerSession, drawer: LedgerAgentDrawerState, mascots: LedgerAgentMascotDock) {
        self.session = session
        self.drawer = drawer
        self.mascots = mascots
        // Whatever the page reads announces itself here, so the controller
        // has one thing to watch.
        let forward = { [weak self] in self?.objectWillChange.send() }
        sessions.objectWillChange.sink { _ in forward() }.store(in: &bag)
        settings.objectWillChange.sink { _ in forward() }.store(in: &bag)
        starters.objectWillChange.sink { _ in forward() }.store(in: &bag)
        voice.objectWillChange.sink { _ in forward() }.store(in: &bag)
        listModel.objectWillChange.sink { _ in forward() }.store(in: &bag)
        // The session changes with every ledger edit; only what the page reads
        // from it is worth a redraw.
        session.objectWillChange.sink { _ in forward() }.store(in: &bag)
        // The recorder moves on its own: what the composer shows follows it,
        // after the new value is set, as a view's `onChange` would see it.
        voice.$phase.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.voicePhaseChanged($0) }.store(in: &bag)
        voice.$transcript.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.voiceTranscriptChanged($0) }.store(in: &bag)
        // The chip's menu is done with once a model or an effort is chosen.
        settings.$choice.dropFirst().sink { [weak self] _ in self?.rowPinned = false }.store(in: &bag)
        settings.$thinking.dropFirst().sink { [weak self] _ in self?.rowPinned = false }.store(in: &bag)
        bindConversation()
    }

    /// Follows the conversation on screen; a new one starts the page's own
    /// state afresh, as a screen of its own did.
    private func bindConversation() {
        let current = conversation
        guard boundConversation != current.id else { return }
        let first = boundConversation == nil
        boundConversation = current.id
        conversationBag.removeAll()
        current.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &conversationBag)
        if !first { conversationChanged() }
    }

    /// Called from the controller's render: another conversation may be in front.
    func syncConversation() { bindConversation() }

    private func conversationChanged() {
        if voice.isActive { cancelVoice() }
        editing = nil
        draftBeforeEdit = ""
        rowPinned = false
        attachError = nil
        draft = sessions.unsentText(for: conversation.id)
        if conversation.isOnScreen, sceneActive { LedgerAgentBackgroundRun.shared.conversationSeen(conversation.id) }
    }

    // MARK: Derived

    var conversationIsFresh: Bool {
        conversation.messages.isEmpty && !conversation.isRunning && conversation.pending == nil
    }

    /// Where 豆豆 stands: over the greeting on the empty page, then beside
    /// the running turn, the failure, or the latest reply.
    var mascotHome: LedgerAgentMascotPlace? {
        if conversation.messages.isEmpty && !conversation.isRunning { return .greeting }
        switch conversation.phase {
        case .running: return .live
        case .failed: return .failure
        case .idle: return conversation.messages.last(where: { $0.role == .assistant }).map { .answer($0.id) }
        }
    }

    var accountLabels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    var accountLabelsVersion: Int { TransactionCategoryPresentation.labelsVersion(accountLabels) }

    /// Regenerating and editing start a turn, so they also wait for another
    /// conversation's turn and for files being attached.
    var canStartVersion: Bool { conversation.canBranch && !sessions.busyElsewhere && !attaching }

    /// The question being edited and its number, while it is on screen.
    var editedQuestion: (id: UUID, number: Int)? {
        guard let editing, let number = conversation.questionNumber(editing) else { return nil }
        return (editing, number)
    }

    /// The recording bar is in the dock.
    var voiceDocked: Bool { voiceMode == .dock && voice.isActive }

    /// The dock is in use: the field is focused, or there is something to
    /// send (a draft, a question being edited, an attachment chosen or being
    /// read). It is two rows then, and one row otherwise. A touch on the
    /// model chip's row holds it open (`rowPinned`) until a model is chosen,
    /// the field is focused again, or the conversation is touched.
    var composerExpanded: Bool {
        rowPinned || composerFocused || !draft.isEmpty || editedQuestion != nil
            || !conversation.staged.isEmpty || attaching || voiceDocked
    }

    var canSend: Bool { canSend(draft) }

    func canSend(_ text: String) -> Bool {
        guard !sessions.busyElsewhere, !attaching else { return false }
        if editedQuestion != nil {
            return conversation.canBranch && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !conversation.staged.isEmpty
            || ghost(for: text) != nil
    }

    /// Nothing to send and nothing to stop: the button waits, dimmed.
    var sendIsResting: Bool { !conversation.isRunning && !canSend }

    /// Whether the send button is in the dock at all: with nothing to send
    /// its corner is the microphone's.
    var showsSend: Bool {
        conversation.isRunning || canSend || !conversation.staged.isEmpty
            || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The suggestion shown faintly in an empty composer: the likely next
    /// question after an answer, or the first starter in a new conversation.
    var ghost: String? { ghost(for: draft) }

    func ghost(for text: String) -> String? {
        // The same 显示推荐问题 switch as the empty state's starters: hiding
        // the recommendations but leaving one floating in the field would
        // contradict the switch, so the field keeps only its placeholder.
        guard settings.suggestions, settings.assists, text.isEmpty, conversation.staged.isEmpty,
              !conversation.isRunning, !sessions.busyElsewhere, editedQuestion == nil else { return nil }
        if conversation.messages.isEmpty { return starters.isDynamic ? starters.suggestions.first : nil }
        guard case .idle = conversation.phase else { return nil }
        return conversation.nextSuggestion
    }

    var placeholder: String {
        if !conversation.staged.isEmpty { return String(localized: "说说要对哪个账户，或直接发送") }
        return conversation.pending == nil ? String(localized: "问账本，或记一笔")
            : String(localized: "还要怎么改…")
    }

    /// The empty state's greeting. Only the hour matters, and only the user's
    /// own clock: 05-11 早上好, 11-13 中午好, 13-18 下午好, 18-05 晚上好.
    static func greeting(at date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<11: String(localized: "早上好")
        case 11..<13: String(localized: "中午好")
        case 13..<18: String(localized: "下午好")
        default: String(localized: "晚上好")
        }
    }

    private static let reconcileQuestion = String(localized: "帮我把附件和账本对一下账，列出对不上的地方")

    // MARK: Lifecycle

    /// The page came on screen (or its tab came to the front).
    func appeared() {
        drawer.openSettings = { [weak self] in self?.present(.settings(modelOnly: false)) }
        drawer.revise = { [weak self] in self?.revise($0) }
        drawer.ask = { [weak self] in self?.ask($0) }
        conversation.isOnScreen = tabSelected
        if tabSelected { LedgerAgentBackgroundRun.shared.conversationSeen(conversation.id) }
        resumeIfInterrupted()
        // Only past a minute: the greeting reads the hour, and a new value
        // redraws the whole page.
        let now = Date()
        if now.timeIntervalSince(greetingNow) >= 60 { greetingNow = now }
        if draft.isEmpty { draft = sessions.unsentText(for: conversation.id) }
        sendQueuedQuestion()
        receiveSharedFiles()
        if !firstAppearance.readCrashReport {
            firstAppearance.readCrashReport = true
            if crashReport == nil, let repository = session.localRepository {
                crashReport = LedgerAgentCrashReport.take(
                    runtimeRoot: repository.workspace.rootDirectory.appendingPathComponent("runtime"))
            }
        }
        if !firstAppearance.readInbox {
            firstAppearance.readInbox = true
            refreshInbox()
        }
    }

    func disappeared() {
        conversation.isOnScreen = false
        if voice.isActive { cancelVoice() }
    }

    /// As a tab the page stays mounted behind the others: it is on screen
    /// only while its tab is the selected one.
    func tabSelectionChanged(_ selected: Bool) {
        tabSelected = selected
        conversation.isOnScreen = selected
        if selected {
            LedgerAgentBackgroundRun.shared.conversationSeen(conversation.id)
            resumeIfInterrupted()
        } else {
            setFieldFocus(false)
        }
    }

    func scenePhaseChanged(active: Bool, background: Bool) {
        sceneActive = active
        if active {
            resumeIfInterrupted()
            refreshInbox()
            // The empty state's greeting is read from this clock, so a page
            // left open across 11:00, 13:00 or 18:00 says the right thing
            // when the user comes back instead of at launch.
            greetingNow = Date()
        } else if voice.isActive {
            // A recording does not outlive the screen it was made on: leaving
            // the app keeps what was heard.
            Task { await commitVoice() }
        }
        if background { awaySince = Date() }
        if active, let away = awaySince {
            awaySince = nil
            if Date().timeIntervalSince(away) >= Self.recapAfterAbsence { recapIfWanted() }
        }
    }

    /// A recap is written when the user comes back after this long.
    private static let recapAfterAbsence: TimeInterval = 10 * 60

    /// Once per conversation on screen: a reopened one is recapped, an empty
    /// one offers fresh suggestions, and answers that landed elsewhere get
    /// their name.
    func conversationAppeared() {
        guard firstAppearance.conversation != conversation.id else { return }
        firstAppearance.conversation = conversation.id
        if conversation.restored { recapIfWanted() }
        if conversation.messages.isEmpty, settings.suggestions { refreshStarters() }
        nameSession()
    }

    /// The ledger is open, so the conversations belong to it.
    func bindLedger() {
        guard let repository = session.localRepository else { return }
        sessions.bind(ledger: repository.descriptor.id, storage: .live(repository))
        // 演示模式's made-up history stays out of the user's iCloud.
        if !session.isDemoMode { LedgerAgentCloudSync.shared.attach(repository) }
        // The memory branch of a Git ledger syncs once the assistant opens,
        // whether or not iCloud does.
        LedgerAgentMemorySync.shared.attach(repository)
        // After the bind, so AI 开账's greeting opens the new ledger's
        // conversation instead of being dropped as the previous ledger's.
        sessions.takeOpening()
    }

    /// A question from Siri, a shortcut or a ledger://agent?q= link starts a
    /// conversation of its own, unless as many as may run are answering.
    func takePendingQuestion() {
        guard let question = session.takePendingAgentQuestion() else { return }
        if sessions.hasRoom { sessions.startNew() }
        sessions.queuedQuestion = question
    }

    /// Files the share sheet sent here start a conversation of their own,
    /// unless as many as may run are answering; they wait in their inbox
    /// till then.
    func takeSharedFiles() async {
        guard session.localRepository != nil, sessions.queuedShare == nil else { return }
        let waiting = await Task.detached(priority: .userInitiated) {
            (try? LedgerSharedImportInbox.appInbox(.agent).items()) ?? []
        }.value
        let items = waiting.filter { !sessions.takenShares.contains($0.id) }
        guard !items.isEmpty, sessions.queuedShare == nil,
              sessions.hasRoom else { return }
        sessions.takenShares.formUnion(items.map(\.id))
        sessions.startNew()
        sessions.queuedShare = LedgerAgentSharedDelivery(items: items)
    }

    /// Sends the question Siri or a shortcut left for this screen, or puts it
    /// in the composer when it cannot be sent yet.
    func sendQueuedQuestion() {
        guard let question = sessions.queuedQuestion else { return }
        sessions.queuedQuestion = nil
        if settings.isReady, !conversation.isRunning, !sessions.busyElsewhere, !session.privacyShielded,
           settings.hasKey {
            send(question, clearsComposer: false)
        } else {
            draft = question
        }
    }

    /// Attaches the files another app shared to Pilot and asks what the
    /// user typed with them; without a request the files wait in the
    /// composer for one. They leave the share inbox either way, so a file
    /// that cannot be read is reported once instead of on every launch.
    func receiveSharedFiles() {
        guard let delivery = sessions.queuedShare, !attaching, !conversation.isRunning,
              session.localRepository != nil else { return }
        sessions.queuedShare = nil
        attach(delivery.items.map { .shared($0) }) { [weak self] _ in
            Task.detached(priority: .utility) {
                guard let inbox = try? LedgerSharedImportInbox.appInbox(.agent) else { return }
                for item in delivery.items { try? inbox.remove(item) }
            }
            if let note = delivery.note {
                self?.sessions.queuedQuestion = note
            } else {
                self?.setFieldFocus(true)
            }
        }
    }

    /// Files shared into Ledger that are waiting in the import inbox.
    func refreshInbox() {
        let items = (try? LedgerSharedImportInbox.appInbox().items()) ?? []
        let readable = items.filter { LedgerAgentAttachments.kind(of: $0.name) != nil }
        if readable != inboxItems { inboxItems = readable }
    }

    /// The turns the system cut short go on by themselves once the user is
    /// back on this screen with the ledger unlocked, those of conversations
    /// behind it included.
    func resumeIfInterrupted() {
        guard conversation.isOnScreen, sceneActive, !session.privacyShielded, settings.hasKey else { return }
        if !sessions.busyElsewhere, !attaching, let question = conversation.takeResumableQuestion() {
            send(question, clearsComposer: draft == question)
        }
        for behind in sessions.backgrounds where sessions.hasRoom && !behind.isRunning {
            guard let question = behind.takeResumableQuestion(), let reporting = turnReporting(of: behind) else { continue }
            behind.send(question, reporting: reporting)
        }
    }

    // MARK: Sending

    /// A question went out: the dock returns to one row. The focus goes with
    /// it, since a focused field is an open dock, so the keyboard comes down
    /// and the answer has the page.
    func composerSent() {
        rowPinned = false
        setFieldFocus(false)
    }

    /// Sends what the composer holds, or the suggestion shown in it.
    func submit() {
        guard !conversation.isRunning, canSend else { return }
        if let edited = editedQuestion {
            perform(.edit(edited.id, draft))
            return
        }
        editing = nil
        send(draft.isEmpty ? ghost ?? "" : draft)
    }

    func send(_ text: String, clearsComposer: Bool = true) {
        var question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if question.isEmpty, !conversation.staged.isEmpty { question = Self.reconcileQuestion }
        guard !question.isEmpty, !conversation.isRunning, let reporting = turnReporting() else { return }
        let started = conversation.send(question, reporting: reporting)
        if started, clearsComposer {
            draft = ""
            composerSent()
        }
    }

    /// Sends a visual's follow-up question, or leaves it in the composer
    /// when a turn is already running.
    func ask(_ question: String) {
        if conversation.isRunning || sessions.busyElsewhere {
            draft = question
        } else {
            send(question, clearsComposer: false)
        }
    }

    /// The text changed: nudges 豆豆, reads a software Return as a send, and
    /// keeps the unsent text with its conversation.
    func draftChanged(old: String, new: String) {
        // The first key after a pause nudges 豆豆 on the greeting, once for a
        // run of typing: a nudge on every key kept the sprout shaking for as
        // long as the person wrote.
        let now = Date()
        if now.timeIntervalSince(lastKeyAt) > 1.0 { typingNudge = now }
        lastKeyAt = now
        let requested = newlineRequested
        newlineRequested = false
        let edit = LedgerAgentComposer.submission(old: old, new: new)
        // Return that cannot send right now keeps its newline, so the next
        // question can still be drafted over several lines.
        if edit.submit, !requested, !conversation.isRunning, canSend(edit.text) {
            draft = edit.text
            submit()
        }
        sessions.setUnsentText(draft, for: conversation.id)
    }

    /// How a turn of this conversation runs: the native loop over the local
    /// ledger with the chosen model. Sending, regenerating and editing share
    /// it. nil when no turn can start now.
    func turnReporting() -> LedgerAgentConversation.SendReporting? {
        guard !sessions.busyElsewhere, !attaching else { return nil }
        return turnReporting(of: conversation)
    }

    private func turnReporting(of conversation: LedgerAgentConversation) -> LedgerAgentConversation.SendReporting? {
        guard let repository = session.localRepository, !session.privacyShielded else { return nil }
        let key: String
        do { key = try settings.apiKey() } catch {
            // A lock opens the purchase page; a missing key, the settings.
            if error as? LedgerAgentError == .locked {
                present(.unlock)
            } else {
                present(.settings(modelOnly: false))
            }
            return nil
        }
        let choice = settings.choice, thinking = settings.effectiveThinking, usesMemory = settings.usesMemory
        let contextWindow = settings.contextWindow(for: choice), maxOutputTokens = settings.maxOutputTokens(for: choice)
        // Read when the turn is asked for, like the model: the page may have
        // been open in another sheet since.
        let disabledSkills = LedgerAgentSkillSettings.shared.disabled
        // The App's own settings travel with the turn, so the assistant can
        // read and change them; the conversation applies what it changed.
        let appSettings = LedgerAgentAppSettings.load(valuationCurrency: session.ledger?.valuationCurrency ?? "CNY")
        let conversationID = conversation.id
        // The turn gets no draft to edit (`openAgentDraft`); this tells the
        // model why, and that the figures lack the plugins' effects.
        let readOnlyNote = session.isReadOnlyLedger ? String(localized:
            "（系统提示：账本使用了本机不支持的插件 \(LedgerPluginNames.list(session.unsupportedPlugins))，这些插件没有运行，所以账本只读，结果也可能与 Beancount 不同。不能修改账本；用户要求修改时，请说明这个原因。）") + "\n\n" : ""
        let location = repository.workspace.agentAttachmentLocation(id: conversationID)
        conversation.editor = .live(repository)
        conversation.writePolicy = settings.writePolicy
        conversation.appSettings = .live(session)
        conversation.lifecycle = LedgerAgentBackgroundRun.shared.turn(for: conversation)
        LedgerAgentBackgroundRun.shared.concealsContent = session.localPrivacyProtectionEnabled
        LedgerAgentBackgroundRun.shared.keepsAwake = settings.keepsAwake
        #if DEBUG && targetEnvironment(simulator)
        if let stage = ProcessInfo.processInfo.environment["LEDGER_TEST_AGENT_LIVE"].flatMap(Int.init) {
            return { _, _, _, report in try await Self.testLiveTurn(stage: stage, report: report) }
        }
        #endif
        return { message, history, draftRoot, report in
            // Read when the turn starts, not when it is asked: a turn stopped
            // just before may still be bringing back the transcript to follow,
            // and a regenerate or edit cuts it first and sends the question's
            // files again.
            let transcript = await conversation.transcript
            let attachments = await conversation.turnAttachmentPayloads(in: location)
            return try await repository.runAgentTurn(message: readOnlyNote + message, history: history, choice: choice,
                                              apiKey: key, sensitiveUnlocked: true, thinking: thinking,
                                              draft: draftRoot, transcript: transcript,
                                              conversationID: conversationID, attachments: attachments,
                                              usesMemory: usesMemory, contextWindow: contextWindow,
                                              maxOutputTokens: maxOutputTokens, disabledSkills: disabledSkills,
                                              appSettings: appSettings,
                                              onStep: report)
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    /// For UI tests of the running turn (`LEDGER_TEST_AGENT_LIVE=stage`):
    /// an invented turn sends its events up to `stage`, then holds there
    /// until stopped (7 ends by itself). 0 is still connecting; 1 thinking; 2 a call running;
    /// 3 the reply streaming after a finished round; 4 compacting too; 5,
    /// after all that, a second round and a reply streamed in over seconds.
    nonisolated private static func testLiveTurn(stage: Int, report: @escaping LedgerAgentSteps.Handler)
        async throws -> LedgerAgentTurnResponse {
        func live(_ event: LedgerAgentLiveEvent) { report(.live(event)) }
        func call(_ id: String, _ ms: Int? = nil, _ preview: String? = nil) -> LedgerAgentToolCall {
            .init(name: "bash", isError: false, callId: id, durationMs: ms, preview: preview)
        }
        report(.startingLoop)
        if stage >= 1 {
            report(.init(kind: .model))
            live(.thinkingDelta("用户问上个月花了多少，先按分类汇总十一月的支出。"))
        }
        if stage >= 2 {
            live(.thinkingEnd(durationMs: 1200, redacted: false))
            live(.toolStart(call("t0")))
        }
        if stage >= 3 {
            live(.toolEnd(call("t0", 1800, "Expenses:Food 2310.00 CNY")))
            live(.thinkingDelta("再看一下交通里的打车和地铁。"))
            live(.thinkingEnd(durationMs: 800, redacted: false))
            live(.toolStart(call("g1")))
            live(.toolEnd(call("g1", 300, "11-01 120.00")))
            live(.toolStart(call("g2")))
            live(.toolEnd(call("g2", 280, "11-02 86.50")))
            live(.textDelta("上个月一共花了 ¥8,214.50。\n\n| 分类 | 金额 |\n|---|---|\n| 餐饮 | 2,310.00 |\n| 交通 | 420.00 |\n\n比十月"))
        }
        if stage >= 4 { live(.compactionStart) }
        // 5 streams a reply in, a few characters at a time, after a call.
        if stage == 5 {
            report(.init(kind: .model))
            for piece in ["先按分类", "汇总十一月", "的支出。"] {
                live(.thinkingDelta(piece))
                try await Task.sleep(for: .milliseconds(200))
            }
            live(.thinkingEnd(durationMs: 1200, redacted: false))
            live(.toolStart(call("t0")))
            try await Task.sleep(for: .seconds(1))
            live(.toolEnd(call("t0", 1800, "Expenses:Food 2310.00 CNY")))
            let reply = "上个月一共花了 ¥8,214.50，比十月少 6%。\n\n| 分类 | 金额 |\n|---|---|\n| 餐饮 | 2,310.00 |\n| 交通 | 420.00 |\n| 购物 | 1,880.00 |\n\n主要是餐饮和购物，交通比上个月少了一些。下个月可以留意一下外卖的次数，"
                + "周末的聚餐也占了不少。整体来看支出比较平稳，没有特别大的单笔开销。"
            var rest = Substring(reply)
            while !rest.isEmpty {
                live(.textDelta(String(rest.prefix(3))))
                rest = rest.dropFirst(3)
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        // 6: a long loop of rounds, each a streamed thought and a call, as a
        // turn that reads the ledger thirty times does, then a reply.
        if stage == 6 {
            let rounds = ProcessInfo.processInfo.environment["LEDGER_TEST_AGENT_LIVE_ROUNDS"].flatMap { Int($0) } ?? 30
            for round in 0..<rounds {
                report(.init(kind: .model))
                for piece in ["再看一下", "第 \(round + 1) 类", "支出的明细，", "按天汇总。"] {
                    live(.thinkingDelta(piece))
                    try await Task.sleep(for: .milliseconds(60))
                }
                live(.thinkingEnd(durationMs: 900, redacted: false))
                live(.toolStart(call("r\(round)")))
                try await Task.sleep(for: .milliseconds(400))
                live(.toolEnd(call("r\(round)", 400, String(repeating: "Expenses:Food 23.00 CNY\n", count: 8))))
            }
            var rest = Substring(String(repeating: "上个月一共花了 ¥8,214.50，比十月少 6%，主要是餐饮和购物。", count: 12))
            while !rest.isEmpty {
                live(.textDelta(String(rest.prefix(3))))
                rest = rest.dropFirst(3)
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        // 7 ends after a few seconds with an artifact, long enough for the
        // test to send the app away first.
        if stage == 7 {
            try await Task.sleep(for: .seconds(5))
            return .init(ok: true, reply: "做好了：\n\n```artifact\n"
                + #"{"id":"test-spending","title":"测试看板","summary":"十一月支出","blocks":[{"type":"stats","items":[{"label":"支出","value":8214.5}]}]}"#
                + "\n```")
        }
        try await Task.sleep(for: .seconds(3600))
        return .init(ok: false, cancelled: true)
    }
    #endif

    // MARK: Versions

    /// Regenerates, edits or switches; asks first when written answers or an
    /// unreviewed draft would be replaced. Nothing is ever written here.
    func perform(_ action: LedgerAgentBranchAction, confirmed: Bool = false) {
        let result: LedgerAgentBranchResult
        switch action {
        case let .regenerate(id):
            guard let reporting = turnReporting() else { return }
            result = conversation.regenerate(id, confirmed: confirmed, reporting: reporting)
        case let .edit(id, text):
            guard let reporting = turnReporting() else { return }
            result = conversation.editAndResend(id, newText: text, confirmed: confirmed, reporting: reporting)
        case let .switchVersion(id, direction):
            result = conversation.switchBranch(id, direction: direction, confirmed: confirmed)
        case let .latestAnswer(id):
            result = conversation.showLatestAnswer(of: id, confirmed: confirmed)
        }
        switch result {
        case let .needsConfirmation(warning):
            let confirmation = LedgerAgentBranchConfirmation(action: action, warning: warning)
            confirming = confirmation
            present(.confirm(confirmation))
        case .started:
            if case .edit = action {
                finishEditing()
                composerSent()
            }
        case .refused: break
        }
    }

    /// Puts the question in the composer; sending sends it as another
    /// version of that question.
    func startEditing(_ message: LedgerAgentMessage) {
        guard canStartVersion else { return }
        if editing == nil { draftBeforeEdit = draft }
        editing = message.id
        draft = message.text
        setFieldFocus(true)
    }

    /// Puts a request to change an artifact in the composer, for the user
    /// to say what to change.
    func revise(_ artifact: LedgerAgentArtifactSpec) {
        cancelEditing()
        draft = artifact.revisionPrompt
        setFieldFocus(true)
    }

    /// Leaves the edit and gives the composer back what it held.
    func cancelEditing() {
        guard editing != nil else { return }
        editing = nil
        draft = draftBeforeEdit
        draftBeforeEdit = ""
    }

    private func finishEditing() {
        editing = nil
        draft = draftBeforeEdit
        draftBeforeEdit = ""
    }

    func copy(_ text: String) {
        UIPasteboard.general.string = text
        copies += 1
    }

    /// Opens a file sent with a question in Quick Look, from the conversation's
    /// own copy, so PDFs, spreadsheets, CSV and images can be checked.
    func previewAttachment(named name: String) {
        guard let repository = session.localRepository, session.phase == .ready, !session.privacyShielded else { return }
        let directory = repository.workspace.agentAttachmentLocation(id: conversation.id)
        let url = LedgerAgentAttachments.previewURL(named: name, in: conversation.attachments, directory: directory)
        presentAttachmentPreview(url, title: name)
    }

    /// The stored copy a sent question names, when it is still in the conversation.
    func attachment(named name: String) -> LedgerAgentAttachment? {
        conversation.attachments.last(where: { $0.name == name })
    }

    /// The local image a sent question draws inline, if it is on this device.
    func attachmentThumbnailURL(named name: String) -> URL? {
        guard let repository = session.localRepository else { return nil }
        let directory = repository.workspace.agentAttachmentLocation(id: conversation.id)
        return LedgerAgentAttachments.thumbnailURL(named: name, in: conversation.attachments, directory: directory)
    }

    /// Opens a file staged for the next question in Quick Look.
    func previewAttachment(_ attachment: LedgerAgentAttachment) {
        guard let repository = session.localRepository, session.phase == .ready, !session.privacyShielded else { return }
        let directory = repository.workspace.agentAttachmentLocation(id: conversation.id)
        let url = LedgerAgentAttachments.previewURL(for: attachment, in: directory)
        presentAttachmentPreview(url, title: attachment.name)
    }

    private func presentAttachmentPreview(_ url: URL?, title: String) {
        guard let url else {
            present(.notice(title: String(localized: "无法预览附件"),
                            message: String(localized: "这个文件不在本机，可能还没有同步过来。")))
            return
        }
        present(.attachmentPreview(url, title: title))
    }

    /// VoiceOver hears that the answer landed while the user is on this
    /// screen; elsewhere the notification says so.
    func announceAnswer() {
        guard conversation.isOnScreen, sceneActive else { return }
        AccessibilityNotification.Announcement(String(localized: "回答好了")).post()
    }

    /// Undoes the change written after `message`. A reopened conversation
    /// has no editor until it asks something, so it gets one here.
    func undo(_ message: LedgerAgentMessage) {
        guard let repository = session.localRepository, !session.privacyShielded else { return }
        if conversation.editor == nil { conversation.editor = .live(repository) }
        conversation.undo(message)
    }

    /// Checks the Beancount draft in an answer against the ledger, the same way
    /// a pasted .bean file is, and shows the diff before anything is written.
    func previewDraft(in message: LedgerAgentMessage) {
        guard let text = LedgerAgentReplyText.beancountDraft(in: message.text),
              let repository = session.localRepository, session.phase == .ready, !session.privacyShielded else { return }
        Task {
            do {
                let prepared = try await repository.prepareBeanTransactions(text)
                guard session.currentLocalLedgerDescriptor?.id == repository.descriptor.id,
                      session.phase == .ready, !session.privacyShielded else {
                    await repository.discardPrepared(prepared)
                    return
                }
                present(.draftPreview(prepared))
            } catch {
                present(.notice(title: String(localized: "无法写入这段草稿"), message: error.localizedDescription))
            }
        }
    }

    /// A tap on 豆豆: one hop and a flower, then back to waiting.
    func cheerMascot() {
        guard !mascotCheer else { return }
        mascotCheer = true
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            mascotCheer = false
        }
    }

    // MARK: Suggestions and recap

    func refreshStarters(force: Bool = false) {
        // Hidden recommendations are not fetched either: this is the only
        // path that spends a model call on the starters.
        guard settings.suggestions, settings.assists, settings.hasKey, let repository = session.localRepository,
              !session.privacyShielded, let key = try? settings.apiKey() else { return }
        let choice = settings.choice, usesMemory = settings.usesMemory
        let recent = sessions.recentQuestions()
        let workspace = repository.workspace
        let source = LedgerAgentStarters.Source(
            load: { await workspace.agentStarters().flatMap { try? LedgerAgentAssistCoding.decoder.decode(LedgerAgentStarterCache.self, from: $0) } },
            save: { cache in
                guard let data = try? LedgerAgentAssistCoding.encoder.encode(cache) else { return }
                try? await workspace.saveAgentStarters(data)
            },
            state: { await repository.agentStarterState() },
            fetch: { try await repository.agentStarterSuggestions(choice: choice, apiKey: key, recent: recent, usesMemory: usesMemory) })
        starters.refresh(ledger: repository.descriptor.id, source: source, force: force)
    }

    /// Takes a suggestion away and keeps later ones off its kind of question.
    /// Asks for new ones once none is left.
    func dislikeStarter(_ suggestion: String) {
        guard let workspace = session.localRepository?.workspace else { return }
        starters.remove(suggestion)
        Task {
            try? await workspace.dislikeAgentStarter(suggestion)
            if starters.suggestions.isEmpty { refreshStarters(force: true) }
        }
    }

    func predictNext() {
        // Only the composer's ghost reads the prediction, so it follows the
        // same switch: no ghost, no request.
        guard settings.suggestions, settings.assists, settings.hasKey, let repository = session.localRepository,
              let key = try? settings.apiKey() else { return }
        let choice = settings.choice, usesMemory = settings.usesMemory
        conversation.predictNext { history in
            try await repository.agentNextSuggestions(history: history, choice: choice, apiKey: key, usesMemory: usesMemory)
        }
    }

    /// Names the conversation once it has two answers, when the user allows
    /// the extra requests and is not hiding amounts. An unnamed conversation
    /// keeps its first question as its name.
    func nameSession() {
        guard settings.assists, settings.hasKey, !session.privacyShielded, conversation.generatedTitle == nil,
              let repository = session.localRepository, let key = try? settings.apiKey() else { return }
        let choice = settings.choice
        conversation.nameSession { history in
            try await repository.agentSessionTitle(history: history, choice: choice, apiKey: key)
        }
    }

    /// Recaps on its own only when the recap would add something and the
    /// user allows the extra requests.
    func recapIfWanted() {
        guard settings.assists, conversation.wantsRecap, !session.privacyShielded else { return }
        summarize()
    }

    func summarize() {
        guard settings.hasKey, let repository = session.localRepository, let key = try? settings.apiKey() else { return }
        let choice = settings.choice
        conversation.summarize { history in
            try await repository.agentRecap(history: history, choice: choice, apiKey: key)
        }
    }

    /// Asks the model for a new name for this conversation; one the user
    /// typed gives way to it, since they asked for it.
    func retitle() {
        guard settings.hasKey, !session.privacyShielded,
              let repository = session.localRepository, let key = try? settings.apiKey() else { return }
        let choice = settings.choice, id = conversation.id
        let conversation = conversation
        let title: LedgerAgentConversation.Assist<String> = { history in
            try await repository.agentSessionTitle(history: history, choice: choice, apiKey: key)
        }
        Task {
            let name = await conversation.retitle(using: title)
            if name != nil {
                if sessions.customTitle(of: id) != nil { sessions.rename(id, to: "") }
                LedgerFeedback.success()
            } else {
                LedgerFeedback.error()
            }
        }
    }

    // MARK: Voice

    /// How long the field must stay down to be a hold rather than a tap. The
    /// recording began on touch-down; this is when it shows and is felt.
    private static let fieldHoldDelay: Duration = .milliseconds(200)
    private static let uiTesting = ProcessInfo.processInfo.arguments.contains("--local-ui-testing")
    /// How long the button must stay down to be a hold rather than a tap.
    private static let voiceHoldDelay: Duration = .milliseconds(300)

    /// A finger travelled over the resting field: a swipe, not a press.
    func fieldPressMoved() {
        guard fieldPress?.held == false, fieldPress?.moved == false else { return }
        fieldPress?.moved = true
        // A swipe across the field: drop the early recording.
        if voiceMode == .fieldPressing { cancelVoice() }
    }

    func fieldPressBegan() {
        let press = FieldPress()
        fieldPress = press
        // Open the microphone at once, unless that would ask for a
        // permission: a tap on the field must never raise the system's sheet.
        let early = LedgerAgentVoiceRecorder.isAuthorized
        if early { startVoice(mode: .fieldPressing) }
        Task {
            try? await Task.sleep(for: Self.fieldHoldDelay)
            guard fieldPress?.id == press.id, fieldPress?.moved == false else { return }
            if early {
                guard voiceMode == .fieldPressing, voice.isActive else { return }
                fieldPress?.held = true
                voiceMode = .fieldHold
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } else {
                guard !voice.isActive, !conversation.isRunning, !sessions.busyElsewhere else { return }
                // UI tests: a tap on a loaded runner can outlast the delay,
                // and the permission sheet it would raise covers the screen.
                guard !Self.uiTesting else { return }
                fieldPress?.held = true
                startVoice(mode: .fieldHold)
            }
        }
    }

    /// The finger lifted, or the system took the touch away.
    func fieldPressEnded() {
        guard let press = fieldPress else { return }
        fieldPress = nil
        if voiceMode == .fieldHold {
            Task { await commitVoice() }
            return
        }
        if voiceMode == .fieldPressing {
            // A tap: nothing was meant to be recorded, nor to fail.
            cancelVoice()
            voice.dismissFailure()
        }
        if !press.held, !press.moved { setFieldFocus(true) }
    }

    func voicePressBegan() {
        guard voicePress == nil, !voice.isActive, !sessions.busyElsewhere else { return }
        voicePress = Date()
        startVoice(mode: .pressing)
        Task {
            try? await Task.sleep(for: Self.voiceHoldDelay)
            if voicePress != nil, voiceMode == .pressing { voiceMode = .hold }
        }
    }

    func voicePressEnded() {
        guard voicePress != nil else { return }
        voicePress = nil
        switch voiceMode {
        case .hold: Task { await commitVoice() }
        case .pressing: voiceMode = .dock
        case .idle, .dock, .fieldPressing, .fieldHold: break
        }
    }

    func startVoice(mode: LedgerAgentVoiceMode) {
        guard !voice.isActive, !conversation.isRunning, !sessions.busyElsewhere else { return }
        voiceMode = mode
        voiceBase = draft
        setFieldFocus(false)
        // A hold on the field has nothing under the finger to show it took,
        // so it lands harder than the button's tap.
        switch mode {
        case .fieldPressing: break // felt only once it becomes a hold
        case .fieldHold: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        voice.start()
    }

    /// The recorder moved on: what the composer shows follows it.
    func voicePhaseChanged(_ phase: LedgerAgentVoiceRecorder.Phase) {
        switch phase {
        case .idle:
            voiceMode = .idle
            voicePress = nil
        case .recording:
            // The permission sheet took the finger away before it was
            // released: nobody is holding any more, so the recording stays.
            if voiceMode == .hold, voicePress == nil { voiceMode = .dock }
            if voiceMode == .fieldHold, fieldPress == nil {
                voiceMode = .dock
                draft = LedgerVoiceTranscript.merged(base: voiceBase, transcript: voice.transcript)
            }
        case .starting, .finishing:
            break
        }
    }

    /// The transcript grew: only a recording shown in the dock or the pill
    /// writes into the field; one the composer does not know about must never
    /// replace what is being typed. Held from the field, the words wait under
    /// the hold bar until the finger lifts, so the dock does not grow beneath it.
    func voiceTranscriptChanged(_ text: String) {
        if voice.isActive, voiceMode == .dock || voiceMode == .hold {
            draft = LedgerVoiceTranscript.merged(base: voiceBase, transcript: text)
        }
    }

    /// Stops recording and leaves the text in the field, after what was
    /// already there.
    func commitVoice() async {
        guard voice.isActive else { return }
        // A recording the composer never showed has no say over the field.
        guard voiceMode != .idle else {
            voice.cancel()
            return
        }
        let text = await voice.finish()
        draft = LedgerVoiceTranscript.merged(base: voiceBase, transcript: text)
        voiceMode = .idle
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func cancelVoice() {
        voice.cancel()
        draft = voiceBase
        voiceMode = .idle
    }

    /// 发送 while recording: what was said so far goes out as it stands.
    func sendOrStop() {
        if conversation.isRunning {
            conversation.stop()
        } else if voice.isActive {
            Task { await commitVoice(); submit() }
        } else {
            submit()
        }
    }

    // MARK: Attachments

    /// Whether a dragged item is a file the page takes as an attachment, or
    /// turns away by name: something with a file's path, an image, a type
    /// 「+」 offers, or anything named like a file. Text and links dragged
    /// from a page are left to the field.
    nonisolated static func isDroppableFile(_ provider: NSItemProvider) -> Bool {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        if types.contains(where: { $0.conforms(to: .fileURL) || $0.conforms(to: .image) }) { return true }
        if types.contains(where: { type in
            LedgerAgentAttachments.pickerTypes.contains { type.conforms(to: $0) } && !type.conforms(to: .plainText)
        }) {
            return true
        }
        let name = (provider.suggestedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && types.contains { $0.conforms(to: .data) && !$0.conforms(to: .url) }
    }

    /// Turns what another app is dragging into attachments, through the
    /// same copying as the files 「+」 picks. A drop carries a file (Finder,
    /// Files), a file's path, or image bytes (Photos, Safari); each is tried
    /// before an item is reported. Files of a kind the assistant cannot read
    /// are named in the composer's notice and the rest are still attached.
    func attachDropped(_ providers: [NSItemProvider]) {
        guard !providers.isEmpty else { return }
        guard !attaching else {
            attachError = String(localized: "正在添加附件，稍后再拖入。")
            return
        }
        Task { @MainActor in
            var picks: [LedgerAgentAttachPick] = []
            var copies: [URL] = []
            var unsupported: [String] = []
            var unreadable: [String] = []
            for (index, provider) in providers.enumerated() {
                switch await Self.droppedPick(of: provider, index: index) {
                case let .pick(pick, copy):
                    picks.append(pick)
                    if let copy { copies.append(copy) }
                case let .unsupported(name):
                    unsupported.append(name)
                case let .unreadable(name):
                    unreadable.append(name)
                }
            }
            // The copies made for the drop go once they are in the
            // conversation's folder.
            let made = copies
            let cleanUp: @MainActor () -> Void = {
                for copy in made { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
            }
            if picks.isEmpty {
                cleanUp()
            } else if attaching {
                cleanUp()
                attachError = String(localized: "正在添加附件，稍后再拖入。")
                return
            } else {
                attach(picks) { _ in cleanUp() }
            }
            var notes: [String] = []
            if !unsupported.isEmpty {
                notes.append(LedgerAgentAttachmentError.unsupported(unsupported.joined(separator: "、")).localizedDescription)
            }
            if !unreadable.isEmpty {
                notes.append(LedgerAgentAttachmentError.unreadable(unreadable.joined(separator: "、")).localizedDescription)
            }
            if !notes.isEmpty { attachError = notes.joined(separator: "\n") }
        }
    }

    private enum DroppedItem {
        /// What to attach, and the copy made for it, if any.
        case pick(LedgerAgentAttachPick, copy: URL?)
        case unsupported(String)
        case unreadable(String)
    }

    private static func droppedPick(of provider: NSItemProvider, index: Int) async -> DroppedItem {
        let fallbackName = provider.suggestedName ?? String(localized: "第 \(index + 1) 个文件")
        // A file of a type 「+」 offers, copied out of the drop under its name.
        if let type = provider.registeredTypeIdentifiers.first(where: { identifier in
            guard let type = UTType(identifier) else { return false }
            return LedgerAgentAttachments.pickerTypes.contains { type.conforms(to: $0) }
        }), let copy = await droppedFileCopy(of: provider, type: type) {
            if LedgerAgentAttachments.kind(of: copy.lastPathComponent) != nil { return .pick(.file(copy), copy: copy) }
            try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
        }
        if let url = await droppedFileURL(of: provider) {
            guard LedgerAgentAttachments.kind(of: url.lastPathComponent) != nil else {
                return .unsupported(url.lastPathComponent)
            }
            return .pick(.file(url), copy: nil)
        }
        if let data = await droppedImageData(of: provider) {
            return .pick(.imageData(data, suggestedName: droppedName(of: provider, index: index)), copy: nil)
        }
        // A file of another kind (a Word document, an archive): named in the
        // notice, with what can be uploaded.
        if let name = provider.suggestedName, !name.isEmpty,
           provider.registeredTypeIdentifiers.contains(where: { UTType($0)?.conforms(to: .data) == true }) {
            let ext = provider.registeredTypeIdentifiers.lazy.compactMap { UTType($0)?.preferredFilenameExtension }.first
            let shown = (name as NSString).pathExtension.isEmpty ? name + (ext.map { "." + $0 } ?? "") : name
            return .unsupported(shown)
        }
        return .unreadable(fallbackName)
    }

    /// A dropped file of `type`, copied to a folder of its own in the
    /// temporary directory (the drop's own copy goes when the load returns),
    /// under the name the file had, with the extension its type implies.
    private static func droppedFileCopy(of provider: NSItemProvider, type: String) async -> URL? {
        let suggested = provider.suggestedName
        return await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let manager = FileManager.default
                let folder = manager.temporaryDirectory
                    .appendingPathComponent("ledger-agent-drops", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                do {
                    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                    let name = droppedFileName(loaded: url.lastPathComponent, suggested: suggested, type: type)
                    let copy = folder.appendingPathComponent(name)
                    try manager.copyItem(at: url, to: copy)
                    continuation.resume(returning: copy)
                } catch {
                    try? manager.removeItem(at: folder)
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// The name the file had where it came from: the loaded copy's, when it
    /// names a kind the assistant reads, else the source's suggested name
    /// with the type's extension.
    nonisolated static func droppedFileName(loaded: String, suggested: String?, type: String) -> String {
        if LedgerAgentAttachments.kind(of: loaded) != nil { return loaded }
        let ext = UTType(type)?.preferredFilenameExtension
        var base = (suggested ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = (loaded as NSString).deletingPathExtension }
        if base.isEmpty { base = "file" }
        base = base.replacingOccurrences(of: "/", with: "_")
        if let ext, LedgerAgentAttachments.kind(of: base) == nil { return base + "." + ext }
        return base
    }

    private static func droppedFileURL(of provider: NSItemProvider) async -> URL? {
        guard let identifier = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .fileURL) == true
        }) else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            provider.loadItem(forTypeIdentifier: identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func droppedImageData(of provider: NSItemProvider) async -> Data? {
        guard let identifier = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .image) == true
        }) else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            _ = provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    /// A dropped image keeps the name the source app gave it, plus the
    /// extension its type implies, so the attachment chip reads like the file.
    private static func droppedName(of provider: NSItemProvider, index: Int) -> String {
        let type = provider.registeredTypeIdentifiers
            .compactMap { UTType($0) }
            .first { $0.conforms(to: .image) }
        let ext = type?.preferredFilenameExtension ?? "jpg"
        let base = (provider.suggestedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { return String(localized: "拖入的图片") + " \(index + 1)." + ext }
        return (base as NSString).pathExtension.isEmpty ? base + "." + ext : base
    }

    /// Copies the picked files into the conversation's attachment folder one
    /// by one, so each gets the next id, and reads PDFs and images on the way.
    /// `completion` runs once the copying ends, after `attaching` is false
    /// again, with whether every file was attached.
    func attach(_ picks: [LedgerAgentAttachPick], completion: (@MainActor (Bool) -> Void)? = nil) {
        guard !attaching else { return }
        guard let repository = session.localRepository else {
            attachError = String(localized: "账本还没打开，暂时不能添加附件。")
            return
        }
        let conversation = conversation
        let workspace = repository.workspace
        attaching = true
        attachError = nil
        Task { @MainActor in
            var attachedAll = false
            // Defers run last first: `attaching` is cleared before the
            // completion, so a question it sends is not refused as busy.
            defer { completion?(attachedAll) }
            defer { attaching = false }
            do {
                let directory = try await workspace.agentAttachmentDirectory(id: conversation.id)
                for pick in picks {
                    guard conversation.canAttach else { throw LedgerAgentAttachmentError.tooMany }
                    let id = LedgerAgentAttachments.nextID(after: conversation.allAttachments)
                    let attachment: LedgerAgentAttachment
                    switch pick {
                    case let .file(url):
                        attachment = try await LedgerAgentAttachments.importFile(at: url, id: id, into: directory)
                    case let .photo(provider, position):
                        guard let data = await Self.droppedImageData(of: provider) else {
                            throw LedgerAgentAttachmentError.unreadable(String(localized: "照片没有可读取的数据"))
                        }
                        let ext = provider.registeredTypeIdentifiers
                            .compactMap { UTType($0) }.first { $0.conforms(to: .image) }?
                            .preferredFilenameExtension ?? "jpg"
                        let name = String(localized: "图片\(position + 1)") + "." + ext
                        attachment = try await LedgerAgentAttachments.importImage(data, name: name, id: id, into: directory)
                    case let .imageData(data, suggestedName):
                        attachment = try await LedgerAgentAttachments
                            .importImage(data, name: suggestedName, id: id, into: directory)
                    case let .inbox(item):
                        guard let kind = LedgerAgentAttachments.kind(of: item.name) else {
                            throw LedgerAgentAttachmentError.unsupported(item.name)
                        }
                        let data = try LedgerSharedImportInbox.appInbox().read(item)
                        attachment = try await LedgerAgentAttachments.store(data, name: item.name, kind: kind, id: id, into: directory)
                    case let .shared(item):
                        guard let kind = LedgerAgentAttachments.kind(of: item.name) else {
                            throw LedgerAgentAttachmentError.unsupported(item.name)
                        }
                        let data = try await Task.detached(priority: .userInitiated) {
                            try LedgerSharedImportInbox.appInbox(.agent).read(item)
                        }.value
                        attachment = try await LedgerAgentAttachments.store(data, name: item.name, kind: kind, id: id, into: directory)
                    }
                    conversation.stage(attachment)
                }
                try? await workspace.protectAgentAttachments(id: conversation.id)
                attachedAll = true
            } catch {
                attachError = error.localizedDescription
            }
        }
    }
}
#endif
