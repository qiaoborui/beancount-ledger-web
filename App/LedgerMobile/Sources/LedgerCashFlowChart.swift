import SwiftUI
import UIKit

// The balance line and the point that runs along it. The line is drawn once and
// again only when the span or the figures change; a finger on it moves nothing
// but `LedgerCashFlowPointer`.

extension LedgerCashFlowViewport {
    typealias Values = AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>>

    /// Room over the line for the names, and under it for the shade to fade.
    private static let top: CGFloat = 26, bottom: CGFloat = 6

    var values: Values {
        get { Values(AnimatablePair(first, last), AnimatablePair(low, high)) }
        set {
            first = newValue.first.first
            last = newValue.first.second
            low = newValue.second.first
            high = newValue.second.second
        }
    }

    func point(_ day: Double, _ balance: Double, in size: CGSize) -> CGPoint {
        let height = size.height - Self.top - Self.bottom
        return CGPoint(x: size.width * CGFloat((day - first) / max(1, last - first)),
                       y: Self.top + height * CGFloat(1 - (balance - low) / max(1, high - low)))
    }

    func day(at place: CGFloat, width: CGFloat) -> Double {
        first + Double(place / max(1, width)) * (last - first)
    }
}

/// A stretch of the curve, open or closed down to `base`.
private struct LedgerCashFlowLine: Shape {
    enum Base { case none, bottom, balance(Double) }

    let curve: LedgerCashFlowCurve
    let days: ClosedRange<Int>
    var viewport: LedgerCashFlowViewport
    var base = Base.none

    var animatableData: LedgerCashFlowViewport.Values {
        get { viewport.values }
        set { viewport.values = newValue }
    }

    func path(in rect: CGRect) -> Path {
        // No more of it than is in view.
        let from = max(days.lowerBound, Int(viewport.first.rounded(.down))), to = min(days.upperBound, Int(viewport.last.rounded(.up)))
        guard from < to, curve.first <= from, to <= curve.last else { return Path() }
        let place = { (day: Double, balance: Double) in viewport.point(day, balance, in: rect.size) }
        return Path { path in
            path.move(to: place(Double(from), curve.values[from - curve.first]))
            for day in from..<to {
                let index = day - curve.first, start = Double(day)
                path.addCurve(to: place(start + 1, curve.values[index + 1]),
                              control1: place(start + 1 / 3, curve.values[index] + curve.slopes[index] / 3),
                              control2: place(start + 2 / 3, curve.values[index + 1] - curve.slopes[index + 1] / 3))
            }
            let floor: CGFloat
            switch base {
            case .none: return
            case .bottom: floor = rect.maxY
            case .balance(let balance): floor = place(0, balance).y
            }
            path.addLine(to: CGPoint(x: place(Double(to), 0).x, y: floor))
            path.addLine(to: CGPoint(x: place(Double(from), 0).x, y: floor))
            path.closeSubpath()
        }
    }
}

/// Everything over a balance, or under it.
private struct LedgerCashFlowSide: Shape {
    let balance: Double
    let over: Bool
    var viewport: LedgerCashFlowViewport

    var animatableData: LedgerCashFlowViewport.Values {
        get { viewport.values }
        set { viewport.values = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let edge = min(rect.maxY, max(rect.minY, viewport.point(0, balance, in: rect.size).y))
        return Path(over ? CGRect(x: 0, y: 0, width: rect.width, height: edge)
                         : CGRect(x: 0, y: edge, width: rect.width, height: rect.height - edge))
    }
}

/// Puts a view on the curve, or on a balance, and keeps it there while either
/// the day or the viewport is on its way.
private struct LedgerCashFlowPlace: ViewModifier, @MainActor Animatable {
    var day: Double
    var viewport: LedgerCashFlowViewport
    let size: CGSize
    /// Nil to stay at the top.
    let height: (Double) -> Double?

    var animatableData: AnimatablePair<Double, LedgerCashFlowViewport.Values> {
        get { AnimatablePair(day, viewport.values) }
        set {
            day = newValue.first
            viewport.values = newValue.second
        }
    }

    func body(content: Content) -> some View {
        let balance = height(day)
        let point = viewport.point(day, balance ?? 0, in: size)
        content.offset(x: point.x, y: balance == nil ? 0 : point.y)
    }
}

/// The balance: solid for the days that were, dotted for the ones to come, and
/// red under the line.
struct LedgerCashFlowChart: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let screen: LedgerCashFlowScreen
    let visible: Bool
    let cursor: LedgerCashFlowCursor
    @State private var drawn = false

    private var forecast: LedgerCashFlowForecast { screen.forecast }
    private var viewport: LedgerCashFlowViewport { screen.viewport }
    private var floor: Double { Double(forecast.floor) }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    lines.mask(alignment: .leading) {
                        Rectangle().scaleEffect(x: drawn || reduceMotion ? 1 : 0, anchor: .leading)
                    }
                    names(proxy.size)
                    LedgerCashFlowPointer(screen: screen, size: proxy.size, cursor: cursor)
                }
                .ledgerAnimation(LedgerMotion.reveal, value: viewport)
            }
            .frame(height: 200)
            dates
        }
        .privacySensitive()
        .onAppear {
            guard !drawn else { return }
            withLedgerAnimation(LedgerMotion.reveal) { drawn = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("余额走势")
        .modifier(LedgerCashFlowSpoken(screen: screen, visible: visible, cursor: cursor))
        .accessibilityIdentifier("cash-flow-chart")
    }

    private var lines: some View {
        let past = LedgerCashFlowLine(curve: screen.curve, days: screen.curve.first...0, viewport: viewport)
        let coming = LedgerCashFlowLine(curve: screen.curve, days: 0...screen.curve.last, viewport: viewport)
        let dots = StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round, dash: [1.5, 5.2])
        return ZStack {
            LedgerCashFlowLine(curve: screen.curve, days: screen.curve.first...screen.curve.last, viewport: viewport, base: .bottom)
                .fill(LinearGradient(colors: [BalancedPalette.ink.opacity(0.14), BalancedPalette.ink.opacity(0)],
                                     startPoint: .top, endPoint: .bottom))
            LedgerCashFlowLine(curve: screen.curve, days: 0...screen.curve.last, viewport: viewport, base: .balance(floor))
                .fill(BalancedPalette.expense.opacity(0.18))
                .clipShape(LedgerCashFlowSide(balance: floor, over: false, viewport: viewport))
            past.stroke(BalancedPalette.chartAccent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
            coming.stroke(BalancedPalette.chartAccent, style: dots)
                .clipShape(LedgerCashFlowSide(balance: floor, over: true, viewport: viewport))
            coming.stroke(BalancedPalette.expense, style: dots)
                .clipShape(LedgerCashFlowSide(balance: floor, over: false, viewport: viewport))
        }
        .clipped()
    }

    @ViewBuilder private func names(_ size: CGSize) -> some View {
        if let line = forecast.line {
            Rectangle().fill(BalancedPalette.expense.opacity(0.5)).frame(width: size.width, height: 1)
                .overlay(alignment: .topTrailing) {
                    Text("安全线 \(LedgerCashFlowText.figure(line, currency: forecast.currency, visible: visible))")
                        .balancedFont(size: LedgerType.tiny).monospacedDigit().foregroundStyle(BalancedPalette.expense)
                        .fixedSize()
                        .padding(.trailing, LedgerSpace.page)
                        .offset(y: 3)
                }
                .modifier(LedgerCashFlowPlace(day: viewport.first, viewport: viewport, size: size) { _ in Double(line) })
        }
        ForEach(screen.tags) { tag in
            Text(tag.name).balancedFont(size: LedgerType.tiny, weight: .semibold).foregroundStyle(BalancedPalette.income)
                .lineLimit(1)
                .frame(width: 72)
                .frame(width: 0, height: 0)
                .offset(y: -14)
                .modifier(LedgerCashFlowPlace(day: Double(tag.offset), viewport: viewport, size: size) { _ in Double(tag.balance) })
                .opacity(drawn || reduceMotion ? 1 : 0)
                .transition(.opacity)
        }
        Circle().fill(BalancedPalette.page)
            .overlay { Circle().strokeBorder(BalancedPalette.ink, lineWidth: 2) }
            .frame(width: 9, height: 9)
            .frame(width: 0, height: 0)
            .modifier(LedgerCashFlowPlace(day: 0, viewport: viewport, size: size) { screen.curve.value(at: $0) })
    }

    /// 今天 under its dot, then the middle and the last day.
    private var dates: some View {
        let last = forecast.days.count - 1
        return GeometryReader { proxy in
            let place = { (day: Int) in viewport.point(Double(day), 0, in: proxy.size).x }
            ZStack(alignment: .topLeading) {
                Text("今天").balancedFont(size: LedgerType.tiny, weight: .semibold).foregroundStyle(BalancedPalette.ink).position(x: place(0), y: 7)
                Text(LedgerEventText.monthDay(forecast.days[last / 2].date)).position(x: place(last / 2), y: 7)
                Text(LedgerEventText.monthDay(forecast.days[last].date)).frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, LedgerSpace.page)
            }
        }
        .balancedFont(size: LedgerType.tiny).monospacedDigit().foregroundStyle(BalancedPalette.meta)
        .lineLimit(1)
        .frame(height: 14)
    }
}

/// The value of the chart for VoiceOver, which steps through the days.
private struct LedgerCashFlowSpoken: ViewModifier {
    let screen: LedgerCashFlowScreen
    let visible: Bool
    @ObservedObject var cursor: LedgerCashFlowCursor

    func body(content: Content) -> some View {
        let forecast = screen.forecast
        let day = cursor.day.flatMap(forecast.day) ?? forecast.lowest
        content
            .accessibilityValue(LedgerCashFlowText.title(day, isLowest: cursor.day == nil) + " "
                + LedgerCashFlowText.figure(day.balance, currency: forecast.currency, visible: visible))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 1 : -1
                cursor.pick(min(Int(screen.viewport.last), max(Int(screen.viewport.first), (cursor.day ?? 0) + step)), in: screen)
            }
            .accessibilityAction(named: "看全部") { cursor.rest() }
    }
}

// MARK: - Pointer

/// The day being looked at. Only what shows it observes this, not the page.
@MainActor
final class LedgerCashFlowCursor: ObservableObject {
    /// Days from today; nil shows the lowest day and the whole span.
    @Published private(set) var day: Int?
    private var leaving: Task<Void, Never>?
    private let haptic = UISelectionFeedbackGenerator()

    func touch() {
        leaving?.cancel()
        haptic.prepare()
    }

    /// Ticks on the days something comes in or goes out.
    func pick(_ next: Int, in screen: LedgerCashFlowScreen) {
        leaving?.cancel()
        guard next != day else { return }
        let crossed = day.map { min($0, next)...max($0, next) } ?? next...next
        let from = day
        day = next
        if screen.groups.contains(where: { crossed.contains($0.id) && $0.id != from }) {
            haptic.selectionChanged()
            haptic.prepare()
        }
    }

    /// The finger is off: a moment to read, then back to the whole span.
    func leave() {
        leaving?.cancel()
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.rest()
        }
    }

    func rest() {
        leaving?.cancel()
        if day != nil { day = nil }
    }
}

private struct LedgerCashFlowPointer: View {
    let screen: LedgerCashFlowScreen
    let size: CGSize
    @ObservedObject var cursor: LedgerCashFlowCursor
    /// Where the finger is, between days too.
    @State private var finger: Double?

    private var place: Double { finger ?? Double(cursor.day ?? screen.forecast.lowest.offset) }

    var body: some View {
        let curve = screen.curve, viewport = screen.viewport
        let isShort = curve.value(at: place.rounded()) < Double(screen.forecast.floor)
        ZStack(alignment: .topLeading) {
            Rectangle().fill(BalancedPalette.edge)
                .frame(width: 1, height: size.height)
                .opacity(cursor.day == nil ? 0 : 1)
                .modifier(LedgerCashFlowPlace(day: place, viewport: viewport, size: size) { _ in nil })
            Circle().fill(isShort ? BalancedPalette.expense : BalancedPalette.ink)
                .overlay { Circle().strokeBorder(BalancedPalette.page, lineWidth: 3) }
                .frame(width: 15, height: 15)
                .background {
                    Circle().fill(BalancedPalette.ink.opacity(0.1)).frame(width: 34, height: 34).scaleEffect(finger == nil ? 0.4 : 1)
                }
                .frame(width: 0, height: 0)
                .modifier(LedgerCashFlowPlace(day: place, viewport: viewport, size: size) { curve.value(at: $0) })
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        // With the line while it draws out to another span, whatever the day does.
        .ledgerAnimation(LedgerMotion.reveal, value: viewport)
        // Close behind the finger, and a spring when it jumps or comes to rest.
        .ledgerAnimation(finger == nil ? LedgerMotion.soft : .interactiveSpring(response: 0.14, dampingFraction: 0.9), value: place)
        .ledgerAnimation(LedgerMotion.disclose, value: cursor.day == nil)
        .overlay {
            LedgerCashFlowTouch { touch in
                switch touch {
                case .down: cursor.touch()
                case .at(let x, let held):
                    let day = min(viewport.last, max(viewport.first, viewport.day(at: x, width: size.width)))
                    finger = held ? day : nil
                    cursor.pick(Int(day.rounded()), in: screen)
                    if !held { cursor.leave() }
                case .up:
                    finger = nil
                    cursor.leave()
                }
            }
        }
        .onDisappear { finger = nil }
    }
}

/// Sideways drags, holds and taps. A drag up or down stays the page's, and one
/// from the leading edge stays the way back.
private struct LedgerCashFlowTouch: UIViewRepresentable {
    enum Touch { case down, at(CGFloat, held: Bool), up }

    let act: @MainActor (Touch) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(act) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.accessibilityElementsHidden = true
        let coordinator = context.coordinator
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.moved(_:)))
        pan.maximumNumberOfTouches = 1
        let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.moved(_:)))
        hold.minimumPressDuration = 0.2
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        for recognizer in [pan, hold, tap] {
            recognizer.delegate = coordinator
            view.addGestureRecognizer(recognizer)
        }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.act = act }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var act: @MainActor (Touch) -> Void

        init(_ act: @escaping @MainActor (Touch) -> Void) { self.act = act }

        @objc func moved(_ recognizer: UIGestureRecognizer) {
            switch recognizer.state {
            case .began:
                act(.down)
                act(.at(recognizer.location(in: recognizer.view).x, held: true))
            case .changed: act(.at(recognizer.location(in: recognizer.view).x, held: true))
            case .ended, .cancelled, .failed: act(.up)
            default: break
            }
        }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            act(.at(recognizer.location(in: recognizer.view).x, held: false))
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = touch.window else { return true }
            return touch.location(in: window).x > 24
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }

        /// The page's own scroll and the swipe back wait until this drag is
        /// known not to be sideways, which is as soon as it moves.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            recognizer is UIPanGestureRecognizer && other is UIPanGestureRecognizer && other.view !== recognizer.view
        }
    }
}
