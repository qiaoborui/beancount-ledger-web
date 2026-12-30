#if os(iOS)
import SwiftUI
import UIKit

// What 投资 and a holding's page are made of, in UIKit: the figure and its
// chart, the holdings as rows or as a table, the facts and the purchases. The
// charts themselves are Swift Charts, hosted.

// MARK: - Parts

/// A large figure under what it is, over a line of quieter ones.
@MainActor
private final class InvestmentHeadView: UIView {
    struct Piece: Equatable {
        var text: String
        var token: LedgerThemeToken
    }

    private let caption = UILabel()
    private let figure = UILabel()
    private let line = UILabel()
    private var font = UIFont.systemFont(ofSize: 0)
    private var pieces: [Piece] = []
    private var gap: CGFloat = 0

    init() {
        super.init(frame: .zero)
        LedgerUIPins(LedgerUI.stack([caption, figure, line], spacing: LedgerSpace.tight), in: self).set(.zero)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    required init?(coder: NSCoder) { nil }

    /// UI tests find the texts by themselves.
    override var automationElements: [Any]? {
        get { [caption, figure, line].filter { !$0.isHidden } }
        set { super.automationElements = newValue }
    }

    /// `gap` lies between two pieces of the line.
    func show(_ title: String, _ amount: String, _ pieces: [Piece], gap: CGFloat) {
        font = LedgerAgentRowType.font(LedgerType.hero, .semibold, relativeTo: .title1).ledgerMonospacedDigits
        self.pieces = pieces
        self.gap = gap
        LedgerUI.set(caption, title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        LedgerUI.set(figure, amount, font: font, color: .ledgerThemed(.ink))
        line.isHidden = pieces.isEmpty
        accessibilityLabel = LedgerUI.spoken([title, amount] + pieces.map(\.text))
        fit()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        fit()
        super.layoutSubviews()
    }

    /// By hand: a label that shrinks itself keeps the height of the large one.
    private func fit() {
        let small = LedgerUI.fitted(figure.text ?? "", font, width: bounds.width, least: 0.6)
        if figure.font != small { figure.font = small }
        let full = LedgerUI.font(LedgerType.body).ledgerMonospacedDigits
        var text = words(full)
        var size = full.pointSize
        while bounds.width > 0, size > full.pointSize * 0.7, ceil(text.size().width) > bounds.width {
            size = max(full.pointSize * 0.7, size - 0.5)
            text = words(full.withSize(size))
        }
        if line.attributedText != text { line.attributedText = text }
    }

    private func words(_ font: UIFont) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for (index, piece) in pieces.enumerated() {
            if index > 0 {
                // In the digits' font, not the one of the words before it.
                let space = (" " as NSString).size(withAttributes: [.font: font]).width
                text.append(NSAttributedString(string: "\u{200B}", attributes: [.font: font, .kern: max(0, gap - space / 2)]))
            }
            text.append(NSAttributedString(string: piece.text, attributes: [.font: font, .foregroundColor: UIColor.ledgerThemed(piece.token)]))
        }
        return text
    }
}

/// One entry of a chart's key: a stroke or a dot, and what it stands for.
@MainActor
private final class InvestmentKeyView: UIView {
    enum Mark { case line, dashed, dot }

    private let dash = CAShapeLayer()

    init(_ mark: Mark, _ title: String) {
        super.init(frame: .zero)
        let sign: UIView
        switch mark {
        case .line: sign = LedgerUIWell(color: .ledgerThemed(.chartAccent), radius: nil)
        case .dot: sign = LedgerUIWell(color: .ledgerThemed(.chartIncome), radius: nil)
        case .dashed:
            sign = UIView()
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 0, y: 1))
            path.addLine(to: CGPoint(x: 14, y: 1))
            dash.path = path.cgPath
            dash.lineWidth = 1.5
            dash.lineDashPattern = [4, 3]
            sign.layer.addSublayer(dash)
        }
        let size = mark == .dot ? CGSize(width: 7, height: 7) : CGSize(width: 14, height: 2)
        sign.widthAnchor.constraint(equalToConstant: size.width).isActive = true
        sign.heightAnchor.constraint(equalToConstant: size.height).isActive = true
        let label = LedgerUI.label(title, font: LedgerUI.font(LedgerType.tiny), color: .ledgerThemed(.meta))
        let row = LedgerUI.stack([sign, label], axis: .horizontal, spacing: LedgerSpace.tight, alignment: .center)
        LedgerUIPins(row, in: self).set(.zero)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = title
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: InvestmentKeyView, _) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    private func paint() { dash.strokeColor = UIColor.ledgerThemed(.chartMuted).resolvedColor(with: traitCollection).cgColor }
}

/// A chart between its key and its first, middle and last day.
@MainActor
private final class InvestmentChartPane: UIView {
    struct Key: Equatable {
        var mark: InvestmentKeyView.Mark
        var title: String
    }

    private let keys = UIStackView()
    private let days = UIStackView()
    private let plot: any UIView & UIContentView
    private var shownKeys: [Key] = []

    init(_ chart: AnyView) {
        plot = UIHostingConfiguration { chart }.margins(.all, 0).makeContentView()
        super.init(frame: .zero)
        plot.backgroundColor = .clear
        keys.spacing = LedgerSpace.medium
        days.distribution = .equalSpacing
        days.spacing = 8
        days.accessibilityElementsHidden = true
        let line = LedgerUI.stack([keys, LedgerUI.spacer()], axis: .horizontal)
        LedgerUIPins(LedgerUI.stack([line, plot, days], spacing: 6), in: self).set(.zero)
    }

    required init?(coder: NSCoder) { nil }

    /// The same chart with other values keeps its place and what is chosen on it.
    func show(_ chart: AnyView, keys next: [Key], dates: [String]) {
        plot.configuration = UIHostingConfiguration { chart }.margins(.all, 0)
        if next != shownKeys {
            shownKeys = next
            for view in keys.arrangedSubviews { view.removeFromSuperview() }
            for key in next { keys.addArrangedSubview(InvestmentKeyView(key.mark, key.title)) }
        }
        let labels = InvestmentChartDays.labels(dates)
        while days.arrangedSubviews.count > labels.count { days.arrangedSubviews.last?.removeFromSuperview() }
        while days.arrangedSubviews.count < labels.count { days.addArrangedSubview(UILabel()) }
        for (view, text) in zip(days.arrangedSubviews, labels) {
            guard let label = view as? UILabel else { continue }
            LedgerUI.set(label, text, font: LedgerUI.font(LedgerType.tiny).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
        }
    }
}

/// A full-width choice that stops growing at `most`.
@MainActor
private final class InvestmentSegmentsBox: UIView {
    init(_ segments: UIView, most: CGFloat?) {
        super.init(frame: .zero)
        segments.translatesAutoresizingMaskIntoConstraints = false
        addSubview(segments)
        let whole = segments.trailingAnchor.constraint(equalTo: trailingAnchor)
        whole.priority = .defaultHigh
        NSLayoutConstraint.activate([
            segments.leadingAnchor.constraint(equalTo: leadingAnchor),
            segments.topAnchor.constraint(equalTo: topAnchor),
            segments.bottomAnchor.constraint(equalTo: bottomAnchor),
            segments.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            whole,
        ])
        if let most { segments.widthAnchor.constraint(lessThanOrEqualToConstant: most).isActive = true }
    }

    required init?(coder: NSCoder) { nil }

    static func spans() -> LedgerUISegments<LedgerPortfolioSpan> {
        LedgerUISegments(marked: true, title: { span in
            switch span {
            case .threeMonths: String(localized: "3个月")
            case .sixMonths: String(localized: "6个月")
            case .year: String(localized: "1年")
            case .all: String(localized: "全部")
            }
        }, identifier: { "investments-span-\($0.rawValue)" })
    }
}

/// A holding's last year of prices, small enough for its row.
@MainActor
private final class InvestmentSparkView: UIView {
    private var points: [(x: Double, y: Double)] = []
    private var prices: [LedgerPortfolioPrice] = []

    override class var layerClass: AnyClass { CAShapeLayer.self }

    init(width: CGFloat) {
        super.init(frame: .zero)
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        guard let line = layer as? CAShapeLayer else { return }
        line.fillColor = nil
        line.lineWidth = 1.5
        line.lineCap = .round
        line.lineJoin = .round
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: InvestmentSparkView, _) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ next: [LedgerPortfolioPrice]) {
        guard next != prices else { return }
        prices = next
        points = LedgerPortfolioChart.sparkline(next)
        setNeedsLayout()
    }

    private func paint() {
        (layer as? CAShapeLayer)?.strokeColor = UIColor.ledgerThemed(.secondary).resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let box = bounds.insetBy(dx: 1, dy: 2)
        let path = UIBezierPath()
        for (index, point) in points.enumerated() {
            let place = CGPoint(x: box.minX + box.width * point.x, y: box.maxY - box.height * point.y)
            if index == 0 { path.move(to: place) } else { path.addLine(to: place) }
        }
        (layer as? CAShapeLayer)?.path = path.cgPath
    }
}

/// One line that shrinks to its width.
@MainActor
private func investmentFigureLabel(_ least: CGFloat, width: CGFloat? = nil) -> UILabel {
    let label = UILabel()
    label.adjustsFontSizeToFitWidth = true
    label.minimumScaleFactor = least
    if let width { label.widthAnchor.constraint(equalToConstant: width).isActive = true }
    return label
}

// MARK: - 市值

/// What the holdings are worth, over the way it went, and where the gain came
/// from. The day under the finger changes only the figure.
struct LedgerUIInvestmentTrend: LedgerUIFormContent, LedgerUIInsetContent {
    var portfolio: LedgerPortfolio
    var span: LedgerPortfolioSpan
    var visible: Bool
    var wide: Bool
    var large: Bool
    var insets: NSDirectionalEdgeInsets
    var reveals: LedgerChartRevealMemory?
    var choose: LedgerUIFormAction<LedgerPortfolioSpan>

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.portfolio == rhs.portfolio && lhs.span == rhs.span && lhs.visible == rhs.visible && lhs.wide == rhs.wide
            && lhs.large == rhs.large && lhs.insets == rhs.insets && lhs.reveals === rhs.reveals
    }

    func makeContentView() -> any UIView & UIContentView { TrendView(self) }

    private final class TrendView: LedgerUIInsetContentView<LedgerUIInvestmentTrend> {
        private let head = InvestmentHeadView()
        private var pane: InvestmentChartPane!
        private let spans = InvestmentSegmentsBox.spans()
        private let metrics = UIStackView()
        private let notes = UIStackView()
        private var shown: [LedgerPortfolioPoint] = []
        private var points: [LedgerPortfolioChartPoint] = []
        private var shownSpan: LedgerPortfolioSpan?
        private var picked: Int?

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard super.supports(configuration), let next = configuration as? LedgerUIInvestmentTrend else { return false }
            return next.wide == content.wide && next.large == content.large
        }

        override func build() {
            head.accessibilityIdentifier = "investments-total"
            pane = InvestmentChartPane(chart)
            spans.onSelect = { [weak self] in self?.content.choose.run($0) }
            metrics.axis = content.large ? .vertical : .horizontal
            metrics.alignment = content.large ? .fill : .top
            metrics.distribution = content.large ? .fill : .fillEqually
            metrics.spacing = LedgerSpace.medium
            notes.axis = .vertical
            notes.spacing = LedgerSpace.small
            pin(LedgerUI.stack([head, pane, InvestmentSegmentsBox(spans, most: content.wide ? 420 : nil),
                                LedgerUI.stack([metrics, notes], spacing: LedgerSpace.small)], spacing: LedgerSpace.card), content.insets)
        }

        private var chart: AnyView {
            AnyView(InvestmentTrendPlot(points: points, span: content.span, spoken: spoken) { [weak self] in self?.pick($0) }
                .frame(height: content.wide ? 240 : 168)
                .environment(\.ledgerChartRevealMemory, content.reveals))
        }

        private var spoken: String {
            guard content.visible, let first = shown.first, let last = shown.last else { return String(localized: "金额已隐藏") }
            let currency = content.portfolio.currency
            return [first, last].map {
                InvestmentFigure.day($0.date) + " " + MoneyText.format(minorUnits: $0.value, currency: currency)
            }.joined(separator: "，")
        }

        override func fill() {
            if content.span != shownSpan {
                shownSpan = content.span
                picked = nil
            }
            let history = content.portfolio.history
            shown = content.span.slice(history, end: history.last?.date ?? "", date: \.date)
            points = LedgerPortfolioChart.points(shown)
            if let now = picked, !shown.indices.contains(now) { picked = nil }
            pane.isHidden = points.count < 2
            spans.superview?.isHidden = points.count < 2
            spans.set(options: LedgerPortfolioSpan.allCases, selection: content.span)
            pane.show(chart, keys: [.init(mark: .line, title: String(localized: "市值")), .init(mark: .dashed, title: String(localized: "投入"))],
                      dates: shown.map(\.date))
            fillHead()
            fillMetrics()
        }

        // The span may be the one that was refused.
        override func rebind() { spans.set(options: LedgerPortfolioSpan.allCases, selection: content.span) }

        private func pick(_ day: Double?) {
            let next = day.flatMap { LedgerPortfolioChart.nearest($0, in: points) }.flatMap { shown.indices.contains($0) ? $0 : nil }
            guard next != picked else { return }
            picked = next
            if next != nil { LedgerFeedback.selection() }
            fillHead()
        }

        private func fillHead() {
            let data = content.portfolio, currency = data.currency, visible = content.visible
            let point = picked.map { shown[$0] }
            let gain = point.map(\.gain) ?? data.totals.gain
            let ratio = point.map { LedgerPortfolio.ratio($0.gain, of: $0.cost) } ?? data.totals.gainRatio
            let result = gain == nil
                ? InvestmentHeadView.Piece(text: String(localized: "缺少成本"), token: .secondary)
                : InvestmentHeadView.Piece(text: InvestmentFigure.money(gain, currency: currency, page: currency, visible: visible, signed: true)
                                            + "  " + InvestmentFigure.percent(ratio, visible: visible),
                                           token: InvestmentFigure.token(gain, visible: visible))
            head.show(point.map { InvestmentFigure.day($0.date) } ?? String(localized: "持仓市值"),
                      visible ? MoneyText.format(minorUnits: point?.value ?? data.totals.value, currency: currency) : InvestmentFigure.hidden,
                      [.init(text: String(localized: "浮动收益"), token: .meta), result], gap: 6)
        }

        /// 投入成本, and where the gain came from: the prices or, with holdings
        /// in another currency, the exchange rates.
        private func fillMetrics() {
            let data = content.portfolio, totals = data.totals
            for view in metrics.arrangedSubviews + notes.arrangedSubviews { view.removeFromSuperview() }
            add(String(localized: "投入成本"), totals.gain == nil ? nil : totals.cost, gain: false)
            if data.hasForeignHoldings {
                add(String(localized: "价格涨跌"), totals.priceGain, gain: true)
                add(String(localized: "汇率影响"), totals.fxGain, gain: true)
            } else {
                add(String(localized: "浮动收益"), totals.gain, gain: true)
            }
            if totals.costMissing > 0 {
                notes.addArrangedSubview(LedgerUI.note(String(localized: "\(totals.costMissing) 个品种没有记成本，未计入收益")))
            }
            if data.hasForeignHoldings, totals.gain != nil, totals.priceGain == nil {
                notes.addArrangedSubview(LedgerUI.note(String(localized: "缺少买入当天的汇率，无法拆分价格和汇率")))
            }
            notes.isHidden = notes.arrangedSubviews.isEmpty
        }

        private func add(_ title: String, _ amount: Int?, gain: Bool) {
            let currency = content.portfolio.currency
            let text = InvestmentFigure.money(amount, currency: currency, page: currency, visible: content.visible, signed: gain)
            let words = LedgerUI.label(title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            let figure = investmentFigureLabel(0.6)
            LedgerUI.set(figure, text, font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits,
                         color: .ledgerThemed(gain ? InvestmentFigure.token(amount, visible: content.visible) : .ink))
            let column = LedgerUI.stack([words, figure], spacing: 3)
            column.isAccessibilityElement = true
            column.accessibilityTraits = .staticText
            column.accessibilityLabel = LedgerUI.spoken([title, text])
            metrics.addArrangedSubview(column)
        }
    }
}

// MARK: - 一个品种的价格

/// What one holding is worth, over its price against what was paid.
struct LedgerUIInvestmentPrices: LedgerUIFormContent, LedgerUIInsetContent {
    var asset: LedgerPortfolioAsset
    /// The page's currency, and the one the holding is priced in.
    var page: String
    var currency: String
    var span: LedgerPortfolioSpan
    var visible: Bool
    var insets: NSDirectionalEdgeInsets
    var choose: LedgerUIFormAction<LedgerPortfolioSpan>

    func makeContentView() -> any UIView & UIContentView { PricesView(self) }

    private final class PricesView: LedgerUIInsetContentView<LedgerUIInvestmentPrices> {
        private let head = InvestmentHeadView()
        private var pane: InvestmentChartPane!
        private let spans = InvestmentSegmentsBox.spans()
        private let reveals = LedgerChartRevealMemory()

        override func build() {
            pane = InvestmentChartPane(AnyView(EmptyView()))
            spans.onSelect = { [weak self] in self?.content.choose.run($0) }
            pin(LedgerUI.stack([head, LedgerUI.stack([pane, spans], spacing: LedgerSpace.medium)], spacing: LedgerSpace.card), content.insets)
        }

        override func fill() {
            fillHead()
            let asset = content.asset, currency = content.currency, history = asset.priceHistory
            pane.superview?.isHidden = history.count < 2
            guard history.count > 1 else { return }
            let shown = content.span.slice(history, end: history.last?.date ?? "", date: \.date)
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
            var keys = [InvestmentChartPane.Key(mark: .line, title: String(localized: "价格"))]
            if asset.averageCost != nil { keys.append(.init(mark: .dashed, title: String(localized: "平均成本"))) }
            if !purchases.isEmpty { keys.append(.init(mark: .dot, title: String(localized: "买入"))) }
            pane.show(AnyView(InvestmentPriceChart(prices: prices, purchases: purchases, averageCost: asset.averageCost)
                .frame(height: 168)
                .accessibilityLabel("价格走势")
                .environment(\.ledgerChartRevealMemory, reveals)), keys: keys, dates: shown.map(\.date))
            spans.set(options: LedgerPortfolioSpan.allCases, selection: content.span)
        }

        override func rebind() { spans.set(options: LedgerPortfolioSpan.allCases, selection: content.span) }

        private func fillHead() {
            let figures = content.asset.figures, visible = content.visible, currency = content.currency
            var pieces: [InvestmentHeadView.Piece] = []
            if let gain = figures.nativeGain {
                pieces.append(.init(text: InvestmentFigure.money(gain, currency: currency, page: content.page, visible: visible, signed: true)
                                        + "  " + InvestmentFigure.percent(figures.nativeGainRatio, visible: visible),
                                    token: InvestmentFigure.token(gain, visible: visible)))
            }
            if currency != content.page, let value = figures.value {
                pieces.append(.init(text: "≈ " + (visible ? MoneyText.format(minorUnits: value, currency: content.page) : InvestmentFigure.hidden),
                                    token: .meta))
            }
            let amount = figures.nativeValue.map { visible ? MoneyText.format(minorUnits: $0, currency: currency) : InvestmentFigure.hidden }
            head.show(String(localized: "市值"), amount ?? String(localized: "没有价格"), pieces, gap: LedgerSpace.small)
        }
    }
}

// MARK: - Headings and choices

/// A heading and how many there are, with a strong line under it where the
/// rows follow at once.
struct LedgerUIInvestmentHeading: LedgerUIFormContent, LedgerUIInsetContent {
    var title: String
    var count: String
    var major = false
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { HeadingView(self) }

    private final class HeadingView: LedgerUIInsetContentView<LedgerUIInvestmentHeading> {
        private let title = UILabel()
        private let count = UILabel()

        override var automationElements: [Any]? {
            get { [title, count] }
            set { super.automationElements = newValue }
        }

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            super.supports(configuration) && (configuration as? LedgerUIInvestmentHeading)?.major == content.major
        }

        override func build() {
            title.numberOfLines = 0
            count.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = LedgerUI.stack([title, LedgerUI.spacer(), count], axis: .horizontal, spacing: LedgerSpace.tight, alignment: .firstBaseline)
            if content.major {
                pin(row, content.insets)
            } else {
                let box = LedgerUI.padded(row, UIEdgeInsets(top: 0, left: 0, bottom: LedgerSpace.small, right: 0))
                pin(box, content.insets)
                InvestmentRule.draw(.strongFoot, on: box, in: self)
            }
            isAccessibilityElement = true
            accessibilityTraits = .header
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: content.major
                ? LedgerAgentRowType.font(LedgerType.title, .semibold, relativeTo: .title2) : LedgerUI.font(LedgerType.body, .semibold),
                         color: .ledgerThemed(.ink))
            LedgerUI.set(count, content.count, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            accessibilityLabel = LedgerUI.spoken([content.title, content.count])
        }
    }
}

/// How the holdings are grouped.
struct LedgerUIInvestmentGrouping: LedgerUIFormContent, LedgerUIInsetContent {
    var chosen: LedgerPortfolioGrouping
    var wide: Bool
    var insets: NSDirectionalEdgeInsets
    var choose: LedgerUIFormAction<LedgerPortfolioGrouping>

    func makeContentView() -> any UIView & UIContentView { GroupingView(self) }

    private final class GroupingView: LedgerUIInsetContentView<LedgerUIInvestmentGrouping> {
        private let choices = LedgerUISegments<LedgerPortfolioGrouping>(marked: true, title: { grouping in
            switch grouping {
            case .asset: String(localized: "品种")
            case .currency: String(localized: "币种")
            case .account: String(localized: "账户")
            }
        }, identifier: { "investments-group-\($0.rawValue)" })

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            super.supports(configuration) && (configuration as? LedgerUIInvestmentGrouping)?.wide == content.wide
        }

        override func build() {
            choices.onSelect = { [weak self] in self?.content.choose.run($0) }
            pin(InvestmentSegmentsBox(choices, most: content.wide ? 420 : nil), content.insets)
        }

        override func fill() { choices.set(options: LedgerPortfolioGrouping.allCases, selection: content.chosen) }
        override func rebind() { fill() }
    }
}

// MARK: - Holdings

/// The figure columns of the wide 持仓 table; the name takes what is left.
/// Sized for a 720pt column, the narrowest the table shows at.
private enum InvestmentColumns {
    static let spacing: CGFloat = 12
    static let sparkline: CGFloat = 64
    static let quantity: CGFloat = 76
    static let money: CGFloat = 104
    static let share: CGFloat = 52
}

@MainActor
private enum InvestmentRule {
    enum Place { case head, foot, strongFoot }

    static func draw(_ place: Place, on view: UIView, in box: UIView) {
        let line = LedgerUIRule()
        if place == .strongFoot { line.backgroundColor = .ledgerThemed(.ruleStrong) }
        line.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            place == .head ? line.topAnchor.constraint(equalTo: view.topAnchor) : line.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}

/// The names of the table's columns.
struct LedgerUIInvestmentColumns: LedgerUIFormContent, LedgerUIInsetContent {
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { ColumnsView(self) }

    private final class ColumnsView: LedgerUIInsetContentView<LedgerUIInvestmentColumns> {
        private var titles: [(label: UILabel, text: String)] = []

        override func build() {
            let columns: [(String, CGFloat?)] = [
                (String(localized: "品种"), nil), (String(localized: "近一年"), InvestmentColumns.sparkline),
                (String(localized: "数量"), InvestmentColumns.quantity), (String(localized: "成本"), InvestmentColumns.money),
                (String(localized: "市值"), InvestmentColumns.money), (String(localized: "浮动收益"), InvestmentColumns.money),
                (String(localized: "占比"), InvestmentColumns.share),
            ]
            titles = columns.map { text, width in
                let label = UILabel()
                if let width { label.widthAnchor.constraint(equalToConstant: width).isActive = true }
                return (label, text)
            }
            let row = LedgerUI.stack(titles.map(\.label), axis: .horizontal, spacing: InvestmentColumns.spacing)
            let box = LedgerUI.padded(row, UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0))
            pin(box, content.insets)
            InvestmentRule.draw(.foot, on: box, in: self)
            accessibilityElementsHidden = true
        }

        override func fill() {
            for (index, title) in titles.enumerated() {
                LedgerUI.set(title.label, title.text, font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.meta))
                title.label.textAlignment = index < 2 ? .natural : .right
            }
        }
    }
}

/// A line of 持仓: name over code and price (or quantity, under an account),
/// the last year of prices, then the value over its gain; or the same as a
/// line of the table.
struct LedgerUIInvestmentRow: LedgerUIFormContent, LedgerUIInsetContent {
    enum Shape: Equatable { case plain, large, table }

    var id: String
    var title: String
    var caption: String
    var prices: [LedgerPortfolioPrice]
    var amount: String
    var percent: String
    var token: LedgerThemeToken
    /// The table's own columns.
    var quantity = ""
    var cost = ""
    var gain = ""
    var share = ""
    var shape: Shape
    var spoken: String
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { RowView(self) }

    private final class RowView: LedgerUIInsetContentView<LedgerUIInvestmentRow> {
        private let press = RowControl()
        private let name = UILabel()
        private let caption = investmentFigureLabel(0.8)
        private var spark: InvestmentSparkView?
        private var amount = UILabel()
        private var percent = UILabel()
        private var quantity = UILabel()
        private var cost = UILabel()
        private var gain = UILabel()
        private var share = UILabel()

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            super.supports(configuration) && (configuration as? LedgerUIInvestmentRow)?.shape == content.shape
        }

        override func build() {
            let words = LedgerUI.stack([name, caption], spacing: 3)
            for label in [name, caption] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let line: UIStackView
            switch content.shape {
            case .plain:
                amount = investmentFigureLabel(0.7, width: 112)
                percent = investmentFigureLabel(0.7)
                let spark = InvestmentSparkView(width: 56)
                self.spark = spark
                line = LedgerUI.stack([words, spark, LedgerUI.stack([amount, percent], spacing: 3)], axis: .horizontal,
                                      spacing: LedgerSpace.medium, alignment: .center)
            case .large:
                amount = investmentFigureLabel(0.7)
                percent = investmentFigureLabel(0.7)
                line = LedgerUI.stack([words, LedgerUI.stack([amount, percent], spacing: 3)], spacing: LedgerSpace.small)
            case .table:
                let spark = InvestmentSparkView(width: InvestmentColumns.sparkline)
                self.spark = spark
                quantity = investmentFigureLabel(0.7, width: InvestmentColumns.quantity)
                cost = investmentFigureLabel(0.7, width: InvestmentColumns.money)
                amount = investmentFigureLabel(0.7, width: InvestmentColumns.money)
                gain = investmentFigureLabel(0.7, width: InvestmentColumns.money)
                percent = investmentFigureLabel(0.7)
                share = investmentFigureLabel(0.7, width: InvestmentColumns.share)
                line = LedgerUI.stack([words, spark, quantity, cost, amount, LedgerUI.stack([gain, percent], spacing: 3), share],
                                      axis: .horizontal, spacing: InvestmentColumns.spacing, alignment: .center)
            }
            press.words = [name, caption, amount, percent]
            press.hold(line, NSDirectionalEdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0), centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, content.insets)
            InvestmentRule.draw(.foot, on: press, in: self)
        }

        override func fill() {
            let body = LedgerUI.font(LedgerType.body, .medium), note = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
            LedgerUI.set(name, content.title, font: body, color: .ledgerThemed(.ink))
            LedgerUI.set(caption, content.caption, font: note, color: .ledgerThemed(.meta))
            spark?.show(content.prices)
            let table = content.shape == .table
            LedgerUI.set(amount, content.amount, font: (table ? LedgerUI.font(LedgerType.note, .medium) : body).ledgerMonospacedDigits,
                         color: .ledgerThemed(.ink))
            LedgerUI.set(percent, content.percent, font: note, color: .ledgerThemed(table ? .meta : content.token))
            if table {
                LedgerUI.set(quantity, content.quantity, font: note, color: .ledgerThemed(.secondary))
                LedgerUI.set(cost, content.cost, font: note, color: .ledgerThemed(.secondary))
                LedgerUI.set(gain, content.gain, font: note, color: .ledgerThemed(content.token))
                LedgerUI.set(share, content.share, font: note, color: .ledgerThemed(.meta))
            }
            for label in [amount, percent, quantity, cost, gain, share] { label.textAlignment = content.shape == .large ? .natural : .right }
            press.accessibilityIdentifier = "investment-row-\(content.id)"
            press.accessibilityLabel = content.title
            press.accessibilityValue = content.spoken
        }
    }

    /// UI tests find the row's words by themselves.
    private final class RowControl: LedgerUIEntryControl {
        var words: [UILabel] = []

        override var automationElements: [Any]? {
            get { words }
            set { super.automationElements = newValue }
        }
    }
}

/// Two pairs of words on one line: what it is over a quieter word, and its
/// amount over another. An account, a purchase, a group's heading.
struct LedgerUIInvestmentLine: LedgerUIFormContent, LedgerUIInsetContent {
    enum Look: Equatable {
        /// A group over its rows, with a strong line.
        case heading
        /// A row with a line under it.
        case row
        /// A row with a line over it, and one under the last.
        case closed(last: Bool)
    }

    var title: String
    var caption: String?
    var amount: String
    var amountToken = LedgerThemeToken.ink
    var note: String?
    var noteToken = LedgerThemeToken.meta
    var look: Look
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { LineView(self) }

    private final class LineView: LedgerUIInsetContentView<LedgerUIInvestmentLine> {
        private let title = UILabel()
        private let caption = UILabel()
        private let amount = UILabel()
        private let note = UILabel()

        override var automationElements: [Any]? {
            get { [title, caption, amount, note].filter { !$0.isHidden } }
            set { super.automationElements = newValue }
        }

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            super.supports(configuration) && (configuration as? LedgerUIInvestmentLine)?.look == content.look
        }

        override func build() {
            let heading = content.look == .heading
            let spacing: CGFloat = content.look == .row ? 3 : 2
            if heading { caption.numberOfLines = 0 }
            for label in [amount, note] {
                label.textAlignment = .right
                label.setContentCompressionResistancePriority(.required, for: .horizontal)
                label.setContentHuggingPriority(.required, for: .horizontal)
            }
            let row = LedgerUI.stack([LedgerUI.stack([title, caption], spacing: spacing), LedgerUI.spacer(),
                                      LedgerUI.stack([amount, note], spacing: spacing, alignment: .trailing)],
                                     axis: .horizontal, spacing: LedgerSpace.medium, alignment: .firstBaseline)
            let box = LedgerUI.padded(row, UIEdgeInsets(top: heading ? 20 : 10, left: 0, bottom: heading ? LedgerSpace.small : 10, right: 0))
            pin(box, content.insets)
            switch content.look {
            case .heading: InvestmentRule.draw(.strongFoot, on: box, in: self)
            case .row: InvestmentRule.draw(.foot, on: box, in: self)
            case let .closed(last):
                InvestmentRule.draw(.head, on: box, in: self)
                if last { InvestmentRule.draw(.foot, on: box, in: self) }
            }
            isAccessibilityElement = true
            accessibilityTraits = heading ? .header : .staticText
        }

        override func fill() {
            let weight: UIFont.Weight = content.look == .heading ? .semibold : .regular
            let small = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, weight), color: .ledgerThemed(.ink))
            LedgerUI.set(caption, content.caption ?? "", font: small, color: .ledgerThemed(.meta))
            LedgerUI.set(amount, content.amount, font: LedgerUI.font(LedgerType.body, weight).ledgerMonospacedDigits,
                         color: .ledgerThemed(content.amountToken))
            LedgerUI.set(note, content.note ?? "", font: small, color: .ledgerThemed(content.noteToken))
            caption.isHidden = content.caption == nil
            note.isHidden = content.note == nil
            accessibilityLabel = LedgerUI.spoken([content.title, content.caption ?? "", content.amount, content.note ?? ""])
        }
    }
}

// MARK: - 未计入合计

/// Holdings the total leaves out, what the ledger is missing for them and
/// where to add it.
struct LedgerUIInvestmentUnvalued: LedgerUIFormContent, LedgerUIInsetContent {
    struct Line: Equatable {
        var commodity: String
        var title: String
        var missing: String
        var amount: String?
        /// Its price can be typed in.
        var priced: Bool
    }

    var lines: [Line]
    /// A rate is missing, and can be added.
    var rated: Bool
    var insets: NSDirectionalEdgeInsets
    var open: LedgerUIFormAction<Int>
    var price: LedgerUIFormAction<Int>
    var rate: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { UnvaluedView(self) }

    private final class UnvaluedView: LedgerUIInsetContentView<LedgerUIInvestmentUnvalued> {
        private let column = UIStackView()

        override func build() {
            let well = LedgerUIWell(radius: LedgerRound.card)
            well.accessibilityIdentifier = "investments-unvalued"
            column.axis = .vertical
            let edge = LedgerSpace.card
            LedgerUIPins(column, in: well).set(NSDirectionalEdgeInsets(top: 0, leading: edge, bottom: 0, trailing: edge), top: edge, bottom: edge)
            pin(well, content.insets)
        }

        override func fill() {
            for view in column.arrangedSubviews { view.removeFromSuperview() }
            let heading = LedgerUI.label(String(localized: "未计入合计"), font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.secondary))
            heading.accessibilityTraits = .header
            column.addArrangedSubview(heading)
            column.setCustomSpacing(LedgerSpace.tight, after: heading)
            for (index, line) in content.lines.enumerated() {
                let row = LedgerUI.stack([label(line, index)], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
                if line.priced {
                    row.addArrangedSubview(action(String(localized: "录入价格"), id: "investments-add-price-\(line.commodity)") { [weak self] in
                        self?.content.price.run(index)
                    })
                }
                column.addArrangedSubview(row)
            }
            if content.rated {
                let button = action(String(localized: "补汇率"), id: "investments-add-rate") { [weak self] in self?.content.rate.run(()) }
                column.addArrangedSubview(LedgerUI.stack([button, LedgerUI.spacer()], axis: .horizontal))
            }
        }

        private func label(_ line: Line, _ index: Int) -> UIView {
            let title = LedgerUI.label(line.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink), lines: 1)
            let missing = LedgerUI.label(line.missing, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            var views: [UIView] = [LedgerUI.stack([title, missing], spacing: 2), LedgerUI.spacer()]
            if let amount = line.amount {
                let figure = LedgerUI.label(amount, font: LedgerUI.font(LedgerType.body).ledgerMonospacedDigits, color: .ledgerThemed(.ink), lines: 1)
                figure.setContentCompressionResistancePriority(.required, for: .horizontal)
                views.append(figure)
            }
            let press = LedgerUIEntryControl()
            press.hold(LedgerUI.stack(views, axis: .horizontal, spacing: LedgerSpace.medium, alignment: .firstBaseline), centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            press.accessibilityLabel = LedgerUI.spoken([line.title, line.missing, line.amount ?? ""])
            press.tap = { [weak self] in self?.content.open.run(index) }
            return press
        }

        /// A small capsule in a taller target.
        private func action(_ title: String, id: String, run: @escaping () -> Void) -> UIView {
            let press = LedgerUIEntryControl()
            let words = LedgerUI.label(title, font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.ink), lines: 1)
            let capsule = LedgerUIWell(color: LedgerUIPalette.well, radius: nil)
            words.translatesAutoresizingMaskIntoConstraints = false
            capsule.addSubview(words)
            NSLayoutConstraint.activate([
                words.leadingAnchor.constraint(equalTo: capsule.leadingAnchor, constant: LedgerSpace.medium),
                words.trailingAnchor.constraint(equalTo: capsule.trailingAnchor, constant: -LedgerSpace.medium),
                words.centerYAnchor.constraint(equalTo: capsule.centerYAnchor),
                words.topAnchor.constraint(greaterThanOrEqualTo: capsule.topAnchor),
                capsule.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            ])
            press.hold(capsule, centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            for view in [press, words] as [UIView] {
                view.setContentHuggingPriority(.required, for: .horizontal)
                view.setContentCompressionResistancePriority(.required, for: .horizontal)
            }
            press.accessibilityLabel = title
            press.accessibilityIdentifier = id
            press.tap = run
            return press
        }
    }
}

// MARK: - 已实现收益

/// What was sold for, and the way to the holdings that are gone.
struct LedgerUIInvestmentRealized: LedgerUIFormContent, LedgerUIInsetContent {
    var closed: Int
    var amount: String
    var token: LedgerThemeToken
    var open: Bool
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { RealizedView(self) }

    private final class RealizedView: LedgerUIInsetContentView<LedgerUIInvestmentRealized> {
        private let press = LedgerUIEntryControl()
        private let title = UILabel()
        private let caption = UILabel()
        private let amount = UILabel()
        private let arrow = LedgerUI.symbol("chevron.right", size: 11, weight: .semibold, color: .ledgerThemed(.edge))
        private let foot = LedgerUIRule()
        private var line = UIStackView()

        override func build() {
            amount.setContentCompressionResistancePriority(.required, for: .horizontal)
            line = LedgerUI.stack([LedgerUI.stack([title, caption], spacing: 2), LedgerUI.spacer(), amount, arrow],
                                  axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
            press.hold(line, centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
            press.accessibilityIdentifier = "investments-realized"
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, content.insets)
            InvestmentRule.draw(.head, on: press, in: self)
            foot.translatesAutoresizingMaskIntoConstraints = false
            addSubview(foot)
            NSLayoutConstraint.activate([
                foot.leadingAnchor.constraint(equalTo: press.leadingAnchor),
                foot.trailingAnchor.constraint(equalTo: press.trailingAnchor),
                foot.bottomAnchor.constraint(equalTo: press.bottomAnchor),
            ])
        }

        override func fill() {
            let sold = content.closed > 0
            let detail = sold ? String(localized: "含 \(content.closed) 个已清仓品种") : ""
            LedgerUI.set(title, String(localized: "已实现收益"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(caption, detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(amount, content.amount, font: LedgerUI.font(LedgerType.body).ledgerMonospacedDigits, color: .ledgerThemed(content.token))
            caption.isHidden = !sold
            arrow.isHidden = !sold
            foot.isHidden = content.open
            let turned: CGAffineTransform = content.open ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
            if arrow.transform != turned {
                if window != nil, !UIAccessibility.isReduceMotionEnabled {
                    UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { self.arrow.transform = turned }
                } else {
                    arrow.transform = turned
                }
            }
            press.isEnabled = sold
            line.alpha = sold ? 1 : 0.5
            press.accessibilityLabel = LedgerUI.spoken([String(localized: "已实现收益"), detail, content.amount])
            press.accessibilityValue = !sold ? nil : content.open ? String(localized: "已展开") : String(localized: "已收起")
        }
    }
}

// MARK: - Facts

/// A name, maybe with its day, and its value.
struct LedgerUIInvestmentFact: LedgerUIFormContent, LedgerUIInsetContent {
    var title: String
    var note: String?
    var value: String
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { FactView(self) }

    private final class FactView: LedgerUIInsetContentView<LedgerUIInvestmentFact> {
        private let title = UILabel()
        private let note = UILabel()
        private let value = investmentFigureLabel(0.7)

        override var automationElements: [Any]? {
            get { [title, note, value].filter { !$0.isHidden } }
            set { super.automationElements = newValue }
        }

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            super.supports(configuration) && ((configuration as? LedgerUIInvestmentFact)?.note == nil) == (content.note == nil)
        }

        override func build() {
            for label in [title, note] { label.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal) }
            // Beside the title, even hidden, the note would push it down. In
            // large text it stands under both, or the value has no room.
            let under = content.note != nil && traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            let words = content.note == nil || under ? [title] : [title, note]
            var row = LedgerUI.stack(words + [LedgerUI.spacer(), value], axis: .horizontal, spacing: LedgerSpace.small, alignment: .firstBaseline)
            if under {
                note.numberOfLines = 0
                row = LedgerUI.stack([row, note], spacing: 2)
            }
            let box = LedgerUI.padded(row, UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0))
            pin(box, content.insets)
            InvestmentRule.draw(.foot, on: box, in: self)
            isAccessibilityElement = true
            accessibilityTraits = .staticText
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.secondary))
            LedgerUI.set(note, content.note ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(value, content.value, font: LedgerUI.font(LedgerType.body).ledgerMonospacedDigits, color: .ledgerThemed(.ink))
            note.isHidden = content.note == nil
            accessibilityLabel = LedgerUI.spoken([content.title, content.note ?? "", content.value])
        }
    }
}

/// The gain in the page's currency, split into what the price did and what the
/// exchange rate did.
struct LedgerUIInvestmentConversion: LedgerUIFormContent, LedgerUIInsetContent {
    struct Line: Equatable {
        var title: String
        var amount: String
        var token: LedgerThemeToken
    }

    /// The first is the sum.
    var lines: [Line]
    var notes: [String]
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { ConversionView(self) }

    private final class ConversionView: LedgerUIInsetContentView<LedgerUIInvestmentConversion> {
        private let column = UIStackView()

        override func build() {
            let well = LedgerUIWell(radius: LedgerRound.card)
            well.accessibilityIdentifier = "investment-conversion"
            column.axis = .vertical
            column.spacing = LedgerSpace.medium
            let edge = LedgerSpace.card
            LedgerUIPins(column, in: well).set(NSDirectionalEdgeInsets(top: 0, leading: edge, bottom: 0, trailing: edge), top: edge, bottom: edge)
            pin(well, content.insets)
        }

        override func fill() {
            for view in column.arrangedSubviews { view.removeFromSuperview() }
            for (index, line) in content.lines.enumerated() {
                let font = LedgerUI.font(LedgerType.body, index == 0 ? .semibold : .regular)
                let title = LedgerUI.label(line.title, font: font, color: .ledgerThemed(.ink))
                let amount = LedgerUI.label(line.amount, font: font.ledgerMonospacedDigits, color: .ledgerThemed(line.token), lines: 1)
                amount.setContentCompressionResistancePriority(.required, for: .horizontal)
                let row = LedgerUI.stack([title, LedgerUI.spacer(), amount], axis: .horizontal, spacing: LedgerSpace.tight, alignment: .firstBaseline)
                row.isAccessibilityElement = true
                row.accessibilityTraits = .staticText
                row.accessibilityLabel = LedgerUI.spoken([line.title, line.amount])
                column.addArrangedSubview(row)
            }
            for note in content.notes {
                column.addArrangedSubview(LedgerUI.label(note, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta)))
            }
        }
    }
}

// MARK: - 录入价格

/// A name, and a field that writes from the end of the line.
struct LedgerUIPriceField: LedgerUIFormContent {
    var id: String
    var title: String
    var placeholder: String
    var text: String
    var kind = LedgerUIFormField.Kind.capitals
    var enabled = true
    var change: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { FieldView(self) }

    private final class FieldView: LedgerUIFormContentView<LedgerUIPriceField>, LedgerUIFormWriting, UITextFieldDelegate {
        private let title = UILabel()
        private let field = UITextField()
        var writing: UIView? { field.isFirstResponder ? field : nil }

        override func build() {
            title.isAccessibilityElement = false
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            title.setContentHuggingPriority(.required, for: .horizontal)
            field.textAlignment = .right
            field.delegate = self
            // Once: dressed again, a field drops what is being typed.
            content.kind.dress(field)
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.change.run(field.text ?? "")
            }, for: .editingChanged)
            pin(LedgerUI.stack([title, field], axis: .horizontal, spacing: 8, alignment: .center),
                NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16), least: 44)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            field.font = .preferredFont(forTextStyle: .body)
            field.textColor = .ledgerThemed(.ink)
            field.placeholder = content.placeholder
            field.isEnabled = content.enabled
            field.accessibilityIdentifier = content.id
            field.accessibilityLabel = content.title
            rebind()
        }

        override func rebind() {
            // Setting the same words would move the caret and end a word half typed.
            if field.markedTextRange == nil, field.text != content.text { field.text = content.text }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}

/// The day a price is of, today at the latest.
struct LedgerUIPriceDay: LedgerUIFormContent {
    var date: Date
    var enabled = true
    var pick: LedgerUIFormAction<Date>

    func makeContentView() -> any UIView & UIContentView { DayView(self) }

    private final class DayView: LedgerUIFormContentView<LedgerUIPriceDay> {
        private let title = UILabel()
        private let picker = UIDatePicker()

        override func build() {
            title.isAccessibilityElement = false
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            picker.datePickerMode = .date
            picker.preferredDatePickerStyle = .compact
            picker.maximumDate = Date()
            picker.accessibilityLabel = String(localized: "日期")
            picker.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.pick.run(picker.date)
            }, for: .valueChanged)
            pin(LedgerUI.stack([title, LedgerUI.spacer(), picker], axis: .horizontal, spacing: 8, alignment: .center),
                NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16))
        }

        override func fill() {
            LedgerUI.set(title, String(localized: "日期"), font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            picker.isEnabled = content.enabled
            if picker.date != content.date { picker.date = content.date }
        }
    }
}
#endif
