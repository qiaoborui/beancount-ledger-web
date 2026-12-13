#if os(iOS)
import Charts
import Combine
import PhotosUI
import SwiftUI
import Observation
import UniformTypeIdentifiers

/// 账本助手 — a conversation over the local ledger. It opens as a chat, not a
/// page: no heading over the conversation, round buttons on the bar (history
/// left, 新对话 and model settings right), a greeting for the time of day with
/// the recommended starters when nothing has been asked yet, and a floating
/// capsule dock at the bottom. The mark over the greeting is the app's own,
/// never a model provider's.
/// The design is `docs/design/ios-balanced/agent.html`: questions sit in a
/// sunken block on the right, replies run on the page with a collapsible list
/// of the reads behind them. The Agent edits a private draft of the ledger;
/// the change card under the conversation is the only way that draft reaches
/// the ledger. History and the thinking effort follow
/// `docs/design/ios-balanced/agent-history.html`.
struct LedgerAgentView: View {
    var isRoot = false
    /// Set when the assistant is a sheet: a close button joins the header.
    var onClose: (() -> Void)? = nil
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var settings = LedgerAgentSettings.shared
    /// The history drawer, moved by UIKit (`LedgerAgentDrawerShell`).
    @StateObject private var drawer = LedgerAgentDrawerState()
    /// 豆豆, the one on this page: it outlives a conversation's screen, so
    /// 新对话 can send it back over the greeting.
    @StateObject private var mascots = LedgerAgentMascotDock()
    /// The page itself: a controller of UIKit's own, made once.
    @StateObject private var chat = LedgerAgentChatHolder()

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.ledgerTabSelected) private var tabSelected
    @Environment(\.dismiss) private var dismiss
    /// iPad's full and wide widths, where the split view's sidebar holds the
    /// left edge and history opens as a sheet rather than a second panel
    /// beside it.
    private var regular: Bool { horizontalSizeClass == .regular }

    /// This view is only the page's entry into SwiftUI: the stack it is pushed
    /// on, the environment its leaves are drawn in, and the pages the drawer
    /// pushes. The page's layout, keyboard, composer and sheets are
    /// `LedgerAgentChatController`'s.
    var body: some View {
        let page = chat.controller(session: session, drawer: drawer, mascots: mascots, isRoot: isRoot)
        history(page)
            // The page draws its own glass bar, in every width.
            .toolbar(.hidden, for: .navigationBar)
            .background {
                // Hands the page what only SwiftUI knows (its environment, the
                // selected tab, the way back).
                LedgerAgentChatFeed(controller: page, isRoot: isRoot, onClose: onClose,
                                    onBack: isRoot ? nil : { dismiss() },
                                    tabSelected: tabSelected, session: session)
                    .frame(width: 0, height: 0)
            }
            // A custom bar must not disable the system's back swipe.
            .background { if !isRoot { TerminalBackGestureBridge().frame(width: 0, height: 0) } }
            .navigationDestination(item: $drawer.route) { route in
                drawerPage(route)
                    // This page hides the system bar, so the pages pushed from
                    // its drawer draw the same glass bar rather than bringing
                    // the system one in and out under a back swipe.
                    .environment(\.ledgerBarlessPush, true)
            }
            // A page pushed from the drawer now covers it: it closes where it
            // cannot be seen, so a swipe back lands on the conversation.
            .onDisappear { if drawer.isPresented { drawer.close(animated: false) } }
            // A width crossing over (Split View, Slide Over) closes the history
            // it leaves; the sheet closes before the drawer takes over, and the
            // other way round.
            .onChange(of: regular, initial: true) { _, regular in
                if drawer.usesSheet != regular { drawer.close(animated: false) }
                drawer.usesSheet = regular
            }
    }

    /// History beside the page. In a compact width it is a drawer the page
    /// moves aside for, into a card; a drag from the leading edge opens it on
    /// a root page, and a pushed one leaves that edge to the system's back
    /// swipe, as does a page pushed from it. In a regular width it is a
    /// sheet: one panel on the left at a time, the split view's sidebar.
    @ViewBuilder private func history(_ page: LedgerAgentChatController) -> some View {
        if regular {
            LedgerAgentChatPage(controller: page)
                .ignoresSafeArea()
                .sheet(isPresented: $drawer.sheetShown, onDismiss: drawer.sheetDismissed) {
                    // Built at each open, so a search starts empty.
                    LedgerAgentHistorySheet(session: session, actions: drawer.actions)
                        .ignoresSafeArea(.container, edges: .bottom)
                        .background(LedgerAgentPalette.page.ignoresSafeArea())
                        .ledgerPrivacyProtectedSheet()
                }
        } else {
            LedgerAgentDrawerShell(state: drawer, edgeOpens: isRoot && settings.isReady && drawer.route == nil,
                                   page: page, drawer: chat.history(session: session, drawer: drawer))
            // The controller lays the page and the drawer out over the whole
            // screen and lets the page meet the keyboard itself, so the
            // keyboard never resizes the shell.
            .ignoresSafeArea()
        }
    }

    /// A place picked in the drawer, on this page's stack.
    @ViewBuilder private func drawerPage(_ route: LedgerAgentDrawerRoute) -> some View {
        let sessions = LedgerAgentSessions.shared
        switch route {
        case .terminal: LedgerLinuxTerminalScreen()
        case .files: LedgerLinuxFilesView(path: "/root")
        case .skills: LedgerAgentSkillsView()
        case .memory: LedgerAgentMemoryView()
        case .artifacts:
            LedgerAgentArtifactsView(onRevise: { artifact in
                drawer.route = nil
                drawer.revise(artifact)
            }, onAsk: { question in
                drawer.route = nil
                drawer.ask(question)
            }, onCreate: { request in
                // A new artifact gets a conversation of its own, unless one
                // is answering.
                drawer.route = nil
                if !sessions.current.isRunning, !sessions.busyElsewhere { sessions.startNew() }
                sessions.queuedQuestion = request
            }, onMenu: {
                // Back to the conversation, then the drawer over it, as
                // Claude's menu button opens its sidebar.
                drawer.route = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { drawer.open() }
            })
        }
    }
}

/// Makes the page's controller once, when the session first reaches this view.
@MainActor
final class LedgerAgentChatHolder: ObservableObject {
    private var made: LedgerAgentChatController?
    private var madeHistory: LedgerAgentHistoryController?

    /// The history drawer's content, made once and kept under the page.
    func history(session: LedgerSession, drawer: LedgerAgentDrawerState) -> LedgerAgentHistoryController {
        if let madeHistory { return madeHistory }
        let controller = LedgerAgentHistoryController(session: session, actions: drawer.actions)
        madeHistory = controller
        return controller
    }

    func controller(session: LedgerSession, drawer: LedgerAgentDrawerState, mascots: LedgerAgentMascotDock,
                    isRoot: Bool) -> LedgerAgentChatController {
        if let made { return made }
        let model = LedgerAgentChatModel(session: session, drawer: drawer, mascots: mascots)
        let controller = LedgerAgentChatController(model: model, isRoot: isRoot)
        made = controller
        return controller
    }
}

/// The page, when no drawer shell holds it (a regular width).
private struct LedgerAgentChatPage: UIViewControllerRepresentable {
    let controller: LedgerAgentChatController

    func makeUIViewController(context: Context) -> LedgerAgentChatController {
        controller.safeAreaOverride = nil
        return controller
    }

    func updateUIViewController(_ controller: LedgerAgentChatController, context: Context) {}
}

/// Feeds the page what SwiftUI alone knows, on every pass of the view around
/// it: the environment its SwiftUI leaves are drawn in, the selected tab, the
/// way back.
private struct LedgerAgentChatFeed: UIViewControllerRepresentable {
    let controller: LedgerAgentChatController
    let isRoot: Bool
    let onClose: (() -> Void)?
    let onBack: (() -> Void)?
    let tabSelected: Bool
    let session: LedgerSession

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ anchor: UIViewController, context: Context) {
        var environment = context.environment
        // Links in replies point into the ledger (a day's transactions, an
        // account, a search) and open the page they name.
        let session = self.session
        environment.openURL = OpenURLAction { url in
            guard url.scheme?.lowercased() == "ledger" else { return .systemAction }
            session.openWidgetURL(url)
            return .handled
        }
        // 继续修改 on an artifact leaves a request naming it in the composer.
        let model = controller.model
        environment.ledgerAgentReviseArtifact = LedgerAgentReviseArtifact { [weak model] in model?.revise($0) }
        controller.update(isRoot: isRoot, onClose: onClose, onBack: onBack, tabSelected: tabSelected,
                          environment: environment)
    }
}

// MARK: - The page, drawn by SwiftUI

/// A question: right-aligned in a soft sunken bubble (20pt continuous
/// corners, to sit with the glass), never a bubble with a tail.
/// Files sent with it are listed above the text.
private struct LedgerAgentQuestion: View {
    let text: String
    var attachments: [String] = []
    /// The question is in the composer being edited.
    var isEditing = false
    var body: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(Array(attachments.enumerated()), id: \.offset) { _, name in
                    Label(name, systemImage: LedgerAgentAttachments.kind(of: name) == .image ? "photo" : "doc")
                        .balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Text(text).balancedFont(size: 15).foregroundStyle(LedgerAgentPalette.ink)
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
            // FlowDown's bubble: 12pt padding and corners, in grey.
            .padding(12)
            .background(LedgerAgentPalette.bubble)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                if isEditing {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(LedgerAgentPalette.ruleStrong, lineWidth: 1)
                }
            }
        }
    }
}

/// '‹ 2/3 ›' between the versions of a question or an answer.
private struct LedgerAgentVersionSwitch: View {
    let index: Int
    let count: Int
    var enabled = true
    let onStep: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            step(-1, systemImage: "chevron.left", label: "上一个版本")
                .disabled(!enabled || index == 0)
            Text(verbatim: "\(index + 1)/\(count)").balancedMono(size: 12).foregroundStyle(LedgerAgentPalette.secondary)
                .monospacedDigit()
                .accessibilityHidden(true)
            step(1, systemImage: "chevron.right", label: "下一个版本")
                .disabled(!enabled || index >= count - 1)
        }
        .accessibilityIdentifier("ledger-agent-versions")
    }

    private func step(_ offset: Int, systemImage: String, label: LocalizedStringKey) -> some View {
        Button { onStep(offset) } label: {
            Image(systemName: systemImage).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LedgerAgentPalette.meta)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: "\(index + 1) / \(count)"))
    }
}

/// A file waiting to be sent with the next question.
struct LedgerAgentAttachmentChip: View {
    let name: String
    let symbol: String
    let detail: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(LedgerAgentPalette.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).balancedFont(size: 13).foregroundStyle(LedgerAgentPalette.ink)
                    .lineLimit(1).truncationMode(.middle)
                Text(detail).balancedFont(size: 11).foregroundStyle(LedgerAgentPalette.meta).lineLimit(1)
            }
            .frame(maxWidth: 180, alignment: .leading)
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LedgerAgentPalette.meta)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("移除 \(name)")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
        .background(LedgerAgentPalette.sunken)
        .clipShape(Capsule())
    }
}

/// A reply on the page, with the reads behind it folded above.
/// The running turn's place on the page: the streamed turn once its first
/// event is in; before that (preparing, or a core that does not stream) the
/// step line with its elapsed and slow hints. It alone watches the live feed,
/// so a frame of streamed text redraws this and not the page around it.
private struct LedgerAgentLiveSlot: View {
    @ObservedObject var feed: LedgerAgentLiveFeed
    let conversation: LedgerAgentConversation
    let step: LedgerAgentStep?
    let since: Date
    let mascots: LedgerAgentMascotDock

    var body: some View {
        let stepSince = conversation.stepSince ?? since
        let live = feed.turn.flatMap { !$0.isEmpty || $0.compacting ? $0 : nil }
        if let live {
            LedgerAgentLiveTimeline(turn: live, since: since, quietSince: stepSince, mascots: mascots)
        } else {
            LedgerAgentRunning(step: step, steps: conversation.stepCount, since: since, stepSince: stepSince,
                               mascots: mascots)
        }
    }
}

private struct LedgerAgentAnswer: View, Equatable {
    /// What the answer shows; the actions are the page's and do not change
    /// what is drawn.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.asksNow == rhs.asksNow && lhs.undoing == rhs.undoing
            && lhs.canUndo == rhs.canUndo && lhs.undoFailure == rhs.undoFailure
            && lhs.undoingSettings == rhs.undoingSettings && lhs.canUndoSettings == rhs.canUndoSettings
    }

    let message: LedgerAgentMessage
    /// The reply is the last message and nothing is running, so its choices
    /// can still be picked.
    var asksNow = false
    var undoing = false
    var canUndo = false
    var undoFailure: String? = nil
    var undoingSettings = false
    var canUndoSettings = false
    var onMemory: () -> Void = {}
    let onRecord: () -> Void
    var onAnswer: (String) -> Void = { _ in }
    /// A follow-up question from a visual's button.
    var onAsk: (String) -> Void = { _ in }
    var onUndo: () -> Void = {}
    var onUndoSettings: () -> Void = {}
    @State private var toolsExpanded = false
    @State private var picked: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if message.compacted {
                Text("已压缩较早的对话，以便继续").balancedFont(size: 12).foregroundStyle(LedgerAgentPalette.meta)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("ledger-agent-compacted")
            }
            // Replies from older builds have only their tool calls.
            if !message.steps.isEmpty {
                LedgerAgentStepTimeline(steps: message.steps, duration: message.duration, onAsk: onAsk)
            } else if !message.toolCalls.isEmpty {
                tools
            }
            // A stopped reply keeps the visual blocks it finished; any other
            // fence cut off mid-way stays prose rather than broken JSON.
            ForEach(Array(LedgerAgentReplyText.segments(message.text, ending: message.stopped ? .stopped : .finished).enumerated()),
                    id: \.offset) { _, segment in
                LedgerAgentReplyBlock(segment: segment, onAsk: onAsk)
            }
            if message.stopped {
                Text("已停止").balancedFont(size: 12).foregroundStyle(LedgerAgentPalette.meta)
                    .accessibilityIdentifier("ledger-agent-stopped")
            }
            if let ask = message.ask, asksNow { choices(ask) }
            if LedgerAgentReplyText.beancountDraft(in: message.text) != nil {
                Button("核对并写入账本", action: onRecord).buttonStyle(.balanced(.outline))
                    .accessibilityIdentifier("ledger-agent-record")
            }
            if let write = message.write { writeRow(write) }
            if let settings = message.settings {
                LedgerAgentSettingsChangeRow(change: settings, undoing: undoingSettings, canUndo: canUndoSettings,
                                             undoFailure: undoFailure, onUndo: onUndoSettings)
            }
            if message.rememberedMemory {
                Button(action: onMemory) {
                    Label("已更新记忆", systemImage: "brain")
                        .balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.secondary)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("查看和编辑记忆")
                .accessibilityIdentifier("ledger-agent-memory-updated")
            }
            if let footer { Text(footer).balancedFont(size: 12).foregroundStyle(LedgerAgentPalette.meta) }
        }
    }

    /// The options of an `ask_user` card. One tap answers a single choice;
    /// several choices are ticked, then sent together.
    private func choices(_ ask: LedgerAgentAsk) -> some View {
        LedgerAskCard(ask: ask, picked: $picked, identifier: "ledger-agent-choice", onAnswer: onAnswer)
            .accessibilityIdentifier("ledger-agent-ask")
    }

    /// What was written after this reply, with the way back.
    private func writeRow(_ write: LedgerAgentWriteRecord) -> some View {
        LedgerAgentWriteCard(write: write, undoing: undoing, canUndo: canUndo, undoFailure: undoFailure, onUndo: onUndo)
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withLedgerAnimation(LedgerMotion.expand) { toolsExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text(toolsSummary).balancedFont(size: 13).foregroundStyle(LedgerAgentPalette.meta)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LedgerAgentPalette.edge)
                        .rotationEffect(.degrees(toolsExpanded ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(Capsule().fill(LedgerAgentPalette.sunken))
                .contentShape(Capsule())
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityValue(toolsExpanded ? "已展开" : "已收起")
            if toolsExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(message.toolCalls.enumerated()), id: \.offset) { _, call in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(call.title).balancedFont(size: 13.5).foregroundStyle(LedgerAgentPalette.secondary)
                                    .lineLimit(2)
                                Spacer(minLength: 8)
                                Text(call.isError ? String(localized: "失败") : call.name)
                                    .balancedMono(size: 11)
                                    .foregroundStyle(call.isError ? LedgerAgentPalette.expense : LedgerAgentPalette.meta)
                            }
                            if let source = call.source {
                                Text(source).balancedMono(size: 11.5).foregroundStyle(LedgerAgentPalette.secondary)
                                    .textSelection(.enabled)
                                    .padding(.top, 2)
                            }
                        }
                        .padding(.vertical, 8)
                        .overlay(alignment: .bottom) { LedgerAgentPalette.rule.frame(height: 1) }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 2)
                .background(LedgerAgentPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
            }
        }
    }

    private var toolsSummary: String { LedgerAgentProcess.toolSummary(message.toolCalls) }

    private var footer: String? {
        guard let duration = message.duration else { return nil }
        let seconds = duration.formatted(.number.precision(.fractionLength(1)))
        let tools = message.steps.isEmpty ? message.toolCalls.count : message.steps.filter { $0.kind == .tool }.count
        return tools == 0
            ? String(localized: "\(seconds) 秒")
            : String(localized: "\(tools) 次工具调用 · \(seconds) 秒")
    }

}

/// The draft's change against the ledger: files with their line counts, an
/// expandable diff each, the validation result, and the only write button.
private struct LedgerAgentChangeCard: View {
    let pending: LedgerAgentPendingEdit
    let isBusy: Bool
    let onWrite: () -> Void
    let onDiscard: () -> Void
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).balancedFont(size: 15, weight: .medium).foregroundStyle(LedgerAgentPalette.ink)
                Spacer(minLength: 12)
                if let review = pending.review { counts(review.added, review.removed) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            if let review = pending.review {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(review.files) { file in fileRow(file, single: review.files.count == 1) }
                }
                .padding(.horizontal, 14)
                .ledgerInsetWell()
                .padding(.horizontal, 12)
                .padding(.top, 10)
            }
            Text(note).balancedFont(size: 12.5).foregroundStyle(noteColor)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            HStack(spacing: 10) {
                Button(pending.review == nil ? String(localized: "放弃草稿") : String(localized: "放弃改动"), action: onDiscard)
                    .buttonStyle(.balanced(.outline))
                    .accessibilityIdentifier("ledger-agent-discard")
                if pending.review != nil {
                    Button(action: onWrite) {
                        if pending.status == .writing { ProgressView() } else { Text("写入账本") }
                    }
                    .buttonStyle(.balanced(.primary))
                    .disabled(pending.status != .ready)
                    .accessibilityIdentifier("ledger-agent-write")
                }
            }
            .disabled(isBusy || pending.status == .writing)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .ledgerCard()
        .accessibilityIdentifier("ledger-agent-change")
    }

    private var title: String {
        switch pending.status {
        case .conflict: String(localized: "和账本的新改动冲突")
        case .invalid: String(localized: "草稿没有通过校验")
        default: String(localized: "改动 \(pending.review?.files.count ?? 0) 个文件")
        }
    }

    private var note: String {
        switch pending.status {
        case .ready:
            let validation = String(localized: "校验通过。写入时会再校验一次，并生成一个可撤回的提交。")
            return pending.holdReason.map { $0 + "\n" + validation } ?? validation
        case .writing: return String(localized: "正在写入…")
        case let .invalid(message): return message + "\n" + String(localized: "可以让助手接着修，或者放弃草稿。")
        case let .conflict(paths): return String(localized: "对话期间账本有了新的改动，和草稿改到了同一处：\(paths.joined(separator: "、"))。可以让助手基于最新账本重改这些地方，或者放弃草稿。")
        case let .failed(message): return String(localized: "没有写入：") + message
        }
    }

    private var noteColor: Color {
        switch pending.status {
        case .invalid, .conflict, .failed: LedgerAgentPalette.expense
        default: LedgerAgentPalette.meta
        }
    }

    private func counts(_ added: Int, _ removed: Int) -> some View {
        HStack(spacing: 6) {
            if added > 0 { Text(verbatim: "+\(added)").foregroundStyle(LedgerAgentPalette.income) }
            if removed > 0 { Text(verbatim: "−\(removed)").foregroundStyle(LedgerAgentPalette.expense) }
        }
        .balancedMono(size: 12)
    }

    private func fileRow(_ file: LedgerAgentFileDiff, single: Bool) -> some View {
        let open = single || expanded.contains(file.path)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withLedgerAnimation(LedgerMotion.expand) {
                    if expanded.contains(file.path) { expanded.remove(file.path) } else { expanded.insert(file.path) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(file.path).balancedMono(size: 12).foregroundStyle(LedgerAgentPalette.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    switch file.change {
                    case .added: Text("新文件").balancedFont(size: 11.5).foregroundStyle(LedgerAgentPalette.meta)
                    case .removed: Text("删除").balancedFont(size: 11.5).foregroundStyle(LedgerAgentPalette.expense)
                    case .modified: EmptyView()
                    }
                    Spacer(minLength: 8)
                    counts(file.added, file.removed)
                    if !single {
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(LedgerAgentPalette.edge)
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(single)
            .accessibilityValue(open ? "已展开" : "已收起")
            if open { diff(file) }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { LedgerAgentPalette.rule.frame(height: 1) }
    }

    private func diff(_ file: LedgerAgentFileDiff) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(file.lines.enumerated()), id: \.offset) { _, line in
                    switch line.kind {
                    case .context: Text(verbatim: "  " + line.text).foregroundStyle(LedgerAgentPalette.meta)
                    case .added: Text(verbatim: "+ " + line.text).foregroundStyle(LedgerAgentPalette.income)
                    case .removed: Text(verbatim: "- " + line.text).foregroundStyle(LedgerAgentPalette.expense)
                    case .gap: Text(verbatim: "  … " + line.text).foregroundStyle(LedgerAgentPalette.edge)
                    }
                }
            }
            .balancedMono(size: 11.5)
            .textSelection(.enabled)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LedgerAgentPalette.sunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.bottom, 8)
    }
}

/// One Markdown block of a reply.
struct LedgerAgentReplyBlock: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.segment == rhs.segment && lhs.revealsNewText == rhs.revealsNewText
    }

    let segment: LedgerAgentReplyText.Segment
    /// Text that arrives fades in, while the reply is still being written.
    var revealsNewText = false
    var onAsk: (String) -> Void = { _ in }
    /// Counts copies of a code block, for the haptic.
    @State private var copies = 0

    var body: some View {
        switch segment {
        case let .prose(text):
            prose(text)
        case let .heading(level, text):
            let size: CGFloat = level == 1 ? 20 : level == 2 ? 18 : 16.5
            Text(Self.inline(text, serif: true, weight: .semibold, size: size, relativeTo: .headline))
                .font(BalancedReading.font(.semibold, size: size, relativeTo: .headline))
                .foregroundStyle(LedgerAgentPalette.ink)
                .textSelection(.enabled)
                .modifier(LedgerAgentRevealText(text: text, active: revealsNewText))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
        case let .list(_, items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker)
                            .balancedFont(size: BalancedReading.size, weight: item.marker.hasSuffix(".") ? .medium : .regular)
                            .monospacedDigit()
                            .foregroundStyle(LedgerAgentPalette.meta)
                            .frame(minWidth: 14, alignment: .trailing)
                        prose(item.text)
                    }
                    .padding(.leading, CGFloat(min(item.depth, 4)) * 16)
                }
            }
        case let .quote(text):
            prose(text, color: LedgerAgentPalette.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { LedgerAgentPalette.ruleStrong.frame(width: 2) }
        case let .table(header, rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { column, cell in
                            Text(Self.inline(cell)).balancedFont(size: 13, weight: .medium).foregroundStyle(LedgerAgentPalette.meta)
                                .padding(.vertical, 6)
                                .gridColumnAlignment(Self.isAmountColumn(column, rows) ? .trailing : .leading)
                        }
                    }
                    LedgerAgentPalette.ruleStrong.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(Self.inline(cell)).balancedFont(size: 14).monospacedDigit().foregroundStyle(LedgerAgentPalette.ink)
                                    .padding(.vertical, 7)
                            }
                        }
                        LedgerAgentPalette.rule.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    }
                }
                .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .rule:
            LedgerAgentPalette.rule.frame(height: 1).padding(.vertical, 4)
        case let .code(code):
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Spacer()
                    Button {
                        UIPasteboard.general.string = code
                        copies += 1
                    } label: {
                        Label("复制", systemImage: "doc.on.doc").balancedFont(size: 12)
                            .foregroundStyle(LedgerAgentPalette.meta)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("复制代码")
                    .accessibilityIdentifier("ledger-agent-code-copy")
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code).balancedMono(size: 12.5).foregroundStyle(LedgerAgentPalette.ink)
                        .textSelection(.enabled)
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .balancedBand()
            .sensoryFeedback(.success, trigger: copies)
        case let .chart(chart):
            LedgerAgentChartView(chart: chart)
        case let .visual(visual):
            LedgerAgentVisualView(visual: visual, onAsk: onAsk)
        case let .drawing(title):
            LedgerAgentVisualPlaceholder(title: title)
        case let .artifact(artifact):
            LedgerAgentArtifactCard(artifact: artifact, onAsk: onAsk)
        case let .buildingArtifact(title):
            LedgerAgentArtifactBuildingCard(title: title)
        }
    }

    private func prose(_ text: String, color: Color = LedgerAgentPalette.ink) -> some View {
        Text(Self.inline(text, serif: true)).font(BalancedReading.font()).foregroundStyle(color)
            .lineSpacing(BalancedReading.lineSpacing)
            .textSelection(.enabled)
            .modifier(LedgerAgentRevealText(text: text, active: revealsNewText))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Inline Markdown. In serif runs, `**bold**` is pinned to the bundled
    /// Semibold face instead of letting the system synthesise a Bold that
    /// isn't shipped, and CJK runs take Songti SC.
    private static func inline(_ text: String, serif: Bool = false,
                               weight: BalancedSerifWeight = .regular,
                               size: CGFloat = BalancedReading.size,
                               relativeTo: Font.TextStyle = .body) -> AttributedString {
        // A streaming reply redraws every frame, but only its last block
        // changes; the blocks before it come from here instead of being
        // parsed and set again.
        let key = "\(serif)|\(weight)|\(size)|\(relativeTo)|\(text)"
        if let cached = LedgerAgentInlineCache.entries[key] { return cached }
        let markdown = LedgerAgentReplyText.encodingLedgerLinks(text)
        var string = (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
        for run in string.runs where run.link != nil {
            string[run.range].underlineStyle = .single
        }
        if serif { string = BalancedReading.serifified(string, weight: weight, size: size, relativeTo: relativeTo) }
        LedgerAgentInlineCache.store(string, for: key)
        return string
    }

    /// Amount columns align right so their digits line up.
    private static func isAmountColumn(_ column: Int, _ rows: [[String]]) -> Bool {
        let cells = rows.map { $0[column] }.filter { !$0.isEmpty }
        return !cells.isEmpty && cells.allSatisfy(isAmount)
    }

    private static func isAmount(_ cell: String) -> Bool {
        cell.replacingOccurrences(of: "*", with: "").range(of: #"^[-+¥$€£]?\s?-?[\d,]+(\.\d+)?\s?([A-Z]{3}|元|%)?$"#, options: .regularExpression) != nil
    }
}

/// Inline Markdown already set for a reply block, by its text and face.
/// Fonts in it scale with Dynamic Type when drawn, so an entry never goes
/// stale; the cache only ever holds the last few hundred.
@MainActor
private enum LedgerAgentInlineCache {
    private(set) static var entries: [String: AttributedString] = [:]
    private static let limit = 400

    static func store(_ string: AttributedString, for key: String) {
        if entries.count >= limit { entries.removeAll(keepingCapacity: true) }
        entries[key] = string
    }
}

/// The running turn: what it is doing, for how long, and, once a step has
/// been quiet for a while, that stopping and asking again is an option.
private struct LedgerAgentRunning: View {
    let step: LedgerAgentStep?
    /// Model calls and tools so far.
    let steps: Int
    let since: Date
    let stepSince: Date
    let mascots: LedgerAgentMascotDock

    /// A step quiet this long gets the hint.
    private static let slowAfter = LedgerAgentLiveTimeline.slowAfter

    /// When the step last changed.
    @State private var stepNudge: Date?

    private var mascotState: LedgerMascotState {
        switch step?.kind {
        case .tool: .tool
        case .preparing: .idle
        default: .thinking
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            // 豆豆 at the start of the status line: thinking, or holding its
            // magnifier while a tool runs. A glow breathes behind it, and a
            // new step gives it a small nod.
            LedgerAgentMascotSlot(dock: mascots, place: .live, state: mascotState, nudge: stepNudge)
                .background {
                    LedgerAgentThinkingHalo()
                        .frame(width: 44, height: 44)
                }
                .padding(.leading, -5)
                .padding(.top, -4)
            TimelineView(.periodic(from: since, by: 1)) { context in
                let elapsed = Int(context.date.timeIntervalSince(since).rounded(.down))
                let quiet = context.date.timeIntervalSince(stepSince)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(step?.title ?? String(localized: "正在准备")).balancedFont(size: 15).foregroundStyle(LedgerAgentPalette.ink)
                            .lineLimit(1)
                        Text("\(max(elapsed, 0)) 秒").balancedMono(size: 11.5).foregroundStyle(LedgerAgentPalette.meta)
                    }
                    // Which step, and how long this one has been going, so a
                    // slow model reads as slow rather than stuck.
                    if steps > 0 {
                        Text("第 \(steps) 步 · 这一步 \(max(Int(quiet.rounded(.down)), 0)) 秒")
                            .balancedMono(size: 11.5).foregroundStyle(LedgerAgentPalette.meta)
                    }
                    if quiet >= Self.slowAfter {
                        Text("模型这一步比较慢。网络不好时可以点停止，再发一次。")
                            .balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.secondary)
                    } else {
                        Text("可以离开这一页或切到后台，答完会通知你").balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.meta)
                    }
                }
            }
        }
        .onChange(of: step?.title) { _, _ in stepNudge = Date() }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ledger-agent-running")
    }
}

/// Launches that skip 启动时打开 (`LedgerLaunchPage`).
enum LedgerAgentLaunch {
    /// A UI test or preview fixture launch, which expects the ledger's tabs.
    static var isFixture: Bool {
        ProcessInfo.processInfo.arguments.contains {
            $0.hasPrefix("--safe-") || $0.hasPrefix("--local-") || $0.hasPrefix("--initial-tab=")
        }
    }
}

/// What a chat screen has done on its first appearance, kept in a box so
/// marking it never redraws the screen.
@MainActor
final class LedgerAgentFirstAppearance {
    var conversation: UUID?
    var readCrashReport = false
    var readInbox = false
}

/// Counts a conversation's changes as they are announced.
@MainActor
final class LedgerAgentRevision {
    private var count = 0
    private weak var watched: LedgerAgentConversation?
    private var subscription: AnyCancellable?

    func value(of conversation: LedgerAgentConversation) -> Int {
        if watched !== conversation {
            watched = conversation
            count += 1
            subscription = conversation.objectWillChange.sink { [weak self] _ in self?.count += 1 }
        }
        return count
    }
}

/// First use: what the assistant can do and what it sends, before any key.
struct LedgerAgentIntro: View {
    let onSetUp: () -> Void

    private struct Ability: Identifiable {
        let title: String
        let detail: String
        var id: String { title }
    }

    private let abilities = [
        Ability(title: String(localized: "汇总"), detail: String(localized: "某段时间的收入、支出和分类")),
        Ability(title: String(localized: "搜索流水"), detail: String(localized: "按商户、账户、标签、日期找交易")),
        Ability(title: String(localized: "BQL 查询"), detail: String(localized: "分组、排序、自定义统计")),
        Ability(title: String(localized: "账户"), detail: String(localized: "账户名称、别名和币种")),
        Ability(title: String(localized: "改账"), detail: String(localized: "改分类、补记漏记、删重复；校验通过就写入，可以撤销")),
        Ability(title: String(localized: "附件对账"), detail: String(localized: "上传 CSV、Excel、PDF 或截图，和账本逐笔核对")),
        Ability(title: String(localized: "记忆"), detail: String(localized: "记住你的偏好和常用账户，只存在本机")),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("用对话查询账本").balancedFont(size: 24, weight: .semibold).foregroundStyle(LedgerAgentPalette.ink)
                    .padding(.top, 24)
                Text("问收支、余额或某一笔流水。助手在本机读取账本，再把查询结果发给你选的模型。")
                    .balancedFont(size: 15).foregroundStyle(LedgerAgentPalette.secondary).lineSpacing(3)
                    .padding(.top, 10)
                BalancedSectionLabel(text: String(localized: "它能做什么")).padding(.top, 26)
                ForEach(abilities) { ability in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ability.title).balancedFont(size: 15, weight: .text).foregroundStyle(LedgerAgentPalette.ink)
                        Text(ability.detail).balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.meta)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .overlay(alignment: .bottom) { LedgerAgentPalette.rule.frame(height: 1) }
                }
                Text("改账时先改一份草稿，校验通过后直接写入，每次都是一个可以撤销的提交；删除文件或大量删改会先请你确认。需要你自己的模型 API Key，费用记在你的模型账户上。")
                    .balancedFont(size: 13).foregroundStyle(LedgerAgentPalette.meta).lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .balancedBand()
                    .padding(.top, 20)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("设置模型与 Key", action: onSetUp)
                .buttonStyle(.balanced(.primary))
                .accessibilityIdentifier("ledger-agent-setup")
                .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
                .ledgerGlassDock()
        }
    }
}

/// The composer's second row: starred models and the current model's
/// thinking levels, each one tap away, drawn as one chip that reads
/// "model effort" with a menu under each half, and the context meter at the
/// trailing end. A turn already running keeps the model and effort it was
/// sent with.
struct LedgerAgentQuickSwitch: View {
    @ObservedObject private var settings = LedgerAgentSettings.shared
    /// The conversation's latest usage; the meter shows once it is known.
    var usage: LedgerAgentUsage? = nil
    var manage: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                Menu { models } label: {
                    half(settings.modelTitle, tint: LedgerAgentPalette.ink, leading: 12, trailing: 4)
                }
                .accessibilityLabel(String(localized: "模型：\(settings.modelTitle)"))
                .accessibilityIdentifier("ledger-agent-quick-model")
                Menu { thinking } label: {
                    half(settings.effectiveThinking.title, tint: LedgerAgentPalette.meta, leading: 4, trailing: 12)
                }
                // A long model name gives way before the effort does.
                .layoutPriority(1)
                .accessibilityLabel(String(localized: "思考强度：\(settings.effectiveThinking.title)"))
                .accessibilityIdentifier("ledger-agent-quick-thinking")
            }
            // A tint rather than the sunken fill, which is what the dock
            // itself is drawn in before iOS 26.
            .background(Capsule().fill(LedgerAgentPalette.meta.opacity(0.1)))
            Spacer(minLength: 0)
            if let usage, usage.fraction != nil { LedgerAgentContextMeter(usage: usage) }
        }
    }

    @ViewBuilder private var models: some View {
        let current = LedgerAgentSettings.identity(settings.choice)
        Section(settings.favorites.isEmpty ? String(localized: "当前模型") : String(localized: "收藏")) {
            if !settings.currentIsFavorite {
                Button {} label: {
                    Label(settings.modelTitle, systemImage: "checkmark")
                    Text(verbatim: settings.providerTitle)
                }
            }
            ForEach(settings.favorites) { favorite in
                let provider = settings.providerTitle(for: favorite.choice.provider)
                Button {
                    settings.select(favorite: favorite)
                    if !settings.hasKey { manage() }
                } label: {
                    if favorite.id == current { Label(favorite.title, systemImage: "checkmark") } else { Text(favorite.title) }
                    Text(settings.hasKey(for: favorite.choice.provider) ? provider : String(localized: "\(provider) · 未保存 Key"))
                }
            }
        }
        Section {
            Button { settings.toggleFavoriteForCurrent() } label: {
                Label(settings.currentIsFavorite ? "取消收藏当前模型" : "收藏当前模型",
                      systemImage: settings.currentIsFavorite ? "star.slash" : "star")
            }
            Button(action: manage) { Label("助手设置…", systemImage: "slider.horizontal.3") }
        }
    }

    @ViewBuilder private var thinking: some View {
        Picker("思考强度", selection: Binding(get: { settings.effectiveThinking }, set: { settings.select(thinking: $0) })) {
            ForEach(settings.supportedThinking.reversed()) { level in
                Text(level.title).tag(level)
            }
        }
        .pickerStyle(.inline)
        if settings.thinkingIsAssumed {
            Section { Text("这个模型是否支持推理无从得知，不支持时由服务端忽略") }
        }
    }

    /// One half of the chip; the two share the capsule drawn behind them.
    private func half(_ title: String, tint: Color, leading: CGFloat, trailing: CGFloat) -> some View {
        Text(verbatim: title).lineLimit(1)
            .balancedFont(size: 13)
            .foregroundStyle(tint)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
    }
}

/// The conversation's rows: what each one shows, and the SwiftUI that draws it.
/// Kept beside the row views, which are private to this file. A value, so its
/// closures need no `self` of their own; everything it does goes to the model.
@MainActor
struct LedgerAgentRowBuilder {
    let model: LedgerAgentChatModel

    var conversation: LedgerAgentConversation { model.conversation }
    var sessions: LedgerAgentSessions { model.sessions }
    var session: LedgerSession { model.session }
    var settings: LedgerAgentSettings { model.settings }
    var mascots: LedgerAgentMascotDock { model.mascots }
    var editing: UUID? { model.editing }
    var canStartVersion: Bool { model.canStartVersion }
    var accountLabels: [String: String] { model.accountLabels }
    var accountLabelsVersion: Int { model.accountLabelsVersion }
    var crashReport: String? { model.crashReport }

    func send(_ text: String, clearsComposer: Bool = true) { model.send(text, clearsComposer: clearsComposer) }
    func ask(_ question: String) { model.ask(question) }
    func undo(_ message: LedgerAgentMessage) { model.undo(message) }
    func copy(_ text: String) { model.copy(text) }
    func perform(_ action: LedgerAgentBranchAction) { model.perform(action) }
    func startEditing(_ message: LedgerAgentMessage) { model.startEditing(message) }
    func previewDraft(in message: LedgerAgentMessage) { model.previewDraft(in: message) }
    func summarize() { model.summarize() }

    /// Shown once after the native core aborted the app during a turn.
    func crashBand(_ report: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("上次回答时 App 意外退出").balancedFont(size: 15, weight: .medium).foregroundStyle(LedgerAgentPalette.expense)
            Text("下面是设备端引擎留下的诊断信息，不含 API Key。复制后发给开发者可以定位原因。")
                .balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.meta)
            ScrollView {
                Text(report).balancedMono(size: 11).foregroundStyle(LedgerAgentPalette.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            HStack(spacing: 10) {
                Button("复制诊断信息") { UIPasteboard.general.string = report }.buttonStyle(.balanced(.outline))
                Button("关闭") { model.crashReport = nil }.buttonStyle(.balanced(.quiet))
            }
        }
        .balancedBand()
        .accessibilityIdentifier("ledger-agent-crash")
    }

    /// The rows of the conversation, each with what it shows, so the list
    /// draws again only those that changed.
    func rows() -> [LedgerAgentListRow] {
        var rows: [LedgerAgentListRow] = []
        if let crashReport {
            rows.append(.init(id: "crash", token: crashReport) { crashBand(crashReport) })
        }
        let last = conversation.messages.last?.id
        for message in conversation.messages {
            let versions = conversation.versions(of: message.id)
            switch message.role {
            case .user:
                let token = QuestionToken(message: message, editing: editing == message.id,
                                          running: conversation.isRunning, canStart: canStartVersion,
                                          canBranch: conversation.canBranch, version: versions.index,
                                          versions: versions.count,
                                          earlierAnswers: conversation.answersBeside(message.id))
                rows.append(.init(id: message.id.uuidString, token: token) { question(message) })
            case .assistant:
                let token = AnswerToken(message: message,
                                        asksNow: message.id == last && !conversation.isRunning && !sessions.busyElsewhere,
                                        undoing: conversation.undoing == message.id,
                                        canUndo: conversation.canUndo(message),
                                        undoFailure: conversation.undoFailure?.message == message.id
                                            ? conversation.undoFailure?.text : nil,
                                        undoingSettings: conversation.undoingSettings == message.id,
                                        canUndoSettings: conversation.canUndoAppSettings(message),
                                        canStart: canStartVersion, canBranch: conversation.canBranch,
                                        version: versions.index, versions: versions.count,
                                        shares: session.amountsVisible, labels: accountLabelsVersion)
                rows.append(.init(id: message.id.uuidString, token: token) { answer(message) })
            }
        }
        if let notice = conversation.restoredNotice {
            rows.append(.init(id: "notice", token: notice) {
                Text(notice).balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.secondary)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LedgerAgentPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
                    .accessibilityIdentifier("ledger-agent-restored-notice")
            })
        }
        if let pending = conversation.pending {
            let busy = conversation.isRunning
            rows.append(.init(id: "change", token: ChangeToken(pending: pending, busy: busy)) {
                LedgerAgentChangeCard(pending: pending, isBusy: busy,
                                      onWrite: conversation.write, onDiscard: conversation.discard)
            })
        } else if let written = conversation.written,
                  conversation.messages.last(where: { $0.role == .assistant })?.write == nil {
            // Written without a record to undo it by.
            rows.append(.init(id: "written", token: written.files.count) {
                Label(String(localized: "已写入账本 · \(written.files.count) 个文件"), systemImage: "checkmark")
                    .balancedFont(size: 13).foregroundStyle(LedgerAgentPalette.meta)
            })
        }
        if !conversation.isRunning, conversation.answerCount >= LedgerAgentRecap.minimumAnswers || conversation.recap != nil {
            let token = RecapToken(recap: conversation.recap, current: conversation.recapIsCurrent,
                                   working: conversation.recapping, error: conversation.recapError)
            rows.append(.init(id: "recap", token: token) {
                LedgerAgentRecapCard(recap: token.recap, isCurrent: token.current,
                                     isWorking: token.working, error: token.error,
                                     onSummarize: summarize)
            })
        }
        switch conversation.phase {
        case .idle: break
        case let .running(since):
            // The slot watches the running turn itself; the list follows it
            // as it grows.
            let step = conversation.step
            rows.append(.init(id: "live", token: LiveToken(since: since, step: step)) {
                LedgerAgentLiveSlot(feed: conversation.liveFeed, conversation: conversation,
                                    step: step, since: since, mascots: mascots)
            })
        case let .failed(error, question):
            rows.append(.init(id: "failure", token: FailureToken(error: error, question: question)) {
                failure(error, question: question)
            })
        }
        return rows
    }

    private struct QuestionToken: Equatable {
        let message: LedgerAgentMessage
        let editing, running, canStart, canBranch: Bool
        let version, versions, earlierAnswers: Int
    }

    private struct AnswerToken: Equatable {
        let message: LedgerAgentMessage
        let asksNow, undoing, canUndo: Bool
        let undoFailure: String?
        let undoingSettings, canUndoSettings, canStart, canBranch: Bool
        let version, versions: Int
        let shares: Bool
        /// The category names the answer's cards show, so a rename or a new
        /// category redraws them.
        let labels: Int
    }

    private struct ChangeToken: Equatable {
        let pending: LedgerAgentPendingEdit
        let busy: Bool
    }

    private struct RecapToken: Equatable {
        let recap: LedgerAgentRecap?
        let current, working: Bool
        let error: String?
    }

    private struct LiveToken: Equatable {
        let since: Date
        let step: LedgerAgentStep?
    }

    private struct FailureToken: Equatable {
        let error: LedgerAgentError
        let question: String
    }

    func answer(_ message: LedgerAgentMessage) -> some View {
        let asksNow = message.id == conversation.messages.last?.id && !conversation.isRunning && !sessions.busyElsewhere
        let undoFailure = conversation.undoFailure?.message == message.id ? conversation.undoFailure?.text : nil
        return VStack(alignment: .leading, spacing: 6) {
            // Equatable, so the page redrawing for a keystroke, the keyboard
            // or the running turn leaves the answers above it alone.
            LedgerAgentAnswer(
                message: message,
                asksNow: asksNow,
                undoing: conversation.undoing == message.id,
                canUndo: conversation.canUndo(message),
                undoFailure: undoFailure,
                undoingSettings: conversation.undoingSettings == message.id,
                canUndoSettings: conversation.canUndoAppSettings(message),
                onMemory: { model.present(.memory) },
                onRecord: { previewDraft(in: message) },
                onAnswer: { send($0, clearsComposer: false) },
                onAsk: { ask($0) },
                onUndo: { undo(message) },
                onUndoSettings: { conversation.undoAppSettings(message) })
                .equatable()
                .environment(\.ledgerAccountLabels, accountLabels)
            // No context menu over the answer: a long press there selects
            // its text, tool sources and errors, as everywhere else.
            answerActions(message)
        }
    }

    /// Copy, regenerate and share under a finished answer, and the switch
    /// between its versions when it was regenerated. A long press on copy
    /// offers the reply without its Markdown.
    func answerActions(_ message: LedgerAgentMessage) -> some View {
        let versions = conversation.versions(of: message.id)
        // 豆豆 stands at the start of the latest reply's row, in room the row
        // has anyway; the row gives it back when the next question is sent.
        let latest = message.id == conversation.messages.last?.id
        return HStack(spacing: 0) {
            if latest {
                LedgerAgentAnswerMascot(dock: mascots, id: message.id)
                    // The row starts 12pt left of the text for its buttons'
                    // touch area; the body, narrower than its square, lines
                    // up with the text.
                    .padding(.leading, 7)
                    .transition(.opacity)
            }
            if !message.text.isEmpty {
                Menu {
                    Button { copy(LedgerAgentReplyText.plainText(message.text)) } label: {
                        Label("复制为纯文本", systemImage: "text.alignleft")
                    }
                } label: {
                    actionIcon("doc.on.doc")
                } primaryAction: {
                    copy(message.text)
                }
                .menuIndicator(.hidden)
                .accessibilityLabel("复制")
                .accessibilityAction(named: "复制为纯文本") { copy(LedgerAgentReplyText.plainText(message.text)) }
                .accessibilityIdentifier("ledger-agent-copy")
            }
            actionButton("重新生成", systemImage: "arrow.clockwise", identifier: "ledger-agent-regenerate") {
                perform(.regenerate(message.id))
            }
            .disabled(!canStartVersion)
            // Shared text carries the amounts the privacy mask hides.
            if session.amountsVisible, !message.text.isEmpty {
                ShareLink(item: message.text) { actionIcon("square.and.arrow.up") }
                    .accessibilityLabel("分享")
                    .accessibilityIdentifier("ledger-agent-share")
            }
            Spacer(minLength: 8)
            if versions.count > 1 {
                LedgerAgentVersionSwitch(index: versions.index, count: versions.count, enabled: conversation.canBranch) {
                    perform(.switchVersion(message.id, $0))
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, -12)
        .ledgerAnimation(LedgerMotion.swap, value: latest)
        .accessibilityIdentifier("ledger-agent-answer-actions")
    }

    /// A question, with edit beside it, and the switch between its versions
    /// when it was edited. Its text stays selectable on a long press.
    func question(_ message: LedgerAgentMessage) -> some View {
        let versions = conversation.versions(of: message.id)
        let earlierAnswers = conversation.answersBeside(message.id)
        return VStack(alignment: .trailing, spacing: 4) {
            LedgerAgentQuestion(text: message.text, attachments: message.attachments,
                                isEditing: editing == message.id)
            HStack(spacing: 4) {
                if editing != message.id, !conversation.isRunning {
                    Button { startEditing(message) } label: {
                        Image(systemName: "pencil").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(LedgerAgentPalette.meta)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canStartVersion)
                    .accessibilityLabel("编辑后重新发送")
                    .accessibilityIdentifier("ledger-agent-edit-question")
                }
                // A regenerate that failed or stopped before replying leaves
                // the question without an answer; the earlier ones are kept.
                if earlierAnswers > 0, !conversation.isRunning {
                    Button { perform(.latestAnswer(message.id)) } label: {
                        Label("回到之前的回答", systemImage: "arrow.uturn.backward")
                            .balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.secondary)
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!conversation.canBranch)
                    .accessibilityIdentifier("ledger-agent-latest-answer")
                }
                if versions.count > 1 {
                    LedgerAgentVersionSwitch(index: versions.index, count: versions.count, enabled: conversation.canBranch) {
                        perform(.switchVersion(message.id, $0))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    func actionButton(_ label: LocalizedStringKey, systemImage: String, identifier: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) { actionIcon(systemImage) }
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
    }

    func actionIcon(_ systemImage: String) -> some View {
        Image(systemName: systemImage).font(.system(size: 13, weight: .medium))
            .foregroundStyle(LedgerAgentPalette.meta)
            .frame(width: 40, height: 36)
            .contentShape(Rectangle())
    }

    func failure(_ error: LedgerAgentError, question: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                LedgerAgentMascotSlot(dock: mascots, place: .failure, state: .error)
                    .padding(.leading, -5)
                Text(error.headline)
                    .balancedFont(size: 15, weight: .medium).foregroundStyle(LedgerAgentPalette.expense)
            }
            Text(failureDetail(error)).balancedFont(size: 13.5).foregroundStyle(LedgerAgentPalette.secondary)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                // With the purchase switched off no button leads to it: the
                // error says what happened and 重试 is all there is.
                if case .quotaExceeded = error {
                    if LedgerAssistantAccess.purchasesEnabled {
                        Button("查看额度与订阅") { model.present(.unlock) }.buttonStyle(.balanced(.outline))
                            .accessibilityIdentifier("ledger-agent-subscribe")
                    }
                } else if error == .locked {
                    if LedgerAssistantAccess.purchasesEnabled {
                        Button("查看购买方案") { model.present(.unlock) }.buttonStyle(.balanced(.outline))
                            .accessibilityIdentifier("ledger-agent-subscribe")
                    }
                } else if case .invalidKey = error {
                    if LedgerAgentSettings.shared.usesBuiltinService {
                        if LedgerAssistantAccess.purchasesEnabled {
                            Button("查看订阅") { model.present(.unlock) }.buttonStyle(.balanced(.outline))
                        }
                    } else {
                        Button("去更新 Key") { model.present(.settings(modelOnly: false)) }.buttonStyle(.balanced(.outline))
                    }
                } else if error == .notConfigured {
                    Button("设置模型与 Key") { model.present(.settings(modelOnly: false)) }.buttonStyle(.balanced(.outline))
                }
                Button("重试") { send(question) }.buttonStyle(.balanced(.primary))
                    .accessibilityIdentifier("ledger-agent-retry")
            }
            .padding(.top, 4)
        }
        .accessibilityIdentifier("ledger-agent-error")
    }

    func failureDetail(_ error: LedgerAgentError) -> String {
        let reason = switch error {
        case .notConfigured: String(localized: "还没有为当前服务商保存 API Key。")
        case .locked: String(localized: "买断或订阅后，可以使用助手和自己的 API Key。")
        case let .invalidKey(message): String(localized: "API Key 无效或已过期。") + " " + message
        case .quotaExceeded: LedgerAgentError.quotaExceededAdvice
        case let .failed(message): message
        case .interrupted:
            (LedgerAgentBackgroundRun.shared.interruptionCause.map { $0 + String(localized: "。") } ?? "")
                + String(localized: "草稿里已有的改动会保留，点重试接着做。")
        }
        return reason + " " + String(localized: "账本没有被写入，问题还在输入框里。")
    }
}

extension LedgerAgentChatModel {
    /// The rows of the conversation, each with what it shows, so the list
    /// draws again only those that changed.
    func listRows() -> [LedgerAgentListRow] { LedgerAgentRowBuilder(model: self).rows() }
}

#endif
