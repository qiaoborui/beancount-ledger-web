#if os(iOS)
import Combine
import SwiftUI
import UIKit

/// 账本助手's page: the conversation list, the empty state, the composer and
/// the bar, laid out and moved by UIKit.
///
/// The keyboard is the composer's, not SwiftUI's: the composer is pinned to
/// the keyboard layout guide, the list's inset follows the composer in the
/// same animation, and the empty state's greeting rises as the layout pass
/// the keyboard's own animation runs puts it. Nothing here reads a keyboard
/// notification or a safe area SwiftUI worked out.
///
/// SwiftUI only draws leaves: the rows of the conversation, the greeting, the
/// starters, the voice bar and the model chip. They read from the model and
/// call into it; they never take the focus or the safe area.
@MainActor
final class LedgerAgentChatController: UIViewController, UIDropInteractionDelegate {
    let model: LedgerAgentChatModel
    var isRoot: Bool
    /// Set when the assistant is a sheet: a close button joins the bar.
    var onClose: (() -> Void)?
    /// Set when the page is pushed: a back chevron leads the bar.
    var onBack: (() -> Void)?
    /// The SwiftUI environment the leaves are drawn in (the ledger session,
    /// the links, the palette's switches), handed in by the page's SwiftUI
    /// entry. The leaves live in UIKit views of their own, so they start with
    /// none.
    var environment = EnvironmentValues()
    /// The safe area the page is laid out in, when its owner moves it (the
    /// drawer's card, which UIKit would work out another safe area for).
    var safeAreaOverride: UIEdgeInsets? {
        didSet { if oldValue != safeAreaOverride { applyInsets() } }
    }
    /// The page's tab is the selected one.
    var tabSelected = true {
        didSet { if oldValue != tabSelected { model.tabSelectionChanged(tabSelected) } }
    }

    // MARK: Views

    private let bar = LedgerAgentBarView()
    private let listView = LedgerAgentListView()
    private let composer: LedgerAgentComposerView
    private let stateHost = UIHostingController(rootView: AnyView(EmptyView()))
    private let greetingHost: UIView
    private let startersHost: UIView
    private let jumpButton = UIButton(type: .system)
    private let dropHint = UIView()
    private let flightHost: UIView
    private let pageGuide = UILayoutGuide()
    private var guideTop: NSLayoutConstraint!
    private var guideBottom: NSLayoutConstraint!
    private var guideLeading: NSLayoutConstraint!
    private var guideTrailing: NSLayoutConstraint!
    private var stateContent: StateContent?

    // MARK: What the last render saw

    private var bag = Set<AnyCancellable>()
    private var renderScheduled = false
    private var lastInputs: LedgerAgentListInputs?
    private var lastRunning = false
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
    private var lastKeyboardUp = false
    private var restRoom: CGFloat = 0
    private var restRoomKey = CGSize.zero
    private var emptyShown = false

    private enum StateContent { case locked, consent, intro }

    init(model: LedgerAgentChatModel, isRoot: Bool) {
        self.model = model
        self.isRoot = isRoot
        composer = LedgerAgentComposerView(model: model)
        greetingHost = ledgerAgentLeaf(LedgerAgentGreetingHead(model: model), model: model)
        startersHost = ledgerAgentLeaf(LedgerAgentStarterPills(model: model), model: model)
        flightHost = ledgerAgentLeaf(LedgerAgentMascotFlightLayer(dock: model.mascots), model: model)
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
        // The rows are drawn again only when what they read from it changed.
        let old = environment
        let changed = !environmentSet || new.colorScheme != old.colorScheme
            || new.dynamicTypeSize != old.dynamicTypeSize || new.horizontalSizeClass != old.horizontalSizeClass
            || new.locale != old.locale
        environmentSet = true
        environment = new
        if changed { lastInputs = nil }
        if isViewLoaded { scheduleRender() }
    }

    private var environmentSet = false

    // MARK: Loading

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = LedgerAgentPalette.groundTopUI
        // On the UIKit view, which names only itself: set on a SwiftUI page
        // it replaced every control's own identifier inside it.
        view.accessibilityIdentifier = "ledger-agent"

        view.addLayoutGuide(pageGuide)
        guideTop = pageGuide.topAnchor.constraint(equalTo: view.topAnchor)
        guideBottom = view.bottomAnchor.constraint(equalTo: pageGuide.bottomAnchor)
        guideLeading = pageGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        guideTrailing = view.trailingAnchor.constraint(equalTo: pageGuide.trailingAnchor)
        NSLayoutConstraint.activate([guideTop, guideBottom, guideLeading, guideTrailing])

        // The conversation runs under the bar and the composer; its sides keep
        // to the safe area (on iPad the split view's sidebar floats over the
        // page, and only the safe area keeps the rows clear of it).
        listView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(listView)
        NSLayoutConstraint.activate([
            listView.leadingAnchor.constraint(equalTo: pageGuide.leadingAnchor),
            listView.trailingAnchor.constraint(equalTo: pageGuide.trailingAnchor),
            listView.topAnchor.constraint(equalTo: view.topAnchor),
            listView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        listView.model = model.listModel
        // Links in replies point into the ledger (a day's transactions, an
        // account, a search) and open the page they name.
        listView.openLink = { [weak model] url in
            if url.scheme?.lowercased() == "ledger" {
                model?.session.openWidgetURL(url)
            } else {
                UIApplication.shared.open(url)
            }
        }
        model.listModel.attach(listView)
        listView.onTap = { [weak self] in
            // A touch on the conversation lets go of a row held open for the
            // model menu.
            if self?.model.rowPinned == true { self?.model.rowPinned = false }
        }

        // The greeting and the starters are placed by frame, in the layout
        // pass the keyboard's animation runs.
        for host in [greetingHost, startersHost] {
            host.translatesAutoresizingMaskIntoConstraints = true
            host.isHidden = true
            view.addSubview(host)
        }

        addChild(stateHost)
        stateHost.safeAreaRegions = []
        stateHost.view.backgroundColor = .clear
        stateHost.view.translatesAutoresizingMaskIntoConstraints = false
        stateHost.view.isHidden = true
        view.addSubview(stateHost.view)
        stateHost.didMove(toParent: self)
        NSLayoutConstraint.activate([
            stateHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stateHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stateHost.view.topAnchor.constraint(equalTo: view.topAnchor),
            stateHost.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        buildJumpButton()
        buildDropHint()
        view.addInteraction(UIDropInteraction(delegate: self))

        composer.translatesAutoresizingMaskIntoConstraints = false
        composer.layoutHost = view
        view.addSubview(composer)
        // The keyboard raises the composer; at rest it stays clear of the
        // home indicator (and the tab bar's row) the page was given.
        let keyboard = view.keyboardLayoutGuide
        keyboard.followsUndockedKeyboard = false
        keyboard.usesBottomSafeArea = false
        let followsKeyboard = composer.bottomAnchor.constraint(equalTo: keyboard.topAnchor)
        followsKeyboard.priority = .defaultHigh
        NSLayoutConstraint.activate([
            composer.leadingAnchor.constraint(equalTo: pageGuide.leadingAnchor),
            composer.trailingAnchor.constraint(equalTo: pageGuide.trailingAnchor),
            followsKeyboard,
            composer.bottomAnchor.constraint(lessThanOrEqualTo: pageGuide.bottomAnchor),
        ])
        NSLayoutConstraint.activate([
            jumpButton.trailingAnchor.constraint(equalTo: pageGuide.trailingAnchor, constant: -16),
            jumpButton.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -10),
            jumpButton.widthAnchor.constraint(equalToConstant: 40),
            jumpButton.heightAnchor.constraint(equalToConstant: 40),
        ])

        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.topAnchor.constraint(equalTo: view.topAnchor),
        ])
        bar.attach(scrollView: listView.scrollView)
        bar.onBack = { [weak self] in self?.onBack?() }
        bar.onHistory = { [weak self] in self?.model.drawer.open() }
        bar.onNew = { [weak self] in
            self?.model.mascots.holdPlace()
            self?.model.sessions.startNew()
        }
        bar.onClose = { [weak self] in self?.onClose?() }
        bar.menuItems = { [weak self] in self?.moreMenuItems() ?? [] }

        flightHost.translatesAutoresizingMaskIntoConstraints = false
        flightHost.isUserInteractionEnabled = false
        view.addSubview(flightHost)
        NSLayoutConstraint.activate([
            flightHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            flightHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            flightHost.topAnchor.constraint(equalTo: view.topAnchor),
            flightHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        model.present = { [weak self] in self?.show($0) }
        model.setFieldFocus = { [weak self] focused in self?.composer.setFocus(focused) }
        model.objectWillChange.sink { [weak self] _ in self?.scheduleRender() }.store(in: &bag)
        // A copied reply answers with a tap of the haptics.
        model.$copies.dropFirst().removeDuplicates().sink { _ in
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }.store(in: &bag)
        observeScene()
        applyInsets()
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        model.appeared()
        model.tabSelected = tabSelected
        render()
        Task { await LedgerAssistantStore.shared.refreshAllowanceIfStale() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A page covered by one pushed over it is not gone: only leaving the
        // screen for good (or for another tab) lets go of the conversation.
        if view.window == nil { model.disappeared() }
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

    // MARK: Layout

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        applyInsets()
    }

    /// The safe area the page lays itself out in: the one its owner gave it,
    /// or this view's own.
    private var pageInsets: UIEdgeInsets { safeAreaOverride ?? view.safeAreaInsets }

    private func applyInsets() {
        guard isViewLoaded else { return }
        let insets = pageInsets
        guideTop.constant = insets.top
        guideBottom.constant = insets.bottom
        guideLeading.constant = insets.left
        guideTrailing.constant = insets.right
        bar.setTopInset(insets.top)
        bar.setSideInsets(left: insets.left, right: insets.right)
        stateHost.rootView = stateRoot(stateContent)
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateListInsets()
        layoutEmptyState()
    }

    /// The bar and the composer (and the keyboard) are over the list: it keeps
    /// its rows clear of them with insets, in the animation that moves them.
    private func updateListInsets() {
        let top = bar.frame.maxY
        let bottom = max(0, view.bounds.height - composer.frame.minY)
        guard top > 0, composer.frame.height > 0 else { return }
        listView.setInsets(UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0),
                           animated: UIView.inheritedAnimationDuration > 0)
    }

    /// Whether a docked keyboard is up. Read from the keyboard's own guide,
    /// which has its final frame in the animation block that moves it.
    private var keyboardUp: Bool { view.keyboardLayoutGuide.layoutFrame.height > 1 }

    /// The greeting and the starters in the room between the bar and the
    /// composer. At rest the two are centred together a little above the
    /// middle. With the keyboard up the greeting is centred alone in the room
    /// left, or stays where it rested if that is higher, so it only ever rises;
    /// the starters, faded, follow under it. Placed here, in the layout pass of
    /// the keyboard's animation, so the move is the keyboard's own.
    private func layoutEmptyState() {
        guard emptyShown else { return }
        let roomTop = bar.frame.maxY
        let roomBottom = composer.frame.minY
        let width = view.bounds.width - pageInsets.left - pageInsets.right - 40
        guard width > 0, roomBottom > roomTop else { return }
        let fit = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        func height(of host: UIView) -> CGFloat {
            host.systemLayoutSizeFitting(fit, withHorizontalFittingPriority: .required,
                                         verticalFittingPriority: .fittingSizeLevel).height
        }
        let headHeight = height(of: greetingHost)
        let showsStarters = !startersHost.isHidden
        let startersHeight = showsStarters ? height(of: startersHost) + Self.spacing : 0
        let up = keyboardUp
        let room = roomBottom - roomTop
        // The room at rest: the tallest it has been since the page's insets
        // or width last changed (an early pass laid out before them is taller
        // than the page will be). Not read while the keyboard is up, nor
        // shortened by the composer's second row, which focus opens before
        // the keyboard arrives.
        let restKey = CGSize(width: view.bounds.width, height: pageInsets.top + pageInsets.bottom)
        if restKey != restRoomKey {
            restRoomKey = restKey
            restRoom = 0
        }
        if !up, room > restRoom { restRoom = room }
        let rest = restRoom > 0 ? restRoom : room
        let restY = roomTop + Self.restTop + (rest - Self.restTop - Self.restFoot - headHeight - startersHeight) / 2
        var y = restY
        if up { y = min(restY, roomTop + room / 2 - headHeight / 2) }
        // Never under the bar.
        y = max(y, roomTop + Self.upMargin)
        let x = pageInsets.left + 20
        greetingHost.frame = CGRect(x: x, y: y, width: width, height: headHeight)
        if showsStarters {
            startersHost.frame = CGRect(x: x, y: y + headHeight + Self.spacing, width: width, height: startersHeight - Self.spacing)
        }
        if up != lastKeyboardUp {
            lastKeyboardUp = up
            keyboardChanged(up: up)
        }
    }

    private static let spacing: CGFloat = 8
    /// Clear of the bar and of the composer at rest; the larger foot lifts the
    /// pair above the middle.
    private static let restTop: CGFloat = 28
    private static let restFoot: CGFloat = 132
    /// Clear of the bar while the keyboard is up.
    private static let upMargin: CGFloat = 8

    /// The starters leave quickly, ahead of the greeting rising into their
    /// place, and come back only as it has nearly settled again, so the two
    /// never cross. With Reduce Motion the greeting fades instead of rising.
    private func keyboardChanged(up: Bool) {
        let reduce = UIAccessibility.isReduceMotionEnabled
        model.mascots.settle(model.mascotHome, greetingHidden: reduce && up)
        let starters = startersHost
        UIView.animate(withDuration: 0.15, delay: up ? 0 : 0.2, options: up ? .curveEaseOut : .curveEaseIn) {
            starters.alpha = up ? 0 : 1
        }
        starters.isUserInteractionEnabled = !up
        UIView.animate(withDuration: 0.2) { self.greetingHost.alpha = reduce && up ? 0 : 1 }
        greetingHost.isUserInteractionEnabled = !(reduce && up)
    }

    // MARK: Small views

    private func buildJumpButton() {
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) {
            configuration = .glass()
        } else {
            configuration = .plain()
            configuration.background.backgroundColor = LedgerAgentPalette.groundTopUI
            configuration.background.strokeColor = .separator
            configuration.background.strokeWidth = 1
            configuration.background.cornerRadius = 20
        }
        configuration.image = UIImage(systemName: "arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .zero
        jumpButton.configuration = configuration
        jumpButton.translatesAutoresizingMaskIntoConstraints = false
        jumpButton.alpha = 0
        jumpButton.isHidden = true
        jumpButton.accessibilityLabel = String(localized: "回到底部")
        jumpButton.accessibilityIdentifier = "ledger-agent-jump-bottom"
        jumpButton.addAction(UIAction { [weak self] _ in self?.model.listModel.jumpToBottom() }, for: .touchUpInside)
        view.addSubview(jumpButton)
    }

    private func setJump(_ shown: Bool) {
        guard jumpButton.isHidden == shown else { return }
        if shown { jumpButton.isHidden = false }
        UIView.animate(withDuration: 0.2) {
            self.jumpButton.alpha = shown ? 1 : 0
        } completion: { _ in
            if !shown { self.jumpButton.isHidden = true }
        }
    }

    /// Shown while a drag hovers the conversation, so the user can let go.
    private func buildDropHint() {
        dropHint.translatesAutoresizingMaskIntoConstraints = false
        dropHint.backgroundColor = LedgerAgentPalette.groundTopUI.withAlphaComponent(0.6)
        dropHint.isUserInteractionEnabled = false
        dropHint.isAccessibilityElement = false
        dropHint.alpha = 0
        dropHint.isHidden = true
        let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        card.translatesAutoresizingMaskIntoConstraints = false
        card.layer.cornerRadius = 20
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        let icon = UIImageView(image: UIImage(systemName: "photo.badge.plus",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .medium)))
        icon.tintColor = .label
        let label = UILabel()
        label.text = String(localized: "松开以添加图片或账单")
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .label
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)
        let border = CAShapeLayer()
        border.fillColor = nil
        border.strokeColor = UIColor.systemGray3.cgColor
        border.lineWidth = 1.5
        border.lineDashPattern = [6, 4]
        card.layer.addSublayer(border)
        dropBorder = border
        dropCard = card
        dropHint.addSubview(card)
        view.addSubview(dropHint)
        NSLayoutConstraint.activate([
            dropHint.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dropHint.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dropHint.topAnchor.constraint(equalTo: view.topAnchor),
            dropHint.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            card.centerXAnchor.constraint(equalTo: dropHint.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: dropHint.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -20),
        ])
    }

    private var dropBorder: CAShapeLayer?
    private var dropCard: UIVisualEffectView?

    private func setDropHint(_ shown: Bool) {
        guard dropHint.isHidden == shown else { return }
        if shown { dropHint.isHidden = false }
        if let card = dropCard {
            dropBorder?.path = UIBezierPath(roundedRect: card.bounds.isEmpty ? CGRect(x: 0, y: 0, width: 200, height: 100) : card.bounds,
                                            cornerRadius: 20).cgPath
        }
        UIView.animate(withDuration: 0.2) {
            self.dropHint.alpha = shown ? 1 : 0
        } completion: { _ in
            if !shown { self.dropHint.isHidden = true }
        }
    }

    // MARK: Drops

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: LedgerAgentChatModel.dropTypes.map(\.identifier))
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: UIDropSession) {
        model.dropTargeted = true
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
        model.dropTargeted = false
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
        model.dropTargeted = false
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        model.dropTargeted = false
        let providers = session.items.map(\.itemProvider)
        guard !providers.isEmpty else { return }
        // Bills and screenshots can also be dragged in from Photos, Files or
        // another window (iPad, or the Mac build).
        model.attachDropped(providers)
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

    /// Brings every part of the page to what the model says.
    func render() {
        guard isViewLoaded else { return }
        let model = self.model
        model.syncConversation()
        let conversation = model.conversation
        let settings = model.settings
        let session = model.session

        followLedger()
        trackConversation(conversation)

        // Not the chat: locked, awaiting consent, or not set up yet.
        let content: StateContent? = settings.isLocked ? .locked : settings.isReady ? nil : settings.isConfigured ? .consent : .intro
        if content != stateContent || (content != nil && stateHost.view.isHidden) {
            stateContent = content
            stateHost.rootView = stateRoot(content)
        }
        stateHost.view.isHidden = content == nil
        listView.isHidden = content != nil
        composer.isHidden = content != nil

        bar.apply(.init(showsBack: !isRoot && onBack != nil, showsHistory: settings.isReady,
                        title: settings.isReady ? (model.conversationIsFresh ? String(localized: "新对话")
                                                   : model.sessions.title(of: conversation)) : nil,
                        showsNew: !model.conversationIsFresh, showsClose: onClose != nil))

        // The rows, worked out again only when what they show may have
        // changed: the conversation, or the page state a row reads. The page
        // redraws for every keystroke and focus change; the rows (each with
        // its versions and undo state) are not built for those.
        if content == nil {
            let inputs = LedgerAgentListInputs(
                revision: model.revision.value(of: conversation), editing: model.editing,
                canStart: model.canStartVersion, busyElsewhere: model.sessions.busyElsewhere,
                shares: session.amountsVisible, crash: model.crashReport, labels: model.accountLabelsVersion)
            let running = conversation.isRunning
            if inputs != lastInputs || running != lastRunning {
                lastInputs = inputs
                lastRunning = running
                listView.running = running
                listView.apply(rows: model.listRows(), host: { [weak self] in self?.host($0) ?? $0 }, pause: model.listModel)
            }
        }

        // Empty state.
        let empty = content == nil && conversation.messages.isEmpty && !conversation.isRunning
        if empty != emptyShown {
            emptyShown = empty
            greetingHost.isHidden = !empty
            if !empty { startersHost.isHidden = true }
            view.setNeedsLayout()
        }
        if empty {
            let showsStarters = settings.suggestions && (settings.assists || !model.starters.suggestions.isEmpty)
            if startersHost.isHidden == showsStarters {
                startersHost.isHidden = !showsStarters
                view.setNeedsLayout()
            }
        }

        composer.apply()
        setJump(model.listModel.showsJump && content == nil)
        setDropHint(model.dropTargeted)
        followEvents(conversation)
        view.layoutIfNeeded()
    }

    private func stateRoot(_ content: StateContent?) -> AnyView {
        let insets = pageInsets
        let top = insets.top + LedgerAgentBarView.contentHeight
        let model = self.model
        let inner: AnyView
        switch content {
        case .locked: inner = AnyView(LedgerAssistantLockedView { model.present(.unlock) })
        case .consent:
            inner = AnyView(ScrollView {
                LedgerAIConsentView { model.present(.settings(modelOnly: true)) }.padding(.top, 24)
            })
        case .intro: inner = AnyView(LedgerAgentIntro { model.present(.settings(modelOnly: false)) })
        case nil: inner = AnyView(EmptyView())
        }
        return host(inner.safeAreaPadding(EdgeInsets(top: top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)))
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
            // Amounts hidden for privacy stay hidden in what the page draws.
            .environment(\.redactionReasons, environment.redactionReasons)
            .environment(\.ledgerAgentReviseArtifact, environment.ledgerAgentReviseArtifact))
    }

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
        let first = lastConversation == nil
        lastConversation = conversation.id
        lastMessageCount = conversation.messages.count
        lastPending = conversation.pending
        lastRecap = conversation.recap
        lastPhase = conversation.phase
        lastInputs = nil
        model.conversationAppeared()
        if !first {
            listView.following = true
            model.mascots.settle(model.mascotHome, greetingHidden: false)
        }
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

// MARK: - SwiftUI leaves of the empty state

/// 豆豆, the greeting and its question: what stays on the empty page while the
/// keyboard is up, risen into the room above the raised composer.
struct LedgerAgentGreetingHead: View {
    @ObservedObject var model: LedgerAgentChatModel

    var body: some View {
        VStack(spacing: 8) {
            // 豆豆 at the launch screen's size, so the hand-off only moves it.
            // It stands in the middle of its 64-unit square, about 8pt above
            // its frame's foot; the negative padding takes most of that back.
            // A fixed size: it is a character, not text, and a centred column
            // keeps it over the greeting at any type size. Tapping it gets a
            // hop. While the field is being written in, its eyes drop to it
            // and each key nudges its sprout.
            LedgerAgentMascotSlot(dock: model.mascots, place: .greeting, state: model.mascotCheer ? .success : .idle,
                                  size: 96, attention: model.composerFocused ? .composer : .none,
                                  nudge: model.typingNudge, onTap: model.cheerMascot)
                // Where the launch cover's mark lands (`LedgerLaunchHandoff`).
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    LedgerLaunchHandoff.greetingMark = model.tabSelected ? frame : nil
                }
                .onDisappear { LedgerLaunchHandoff.greetingMark = nil }
                // The launch cover's mark stands in for this one while it lands.
                .opacity(LedgerLaunchHandoff.flight.landing ? 0 : 1)
                .padding(.bottom, -6)
                .accessibilityHidden(true)
            Text(LedgerAgentChatModel.greeting(at: model.greetingNow))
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
    }
}

/// The starters, and the refresh beside them, under the greeting.
struct LedgerAgentStarterPills: View {
    @ObservedObject var model: LedgerAgentChatModel

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Text("试试").balancedFont(size: 12.5, weight: .medium)
                    .foregroundStyle(LedgerAgentPalette.meta)
                if model.starters.loading {
                    ProgressView().controlSize(.mini)
                } else if model.settings.assists {
                    Button { model.refreshStarters(force: true) } label: {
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
            ForEach(model.starters.suggestions, id: \.self) { suggestion in
                Button { model.send(suggestion) } label: {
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
}

/// What the conversation's rows are drawn from: when none of it changed the
/// rows are not worked out again.
struct LedgerAgentListInputs: Equatable {
    let revision: Int
    let editing: UUID?
    let canStart, busyElsewhere, shares: Bool
    let crash: String?
    let labels: Int
}

/// The app's scene phase for SwiftUI drawn in a hosting controller of the
/// page's own. Outside the app's SwiftUI scene `scenePhase` reads as
/// background, and the privacy cover (`ledgerPrivacyProtectedSheet`) then hid
/// every sheet the page put up.
struct LedgerAgentHostedScene<Content: View>: View {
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
/// A SwiftUI leaf of the page in a UIKit view of its own: drawn in the app's
/// scene phase, with the ledger session, and without a safe area of its own.
@MainActor
func ledgerAgentLeaf<Content: View>(_ content: Content, model: LedgerAgentChatModel) -> UIView {
    let view = UIHostingConfiguration {
        LedgerAgentHostedScene(content: content)
            .balancedRoundedControls()
            .environmentObject(model.session)
    }.margins(.all, 0).makeContentView()
    view.backgroundColor = .clear
    return view as UIView
}

#endif
