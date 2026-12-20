// Adapted from Tabs by Sunnie Kapar, https://github.com/sunniekapar/tabs
// (Sources/TabsBar.swift), used under the MIT License below. See
// App/LedgerMobile/THIRD_PARTY_NOTICES.md.
//
// Changes for this app, all to run on iOS 17 as well as iOS 26:
// - No `@available(iOS 26.0, *)`. Before iOS 26 there is no Liquid Glass
//   lens: the control's track, selected segment and dividers are cleared,
//   the pill and the cut-out are rounded with a corner radius instead of
//   `cornerConfiguration`, and the pill springs to the selected tab itself.
//   Before iOS 18 the frame link is a `CADisplayLink`, not a `UIUpdateLink`.
// - Segments carry `ledger-tab-<title>` accessibility identifiers, found
//   without the lens too; the VoiceOver action is named in Chinese.
// - A force cast is a conditional one.
// - Letting go of a held tab whose menu is open no longer selects that tab:
//   it closes the menu and puts the lens back on the selected tab. Choosing
//   one of its rows selects it (`choose`). The delayed selection after a
//   menu opened (`selecting`) is gone with it.
// - A finger dragging the lens changes the selection as it crosses each tab
//   (`scrub`), not on release, and the tab's name floats above the lens
//   (`TabsMenu.showTip`) while it drags; a tap shows no name.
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

struct TabsBar: UIViewRepresentable {
    struct Item: Equatable {
        var title: String
        var image: UIImage
        var selectedImage: UIImage
        var hasMenu = false

        func labelled(_ tint: UIColor, selected selectedTint: UIColor, in traits: UITraitCollection) -> Item {
            var item = self
            item.image = Self.stack(image, title, tint.resolvedColor(with: traits), weight: .medium)
            item.selectedImage = Self.stack(selectedImage, title, selectedTint.resolvedColor(with: traits), weight: .semibold)
            return item
        }

        private static func stack(_ icon: UIImage, _ title: String, _ color: UIColor, weight: UIFont.Weight) -> UIImage {
            let template = icon.isSymbolImage || icon.renderingMode == .alwaysTemplate
            let text = NSAttributedString(string: title, attributes: [
                .font: UIFont.systemFont(ofSize: 10, weight: weight),
                .foregroundColor: template ? UIColor.black : color,
            ])
            let textSize = text.size()
            let size = CGSize(width: ceil(max(icon.size.width, textSize.width)), height: 54)
            let image = UIGraphicsImageRenderer(size: size).image { _ in
                icon.draw(at: CGPoint(x: (size.width - icon.size.width) / 2, y: 20 - icon.size.height / 2))
                text.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: 35))
            }
            return image.withRenderingMode(template ? .alwaysTemplate : .alwaysOriginal)
        }
    }

    struct Style: Equatable, Sendable {
        var spacing: CGFloat = 82
        var pillSize = CGSize(width: 66, height: 40)
        var sizedPill = false
        var spacedTabs = false
        var labels = false
        var pillColor = UIColor.systemGray6
        /// An opaque ground behind the bar and its home-indicator row; nil
        /// leaves the page showing through (the system bar material before
        /// iOS 26). The top 20pt of the bar fades into the page.
        var barColor: UIColor?
        var tint = UIColor.secondaryLabel
        var selectedTint = UIColor.label
        var holdDelay = Duration.seconds(0.15)
        var menuDelay = Duration.seconds(0.5)
        var stretchReduction: CGFloat = 0
        var raisedScale: CGFloat = 1.15
        var raisedOffset: CGFloat = 34
        var menuDim: CGFloat = 0.2
        var restDrift: CGFloat = 10
        var menuLeave: CGFloat = 12

        var resolved: Style {
            guard labels else { return self }
            var style = self
            if !spacedTabs { style.spacing = 86 }
            if !sizedPill { style.pillSize = CGSize(width: style.spacing - 6, height: 54) }
            return style
        }

        var segment: CGSize { CGSize(width: pillSize.width + 4, height: pillSize.height + 4) }
    }

    var items: [Item]
    var style: Style
    let menu: TabsMenu
    @Binding var selection: Int

    private var size: CGSize { CGSize(width: style.spacing * CGFloat(items.count), height: style.segment.height) }

    func makeCoordinator() -> TabsControl { TabsControl(self) }

    func makeUIView(context: Context) -> UIView {
        let control = context.coordinator
        control.selectedSegmentIndex = selection
        let bar = TabsBarView(frame: CGRect(origin: .zero, size: size))
        bar.control = control
        let margin = (style.spacing - style.segment.width) / 2
        bar.bounds.origin.x = -margin
        control.frame = bar.bounds.insetBy(dx: margin, dy: 0)
        [control.pill, control, control.resting].forEach(bar.addSubview)
        return bar
    }

    func updateUIView(_ bar: UIView, context: Context) {
        let control = context.coordinator
        control.bar = self
        menu.pick = { [weak control] tab in control?.choose(tab) }
        control.raise(menu.shown)
        if !control.isTouched, control.selectedSegmentIndex != selection { control.selectedSegmentIndex = selection }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? { size }
}

final class TabsBarView: UIView {
    weak var control: TabsControl?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let control else { return super.point(inside: point, with: event) }
        return control.point(inside: convert(point, to: control), with: event)
    }
}

final class TabsControl: UISegmentedControl {
    var bar: TabsBar {
        didSet { if (bar.items, bar.style) != (oldValue.items, oldValue.style) { show() } }
    }
    private var style: TabsBar.Style { bar.style }
    private var menu: TabsMenu { bar.menu }

    let pill = UIView()
    private let outlines = UIView()
    private let hole = UIView()
    private let dim = UIView()
    private let lifted = UIView()
    let resting = UIView()

    init(_ bar: TabsBar) {
        self.bar = bar
        super.init(items: bar.items.map { _ in UIImage() })
        bar.items.indices.forEach { setWidth(style.segment.width, forSegmentAt: $0) }
        let gap = CGSize(width: max(style.spacing - style.segment.width, 1), height: 1)
        setDividerImage(UIGraphicsImageRenderer(size: gap).image { _ in }, forLeftSegmentState: .normal, rightSegmentState: .normal, barMetrics: .default)
        selectedSegmentTintColor = .clear
        if #unavailable(iOS 26.0) {
            // No lens before iOS 26: the track, the selected segment and
            // every divider go clear, and the bar draws the pill itself.
            let clear = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
            let states: [UIControl.State] = [.normal, .selected, .highlighted, [.selected, .highlighted]]
            for state in states {
                setBackgroundImage(clear, for: state, barMetrics: .default)
                for right in states {
                    setDividerImage(UIGraphicsImageRenderer(size: gap).image { _ in }, forLeftSegmentState: state,
                                    rightSegmentState: right, barMetrics: .default)
                }
            }
            backgroundColor = .clear
        }
        addAction(UIAction { [unowned self] _ in
            follow()
            self.bar.selection = selectedSegmentIndex
        }, for: .valueChanged)

        for view in [pill, outlines, dim, lifted, resting] {
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }
        if #available(iOS 26.0, *) { [pill, hole, lifted, resting].forEach { $0.cornerConfiguration = .capsule() } }
        lifted.clipsToBounds = true
        resting.clipsToBounds = true
        hole.layer.borderWidth = 1000
        dim.backgroundColor = .black
        dim.alpha = 0
        dim.frame = CGRect(x: -5000, y: -5000, width: 10000, height: 10000)
        [outlines, dim].forEach(addSubview)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            if self.style.labels { self.show() }
        }
        show()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var icons: (outline: [UIImageView], lifted: [UIImageView], resting: [UIImageView]) = ([], [], [])

    private func show() {
        pill.backgroundColor = style.pillColor
        let items = style.labels ? bar.items.map { $0.labelled(style.tint, selected: style.selectedTint, in: traitCollection) } : bar.items
        func row(_ row: UIView, _ image: (TabsBar.Item) -> UIImage, tint: UIColor) -> [UIImageView] {
            row.tintColor = tint
            row.subviews.forEach { $0.removeFromSuperview() }
            return items.enumerated().map { tab, item in
                let icon = UIImageView(image: image(item))
                icon.center = CGPoint(x: centerX(of: tab), y: style.segment.height / 2)
                row.addSubview(icon)
                return icon
            }
        }
        icons = (row(outlines, \.image, tint: style.tint), row(lifted, \.selectedImage, tint: style.selectedTint),
                 row(resting, \.selectedImage, tint: style.selectedTint))
        shown = nil
        setNeedsLayout()
    }

    private func centerX(of tab: Int) -> CGFloat { CGFloat(tab) * style.spacing + style.segment.width / 2 }

    private func tab(at x: CGFloat) -> Int {
        min(max(Int((x - centerX(of: 0)) / style.spacing + 0.5), 0), numberOfSegments - 1)
    }

    override var selectedSegmentIndex: Int { didSet { follow() } }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let superview else { return false }
        return superview.bounds.contains(superview.convert(point, from: self)) || regrabArea?.contains(point) == true
            || panelArea?.contains(point) == true
    }

    var panelArea: CGRect? {
        guard let tab = menu.shown, let frame = menu.frames[tab], window != nil else { return nil }
        return convert(frame, from: nil)
    }

    var regrabArea: CGRect? {
        guard let lens = raisedLens else { return nil }
        return CGRect(x: centerX(of: raisedTab) - style.spacing / 2, y: lens.minY, width: style.spacing, height: style.segment.height - lens.minY)
    }

    var raisedLens: CGRect? {
        guard raised != nil else { return nil }
        let size = CGSize(width: style.pillSize.width * style.raisedScale, height: style.pillSize.height * style.raisedScale)
        return CGRect(x: centerX(of: raisedTab) - size.width / 2, y: style.segment.height / 2 - style.raisedOffset - size.height / 2,
                      width: size.width, height: size.height)
    }

    private weak var lens: UIView?
    private weak var systemPill: UIView?
    private weak var backdrop: UIView?
    private var shown: (glass: CGRect, flat: CGFloat, lift: CGFloat)?
    private var stillFrames = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        for view in subviews where view is UIImageView { view.alpha = 0 }
        if lens == nil { lens = descendant(named: "_UILiquidLensView") }
        if let lens, let group = lens.superview {
            let views = group.subviews
            if views.firstIndex(of: outlines) ?? -1 < views.firstIndex(of: lens) ?? 0 {
                group.insertSubview(outlines, aboveSubview: lens)
                group.insertSubview(dim, aboveSubview: outlines)
            }
            if lifted.superview == nil { group.descendant(named: "UISegment")?.superview?.addSubview(lifted) }
        }
        let segments = lifted.superview ?? descendant(named: "UISegment")?.superview
        for segment in segments?.subviews ?? [] where NSStringFromClass(type(of: segment)).hasSuffix("UISegment") {
            let tab = tab(at: segment.frame.midX)
            segment.accessibilityLabel = bar.items[tab].title
            segment.accessibilityIdentifier = "ledger-tab-\(bar.items[tab].title)"
            let open = UIAccessibilityCustomAction(name: String(localized: "打开菜单")) { [unowned self] _ in
                selectedSegmentIndex = tab
                bar.selection = tab
                menu.show(tab)
                return true
            }
            segment.accessibilityCustomActions = bar.items[tab].hasMenu ? [open] : nil
        }
        update()
    }

    /// A `UIUpdateLink` on iOS 18 and later, a `CADisplayLink` before.
    private lazy var link: AnyObject = {
        let rate = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        // Mac Catalyst has no UIUpdateLink; it keeps the CADisplayLink.
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 18.0, *) {
            let link = UIUpdateLink(view: self)
            link.addAction(to: .afterCATransactionCommit) { [unowned self] _, _ in tick() }
            link.requiresContinuousUpdates = true
            link.preferredFrameRateRange = rate
            return link
        }
        #endif
        let link = CADisplayLink(target: TabsLinkTarget(self), selector: #selector(TabsLinkTarget.tick))
        link.preferredFrameRateRange = rate
        link.add(to: .main, forMode: .common)
        return link
    }()

    private func linkEnabled(_ enabled: Bool) {
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 18.0, *), let link = link as? UIUpdateLink {
            link.isEnabled = enabled
            return
        }
        #endif
        if let link = link as? CADisplayLink {
            link.isPaused = !enabled
        }
    }

    func tick() {
        if update() {
            stillFrames = 0
            CATransaction.flush()
        } else {
            stillFrames += 1
            if stillFrames > 10 { linkEnabled(false) }
        }
    }

    private func follow() {
        stillFrames = 0
        linkEnabled(true)
    }

    @discardableResult
    private func update() -> Bool {
        let lift = CGFloat((dim.layer.presentation() ?? dim.layer).opacity) / style.menuDim
        var glass = CGRect(x: centerX(of: max(selectedSegmentIndex, 0)) - style.pillSize.width / 2, y: 2,
                           width: style.pillSize.width, height: style.pillSize.height)
        var flat: CGFloat = 1
        var moved = false
        var lowering = false
        if let lens, let group = lens.superview {
            let layer = lens.layer.presentation() ?? lens.layer
            let (seen, ours) = (layer.affineTransform(), lens.transform)
            let stretch = CGAffineTransform(a: seen.a / ours.a, b: 0, c: 0, d: seen.d / ours.d,
                                            tx: (seen.tx - ours.tx) / ours.a, ty: (seen.ty - ours.ty) / ours.d)
            lowering = lens.layer.animationKeys()?.contains { $0.hasPrefix("lower") } ?? false
            var shape = seen
            if !lowering {
                shape = drawn(stretch: stretch, of: layer, lift: lift)
                let wanted = CGAffineTransform(a: shape.a / stretch.a, b: 0, c: 0, d: shape.d / stretch.d,
                                               tx: shape.tx - stretch.tx * shape.a / stretch.a,
                                               ty: shape.ty - stretch.ty * shape.d / stretch.d)
                if wanted != ours {
                    lens.transform = wanted
                    moved = true
                }
            }
            let size = CGSize(width: layer.bounds.width * shape.a, height: layer.bounds.height * shape.d)
            glass = group.convert(CGRect(x: layer.position.x + shape.tx - size.width / 2, y: layer.position.y + shape.ty - size.height / 2,
                                         width: size.width, height: size.height), to: self)
            if systemPill == nil { systemPill = lens.subviews.first?.subviews.first { $0.backgroundColor != nil } }
            if let systemPill { flat = CGFloat((systemPill.layer.presentation() ?? systemPill.layer).opacity) }
            if backdrop?.superview == nil { backdrop = lens.descendant(named: "BackdropView") }
            backdrop?.isHidden = true
        }
        if !moved, let shown, shown == (glass, flat, lift) { return false }
        // Without the lens nothing glides the pill, so it springs over itself.
        let glides = lens == nil && shown.map { $0.glass != glass } == true
        shown = (glass, flat, lift)

        let frame = glass
        let place = { [self] in
            for window in [pill, lifted, resting] {
                window.bounds = frame
                window.center = CGPoint(x: frame.midX, y: frame.midY)
            }
            hole.frame = frame.insetBy(dx: -hole.layer.borderWidth, dy: -hole.layer.borderWidth)
            if #unavailable(iOS 26.0) {
                for view in [pill, hole, lifted, resting] { view.layer.cornerRadius = min(view.bounds.width, view.bounds.height) / 2 }
            }
        }
        if glides {
            UIView.animate(springDuration: 0.35, bounce: 0.15, options: [.allowUserInteraction, .beginFromCurrentState], animations: place)
        } else {
            place()
        }
        let rise = lift > 0 ? max(style.segment.height / 2 - glass.midY, 0) : 0
        for tab in icons.outline.indices {
            let y = style.segment.height / 2 - (tab == raisedTab && !lowering ? rise : 0)
            [icons.outline[tab], icons.lifted[tab], icons.resting[tab]].forEach { $0.center.y = y }
        }
        pill.alpha = flat
        resting.isHidden = flat < 0.5
        let cut = flat >= 0.5 || lift > 0
        if (outlines.mask != nil) != cut { outlines.mask = cut ? hole : nil }
        return true
    }

    private func drawn(stretch: CGAffineTransform, of layer: CALayer, lift: CGFloat) -> CGAffineTransform {
        let kept = (1 - style.stretchReduction) * (1 - min(lift, 1))
        let over = min(lift * 2, 1)
        let raised = CGSize(width: style.pillSize.width * style.raisedScale / layer.bounds.width,
                            height: style.pillSize.height * style.raisedScale / layer.bounds.height)
        return CGAffineTransform(a: (1 + (stretch.a - 1) * kept) * (1 + (raised.width - 1) * lift), b: 0, c: 0,
                                 d: (1 + (stretch.d - 1) * kept) * (1 + (raised.height - 1) * lift),
                                 tx: stretch.tx * kept + (centerX(of: raisedTab) - layer.position.x) * over,
                                 ty: stretch.ty * kept - style.raisedOffset * lift)
    }

    private var raisedTab = 0
    private var raised: Int?

    func raise(_ tab: Int?) {
        guard tab != raised else { return }
        let opens = raised == nil
        raised = tab
        if let tab {
            raisedTab = tab
            if isTouched { offset = nil }
            if let lens, let keys = lens.layer.animationKeys()?.filter({ $0.hasPrefix("lower") }), !keys.isEmpty {
                lens.transform = (lens.layer.presentation() ?? lens.layer).affineTransform()
                keys.forEach(lens.layer.removeAnimation)
                for icon in icons.outline + icons.lifted + icons.resting { icon.layer.removeAnimation(forKey: "lower") }
            }
        } else {
            lower()
        }
        if opens != (tab == nil) {
            let gentle = tab != nil && isMoving
            UIView.animate(springDuration: gentle ? 0.4 : 0.3, bounce: tab == nil || gentle ? 0 : 0.3, options: .allowUserInteraction) {
                dim.alpha = tab == nil ? 0 : style.menuDim
            }
        }
        follow()
    }

    private var isMoving: Bool {
        guard let lens else { return false }
        let now = lens.layer.presentation() ?? lens.layer, seen = now.affineTransform(), ours = lens.transform
        return abs(now.position.x - lens.layer.position.x) > 0.5 || abs(seen.a / ours.a - 1) > 0.02 || abs(seen.d / ours.d - 1) > 0.02
    }

    private func lower() {
        guard let lens else { return }
        let lands = press?.isDown != true
        if let press, !press.isDown {
            super.touchesCancelled(press.touches, with: press.event)
            self.press = nil
        }
        let raised = lens.transform
        lens.transform = .identity
        let animations = [("translation.x", raised.tx, 0.4, 0.15), ("translation.y", raised.ty, 0.3, 0),
                          ("scale.x", raised.a, 0.3, 0), ("scale.y", raised.d, 0.3, 0)].map { path, from, duration, bounce in
            let animation = CASpringAnimation(perceptualDuration: duration, bounce: bounce)
            animation.keyPath = "transform." + path
            animation.fromValue = from
            animation.duration = animation.settlingDuration
            return animation
        }
        let landed = animations.map(\.duration).max() ?? 0
        for animation in animations {
            if lands { animation.duration = landed }
            lens.layer.add(animation, forKey: "lower " + (animation.keyPath?.dropFirst("transform.".count) ?? ""))
        }
        let rest = style.segment.height / 2
        for icon in [icons.outline, icons.lifted, icons.resting].compactMap({ $0.indices.contains(raisedTab) ? $0[raisedTab] : nil }) {
            guard let fall = animations[1].copy() as? CASpringAnimation else { continue }
            fall.keyPath = "position.y"
            fall.isAdditive = true
            fall.fromValue = icon.center.y - rest
            fall.toValue = 0
            icon.center.y = rest
            icon.layer.add(fall, forKey: "lower")
        }
    }

    private var press: (touches: Set<UITouch>, event: UIEvent?, isDown: Bool)?
    var isTouched: Bool { press?.isDown == true }
    private var holdTimer: Task<Void, Error>?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first?.location(in: self) else { return }
        if inMenu == nil, press?.isDown != true,
           let closes = panelArea?.contains(point) == true ? false : regrabArea?.contains(point) == true ? true : nil {
            inMenu = (touches, event, closes)
            menu.drag(to: point.y < raisedLens?.minY ?? 0 ? touches.first?.location(in: nil) : nil)
            return
        }
        guard press == nil else { return }
        LedgerMotionProbe.shared.begin("tab-touch")
        menu.touching = true
        press = (touches, event, true)
        (offset, downX) = (0, point.x)
        (moved, scrubbed) = (false, bar.selection)
        dragging = tab(at: point.x) == selectedSegmentIndex
        tell(touches) { super.touchesBegan(touches, with: event) }
        follow()
        rest(at: point)
        holdTimer = Task {
            try await Task.sleep(for: style.holdDelay)
            guard !dragging, let x = touches.first?.location(in: self).x, tab(at: x) != selectedSegmentIndex else { return }
            grab(tab(at: x))
        }
    }

    private var dragging = false
    private var downX: CGFloat = 0
    /// The finger has left its resting spot: from then on the tab under the
    /// lens is the selected one (`scrub`); before it, holding a tab is not
    /// choosing it.
    private var moved = false
    /// The tab the page was last changed to by a drag.
    private var scrubbed = 0

    private var inMenu: (touches: Set<UITouch>, event: UIEvent?, closes: Bool)?

    private func regrab(_ touches: Set<UITouch>, _ event: UIEvent?) {
        if let press { super.touchesCancelled(press.touches, with: press.event) }
        selectedSegmentIndex = raisedTab
        press = (touches, event, true)
        (told, offset, dragging) = (centerX(of: raisedTab), nil, true)
        (moved, scrubbed) = (true, raisedTab)
        tell(touches) { super.touchesBegan(touches, with: event) }
        leaveMenu()
    }

    private func leaveMenu() {
        moved = true
        menu.show(nil)
        offset = told - (lens?.center.x ?? told)
    }

    private func grab(_ tab: Int, underFinger: Bool = false) {
        guard let press else { return }
        dragging = true
        super.touchesCancelled(press.touches, with: press.event)
        selectedSegmentIndex = tab
        tell(press.touches) { super.touchesBegan(press.touches, with: press.event) }
        if underFinger { offset = told - centerX(of: tab) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        let point = touch.location(in: self)
        if let inMenu {
            let top = raisedLens?.minY ?? 0
            guard let tab = menu.shown, point.y >= top, abs(point.x - centerX(of: tab)) > style.spacing / 2 + style.menuLeave else {
                return menu.drag(to: point.y < top ? touch.location(in: nil) : nil)
            }
            self.inMenu = nil
            regrab(inMenu.touches, inMenu.event)
        }
        if !dragging, isTouched, abs(point.x - downX) > style.restDrift {
            holdTimer?.cancel()
            grab(tab(at: point.x), underFinger: true)
        }
        if let tab = menu.shown, point.y >= 0, abs(point.x - centerX(of: tab)) > style.spacing / 2 + style.menuLeave { leaveMenu() }
        tell(touches) { super.touchesMoved(touches, with: event) }
        follow()
        if !moved, abs(point.x - downX) > style.restDrift { moved = true }
        if moved, dragging, menu.shown == nil { scrub() }
        if menu.shown != nil {
            menu.drag(to: point.y < 0 ? touch.location(in: nil) : nil)
        } else if tab(at: restX) != tab(at: point.x) || abs(point.x - restX) > style.restDrift {
            rest(at: point)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, event, cancelled: false) }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, event, cancelled: true) }

    private func finish(_ touches: Set<UITouch>, _ event: UIEvent?, cancelled: Bool) {
        LedgerMotionProbe.shared.end("tab-touch")
        defer {
            if menu.touching {
                menu.touching = false
                menu.touchEnded?()
            }
        }
        if let inMenu {
            self.inMenu = nil
            if cancelled { return menu.drag(to: nil) }
            menu.drop()
            if inMenu.closes { menu.show(nil) }
            return
        }
        guard isTouched else { return }
        press?.isDown = false
        holdTimer?.cancel()
        menuTimer?.cancel()
        follow()
        if let tab = menu.shown {
            // Only a row chosen from the menu (`choose`, through
            // `TabsMenu.pick`) or a tap on a tab changes tab. Letting go
            // anywhere else closes the menu, with its dim, and the lens goes
            // back to the selected tab.
            let picks = !cancelled && menu.held.flatMap { menu.rows[$0] }?.tab == tab
            menu.drop(choosing: !cancelled)
            if !picks {
                menu.show(nil)
                selectedSegmentIndex = bar.selection
            }
            return
        }
        press = nil
        if cancelled {
            super.touchesCancelled(touches, with: event)
            selectedSegmentIndex = bar.selection
            menu.showTip(nil)
        } else {
            tell(touches) { super.touchesEnded(touches, with: event) }
            // Only a drag shows the name (`scrub`); it lingers on the page it
            // landed on for a moment. A tap changes page without it.
            bar.selection = selectedSegmentIndex
            if menu.tip != nil { menu.showTip(selectedSegmentIndex, hideAfter: .milliseconds(700)) }
        }
    }

    /// The finger is dragging the lens: the page under it follows, tab by tab,
    /// with the tab's name above the lens.
    private func scrub() {
        let tab = tab(at: told)
        guard tab != scrubbed else { return }
        scrubbed = tab
        bar.selection = tab
        menu.showTip(tab)
    }

    /// A row of this tab's menu was chosen: the tab becomes the selected one.
    func choose(_ tab: Int) {
        guard bar.items.indices.contains(tab) else { return }
        selectedSegmentIndex = tab
        bar.selection = tab
    }

    private var told: CGFloat = 0
    private var offset: CGFloat? = 0
    private var telling: (now: CGPoint, before: CGPoint, x: CGFloat)?

    private func tell(_ touches: Set<UITouch>, _ call: () -> Void) {
        guard let touch = touches.first, let window else { return call() }
        let now = touch.location(in: window)
        let x = offset.map { super.convert(now, from: window).x + $0 } ?? told
        telling = (now, touch.previousLocation(in: window), x)
        call()
        telling = nil
        told = x
    }

    override func convert(_ point: CGPoint, from view: UIView?) -> CGPoint {
        var converted = super.convert(point, from: view)
        if let telling, view === window {
            if point == telling.now { converted.x = telling.x } else if point == telling.before { converted.x = told }
        }
        return converted
    }

    private var restX: CGFloat = 0
    private var menuTimer: Task<Void, Error>?

    private func rest(at point: CGPoint) {
        restX = point.x
        menuTimer?.cancel()
        let tab = tab(at: point.x)
        guard bar.items[tab].hasMenu else { return }
        menuTimer = Task {
            try await Task.sleep(for: style.menuDelay)
            menu.show(tab)
        }
    }
}

/// The display link's target before iOS 18; holds the control weakly, since
/// a display link keeps its target.
@MainActor
private final class TabsLinkTarget: NSObject {
    weak var control: TabsControl?

    init(_ control: TabsControl) {
        self.control = control
    }

    @objc func tick() {
        control?.tick()
    }
}

private extension UIView {
    func descendant(named name: String) -> UIView? {
        if NSStringFromClass(type(of: self)).hasSuffix(name) { return self }
        return subviews.lazy.compactMap { $0.descendant(named: name) }.first
    }
}
#endif
