import XCTest

/// The assistant page is laid out by UIKit (`LedgerAgentChatController`): the
/// composer follows the keyboard's own layout guide, the history drawer moves
/// the page and gives it back where it was, and the bar's menu and the
/// composer's attach menu are UIKit menus.
@MainActor
final class AgentChatLayoutUITests: XCTestCase {
    private func launchAssistant(history: [String] = [], answer: String? = nil,
                                 steps: Int = 0, live: Int? = nil, pending: String? = nil,
                                 recap: String? = nil, extras: String? = nil, key: String? = "ui-test-key",
                                 access: String = "lifetime", asksConsent: Bool = false,
                                 files: String? = nil, app given: XCUIApplication? = nil) throws -> XCUIApplication {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = given ?? XCUIApplication()
        app.launchArguments = ["--local-ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-ledger.agent.suggestions", "NO", "-ledger.agent.assists", "NO",
                               "-ledger.agent.memory", "NO"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        // A stand-in key: the history button shows only with a model set up.
        if let key { app.launchEnvironment["LEDGER_TEST_AGENT_KEY"] = key }
        app.launchEnvironment["LEDGER_TEST_ASSISTANT_ACCESS"] = access
        // The consent screen, which UI tests otherwise skip.
        // An earlier run's 同意 is kept in the defaults: the argument domain
        // starts it empty again.
        if asksConsent {
            app.launchEnvironment["LEDGER_TEST_ASK_AI_CONSENT"] = "1"
            app.launchArguments += ["-ledger.agent.ai-consent", "()"]
        }
        // Saved conversations to start from (`LedgerAgentSessions.seedTestHistory`).
        if !history.isEmpty { app.launchEnvironment["LEDGER_TEST_AGENT_HISTORY"] = history.joined(separator: "|") }
        if let files { app.launchEnvironment["LEDGER_TEST_AGENT_HISTORY_FILES"] = files }
        if let answer { app.launchEnvironment["LEDGER_TEST_AGENT_ANSWER"] = answer }
        if steps > 0 { app.launchEnvironment["LEDGER_TEST_AGENT_STEPS"] = String(steps) }
        // An invented turn that holds at a stage (`LedgerAgentChatModel.testLiveTurn`).
        if let live { app.launchEnvironment["LEDGER_TEST_AGENT_LIVE"] = String(live) }
        // A change waiting under the conversation, and its recap (`LedgerAgentConversation.showTestPending`,
        // `LedgerAgentSessions.seedTestHistory`).
        if let pending { app.launchEnvironment["LEDGER_TEST_AGENT_PENDING"] = pending }
        if let recap { app.launchEnvironment["LEDGER_TEST_AGENT_RECAP"] = recap }
        // What an answer carries beyond its text (`LedgerAgentSessions.decorateTestAnswer`).
        if let extras { app.launchEnvironment["LEDGER_TEST_AGENT_EXTRAS"] = extras }
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu())
        app.buttons["local-ledger-create"].tap()
        app.buttons["local-ledger-confirm-create"].tap()
        XCTAssertTrue(app.staticTexts["财务概览"].waitForExistence(timeout: 30), app.debugDescription)
        app.terminate()
        app.open(URL(string: "ledger://agent")!)
        return app
        #else
        throw XCTSkip("Uses isolated simulator ledger")
        #endif
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        // Also written to a folder when one is given
        // (`TEST_RUNNER_UI_SCREENSHOT_DIR` on the xcodebuild command line).
        guard let dir = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
    }

    private func input(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["ledger-agent-input"].firstMatch
    }

    /// An interactive visual (`visual-jsx`): its controls move its numbers,
    /// and dragging its slider does not open the history drawer.
    func testInteractiveVisual() throws {
        let answer = """
        拨一下看看：

        ```visual-jsx
        const [months, setMonths] = useState(6)
        const [cut, setCut] = useState(false)
        const need = 8200 * (cut ? 0.5 : 1) * months
        <Visual title="应急金试算" unit="元">
          <Slider label="目标月数" value={months} min={1} max={24} unit="个月" onChange={setMonths} />
          <Toggle label="支出减半" value={cut} onChange={setCut} />
          <Picker label="快捷" value={months} options={[{ label: "三个月", value: 3 }, { label: "一年", value: 12 }]} onChange={setMonths} />
          <Stats variant="hero"><Stat label="需要" value={need} /></Stats>
          <Note>共 {months} 个月，需要 {need} 元</Note>
        </Visual>
        ```
        """
        let app = try launchAssistant(history: ["应急金要多少"], answer: answer)
        XCTAssertTrue(input(app).waitForExistence(timeout: 30), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch.tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "应急金要多少"))
            .allElementsBoundByIndex.filter { $0.isHittable }.min { $0.frame.minX < $1.frame.minX }
        try XCTUnwrap(row).tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["共 6 个月，需要 49200 元"].waitForExistence(timeout: 15), app.debugDescription)
        shot("jsx-01")
        app.switches.firstMatch.switches.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["共 6 个月，需要 24600 元"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["一年"].tap()
        XCTAssertTrue(app.staticTexts["共 12 个月，需要 49200 元"].waitForExistence(timeout: 5), app.debugDescription)
        app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 1)
        XCTAssertTrue(app.staticTexts["共 24 个月，需要 98400 元"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["ledger-agent-history-dismiss"].exists, "dragging the slider opened the drawer")
        shot("jsx-02")
    }

    /// The keyboard and the composer are one motion (the composer is pinned to
    /// the keyboard's layout guide), so what shows is that typing works with
    /// the keyboard up and that sending puts the keyboard away. The geometry
    /// is checked by screenshot (`shot`): the keyboard's frame in the
    /// accessibility tree lags its animation.
    /// The running turn at each stage: connecting, thinking, a call running,
    /// the reply streaming under a finished round, compacting. Then a tap
    /// opens the finished round, and the stop ends the turn.
    func testLiveTurn() throws {
        let stages = ProcessInfo.processInfo.environment["TEST_LIVE_STAGES"].map { $0.split(separator: ",").compactMap { Int($0) } }
            ?? Array(0...4)
        for stage in stages {
            let app = try launchAssistant(live: stage)
            let field = input(app)
            XCTAssertTrue(field.waitForExistence(timeout: 30), app.debugDescription)
            field.tap()
            app.typeText("上个月花了多少")
            app.buttons["ledger-agent-send"].tap()
            XCTAssertTrue(app.staticTexts["上个月花了多少"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            Thread.sleep(forTimeInterval: stage == 5 ? 12 : 2)
            shot("l-0\(stage)")
            if stage == 3 {
                let round = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "思考了")).firstMatch
                XCTAssertTrue(round.waitForExistence(timeout: 5))
                let footer = app.descendants(matching: .any)["ledger-agent-running"].firstMatch
                XCTAssertTrue(footer.waitForExistence(timeout: 5))
                let closed = footer.frame.minY
                round.tap()
                Thread.sleep(forTimeInterval: 1)
                shot("l-05-round-open")
                XCTAssertGreaterThan(footer.frame.minY, closed + 20, "opening the round did not push the footer down")
                // Closed again, the footer comes back up rather than leaving
                // the opened round's room empty above it.
                round.tap()
                Thread.sleep(forTimeInterval: 1)
                XCTAssertEqual(footer.frame.minY, closed, accuracy: 2, "the footer stayed where the open round put it")
                shot("l-06-round-closed")
            }
            app.terminate()
        }
    }

    /// An artifact whose reply ended while the app was away: its row was
    /// drawn then, and must not keep the privacy redaction of that moment.
    /// Opened back in front, the page shows its numbers, not grey blocks.
    func testArtifactFinishedInBackgroundIsNotRedacted() throws {
        let app = try launchAssistant(live: 7)
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 30), app.debugDescription)
        field.tap()
        app.typeText("做个看板")
        app.buttons["ledger-agent-send"].tap()
        XCTAssertTrue(app.staticTexts["做个看板"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        let card = app.buttons["ledger-agent-artifact-card"].firstMatch
        XCTAssertFalse(card.exists, "the reply ended before the app went away")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        Thread.sleep(forTimeInterval: 8)
        app.activate()
        XCTAssertTrue(card.waitForExistence(timeout: 20), app.debugDescription)
        Thread.sleep(forTimeInterval: 2)
        card.tap()
        let probe = app.descendants(matching: .any)["ledger-agent-artifact-redaction"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        shot("artifact-finished-in-background")
        XCTAssertEqual(probe.label, "drawn", "the artifact page is drawn redacted")
    }

    /// The cards under a conversation: a change waiting to be written (two
    /// files, then one opened), with its recap; a change that failed
    /// validation under a recap older than the last answer; a conflict with
    /// no recap yet, only its button.
    func testCards() throws {
        let cases: [(pending: String, recap: String, shot: String)] = [
            ("ready", "问了上个月一共花了多少\\n找到 ¥8,214.50，比十月少 6%\\n改动还没写入账本", "c-01-ready"),
            ("invalid", "~问了上个月一共花了多少\\n找到 ¥8,214.50", "c-03-invalid-stale"),
            ("conflict", "", "c-04-conflict-no-recap"),
            ("ready1", "问了上个月一共花了多少", "c-05-one-file"),
            ("many", "", "c-06-many"),
        ]
        for item in cases {
            let app = try launchAssistant(history: ["上个月花了多少"], answer: "上个月一共花了 ¥8,214.50。",
                                          pending: item.pending, recap: item.recap)
            XCTAssertTrue(input(app).waitForExistence(timeout: 30), app.debugDescription)
            Thread.sleep(forTimeInterval: 1)
            app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch.tap()
            XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "上个月花了多少"))
                .allElementsBoundByIndex.filter { $0.isHittable }.min { $0.frame.minX < $1.frame.minX }
            try XCTUnwrap(row).tap()
            XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForNonExistence(timeout: 10))
            let list = app.descendants(matching: .any)["ledger-agent-list"].firstMatch
            for _ in 0..<3 { list.swipeUp(velocity: .fast) }
            Thread.sleep(forTimeInterval: 1.5)
            shot(item.shot)
            if item.pending == "many" {
                XCTAssertTrue(app.descendants(matching: .any)["ledger-agent-write-group"].firstMatch.exists, app.debugDescription)
                app.buttons["ledger-agent-write-toggle"].firstMatch.tap()
                Thread.sleep(forTimeInterval: 1.5)
                shot("c-07-many-open")
            }
            if item.pending == "ready" {
                let files = app.buttons["ledger-agent-change-files"].firstMatch
                XCTAssertTrue(files.waitForExistence(timeout: 5), app.debugDescription)
                files.tap()
                Thread.sleep(forTimeInterval: 1)
                let file = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "accounts.bean")).firstMatch
                XCTAssertTrue(file.waitForExistence(timeout: 5), app.debugDescription)
                file.tap()
                Thread.sleep(forTimeInterval: 1.5)
                shot("c-02-file-open")
            }
            app.terminate()
        }
    }

    /// What an answer carries under its text: a write folded behind its
    /// button, then opened, with a settings change, 已更新记忆 and 核对并写入账本;
    /// an undone write and settings change under an older build's tool
    /// calls, then the calls opened; a single choice; a multiple choice, two
    /// options ticked.
    func testAnswerExtras() throws {
        let cases: [(extras: String, shot: String)] = [
            ("write,settings,memory,draft", "e-01-write"),
            ("write2,undone,settings-undone,tools", "e-03-undone"),
            ("ask", "e-05-ask"),
            ("ask-multi", "e-06-ask-multi"),
        ]
        for item in cases {
            let app = try launchAssistant(history: ["上个月花了多少"], answer: "上个月一共花了 ¥8,214.50。", extras: item.extras)
            XCTAssertTrue(input(app).waitForExistence(timeout: 30), app.debugDescription)
            Thread.sleep(forTimeInterval: 1)
            app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch.tap()
            XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "上个月花了多少"))
                .allElementsBoundByIndex.filter { $0.isHittable }.min { $0.frame.minX < $1.frame.minX }
            try XCTUnwrap(row).tap()
            XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForNonExistence(timeout: 10))
            let list = app.descendants(matching: .any)["ledger-agent-list"].firstMatch
            for _ in 0..<3 { list.swipeUp(velocity: .fast) }
            Thread.sleep(forTimeInterval: 1.5)
            shot(item.shot)
            switch item.shot {
            case "e-01-write":
                let toggle = app.buttons["ledger-agent-write-toggle"].firstMatch
                XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
                toggle.tap()
                // The card opens downward, where it is.
                Thread.sleep(forTimeInterval: 1)
                shot("e-02a-write-opened-in-place")
                for _ in 0..<3 { list.swipeUp(velocity: .fast) }
                Thread.sleep(forTimeInterval: 1.5)
                shot("e-02-write-open")
            case "e-03-undone":
                let tools = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "读取了账本")).firstMatch
                XCTAssertTrue(tools.waitForExistence(timeout: 5), app.debugDescription)
                tools.tap()
                Thread.sleep(forTimeInterval: 1.5)
                shot("e-04-tools-open")
            case "e-06-ask-multi":
                let options = app.descendants(matching: .any).matching(identifier: "ledger-agent-choice")
                // SwiftUI's choices did not reach the runner.
                guard options.firstMatch.waitForExistence(timeout: 5) else { break }
                options.element(boundBy: 0).tap()
                options.element(boundBy: 2).tap()
                Thread.sleep(forTimeInterval: 1)
                shot("e-07-ask-picked")
            default: break
            }
            app.terminate()
        }
    }

    /// The write card at the end of a long answer opens downward where it
    /// is: the list does not follow it to its new end.
    func testWriteCardOpensInPlace() throws {
        let app = try launchAssistant(history: ["上个月花了多少"], answer: Self.richAnswer, steps: 6,
                                      extras: "write,settings,memory")
        XCTAssertTrue(input(app).waitForExistence(timeout: 30), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch.tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "上个月花了多少"))
            .allElementsBoundByIndex.filter { $0.isHittable }.min { $0.frame.minX < $1.frame.minX }
        try XCTUnwrap(row).tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForNonExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        shot("w-01-end")
        let toggle = app.buttons["ledger-agent-write-toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
        let before = toggle.frame.minY
        toggle.tap()
        Thread.sleep(forTimeInterval: 0.1)
        shot("w-02-opening")
        Thread.sleep(forTimeInterval: 1.5)
        shot("w-03-open")
        XCTAssertEqual(toggle.frame.minY, before, accuracy: 1, "the card moved when it opened")
        toggle.tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot("w-04-closed")
        XCTAssertEqual(toggle.frame.minY, before, accuracy: 1, "the card moved when it closed")
    }

    func testTypingAndSendingWithTheKeyboard() throws {
        let app = try launchAssistant()
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 30), app.debugDescription)
        field.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        shot("composer-keyboard-up")
        app.typeText("你好")
        let send = app.buttons["ledger-agent-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        let gone = Date().addingTimeInterval(8)
        while Date() < gone, keyboard.exists { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertFalse(keyboard.exists, "sending left the keyboard up")
        XCTAssertTrue(app.staticTexts["你好"].firstMatch.waitForExistence(timeout: 10), "the question is not in the conversation")
        shot("composer-keyboard-down")
    }

    func testHistoryDrawerLeavesThePageWhereItWas() throws {
        let app = try launchAssistant()
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 30), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        let rest = field.frame
        let history = app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.tap()
        // The veil over the page's card is there while the drawer is open.
        let veil = app.buttons["ledger-agent-history-dismiss"]
        XCTAssertTrue(veil.waitForExistence(timeout: 10), "the drawer did not open")
        Thread.sleep(forTimeInterval: 1)
        shot("history-open")
        veil.tap()
        let closed = Date().addingTimeInterval(5)
        while Date() < closed, veil.exists { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertFalse(veil.exists, "the drawer did not close")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the page did not come back")
        XCTAssertEqual(field.frame.minY, rest.minY, accuracy: 2)
        XCTAssertEqual(field.frame.height, rest.height, accuracy: 2)
    }

    /// The page through one visit, a screenshot at each stop, so each step of
    /// moving the page to UIKit can be checked against the one before:
    /// the empty state, the keyboard up, a question sent and failed (the
    /// stand-in key reaches no model), the bar once a conversation has begun,
    /// its menu, the rename alert, the attach menu and the history drawer.
    func testWalkThroughThePage() throws {
        let app = try launchAssistant()
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.staticTexts["今天想查点什么？"].waitForExistence(timeout: 10), "no greeting")
        Thread.sleep(forTimeInterval: 1.5)
        shot("walk-01-empty")

        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        shot("walk-02-keyboard")
        app.typeText("上个月餐饮花了多少")
        Thread.sleep(forTimeInterval: 0.5)
        shot("walk-03-typed")
        app.buttons["ledger-agent-send"].tap()
        Thread.sleep(forTimeInterval: 1)
        shot("walk-03b-sent")
        XCTAssertTrue(app.staticTexts["上个月餐饮花了多少"].firstMatch.waitForExistence(timeout: 10), "the question was not sent")
        let failure = app.descendants(matching: .any)["ledger-agent-error"].firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 60), "no failure row for the stand-in key")
        Thread.sleep(forTimeInterval: 1)
        shot("walk-04-failed")
        // The failed question waits in the composer again.
        XCTAssertTrue(app.buttons["ledger-agent-new"].firstMatch.exists, "no 新对话 once the conversation began")

        // SwiftUI's bar reported the menu where 新对话 is once that button
        // came in (a stale accessibility frame), so a tap on the menu landed
        // on 新对话; the menu is the next button to its right.
        let more = app.buttons["ledger-agent-more"].firstMatch
        let new = app.buttons["ledger-agent-new"].firstMatch.frame
        if more.frame.intersects(new) {
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: new.maxX + 22, dy: new.midY)).tap()
        } else {
            more.tap()
        }
        Thread.sleep(forTimeInterval: 0.8)
        shot("walk-05-menu")
        // A SwiftUI menu's items are found by their label, a UIKit one's by
        // their identifier too.
        let rename = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ OR label == %@", "ledger-agent-rename", "重命名")).firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 5), "the bar's menu has no 重命名\n\(app.debugDescription)")
        rename.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5), "no rename alert")
        Thread.sleep(forTimeInterval: 0.5)
        shot("walk-06-rename")
        app.alerts.firstMatch.buttons["取消"].tap()
        Thread.sleep(forTimeInterval: 0.8)

        app.buttons["ledger-agent-attach"].firstMatch.tap()
        // 拍照 only where there is a camera, which the CI's simulator has not.
        XCTAssertTrue(app.descendants(matching: .any)["从相册选截图或照片"].firstMatch.waitForExistence(timeout: 5), "no attach menu")
        Thread.sleep(forTimeInterval: 0.5)
        shot("walk-07-attach")
        // A tap above the menu puts it away.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        Thread.sleep(forTimeInterval: 0.8)

        let history = app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch
        history.tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
        Thread.sleep(forTimeInterval: 1)
        shot("walk-08-history")
        app.buttons["ledger-agent-history-dismiss"].tap()
        Thread.sleep(forTimeInterval: 1)

        app.buttons["ledger-agent-new"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["今天想查点什么？"].waitForExistence(timeout: 10), "新对话 did not bring the greeting back")
        Thread.sleep(forTimeInterval: 1.5)
        shot("walk-09-new")
    }

    /// What the page shows in place of the conversation: the intro before a
    /// model is set up, the consent before the first question, and the lock
    /// without a purchase.
    func testFullPageStates() throws {
        let intro = try launchAssistant(key: nil)
        let setUp = intro.buttons["ledger-agent-setup"].firstMatch
        _ = setUp.waitForExistence(timeout: 30)
        Thread.sleep(forTimeInterval: 1)
        shot("state-01-intro")
        XCTAssertTrue(setUp.exists, intro.debugDescription)
        intro.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shot("state-02-intro-end")
        setUp.tap()
        XCTAssertTrue(intro.navigationBars["Pilot 设置"].waitForExistence(timeout: 5), "设置模型与 Key opened no settings")
        intro.terminate()

        let consent = try launchAssistant(asksConsent: true)
        let agree = consent.buttons["ai-consent-agree"].firstMatch
        _ = agree.waitForExistence(timeout: 30)
        Thread.sleep(forTimeInterval: 1)
        shot("state-03-consent")
        XCTAssertTrue(agree.exists, consent.debugDescription)
        agree.tap()
        XCTAssertTrue(input(consent).waitForExistence(timeout: 10), "agreeing did not open the conversation")
        consent.terminate()

        let locked = try launchAssistant(access: "none")
        let unlock = locked.buttons["查看购买方案"].firstMatch
        _ = unlock.waitForExistence(timeout: 30)
        Thread.sleep(forTimeInterval: 1)
        shot("state-04-locked")
        XCTAssertTrue(unlock.exists, locked.debugDescription)
    }

    /// AI 开账 has no ledger yet: its menu opens 模型与密钥 alone, which
    /// must not need the ledger's session.
    func testSetupModelSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--local-ui-testing"]
        app.launchEnvironment["LEDGER_LOCAL_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.revealLedgerSetupMenu(), app.debugDescription)
        app.buttons["ledger-setup-model-settings"].tap()
        XCTAssertTrue(app.navigationBars["模型与密钥"].waitForExistence(timeout: 10), "模型与密钥 did not open")
        XCTAssertTrue(app.descendants(matching: .any)["ledger-agent-provider"].firstMatch.waitForExistence(timeout: 5),
                      "no providers")
        Thread.sleep(forTimeInterval: 1)
        shot("setup-01-model")
        app.navigationBars["模型与密钥"].buttons["完成"].tap()
        XCTAssertTrue(app.buttons["ledger-setup-more"].waitForExistence(timeout: 5), "the sheet did not close")
    }

    /// Pilot 设置 page by page: the list, 模型与密钥 with a listed provider and
    /// a custom endpoint, the model list, 可用工具 and 高级. What is changed on
    /// the way is changed back.
    func testSettingsPages() throws {
        let app = try launchAssistant()
        XCTAssertTrue(input(app).waitForExistence(timeout: 30), app.debugDescription)
        app.buttons["ledger-agent-more"].firstMatch.tap()
        app.descendants(matching: .any)["ledger-agent-settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Pilot 设置"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1.5)
        shot("set-01-root")
        // 写入账本: another choice, then back.
        let policies = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ledger-agent-write-policy-'"))
        let chosen = policies.allElementsBoundByIndex.first { $0.isSelected }
        let other = policies.allElementsBoundByIndex.first { !$0.isSelected }
        other?.tap()
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertTrue(other?.isSelected ?? false, "a write policy tap did not select it")
        shot("set-02-policy")
        chosen?.tap()
        app.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shot("set-03-root-end")

        app.descendants(matching: .any)["ledger-agent-tools"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["可用工具"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        shot("set-04-tools")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        Thread.sleep(forTimeInterval: 1)
        app.descendants(matching: .any)["ledger-agent-advanced"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["高级"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        shot("set-05-advanced")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        Thread.sleep(forTimeInterval: 1)
        app.swipeDown()
        Thread.sleep(forTimeInterval: 1)

        app.descendants(matching: .any)["ledger-agent-settings-model"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["模型与密钥"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        shot("set-06-model")
        app.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shot("set-07-model-end")
        app.swipeDown()
        Thread.sleep(forTimeInterval: 0.5)
        let providers = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ledger-agent-provider-'"))
        let provider = providers.allElementsBoundByIndex.first { $0.isSelected }?.identifier
        app.descendants(matching: .any)["ledger-agent-model"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot("set-08-picker")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        Thread.sleep(forTimeInterval: 1)
        let custom = app.descendants(matching: .any)["ledger-agent-provider-custom"].firstMatch
        let chips = app.descendants(matching: .any)["ledger-agent-provider"].firstMatch
        chips.swipeLeft()
        chips.swipeLeft()
        Thread.sleep(forTimeInterval: 0.8)
        custom.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(app.descendants(matching: .any)["ledger-agent-custom-url"].firstMatch.waitForExistence(timeout: 5),
                      "the custom endpoint shows no fields")
        shot("set-09-custom")
        if let provider {
            let back = app.descendants(matching: .any)[provider].firstMatch
            chips.swipeRight()
            chips.swipeRight()
            Thread.sleep(forTimeInterval: 0.8)
            back.tap()
            Thread.sleep(forTimeInterval: 0.8)
            XCTAssertTrue(back.isSelected, "the provider did not change back")
        }
    }

    /// 记忆 through one visit: turned on, a topic file made, the overview
    /// written and saved.
    func testMemoryPages() throws {
        let app = try launchAssistant()
        XCTAssertTrue(input(app).waitForExistence(timeout: 30), app.debugDescription)
        app.buttons["ledger-agent-more"].firstMatch.tap()
        app.descendants(matching: .any)["ledger-agent-settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Pilot 设置"].waitForExistence(timeout: 5))
        app.swipeUp()
        app.descendants(matching: .any)["ledger-agent-memory"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["记忆"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1.5)
        shot("mem-01-empty")
        let toggle = app.switches["ledger-agent-uses-memory"].firstMatch
        toggle.tap()
        Thread.sleep(forTimeInterval: 0.8)
        shot("mem-02-on")

        app.descendants(matching: .any)["ledger-agent-memory-new"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["新建主题文件"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        shot("mem-03-new")
        let path = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'merchants'")).firstMatch
        path.tap()
        path.typeText("cards")
        let when = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH '例如'")).firstMatch
        when.tap()
        when.typeText("Card due dates")
        app.navigationBars["新建主题文件"].buttons["创建"].tap()
        Thread.sleep(forTimeInterval: 1.5)
        let listed = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'cards.md'")).firstMatch
        XCTAssertTrue(listed.waitForExistence(timeout: 5), "the new file is not listed")
        shot("mem-04-listed")

        app.descendants(matching: .any)["ledger-agent-memory-index"].firstMatch.tap()
        let editor = app.textViews["ledger-agent-memory-editor"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        shot("mem-05-index")
        editor.tap()
        editor.typeText("- Month means calendar month")
        app.buttons["ledger-agent-memory-save"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        shot("mem-06-saved")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot("mem-07-back")
        let preview = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Month means calendar month'")).firstMatch
        XCTAssertTrue(preview.exists, "the overview preview did not update")
        toggle.tap()

        // The same page from the history drawer, under the app's own bar.
        app.swipeDown(velocity: .fast)
        Thread.sleep(forTimeInterval: 1)
        app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch.tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
        Thread.sleep(forTimeInterval: 1)
        app.descendants(matching: .any)["ledger-agent-drawer-memory"].firstMatch.tap()
        XCTAssertTrue(app.switches["ledger-agent-uses-memory"].firstMatch.waitForExistence(timeout: 5), "the drawer opened no memory page")
        Thread.sleep(forTimeInterval: 1.5)
        shot("mem-08-drawer")
        app.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shot("mem-09-drawer-end")
    }

    func testBarAndComposerMenus() throws {
        let app = try launchAssistant()
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 30), app.debugDescription)

        app.buttons["ledger-agent-more"].firstMatch.tap()
        let settings = app.descendants(matching: .any)["ledger-agent-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "the bar's menu has no Pilot 设置")
        settings.tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot("settings-sheet")
        // Its content, not the privacy cover over it.
        XCTAssertTrue(app.navigationBars["Pilot 设置"].waitForExistence(timeout: 5), "the settings sheet shows no settings")
        XCTAssertFalse(app.buttons["ledger-agent-more"].firstMatch.isHittable, "the settings sheet did not cover the page")
        app.swipeDown(velocity: .fast)
        Thread.sleep(forTimeInterval: 1)

        app.buttons["ledger-agent-attach"].firstMatch.tap()
        shot("attach-menu")
        // 拍照 only where there is a camera, which the CI's simulator has not.
        XCTAssertTrue(app.descendants(matching: .any)["从相册选截图或照片"].firstMatch.waitForExistence(timeout: 5), "no attach menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        Thread.sleep(forTimeInterval: 1)

        // The composer's second row: the model chip's two menus.
        field.tap()
        let model = app.buttons["ledger-agent-quick-model"].firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 5), "focus did not open the second row")
        model.tap()
        XCTAssertTrue(app.descendants(matching: .any)["Pilot 设置…"].firstMatch.waitForExistence(timeout: 5), "no model menu")
        shot("model-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        Thread.sleep(forTimeInterval: 1)
        let thinking = app.buttons["ledger-agent-quick-thinking"].firstMatch
        XCTAssertTrue(thinking.waitForExistence(timeout: 5), "the second row folded when the model menu closed")
        thinking.tap()
        Thread.sleep(forTimeInterval: 1)
        shot("thinking-menu")
    }

    /// The history drawer through one visit, a screenshot at each stop: three
    /// saved conversations listed, a row's long-press menu, one pinned (已置顶 over
    /// 最近), a search, the footer's settings menu and a row's swipe.
    func testHistoryDrawerWalkThrough() throws {
        let app = try launchAssistant(history: ["信用卡还要还多少", "上个月餐饮花了多少", "把打车都归到交通"])
        XCTAssertTrue(input(app).waitForExistence(timeout: 30), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)

        let history = app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch
        history.tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
        Thread.sleep(forTimeInterval: 1)
        shot("drawer-00-opened")
        // A conversation's row: the leftmost element named for it (the page's
        // bar, aside under the drawer, may name the same conversation).
        func row(_ title: String) -> XCUIElement {
            let named = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title))
            XCTAssertTrue(named.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            return named.allElementsBoundByIndex.filter { $0.isHittable }.min { $0.frame.minX < $1.frame.minX } ?? named.firstMatch
        }
        let older = row("上个月餐饮花了多少")
        Thread.sleep(forTimeInterval: 1)
        shot("drawer-01-open")

        older.press(forDuration: 1.2)
        let pin = app.buttons["置顶"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5), "no row menu")
        Thread.sleep(forTimeInterval: 0.5)
        shot("drawer-02-menu")
        pin.tap()
        XCTAssertTrue(app.staticTexts["已置顶"].firstMatch.waitForExistence(timeout: 5), "not pinned")
        Thread.sleep(forTimeInterval: 1.5)
        shot("drawer-03-pinned")

        app.buttons["ledger-agent-history-search"].tap()
        let search = app.textFields["ledger-agent-history-search-field"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "no search field")
        app.typeText("信用卡")
        Thread.sleep(forTimeInterval: 1)
        shot("drawer-04-search")
        app.buttons["ledger-agent-history-search-close"].tap()
        Thread.sleep(forTimeInterval: 1)

        app.buttons["ledger-agent-history-more"].tap()
        XCTAssertTrue(app.buttons["清空历史"].firstMatch.waitForExistence(timeout: 5), "no footer menu")
        Thread.sleep(forTimeInterval: 0.5)
        shot("drawer-05-footer-menu")
        // Away from the menu, on the drawer's title.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12)).tap()
        Thread.sleep(forTimeInterval: 1)

        let newer = row("信用卡还要还多少")
        newer.swipeRight()
        Thread.sleep(forTimeInterval: 1)
        shot("drawer-06-swipe")
    }

    /// A question's row through its states, a screenshot at each: sent with
    /// files, under a notice of a change left unwritten, being edited, edited
    /// and sent again (2/2), its first version again, and regenerated without
    /// an answer (the way back to the earlier one).
    func testQuestionRows() throws {
        let app = try launchAssistant(history: ["!把这两份账单记进账本>账单截图.png,招商银行信用卡流水-2026年11月.csv"])
        XCTAssertTrue(input(app).waitForExistence(timeout: 30), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch.tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "把这两份账单记进账本"))
            .allElementsBoundByIndex.filter { $0.isHittable }.min { $0.frame.minX < $1.frame.minX }
        try XCTUnwrap(row).tap()
        let edit = app.buttons["ledger-agent-edit-question"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["ledger-agent-restored-notice"].firstMatch.exists, "no restored notice")
        Thread.sleep(forTimeInterval: 1.5)
        shot("q-01-attachments")

        edit.tap()
        Thread.sleep(forTimeInterval: 1)
        shot("q-02-editing")
        app.typeText("，按日期排")
        app.buttons["ledger-agent-send"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["ledger-agent-error"].firstMatch.waitForExistence(timeout: 60), "no failure row")
        app.swipeDown()
        Thread.sleep(forTimeInterval: 1.5)
        shot("q-03-version")

        app.buttons["上一个版本"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot("q-04-first-version")

        // A regenerate that fails leaves the question without an answer, and
        // the way back to the earlier one beside it.
        app.buttons.matching(NSPredicate(format: "label == %@", "重新生成")).firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["ledger-agent-latest-answer"].firstMatch.waitForExistence(timeout: 60),
                      "no way back")
        app.swipeDown()
        Thread.sleep(forTimeInterval: 1.5)
        shot("q-05-latest-answer")
    }

    /// An answer with every kind of text block, invented figures: a heading,
    /// prose with bold, italic, code and a ledger link, a nested list, a
    /// quote, a table with an amount column, a rule and a code block. Shot at
    /// its top and its end.
    static let richAnswer = """
    ## 十一月支出概览

    上个月一共花了 **¥8,214.50**，比十月*少* 6%。主要是 `Expenses:Food`，可以看看[打车记录](ledger://search?q=打车)。

    1. 餐饮：¥2,310.00
    2. 交通：¥640.00
       - 打车 ¥420.00
       - 地铁 ¥220.00
    3. 购物：¥1,880.00

    > 这些数字只算了账本里已记的交易，还没导入的信用卡账单不在里面。

    | 分类 | 金额 | 占比 |
    | --- | --- | --- |
    | 餐饮 | ¥2,310.00 | 28% |
    | 购物 | ¥1,880.00 | 23% |
    | 交通 | ¥640.00 | 8% |

    ---

    记账可以这样写：

    ```
    2026-11-30 * "超市" "日用品"
      Expenses:Shopping  128.50 CNY
      Liabilities:CreditCard
    ```

    需要我给打车单独做一个月度预算吗？
    """

    /// The reads behind an answer open and close inside its row: the reply
    /// under them moves down and back up, neither covered nor left far below.
    func testAnswerTimelineResizesTheRow() throws {
        let app = try launchAssistant(history: ["上个月花了多少"], answer: "上个月一共花了 ¥8,214.50。\n\n比十月少 6%。",
                                      steps: Int(ProcessInfo.processInfo.environment["TEST_AGENT_STEPS"] ?? "") ?? 2)
        XCTAssertTrue(input(app).waitForExistence(timeout: 30), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch.tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "上个月花了多少"))
            .allElementsBoundByIndex.filter { $0.isHittable }.min { $0.frame.minX < $1.frame.minX }
        try XCTUnwrap(row).tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForNonExistence(timeout: 10), "the drawer did not close")
        Thread.sleep(forTimeInterval: 1.5)
        let reply = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "8,214.50")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), app.debugDescription)
        let process = app.buttons["ledger-agent-process"].firstMatch

        /// The reply starts under everything the reads show, close under it.
        func checkReplyFollowsTheReads(_ name: String, checks: Bool = true) {
            Thread.sleep(forTimeInterval: 1.2)
            shot(name)
            guard checks else { return }
            // A long timeline pushes the reply off screen: only the pictures.
            guard (Int(ProcessInfo.processInfo.environment["TEST_AGENT_STEPS"] ?? "") ?? 2) <= 2 else { return }
            let above = app.descendants(matching: .any).allElementsBoundByIndex.filter { element in
                let frame = element.frame
                return frame.minY >= process.frame.minY && frame.maxY < reply.frame.minY + 200
                    && frame.height < 400 && !frame.isEmpty && element.elementType != .textView
                    && element.elementType != .other && element.elementType != .cell && element.isHittable
            }
            let bottom = above.map { $0.frame.maxY }.filter { $0 < reply.frame.maxY }.max() ?? process.frame.maxY
            XCTAssertGreaterThanOrEqual(reply.frame.minY + 1, bottom, "\(name): the reads cover the reply")
            XCTAssertLessThan(reply.frame.minY - bottom, 70, "\(name): a gap under the reads")
        }

        checkReplyFollowsTheReads("t-01-closed")
        process.tap()
        checkReplyFollowsTheReads("t-02-open")
        let tool = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "bash")).firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 5), app.debugDescription)
        tool.tap()
        checkReplyFollowsTheReads("t-03-tool-open")
        tool.tap()
        checkReplyFollowsTheReads("t-04-tool-closed")
        process.tap()
        checkReplyFollowsTheReads("t-05-closed-again")

        // The rest of the rail: a merged run, a failed call, the earlier
        // steps, a folded thought.
        process.tap()
        checkReplyFollowsTheReads("t-06-open-again")
        let group = app.buttons["ledger-agent-tool-group"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5), app.debugDescription)
        group.tap()
        checkReplyFollowsTheReads("t-07-group-open", checks: false)
        group.tap()
        let failed = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "失败")).firstMatch
        XCTAssertTrue(failed.waitForExistence(timeout: 5), app.debugDescription)
        failed.tap()
        checkReplyFollowsTheReads("t-08-failure-open", checks: false)
        failed.tap()
        let earlier = app.buttons["ledger-agent-earlier-steps"].firstMatch
        XCTAssertTrue(earlier.waitForExistence(timeout: 5), app.debugDescription)
        earlier.tap()
        checkReplyFollowsTheReads("t-09-earlier", checks: false)
        let thought = app.descendants(matching: .any)["ledger-agent-thinking"].firstMatch
        thought.tap()
        checkReplyFollowsTheReads("t-10-thought-open", checks: false)
    }

    func testAnswerBlocks() throws {
        let app = try launchAssistant(history: ["上个月花了多少"], answer: Self.richAnswer)
        XCTAssertTrue(input(app).waitForExistence(timeout: 30), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch.tap()
        XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "上个月花了多少"))
            .allElementsBoundByIndex.filter { $0.isHittable }.min { $0.frame.minX < $1.frame.minX }
        try XCTUnwrap(row).tap()
        let list = app.descendants(matching: .any)["ledger-agent-list"].firstMatch
        let veil = app.buttons["ledger-agent-history-dismiss"]
        XCTAssertTrue(veil.waitForNonExistence(timeout: 10), "the drawer did not close")
        Thread.sleep(forTimeInterval: 1)
        // To the top: where it lands does not depend on how tall the rows are.
        for _ in 0..<3 { list.swipeDown(velocity: .fast) }
        Thread.sleep(forTimeInterval: 1.5)
        shot("a-01-top")
        for _ in 0..<4 { list.swipeUp(velocity: .fast) }
        Thread.sleep(forTimeInterval: 1.5)
        shot("a-02-end")

        // A long press on copy offers the reply without its Markdown.
        app.buttons["ledger-agent-copy"].firstMatch.press(forDuration: 1)
        let plain = app.buttons["复制为纯文本"].firstMatch
        XCTAssertTrue(plain.waitForExistence(timeout: 5), "no plain-text copy on a long press")
        Thread.sleep(forTimeInterval: 0.5)
        shot("a-04-copy-menu")
        plain.tap()
        Thread.sleep(forTimeInterval: 0.5)

        // 复制 on the code block (the runner may not read the pasteboard).
        XCTAssertTrue(app.buttons["ledger-agent-code-copy"].firstMatch.isHittable, "no copy button on the code")

        // A ledger link opens the page it names, not a browser.
        for _ in 0..<3 { list.swipeDown(velocity: .fast) }
        Thread.sleep(forTimeInterval: 1)
        let link = app.links["打车记录"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
        link.tap()
        Thread.sleep(forTimeInterval: 2)
        shot("a-03-link")
        XCTAssertFalse(list.isHittable, "the link did not leave the conversation")
    }

    /// Scrolls through saved conversations exported from a device, newest
    /// first, for profiling: `LEDGER_PROFILE_CONVERSATIONS=<path>|…` (passed
    /// as `TEST_RUNNER_LEDGER_PROFILE_CONVERSATIONS`) names their JSON files.
    /// Each opens from the history drawer by its title and is flung up and
    /// down; the scroll hitch time is measured.
    func testScrollExportedConversation() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let files = environment["LEDGER_PROFILE_CONVERSATIONS"] else {
            throw XCTSkip("No exported conversation given")
        }
        // `LEDGER_PROFILE_LIVE_ROUNDS=n`: a question is sent in it, and an
        // invented turn of n rounds runs while the list is scrolled
        // (`LedgerAgentChatModel.testLiveTurn`, stage 6).
        let liveRounds = environment["LEDGER_PROFILE_LIVE_ROUNDS"]
        let app = XCUIApplication()
        if let liveRounds { app.launchEnvironment["LEDGER_TEST_AGENT_LIVE_ROUNDS"] = liveRounds }
        let launched = try launchAssistant(live: liveRounds == nil ? nil : 6, files: files, app: app)
        XCTAssertTrue(input(launched).waitForExistence(timeout: 30), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        // `LEDGER_PROFILE_TITLE` empty: a new conversation, for a baseline.
        if let title = environment["LEDGER_PROFILE_TITLE"], !title.isEmpty {
            app.buttons.matching(NSPredicate(format: "label == %@", "历史对话")).firstMatch.tap()
            XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForExistence(timeout: 10), "the drawer did not open")
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title))
                .allElementsBoundByIndex.filter { $0.isHittable }.min { $0.frame.minX < $1.frame.minX }
            try XCTUnwrap(row).tap()
            XCTAssertTrue(app.buttons["ledger-agent-history-dismiss"].waitForNonExistence(timeout: 10))
        }
        let list = app.descendants(matching: .any)["ledger-agent-list"].firstMatch
        if liveRounds != nil {
            input(app).tap()
            app.typeText("再核对一遍")
            app.buttons["ledger-agent-send"].tap()
            Thread.sleep(forTimeInterval: 3)
            shot("profile-sent")
            XCTAssertTrue(app.descendants(matching: .any)["ledger-agent-running"].firstMatch.waitForExistence(timeout: 10),
                          app.debugDescription)
        }
        Thread.sleep(forTimeInterval: 2)
        // `LEDGER_PROFILE_GO=<path>`: waits for that file before scrolling,
        // for a profiler to attach to the app first.
        if let go = ProcessInfo.processInfo.environment["LEDGER_PROFILE_GO"] {
            let deadline = Date().addingTimeInterval(120)
            while !FileManager.default.fileExists(atPath: go), Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        }
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
            for _ in 0..<4 { list.swipeDown(velocity: .fast) }
            for _ in 0..<4 { list.swipeUp(velocity: .fast) }
        }
    }
}
