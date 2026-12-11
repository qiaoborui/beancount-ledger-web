// Adapted from Tabs by Sunnie Kapar, https://github.com/sunniekapar/tabs
// (Sources/Tabs.swift), used under the MIT License below. See
// App/LedgerMobile/THIRD_PARTY_NOTICES.md.
//
// Changes for this app, all to run on iOS 17 as well as iOS 26:
// - No `@available(iOS 26.0, *)`. Before iOS 18 the tabs are the tab bar
//   controller's view controllers instead of `UITab`s, each given its content
//   the first time it is shown; before iOS 26 there is no scroll edge
//   interaction, the bar has the system bar material behind it, and the menu
//   panel is the regular material instead of glass.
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
//   dissolves (`crossfade`).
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

public enum Tabs {}

extension Tabs {
    public struct Root<Value: Hashable>: View {
        private let controlled: Binding<Value>?
        @State private var uncontrolled: Value?
        private let tabs: [Tab<Value>]
        private let items: [TabsBar.Item]
        private let menus: [AnyView?]
        @Environment(\.tabsStyle) private var style

        @State private var menu = TabsMenu()

        public init(selection: Binding<Value>, @Builder<Value> content: () -> [Tab<Value>]) {
            self.init(controlled: selection, tabs: content())
        }

        public init(@Builder<Value> content: () -> [Tab<Value>]) {
            self.init(controlled: nil, tabs: content())
        }

        private init(controlled: Binding<Value>?, tabs: [Tab<Value>]) {
            self.controlled = controlled
            assert(!tabs.isEmpty, "A Tabs.Root needs at least one Tabs.Tab.")
            assert(Set(tabs.map(\.value)).count == tabs.count, "Each Tabs.Tab in a Tabs.Root needs its own value.")
            self.tabs = tabs
            items = tabs.map(\.item)
            menus = tabs.map(\.menu)
        }

        public var body: some View {
            let style = style.resolved
            let selection = controlled ?? Binding { uncontrolled ?? tabs[0].value } set: { uncontrolled = $0 }
            let selected = tabs.firstIndex { $0.value == selection.wrappedValue }
            TabsContainer(tabs: tabs, selection: selected ?? 0) {
                TabsBar(items: items, style: style, menu: menu,
                        selection: Binding { selected ?? 0 } set: {
                            let value = tabs[$0].value
                            guard value != selection.wrappedValue else { return }
                            selection.wrappedValue = value
                        })
                    .id([CGFloat(tabs.count), style.spacing, style.pillSize.width, style.pillSize.height])
                    .padding(.top, 20)
                    .modifier(TabsBarGround())
            }
            .ignoresSafeArea()
            .overlay { TabsMenuPanel(menu: menu, rows: menus, style: style).ignoresSafeArea(.keyboard) }
            .overlay { TabsTip(menu: menu, titles: items.map(\.title), style: style).ignoresSafeArea(.keyboard) }
            .onChange(of: selection.wrappedValue) {
                if menu.shown != selected { menu.show(nil) }
            }
        }
    }
}

/// Before iOS 26 there is no soft scroll edge over the bar, so the bar gets
/// the system bar material behind it instead.
private struct TabsBarGround: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.background { Rectangle().fill(.bar).ignoresSafeArea() }
        }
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

private struct TabsContainer<Value: Hashable, Bar: View>: UIViewControllerRepresentable {
    let tabs: [Tabs.Tab<Value>]
    let selection: Int
    @ViewBuilder let bar: Bar

    func makeUIViewController(context: Context) -> TabsController<Value> {
        TabsController()
    }

    func updateUIViewController(_ controller: TabsController<Value>, context: Context) {
        controller.show(tabs, selected: selection, bar: bar)
    }
}

private final class TabsController<Value: Hashable>: UIViewController {
    private let bar = UIHostingController(rootView: AnyView(EmptyView()))
    private let tabs = UITabBarController()
    private var content: [Value: AnyView] = [:]
    private var hosts: [Value: TabsPanelHost] = [:]
    /// `UIScrollEdgeElementContainerInteraction` on iOS 26; nothing before.
    private var edge: (any UIInteraction)?
    /// Before iOS 18, every tab's host exists from the start, so a tab's
    /// content is only handed to it once the tab has been shown.
    private var built: Set<Value> = []
    private var order: [Value] = []
    private let edgeArea = UIView()
    private lazy var edgeTop = edgeArea.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
    /// The bar's content without the row it sits above; see `placeBar`.
    private var barContent = AnyView(EmptyView())
    /// The row the bar's bottom sits above; nil until it has been put.
    private var barRow: CGFloat?

    override func loadView() {
        let view = TabsRootView()
        view.bar = bar.view
        view.content = tabs.view
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if #available(iOS 18.0, *) {
            tabs.mode = .tabBar
            tabs.isTabBarHidden = true
        } else {
            tabs.tabBar.isHidden = true
        }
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
        bar.view.backgroundColor = .clear
        // The icon bar is the assistant page's chrome as well: its history
        // drawer turns the page into a moving card, and the bar moves too.
        LedgerAgentPageCardChrome.shared.attach(tabBar: bar.view)
        addChild(tabs)
        addChild(bar)
        for view in [tabs.view!, bar.view!] {
            view.frame = self.view.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        [tabs.view!, edgeArea, bar.view!].forEach(view.addSubview)
        tabs.didMove(toParent: self)
        bar.didMove(toParent: self)
        edgeArea.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            edgeTop,
            edgeArea.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            edgeArea.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            edgeArea.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func barHeight(_ height: CGFloat) {
        tabs.additionalSafeAreaInsets.bottom = height
        edgeTop.constant = -height
    }

    func show(_ tabs: [Tabs.Tab<Value>], selected: Int, bar: some View) {
        barContent = AnyView(bar
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] in self?.barHeight($0) })
        barRow = nil
        placeBar()
        content = Dictionary(tabs.map { ($0.value, $0.content) }) { $1 }
        guard #available(iOS 18.0, *) else { return showBefore18(tabs, selected: selected) }
        for (value, host) in hosts { host.show(content[value] ?? AnyView(EmptyView())) }
        if self.tabs.tabs.map({ $0.userInfo as? Value }) != tabs.map(\.value) {
            hosts = hosts.filter { content[$0.key] != nil }
            self.tabs.tabs = tabs.enumerated().map { index, tab in
                let item = UITab(title: tab.item.title, image: nil, identifier: "\(index)") { [unowned self] _ in
                    host(for: tab.value)
                }
                item.userInfo = tab.value
                return item
            }
        }
        guard self.tabs.tabs.indices.contains(selected) else { return }
        let tab = self.tabs.tabs[selected]
        if self.tabs.selectedTab !== tab { crossfade { self.tabs.selectedTab = tab } }
    }

    /// A page change dissolves: a snapshot of the page just left lies over
    /// the new one and fades out. Each change makes its own snapshot, so a
    /// finger scrubbing across the bar, changing page every few frames, never
    /// waits on an earlier fade. Nothing fades on the first frame or with
    /// Reduce Motion on.
    private func crossfade(_ change: () -> Void) {
        guard view.window != nil, !UIAccessibility.isReduceMotionEnabled,
              let snapshot = tabs.view.snapshotView(afterScreenUpdates: false) else { return change() }
        snapshot.frame = tabs.view.frame
        snapshot.isUserInteractionEnabled = false
        view.insertSubview(snapshot, aboveSubview: tabs.view)
        change()
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            snapshot.alpha = 0
        } completion: { _ in
            snapshot.removeFromSuperview()
        }
    }

    /// Pins the bar's row: the window's home indicator inset, not this view's
    /// safe area, which UIKit works out from the frame the assistant's drawer
    /// moves into a card (see `TabsBarPlacement`).
    private func placeBar() {
        let row = view.window?.safeAreaInsets.bottom ?? view.safeAreaInsets.bottom
        guard row != barRow else { return }
        barRow = row
        bar.rootView = AnyView(TabsBarPlacement(bottom: row) { barContent })
    }

    /// `UITab` is iOS 18: before it the tabs are view controllers, all made
    /// at once, each given its content the first time it is shown.
    private func showBefore18(_ tabs: [Tabs.Tab<Value>], selected: Int) {
        let values = tabs.map(\.value)
        if values.indices.contains(selected) { built.insert(values[selected]) }
        for (value, host) in hosts where built.contains(value) { host.show(content[value] ?? AnyView(EmptyView())) }
        if order != values {
            order = values
            hosts = hosts.filter { content[$0.key] != nil }
            self.tabs.viewControllers = values.map(host(for:))
        }
        guard values.indices.contains(selected) else { return }
        if self.tabs.selectedIndex != selected { crossfade { self.tabs.selectedIndex = selected } }
    }

    private func host(for value: Value) -> TabsPanelHost {
        if let host = hosts[value] { return host }
        var shown = content[value]
        if #unavailable(iOS 18.0) {
            if !built.contains(value) { shown = nil }
        }
        let host = TabsPanelHost(rootView: shown ?? AnyView(EmptyView()))
        host.didLayout = { [unowned self] in followScrollView() }
        hosts[value] = host
        return host
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeBar()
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

private final class TabsRootView: UIView {
    weak var bar: UIView?
    weak var content: UIView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        guard view === bar, let content else { return view }
        return content.hitTest(convert(point, to: content), with: event)
    }
}

private final class TabsPanelHost: UIHostingController<AnyView> {
    var didLayout: (() -> Void)?
    private var waiting: AnyView?

    func show(_ content: AnyView) {
        if viewIfLoaded?.window != nil { rootView = content } else { waiting = content }
    }

    override func viewWillAppear(_ animated: Bool) {
        if let waiting { rootView = waiting; self.waiting = nil }
        super.viewWillAppear(animated)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        didLayout?()
    }
}

extension EnvironmentValues {
    @Entry var tabsStyle = TabsBar.Style()
}

public extension View {
    func tabSpacing(_ spacing: CGFloat) -> some View { tabsStyle { $0.spacing = spacing; $0.spacedTabs = true } }

    func indicatorSize(width: CGFloat, height: CGFloat) -> some View { tabsStyle { $0.pillSize = CGSize(width: width, height: height); $0.sizedPill = true } }

    func indicatorColor(_ color: Color) -> some View { tabsStyle { $0.pillColor = UIColor(color) } }

    func iconTint(_ tint: Color, selected: Color) -> some View {
        tabsStyle { $0.tint = UIColor(tint); $0.selectedTint = UIColor(selected) }
    }

    func tabLabels(_ visibility: Visibility) -> some View { tabsStyle { $0.labels = visibility == .visible } }

    func holdDelay(_ delay: Duration) -> some View { tabsStyle { $0.holdDelay = delay } }

    func menuDelay(_ delay: Duration) -> some View { tabsStyle { $0.menuDelay = delay } }

    func stretchReduction(_ amount: CGFloat) -> some View { tabsStyle { $0.stretchReduction = amount } }

    private func tabsStyle(_ change: @escaping (inout TabsBar.Style) -> Void) -> some View {
        transformEnvironment(\.tabsStyle, transform: change)
    }
}

extension Tabs {
    public struct Tab<Value: Hashable> {
        let value: Value
        var item: TabsBar.Item
        let content: AnyView
        var menu: AnyView?

        public init(_ title: LocalizedStringResource, systemImage: String, selectedSystemImage: String? = nil,
                    value: Value, @ViewBuilder content: () -> some View) {
            let size = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
            let image = UIImage(systemName: systemImage, withConfiguration: size) ?? UIImage()
            let selected = UIImage(systemName: selectedSystemImage ?? systemImage + ".fill", withConfiguration: size) ?? image
            self.init(title, uiImage: image, selectedUIImage: selected, value: value, content: content)
        }

        public init(_ title: LocalizedStringResource, image: ImageResource, selectedImage: ImageResource? = nil,
                    value: Value, @ViewBuilder content: () -> some View) {
            self.init(title, uiImage: UIImage(resource: image), selectedUIImage: selectedImage.map { UIImage(resource: $0) },
                      value: value, content: content)
        }

        public init(_ title: LocalizedStringResource, image: String, selectedImage: String? = nil,
                    value: Value, @ViewBuilder content: () -> some View) {
            let normal = UIImage(named: image) ?? UIImage()
            self.init(title, uiImage: normal, selectedUIImage: selectedImage.flatMap { UIImage(named: $0) },
                      value: value, content: content)
        }

        public init(_ title: LocalizedStringResource, uiImage: UIImage, selectedUIImage: UIImage? = nil,
                    value: Value, @ViewBuilder content: () -> some View) {
            self.value = value
            item = TabsBar.Item(title: String(localized: title), image: uiImage, selectedImage: selectedUIImage ?? uiImage)
            self.content = AnyView(content())
        }

        public func contextMenu(@ViewBuilder menuItems: () -> some View) -> Tab {
            var copy = self
            copy.menu = AnyView(menuItems())
            copy.item.hasMenu = true
            return copy
        }
    }

    @resultBuilder
    public enum Builder<Value: Hashable> {
        public static func buildExpression(_ tab: Tab<Value>) -> [Tab<Value>] { [tab] }
        public static func buildBlock(_ tabs: [Tab<Value>]...) -> [Tab<Value>] { tabs.flatMap { $0 } }
        public static func buildOptional(_ tabs: [Tab<Value>]?) -> [Tab<Value>] { tabs ?? [] }
        public static func buildEither(first tabs: [Tab<Value>]) -> [Tab<Value>] { tabs }
        public static func buildEither(second tabs: [Tab<Value>]) -> [Tab<Value>] { tabs }
        public static func buildArray(_ tabs: [[Tab<Value>]]) -> [Tab<Value>] { tabs.flatMap { $0 } }
    }
}

@MainActor @Observable
final class TabsMenu {
    private(set) var shown: Int?
    /// The tab whose name floats above the bar while a finger scrubs the
    /// lens along it, and for a moment after a tap or a drag lands.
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
/// a finger scrubs along the bar, and for a moment after a tap or a drag
/// lands. It slides with the lens from tab to tab; nothing in it takes touches.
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
