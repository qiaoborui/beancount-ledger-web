import SwiftUI

/// A page 更多 pushes itself; the others go through the overflow route.
private enum MorePage: Hashable {
    case settings, assistant
    case entry(LedgerMoreEntry)
}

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
    @State private var editing = false
    @State private var opened: MorePage?

    private var layout: LedgerMoreLayout { LedgerMoreLayout(storage: layoutStorage) }

    private func update(_ change: (inout LedgerMoreLayout) -> Void) {
        var next = layout
        change(&next)
        layoutStorage = next.storage
    }

    /// The entries this session offers: 概览/交易/账户 only when they are not a
    /// tab, 搜索 only when it is not beside the tab bar, 周期记账, 附件 and 预算
    /// only on a local ledger.
    private var available: Set<LedgerMoreEntry> {
        var entries = Set(LedgerMoreEntry.allCases)
        let tabs = session.compactTabDestinations
        if tabs.contains(.overview) { entries.remove(.overview) }
        if tabs.contains(.transactions) { entries.remove(.transactions) }
        if tabs.contains(.accounts) { entries.remove(.accounts) }
        if directDestinations.contains(.search) { entries.remove(.search) }
        if !session.isLocal { entries.subtract([.recurring, .documents, .budget, .cashFlow]) }
        return entries
    }

    private var content: MoreContent {
        let available = available
        let layout = layout
        func entry(_ entry: LedgerMoreEntry) -> MoreContent.Entry {
            MoreContent.Entry(id: entry, title: entry.title, detail: entry.detail, symbol: entry.systemImage,
                              identifier: entry.accessibilityIdentifier, hidden: layout.isHidden(entry))
        }
        return MoreContent(
            initial: settingsInitial, ledger: settingsDetail,
            pinned: layout.pinnedEntries(available: available).map(entry),
            groups: LedgerMoreEntry.Group.allCases.map { group in
                MoreContent.Group(title: group.title,
                                  rows: layout.listed(group, available: available, includingHidden: editing).map(entry))
            },
            hiddenCount: layout.hidden.filter(available.contains).count, editing: editing, typeSize: dynamicTypeSize)
    }

    var body: some View {
        LedgerUIKitPage(make: { MoreController() }, update: { controller in
            controller.actions = MoreActions(
                settings: { opened = .settings },
                assistant: { opened = .assistant },
                open: { open($0) },
                edit: { editing = $0 },
                reset: { update { $0 = .standard } },
                pin: { entry in update { $0.pin(entry) } },
                unpin: { entry in update { $0.unpin(entry) } },
                toggleHidden: { entry in update { $0.toggleHidden(entry) } },
                move: { entry, target in update { $0.move(entry, to: target) } },
                shift: { entry, offset in update { $0.shift(entry, by: offset) } })
            controller.show(content)
        })
        .background(BalancedPalette.page.ignoresSafeArea())
        .tint(BalancedPalette.fill)
        .terminalPageChrome(String(localized: "更多"), isRoot: true)
        .navigationDestination(item: overflowRoute) { destination in
            LedgerDestinationView(destination: destination)
        }
        .navigationDestination(item: $opened) { page in self.page(page) }
        .onChange(of: session.primaryDestinationID, initial: true) { _, _ in restoreOverflowRoute() }
    }

    private var settingsInitial: String {
        let name = session.isLocal ? session.localLedgerName : (session.serverURL?.host ?? "Ledger")
        return name.trimmingCharacters(in: .whitespaces).uppercased().first.map(String.init) ?? "L"
    }

    /// What tapping an entry does: a pushed page, or the overflow route the
    /// compact bar mirrors (as the rows did before).
    private func open(_ entry: LedgerMoreEntry) {
        switch entry {
        case .incomeExpense, .investments, .recurring, .budget, .cashFlow, .events, .documents, .categories:
            opened = .entry(entry)
        case .overview, .transactions, .accounts, .search, .imports, .query:
            // Push the row directly. The session value only mirrors the
            // current page for the compact bar, so a pop can clear it
            // without this tap depending on a value change there.
            overflowDestination = entry.overflowDestination
            session.primaryDestinationID = entry.overflowDestination.rawValue
        }
    }

    @ViewBuilder private func page(_ page: MorePage) -> some View {
        switch page {
        case .settings: SettingsView(isRoot: false)
        case .assistant: LedgerAssistantUnlockView()
        case .entry(.incomeExpense): LedgerDestinationView(destination: .incomeExpense, isRoot: false)
        case .entry(.investments): LedgerDestinationView(destination: .investments, isRoot: false)
        case .entry(.recurring): LedgerRecurringView()
        case .entry(.budget): LedgerBudgetView()
        case .entry(.cashFlow): LedgerCashFlowView()
        case .entry(.events): EventTagListView()
        case .entry(.documents): LedgerDocumentsView()
        case .entry(.categories): CategoriesManagementView()
        case let .entry(entry): LedgerDestinationView(destination: entry.overflowDestination)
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
        case .query: .query
        case .recurring, .categories, .events, .documents, .budget, .cashFlow: .settings
        }
    }

    var title: String {
        switch self {
        case .overview: String(localized: "概览")
        case .transactions: String(localized: "交易")
        case .accounts: String(localized: "账户")
        case .incomeExpense: String(localized: "收支")
        case .investments: String(localized: "投资")
        case .budget: String(localized: "预算")
        case .cashFlow: String(localized: "现金流")
        case .events: String(localized: "事件")
        case .documents: String(localized: "附件")
        case .recurring: String(localized: "周期记账")
        case .search: String(localized: "搜索")
        case .categories: String(localized: "分类管理")
        case .imports: String(localized: "导入")
        case .query: String(localized: "查询")
        }
    }

    var detail: String {
        switch self {
        case .overview: String(localized: "资产与本月收支")
        case .transactions: String(localized: "全部流水")
        case .accounts: String(localized: "余额与对账")
        case .incomeExpense: String(localized: "收入、支出与留存")
        case .investments: String(localized: "持仓与收益")
        case .budget: String(localized: "每条预算还剩多少，花得快不快")
        case .cashFlow: String(localized: "接下来几个月，钱够不够用")
        case .events: String(localized: "旅行、搬家等单独核算")
        case .documents: String(localized: "发票、合同与账单原件")
        case .recurring: String(localized: "房租、订阅、工资等定期收支")
        case .search: String(localized: "交易、账户、标签与文件")
        case .categories: String(localized: "整理收支分类的名称和图标")
        case .imports: String(localized: "账单导入与归档")
        case .query: String(localized: "查询与历史")
        }
    }

    var systemImage: String {
        switch self {
        case .budget: "gauge.with.dots.needle.33percent"
        case .cashFlow: "chart.line.downtrend.xyaxis"
        case .events: "flag"
        case .documents: "paperclip"
        case .recurring: "repeat"
        case .categories: "tag"
        default: overflowDestination.systemImage
        }
    }

    /// The identifiers the rows had before 常用 existed, kept for the tests.
    var accessibilityIdentifier: String {
        switch self {
        case .incomeExpense: "more-analysis-incomeExpense"
        case .investments: "more-analysis-investments"
        default: "more-\(rawValue)"
        }
    }
}
