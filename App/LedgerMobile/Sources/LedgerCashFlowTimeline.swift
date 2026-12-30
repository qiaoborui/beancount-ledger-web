import SwiftUI
import UIKit

// The days as slim bars that slide under the middle of the page. It is a
// UIScrollView with a layer for each bar in view, so that a finger, its fling
// and the scale all move without the page drawing anything.

/// The day in the middle. Only what shows it observes this, not the page.
@MainActor
final class LedgerCashFlowCursor: ObservableObject {
    /// The month of that day, for what changes only with it.
    @MainActor
    final class Month: ObservableObject {
        /// Nil until the days are laid out.
        @Published fileprivate(set) var index: Int?
    }

    /// Days from today.
    @Published private(set) var day = 0
    let month = Month()
    /// Whether the days pass slowly enough for the digits to roll.
    private(set) var isSlow = true
    fileprivate weak var timeline: LedgerCashFlowTimelineView?
    private var changed = Date.distantPast

    /// Slides to a day.
    func go(_ day: Int) { timeline?.go(day, animated: true) }

    fileprivate func arrived(_ next: Int, in screen: LedgerCashFlowScreen) {
        let now = Date()
        isSlow = now.timeIntervalSince(changed) > 0.05
        changed = now
        if next != day { day = next }
        let index = screen.month(of: next)
        if index != month.index { month.index = index }
    }
}

/// The bars on the page, and the day in the middle for VoiceOver, which steps
/// through them.
struct LedgerUICashFlowTimeline: LedgerUIFormContent {
    var screen: LedgerCashFlowScreen
    var visible: Bool
    var cursor: LedgerCashFlowCursor

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.screen === rhs.screen && lhs.visible == rhs.visible && lhs.cursor === rhs.cursor }

    func makeContentView() -> any UIView & UIContentView { TimelineView(self) }

    private final class TimelineView: LedgerUIFormContentView<LedgerUICashFlowTimeline> {
        private let timeline = LedgerCashFlowTimelineView()

        override func build() {
            // Out to the page's edges: the days come from before and go on.
            pin(timeline, NSDirectionalEdgeInsets(top: 0, leading: -LedgerSpace.page, bottom: 0, trailing: -LedgerSpace.page))
            timeline.heightAnchor.constraint(equalToConstant: 226).isActive = true
            isAccessibilityElement = true
            accessibilityTraits = .adjustable
            accessibilityLabel = String(localized: "余额走势")
            accessibilityIdentifier = "cash-flow-chart"
        }

        override func fill() {
            let cursor = content.cursor, screen = content.screen
            cursor.timeline = timeline
            timeline.arrived = { cursor.arrived($0, in: screen) }
            timeline.show(screen)
        }

        override var accessibilityValue: String? {
            get {
                let day = content.screen.day(content.cursor.day)
                return LedgerCashFlowText.title(day, in: content.screen) + " "
                    + LedgerCashFlowText.figure(day.balance, currency: content.screen.report.currency, visible: content.visible)
            }
            set {}
        }

        override func accessibilityIncrement() { content.cursor.go(content.cursor.day + 1) }
        override func accessibilityDecrement() { content.cursor.go(content.cursor.day - 1) }
    }
}

final class LedgerCashFlowTimelineView: UIView, UIScrollViewDelegate {
    private enum Size {
        /// From one day to the next.
        static let step: CGFloat = 10
        static let bar: CGFloat = 6
        static let top: CGFloat = 8
        /// Under the bars, for the months.
        static let names: CGFloat = 36
        /// The share of the width the bars fade out over, on both sides.
        static let fade: CGFloat = 0.16
    }

    var arrived: (Int) -> Void = { _ in }

    private let scroll = UIScrollView()
    private let ground = UIView()
    private let floor = CAShapeLayer()
    private var bars: [CALayer] = []
    private var names: [UILabel] = []
    private let haptic = UISelectionFeedbackGenerator()

    private var screen: LedgerCashFlowScreen?
    /// The day in the middle.
    private var day: Int?
    /// The balances at the foot and the top of the bars. They follow what is in
    /// view; the foot leaves zero only when the balance is large and hardly
    /// moves, where every bar would look the same.
    private var foot: CGFloat = 0
    private var scale: CGFloat = 0
    private var link: CADisplayLink?
    private var drawn: CFTimeInterval = 0
    private var width: CGFloat = 0
    private var opened = false
    /// In the middle of an update or a layout, where nothing may be
    /// published.
    private var isPlacing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        ground.isUserInteractionEnabled = false
        floor.fillColor = nil
        floor.lineWidth = 1
        floor.lineCap = .round
        floor.lineDashPattern = [2, 4]
        ground.layer.addSublayer(floor)
        floor.zPosition = 1
        addSubview(ground)
        scroll.delegate = self
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.scrollsToTop = false
        scroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        addSubview(scroll)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) { (view: Self, _: UITraitCollection) in
            view.draw()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() }
    }

    // MARK: Days

    func show(_ next: LedgerCashFlowScreen) {
        guard next !== screen else { return }
        let isSameDay = screen?.report.date == next.report.date
        screen = next
        if !isSameDay { opened = false }
        scale = 0
        guard bounds.width > 0 else { return }
        place()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ground.frame = bounds
        scroll.frame = bounds
        guard screen != nil, bounds.width > 0, bounds.width != width else { return }
        width = bounds.width
        place()
    }

    /// The content for the days there are, with the same day in the middle.
    private func place() {
        guard let screen else { return }
        isPlacing = true
        defer { isPlacing = false }
        let keep = min(screen.last, max(screen.first, day ?? 0))
        scroll.contentSize = CGSize(width: CGFloat(screen.days.count - 1) * Size.step + bounds.width, height: bounds.height)
        scroll.contentOffset.x = offset(of: keep)
        day = keep
        open()
        draw()
        // Even on the same day: it may be in another month of these.
        DispatchQueue.main.async { [weak self] in
            if let self, let day = self.day { self.arrived(day) }
        }
    }

    /// Starts at today and slides to the low point, once.
    private func open() {
        guard let screen, !opened else { return }
        opened = true
        guard LedgerMotion.allowsAmbientMotion, !UIAccessibility.isReduceMotionEnabled else {
            go(screen.lowest.offset, animated: false)
            return
        }
        go(0, animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.screen === screen, !self.scroll.isTracking, !self.scroll.isDecelerating, self.day == 0 else { return }
            self.go(screen.lowest.offset, animated: true)
        }
    }

    func go(_ next: Int, animated: Bool) {
        guard let screen else { return }
        let next = min(screen.last, max(screen.first, next))
        let isAnimated = animated && window != nil && !UIAccessibility.isReduceMotionEnabled
        scroll.setContentOffset(CGPoint(x: offset(of: next), y: 0), animated: isAnimated)
        if !isAnimated { draw() }
    }

    private func offset(of day: Int) -> CGFloat { CGFloat(day - (screen?.first ?? 0)) * Size.step }

    /// Ticks on the days something comes in or goes out.
    private func arrive(_ next: Int, tick: Bool) {
        guard let screen, next != day else { return }
        let passed = min(day ?? next, next)...max(day ?? next, next), from = day
        day = next
        if tick, passed.contains(where: { $0 != from && !screen.items(on: $0).isEmpty }) {
            haptic.selectionChanged()
            haptic.prepare()
        }
        if !isPlacing { arrived(next) }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard let day else { return }
        go(day + Int(((tap.location(in: self).x - bounds.midX) / Size.step).rounded()), animated: true)
    }

    // MARK: Scrolling

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { haptic.prepare() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let screen, width > 0 else { return }
        let next = min(screen.last, max(screen.first, screen.first + Int((scrollView.contentOffset.x / Size.step).rounded())))
        arrive(next, tick: scrollView.isTracking || scrollView.isDecelerating)
        draw()
    }

    /// Comes to rest on a day.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset target: UnsafeMutablePointer<CGPoint>) {
        target.pointee.x = (target.pointee.x / Size.step).rounded() * Size.step
    }

    // MARK: Drawing

    private func draw() {
        guard let screen, let day, bounds.width > 0 else { return }
        let middle = CGFloat(screen.first) + scroll.contentOffset.x / Size.step
        let reach = bounds.width / 2 / Size.step + 1
        let from = max(screen.first, Int((middle - reach).rounded(.down))), to = min(screen.last, Int((middle + reach).rounded(.up)))
        guard from <= to else { return }
        let base = bounds.height - Size.names, line = CGFloat(screen.forecast.floor)
        let balances = (from...to).map { CGFloat(screen.day($0).balance) }
        let highest = max(line * 2, 100, balances.max() ?? 0), lowest = balances.min() ?? 0
        follow(highest: highest, foot: max(0, lowest - max(highest - lowest, highest * 0.02)))
        let height = { (balance: CGFloat) in (balance - self.foot) / (self.scale - self.foot) * (base - Size.top) }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let ink = color(.ink), known = color(.edge), coming = color(.ruleStrong), expense = color(.expense)
        while bars.count < to - from + 1 {
            let bar = CALayer()
            bar.cornerRadius = Size.bar / 2
            bar.cornerCurve = .continuous
            ground.layer.addSublayer(bar)
            bars.append(bar)
        }
        for (index, bar) in bars.enumerated() {
            let offset = from + index
            bar.isHidden = offset > to
            guard offset <= to else { continue }
            let balance = CGFloat(screen.day(offset).balance), isShort = balance < line
            let x = bounds.midX + (CGFloat(offset) - middle) * Size.step, tall = max(Size.bar, height(balance))
            bar.frame = CGRect(x: x - Size.bar / 2, y: base - tall, width: Size.bar, height: tall)
            bar.backgroundColor = isShort ? expense : offset == day ? ink : offset <= 0 ? known : coming
            bar.opacity = Float(presence(x)) * (isShort && offset != day ? 0.45 : 1)
        }
        if screen.forecast.line == nil || line < foot {
            floor.path = nil
        } else {
            let path = CGMutablePath(), y = base - height(line)
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: bounds.width, y: y))
            floor.path = path
            floor.strokeColor = expense.copy(alpha: 0.55)
        }
        name(from...to, middle: middle, base: base)
        CATransaction.commit()
    }

    /// 今天 and the first of each month, except next to today.
    private func name(_ days: ClosedRange<Int>, middle: CGFloat, base: CGFloat) {
        guard let screen else { return }
        let named = days.filter { $0 == 0 || abs($0) > 4 && screen.day($0).date.hasSuffix("-01") }
        while names.count < named.count {
            let label = UILabel()
            label.textAlignment = .center
            ground.addSubview(label)
            names.append(label)
        }
        for (index, label) in names.enumerated() {
            label.isHidden = index >= named.count
            guard index < named.count else { continue }
            let offset = named[index], x = bounds.midX + (CGFloat(offset) - middle) * Size.step
            let text = offset == 0 ? String(localized: "今天") : LedgerCashFlowText.month(screen.day(offset).date, withYear: true)
            if label.text != text || label.tag != offset {
                label.tag = offset
                label.text = text
                label.font = UIFontMetrics(forTextStyle: .caption2)
                    .scaledFont(for: .systemFont(ofSize: LedgerType.note, weight: offset == 0 ? .semibold : .regular), maximumPointSize: 17)
                label.textColor = .ledgerThemed(offset == 0 ? .ink : .meta)
                label.sizeToFit()
            }
            label.center = CGPoint(x: x, y: base + 10 + label.bounds.height / 2)
            label.alpha = presence(x)
        }
    }

    /// Fades out to both sides.
    private func presence(_ x: CGFloat) -> CGFloat { min(1, max(0, min(x, bounds.width - x) / (bounds.width * Size.fade))) }

    private func color(_ token: LedgerThemeToken) -> CGColor { UIColor.ledgerThemed(token).resolvedColor(with: traitCollection).cgColor }

    /// Eases the scale to the balances in view, over the frames it takes.
    private func follow(highest: CGFloat, foot lowest: CGFloat) {
        let now = CACurrentMediaTime(), passed = min(0.05, max(0, now - drawn))
        drawn = now
        if scale == 0 || UIAccessibility.isReduceMotionEnabled {
            scale = highest
            foot = lowest
        } else {
            let share = CGFloat(1 - exp(-passed * 10))
            scale += (highest - scale) * share
            foot += (lowest - foot) * share
        }
        if max(abs(highest - scale), abs(lowest - foot)) > (highest - lowest) * 0.002 {
            guard link == nil, window != nil else { return }
            let link = CADisplayLink(target: LedgerCashFlowFrame(self), selector: #selector(LedgerCashFlowFrame.tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            scale = highest
            foot = lowest
            stop()
        }
    }

    fileprivate func step() { draw() }

    private func stop() {
        link?.invalidate()
        link = nil
    }
}

/// A display link keeps its target: this one does not keep the view.
@MainActor
private final class LedgerCashFlowFrame: NSObject {
    private weak var view: LedgerCashFlowTimelineView?

    init(_ view: LedgerCashFlowTimelineView) { self.view = view }

    @objc func tick(_ link: CADisplayLink) {
        if let view { view.step() } else { link.invalidate() }
    }
}
