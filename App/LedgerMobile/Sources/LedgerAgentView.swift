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
    /// Shared, so a turn keeps going when this page closes or the app leaves
    /// the screen; `LedgerAgentBackgroundRun` holds it while it runs there.
    @ObservedObject private var sessions = LedgerAgentSessions.shared
    @ObservedObject private var settings = LedgerAgentSettings.shared
    /// The history drawer, moved by UIKit (`LedgerAgentDrawerShell`).
    @StateObject private var drawer = LedgerAgentDrawerState()
    /// 豆豆, the one on this page: it outlives a conversation's screen, so
    /// 新对话 can send it back over the greeting.
    @StateObject private var mascots = LedgerAgentMascotDock()

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// iPad's full and wide widths, where the split view's sidebar holds the
    /// left edge and history opens as a sheet rather than a second panel
    /// beside it.
    private var regular: Bool { horizontalSizeClass == .regular }

    var body: some View {
        history
        // The page draws its own glass bar, in every width.
        .toolbar(.hidden, for: .navigationBar)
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
            // The lock and privacy cover hide this page; the conversations
            // stay, so a turn sent before leaving the app still lands here.
            // Another ledger has its own history.
            .task(id: session.localRepository?.descriptor.id) {
                if let repository = session.localRepository {
                    sessions.bind(ledger: repository.descriptor.id, storage: .live(repository))
                    // 演示模式's made-up history stays out of the user's iCloud.
                    if !session.isDemoMode { LedgerAgentCloudSync.shared.attach(repository) }
                    // The memory branch of a Git ledger syncs once the
                    // assistant opens, whether or not iCloud does.
                    LedgerAgentMemorySync.shared.attach(repository)
                    // After the bind, so AI 开账's greeting opens the new
                    // ledger's conversation instead of being dropped as the
                    // previous ledger's.
                    sessions.takeOpening()
                }
            }
            // A question from Siri, a shortcut or a ledger://agent?q= link
            // starts a conversation of its own, unless one is answering.
            .task(id: session.pendingAgentQuestion?.id) {
                guard let question = session.takePendingAgentQuestion() else { return }
                if !sessions.current.isRunning, !sessions.busyElsewhere { sessions.startNew() }
                sessions.queuedQuestion = question
            }
            // Files the share sheet sent here start a conversation of their
            // own, unless one is answering; they wait in their inbox till then.
            .task(id: "\(session.localRepository?.descriptor.id.uuidString ?? "")#\(session.sharedAgentRevision)") {
                await takeSharedFiles()
            }
    }

    private var chatPage: some View {
        LedgerAgentChatScreen(isRoot: isRoot, onClose: onClose, conversation: sessions.current, drawer: drawer,
                              mascots: mascots)
            .id(sessions.current.id)
            // 豆豆 in the air between the greeting and a reply's side.
            .overlay { LedgerAgentMascotFlightLayer(dock: mascots) }
            // Capsule buttons and round cards, to sit with the glass bars.
            .balancedRoundedControls()
    }

    /// History beside the page. In a compact width it is a drawer the page
    /// moves aside for, into a card; a drag from the leading edge opens it on
    /// a root page, and a pushed one leaves that edge to the system's back
    /// swipe, as does a page pushed from it. In a regular width it is a
    /// sheet: one panel on the left at a time, the split view's sidebar.
    @ViewBuilder private var history: some View {
        if regular {
            chatPage
                .environment(\.ledgerChromeDrawsOwnBar, true)
                .sheet(isPresented: $drawer.sheetShown, onDismiss: drawer.sheetDismissed) {
                    // Built at each open, so a search starts empty.
                    LedgerAgentHistoryView(sharesText: session.amountsVisible, closings: 0, actions: drawer.actions)
                        .background(LedgerAgentPalette.page.ignoresSafeArea())
                        .ledgerPrivacyProtectedSheet()
                }
        } else {
            LedgerAgentDrawerShell(state: drawer, edgeOpens: isRoot && settings.isReady && drawer.route == nil,
                                   drawerKey: session.amountsVisible,
                                   revealsWhileInactive: session.authenticationRevealsInactiveScene) {
                chatPage
            } drawer: { closings in
                LedgerAgentHistoryView(sharesText: session.amountsVisible, closings: closings, actions: drawer.actions)
            }
            // The controller lays the page and the drawer out over the whole
            // screen and lets the page meet the keyboard itself, so the
            // keyboard never resizes the shell.
            .ignoresSafeArea()
        }
    }

    /// A place picked in the drawer, on this page's stack.
    @ViewBuilder private func drawerPage(_ route: LedgerAgentDrawerRoute) -> some View {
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

    private func takeSharedFiles() async {
        guard session.localRepository != nil, sessions.queuedShare == nil else { return }
        let waiting = await Task.detached(priority: .userInitiated) {
            (try? LedgerSharedImportInbox.appInbox(.agent).items()) ?? []
        }.value
        let items = waiting.filter { !sessions.takenShares.contains($0.id) }
        guard !items.isEmpty, sessions.queuedShare == nil,
              !sessions.current.isRunning, !sessions.busyElsewhere else { return }
        sessions.takenShares.formUnion(items.map(\.id))
        sessions.startNew()
        sessions.queuedShare = LedgerAgentSharedDelivery(items: items)
    }

}

private struct LedgerAgentChatScreen: View {
    var isRoot: Bool
    var onClose: (() -> Void)?
    @ObservedObject var conversation: LedgerAgentConversation
    /// Not observed: opening and closing the drawer redraws nothing here.
    let drawer: LedgerAgentDrawerState
    /// Not observed either: only the places 豆豆 stands redraw when it moves.
    let mascots: LedgerAgentMascotDock
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var settings = LedgerAgentSettings.shared
    @ObservedObject private var sessions = LedgerAgentSessions.shared
    @ObservedObject private var starters = LedgerAgentStarters.shared
    @State private var draft = ""
    @State private var memoryPresented = false
    /// When the app last left the screen, for a recap on a long absence.
    @State private var awaySince: Date?
    @State private var settingsPresented = false
    /// Opens 模型与密钥 alone (the allowance and subscription) instead of the
    /// whole settings list.
    @State private var settingsModelOnly = false
    /// The purchase page: opened from the locked page, a spent allowance and
    /// a turn that the lock stopped.
    @State private var unlockPresented = false
    /// A Beancount draft from an answer, validated and waiting for 写入.
    @State private var draftPreview: PreparedBookkeepingChange?
    @State private var draftPreviewError: String?
    @State private var crashReport: String?
    @State private var choosingFiles = false
    /// The photo library is presented by the view, not from inside the attach
    /// menu: a picker nested in a `Menu` is dismissed with the menu and never
    /// appears, which made "从相册选截图或照片" look like a dead button.
    @State private var photoLibraryPresented = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var cameraPresented = false
    @State private var attaching = false
    @State private var attachError: String?
    @State private var inboxItems: [LedgerSharedImportInbox.Item] = []
    /// True while a drag from another app hovers the conversation.
    @State private var dropTargeted = false
    @FocusState private var composerFocused: Bool
    /// False while another tab is in front of this one.
    @Environment(\.ledgerTabSelected) private var tabSelected
    /// The keyboard's own height and the bottom inset the page was given,
    /// read by the dock alone. Switching input methods can leave the inset
    /// at a taller keyboard's height than the one on screen (the Pinyin
    /// keyboard's candidate bar is taller than the English keys): the dock
    /// then floated that far above the keyboard (`LedgerAgentKeyboardSlack`).
    @State private var keyboardInset = LedgerAgentKeyboardInset()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var voice = LedgerAgentVoiceRecorder()
    /// How the current dictation was started: by a tap, which keeps the
    /// recording bar in the dock until ✓, ✗ or send, or by holding the
    /// microphone button, which inserts on release.
    @State private var voiceMode: VoiceMode = .idle
    /// When the finger touched the microphone button, while it is down.
    @State private var voicePress: Date?
    /// The field's text before dictation began; the transcript is joined to
    /// it, so cancelling gives it back untouched.
    @State private var voiceBase = ""
    /// A finger on the resting field, which a long enough hold turns into a
    /// recording.
    @State private var fieldPress: FieldPress?
    @GestureState private var fieldTouching = false
    /// The question being edited in the composer, and what the composer held
    /// before, given back when the edit is cancelled.
    @State private var editing: UUID?
    @State private var draftBeforeEdit = ""
    /// The conversation being renamed from the bar's menu.
    @State private var renaming: LedgerAgentRenameTarget?
    /// A regenerate, edit or switch waiting for the user's word.
    @State private var confirming: BranchConfirmation?
    /// Counts copies, for the haptic.
    @State private var copies = 0
    /// What has already run on this screen's first appearance. The screen
    /// appears again each time a page pushed over it is swiped away, and
    /// redoing the work then (a keychain read, the inbox and crash files, a
    /// redraw of the whole conversation for the greeting's clock) ran on
    /// the first frames of the swipe and made it stutter.
    @State private var firstAppearance = LedgerAgentFirstAppearance()

    /// Checks the Beancount draft in an answer against the ledger, the same way
    /// a pasted .bean file is, and shows the diff before anything is written.
    private func previewDraft(in message: LedgerAgentMessage) {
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
                draftPreview = prepared
            } catch {
                draftPreviewError = error.localizedDescription
            }
        }
    }

    private enum BranchAction {
        case regenerate(UUID)
        case edit(UUID, String)
        case switchVersion(UUID, Int)
        case latestAnswer(UUID)
    }

    private struct BranchConfirmation: Identifiable {
        let id = UUID()
        let action: BranchAction
        let warning: LedgerAgentBranchWarning
    }

    // The page is built in steps (page, presented, lifecycle, body) so the
    // type checker sees a few short modifier chains instead of one long one.
    private var page: some View {
        Group {
            if settings.isLocked {
                LedgerAssistantLockedView { unlockPresented = true }
            } else if settings.isReady {
                chat
            } else if settings.isConfigured {
                ScrollView {
                    LedgerAIConsentView { settingsModelOnly = true; settingsPresented = true }
                        .padding(.top, 24)
                }
            } else {
                LedgerAgentIntro { settingsPresented = true }
            }
        }
        .background(LedgerAgentPalette.page)
        // The page's bottom safe area: the keyboard's inset while it is up,
        // the home indicator's when it is down. Read here, outside the dock's
        // own inset, and not from the keyboard's frame it was given.
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottom in
            keyboardInset.page = bottom
        }
        // No heading over a conversation: the bar is a row of round buttons,
        // the way the assistant reads as a chat rather than a page. History
        // sits on the left, 新对话 and model settings on the right; a
        // conversation's name and its rename live in the history drawer, where
        // the sessions are.
        .terminalPageChrome(String(localized: "账本助手"), isRoot: isRoot, showsSync: false,
                            actions: AnyView(actions), showsTitle: false,
                            leadingActions: settings.isReady ? AnyView(historyButton) : nil,
                            centerTitle: settings.isReady
                                ? AnyView(LedgerAgentBarTitle(text: conversationIsFresh
                                    ? String(localized: "新对话") : sessions.title(of: conversation)))
                                : nil)
    }

    private var presented: some View {
        page
        .sheet(isPresented: $settingsPresented, onDismiss: { settingsModelOnly = false }) {
            NavigationStack { LedgerAgentSettingsView(modelOnly: settingsModelOnly) }
                .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $unlockPresented) {
            NavigationStack { LedgerAssistantUnlockView(showsDone: true) }
                .ledgerPrivacyProtectedSheet()
        }
        .task { await LedgerAssistantStore.shared.refreshAllowanceIfStale() }
        // The context meter and compaction need the model's window, which only
        // the provider's list gives for most models; read it once, quietly.
        // Keyed on the saved key too: a key saved after the endpoint and model
        // were filled in must still start the read.
        .task(id: settings.contextWindowTaskID) { await settings.learnContextWindow() }
        .sheet(isPresented: $memoryPresented) {
            NavigationStack { LedgerAgentMemoryView() }
                .ledgerPrivacyProtectedSheet()
        }
        .ledgerAgentRenameAlert($renaming)
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: LedgerAgentAttachments.pickerTypes,
                      allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls): attach(urls.map { .file($0) })
            case let .failure(error): attachError = error.localizedDescription
            }
        }
        .photosPicker(isPresented: $photoLibraryPresented, selection: $photoItems,
                      maxSelectionCount: 6, matching: .images)
        .fullScreenCover(isPresented: $cameraPresented) {
            LedgerCameraPicker { data in
                attach([.imageData(data, suggestedName: String(localized: "票据照片") + ".jpg")])
            }
            .ignoresSafeArea()
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            attach(items.map { .photo($0) })
        }
        .fullScreenCover(item: $draftPreview) { prepared in
            BookkeepingPreviewView(preview: prepared) { _ in
                draftPreview = nil
            }
        }
        .alert("无法写入这段草稿", isPresented: Binding(get: { draftPreviewError != nil },
                                                set: { if !$0 { draftPreviewError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(draftPreviewError ?? "")
        }
        .alert(confirming.map { confirmationTitle($0.warning) } ?? "", isPresented: confirmingPresented,
               presenting: confirming) { confirmation in
            Button("继续") { perform(confirmation.action, confirmed: true) }
                .accessibilityIdentifier("ledger-agent-branch-continue")
            Button("取消", role: .cancel) {}
        } message: { confirmation in
            Text(confirmationMessage(confirmation))
        }
        .sensoryFeedback(.success, trigger: copies)
    }

    private var lifecycle: some View {
        presented
        // An edit belongs to its conversation.
        .onChange(of: conversation.id) { _, _ in cancelEditing() }
        .onAppear {
            drawer.openSettings = { settingsPresented = true }
            drawer.revise = { revise($0) }
            drawer.ask = { ask($0) }
            conversation.isOnScreen = tabSelected
            if tabSelected { LedgerAgentBackgroundRun.shared.conversationSeen() }
            resumeIfInterrupted()
            // Only past a minute: the greeting reads the hour, and a new
            // value redraws the whole page.
            let now = Date()
            if now.timeIntervalSince(greetingNow) >= 60 { greetingNow = now }
        }
        .onDisappear { conversation.isOnScreen = false }
        // As a tab the page stays mounted behind the others: it is on screen
        // only while its tab is the selected one.
        .onChange(of: tabSelected) { _, selected in
            conversation.isOnScreen = selected
            if selected {
                LedgerAgentBackgroundRun.shared.conversationSeen()
                resumeIfInterrupted()
            } else {
                composerFocused = false
            }
        }
        // A turn the system cut short goes on by itself once the user is
        // back on this screen with the ledger unlocked.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                resumeIfInterrupted()
                refreshInbox()
                // The empty state's greeting is read from this clock, so a
                // page left open across 11:00, 13:00 or 18:00 says the right
                // thing when the user comes back instead of at launch.
                greetingNow = Date()
            }
            if phase == .background { awaySince = Date() }
            if phase == .active, let away = awaySince {
                awaySince = nil
                if Date().timeIntervalSince(away) >= Self.recapAfterAbsence { recapIfWanted() }
            }
        }
        // A conversation reopened from the history is recapped on arrival,
        // and an empty one offers fresh suggestions — unless they are hidden,
        // in which case fetching them would be a model call nobody reads.
        .task(id: conversation.id) {
            guard firstAppearance.conversation != conversation.id else { return }
            firstAppearance.conversation = conversation.id
            if conversation.restored { recapIfWanted() }
            if conversation.messages.isEmpty, settings.suggestions { refreshStarters() }
            // Answers that landed while another conversation was on screen
            // get their name here.
            nameSession()
        }
        .onChange(of: conversation.messages.count) { _, _ in
            predictNext()
            nameSession()
        }
        // Turning the recommendations back on fills the empty state again;
        // the starters are cached per ledger, so this is only a fetch the
        // first time.
        .onChange(of: settings.suggestions) { _, on in
            if on, conversation.messages.isEmpty { refreshStarters() }
        }
        .onChange(of: session.privacyShielded) { _, shielded in
            if !shielded {
                resumeIfInterrupted()
                nameSession()
            }
        }
        // A turn found dead after a freeze is interrupted while the user
        // may already be looking.
        .onChange(of: conversation.phase) { _, phase in
            if case .failed(.interrupted, _) = phase { resumeIfInterrupted() }
        }
    }

    var body: some View {
        lifecycle
        .task {
            guard !firstAppearance.readCrashReport else { return }
            firstAppearance.readCrashReport = true
            guard crashReport == nil, let repository = session.localRepository else { return }
            crashReport = LedgerAgentCrashReport.take(
                runtimeRoot: repository.workspace.rootDirectory.appendingPathComponent("runtime"))
        }
        .task {
            guard !firstAppearance.readInbox else { return }
            firstAppearance.readInbox = true
            refreshInbox()
        }
        .onChange(of: sessions.queuedQuestion) { _, _ in sendQueuedQuestion() }
        .onAppear { sendQueuedQuestion() }
        .onChange(of: sessions.queuedShare) { _, _ in receiveSharedFiles() }
        .onChange(of: attaching) { _, busy in if !busy { receiveSharedFiles() } }
        .onAppear { receiveSharedFiles() }
        // Links in replies point into the ledger (a day's transactions, an
        // account, a search) and open the page they name.
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme?.lowercased() == "ledger" else { return .systemAction }
            session.openWidgetURL(url)
            return .handled
        })
        // 继续修改 on an artifact leaves a request naming it in the composer.
        .environment(\.ledgerAgentReviseArtifact, LedgerAgentReviseArtifact { revise($0) })
        .accessibilityIdentifier("ledger-agent")
    }

    /// Sends the question Siri or a shortcut left for this screen, or puts it
    /// in the composer when it cannot be sent yet.
    private func sendQueuedQuestion() {
        guard let question = sessions.queuedQuestion else { return }
        sessions.queuedQuestion = nil
        if settings.isReady, !conversation.isRunning, !sessions.busyElsewhere, !session.privacyShielded,
           settings.hasKey {
            send(question, clearsComposer: false)
        } else {
            draft = question
        }
    }

    /// Attaches the files another app shared to 账本助手 and asks what the
    /// user typed with them; without a request the files wait in the
    /// composer for one. They leave the share inbox either way, so a file
    /// that cannot be read is reported once instead of on every launch.
    private func receiveSharedFiles() {
        guard let delivery = sessions.queuedShare, !attaching, !conversation.isRunning,
              session.localRepository != nil else { return }
        sessions.queuedShare = nil
        attach(delivery.items.map { .shared($0) }) { _ in
            Task.detached(priority: .utility) {
                guard let inbox = try? LedgerSharedImportInbox.appInbox(.agent) else { return }
                for item in delivery.items { try? inbox.remove(item) }
            }
            if let note = delivery.note {
                sessions.queuedQuestion = note
            } else {
                composerFocused = true
            }
        }
    }

    /// Shown once after the native core aborted the app during a turn.
    private func crashBand(_ report: String) -> some View {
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
                Button("关闭") { crashReport = nil }.buttonStyle(.balanced(.quiet))
            }
        }
        .balancedBand()
        .accessibilityIdentifier("ledger-agent-crash")
    }

    /// 40pt round glass control, 16pt from the screen edge, as a chat app's
    /// floating top buttons are; before iOS 26 it is a sunken disc.
    private func circleButton(_ systemImage: String, label: LocalizedStringKey, identifier: String,
                              drawsGlass: Bool = true,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 17, weight: .medium))
                .foregroundStyle(LedgerAgentPalette.ink)
                .frame(width: 40, height: 40)
                .background {
                    if !LedgerGlass.isAvailable { Circle().fill(LedgerAgentPalette.sunken) }
                }
                .modifier(LedgerAgentCircleGlass(draws: drawsGlass))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private var moreMenu: some View {
        Menu {
            // What is done to this conversation; 新对话 is its own button
            // beside this menu.
            if !conversationIsFresh {
                Section {
                    Button { retitle() } label: {
                        Label(conversation.retitling ? "正在生成标题…" : "重新生成标题", systemImage: "arrow.clockwise")
                    }
                    .disabled(conversation.retitling || conversation.isRunning || conversation.answerCount == 0
                              || !settings.hasKey || session.privacyShielded)
                    .accessibilityIdentifier("ledger-agent-retitle")
                    Button {
                        renaming = .init(id: conversation.id, shown: sessions.title(of: conversation))
                    } label: {
                        Label("重命名", systemImage: "pencil")
                    }
                    .accessibilityIdentifier("ledger-agent-rename")
                }
            }
            Button { settingsPresented = true } label: { Label("助手设置", systemImage: "slider.horizontal.3") }
                .accessibilityIdentifier("ledger-agent-settings")
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 17, weight: .medium))
                .foregroundStyle(LedgerAgentPalette.ink)
                .frame(width: 40, height: 40)
                .background {
                    if !LedgerGlass.isAvailable { Circle().fill(LedgerAgentPalette.sunken) }
                }
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("更多")
        .accessibilityIdentifier("ledger-agent-more")
    }

    /// Asks the model for a new name for this conversation; one the user
    /// typed gives way to it, since they asked for it.
    private func retitle() {
        guard settings.hasKey, !session.privacyShielded,
              let repository = session.localRepository, let key = try? settings.apiKey() else { return }
        let choice = settings.choice, id = conversation.id
        Task {
            let name = await conversation.retitle { history in
                try await repository.agentSessionTitle(history: history, choice: choice, apiKey: key)
            }
            if name != nil {
                if sessions.customTitle(of: id) != nil { sessions.rename(id, to: "") }
                LedgerFeedback.success()
            } else {
                LedgerFeedback.error()
            }
        }
    }

    private var historyButton: some View {
        circleButton("sidebar.left", label: "历史对话", identifier: "ledger-agent-history") {
            drawer.open()
        }
    }

    /// Nothing asked, nothing running and no draft waiting: the conversation
    /// as it is when the page opens or after 新对话. One opened from history
    /// has messages, so it is never fresh.
    private var conversationIsFresh: Bool {
        conversation.messages.isEmpty && !conversation.isRunning && conversation.pending == nil
    }

    /// Two round buttons in the bar's one glass capsule once the conversation
    /// has begun: 新对话, then a menu (···) with what is done to this
    /// conversation (a new name from the model, or one typed) and 助手设置.
    /// An empty conversation shows only the menu. The close button follows
    /// when the assistant is a full-screen sheet.
    private var actions: some View {
        HStack(spacing: 0) {
            // The bar's trailing cluster already supplies the glass capsule
            // for its controls, so these are plain buttons inside it.
            if !conversationIsFresh {
                circleButton("square.and.pencil", label: "新对话", identifier: "ledger-agent-new",
                             drawsGlass: false) {
                    mascots.holdPlace()
                    sessions.startNew()
                }
                .transition(.scale.combined(with: .opacity))
            }
            moreMenu
            if let onClose {
                circleButton("xmark", label: "关闭", identifier: "ledger-agent-close", drawsGlass: false,
                             action: onClose)
            }
        }
        .ledgerAnimation(LedgerMotion.pop, value: conversationIsFresh)
    }

    // MARK: Conversation

    /// The conversation's UIKit list: its jump button and the scrolls the
    /// page asks of it (`LedgerAgentMessageList`).
    @StateObject private var listModel = LedgerAgentListModel()
    /// Counts the conversation's changes, so the list's rows are worked out
    /// again only after one, not for a keystroke or the keyboard.
    @State private var conversationRevision = LedgerAgentRevision()
    /// When the empty state last read the clock for its greeting.
    @State private var greetingNow = Date()
    /// 豆豆 over the greeting hops after a tap, for its hop's length.
    @State private var mascotCheer = false
    /// When a key was last typed, for 豆豆 on the greeting.
    @State private var typingNudge: Date?
    @State private var lastKeyAt = Date.distantPast

    /// The rows of the conversation, each with what it shows, so the list
    /// draws again only those that changed.
    private var listRows: [LedgerAgentListRow] {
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

    private var chat: some View {
        // The safe area here is the bar above and the composer (with the
        // keyboard) below; the list runs under both and keeps its content
        // clear of them with insets.
        LedgerAgentListHost(
            inputs: .init(revision: conversationRevision.value(of: conversation), editing: editing,
                          canStart: canStartVersion, busyElsewhere: sessions.busyElsewhere,
                          shares: session.amountsVisible, crash: crashReport, labels: accountLabelsVersion),
            running: conversation.isRunning, model: listModel, rows: { listRows },
            onTap: {
                // A touch on the conversation lets go of a row held open for
                // the model menu.
                if rowPinned { rowPinned = false }
            })
            .equatable()
        .onChange(of: conversation.messages.count) { _, _ in
            // Another version on screen: nothing was asked or answered,
            // and the user stays by the switch they tapped.
            guard !conversation.replacedByVersionChange else { return }
            let last = conversation.messages.last?.role
            // The question the user just sent is always shown.
            listModel.follow(force: last == .user)
            if last == .assistant, conversation.messages.last?.stopped == false { announceAnswer() }
        }
        .onChange(of: conversation.pending) { _, _ in listModel.follow() }
        .onChange(of: conversation.recap) { _, _ in listModel.follow() }
        .onChange(of: mascotHome, initial: true) { _, place in
            // 豆豆 rises with the greeting and stays in sight, unless Reduce
            // Motion fades the greeting out instead.
            mascots.settle(place, greetingHidden: reduceMotion && keyboardInset.keyboard > 0)
        }
        .onChange(of: conversation.phase) { _, phase in
            if case let .failed(_, question) = phase, draft.isEmpty { draft = question }
            // A question just sent follows its reply again.
            if case .running = phase { listModel.follow(force: true) } else { listModel.follow() }
        }
        // The empty state lies over the list, inside the composer's inset:
        // its room runs from the bar to the composer, and with the keyboard
        // up to the raised composer, so the greeting rises with it in the
        // keyboard's own spring. Laid out by SwiftUI rather than moved by
        // frames read off the screen, which were stale on the first focus
        // of a launch.
        .overlay {
            if conversation.messages.isEmpty && !conversation.isRunning {
                emptyState
            }
        }
        .overlay(alignment: .bottomTrailing) {
            LedgerAgentJumpButton(model: listModel)
                .padding(.trailing, 16)
                .padding(.bottom, 10)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composer
        }
        // Bills and screenshots can also be dragged in from Photos, Files
        // or another window (iPad, or the Mac build).
        .onDrop(of: Self.dropTypes, isTargeted: $dropTargeted) { providers in
            guard !providers.isEmpty else { return false }
            attachDropped(providers)
            return true
        }
        .overlay { if dropTargeted { dropHint } }
    }

    /// Where 豆豆 stands: over the greeting on the empty page, then beside
    /// the running turn, the failure, or the latest reply.
    private var mascotHome: LedgerAgentMascotPlace? {
        if conversation.messages.isEmpty && !conversation.isRunning { return .greeting }
        switch conversation.phase {
        case .running: return .live
        case .failed: return .failure
        case .idle: return conversation.messages.last(where: { $0.role == .assistant }).map { .answer($0.id) }
        }
    }

    private var accountLabels: [String: String] {
        TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
    }

    private var accountLabelsVersion: Int {
        TransactionCategoryPresentation.labelsVersion(accountLabels)
    }

    private func answer(_ message: LedgerAgentMessage) -> some View {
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
                onMemory: { memoryPresented = true },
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
    private func answerActions(_ message: LedgerAgentMessage) -> some View {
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
    private func question(_ message: LedgerAgentMessage) -> some View {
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

    private func actionButton(_ label: LocalizedStringKey, systemImage: String, identifier: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) { actionIcon(systemImage) }
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
    }

    private func actionIcon(_ systemImage: String) -> some View {
        Image(systemName: systemImage).font(.system(size: 13, weight: .medium))
            .foregroundStyle(LedgerAgentPalette.meta)
            .frame(width: 40, height: 36)
            .contentShape(Rectangle())
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        copies += 1
    }

    // MARK: Versions

    /// Regenerating and editing start a turn, so they also wait for another
    /// conversation's turn and for files being attached.
    private var canStartVersion: Bool { conversation.canBranch && !sessions.busyElsewhere && !attaching }

    private var confirmingPresented: Binding<Bool> {
        Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
    }

    /// Regenerates, edits or switches; asks first when written answers or an
    /// unreviewed draft would be replaced. Nothing is ever written here.
    private func perform(_ action: BranchAction, confirmed: Bool = false) {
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
        case let .needsConfirmation(warning): confirming = BranchConfirmation(action: action, warning: warning)
        case .started:
            if case .edit = action {
                finishEditing()
                composerSent()
            }
        case .refused: break
        }
    }

    private func confirmationTitle(_ warning: LedgerAgentBranchWarning) -> String {
        warning.contains(.written) ? String(localized: "已写入的改动不会撤销") : String(localized: "丢弃未确认的草稿？")
    }

    private func confirmationMessage(_ confirmation: BranchConfirmation) -> String {
        var lines: [String] = []
        if confirmation.warning.contains(.written) {
            let written = switch confirmation.action {
            case .regenerate: String(localized: "这些回答已写入账本，重新生成不会撤销写入。可以先在对应回答上撤销。")
            case .edit: String(localized: "这些回答已写入账本，编辑后重新发送不会撤销写入。可以先在对应回答上撤销。")
            case .switchVersion, .latestAnswer:
                String(localized: "这些回答已写入账本，切换版本不会撤销写入。可以先在对应回答上撤销。")
            }
            lines.append(written)
        }
        if confirmation.warning.contains(.unreviewedDraft) {
            lines.append(String(localized: "停止的回答可能在草稿里留下了没有确认过的改动，继续会丢弃草稿，账本不变。"))
        }
        return lines.joined(separator: "\n\n")
    }

    /// Puts the question in the composer; sending sends it as another
    /// version of that question.
    private func startEditing(_ message: LedgerAgentMessage) {
        guard canStartVersion else { return }
        if editing == nil { draftBeforeEdit = draft }
        editing = message.id
        draft = message.text
        composerFocused = true
    }

    /// Puts a request to change an artifact in the composer, for the user
    /// to say what to change.
    private func revise(_ artifact: LedgerAgentArtifactSpec) {
        cancelEditing()
        draft = artifact.revisionPrompt
        composerFocused = true
    }

    /// Leaves the edit and gives the composer back what it held.
    private func cancelEditing() {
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

    /// The question being edited and its number, while it is on screen.
    private var editedQuestion: (id: UUID, number: Int)? {
        guard let editing, let number = conversation.questionNumber(editing) else { return nil }
        return (editing, number)
    }

    private var editBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "pencil").font(.system(size: 11, weight: .semibold))
            Text("正在编辑第 \(editedQuestion?.number ?? 0) 个问题")
            Text("·").accessibilityHidden(true)
            Button("取消") { cancelEditing() }
                .buttonStyle(.plain)
                .foregroundStyle(LedgerAgentPalette.ink)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
                .accessibilityLabel("取消编辑")
                .accessibilityIdentifier("ledger-agent-edit-cancel")
        }
        .balancedFont(size: 12).foregroundStyle(LedgerAgentPalette.meta)
        .padding(.horizontal, 6)
        .accessibilityIdentifier("ledger-agent-edit-banner")
    }

    /// VoiceOver hears that the answer landed while the user is on this
    /// screen; elsewhere the notification says so.
    private func announceAnswer() {
        guard conversation.isOnScreen, scenePhase == .active else { return }
        AccessibilityNotification.Announcement(String(localized: "回答好了")).post()
    }

    private static let dropTypes: [UTType] = [.image, .fileURL]

    /// A recap is written when the user comes back after this long.
    private static let recapAfterAbsence: TimeInterval = 10 * 60

    /// The page before the first question: 豆豆, a greeting for the time of
    /// day, one question that carries it on, and the starters as pills, all
    /// on one centre line. 豆豆 is the launch screen's, landed here. The
    /// starters, and the refresh beside them, follow the 显示推荐问题 switch.
    private var emptyState: some View {
        LedgerAgentEmptyStateRoom(inset: keyboardInset) {
            greetingHead
            if settings.suggestions, settings.assists || !starters.suggestions.isEmpty {
                starterPills
                    .modifier(LedgerAgentStarterFade(inset: keyboardInset))
            }
        }
    }

    /// 豆豆, the greeting and its question: what stays on the empty page while
    /// the keyboard is up, risen into the room above the raised composer.
    private var greetingHead: some View {
        VStack(spacing: 8) {
            // 豆豆 at the launch screen's size, so the hand-off only moves
            // it. It stands in the middle of its 64-unit square, about 8pt
            // above its frame's foot; the negative padding takes most of
            // that back. A fixed size: it is a character, not
            // text, and a centred column keeps it over the greeting at any
            // type size. Tapping it gets a hop. While the field is being
            // written in, its eyes drop to it and each key nudges its sprout.
            LedgerAgentMascotSlot(dock: mascots, place: .greeting, state: mascotCheer ? .success : .idle, size: 96,
                                  attention: composerFocused ? .composer : .none, nudge: typingNudge,
                                  onTap: cheerMascot)
                // Where the launch cover's mark lands (`LedgerLaunchHandoff`).
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    LedgerLaunchHandoff.greetingMark = tabSelected ? frame : nil
                }
                .onDisappear { LedgerLaunchHandoff.greetingMark = nil }
                // The launch cover's mark stands in for this one while it lands.
                .opacity(LedgerLaunchHandoff.flight.landing ? 0 : 1)
                .padding(.bottom, -6)
                .accessibilityHidden(true)
            Text(Self.greeting(at: greetingNow))
                .balancedFont(size: 28, weight: .semibold, relativeTo: .title)
                .tracking(-0.4)
                .foregroundStyle(LedgerAgentPalette.ink)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            Text("今天想查点什么？").balancedFont(size: 15)
                .foregroundStyle(LedgerAgentPalette.meta)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .modifier(LedgerAgentGreetingFade(inset: keyboardInset))
    }

    /// The starters, and the refresh beside them, under the greeting.
    private var starterPills: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Text("试试").balancedFont(size: 12.5, weight: .medium)
                    .foregroundStyle(LedgerAgentPalette.meta)
                if starters.loading {
                    ProgressView().controlSize(.mini)
                } else if settings.assists {
                    Button { refreshStarters(force: true) } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(LedgerAgentPalette.meta)
                            .frame(width: 32, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("换一批")
                    .accessibilityIdentifier("ledger-agent-starters-refresh")
                }
            }
            .padding(.top, 14)
            ForEach(starters.suggestions, id: \.self) { suggestion in
                Button { send(suggestion) } label: {
                    Text(suggestion)
                        .balancedFont(size: 14.5).foregroundStyle(LedgerAgentPalette.ink)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Capsule().fill(LedgerAgentPalette.sunken))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// The empty state's greeting. Only the hour matters, and only the user's
    /// own clock: 05-11 早上好, 11-13 中午好, 13-18 下午好, 18-05 晚上好.
    /// `greetingNow` is refreshed on appear and on every return to the
    /// foreground, so the boundary is crossed when the page is looked at
    /// again rather than frozen at launch.
    private static func greeting(at date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<11: String(localized: "早上好")
        case 11..<13: String(localized: "中午好")
        case 13..<18: String(localized: "下午好")
        default: String(localized: "晚上好")
        }
    }

    /// A tap on 豆豆: one hop and a flower, then back to waiting.
    private func cheerMascot() {
        guard !mascotCheer else { return }
        mascotCheer = true
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            mascotCheer = false
        }
    }

    private func failure(_ error: LedgerAgentError, question: String) -> some View {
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
                        Button("查看额度与订阅") { unlockPresented = true }.buttonStyle(.balanced(.outline))
                            .accessibilityIdentifier("ledger-agent-subscribe")
                    }
                } else if error == .locked {
                    if LedgerAssistantAccess.purchasesEnabled {
                        Button("查看购买方案") { unlockPresented = true }.buttonStyle(.balanced(.outline))
                            .accessibilityIdentifier("ledger-agent-subscribe")
                    }
                } else if case .invalidKey = error {
                    if LedgerAgentSettings.shared.usesBuiltinService {
                        if LedgerAssistantAccess.purchasesEnabled {
                            Button("查看订阅") { unlockPresented = true }.buttonStyle(.balanced(.outline))
                        }
                    } else {
                        Button("去更新 Key") { settingsPresented = true }.buttonStyle(.balanced(.outline))
                    }
                } else if error == .notConfigured {
                    Button("设置模型与 Key") { settingsPresented = true }.buttonStyle(.balanced(.outline))
                }
                Button("重试") { send(question) }.buttonStyle(.balanced(.primary))
                    .accessibilityIdentifier("ledger-agent-retry")
            }
            .padding(.top, 4)
        }
        .accessibilityIdentifier("ledger-agent-error")
    }

    private func failureDetail(_ error: LedgerAgentError) -> String {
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

    /// Shift-Return on a hardware keyboard asked for the newline the field is
    /// about to get, so it is not read as Return.
    @State private var newlineRequested = false

    /// The dock is in use: the field is focused, or there is something to
    /// send (a draft, a question being edited, an attachment chosen or being
    /// read). It is two rows then, and one row otherwise.
    ///
    /// A tap in the field opens the second row at once, before anything is
    /// typed, and losing focus folds it again unless something is left to
    /// send. The one exception is the model chip on that row: its menu takes
    /// the focus when it opens, and folding the row would take the menu away
    /// with it. A touch on the row therefore holds it open (`rowPinned`)
    /// until a model is chosen, the field is focused again, or the
    /// conversation is touched.
    private var composerExpanded: Bool {
        rowPinned || composerFocused || !draft.isEmpty || editedQuestion != nil
            || !conversation.staged.isEmpty || attaching || voiceDocked
    }

    /// The second row is being used while the field is not focused.
    @State private var rowPinned = false

    /// A question went out: the dock returns to one row. The focus goes with
    /// it, since a focused field is an open dock, so the keyboard comes down
    /// and the answer has the page.
    private func composerSent() {
        rowPinned = false
        composerFocused = false
    }

    /// The floating dock, 16pt in from either edge. At rest it is one row:
    /// the attach button, the field and the solid send circle, all inside the
    /// one glass capsule. With something to send it grows a second row under
    /// the field with the model and thinking chip and the context meter, and
    /// the field takes the row's whole width. The attach button and the send
    /// circle are pinned to the bottom corners in both states, so they never
    /// move or change identity and always sit on the dock's last row; each
    /// row leaves room for them in turn. The hints and attachment chips above stay outside the
    /// dock, and the whole stack rides the keyboard through `safeAreaInset`.
    private var composer: some View {
        VStack(spacing: 8) {
            if sessions.busyElsewhere {
                Text("另一个对话正在回答，答完后才能在这里提问")
                    .balancedFont(size: 12).foregroundStyle(LedgerAgentPalette.meta)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
            }
            if editedQuestion != nil { editBanner }
            if !conversation.staged.isEmpty || attaching || attachError != nil { stagedFiles }
            if let failure = voice.failure { voiceFailureNotice(failure) }
            if let notice = voice.notice { voiceNotice(notice) }
            HStack(alignment: .bottom, spacing: 8) {
                VStack(spacing: 4) {
                    HStack(alignment: .bottom, spacing: 4) {
                        composerField
                        if let ghost {
                            // Puts the suggestion in the field for editing; the
                            // send button sends it as it is.
                            Button { draft = ghost; composerFocused = true } label: {
                                Image(systemName: "text.insert").font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(LedgerAgentPalette.meta)
                                    .frame(width: 32, height: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("编辑建议：\(ghost)")
                            .accessibilityIdentifier("ledger-agent-ghost-edit")
                        }
                        if !voiceDocked, !conversation.isRunning { voiceButton }
                    }
                    .padding(.leading, composerExpanded ? 9 : Self.sendReserve)
                    .padding(.trailing, composerExpanded ? 0 : Self.sendReserve)
                    if composerExpanded {
                        // Not in the hierarchy at rest, so nothing empty is left
                        // for VoiceOver or a keyboard to land on.
                        if voiceDocked {
                            LedgerVoiceBar(recorder: voice, onCancel: cancelVoice, onConfirm: { Task { await commitVoice() } })
                                .frame(minHeight: 40)
                                .padding(.leading, Self.sendReserve)
                                .transition(.opacity)
                        } else {
                            LedgerAgentQuickSwitch(usage: conversation.usage) { settingsPresented = true }
                                .frame(minHeight: 40)
                                .padding(.leading, Self.sendReserve)
                                .padding(.trailing, Self.sendReserve)
                                .transition(.opacity)
                                .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in rowPinned = true })
                        }
                    }
                }
                .overlay(alignment: .bottomLeading) { attachMenu }
                .overlay(alignment: .bottomTrailing) { sendButton }
                .padding(EdgeInsets(top: 5, leading: 5, bottom: 5, trailing: 5))
                .overlay {
                    if voiceMode == .fieldHold, voice.isActive {
                        LedgerVoiceFieldHold(recorder: voice)
                            .clipShape(RoundedRectangle(cornerRadius: Self.dockHeight / 2, style: .continuous))
                            .transition(.opacity)
                    }
                }
                .ledgerAnimation(.easeOut(duration: 0.15), value: voiceMode == .fieldHold && voice.isActive)
                .modifier(LedgerAgentDock())
                .overlay(alignment: .top) {
                    // Over the dock rather than in the stack, so it does not move
                    // the conversation while the button is held.
                    if voiceMode == .hold, voice.phase == .recording {
                        LedgerVoicePill(recorder: voice)
                            .offset(y: -60)
                            .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
                    }
                }
            }
        }
        // The dock is anchored to the bottom, so the second row opens upward
        // under the field. Only this change is animated here, in the
        // keyboard's spring: focus opens the row as the keyboard comes up,
        // and two springs at once read as a stutter.
        .animation(LedgerAgentKeyboardInset.motion, value: composerExpanded)
        .onChange(of: composerFocused) { _, focused in if focused { rowPinned = false } }
        // The chip's menu is done with once a model or an effort is chosen.
        .onChange(of: settings.modelTitle) { _, _ in rowPinned = false }
        .onChange(of: settings.effectiveThinking) { _, _ in rowPinned = false }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .padding(.top, 4)
        // The keyboard's own frame, as it appears, changes and goes away: the
        // inset the dock is laid out with can lag behind a shorter keyboard.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let height = LedgerAgentKeyboardInset.height(of: frame)
            withAnimation(LedgerAgentKeyboardInset.motion) { keyboardInset.keyboard = height }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(LedgerAgentKeyboardInset.motion) { keyboardInset.keyboard = 0 }
        }
        .modifier(LedgerAgentKeyboardSlack(inset: keyboardInset))
        // What was typed in a conversation waits there while the user looks
        // at another one.
        .onAppear { if draft.isEmpty { draft = sessions.unsentText(for: conversation.id) } }
        .onChange(of: draft) { old, new in composerChanged(old: old, new: new) }
        .onChange(of: voice.transcript) { _, text in
            // Held from the field, the words wait under the hold bar until
            // the finger lifts, so the dock does not grow beneath it.
            // Only a recording shown in the dock or the pill writes into the
            // field: one the composer does not know about must never
            // replace what is being typed.
            if voice.isActive, voiceMode == .dock || voiceMode == .hold { draft = LedgerVoiceTranscript.merged(base: voiceBase, transcript: text) }
        }
        .onChange(of: voice.phase) { _, phase in voicePhaseChanged(phase) }
        // A recording does not outlive the screen it was made on: leaving the
        // app keeps what was heard, leaving the page drops it.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, voice.isActive { Task { await commitVoice() } }
        }
        .onDisappear { if voice.isActive { cancelVoice() } }
    }

    /// A corner button's 40pt (send or attach) and the row's 4pt gap beside it.
    private static let sendReserve: CGFloat = 44
    /// One row of the dock: the 42pt field and 5pt above and below it; the
    /// dock's corner radius is half of it.
    static let dockHeight: CGFloat = 52

    private var composerField: some View {
        TextField(text: $draft, prompt: Text(ghost ?? placeholder)
            .foregroundStyle(ghost == nil ? LedgerAgentPalette.meta : LedgerAgentPalette.edge), axis: .vertical) {
            Text(placeholder)
        }
            .balancedFont(size: 15)
            .lineLimit(1...5)
            .focused($composerFocused)
            .submitLabel(.send)
            // Return sends and Shift-Return starts a new line; the
            // software keyboard's Return arrives as a newline instead
            // and is read in `composerChanged`.
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.contains(.shift) {
                    newlineRequested = true
                    return .ignored
                }
                submit()
                return .handled
            }
            .padding(.vertical, 11)
            // At rest the field answers a tap by taking the focus and a hold
            // by recording until the finger lifts. Once focused it is left to
            // the system, whose own hold moves the cursor.
            .overlay {
                if !composerFocused {
                    Color.clear.contentShape(Rectangle())
                        .gesture(fieldPressGesture)
                        .accessibilityHidden(true)
                }
            }
            .onChange(of: fieldTouching) { _, touching in
                if touching { fieldPressBegan() } else { fieldPressEnded() }
            }
            .accessibilityIdentifier("ledger-agent-input")
    }

    private var sendButton: some View {
        Button {
            if conversation.isRunning {
                conversation.stop()
            } else if voice.isActive {
                // What was said so far goes out as it stands.
                Task { await commitVoice(); submit() }
            } else {
                submit()
            }
        } label: {
            Image(systemName: conversation.isRunning ? "stop.fill" : "arrow.up")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(LedgerAgentPalette.page)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 40, height: 40)
                .background(Circle().fill(LedgerAgentPalette.ink))
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle(pressedScale: 0.92, enablesHaptic: false))
        .disabled(!conversation.isRunning && !canSend)
        // Wakes from its resting look with a small settle rather than a snap.
        .opacity(sendIsResting ? 0.38 : 1)
        .scaleEffect(sendIsResting ? 0.92 : 1)
        .ledgerAnimation(LedgerMotion.settle, value: sendIsResting)
        .ledgerAnimation(LedgerMotion.swap, value: conversation.isRunning)
        .accessibilityLabel(conversation.isRunning ? "停止" : "发送")
        .accessibilityIdentifier("ledger-agent-send")
    }

    /// Nothing to send and nothing to stop: the button waits, dimmed.
    private var sendIsResting: Bool { !conversation.isRunning && !canSend }

    /// Sends what the composer holds, or the suggestion shown in it.
    private func submit() {
        guard !conversation.isRunning, canSend else { return }
        if let edited = editedQuestion {
            perform(.edit(edited.id, draft))
            return
        }
        editing = nil
        send(draft.isEmpty ? ghost ?? "" : draft)
    }

    private func composerChanged(old: String, new: String) {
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

    private var placeholder: String {
        if !conversation.staged.isEmpty { return String(localized: "说说要对哪个账户，或直接发送") }
        return conversation.pending == nil ? String(localized: "问问账本，比如「上个月餐饮花了多少」")
            : String(localized: "还要怎么改…")
    }

    private var canSend: Bool { canSend(draft) }

    private func canSend(_ text: String) -> Bool {
        guard !sessions.busyElsewhere, !attaching else { return false }
        if editedQuestion != nil {
            return conversation.canBranch && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !conversation.staged.isEmpty
            || ghost(for: text) != nil
    }

    /// The suggestion shown faintly in an empty composer: the likely next
    /// question after an answer, or the first starter in a new conversation.
    private var ghost: String? { ghost(for: draft) }

    private func ghost(for text: String) -> String? {
        // The same 显示推荐问题 switch as the empty state's starters: hiding
        // the recommendations but leaving one floating in the field would
        // contradict the switch, so the field keeps only its placeholder.
        guard settings.suggestions, settings.assists, text.isEmpty, conversation.staged.isEmpty,
              !conversation.isRunning, !sessions.busyElsewhere, editedQuestion == nil else { return nil }
        if conversation.messages.isEmpty { return starters.isDynamic ? starters.suggestions.first : nil }
        guard case .idle = conversation.phase else { return nil }
        return conversation.nextSuggestion
    }

    // MARK: Suggestions and recap

    private func refreshStarters(force: Bool = false) {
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

    private func predictNext() {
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
    private func nameSession() {
        guard settings.assists, settings.hasKey, !session.privacyShielded, conversation.generatedTitle == nil,
              let repository = session.localRepository, let key = try? settings.apiKey() else { return }
        let choice = settings.choice
        conversation.nameSession { history in
            try await repository.agentSessionTitle(history: history, choice: choice, apiKey: key)
        }
    }

    /// Recaps on its own only when the recap would add something and the
    /// user allows the extra requests.
    private func recapIfWanted() {
        guard settings.assists, conversation.wantsRecap, !session.privacyShielded else { return }
        summarize()
    }

    private func summarize() {
        guard settings.hasKey, let repository = session.localRepository, let key = try? settings.apiKey() else { return }
        let choice = settings.choice
        conversation.summarize { history in
            try await repository.agentRecap(history: history, choice: choice, apiKey: key)
        }
    }

    private static let reconcileQuestion = String(localized: "帮我把附件和账本对一下账，列出对不上的地方")

    // MARK: Voice

    private enum VoiceMode: Equatable {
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

    private struct FieldPress {
        let id = UUID()
        /// The finger travelled before the hold began: a swipe, not a press.
        var moved = false
        /// The hold began, so lifting is not a tap.
        var held = false
    }

    /// How long the field must stay down to be a hold rather than a tap. The
    /// recording began on touch-down; this is when it shows and is felt.
    private static let fieldHoldDelay: Duration = .milliseconds(200)

    private var fieldPressGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($fieldTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                guard fieldPress?.held == false else { return }
                if hypot(value.translation.width, value.translation.height) > 10, fieldPress?.moved == false {
                    fieldPress?.moved = true
                    // A swipe across the field: drop the early recording.
                    if voiceMode == .fieldPressing { cancelVoice() }
                }
            }
    }

    private func fieldPressBegan() {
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
                fieldPress?.held = true
                startVoice(mode: .fieldHold)
            }
        }
    }

    /// The finger lifted, or the system took the touch away.
    private func fieldPressEnded() {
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
        if !press.held, !press.moved { composerFocused = true }
    }

    /// The recording bar is in the dock.
    private var voiceDocked: Bool { voiceMode == .dock && voice.isActive }

    /// How long the button must stay down to be a hold rather than a tap.
    private static let voiceHoldDelay: Duration = .milliseconds(300)

    /// One button for both ways in: a tap starts a recording the dock keeps
    /// until it is confirmed, and holding records only while the finger is
    /// down. Recording starts on touch-down either way, so no first word is
    /// lost to the decision.
    private var voiceButton: some View {
        Image(systemName: "mic").font(.system(size: 16, weight: .medium))
            .foregroundStyle(LedgerAgentPalette.secondary)
            .frame(width: 36, height: 40)
            .contentShape(Rectangle())
            .opacity(sessions.busyElsewhere ? 0.38 : 1)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in if voicePress == nil { voicePressBegan() } }
                    .onEnded { _ in voicePressEnded() })
            .accessibilityElement()
            .accessibilityLabel("语音输入")
            .accessibilityHint("双击开始录音，再点完成")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { startVoice(mode: .dock) }
            .accessibilityIdentifier("ledger-agent-voice")
    }

    private func voicePressBegan() {
        guard !voice.isActive, !sessions.busyElsewhere else { return }
        voicePress = Date()
        startVoice(mode: .pressing)
        Task {
            try? await Task.sleep(for: Self.voiceHoldDelay)
            if voicePress != nil, voiceMode == .pressing { voiceMode = .hold }
        }
    }

    private func voicePressEnded() {
        guard voicePress != nil else { return }
        voicePress = nil
        switch voiceMode {
        case .hold: Task { await commitVoice() }
        case .pressing: voiceMode = .dock
        case .idle, .dock, .fieldPressing, .fieldHold: break
        }
    }

    private func startVoice(mode: VoiceMode) {
        guard !voice.isActive, !conversation.isRunning, !sessions.busyElsewhere else { return }
        voiceMode = mode
        voiceBase = draft
        composerFocused = false
        // A hold on the field has nothing under the finger to show it took,
        // so it lands harder than the button's tap.
        switch mode {
        case .fieldPressing: break // felt only once it becomes a hold
        case .fieldHold: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        voice.start()
    }

    private func voicePhaseChanged(_ phase: LedgerAgentVoiceRecorder.Phase) {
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

    /// Stops recording and leaves the text in the field, after what was
    /// already there.
    private func commitVoice() async {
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

    private func cancelVoice() {
        voice.cancel()
        draft = voiceBase
        voiceMode = .idle
    }

    private func voiceFailureNotice(_ failure: LedgerAgentVoiceRecorder.Failure) -> some View {
        Button {
            if failure.opensSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            voice.dismissFailure()
        } label: {
            Label(failure.message, systemImage: "mic.slash")
                .balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.expense)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
        .accessibilityHint(failure.opensSettings ? "轻点打开系统设置" : "轻点关闭")
        .accessibilityIdentifier("ledger-agent-voice-error")
    }

    /// Says a long recording was split, so the user knows why the recognizer
    /// paused and that nothing already said is missing.
    private func voiceNotice(_ notice: String) -> some View {
        Label(notice, systemImage: "waveform")
            .balancedFont(size: 12)
            .foregroundStyle(LedgerAgentPalette.meta)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .accessibilityIdentifier("ledger-agent-voice-notice")
    }

    // MARK: Attachments

    private var attachMenu: some View {
        Menu {
            Button { choosingFiles = true } label: { Label("选择文件（CSV、Excel、PDF）", systemImage: "doc") }
            Button { photoLibraryPresented = true } label: { Label("从相册选截图或照片", systemImage: "photo.on.rectangle") }
            if LedgerCameraPicker.isAvailable {
                Button { cameraPresented = true } label: { Label("拍照", systemImage: "camera") }
            }
            // Bills shared into Ledger from another app wait in the import
            // inbox; the assistant can reconcile them from there.
            if !inboxItems.isEmpty {
                Menu {
                    ForEach(inboxItems) { item in
                        Button(item.name) { attach([.inbox(item)]) }
                    }
                } label: {
                    Label("待导入收件箱里的账单", systemImage: "tray")
                }
            }
        } label: {
            // Inside the dock, at its bottom leading corner, so it stays on
            // the same row as the send circle however tall the dock grows.
            Image(systemName: "plus").font(.system(size: 19, weight: .medium))
                .foregroundStyle(LedgerAgentPalette.ink)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .disabled(!conversation.canAttach || attaching || conversation.isRunning)
        .accessibilityLabel("添加附件")
        .accessibilityIdentifier("ledger-agent-attach")
    }

    private var stagedFiles: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(conversation.staged) { file in
                    LedgerAgentAttachmentChip(name: file.name, symbol: file.symbol, detail: file.detail) {
                        conversation.unstage(file.id)
                    }
                }
                if attaching {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在读取附件…").balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.meta)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 44)
                }
                if let attachError {
                    Button { self.attachError = nil } label: {
                        Label(attachError, systemImage: "exclamationmark.circle")
                            .balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.expense)
                            .lineLimit(2)
                            .frame(maxWidth: 260, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("轻点关闭")
                }
            }
            .padding(.horizontal, 8)
        }
        .accessibilityIdentifier("ledger-agent-staged")
    }

    /// Shown while a drag hovers the conversation, so the user can let go.
    private var dropHint: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.badge.plus").font(.system(size: 24, weight: .medium))
            Text("松开以添加图片或账单").balancedFont(size: 14, weight: .medium)
        }
        .foregroundStyle(LedgerAgentPalette.ink)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(LedgerAgentPalette.edge, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LedgerAgentPalette.page.opacity(0.6))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.opacity)
    }

    private enum Pick {
        case file(URL)
        case photo(PhotosPickerItem)
        /// An image dragged in from Photos or another app: only its bytes are
        /// available, with no file on disk to copy.
        case imageData(Data, suggestedName: String)
        case inbox(LedgerSharedImportInbox.Item)
        /// A file another app shared straight to 账本助手.
        case shared(LedgerSharedImportInbox.Item)
    }

    /// Turns what another app is dragging into attachments. A drop carries
    /// either a file path (Files) or image bytes (Photos, Safari), so both are
    /// tried before an item is reported as unreadable.
    private func attachDropped(_ providers: [NSItemProvider]) {
        guard !attaching, !providers.isEmpty else { return }
        Task { @MainActor in
            var picks: [Pick] = []
            var unreadable: [String] = []
            for (index, provider) in providers.enumerated() {
                if let url = await Self.droppedFileURL(of: provider) {
                    picks.append(.file(url))
                } else if let data = await Self.droppedImageData(of: provider) {
                    picks.append(.imageData(data, suggestedName: Self.droppedName(of: provider, index: index)))
                } else {
                    unreadable.append(provider.suggestedName ?? String(localized: "第 \(index + 1) 个文件"))
                }
            }
            if !picks.isEmpty { attach(picks) }
            if !unreadable.isEmpty {
                attachError = LedgerAgentAttachmentError
                    .unreadable(unreadable.joined(separator: "、")).localizedDescription
            }
        }
    }

    private static func droppedFileURL(of provider: NSItemProvider) async -> URL? {
        guard let identifier = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .fileURL) == true
        }) else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            _ = provider.loadItem(forTypeIdentifier: identifier, options: nil) { item, _ in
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

    /// Files shared into Ledger that are waiting in the import inbox.
    private func refreshInbox() {
        let items = (try? LedgerSharedImportInbox.appInbox().items()) ?? []
        let readable = items.filter { LedgerAgentAttachments.kind(of: $0.name) != nil }
        if readable != inboxItems { inboxItems = readable }
    }

    /// Undoes the change written after `message`. A reopened conversation
    /// has no editor until it asks something, so it gets one here.
    private func undo(_ message: LedgerAgentMessage) {
        guard let repository = session.localRepository, !session.privacyShielded else { return }
        if conversation.editor == nil { conversation.editor = .live(repository) }
        conversation.undo(message)
    }

    /// Copies the picked files into the conversation's attachment folder one
    /// by one, so each gets the next id, and reads PDFs and images on the way.
    /// `completion` runs once the copying ends, after `attaching` is false
    /// again, with whether every file was attached.
    private func attach(_ picks: [Pick], completion: (@MainActor (Bool) -> Void)? = nil) {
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
                for (index, pick) in picks.enumerated() {
                    guard conversation.canAttach else { throw LedgerAgentAttachmentError.tooMany }
                    let id = LedgerAgentAttachments.nextID(after: conversation.allAttachments)
                    let attachment: LedgerAgentAttachment
                    switch pick {
                    case let .file(url):
                        attachment = try await LedgerAgentAttachments.importFile(at: url, id: id, into: directory)
                    case let .photo(item):
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw LedgerAgentAttachmentError.unreadable(String(localized: "照片没有可读取的数据"))
                        }
                        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                        let name = String(localized: "图片\(index + 1)") + "." + ext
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

    private func resumeIfInterrupted() {
        guard conversation.isOnScreen, scenePhase == .active, !session.privacyShielded, !sessions.busyElsewhere,
              !attaching, settings.hasKey, let question = conversation.takeResumableQuestion() else { return }
        send(question, clearsComposer: draft == question)
    }

    private func send(_ text: String, clearsComposer: Bool = true) {
        var question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if question.isEmpty, !conversation.staged.isEmpty { question = Self.reconcileQuestion }
        guard !question.isEmpty, !conversation.isRunning, let reporting = turnReporting() else { return }
        let started = conversation.send(question, reporting: reporting)
        if started, clearsComposer {
            draft = ""
            composerSent()
        }
    }

    /// How a turn of this conversation runs: the native loop over the local
    /// ledger with the chosen model. Sending, regenerating and editing share
    /// it. nil when no turn can start now.
    private func turnReporting() -> LedgerAgentConversation.SendReporting? {
        guard !sessions.busyElsewhere, !attaching else { return nil }
        guard let repository = session.localRepository, !session.privacyShielded else { return nil }
        let key: String
        do { key = try settings.apiKey() } catch {
            // A lock opens the purchase page; a missing key, the settings.
            if error as? LedgerAgentError == .locked { unlockPresented = true } else { settingsPresented = true }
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
        let conversation = conversation, conversationID = conversation.id
        let location = repository.workspace.agentAttachmentLocation(id: conversationID)
        conversation.editor = .live(repository)
        conversation.writePolicy = settings.writePolicy
        conversation.appSettings = .live(session)
        conversation.lifecycle = LedgerAgentBackgroundRun.shared
        LedgerAgentBackgroundRun.shared.concealsContent = session.localPrivacyProtectionEnabled
        LedgerAgentBackgroundRun.shared.keepsAwake = settings.keepsAwake
        return { message, history, draftRoot, report in
            // Read when the turn starts, not when it is asked: a turn stopped
            // just before may still be bringing back the transcript to follow,
            // and a regenerate or edit cuts it first and sends the question's
            // files again.
            let transcript = await conversation.transcript
            let attachments = await conversation.turnAttachmentPayloads(in: location)
            return try await repository.runAgentTurn(message: message, history: history, choice: choice,
                                              apiKey: key, sensitiveUnlocked: true, thinking: thinking,
                                              draft: draftRoot, transcript: transcript,
                                              conversationID: conversationID, attachments: attachments,
                                              usesMemory: usesMemory, contextWindow: contextWindow,
                                              maxOutputTokens: maxOutputTokens, disabledSkills: disabledSkills,
                                              appSettings: appSettings,
                                              onStep: report)
        }
    }

    /// Sends a visual's follow-up question, or leaves it in the composer
    /// when a turn is already running.
    private func ask(_ question: String) {
        if conversation.isRunning || sessions.busyElsewhere {
            draft = question
        } else {
            send(question, clearsComposer: false)
        }
    }

}

/// A question: right-aligned in a soft sunken bubble (20pt continuous
/// corners, to sit with the glass), never a bubble with a tail.
/// Files sent with it are listed above the text.
/// The conversation's name, centred in the bar as FlowDown sets it: 17pt
/// semibold in the label colour.
private struct LedgerAgentBarTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(LedgerAgentPalette.ink)
            .lineLimit(1)
            .truncationMode(.tail)
            .contentTransition(.opacity)
            .ledgerAnimation(LedgerMotion.swap, value: text)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("ledger-agent-title")
    }
}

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
private struct LedgerAgentAttachmentChip: View {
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

/// A plain view that takes touches, under a control floating over a scroll
/// view. Without one the nearest UIKit view under the finger is the scroll
/// view, which keeps a touch for itself while it is moving.
struct LedgerTouchFloor: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// The conversation's list, worked out again only when what its rows show
/// may have changed: the conversation, or the page state a row reads. The
/// page redraws for every keystroke and focus change; the rows (each with
/// its versions and undo state) are not built for those.
private struct LedgerAgentListHost: View, Equatable {
    struct Inputs: Equatable {
        let revision: Int
        let editing: UUID?
        let canStart, busyElsewhere, shares: Bool
        let crash: String?
        let labels: Int
    }

    let inputs: Inputs
    let running: Bool
    let model: LedgerAgentListModel
    let rows: () -> [LedgerAgentListRow]
    let onTap: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.inputs == rhs.inputs && lhs.running == rhs.running && lhs.model === rhs.model
    }

    var body: some View {
        // Built here, not in the reader below: the keyboard and the composer
        // change only the safe area, which reruns the reader alone.
        let rows = rows()
        GeometryReader { proxy in
            LedgerAgentMessageList(rows: rows, insets: proxy.safeAreaInsets, running: running,
                                   model: model, onTap: onTap)
                // The list draws to the top and bottom edges itself, but its
                // sides keep to the safe area: on iPad the split view's
                // sidebar floats over the page and only the safe area keeps
                // the rows clear of it.
                .padding(.leading, proxy.safeAreaInsets.leading)
                .padding(.trailing, proxy.safeAreaInsets.trailing)
                .ignoresSafeArea()
        }
    }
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

/// Back to the end of the conversation, while the reader is away from it.
/// It alone watches whether it shows, so scrolling redraws nothing else.
private struct LedgerAgentJumpButton: View {
    @ObservedObject var model: LedgerAgentListModel

    var body: some View {
        ZStack {
            if model.showsJump {
                Button { model.jumpToBottom() } label: {
                    Image(systemName: "arrow.down").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LedgerAgentPalette.ink)
                        .frame(width: 40, height: 40)
                        // Glass on iOS 26; a page-coloured disc with a rule before.
                        .background {
                            if !LedgerGlass.isAvailable {
                                Circle().fill(LedgerAgentPalette.page)
                                    .overlay(Circle().stroke(LedgerAgentPalette.rule, lineWidth: 1))
                            }
                        }
                        .ledgerGlassControl()
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                // A view of its own under the button, so a touch there is
                // not taken by the list: while it coasts, the list caught the
                // tap to stop itself and the button never saw it.
                .background(LedgerTouchFloor().frame(width: 44, height: 44))
                .accessibilityLabel("回到底部")
                .accessibilityIdentifier("ledger-agent-jump-bottom")
                .transition(.opacity)
            }
        }
        .ledgerAnimation(LedgerMotion.disclose, value: model.showsJump)
    }
}

/// First use: what the assistant can do and what it sends, before any key.
private struct LedgerAgentIntro: View {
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
private struct LedgerAgentQuickSwitch: View {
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

/// The keyboard's visible height and the bottom inset the page was laid out
/// with, read only by the dock. Both come from outside SwiftUI's own keyboard
/// avoidance: its inset can keep a taller keyboard's height after the input
/// method changes to a shorter one (Pinyin's candidate bar against the
/// English keys), and the dock then rests that far above the keyboard.
@MainActor @Observable
final class LedgerAgentKeyboardInset {
    /// The docked keyboard's height above the window's bottom; 0 without one,
    /// and with a floating keyboard, which does not raise the page.
    var keyboard: CGFloat = 0
    /// The page's bottom safe area: the keyboard's inset while it is up, the
    /// home indicator's when it is down.
    var page: CGFloat = 0

    /// The keyboard's own spring (UIKit's keyboard curve), so what moves with
    /// the keyboard moves in step with it and with SwiftUI's avoidance.
    static let motion = Animation.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500, initialVelocity: 0)
    /// The room the page kept for a keyboard taller than the one now on
    /// screen, given back under the dock.
    var slack: CGFloat {
        keyboard > 0 ? max(0, page - keyboard) : 0
    }

    /// The keyboard's height above the window's bottom, from its own frame in
    /// screen coordinates. 0 when it floats (an iPad keyboard not docked):
    /// the page is not raised for one.
    static func height(of frame: CGRect) -> CGFloat {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        guard let window else { return 0 }
        let rect = window.convert(frame, from: nil)
        guard rect.maxY >= window.bounds.maxY - 1 else { return 0 }
        return max(0, window.bounds.maxY - rect.minY)
    }
}

/// The empty state's room: from the bar to the composer, which the keyboard
/// raises. Its own view, so a keyboard change redraws this and not the page.
/// The composer is drawn lower than it is laid out by the room the page keeps
/// for a taller keyboard (`LedgerAgentKeyboardSlack`), most of all on the
/// first focus of a launch, so the room reaches that much lower too.
private struct LedgerAgentEmptyStateRoom<Content: View>: View {
    let inset: LedgerAgentKeyboardInset
    @ViewBuilder let content: Content
    /// The room at rest: the tallest it has been at this width. Not read as
    /// the keyboard goes down: the page gives the keyboard its room before
    /// the keyboard's notification arrives, so the height read then can be
    /// the raised one. A new width (rotation, a resized window) starts over.
    @State private var rest = CGSize.zero

    var body: some View {
        LedgerAgentEmptyStateLayout(up: inset.keyboard > 0, restHeight: rest.height) { content }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                if size.width != rest.width || size.height > rest.height { rest = size }
            }
            .padding(.bottom, -inset.slack)
    }
}

/// Places the greeting and the starters under it. At rest the two are centred
/// together a little above the middle of the room. With the keyboard up the
/// greeting is centred alone in the room left, or stays where it rested if
/// that is higher, so it only ever rises; the starters, faded, follow under
/// it. A layout, so the move is SwiftUI's own, in the keyboard's spring.
private struct LedgerAgentEmptyStateLayout: Layout {
    var up: Bool
    var restHeight: CGFloat

    private static let spacing: CGFloat = 8
    /// Clear of the bar and of the composer at rest; the larger foot lifts
    /// the pair above the middle.
    private static let restTop: CGFloat = 28
    private static let restFoot: CGFloat = 132
    /// Clear of the bar while the keyboard is up.
    private static let upMargin: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let head = subviews.first else { return }
        let width = ProposedViewSize(width: bounds.width, height: nil)
        let headHeight = head.sizeThatFits(width).height
        let starters = subviews.count > 1 ? subviews[1] : nil
        let startersHeight = starters.map { $0.sizeThatFits(width).height + Self.spacing } ?? 0
        let room = restHeight > 0 ? restHeight : bounds.height
        let rest = bounds.minY + Self.restTop
            + (room - Self.restTop - Self.restFoot - headHeight - startersHeight) / 2
        var y = rest
        if up { y = min(rest, bounds.midY - headHeight / 2) }
        // Never under the bar.
        y = max(y, bounds.minY + Self.upMargin)
        head.place(at: CGPoint(x: bounds.midX, y: y), anchor: .top, proposal: width)
        starters?.place(at: CGPoint(x: bounds.midX, y: y + headHeight + Self.spacing), anchor: .top, proposal: width)
    }
}

/// With Reduce Motion the greeting fades while the keyboard is up instead of
/// rising with it.
private struct LedgerAgentGreetingFade: ViewModifier {
    let inset: LedgerAgentKeyboardInset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let hidden = reduceMotion && inset.keyboard > 0
        content
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
    }
}

/// Fades the starters while the keyboard is up. They leave quickly, ahead of
/// the greeting rising into their place, and come back only as it has nearly
/// settled again, so the two never cross.
private struct LedgerAgentStarterFade: ViewModifier {
    let inset: LedgerAgentKeyboardInset

    func body(content: Content) -> some View {
        let up = inset.keyboard > 0
        content
            .opacity(up ? 0 : 1)
            .allowsHitTesting(!up)
            .ledgerAnimation(up ? .easeOut(duration: 0.15) : .easeIn(duration: 0.15).delay(0.2), value: up)
    }
}

/// Moves the dock down by the room the page kept for a taller keyboard, so
/// it rests 8 pt above the one on screen. A visual offset: the conversation's
/// inset keeps its height, so no row goes under the dock.
private struct LedgerAgentKeyboardSlack: ViewModifier {
    let inset: LedgerAgentKeyboardInset

    func body(content: Content) -> some View {
        content
            .offset(y: inset.slack)
            .ledgerAnimation(.easeOut(duration: 0.2), value: inset.slack)
    }
}

/// Glass for a round bar control. The trailing cluster draws one capsule for
/// its controls already, so a button inside it passes `false`.
private struct LedgerAgentCircleGlass: ViewModifier {
    var draws: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if draws { content.ledgerGlassControl() } else { content }
    }
}

/// The composer's floating dock: glass on iOS 26, the sunken well the
/// earlier system uses elsewhere. Its corner is half the one-row height, so
/// at rest it is a capsule, and it keeps that corner when the second row or
/// a multi-line draft makes it taller; a true capsule that tall would cut
/// into the chip and the send circle in its corners.
private struct LedgerAgentDock: ViewModifier {
    private static let shape = RoundedRectangle(cornerRadius: LedgerAgentChatScreen.dockHeight / 2, style: .continuous)

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Self.shape)
        } else {
            content
                .background(Self.shape.fill(LedgerAgentPalette.sunken))
                .overlay(Self.shape.stroke(LedgerAgentPalette.rule, lineWidth: 1))
        }
    }
}

#endif
