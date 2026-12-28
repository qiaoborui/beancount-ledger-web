import Foundation
import XCTest
@testable import LedgerMobile

/// Opt-in timings of every page of a large synthetic ledger, through the real
/// engine. It checks no speed, only that the numbers were taken on the ledger
/// it says.
///
///     python3 scripts/large_ledger_bench.py generate --tier 100k --output /tmp/ledger-100k
///     rm /tmp/ledger-100k/manifest.json
///     TEST_RUNNER_LEDGER_BENCH_SOURCE=/tmp/ledger-100k xcodebuild test-without-building … \
///         -only-testing:LedgerMobileTests/LargeLedgerBenchTests
///
/// `ms` is the elapsed time; `stall` is the longest the main thread went
/// without answering meanwhile, and `stalled` the sum of such gaps over 16 ms.
@MainActor
final class LargeLedgerBenchTests: XCTestCase {
    private struct Authenticator: LocalLedgerAuthenticating {
        let isAvailable = true
        func authenticate() async throws { }
    }

    private struct InertWidgetStore: LedgerWidgetCredentialStoring {
        let isAvailable = false
        func load() throws -> LedgerWidgetCredential? { nil }
        func save(_ credential: LedgerWidgetCredential) throws { }
        func suspend() throws { }
        func pendingRevocation() throws -> LedgerWidgetCredential? { nil }
        func completeRevocation(deviceID: String) throws { }
    }

    func testPagesOfALargeLedger() async throws {
        #if os(iOS)
        guard let path = ProcessInfo.processInfo.environment["LEDGER_BENCH_SOURCE"], !path.isEmpty else {
            throw XCTSkip("Set LEDGER_BENCH_SOURCE to a ledger from scripts/large_ledger_bench.py")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LargeLedgerBench-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = LocalLedgerCatalog(rootDirectory: root.appendingPathComponent("catalog"))
        let descriptor = try await measure("import") {
            try await catalog.importLedger(from: URL(fileURLWithPath: path), name: "Large ledger bench")
        }
        let repository = catalog.repository(for: descriptor)
        let current = try await repository.workspace.currentRevision()
        let revision = try XCTUnwrap(current).id
        let today = "2025-12-28", month = ("2025-12-01", "2026-01-01"), year = ("2025-01-01", "2026-01-01")
        let everything = ("0001-01-01", "9999-12-31")
        let scanLimits = LocalTransactionScan.Limits(maxVisibleCount: 0)

        let page = try await measure("bootstrap month, first") {
            try await repository.bootstrapPage(start: month.0, end: month.1, today: today, valuationCurrency: "CNY", expectedRevisionID: revision)
        }
        for (name, start, end) in [("previous month", "2025-11-01", "2025-12-01"), ("year", year.0, year.1)] {
            _ = try await measure("bootstrap \(name)") {
                try await repository.bootstrapPage(start: start, end: end, today: today, valuationCurrency: "CNY", expectedRevisionID: revision)
            }
        }
        for (name, range) in [("month", month), ("year", year), ("all", everything)] {
            _ = try await measure("overview categories \(name)") {
                try await repository.overviewCategories(start: range.0, end: range.1, expectedRevisionID: revision, valuationCurrency: "CNY")
            }
            let scan = try await measure("transaction summary \(name)") {
                try await repository.transactionSummary(start: range.0, end: range.1, filter: .init(), expectedRevisionID: revision)
            }
            print("LARGE_LEDGER_BENCH   rows=\(scan.matchedCount)")
        }
        _ = try await measure("transaction summary all, query") {
            try await repository.transactionSummary(start: everything.0, end: everything.1, filter: .init(query: "咖啡"),
                                                    expectedRevisionID: revision)
        }
        // The engine's totals must be what reading every row gives.
        let tags = try await repository.transactionSummary(start: everything.0, end: everything.1, filter: .init(), expectedRevisionID: revision).availableTags
        let filters: [LedgerTransactionFilter] = [.init(), .init(kind: .income), .init(account: page.bootstrap.accounts.first?.account),
                                                  .init(tags: Set(tags.prefix(1))), .init(query: "咖啡", kind: .expense), .init(query: "TX-0991 #")]
        for filter in filters {
            let counted = try await repository.transactionSummary(start: everything.0, end: everything.1, filter: filter, expectedRevisionID: revision)
            let read = try await repository.scanTransactions(start: everything.0, end: everything.1, filter: filter,
                                                             expectedRevisionID: revision, limits: scanLimits)
            XCTAssertEqual(counted.fullRangeCount, read.fullRangeCount)
            XCTAssertEqual(counted.matchedCount, read.matchedCount)
            XCTAssertEqual(counted.availableAccounts, read.availableAccounts)
            XCTAssertEqual(counted.availableTags, read.availableTags)
            XCTAssertEqual(counted.days, read.days)
            XCTAssertEqual(counted.kindCounts, read.kindCounts)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: counted.categories.map { ($0.key, $0) }),
                           Dictionary(uniqueKeysWithValues: read.categories.map { ($0.key, $0) }))
        }
        for query in ["咖啡", "tx-099", "zzzz"] {
            let result = try await measure("global search \(query)") {
                try await repository.globalSearchWindow(query: query, accounts: page.bootstrap.accounts, scope: .all,
                                                        filters: .init(), expectedRevisionID: revision)
            }
            print("LARGE_LEDGER_BENCH   matches=\(result.matchedCount)")
        }
        // The engine only leaves out rows that cannot match: reading them all
        // must find the same.
        for query in ["咖啡", "TX-0991", "food 12.", "#", "2025-12 CNY", "zzzz"] {
            var scan: LocalGlobalSearchScan?
            var cursor: String?, all: LocalGlobalSearchScan.Result?
            repeat {
                let rows = try await repository.searchCandidatePage(cursor: cursor, expectedRevisionID: revision)
                if scan == nil { scan = try LocalGlobalSearchScan(revision: rows.revision, query: query, accounts: page.bootstrap.accounts) }
                all = try scan?.consume(rows, requestedCursor: cursor)
                cursor = rows.nextCursor
            } while cursor != nil
            let filtered = try await repository.globalSearchWindow(query: query, accounts: page.bootstrap.accounts, scope: .all,
                                                                   filters: .init(), expectedRevisionID: revision)
            XCTAssertEqual(filtered.matchedCount, all?.matchedCount, query)
            XCTAssertEqual(filtered.transactions, all?.transactions, query)
            XCTAssertEqual(filtered.tags, all?.tags, query)
            XCTAssertEqual(filtered.availableTags, all?.availableTags, query)
        }
        _ = try await measure("cash flow") { try await repository.cashFlow(today: today, currency: "CNY", accounts: []) }
        _ = try await measure("budgets") { try await repository.budgetOverview(day: today, today: today, currency: "CNY") }
        _ = try await measure("portfolio") { try await repository.portfolio(valuationCurrency: "CNY", today: today) }
        _ = try await measure("home report year") { try await repository.homeReport(start: year.0, end: year.1, valuationCurrency: "CNY") }
        _ = try await measure("income statement year") { try await repository.incomeStatement(start: year.0, end: year.1, valuationCurrency: "CNY") }
        _ = try await measure("dashboard year") { try await repository.dashboard(start: year.0, end: year.1, valuationCurrency: "CNY") }
        _ = try await measure("pending month") {
            try await repository.pendingWindow(start: month.0, end: month.1, filter: .all, offset: 0, declaredAccounts: [], expectedRevisionID: revision)
        }
        let eventTags = try await measure("event tags all") {
            try await repository.eventTagSummaries(start: everything.0, end: everything.1, expectedRevisionID: revision)
        }
        let readTags = try await repository.scanEventTagSummaries(start: everything.0, end: everything.1, expectedRevisionID: revision)
        XCTAssertEqual(eventTags.sorted { $0.tag < $1.tag }, readTags.sorted { $0.tag < $1.tag })

        // The same through the session, as the pages do.
        let suite = "large-ledger-bench-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: Authenticator(),
            defaults: defaults, widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: suite, lockDirectory: root),
            widgetCredentialStore: InertWidgetStore(), ledgerNow: { Date(timeIntervalSince1970: 1_766_894_400) })
        await measure("session open") { await session.openLocalLedger(descriptor) }
        XCTAssertEqual(session.phase, .ready)
        await measure("session settles") { try? await Task.sleep(for: .seconds(4)) }
        await measure("session year") { await session.applyRange(.year(year: 2025)) }
        await measure("session settles") { try? await Task.sleep(for: .seconds(4)) }
        await measure("session month") { await session.applyRange(.month(year: 2025, month: 12)) }
        await measure("session settles") { try? await Task.sleep(for: .seconds(4)) }
        for round in 1...3 {
            let entry = LedgerTransactionEntry(date: today, payee: "Synthetic", narration: "Bench \(round)", postings: [
                .init(account: "Expenses:Food:Coffee", amount: "\(round)", currency: "CNY"),
                .init(account: "Assets:Alipay", amount: "-\(round)", currency: "CNY"),
            ])
            try await measure("session write \(round), until shown") { try await session.addLocalTransaction(entry) }
            XCTAssertTrue(session.ledger?.transactions.contains { $0.narration == "Bench \(round)" } == true)
            await measure("session settles after write") { try? await Task.sleep(for: .seconds(4)) }
        }
        let draft = LedgerTransactionEntry(date: today, payee: "Synthetic", narration: "Draft", postings: [
            .init(account: "Expenses:Food:Coffee", amount: "9", currency: "CNY"),
            .init(account: "Assets:Alipay", amount: "-9", currency: "CNY"),
        ])
        let preview = try await measure("write preview") { try await repository.prepareBookkeeping(.manual(draft)) }
        _ = try await measure("write commit") { try await repository.commitPrepared(preview) }
        session.chooseLedger()
        #else
        throw XCTSkip("Requires embedded iOS runtime")
        #endif
    }

    private func measure<Value>(_ name: String, _ body: () async throws -> Value) async rethrows -> Value {
        let monitor = MainThreadStalls()
        monitor.start()
        let started = ContinuousClock.now
        let value = try await body()
        let elapsed = started.duration(to: .now)
        let stalls = await monitor.stop()
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        print(String(format: "LARGE_LEDGER_BENCH %8.0f ms  stall %5.0f  stalled %5.0f  ", ms, stalls.worst, stalls.total) + name)
        return value
    }
}

/// Asks the main thread to answer, over and over, and notes how long it took.
private final class MainThreadStalls: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    private var worst = 0.0
    private var total = 0.0
    private let finished = DispatchSemaphore(value: 0)

    func start() {
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let asked = DispatchTime.now().uptimeNanoseconds
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let wait = Double(DispatchTime.now().uptimeNanoseconds - asked) / 1e6
                lock.withLock {
                    worst = max(worst, wait)
                    if wait > 16 { total += wait }
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
            finished.signal()
        }
    }

    func stop() async -> (worst: Double, total: Double) {
        lock.withLock { running = false }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { [finished] in finished.wait(); done.resume() }
        }
        return lock.withLock { (worst, total) }
    }
}
