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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.ledgerChartRevealMemory) private var reveals
    let data: LedgerPortfolio
    let showsNative: Bool
    let refresh: () async -> Void

    @AppStorage("ledger.investments.span") private var span = LedgerPortfolioSpan.year
    @AppStorage("ledger.investments.grouping") private var grouping = LedgerPortfolioGrouping.asset
    @State private var showsClosed = false
    @State private var opened: LedgerPortfolioAsset?
    @State private var showsPrices = false
    /// The holding whose price is being typed in.
    @State private var pricing: LedgerPortfolioAsset?

    private var visible: Bool { session.amountsVisible }
    /// An iPad or a Mac column wide enough for the holdings as a table. At
    /// accessibility text sizes the columns would truncate every figure.
    private var wide: Bool {
        LedgerWideLayout.usesColumns(contentWidth: contentWidth, isPhone: LedgerWideLayout.isPhone)
            && !dynamicTypeSize.isAccessibilitySize
    }
    private var side: CGFloat { horizontalSizeClass == .regular ? LedgerLayout.regularPagePadding : LedgerSpace.page }

    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.page
        style.top = 0
        return style
    }()

    var body: some View {
        LedgerUIFormPage(style: Self.style, identifier: "analysis-content-investments", refresh: refresh,
                         sections: [LedgerUIFormSection(id: "investments", items: items)])
        .modifier(LedgerDocumentPush(value: $opened) { asset in
            // As it is now, where the ledger was read again.
            InvestmentDetailView(asset: (data.holdings + data.closed).first { $0.id == asset.id } ?? asset, portfolio: data)
        })
        .navigationDestination(isPresented: $showsPrices) { LedgerPricesView().toolbar(.visible, for: .navigationBar) }
        .sheet(item: $pricing) { asset in
            LedgerPriceEntrySheet(commodity: asset.commodity, currency: asset.lots.first?.costCurrency ?? data.currency)
                .ledgerPrivacyProtectedSheet()
        }
    }

    private func insets(top: CGFloat = 0) -> NSDirectionalEdgeInsets {
        NSDirectionalEdgeInsets(top: top, leading: side, bottom: 0, trailing: side)
    }

    private func money(_ amount: Int?, _ currency: String, signed: Bool = false) -> String {
        InvestmentFigure.money(amount, currency: currency, page: data.currency, visible: visible, signed: signed)
    }

    private var items: [LedgerUIFormItem] {
        if data.isEmpty {
            return [.content(id: "empty", LedgerUIEmptyNote(
                symbol: "chart.line.uptrend.xyaxis", title: String(localized: "暂无投资持仓"),
                detail: String(localized: "账本里记了基金、股票这类持仓后，会显示在这里。"), side: side, gap: 14 - 10 / 3))]
        }
        var items: [LedgerUIFormItem] = [.content(id: "trend", LedgerUIInvestmentTrend(
            portfolio: data, span: span, visible: visible, wide: wide, large: dynamicTypeSize.isAccessibilitySize, insets: insets(),
            reveals: reveals, choose: LedgerUIFormAction { span = $0 }))]
        if !data.holdings.isEmpty { items += holdings }
        if data.totals.realized != nil || !data.closed.isEmpty { items += realized }
        let rates = data.rates.map { InvestmentFigure.rateLine($0, into: data.currency) }
        let priced = data.pricedAt.map { [String(localized: "行情截至 \(InvestmentFigure.day($0))")] } ?? []
        if !(priced + rates).isEmpty {
            items.append(.content(id: "footer", LedgerUIFormWords(text: (priced + rates).joined(separator: " · "),
                                                                  insets: insets(top: LedgerSpace.section), figures: true)))
        }
        return items
    }

    // MARK: Holdings

    private var holdings: [LedgerUIFormItem] {
        var items: [LedgerUIFormItem] = [
            .content(id: "holdings", LedgerUIInvestmentHeading(
                title: String(localized: "持仓"), count: String(localized: "\(data.holdings.count) 个品种"), major: true,
                insets: insets(top: LedgerSpace.section))),
            .content(id: "grouping", LedgerUIInvestmentGrouping(
                chosen: grouping, wide: wide, insets: insets(top: LedgerSpace.medium), choose: LedgerUIFormAction { grouping = $0 })),
        ]
        var first = true
        // The rows' own room begins under the choices.
        func gap() -> CGFloat {
            defer { first = false }
            return first ? LedgerSpace.medium : 0
        }
        if wide { items.append(.content(id: "columns", LedgerUIInvestmentColumns(insets: insets(top: gap())))) }
        for group in data.groups(by: grouping, native: showsNative) {
            if !group.title.isEmpty { items.append(.content(id: "group-" + group.id, heading(group, top: gap()))) }
            for row in group.rows { items.append(.content(id: "row-" + row.id, line(row, top: gap()))) }
        }
        let unvalued = data.unvalued
        if !unvalued.isEmpty {
            items.append(.content(id: "unvalued", LedgerUIInvestmentUnvalued(
                lines: unvalued.map(missing), rated: session.canEditPrices && unvalued.contains { $0.missing == .rate },
                insets: insets(top: first ? LedgerSpace.medium * 2 : LedgerSpace.medium),
                open: LedgerUIFormAction { opened = unvalued[$0] }, price: LedgerUIFormAction { pricing = unvalued[$0] },
                rate: LedgerUIFormAction { showsPrices = true })))
        }
        return items
    }

    private func heading(_ group: LedgerPortfolioGroup, top: CGFloat) -> LedgerUIInvestmentLine {
        let foreign = grouping == .currency && group.id != data.currency
        let share = InvestmentFigure.percent(data.share(of: group.value), visible: visible, signed: false)
        return LedgerUIInvestmentLine(
            title: group.title,
            caption: foreign ? data.rate(of: group.id).map { InvestmentFigure.rateLine($0, into: data.currency) } : nil,
            amount: foreign ? money(group.nativeValue, group.id) : money(group.value, data.currency),
            note: String(localized: "占 \(share)"), look: .heading, insets: insets(top: top))
    }

    private func line(_ row: LedgerPortfolioRow, top: CGFloat) -> LedgerUIInvestmentRow {
        let currency = row.currency(in: data), asset = row.asset
        let code = asset.title == asset.commodity ? [] : [asset.commodity]
        let detail = grouping == .account && !wide
            ? [InvestmentFigure.quantity(row.figures.quantity, visible: visible)]
            : asset.price.map { [InvestmentFigure.price($0.amount, currency: $0.currency)] } ?? []
        let caption = (code + detail).joined(separator: " · ")
        var line = LedgerUIInvestmentRow(
            id: row.id, title: asset.title, caption: caption, prices: asset.priceHistory, amount: money(row.currencyAmount, currency),
            percent: InvestmentFigure.percent(row.gainRatio, visible: visible), token: InvestmentFigure.token(row.gain, visible: visible),
            shape: wide ? .table : dynamicTypeSize.isAccessibilitySize ? .large : .plain,
            spoken: spoken(row, caption: caption, currency: currency), insets: insets(top: top), tap: LedgerUIFormAction { opened = asset })
        if wide {
            line.quantity = InvestmentFigure.quantity(row.figures.quantity, visible: visible)
            line.cost = money(row.cost, currency)
            line.gain = money(row.gain, currency, signed: true)
            line.share = InvestmentFigure.percent(data.share(of: row.figures.value), visible: visible, signed: false)
        }
        return line
    }

    private func spoken(_ row: LedgerPortfolioRow, caption: String, currency: String) -> String {
        guard visible else { return String(localized: "金额已隐藏") }
        func money(_ amount: Int) -> String { MoneyText.format(minorUnits: amount, currency: currency) }
        var parts = [caption]
        if let value = row.currencyAmount { parts.append(String(localized: "市值") + " " + money(value)) }
        if let gain = row.gain {
            parts.append(String(localized: "浮动收益") + " " + money(gain) + " " + InvestmentFigure.percent(row.gainRatio, visible: true))
        }
        return parts.joined(separator: "，")
    }

    private func missing(_ asset: LedgerPortfolioAsset) -> LedgerUIInvestmentUnvalued.Line {
        let words = if asset.missing == .rate, let price = asset.price {
            String(localized: "账本里没有 \(price.currency) 兑 \(data.currency) 的汇率")
        } else {
            String(localized: "账本里没有 \(asset.commodity) 的价格")
        }
        return LedgerUIInvestmentUnvalued.Line(
            commodity: asset.commodity, title: asset.title, missing: words,
            amount: asset.price.map { money(asset.figures.nativeValue, $0.currency) },
            priced: asset.missing == .price && session.canEditPrices)
    }

    // MARK: Realized

    private var realized: [LedgerUIFormItem] {
        let open = showsClosed && !data.closed.isEmpty
        let head = LedgerUIFormItem.content(id: "realized", LedgerUIInvestmentRealized(
            closed: data.closed.count, amount: money(data.totals.realized, data.currency, signed: true),
            token: InvestmentFigure.token(data.totals.realized, visible: visible), open: open,
            insets: insets(top: LedgerSpace.section), tap: LedgerUIFormAction { showsClosed.toggle() }))
        guard open else { return [head] }
        return [head] + data.closed.map { asset in
            LedgerUIFormItem.content(id: "closed-" + asset.id, LedgerUIInvestmentLine(
                title: asset.title, caption: asset.closedAt.map { String(localized: "\(InvestmentFigure.day($0)) 清仓") },
                amount: money(asset.realized, data.currency, signed: true),
                amountToken: InvestmentFigure.token(asset.realized, visible: visible),
                look: .closed(last: asset.id == data.closed.last?.id), insets: insets()))
        }
    }
}
