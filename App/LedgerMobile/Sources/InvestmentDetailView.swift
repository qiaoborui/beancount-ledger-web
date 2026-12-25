import SwiftUI

/// One holding: what it is worth in its own currency, its price against what
/// was paid, how the exchange rate moved it, and the accounts and purchases
/// behind it.
struct InvestmentDetailView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let asset: LedgerPortfolioAsset
    let portfolio: LedgerPortfolio

    @State private var span = LedgerPortfolioSpan.all

    private var visible: Bool { session.amountsVisible }
    private var figures: LedgerPortfolioFigures { asset.figures }
    /// The currency the holding is priced in.
    private var currency: String { asset.price?.currency ?? portfolio.currency }
    private var foreign: Bool { currency != portfolio.currency }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LedgerSpace.section) {
                VStack(alignment: .leading, spacing: LedgerSpace.card) {
                    hero
                    if asset.priceHistory.count > 1 { priceChart }
                    facts
                }
                if foreign, figures.gain != nil { conversion }
                if !asset.positions.isEmpty { accounts }
                if !asset.lots.isEmpty { purchases }
            }
            .foregroundStyle(BalancedPalette.ink)
            .padding(.horizontal, horizontalSizeClass == .regular ? 0 : LedgerSpace.page)
            .padding(.bottom, LedgerSpace.section)
        }
        .background(BalancedPalette.page)
        .terminalPageChrome(asset.title, isRoot: false, showsSync: false)
        .accessibilityIdentifier("investment-detail")
    }

    private func money(_ amount: Int?, _ currency: String, signed: Bool = false) -> String {
        InvestmentFigure.money(amount, currency: currency, page: portfolio.currency, visible: visible, signed: signed)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.tight) {
            Text("市值").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            Text(figures.nativeValue == nil ? String(localized: "没有价格")
                 : visible ? MoneyText.format(minorUnits: figures.nativeValue ?? 0, currency: currency) : InvestmentFigure.hidden)
                .balancedFont(size: LedgerType.hero, weight: .semibold, relativeTo: .title)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.small) {
                if let gain = figures.nativeGain {
                    Text(money(gain, currency, signed: true) + "  " + InvestmentFigure.percent(figures.nativeGainRatio, visible: visible))
                        .foregroundStyle(InvestmentFigure.color(gain, visible: visible))
                }
                if foreign, let value = figures.value {
                    Text("≈ " + (visible ? MoneyText.format(minorUnits: value, currency: portfolio.currency) : InvestmentFigure.hidden))
                        .foregroundStyle(BalancedPalette.meta)
                }
            }
            .balancedFont(size: LedgerType.body).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Price

    private var priceChart: some View {
        let shown = span.slice(asset.priceHistory, end: asset.priceHistory.last?.date ?? "", date: \.date)
        let prices = shown.enumerated().compactMap { index, price in
            LedgerDayNumber.of(price.date).map { InvestmentPriceChart.Mark(id: index, day: Double($0), amount: price.amount) }
        }
        let first = prices.first?.day ?? 0, last = prices.last?.day ?? 0
        // Only purchases paid in the price's own currency fit its axis.
        let purchases = asset.lots.enumerated().compactMap { index, lot -> InvestmentPriceChart.Mark? in
            guard lot.costCurrency == currency, let cost = lot.unitCost, let number = LedgerDayNumber.of(lot.date),
                  (first...max(first, last)).contains(Double(number)) else { return nil }
            return InvestmentPriceChart.Mark(id: index, day: Double(number), amount: cost)
        }
        return VStack(spacing: LedgerSpace.medium) {
            VStack(spacing: 6) {
                HStack(spacing: LedgerSpace.medium) {
                    InvestmentChartKey(mark: .line, title: String(localized: "价格"))
                    if asset.averageCost != nil { InvestmentChartKey(mark: .dashed, title: String(localized: "平均成本")) }
                    if !purchases.isEmpty { InvestmentChartKey(mark: .dot, title: String(localized: "买入")) }
                    Spacer(minLength: 0)
                }
                InvestmentPriceChart(prices: prices, purchases: purchases, averageCost: asset.averageCost)
                    .frame(height: 168)
                    .accessibilityLabel("价格走势")
                InvestmentChartDates(dates: shown.map(\.date))
            }
            InvestmentSpanPicker(span: $span)
        }
    }

    private var facts: some View {
        VStack(spacing: 0) {
            if let price = asset.price {
                fact(String(localized: "最新价格"), InvestmentFigure.price(price.amount, currency: price.currency),
                     note: InvestmentFigure.day(price.date))
            }
            if let cost = asset.averageCost {
                fact(String(localized: "平均成本"), InvestmentFigure.price(cost, currency: currency))
            }
            fact(String(localized: "数量"), InvestmentFigure.quantity(figures.quantity, visible: visible))
            fact(String(localized: "投入成本"), money(figures.nativeCost, currency))
            if let realized = asset.realized {
                fact(String(localized: "已实现收益"), money(realized, portfolio.currency, signed: true))
            }
        }
    }

    private func fact(_ title: String, _ value: String, note: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.small) {
            Text(title).foregroundStyle(BalancedPalette.secondary)
            if let note { Text(note).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta) }
            Spacer(minLength: 8)
            Text(value).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .balancedFont(size: LedgerType.body)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .accessibilityElement(children: .combine)
    }

    // MARK: Conversion

    /// The gain in the page's currency, split into what the price did and what
    /// the exchange rate did.
    private var conversion: some View {
        VStack(alignment: .leading, spacing: LedgerSpace.medium) {
            line(String(localized: "折合 \(portfolio.currency) 的收益"), figures.gain, weight: .semibold)
            if figures.priceGain != nil {
                line(String(localized: "价格涨跌"), figures.priceGain)
                line(String(localized: "汇率影响"), figures.fxGain)
            } else {
                Text("缺少买入当天的汇率，无法拆分价格和汇率")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
            if figures.fxGain != nil, let rates = asset.exchangeRates {
                Text("买入时平均 1 \(currency) = \(InvestmentFigure.rate(rates.bought)) \(portfolio.currency)，现在 \(InvestmentFigure.rate(rates.now))")
                    .balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(LedgerSpace.card)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
        .accessibilityIdentifier("investment-conversion")
    }

    private func line(_ title: String, _ amount: Int?, weight: BalancedWeight = .regular) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer(minLength: 8)
            Text(money(amount, portfolio.currency, signed: true)).monospacedDigit()
                .foregroundStyle(InvestmentFigure.color(amount, visible: visible))
        }
        .balancedFont(size: LedgerType.body, weight: weight)
        .accessibilityElement(children: .combine)
    }

    // MARK: Accounts and purchases

    private var accounts: some View {
        section(String(localized: "账户"), count: asset.positions.count) {
            ForEach(asset.positions) { position in
                row(position.title, caption: InvestmentFigure.quantity(position.figures.quantity, visible: visible), position.figures)
            }
        }
    }

    private var purchases: some View {
        section(String(localized: "买入批次"), count: asset.lots.count) {
            ForEach(Array(asset.lots.enumerated()), id: \.offset) { _, lot in
                row(InvestmentFigure.day(lot.date), caption: purchaseCaption(lot), lot.figures)
            }
        }
    }

    private func purchaseCaption(_ lot: LedgerPortfolioLot) -> String {
        let quantity = InvestmentFigure.quantity(lot.figures.quantity, visible: visible)
        guard let cost = lot.unitCost, let costCurrency = lot.costCurrency else { return quantity }
        return quantity + " × " + InvestmentFigure.price(cost, currency: costCurrency)
    }

    private func section(_ title: String, count: Int, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).balancedFont(size: LedgerType.body, weight: .semibold)
                Spacer(minLength: 8)
                Text(verbatim: "\(count)").balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
            .padding(.bottom, LedgerSpace.small)
            .overlay(alignment: .bottom) { BalancedPalette.ruleStrong.frame(height: 0.5) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            rows()
        }
    }

    private func row(_ title: String, caption: String, _ figures: LedgerPortfolioFigures) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.medium) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).balancedFont(size: LedgerType.body).lineLimit(1)
                Text(caption).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(money(figures.nativeValue, currency)).balancedFont(size: LedgerType.body).monospacedDigit()
                Text(InvestmentFigure.percent(figures.nativeGainRatio, visible: visible))
                    .balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(InvestmentFigure.color(figures.nativeGain, visible: visible))
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { BalancedPalette.rule.frame(height: 0.5) }
        .accessibilityElement(children: .combine)
    }
}
