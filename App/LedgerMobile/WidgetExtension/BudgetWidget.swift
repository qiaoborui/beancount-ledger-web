import SwiftUI
import WidgetKit

struct BudgetWidget: Widget {
    let kind = "LedgerBudgetWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ImportStatusProvider()) { entry in
            BudgetWidgetView(entry: entry)
        }
        .configurationDisplayName("预算")
        .description("置顶的预算还剩多少，每天可花多少，其他几条花得快不快。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// A locked device keeps this layout and masks the figures; bars are shapes,
/// which `privacySensitive` leaves visible, so they empty instead.
struct BudgetWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: ImportStatusEntry
    var familyOverride: WidgetFamily?

    var body: some View {
        Group {
            if let snapshot = entry.snapshot, let budget = snapshot.budget {
                let items = budget.current(now: entry.date)
                if let lead = items.first {
                    content(lead, others: Array(items.dropFirst()), updated: snapshot.updatedAt)
                } else if budget.items.isEmpty {
                    LedgerWidgetUnavailableView(title: String(localized: "预算"),
                        reason: .message(String(localized: "还没有预算"), detail: String(localized: "点一下，按平时的花法定一份")))
                } else {
                    LedgerWidgetUnavailableView(title: String(localized: "预算"))
                }
            } else {
                LedgerWidgetUnavailableView(title: String(localized: "预算"))
            }
        }
        .widgetURL(URL(string: "ledger://budget"))
        .containerBackground(for: .widget) { LedgerWidgetColors.sunken }
    }

    private var tone: LedgerWidgetTone { LedgerWidgetTone(renderingMode) }

    private func content(_ lead: LedgerWidgetBudgetSnapshot.Item, others: [LedgerWidgetBudgetSnapshot.Item], updated: Date) -> some View {
        let today = lead.day(now: entry.date)
        return VStack(alignment: .leading, spacing: 0) {
            LedgerWidgetHeader(title: String(localized: "预算"), detail: String(localized: "还有 \(today.map { $0.days - $0.day + 1 } ?? 0) 天"))
            if (familyOverride ?? family) == .systemMedium, !others.isEmpty {
                HStack(spacing: 12) {
                    summary(lead, today: today).frame(maxWidth: .infinity, alignment: .leading)
                    Rectangle().fill(tone.rule).frame(width: 1)
                    list(others).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.top, 10).frame(maxHeight: .infinity, alignment: .top)
            } else {
                summary(lead, today: today).padding(.top, 10)
                Spacer(minLength: 0)
            }
            LedgerWidgetFooter(date: updated, now: entry.date)
        }
    }

    private func summary(_ budget: LedgerWidgetBudgetSnapshot.Item, today: (day: Int, days: Int)?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(budget.isOver ? "\(budget.label)超出" : "\(budget.label)还能花").font(LedgerWidgetFont.text(10))
                .foregroundStyle(budget.isOver ? tone.expense : tone.secondary).lineLimit(1)
            LedgerWidgetAmount(amount: MoneyText.magnitude(budget.remaining), currency: budget.currency, size: 23)
            bar(ratio: budget.ratio, over: budget.isOver, mark: budget.fixed ? nil : today.map { Double($0.day) / Double($0.days) }, height: 4)
                .padding(.vertical, 3)
            if !budget.isOver, let perDay = budget.perDay(now: entry.date) {
                Text("每天可花 \(MoneyText.formatWidget(minorUnits: perDay, currency: budget.currency))")
                    .font(LedgerWidgetFont.text(10)).monospacedDigit().foregroundStyle(tone.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8).privacySensitive()
            }
        }
    }

    private func list(_ budgets: [LedgerWidgetBudgetSnapshot.Item]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(budgets) { budget in
                let figure = MoneyText.formatWidget(minorUnits: MoneyText.magnitude(budget.remaining), currency: budget.currency)
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        Text(budget.label).foregroundStyle(tone.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(budget.isOver ? "超 \(figure)" : "剩 \(figure)").monospacedDigit()
                            .foregroundStyle(budget.isOver ? tone.expense : tone.ink).lineLimit(1)
                    }.font(LedgerWidgetFont.text(10))
                    bar(ratio: budget.ratio, over: budget.isOver, mark: nil, height: 2)
                }.privacySensitive()
            }
        }
    }

    /// Spent of the budget, with a mark at today.
    private func bar(ratio: Double, over: Bool, mark: Double?, height: CGFloat) -> some View {
        GeometryReader { bounds in
            let width = bounds.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(tone.ruleStrong).frame(height: height)
                Rectangle().fill(over ? tone.expense : tone.ink)
                    .frame(width: redactionReasons.isEmpty ? width * min(max(ratio, 0), 1) : 0, height: height)
                    .widgetAccentable()
                if let mark {
                    Rectangle().fill(over ? tone.ink : tone.expense).frame(width: 2, height: height + 6)
                        .offset(x: min(width * mark, width - 2))
                }
            }.frame(maxHeight: .infinity)
        }
        .frame(height: mark == nil ? height : height + 6)
        .accessibilityHidden(true)
    }
}
