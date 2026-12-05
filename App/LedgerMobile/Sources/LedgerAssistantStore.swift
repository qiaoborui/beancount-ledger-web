import StoreKit
import SwiftUI

/// What the user owns of the 助手, with StoreKit 2: the 买断, the subscriptions,
/// and the `LedgerAssistantAccess` every gate reads. It knows the products,
/// buys and restores them, and keeps the JWS of the current subscription
/// transaction, which `LedgerBuiltinModel` sends to the relay so the relay can
/// check it with Apple's signature (a lifetime purchase is never sent: the
/// built-in model's monthly allowance is the subscription's). Nothing is stored
/// here: StoreKit is the record of what the user owns.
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
    /// user is not subscribed.
    @Published private(set) var signedTransaction: String?
    @Published private(set) var expiresAt: Date?
    @Published private(set) var ownsLifetime = false
    /// Purchases StoreKit listed that failed Apple's signature check at the
    /// last read; they are not trusted, but 恢复购买 can say they exist.
    private(set) var unverifiedPurchases = 0
    @Published private(set) var allowance: LedgerBuiltinAllowance?
    /// What gates read; settings follow it through `LedgerAgentSettings.updateAccess`.
    @Published private(set) var access: LedgerAssistantAccess = .checking
    @Published private(set) var loading = false
    @Published var error: String?

    var isSubscribed: Bool { signedTransaction != nil }

    private var entitlementsLoaded = false
    private var updates: Task<Void, Never>?
    private var allowanceFetchedAt: Date?

    /// Called once at launch: hands the transaction to the built-in model,
    /// follows purchases made elsewhere (another device, Ask to Buy, a
    /// renewal) and reads what the user owns.
    func start() {
        LedgerBuiltinModel.currentTransaction = { [weak self] in self?.signedTransaction }
        LedgerBuiltinModel.currentGrant = { LedgerBuiltinAttestation.shared.grant }
        guard updates == nil else { return }
        // Once per install: attest a key so the free tier follows it.
        if LedgerBuiltinModel.isAvailable { Task { await LedgerBuiltinAttestation.shared.prepare() } }
        updates = Task { [weak self] in
            for await update in Transaction.updates {
                if case let .verified(transaction) = update { await transaction.finish() }
                await self?.refreshEntitlements()
            }
        }
        Task { await refreshEntitlements() }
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

    /// Reads what the user owns from StoreKit.
    /// - Parameter just: a transaction that was just verified (a purchase),
    ///   counted even when StoreKit's entitlement list has not caught up yet.
    func refreshEntitlements(including just: VerificationResult<StoreKit.Transaction>? = nil) async {
        #if DEBUG && targetEnvironment(simulator)
        // UI tests of what an unlocked assistant shows: no purchase to make.
        if let forced = ProcessInfo.processInfo.environment["LEDGER_TEST_ASSISTANT_ACCESS"] {
            ownsLifetime = forced == "lifetime"
            signedTransaction = forced == "subscribed" ? "e2e.signed.transaction" : nil
            expiresAt = forced == "subscribed" ? Date().addingTimeInterval(86_400 * 30) : nil
            entitlementsLoaded = true
            publishAccess()
            await refreshAllowance()
            return
        }
        #endif
        var newest: (jws: String, expires: Date)?
        var lifetime = false
        let now = Date()
        let found = await Self.ownedTransactions(including: just)
        unverifiedPurchases = found.unverified
        for (jws, transaction) in found.verified {
            let purchase = LedgerAssistantPurchase(productID: transaction.productID, expirationDate: transaction.expirationDate,
                                                   revocationDate: transaction.revocationDate)
            switch LedgerAssistantEntitlement.of(purchase, now: now) {
            case .lifetime: lifetime = true
            case let .subscription(expires):
                if newest.map({ expires > $0.expires }) ?? true { newest = (jws, expires) }
            case nil: break
            }
        }
        ownsLifetime = lifetime
        signedTransaction = newest?.jws
        expiresAt = newest.map { $0.expires < .distantFuture ? $0.expires : nil } ?? nil
        entitlementsLoaded = true
        publishAccess()
        await refreshAllowance()
    }

    /// The assistant's transactions StoreKit knows of. `currentEntitlements`
    /// is the record, but right after a purchase or a restore (TestFlight's
    /// sandbox especially) it can still be empty, so the newest transaction of
    /// each product and the one just bought are read too; `LedgerAssistantEntitlement`
    /// decides which of them still count. Results that fail Apple's signature
    /// check are never trusted, only counted so the page can say why.
    private static func ownedTransactions(including just: VerificationResult<StoreKit.Transaction>?)
        async -> (verified: [(jws: String, transaction: StoreKit.Transaction)], unverified: Int) {
        var verified: [(String, StoreKit.Transaction)] = []
        var unverified = 0
        func add(_ result: VerificationResult<StoreKit.Transaction>?) {
            guard let result else { return }
            switch result {
            case let .verified(transaction):
                if !verified.contains(where: { $0.1.id == transaction.id }) {
                    verified.append((result.jwsRepresentation, transaction))
                }
            case .unverified: unverified += 1
            }
        }
        add(just)
        for await entitlement in Transaction.currentEntitlements { add(entitlement) }
        for id in productIDs { add(await Transaction.latest(for: id)) }
        return (verified, unverified)
    }

    /// Asks the relay how much of this month's allowance is left.
    func refreshAllowance() async {
        guard let credential = LedgerBuiltinModel.credential() else { return }
        allowance = try? await LedgerBuiltinAllowance.fetch(credential: credential)
        allowanceFetchedAt = Date()
        publishAccess()
    }

    /// For pages that show the allowance whenever they appear: not again
    /// within a minute.
    func refreshAllowanceIfStale() async {
        if let fetched = allowanceFetchedAt, Date().timeIntervalSince(fetched) < 60 { return }
        await refreshAllowance()
    }

    private func publishAccess() {
        let resolved = LedgerAssistantAccess.resolve(
            loaded: entitlementsLoaded, ownsLifetime: ownsLifetime,
            subscriptionExpires: isSubscribed ? (expiresAt ?? .distantFuture) : nil,
            builtinAvailable: LedgerBuiltinModel.isAvailable, allowance: allowance)
        guard resolved != access else { return }
        access = resolved
        LedgerAssistantAccess.current = resolved
        LedgerAgentSettings.shared.updateAccess(resolved)
    }

    func purchase(_ product: Product) async {
        loading = true
        defer { loading = false }
        do {
            let result = try await product.purchase()
            switch result {
            case let .success(verification):
                guard case let .verified(transaction) = verification else {
                    error = String(localized: "这笔购买没有通过 App Store 的验证。")
                    return
                }
                await transaction.finish()
                await refreshEntitlements(including: verification)
                if !access.isPaid { error = String(localized: "购买已完成，但还没有生效。请点「恢复购买」，或重启 App 后再看。") }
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

    /// 恢复购买: asks the App Store to sync this Apple Account's purchases.
    func restore() async {
        loading = true
        defer { loading = false }
        do {
            try await AppStore.sync()
            await refreshEntitlements()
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
