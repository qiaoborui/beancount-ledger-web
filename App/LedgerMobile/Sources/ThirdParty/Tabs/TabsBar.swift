// Adapted from Tabs by Sunnie Kapar, https://github.com/sunniekapar/tabs
// (Sources/TabsBar.swift, and the menu types of Sources/Tabs.swift), used
// under the MIT License below. See App/LedgerMobile/THIRD_PARTY_NOTICES.md.
//
// Changes for this app: only the bar and its long-press menu are taken, not
// `Tabs.Root`; the app's own tab shell (`LedgerIconTabShell`) keeps the pages.
// The types are internal rather than public, `TabsMenu` is available before
// iOS 26 so the shell can own one, segments carry `ledger-tab-<title>`
// accessibility identifiers, the VoiceOver action is named in Chinese, and a
// force cast is replaced by a conditional one.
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

@available(iOS 26.0, *)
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
        control.raise(menu.shown)
        if !control.isTouched, !control.isSelecting, control.selectedSegmentIndex != selection { control.selectedSegmentIndex = selection }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? { size }
}

@available(iOS 26.0, *)
final class TabsBarView: UIView {
    weak var control: TabsControl?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let control else { return super.point(inside: point, with: event) }
        return control.point(inside: convert(point, to: control), with: event)
    }
}

@available(iOS 26.0, *)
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
        addAction(UIAction { [unowned self] _ in
            follow()
            self.bar.selection = selectedSegmentIndex
        }, for: .valueChanged)

        for view in [pill, outlines, dim, lifted, resting] {
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }
        [pill, hole, lifted, resting].forEach { $0.cornerConfiguration = .capsule() }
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
        for segment in lifted.superview?.subviews ?? [] where segment !== lifted {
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

    private lazy var link: UIUpdateLink = {
        let link = UIUpdateLink(view: self)
        link.addAction(to: .afterCATransactionCommit) { [unowned self] link, _ in
            if update() {
                stillFrames = 0
                CATransaction.flush()
            } else {
                stillFrames += 1
                if stillFrames > 10 { link.isEnabled = false }
            }
        }
        link.requiresContinuousUpdates = true
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        return link
    }()

    private func follow() {
        stillFrames = 0
        link.isEnabled = true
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
        shown = (glass, flat, lift)

        for window in [pill, lifted, resting] {
            window.bounds = glass
            window.center = CGPoint(x: glass.midX, y: glass.midY)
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
        hole.frame = glass.insetBy(dx: -hole.layer.borderWidth, dy: -hole.layer.borderWidth)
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
    private var openedAt: CFTimeInterval = 0
    private var selecting: Task<Void, Error>?
    var isSelecting: Bool { selecting != nil }

    func raise(_ tab: Int?) {
        guard tab != raised else { return }
        let opens = raised == nil
        raised = tab
        if let tab {
            raisedTab = tab
            if opens { openedAt = CACurrentMediaTime() }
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
        press = (touches, event, true)
        (offset, downX) = (0, point.x)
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

    private var inMenu: (touches: Set<UITouch>, event: UIEvent?, closes: Bool)?

    private func regrab(_ touches: Set<UITouch>, _ event: UIEvent?) {
        selecting?.cancel()
        selecting = nil
        if let press { super.touchesCancelled(press.touches, with: press.event) }
        selectedSegmentIndex = raisedTab
        press = (touches, event, true)
        (told, offset, dragging) = (centerX(of: raisedTab), nil, true)
        tell(touches) { super.touchesBegan(touches, with: event) }
        leaveMenu()
    }

    private func leaveMenu() {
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
        if menu.shown != nil {
            menu.drag(to: point.y < 0 ? touch.location(in: nil) : nil)
        } else if tab(at: restX) != tab(at: point.x) || abs(point.x - restX) > style.restDrift {
            rest(at: point)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, event, cancelled: false) }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, event, cancelled: true) }

    private func finish(_ touches: Set<UITouch>, _ event: UIEvent?, cancelled: Bool) {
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
            selectedSegmentIndex = tab
            let picks = !cancelled && menu.held.flatMap { menu.rows[$0] }?.tab == tab
            let opening = openedAt + 0.35 - CACurrentMediaTime()
            if picks || opening <= 0 {
                bar.selection = tab
            } else {
                selecting = Task {
                    defer { selecting = nil }
                    try await Task.sleep(for: .seconds(opening))
                    bar.selection = tab
                }
            }
            menu.drop(choosing: !cancelled)
            return
        }
        press = nil
        if cancelled {
            super.touchesCancelled(touches, with: event)
            selectedSegmentIndex = bar.selection
        } else {
            tell(touches) { super.touchesEnded(touches, with: event) }
            bar.selection = selectedSegmentIndex
        }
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

private extension UIView {
    func descendant(named name: String) -> UIView? {
        if NSStringFromClass(type(of: self)).hasSuffix(name) { return self }
        return subviews.lazy.compactMap { $0.descendant(named: name) }.first
    }
}

@MainActor @Observable
final class TabsMenu {
    private(set) var shown: Int?
    private(set) var held: Namespace.ID?
    private(set) var lean: [Int: CGSize] = [:]
    @ObservationIgnored var frames: [Int: CGRect] = [:]
    @ObservationIgnored var rows: [Namespace.ID: (tab: Int, frame: CGRect, action: () -> Void)] = [:]

    func show(_ tab: Int?) {
        guard shown != tab else { return }
        if let tab {
            if let held, rows[held]?.tab == tab { self.held = nil }
            lean[tab] = nil
        }
        withAnimation(.spring(duration: 0.3, bounce: tab == nil ? 0 : 0.3)) { shown = tab }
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

@available(iOS 26.0, *)
struct TabsMenuPanel: View {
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

    private func panel(_ tab: Int, _ rows: AnyView, in area: CGSize, at origin: CGPoint) -> some View {
        let open = menu.shown == tab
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
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
            .accessibilityAction(.escape) { menu.show(nil) }
            .scaleEffect(x: 1 + 0.0045 * lean.height + 0.0025 * abs(lean.width), y: 1 - 0.0025 * lean.height)
            .offset(lean)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(stage)).offsetBy(dx: origin.x, dy: origin.y) } action: { menu.frames[tab] = $0 }
            .padding(.leading, min(max(x < area.width / 2 ? x - width / 2 : x + width / 2 - 250, 16), area.width - 266))
            .padding(.bottom, top + 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .coordinateSpace(.named(stage))
            .scaleEffect(open ? 1 : 0.2, anchor: UnitPoint(x: x / area.width, y: 1 - top / area.height))
            .opacity(open ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(!open)
    }
}

@available(iOS 26.0, *)
private struct TabsMenuRow: PrimitiveButtonStyle {
    let menu: TabsMenu
    let tab: Int
    let space: Namespace.ID
    @Namespace private var id

    func makeBody(configuration: Configuration) -> some View {
        let run = {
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
