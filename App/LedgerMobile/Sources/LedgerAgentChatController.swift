#if os(iOS)
import Combine
import SwiftUI
import UIKit

/// 账本助手's page as a controller of UIKit's own. It owns the page's model
/// (`LedgerAgentChatModel`), follows the app's lifecycle and the ledger for
/// it, and puts over the page what the model asks for (sheets, pickers and
/// alerts, `LedgerAgentPresentations`).
///
/// The bar is UIKit's (`LedgerAgentBarView`). The rest of the page is still
/// drawn by SwiftUI (`LedgerAgentChatScreen`), in a hosting controller under
/// the bar that fills this one; its parts move over to UIKit one at a time.
@MainActor
final class LedgerAgentChatController: UIViewController {
    let model: LedgerAgentChatModel
    var isRoot: Bool
    /// Set when the assistant is a sheet: a close button joins the bar.
    var onClose: (() -> Void)?
    /// Set when the page is pushed: a back chevron leads the bar.
    var onBack: (() -> Void)?
    /// The SwiftUI environment the page is drawn in (the ledger session, the
    /// links, the palette's switches), handed in by the page's SwiftUI entry.
    var environment = EnvironmentValues()
    /// The safe area the page is laid out in, when its owner moves it (the
    /// drawer's card, which UIKit would work out another safe area for).
    var safeAreaOverride: UIEdgeInsets? {
        didSet { if oldValue != safeAreaOverride { updatePage() } }
    }
    /// The page's tab is the selected one.
    var tabSelected = true {
        didSet { if oldValue != tabSelected { model.tabSelectionChanged(tabSelected) } }
    }

    /// The SwiftUI page. It meets the keyboard itself; the rest of the safe
    /// area is handed to it as padding, so a card moved by the drawer is not
    /// laid out again at every open and close.
    private let pageHost = UIHostingController(rootView: AnyView(EmptyView()))
    private let bar = LedgerAgentBarView()

    // MARK: What the last render saw

    private var bag = Set<AnyCancellable>()
    private var renderScheduled = false
    private var environmentSet = false
    private var lastConversation: UUID?
    private var lastMessageCount = 0
    private var lastPending: LedgerAgentPendingEdit?
    private var lastRecap: LedgerAgentRecap?
    private var lastPhase: LedgerAgentConversation.Phase = .idle
    private var lastHome: LedgerAgentMascotPlace?
    private var lastSuggestions: Bool?
    private var lastShielded: Bool?
    private var lastLedger: UUID??
    private var lastQuestion: UUID??
    private var lastShare: String?
    private var lastContextTask: String?

    init(model: LedgerAgentChatModel, isRoot: Bool) {
        self.model = model
        self.isRoot = isRoot
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    /// What the page's SwiftUI entry hands it on each of its passes.
    func update(isRoot: Bool, onClose: (() -> Void)?, onBack: (() -> Void)?, tabSelected: Bool,
                environment new: EnvironmentValues) {
        self.isRoot = isRoot
        self.onClose = onClose
        self.onBack = onBack
        self.tabSelected = tabSelected
        environment = new
        environmentSet = true
        updatePage()
        if isViewLoaded { scheduleRender() }
    }

    // MARK: Loading

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = LedgerAgentPalette.groundTopUI
        // On the UIKit view, which names only itself: set on the SwiftUI page
        // it replaced every control's own identifier inside it.
        view.accessibilityIdentifier = "ledger-agent"

        addChild(pageHost)
        pageHost.safeAreaRegions = .keyboard
        pageHost.view.backgroundColor = .clear
        pageHost.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageHost.view)
        pageHost.didMove(toParent: self)
        NSLayoutConstraint.activate([
            pageHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageHost.view.topAnchor.constraint(equalTo: view.topAnchor),
            pageHost.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.topAnchor.constraint(equalTo: view.topAnchor),
        ])
        bar.onBack = { [weak self] in self?.onBack?() }
        bar.onHistory = { [weak self] in self?.model.drawer.open() }
        bar.onNew = { [weak self] in
            self?.model.mascots.holdPlace()
            self?.model.sessions.startNew()
        }
        bar.onClose = { [weak self] in self?.onClose?() }
        bar.menuItems = { [weak self] in self?.moreMenuItems() ?? [] }
        // The list scrolls under the bar (the scroll-edge effect on iOS 26);
        // each conversation brings a list of its own.
        model.listModel.listChanged = { [weak self] list in self?.bar.attach(scrollView: list.scrollView) }

        model.present = { [weak self] in self?.show($0) }
        model.objectWillChange.sink { [weak self] _ in self?.scheduleRender() }.store(in: &bag)
        observeScene()
        updatePage()
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        model.tabSelected = tabSelected
        model.appeared()
        render()
        Task { await LedgerAssistantStore.shared.refreshAllowanceIfStale() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A page covered by one pushed over it is not gone: only leaving the
        // screen for good (or for another tab) lets go of the conversation.
        if view.window == nil { model.disappeared() }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        if safeAreaOverride == nil { updatePage() }
    }

    private func observeScene() {
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didBecomeActiveNotification).sink { [weak self] _ in
            self?.model.scenePhaseChanged(active: true, background: false)
        }.store(in: &bag)
        center.publisher(for: UIApplication.willResignActiveNotification).sink { [weak self] _ in
            self?.model.scenePhaseChanged(active: false, background: false)
        }.store(in: &bag)
        center.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in
            self?.model.scenePhaseChanged(active: false, background: true)
        }.store(in: &bag)
    }

    /// The safe area the page lays itself out in: the one its owner gave it,
    /// or this view's own.
    private var pageInsets: UIEdgeInsets { safeAreaOverride ?? (isViewLoaded ? view.safeAreaInsets : .zero) }

    /// Hands the SwiftUI page its environment and safe area.
    private func updatePage() {
        guard isViewLoaded, environmentSet else { return }
        let insets = pageInsets
        bar.setTopInset(insets.top)
        bar.setSideInsets(left: insets.left, right: insets.right)
        // The page starts under the bar's row.
        let screen = LedgerAgentChatScreen(model: model)
            .safeAreaPadding(EdgeInsets(top: insets.top + LedgerAgentBarView.contentHeight, leading: insets.left,
                                        bottom: insets.bottom, trailing: insets.right))
        pageHost.rootView = host(screen)
    }

    /// A SwiftUI view in the environment the page was given. Only the values
    /// the page reads are handed over: the rest (the colour scheme, the type
    /// size) reaches a hosting controller through the traits, and copying the
    /// whole environment (`\.self`) left a page out of the accessibility tree
    /// while it was drawn (IOS-75).
    func host<Content: View>(_ content: Content) -> AnyView {
        AnyView(LedgerAgentHostedScene(content: content)
            .balancedRoundedControls()
            .environmentObject(model.session)
            // The page's own glass bar, in every width: the system bar of the
            // stack around this controller cannot move with the drawer's card.
            .environment(\.ledgerChromeDrawsOwnBar, true)
            .environment(\.ledgerTabSelected, tabSelected)
            .environment(\.openURL, environment.openURL)
            .environment(\.ledgerAgentReviseArtifact, environment.ledgerAgentReviseArtifact))
    }

    // MARK: Rendering

    /// Coalesces the model's changes into one pass on the next turn of the run
    /// loop, after the values it announced have been set.
    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            renderScheduled = false
            render()
        }
    }

    /// Follows what changed in the model with what it sets off.
    func render() {
        guard isViewLoaded else { return }
        model.syncConversation()
        let conversation = model.conversation
        followLedger()
        trackConversation(conversation)
        let settings = model.settings
        bar.apply(.init(showsBack: !isRoot && onBack != nil, showsHistory: settings.isReady,
                        title: settings.isReady ? (model.conversationIsFresh ? String(localized: "新对话")
                                                   : model.sessions.title(of: conversation)) : nil,
                        showsNew: !model.conversationIsFresh, showsClose: onClose != nil))
        followEvents(conversation)
    }

    // MARK: The bar's menu

    private func moreMenuItems() -> [UIMenuElement] {
        let model = self.model
        let conversation = model.conversation
        var items: [UIMenuElement] = []
        // What is done to this conversation; 新对话 is its own button beside
        // this menu.
        if !model.conversationIsFresh {
            let blocked = conversation.retitling || conversation.isRunning || conversation.answerCount == 0
                || !model.settings.hasKey || model.session.privacyShielded
            let retitle = UIAction(title: conversation.retitling ? String(localized: "正在生成标题…") : String(localized: "重新生成标题"),
                                   image: UIImage(systemName: "arrow.clockwise"),
                                   attributes: blocked ? .disabled : []) { _ in model.retitle() }
            retitle.accessibilityIdentifier = "ledger-agent-retitle"
            let rename = UIAction(title: String(localized: "重命名"), image: UIImage(systemName: "pencil")) { _ in
                model.present(.rename(.init(id: conversation.id, shown: model.sessions.title(of: conversation))))
            }
            rename.accessibilityIdentifier = "ledger-agent-rename"
            items.append(UIMenu(options: .displayInline, children: [retitle, rename]))
        }
        let settings = UIAction(title: String(localized: "助手设置"), image: UIImage(systemName: "slider.horizontal.3")) { _ in
            model.present(.settings(modelOnly: false))
        }
        settings.accessibilityIdentifier = "ledger-agent-settings"
        items.append(settings)
        return items
    }

    /// Whether a docked keyboard is up.
    private var keyboardUp: Bool { view.keyboardLayoutGuide.layoutFrame.height > 1 }

    // MARK: Effects of what changed

    /// The ledger the conversations belong to, the questions and files other
    /// parts of the app leave here, and the model's window.
    private func followLedger() {
        let model = self.model
        let ledger = model.session.localRepository?.descriptor.id
        if lastLedger == nil || lastLedger! != ledger {
            lastLedger = .some(ledger)
            model.bindLedger()
        }
        let question = model.session.pendingAgentQuestion?.id
        if lastQuestion == nil || lastQuestion! != question {
            lastQuestion = .some(question)
            if question != nil { model.takePendingQuestion() }
        }
        let share = "\(ledger?.uuidString ?? "")#\(model.session.sharedAgentRevision)"
        if share != lastShare {
            lastShare = share
            Task { await model.takeSharedFiles() }
        }
        let contextTask = model.settings.contextWindowTaskID
        if contextTask != lastContextTask {
            lastContextTask = contextTask
            Task { await model.settings.learnContextWindow() }
        }
        model.sendQueuedQuestion()
        model.receiveSharedFiles()
        let shielded = model.session.privacyShielded
        if lastShielded != shielded {
            if lastShielded == true, !shielded {
                model.resumeIfInterrupted()
                model.nameSession()
            }
            lastShielded = shielded
        }
        let suggestions = model.settings.suggestions
        if lastSuggestions != suggestions {
            // Turning the recommendations back on fills the empty state again;
            // the starters are cached per ledger, so this is only a fetch the
            // first time.
            if lastSuggestions == false, suggestions, model.conversation.messages.isEmpty { model.refreshStarters() }
            lastSuggestions = suggestions
        }
    }

    /// Another conversation in front starts the page's own state afresh, as a
    /// screen of its own did.
    private func trackConversation(_ conversation: LedgerAgentConversation) {
        guard lastConversation != conversation.id else { return }
        lastConversation = conversation.id
        lastMessageCount = conversation.messages.count
        lastPending = conversation.pending
        lastRecap = conversation.recap
        lastPhase = conversation.phase
        model.conversationAppeared()
    }

    private func followEvents(_ conversation: LedgerAgentConversation) {
        let model = self.model
        let list = model.listModel
        let count = conversation.messages.count
        if count != lastMessageCount {
            lastMessageCount = count
            // Another version on screen: nothing was asked or answered, and
            // the user stays by the switch they tapped.
            if !conversation.replacedByVersionChange {
                let last = conversation.messages.last?.role
                // The question the user just sent is always shown.
                list.follow(force: last == .user)
                if last == .assistant, conversation.messages.last?.stopped == false { model.announceAnswer() }
            }
            model.predictNext()
            model.nameSession()
        }
        if conversation.pending != lastPending {
            lastPending = conversation.pending
            list.follow()
        }
        if conversation.recap != lastRecap {
            lastRecap = conversation.recap
            list.follow()
        }
        let home = model.mascotHome
        if home != lastHome {
            lastHome = home
            // 豆豆 rises with the greeting and stays in sight, unless Reduce
            // Motion fades the greeting out instead.
            model.mascots.settle(home, greetingHidden: UIAccessibility.isReduceMotionEnabled && keyboardUp)
        }
        let phase = conversation.phase
        if phase != lastPhase {
            lastPhase = phase
            if case let .failed(_, question) = phase, model.draft.isEmpty { model.draft = question }
            // A question just sent follows its reply again.
            if case .running = phase { list.follow(force: true) } else { list.follow() }
            if case .failed(.interrupted, _) = phase { model.resumeIfInterrupted() }
        }
    }
}

/// The app's scene phase for SwiftUI drawn in a hosting controller of the
/// page's own. Outside the app's SwiftUI scene `scenePhase` reads as
/// background, and the privacy cover (`ledgerPrivacyProtectedSheet`) then hid
/// every sheet the page put up.
private struct LedgerAgentHostedScene<Content: View>: View {
    let content: Content
    @State private var phase = Self.current

    private static var current: ScenePhase {
        switch UIApplication.shared.applicationState {
        case .active: .active
        case .inactive: .inactive
        case .background: .background
        @unknown default: .active
        }
    }

    var body: some View {
        let center = NotificationCenter.default
        content
            .environment(\.scenePhase, phase)
            .onReceive(center.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in phase = .active }
            .onReceive(center.publisher(for: UIApplication.willResignActiveNotification)) { _ in phase = .inactive }
            .onReceive(center.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in phase = .background }
    }
}
#endif
