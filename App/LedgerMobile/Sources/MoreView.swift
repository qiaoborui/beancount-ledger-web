import SwiftUI
import UniformTypeIdentifiers

struct MoreView: View {
    @EnvironmentObject private var session: LedgerSession
    @Binding var overflowDestination: LedgerDestination?

    /// `localLedgerName` keeps the last opened local ledger, so a remote
    /// session names its server instead (as the login screen does).
    private var settingsDetail: String {
        if session.isLocal {
            return String(localized: "\(session.localLedgerName) · 本地")
        }
        return String(localized: "\(session.serverURL?.host ?? "Ledger") · 远程")
    }

    @AppStorage(LedgerMoreLayout.storageKey) private var layoutStorage = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editing = false
    @State private var dragging: LedgerMoreEntry?

    private var layout: LedgerMoreLayout { LedgerMoreLayout(storage: layoutStorage) }

    private func update(_ change: (inout LedgerMoreLayout) -> Void) {
        var next = layout
        change(&next)
        withAnimation(.snappy(duration: 0.25)) { layoutStorage = next.storage }
    }

    /// The entries this session offers: 概览/交易/账户 only when they are not a
    /// tab, 搜索 only when it is not beside the tab bar, 周报 only on a local
    /// ledger, the Linux pages only where the engine is built in.
    private var available: Set<LedgerMoreEntry> {
        var entries = Set(LedgerMoreEntry.allCases)
        let tabs = session.compactTabDestinations
        if tabs.contains(.overview) { entries.remove(.overview) }
        if tabs.contains(.transactions) { entries.remove(.transactions) }
        if tabs.contains(.accounts) { entries.remove(.accounts) }
        if directDestinations.contains(.search) { entries.remove(.search) }
        if !session.isLocal { entries.remove(.reports) }
        if !LedgerLinuxMachine.engineAvailable { entries.remove(.linuxTerminal); entries.remove(.linuxFiles) }
        return entries
    }

    var body: some View {
        let available = available
        let layout = layout
        let pinned = layout.pinnedEntries(available: available)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                settingsCard
                    .padding(.top, 6)
                // The assistant is the one paid feature; its page stays in
                // reach whatever the layout below hides. Not while the
                // purchase is switched off.
                if LedgerAssistantAccess.purchasesEnabled {
                    LedgerAssistantEntryLink(prominent: true)
                        .padding(.top, 10)
                        .disabled(editing)
                }
                pinnedHeader
                pinnedGrid(pinned)
                ForEach(LedgerMoreEntry.Group.allCases, id: \.self) { group in
                    let rows = layout.listed(group, available: available, includingHidden: editing)
                    if !rows.isEmpty {
                        LedgerCardLabel(text: group.title)
                        LedgerCard {
                            ForEach(rows) { entry in row(entry, hidden: layout.isHidden(entry)) }
                        }
                    }
                }
                footer(hiddenCount: layout.hidden.filter(available.contains).count)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .tint(BalancedPalette.ink)
        .font(.subheadline)
        .accessibilityIdentifier("more-list")
        .terminalPageChrome(String(localized: "更多"), isRoot: true)
        .navigationDestination(item: overflowRoute) { destination in
            LedgerDestinationView(destination: destination)
        }
        .onChange(of: session.primaryDestinationID, initial: true) { _, _ in restoreOverflowRoute() }
    }

    /// 常用's heading; while editing it says how and carries a 完成 within reach
    /// of the tiles, since the page's own 编辑 / 完成 is at the bottom.
    private var pinnedHeader: some View {
        HStack(alignment: .center) {
            Text("常用").balancedFont(size: 12.5, weight: .medium).tracking(0.375)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if editing {
                Text("拖动排序 · 点 − 移出").balancedFont(size: 12)
                Button { setEditing(false) } label: {
                    Text("完成").balancedFont(size: 12.5, weight: .semibold)
                        .foregroundStyle(BalancedPalette.page)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(BalancedPalette.ink, in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("more-edit-done")
            }
        }
        .foregroundStyle(BalancedPalette.meta)
        .padding(.horizontal, 6)
        .padding(.top, editing ? 8 : 20)
        .padding(.bottom, editing ? 0 : 8)
        .frame(minHeight: editing ? 52 : nil)
    }

    private func setEditing(_ on: Bool) {
        withAnimation(.snappy(duration: 0.25)) { editing = on }
    }

    /// 设置, fixed at the top: the ledger's initial, the page, and which ledger.
    private var settingsCard: some View {
        NavigationLink { SettingsView(isRoot: false) } label: {
            HStack(spacing: 14) {
                Text(String(settingsInitial))
                    .balancedFont(size: 20, weight: .semibold)
                    .foregroundStyle(BalancedPalette.page)
                    .frame(width: 52, height: 52)
                    .background(BalancedPalette.ink, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("设置").balancedFont(size: 17, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                    Text(settingsDetail).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                LedgerCardChevron()
            }
            .padding(16)
            .ledgerCardSurface(cornerRadius: 24)
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(LedgerCardPressStyle(cornerRadius: 24, pressedFill: LedgerCardPalette.pressed.opacity(0.5)))
        .navigationLinkIndicatorVisibility(.hidden)
        .disabled(editing)
        .accessibilityIdentifier("more-settings")
    }

    private var settingsInitial: Character {
        let name = session.isLocal ? session.localLedgerName : (session.serverURL?.host ?? "Ledger")
        return name.trimmingCharacters(in: .whitespaces).uppercased().first ?? "L"
    }

    @ViewBuilder private func pinnedGrid(_ pinned: [LedgerMoreEntry]) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        if pinned.isEmpty {
            Text(editing ? "在下面的列表里点 + 固定到这里" : "还没有常用入口，点「编辑」固定")
                .balancedFont(size: 13)
                .foregroundStyle(BalancedPalette.meta)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(18)
                .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityIdentifier("more-pinned-empty")
        } else {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(pinned) { entry in tile(entry, pinned: pinned) }
            }
        }
    }

    @ViewBuilder private func tile(_ entry: LedgerMoreEntry, pinned: [LedgerMoreEntry]) -> some View {
        let tile = LedgerCardTile(systemImage: entry.systemImage, title: entry.title, detail: entry.detail, dark: entry == .linuxTerminal)
        if editing {
            tile
                .overlay(alignment: .topLeading) {
                    Button { update { $0.unpin(entry) } } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(BalancedPalette.expense, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: -16, y: -16)
                    .accessibilityLabel(Text("从常用移出\(entry.title)"))
                    .accessibilityIdentifier("more-unpin-\(entry.rawValue)")
                }
                .modifier(LedgerMoreWiggle(active: !reduceMotion, phase: (pinned.firstIndex(of: entry) ?? 0) % 2 == 0))
                .opacity(dragging == entry ? 0.35 : 1)
                .onDrag {
                    dragging = entry
                    return NSItemProvider(object: entry.rawValue as NSString)
                }
                .onDrop(of: [.text], delegate: LedgerMoreDropDelegate(target: entry, dragging: $dragging) { moved in
                    update { $0.move(moved, to: entry) }
                })
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: Text("前移")) { update { $0.shift(entry, by: -1) } }
                .accessibilityAction(named: Text("后移")) { update { $0.shift(entry, by: 1) } }
                .accessibilityIdentifier(entry.accessibilityIdentifier)
        } else {
            open(entry) { tile }
                .buttonStyle(LedgerCardPressStyle(cornerRadius: 20, pressedFill: LedgerCardPalette.pressed.opacity(0.5)))
                .accessibilityIdentifier(entry.accessibilityIdentifier)
        }
    }

    @ViewBuilder private func row(_ entry: LedgerMoreEntry, hidden: Bool) -> some View {
        if editing {
            LedgerCardRow(systemImage: entry.systemImage, title: entry.title,
                          detail: hidden ? String(localized: "已隐藏") : entry.detail, dimmed: hidden) {
                HStack(spacing: 6) {
                    editAction(hidden ? "eye.slash" : "eye", filled: false,
                               label: hidden ? String(localized: "显示\(entry.title)") : String(localized: "隐藏\(entry.title)"),
                               identifier: "more-hide-\(entry.rawValue)") { update { $0.toggleHidden(entry) } }
                    if !hidden {
                        editAction("plus", filled: true, label: String(localized: "固定\(entry.title)到常用"),
                                   identifier: "more-pin-\(entry.rawValue)") { update { $0.pin(entry) } }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(entry.accessibilityIdentifier)
        } else {
            open(entry) { LedgerCardRow(systemImage: entry.systemImage, title: entry.title, detail: entry.detail) }
                .buttonStyle(LedgerCardPressStyle())
                .accessibilityIdentifier(entry.accessibilityIdentifier)
        }
    }

    private func editAction(_ systemImage: String, filled: Bool, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(filled ? BalancedPalette.page : BalancedPalette.ink)
                .frame(width: 30, height: 30)
                .background(filled ? BalancedPalette.ink : LedgerCardPalette.well, in: Circle())
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
    }

    /// What tapping an entry does: a pushed page, or the overflow route the
    /// compact bar mirrors (as the rows did before).
    @ViewBuilder private func open<Label: View>(_ entry: LedgerMoreEntry, @ViewBuilder label: () -> Label) -> some View {
        switch entry {
        case .incomeExpense, .investments:
            let destination: LedgerDestination = entry == .incomeExpense ? .incomeExpense : .investments
            NavigationLink { LedgerDestinationView(destination: destination, isRoot: false) } label: { label() }
                .navigationLinkIndicatorVisibility(.hidden)
        case .reports:
            NavigationLink { LedgerReportView() } label: { label() }.navigationLinkIndicatorVisibility(.hidden)
        case .categories:
            NavigationLink { CategoriesManagementView() } label: { label() }.navigationLinkIndicatorVisibility(.hidden)
        case .linuxTerminal:
            NavigationLink { LedgerLinuxTerminalScreen().environment(\.ledgerBarlessPush, true) } label: { label() }
                .navigationLinkIndicatorVisibility(.hidden)
        case .linuxFiles:
            NavigationLink { LedgerLinuxFilesView(path: "/root").environment(\.ledgerBarlessPush, true) } label: { label() }
                .navigationLinkIndicatorVisibility(.hidden)
        case .overview, .transactions, .accounts, .search, .imports, .currencies, .query:
            let destination = entry.overflowDestination
            Button {
                // Push the row directly. The session value only mirrors the
                // current page for the compact bar, so a pop can clear it
                // without this tap depending on a value change there.
                overflowDestination = destination
                session.primaryDestinationID = destination.rawValue
            } label: { label() }
        }
    }

    /// The page's last line: 编辑 (saying how many entries are hidden), or,
    /// while editing, 恢复默认布局 beside 完成.
    @ViewBuilder private func footer(hiddenCount: Int) -> some View {
        if editing {
            HStack(spacing: 10) {
                Button { update { $0 = .standard } } label: {
                    Text("恢复默认布局").balancedFont(size: 14, weight: .medium)
                        .foregroundStyle(BalancedPalette.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(LedgerCardPalette.well, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("more-reset-layout")
                Button { setEditing(false) } label: {
                    Text("完成").balancedFont(size: 14, weight: .semibold)
                        .foregroundStyle(BalancedPalette.page)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(BalancedPalette.ink, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("more-edit")
            }
            .padding(.top, 20)
        } else {
            Button { setEditing(true) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 13, weight: .medium))
                    Text("编辑页面").balancedFont(size: 14)
                    if hiddenCount > 0 {
                        Text("· 已隐藏 \(hiddenCount) 项").balancedFont(size: 14)
                            .accessibilityIdentifier("more-hidden-count")
                    }
                }
                .foregroundStyle(BalancedPalette.meta)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 14)
            .accessibilityIdentifier("more-edit")
        }
    }

    /// The single item the page pushes for its overflow rows. Pops write nil
    /// here, which also clears the route the compact bar mirrors in
    /// `primaryDestinationID`: leaving it set made the next appearance restore
    /// the old page, and a navigation item that never became nil swallowed the
    /// next row's push until the tab was rebuilt.
    private var overflowRoute: Binding<LedgerDestination?> {
        Binding(
            get: { overflowDestination },
            set: { destination in
                overflowDestination = destination
                guard destination == nil else { return }
                let current = LedgerDestination.stored(session.primaryDestinationID)
                if current.isCompactOverflow(in: directDestinations) {
                    session.primaryDestinationID = LedgerDestination.settings.rawValue
                }
            }
        )
    }

    private var directDestinations: [LedgerDestination] {
        LedgerDestination.compactDirectDestinations(session.compactTabDestinations, agentIsTab: session.agentIsTab)
    }

    private func restoreOverflowRoute() {
        let destination = LedgerDestination.stored(session.primaryDestinationID)
        guard destination.isCompactOverflow(in: directDestinations) else { return }
        overflowDestination = destination
    }

}

private extension LedgerMoreEntry.Group {
    var title: String {
        switch self {
        case .ledger: String(localized: "账本")
        case .analysis: String(localized: "财务分析")
        case .tools: String(localized: "账本工具")
        case .linux: String(localized: "内置 Linux")
        }
    }
}

private extension LedgerMoreEntry {
    var overflowDestination: LedgerDestination {
        switch self {
        case .overview: .overview
        case .transactions: .transactions
        case .accounts: .accounts
        case .incomeExpense: .incomeExpense
        case .investments: .investments
        case .search: .search
        case .imports: .imports
        case .currencies: .currencies
        case .query: .query
        case .reports, .categories, .linuxTerminal, .linuxFiles: .settings
        }
    }

    var title: String {
        switch self {
        case .overview: String(localized: "概览")
        case .transactions: String(localized: "交易")
        case .accounts: String(localized: "账户")
        case .incomeExpense: String(localized: "收支")
        case .investments: String(localized: "投资")
        case .reports: String(localized: "周报 / 月报")
        case .search: String(localized: "搜索")
        case .categories: String(localized: "分类管理")
        case .imports: String(localized: "导入")
        case .currencies: String(localized: "货币")
        case .query: String(localized: "查询")
        case .linuxTerminal: String(localized: "终端")
        case .linuxFiles: String(localized: "Linux 文件")
        }
    }

    var detail: String {
        switch self {
        case .overview: String(localized: "资产与本月收支")
        case .transactions: String(localized: "全部流水")
        case .accounts: String(localized: "余额与对账")
        case .incomeExpense: String(localized: "收入、支出与留存")
        case .investments: String(localized: "持仓与收益")
        case .reports: String(localized: "按周、按月的收支小结与小票")
        case .search: String(localized: "交易、账户、标签与文件")
        case .categories: String(localized: "查看与新增收支分类")
        case .imports: String(localized: "账单导入与归档")
        case .currencies: String(localized: "估值货币与汇率")
        case .query: String(localized: "查询与历史")
        case .linuxTerminal: String(localized: "内置 Alpine Linux")
        case .linuxFiles: String(localized: "浏览、导入和导出内置 Linux 里的文件")
        }
    }

    var systemImage: String {
        switch self {
        case .reports: "doc.text"
        case .categories: "tag"
        case .linuxTerminal: "terminal"
        case .linuxFiles: "folder"
        default: overflowDestination.systemImage
        }
    }

    /// The identifiers the rows had before 常用 existed, kept for the tests.
    var accessibilityIdentifier: String {
        switch self {
        case .incomeExpense: "more-analysis-incomeExpense"
        case .investments: "more-analysis-investments"
        case .linuxTerminal: "more-linux-terminal"
        case .linuxFiles: "more-linux-files"
        default: "more-\(rawValue)"
        }
    }
}

/// The edit-mode wobble of a pinned tile; off with Reduce Motion.
private struct LedgerMoreWiggle: ViewModifier {
    let active: Bool
    let phase: Bool
    @State private var tilted = false

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(active ? (tilted ? 0.6 : -0.6) * (phase ? 1 : -1) : 0))
            .onAppear {
                guard active else { return }
                withAnimation(.easeInOut(duration: 0.28).repeatForever(autoreverses: true)) { tilted = true }
            }
    }
}

/// Reorders 常用 live as a dragged tile passes over another.
private struct LedgerMoreDropDelegate: DropDelegate {
    let target: LedgerMoreEntry
    @Binding var dragging: LedgerMoreEntry?
    let move: (LedgerMoreEntry) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        move(dragging)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
