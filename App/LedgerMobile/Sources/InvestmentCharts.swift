import Charts
import SwiftUI

/// How 投资 prints its figures. Hidden amounts mask money, quantities and
/// percentages alike; a commodity's price is public and stays.
enum InvestmentFigure {
    static let hidden = "••••••"

    /// Money in `currency`. The page's own currency goes without its symbol,
    /// the others keep theirs.
    static func money(_ minorUnits: Int?, currency: String, page: String, visible: Bool, signed: Bool = false) -> String {
        guard let minorUnits else { return "—" }
        guard visible else { return hidden }
        let sign = minorUnits < 0 ? "−" : signed && minorUnits > 0 ? "+" : ""
        return sign + MoneyText.format(minorUnits: abs(minorUnits), currency: currency, showsCurrency: currency != page)
    }

    static func percent(_ ratio: Double?, visible: Bool, signed: Bool = true) -> String {
        guard let ratio, ratio.isFinite else { return "—" }
        guard visible else { return "••••" }
        let sign = ratio < 0 ? "−" : signed && ratio > 0 ? "+" : ""
        return sign + String(format: "%.1f%%", abs(ratio) * 100)
    }

    static func quantity(_ quantity: Double, visible: Bool) -> String {
        visible ? quantity.formatted(.number.precision(.fractionLength(0...4)).locale(LedgerLocale.current)) : "••••"
    }

    /// A unit price, with the digits a fund's net value needs.
    static func price(_ amount: Double, currency: String) -> String {
        MoneyText.currencySymbol(for: currency) + amount.formatted(.number.precision(.fractionLength(2...4)).locale(LedgerLocale.current))
    }

    static func rate(_ rate: Double) -> String {
        rate.formatted(.number.precision(.fractionLength(4)).locale(LedgerLocale.current))
    }

    /// "1 USD = 7.0200 CNY"
    static func rateLine(_ rate: LedgerPortfolioRate, into currency: String) -> String {
        "1 \(rate.currency) = \(Self.rate(rate.rate)) \(currency)"
    }

    static func day(_ date: String) -> String {
        LedgerDateRange.parse(date).map(LedgerDateLabel.yearMonthDay) ?? date
    }

    /// A gain is green and a loss red; nothing gained, unknown or hidden is grey.
    static func color(_ gain: Int?, visible: Bool) -> Color {
        guard visible, let gain, gain != 0 else { return BalancedPalette.secondary }
        return gain > 0 ? BalancedPalette.income : BalancedPalette.expense
    }
}

/// 3月 / 6月 / 1年 / 全部 under a chart.
struct InvestmentSpanPicker: View {
    @Binding var span: LedgerPortfolioSpan

    var body: some View {
        LedgerCardSegments(options: LedgerPortfolioSpan.allCases, selection: $span, title: title,
                           identifier: { "investments-span-\($0.rawValue)" })
    }

    private func title(_ span: LedgerPortfolioSpan) -> String {
        switch span {
        case .threeMonths: String(localized: "3个月")
        case .sixMonths: String(localized: "6个月")
        case .year: String(localized: "1年")
        case .all: String(localized: "全部")
        }
    }
}

/// The first, middle and last day of a chart, along its foot.
struct InvestmentChartDates: View {
    let dates: [String]

    private var shown: [String] {
        guard let first = dates.first, let last = dates.last, dates.count > 1 else { return dates }
        guard dates.count > 2, let start = LedgerDayNumber.of(first), let end = LedgerDayNumber.of(last) else { return [first, last] }
        let middle = dates.min { abs((LedgerDayNumber.of($0) ?? 0) * 2 - start - end) < abs((LedgerDayNumber.of($1) ?? 0) * 2 - start - end) }
        return [first, middle ?? first, last]
    }

    var body: some View {
        let shown = shown
        HStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, date in
                if index > 0 { Spacer(minLength: 8) }
                Text(label(date, spansYears: shown.first?.prefix(4) != shown.last?.prefix(4)))
                    .balancedFont(size: LedgerType.tiny).monospacedDigit()
                    .foregroundStyle(BalancedPalette.meta)
            }
        }
        .accessibilityHidden(true)
    }

    private func label(_ date: String, spansYears: Bool) -> String {
        guard let day = LedgerDateRange.parse(date) else { return date }
        return spansYears ? String(date.prefix(7)).replacingOccurrences(of: "-", with: "/") : LedgerDateLabel.monthDay(day)
    }
}

/// 市值 over 投入: the ink line is what the holdings were worth, the dashed one
/// what had been put in, and the tint between them is the gain or the loss.
struct InvestmentTrendChart: View {
    let points: [LedgerPortfolioChartPoint]
    /// The day under the finger, on the chart's axis of days.
    @Binding var selection: Double?

    private var domain: ClosedRange<Double> { LedgerPortfolioChart.domain(points.flatMap { [$0.value, $0.cost] }) }
    private var span: ClosedRange<Double> { (points.first?.day ?? 0)...max(points.last?.day ?? 1, (points.first?.day ?? 0) + 1) }
    private var marked: LedgerPortfolioChartPoint? {
        guard let selection, let index = LedgerPortfolioChart.nearest(selection, in: points) else { return points.last }
        return points[index]
    }

    var body: some View {
        Chart {
            gapMarks
            costLine
            valueLine
            markedDay
        }
        .chartXScale(domain: span)
        .chartYScale(domain: domain)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartXSelection(value: $selection)
        .ledgerChartReveal("investments")
        .privacySensitive()
    }

    @ChartContentBuilder private var gapMarks: some ChartContent {
        ForEach(LedgerPortfolioChart.gaps(points)) { gap in
            ForEach(Array(gap.points.enumerated()), id: \.offset) { _, point in
                AreaMark(x: .value("日期", point.day), yStart: .value("投入", point.cost), yEnd: .value("市值", point.value),
                         series: .value("区间", "gap-\(gap.id)"))
                    .foregroundStyle((gap.isGain ? BalancedPalette.chartIncome : BalancedPalette.chartExpense).opacity(0.16))
            }
        }
    }

    @ChartContentBuilder private var costLine: some ChartContent {
        ForEach(points, id: \.day) { point in
            LineMark(x: .value("日期", point.day), y: .value("投入", point.cost), series: .value("区间", "cost"))
                .foregroundStyle(BalancedPalette.chartMuted)
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
    }

    @ChartContentBuilder private var valueLine: some ChartContent {
        ForEach(points, id: \.day) { point in
            LineMark(x: .value("日期", point.day), y: .value("市值", point.value), series: .value("区间", "value"))
                .foregroundStyle(BalancedPalette.chartAccent)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }

    /// The day under the finger, or a dot on the latest one.
    @ChartContentBuilder private var markedDay: some ChartContent {
        if let marked {
            if selection != nil {
                RuleMark(x: .value("日期", marked.day))
                    .foregroundStyle(BalancedPalette.ruleStrong)
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            PointMark(x: .value("日期", marked.day), y: .value("市值", marked.value))
                .foregroundStyle(BalancedPalette.chartAccent)
                .symbolSize(40)
        }
    }
}

/// A holding's price with its purchases as dots and its average cost dashed.
struct InvestmentPriceChart: View {
    struct Mark: Identifiable {
        let id: Int
        let day: Double
        let amount: Double
    }

    let prices: [Mark]
    let purchases: [Mark]
    let averageCost: Double?

    private var domain: ClosedRange<Double> {
        LedgerPortfolioChart.domain(prices.map(\.amount) + purchases.map(\.amount) + (averageCost.map { [$0] } ?? []))
    }

    var body: some View {
        Chart {
            if let averageCost {
                RuleMark(y: .value("平均成本", averageCost))
                    .foregroundStyle(BalancedPalette.chartMuted)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
            ForEach(prices) { price in
                LineMark(x: .value("日期", price.day), y: .value("价格", price.amount))
                    .foregroundStyle(BalancedPalette.chartAccent)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            ForEach(purchases) { purchase in
                PointMark(x: .value("日期", purchase.day), y: .value("价格", purchase.amount))
                    .foregroundStyle(BalancedPalette.chartIncome)
                    .symbolSize(44)
            }
        }
        .chartXScale(domain: (prices.first?.day ?? 0)...max(prices.last?.day ?? 1, (prices.first?.day ?? 0) + 1))
        .chartYScale(domain: domain)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisValueLabel {
                    if let amount = value.as(Double.self) {
                        Text(amount.formatted(.number.precision(.fractionLength(0...3)).locale(LedgerLocale.current)))
                            .balancedFont(size: LedgerType.tiny).monospacedDigit()
                            .foregroundStyle(BalancedPalette.meta)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .ledgerChartReveal("investment-price")
    }
}

/// One entry of a chart's key: a stroke or a dot, and what it stands for.
struct InvestmentChartKey: View {
    enum Mark { case line, dashed, dot }
    let mark: Mark
    let title: String

    var body: some View {
        HStack(spacing: LedgerSpace.tight) {
            switch mark {
            case .line:
                Capsule().fill(BalancedPalette.chartAccent).frame(width: 14, height: 2)
            case .dashed:
                InvestmentDash().stroke(BalancedPalette.chartMuted, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .frame(width: 14, height: 2)
            case .dot:
                Circle().fill(BalancedPalette.chartIncome).frame(width: 7, height: 7)
            }
            Text(title).balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct InvestmentDash: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// A holding's last year of prices, small enough for its row.
struct InvestmentSparkline: View {
    let prices: [LedgerPortfolioPrice]

    var body: some View {
        InvestmentSparklineShape(points: LedgerPortfolioChart.sparkline(prices))
            .stroke(BalancedPalette.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            .accessibilityHidden(true)
    }
}

private struct InvestmentSparklineShape: Shape {
    let points: [(x: Double, y: Double)]

    func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: 1, dy: 2)
        return Path { path in
            path.addLines(points.map { CGPoint(x: box.minX + box.width * $0.x, y: box.maxY - box.height * $0.y) })
        }
    }
}
