import Foundation

/// One conversation as it is saved in the ledger's runtime directory.
struct LedgerAgentSavedConversation: Codable, Equatable, Identifiable, Sendable {
    struct Message: Codable, Equatable, Sendable {
        /// Absent in saves before version 2; those messages get ids derived
        /// from the conversation and their place when loaded.
        var id: UUID? = nil
        let role: String
        let text: String
        var toolCalls: [LedgerAgentToolCall] = []
        var duration: TimeInterval? = nil
        /// Names of the files sent with a question; absent in older saves.
        var attachments: [String]? = nil
        /// The turn behind an answer changed memory.md; absent when not.
        var memory: Bool? = nil
        /// The choices a reply asked the user to pick from.
        var ask: LedgerAgentAsk? = nil
        /// The change written to the ledger after a reply.
        var write: LedgerAgentWriteRecord? = nil
        /// The reasoning, text and tool calls behind a reply, in order; absent
        /// in older saves. `text` stays the reply alone, which is all the
        /// native history tools read back.
        var steps: [LedgerAgentStepRecord]? = nil
        /// The user stopped the reply part way; absent when not.
        var stopped: Bool? = nil
        var usage: LedgerAgentUsage? = nil
        /// The turn summarized older turns first; absent when not.
        var compacted: Bool? = nil
        /// The conversation's transcript never took this turn in (a stop that
        /// did not settle); absent when it did.
        var outsideTranscript: Bool? = nil
        /// The App settings the answer changed, and what they were before;
        /// absent in older saves and when it changed none.
        var settings: LedgerAgentAppSettingsChange? = nil
    }

    /// A message off the active path: another answer to a question, another
    /// version of a question, or what followed one. `index` is its place
    /// among its parent's children, so versions keep their order.
    struct Branch: Codable, Equatable, Sendable {
        var parent: UUID?
        var index: Int
        var message: Message
    }

    /// 2 adds message ids, `branches` and `activeLeaf`. `messages` is still
    /// the conversation on screen, which is all a version 1 reader needs.
    var version = 1
    let id: UUID
    let createdAt: Date
    var updatedAt: Date
    var messages: [Message]
    /// The conversation had a change on its card, or possibly in its draft,
    /// that was never written when it was last saved.
    var unwrittenChange = false
    /// The files attached to the conversation; absent in older saves.
    var attachments: [LedgerAgentAttachment]? = nil
    /// The recap at the bottom of the conversation, if one was written.
    var recap: LedgerAgentRecap? = nil
    /// The name the model gave the conversation; absent in older saves, which
    /// are still named by their first question.
    var generatedTitle: String? = nil
    /// The name the user gave the conversation; it wins over the model's.
    /// Absent in older saves and until the user renames it.
    var customTitle: String? = nil
    /// When the user pinned the conversation to the top of the history;
    /// pinned conversations are never pruned.
    var pinnedAt: Date? = nil
    /// The other versions of the conversation; absent when there are none.
    var branches: [Branch]? = nil
    /// The last message of the version on screen, which `messages` ends on.
    var activeLeaf: UUID? = nil
    /// When the latest question was asked, which orders the history; absent
    /// in older saves. `updatedAt` moves on every save (opening another
    /// conversation, an answer settling in the background), which is what
    /// sync needs but made rows jump while the user picked one.
    var activeAt: Date? = nil

    /// When the conversation was last used, for the history's order.
    var lastActive: Date { activeAt ?? updatedAt }

    /// The history's order: last used first, ties by creation then id, so
    /// equal times never swap rows between updates.
    static func newerFirst(_ a: Self, _ b: Self) -> Bool {
        if a.lastActive != b.lastActive { return a.lastActive > b.lastActive }
        if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
        return a.id.uuidString > b.id.uuidString
    }

    /// The user's name, the model's, or the first question.
    var title: String {
        Self.title(custom: customTitle, generated: generatedTitle,
                   question: messages.first { $0.role == LedgerAgentMessage.Role.user.rawValue }?.text)
    }

    /// How a conversation is named, saved or still on screen.
    static func title(custom: String?, generated: String?, question: String?) -> String {
        for name in [custom, generated] {
            if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return oneLine(name)
            }
        }
        return oneLine(question ?? "")
    }

    /// The conversation as plain text for sharing: its name, then each
    /// question and answer with the names of the files sent along. The reads
    /// behind an answer are left out.
    func plainTextExport() -> String {
        var blocks = [title]
        for message in messages {
            switch LedgerAgentMessage.Role(rawValue: message.role) {
            case .user:
                var block = String(localized: "问：") + message.text
                if let files = message.attachments, !files.isEmpty {
                    block += "\n" + String(localized: "附件：") + files.joined(separator: "、")
                }
                blocks.append(block)
            case .assistant:
                blocks.append(String(localized: "答：") + message.text)
            case nil:
                continue
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    /// The last reply, as one plain line.
    var summary: String {
        guard let reply = messages.last(where: { $0.role == LedgerAgentMessage.Role.assistant.rawValue })?.text else {
            return String(localized: "还没有回答")
        }
        return Self.oneLine(reply.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: ""))
    }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return title.localizedCaseInsensitiveContains(query)
            || messages.contains { $0.text.localizedCaseInsensitiveContains(query) }
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#>-*| ").union(.whitespaces)) }
            .filter { !$0.isEmpty && !$0.allSatisfy { "-:| ".contains($0) } }
            .joined(separator: " ")
    }
}

/// Files shared to Pilot from another app, oldest first, with what the
/// user asked for in the share sheet.
struct LedgerAgentSharedDelivery: Equatable, Identifiable, Sendable {
    let id = UUID()
    let items: [LedgerSharedImportInbox.Item]

    init(items: [LedgerSharedImportInbox.Item]) {
        self.items = items.sorted { $0.createdAt < $1.createdAt }
    }

    /// The requests typed with the files; two shares asking the same thing
    /// ask it once.
    var note: String? {
        var notes: [String] = []
        for note in items.compactMap(\.note) where !notes.contains(note) { notes.append(note) }
        return notes.isEmpty ? nil : notes.joined(separator: "\n\n")
    }
}

/// One section of the history list: the pinned conversations, newest pin
/// first, then the rest by when they were last used, newest first.
struct LedgerAgentHistoryGroup: Equatable, Identifiable, Sendable {
    enum Kind: CaseIterable, Sendable {
        case pinned, today, yesterday, week, month, earlier
    }

    let kind: Kind
    let items: [LedgerAgentSavedConversation]
    var id: Kind { kind }

    var title: String {
        switch kind {
        case .pinned: String(localized: "置顶")
        case .today: String(localized: "今天")
        case .yesterday: String(localized: "昨天")
        case .week: String(localized: "过去 7 天")
        case .month: String(localized: "本月")
        case .earlier: String(localized: "更早")
        }
    }

    /// Empty sections are left out.
    static func grouping(_ items: [LedgerAgentSavedConversation], now: Date = Date(),
                         calendar: Calendar = .current) -> [Self] {
        let today = calendar.startOfDay(for: now)
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        var byKind: [Kind: [LedgerAgentSavedConversation]] = [:]
        for item in items {
            let kind: Kind
            if item.pinnedAt != nil { kind = .pinned }
            else if calendar.isDate(item.lastActive, inSameDayAs: now) { kind = .today }
            else if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                    calendar.isDate(item.lastActive, inSameDayAs: yesterday) { kind = .yesterday }
            else if item.lastActive >= weekAgo { kind = .week }
            else if calendar.isDate(item.lastActive, equalTo: now, toGranularity: .month) { kind = .month }
            else { kind = .earlier }
            byKind[kind, default: []].append(item)
        }
        byKind[.pinned]?.sort { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
        for kind in Kind.allCases where kind != .pinned {
            byKind[kind]?.sort(by: LedgerAgentSavedConversation.newerFirst)
        }
        return Kind.allCases.compactMap { kind in byKind[kind].map { Self(kind: kind, items: $0) } }
    }
}

/// The Pilot conversations of the open ledger: the one on screen, those kept
/// alive after the user moved on, and the saved history.
///
/// Moving to another conversation does not stop a running turn, nor drop a
/// change still waiting to be written: that conversation stays alive in
/// `backgrounds`, with its draft, until the user comes back to it. At most
/// `maximumRunning` turns run at once. A conversation is saved whenever a
/// turn, a write or a discard settles. Drafts live only while the app runs,
/// so a change not written by then is lost and the saved copy says so.
@MainActor
final class LedgerAgentSessions: ObservableObject {
    static let shared = LedgerAgentSessions()
    /// Conversations kept; the oldest beyond this are deleted.
    static let limit = 200
    /// Turns that may run at once, the one on screen included.
    static let maximumRunning = 3
    /// Conversations off screen kept alive once they stopped running; the
    /// saved copy stands in for those beyond it.
    static let maximumIdle = 8

    /// Reads and writes saved conversations; the ledger's workspace in the
    /// app, memory in tests.
    struct Storage: Sendable {
        var save: @Sendable (UUID, Data) async throws -> Void
        var load: @Sendable () async -> [Data]
        var remove: @Sendable (UUID) async -> Void
        var removeAll: @Sendable () async -> Void
        /// The model-facing transcript, stored apart from the record so the
        /// history list stays small; `remove` drops it too.
        var saveTranscript: @Sendable (UUID, Data) async throws -> Void = { _, _ in }
        var loadTranscript: @Sendable (UUID) async -> Data? = { _ in nil }
        /// The transcript of a version not on screen, by the conversation and
        /// the version's last message; `remove` drops these too.
        var saveBranchTranscript: @Sendable (UUID, UUID, Data) async throws -> Void = { _, _, _ in }
        var loadBranchTranscript: @Sendable (UUID, UUID) async -> Data? = { _, _ in nil }
        /// Drops a conversation's version transcripts except these.
        var pruneBranchTranscripts: @Sendable (UUID, Set<UUID>) async -> Void = { _, _ in }
        /// Drops attachment files of conversations other than these.
        var sweepAttachments: @Sendable (Set<UUID>) async -> Void = { _ in }
        /// The ledger's artifacts, by id; see `LedgerAgentArtifactRecord`.
        var loadArtifact: @Sendable (String) async -> Data? = { _ in nil }
        var saveArtifact: @Sendable (String, Data) async throws -> Void = { _, _ in }
        /// The ledger's draft editor, for carrying a scheduled task's draft
        /// into a conversation reopened from the history.
        var editor: LedgerAgentEditor? = nil
    }

    @Published private(set) var current: LedgerAgentConversation
    /// Last used first (`LedgerAgentSavedConversation.newerFirst`).
    @Published private(set) var saved: [LedgerAgentSavedConversation] = []
    /// The conversations the user moved away from while they were answering
    /// or held a change not written yet, in the order they were left.
    @Published private(set) var backgrounds: [LedgerAgentConversation] = []
    /// A question from Siri or a shortcut for the conversation on screen to
    /// send once it can.
    @Published var queuedQuestion: String?
    /// Files the share sheet sent to Pilot, for the conversation on screen
    /// to attach once it can.
    @Published var queuedShare: LedgerAgentSharedDelivery?
    /// Shared files already handed to a conversation. They stay in their
    /// inbox until attached, and the app coming back to the front meanwhile
    /// must not hand them over twice.
    var takenShares: Set<UUID> = []
    /// The greeting AI 开账 left for the next conversation it opens, until the
    /// assistant screen takes it.
    @Published var pendingOpening: LedgerAgentOpening?
    /// The ledger that greeting was written for; one written for another
    /// ledger is dropped when that one is bound instead of opening here.
    var pendingOpeningLedger: UUID?
    private var ledgerID: UUID?
    /// The ledger whose history this is.
    var boundLedger: UUID? { ledgerID }
    private var storage: Storage?
    private var loading: Task<Void, Never>?
    /// The latest storage write; see `enqueueWrite`.
    private var lastWrite: Task<Void, Never>?
    /// What the composer held when the user left each conversation; kept
    /// only while the app runs.
    private var unsent: [UUID: String] = [:]

    init() {
        current = LedgerAgentConversation()
        wire(current)
    }

    /// Questions asked lately, newest first, so suggestions do not repeat
    /// them.
    func recentQuestions(limit: Int = 12) -> [String] {
        var seen = Set<String>()
        var questions: [String] = []
        let asked = live.flatMap { $0.messages.filter { $0.role == .user }.map(\.text).reversed() }
        let stored = saved.flatMap { $0.messages.filter { $0.role == LedgerAgentMessage.Role.user.rawValue }.map(\.text).reversed() }
        for question in asked + stored where seen.insert(question).inserted {
            questions.append(question)
            if questions.count == limit { break }
        }
        return questions
    }

    /// The conversation on screen, then the ones kept alive behind it.
    var live: [LedgerAgentConversation] { [current] + backgrounds }

    /// The conversations answering now.
    var running: Set<UUID> { Set(live.filter(\.isRunning).map(\.id)) }

    /// Another turn may start, in a conversation of its own.
    var hasRoom: Bool { running.count < Self.maximumRunning }

    /// As many other conversations are answering as may run at once, so the
    /// one on screen cannot ask.
    var busyElsewhere: Bool { backgrounds.filter(\.isRunning).count >= Self.maximumRunning }

    /// What the header calls a live conversation, the way the history will.
    func title(of conversation: LedgerAgentConversation) -> String {
        LedgerAgentSavedConversation.title(
            custom: saved.first { $0.id == conversation.id }?.customTitle, generated: conversation.generatedTitle,
            question: conversation.messages.first { $0.role == .user }?.text)
    }

    /// The name the user gave a conversation, if any.
    func customTitle(of id: UUID) -> String? {
        saved.first { $0.id == id }?.customTitle
    }

    /// Names a conversation; an empty name gives it back the model's name or
    /// its first question.
    func rename(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updateRecord(id) { $0.customTitle = name.isEmpty ? nil : name }
    }

    /// Names a conversation from the rename field, which opens holding the
    /// name `shown`. Saving that name untouched keeps an automatic name
    /// automatic, so the model's name can still replace the first question.
    func rename(_ id: UUID, to name: String, shown: String) {
        let unchanged = name.trimmingCharacters(in: .whitespacesAndNewlines)
            == shown.trimmingCharacters(in: .whitespacesAndNewlines)
        if unchanged, customTitle(of: id) == nil { return }
        rename(id, to: name)
    }

    func setPinned(_ id: UUID, _ pinned: Bool) {
        updateRecord(id) { record in
            if pinned != (record.pinnedAt != nil) { record.pinnedAt = pinned ? Date() : nil }
        }
    }

    func unsentText(for id: UUID) -> String { unsent[id] ?? "" }

    func setUnsentText(_ text: String, for id: UUID) {
        unsent[id] = text.isEmpty ? nil : text
    }

    /// Switches to the history of the ledger on screen; another ledger drops
    /// every live conversation.
    func bind(ledger id: UUID, storage: Storage) {
        guard ledgerID != id else { return }
        if ledgerID != nil {
            for conversation in backgrounds { conversation.reset() }
            backgrounds = []
            current.reset()
            current = LedgerAgentConversation()
            // A greeting belongs to the ledger it was written for; AI 开账
            // leaves it for the ledger it just made, so the bind that follows
            // its creation keeps it.
            if pendingOpeningLedger != nil, pendingOpeningLedger != id {
                pendingOpening = nil
                pendingOpeningLedger = nil
            }
            wire(current)
        }
        ledgerID = id
        self.storage = storage
        saved = []
        unsent = [:]
        loading = Task { [weak self] in
            let records = await Self.decodeOffMain(await storage.load())
            guard let self, self.ledgerID == id else { return }
            self.merge(records)
            #if DEBUG && targetEnvironment(simulator)
            if records.isEmpty { await self.seedTestHistory(storage) }
            #endif
            let keep = Set(records.map(\.id) + self.live.map(\.id))
            await storage.sweepAttachments(keep)
        }
    }

    /// Reads the history again after a sync brought in conversations from
    /// the folder or removed ones deleted elsewhere. The ones still live
    /// stay as they are.
    func reloadSaved() {
        guard let id = ledgerID, let storage else { return }
        Task { [weak self] in
            let records = await Self.decodeOffMain(await storage.load())
            guard let self, self.ledgerID == id else { return }
            let live = Set(self.live.map(\.id))
            let kept = self.saved.filter { live.contains($0.id) }
            self.saved = []
            self.merge(kept + records)
        }
    }

    func startNew() {
        guard !current.messages.isEmpty || current.isRunning || current.pending != nil else { return }
        show(LedgerAgentConversation())
    }

    /// Takes the greeting AI 开账 left when it created the ledger, now that its
    /// ledger is bound: the new conversation opens with it, and a tap on one
    /// of its steps is the first question. It waits while no turn may start.
    func takeOpening() {
        guard let opening = pendingOpening, pendingOpeningLedger == nil || pendingOpeningLedger == ledgerID,
              hasRoom else { return }
        pendingOpening = nil
        pendingOpeningLedger = nil
        let next = LedgerAgentConversation()
        next.greet(opening)
        show(next)
    }

    /// Shows a saved conversation.
    func open(_ id: UUID) {
        if id != current.id {
            if let kept = backgrounds.first(where: { $0.id == id }) {
                show(kept)
            } else {
                guard let record = saved.first(where: { $0.id == id }) else { return }
                let reopened = LedgerAgentConversation(restoring: record)
                show(reopened)
                #if DEBUG && targetEnvironment(simulator)
                if let kind = ProcessInfo.processInfo.environment["LEDGER_TEST_AGENT_PENDING"] { reopened.showTestPending(kind) }
                #endif
                // A transcript dropped with an unwritten change no longer
                // matches the ledger the model will read; the visible history
                // is enough.
                if !record.unwrittenChange, let storage {
                    Task { [weak reopened] in
                        guard let data = await storage.loadTranscript(id) else { return }
                        reopened?.adoptTranscript(String(decoding: data, as: UTF8.self))
                    }
                }
            }
        }
    }

    /// After a notification that a conversation in the background is done,
    /// show it: the one named, or the last one left that is not answering.
    func showBackground(_ id: UUID? = nil) {
        LedgerCrashLog.shared.record("Pilot：显示后台会话")
        if let id, id == current.id || live.contains(where: { $0.id == id }) || saved.contains(where: { $0.id == id }) {
            open(id)
            return
        }
        guard let done = backgrounds.last(where: { !$0.isRunning }) else { return }
        show(done)
    }

    /// A running conversation cannot be deleted; the one on screen is
    /// replaced by a new one.
    func delete(_ id: UUID) {
        guard backgrounds.first(where: { $0.id == id })?.isRunning != true else { return }
        if current.id == id {
            if current.isRunning { return }
            current.reset()
            current = LedgerAgentConversation()
            wire(current)
        }
        dropBackgrounds { $0.id == id }
        saved.removeAll { $0.id == id }
        unsent[id] = nil
        if let storage {
            enqueueWrite {
                await storage.remove(id)
                LedgerAgentCloudSync.shared.localChanged()
            }
        }
    }

    /// Deletes every saved conversation except those still answering.
    func deleteAll() {
        let keep = running
        if !current.isRunning {
            current.reset()
            current = LedgerAgentConversation()
            wire(current)
        }
        dropBackgrounds { !$0.isRunning }
        let removed = saved.filter { !keep.contains($0.id) }.map(\.id)
        saved.removeAll { !keep.contains($0.id) }
        unsent = unsent.filter { keep.contains($0.key) }
        guard let storage else { return }
        enqueueWrite {
            if keep.isEmpty { await storage.removeAll() } else { for id in removed { await storage.remove(id) } }
            LedgerAgentCloudSync.shared.localChanged()
        }
    }

    private func show(_ next: LedgerAgentConversation) {
        let previous = current
        save(previous)
        // The page stays where it is and shows the next one in its place.
        next.isOnScreen = previous.isOnScreen
        previous.isOnScreen = false
        backgrounds.removeAll { $0 === next }
        if previous.isRunning || previous.holdsUnwrittenChange {
            backgrounds.append(previous)
        } else {
            previous.reset()
        }
        current = next
        wire(next)
        trimIdle()
    }

    /// Lets go of the idle conversations beyond the limit: first those that
    /// only wait to be read, whose saved copy says it all, then the oldest.
    private func trimIdle() {
        let idle = backgrounds.filter { !$0.isRunning }
        guard idle.count > Self.maximumIdle else { return }
        let order = idle.filter { !$0.holdsUnwrittenChange } + idle.filter(\.holdsUnwrittenChange)
        let dropped = Set(order.prefix(idle.count - Self.maximumIdle).map(\.id))
        dropBackgrounds { dropped.contains($0.id) }
    }

    private func dropBackgrounds(where dropped: (LedgerAgentConversation) -> Bool) {
        let leaving = backgrounds.filter(dropped)
        guard !leaving.isEmpty else { return }
        backgrounds.removeAll(where: dropped)
        for conversation in leaving { conversation.reset() }
    }

    private func wire(_ conversation: LedgerAgentConversation) {
        conversation.onSettled = { [weak self] in self?.save($0) }
        conversation.onStarted = { [weak self] in self?.markActive($0) }
        conversation.loadBranchTranscript = { [weak self, id = conversation.id] leaf in
            guard let storage = await self?.storage else { return nil }
            return await storage.loadBranchTranscript(id, leaf).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    /// Runs storage writes one at a time, in the order they were asked for. A
    /// save takes several steps, so a delete that ran in between would have
    /// the rest of the save bring the deleted conversation's files back.
    private func enqueueWrite(_ write: @escaping @MainActor () async -> Void) {
        let previous = lastWrite
        lastWrite = Task {
            await previous?.value
            await write()
        }
    }

    private func save(_ conversation: LedgerAgentConversation) {
        guard var record = conversation.saved() else { return }
        // The name and pin are the user's, kept on the saved record rather
        // than the conversation, so every save carries them over.
        if let previous = saved.first(where: { $0.id == record.id }) {
            record.customTitle = previous.customTitle
            record.pinnedAt = previous.pinnedAt
        }
        merge([record])
        guard let storage, let data = try? Self.encoder.encode(record) else { return }
        let removed = prune()
        // A version change that left no transcript empties the saved one,
        // which belongs to the version no longer on screen.
        let transcript = conversation.transcript.map { Data($0.utf8) }
            ?? (conversation.clearsStoredTranscript ? Data() : nil)
        let branchTranscripts = conversation.takeUnsavedBranchTranscripts()
        let leaves = conversation.thread.inactiveLeaves
        // The artifacts the latest answer wrote. Each reply's version is
        // saved once, so saving the conversation again adds nothing.
        let answer = conversation.messages.last.flatMap { $0.role == .assistant && !$0.stopped ? $0 : nil }
        let artifacts = answer.map { LedgerAgentArtifactRecord.specs(in: $0.text) } ?? []
        let conversationID = record.id
        enqueueWrite {
            try? await storage.save(record.id, data)
            if let answer {
                for spec in artifacts {
                    let existing = await storage.loadArtifact(spec.id).flatMap(LedgerAgentArtifactRecord.decode)
                    guard let next = LedgerAgentArtifactRecord.recording(spec, in: existing, conversation: conversationID,
                                                                         message: answer.id),
                          let encoded = try? LedgerAgentArtifactRecord.encoder.encode(next) else { continue }
                    try? await storage.saveArtifact(spec.id, encoded)
                }
                if !artifacts.isEmpty { LedgerAgentArtifactShelf.shared.changed() }
            }
            if let transcript { try? await storage.saveTranscript(record.id, transcript) }
            for (leaf, text) in branchTranscripts {
                try? await storage.saveBranchTranscript(record.id, leaf, Data(text.utf8))
            }
            if !leaves.isEmpty || !branchTranscripts.isEmpty { await storage.pruneBranchTranscripts(record.id, leaves) }
            for id in removed { await storage.remove(id) }
            LedgerAgentCloudSync.shared.localChanged()
        }
    }

    /// Moves a conversation that just asked a question to the top of the
    /// history at once, rather than when its answer settles and is saved,
    /// which could be while the user is picking another row.
    private func markActive(_ conversation: LedgerAgentConversation) {
        guard let index = saved.firstIndex(where: { $0.id == conversation.id }),
              let activeAt = conversation.activeAt, saved[index].activeAt != activeAt else { return }
        var record = saved[index]
        record.activeAt = activeAt
        saved[index] = record
        saved.sort(by: LedgerAgentSavedConversation.newerFirst)
    }

    #if DEBUG && targetEnvironment(simulator)
    /// `LEDGER_TEST_AGENT_HISTORY=<question>|<question>|…`: an empty history
    /// starts with these conversations, newest first, each a question and an
    /// invented answer, for UI tests of the history drawer and the rows (a
    /// stand-in key cannot get an answer, and a question without one is not
    /// kept). `<question>>a.png,b.csv` sends the question with those files;
    /// a leading `!` leaves a change unwritten in it.
    /// `LEDGER_TEST_AGENT_ANSWER` is the answer each of them gets.
    private func seedTestHistory(_ storage: Storage) async {
        // `LEDGER_TEST_AGENT_HISTORY_FILES=<path>|<path>|…`: saved
        // conversations read from the Mac's disk as they are, for profiling a
        // long conversation exported from a device.
        if let paths = ProcessInfo.processInfo.environment["LEDGER_TEST_AGENT_HISTORY_FILES"] {
            let records = await Self.decodeOffMain(paths.split(separator: "|").compactMap {
                FileManager.default.contents(atPath: String($0))
            })
            merge(records)
            for record in records {
                guard let data = try? Self.encoder.encode(record) else { continue }
                try? await storage.save(record.id, data)
            }
            return
        }
        guard let raw = ProcessInfo.processInfo.environment["LEDGER_TEST_AGENT_HISTORY"] else { return }
        let now = Date()
        let answer = ProcessInfo.processInfo.environment["LEDGER_TEST_AGENT_ANSWER"] ?? "测试回答。"
        // `LEDGER_TEST_AGENT_STEPS=n` gives each answer the reads behind it:
        // reasoning, then a tool call with a long result, n times over (as
        // long answers from earlier builds have, 30 to 50 calls).
        let rounds = ProcessInfo.processInfo.environment["LEDGER_TEST_AGENT_STEPS"].flatMap { Int($0) }
        let steps: [LedgerAgentStepRecord]? = rounds.map { rounds in
            (0..<rounds).flatMap { round -> [LedgerAgentStepRecord] in
                let first = round.isMultiple(of: 2)
                return [
                    .init(kind: .thinking, text: first ? "用户问上个月花了多少，先按分类汇总十一月的支出。" : "再看一下交通里的打车和地铁。",
                          durationMs: first ? 1200 : 800),
                    .init(kind: .tool, call: .init(name: "bash", isError: false, callId: "t\(round)",
                                                   durationMs: first ? 1800 : 116,
                                                   preview: String(repeating: first ? "Expenses:Food 2310.00 CNY\n"
                                                       : "Expenses:Transport:Taxi 420.00 CNY\n", count: 12))),
                ]
            } + [
                // A run of one call, merged on the rail, and a call that failed.
                .init(kind: .thinking, text: "再按天核对一遍。", durationMs: 600),
                .init(kind: .tool, call: .init(name: "bash", isError: false, callId: "g1", durationMs: 300, preview: "11-01 120.00")),
                .init(kind: .tool, call: .init(name: "bash", isError: false, callId: "g2", durationMs: 280, preview: "11-02 86.50")),
                .init(kind: .tool, call: .init(name: "bash", isError: false, callId: "g3", durationMs: 310, preview: "11-03 42.00")),
                .init(kind: .tool, call: .init(name: "bash", isError: true, callId: "f1", durationMs: 90,
                                               errorText: "bean-query: 查询语法错误，第 1 行")),
            ]
        }
        // `LEDGER_TEST_AGENT_RECAP` gives each a second question and answer
        // (enough for a recap) and, unless empty, a recap of these points,
        // one a line; a leading `~` makes it older than the last answer.
        let recap = ProcessInfo.processInfo.environment["LEDGER_TEST_AGENT_RECAP"]
        let records = raw.split(separator: "|").enumerated().map { index, entry in
            let at = now.addingTimeInterval(-Double(index + 1) * 3600)
            let unwritten = entry.hasPrefix("!")
            let parts = entry.dropFirst(unwritten ? 1 : 0).split(separator: ">", maxSplits: 1).map(String.init)
            let files = parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : nil
            var messages: [LedgerAgentSavedConversation.Message] = [
                .init(role: LedgerAgentMessage.Role.user.rawValue, text: parts[0], attachments: files),
                .init(role: LedgerAgentMessage.Role.assistant.rawValue, text: answer, duration: steps == nil ? nil : 16.6,
                      steps: steps),
            ]
            if let extras = ProcessInfo.processInfo.environment["LEDGER_TEST_AGENT_EXTRAS"] {
                Self.decorateTestAnswer(&messages[1], with: Set(extras.split(separator: ",").map(String.init)), at: at)
            }
            // `LEDGER_TEST_AGENT_TURNS=n`: the question and its answer n times
            // over, for a long conversation to scroll.
            if let turns = ProcessInfo.processInfo.environment["LEDGER_TEST_AGENT_TURNS"].flatMap({ Int($0) }), turns > 1 {
                messages = (0..<turns).flatMap { _ in messages }
            }
            if recap != nil {
                messages += [.init(role: LedgerAgentMessage.Role.user.rawValue, text: "按分类列一下"),
                             .init(role: LedgerAgentMessage.Role.assistant.rawValue, text: "餐饮 ¥2,310.00，交通 ¥640.00，购物 ¥1,880.00。")]
            }
            var record = LedgerAgentSavedConversation(
                id: UUID(), createdAt: at, updatedAt: at, messages: messages,
                unwrittenChange: unwritten, activeAt: at)
            if let recap, !recap.isEmpty {
                let stale = recap.hasPrefix("~")
                record.recap = LedgerAgentRecap(text: String(recap.dropFirst(stale ? 1 : 0)).replacingOccurrences(of: "\\n", with: "\n"),
                                                messageCount: messages.count - (stale ? 2 : 0), createdAt: at)
            }
            return record
        }
        merge(records)
        for record in records {
            guard let data = try? Self.encoder.encode(record) else { continue }
            try? await storage.save(record.id, data)
        }
    }
    #endif

    #if DEBUG && targetEnvironment(simulator)
    /// `LEDGER_TEST_AGENT_EXTRAS`, comma-separated, adds to the seeded answer
    /// what an answer can carry beyond its text, all invented: `write` (six
    /// transactions written, folded behind a button), `write2` (two, listed),
    /// `undone` (the write undone), `settings` or `settings-undone`, `ask` or
    /// `ask-multi`, `memory`, `tools` (only tool calls, as older builds saved)
    /// and `draft` (a Beancount block to check and write).
    private static func decorateTestAnswer(_ message: inout LedgerAgentSavedConversation.Message, with extras: Set<String>,
                                           at: Date) {
        var text = message.text
        if extras.contains("draft") {
            text += "\n\n```beancount\n2026-11-05 * \"地铁\" \"\"\n  Expenses:Transport:Metro  6.00 CNY\n  Assets:Cash\n```"
        }
        let entries: [(String, String, String, String)] = [
            ("2026-11-01", "超市", "Expenses:Shopping", "86.50"), ("2026-11-02", "午饭", "Expenses:Food", "32.00"),
            ("2026-11-03", "地铁", "Expenses:Transport", "6.00"), ("2026-11-04", "咖啡", "Expenses:Food", "28.00"),
            ("2026-11-05", "工资", "Income:Salary", "-12000.00"), ("2026-11-06", "电影", "Expenses:Fun", "45.00"),
        ]
        func ledger(_ rows: ArraySlice<(String, String, String, String)>) -> String {
            rows.map { "\($0.0) * \"\($0.1)\" \"\"\n  \($0.2)  \($0.3) CNY\n  Assets:Cash\n" }.joined(separator: "\n")
        }
        var write: LedgerAgentWriteRecord?
        if extras.contains("write") || extras.contains("write2") {
            let count = extras.contains("write2") ? 2 : 6
            let summary = LedgerAgentChangeSummary.summarize([
                .init(path: "2026/11.bean", before: ledger(entries[0..<0]), after: ledger(entries[0..<count])),
            ])
            write = LedgerAgentWriteRecord(parent: UUID(), revision: UUID(), files: ["2026/11.bean"], writtenAt: at,
                                           undoneAt: extras.contains("undone") ? at : nil, summary: summary)
        }
        var settings: LedgerAgentAppSettingsChange?
        if extras.contains("settings") || extras.contains("settings-undone") {
            settings = .init(sections: [.overview, .reminders],
                             previous: LedgerAgentAppSettings.load(defaults: UserDefaults(), valuationCurrency: "CNY"),
                             undoneAt: extras.contains("settings-undone") ? at : nil)
        }
        let ask: LedgerAgentAsk? = extras.contains("ask") ? .init(question: "记到哪个账户？", options: ["现金", "招商银行信用卡", "微信零钱"])
            : extras.contains("ask-multi") ? .init(question: "要看哪些分类？", options: ["餐饮", "交通", "购物"], multiple: true) : nil
        let tools: [LedgerAgentToolCall] = extras.contains("tools") ? [
            .init(name: "bash", isError: false, preview: "Expenses:Food 2310.00 CNY"),
            .init(name: "bash", isError: true, errorText: "bean-query: 查询语法错误"),
        ] : []
        message = .init(id: message.id, role: message.role, text: text,
                        toolCalls: tools.isEmpty ? message.toolCalls : tools, duration: message.duration,
                        attachments: message.attachments, memory: extras.contains("memory") ? true : nil, ask: ask, write: write,
                        steps: tools.isEmpty ? message.steps : nil, stopped: message.stopped, usage: message.usage,
                        compacted: message.compacted, outsideTranscript: message.outsideTranscript, settings: settings)
    }
    #endif

    private func merge(_ records: [LedgerAgentSavedConversation]) {
        var byID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for record in records where (byID[record.id]?.updatedAt ?? .distantPast) <= record.updatedAt {
            byID[record.id] = record
        }
        saved = byID.values.sorted(by: LedgerAgentSavedConversation.newerFirst)
    }

    /// Changes what the user owns on a record, its name or its pin, without
    /// moving it in the history. A conversation on screen that was not saved
    /// yet is saved with the change.
    private func updateRecord(_ id: UUID, _ change: (inout LedgerAgentSavedConversation) -> Void) {
        var record: LedgerAgentSavedConversation
        if let existing = saved.first(where: { $0.id == id }) {
            record = existing
        } else if let live = self.live.first(where: { $0.id == id }),
                  let fresh = live.saved() {
            record = fresh
        } else {
            return
        }
        let before = record
        change(&record)
        guard record != before else { return }
        if let index = saved.firstIndex(where: { $0.id == id }) { saved[index] = record } else { merge([record]) }
        guard let storage, let data = try? Self.encoder.encode(record) else { return }
        enqueueWrite {
            try? await storage.save(id, data)
            LedgerAgentCloudSync.shared.localChanged()
        }
    }

    /// The oldest conversations beyond the limit, except pinned ones and the
    /// ones still live.
    private func prune() -> [UUID] {
        guard saved.count > Self.limit else { return [] }
        let live = Set(self.live.map(\.id))
        let removable = saved.filter { $0.pinnedAt == nil && !live.contains($0.id) }
        let removed = Set(removable.suffix(saved.count - Self.limit).map(\.id))
        saved.removeAll { removed.contains($0.id) }
        return Array(removed)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    /// Decodes saved conversations away from the main thread: at launch
    /// this was about 80 ms of the main thread's time.
    nonisolated private static func decodeOffMain(_ blobs: [Data]) async -> [LedgerAgentSavedConversation] {
        await Task.detached(priority: .userInitiated) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return blobs.compactMap { try? decoder.decode(LedgerAgentSavedConversation.self, from: $0) }
        }.value
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

extension LedgerAgentSessions.Storage {
    static func live(_ repository: LocalLedgerRepository) -> Self {
        let workspace = repository.workspace
        return .init(
            save: { try await workspace.saveAgentConversation(id: $0, data: $1) },
            load: { await workspace.agentConversations() },
            remove: { await workspace.removeAgentConversation(id: $0) },
            removeAll: { await workspace.removeAgentConversations() },
            saveTranscript: { try await workspace.saveAgentTranscript(id: $0, data: $1) },
            loadTranscript: { await workspace.agentTranscript(id: $0) },
            saveBranchTranscript: { try await workspace.saveAgentBranchTranscript(id: $0, leaf: $1, data: $2) },
            loadBranchTranscript: { await workspace.agentBranchTranscript(id: $0, leaf: $1) },
            pruneBranchTranscripts: { await workspace.removeAgentBranchTranscripts(id: $0, keeping: $1) },
            sweepAttachments: { await workspace.removeAgentAttachments(keeping: $0) },
            loadArtifact: { await workspace.agentArtifact(id: $0) },
            saveArtifact: { try await workspace.saveAgentArtifact(id: $0, data: $1) },
            editor: .live(repository))
    }
}
