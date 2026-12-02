import XCTest

// DIAGNOSTIC ONLY (IOS-32), never merged: films the 更多 menu opening and
// closing (real speed, then 10x slower) via the TABS_DIAG hook.
@MainActor
final class TabMenuDiagScreenshotTests: XCTestCase {
    func testFilmTabMenu() throws {
        let outputDir = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] ?? NSTemporaryDirectory()
        try FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["TABS_DIAG"] = "1"
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu(), app.debugDescription)
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30), app.debugDescription)
        let start = Date()
        var last = Data()
        var saved = 0
        while Date().timeIntervalSince(start) < 17 {
            let shot = XCUIScreen.main.screenshot().pngRepresentation
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if shot != last {
                try shot.write(to: URL(fileURLWithPath: outputDir + String(format: "/diag-%05d.png", ms)))
                saved += 1
                last = shot
            }
        }
        print("DIAG saved \(saved) frames")
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'ledger-tab-menu-'"))
        print("DIAG rows after close: \(rows.count)")
        for row in rows.allElementsBoundByIndex { print("DIAG row \(row.identifier) \(row.frame)") }
    }
}
