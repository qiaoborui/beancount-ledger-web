#if os(iOS)
import SwiftUI

/// Asked once per recipient before the first question goes to a model: what
/// leaves the device, who receives it, and that the ledger itself stays here
/// (App Review 5.1.2(i)). Pilot and AI 开账 show it where the conversation
/// would be; agreeing makes `LedgerAgentSettings.isReady` true, which starts
/// whatever was waiting.
struct LedgerAIConsentView: View {
    @ObservedObject private var settings = LedgerAgentSettings.shared
    /// Opens 模型与密钥, to pick another recipient instead.
    let onChangeModel: () -> Void
    /// Leaves without AI, where the page offers that (AI 开账's form wizard).
    var onDecline: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(BalancedPalette.secondary)
                    .accessibilityHidden(true)
                Text(LedgerAIConsentCopy.title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
            }
            Text({ () -> AttributedString in
                let line = LedgerAIConsentCopy.recipientLine(settings.consentRecipient)
                return (try? AttributedString(markdown: line)) ?? AttributedString(line)
            }())
                .balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(LedgerAIConsentCopy.points(builtin: settings.usesBuiltinService), id: \.symbol) { point($0.symbol, $0.text) }
            }
            Link("隐私政策", destination: LedgerAIConsentView.privacyURL)
                .balancedFont(size: LedgerType.note)
            Button("同意并继续") { settings.grantAIConsent() }
                .buttonStyle(.balanced(.primary))
                .accessibilityIdentifier("ai-consent-agree")
            HStack(spacing: 0) {
                Button("换一个模型服务", action: onChangeModel).buttonStyle(.balanced(.quiet))
                if let onDecline {
                    Button("不用 AI", action: onDecline).buttonStyle(.balanced(.quiet))
                        .accessibilityIdentifier("ai-consent-decline")
                }
            }
        }
        .ledgerCard(padding: 14)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-consent")
    }

    static let privacyURL = URL(string: "https://github.com/qiaoborui/beancount-ledger-web/blob/main/docs/privacy-ios.md")!

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(BalancedPalette.meta).frame(width: 18)
                .accessibilityHidden(true)
            Text(text).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
/// What the consent says, shared by the SwiftUI card (AI 开账) and the
/// assistant's UIKit page (`LedgerAgentConsentPage`), so the two never differ.
enum LedgerAIConsentCopy {
    static var title: String { String(localized: "开始前，确认一下数据去向") }

    /// Markdown: the recipient in bold.
    static func recipientLine(_ recipient: String) -> String {
        String(localized: "对话会发给 **\(recipient)** 来生成回答。")
    }

    static func points(builtin: Bool) -> [(symbol: String, text: String)] {
        [
            ("arrow.up.circle", String(localized: "发送：你的问题，Pilot 为回答而查到的账本片段（金额、账户、交易），以及你附上的文件。")),
            ("iphone", String(localized: "不发送：整本账本。账本只存放在这台设备上，Pilot 按需查询。")),
            ("key", builtin
                ? String(localized: "转发服务只记录用量，不保存对话内容。")
                : String(localized: "使用你自己的 API Key，费用和数据处理遵循该服务的条款。")),
            ("arrow.uturn.backward", String(localized: "可以随时在 Pilot 设置 → 数据授权 里撤回。")),
        ]
    }
}
#endif
