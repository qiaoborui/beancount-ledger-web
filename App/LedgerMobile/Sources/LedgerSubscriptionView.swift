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
        VStack(alignment: .leading, spacing: 0) {
            if let error = store.error {
                StatusBanner(message: error) { store.error = nil }.padding(.top, 12)
            }
            LedgerCardLabel(text: String(localized: "内置模型"))
            LedgerCard(padding: 14) {
                allowanceRow
                HStack(spacing: 8) {
                    Text("安装标识").balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                    Spacer(minLength: 8)
                    Text(verbatim: LedgerBuiltinModel.deviceID()).balancedMono(size: 11)
                        .foregroundStyle(BalancedPalette.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(LedgerCardPalette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.top, 10)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("subscription-install-id")
                Text("由 DeepSeek 提供，不用填 API Key。对话经 App 的服务转发给 DeepSeek，服务只记录用量，不保存对话内容。")
                    .subscriptionNote()
            }
            LedgerCardLabel(text: String(localized: "订阅"))
            LedgerCard(padding: 12) {
                subscriptionContent
                Button { Task { await store.restore() } } label: {
                    Text("恢复购买").balancedFont(size: 14, weight: .medium).foregroundStyle(BalancedPalette.ink)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(LedgerCardPalette.well, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(store.loading)
                .padding(.top, 8)
                .accessibilityIdentifier("subscription-restore")
                VStack(alignment: .leading, spacing: 6) {
                    Text("订阅提高每月的内置模型额度。到期前 24 小时内自动续期并从 Apple 账户扣款，可随时在 App Store 账户设置里取消。也可以在上面换成自己的服务商和 API Key，不用订阅。")
                    HStack(spacing: 12) {
                        Link("使用条款", destination: Self.termsURL)
                        Link("隐私政策", destination: Self.privacyURL)
                    }
                    .foregroundStyle(BalancedPalette.ink)
                }
                .balancedFont(size: 12)
                .foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task {
            await store.loadProducts()
            await store.refreshAllowance()
        }
    }

    @ViewBuilder
    private var subscriptionContent: some View {
        if store.isSubscribed {
            HStack(spacing: 12) {
                LedgerIconWell(systemImage: "checkmark.seal.fill")
                Group {
                    if let expires = store.expiresAt, expires < .distantFuture {
                        Text("已订阅，\(expires.formatted(date: .abbreviated, time: .omitted)) 自动续期")
                    } else {
                        Text("已订阅")
                    }
                }
                .balancedFont(size: 15, weight: .medium).foregroundStyle(BalancedPalette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("管理") {
                    Task {
                        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
                        try? await AppStore.showManageSubscriptions(in: scene)
                    }
                }
                .balancedFont(size: 13, weight: .medium)
                .foregroundStyle(BalancedPalette.ink)
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(LedgerCardPalette.well, in: Capsule())
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)
        } else if store.products.isEmpty, store.productsLoaded {
            HStack(alignment: .top, spacing: 12) {
                Text("暂时没有可订阅的商品。网络不通，或商品还没在 App Store 上架时会这样，请稍后重试。")
                    .balancedFont(size: 12.5).foregroundStyle(BalancedPalette.meta)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("重试") { Task { await store.retryProducts() } }
                    .balancedFont(size: 13, weight: .medium)
                    .foregroundStyle(BalancedPalette.ink)
                    .padding(.horizontal, 12).frame(minHeight: 32)
                    .background(LedgerCardPalette.well, in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("subscription-retry")
            }
            .padding(6)
        } else if store.products.isEmpty {
            ProgressView().frame(maxWidth: .infinity, minHeight: 44)
        } else {
            ForEach(store.products, id: \.id) { product in
                Button { Task { await store.purchase(product) } } label: {
                    LedgerCardRow(systemImage: "sparkles", title: product.displayName, detail: product.description) {
                        Text(Self.priceText(product)).balancedFont(size: 13, weight: .semibold)
                            .foregroundStyle(BalancedPalette.page)
                            .padding(.horizontal, 12).frame(minHeight: 30)
                            .background(BalancedPalette.ink, in: Capsule())
                    }
                }
                .buttonStyle(LedgerCardPressStyle())
                .disabled(store.loading)
                .accessibilityIdentifier("subscription-buy-\(product.id)")
            }
        }
    }

    @ViewBuilder
    private var allowanceRow: some View {
        if let allowance = store.allowance {
            let low = allowance.remaining < 0.1
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(allowance.isPro ? String(localized: "订阅额度") : String(localized: "免费额度"))
                        .balancedFont(size: 15, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    Spacer(minLength: 8)
                    Text("剩余 \(Int((allowance.remaining * 100).rounded()))%")
                        .balancedFont(size: 15, weight: .semibold)
                        .foregroundStyle(low ? BalancedPalette.expense : BalancedPalette.ink)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(LedgerCardPalette.well)
                        Capsule().fill(low ? BalancedPalette.expense : BalancedPalette.ink)
                            .frame(width: max(8, proxy.size.width * min(max(allowance.remaining, 0), 1)))
                    }
                }
                .frame(height: 8)
                Text("\(allowance.resetsAt.formatted(date: .abbreviated, time: .omitted)) 重置")
                    .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("subscription-allowance")
        } else {
            HStack {
                Text("额度").balancedFont(size: 15, weight: .medium).foregroundStyle(BalancedPalette.ink)
                Spacer()
                Text("读取中…").balancedFont(size: 13).foregroundStyle(BalancedPalette.meta)
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 32)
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
@MainActor private extension Text {
    func subscriptionNote() -> some View {
        balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
