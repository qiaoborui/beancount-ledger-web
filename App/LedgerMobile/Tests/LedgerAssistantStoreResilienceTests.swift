import XCTest
@testable import LedgerMobile

/// The store against a scripted StoreKit: what a user sees when StoreKit's
/// first answers are empty, slow or out of order, which is how it behaves on a
/// device right after launch or in the sandbox. No purchase is made here.
@MainActor
final class LedgerAssistantStoreResilienceTests: XCTestCase {
    private let lifetimeID = LedgerAssistantAccess.lifetimeProductID
    private let monthlyID = "com.qiaoborui.ledger.pro.monthly"
    private let day: TimeInterval = 86_400

    /// StoreKit's answers, in order; the last one repeats. `delays` hold an
    /// answer back, as a slow store does.
    private actor Script {
        var answers: [LedgerEntitlementRead]
        var delays: [Duration]
        private(set) var count = 0
        init(_ answers: [LedgerEntitlementRead], delays: [Duration] = []) { self.answers = answers; self.delays = delays }
        func next() async -> LedgerEntitlementRead {
            let index = count
            count += 1
            if index < delays.count, delays[index] > .zero { try? await Task.sleep(for: delays[index]) }
            return answers[min(index, answers.count - 1)]
        }
    }

    private func lifetime() -> LedgerEntitlementRead {
        .init(owned: [.init(purchase: .init(productID: lifetimeID, expirationDate: nil, revocationDate: nil), jws: "life.jws")])
    }

    private func subscription(until: Date) -> LedgerEntitlementRead {
        .init(owned: [.init(purchase: .init(productID: monthlyID, expirationDate: until, revocationDate: nil), jws: "sub.jws")])
    }

    private func refunded() -> LedgerEntitlementRead {
        .init(owned: [.init(purchase: .init(productID: lifetimeID, expirationDate: nil, revocationDate: Date()), jws: "life.jws")])
    }

    private let empty = LedgerEntitlementRead()

    private func freshCache() -> LedgerAssistantEntitlementCache {
        let suite = "ledger.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return .init(defaults: defaults)
    }

    private func store(_ script: Script, cache: LedgerAssistantEntitlementCache) -> LedgerAssistantStore {
        let store = LedgerAssistantStore()
        store.cache = cache
        store.read = { await script.next() }
        store.recheckDelays = [.milliseconds(30), .milliseconds(30), .milliseconds(30)]
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("purchases-\(UUID().uuidString).log")
        addTeardownBlock { try? FileManager.default.removeItem(at: log) }
        store.log = LedgerPurchaseLog(url: log)
        store.isSandbox = { false }
        store.isInFront = { true }
        return store
    }

    private func eventually(_ what: String, timeout: TimeInterval = 5, _ condition: () async -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("never: \(what)")
    }

    // MARK: The verdict

    func testEmptyIsUnknownAndOnlyNamedTransactionsAreAnAnswer() {
        let now = Date()
        XCTAssertEqual(LedgerEntitlementVerdict.of(empty, now: now), .unknown)
        XCTAssertEqual(LedgerEntitlementVerdict.of(refunded(), now: now), .none)
        XCTAssertEqual(LedgerEntitlementVerdict.of(subscription(until: now.addingTimeInterval(-60)), now: now), .none)
        XCTAssertEqual(LedgerEntitlementVerdict.of(lifetime(), now: now), .paid(lifetime: true, jws: nil, expires: nil))
        XCTAssertEqual(LedgerEntitlementVerdict.of(subscription(until: now.addingTimeInterval(day)), now: now),
                       .paid(lifetime: false, jws: "sub.jws", expires: now.addingTimeInterval(day)))
    }

    // MARK: A launch whose first answers are empty

    /// The reported bug: bought, relaunched, StoreKit answers nothing at first.
    /// The device remembers what it confirmed, so the user never sees 试用.
    func testARelaunchWithAnEmptyFirstAnswerStaysUnlocked() async {
        let cache = freshCache()
        let first = store(Script([lifetime()]), cache: cache)
        first.start()
        await eventually("first launch unlocks") { first.access == .lifetime }

        let script = Script([empty, empty, lifetime()])
        let second = store(script, cache: cache)
        var seen: [LedgerAssistantAccess] = []
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                if seen.last != second.access { seen.append(second.access) }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        second.start()
        await eventually("the third read happened") { await script.count >= 3 }
        try? await Task.sleep(for: .milliseconds(50))
        watcher.cancel()
        XCTAssertEqual(second.access, .lifetime)
        XCTAssertFalse(seen.contains(.locked) || seen.contains(where: { if case .trial = $0 { true } else { false } }),
                       "a paying user saw \(seen)")
    }

    func testTheCacheShowsAPaidLaunchBeforeStoreKitAnswers() async {
        let cache = freshCache()
        cache.save(.init(lifetime: true, subscriptionExpires: nil, subscribed: false, confirmedAt: Date()))
        // StoreKit never answers in time.
        let script = Script([lifetime()], delays: [.seconds(5)])
        let store = store(script, cache: cache)
        store.start()
        XCTAssertEqual(store.access, .lifetime, "the first frame after launch already shows what was bought")
    }

    func testAnEmptyAnswerWithNothingKnownThenFoundUnlocksWithoutRestore() async {
        let store = store(Script([empty, empty, lifetime()]), cache: freshCache())
        store.start()
        await eventually("settles on the first, empty, answer") { store.access != .checking }
        XCTAssertFalse(store.access.isPaid)
        await eventually("the recheck finds the purchase") { store.access == .lifetime }
    }

    func testAnEmptyAnswerIsAskedAgainAFewTimesAndThenAccepted() async {
        let script = Script([empty])
        let store = store(script, cache: freshCache())
        store.start()
        await eventually("the first answer") { store.access != .checking }
        await eventually("four reads: the launch and three rechecks") { await script.count >= 4 }
        try? await Task.sleep(for: .milliseconds(150))
        let total = await script.count
        XCTAssertEqual(total, 4, "an unanswered store must not be asked for ever")
        XCTAssertFalse(store.access.isPaid)
    }

    // MARK: A no that is a no

    func testARefundNamedByStoreKitClearsTheRecordAndLocks() async {
        let cache = freshCache()
        cache.save(.init(lifetime: true, subscriptionExpires: nil, subscribed: false, confirmedAt: Date()))
        let store = store(Script([refunded()]), cache: cache)
        store.start()
        await eventually("the refund shows") { !store.access.isPaid }
        XCTAssertNil(cache.load())
        XCTAssertFalse(store.ownsLifetime)
    }

    func testAnExpiredSubscriptionNamedByStoreKitIsNotPaid() async {
        let store = store(Script([subscription(until: Date().addingTimeInterval(-60))]), cache: freshCache())
        store.start()
        await eventually("answered") { store.access != .checking }
        XCTAssertFalse(store.access.isPaid)
        XCTAssertFalse(store.isSubscribed)
    }

    func testAnExpiredRecordOfASubscriptionIsNotKept() async {
        let cache = freshCache()
        cache.save(.init(lifetime: false, subscriptionExpires: Date().addingTimeInterval(-60), subscribed: false, confirmedAt: Date()))
        let store = store(Script([empty]), cache: cache)
        store.start()
        await eventually("answered") { store.access != .checking }
        XCTAssertFalse(store.access.isPaid)
    }

    func testARecordedSubscriptionIsKeptUntilItsEnd() async {
        let cache = freshCache()
        let end = Date().addingTimeInterval(day)
        cache.save(.init(lifetime: false, subscriptionExpires: end, subscribed: false, confirmedAt: Date()))
        let store = store(Script([empty]), cache: cache)
        store.start()
        await eventually("answered") { store.access != .checking }
        XCTAssertEqual(store.access, .subscribed(expires: end))
    }

    func testRestoreTreatsAnEmptyAnswerAsARealNo() async {
        let cache = freshCache()
        cache.save(.init(lifetime: true, subscriptionExpires: nil, subscribed: false, confirmedAt: Date()))
        let store = store(Script([empty]), cache: cache)
        store.start()
        await eventually("launch shows the record") { store.access == .lifetime }
        await store.refreshEntitlements(authoritative: true)
        XCTAssertFalse(store.access.isPaid, "after a sync the user asked for, nothing found means nothing bought")
        XCTAssertNil(cache.load())
    }

    // MARK: Order

    /// A slow read that began before a newer one must not write over it.
    func testASlowOlderReadCannotOverwriteANewerOne() async {
        // Read 1 (launch) is slow and empty; read 2 (a purchase's) is quick and paid.
        let script = Script([empty, lifetime()], delays: [.milliseconds(200), .zero])
        let store = store(script, cache: freshCache())
        store.start()
        try? await Task.sleep(for: .milliseconds(20))
        await store.refreshEntitlements()
        await eventually("settled") { store.access.isPaid }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(store.access, .lifetime, "an older, slower read took the purchase away")
    }

    func testAnEmptyReadAfterAPaidOneDoesNotTakeItAway() async {
        let store = store(Script([lifetime(), empty]), cache: freshCache())
        store.start()
        await eventually("paid") { store.access == .lifetime }
        await store.refreshEntitlements()
        await store.refreshEntitlements()
        XCTAssertEqual(store.access, .lifetime)
    }

    // MARK: Cache

    func testTheCacheFollowsWhatStoreKitConfirms() async {
        let cache = freshCache()
        let end = Date().addingTimeInterval(day)
        let store = store(Script([subscription(until: end)]), cache: cache)
        store.start()
        await eventually("subscribed") { store.isSubscribed }
        let record = cache.load()
        XCTAssertEqual(record?.subscriptionExpires, end)
        XCTAssertEqual(record?.lifetime, false)
    }

    func testARecordNoLongerConfirmedStopsCountingAfterTheGrace() async {
        let cache = freshCache()
        let stale = Date().addingTimeInterval(-LedgerAssistantEntitlementCache.grace - 60)
        cache.save(.init(lifetime: true, subscriptionExpires: nil, subscribed: false, confirmedAt: stale))
        XCTAssertNil(cache.provisional(now: Date()))
        let store = store(Script([empty]), cache: cache)
        store.start()
        await eventually("answered") { store.access != .checking }
        XCTAssertFalse(store.access.isPaid, "StoreKit said nothing for two weeks; the record must not unlock for ever")

        cache.save(.init(lifetime: true, subscriptionExpires: nil, subscribed: false, confirmedAt: Date().addingTimeInterval(-LedgerAssistantEntitlementCache.grace + 3600)))
        XCTAssertNotNil(cache.provisional(now: Date()))
    }

    func testAnUnreadableRecordIsIgnored() {
        let cache = freshCache()
        cache.defaults.set(Data("nonsense".utf8), forKey: LedgerAssistantEntitlementCache.key)
        XCTAssertNil(cache.provisional(now: Date()))
    }

    // MARK: A renewal that is late

    /// In TestFlight a subscription renews every day; the old period's end
    /// must not lock the assistant while the new one is on its way.
    func testALateRenewalKeepsTheSubscription() async {
        let until = Date().addingTimeInterval(1800)
        var gap = subscription(until: Date().addingTimeInterval(-60))
        gap.renewingUntil = until
        let end = Date().addingTimeInterval(day)
        let script = Script([gap, gap, subscription(until: end)])
        let store = store(script, cache: freshCache())
        store.start()
        await eventually("answered") { store.access != .checking }
        XCTAssertEqual(store.access, .subscribed(expires: until))
        XCTAssertNil(store.signedTransaction, "an ended transaction is not sent to the relay")
        await eventually("the renewal arrives") { store.access == .subscribed(expires: end) }
        XCTAssertEqual(store.signedTransaction, "sub.jws")
    }

    // MARK: Buying

    /// What `buy` asks StoreKit for, scripted.
    @MainActor
    private final class Counter { var asked = 0; var finished = 0 }

    private func bought(_ read: LedgerEntitlementRead, id: UInt64, _ counter: Counter) -> LedgerPurchaseAnswer {
        .bought(read.owned[0], id: id, finish: { await MainActor.run { counter.finished += 1 } })
    }

    func testAPurchaseUnlocksAndIsFinished() async {
        let store = store(Script([lifetime()]), cache: freshCache())
        let counter = Counter()
        await store.buy(lifetimeID, clearing: { [] }, asking: { self.bought(self.lifetime(), id: 1, counter) })
        XCTAssertEqual(store.access, .lifetime)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.loading)
        XCTAssertEqual(counter.finished, 1)
        XCTAssertTrue(store.log.text()?.contains("成功") ?? false)
    }

    /// StoreKit answers with an ended transaction from its queue and shows no
    /// payment sheet: it is finished and the sheet is asked for again.
    func testAnOldTransactionIsFinishedAndThePurchaseAskedAgain() async {
        let end = Date().addingTimeInterval(day)
        let store = store(Script([subscription(until: end)]), cache: freshCache())
        let counter = Counter()
        await store.buy(monthlyID, clearing: { [1] }, asking: {
            counter.asked += 1
            return counter.asked == 1
                ? self.bought(self.subscription(until: Date().addingTimeInterval(-60)), id: 1, counter)
                : self.bought(self.subscription(until: end), id: 2, counter)
        })
        XCTAssertEqual(counter.asked, 2)
        XCTAssertEqual(counter.finished, 2)
        XCTAssertEqual(store.access, .subscribed(expires: end))
        XCTAssertNil(store.error)
    }

    func testAnOldTransactionTwiceSaysSo() async {
        let store = store(Script([empty]), cache: freshCache())
        let counter = Counter()
        await store.buy(monthlyID, clearing: { [1] }, asking: {
            counter.asked += 1
            return self.bought(self.subscription(until: Date().addingTimeInterval(-60)), id: 1, counter)
        })
        XCTAssertEqual(counter.asked, 2)
        XCTAssertNotNil(store.error)
        XCTAssertFalse(store.access.isPaid)
        XCTAssertFalse(store.loading)
    }

    /// An ended transaction this device did not know may be one the user has
    /// just paid for (a wrong clock): never ask for money again.
    func testAnUnknownEndedTransactionIsNotBoughtAgain() async {
        let store = store(Script([empty]), cache: freshCache())
        let counter = Counter()
        await store.buy(monthlyID, clearing: { [1] }, asking: {
            counter.asked += 1
            return self.bought(self.subscription(until: Date().addingTimeInterval(-60)), id: 9, counter)
        })
        XCTAssertEqual(counter.asked, 1)
        XCTAssertNotNil(store.error)
    }

    func testACancelIsSilentInTheAppStoreAndExplainedInTheSandbox() async {
        let store = store(Script([empty]), cache: freshCache())
        await store.buy(monthlyID, clearing: { [] }, asking: { .cancelled })
        XCTAssertNil(store.error)
        store.isSandbox = { true }
        await store.buy(monthlyID, clearing: { [] }, asking: { .cancelled })
        XCTAssertNotNil(store.error)
        XCTAssertTrue(store.log.text()?.contains("取消") ?? false)
    }

    func testAFailureShowsItsCodeAndIsRecorded() async {
        let store = store(Script([empty]), cache: freshCache())
        await store.buy(monthlyID, clearing: { [] }, asking: { throw NSError(domain: "ASDErrorDomain", code: 500) })
        XCTAssertTrue(store.error?.contains("ASDErrorDomain 500") ?? false, store.error ?? "-")
        XCTAssertTrue(store.log.text()?.contains("ASDErrorDomain 500") ?? false)
        XCTAssertFalse(store.loading)
    }

    /// The App Store never answers: the buttons work again, and a purchase
    /// that comes through later still unlocks.
    func testAStuckPurchaseFreesThePageAndStillCountsWhenItArrives() async {
        let store = store(Script([lifetime()]), cache: freshCache())
        store.stuckAfter = .milliseconds(60)
        store.watchStep = .milliseconds(20)
        let counter = Counter()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let buying = Task { @MainActor in
            await store.buy(self.lifetimeID, clearing: { [] }, asking: {
                for await _ in gate { break }
                return self.bought(self.lifetime(), id: 1, counter)
            })
        }
        await eventually("in flight") { store.loading }
        await eventually("freed") { !store.loading }
        XCTAssertNil(store.purchasingID)
        XCTAssertNotNil(store.error)
        XCTAssertFalse(store.access.isPaid)

        open.yield()
        await buying.value
        XCTAssertEqual(store.access, .lifetime)
        XCTAssertNil(store.error)
    }

    /// Reading the payment sheet or signing in takes as long as it takes.
    func testTimeUnderThePaymentSheetIsNotStuck() async {
        let store = store(Script([empty]), cache: freshCache())
        store.stuckAfter = .milliseconds(60)
        store.watchStep = .milliseconds(20)
        store.isInFront = { false }
        await store.buy(monthlyID, clearing: { [] }, asking: {
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(store.loading, "the page gave up while the sheet was open")
            return .cancelled
        })
        XCTAssertNil(store.error)
    }
}
