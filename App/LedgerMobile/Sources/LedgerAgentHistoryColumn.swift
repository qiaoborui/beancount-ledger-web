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
    @FocusState private var searchFocused: Bool
    @State private var findID = UUID()
    @State private var hovered: UUID?
    @State private var cursor: UUID?
    @State private var renaming: LedgerAgentRenameTarget?
    @State private var renameText = ""
    @State private var deleting: LedgerAgentHistoryEntry?
    @State private var clearing = false
    @Environment(\.displayScale) private var displayScale

    @ScaledMetric(relativeTo: .headline) private var headerSize: CGFloat = LedgerType.title
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = LedgerType.body
    @ScaledMetric(relativeTo: .footnote) private var previewSize: CGFloat = LedgerType.note
    @ScaledMetric(relativeTo: .caption2) private var timeSize: CGFloat = LedgerType.note
    @ScaledMetric(relativeTo: .caption) private var sectionSize: CGFloat = LedgerType.note
    @ScaledMetric(relativeTo: .body) private var fieldHeight: CGFloat = isMac ? 40 : 36

    /// The header's row: the Mac toolbar's height under it, the assistant
    /// bar's (52pt) on an iPad so the two read as one row.
    private var headerHeight: CGFloat { isMac ? 40 : LedgerAgentBarView.contentHeight }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchField
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            if content.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BalancedPalette.sunken.ignoresSafeArea())
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(BalancedPalette.ruleStrong)
                .frame(width: 1 / max(displayScale, 1))
                .ignoresSafeArea()
        }
        .onAppear {
            find.register(findID)
            if focusOnAppear() {
                // After the slide has started, so the field is in a window.
                DispatchQueue.main.async { searchFocused = true }
            }
        }
        .onDisappear { find.unregister(findID) }
        .onChange(of: find.request) { _, request in
            if request?.target == findID { searchFocused = true }
        }
        .onChange(of: content.order) { _, order in
            if let cursor, !order.contains(cursor) { self.cursor = nil }
            if !query.isEmpty, cursor == nil { cursor = order.first }
        }
        .onChange(of: query) { _, query in
            cursor = query.isEmpty ? nil : content.order.first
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
        .accessibilityIdentifier("ledger-agent-history-column")
    }

    private func presence<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 2) {
            Text(String(localized: "历史对话"))
                .font(.system(size: headerSize, weight: .semibold))
                .foregroundStyle(BalancedPalette.ink)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Menu {
                if content.hasHistory {
                    Section(String(localized: "\(content.total) 个对话")) {
                        Button(role: .destructive) { clearing = true } label: {
                            Label(String(localized: "清空历史…"), systemImage: "trash")
                        }
                    }
                } else {
                    Text(String(localized: "还没有对话"))
                }
            } label: {
                LedgerAgentColumnIcon(symbol: "ellipsis")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(LedgerAgentColumnIconStyle())
            .accessibilityLabel(String(localized: "更多"))
            .accessibilityIdentifier("ledger-agent-history-more")
            Button(action: actions.new) {
                LedgerAgentColumnIcon(symbol: "square.and.pencil")
            }
            .buttonStyle(LedgerAgentColumnIconStyle())
            .help(String(localized: "新对话") + " (⇧⌘N)")
            .accessibilityLabel(String(localized: "新对话"))
            .accessibilityIdentifier("ledger-agent-history-new")
            if let close = actions.close {
                Button(action: close) {
                    LedgerAgentColumnIcon(symbol: "sidebar.right")
                }
                .buttonStyle(LedgerAgentColumnIconStyle())
                .help(String(localized: "关闭"))
                .accessibilityLabel(String(localized: "关闭"))
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: headerHeight)
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(BalancedPalette.meta)
                .accessibilityHidden(true)
            TextField(String(localized: "搜索对话"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: titleSize))
                .foregroundStyle(BalancedPalette.ink)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit(openCursor)
                .onKeyPress(.downArrow) { moveCursor(1); return .handled }
                .onKeyPress(.upArrow) { moveCursor(-1); return .handled }
                .onKeyPress(.escape) {
                    if !query.isEmpty {
                        query = ""
                    } else {
                        searchFocused = false
                        actions.close?()
                    }
                    return .handled
                }
                .accessibilityIdentifier("ledger-agent-history-search-field")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(BalancedPalette.meta)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "清除"))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: fieldHeight)
        .background(RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous).fill(BalancedPalette.page))
        .overlay {
            RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous)
                .strokeBorder(searchFocused ? BalancedPalette.edge : BalancedPalette.rule, lineWidth: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { searchFocused = true }
    }

    // MARK: Rows

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: isMac ? 4 : 1, pinnedViews: [.sectionHeaders]) {
                    ForEach(Array(content.groups.enumerated()), id: \.element.id) { index, group in
                        Section {
                            ForEach(group.entries) { entry in
                                row(entry).id(entry.id)
                            }
                        } header: {
                            sectionHeader(group.section.title, first: index == 0)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .redacted(reason: redacted ? .placeholder : [])
            .allowsHitTesting(!redacted)
            .onChange(of: cursor) { _, id in
                guard let id else { return }
                proxy.scrollTo(id)
            }
        }
        .accessibilityIdentifier("ledger-agent-history-list")
    }

    /// Small semibold `meta` text with room above it, sticking under the
    /// search field on the column's own ground.
    private func sectionHeader(_ title: String, first: Bool) -> some View {
        Text(title)
            .font(.system(size: sectionSize, weight: .semibold))
            .foregroundStyle(BalancedPalette.meta)
            .padding(.leading, 10)
            .padding(.top, first ? 8 : (isMac ? 22 : 16))
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BalancedPalette.sunken)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ entry: LedgerAgentHistoryEntry) -> some View {
        Button {
            actions.open(entry.id)
        } label: {
            LedgerAgentHistoryColumnRow(entry: entry, highlighted: hovered == entry.id || cursor == entry.id,
                                        titleSize: titleSize, previewSize: previewSize, timeSize: timeSize)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hovered = entry.id
            } else if hovered == entry.id {
                hovered = nil
            }
        }
        .contextMenu { menu(entry) }
        .accessibilityLabel(entry.title)
        .accessibilityValue(accessibilityValue(entry))
        .accessibilityAddTraits(entry.current ? .isSelected : [])
    }

    private func accessibilityValue(_ entry: LedgerAgentHistoryEntry) -> String {
        var parts = [entry.time]
        if entry.running { parts.append(String(localized: "正在回答…")) }
        if entry.unwritten { parts.append(String(localized: "有未写入的草稿改动")) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private func menu(_ entry: LedgerAgentHistoryEntry) -> some View {
        Button(String(localized: "重命名…"), systemImage: "pencil") {
            renameText = entry.title
            renaming = LedgerAgentRenameTarget(id: entry.id, shown: entry.title)
        }
        Button(entry.pinned ? String(localized: "取消置顶") : String(localized: "置顶"),
               systemImage: entry.pinned ? "pin.slash" : "pin") {
            actions.setPinned(entry.id, !entry.pinned)
        }
        // Not as text while privacy protection masks amounts.
        if canShare {
            Button(String(localized: "分享"), systemImage: "square.and.arrow.up") { actions.share(entry.id) }
        }
        // The one answering cannot be deleted.
        if !entry.running {
            Divider()
            Button(role: .destructive) { deleting = entry } label: {
                Label(String(localized: "删除…"), systemImage: "trash")
            }
        }
    }

    // MARK: Empty

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: content.hasHistory ? "magnifyingglass" : "bubble.left.and.text.bubble.right")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(BalancedPalette.meta)
            Text(content.hasHistory ? String(localized: "没有匹配的对话。") : String(localized: "还没有对话"))
                .font(.system(size: previewSize, weight: .medium))
                .foregroundStyle(BalancedPalette.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ledger-agent-history-empty")
    }

    // MARK: Keyboard

    private func moveCursor(_ delta: Int) {
        let start = cursor ?? (query.isEmpty ? content.groups.flatMap(\.entries).first(where: \.current)?.id : nil)
        cursor = LedgerAgentHistoryListing.step(from: start, by: delta, in: content.order)
    }

    private func openCursor() {
        guard let id = cursor ?? (query.isEmpty ? nil : content.order.first) else { return }
        actions.open(id)
    }
}

/// One conversation in the column: title over the last reply on the left,
/// the time over its status on the right, 9pt above and below.
struct LedgerAgentHistoryColumnRow: View {
    let entry: LedgerAgentHistoryEntry
    let highlighted: Bool
    let titleSize: CGFloat
    let previewSize: CGFloat
    let timeSize: CGFloat

    private var fill: Color {
        if entry.current { return BalancedPalette.selected }
        return highlighted ? BalancedPalette.ink.opacity(0.05) : .clear
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: isMac ? 5 : 2) {
                Text(entry.title.isEmpty ? String(localized: "新对话") : entry.title)
                    .font(.system(size: titleSize, weight: .medium))
                    .foregroundStyle(BalancedPalette.ink)
                    .lineLimit(1)
                Text(entry.preview)
                    .font(.system(size: previewSize))
                    .foregroundStyle(BalancedPalette.meta)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 6) {
                Text(entry.time)
                    .font(.system(size: timeSize).monospacedDigit())
                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                    .lineLimit(1)
                    .fixedSize()
                status
                    .frame(width: 12, height: 12)
            }
            .padding(.top, 1)
        }
        .padding(.vertical, isMac ? 13 : 9)
        .padding(.horizontal, isMac ? 14 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill))
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .animation(.easeOut(duration: 0.12), value: highlighted)
    }

    @ViewBuilder private var status: some View {
        if entry.running {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.7)
        } else if entry.unwritten {
            Circle()
                .fill(BalancedPalette.secondary)
                .frame(width: 6, height: 6)
        } else {
            Color.clear
        }
    }
}

/// A header symbol: 15pt (13pt on a Mac) in `secondary`, on a 30pt target.
private struct LedgerAgentColumnIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .regular))
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
    }
}

/// The header buttons: `secondary`, ink and a faint rounded fill under the
/// pointer or a press.
private struct LedgerAgentColumnIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LedgerAgentColumnIconBody(configuration: configuration)
    }
}

private struct LedgerAgentColumnIconBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false

    var body: some View {
        configuration.label
            .foregroundStyle(hovering || configuration.isPressed ? BalancedPalette.ink : BalancedPalette.secondary)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(BalancedPalette.ink.opacity(configuration.isPressed ? 0.09 : hovering ? 0.05 : 0)))
            .onHover { hovering = $0 }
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
