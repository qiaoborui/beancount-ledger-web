import SwiftUI

// Card surfaces for settings-like pages (更多, Pilot 设置): rows are grouped on a
// rounded `sunken` card with hairlines between them, each led by its symbol.

/// The card tones: a sunken card with no shadow, in both appearances. Wells
/// and segment tracks sit one step darker than the card.
enum LedgerCardPalette {
    static let surface = BalancedPalette.sunken
    static let well = Color(uiColor: .ledgerThemed(.selected))
    static let pressed = well
}

extension View {
    /// A card's ground: `LedgerCardPalette.surface`.
    func ledgerCardSurface(cornerRadius: CGFloat) -> some View {
        modifier(LedgerCardSurfaceModifier(cornerRadius: cornerRadius))
    }
}

private struct LedgerCardSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content.background(LedgerCardPalette.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// A rounded group of rows on the page.
struct LedgerCard<Content: View>: View {
    var padding: CGFloat = 0
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .ledgerCardSurface(cornerRadius: LedgerRound.card)
            // Each row draws the hairline over itself; the first one's is cut off here.
            .clipShape(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
    }
}

/// The chevron at the end of a row that opens a page.
struct LedgerCardChevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
            .foregroundStyle(BalancedPalette.edge)
            .accessibilityHidden(true)
    }
}

/// A row inside a `LedgerCard`: symbol, title, one line of detail, and
/// whatever ends the row (a value, a switch, a chevron).
struct LedgerCardRow<Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let systemImage: String?
    let title: String
    var detail: String? = nil
    /// The symbol's column, so rows of one card line their titles up.
    var symbolWidth: CGFloat = 26
    var dimmed = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            if let systemImage, !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(BalancedPalette.ink)
                    .frame(width: symbolWidth)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                if let detail {
                    Text(detail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .opacity(dimmed ? 0.45 : 1)
        .padding(.horizontal, LedgerSpace.card)
        .padding(.vertical, 10)
        .frame(minHeight: detail == nil ? 48 : 56)
        .overlay(alignment: .top) {
            BalancedPalette.rule.frame(height: 0.5).padding(.horizontal, LedgerSpace.card).offset(y: -0.5)
        }
        .contentShape(Rectangle())
    }
}

extension LedgerCardRow where Trailing == LedgerCardChevron {
    /// A row that opens a page.
    init(systemImage: String?, title: String, detail: String? = nil) {
        self.init(systemImage: systemImage, title: title, detail: detail) { LedgerCardChevron() }
    }
}

/// A button style for rows and tiles: a soft fill while pressed, no rule.
struct LedgerCardPressStyle: ButtonStyle {
    var cornerRadius: CGFloat = LedgerRound.inset
    var pressedFill: Color = LedgerCardPalette.pressed

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? pressedFill : .clear,
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
