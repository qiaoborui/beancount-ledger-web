import SwiftUI

/// 预算 on the overview: the budget put first, and the others that are over or
/// ahead of the days. Draws nothing without budgets; a tap opens 预算.
struct OverviewBudgetSection: View {
    /// Read, not observed, as the page reads it.
    let session: LedgerSession
    /// Changes with the ledger revision, the day and the budget put first.
    let refreshKey: String
    let amountsVisible: Bool
    @State private var overview: LedgerBudgetOverview?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let overview, let lead = overview.lead {
                Button { session.budgetRequest = LedgerBudgetRequest() } label: {
                    content(overview, lead).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("打开预算")
                .accessibilityIdentifier("overview-budget")
            }
        }
        .task(id: refreshKey) {
            guard let next = try? await session.budget(), !Task.isCancelled else { return }
            overview = next
        }
    }

    private func content(_ overview: LedgerBudgetOverview, _ lead: LedgerBudgetEntry) -> some View {
        let names = LedgerBudgetNames(session), over = lead.line.isOver, title = names.title(lead.line)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.small) {
                Text("预算").balancedFont(size: LedgerType.title, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                Spacer(minLength: 0)
                Text("已用 \(figure(lead.line.used, lead)) / \(figure(lead.line.limit, lead))")
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(EdgeInsets(top: LedgerSpace.section, leading: 0, bottom: LedgerSpace.medium, trailing: 0))
            HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.medium) {
                Text(over ? "\(title)超出" : "\(title)还剩").balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                Spacer(minLength: 0)
                Text(figure(MoneyText.magnitude(lead.line.remaining), lead)).balancedFont(size: LedgerType.title, weight: .medium)
                    .monospacedDigit().foregroundStyle(over ? BalancedPalette.expense : BalancedPalette.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            LedgerBudgetBar(entry: lead, visible: amountsVisible).padding(.vertical, 10)
            Text(note(lead)).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            ForEach(overview.attention.prefix(3)) { entry in
                HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.medium) {
                    Text(names.title(entry.line)).foregroundStyle(BalancedPalette.ink)
                    Spacer(minLength: 0)
                    Text(status(entry)).monospacedDigit()
                        .foregroundStyle(entry.line.isOver ? BalancedPalette.expense : BalancedPalette.secondary)
                }
                .balancedFont(size: LedgerType.body)
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.vertical, 11)
                .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
                .padding(.top, entry == overview.attention.first ? 10 : 0)
            }
        }
        .padding(.horizontal, LedgerSpace.page)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ entry: LedgerBudgetEntry) -> String {
        let when = LedgerBudgetText.when(entry)
        return LedgerBudgetText.pace(entry) { figure($0, entry) }.map { when + String(localized: "，") + $0 } ?? when
    }

    private func status(_ entry: LedgerBudgetEntry) -> String {
        let amount = figure(MoneyText.magnitude(entry.line.remaining), entry)
        guard !entry.line.isOver else { return String(localized: "超 \(amount)") }
        guard amountsVisible else { return String(localized: "剩 \(amount)") }
        let share = entry.line.ratio.formatted(.percent.precision(.fractionLength(0)).locale(LedgerLocale.current))
        return String(localized: "已用 \(share)，剩 \(amount)")
    }

    private func figure(_ minorUnits: Int, _ entry: LedgerBudgetEntry) -> String {
        LedgerBudgetText.figure(minorUnits, currency: entry.line.currency, home: overview?.report.currency ?? "CNY", visible: amountsVisible)
    }
}
