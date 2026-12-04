import Foundation

/// What the user may do with the 助手 (the AI assistant). It is the one thing
/// the App charges for; bookkeeping, reports, imports, categories, accounts and
/// sync never read this. Every gate reads `LedgerAssistantAccess`, resolved by
/// `LedgerAssistantStore` from StoreKit, and nothing else decides it.
///
/// - 买断 (`lifetimeProductID`): the assistant, with the user's own API key.
/// - 订阅 (`subscriptionProductIDs`): the same, plus a monthly allowance on the
///   built-in model through the relay (`docs/ai-relay.md`). The relay's
///   RELAY_PRO_PRODUCTS lists the subscriptions only, never the lifetime id.
/// - Neither: the relay's small free allowance on the built-in model is a
///   trial; a user's own key needs a purchase.
enum LedgerAssistantAccess: Equatable, Sendable {
    /// StoreKit has not answered yet. Treated as open, so a paying user never
    /// sees a lock flash at launch; the first read ends it.
    case checking
    /// Nothing bought, and no trial left (or the build has no built-in model).
    case locked
    /// Nothing bought; the built-in model's free allowance, share left 0…1
    /// when the relay has said.
    case trial(remaining: Double?)
    case lifetime
    /// `expires` is nil when StoreKit gave no expiry.
    case subscribed(expires: Date?)

    /// The latest state the purchase store resolved, for what is created
    /// after it (settings read it once, then follow `updateAccess`).
    @MainActor static var current: LedgerAssistantAccess = .checking

    static let lifetimeProductID = "com.qiaoborui.ledger.assistant.lifetime"
    /// Monthly then yearly. The relay's RELAY_PRO_PRODUCTS must list the same ids.
    static let subscriptionProductIDs = ["com.qiaoborui.ledger.pro.monthly", "com.qiaoborui.ledger.pro.yearly"]
    /// Every product, in the order the purchase page lists them.
    static let productIDs = [lifetimeProductID] + subscriptionProductIDs

    /// Bought: the assistant and the user's own key are unlocked.
    var isPaid: Bool {
        switch self {
        case .lifetime, .subscribed: true
        case .checking, .locked, .trial: false
        }
    }

    /// Whether a turn may run with this provider. The built-in model is open
    /// to trial users (the relay meters it); any other provider, a custom
    /// endpoint included, is the user's own key and needs a purchase.
    func allows(provider: String) -> Bool {
        switch self {
        case .checking, .lifetime, .subscribed: true
        case .trial: provider == LedgerBuiltinModel.provider
        case .locked: false
        }
    }

    /// The state for what StoreKit and the relay said.
    /// - Parameters:
    ///   - loaded: the entitlements have been read at least once.
    ///   - subscriptionExpires: the newest current subscription's end
    ///     (`.distantFuture` when it has none), nil when not subscribed.
    ///   - builtinAvailable: the build has a relay, so the free allowance exists.
    ///   - allowance: what the relay last said; nil when unknown.
    static func resolve(loaded: Bool, ownsLifetime: Bool, subscriptionExpires: Date?,
                        builtinAvailable: Bool, allowance: LedgerBuiltinAllowance?) -> LedgerAssistantAccess {
        if let expires = subscriptionExpires { return .subscribed(expires: expires < .distantFuture ? expires : nil) }
        if ownsLifetime { return .lifetime }
        guard loaded else { return .checking }
        guard builtinAvailable else { return .locked }
        if let allowance, allowance.remaining <= 0 { return .locked }
        return .trial(remaining: allowance?.remaining)
    }
}

/// One purchase StoreKit lists as a current entitlement, reduced to what
/// decides access so the rule can be tested without StoreKit.
struct LedgerAssistantPurchase: Equatable, Sendable {
    var productID: String
    var expirationDate: Date?
    var revocationDate: Date?
}

/// What a purchase is worth.
enum LedgerAssistantEntitlement: Equatable, Sendable {
    case lifetime
    case subscription(expires: Date)

    /// A revoked purchase, an expired subscription and a product that is not
    /// one of the assistant's are worth nothing.
    static func of(_ purchase: LedgerAssistantPurchase, now: Date = Date()) -> LedgerAssistantEntitlement? {
        guard purchase.revocationDate == nil else { return nil }
        if purchase.productID == LedgerAssistantAccess.lifetimeProductID { return .lifetime }
        guard LedgerAssistantAccess.subscriptionProductIDs.contains(purchase.productID) else { return nil }
        let expires = purchase.expirationDate ?? .distantFuture
        return expires > now ? .subscription(expires: expires) : nil
    }
}
