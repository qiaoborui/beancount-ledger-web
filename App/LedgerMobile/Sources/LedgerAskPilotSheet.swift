import SwiftUI

/// One sentence for Pilot, with examples to start from. The page behind it
/// says what the sentence is about.
struct LedgerAskPilotSheet: View {
    let title: String
    let caption: String
    let prompt: String
    let examples: [(icon: String, text: String)]
    /// Prefixes the accessibility identifiers.
    let identifier: String
    let onSend: (String) -> Void
    let emblem: LedgerUIPilotEmblem

    @Environment(\.dismiss) private var dismiss
    @State private var request = ""

    private var isEmpty: Bool { request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            LedgerUICardFormPage(margin: 20, top: 8, bottom: 16, parts: parts, dock: LedgerUICardDock(
                id: "\(identifier)-send", title: String(localized: "交给 Pilot"), enabled: !isEmpty, tap: LedgerUIFormAction { onSend(request) }))
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents([.fraction(0.7), .large])
        .presentationDragIndicator(.visible)
    }

    private var parts: [LedgerUICardPart] {
        [
            .content(id: "heading", LedgerUIPilotHeading(emblem: emblem, title: title, caption: caption)),
            .content(id: "request", LedgerUIWritingBox(id: "\(identifier)-request", placeholder: prompt, text: request,
                                                       change: LedgerUIFormAction { request = $0 }), gap: 18),
            .label(String(localized: "试试这些")),
            .card(id: "examples", examples.enumerated().map { index, example in
                .entry(LedgerUICardEntry(id: "\(identifier)-example-\(index)", symbol: example.icon, title: example.text, tap: LedgerUIFormAction {
                    LedgerFeedback.selection()
                    request = example.text
                }))
            }),
        ]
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
        }, emblem: .symbol(subject.systemImage))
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
