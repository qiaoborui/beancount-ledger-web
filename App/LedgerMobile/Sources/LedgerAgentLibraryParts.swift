#if os(iOS)
import SwiftUI

// Shared pieces of the 技能 and 记忆 pages: a quiet note on a `sunken` well,
// a gauge, a leading symbol tile and the hairline between rows. Both pages
// read as rows on the page canvas, never a card per row.

/// What a page is for, in a line or two, on a `sunken` well.
struct LedgerAgentNote: View {
    let systemImage: String
    let text: String
    var tone: Color = BalancedPalette.meta

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(tone)
                .accessibilityHidden(true)
            Text(text)
                .balancedFont(size: 12.5)
                .foregroundStyle(tone)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// A 3pt bar for how much of a limit is used; it turns `expense` near the end.
struct LedgerAgentGauge: View {
    let fraction: Double

    var body: some View {
        let value = min(max(fraction, 0), 1)
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(BalancedPalette.rule)
                Capsule()
                    .fill(value > 0.9 ? BalancedPalette.expense : BalancedPalette.ink)
                    .frame(width: max(value > 0 ? 3 : 0, proxy.size.width * value))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

/// The symbol that leads a row, on a `sunken` tile.
struct LedgerAgentRowTile: View {
    let systemImage: String
    var size: CGFloat = 38
    var dimmed = false
    /// On a `sunken` well already: the tile takes the page's tone instead.
    var onWell = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.43, weight: .regular))
            .foregroundStyle(dimmed ? BalancedPalette.meta : BalancedPalette.ink)
            .frame(width: size, height: size)
            .background(onWell ? BalancedPalette.page : BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A small label capsule: a source, a state.
struct LedgerAgentTag: View {
    let text: String
    var tone: Color = BalancedPalette.secondary

    var body: some View {
        Text(text)
            .balancedFont(size: 10.5, weight: .medium)
            .foregroundStyle(tone)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(BalancedPalette.sunken, in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

/// The page's own text field for searching: the 产物 page's capsule.
struct LedgerAgentSearchField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    var identifier: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(BalancedPalette.meta)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .balancedFont(size: 15)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier(identifier)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(BalancedPalette.meta)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(BalancedPalette.sunken, in: Capsule())
    }
}

extension View {
    /// The hairline under a row, inset past its leading tile. The last row of
    /// a group has none.
    func ledgerAgentRowRule(_ shown: Bool, inset: CGFloat = 50) -> some View {
        overlay(alignment: .bottom) {
            if shown {
                BalancedPalette.rule.frame(height: 0.5).padding(.leading, inset)
            }
        }
    }
}

/// A file size the way a person reads it: 640 B, 2.4 KB.
enum LedgerAgentBytes {
    static func text(_ count: Int) -> String {
        count < 1000 ? "\(count) B" : String(format: "%.1f KB", Double(count) / 1000)
    }
}
#endif
