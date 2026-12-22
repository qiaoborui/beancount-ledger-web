import Foundation
import XCTest
import Combine
import LocalAuthentication
@testable import LedgerMobile

enum SyntheticBootstrapPage {
    static func response(_ data: Data, request: LocalLedgerEngineRequest) throws -> Data {
        var bootstrap = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let start = try XCTUnwrap(request.query["start"])
        let end = try XCTUnwrap(request.query["end"])
        let limit = Int(request.query["limit"] ?? "100") ?? 100
        let rows = (bootstrap["transactions"] as? [[String: Any]] ?? []).filter {
            ($0["date"] as? String ?? "") >= start && ($0["date"] as? String ?? "") < end
        }
        bootstrap["start"] = start
        bootstrap["end"] = end
        bootstrap["transactions"] = []
        let page: [String: Any] = ["revision": "synthetic", "sensitiveUnlocked": bootstrap["sensitiveUnlocked"] ?? true,
            "transactions": rows.prefix(limit).map { row in
                var candidate = row
                candidate.removeValue(forKey: "entry")
                return candidate
            }, "nextCursor": rows.count > limit ? "remaining" as Any : NSNull()]
        return try JSONSerialization.data(withJSONObject: ["bootstrap": bootstrap, "transactionPage": page])
    }
}

@MainActor
final class LocalLedgerSessionTests: XCTestCase {
    @MainActor
    private final class ActivityProbe {
        var waitingForActiveScene = true
    }

    private actor Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        let entered: XCTestExpectation
        init(_ entered: XCTestExpectation) { self.entered = entered }
        func suspend() async {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                entered.fulfill()
            }
        }
        func release() { continuation?.resume(); continuation = nil }
    }

    @MainActor
    private final class Authenticator: LocalLedgerAuthenticating {
        var isAvailable = true
        var gate: Gate?
        var rejects = false
        private(set) var calls = 0
        init(gate: Gate? = nil) { self.gate = gate }
        func authenticate() async throws {
            calls += 1
            if let gate { await gate.suspend() }
            if rejects { throw LocalLedgerAuthenticationError.cancelled }
        }
    }

    private struct InertWidgetStore: LedgerWidgetCredentialStoring {
        let isAvailable = false
        func load() throws -> LedgerWidgetCredential? { nil }
        func save(_ credential: LedgerWidgetCredential) throws { }
        func suspend() throws { }
        func pendingRevocation() throws -> LedgerWidgetCredential? { nil }
        func completeRevocation(deviceID: String) throws { }
    }

    private struct PendingRemoteWidgetStore: LedgerWidgetCredentialStoring {
        let isAvailable = true
        let credential = LedgerWidgetCredential(serverOrigin: "https://old-ledger.example.com",
            deviceID: "old-widget", token: "test-only", valuationCurrency: "CNY", enabled: false)
        func load() throws -> LedgerWidgetCredential? { nil }
        func save(_ credential: LedgerWidgetCredential) throws { }
        func suspend() throws { }
        func pendingRevocation() throws -> LedgerWidgetCredential? { credential }
        func completeRevocation(deviceID: String) throws { }
    }

    private actor UnusedEngine: LocalLedgerEngine {
        private(set) var calls = 0
        func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data {
            if request.path == "/api/ledger/version" { return Data("{}".utf8) }
            calls += 1
            throw LocalLedgerError.operationFailed("A stale context must never load ledger data")
        }
    }

    private struct LockedBootstrapEngine: LocalLedgerEngine {
        func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data {
            if request.path == "/api/ledger/bootstrap" {
                return Data("""
                {"start":"2026-09-01","end":"2026-10-01","summary":{"currency":"CNY","income":0,"expense":0,"net":0},"accountBalances":[],"transactions":[],"accounts":[],"valuationCurrency":"CNY","sensitiveUnlocked":false}
                """.utf8)
            }
            return Data("{}".utf8)
        }
    }

    private actor ResumeEngine: LocalLedgerEngine {
        private(set) var bootstrapCalls = 0
        private(set) var overviewCalls = 0
        private var bootstrapGate: Gate?
        private var overviewGate: Gate?
        private var overviewFailure = false
        private var overviewEmpty = false
        func configureOverview(gate: Gate? = nil, failure: Bool = false, empty: Bool = false) {
            overviewGate = gate
            overviewFailure = failure
            overviewEmpty = empty
        }
        private var bootstrapExpectation: XCTestExpectation?
        func observeBootstrap(_ expectation: XCTestExpectation?, gate: Gate? = nil) {
            bootstrapExpectation = expectation
            bootstrapGate = gate
        }
        func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data {
            if request.path == "/api/ledger/version" { return Data("{}".utf8) }
            if request.path == "/api/ledger/transactions" {
                let bootstrap = try JSONDecoder().decode(LedgerBootstrap.self, from: Data(LedgerModelsTests.bootstrapJSON.utf8))
                return try JSONSerialization.data(withJSONObject: ["transactions":
                    JSONSerialization.jsonObject(with: JSONEncoder().encode(bootstrap.transactions)), "sensitiveUnlocked": true])
            }
            if request.path == "/api/ledger/overview/categories" {
                overviewCalls += 1
                let failure = overviewFailure, empty = overviewEmpty
                if let gate = overviewGate { overviewGate = nil; await gate.suspend() }
                if failure { throw LocalLedgerError.operationFailed("Synthetic aggregate capacity failure") }
                return try OverviewCategoriesFixture.data(start: request.query["start"]!, end: request.query["end"]!, empty: empty)
            }
            guard request.path == "/api/ledger/bootstrap/page" else {
                throw LocalLedgerError.operationFailed("Synthetic optional report unavailable")
            }
            bootstrapCalls += 1
            bootstrapExpectation?.fulfill()
            bootstrapExpectation = nil
            if let gate = bootstrapGate { bootstrapGate = nil; await gate.suspend() }
            let text = try String(contentsOf: URL(fileURLWithPath: request.workspaceRoot)
                .appendingPathComponent(request.entrypoint), encoding: .utf8)
            var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(LedgerModelsTests.bootstrapJSON.utf8)) as? [String: Any])
            if text.contains("; warm-update") {
                var summary = try XCTUnwrap(payload["summary"] as? [String: Any])
                summary["expense"] = 777
                payload["summary"] = summary
            }
            let page = try SyntheticBootstrapPage.response(JSONSerialization.data(withJSONObject: payload), request: request)
            guard text.contains("invented.interest") else { return page }
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: page) as? [String: Any])
            object["unsupportedPlugins"] = ["invented.interest"]
            return try JSONSerialization.data(withJSONObject: object)
        }
        func unsupportedPlugins(workspace: URL, entrypoint: String) async throws -> [String] {
            let text = try String(contentsOf: workspace.appendingPathComponent(entrypoint), encoding: .utf8)
            return text.contains("invented.interest") ? ["invented.interest"] : []
        }
    }

    private func fixture() throws -> (root: URL, defaults: UserDefaults, suite: String) {
        let suite = "local-session-tests-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        return (root, defaults, suite)
    }

    private final class StartupScanCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var scans = 0
        var value: Int { lock.withLock { scans } }
        func increment() { lock.withLock { scans += 1 } }
    }

    private final class StartupFileManager: FileManager, @unchecked Sendable {
        let counter: StartupScanCounter
        init(counter: StartupScanCounter) { self.counter = counter; super.init() }
        override func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?,
            options mask: FileManager.DirectoryEnumerationOptions = []) throws -> [URL] {
            if url.lastPathComponent == "workspace" { counter.increment() }
            return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
        }
    }

    /// The session shows what the version on screen says, and nothing stays
    /// behind when a version without the plugin arrives.
    func testReadOnlyStateFollowsTheVersionOnScreen() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        XCTAssertFalse(session.isReadOnlyLedger)
        XCTAssertNil(session.readOnlyNotice)
        let workspace = try XCTUnwrap(session.localRepository).workspace
        func publish(_ text: String) async throws {
            let current = try await workspace.currentRevision()
            try await workspace.commit(expectedRevisionID: current?.id,
                                       changes: [.write(Data(text.utf8), to: "main.bean")]) { _ in }
            await session.refresh()
        }

        try await publish("plugin \"invented.interest\"\n")
        XCTAssertEqual(session.unsupportedPlugins, ["invented.interest"])
        XCTAssertTrue(session.readOnlyNotice?.contains("invented.interest") == true)
        session.presentQuickEntry()
        XCTAssertNil(session.quickEntry)
        XCTAssertTrue(session.errorMessage?.contains("invented.interest") == true)

        try await publish("; plugin removed\n")
        XCTAssertEqual(session.unsupportedPlugins, [])
        XCTAssertNil(session.readOnlyNotice)
        session.presentQuickEntry()
        XCTAssertNotNil(session.quickEntry)
    }

    func testCombinedStartupCacheValidatesTwiceAndRejectsChangedScopeAndUnsafeTree() async throws {
        let fixture = try await openedResumeFixture()
        defer { fixture.session.chooseLedger() }
        let descriptors = try await fixture.catalog.list()
        let original = fixture.catalog.repository(for: try XCTUnwrap(descriptors.first))
        let counter = StartupScanCounter()
        let workspace = LocalLedgerWorkspace(rootDirectory: original.workspace.rootDirectory,
            fileManager: StartupFileManager(counter: counter))
        let cold = LocalLedgerRepository(descriptor: original.descriptor, workspace: workspace,
            engine: ResumeEngine(), validator: { _, _ in })
        let range = fixture.session.selectedRange
        let currency = try XCTUnwrap(fixture.session.ledger?.valuationCurrency)
        let today = LedgerDateRange.today(now: Date())
        let restored = try await cold.cachedStartupPresentation(start: range.start, end: range.queryEndExclusive,
            today: today, valuationCurrency: currency)
        XCTAssertNotNil(restored)
        XCTAssertEqual(restored?.categories?.positiveTotalMinorUnits, fixture.session.localOverviewCategories?.positiveTotalMinorUnits)
        XCTAssertEqual(restored?.categories?.categories.map(\.label), fixture.session.localOverviewCategories?.categories.map(\.label))
        XCTAssertEqual(counter.value, 2, "One shared snapshot traversal plus one publication recheck")
        let differentDay = try await cold.cachedStartupPresentation(start: range.start, end: range.queryEndExclusive,
            today: "2000-01-01", valuationCurrency: currency)
        XCTAssertNil(differentDay, "Do not reuse a prior day's financial projection")
        let outside = original.workspace.rootDirectory.appendingPathComponent("outside.bean")
        try Data("; outside".utf8).write(to: outside)
        try await workspace.withCurrentSnapshot { _, root in
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("unsafe.bean"), withDestinationURL: outside)
        }
        do {
            _ = try await cold.cachedStartupPresentation(start: range.start, end: range.queryEndExclusive,
                today: today, valuationCurrency: currency)
            XCTFail("Cached startup must still reject unsafe snapshot paths")
        } catch { }
    }

    func testColdRelaunchRestoresValidatedPresentationAfterAuthenticationWithoutRebuilding() async throws {
        let fixture = try fixture()
        let firstEngine = ResumeEngine()
        let catalogRoot = fixture.root.appendingPathComponent("managed")
        let catalog = LocalLedgerCatalog(rootDirectory: catalogRoot, engine: firstEngine, validator: { _, _ in })
        let descriptor = try await catalog.create(name: "Cold launch fixture")
        let first = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: Authenticator(),
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        await first.openLocalLedger(descriptor)
        let summary = try XCTUnwrap(first.ledger?.summary)
        await first.lock()

        // New session, repository, workspace and engine: no in-memory cache survives.
        let reopenedEngine = ResumeEngine()
        let reopenedCatalog = LocalLedgerCatalog(rootDirectory: catalogRoot, engine: reopenedEngine, validator: { _, _ in })
        let authenticating = expectation(description: "cold authentication pending")
        let gate = Gate(authenticating)
        let reopened = LedgerSession(localOnly: true, localCatalog: reopenedCatalog, localAuthenticator: Authenticator(gate: gate),
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        var phases: [LedgerSession.Phase] = []
        let observation = reopened.$phase.removeDuplicates().sink { phases.append($0) }
        defer { observation.cancel() }
        let starting = Task { await reopened.start() }
        await fulfillment(of: [authenticating], timeout: 3)
        XCTAssertEqual(reopened.phase, .checking, "Automatic authentication must keep one startup surface")
        XCTAssertNil(reopened.ledger)
        XCTAssertFalse(reopened.amountsVisible)
        await gate.release()
        await starting.value
        XCTAssertEqual(reopened.phase, .ready)
        XCTAssertEqual(reopened.ledger?.summary, summary)
        let calls = await reopenedEngine.bootstrapCalls
        XCTAssertEqual(calls, 0, "Cold launch must read its saved presentation instead of starting the ledger interpreter")
        XCTAssertEqual(phases, [.checking, .ready], "A successful cold launch must never mount the login screen")
        reopened.chooseLedger()
        first.chooseLedger()
    }

    func testColdLaunchReadsLedgerWhileAuthenticationIsPendingWithoutRevealingIt() async throws {
        let fixture = try fixture()
        let catalogRoot = fixture.root.appendingPathComponent("managed")
        let catalog = LocalLedgerCatalog(rootDirectory: catalogRoot, engine: ResumeEngine(), validator: { _, _ in })
        let descriptor = try await catalog.create(name: "Parallel cold launch")
        let first = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: Authenticator(),
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        await first.openLocalLedger(descriptor)
        let summary = try XCTUnwrap(first.ledger?.summary)
        XCTAssertFalse(first.retainsLockedPresentation, "An unlocked shell is not a locked retained presentation")
        await first.lock()
        XCTAssertTrue(first.retainsLockedPresentation, "A local lock keeps the shell mounted under the lock surface")
        // Drop the saved startup page so the cold launch must run the interpreter.
        let workspaceRoot = catalogRoot.appendingPathComponent(descriptor.id.uuidString)
        for name in [".bootstrap-page-presentation", ".bootstrap-page-presentation.json"] {
            try? FileManager.default.removeItem(at: workspaceRoot.appendingPathComponent(name))
        }

        let engine = ResumeEngine()
        let bootstrapping = expectation(description: "cold read started before authentication finished")
        await engine.observeBootstrap(bootstrapping)
        let reopenedCatalog = LocalLedgerCatalog(rootDirectory: catalogRoot, engine: engine, validator: { _, _ in })
        let authenticating = expectation(description: "cold authentication pending")
        let gate = Gate(authenticating)
        let reopened = LedgerSession(localOnly: true, localCatalog: reopenedCatalog, localAuthenticator: Authenticator(gate: gate),
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        var phases: [LedgerSession.Phase] = []
        let observation = reopened.$phase.removeDuplicates().sink { phases.append($0) }
        defer { observation.cancel() }
        let starting = Task { await reopened.start() }
        await fulfillment(of: [authenticating, bootstrapping], timeout: 3)
        XCTAssertEqual(reopened.phase, .checking, "The parallel read must not leave the startup surface")
        XCTAssertNil(reopened.ledger, "Nothing may be published before authentication succeeds")
        XCTAssertFalse(reopened.retainsLockedPresentation)
        XCTAssertFalse(reopened.amountsVisible)
        await gate.release()
        await starting.value
        XCTAssertEqual(reopened.phase, .ready)
        XCTAssertEqual(reopened.ledger?.summary, summary)
        let calls = await engine.bootstrapCalls
        XCTAssertEqual(calls, 1, "Unlock must adopt the read made during authentication instead of repeating it")
        XCTAssertEqual(phases, [.checking, .ready])
        reopened.chooseLedger()
        first.chooseLedger()
        XCTAssertFalse(first.retainsLockedPresentation, "Leaving the ledger releases the retained shell")
    }

    func testLocalPrivacySwitchPersistsAcrossColdLaunchAndRestoresProtection() async throws {
        let fixture = try fixture()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: ResumeEngine(), validator: { _, _ in })
        let descriptor = try await catalog.create(name: "Privacy switch")
        func session(_ auth: Authenticator) -> LedgerSession {
            LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: auth,
                defaults: fixture.defaults,
                widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
                widgetCredentialStore: InertWidgetStore())
        }
        let firstAuth = Authenticator()
        let first = session(firstAuth)
        await first.openLocalLedger(descriptor)
        XCTAssertTrue(first.localPrivacyProtectionEnabled)
        first.setLocalPrivacyCoverEnabled(false)
        await first.setLocalPrivacyProtectionEnabled(false)
        XCTAssertEqual(firstAuth.calls, 2, "Disabling protection requires a fresh authentication")
        XCTAssertFalse(first.localPrivacyProtectionEnabled)

        let coldAuth = Authenticator()
        let cold = session(coldAuth)
        defer { cold.chooseLedger(); first.chooseLedger() }
        await cold.start()
        XCTAssertEqual(cold.phase, .ready)
        XCTAssertEqual(coldAuth.calls, 0)
        XCTAssertTrue(cold.amountsVisible)
        cold.setLockInterval(.immediately)
        await cold.updateActivity(isActive: false, isBackground: true)
        XCTAssertEqual(cold.phase, .ready)
        XCTAssertFalse(cold.privacyShielded)
        XCTAssertFalse(cold.presentsPrivacyCover(sceneIsActive: false))
        XCTAssertTrue(cold.amountsVisible)
        await cold.updateActivity(isActive: true, isBackground: false)
        await cold.automaticallyUnlockIfNeeded()
        XCTAssertEqual(coldAuth.calls, 0)

        await cold.setLocalPrivacyProtectionEnabled(true)
        XCTAssertFalse(cold.localPrivacyCoverEnabled)
        cold.setLocalPrivacyCoverEnabled(true)
        XCTAssertTrue(cold.localPrivacyProtectionEnabled)
        XCTAssertEqual(coldAuth.calls, 1)
        await cold.updateActivity(isActive: false, isBackground: true)
        XCTAssertEqual(cold.phase, .locked(authenticated: true))
        XCTAssertTrue(cold.presentsPrivacyCover(sceneIsActive: false))
        await cold.updateActivity(isActive: true, isBackground: false)
        await cold.automaticallyUnlockIfNeeded()
        XCTAssertEqual(coldAuth.calls, 2)
        XCTAssertEqual(cold.phase, .ready)
    }

    func testPrivacyCoverAndAuthenticationAreIndependent() async throws {
        for authentication in [true, false] {
            for cover in [true, false] {
                let fixture = try await openedResumeFixture()
                let session = fixture.session
                session.setLocalPrivacyCoverEnabled(cover)
                await session.setLocalPrivacyProtectionEnabled(authentication)
                XCTAssertEqual(session.localPrivacyCoverEnabled, cover)
                XCTAssertEqual(session.localPrivacyProtectionEnabled, authentication)
                session.setLockInterval(.immediately)
                await session.updateActivity(isActive: false, isBackground: true)
                XCTAssertEqual(session.presentsPrivacyCover(sceneIsActive: false), cover)
                XCTAssertEqual(session.phase, authentication ? .locked(authenticated: true) : .ready)
                await session.updateActivity(isActive: true, isBackground: false)
                await session.automaticallyUnlockIfNeeded()
                XCTAssertEqual(session.phase, .ready)
                XCTAssertFalse(session.presentsPrivacyCover(sceneIsActive: true))
                session.chooseLedger()
            }
        }
    }

    func testDemoModeShowsOnlyTheDemoAndLeavesAfterAuthentication() async throws {
        let fixture = try fixture()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: ResumeEngine(), validator: { _, _ in })
        let own = try await catalog.create(name: "Own ledger")
        let authenticator = Authenticator()
        let session = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: authenticator,
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        await session.openLocalLedger(own)
        let demoLedger = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("examples/demo-ledger")
        let calls = authenticator.calls

        await session.enterDemoMode(from: demoLedger)
        XCTAssertNil(session.errorMessage)
        XCTAssertTrue(session.isDemoMode)
        let demo = try XCTUnwrap(session.demoLedgerID)
        XCTAssertEqual(session.location, .local(demo))
        XCTAssertEqual(session.localLedgers.map(\.id), [demo], "the user's ledgers are hidden")
        XCTAssertEqual(authenticator.calls, calls, "entering needs no authentication")
        XCTAssertFalse(session.localPrivacyProtectionEnabled)
        let workspace = await catalog.workspace(for: try XCTUnwrap(session.currentLocalLedgerDescriptor))
        let conversations = await workspace.agentConversations()
        let artifacts = await workspace.agentArtifacts()
        XCTAssertEqual(conversations.count, 6)
        XCTAssertEqual(artifacts.count, 2)

        // Still in the demo after a relaunch.
        let relaunched = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: authenticator,
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        XCTAssertEqual(relaunched.demoLedgerID, demo)
        await relaunched.refreshLocalLedgers()
        XCTAssertEqual(relaunched.localLedgers.map(\.id), [demo])

        authenticator.rejects = true
        await session.exitDemoMode()
        XCTAssertTrue(session.isDemoMode, "a failed authentication stays in the demo")
        XCTAssertEqual(session.location, .local(demo))

        authenticator.rejects = false
        await session.exitDemoMode()
        XCTAssertFalse(session.isDemoMode)
        XCTAssertEqual(session.location, .local(own.id))
        XCTAssertEqual(session.localLedgers.map(\.id), [own.id])
        let remaining = try await catalog.list()
        XCTAssertEqual(remaining.map(\.id), [own.id], "the demo ledger is deleted")
        session.chooseLedger()
    }

    func testPrivacyCoverIsLedgerScopedAndMigratesPreviousOptOut() async throws {
        let fixture = try fixture()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: ResumeEngine(), validator: { _, _ in })
        let first = try await catalog.create(name: "Previous opt out")
        let second = try await catalog.create(name: "Protected")
        fixture.defaults.set([first.id.uuidString], forKey: "ledger.mobile.local-authentication-disabled")
        func makeSession() -> LedgerSession {
            LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: Authenticator(),
                defaults: fixture.defaults,
                widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
                widgetCredentialStore: InertWidgetStore())
        }
        let session = makeSession()
        await session.openLocalLedger(first)
        XCTAssertFalse(session.localPrivacyCoverEnabled)
        session.setLocalPrivacyCoverEnabled(true)
        XCTAssertFalse(session.localPrivacyProtectionEnabled)
        await session.openLocalLedger(second)
        XCTAssertTrue(session.localPrivacyCoverEnabled)
        session.setLocalPrivacyCoverEnabled(false)
        XCTAssertTrue(session.localPrivacyProtectionEnabled)
        session.chooseLedger()
        let reopened = makeSession()
        await reopened.openLocalLedger(first)
        XCTAssertTrue(reopened.localPrivacyCoverEnabled)
        XCTAssertFalse(reopened.localPrivacyProtectionEnabled)
        await reopened.openLocalLedger(second)
        XCTAssertFalse(reopened.localPrivacyCoverEnabled)
        XCTAssertTrue(reopened.localPrivacyProtectionEnabled)
        reopened.chooseLedger()
    }

    func testLocalPrivacySwitchRejectsFailedAuthenticationAndIsLedgerScoped() async throws {
        let fixture = try await openedResumeFixture()
        defer { fixture.session.chooseLedger() }
        let session = fixture.session
        fixture.authenticator.rejects = true
        await session.setLocalPrivacyProtectionEnabled(false)
        XCTAssertTrue(session.localPrivacyProtectionEnabled)
        fixture.authenticator.rejects = false
        await session.setLocalPrivacyProtectionEnabled(false)
        XCTAssertFalse(session.localPrivacyProtectionEnabled)
        let descriptors = try await fixture.catalog.list()
        let original = try XCTUnwrap(descriptors.first)
        let other = try await fixture.catalog.create(name: "Still protected")
        let calls = fixture.authenticator.calls
        await session.openLocalLedger(other)
        XCTAssertTrue(session.localPrivacyProtectionEnabled)
        XCTAssertEqual(fixture.authenticator.calls, calls + 1)
        await session.openLocalLedger(original)
        XCTAssertFalse(session.localPrivacyProtectionEnabled)
        XCTAssertEqual(fixture.authenticator.calls, calls + 1)
    }

    func testLocalLedgerNeverFallsBackToTheDevicePasscode() {
        for kind in [LedgerBiometricKind.faceID, .touchID, .opticID] {
            XCTAssertEqual(SystemLocalLedgerAuthenticator.policy(for: kind), .deviceOwnerAuthenticationWithBiometrics)
        }
        XCTAssertEqual(SystemLocalLedgerAuthenticator.policy(for: .unavailable), .deviceOwnerAuthentication,
                       "a device without biometric hardware has only its password")

        func mapped(_ code: LAError.Code, _ policy: LAPolicy = .deviceOwnerAuthenticationWithBiometrics)
            -> LocalLedgerAuthenticationError? {
            LocalLedgerAuthenticationError.from(LAError(code), policy: policy) as? LocalLedgerAuthenticationError
        }
        XCTAssertEqual(mapped(.authenticationFailed), .notRecognized)
        XCTAssertEqual(mapped(.biometryLockout), .biometricsLockedOut)
        XCTAssertEqual(mapped(.biometryNotAvailable), .biometricsUnavailable)
        XCTAssertEqual(mapped(.biometryNotEnrolled), .biometricsUnavailable)
        XCTAssertEqual(mapped(.passcodeNotSet), .biometricsUnavailable)
        XCTAssertEqual(mapped(.passcodeNotSet, .deviceOwnerAuthentication), .devicePasscodeRequired)
        XCTAssertEqual(mapped(.userCancel), .cancelled)
    }

    func testFailedUnlocksHaveNoLimit() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session, authenticator = fixture.authenticator
        defer { session.chooseLedger() }
        await session.lock()
        authenticator.rejects = true
        let calls = authenticator.calls
        for attempt in 1...12 {
            await session.unlockLocalLedger()
            XCTAssertEqual(authenticator.calls, calls + attempt)
            XCTAssertEqual(session.phase, .locked(authenticated: true))
            XCTAssertTrue(session.canUseBiometricUnlock)
        }
        authenticator.rejects = false
        await session.unlockLocalLedger()
        XCTAssertEqual(session.phase, .ready)
    }

    func testPrivacySettingAuthenticationCannotCompleteAfterLedgerSwitch() async throws {
        let fixture = try await openedResumeFixture()
        let entered = expectation(description: "setting authentication")
        let gate = Gate(entered)
        fixture.authenticator.gate = gate
        let change = Task { await fixture.session.setLocalPrivacyProtectionEnabled(false) }
        await fulfillment(of: [entered], timeout: 3)
        fixture.session.chooseLedger()
        await gate.release()
        await change.value
        fixture.authenticator.gate = nil
        let descriptors = try await fixture.catalog.list()
        await fixture.session.openLocalLedger(try XCTUnwrap(descriptors.first))
        XCTAssertTrue(fixture.session.localPrivacyProtectionEnabled)
        fixture.session.chooseLedger()
    }

    func testInactiveColdStartupWaitsForForegroundAndFailedAuthenticationAllowsManualRetry() async throws {
        for (rejects, available) in [(false, true), (true, true), (true, false)] {
            let fixture = try fixture()
            let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
                engine: ResumeEngine(), validator: { _, _ in })
            let descriptor = try await catalog.create(name: "Foreground startup")
            fixture.defaults.set(descriptor.id.uuidString, forKey: "ledger.mobile.active-local-ledger")
            let authenticator = Authenticator()
            authenticator.rejects = rejects
            authenticator.isAvailable = available
            let session = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: authenticator,
                defaults: fixture.defaults,
                widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
                widgetCredentialStore: InertWidgetStore())
            await session.updateActivity(isActive: false, isBackground: false)
            await session.start()
            XCTAssertEqual(session.phase, .checking)
            XCTAssertEqual(authenticator.calls, 0)
            XCTAssertNil(session.ledger)
            await session.updateActivity(isActive: true, isBackground: false)
            await session.automaticallyUnlockIfNeeded()
            XCTAssertEqual(authenticator.calls, 1)
            if rejects {
                XCTAssertEqual(session.phase, .locked(authenticated: true))
                XCTAssertNotNil(session.errorMessage)
                XCTAssertNil(session.ledger)
                XCTAssertFalse(session.amountsVisible)
                // Scene callbacks after cancellation must not prompt a second time.
                await session.automaticallyUnlockIfNeeded()
                XCTAssertEqual(authenticator.calls, 1)
                authenticator.rejects = false
                await session.unlockLocalLedger()
                XCTAssertEqual(authenticator.calls, 2)
            }
            XCTAssertEqual(session.phase, .ready)
            session.chooseLedger()
        }
    }

    func testCancelledRefreshKeepsOverviewAndDoesNotShowError() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        let count = try XCTUnwrap(session.localOverviewCategories).categories.count
        let transactions = session.ledger?.transactions
        let refresh = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await session.refresh()
        }
        await refresh.value
        XCTAssertNil(session.errorMessage)
        XCTAssertNil(session.localOverviewCategoriesError)
        XCTAssertEqual(session.localOverviewCategories?.categories.count, count)
        XCTAssertEqual(session.ledger?.transactions, transactions)
        XCTAssertFalse(session.isLocalOverviewCategoriesLoading)
        await session.refresh()
        XCTAssertNil(session.errorMessage)
        XCTAssertEqual(session.localOverviewCategories?.categories.count, count)
    }

    func testOverviewAggregateFailureDoesNotTruncateBoundedBootstrap() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        await session.applyRange(.month(year: 2026, month: 8))
        let transactions = try XCTUnwrap(session.ledger).transactions
        XCTAssertFalse(transactions.isEmpty)
        try await session.loadGlobalTransactions(forceRefresh: true)
        let globalTransactions = session.globalTransactions
        XCTAssertEqual(globalTransactions.map(\.source), transactions.map(\.source))
        XCTAssertEqual(session.localOverviewCategories?.categories.count, 4)
        XCTAssertEqual(session.localOverviewCategories?.positiveTotalMinorUnits, 2_000)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 100_000)
        XCTAssertEqual(session.overviewTransactionStats?.highestExpense, .init(title: "Outside bootstrap", minorUnits: 900_000))
        XCTAssertNotEqual(session.overviewTransactionStats?.transactionCount, transactions.count)
        await fixture.engine.configureOverview(failure: true)
        await session.refresh()
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.ledger?.transactions, transactions)
        XCTAssertTrue(session.globalTransactions.isEmpty)
        XCTAssertFalse(session.hasCachedGlobalTransactions)
        XCTAssertEqual(session.localOverviewCategories?.categories.count, 4)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 100_000)
        XCTAssertTrue(session.localOverviewCategoriesError?.contains("capacity") == true)
        XCTAssertFalse(session.isLocalOverviewCategoriesLoading)
        await fixture.engine.configureOverview(empty: true)
        await session.refresh()
        XCTAssertEqual(session.localOverviewCategories?.categories.count, 0)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 0)
        XCTAssertNotNil(session.overviewTransactionStats)
        XCTAssertNil(session.overviewTransactionStats?.highestExpense)
        XCTAssertNil(session.localOverviewCategoriesError)
        XCTAssertEqual(session.ledger?.transactions, transactions)
    }

    func testOverviewLateResultCannotPublishAfterLockOrLedgerSwitch() async throws {
        for shouldLock in [true, false] {
            let fixture = try await openedResumeFixture()
            let session = fixture.session
            let entered = expectation(description: "aggregate suspended")
            let gate = Gate(entered)
            await fixture.engine.configureOverview(gate: gate)
            let loading = Task { await session.refreshLocalOverviewCategories() }
            await fulfillment(of: [entered], timeout: 3)
            XCTAssertTrue(session.isLocalOverviewCategoriesLoading)
            XCTAssertNotNil(session.localOverviewCategories)
            XCTAssertNotNil(session.overviewTransactionStats)
            if shouldLock { await session.lock() } else { session.chooseLedger() }
            XCTAssertFalse(session.isLocalOverviewCategoriesLoading)
            await gate.release()
            await loading.value
            XCTAssertNil(session.localOverviewCategories)
            XCTAssertNil(session.overviewTransactionStats)
            XCTAssertNil(session.localOverviewCategoriesError)
            session.chooseLedger()
        }
    }

    func testOverviewLateFailureCannotClearSuccessfulRefresh() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        let entered = expectation(description: "old failing aggregate suspended")
        let gate = Gate(entered)
        await fixture.engine.configureOverview(gate: gate, failure: true)
        let old = Task { await session.refreshLocalOverviewCategories() }
        await fulfillment(of: [entered], timeout: 3)
        await fixture.engine.configureOverview()
        await session.refresh()
        XCTAssertNotNil(session.localOverviewCategories)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 100_000)
        XCTAssertEqual(session.overviewTransactionStats?.highestExpense, .init(title: "Outside bootstrap", minorUnits: 900_000))
        await gate.release()
        await old.value
        XCTAssertNotNil(session.localOverviewCategories)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 100_000)
        XCTAssertEqual(session.overviewTransactionStats?.highestExpense, .init(title: "Outside bootstrap", minorUnits: 900_000))
        XCTAssertNil(session.localOverviewCategoriesError)
        XCTAssertFalse(session.isLocalOverviewCategoriesLoading)
    }

    func testOverviewOlderRangeResultCannotReplaceNewerAggregate() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        let entered = expectation(description: "old range suspended")
        let gate = Gate(entered)
        await fixture.engine.configureOverview(gate: gate)
        let old = Task { await session.refreshLocalOverviewCategories() }
        await fulfillment(of: [entered], timeout: 3)
        await fixture.engine.configureOverview(empty: true)
        let target = session.selectedRange.shifted(by: -1)
        await session.applyRange(target)
        XCTAssertEqual(session.localOverviewCategories?.start, target.start)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 0)
        XCTAssertNotNil(session.overviewTransactionStats)
        XCTAssertNil(session.overviewTransactionStats?.highestExpense)
        XCTAssertEqual(session.localOverviewCategories?.end, target.queryEndExclusive)
        await gate.release()
        await old.value
        XCTAssertEqual(session.localOverviewCategories?.start, target.start)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 0)
        XCTAssertNotNil(session.overviewTransactionStats)
        XCTAssertNil(session.overviewTransactionStats?.highestExpense)
        XCTAssertFalse(session.isLocalOverviewCategoriesLoading)
    }

    func testOverviewRejectsWriterPublishingDuringPinnedReadAndRefreshRecovers() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        let entered = expectation(description: "aggregate before concurrent commit")
        let gate = Gate(entered)
        await fixture.engine.configureOverview(gate: gate)
        let old = Task { await session.refreshLocalOverviewCategories() }
        await fulfillment(of: [entered], timeout: 3)
        let repository = try XCTUnwrap(session.localRepository)
        // Workspace commit intentionally bypasses notifications: completion must
        // independently verify that its bootstrap revision is still current.
        let current = try await repository.workspace.currentRevision()
        let revision = try XCTUnwrap(current)
        _ = try await repository.workspace.commit(expectedRevisionID: revision.id,
            changes: [.write(Data("; next".utf8), to: "main.bean")]) { _ in }
        await gate.release()
        await old.value
        XCTAssertNil(session.localOverviewCategories)
        XCTAssertNil(session.overviewTransactionStats)
        XCTAssertNotNil(session.localOverviewCategoriesError)
        await session.refresh()
        XCTAssertNotNil(session.localOverviewCategories)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 100_000)
        XCTAssertEqual(session.overviewTransactionStats?.highestExpense, .init(title: "Outside bootstrap", minorUnits: 900_000))
        XCTAssertNil(session.localOverviewCategoriesError)
    }

    func testOverviewWriteNotificationInvalidatesWithoutAutomaticSync() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        let invalidated = expectation(description: "saved file invalidates aggregate")
        let observation = session.$localOverviewCategoriesError.compactMap { $0 }.prefix(1).sink { _ in invalidated.fulfill() }
        defer { observation.cancel() }
        let repository = try XCTUnwrap(session.localRepository)
        let draft = try await repository.readFile(path: "main.bean")
        try await repository.saveFile(draft, text: draft.text + "; updated\n")
        await fulfillment(of: [invalidated], timeout: 3)
        XCTAssertNil(session.localOverviewCategories)
        XCTAssertNil(session.overviewTransactionStats)
        XCTAssertFalse(session.isLocalOverviewCategoriesLoading)
        await session.refresh()
        XCTAssertNotNil(session.localOverviewCategories)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 100_000)
        XCTAssertEqual(session.overviewTransactionStats?.highestExpense, .init(title: "Outside bootstrap", minorUnits: 900_000))
    }

    func testOverviewWarmUnlockReloadsAggregateWithoutBootstrap() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        await session.lock()
        XCTAssertNil(session.localOverviewCategories)
        XCTAssertNil(session.overviewTransactionStats)
        let loaded = expectation(description: "warm aggregate reloaded")
        let observation = session.$localOverviewCategories.compactMap { $0 }.prefix(1).sink { _ in loaded.fulfill() }
        defer { observation.cancel() }
        let calls = await fixture.engine.bootstrapCalls
        await session.unlockLocalLedger()
        await fulfillment(of: [loaded], timeout: 3)
        let after = await fixture.engine.bootstrapCalls
        XCTAssertEqual(after, calls)
        XCTAssertNotNil(session.localOverviewCategories)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 100_000)
        XCTAssertEqual(session.overviewTransactionStats?.highestExpense, .init(title: "Outside bootstrap", minorUnits: 900_000))
    }

    func testWarmLocalUnlockKeepsReadyShellAndSkipsUnchangedBootstrap() async throws {
        let fixture = try await openedResumeFixture()
        let engine = fixture.engine, session = fixture.session, authenticator = fixture.authenticator
        let summary = session.ledger?.summary
        await session.lock()
        XCTAssertFalse(session.amountsVisible)
        XCTAssertEqual(session.phase, .locked(authenticated: true))
        let extraBootstrap = expectation(description: "unchanged warm ledger avoids rebuilding bootstrap")
        extraBootstrap.isInverted = true
        await engine.observeBootstrap(extraBootstrap)
        var sawChecking = false
        let observation = session.$phase.sink { if $0 == .checking { sawChecking = true } }
        defer { observation.cancel(); session.chooseLedger() }
        let authenticationEntered = expectation(description: "warm device authentication is pending")
        let authenticationGate = Gate(authenticationEntered)
        authenticator.gate = authenticationGate
        let unlocking = Task { await session.unlockLocalLedger() }
        await fulfillment(of: [authenticationEntered], timeout: 3)
        XCTAssertEqual(session.phase, .locked(authenticated: true))
        XCTAssertFalse(session.amountsVisible)
        await authenticationGate.release()
        await unlocking.value
        authenticator.gate = nil
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.ledger?.summary, summary)
        XCTAssertTrue(session.amountsVisible)
        XCTAssertFalse(sawChecking)
        await fulfillment(of: [extraBootstrap], timeout: 0.1)
        let calls = await engine.bootstrapCalls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(authenticator.calls, 2)
    }

    private func openedResumeFixture() async throws -> (session: LedgerSession, engine: ResumeEngine,
        authenticator: Authenticator, catalog: LocalLedgerCatalog) {
        let fixture = try fixture()
        let engine = ResumeEngine()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: engine, validator: { _, _ in })
        let descriptor = try await catalog.create(name: "Warm local fixture")
        let authenticator = Authenticator()
        let session = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: authenticator,
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        await session.openLocalLedger(descriptor)
        XCTAssertEqual(session.phase, .ready)
        return (session, engine, authenticator, catalog)
    }

    func testLocalStartupShowsBootstrapBeforeOverviewRefreshFinishes() async throws {
        let fixture = try fixture()
        let engine = ResumeEngine()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: engine, validator: { _, _ in })
        let descriptor = try await catalog.create(name: "Async overview fixture")
        let first = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: Authenticator(),
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        await first.openLocalLedger(descriptor)
        let session = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: Authenticator(),
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        defer { session.chooseLedger(); first.chooseLedger() }
        XCTAssertEqual(session.phase, .checking)
        let entered = expectation(description: "overview scan started")
        let completed = expectation(description: "startup completed while overview scan is blocked")
        let gate = Gate(entered)
        await engine.configureOverview(gate: gate)
        let opening = Task {
            await session.start()
            completed.fulfill()
        }
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNotNil(session.ledger)
        XCTAssertEqual(session.localOverviewCategories?.categories.count, 4)
        XCTAssertEqual(session.overviewTransactionStats?.transactionCount, 100_000)
        await fulfillment(of: [completed], timeout: 0.25)
        await gate.release()
        await opening.value
    }

    func testWarmLocalUnlockShowsAuthenticatedRetainedContentWhileChangedRevisionRefreshes() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        let summary = session.ledger?.summary
        let repository = try XCTUnwrap(session.localRepository)
        await session.lock()
        let draft = try await repository.readFile(path: "main.bean")
        try await repository.saveFile(draft, text: draft.text + "; warm-update\n")
        let entered = expectation(description: "changed revision refresh reaches bootstrap")
        let gate = Gate(entered)
        await fixture.engine.observeBootstrap(nil, gate: gate)
        let unlocking = Task { await session.unlockLocalLedger() }
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(session.amountsVisible)
        XCTAssertEqual(session.ledger?.summary, summary)
        let refreshed = expectation(description: "new revision replaces retained presentation")
        let observation = session.$ledger.sink { if $0?.summary.expense == 777 { refreshed.fulfill() } }
        defer { observation.cancel() }
        await gate.release()
        await unlocking.value
        await fulfillment(of: [refreshed], timeout: 3)
        XCTAssertEqual(session.phase, .ready)
    }

    func testWarmRefreshCannotPublishAfterChoosingAnotherLedger() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        let repository = try XCTUnwrap(session.localRepository)
        await session.lock()
        let draft = try await repository.readFile(path: "main.bean")
        try await repository.saveFile(draft, text: draft.text + "; warm-update\n")
        let entered = expectation(description: "warm refresh is suspended")
        let gate = Gate(entered)
        await fixture.engine.observeBootstrap(nil, gate: gate)
        let unlocking = Task { await session.unlockLocalLedger() }
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertEqual(session.phase, .ready)
        session.chooseLedger()
        let stalePublication = expectation(description: "previous ledger stays hidden after choosing ledger")
        stalePublication.isInverted = true
        let observation = session.$ledger.sink { if $0 != nil { stalePublication.fulfill() } }
        defer { observation.cancel() }
        await gate.release()
        await unlocking.value
        await fulfillment(of: [stalePublication], timeout: 0.1)
        XCTAssertEqual(session.phase, .configuration)
        XCTAssertNil(session.ledger)
        XCTAssertFalse(session.amountsVisible)
    }

    func testFailedWarmAuthenticationAndDifferentLedgerKeepRetainedContentHidden() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        await session.lock()
        fixture.authenticator.rejects = true
        await session.unlockLocalLedger()
        XCTAssertEqual(session.phase, .locked(authenticated: true))
        XCTAssertFalse(session.amountsVisible)
        let calls = await fixture.engine.bootstrapCalls
        XCTAssertEqual(calls, 1)
        fixture.authenticator.rejects = false
        let other = try await fixture.catalog.create(name: "Different local fixture")
        let entered = expectation(description: "different ledger cold bootstrap is suspended")
        let gate = Gate(entered)
        await fixture.engine.observeBootstrap(nil, gate: gate)
        let opening = Task { await session.openLocalLedger(other) }
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertEqual(session.location, .local(other.id))
        XCTAssertEqual(session.phase, .checking)
        XCTAssertNil(session.ledger)
        XCTAssertFalse(session.amountsVisible)
        await gate.release()
        await opening.value
        XCTAssertEqual(session.phase, .ready)
    }

    func testResumeUnlockKeepsShieldThenRevealsBehindAuthenticationSheet() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        session.setLockInterval(.immediately)
        await session.updateActivity(isActive: false, isBackground: true)
        XCTAssertEqual(session.phase, .locked(authenticated: true))
        let calls = fixture.authenticator.calls
        let entered = expectation(description: "automatic unlock asked for authentication")
        let gate = Gate(entered)
        fixture.authenticator.gate = gate

        // Returning keeps the shield over the retained shell and any open sheet:
        // neither the last page nor the unlock page shows before Face ID.
        await session.updateActivity(isActive: true, isBackground: false)
        XCTAssertTrue(session.privacyShielded)
        XCTAssertTrue(session.presentsPrivacyCover(sceneIsActive: true))
        let unlocking = Task { await session.automaticallyUnlockIfNeeded() }
        await fulfillment(of: [entered], timeout: 3)
        await session.updateActivity(isActive: false, isBackground: false)
        XCTAssertTrue(session.presentsPrivacyCover(sceneIsActive: false))

        // Authentication answers while its sheet still holds the scene inactive.
        await gate.release()
        await unlocking.value
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(session.authenticationRevealsInactiveScene)
        XCTAssertFalse(session.presentsPrivacyCover(sceneIsActive: false))
        XCTAssertTrue(session.amountsVisible)
        XCTAssertEqual(fixture.authenticator.calls, calls + 1)

        // The sheet's dismissal ends the reveal; a later inactive scene shields again.
        await session.updateActivity(isActive: true, isBackground: false)
        XCTAssertFalse(session.authenticationRevealsInactiveScene)
        XCTAssertFalse(session.presentsPrivacyCover(sceneIsActive: true))
        await session.updateActivity(isActive: false, isBackground: false)
        XCTAssertTrue(session.presentsPrivacyCover(sceneIsActive: false))
    }

    func testBackgroundVisitDuringRevealShieldsAndLocksAgain() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        session.setLockInterval(.immediately)
        await session.updateActivity(isActive: false, isBackground: true)
        let entered = expectation(description: "automatic unlock asked for authentication")
        let gate = Gate(entered)
        fixture.authenticator.gate = gate
        await session.updateActivity(isActive: true, isBackground: false)
        let unlocking = Task { await session.automaticallyUnlockIfNeeded() }
        await fulfillment(of: [entered], timeout: 3)
        await session.updateActivity(isActive: false, isBackground: false)
        await gate.release()
        await unlocking.value
        XCTAssertTrue(session.authenticationRevealsInactiveScene)
        await session.updateActivity(isActive: false, isBackground: true)
        XCTAssertFalse(session.authenticationRevealsInactiveScene)
        XCTAssertTrue(session.presentsPrivacyCover(sceneIsActive: false))
        XCTAssertEqual(session.phase, .locked(authenticated: true))
    }

    func testRejectedAutomaticUnlockOnReturnShowsUnlockPage() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        session.setLockInterval(.immediately)
        await session.updateActivity(isActive: false, isBackground: true)
        fixture.authenticator.rejects = true
        let calls = fixture.authenticator.calls
        await session.updateActivity(isActive: true, isBackground: false)
        XCTAssertTrue(session.privacyShielded)
        await session.automaticallyUnlockIfNeeded()
        XCTAssertEqual(fixture.authenticator.calls, calls + 1)
        XCTAssertEqual(session.phase, .locked(authenticated: true))
        XCTAssertFalse(session.privacyShielded)
        XCTAssertFalse(session.presentsPrivacyCover(sceneIsActive: true))
    }

    func testColdLaunchAfterLockIntervalStaysOnStartupPath() async throws {
        let fixture = try fixture()
        let engine = ResumeEngine()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: engine, validator: { _, _ in })
        let descriptor = try await catalog.create(name: "Stale background date")
        let first = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: Authenticator(),
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        await first.openLocalLedger(descriptor)
        first.setLockInterval(.oneMinute)
        // The system ends the process in the background, leaving its date behind.
        await first.updateActivity(isActive: false, isBackground: true)
        let later = Date().addingTimeInterval(3_600)
        let authenticator = Authenticator()
        let session = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: authenticator,
            defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore(), ledgerNow: { later })
        defer { session.chooseLedger(); first.chooseLedger() }
        await session.updateActivity(isActive: false, isBackground: false)
        await session.start()
        await session.updateActivity(isActive: true, isBackground: false)
        // Still behind the startup cover, not on the unlock page.
        XCTAssertEqual(session.phase, .checking)
        await session.automaticallyUnlockIfNeeded()
        XCTAssertEqual(authenticator.calls, 1)
        XCTAssertEqual(session.phase, .ready)
    }

    func testForegroundReturnWithUnchangedLocalRevisionSkipsBootstrap() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        let overviewCalls = await fixture.engine.overviewCalls
        await session.updateActivity(isActive: false, isBackground: true)
        XCTAssertFalse(session.amountsVisible)
        let unnecessaryRead = expectation(description: "same revision foreground return avoids bootstrap")
        unnecessaryRead.isInverted = true
        await fixture.engine.observeBootstrap(unnecessaryRead)
        await session.updateActivity(isActive: true, isBackground: false)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(session.amountsVisible)
        await fulfillment(of: [unnecessaryRead], timeout: 0.1)
        let resumedOverviewCalls = await fixture.engine.overviewCalls
        XCTAssertEqual(resumedOverviewCalls, overviewCalls)
    }

    func testUnchangedOverviewAggregateIsReusedAndExplicitRefreshStillReads() async throws {
        let fixture = try await openedResumeFixture()
        let session = fixture.session
        defer { session.chooseLedger() }
        XCTAssertNotNil(session.localOverviewCategories)
        let initialCalls = await fixture.engine.overviewCalls
        await session.ensureLocalOverviewCategories()
        let reusedCalls = await fixture.engine.overviewCalls
        XCTAssertEqual(reusedCalls, initialCalls)
        XCTAssertNotNil(session.localOverviewCategories)
        await session.refreshLocalOverviewCategories()
        let refreshedCalls = await fixture.engine.overviewCalls
        XCTAssertEqual(refreshedCalls, initialCalls + 1)
    }

    private func assertInterruptedValidation(importing: Bool, background: Bool) async throws {
        let fixture = try fixture()
        let entered = expectation(description: "canonical validation has begun")
        let gate = Gate(entered)
        let engine = UnusedEngine()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: engine, validator: { _, _ in await gate.suspend() })
        var factoryCalls = 0
        let session = LedgerSession(repositoryFactory: { location in
            factoryCalls += 1
            throw LedgerRepositoryError.unsupportedLocation(location)
        }, localCatalog: catalog, localAuthenticator: Authenticator(), defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        let source = fixture.root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("; imported test ledger\n".utf8).write(to: source.appendingPathComponent("main.bean"))
        let operation = Task {
            if importing {
                await session.importLocalLedger(from: source, name: "Imported", entrypoint: "main.bean")
            } else {
                await session.createLocalLedger(name: "Created", currency: "CNY")
            }
        }
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertTrue(session.isLocalOperationBusy)
        if background {
            await session.updateActivity(isActive: false, isBackground: true)
        } else {
            session.chooseLedger()
        }
        await gate.release()
        await operation.value
        XCTAssertEqual(session.phase, .configuration)
        XCTAssertNil(session.location)
        XCTAssertNil(session.serverURL)
        XCTAssertNil(session.ledger)
        XCTAssertFalse(session.amountsVisible)
        XCTAssertFalse(session.isLocalOperationBusy)
        XCTAssertEqual(factoryCalls, 0)
        let engineCalls = await engine.calls
        XCTAssertEqual(engineCalls, 0)
        // The completed, validated ledger remains available for an explicit later open.
        let descriptors = try await catalog.list()
        XCTAssertEqual(descriptors.count, 1)
        XCTAssertNil(fixture.defaults.string(forKey: "ledger.mobile.active-local-ledger"))
    }

    func testCreateCompletionAfterChoosingLedgerKeepsConfigurationContext() async throws {
        try await assertInterruptedValidation(importing: false, background: false)
    }
    func testCreateCompletionInBackgroundKeepsConfigurationContext() async throws {
        try await assertInterruptedValidation(importing: false, background: true)
    }
    func testImportCompletionAfterChoosingLedgerKeepsConfigurationContext() async throws {
        try await assertInterruptedValidation(importing: true, background: false)
    }
    func testImportCompletionInBackgroundKeepsConfigurationContext() async throws {
        try await assertInterruptedValidation(importing: true, background: true)
    }

    func testAuthenticationCompletionAfterChoosingLedgerCannotStartCreation() async throws {
        try await assertInterruptedAuthentication(background: false)
    }
    func testAuthenticationCompletionInBackgroundCannotStartCreation() async throws {
        try await assertInterruptedAuthentication(background: true)
    }

    func testImportAuthenticationWaitsForSceneToBecomeActive() async throws {
        try await assertAuthenticationWaitsForSceneToBecomeActive(importing: true)
    }

    func testCreateAuthenticationWaitsForSceneToBecomeActive() async throws {
        try await assertAuthenticationWaitsForSceneToBecomeActive(importing: false)
    }

    private func assertAuthenticationWaitsForSceneToBecomeActive(importing: Bool) async throws {
        let fixture = try fixture()
        let authenticationEntered = expectation(description: "authentication entered")
        let authentication = Gate(authenticationEntered)
        let validationEntered = expectation(description: "import reaches canonical validation after scene becomes active")
        let completedWhileInactive = expectation(description: "temporary inactivity keeps import pending")
        completedWhileInactive.isInverted = true
        let operationCompleted = expectation(description: "import operation completes")
        let engine = UnusedEngine()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: engine, validator: { root, entry in
                if importing {
                    XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(entry), encoding: .utf8), "; selected folder\n")
                }
                validationEntered.fulfill()
                // End the test at the import boundary, before the unrelated bootstrap path.
                throw LocalLedgerError.operationFailed("test-import-validation-reached")
            })
        let session = LedgerSession(repositoryFactory: { location in
            XCTFail("Local import invoked the remote factory")
            throw LedgerRepositoryError.unsupportedLocation(location)
        }, localCatalog: catalog, localAuthenticator: Authenticator(gate: authentication), defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        let source = fixture.root.appendingPathComponent("selected-folder")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("; selected folder\n".utf8).write(to: source.appendingPathComponent("main.bean"))
        let activityProbe = ActivityProbe()
        let operation = Task {
            if importing {
                await session.importLocalLedger(from: source, name: "Selected folder", entrypoint: "main.bean")
            } else {
                await session.createLocalLedger(name: "Created ledger", currency: "CNY")
            }
            if activityProbe.waitingForActiveScene { completedWhileInactive.fulfill() }
            operationCompleted.fulfill()
        }
        await fulfillment(of: [authenticationEntered], timeout: 3)
        await session.updateActivity(isActive: false, isBackground: false)
        await authentication.release()
        await fulfillment(of: [completedWhileInactive], timeout: 0.1)
        XCTAssertTrue(session.isLocalOperationBusy)
        activityProbe.waitingForActiveScene = false
        await session.updateActivity(isActive: true, isBackground: false)
        await fulfillment(of: [validationEntered, operationCompleted], timeout: 3)
        operation.cancel()
        XCTAssertEqual(session.errorMessage, "test-import-validation-reached")
        XCTAssertFalse(session.isLocalOperationBusy)
    }

    // An unlock opens behind the dismissing system sheet instead of waiting; see
    // testResumeUnlockKeepsShieldThenRevealsBehindAuthenticationSheet.
    private enum AuthenticationEntry: CaseIterable { case create, importLedger, open }
    private enum ForegroundWaitCancellation { case background, chooseLedger, cancelTask }

    func testEveryLocalAuthenticationWaiterCancelsOnBackground() async throws {
        for entry in AuthenticationEntry.allCases {
            try await assertForegroundWaitCancellation(entry: entry, cancellation: .background)
        }
    }

    func testEveryLocalAuthenticationWaiterCancelsOnChoosingLedger() async throws {
        for entry in AuthenticationEntry.allCases {
            try await assertForegroundWaitCancellation(entry: entry, cancellation: .chooseLedger)
        }
    }

    func testEveryLocalAuthenticationWaiterCancelsWithItsTask() async throws {
        for entry in AuthenticationEntry.allCases {
            try await assertForegroundWaitCancellation(entry: entry, cancellation: .cancelTask)
        }
    }

    private func assertForegroundWaitCancellation(entry: AuthenticationEntry, cancellation: ForegroundWaitCancellation) async throws {
        let fixture = try fixture()
        let authenticationEntered = expectation(description: "\(entry) authentication entered")
        let authentication = Gate(authenticationEntered)
        let authenticator = Authenticator(gate: authentication)
        let engine = UnusedEngine()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: engine, validator: { _, _ in })
        let descriptor = try await catalog.create(name: "Existing ledger")
        let session = LedgerSession(repositoryFactory: { location in
            XCTFail("\(entry) foreground waiter invoked remote factory")
            throw LedgerRepositoryError.unsupportedLocation(location)
        }, localCatalog: catalog, localAuthenticator: authenticator, defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        let source = fixture.root.appendingPathComponent("selected-folder")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("; selected folder\n".utf8).write(to: source.appendingPathComponent("main.bean"))
        let completedWhileInactive = expectation(description: "\(entry) waits for foreground")
        completedWhileInactive.isInverted = true
        let completed = expectation(description: "\(entry) waiter cancels promptly")
        let probe = ActivityProbe()
        let operation = Task {
            switch entry {
            case .create: await session.createLocalLedger(name: "New ledger", currency: "CNY")
            case .importLedger: await session.importLocalLedger(from: source, name: "Imported", entrypoint: "main.bean")
            case .open: await session.openLocalLedger(descriptor)
            }
            if probe.waitingForActiveScene { completedWhileInactive.fulfill() }
            completed.fulfill()
        }
        await fulfillment(of: [authenticationEntered], timeout: 3)
        await session.updateActivity(isActive: false, isBackground: false)
        await authentication.release()
        await fulfillment(of: [completedWhileInactive], timeout: 0.05)
        XCTAssertTrue(session.isAuthenticationBusy, "\(entry) must keep foreground waiter active")
        probe.waitingForActiveScene = false
        switch cancellation {
        case .background: await session.updateActivity(isActive: false, isBackground: true)
        case .chooseLedger: session.chooseLedger()
        case .cancelTask: operation.cancel()
        }
        await fulfillment(of: [completed], timeout: 1)
        await session.updateActivity(isActive: true, isBackground: false)
        await operation.value
        XCTAssertFalse(session.isAuthenticationBusy)
        XCTAssertFalse(session.isLocalOperationBusy)
        XCTAssertNil(session.ledger)
        XCTAssertNotEqual(session.phase, .ready)
        XCTAssertNil(session.location)
        XCTAssertEqual(session.phase, .configuration)
        XCTAssertEqual(authenticator.calls, 1)
        let descriptors = try await catalog.list()
        XCTAssertEqual(descriptors, [descriptor])
        let calls = await engine.calls
        XCTAssertEqual(calls, 0)
    }

    func testImportAuthenticationCompletionAfterRealBackgroundCancelsImport() async throws {
        try await assertInterruptedImportAuthentication(background: true)
    }

    func testImportAuthenticationCompletionAfterChoosingLedgerCancelsImport() async throws {
        try await assertInterruptedImportAuthentication(background: false)
    }

    private func assertInterruptedImportAuthentication(background: Bool) async throws {
        let fixture = try fixture()
        let entered = expectation(description: "import authentication entered")
        let gate = Gate(entered)
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: UnusedEngine(), validator: { _, _ in XCTFail("Cancelled import reached validation") })
        let session = LedgerSession(repositoryFactory: { location in
            XCTFail("Cancelled import invoked remote factory")
            throw LedgerRepositoryError.unsupportedLocation(location)
        }, localCatalog: catalog, localAuthenticator: Authenticator(gate: gate), defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        let source = fixture.root.appendingPathComponent("selected-folder")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("; selected folder\n".utf8).write(to: source.appendingPathComponent("main.bean"))
        let operation = Task { await session.importLocalLedger(from: source, name: "Cancelled import", entrypoint: "main.bean") }
        await fulfillment(of: [entered], timeout: 3)
        await session.updateActivity(isActive: false, isBackground: false)
        if background { await session.updateActivity(isActive: false, isBackground: true) }
        else { session.chooseLedger() }
        await gate.release()
        await operation.value
        await session.updateActivity(isActive: true, isBackground: false)
        XCTAssertEqual(session.phase, .configuration)
        XCTAssertNil(session.location)
        XCTAssertFalse(session.isLocalOperationBusy)
        let descriptors = try await catalog.list()
        XCTAssertTrue(descriptors.isEmpty)
    }

    private func assertInterruptedAuthentication(background: Bool) async throws {
        let fixture = try fixture()
        let entered = expectation(description: "device authentication has begun")
        let gate = Gate(entered)
        let engine = UnusedEngine()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: engine, validator: { _, _ in XCTFail("Stale authentication reached ledger creation") })
        var factoryCalls = 0
        let session = LedgerSession(repositoryFactory: { location in
            factoryCalls += 1
            throw LedgerRepositoryError.unsupportedLocation(location)
        }, localCatalog: catalog, localAuthenticator: Authenticator(gate: gate), defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        let operation = Task { await session.createLocalLedger(name: "Stale authentication", currency: "CNY") }
        await fulfillment(of: [entered], timeout: 3)
        if background { await session.updateActivity(isActive: false, isBackground: true) }
        else { session.chooseLedger() }
        await gate.release()
        await operation.value
        XCTAssertEqual(session.phase, .configuration)
        XCTAssertNil(session.location)
        XCTAssertNil(session.ledger)
        XCTAssertEqual(factoryCalls, 0)
        let descriptors = try await catalog.list()
        XCTAssertTrue(descriptors.isEmpty)
        let engineCalls = await engine.calls
        XCTAssertEqual(engineCalls, 0)
    }

    func testProductionLocalSessionCreateRestartLockUnlockRefreshAndSearch() async throws {
        #if os(iOS)
        let fixture = try fixture()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"))
        let authenticator = Authenticator()
        var factoryCalls = 0
        func session() -> LedgerSession {
            LedgerSession(repositoryFactory: { location in
                factoryCalls += 1
                throw LedgerRepositoryError.unsupportedLocation(location)
            }, localCatalog: catalog, localAuthenticator: authenticator, defaults: fixture.defaults,
                widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
                widgetCredentialStore: InertWidgetStore())
        }
        let initial = session()
        await initial.start()
        XCTAssertEqual(initial.phase, .configuration)
        await initial.createLocalLedger(name: "Offline session integration", currency: "CNY")
        XCTAssertEqual(initial.phase, .ready, initial.errorMessage ?? "")
        XCTAssertTrue(initial.isLocal)
        XCTAssertNil(initial.serverURL)
        let location = try XCTUnwrap(initial.location)
        let restored = session()
        await restored.start()
        XCTAssertEqual(restored.phase, .ready, restored.errorMessage ?? "")
        XCTAssertEqual(restored.location, location)
        XCTAssertNil(restored.serverURL)
        await restored.lock()
        XCTAssertEqual(restored.phase, .locked(authenticated: true))
        XCTAssertFalse(restored.amountsVisible)
        await restored.unlockLocalLedger()
        XCTAssertEqual(restored.phase, .ready, restored.errorMessage ?? "")
        await restored.refresh()
        await restored.moveRange(by: -1)
        try await restored.loadGlobalTransactions(forceRefresh: true)
        XCTAssertEqual(restored.phase, .ready, restored.errorMessage ?? "")
        XCTAssertTrue(restored.hasCachedGlobalTransactions)
        XCTAssertTrue(restored.globalTransactions.isEmpty)
        XCTAssertNil(restored.serverURL)
        XCTAssertEqual(factoryCalls, 0)
        XCTAssertEqual(authenticator.calls, 3)
        #else
        throw XCTSkip("Requires app-linked iOS Go and canonical Beancount runtimes")
        #endif
    }

    func testLocalStartupCannotRestoreLockedPhaseAfterChoosingLedger() async throws {
        let fixture = try fixture()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: UnusedEngine(), validator: { _, _ in })
        let descriptor = try await catalog.create(name: "Startup context")
        fixture.defaults.set(descriptor.id.uuidString, forKey: "ledger.mobile.active-local-ledger")
        let authenticator = Authenticator()
        let session = LedgerSession(repositoryFactory: { location in
            XCTFail("Local startup called remote repository factory")
            throw LedgerRepositoryError.unsupportedLocation(location)
        }, localCatalog: catalog, localAuthenticator: authenticator, defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: InertWidgetStore())
        let actorHeld = expectation(description: "catalog actor held before startup list")
        let release = DispatchSemaphore(value: 0)
        let holding = Task { await catalog.holdForStartupTest(entered: actorHeld, release: release) }
        await fulfillment(of: [actorHeld], timeout: 3)
        let startupEntered = expectation(description: "startup entered")
        let startup = Task {
            startupEntered.fulfill()
            await session.start()
        }
        await fulfillment(of: [startupEntered], timeout: 3)
        session.chooseLedger()
        release.signal()
        await holding.value
        await startup.value
        XCTAssertEqual(session.phase, .configuration)
        XCTAssertNil(session.location)
        XCTAssertNil(session.ledger)
        XCTAssertEqual(authenticator.calls, 0)
    }

    func testLocalActivationDefersPendingRemoteWidgetRevocation() async throws {
        let fixture = try fixture()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: LockedBootstrapEngine(), validator: { _, _ in })
        let descriptor = try await catalog.create(name: "Offline activation")
        fixture.defaults.set(descriptor.id.uuidString, forKey: "ledger.mobile.active-local-ledger")
        let remoteCalled = expectation(description: "remote factory remains unused")
        remoteCalled.isInverted = true
        let session = LedgerSession(repositoryFactory: { location in
            remoteCalled.fulfill()
            throw LedgerRepositoryError.unsupportedLocation(location)
        }, localCatalog: catalog, localAuthenticator: Authenticator(), defaults: fixture.defaults,
            widgetSnapshotStore: LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root),
            widgetCredentialStore: PendingRemoteWidgetStore())
        #if os(iOS)
        await session.openLocalLedger(descriptor)
        #endif
        XCTAssertEqual(session.location, .local(descriptor.id))
        XCTAssertNil(session.serverURL)
        await session.lock()
        session.chooseLedger()
        await fulfillment(of: [remoteCalled], timeout: 0.1)
    }
}

private extension LocalLedgerCatalog {
    // A bounded synchronous hold lets the test put start() precisely at its
    // await of catalog.list(), without adding a production suspension hook.
    func holdForStartupTest(entered: XCTestExpectation, release: DispatchSemaphore) {
        entered.fulfill()
        _ = release.wait(timeout: .now() + 5)
    }
}

// MARK: Shortcuts recording

extension LocalLedgerSessionTests {
    private actor ShortcutWidgetEngine: LocalLedgerEngine {
        private(set) var bootstrapCalls = 0
        private(set) var reportCalls = 0
        func dispatch(_ request: LocalLedgerEngineRequest) async throws -> Data {
            switch request.path {
            case "/api/ledger/version": return Data("{}".utf8)
            case "/api/ledger/bootstrap/page":
                bootstrapCalls += 1
                return try SyntheticBootstrapPage.response(Data(LedgerModelsTests.bootstrapJSON.utf8), request: request)
            case "/api/ledger/overview/categories":
                return try OverviewCategoriesFixture.data(start: request.query["start"]!, end: request.query["end"]!)
            case "/api/ledger/home-report":
                reportCalls += 1
                return try JSONSerialization.data(withJSONObject: [
                    "start": request.query["start"] ?? "", "end": request.query["end"] ?? "",
                    "currency": request.query["valuationCurrency"] ?? "",
                    "current": ["kpis": ["expense": 1250, "transactionCount": 2], "categorySeries": []],
                    "previous": ["kpis": ["expense": 1000, "transactionCount": 1], "categorySeries": []],
                    "dailyExpenseSeries": [], "generatedAt": "2026-08-31T05:30:00Z"
                ])
            case "/api/ledger/imports/documents": return Data(#"{"documents":[]}"#.utf8)
            default: throw LocalLedgerError.operationFailed("Synthetic optional report unavailable")
            }
        }
    }

    private struct ShortcutSessionFixture {
        let session: LedgerSession
        let authenticator: Authenticator
        let catalog: LocalLedgerCatalog
        let descriptor: LocalLedgerDescriptor
        let defaults: UserDefaults
        let store: LedgerWidgetSnapshotStore
        let engine: ShortcutWidgetEngine
        var storedTarget: String? { defaults.string(forKey: "ledger.mobile.shortcut-recording-ledger") }
        /// Publishes a newer revision through a second repository, as the intent does.
        @MainActor func commitElsewhere() async throws -> UUID {
            let other = catalog.repository(for: descriptor)
            let draft = try await other.readFile(path: "main.bean")
            try await other.saveFile(draft, text: draft.text + "; shortcut synthetic edit \(UUID())\n")
            let revision = try await other.workspace.currentRevision()
            return try XCTUnwrap(revision?.id)
        }
    }

    private func shortcutSessionFixture() async throws -> ShortcutSessionFixture {
        let fixture = try fixture()
        let engine = ShortcutWidgetEngine()
        let catalog = LocalLedgerCatalog(rootDirectory: fixture.root.appendingPathComponent("managed"),
            engine: engine, validator: { _, _ in })
        let descriptor = try await catalog.create(name: "Shortcut target")
        let authenticator = Authenticator()
        let store = LedgerWidgetSnapshotStore(suiteName: fixture.suite, lockDirectory: fixture.root)
        let session = LedgerSession(localOnly: true, localCatalog: catalog, localAuthenticator: authenticator,
            defaults: fixture.defaults, widgetSnapshotStore: store, widgetCredentialStore: InertWidgetStore())
        await session.openLocalLedger(descriptor)
        XCTAssertEqual(session.phase, .ready)
        return .init(session: session, authenticator: authenticator, catalog: catalog, descriptor: descriptor,
            defaults: fixture.defaults, store: store, engine: engine)
    }

    func testShortcutRecordingOptInAuthenticatesAndPersistsTarget() async throws {
        let fixture = try await shortcutSessionFixture()
        let session = fixture.session
        XCTAssertFalse(session.shortcutRecordingEnabled)
        fixture.authenticator.rejects = true
        let calls = fixture.authenticator.calls
        await session.setShortcutRecordingEnabled(true)
        XCTAssertEqual(fixture.authenticator.calls, calls + 1)
        XCTAssertFalse(session.shortcutRecordingEnabled)
        XCTAssertNil(fixture.storedTarget, "A failed authentication leaves Shortcuts off")
        fixture.authenticator.rejects = false
        await session.setShortcutRecordingEnabled(true)
        XCTAssertEqual(fixture.authenticator.calls, calls + 2)
        XCTAssertTrue(session.shortcutRecordingEnabled)
        XCTAssertEqual(fixture.storedTarget, fixture.descriptor.id.uuidString)
        XCTAssertEqual(LedgerSession.shortcutTarget(defaults: fixture.defaults),
            .local(id: fixture.descriptor.id, valuationCurrency: "CNY"))
    }

    func testDisablingShortcutRecordingNeedsNoAuthentication() async throws {
        let fixture = try await shortcutSessionFixture()
        await fixture.session.setShortcutRecordingEnabled(true)
        let calls = fixture.authenticator.calls
        await fixture.session.setShortcutRecordingEnabled(false)
        XCTAssertEqual(fixture.authenticator.calls, calls)
        XCTAssertFalse(fixture.session.shortcutRecordingEnabled)
        XCTAssertNil(fixture.storedTarget)
    }

    func testEnablingShortcutRecordingOnAnotherLedgerReplacesTarget() async throws {
        let fixture = try await shortcutSessionFixture()
        let session = fixture.session
        await session.setShortcutRecordingEnabled(true)
        let other = try await fixture.catalog.create(name: "Second target")
        await session.openLocalLedger(other)
        XCTAssertFalse(session.shortcutRecordingEnabled)
        await session.setShortcutRecordingEnabled(true)
        XCTAssertEqual(fixture.storedTarget, other.id.uuidString)
        await session.openLocalLedger(fixture.descriptor)
        XCTAssertFalse(session.shortcutRecordingEnabled, "Only one ledger is the Shortcuts target")
        session.chooseLedger()
        XCTAssertEqual(fixture.storedTarget, other.id.uuidString, "Leaving for the library keeps the target")
    }

    func testDeletingTargetLedgerClearsShortcutTarget() async throws {
        let fixture = try await shortcutSessionFixture()
        await fixture.session.setShortcutRecordingEnabled(true)
        // Delete the target from another open ledger, as from the library.
        // The first ledger's in-flight cache writes settle before removal.
        let other = try await fixture.catalog.create(name: "Remaining ledger")
        await fixture.session.openLocalLedger(other)
        try await Task.sleep(for: .milliseconds(300))
        try await fixture.session.deleteLocalLedger(fixture.descriptor)
        XCTAssertNil(fixture.storedTarget)
        XCTAssertNil(fixture.session.shortcutRecordingLedgerID)
        XCTAssertEqual(LedgerSession.shortcutTarget(defaults: fixture.defaults), .none(remoteMode: false))
    }

    func testShortcutTargetReadsKeyStorageModeAndValuationCurrency() throws {
        let fixture = try fixture()
        let defaults = fixture.defaults
        XCTAssertEqual(LedgerSession.shortcutTarget(defaults: defaults), .none(remoteMode: false))
        defaults.set("remote", forKey: "ledger.mobile.storage-mode")
        XCTAssertEqual(LedgerSession.shortcutTarget(defaults: defaults), .none(remoteMode: true))
        defaults.set("not-a-uuid", forKey: "ledger.mobile.shortcut-recording-ledger")
        XCTAssertEqual(LedgerSession.shortcutTarget(defaults: defaults), .none(remoteMode: true))
        let id = UUID()
        defaults.set(id.uuidString, forKey: "ledger.mobile.shortcut-recording-ledger")
        defaults.set(["ledger-local://" + id.uuidString.lowercased(): " usd "], forKey: "ledger.mobile.valuation-currencies")
        XCTAssertEqual(LedgerSession.shortcutTarget(defaults: defaults), .local(id: id, valuationCurrency: "USD"),
            "A target wins over remote mode")
    }

    func testShortcutCommitRefreshesReadySessionAndIgnoresOtherLedgers() async throws {
        let fixture = try await shortcutSessionFixture()
        // Move the open ledger's revision first, so a refresh scheduled by
        // mistake would reach the bootstrap path and be counted.
        _ = try await fixture.commitElsewhere()
        try await Task.sleep(for: .milliseconds(100))
        let before = await fixture.engine.bootstrapCalls
        await fixture.session.shortcutRecordCommitted(ledgerID: UUID(), catalog: fixture.catalog)
        try await Task.sleep(for: .milliseconds(500))
        let unchanged = await fixture.engine.bootstrapCalls
        XCTAssertEqual(unchanged, before, "Another ledger's commit is a no-op")
        await fixture.session.shortcutRecordCommitted(ledgerID: fixture.descriptor.id, catalog: fixture.catalog)
        let deadline = Date().addingTimeInterval(5)
        var calls = before
        while calls == before, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
            calls = await fixture.engine.bootstrapCalls
        }
        XCTAssertGreaterThan(calls, before, "A ready foreground session refreshes onto the new revision")
    }

    func testShortcutCommitPublishesWidgetHeadlesslyOnlyWhenAlreadyAllowed() async throws {
        let fixture = try await shortcutSessionFixture()
        let session = fixture.session, store = fixture.store
        // Leaving the foreground flushes the session's own debounced publish;
        // let it land so it cannot race the assertions below.
        let flushing = session.hasPendingWidgetPublish
        await session.updateActivity(isActive: false, isBackground: false)
        let deadline = Date().addingTimeInterval(3)
        while flushing, store.load() == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(session.phase, .ready)
        let repository = fixture.catalog.repository(for: fixture.descriptor)

        // No snapshot: nothing is published.
        store.clear()
        _ = try await fixture.commitElsewhere()
        let reportsBefore = await fixture.engine.reportCalls
        await session.shortcutRecordCommitted(ledgerID: fixture.descriptor.id, catalog: fixture.catalog)
        XCTAssertNil(store.load())
        let reportsAfter = await fixture.engine.reportCalls
        XCTAssertEqual(reportsAfter, reportsBefore)

        // An existing snapshot on an unlocked ledger is republished.
        let prepared = try await LocalLedgerWidgetPublisher.prepare(repository: repository, valuationCurrency: "CNY")
        try store.save(prepared.snapshot, revisionID: prepared.revisionID)
        let published = try await fixture.commitElsewhere()
        await session.shortcutRecordCommitted(ledgerID: fixture.descriptor.id, catalog: fixture.catalog)
        XCTAssertEqual(store.publishedRevision(), published)

        // A locally locked ledger keeps its old snapshot.
        let origin = "ledger-local://" + fixture.descriptor.id.uuidString.lowercased()
        fixture.defaults.set([origin], forKey: "ledger.mobile.locally-locked-origins")
        _ = try await fixture.commitElsewhere()
        await session.shortcutRecordCommitted(ledgerID: fixture.descriptor.id, catalog: fixture.catalog)
        XCTAssertEqual(store.publishedRevision(), published)
        fixture.defaults.removeObject(forKey: "ledger.mobile.locally-locked-origins")
    }
}
