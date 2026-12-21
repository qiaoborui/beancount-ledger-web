import SwiftUI

// Card surfaces for settings-like pages (更多, Pilot 设置): rows are grouped on a
// rounded `card` and set apart by space, never by a hairline. Each row leads
// with an icon well so the column of icons carries the alignment a rule did.

/// The card tones: white cards with a soft shadow on the light page (as the
/// design has them), the raised dark tone at night. Icon wells and segment
/// tracks sit one step darker than the card.
enum LedgerCardPalette {
    static let surface = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x15 / 255, green: 0x15 / 255, blue: 0x17 / 255, alpha: 1) : .white })
    static let well = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x23 / 255, green: 0x23 / 255, blue: 0x26 / 255, alpha: 1) : UIColor(red: 0xF0 / 255, green: 0xF0 / 255, blue: 0xF1 / 255, alpha: 1) })
    static let pressed = well
}

extension View {
    /// A card's ground: `LedgerCardPalette.surface` with a light-only shadow.
    func ledgerCardSurface(cornerRadius: CGFloat) -> some View {
        modifier(LedgerCardSurfaceModifier(cornerRadius: cornerRadius))
    }
}

private struct LedgerCardSurfaceModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content.background {
            shape.fill(LedgerCardPalette.surface)
                .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.04), radius: 1, y: 1)
                .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.04), radius: 8, y: 4)
        }
    }
}

/// The small heading above a group of cards.
struct LedgerCardLabel: View {
    let text: String
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).balancedFont(size: 12.5, weight: .medium).tracking(0.375)
            Spacer(minLength: 8)
            if let trailing { Text(trailing).balancedFont(size: 12) }
        }
        .foregroundStyle(BalancedPalette.meta)
        .padding(.horizontal, 6)
        .padding(.top, 20)
        .padding(.bottom, 8)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A rounded group of rows on the page.
struct LedgerCard<Content: View>: View {
    var padding: CGFloat = 6
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 2) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .ledgerCardSurface(cornerRadius: 20)
    }
}

/// A rounded square holding a row's symbol.
struct LedgerIconWell: View {
    let systemImage: String
    var size: CGFloat = 34
    var inverted = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.48, weight: .regular))
            .foregroundStyle(inverted ? BalancedPalette.onFill : BalancedPalette.ink)
            .frame(width: size, height: size)
            .background(inverted ? BalancedPalette.fill : LedgerCardPalette.well,
                        in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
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

/// A row inside a `LedgerCard`: icon well, title, one line of detail, and
/// whatever ends the row (a value, a switch, a chevron).
struct LedgerCardRow<Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let systemImage: String?
    let title: String
    var detail: String? = nil
    var dimmed = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            if let systemImage, !dynamicTypeSize.isAccessibilitySize { LedgerIconWell(systemImage: systemImage) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).balancedFont(size: 15, weight: .medium).foregroundStyle(BalancedPalette.ink)
                if let detail {
                    Text(detail).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .opacity(dimmed ? 0.45 : 1)
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
    var cornerRadius: CGFloat = 14
    var pressedFill: Color = LedgerCardPalette.pressed

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? pressedFill : .clear,
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A value shown as a small capsule; `on` tints it with the income green.
struct LedgerStatusPill: View {
    let text: String
    var on = false

    var body: some View {
        Text(text)
            .balancedFont(size: 12)
            .foregroundStyle(on ? BalancedPalette.income : BalancedPalette.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(on ? BalancedPalette.income.opacity(0.14) : LedgerCardPalette.well, in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

/// A full-width segmented choice: the selected segment is filled with ink.
struct LedgerCardSegments<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    var identifier: (Value) -> String? = { _ in nil }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { selection = option }
                } label: {
                    Text(title(option))
                        .balancedFont(size: 13, weight: selected ? .semibold : .regular)
                        .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.meta)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(selected ? BalancedPalette.mark : .clear,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(identifier(option) ?? "")
            }
        }
        .padding(3)
        .background(LedgerCardPalette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// A square entry in a two-column grid: icon well on top, title and detail
/// below, an optional badge at the top right.
struct LedgerCardTile<Badge: View>: View {
    let systemImage: String
    let title: String
    var detail: String? = nil
    var dark = false
    @ViewBuilder var badge: Badge

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Image(systemName: systemImage)
                    .font(.system(size: 16))
                    .foregroundStyle(dark ? Color(white: 0.91) : BalancedPalette.ink)
                    .frame(width: 34, height: 34)
                    .background(dark ? Color(white: 0.14) : LedgerCardPalette.well,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                badge
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).balancedFont(size: 15, weight: .semibold)
                    .foregroundStyle(dark ? Color(white: 0.91) : BalancedPalette.ink)
                if let detail {
                    Text(detail).balancedFont(size: 12)
                        .foregroundStyle(dark ? Color(white: 0.56) : BalancedPalette.meta)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .modifier(LedgerTileGround(dark: dark))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

extension LedgerCardTile where Badge == EmptyView {
    init(systemImage: String, title: String, detail: String? = nil, dark: Bool = false) {
        self.init(systemImage: systemImage, title: title, detail: detail, dark: dark) { EmptyView() }
    }
}

/// A tile's ground: the card surface, or the terminal's near-black.
private struct LedgerTileGround: ViewModifier {
    let dark: Bool

    func body(content: Content) -> some View {
        if dark {
            content.background(Color(white: 0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            content.ledgerCardSurface(cornerRadius: 20)
        }
    }
}
