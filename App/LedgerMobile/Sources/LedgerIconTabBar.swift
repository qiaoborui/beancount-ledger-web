#if os(iOS)
import SwiftUI

/// The tabs of a local ledger on a phone: 账本助手 first, the chosen tabs,
/// then 更多, under one bar of icons. The bar and the pages are Sunnie
/// Kapar's Tabs (`Tabs.Root`, under `ThirdParty/Tabs`), on every iOS the app
/// runs on. On iOS 26 the bar's pill is the system's Liquid Glass lens: a
/// tap glides it, a finger can drag it along the row, and resting on an icon
/// lifts it and opens that tab's shortcuts in a glass panel, chosen in the
/// same touch. Before iOS 26 the pill springs from icon to icon and the
/// panel is the regular material.
///
/// Each tab keeps its navigation stack once it has been shown. The bar sits
/// over every page, which `Tabs.Root` gives the bar's height as bottom safe
/// area; it stays under the keyboard rather than above it.
struct LedgerIconTabs<Content: View>: View {
    let model: LedgerIconTabBarModel
    @ViewBuilder var content: (LedgerDestination) -> Content
    @State private var width: CGFloat = 0

    var body: some View {
        let items = LedgerGlassTabs.items(model)
        Tabs.Root(selection: selection) {
            for (index, destination) in model.destinations.enumerated() {
                tab(destination, item: items[index])
            }
        }
        .environment(\.tabsStyle, LedgerGlassTabs.style(count: model.destinations.count, width: width))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var selection: Binding<LedgerDestination> {
        let bar = self.model
        return Binding {
            bar.selection
        } set: { destination in
            guard destination != bar.selection else { return }
            LedgerFeedback.selection()
            bar.select(destination)
        }
    }

    private func tab(_ destination: LedgerDestination, item: TabsBar.Item) -> Tabs.Tab<LedgerDestination> {
        let tab = Tabs.Tab(LocalizedStringResource(stringLiteral: item.title), uiImage: item.image,
                           selectedUIImage: item.selectedImage, value: destination) {
            content(destination)
                .environment(\.ledgerIconTabBar, model)
                .environment(\.ledgerTabSelected, destination == model.selection)
        }
        let groups = model.menu(destination)
        guard !groups.isEmpty else { return tab }
        let perform = model.perform
        // What a held tab offers: the page's own actions first, then 记一笔
        // and 搜索, or for 更多 the pages that are not in the bar.
        return tab.contextMenu {
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    Divider().padding(.horizontal, 22).padding(.vertical, 4)
                }
                ForEach(group, id: \.self) { item in
                    Button {
                        perform(item)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: item.systemImage)
                                .font(.system(size: 17, weight: .regular))
                                .frame(width: 24)
                            Text(item.title).balancedFont(size: 16)
                        }
                        .foregroundStyle(BalancedPalette.ink)
                    }
                    .accessibilityIdentifier("ledger-tab-menu-\(item.identifier)")
                }
            }
        }
    }
}

/// A row of a held tab's menu.
enum LedgerTabMenuItem: Hashable {
    /// A `ledger://` link, as the widget and the icon menu open it.
    case link(LedgerQuickLink)
    /// 账本助手's 新对话.
    case newConversation
    /// 周报 / 月报 over the current page, the latest week first.
    case report

    var title: String {
        switch self {
        case let .link(link): link.title
        case .newConversation: String(localized: "新对话")
        case .report: String(localized: "周报 / 月报")
        }
    }

    var systemImage: String {
        switch self {
        case let .link(link): link.systemImage
        case .newConversation: "square.and.pencil"
        case .report: "doc.text"
        }
    }

    /// The row's accessibility identifier, after `ledger-tab-menu-`.
    var identifier: String {
        switch self {
        case let .link(link): link.rawValue
        case .newConversation: "new-conversation"
        case .report: "report"
        }
    }

    /// The link the row opens; nil for an action the shell runs itself.
    var url: URL? {
        switch self {
        case let .link(link): link.url
        case .newConversation: nil
        case .report: URL(string: "ledger://report")!
        }
    }
}

/// The bar's row height, for pages that make room for it themselves.
enum LedgerIconTabBar {
    static let height: CGFloat = 44
}

/// What the bar shows: its icons, and the spacing that fits the screen.
@MainActor
enum LedgerGlassTabs {
    private static var icons: [LedgerDestination: TabsBar.Item] = [:]

    /// Tabs' own spacing and pill (82pt apart, 66 by 40), narrowed when five
    /// tabs would not fit the row: the bar keeps 12pt from each edge, as the
    /// bar before it did.
    static func style(count: Int, width: CGFloat) -> TabsBar.Style {
        var style = TabsBar.Style()
        if width > 0, count > 0 {
            style.spacing = min(style.spacing, ((width - 24) / CGFloat(count)).rounded(.down))
            style.pillSize.width = min(style.pillSize.width, style.spacing - 6)
        }
        // Half Tabs' dim behind an open menu.
        style.menuDim = 0.1
        style.pillColor = pillColor
        style.tint = tint
        style.selectedTint = selectedTint
        return style
    }

    // Made once: a dynamic colour made again is a different colour, and a
    // style that never equals the last one makes the control rebuild its
    // icons on every update.
    static let pillColor = UIColor { traits in
        UIColor.ledgerThemed(.ink).resolvedColor(with: traits).withAlphaComponent(0.06)
    }
    private static let tint = UIColor.ledgerThemed(.meta)
    private static let selectedTint = UIColor.ledgerThemed(.ink)

    /// Made once per tab: the control rebuilds its icons whenever an item
    /// differs, and a symbol image made again is a different image.
    static func items(_ model: LedgerIconTabBarModel) -> [TabsBar.Item] {
        model.destinations.map { destination in
            var item = icons[destination] ?? icon(destination)
            icons[destination] = item
            item.hasMenu = !model.menu(destination).isEmpty
            return item
        }
    }

    private static func icon(_ destination: LedgerDestination) -> TabsBar.Item {
        let size = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        switch destination {
        case .agent:
            // The app's own mark, the same one over the greeting.
            let mark = LedgerTabMark.uiImage
            return TabsBar.Item(title: destination.barTitle, image: mark, selectedImage: mark)
        default:
            let name = destination == .settings ? "ellipsis" : destination.systemImage
            let image = UIImage(systemName: name, withConfiguration: size) ?? UIImage()
            // The filled symbol when selected, as the system tab bar does.
            let selected = UIImage(systemName: name + ".fill", withConfiguration: size) ?? image
            return TabsBar.Item(title: destination.barTitle, image: image, selectedImage: selected)
        }
    }

}

/// What the bar shows and how it changes tabs. The shell hands it to every
/// tab's page.
struct LedgerIconTabBarModel: Equatable {
    var destinations: [LedgerDestination]
    var selection: LedgerDestination
    var select: @MainActor (LedgerDestination) -> Void
    /// Runs a row of a held tab's menu. A row selects its tab first
    /// (`TabsMenu.pick`), so the action lands on that tab's page.
    var perform: @MainActor (LedgerTabMenuItem) -> Void = { _ in }

    /// What a long press on a tab offers, in groups a divider separates.
    /// 更多 lists the pages that are not in the bar. Every other tab offers
    /// its page's own action, if it has one, above 记一笔 and 搜索, the two
    /// things worth reaching from anywhere.
    func menu(_ destination: LedgerDestination) -> [[LedgerTabMenuItem]] {
        if destination == .settings {
            let pages = LedgerDestination.allCases
                .filter { !destinations.contains($0) && $0 != .search }
                .compactMap { LedgerQuickLink(rawValue: $0.rawValue) }
                .map(LedgerTabMenuItem.link)
            return pages.isEmpty ? [] : [pages]
        }
        let global: [LedgerTabMenuItem] = [.link(.record), .link(.search)]
        let own: [LedgerTabMenuItem] = switch destination {
        case .agent: [.newConversation]
        case .overview, .incomeExpense: [.report]
        // Bills come in through 导入; offered here unless it is a tab of its own.
        case .transactions: destinations.contains(.imports) ? [] : [.link(.imports)]
        default: []
        }
        return own.isEmpty ? [global] : [own, global]
    }

    /// What the bar shows. The shell builds a new model, with a new closure,
    /// each time it draws; compared by what it shows, the model left in the
    /// environment changes only with the tabs or the selection, and a page
    /// that reads it (账本助手, mid-reply) is not drawn again for nothing.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.destinations == rhs.destinations && lhs.selection == rhs.selection
    }
}

private struct LedgerIconTabBarKey: EnvironmentKey {
    // Computed: the model holds a closure, so it is not Sendable.
    static var defaultValue: LedgerIconTabBarModel? { nil }
}

private struct LedgerTabSelectedKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// The icon bar of the shell this page is a tab of; nil on iPad, on a
    /// remote ledger and on pages that are not a tab.
    var ledgerIconTabBar: LedgerIconTabBarModel? {
        get { self[LedgerIconTabBarKey.self] }
        set { self[LedgerIconTabBarKey.self] = newValue }
    }

    /// False while another tab is selected. A tab that is not shown is out
    /// of the window, so a page reads this when it is shown again.
    var ledgerTabSelected: Bool {
        get { self[LedgerTabSelectedKey.self] }
        set { self[LedgerTabSelectedKey.self] = newValue }
    }
}

extension View {
    /// The page's ground fading in behind the bar, so content scrolled under
    /// it does not show through.
    func ledgerIconTabBarGround() -> some View {
        background(alignment: .bottom) {
            LinearGradient(stops: [.init(color: BalancedPalette.page.opacity(0), location: 0),
                                   .init(color: BalancedPalette.page, location: 0.4)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.top, -20)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        }
    }
}
#endif
