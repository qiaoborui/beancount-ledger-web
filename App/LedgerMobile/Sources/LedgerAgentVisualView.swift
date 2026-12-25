#if os(iOS)
import Charts
import SwiftUI

/// Draws a `visual` block from a reply: headline numbers, interactive charts,
/// rankings, sortable tables with expandable rows, comparisons, tab switchers
/// and follow-up buttons, all native and in the page's ink. Links go through
/// the screen's `openURL`, which routes `ledger://` pages; follow-ups call
/// `onAsk` with the question the model prepared.
struct LedgerAgentVisualView: View {
    let visual: LedgerAgentVisual
    var onAsk: (String) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if visual.title != nil || visual.subtitle != nil {
                VStack(alignment: .leading, spacing: 3) {
                    if let title = visual.title {
                        Text(verbatim: title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(LedgerAgentPalette.ink)
                    }
                    if let subtitle = visual.subtitle {
                        Text(verbatim: subtitle).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            LedgerAgentVisualBlocks(blocks: visual.blocks, unit: visual.unit, onAsk: onAsk)
        }
        .padding(.top, 12)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { LedgerAgentPalette.ruleStrong.frame(height: 1) }
        .accessibilityIdentifier("ledger-agent-visual")
    }
}

/// Stands in for a chart or visual the reply is still writing, so its JSON
/// never shows as text. It sits under the blocks already drawn, or opens
/// with the visual's title when none is.
struct LedgerAgentVisualPlaceholder: View {
    let title: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(verbatim: title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(LedgerAgentPalette.ink)
            }
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 3).frame(width: 120, height: 10)
                RoundedRectangle(cornerRadius: 4).frame(height: 72)
            }
            .foregroundStyle(LedgerAgentPalette.rule)
            .ledgerPulse(low: 0.45)
            Text("正在生成图表…").balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
        }
        .padding(.top, title == nil ? 0 : 12)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            if title != nil { LedgerAgentPalette.ruleStrong.frame(height: 1) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title.map { String(localized: "正在生成图表：\($0)") } ?? String(localized: "正在生成图表"))
        .accessibilityIdentifier("ledger-agent-visual-placeholder")
    }
}

private struct LedgerAgentVisualBlocks: View {
    let blocks: [LedgerAgentVisual.Block]
    let unit: String?
    let onAsk: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if case let .styled(inner, style) = block {
                    LedgerAgentStyledBlock(block: inner, style: style, unit: unit, onAsk: onAsk)
                } else {
                    // A block's variant is its own; a container's children
                    // start plain again.
                    LedgerAgentVisualBlockContent(block: block, unit: unit, onAsk: onAsk)
                        .environment(\.ledgerAgentStyle, LedgerAgentVisual.Style())
                }
            }
        }
    }
}

private struct LedgerAgentVisualBlockContent: View {
    let block: LedgerAgentVisual.Block
    let unit: String?
    let onAsk: (String) -> Void

    var body: some View {
        switch block {
        case let .stats(stats): LedgerAgentStatsView(stats: stats, unit: unit)
        case let .chart(chart): LedgerAgentChartView(chart: chart, fallbackUnit: unit)
        case let .ranking(ranking): LedgerAgentRankingView(ranking: ranking, unit: LedgerAgentVisual.unit(ranking.unit, inherited: unit, label: ranking.title))
        case let .table(table): LedgerAgentTableView(table: table, onAsk: onAsk)
        case let .compare(compare): LedgerAgentCompareView(compare: compare, unit: LedgerAgentVisual.unit(compare.unit, inherited: unit, label: compare.title))
        case let .tabs(tabs): LedgerAgentTabsView(tabs: tabs, unit: unit, onAsk: onAsk)
        case let .actions(actions): LedgerAgentActionsView(actions: actions, onAsk: onAsk)
        case let .note(text): LedgerAgentNoteView(text: text)
        case let .row(children): LedgerAgentRowView(blocks: children, unit: unit, onAsk: onAsk)
        case let .section(section): LedgerAgentSectionView(section: section, unit: unit, onAsk: onAsk)
        case let .progress(progress): LedgerAgentProgressView(progress: progress, unit: LedgerAgentVisual.unit(progress.unit, inherited: unit, label: progress.title))
        case let .timeline(timeline): LedgerAgentTimelineView(timeline: timeline, unit: LedgerAgentVisual.unit(timeline.unit, inherited: unit, label: timeline.title))
        case let .keyValues(values): LedgerAgentKeyValuesView(values: values)
        case let .callout(callout): LedgerAgentCalloutView(callout: callout)
        case let .heatmap(heatmap): LedgerAgentHeatmapView(heatmap: heatmap, unit: LedgerAgentVisual.unit(heatmap.unit, inherited: unit, label: heatmap.title))
        case let .sankey(sankey): LedgerAgentSankeyView(sankey: sankey, unit: LedgerAgentVisual.unit(sankey.unit, inherited: unit, label: sankey.title))
        case let .treemap(treemap): LedgerAgentTreemapView(treemap: treemap, unit: LedgerAgentVisual.unit(treemap.unit, inherited: unit, label: treemap.title))
        case let .gauge(gauge): LedgerAgentGaugeView(gauge: gauge, unit: gauge.unit ?? unit)
        case let .matrix(matrix): LedgerAgentMatrixView(matrix: matrix, unit: LedgerAgentVisual.unit(matrix.unit, inherited: unit, label: matrix.title))
        case let .transactions(list): LedgerAgentTransactionsView(list: list, unit: list.unit ?? unit)
        case let .control(control): LedgerAgentControlView(control: control)
        case let .styled(inner, style): LedgerAgentStyledBlock(block: inner, style: style, unit: unit, onAsk: onAsk)
        }
    }
}

/// A block with its style: an accent for its marks and those of its
/// children, a card around it, a footnote under it.
private struct LedgerAgentStyledBlock: View {
    let block: LedgerAgentVisual.Block
    let style: LedgerAgentVisual.Style
    let unit: String?
    let onAsk: (String) -> Void
    @Environment(\.ledgerAgentAccent) private var inherited

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LedgerAgentVisualBlockContent(block: block, unit: unit, onAsk: onAsk)
                .environment(\.ledgerAgentStyle, style)
            if let footnote = style.footnote {
                Text(LedgerAgentVisualText.inline(footnote)).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(style.card ? 14 : 0)
        .background {
            if style.card {
                RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous).fill(LedgerAgentPalette.sunken)
                RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous).stroke(LedgerAgentPalette.rule, lineWidth: 1)
            }
        }
        .environment(\.ledgerAgentAccent, style.accent.map(LedgerAgentVisualText.color) ?? inherited)
    }
}

private struct LedgerAgentNoteView: View {
    let text: String
    @Environment(\.ledgerAgentStyle) private var style
    @Environment(\.ledgerAgentAccent) private var accent

    var body: some View {
        switch style.variant {
        case "quote":
            Text(LedgerAgentVisualText.inline(text)).balancedFont(size: LedgerType.body).foregroundStyle(LedgerAgentPalette.ink)
                .lineSpacing(4)
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) { (accent ?? LedgerAgentPalette.ruleStrong).frame(width: 3) }
        case "muted", "small":
            Text(LedgerAgentVisualText.inline(text)).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
                .frame(maxWidth: .infinity, alignment: .leading)
        case "lead", "large":
            Text(LedgerAgentVisualText.inline(text)).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(LedgerAgentPalette.ink)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            Text(LedgerAgentVisualText.inline(text)).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.secondary)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct LedgerAgentAccentKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

private struct LedgerAgentStyleKey: EnvironmentKey {
    static let defaultValue = LedgerAgentVisual.Style()
}

extension EnvironmentValues {
    /// The colour a styled block chose for its marks; nil keeps the page's ink.
    fileprivate var ledgerAgentAccent: Color? {
        get { self[LedgerAgentAccentKey.self] }
        set { self[LedgerAgentAccentKey.self] = newValue }
    }

    /// The style of the block being drawn, for its variant and columns.
    fileprivate var ledgerAgentStyle: LedgerAgentVisual.Style {
        get { self[LedgerAgentStyleKey.self] }
        set { self[LedgerAgentStyleKey.self] = newValue }
    }
}

enum LedgerAgentVisualText {
    static func inline(_ text: String) -> AttributedString {
        let text = LedgerAgentReplyText.encodingLedgerLinks(text)
        var string = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in string.runs where run.link != nil { string[run.range].underlineStyle = .single }
        return string
    }

    static func color(_ accent: LedgerAgentVisual.Style.Accent) -> Color {
        switch accent {
        case .ink: LedgerAgentPalette.ink
        case .green: LedgerAgentPalette.income
        case .red: LedgerAgentPalette.expense
        case .blue: .blue
        case .orange: .orange
        case .purple: .purple
        case .teal: .teal
        case .pink: .pink
        case .gray: LedgerAgentPalette.meta
        }
    }

    static func color(_ tone: LedgerAgentVisual.Tone) -> Color {
        switch tone {
        case .good: LedgerAgentPalette.income
        case .bad: LedgerAgentPalette.expense
        case .neutral: LedgerAgentPalette.meta
        }
    }
}

/// A block title in the section-label voice.
private struct LedgerAgentVisualCaption: View {
    let text: String?
    var aside: String? = nil

    var body: some View {
        if let text, !text.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: text).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(LedgerAgentPalette.ink)
                if let aside {
                    Spacer(minLength: 8)
                    Text(verbatim: aside).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
                }
            }
            .accessibilityAddTraits(.isHeader)
        }
    }
}

/// Wraps content in a button that opens a ledger page when there is one.
private struct LedgerAgentLinked<Content: View>: View {
    let link: URL?
    @ViewBuilder let content: () -> Content
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let link {
            Button { openURL(link) } label: { content().contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityHint(Text("打开账本里的对应页面"))
        } else {
            content()
        }
    }
}

// MARK: - Stats

private struct LedgerAgentStatsView: View {
    let stats: [LedgerAgentVisual.Stat]
    let unit: String?
    @Environment(\.ledgerAgentAccent) private var accent
    @Environment(\.ledgerAgentStyle) private var style

    private var grid: [GridItem] {
        if let columns = style.columns {
            return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .topLeading), count: columns)
        }
        return [GridItem(.adaptive(minimum: 140), spacing: 12, alignment: .topLeading)]
    }

    var body: some View {
        switch style.variant {
        case "hero":
            // The first number large, the rest as tiles beneath it.
            VStack(alignment: .leading, spacing: 14) {
                if let first = stats.first { LedgerAgentLinked(link: first.link) { tile(first, size: LedgerType.hero) } }
                if stats.count > 1 { tiles(Array(stats.dropFirst())) }
            }
        case "list", "rows":
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(stats.enumerated()), id: \.offset) { _, stat in
                    LedgerAgentLinked(link: stat.link) { listRow(stat) }
                }
            }
        default:
            tiles(stats)
        }
    }

    private func tiles(_ stats: [LedgerAgentVisual.Stat]) -> some View {
        LazyVGrid(columns: grid, alignment: .leading, spacing: 14) {
            ForEach(Array(stats.enumerated()), id: \.offset) { _, stat in
                LedgerAgentLinked(link: stat.link) { tile(stat) }
            }
        }
    }

    private func listRow(_ stat: LedgerAgentVisual.Stat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: stat.label).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.secondary).lineLimit(1)
            Spacer(minLength: 8)
            if let delta = stat.delta {
                Text(verbatim: LedgerAgentVisual.percent(delta)).balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(LedgerAgentVisualText.color(LedgerAgentVisual.tone(of: delta, better: stat.better)))
            }
            Text(verbatim: stat.value.map { LedgerAgentVisual.amount($0, unit: LedgerAgentVisual.unit(stat.unit, inherited: unit, label: stat.label)) } ?? stat.text ?? "")
                .balancedFont(size: LedgerType.body, weight: .semibold).monospacedDigit().foregroundStyle(accent ?? LedgerAgentPalette.ink)
            if stat.link != nil {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(LedgerAgentPalette.edge)
            }
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { LedgerAgentPalette.rule.frame(height: 1) }
        .accessibilityElement(children: .combine)
    }

    private func tile(_ stat: LedgerAgentVisual.Stat, size: CGFloat = 21) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(verbatim: stat.label).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta).lineLimit(1)
                if stat.link != nil {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(LedgerAgentPalette.edge)
                }
            }
            Text(verbatim: stat.value.map { LedgerAgentVisual.amount($0, unit: LedgerAgentVisual.unit(stat.unit, inherited: unit, label: stat.label)) } ?? stat.text ?? "")
                .balancedFont(size: size, weight: .semibold).monospacedDigit().foregroundStyle(LedgerAgentPalette.ink)
                .lineLimit(1).minimumScaleFactor(0.6)
            if let spark = stat.spark {
                Chart(Array(spark.enumerated()), id: \.offset) { index, value in
                    LineMark(x: .value("序号", index), y: .value("金额", value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(accent ?? LedgerAgentPalette.chartAccent)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 26)
                .accessibilityHidden(true)
            }
            if let delta = stat.delta {
                let tone = LedgerAgentVisual.tone(of: delta, better: stat.better)
                HStack(spacing: 3) {
                    Image(systemName: delta > 0 ? "arrow.up.right" : delta < 0 ? "arrow.down.right" : "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                    Text(verbatim: LedgerAgentVisual.percent(delta)).monospacedDigit()
                    if let label = stat.deltaLabel { Text(verbatim: label).foregroundStyle(LedgerAgentPalette.meta) }
                }
                .balancedFont(size: LedgerType.note)
                .foregroundStyle(LedgerAgentVisualText.color(tone))
            }
        }
        .padding(.leading, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) { (accent ?? LedgerAgentPalette.ruleStrong).frame(width: 2) }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Chart

/// A chart drawn with Swift Charts. Tapping a column, bar, point or slice
/// selects it and shows its values underneath, with the page behind it when
/// the model linked one; tapping a legend entry hides or shows that series.
struct LedgerAgentChartView: View {
    let chart: LedgerAgentChart
    var fallbackUnit: String? = nil
    @State private var selected: String?
    @State private var hidden: Set<String> = []
    @Environment(\.openURL) private var openURL
    @Environment(\.ledgerAgentAccent) private var accent

    private static let waterfallNames = ["增加", "减少", LedgerAgentChart.waterfallTotal]

    private var isPie: Bool { chart.type == .pie }
    private var isWaterfall: Bool { chart.type == .waterfall }
    /// Values that are fractions, read as percentages wherever they show.
    private var isRatio: Bool { chart.axis == "percent" }
    private var units: [String] { isRatio ? [] : chart.units(inherited: fallbackUnit) }
    private func amount(_ value: Double, series: String) -> String {
        if isRatio { return LedgerAgentVisual.percent(value).replacingOccurrences(of: "+", with: "") }
        return LedgerAgentVisual.amount(value, unit: chart.unit(of: series, inherited: fallbackUnit))
    }
    private var names: [String] {
        isWaterfall ? Self.waterfallNames : isPie ? chart.labels : chart.series.map(\.name)
    }
    private var colors: [Color] {
        if isWaterfall { return [LedgerAgentPalette.chartIncome, LedgerAgentPalette.chartExpense, accent ?? LedgerAgentPalette.chartAccent] }
        return names.indices.map { index in
            if !isPie, let name = chart.series[index].color, let named = LedgerAgentVisual.Style.Accent(rawValue: name) {
                return LedgerAgentVisualText.color(named)
            }
            if index == 0, let accent { return accent }
            return LedgerAgentPalette.chartSeries(index)
        }
    }
    /// Bars carry their values when asked, unless stacked segments would crowd them.
    private var labelsBars: Bool {
        chart.showValues == true && chart.percent != true && (chart.stacked == false || chart.series.count == 1)
    }
    private var stacking: MarkStackingMethod { chart.percent == true ? .normalized : .standard }
    private func interpolation(_ series: String) -> InterpolationMethod {
        switch chart.series.first(where: { $0.name == series })?.curve {
        case "linear": .linear
        case "step": .stepCenter
        default: .monotone
        }
    }
    private func dash(_ series: String) -> [CGFloat] {
        chart.series.first(where: { $0.name == series })?.dashed == true ? [5, 3] : []
    }
    /// A value-axis label: percent for shares, else 1.2万 style.
    private func axisText(_ value: AxisValue) -> String {
        guard let number = value.as(Double.self) else { return "" }
        if chart.percent == true || chart.axis == "percent" {
            return LedgerAgentVisual.percent(number).replacingOccurrences(of: "+", with: "")
        }
        return LedgerAgentVisual.compact(number)
    }
    private func valueLabel(_ value: Double) -> String {
        guard labelsBars else { return "" }
        return isRatio ? amount(value, series: "") : LedgerAgentVisual.compact(value)
    }
    private var visiblePoints: [LedgerAgentChart.Point] {
        chart.points.filter { !hidden.contains(isPie ? $0.label : $0.series) }
    }
    private var height: CGFloat {
        switch chart.type {
        case .pie: 220
        case .hbar: min(max(CGFloat(chart.labels.count) * CGFloat(max(chart.series.count, 1)) * 26, 140), 520)
        default: chart.height.map { CGFloat($0) } ?? 200
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LedgerAgentVisualCaption(text: chart.title, aside: isPie ? nil : LedgerAgentVisual.unitCaption(units))
            plot
                .chartForegroundStyleScale(domain: names, range: colors)
                .chartLegend(.hidden)
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onTapGesture { location in select(at: location, proxy: proxy, geometry: geometry) }
                    }
                }
                .frame(height: height)
                .ledgerAnimation(LedgerMotion.disclose, value: hidden)
            if names.count > 1, !isWaterfall { legend }
            if let selected { detail(selected) }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: chart.title ?? String(localized: "图表")))
    }

    @ViewBuilder private var plot: some View {
        switch chart.type {
        case .pie: pie
        case .hbar: horizontalBars
        case .waterfall: waterfall
        case .bar, .line, .area: cartesian
        }
    }

    private var cartesian: some View {
        Chart {
            ForEach(visiblePoints) { point in
                let kind = chart.kind(of: point.series)
                if kind == .bar {
                    if chart.stacked == false {
                        BarMark(x: .value("项目", point.label), y: .value("金额", point.value))
                            .foregroundStyle(by: .value("系列", point.series))
                            .position(by: .value("系列", point.series))
                            .opacity(dims(point.label) ? 0.35 : 1)
                            .annotation(position: .top, spacing: 2) {
                                Text(verbatim: valueLabel(point.value)).font(.system(size: LedgerType.tiny)).foregroundStyle(LedgerAgentPalette.meta)
                            }
                    } else {
                        BarMark(x: .value("项目", point.label), y: .value("金额", point.value), stacking: stacking)
                            .foregroundStyle(by: .value("系列", point.series))
                            .opacity(dims(point.label) ? 0.35 : 1)
                            .annotation(position: .top, spacing: 2) {
                                Text(verbatim: valueLabel(point.value)).font(.system(size: LedgerType.tiny)).foregroundStyle(LedgerAgentPalette.meta)
                            }
                    }
                } else {
                    if kind == .area {
                        AreaMark(x: .value("项目", point.label), y: .value("金额", point.value),
                                 stacking: chart.stacked == true ? .standard : .unstacked)
                            .foregroundStyle(by: .value("系列", point.series))
                            .interpolationMethod(interpolation(point.series))
                            .opacity(0.22)
                    }
                    LineMark(x: .value("项目", point.label), y: .value("金额", point.value))
                        .foregroundStyle(by: .value("系列", point.series))
                        .interpolationMethod(interpolation(point.series))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: dash(point.series)))
                    PointMark(x: .value("项目", point.label), y: .value("金额", point.value))
                        .foregroundStyle(by: .value("系列", point.series))
                        .symbolSize(selected == point.label ? 60 : 18)
                }
            }
            rules
            if let selected, chart.type != .bar {
                RuleMark(x: .value("项目", selected))
                    .foregroundStyle(LedgerAgentPalette.edge)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXAxis { AxisMarks { AxisValueLabel().font(.system(size: LedgerType.tiny)) } }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { Text(verbatim: axisText(value)).font(.system(size: LedgerType.tiny)) }
            }
        }
    }

    @ChartContentBuilder private var rules: some ChartContent {
        ForEach(Array((chart.rules ?? []).enumerated()), id: \.offset) { _, rule in
            RuleMark(y: .value("金额", rule.value))
                .foregroundStyle(LedgerAgentPalette.chartExpense)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .annotation(position: .top, alignment: .leading, spacing: 2) {
                    Text(verbatim: rule.label ?? amount(rule.value, series: chart.series.first?.name ?? ""))
                        .font(.system(size: LedgerType.tiny)).foregroundStyle(LedgerAgentPalette.chartExpense)
                }
        }
    }

    private var horizontalBars: some View {
        Chart {
            ForEach(visiblePoints) { point in
                if chart.stacked == false {
                    BarMark(x: .value("金额", point.value), y: .value("项目", point.label))
                        .foregroundStyle(by: .value("系列", point.series))
                        .position(by: .value("系列", point.series))
                        .opacity(dims(point.label) ? 0.35 : 1)
                        .annotation(position: .trailing, spacing: 3) {
                            Text(verbatim: valueLabel(point.value)).font(.system(size: LedgerType.tiny)).foregroundStyle(LedgerAgentPalette.meta)
                        }
                } else {
                    BarMark(x: .value("金额", point.value), y: .value("项目", point.label), stacking: stacking)
                        .foregroundStyle(by: .value("系列", point.series))
                        .opacity(dims(point.label) ? 0.35 : 1)
                        .annotation(position: .trailing, spacing: 3) {
                            Text(verbatim: valueLabel(point.value)).font(.system(size: LedgerType.tiny)).foregroundStyle(LedgerAgentPalette.meta)
                        }
                }
            }
            ForEach(Array((chart.rules ?? []).enumerated()), id: \.offset) { _, rule in
                RuleMark(x: .value("金额", rule.value))
                    .foregroundStyle(LedgerAgentPalette.chartExpense)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .chartXAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { Text(verbatim: axisText(value)).font(.system(size: LedgerType.tiny)) }
            }
        }
        .chartYAxis { AxisMarks { AxisValueLabel().font(.system(size: LedgerType.tiny)) } }
    }

    private var waterfall: some View {
        Chart(chart.steps) { step in
            BarMark(x: .value("项目", step.label), yStart: .value("金额", step.start), yEnd: .value("金额", step.end))
                .foregroundStyle(by: .value("类别", step.category))
                .opacity(dims(step.label) ? 0.35 : 1)
        }
        .chartXAxis { AxisMarks { AxisValueLabel().font(.system(size: LedgerType.tiny)) } }
        .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel().font(.system(size: LedgerType.tiny)) } }
    }

    private var pie: some View {
        Chart(visiblePoints) { point in
            SectorMark(angle: .value("金额", point.value), innerRadius: .ratio(0.58),
                       outerRadius: .ratio(selected == point.label ? 1 : 0.92), angularInset: 1.5)
                .cornerRadius(3)
                .foregroundStyle(by: .value("项目", point.label))
                .opacity(dims(point.label) ? 0.35 : 1)
        }
    }

    private func dims(_ label: String) -> Bool { selected != nil && selected != label }

    private var legend: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    let off = hidden.contains(name)
                    Button {
                        if off { hidden.remove(name) } else if hidden.count < names.count - 1 { hidden.insert(name) }
                        if let selected, isPie, hidden.contains(selected) { self.selected = nil }
                    } label: {
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 1.5).fill(colors[index]).frame(width: 10, height: 10)
                                .opacity(off ? 0.25 : 1)
                            Text(verbatim: name).balancedFont(size: LedgerType.note)
                                .foregroundStyle(off ? LedgerAgentPalette.edge : LedgerAgentPalette.secondary)
                                .strikethrough(off, color: LedgerAgentPalette.edge)
                        }
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(Text(off ? "已隐藏" : "显示中"))
                    .accessibilityHint(Text("显示或隐藏这一项"))
                }
            }
        }
    }

    private func detail(_ label: String) -> some View {
        let values = visiblePoints.filter { $0.label == label }
        let total = visiblePoints.reduce(0) { $0 + $1.value }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: label).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(LedgerAgentPalette.ink)
                Spacer()
                Button { selected = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(LedgerAgentPalette.meta)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("取消选择"))
            }
            if isWaterfall, let step = chart.steps.first(where: { $0.label == label }) {
                if step.category != LedgerAgentChart.waterfallTotal {
                    row(name: String(localized: "变化"), value: step.end - step.start, series: "", trailing: nil)
                }
                row(name: String(localized: "累计"), value: step.end, series: "", trailing: nil)
            } else if isPie, let point = values.first {
                row(name: nil, value: point.value, series: "",
                    trailing: total > 0 ? LedgerAgentVisual.percent(point.value / total).replacingOccurrences(of: "+", with: "") : nil)
            } else {
                ForEach(values) { point in row(name: chart.series.count > 1 ? point.series : nil, value: point.value, series: point.series, trailing: nil) }
                let barValues = values.filter { chart.kind(of: $0.series) == .bar }
                // Amounts and counts, or two currencies, do not add up.
                let barUnits = Set(barValues.map { chart.unit(of: $0.series, inherited: fallbackUnit) ?? "" })
                if barValues.count > 1, chart.stacked != false, barUnits.count == 1 {
                    row(name: String(localized: "合计"), value: barValues.reduce(0) { $0 + $1.value }, series: barValues[0].series, trailing: nil)
                }
            }
            if let link = chart.link(for: label) {
                Button { openURL(link) } label: {
                    Label("查看这部分流水", systemImage: "arrow.up.right").balancedFont(size: LedgerType.note, weight: .medium)
                        .foregroundStyle(LedgerAgentPalette.ink).frame(minHeight: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(LedgerAgentPalette.sunken)
        .transition(.opacity)
    }

    private func row(name: String?, value: Double, series: String, trailing: String?) -> some View {
        HStack {
            if let name { Text(verbatim: name).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.secondary) }
            Spacer()
            Text(verbatim: amount(value, series: series)).balancedFont(size: LedgerType.note).monospacedDigit()
                .foregroundStyle(LedgerAgentPalette.ink)
            if let trailing { Text(verbatim: trailing).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(LedgerAgentPalette.meta) }
        }
        .accessibilityElement(children: .combine)
    }

    private func select(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let anchor = proxy.plotFrame else { return }
        let frame = geometry[anchor]
        let label: String? = switch chart.type {
        case .pie: sliceLabel(at: location, in: frame)
        case .hbar: proxy.value(atY: location.y - frame.origin.y, as: String.self)
        default: proxy.value(atX: location.x - frame.origin.x, as: String.self)
        }
        withLedgerAnimation(LedgerMotion.selection) { selected = (label == nil || label == selected) ? nil : label }
    }

    /// The slice under a tap: its angle measured clockwise from twelve
    /// o'clock, against the running share of each visible slice.
    private func sliceLabel(at location: CGPoint, in frame: CGRect) -> String? {
        let dx = location.x - frame.midX, dy = location.y - frame.midY
        let radius = min(frame.width, frame.height) / 2
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance <= radius, distance >= radius * 0.45 else { return nil }
        var angle = Double(atan2(dx, -dy))
        if angle < 0 { angle += 2 * .pi }
        let points = visiblePoints
        let total = points.reduce(0) { $0 + $1.value }
        guard total > 0 else { return nil }
        var running = 0.0
        for point in points {
            running += point.value
            if angle <= running / total * 2 * .pi { return point.label }
        }
        return points.last?.label
    }
}

// MARK: - Ranking

private struct LedgerAgentRankingView: View {
    let ranking: LedgerAgentVisual.Ranking
    let unit: String?
    @State private var expanded = false
    @Environment(\.ledgerAgentAccent) private var accent
    @Environment(\.ledgerAgentStyle) private var style

    private static let collapsed = 6

    var body: some View {
        let whole = ranking.whole
        let top = ranking.items.map(\.value).max() ?? 0
        let items = expanded ? ranking.items : Array(ranking.items.prefix(Self.collapsed))
        VStack(alignment: .leading, spacing: 10) {
            LedgerAgentVisualCaption(text: ranking.title)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                LedgerAgentLinked(link: item.link) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: item.label).balancedFont(size: LedgerType.body).foregroundStyle(LedgerAgentPalette.ink).lineLimit(1)
                            if item.link != nil {
                                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(LedgerAgentPalette.edge)
                            }
                            Spacer(minLength: 8)
                            Text(verbatim: LedgerAgentVisual.amount(item.value, unit: unit)).balancedFont(size: LedgerType.body).monospacedDigit()
                                .foregroundStyle(LedgerAgentPalette.ink)
                            if whole > 0 {
                                Text(verbatim: LedgerAgentVisual.percent(max(item.value, 0) / whole).replacingOccurrences(of: "+", with: ""))
                                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(LedgerAgentPalette.meta)
                                    .frame(minWidth: 40, alignment: .trailing)
                            }
                        }
                        if style.variant != "compact" {
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    LedgerAgentPalette.rule
                                    (accent ?? LedgerAgentPalette.ink).frame(width: top > 0 ? geometry.size.width * max(item.value, 0) / top : 0)
                                }
                            }
                            .frame(height: 4)
                        }
                        if let note = item.note {
                            Text(verbatim: note).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if ranking.items.count > Self.collapsed {
                LedgerAgentExpandButton(expanded: $expanded, count: ranking.items.count, noun: String(localized: "项"))
            }
        }
    }
}

private struct LedgerAgentExpandButton: View {
    @Binding var expanded: Bool
    let count: Int
    let noun: String

    var body: some View {
        Button { withLedgerAnimation(LedgerMotion.disclose) { expanded.toggle() } } label: {
            HStack(spacing: 4) {
                Text(expanded ? String(localized: "收起") : String(localized: "显示全部 \(count) \(noun)"))
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .balancedFont(size: LedgerType.note, weight: .medium)
            .foregroundStyle(LedgerAgentPalette.secondary)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Table

/// A table whose headers sort and whose rows expand or open a page.
private struct LedgerAgentTableView: View {
    let table: LedgerAgentVisual.Table
    var onAsk: (String) -> Void = { _ in }
    @State private var sort: (column: Int, ascending: Bool)?
    @State private var open: Set<Int> = []
    @State private var expanded = false
    @State private var chip: String?
    @Environment(\.openURL) private var openURL
    @Environment(\.ledgerAgentStyle) private var style

    private var compact: Bool { style.variant == "compact" }

    private var hasChildren: Bool { table.rows.contains { !$0.children.isEmpty } }

    var body: some View {
        let filtered = table.rows.filter { row in chip.map { row.cells[table.filter ?? 0] == $0 } ?? true }
        let rows = sort.map { table.sorted(filtered, by: $0.column, ascending: $0.ascending) } ?? filtered
        let shown = expanded ? rows : Array(rows.prefix(LedgerAgentVisual.Table.collapsedRows))
        VStack(alignment: .leading, spacing: 6) {
            LedgerAgentVisualCaption(text: table.title, aside: table.sortable && table.rows.count > 1 ? String(localized: "点表头排序") : nil)
            if table.filter != nil { chips }
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
                    GridRow {
                        if hasChildren { Color.clear.frame(width: 14, height: 1) }
                        ForEach(Array(table.columns.enumerated()), id: \.offset) { index, column in header(index, column) }
                        Color.clear.frame(width: 10, height: 1)
                    }
                    LedgerAgentPalette.ruleStrong.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    ForEach(Array(shown.enumerated()), id: \.offset) { index, row in
                        // Sorting reorders rows, so expansion is keyed by the
                        // row's place in the model's order.
                        let key = table.rows.firstIndex(of: row) ?? index
                        rowView(row, key: key, child: false)
                        LedgerAgentPalette.rule.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                        if open.contains(key) {
                            ForEach(Array(row.children.enumerated()), id: \.offset) { _, child in
                                rowView(child, key: -1, child: true)
                            }
                            LedgerAgentPalette.rule.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                        }
                    }
                    if table.totals { totalsRow(rows) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if rows.count > LedgerAgentVisual.Table.collapsedRows {
                LedgerAgentExpandButton(expanded: $expanded, count: rows.count, noun: String(localized: "行"))
            }
            if table.lacksCategoryColumn { missingCategoryNote }
        }
    }

    /// A transaction table without a category column: the reply is the
    /// model's, so the app says what is missing and asks for it in one tap.
    private var missingCategoryNote: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("这张表没有分类列，看不出每笔归到哪里。", systemImage: "questionmark.circle")
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.expense)
                .fixedSize(horizontal: false, vertical: true)
            Button("让 Pilot 补上分类列") {
                onAsk(String(localized: "请给上面的交易表格补上「分类」列：每笔写明归入的分类，还没有分类的写「未分类」。"))
            }
            .buttonStyle(.balanced(.quiet))
            .accessibilityIdentifier("ledger-agent-table-ask-category")
        }
        .padding(.top, 4)
        .accessibilityIdentifier("ledger-agent-table-missing-category")
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                ForEach([nil] + table.filterValues.map(Optional.some), id: \.self) { value in
                    Button {
                        withLedgerAnimation(LedgerMotion.selection) {
                            chip = value
                            open = []
                        }
                    } label: {
                        BalancedMark(title: value ?? String(localized: "全部"), selected: chip == value, size: LedgerType.note)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chip == value ? .isSelected : [])
                }
            }
        }
    }

    private func totalsRow(_ rows: [LedgerAgentVisual.Table.Row]) -> some View {
        let sums = table.totals(of: rows)
        return GridRow {
            if hasChildren { Color.clear.frame(width: 14, height: 1) }
            ForEach(Array(sums.enumerated()), id: \.offset) { index, sum in
                Text(verbatim: sum.map(LedgerAgentVisual.plain) ?? (index == 0 ? String(localized: "合计") : ""))
                    .balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit().foregroundStyle(LedgerAgentPalette.ink)
                    .padding(.vertical, 7)
            }
            Color.clear.frame(width: 10, height: 1)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func header(_ index: Int, _ column: LedgerAgentVisual.Table.Column) -> some View {
        let label = HStack(spacing: 3) {
            Text(verbatim: column.title)
            if let sort, sort.column == index {
                Image(systemName: sort.ascending ? "arrow.up" : "arrow.down").font(.system(size: 9, weight: .bold))
            }
        }
        .balancedFont(size: LedgerType.note, weight: .medium)
        .foregroundStyle(sort?.column == index ? LedgerAgentPalette.ink : LedgerAgentPalette.meta)
        .padding(.vertical, 6)
        if table.sortable {
            Button {
                withLedgerAnimation(LedgerMotion.selection) {
                    // Numbers start largest first; text starts A to Z.
                    if let current = sort, current.column == index {
                        sort = current.ascending == column.numeric ? nil : (index, !current.ascending)
                    } else {
                        sort = (index, !column.numeric)
                    }
                }
            } label: { label.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .gridColumnAlignment(column.numeric ? .trailing : .leading)
            .accessibilityHint(Text("按这一列排序"))
        } else {
            label.gridColumnAlignment(column.numeric ? .trailing : .leading)
        }
    }

    /// A signed column writes gains with a plus.
    private func signedText(_ cell: String, column: Int) -> String {
        guard table.columns[column].signed, let value = LedgerAgentVisual.number(cell), value > 0,
              !cell.hasPrefix("+") else { return cell }
        return "+" + cell
    }

    private func color(_ cell: String, column: Int, child: Bool) -> Color {
        if table.columns[column].signed, let value = LedgerAgentVisual.number(cell.replacingOccurrences(of: "+", with: "")), value != 0 {
            return value > 0 ? LedgerAgentPalette.income : LedgerAgentPalette.expense
        }
        return child ? LedgerAgentPalette.secondary : LedgerAgentPalette.ink
    }

    @ViewBuilder private func rowView(_ row: LedgerAgentVisual.Table.Row, key: Int, child: Bool) -> some View {
        let isOpen = open.contains(key)
        GridRow {
            if hasChildren {
                Group {
                    if row.children.isEmpty {
                        Color.clear
                    } else {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(LedgerAgentPalette.meta)
                    }
                }
                .frame(width: 14, height: 14)
            }
            ForEach(Array(row.cells.enumerated()), id: \.offset) { index, cell in
                Text(LedgerAgentVisualText.inline(signedText(cell, column: index)))
                    .balancedFont(size: child || compact ? LedgerType.note : LedgerType.body).monospacedDigit()
                    .foregroundStyle(color(cell, column: index, child: child))
                    .padding(.leading, child && index == 0 ? 12 : 0)
                    .padding(.vertical, compact ? 3 : child ? 5 : 7)
            }
            Group {
                if row.link == nil {
                    Color.clear
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(LedgerAgentPalette.edge)
                }
            }
            .frame(width: 10, height: 10)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if !row.children.isEmpty {
                withLedgerAnimation(LedgerMotion.selection) { if isOpen { open.remove(key) } else { open.insert(key) } }
            } else if let link = row.link {
                openURL(link)
            }
        }
        .contextMenu {
            if let link = row.link { Button("打开流水", systemImage: "arrow.up.right") { openURL(link) } }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(row.link != nil || !row.children.isEmpty ? .isButton : [])
        .accessibilityHint(row.children.isEmpty ? (row.link == nil ? Text("") : Text("打开账本里的对应页面"))
                           : Text(isOpen ? "收起明细" : "展开明细"))
    }
}

// MARK: - Compare

private struct LedgerAgentCompareView: View {
    let compare: LedgerAgentVisual.Compare
    let unit: String?
    @Environment(\.ledgerAgentAccent) private var accent

    private func unit(of entry: LedgerAgentVisual.Compare.Item) -> String? {
        LedgerAgentVisual.unit(entry.unit, inherited: unit, label: entry.label)
    }

    var body: some View {
        // Items in different units neither add up nor share a scale.
        let units = Set(compare.items.map { unit(of: $0) ?? "" })
        let top = compare.items.flatMap { [abs($0.left), abs($0.right)] }.max() ?? 0
        let leftTotal = compare.items.reduce(0) { $0 + $1.left }
        let rightTotal = compare.items.reduce(0) { $0 + $1.right }
        VStack(alignment: .leading, spacing: 12) {
            LedgerAgentVisualCaption(text: compare.title)
            HStack(spacing: 14) {
                legend(compare.left, color: LedgerAgentPalette.ruleStrong)
                legend(compare.right, color: accent ?? LedgerAgentPalette.ink)
                Spacer()
                Text("变化").balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
            }
            if compare.items.count > 1, units.count == 1 {
                item(.init(label: String(localized: "合计"), left: leftTotal, right: rightTotal, unit: units.first), top: nil, bold: true)
                LedgerAgentPalette.rule.frame(height: 1)
            }
            ForEach(Array(compare.items.enumerated()), id: \.offset) { _, entry in
                LedgerAgentLinked(link: entry.link) { item(entry, top: units.count == 1 ? top : max(abs(entry.left), abs(entry.right)), bold: false) }
            }
        }
    }

    private func legend(_ text: String, color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 10, height: 10)
            Text(verbatim: text).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.secondary)
        }
    }

    private func item(_ entry: LedgerAgentVisual.Compare.Item, top: Double?, bold: Bool) -> some View {
        let change = entry.right - entry.left
        let unit = self.unit(of: entry)
        let tone = LedgerAgentVisual.tone(of: change, better: compare.better)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: entry.label).balancedFont(size: LedgerType.body, weight: bold ? .medium : .regular).foregroundStyle(LedgerAgentPalette.ink)
                if entry.link != nil {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(LedgerAgentPalette.edge)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: (change > 0 ? "+" : "") + LedgerAgentVisual.amount(change, unit: unit))
                        .balancedFont(size: LedgerType.note, weight: bold ? .medium : .regular).monospacedDigit()
                        .foregroundStyle(LedgerAgentVisualText.color(tone))
                    if entry.left != 0 {
                        Text(verbatim: LedgerAgentVisual.percent(change / abs(entry.left))).balancedFont(size: LedgerType.note).monospacedDigit()
                            .foregroundStyle(LedgerAgentPalette.meta)
                    }
                }
            }
            if let top, top > 0 {
                bar(entry.left, top: top, color: LedgerAgentPalette.ruleStrong)
                bar(entry.right, top: top, color: accent ?? LedgerAgentPalette.ink)
            }
            Text(verbatim: "\(compare.left) \(LedgerAgentVisual.amount(entry.left, unit: unit)) → \(compare.right) \(LedgerAgentVisual.amount(entry.right, unit: unit))")
                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(LedgerAgentPalette.meta)
        }
        .accessibilityElement(children: .combine)
    }

    private func bar(_ value: Double, top: Double, color: Color) -> some View {
        GeometryReader { geometry in
            color.frame(width: geometry.size.width * abs(value) / top)
        }
        .frame(height: 4)
    }
}

// MARK: - Tabs

private struct LedgerAgentTabsView: View {
    let tabs: [LedgerAgentVisual.Tab]
    let unit: String?
    let onAsk: (String) -> Void
    @State private var selection = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                        Button { withLedgerAnimation(LedgerMotion.disclose) { selection = index } } label: {
                            BalancedMark(title: tab.label, selected: selection == index, size: LedgerType.body)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection == index ? .isSelected : [])
                    }
                }
            }
            .overlay(alignment: .bottom) { LedgerAgentPalette.rule.frame(height: 1) }
            LedgerAgentVisualBlocks(blocks: tabs[min(selection, tabs.count - 1)].blocks, unit: unit, onAsk: onAsk)
                .id(selection)
                .transition(.opacity)
        }
    }
}

// MARK: - Layout

/// Blocks side by side when they fit, stacked when they do not.
private struct LedgerAgentRowView: View {
    let blocks: [LedgerAgentVisual.Block]
    let unit: String?
    let onAsk: (String) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    LedgerAgentVisualBlocks(blocks: [block], unit: unit, onAsk: onAsk)
                        .frame(minWidth: 150, maxWidth: .infinity, alignment: .topLeading)
                }
            }
            LedgerAgentVisualBlocks(blocks: blocks, unit: unit, onAsk: onAsk)
        }
    }
}

/// A titled group that folds, for detail the reader may skip.
private struct LedgerAgentSectionView: View {
    let section: LedgerAgentVisual.Section
    let unit: String?
    let onAsk: (String) -> Void
    @State private var open: Bool

    init(section: LedgerAgentVisual.Section, unit: String?, onAsk: @escaping (String) -> Void) {
        self.section = section
        self.unit = unit
        self.onAsk = onAsk
        _open = State(initialValue: !section.collapsed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { withLedgerAnimation(LedgerMotion.disclose) { open.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(LedgerAgentPalette.meta)
                        .frame(width: 12)
                    Text(verbatim: section.title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(LedgerAgentPalette.ink)
                    Spacer(minLength: 8)
                    if let summary = section.summary {
                        Text(verbatim: summary).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(LedgerAgentPalette.meta)
                    }
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(open ? "已展开" : "已收起"))
            if open {
                LedgerAgentVisualBlocks(blocks: section.blocks, unit: unit, onAsk: onAsk)
                    .padding(.leading, 20)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) { if !open { LedgerAgentPalette.rule.frame(height: 1) } }
    }
}

// MARK: - Progress

private struct LedgerAgentProgressView: View {
    let progress: LedgerAgentVisual.Progress
    let unit: String?
    @Environment(\.ledgerAgentAccent) private var accent
    @Environment(\.ledgerAgentStyle) private var style

    var body: some View {
        if style.variant == "ring" || style.variant == "rings" {
            // Each meter as a ring filled to its target.
            LedgerAgentGaugeView(gauge: .init(title: progress.title, unit: progress.unit, better: progress.better,
                                              items: progress.items.map {
                                                  .init(label: $0.label, value: $0.value, maximum: $0.target, target: nil,
                                                        note: $0.note, link: $0.link)
                                              }),
                                 unit: unit)
        } else {
            bars
        }
    }

    private var bars: some View {
        VStack(alignment: .leading, spacing: 12) {
            LedgerAgentVisualCaption(text: progress.title)
            ForEach(Array(progress.items.enumerated()), id: \.offset) { _, item in
                LedgerAgentLinked(link: item.link) { meter(item) }
            }
        }
    }

    private func meter(_ item: LedgerAgentVisual.Progress.Item) -> some View {
        let ratio = item.value / item.target
        let over = ratio > 1
        let tone = LedgerAgentVisual.tone(of: item.value - item.target, better: progress.better)
        let fill: Color = over ? LedgerAgentVisualText.color(tone) : (ratio >= 0.85 && progress.better == .lower ? LedgerAgentPalette.expense.opacity(0.7) : accent ?? LedgerAgentPalette.ink)
        let rest = item.target - item.value
        let unit = LedgerAgentVisual.unit(item.unit, inherited: self.unit, label: item.label)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: item.label).balancedFont(size: LedgerType.body).foregroundStyle(LedgerAgentPalette.ink).lineLimit(1)
                if item.link != nil {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(LedgerAgentPalette.edge)
                }
                Spacer(minLength: 8)
                Text(verbatim: "\(LedgerAgentVisual.plain(item.value)) / \(LedgerAgentVisual.amount(item.target, unit: unit))")
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(LedgerAgentPalette.secondary)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    LedgerAgentPalette.rule
                    fill.frame(width: geometry.size.width * min(max(ratio, 0), 1))
                }
            }
            .frame(height: 6)
            HStack {
                Text(verbatim: LedgerAgentVisual.percent(ratio).replacingOccurrences(of: "+", with: ""))
                    .monospacedDigit().foregroundStyle(over ? LedgerAgentVisualText.color(tone) : LedgerAgentPalette.meta)
                Spacer()
                Text(verbatim: rest >= 0 ? String(localized: "剩 \(LedgerAgentVisual.amount(rest, unit: unit))")
                                         : String(localized: "超出 \(LedgerAgentVisual.amount(-rest, unit: unit))"))
                    .monospacedDigit().foregroundStyle(over ? LedgerAgentVisualText.color(tone) : LedgerAgentPalette.meta)
            }
            .balancedFont(size: LedgerType.note)
            if let note = item.note { Text(verbatim: note).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta) }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Timeline

private struct LedgerAgentTimelineView: View {
    let timeline: LedgerAgentVisual.Timeline
    let unit: String?
    @State private var expanded = false
    @Environment(\.ledgerAgentAccent) private var accent
    @Environment(\.ledgerAgentStyle) private var style

    private static let collapsed = 8

    var body: some View {
        let items = expanded ? timeline.items : Array(timeline.items.prefix(Self.collapsed))
        VStack(alignment: .leading, spacing: 0) {
            LedgerAgentVisualCaption(text: timeline.title).padding(.bottom, 8)
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                LedgerAgentLinked(link: item.link) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(spacing: 0) {
                            Circle().fill(item.tone == .neutral ? accent ?? LedgerAgentPalette.ink : LedgerAgentVisualText.color(item.tone))
                                .frame(width: 7, height: 7).padding(.top, 6)
                            if index < items.count - 1 { LedgerAgentPalette.rule.frame(width: 1).frame(maxHeight: .infinity) }
                        }
                        .frame(width: 9)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.date).balancedMono(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(LedgerAgentVisualText.inline(item.title)).balancedFont(size: LedgerType.body).foregroundStyle(LedgerAgentPalette.ink)
                                if item.link != nil {
                                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(LedgerAgentPalette.edge)
                                }
                                Spacer(minLength: 8)
                                if let value = item.value {
                                    Text(verbatim: LedgerAgentVisual.amount(value, unit: item.unit ?? unit)).balancedFont(size: LedgerType.body).monospacedDigit()
                                        .foregroundStyle(item.tone == .neutral ? LedgerAgentPalette.ink : LedgerAgentVisualText.color(item.tone))
                                }
                            }
                            if let detail = item.detail, style.variant != "compact" {
                                Text(verbatim: detail).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.secondary)
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if timeline.items.count > Self.collapsed {
                LedgerAgentExpandButton(expanded: $expanded, count: timeline.items.count, noun: String(localized: "条"))
            }
        }
    }
}

// MARK: - Key values

private struct LedgerAgentKeyValuesView: View {
    let values: LedgerAgentVisual.KeyValues
    @Environment(\.ledgerAgentStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerAgentVisualCaption(text: values.title).padding(.bottom, 4)
            if let columns = style.columns, columns > 1 {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .topLeading), count: columns),
                          alignment: .leading, spacing: 0) {
                    ForEach(Array(values.items.enumerated()), id: \.offset) { _, item in row(item) }
                }
            } else {
                ForEach(Array(values.items.enumerated()), id: \.offset) { _, item in row(item) }
            }
        }
    }

    private func row(_ item: LedgerAgentVisual.KeyValues.Item) -> some View {
        Group {
                LedgerAgentLinked(link: item.link) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: item.label).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
                        Spacer(minLength: 8)
                        Text(LedgerAgentVisualText.inline(item.value)).balancedFont(size: LedgerType.body).monospacedDigit()
                            .foregroundStyle(item.tone == .neutral ? LedgerAgentPalette.ink : LedgerAgentVisualText.color(item.tone))
                            .multilineTextAlignment(.trailing)
                        if item.link != nil {
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(LedgerAgentPalette.edge)
                        }
                    }
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) { LedgerAgentPalette.rule.frame(height: 1) }
                }
                .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Callout

private struct LedgerAgentCalloutView: View {
    let callout: LedgerAgentVisual.Callout

    private var color: Color {
        switch callout.kind {
        case .info: LedgerAgentPalette.secondary
        case .good: LedgerAgentPalette.income
        case .warn, .bad: LedgerAgentPalette.expense
        }
    }

    private var symbol: String {
        switch callout.kind {
        case .info: "info.circle"
        case .good: "checkmark.circle"
        case .warn: "exclamationmark.triangle"
        case .bad: "xmark.octagon"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(color).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                if let title = callout.title {
                    Text(verbatim: title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(LedgerAgentPalette.ink)
                }
                Text(LedgerAgentVisualText.inline(callout.text)).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.secondary)
                    .lineSpacing(3)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(LedgerAgentPalette.sunken)
        .overlay(alignment: .leading) { color.frame(width: 2) }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Heatmap

/// A calendar of daily values: one column per week, Monday on top. Tapping
/// a day shows its value and opens that day's transactions.
private struct LedgerAgentHeatmapView: View {
    let heatmap: LedgerAgentVisual.Heatmap
    let unit: String?
    @State private var selected: Date?
    /// The month on screen in the month view, as its first day.
    @State private var month: Date?
    @Environment(\.openURL) private var openURL
    @Environment(\.ledgerAgentAccent) private var accent
    @Environment(\.ledgerAgentStyle) private var style

    private var diverging: Bool { style.scale == "diverging" }

    /// The fill for a day: shades of the accent, or for a diverging scale
    /// gains in green and losses in red.
    private func fill(_ value: Double, top: Double) -> Color {
        guard value != 0 else { return LedgerAgentPalette.rule }
        let level = top > 0 ? abs(value) / top : 0
        let base = diverging ? (value > 0 ? LedgerAgentPalette.income : LedgerAgentPalette.expense) : accent ?? LedgerAgentPalette.ink
        return base.opacity(0.12 + 0.88 * level)
    }

    private static let cell: CGFloat = 14
    private static let gap: CGFloat = 3

    /// Weeks of seven optional days, from the Monday on or before the first day.
    private var weeks: [[LedgerAgentVisual.Heatmap.Day?]] {
        guard let first = heatmap.days.first?.date, let last = heatmap.days.last?.date else { return [] }
        let byDay = Dictionary(heatmap.days.map { ($0.date, $0) }, uniquingKeysWith: { $1 })
        var cursor = LedgerAgentVisual.addingDays(-LedgerAgentVisual.weekdayIndex(first), to: first)
        var weeks: [[LedgerAgentVisual.Heatmap.Day?]] = []
        while cursor <= last, weeks.count < 60 {
            var week: [LedgerAgentVisual.Heatmap.Day?] = []
            for _ in 0..<7 {
                week.append(cursor < first || cursor > last ? nil : byDay[cursor] ?? .init(date: cursor, value: 0))
                cursor = LedgerAgentVisual.addingDays(1, to: cursor)
            }
            weeks.append(week)
        }
        return weeks
    }

    var body: some View {
        let top = heatmap.days.map { abs($0.value) }.max() ?? 0
        VStack(alignment: .leading, spacing: 8) {
            LedgerAgentVisualCaption(text: heatmap.title, aside: LedgerAgentVisual.unitCaption([unit]))
            if style.variant == "month" || style.variant == "calendar" {
                monthView(top: top)
            } else {
                weeksView(top: top)
            }
            if let selected { selection(selected) }
        }
    }

    @ViewBuilder private func weeksView(top: Double) -> some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Self.gap) {
                    ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                        VStack(spacing: Self.gap) {
                            ForEach(0..<7, id: \.self) { index in
                                square(week[index], top: top)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .defaultScrollAnchor(.trailing)
            HStack(spacing: 4) {
                Text(verbatim: heatmap.days.first.map { LedgerAgentVisual.dayString($0.date) } ?? "")
                Spacer()
                Text("少")
                ForEach([0.12, 0.35, 0.6, 1.0], id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2).fill((diverging ? LedgerAgentPalette.expense : accent ?? LedgerAgentPalette.ink).opacity(level))
                        .frame(width: 10, height: 10)
                }
                Text("多")
                Spacer()
                Text(verbatim: heatmap.days.last.map { LedgerAgentVisual.dayString($0.date) } ?? "")
            }
            .balancedFont(size: LedgerType.tiny).monospacedDigit().foregroundStyle(LedgerAgentPalette.meta)
    }

    /// One month as a calendar: a row per week, Monday first, each day with
    /// its date and amount; ‹ › move between the months the data covers.
    @ViewBuilder private func monthView(top: Double) -> some View {
        let months = LedgerAgentVisual.months(of: heatmap.days.map(\.date))
        let shown = month.flatMap { months.contains($0) ? $0 : nil } ?? months.last
        if let shown {
            let byDay = Dictionary(heatmap.days.map { ($0.date, $0) }, uniquingKeysWith: { $1 })
            let index = months.firstIndex(of: shown) ?? 0
            VStack(spacing: 6) {
                HStack {
                    Button { month = months[max(index - 1, 0)] } label: {
                        Image(systemName: "chevron.left").frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(index == 0).accessibilityLabel(Text("上个月"))
                    Spacer()
                    Text(verbatim: String(LedgerAgentVisual.dayString(shown).prefix(7)))
                        .balancedFont(size: LedgerType.note, weight: .medium).monospacedDigit().foregroundStyle(LedgerAgentPalette.ink)
                    Spacer()
                    Button { month = months[min(index + 1, months.count - 1)] } label: {
                        Image(systemName: "chevron.right").frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(index == months.count - 1).accessibilityLabel(Text("下个月"))
                }
                .font(.system(size: LedgerType.note, weight: .semibold)).foregroundStyle(LedgerAgentPalette.secondary)
                HStack(spacing: 3) {
                    ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                        Text(verbatim: name).balancedFont(size: LedgerType.tiny).foregroundStyle(LedgerAgentPalette.meta).frame(maxWidth: .infinity)
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7), spacing: 3) {
                    ForEach(Array(LedgerAgentVisual.calendarCells(month: shown).enumerated()), id: \.offset) { _, date in
                        if let date {
                            let day = byDay[date]
                            let value = day?.value ?? 0
                            VStack(spacing: 1) {
                                Text(verbatim: String(LedgerAgentVisual.dayString(date).suffix(2)))
                                    .balancedFont(size: LedgerType.tiny).monospacedDigit()
                                Text(verbatim: day == nil || value == 0 ? " " : LedgerAgentVisual.compact(value))
                                    .balancedFont(size: LedgerType.tiny).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                            }
                            .foregroundStyle(top > 0 && abs(value) / top > 0.55 ? LedgerAgentPalette.page : LedgerAgentPalette.ink)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(day == nil ? Color.clear : fill(value, top: top), in: RoundedRectangle(cornerRadius: 4))
                            .overlay {
                                if selected == date { RoundedRectangle(cornerRadius: 4).stroke(LedgerAgentPalette.expense, lineWidth: 1.5) }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { selected = selected == date ? nil : date }
                            .accessibilityElement()
                            .accessibilityLabel(Text(verbatim: "\(LedgerAgentVisual.dayString(date)) \(LedgerAgentVisual.amount(value, unit: unit))"))
                            .accessibilityAddTraits(.isButton)
                        } else {
                            Color.clear.frame(minHeight: 40)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func selection(_ selected: Date) -> some View {
                let day = heatmap.days.first { $0.date == selected } ?? .init(date: selected, value: 0)
                HStack {
                    Text(verbatim: LedgerAgentVisual.dayString(day.date)).balancedFont(size: LedgerType.note, weight: .medium)
                        .foregroundStyle(LedgerAgentPalette.ink)
                    Spacer()
                    Text(verbatim: LedgerAgentVisual.amount(day.value, unit: unit)).balancedFont(size: LedgerType.note).monospacedDigit()
                        .foregroundStyle(LedgerAgentPalette.ink)
                    if let link = heatmap.link(for: day) {
                        Button { openURL(link) } label: {
                            Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(LedgerAgentPalette.ink).frame(width: 32, height: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("查看当天流水"))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(LedgerAgentPalette.sunken)
    }

    @ViewBuilder private func square(_ day: LedgerAgentVisual.Heatmap.Day?, top: Double) -> some View {
        if let day {
            RoundedRectangle(cornerRadius: 2)
                .fill(fill(day.value, top: top))
                .frame(width: Self.cell, height: Self.cell)
                .overlay {
                    if selected == day.date { RoundedRectangle(cornerRadius: 2).stroke(LedgerAgentPalette.expense, lineWidth: 1.5) }
                }
                .contentShape(Rectangle())
                .onTapGesture { selected = selected == day.date ? nil : day.date }
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: "\(LedgerAgentVisual.dayString(day.date)) \(LedgerAgentVisual.amount(day.value, unit: unit))"))
                .accessibilityAddTraits(.isButton)
        } else {
            Color.clear.frame(width: Self.cell, height: Self.cell)
        }
    }
}

// MARK: - Actions

private struct LedgerAgentActionsView: View {
    let actions: [LedgerAgentVisual.Action]
    let onAsk: (String) -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                Button {
                    switch action.target {
                    case let .ask(question): onAsk(question)
                    case let .link(url): openURL(url)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isAsk(action) ? "arrow.turn.down.right" : "arrow.up.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LedgerAgentPalette.meta)
                        Text(verbatim: action.label).balancedFont(size: LedgerType.body).foregroundStyle(LedgerAgentPalette.ink)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .overlay { RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(LedgerAgentPalette.rule, lineWidth: 1) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(isAsk(action) ? "把这个问题发给 Pilot" : "打开账本里的对应页面"))
            }
        }
    }

    private func isAsk(_ action: LedgerAgentVisual.Action) -> Bool {
        if case .ask = action.target { return true }
        return false
    }
}
// MARK: - Sankey

/// Flows between nodes as bands whose width is the amount. Tapping a node
/// lists what comes in and goes out of it.
private struct LedgerAgentSankeyView: View {
    let sankey: LedgerAgentVisual.Sankey
    let unit: String?
    @State private var selected: Int?
    @Environment(\.ledgerAgentAccent) private var accent
    @Environment(\.openURL) private var openURL

    private static let nodeWidth: CGFloat = 10
    /// Room beside the outer columns for their names.
    private static let labelRoom: CGFloat = 76

    private var height: CGFloat {
        let tallest = (0..<sankey.columnCount).map { column in sankey.nodes.filter { $0.column == column }.count }.max() ?? 1
        return min(max(CGFloat(tallest) * 44, 180), 420)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LedgerAgentVisualCaption(text: sankey.title, aside: LedgerAgentVisual.unitCaption([unit]))
            GeometryReader { geometry in
                let inset = sankey.columnCount > 1 ? Self.labelRoom : 0
                let plotWidth = max(geometry.size.width - inset * 2, 40)
                let layout = sankey.layout(width: Double(plotWidth), height: Double(geometry.size.height),
                                           nodeWidth: Double(Self.nodeWidth), gap: 12)
                Canvas { context, _ in
                    context.translateBy(x: inset, y: 0)
                    for band in layout.bands {
                        let flow = sankey.flows[band.flow]
                        let lit = selected.map { sankey.nodes[$0].name == flow.from || sankey.nodes[$0].name == flow.to } ?? true
                        context.fill(ribbon(band), with: .color((accent ?? LedgerAgentPalette.ink).opacity(lit ? 0.18 : 0.05)))
                    }
                    for (index, frame) in layout.frames.enumerated() {
                        let node = sankey.nodes[index]
                        let lit = selected == nil || selected == index
                        context.fill(Path(roundedRect: frame, cornerRadius: 2),
                                     with: .color((accent ?? LedgerAgentPalette.ink).opacity(lit ? 1 : 0.35)))
                        let last = node.column == sankey.columnCount - 1 && sankey.columnCount > 1
                        let label = Text(verbatim: node.name).font(.system(size: LedgerType.note, weight: selected == index ? .semibold : .regular))
                            .foregroundStyle(LedgerAgentPalette.secondary)
                        let amount = Text(verbatim: LedgerAgentVisual.plain(node.value)).font(.system(size: LedgerType.tiny).monospacedDigit())
                            .foregroundStyle(LedgerAgentPalette.meta)
                        let x = last ? frame.minX - 5 : frame.maxX + 5
                        let anchor: UnitPoint = last ? .trailing : .leading
                        if frame.height >= 26 {
                            context.draw(label, at: CGPoint(x: x, y: frame.midY - 7), anchor: anchor)
                            context.draw(amount, at: CGPoint(x: x, y: frame.midY + 7), anchor: anchor)
                        } else {
                            context.draw(label, at: CGPoint(x: x, y: frame.midY), anchor: anchor)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    let point = CGPoint(x: location.x - inset, y: location.y)
                    let hit = layout.frames.firstIndex { $0.insetBy(dx: -14, dy: -4).contains(point) }
                    withLedgerAnimation(LedgerMotion.selection) { selected = hit == selected ? nil : hit }
                }
            }
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: sankey.flows.map { "\($0.from) → \($0.to) \(LedgerAgentVisual.amount($0.value, unit: unit))" }
                .joined(separator: "，")))
            if let selected { detail(selected) }
        }
    }

    private func ribbon(_ band: LedgerAgentVisual.Sankey.Layout.Band) -> Path {
        let midX = (band.fromX + band.toX) / 2
        var path = Path()
        path.move(to: CGPoint(x: band.fromX, y: band.fromY))
        path.addCurve(to: CGPoint(x: band.toX, y: band.toY), control1: CGPoint(x: midX, y: band.fromY),
                      control2: CGPoint(x: midX, y: band.toY))
        path.addLine(to: CGPoint(x: band.toX, y: band.toY + band.thickness))
        path.addCurve(to: CGPoint(x: band.fromX, y: band.fromY + band.thickness),
                      control1: CGPoint(x: midX, y: band.toY + band.thickness),
                      control2: CGPoint(x: midX, y: band.fromY + band.thickness))
        path.closeSubpath()
        return path
    }

    private func detail(_ index: Int) -> some View {
        let node = sankey.nodes[index]
        let incoming = sankey.flows.filter { $0.to == node.name }
        let outgoing = sankey.flows.filter { $0.from == node.name }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: node.name).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(LedgerAgentPalette.ink)
                Spacer()
                Text(verbatim: LedgerAgentVisual.amount(node.value, unit: unit)).balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(LedgerAgentPalette.ink)
            }
            ForEach(Array((incoming + outgoing).enumerated()), id: \.offset) { _, flow in
                LedgerAgentLinked(link: flow.link) {
                    HStack(spacing: 6) {
                        Image(systemName: flow.to == node.name ? "arrow.right.to.line" : "arrow.right")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(LedgerAgentPalette.meta)
                        Text(verbatim: flow.to == node.name ? flow.from : flow.to).balancedFont(size: LedgerType.note)
                            .foregroundStyle(LedgerAgentPalette.secondary)
                        if flow.link != nil {
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(LedgerAgentPalette.edge)
                        }
                        Spacer()
                        Text(verbatim: LedgerAgentVisual.amount(flow.value, unit: unit)).balancedFont(size: LedgerType.note).monospacedDigit()
                            .foregroundStyle(LedgerAgentPalette.secondary)
                    }
                    .frame(minHeight: 28)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(LedgerAgentPalette.sunken)
    }
}

// MARK: - Treemap

/// Rectangles sized by share. Tapping one with children opens it; tapping
/// a leaf selects it and offers its page.
private struct LedgerAgentTreemapView: View {
    let treemap: LedgerAgentVisual.Treemap
    let unit: String?
    @State private var opened: Int?
    @State private var selected: Int?
    @Environment(\.ledgerAgentAccent) private var accent
    @Environment(\.openURL) private var openURL

    private var items: [LedgerAgentVisual.Treemap.Item] {
        let shown = opened.map { treemap.items[$0].children } ?? treemap.items
        return shown.sorted { $0.value > $1.value }
    }

    var body: some View {
        let items = items
        let total = items.reduce(0) { $0 + $1.value }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if let opened {
                    Button {
                        withLedgerAnimation(LedgerMotion.disclose) { self.opened = nil; selected = nil }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                            Text(verbatim: treemap.title ?? String(localized: "全部"))
                            Text(verbatim: "/ " + treemap.items[opened].label).foregroundStyle(LedgerAgentPalette.ink)
                        }
                        .balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(LedgerAgentPalette.secondary)
                        .frame(minHeight: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    LedgerAgentVisualCaption(text: treemap.title)
                }
                Spacer()
                if let caption = LedgerAgentVisual.unitCaption([unit]) { Text(verbatim: caption).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta) }
            }
            GeometryReader { geometry in
                let frames = LedgerAgentVisual.Treemap.squarify(items.map(\.value),
                                                                 in: CGRect(origin: .zero, size: geometry.size))
                ZStack(alignment: .topLeading) {
                    ForEach(Array(zip(items.indices, frames)), id: \.0) { index, frame in
                        tile(items[index], index: index, share: total > 0 ? items[index].value / total : 0, rank: index,
                             count: items.count)
                            .frame(width: max(frame.width - 2, 0), height: max(frame.height - 2, 0))
                            .offset(x: frame.minX + 1, y: frame.minY + 1)
                    }
                }
            }
            .frame(height: 240)
            .ledgerAnimation(LedgerMotion.disclose, value: opened)
            if let selected, items.indices.contains(selected) { detail(items[selected], share: total > 0 ? items[selected].value / total : 0) }
        }
    }

    private func tile(_ item: LedgerAgentVisual.Treemap.Item, index: Int, share: Double, rank: Int, count: Int) -> some View {
        let shade = 0.9 - 0.6 * Double(rank) / Double(max(count - 1, 1))
        return Button {
            withLedgerAnimation(LedgerMotion.disclose) {
                if opened == nil, !item.children.isEmpty, let position = treemap.items.firstIndex(of: item) {
                    opened = position
                    selected = nil
                } else {
                    selected = selected == index ? nil : index
                }
            }
        } label: {
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill((accent ?? LedgerAgentPalette.ink).opacity(shade))
                    if geometry.size.width > 44, geometry.size.height > 30 {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: item.label).balancedFont(size: LedgerType.note, weight: .medium).lineLimit(1)
                            Text(verbatim: LedgerAgentVisual.percent(share).replacingOccurrences(of: "+", with: ""))
                                .balancedFont(size: LedgerType.tiny).monospacedDigit().opacity(0.8)
                        }
                        .foregroundStyle(shade > 0.5 ? LedgerAgentPalette.page : LedgerAgentPalette.ink)
                        .padding(6)
                    }
                    if !item.children.isEmpty, opened == nil, geometry.size.width > 30, geometry.size.height > 30 {
                        Image(systemName: "square.grid.2x2").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(shade > 0.5 ? LedgerAgentPalette.page : LedgerAgentPalette.ink).opacity(0.7)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(5)
                    }
                }
                .overlay {
                    if selected == index { RoundedRectangle(cornerRadius: 3).stroke(LedgerAgentPalette.expense, lineWidth: 2) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(item.label) \(LedgerAgentVisual.amount(item.value, unit: unit))"))
        .accessibilityHint(Text(item.children.isEmpty ? "选中查看" : "展开这一项"))
    }

    private func detail(_ item: LedgerAgentVisual.Treemap.Item, share: Double) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.label).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(LedgerAgentPalette.ink)
                if let note = item.note { Text(verbatim: note).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta) }
            }
            Spacer()
            Text(verbatim: LedgerAgentVisual.amount(item.value, unit: unit)).balancedFont(size: LedgerType.note).monospacedDigit()
                .foregroundStyle(LedgerAgentPalette.ink)
            Text(verbatim: LedgerAgentVisual.percent(share).replacingOccurrences(of: "+", with: ""))
                .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(LedgerAgentPalette.meta)
            if let link = item.link {
                Button { openURL(link) } label: {
                    Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LedgerAgentPalette.ink).frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("打开账本里的对应页面"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(LedgerAgentPalette.sunken)
    }
}

// MARK: - Gauge

private struct LedgerAgentGaugeView: View {
    let gauge: LedgerAgentVisual.Gauge
    let unit: String?
    @Environment(\.ledgerAgentAccent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LedgerAgentVisualCaption(text: gauge.title)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12, alignment: .top)], spacing: 14) {
                ForEach(Array(gauge.items.enumerated()), id: \.offset) { _, item in
                    LedgerAgentLinked(link: item.link) { ring(item) }
                }
            }
        }
    }

    private func ring(_ item: LedgerAgentVisual.Gauge.Item) -> some View {
        let ratio = item.ratio
        let tone: LedgerAgentVisual.Tone = item.target.map { LedgerAgentVisual.tone(of: item.value - $0, better: gauge.better) } ?? .neutral
        let color = tone == .neutral ? accent ?? LedgerAgentPalette.ink : LedgerAgentVisualText.color(tone)
        return VStack(spacing: 6) {
            ZStack {
                Circle().stroke(LedgerAgentPalette.rule, lineWidth: 8)
                Circle().trim(from: 0, to: min(max(ratio, 0), 1))
                    .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if ratio > 1 {
                    // Past full, the overshoot laps the ring a second time, thinner.
                    Circle().trim(from: 0, to: min(ratio - 1, 1))
                        .stroke(color.opacity(0.5), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(9)
                }
                if let target = item.targetRatio, target > 0, target <= 1 {
                    Capsule().fill(LedgerAgentPalette.expense).frame(width: 2, height: 12)
                        .offset(y: -38)
                        .rotationEffect(.degrees(360 * target))
                }
                VStack(spacing: 0) {
                    Text(verbatim: LedgerAgentVisual.percent(ratio).replacingOccurrences(of: "+", with: ""))
                        .balancedFont(size: LedgerType.body, weight: .semibold).monospacedDigit().foregroundStyle(LedgerAgentPalette.ink)
                        .minimumScaleFactor(0.6).lineLimit(1)
                    if let maximum = item.maximum {
                        Text(verbatim: "\(LedgerAgentVisual.plain(item.value))/\(LedgerAgentVisual.plain(maximum))")
                            .balancedFont(size: LedgerType.tiny).monospacedDigit().foregroundStyle(LedgerAgentPalette.meta)
                            .minimumScaleFactor(0.6).lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(width: 84, height: 84)
            HStack(spacing: 3) {
                Text(verbatim: item.label).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.ink).lineLimit(1)
                if item.link != nil {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(LedgerAgentPalette.edge)
                }
            }
            if let note = item.note {
                Text(verbatim: note).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Matrix

/// A grid of values, each cell shaded by its size against the largest.
/// Tapping a cell names its row and column underneath.
private struct LedgerAgentMatrixView: View {
    let matrix: LedgerAgentVisual.Matrix
    let unit: String?
    @State private var selected: Cell?
    @Environment(\.ledgerAgentAccent) private var accent
    @Environment(\.openURL) private var openURL

    private struct Cell: Equatable {
        let row: Int
        let column: Int
    }

    private static let labelWidth: CGFloat = 76
    private static let cellWidth: CGFloat = 62

    var body: some View {
        let peak = matrix.peak
        VStack(alignment: .leading, spacing: 8) {
            LedgerAgentVisualCaption(text: matrix.title, aside: LedgerAgentVisual.unitCaption([unit]))
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Color.clear.frame(height: 22)
                    ForEach(Array(matrix.rows.enumerated()), id: \.offset) { _, row in
                        LedgerAgentLinked(link: row.link) {
                            Text(verbatim: row.label).balancedFont(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.ink).lineLimit(1)
                                .frame(width: Self.labelWidth, height: 30, alignment: .leading)
                        }
                    }
                    if matrix.totals {
                        Text("合计").balancedFont(size: LedgerType.note, weight: .semibold).foregroundStyle(LedgerAgentPalette.ink)
                            .frame(width: Self.labelWidth, height: 30, alignment: .leading)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 2) {
                            ForEach(Array(matrix.columns.enumerated()), id: \.offset) { _, column in
                                Text(verbatim: column).balancedFont(size: LedgerType.tiny).foregroundStyle(LedgerAgentPalette.meta).lineLimit(1)
                                    .frame(width: Self.cellWidth, height: 22)
                            }
                            if matrix.totals {
                                Text("合计").balancedFont(size: LedgerType.tiny, weight: .semibold).foregroundStyle(LedgerAgentPalette.meta)
                                    .frame(width: Self.cellWidth, height: 22)
                            }
                        }
                        ForEach(Array(matrix.rows.enumerated()), id: \.offset) { rowIndex, row in
                            HStack(spacing: 2) {
                                ForEach(Array(row.values.enumerated()), id: \.offset) { columnIndex, value in
                                    cell(value, peak: peak, cell: Cell(row: rowIndex, column: columnIndex))
                                }
                                if matrix.totals { total(row.total) }
                            }
                        }
                        if matrix.totals {
                            HStack(spacing: 2) {
                                ForEach(Array(matrix.columnTotals.enumerated()), id: \.offset) { _, value in total(value) }
                                total(matrix.columnTotals.reduce(0, +))
                            }
                        }
                    }
                }
            }
            if let selected, let value = matrix.rows[selected.row].values[selected.column] {
                let row = matrix.rows[selected.row]
                HStack {
                    Text(verbatim: "\(row.label) · \(matrix.columns[selected.column])").balancedFont(size: LedgerType.note, weight: .medium)
                        .foregroundStyle(LedgerAgentPalette.ink)
                    Spacer()
                    Text(verbatim: LedgerAgentVisual.amount(value, unit: unit)).balancedFont(size: LedgerType.note).monospacedDigit()
                        .foregroundStyle(LedgerAgentPalette.ink)
                    if row.total != 0 {
                        Text(verbatim: LedgerAgentVisual.percent(value / row.total).replacingOccurrences(of: "+", with: ""))
                            .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(LedgerAgentPalette.meta)
                    }
                    if let link = row.link {
                        Button { openURL(link) } label: {
                            Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(LedgerAgentPalette.ink).frame(width: 32, height: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("打开账本里的对应页面"))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(LedgerAgentPalette.sunken)
            }
        }
    }

    @ViewBuilder private func cell(_ value: Double?, peak: Double, cell: Cell) -> some View {
        let level = value.map { peak > 0 ? abs($0) / peak : 0 } ?? 0
        Text(verbatim: value.map(LedgerAgentVisual.plain) ?? "")
            .balancedFont(size: LedgerType.note).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(level > 0.55 ? LedgerAgentPalette.page : LedgerAgentPalette.ink)
            .padding(.horizontal, 3)
            .frame(width: Self.cellWidth, height: 30)
            .background(value == nil ? Color.clear : (accent ?? LedgerAgentPalette.ink).opacity(0.06 + 0.84 * level),
                        in: RoundedRectangle(cornerRadius: 2))
            .overlay {
                if selected == cell { RoundedRectangle(cornerRadius: 2).stroke(LedgerAgentPalette.expense, lineWidth: 1.5) }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard value != nil else { return }
                withLedgerAnimation(LedgerMotion.selection) { selected = selected == cell ? nil : cell }
            }
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: "\(matrix.rows[cell.row].label) \(matrix.columns[cell.column]) \(value.map { LedgerAgentVisual.amount($0, unit: unit) } ?? "")"))
    }

    private func total(_ value: Double) -> some View {
        Text(verbatim: LedgerAgentVisual.plain(value))
            .balancedFont(size: LedgerType.note, weight: .semibold).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(LedgerAgentPalette.ink)
            .frame(width: Self.cellWidth, height: 30)
            .overlay(alignment: .top) { LedgerAgentPalette.rule.frame(height: 1) }
    }
}

// MARK: - Transactions

/// Entries in the app's transaction-row voice, under a date per day. A row
/// opens its day's transactions unless the model linked another page.
private struct LedgerAgentTransactionsView: View {
    let list: LedgerAgentVisual.Transactions
    let unit: String?
    @State private var expanded = false
    @Environment(\.ledgerAgentStyle) private var style
    @Environment(\.ledgerAccountLabels) private var accountLabels

    var body: some View {
        let shown = expanded ? list.items : Array(list.items.prefix(LedgerAgentVisual.Transactions.collapsedItems))
        VStack(alignment: .leading, spacing: 0) {
            LedgerAgentVisualCaption(text: list.title).padding(.bottom, 6)
            ForEach(Array(list.days(shown).enumerated()), id: \.offset) { _, day in
                Text(verbatim: LedgerAgentVisual.dayString(day.date)).balancedMono(size: LedgerType.note).foregroundStyle(LedgerAgentPalette.meta)
                    .padding(.top, 8).padding(.bottom, 2)
                ForEach(Array(day.items.enumerated()), id: \.offset) { _, item in
                    LedgerAgentLinked(link: item.destination) { row(item) }
                }
            }
            if list.items.count > LedgerAgentVisual.Transactions.collapsedItems {
                LedgerAgentExpandButton(expanded: $expanded, count: list.items.count, noun: String(localized: "笔"))
            }
        }
    }

    /// A row names what the entry was booked to as a category tag, never
    /// left out: an entry the model gave no account for reads 未分类, so a list
    /// of imported transactions always shows where each one went.
    private func row(_ item: LedgerAgentVisual.Transactions.Item) -> some View {
        let title = [item.payee, item.narration].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let amount = (item.amount > 0 ? "+" : "") + LedgerAgentVisual.amount(item.amount, unit: item.currency ?? unit)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol(item.account))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(LedgerAgentPalette.secondary)
                .frame(width: 30, height: 30)
                .background(LedgerAgentPalette.sunken, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            LedgerTransactionLine(
                title: title.isEmpty ? String(localized: "未命名交易") : title,
                subtitle: item.tags.isEmpty ? nil : item.tags.map { "#" + $0 }.joined(separator: " "),
                amount: amount, isIncome: item.amount > 0,
                category: LedgerCategoryLabel(account: item.account, labels: accountLabels),
                showsAmountSign: false)
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { LedgerAgentPalette.rule.frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ledger-agent-visual-transaction")
    }

    private func symbol(_ account: String?) -> String {
        switch account?.split(separator: ":").first.map(String.init) {
        case "Income": "arrow.down.left"
        case "Assets": "building.columns"
        case "Liabilities": "creditcard"
        case "Equity": "scalemass"
        default: "arrow.up.right"
        }
    }
}
#endif
