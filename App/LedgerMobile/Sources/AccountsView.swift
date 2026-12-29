import Charts
import SwiftUI

enum AccountFilterCategory: String, CaseIterable, Identifiable {
    case all = "全部"
    case cash = "资金"
    case credit = "信用"
    case wealth = "理财"
    case receivable = "应收"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "全部")
        case .cash: String(localized: "资金")
        case .credit: String(localized: "信用")
        case .wealth: String(localized: "理财")
        case .receivable: String(localized: "应收")
        }
    }

    func matches(section: AccountBalanceSection) -> Bool {
        switch self {
        case .all:
            return true
        case .cash:
            return section.id == "cash" || (section.id == "asset" && !section.title.contains("理财") && !section.title.contains("投资"))
        case .credit:
            return section.id == "credit" || section.id == "liability"
        case .wealth:
            return section.id == "wealth" || section.title.contains("理财") || section.title.contains("投资") || section.title.contains("基金")
        case .receivable:
            return section.id == "receivable" || section.title.contains("应收") || section.title.contains("借出")
        }
    }
}

struct AccountsView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedFilter: AccountFilterCategory = .all
    @State private var trendRange: NetWorthTrendRange = .all
    @State private var showingReconciliationView = false
    @State private var showingAddAccount = false

    /// The actions menu, in the Mac window's toolbar.
    private var macActions: [LedgerMacToolbarButton] {
        let add = $showingAddAccount
        let reconcile = $showingReconciliationView
        return [LedgerMacToolbarButton(id: "accounts-more", symbol: "ellipsis.circle", label: String(localized: "账户操作"),
                                       menu: {
                                           [UIAction(title: String(localized: "新建账户")) { _ in add.wrappedValue = true },
                                            UIAction(title: String(localized: "账户对账")) { _ in reconcile.wrappedValue = true }]
                                       })]
    }
    @State private var selectedAccountForReconciliation: AccountBalanceRow? = nil
    @ObservedObject private var groupExpansion = AccountGroupExpansion.shared
    /// The page's own width, which decides between the pushed list and the
    /// list beside the selected account (`splits`).
    @State private var pageWidth: CGFloat = 0
    /// The account shown beside the list; nil shows the net-worth overview.
    @State private var selectedAccount: AccountSelection?
    /// The account pushed from the list, when it fills the page.
    @State private var openedAccount: AccountSelection?
    var isRoot = true

    private struct AccountSelection: Hashable {
        let account: String
        let currency: String
    }

    /// An iPad or a Mac window wide enough for the list beside the selected
    /// account's detail, the way Mail and Finder read; narrower, the list
    /// pushes the detail as on an iPhone.
    private var splits: Bool {
        LedgerWideLayout.splitsAccounts(width: pageWidth, isPhone: LedgerWideLayout.isPhone)
    }

    private var allSections: [AccountBalanceSection] {
        guard let ledger = session.ledger else { return [] }
        return ledger.accountSections(
            periodBalancesAvailable: session.accountPeriodBalancesAvailable && ledger.periodAccountBalancesAvailable
        ).filter { !$0.rows.isEmpty }
    }

    /// Every derived value reads the same sections. Computing them through
    /// separate properties rebuilt the account sections several times per body.
    private func totals(in allSections: [AccountBalanceSection]) -> BalanceSheetTotals {
        guard let ledger = session.ledger else {
            return BalanceSheetTotals(assets: 0, liabilities: 0, netWorth: 0)
        }
        let periodAvailable = session.accountPeriodBalancesAvailable && ledger.periodAccountBalancesAvailable
        if periodAvailable {
            // Classify by account prefix, not section id: a section is the
            // account's display group, so payables sit under 应收 and an
            // Assets account can sit under 其他.
            return BalanceSheetTotals(closingRows: allSections.flatMap(\.rows))
        }
        return ledger.balanceSheetTotals
    }

    private var valuationCurrency: String { session.ledger?.valuationCurrency ?? "CNY" }

    /// Net-worth history in date order ("YYYY-MM-DD" sorts lexicographically).
    /// The chart reads the ledger's own series, not the selected period, so the
    /// range buttons below it stay meaningful in any month view.
    private var trendHistory: [LedgerNetWorthPoint] {
        session.ledger?.netWorthTrendHistory(before: session.selectedRange.queryEndExclusive) ?? []
    }

    var body: some View {
        let history = trendHistory
        let allSections = self.allSections
        let sections = allSections.filter { selectedFilter.matches(section: $0) }
        let totals = self.totals(in: allSections)
        VStack(spacing: 0) {
            if splits {
                HStack(spacing: 0) {
                    accountList(history: history, allSections: allSections, sections: sections, totals: totals,
                                sidebar: true)
                        .frame(width: LedgerWideLayout.accountListWidth(pageWidth: pageWidth))
                    BalancedPalette.rule.frame(width: 1)
                        .ignoresSafeArea(edges: .bottom)
                    splitDetail(history: history, allSections: allSections, totals: totals)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                accountList(history: history, allSections: allSections, sections: sections, totals: totals,
                            sidebar: false)
                    .ledgerReadableWidth()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        // The split page measures and lays out its own width, so the chrome
        // adds no readable column; the pushed list takes one above.
        .terminalPageChrome(String(localized: "账户"), isRoot: isRoot, showsTimeRange: true, actions: AnyView(
            Menu {
                Button("新建账户") { showingAddAccount = true }
                    .disabled(session.isReadOnlyLedger)
                    .accessibilityIdentifier("accounts-add-button")
                Button("账户对账") { showingReconciliationView = true }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 16)).foregroundStyle(BalancedPalette.ink).frame(width: 44, height: 44)
            }.accessibilityLabel("账户操作")
        ), readableWidth: nil, macActions: macActions)
        // Beside the list an account opened from elsewhere (a link, Pilot)
        // is selected there instead of pushed over the split.
        .navigationDestination(item: splits ? Binding<LedgerExternalAccount?>.constant(nil) : $session.externalAccount) { account in
            AccountDetailView(account: account.account, currency: account.currency)
        }
        .navigationDestination(item: $openedAccount) { opened in
            AccountDetailView(account: opened.account, currency: opened.currency)
        }
        .onChange(of: session.externalAccount, initial: true) { _, target in selectExternal(target) }
        .onChange(of: splits) { _, _ in selectExternal(session.externalAccount) }
        .sheet(isPresented: $showingAddAccount) { AddAccountView().ledgerPrivacyProtectedSheet() }
        .sheet(isPresented: $showingReconciliationView) { NavigationStack { ReconciliationView() } }
        .sheet(item: $selectedAccountForReconciliation) { row in
            SingleAccountReconciliationSheet(account: row.account, label: row.label, currency: row.nativeCurrency)
        }
    }

    private func selectExternal(_ target: LedgerExternalAccount?) {
        guard splits, let target else { return }
        selectedAccount = AccountSelection(account: target.account, currency: target.currency)
        session.externalAccount = nil
    }

    /// The account list: the whole page when narrow, the leading pane beside
    /// the detail when `sidebar`. There the net-worth figure and its chart
    /// move to the detail pane (the overview), and the list opens with one
    /// row that selects that overview.
    private func accountList(history: [LedgerNetWorthPoint], allSections: [AccountBalanceSection],
                             sections: [AccountBalanceSection], totals: BalanceSheetTotals,
                             sidebar: Bool) -> some View {
        LedgerUIListPage(make: { AccountListController() }, update: { controller in
            let rows = Dictionary(sections.flatMap(\.rows).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            controller.canReconcile = !session.isReadOnlyLedger
            controller.onRefresh = { [session] in await session.refresh() }
            controller.actions = AccountListActions(
                toggleAmounts: { session.toggleAmounts() },
                selectRange: { range in
                    LedgerFeedback.selection()
                    trendRange = range
                },
                selectFilter: { select(AccountFilterCategory.allCases[$0], in: allSections) },
                openOverview: { withLedgerAnimation(LedgerMotion.selection) { selectedAccount = nil } },
                toggleGroup: { groupExpansion.toggle($0) },
                open: { id in
                    guard let row = rows[id] else { return }
                    let selection = AccountSelection(account: row.account, currency: row.nativeCurrency)
                    if sidebar {
                        withLedgerAnimation(LedgerMotion.selection) { selectedAccount = selection }
                    } else {
                        openedAccount = selection
                    }
                },
                reconcile: { selectedAccountForReconciliation = rows[$0] })
            controller.show(listEntries(history: history, allSections: allSections, sections: sections, totals: totals, sidebar: sidebar),
                            textSize: LedgerTextSizeOverride.scaledValue(100, style: .body), typeSize: dynamicTypeSize)
        })
        .ledgerToast(session.errorMessage, onDismiss: session.dismissError)
    }

    private func select(_ filter: AccountFilterCategory, in allSections: [AccountBalanceSection]) {
        LedgerFeedback.selection()
        selectedFilter = filter
        // Picking one category means looking at its accounts: open the groups
        // it shows. 全部 leaves them as they are.
        if filter != .all {
            groupExpansion.expand(allSections.filter { filter.matches(section: $0) }.map(\.id))
        }
    }

    /// The rows of the list, top to bottom. A group is a header and, once
    /// open, one row per account, so every account keeps its swipe actions.
    private func listEntries(history: [LedgerNetWorthPoint], allSections: [AccountBalanceSection],
                             sections: [AccountBalanceSection], totals: BalanceSheetTotals, sidebar: Bool) -> [AccountListEntry] {
        var entries: [AccountListEntry] = []
        func add(_ item: AccountListItem, _ content: AccountListContent) { entries.append(.init(item: item, content: content)) }
        if sidebar {
            add(.overview, .row(overviewRow(totals, accountCount: allSections.reduce(0) { $0 + $1.rows.count })))
        } else {
            add(.worth, .worth(.init(title: netWorthTitle, minorUnits: totals.netWorth, currency: valuationCurrency,
                                     subtotal: balanceSheetSubtotalText(totals), amountsVisible: session.amountsVisible)))
            if history.count >= 2 {
                add(.trend, .trend(.init(points: trendRange.series(history), currency: valuationCurrency, amountsVisible: session.amountsVisible)))
                add(.range, .range(trendRange))
            }
        }
        add(.filters, .filters(AccountFilterCategory.allCases.map { filter in
            .init(title: filter.title,
                  count: allSections.filter { filter.matches(section: $0) }.reduce(0) { $0 + $1.rows.count },
                  selected: selectedFilter == filter)
        }, sidebar: sidebar))
        for section in sections {
            let expanded = groupExpansion.isExpanded(section.id)
            let total = groupTotal(section)
            add(.group(section.id), .group(.init(
                title: section.title, amount: session.amountsVisible ? groupAmount(total) : "••••••",
                share: holdsAssets(section) ? assetShareText(total, assets: totals.assets) : nil,
                expanded: expanded, sidebar: sidebar)))
            guard expanded else { continue }
            for (index, row) in section.rows.enumerated() {
                let selection = AccountSelection(account: row.account, currency: row.nativeCurrency)
                add(.account(row.id), .row(accountRow(row, place: sidebar
                    ? .sidebar(selected: selectedAccount == selection) : .card(last: index == section.rows.count - 1))))
            }
        }
        if sections.isEmpty { add(.empty, .empty) }
        return entries
    }

    private func accountRow(_ row: AccountBalanceRow, place: AccountListContent.Row.Place) -> AccountListContent.Row {
        let look = AccountRowLook(row: row)
        let period = row.periodBalancesAvailable
        var minHeight: CGFloat = 56
        if case .sidebar = place { minHeight = 48 }
        var content = AccountListContent.Row(
            identifier: "account-link-" + row.account + "-" + row.nativeCurrency, symbol: look.symbol, title: row.label,
            amount: figure(period ? row.closingValuation : row.valuation, row.valuationCurrency, showsCurrency: false),
            place: place, minHeight: minHeight)
        // The symbol already tells the kind of account; the line under the
        // name says whether its balance can be trusted.
        if let standing = session.accountStatus(for: row.account)?.standing {
            content.note = standing.text(currency: row.nativeCurrency, amountsVisible: session.amountsVisible)
            content.noteSymbol = standing.symbol
            content.noteToken = standing.token
        } else {
            content.note = look.kind ?? ""
        }
        if period, row.periodValuationMissing {
            let missing = String(localized: "缺少期间汇率")
            content.amount = .init(text: missing, spoken: missing, token: .expense)
            content.amountIsNote = true
        }
        if row.nativeCurrency != row.valuationCurrency {
            content.second = figure(period ? row.closingNativeAmount : row.nativeAmount, row.nativeCurrency, token: .meta)
        } else if period, !row.periodValuationMissing, row.periodValuationChange != 0 {
            let up = row.periodValuationChange > 0
            content.second = figure(row.periodValuationChange, row.valuationCurrency, prefix: up ? "+" : "",
                                    token: up ? .income : .ink, showsCurrency: false)
        }
        return content
    }

    /// `AmountLabel`'s words: the symbol left out is still spoken.
    private func figure(_ minorUnits: Int, _ currency: String, prefix: String = "", token: LedgerThemeToken = .ink,
                        showsCurrency: Bool = true) -> AccountListContent.Row.Figure {
        guard session.amountsVisible else {
            return .init(text: prefix + "••••••", spoken: prefix + String(localized: "金额已隐藏"), token: token)
        }
        let text = MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: showsCurrency).replacingOccurrences(of: "-", with: "−")
        return .init(text: prefix + text, spoken: prefix + MoneyText.format(minorUnits: minorUnits, currency: currency), token: token)
    }

    // MARK: Split (iPad and Mac)

    private var netWorthTitle: String {
        session.accountPeriodBalancesAvailable && (session.ledger?.periodAccountBalancesAvailable ?? false)
            ? String(localized: "期末净资产") : String(localized: "当前净资产")
    }

    /// The list's first row beside the detail: net worth, selecting the
    /// overview (trend and groups) in the detail pane.
    private func overviewRow(_ totals: BalanceSheetTotals, accountCount: Int) -> AccountListContent.Row {
        let worth = MoneyText.format(minorUnits: totals.netWorth, currency: valuationCurrency)
        return .init(identifier: "accounts-overview-row", symbol: "chart.line.uptrend.xyaxis", title: netWorthTitle,
                     note: String(localized: "\(accountCount) 个账户"),
                     amount: .init(text: session.amountsVisible ? worth : "••••••",
                                   spoken: session.amountsVisible ? worth : String(localized: "金额已隐藏")),
                     amountIsMedium: true, place: .sidebar(selected: selectedAccount == nil), minHeight: 0)
    }

    @ViewBuilder
    private func splitDetail(history: [LedgerNetWorthPoint], allSections: [AccountBalanceSection],
                             totals: BalanceSheetTotals) -> some View {
        if let selectedAccount {
            AccountDetailView(account: selectedAccount.account, currency: selectedAccount.currency, embedded: true)
                .id(selectedAccount)
        } else {
            overviewPane(history: history, allSections: allSections, totals: totals)
        }
    }

    /// The detail pane with no account selected: net worth with its trend
    /// at full width, then every group with its share of assets. A group
    /// opens itself in the list.
    private func overviewPane(history: [LedgerNetWorthPoint], allSections: [AccountBalanceSection],
                              totals: BalanceSheetTotals) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                netWorthHeader(totals)
                if history.count >= 2 {
                    AccountsNetWorthChart(points: trendRange.series(history), currency: valuationCurrency,
                                          amountsVisible: session.amountsVisible)
                        .frame(height: 260)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 16)
                    trendRangePicker
                        .frame(maxWidth: 480)
                        .padding(.top, 12)
                }
                groupSummary(allSections, assets: totals.assets)
                    .padding(.top, 32)
            }
            .padding(.horizontal, 32)
            .padding(.top, 16)
            .padding(.bottom, 32)
            .frame(maxWidth: LedgerLayout.regularContentWidth - 160, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(BalancedPalette.page)
        .refreshable { await session.refresh() }
    }

    private func groupSummary(_ allSections: [AccountBalanceSection], assets: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("账户分组").balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                Spacer(minLength: 8)
                Text("占资产").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
            .padding(.bottom, 10)
            .accessibilityAddTraits(.isHeader)
            BalancedPalette.rule.frame(height: 0.5)
            ForEach(allSections) { section in
                let total = groupTotal(section)
                Button {
                    withLedgerAnimation(LedgerMotion.disclose) {
                        selectedFilter = .all
                        groupExpansion.expand([section.id])
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(section.title).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(section.rows.count) 个账户").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                            .lineLimit(1)
                        Text(session.amountsVisible ? MoneyText.format(minorUnits: total, currency: valuationCurrency) : "••••••")
                            .balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit().foregroundStyle(BalancedPalette.ink)
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .frame(width: 160, alignment: .trailing)
                        Text(holdsAssets(section) ? groupShareText(total, assets: assets) : "—")
                            .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                            .frame(width: 64, alignment: .trailing)
                    }
                    .padding(.vertical, 12)
                    .frame(minHeight: 44)
                    .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint(Text("在列表中展开"))
            }
        }
    }

    /// A group's share of assets, masked with the amounts; a dash for a
    /// group that holds none (debts) or when there are no assets.
    private func groupShareText(_ total: Int, assets: Int) -> String {
        guard session.amountsVisible else { return "—" }
        guard total > 0, assets > 0 else { return "—" }
        return String(format: "%.1f%%", Double(total) / Double(assets) * 100)
    }

    // MARK: Net worth

    private func netWorthHeader(_ totals: BalanceSheetTotals) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(netWorthTitle)
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.meta)
                Spacer()
                Button { session.toggleAmounts() } label: {
                    Image(systemName: session.amountsVisible ? "eye" : "eye.slash")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(BalancedPalette.ink)
                        .frame(width: 44, height: 44)
                }.buttonStyle(.plain)
                    .accessibilityLabel(session.amountsVisible ? "隐藏金额" : "显示金额")
            }
            BalancedKeyTotalText.value(minorUnits: totals.netWorth, currency: valuationCurrency, color: BalancedPalette.ink, amountsVisible: session.amountsVisible,
                                       size: LedgerType.hero, currencyScale: 0.65)
                .lineLimit(1).minimumScaleFactor(0.5)
                .accessibilityLabel(session.amountsVisible ? MoneyText.format(minorUnits: totals.netWorth, currency: valuationCurrency) : String(localized: "金额已隐藏"))
            Text(balanceSheetSubtotalText(totals))
                .balancedFont(size: LedgerType.note)
                .monospacedDigit()
                .foregroundStyle(BalancedPalette.meta)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    /// "资产 x · 负债 y" under the net-worth figure.
    private func balanceSheetSubtotalText(_ totals: BalanceSheetTotals) -> String {
        let assetsLabel = String(localized: "资产"), liabilitiesLabel = String(localized: "负债")
        guard session.amountsVisible else { return "\(assetsLabel) •••••• · \(liabilitiesLabel) ••••••" }
        let assets = MoneyText.format(minorUnits: totals.assets, currency: valuationCurrency, showsCurrency: false)
        let liabilities = MoneyText.format(minorUnits: totals.liabilities, currency: valuationCurrency, showsCurrency: false)
        return "\(assetsLabel) \(assets) · \(liabilitiesLabel) \(liabilities)"
    }

    private var trendRangePicker: some View {
        HStack(spacing: 0) {
            ForEach(NetWorthTrendRange.allCases) { range in
                let selected = trendRange == range
                Button {
                    LedgerFeedback.selection()
                    withLedgerAnimation(LedgerMotion.segment) { trendRange = range }
                } label: {
                    Text(range.title)
                        .balancedFont(size: LedgerType.note, weight: .medium)
                        .lineLimit(1)
                        .foregroundStyle(selected ? BalancedPalette.ink : BalancedPalette.meta)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background {
                            if selected { Capsule().fill(BalancedPalette.sunken) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityIdentifier("net-worth-trend-range")
    }

    // MARK: Group cards

    private func groupTotal(_ section: AccountBalanceSection) -> Int {
        section.rows.filter { $0.periodBalancesAvailable ? !$0.periodValuationMissing : !$0.valuationMissing }
            .reduce(0) { $0 + ($1.periodBalancesAvailable ? $1.closingValuation : $1.valuation) }
    }

    /// A figure in the list: no symbol for the ledger's own currency.
    private func groupAmount(_ total: Int) -> String {
        (total < 0 ? "−" : "") + MoneyText.format(minorUnits: abs(total), currency: valuationCurrency, showsCurrency: false)
    }

    /// Only a group of assets has a share of them; spending, income, debts and
    /// equity do not.
    private func holdsAssets(_ section: AccountBalanceSection) -> Bool {
        section.rows.contains { $0.account.hasPrefix("Assets:") }
    }

    private func assetShareText(_ total: Int, assets: Int) -> String? {
        guard session.amountsVisible, total > 0, assets > 0 else { return nil }
        return String(localized: "占资产") + " " + String(format: "%.1f%%", Double(total) / Double(assets) * 100)
    }

}

/// Which account group cards are open. Every group starts collapsed, and the
/// choice lasts while the app runs: it lives outside the view, so leaving the
/// page (a tab switch, an iPad sidebar change) does not close the cards again.
/// It is not saved across launches.
@MainActor
final class AccountGroupExpansion: ObservableObject {
    static let shared = AccountGroupExpansion()
    @Published private(set) var expandedIDs: Set<String> = []

    func isExpanded(_ id: String) -> Bool { expandedIDs.contains(id) }

    func toggle(_ id: String) {
        if expandedIDs.contains(id) { expandedIDs.remove(id) } else { expandedIDs.insert(id) }
    }

    func expand(_ ids: [String]) {
        expandedIDs.formUnion(ids)
    }
}

/// Net-worth line for the accounts page: an area and a smoothed line, a dashed
/// baseline at the first visible value, and just enough labels to read the
/// scale and the span. The series is thinned per window before it arrives here,
/// so a wide range stays a shape instead of a dense ribbon. Labels mask with the
/// amounts — the silhouette still draws.
struct AccountsNetWorthChart: View {
    private struct Point: Identifiable {
        let id: String
        let date: Date
        let value: Double
    }

    private let data: [Point]
    private let lower: Double
    private let upper: Double
    private let spansYears: Bool
    private let currency: String
    private let amountsVisible: Bool

    init(points: [LedgerNetWorthPoint], currency: String, amountsVisible: Bool) {
        let parsed: [Point] = points.compactMap { point in
            guard let date = LedgerDateRange.parse(point.date) else { return nil }
            return Point(id: point.date, date: date, value: Double(point.netWorth))
        }
        data = parsed
        let minValue = parsed.map(\.value).min() ?? 0
        let maxValue = parsed.map(\.value).max() ?? 0
        let span = maxValue - minValue
        let pad = span > 0 ? span * 0.08 : max(abs(maxValue) * 0.01, 1)
        lower = minValue - pad
        upper = maxValue + pad
        let calendar = LedgerDateRange.calendar
        let startYear = parsed.first.map { calendar.component(.year, from: $0.date) }
        let endYear = parsed.last.map { calendar.component(.year, from: $0.date) }
        spansYears = startYear != endYear
        self.currency = currency
        self.amountsVisible = amountsVisible
    }

    /// Catmull-Rom (alpha 0.5, i.e. centripetal) keeps the line round without the
    /// cusps and loops a uniform spline makes on unevenly spaced points.
    private static let smoothing: InterpolationMethod = .catmullRom

    private var areaFill: LinearGradient {
        LinearGradient(colors: [BalancedPalette.chartAccent.opacity(0.18), BalancedPalette.chartAccent.opacity(0)],
                       startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        Chart {
            ForEach(data) { point in
                AreaMark(
                    x: .value("日期", point.date),
                    yStart: .value("下限", lower),
                    yEnd: .value("净资产", point.value)
                )
                .interpolationMethod(Self.smoothing)
                .foregroundStyle(areaFill)

                LineMark(
                    x: .value("日期", point.date),
                    y: .value("净资产", point.value)
                )
                .interpolationMethod(Self.smoothing)
                .foregroundStyle(BalancedPalette.chartAccent)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let first = data.first {
                RuleMark(y: .value("基准", first.value))
                    .foregroundStyle(BalancedPalette.ruleStrong)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
        }
        .chartYScale(domain: lower...upper)
        .chartXAxis { dateAxis }
        .chartYAxis { amountAxis }
        .chartLegend(.hidden)
        .ledgerChartReveal("net-worth")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("净资产趋势"))
        .accessibilityValue(Text(accessibilityValue))
    }

    /// Three date labels are enough to place a curve in time.
    @AxisContentBuilder
    private var dateAxis: some AxisContent {
        AxisMarks(position: .bottom, values: .automatic(desiredCount: 3)) { value in
            AxisValueLabel(collisionResolution: .disabled) {
                if let date = value.as(Date.self) {
                    axisLabel(Text(dateLabel(date)))
                }
            }
        }
    }

    /// Compact money on the trailing edge: a scale to read, not a figure.
    @AxisContentBuilder
    private var amountAxis: some AxisContent {
        AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
            AxisValueLabel {
                axisLabel(Text(amountLabel(value.as(Double.self))))
            }
        }
    }

    private func axisLabel(_ text: Text) -> some View {
        text
            .balancedFont(size: LedgerType.tiny)
            .monospacedDigit()
            .foregroundStyle(BalancedPalette.meta)
    }

    /// Axis money reads compact ("28.3w") because it is a scale, not a figure.
    private func amountLabel(_ value: Double?) -> String {
        guard amountsVisible else { return "••••" }
        guard let value, value.isFinite else { return "" }
        return MoneyText.formatCompact(minorUnits: Int(value.rounded()), currency: currency)
    }

    /// Months inside one year, year and month across several.
    private func dateLabel(_ date: Date) -> String {
        let month = LedgerDateRange.calendar.component(.month, from: date)
        guard spansYears else { return LedgerDateLabel.month(number: month) }
        let year = LedgerDateRange.calendar.component(.year, from: date) % 100
        return String(format: "%02d/%d", year, month)
    }

    private var accessibilityValue: String {
        amountsVisible ? accessibilitySpan : String(localized: "金额已隐藏")
    }

    private var accessibilitySpan: String {
        guard let first = data.first, let last = data.last else { return "" }
        let start = MoneyText.formatCompact(minorUnits: Int(first.value.rounded()), currency: currency)
        let end = MoneyText.formatCompact(minorUnits: Int(last.value.rounded()), currency: currency)
        return "\(first.id) \(start) 至 \(last.id) \(end)"
    }
}

enum AccountGroupSymbol {
    static func symbol(for group: String) -> String {
        switch group {
        case "cash": "wallet.bifold"
        case "credit": "creditcard"
        case "liability": "creditcard.trianglebadge.exclamationmark"
        case "wealth": "chart.line.uptrend.xyaxis"
        case "receivable": "arrow.down.left.circle"
        case "asset": "building.columns"
        case "expense": "cart"
        case "income": "arrow.down.circle"
        case "equity": "scalemass"
        default: "folder"
        }
    }

    static func title(for group: String) -> String {
        switch group {
        case "cash": String(localized: "现金与支付")
        case "credit": String(localized: "信用账户")
        case "liability": String(localized: "负债")
        case "wealth": String(localized: "储蓄与资产")
        case "receivable": String(localized: "应收")
        case "asset": String(localized: "资产")
        case "expense": String(localized: "支出账户")
        case "income": String(localized: "收入账户")
        case "equity": String(localized: "权益")
        default: String(localized: "其他")
        }
    }
}

struct AccountDetailView: View {
    @EnvironmentObject private var session: LedgerSession
    let account: String
    let currency: String
    /// Shown beside 账户's list on a wide iPad or Mac window: the page draws
    /// no bar of its own (账户's bar stays).
    var embedded = false
    /// The detail's own width, read only when `embedded`.
    @State private var paneWidth: CGFloat = 0

    /// Beside the list and wide enough: the balance card beside the trend.
    private var sideBySide: Bool {
        embedded && LedgerWideLayout.accountDetailSideBySide(paneWidth: paneWidth, isPhone: LedgerWideLayout.isPhone)
    }

    @State private var detail: LedgerAccountDetail?
    @State private var errorMessage: String?
    @State private var reloadToken = 0
    @State private var showingReconcileSheet = false
    @State private var asksPilot = false
    @State private var localWindow: LedgerSession.LocalAccountWindow?
    @State private var completeTrend: LocalAccountTrendScan.Result?
    @State private var trendError: String?
    @State private var pageLoading = false
    /// Rows appended by scrolling. `detail` always describes the accumulated page,
    /// so the hero and row count keep matching what is on screen.
    @State private var accumulatedRows: [LedgerAccountDetailRow] = []
    @State private var loadedRowIDs: Set<String> = []
    @State private var reachedRowCap = false
    static let historyRowCap = 1_000
    @State private var active = false
    @State private var completedRequest: AccountDetailRequestKey?
    @State private var completedTrendRequest: AccountDetailRequestKey?
    // The local trend panel is swapped for a loading row on every range change,
    // save and return from a pushed row; the reveal still plays only once here.
    @State private var chartReveals = LedgerChartRevealMemory()
    private var displayedRange: LedgerDateRange {
        guard session.isLocal, let completedRequest else { return session.selectedRange }
        return .init(start: completedRequest.start, end: completedRequest.end, preset: .custom)
    }

    private var readable: Bool {
        session.phase == .ready && !session.privacyShielded && !session.isRangeLoading
            && !session.isValuationCurrencyLoading && !session.transactionMutationStates.values.contains(.pending)
    }
    /// The account's name from the ledger, before its page is read.
    private var knownLabel: String? {
        session.ledger?.accounts.first { $0.account == account }?.label
    }
    private var trendKey: AccountDetailRequestKey {
        var key = requestKey
        key.page = 0
        return key
    }

    private var requestKey: AccountDetailRequestKey {
        AccountDetailRequestKey(
            account: account,
            currency: currency,
            start: session.selectedRange.start,
            end: session.selectedRange.end,
            reloadToken: reloadToken,
            revision: session.isLocal ? session.localTransactionPresentationRevision : nil,
            invalidation: session.isLocal ? session.localGlobalSearchInvalidation : 0,
            readable: session.isLocal ? readable : true,
            active: session.isLocal ? active : true,
            page: 0
        )
    }

    var body: some View {
        Group {
            if let detail {
                detailContent(detail)
            } else if let cached = session.cachedLocalAccountDetail(account: account, currency: currency) {
                detailContent(cached)
            } else if let errorMessage {
                VStack(spacing: LedgerSpacing.lg) {
                    EmptyLedgerState(
                        icon: "exclamationmark.triangle",
                        title: String(localized: "账户详情加载失败"),
                        detail: errorMessage
                    )
                    Button("重新加载") {
                        reloadToken += 1
                    }
                    .font(.system(.body, design: .default, weight: .semibold))
                    .foregroundStyle(BalancedPalette.onFill)
                    .padding(.horizontal, LedgerSpacing.xl)
                    .frame(minHeight: 44)
                    .background(BalancedPalette.fill)
                    .clipShape(RoundedRectangle(cornerRadius: LedgerRadius.md, style: .continuous))
                    .buttonStyle(PressScaleButtonStyle())
                    .padding(.bottom, LedgerSpacing.xxl)
                }
            } else {
                // Blank at first: a local page is usually read before the push ends.
                LedgerLoadingView(title: String(localized: "正在加载账户详情"), layout: .page)
            }
        }
        .environment(\.ledgerChartRevealMemory, chartReveals)
        .background(BalancedPalette.page)
        .modifier(AccountDetailChrome(embedded: embedded, title: detail?.label ?? knownLabel ?? String(localized: "账户详情")))
        .ledgerAskPilot(isPresented: $asksPilot, about: .account(
            account: account, label: detail?.label ?? knownLabel ?? account, currency: currency))
        .sheet(isPresented: $showingReconcileSheet, onDismiss: {
            reloadToken += 1
        }) {
            SingleAccountReconciliationSheet(
                account: account,
                label: detail?.label,
                currency: currency
            )
        }
        .task(id: requestKey) {
            if session.isLocal { await loadLocalPage() }
            else { await load(replacingContent: detail == nil) }
        }
        .task(id: trendKey) { if session.isLocal { await loadLocalTrend() } }
        .onAppear {
            active = true
            if let cached = session.cachedLocalAccountTrend(account: account, currency: currency) {
                completeTrend = cached
                completedTrendRequest = trendKey
            }
        }
        .onDisappear { active = false }
        .onChange(of: readable) { _, allowed in
            if session.isLocal && !allowed {
                detail = nil; localWindow = nil; completeTrend = nil; completedRequest = nil; completedTrendRequest = nil
                errorMessage = nil; trendError = nil
            }
        }
        .onChange(of: session.selectedRange) { _, _ in resetHistory() }
        .onChange(of: session.localTransactionPresentationRevision) { _, _ in resetHistory() }
    }

    private func detailContent(_ detail: LedgerAccountDetail) -> some View {
        let accountLabels = TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        let visibleRows: [LedgerAccountDetailRow] = session.isLocal && !accumulatedRows.isEmpty ? accumulatedRows : detail.rows
        let history = LedgerAccountDetail.history(
            rows: session.isLocal ? visibleRows : Array(detail.rows.reversed()),
            assertions: detail.assertions?.rows ?? [],
            complete: !session.isLocal || (localWindow != nil && localWindow?.continuation == nil))
        return ScrollView {
            LazyVStack(spacing: LedgerSpacing.md) {
                if sideBySide {
                    HStack(alignment: .top, spacing: LedgerSpacing.lg) {
                        AccountDetailHero(
                            detail: detail,
                            range: displayedRange,
                            onReconcile: session.isReadOnlyLedger ? nil : { showingReconcileSheet = true }
                        )
                        .frame(width: 320)
                        VStack(spacing: LedgerSpacing.md) { trendBlock(detail) }
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    AccountDetailHero(
                        detail: detail,
                        range: displayedRange,
                        onReconcile: session.isReadOnlyLedger ? nil : { showingReconcileSheet = true }
                    )
                    trendBlock(detail)
                }

                if session.agentIsTab {
                    LedgerAskPilotRow(title: String(localized: "问 Pilot 这个账户")) { asksPilot = true }
                }

                HStack(alignment: .firstTextBaseline) {
                    Text("账户流水")
                        .balancedFont(size: LedgerType.body, weight: .semibold)
                        .foregroundStyle(BalancedPalette.ink)
                    Spacer()
                    Text("\(session.isLocal && !accumulatedRows.isEmpty ? accumulatedRows.count : (localWindow?.page.rowCount ?? detail.rows.count)) 笔")
                        .balancedFont(size: LedgerType.note)
                        .monospacedDigit()
                        .foregroundStyle(BalancedPalette.meta)
                }
                .padding(.top, LedgerSpacing.md)

                if history.isEmpty {
                    VStack(spacing: LedgerSpacing.sm) {
                        Image(systemName: "tray")
                            .font(.system(size: 22, weight: .regular))
                            .foregroundStyle(BalancedPalette.meta)
                        Text("这个账户暂无关联流水。")
                            .balancedFont(size: LedgerType.note)
                            .foregroundStyle(BalancedPalette.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // By position: a date can recur if the rows are not strictly in order.
                        ForEach(Array(history.enumerated()), id: \.offset) { _, entry in
                            switch entry {
                            case let .assertion(assertion):
                                AccountAssertionRow(assertion: assertion, currency: detail.currency,
                                                    isLatest: assertion == detail.assertions?.latest && detail.assertions?.coveredBy == nil,
                                                    transactionsSince: detail.assertions?.transactionsSince ?? 0)
                            case let .day(date, rows):
                                AccountHistoryDayHeader(date: date)
                                ForEach(rows) { row in
                                    NavigationLink {
                                        TransactionDetailView(transaction: row.transaction)
                                    } label: {
                                        AccountHistoryRow(row: row, currency: detail.currency, accountLabels: accountLabels)
                                    }
                                    .buttonStyle(PressScaleButtonStyle())
                                    .ledgerTransactionActions(row.transaction)
                                    .disabled(session.isLocal && pageLoading)
                                    .accessibilityIdentifier("account-history-row-" + row.transaction.id)
                                }
                            }
                        }
                    }
                }
                if session.isLocal, let localWindow, localWindow.continuation != nil, !reachedRowCap {
                    historyLoadMore
                } else if session.isLocal, reachedRowCap {
                    Text("已加载 \(accumulatedRows.count) 笔，缩小时间范围可以看得更远。")
                        .font(.system(.footnote, design: .default))
                        .foregroundStyle(BalancedPalette.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, LedgerSpacing.sm)
                }
            }
            .padding(LedgerSpacing.lg)
            .padding(.bottom, LedgerSpacing.xxl)
            .ledgerAdaptivePageWidth()
        }
        .ledgerToast(errorMessage.map { text in
            LedgerToast(message: text, action: session.isLocal ? .init(title: String(localized: "重试")) { reloadToken += 1 } : nil) {
                errorMessage = nil
            }
        })
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if embedded { paneWidth = width }
        }
        .refreshable {
            if session.isLocal { resetHistory(); reloadToken += 1 }
            else { await load(replacingContent: false) }
        }
    }

    @ViewBuilder
    private func trendBlock(_ detail: LedgerAccountDetail) -> some View {
        if session.isLocal {
            if let completeTrend, completedTrendRequest == trendKey {
                AccountBalanceTrendPanel(detail: completeTrend.detail, range: session.selectedRange,
                    completePoints: completeTrend.points, assertions: detail.assertions)
            } else if let trendError {
                Text("余额趋势读取失败：\(trendError)").foregroundStyle(.secondary)
                Button("重试余额趋势") { reloadToken += 1 }
            } else {
                AccountBalanceTrendPlaceholder(assertions: detail.assertions)
            }
        } else {
            AccountBalanceTrendPanel(detail: detail, range: session.selectedRange, assertions: detail.assertions)
        }
    }

    /// Tail of the account history. Appearing appends the next window in place, so
    /// the reader keeps its position; tapping retries a stalled fetch.
    private var historyLoadMore: some View {
        let busy = pageLoading
        return Button {
            guard !busy else { return }
            Task { await appendLocalPage() }
        } label: {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().controlSize(.small).tint(BalancedPalette.secondary)
                    Text("正在加载更多流水…")
                } else {
                    Image(systemName: "arrow.down.circle").font(.system(size: 14))
                    Text("继续加载")
                }
            }
            .font(.system(.footnote, design: .default))
            .foregroundStyle(BalancedPalette.secondary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .padding(.top, LedgerSpacing.sm)
        .onAppear {
            guard !busy else { return }
            Task { await appendLocalPage() }
        }
        .accessibilityIdentifier("account-history-load-more")
        .accessibilityLabel(busy ? "正在加载更多账户流水" : "继续加载更多账户流水")
    }

    private func resetHistory() {
        accumulatedRows = []
        loadedRowIDs = []
        reachedRowCap = false
    }

    /// Append the next bounded page of history without replacing what is visible.
    private func appendLocalPage() async {
        guard active, readable, !pageLoading, let localWindow,
              let continuation = localWindow.continuation,
              accumulatedRows.count < Self.historyRowCap else { return }
        let key = requestKey
        pageLoading = true
        errorMessage = nil
        defer { if key == requestKey { pageLoading = false } }
        do {
            let window = try await session.localAccountWindow(account: account, currency: currency,
                continuation: continuation, order: .desc)
            guard !Task.isCancelled, key == requestKey, readable else { return }
            for row in window.page.detail.rows where !loadedRowIDs.contains(row.id) {
                accumulatedRows.append(row)
                loadedRowIDs.insert(row.id)
            }
            reachedRowCap = accumulatedRows.count >= Self.historyRowCap
            self.localWindow = window
        } catch {
            if !Task.isCancelled, key == requestKey {
                errorMessage = error is CancellationError ? String(localized: "账户读取已中断，请重新加载。") : error.localizedDescription
            }
        }
    }

    private func loadLocalPage() async {
        guard active, readable else { return }
        let key = requestKey
        pageLoading = true
        errorMessage = nil
        defer { if key == requestKey { pageLoading = false } }
        do {
            // Always load the first page of the window; further pages append from here.
            let window = try await session.localAccountWindow(account: account, currency: currency,
                continuation: nil, order: .desc)
            guard !Task.isCancelled, key == requestKey, readable else { return }
            localWindow = window
            detail = window.page.detail
            accumulatedRows = window.page.detail.rows
            loadedRowIDs = Set(window.page.detail.rows.map(\.id))
            reachedRowCap = accumulatedRows.count >= Self.historyRowCap
            completedRequest = key
        } catch {
            if !Task.isCancelled, key == requestKey {
                errorMessage = error is CancellationError ? String(localized: "账户读取已中断，请重新加载。") : error.localizedDescription
            }
        }
    }

    private func loadLocalTrend() async {
        guard active, readable else { return }
        let key = trendKey
        trendError = nil
        do {
            let result = try await session.localAccountTrend(account: account, currency: currency,
                forceRefresh: key.reloadToken != 0 && completedTrendRequest?.reloadToken != key.reloadToken)
            guard !Task.isCancelled, key == trendKey, readable else { return }
            completeTrend = result
            completedTrendRequest = key
        } catch {
            if !Task.isCancelled, key == trendKey {
                completeTrend = nil
                trendError = error is CancellationError ? String(localized: "读取已中断，请重试。") : error.localizedDescription
            }
        }
    }

    private func load(replacingContent: Bool = true) async {
        if replacingContent {
            detail = nil
        }
        errorMessage = nil
        do {
            let updatedDetail = try await session.accountDetail(for: account, currency: currency)
            guard !Task.isCancelled else { return }
            detail = updatedDetail
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// The account detail's bar when pushed; none beside 账户's list, whose bar
/// already carries the period and the page's actions. 校对 sits in the
/// balance card either way, so the bar holds only the period and sync.
private struct AccountDetailChrome: ViewModifier {
    let embedded: Bool
    let title: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content.terminalPageChrome(title, compactTitle: String(localized: "账户详情"), isRoot: false,
                                       showsTimeRange: true)
        }
    }
}

private struct AccountDetailRequestKey: Hashable {
    let account: String
    let currency: String
    let start: String
    let end: String
    let reloadToken: Int
    let revision: UUID?
    let invalidation: Int
    let readable: Bool
    let active: Bool
    var page: Int
}

private struct AccountDetailHero: View {
    @EnvironmentObject private var session: LedgerSession
    let detail: LedgerAccountDetail
    let range: LedgerDateRange
    var onReconcile: (() -> Void)? = nil

    private var openingBalance: Int {
        detail.openingBalance ?? detail.rows.first.map { $0.balance - $0.change } ?? detail.currentBalance
    }

    private var closingBalance: Int {
        detail.closingBalance ?? detail.rows.last?.balance ?? openingBalance
    }

    private var periodChange: Int {
        detail.periodChange ?? (closingBalance - openingBalance)
    }

    private var isLiability: Bool { detail.account.hasPrefix("Liabilities:") }

    /// 核对 is the card's main action while part of the balance is unverified,
    /// and a small one beside the path otherwise.
    private var asksToReconcile: Bool { detail.active && detail.assertions.map { !$0.isSettled } == true }

    /// Alias (when it differs from the label), group and currency.
    private var subtitle: String {
        var parts: [String] = []
        if let alias = detail.alias, alias != detail.label { parts.append(alias) }
        parts.append(AccountGroupSymbol.title(for: detail.group))
        parts.append(detail.currency)
        return parts.joined(separator: " · ")
    }

    private var changeColor: Color {
        periodChange > 0 ? BalancedPalette.income : BalancedPalette.secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: LedgerSpacing.md) {
                Image(systemName: AccountGroupSymbol.symbol(for: detail.group))
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(BalancedPalette.ink)
                    .frame(width: 40, height: 40)
                    .background(BalancedPalette.page, in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(detail.label)
                        .balancedFont(size: LedgerType.body, weight: .semibold)
                        .foregroundStyle(BalancedPalette.ink)
                        .lineLimit(2)
                    Text(subtitle)
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.meta)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !detail.active {
                    Text("已关闭")
                        .balancedFont(size: LedgerType.note, weight: .medium)
                        .foregroundStyle(BalancedPalette.secondary)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 24)
                        .background(BalancedPalette.page, in: Capsule(style: .continuous))
                }
            }

            Text(isLiability ? "期末待还" : "期末余额")
                .balancedFont(size: LedgerType.note, weight: .medium)
                .foregroundStyle(BalancedPalette.meta)
                .padding(.top, 24)
            BalancedKeyTotalText.value(
                minorUnits: closingBalance,
                currency: detail.currency,
                color: BalancedPalette.ink,
                amountsVisible: session.amountsVisible,
                size: LedgerType.hero,
                currencyScale: 0.65
            )
            .tracking(-0.8)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.top, 2)
            .accessibilityLabel(session.amountsVisible
                ? MoneyText.format(minorUnits: closingBalance, currency: detail.currency)
                : String(localized: "金额已隐藏"))

            HStack(spacing: LedgerSpacing.sm) {
                HStack(spacing: 3) {
                    Image(systemName: periodChange > 0 ? "arrow.up.right" : periodChange < 0 ? "arrow.down.right" : "equal")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(changeColor)
                        .accessibilityHidden(true)
                    AmountLabel(
                        minorUnits: abs(periodChange),
                        currency: detail.currency,
                        prefix: periodChange > 0 ? "+" : periodChange < 0 ? "−" : "",
                        font: BalancedWeight.medium.font(size: LedgerType.note, relativeTo: .caption),
                        color: changeColor
                    )
                    .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(minHeight: 24)
                .background(changeColor.opacity(0.12), in: Capsule(style: .continuous))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("期间变化"))

                HStack(spacing: 4) {
                    Text("期初")
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.meta)
                    AmountLabel(
                        minorUnits: openingBalance,
                        currency: detail.currency,
                        font: BalancedWeight.text.font(size: LedgerType.note, relativeTo: .caption),
                        color: BalancedPalette.secondary
                    )
                    .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
            .padding(.top, 10)

            if let assertions = detail.assertions {
                BalancedPalette.rule.frame(height: 0.5).padding(.vertical, 16)
                AccountAssertionBreakdown(assertions: assertions, currency: detail.currency)
                if let onReconcile, asksToReconcile {
                    Button("核对当前余额", action: onReconcile)
                        .buttonStyle(.balanced(.primary))
                        .padding(.top, 16)
                        .accessibilityIdentifier("account-reconcile")
                }
            }

            BalancedPalette.rule.frame(height: 0.5).padding(.top, 18)

            HStack(alignment: .center, spacing: LedgerSpacing.md) {
                Text(detail.account)
                    .balancedMono(size: LedgerType.note)
                    .foregroundStyle(BalancedPalette.meta)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let onReconcile, !asksToReconcile {
                    Button(action: onReconcile) {
                        Label("校对", systemImage: "checkmark.seal")
                            .balancedFont(size: LedgerType.note, weight: .medium)
                            .foregroundStyle(BalancedPalette.ink)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                            .background(BalancedPalette.page, in: Capsule(style: .continuous))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityLabel("校对余额")
                }
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 8)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
    }
}

/// Holds the trend panel's place while the complete trend is read, so the
/// history below it does not move when the chart arrives.
private struct AccountBalanceTrendPlaceholder: View {
    @EnvironmentObject private var session: LedgerSession
    let assertions: LedgerAccountAssertions?

    /// Whether the panel will add its note on the unverified part; that
    /// depends on the assertions alone once there is a line to draw.
    private var showsNote: Bool {
        LedgerAssertedTrend(points: [.init(date: "", balance: 0)], assertions: assertions).lastVerifiedIndex != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("余额趋势")
                .balancedFont(size: LedgerType.body, weight: .semibold)
                .foregroundStyle(BalancedPalette.ink)
                .frame(minHeight: 22)
            LedgerLoadingView(title: String(localized: "正在读取完整余额趋势…"), layout: .page)
                .frame(height: session.amountsVisible ? 170 : 160)
            if session.amountsVisible, showsNote {
                Text("虚线部分尚未核对")
                    .balancedFont(size: LedgerType.note)
                    .hidden()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
    }
}

private struct AccountBalanceTrendPanel: View {
    @EnvironmentObject private var session: LedgerSession
    let detail: LedgerAccountDetail
    let range: LedgerDateRange
    var completePoints: [LedgerAccountBalanceTrendPoint]? = nil
    var assertions: LedgerAccountAssertions? = nil

    @State private var selectedIndex: Int?

    private var points: [LedgerAccountBalanceTrendPoint] {
        completePoints ?? detail.balanceTrend(in: range, maxPoints: 180)
    }

    private var axis: LedgerChartAxis {
        LedgerChartAxis(labels: points.map(\.date), referenceLabel: points.first?.date)
    }

    /// The value scale: the balances' own range with a little air, so a
    /// large balance that barely moves still reads as a line, not a block.
    private var yDomain: ClosedRange<Double> {
        let values = points.map { Double($0.balance) }
        guard let low = values.min(), let high = values.max() else { return 0...1 }
        let span = max(high - low, max(abs(high) / 50, 100))
        return (low - span * 0.18)...(high + span * 0.12)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: LedgerSpacing.md) {
                Text("余额趋势")
                    .balancedFont(size: LedgerType.body, weight: .semibold)
                    .foregroundStyle(BalancedPalette.ink)
                Spacer(minLength: 0)
                headerReading
            }
            .frame(minHeight: 22)

            if points.isEmpty {
                trendEmptyState
            } else if session.amountsVisible {
                trendChart
                if LedgerAssertedTrend(points: points, assertions: assertions).lastVerifiedIndex != nil {
                    Text("虚线部分尚未核对")
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.meta)
                }
            } else {
                hiddenTrendState
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
    }

    /// The touched day's balance while the chart is held, else the span drawn.
    @ViewBuilder
    private var headerReading: some View {
        if session.amountsVisible, let selectedIndex, points.indices.contains(selectedIndex) {
            let point = points[selectedIndex]
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(point.date.replacingOccurrences(of: "-", with: "/"))
                    .balancedFont(size: LedgerType.note)
                    .monospacedDigit()
                    .foregroundStyle(BalancedPalette.meta)
                AmountLabel(
                    minorUnits: point.balance,
                    currency: detail.currency,
                    font: BalancedWeight.medium.font(size: LedgerType.note, relativeTo: .footnote),
                    color: BalancedPalette.ink
                )
                .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("account-balance-chart-selection")
        } else {
            Text(rangeLabel)
                .balancedFont(size: LedgerType.note)
                .monospacedDigit()
                .foregroundStyle(BalancedPalette.meta)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var trendChart: some View {
        let domain = yDomain
        let points = points
        let axis = axis
        let asserted = LedgerAssertedTrend(points: points, assertions: assertions)
        return Chart {
            ForEach(Array(points.enumerated()), id: \.element.id) { index, point in
                let x = axis.position(at: index)
                AreaMark(
                    x: .value("日期", x),
                    yStart: .value("基线", domain.lowerBound),
                    yEnd: .value("余额", Double(point.balance))
                )
                .foregroundStyle(LinearGradient(
                    colors: [BalancedPalette.chartAccent.opacity(0.14), BalancedPalette.chartAccent.opacity(0)],
                    startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.stepEnd)

                if index <= asserted.lastVerifiedIndex ?? .max {
                    LineMark(
                        x: .value("日期", x),
                        y: .value("余额", Double(point.balance)),
                        series: .value("核对", "verified")
                    )
                    .foregroundStyle(BalancedPalette.chartAccent)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.stepEnd)
                }
                // Both parts share the last verified point, so the line does not break.
                if let last = asserted.lastVerifiedIndex, index >= last {
                    LineMark(
                        x: .value("日期", x),
                        y: .value("余额", Double(point.balance)),
                        series: .value("核对", "open")
                    )
                    .foregroundStyle(BalancedPalette.edge)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [3, 5]))
                    .interpolationMethod(.stepEnd)
                }
            }

            if asserted.markerDate != nil, let last = asserted.lastVerifiedIndex, points.indices.contains(last) {
                PointMark(x: .value("日期", axis.position(at: last)), y: .value("余额", Double(points[last].balance)))
                    .foregroundStyle(BalancedPalette.income)
                    .symbolSize(56)
            }

            if let selectedIndex, points.indices.contains(selectedIndex) {
                let point = points[selectedIndex]
                let x = axis.position(at: selectedIndex)
                RuleMark(x: .value("选中日期", x))
                    .foregroundStyle(BalancedPalette.ruleStrong)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                PointMark(x: .value("选中日期", x), y: .value("选中余额", Double(point.balance)))
                    .foregroundStyle(BalancedPalette.chartAccent)
                    .symbolSize(48)
            }
        }
        .chartXScale(domain: axis.domain)
        .chartYScale(domain: domain)
        .chartXAxis {
            AxisMarks(position: .bottom, values: axis.tickPositions(maxCount: 5)) { value in
                AxisValueLabel(collisionResolution: .disabled) {
                    if let position = value.as(Double.self) {
                        Text(axis.shortLabel(nearestTo: position))
                            .balancedFont(size: LedgerType.tiny)
                            .monospacedDigit()
                            .foregroundStyle(BalancedPalette.meta)
                    }
                }
            }
        }
        .chartYAxis(.hidden)
        .chartOverlay { proxy in selectionOverlay(proxy: proxy) }
        .ledgerChartReveal("balance-trend")
        .privacySensitive()
        .accessibilityLabel("账户余额趋势图，可点按或拖动查看数据")
        .accessibilityValue(axis.usesTimeScale ? "真实时间轴" : "有序分类轴")
        .accessibilityIdentifier("account-balance-trend-chart")
        .frame(height: 170)
    }

    private var trendEmptyState: some View {
        HStack(spacing: LedgerSpacing.md) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(.headline, design: .default, weight: .medium))
                .foregroundStyle(BalancedPalette.ink)
            Text("有账户流水后，这里会显示每日结余趋势。")
                .font(.system(.footnote, design: .default))
                .foregroundStyle(BalancedPalette.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
    }

    private var hiddenTrendState: some View {
        VStack(spacing: LedgerSpacing.sm) {
            Image(systemName: "eye.slash")
                .font(.system(.headline, design: .default, weight: .medium))
                .foregroundStyle(BalancedPalette.ink)
            Text("余额趋势已隐藏")
                .font(.system(.footnote, design: .default, weight: .medium))
                .foregroundStyle(BalancedPalette.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 160, alignment: .center)
    }

    /// The dates the line covers, which for a local ledger may run past the period.
    private var rangeLabel: String {
        let start = (points.first?.date ?? range.start).replacingOccurrences(of: "-", with: "/")
        let end = (points.last?.date ?? range.end).replacingOccurrences(of: "-", with: "/")
        return start == end ? start : "\(start) – \(end)"
    }

    /// A tap picks a day and a sideways drag moves along them. The drag waits
    /// for some distance, so a swipe that starts on the chart scrolls the page.
    private func selectionOverlay(proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { select(at: $0.location, proxy: proxy, geometry: geometry) })
                .gesture(DragGesture(minimumDistance: 16).onChanged { select(at: $0.location, proxy: proxy, geometry: geometry) })
        }
    }

    private func select(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let plotFrame = proxy.plotFrame else { return }
        let frame = geometry[plotFrame]
        let x = location.x - frame.minX
        guard x >= 0, x <= frame.width, let position: Double = proxy.value(atX: x) else { return }
        selectedIndex = axis.nearestIndex(to: position)
    }
}

private struct AccountHistoryRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let row: LedgerAccountDetailRow
    let currency: String
    let accountLabels: [String: String]

    private var title: String {
        if !row.payee.isEmpty { return row.payee }
        if !row.narration.isEmpty { return row.narration }
        return String(localized: "未命名交易")
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: LedgerSpacing.md))
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .balancedFont(size: LedgerType.body, weight: .text)
                    .foregroundStyle(BalancedPalette.ink)
                    .lineLimit(2)
                TransactionContextLine(transaction: row.transaction, accountLabels: accountLabels)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // As in 流水: only money in takes colour, money out keeps ink and a minus.
            VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
                AmountLabel(
                    minorUnits: abs(row.change),
                    currency: currency,
                    prefix: row.change > 0 ? "+" : row.change < 0 ? "−" : "",
                    font: BalancedWeight.medium.font(size: LedgerType.body, relativeTo: .body),
                    color: row.change > 0 ? BalancedPalette.income : BalancedPalette.ink
                )
                .lineLimit(1)
                HStack(spacing: 3) {
                    Text("余额")
                        .balancedFont(size: LedgerType.note)
                        .foregroundStyle(BalancedPalette.meta)
                    AmountLabel(
                        minorUnits: row.balance,
                        currency: currency,
                        font: BalancedWeight.text.font(size: LedgerType.note, relativeTo: .caption),
                        color: BalancedPalette.meta
                    )
                    .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A day in the account's history: date and weekday, then a rule to the edge,
/// as 流水's day headings read.
private struct AccountHistoryDayHeader: View {
    let date: String

    private var parts: (date: String, weekday: String) {
        guard let day = LedgerDateRange.parse(date) else { return (date, "") }
        let components = LedgerDateRange.calendar.dateComponents([.year, .month, .day, .weekday], from: day)
        guard let year = components.year, let month = components.month, let dayNumber = components.day,
              let weekday = components.weekday else { return (date, "") }
        let thisYear = LedgerDateRange.calendar.component(.year, from: Date())
        let label = year == thisYear
            ? String(format: "%02d/%02d", month, dayNumber)
            : String(format: "%d/%02d/%02d", year, month, dayNumber)
        return (label, LedgerDateLabel.weekday(number: weekday))
    }

    var body: some View {
        let parts = parts
        HStack(alignment: .center, spacing: 10) {
            (Text(parts.date).font(BalancedWeight.semibold.font(size: LedgerType.note, relativeTo: .caption)).foregroundColor(BalancedPalette.secondary)
             + Text(" " + parts.weekday).font(BalancedWeight.regular.font(size: LedgerType.note, relativeTo: .caption)).foregroundColor(BalancedPalette.meta))
                .monospacedDigit()
            BalancedPalette.rule.frame(height: 0.5)
        }
        .frame(minHeight: 20)
        .padding(.top, 12)
        .padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
    }
}

/// An account's symbol and kind, guessed from its path, name and group.
private struct AccountRowLook {
    let row: AccountBalanceRow

    var symbol: String {
        let act = row.account.lowercased()
        if act.contains("alipay") || row.label.contains("支付宝") {
            return "a.square.fill"
        }
        if act.contains("wechat") || act.contains("wx") || row.label.contains("微信") {
            return "message.fill"
        }
        if act.contains("card") || act.contains("credit") || row.label.contains("信用卡") {
            return "creditcard.fill"
        }
        if act.contains("bank") || row.label.contains("银行") || row.label.contains("储蓄") {
            return "building.columns.fill"
        }
        if act.contains("cash") || row.label.contains("现金") {
            return "banknote.fill"
        }
        if act.contains("invest") || act.contains("stock") || act.contains("fund") || row.label.contains("基金") || row.label.contains("股票") {
            return "chart.line.uptrend.xyaxis"
        }
        return AccountGroupSymbol.symbol(for: row.group)
    }

    /// A short Chinese account type, guessed from the same path/label/group
    /// signals the symbol uses. `nil` hides the subtitle line.
    var kind: String? {
        let act = row.account.lowercased(), label = row.label
        func has(_ keys: String...) -> Bool { keys.contains { act.contains($0) } }
        if has("huabei", "baitiao") || label.contains("花呗") || label.contains("白条") { return String(localized: "信用支付") }
        if has("credit") || label.contains("信用卡") { return String(localized: "信用卡") }
        if has("alipay", "wechat", "wx", "wallet", "paypal") || label.contains("支付宝") || label.contains("微信") || label.contains("钱包") {
            return String(localized: "电子钱包")
        }
        if has("loan", "mortgage") || label.contains("贷款") || label.contains("房贷") { return String(localized: "贷款") }
        if has("fund") || label.contains("基金") { return String(localized: "基金") }
        if has("stock", "broker") || label.contains("股票") || label.contains("证券") { return String(localized: "股票") }
        if has("bank", "checking", "saving", "debit") || label.contains("银行") || label.contains("储蓄") { return String(localized: "储蓄卡") }
        if has("cash") || label.contains("现金") { return String(localized: "现金") }
        if has("invest") || label.contains("理财") || label.contains("投资") { return String(localized: "理财") }
        if has("receivable") || label.contains("应收") || label.contains("借出") { return String(localized: "应收") }
        switch row.group {
        case "credit": return String(localized: "信用卡")
        case "receivable": return String(localized: "应收")
        case "wealth": return String(localized: "理财")
        default: return nil
        }
    }
}
