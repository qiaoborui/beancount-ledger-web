import SwiftUI

/// The round shapes the conversation pages use among Liquid Glass: the
/// question bubble, the cards in a conversation, and the wells inside them.
/// The rest of the app keeps the 3pt Balanced corners.
enum LedgerRound {
    /// A question bubble.
    static let bubble: CGFloat = 20
    /// A card in the conversation: a choice, a change, a form.
    static let card: CGFloat = 22
    /// A well inside a card, or a notice on its own.
    static let inset: CGFloat = 16
    /// A symbol's ground, a code or diff band inside a card.
    static let small: CGFloat = 10
}

extension View {
    /// A card in the conversation: the sunken fill with 22pt continuous
    /// corners. It is paper, not glass, so a long card stays readable.
    func ledgerCard(padding: CGFloat = 0) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
    }
}

/// The options of an `ask_user` card: each one a capsule on the card. One
/// tap answers a single choice; several are ticked, then sent together.
struct LedgerAskCard: View {
    let ask: LedgerAgentAsk
    @Binding var picked: Set<String>
    var identifier = "ledger-ask-choice"
    var disabled = false
    let onAnswer: (String) -> Void

    var body: some View {
        LedgerSetupCardHost(card: LedgerUISetupCard(items: ask.options.map { option in
            LedgerUISetupItem("option-\(option)", LedgerUISetupAnswer(id: identifier, title: option, ticked: ask.allowsMultiple ? picked.contains(option) : nil,
                                                                      tap: LedgerUIFormAction {
                if ask.allowsMultiple { picked.formSymmetricDifference([option]) } else { onAnswer(option) }
            }))
        } + [foot], spacing: 6))
        .disabled(disabled)
    }

    private var foot: LedgerUISetupItem {
        LedgerUISetupItem("foot", LedgerUISetupFoot(
            hint: ask.allowsMultiple ? String(localized: "可多选；也可以直接在下面输入") : String(localized: "也可以直接在下面输入"),
            buttons: ask.allowsMultiple ? [
                .init(id: "\(identifier)-send", title: String(localized: "发送"), variant: .primary, held: picked.isEmpty,
                      tap: LedgerUIFormAction { _ in onAnswer(ask.answer(picked)) }),
            ] : []))
    }
}

/// A conversation's input bar on the pages that have no attachments or
/// model chip (first-run setup): one glass capsule with the field and the
/// solid send circle, which turns into stop while an answer runs.
struct LedgerChatInputBar: View {
    @Binding var text: String
    let placeholder: String
    var focused: FocusState<Bool>.Binding
    var isRunning = false
    var canSend: Bool
    let onSend: () -> Void
    var onStop: () -> Void = {}

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField(text: $text, prompt: Text(placeholder).foregroundStyle(BalancedPalette.meta), axis: .vertical) {
                Text(placeholder)
            }
            .balancedFont(size: LedgerType.body)
            .lineLimit(1...5)
            .focused(focused)
            .submitLabel(.send)
            .onSubmit { if canSend { onSend() } }
            .padding(.vertical, 11)
            Button {
                if isRunning { onStop() } else if canSend { onSend() }
            } label: {
                Image(systemName: isRunning ? "stop.fill" : "arrow.up")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(BalancedPalette.onFill)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(BalancedPalette.fill))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!isRunning && !canSend)
            .opacity(!isRunning && !canSend ? 0.32 : 1)
            .accessibilityLabel(isRunning ? "停止" : "发送")
            .accessibilityIdentifier("ai-onboarding-send")
        }
        .padding(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 5))
        .modifier(LedgerChatInputGlass())
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .padding(.top, 4)
    }
}

/// Glass for the input capsule on iOS 26; the sunken well with a hairline
/// before it. The corner is half the one-line height, so a single line is a
/// capsule and a longer draft keeps the same curve.
private struct LedgerChatInputGlass: ViewModifier {
    private static let shape = RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous)

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Self.shape)
        } else {
            content
                .background(Self.shape.fill(BalancedPalette.sunken))
                .overlay(Self.shape.stroke(BalancedPalette.rule, lineWidth: 1))
        }
    }
}
