import SwiftUI
import UIKit

// 账本助手 has one 豆豆, and it moves. Before the first question it stands over
// the greeting; once a question is sent it jumps to the start of the running
// turn's status line, thinking or holding the magnifier. When the reply lands
// it stands at the start of that reply's copy / regenerate / share row, hops
// there with a flower, and waits; a failure has it sweating before the error. The
// next question sends it down to the new turn, and 新对话 sends it back over
// the greeting. It only stands at the start of rows that are there anyway, so
// no reply keeps a column for it and older replies use the full width.
//
// The places it stands (`LedgerAgentMascotSlot`) are in the conversation's
// UIKit list and in the empty state, which do not share a SwiftUI parent, so
// the jump between them is drawn by a layer over the whole page
// (`LedgerAgentMascotFlightLayer`). Each place carries a UIKit anchor that
// the layer reads on every frame of the jump, so a list that scrolls to the
// new question while 豆豆 is in the air is still landed on.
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

/// The layer over the conversation page that draws 豆豆 between places.
struct LedgerAgentMascotFlightLayer: View {
    @ObservedObject var dock: LedgerAgentMascotDock

    var body: some View {
        ZStack(alignment: .topLeading) {
            LedgerAgentMascotStage(dock: dock)
            if let flight = dock.flight, let start = flight.start, let from = flight.from {
                TimelineView(.animation) { timeline in
                    if let pose = pose(flight, from: from, at: timeline.date.timeIntervalSince(start)) {
                        LedgerMascotView(state: flight.state, size: Self.drawn)
                            .scaleEffect(x: pose.scaleX, y: pose.scaleY)
                            .rotationEffect(.degrees(pose.lean))
                            .opacity(pose.opacity)
                            .position(pose.center)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Drawn at the greeting's size and scaled down, so the full detail is
    /// what shrinks.
    private static let drawn: CGFloat = 96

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

/// The layer's own UIKit view, which window frames are converted into.
private struct LedgerAgentMascotStage: UIViewRepresentable {
    let dock: LedgerAgentMascotDock

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        dock.stage = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { dock.stage = view }
}

// MARK: - Places

/// A place 豆豆 can stand: empty, or 豆豆 when it stands here and is not in
/// the air. It keeps its size either way, so the row never moves under it.
struct LedgerAgentMascotSlot: View {
    @ObservedObject var dock: LedgerAgentMascotDock
    let place: LedgerAgentMascotPlace
    var state: LedgerMascotState = .idle
    var size: CGFloat = LedgerAgentMascotPlace.avatar
    var attention: LedgerMascotAttention = .none
    var nudge: Date?
    /// A tap on 豆豆: it squashes under the finger and springs back.
    var onTap: (() -> Void)?

    var body: some View {
        ZStack {
            if dock.home == place && dock.flight == nil {
                if let onTap {
                    Button(action: onTap) { character }
                        .buttonStyle(LedgerMascotPressStyle())
                } else {
                    character
                }
            }
        }
        .frame(width: size, height: size)
        .background(LedgerAgentMascotAnchor(dock: dock, place: place))
        .accessibilityHidden(true)
    }

    private var character: some View {
        LedgerMascotView(state: state, size: size, attention: attention, nudge: nudge)
            .contentShape(Rectangle())
    }
}

/// Pressed, 豆豆 squashes about its feet at the finger's pace; let go, it
/// springs back past its height once. The press is a button's, so a list
/// that scrolls from under the finger still scrolls.
private struct LedgerMascotPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let squash = !reduceMotion && configuration.isPressed
        configuration.label
            .scaleEffect(x: squash ? 1.08 : 1, y: squash ? 0.88 : 1, anchor: .bottom)
            .animation(reduceMotion ? nil : squash ? .spring(response: 0.18, dampingFraction: 0.9) : LedgerMotion.settle,
                       value: configuration.isPressed)
    }
}

/// A soft glow behind 豆豆 while the assistant is at work: it breathes over
/// 2.4 s, off the beat of the sprout's 1.6 s rock so the two never look
/// locked together. Still under Reduce Motion and in UI test runs.
struct LedgerAgentThinkingHalo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    private static let period = 2.4

    var body: some View {
        let moving = !reduceMotion && LedgerMotion.allowsAmbientMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !moving || scenePhase != .active)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let breath = moving ? (1 - cos(2 * .pi * t / Self.period)) / 2 : 0.5
            Circle()
                .fill(RadialGradient(colors: [LedgerAgentPalette.accent.opacity(0.10 + 0.10 * breath),
                                              LedgerAgentPalette.accent.opacity(0)],
                                     center: .center, startRadius: 0, endRadius: 22))
                .scaleEffect(0.92 + 0.08 * breath)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 豆豆 at the start of the latest reply's actions: one hop and a flower when it shows,
/// then it waits.
struct LedgerAgentAnswerMascot: View {
    let dock: LedgerAgentMascotDock
    let id: UUID
    @State private var cheering = true
    /// Bumps on every tap so the wait below starts over.
    @State private var taps = 0

    var body: some View {
        LedgerAgentMascotSlot(dock: dock, place: .answer(id), state: cheering ? .success : .idle) {
            guard !cheering else { return }
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            cheering = true
            taps += 1
        }
        .task(id: taps) {
            try? await Task.sleep(for: .seconds(1.8))
            cheering = false
        }
    }
}

private struct LedgerAgentMascotAnchor: UIViewRepresentable {
    let dock: LedgerAgentMascotDock
    let place: LedgerAgentMascotPlace

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.dock = dock
        view.place = place
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        guard view.place != place || view.dock !== dock else { return }
        if view.window != nil, let old = view.place { view.dock?.detach(view, as: old) }
        view.dock = dock
        view.place = place
        if view.window != nil { dock.attach(view, as: place) }
    }

    final class AnchorView: UIView {
        weak var dock: LedgerAgentMascotDock?
        var place: LedgerAgentMascotPlace?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { nil }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil, let place { dock?.detach(self, as: place) }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, let place { dock?.attach(self, as: place) }
        }
    }
}
