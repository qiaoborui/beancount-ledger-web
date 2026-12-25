import CoreText
import SwiftUI
import UIKit
import WidgetKit
import XCTest

@MainActor
final class LedgerWidgetVisualTests: XCTestCase {
    /// The extension registers Plex through UIAppFonts; a test bundle has no
    /// such key, so the render tests register the same files themselves.
    nonisolated private static let fontsRegistered: Void = {
        let urls = ["IBMPlexSans-Regular", "IBMPlexSans-Text", "IBMPlexSans-Medium", "IBMPlexSans-SemiBold"]
            .compactMap { Bundle(for: LedgerWidgetVisualTests.self).url(forResource: $0, withExtension: "ttf") }
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
    }()

    override func setUp() {
        super.setUp()
        Self.fontsRegistered
    }

    override func tearDown() {
        WidgetMockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    func testRefreshClientUsesScopedEndpointAndKeepsImportsOnPartialResponse() async throws {
        WidgetMockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://ledger.example.com/api/widget/snapshot")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let data = try WidgetMockURLProtocol.bodyData(from: request)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
            XCTAssertEqual(body["deviceId"], "widget-device")
            XCTAssertEqual(body["token"], "widget-token")
            XCTAssertEqual(body["today"], "2026-09-06")
            XCTAssertEqual(body["valuationCurrency"], "CNY")
            return (
                HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data(Self.widgetSnapshotJSON.utf8)
            )
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WidgetMockURLProtocol.self]
        let client = LedgerWidgetRefreshClient(session: URLSession(configuration: configuration))
        let previous = LedgerWidgetSnapshot(
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            expense: .init(
                periodTitle: "旧数据",
                start: "2026-08-01",
                end: "2026-09-01",
                currency: "CNY",
                amount: 1,
                transactionCount: 1,
                yearOverYearPercentage: nil,
                categories: [],
                dailySeries: []
            ),
            accounts: [],
            imports: [.init(provider: "alipay", label: "支付宝", coverageStart: "2026-08-01", coverageEnd: "2026-08-31")],
            importsUpdatedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 60 * 60)!

        let snapshot = try await client.fetch(
            credential: LedgerWidgetCredential(
                serverOrigin: "https://ledger.example.com",
                deviceID: "widget-device",
                token: "widget-token",
                valuationCurrency: "CNY",
                enabled: true
            ),
            previous: previous,
            now: ISO8601DateFormatter().date(from: "2026-09-06T04:00:00Z")!,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.expense.periodTitle, "2026年9月")
        XCTAssertEqual(snapshot.expense.amount, 12_345)
        XCTAssertEqual(snapshot.accounts.first?.account, "Assets:Cash")
        XCTAssertEqual(snapshot.imports, previous.imports)
        XCTAssertEqual(snapshot.importsUpdatedAt, previous.importsUpdatedAt)
    }

    func testTimelineLoaderDoesNotRestoreSnapshotAfterCredentialDeletion() async throws {
        let suiteName = "ledger-widget-credential-race-\(UUID().uuidString)"
        let snapshotStore = LedgerWidgetSnapshotStore(suiteName: suiteName)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let credentialStore = WidgetTestCredentialStore()
        try credentialStore.save(
            LedgerWidgetCredential(
                serverOrigin: "https://ledger.example.com",
                deviceID: "widget-device",
                token: "widget-token",
                valuationCurrency: "CNY",
                enabled: true
            )
        )
        let client = WidgetDelayedRefreshClient(snapshot: .placeholder)
        let loader = LedgerWidgetTimelineLoader(
            credentialStore: credentialStore,
            snapshotStore: snapshotStore,
            client: client
        )

        let load = Task { await loader.load(now: Date(timeIntervalSince1970: 2_000_000_000)) }
        await client.waitUntilStarted()
        try credentialStore.suspend()
        snapshotStore.clear()
        await client.complete()
        let result = await load.value

        XCTAssertNil(result.snapshot)
        XCTAssertNil(snapshotStore.load())
        XCTAssertEqual(result.refreshInterval, LedgerWidgetTimelineLoader.failureRefreshInterval)
    }

    func testTimelineLoaderRefreshesFutureDatedCache() async throws {
        let suiteName = "ledger-widget-future-cache-\(UUID().uuidString)"
        let snapshotStore = LedgerWidgetSnapshotStore(suiteName: suiteName)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let futureSnapshot = LedgerWidgetSnapshot(
            updatedAt: now.addingTimeInterval(60 * 60),
            expense: LedgerWidgetSnapshot.placeholder.expense,
            accounts: LedgerWidgetSnapshot.placeholder.accounts,
            imports: LedgerWidgetSnapshot.placeholder.imports,
            importsUpdatedAt: LedgerWidgetSnapshot.placeholder.importsUpdatedAt
        )
        // Model a device whose clock was an hour ahead when the cache was written.
        try snapshotStore.saveIfNewer(futureSnapshot, attemptedAt: now.addingTimeInterval(60 * 60))
        let credentialStore = WidgetTestCredentialStore()
        try credentialStore.save(
            LedgerWidgetCredential(
                serverOrigin: "https://ledger.example.com",
                deviceID: "widget-device",
                token: "widget-token",
                valuationCurrency: "CNY",
                enabled: true
            )
        )
        let refreshed = LedgerWidgetSnapshot(
            updatedAt: now,
            expense: LedgerWidgetSnapshot.placeholder.expense,
            accounts: LedgerWidgetSnapshot.placeholder.accounts,
            imports: LedgerWidgetSnapshot.placeholder.imports,
            importsUpdatedAt: LedgerWidgetSnapshot.placeholder.importsUpdatedAt
        )
        let client = WidgetRecordingRefreshClient(snapshot: refreshed)
        let loader = LedgerWidgetTimelineLoader(
            credentialStore: credentialStore,
            snapshotStore: snapshotStore,
            client: client
        )

        let result = await loader.load(now: now)
        let callCount = await client.callCount()

        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(result.snapshot?.updatedAt, now)
        XCTAssertEqual(snapshotStore.load()?.updatedAt, now)
    }

    func testFutureCacheRecoveryKeepsConcurrentWidgetWrite() async throws {
        let suiteName = "ledger-widget-future-race-\(UUID().uuidString)"
        let store = LedgerWidgetSnapshotStore(suiteName: suiteName)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let future = snapshot(updatedAt: now.addingTimeInterval(3_600))
        try store.saveIfNewer(future, attemptedAt: future.updatedAt)
        let credentials = WidgetTestCredentialStore()
        try credentials.save(LedgerWidgetCredential(
            serverOrigin: "https://ledger.example.com", deviceID: "widget-device", token: "widget-token",
            valuationCurrency: "CNY", enabled: true
        ))
        let client = WidgetDelayedRefreshClient(snapshot: snapshot(updatedAt: now))
        let loader = LedgerWidgetTimelineLoader(credentialStore: credentials, snapshotStore: store, client: client)
        let load = Task { await loader.load(now: now) }
        await client.waitUntilStarted()
        let concurrent = snapshot(updatedAt: now.addingTimeInterval(7_200))
        try store.saveIfNewer(concurrent, attemptedAt: concurrent.updatedAt)
        await client.complete()
        let result = await load.value
        XCTAssertEqual(result.snapshot, concurrent)
        XCTAssertEqual(store.load(), concurrent)
    }

    func testClockSkewRecoveryRequiresOriginalStateAndNormalReplacementTimestamp() throws {
        let suiteName = "ledger-widget-future-store-\(UUID().uuidString)"
        let store = LedgerWidgetSnapshotStore(suiteName: suiteName)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let future = snapshot(updatedAt: now.addingTimeInterval(3_600))
        try store.save(future)
        let observed = store.loadState()
        XCTAssertFalse(try store.saveIfNewer(snapshot(updatedAt: now), attemptedAt: now))
        XCTAssertFalse(try store.saveIfNewer(
            snapshot(updatedAt: now.addingTimeInterval(61)), attemptedAt: now, recoveringFutureState: observed
        ))
        XCTAssertTrue(try store.saveIfNewer(snapshot(updatedAt: now), attemptedAt: now, recoveringFutureState: observed))
        // A slow recovery attempt cannot replace a newer normal cache.
        let newer = snapshot(updatedAt: now.addingTimeInterval(10))
        XCTAssertTrue(try store.saveIfNewer(newer, attemptedAt: now.addingTimeInterval(10)))
        XCTAssertFalse(try store.saveIfNewer(snapshot(updatedAt: now), attemptedAt: now, recoveringFutureState: observed))
        XCTAssertEqual(store.load(), newer)
    }

    func testClockSkewRecoveryAllowsServerTimestampAfterRequestStart() throws {
        let suiteName = "ledger-widget-response-time-\(UUID().uuidString)"
        let store = LedgerWidgetSnapshotStore(suiteName: suiteName)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let future = snapshot(updatedAt: now.addingTimeInterval(3_600))
        try store.saveIfNewer(future, attemptedAt: future.updatedAt)
        let response = snapshot(updatedAt: now.addingTimeInterval(2))
        XCTAssertTrue(try store.saveIfNewer(response, attemptedAt: now, recoveringFutureState: store.loadState()))
        XCTAssertEqual(store.load(), response)
    }

    func testSmallTimestampDifferenceKeepsMonotonicCacheProtection() throws {
        let suiteName = "ledger-widget-small-clock-difference-\(UUID().uuidString)"
        let store = LedgerWidgetSnapshotStore(suiteName: suiteName)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let cached = snapshot(updatedAt: now.addingTimeInterval(30))
        try store.saveIfNewer(cached, attemptedAt: now.addingTimeInterval(30))
        XCTAssertFalse(try store.saveIfNewer(
            snapshot(updatedAt: now.addingTimeInterval(2)), attemptedAt: now, recoveringFutureState: store.loadState()
        ))
        XCTAssertEqual(store.load(), cached)
    }

    func testFutureAttemptRecoveryDetectsConcurrentRewriteOfIdenticalSnapshot() throws {
        let suiteName = "ledger-widget-future-attempt-\(UUID().uuidString)"
        let store = LedgerWidgetSnapshotStore(suiteName: suiteName)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let cached = snapshot(updatedAt: now.addingTimeInterval(-30))
        try store.saveIfNewer(cached, attemptedAt: now.addingTimeInterval(3_600))
        let observed = store.loadState()
        XCTAssertTrue(observed.isFuture(relativeTo: now))
        // The payload can be identical while a later writer owns a new attempt.
        try store.saveIfNewer(cached, attemptedAt: now.addingTimeInterval(7_200))
        XCTAssertFalse(try store.saveIfNewer(snapshot(updatedAt: now), attemptedAt: now, recoveringFutureState: observed))
        XCTAssertEqual(store.loadState().attemptedAt, now.addingTimeInterval(7_200))
        XCTAssertTrue(try store.saveIfNewer(snapshot(updatedAt: now), attemptedAt: now, recoveringFutureState: store.loadState()))
        XCTAssertEqual(store.loadState().attemptedAt, now)
    }

    private func snapshot(updatedAt: Date) -> LedgerWidgetSnapshot {
        LedgerWidgetSnapshot(
            updatedAt: updatedAt, expense: LedgerWidgetSnapshot.placeholder.expense,
            accounts: LedgerWidgetSnapshot.placeholder.accounts, imports: LedgerWidgetSnapshot.placeholder.imports,
            importsUpdatedAt: LedgerWidgetSnapshot.placeholder.importsUpdatedAt
        )
    }

    func testRenderSupportedWidgetFamilies() throws {
        let snapshot = LedgerWidgetSnapshot.placeholder
        let expenseEntry = ExpenseOverviewEntry(date: snapshot.updatedAt, snapshot: snapshot)
        let accountEntry = AccountBalanceEntry(
            date: snapshot.updatedAt,
            snapshot: snapshot,
            selectedAccountID: snapshot.accounts.first?.id
        )
        let calendarEntry = ExpenseCalendarEntry(date: snapshot.updatedAt, snapshot: snapshot)
        let importEntry = ImportStatusEntry(date: snapshot.updatedAt, snapshot: snapshot)

        try render(
            ExpenseOverviewWidgetView(entry: expenseEntry, familyOverride: .systemSmall),
            size: CGSize(width: 158, height: 158),
            name: "expense-small"
        )
        try render(
            ExpenseOverviewWidgetView(entry: expenseEntry, familyOverride: .systemMedium),
            size: CGSize(width: 338, height: 158),
            name: "expense-medium"
        )
        try render(
            AccountBalanceWidgetView(entry: accountEntry, familyOverride: .systemSmall),
            size: CGSize(width: 158, height: 158),
            name: "account-small"
        )
        try render(
            AccountBalanceWidgetView(entry: accountEntry, familyOverride: .systemMedium),
            size: CGSize(width: 338, height: 158),
            name: "account-medium"
        )
        try render(
            ExpenseCalendarWidgetView(entry: calendarEntry, familyOverride: .systemMedium),
            size: CGSize(width: 338, height: 158),
            name: "expense-calendar-medium"
        )
        try render(
            ExpenseCalendarWidgetView(entry: calendarEntry, familyOverride: .systemLarge),
            size: CGSize(width: 338, height: 354),
            name: "expense-calendar-large"
        )
        try render(
            ImportStatusWidgetView(entry: importEntry, familyOverride: .systemMedium),
            size: CGSize(width: 338, height: 158),
            name: "import-status-medium"
        )
        try render(
            ImportStatusWidgetView(entry: importEntry, familyOverride: .systemLarge),
            size: CGSize(width: 338, height: 354),
            name: "import-status-large"
        )
    }

    func testExpenseCalendarHandlesLeapMonthAndAggregatesDailyValues() {
        let expense = LedgerWidgetExpenseSnapshot(
            periodTitle: "2028年2月",
            start: "2028-02-01",
            end: "2028-03-01",
            currency: "CNY",
            amount: 6_000,
            transactionCount: 3,
            yearOverYearPercentage: nil,
            categories: [],
            dailySeries: [
                LedgerWidgetDailyExpense(date: "2028-02-29", amount: 1_000),
                LedgerWidgetDailyExpense(date: "2028-02-29", amount: 2_000),
                LedgerWidgetDailyExpense(date: "2028-02-28", amount: 3_000),
                LedgerWidgetDailyExpense(date: "2028-03-01", amount: 9_999),
            ]
        )

        let layout = ExpenseCalendarLayout(expense: expense)

        XCTAssertEqual(layout.cells.count, 42)
        XCTAssertEqual(layout.cells.compactMap { $0 }.count, 29)
        XCTAssertNil(layout.cells.first ?? nil)
        XCTAssertEqual(layout.cells[1], 1)
        XCTAssertEqual(layout.amounts[29], 3_000)
        XCTAssertEqual(layout.peakDay, 28)
        XCTAssertEqual(layout.spendingDayCount, 2)
        XCTAssertEqual(layout.url(for: 29)?.absoluteString, "ledger://transactions?date=2028-02-29")
        XCTAssertNil(layout.url(for: 30))
        XCTAssertEqual(layout.dateString(for: 29), "2028-02-29")
        XCTAssertNil(layout.dateString(for: 30))
        XCTAssertNil(layout.dateString(for: 0))
    }

    func testCalendarDeepLinksValidateCivilDates() {
        for day in ["2026-12-31", "2028-02-29", "2026-09-07"] {
            let url = LedgerWidgetLink.expenseDay(day)!
            XCTAssertEqual(LedgerWidgetLink.expenseDay(from: url), day)
        }
        for value in [
            "ledger://transactions?date=2026-02-29",
            "ledger://transactions?date=2026-08-32",
            "ledger://transactions?date=2026-09-07&date=2026-09-08",
            "https://transactions?date=2026-09-07",
            "ledger://transactions/detail?date=2026-09-07",
        ] {
            XCTAssertNil(LedgerWidgetLink.expenseDay(from: URL(string: value)!))
        }
    }

    func testRenderExpenseWidgetExpansion() throws {
        let snapshot = LedgerWidgetSnapshot.placeholder
        let historyEntry = ExpenseCalendarEntry(date: snapshot.updatedAt, snapshot: snapshot)
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            try render(ExpenseTrendWidgetView(entry: historyEntry).environment(\.colorScheme, scheme),
                size: CGSize(width: 338, height: 158), name: "trend-\(suffix)", colorScheme: scheme)
            try render(ExpenseHeatmapWidgetView(entry: historyEntry).environment(\.colorScheme, scheme),
                size: CGSize(width: 338, height: 158), name: "heatmap-\(suffix)", colorScheme: scheme)
            for period in LedgerWidgetPeriod.allCases {
                let entry = ExpenseOverviewEntry(date: snapshot.updatedAt, snapshot: snapshot, period: period)
                try render(ExpenseOverviewWidgetView(entry: entry, familyOverride: .systemSmall).environment(\.colorScheme, scheme),
                    size: CGSize(width: 158, height: 158), name: "overview-\(period.rawValue)-\(suffix)", colorScheme: scheme)
                try render(ExpenseOverviewWidgetView(entry: entry, familyOverride: .systemMedium),
                    size: CGSize(width: 338, height: 158), name: "overview-medium-\(period.rawValue)-\(suffix)", colorScheme: scheme)
            }
        }
        let entry = ExpenseOverviewEntry(date: snapshot.updatedAt, snapshot: snapshot)
        for (family, size, name) in [
            (WidgetFamily.accessoryCircular, CGSize(width: 64, height: 64), "lock-circular"),
            (.accessoryRectangular, CGSize(width: 160, height: 72), "lock-rectangular"),
            (.accessoryInline, CGSize(width: 220, height: 26), "lock-inline"),
        ] {
            try render(ExpenseLockScreenWidgetView(entry: entry, familyOverride: family), size: size, name: name, padding: 0)
        }
    }

    func testRenderBudgetWidget() throws {
        let snapshot = LedgerWidgetSnapshot.placeholder
        var none = snapshot, unread = snapshot
        none.budget = LedgerWidgetBudgetSnapshot(month: String(LedgerWidgetDates.localDay(snapshot.updatedAt).prefix(7)), currency: "CNY",
                                                 total: 0, used: 0, reserved: 0, categories: [])
        unread.budget = nil
        for (name, snapshot) in [("budget", snapshot), ("budget-none", none), ("budget-unread", unread)] {
            let entry = ImportStatusEntry(date: snapshot.updatedAt, snapshot: snapshot)
            for scheme in [ColorScheme.light, .dark] {
                let suffix = scheme == .light ? "light" : "dark"
                try render(BudgetWidgetView(entry: entry, familyOverride: .systemSmall).environment(\.colorScheme, scheme),
                    size: CGSize(width: 158, height: 158), name: "\(name)-\(suffix)", colorScheme: scheme)
                try render(BudgetWidgetView(entry: entry, familyOverride: .systemMedium).environment(\.colorScheme, scheme),
                    size: CGSize(width: 338, height: 158), name: "\(name)-medium-\(suffix)", colorScheme: scheme)
            }
        }
    }

    func testAccountWidgetDeepLinkRoundTripsReservedCharactersAndHidesRedactedAccount() throws {
        let account = LedgerWidgetAccountSnapshot(
            account: "Assets:银行:日常 & 储蓄?#",
            label: "储蓄", group: "银行", currency: "CNY", balance: 100,
            valuationCurrency: "CNY", valuation: nil
        )
        let url = try XCTUnwrap(LedgerWidgetNavigation.account(account))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "ledger")
        XCTAssertEqual(components.host, "accounts")
        XCTAssertEqual(components.queryItems?.first { $0.name == "account" }?.value, account.account)
        XCTAssertEqual(components.queryItems?.first { $0.name == "currency" }?.value, "CNY")
        XCTAssertEqual(LedgerWidgetNavigation.account(account, isRedacted: true)?.absoluteString, "ledger://accounts")
    }

    func testCalendarWidgetDeepLinkKeepsDayAndHidesRedactedDate() {
        XCTAssertEqual(
            LedgerWidgetNavigation.transactions(date: "2028-02-29")?.absoluteString,
            "ledger://transactions?date=2028-02-29"
        )
        XCTAssertEqual(
            LedgerWidgetNavigation.transactions(date: "2028-02-29", isRedacted: true)?.absoluteString,
            "ledger://transactions"
        )
    }

    func testRenderTerminalLongAndEmptyStates() throws {
        let base = LedgerWidgetSnapshot.placeholder
        let expense = base.expense
        func snapshot(amount: Int, count: Int, label: String) -> LedgerWidgetSnapshot {
            LedgerWidgetSnapshot(updatedAt: base.updatedAt,
                expense: .init(periodTitle: expense.periodTitle, start: expense.start, end: expense.end,
                    currency: expense.currency, amount: amount, transactionCount: count,
                    yearOverYearPercentage: nil, categories: [], dailySeries: []),
                accounts: [.init(account: "Assets:Cash", label: label, group: "cash", currency: "CNY",
                    balance: amount, valuationCurrency: "CNY", valuation: nil)])
        }
        for (name, value) in [
            ("long", snapshot(amount: 8_264_200_001, count: 1234, label: "招商银行深圳分行家庭共同支出备用金账户")),
            ("empty", snapshot(amount: 0, count: 0, label: "日常账户"))
        ] {
            try render(ExpenseOverviewWidgetView(entry: .init(date: base.updatedAt, snapshot: value), familyOverride: .systemSmall),
                size: CGSize(width: 158, height: 158), name: "terminal-overview-\(name)")
            try render(AccountBalanceWidgetView(entry: .init(date: base.updatedAt, snapshot: value, selectedAccountID: value.accounts[0].id), familyOverride: .systemSmall),
                size: CGSize(width: 158, height: 158), name: "terminal-account-\(name)")
        }
    }

    func testTerminalHeatUsesStableAmountThresholds() {
        XCTAssertEqual([-1, 0, 1, 5_000, 5_001, 10_000, 10_001, 20_000, 20_001].map(LedgerWidgetHeat.level),
                       [0, 0, 1, 1, 2, 2, 3, 3, 4])
    }

    func testRenderTerminalFamiliesAndPrivacy() throws {
        let snapshot = LedgerWidgetSnapshot.placeholder
        let now = snapshot.updatedAt
        let history = ExpenseCalendarEntry(date: now, snapshot: snapshot)
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            for (family, size, name) in [
                (WidgetFamily.systemSmall, CGSize(width: 158, height: 158), "small"),
                (.systemMedium, CGSize(width: 338, height: 158), "medium")
            ] {
                try render(AccountBalanceWidgetView(entry: .init(date: now, snapshot: snapshot, selectedAccountID: snapshot.accounts.first?.id), familyOverride: family), size: size, name: "terminal-account-\(name)-\(suffix)", colorScheme: scheme)
            }
            for (family, size, name) in [
                (WidgetFamily.systemMedium, CGSize(width: 338, height: 158), "medium"),
                (.systemLarge, CGSize(width: 338, height: 354), "large")
            ] {
                try render(ExpenseCalendarWidgetView(entry: history, familyOverride: family), size: size, name: "terminal-calendar-\(name)-\(suffix)", colorScheme: scheme)
                try render(ImportStatusWidgetView(entry: .init(date: now, snapshot: snapshot), familyOverride: family), size: size, name: "terminal-import-\(name)-\(suffix)", colorScheme: scheme)
            }
            try render(ExpenseHeatmapWidgetView(entry: history).redacted(reason: .privacy), size: CGSize(width: 338, height: 158), name: "terminal-private-heatmap-\(suffix)", colorScheme: scheme)
            try render(ExpenseCalendarWidgetView(entry: history, familyOverride: .systemLarge).redacted(reason: .privacy), size: CGSize(width: 338, height: 354), name: "terminal-private-calendar-\(suffix)", colorScheme: scheme)
        }
    }

    /// Every family in full colour (light and dark), on a tinted Home Screen
    /// (accented; vibrant for the Lock Screen), and locked in both. Tinted
    /// renders must draw only primary/secondary, never the expense hue.
    func testRenderEveryWidgetAcrossRenderingModesAndRedaction() throws {
        let snapshot = LedgerWidgetSnapshot.placeholder
        let now = snapshot.updatedAt
        let small = CGSize(width: 158, height: 158), medium = CGSize(width: 338, height: 158), large = CGSize(width: 338, height: 354)
        let history = ExpenseCalendarEntry(date: now, snapshot: snapshot)
        let account = AccountBalanceEntry(date: now, snapshot: snapshot, selectedAccountID: snapshot.accounts.first?.id)
        let liability = AccountBalanceEntry(date: now, snapshot: snapshot, selectedAccountID: snapshot.accounts.last?.id)
        let overview = ExpenseOverviewEntry(date: now, snapshot: snapshot)
        let quick = QuickActionsEntry(date: now)
        let home: [(String, CGSize, AnyView)] = [
            ("overview-small", small, AnyView(ExpenseOverviewWidgetView(entry: overview, familyOverride: .systemSmall))),
            ("overview-medium", medium, AnyView(ExpenseOverviewWidgetView(entry: overview, familyOverride: .systemMedium))),
            ("account-small", small, AnyView(AccountBalanceWidgetView(entry: account, familyOverride: .systemSmall))),
            ("account-medium", medium, AnyView(AccountBalanceWidgetView(entry: account, familyOverride: .systemMedium))),
            ("account-liability-small", small, AnyView(AccountBalanceWidgetView(entry: liability, familyOverride: .systemSmall))),
            ("calendar-medium", medium, AnyView(ExpenseCalendarWidgetView(entry: history, familyOverride: .systemMedium))),
            ("calendar-large", large, AnyView(ExpenseCalendarWidgetView(entry: history, familyOverride: .systemLarge))),
            ("trend-medium", medium, AnyView(ExpenseTrendWidgetView(entry: history))),
            ("heatmap-medium", medium, AnyView(ExpenseHeatmapWidgetView(entry: history))),
            ("import-medium", medium, AnyView(ImportStatusWidgetView(entry: .init(date: now, snapshot: snapshot), familyOverride: .systemMedium))),
            ("import-large", large, AnyView(ImportStatusWidgetView(entry: .init(date: now, snapshot: snapshot), familyOverride: .systemLarge))),
            ("quickrecord-small", small, AnyView(QuickRecordWidgetView(entry: history, familyOverride: .systemSmall))),
            ("quickrecord-medium", medium, AnyView(QuickRecordWidgetView(entry: history, familyOverride: .systemMedium))),
        ]
        // 快捷入口 disables content margins and pads itself.
        let quickActions: [(String, CGSize, AnyView)] = [
            ("quickactions-small", small, AnyView(QuickActionsWidgetView(entry: quick, familyOverride: .systemSmall))),
            ("quickactions-medium", medium, AnyView(QuickActionsWidgetView(entry: quick, familyOverride: .systemMedium))),
        ]
        let lock: [(String, CGSize, AnyView)] = [
            ("lock-circular", CGSize(width: 64, height: 64), AnyView(ExpenseLockScreenWidgetView(entry: overview, familyOverride: .accessoryCircular))),
            ("lock-rectangular", CGSize(width: 160, height: 72), AnyView(ExpenseLockScreenWidgetView(entry: overview, familyOverride: .accessoryRectangular))),
            ("lock-inline", CGSize(width: 220, height: 26), AnyView(ExpenseLockScreenWidgetView(entry: overview, familyOverride: .accessoryInline))),
            ("quickactions-circular", CGSize(width: 64, height: 64), AnyView(QuickActionsWidgetView(entry: quick, familyOverride: .accessoryCircular))),
        ]
        let variants: [(String, ColorScheme, WidgetRenderingMode, Bool)] = [
            ("full-light", .light, .fullColor, false), ("full-dark", .dark, .fullColor, false),
            ("tinted", .dark, .accented, false),
            ("full-light-redacted", .light, .fullColor, true), ("tinted-redacted", .dark, .accented, true),
        ]
        for (suffix, scheme, mode, redacted) in variants {
            func check(_ image: UIImage, _ name: String) {
                if mode != .fullColor { XCTAssertEqual(Self.expensePixelCount(image), 0, "\(name)-\(suffix)") }
            }
            for (name, size, view) in home {
                check(try render(view, size: size, name: "\(name)-\(suffix)", colorScheme: scheme, mode: mode, redacted: redacted), name)
            }
            for (name, size, view) in quickActions {
                check(try render(view, size: size, name: "\(name)-\(suffix)", padding: 0, colorScheme: scheme, mode: mode, redacted: redacted), name)
            }
            // Accessory families always render vibrant.
            let accessoryMode: WidgetRenderingMode = mode == .fullColor ? .fullColor : .vibrant
            for (name, size, view) in lock where mode != .fullColor || !redacted {
                check(try render(view, size: size, name: "\(name)-\(suffix)", padding: 0, colorScheme: .dark, mode: accessoryMode, redacted: redacted), name)
            }
        }
    }

    /// `privacySensitive` masks text but leaves shapes, so heat cells, the
    /// trend line and share bars would still show relative spending when locked.
    func testRedactedWidgetsDrawNoHeatLineOrShareBars() throws {
        let snapshot = LedgerWidgetSnapshot.placeholder
        let history = ExpenseCalendarEntry(date: snapshot.updatedAt, snapshot: snapshot)
        let overview = ExpenseOverviewEntry(date: snapshot.updatedAt, snapshot: snapshot)
        let medium = CGSize(width: 338, height: 158)
        let views: [(String, AnyView)] = [
            ("heatmap", AnyView(ExpenseHeatmapWidgetView(entry: history))),
            ("trend", AnyView(ExpenseTrendWidgetView(entry: history))),
            ("overview", AnyView(ExpenseOverviewWidgetView(entry: overview, familyOverride: .systemMedium))),
        ]
        for (name, view) in views {
            let open = try render(view, size: medium, name: "privacy-\(name)-open")
            let locked = try render(view, size: medium, name: "privacy-\(name)-locked", redacted: true)
            XCTAssertGreaterThan(Self.expensePixelCount(open), 0, name)
            XCTAssertEqual(Self.expensePixelCount(locked), 0, name)
        }
    }

    /// After a month rolls over the snapshot still holds last month until
    /// the app refreshes; the calendar must not draw it as this month.
    func testCalendarHidesStalePeriod() throws {
        let snapshot = LedgerWidgetSnapshot.placeholder
        let expense = snapshot.expense
        let inside = try XCTUnwrap(LedgerWidgetDates.date(expense.start))
        let after = try XCTUnwrap(LedgerWidgetDates.date(expense.end)).addingTimeInterval(36 * 60 * 60)
        XCTAssertEqual(ExpenseCalendarWidgetView.expense(in: snapshot, now: inside.addingTimeInterval(12 * 60 * 60)), expense)
        XCTAssertNil(ExpenseCalendarWidgetView.expense(in: snapshot, now: after))
        XCTAssertNil(QuickRecordWidgetView.today(in: snapshot, now: after))
        try render(ExpenseCalendarWidgetView(entry: .init(date: after, snapshot: snapshot), familyOverride: .systemMedium),
                   size: CGSize(width: 338, height: 158), name: "calendar-stale-medium")
        try render(QuickRecordWidgetView(entry: .init(date: after, snapshot: snapshot), familyOverride: .systemSmall),
                   size: CGSize(width: 158, height: 158), name: "quickrecord-stale-small")
    }

    func testQuickRecordTodayReadsTheDailySeries() throws {
        let base = LedgerWidgetSnapshot.placeholder
        let expense = LedgerWidgetExpenseSnapshot(periodTitle: "2026年8月", start: "2026-08-01", end: "2026-09-01",
            currency: "CNY", amount: 9_000, transactionCount: 2, yearOverYearPercentage: nil, categories: [],
            dailySeries: [.init(date: "2026-08-03", amount: 4_000), .init(date: "2026-08-03", amount: 500)])
        let snapshot = LedgerWidgetSnapshot(updatedAt: base.updatedAt, expense: expense, accounts: [])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func noon(_ day: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 8, day: day, hour: 12))! }
        XCTAssertEqual(QuickRecordWidgetView.today(in: snapshot, now: noon(3))?.today, 4_500)
        // Inside the period but absent from the series: nothing spent.
        XCTAssertEqual(QuickRecordWidgetView.today(in: snapshot, now: noon(4))?.today, 0)
        XCTAssertNil(QuickRecordWidgetView.today(in: nil, now: noon(3)))
    }

    func testCalendarTimelineAddsMidnightEntryOnlyWhenRefreshCrossesIt() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let late = calendar.date(from: DateComponents(year: 2026, month: 8, day: 3, hour: 23, minute: 30))!
        let entries = ExpenseCalendarProvider.entries(snapshot: nil, now: late, refreshInterval: 3_600, calendar: calendar)
        XCTAssertEqual(entries.map(\.date), [late, calendar.date(from: DateComponents(year: 2026, month: 8, day: 4))!])
        let morning = calendar.date(from: DateComponents(year: 2026, month: 8, day: 3, hour: 9))!
        XCTAssertEqual(ExpenseCalendarProvider.entries(snapshot: nil, now: morning, refreshInterval: 3_600, calendar: calendar).count, 1)
    }

    /// Renders off-screen and, only when WIDGET_SHOTS_DIR is set (pass
    /// TEST_RUNNER_WIDGET_SHOTS_DIR to xcodebuild), writes a PNG there; CI
    /// writes nothing. Tinted modes draw on a dark wallpaper stand-in, since
    /// the system, not the widget, supplies that background.
    @discardableResult
    private func render<V: View>(
        _ view: V,
        size: CGSize,
        name: String,
        padding: CGFloat = 16,
        colorScheme: ColorScheme = .light,
        mode: WidgetRenderingMode = .fullColor,
        redacted: Bool = false
    ) throws -> UIImage {
        let content = view
            .redacted(reason: redacted ? .privacy : [])
            .padding(padding)
            .frame(width: size.width, height: size.height)
            .background(mode == .fullColor ? LedgerWidgetColors.sunken : Color(red: 0.16, green: 0.2, blue: 0.27))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .environment(\.widgetRenderingMode, mode)
            .environment(\.colorScheme, colorScheme)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertEqual(image.size, size)

        if let path = ProcessInfo.processInfo.environment["WIDGET_SHOTS_DIR"], !path.isEmpty {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try XCTUnwrap(image.pngData()).write(to: directory.appendingPathComponent("\(name).png"), options: .atomic)
        }
        return image
    }

    /// Pixels in the light `expense` hue (96401F and its tints over sunken),
    /// above the bottom 28pt: the heatmap's 少…多 legend there is a fixed scale.
    private static func expensePixelCount(_ image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        let width = cgImage.width, height = cgImage.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rows = max(0, height - Int(28 * image.scale))
        return stride(from: 0, to: rows * width * 4, by: 4).filter { Int(data[$0]) - Int(data[$0 + 2]) > 40 }.count
    }

    private static let widgetSnapshotJSON = #"""
    {
      "schemaVersion": 2,
      "updatedAt": "2026-09-06T03:00:00Z",
      "expense": {
        "periodTitle": "2026年9月",
        "start": "2026-09-01",
        "end": "2026-10-01",
        "currency": "CNY",
        "amount": 12345,
        "transactionCount": 3,
        "yearOverYearPercentage": 0.25,
        "categories": [{"account":"Expenses:Food","label":"餐饮","amount":12345}],
        "dailySeries": [{"date":"2026-09-06","amount":12345}]
      },
      "accounts": [{
        "account": "Assets:Cash",
        "label": "现金",
        "group": "cash",
        "currency": "CNY",
        "balance": 100000,
        "valuationCurrency": "CNY",
        "valuation": 100000
      }],
      "imports": null,
      "importsUpdatedAt": null
    }
    """#
}

private final class WidgetTestCredentialStore: LedgerWidgetCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var credential: LedgerWidgetCredential?
    private var suspended = false
    let isAvailable = true

    func load() throws -> LedgerWidgetCredential? {
        lock.lock()
        defer { lock.unlock() }
        return suspended ? nil : credential
    }

    func save(_ credential: LedgerWidgetCredential) throws {
        lock.lock()
        defer { lock.unlock() }
        self.credential = credential
        suspended = false
    }

    func suspend() throws {
        lock.lock()
        defer { lock.unlock() }
        suspended = credential != nil
    }

    func pendingRevocation() throws -> LedgerWidgetCredential? {
        lock.lock()
        defer { lock.unlock() }
        return suspended ? credential : nil
    }

    func completeRevocation(deviceID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if credential?.deviceID == deviceID {
            credential = nil
        }
        suspended = false
    }
}

private actor WidgetDelayedRefreshClient: LedgerWidgetRefreshing {
    private let snapshot: LedgerWidgetSnapshot
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var completion: CheckedContinuation<Void, Never>?

    init(snapshot: LedgerWidgetSnapshot) {
        self.snapshot = snapshot
    }

    func fetch(
        credential: LedgerWidgetCredential,
        previous: LedgerWidgetSnapshot?,
        now: Date,
        calendar: Calendar
    ) async throws -> LedgerWidgetSnapshot {
        started = true
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { continuation in
            completion = continuation
        }
        return snapshot
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func complete() {
        completion?.resume()
        completion = nil
    }
}

private actor WidgetRecordingRefreshClient: LedgerWidgetRefreshing {
    private let snapshot: LedgerWidgetSnapshot
    private var fetchCount = 0

    init(snapshot: LedgerWidgetSnapshot) {
        self.snapshot = snapshot
    }

    func fetch(
        credential: LedgerWidgetCredential,
        previous: LedgerWidgetSnapshot?,
        now: Date,
        calendar: Calendar
    ) async throws -> LedgerWidgetSnapshot {
        fetchCount += 1
        return snapshot
    }

    func callCount() -> Int {
        fetchCount
    }
}

private final class WidgetMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    static func bodyData(from request: URLRequest) throws -> Data {
        if let data = request.httpBody { return data }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: LedgerWidgetRefreshError.invalidResponse)
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
