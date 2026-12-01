#if os(iOS)
import SwiftUI

/// The sidebar of the regular-width layout (an iPad, or the phone app widened
/// in iPhone Mirroring), drawn in the language of the phone's tab bar
/// (`LedgerIconTabs`, after Sunnie Kapar's Tabs): icons in the bar's grey,
/// the selected row's symbol filled and in ink on the bar's resting pill,
/// and the pill gliding from the row left to the one chosen, as the bar's
/// lens glides from tab to tab. A pressed row shows a lighter pill under the
/// finger, and a pointer gets the system hover highlight.
struct LedgerSidebar: View {
    let selection: LedgerDestination
    /// The row the pill glides from. The split view is built again for each
    /// page, and this sidebar with it, so the shell remembers it.
    let previous: LedgerDestination?
    let select: (LedgerDestination) -> Void

    @State private var pill: LedgerDestination?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct RowGroup: Identifiable {
        let id: Int
        let title: LocalizedStringKey?
        let rows: [LedgerDestination]
    }

    private var groups: [RowGroup] {
        [
            RowGroup(id: 0, title: "账本", rows: [.overview, .transactions, .accounts]),
            RowGroup(id: 1, title: "财务分析", rows: [.incomeExpense, .investments]),
            RowGroup(id: 2, title: "工具", rows: [.search, .imports, .currencies, .query, .agent]),
            RowGroup(id: 3, title: nil, rows: [.settings]),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(groups) { group in
                    if let title = group.title {
                        Text(title)
                            .balancedFont(size: 13, relativeTo: .footnote)
                            .foregroundStyle(BalancedPalette.meta)
                            .padding(.leading, 14)
                            .padding(.top, group.id == 0 ? 4 : 18)
                            .padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Spacer().frame(height: 18)
                    }
                    ForEach(group.rows) { row($0) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
            .backgroundPreferenceValue(LedgerSidebarRowsKey.self) { rows in
                GeometryReader { proxy in
                    if let pill, let anchor = rows[pill] {
                        let frame = proxy[anchor]
                        Capsule(style: .continuous)
                            .fill(Color(uiColor: LedgerGlassTabs.pillColor))
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { glide() }
        .onChange(of: selection) { _, _ in glide() }
    }

    /// Puts the pill on the row it comes from for the first frame, then
    /// springs it to the selected row.
    private func glide() {
        if pill == nil { pill = previous ?? selection }
        guard pill != selection else { return }
        let target = selection
        guard !reduceMotion else {
            pill = target
            return
        }
        DispatchQueue.main.async {
            withAnimation(.spring(duration: 0.35, bounce: 0.15)) { pill = target }
        }
    }

    private func row(_ destination: LedgerDestination) -> some View {
        let selected = destination == selection
        return Button { select(destination) } label: {
            HStack(spacing: 14) {
                icon(destination, selected: selected)
                    .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.meta)
                    .frame(width: 26)
                Text(destination.title)
                    .balancedFont(size: 16, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(Capsule(style: .continuous))
            .anchorPreference(key: LedgerSidebarRowsKey.self, value: .bounds) { [destination: $0] }
        }
        .buttonStyle(LedgerSidebarRowStyle())
        .hoverEffect(.highlight)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("sidebar-\(destination.rawValue)")
    }

    /// The bar's icons: SF Symbols at 19pt, filled when selected as the
    /// system tab bar does, and the app's own mark for 账本助手.
    @ViewBuilder private func icon(_ destination: LedgerDestination, selected: Bool) -> some View {
        if destination == .agent {
            LedgerTabMark.image
                .resizable()
                .frame(width: 22, height: 22)
        } else {
            Image(systemName: Self.symbol(destination.systemImage, filled: selected))
                .font(.system(size: 19, weight: .medium))
        }
    }

    static func symbol(_ name: String, filled: Bool) -> String {
        guard filled, UIImage(systemName: name + ".fill") != nil else { return name }
        return name + ".fill"
    }
}

/// A pressed row: a lighter pill under the finger and a slight press-in.
private struct LedgerSidebarRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Capsule(style: .continuous)
                    .fill(BalancedPalette.ink.opacity(configuration.isPressed ? 0.04 : 0))
            }
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Each row's bounds, for the pill drawn behind them.
private struct LedgerSidebarRowsKey: PreferenceKey {
    static var defaultValue: [LedgerDestination: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [LedgerDestination: Anchor<CGRect>],
                       nextValue: () -> [LedgerDestination: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}
#endif
