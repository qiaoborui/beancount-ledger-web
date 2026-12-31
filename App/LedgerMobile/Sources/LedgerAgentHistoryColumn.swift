#if os(iOS)
import Combine
import SwiftUI
import UIKit

/// Whether Pilot's conversation column is out, in a regular width (iPad,
/// Mac). The column sits on the page's right, beside the conversation, when
/// the page has room for both (`fitsInline`); that choice is remembered.
/// On a narrower page it floats over the conversation's right side instead,
/// and goes again after a pick, as a popover would; that one is not
/// remembered. ⇧⌘H, the bar's `sidebar.right` button and the Mac toolbar's
/// show and hide it.
@MainActor
final class LedgerAgentHistoryColumnState: ObservableObject {
    static let shared = LedgerAgentHistoryColumnState()

    /// The column's width.
    static let width: CGFloat = isMac ? 400 : 288
    /// The page keeps the column beside the conversation from this width.
    static let inlineMinimumWidth: CGFloat = width + 520
    private static let shownKey = "ledgerAgentHistoryColumnShown"

    /// Remembered: the column beside the conversation.
    @Published private(set) var shown: Bool
    /// The column over a narrow page.
    @Published private(set) var overlayShown = false
    /// Set by the page from its width.
    @Published var fitsInline = true
    /// An assistant page that can show it is on screen (the menu command).
    @Published var available = false
    private let defaults: UserDefaults
    /// The next column to appear takes the keyboard into its search field:
    /// it was opened on purpose, not by the page coming back.
    private var focusesNext = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        shown = defaults.object(forKey: Self.shownKey) as? Bool ?? true
    }

    var visible: Bool { fitsInline ? shown : overlayShown }

    func toggle() { set(!visible) }

    func show() { set(true) }

    func closeOverlay() {
        guard overlayShown else { return }
        withAnimation(Self.animation) { overlayShown = false }
    }

    /// Whether the column now appearing should focus its search field.
    func takeFocus() -> Bool {
        defer { focusesNext = false }
        return focusesNext
    }

    private func set(_ value: Bool) {
        guard value != visible else { return }
        focusesNext = value
        withAnimation(Self.animation) {
            if fitsInline {
                shown = value
                defaults.set(value, forKey: Self.shownKey)
            } else {
                overlayShown = value
            }
        }
    }

    /// The column slides in and out; with Reduce Motion it just appears.
    static var animation: Animation? {
        UIAccessibility.isReduceMotionEnabled ? nil : .snappy(duration: 0.28)
    }
}

/// What the conversation column does when it is used; empty by default, as
/// for the snapshot test.
struct LedgerAgentHistoryColumnActions {
    var open: (UUID) -> Void = { _ in }
    var new: () -> Void = {}
    /// The conversation, the name typed, the name it showed.
    var rename: (UUID, String, String) -> Void = { _, _, _ in }
    var setPinned: (UUID, Bool) -> Void = { _, _ in }
    var share: (UUID) -> Void = { _ in }
    var delete: (UUID) -> Void = { _ in }
    var clearAll: () -> Void = {}
    /// Set when the column floats over the page: Esc and its close button
    /// put it away.
    var close: (() -> Void)?
}

// Catalyst runs this app in the iPad idiom, scaled to 77% on a Mac, so the
// column keeps iPad type sizes there (Mac-sized type would shrink twice) and
// is a little wider to make up for the scaling.
private let isMac: Bool = {
    #if targetEnvironment(macCatalyst)
    true
    #else
    false
    #endif
}()

/// Pilot's conversations in a regular width, as a column on the page's
/// right (`LedgerAgentHistoryColumnState`), drawn from plain values
/// (`LedgerAgentHistoryColumnContent`) so a test can draw it without a
/// ledger. The iPhone keeps its drawer (`LedgerAgentHistoryController`).
///
/// Built like Notes' or Mail's list on the 素白 tones: the `sunken` ground
/// with a hairline against the conversation, a header with the name, a
/// 更多 menu (the count, 清空历史) and the compose button; a rounded search
/// field (magnifier, clear button, ⌘F); then sections that stick under it
/// (已置顶, 今天, 昨天, 过去 7 天, 更早). A row is the title in medium, the
/// last reply in `meta` on one line, and the short time at the right in
/// tabular figures, with a spinner (answering) or a dot (an unwritten change)
/// under it. The one on screen sits on the `selected` fill, the pointer's and
/// the keyboard's on a fainter one; no icons or separators per row.
/// ↑ ↓ from the search field move that highlight, Return opens it, Esc
/// clears the search (then leaves it). A right click or long press renames,
/// pins, shares (only while amounts show) or deletes after asking. While the
/// app may not show the ledger the rows are grey bars and take no taps.
struct LedgerAgentHistoryColumn: View {
    let content: LedgerAgentHistoryColumnContent
    @Binding var query: String
    var redacted = false
    var canShare = true
    var actions = LedgerAgentHistoryColumnActions()
    /// Asked as the column appears: focus the search field.
    var focusOnAppear: () -> Bool = { false }

    @ObservedObject private var find = LedgerFindCenter.shared
    @State private var findID = UUID()
    /// Grows each time the search field is to be written in.
    @State private var focus = 0
    @State private var renaming: LedgerAgentRenameTarget?
    @State private var renameText = ""
    @State private var deleting: LedgerAgentHistoryEntry?
    @State private var clearing = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        LedgerUIHistoryColumn(
            content: content, query: query, redacted: redacted, canShare: canShare, focus: focus,
            write: { query = $0 }, actions: actions,
            rename: { entry in
                renameText = entry.title
                renaming = LedgerAgentRenameTarget(id: entry.id, shown: entry.title)
            },
            delete: { deleting = $0 }, clear: { clearing = true })
        .background(BalancedPalette.sunken.ignoresSafeArea())
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(BalancedPalette.ruleStrong)
                .frame(width: 1 / max(displayScale, 1))
                .ignoresSafeArea()
        }
        .onAppear {
            find.register(findID)
            if focusOnAppear() { focus += 1 }
        }
        .onDisappear { find.unregister(findID) }
        .onChange(of: find.request) { _, request in
            if request?.target == findID { focus += 1 }
        }
        .alert(String(localized: "重命名对话"), isPresented: presence($renaming), presenting: renaming) { target in
            TextField(String(localized: "名称"), text: $renameText)
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "保存")) { actions.rename(target.id, renameText, target.shown) }
        } message: { _ in
            Text(String(localized: "留空就用自动起的名字。"))
        }
        .alert(String(localized: "删除这个对话？"), isPresented: presence($deleting), presenting: deleting) { entry in
            Button(String(localized: "删除"), role: .destructive) { actions.delete(entry.id) }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: { entry in
            Text(entry.title)
        }
        .alert(String(localized: "清空这本账本的全部历史对话？"), isPresented: $clearing) {
            Button(String(localized: "清空"), role: .destructive) { actions.clearAll() }
            Button(String(localized: "取消"), role: .cancel) {}
        }
    }

    private func presence<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

/// The column on the ledger's live history: the search typed, what is
/// answering, and the privacy cover. Used by `LedgerAgentView` in a regular
/// width.
struct LedgerAgentHistoryColumnHost: View {
    /// Floating over a narrow page rather than beside the conversation.
    var floating = false
    var onNew: () -> Void
    @EnvironmentObject private var session: LedgerSession
    @ObservedObject private var sessions = LedgerAgentSessions.shared
    @ObservedObject private var state = LedgerAgentHistoryColumnState.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var query = ""
    @State private var running: Set<UUID> = []

    /// The rows name the ledger only while the scene may show it, as the
    /// drawer's do (`LedgerAgentHistoryController.redacts`).
    private var concealed: Bool {
        let active = scenePhase == .active
        return session.presentsPrivacyCover(sceneIsActive: active)
            || LedgerAgentHistoryController.redacts(active: active, revealing: session.authenticationRevealsInactiveScene)
    }

    var body: some View {
        let content = LedgerAgentHistoryColumnContent(sessions.saved, query: query, current: sessions.current.id,
                                                      running: running)
        LedgerAgentHistoryColumn(content: content, query: $query, redacted: concealed, canShare: session.amountsVisible,
                                 actions: actions, focusOnAppear: { LedgerAgentHistoryColumnState.shared.takeFocus() })
            .onAppear { running = runningNow() }
            // Only a turn starting or ending redraws the rows, not each word
            // of a reply.
            .onReceive(sessions.$current.map(\.objectWillChange).switchToLatest()) { _ in updateRunning() }
            .onReceive(sessions.$background.map { $0?.objectWillChange.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher() }
                .switchToLatest()) { _ in updateRunning() }
    }

    private func runningNow() -> Set<UUID> {
        Set([sessions.current, sessions.background].compactMap { $0 }.filter(\.isRunning).map(\.id))
    }

    private func updateRunning() {
        // objectWillChange comes before the change: read it after.
        DispatchQueue.main.async {
            let now = runningNow()
            if now != running { running = now }
        }
    }

    private var actions: LedgerAgentHistoryColumnActions {
        let sessions = self.sessions
        let state = self.state
        var actions = LedgerAgentHistoryColumnActions()
        actions.open = { id in
            sessions.open(id)
            state.closeOverlay()
        }
        actions.new = {
            onNew()
            state.closeOverlay()
        }
        actions.rename = { id, name, shown in sessions.rename(id, to: name, shown: shown) }
        actions.setPinned = { id, pinned in sessions.setPinned(id, pinned) }
        actions.share = { id in
            guard let item = sessions.saved.first(where: { $0.id == id }) else { return }
            Self.share(item.plainTextExport())
        }
        actions.delete = { id in sessions.delete(id) }
        actions.clearAll = { sessions.deleteAll() }
        if floating { actions.close = { state.closeOverlay() } }
        return actions
    }

    private static func share(_ text: String) {
        guard let top = LedgerTopController.find() else { return }
        let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.maxX - LedgerAgentHistoryColumnState.width / 2,
                                        y: top.view.bounds.midY, width: 1, height: 1)
        }
        top.present(sheet, animated: true)
    }
}
#endif
