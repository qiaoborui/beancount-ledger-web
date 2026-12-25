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

struct LedgerToastView: View {
    let toast: LedgerToast
    let close: @MainActor () -> Void
    /// Off for the shell's tab pages that are not on screen, which hold the
    /// same session error as the one that is.
    var announces = true

    @State private var expanded = false
    @State private var textHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0
    @State private var drag: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 19
    @ScaledMetric(relativeTo: .body) private var closeSize: CGFloat = 13
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var closable: Bool { toast.canDismiss && !toast.isTransient }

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
            if closable {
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
        .padding(.trailing, closable ? 4 : toast.action == nil ? 20 : 8)
        .padding(.vertical, 3)
        .frame(minHeight: 50)
        .ledgerToastSurface()
        .contentShape(RoundedRectangle(cornerRadius: LedgerToastLayout.radius, style: .continuous))
        .frame(maxWidth: LedgerToastLayout.maxWidth)
        .offset(y: max(0, drag))
        .gesture(swipe, including: closable ? .all : .subviews)
        // A confirmation never takes a tap meant for the page under it.
        .allowsHitTesting(!toast.isTransient || toast.action != nil)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { if closable { close() } }
        .onChange(of: toast.message, initial: true) { _, message in
            expanded = false
            if announces { UIAccessibility.post(notification: .announcement, argument: message) }
        }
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
            Button { action.perform() } label: {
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

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { drag = $0.translation.height }
            .onEnded { value in
                if value.translation.height > 24 || value.predictedEndTranslation.height > 80 {
                    close()
                } else {
                    withLedgerAnimation(LedgerMotion.toggle) { drag = 0 }
                }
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

private extension View {
    /// Liquid Glass on iOS 26; before it the same shape in the page's own
    /// sunken tone.
    @ViewBuilder func ledgerToastSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: LedgerToastLayout.radius, style: .continuous)
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(BalancedPalette.sunken, in: shape)
                .clipShape(shape)
                .shadow(color: .black.opacity(0.14), radius: 12, y: 5)
        }
    }
}

/// Floats a page's toast over the foot of the view it is put on. Put it on
/// the scroll view itself, before the page's `safeAreaInset` dock: the toast
/// then stands on the dock, the keyboard or the tab bar, whichever is there.
private struct LedgerToastHost: ViewModifier {
    let toast: LedgerToast?

    /// The message closed here, for a source that keeps its error.
    @State private var closed: String?
    /// See `ImportHistoryView.iconTabBarClearance`: a pushed page is not
    /// always laid out inside the icon bar's inset.
    @State private var missesTabBar = false
    @Environment(\.ledgerIconTabBar) private var iconTabBar
    @Environment(\.ledgerTabSelected) private var tabSelected
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Shown: Equatable {
        let message: String
        let transient: Bool
    }

    private var current: LedgerToast? { toast.flatMap { $0.message == closed ? nil : $0 } }
    private var shown: Shown? { current.map { Shown(message: $0.message, transient: $0.isTransient) } }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.bottom < LedgerIconTabBar.height } action: { missesTabBar = $0 }
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    if let current {
                        LedgerToastView(toast: current, close: close, announces: tabSelected)
                            .padding(.horizontal, LedgerToastLayout.margin)
                            .padding(.bottom, LedgerToastLayout.gap + (iconTabBar != nil && missesTabBar ? LedgerIconTabBar.height : 0))
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                            .accessibilityIdentifier("ledger-toast")
                    }
                }
                .animation(reduceMotion ? nil : LedgerMotion.toggle, value: shown)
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
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                content
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, LedgerToastLayout.margin)
            .padding(.bottom, LedgerToastLayout.gap + max(0, foot - proxy.safeAreaInsets.bottom))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LedgerShellToastFoot {
            if let message {
                LedgerToastView(toast: LedgerToast(message: message, style: .confirmed), close: clear)
                    .accessibilityIdentifier("ledger-save-toast")
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : LedgerMotion.toggle, value: message)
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

/// `LedgerToastView` for a UIKit page, over `foot` (the keyboard, a bar).
@MainActor
final class LedgerUIToast: UIView {
    var onClose: (() -> Void)?
    private var shown: String?
    private var content: (UIView & UIContentView)?

    func float(in host: UIView, above foot: NSLayoutYAxisAnchor) {
        isHidden = true
        translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(self)
        let rest = bottomAnchor.constraint(equalTo: foot, constant: -LedgerToastLayout.gap)
        rest.priority = .defaultHigh
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.leadingAnchor, constant: LedgerToastLayout.margin),
            trailingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.trailingAnchor, constant: -LedgerToastLayout.margin),
            bottomAnchor.constraint(lessThanOrEqualTo: foot, constant: -LedgerToastLayout.gap),
            bottomAnchor.constraint(lessThanOrEqualTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -LedgerToastLayout.gap),
            rest,
        ])
    }

    /// Shown with `text`, hidden with nil.
    func show(_ text: String?) {
        guard text != shown else { return }
        shown = text
        superview?.bringSubviewToFront(self)
        guard let text else {
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18) { self.alpha = 0 } completion: { _ in
                if self.shown == nil { self.isHidden = true }
            }
            return
        }
        let configuration = UIHostingConfiguration {
            LedgerToastView(toast: LedgerToast(message: text)) { [weak self] in self?.onClose?() }
        }
        .margins(.all, 0)
        if let content {
            content.configuration = configuration
        } else {
            let view = configuration.makeContentView()
            view.backgroundColor = .clear
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            content = view
        }
        isHidden = false
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22) { self.alpha = 1 }
    }
}
