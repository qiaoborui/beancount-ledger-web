import Charts
import SwiftUI
import UIKit

// Shared layout, motion and legacy view helpers. Colours come from
// `BalancedPalette` (BalancedDesignSystem.swift).
enum LedgerSpacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
}

/// Balanced's geometry has four radii total: 3px for controls (`.btn`,
/// `.seg-inline`, `.searchbar` — the dedicated Balanced components hardcode
/// this directly), 2px for square indicators (`.toggle`, `.imp .box`), and 0
/// for everything else. `LedgerRadius` predates that scale and is referenced
/// broadly by legacy cards/tiles that are "everything else", so it now
/// resolves to 0 across the board.
enum LedgerRadius {
    static let xs: CGFloat = 0
    static let sm: CGFloat = 0
    static let md: CGFloat = 0
    static let lg: CGFloat = 0
    static let pill: CGFloat = 0
}

enum LedgerLayout {
    static let pageTopInset: CGFloat = 8
    static let rowVerticalInset: CGFloat = 6
    static let transactionVerticalInset: CGFloat = 10
    static let sidebarWidth: CGFloat = 208
    static let regularContentWidth: CGFloat = 1120
    /// The widest a reading page's text runs on an iPad or a Mac, so a name
    /// and its amount stay within one glance (`ledgerReadableWidth`).
    static let readableContentWidth: CGFloat = 760
    /// From this content width the overview sets its sections in two columns.
    static let twoColumnMinWidth: CGFloat = 960
    static let regularPagePadding: CGFloat = 24
    static let compactTabBarClearance: CGFloat = 24
}

/// Ambient motion runs for people and stops for machines. A repeating Core
/// Animation never lets the app report idle, so XCUITest interactions time out
/// waiting for quiescence. Every UI-test fixture argument in this target follows
/// a `--safe-`/`--local-` prefix, so the prefix itself is the gate — a new
/// fixture is covered without anyone having to remember to add it here.
enum LedgerMotion {
    static let allowsAmbientMotion = !ProcessInfo.processInfo.arguments.contains {
        $0.hasPrefix("--safe-") || $0.hasPrefix("--local-")
    }

    /// Startup reveal timings, kept in one place so the cover's entrance and the
    /// app's reveal stay paired if either is retuned.
    enum Cover {
        static let revealDuration: TimeInterval = 0.45
        static let breathDuration: TimeInterval = 1.9
        static let exitDuration: TimeInterval = 0.32
        static let exitScale: CGFloat = 1.06
    }

    // One vocabulary of curves so the same kind of change moves the same way on
    // every screen. Apply them through `withLedgerAnimation` / `ledgerAnimation`,
    // which drop the animation under Reduce Motion.

    /// A figure or row changing in place: rolling digits, totals, list rows.
    static let value = Animation.snappy(duration: 0.32)
    /// Keypad typing. Shorter than `value` so fast input never queues rolls.
    static let entry = Animation.snappy(duration: 0.2)
    /// Flipping a choice that reshapes the form (entry kind, split mode).
    static let toggle = Animation.spring(response: 0.25, dampingFraction: 0.8)
    /// Moving the selection along one segmented row: tabs, ranges, sort orders.
    static let segment = Animation.easeOut(duration: 0.18)
    /// Highlighting one item of a chart or grid without changing the layout.
    static let selection = Animation.easeInOut(duration: 0.15)
    /// Inline expand/collapse and swapping one editor mode for another.
    static let disclose = Animation.easeInOut(duration: 0.2)
    /// A row of the assistant's list opening or folding. The list gives the
    /// cell its new height in the same frame, so the content has to be nearly
    /// in place from the first frames: an ease-in curve leaves the grown row
    /// empty for a moment and reads as a twitch.
    static let expand = Animation.snappy(duration: 0.2)
    /// Button press-down scale.
    static let press = Animation.spring(response: 0.22, dampingFraction: 0.65)
    /// Amounts showing or hiding behind the privacy mask.
    static let privacy = Animation.easeOut(duration: 0.16)
    /// Moving between the stages of one flow (import: parse → review → done).
    static let stage = Animation.snappy(duration: 0.3)
    /// A chart's plot drawing in on first appearance.
    static let reveal = Animation.smooth(duration: 0.55)

    // Springs for the assistant's controls, from the d3motion presets
    // (response = 2π/√stiffness, damping fraction = damping/(2√stiffness)).
    /// A control landing in a new state: the send button, a pill settling.
    static let settle = Animation.spring(response: 0.38, dampingFraction: 0.66)
    /// A panel or row changing size or place.
    static let soft = Animation.spring(response: 0.39, dampingFraction: 0.74)
    /// A small control appearing, with one slight overshoot.
    static let pop = Animation.spring(response: 0.30, dampingFraction: 0.58)
    /// One state of a label or icon giving way to another. Always a
    /// cross-fade, never a hard swap.
    static let swap = Animation.smooth(duration: 0.25)

    /// Stage content rises into place and leaves by fading, so the outgoing
    /// stage never slides against the incoming one.
    static var stageTransition: AnyTransition {
        .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity)
    }

    /// `nil` under Reduce Motion, so the change lands in one frame.
    @MainActor
    static func resolved(_ animation: Animation,
                         reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled) -> Animation? {
        reduceMotion ? nil : animation
    }
}

/// `withAnimation` for action closures, which cannot read the environment.
@MainActor
func withLedgerAnimation<Result>(_ animation: Animation, _ body: () throws -> Result) rethrows -> Result {
    try withAnimation(LedgerMotion.resolved(animation), body)
}

private struct LedgerAnimationModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: Value

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

/// A slow breathing of opacity for something still being made. Stays still
/// under Reduce Motion and in UI test runs (`LedgerMotion.allowsAmbientMotion`),
/// where a repeating animation would keep the app from ever going idle.
private struct LedgerPulseModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false
    let low: Double

    func body(content: Content) -> some View {
        content
            .opacity(dimmed ? low : 1)
            .onAppear {
                guard !reduceMotion, LedgerMotion.allowsAmbientMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dimmed = true }
            }
    }
}

/// Rolling digits for a figure that can change in place, plus the privacy
/// fade. Reduce Motion swaps the roll for an instant cross-fade.
private struct LedgerRollingAmountModifier: ViewModifier {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let minorUnits: Int

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(minorUnits)))
            .animation(reduceMotion ? nil : LedgerMotion.privacy, value: session.amountsVisible)
            .animation(reduceMotion ? nil : LedgerMotion.value, value: minorUnits)
    }
}

/// Which charts on one screen already drew in. Screens that rebuild their
/// charts on every reload (the analysis pages swap cached and loaded content,
/// the account trend swaps in a loading row) keep one of these above the
/// rebuild, so the reveal plays once per screen rather than once per rebuild.
@MainActor
final class LedgerChartRevealMemory {
    private var revealed: Set<String> = []

    func hasRevealed(_ id: String) -> Bool { revealed.contains(id) }
    func markRevealed(_ id: String) { revealed.insert(id) }
}

private struct LedgerChartRevealMemoryKey: EnvironmentKey {
    static let defaultValue: LedgerChartRevealMemory? = nil
}

extension EnvironmentValues {
    var ledgerChartRevealMemory: LedgerChartRevealMemory? {
        get { self[LedgerChartRevealMemoryKey.self] }
        set { self[LedgerChartRevealMemoryKey.self] = newValue }
    }
}

/// Draws a chart's plot area in from the leading edge on first appearance.
/// Without a memory in the environment that is once per view lifetime; with
/// one, once per `id` for the screen holding it. Range changes on a chart that
/// stays mounted keep their own morph. Only the plot is masked, never the axis
/// labels, which mask with the amounts.
private struct LedgerChartRevealModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ledgerChartRevealMemory) private var memory
    @State private var revealed = false
    let id: String

    func body(content: Content) -> some View {
        // A rebuilt chart whose reveal already played starts fully drawn. The
        // chart that plays it marks the memory in the same update that starts
        // the animation, so its own mask still animates from zero.
        let drawn = revealed || reduceMotion || memory?.hasRevealed(id) == true
        content
            .chartPlotStyle { plot in
                plot.mask(alignment: .leading) {
                    Rectangle().scaleEffect(x: drawn ? 1 : 0, anchor: .leading)
                }
            }
            .onAppear {
                guard !revealed else { return }
                if memory?.hasRevealed(id) == true {
                    revealed = true
                    return
                }
                memory?.markRevealed(id)
                withAnimation(reduceMotion ? nil : LedgerMotion.reveal) { revealed = true }
            }
    }
}

extension View {
    /// `.animation(_:value:)` that stands down under Reduce Motion.
    func ledgerAnimation<Value: Equatable>(_ animation: Animation, value: Value) -> some View {
        modifier(LedgerAnimationModifier(animation: animation, value: value))
    }

    /// Breathes down to `low` opacity and back while on screen.
    func ledgerPulse(low: Double) -> some View {
        modifier(LedgerPulseModifier(low: low))
    }

    func ledgerRollingAmount(_ minorUnits: Int) -> some View {
        modifier(LedgerRollingAmountModifier(minorUnits: minorUnits))
    }

    /// `id` names the chart within its screen's `LedgerChartRevealMemory`.
    func ledgerChartReveal(_ id: String) -> some View {
        modifier(LedgerChartRevealModifier(id: id))
    }
}

/// Drives a repeating Core Animation. The cover holds its motion for the whole
/// ledger load, which on a 100k-transaction ledger is exactly when the main
/// thread is busiest — so this is deliberately not a `TimelineView`, which would
/// re-render SwiftUI every frame. Core Animation runs this on the render server
/// and the app's own thread stays free for the load.
struct LedgerAmbientMotion<Content: View>: View {
    /// One full cycle, in seconds. The content's own shaping function is written
    /// to meet itself at the wrap, so the repeat has no visible seam.
    let duration: TimeInterval
    /// `true` runs out and back in one cycle (the mark's breath); `false` runs one
    /// way and restarts (the waiting dots, which rank the driver into a pulse).
    var autoreverses = true
    /// Handed the driver's 0…1 value, or `nil` when motion is off — so the content
    /// picks its own resting state instead of being stranded mid-motion.
    @ViewBuilder let content: (Double?) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = 0

    private var animates: Bool { !reduceMotion && LedgerMotion.allowsAmbientMotion }

    var body: some View {
        content(animates ? Double(phase) : nil)
            .onAppear {
                guard animates, phase == 0 else { return }
                withAnimation(
                    .easeInOut(duration: duration).repeatForever(autoreverses: autoreverses)
                ) {
                    phase = 1
                }
            }
    }
}

struct LedgerBrandMark: View {
    var size: CGFloat = 40
    /// The privacy cover lets the mark breathe; ordinary chrome keeps it still.
    var breathes = false

    var body: some View {
        if breathes {
            LedgerAmbientMotion(duration: LedgerMotion.Cover.breathDuration) { phase in
                mark(scale: 1 + 0.04 * (phase ?? 0))
            }
        } else {
            mark(scale: 1)
        }
    }

    private func mark(scale: CGFloat) -> some View {
        Image(systemName: "waveform.path.ecg")
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(BalancedPalette.onFill)
            .frame(width: size, height: size)
            .background(BalancedPalette.fill)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .scaleEffect(scale)
            .accessibilityHidden(true)
    }
}

extension Color {
    fileprivate static func dynamic(light: UInt, dark: UInt) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// Shared page chrome; the application shell owns the navigation stack.
private struct LedgerNavigation: ViewModifier {
    let title: String
    let isRoot: Bool
    let showsTimeRange: Bool
    let showsSync: Bool
    let readableWidth: CGFloat?

    func body(content: Content) -> some View {
        content.terminalPageChrome(title, isRoot: isRoot, showsTimeRange: showsTimeRange, showsSync: showsSync,
                                   readableWidth: readableWidth)
    }

}

extension View {
    func ledgerNavigation(_ title: String, isRoot: Bool = true, showsTimeRange: Bool = false, showsSync: Bool = true,
                          readableWidth: CGFloat? = LedgerLayout.readableContentWidth) -> some View {
        modifier(LedgerNavigation(title: title, isRoot: isRoot, showsTimeRange: showsTimeRange, showsSync: showsSync,
                                  readableWidth: readableWidth))
    }

    /// Reading surfaces use compact ruled lists in the shared terminal palette.
    func ledgerReadingList() -> some View {
        listStyle(.plain)
            .listSectionSpacing(8)
            .contentMargins(.top, LedgerLayout.pageTopInset, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
    }
}

/// Scoped search for pickers; the app shell owns the global search tab.
private struct LedgerSearch: ViewModifier {
    @Binding var text: String
    let prompt: String

    func body(content: Content) -> some View {
        content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
    }
}

private struct LedgerFloatingActionSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .ledgerGlassDock(margin: 0)
            .padding(.horizontal, LedgerSpacing.md)
            .padding(.vertical, LedgerSpacing.sm)
    }
}

extension View {
    func ledgerSearch(text: Binding<String>, prompt: String) -> some View {
        modifier(LedgerSearch(text: text, prompt: prompt))
    }

    func ledgerFloatingActionSurface() -> some View {
        modifier(LedgerFloatingActionSurface())
    }

    @ViewBuilder
    func ledgerAdaptiveTabBar() -> some View {
        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
    }
}

private struct LedgerAdaptivePageWidth: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content
            .frame(
                maxWidth: horizontalSizeClass == .regular ? LedgerLayout.regularContentWidth : .infinity,
                alignment: .top
            )
            .padding(.horizontal, horizontalSizeClass == .regular ? LedgerLayout.regularPagePadding : 0)
            .frame(maxWidth: .infinity, alignment: .top)
    }
}

private struct LedgerReadableContentWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    /// The width a page's content runs at under `ledgerReadableWidth`, on an
    /// iPad or a Mac; nil on an iPhone and outside such a page.
    var ledgerReadableContentWidth: CGFloat? {
        get { self[LedgerReadableContentWidthKey.self] }
        set { self[LedgerReadableContentWidthKey.self] = newValue }
    }
}

/// Centres a page's content in a column at most `maxWidth` wide on an iPad
/// or a Mac, without narrowing the page itself: the spare width becomes
/// horizontal safe area, so a List's row grounds, separators and swipe
/// actions and a ScrollView's indicators still reach the window's edges
/// while the rows' text and amounts sit within the column. An iPhone (any
/// orientation) and a page narrower than `maxWidth` are left as they were.
/// The width is read from the modified view's own frame, which the safe
/// area padding does not change, so the margin never feeds back into it.
private struct LedgerReadableWidth: ViewModifier {
    let maxWidth: CGFloat?
    @State private var width: CGFloat = 0

    private var applies: Bool { maxWidth != nil && UIDevice.current.userInterfaceIdiom != .phone }

    private var margin: CGFloat {
        guard applies, let maxWidth, width > maxWidth else { return 0 }
        return ((width - maxWidth) / 2).rounded(.down)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.ledgerReadableContentWidth, applies && width > 0 ? width - margin * 2 : nil)
            .safeAreaPadding(.horizontal, margin)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

extension View {
    func ledgerAdaptivePageWidth() -> some View {
        modifier(LedgerAdaptivePageWidth())
    }

    /// See `LedgerReadableWidth`. Page chrome applies it to every reading
    /// page; nil leaves the page full width.
    func ledgerReadableWidth(_ maxWidth: CGFloat? = LedgerLayout.readableContentWidth) -> some View {
        modifier(LedgerReadableWidth(maxWidth: maxWidth))
    }

    /// Also hands the sheet the app's session: on a Mac (Catalyst, macOS 27)
    /// a sheet presented from the shell came up without the environment
    /// object and crashed on first read.
    @ViewBuilder func ledgerPrivacyProtectedSheet() -> some View {
        if let session = LedgerSheetSession.current {
            modifier(LedgerPrivacyProtectedSheet()).environmentObject(session)
        } else {
            modifier(LedgerPrivacyProtectedSheet())
        }
    }
}

/// The app's session, for sheets (`ledgerPrivacyProtectedSheet`). Set once at
/// launch on the main thread.
@MainActor
enum LedgerSheetSession {
    static weak var current: LedgerSession?
}

/// A plain List section whose heading is a row on a Mac, so it scrolls away
/// with its rows instead of pinning. Mac Catalyst drew the top scroll edge
/// effect down to the lowest section header on screen, not only under a
/// pinned one, and on a tall window that washed out every row above it
/// (流水's first days under a white haze). iPhone and iPad keep the pinned
/// header. List row modifiers on the section reach the heading row too.
struct LedgerScrollingSection<Content: View, Header: View>: View {
    private let content: Content
    private let header: Header

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.content = content()
        self.header = header()
    }

    var body: some View {
        #if targetEnvironment(macCatalyst)
        Section {
            header
                .textCase(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowSeparator(.hidden)
                .accessibilityAddTraits(.isHeader)
            content
        }
        #else
        Section {
            content
        } header: {
            header
        }
        #endif
    }
}

extension LedgerWideLayout {
    /// The device is an iPhone: every wide layout stays off there, whatever
    /// the width (see `LedgerWideLayout`).
    @MainActor static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
}

/// Two columns of report sections side by side once the readable column is
/// at least `LedgerWideLayout.twoColumnMinWidth` wide (an iPad or a Mac),
/// otherwise the leading content above the trailing content, exactly as a
/// single column would stack them. The columns align at the top and keep
/// their own heights, so neither stretches to meet the other.
struct LedgerWideColumns<Leading: View, Trailing: View>: View {
    @Environment(\.ledgerReadableContentWidth) private var contentWidth
    var spacing: CGFloat = 32
    private let leading: Leading
    private let trailing: Trailing

    init(spacing: CGFloat = 32, @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.spacing = spacing
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        if LedgerWideLayout.columns(contentWidth: contentWidth, isPhone: LedgerWideLayout.isPhone) == 2 {
            HStack(alignment: .top, spacing: spacing) {
                VStack(alignment: .leading, spacing: 0) { leading }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 0) { trailing }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                leading
                trailing
            }
        }
    }
}

private struct LedgerPrivacyProtectedSheet: ViewModifier {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        ZStack {
            content
                .accessibilityHidden(session.presentsPrivacyCover(sceneIsActive: scenePhase == .active))
                .allowsHitTesting(!session.presentsPrivacyCover(sceneIsActive: scenePhase == .active))
            if session.presentsPrivacyCover(sceneIsActive: scenePhase == .active) {
                PrivacyCover()
                    .zIndex(1)
            }
        }
        // Esc closes the sheet from a Mac's or an iPad's keyboard.
        .ledgerEscapeClosesSheet()
    }
}

struct LedgerToolbarButton<Label: View>: View {
    let action: () -> Void
    let accessibilityLabel: String
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            label
                .font(.body.weight(.medium))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Balanced has one grouping device — a sunken well, square corners, no
/// border, no shadow. Cards are the thing this design language is defined
/// against; `cornerRadius` is accepted for call-site compatibility and ignored.
struct LedgerPanel<Content: View>: View {
    var cornerRadius: CGFloat = 0
    @ViewBuilder let content: Content

    var body: some View {
        content.background(BalancedPalette.sunken)
    }
}

struct LedgerCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 0
    var padding: CGFloat = LedgerSpacing.lg

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(BalancedPalette.sunken)
    }
}

extension View {
    func ledgerCard(cornerRadius: CGFloat = LedgerRadius.md, padding: CGFloat = LedgerSpacing.lg) -> some View {
        modifier(LedgerCardModifier(cornerRadius: cornerRadius, padding: padding))
    }
}

struct SectionHeading: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(.subheadline, design: .default, weight: .semibold))
                .tracking(-0.15)
                .foregroundStyle(BalancedPalette.ink)
            Spacer()
            if let detail {
                Text(detail)
                    .font(.system(.caption2, design: .default, weight: .medium).monospacedDigit())
                    .foregroundStyle(BalancedPalette.secondary)
            }
        }
    }
}

struct AmountLabel: View {
    @EnvironmentObject private var session: LedgerSession

    let minorUnits: Int
    let currency: String
    var prefix = ""
    /// Plex Sans 450 ("Text") — proportional with tabular figures. Balanced
    /// reserves mono for account paths and beancount source only.
    var font: Font = BalancedWeight.text.font(size: 15, relativeTo: .subheadline)
    var color: Color = BalancedPalette.ink
    var displayMode: MoneyText.DisplayMode = .adaptive
    var showSign = false

    var body: some View {
        amountText
            .font(font).monospacedDigit()
            .foregroundStyle(color)
            .ledgerRollingAmount(minorUnits)
            .accessibilityLabel(
                session.amountsVisible
                    ? prefix + MoneyText.format(minorUnits: minorUnits, currency: currency, showSign: showSign)
                    : prefix.isEmpty ? String(localized: "金额已隐藏") : prefix + String(localized: "金额已隐藏")
            )
    }

    @ViewBuilder
    private var amountText: some View {
        if session.amountsVisible {
            switch displayMode {
            case .full:
                Text(prefix + MoneyText.format(minorUnits: minorUnits, currency: currency, showSign: showSign))
                    .fixedSize(horizontal: true, vertical: false)
            case .compact:
                Text(prefix + MoneyText.formatCompact(minorUnits: minorUnits, currency: currency, showSign: showSign))
                    .fixedSize(horizontal: true, vertical: false)
            case .adaptive:
                ViewThatFits(in: .horizontal) {
                    Text(prefix + MoneyText.format(minorUnits: minorUnits, currency: currency, showSign: showSign))
                        .fixedSize(horizontal: true, vertical: false)
                    Text(prefix + MoneyText.formatCompact(minorUnits: minorUnits, currency: currency, showSign: showSign))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
            }
        } else {
            Text(prefix + "••••••")
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

enum LedgerStatusStyle {
    case pending
    case confirmed
    case failure

    var color: Color {
        switch self {
        case .pending: BalancedPalette.ink
        case .confirmed: BalancedPalette.income
        case .failure: BalancedPalette.expense
        }
    }

    var systemImage: String {
        switch self {
        case .pending: "clock.arrow.circlepath"
        case .confirmed: "checkmark.circle.fill"
        case .failure: "exclamationmark.triangle.fill"
        }
    }
}

struct StatusBanner: View {
    let message: String
    var style: LedgerStatusStyle = .failure
    /// `nil` for a transient notice that goes away on its own and must not
    /// take touches from the page under it: without a button it can be
    /// `allowsHitTesting(false)` and still look like a banner.
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: LedgerSpacing.sm) {
            Image(systemName: style.systemImage)
                .font(.system(.subheadline, design: .default))
                .foregroundStyle(style.color)
            Text(message)
                .font(.system(.caption, design: .default))
                .foregroundStyle(BalancedPalette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(.caption2, design: .default, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .foregroundStyle(BalancedPalette.secondary)
                .accessibilityLabel("关闭提示")
            }
        }
        .padding(LedgerSpacing.md)
        .background(BalancedPalette.sunken)
        .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous)
                .stroke(style.color.opacity(0.42), lineWidth: 1)
        }
        .onChange(of: message, initial: true) { _, newMessage in
            UIAccessibility.post(notification: .announcement, argument: newMessage)
        }
    }
}

enum LedgerFeedback {
    @MainActor static func light() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred()
    }

    @MainActor static func medium() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred()
    }

    @MainActor static func selection() {
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
    }

    @MainActor static func error() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.error)
    }

    @MainActor static func success() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
    }

    @MainActor static func warning() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.warning)
    }
}

struct PressScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var pressedScale: CGFloat = 0.95
    var enablesHaptic: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(
                reduceMotion ? nil : LedgerMotion.press,
                value: configuration.isPressed
            )
            .onChange(of: configuration.isPressed) { _, isPressed in
                if isPressed && enablesHaptic && !reduceMotion {
                    LedgerFeedback.light()
                }
            }
    }
}

struct PrimaryButtonLabel: View {
    let title: String
    let loading: Bool

    var body: some View {
        Text(title)
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .padding(.horizontal, 16)
            .opacity(loading ? 0 : 1)
            .overlay { if loading { ProgressView().tint(BalancedPalette.onFill) } }
            .accessibilityLabel(title)
            .accessibilityValue(loading ? "处理中" : "")
        .foregroundStyle(BalancedPalette.onFill)
        .frame(maxWidth: .infinity, minHeight: 48)
        .background(BalancedPalette.fill)
        .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.md, style: .continuous))
    }
}

struct LedgerStorageSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LocalLedgerStorageView()
                .toolbar { ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                } }
        }
    }
}

struct PrivacyToolbarButton: View {
    @EnvironmentObject private var session: LedgerSession

    var body: some View {
        LedgerToolbarButton(
            action: {
                LedgerFeedback.selection()
                session.toggleAmounts()
            },
            accessibilityLabel: session.amountsVisible ? String(localized: "隐藏金额") : String(localized: "显示金额")
        ) {
            Image(systemName: session.amountsVisible ? "eye.slash" : "eye")
        }
    }
}

struct EmptyLedgerState: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        ContentUnavailableView(title, systemImage: icon, description: Text(detail))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BalancedPalette.page)
    }
}

struct LedgerAccountChoice: Identifiable, Equatable {
    let account: String
    let label: String
    let group: String
    let active: Bool

    var id: String { account }
}

struct LedgerAccountPicker: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let accounts: [LedgerAccountChoice]
    @Binding var selection: String

    @State private var query = ""
    @State private var showingAddAccount = false
    @State private var showingAddCategory = false

    private var isCategoryPicker: Bool {
        title.contains("分类") || title.localizedCaseInsensitiveContains("category")
    }

    private var isIncomeCategory: Bool {
        title.contains("收入") || title.localizedCaseInsensitiveContains("income")
    }

    private var filteredAccounts: [LedgerAccountChoice] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return accounts }
        return accounts.filter {
            $0.label.localizedCaseInsensitiveContains(trimmed)
                || $0.account.localizedCaseInsensitiveContains(trimmed)
                || $0.group.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        List(filteredAccounts) { choice in
            Button {
                selection = choice.account
                dismiss()
            } label: {
                // `.row` with `.acct`: human label over the mono path, a plain
                // checkmark for the current value. No tinted icon tile, no
                // filled checkmark — Balanced has no accent colour, and a
                // colour disc would spend chroma on something with no direction.
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(choice.label)
                                .balancedFont(size: 15, weight: .text)
                                .foregroundStyle(BalancedPalette.ink)
                            if !choice.active {
                                // `.tag` — a word with a rule under it, not a pill.
                                Text("已停用")
                                    .balancedFont(size: 12)
                                    .foregroundStyle(BalancedPalette.meta)
                                    .padding(.bottom, 2)
                                    .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 1) }
                            }
                        }
                        Text(choice.account)
                            .balancedMono(size: 11.5)
                            .foregroundStyle(BalancedPalette.meta)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if choice.account == selection {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(BalancedPalette.ink)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(BalancedPalette.page)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
            .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 1).padding(.leading, 20) }
        }
        .listStyle(.plain)
        .listRowSpacing(0)
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .ledgerSearch(text: $query, prompt: isCategoryPicker ? String(localized: "搜索分类名称或路径") : String(localized: "搜索账户名称或路径"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if isCategoryPicker {
                        Button {
                            showingAddCategory = true
                        } label: {
                            Label(isIncomeCategory ? "新建收入分类" : "新建支出分类", systemImage: "tag")
                        }
                        Button {
                            showingAddAccount = true
                        } label: {
                            Label("新建账户", systemImage: "building.columns")
                        }
                    } else {
                        Button {
                            showingAddAccount = true
                        } label: {
                            Label("新建账户", systemImage: "building.columns")
                        }
                        Button {
                            showingAddCategory = true
                        } label: {
                            Label("新建分类", systemImage: "tag")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(isCategoryPicker ? "新建分类" : "新建账户或分类")
            }
        }
        .sheet(isPresented: $showingAddAccount) {
            AddAccountView()
                .ledgerPrivacyProtectedSheet()
        }
        .sheet(isPresented: $showingAddCategory) {
            AddCategoryView(initialKind: isIncomeCategory ? .income : .expense)
                .ledgerPrivacyProtectedSheet()
        }
        .overlay {
            if filteredAccounts.isEmpty {
                EmptyLedgerState(
                    icon: "magnifyingglass",
                    title: isCategoryPicker ? String(localized: "没有匹配的分类") : String(localized: "没有匹配的账户"),
                    detail: isCategoryPicker ? String(localized: "尝试搜索分类中文名称或完整路径。") : String(localized: "尝试搜索账户中文名称或完整路径。")
                )
            }
        }
    }
}
