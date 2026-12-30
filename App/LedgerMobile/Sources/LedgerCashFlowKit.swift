#if os(iOS)
import Combine
import UIKit

// What the 现金流 page shows around its bars, in UIKit: the day in the middle,
// what its month comes to, and the days with something on them. Each is a
// content of a card page that listens to the cursor by itself: the page is
// not drawn again as the days slide by.

/// The day in the middle: what is left, and what comes in and goes out on it.
/// Its height is the same for every day.
struct LedgerUICashFlowHero: LedgerUIFormContent {
    var screen: LedgerCashFlowScreen
    var visible: Bool
    var large: Bool
    var cursor: LedgerCashFlowCursor

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.screen === rhs.screen && lhs.visible == rhs.visible && lhs.large == rhs.large && lhs.cursor === rhs.cursor
    }

    func makeContentView() -> any UIView & UIContentView { HeroView(self) }

    private final class HeroView: LedgerUIFormContentView<LedgerUICashFlowHero> {
        private let title = UILabel()
        private let figure = LedgerUIRollingLabel()
        private let note = UILabel()
        private let dot = LedgerUIWell(color: .ledgerThemed(.income), radius: 3.5)
        private let words = UIView()
        private let jump = LedgerUIEntryControl()
        private let way = UILabel()
        private var leasts: [NSLayoutConstraint] = []
        private var watching: AnyCancellable?

        override func build() {
            // Digits that roll away stay clear of the day's title.
            figure.clipsToBounds = true
            for label in [title, note] { label.numberOfLines = content.large ? 2 : 1 }
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            way.numberOfLines = 1
            way.setContentCompressionResistancePriority(.required, for: .horizontal)
            jump.hold(way, NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: 0), centered: true)
            jump.accessibilityIdentifier = "cash-flow-jump"
            jump.tap = { [weak self] in self?.leap() }
            words.isAccessibilityElement = true
            words.accessibilityTraits = .staticText
            words.accessibilityIdentifier = "cash-flow-hero"
            for view in [figure, dot, note] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                words.addSubview(view)
            }
            let head = UIView()
            title.translatesAutoresizingMaskIntoConstraints = false
            head.addSubview(title)
            pin(LedgerUI.stack([head, words], spacing: 2), NSDirectionalEdgeInsets(top: LedgerSpace.small, leading: 0, bottom: 0, trailing: 0))
            jump.translatesAutoresizingMaskIntoConstraints = false
            addSubview(jump)
            // Room for all the lines there may be; fewer of them stand at the top.
            leasts = [(head, title), (words, note)].map { $0.bottomAnchor.constraint(equalTo: $1.topAnchor) }
            for least in leasts { least.priority = .defaultHigh }
            NSLayoutConstraint.activate(leasts + [
                title.leadingAnchor.constraint(equalTo: head.leadingAnchor),
                title.topAnchor.constraint(equalTo: head.topAnchor),
                title.bottomAnchor.constraint(lessThanOrEqualTo: head.bottomAnchor),
                title.trailingAnchor.constraint(lessThanOrEqualTo: jump.leadingAnchor),
                figure.leadingAnchor.constraint(equalTo: words.leadingAnchor),
                figure.trailingAnchor.constraint(equalTo: words.trailingAnchor),
                figure.topAnchor.constraint(equalTo: words.topAnchor),
                note.topAnchor.constraint(equalTo: figure.bottomAnchor, constant: 2),
                note.bottomAnchor.constraint(lessThanOrEqualTo: words.bottomAnchor),
                note.trailingAnchor.constraint(equalTo: words.trailingAnchor),
                note.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6),
                dot.leadingAnchor.constraint(equalTo: words.leadingAnchor),
                dot.widthAnchor.constraint(equalToConstant: 7),
                dot.heightAnchor.constraint(equalToConstant: 7),
                dot.bottomAnchor.constraint(equalTo: note.firstBaselineAnchor),
                jump.trailingAnchor.constraint(equalTo: trailingAnchor),
                jump.heightAnchor.constraint(equalToConstant: 44),
                way.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            ])
        }

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard let next = configuration as? LedgerUICashFlowHero else { return false }
            return next.large == content.large && next.cursor === content.cursor
        }

        override func fill() {
            let line = LedgerUI.font(LedgerType.note).lineHeight
            for least in leasts { least.constant = LedgerUI.pixels(line * (content.large ? 2 : 1)) }
            show(content.cursor.day, rolls: false)
            // Once: the first value is the one just shown.
            if watching == nil { watching = content.cursor.$day.dropFirst().sink { [weak self] day in self?.show(day, rolls: true) } }
        }

        override func layoutSubviews() {
            if bounds.width > 0, let shown = figure.attributedText, shown.length > 0 {
                let font = figureFont(shown.string)
                if (shown.attribute(.font, at: 0, effectiveRange: nil) as? UIFont) != font {
                    let next = NSMutableAttributedString(attributedString: shown)
                    next.addAttribute(.font, value: font, range: NSRange(location: 0, length: next.length))
                    figure.settle(on: next)
                }
            }
            super.layoutSubviews()
        }

        private func figureFont(_ text: String) -> UIFont {
            LedgerUI.fitted(text, LedgerUI.font(LedgerType.entry, .medium).ledgerMonospacedDigits, width: bounds.width, least: 0.5)
        }

        private func leap() {
            let lowest = content.screen.lowest.offset
            content.cursor.go(content.cursor.day == lowest ? 0 : lowest)
        }

        private func show(_ offset: Int, rolls: Bool) {
            let screen = content.screen, day = screen.day(offset), isShort = day.balance < screen.forecast.floor
            let small = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
            let heading = LedgerCashFlowText.title(day, in: screen)
            let text = LedgerCashFlowText.figure(day.balance, currency: screen.report.currency, visible: content.visible)
            let detail = LedgerCashFlowText.note(day, in: screen, visible: content.visible)
            LedgerUI.set(title, heading, font: small, color: .ledgerThemed(.meta))
            LedgerUI.set(note, detail, font: small, color: .ledgerThemed(.secondary))
            for label in [title, note] { label.lineBreakMode = .byTruncatingTail }
            dot.backgroundColor = .ledgerThemed(isShort ? .expense : .income)
            let next = NSAttributedString(string: text, attributes: [
                .font: figureFont(text), .foregroundColor: UIColor.ledgerThemed(isShort ? .expense : .ink),
            ])
            // In a fling the digits only change: rolls would pile up.
            if rolls, content.cursor.isSlow {
                figure.roll(to: next)
                figure.layoutIfNeeded()
                figure.play()
            } else {
                figure.settle(on: next)
            }
            words.accessibilityLabel = LedgerUI.spoken([text, detail])

            let lowest = screen.lowest.offset, isThere = offset == lowest
            let word = isThere || lowest == 0 ? String(localized: "回到今天") : String(localized: "看最低点")
            jump.isHidden = lowest == 0 && isThere
            LedgerUI.set(way, word, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            jump.accessibilityLabel = word
        }
    }
}

// MARK: - Month

/// What the month in the middle comes to, and the way to the ones beside it.
struct LedgerUICashFlowMonth: LedgerUIFormContent {
    var screen: LedgerCashFlowScreen
    var visible: Bool
    var cursor: LedgerCashFlowCursor

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.screen === rhs.screen && lhs.visible == rhs.visible && lhs.cursor === rhs.cursor }

    func makeContentView() -> any UIView & UIContentView { MonthView(self) }

    private final class MonthView: LedgerUIFormContentView<LedgerUICashFlowMonth> {
        private let name = UILabel()
        private let left = UILabel()
        private let last = MonthView.button("chevron.left", String(localized: "上个月"))
        private let later = MonthView.button("chevron.right", String(localized: "下个月"))
        private let sums = (0..<3).map { _ in Sum() }
        private let shares = Shares()
        private var index = 0
        private var watching: AnyCancellable?

        private static func button(_ symbol: String, _ label: String) -> UIButton {
            let button = UIButton(type: .custom)
            button.setImage(LedgerAgentRowType.symbol(symbol, size: 13, weight: .medium)?.withRenderingMode(.alwaysTemplate), for: .normal)
            button.tintColor = .ledgerThemed(.meta)
            button.accessibilityLabel = label
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            return button
        }

        override func build() {
            let card = LedgerAgentCardSurface()
            card.accessibilityIdentifier = "cash-flow-month"
            name.textAlignment = .center
            name.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
            name.setContentCompressionResistancePriority(.required, for: .horizontal)
            left.adjustsFontSizeToFitWidth = true
            left.minimumScaleFactor = 0.8
            left.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let space = LedgerUI.spacer()
            space.widthAnchor.constraint(greaterThanOrEqualToConstant: LedgerSpace.small).isActive = true
            let head = LedgerUI.stack([last, name, later, space, left], axis: .horizontal, alignment: .center)
            let row = LedgerUI.stack(sums, axis: .horizontal, spacing: LedgerSpace.small, alignment: .top)
            row.distribution = .fillEqually
            shares.heightAnchor.constraint(equalToConstant: 8).isActive = true
            let body = LedgerUI.stack([row, shares], spacing: LedgerSpace.medium)
            for view in [head, body] {
                view.translatesAutoresizingMaskIntoConstraints = false
                card.addSubview(view)
            }
            NSLayoutConstraint.activate([
                head.topAnchor.constraint(equalTo: card.topAnchor),
                head.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                head.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -LedgerSpace.card),
                body.topAnchor.constraint(equalTo: head.bottomAnchor),
                body.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: LedgerSpace.card),
                body.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -LedgerSpace.card),
                body.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -LedgerSpace.card),
            ])
            pin(card, .zero)
            last.addAction(UIAction { [weak self] _ in self?.step(-1) }, for: .touchUpInside)
            later.addAction(UIAction { [weak self] _ in self?.step(1) }, for: .touchUpInside)
        }

        override func fill() {
            show(content.cursor.month.index, animated: false)
            if watching == nil { watching = content.cursor.month.$index.dropFirst().sink { [weak self] in self?.show($0, animated: true) } }
        }

        private func step(_ way: Int) {
            let months = content.screen.months
            guard months.indices.contains(index + way) else { return }
            LedgerFeedback.selection()
            content.cursor.go(months[index + way].days.lowerBound)
        }

        private func show(_ next: Int?, animated: Bool) {
            let screen = content.screen, currency = screen.report.currency
            index = min(next ?? screen.month(of: 0), screen.months.count - 1)
            let shown = screen.months[index]
            LedgerUI.set(name, LedgerCashFlowText.month(shown.id + "-01", withYear: true), font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            name.textAlignment = .center
            let rest = LedgerCashFlowText.figure(shown.left, currency: currency, visible: content.visible)
            LedgerUI.set(left, shown.days.upperBound > 0 ? String(localized: "月底预计剩 \(rest)") : String(localized: "月底剩 \(rest)"),
                         font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            for (button, way) in [(last, -1), (later, 1)] {
                let isThere = screen.months.indices.contains(index + way)
                button.isEnabled = isThere
                button.alpha = isThere ? 1 : 0.15
            }
            let values: [(String, Int, LedgerThemeToken)] = [
                (String(localized: "进来"), shown.income, .income),
                (String(localized: "固定要付"), -shown.fixed, .ink),
                (String(localized: "日常花销"), -shown.spending, .ink),
            ]
            for (sum, value) in zip(sums, values) {
                sum.show(value.0, LedgerCashFlowText.signed(value.1, currency: currency, visible: content.visible), value.2)
            }
            shares.show([shown.income, shown.fixed, max(0, shown.spending)], animated: animated)
        }
    }

    private final class Sum: UIView {
        private let title = UILabel()
        private let figure = UILabel()
        private var fonts: [UIFont] = []

        init() {
            super.init(frame: .zero)
            let column = LedgerUI.stack([title, figure], spacing: 2)
            column.translatesAutoresizingMaskIntoConstraints = false
            addSubview(column)
            NSLayoutConstraint.activate([
                column.leadingAnchor.constraint(equalTo: leadingAnchor),
                column.trailingAnchor.constraint(equalTo: trailingAnchor),
                column.topAnchor.constraint(equalTo: topAnchor),
                column.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            isAccessibilityElement = true
            accessibilityTraits = .staticText
        }

        required init?(coder: NSCoder) { nil }

        func show(_ words: String, _ amount: String, _ token: LedgerThemeToken) {
            fonts = [LedgerUI.font(LedgerType.note), LedgerUI.font(LedgerType.title, .medium).ledgerMonospacedDigits]
            LedgerUI.set(title, words, font: fonts[0], color: .ledgerThemed(.meta))
            LedgerUI.set(figure, amount, font: fonts[1], color: .ledgerThemed(token))
            accessibilityLabel = LedgerUI.spoken([words, amount])
            setNeedsLayout()
        }

        /// By hand: a label that shrinks itself keeps the height of the large one.
        override func layoutSubviews() {
            if bounds.width > 0 {
                for (label, font) in zip([title, figure], fonts) {
                    let next = LedgerUI.fitted(label.text ?? "", font, width: bounds.width, least: 0.6)
                    if label.font != next { label.font = next }
                }
            }
            super.layoutSubviews()
        }
    }

    /// Sums side by side, as long as they are large.
    private final class Shares: UIView {
        private var amounts = [0, 0, 0]
        private let bars = [LedgerThemeToken.income, .fill, .edge].map { LedgerUIWell(color: .ledgerThemed($0), radius: nil) }

        init() {
            super.init(frame: .zero)
            accessibilityElementsHidden = true
            for bar in bars { addSubview(bar) }
        }

        required init?(coder: NSCoder) { nil }

        func show(_ next: [Int], animated: Bool) {
            guard next != amounts else { return }
            amounts = next
            guard animated, window != nil, !UIAccessibility.isReduceMotionEnabled else { return place() }
            UIView.animate(springDuration: 0.32, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { self.place() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            place()
        }

        private func place() {
            let total = CGFloat(max(1, amounts.reduce(0, +)))
            var x: CGFloat = 0
            for (bar, amount) in zip(bars, amounts) {
                let wide = max(0, (bounds.width - 6) * CGFloat(amount) / total)
                bar.frame = CGRect(x: x, y: 0, width: wide, height: bounds.height)
                x += wide + 3
            }
        }
    }
}

// MARK: - Days

/// The days of the month with something on them, and what is left after each.
struct LedgerUICashFlowDays: LedgerUIFormContent {
    var screen: LedgerCashFlowScreen
    var visible: Bool
    var editable: Bool
    var cursor: LedgerCashFlowCursor
    /// Something the user planned; the others are looked at on the bars.
    var edit: LedgerUIFormAction<LedgerCashFlowItem>

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.screen === rhs.screen && lhs.visible == rhs.visible && lhs.editable == rhs.editable && lhs.cursor === rhs.cursor
    }

    func makeContentView() -> any UIView & UIContentView { DaysView(self) }

    private final class DaysView: LedgerUIFormContentView<LedgerUICashFlowDays> {
        private let days = UIStackView()
        private var marks: [Mark] = []
        private var watching: Set<AnyCancellable> = []

        override func build() {
            days.axis = .vertical
            pin(days, .zero)
        }

        override func fill() {
            show(content.cursor.month.index)
            guard watching.isEmpty else { return }
            content.cursor.month.$index.dropFirst().sink { [weak self] in self?.show($0) }.store(in: &watching)
            content.cursor.$day.dropFirst().sink { [weak self] in self?.pick($0) }.store(in: &watching)
        }

        private func pick(_ day: Int) { for mark in marks { mark.pick(mark.offset == day) } }

        private func show(_ index: Int?) {
            let screen = content.screen
            let shown = screen.months[min(index ?? screen.month(of: 0), screen.months.count - 1)]
            for old in days.arrangedSubviews { old.removeFromSuperview() }
            marks = []
            if shown.groups.isEmpty {
                let words = shown.days.upperBound > 0 ? String(localized: "这个月还没有能预计的进出，只算了日常花销。记下周期账单，或者点右上角加一笔。")
                    : String(localized: "这个月只有日常花销。")
                days.addArrangedSubview(LedgerUI.label(words, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.secondary)))
            }
            for (index, group) in shown.groups.enumerated() { days.addArrangedSubview(day(group, isFirst: index == 0)) }
            pick(content.cursor.day)
        }

        private func day(_ group: LedgerCashFlowGroup, isFirst: Bool) -> UIView {
            let isShort = group.day.balance < content.screen.forecast.floor
            let mark = Mark(group.day, isShort: isShort)
            marks.append(mark)
            let balance = LedgerCashFlowText.figure(group.day.balance, currency: content.screen.report.currency, visible: content.visible)
            let rest = LedgerUI.label(String(localized: "余 \(balance)"), font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits,
                                      color: .ledgerThemed(isShort ? .expense : .meta), lines: 1)
            rest.textAlignment = .right
            let rows = LedgerUI.stack(group.items.map { row($0, group) } + [rest])
            let box = UIView()
            for view in [mark, rows] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                box.addSubview(view)
            }
            NSLayoutConstraint.activate([
                mark.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: -6),
                mark.topAnchor.constraint(equalTo: box.topAnchor, constant: LedgerSpace.medium),
                mark.bottomAnchor.constraint(lessThanOrEqualTo: box.bottomAnchor),
                rows.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 52),
                rows.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                rows.topAnchor.constraint(equalTo: box.topAnchor),
                rows.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -LedgerSpace.medium),
            ])
            guard !isFirst else { return box }
            let rule = UIView()
            rule.backgroundColor = .ledgerThemed(.rule)
            rule.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(rule)
            NSLayoutConstraint.activate([
                rule.leadingAnchor.constraint(equalTo: rows.leadingAnchor),
                rule.trailingAnchor.constraint(equalTo: rows.trailingAnchor),
                rule.topAnchor.constraint(equalTo: box.topAnchor),
                rule.heightAnchor.constraint(equalToConstant: 0.5),
            ])
            return box
        }

        private func row(_ item: LedgerCashFlowItem, _ group: LedgerCashFlowGroup) -> UIView {
            let edits = content.editable && item.source == .planned
            let source = LedgerCashFlowText.source(item)
            let figure = LedgerCashFlowText.signed(item.amount, currency: content.screen.report.currency, visible: content.visible)
            let name = LedgerUI.label(item.name, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: 2)
            let detail = LedgerUI.label(source, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 2)
            for label in [name, detail] {
                label.lineBreakMode = .byTruncatingTail
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let amount = LedgerUI.label(figure, font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits,
                                        color: .ledgerThemed(item.amount > 0 ? .income : .ink), lines: 1)
            amount.setContentHuggingPriority(.required, for: .horizontal)
            amount.setContentCompressionResistancePriority(.required, for: .horizontal)
            let line = LedgerUI.stack([LedgerUIIconWell(LedgerCashFlowText.icon(item)), LedgerUI.stack([name, detail], spacing: 2), amount],
                                      axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            line.setCustomSpacing(LedgerSpace.medium * 2 + LedgerSpace.small, after: line.arrangedSubviews[1])
            line.isUserInteractionEnabled = false
            line.translatesAutoresizingMaskIntoConstraints = false
            let press = LedgerUIPressable()
            press.radius = LedgerRound.inset
            press.addSubview(line)
            let low = press.heightAnchor.constraint(equalToConstant: 54)
            low.priority = .defaultLow
            NSLayoutConstraint.activate([
                low,
                press.heightAnchor.constraint(greaterThanOrEqualToConstant: 54),
                line.leadingAnchor.constraint(equalTo: press.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: press.trailingAnchor),
                line.centerYAnchor.constraint(equalTo: press.centerYAnchor),
                line.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor),
            ])
            press.onTap = { [weak self] in
                guard let self else { return }
                if edits { content.edit.run(item) } else { look(at: group.day.offset) }
            }
            press.words = [name, detail, amount]
            press.accessibilityLabel = LedgerUI.spoken([item.name, source, figure])
            press.accessibilityHint = edits ? String(localized: "编辑这一笔") : String(localized: "在走势上看这一天")
            press.accessibilityIdentifier = edits ? "cash-flow-planned-row" : "cash-flow-row"
            return press
        }

        /// Slides the bars to the day, and the page up to them.
        private func look(at day: Int) {
            content.cursor.go(day)
            var above = superview
            while let view = above, !(view is UIScrollView) { above = view.superview }
            guard let scroll = above as? UIScrollView else { return }
            scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    /// The date beside a day's rows, on a disc while it is the one in the middle.
    private final class Mark: UIView {
        let offset: Int
        private let isShort: Bool
        private let date: String
        private let number = UILabel()
        private let disc = LedgerUIWell(color: .clear, radius: 16)
        private var picked: Bool?

        init(_ day: LedgerCashFlowForecast.Day, isShort: Bool) {
            offset = day.offset
            self.isShort = isShort
            date = LedgerCashFlowText.dayOfMonth(day.date)
            super.init(frame: .zero)
            let weekday = LedgerEventText.weekday(day.date)
            let week = LedgerUI.label(weekday, font: LedgerUI.font(LedgerType.tiny), color: .ledgerThemed(.meta), lines: 1)
            week.adjustsFontSizeToFitWidth = true
            week.minimumScaleFactor = 0.5
            week.baselineAdjustment = .alignCenters
            week.textAlignment = .center
            for view in [disc, number, week] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            NSLayoutConstraint.activate([
                widthAnchor.constraint(equalToConstant: 32),
                disc.topAnchor.constraint(equalTo: topAnchor),
                disc.leadingAnchor.constraint(equalTo: leadingAnchor),
                disc.widthAnchor.constraint(equalToConstant: 32),
                disc.heightAnchor.constraint(equalToConstant: 32),
                number.leadingAnchor.constraint(equalTo: leadingAnchor),
                number.trailingAnchor.constraint(equalTo: trailingAnchor),
                number.centerYAnchor.constraint(equalTo: disc.centerYAnchor),
                week.topAnchor.constraint(equalTo: disc.bottomAnchor, constant: 2),
                week.leadingAnchor.constraint(equalTo: leadingAnchor),
                week.trailingAnchor.constraint(equalTo: trailingAnchor),
                week.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityLabel = LedgerUI.spoken([date, weekday])
        }

        required init?(coder: NSCoder) { nil }

        func pick(_ next: Bool) {
            guard next != picked else { return }
            picked = next
            // No larger than the disc, either way.
            let font = LedgerUI.font(LedgerType.title, .medium).ledgerMonospacedDigits
            LedgerUI.set(number, date, font: LedgerUI.fitted(date, font, width: 32, least: 0.5, height: 32),
                         color: .ledgerThemed(next ? .onFill : isShort ? .expense : .ink))
            number.textAlignment = .center
            disc.backgroundColor = next ? .ledgerThemed(isShort ? .expense : .fill) : .clear
        }
    }
}
#endif
