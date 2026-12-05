import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerAssistantAccessTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let lifetimeID = "com.qiaoborui.ledger.assistant.lifetime"
    private let monthlyID = "com.qiaoborui.ledger.pro.monthly"
    private let yearlyID = "com.qiaoborui.ledger.pro.yearly"

    private func purchase(_ id: String, expires: Date? = nil, revoked: Date? = nil) -> LedgerAssistantPurchase {
        .init(productID: id, expirationDate: expires, revocationDate: revoked)
    }

    private func allowance(spent: Double, limit: Double = 0.2, tier: String = "free") -> LedgerBuiltinAllowance {
        .init(tier: tier, limitUSD: limit, spentUSD: spent, resetsAt: now)
    }

    private func resolve(loaded: Bool = true, lifetime: Bool = false, subscription: Date? = nil, builtin: Bool = true,
                         allowance: LedgerBuiltinAllowance? = nil, purchases: Bool = true) -> LedgerAssistantAccess {
        .resolve(loaded: loaded, ownsLifetime: lifetime, subscriptionExpires: subscription,
                 builtinAvailable: builtin, allowance: allowance, purchasesEnabled: purchases)
    }

    // MARK: The master switch

    func testSwitchedOffNobodyIsLocked() {
        let spent = allowance(spent: 0.5)
        for builtin in [true, false] {
            for allowance in [nil, spent] {
                let access = resolve(builtin: builtin, allowance: allowance, purchases: false)
                XCTAssertEqual(access, .lifetime)
                XCTAssertTrue(access.allows(provider: "anthropic"), "an own key works without a purchase")
                XCTAssertTrue(access.allows(provider: LedgerBuiltinModel.provider))
            }
        }
        // A subscription keeps what it is: its allowance still goes to the relay.
        let expires = now.addingTimeInterval(60)
        XCTAssertEqual(resolve(subscription: expires, purchases: false), .subscribed(expires: expires))
    }

    @MainActor
    func testSwitchedOffTheSettingsAreNeverLocked() throws {
        let suite = "LedgerAssistantAccessTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let settings = LedgerAgentSettings(defaults: defaults, catalog: .fallback,
                                           keyStore: { .init(service: suite, account: $0) })
        settings.select(provider: "anthropic")
        settings.updateAccess(resolve(allowance: allowance(spent: 0.5), purchases: false))
        XCTAssertFalse(settings.isLocked)
        do { _ = try settings.apiKey() } catch { XCTAssertNotEqual(error as? LedgerAgentError, .locked) }
    }

    func testSwitchedOnTheTrialStillLocks() {
        XCTAssertEqual(resolve(allowance: allowance(spent: 0.5), purchases: true), .locked)
    }

    // MARK: What a purchase is worth

    func testLifetimeIsWorthAccessWithoutAnExpiry() {
        XCTAssertEqual(LedgerAssistantEntitlement.of(purchase(lifetimeID), now: now), .lifetime)
    }

    func testRevokedPurchasesAreWorthNothing() {
        let revoked = now.addingTimeInterval(-60)
        XCTAssertNil(LedgerAssistantEntitlement.of(purchase(lifetimeID, revoked: revoked), now: now))
        XCTAssertNil(LedgerAssistantEntitlement.of(purchase(monthlyID, expires: now.addingTimeInterval(3600), revoked: revoked), now: now))
    }

    func testASubscriptionCountsUntilItExpires() {
        let later = now.addingTimeInterval(86_400)
        XCTAssertEqual(LedgerAssistantEntitlement.of(purchase(monthlyID, expires: later), now: now), .subscription(expires: later))
        XCTAssertEqual(LedgerAssistantEntitlement.of(purchase(yearlyID, expires: later), now: now), .subscription(expires: later))
        XCTAssertNil(LedgerAssistantEntitlement.of(purchase(monthlyID, expires: now.addingTimeInterval(-1)), now: now))
        XCTAssertNil(LedgerAssistantEntitlement.of(purchase(monthlyID, expires: now), now: now))
        // StoreKit giving no expiry reads as open-ended, as the relay's check does.
        XCTAssertEqual(LedgerAssistantEntitlement.of(purchase(monthlyID), now: now), .subscription(expires: .distantFuture))
    }

    func testOtherProductsAreWorthNothing() {
        XCTAssertNil(LedgerAssistantEntitlement.of(purchase("com.example.other", expires: now.addingTimeInterval(3600)), now: now))
        XCTAssertNil(LedgerAssistantEntitlement.of(purchase("com.example.other"), now: now))
    }

    func testTheLifetimeProductIsNotAProProduct() {
        // The relay's RELAY_PRO_PRODUCTS lists the subscriptions only: a 买断 gets
        // no built-in allowance.
        XCTAssertFalse(LedgerAssistantAccess.subscriptionProductIDs.contains(lifetimeID))
        XCTAssertEqual(LedgerAssistantAccess.productIDs.first, lifetimeID)
    }

    // MARK: Resolving the state

    func testBeforeTheFirstReadNobodyIsLocked() {
        XCTAssertEqual(resolve(loaded: false), .checking)
        XCTAssertTrue(LedgerAssistantAccess.checking.allows(provider: "anthropic"))
    }

    func testPurchasesCountEvenBeforeTheLoadFlagIsSet() {
        XCTAssertEqual(resolve(loaded: false, lifetime: true), .lifetime)
        XCTAssertEqual(resolve(loaded: false, subscription: now.addingTimeInterval(60)), .subscribed(expires: now.addingTimeInterval(60)))
    }

    func testASubscriptionBeatsALifetimePurchase() {
        let expires = now.addingTimeInterval(86_400)
        XCTAssertEqual(resolve(lifetime: true, subscription: expires), .subscribed(expires: expires))
        XCTAssertEqual(resolve(subscription: .distantFuture), .subscribed(expires: nil))
    }

    func testNoPurchaseIsATrialWhileTheFreeAllowanceLasts() {
        XCTAssertEqual(resolve(), .trial(remaining: nil))
        let used = allowance(spent: 0.05)
        XCTAssertEqual(resolve(allowance: used), .trial(remaining: used.remaining))
    }

    func testASpentAllowanceLocksTheTrial() {
        XCTAssertEqual(resolve(allowance: allowance(spent: 0.2)), .locked)
        XCTAssertEqual(resolve(allowance: allowance(spent: 0.5)), .locked)
    }

    func testABuildWithoutTheBuiltInModelHasNoTrial() {
        XCTAssertEqual(resolve(builtin: false), .locked)
    }

    func testPurchasesNeverDependOnTheAllowance() {
        let spent = allowance(spent: 1)
        XCTAssertEqual(resolve(lifetime: true, allowance: spent), .lifetime)
        XCTAssertEqual(resolve(subscription: now, allowance: spent), .subscribed(expires: now))
        XCTAssertEqual(resolve(lifetime: true, builtin: false), .lifetime)
    }

    // MARK: What each state may use

    func testProviderGating() {
        let builtin = LedgerBuiltinModel.provider
        for own in ["anthropic", "openai", "custom"] {
            XCTAssertFalse(LedgerAssistantAccess.locked.allows(provider: own))
            XCTAssertFalse(LedgerAssistantAccess.trial(remaining: 0.5).allows(provider: own), "a trial is not a licence for an own key")
            XCTAssertTrue(LedgerAssistantAccess.lifetime.allows(provider: own))
            XCTAssertTrue(LedgerAssistantAccess.subscribed(expires: nil).allows(provider: own))
        }
        XCTAssertTrue(LedgerAssistantAccess.trial(remaining: 0.5).allows(provider: builtin))
        XCTAssertFalse(LedgerAssistantAccess.locked.allows(provider: builtin))
        XCTAssertTrue(LedgerAssistantAccess.lifetime.allows(provider: builtin))
    }

    func testOnlyPurchasesArePaid() {
        XCTAssertTrue(LedgerAssistantAccess.lifetime.isPaid)
        XCTAssertTrue(LedgerAssistantAccess.subscribed(expires: nil).isPaid)
        XCTAssertFalse(LedgerAssistantAccess.trial(remaining: 1).isPaid)
        XCTAssertFalse(LedgerAssistantAccess.locked.isPaid)
        XCTAssertFalse(LedgerAssistantAccess.checking.isPaid)
    }

    // MARK: The settings follow it

    @MainActor
    func testALockedAssistantStopsATurnButKeepsTheSettings() throws {
        let suite = "LedgerAssistantAccessTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let settings = LedgerAgentSettings(defaults: defaults, catalog: .fallback,
                                           keyStore: { .init(service: suite, account: $0) })
        settings.select(provider: "anthropic")

        settings.updateAccess(.locked)
        XCTAssertTrue(settings.isLocked)
        XCTAssertFalse(settings.isConfigured)
        XCTAssertFalse(settings.isReady)
        XCTAssertThrowsError(try settings.apiKey()) { XCTAssertEqual($0 as? LedgerAgentError, .locked) }

        // A trial may not use an own key either.
        settings.updateAccess(.trial(remaining: 0.9))
        XCTAssertThrowsError(try settings.apiKey()) { XCTAssertEqual($0 as? LedgerAgentError, .locked) }

        // Once bought the lock is gone: a turn may still lack a key, but the
        // purchase is no longer what stops it.
        for bought in [LedgerAssistantAccess.lifetime, .subscribed(expires: nil)] {
            settings.updateAccess(bought)
            XCTAssertFalse(settings.isLocked)
            do { _ = try settings.apiKey() } catch { XCTAssertNotEqual(error as? LedgerAgentError, .locked) }
        }
    }

    @MainActor
    func testNewSettingsStartOpenUntilStoreKitAnswers() throws {
        let suite = "LedgerAssistantAccessTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let settings = LedgerAgentSettings(defaults: defaults, catalog: .fallback,
                                           keyStore: { .init(service: suite, account: $0) })
        XCTAssertEqual(settings.access, .checking)
        XCTAssertFalse(settings.isLocked)
    }
}
