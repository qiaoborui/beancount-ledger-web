import SwiftUI

/// 投资's currency pill: what the total is added up in, and whether each
/// holding prints in the currency it is priced in.
struct InvestmentCurrencyMenu: View {
    @EnvironmentObject private var session: LedgerSession
    let portfolio: LedgerPortfolio?
    @Binding var showsNative: Bool

    private var currencies: [String] {
        let picked = session.investmentCurrency
        return ([picked] + (portfolio?.currencies ?? [])).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }.sorted()
    }

    var body: some View {
        Menu {
            Picker("合计折算成", selection: Binding(get: { session.investmentCurrency }, set: { session.setInvestmentCurrency($0) })) {
                ForEach(currencies, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            .pickerStyle(.inline)
            Toggle("持仓显示原币", isOn: $showsNative)
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: session.investmentCurrency).balancedFont(size: LedgerType.body)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(BalancedPalette.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("合计折算成 \(session.investmentCurrency)")
        .accessibilityIdentifier("investments-currency")
    }
}

/// 投资: what the holdings are worth against what was put in, then the
/// holdings themselves by asset, currency or account.
struct InvestmentsReport: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.ledgerReadableContentWidth) private var contentWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let data: LedgerPortfolio
    let showsNative: Bool

    @AppStorage("ledger.investments.span") private var span = LedgerPortfolioSpan.year
    @AppStorage("ledger.investments.grouping") private var grouping = LedgerPortfolioGrouping.asset
    @State private var selection: Double?
    @State private var showsClosed = false
    /// The holding whose price is being typed in.
    @State private var pricing: LedgerPortfolioAsset?

    private var visible: Bool { session.amountsVisible }
    /// An iPad or a Mac column wide enough for the holdings as a table. At
    /// accessibility text sizes the columns would truncate every figure.
    private var wide: Bool {
        LedgerWideLayout.usesColumns(contentWidth: contentWidth, isPhone: LedgerWideLayout.isPhone)
            && !dynamicTypeSize.isAccessibilitySize
    }

    var body: some View {
        if data.isEmpty {
            BalancedEmptyState(glyph: "chart.line.uptrend.xyaxis", title: String(localized: "暂无投资持仓"),
                               detail: String(localized: "账本里记了基金、股票这类持仓后，会显示在这里。"))
        } else {
            VStack(alignment: .leading, spacing: LedgerSpace.section) {
                trend
                if !data.holdings.isEmpty { holdings }
                if data.totals.realized != nil || !data.closed.isEmpty { realized }
                footer
            }
            .foregroundStyle(BalancedPalette.ink)
        }
    }

    // MARK: Trend

    private var trend: some View {
        let shown = span.slice(data.history, end: data.history.last?.date ?? "", date: \.date)
        let points = LedgerPortfolioChart.points(shown)
        let picked = selection.flatMap { LedgerPortfolioChart.nearest($0, in: points) }.map { shown[$0] }
        return VStack(alignment: .leading, spacing: LedgerSpace.card) {
            hero(picked)
            if points.count > 1 {
                VStack(spacing: 6) {
                    HStack(spacing: LedgerSpace.medium) {
                        InvestmentChartKey(mark: .line, title: String(localized: "市值"))
                        InvestmentChartKey(mark: .dashed, title: String(localized: "投入"))
                        Spacer(minLength: 0)
                    }
                    InvestmentTrendChart(points: points, selection: $selection)
                        .frame(height: wide ? 240 : 168)
                        .accessibilityLabel("市值走势")
                        .accessibilityValue(trendDescription(shown))
                        .accessibilityIdentifier("investments-trend")
                    InvestmentChartDates(dates: shown.map(\.date))
                }
                InvestmentSpanPicker(span: $span)
                    .frame(maxWidth: wide ? 420 : .infinity)
            }
            metrics
        }
        .sensoryFeedback(.selection, trigger: picked?.date) { _, new in new != nil }
        .onChange(of: span) { selection = nil }
    }

    private func hero(_ picked: LedgerPortfolioPoint?) -> some View {
        let gain = picked.map(\.gain) ?? data.totals.gain
        let ratio = picked.map { LedgerPortfolio.ratio($0.gain, of: $0.cost) } ?? data.totals.gainRatio
        return VStack(alignment: .leading, spacing: LedgerSpace.tight) {
            Text(picked.map { InvestmentFigure.day($0.date) } ?? String(localized: "持仓市值"))
                .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Text(visible ? MoneyText.format(minorUnits: picked?.value ?? data.totals.value, currency: data.currency) : InvestmentFigure.hidden)
                .balancedFont(size: LedgerType.hero, weight: .semibold, relativeTo: .title)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("浮动收益").foregroundStyle(BalancedPalette.meta)
                if gain == nil {
                    Text("缺少成本").foregroundStyle(BalancedPalette.secondary)
                } else {
                    Text(InvestmentFigure.money(gain, currency: data.currency, page: data.currency, visible: visible, signed: true)
                         + "  " + InvestmentFigure.percent(ratio, visible: visible))
                        .monospacedDigit().foregroundStyle(InvestmentFigure.color(gain, visible: visible))
                }
            }
            .balancedFont(size: LedgerType.body)
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("investments-total")
    }

    private func trendDescription(_ shown: [LedgerPortfolioPoint]) -> String {
        guard visible, let first = shown.first, let last = shown.last else { return String(localized: "金额已隐藏") }
        func at(_ point: LedgerPortfolioPoint) -> String {
            InvestmentFigure.day(point.date) + " " + MoneyText.format(minorUnits: point.value, currency: data.currency)
        }
        return at(first) + "，" + at(last)
    }

    /// 投入成本, and where the gain came from: the prices or, with holdings in
    /// another currency, the exchange rates.
    private var metrics: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: LedgerSpace.medium))
            : AnyLayout(HStackLayout(alignment: .top, spacing: LedgerSpace.medium))
        return VStack(alignment: .leading, spacing: LedgerSpace.small) {
            layout {
                metric(String(localized: "投入成本"), data.totals.gain == nil ? nil : data.totals.cost, gain: false)
                if data.hasForeignHoldings {
                    metric(String(localized: "价格涨跌"), data.totals.priceGain, gain: true)
                    metric(String(localized: "汇率影响"), data.totals.fxGain, gain: true)
                } else {
                    metric(String(localized: "浮动收益"), data.totals.gain, gain: true)
                }
            }
            if data.totals.costMissing > 0 {
                note(String(localized: "\(data.totals.costMissing) 个品种没有记成本，未计入收益"))
            }
            if data.hasForeignHoldings, data.totals.gain != nil, data.totals.priceGain == nil {
                note(String(localized: "缺少买入当天的汇率，无法拆分价格和汇率"))
            }
        }
    }

    private func metric(_ title: String, _ amount: Int?, gain: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Text(InvestmentFigure.money(amount, currency: data.currency, page: data.currency, visible: visible, signed: gain))
                .balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit()
                .foregroundStyle(gain ? InvestmentFigure.color(amount, visible: visible) : BalancedPalette.ink)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(text).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Holdings

    private var holdings: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.medium) {
            HStack(alignment: .firstTextBaseline) {
                Text("持仓").balancedFont(size: LedgerType.title, weight: .semibold, relativeTo: .title2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text("\(data.holdings.count) 个品种").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
            LedgerCardSegments(options: LedgerPortfolioGrouping.allCases, selection: $grouping, title: groupingTitle,
                               identifier: { "investments-group-\($0.rawValue)" })
                .frame(maxWidth: wide ? 420 : .infinity)
            VStack(alignment: .leading, spacing: 0) {
                if wide { InvestmentColumnsHeader() }
                ForEach(data.groups(by: grouping, native: showsNative)) { group in
                    if !group.title.isEmpty { groupHeader(group) }
                    ForEach(group.rows) { row in
                        NavigationLink { InvestmentDetailView(asset: row.asset, portfolio: data) } label: {
                            InvestmentRow(row: row, portfolio: data, showsQuantity: grouping == .account, wide: wide)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("investment-row-\(row.id)")
                    }
                }
            }
            if !data.unvalued.isEmpty { unvalued }
        }
    }

    private func groupingTitle(_ grouping: LedgerPortfolioGrouping) -> String {
        switch grouping {
        case .asset: String(localized: "品种")
        case .currency: String(localized: "币种")
        case .account: String(localized: "账户")
        }
    }

    private func groupHeader(_ group: LedgerPortfolioGroup) -> some View {
        let foreign = grouping == .currency && group.id != data.currency
        let caption = foreign ? data.rate(of: group.id).map { InvestmentFigure.rateLine($0, into: data.currency) } : nil
        let share = InvestmentFigure.percent(data.share(of: group.value), visible: visible, signed: false)
        return HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).balancedFont(size: LedgerType.body, weight: .semibold).lineLimit(1)
                if let caption {
                    Text(caption).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(foreign
                     ? InvestmentFigure.money(group.nativeValue, currency: group.id, page: data.currency, visible: visible)
                     : InvestmentFigure.money(group.value, currency: data.currency, page: data.currency, visible: visible))
                    .balancedFont(size: LedgerType.body, weight: .semibold).monospacedDigit()
                Text("占 \(share)").balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
        }
        .padding(.top, 20)
        .padding(.bottom, LedgerSpace.small)
        .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 0.5) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// Holdings the total leaves out, what the ledger is missing for them and
    /// where to add it. Rates update themselves there; prices are typed in.
    private var unvalued: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("未计入合计").balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.secondary)
                .padding(.bottom, LedgerSpace.tight)
                .accessibilityAddTraits(.isHeader)
            ForEach(data.unvalued) { asset in
                HStack(spacing: LedgerSpace.medium) {
                    NavigationLink { InvestmentDetailView(asset: asset, portfolio: data) } label: { unvaluedLabel(asset) }
                        .buttonStyle(.plain)
                    if asset.missing == .price, session.canEditPrices {
                        Button { pricing = asset } label: { action(String(localized: "录入价格")) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("investments-add-price-\(asset.commodity)")
                    }
                }
            }
            if session.canEditPrices, data.unvalued.contains(where: { $0.missing == .rate }) {
                NavigationLink { LedgerPricesView().toolbar(.visible, for: .navigationBar) } label: {
                    action(String(localized: "补汇率"))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("investments-add-rate")
            }
        }
        .padding(LedgerSpace.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
        .accessibilityIdentifier("investments-unvalued")
        .sheet(item: $pricing) { asset in
            LedgerPriceEntrySheet(commodity: asset.commodity, currency: asset.lots.first?.costCurrency ?? data.currency)
                .ledgerPrivacyProtectedSheet()
        }
    }

    private func unvaluedLabel(_ asset: LedgerPortfolioAsset) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text(asset.title).balancedFont(size: LedgerType.body).lineLimit(1)
                Text(missing(asset)).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let price = asset.price {
                Text(InvestmentFigure.money(asset.figures.nativeValue, currency: price.currency, page: data.currency, visible: visible))
                    .balancedFont(size: LedgerType.body).monospacedDigit()
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func action(_ title: String) -> some View {
        Text(title).balancedFont(size: LedgerType.note, weight: .medium)
            .foregroundStyle(BalancedPalette.ink)
            .padding(.horizontal, LedgerSpace.medium)
            .frame(minHeight: 32)
            .background(LedgerCardPalette.well, in: Capsule(style: .continuous))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private func missing(_ asset: LedgerPortfolioAsset) -> String {
        if asset.missing == .rate, let price = asset.price {
            return String(localized: "账本里没有 \(price.currency) 兑 \(data.currency) 的汇率")
        }
        return String(localized: "账本里没有 \(asset.commodity) 的价格")
    }

    // MARK: Realized

    private var realized: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.2)) { showsClosed.toggle() } } label: {
                HStack(spacing: LedgerSpace.small) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已实现收益").balancedFont(size: LedgerType.body, weight: .medium)
                        if !data.closed.isEmpty {
                            Text("含 \(data.closed.count) 个已清仓品种").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                        }
                    }
                    Spacer(minLength: 8)
                    gainText(data.totals.realized)
                    if !data.closed.isEmpty {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(BalancedPalette.edge)
                            .rotationEffect(.degrees(showsClosed ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(data.closed.isEmpty)
            .accessibilityValue(data.closed.isEmpty ? "" : showsClosed ? String(localized: "已展开") : String(localized: "已收起"))
            .accessibilityIdentifier("investments-realized")
            if showsClosed {
                ForEach(data.closed) { asset in
                    HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.medium) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(asset.title).balancedFont(size: LedgerType.body).lineLimit(1)
                            if let closedAt = asset.closedAt {
                                Text("\(InvestmentFigure.day(closedAt)) 清仓").balancedFont(size: LedgerType.note)
                                    .foregroundStyle(BalancedPalette.meta)
                            }
                        }
                        Spacer(minLength: 8)
                        gainText(asset.realized)
                    }
                    .padding(.vertical, 10)
                    .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .overlay(alignment: .top) { BalancedPalette.rule.frame(height: 0.5) }
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
    }

    private func gainText(_ amount: Int?) -> some View {
        Text(InvestmentFigure.money(amount, currency: data.currency, page: data.currency, visible: visible, signed: true))
            .balancedFont(size: LedgerType.body).monospacedDigit()
            .foregroundStyle(InvestmentFigure.color(amount, visible: visible))
    }

    @ViewBuilder private var footer: some View {
        let rates = data.rates.map { InvestmentFigure.rateLine($0, into: data.currency) }
        let priced = data.pricedAt.map { [String(localized: "行情截至 \(InvestmentFigure.day($0))")] } ?? []
        if !(priced + rates).isEmpty {
            note((priced + rates).joined(separator: " · ")).monospacedDigit()
        }
    }
}

/// The figure columns of the wide 持仓 table; the name takes what is left.
/// Sized for a 720pt column, the narrowest the table shows at.
private enum InvestmentColumns {
    static let spacing: CGFloat = 12
    static let sparkline: CGFloat = 64
    static let quantity: CGFloat = 76
    static let money: CGFloat = 104
    static let share: CGFloat = 52
}

private struct InvestmentColumnsHeader: View {
    var body: some View {
        HStack(spacing: InvestmentColumns.spacing) {
            title(String(localized: "品种")).frame(maxWidth: .infinity, alignment: .leading)
            title(String(localized: "近一年")).frame(width: InvestmentColumns.sparkline, alignment: .leading)
            title(String(localized: "数量")).frame(width: InvestmentColumns.quantity, alignment: .trailing)
            title(String(localized: "成本")).frame(width: InvestmentColumns.money, alignment: .trailing)
            title(String(localized: "市值")).frame(width: InvestmentColumns.money, alignment: .trailing)
            title(String(localized: "浮动收益")).frame(width: InvestmentColumns.money, alignment: .trailing)
            title(String(localized: "占比")).frame(width: InvestmentColumns.share, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { TerminalRule() }
        .accessibilityHidden(true)
    }

    private func title(_ text: String) -> some View {
        Text(text).balancedFont(size: LedgerType.note, weight: .medium).foregroundStyle(BalancedPalette.meta).lineLimit(1)
    }
}

/// A line of 持仓: name over code and price (or quantity, under an account),
/// the last year of prices, then the value over its gain.
private struct InvestmentRow: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let row: LedgerPortfolioRow
    let portfolio: LedgerPortfolio
    let showsQuantity: Bool
    let wide: Bool

    private var visible: Bool { session.amountsVisible }
    private var currency: String { row.currency(in: portfolio) }

    private var caption: String {
        let code = row.asset.title == row.asset.commodity ? [] : [row.asset.commodity]
        let detail = showsQuantity && !wide
            ? [InvestmentFigure.quantity(row.figures.quantity, visible: visible)]
            : row.asset.price.map { [InvestmentFigure.price($0.amount, currency: $0.currency)] } ?? []
        return (code + detail).joined(separator: " · ")
    }

    var body: some View {
        Group {
            if wide {
                columns
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: LedgerSpace.small) {
                    name
                    figures(alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: LedgerSpace.medium) {
                    name.frame(maxWidth: .infinity, alignment: .leading)
                    InvestmentSparkline(prices: row.asset.priceHistory).frame(width: 56, height: 24)
                    figures(alignment: .trailing).frame(width: 112, alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 10)
        .frame(minHeight: 56)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.asset.title)
        .accessibilityValue(spoken)
        .accessibilityAddTraits(.isButton)
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.asset.title).balancedFont(size: LedgerType.body, weight: .medium)
                .foregroundStyle(BalancedPalette.ink).lineLimit(1)
            Text(caption).balancedFont(size: LedgerType.note).monospacedDigit()
                .foregroundStyle(BalancedPalette.meta).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func figures(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(InvestmentFigure.money(row.currencyAmount, currency: currency, page: portfolio.currency, visible: visible))
                .balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit()
                .foregroundStyle(BalancedPalette.ink)
            Text(InvestmentFigure.percent(row.gainRatio, visible: visible))
                .balancedFont(size: LedgerType.note).monospacedDigit()
                .foregroundStyle(InvestmentFigure.color(row.gain, visible: visible))
        }
        .lineLimit(1).minimumScaleFactor(0.7)
    }

    private var columns: some View {
        HStack(spacing: InvestmentColumns.spacing) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            InvestmentSparkline(prices: row.asset.priceHistory).frame(width: InvestmentColumns.sparkline, height: 24)
            cell(InvestmentFigure.quantity(row.figures.quantity, visible: visible), width: InvestmentColumns.quantity)
            cell(InvestmentFigure.money(row.cost, currency: currency, page: portfolio.currency, visible: visible),
                 width: InvestmentColumns.money)
            cell(InvestmentFigure.money(row.currencyAmount, currency: currency, page: portfolio.currency, visible: visible),
                 width: InvestmentColumns.money, color: BalancedPalette.ink, weight: .medium)
            VStack(alignment: .trailing, spacing: 3) {
                cell(InvestmentFigure.money(row.gain, currency: currency, page: portfolio.currency, visible: visible, signed: true),
                     width: InvestmentColumns.money, color: InvestmentFigure.color(row.gain, visible: visible))
                cell(InvestmentFigure.percent(row.gainRatio, visible: visible), width: InvestmentColumns.money, color: BalancedPalette.meta)
            }
            cell(InvestmentFigure.percent(portfolio.share(of: row.figures.value), visible: visible, signed: false),
                 width: InvestmentColumns.share, color: BalancedPalette.meta)
        }
    }

    private func cell(_ text: String, width: CGFloat, color: Color = BalancedPalette.secondary, weight: BalancedWeight = .regular) -> some View {
        Text(text).balancedFont(size: LedgerType.note, weight: weight).monospacedDigit().foregroundStyle(color)
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: width, alignment: .trailing)
    }

    private var spoken: String {
        guard visible else { return String(localized: "金额已隐藏") }
        func money(_ amount: Int) -> String { MoneyText.format(minorUnits: amount, currency: currency) }
        var parts = [caption]
        if let value = row.currencyAmount { parts.append(String(localized: "市值") + " " + money(value)) }
        if let gain = row.gain {
            parts.append(String(localized: "浮动收益") + " " + money(gain) + " " + InvestmentFigure.percent(row.gainRatio, visible: true))
        }
        return parts.joined(separator: "，")
    }
}
