import XCTest

@MainActor
final class LocalLedgerUITests: XCTestCase {
    func testOverviewPullToRefreshKeepsExpenseRanking() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing", "--pagination-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        let seed = app.buttons["test-import-pagination-ledger"]
        XCTAssertTrue(seed.waitForExistence(timeout: 10))
        seed.tap()
        XCTAssertTrue(app.staticTexts["pagination-fixture-ready"].waitForExistence(timeout: 30))
        let percentage = app.staticTexts["100.0%"].firstMatch
        XCTAssertTrue(percentage.waitForExistence(timeout: 20), app.debugDescription)
        for _ in 0..<3 {
            app.scrollViews.firstMatch.swipeDown()
            XCTAssertTrue(percentage.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertFalse(app.staticTexts["所选范围暂无支出"].exists)
            XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "CancellationError")).firstMatch.exists)
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "overview-after-three-pull-refreshes"
        shot.lifetime = .keepAlways
        add(shot)
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }

    func test292TransactionsScrollLoadsEveryRowWithoutJumping() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing", "--pagination-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        let seed = app.buttons["test-import-pagination-ledger"]
        XCTAssertTrue(seed.waitForExistence(timeout: 10))
        seed.tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.staticTexts["pagination-fixture-ready"].waitForExistence(timeout: 30))
        app.compactTab("流水").tap()
        if !app.textFields["transaction-quick-search"].waitForExistence(timeout: 3) { app.compactTab("流水").tap() }
        XCTAssertTrue(app.textFields["transaction-quick-search"].waitForExistence(timeout: 10), app.debugDescription)
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func firstRow() -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-row-'")).firstMatch
        }
        func lastRow() -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-row-'")).element(boundBy: 0)
        }

        XCTAssertTrue(app.staticTexts["全部账户 · 292 笔"].exists)
        capture("transactions-scroll-start")
        let topRowID = firstRow().identifier
        XCTAssertEqual(topRowID, "transaction-row-4", app.debugDescription)

        // Scroll forward. The footer fetches the next window as it appears, so rows
        // must keep growing (101, 201, ...) and the list must end on "已全部加载".
        let footnote = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "已全部加载")).firstMatch
        var sawSecondWindow = false
        for _ in 0..<90 where !footnote.exists {
            app.swipeUp(velocity: .fast)
            if app.staticTexts["Pagination 101"].exists || firstRow().label.contains("Pagination 1") {
                sawSecondWindow = true
            }
        }
        XCTAssertTrue(footnote.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(sawSecondWindow, "Scrolling must append the next window instead of replacing rows")
        capture("transactions-scroll-end")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Pagination 292")).firstMatch.exists)
        XCTAssertFalse(app.buttons["transaction-load-more"].exists)

        // The appended windows are cumulative: scrolling back reaches the original
        // first row rather than a reshuffled list.
        for _ in 0..<90 {
            if firstRow().identifier == topRowID { break }
            app.swipeDown(velocity: .fast)
        }
        XCTAssertEqual(firstRow().identifier, topRowID, app.debugDescription)

        app.buttons["transaction-actions"].tap()
        let sync = app.buttons["transaction-storage"]
        XCTAssertTrue(sync.waitForExistence(timeout: 3), app.debugDescription)
        sync.tap()
        XCTAssertTrue(app.navigationBars["存储与同步"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["完成"].tap()
        app.buttons["transaction-actions"].tap()
        app.buttons["transaction-tag-selection"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-select-row-'")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["完成多选"].tap()
        let row = firstRow()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.navigationBars["交易详情"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["正在读取交易"].exists)
        capture("transaction-detail-money-flow")
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "DailySpendingAccount")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["资金分录"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Assets:Bank:International:DailySpendingAccount"].exists)
        capture("transaction-flow-full-account")
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }

    func testSlowLocalUnlockKeepsOneLaunchSurface() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30))
        app.terminate()
        app.launchEnvironment["LEDGER_TEST_UNLOCK_DELAY"] = "10"
        app.launch()
        let oldCover = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "敏感数据已隐藏")).firstMatch
        let appeared = oldCover.waitForExistence(timeout: 2)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "slow-unlock-launch-surface"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertFalse(appeared, "Old privacy splash must not replace the new launch while authentication is pending")
        XCTAssertFalse(app.compactTabBarExists, "Protected content must stay inaccessible during authentication")
        XCTAssertTrue(app.otherElements["ledger-privacy-cover"].exists)
        XCTAssertFalse(app.buttons["local-ledger-create"].exists)
        XCTAssertFalse(app.buttons["选择其他账本"].exists)
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30))
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }

    /// 问助手 on a widget (`ledger://agent`) lands on 账本助手, never on 概览
    /// first: from a cold launch, and from the background with 概览 open.
    /// UI test launches skip 启动时打开 and open on 概览, which is exactly the
    /// page the link used to show before sliding across.
    func testWidgetAgentLinkLandsOnAssistantWithoutOverview() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        let overview = app.staticTexts["财务概览"]
        XCTAssertTrue(overview.waitForExistence(timeout: 30), app.debugDescription)

        // What is on screen is the selected tab: a tab opened before stays
        // mounted, hidden, so 财务概览 can be in the tree behind 账本助手.
        let overviewShown = app.buttons.matching(identifier: "ledger-tab-概览")
            .matching(NSPredicate(format: "selected == true")).firstMatch
        let agentLink = URL(string: "ledger://agent")!
        let assistant = app.buttons["ledger-agent-more"].firstMatch
        // Each mounted tab draws the icon bar, so the 助手 button can be
        // there more than once; the one that counts is selected.
        let agentTab = app.buttons.matching(identifier: "ledger-tab-助手")
            .matching(NSPredicate(format: "selected == true")).firstMatch
        /// Kept with the result, and written to `UI_SCREENSHOT_DIR` when CI
        /// sets it, so the run's `ui-screenshots` artifact carries the PNG.
        func capture(_ name: String) {
            let screenshot = XCUIScreen.main.screenshot()
            let shot = XCTAttachment(screenshot: screenshot)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
            guard let dir = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        /// Watches the screen until the assistant shows; 概览 must not show
        /// on the way there.
        func expectAssistantWithoutOverview(_ step: String) {
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline, !(assistant.exists && agentTab.exists) {
                if overviewShown.exists { capture("widget-agent-\(step)-failure") }
                XCTAssertFalse(overviewShown.exists, "\(step): 概览 showed before 账本助手\n\(app.debugDescription)")
                Thread.sleep(forTimeInterval: 0.05)
            }
            if !assistant.exists || overviewShown.exists { capture("widget-agent-\(step)-failure") }
            XCTAssertTrue(assistant.exists, "\(step): 账本助手 did not open\n\(app.debugDescription)")
            XCTAssertTrue(agentTab.exists, "\(step): the 助手 tab is not selected")
            XCTAssertFalse(overviewShown.exists, "\(step): 概览 is on screen")
        }

        // Cold launch: the app is not running when the link opens it.
        app.terminate()
        app.open(agentLink)
        expectAssistantWithoutOverview("cold-launch")
        capture("widget-agent-cold-launch")

        // From the background, with 概览 the page that was open.
        app.compactTab("概览").firstMatch.tap()
        XCTAssertTrue(overview.waitForExistence(timeout: 10), app.debugDescription)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.open(agentLink)
        expectAssistantWithoutOverview("resume")
        capture("widget-agent-resume")
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }

    /// CALL-8: the history drawer is built ahead of its first open. Built
    /// while the app was not in front (locked, behind Face ID, in the
    /// background) it was drawn privacy-redacted, every row a grey block,
    /// and stayed so until it had been closed once. A cold launch behind the
    /// lock goes to the background before the build fires (stretched by
    /// `LEDGER_TEST_DRAWER_PRELOAD_DELAY`); back in front, the first open
    /// shows the drawer drawn, not redacted.
    func testFirstDrawerOpenAfterLockedColdLaunchIsNotRedacted() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30), app.debugDescription)

        func capture(_ name: String) {
            let screenshot = XCUIScreen.main.screenshot()
            let shot = XCTAttachment(screenshot: screenshot)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
            guard let dir = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }

        // Cold, locked for a moment, straight onto 账本助手.
        app.terminate()
        app.launchEnvironment["LEDGER_TEST_UNLOCK_DELAY"] = "1"
        app.launchEnvironment["LEDGER_TEST_DRAWER_PRELOAD_DELAY"] = "4"
        // The history button shows only with a model set up.
        app.launchEnvironment["LEDGER_TEST_AGENT_KEY"] = "ui-test-key"
        // Nothing on the page asks the model, which the stand-in key cannot reach.
        app.launchArguments += ["-ledger.agent.suggestions", "NO", "-ledger.agent.assists", "NO",
                                "-ledger.agent.memory", "NO"]
        app.open(URL(string: "ledger://agent")!)
        // By its label: the bar around it hands its identifier on.
        let history = app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 30), app.debugDescription)

        // Away before the drawer's build fires, and long enough for it to.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        Thread.sleep(forTimeInterval: 6)
        app.activate()
        XCTAssertTrue(history.waitForExistence(timeout: 30), app.debugDescription)
        // Past the unlock, the cover and the build in front.
        Thread.sleep(forTimeInterval: 3)

        history.tap()
        let probe = app.descendants(matching: .any)["ledger-agent-history-redaction"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        capture("agent-drawer-first-open-after-locked-cold-launch")
        XCTAssertEqual(probe.label, "drawn", "the drawer's first open is drawn redacted")
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }

    /// IOS-28: on iPad the split view's sidebar holds the left edge, and the
    /// assistant's history drawer slid out beside it as a second left panel,
    /// with the conversation showing through it. In a regular width history
    /// is a sheet: with the sidebar open and both of the bar's buttons used,
    /// one panel is interactive at a time, no drawer or its dim is drawn, and
    /// the sidebar works again once history closes. The screenshots are the
    /// issue's before/after evidence.
    func testPadAgentHistoryIsOneLeftPanelBesideTheSidebar() throws {
        #if targetEnvironment(simulator)
        guard ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]?.hasPrefix("iPad") == true else {
            throw XCTSkip("Regular-width split view only")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30), app.debugDescription)

        func capture(_ name: String) {
            let screenshot = XCUIScreen.main.screenshot()
            let shot = XCTAttachment(screenshot: screenshot)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
            guard let dir = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }

        app.terminate()
        // The history button shows only with a model set up.
        app.launchEnvironment["LEDGER_TEST_AGENT_KEY"] = "ui-test-key"
        app.launchArguments += ["-ledger.agent.suggestions", "NO", "-ledger.agent.assists", "NO",
                                "-ledger.agent.memory", "NO"]
        app.launch()
        app.open(URL(string: "ledger://agent")!)
        // By its label: the bar around it hands its identifier on.
        let history = app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 30), app.debugDescription)
        let sidebarRow = app.buttons["sidebar-overview"]
        let list = app.descendants(matching: .any)["ledger-agent-history-list"].firstMatch
        let drawerDim = app.descendants(matching: .any)["ledger-agent-history-dismiss"].firstMatch
        let newConversation = app.buttons["ledger-agent-new"].firstMatch

        // The sidebar open, then history opened from the page's bar.
        XCTAssertTrue(sidebarRow.waitForExistence(timeout: 5), app.debugDescription)
        capture("ios28-ipad-sidebar-open")
        history.tap()
        XCTAssertTrue(list.waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        capture("ios28-ipad-sidebar-and-history")
        XCTAssertFalse(drawerDim.exists, "history slid out as a drawer beside the sidebar")
        XCTAssertFalse(sidebarRow.isHittable, "the sidebar takes touches under history")

        // Closing history gives the sidebar back.
        newConversation.tap()
        XCTAssertTrue(list.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(sidebarRow.waitForExistence(timeout: 5))
        XCTAssertTrue(sidebarRow.isHittable, app.debugDescription)

        // The other way round: the sidebar hidden with its own button, then
        // history, then the sidebar shown again.
        app.buttons["Hide Sidebar"].tap()
        XCTAssertTrue(sidebarRow.waitForNonExistence(timeout: 3), app.debugDescription)
        history.tap()
        XCTAssertTrue(list.waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        capture("ios28-ipad-history-sidebar-hidden")
        XCTAssertFalse(drawerDim.exists)
        newConversation.tap()
        XCTAssertTrue(list.waitForNonExistence(timeout: 5), app.debugDescription)
        app.buttons["Show Sidebar"].tap()
        XCTAssertTrue(sidebarRow.waitForExistence(timeout: 3), app.debugDescription)
        sidebarRow.tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 10), app.debugDescription)
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }

    func testLocalRestartDoesNotShowPassiveLoadingCards() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["正在加载概览汇总…"].exists)
        XCTAssertFalse(app.staticTexts["流水统计加载中…"].exists)
        let overview = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        overview.name = "overview-without-loading-card"
        overview.lifetime = .keepAlways
        add(overview)
        app.compactTab("流水").tap()
        XCTAssertTrue(app.textFields["transaction-quick-search"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["正在读取流水"].exists)
        XCTAssertFalse(app.staticTexts["统计中…"].exists)
        let transactions = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        transactions.name = "transactions-without-loading-card"
        transactions.lifetime = .keepAlways
        add(transactions)
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }

    func testLocalContextActionsHydrateCancelReopenAndCommit() throws {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        app.compactTab("流水").tap()
        if !app.buttons["transaction-actions"].waitForExistence(timeout: 3) {
            app.compactTab("流水").tap()
        }
        XCTAssertTrue(app.buttons["transaction-create-local"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["transaction-create-local"].tap()
        XCTAssertTrue(app.buttons["高级"].waitForExistence(timeout: 5))
        app.buttons["高级"].tap()
        let payee = app.textFields["transaction-edit-payee"]
        XCTAssertTrue(payee.waitForExistence(timeout: 5))
        payee.tap(); payee.typeText("Synthetic context action")
        let amount = app.textFields["transaction-edit-posting-amount-0"]
        replaceActionText(amount, with: "12.34", in: app)
        replaceActionText(app.textFields["transaction-edit-posting-amount-1"], with: "-12.34", in: app)
        app.buttons["transaction-edit-save"].tap()
        XCTAssertTrue(app.buttons["bookkeeping-confirm-save"].waitForExistence(timeout: 30))
        app.buttons["bookkeeping-confirm-save"].tap()
        let island = app.descendants(matching: .any)["ledger-dynamic-island-notice"]
        let islandFound = island.waitForExistence(timeout: 4) || app.staticTexts["Synthetic context action"].waitForExistence(timeout: 5)
        XCTAssertTrue(islandFound)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "dynamic-island-entry-verified"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(app.textFields["transaction-quick-search"].waitForExistence(timeout: 30))
        let row = app.staticTexts["Synthetic context action"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        for action in ["edit", "tags", "delete"] {
            row.press(forDuration: 1)
            let menu = app.buttons["transaction-context-" + action].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 5)); menu.tap()
            if action == "edit" {
                let cancel = app.buttons["取消"].firstMatch
                XCTAssertTrue(cancel.waitForExistence(timeout: 15)); cancel.tap()
                XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
            } else {
                let control = action == "tags" ? app.textFields["transaction-bulk-tag-input"] : app.buttons["transaction-delete-confirm"]
                XCTAssertTrue(control.waitForExistence(timeout: 15))
                app.buttons["取消"].firstMatch.tap()
                XCTAssertTrue(control.waitForNonExistence(timeout: 5))
            }
        }
        // The detail screen also hydrates and prepares fresh authority; merely
        // opening/cancelling either editor must not revoke a future action.
        row.tap()
        XCTAssertTrue(app.navigationBars["交易详情"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["正在读取交易"].exists)
        let edit = app.buttons["transaction-edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        let enabled = NSPredicate(format: "enabled == true")
        expectation(for: enabled, evaluatedWith: edit)
        waitForExpectations(timeout: 15)
        edit.tap()
        let cancel = app.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 15)); cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        app.buttons["transaction-delete"].tap()
        let detailConfirm = app.buttons["transaction-delete-confirm"]
        XCTAssertTrue(detailConfirm.waitForExistence(timeout: 15))
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(detailConfirm.waitForNonExistence(timeout: 5))
        app.buttons["transaction-edit"].tap()
        XCTAssertTrue(app.buttons["高级"].waitForExistence(timeout: 15))
        app.buttons["高级"].tap()
        replaceActionText(app.textFields["transaction-edit-payee"], with: "Synthetic action edited", in: app)
        app.buttons["transaction-edit-save"].tap()
        XCTAssertTrue(app.navigationBars["交易详情"].waitForNonExistence(timeout: 30))
        let editedRow = app.staticTexts["Synthetic action edited"].firstMatch
        XCTAssertTrue(editedRow.waitForExistence(timeout: 15), app.debugDescription)
        // Swipe actions use the same exact-source authority, not a summary draft.
        editedRow.swipeLeft()
        let swipeEdit = app.buttons["编辑"].firstMatch
        XCTAssertTrue(swipeEdit.waitForExistence(timeout: 5)); swipeEdit.tap()
        XCTAssertTrue(app.buttons["取消"].firstMatch.waitForExistence(timeout: 15))
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.buttons["取消"].firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["transaction-actions"].tap()
        app.buttons["transaction-tag-selection"].tap()
        let selected = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-select-row-'")).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5)); selected.tap()
        // Press the share button's centre, not the element: the closed tab
        // menus stay in the accessibility tree as 50x10pt rows just above the
        // bar, one over this button's centre, so an element press lands on
        // another point and the long-press menu never opens (CALL-19).
        app.buttons["transaction-batch-share"]
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1)
        let exportMenu = app.buttons["导出完整文字文件"].firstMatch
        XCTAssertTrue(exportMenu.waitForExistence(timeout: 5), app.debugDescription); exportMenu.tap()
        let exportShare = app.buttons["transaction-text-export-share"]
        XCTAssertTrue(exportShare.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '共 1 笔'")).firstMatch.exists)
        app.navigationBars["导出流水文字"].buttons["完成"].tap()
        XCTAssertTrue(exportShare.waitForNonExistence(timeout: 5))
        app.buttons["添加标签"].tap()
        let tagInput = app.textFields["transaction-bulk-tag-input"]
        XCTAssertTrue(tagInput.waitForExistence(timeout: 15))
        tagInput.tap(); tagInput.typeText("synthetic-reviewed")
        app.buttons["transaction-bulk-tag-apply"].tap()
        XCTAssertTrue(tagInput.waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.staticTexts["已验证，并为 1 条交易添加标签。"].waitForExistence(timeout: 10))
        app.buttons["transaction-actions"].tap()
        app.buttons["事件与项目核算"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["事件与项目核算"].waitForExistence(timeout: 10))
        let event = app.buttons["event-tag-summary-synthetic-reviewed"]
        XCTAssertTrue(event.waitForExistence(timeout: 20), app.debugDescription)
        event.tap()
        XCTAssertTrue(app.staticTexts["event-report-count"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(app.staticTexts["event-report-count"].label, "1 笔流水")
        XCTAssertTrue(app.staticTexts["event-report-page"].waitForExistence(timeout: 20))
        let eventRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'event-report-row-'")).firstMatch
        XCTAssertTrue(eventRow.waitForExistence(timeout: 10))
        if !eventRow.isHittable { app.swipeUp() }
        eventRow.tap()
        XCTAssertTrue(app.navigationBars["交易详情"].waitForExistence(timeout: 10))
        app.navigationBars["交易详情"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["event-report-count"].waitForExistence(timeout: 15))
        app.buttons["event-report-export-menu"].tap()
        app.buttons["导出完整 Markdown 文件"].tap()
        let eventFile = app.buttons["event-report-file-share"]
        XCTAssertTrue(eventFile.waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars["事件文件导出"].buttons["完成"].tap()
        XCTAssertTrue(eventFile.waitForNonExistence(timeout: 5))
        app.navigationBars["#synthetic-reviewed"].buttons.element(boundBy: 0).tap()
        app.buttons["关闭"].firstMatch.tap()
        // Native global search uses complete metadata candidates, not the
        // legacy all-history transaction array. Drill-down must survive refresh.
        // On the local ledger 账本助手 is the first tab, and search opens
        // from 更多 unless it is one of the chosen tabs.
        XCTAssertTrue(app.compactTab("助手").waitForExistence(timeout: 5), app.debugDescription)
        app.compactTab("更多").tap()
        let searchEntry = app.buttons["more-search"]
        XCTAssertTrue(searchEntry.waitForExistence(timeout: 5), app.debugDescription)
        searchEntry.tap()
        let search = app.searchFields["搜索整个账本"]
        XCTAssertTrue(search.waitForExistence(timeout: 5)); search.tap(); search.typeText("synthetic")
        let searchRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-row-'")).firstMatch
        XCTAssertTrue(searchRow.waitForExistence(timeout: 20), app.debugDescription)
        searchRow.tap()
        XCTAssertTrue(app.navigationBars["交易详情"].waitForExistence(timeout: 10))
        app.navigationBars["交易详情"].buttons.element(boundBy: 0).tap()
        let tagLink = app.buttons["global-search-tag-synthetic-reviewed"]
        XCTAssertTrue(tagLink.waitForExistence(timeout: 15), app.debugDescription); tagLink.tap()
        XCTAssertTrue(app.navigationBars["#synthetic-reviewed"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Synthetic action edited"].firstMatch.waitForExistence(timeout: 15))
        app.navigationBars["#synthetic-reviewed"].buttons.element(boundBy: 0).tap()
        app.open(URL(string: "ledger://accounts?account=Assets%3ABank&currency=CNY")!)
        // Account history is an infinite-scroll list now: the row count reports what
        // has been appended, and there are no page buttons to enable or disable.
        let historyRows = app.staticTexts.containing(NSPredicate(format: "label ENDSWITH %@", " 笔")).firstMatch
        XCTAssertTrue(historyRows.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.buttons["account-history-previous"].exists)
        XCTAssertFalse(app.buttons["account-history-page"].exists)
        let trend = app.descendants(matching: .any)["account-balance-trend-chart"]
        XCTAssertTrue(trend.waitForExistence(timeout: 20), app.debugDescription)
        app.buttons["校对余额"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["校对余额"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["reconciliation-card-Assets:Bank"].waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars["校对余额"].buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["校对余额"].waitForNonExistence(timeout: 10))
        let accountRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'account-history-row-'")).firstMatch
        XCTAssertTrue(accountRow.waitForExistence(timeout: 10), app.debugDescription)
        if !accountRow.isHittable { app.swipeUp() }
        accountRow.tap()
        XCTAssertTrue(app.navigationBars["交易详情"].waitForExistence(timeout: 10))
        app.navigationBars["交易详情"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(historyRows.waitForExistence(timeout: 15))
        app.compactTab("流水").tap()
        XCTAssertTrue(editedRow.waitForExistence(timeout: 15))
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd"
        let day = date.string(from: Date())
        app.open(URL(string: "ledger://transactions?date=" + day)!)
        XCTAssertTrue(app.navigationBars[day + " 支出"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["widget-day-page"].waitForExistence(timeout: 20), app.debugDescription)
        let widgetRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transaction-row-'")).firstMatch
        XCTAssertTrue(widgetRow.waitForExistence(timeout: 15)); widgetRow.tap()
        XCTAssertTrue(app.navigationBars["交易详情"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["transaction-edit"].exists)
        app.navigationBars["交易详情"].buttons.element(boundBy: 0).tap()
        app.buttons["完成"].firstMatch.tap()
        // open(URL:) relaunches the isolated app into its overview root. Return
        // explicitly to the transaction list before testing mutable row actions.
        app.compactTab("流水").tap()
        XCTAssertTrue(app.textFields["transaction-quick-search"].waitForExistence(timeout: 10))
        XCTAssertTrue(editedRow.waitForExistence(timeout: 15))
        editedRow.press(forDuration: 1)
        app.buttons["transaction-context-delete"].firstMatch.tap()
        let confirm = app.buttons["transaction-delete-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15))
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(editedRow.waitForNonExistence(timeout: 15), app.debugDescription)
        #else
        throw XCTSkip("Isolated synthetic simulator ledger only")
        #endif
    }

    func testLocalPendingInboxHydratesPayeeCancelReopenAndCommit() throws {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing", "--pending-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        app.buttons["local-ledger-create"].tap(); app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30))
        app.compactTab("流水").tap()
        app.buttons["transaction-create-local"].tap()
        XCTAssertTrue(app.buttons["高级"].waitForExistence(timeout: 5)); app.buttons["高级"].tap()
        // The backend requires a nonempty payee. A generic payee with blank
        // narration is still classified as missing-payee by the exact inbox rules.
        let genericPayee = app.textFields["transaction-edit-payee"]
        XCTAssertTrue(genericPayee.waitForExistence(timeout: 5))
        genericPayee.tap(); genericPayee.typeText("商户")
        replaceActionText(app.textFields["transaction-edit-posting-amount-0"], with: "12.34", in: app)
        replaceActionText(app.textFields["transaction-edit-posting-amount-1"], with: "-12.34", in: app)
        app.buttons["transaction-edit-save"].tap()
        XCTAssertTrue(app.buttons["bookkeeping-confirm-save"].waitForExistence(timeout: 30))
        app.buttons["bookkeeping-confirm-save"].tap()
        XCTAssertTrue(app.textFields["transaction-quick-search"].waitForExistence(timeout: 30))
        app.buttons["test-open-pending-inbox"].tap()
        XCTAssertTrue(app.navigationBars["待整理账单"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["pending-inbox-total"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(app.staticTexts["pending-inbox-total"].label, "1 笔待办")
        let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'pending-edit-payee-'")).firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10)); edit.tap()
        XCTAssertTrue(app.textFields["pending-payee-input"].waitForExistence(timeout: 15))
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.textFields["pending-payee-input"].waitForNonExistence(timeout: 5))
        edit.tap()
        let input = app.textFields["pending-payee-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        replaceActionText(input, with: "Synthetic pending resolved", in: app)
        app.buttons["保存"].firstMatch.tap()
        XCTAssertTrue(input.waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.staticTexts["账本全部整理完毕！"].waitForExistence(timeout: 20), app.debugDescription)
        app.buttons["关闭"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Synthetic pending resolved"].firstMatch.waitForExistence(timeout: 15))
        #else
        throw XCTSkip("Isolated synthetic simulator only")
        #endif
    }

    private func replaceActionText(_ field: XCUIElement, with text: String, in app: XCUIApplication) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.press(forDuration: 1)
        let predicate = NSPredicate(format: "label IN %@", ["Select All", "全选"])
        let options = app.menuItems.matching(predicate).allElementsBoundByIndex
            + app.buttons.matching(predicate).allElementsBoundByIndex
        if let all = options.first(where: { $0.isHittable }) { all.tap() }
        else {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
            let old = field.value as? String ?? ""
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
    }

    func testCreateOfflineLedgerAddTransactionAndRestart() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        XCTAssertFalse(app.textFields["https://ledger.example.com"].exists)
        app.buttons["local-ledger-create"].tap()
        XCTAssertTrue(app.buttons["local-ledger-confirm-create"].waitForExistence(timeout: 5))
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30), app.debugDescription)
        app.compactTab("流水").tap()
        XCTAssertTrue(app.buttons["transaction-create-local"].waitForExistence(timeout: 5))
        app.buttons["transaction-create-local"].tap()
        XCTAssertTrue(app.buttons["高级"].waitForExistence(timeout: 5))
        app.buttons["高级"].tap()
        let payee = app.textFields["transaction-edit-payee"]
        XCTAssertTrue(payee.waitForExistence(timeout: 5))
        payee.tap()
        payee.typeText("Offline coffee")
        // The amount rows start at 0.00, so this replaces rather than appends.
        replaceActionText(app.textFields["transaction-edit-posting-amount-0"], with: "12.34", in: app)
        replaceActionText(app.textFields["transaction-edit-posting-amount-1"], with: "-12.34", in: app)
        app.buttons["transaction-edit-save"].tap()
        XCTAssertTrue(app.buttons["bookkeeping-confirm-save"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.staticTexts["完整账本校验通过"].exists, app.debugDescription)
        app.buttons["bookkeeping-confirm-save"].tap()
        XCTAssertTrue(app.textFields["transaction-quick-search"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Offline coffee"].firstMatch.waitForExistence(timeout: 10))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "local-offline-transaction"
        shot.lifetime = .keepAlways
        add(shot)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30), app.debugDescription)
        app.compactTab("流水").tap()
        XCTAssertTrue(app.staticTexts["Offline coffee"].firstMatch.waitForExistence(timeout: 10))
        #else
        throw XCTSkip("Simulator-only isolated authentication fixture; physical runtime uses integration tests and device authentication")
        #endif
    }
}
