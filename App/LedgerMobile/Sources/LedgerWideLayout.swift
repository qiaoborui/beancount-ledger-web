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
