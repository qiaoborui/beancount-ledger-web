// Adapted from Tabs by Sunnie Kapar, https://github.com/sunniekapar/tabs
// (Sources/Tabs.swift), used under the MIT License below. See
// App/LedgerMobile/THIRD_PARTY_NOTICES.md.
//
// Changes for this app, all to run on iOS 17 as well as iOS 26:
// - No `@available(iOS 26.0, *)`. Before iOS 26 there is no scroll edge
//   interaction, the bar has the system bar material behind it, and the menu
//   panel is the regular material instead of glass.
// - No `Tabs.Root` SwiftUI view: the app's UIKit shell embeds
//   `TabsController` directly and hands it `TabsPage`s, each a view
//   controller made the first time its tab is shown (the tab bar
//   controller's view controllers, not `UITab`s, on every iOS). The bar, the
//   menu panel and the tip share one hosting view over the pages.
// - The bar and the menu panel stay where they are when the keyboard is up,
//   so the keyboard covers the bar rather than lifting it over the content.
// - Choosing a menu row selects its tab (`TabsMenu.pick`); letting go of a
//   held tab no longer does, it closes the menu (see `TabsControl.finish`
//   in TabsBar.swift).
// - The bar hands its view to `LedgerAgentPageCardChrome` (in
//   LedgerAgentDrawerShell.swift), the only place it can be reached from, so
//   the assistant's history drawer moves the bar with its page (IOS-80).
// - Dragging the lens along the bar changes the page under it as the finger
//   crosses each tab, not when it is let go (`TabsControl.scrub`), with the
//   tab's name in a capsule above the lens (`TabsTip`); a change of page
//   dissolves (`TabsDeck.select`).
// - The bar's row (the window's home indicator inset) is pinned by
//   `TabsBarPlacement`: the assistant's drawer moves the bar's whole view
//   into a card, and the safe area UIKit works out from the moved frame
//   would drop the bar onto the card's edge (IOS-80 follow-up).
//
// MIT License
//
// Copyright (c) 2026 Sunnie Kapar
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

#if os(iOS)
import SwiftUI


/// One page of a `TabsController`: its value, its icon in the bar, the rows
/// its held tab offers, and its controller, made the first time the tab is
/// shown.
struct TabsPage<Value: Hashable> {
    let value: Value
    var item: TabsBar.Item
    var menu: AnyView?
    let make: () -> UIViewController

    init(value: Value, item: TabsBar.Item, menu: AnyView? = nil, make: @escaping () -> UIViewController) {
        self.value = value
        self.item = item
        self.menu = menu
        self.make = make
        self.item.hasMenu = menu != nil
    }
}

/// The bar, the panel of a held tab and the name tip, in one hosting view
/// over the pages. The bar's row is pinned (`TabsBarPlacement`); the panel
/// and the tip lie over the whole view and take touches only while a menu
/// is open (see `TabsRootView`).
private struct TabsChrome: View {
    let items: [TabsBar.Item]
    let menus: [AnyView?]
    let style: TabsBar.Style
    let menu: TabsMenu
    let selection: Int
    let row: CGFloat
    let select: (Int) -> Void
    let barHeight: (CGFloat) -> Void

    /// Room above the bar's row for the raised lens, measured as part of the
    /// safe area the pages leave for the bar.
    private static let topPadding: CGFloat = 20
    /// How far the ground fades above the bar's reserved area, so the page's
    /// content dissolves into the bar instead of meeting a hard edge.
    private static let fadeHeight: CGFloat = 32

    var body: some View {
        ZStack(alignment: .bottom) {
            ground
            TabsBarPlacement(bottom: row) {
                TabsBar(items: items, style: style, menu: menu, selection: Binding { selection } set: { select($0) })
                    .id([CGFloat(items.count), style.spacing, style.pillSize.width, style.pillSize.height])
                    .padding(.top, Self.topPadding)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight($0) }
            }
        }
        .ignoresSafeArea([.container, .keyboard], edges: .bottom)
        .overlay { TabsMenuPanel(menu: menu, rows: menus, style: style) }
        .overlay { TabsTip(menu: menu, titles: items.map(\.title), style: style) }
    }

    /// The ground behind the bar and its home-indicator row: opaque under
    /// the bar's row, fading in over the 52pt above it, so content scrolling
    /// under the bar or a page change dissolving behind it never shows
    /// through the bar itself, and its top edge reads as a soft dissolve
    /// rather than a cut.
    @ViewBuilder private var ground: some View {
        let base = style.segment.height + Self.topPadding + row
        if let color = style.barColor {
            let height = base + Self.fadeHeight
            let solid = (Self.fadeHeight + Self.topPadding) / height
            LinearGradient(stops: [
                .init(color: Color(uiColor: color).opacity(0), location: 0),
                .init(color: Color(uiColor: color), location: solid),
            ], startPoint: .top, endPoint: .bottom)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .allowsHitTesting(false)
        } else if #unavailable(iOS 26.0) {
            Rectangle()
                .fill(.bar)
                .frame(maxWidth: .infinity)
                .frame(height: base)
                .allowsHitTesting(false)
        }
    }
}

/// The tabs as a UIKit container: a deck (`TabsDeck`) holds the pages, each
/// made the first time it is shown and kept after, and the bar
/// (with its menus and tip) lies over them in a hosting view of its own,
/// whose height the pages get as bottom safe area.
final class TabsController<Value: Hashable>: UIViewController {
    /// A tab chosen on the bar or by a menu row. The owner answers with
    /// `show(_:selected:style:)`; the bar's lens has already moved.
    var onSelect: ((Value) -> Void)?
    /// The finger that was on the bar lifted (after any `onSelect` it made).
    var onTouchEnd: (() -> Void)? {
        get { menu.touchEnded }
        set { menu.touchEnded = newValue }
    }
    /// A finger is on the bar, maybe dragging the lens across it.
    var touching: Bool { menu.touching }

    private let chrome = UIHostingController(rootView: AnyView(EmptyView()))
    private let tabs = TabsDeck()
    private let menu = TabsMenu()
    private var pages: [TabsPage<Value>] = []
    private var slots: [Value: TabsSlot] = [:]
    private var order: [Value] = []
    private var selected = 0
    private var style = TabsBar.Style()
    /// `UIScrollEdgeElementContainerInteraction` on iOS 26; nothing before.
    private var edge: (any UIInteraction)?
    private let edgeArea = UIView()
    private lazy var edgeTop = edgeArea.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
    /// The row the bar's bottom sits above; nil until it has been put.
    private var barRow: CGFloat?

    /// The selected page's controller, once it has been made.
    var selectedContent: UIViewController? {
        order.indices.contains(selected) ? slots[order[selected]]?.content : nil
    }

    override func loadView() {
        let view = TabsRootView()
        view.bar = chrome.view
        view.content = tabs.view
        view.passes = { [unowned self] in menu.shown == nil }
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        edgeArea.isUserInteractionEnabled = false
        if #available(iOS 26.0, *) {
            let edge = UIScrollEdgeElementContainerInteraction()
            edgeArea.addInteraction(edge)
            edge.edge = .bottom
            self.edge = edge
        }
        let shape = UIImageView(image: UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in })
        shape.frame = edgeArea.bounds
        shape.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        edgeArea.addSubview(shape)
        chrome.view.backgroundColor = .clear
        // The bar stays where it is when the keyboard is up.
        chrome.safeAreaRegions = .container
        // The icon bar is the assistant page's chrome as well: its history
        // drawer turns the page into a moving card, and the bar moves too.
        LedgerAgentPageCardChrome.shared.attach(tabBar: chrome.view)
        addChild(tabs)
        addChild(chrome)
        for view in [tabs.view!, chrome.view!] {
            view.frame = self.view.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        [tabs.view!, edgeArea, chrome.view!].forEach(view.addSubview)
        tabs.didMove(toParent: self)
        chrome.didMove(toParent: self)
        edgeArea.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            edgeTop,
            edgeArea.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            edgeArea.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            edgeArea.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    /// Shows `pages` with `value` selected. A page already made keeps its
    /// controller (and so its navigation stack); one that is gone is let go.
    func show(_ pages: [TabsPage<Value>], selected value: Value, style: TabsBar.Style) {
        loadViewIfNeeded()
        self.pages = pages
        self.style = style
        let values = pages.map(\.value)
        if order != values {
            order = values
            slots = slots.filter { values.contains($0.key) }
            tabs.slots = pages.map(slot(for:))
        }
        let index = values.firstIndex(of: value) ?? 0
        if menu.shown != nil, menu.shown != index { menu.show(nil) }
        let changed = index != selected || tabs.selectedIndex != index
        selected = index
        drawChrome()
        guard changed, tabs.slots.indices.contains(index) else { return }
        // A page shown for the first time is made now (unless `prebuild`
        // made it). It is laid out in this same frame, and cut to rather
        // than dissolved: a page fading in before it had drawn showed through.
        let first = slots[values[index]]?.shown != true
        tabs.select(index, fading: !first && view.window != nil && !UIAccessibility.isReduceMotionEnabled)
        tabs.view.layoutIfNeeded()
        followScrollView()
        schedulePrebuild(after: 1.5)
    }

    private var prebuilding: DispatchWorkItem?

    /// Makes the pages not shown yet, one at a time, while the app is idle:
    /// a page made the first time a finger drags the lens over it took
    /// 60–180 ms on a phone, under the finger. A page is made only in the run
    /// loop's default mode (not while something scrolls or tracks a touch)
    /// and not while a finger is on the bar.
    private func schedulePrebuild(after delay: TimeInterval) {
        prebuilding?.cancel()
        guard tabs.slots.contains(where: { $0.content == nil }) else { return }
        let work = DispatchWorkItem { [weak self] in
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated { self?.prebuildNext() }
            }
        }
        prebuilding = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func prebuildNext() {
        guard let index = tabs.slots.indices.first(where: { tabs.slots[$0].content == nil }) else { return }
        guard view.window != nil, !menu.touching, presentedViewController == nil,
              UIApplication.shared.applicationState == .active else { return schedulePrebuild(after: 1) }
        let start = CACurrentMediaTime()
        tabs.prepare(index)
        LedgerMotionProbe.shared.note(String(format: "tab-prebuild %d %.1fms", index, (CACurrentMediaTime() - start) * 1000))
        schedulePrebuild(after: 0.4)
    }

    private func slot(for page: TabsPage<Value>) -> TabsSlot {
        if let slot = slots[page.value] { return slot }
        let slot = TabsSlot(make: page.make)
        slot.didLayout = { [unowned self] in followScrollView() }
        slots[page.value] = slot
        return slot
    }

    private func drawChrome() {
        let row = view.window?.safeAreaInsets.bottom ?? view.safeAreaInsets.bottom
        barRow = row
        let values = pages.map(\.value)
        chrome.rootView = AnyView(TabsChrome(
            items: pages.map(\.item), menus: pages.map(\.menu), style: style.resolved, menu: menu,
            selection: selected, row: row,
            select: { [weak self] index in
                guard let self, values.indices.contains(index), index != selected else { return }
                onSelect?(values[index])
            },
            barHeight: { [weak self] height in self?.barHeight(height) }))
    }

    private func barHeight(_ height: CGFloat) {
        guard tabs.additionalSafeAreaInsets.bottom != height else { return }
        tabs.additionalSafeAreaInsets.bottom = height
        edgeTop.constant = -height
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Pins the bar's row: the window's home indicator inset, not this
        // view's safe area, which UIKit works out from the frame the
        // assistant's drawer moves into a card (see `TabsBarPlacement`).
        let row = view.window?.safeAreaInsets.bottom ?? view.safeAreaInsets.bottom
        if row != barRow, !pages.isEmpty { drawChrome() }
        followScrollView()
    }

    private func followScrollView() {
        guard #available(iOS 26.0, *), let edge = edge as? UIScrollEdgeElementContainerInteraction else { return }
        let scrollView = tabs.selectedViewController.flatMap(Self.scrollView(in:))
        if edge.scrollView !== scrollView { edge.scrollView = scrollView }
    }

    private static func scrollView(in controller: UIViewController) -> UIScrollView? {
        if let navigation = controller as? UINavigationController {
            return navigation.topViewController.flatMap(scrollView(in:))
        }
        return controller.contentScrollView(for: .bottom) ?? controller.children.lazy.compactMap(scrollView(in:)).first
    }
}

/// Touches on the chrome's own view (not the bar's control) go to the page
/// under it, unless a menu is open: then the panel and its tap-to-close
/// layer take them.
private final class TabsRootView: UIView {
    weak var bar: UIView?
    weak var content: UIView?
    var passes: () -> Bool = { true }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        guard view === bar, passes(), let content else { return view }
        return content.hitTest(convert(point, to: content), with: event)
    }
}

/// A tab's place in the hidden tab bar controller. Its page is made the
/// first time the tab is shown.
/// The pages, each in its slot; only the selected one shows. The others stay
/// in the window, hidden: a page put back into the window (as
/// `UITabBarController` does on every change) had its SwiftUI laid out again,
/// 15–140 ms on a phone, under a finger dragging the lens across the bar.
private final class TabsDeck: UIViewController {
    var slots: [TabsSlot] = [] {
        didSet {
            for slot in oldValue where !slots.contains(where: { $0 === slot }) {
                slot.willMove(toParent: nil)
                slot.view.removeFromSuperview()
                slot.removeFromParent()
            }
            selectedIndex = -1
        }
    }

    private(set) var selectedIndex = -1

    var selectedViewController: UIViewController? {
        slots.indices.contains(selectedIndex) ? slots[selectedIndex] : nil
    }

    /// Shows the slot at `index`, putting it in (and so making its page) the
    /// first time, and hides the others. `fading`, the page fades in over the
    /// one it replaces, which is hidden once it has: no snapshot is made, so
    /// a finger scrubbing across the bar, changing page every few frames,
    /// never waits on one (a snapshot of a page took 8–15 ms on a phone).
    func select(_ index: Int, fading: Bool = false) {
        guard slots.indices.contains(index) else { return }
        let previous = selectedViewController
        let slot = slots[index]
        put(slot)
        slot.fill()
        slot.shown = true
        let fades = fading && previous != nil && previous !== slot
        for other in slots where other.parent === self && other !== slot {
            other.view.layer.removeAllAnimations()
            other.view.alpha = 1
            other.view.isHidden = !(fades && other === previous)
        }
        selectedIndex = index
        slot.view.layer.removeAllAnimations()
        slot.view.isHidden = false
        guard fades, let previous else {
            slot.view.alpha = 1
            return
        }
        view.bringSubviewToFront(slot.view)
        slot.view.alpha = 0
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            slot.view.alpha = 1
        } completion: { [weak self, weak previous] _ in
            guard let self, selectedViewController === slot, let previous else { return }
            previous.view.isHidden = true
        }
    }

    /// Makes the page at `index` ahead of its first showing, hidden, and lays
    /// it out, so that showing it is only unhiding it.
    func prepare(_ index: Int) {
        guard slots.indices.contains(index), index != selectedIndex else { return }
        let slot = slots[index]
        guard slot.content == nil else { return }
        slot.view.isHidden = true
        put(slot)
        slot.fill()
        slot.view.layoutIfNeeded()
    }

    private func put(_ slot: TabsSlot) {
        guard slot.parent !== self else { return }
        addChild(slot)
        slot.view.frame = view.bounds
        slot.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(slot.view)
        slot.didMove(toParent: self)
    }
}

private final class TabsSlot: UIViewController {
    private let make: () -> UIViewController
    private(set) var content: UIViewController?
    /// The page has been the selected one at least once (and so has drawn).
    var shown = false
    var didLayout: (() -> Void)?

    init(make: @escaping () -> UIViewController) {
        self.make = make
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewWillAppear(_ animated: Bool) {
        fill()
        super.viewWillAppear(animated)
    }

    func fill() {
        guard content == nil else { return }
        let page = make()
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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        didLayout?()
    }
}

/// The bar's row: its bottom sits `bottom` above the view's bottom edge,
/// the window's home indicator inset, whatever safe area the view is given.
/// The assistant's history drawer turns the bar's whole view into a card,
/// off the window's bottom inset; UIKit works a view's safe area out from
/// where its frame lies, so left to it the bar was laid out again flush with
/// the card's bottom edge (IOS-80 follow-up).
struct TabsBarPlacement<Content: View>: View {
    let bottom: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea([.container, .keyboard], edges: .bottom)
    }
}


@MainActor @Observable
final class TabsMenu {
    private(set) var shown: Int?
    /// The tab whose name floats above the bar while a finger scrubs the
    /// lens along it, and for a moment after the drag lands.
    private(set) var tip: Int?
    @ObservationIgnored private var tipTimer: Task<Void, Never>?
    private(set) var held: Namespace.ID?
    private(set) var lean: [Int: CGSize] = [:]
    /// Each open panel's frame. Observed, because a panel is measured only
    /// once it opens, and the tap-to-close layer must then cut it out.
    var frames: [Int: CGRect] = [:]
    @ObservationIgnored var rows: [Namespace.ID: (tab: Int, frame: CGRect, action: () -> Void)] = [:]
    /// Selects a menu's tab when one of its rows is chosen; set by the bar.
    @ObservationIgnored var pick: ((Int) -> Void)?
    /// A finger is on the bar; `touchEnded` is called when it lifts.
    @ObservationIgnored var touching = false
    @ObservationIgnored var touchEnded: (() -> Void)?

    func show(_ tab: Int?) {
        guard shown != tab else { return }
        if let tab {
            // The raised lens and its panel say which tab this is.
            showTip(nil)
            if let held, rows[held]?.tab == tab { self.held = nil }
            lean[tab] = nil
        }
        withAnimation(.spring(duration: 0.3, bounce: tab == nil ? 0 : 0.3)) { shown = tab }
    }

    /// Shows `tab`'s name above the bar; with `hideAfter` it goes by itself
    /// once the finger is up, otherwise it stays until told to go (nil).
    func showTip(_ tab: Int?, hideAfter delay: Duration? = nil) {
        tipTimer?.cancel()
        tipTimer = nil
        if tip != tab { tip = tab }
        guard tab != nil, let delay else { return }
        tipTimer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.tip = nil
        }
    }

    func drag(to point: CGPoint?) {
        guard let shown else { return }
        var row: Namespace.ID?
        var out = CGSize.zero
        if let point {
            let rows = rows.filter { $0.value.tab == shown }
            let frame = frames[shown] ?? .zero
            let top = rows.values.lazy.map(\.frame.minY).min() ?? 0
            let y = point.y - frame.minY
            let inside = CGPoint(x: point.x - frame.minX, y: y < top && y > top - 44 ? top : y)
            row = rows.first { $0.value.frame.contains(inside) }?.key
            let edge = frame.insetBy(dx: 8, dy: 8)
            out = CGSize(width: min(point.x - edge.minX, 0) + max(point.x - edge.maxX, 0),
                         height: min(point.y - edge.minY, 0))
        }
        if held != row { held = row }
        func resisted(_ distance: CGFloat) -> CGFloat { (1 - 1 / (abs(distance) * 0.55 / 12 + 1)) * 12 * (distance < 0 ? -1 : 1) }
        let lean = CGSize(width: resisted(out.width), height: resisted(out.height))
        if lean != self.lean[shown] ?? .zero { withAnimation(.spring(duration: 0.25, bounce: 0.25)) { self.lean[shown] = lean } }
    }

    func drop(choosing: Bool = true) {
        if choosing, let held, let row = rows[held], row.tab == shown { return row.action() }
        drag(to: nil)
    }
}

private struct TabsMenuPanel: View {
    let menu: TabsMenu
    let rows: [AnyView?]
    let style: TabsBar.Style
    @Namespace private var space
    @Namespace private var stage

    var body: some View {
        GeometryReader { area in
            if let tab = menu.shown {
                let lens = regrabArea(tab, in: area.size).offsetBy(dx: area.frame(in: .global).minX, dy: area.frame(in: .global).minY)
                let holes = [lens, menu.frames[tab] ?? .zero]
                GeometryReader { screen in
                    let origin = screen.frame(in: .global).origin
                    Color.clear
                        .contentShape(Hole(holes: holes.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }), eoFill: true)
                        .onTapGesture { menu.show(nil) }
                }
                .ignoresSafeArea()
            }
            ForEach(rows.indices, id: \.self) { tab in
                if let rows = rows[tab] { panel(tab, rows, in: area.size, at: area.frame(in: .global).origin) }
            }
        }
        .allowsHitTesting(menu.shown != nil)
        .sensoryFeedback(.impact(weight: .medium), trigger: menu.shown) { _, new in new != nil }
        .sensoryFeedback(.selection, trigger: menu.held) { _, new in new != nil }
    }

    private func regrabArea(_ tab: Int, in area: CGSize) -> CGRect {
        let x = area.width / 2 + (CGFloat(tab) - CGFloat(rows.count - 1) / 2) * style.spacing
        let top = style.segment.height / 2 + style.raisedOffset + style.pillSize.height * style.raisedScale / 2
        return CGRect(x: x - style.spacing / 2, y: area.height - top, width: style.spacing, height: top)
    }

    private nonisolated struct Hole: Shape {
        var holes: [CGRect]
        func path(in rect: CGRect) -> Path {
            var path = Path(rect)
            holes.forEach { path.addRect($0) }
            return path
        }
    }

    /// A closed menu is not built at all, so its rows are not left in the
    /// accessibility tree (hiding them did not take them out of it). Opening
    /// and closing are the panel's insertion and removal: it grows from the
    /// tab and fades, as it did when it was always there at 0.2 scale and
    /// clear, and it is gone once the close has finished.
    @ViewBuilder
    private func panel(_ tab: Int, _ rows: AnyView, in area: CGSize, at origin: CGPoint) -> some View {
        if menu.shown == tab {
            openPanel(tab, rows, in: area, at: origin)
        }
    }

    private func openPanel(_ tab: Int, _ rows: AnyView, in area: CGSize, at origin: CGPoint) -> some View {
        let lean = menu.lean[tab] ?? .zero
        let stage = stage
        let x = area.width / 2 + (CGFloat(tab) - CGFloat(self.rows.count - 1) / 2) * style.spacing
        let width = style.pillSize.width * style.raisedScale
        let top = style.segment.height / 2 + style.raisedOffset + style.pillSize.height * style.raisedScale / 2
        return VStack(alignment: .leading, spacing: 0) { rows }
            .buttonStyle(TabsMenuRow(menu: menu, tab: tab, space: space))
            .padding(.vertical, 8)
            .frame(width: 250)
            .background(alignment: .topLeading) {
                if let row = menu.held.flatMap({ menu.rows[$0] }), row.tab == tab {
                    Capsule().fill(.primary.opacity(0.14))
                        .frame(width: row.frame.width - 20, height: row.frame.height - 4)
                        .offset(x: row.frame.minX + 10, y: row.frame.minY + 2)
                }
            }
            .animation(.snappy(duration: 0.2), value: menu.held)
            .coordinateSpace(.named(space))
            .modifier(TabsMenuGlass())
            .accessibilityAction(.escape) { menu.show(nil) }
            .scaleEffect(x: 1 + 0.0045 * lean.height + 0.0025 * abs(lean.width), y: 1 - 0.0025 * lean.height)
            .offset(lean)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(stage)).offsetBy(dx: origin.x, dy: origin.y) } action: { if menu.frames[tab] != $0 { menu.frames[tab] = $0 } }
            .padding(.leading, min(max(x < area.width / 2 ? x - width / 2 : x + width / 2 - 250, 16), area.width - 266))
            .padding(.bottom, top + 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .coordinateSpace(.named(stage))
            .allowsHitTesting(false)
            .transition(.scale(scale: 0.2, anchor: UnitPoint(x: x / area.width, y: 1 - top / area.height))
                .combined(with: .opacity))
    }
}

/// The name of the page the lens is over, in a small capsule above it while
/// a finger scrubs along the bar, and for a moment after the drag lands. It slides with the lens from tab to tab; nothing in it takes touches.
private struct TabsTip: View {
    let menu: TabsMenu
    let titles: [String]
    let style: TabsBar.Style

    var body: some View {
        GeometryReader { area in
            ZStack {
                if let tab = menu.tip, titles.indices.contains(tab) {
                    let x = area.size.width / 2 + (CGFloat(tab) - CGFloat(titles.count - 1) / 2) * style.spacing
                    Text(titles[tab])
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .modifier(TabsTipBackground())
                        .fixedSize()
                        .position(x: x, y: area.size.height - style.segment.height / 2 - style.pillSize.height / 2 - 22)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
            .frame(width: area.size.width, height: area.size.height)
            .animation(.spring(duration: 0.3, bounce: 0.15), value: menu.tip)
        }
        .allowsHitTesting(false)
    }
}

private struct TabsTipBackground: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(.regularMaterial, in: .capsule)
        }
    }
}

/// Glass on iOS 26; the regular material before it.
private struct TabsMenuGlass: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 28))
        } else {
            content.background(.regularMaterial, in: .rect(cornerRadius: 28))
        }
    }
}

private struct TabsMenuRow: PrimitiveButtonStyle {
    let menu: TabsMenu
    let tab: Int
    let space: Namespace.ID
    @Namespace private var id

    func makeBody(configuration: Configuration) -> some View {
        let run = {
            menu.pick?(tab)
            menu.show(nil)
            configuration.trigger()
        }
        Button(role: configuration.role, action: run) {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { menu.rows[id] = (tab, $0, run) }
        .onDisappear { menu.rows[id] = nil }
    }
}
#endif
