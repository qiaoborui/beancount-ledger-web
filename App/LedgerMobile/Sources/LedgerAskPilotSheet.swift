import SwiftUI

/// One sentence for Pilot, with examples to start from. The page behind it
/// says what the sentence is about.
struct LedgerAskPilotSheet<Emblem: View>: View {
    let title: String
    let caption: String
    let prompt: String
    let examples: [(icon: String, text: String)]
    /// Prefixes the accessibility identifiers.
    let identifier: String
    let onSend: (String) -> Void
    @ViewBuilder let emblem: Emblem

    @Environment(\.dismiss) private var dismiss
    @State private var request = ""

    private var isEmpty: Bool { request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 14) {
                        emblem
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title)
                                .balancedFont(size: LedgerType.title, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                                .lineLimit(2)
                            Text(caption)
                                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    .padding(.top, 8)

                    TextField(prompt, text: $request, axis: .vertical)
                        .balancedFont(size: LedgerType.body)
                        .lineLimit(3...6)
                        .padding(14)
                        .background(LedgerCardPalette.surface, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
                        .padding(.top, 18)
                        .accessibilityIdentifier("\(identifier)-request")

                    LedgerCardLabel(text: String(localized: "试试这些"))
                    LedgerCard {
                        ForEach(examples, id: \.text) { example in
                            Button {
                                LedgerFeedback.selection()
                                request = example.text
                            } label: {
                                LedgerCardRow(systemImage: example.icon, title: example.text) {}
                            }
                            .buttonStyle(LedgerCardPressStyle())
                        }
                    }
                    .accessibilityIdentifier("\(identifier)-examples")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(BalancedPalette.page)
            .tint(BalancedPalette.fill)
            .safeAreaInset(edge: .bottom) {
                Button { onSend(request) } label: { CategoryCapsuleLabel(text: String(localized: "交给 Pilot"), wide: true) }
                    .buttonStyle(.plain)
                    .disabled(isEmpty)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(BalancedPalette.page)
                    .accessibilityIdentifier("\(identifier)-send")
            }
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents([.fraction(0.7), .large])
        .presentationDragIndicator(.visible)
    }
}

/// 问 Pilot about what a page shows, then Pilot with the question.
struct LedgerPilotSubjectSheet: View {
    @EnvironmentObject private var session: LedgerSession
    let subject: LedgerPilotSubject
    /// Closes the sheet; a page in a cover also saves and closes here.
    let onLeave: () -> Void

    var body: some View {
        LedgerAskPilotSheet(title: subject.title, caption: subject.caption, prompt: String(localized: "想问什么，或者想怎么改？"),
                            examples: subject.examples, identifier: "ask-pilot", onSend: { request in
            let question = subject.question(request, amounts: session.amountsVisible)
            onLeave()
            session.askAgentAfterDismissal(question)
        }) {
            CategoryIconCircle(systemImage: subject.systemImage)
        }
    }
}

extension View {
    func ledgerAskPilot(isPresented: Binding<Bool>, about subject: LedgerPilotSubject,
                        onLeave: @escaping () -> Void = {}) -> some View {
        sheet(isPresented: isPresented) {
            LedgerPilotSubjectSheet(subject: subject) {
                isPresented.wrappedValue = false
                onLeave()
            }
            .ledgerPrivacyProtectedSheet()
        }
    }
}

extension LedgerSession {
    /// Asks Pilot once the sheet the question came from is gone.
    func askAgentAfterDismissal(_ question: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            askAgent(question)
        }
    }
}

/// The 问 Pilot row a detail page ends its content with.
struct LedgerAskPilotRow: View {
    let title: String
    let action: () -> Void

    var body: some View {
        LedgerCard {
            Button {
                LedgerFeedback.light()
                action()
            } label: { LedgerCardRow(systemImage: "sparkles", title: title) }
                .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
                .accessibilityIdentifier("ask-pilot")
        }
    }
}
