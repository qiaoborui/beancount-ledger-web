import StoreKit
import SwiftUI

/// The 内置模型 subscription, with StoreKit 2. It knows the products, buys
/// and restores them, and keeps the JWS of the current subscription
/// transaction, which `LedgerBuiltinModel` sends to the relay so the relay can
/// check it with Apple's signature. Nothing is stored here: StoreKit is the
/// record of what the user owns.
@MainActor
final class LedgerSubscriptionStore: ObservableObject {
    static let shared = LedgerSubscriptionStore()

    /// The subscription products, monthly then yearly. The relay's
    /// RELAY_PRO_PRODUCTS must list the same ids.
    nonisolated static let productIDs = ["com.qiaoborui.ledger.pro.monthly", "com.qiaoborui.ledger.pro.yearly"]

    @Published private(set) var products: [Product] = []
    /// A load of the products has finished, found or not. Without it an empty
    /// list (nothing for sale yet, or a store that answered with none) reads as
    /// a load still going, and the page spins for good.
    @Published private(set) var productsLoaded = false
    /// The JWS of the newest current subscription transaction; nil when the
    /// user is not subscribed.
    @Published private(set) var signedTransaction: String?
    @Published private(set) var expiresAt: Date?
    @Published private(set) var allowance: LedgerBuiltinAllowance?
    @Published private(set) var loading = false
    @Published var error: String?

    var isSubscribed: Bool { signedTransaction != nil }

    private var updates: Task<Void, Never>?

    /// Called once at launch: hands the transaction to the built-in model,
    /// follows purchases made elsewhere (another device, Ask to Buy, a
    /// renewal) and reads what the user owns.
    func start() {
        LedgerBuiltinModel.currentTransaction = { [weak self] in self?.signedTransaction }
        LedgerBuiltinModel.currentGrant = { LedgerBuiltinAttestation.shared.grant }
        guard LedgerBuiltinModel.isAvailable, updates == nil else { return }
        // Once per install: attest a key so the free tier follows it.
        Task { await LedgerBuiltinAttestation.shared.prepare() }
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
            let loaded = try await Product.products(for: Self.productIDs)
            products = loaded.sorted { Self.productIDs.firstIndex(of: $0.id) ?? 0 < Self.productIDs.firstIndex(of: $1.id) ?? 0 }
        } catch {
            self.error = String(localized: "暂时读不到订阅价格，请稍后再试。")
        }
        productsLoaded = true
    }

    /// 重试 on the page that found nothing to sell.
    func retryProducts() async {
        productsLoaded = false
        error = nil
        await loadProducts()
    }

    /// Reads the current subscription from StoreKit.
    func refreshEntitlements() async {
        var newest: (jws: String, expires: Date)?
        for await entitlement in Transaction.currentEntitlements {
            guard case let .verified(transaction) = entitlement, Self.productIDs.contains(transaction.productID),
                  transaction.revocationDate == nil else { continue }
            let expires = transaction.expirationDate ?? .distantFuture
            guard expires > Date(), newest.map({ expires > $0.expires }) ?? true else { continue }
            newest = (entitlement.jwsRepresentation, expires)
        }
        signedTransaction = newest?.jws
        expiresAt = newest?.expires
        await refreshAllowance()
    }

    /// Asks the relay how much of this month's allowance is left.
    func refreshAllowance() async {
        guard let credential = LedgerBuiltinModel.credential() else { return }
        allowance = try? await LedgerBuiltinAllowance.fetch(credential: credential)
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
                await refreshEntitlements()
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
            if !isSubscribed { error = String(localized: "这个 Apple 账户没有可恢复的订阅。") }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
