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

/// The small heading above a group of cards.
struct LedgerCardLabel: View {
    let text: String
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).balancedFont(size: LedgerType.note, weight: .regular)
            Spacer(minLength: 8)
            if let trailing { Text(trailing).balancedFont(size: LedgerType.note) }
        }
        .foregroundStyle(BalancedPalette.meta)
        .padding(.horizontal, 16)
        .padding(.top, 24)
        .padding(.bottom, 8)
        .accessibilityAddTraits(.isHeader)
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

/// A form row: its name, and the control at the end.
struct LedgerCardField<Control: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    @ViewBuilder var control: Control

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Text(title).fontWeight(.medium).foregroundStyle(BalancedPalette.ink).layoutPriority(1)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                control
            }
        }
        .balancedFont(size: LedgerType.body)
        .padding(.horizontal, LedgerSpace.card)
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .overlay(alignment: .top) {
            BalancedPalette.rule.frame(height: 0.5).padding(.horizontal, LedgerSpace.card).offset(y: -0.5)
        }
        .contentShape(Rectangle())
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

/// A value shown as a small capsule; `on` tints it with the income green.
struct LedgerStatusPill: View {
    let text: String
    var on = false

    var body: some View {
        Text(text)
            .balancedFont(size: LedgerType.note)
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
    /// The mark moves along the row instead of fading from one to the next.
    var slides = false
    @Namespace private var row

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    withAnimation(slides ? LedgerMotion.resolved(LedgerMotion.stage) : .easeOut(duration: 0.15)) { selection = option }
                } label: {
                    Text(title(option))
                        .balancedFont(size: LedgerType.note, weight: selected ? .semibold : .regular)
                        .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.meta)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background {
                            if !slides {
                                RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous)
                                    .fill(selected ? BalancedPalette.mark : .clear)
                            } else if selected {
                                RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous).fill(BalancedPalette.mark)
                                    .matchedGeometryEffect(id: "mark", in: row)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(identifier(option) ?? "")
            }
        }
        .padding(3)
        .background(LedgerCardPalette.well, in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
    }
}

/// An entry in a grid of cards: its symbol over its title.
struct LedgerCardTile: View {
    let systemImage: String
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.medium) {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(BalancedPalette.ink)
                .frame(height: 24)
                .accessibilityHidden(true)
            Text(title).balancedFont(size: LedgerType.body, weight: .medium)
                .foregroundStyle(BalancedPalette.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
        }
        .padding(LedgerSpace.card)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .ledgerCardSurface(cornerRadius: LedgerRound.card)
        .contentShape(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
    }
}
