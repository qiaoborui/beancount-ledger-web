import UIKit

extension LedgerUIOverviewBudget {
    /// 预算 on the overview: the budget put first, and the others that are over
    /// or ahead of the days. Nothing without budgets; a tap opens 预算.
    @MainActor
    init?(_ overview: LedgerBudgetOverview, session: LedgerSession, visible: Bool, insets: NSDirectionalEdgeInsets, open: @escaping () -> Void) {
        guard let lead = overview.lead else { return nil }
        let names = LedgerBudgetNames(session), title = names.title(lead.line), over = lead.line.isOver
        func figure(_ minorUnits: Int, _ entry: LedgerBudgetEntry) -> String {
            LedgerBudgetText.figure(minorUnits, currency: entry.line.currency, home: overview.report.currency, visible: visible)
        }
        func status(_ entry: LedgerBudgetEntry) -> String {
            let amount = figure(MoneyText.magnitude(entry.line.remaining), entry)
            guard !entry.line.isOver else { return String(localized: "超 \(amount)") }
            guard visible else { return String(localized: "剩 \(amount)") }
            let share = entry.line.ratio.formatted(.percent.precision(.fractionLength(0)).locale(LedgerLocale.current))
            return String(localized: "已用 \(share)，剩 \(amount)")
        }
        let when = LedgerBudgetText.when(lead)
        self.init(
            used: String(localized: "已用 \(figure(lead.line.used, lead)) / \(figure(lead.line.limit, lead))"),
            title: over ? String(localized: "\(title)超出") : String(localized: "\(title)还剩"),
            amount: figure(MoneyText.magnitude(lead.line.remaining), lead), over: over,
            progress: LedgerUIBudgetProgress(lead, visible: visible),
            note: LedgerBudgetText.pace(lead) { figure($0, lead) }.map { when + String(localized: "，") + $0 } ?? when,
            others: overview.attention.prefix(3).map { Line(title: names.title($0.line), status: status($0), over: $0.line.isOver) },
            insets: insets, tap: LedgerUIFormAction { open() })
    }
}
