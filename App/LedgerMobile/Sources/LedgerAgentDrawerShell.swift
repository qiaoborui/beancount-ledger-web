#if os(iOS)
import OSLog
import SwiftUI
import UIKit

/// The tabs shell draws the phone's icon bar above every page, outside the
/// assistant's, so the history drawer — which only moves the page it lives
/// in — would leave the bar standing over the drawer. The bar hands itself
/// here and takes the card's transform, in the drawer's own animation.
@MainActor
final class LedgerAgentPageCardChrome {
    static let shared = LedgerAgentPageCardChrome()
    /// nil on iPad and whenever the page is not a tab of the icon shell.
    private(set) weak var tabBar: UIView?

    func attach(tabBar: UIView?) { self.tabBar = tabBar }

    /// A page that went away leaves its bar in place.
    func restore() { tabBar?.transform = .identity }
}

/// The history drawer beside 账本助手, laid out and moved by UIKit the way
/// FlowDown's `MainController` moves its sidebar.
///
/// The chat page and the drawer are each in a hosting controller of their
/// own, and opening or closing the drawer only moves layers: the page is
/// translated and scaled into a card, never laid out again at another size,
/// so SwiftUI does no work while the drawer slides. In a compact width the
/// page is pushed aside into a card with 28pt corners and a light shadow,
/// 40pt of it left on screen, and the drawer comes in from 70pt under it; in
/// a regular width the drawer slides over the page under a dim.
///
/// A drag that goes mostly sideways opens it (from anywhere on a root page,
/// or from the leading edge over content that scrolls sideways) or closes
/// it. Past 100pt the drag decides and FlowDown's spring (half a second,
/// damping 0.9) carries the rest; letting go before that opens it past
/// halfway or at 300pt/s. A tap on the card closes it. A finger can catch
/// it mid-flight.
struct LedgerAgentDrawerShell<Page: View, Drawer: View>: UIViewControllerRepresentable {
    let state: LedgerAgentDrawerState
    /// A drag to the right opens the drawer: a root page, nothing pushed.
    var edgeOpens: Bool
    /// What the drawer's content is built from besides the number of times
    /// it closed; the drawer is drawn again only when this changes.
    var drawerKey: AnyHashable = 0
    /// Face ID has just unlocked the ledger and its sheet is still going
    /// away: the scene stays inactive for about a second more, and SwiftUI
    /// redacts privacy-sensitive content while it is, but the ledger is
    /// already shown (`LedgerSession.authenticationRevealsInactiveScene`).
    var revealsWhileInactive = false
    @ViewBuilder var page: () -> Page
    /// The drawer's content, given how many times it has gone all the way in.
    var drawer: (Int) -> Drawer
    /// Read here so a change of either updates the controller.
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.redactionReasons) private var redactionReasons
    #if DEBUG && targetEnvironment(simulator)
    @ObservedObject private var testRedaction = LedgerAgentTestLaunchRedaction.shared
    #endif

    func makeUIViewController(context: Context) -> LedgerAgentDrawerController {
        let controller = LedgerAgentDrawerController()
        state.controller = controller
        return controller
    }

    func updateUIViewController(_ controller: LedgerAgentDrawerController, context: Context) {
        state.controller = controller
        // The drawer's hosting controller starts an environment of its own:
        // hand it this one, with everything the app put in it.
        var environment = context.environment
        #if DEBUG && targetEnvironment(simulator)
        if testRedaction.held { environment.redactionReasons.insert(.privacy) }
        #endif
        controller.pushes = environment.horizontalSizeClass != .regular
        controller.reduceMotion = environment.accessibilityReduceMotion
        controller.edgeOpens = edgeOpens
        // The page takes the environment from the tab host it sits in, as
        // every tab's page does (`Tabs.Root`). Copied in whole here
        // (`\.self`), it left a page opened by a cold launch out of the
        // accessibility tree while it was drawn (IOS-75).
        controller.setPage(AnyView(page()
            // The page's own glass bar, in every width: the system bar of
            // the stack around this controller cannot move with the card.
            .environment(\.ledgerChromeDrawsOwnBar, true)))
        // Built while the app was not in front (locked, behind Face ID or
        // the launch cover), the drawer is drawn privacy-redacted; how it
        // looks is part of what it is drawn from, so it is drawn again once
        // the app is in front.
        let look = LedgerAgentDrawerLook(active: scenePhase == .active, redaction: environment.redactionReasons.rawValue)
        controller.revealsWhileInactive = revealsWhileInactive
        controller.updateDrawer(key: drawerKey, look: look) { closings, redaction in
            // Redacted as the drawer's own hosting controller is, not as this
            // copy says. SwiftUI draws privacy-sensitive content twice, as it
            // is and redacted, and can update this view from the redacted
            // pass with the app in front: the copy then carried `.privacy`,
            // both of the drawer's drawings were redacted, and a drawer
            // opened then (often right after a cold launch) was a skeleton,
            // every row a grey block.
            AnyView(drawer(closings).environment(\.redactionReasons, redaction).environment(\.self, environment))
        }
    }

    static func dismantleUIViewController(_ controller: LedgerAgentDrawerController, coordinator: ()) {
        controller.cancelMotion()
        LedgerAgentPageCardChrome.shared.restore()
    }
}

/// The drawer's state, shared by the chat page (its history button), the
/// drawer's content and the stack that pushes the places picked in it.
/// `route` is published, and `sheetShown` for a regular width; opening and
/// closing the drawer never redraws SwiftUI.
///
/// In a regular width (iPad) history is a sheet instead of this drawer: the
/// split view's sidebar already holds the left edge there, and a second
/// panel beside it put two left columns on screen with the page showing
/// through the drawer. `usesSheet` says which one the history button opens.
@MainActor
final class LedgerAgentDrawerState: ObservableObject {
    /// A place picked at the top of the drawer, pushed on the page's stack.
    @Published var route: LedgerAgentDrawerRoute?
    /// History as a sheet over the page, in a regular width.
    @Published var sheetShown = false
    /// Set by `LedgerAgentView` for a regular width.
    var usesSheet = false
    fileprivate weak var controller: LedgerAgentDrawerController?
    let actions = LedgerAgentDrawerActions()
    /// Set by the chat page, which owns these.
    var openSettings: () -> Void = {}
    var revise: (LedgerAgentArtifactSpec) -> Void = { _ in }
    var ask: (String) -> Void = { _ in }
    /// Up from its open until its dismissal finished: nothing else can be
    /// presented or pushed under a sheet on its way out.
    private var sheetUp = false
    private var afterSheet: (() -> Void)?

    init() {
        actions.close = { [weak self] in self?.close() }
        actions.openSettings = { [weak self] in self?.afterClosing { self?.openSettings() } }
        actions.openRoute = { [weak self] route in self?.afterClosing { self?.route = route } }
    }

    var isPresented: Bool { usesSheet ? sheetUp : controller?.isOpen ?? false }

    func open() {
        if usesSheet {
            sheetUp = true
            sheetShown = true
        } else {
            controller?.setOpen(true, animated: true)
        }
    }

    func close(animated: Bool = true) {
        if usesSheet {
            if sheetShown { sheetShown = false }
        } else {
            controller?.setOpen(false, animated: animated)
        }
    }

    /// Runs `action` once history is out of the way: at once beside the
    /// drawer, which a pushed page or a sheet simply covers, and after the
    /// dismissal of the history sheet.
    private func afterClosing(_ action: @escaping () -> Void) {
        guard usesSheet, sheetUp else { return action() }
        afterSheet = action
        close()
    }

    /// The history sheet has gone; what waited for it runs now.
    func sheetDismissed() {
        sheetUp = false
        let action = afterSheet
        afterSheet = nil
        action?()
    }
}

/// Whether the app was in front, and what SwiftUI redacted, when the
/// drawer's content was handed its environment.
struct LedgerAgentDrawerLook: Equatable {
    var active: Bool
    var redaction: Int
}

/// What the drawer's hosting controller shows. Its content is redrawn when
/// the drawer has closed (to put a search away), its key changed or, with
/// it closed, the app came to the front; never for an open or a close.
@MainActor
private final class LedgerAgentDrawerFeed: ObservableObject {
    var make: (Int, RedactionReasons) -> AnyView = { _, _ in AnyView(EmptyView()) }
    var key: AnyHashable?
    @Published var closings = 0
    @Published var insets = EdgeInsets()
    /// See `LedgerAgentDrawerShell.revealsWhileInactive`. Published, so an
    /// open drawer is drawn again as the reveal starts and ends.
    @Published var revealsWhileInactive = false
}

private struct LedgerAgentDrawerHostView: View {
    @ObservedObject var feed: LedgerAgentDrawerFeed
    /// This hosting controller's own: SwiftUI's, for each of its drawings.
    @Environment(\.redactionReasons) private var redaction

    var body: some View {
        feed.make(feed.closings, LedgerAgentDrawerController.drawerRedaction(redaction, revealsWhileInactive: feed.revealsWhileInactive))
            .safeAreaPadding(feed.insets)
    }
}

#if DEBUG && targetEnvironment(simulator)
/// `LEDGER_TEST_LAUNCH_REDACTION=<seconds>`: the environment the drawer is
/// handed carries `.privacy` for that long after the page first shows, as
/// SwiftUI can hand it with the app in front, so a UI test opens the drawer
/// while it does.
@MainActor
final class LedgerAgentTestLaunchRedaction: ObservableObject {
    static let shared = LedgerAgentTestLaunchRedaction()
    @Published private(set) var held: Bool

    private init() {
        let hold = ProcessInfo.processInfo.environment["LEDGER_TEST_LAUNCH_REDACTION"].flatMap(TimeInterval.init)
        held = hold != nil
        guard let hold else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(hold))
            self?.held = false
        }
    }
}
#endif

private struct LedgerChromeDrawsOwnBarKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The page draws its glass bar in a regular width too: it is inside the
    /// drawer's card, which the system navigation bar would not follow.
    var ledgerChromeDrawsOwnBar: Bool {
        get { self[LedgerChromeDrawsOwnBarKey.self] }
        set { self[LedgerChromeDrawsOwnBarKey.self] = newValue }
    }
}

@MainActor
final class LedgerAgentDrawerController: UIViewController, UIGestureRecognizerDelegate {
    var pushes = true {
        didSet { if oldValue != pushes { relayout() } }
    }
    var reduceMotion = false
    var edgeOpens = false {
        didSet { updatePan() }
    }
    private(set) var isOpen = false
    var revealsWhileInactive: Bool {
        get { drawerFeed.revealsWhileInactive }
        set { if drawerFeed.revealsWhileInactive != newValue { drawerFeed.revealsWhileInactive = newValue } }
    }

    /// What the drawer is redacted for, from its hosting controller's own
    /// redaction. A drawer opened right after a cold launch, with Face ID
    /// passed and its sheet still going away, was otherwise a skeleton,
    /// every row a grey block, until the scene turned active.
    nonisolated static func drawerRedaction(_ host: RedactionReasons, revealsWhileInactive: Bool) -> RedactionReasons {
        revealsWhileInactive ? host.subtracting(.privacy) : host
    }

    /// FlowDown's numbers: the card's corners, its distance from the safe
    /// area at the top and the bottom, how much of it stays on screen, the
    /// gap between it and the drawer, and how far the drawer slides in.
    static let cardRadius: CGFloat = 28
    static let cardInset: CGFloat = 20
    static let cardShowing: CGFloat = 40
    static let gutter: CGFloat = 20
    static let parallax: CGFloat = 70
    /// A drag this far decides, as FlowDown's sidebar does.
    static let commitDistance: CGFloat = 100
    static let springDuration: TimeInterval = 0.5
    static let springDamping: CGFloat = 0.9

    private let pageHost = UIHostingController(rootView: AnyView(EmptyView()))
    private var drawerHost: UIHostingController<AnyView>?
    private var pageContent = AnyView(EmptyView())
    /// The safe area the page and the drawer are laid out in: this view's,
    /// never their own. UIKit works out a view's safe area from where its
    /// frame lies, so a page moved into a card would lose its own and be
    /// laid out again at every open and close; they are given this one
    /// instead (`safeAreaRegions` leaves them the keyboard alone).
    private var appliedSafeArea: UIEdgeInsets?
    /// What lies behind the drawer and around the card: the drawer's ground.
    private let ground = UIView()
    /// Carries the card's transform and shadow.
    private let card = UIView()
    /// Rounds the card's corners.
    private let clip = UIView()
    /// Over the page while the drawer is out: a tap on it closes the drawer.
    /// In a regular width it also dims the page.
    private let veil = UIView()
    private let pan = UIPanGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    private let haptic = UIImpactFeedbackGenerator(style: .medium)
    private static let logger = Logger(subsystem: "app.beancount.ledger", category: "agent-drawer")

    /// Where the drawer is: how far the card is pushed (compact) or the
    /// drawer is out (regular), in points.
    private var offset: CGFloat = 0
    /// How far the page is drawn back into a card, from 0 to 1.
    private var carded: CGFloat = 0
    private var animator: UIViewPropertyAnimator?
    private var closings = 0
    private let drawerFeed = LedgerAgentDrawerFeed()
    private var preloaded = false
    /// The look the drawer was last drawn with, and the newest one handed in.
    private var drawnLook: LedgerAgentDrawerLook?
    private var latestLook: LedgerAgentDrawerLook?
    private var dragBase: CGFloat = 0
    private var committed = false
    private var touchDown: CGPoint?
    private var lastSize: CGSize = .zero
    private var lastSafeArea: UIEdgeInsets = .zero

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        ground.backgroundColor = LedgerAgentPalette.groundTopUI
        ground.isHidden = true
        view.addSubview(ground)

        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0
        card.layer.shadowOffset = .zero
        clip.clipsToBounds = true
        clip.layer.cornerCurve = .continuous
        view.addSubview(card)
        card.addSubview(clip)

        addChild(pageHost)
        pageHost.safeAreaRegions = .keyboard
        pageHost.view.backgroundColor = .clear
        clip.addSubview(pageHost.view)
        pageHost.didMove(toParent: self)

        veil.backgroundColor = .black
        veil.alpha = 0
        veil.isHidden = true
        veil.isAccessibilityElement = true
        veil.accessibilityLabel = String(localized: "关闭历史对话")
        veil.accessibilityTraits = .button
        veil.accessibilityIdentifier = "ledger-agent-history-dismiss"
        tap.addTarget(self, action: #selector(tapped))
        veil.addGestureRecognizer(tap)

        pan.addTarget(self, action: #selector(panned(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        updatePan()
        // A definite state before the first layout: drawer closed ⇒ page seen.
        settleVisibility()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // A cold launch shows the page with the drawer closed; make sure
        // VoiceOver and UI tests see it, whatever the flags were left at.
        settleVisibility()
        guard !preloaded else { return }
        preloaded = true
        schedulePreload()
    }

    /// Once the page has settled, so the drawer's first build never lands
    /// on the page's own first frames.
    private func schedulePreload() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.preloadDelay) { [weak self] in
            self?.preloadDrawer()
        }
    }

    private static var preloadDelay: TimeInterval {
        #if DEBUG
        // UI tests stretch it to send the app away before it fires.
        if let raw = ProcessInfo.processInfo.environment["LEDGER_TEST_DRAWER_PRELOAD_DELAY"],
           let delay = TimeInterval(raw) { return delay }
        #endif
        return 0.8
    }

    /// Builds the drawer ahead of the first open, only with the app in front:
    /// built behind the lock or in the background it would be drawn redacted.
    /// It is tried again when the app comes to the front (`updateDrawer`).
    private func preloadDrawer() {
        guard drawerHost == nil else { return }
        guard view.window?.windowScene?.activationState == .foregroundActive else {
            Self.logger.notice("drawer preload skipped: app not in front")
            return
        }
        loadDrawer()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.size != lastSize || view.safeAreaInsets != lastSafeArea else { return }
        lastSize = view.bounds.size
        lastSafeArea = view.safeAreaInsets
        applySafeArea()
        relayout()
    }

    private func relayout() {
        guard isViewLoaded else { return }
        cancelMotion()
        // Frames are set with the transforms off; they go back on below.
        card.transform = .identity
        drawerHost?.view.transform = .identity
        veil.removeFromSuperview()
        let bounds = view.bounds
        ground.frame = bounds
        card.bounds = CGRect(origin: .zero, size: bounds.size)
        card.center = CGPoint(x: bounds.midX, y: bounds.midY)
        clip.frame = card.bounds
        pageHost.view.frame = clip.bounds
        if pushes {
            clip.addSubview(veil)
            veil.frame = clip.bounds
        } else {
            view.insertSubview(veil, aboveSubview: card)
            veil.frame = bounds
        }
        if let drawer = drawerHost?.view {
            drawer.frame = drawerFrame
            drawer.backgroundColor = drawerBackground
            if pushes { view.insertSubview(drawer, belowSubview: card) } else { view.addSubview(drawer) }
        }
        offset = isOpen ? openOffset : 0
        carded = isOpen && pushes ? 1 : 0
        apply()
        settleVisibility()
    }

    // MARK: Content

    func setPage(_ page: AnyView) {
        pageContent = page
        pageHost.rootView = AnyView(page.safeAreaPadding(Self.edgeInsets(view.safeAreaInsets)))
        // The page's accessibility follows the page being installed, not
        // only the drawer's animations.
        settleVisibility()
    }

    /// The drawer's content for the next time it is drawn, and whether
    /// that is now: when `key` changed, or when `look` changed with the
    /// drawer all the way in. A drawer that is out keeps what it shows (a
    /// search being typed in it) and is drawn again when it closes.
    func updateDrawer(key: AnyHashable, look: LedgerAgentDrawerLook, make: @escaping (Int, RedactionReasons) -> AnyView) {
        drawerFeed.make = make
        let cameToFront = look.active && latestLook?.active == false
        latestLook = look
        if drawerFeed.key != key {
            drawerFeed.key = key
            redrawDrawer()
        } else if drawerHost != nil, look != drawnLook {
            if isClosed {
                Self.logger.notice("drawer redrawn: active \(look.active, privacy: .public), redaction \(look.redaction, privacy: .public)")
                redrawDrawer()
            } else {
                Self.logger.notice("drawer redraw waits for it to close")
            }
        }
        if cameToFront, preloaded, drawerHost == nil { schedulePreload() }
    }

    private func redrawDrawer() {
        drawnLook = latestLook
        drawerFeed.objectWillChange.send()
    }

    private var isClosed: Bool { !isOpen && offset == 0 && animator == nil }

    private func applySafeArea() {
        guard appliedSafeArea != view.safeAreaInsets else { return }
        appliedSafeArea = view.safeAreaInsets
        setPage(pageContent)
        // The bar's row is the page's. Pushed aside, the drawer runs to the
        // screen's safe area — given the page's as well it left the bar's row
        // bare under its list; sliding over the page, the bar still lies over
        // it, so the drawer clears it.
        var insets = pushes ? screenSafeArea : view.safeAreaInsets
        insets.right = 0
        drawerFeed.insets = Self.edgeInsets(insets)
    }

    private static func edgeInsets(_ insets: UIEdgeInsets) -> EdgeInsets {
        EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
    }

    /// The drawer's list is built once, soon after the page appears or when
    /// the drawer first starts to come out, and then stays under the card:
    /// building it on the first open, and drawing it again each time it
    /// came back from hidden, were the hitches at the start of an open.
    private func loadDrawer() {
        guard drawerHost == nil else { return }
        let host = UIHostingController(rootView: AnyView(LedgerAgentDrawerHostView(feed: drawerFeed)))
        host.safeAreaRegions = .keyboard
        host.view.backgroundColor = drawerBackground
        addChild(host)
        if pushes { view.insertSubview(host.view, belowSubview: card) } else { view.addSubview(host.view) }
        host.view.frame = drawerFrame
        host.didMove(toParent: self)
        drawerHost = host
        drawnLook = latestLook
        let look = latestLook
        Self.logger.notice("drawer built: active \(look?.active ?? false, privacy: .public), redaction \(look?.redaction ?? 0, privacy: .public)")
        apply()
    }

    /// Pushed aside, the page uncovers the ground behind the drawer. Sliding
    /// over the page, the drawer brings its own: its list draws no
    /// background, and the page would read through it under the dim.
    private var drawerBackground: UIColor {
        pushes ? .clear : LedgerAgentPalette.groundTopUI
    }

    // MARK: Geometry

    private var drawerWidth: CGFloat {
        let width = view.bounds.width
        return pushes ? max(0, width - Self.cardShowing - Self.gutter) : min(width * 0.8, 400)
    }

    /// The offset with the drawer all the way out.
    private var openOffset: CGFloat {
        pushes ? max(0, view.bounds.width - Self.cardShowing) : drawerWidth
    }

    private var drawerFrame: CGRect {
        CGRect(x: 0, y: 0, width: drawerWidth, height: view.bounds.height)
    }

    /// The screen's safe area: the window's, not the page's. The tabs shell is
    /// drawn over the page and hands the page the bar's row on top of this
    /// view's bottom inset; the card is the *screen*, so taken from the page it
    /// was drawn back by the bar's row and left the ground bare under it
    /// (IOS-80 follow-up).
    private var screenSafeArea: UIEdgeInsets {
        view.window?.safeAreaInsets ?? view.safeAreaInsets
    }

    /// The page's scale as a card: the height FlowDown gives its card, 20pt
    /// inside the screen's safe area at the top and the bottom, over the page's.
    private var cardScale: CGFloat {
        let height = view.bounds.height
        guard height > 0 else { return 1 }
        let safe = screenSafeArea
        return max(0.5, (height - safe.top - safe.bottom - Self.cardInset * 2) / height)
    }

    private var progress: CGFloat { openOffset > 0 ? offset / openOffset : 0 }

    /// Puts every layer where `offset` and `carded` say, without animating
    /// unless called in an animation block.
    private func apply() {
        let size = view.bounds.size
        if pushes {
            let scale = 1 - carded * (1 - cardScale)
            let safe = screenSafeArea
            // Scaled about its centre, the card's leading edge moves in by
            // half what it loses; it is moved back to sit at `offset`.
            let x = offset - size.width * (1 - scale) / 2
            let y = carded * (safe.top - safe.bottom) / 2
            card.transform = CGAffineTransform(translationX: x, y: y).scaledBy(x: scale, y: scale)
            clip.layer.cornerRadius = carded * Self.cardRadius / scale
            card.layer.shadowRadius = 8 / scale
            drawerHost?.view.transform = CGAffineTransform(
                translationX: (min(1, max(0, progress)) - 1) * Self.parallax, y: 0)
            // Clear but there: a view under 1% opacity takes no touches.
            veil.backgroundColor = .clear
            veil.alpha = 1
        } else {
            card.transform = .identity
            clip.layer.cornerRadius = 0
            drawerHost?.view.transform = CGAffineTransform(translationX: offset - drawerWidth, y: 0)
            let strength: CGFloat = traitCollection.userInterfaceStyle == .dark ? 0.45 : 0.2
            veil.backgroundColor = .black
            veil.alpha = strength * min(1, max(0, progress))
        }
        // The tabs shell draws the icon bar above this page; the bar belongs
        // to the page, so it takes the card's transform in the same animation.
        LedgerAgentPageCardChrome.shared.tabBar?.transform = card.transform
    }

    /// The card's shadow, faded on the card's spring rather than switched.
    private func setShadow(_ on: Bool) {
        let layer = card.layer
        let opacity: Float = on && pushes ? 0.1 : 0
        let radius = Self.cardRadius / cardScale
        layer.shadowPath = UIBezierPath(roundedRect: card.bounds, cornerRadius: radius).cgPath
        guard layer.shadowOpacity != opacity else { return }
        let fade = CABasicAnimation(keyPath: "shadowOpacity")
        fade.fromValue = layer.presentation()?.shadowOpacity ?? layer.shadowOpacity
        fade.toValue = opacity
        fade.duration = 0.3
        layer.add(fade, forKey: "fade")
        layer.shadowOpacity = opacity
    }

    /// What is drawn, interactive and seen by VoiceOver for where the
    /// drawer is now.
    private func settleVisibility() {
        let out = isOpen || offset > 0.5 || animator != nil
        ground.isHidden = !(out && pushes)
        veil.isHidden = !isOpen
        pageHost.view.accessibilityElementsHidden = isOpen
        drawerHost?.view.accessibilityElementsHidden = !isOpen
        drawerHost?.view.accessibilityViewIsModal = isOpen
    }

    // MARK: Opening and closing

    func setOpen(_ open: Bool, animated: Bool) {
        guard isViewLoaded else {
            isOpen = open
            return
        }
        if open { loadDrawer() }
        let changed = open != isOpen
        isOpen = open
        if changed && open { haptic.impactOccurred() }
        if open { view.endEditing(true) }
        if animated {
            settle(speed: 0)
        } else {
            cancelMotion()
            offset = open ? openOffset : 0
            carded = open && pushes ? 1 : 0
            apply()
            setShadow(open)
            finished()
        }
    }

    /// Stops a running animation where it has the layers on screen now.
    func cancelMotion() {
        guard let animator else { return }
        LedgerMotionProbe.shared.end("drawer-settle")
        readPresentation()
        animator.stopAnimation(true)
        self.animator = nil
        apply()
    }

    /// `offset` and `carded` read back from what is on screen.
    private func readPresentation() {
        let width = view.bounds.width
        if pushes {
            guard let shown = card.layer.presentation()?.affineTransform() else { return }
            let scale = shown.a
            let full = 1 - cardScale
            carded = full > 0 ? min(1, max(0, (1 - scale) / full)) : 0
            offset = shown.tx + width * (1 - scale) / 2
        } else if let shown = drawerHost?.view.layer.presentation()?.affineTransform() {
            offset = shown.tx + drawerWidth
        }
    }

    /// Brings the drawer to where `isOpen` says, carrying on at `speed`
    /// (points per second) from a finger that let go of it.
    private func settle(speed: CGFloat) {
        cancelMotion()
        let target = isOpen ? openOffset : 0
        let targetCard: CGFloat = isOpen && pushes ? 1 : 0
        let distance = target - offset
        // A spring's initial velocity is a share of the distance per second;
        // a fling faster than the distance allows is capped so the card does
        // not overshoot far past its place.
        let relative = abs(distance) > 1 ? min(12, max(-12, speed / distance)) : 0
        let timing: UITimingCurveProvider = reduceMotion
            ? UICubicTimingParameters(animationCurve: .easeInOut)
            : UISpringTimingParameters(dampingRatio: Self.springDamping,
                                       initialVelocity: CGVector(dx: relative, dy: 0))
        let animator = UIViewPropertyAnimator(duration: reduceMotion ? 0.2 : Self.springDuration,
                                              timingParameters: timing)
        self.animator = animator
        LedgerMotionProbe.shared.begin("drawer-settle")
        settleVisibility()
        setShadow(isOpen)
        animator.addAnimations { [weak self] in
            guard let self else { return }
            offset = target
            carded = targetCard
            apply()
        }
        animator.addCompletion { [weak self] position in
            guard let self, position == .end, self.animator === animator else { return }
            self.animator = nil
            LedgerMotionProbe.shared.end("drawer-settle")
            finished()
        }
        animator.startAnimation()
    }

    private func finished() {
        settleVisibility()
        updatePan()
        if !isOpen {
            // Out of sight now: a search in it is put away.
            closings += 1
            // Drawn again with the newest environment, a look that waited
            // for the close among it.
            drawnLook = latestLook
            drawerFeed.closings = closings
        }
    }

    @objc private func tapped() {
        guard isOpen else { return }
        setOpen(false, animated: true)
    }

    // MARK: Dragging

    private enum Mode { case off, opens, closes }

    private var mode: Mode {
        guard view.bounds.width > 0 else { return .off }
        if isOpen { return .closes }
        return edgeOpens ? .opens : .off
    }

    private func updatePan() {
        let enabled = mode != .off
        // A drag in progress keeps going; only a new one reads the change.
        if pan.isEnabled != enabled && (enabled || pan.state == .possible) { pan.isEnabled = enabled }
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let dx = pan.translation(in: view).x
        switch pan.state {
        case .began:
            LedgerMotionProbe.shared.begin("drawer-drag")
            loadDrawer()
            cancelMotion()
            dragBase = offset
            committed = false
            view.endEditing(true)
            ground.isHidden = !pushes
            dragged(dx)
        case .changed:
            dragged(dx)
        case .ended:
            LedgerMotionProbe.shared.end("drawer-drag")
            released(dx, speed: pan.velocity(in: view).x)
        case .cancelled, .failed:
            LedgerMotionProbe.shared.end("drawer-drag")
            released(dx, speed: 0)
        default:
            break
        }
    }

    private func dragged(_ dx: CGFloat) {
        guard !committed else { return }
        // Far enough to say which way: the spring takes it from here.
        if !isOpen && dx > Self.commitDistance {
            committed = true
            setOpen(true, animated: true)
            return
        }
        if isOpen && dx < -Self.commitDistance {
            committed = true
            setOpen(false, animated: true)
            return
        }
        // FlowDown's drag only moves the page sideways; drawing it back into
        // a card waits for the decision.
        offset = min(openOffset, max(0, dragBase + dx))
        apply()
    }

    private func released(_ dx: CGFloat, speed: CGFloat) {
        guard !committed else {
            committed = false
            return
        }
        let moved = offset - dragBase
        let open: Bool
        if isOpen {
            open = !(moved < -Self.commitDistance / 2 || speed < -300)
        } else {
            open = moved > Self.commitDistance / 2 || speed > 300
        }
        if open != isOpen {
            isOpen = open
            if open { haptic.impactOccurred() }
        }
        settle(speed: speed)
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if recognizer === pan { touchDown = touch.location(in: view) }
        return true
    }

    /// A drag starts only mostly sideways and in the direction of `mode`,
    /// on this page and nothing presented over it, and not over something a
    /// drag to the right already means something to.
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === pan else { return true }
        let mode = mode
        guard mode != .off, presentedViewController == nil else { return false }
        let now = pan.location(in: view)
        let start = touchDown ?? now
        var moved = CGPoint(x: now.x - start.x, y: now.y - start.y)
        if moved == .zero { moved = pan.velocity(in: view) }
        // Mostly sideways: a slanted scroll of the conversation stays a scroll.
        guard abs(moved.x) > abs(moved.y) * 1.2 else { return false }
        guard mode == .opens ? moved.x > 0 : moved.x < 0 else { return false }
        if mode == .closes { return true }
        // The bottom safe area, where the tab bar lies over the page: a finger
        // sliding there changes tab, it does not pull the drawer out.
        if start.y >= view.bounds.height - view.safeAreaInsets.bottom { return false }
        if start.x <= view.safeAreaInsets.left + 24 { return true }
        guard let hit = view.hitTest(start, with: nil) else { return true }
        return !Self.claimsRightwardDrag(from: hit, upTo: view)
    }

    /// A slider or other control, or a scroll view scrolled away from its
    /// leading end (a wide table, a code block).
    private static func claimsRightwardDrag(from hit: UIView, upTo page: UIView) -> Bool {
        var current: UIView? = hit
        while let view = current, view !== page {
            if view is UISlider || view is UISwitch || view is UIDatePicker { return true }
            if let scroll = view as? UIScrollView {
                let insets = scroll.adjustedContentInset
                let scrollsSideways = scroll.contentSize.width + insets.left + insets.right > scroll.bounds.width + 1
                if scrollsSideways && scroll.contentOffset.x > -insets.left + 1 { return true }
            }
            current = view.superview
        }
        return false
    }

    /// The page's and the drawer's own drags, scrolls and row swipes among
    /// them, wait to see whether this one takes the touch. It decides on the
    /// first movement, so they start as soon as it does not.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard recognizer === pan, other !== pan, other is UIPanGestureRecognizer,
              let otherView = other.view else { return false }
        return otherView.isDescendant(of: view)
    }

    override func accessibilityPerformEscape() -> Bool {
        guard isOpen else { return false }
        setOpen(false, animated: true)
        return true
    }
}
#endif
