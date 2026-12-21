import Combine
import SwiftUI
import UIKit

// Pilot has one 豆豆, and it moves. Before the first question it stands over
// the greeting; once a question is sent it jumps to the start of the running
// turn's status line, thinking or holding the magnifier. When the reply lands
// it stands at the start of that reply's copy / regenerate / share row, hops
// there with a flower, and waits; a failure has it sweating before the error. The
// next question sends it down to the new turn, and 新对话 sends it back over
// the greeting. It only stands at the start of rows that are there anyway, so
// no reply keeps a column for it and older replies use the full width.
//
// The places it stands (`LedgerAgentMascotSlotView`) are in the
// conversation's list and in the empty state, so the jump between them is
// drawn by a layer over the whole page (`LedgerAgentMascotFlightView`). Each
// place is its own anchor, which the layer reads on every frame of the jump,
// so a list that scrolls to the new question while 豆豆 is in the air is
// still landed on.
//
// Design: docs/design/ios-balanced/agent-mascot-dock.html (A · 侧边头像),
// moved from a column of its own to the start of existing rows.

/// Where 豆豆 can stand on the conversation page.
enum LedgerAgentMascotPlace: Hashable {
    /// Over the greeting on the empty page.
    case greeting
    /// At the start of the running turn's status line.
    case live
    /// Before a failed turn's error.
    case failure
    /// At the start of a finished reply's actions.
    case answer(UUID)

    /// 豆豆's side at the start of a row.
    static let avatar: CGFloat = 28
}

@MainActor
final class LedgerAgentMascotDock: ObservableObject {
    /// Where 豆豆 stands now; no place draws it before the page says.
    @Published private(set) var home: LedgerAgentMascotPlace?
    /// The jump under way. Every place stays empty while it is set, the
    /// layer over the page draws 豆豆 instead.
    @Published private(set) var flight: Flight?

    struct Flight: Equatable {
        let id = UUID()
        let to: LedgerAgentMascotPlace
        let route: Route
        let state: LedgerMascotState
        /// 豆豆 leaves a greeting the keyboard has faded out, so it fades in
        /// as it jumps.
        let fadesIn: Bool
        /// Where it took off, in window coordinates; nil until read.
        var from: CGRect?
        /// When it left the ground; nil while the place it is going to is
        /// not on screen yet.
        var start: Date?
    }

    /// A jump's shape: how long, how high the arc bows, how far it leans.
    struct Route: Equatable {
        let duration: TimeInterval
        /// The arc's control point, from the take-off and landing centres.
        let rise: CGFloat
        let drift: CGFloat
        let lean: Double

        /// From the greeting up and over to the first reply's side.
        static let toReply = Route(duration: 0.6, rise: 70, drift: 0, lean: -10)
        /// From one reply down to the next: a hop.
        static let hop = Route(duration: 0.44, rise: 48, drift: -16, lean: -6)
        /// From a reply back over the greeting.
        static let home = Route(duration: 0.52, rise: 70, drift: 0, lean: 8)
    }

    private final class Weak { weak var view: UIView? ; init(_ view: UIView) { self.view = view } }
    private var anchors: [LedgerAgentMascotPlace: Weak] = [:]
    /// Each place's last frame on screen, kept as it leaves the window: the
    /// greeting and the running turn are gone by the time the page reports
    /// the move away from them.
    private var departed: [LedgerAgentMascotPlace: (frame: CGRect, at: Date)] = [:]
    fileprivate weak var stage: UIView?

    /// The page says where 豆豆 stands. A move from the greeting or a reply to
    /// a running turn, or back to the greeting, is a jump when both places
    /// are on screen; any other move (another conversation opened, the turn
    /// landing as its reply, where 豆豆 hops in place, or a failure) puts
    /// 豆豆 straight there.
    func settle(_ place: LedgerAgentMascotPlace?, greetingHidden: Bool) {
        guard place != home else { return }
        let old = home
        home = place
        guard let old, let place, !UIAccessibility.isReduceMotionEnabled, let route = Self.route(from: old, to: place),
              stage?.window != nil else {
            flight = nil
            return
        }
        let next = Flight(to: place, route: route, state: place == .greeting ? .idle : .thinking,
                          fadesIn: old == .greeting && greetingHidden)
        flight = next
        // The place left behind may still be leaving the window in this
        // update; read it once the update is done.
        DispatchQueue.main.async { [weak self] in self?.takeOff(next.id, from: old) }
    }

    private static func route(from old: LedgerAgentMascotPlace, to new: LedgerAgentMascotPlace) -> Route? {
        switch (old, new) {
        case (.greeting, .live): .toReply
        case (.answer, .live), (.failure, .live): .hop
        case (.answer, .greeting), (.failure, .greeting): .home
        default: nil
        }
    }

    private func takeOff(_ id: UUID, from old: LedgerAgentMascotPlace) {
        guard var current = flight, current.id == id else { return }
        guard let from = frame(of: old, allowingDeparted: true), onStage(from) else {
            flight = nil
            return
        }
        current.from = from
        flight = current
        launchIfReady()
        // A place that never comes on screen (the list scrolled elsewhere)
        // gets 豆豆 without the jump.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if let self, self.flight?.id == id, self.flight?.start == nil { self.flight = nil }
        }
    }

    private func launchIfReady() {
        guard var current = flight, current.from != nil, current.start == nil,
              frame(of: current.to, allowingDeparted: false) != nil else { return }
        current.start = Date()
        flight = current
        let id = current.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(current.route.duration))
            if let self, self.flight?.id == id { self.flight = nil }
        }
    }

    // MARK: Anchors

    fileprivate func attach(_ view: UIView, as place: LedgerAgentMascotPlace) {
        anchors[place] = Weak(view)
        if flight?.to == place { launchIfReady() }
    }

    fileprivate func detach(_ view: UIView, as place: LedgerAgentMascotPlace) {
        guard anchors[place]?.view === view else { return }
        // Only a frame on screen: a conversation's screen being replaced
        // can lay its rows out somewhere else on the way out.
        if view.window != nil {
            let frame = view.convert(view.bounds, to: nil)
            if onStage(frame) { departed[place] = (frame, Date()) }
        }
        anchors[place] = nil
    }

    /// Keeps where 豆豆 stands now, before the page replaces the screen it
    /// is on (新对话), so it can jump back over the greeting from there.
    func holdPlace() {
        guard let home, let frame = frame(of: home, allowingDeparted: false), onStage(frame) else { return }
        departed[home] = (frame, Date())
    }

    /// The place's frame in window coordinates, while it is in a window.
    func frame(of place: LedgerAgentMascotPlace, allowingDeparted: Bool) -> CGRect? {
        if let view = anchors[place]?.view, view.window != nil {
            return view.convert(view.bounds, to: nil)
        }
        if allowingDeparted, let gone = departed[place], Date().timeIntervalSince(gone.at) < 0.6 {
            return gone.frame
        }
        return nil
    }

    private func onStage(_ frame: CGRect) -> Bool {
        guard let stage, stage.window != nil else { return false }
        return stage.convert(stage.bounds, to: nil).intersects(frame)
    }

    /// A window frame in the layer's own coordinates.
    fileprivate func local(_ frame: CGRect) -> CGRect? {
        guard let stage, stage.window != nil else { return nil }
        return stage.convert(frame, from: nil)
    }
}

// MARK: - The jump

/// 豆豆 at one instant of a jump: its centre, its size as a share of the
/// drawn size, its lean and how much of it shows.
struct LedgerAgentMascotFlightPose: Equatable {
    var center: CGPoint
    var scaleX: CGFloat
    var scaleY: CGFloat
    var lean: Double
    var opacity: Double

    /// Crouch, arc, land. `u` runs 0...1 over the jump; the sizes are the
    /// two places' sides, and `drawn` the side the layer draws at.
    static func at(_ u: CGFloat, from: CGRect, to: CGRect, drawn: CGFloat,
                   route: LedgerAgentMascotDock.Route, fadesIn: Bool) -> LedgerAgentMascotFlightPose {
        let u = min(max(u, 0), 1)
        let a = CGPoint(x: from.midX, y: from.midY), b = CGPoint(x: to.midX, y: to.midY)
        let sa = from.width / drawn, sb = to.width / drawn
        let opacity = fadesIn ? Double(min(1, u / 0.25)) : 1
        // Crouch: 12% squash on the spot, about 5% of its height down.
        if u <= 0.14 {
            let k = sin(u / 0.14 * .pi / 2)
            return .init(center: CGPoint(x: a.x, y: a.y + from.height * 0.045 * k),
                         scaleX: sa * (1 + 0.08 * k), scaleY: sa * (1 - 0.12 * k), lean: 0, opacity: opacity)
        }
        // Arc: a quadratic curve eased in and out, stretched in the middle.
        if u <= 0.84 {
            let k = (u - 0.14) / 0.7
            let e = k < 0.5 ? 4 * k * k * k : 1 - pow(-2 * k + 2, 3) / 2
            let control = CGPoint(x: (a.x + b.x) / 2 + route.drift, y: min(a.y, b.y) - route.rise)
            let m = 1 - e
            let x = m * m * a.x + 2 * m * e * control.x + e * e * b.x
            let y = m * m * a.y + 2 * m * e * control.y + e * e * b.y
            let s = sa + (sb - sa) * e
            let stretch = sin(.pi * k) * 0.1
            let squash = max(0, 1 - k * 4)
            return .init(center: CGPoint(x: x, y: y + from.height * 0.045 * squash),
                         scaleX: s * (1 - stretch * 0.6) * (1 + 0.08 * squash),
                         scaleY: s * (1 + stretch) * (1 - 0.12 * squash),
                         lean: sin(.pi * Double(k)) * route.lean, opacity: opacity)
        }
        // Land: a 14% squash at the place, then back.
        let l = sin((u - 0.84) / 0.16 * .pi)
        return .init(center: CGPoint(x: b.x, y: b.y + to.height * 0.045 * l),
                     scaleX: sb * (1 + 0.12 * l), scaleY: sb * (1 - 0.14 * l), lean: 0, opacity: opacity)
    }
}


// MARK: - 豆豆, drawn by UIKit

/// 豆豆 alive in a UIKit view: it breathes, blinks and plays its state's loop
/// (`LedgerMascotPose.at`), drawn by the same Core Graphics drawing as
/// SwiftUI's `LedgerMascotView`. Below 30pt it takes the small detail. The
/// clock runs at 30 fps while it is on screen and the app is active; with
/// 减弱动态效果 on it stands still.
@MainActor
final class LedgerMascotUIView: UIView {
    var state: LedgerMascotState = .idle {
        didSet {
            guard state != oldValue else { return }
            let now = CACurrentMediaTime()
            blend = (LedgerMascotPose.at(now - since, state: oldValue), now)
            since = now
            setNeedsDisplay()
        }
    }
    /// What its eyes follow; they ease there over a third of a second.
    var attention: LedgerMascotAttention = .none {
        didSet {
            guard attention != oldValue else { return }
            let now = CACurrentMediaTime()
            gaze = (currentGaze(at: now, to: oldValue), now)
        }
    }
    /// When something last nudged it: a small hop and a swing of the sprout.
    var nudge: Date?

    private var since = CACurrentMediaTime()
    private var blend: (from: LedgerMascotPose, start: CFTimeInterval)?
    private var gaze: (from: CGPoint, start: CFTimeInterval) = (.zero, 0)
    private var link: CADisplayLink?
    private var observers: [NSObjectProtocol] = []

    private static let blendDuration: CFTimeInterval = 0.25
    private static let gazeDuration: CFTimeInterval = 0.3

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerMascotUIView, _) in view.setNeedsDisplay() }
        let center = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification,
                     UIAccessibility.reduceMotionStatusDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateClock() }
            })
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        MainActor.assumeIsolated {
            link?.invalidate()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateClock()
        setNeedsDisplay()
    }

    private var moving: Bool { !UIAccessibility.isReduceMotionEnabled }

    /// Hidden (a place 豆豆 is away from, the jump's stage between jumps),
    /// it draws nothing and its clock stops.
    override var isHidden: Bool {
        didSet { if isHidden != oldValue { updateClock() } }
    }

    private func updateClock() {
        let runs = window != nil && !isHidden && moving && UIApplication.shared.applicationState == .active
        if runs, link == nil {
            let link = CADisplayLink(target: LedgerMascotClock(self), selector: #selector(LedgerMascotClock.fire))
            link.preferredFrameRateRange = frameRate
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !runs, let link {
            link.invalidate()
            self.link = nil
            setNeedsDisplay()
        }
    }

    /// 豆豆 is drawn by the CPU on every frame its clock runs. Small, beside
    /// an answer or under the running turn, 20 frames a second look the same
    /// as 30 and cost a third less through a long turn.
    private var frameRate: CAFrameRateRange {
        min(bounds.width, bounds.height) < Self.smallSide
            ? CAFrameRateRange(minimum: 15, maximum: 20, preferred: 20)
            : CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
    }

    private static let smallSide: CGFloat = 48

    override func layoutSubviews() {
        super.layoutSubviews()
        if let link, link.preferredFrameRateRange != frameRate { link.preferredFrameRateRange = frameRate }
    }

    /// What the last frame drew: a frame that would draw the same is skipped.
    private var drawn: Drawn?

    private struct Drawn: Equatable {
        let state: LedgerMascotState
        let dark: Bool
        let size: CGSize
        let pose: LedgerMascotPose
    }

    @objc func tick() {
        guard drawing(at: CACurrentMediaTime()) != drawn else { return }
        setNeedsDisplay()
    }

    private func drawing(at now: CFTimeInterval) -> Drawn {
        Drawn(state: state, dark: traitCollection.userInterfaceStyle == .dark, size: bounds.size,
              pose: moving ? pose(at: now) : .rest)
    }

    override func draw(_ rect: CGRect) {
        guard let cg = UIGraphicsGetCurrentContext() else { return }
        let next = drawing(at: CACurrentMediaTime())
        drawn = next
        var environment = EnvironmentValues()
        environment.colorScheme = next.dark ? .dark : .light
        let size = min(bounds.width, bounds.height)
        LedgerMascotDrawing(state: state, palette: next.dark ? .dark : .light, small: size < 30, pose: next.pose)
            .draw(in: cg, size: bounds.size, environment: environment)
    }

    private func pose(at now: CFTimeInterval) -> LedgerMascotPose {
        var pose = LedgerMascotPose.at(now - since, state: state)
        if let blend {
            let k = CGFloat((now - blend.start) / Self.blendDuration)
            if k < 1 { pose = blend.from.blended(to: pose, k) } else { self.blend = nil }
        }
        let look = currentGaze(at: now, to: attention)
        pose.look = CGPoint(x: pose.look.x + look.x, y: pose.look.y + look.y)
        if let nudge { pose = pose.nudged(Date().timeIntervalSince(nudge)) }
        return pose
    }

    /// The eyes' own offset for the attention: eased from where they were.
    private func currentGaze(at now: CFTimeInterval, to attention: LedgerMascotAttention) -> CGPoint {
        let k = min(max(CGFloat((now - gaze.start) / Self.gazeDuration), 0), 1)
        let e = k * k * (3 - 2 * k)
        let to = attention.look
        return CGPoint(x: gaze.from.x + (to.x - gaze.from.x) * e, y: gaze.from.y + (to.y - gaze.from.y) * e)
    }
}

/// A display link's target that does not keep its view alive.
private final class LedgerMascotClock: NSObject {
    private weak var mascot: LedgerMascotUIView?
    private weak var flight: LedgerAgentMascotFlightView?
    init(_ mascot: LedgerMascotUIView) { self.mascot = mascot }
    init(_ flight: LedgerAgentMascotFlightView) { self.flight = flight }
    @MainActor @objc func fire() {
        mascot?.tick()
        flight?.tick()
    }
}

// MARK: - Places

/// A place 豆豆 can stand: empty, or 豆豆 when it stands here and is not in
/// the air. It keeps its size either way, so the row never moves under it,
/// and it is the place's anchor, which the jump reads its frame from.
@MainActor
final class LedgerAgentMascotSlotView: UIControl {
    private let dock: LedgerAgentMascotDock
    private(set) var place: LedgerAgentMascotPlace
    let character = LedgerMascotUIView()
    private let side: CGFloat
    private var watch: AnyCancellable?
    /// A tap on 豆豆: it squashes under the finger and springs back.
    var onTap: (() -> Void)? {
        didSet { isUserInteractionEnabled = onTap != nil }
    }

    init(dock: LedgerAgentMascotDock, place: LedgerAgentMascotPlace, size: CGFloat = LedgerAgentMascotPlace.avatar) {
        self.dock = dock
        self.place = place
        side = size
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        character.frame = bounds
        character.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(character)
        watch = dock.$home.combineLatest(dock.$flight).sink { [weak self] home, flight in
            guard let self else { return }
            self.character.isHidden = !(home == self.place && flight == nil)
        }
        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize { CGSize(width: side, height: side) }

    /// Moves the place: the anchor is handed over.
    func move(to place: LedgerAgentMascotPlace) {
        guard place != self.place else { return }
        if window != nil { dock.detach(self, as: self.place) }
        self.place = place
        character.isHidden = !(dock.home == place && dock.flight == nil)
        if window != nil { dock.attach(self, as: place) }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { dock.detach(self, as: place) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { dock.attach(self, as: place) }
    }

    // Pressed, 豆豆 squashes about its feet; let go, it springs back past its
    // height once. A control's touch, so a list that scrolls from under the
    // finger still scrolls.
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue, !UIAccessibility.isReduceMotionEnabled else { return }
            let squash = isHighlighted
            let h = bounds.height
            let transform = squash
                ? CGAffineTransform(translationX: 0, y: h / 2 * (1 - 0.88)).scaledBy(x: 1.08, y: 0.88) : .identity
            if squash {
                UIView.animate(withDuration: 0.18, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState]) { self.character.transform = transform }
            } else {
                UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.66, initialSpringVelocity: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState]) { self.character.transform = transform }
            }
        }
    }
}

/// A soft glow behind 豆豆 while the assistant is at work: it breathes over
/// 2.4 s, off the beat of the sprout's 1.6 s rock so the two never look
/// locked together. Still under Reduce Motion and in UI test runs.
@MainActor
final class LedgerAgentThinkingHaloView: UIView {
    private let glow = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        let accent = UIColor(red: 65 / 255, green: 190 / 255, blue: 171 / 255, alpha: 1)
        // The brightest the breath gets; the layer's opacity takes it down.
        glow.colors = [accent.withAlphaComponent(0.20).cgColor, accent.withAlphaComponent(0).cgColor]
        layer.addSublayer(glow)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        glow.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        glow.removeAllAnimations()
        let moving = window != nil && !UIAccessibility.isReduceMotionEnabled && LedgerMotion.allowsAmbientMotion
        // Half a breath: (0.10 + 0.10 × 0.5) of 0.20, at 0.96 of its size.
        glow.opacity = 0.75
        glow.setAffineTransform(CGAffineTransform(scaleX: 0.96, y: 0.96))
        guard moving else { return }
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.5
        opacity.toValue = 1
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.92
        scale.toValue = 1
        let breath = CAAnimationGroup()
        breath.animations = [opacity, scale]
        breath.duration = 1.2
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // In phase with the clock, as SwiftUI's was.
        breath.beginTime = CACurrentMediaTime() - CACurrentMediaTime().truncatingRemainder(dividingBy: 2.4)
        glow.add(breath, forKey: "breath")
    }
}

/// 豆豆 at the start of the latest reply's actions: one hop and a flower when
/// it shows, then it waits. A tap cheers again.
@MainActor
final class LedgerAgentAnswerMascotView: UIView {
    private let slot: LedgerAgentMascotSlotView
    private var settle: DispatchWorkItem?

    init(dock: LedgerAgentMascotDock, id: UUID) {
        slot = LedgerAgentMascotSlotView(dock: dock, place: .answer(id))
        super.init(frame: CGRect(x: 0, y: 0, width: LedgerAgentMascotPlace.avatar, height: LedgerAgentMascotPlace.avatar))
        backgroundColor = .clear
        slot.frame = bounds
        slot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(slot)
        slot.character.state = .success
        slot.onTap = { [weak self] in
            guard let self, self.slot.character.state != .success else { return }
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            self.cheer()
        }
        waitThenIdle()
    }

    required init?(coder: NSCoder) { nil }

    private func cheer() {
        slot.character.state = .success
        waitThenIdle()
    }

    private func waitThenIdle() {
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.slot.character.state = .idle }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }
}

// MARK: - The jump

/// The layer over the conversation page that draws 豆豆 between places. Its
/// own view is the stage window frames are converted into.
@MainActor
final class LedgerAgentMascotFlightView: UIView {
    private let dock: LedgerAgentMascotDock
    private let character = LedgerMascotUIView()
    private var watch: AnyCancellable?
    private var link: CADisplayLink?

    /// Drawn at the greeting's size and scaled down, so the full detail is
    /// what shrinks.
    private static let drawn: CGFloat = 96

    init(dock: LedgerAgentMascotDock) {
        self.dock = dock
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        accessibilityElementsHidden = true
        character.bounds = CGRect(x: 0, y: 0, width: Self.drawn, height: Self.drawn)
        character.isHidden = true
        addSubview(character)
        dock.stage = self
        watch = dock.$flight.sink { [weak self] flight in
            // Sent before the change: read it on the next turn.
            DispatchQueue.main.async { self?.follow() }
            _ = flight
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit { MainActor.assumeIsolated { link?.invalidate() } }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        dock.stage = self
        follow()
    }

    private func follow() {
        let flying = dock.flight?.start != nil && dock.flight?.from != nil && window != nil
        if flying, link == nil {
            let link = CADisplayLink(target: LedgerMascotClock(self), selector: #selector(LedgerMascotClock.fire))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !flying, let link {
            link.invalidate()
            self.link = nil
        }
        tick()
    }

    func tick() {
        guard let flight = dock.flight, let start = flight.start, let from = flight.from,
              let pose = pose(flight, from: from, at: Date().timeIntervalSince(start)) else {
            character.isHidden = true
            return
        }
        character.state = flight.state
        character.isHidden = false
        character.center = pose.center
        character.transform = CGAffineTransform(rotationAngle: pose.lean * .pi / 180).scaledBy(x: pose.scaleX, y: pose.scaleY)
        character.alpha = pose.opacity
    }

    private func pose(_ flight: LedgerAgentMascotDock.Flight, from: CGRect,
                      at elapsed: TimeInterval) -> LedgerAgentMascotFlightPose? {
        // The landing place is read on every frame: the list may still be
        // scrolling to the question just sent.
        guard let start = dock.local(from),
              let target = dock.frame(of: flight.to, allowingDeparted: true).flatMap(dock.local),
              target.width > 0 else { return nil }
        return .at(CGFloat(elapsed / flight.route.duration), from: start, to: target, drawn: Self.drawn,
                   route: flight.route, fadesIn: flight.fadesIn)
    }
}
