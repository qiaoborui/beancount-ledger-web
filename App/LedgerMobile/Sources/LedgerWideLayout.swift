import Foundation

/// The width decisions of the wide (iPad and Mac window) layouts, kept apart
/// from the views so they can be tested. Every decision takes `isPhone`
/// first: an iPhone, in any orientation, keeps its one-column pages however
/// wide its screen is in landscape. Widths are the page's own width in
/// points (`onGeometryChange`) or its content column
/// (`ledgerReadableContentWidth`), as each function says.
enum LedgerWideLayout {
    /// 收支分析 and 投资: the widest their content column runs.
    static let analysisContentWidth: CGFloat = 1120
    /// 搜索: the widest its result column runs.
    static let searchContentWidth: CGFloat = 1120
    /// 设置 and the pages it opens: one centred column of grouped rows.
    static let settingsContentWidth: CGFloat = 680
    /// From this page width 账户 shows its list beside the selected account.
    static let accountsSplitMinWidth: CGFloat = 900
    /// The account list's width beside the detail.
    static let accountListMinWidth: CGFloat = 300
    static let accountListMaxWidth: CGFloat = 360
    /// From this content width a report sets its sections in two columns.
    static let twoColumnMinWidth: CGFloat = 960
    /// From this content width 投资's holdings read as a table.
    static let tableMinWidth: CGFloat = 720
    /// From this content width 搜索's results read as columns (date, payee,
    /// category, accounts, amount); they need more room than holdings.
    static let searchColumnsMinWidth: CGFloat = 900
    /// From this width the account detail beside the list puts its balance
    /// card beside the trend instead of above it.
    static let accountDetailSideBySideMinWidth: CGFloat = 820

    /// 账户 as list | detail instead of a list that pushes the detail.
    static func splitsAccounts(width: CGFloat, isPhone: Bool) -> Bool {
        !isPhone && width >= accountsSplitMinWidth
    }

    /// The account list takes about a third of the page, within its bounds.
    static func accountListWidth(pageWidth: CGFloat) -> CGFloat {
        min(max((pageWidth * 0.3).rounded(.down), accountListMinWidth), accountListMaxWidth)
    }

    /// How many columns of sections a report sets in a content column this
    /// wide; nil (an iPhone, or a page outside the readable column) is one.
    static func columns(contentWidth: CGFloat?, isPhone: Bool) -> Int {
        guard !isPhone, let contentWidth, contentWidth >= twoColumnMinWidth else { return 1 }
        return 2
    }

    /// Holdings as a table instead of stacked rows.
    static func usesColumns(contentWidth: CGFloat?, isPhone: Bool) -> Bool {
        guard !isPhone, let contentWidth else { return false }
        return contentWidth >= tableMinWidth
    }

    /// Search results as aligned columns instead of two-line rows.
    static func usesSearchColumns(contentWidth: CGFloat?, isPhone: Bool) -> Bool {
        guard !isPhone, let contentWidth else { return false }
        return contentWidth >= searchColumnsMinWidth
    }

    /// The account detail beside the list: balance card beside the trend.
    static func accountDetailSideBySide(paneWidth: CGFloat, isPhone: Bool) -> Bool {
        !isPhone && paneWidth >= accountDetailSideBySideMinWidth
    }
}

/// One row of 投资's holdings table on a wide page: the holding's own
/// figures plus what the table derives from them, computed once so the
/// columns, the allocation chart and the tests read the same values.
struct InvestmentHoldingTableRow: Identifiable, Equatable {
    let id: String
    /// The commodity's name, or its symbol when it has none.
    let name: String
    /// The symbol under the name; empty when the name already is the symbol.
    let symbol: String
    let quantity: Double
    let accountCount: Int
    let cost: Int?
    let marketValue: Int?
    /// Market value minus cost; nil when either is missing.
    let profit: Int?
    /// Profit over cost; nil without a positive cost.
    let profitRatio: Double?
    /// Market value over the portfolio's; nil without a valuation.
    let share: Double?

    init(holding: LedgerInvestmentHolding, totalMarketValue: Int) {
        id = holding.id
        let trimmedName = holding.commodityName.trimmingCharacters(in: .whitespacesAndNewlines)
        name = trimmedName.isEmpty ? holding.commodity : trimmedName
        symbol = name == holding.commodity ? "" : holding.commodity
        quantity = holding.totalQuantity
        accountCount = holding.accountCount
        cost = holding.totalCostValueCny
        marketValue = holding.totalMarketValueCny
        if let cost = holding.totalCostValueCny, let market = holding.totalMarketValueCny {
            profit = market - cost
            profitRatio = cost > 0 ? Double(market - cost) / Double(cost) : nil
        } else {
            profit = nil
            profitRatio = nil
        }
        if let market = holding.totalMarketValueCny, totalMarketValue > 0 {
            share = Double(market) / Double(totalMarketValue)
        } else {
            share = nil
        }
    }

    /// Largest market value first; holdings without a valuation follow, by
    /// name, so the table reads like the allocation it sits beside.
    static func rows(_ summary: LedgerInvestmentSummary) -> [InvestmentHoldingTableRow] {
        summary.holdings
            .map { InvestmentHoldingTableRow(holding: $0, totalMarketValue: summary.totalMarketValueCny) }
            .sorted { lhs, rhs in
                switch (lhs.marketValue, rhs.marketValue) {
                case let (left?, right?) where left != right: return left > right
                case (.some, nil): return true
                case (nil, .some): return false
                default: return lhs.name < rhs.name
                }
            }
    }

    /// The allocation chart's bars: the largest `limit` holdings with a
    /// share, and the rest folded into one remainder share (nil when nothing
    /// is left over).
    static func allocation(_ rows: [InvestmentHoldingTableRow], limit: Int = 6)
        -> (shown: [InvestmentHoldingTableRow], remainder: Double?) {
        let valued = rows.filter { ($0.share ?? 0) > 0 }
        let shown = Array(valued.prefix(limit))
        let rest = valued.dropFirst(limit).reduce(0) { $0 + ($1.share ?? 0) }
        return (shown, rest > 0 ? rest : nil)
    }
}
