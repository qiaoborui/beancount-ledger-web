#if os(iOS)
import SwiftUI
import UIKit

// What an event's own page shows, in UIKit: what it cost, before and during
// it, each day, where the money went, and a diary of its days. Each is a
// content of a card page (`LedgerUICardPart.content`).

/// `BalancedAmount`: a figure with its own sign and colour.
struct LedgerUIEventFigure: Equatable {
    var minorUnits: Int
    var currency: String
    var prefix = ""
    var token = LedgerThemeToken.ink
    var showsCurrency = false
    var visible: Bool

    @MainActor
    func show(in label: UILabel, size: CGFloat = LedgerType.body) {
        let text = visible
            ? prefix + MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: showsCurrency).replacingOccurrences(of: "-", with: "−")
            : "••••••"
        label.attributedText = NSAttributedString(string: text, attributes: [
            .font: LedgerUI.font(size).ledgerMonospacedDigits, .foregroundColor: UIColor.ledgerThemed(token),
        ])
    }

    var spoken: String {
        visible ? prefix + MoneyText.format(minorUnits: minorUnits, currency: currency) : String(localized: "金额已隐藏")
    }
}

/// The event's name, when it was, and what it cost.
struct LedgerUIEventHead: LedgerUIFormContent {
    var name: String
    var detail: String
    var total: LedgerUIEventMoney
    /// 支出 and 收入, where the figure is one less the other.
    var parts: String?

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUIEventHead> {
        private let name = UILabel()
        private let detail = UILabel()
        private let total = LedgerUIEventMoney.label()
        private let parts = UILabel()
        /// The width the total was last drawn for.
        private var drawn: CGFloat = 0

        /// The total, smaller where it is too wide, and no taller than it then
        /// is; a label that shrinks its text by itself keeps the full height.
        private func fit(_ width: CGFloat) {
            guard width != drawn || width == 0 else { return }
            drawn = width
            let text = NSMutableAttributedString(attributedString: content.total.text(size: LedgerType.hero, showsCurrency: true, currencyScale: 0.62))
            let scale = width > 0 ? max(0.45, min(1, width / ceil(text.size().width))) : 1
            if scale < 1 {
                text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, range, _ in
                    guard let font = font as? UIFont else { return }
                    text.addAttribute(.font, value: font.withSize(font.pointSize * scale), range: range)
                }
            }
            total.attributedText = text
        }

        override func systemLayoutSizeFitting(_ target: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
                                              verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
            if target.width > 0 { fit(target.width) }
            return super.systemLayoutSizeFitting(target, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical)
        }

        override func layoutSubviews() {
            fit(bounds.width)
            super.layoutSubviews()
        }

        override func build() {
            for label in [name, detail, parts] { label.numberOfLines = 0 }
            name.accessibilityTraits = .header
            let column = LedgerUI.stack([name, detail, total, parts])
            column.setCustomSpacing(2, after: name)
            column.setCustomSpacing(LedgerSpace.medium, after: detail)
            pin(column, NSDirectionalEdgeInsets(top: LedgerSpace.small, leading: 0, bottom: 0, trailing: 0))
        }

        override func fill() {
            let note = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
            LedgerUI.set(name, content.name, font: LedgerUI.font(LedgerType.title, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: note, color: .ledgerThemed(.meta))
            drawn = 0
            fit(bounds.width)
            total.accessibilityLabel = content.total.spoken
            LedgerUI.set(parts, content.parts ?? "", font: note, color: .ledgerThemed(.meta))
            parts.isHidden = content.parts == nil
        }
    }
}

/// What it cost before, during and after: a bar of the parts, and each in words.
struct LedgerUIEventSplit: LedgerUIFormContent {
    struct Part: Equatable {
        var title: String
        var money: LedgerUIEventMoney
        var token: LedgerThemeToken
        /// The part that may be long, and gives way to the others.
        var long = false
    }

    var parts: [Part]
    var large: Bool

    func makeContentView() -> any UIView & UIContentView { SplitView(self) }

    private final class SplitView: LedgerUIFormContentView<LedgerUIEventSplit> {
        private let bar = LedgerUIEventSplitBar()
        private let legends = UIStackView()

        override func build() {
            bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
            pin(LedgerUI.stack([bar, legends], spacing: LedgerSpace.small), .zero)
        }

        override func fill() {
            let paid = content.parts.filter { $0.money.net > 0 }
            bar.isHidden = paid.count < 2
            bar.parts = paid
            for old in legends.arrangedSubviews { old.removeFromSuperview() }
            legends.axis = content.large ? .vertical : .horizontal
            legends.alignment = content.large ? .leading : .top
            legends.spacing = LedgerSpace.small
            // The last stands at the trailing edge; one alone at the leading.
            var spacers: [UIView] = []
            func space() {
                guard !content.large else { return }
                let spacer = LedgerUI.spacer()
                legends.addArrangedSubview(spacer)
                if let first = spacers.first { spacer.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true }
                spacers.append(spacer)
            }
            for (index, part) in content.parts.enumerated() {
                if index > 0 { space() }
                legends.addArrangedSubview(legend(part, alone: content.parts.count == 1))
            }
            if content.parts.count == 1 { space() }
        }

        private func legend(_ part: Part, alone: Bool) -> UIView {
            let title = LedgerUI.label(part.title, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            if part.long { title.setContentCompressionResistancePriority(.defaultHigh - 10, for: .horizontal) }
            let column = LedgerUI.stack([title], spacing: 2, alignment: .leading)
            if !alone {
                let dot = LedgerUIWell(color: .ledgerThemed(part.token), radius: nil)
                NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7)])
                column.insertArrangedSubview(LedgerUI.stack([dot, title], axis: .horizontal, spacing: 6, alignment: .center), at: 0)
                // Alone, it is the figure at the top.
                let money = LedgerUIEventMoney.label()
                money.attributedText = part.money.text(size: LedgerType.body)
                column.addArrangedSubview(money)
            }
            // No wider than its words: the spacers take the rest.
            let narrow = column.widthAnchor.constraint(equalToConstant: 0)
            narrow.priority = .init(200)
            narrow.isActive = true
            column.isAccessibilityElement = true
            column.accessibilityTraits = .staticText
            column.accessibilityLabel = LedgerUI.spoken(alone ? [part.title] : [part.title, part.money.spoken])
            return column
        }
    }
}

@MainActor
private final class LedgerUIEventSplitBar: UIView {
    var parts: [LedgerUIEventSplit.Part] = [] {
        didSet {
            guard parts != oldValue else { return }
            for old in subviews { old.removeFromSuperview() }
            for part in parts { addSubview(LedgerUIWell(color: .ledgerThemed(part.token), radius: nil)) }
            setNeedsLayout()
        }
    }

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let total = parts.reduce(0.0) { $0 + Double($1.money.net) }
        guard total > 0 else { return }
        let room = bounds.width - 3 * CGFloat(parts.count - 1)
        var x: CGFloat = 0
        for (part, view) in zip(parts, subviews) {
            let width = max(6, room * CGFloat(Double(part.money.net) / total))
            view.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + 3
        }
    }
}

/// What an event cost by day, or by week or month when it is long.
struct LedgerUIEventRhythm: LedgerUIFormContent {
    struct Column: Equatable {
        var id: String
        var money: LedgerUIEventMoney
        /// Under it, where there is room for one.
        var label: String?
        var spoken: String
    }

    var columns: [Column]
    var chosen: String?
    var choose: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { RhythmView(self) }

    private final class RhythmView: LedgerUIFormContentView<LedgerUIEventRhythm> {
        private let chart = LedgerUIEventColumns()

        override func build() {
            chart.heightAnchor.constraint(equalToConstant: LedgerUIEventColumns.most + 24 + 6 + 14).isActive = true
            pin(chart, .zero)
        }

        override func fill() { chart.show(content) }
        override func rebind() { chart.rebind(content) }
    }
}

/// The columns, the chosen one's figure over it, and the days under them.
@MainActor
private final class LedgerUIEventColumns: UIView {
    /// The height of the largest column.
    static let most: CGFloat = 84
    private var content: LedgerUIEventRhythm?
    private var width: CGFloat = 0
    private let money = UILabel()
    private var labels: [UILabel] = []

    private var slot: CGFloat { bounds.width / CGFloat(max(1, content?.columns.count ?? 1)) }
    private var foot: CGFloat { Self.most + 24 }

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        addSubview(money)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIEventColumns, _: UITraitCollection) in view.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { nil }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: self)
        guard let content, point.y <= foot, slot > 0 else { return }
        let index = Int(point.x / slot)
        if content.columns.indices.contains(index) { content.choose.run(content.columns[index].id) }
    }

    func rebind(_ next: LedgerUIEventRhythm) { content = next }

    func show(_ next: LedgerUIEventRhythm) {
        let turned = content.map { $0.chosen != next.chosen && $0.columns.map(\.id) == next.columns.map(\.id) } ?? false
        content = next
        let change = { [self] in
            width = 0
            setNeedsLayout()
            layoutIfNeeded()
            layer.displayIfNeeded()
        }
        guard turned, window != nil, !UIAccessibility.isReduceMotionEnabled else { return change() }
        UIView.transition(with: self, duration: 0.15, options: [.transitionCrossDissolve, .allowUserInteraction], animations: change)
    }

    private func height(_ column: LedgerUIEventRhythm.Column, of largest: Int) -> CGFloat {
        column.money.net > 0 ? max(3, Self.most * CGFloat(column.money.net) / CGFloat(largest)) : 1
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let content, bounds.width > 0, bounds.width != width else { return }
        width = bounds.width
        setNeedsDisplay()
        for label in labels { label.removeFromSuperview() }
        labels = []
        money.isHidden = true
        let largest = max(1, content.columns.map(\.money.net).max() ?? 1)
        var elements: [Any] = []
        for (index, column) in content.columns.enumerated() {
            let selected = column.id == content.chosen
            let high = height(column, of: largest)
            let center = slot * (CGFloat(index) + 0.5)
            if let text = column.label {
                let label = LedgerUI.label(text, font: LedgerUI.font(LedgerType.tiny), color: .ledgerThemed(selected ? .ink : .meta), lines: 1)
                place(label, at: CGPoint(x: center, y: foot + 6 + 7))
                addSubview(label)
                labels.append(label)
            }
            if selected {
                money.isHidden = false
                money.attributedText = column.money.text(size: LedgerType.note)
                let size = money.intrinsicContentSize
                place(money, at: CGPoint(x: center, y: foot - high - 20 + size.height / 2))
            }
            let element = LedgerUIEventColumnElement(accessibilityContainer: self)
            element.accessibilityLabel = column.spoken
            element.accessibilityTraits = selected ? [.button, .selected] : .button
            element.accessibilityFrameInContainerSpace = CGRect(x: slot * CGFloat(index), y: foot - high, width: slot, height: high)
            element.choose = { [weak self] in self?.content?.choose.run(column.id) }
            elements.append(element)
        }
        accessibilityElements = elements
    }

    private func place(_ label: UILabel, at center: CGPoint) {
        let size = label.intrinsicContentSize
        label.frame = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: ceil(size.width), height: ceil(size.height))
    }

    override func draw(_ rect: CGRect) {
        guard let content else { return }
        let largest = max(1, content.columns.map(\.money.net).max() ?? 1)
        let side = min(4, slot * 0.12)
        for (index, column) in content.columns.enumerated() {
            let high = height(column, of: largest)
            let frame = CGRect(x: slot * CGFloat(index) + side, y: foot - high, width: slot - side * 2, height: high)
            let radius = min(6, slot * 0.2, frame.width / 2, high)
            UIColor.ledgerThemed(column.id == content.chosen ? .ink : .chartMuted).setFill()
            guard high < radius * 2 else {
                UIBezierPath(roundedRect: frame, byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: radius, height: radius)).fill()
                continue
            }
            // `byRoundingCorners` would round less of so low a column.
            let outline = UIBezierPath()
            outline.move(to: CGPoint(x: frame.minX, y: frame.maxY))
            outline.addArc(withCenter: CGPoint(x: frame.minX + radius, y: frame.minY + radius), radius: radius,
                           startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
            outline.addArc(withCenter: CGPoint(x: frame.maxX - radius, y: frame.minY + radius), radius: radius,
                           startAngle: -.pi / 2, endAngle: 0, clockwise: true)
            outline.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY))
            outline.close()
            outline.fill()
        }
    }
}

private final class LedgerUIEventColumnElement: UIAccessibilityElement {
    var choose: () -> Void = {}

    override func accessibilityActivate() -> Bool {
        choose()
        return true
    }
}

/// A category, its share and its figure, over a bar beside the largest's.
struct LedgerUIEventCategory: LedgerUIFormContent {
    var title: String
    var share: String
    var amount: LedgerUIEventFigure
    /// Of the largest one.
    var part: Double

    func makeContentView() -> any UIView & UIContentView { CategoryView(self) }

    private final class CategoryView: LedgerUIFormContentView<LedgerUIEventCategory> {
        private let title = UILabel()
        private let share = UILabel()
        private let amount = LedgerUIEventMoney.label()
        private let bar = LedgerUIEventShareBar()

        override func build() {
            title.numberOfLines = 0
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            title.setContentCompressionResistancePriority(.defaultHigh - 10, for: .horizontal)
            share.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            bar.heightAnchor.constraint(equalToConstant: 4).isActive = true
            let line = LedgerUI.stack([title, share, amount], axis: .horizontal, spacing: LedgerSpace.small, alignment: .firstBaseline)
            pin(LedgerUI.stack([line, bar], spacing: 6), .zero)
            // A long figure gives way until the title has as much room.
            share.setContentCompressionResistancePriority(.required, for: .horizontal)
            title.widthAnchor.constraint(greaterThanOrEqualTo: amount.widthAnchor).isActive = true
            isAccessibilityElement = true
            accessibilityTraits = .staticText
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            LedgerUI.set(share, content.share, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            content.amount.show(in: amount)
            bar.part = content.part
            accessibilityLabel = LedgerUI.spoken([content.title, content.share, content.amount.spoken])
        }
    }
}

@MainActor
private final class LedgerUIEventShareBar: UIView {
    var part = 0.0 { didSet { setNeedsLayout() } }
    private let rest = LedgerUIWell(color: .ledgerThemed(.rule), radius: nil)
    private let full = LedgerUIWell(color: .ledgerThemed(.ink), radius: nil)

    init() {
        super.init(frame: .zero)
        addSubview(rest)
        addSubview(full)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        rest.frame = bounds
        full.frame = CGRect(x: 0, y: 0, width: max(4, bounds.width * CGFloat(part)), height: bounds.height)
    }
}

/// One day of the diary: its number and date beside a rail, then what it
/// cost, its transactions and its documents.
struct LedgerUIEventDay: LedgerUIFormContent {
    struct Row: Equatable {
        var id: String
        var title: String
        var detail: String
        var amount: LedgerUIEventFigure
        var tap: LedgerUIFormAction<Void>
    }

    var title: String
    var detail: String?
    var spend: LedgerUIEventMoney?
    var rows: [Row]
    var enabled: Bool
    var documents: [LedgerDocument]
    var large: Bool
    /// A document's row, still SwiftUI's.
    var host: LedgerUIEventDocumentHost

    func makeContentView() -> any UIView & UIContentView { DayView(self) }

    private final class DayView: LedgerUIFormContentView<LedgerUIEventDay> {
        private let title = UILabel()
        private let detail = UILabel()
        private let column = UIStackView()
        private var presses: [LedgerUIPressable] = []

        override func build() {
            for label in [title, detail] {
                label.numberOfLines = content.large ? 0 : 2
                label.adjustsFontSizeToFitWidth = !content.large
                label.minimumScaleFactor = 0.8
            }
            let lead = LedgerUI.stack([title, detail], spacing: 2)
            lead.isAccessibilityElement = true
            lead.accessibilityTraits = .header
            column.axis = .vertical
            let insets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: LedgerSpace.page, trailing: 0)
            guard !content.large else {
                pin(LedgerUI.stack([lead, column], spacing: LedgerSpace.small), insets)
                return
            }
            let rail = UIView()
            rail.backgroundColor = .ledgerThemed(.rule)
            let body = LedgerUI.stack([rail, column], axis: .horizontal, spacing: LedgerSpace.card - 1)
            rail.widthAnchor.constraint(equalToConstant: 1).isActive = true
            lead.widthAnchor.constraint(equalToConstant: LedgerTextSizeOverride.scaledValue(56, style: .body)).isActive = true
            pin(LedgerUI.stack([lead, body], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .top), insets)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits, color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail ?? "", font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            detail.isHidden = content.detail == nil
            title.superview?.accessibilityLabel = LedgerUI.spoken([content.title, content.detail ?? ""])
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            if let spend = content.spend {
                let label = LedgerUIEventMoney.label()
                label.attributedText = spend.text(size: LedgerType.note, token: .meta)
                label.accessibilityLabel = spend.spoken
                label.textAlignment = .right
                column.addArrangedSubview(label)
                column.setCustomSpacing(2, after: label)
            }
            presses = content.rows.indices.map { index in
                let press = row(content.rows[index])
                press.onTap = { [weak self] in
                    guard let self, content.rows.indices.contains(index) else { return }
                    content.rows[index].tap.run(())
                }
                column.addArrangedSubview(press)
                return press
            }
            guard !content.documents.isEmpty else { return }
            let papers = LedgerUI.stack(content.documents.map { [host = content.host] document in
                let view = UIHostingConfiguration { host.make(document) }.margins(.all, 0).makeContentView()
                view.backgroundColor = .clear
                return view
            }, spacing: 6)
            if let last = column.arrangedSubviews.last { column.setCustomSpacing(LedgerSpace.small, after: last) }
            let foot = column.arrangedSubviews.isEmpty
                ? LedgerUI.padded(papers, UIEdgeInsets(top: LedgerSpace.small, left: 0, bottom: 0, right: 0)) : papers
            column.addArrangedSubview(foot)
        }

        private func row(_ row: Row) -> LedgerUIPressable {
            let lines = content.large ? 0 : 1
            let title = LedgerUI.label(row.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: lines)
            let detail = LedgerUI.label(row.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: lines)
            for label in [title, detail] {
                label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let amount = LedgerUIEventMoney.label()
            row.amount.show(in: amount)
            let words = LedgerUI.stack([title, detail], spacing: 2)
            let line = content.large
                ? LedgerUI.stack([words, amount], spacing: 4, alignment: .leading)
                : LedgerUI.stack([words, amount], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            let press = LedgerUIPressable()
            press.radius = LedgerRound.inset
            line.isUserInteractionEnabled = false
            line.translatesAutoresizingMaskIntoConstraints = false
            press.addSubview(line)
            let shrink = press.heightAnchor.constraint(equalToConstant: 50)
            shrink.priority = .defaultLow
            NSLayoutConstraint.activate([
                press.heightAnchor.constraint(greaterThanOrEqualToConstant: 50), shrink,
                line.leadingAnchor.constraint(equalTo: press.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: press.trailingAnchor),
                line.centerYAnchor.constraint(equalTo: press.centerYAnchor),
                line.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor, constant: 9),
            ])
            press.words = [title, detail]
            press.isEnabled = content.enabled
            press.accessibilityIdentifier = "event-report-row-" + row.id
            press.accessibilityLabel = LedgerUI.spoken([row.title, row.detail, row.amount.spoken])
            return press
        }
    }
}

/// Makes a document's row. It keeps up with the session by itself, so one
/// made before is as good as a new one.
struct LedgerUIEventDocumentHost: Equatable {
    var make: @MainActor (LedgerDocument) -> AnyView

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

/// To the page of rows before and after.
struct LedgerUIEventPager: LedgerUIFormContent {
    var page: Int
    var hasLast: Bool
    var hasNext: Bool
    /// To the page before (-1) or after (1).
    var turn: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { PagerView(self) }

    private final class PagerView: LedgerUIFormContentView<LedgerUIEventPager> {
        private let last = UIButton(type: .system)
        private let later = UIButton(type: .system)
        private let page = UILabel()

        override func build() {
            page.textAlignment = .center
            page.accessibilityIdentifier = "event-report-page"
            last.setTitle(String(localized: "上一页"), for: .normal)
            later.setTitle(String(localized: "下一页"), for: .normal)
            for button in [last, later] {
                button.setTitleColor(.ledgerThemed(.fill), for: .normal)
                button.setTitleColor(.tertiaryLabel, for: .disabled)
            }
            last.addAction(UIAction { [weak self] _ in self?.content.turn.run(-1) }, for: .touchUpInside)
            later.addAction(UIAction { [weak self] _ in self?.content.turn.run(1) }, for: .touchUpInside)
            let line = LedgerUI.stack([last, page, later], axis: .horizontal, alignment: .center)
            line.distribution = .equalSpacing
            pin(line, .zero, least: 44)
        }

        override func fill() {
            for button in [last, later] { button.titleLabel?.font = LedgerUI.font(LedgerType.note) }
            last.isEnabled = content.hasLast
            later.isEnabled = content.hasNext
            LedgerUI.set(page, String(localized: "第 \(content.page) 页"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        }
    }
}
#endif
