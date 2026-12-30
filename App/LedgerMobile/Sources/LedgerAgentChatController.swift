#if os(iOS)
import Combine
import SwiftUI
import UIKit

/// Pilot's page: the conversation list, the empty state, the composer and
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
    /// The page shown in place of the conversation, while there is one.
    private let stateHost = UIView()
    private var statePage: LedgerAgentStatePage?
    private let greetingHost: LedgerAgentGreetingView
    private let startersHost: LedgerAgentStartersView
    private let jumpButton = UIButton(type: .system)
    /// The attachment Quick Look is showing, so locking or leaving the ledger
    /// closes it.
    weak var attachmentPreview: LedgerAgentAttachmentPreviewController?
    private let dropHint = UIView()
    private let flightHost: LedgerAgentMascotFlightView
    private let pageGuide = UILayoutGuide()
    private var guideTop: NSLayoutConstraint!
    private var guideBottom: NSLayoutConstraint!
    private var guideLeading: NSLayoutConstraint!
    private var guideTrailing: NSLayoutConstraint!
    /// The composer's sides, in the conversation's column (`LedgerAgentColumn`).
    private var composerLeading: NSLayoutConstraint!
    private var composerTrailing: NSLayoutConstraint!
    private var stateContent: StateContent?
    /// The page's title and buttons are in the Mac window's toolbar.
    private var inWindowToolbar = false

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
        greetingHost = LedgerAgentGreetingView(model: model)
        startersHost = LedgerAgentStartersView(model: model)
        flightHost = LedgerAgentMascotFlightView(dock: model.mascots)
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

        stateHost.backgroundColor = .clear
        stateHost.translatesAutoresizingMaskIntoConstraints = false
        stateHost.isHidden = true
        view.addSubview(stateHost)
        NSLayoutConstraint.activate([
            stateHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stateHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stateHost.topAnchor.constraint(equalTo: view.topAnchor),
            stateHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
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
        composerLeading = composer.leadingAnchor.constraint(equalTo: pageGuide.leadingAnchor)
        composerTrailing = pageGuide.trailingAnchor.constraint(equalTo: composer.trailingAnchor)
        NSLayoutConstraint.activate([
            composerLeading,
            composerTrailing,
            followsKeyboard,
            composer.bottomAnchor.constraint(lessThanOrEqualTo: pageGuide.bottomAnchor,
                                             constant: -LedgerAgentColumn.bottomExtra),
        ])
        NSLayoutConstraint.activate([
            jumpButton.trailingAnchor.constraint(equalTo: composer.trailingAnchor, constant: -16),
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
        bar.onHistory = { [weak self] in self?.model.drawer.toggle() }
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
        // On a Mac the page's controls move into the window's toolbar while
        // the split view that has one is on screen.
        if LedgerMacTitlebar.isMac {
            LedgerSidebarCommand.shared.$available.removeDuplicates().sink { [weak self] _ in
                self?.scheduleRender()
            }.store(in: &bag)
        }
        observeScene()
        applyInsets()
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        model.appeared()
        model.tabSelected = tabSelected
        render()
        #if targetEnvironment(macCatalyst)
        // A Mac has no keyboard to raise: the field takes the typing as soon
        // as the page shows, as a chat app's does.
        if stateContent == nil, tabSelected, presentedViewController == nil { composer.setFocus(true) }
        #endif
        Task { await LedgerAssistantStore.shared.refreshAllowanceIfStale() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A page covered by one pushed over it is not gone: only leaving the
        // screen for good (or for another tab) lets go of the conversation.
        if view.window == nil {
            model.disappeared()
            LedgerMacTitlebar.shared.setPage(nil, owner: self)
        }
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
        statePage?.setInsets(stateInsets)
        view.setNeedsLayout()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // The composer keeps to the conversation's column on a wide window.
        guard composerLeading != nil else { return }
        let extra = columnExtra
        if composerLeading.constant != extra {
            composerLeading.constant = extra
            composerTrailing.constant = extra
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateListInsets()
        layoutEmptyState()
        if !dropHint.isHidden { layoutDropBorder() }
    }

    /// What the conversation's column leaves on each side of the page.
    private var columnExtra: CGFloat {
        LedgerAgentColumn.extra(in: view.bounds.width - pageInsets.left - pageInsets.right,
                                idiom: traitCollection.userInterfaceIdiom)
    }

    /// The bar and the composer (and the keyboard) are over the list: it keeps
    /// its rows clear of them with insets, in the animation that moves them.
    private func updateListInsets() {
        let top = bar.frame.maxY
        let bottom = max(0, view.bounds.height - composer.frame.minY)
        guard top > 0, composer.frame.height > 0 else { return }
        if LedgerToastFoot.shared.composer != bottom { LedgerToastFoot.shared.composer = bottom }
        listView.setInsets(UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0),
                           animated: UIView.inheritedAnimationDuration > 0)
    }

    /// Whether a docked keyboard is up. Read from the keyboard's own guide,
    /// which has its final frame in the animation block that moves it.
    private var keyboardUp: Bool { view.keyboardLayoutGuide.layoutFrame.height > 1 }

    /// The greeting and the starters in the room between the bar and the
    /// composer. On a phone the greeting stands under the bar and the starters
    /// over the composer, where a thumb reaches them. In a regular width,
    /// where that would leave a page of nothing between them, the two stand
    /// together a little above the middle, and the greeting rises alone when
    /// the keyboard comes up. Placed here, in the layout pass of the
    /// keyboard's animation, so the move is the keyboard's own.
    private func layoutEmptyState() {
        guard emptyShown else { return }
        let roomTop = bar.frame.maxY
        let roomBottom = composer.frame.minY
        let extra = columnExtra
        let width = view.bounds.width - pageInsets.left - pageInsets.right - 40 - extra * 2
        guard width > 0, roomBottom > roomTop else { return }
        let fit = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        func height(of host: UIView) -> CGFloat {
            host.systemLayoutSizeFitting(fit, withHorizontalFittingPriority: .required,
                                         verticalFittingPriority: .fittingSizeLevel).height
        }
        let headHeight = height(of: greetingHost)
        let showsStarters = !startersHost.isHidden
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
        let x = pageInsets.left + LedgerSpace.page + extra
        if environment.horizontalSizeClass == .regular {
            let startersHeight = showsStarters
                ? startersHost.fit(width: width, room: rest - headHeight - Self.restTop) + Self.spacing : 0
            let restY = roomTop + Self.restTop + (rest - Self.restTop - Self.restFoot - headHeight - startersHeight) / 2
            var y = restY
            if up { y = min(restY, roomTop + room / 2 - headHeight / 2) }
            // Never under the bar.
            y = max(y, roomTop + Self.upMargin)
            greetingHost.frame = CGRect(x: x, y: y, width: width, height: headHeight)
            if showsStarters {
                startersHost.frame = CGRect(x: x, y: y + headHeight + Self.spacing, width: width,
                                            height: startersHeight - Self.spacing)
            }
        } else {
            // The questions stand over the composer, and the greeting a little
            // above the middle of what they leave.
            var free = rest
            if showsStarters {
                let foot = roomTop + rest - Self.upMargin
                let startersHeight = startersHost.fit(
                    width: width, room: foot - roomTop - Self.upMargin - headHeight - Self.spacing)
                startersHost.frame = CGRect(x: x, y: foot - startersHeight, width: width, height: startersHeight)
                free = rest - Self.upMargin - startersHeight
            }
            if up { free = min(free, room) }
            let y = max(roomTop + (free - headHeight) * 0.44, roomTop + Self.upMargin)
            greetingHost.frame = CGRect(x: x, y: y, width: width, height: headHeight)
        }
        if up != lastKeyboardUp {
            lastKeyboardUp = up
            keyboardChanged(up: up)
        }
    }

    private static let spacing: CGFloat = 24
    /// Clear of the bar and of the composer at rest; the larger foot lifts the
    /// pair above the middle.
    private static let restTop: CGFloat = 28
    private static let restFoot: CGFloat = 132
    /// Clear of the bar and the composer.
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

    /// Shown over the whole page while files are dragged over it, as a
    /// Mac chat app does: the page fades back, and a dashed frame inside its
    /// edges says what letting go does. It sits over the bar and the composer
    /// too, and takes no touches.
    private func buildDropHint() {
        dropHint.translatesAutoresizingMaskIntoConstraints = false
        dropHint.backgroundColor = LedgerAgentPalette.groundTopUI.withAlphaComponent(0.88)
        dropHint.isUserInteractionEnabled = false
        dropHint.isAccessibilityElement = false
        dropHint.alpha = 0
        dropHint.isHidden = true
        dropFrame.translatesAutoresizingMaskIntoConstraints = false
        dropFrame.backgroundColor = UIColor.label.withAlphaComponent(0.03)
        dropFrame.layer.cornerRadius = Self.dropCorner
        dropFrame.layer.cornerCurve = .continuous
        dropBorder.fillColor = nil
        dropBorder.lineWidth = 2
        dropBorder.lineDashPattern = [8, 6]
        dropFrame.layer.addSublayer(dropBorder)
        let icon = UIImageView(image: UIImage(systemName: "arrow.down.doc",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 36, weight: .regular)))
        icon.tintColor = .label
        icon.contentMode = .center
        let title = UILabel()
        title.text = String(localized: "松开以添加附件")
        title.font = .systemFont(ofSize: LedgerType.body, weight: .semibold)
        title.textColor = .label
        let detail = UILabel()
        detail.text = String(localized: "PDF、CSV、Excel 或图片，可以一次拖入多个")
        detail.font = .systemFont(ofSize: LedgerType.note)
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0
        detail.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [icon, title, detail])
        stack.axis = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(14, after: icon)
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        dropFrame.addSubview(stack)
        dropHint.addSubview(dropFrame)
        view.addSubview(dropHint)
        // Inside the page's safe area, 12pt in from its edges.
        NSLayoutConstraint.activate([
            dropHint.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dropHint.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dropHint.topAnchor.constraint(equalTo: view.topAnchor),
            dropHint.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dropFrame.leadingAnchor.constraint(equalTo: pageGuide.leadingAnchor, constant: 12),
            pageGuide.trailingAnchor.constraint(equalTo: dropFrame.trailingAnchor, constant: 12),
            dropFrame.topAnchor.constraint(equalTo: pageGuide.topAnchor, constant: 12),
            pageGuide.bottomAnchor.constraint(equalTo: dropFrame.bottomAnchor, constant: 12),
            stack.centerXAnchor.constraint(equalTo: dropFrame.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: dropFrame.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: dropFrame.leadingAnchor, constant: 24),
            dropFrame.trailingAnchor.constraint(greaterThanOrEqualTo: stack.trailingAnchor, constant: 24),
        ])
    }

    private static let dropCorner: CGFloat = 20
    private let dropFrame = UIView()
    private let dropBorder = CAShapeLayer()

    /// The dashed edge follows the frame's size and the light or dark look.
    private func layoutDropBorder() {
        guard !dropFrame.bounds.isEmpty else { return }
        dropBorder.frame = dropFrame.bounds
        dropBorder.path = UIBezierPath(roundedRect: dropFrame.bounds.insetBy(dx: 1, dy: 1),
                                       cornerRadius: Self.dropCorner - 1).cgPath
        dropBorder.strokeColor = UIColor.secondaryLabel.resolvedColor(with: traitCollection).cgColor
    }

    private func setDropHint(_ shown: Bool) {
        guard dropHint.isHidden == shown else { return }
        if shown {
            dropHint.isHidden = false
            // Over everything the page shows, the bar and the composer too.
            view.bringSubviewToFront(dropHint)
            // Laid out before it fades in, so its dashed edge has its size.
            dropHint.layoutIfNeeded()
            layoutDropBorder()
        }
        let duration = UIAccessibility.isReduceMotionEnabled ? 0 : 0.18
        UIView.animate(withDuration: duration) {
            self.dropHint.alpha = shown ? 1 : 0
        } completion: { _ in
            if !shown { self.dropHint.isHidden = true }
        }
    }

    // MARK: Keys

    /// Esc stops a reply being written, from the field or anywhere on the
    /// page, as in a Mac chat app (Return sends and ⇧Return starts a new
    /// line in the field itself). Offered only while a reply runs.
    override var keyCommands: [UIKeyCommand]? {
        let stop = UIKeyCommand(title: String(localized: "停止生成"), action: #selector(stopFromKeyboard),
                                input: UIKeyCommand.inputEscape)
        stop.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [stop]
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(stopFromKeyboard) { return stateContent == nil && model.conversation.isRunning }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func stopFromKeyboard() {
        guard model.conversation.isRunning else { return }
        model.conversation.stop()
    }

    // MARK: Drops

    /// Files from Finder, Files, Photos or another app; not text or a link,
    /// which the field takes, nor what is dragged within the page.
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.localDragSession == nil && stateContent == nil
            && session.items.contains { LedgerAgentChatModel.isDroppableFile($0.itemProvider) }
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

    // MARK: The Mac window's toolbar

    /// On a Mac, the root page of the window's split view puts its title and
    /// buttons in the window's toolbar, in the sidebar button's row, and draws
    /// no row of its own: one bar, not two stacked ones. A sheet or a pushed
    /// page keeps its own bar.
    private var usesWindowToolbar: Bool {
        LedgerMacTitlebar.isMac && isRoot && onClose == nil && onBack == nil && tabSelected
            && view.window != nil && environment.horizontalSizeClass == .regular
            && LedgerSidebarCommand.shared.available
    }

    private func updateWindowToolbar(_ shown: Bool, title: String?) {
        if shown != inWindowToolbar {
            inWindowToolbar = shown
            statePage?.setInsets(stateInsets)
            view.setNeedsLayout()
        }
        guard shown else {
            LedgerMacTitlebar.shared.setPage(nil, owner: self)
            return
        }
        let model = self.model
        var buttons: [LedgerMacToolbarButton] = []
        if model.settings.isReady {
            // Shows or hides the conversation column on the window's right,
            // under this button (`LedgerAgentHistoryColumn`).
            buttons.append(.init(id: "agent-history", symbol: "sidebar.right", label: String(localized: "历史对话"),
                                 action: { [weak self] in self?.model.drawer.toggle() }))
        }
        if !model.conversationIsFresh {
            buttons.append(.init(id: "agent-new", symbol: "square.and.pencil", label: String(localized: "新对话"),
                                 action: { [weak self] in
                                     self?.model.mascots.holdPlace()
                                     self?.model.sessions.startNew()
                                 }))
        }
        let conversation = model.conversation
        let menuKey = "\(model.drawer.usesSheet)|\(model.conversationIsFresh)|\(conversation.retitling)|\(retitleBlocked)|\(conversation.id)"
        buttons.append(.init(id: "agent-more", symbol: "ellipsis.circle", label: String(localized: "更多"), menuKey: menuKey,
                             menu: { [weak self] in self?.moreMenuItems() ?? [] }))
        // The conversation's name is the window's title; hidden while the
        // app hides what is in it.
        let shownTitle = model.session.privacyShielded ? nil : title
        LedgerMacTitlebar.shared.setPage(LedgerMacToolbarPage(title: shownTitle, buttons: buttons), owner: self)
    }

    /// The assistant's places, which the iPhone's drawer lists above the
    /// conversations, are in the 更多 menu in a regular width (iPad, Mac):
    /// the conversation column there holds conversations only.
    private func placesMenu() -> UIMenuElement? {
        guard model.drawer.usesSheet else { return nil }
        let drawer = model.drawer
        let places = LedgerAgentDrawerRoute.available.map { route in
            let action = UIAction(title: route.name, image: UIImage(systemName: route.symbol)) { _ in drawer.route = route }
            action.accessibilityIdentifier = "ledger-agent-drawer-\(route.rawValue)"
            return action
        }
        return UIMenu(title: String(localized: "工具"), options: .displayInline, children: places)
    }

    // MARK: The bar's menu

    /// 重新生成标题 waits for an answer, a key and an unlocked app.
    private var retitleBlocked: Bool {
        let conversation = model.conversation
        return conversation.retitling || conversation.isRunning || conversation.answerCount == 0
            || !model.settings.hasKey || model.session.privacyShielded
    }

    private func moreMenuItems() -> [UIMenuElement] {
        let model = self.model
        let conversation = model.conversation
        var items: [UIMenuElement] = []
        // What is done to this conversation; 新对话 is its own button beside
        // this menu.
        if !model.conversationIsFresh {
            let blocked = retitleBlocked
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
        if let places = placesMenu() { items.append(places) }
        let settings = UIAction(title: String(localized: "Pilot 设置"), image: UIImage(systemName: "slider.horizontal.3")) { _ in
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
        if content != stateContent {
            stateContent = content
            showState(content)
        }
        (statePage as? LedgerAgentLockedPage)?.apply()
        (statePage as? LedgerAgentConsentPage)?.apply()
        stateHost.isHidden = content == nil
        listView.isHidden = content != nil
        composer.isHidden = content != nil

        // In a regular width the left edge is the split view's sidebar's, and
        // history is a sheet: it moves right, and a folded sidebar comes back
        // from the left as on every other page.
        let regular = environment.horizontalSizeClass == .regular
        let sidebar = isRoot && regular ? environment.ledgerSidebarControl : nil
        bar.onShowSidebar = { sidebar?.toggle() }
        let title = settings.isReady ? (model.conversationIsFresh ? String(localized: "新对话")
                                        : model.sessions.title(of: conversation)) : nil
        let toolbar = usesWindowToolbar
        // The greeting is a fresh page's title; a window's toolbar still
        // needs a name.
        bar.apply(.init(showsBack: !isRoot && onBack != nil, showsHistory: settings.isReady,
                        regular: regular, showsSidebar: sidebar?.hidden == true,
                        title: model.conversationIsFresh ? nil : title, showsNew: !model.conversationIsFresh, showsClose: onClose != nil,
                        hidesRow: toolbar, notice: model.session.readOnlyNotice))
        updateWindowToolbar(toolbar, title: title)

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
            greetingHost.apply()
            startersHost.apply()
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

    /// The page in place of the conversation, made again when it changes.
    private func showState(_ content: StateContent?) {
        statePage?.removeFromSuperview()
        let model = self.model
        let page: LedgerAgentStatePage? = switch content {
        case .locked: LedgerAgentLockedPage { model.present(.unlock) }
        case .consent: LedgerAgentConsentPage { model.present(.settings(modelOnly: true)) }
        case .intro: LedgerAgentIntroPage { model.present(.settings(modelOnly: false)) }
        case nil: nil
        }
        statePage = page
        guard let page else { return }
        page.translatesAutoresizingMaskIntoConstraints = false
        stateHost.addSubview(page)
        NSLayoutConstraint.activate([
            page.leadingAnchor.constraint(equalTo: stateHost.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: stateHost.trailingAnchor),
            page.topAnchor.constraint(equalTo: stateHost.topAnchor),
            page.bottomAnchor.constraint(equalTo: stateHost.bottomAnchor),
        ])
        page.setInsets(stateInsets)
    }

    /// Under the page's bar, over the tab bar.
    private var stateInsets: UIEdgeInsets {
        let insets = pageInsets
        return UIEdgeInsets(top: insets.top + bar.rowRoom, left: insets.left,
                            bottom: insets.bottom, right: insets.right)
    }

    /// A SwiftUI view in the environment the page was given. Only the values
    /// the page reads are handed over: the rest (the colour scheme, the type
    /// size) reaches a hosting controller through the traits, and copying the
    /// whole environment (`\.self`) left a page out of the accessibility tree
    /// while it was drawn (IOS-75).
    ///
    /// `redactionReasons` is not among them: it says whether the app is in
    /// front right now, and a row keeps the values it was drawn with. A row
    /// drawn while the app was away (a reply that ended in the background)
    /// kept that redaction, and an artifact opened from it was all grey
    /// blocks. A sheet's privacy cover hides it while the app is away
    /// (`ledgerPrivacyProtectedSheet`).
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
        // A greeting written after the page had already bound the new ledger:
        // a launch lands on Pilot as soon as the ledger opens.
        if model.sessions.pendingOpening != nil { model.sessions.takeOpening() }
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
        if model.session.privacyShielded || model.session.phase != .ready {
            if let preview = attachmentPreview {
                preview.dismiss(animated: false)
                attachmentPreview = nil
            }
        }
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

#endif
