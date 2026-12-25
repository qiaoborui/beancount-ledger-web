#if os(iOS)
import SwiftUI
import UIKit

/// The app's main navigation, in UIKit: which pages there are, which one is
/// shown, and the containers that hold them. A phone with a local ledger has
/// the icon bar (`TabsController`), a phone with a remote ledger the system
/// tab bar (`LedgerSystemTabsController`), and a regular width (an iPad) a
/// sidebar beside the page (`LedgerSplitController`).
///
/// Each page is a hosting controller made the first time it is shown and
/// kept after, with its own SwiftUI navigation stack (`LedgerShellPage`):
/// SwiftUI's `navigationDestination` only pushes inside a `NavigationStack`,
/// not onto a `UINavigationController`. The shell changes only which page is
/// shown; a change anywhere else in the session no longer rebuilds every tab.
///
/// `MainTabView` (in RootView.swift) works out the layout from the session
/// and hands it over through `LedgerShellHost`; routes, sheets and the launch
/// page stay there.
struct LedgerShellLayout: Equatable {
    enum Mode: Equatable {
        /// A local ledger on a phone: Pilot, the chosen tabs, 更多.
        case icon
        /// A remote ledger on a phone: the chosen tabs, 更多 and 搜索.
        case system
        /// A regular width: the sidebar and the selected page.
        case split
    }

    var mode: Mode
    /// The tabs in the bar, without 更多 and 搜索 in `.system`; none in `.split`.
    var tabs: [LedgerDestination]
    /// The selected tab, or the sidebar's row. `.settings` is 更多.
    var selection: LedgerDestination
}

/// What the shell's pages read from it.
@MainActor @Observable
final class LedgerShellState {
    /// The selected tab or sidebar row.
    var selection: LedgerDestination?
    /// The icon bar, for the pages under it; nil otherwise.
    var iconBar: LedgerIconTabBarModel?
    /// A page that is not a tab, opened from 更多.
    var moreDestination: LedgerDestination?
    /// The sidebar is folded away (regular width).
    var sidebarHidden = false
    @ObservationIgnored var toggleSidebar: () -> Void = {}
}

/// What a page's navigation stack starts from.
enum LedgerShellRoot: Hashable {
    case destination(LedgerDestination)
    /// 更多, which lists the pages that are not tabs.
    case more
    /// The system tab bar's 搜索.
    case search
}

struct LedgerShellHost: UIViewControllerRepresentable {
    let layout: LedgerShellLayout
    let iconBar: LedgerIconTabBarModel?
    let state: LedgerShellState
    let session: LedgerSession
    /// False under the lock surface, the launch cover and the privacy cover.
    let active: Bool
    let select: (LedgerDestination) -> Void

    func makeUIViewController(context: Context) -> LedgerShellController {
        LedgerShellController(session: session, state: state)
    }

    func updateUIViewController(_ controller: LedgerShellController, context: Context) {
        controller.select = select
        controller.show(layout, iconBar: iconBar)
        controller.setActive(active)
    }
}

@MainActor
final class LedgerShellController: UIViewController {
    var select: (LedgerDestination) -> Void = { _ in }

    private let session: LedgerSession
    private let state: LedgerShellState
    private var layout: LedgerShellLayout?
    private var iconBar: LedgerIconTabBarModel?
    private var content: UIViewController?
    /// The width the icon bar's spacing was worked out for.
    private var barWidth: CGFloat = 0
    /// The icon bar's tab shown ahead of the session (`makeIconTabs`), and
    /// whether the session has been told.
    private var pending: (tab: LedgerDestination, told: Bool)?
    private var tellSession: DispatchWorkItem?

    init(session: LedgerSession, state: LedgerShellState) {
        self.session = session
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "ledger-shell"
    }

    func setActive(_ active: Bool) {
        view.isUserInteractionEnabled = active
        view.accessibilityElementsHidden = !active
    }

    func show(_ layout: LedgerShellLayout, iconBar: LedgerIconTabBarModel?) {
        var layout = layout
        if let pending {
            // A tab the bar chose and the session has not been told yet
            // stays shown; the first layout after it is told is the
            // session's own again.
            if pending.told { self.pending = nil } else { layout.selection = pending.tab }
        }
        var iconBar = iconBar
        if let perform = iconBar?.perform {
            // A menu row selects its tab first; the session hears of the tab
            // before the row's link, so the link has the last word.
            iconBar?.perform = { [weak self] item in
                self?.tellNow()
                perform(item)
            }
        }
        self.iconBar = iconBar
        if state.iconBar != iconBar { state.iconBar = iconBar }
        if state.selection != layout.selection { state.selection = layout.selection }
        guard layout != self.layout else { return }
        let mode = self.layout?.mode
        self.layout = layout
        if mode != layout.mode { install(layout.mode) }
        apply(layout)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The icon bar's spacing follows the width (Split View, rotation).
        if let layout, layout.mode == .icon, view.bounds.width != barWidth { apply(layout) }
    }

    // MARK: Containers

    private func install(_ mode: LedgerShellLayout.Mode) {
        if let content {
            content.willMove(toParent: nil)
            content.view.removeFromSuperview()
            content.removeFromParent()
        }
        state.toggleSidebar = {}
        let controller: UIViewController = switch mode {
        case .icon: makeIconTabs()
        case .system: makeSystemTabs()
        case .split: makeSplit()
        }
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(controller.view)
        controller.didMove(toParent: self)
        content = controller
    }

    private func makeIconTabs() -> UIViewController {
        let tabs = TabsController<LedgerDestination>()
        tabs.onSelect = { [weak self, weak tabs] destination in
            guard let self, var layout, destination != layout.selection else { return }
            LedgerFeedback.selection()
            // The page changes here, in the same touch, and the session
            // hears of it once the finger lifts: a finger dragging the lens
            // across the bar crosses a tab every few frames, and each
            // `primaryDestinationID` change made every mounted page work
            // its SwiftUI body out again under the finger (60–80 ms on a
            // phone), even when the finger only paused.
            let start = CACurrentMediaTime()
            layout.selection = destination
            self.layout = layout
            apply(layout)
            LedgerMotionProbe.shared.note(String(format: "tab-switch %@ %.1fms", destination.rawValue,
                                                 (CACurrentMediaTime() - start) * 1000))
            pending = (destination, false)
            tellSession?.cancel()
            if tabs?.touching != true { tellLater() }
        }
        tabs.onTouchEnd = { [weak self] in
            guard let self, pending?.told == false else { return }
            tellLater()
        }
        return tabs
    }

    /// Tells the session after the lens has settled.
    private func tellLater() {
        tellSession?.cancel()
        let tell = DispatchWorkItem { [weak self] in self?.tellPending() }
        tellSession = tell
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: tell)
    }

    private func tellNow() {
        tellSession?.cancel()
        tellSession = nil
        if pending?.told == false { tellPending() }
    }

    private func tellPending() {
        guard let tab = pending?.tab else { return }
        pending = (tab, true)
        let start = CACurrentMediaTime()
        iconBar?.select(tab)
        LedgerMotionProbe.shared.note(String(format: "tab-tell %@ %.1fms", tab.rawValue,
                                             (CACurrentMediaTime() - start) * 1000))
    }

    private func makeSystemTabs() -> UIViewController {
        let tabs = LedgerSystemTabsController()
        tabs.onSelect = { [weak self] in self?.select($0) }
        tabs.makePage = { [unowned self] root, tab in page(root, tab: tab) }
        return tabs
    }

    private func makeSplit() -> UIViewController {
        let sidebar = UIHostingController(rootView: LedgerSidebarColumn(state: state, session: session) { [weak self] in
            self?.select($0)
        })
        let split = LedgerSplitController(sidebar: sidebar, state: state)
        split.makePage = { [unowned self] destination in
            page(.destination(destination), tab: destination, sidebarToggle: true)
        }
        return split
    }

    private func apply(_ layout: LedgerShellLayout) {
        switch content {
        case let tabs as TabsController<LedgerDestination>:
            guard let iconBar else { return }
            barWidth = view.bounds.width
            let pages = LedgerIconTabs.pages(iconBar) { [unowned self] destination in
                page(destination == .settings ? .more : .destination(destination), tab: destination)
            }
            tabs.show(pages, selected: layout.selection,
                      style: LedgerGlassTabs.style(count: pages.count, width: barWidth))
        case let tabs as LedgerSystemTabsController:
            tabs.show(layout.tabs, selected: layout.selection)
        case let split as LedgerSplitController:
            split.show(layout.selection)
        default:
            break
        }
    }

    private func page(_ root: LedgerShellRoot, tab: LedgerDestination, sidebarToggle: Bool = false) -> UIViewController {
        let host = UIHostingController(rootView: LedgerShellPage(root: root, tab: tab, state: state, session: session,
                                                                 sidebarToggle: sidebarToggle))
        // The page's own ground, so a page not drawn yet is never see-through.
        host.view.backgroundColor = .ledgerThemed(.page)
        return host
    }
}

/// A page of the shell: its own navigation stack, and what SwiftUI gave the
/// shell's pages when they were drawn inside it (the session, the icon bar,
/// whether the tab is selected, the scene phase, the tint and the soft top
/// edge).
struct LedgerShellPage: View {
    let root: LedgerShellRoot
    let tab: LedgerDestination
    let state: LedgerShellState
    let session: LedgerSession
    var sidebarToggle = false

    var body: some View {
        LedgerAgentHostedScene(content: stack)
    }

    private var stack: some View {
        NavigationStack {
            rootPage
                .modifier(LedgerSidebarToggle(state: state, requested: sidebarToggle))
        }
        .modifier(LedgerToastFootReader(selected: state.selection == tab, hasIconBar: state.iconBar != nil))
        .environment(\.ledgerIconTabBar, state.iconBar)
        .environment(\.ledgerTabSelected, state.selection == tab)
        .ledgerSoftTopEdge()
        .tint(BalancedPalette.fill)
        .environmentObject(session)
    }

    @ViewBuilder private var rootPage: some View {
        switch root {
        case let .destination(destination):
            LedgerDestinationView(destination: destination, isRoot: true)
        case .more:
            MoreView(overflowDestination: Binding(get: { state.moreDestination },
                                                  set: { state.moreDestination = $0 }))
        case .search:
            GlobalSearchPage()
        }
    }
}

/// The split view's sidebar, for a root page that draws its own bar and so
/// has no toolbar for `LedgerSidebarToggle` (Pilot).
struct LedgerSidebarControl: Equatable, Sendable {
    var hidden: Bool
    var toggle: @MainActor @Sendable () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.hidden == rhs.hidden }
}

private struct LedgerSidebarControlKey: EnvironmentKey {
    static let defaultValue: LedgerSidebarControl? = nil
}

extension EnvironmentValues {
    /// Set on the root page of a regular width; nil elsewhere.
    var ledgerSidebarControl: LedgerSidebarControl? {
        get { self[LedgerSidebarControlKey.self] }
        set { self[LedgerSidebarControlKey.self] = newValue }
    }
}

/// The button that brings a folded sidebar back, on the root page of a
/// regular width; while the sidebar shows, its own header has the button.
/// The split view's own button would sit in a navigation bar of UIKit's,
/// which the page's SwiftUI stack replaces. A page that hides the navigation
/// bar draws the same button in its own (`ledgerSidebarControl`).
private struct LedgerSidebarToggle: ViewModifier {
    let state: LedgerShellState
    let requested: Bool

    /// On a Mac the window's toolbar has the button (`LedgerMacTitlebar`).
    private var shown: Bool { requested && !LedgerMacTitlebar.isMac }

    func body(content: Content) -> some View {
        let state = state
        toolbar(content).environment(\.ledgerSidebarControl, shown ? LedgerSidebarControl(hidden: state.sidebarHidden) {
            state.toggleSidebar()
        } : nil)
    }

    @ViewBuilder private func toolbar(_ content: Content) -> some View {
        if shown, state.sidebarHidden {
            content.toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        state.toggleSidebar()
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .accessibilityLabel("显示边栏")
                    .accessibilityIdentifier("ledger-sidebar-toggle")
                }
            }
        } else {
            content
        }
    }
}

/// A remote ledger on a phone, where the assistant can't run: the system
/// tab bar, the chosen tabs, 更多, and 搜索 set apart from the others.
@MainActor
final class LedgerSystemTabsController: UITabBarController, UITabBarControllerDelegate {
    var onSelect: (LedgerDestination) -> Void = { _ in }
    var makePage: (LedgerShellRoot, LedgerDestination) -> UIViewController = { _, _ in UIViewController() }

    private var values: [LedgerDestination] = []
    private var pages: [LedgerDestination: UIViewController] = [:]

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        tabBar.tintColor = UIColor.ledgerThemed(.ink)
        if #available(iOS 26.0, *) { tabBarMinimizeBehavior = .onScrollDown }
    }

    func show(_ bar: [LedgerDestination], selected: LedgerDestination) {
        loadViewIfNeeded()
        let values = bar + [.settings, .search]
        if values != self.values {
            self.values = values
            pages = pages.filter { values.contains($0.key) }
            if #available(iOS 18.0, *) {
                // A destination that stays in the bar keeps its UITab: its view
                // controller is already that tab's, and UIKit refuses a
                // controller shared between two tabs while setTabs runs.
                let existing = Dictionary(tabs.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
                tabs = values.map { value in existing[value.rawValue] ?? tab(for: value) }
                // iOS 26 sets a search tab apart by itself; from iOS 27 only
                // the prominent tab is.
                if #available(iOS 27.0, *) { prominentTabIdentifier = LedgerDestination.search.rawValue }
            } else {
                viewControllers = values.map { value in
                    let page = page(for: value)
                    page.tabBarItem = UITabBarItem(title: Self.title(value), image: UIImage(systemName: Self.symbol(value)),
                                                   tag: 0)
                    return page
                }
            }
        }
        if #available(iOS 18.0, *) {
            if selectedTab?.identifier != selected.rawValue,
               let tab = tabs.first(where: { $0.identifier == selected.rawValue }) {
                selectedTab = tab
            }
        } else if let index = values.firstIndex(of: selected), selectedIndex != index {
            selectedIndex = index
        }
    }

    @available(iOS 18.0, *)
    private func tab(for value: LedgerDestination) -> UITab {
        let provider: (UITab) -> UIViewController = { [unowned self] _ in page(for: value) }
        if value == .search {
            return UISearchTab(title: Self.title(value), image: UIImage(systemName: Self.symbol(value)),
                               identifier: value.rawValue, viewControllerProvider: provider)
        }
        return UITab(title: Self.title(value), image: UIImage(systemName: Self.symbol(value)),
                     identifier: value.rawValue, viewControllerProvider: provider)
    }

    private func page(for value: LedgerDestination) -> UIViewController {
        if let page = pages[value] { return page }
        let root: LedgerShellRoot = switch value {
        case .settings: .more
        case .search: .search
        default: .destination(value)
        }
        let page = makePage(root, value)
        pages[value] = page
        return page
    }

    private static func title(_ value: LedgerDestination) -> String {
        switch value {
        case .settings: String(localized: "更多")
        case .search: String(localized: "搜索")
        default: value.barTitle
        }
    }

    private static func symbol(_ value: LedgerDestination) -> String {
        switch value {
        case .settings: "ellipsis"
        case .search: "magnifyingglass"
        default: value.systemImage
        }
    }

    @available(iOS 18.0, *)
    func tabBarController(_ tabBarController: UITabBarController, didSelectTab selectedTab: UITab, previousTab: UITab?) {
        if let value = LedgerDestination(rawValue: selectedTab.identifier) { onSelect(value) }
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        guard #unavailable(iOS 18.0), values.indices.contains(selectedIndex) else { return }
        onSelect(values[selectedIndex])
    }
}

/// A regular width: the sidebar beside the selected page. Each page keeps
/// its navigation stack when another row is chosen, as a tab does.
@MainActor
final class LedgerSplitController: UISplitViewController, UISplitViewControllerDelegate {
    var makePage: (LedgerDestination) -> UIViewController = { _ in UIViewController() }

    private let state: LedgerShellState
    private let detail = LedgerShellSlot()
    private var pages: [LedgerDestination: UIViewController] = [:]

    init(sidebar: UIViewController, state: LedgerShellState) {
        self.state = state
        super.init(style: .doubleColumn)
        // The app's name over the iPad's sidebar; a Mac draws no bar there.
        sidebar.title = LedgerMacTitlebar.isMac ? nil : "BeanPilot"
        sidebar.navigationItem.largeTitleDisplayMode = .never
        // On iOS 26 the column is the split view's own Liquid Glass sidebar,
        // which a hosting view's opaque background would cover.
        if #available(iOS 26.0, *) { sidebar.view.backgroundColor = .clear }
        // Folds the sidebar away from its own header, as the system's
        // button does; the page's root offers it back (`LedgerSidebarToggle`).
        // On a Mac the window's toolbar has the one button (`LedgerMacTitlebar`).
        if !LedgerMacTitlebar.isMac {
            let fold = UIBarButtonItem(image: UIImage(systemName: "sidebar.left"), primaryAction: UIAction { _ in
                state.toggleSidebar()
            })
            fold.accessibilityLabel = String(localized: "隐藏边栏")
            fold.accessibilityIdentifier = "ledger-sidebar-toggle"
            sidebar.navigationItem.rightBarButtonItem = fold
        }
        let primary = UINavigationController(rootViewController: sidebar)
        primary.navigationBar.prefersLargeTitles = false
        // A Mac's sidebar is the system's translucent one, under the window's
        // buttons and its sidebar button, and its rows start just below them,
        // as in Mail or Notes: no bar of its own and no app name above the
        // list (the menu bar names the app).
        if LedgerMacTitlebar.isMac {
            primaryBackgroundStyle = .sidebar
            primary.setNavigationBarHidden(true, animated: false)
        }
        // The page draws its own navigation bar in its SwiftUI stack.
        let secondary = UINavigationController(rootViewController: detail)
        secondary.setNavigationBarHidden(true, animated: false)
        setViewController(primary, for: .primary)
        setViewController(secondary, for: .secondary)
        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile
        displayModeButtonVisibility = .never
        minimumPrimaryColumnWidth = 220
        preferredPrimaryColumnWidth = 250
        maximumPrimaryColumnWidth = 320
        delegate = self
        state.toggleSidebar = { [weak self] in self?.toggleSidebar() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Folds the sidebar away, or brings it back.
    func toggleSidebar() {
        let hide = displayMode != .secondaryOnly
        state.sidebarHidden = hide
        LedgerSidebarCommand.shared.hidden = hide
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.3) {
            self.preferredDisplayMode = hide ? .secondaryOnly : .oneBesideSecondary
        }
    }

    // The menu bar's 显示/隐藏边栏 (⌃⌘S) and, on a Mac, the window's toolbar
    // act on the split view on screen.
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        LedgerSidebarCommand.shared.attach(self, hidden: displayMode == .secondaryOnly)
        LedgerMacTitlebar.shared.install(in: view.window?.windowScene)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        LedgerSidebarCommand.shared.detach(self)
        LedgerMacTitlebar.shared.uninstall()
    }

    func show(_ selection: LedgerDestination) {
        let page = pages[selection] ?? makePage(selection)
        pages[selection] = page
        detail.show(page)
    }

    func splitViewController(_ svc: UISplitViewController, willChangeTo displayMode: UISplitViewController.DisplayMode) {
        let hidden = displayMode == .secondaryOnly
        if state.sidebarHidden != hidden { state.sidebarHidden = hidden }
        if LedgerSidebarCommand.shared.hidden != hidden { LedgerSidebarCommand.shared.hidden = hidden }
    }

    func splitViewController(_ svc: UISplitViewController,
                             topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column)
        -> UISplitViewController.Column {
        .secondary
    }
}

/// Holds one child at a time, swapped without animation.
@MainActor
private final class LedgerShellSlot: UIViewController {
    private var content: UIViewController?

    func show(_ page: UIViewController) {
        guard page !== content else { return }
        if let content {
            content.willMove(toParent: nil)
            content.view.removeFromSuperview()
            content.removeFromParent()
        }
        addChild(page)
        page.view.frame = view.bounds
        page.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(page.view)
        page.didMove(toParent: self)
        content = page
    }

    override func contentScrollView(for edge: NSDirectionalRectEdge) -> UIScrollView? {
        content?.contentScrollView(for: edge)
    }
}

/// The sidebar column's page. The sidebar outlives a change of row, so the
/// pill it glides is its own state.
struct LedgerSidebarColumn: View {
    let state: LedgerShellState
    let session: LedgerSession
    let select: (LedgerDestination) -> Void
    @State private var pill: LedgerDestination?

    var body: some View {
        LedgerAgentHostedScene(content: LedgerSidebar(selection: state.selection ?? .overview, pill: $pill, select: select)
            .accessibilityIdentifier("ledger-sidebar")
            .navigationTitle("BeanPilot")
            .modifier(LedgerSidebarChrome())
            .navigationBarTitleDisplayMode(.inline)
            .ledgerSoftTopEdge()
            .tint(BalancedPalette.fill)
            .environmentObject(session))
    }
}
#endif
