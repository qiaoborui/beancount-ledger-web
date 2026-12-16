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

    var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            Button(command.hidden ? String(localized: "显示边栏") : String(localized: "隐藏边栏")) {
                command.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .disabled(!command.available)
        }
    }
}

/// The Mac's window: no title over the pages (each page names itself in its
/// own bar, and the window's title drew over it), and a unified toolbar
/// whose leading button folds the sidebar, as in Mail or Notes; it follows
/// the sidebar's trailing edge while the sidebar shows. The pages' own
/// sidebar buttons are left out on a Mac. Elsewhere this does nothing.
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
    nonisolated static let sidebarItem = NSToolbarItem.Identifier("com.qiaoborui.ledger.sidebar")
    nonisolated static let toolbarIdentifier = NSToolbar.Identifier("com.qiaoborui.ledger.main")
    private weak var scene: UIWindowScene?
    #endif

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
        guard titlebar.toolbar?.identifier != Self.toolbarIdentifier else { return }
        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        titlebar.toolbar = toolbar
        #endif
    }

    func uninstall() {
        #if targetEnvironment(macCatalyst)
        scene?.titlebar?.toolbar = nil
        scene = nil
        #endif
    }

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
        [Self.sidebarItem, .primarySidebarTrackingSeparatorItemIdentifier, .flexibleSpace]
    }

    nonisolated func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    nonisolated func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                             willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard itemIdentifier == Self.sidebarItem else { return nil }
        return MainActor.assumeIsolated {
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.image = UIImage(systemName: "sidebar.left")
            item.label = String(localized: "边栏")
            item.toolTip = String(localized: "显示或隐藏边栏")
            item.isBordered = true
            item.target = self
            item.action = #selector(toggleSidebar(_:))
            return item
        }
    }
}
#endif
#endif
