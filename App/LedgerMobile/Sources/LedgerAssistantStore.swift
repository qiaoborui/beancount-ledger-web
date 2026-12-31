import StoreKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// One StoreKit transaction of the assistant, reduced to what decides access,
/// with the JWS the relay checks.
struct LedgerOwnedPurchase: Equatable, Sendable {
    var purchase: LedgerAssistantPurchase
    var jws: String
}

/// What one read of StoreKit found: the assistant's verified transactions
/// (the current entitlements, plus the newest transaction of each product when
/// no entitlement counts, which is where a refund or an expiry shows up) and
/// how many results failed Apple's signature check.
struct LedgerEntitlementRead: Equatable, Sendable {
    var owned: [LedgerOwnedPurchase] = []
    var unverified = 0
    /// A subscription's period has ended and its renewal is still to come:
    /// until when it counts (`LedgerSubscriptionGap`).
    var renewingUntil: Date?
}

/// What `Product.purchase()` answered, with the transaction reduced to what
/// the store uses.
enum LedgerPurchaseAnswer: Sendable {
    case bought(LedgerOwnedPurchase, id: UInt64, finish: @Sendable () async -> Void)
    case unverified(code: String)
    case pending
    case cancelled
    case unknown
}

/// What a read means.
enum LedgerEntitlementVerdict: Equatable {
    /// Something still counts: a 买断, and/or the subscription that ends last.
    case paid(lifetime: Bool, jws: String?, expires: Date?)
    /// The last period ended and the renewal has not arrived yet.
    case renewing(until: Date)
    /// StoreKit named the user's transactions and none counts any more
    /// (refunded, expired): a definite no.
    case none
    /// StoreKit named nothing at all. That is not a no: right after launch,
    /// after an install or in the sandbox its first answers can be empty,
    /// and the next read finds the purchase.
    case unknown

    static func of(_ read: LedgerEntitlementRead, now: Date) -> LedgerEntitlementVerdict {
        var lifetime = false
        var newest: (jws: String, expires: Date)?
        for owned in read.owned {
            switch LedgerAssistantEntitlement.of(owned.purchase, now: now) {
            case .lifetime: lifetime = true
            case let .subscription(expires):
                if newest.map({ expires > $0.expires }) ?? true { newest = (owned.jws, expires) }
            case nil: break
            }
        }
        if lifetime || newest != nil {
            return .paid(lifetime: lifetime, jws: newest?.jws, expires: newest.map { $0.expires < .distantFuture ? $0.expires : nil } ?? nil)
        }
        if let until = read.renewingUntil, until > now { return .renewing(until: until) }
        return read.owned.isEmpty ? .unknown : .none
    }
}

/// What the last read confirmed, kept on the device so a cold launch whose
/// first StoreKit answer is empty does not show a paying user the trial.
/// StoreKit stays the record: every read that finds something overwrites this,
/// a refund or an expiry StoreKit names clears it, and it stops counting
/// `grace` after StoreKit last confirmed it, so an answer that stays empty
/// (another Apple Account, say) is believed in the end.
struct LedgerAssistantEntitlementCache {
    struct Record: Codable, Equatable {
        var lifetime: Bool
        var subscriptionExpires: Date?
        /// A subscription StoreKit gave no end for.
        var subscribed: Bool
        /// When StoreKit last confirmed it.
        var confirmedAt: Date
    }

    /// How long an unconfirmed record still counts.
    static let grace: TimeInterval = 14 * 86_400

    var defaults: UserDefaults = .standard
    static let key = "ledger.assistant.entitlement"

    func load() -> Record? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    func save(_ record: Record?) {
        if let record, let data = try? JSONEncoder().encode(record) {
            defaults.set(data, forKey: Self.key)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
    }

    /// The record as far as it still counts at `now`.
    func provisional(now: Date) -> Record? {
        guard var record = load(), now.timeIntervalSince(record.confirmedAt) < Self.grace else { return nil }
        if let expires = record.subscriptionExpires, expires <= now { record.subscriptionExpires = nil; record.subscribed = false }
        return record.lifetime || record.subscribed || record.subscriptionExpires != nil ? record : nil
    }
}

/// What the user owns of the Pilot, with StoreKit 2: the 买断, the subscriptions,
/// and the `LedgerAssistantAccess` every gate reads. It knows the products,
/// buys and restores them, and keeps the JWS of the current subscription
/// transaction, which `LedgerBuiltinModel` sends to the relay so the relay can
/// check it with Apple's signature (a lifetime purchase is never sent: the
/// built-in model's monthly allowance is the subscription's).
///
/// Five rules keep it steady:
/// - An empty answer from StoreKit is not "nothing bought" (`LedgerEntitlementVerdict`):
///   the state the user already had is kept, and StoreKit is asked again.
/// - Reads run one after another, so a slow older read can never write over a
///   newer one.
/// - A purchase unlocks the moment StoreKit verified it; the reads, the relay
///   and `finish()` follow without holding the page.
/// - A purchase that brings nothing says so: StoreKit can answer with an old,
///   ended transaction and no payment sheet, or not answer at all.
/// - Every purchase and restore leaves a line in `LedgerPurchaseLog`.
@MainActor
final class LedgerAssistantStore: ObservableObject {
    static let shared = LedgerAssistantStore()

    nonisolated static let productIDs = LedgerAssistantAccess.productIDs

    @Published private(set) var products: [Product] = []
    /// A load of the products has finished, found or not. Without it an empty
    /// list (nothing for sale yet, or a store that answered with none) reads as
    /// a load still going, and the page spins for good.
    @Published private(set) var productsLoaded = false
    /// Why the last load found nothing, when the store could not be asked.
    @Published private(set) var productsError: String?
    /// The JWS of the newest current subscription transaction; nil when the
    /// user is not subscribed (or only the on-device record says so).
    @Published private(set) var signedTransaction: String?
    /// The subscription's end; `.distantFuture` when StoreKit gave none, nil
    /// when not subscribed.
    @Published private(set) var subscribedUntil: Date?
    @Published private(set) var ownsLifetime = false
    @Published private(set) var allowance: LedgerBuiltinAllowance?
    /// What gates read; settings follow it through `LedgerAgentSettings.updateAccess`.
    @Published private(set) var access: LedgerAssistantAccess = .checking
    /// A purchase or a restore is in flight.
    @Published private(set) var loading = false
    /// The product being bought, for the spinner on its row.
    @Published private(set) var purchasingID: String?
    @Published private(set) var restoring = false
    @Published var error: String?

    var isSubscribed: Bool { subscribedUntil != nil }
    /// Purchases StoreKit listed that failed Apple's signature check at the
    /// last read; they are not trusted, but 恢复购买 can say they exist.
    private(set) var unverifiedPurchases = 0

    // MARK: Seams (tests replace them)

    /// One read of StoreKit.
    var read: @Sendable () async -> LedgerEntitlementRead = { await LedgerAssistantStore.storeKitRead() }
    var cache = LedgerAssistantEntitlementCache()
    var now: () -> Date = { Date() }
    /// How long after an unsure read StoreKit is asked again.
    var recheckDelays: [Duration] = [.seconds(1.5), .seconds(4), .seconds(10)]
    var log = LedgerPurchaseLog()
    /// How long the App may be in front with no answer from the App Store
    /// before the buttons work again. Time under the payment sheet or a sign-in
    /// does not count: the App is not active then.
    var stuckAfter: Duration = .seconds(45)
    var watchStep: Duration = .seconds(1)
    var isInFront: @MainActor () -> Bool = { LedgerCrashLog.sceneState == "active" }
    /// TestFlight and development builds buy in Apple's sandbox.
    var isSandbox: () -> Bool = { Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" }

    private var entitlementsLoaded = false
    private var updates: Task<Void, Never>?
    private var chain: Task<Void, Never>?
    private var recheck: Task<Void, Never>?
    private var foreground: NSObjectProtocol?
    private var lastForegroundRead: Date?
    private var allowanceFetchedAt: Date?
    /// The purchase or restore the page is waiting for.
    private var flow: UUID?
    private var lastLogged: String?

    /// Called once at launch: shows what the device last confirmed, hands the
    /// transaction to the built-in model, follows purchases made elsewhere
    /// (another device, Ask to Buy, a renewal) and reads what the user owns.
    func start() {
        LedgerBuiltinModel.currentTransaction = { [weak self] in self?.signedTransaction }
        LedgerBuiltinModel.currentGrant = { LedgerBuiltinAttestation.shared.grant }
        guard updates == nil else { return }
        #if DEBUG && targetEnvironment(simulator)
        // UI tests of a relaunch: the device already remembers a purchase,
        // while the simulator's StoreKit has nothing to say.
        switch ProcessInfo.processInfo.environment["LEDGER_TEST_ASSISTANT_CACHE"] {
        case "lifetime": cache.save(.init(lifetime: true, subscriptionExpires: nil, subscribed: false, confirmedAt: Date()))
        case "subscribed":
            cache.save(.init(lifetime: false, subscriptionExpires: Date().addingTimeInterval(86_400 * 30), subscribed: false, confirmedAt: Date()))
        // A launch that must start without one, whatever an earlier launch in
        // the same simulator left.
        case "none": cache.save(nil)
        default: break
        }
        #endif
        // Once per install: attest a key so the free tier follows it.
        if LedgerBuiltinModel.isAvailable { Task { await LedgerBuiltinAttestation.shared.prepare() } }
        applyCached()
        updates = Task { [weak self] in
            for await update in StoreKit.Transaction.updates {
                if case let .verified(transaction) = update { await transaction.finish() }
                await self?.refreshEntitlements(including: update)
            }
        }
        #if canImport(UIKit)
        // StoreKit's first answers can be empty; the next time the App is in
        // front it is asked again, which costs a local read.
        foreground = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                                            queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refreshOnForeground() }
        }
        #endif
        Task { await refreshEntitlements() }
    }

    private func refreshOnForeground() async {
        if let last = lastForegroundRead, now().timeIntervalSince(last) < 3 { return }
        lastForegroundRead = now()
        // A first attestation that failed (offline, a slow network) is tried
        // again here rather than at the next launch: the relay refuses the free
        // tier without it. With a grant kept already this returns at once.
        if LedgerBuiltinModel.isAvailable { Task { await LedgerBuiltinAttestation.shared.prepare() } }
        await refreshEntitlements()
    }

    /// Asks again while a product is missing: the sandbox can list only some.
    func loadProducts() async {
        guard products.count < Self.productIDs.count else { return }
        switch await Self.fetchProducts() {
        case let .success(loaded)?:
            if loaded.count >= products.count {
                products = loaded.sorted { Self.productIDs.firstIndex(of: $0.id) ?? 0 < Self.productIDs.firstIndex(of: $1.id) ?? 0 }
            }
            productsError = nil
            if loaded.count < Self.productIDs.count { log.record("商品 只读到 \(loaded.count)/\(Self.productIDs.count)") }
        case let .failure(error)?:
            // The page was closed: nobody asked for an answer any more.
            if Task.isCancelled { return }
            productsError = String(localized: "暂时读不到价格，请检查网络后重试。")
            log.record("商品 失败 \(LedgerPurchaseFailure.codes(of: error).joined(separator: " < "))")
        case nil:
            if Task.isCancelled { return }
            productsError = String(localized: "暂时读不到价格，请检查网络后重试。")
            log.record("商品 超时")
        }
        productsLoaded = true
    }

    /// The store can stay silent for a long time offline; the page must not.
    private static func fetchProducts() async -> Result<[Product], Error>? {
        await ledgerAnswer(within: .seconds(15)) {
            do { return .success(try await Product.products(for: productIDs)) } catch { return .failure(error) }
        }
    }

    /// 重试 on the page that found nothing to sell.
    func retryProducts() async {
        productsLoaded = false
        productsError = nil
        error = nil
        await loadProducts()
    }

    // MARK: Reading what the user owns

    /// Reads what the user owns from StoreKit. Reads run in the order they
    /// were asked.
    /// - Parameters:
    ///   - just: a verified transaction (a purchase, an update) counted even
    ///     when StoreKit's own lists have not caught up with it.
    ///   - authoritative: the answer follows a sync the user asked for
    ///     (恢复购买), so an empty one is a real no.
    func refreshEntitlements(including just: VerificationResult<StoreKit.Transaction>? = nil, authoritative: Bool = false) async {
        await enqueue(extra: just.flatMap(Self.owned).map { [$0] } ?? [], authoritative: authoritative, attempt: 0)
    }

    private func enqueue(extra: [LedgerOwnedPurchase], authoritative: Bool, attempt: Int) async {
        let previous = chain
        let task = Task { @MainActor [weak self] in
            await previous?.value
            await self?.performRefresh(extra: extra, authoritative: authoritative, attempt: attempt)
        }
        chain = task
        await task.value
    }

    private func performRefresh(extra: [LedgerOwnedPurchase], authoritative: Bool, attempt: Int) async {
        #if DEBUG && targetEnvironment(simulator)
        // UI tests of what an unlocked assistant shows: no purchase to make.
        if let forced = ProcessInfo.processInfo.environment["LEDGER_TEST_ASSISTANT_ACCESS"] {
            ownsLifetime = forced == "lifetime"
            signedTransaction = forced == "subscribed" ? "e2e.signed.transaction" : nil
            subscribedUntil = forced == "subscribed" ? Date().addingTimeInterval(86_400 * 30) : nil
            entitlementsLoaded = true
            publishAccess()
            await refreshAllowance()
            return
        }
        #endif
        var found = await read()
        for owned in extra where !found.owned.contains(where: { $0.jws == owned.jws }) { found.owned.append(owned) }
        unverifiedPurchases = found.unverified
        let at = now()
        let verdict = LedgerEntitlementVerdict.of(found, now: at)
        logVerdict(verdict, unverified: found.unverified)
        switch verdict {
        case let .paid(lifetime, jws, expires):
            recheck?.cancel()
            set(lifetime: lifetime, jws: jws, until: jws == nil ? nil : (expires ?? .distantFuture))
            cache.save(.init(lifetime: lifetime, subscriptionExpires: expires, subscribed: jws != nil && expires == nil, confirmedAt: at))
        case let .renewing(until):
            // Still subscribed, but there is no current transaction for the
            // relay; it comes with the renewal.
            set(lifetime: ownsLifetime, jws: nil, until: until)
            scheduleRecheck(attempt: attempt)
        case .none:
            recheck?.cancel()
            set(lifetime: false, jws: nil, until: nil)
            cache.save(nil)
        case .unknown:
            if authoritative {
                recheck?.cancel()
                set(lifetime: false, jws: nil, until: nil)
                cache.save(nil)
            } else {
                // Not a no: keep what the user already had, from this session
                // or from the device's record, and ask again shortly.
                keepKnown(at: at)
                scheduleRecheck(attempt: attempt)
            }
        }
        entitlementsLoaded = true
        publishAccess()
        scheduleAllowance()
    }

    /// Only a change is worth a line; reads happen at every return to the App.
    private func logVerdict(_ verdict: LedgerEntitlementVerdict, unverified: Int) {
        let name = switch verdict {
        case let .paid(lifetime, jws, _): [lifetime ? "买断" : nil, jws != nil ? "订阅" : nil].compactMap { $0 }.joined(separator: "+")
        case .renewing: "等待续订"
        case .none: "没有有效购买"
        case .unknown: "StoreKit 没有列出购买"
        }
        let line = "权益 \(name)" + (unverified > 0 ? "，未通过验证 \(unverified)" : "")
        guard line != lastLogged else { return }
        lastLogged = line
        log.record(line)
    }

    private func set(lifetime: Bool, jws: String?, until: Date?) {
        ownsLifetime = lifetime
        signedTransaction = jws
        subscribedUntil = until
    }

    /// An empty read leaves the state alone, except a subscription that has
    /// ended by its own date, and takes the device's record when this session
    /// has nothing yet.
    private func keepKnown(at date: Date) {
        if let until = subscribedUntil, until <= date { subscribedUntil = nil; signedTransaction = nil }
        guard !ownsLifetime, subscribedUntil == nil, let record = cache.provisional(now: date) else { return }
        ownsLifetime = record.lifetime
        subscribedUntil = record.subscriptionExpires ?? (record.subscribed ? .distantFuture : nil)
    }

    private func applyCached() {
        guard let record = cache.provisional(now: now()) else { return }
        ownsLifetime = record.lifetime
        subscribedUntil = record.subscriptionExpires ?? (record.subscribed ? .distantFuture : nil)
        entitlementsLoaded = true
        publishAccess()
    }

    private func scheduleRecheck(attempt: Int) {
        recheck?.cancel()
        guard attempt < recheckDelays.count else { return }
        let delay = recheckDelays[attempt]
        recheck = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.enqueue(extra: [], authoritative: false, attempt: attempt + 1)
        }
    }

    /// A purchase StoreKit just verified counts at once, before any read.
    private func applyOptimistically(_ owned: LedgerOwnedPurchase) {
        switch LedgerAssistantEntitlement.of(owned.purchase, now: now()) {
        case .lifetime:
            ownsLifetime = true
        case let .subscription(expires):
            signedTransaction = owned.jws
            subscribedUntil = expires
        case nil:
            return
        }
        cache.save(.init(lifetime: ownsLifetime, subscriptionExpires: subscribedUntil.flatMap { $0 < .distantFuture ? $0 : nil },
                         subscribed: subscribedUntil == .distantFuture, confirmedAt: now()))
        entitlementsLoaded = true
        publishAccess()
    }

    /// The assistant's transactions StoreKit lists.
    nonisolated static func storeKitRead() async -> LedgerEntitlementRead {
        var read = LedgerEntitlementRead()
        var groups: Set<String> = []
        func add(_ result: VerificationResult<StoreKit.Transaction>) {
            guard case let .verified(transaction) = result else { read.unverified += 1; return }
            if productIDs.contains(transaction.productID), transaction.revocationDate == nil,
               let group = transaction.subscriptionGroupID { groups.insert(group) }
            guard productIDs.contains(transaction.productID), let owned = owned(result),
                  !read.owned.contains(where: { $0.jws == owned.jws }) else { return }
            read.owned.append(owned)
        }
        for await entitlement in StoreKit.Transaction.currentEntitlements { add(entitlement) }
        // `currentEntitlements` is the record, but a refund or an expiry only
        // shows in a product's newest transaction, so those are read too, all
        // at once, when nothing in the list counts.
        let at = Date()
        if !read.owned.contains(where: { LedgerAssistantEntitlement.of($0.purchase, now: at) != nil }) {
            let latest = await withTaskGroup(of: VerificationResult<StoreKit.Transaction>?.self) { group in
                for id in productIDs { group.addTask { await StoreKit.Transaction.latest(for: id) } }
                var results: [VerificationResult<StoreKit.Transaction>] = []
                for await result in group { if let result { results.append(result) } }
                return results
            }
            for result in latest { add(result) }
        }
        guard !groups.isEmpty, !read.owned.contains(where: { LedgerAssistantEntitlement.of($0.purchase, now: at) != nil }) else { return read }
        // Only an ended subscription is left: the renewal may be under way.
        for group in groups {
            let statuses = await ledgerAnswer(within: .seconds(5)) { try? await Product.SubscriptionInfo.status(for: group) }
            for status in (statuses ?? nil) ?? [] {
                guard case let .verified(transaction) = status.transaction, productIDs.contains(transaction.productID),
                      transaction.revocationDate == nil, let ended = transaction.expirationDate else { continue }
                add(status.transaction)
                var graceEnds: Date?
                var willRenew = false
                if case let .verified(renewal) = status.renewalInfo {
                    graceEnds = renewal.gracePeriodExpirationDate
                    willRenew = renewal.willAutoRenew
                }
                let until = LedgerSubscriptionGap.until(
                    ended: ended, subscribed: status.state == .subscribed || status.state == .inGracePeriod,
                    graceEnds: graceEnds, willRenew: willRenew, now: at)
                if let until { read.renewingUntil = max(until, read.renewingUntil ?? until) }
            }
        }
        return read
    }

    nonisolated static func owned(_ result: VerificationResult<StoreKit.Transaction>) -> LedgerOwnedPurchase? {
        guard case let .verified(transaction) = result else { return nil }
        return LedgerOwnedPurchase(
            purchase: LedgerAssistantPurchase(productID: transaction.productID, expirationDate: transaction.expirationDate,
                                              revocationDate: transaction.revocationDate),
            jws: result.jwsRepresentation)
    }

    // MARK: Allowance

    /// Asks the relay how much of this month's allowance is left.
    func refreshAllowance() async {
        if LedgerBuiltinModel.isAvailable { await LedgerBuiltinAttestation.shared.prepare() }
        guard let credential = LedgerBuiltinModel.credential() else { return }
        allowance = try? await LedgerBuiltinAllowance.fetch(credential: credential)
        allowanceFetchedAt = Date()
        publishAccess()
    }

    /// The relay answers in its own time (a cold start takes seconds); nothing
    /// that unlocks the assistant waits for it.
    private func scheduleAllowance() {
        Task { await refreshAllowance() }
    }

    /// For pages that show the allowance whenever they appear: not again
    /// within a minute.
    func refreshAllowanceIfStale() async {
        if let fetched = allowanceFetchedAt, Date().timeIntervalSince(fetched) < 60 { return }
        await refreshAllowance()
    }

    private func publishAccess() {
        let resolved = LedgerAssistantAccess.resolve(
            loaded: entitlementsLoaded, ownsLifetime: ownsLifetime, subscriptionExpires: subscribedUntil,
            builtinAvailable: LedgerBuiltinModel.isAvailable, allowance: allowance)
        guard resolved != access else { return }
        access = resolved
        LedgerAssistantAccess.current = resolved
        LedgerAgentSettings.shared.updateAccess(resolved)
    }

    // MARK: Buying and restoring

    func purchase(_ product: Product) async {
        await buy(product.id, clearing: { await Self.finishEnded(product.id) }, asking: { try await Self.ask(product) })
    }

    /// One purchase, whatever StoreKit answers.
    /// - Parameters:
    ///   - clearing: finishes the ended transactions StoreKit still holds and
    ///     names them, before anything is bought.
    ///   - asking: shows the payment sheet and gives the answer.
    func buy(_ productID: String, clearing: @MainActor () async -> Set<UInt64>,
             asking: @MainActor () async throws -> LedgerPurchaseAnswer) async {
        guard flow == nil else { return }
        let id = begin(purchasing: productID)
        let name = "购买 \(productID.split(separator: ".").last ?? "")"
        let began = ContinuousClock.now
        func note(_ outcome: String) {
            log.record("\(name) \(outcome) \((ContinuousClock.now - began).components.seconds)s" + (isSandbox() ? " 沙盒" : ""))
        }
        defer { end(id) }
        note("开始")
        let ended = await clearing()
        do {
            var answer = try await asking()
            // With an ended transaction still in its queue StoreKit answers
            // with that one, and shows no payment sheet. Nothing was bought.
            // Ask once more, only when the transaction is one this device knew
            // before (so never after a payment) and the page still waits.
            if case let .bought(owned, transaction, finish) = answer, !counts(owned), ended.contains(transaction), flow == id {
                note("返回旧交易，重试")
                await finish()
                answer = try await asking()
            }
            switch answer {
            case let .bought(owned, _, finish):
                guard counts(owned) else {
                    note("返回旧交易")
                    await finish()
                    show(String(localized: "App Store 返回的是一笔已经失效的旧购买，这次没有买成。请稍后再试一次。"), for: id)
                    return
                }
                note("成功")
                // Unlocked now; finishing the transaction and the reads follow.
                applyOptimistically(owned)
                error = nil
                await finish()
                Task { await enqueue(extra: [owned], authoritative: false, attempt: 0) }
            case let .unverified(code):
                note("未通过验证 \(code)")
                show(String(localized: "这笔购买没有通过 App Store 的验证。"), for: id)
            case .pending:
                note("等待批准")
                show(String(localized: "购买正在等待批准，批准后会自动生效。"), for: id)
            case .cancelled:
                note("取消")
                // A sandbox sign-in that Apple refuses is reported as a
                // cancel, so a tester would see nothing at all happen.
                if isSandbox() { show(String(localized: "购买没有完成。如果不是你取消的，可能是 TestFlight 的测试登录失败了，请稍后再试，或换用沙盒测试账户。"), for: id) }
            case .unknown:
                note("未知结果")
                show(String(localized: "App Store 没有说明购买结果。如果已经付款，请点「恢复购买」。"), for: id)
            }
        } catch {
            note("失败 \(LedgerPurchaseFailure.codes(of: error).joined(separator: " < "))")
            if let message = LedgerPurchaseFailure.message(for: error) { show(message, for: id) }
        }
    }

    private func counts(_ owned: LedgerOwnedPurchase) -> Bool {
        LedgerAssistantEntitlement.of(owned.purchase, now: now()) != nil
    }

    /// Finishes this App's transactions that count for nothing any more
    /// (ended, refunded) and returns their ids, with the product's newest one
    /// if that is over too.
    nonisolated private static func finishEnded(_ productID: String) async -> Set<UInt64> {
        await ledgerAnswer(within: .seconds(5)) {
            var ended: Set<UInt64> = []
            func isOver(_ result: VerificationResult<StoreKit.Transaction>) -> StoreKit.Transaction? {
                guard case let .verified(transaction) = result, productIDs.contains(transaction.productID),
                      let owned = owned(result), LedgerAssistantEntitlement.of(owned.purchase) == nil else { return nil }
                return transaction
            }
            for await result in StoreKit.Transaction.unfinished {
                guard let transaction = isOver(result) else { continue }
                ended.insert(transaction.id)
                await transaction.finish()
            }
            if let latest = await StoreKit.Transaction.latest(for: productID), let transaction = isOver(latest) {
                ended.insert(transaction.id)
            }
            return ended
        } ?? []
    }

    /// Shows the payment sheet over the window in front.
    private static func ask(_ product: Product) async throws -> LedgerPurchaseAnswer {
        let options = purchaseOptions(deviceID: LedgerBuiltinModel.deviceID())
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let result = if let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first {
            try await product.purchase(confirmIn: scene, options: options)
        } else {
            try await product.purchase(options: options)
        }
        #else
        let result = try await product.purchase(options: options)
        #endif
        switch result {
        case let .success(verification):
            switch verification {
            case let .verified(transaction):
                guard let owned = owned(verification) else { return .unknown }
                return .bought(owned, id: transaction.id, finish: { await transaction.finish() })
            case let .unverified(_, error):
                return .unverified(code: LedgerPurchaseFailure.codes(of: error).joined(separator: " < "))
            }
        case .pending: return .pending
        case .userCancelled: return .cancelled
        @unknown default: return .unknown
        }
    }

    // MARK: Waiting for the App Store

    private func begin(purchasing productID: String? = nil) -> UUID {
        let id = UUID()
        flow = id
        loading = true
        purchasingID = productID
        restoring = productID == nil
        error = nil
        Task { [weak self] in
            var waited: Duration = .zero
            while let step = self?.watchStep {
                try? await Task.sleep(for: step)
                guard let self, self.flow == id else { return }
                waited = self.isInFront() ? waited + step : .zero
                guard waited >= self.stuckAfter else { continue }
                // The request goes on: a purchase that still comes through
                // unlocks as usual.
                self.log.record("App Store 没有回应")
                self.show(String(localized: "App Store 一直没有回应，请再试一次。如果已经付款，请点「恢复购买」。"), for: id)
                self.end(id)
                return
            }
        }
        return id
    }

    private func end(_ id: UUID) {
        guard flow == id else { return }
        flow = nil
        loading = false
        purchasingID = nil
        restoring = false
    }

    /// Nothing for a request the page has stopped waiting for.
    private func show(_ message: String, for id: UUID) {
        if flow == id { error = message }
    }

    /// The purchase carries this install's device id as its
    /// `appAccountToken`, so the relay can tell which install bought it (from
    /// the App Store's notifications) and link the purchase to the install's
    /// built-in model usage. The id is random and identifies nothing about the
    /// user; one that is not a UUID is left out.
    nonisolated static func purchaseOptions(deviceID: String) -> Set<Product.PurchaseOption> {
        guard let token = UUID(uuidString: deviceID) else { return [] }
        return [.appAccountToken(token)]
    }

    /// 恢复购买: asks the App Store to sync this Apple Account's purchases.
    func restore() async {
        guard flow == nil else { return }
        let id = begin()
        defer { end(id) }
        do {
            try await AppStore.sync()
            await refreshEntitlements(authoritative: true)
            log.record("恢复购买 \(access.isPaid ? "找到" : "没有找到")")
            if !access.isPaid {
                show(unverifiedPurchases > 0
                    ? String(localized: "找到了购买记录，但没有通过 App Store 的验证。请检查设备的日期和时间是否自动设置，然后重试。")
                    : String(localized: "这个 Apple 账户没有可恢复的购买。"), for: id)
            }
        } catch {
            log.record("恢复购买 失败 \(LedgerPurchaseFailure.codes(of: error).joined(separator: " < "))")
            if let message = LedgerPurchaseFailure.message(for: error) { show(message, for: id) }
        }
    }
}
