import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import LedgerMobile

@MainActor
final class LedgerExternalRouteTests: XCTestCase {
    func testPlainSystemDestinationsAndSearchDefaults() throws {
        for (host, destination) in [
            ("overview", LedgerDestination.overview), ("transactions", .transactions),
            ("accounts", .accounts), ("imports", .imports), ("agent", .agent)
        ] {
            XCTAssertEqual(try parse("ledger://" + host), .page(destination))
            XCTAssertEqual(try parse("ledger://" + host + "/"), .page(destination))
        }
        XCTAssertEqual(try parse("ledger://search"), .search(""))
        XCTAssertEqual(try parse("ledger://search?q="), .search(""))
        XCTAssertEqual(try parse("ledger://budget"), .budget)
        XCTAssertNil(try parse("ledger://budget?month=2026-12"))
        XCTAssertEqual(try parse("ledger://cash-flow"), .cashFlow)
        XCTAssertEqual(try parse("LEDGER://SEARCH?q=Coffee"), .search("Coffee"))
    }

    func testEncodedChineseAccountAndSearchPreserveReservedCharacters() throws {
        let account = "Assets:银行:日常 & 储蓄?#/卡"
        let query = "午餐 + 咖啡 & #旅行? 2026/09"
        var url = URLComponents()
        url.scheme = "ledger"
        url.host = "accounts"
        url.queryItems = [URLQueryItem(name: "account", value: account), URLQueryItem(name: "currency", value: "CNY")]
        XCTAssertEqual(LedgerExternalRoute.parse(try XCTUnwrap(url.url)), .account(account, "CNY"))
        url.queryItems = [URLQueryItem(name: "account", value: account)]
        XCTAssertEqual(LedgerExternalRoute.parse(try XCTUnwrap(url.url)), .account(account, ""))
        url.host = "search"
        url.queryItems = [URLQueryItem(name: "q", value: query)]
        XCTAssertEqual(LedgerExternalRoute.parse(try XCTUnwrap(url.url)), .search(query))
    }

    func testRejectsAmbiguousParametersAndUnexpectedAuthority() throws {
        for raw in [
            "https://search?q=coffee", "other://accounts", "ledger://unknown", "ledger://",
            "ledger://user@accounts", "ledger://user:password@search", "ledger://accounts:443",
            "ledger://search/extra?q=coffee", "ledger://search?q=coffee#fragment",
            "ledger://search?q=first&q=second", "ledger://search?q=&q=second",
            "ledger://search?q", "ledger://search?other=coffee", "ledger://overview?q=coffee",
            "ledger://imports?provider=wechat", "ledger://accounts?currency=CNY",
            "ledger://accounts?account=", "ledger://accounts?account=A&account=B",
            "ledger://accounts?account=A&currency=CNY&currency=USD",
            "ledger://accounts?account=A&unexpected=1", "ledger://accounts?account=A%0AB",
            "ledger://accounts?account=A&currency=CNY%0A",
            "ledger://transactions?date=2026-09-08&date=2026-09-09",
            "ledger://transactions?date=2026-09-08&other=1", "ledger://gmail-import?state=state"
        ] {
            XCTAssertNil(try parse(raw), raw)
        }
        XCTAssertNil(try parse("ledger://search?q=" + String(repeating: "a", count: 501)))
        XCTAssertNil(try parse("ledger://accounts?account=" + String(repeating: "a", count: 513)))
        XCTAssertNil(try parse("ledger://accounts?account=A&currency=" + String(repeating: "C", count: 33)))
    }

    func testAgentQuestionRoute() throws {
        var url = URLComponents()
        url.scheme = "ledger"
        url.host = "agent"
        url.queryItems = [URLQueryItem(name: "q", value: "这个月花了多少 & 主要花在哪？")]
        XCTAssertEqual(LedgerExternalRoute.parse(try XCTUnwrap(url.url)), .agent("这个月花了多少 & 主要花在哪？"))
        XCTAssertEqual(LedgerExternalRoute.agent("x").destination, .agent)
        XCTAssertTrue(LedgerExternalRoute.agent("x").opensAgent)
        XCTAssertTrue(LedgerExternalRoute.page(.agent).opensAgent)
        XCTAssertFalse(LedgerExternalRoute.page(.search).opensAgent)
        XCTAssertFalse(LedgerExternalRoute.search("x").opensAgent)
        for raw in ["ledger://agent?q=", "ledger://agent?q=%20", "ledger://agent?other=1", "ledger://agent?q=a&q=b", "ledger://agent?q=a&x=1"] {
            XCTAssertNil(try parse(raw), raw)
        }
    }

    func testQuickActionRoutes() throws {
        XCTAssertEqual(try parse("ledger://record"), .record)
        XCTAssertEqual(try parse("ledger://record/"), .record)
        // 一句话记账 was removed; its old link opens the assistant.
        XCTAssertEqual(try parse("ledger://record?mode=sentence"), .page(.agent))
        XCTAssertEqual(try parse("ledger://page?name=incomeExpense"), .page(.incomeExpense))
        XCTAssertEqual(try parse("ledger://page?name=query"), .page(.query))
        XCTAssertEqual(LedgerExternalRoute.record.destination, .transactions)
        for raw in ["ledger://record?mode=other", "ledger://record?mode=sentence&x=1", "ledger://record?other=1",
                    "ledger://capture", "ledger://page", "ledger://page?name=unknown", "ledger://page?name=query&x=1",
                    "ledger://record?mode=sentence&mode=sentence"] {
            XCTAssertNil(try parse(raw), raw)
        }
        // Every link the widget and quick actions use must parse.
        for link in LedgerQuickLink.allCases {
            let route = try XCTUnwrap(LedgerExternalRoute.parse(link.url), link.url.absoluteString)
            switch link {
            case .agent: XCTAssertEqual(route, .page(.agent))
            case .record: XCTAssertEqual(route, .record)
            case .search: XCTAssertEqual(route, .search(""))
            default: XCTAssertEqual(route, .page(try XCTUnwrap(LedgerDestination(rawValue: link.rawValue))))
            }
        }
        for link in LedgerQuickLink.allCases {
            XCTAssertEqual(LedgerQuickLink(shortcutType: link.shortcutType), link)
        }
        XCTAssertNil(LedgerQuickLink(shortcutType: "com.example.quick.agent"))
    }

    func testLinksToTheRemovedReportsOpenIncomeAndExpense() throws {
        for raw in ["ledger://report", "ledger://report?period=week&start=2026-11-16",
                    "ledger://report?period=custom&start=2026-11-01&end=2026-11-09"] {
            XCTAssertEqual(try parse(raw), .page(.incomeExpense))
        }
    }

    func testQuickEntryWaitsForReadyLedger() async throws {
        let suite = "ledger-external-quick-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("https://ledger.example.com", forKey: "ledger.mobile.server-origin")
        defaults.set(["https://ledger.example.com"], forKey: "ledger.mobile.locally-locked-origins")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ExternalRouteRejectingURLProtocol.self]
        let session = LedgerSession(api: LedgerAPIClient(session: URLSession(configuration: configuration)), defaults: defaults)
        for raw in ["ledger://record"] {
            session.openWidgetURL(try XCTUnwrap(URL(string: raw)))
            XCTAssertNotNil(session.pendingExternalRoute)
            await session.applyPendingExternalRoute()
            XCTAssertNil(session.quickEntry)
        }
    }

    func testValidatesCalendarDayWithoutNormalizingInvalidDates() throws {
        XCTAssertEqual(try parse("ledger://transactions?date=2028-02-29"), .transactions("2028-02-29"))
        XCTAssertEqual(try parse("ledger://transactions?date=2026-12-31"), .transactions("2026-12-31"))
        for day in ["2026-02-29", "2026-04-31", "2026-13-01", "2026-00-10", "2026-09-00", "2026-9-08", "26-09-08", "2026-09-08T00:00:00Z"] {
            XCTAssertNil(try parse("ledger://transactions?date=" + day), day)
        }
    }

    func testCheckingAndLockedSessionsDeferExternalActionsWithoutRequests() async throws {
        for locked in [false, true] {
            let suite = "ledger-external-route-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set("https://ledger.example.com", forKey: "ledger.mobile.server-origin")
            if locked { defaults.set(["https://ledger.example.com"], forKey: "ledger.mobile.locally-locked-origins") }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ExternalRouteRejectingURLProtocol.self]
            let session = LedgerSession(api: LedgerAPIClient(session: URLSession(configuration: configuration)), defaults: defaults)
            XCTAssertEqual(session.phase, locked ? .locked(authenticated: true) : .checking)
            let initialRange = session.selectedRange
            for raw in ["ledger://accounts?account=Assets:Bank&currency=CNY", "ledger://search?q=coffee", "ledger://transactions?date=2028-02-29"] {
                let url = try XCTUnwrap(URL(string: raw))
                session.openWidgetURL(url)
                if let day = LedgerWidgetLink.expenseDay(from: url) {
                    XCTAssertEqual(session.pendingWidgetExpenseDay, day)
                    XCTAssertNil(session.pendingExternalRoute)
                    XCTAssertFalse(session.canPresentWidgetDay)
                    await session.applyPendingExternalRoute()
                    XCTAssertNil(session.ledger)
                    XCTAssertEqual(session.selectedRange, initialRange)
                    continue
                }
                let request = try XCTUnwrap(session.pendingExternalRoute)
                XCTAssertEqual(request.route, LedgerExternalRoute.parse(url))
                await session.applyPendingExternalRoute()
                XCTAssertEqual(session.pendingExternalRoute, request)
                XCTAssertNil(session.externalAccount)
                XCTAssertTrue(session.globalSearchQuery.isEmpty)
                XCTAssertNil(session.ledger)
                XCTAssertEqual(session.selectedRange, initialRange)
            }
        }
    }

    func testGmailCallbackKeepsCorrelationAndDoesNotBecomeAnExternalRoute() throws {
        let suite = "ledger-external-gmail-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("https://ledger.example.com", forKey: "ledger.mobile.server-origin")
        defaults.set(try JSONEncoder().encode(["https://ledger.example.com": ["ios.expected-state"]]), forKey: "ledger.mobile.gmail-oauth-states")
        let session = LedgerSession(defaults: defaults)
        session.openWidgetURL(try XCTUnwrap(URL(string: "ledger://gmail-import?gmail=connected&state=forged")))
        XCTAssertNil(session.gmailOAuthResult)
        XCTAssertNil(session.pendingExternalRoute)
        session.openWidgetURL(try XCTUnwrap(URL(string: "ledger://gmail-import?gmail=connected&state=ios.expected-state")))
        XCTAssertEqual(session.gmailOAuthResult?.status, .connected)
        XCTAssertEqual(session.primaryDestinationID, LedgerDestination.imports.rawValue)
        XCTAssertNil(session.pendingExternalRoute)
        let result = try XCTUnwrap(session.gmailOAuthResult)
        session.consumeGmailOAuthResult(id: result.id)
        session.openWidgetURL(try XCTUnwrap(URL(string: "ledger://gmail-import?gmail=connected&state=ios.expected-state")))
        XCTAssertNil(session.gmailOAuthResult)
    }

    func testAccountLinkWithoutCurrencyResolvesTheCurrencyTheAccountHolds() {
        let ledger = accountLinkLedger()
        // The assistant's links carry no currency; `open Expenses:Food` has none either.
        XCTAssertEqual(ledger.resolveExternalAccount("Expenses:Food", currency: ""),
                       .resolved(.init(account: "Expenses:Food", currency: "CNY")))
        // The open currency wins when there is one.
        XCTAssertEqual(ledger.resolveExternalAccount("Assets:Bank", currency: ""),
                       .resolved(.init(account: "Assets:Bank", currency: "HKD")))
        // Several held currencies: the valuation currency, else the account list's first row.
        XCTAssertEqual(ledger.resolveExternalAccount("Assets:Broker", currency: ""),
                       .resolved(.init(account: "Assets:Broker", currency: "CNY")))
        XCTAssertEqual(ledger.resolveExternalAccount("Assets:Wallet", currency: ""),
                       .resolved(.init(account: "Assets:Wallet", currency: "EUR")))
        // Nothing in the balances: the loaded postings.
        XCTAssertEqual(ledger.resolveExternalAccount("Expenses:Travel", currency: ""),
                       .resolved(.init(account: "Expenses:Travel", currency: "JPY")))
        XCTAssertEqual(ledger.resolveExternalAccount("Expenses:Unused", currency: ""), .missingCurrency("Expenses:Unused"))
    }

    func testAccountLinkKeepsAnExplicitCurrencyAndNamesAMissingAccount() {
        let ledger = accountLinkLedger()
        XCTAssertEqual(ledger.resolveExternalAccount("Assets:Broker", currency: "USD"),
                       .resolved(.init(account: "Assets:Broker", currency: "USD")))
        XCTAssertEqual(ledger.resolveExternalAccount("Expenses:Food", currency: "CNY"),
                       .resolved(.init(account: "Expenses:Food", currency: "CNY")))
        // A changed case or stray spaces still name the one account.
        XCTAssertEqual(ledger.resolveExternalAccount(" expenses:food ", currency: ""),
                       .resolved(.init(account: "Expenses:Food", currency: "CNY")))
        // A parent of a real account is not that account.
        XCTAssertEqual(ledger.resolveExternalAccount("Expenses", currency: ""), .missingAccount("Expenses"))
        XCTAssertEqual(ledger.resolveExternalAccount("Expenses:Madeup", currency: ""), .missingAccount("Expenses:Madeup"))
    }

    private func accountLinkLedger() -> LedgerBootstrap {
        func account(_ name: String, _ currency: String = "") -> LedgerAccount {
            LedgerAccount(account: name, openDate: "2026-01-01", closeDate: nil, currency: currency,
                          alias: nil, label: name, group: "", active: true)
        }
        func balance(_ name: String, _ currency: String, _ amount: Int) -> AccountBalance {
            AccountBalance(account: name, currency: currency, amount: amount, valuationCurrency: "CNY",
                           valuation: amount, valuationMissing: false)
        }
        let travel = LedgerTransaction(date: "2026-01-02", payee: "Synthetic", narration: "Trip",
            postings: [.init(account: "Expenses:Travel", amount: 1_000, currency: "JPY"),
                       .init(account: "Assets:Wallet", amount: -1_000, currency: "JPY")],
            source: .init(file: "main.bean", line: 5, hash: "synthetic"))
        return LedgerBootstrap(
            start: "2026-01-01", end: "2026-02-01",
            summary: LedgerSummary(currency: "CNY", income: 0, expense: 0, net: 0),
            accountBalances: [
                balance("Assets:Bank", "HKD", 100), balance("Assets:Broker", "CNY", 300), balance("Assets:Broker", "USD", 200),
                balance("Assets:Wallet", "EUR", 10), balance("Assets:Wallet", "GBP", 20), balance("Expenses:Food", "CNY", 500),
            ],
            transactions: [travel],
            accounts: [account("Assets:Bank", "HKD"), account("Assets:Broker"), account("Assets:Wallet"),
                       account("Expenses:Food"), account("Expenses:Travel"), account("Expenses:Unused")],
            valuationCurrency: "CNY",
            sensitiveUnlocked: true)
    }

    private func parse(_ raw: String) throws -> LedgerExternalRoute? {
        LedgerExternalRoute.parse(try XCTUnwrap(URL(string: raw)))
    }
}

private final class ExternalRouteRejectingURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTFail("A deferred external route must not issue network requests")
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }
    override func stopLoading() {}
}
