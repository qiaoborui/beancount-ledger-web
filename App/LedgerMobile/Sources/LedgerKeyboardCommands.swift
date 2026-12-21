#if os(iOS)
import SwiftUI
import UIKit

/// Carries out the keyboard commands (the menu bar on a Mac, the ⌘ list of
/// an iPad's hardware keyboard) and the ⌘K palette's rows. Every page and
/// action goes through the session's own `ledger://` routes, as a widget or
/// the app icon's menu does, so a locked ledger still unlocks first and a
/// phone opens a page that is not a tab inside 更多.
///
/// An `ObservableObject` the menu bar's commands observe; it publishes only
/// `context`, which the shell sets from the session
/// (`ledgerKeyboardCommandContext`).
@MainActor
final class LedgerKeyboardCenter: ObservableObject {
    static let shared = LedgerKeyboardCenter()

    @Published private(set) var context = LedgerCommandContext()
    private weak var session: LedgerSession?

    func update(_ context: LedgerCommandContext, session: LedgerSession) {
        self.session = session
        if self.context != context { self.context = context }
    }

    func perform(_ action: LedgerCommandAction) {
        guard let session else { return }
        switch action {
        case let .page(destination):
            open(destination, session: session)
        case .record:
            session.openWidgetURL(LedgerQuickLink.record.url)
        case .importBills:
            open(.imports, session: session)
        case .sync:
            guard context.canSync else { return }
            Task { @MainActor in
                if session.isLocal {
                    do { _ = try await session.synchronizeLocalStorage() } catch {
                        session.errorMessage = error.localizedDescription
                    }
                } else {
                    await session.refresh()
                }
            }
        case .newConversation:
            open(.agent, session: session)
            // As the icon bar's 新对话 row: the page shows the new one.
            LedgerAgentSessions.shared.startNew()
        case .toggleSidebar:
            LedgerSidebarCommand.shared.toggle()
        case let .search(query):
            var components = URLComponents()
            components.scheme = "ledger"
            components.host = "search"
            components.queryItems = [URLQueryItem(name: "q", value: String(query.prefix(500)))]
            if let url = components.url { session.openWidgetURL(url) }
        case let .account(account, currency):
            var components = URLComponents()
            components.scheme = "ledger"
            components.host = "accounts"
            components.queryItems = [URLQueryItem(name: "account", value: account)]
                + (currency.isEmpty ? [] : [URLQueryItem(name: "currency", value: currency)])
            if let url = components.url { session.openWidgetURL(url) }
        }
    }

    private func open(_ destination: LedgerDestination, session: LedgerSession) {
        var components = URLComponents()
        components.scheme = "ledger"
        components.host = "page"
        components.queryItems = [URLQueryItem(name: "name", value: destination.rawValue)]
        if let url = components.url { session.openWidgetURL(url) }
    }

    /// ⌘F: the search field of the page on screen; a page without one opens
    /// the whole-ledger search and focuses its field.
    func find() {
        guard context.ready else { return }
        if !LedgerFindCenter.shared.focusCurrent() {
            LedgerFindCenter.shared.focusNextTarget()
            perform(.page(.search))
        }
    }

    /// ⌘K: the command palette, or closes it when it is open.
    func togglePalette() {
        guard context.ready, let session else { return }
        LedgerCommandPalettePresenter.toggle(context: context, accounts: session.ledger?.accounts ?? []) { [weak self] in
            self?.perform($0)
        }
    }
}

/// The menu bar's commands besides the sidebar's (`LedgerSidebarCommands`):
/// 文件 (记一笔, 导入, 同步), 显示 (命令面板, 查找), 前往 (the pages and
/// 新对话) and the app menu's 设置… (⌘,). Every shortcut carries ⌘, so plain
/// typing (Pilot's composer, a search field) is never taken.
struct LedgerKeyboardCommands: Commands {
    @ObservedObject var center = LedgerKeyboardCenter.shared

    private var context: LedgerCommandContext { center.context }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(String(localized: "设置…")) { center.perform(.page(.settings)) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(!context.ready)
        }
        CommandGroup(replacing: .newItem) {
            Button(String(localized: "记一笔")) { center.perform(.record) }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!context.ready || !context.isLocal)
            Button(String(localized: "新对话")) { center.perform(.newConversation) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!context.ready || !context.isLocal)
            Divider()
            Button(String(localized: "导入账单…")) { center.perform(.importBills) }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!context.ready)
            Button(context.isLocal ? String(localized: "同步账本") : String(localized: "刷新账本")) {
                center.perform(.sync)
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!context.ready || !context.canSync)
        }
        // In place of the system's Find submenu, whose ⌘F would compete with
        // this one; the pages have no find-in-text of their own.
        CommandGroup(replacing: .textEditing) {
            Button(String(localized: "查找…")) { center.find() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!context.ready)
        }
        CommandGroup(before: .sidebar) {
            Button(String(localized: "命令面板…")) { center.togglePalette() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(!context.ready)
        }
        CommandMenu("前往") {
            ForEach(Array(LedgerKeyboardShortcuts.numberedPages.enumerated()), id: \.element) { index, destination in
                Button(destination.title) { center.perform(.page(destination)) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .disabled(!context.ready || (destination == .agent && !context.isLocal))
            }
        }
    }
}

extension View {
    /// Hands the keyboard commands what they may do now. On the shell, which
    /// already redraws with the session.
    func ledgerKeyboardCommandContext(active: Bool) -> some View {
        modifier(LedgerKeyboardCommandContextModifier(active: active))
    }

    /// ⌘F focuses this text field while it is on screen.
    func ledgerFindTarget() -> some View {
        modifier(LedgerFindTargetModifier())
    }

    /// ⌘F focuses this view's `searchable` field while it is on screen
    /// (iOS 18 and later; before, ⌘F only opens the page).
    func ledgerSearchFindTarget() -> some View {
        modifier(LedgerSearchFindTargetModifier())
    }

    /// Esc closes the sheet this is in, as a swipe down would: not one that
    /// refuses an interactive dismissal (`interactiveDismissDisabled`).
    func ledgerEscapeClosesSheet() -> some View {
        background {
            Button(String(localized: "关闭")) { LedgerSheetEscape.dismissTopSheet() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}

private struct LedgerKeyboardCommandContextModifier: ViewModifier {
    let active: Bool
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var sidebar = LedgerSidebarCommand.shared

    private var context: LedgerCommandContext {
        let ready = active && session.phase == .ready
        return LedgerCommandContext(
            ready: ready,
            isLocal: session.isLocal,
            canSync: ready && (session.isLocal ? session.hasLocalRemoteSync && !session.isStorageSyncBusy : true),
            sidebarAvailable: sidebar.available)
    }

    func body(content: Content) -> some View {
        let context = context
        content.onChange(of: context, initial: true) { _, context in
            LedgerKeyboardCenter.shared.update(context, session: session)
        }
    }
}

/// The text fields ⌘F may focus: those on screen, the latest first.
@MainActor
final class LedgerFindCenter: ObservableObject {
    static let shared = LedgerFindCenter()

    struct Request: Equatable {
        let id = UUID()
        let target: UUID
    }

    @Published private(set) var request: Request?
    private var targets: [UUID] = []
    private var focusesNext = false

    func register(_ target: UUID) {
        targets.removeAll { $0 == target }
        targets.append(target)
        guard focusesNext else { return }
        focusesNext = false
        // After the page that brought it has settled on screen.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, self.targets.contains(target) else { return }
            self.request = Request(target: target)
        }
    }

    func unregister(_ target: UUID) {
        targets.removeAll { $0 == target }
    }

    /// Focuses the field on screen; false when there is none.
    func focusCurrent() -> Bool {
        guard let target = targets.last else { return false }
        request = Request(target: target)
        return true
    }

    /// The next field to appear is focused (the search page ⌘F opened).
    func focusNextTarget() {
        focusesNext = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.focusesNext = false
        }
    }
}

private struct LedgerFindTargetModifier: ViewModifier {
    @ObservedObject private var center = LedgerFindCenter.shared
    @FocusState private var focused: Bool
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onAppear { center.register(id) }
            .onDisappear { center.unregister(id) }
            .onChange(of: center.request) { _, request in
                if request?.target == id { focused = true }
            }
    }
}

private struct LedgerSearchFindTargetModifier: ViewModifier {
    @ObservedObject private var center = LedgerFindCenter.shared
    @FocusState private var focused: Bool
    @State private var id = UUID()

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .searchFocused($focused)
                .onAppear { center.register(id) }
                .onDisappear { center.unregister(id) }
                .onChange(of: center.request) { _, request in
                    if request?.target == id { focused = true }
                }
        } else {
            content
        }
    }
}

/// Esc on a sheet: dismisses the top sheet the way a swipe down does, so a
/// sheet that refuses that (a started AI 开账, an unsaved form asking first)
/// stays. Full-screen covers and alerts keep their own handling.
@MainActor
enum LedgerSheetEscape {
    static func dismissTopSheet() {
        guard let top = LedgerTopController.find(), top.presentingViewController != nil,
              !(top is UIAlertController), !top.isModalInPresentation, !top.isBeingDismissed else { return }
        switch top.modalPresentationStyle {
        case .fullScreen, .overFullScreen: return
        default: break
        }
        guard let presentation = top.presentationController else { return }
        let delegate = presentation.delegate
        if delegate?.presentationControllerShouldDismiss?(presentation) == false {
            delegate?.presentationControllerDidAttemptToDismiss?(presentation)
            return
        }
        delegate?.presentationControllerWillDismiss?(presentation)
        top.dismiss(animated: true) {
            presentation.delegate?.presentationControllerDidDismiss?(presentation)
        }
    }
}

/// The front-most controller of the key window of the active scene.
@MainActor
enum LedgerTopController {
    static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.filter { $0.activationState == .foregroundActive }
        return (active.isEmpty ? scenes : active).flatMap(\.windows).first { $0.isKeyWindow }
            ?? active.first?.windows.first
    }

    static func find() -> UIViewController? {
        guard var top = keyWindow()?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}
#endif
