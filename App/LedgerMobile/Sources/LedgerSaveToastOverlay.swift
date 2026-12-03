import SwiftUI

/// The confirmation for a saved change: a banner at the top of the shell that
/// drops in and dismisses itself. It replaces the in-app Dynamic Island card;
/// `StatusBanner` is the one status surface for both failures and saves.
/// It takes no touches: it briefly covers the header, and a save must never
/// swallow a tap meant for the toolbar under it.
struct LedgerSaveToastOverlay: View {
    @State private var message: String?
    @State private var dismissTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if let message {
                StatusBanner(message: message, style: .confirmed)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .accessibilityIdentifier("ledger-save-toast")
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: message)
        .onAppear { LedgerSaveNotices.handler = { show($0) } }
        .onDisappear { LedgerSaveNotices.handler = nil }
    }

    private func show(_ text: String) {
        message = text
        dismissTask?.cancel()
        dismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            clear()
        }
    }

    private func clear() {
        dismissTask?.cancel()
        dismissTask = nil
        message = nil
    }
}
