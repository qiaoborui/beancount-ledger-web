#if os(iOS)
import StoreKit
import SwiftUI

/// 内置模型 — this month's allowance and the subscription that raises it.
/// Shown in 模型与密钥 when the 内置 service is chosen, and when an answer
/// stops because the allowance is spent. App Review (3.1.2) asks for what the
/// subscription gives, its price and period, 恢复购买, and links to the terms
/// and the privacy policy, all on this page.
struct LedgerSubscriptionView: View {
    @ObservedObject private var store = LedgerSubscriptionStore.shared

    static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let privacyURL = URL(string: "https://github.com/qiaoborui/beancount-ledger-web/blob/main/docs/privacy-ios.md")!

    var body: some View {
        Group {
            if let error = store.error {
                Section { StatusBanner(message: error) { store.error = nil } }
            }
            Section {
                allowanceRow
                LabeledContent("安装标识") {
                    Text(verbatim: LedgerBuiltinModel.deviceID()).balancedMono(size: 11).textSelection(.enabled)
                }
                .accessibilityIdentifier("subscription-install-id")
            } header: { Text("内置模型") } footer: {
                Text("由 DeepSeek 提供，不用填 API Key。对话经 App 的服务转发给 DeepSeek，服务只记录用量，不保存对话内容。")
            }
            Section {
                if store.isSubscribed {
                    Label {
                        if let expires = store.expiresAt, expires < .distantFuture {
                            Text("已订阅，\(expires.formatted(date: .abbreviated, time: .omitted)) 自动续期")
                        } else {
                            Text("已订阅")
                        }
                    } icon: { Image(systemName: "checkmark.seal.fill") }
                    Button("管理订阅") {
                        Task {
                            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
                            try? await AppStore.showManageSubscriptions(in: scene)
                        }
                    }
                } else if store.products.isEmpty, store.productsLoaded {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("暂时没有可订阅的商品。网络不通，或商品还没在 App Store 上架时会这样，请稍后重试。")
                            .font(.caption).foregroundStyle(BalancedPalette.meta)
                        Button("重试") { Task { await store.retryProducts() } }
                            .accessibilityIdentifier("subscription-retry")
                    }
                } else if store.products.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    ForEach(store.products, id: \.id) { product in
                        Button { Task { await store.purchase(product) } } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(product.displayName).foregroundStyle(BalancedPalette.ink)
                                    Text(product.description).font(.caption).foregroundStyle(BalancedPalette.meta)
                                }
                                Spacer()
                                Text(Self.priceText(product)).balancedMono(size: 13).foregroundStyle(BalancedPalette.ink)
                            }
                        }
                        .disabled(store.loading)
                        .accessibilityIdentifier("subscription-buy-\(product.id)")
                    }
                }
                Button("恢复购买") { Task { await store.restore() } }
                    .disabled(store.loading)
                    .accessibilityIdentifier("subscription-restore")
            } header: { Text("订阅") } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("订阅提高每月的内置模型额度。到期前 24 小时内自动续期并从 Apple 账户扣款，可随时在 App Store 账户设置里取消。也可以在上面换成自己的服务商和 API Key，不用订阅。")
                    HStack(spacing: 12) {
                        Link("使用条款", destination: Self.termsURL)
                        Link("隐私政策", destination: Self.privacyURL)
                    }
                }
            }
        }
        .task {
            await store.loadProducts()
            await store.refreshAllowance()
        }
    }

    @ViewBuilder
    private var allowanceRow: some View {
        if let allowance = store.allowance {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent(allowance.isPro ? String(localized: "订阅额度") : String(localized: "免费额度")) {
                    Text("剩余 \(Int((allowance.remaining * 100).rounded()))%")
                }
                ProgressView(value: allowance.remaining)
                    .tint(allowance.remaining < 0.1 ? BalancedPalette.expense : BalancedPalette.ink)
                Text("\(allowance.resetsAt.formatted(date: .abbreviated, time: .omitted)) 重置")
                    .font(.caption).foregroundStyle(BalancedPalette.meta)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("subscription-allowance")
        } else {
            LabeledContent("额度") { Text("读取中…").foregroundStyle(BalancedPalette.meta) }
        }
    }

    /// 「¥12/月」: the price with its period.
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
#endif
