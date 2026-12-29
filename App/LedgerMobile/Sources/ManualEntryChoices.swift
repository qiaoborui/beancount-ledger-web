import SwiftUI

// The 从 → 到 well and its choices, shared by 记一笔 (`ManualEntryView`) and the
// import's 逐笔确认 (`ImportConfirmView`).

/// 支出 / 收入 / 转账.
struct LedgerEntryKindBar: View {
    let selection: ManualEntryKind
    let label: String
    var identifier = "manual-entry-kind"
    let onSelect: (ManualEntryKind) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ManualEntryKind.allCases) { kind in
                let selected = selection == kind
                Button { onSelect(kind) } label: {
                    Text(kind.title)
                        .balancedFont(size: LedgerType.body, weight: selected ? .medium : .regular)
                        .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background { if selected { Capsule().fill(BalancedPalette.mark) } }
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("\(identifier)-\(kind.rawValue)")
            }
        }
        .padding(.horizontal, 4)
        .background(BalancedPalette.sunken, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// Where the money leaves and where it goes. The raised half is the one the
/// choices below set.
struct LedgerFlowWell: View {
    struct Side: Equatable {
        /// The account or category; nil while it is still to be chosen.
        let name: String?
        let caption: String?
        let selected: Bool
    }

    let from: Side
    let to: Side
    var identifier = "manual-entry"
    let onSelectFrom: () -> Void
    let onSelectTo: () -> Void
    /// True for a transfer, whose two accounts can change places.
    let swaps: Bool
    let onSwap: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            half(String(localized: "从"), from, trailing: false, action: onSelectFrom)
            half(String(localized: "到"), to, trailing: true, action: onSelectTo)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(5)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
        .overlay {
            if swaps {
                Button(action: onSwap) { arrow("arrow.left.arrow.right").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("对调转出和转入账户")
            } else {
                arrow("arrow.right").allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, LedgerSpace.page)
        .ledgerAnimation(LedgerMotion.toggle, value: from.selected)
    }

    private func arrow(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(BalancedPalette.onMark)
            .frame(width: 26, height: 26)
            .background(BalancedPalette.mark, in: Circle())
            .padding(3)
            .background(BalancedPalette.sunken, in: Circle())
    }

    private func half(_ title: String, _ side: Side, trailing: Bool, action: @escaping () -> Void) -> some View {
        Button {
            LedgerFeedback.selection()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                Text(side.name ?? String(localized: "请选择"))
                    .balancedFont(size: LedgerType.body, weight: .semibold)
                    .foregroundStyle(side.name == nil ? BalancedPalette.expense : BalancedPalette.ink)
                    .contentTransition(.opacity)
                Text(side.caption ?? " ").balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(BalancedPalette.meta)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            .padding(.leading, trailing ? 20 : 12)
            .padding(.trailing, trailing ? 10 : 18)
            .background {
                if side.selected {
                    RoundedRectangle(cornerRadius: LedgerRound.card - 5, style: .continuous).fill(BalancedPalette.raised)
                        .shadow(color: .black.opacity(0.07), radius: 2, y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, side.name ?? String(localized: "请选择"), side.caption]
            .compactMap(\.self).joined(separator: "，"))
        .accessibilityAddTraits(side.selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(trailing ? "\(identifier)-to" : "\(identifier)-from")
    }
}

/// The round categories, five to a row.
struct LedgerCategoryChoiceGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 14) { content }
            .padding(.horizontal, 14)
            .padding(.top, LedgerSpace.page)
    }
}

/// A 50pt round category with its name under it.
struct LedgerCategoryChoice: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            LedgerFeedback.selection()
            action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: outlineGlyph(symbol))
                    .font(.system(size: 19))
                    .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.ink)
                    .frame(width: 50, height: 50)
                    .background(selected ? BalancedPalette.mark : BalancedPalette.sunken, in: Circle())
                Text(title)
                    .balancedFont(size: LedgerType.note, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The account tiles, two to a row.
struct LedgerAccountChoiceGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) { content }
            .padding(.horizontal, LedgerSpace.page)
            .padding(.top, LedgerSpace.card)
    }
}

/// An account with its balance.
struct LedgerAccountChoiceTile: View {
    let title: String
    let caption: String?
    let symbol: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            LedgerFeedback.selection()
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 16)).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).balancedFont(size: LedgerType.body, weight: .medium)
                    if let caption {
                        Text(caption).balancedFont(size: LedgerType.note).monospacedDigit()
                            .foregroundStyle(selected ? BalancedPalette.onMark.opacity(0.75) : BalancedPalette.meta)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.ink)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(selected ? BalancedPalette.mark : BalancedPalette.sunken,
                        in: RoundedRectangle(cornerRadius: LedgerRound.inset, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(enablesHaptic: false))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension ManualEntryHistory {
    /// The most used of `accounts`, with a choice made elsewhere (全部, a
    /// merchant) in the last place.
    func shown(_ accounts: [LedgerAccount], selected: LedgerAccount?, limit: Int) -> [LedgerAccount] {
        var shown = Array(ranked(accounts).prefix(limit))
        if let selected, !shown.contains(where: { $0.account == selected.account }) {
            if shown.count == limit { shown.removeLast() }
            shown.append(selected)
        }
        return shown
    }
}
