#if os(iOS)
import SwiftUI
import UIKit

/// 显示边栏 / 隐藏边栏 (⌃⌘S): the split view's sidebar, from the menu bar on a
/// Mac and from a hardware keyboard on an iPad (where the ⌘ list shows it).
/// It acts on the split view on screen; with none (a phone, behind the lock)
/// the command is there but disabled. An `ObservableObject`, which the menu
/// bar's commands observe.
@MainActor
final class LedgerSidebarCommand: ObservableObject {
    static let shared = LedgerSidebarCommand()

    /// A split view is on screen.
    @Published private(set) var available = false
    /// Its sidebar is folded away.
    @Published var hidden = false
    private weak var split: LedgerSplitController?

    func attach(_ split: LedgerSplitController, hidden: Bool) {
        self.split = split
        if !available { available = true }
        if self.hidden != hidden { self.hidden = hidden }
    }

    func detach(_ split: LedgerSplitController) {
        guard self.split === split else { return }
        self.split = nil
        available = false
    }

    func toggle() {
        split?.toggleSidebar()
    }
}

/// The menu bar's sidebar group (in 显示), in place of the one SwiftUI fills
/// for a `NavigationSplitView`, which this app's UIKit split view is not.
struct LedgerSidebarCommands: Commands {
    @ObservedObject var command = LedgerSidebarCommand.shared
    @ObservedObject var history = LedgerAgentHistoryColumnState.shared

    var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            Button(command.hidden ? String(localized: "显示边栏") : String(localized: "隐藏边栏")) {
                command.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .disabled(!command.available)
            // 账本助手's conversation column, on the page's right.
            Button(history.visible ? String(localized: "隐藏历史对话") : String(localized: "显示历史对话")) {
                history.toggle()
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .disabled(!history.available)
        }
    }
}

/// A button a page puts in the Mac window's toolbar, after the sidebar's
/// (`LedgerMacTitlebar.setPage`): an action, or a pull-down menu built again
/// when `menuKey` changes. Compared by what it shows.
struct LedgerMacToolbarButton: Equatable {
    let id: String
    var symbol: String
    var label: String
    var menuKey: String?
    var menu: (@MainActor () -> [UIMenuElement])?
    var action: (@MainActor () -> Void)?
    /// Drawn as this text rather than the symbol (the period, 完成).
    var title: String?
    var enabled = true

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.symbol == rhs.symbol && lhs.label == rhs.label && lhs.menuKey == rhs.menuKey
            && (lhs.menu == nil) == (rhs.menu == nil) && lhs.title == rhs.title && lhs.enabled == rhs.enabled
    }
}

/// What the page on screen shows in the Mac window's title bar: its title
/// (the window's own, at the leading edge of the content's side of the
/// toolbar) and its buttons at the trailing end, in the sidebar button's row.
struct LedgerMacToolbarPage: Equatable {
    var title: String?
    var buttons: [LedgerMacToolbarButton]
}

/// The Mac's window: no title over the pages (each page names itself in its
/// own bar, and the window's title drew over it), and a unified toolbar
/// whose leading button folds the sidebar, as in Mail or Notes; it follows
/// the sidebar's trailing edge while the sidebar shows. The pages' own
/// sidebar buttons are left out on a Mac. A page may put its title and its
/// buttons in the same row (`setPage`): 账本助手, and every root page through
/// its chrome (`LedgerMacWindowToolbar.swift`). Elsewhere this does nothing.
@MainActor
final class LedgerMacTitlebar: NSObject {
    static let shared = LedgerMacTitlebar()

    static var isMac: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// The system's own sidebar button, as Mail, Notes and Finder have it:
    /// drawn the Mac's way in the sidebar's part of the title bar, beside the
    /// window's buttons, rather than as one of the content's glass buttons.
    /// AppKit makes it; `adopt` points it at the split view on screen.
    nonisolated static let sidebarItem = NSToolbarItem.Identifier.toggleSidebar
    nonisolated static let toolbarIdentifier = NSToolbar.Identifier("com.qiaoborui.ledger.main")
    nonisolated static let pageItemPrefix = "com.qiaoborui.ledger.page."
    private weak var scene: UIWindowScene?
    #endif
    /// The page that put its title and buttons in the toolbar, and what it put.
    private weak var pageOwner: AnyObject?
    private var page: LedgerMacToolbarPage?

    /// Hides the window's title, for every page of the app.
    func hideTitle(in scene: UIWindowScene?) {
        #if targetEnvironment(macCatalyst)
        guard let titlebar = scene?.titlebar else { return }
        titlebar.titleVisibility = .hidden
        titlebar.toolbarStyle = .unified
        #endif
    }

    /// The toolbar with the sidebar's button, while the split view shows.
    func install(in scene: UIWindowScene?) {
        #if targetEnvironment(macCatalyst)
        guard let scene, let titlebar = scene.titlebar else { return }
        hideTitle(in: scene)
        self.scene = scene
        if titlebar.toolbar?.identifier != Self.toolbarIdentifier {
            let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            toolbar.allowsUserCustomization = false
            titlebar.toolbar = toolbar
        }
        titlebar.toolbar?.items.forEach(adopt)
        // The page on screen may have put its title there already.
        syncPage()
        #endif
    }

    func uninstall() {
        #if targetEnvironment(macCatalyst)
        if let titlebar = scene?.titlebar {
            titlebar.toolbar = nil
            titlebar.titleVisibility = .hidden
        }
        scene?.title = ""
        scene = nil
        #endif
    }

    /// A page's title and buttons in the toolbar's row, beside the sidebar's
    /// button, in place of a bar of the page's own; nil takes them away again,
    /// only if `owner` put them there. Elsewhere than on a Mac this does
    /// nothing.
    func setPage(_ new: LedgerMacToolbarPage?, owner: AnyObject) {
        #if targetEnvironment(macCatalyst)
        if new == nil {
            guard pageOwner === owner || pageOwner == nil else { return }
            pageOwner = nil
        } else {
            pageOwner = owner
        }
        guard new != page else { return }
        page = new
        syncPage()
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// The system's sidebar button sends `toggleSidebar:` up the responder
    /// chain, which reaches the split view only from inside it; this sends
    /// it to the one `LedgerSidebarCommand` holds, so it also works with
    /// nothing focused, and keeps the shell's own state in step.
    fileprivate func adopt(_ item: NSToolbarItem) {
        guard item.itemIdentifier == Self.sidebarItem else { return }
        item.target = self
        item.action = #selector(toggleSidebar(_:))
        item.toolTip = String(localized: "显示或隐藏边栏")
    }

    private var pageIdentifiers: [NSToolbarItem.Identifier] {
        (page?.buttons ?? []).map { NSToolbarItem.Identifier(Self.pageItemPrefix + $0.id) }
    }

    nonisolated private static func isPageItem(_ identifier: NSToolbarItem.Identifier) -> Bool {
        identifier.rawValue.hasPrefix(pageItemPrefix)
    }

    private func button(for identifier: NSToolbarItem.Identifier) -> LedgerMacToolbarButton? {
        page?.buttons.first { Self.pageItemPrefix + $0.id == identifier.rawValue }
    }

    /// Brings the window's title and the toolbar's page items to `page`.
    private func syncPage() {
        guard let scene, let titlebar = scene.titlebar else { return }
        scene.title = page?.title ?? ""
        titlebar.titleVisibility = page?.title == nil ? .hidden : .visible
        guard let toolbar = titlebar.toolbar, toolbar.identifier == Self.toolbarIdentifier else { return }
        let wanted = pageIdentifiers
        if toolbar.items.map(\.itemIdentifier).filter(Self.isPageItem) != wanted {
            for index in toolbar.items.indices.reversed() where Self.isPageItem(toolbar.items[index].itemIdentifier) {
                toolbar.removeItem(at: index)
            }
            for identifier in wanted { toolbar.insertItem(withItemIdentifier: identifier, at: toolbar.items.count) }
        }
        for item in toolbar.items where Self.isPageItem(item.itemIdentifier) { configure(item) }
    }

    private func configure(_ item: NSToolbarItem) {
        guard let button = button(for: item.itemIdentifier) else { return }
        if let title = button.title {
            item.image = nil
            item.title = title
        } else {
            item.title = ""
            item.image = UIImage(systemName: button.symbol)
        }
        item.label = button.label
        item.isEnabled = button.enabled
        item.toolTip = button.label
        item.isBordered = true
        if let menuItem = item as? NSMenuToolbarItem, let menu = button.menu {
            menuItem.itemMenu = UIMenu(children: menu())
        }
    }

    private func makePageItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        guard let button = button(for: identifier) else { return nil }
        let item: NSToolbarItem
        if button.menu != nil {
            let menuItem = NSMenuToolbarItem(itemIdentifier: identifier)
            menuItem.showsIndicator = false
            item = menuItem
        } else {
            item = NSToolbarItem(itemIdentifier: identifier)
            item.target = self
            item.action = #selector(pageItemClicked(_:))
        }
        configure(item)
        return item
    }

    @objc private func pageItemClicked(_ sender: Any?) {
        guard let item = sender as? NSToolbarItem else { return }
        button(for: item.itemIdentifier)?.action?()
    }
    #endif

    @objc func toggleSidebar(_ sender: Any?) {
        LedgerSidebarCommand.shared.toggle()
    }

    #if targetEnvironment(macCatalyst)
    /// What the window's title bar holds (tests).
    func contents(of scene: UIWindowScene?) -> (titleHidden: Bool, toolbar: String?, items: [String]) {
        let titlebar = scene?.titlebar
        return (titlebar?.titleVisibility == .hidden, titlebar?.toolbar?.identifier,
                titlebar?.toolbar?.items.map(\.itemIdentifier.rawValue) ?? [])
    }

    /// Clicks the toolbar's sidebar button (tests).
    func clickSidebarItem(in scene: UIWindowScene?) -> Bool {
        guard let item = scene?.titlebar?.toolbar?.items.first(where: { $0.itemIdentifier == Self.sidebarItem }),
              let action = item.action else { return false }
        return UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil)
    }
    #endif
}

#if targetEnvironment(macCatalyst)
extension LedgerMacTitlebar: NSToolbarDelegate {
    nonisolated func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let page = MainActor.assumeIsolated { pageIdentifiers }
        return [Self.sidebarItem, .primarySidebarTrackingSeparatorItemIdentifier, .flexibleSpace] + page
    }

    nonisolated func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    nonisolated func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                             willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if Self.isPageItem(itemIdentifier) {
            return MainActor.assumeIsolated { makePageItem(itemIdentifier) }
        }
        // The sidebar button is the system's, made by AppKit (`adopt`).
        return nil
    }

    nonisolated func toolbarWillAddItem(_ notification: Notification) {
        // AppKit calls this on the main thread; the item never leaves it.
        nonisolated(unsafe) let item = notification.userInfo?["item"] as? NSToolbarItem
        MainActor.assumeIsolated {
            guard let item else { return }
            adopt(item)
        }
    }
}
#endif
#endif
