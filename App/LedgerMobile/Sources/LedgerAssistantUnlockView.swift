#if os(iOS)
import StoreKit
import SwiftUI

/// BeanPilot 助手 — the one page that sells the assistant, the only thing the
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
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let error = store.error {
                    StatusBanner(message: error) { store.error = nil }.padding(.top, 8)
                }
                statusCard.padding(.top, 6)
                LedgerCardLabel(text: String(localized: "包含什么"))
                plansCard
                LedgerCardLabel(text: String(localized: "购买"))
                purchaseCard
                if LedgerBuiltinModel.isAvailable {
                    LedgerCardLabel(text: String(localized: "内置模型额度"))
                    allowanceCard
                }
                legalNote
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .font(.subheadline)
        .navigationTitle("BeanPilot 助手")
        .terminalNativeChrome()
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("assistant-unlock-page")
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

    // MARK: Status

    private var statusCard: some View {
        let access = store.access
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                LedgerIconWell(systemImage: access.isPaid ? "checkmark.seal.fill" : "sparkles", size: 44, inverted: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(access.statusTitle).balancedFont(size: 17, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                    if !dynamicTypeSize.isAccessibilitySize {
                        Text(access.statusDetail).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !dynamicTypeSize.isAccessibilitySize { LedgerStatusPill(text: access.pillText, on: access.isPaid) }
            }
            if dynamicTypeSize.isAccessibilitySize {
                Text(access.statusDetail).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                    .fixedSize(horizontal: false, vertical: true)
                LedgerStatusPill(text: access.pillText, on: access.isPaid)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ledgerCardSurface(cornerRadius: 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("assistant-status")
    }

    // MARK: Plans

    private var plansCard: some View {
        let access = store.access
        let builtin = LedgerBuiltinModel.isAvailable
        return LedgerCard(padding: 14) {
            VStack(alignment: .leading, spacing: 16) {
                plan(String(localized: "免费"), tag: String(localized: "永久"), current: !access.isPaid, lines: [
                    String(localized: "记账、报表、导入、分类、账户、同步等全部功能，永远免费"),
                ] + (builtin ? [String(localized: "助手试用：少量内置模型额度，用完为止")] : []))
                plan(String(localized: "买断"), tag: String(localized: "一次付费"), current: access == .lifetime, lines: [
                    String(localized: "解锁 AI 助手"),
                    String(localized: "可以用自己的 API Key，自选服务商和模型"),
                ])
                plan(String(localized: "订阅"), tag: String(localized: "月付或年付"), current: { if case .subscribed = access { true } else { false } }(), lines: [
                    String(localized: "解锁 AI 助手，也可以用自己的 API Key"),
                ] + (builtin ? [String(localized: "每月更多的内置模型额度（DeepSeek），不用填 Key")] : [])
                    + [String(localized: "订阅用户不用再买断")])
            }
        }
    }

    private func plan(_ title: String, tag: String, current: Bool, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).balancedFont(size: 15, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                Text(tag).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                Spacer(minLength: 4)
                if current { LedgerStatusPill(text: String(localized: "当前"), on: true) }
            }
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(BalancedPalette.income)
                        .accessibilityHidden(true)
                    Text(line).balancedFont(size: 13).foregroundStyle(BalancedPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: Purchase

    private var purchaseCard: some View {
        LedgerCard(padding: 12) {
            productsContent
            Button { Task { await store.restore() } } label: {
                Group {
                    if store.restoring {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在恢复…")
                        }
                    } else {
                        Text("恢复购买")
                    }
                }
                .balancedFont(size: 14, weight: .medium).foregroundStyle(BalancedPalette.ink)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(LedgerCardPalette.well, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(store.loading)
            .padding(.top, 8)
            .accessibilityIdentifier("assistant-restore")
            Button {
                Task {
                    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
                    try? await AppStore.showManageSubscriptions(in: scene)
                }
            } label: {
                Text("管理订阅").balancedFont(size: 14, weight: .medium).foregroundStyle(BalancedPalette.ink)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(LedgerCardPalette.well, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
            .accessibilityIdentifier("assistant-manage")
        }
    }

    @ViewBuilder
    private var productsContent: some View {
        if store.products.isEmpty, store.productsLoaded {
            VStack(alignment: .leading, spacing: 10) {
                Text(store.productsError ?? String(localized: "暂时没有可购买的商品。网络不通，或商品还没在 App Store 上架时会这样，请稍后重试。"))
                    .balancedFont(size: 12.5).foregroundStyle(BalancedPalette.meta)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("assistant-products-error")
                Button { Task { await store.retryProducts() } } label: {
                    Text("重试").balancedFont(size: 14, weight: .medium).foregroundStyle(BalancedPalette.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(LedgerCardPalette.well, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("assistant-retry")
            }
            .padding(6)
        } else if store.products.isEmpty {
            ProgressView().frame(maxWidth: .infinity, minHeight: 44)
        } else {
            ForEach(store.products.filter { !(store.isSubscribed && $0.id == LedgerAssistantAccess.lifetimeProductID) }, id: \.id) { product in
                productRow(product)
            }
        }
    }

    @ViewBuilder
    private func productRow(_ product: Product) -> some View {
        let owned = product.id == LedgerAssistantAccess.lifetimeProductID && store.ownsLifetime
        Button { Task { await store.purchase(product) } } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        productTitle(product)
                        productTrailing(product, owned: owned)
                    }
                } else {
                    HStack(spacing: 12) {
                        LedgerIconWell(systemImage: product.subscription == nil ? "infinity" : "sparkles")
                        productTitle(product)
                        productTrailing(product, owned: owned)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(LedgerCardPressStyle())
        .disabled(store.loading || owned)
        .accessibilityIdentifier("assistant-buy-\(product.id)")
    }

    private func productTitle(_ product: Product) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(product.displayName).balancedFont(size: 15, weight: .medium).foregroundStyle(BalancedPalette.ink)
            Text(product.description).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func productTrailing(_ product: Product, owned: Bool) -> some View {
        if owned {
            LedgerStatusPill(text: String(localized: "已买断"), on: true)
        } else if store.purchasingID == product.id {
            ProgressView().frame(minWidth: 44, minHeight: 32)
                .accessibilityIdentifier("assistant-purchasing-\(product.id)")
        } else {
            Text(Self.priceText(product)).balancedFont(size: 13, weight: .semibold)
                .foregroundStyle(BalancedPalette.page)
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(BalancedPalette.ink, in: Capsule())
        }
    }

    // MARK: Allowance

    private var allowanceCard: some View {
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
            .accessibilityIdentifier("assistant-install-id")
            Text("内置模型由 DeepSeek 提供，不用填 API Key。对话经 App 的服务转发给 DeepSeek，服务只记录用量，不保存对话内容。")
                .balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var allowanceRow: some View {
        if let allowance = store.allowance {
            let low = allowance.remaining < 0.1
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(allowance.isPro ? String(localized: "订阅额度") : String(localized: "试用额度"))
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
            .accessibilityIdentifier("assistant-allowance")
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

    // MARK: Terms

    private var legalNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("订阅按月或按年自动续期：到期前 24 小时内从 Apple 账户扣款，可随时在 App Store 账户设置里取消。买断只付一次，之后一直可以使用助手和自己的 API Key。除助手外，App 的所有功能永远免费，不受购买影响。")
            HStack(spacing: 16) {
                Link("使用条款", destination: Self.termsURL).accessibilityIdentifier("assistant-terms")
                Link("隐私政策", destination: Self.privacyURL).accessibilityIdentifier("assistant-privacy")
            }
            .foregroundStyle(BalancedPalette.ink)
            .frame(minHeight: 44, alignment: .leading)
        }
        .balancedFont(size: 12)
        .foregroundStyle(BalancedPalette.meta)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 6).padding(.top, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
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
        case .locked: String(localized: "助手未解锁")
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
                ? String(localized: "试用额度已用完。买断或订阅后继续使用助手；其它功能一直免费。")
                : String(localized: "买断或订阅后使用助手和自己的 API Key；其它功能一直免费。")
        case let .trial(remaining):
            remaining.map { String(localized: "内置模型还剩 \(Int(($0 * 100).rounded()))% 的试用额度。自己的 API Key 需要买断或订阅。") }
                ?? String(localized: "可以试用内置模型。自己的 API Key 需要买断或订阅。")
        case .lifetime: String(localized: "助手和自己的 API Key 已解锁，永久有效。")
        case let .subscribed(expires):
            expires.map { String(localized: "订阅至 \($0.formatted(date: .abbreviated, time: .omitted))。助手、自己的 API Key 和每月内置模型额度已解锁。") }
                ?? String(localized: "助手、自己的 API Key 和每月内置模型额度已解锁。")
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

/// The page's entrance in 更多 (`prominent`, a card of its own like 设置) and
/// in the assistant's settings (a row in a card). It always shows where the
/// purchase stands, so the assistant's one price is never hidden away.
struct LedgerAssistantEntryLink: View {
    var prominent = false
    @ObservedObject private var store = LedgerAssistantStore.shared

    var body: some View {
        // The purchase is switched off: no entrance to it anywhere.
        if LedgerAssistantAccess.purchasesEnabled { link }
    }

    private var link: some View {
        NavigationLink { LedgerAssistantUnlockView() } label: {
            if prominent {
                HStack(spacing: 14) {
                    LedgerIconWell(systemImage: "sparkles", size: 52, inverted: true)
                    label
                    LedgerCardChevron()
                }
                .padding(16)
                .ledgerCardSurface(cornerRadius: 24)
                .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            } else {
                LedgerCard {
                    LedgerCardRow(systemImage: "sparkles", title: String(localized: "BeanPilot 助手"), detail: store.access.shortStatus)
                }
            }
        }
        .buttonStyle(LedgerCardPressStyle(cornerRadius: 24, pressedFill: LedgerCardPalette.pressed.opacity(0.5)))
        .navigationLinkIndicatorVisibility(.hidden)
        .task { await store.refreshAllowanceIfStale() }
        .accessibilityIdentifier("assistant-entry")
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("BeanPilot 助手").balancedFont(size: 17, weight: .semibold).foregroundStyle(BalancedPalette.ink)
            Text(store.access.shortStatus).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The assistant's page while it is locked: what is locked and why, and the
/// way to the purchase page. Shown in place of the chat, so nothing the user
/// typed or saved is lost; an own key already saved stays where it is.
struct LedgerAssistantLockedView: View {
    @ObservedObject private var settings = LedgerAgentSettings.shared
    let onUnlock: () -> Void

    private var message: String {
        switch settings.access {
        case .trial:
            String(localized: "自己的 API Key 需要买断或订阅。你也可以改用内置模型，用试用额度继续。")
        default:
            LedgerBuiltinModel.isAvailable
                ? String(localized: "试用额度已用完。买断或订阅后继续使用助手，也可以用自己的 API Key。")
                : String(localized: "买断或订阅后使用助手，也可以用自己的 API Key。")
        }
    }

    /// A trial user who picked their own key can go back to the built-in model.
    private var offersBuiltin: Bool {
        if case .trial = settings.access, settings.catalog.provider(LedgerBuiltinModel.provider) != nil { return true }
        return false
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LedgerIconWell(systemImage: "lock.open", size: 52, inverted: true).padding(.top, 28)
                Text("解锁 BeanPilot 助手").balancedFont(size: 24, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                    .padding(.top, 16)
                Text(message).balancedFont(size: 15).foregroundStyle(BalancedPalette.secondary).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                    .accessibilityIdentifier("ledger-agent-locked-message")
                LedgerCard(padding: 14) {
                    lockedLine("checkmark.circle", String(localized: "记账、报表、导入、分类、账户和同步一直免费"))
                    lockedLine("sparkles", String(localized: "买断：解锁助手和自己的 API Key"))
                    lockedLine("arrow.triangle.2.circlepath", String(localized: "订阅：再加每月内置模型额度"))
                }
                .padding(.top, 22)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                Button("查看购买方案", action: onUnlock)
                    .buttonStyle(.balanced(.primary))
                    .accessibilityIdentifier("ledger-agent-unlock")
                if offersBuiltin {
                    Button("改用内置模型试用") { settings.select(provider: LedgerBuiltinModel.provider) }
                        .buttonStyle(.balanced(.quiet))
                        .accessibilityIdentifier("ledger-agent-use-builtin")
                }
            }
            .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
            .ledgerGlassDock()
        }
        .accessibilityIdentifier("ledger-agent-locked")
    }

    private func lockedLine(_ systemImage: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage).font(.system(size: 13)).foregroundStyle(BalancedPalette.ink)
                .frame(width: 20).accessibilityHidden(true)
            Text(text).balancedFont(size: 13).foregroundStyle(BalancedPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
    }
}
#endif
