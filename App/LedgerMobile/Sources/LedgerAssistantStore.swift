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
}

/// What a read means.
enum LedgerEntitlementVerdict: Equatable {
    /// Something still counts: a 买断, and/or the subscription that ends last.
    case paid(lifetime: Bool, jws: String?, expires: Date?)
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
/// Three rules keep it steady:
/// - An empty answer from StoreKit is not "nothing bought" (`LedgerEntitlementVerdict`):
///   the state the user already had is kept, and StoreKit is asked again.
/// - Reads run one after another, so a slow older read can never write over a
///   newer one.
/// - A purchase unlocks the moment StoreKit verified it; the reads, the relay
///   and `finish()` follow without holding the page.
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

    private var entitlementsLoaded = false
    private var updates: Task<Void, Never>?
    private var chain: Task<Void, Never>?
    private var recheck: Task<Void, Never>?
    private var foreground: NSObjectProtocol?
    private var lastForegroundRead: Date?
    private var allowanceFetchedAt: Date?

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

    func loadProducts() async {
        guard products.isEmpty else { return }
        do {
            let loaded = try await Self.fetchProducts()
            products = loaded.sorted { Self.productIDs.firstIndex(of: $0.id) ?? 0 < Self.productIDs.firstIndex(of: $1.id) ?? 0 }
            productsError = nil
        } catch {
            productsError = String(localized: "暂时读不到价格，请检查网络后重试。")
        }
        productsLoaded = true
    }

    /// The store can stay silent for a long time offline; the page must not.
    private static func fetchProducts() async throws -> [Product] {
        try await withThrowingTaskGroup(of: [Product].self) { group in
            group.addTask { try await Product.products(for: productIDs) }
            group.addTask {
                try await Task.sleep(for: .seconds(15))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next() ?? []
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
        switch LedgerEntitlementVerdict.of(found, now: at) {
        case let .paid(lifetime, jws, expires):
            recheck?.cancel()
            set(lifetime: lifetime, jws: jws, until: jws == nil ? nil : (expires ?? .distantFuture))
            cache.save(.init(lifetime: lifetime, subscriptionExpires: expires, subscribed: jws != nil && expires == nil, confirmedAt: at))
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
        func add(_ result: VerificationResult<StoreKit.Transaction>) {
            guard case let .verified(transaction) = result else { read.unverified += 1; return }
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
        guard purchasingID == nil, !restoring else { return }
        loading = true
        purchasingID = product.id
        error = nil
        defer {
            loading = false
            purchasingID = nil
        }
        do {
            let result = try await product.purchase(options: Self.purchaseOptions(deviceID: LedgerBuiltinModel.deviceID()))
            switch result {
            case let .success(verification):
                guard case .verified = verification, let owned = Self.owned(verification) else {
                    error = String(localized: "这笔购买没有通过 App Store 的验证。")
                    return
                }
                // Unlocked now; finishing the transaction and the reads follow.
                applyOptimistically(owned)
                if case let .verified(transaction) = verification { await transaction.finish() }
                Task { await refreshEntitlements(including: verification) }
            case .pending:
                error = String(localized: "购买正在等待批准，批准后会自动生效。")
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            self.error = error.localizedDescription
        }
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
        guard !restoring, purchasingID == nil else { return }
        loading = true
        restoring = true
        error = nil
        defer {
            loading = false
            restoring = false
        }
        do {
            try await AppStore.sync()
            await refreshEntitlements(authoritative: true)
            if !access.isPaid {
                error = unverifiedPurchases > 0
                    ? String(localized: "找到了购买记录，但没有通过 App Store 的验证。请检查设备的日期和时间是否自动设置，然后重试。")
                    : String(localized: "这个 Apple 账户没有可恢复的购买。")
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
