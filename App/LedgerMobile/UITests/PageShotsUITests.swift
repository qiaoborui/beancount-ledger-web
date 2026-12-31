import XCTest

/// Pictures of a page in each of its states, and the frames of its rows, to
/// compare a page before and after it is rebuilt (SwiftUI to UIKit). Run it
/// on both commits with CI's `ui_tests_only: PageShotsUITests` and compare the
/// two `ui-screenshots` artifacts. Made-up data only (`--safe-preview`).
///
/// Skipped unless `UI_SCREENSHOT_DIR` says where to write.
@MainActor
final class PageShotsUITests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set UI_SCREENSHOT_DIR to write the page shots.")
        }
        directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        continueAfterFailure = true
    }

    override func tearDown() async throws {
        XCUIDevice.shared.appearance = .light
    }

    private func launch(_ textSize: String = "UICTContentSizeCategoryL", _ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--safe-preview", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-UIPreferredContentSizeCategoryName", textSize] + extra
        app.launch()
        XCTAssertTrue(app.staticTexts["财务概览"].firstMatch.waitForExistence(timeout: 30))
        return app
    }

    private func shoot(_ name: String, settle: TimeInterval = 0.8) {
        Thread.sleep(forTimeInterval: settle)
        let data = XCUIScreen.main.screenshot().pngRepresentation
        XCTAssertNoThrow(try data.write(to: directory.appendingPathComponent(name + ".png")))
    }

    /// The label and frame of every element whose identifier starts with `prefix`.
    private func writeFrames(_ app: XCUIApplication, prefix: String, name: String) {
        let elements = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
        let lines = elements.map { "\($0.identifier)\t\($0.elementType.rawValue)\t\($0.label)\t\($0.frame)" }
        XCTAssertNoThrow(try lines.joined(separator: "\n").write(
            to: directory.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8))
    }

    private func openTransactions(_ app: XCUIApplication) -> XCUIElement {
        app.compactTab("流水").tap()
        let row = app.descendants(matching: .any)["transaction-row-88"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        return row
    }

    func testTransactions() {
        for (appearance, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            XCUIDevice.shared.appearance = appearance
            let app = launch()
            _ = openTransactions(app)
            shoot("transactions-\(name)-top")
            app.swipeUp(velocity: .slow)
            shoot("transactions-\(name)-scrolled")
            app.terminate()
        }
    }

    func testTransactionsStates() {
        XCUIDevice.shared.appearance = .light
        let app = launch()
        let row = openTransactions(app)
        writeFrames(app, prefix: "transaction-", name: "transactions-frames")

        row.swipeLeft(velocity: .slow)
        shoot("transactions-swipe-left")
        app.staticTexts["流水"].firstMatch.tap()
        row.swipeRight(velocity: .slow)
        shoot("transactions-swipe-right")
        app.staticTexts["流水"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.6)

        row.press(forDuration: 1)
        shoot("transactions-context-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.75)).tap()
        Thread.sleep(forTimeInterval: 0.8)

        app.buttons["transaction-actions"].firstMatch.tap()
        app.buttons["transaction-tag-selection"].firstMatch.tap()
        let selectable = app.descendants(matching: .any)["transaction-select-row-88"].firstMatch
        if selectable.waitForExistence(timeout: 5) { selectable.tap() }
        shoot("transactions-selecting")
        writeFrames(app, prefix: "transaction-", name: "transactions-selecting-frames")
        app.buttons["完成多选"].firstMatch.tap()

        app.terminate()
    }

    func testTransactionsFilters() {
        XCUIDevice.shared.appearance = .light
        let app = launch()
        _ = openTransactions(app)
        let kinds = app.descendants(matching: .any)["transaction-kind-filter"].firstMatch.buttons
        let expense = kinds.matching(NSPredicate(format: "label BEGINSWITH '支出、'")).firstMatch
        expense.tap()
        shoot("transactions-expense")
        XCTAssertTrue(expense.isSelected)
        kinds.matching(NSPredicate(format: "label BEGINSWITH '全部、'")).firstMatch.tap()

        let search = app.textFields["transaction-quick-search"].firstMatch
        search.tap()
        search.typeText("999")
        shoot("transactions-search-empty", settle: 1.5)
        // Still being typed in after its results came.
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        search.typeText("9")
        XCTAssertEqual(search.value as? String, "9999")
        app.terminate()
    }

    func testTransactionsLargeText() {
        XCUIDevice.shared.appearance = .light
        for (size, name) in [("UICTContentSizeCategoryXXXL", "xxxl"), ("UICTContentSizeCategoryAccessibilityL", "ax")] {
            let app = launch(size)
            app.compactTab("流水").tap()
            XCTAssertTrue(app.textFields["transaction-quick-search"].firstMatch.waitForExistence(timeout: 10))
            shoot("transactions-\(name)")
            app.terminate()
        }
    }

    // MARK: 账户

    private func openAccounts(_ app: XCUIApplication) {
        app.compactTab("账户").tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'account-group-'"))
            .firstMatch.waitForExistence(timeout: 10))
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    func testAccounts() {
        for (appearance, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            XCUIDevice.shared.appearance = appearance
            let app = launch()
            openAccounts(app)
            shoot("accounts-\(name)-top", settle: 1.5)
            if name == "light" { writeFrames(app, prefix: "account", name: "accounts-frames") }
            element(app, "account-group-cash").tap()
            shoot("accounts-\(name)-open")
            if name == "light" { writeFrames(app, prefix: "account", name: "accounts-open-frames") }
            app.swipeUp(velocity: .slow)
            shoot("accounts-\(name)-scrolled")
            app.terminate()
        }
    }

    func testAccountsStates() {
        XCUIDevice.shared.appearance = .light
        let app = launch()
        openAccounts(app)
        app.buttons["3月"].firstMatch.tap()
        shoot("accounts-range")
        app.buttons.matching(NSPredicate(format: "label == '隐藏金额'")).firstMatch.tap()
        shoot("accounts-hidden")
        app.buttons.matching(NSPredicate(format: "label == '显示金额'")).firstMatch.tap()

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '资金'")).firstMatch.tap()
        shoot("accounts-cash")
        app.swipeUp(velocity: .slow)
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'account-link-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.press(forDuration: 1)
        shoot("accounts-context-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.75)).tap()
        Thread.sleep(forTimeInterval: 0.6)
        row.swipeLeft(velocity: .slow)
        shoot("accounts-swipe-left")
        app.terminate()
    }

    func testAccountsLargeText() {
        XCUIDevice.shared.appearance = .light
        for (size, name) in [("UICTContentSizeCategoryXXXL", "xxxl"), ("UICTContentSizeCategoryAccessibilityL", "ax")] {
            let app = launch(size)
            openAccounts(app)
            app.swipeUp(velocity: .slow)
            element(app, "account-group-cash").tap()
            shoot("accounts-\(name)")
            app.terminate()
        }
    }

    // MARK: 账户详情

    private func openDaily(_ app: XCUIApplication) {
        openAccounts(app)
        app.swipeUp(velocity: .slow)
        element(app, "account-group-cash").tap()
        let row = element(app, "account-link-Assets:Bank:Daily-CNY")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.staticTexts["账户流水"].firstMatch.waitForExistence(timeout: 10))
    }

    func testAccountDetail() {
        for (appearance, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            XCUIDevice.shared.appearance = appearance
            let app = launch()
            openDaily(app)
            shoot("detail-\(name)-top", settle: 1.5)
            if name == "light" { writeFrames(app, prefix: "account-", name: "detail-frames") }
            swipeUpBesideChart(app)
            shoot("detail-\(name)-scrolled")
            if name == "light" {
                writeFrames(app, prefix: "account-", name: "detail-scrolled-frames")
                let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'account-history-row-'"))
                    .firstMatch
                row.press(forDuration: 1)
                shoot("detail-context-menu")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.9)).tap()
                Thread.sleep(forTimeInterval: 0.8)
                row.tap()
                shoot("detail-pushed")
            }
            app.terminate()
        }
    }

    func testAccountDetailStates() {
        XCUIDevice.shared.appearance = .light
        let app = launch()
        openAccounts(app)
        app.buttons.matching(NSPredicate(format: "label == '隐藏金额'")).firstMatch.tap()
        swipeUpBesideChart(app)
        element(app, "account-group-credit").tap()
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'account-link-Liabilities'")).firstMatch.tap()
        shoot("detail-hidden", settle: 2)
        app.terminate()

        let again = launch()
        openDaily(again)
        element(again, "account-balance-trend-chart").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        shoot("detail-chart-selected")
        again.terminate()
    }

    func testAccountDetailLargeText() {
        XCUIDevice.shared.appearance = .light
        for (size, name) in [("UICTContentSizeCategoryXXXL", "xxxl"), ("UICTContentSizeCategoryAccessibilityL", "ax")] {
            let app = launch(size)
            openDaily(app)
            shoot("detail-\(name)", settle: 1.5)
            swipeUpBesideChart(app)
            shoot("detail-\(name)-scrolled")
            app.terminate()
        }
    }

    // MARK: 对账

    private func writeTexts(_ app: XCUIApplication, name: String) {
        let elements = app.staticTexts.allElementsBoundByIndex + app.buttons.allElementsBoundByIndex + app.textFields.allElementsBoundByIndex
        let lines = elements.map { "\($0.identifier)\t\($0.label)\t\($0.frame)" }
        XCTAssertNoThrow(try lines.joined(separator: "\n").write(
            to: directory.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8))
    }

    private func openReconciliation(_ app: XCUIApplication) {
        openAccounts(app)
        app.buttons["账户操作"].firstMatch.tap()
        app.buttons["账户对账"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'reconciliation-row-'"))
            .firstMatch.waitForExistence(timeout: 10))
    }

    func testReconciliation() {
        for (appearance, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            XCUIDevice.shared.appearance = appearance
            let app = launch()
            openReconciliation(app)
            shoot("reconcile-\(name)", settle: 1.5)
            if name == "light" { writeTexts(app, name: "reconcile-frames") }
            element(app, "reconciliation-row-Assets:Bank:Daily").tap()
            shoot("reconcile-\(name)-form", settle: 2)
            if name == "light" { writeTexts(app, name: "reconcile-form-frames") }
            app.swipeUp(velocity: .slow)
            shoot("reconcile-\(name)-form-scrolled")
            app.terminate()
        }
    }

    func testReconciliationStates() {
        XCUIDevice.shared.appearance = .light
        let app = launch()
        openReconciliation(app)
        element(app, "reconciliation-filter-待对账").tap()
        shoot("reconcile-pending")
        element(app, "reconciliation-filter-异常").tap()
        shoot("reconcile-error")
        element(app, "reconciliation-filter-全部").tap()
        app.swipeDown(velocity: .slow)
        shoot("reconcile-pulled")
        element(app, "reconciliation-row-Assets:Bank:Daily").tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("1")
        shoot("reconcile-form-typing")
        app.swipeDown()
        shoot("reconcile-form-changed")
        app.swipeUp(velocity: .slow)
        shoot("reconcile-form-changed-scrolled")
        app.terminate()
    }

    func testReconciliationLargeText() {
        XCUIDevice.shared.appearance = .light
        for (size, name) in [("UICTContentSizeCategoryXXXL", "xxxl"), ("UICTContentSizeCategoryAccessibilityL", "ax")] {
            let app = launch(size)
            openReconciliation(app)
            shoot("reconcile-\(name)")
            element(app, "reconciliation-row-Assets:Bank:Daily").tap()
            shoot("reconcile-\(name)-form", settle: 1.5)
            app.terminate()
        }
    }

    // MARK: 搜索

    private func searchField(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "placeholderValue == '搜索整个账本' OR label == '搜索整个账本'")).firstMatch
    }

    private func openSearch(_ app: XCUIApplication) {
        app.compactTab("搜索").tap()
        XCTAssertTrue(app.staticTexts["可以搜什么"].waitForExistence(timeout: 10))
    }

    private func search(_ app: XCUIApplication, _ text: String) {
        let field = searchField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        clearSearch(app)
        field.typeText(text + "\n")
    }

    /// Empties the field, which keeps what was typed before.
    private func clearSearch(_ app: XCUIApplication) {
        let clear = app.buttons["清除文本"]
        if clear.waitForExistence(timeout: 2) { clear.tap() }
    }

    func testSearch() {
        for (appearance, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            XCUIDevice.shared.appearance = appearance
            let app = launch()
            openSearch(app)
            shoot("search-\(name)-start", settle: 1.5)
            if name == "light" { writeTexts(app, name: "search-start-frames") }
            search(app, "a")
            shoot("search-\(name)-results", settle: 2)
            if name == "light" { writeTexts(app, name: "search-results-frames") }
            app.swipeUp(velocity: .slow)
            shoot("search-\(name)-results-scrolled")
            if name == "light" { writeTexts(app, name: "search-results-scrolled-frames") }
            app.terminate()
        }
    }

    func testSearchStates() {
        XCUIDevice.shared.appearance = .light
        let app = launch()
        openSearch(app)
        search(app, "城市")
        let row = element(app, "transaction-row-88")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        shoot("search-transactions", settle: 1.5)
        writeTexts(app, name: "search-transactions-frames")
        app.swipeUp(velocity: .fast)
        app.swipeUp(velocity: .fast)
        shoot("search-pages", settle: 1.5)
        writeTexts(app, name: "search-pages-frames")
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.press(forDuration: 1.2)
        shoot("search-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        row.tap()
        shoot("search-opened", settle: 1.5)
        app.navigationBars.buttons.firstMatch.tap()
        searchField(app).tap()
        clearSearch(app)
        shoot("search-recent-rows", settle: 1.5)
        writeTexts(app, name: "search-recent-rows-frames")
        search(app, "learning")
        let tag = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'global-search-tag-'")).firstMatch
        if tag.waitForExistence(timeout: 5) {
            shoot("search-tags")
            writeTexts(app, name: "search-tags-frames")
            tag.tap()
            shoot("search-tag-page", settle: 1.5)
            writeTexts(app, name: "search-tag-page-frames")
            app.navigationBars.buttons.firstMatch.tap()
        }
        search(app, "不存在")
        shoot("search-empty", settle: 1.5)
        app.terminate()
        let again = launch()
        openSearch(again)
        shoot("search-recent", settle: 1.5)
        writeTexts(again, name: "search-recent-frames")
        element(again, "global-search-filters").tap()
        shoot("search-filter-sheet", settle: 1.5)
        writeTexts(again, name: "search-filter-frames")
        again.switches["global-search-date-filter"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        shoot("search-filter-sheet-dates")
        again.terminate()
    }

    func testSearchLargeText() {
        XCUIDevice.shared.appearance = .light
        for (size, name) in [("UICTContentSizeCategoryXXXL", "xxxl"), ("UICTContentSizeCategoryAccessibilityL", "ax")] {
            let app = launch(size)
            openSearch(app)
            shoot("search-\(name)-start", settle: 1.5)
            search(app, "城市")
            shoot("search-\(name)-results", settle: 2)
            search(app, "a")
            shoot("search-\(name)-kinds", settle: 2)
            app.terminate()
        }
    }

    // MARK: 待整理

    private func openPending(_ textSize: String = "UICTContentSizeCategoryL") -> XCUIApplication {
        let app = launch(textSize, ["--pending-ui-testing"])
        app.buttons["test-open-pending-inbox"].tap()
        XCTAssertTrue(app.staticTexts["待整理金额"].waitForExistence(timeout: 10))
        return app
    }

    func testPending() {
        for (appearance, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            XCUIDevice.shared.appearance = appearance
            let app = openPending()
            shoot("pending-\(name)", settle: 1.5)
            if name == "light" { writeTexts(app, name: "pending-frames") }
            app.staticTexts["街角小店"].press(forDuration: 1.2)
            shoot("pending-\(name)-menu")
            app.terminate()
        }
    }

    func testPendingStates() {
        XCUIDevice.shared.appearance = .light
        let app = openPending()
        for filter in ["未分类", "待核对", "缺商户"] {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", filter)).firstMatch.tap()
            shoot("pending-\(filter)")
        }
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '全部'")).firstMatch.tap()
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '一家名字'")).firstMatch.swipeLeft(velocity: .slow)
        shoot("pending-swiped")
        app.staticTexts["退回款"].tap()
        app.staticTexts["退回款"].tap()
        shoot("pending-category-sheet", settle: 1.5)
        app.terminate()
        for (size, name) in [("UICTContentSizeCategoryXXXL", "xxxl"), ("UICTContentSizeCategoryAccessibilityL", "ax")] {
            let app = openPending(size)
            shoot("pending-\(name)", settle: 1.5)
            app.terminate()
        }
    }

    private func openMore(_ textSize: String = "UICTContentSizeCategoryL") -> XCUIApplication {
        let app = launch(textSize)
        app.compactTab("更多").tap()
        XCTAssertTrue(app.descendants(matching: .any)["more-settings"].firstMatch.waitForExistence(timeout: 10))
        return app
    }

    private func scrollToMoreEnd(_ app: XCUIApplication) {
        for _ in 0..<4 { app.swipeUp() }
    }

    func testMore() {
        for (appearance, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            XCUIDevice.shared.appearance = appearance
            let app = openMore()
            shoot("more-\(name)-top")
            if name == "light" { writeTexts(app, name: "more-frames") }
            scrollToMoreEnd(app)
            shoot("more-\(name)-end")
            app.terminate()
        }
        XCUIDevice.shared.appearance = .light
        for (size, name) in [("UICTContentSizeCategoryXXXL", "xxxl"), ("UICTContentSizeCategoryAccessibilityL", "ax")] {
            let app = openMore(size)
            shoot("more-\(name)-top")
            app.swipeUp(velocity: .slow)
            shoot("more-\(name)-scrolled")
            app.terminate()
        }
    }

    /// Editing the page: hide, pin, unpin, and the standard layout again.
    func testMoreEditing() {
        XCUIDevice.shared.appearance = .light
        let app = openMore()
        func tap(_ identifier: String) { app.descendants(matching: .any)[identifier].firstMatch.tap() }
        scrollToMoreEnd(app)
        tap("more-edit")
        shoot("more-editing-end")
        tap("more-hide-query")
        tap("more-pin-categories")
        shoot("more-editing-changed")
        for _ in 0..<4 { app.swipeDown() }
        shoot("more-editing-top")
        writeTexts(app, name: "more-editing-frames")
        tap("more-edit-done")
        shoot("more-three-across")
        scrollToMoreEnd(app)
        shoot("more-hidden-count")
        tap("more-edit")
        tap("more-reset-layout")
        tap("more-edit")
        shoot("more-reset")
    }

    /// 设置 of a fresh local ledger: the previews' session has no local rows.
    private func openSettings(_ textSize: String = "UICTContentSizeCategoryL", environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = environment
        app.launchArguments = ["--local-ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-UIPreferredContentSizeCategoryName", textSize]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].firstMatch.waitForExistence(timeout: 40))
        app.compactTab("更多").tap()
        let settings = app.descendants(matching: .any)["more-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings-overview-sections"].firstMatch.waitForExistence(timeout: 10))
        return app
    }

    /// Pictures of a page from its top to its end, `pages` screens at most.
    private func shootDown(_ app: XCUIApplication, _ name: String, pages: Int) {
        shoot("\(name)-0")
        writeTexts(app, name: "\(name)-frames-0")
        for page in 1..<max(pages, 1) {
            app.swipeUp(velocity: .slow)
            shoot("\(name)-\(page)", settle: 1.5)
            writeTexts(app, name: "\(name)-frames-\(page)")
        }
    }

    func testSettings() {
        XCUIDevice.shared.appearance = .light
        var app = openSettings()
        shootDown(app, "settings-light", pages: 5)
        app.terminate()
        XCUIDevice.shared.appearance = .dark
        app = openSettings()
        shootDown(app, "settings-dark", pages: 2)
        app.terminate()
        XCUIDevice.shared.appearance = .light
        for (size, name) in [("UICTContentSizeCategoryXXXL", "xxxl"), ("UICTContentSizeCategoryAccessibilityL", "ax")] {
            app = openSettings(size)
            shootDown(app, "settings-\(name)", pages: 3)
            app.terminate()
        }
    }

    /// The rows that change in place: a switch, the menu, and a picker's sheet.
    func testSettingsStates() {
        XCUIDevice.shared.appearance = .light
        let app = openSettings()
        let cover = app.descendants(matching: .any)["settings-local-privacy-cover"].firstMatch
        cover.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        shoot("settings-switch-off")
        cover.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let launchPage = app.descendants(matching: .any)["settings-launch-page"].firstMatch
        if launchPage.exists {
            launchPage.tap()
            shoot("settings-launch-menu")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        }
        app.descendants(matching: .any)["settings-app-language"].firstMatch.tap()
        shoot("settings-language-sheet")
    }

    /// The pages 设置 opens, each from its row.
    func testSettingsPages() {
        XCUIDevice.shared.appearance = .light
        let app = openSettings()
        for identifier in ["settings-bookkeeping-reminder", "settings-local-files", "settings-prices", "local-storage-settings",
                           "local-backup-settings", "settings-diagnostics", "settings-acknowledgements"] {
            let row = app.descendants(matching: .any)[identifier].firstMatch
            for _ in 0..<6 where !(row.exists && row.isHittable && row.frame.maxY < app.frame.height - 110) { app.swipeUp(velocity: .slow) }
            row.tap()
            shootDown(app, "page-\(identifier)", pages: 3)
            app.navigationBars.buttons.element(boundBy: 0).tap()
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// 提醒 with everything on: times, pickers and the weekdays.
    func testReminders() {
        XCUIDevice.shared.appearance = .light
        let app = openSettings()
        let row = app.descendants(matching: .any)["settings-bookkeeping-reminder"].firstMatch
        for _ in 0..<6 where !(row.exists && row.isHittable && row.frame.maxY < app.frame.height - 110) { app.swipeUp(velocity: .slow) }
        row.tap()
        for toggle in ["reminders-import-toggle", "reminders-bookkeeping-toggle"] {
            app.switches[toggle].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            shoot(toggle, settle: 1.5)
        }
        app.descendants(matching: .any)["reminders-bookkeeping-repeat"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        shoot("reminders-repeat-menu")
        app.buttons["自定义"].firstMatch.tap()
        shoot("reminders-custom", settle: 1.5)
        writeTexts(app, name: "reminders-frames")
    }

    /// The local ledger's own pages with something in them: a Git address
    /// saved, a file open, and the sheet that renames the ledger.
    func testLocalLedgerPages() {
        XCUIDevice.shared.appearance = .light
        let app = openSettings()
        func open(_ identifier: String) {
            let row = app.descendants(matching: .any)[identifier].firstMatch
            for _ in 0..<6 where !(row.exists && row.isHittable && row.frame.maxY < app.frame.height - 110) { app.swipeUp(velocity: .slow) }
            row.tap()
        }
        func back() {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            Thread.sleep(forTimeInterval: 1)
        }
        open("settings-local-files")
        app.buttons["main.bean"].firstMatch.tap()
        shoot("local-file-editor", settle: 1.5)
        back()
        app.buttons["准备导出账本"].firstMatch.tap()
        shootDown(app, "local-files-exported", pages: 1)
        back()
        open("local-storage-settings")
        let address = app.textFields["local-git-url"].firstMatch
        address.tap()
        shoot("local-storage-keyboard", settle: 1.5)
        address.typeText("https://example.invalid/ledger.git\n")
        shoot("local-storage-filled", settle: 1.5)
        let save = app.buttons["local-git-save"].firstMatch
        for _ in 0..<4 where !(save.isHittable && save.frame.maxY < app.frame.height - 110) { app.swipeUp(velocity: .slow) }
        save.tap()
        Thread.sleep(forTimeInterval: 2)
        for _ in 0..<3 { app.swipeDown(velocity: .fast) }
        shootDown(app, "local-storage-saved", pages: 4)
        back()
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        open("settings-edit-current-ledger")
        shootDown(app, "local-edit-ledger", pages: 1)
        app.textFields["edit-ledger-name"].firstMatch.tap()
        shoot("local-edit-ledger-keyboard", settle: 1.5)
    }

    /// 周期记账: empty, the form, two due bills, one of them open, and the
    /// form of a kept bill; `large` at an accessibility text size.
    func testRecurring() { shootRecurring("recurring", textSize: "UICTContentSizeCategoryL") }

    func testRecurringLarge() { shootRecurring("recurring-large", textSize: "UICTContentSizeCategoryAccessibilityL") }

    private func shootRecurring(_ name: String, textSize: String) {
        XCUIDevice.shared.appearance = .light
        let app = openSettings(textSize)
        app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == '返回上一页'")).firstMatch.tap()
        let entry = app.descendants(matching: .any)["more-recurring"].firstMatch
        for _ in 0..<6 where !(entry.exists && entry.isHittable && entry.frame.maxY < app.frame.height - 110) { app.swipeUp(velocity: .slow) }
        entry.tap()
        XCTAssertTrue(app.buttons["recurring-empty-add"].firstMatch.waitForExistence(timeout: 10))
        shootDown(app, "\(name)-empty", pages: 1)
        func reveal(_ element: XCUIElement) {
            for _ in 0..<6 where !(element.exists && element.isHittable && element.frame.maxY < app.frame.height - 60) { app.swipeUp(velocity: .slow) }
        }
        for (index, bill) in [("房租", "3500"), ("视频会员", "25")].enumerated() {
            app.descendants(matching: .any)["recurring-add"].firstMatch.tap()
            let field = app.textFields["recurring-name"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            if index == 0 { shootDown(app, "\(name)-form", pages: 2) }
            for _ in 0..<2 where index == 0 { app.swipeDown(velocity: .slow) }
            field.tap()
            field.typeText(bill.0)
            if index == 0 { shoot("\(name)-keyboard", settle: 1.5) }
            let amount = app.textFields["recurring-amount"].firstMatch
            amount.tap()
            amount.typeText(bill.1)
            app.toolbars.buttons["完成"].firstMatch.tap()
            let to = app.descendants(matching: .any)["recurring-to"].firstMatch
            reveal(to)
            to.tap()
            let choice = app.descendants(matching: .any)["account-choice-Expenses:Food"].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 10))
            choice.tap()
            app.descendants(matching: .any)["recurring-save"].firstMatch.tap()
            XCTAssertTrue(app.descendants(matching: .any)["recurring-due-\(bill.0)"].firstMatch.waitForExistence(timeout: 30))
        }
        shootDown(app, "\(name)-list", pages: 2)
        let reminder = app.switches["recurring-reminder-toggle"].firstMatch
        reveal(reminder)
        reminder.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        app.swipeUp(velocity: .slow)
        shootDown(app, "\(name)-reminder", pages: 1)
        for _ in 0..<3 { app.swipeDown(velocity: .fast) }
        app.descendants(matching: .any)["recurring-due-房租"].firstMatch.tap()
        XCTAssertTrue(app.textFields["recurring-record-amount"].firstMatch.waitForExistence(timeout: 10))
        shootDown(app, "\(name)-record", pages: 1)
        app.navigationBars.buttons["取消"].firstMatch.tap()
        let rule = app.descendants(matching: .any)["recurring-rule-视频会员"].firstMatch
        reveal(rule)
        rule.tap()
        let ends = app.switches["recurring-ends"].firstMatch
        XCTAssertTrue(app.textFields["recurring-name"].firstMatch.waitForExistence(timeout: 10))
        reveal(ends)
        ends.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        app.swipeUp(velocity: .slow)
        shootDown(app, "\(name)-edit", pages: 1)
    }

    /// 分类管理: the empty page, the form, the grids, the editor, a closed
    /// category, a search and Pilot's sheet.
    func testCategories() { shootCategories("categories", textSize: "UICTContentSizeCategoryL") }

    func testCategoriesLarge() { shootCategories("categories-large", textSize: "UICTContentSizeCategoryAccessibilityL") }

    private func shootCategories(_ name: String, textSize: String) {
        XCUIDevice.shared.appearance = .light
        let app = openSettings(textSize, environment: ["LEDGER_TEST_AGENT_KEY": "ui-test-key", "LEDGER_TEST_ASSISTANT_ACCESS": "lifetime"])
        func find(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier].firstMatch }
        func reveal(_ identifier: String) {
            let element = find(identifier)
            for _ in 0..<6 where !(element.exists && element.isHittable && element.frame.maxY < app.frame.height - 110) { app.swipeUp(velocity: .slow) }
        }
        func top() { for _ in 0..<3 { app.swipeDown(velocity: .fast) } }
        app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == '返回上一页'")).firstMatch.tap()
        reveal("more-categories")
        find("more-categories").tap()
        XCTAssertTrue(find("category-search").waitForExistence(timeout: 10))
        shootDown(app, "\(name)-page", pages: 3)
        top()
        find("category-kind-Income").tap()
        shoot("\(name)-income")
        find("category-kind-Expenses").tap()

        find("category-add").tap()
        XCTAssertTrue(find("category-add-parent").waitForExistence(timeout: 10))
        shootDown(app, "\(name)-form", pages: 1)
        find("category-add-parent").tap()
        shoot("\(name)-form-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        reveal("category-add-custom")
        find("category-add-custom").tap()
        reveal("category-add-name")
        let custom = app.textFields["category-add-name"].firstMatch
        custom.tap()
        custom.typeText("私教课")
        shoot("\(name)-form-keyboard", settle: 1.5)
        app.swipeUp(velocity: .slow)
        app.descendants(matching: .any).matching(NSPredicate(format: "label == '高级：Beancount 路径规范'")).firstMatch.tap()
        app.swipeUp(velocity: .slow)
        shootDown(app, "\(name)-form-path", pages: 1)
        find("category-add-save").tap()
        let added = app.descendants(matching: .any).matching(NSPredicate(format: "label == '私教课'")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 30))
        shootDown(app, "\(name)-added", pages: 2)

        let search = app.textFields["category-search"].firstMatch
        top()
        search.tap()
        search.typeText("私教")
        shootDown(app, "\(name)-search", pages: 1)
        added.tap()
        XCTAssertTrue(app.textFields["category-edit-name"].firstMatch.waitForExistence(timeout: 10))
        shootDown(app, "\(name)-editor", pages: 2)
        reveal("category-edit-toggle")
        find("category-edit-toggle").tap()
        shoot("\(name)-closing")
        app.buttons["停用"].firstMatch.tap()
        XCTAssertTrue(find("category-closed-toggle").waitForExistence(timeout: 30))
        shootDown(app, "\(name)-closed", pages: 1)
        app.textFields["category-search"].firstMatch.tap()
        app.textFields["category-search"].firstMatch.typeText("无")
        shootDown(app, "\(name)-nothing", pages: 1)
        app.buttons["清除搜索"].firstMatch.tap()
        top()
        find("category-ask-pilot").tap()
        XCTAssertTrue(find("category-pilot-request").waitForExistence(timeout: 10))
        shootDown(app, "\(name)-pilot", pages: 1)
        find("category-pilot-request").tap()
        find("category-pilot-request").typeText("把外卖和堂食合并")
        shoot("\(name)-pilot-keyboard", settle: 1.5)
    }

    /// The two sheets that choose and order what shows: 底部标签栏 and 自定义首页.
    func testArrangeSheets() { shootArranging("arrange", textSize: "UICTContentSizeCategoryL") }

    func testArrangeSheetsLarge() { shootArranging("arrange-large", textSize: "UICTContentSizeCategoryAccessibilityL") }

    private func shootArranging(_ name: String, textSize: String) {
        XCUIDevice.shared.appearance = .light
        let app = openSettings(textSize)
        func open(_ identifier: String) {
            let row = app.descendants(matching: .any)[identifier].firstMatch
            for _ in 0..<6 where !(row.exists && row.isHittable && row.frame.maxY < app.frame.height - 110) { app.swipeUp(velocity: .slow) }
            row.tap()
        }
        open("settings-compact-tabs")
        let overview = app.buttons["compact-tab-remove-overview"].firstMatch
        XCTAssertTrue(overview.waitForExistence(timeout: 10))
        app.swipeUp(velocity: .fast)
        Thread.sleep(forTimeInterval: 1)
        shootDown(app, "\(name)-tabs", pages: 2)
        for _ in 0..<2 { app.swipeDown(velocity: .slow) }
        if overview.exists { overview.tap() }
        shootDown(app, "\(name)-tabs-two", pages: 1)
        app.navigationBars.buttons["取消"].firstMatch.tap()
        open("settings-overview-sections")
        XCTAssertTrue(app.buttons["overview-section-save"].firstMatch.waitForExistence(timeout: 10))
        shootDown(app, "\(name)-home", pages: 3)
        for _ in 0..<3 { app.swipeDown(velocity: .slow) }
        let hide = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'overview-section-remove-'")).firstMatch
        if hide.waitForExistence(timeout: 5) { hide.tap() }
        shootDown(app, "\(name)-home-hidden", pages: 3)
    }

    func testManualEntry() { shootEntry("entry", textSize: "UICTContentSizeCategoryL") }

    func testManualEntryLarge() { shootEntry("entry-large", textSize: "UICTContentSizeCategoryAccessibilityL") }

    func testManualEntryDark() {
        XCUIDevice.shared.appearance = .dark
        let app = openEntry("UICTContentSizeCategoryL")
        shoot("entry-dark")
        app.buttons["manual-entry-split"].firstMatch.tap()
        shoot("entry-dark-split")
    }

    func testManualEntryPostings() { shootPostings("postings", textSize: "UICTContentSizeCategoryL") }

    func testManualEntryPostingsLarge() { shootPostings("postings-large", textSize: "UICTContentSizeCategoryAccessibilityL") }

    /// The same entry posting by posting.
    private func shootPostings(_ name: String, textSize: String) {
        XCUIDevice.shared.appearance = .light
        let app = openEntry(textSize)
        func element(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier].firstMatch }
        for key in ["3", "8"] { element("manual-entry-key-\(key)").tap() }
        app.buttons["manual-entry-more"].firstMatch.tap()
        app.buttons["分录与元数据"].firstMatch.tap()
        XCTAssertTrue(element("transaction-edit-payee").waitForExistence(timeout: 5))
        shoot(name)
        writeFrames(app, prefix: "transaction-edit-", name: "\(name)-frames")
        element("transaction-edit-payee").tap()
        app.typeText("示例面馆")
        shoot("\(name)-writing", settle: 1.5)
        writeFrames(app, prefix: "transaction-edit-", name: "\(name)-writing-frames")
        element("transaction-edit-keyboard-done").tap()
        for identifier in ["transaction-edit-add-posting", "transaction-edit-add-metadata"] {
            for _ in 0..<5 where !element(identifier).isHittable { app.swipeUp(velocity: .slow) }
            element(identifier).tap()
        }
        let currency = element("transaction-edit-posting-currency-0")
        for _ in 0..<5 where !currency.isHittable { app.swipeDown(velocity: .slow) }
        currency.tap()
        app.typeText("X")
        element("transaction-edit-keyboard-done").tap()
        shootDown(app, "\(name)-more", pages: 2)
        writeFrames(app, prefix: "transaction-edit-", name: "\(name)-more-frames")
    }

    func testManualEntryCost() { shootCost("cost", textSize: "UICTContentSizeCategoryL") }

    func testManualEntryCostLarge() { shootCost("cost-large", textSize: "UICTContentSizeCategoryAccessibilityL") }

    /// A posting's 成本与价格, without amounts, with one and while it is written.
    private func shootCost(_ name: String, textSize: String) {
        XCUIDevice.shared.appearance = .light
        let app = openEntry(textSize)
        func element(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier].firstMatch }
        for key in ["3", "8"] { element("manual-entry-key-\(key)").tap() }
        app.buttons["manual-entry-more"].firstMatch.tap()
        app.buttons["分录与元数据"].firstMatch.tap()
        // Plain money of the ledger's own currency has no cost. The caret goes
        // to the end of what is written.
        element("transaction-edit-posting-currency-0").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "USD")
        element("transaction-edit-keyboard-done").tap()
        let cost = element("transaction-edit-posting-cost-0")
        XCTAssertTrue(cost.waitForExistence(timeout: 5))
        for _ in 0..<5 where !cost.isHittable { app.swipeUp(velocity: .slow) }
        cost.tap()
        XCTAssertTrue(app.navigationBars["成本与价格"].waitForExistence(timeout: 5))
        shoot(name)
        app.buttons["单价"].firstMatch.tap()
        shoot("\(name)-unit")
        app.textFields["金额"].firstMatch.tap()
        app.typeText("12.5")
        shoot("\(name)-writing", settle: 1.5)
        app.buttons["完成"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["成本与价格"].waitForNonExistence(timeout: 5))
        shoot("\(name)-done")
    }

    func testManualEntrySheets() { shootEntrySheets("entry-sheets", textSize: "UICTContentSizeCategoryL") }

    func testManualEntrySheetsLarge() { shootEntrySheets("entry-sheets-large", textSize: "UICTContentSizeCategoryAccessibilityL") }

    /// The day, the tags and the last look before writing.
    private func shootEntrySheets(_ name: String, textSize: String) {
        XCUIDevice.shared.appearance = .light
        let app = openEntry(textSize)
        func element(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier].firstMatch }
        element("manual-entry-date").tap()
        XCTAssertTrue(app.navigationBars["选择日期"].firstMatch.waitForExistence(timeout: 5))
        shoot("\(name)-day", settle: 1.2)
        app.navigationBars.buttons["昨天"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["选择日期"].firstMatch.waitForNonExistence(timeout: 5))
        element("manual-entry-tags").tap()
        let field = element("manual-entry-tag-field")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        shoot("\(name)-tags", settle: 1.2)
        field.tap()
        app.typeText("a b")
        shoot("\(name)-tags-writing", settle: 1.2)
        element("manual-entry-tag-done").tap()
        if element("manual-entry-tag-done").exists { element("manual-entry-tag-done").tap() }
        for key in ["3", "8"] { element("manual-entry-key-\(key)").tap() }
        element("transaction-edit-save").tap()
        if element("bookkeeping-confirm-save").waitForExistence(timeout: 10) {
            shoot("\(name)-confirm", settle: 1.2)
            writeFrames(app, prefix: "bookkeeping-", name: "\(name)-confirm-frames")
        }
    }

    /// 记一笔 over the made-up ledger.
    private func openEntry(_ textSize: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--safe-preview", "--open-create-transaction", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-UIPreferredContentSizeCategoryName", textSize]
        app.launch()
        XCTAssertTrue(app.buttons["manual-entry-amount"].firstMatch.waitForExistence(timeout: 30))
        return app
    }

    private func shootEntry(_ name: String, textSize: String) {
        XCUIDevice.shared.appearance = .light
        let app = openEntry(textSize)
        func tap(_ identifier: String) { app.descendants(matching: .any)[identifier].firstMatch.tap() }
        func type(_ keys: [String]) { for key in keys { tap("manual-entry-key-\(key)") } }
        shoot(name)
        writeFrames(app, prefix: "manual-entry-", name: "\(name)-frames")
        tap("transaction-edit-save")
        shoot("\(name)-refused")
        type(["3", "2", "plus", "6", ".", "5"])
        shoot("\(name)-sum")
        writeFrames(app, prefix: "manual-entry-", name: "\(name)-sum-frames")
        tap("transaction-edit-save")
        tap("manual-entry-from")
        shoot("\(name)-from")
        writeFrames(app, prefix: "manual-entry-", name: "\(name)-from-frames")
        tap("manual-entry-kind-income")
        shoot("\(name)-income")
        tap("manual-entry-kind-transfer")
        shoot("\(name)-transfer")
        tap("manual-entry-kind-expense")
        tap("manual-entry-note")
        XCTAssertTrue(app.textFields["manual-entry-payee"].firstMatch.waitForExistence(timeout: 5))
        shoot("\(name)-note", settle: 1.5)
        writeFrames(app, prefix: "manual-entry-", name: "\(name)-note-frames")
        // The keyboard is up without a tap on the field.
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        tap("manual-entry-note-done")
        XCTAssertTrue(app.buttons["manual-entry-split"].firstMatch.waitForExistence(timeout: 5))
        tap("manual-entry-split")
        type(["2", "0"])
        shoot("\(name)-split")
        writeFrames(app, prefix: "manual-entry-", name: "\(name)-split-frames")
    }

    /// Along the right edge: a swipe that starts on the chart picks a day.
    private func swipeUpBesideChart(_ app: XCUIApplication) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.75))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.3)))
    }
}
