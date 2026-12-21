#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import LedgerMobile

/// The shell's containers make each page once, the first time it is shown,
/// and keep it (and so its navigation stack) when another is selected.
@MainActor
final class LedgerShellTests: XCTestCase {
    private var window: UIWindow!

    override func setUp() async throws {
        try await super.setUp()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }

    private func item(_ title: String) -> TabsBar.Item {
        TabsBar.Item(title: title, image: UIImage(), selectedImage: UIImage())
    }

    func testIconTabsMakeEachPageOnceAndKeepIt() {
        var made: [String: Int] = [:]
        var controllers: [String: UIViewController] = [:]
        let pages = ["a", "b", "c"].map { value in
            TabsPage(value: value, item: item(value)) {
                made[value, default: 0] += 1
                let page = UIViewController()
                controllers[value] = page
                return page
            }
        }
        let tabs = TabsController<String>()
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        tabs.show(pages, selected: "a", style: TabsBar.Style())
        settle()
        XCTAssertEqual(made, ["a": 1], "only the selected page is made")
        XCTAssertTrue(tabs.selectedContent === controllers["a"])

        tabs.show(pages, selected: "b", style: TabsBar.Style())
        settle()
        tabs.show(pages, selected: "a", style: TabsBar.Style())
        settle()
        XCTAssertEqual(made, ["a": 1, "b": 1], "a page shown again is the one made before")
        XCTAssertTrue(tabs.selectedContent === controllers["a"])
    }

    func testIconTabsMakeTheOtherPagesWhenIdleAndShowThemLater() {
        var made: [String: Int] = [:]
        var controllers: [String: UIViewController] = [:]
        let pages = ["a", "b", "c"].map { value in
            TabsPage(value: value, item: item(value)) {
                made[value, default: 0] += 1
                let page = UIViewController()
                controllers[value] = page
                return page
            }
        }
        let tabs = TabsController<String>()
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        tabs.show(pages, selected: "a", style: TabsBar.Style())
        let deadline = Date().addingTimeInterval(5)
        while made.count < 3, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(made, ["a": 1, "b": 1, "c": 1])
        XCTAssertTrue(controllers["c"]?.view.superview?.isHidden == true, "a page made ahead stays hidden")

        tabs.show(pages, selected: "c", style: TabsBar.Style())
        settle()
        XCTAssertEqual(made, ["a": 1, "b": 1, "c": 1], "showing it uses the page made ahead")
        XCTAssertTrue(tabs.selectedContent === controllers["c"])
        XCTAssertFalse(controllers["c"]?.view.superview?.isHidden ?? true)
    }

    func testIconTabsGivePagesTheBarAsBottomSafeArea() {
        let page = UIViewController()
        let tabs = TabsController<String>()
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        tabs.show([TabsPage(value: "a", item: item("a")) { page }], selected: "a", style: TabsBar.Style())
        settle()
        XCTAssertGreaterThan(page.view.safeAreaInsets.bottom, window.safeAreaInsets.bottom,
                             "the bar's height is added to the page's bottom safe area")
    }

    func testSplitKeepsEachPageAcrossRows() {
        let state = LedgerShellState()
        var made: [LedgerDestination: Int] = [:]
        let split = LedgerSplitController(sidebar: UIViewController(), state: state)
        split.makePage = { destination in
            made[destination, default: 0] += 1
            return UIViewController()
        }
        window.rootViewController = split
        window.makeKeyAndVisible()
        split.show(.overview)
        split.show(.accounts)
        split.show(.overview)
        settle()
        XCTAssertEqual(made, [.overview: 1, .accounts: 1])
    }

    func testSplitSidebarToggleFoldsAndRestoresTheSidebar() {
        let state = LedgerShellState()
        let split = LedgerSplitController(sidebar: UIViewController(), state: state)
        // A regular width on the phone simulator, where the split view
        // would otherwise collapse.
        split.traitOverrides.horizontalSizeClass = .regular
        window.rootViewController = split
        window.makeKeyAndVisible()
        split.show(.overview)
        settle()
        state.toggleSidebar()
        settle()
        XCTAssertEqual(split.displayMode, .secondaryOnly)
        XCTAssertTrue(state.sidebarHidden)
        state.toggleSidebar()
        settle()
        XCTAssertNotEqual(split.displayMode, .secondaryOnly)
        XCTAssertFalse(state.sidebarHidden)
    }

    /// The menu bar's 显示/隐藏边栏 (⌃⌘S) acts on the split view on screen,
    /// names what it will do, and is disabled once the split view is gone.
    func testSidebarCommandFollowsTheSplitOnScreen() {
        let state = LedgerShellState()
        let split = LedgerSplitController(sidebar: UIViewController(), state: state)
        split.traitOverrides.horizontalSizeClass = .regular
        window.rootViewController = split
        window.makeKeyAndVisible()
        split.show(.overview)
        settle()
        let command = LedgerSidebarCommand.shared
        XCTAssertTrue(command.available)
        XCTAssertFalse(command.hidden)
        command.toggle()
        settle()
        XCTAssertEqual(split.displayMode, .secondaryOnly)
        XCTAssertTrue(command.hidden)
        XCTAssertTrue(state.sidebarHidden)
        command.toggle()
        settle()
        XCTAssertNotEqual(split.displayMode, .secondaryOnly)
        XCTAssertFalse(command.hidden)
        window.rootViewController = UIViewController()
        settle()
        XCTAssertFalse(command.available)
    }

    #if targetEnvironment(macCatalyst)
    /// A Mac's window: no title, and a toolbar whose leading button folds the
    /// sidebar; the sidebar's header has no button of its own there.
    func testMacWindowToolbarFoldsTheSidebar() throws {
        let state = LedgerShellState()
        let sidebar = UIViewController()
        let split = LedgerSplitController(sidebar: sidebar, state: state)
        window.rootViewController = split
        window.makeKeyAndVisible()
        split.show(.overview)
        settle()
        XCTAssertNil(sidebar.navigationItem.rightBarButtonItem)
        let titlebar = LedgerMacTitlebar.shared
        let scene = window.windowScene
        let shown = titlebar.contents(of: scene)
        XCTAssertTrue(shown.titleHidden)
        XCTAssertEqual(shown.toolbar, LedgerMacTitlebar.toolbarIdentifier)
        XCTAssertEqual(shown.items.first, LedgerMacTitlebar.sidebarItem.rawValue, "the sidebar's button leads")
        XCTAssertTrue(titlebar.clickSidebarItem(in: scene))
        settle()
        XCTAssertEqual(split.displayMode, .secondaryOnly)
        XCTAssertTrue(state.sidebarHidden)
        XCTAssertTrue(titlebar.clickSidebarItem(in: scene))
        settle()
        XCTAssertNotEqual(split.displayMode, .secondaryOnly)
        window.rootViewController = UIViewController()
        settle()
        let gone = titlebar.contents(of: scene)
        XCTAssertNil(gone.toolbar, "the toolbar leaves with the split view")
        XCTAssertTrue(gone.titleHidden)
    }

    /// A page (Pilot) puts its title and buttons in the toolbar's row, after
    /// the sidebar's button, and only that page takes them away again.
    func testMacWindowToolbarHoldsAPageTitleAndButtons() throws {
        let split = LedgerSplitController(sidebar: UIViewController(), state: LedgerShellState())
        window.rootViewController = split
        window.makeKeyAndVisible()
        split.show(.overview)
        settle()
        let titlebar = LedgerMacTitlebar.shared
        let scene = window.windowScene
        let owner = NSObject()
        let page = LedgerMacToolbarPage(title: "Conversation", buttons: [
            .init(id: "test-history", symbol: "clock.arrow.circlepath", label: "History", action: {}),
            .init(id: "test-more", symbol: "ellipsis.circle", label: "More", menuKey: "a", menu: { [] }),
        ])
        titlebar.setPage(page, owner: owner)
        let prefix = LedgerMacTitlebar.pageItemPrefix
        var shown = titlebar.contents(of: scene)
        XCTAssertFalse(shown.titleHidden, "the page's title is the window's")
        XCTAssertEqual(shown.items.first, LedgerMacTitlebar.sidebarItem.rawValue, "the sidebar's button still leads")
        XCTAssertEqual(Array(shown.items.suffix(2)), [prefix + "test-history", prefix + "test-more"])
        titlebar.setPage(nil, owner: NSObject())
        XCTAssertEqual(titlebar.contents(of: scene).items.last, prefix + "test-more", "another page leaves them")
        titlebar.setPage(nil, owner: owner)
        shown = titlebar.contents(of: scene)
        XCTAssertTrue(shown.titleHidden)
        XCTAssertFalse(shown.items.contains { $0.hasPrefix(prefix) })
        window.rootViewController = UIViewController()
        settle()
    }
    #endif
}
#endif
