import SwiftUI

/// 预算 on the overview: what is left, how far along the month it is, and the
/// categories that are over or ahead of the days. Draws nothing without
/// budgets; a tap opens 预算 on the same month.
struct OverviewBudgetSection: View {
    /// Read, not observed, as the page reads it.
    let session: LedgerSession
    let month: String
    /// Changes with the ledger revision, the day and the month.
    let refreshKey: String
    let amountsVisible: Bool
    @State private var overview: LedgerBudgetOverview?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let overview, overview.report.month == month, overview.total > 0 {
                Button { session.budgetRequest = LedgerBudgetRequest(month: month) } label: {
                    content(overview).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("打开预算")
                .accessibilityIdentifier("overview-budget")
            }
        }
        .task(id: refreshKey) {
            guard let next = try? await session.budget(month: month), !Task.isCancelled else { return }
            overview = next
        }
    }

    private func content(_ overview: LedgerBudgetOverview) -> some View {
        let over = overview.remaining < 0, current = overview.day != nil
        let label = current
            ? over ? String(localized: "本月超出") : String(localized: "本月还能花")
            : over ? String(localized: "这个月超出") : String(localized: "这个月省下")
        let names = LedgerBudgetNames(session)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text("预算").balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
                Spacer(minLength: 0)
                Text(verbatim: figure(overview.used) + " / " + figure(overview.total))
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(EdgeInsets(top: LedgerSpace.section, leading: 0, bottom: LedgerSpace.medium, trailing: 0))
            HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.medium) {
                Text(label).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink)
                Spacer(minLength: 0)
                Text(figure(MoneyText.magnitude(overview.remaining))).balancedFont(size: LedgerType.title, weight: .medium)
                    .monospacedDigit().foregroundStyle(over ? BalancedPalette.expense : BalancedPalette.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            bar(overview).padding(.vertical, 10)
            if let left = overview.daysLeft, let perDay = overview.perDay {
                Text("还有 \(left) 天，每天可花 \(figure(perDay))")
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
            ForEach(overview.attention.prefix(3)) { line in
                HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.medium) {
                    Text(names.title(line.account)).foregroundStyle(BalancedPalette.ink)
                    Spacer(minLength: 0)
                    Text(status(line)).monospacedDigit()
                        .foregroundStyle(line.isOver ? BalancedPalette.expense : BalancedPalette.secondary)
                }
                .balancedFont(size: LedgerType.body)
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.vertical, 11)
                .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
                .padding(.top, line == overview.attention.first ? 10 : 0)
            }
        }
        .padding(.horizontal, LedgerSpace.page)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Spent of the budget, with a mark at today.
    private func bar(_ overview: LedgerBudgetOverview) -> some View {
        GeometryReader { proxy in
            let ratio = amountsVisible ? min(1, max(0, Double(overview.used) / Double(overview.total))) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(BalancedPalette.ruleStrong).frame(height: 6)
                Capsule().fill(overview.remaining < 0 ? BalancedPalette.expense : BalancedPalette.chartAccent)
                    .frame(width: proxy.size.width * ratio, height: 6)
                if let progress = overview.progress {
                    Capsule().fill(BalancedPalette.ink).frame(width: 2, height: 14)
                        .offset(x: min(proxy.size.width * progress, proxy.size.width - 2))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    private func status(_ line: LedgerBudgetLine) -> String {
        let amount = figure(MoneyText.magnitude(line.remaining))
        guard !line.isOver else { return String(localized: "超 \(amount)") }
        guard amountsVisible else { return String(localized: "剩 \(amount)") }
        let share = line.ratio.formatted(.percent.precision(.fractionLength(0)).locale(LedgerLocale.current))
        return String(localized: "已用 \(share)，剩 \(amount)")
    }

    private func figure(_ minorUnits: Int) -> String {
        LedgerBudgetText.figure(minorUnits, currency: overview?.report.currency ?? "CNY", visible: amountsVisible)
    }
}
