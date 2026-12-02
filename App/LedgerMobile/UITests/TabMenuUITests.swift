import XCTest

/// The menus a held tab opens (`Tabs.Tab.contextMenu`, rows named
/// `ledger-tab-menu-<link>`) exist only while open. A closed menu used to stay
/// built, scaled down and clear above the bar, and its rows stayed in the
/// accessibility tree as small buttons there: VoiceOver could land on them, and
/// they covered controls near the bar for XCUITest (IOS-19, IOS-32).
@MainActor
final class TabMenuUITests: XCTestCase {
    func testClosedTabMenusLeaveNoRowsInTheAccessibilityTree() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu(), app.debugDescription)
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30), app.debugDescription)

        let more = app.compactTab("更多")
        XCTAssertTrue(more.waitForExistence(timeout: 10), app.debugDescription)
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'ledger-tab-menu-'"))
        XCTAssertEqual(rows.count, 0, "closed tab menus left rows in the tree:\n\(app.debugDescription)")

        // Holding 更多 opens its menu; letting go without choosing a row closes
        // it, and once it has finished closing its rows are gone again.
        more.press(forDuration: 1.5)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(rows.count, 0, "a menu that was opened and closed left rows in the tree:\n\(app.debugDescription)")
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }
}
