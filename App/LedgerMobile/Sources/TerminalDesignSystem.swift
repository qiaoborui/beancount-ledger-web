import SwiftUI

/// Proportional Plex Sans with tabular figures — Balanced reserves mono for
/// account paths and beancount source only, never amounts.
struct TerminalAmount: View {
    @EnvironmentObject private var session: LedgerSession
    let minorUnits: Int
    let currency: String
    var color: Color = BalancedPalette.ink
    var size: CGFloat = LedgerType.body
    var prefix: String = ""
    var showsCurrency = false

    var body: some View {
        Text(session.amountsVisible ? prefix + MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: showsCurrency).replacingOccurrences(of: "-", with: "−") : "••••••")
            .font(BalancedWeight.medium.font(size: size, relativeTo: .body))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.35)
            .accessibilityLabel(session.amountsVisible ? prefix + MoneyText.format(minorUnits: minorUnits, currency: currency) : String(localized: "金额已隐藏"))
    }
}

struct TerminalRule: View {
    var body: some View { Rectangle().fill(BalancedPalette.rule).frame(height: 1) }
}

struct TerminalDateRangeButton: View {
    @EnvironmentObject private var session: LedgerSession

    /// A month of this year goes by its month alone.
    private var shown: String {
        let range = session.selectedRange
        if range.preset == .custom { return String(localized: "自定义") }
        let start = range.start.split(separator: "-").compactMap { Int($0) }
        if range.preset == .month, start.count == 3, start[0] == LedgerDateRange.calendar.component(.year, from: session.now) {
            return LedgerDateLabel.month(number: start[1])
        }
        return range.displayTitle
    }

    var body: some View {
        Button { session.presentRangePicker() } label: {
            HStack(spacing: 5) {
                Text(shown).balancedFont(size: LedgerType.body)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(BalancedPalette.ink)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(session.isRangeLoading || session.isValuationCurrencyLoading)
        .accessibilityIdentifier("navigation-time-range")
        .accessibilityLabel("选择时间范围，当前为\(session.selectedRange.displayTitle)")
    }
}

/// Under the bar of every root page while the open ledger is read-only:
/// which plugins did not run, and what that means for the figures.
struct LedgerReadOnlyNotice: View {
    @EnvironmentObject private var session: LedgerSession

    var body: some View {
        if let notice = session.readOnlyNotice {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "lock")
                    .font(.system(size: LedgerType.note))
                    .accessibilityHidden(true)
                Text(notice)
                    .balancedFont(size: LedgerType.note)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(BalancedPalette.secondary)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("ledger-read-only-notice")
        }
    }
}

struct TerminalPageChrome: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Set inside Pilot's drawer card: the page draws its own bar in a
    /// regular width too, since the system bar would not move with the card.
    @Environment(\.ledgerChromeDrawsOwnBar) private var drawsOwnBar
    private var systemBar: Bool { horizontalSizeClass == .regular && !drawsOwnBar && !inWindowToolbar }
    #if targetEnvironment(macCatalyst)
    @ObservedObject private var sidebar = LedgerSidebarCommand.shared
    #endif
    @State private var macPlacement = LedgerMacWindowPlacement.unknown
    @State private var macStoragePresented = false
    var isRoot = true
    @EnvironmentObject private var session: LedgerSession
    let title: String
    let compactTitle: String?
    var actions: AnyView? = nil
    var showsTimeRange = false
    var showsSync = true
    /// The bar draws no title. Only Pilot asks for this: its conversation
    /// names itself in the history sheet, and the page is a chat, so the bar
    /// carries two round buttons instead of a heading. Off by default, so
    /// every other page keeps the same title and the same bar.
    var showsTitle = true
    /// The bar's leading control when there is no title.
    var leadingActions: AnyView? = nil
    /// A title of the page's own centred in a bar without the page title
    /// (`showsTitle` false), as FlowDown centres a conversation's name
    /// between its two buttons.
    var centerTitle: AnyView? = nil
    /// The content column's widest on an iPad or a Mac (`ledgerReadableWidth`);
    /// nil keeps the page full width.
    var readableWidth: CGFloat? = LedgerLayout.readableContentWidth
    /// `actions` as the Mac window toolbar's buttons. A page with actions but
    /// none of these keeps them in a slim row over its content there.
    var macActions: [LedgerMacToolbarButton]? = nil

    /// On a Mac a root page in the window's split view puts its title and
    /// controls in the window's toolbar and draws no bar of its own
    /// (`LedgerMacWindowToolbar.swift`). Pilot (no title) does that itself.
    private var inWindowToolbar: Bool {
        #if targetEnvironment(macCatalyst)
        showsTitle && !drawsOwnBar && LedgerMacTitlebar.pageUsesWindowToolbar(
            isRoot: isRoot, sizeClass: horizontalSizeClass, sidebarAvailable: sidebar.available, placement: macPlacement)
        #else
        false
        #endif
    }

    /// What the window's toolbar shows for this page: its title (hidden
    /// while the app hides what is in it), the period, the sync status and
    /// the page's own buttons, in the order the bar has them.
    private var macPage: LedgerMacToolbarPage? {
        guard inWindowToolbar else { return nil }
        let session = self.session
        var buttons: [LedgerMacToolbarButton] = []
        if showsTimeRange {
            let range = session.selectedRange
            let shown = range.preset == .custom ? String(localized: "自定义") : range.displayTitle
            buttons.append(LedgerMacToolbarButton(
                id: "range", symbol: "calendar", label: String(localized: "选择时间范围，当前为\(range.displayTitle)"),
                action: { session.presentRangePicker() }, title: shown + " ▾",
                enabled: !session.isRangeLoading && !session.isValuationCurrencyLoading))
        }
        if showsSyncButton {
            if session.isLocal {
                let presentation = TerminalSyncButton.presentation(session)
                let presented = $macStoragePresented
                buttons.append(LedgerMacToolbarButton(
                    id: "sync", symbol: TerminalSyncButton.symbol(presentation.indicator), label: presentation.title,
                    action: { presented.wrappedValue = true }))
            } else {
                buttons.append(LedgerMacToolbarButton(
                    id: "sync", symbol: "arrow.clockwise", label: String(localized: "刷新账本"),
                    action: { Task { await session.refresh() } }, enabled: session.phase == .ready))
            }
        }
        buttons += macActions ?? []
        return LedgerMacToolbarPage(title: session.privacyShielded ? nil : compactTitle ?? title, buttons: buttons)
    }

    /// Under the window's toolbar: a little room above the content, and the
    /// page's actions in a slim row when it has no toolbar buttons for them.
    @ViewBuilder private var windowToolbarStrip: some View {
        if macActions == nil, let actions {
            HStack(spacing: 8) {
                Spacer(minLength: 4)
                actions
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
        } else {
            Color.clear.frame(height: 8)
        }
    }

    private var titleLabel: some View {
        Text(compactTitle ?? title)
            .accessibilityLabel(title)
            .balancedFont(size: isRoot ? LedgerType.title : LedgerType.body, weight: .semibold, relativeTo: isRoot ? .title2 : .body)
            .foregroundStyle(BalancedPalette.ink)
            .lineLimit(1)
    }

    private var showsSyncButton: Bool { showsSync && (!session.isLocal || session.hasLocalRemoteSync) }
    private var hasTrailingControls: Bool { showsTimeRange || showsSyncButton || actions != nil }

    @ViewBuilder private var trailingControls: some View {
        if showsTimeRange { TerminalDateRangeButton().fixedSize(horizontal: true, vertical: false) }
        if showsSyncButton {
            TerminalSyncButton()
        }
        actions
    }

    private var hasIconControls: Bool { showsSyncButton || actions != nil }

    /// On iOS 26 the period control is its own glass capsule and the status
    /// and action icons share a second one, the way the system groups
    /// adjacent toolbar items; earlier systems keep them bare.
    @ViewBuilder private var trailingCluster: some View {
        if LedgerGlass.isAvailable {
            if hasTrailingControls {
                LedgerGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        if showsTimeRange {
                            TerminalDateRangeButton().fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 8)
                                .frame(height: LedgerGlass.controlHeight)
                                .ledgerGlassControl()
                        }
                        if hasIconControls {
                            HStack(spacing: 0) {
                                if showsSyncButton { TerminalSyncButton() }
                                actions
                            }
                            .padding(.horizontal, 2)
                            .frame(height: LedgerGlass.controlHeight)
                            .ledgerGlassControl()
                        }
                    }
                }
            } else {
                // BalancedPushedBarLayout places exactly three subviews.
                Color.clear.frame(width: 0, height: 0)
            }
        } else {
            HStack(spacing: 8) { trailingControls }
        }
    }

    /// iOS 26: a centred chevron in a glass circle, like the system back
    /// button. Earlier: a bare chevron whose hit box is pulled 8pt left.
    @ViewBuilder private var backButton: some View {
        if LedgerGlass.isAvailable {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 18, weight: .medium))
                    .frame(width: LedgerGlass.controlHeight, height: LedgerGlass.controlHeight)
                    .contentShape(Circle())
            }.buttonStyle(.plain).foregroundStyle(BalancedPalette.ink)
                .ledgerGlassControl()
                .accessibilityLabel("返回上一页")
        } else {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 18))
                    .frame(width: 44, height: 44, alignment: .leading)
                    .padding(.leading, 8)
            }.buttonStyle(.plain).foregroundStyle(BalancedPalette.ink)
                .accessibilityLabel("返回上一页")
                .padding(.leading, -8)
        }
    }

    func body(content: Content) -> some View {
        content
            .ledgerReadableWidth(readableWidth)
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .navigationTitle(showsTitle ? title : "")
            .navigationBarTitleDisplayMode(.inline)
            .background {
                if !isRoot && !systemBar {
                    TerminalBackGestureBridge().frame(width: 0, height: 0)
                }
            }
            .toolbar(systemBar ? .visible : .hidden, for: .navigationBar)
            .ledgerMacWindowToolbar(macPage, placement: $macPlacement)
            .sheet(isPresented: $macStoragePresented) {
                LedgerStorageSheet().ledgerPrivacyProtectedSheet()
            }
            .toolbar {
                if systemBar {
                    if !showsTitle, let leadingActions {
                        ToolbarItem(placement: .topBarLeading) { leadingActions }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 8) {
                            if showsTimeRange { TerminalDateRangeButton() }
                            if showsSync && (!session.isLocal || session.hasLocalRemoteSync) { TerminalSyncButton() }
                            actions
                        }
                    }
                }
            }
            .ledgerSoftTopEdge()
            // Inside the bar below, so it sits right under it.
            .ledgerGlassTopBar { if isRoot { LedgerReadOnlyNotice() } }
            .ledgerGlassTopBar {
                if inWindowToolbar {
                    windowToolbarStrip
                } else if !systemBar {
                    // `.appbar` (styles.css): `padding: 4px var(--pad) 10px`
                    // with `--pad: 20px`, so a root title sits at x=20. `.back`
                    // is a 44×44 hit target with `margin-left: -8px`, pulling
                    // its box left so the chevron glyph still lands near
                    // x=20. A pushed page (d11/d12/d15) centers its title
                    // between the chevron and the trailing actions instead of
                    // setting it left-aligned next to the chevron.
                    Group {
                        if !showsTitle {
                            HStack(spacing: 8) {
                                if !isRoot { backButton }
                                leadingActions
                                Spacer(minLength: 4)
                                trailingCluster
                            }
                            .overlay {
                                if let centerTitle {
                                    BalancedPushedBarLayout(spacing: 8) {
                                        Color.clear.frame(width: 44, height: 1)
                                        centerTitle
                                        Color.clear.frame(width: 96, height: 1)
                                    }
                                }
                            }
                        } else if isRoot {
                            HStack(spacing: 8) {
                                titleLabel
                                Spacer(minLength: 4)
                                trailingCluster
                            }
                        } else {
                            BalancedPushedBarLayout(spacing: 8) {
                                backButton
                                titleLabel
                                trailingCluster.fixedSize()
                            }
                        }
                    }
                    // A bar without a title keeps the reference's 16pt edge on
                    // either side; a root page's title starts on the content's 20pt.
                    .padding(.leading, showsTitle && isRoot || !LedgerGlass.isAvailable && showsTitle ? 20 : 16)
                    .padding(.trailing, !showsTitle || LedgerGlass.isAvailable ? 16 : 20)
                    .frame(height: 52)
                }
            }
    }
}

/// Pushed-page bar: back button, title, trailing controls. The title is
/// centred across the whole bar (d11/d12/d15) but never drawn under either
/// side — when the trailing cluster is wider than the back button, it moves
/// toward the gap between them, and truncates once that gap is too small.
private struct BalancedPushedBarLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: proposal.width ?? 0, height: proposal.height ?? height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let leading = subviews[0].sizeThatFits(.unspecified)
        let trailing = subviews[2].sizeThatFits(.unspecified)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(leading))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(trailing))
        let minX = bounds.minX + leading.width + spacing
        let maxX = bounds.maxX - trailing.width - spacing
        let available = max(0, maxX - minX)
        let width = min(subviews[1].sizeThatFits(ProposedViewSize(width: available, height: bounds.height)).width, available)
        let x = min(max(bounds.midX - width / 2, minX), maxX - width)
        subviews[1].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}

/// A custom compact header must not disable UINavigationController's edge-swipe pop.
/// Scope the delegate to the visible destination and restore UIKit's delegate on exit.
struct TerminalBackGestureBridge: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.installIfVisible() }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.restore() }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private struct OriginalGesture {
            weak var recognizer: UIGestureRecognizer?
            weak var delegate: UIGestureRecognizerDelegate?
            var enabled: Bool
        }
        private var originals: [OriginalGesture] = []
        private var isVisible = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isVisible = true
            installIfVisible()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            installIfVisible()
        }

        func installIfVisible() {
            guard isVisible, let navigationController else { return }
            var recognizers = [navigationController.interactivePopGestureRecognizer].compactMap { $0 }
            // iOS 26+ also routes back swipes through the content-area recognizer.
            if #available(iOS 26.0, *), let content = navigationController.interactiveContentPopGestureRecognizer {
                recognizers.append(content)
            }
            for recognizer in recognizers where recognizer.delegate !== self {
                originals.append(OriginalGesture(recognizer: recognizer, delegate: recognizer.delegate, enabled: recognizer.isEnabled))
                recognizer.delegate = self
                recognizer.isEnabled = true
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            isVisible = false
            restore()
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigationController,
                  navigationController.viewControllers.count > 1,
                  navigationController.transitionCoordinator == nil else { return false }
            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: pan.view)
                let direction: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
                return velocity.x * direction > abs(velocity.y)
            }
            return true
        }

        func restore() {
            for original in originals.reversed() {
                guard let recognizer = original.recognizer, recognizer.delegate === self else { continue }
                recognizer.delegate = original.delegate
                recognizer.isEnabled = original.enabled
            }
            originals.removeAll()
        }
    }

}

private struct LedgerBarlessPushKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The page was pushed from one that hides the system navigation bar
    /// (Pilot, 更多).
    var ledgerBarlessPush: Bool {
        get { self[LedgerBarlessPushKey.self] }
        set { self[LedgerBarlessPushKey.self] = newValue }
    }
}

/// The bar of a page that is pushed from both kinds of page: from one
/// without the system bar it draws the app's glass bar too, and from one
/// with it, the system bar. A back swipe between a page that hides the
/// system bar and one that shows it slides the bar in and out under the
/// finger and shifts the page beneath it, which is what made those swipes
/// feel stuck.
private struct LedgerSubpageChrome: ViewModifier {
    let title: String
    let dark: Bool
    let actions: AnyView?
    @Environment(\.ledgerBarlessPush) private var barless

    func body(content: Content) -> some View {
        if barless {
            content
                .terminalPageChrome(title, isRoot: false, showsSync: false, actions: actions, readableWidth: nil)
                .environment(\.colorScheme, dark ? .dark : colorSchemeOutside)
        } else {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarColorScheme(dark ? .dark : nil, for: .navigationBar)
                .toolbar {
                    if let actions { ToolbarItem(placement: .primaryAction) { actions } }
                }
        }
    }

    @Environment(\.colorScheme) private var colorSchemeOutside
}

extension View {
    /// See `LedgerSubpageChrome`. `dark` keeps the bar dark in either mode,
    /// for a page that is dark itself.
    func ledgerSubpageChrome(_ title: String, dark: Bool = false, actions: AnyView? = nil) -> some View {
        modifier(LedgerSubpageChrome(title: title, dark: dark, actions: actions))
    }
}

extension View {
    func terminalPageChrome(_ title: String, compactTitle: String? = nil, isRoot: Bool = true, showsTimeRange: Bool = false, showsSync: Bool = true, actions: AnyView? = nil, showsTitle: Bool = true, leadingActions: AnyView? = nil, centerTitle: AnyView? = nil, readableWidth: CGFloat? = LedgerLayout.readableContentWidth, macActions: [LedgerMacToolbarButton]? = nil) -> some View {
        modifier(TerminalPageChrome(isRoot: isRoot, title: title, compactTitle: compactTitle, actions: actions, showsTimeRange: showsTimeRange, showsSync: showsSync, showsTitle: showsTitle, leadingActions: leadingActions, centerTitle: centerTitle, readableWidth: readableWidth, macActions: macActions))
    }
}


/// The icon reports real repository state; opening details never initiates a
/// sync. Balanced carries that state as a small dot (`.iconbtn .dot`), not a
/// colour change on the glyph itself.
private struct TerminalSyncButton: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var detailsPresented = false

    private var presentation: LocalSyncPresentation { Self.presentation(session) }

    private var symbol: String { Self.symbol(presentation.indicator) }

    static func presentation(_ session: LedgerSession) -> LocalSyncPresentation {
        LocalSyncPresentation(status: session.localSyncStatus,
            hasGit: session.hasLocalRemoteSync,
            busy: session.isStorageSyncBusy,
            automaticEnabled: session.localAutomaticSyncEnabled)
    }

    static func symbol(_ indicator: LocalSyncPresentation.Indicator) -> String {
        switch indicator {
        case .local, .synced: "checkmark"
        case .syncing: "arrow.triangle.2.circlepath"
        case .pending: "square.and.arrow.up"
        case .attention: "exclamationmark.triangle"
        }
    }

    private var dotColor: Color {
        switch presentation.indicator {
        case .local: BalancedPalette.meta
        case .synced: BalancedPalette.income
        case .syncing: BalancedPalette.secondary
        case .pending, .attention: BalancedPalette.expense
        }
    }

    private func iconButton(symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(BalancedPalette.secondary)
                    .frame(width: 44, height: 44)
                Circle().fill(dotColor).frame(width: 8, height: 8)
                    .offset(x: -9, y: 9)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        if session.isLocal {
            iconButton(symbol: symbol) { detailsPresented = true }
                .accessibilityIdentifier("ledger-sync-status")
                .accessibilityLabel(presentation.title)
                .accessibilityHint("查看存储与同步详情")
                .sheet(isPresented: $detailsPresented) {
                    LedgerStorageSheet().ledgerPrivacyProtectedSheet()
                }
        } else {
            // Server mode has no local Git status. Keep its refresh semantics explicit.
            iconButton(symbol: "arrow.clockwise") { Task { await session.refresh() } }
                .disabled(session.phase != .ready)
                .accessibilityIdentifier("ledger-sync-status")
                .accessibilityLabel("刷新账本")
        }
    }
}

private struct TerminalFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    var weight: Font.Weight
    var design: Font.Design
    init(size: CGFloat, weight: Font.Weight, design: Font.Design) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.weight = weight
        self.design = design
    }
    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: design))
    }
}

extension View {
    func terminalFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(TerminalFont(size: size, weight: weight, design: design))
    }
}

/// `.sechead` — 12.5pt / 500 / `--ink-3` / +0.03em. No numbered prefix, no
/// mono, no uppercase: the label is the heading, not a terminal readout.
struct TerminalSectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .balancedFont(size: LedgerType.note, weight: .medium)
            .tracking(0.375)
            .foregroundStyle(BalancedPalette.meta)
    }
}

/// Native editor and sheet chrome retains system navigation and all existing
/// confirmation/cancellation toolbar actions. Reading pages use PageChrome.
struct TerminalNativeChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .ledgerGlassNavigationBar()
            .ledgerSoftTopEdge()
            .toolbarColorScheme(nil, for: .navigationBar)
            .listStyle(.plain)
            .listSectionSpacing(8)
            .font(.body)
    }
}

extension View {
    func terminalNativeChrome() -> some View { modifier(TerminalNativeChrome()) }
}
