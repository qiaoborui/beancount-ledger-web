import SwiftUI

/// Dates and lines the event pages share.
enum LedgerEventText {
    /// "3/28", for the narrow date columns.
    static func short(_ text: String) -> String {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? "\(parts[1])/\(parts[2])" : text
    }

    /// "2026年3月28日 – 4月2日"; the second year only when it is another one.
    static func range(_ start: String, _ end: String?) -> String {
        guard let first = LedgerDateRange.parse(start) else { return start }
        let from = LedgerDateLabel.yearMonthDay(first)
        guard let end, end != start, let last = LedgerDateRange.parse(end) else { return from }
        return from + " – " + (LedgerEventDay.year(start) == LedgerEventDay.year(end)
            ? LedgerDateLabel.monthDay(last) : LedgerDateLabel.yearMonthDay(last))
    }

    static func monthDay(_ text: String) -> String { LedgerDateRange.parse(text).map(LedgerDateLabel.monthDay) ?? text }
    static func weekday(_ text: String) -> String { LedgerDateRange.parse(text).map(LedgerDateLabel.weekday) ?? "" }

    static func before(_ event: LedgerEvent) -> String {
        event.isTrip ? String(localized: "出发前") : String(localized: "开始前")
    }

    static func during(_ event: LedgerEvent) -> String {
        event.isTrip ? String(localized: "途中") : String(localized: "期间")
    }

    static func after(_ event: LedgerEvent) -> String {
        event.isTrip ? String(localized: "回来后") : String(localized: "结束后")
    }

    /// "6 天 · 16 笔", "进行中 · 第 5 天 · 9 笔", "还有 12 天 · 2 笔".
    static func detail(_ event: LedgerEvent, today: String) -> String {
        let count = String(localized: "\(event.transactionCount) 笔")
        guard let start = event.start else { return "\(event.tag) · \(count)" }
        if event.isUpcoming(today: today) {
            let days = (LedgerEventDay.count(from: today, through: start) ?? 1) - 1
            return String(localized: "还有 \(days) 天") + " · " + count
        }
        if event.isOngoing(today: today) {
            return String(localized: "进行中 · 第 \(event.elapsedDays(today: today)) 天") + " · " + count
        }
        return String(localized: "\(event.length(today: today) ?? 1) 天") + " · " + count
    }
}

/// An event's or a period's money: what it cost, or in green what it brought in.
struct LedgerEventAmount: View {
    let net: Int
    let currency: String
    var size: CGFloat = LedgerType.body
    var color: Color = BalancedPalette.ink
    var showsCurrency = false
    var currencyScale: CGFloat?

    var body: some View {
        BalancedAmount(minorUnits: MoneyText.magnitude(net), currency: currency, size: size,
                       color: net < 0 ? BalancedPalette.income : color, prefix: net < 0 ? "+" : "",
                       showsCurrency: showsCurrency, currencyScale: currencyScale)
    }
}

/// Which currency a page draws; only shown when there is more than one, since
/// they are never added together.
struct LedgerEventCurrencyPicker: View {
    let amounts: [EventTagAmount]
    let selection: String
    let select: (String) -> Void

    var body: some View {
        if amounts.count > 1 {
            ScrollView(.horizontal) {
                HStack(spacing: LedgerSpace.small) {
                    ForEach(amounts) { amount in
                        let selected = amount.currency == selection
                        Button { select(amount.currency) } label: {
                            HStack(spacing: 6) {
                                Text(amount.currency).balancedFont(size: LedgerType.note, weight: .medium)
                                    .foregroundStyle(selected ? BalancedPalette.onMark : BalancedPalette.secondary)
                                LedgerEventAmount(net: amount.net, currency: amount.currency, size: LedgerType.note,
                                                  color: selected ? BalancedPalette.onMark : BalancedPalette.secondary)
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                            .background(selected ? BalancedPalette.mark : BalancedPalette.sunken, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }
}

/// A section's title with a note at the end.
struct LedgerEventHeading: View {
    let title: String
    var trailing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
            Spacer(minLength: LedgerSpace.small)
            if let trailing {
                Text(trailing).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Diagonal lines, for an event that is not over.
private struct LedgerEventHatch: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var offset = rect.minY - rect.width
        while offset < rect.maxY {
            path.move(to: CGPoint(x: rect.minX, y: offset + rect.width))
            path.addLine(to: CGPoint(x: rect.maxX, y: offset))
            offset += 5
        }
        return path
    }
}

/// The year's events where they were: see `LedgerEventSkyline`.
struct LedgerEventSkylineChart: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let events: [LedgerEvent]
    let year: Int
    let currency: String
    let today: String
    let selection: String?
    let select: (String) -> Void
    private let height: CGFloat = 108

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { proxy in
                let bars = LedgerEventSkyline.bars(events, year: year, currency: currency, today: today,
                                                   width: proxy.size.width, height: height)
                ZStack(alignment: .bottomLeading) {
                    ForEach(bars.sorted { $0.width > $1.width }) { bar in
                        shape(bar).offset(x: bar.x)
                    }
                    if let bar = bars.first(where: { $0.id == selection }), let event = events.first(where: { $0.id == bar.id }) {
                        label(event, bar: bar, width: proxy.size.width)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    if let id = LedgerEventSkyline.hit(bars, x: tap.location.x) { select(id) }
                })
            }
            .frame(height: height + labelHeight)
            .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 0.5) }
            HStack(spacing: 0) {
                ForEach(1...12, id: \.self) { month in
                    Text(verbatim: "\(month)").balancedFont(size: LedgerType.tiny).foregroundStyle(BalancedPalette.meta)
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private var labelHeight: CGFloat { dynamicTypeSize.isAccessibilitySize ? 80 : 44 }

    @ViewBuilder private func shape(_ bar: LedgerEventSkyline.Bar) -> some View {
        let event = events.first { $0.id == bar.id }
        let selected = bar.id == selection
        let outline = UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous)
        Group {
            if event?.isOngoing(today: today) == true || event?.isUpcoming(today: today) == true {
                LedgerEventHatch().stroke(selected ? BalancedPalette.ink : BalancedPalette.chartMuted, lineWidth: 2)
                    .background(BalancedPalette.page)
                    .clipShape(outline)
            } else {
                outline.fill(selected ? BalancedPalette.ink : BalancedPalette.chartMuted)
            }
        }
        // A bar in front of a longer one keeps its own edge.
        .overlay(outline.stroke(BalancedPalette.page, lineWidth: 1))
        .frame(width: bar.width, height: bar.height)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: accessibilityText(event)))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select(bar.id) }
    }

    private func accessibilityText(_ event: LedgerEvent?) -> String {
        guard let event, let start = event.start else { return "" }
        let amount = session.amountsVisible
            ? MoneyText.format(minorUnits: event.amount(currency).net, currency: currency) : String(localized: "金额已隐藏")
        return "\(event.name), \(LedgerEventText.range(start, event.end)), \(amount)"
    }

    /// Centred on its bar, but never past the page's edges.
    private func label(_ event: LedgerEvent, bar: LedgerEventSkyline.Bar, width: CGFloat) -> some View {
        let column = min(width, 160)
        let center = min(max(bar.center, column / 2), width - column / 2)
        let alignment: HorizontalAlignment = bar.center < column / 2 ? .leading : bar.center > width - column / 2 ? .trailing : .center
        return VStack(alignment: alignment, spacing: 1) {
            Text(event.name).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.ink)
                .lineLimit(1)
            LedgerEventAmount(net: event.amount(currency).net, currency: currency, size: LedgerType.note)
        }
        .frame(width: column, alignment: Alignment(horizontal: alignment, vertical: .bottom))
        .padding(.bottom, bar.height + 6)
        .offset(x: center - column / 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// What an event cost by day, or by week or month when it is long.
struct LedgerEventRhythmChart: View {
    @EnvironmentObject private var session: LedgerSession
    let columns: [LedgerEventRhythm.Column]
    let unit: LedgerEventRhythm.Unit
    let currency: String
    let selection: String?
    let select: (String) -> Void
    private let height: CGFloat = 84

    var body: some View {
        let largest = max(1, columns.map(\.spend).max() ?? 1)
        let labelled = Set(labels)
        VStack(spacing: 6) {
            GeometryReader { proxy in
                let slot = proxy.size.width / CGFloat(max(1, columns.count))
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(columns) { column in
                        let selected = column.id == selection
                        UnevenRoundedRectangle(topLeadingRadius: radius(slot), topTrailingRadius: radius(slot), style: .continuous)
                            .fill(selected ? BalancedPalette.ink : BalancedPalette.chartMuted)
                            .frame(height: column.spend > 0 ? max(3, height * CGFloat(column.spend) / CGFloat(largest)) : 1)
                            .padding(.horizontal, min(4, slot * 0.12))
                            .overlay(alignment: .top) {
                                if selected {
                                    LedgerEventAmount(net: column.spend, currency: currency, size: LedgerType.note)
                                        .fixedSize()
                                        .offset(y: -20)
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(width: slot)
                            .accessibilityElement()
                            .accessibilityLabel(Text(verbatim: accessibilityText(column)))
                            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { select(column.id) }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    let index = Int(tap.location.x / slot)
                    if columns.indices.contains(index) { select(columns[index].id) }
                })
            }
            .frame(height: height + 24)
            HStack(spacing: 0) {
                ForEach(columns) { column in
                    Color.clear.frame(height: 14).overlay {
                        if labelled.contains(column.id) {
                            Text(axis(column)).balancedFont(size: LedgerType.tiny)
                                .foregroundStyle(column.id == selection ? BalancedPalette.ink : BalancedPalette.meta)
                                .fixedSize()
                        }
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func radius(_ slot: CGFloat) -> CGFloat { min(6, slot * 0.2) }

    private func axis(_ column: LedgerEventRhythm.Column) -> String {
        unit == .month ? LedgerDateLabel.month(number: Int(column.start.dropFirst(5).prefix(2)) ?? 1) : LedgerEventText.short(column.start)
    }

    /// At most seven labels, evenly apart.
    private var labels: [String] {
        guard columns.count > 7 else { return columns.map(\.id) }
        let step = Int((Double(columns.count) / 6).rounded(.up))
        return stride(from: 0, to: columns.count, by: step).map { columns[$0].id }
    }

    private func accessibilityText(_ column: LedgerEventRhythm.Column) -> String {
        let amount = session.amountsVisible
            ? MoneyText.format(minorUnits: column.spend, currency: currency) : String(localized: "金额已隐藏")
        let day = column.start == column.end ? LedgerEventText.monthDay(column.start) : LedgerEventText.range(column.start, column.end)
        return "\(day), \(amount), " + String(localized: "\(column.count) 笔")
    }
}
