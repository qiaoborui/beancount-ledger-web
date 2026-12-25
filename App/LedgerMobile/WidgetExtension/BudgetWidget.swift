import SwiftUI
import WidgetKit

struct BudgetWidget: Widget {
    let kind = "LedgerBudgetWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ImportStatusProvider()) { entry in
            BudgetWidgetView(entry: entry)
        }
        .configurationDisplayName("预算")
        .description("本月还能花多少，每天可花多少，哪几类花得快。")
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
            if let snapshot = entry.snapshot, let budget = snapshot.budget, let today = budget.day(now: entry.date) {
                if budget.total > 0 {
                    content(budget, today: today, updated: snapshot.updatedAt)
                } else {
                    LedgerWidgetUnavailableView(title: String(localized: "预算"),
                        reason: .message(String(localized: "还没有预算"), detail: String(localized: "点一下，按平时的花法定一份")))
                }
            } else {
                LedgerWidgetUnavailableView(title: String(localized: "预算"))
            }
        }
        .widgetURL(URL(string: "ledger://budget"))
        .containerBackground(for: .widget) { LedgerWidgetColors.sunken }
    }

    private var tone: LedgerWidgetTone { LedgerWidgetTone(renderingMode) }

    private func content(_ budget: LedgerWidgetBudgetSnapshot, today: (day: Int, days: Int), updated: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerWidgetHeader(title: String(localized: "预算"), detail: String(localized: "还有 \(today.days - today.day + 1) 天"))
            if (familyOverride ?? family) == .systemMedium {
                HStack(spacing: 12) {
                    summary(budget, today: today).frame(maxWidth: .infinity, alignment: .leading)
                    Rectangle().fill(tone.rule).frame(width: 1)
                    categories(budget).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.top, 10).frame(maxHeight: .infinity, alignment: .top)
            } else {
                summary(budget, today: today).padding(.top, 10)
                Spacer(minLength: 0)
            }
            LedgerWidgetFooter(date: updated, now: entry.date)
        }
    }

    private func summary(_ budget: LedgerWidgetBudgetSnapshot, today: (day: Int, days: Int)) -> some View {
        let over = budget.remaining < 0
        return VStack(alignment: .leading, spacing: 4) {
            Text(over ? "本月超出" : "本月还能花").font(LedgerWidgetFont.text(10))
                .foregroundStyle(over ? tone.expense : tone.secondary).lineLimit(1)
            LedgerWidgetAmount(amount: MoneyText.magnitude(budget.remaining), currency: budget.currency, size: 23)
            bar(ratio: Double(budget.used) / Double(budget.total), over: over, mark: Double(today.day) / Double(today.days), height: 4)
                .padding(.vertical, 3)
            if let perDay = budget.perDay(now: entry.date) {
                Text("每天可花 \(MoneyText.formatWidget(minorUnits: perDay, currency: budget.currency))")
                    .font(LedgerWidgetFont.text(10)).monospacedDigit().foregroundStyle(tone.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8).privacySensitive()
            }
        }
    }

    private func categories(_ budget: LedgerWidgetBudgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(budget.categories) { category in
                let figure = MoneyText.formatWidget(minorUnits: MoneyText.magnitude(category.amount - category.used), currency: budget.currency)
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        Text(category.label).foregroundStyle(tone.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(category.isOver ? "超 \(figure)" : "剩 \(figure)").monospacedDigit()
                            .foregroundStyle(category.isOver ? tone.expense : tone.ink).lineLimit(1)
                    }.font(LedgerWidgetFont.text(10))
                    bar(ratio: Double(category.used) / Double(max(category.amount, 1)), over: category.isOver, mark: nil, height: 2)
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
