import SwiftUI

/// Waiting for a page's content: three bars, like the ones the charts draw,
/// rising in turn. It stays away for the first moment, since most reads end
/// sooner and a mark that flashes by looks slower than none. A button at work
/// keeps the system's spinner.
struct LedgerLoadingView: View {
    enum Layout { case row, page }

    let title: String
    var layout: Layout = .row
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        Group {
            switch layout {
            case .row:
                HStack(spacing: LedgerSpace.medium) {
                    bars(height: 14)
                    label
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
            case .page:
                VStack(spacing: LedgerSpace.medium) {
                    bars(height: 24)
                    label
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .opacity(shown ? 1 : 0)
        .task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { shown = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var label: some View {
        Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
    }

    private func bars(height: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moves)) { context in
            let time = moves ? context.date.timeIntervalSinceReferenceDate : 0
            HStack(alignment: .bottom, spacing: height / 7) {
                ForEach(0..<3, id: \.self) { index in
                    let rise = moves ? (1 + sin(time * 5 - Double(index) * 0.9)) / 2 : [0.45, 1, 0.7][index]
                    Capsule().fill(BalancedPalette.ink.opacity(0.25 + 0.55 * rise))
                        .frame(width: height / 5, height: height * (0.35 + 0.65 * rise))
                }
            }
            .frame(height: height, alignment: .bottom)
        }
    }

    private var moves: Bool { shown && !reduceMotion && LedgerMotion.allowsAmbientMotion }
}
