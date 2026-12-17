// Mac Catalyst's StoreKitTest has no Swift overlay (only the Objective-C
// buyProduct(productIdentifier:)), so these run on iOS only.
#if !targetEnvironment(macCatalyst)
import StoreKit
import StoreKitTest
import XCTest
@testable import LedgerMobile

/// The purchase against a real StoreKit in the simulator (`SKTestSession` on
/// `Supporting/Ledger.storekit`): what a user sees after buying, after
/// relaunching, after a restore, and how long each takes. `LedgerAssistantAccessTests`
/// covers the rule on its own and `LedgerAssistantStoreResilienceTests` covers
/// the store against StoreKit answers that are empty, slow or out of order;
/// these cover that StoreKit's real answers reach it.
///
/// The first run after the host App is installed (a fresh simulator, CI) finds
/// the test session inactive: even a transaction the session makes itself is
/// never listed, and a purchase answers `userCancelled`. Those runs skip these
/// tests; every run after the first one makes them.
@MainActor
final class LedgerAssistantStoreKitTests: XCTestCase {
    private var session: SKTestSession!
    /// The device's record, one per test so none leaks into another or into
    /// the host app's own store.
    private var cache: LedgerAssistantEntitlementCache!
    private let lifetimeID = LedgerAssistantAccess.lifetimeProductID
    private let monthlyID = "com.qiaoborui.ledger.pro.monthly"

    override func setUp() async throws {
        let config = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Supporting/Ledger.storekit")
        session = try SKTestSession(contentsOf: config)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        session.askToBuyEnabled = false
        let suite = "ledger.storekit.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        cache = .init(defaults: defaults)

        // Is the session live? A transaction it makes must be listed.
        _ = try await session.buyProduct(identifier: lifetimeID)
        var listed = false
        for await _ in StoreKit.Transaction.currentEntitlements { listed = true }
        session.clearTransactions()
        try XCTSkipUnless(listed, "StoreKit's test session is not active on a freshly installed host App")
    }

    override func tearDown() async throws {
        session.clearTransactions()
        session = nil
    }

    /// A fresh store the way a cold launch makes one: `start()`, then wait for
    /// the first answer.
    /// - Parameter remembering: false starts with an empty device record, so
    ///   what the store shows came from StoreKit alone.
    private func launch(remembering: Bool = true) async -> (LedgerAssistantStore, TimeInterval) {
        let store = LedgerAssistantStore()
        store.recheckDelays = [.milliseconds(200), .milliseconds(400), .milliseconds(800)]
        store.cache = remembering ? cache : .init(defaults: UserDefaults(suiteName: "ledger.storekit.empty.\(UUID().uuidString)")!)
        let began = Date()
        store.start()
        let answered = await settle(store)
        XCTAssertTrue(answered, "the store never left 正在确认 after launch")
        return (store, Date().timeIntervalSince(began))
    }

    private func settle(_ store: LedgerAssistantStore, timeout: TimeInterval = 10) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if store.access != .checking { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func product(_ store: LedgerAssistantStore, _ id: String) async throws -> Product {
        await store.loadProducts()
        return try XCTUnwrap(store.products.first { $0.id == id }, "product \(id) not loaded: \(store.productsError ?? "-")")
    }

    // MARK: Buying

    func testNothingBoughtIsNotPaid() async {
        let (store, _) = await launch()
        XCTAssertFalse(store.access.isPaid)
        XCTAssertFalse(store.ownsLifetime)
    }

    func testBuyingLifetimeUnlocksAtOnceAndIsFast() async throws {
        let (store, _) = await launch()
        let lifetime = try await product(store, lifetimeID)
        let began = Date()
        await store.purchase(lifetime)
        let took = Date().timeIntervalSince(began)
        XCTAssertEqual(store.access, .lifetime, "error: \(store.error ?? "-")")
        XCTAssertNil(store.error)
        XCTAssertFalse(store.loading)
        XCTAssertNil(store.purchasingID)
        print("TIMING purchase(lifetime) \(String(format: "%.2f", took))s")
        XCTAssertLessThan(took, 3, "the purchase blocked the page for \(took)s")
    }

    func testBuyingMonthlySubscribes() async throws {
        let (store, _) = await launch()
        let monthly = try await product(store, monthlyID)
        await store.purchase(monthly)
        guard case .subscribed = store.access else { return XCTFail("access \(store.access), error \(store.error ?? "-")") }
        XCTAssertNotNil(store.signedTransaction)
    }

    func testAPurchaseCarriesTheInstallsDeviceID() async throws {
        let (store, _) = await launch()
        let monthly = try await product(store, monthlyID)
        await store.purchase(monthly)
        guard case let .verified(transaction)? = await StoreKit.Transaction.latest(for: monthlyID) else {
            return XCTFail("no transaction, error \(store.error ?? "-")")
        }
        XCTAssertEqual(transaction.appAccountToken, UUID(uuidString: LedgerBuiltinModel.deviceID()))
    }

    func testPurchaseOptionsCarryOnlyAUUIDDeviceID() {
        let id = "0f8fad5b-d9cb-469f-a165-70867728950e"
        XCTAssertEqual(LedgerAssistantStore.purchaseOptions(deviceID: id), [.appAccountToken(UUID(uuidString: id)!)])
        XCTAssertEqual(LedgerAssistantStore.purchaseOptions(deviceID: "not-a-uuid"), [])
    }

    // MARK: Relaunch

    func testLifetimeSurvivesARelaunchWithoutRestore() async throws {
        let (first, _) = await launch()
        await first.purchase(try await product(first, lifetimeID))
        XCTAssertEqual(first.access, .lifetime)

        let (second, took) = await launch(remembering: false)
        print("TIMING relaunch(lifetime) \(String(format: "%.2f", took))s")
        XCTAssertEqual(second.access, .lifetime, "a relaunch needed 恢复购买")
        XCTAssertTrue(second.ownsLifetime)
    }

    func testSubscriptionSurvivesARelaunchWithoutRestore() async throws {
        let (first, _) = await launch()
        await first.purchase(try await product(first, monthlyID))

        let (second, _) = await launch(remembering: false)
        guard case .subscribed = second.access else { return XCTFail("relaunch gave \(second.access)") }
    }

    /// Bought before this install of the store existed: the transaction was
    /// made by the test session, never by this process.
    func testAPurchaseMadeElsewhereIsFoundAtLaunch() async throws {
        _ = try await session.buyProduct(identifier: lifetimeID)
        let (store, _) = await launch(remembering: false)
        XCTAssertEqual(store.access, .lifetime)
    }

    func testAnUnfinishedPurchaseIsFoundAtLaunchAndFinished() async throws {
        // buyProduct leaves the transaction unfinished, like a purchase the
        // app was killed in the middle of.
        _ = try await session.buyProduct(identifier: monthlyID)
        let (store, _) = await launch(remembering: false)
        guard case .subscribed = store.access else { return XCTFail("launch gave \(store.access)") }
    }

    // MARK: Refunds (expiry is covered with a scripted StoreKit: the test session cannot expire a subscription)

    func testARefundedLifetimeIsNotPaidAfterARefresh() async throws {
        let transaction = try await session.buyProduct(identifier: lifetimeID)
        let (store, _) = await launch()
        XCTAssertEqual(store.access, .lifetime)
        try session.refundTransaction(identifier: UInt(transaction.id))
        let read = await LedgerAssistantStore.storeKitRead()
        print("TIMING refund read: owned=\(read.owned.map { "\($0.purchase.productID.suffix(8)) rev=\($0.purchase.revocationDate != nil)" }) verdict=\(LedgerEntitlementVerdict.of(read, now: Date()))")
        await store.refreshEntitlements()
        // The refund reaches StoreKit's lists a moment later; the rechecks
        // (and Transaction.updates) pick it up.
        let deadline = Date().addingTimeInterval(5)
        while store.access.isPaid, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(store.access.isPaid, "a refunded purchase still unlocks")
    }

    // MARK: Restore

    func testRestoreWithNothingSaysSoAndIsFast() async throws {
        let (store, _) = await launch()
        let began = Date()
        await store.restore()
        let took = Date().timeIntervalSince(began)
        print("TIMING restore(nothing) \(String(format: "%.2f", took))s")
        XCTAssertFalse(store.access.isPaid)
        XCTAssertNotNil(store.error)
        XCTAssertFalse(store.loading)
        XCTAssertLessThan(took, 3)
    }

    func testRestoreFindsAPurchase() async throws {
        let (store, _) = await launch()
        _ = try await session.buyProduct(identifier: lifetimeID)
        await store.restore()
        XCTAssertEqual(store.access, .lifetime, "error: \(store.error ?? "-")")
        XCTAssertNil(store.error)
    }

    // MARK: Products

    func testProductsLoadFast() async throws {
        let store = LedgerAssistantStore()
        let began = Date()
        await store.loadProducts()
        let took = Date().timeIntervalSince(began)
        print("TIMING loadProducts \(String(format: "%.2f", took))s count=\(store.products.count)")
        XCTAssertEqual(store.products.count, 3)
        XCTAssertLessThan(took, 3)
    }

    func testLaunchIsFast() async {
        let (_, took) = await launch()
        print("TIMING launch(nothing) \(String(format: "%.2f", took))s")
        XCTAssertLessThan(took, 3)
    }
}
#endif
