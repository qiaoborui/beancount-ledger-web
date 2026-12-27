import SwiftUI

/// The result of something the reader just did (a save, a failed write, a
/// form that cannot be saved yet), floating over the foot of the page.
/// Something that stays true whatever they do (three rules that cannot be
/// read) is part of the page instead: `StatusBanner`.
struct LedgerToast {
    struct Action {
        let title: String
        let perform: @MainActor () -> Void
    }

    let message: String
    var style: LedgerStatusStyle = .failure
    var action: Action?
    /// False where closing it would leave an empty page with no way on.
    var canDismiss = true
    /// Clears what the message came from. The toast hides either way.
    var onDismiss: @MainActor () -> Void = {}

    /// A failure stays until it is closed; the rest leaves on its own.
    var isTransient: Bool { style != .failure }
    var isClosable: Bool { canDismiss && !isTransient }
    /// A confirmation never takes a tap meant for the page under it.
    var takesTouches: Bool { !isTransient || action != nil }
}

enum LedgerToastLayout {
    /// Between the toast and what it stands on: the tab bar, a docked button,
    /// the keyboard, the home indicator.
    static let gap: CGFloat = 12
    static let margin: CGFloat = 16
    static let maxWidth: CGFloat = 560
    static let radius: CGFloat = 25

    /// Longer while VoiceOver reads it out.
    @MainActor static var transientDuration: Duration {
        .seconds(UIAccessibility.isVoiceOverRunning ? 8 : 3)
    }
}

/// How much of the screen's foot is taken where the shell's own toast stands:
/// the shell lies over the pages, so its own insets leave out their bars.
@MainActor @Observable
final class LedgerToastFoot {
    static let shared = LedgerToastFoot()

    /// The page on screen: its tab bar, the home indicator, the keyboard.
    var page: CGFloat = 0
    /// The same on Pilot's page, its composer included.
    var composer: CGFloat = 0

    private init() {}
}

/// What a toast says, without its glass: `LedgerToastStageView` draws and
/// moves that.
private struct LedgerToastContent: View {
    let toast: LedgerToast
    let identifier: String
    let close: @MainActor () -> Void
    let act: @MainActor () -> Void
    /// The text opened up, so the toast has another height.
    let resized: @MainActor () -> Void

    @State private var expanded = false
    @State private var textHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 19
    @ScaledMetric(relativeTo: .body) private var closeSize: CGFloat = 13
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: toast.style.toastImage)
                .font(.system(size: min(iconSize, 34)))
                .symbolRenderingMode(.palette)
                .foregroundStyle(BalancedPalette.page, toast.style.color)
                .accessibilityHidden(true)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { text; actionButton }
            } else {
                text
                actionButton
            }
            if toast.isClosable {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: min(closeSize, 24), weight: .semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(BalancedPalette.secondary)
                .accessibilityLabel("关闭提示")
                .padding(.leading, -8)
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, toast.isClosable ? 4 : toast.action == nil ? 20 : 8)
        .padding(.vertical, 3)
        .frame(minHeight: 50)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { if toast.isClosable { close() } }
        .accessibilityIdentifier(identifier)
        .onChange(of: expanded) { resized() }
    }

    /// Four lines, then a tap opens the rest: a ledger check can answer with
    /// a whole list of lines.
    @ViewBuilder private var text: some View {
        if expanded {
            ScrollView {
                message.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(textHeight, 80), 260))
        } else if toast.isTransient {
            message
        } else {
            message.lineLimit(4)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                .background {
                    message.hidden().accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                }
                .onTapGesture { if textHeight > shownHeight + 1 { expanded = true } }
        }
    }

    private var message: some View {
        Text(toast.message)
            .balancedFont(size: LedgerType.body, weight: .medium)
            .foregroundStyle(BalancedPalette.ink)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 8)
    }

    @ViewBuilder private var actionButton: some View {
        if let action = toast.action {
            Button(action: act) {
                Text(action.title)
                    .balancedFont(size: LedgerType.note, weight: .semibold)
                    .foregroundStyle(BalancedPalette.ink)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(BalancedPalette.ink.opacity(0.09), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
    }
}

private extension LedgerStatusStyle {
    var toastImage: String {
        switch self {
        case .pending: "clock.fill"
        case .confirmed: "checkmark.circle.fill"
        case .failure: "exclamationmark.circle.fill"
        }
    }
}

/// Where a toast stands: a clear view over the page, with the toast at its
/// foot. It is UIKit, and only Core Animation moves it. A toast comes up just
/// as a sheet closes and the ledger is read again, which keeps the main
/// thread busy; an animation SwiftUI steps on that thread stutters then.
@MainActor
class LedgerToastStageView: UIView, UIGestureRecognizerDelegate {
    private struct Shown: Equatable {
        let message: String
        let style: LedgerStatusStyle
        let action: String?
        let closable: Bool
    }

    var identifier = "ledger-toast"
    var onGone: @MainActor () -> Void = {}
    private var toast: LedgerToast?
    private var close: @MainActor () -> Void = {}
    private var shown: Shown?
    /// Waits for the stage to have its size.
    private var entering = false
    private var card: UIView?
    private var glass: UIVisualEffectView?
    private var content: UIHostingController<AnyView>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (stage: LedgerToastStageView, _: UITraitCollection) in
            stage.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Everything but the toast lets touches through to the page.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard toast?.takesTouches == true, let hit = super.hitTest(point, with: event), hit !== self else { return nil }
        return hit
    }

    /// `announces` is off for the shell's tab pages that are not on screen,
    /// which hold the same session error as the one that is.
    func show(_ toast: LedgerToast?, announces: Bool = true, close: @escaping @MainActor () -> Void) {
        // The closures are always the latest; what is drawn changes less often.
        self.toast = toast
        self.close = close
        let next = toast.map {
            Shown(message: $0.message, style: $0.style, action: $0.action?.title, closable: $0.isClosable)
        }
        guard next != shown else {
            // Made for a toast that was gone before it could be shown.
            if next == nil, card?.isHidden != false { reportGone() }
            return
        }
        let wasShown = shown != nil
        shown = next
        guard let toast, let next else {
            entering = false
            animate { $0.leave() }
            return
        }
        fill(toast, identity: next.message)
        if !wasShown { entering = true }
        setNeedsLayout()
        if announces { UIAccessibility.post(notification: .announcement, argument: toast.message) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard shown != nil, let card, let content, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        let width = min(LedgerToastLayout.maxWidth, bounds.width - LedgerToastLayout.margin * 2)
        let fitting = content.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        let size = CGSize(width: min(width, fitting.width.rounded(.up)), height: fitting.height.rounded(.up))
        // Not `frame`: a toast on its way in or out has a transform.
        card.bounds = CGRect(origin: .zero, size: size)
        glass?.frame = card.bounds
        content.view.frame = card.bounds
        card.center = CGPoint(x: bounds.midX, y: bounds.maxY - LedgerToastLayout.gap - size.height / 2)
        if glass == nil {
            card.layer.shadowPath = UIBezierPath(roundedRect: card.bounds, cornerRadius: LedgerToastLayout.radius).cgPath
        }
        guard entering else { return }
        entering = false
        UIView.performWithoutAnimation {
            card.isHidden = false
            card.transform = UIAccessibility.isReduceMotionEnabled ? .identity : CGAffineTransform(translationX: 0, y: 28)
            setSurface(visible: false)
        }
        animate { $0.enter() }
    }

    // MARK: Drawing

    private func fill(_ toast: LedgerToast, identity: String) {
        let root = AnyView(LedgerToastContent(
            toast: toast, identifier: identifier,
            close: { [weak self] in self?.close() },
            act: { [weak self] in self?.toast?.action?.perform() },
            resized: { [weak self] in
                // After SwiftUI has laid the new text out.
                DispatchQueue.main.async { self?.settleSize() }
            }
        ).id(identity))
        if let content {
            content.rootView = root
            return
        }
        let content = UIHostingController(rootView: root)
        content.safeAreaRegions = []
        content.view.backgroundColor = .clear
        self.content = content

        let card = UIView()
        card.isHidden = true
        if #available(iOS 26.0, *) {
            let glass = UIVisualEffectView(effect: nil)
            glass.cornerConfiguration = .corners(radius: .fixed(LedgerToastLayout.radius))
            glass.contentView.addSubview(content.view)
            card.addSubview(glass)
            self.glass = glass
        } else {
            // The same shape in the page's own sunken tone.
            content.view.backgroundColor = .ledgerThemed(.sunken)
            content.view.layer.cornerRadius = LedgerToastLayout.radius
            content.view.layer.cornerCurve = .continuous
            content.view.clipsToBounds = true
            card.layer.shadowOpacity = 0.14
            card.layer.shadowRadius = 12
            card.layer.shadowOffset = CGSize(width: 0, height: 5)
            card.addSubview(content.view)
        }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pan.delegate = self
        card.addGestureRecognizer(pan)
        addSubview(card)
        self.card = card
    }

    private func settleSize() {
        setNeedsLayout()
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) { self.layoutIfNeeded() }
    }

    /// The glass forms and dissolves through its effect: at a partial alpha
    /// it has to be drawn off screen and stops being glass.
    private func setSurface(visible: Bool) {
        guard #available(iOS 26.0, *), let glass else {
            card?.alpha = visible ? 1 : 0
            return
        }
        glass.effect = visible ? UIGlassEffect(style: .regular) : nil
        content?.view.alpha = visible ? 1 : 0
    }

    // MARK: Motion

    /// SwiftUI can update and lay out its UIKit views with animations off.
    private func animate(_ body: @escaping @MainActor (LedgerToastStageView) -> Void) {
        if UIView.areAnimationsEnabled {
            body(self)
        } else {
            DispatchQueue.main.async { [weak self] in
                if let self { body(self) }
            }
        }
    }

    private func enter() {
        guard shown != nil, let card else { return }
        LedgerMotionProbe.shared.mark("toast-in", for: 0.5)
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            card.transform = .identity
            self.setSurface(visible: true)
        }
    }

    private func leave() {
        guard shown == nil else { return }
        guard let card, !card.isHidden else { reportGone(); return }
        LedgerMotionProbe.shared.mark("toast-out", for: 0.4)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            if !UIAccessibility.isReduceMotionEnabled {
                card.transform = CGAffineTransform(translationX: 0, y: max(20, card.transform.ty + 20))
            }
            self.setSurface(visible: false)
        } completion: { _ in
            guard self.shown == nil else { return }
            card.isHidden = true
            self.reportGone()
        }
    }

    /// Not at once: `show` can run inside a SwiftUI update.
    private func reportGone() {
        DispatchQueue.main.async { [weak self] in
            if let self, self.shown == nil { self.onGone() }
        }
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        guard let card, shown != nil else { return }
        let offset = max(0, pan.translation(in: self).y)
        switch pan.state {
        case .changed:
            card.transform = CGAffineTransform(translationX: 0, y: offset)
        case .ended where offset > 24 || offset + pan.velocity(in: self).y * 0.2 > 80:
            close()
        case .ended, .cancelled, .failed:
            enter()
        default:
            break
        }
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return super.gestureRecognizerShouldBegin(recognizer) }
        let velocity = pan.velocity(in: self)
        return toast?.isClosable == true && velocity.y > abs(velocity.x)
    }

    /// An opened long text scrolls instead.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view, current !== self {
            if current is UIScrollView { return false }
            view = current.superview
        }
        return true
    }
}

/// `LedgerToastStageView` over a SwiftUI view, filling what it is given.
struct LedgerToastStage: UIViewRepresentable {
    let toast: LedgerToast?
    var identifier = "ledger-toast"
    var announces = true
    /// The toast has left and the stage is empty.
    var gone: @MainActor () -> Void = {}
    let close: @MainActor () -> Void

    func makeUIView(context: Context) -> LedgerToastStageView {
        let view = LedgerToastStageView()
        view.identifier = identifier
        return view
    }

    func updateUIView(_ view: LedgerToastStageView, context: Context) {
        view.onGone = gone
        view.show(toast, announces: announces, close: close)
    }
}

/// Floats a page's toast over the foot of the view it is put on. Put it on
/// the scroll view itself, before the page's `safeAreaInset` dock: the toast
/// then stands on the dock, the keyboard or the tab bar, whichever is there.
private struct LedgerToastHost: ViewModifier {
    let toast: LedgerToast?

    /// The message closed here, for a source that keeps its error.
    @State private var closed: String?
    /// The stage stays until the toast has left it.
    @State private var staged = false
    /// See `ImportHistoryView.iconTabBarClearance`: a pushed page is not
    /// always laid out inside the icon bar's inset.
    @State private var missesTabBar = false
    @Environment(\.ledgerIconTabBar) private var iconTabBar
    @Environment(\.ledgerTabSelected) private var tabSelected

    private struct Shown: Equatable {
        let message: String
        let transient: Bool
    }

    private var current: LedgerToast? { toast.flatMap { $0.message == closed ? nil : $0 } }
    private var shown: Shown? { current.map { Shown(message: $0.message, transient: $0.isTransient) } }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.bottom < LedgerIconTabBar.height } action: { missesTabBar = $0 }
            .overlay {
                // Only while there is a toast: an empty stage is a view of its
                // own, which takes a copy of the page's identifier
                // (`accounts-list`) even when hidden from accessibility.
                if current != nil || staged {
                    LedgerToastStage(toast: current, announces: tabSelected, gone: { staged = false }, close: close)
                        .padding(.bottom, iconTabBar != nil && missesTabBar ? LedgerIconTabBar.height : 0)
                        .allowsHitTesting(current?.takesTouches == true)
                        .transition(.identity)
                }
            }
            .onChange(of: current != nil, initial: true) { _, showing in
                if showing { staged = true }
            }
            .onChange(of: toast?.message) { closed = nil }
            .task(id: shown) {
                guard shown?.transient == true else { return }
                try? await Task.sleep(for: LedgerToastLayout.transientDuration)
                guard !Task.isCancelled else { return }
                close()
            }
    }

    private func close() {
        guard let toast else { return }
        closed = toast.message
        toast.onDismiss()
    }
}

extension View {
    func ledgerToast(_ toast: LedgerToast?) -> some View { modifier(LedgerToastHost(toast: toast)) }

    /// A page's own error, cleared when the toast is closed.
    func ledgerToast(_ message: Binding<String?>, style: LedgerStatusStyle = .failure) -> some View {
        ledgerToast(message.wrappedValue.map { text in
            LedgerToast(message: text, style: style) { message.wrappedValue = nil }
        })
    }

    func ledgerToast(_ message: String?, onDismiss: @escaping @MainActor () -> Void) -> some View {
        ledgerToast(message.map { LedgerToast(message: $0, onDismiss: onDismiss) })
    }
}

/// The foot of the whole shell, for toasts that belong to no one page: over
/// the tab bar, and on Pilot's page over its composer.
struct LedgerShellToastFoot<Content: View>: View {
    @ViewBuilder var content: Content
    @EnvironmentObject private var session: LedgerSession

    private var foot: CGFloat {
        guard session.phase == .ready else { return 0 }
        return session.primaryDestinationID == LedgerDestination.agent.rawValue
            ? LedgerToastFoot.shared.composer : LedgerToastFoot.shared.page
    }

    var body: some View {
        let foot = foot
        GeometryReader { proxy in
            content.padding(.bottom, max(0, foot - proxy.safeAreaInsets.bottom))
        }
    }
}

/// Reports the foot of a shell tab's page while that tab is on screen.
struct LedgerToastFootReader: ViewModifier {
    let selected: Bool
    /// The icon bar is not always part of a page's inset (`LedgerToastHost`).
    let hasIconBar: Bool
    @State private var inset: CGFloat = 0

    private var foot: CGFloat? {
        guard selected else { return nil }
        return inset + (hasIconBar && inset < LedgerIconTabBar.height ? LedgerIconTabBar.height : 0)
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { inset = $0 }
            .onChange(of: foot, initial: true) { _, foot in
                if let foot { LedgerToastFoot.shared.page = foot }
            }
    }
}

/// The confirmation for a saved change (`LedgerSaveNotices`), over the shell.
struct LedgerSaveToastOverlay: View {
    @State private var message: String?
    @State private var dismissTask: Task<Void, Never>?

    var body: some View {
        LedgerShellToastFoot {
            LedgerToastStage(toast: message.map { LedgerToast(message: $0, style: .confirmed) },
                             identifier: "ledger-save-toast", close: clear)
        }
        .allowsHitTesting(false)
        .onAppear { LedgerSaveNotices.handler = { show($0) } }
        .onDisappear { LedgerSaveNotices.handler = nil }
    }

    private func show(_ text: String) {
        message = text
        dismissTask?.cancel()
        dismissTask = Task { @MainActor in
            try? await Task.sleep(for: LedgerToastLayout.transientDuration)
            guard !Task.isCancelled else { return }
            clear()
        }
    }

    private func clear() {
        dismissTask?.cancel()
        dismissTask = nil
        message = nil
    }
}

/// The toast of a UIKit page, over `foot` (the keyboard, a bar).
@MainActor
final class LedgerUIToast: LedgerToastStageView {
    var onClose: (() -> Void)?

    func float(in host: UIView, above foot: NSLayoutYAxisAnchor) {
        translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(self)
        let rest = bottomAnchor.constraint(equalTo: foot)
        rest.priority = .defaultHigh
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor),
            leadingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.leadingAnchor),
            trailingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.trailingAnchor),
            bottomAnchor.constraint(lessThanOrEqualTo: foot),
            bottomAnchor.constraint(lessThanOrEqualTo: host.safeAreaLayoutGuide.bottomAnchor),
            rest,
        ])
    }

    /// Shown with `text`, hidden with nil.
    func show(_ text: String?) {
        if text != nil { superview?.bringSubviewToFront(self) }
        show(text.map { LedgerToast(message: $0) }) { [weak self] in self?.onClose?() }
    }
}
