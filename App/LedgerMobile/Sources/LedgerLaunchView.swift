import Observation
import SwiftUI

/// Land 豆豆, then settle the wordmark. Skip its optional static hold when
/// authenticated content is ready; loading always runs concurrently.
enum LedgerLaunchTiming {
    static let foldDuration: TimeInterval = 0.5
    static let exitStartsAt: TimeInterval = 0.66
    static let exitDuration: TimeInterval = 0.22
    static let reducedMotionDuration: TimeInterval = 0.16
    /// The mark's move onto Pilot's greeting: one accelerate-decelerate
    /// glide, like a slide's morph.
    static let handoffDuration: TimeInterval = 0.56
    /// The cover's page fades while the mark is still on its way, so the
    /// greeting's text is there before the mark lands.
    static let handoffFadeDelay: TimeInterval = 0.08
    static let handoffFadeDuration: TimeInterval = 0.36
    /// The wordmark leaves first, before the mark has gone far.
    static let handoffTitleDuration: TimeInterval = 0.18
    /// The page under the cover draws its first frames before the glide
    /// starts: a cold Pilot page took the main thread for most of the
    /// glide, which then landed in one jump.
    static let handoffSettle: TimeInterval = 0.15
}

/// The launch cover's hand-off to Pilot: the empty conversation reports
/// where its greeting's mark is, and the cover moves its own mark there
/// before it lifts, so the two read as one mark. Without a greeting on
/// screen (the ledger tabs, the intro before a model is set) the cover
/// leaves as it always did.
@MainActor
enum LedgerLaunchHandoff {
    /// While the cover's mark is in flight the greeting hides its own, so
    /// the page fading in under it never shows two of them. The cover lifts
    /// in the same frame this clears, with its mark exactly on the
    /// greeting's.
    @MainActor @Observable
    final class Flight {
        var landing = false
    }

    static let flight = Flight()

    struct Motion: Equatable {
        var offset: CGSize
        var scale: CGFloat
    }

    /// The greeting's mark in global coordinates, while the empty
    /// conversation is on screen; nil otherwise.
    static var greetingMark: CGRect?

    static func motion(from mark: CGRect?) -> Motion? {
        guard let mark, let target = greetingMark, mark.width > 0, target.width > 0 else { return nil }
        return Motion(offset: CGSize(width: target.midX - mark.midX, height: target.midY - mark.midY),
                      scale: target.width / mark.width)
    }
}

/// Only the foreground presentation clock drives the decorative transition.
/// Behind the system authentication sheet the brand rests fully drawn. When the
/// scene returns it stays settled and leaves at once: replaying the entrance after
/// Face ID redrew the mark from nothing and held the ledger back by the whole fold.
struct LedgerLaunchView: View {
    /// Taking over from the privacy cover, over a page already drawn.
    private let settled: Bool
    let contentReady: Bool
    /// The privacy or startup cover is up below this one, with the same
    /// brand. The launch cover outlasts it rather than fading onto it, so it
    /// is always the one that lifts last and can land 豆豆 on the greeting:
    /// leaving first handed the lift to the still cover, which only fades.
    var coverPending = false
    /// The ledger opens on a page with 豆豆's greeting (Pilot, or the
    /// welcome before the first ledger). Its mark reports where it is only
    /// once that page has laid out, a beat after the content is ready, so
    /// the cover waits for it rather than leaving without a hand-off.
    var expectsGreeting = false
    /// The cover starts to fade: the page shows from here on, so it has to
    /// take touches from here on too.
    var onLeaving: () -> Void = {}
    let onFinished: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var foldFinished: Bool
    @State private var holdFinished: Bool
    @State private var fading = false
    @State private var startedAt: Date?
    /// Where the brand's mark is on screen, for the hand-off to Pilot.
    @State private var markFrame: CGRect?
    /// The mark's move onto the greeting's mark, and the title fading, while
    /// the launch lands on Pilot.
    @State private var handoff: LedgerLaunchHandoff.Motion?

    /// `settled` starts on the still brand with no entrance: the privacy
    /// cover's lift, which takes over from that cover's identical picture.
    init(settled: Bool = false, contentReady: Bool, coverPending: Bool = false,
         expectsGreeting: Bool = false, onLeaving: @escaping () -> Void = {},
         onFinished: @escaping () -> Void) {
        self.settled = settled
        self.contentReady = contentReady
        self.coverPending = coverPending
        self.expectsGreeting = expectsGreeting
        self.onLeaving = onLeaving
        self.onFinished = onFinished
        _foldFinished = State(initialValue: settled)
        _holdFinished = State(initialValue: settled)
        _startedAt = State(initialValue: settled ? .distantPast : nil)
    }

    var body: some View {
        ZStack {
            // In a hand-off only the page fades; the mark stays solid until
            // it sits on the greeting's. Otherwise the cover fades as one.
            BalancedPalette.page.ignoresSafeArea()
                .opacity(fading && handoff != nil ? 0 : 1)
            // Tick only while the fold is actually moving. Unpaused, the
            // timeline re-rendered 60 times a second for as long as the view
            // stayed up, including behind Face ID while the scene was inactive.
            TimelineView(.animation(minimumInterval: 1.0 / 60.0,
                                    paused: reduceMotion || scenePhase != .active || foldFinished)) { timeline in
                let elapsed = startedAt.map { max(0, timeline.date.timeIntervalSince($0)) } ?? 0
                let linear = min(elapsed / LedgerLaunchTiming.foldDuration, 1)
                LedgerLaunchBrand(progress: reduceMotion || scenePhase != .active || foldFinished ? 1 : linear,
                                  motion: handoff,
                                  onMarkFrame: { markFrame = $0 })
            }
        }
        .opacity(fading && handoff == nil ? 0 : 1)
        // A hand-off moves the mark instead; zooming the whole cover would
        // pull it off the greeting's mark.
        .scaleEffect(fading && !reduceMotion && handoff == nil ? 1.04 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // Never leave the greeting's own mark hidden behind a cover that
        // went away mid-glide.
        .onDisappear { LedgerLaunchHandoff.flight.landing = false }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            var reset = Transaction()
            reset.disablesAnimations = true
            if startedAt != nil {
                // Interrupted (Face ID, passcode, app switcher): the startup cover
                // below shows the same settled brand until the ledger is ready.
                withTransaction(reset) {
                    foldFinished = true
                    holdFinished = true
                }
                return
            }
            withTransaction(reset) {
                fading = false
                foldFinished = false
                holdFinished = false
                startedAt = Date()
            }
            do {
                if !reduceMotion { try await Task.sleep(for: .seconds(LedgerLaunchTiming.foldDuration)) }
                try Task.checkCancellation()
                foldFinished = true
                if !reduceMotion {
                    try await Task.sleep(for: .seconds(LedgerLaunchTiming.exitStartsAt - LedgerLaunchTiming.foldDuration))
                }
                try Task.checkCancellation()
                holdFinished = true
            } catch { }
        }
        // Keyed on the active scene too, so a finish held back behind the
        // authentication sheet runs again once the scene is active.
        .task(id: FinishKey(canFinish: canFinish, active: scenePhase == .active)) {
            guard canFinish else { return }
            // Set once the page under the cover takes touches.
            var leaving = false
            do {
                // Behind Face ID the content is revealed while the scene is
                // still inactive. With Pilot's greeting under the cover,
                // hold the settled brand until the sheet has gone and glide
                // onto it then; cutting away here made 豆豆 jump.
                if scenePhase != .active, !reduceMotion,
                   expectsGreeting || LedgerLaunchHandoff.greetingMark != nil { return }
                if scenePhase == .active, !reduceMotion, expectsGreeting {
                    for _ in 0..<6 where LedgerLaunchHandoff.greetingMark == nil {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                }
                // Landing on Pilot: after a beat for the page to draw, the
                // mark glides onto the greeting's own mark while the title
                // goes and the page fades in under it, so the page is there
                // when the cover lifts.
                if !reduceMotion, scenePhase == .active, let motion = LedgerLaunchHandoff.motion(from: markFrame) {
                    let duration = LedgerLaunchTiming.handoffDuration
                    if !settled {
                        try await Task.sleep(for: .seconds(LedgerLaunchTiming.handoffSettle))
                        try Task.checkCancellation()
                    }
                    var hide = Transaction()
                    hide.disablesAnimations = true
                    withTransaction(hide) {
                        LedgerLaunchHandoff.flight.landing = true
                        onLeaving()
                    }
                    leaving = true
                    withAnimation(.timingCurve(0.65, 0, 0.25, 1, duration: duration)) { handoff = motion }
                    withAnimation(.easeOut(duration: LedgerLaunchTiming.handoffFadeDuration)
                        .delay(LedgerLaunchTiming.handoffFadeDelay)) { fading = true }
                    // A tap during the glide can leave the page: without a
                    // greeting to land on, the mark would hang over the next one.
                    let landsAt = ContinuousClock.now + .seconds(duration)
                    while ContinuousClock.now < landsAt, LedgerLaunchHandoff.greetingMark != nil {
                        try await Task.sleep(for: .milliseconds(16))
                    }
                    try Task.checkCancellation()
                    lift()
                    return
                }
                let duration = reduceMotion ? LedgerLaunchTiming.reducedMotionDuration : LedgerLaunchTiming.exitDuration
                onLeaving()
                leaving = true
                withAnimation(reduceMotion ? .linear(duration: duration) : .easeIn(duration: duration)) {
                    fading = true
                }
                try await Task.sleep(for: .seconds(duration))
                try Task.checkCancellation()
                onFinished()
            } catch {
                // Before the exit, keep the shield until an active presentation
                // can finish. During it the page is already in use (a tap that
                // opened another ledger, say), and a restart would only hold the
                // mark over it; the privacy cover shields by itself.
                if leaving { lift() }
            }
        }
    }

    private func lift() {
        var hide = Transaction()
        hide.disablesAnimations = true
        withTransaction(hide) {
            LedgerLaunchHandoff.flight.landing = false
            onFinished()
        }
    }

    private struct FinishKey: Equatable {
        var canFinish: Bool
        var active: Bool
    }

    private var canFinish: Bool {
        // Content that authentication revealed behind its dismissing sheet does
        // not wait for the active scene; the interrupted fold leaves at once.
        if contentReady, scenePhase != .active { return startedAt != nil }
        return scenePhase == .active && foldFinished && (reduceMotion || contentReady || (holdFinished && !coverPending))
    }
}

/// Shared with the privacy shield so returning from the app switcher never
/// resurrects the previous brand or plays another entrance animation.
/// `progress` is the linear launch clock; each stage eases its own slice so
/// the default of 1 always renders the settled brand.
struct LedgerLaunchBrand: View {
    var progress: CGFloat = 1
    /// The hand-off to Pilot's greeting, while it runs.
    var motion: LedgerLaunchHandoff.Motion? = nil
    /// Reports the mark's frame on screen.
    var onMarkFrame: ((CGRect) -> Void)? = nil

    var body: some View {
        let title = LedgerLaunchCurve.easeOut(LedgerLaunchCurve.slice(progress, 0.5, 0.9))
        let rule = LedgerLaunchCurve.easeOut(LedgerLaunchCurve.slice(progress, 0.65, 1))
        // 豆豆 lands: crouch, hop, squash, the sprout springs, a blink.
        // It starts and ends as the storyboard's still picture, and stands
        // where the storyboard draws it: 24pt above the screen's centre,
        // whatever the safe area. The wordmark hangs below it without moving
        // it; centring the two as one stack put 豆豆 lower than the system
        // launch screen, which jumped as the cover took over.
        LedgerMascotEntrance(progress: progress)
            .frame(width: 96, height: 96)
            .overlay(alignment: .top) {
                VStack(spacing: 10) {
                    Text("BeanPilot")
                        .font(.system(size: LedgerType.title, weight: .semibold, design: .monospaced))
                        .foregroundStyle(BalancedPalette.ink)
                        .opacity(title)
                        .offset(y: 8 * (1 - title))
                    Capsule()
                        .fill(BalancedPalette.ink)
                        .frame(width: 28 * rule, height: 2)
                        .frame(width: 28, height: 2)
                }
                .fixedSize()
                .offset(y: 96 + 24)
                .opacity(motion == nil ? 1 : 0)
                .offset(y: motion == nil ? 0 : 6)
                .animation(.easeOut(duration: LedgerLaunchTiming.handoffTitleDuration), value: motion == nil)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                onMarkFrame?(frame)
            }
            .scaleEffect(motion?.scale ?? 1)
            .offset(motion?.offset ?? .zero)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(y: -24)
            .ignoresSafeArea()
    }
}

enum LedgerLaunchCurve {
    static func slice(_ value: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
        min(max((value - start) / (end - start), 0), 1)
    }

    static func easeOut(_ t: CGFloat) -> CGFloat { 1 - pow(1 - t, 3) }

    /// Back-out with a small overshoot, settling exactly on 1.
    static func backOut(_ t: CGFloat) -> CGFloat {
        let c1: CGFloat = 1.6
        let c3 = c1 + 1
        return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
    }
}
