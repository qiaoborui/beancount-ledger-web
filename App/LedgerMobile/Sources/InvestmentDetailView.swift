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

    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.page
        style.top = 0
        style.foot = LedgerSpace.section
        return style
    }()

    var body: some View {
        LedgerUIFormPage(style: Self.style, identifier: "investment-detail",
                         sections: [LedgerUIFormSection(id: "holding", items: items)])
            .background(BalancedPalette.page)
            .terminalPageChrome(asset.title, isRoot: false, showsSync: false)
    }

    private func insets(top: CGFloat = 0) -> NSDirectionalEdgeInsets {
        let side: CGFloat = horizontalSizeClass == .regular ? 0 : LedgerSpace.page
        return NSDirectionalEdgeInsets(top: top, leading: side, bottom: 0, trailing: side)
    }

    private func money(_ amount: Int?, _ currency: String, signed: Bool = false) -> String {
        InvestmentFigure.money(amount, currency: currency, page: portfolio.currency, visible: visible, signed: signed)
    }

    private var items: [LedgerUIFormItem] {
        var items: [LedgerUIFormItem] = [.content(id: "prices", LedgerUIInvestmentPrices(
            asset: asset, page: portfolio.currency, currency: currency, span: span, visible: visible, insets: insets(),
            choose: LedgerUIFormAction { span = $0 }))]
        items += facts.enumerated().map { index, fact in
            LedgerUIFormItem.content(id: "fact-" + fact.title, LedgerUIInvestmentFact(
                title: fact.title, note: fact.note, value: fact.value, insets: insets(top: index == 0 ? LedgerSpace.card : 0)))
        }
        if currency != portfolio.currency, figures.gain != nil { items.append(.content(id: "conversion", conversion)) }
        if !asset.positions.isEmpty {
            items.append(heading(String(localized: "账户"), count: asset.positions.count))
            items += asset.positions.map { position in
                LedgerUIFormItem.content(id: "account-" + position.id, line(
                    position.title, caption: InvestmentFigure.quantity(position.figures.quantity, visible: visible), position.figures))
            }
        }
        if !asset.lots.isEmpty {
            items.append(heading(String(localized: "买入批次"), count: asset.lots.count))
            items += asset.lots.enumerated().map { index, lot in
                LedgerUIFormItem.content(id: "lot-\(index)", line(InvestmentFigure.day(lot.date), caption: caption(lot), lot.figures))
            }
        }
        return items
    }

    private var facts: [(title: String, note: String?, value: String)] {
        var facts: [(title: String, note: String?, value: String)] = []
        if let price = asset.price {
            facts.append((String(localized: "最新价格"), InvestmentFigure.day(price.date),
                          InvestmentFigure.price(price.amount, currency: price.currency)))
        }
        if let cost = asset.averageCost {
            facts.append((String(localized: "平均成本"), nil, InvestmentFigure.price(cost, currency: currency)))
        }
        facts.append((String(localized: "数量"), nil, InvestmentFigure.quantity(figures.quantity, visible: visible)))
        facts.append((String(localized: "投入成本"), nil, money(figures.nativeCost, currency)))
        if let realized = asset.realized {
            facts.append((String(localized: "已实现收益"), nil, money(realized, portfolio.currency, signed: true)))
        }
        return facts
    }

    private var conversion: LedgerUIInvestmentConversion {
        func line(_ title: String, _ amount: Int?) -> LedgerUIInvestmentConversion.Line {
            LedgerUIInvestmentConversion.Line(title: title, amount: money(amount, portfolio.currency, signed: true),
                                              token: InvestmentFigure.token(amount, visible: visible))
        }
        var lines = [line(String(localized: "折合 \(portfolio.currency) 的收益"), figures.gain)]
        var notes: [String] = []
        if figures.priceGain != nil {
            lines.append(line(String(localized: "价格涨跌"), figures.priceGain))
            lines.append(line(String(localized: "汇率影响"), figures.fxGain))
        } else {
            notes.append(String(localized: "缺少买入当天的汇率，无法拆分价格和汇率"))
        }
        if figures.fxGain != nil, let rates = asset.exchangeRates {
            notes.append(String(localized: "买入时平均 1 \(currency) = \(InvestmentFigure.rate(rates.bought)) \(portfolio.currency)，现在 \(InvestmentFigure.rate(rates.now))"))
        }
        return LedgerUIInvestmentConversion(lines: lines, notes: notes, insets: insets(top: LedgerSpace.section))
    }

    private func caption(_ lot: LedgerPortfolioLot) -> String {
        let quantity = InvestmentFigure.quantity(lot.figures.quantity, visible: visible)
        guard let cost = lot.unitCost, let costCurrency = lot.costCurrency else { return quantity }
        return quantity + " × " + InvestmentFigure.price(cost, currency: costCurrency)
    }

    private func heading(_ title: String, count: Int) -> LedgerUIFormItem {
        .content(id: "heading-" + title, LedgerUIInvestmentHeading(title: title, count: "\(count)", insets: insets(top: LedgerSpace.section)))
    }

    private func line(_ title: String, caption: String, _ figures: LedgerPortfolioFigures) -> LedgerUIInvestmentLine {
        LedgerUIInvestmentLine(title: title, caption: caption, amount: money(figures.nativeValue, currency),
                               note: InvestmentFigure.percent(figures.nativeGainRatio, visible: visible),
                               noteToken: InvestmentFigure.token(figures.nativeGain, visible: visible), look: .row, insets: insets())
    }
}
