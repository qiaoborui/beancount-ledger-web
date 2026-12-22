import SwiftUI

/// Cards tell the companion a chip was touched, so 豆豆 can react to every tap
/// without the cards knowing about it.
private struct LedgerOnboardingPokeKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var ledgerOnboardingPoke: @MainActor @Sendable () -> Void {
        get { self[LedgerOnboardingPokeKey.self] }
        set { self[LedgerOnboardingPokeKey.self] = newValue }
    }
}

/// 豆豆 at the top of AI 开账, centred between the bar's two buttons like a
/// contact in a chat: a round badge with the character peeking over its rim and a
/// small pill under it that says what it is doing.
///
/// The badge is the status light. A ring turns round it while the model thinks or
/// a tool runs, a ripple spreads from it when a step lands or the plan is whole,
/// and the ring goes red when something fails. The pill carries a matching glyph.
/// Every chip tap, and a tap on the badge, makes 豆豆 squash and hop.
struct LedgerOnboardingCompanion: View {
    var mood: LedgerMascotState
    var caption: String
    /// Counts taps; every change is one small hop.
    var pokes: Int
    /// Smaller while the keyboard is up, so the thread keeps its room.
    var compact = false
    var onTap: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ripples = 0

    private var diameter: CGFloat { compact ? 46 : 68 }

    var body: some View {
        VStack(spacing: -3) {
            Button(action: onTap) { badge }
                .buttonStyle(.plain)
                .animation(.spring(duration: 0.4, bounce: 0.3), value: compact)
            pill
        }
        .frame(maxWidth: .infinity)
        .animation(.spring(duration: 0.38, bounce: 0.25), value: caption)
        .onChange(of: mood) { _, now in if now == .success { ripples += 1 } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
        .accessibilityIdentifier("ai-onboarding-companion")
    }

    // MARK: Badge

    private var badge: some View {
        ZStack {
            ripple
            ring
            Circle()
                .fill(RadialGradient(colors: [warm, BalancedPalette.page], center: .init(x: 0.5, y: 0.42),
                                     startRadius: 2, endRadius: diameter * 0.62))
                .overlay(Circle().stroke(BalancedPalette.rule.opacity(0.7), lineWidth: 0.5))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 10, y: 4)
            // The whole bean sits inside the rim, clear of the pill under it.
            LedgerMascotView(state: mood, size: diameter * 1.02)
                .keyframeAnimator(initialValue: Hop(), trigger: pokes) { view, hop in
                    view.scaleEffect(x: hop.sx, y: hop.sy, anchor: .bottom)
                        .offset(y: hop.y)
                        .rotationEffect(.degrees(hop.tilt), anchor: .bottom)
                } keyframes: { _ in
                    KeyframeTrack(\.y) {
                        CubicKeyframe(0, duration: 0.04)
                        SpringKeyframe(-8, duration: 0.14, spring: .snappy)
                        SpringKeyframe(0, duration: 0.34, spring: .bouncy)
                    }
                    KeyframeTrack(\.sx) {
                        CubicKeyframe(1.08, duration: 0.07)
                        CubicKeyframe(0.94, duration: 0.14)
                        SpringKeyframe(1, duration: 0.32, spring: .bouncy)
                    }
                    KeyframeTrack(\.sy) {
                        CubicKeyframe(0.9, duration: 0.07)
                        CubicKeyframe(1.07, duration: 0.14)
                        SpringKeyframe(1, duration: 0.32, spring: .bouncy)
                    }
                    KeyframeTrack(\.tilt) {
                        CubicKeyframe(0, duration: 0.04)
                        CubicKeyframe(pokes.isMultiple(of: 2) ? -6 : 6, duration: 0.14)
                        SpringKeyframe(0, duration: 0.34, spring: .bouncy)
                    }
                }
                .offset(y: -diameter * 0.02)
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
    }

    /// A warm glow at the badge's heart, the bean's own cream.
    private var warm: Color {
        colorScheme == .dark ? Color(.sRGB, red: 0.32, green: 0.25, blue: 0.18, opacity: 1)
                             : Color(.sRGB, red: 1.0, green: 0.93, blue: 0.82, opacity: 1)
    }

    /// The status ring: an arc turning round the badge while it works, a thin
    /// red circle on failure, nothing when it is simply listening.
    @ViewBuilder private var ring: some View {
        let working = mood == .thinking || mood == .tool
        ZStack {
            if working, !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let angle = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2 * 360
                    Circle().trim(from: 0, to: 0.3)
                        .stroke(AngularGradient(colors: [BalancedPalette.ink.opacity(0), BalancedPalette.ink.opacity(0.55)],
                                                center: .center, startAngle: .degrees(0), endAngle: .degrees(108)),
                                style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                        .rotationEffect(.degrees(angle))
                }
            } else if working {
                Circle().stroke(BalancedPalette.ink.opacity(0.25), lineWidth: 1.5)
            }
            Circle().stroke(BalancedPalette.expense.opacity(0.65), lineWidth: 1.6)
                .opacity(mood == .error ? 1 : 0)
        }
        .padding(-5)
        .opacity(mood == .idle || mood == .success ? 0 : 1)
        .animation(.easeOut(duration: 0.25), value: mood)
    }

    /// One ring spreading and fading each time a step lands.
    private var ripple: some View {
        Circle()
            .stroke(BalancedPalette.income.opacity(0.55), lineWidth: 2)
            .keyframeAnimator(initialValue: Ripple(), trigger: ripples) { view, ripple in
                view.scaleEffect(ripple.scale).opacity(ripple.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    CubicKeyframe(1, duration: 0.01)
                    CubicKeyframe(1.38, duration: 0.7)
                }
                KeyframeTrack(\.opacity) {
                    CubicKeyframe(0.9, duration: 0.01)
                    CubicKeyframe(0, duration: 0.7)
                }
            }
            .allowsHitTesting(false)
    }

    // MARK: Pill

    private var pill: some View {
        HStack(spacing: 5) {
            glyph
            Text(caption)
                .balancedFont(size: LedgerType.note)
                .foregroundStyle(BalancedPalette.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 28)
        .background(Capsule().fill(BalancedPalette.page))
        .overlay(Capsule().stroke(BalancedPalette.rule.opacity(0.8), lineWidth: 0.5))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.3 : 0.07), radius: 6, y: 2)
        .id(caption)
        .transition(.asymmetric(insertion: .scale(scale: 0.8, anchor: .top).combined(with: .opacity), removal: .opacity))
    }

    @ViewBuilder private var glyph: some View {
        switch mood {
        case .thinking, .tool:
            Image(systemName: "circle.fill").font(.system(size: 6))
                .foregroundStyle(BalancedPalette.meta)
                .symbolEffect(.pulse, options: .repeating)
        case .success:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 12))
                .foregroundStyle(BalancedPalette.income)
                .symbolEffect(.bounce, value: ripples)
        case .error:
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12))
                .foregroundStyle(BalancedPalette.expense)
        case .idle:
            EmptyView()
        }
    }

    private struct Hop {
        var y: CGFloat = 0
        var sx: CGFloat = 1
        var sy: CGFloat = 1
        var tilt: Double = 0
    }

    private struct Ripple {
        var scale: CGFloat = 1
        var opacity: Double = 0
    }
}

extension LedgerOnboardingConversation {
    /// What the companion says when nothing else is going on: a word for the
    /// card on screen, or a nudge to talk.
    func idleCaption(canCreate: Bool) -> String {
        if let card = pendingCard {
            switch card.kind {
            case .accounts: return String(localized: "点一点就行，缺的稍后补")
            case .balances: return String(localized: "大概数就行，不确定留空")
            case .categories: return String(localized: "不要的点掉，缺的补上")
            case .storage: return String(localized: "存哪都行，之后能改")
            case .imports: return String(localized: "导入规则我来帮你备好")
            }
        }
        if pendingAsk != nil { return String(localized: "选一个，或者直接告诉我") }
        return canCreate ? String(localized: "没问题的话就建账吧") : String(localized: "也可以直接跟我说")
    }
}
