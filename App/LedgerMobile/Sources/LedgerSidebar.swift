#if os(iOS)
import SwiftUI

/// The sidebar of the regular-width layout (an iPad, or the phone app widened
/// in iPhone Mirroring), drawn in the language of the phone's tab bar
/// (`LedgerIconTabs`, after Sunnie Kapar's Tabs): icons in the bar's grey,
/// the selected row's symbol filled and in ink on the bar's resting pill,
/// and the pill gliding from the row left to the one chosen, as the bar's
/// lens glides from tab to tab. A pressed row shows a lighter pill under the
/// finger, and a pointer gets the system hover highlight. Holding a row
/// offers 记一笔 and 搜索, as holding a tab of the phone's bar does.
///
/// On iOS 26 the sidebar is the split view's own Liquid Glass sidebar (the
/// page colour is not painted behind it, `LedgerSidebarChrome`), and the
/// pill is glass. Before iOS 26 the column keeps the page colour and the
/// pill is the bar's flat resting pill.
struct LedgerSidebar: View {
    let selection: LedgerDestination
    /// The row the pill is on. The split view is built again for each page,
    /// and this sidebar with it, so the shell holds it: a new sidebar finds
    /// it still on the row just left, whichever runs first of its own
    /// `onAppear` and anything the shell does on the change.
    @Binding var pill: LedgerDestination?
    let select: (LedgerDestination) -> Void

    @EnvironmentObject private var session: LedgerSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct RowGroup: Identifiable {
        let id: Int
        let title: LocalizedStringKey?
        let rows: [LedgerDestination]
    }

    /// `LedgerDestination.sidebarSections`, which ⌘1…⌘9 follow too.
    private var groups: [RowGroup] {
        let titles: [LocalizedStringKey?] = ["账本", "财务分析", "工具", nil]
        return LedgerDestination.sidebarSections.enumerated().map { index, rows in
            RowGroup(id: index, title: titles.indices.contains(index) ? titles[index] : nil, rows: rows)
        }
    }

    /// A Mac's sidebar rows are closer together, nearer Mail's and Finder's;
    /// an iPad keeps the 44pt touch rows.
    #if targetEnvironment(macCatalyst)
    private static let rowHeight: CGFloat = 34
    private static let groupGap: CGFloat = 14
    #else
    private static let rowHeight: CGFloat = 44
    private static let groupGap: CGFloat = 18
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(groups) { group in
                    if let title = group.title {
                        Text(title)
                            .balancedFont(size: LedgerType.note, relativeTo: .footnote)
                            .foregroundStyle(BalancedPalette.meta)
                            .padding(.leading, 14)
                            .padding(.top, group.id == 0 ? 4 : Self.groupGap)
                            .padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Spacer().frame(height: Self.groupGap)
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
                        LedgerSidebarPill()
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

    /// Springs the pill from the row it is on to the selected row; the
    /// first time, it starts on the selected row.
    private func glide() {
        guard let from = pill else {
            pill = selection
            return
        }
        guard from != selection else { return }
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
                    .balancedFont(size: LedgerType.body, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: Self.rowHeight)
            .contentShape(Capsule(style: .continuous))
            .anchorPreference(key: LedgerSidebarRowsKey.self, value: .bounds) { [destination: $0] }
        }
        .buttonStyle(LedgerSidebarRowStyle())
        .hoverEffect(.highlight)
        .contextMenu {
            ForEach([LedgerQuickLink.record, .search], id: \.self) { link in
                Button {
                    session.openWidgetURL(link.url)
                } label: {
                    Label(link.title, systemImage: link.systemImage)
                }
                .accessibilityIdentifier("sidebar-menu-\(link.rawValue)")
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("sidebar-\(destination.rawValue)")
    }

    /// The bar's icons: SF Symbols at 19pt, filled when selected as the
    /// system tab bar does, and the app's own mark for Pilot.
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

/// The selected row's pill: glass on iOS 26, the bar's flat resting pill
/// before it.
private struct LedgerSidebarPill: View {
    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: Capsule(style: .continuous))
        } else {
            Capsule(style: .continuous).fill(Color(uiColor: LedgerGlassTabs.pillColor))
        }
    }
}

/// The sidebar column's chrome. On iOS 26 nothing is painted behind it, so
/// the split view's Liquid Glass sidebar shows; before, the app's page
/// chrome, as every other column.
struct LedgerSidebarChrome: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .tint(BalancedPalette.fill)
                .toolbarColorScheme(nil, for: .navigationBar)
        } else {
            content.terminalNativeChrome()
        }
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
