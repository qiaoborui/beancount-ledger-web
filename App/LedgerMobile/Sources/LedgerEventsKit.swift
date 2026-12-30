#if os(iOS)
import UIKit

// What the 事件 page and its editor show, in UIKit: a year and its total, the
// year's events where they were, a row for each, and the directive the editor
// writes. Each is a content of a card page (`LedgerUICardPart.content`).

/// `LedgerEventAmount`: what something cost, or in green what it brought in.
struct LedgerUIEventMoney: Equatable {
    var net: Int
    var currency: String
    var visible: Bool

    @MainActor
    func text(size: CGFloat, token: LedgerThemeToken = .ink, showsCurrency: Bool = false, currencyScale: CGFloat? = nil) -> NSAttributedString {
        let color = UIColor.ledgerThemed(net < 0 ? .income : token)
        let figure: [NSAttributedString.Key: Any] = [.font: LedgerUI.font(size).ledgerMonospacedDigits, .foregroundColor: color]
        guard visible else { return NSAttributedString(string: "••••••", attributes: figure) }
        let amount = MoneyText.magnitude(net)
        let text = NSMutableAttributedString(string: net < 0 ? "+" : "", attributes: figure)
        if showsCurrency, let currencyScale {
            text.append(NSAttributedString(string: MoneyText.currencySymbol(for: currency), attributes: [
                .font: LedgerUI.font(size * currencyScale), .foregroundColor: UIColor.ledgerThemed(.meta),
            ]))
            text.append(NSAttributedString(string: MoneyText.format(minorUnits: amount, currency: currency, showsCurrency: false), attributes: figure))
        } else {
            text.append(NSAttributedString(string: MoneyText.format(minorUnits: amount, currency: currency, showsCurrency: showsCurrency), attributes: figure))
        }
        return text
    }

    var spoken: String {
        visible ? (net < 0 ? "+" : "") + MoneyText.format(minorUnits: MoneyText.magnitude(net), currency: currency) : String(localized: "金额已隐藏")
    }

    /// One line, smaller where it does not fit.
    @MainActor
    static func label() -> UILabel {
        let label = UILabel()
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.45
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        return label
    }
}

/// The search field under the bar. It takes the keyboard as it comes.
struct LedgerUIEventSearch: LedgerUIFormContent {
    var identifier = "events-search-field"
    var placeholder = String(localized: "搜索事件和标签")
    var text: String
    var height: CGFloat = 44
    /// Between its edge and its words, and the page's margin where the page has none.
    var inset = LedgerSpace.card
    var side: CGFloat = 0
    /// A cross empties it.
    var clears = false
    /// Written in as soon as it is on the page.
    var begins = true
    var bottom = LedgerSpace.medium
    var change: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { SearchView(self) }

    private final class SearchView: LedgerUIFormContentView<LedgerUIEventSearch>, UITextFieldDelegate {
        private let field = UITextField()
        private let clear = UIButton(type: .system)
        private var began = false

        override func build() {
            let well = LedgerUIWell(color: .ledgerThemed(.sunken), radius: nil)
            let glass = LedgerUI.symbol("magnifyingglass", size: 14, color: .ledgerThemed(.meta))
            field.delegate = self
            field.textColor = .ledgerThemed(.ink)
            field.placeholder = content.placeholder
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.returnKeyType = .search
            field.accessibilityIdentifier = content.identifier
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.change.run(field.text ?? "")
            }, for: .editingChanged)
            clear.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
            clear.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(textStyle: .body, scale: .medium), forImageIn: .normal)
            clear.tintColor = .ledgerThemed(.meta)
            clear.accessibilityLabel = String(localized: "清除")
            clear.addAction(UIAction { [weak self] _ in self?.content.change.run("") }, for: .touchUpInside)
            let row = LedgerUI.stack([glass, field, clear], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
            row.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(row)
            NSLayoutConstraint.activate([
                clear.widthAnchor.constraint(equalToConstant: 32),
                clear.heightAnchor.constraint(equalToConstant: 32),
                row.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: content.inset),
                row.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -content.inset),
                row.topAnchor.constraint(equalTo: well.topAnchor),
                row.bottomAnchor.constraint(equalTo: well.bottomAnchor),
                field.heightAnchor.constraint(equalTo: row.heightAnchor),
            ])
            pin(well, NSDirectionalEdgeInsets(top: 0, leading: content.side, bottom: content.bottom, trailing: content.side), least: content.height)
        }

        override func fill() {
            field.font = LedgerUI.font(LedgerType.body)
            clear.isHidden = !content.clears || content.text.isEmpty
            rebind()
        }

        override func rebind() {
            if field.markedTextRange == nil, field.text != content.text { field.text = content.text }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, content.begins, !began else { return }
            began = true
            DispatchQueue.main.async { [weak self] in self?.field.becomeFirstResponder() }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}

/// The year, how many events it had and what they cost, and a way to the
/// years beside it.
struct LedgerUIEventYear: LedgerUIFormContent {
    var title: String
    var total: LedgerUIEventMoney
    var hasLast: Bool
    var hasNext: Bool
    /// To the year before (-1) or after (1).
    var turn: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { YearView(self) }

    private final class YearView: LedgerUIFormContentView<LedgerUIEventYear> {
        private let title = UILabel()
        private let total = LedgerUIEventMoney.label()
        private let words = UIView()
        private let last = YearView.button("chevron.left", String(localized: "上一年"))
        private let later = YearView.button("chevron.right", String(localized: "下一年"))
        private let ring = UIView()

        private static func button(_ symbol: String, _ label: String) -> UIButton {
            let button = UIButton(type: .custom)
            button.setImage(LedgerAgentRowType.symbol(symbol, size: 13, weight: .medium)?.withRenderingMode(.alwaysTemplate), for: .normal)
            button.accessibilityLabel = label
            return button
        }

        override func build() {
            let column = LedgerUI.stack([title, total], spacing: 2, alignment: .leading)
            column.translatesAutoresizingMaskIntoConstraints = false
            words.addSubview(column)
            words.isAccessibilityElement = true
            let turns = LedgerUI.stack([last, later], axis: .horizontal)
            ring.layer.cornerRadius = 18.5
            ring.layer.cornerCurve = .continuous
            ring.layer.borderWidth = 1
            ring.isUserInteractionEnabled = false
            ring.translatesAutoresizingMaskIntoConstraints = false
            turns.addSubview(ring)
            turns.setContentHuggingPriority(.required, for: .horizontal)
            let row = LedgerUI.stack([words, turns], axis: .horizontal, spacing: LedgerSpace.small, alignment: .top)
            pin(row, NSDirectionalEdgeInsets(top: LedgerSpace.medium, leading: 0, bottom: 0, trailing: 0))
            NSLayoutConstraint.activate([
                column.leadingAnchor.constraint(equalTo: words.leadingAnchor),
                column.trailingAnchor.constraint(equalTo: words.trailingAnchor),
                column.topAnchor.constraint(equalTo: words.topAnchor),
                column.bottomAnchor.constraint(equalTo: words.bottomAnchor),
                // The line runs along the outline, half of it outside.
                ring.leadingAnchor.constraint(equalTo: turns.leadingAnchor, constant: -0.5),
                ring.trailingAnchor.constraint(equalTo: turns.trailingAnchor, constant: 0.5),
                ring.centerYAnchor.constraint(equalTo: turns.centerYAnchor),
                ring.heightAnchor.constraint(equalToConstant: 37),
                last.widthAnchor.constraint(equalToConstant: 44), last.heightAnchor.constraint(equalToConstant: 44),
                later.widthAnchor.constraint(equalToConstant: 44), later.heightAnchor.constraint(equalToConstant: 44),
            ])
            last.addAction(UIAction { [weak self] _ in self?.content.turn.run(-1) }, for: .touchUpInside)
            later.addAction(UIAction { [weak self] _ in self?.content.turn.run(1) }, for: .touchUpInside)
            drawRing()
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: YearView, _: UITraitCollection) in view.drawRing() }
        }

        private func drawRing() { ring.layer.borderColor = UIColor.ledgerThemed(.rule).resolvedColor(with: traitCollection).cgColor }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            total.attributedText = content.total.text(size: LedgerType.hero, showsCurrency: true, currencyScale: 0.62)
            words.accessibilityLabel = LedgerUI.spoken([content.title, content.total.spoken])
            for (button, on) in [(last, content.hasLast), (later, content.hasNext)] {
                button.isEnabled = on
                button.tintColor = .ledgerThemed(on ? .ink : .edge)
            }
            drawRing()
        }
    }
}

/// Which currency the page draws, when there is more than one.
struct LedgerUIEventCurrencies: LedgerUIFormContent {
    var amounts: [LedgerUIEventMoney]
    var chosen: String
    var choose: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { CurrenciesView(self) }

    private final class CurrenciesView: LedgerUIFormContentView<LedgerUIEventCurrencies> {
        private let scroll = UIScrollView()
        private let row = UIStackView()

        override func build() {
            scroll.showsHorizontalScrollIndicator = false
            scroll.alwaysBounceHorizontal = false
            row.spacing = LedgerSpace.small
            row.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(row)
            pin(scroll, .zero)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            ])
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            for amount in content.amounts { row.addArrangedSubview(chip(amount)) }
        }

        private func chip(_ amount: LedgerUIEventMoney) -> UIView {
            let selected = amount.currency == content.chosen
            let token: LedgerThemeToken = selected ? .onMark : .secondary
            let control = UIControl()
            let ground = LedgerUIWell(color: .ledgerThemed(selected ? .mark : .sunken), radius: nil)
            let money = LedgerUIEventMoney.label()
            money.attributedText = amount.text(size: LedgerType.note, token: token)
            let words = LedgerUI.stack([
                LedgerUI.label(amount.currency, font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(token), lines: 1), money,
            ], axis: .horizontal, spacing: 6, alignment: .center)
            for view in [ground, words] as [UIView] {
                view.isUserInteractionEnabled = false
                view.translatesAutoresizingMaskIntoConstraints = false
                control.addSubview(view)
            }
            NSLayoutConstraint.activate([
                control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                control.heightAnchor.constraint(greaterThanOrEqualTo: ground.heightAnchor),
                ground.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
                ground.heightAnchor.constraint(greaterThanOrEqualTo: words.heightAnchor),
                ground.leadingAnchor.constraint(equalTo: control.leadingAnchor),
                ground.trailingAnchor.constraint(equalTo: control.trailingAnchor),
                ground.centerYAnchor.constraint(equalTo: control.centerYAnchor),
                words.leadingAnchor.constraint(equalTo: ground.leadingAnchor, constant: 12),
                words.trailingAnchor.constraint(equalTo: ground.trailingAnchor, constant: -12),
                words.centerYAnchor.constraint(equalTo: ground.centerYAnchor),
            ])
            for height in [32, 44] as [CGFloat] {
                let shrink = (height == 32 ? ground : control).heightAnchor.constraint(equalToConstant: height)
                shrink.priority = .defaultLow
                shrink.isActive = true
            }
            control.isAccessibilityElement = true
            control.accessibilityLabel = LedgerUI.spoken([amount.currency, amount.spoken])
            control.accessibilityTraits = selected ? [.button, .selected] : .button
            control.addAction(UIAction { [weak self] _ in self?.content.choose.run(amount.currency) }, for: .touchUpInside)
            return control
        }
    }
}

/// The year's events where they were: see `LedgerEventSkyline`.
struct LedgerUIEventSkyline: LedgerUIFormContent {
    /// One event as the chart draws it.
    struct Event: Equatable {
        var id: String
        var name: String
        var money: LedgerUIEventMoney
        /// Not over yet.
        var open: Bool
        var spoken: String
    }

    var source: [LedgerEvent]
    var events: [Event]
    var year: Int
    var currency: String
    var today: String
    var chosen: String?
    var large: Bool
    var choose: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { SkylineView(self) }

    private final class SkylineView: LedgerUIFormContentView<LedgerUIEventSkyline> {
        private let chart = LedgerUIEventBars()
        private let months = UIStackView()
        private var height: NSLayoutConstraint!

        override func build() {
            months.distribution = .fillEqually
            months.isAccessibilityElement = false
            months.accessibilityElementsHidden = true
            for _ in 1...12 {
                let label = UILabel()
                label.adjustsFontSizeToFitWidth = true
                label.minimumScaleFactor = 0.5
                months.addArrangedSubview(label)
            }
            height = chart.heightAnchor.constraint(equalToConstant: 0)
            height.isActive = true
            pin(LedgerUI.stack([chart, months], spacing: 6),
                NSDirectionalEdgeInsets(top: LedgerSpace.small, leading: 0, bottom: LedgerSpace.medium, trailing: 0))
        }

        override func fill() {
            height.constant = LedgerUIEventBars.most + (content.large ? 80 : 44)
            for (index, view) in months.arrangedSubviews.enumerated() {
                guard let label = view as? UILabel else { continue }
                LedgerUI.set(label, "\(index + 1)", font: LedgerUI.font(LedgerType.tiny), color: .ledgerThemed(.meta))
                label.textAlignment = .center
            }
            chart.show(content)
        }

        override func rebind() { chart.rebind(content) }
    }
}

/// The bars themselves, and the chosen one's name over it.
@MainActor
private final class LedgerUIEventBars: UIView {
    /// The height of the largest bar.
    static let most: CGFloat = 108
    private var content: LedgerUIEventSkyline?
    private var bars: [LedgerEventSkyline.Bar] = []
    private var width: CGFloat = 0
    private let name = UILabel()
    private let money = LedgerUIEventMoney.label()

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        for label in [name, money] { addSubview(label) }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIEventBars, _: UITraitCollection) in view.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { nil }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        if let id = LedgerEventSkyline.hit(bars, x: tap.location(in: self).x) { content?.choose.run(id) }
    }

    func rebind(_ next: LedgerUIEventSkyline) { content = next }

    func show(_ next: LedgerUIEventSkyline) {
        let turned = content.map { $0.chosen != next.chosen && $0.year == next.year } ?? false
        content = next
        let change = { [self] in
            width = 0
            setNeedsLayout()
            layoutIfNeeded()
            layer.displayIfNeeded()
        }
        guard turned, window != nil, !UIAccessibility.isReduceMotionEnabled else { return change() }
        UIView.transition(with: self, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: change)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let content, bounds.width > 0, bounds.width != width else { return }
        width = bounds.width
        bars = LedgerEventSkyline.bars(content.source, year: content.year, currency: content.currency, today: content.today,
                                       width: width, height: Self.most)
        setNeedsDisplay()
        placeName()
        let events = Dictionary(content.events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        accessibilityElements = bars.map { bar in
            let element = LedgerUIEventBarElement(accessibilityContainer: self)
            element.accessibilityLabel = events[bar.id]?.spoken
            element.accessibilityTraits = bar.id == content.chosen ? [.button, .selected] : .button
            element.accessibilityFrameInContainerSpace = CGRect(x: bar.x, y: bounds.height - bar.height, width: bar.width, height: bar.height)
            element.choose = { [weak self] in self?.content?.choose.run(bar.id) }
            return element
        }
    }

    /// Centred on its bar, but never past the page's edges.
    private func placeName() {
        let bar = bars.first { $0.id == content?.chosen }
        let event = content?.events.first { $0.id == bar?.id }
        for label in [name, money] { label.isHidden = event == nil }
        guard let bar, let event else { return }
        let column = min(width, 160)
        let center = min(max(bar.center, column / 2), width - column / 2)
        let alignment: NSTextAlignment = bar.center < column / 2 ? .left : bar.center > width - column / 2 ? .right : .center
        LedgerUI.set(name, event.name, font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.ink))
        money.attributedText = event.money.text(size: LedgerType.note)
        var foot = bounds.height - bar.height - 6
        for label in [money, name] {
            label.textAlignment = alignment
            let high = ceil(label.intrinsicContentSize.height)
            label.frame = CGRect(x: center - column / 2, y: foot - high, width: column, height: high)
            foot -= high + 1
        }
    }

    override func draw(_ rect: CGRect) {
        guard let content, let context = UIGraphicsGetCurrentContext() else { return }
        let open = Set(content.events.lazy.filter(\.open).map(\.id))
        // A bar in front of a longer one keeps its own edge.
        for bar in bars.sorted(by: { $0.width > $1.width }) {
            let frame = CGRect(x: bar.x, y: bounds.height - bar.height, width: bar.width, height: bar.height)
            let radius = min(4, frame.width / 2, frame.height)
            // `byRoundingCorners` would round more of so narrow a bar.
            let outline = UIBezierPath()
            outline.move(to: CGPoint(x: frame.minX, y: frame.maxY))
            outline.addArc(withCenter: CGPoint(x: frame.minX + radius, y: frame.minY + radius), radius: radius,
                           startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
            outline.addArc(withCenter: CGPoint(x: frame.maxX - radius, y: frame.minY + radius), radius: radius,
                           startAngle: -.pi / 2, endAngle: 0, clockwise: true)
            outline.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY))
            outline.close()
            let color = UIColor.ledgerThemed(bar.id == content.chosen ? .ink : .chartMuted)
            if open.contains(bar.id) {
                context.saveGState()
                outline.addClip()
                UIColor.ledgerThemed(.page).setFill()
                context.fill(frame)
                hatch(frame, color)
                context.restoreGState()
            } else {
                color.setFill()
                outline.fill()
            }
            UIColor.ledgerThemed(.page).setStroke()
            outline.lineWidth = 1
            outline.stroke()
        }
        UIColor.ledgerThemed(.ruleStrong).setFill()
        context.fill(CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5))
    }

    /// Diagonal lines, for an event that is not over.
    private func hatch(_ frame: CGRect, _ color: UIColor) {
        let lines = UIBezierPath()
        var offset = frame.minY - frame.width
        while offset < frame.maxY {
            lines.move(to: CGPoint(x: frame.minX, y: offset + frame.width))
            lines.addLine(to: CGPoint(x: frame.maxX, y: offset))
            offset += 5
        }
        color.setStroke()
        lines.lineWidth = 2
        lines.stroke()
    }
}

private final class LedgerUIEventBarElement: UIAccessibilityElement {
    var choose: () -> Void = {}

    override func accessibilityActivate() -> Bool {
        choose()
        return true
    }
}

/// A section's title with a note at the end.
struct LedgerUIEventHeading: LedgerUIFormContent, LedgerUIInsetContent {
    var title: String
    var trailing: String?
    var insets = NSDirectionalEdgeInsets.zero
    /// How VoiceOver says it, and what tests find it by, where that is not its words.
    var spoken: String?
    var identifier: String?

    func makeContentView() -> any UIView & UIContentView { HeadingView(self) }

    private final class HeadingView: LedgerUIInsetContentView<LedgerUIEventHeading> {
        private let title = UILabel()
        private let trailing = UILabel()

        /// UI tests find the two texts by themselves.
        override var automationElements: [Any]? {
            get { [title, trailing].filter { !$0.isHidden } }
            set { super.automationElements = newValue }
        }

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            super.supports(configuration) && ((configuration as? LedgerUIEventHeading)?.trailing == nil) == (content.trailing == nil)
        }

        override func build() {
            title.numberOfLines = 0
            // The title wraps before what stands beside it does.
            trailing.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            trailing.numberOfLines = 1
            // Beside the title, even hidden, it would push the title down.
            if content.trailing == nil {
                pin(title, content.insets)
            } else {
                pin(LedgerUI.stack([title, LedgerUI.spacer(), trailing], axis: .horizontal, spacing: LedgerSpace.small / 2, alignment: .firstBaseline), content.insets)
            }
            isAccessibilityElement = true
            accessibilityTraits = .header
        }

        /// Two labels that may wrap would each get half of the line, whatever
        /// they need, so the second does only where it is most of it.
        override func layoutSubviews() {
            let needs = trailing.attributedText?.size().width ?? 0
            let lines = needs > 0.7 * (bounds.width - content.insets.leading - content.insets.trailing) ? 0 : 1
            if bounds.width > 0, trailing.numberOfLines != lines { trailing.numberOfLines = lines }
            super.layoutSubviews()
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(trailing, content.trailing ?? "", font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            trailing.isHidden = content.trailing == nil
            accessibilityLabel = content.spoken ?? LedgerUI.spoken([content.title, content.trailing ?? ""])
            accessibilityIdentifier = content.identifier
        }
    }
}

/// One event or tag: when, its name, how long and how many, what it cost.
struct LedgerUIEventRow: LedgerUIFormContent {
    var id: String
    /// The first day; nil is a tag without dates.
    var start: String?
    /// Under it: 今天, or the last day.
    var end: String?
    var name: String
    var detail: String
    var amounts: [LedgerUIEventMoney]
    var chosen: Bool
    var large: Bool
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { RowView(self) }

    private final class RowView: LedgerUIFormContentView<LedgerUIEventRow> {
        private let well = LedgerUIWell(color: .ledgerThemed(.sunken), radius: LedgerRound.inset)
        private let press = LedgerUIPressable()
        private let start = UILabel()
        private let end = UILabel()
        private let name = UILabel()
        private let detail = UILabel()
        private let money = UIStackView()

        override func build() {
            press.radius = LedgerRound.inset
            press.onTap = { [weak self] in self?.content.tap.run(()) }
            // The fill reaches past the page's margin; the text stays on it.
            let sides = NSDirectionalEdgeInsets(top: 0, leading: -LedgerSpace.medium, bottom: 0, trailing: -LedgerSpace.medium)
            well.isUserInteractionEnabled = false
            well.translatesAutoresizingMaskIntoConstraints = false
            addSubview(well)
            pin(press, sides, least: 58)
            NSLayoutConstraint.activate([
                well.leadingAnchor.constraint(equalTo: press.leadingAnchor),
                well.trailingAnchor.constraint(equalTo: press.trailingAnchor),
                well.topAnchor.constraint(equalTo: press.topAnchor),
                well.bottomAnchor.constraint(equalTo: press.bottomAnchor),
            ])
            for label in [start, end] {
                label.adjustsFontSizeToFitWidth = true
                label.minimumScaleFactor = 0.7
            }
            let large = content.large
            for label in [name, detail] { label.numberOfLines = large ? 0 : 1 }
            let lead = LedgerUI.stack([start, end], spacing: 2, alignment: .leading)
            let words = LedgerUI.stack([name, detail], spacing: 2)
            for label in [name, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            money.axis = .vertical
            money.spacing = 2
            money.alignment = .trailing
            let line: UIStackView
            if large {
                line = LedgerUI.stack([lead, words, LedgerUI.stack([money, LedgerUI.spacer()], axis: .horizontal)], spacing: 4)
            } else {
                line = LedgerUI.stack([lead, words, money], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
                lead.widthAnchor.constraint(equalToConstant: LedgerTextSizeOverride.scaledValue(44, style: .body)).isActive = true
            }
            line.isUserInteractionEnabled = false
            line.translatesAutoresizingMaskIntoConstraints = false
            press.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: press.leadingAnchor, constant: LedgerSpace.medium),
                line.trailingAnchor.constraint(equalTo: press.trailingAnchor, constant: -LedgerSpace.medium),
                line.centerYAnchor.constraint(equalTo: press.centerYAnchor),
                line.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor, constant: 10),
            ])
        }

        override func fill() {
            well.isHidden = !content.chosen
            if let day = content.start {
                LedgerUI.set(start, day, font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits, color: .ledgerThemed(.ink))
            } else {
                LedgerUI.set(start, "#", font: LedgerUI.font(LedgerType.title), color: .ledgerThemed(.meta))
            }
            LedgerUI.set(end, content.end ?? "", font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            end.isHidden = content.end == nil
            LedgerUI.set(name, content.name, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            for old in money.arrangedSubviews { old.removeFromSuperview() }
            for (index, amount) in content.amounts.enumerated() {
                let label = LedgerUIEventMoney.label()
                label.attributedText = amount.text(size: index == 0 ? LedgerType.body : LedgerType.note, token: index == 0 ? .ink : .meta,
                                                   showsCurrency: content.amounts.count > 1)
                label.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
                money.addArrangedSubview(label)
            }
            if content.amounts.isEmpty {
                money.addArrangedSubview(LedgerUI.label("—", font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.meta), lines: 1))
            }
            press.accessibilityIdentifier = "event-tag-summary-" + content.id
            press.accessibilityLabel = LedgerUI.spoken([content.start ?? "", content.end ?? "", content.name, content.detail]
                + (content.amounts.isEmpty ? ["—"] : content.amounts.map(\.spoken)))
        }
    }
}

/// The directive the editor writes, on a card.
struct LedgerUIEventDirective: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { DirectiveView(self) }

    private final class DirectiveView: LedgerUIFormContentView<LedgerUIEventDirective> {
        private let title = UILabel()
        private let source = UITextView()

        override func build() {
            let card = LedgerAgentCardSurface()
            title.numberOfLines = 0
            source.isEditable = false
            source.isScrollEnabled = false
            source.backgroundColor = .clear
            source.textContainerInset = .zero
            source.textContainer.lineFragmentPadding = 0
            let column = LedgerUI.stack([title, source], spacing: LedgerSpace.small)
            column.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(column)
            pin(card, .zero)
            NSLayoutConstraint.activate([
                column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: LedgerSpace.card),
                column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -LedgerSpace.card),
                column.topAnchor.constraint(equalTo: card.topAnchor, constant: LedgerSpace.card),
                column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -LedgerSpace.card),
            ])
        }

        override func fill() {
            LedgerUI.set(title, String(localized: "写入 events.bean"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            source.font = LedgerUI.mono(LedgerType.note)
            source.textColor = .ledgerThemed(.ink)
            source.text = content.text
        }
    }
}
#endif
