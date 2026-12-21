import XCTest

/// The local-ledger UI tests that stay in XCUITest; the rest of the class
/// moved to e2e (`e2e/tests/local-ledger.e2e.ts`). Two cold-launch the app
/// from a link, which e2e does without the launch arguments that select the
/// test sandbox, and one needs an iPad.
@MainActor
final class LocalLedgerUITests: XCTestCase {
    /// 问 Pilot on a widget (`ledger://agent`) lands on Pilot, never on 概览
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
        // mounted, hidden, so 财务概览 can be in the tree behind Pilot.
        let overviewShown = app.buttons.matching(identifier: "ledger-tab-概览")
            .matching(NSPredicate(format: "selected == true")).firstMatch
        let agentLink = URL(string: "ledger://agent")!
        // The page itself: the bar around its buttons hands its identifier
        // on, so the more button reads `ledger-agent` too, not its own.
        let assistant = app.descendants(matching: .any)["ledger-agent"].firstMatch
        // Each mounted tab draws the icon bar, so the Pilot button can be
        // there more than once; the one that counts is selected.
        let agentTab = app.buttons.matching(identifier: "ledger-tab-Pilot")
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
                XCTAssertFalse(overviewShown.exists, "\(step): 概览 showed before Pilot\n\(app.debugDescription)")
                Thread.sleep(forTimeInterval: 0.05)
            }
            if !assistant.exists || overviewShown.exists { capture("widget-agent-\(step)-failure") }
            XCTAssertTrue(assistant.exists, "\(step): Pilot did not open\n\(app.debugDescription)")
            XCTAssertTrue(agentTab.exists, "\(step): the Pilot tab is not selected")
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

        // Cold, locked for a moment, straight onto Pilot.
        app.terminate()
        app.launchEnvironment["LEDGER_TEST_UNLOCK_DELAY"] = "1"
        app.launchEnvironment["LEDGER_TEST_DRAWER_PRELOAD_DELAY"] = "4"
        // The history button shows only with a model set up.
        app.launchEnvironment["LEDGER_TEST_AGENT_KEY"] = "ui-test-key"
        app.launchEnvironment["LEDGER_TEST_ASSISTANT_ACCESS"] = "lifetime"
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
        app.launchEnvironment["LEDGER_TEST_ASSISTANT_ACCESS"] = "lifetime"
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
        app.buttons.matching(NSPredicate(format: "label == %@", "隐藏边栏")).firstMatch.tap()
        XCTAssertTrue(sidebarRow.waitForNonExistence(timeout: 3), app.debugDescription)
        history.tap()
        XCTAssertTrue(list.waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        capture("ios28-ipad-history-sidebar-hidden")
        XCTAssertFalse(drawerDim.exists)
        newConversation.tap()
        XCTAssertTrue(list.waitForNonExistence(timeout: 5), app.debugDescription)
        app.buttons.matching(NSPredicate(format: "label == %@", "显示边栏")).firstMatch.tap()
        XCTAssertTrue(sidebarRow.waitForExistence(timeout: 3), app.debugDescription)
        sidebarRow.tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 10), app.debugDescription)
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }

    /// On iPad the sidebar folded from its header comes back from the page,
    /// on Pilot as on any other page, in both orientations. Pilot draws
    /// its own bar, so it once had no 显示边栏 and its history button (the
    /// same `sidebar.left` glyph, in the same place) was the only thing there:
    /// a folded sidebar could not be opened again. History now sits on the
    /// right, apart from the sidebar's button on the left.
    func testPadFoldedSidebarComesBackOnEveryPage() throws {
        #if targetEnvironment(simulator)
        guard ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]?.hasPrefix("iPad") == true else {
            throw XCTSkip("Regular-width split view only")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30), app.debugDescription)
        app.terminate()
        // The history button shows only with a model set up.
        app.launchEnvironment["LEDGER_TEST_AGENT_KEY"] = "ui-test-key"
        app.launchEnvironment["LEDGER_TEST_ASSISTANT_ACCESS"] = "lifetime"
        app.launchArguments += ["-ledger.agent.suggestions", "NO", "-ledger.agent.assists", "NO",
                                "-ledger.agent.memory", "NO"]
        app.launch()

        func capture(_ name: String) {
            Thread.sleep(forTimeInterval: 0.8)
            let screenshot = XCUIScreen.main.screenshot()
            let shot = XCTAttachment(screenshot: screenshot)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
            guard let dir = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        func button(_ label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        }
        let sidebarRow = app.buttons["sidebar-overview"]
        let hide = button("隐藏边栏")
        let show = button("显示边栏")
        let history = button("历史对话")

        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            app.buttons["sidebar-agent"].tap()
            XCTAssertTrue(history.waitForExistence(timeout: 30), app.debugDescription)
            XCTAssertTrue(sidebarRow.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(show.exists, "a shown sidebar offers 显示边栏")
            capture("ipad-\(name)-agent-sidebar-open")

            // Pilot: fold the sidebar, then bring it back from the page.
            hide.tap()
            XCTAssertTrue(sidebarRow.waitForNonExistence(timeout: 3), app.debugDescription)
            XCTAssertTrue(show.waitForExistence(timeout: 3), "no way back to the folded sidebar on Pilot")
            XCTAssertTrue(history.exists)
            XCTAssertLessThan(show.frame.maxX, history.frame.minX, "the sidebar's button leads, history trails")
            XCTAssertGreaterThan(history.frame.midX, app.windows.firstMatch.frame.midX, "history moved to the right")
            capture("ipad-\(name)-agent-sidebar-folded")
            let agentButton = show.frame
            show.tap()
            XCTAssertTrue(sidebarRow.waitForExistence(timeout: 3), app.debugDescription)
            XCTAssertTrue(sidebarRow.isHittable, app.debugDescription)

            // Another page: the same.
            sidebarRow.tap()
            XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 10), app.debugDescription)
            capture("ipad-\(name)-overview-sidebar-open")
            hide.tap()
            XCTAssertTrue(sidebarRow.waitForNonExistence(timeout: 3), app.debugDescription)
            XCTAssertTrue(show.waitForExistence(timeout: 3), app.debugDescription)
            capture("ipad-\(name)-overview-sidebar-folded")
            // Pilot's own bar puts the button where the system's bar does.
            let systemButton = show.frame
            print("sidebar button \(name): agent \(agentButton) system \(systemButton)")
            XCTAssertEqual(agentButton.midX, systemButton.midX, accuracy: 1, "\(agentButton) vs \(systemButton)")
            XCTAssertEqual(agentButton.midY, systemButton.midY, accuracy: 1, "\(agentButton) vs \(systemButton)")
            // Their sizes are compared on the screenshots: the system's
            // button reports its glyph's frame, not its 44pt glass circle.
            show.tap()
            XCTAssertTrue(sidebarRow.waitForExistence(timeout: 3), app.debugDescription)
        }

        // A hardware keyboard: ⌃⌘S folds the sidebar and brings it back, on
        // Pilot (also while typing in its composer) as elsewhere. The
        // simulator drops the first key it is sent after the launch, so one
        // ⌃⌘S goes first and whatever it did is undone.
        app.buttons["sidebar-overview"].tap()
        app.typeKey("s", modifierFlags: [.command, .control])
        if !sidebarRow.waitForExistence(timeout: 2) { show.tap() }
        XCTAssertTrue(sidebarRow.waitForExistence(timeout: 3), app.debugDescription)
        for (page, typing) in [("sidebar-overview", false), ("sidebar-agent", false), ("sidebar-agent", true)] {
            app.buttons[page].tap()
            if typing { app.descendants(matching: .any)["ledger-agent-input"].firstMatch.tap() }
            app.typeKey("s", modifierFlags: [.command, .control])
            XCTAssertTrue(sidebarRow.waitForNonExistence(timeout: 3), "⌃⌘S did not fold the sidebar on \(page)")
            app.typeKey("s", modifierFlags: [.command, .control])
            XCTAssertTrue(sidebarRow.waitForExistence(timeout: 3), "⌃⌘S did not bring the sidebar back on \(page)")
        }
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }
}
