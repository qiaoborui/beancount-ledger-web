import XCTest

/// 导入 on a local ledger, under the app's own icon bar: the page the import
/// dock used to sit on top of the bar. Each test writes its screenshot to
/// `UI_SCREENSHOT_DIR` (CI's `ui-screenshots` artifact) first, then checks
/// that 选择账单文件 stays clear of the bar, so a failing run still shows
/// what it looked like.
///
/// Run on CI with
/// `gh workflow run ci.yml --ref <branch> -f ui_tests=true -f ui_tests_only=ImportLayoutUITests`.
@MainActor
final class ImportLayoutUITests: XCTestCase {
    func testLocalImportPageLight() throws {
        try captureLocalImportPage(dark: false)
    }

    func testLocalImportPageDark() throws {
        try captureLocalImportPage(dark: true)
    }

    private func captureLocalImportPage(dark: Bool) throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        // `-AppleInterfaceStyle Dark` does not change a SwiftUI app's
        // appearance; the simulator's own appearance does.
        XCUIDevice.shared.appearance = dark ? .dark : .light
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu(), app.debugDescription)
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.compactTab("更多").waitForExistence(timeout: 40), app.debugDescription)
        app.compactTab("更多").tap()
        let imports = app.buttons["more-imports"]
        XCTAssertTrue(imports.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !imports.isHittable { app.swipeUp() }
        imports.tap()

        let select = app.buttons["import-select-file"]
        XCTAssertTrue(select.waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        let name = dark ? "import-local-dark" : "import-local-light"
        capture(name)

        // Scrolled to the end, the last card must still rest above the dock.
        let content = app.collectionViews["import-history-content"]
        for _ in 0..<4 { content.swipeUp() }
        Thread.sleep(forTimeInterval: 0.6)
        capture(name + "-bottom")

        let bar = app.otherElements["ledger-icon-tab-bar"].firstMatch
        XCTAssertTrue(bar.exists, app.debugDescription)
        XCTAssertTrue(select.isHittable, "选择账单文件 is covered")
        XCTAssertLessThanOrEqual(select.frame.maxY, bar.frame.minY - 8,
                                 "选择账单文件 \(select.frame) overlaps the icon bar \(bar.frame)")
        #else
        throw XCTSkip("Simulator-only screenshot capture")
        #endif
    }

    private func capture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        guard let dir = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
    }
}
