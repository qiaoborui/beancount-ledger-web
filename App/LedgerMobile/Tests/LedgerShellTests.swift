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
}
#endif
