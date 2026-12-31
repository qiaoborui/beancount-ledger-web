#if os(iOS)
import StoreKit
import SwiftUI

/// Pilot — the one page that sells the assistant, the only thing the
/// App charges for. Everything else stays free whatever is bought here. It
/// shows the state (试用, 已买断, 已订阅), what each plan includes, the prices
/// StoreKit gives, 恢复购买, 管理订阅, this month's built-in allowance, and the
/// terms and privacy links App Review (3.1.2) asks for. 更多, the assistant's
/// own locked page and the model settings all open this page, so there is one
/// screen to keep right.
struct LedgerAssistantUnlockView: View {
    /// Presented in a sheet: adds 完成.
    var showsDone = false
    @ObservedObject private var store = LedgerAssistantStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let privacyURL = URL(string: "https://github.com/qiaoborui/beancount-ledger-web/blob/main/docs/privacy-ios.md")!

    var body: some View {
        LedgerUICardFormPage(identifier: "assistant-unlock-page", margin: 20, top: 6, bottom: 24, parts: parts)
        .ledgerToast(store.error) { store.error = nil }
        .navigationTitle("Pilot")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDone {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .task {
            // The prices and the allowance come from two servers; neither
            // waits for the other.
            async let products: Void = store.loadProducts()
            async let allowance: Void = store.refreshAllowance()
            _ = await (products, allowance)
        }
    }

    private var parts: [LedgerUICardPart] {
        let access = store.access
        var parts: [LedgerUICardPart] = [
            .content(id: "status", LedgerUIPilotStatus(paid: access.isPaid, title: access.statusTitle, detail: access.statusDetail,
                                                       pill: access.pillText, large: dynamicTypeSize.isAccessibilitySize)),
            .label(String(localized: "包含什么")),
            .content(id: "plans", LedgerUIPilotPlans(plans: plans)),
            .label(String(localized: "购买")),
            .content(id: "shop", shop),
        ]
        if LedgerBuiltinModel.isAvailable {
            parts.append(.label(String(localized: "内置模型额度")))
            parts.append(.content(id: "allowance", LedgerUIPilotAllowance(left: left, device: LedgerBuiltinModel.deviceID())))
        }
        parts.append(.content(id: "terms", LedgerUIPilotTerms(
            text: String(localized: "订阅按月或按年自动续期：到期前 24 小时内从 Apple 账户扣款，可随时在 App Store 账户设置里取消。买断只付一次，之后一直可以使用 Pilot 和自己的 API Key。除 Pilot 外，App 的所有功能永远免费，不受购买影响。"),
            terms: Self.termsURL, privacy: Self.privacyURL)))
        return parts
    }

    private var plans: [LedgerUIPilotPlans.Plan] {
        let access = store.access
        let builtin = LedgerBuiltinModel.isAvailable
        let subscribed = if case .subscribed = access { true } else { false }
        return [
            .init(title: String(localized: "免费"), tag: String(localized: "永久"), current: !access.isPaid, lines: [
                String(localized: "记账、报表、导入、分类、账户、同步等全部功能，永远免费"),
            ] + (builtin ? [String(localized: "Pilot 试用：少量内置模型额度，用完为止")] : [])),
            .init(title: String(localized: "买断"), tag: String(localized: "一次付费"), current: access == .lifetime, lines: [
                String(localized: "解锁 Pilot"),
                String(localized: "可以用自己的 API Key，自选服务商和模型"),
            ]),
            .init(title: String(localized: "订阅"), tag: String(localized: "月付或年付"), current: subscribed, lines: [
                String(localized: "解锁 Pilot，也可以用自己的 API Key"),
            ] + (builtin ? [String(localized: "每月更多的内置模型额度（DeepSeek），不用填 Key")] : [])
                + [String(localized: "订阅用户不用再买断")]),
        ]
    }

    private var shop: LedgerUIPilotShop {
        LedgerUIPilotShop(
            goods: goods, busy: store.loading, restoring: store.restoring, large: dynamicTypeSize.isAccessibilitySize,
            buy: LedgerUIFormAction { id in
                guard let product = store.products.first(where: { $0.id == id }) else { return }
                Task { await store.purchase(product) }
            },
            retry: LedgerUIFormAction { Task { await store.retryProducts() } },
            restore: LedgerUIFormAction { Task { await store.restore() } },
            manage: LedgerUIFormAction {
                Task {
                    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
                    try? await AppStore.showManageSubscriptions(in: scene)
                }
            })
    }

    private var goods: LedgerUIPilotShop.Goods {
        guard !store.products.isEmpty else {
            guard store.productsLoaded else { return .asking }
            return .none(store.productsError ?? String(localized: "暂时没有可购买的商品。网络不通，或商品还没在 App Store 上架时会这样，请稍后重试。"))
        }
        let lifetime = LedgerAssistantAccess.lifetimeProductID
        return .some(store.products.filter { !(store.isSubscribed && $0.id == lifetime) }.map { product in
            LedgerUIPilotShop.Product(
                id: product.id, title: product.displayName, detail: product.description,
                symbol: product.subscription == nil ? "infinity" : "sparkles", price: Self.priceText(product),
                owned: product.id == lifetime && store.ownsLifetime, buying: store.purchasingID == product.id)
        })
    }

    private var left: LedgerUIPilotAllowance.Left? {
        store.allowance.map { allowance in
            LedgerUIPilotAllowance.Left(
                title: allowance.isPro ? String(localized: "订阅额度") : String(localized: "试用额度"), share: allowance.remaining,
                resets: String(localized: "\(allowance.resetsAt.formatted(date: .abbreviated, time: .omitted)) 重置"))
        }
    }

    /// 「¥12/月」: the price with its period; a 买断's is the price alone.
    static func priceText(_ product: Product) -> String {
        guard let period = product.subscription?.subscriptionPeriod else { return product.displayPrice }
        let unit = switch period.unit {
        case .day: String(localized: "天")
        case .week: String(localized: "周")
        case .month: String(localized: "月")
        case .year: String(localized: "年")
        @unknown default: ""
        }
        return period.value == 1 ? "\(product.displayPrice)/\(unit)" : "\(product.displayPrice)/\(period.value)\(unit)"
    }
}

extension LedgerAssistantAccess {
    /// The status card's headline.
    var statusTitle: String {
        switch self {
        case .checking: String(localized: "正在确认购买状态")
        case .locked: String(localized: "Pilot 未解锁")
        case .trial: String(localized: "试用中")
        case .lifetime: String(localized: "已买断")
        case .subscribed: String(localized: "已订阅")
        }
    }

    /// What the state means, under the headline.
    var statusDetail: String {
        switch self {
        case .checking: String(localized: "稍等一下。")
        case .locked:
            LedgerBuiltinModel.isAvailable
                ? String(localized: "试用额度已用完。买断或订阅后继续使用 Pilot；其它功能一直免费。")
                : String(localized: "买断或订阅后使用 Pilot 和自己的 API Key；其它功能一直免费。")
        case let .trial(remaining):
            remaining.map { String(localized: "内置模型还剩 \(Int(($0 * 100).rounded()))% 的试用额度。自己的 API Key 需要买断或订阅。") }
                ?? String(localized: "可以试用内置模型。自己的 API Key 需要买断或订阅。")
        case .lifetime: String(localized: "Pilot 和自己的 API Key 已解锁，永久有效。")
        case let .subscribed(expires):
            expires.map { String(localized: "订阅至 \($0.formatted(date: .abbreviated, time: .omitted))。Pilot、自己的 API Key 和每月内置模型额度已解锁。") }
                ?? String(localized: "Pilot、自己的 API Key 和每月内置模型额度已解锁。")
        }
    }

    /// The short line on 更多 and in settings.
    var shortStatus: String {
        switch self {
        case .checking: String(localized: "正在确认…")
        case .locked: String(localized: "未解锁")
        case let .trial(remaining):
            remaining.map { String(localized: "试用中 · 剩余 \(Int(($0 * 100).rounded()))%") } ?? String(localized: "试用中")
        case .lifetime: String(localized: "已买断")
        case let .subscribed(expires):
            expires.map { String(localized: "订阅至 \($0.formatted(date: .abbreviated, time: .omitted))") } ?? String(localized: "已订阅")
        }
    }

    var pillText: String {
        switch self {
        case .checking: String(localized: "确认中")
        case .locked: String(localized: "未解锁")
        case .trial: String(localized: "试用")
        case .lifetime, .subscribed: String(localized: "已解锁")
        }
    }
}

#endif
