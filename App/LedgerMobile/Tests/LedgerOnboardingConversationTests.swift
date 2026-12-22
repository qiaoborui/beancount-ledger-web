import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerOnboardingConversationTests: XCTestCase {
    private actor Recorder {
        private(set) var sent: [Data] = []
        var replies: [String]
        init(_ replies: [String]) { self.replies = replies }
        func next(_ data: Data) -> Data {
            sent.append(data)
            return Data((replies.isEmpty ? #"{"ok":false,"error":"no reply"}"# : replies.removeFirst()).utf8)
        }
    }

    private static let readyState = #"""
    {"draft":{"title":"日常账本","currency":"CNY","startDate":"2026-11-01",
      "accounts":[{"kind":"credit_card","name":"招行信用卡","account":"Liabilities:CreditCard:CMB","currency":"","openingBalance":"800"},
                  {"kind":"bank_card","name":"招商银行卡","account":"Assets:Bank:CMB","currency":"","openingBalance":"12345.6"},
                  {"kind":"cash","name":"港币现金","account":"Assets:Cash:HKD","currency":"HKD","openingBalance":""}],
      "incomeCategories":[{"name":"工资","account":"Income:Salary"}],
      "expenseCategories":[{"name":"餐饮","account":"Expenses:Food"}]},
     "ready":true}
    """#

    private static func requests(_ recorder: Recorder) async -> [[String: Any]] {
        await recorder.sent.map { (try? JSONSerialization.jsonObject(with: $0) as? [String: Any]) ?? [:] }
    }

    @MainActor
    private func conversation(_ recorder: Recorder) -> LedgerOnboardingConversation {
        LedgerOnboardingConversation(runner: LedgerAgentRunner(run: { await recorder.next($0) }, cancel: { _ in }),
            credentials: { .init(choice: .init(provider: "anthropic", model: "claude-sonnet-4-5"), apiKey: "k", thinking: nil) })
    }

    @MainActor
    private func waitUntilIdle(_ conversation: LedgerOnboardingConversation) async throws {
        for _ in 0..<2000 where conversation.isRunning { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertFalse(conversation.isRunning)
    }

    func testDraftDecodesTheNativeStateAndMapsToTheWizardSelections() throws {
        let state = try JSONDecoder().decode(LedgerOnboardingState.self, from: Data(Self.readyState.utf8))
        XCTAssertTrue(state.canCreate)
        XCTAssertEqual(state.draft.accountGroups.map(\.kind), ["cash", "bank_card", "credit_card"])
        let accounts = state.draft.accountSelections
        XCTAssertEqual(accounts.map(\.currency), ["CNY", "CNY", "HKD"])
        XCTAssertEqual(accounts.map(\.initialBalance), ["800", "12345.6", nil])
        XCTAssertEqual(accounts.map(\.isLiability), [true, false, false])
        XCTAssertEqual(state.draft.categorySelections.map(\.account), ["Income:Salary", "Expenses:Food"])

        let sparse = try JSONDecoder().decode(LedgerOnboardingState.self,
            from: Data(#"{"draft":{"title":"t","currency":"CNY","startDate":"","accounts":null,"incomeCategories":null,"expenseCategories":null},"ready":false}"#.utf8))
        XCTAssertEqual(sparse.draft.accounts, [])
        XCTAssertFalse(sparse.canCreate)
        var debtOnly = state
        debtOnly.draft.accounts.removeAll { !$0.isLiability }
        XCTAssertFalse(debtOnly.canCreate)
    }

    func testCoverageFollowsTheDraftHoweverItWasAnswered() throws {
        var state = LedgerOnboardingState()
        XCTAssertEqual(state.coverage.items.map(\.part), [.accounts, .debts, .income, .expenses])
        XCTAssertEqual(state.coverage.missing.map(\.part), [.accounts, .income, .expenses])
        XCTAssertFalse(state.coverage.isComplete)
        XCTAssertEqual(state.coverage.summary, "还缺 资金账户、收入分类、支出分类")
        XCTAssertEqual(state.coverage.items.map(\.label), ["资金账户", "待还款项", "收入分类", "支出分类"])

        // A card alone is money owed, not money kept, so the funds item stays
        // open however far the rest of the draft gets.
        state.draft.accounts = [.init(kind: "credit_card", name: "信用卡", account: "Liabilities:CreditCard:CMB", openingBalance: "800")]
        XCTAssertEqual(state.coverage.items.map(\.count), [0, 1, 0, 0])
        XCTAssertTrue(state.coverage.missing.contains { $0.part == .accounts })
        XCTAssertEqual(state.coverage.summary, "还缺 资金账户、收入分类、支出分类")

        // An answer that arrives ahead of the questions fills its part at
        // once; the line only names what is really absent.
        state.draft.expenseCategories = [.init(name: "餐饮", account: "Expenses:Food")]
        state.draft.incomeCategories = [.init(name: "工资", account: "Income:Salary")]
        XCTAssertEqual(state.coverage.items.map(\.label), ["资金账户", "待还款项 1", "收入分类 1", "支出分类 1"])
        XCTAssertEqual(state.coverage.missing.map(\.part), [.accounts])
        XCTAssertEqual(state.coverage.summary, "还缺 资金账户")

        state.draft.accounts.append(.init(kind: "bank_card", name: "招行", account: "Assets:Bank:CMB"))
        XCTAssertEqual(state.coverage.items.map(\.label), ["资金账户 1", "待还款项 1", "收入分类 1", "支出分类 1"])
        XCTAssertTrue(state.coverage.isComplete)
        XCTAssertEqual(state.coverage.summary, "资料齐了，可以看结构")
        // Coverage never claims more than the creation step accepts.
        XCTAssertEqual(state.coverage.isComplete, state.draft.isComplete)
        XCTAssertFalse(state.canCreate, "only a presented plan may create")
        state.ready = true
        XCTAssertTrue(state.canCreate)

        // Amounts owed are optional; a ledger holding none is still complete.
        state.draft.accounts.removeAll { $0.isLiability }
        XCTAssertTrue(state.coverage.isComplete)
        XCTAssertEqual(state.coverage.items.first { $0.part == .debts }?.count, 0)
    }

    func testTheOpeningSummarizesWhatWasCreatedAndOffersNextSteps() throws {
        var draft = LedgerOnboardingDraft()
        draft.title = "日常账本"
        draft.currency = "HKD"
        draft.accounts = [
            .init(kind: "bank_card", name: "汇丰", account: "Assets:Bank:HSBC", currency: "HKD"),
            .init(kind: "credit_card", name: "招行信用卡", account: "Liabilities:CreditCard:CMB", openingBalance: "800"),
        ]
        draft.incomeCategories = [.init(name: "工资", account: "Income:Salary")]
        draft.expenseCategories = [.init(name: "餐饮", account: "Expenses:Food"), .init(name: "交通", account: "Expenses:Transport")]

        let opening = LedgerAgentOpening(draft: draft)
        XCTAssertTrue(opening.text.contains("「日常账本」建好了"))
        XCTAssertTrue(opening.text.contains("2 个账户、3 个分类"))
        XCTAssertTrue(opening.text.contains("HKD"))
        XCTAssertEqual(opening.steps, LedgerAgentAbility.all.map(\.prompt))
        XCTAssertFalse(opening.ask.allowsMultiple, "a step is one tap, not a checklist")
        XCTAssertEqual(opening.ask.options, opening.steps)
        XCTAssertFalse(opening.ask.options.contains(where: { $0.contains(":") }), "no account paths reach the user")
    }

    func testEveryOpeningSaysWhatPilotCanDo() throws {
        let openings: [LedgerAgentOpening] = [
            LedgerAgentOpening(draft: LedgerOnboardingDraft()), .connected(name: "生活账本"),
            .created(name: "生活账本", currency: "CNY"), .imported(name: "生活账本"),
        ]
        for opening in openings {
            let tiles = try XCTUnwrap(opening.ask.tiles)
            XCTAssertEqual(tiles.map(\.title), LedgerAgentAbility.all.map(\.title))
            XCTAssertEqual(opening.ask.options.count, tiles.count, "every tile asks something")
        }
        // The tiles come back with a reopened conversation, and a card saved
        // before there were tiles still opens.
        let ask = openings[0].ask
        XCTAssertEqual(try JSONDecoder().decode(LedgerAgentAsk.self, from: JSONEncoder().encode(ask)), ask)
        XCTAssertNil(try JSONDecoder().decode(LedgerAgentAsk.self, from: Data(#"{"question":"?","options":["a"]}"#.utf8)).tiles)
        XCTAssertTrue(openings[2].text.hasPrefix("「生活账本」建好了，用 CNY 记账。"))
    }

    /// Pilot can be on screen before the greeting for its ledger is written;
    /// it takes that one, and leaves one for a ledger it has not bound yet.
    @MainActor
    func testAGreetingWrittenAfterTheBindIsTakenOnlyForItsLedger() async throws {
        let first = UUID(), second = UUID()
        let storage = LedgerAgentSessions.Storage(save: { _, _ in }, load: { [Data]() },
                                                  remove: { _ in }, removeAll: {})
        let opening = LedgerAgentOpening.created(name: "生活账本", currency: "CNY")
        let sessions = LedgerAgentSessions()
        sessions.bind(ledger: first, storage: storage)
        sessions.pendingOpening = opening
        sessions.pendingOpeningLedger = second
        sessions.takeOpening()
        XCTAssertNotNil(sessions.pendingOpening)
        XCTAssertTrue(sessions.current.messages.isEmpty)

        sessions.pendingOpeningLedger = first
        sessions.takeOpening()
        XCTAssertNil(sessions.pendingOpening)
        XCTAssertEqual(sessions.current.messages.first?.text, opening.text)
    }

    @MainActor
    func testTheAssistantOpensWithTheGreetingInsteadOfASpentTurn() async throws {
        let opening = LedgerAgentOpening(draft: LedgerOnboardingDraft())
        let conversation = LedgerAgentConversation()
        conversation.greet(opening)
        XCTAssertEqual(conversation.messages.count, 1)
        XCTAssertEqual(conversation.messages.first?.role, .assistant)
        XCTAssertEqual(conversation.messages.first?.text, opening.text)
        XCTAssertEqual(conversation.messages.first?.ask?.options, opening.steps)
        // The greeting is the app's, not the model's: it is not replayed as
        // something the assistant said, so the first question starts clean.
        XCTAssertTrue(LedgerAgentHistory.entries(from: conversation.messages).isEmpty)

        // A greeting never replaces work already in a conversation.
        conversation.greet(opening)
        XCTAssertEqual(conversation.messages.count, 1)

        // The sessions open it as their conversation once, then forget it.
        let sessions = LedgerAgentSessions()
        sessions.pendingOpening = opening
        sessions.takeOpening()
        XCTAssertNil(sessions.pendingOpening)
        XCTAssertEqual(sessions.current.messages.first?.text, opening.text)

        // A taken greeting is not applied twice: the next appearance keeps
        // the conversation it already opened.
        let shown = sessions.current.id
        sessions.takeOpening()
        XCTAssertEqual(sessions.current.id, shown)
    }

    @MainActor
    func testTheGreetingOpensTheLedgerItWasWrittenFor() async throws {
        let first = UUID(), second = UUID()
        let storage = LedgerAgentSessions.Storage(save: { _, _ in }, load: { [Data]() },
                                                  remove: { _ in }, removeAll: {})
        let opening = LedgerAgentOpening(draft: LedgerOnboardingDraft())

        let sessions = LedgerAgentSessions()
        sessions.bind(ledger: first, storage: storage)
        sessions.pendingOpening = opening
        sessions.pendingOpeningLedger = first
        // 确认创建 binds the ledger the greeting was written for, which keeps
        // it, so the assistant opens on the greeting.
        sessions.bind(ledger: first, storage: storage)
        sessions.takeOpening()
        XCTAssertEqual(sessions.current.messages.first?.text, opening.text)

        // Another ledger drops it instead of showing it over its own history.
        sessions.pendingOpening = opening
        sessions.pendingOpeningLedger = first
        sessions.bind(ledger: second, storage: storage)
        XCTAssertNil(sessions.pendingOpening)
        XCTAssertNil(sessions.pendingOpeningLedger)
        XCTAssertTrue(sessions.current.messages.isEmpty)
    }

    @MainActor
    func testTurnsCarryTheDraftWithoutALedgerAndKeepTheTranscript() async throws {
        let recorder = Recorder([
            #"{"ok":true,"reply":"你平时用哪些账户？","toolCalls":[],"transcript":"[1]","ask":{"question":"你平时用哪些账户？","options":["银行卡","支付宝"],"multiple":true},"onboarding":{"draft":{"title":"我的账本","currency":"CNY","startDate":"","accounts":[],"incomeCategories":[],"expenseCategories":[]},"ready":false}}"#,
            #"{"ok":true,"reply":"方案好了。","toolCalls":[],"transcript":"[2]","onboarding":"# + Self.readyState + "}",
        ])
        let conversation = conversation(recorder)
        conversation.start()
        try await waitUntilIdle(conversation)
        // The opening question is sent for the user and not shown.
        XCTAssertEqual(conversation.messages.map(\.role), [.assistant])
        XCTAssertEqual(conversation.pendingAsk?.options, ["银行卡", "支付宝"])

        conversation.send(conversation.pendingAsk!.answer(["支付宝", "银行卡"]))
        try await waitUntilIdle(conversation)
        XCTAssertEqual(conversation.messages.map(\.text), ["你平时用哪些账户？", "银行卡、支付宝", "方案好了。"])
        XCTAssertNil(conversation.pendingAsk)
        XCTAssertTrue(conversation.state.canCreate)
        XCTAssertEqual(conversation.state.draft.title, "日常账本")

        let requests = await Self.requests(recorder)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0]["message"] as? String, LedgerOnboardingConversation.opening)
        XCTAssertNil(requests[0]["transcript"])
        XCTAssertEqual(requests[1]["transcript"] as? String, "[1]")
        XCTAssertEqual(requests[0]["conversationId"] as? String, requests[1]["conversationId"] as? String)
        for request in requests {
            XCTAssertEqual(request["workspaceRoot"] as? String, "")
            XCTAssertNil(request["scratchRoot"])
            XCTAssertNil(request["memoryPath"])
            XCTAssertNotNil(request["onboarding"] as? [String: Any])
            XCTAssertEqual(request["today"] as? String, LedgerOnboardingConversation.localDay())
        }
    }

    @MainActor
    func testAFailedTurnKeepsTheDraftAndRetriesTheSameQuestion() async throws {
        let recorder = Recorder([
            #"{"ok":true,"reply":"好","toolCalls":[],"transcript":"[1]","onboarding":"# + Self.readyState + "}",
            #"{"ok":false,"toolCalls":[],"error":"HTTP 401 unauthorized"}"#,
            #"{"ok":true,"reply":"记下了","toolCalls":[],"transcript":"[2]","onboarding":{"draft":{"title":"日常账本","currency":"CNY","startDate":"","accounts":[],"incomeCategories":[],"expenseCategories":[]},"ready":false}}"#,
        ])
        let conversation = conversation(recorder)
        conversation.start()
        try await waitUntilIdle(conversation)
        conversation.send("再加一张卡")
        try await waitUntilIdle(conversation)
        XCTAssertEqual(conversation.error, .invalidKey("HTTP 401 unauthorized"))
        XCTAssertTrue(conversation.state.canCreate, "a failed turn must not lose the draft")

        conversation.retry()
        try await waitUntilIdle(conversation)
        XCTAssertNil(conversation.error)
        XCTAssertFalse(conversation.state.ready)
        XCTAssertEqual(conversation.messages.filter { $0.role == .user }.map(\.text), ["再加一张卡"])
        let requests = await Self.requests(recorder)
        XCTAssertEqual(requests.map { $0["message"] as? String }, [LedgerOnboardingConversation.opening, "再加一张卡", "再加一张卡"])
        XCTAssertEqual(requests[2]["transcript"] as? String, "[1]")
    }

    @MainActor
    func testANewMessageAfterAFailureCarriesTheUnansweredQuestion() async throws {
        let recorder = Recorder([
            #"{"ok":true,"reply":"好","toolCalls":[],"transcript":"[1]","onboarding":"# + Self.readyState + "}",
            #"{"ok":false,"toolCalls":[],"error":"network timeout"}"#,
            #"{"ok":true,"reply":"都记下了","toolCalls":[],"transcript":"[2]","onboarding":"# + Self.readyState + "}",
        ])
        let conversation = conversation(recorder)
        conversation.start()
        try await waitUntilIdle(conversation)
        conversation.send("再加一张卡")
        try await waitUntilIdle(conversation)
        XCTAssertNotNil(conversation.error)
        conversation.send("余额 500")
        try await waitUntilIdle(conversation)
        XCTAssertNil(conversation.error)
        XCTAssertEqual(conversation.messages.filter { $0.role == .user }.map(\.text), ["再加一张卡", "余额 500"])
        let requests = await Self.requests(recorder)
        XCTAssertEqual(requests.last?["message"] as? String, "再加一张卡\n余额 500")
    }

    func testLocalDayUsesTheDeviceCalendarDay() {
        let day = LedgerOnboardingConversation.localDay(Date(timeIntervalSince1970: 0))
        XCTAssertNotNil(day.range(of: "^19(69-12-31|70-01-01)$", options: .regularExpression))
    }

    @MainActor
    func testWithoutAModelTheConversationAsksForSetup() async throws {
        let conversation = LedgerOnboardingConversation(runner: LedgerAgentRunner(run: { _ in Data() }, cancel: { _ in }),
                                                        credentials: { throw LedgerAgentError.notConfigured })
        conversation.start()
        try await waitUntilIdle(conversation)
        XCTAssertEqual(conversation.error, .notConfigured)
    }

    func testOpeningBalancesUseTheStartDateAndExactDecimals() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OnboardingAI-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        final class NoEngine: LocalLedgerEngine {
            func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data { Data("{}".utf8) }
        }
        let catalog = LocalLedgerCatalog(rootDirectory: root, engine: NoEngine(), validator: { _, _ in })
        let descriptor = try await catalog.createCustom(name: "AI 开账", currency: "CNY", accounts: [
            OnboardingAccountSelection(name: "储蓄卡", account: "Assets:Bank:CMB", initialBalance: "1234567890123.45"),
            OnboardingAccountSelection(name: "支付宝", account: "Assets:Wallet:Alipay", initialBalance: "0.5"),
        ], categories: [], openingDate: "2026-11-01")
        let content = try await catalog.repository(for: descriptor).readFile(path: "main.bean").text
        XCTAssertTrue(content.contains("Assets:Bank:CMB  1234567890123.45 CNY"))
        XCTAssertTrue(content.contains("Assets:Wallet:Alipay  0.50 CNY"))
        XCTAssertTrue(content.contains("2026-11-01 * \"期初余额\""))
        XCTAssertEqual(LocalLedgerCatalog.openingAmount(Decimal(string: "88")!), "88.00")
        XCTAssertEqual(LocalLedgerCatalog.openingAmount(Decimal(string: "12345.6")!), "12345.60")

        do {
            _ = try await catalog.createCustom(name: "坏日期", openingDate: "11/01")
            XCTFail("an invalid opening date was accepted")
        } catch {}
        do {
            _ = try await catalog.createCustom(name: "太早", openingDate: "1969-12-31")
            XCTFail("an opening date before 1970 was accepted")
        } catch {}
        do {
            _ = try await catalog.createCustom(name: "坏币种", currency: "RMB.")
            XCTFail("a currency ending in punctuation was accepted")
        } catch {}
    }

    /// A live onboarding produced an HKD ledger with a CNY card; spending
    /// from that card must not hit the categories' currency constraint.
    func testCategoriesTakeEveryCurrencyTheLedgerHolds() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OnboardingAI-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        final class NoEngine: LocalLedgerEngine {
            func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data { Data("{}".utf8) }
        }
        let catalog = LocalLedgerCatalog(rootDirectory: root, engine: NoEngine(), validator: { _, _ in })
        let mixed = try await catalog.createCustom(name: "港币账本", currency: "HKD", accounts: [
            OnboardingAccountSelection(name: "汇丰", account: "Assets:Bank:HSBC", currency: "HKD"),
            OnboardingAccountSelection(name: "招行人民币卡", account: "Assets:Bank:CMB", currency: "CNY"),
        ], categories: [
            OnboardingCategorySelection(name: "工资", account: "Income:Salary", currency: "HKD"),
            OnboardingCategorySelection(name: "餐饮", account: "Expenses:Food", currency: "HKD"),
        ])
        let mixedText = try await catalog.repository(for: mixed).readFile(path: "main.bean").text
        XCTAssertTrue(mixedText.contains("open Expenses:Food HKD,CNY\n"))
        XCTAssertTrue(mixedText.contains("open Income:Salary HKD,CNY\n"))
        XCTAssertTrue(mixedText.contains("open Assets:Bank:CMB CNY\n"))

        let single = try await catalog.createCustom(name: "人民币账本", categories: [
            OnboardingCategorySelection(name: "餐饮", account: "Expenses:Food", currency: "CNY"),
        ])
        let singleText = try await catalog.repository(for: single).readFile(path: "main.bean").text
        XCTAssertTrue(singleText.contains("open Expenses:Food CNY\n"))
    }
}
