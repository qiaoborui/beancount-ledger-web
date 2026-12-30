#if os(iOS)
import UIKit

// What the 预算 pages show, in UIKit: the budget put first and the others on
// tiles, and on a budget's own page what is left, its last periods and its
// transactions. Contents of a card page or of a list of contents.

/// `LedgerBudgetBar`: spent of the budget, and the mark at today.
struct LedgerUIBudgetProgress: Equatable {
    var ratio: Double
    var mark: Double?
    var over: Bool
    var visible: Bool

    init(_ entry: LedgerBudgetEntry, visible: Bool) {
        ratio = entry.line.ratio
        mark = entry.mark
        over = entry.line.isOver
        self.visible = visible
    }
}

@MainActor
final class LedgerUIBudgetBar: UIView {
    private let thick: CGFloat
    private var progress: LedgerUIBudgetProgress?
    private let rest = LedgerUIWell(color: .ledgerThemed(.ruleStrong), radius: nil)
    private let spent = LedgerUIWell(color: .ledgerThemed(.chartAccent), radius: nil)
    private let day = LedgerUIWell(color: .ledgerThemed(.ink), radius: nil)

    init(height: CGFloat) {
        thick = height
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        for view in [rest, spent, day] { addSubview(view) }
        heightAnchor.constraint(equalToConstant: height + 8).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ next: LedgerUIBudgetProgress) {
        guard next != progress else { return }
        progress = next
        spent.backgroundColor = .ledgerThemed(next.over ? .expense : .chartAccent)
        day.isHidden = next.mark == nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let wide = bounds.width
        let part = progress.map { $0.visible ? CGFloat(max(0, min(1, $0.ratio))) : 0 } ?? 0
        rest.frame = CGRect(x: 0, y: 4, width: wide, height: thick)
        spent.frame = CGRect(x: 0, y: 4, width: wide * part, height: thick)
        if let mark = progress?.mark {
            day.frame = CGRect(x: min(wide * CGFloat(mark), wide - 2), y: 0, width: 2, height: thick + 8)
        }
    }
}

// MARK: - The page's cards

/// The budget put first.
struct LedgerUIBudgetLead: LedgerUIFormContent {
    var id: String
    var symbol: String
    var title: String
    var when: String
    /// 剩 or 超, and how much.
    var word: String
    var figure: String
    var note: String?
    var used: String
    var total: String
    var progress: LedgerUIBudgetProgress
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { LeadView(self) }

    private final class LeadView: LedgerUIFormContentView<LedgerUIBudgetLead> {
        private let press = LedgerUIPressable()
        private let symbol = UIImageView()
        private let title = UILabel()
        private let when = UILabel()
        private let word = UILabel()
        private let figure = UILabel()
        private let note = UILabel()
        private let used = UILabel()
        private let total = UILabel()
        private let bar = LedgerUIBudgetBar(height: 6)
        private lazy var whenMost = when.widthAnchor.constraint(lessThanOrEqualToConstant: 0)
        private lazy var noteMost = note.widthAnchor.constraint(lessThanOrEqualToConstant: 0)

        override func build() {
            let card = LedgerAgentCardSurface()
            press.pressedFill = .clear
            press.hold(card)
            press.onTap = { [weak self] in self?.content.tap.run(()) }
            symbol.contentMode = .center
            symbol.tintColor = .ledgerThemed(.ink)
            symbol.widthAnchor.constraint(equalToConstant: 24).isActive = true
            for label in [when, note] { label.textAlignment = .right }
            for label in [title, figure] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            word.setContentCompressionResistancePriority(.required, for: .horizontal)
            let head = LedgerUI.stack([symbol, title, Self.space(), when], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
            let amount = LedgerUI.stack([word, figure, Self.space(), note], axis: .horizontal, spacing: 6, alignment: .firstBaseline)
            let foot = LedgerUI.stack([used, Self.space(), total], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
            let column = LedgerUI.stack([head, amount, bar, foot], spacing: LedgerSpace.medium)
            column.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(column)
            NSLayoutConstraint.activate([
                column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: LedgerSpace.card),
                column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -LedgerSpace.card),
                column.topAnchor.constraint(equalTo: card.topAnchor, constant: LedgerSpace.card),
                column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -LedgerSpace.card),
                whenMost, noteMost,
            ])
            pin(press, .zero)
        }

        /// What stands at the end of a line leaves the words before it half of
        /// the line, or what they need.
        override func layoutSubviews() {
            let wide = bounds.width - 2 * LedgerSpace.card
            // Two points more than measured, or the last letter is cut.
            func most(beside needs: CGFloat, of room: CGFloat) -> CGFloat { max(room / 2, room - ceil(needs) - 2) }
            let head = most(beside: title.intrinsicContentSize.width, of: max(0, wide - 24 - 4 * LedgerSpace.small))
            let room = max(0, wide - ceil(word.intrinsicContentSize.width) - 18 - LedgerSpace.small)
            let whole = LedgerUI.font(LedgerType.hero, .medium).ledgerMonospacedDigits
            let needs = (content.figure as NSString).size(withAttributes: [.font: whole]).width
            let amount = most(beside: needs, of: room)
            // By hand: a label that shrinks itself stands off its baseline.
            let given = note.isHidden ? room + LedgerSpace.small : most(beside: note.intrinsicContentSize.width, of: room)
            let scale = needs > 0 ? min(1, max(0.5, given / (ceil(needs) + 2))) : 1
            if bounds.width > 0, abs(figure.font.pointSize - whole.pointSize * scale) > 0.1 { figure.font = whole.withSize(whole.pointSize * scale) }
            if whenMost.constant != head { whenMost.constant = head }
            if noteMost.constant != amount { noteMost.constant = amount }
            super.layoutSubviews()
        }

        private static func space() -> UIView {
            let space = LedgerUI.spacer()
            space.widthAnchor.constraint(greaterThanOrEqualToConstant: LedgerSpace.small).isActive = true
            return space
        }

        override func fill() {
            let small = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
            let token: LedgerThemeToken = content.progress.over ? .expense : .ink
            symbol.image = LedgerAgentRowType.symbol(content.symbol, size: 17, weight: .regular)
            for label in [title, when, word, figure, note] { label.numberOfLines = 1 }
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(when, content.when, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(word, content.word, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(token))
            LedgerUI.set(figure, content.figure, font: LedgerUI.font(LedgerType.hero, .medium).ledgerMonospacedDigits, color: .ledgerThemed(token))
            LedgerUI.set(note, content.note ?? "", font: small, color: .ledgerThemed(.meta))
            note.isHidden = content.note == nil
            LedgerUI.set(used, content.used, font: small, color: .ledgerThemed(.meta))
            LedgerUI.set(total, content.total, font: small, color: .ledgerThemed(.meta))
            bar.show(content.progress)
            press.accessibilityIdentifier = "budget-row-" + content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.when, content.word + content.figure, content.note ?? "",
                                                        content.used, content.total])
            press.words = [title, when, word, figure, note, used, total]
        }
    }
}

/// The other budgets, two to a row, and at the end a tile to add one.
struct LedgerUIBudgetTiles: LedgerUIFormContent {
    struct Tile: Equatable {
        var id: String
        var symbol: String
        var title: String
        var period: String
        var word: String?
        var figure: String
        var note: String
        var progress: LedgerUIBudgetProgress
    }

    var tiles: [Tile]
    var large: Bool
    var open: LedgerUIFormAction<String>
    var add: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { TilesView(self) }

    private final class TilesView: LedgerUIFormContentView<LedgerUIBudgetTiles> {
        private let rows = UIStackView()

        override func build() {
            rows.axis = .vertical
            rows.spacing = LedgerSpace.small
            pin(rows, .zero)
        }

        override func fill() {
            for old in rows.arrangedSubviews { old.removeFromSuperview() }
            var views = content.tiles.map { tile -> UIView in
                LedgerUIBudgetTile(tile) { [weak self] in self?.content.open.run(tile.id) }
            }
            if content.add != nil { views.append(LedgerUIBudgetAddTile { [weak self] in self?.content.add?.run(()) }) }
            let across = content.large ? 1 : 2
            for start in stride(from: 0, to: views.count, by: across) {
                var line = Array(views[start..<min(start + across, views.count)])
                while line.count < across { line.append(UIView()) }
                let row = LedgerUI.stack(line, axis: .horizontal, spacing: LedgerSpace.small)
                row.distribution = .fillEqually
                rows.addArrangedSubview(row)
            }
        }
    }
}

@MainActor
private final class LedgerUIBudgetTile: UIView {
    static let least: CGFloat = 134

    init(_ tile: LedgerUIBudgetTiles.Tile, tap: @escaping () -> Void) {
        super.init(frame: .zero)
        let press = LedgerUIPressable()
        press.pressedFill = .clear
        press.onTap = tap
        let card = LedgerAgentCardSurface()
        press.hold(card)
        let token: LedgerThemeToken = tile.progress.over ? .expense : .ink
        let symbol = LedgerUI.symbol(tile.symbol, size: 15, color: .ledgerThemed(.ink))
        symbol.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let title = LedgerUI.label(tile.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: 1)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let period = LedgerUI.label(tile.period, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
        period.setContentCompressionResistancePriority(.required, for: .horizontal)
        let space = LedgerUI.spacer()
        space.widthAnchor.constraint(greaterThanOrEqualToConstant: 4).isActive = true
        let head = LedgerUI.stack([symbol, title, space, period], axis: .horizontal, spacing: 6, alignment: .center)

        let word = LedgerUI.label(tile.word ?? "", font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(token), lines: 1)
        word.isHidden = tile.word == nil
        word.setContentCompressionResistancePriority(.required, for: .horizontal)
        let figure = LedgerUI.label(tile.figure, font: LedgerUI.font(LedgerType.title, .medium).ledgerMonospacedDigits, color: .ledgerThemed(token), lines: 1)
        let note = LedgerUI.label(tile.note, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta), lines: 1)
        for (label, scale) in [(figure, 0.5), (note, 0.8)] {
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = scale
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let amount = LedgerUI.stack([word, figure, LedgerUI.spacer()], axis: .horizontal, alignment: .firstBaseline)
        amount.setCustomSpacing(4, after: word)
        let bar = LedgerUIBudgetBar(height: 4)
        bar.show(tile.progress)
        let foot = LedgerUI.stack([amount, note, bar], spacing: 4)
        foot.setCustomSpacing(10, after: note)
        for view in [head, foot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: LedgerSpace.card),
                view.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -LedgerSpace.card),
            ])
        }
        press.translatesAutoresizingMaskIntoConstraints = false
        addSubview(press)
        NSLayoutConstraint.activate([
            press.leadingAnchor.constraint(equalTo: leadingAnchor),
            press.trailingAnchor.constraint(equalTo: trailingAnchor),
            press.topAnchor.constraint(equalTo: topAnchor),
            press.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.least),
            head.topAnchor.constraint(equalTo: card.topAnchor, constant: LedgerSpace.card),
            foot.topAnchor.constraint(greaterThanOrEqualTo: head.bottomAnchor, constant: LedgerSpace.small + 8),
            foot.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -LedgerSpace.card),
        ])
        press.accessibilityIdentifier = "budget-row-" + tile.id
        press.accessibilityLabel = LedgerUI.spoken([tile.title, tile.period, (tile.word ?? "") + tile.figure, tile.note])
        press.words = [title, period, word, figure, note]
    }

    required init?(coder: NSCoder) { nil }
}

/// 新预算, on an outline as high as the least tile.
@MainActor
private final class LedgerUIBudgetAddTile: UIView {
    private let press = LedgerUIEntryControl()

    init(tap: @escaping () -> Void) {
        super.init(frame: .zero)
        press.tap = tap
        press.layer.cornerRadius = LedgerRound.card
        press.layer.cornerCurve = .continuous
        press.layer.borderWidth = 1
        let title = String(localized: "新预算")
        let label = LedgerUI.label(title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
        label.textAlignment = .center
        let words = LedgerUI.stack([LedgerUI.symbol("plus", size: 18, color: .ledgerThemed(.ink)), label], spacing: LedgerSpace.small, alignment: .center)
        press.hold(words, centered: true)
        press.accessibilityLabel = title
        press.accessibilityIdentifier = "budget-add-tile"
        press.translatesAutoresizingMaskIntoConstraints = false
        addSubview(press)
        let least = press.heightAnchor.constraint(equalToConstant: LedgerUIBudgetTile.least)
        least.priority = .defaultHigh
        NSLayoutConstraint.activate([
            least,
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: LedgerUIBudgetTile.least),
            press.leadingAnchor.constraint(equalTo: leadingAnchor),
            press.trailingAnchor.constraint(equalTo: trailingAnchor),
            press.centerYAnchor.constraint(equalTo: centerYAnchor),
            press.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
        ])
        outline()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIBudgetAddTile, _: UITraitCollection) in view.outline() }
    }

    required init?(coder: NSCoder) { nil }

    private func outline() { press.layer.borderColor = UIColor.ledgerThemed(.ruleStrong).resolvedColor(with: traitCollection).cgColor }
}

/// A heading of the page's own over a line or two about it.
struct LedgerUIBudgetIntro: LedgerUIFormContent, LedgerUIInsetContent {
    var title: String
    var detail: String
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { IntroView(self) }

    private final class IntroView: LedgerUIInsetContentView<LedgerUIBudgetIntro> {
        private let title = UILabel()
        private let detail = UILabel()

        override func build() {
            for label in [title, detail] { label.numberOfLines = 0 }
            pin(LedgerUI.stack([title, detail], spacing: 6), content.insets)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.title, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.secondary))
        }
    }
}

// MARK: - One budget

/// What is left of the period, and the bar under it.
struct LedgerUIBudgetHead: LedgerUIFormContent, LedgerUIInsetContent {
    var label: String
    var remaining: LedgerUIEventMoney
    var note: String
    var used: String
    var total: String
    var progress: LedgerUIBudgetProgress
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIInsetContentView<LedgerUIBudgetHead> {
        private let label = UILabel()
        private let money = LedgerUIEventMoney.label()
        private let note = UILabel()
        private let used = UILabel()
        private let total = UILabel()
        private let bar = LedgerUIBudgetBar(height: 8)
        private let words = UIView()

        override func build() {
            for line in [label, note] { line.numberOfLines = 0 }
            let column = LedgerUI.stack([label, money, note], spacing: 2, alignment: .leading)
            column.translatesAutoresizingMaskIntoConstraints = false
            words.addSubview(column)
            words.isAccessibilityElement = true
            words.accessibilityTraits = .staticText
            words.accessibilityIdentifier = "budget-remaining"
            NSLayoutConstraint.activate([
                column.leadingAnchor.constraint(equalTo: words.leadingAnchor),
                column.trailingAnchor.constraint(equalTo: words.trailingAnchor),
                column.topAnchor.constraint(equalTo: words.topAnchor),
                column.bottomAnchor.constraint(equalTo: words.bottomAnchor),
            ])
            let space = LedgerUI.spacer()
            space.widthAnchor.constraint(greaterThanOrEqualToConstant: LedgerSpace.small).isActive = true
            let foot = LedgerUI.stack([used, space, total], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
            let page = LedgerUI.stack([words, bar, foot])
            page.setCustomSpacing(LedgerSpace.card, after: words)
            page.setCustomSpacing(6, after: bar)
            pin(page, content.insets)
        }

        override func fill() {
            let small = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
            LedgerUI.set(label, content.label, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            money.attributedText = content.remaining.text(size: LedgerType.hero, token: content.progress.over ? .expense : .ink,
                                                          showsCurrency: true, currencyScale: 0.62)
            LedgerUI.set(note, content.note, font: small, color: .ledgerThemed(.meta))
            LedgerUI.set(used, content.used, font: small, color: .ledgerThemed(.meta))
            LedgerUI.set(total, content.total, font: small, color: .ledgerThemed(.meta))
            bar.show(content.progress)
            words.accessibilityLabel = LedgerUI.spoken([content.label, content.remaining.spoken, content.note])
        }
    }
}

/// Buttons side by side, as wide as each other.
struct LedgerUIBudgetButtons: LedgerUIFormContent, LedgerUIInsetContent {
    struct Button: Equatable {
        var id: String
        var title: String
    }

    var buttons: [Button]
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { ButtonsView(self) }

    private final class ButtonsView: LedgerUIInsetContentView<LedgerUIBudgetButtons> {
        private let row = UIStackView()

        override func build() {
            row.spacing = LedgerSpace.small
            row.distribution = .fillEqually
            pin(row, content.insets)
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            for button in content.buttons {
                let control = LedgerUIEntryControl()
                let ground = LedgerUIWell(color: LedgerUIPalette.surface, radius: nil)
                let label = LedgerUI.label(button.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: 1)
                label.textAlignment = .center
                label.adjustsFontSizeToFitWidth = true
                label.minimumScaleFactor = 0.8
                control.hold(ground)
                control.hold(label, centered: true)
                control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                control.accessibilityLabel = button.title
                control.accessibilityIdentifier = button.id
                control.tap = { [weak self] in self?.content.tap.run(button.id) }
                row.addArrangedSubview(control)
            }
        }
    }
}

/// The last periods against the limit each had. Only periods over it, and the
/// selected one, say their figure.
struct LedgerUIBudgetPeriods: LedgerUIFormContent, LedgerUIInsetContent {
    struct Period: Equatable {
        /// Its first day.
        var id: String
        var label: String
        var figure: String?
        /// Of the tallest bar's height.
        var used: Double
        var limit: Double?
        var over: Bool
        var selected: Bool
        var spoken: String
    }

    var periods: [Period]
    var insets: NSDirectionalEdgeInsets
    var choose: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { PeriodsView(self) }

    private final class PeriodsView: LedgerUIInsetContentView<LedgerUIBudgetPeriods> {
        private let row = UIStackView()
        private let note = UILabel()

        override func build() {
            row.spacing = 10
            row.distribution = .fillEqually
            note.numberOfLines = 0
            pin(LedgerUI.stack([row, note], spacing: 6), content.insets)
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            for period in content.periods {
                row.addArrangedSubview(LedgerUIBudgetPeriodBar(period) { [weak self] in self?.content.choose.run(period.id) })
            }
            LedgerUI.set(note, String(localized: "短横是那一期的额度。点一条看那一期。"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        }
    }
}

@MainActor
private final class LedgerUIBudgetPeriodBar: LedgerUIEntryControl {
    private static let height: CGFloat = 100
    /// Room above the tallest bar for its figure.
    private static let headroom: CGFloat = 20
    private let period: LedgerUIBudgetPeriods.Period
    private let figure = UILabel()
    private let bar: LedgerUIWell
    private let limit = UIView()

    init(_ period: LedgerUIBudgetPeriods.Period, tap: @escaping () -> Void) {
        self.period = period
        bar = LedgerUIWell(color: .ledgerThemed(period.over ? .expense : period.selected ? .chartAccent : .ruleStrong), radius: 6)
        super.init()
        self.tap = tap
        let chart = UIView()
        chart.isUserInteractionEnabled = false
        chart.heightAnchor.constraint(equalToConstant: Self.height + Self.headroom).isActive = true
        for view in [figure, bar, limit] { chart.addSubview(view) }
        figure.numberOfLines = 1
        LedgerUI.set(figure, period.figure ?? "", font: LedgerUI.font(LedgerType.tiny).ledgerMonospacedDigits,
                     color: .ledgerThemed(period.over ? .expense : .meta))
        figure.isHidden = period.figure == nil
        limit.backgroundColor = .ledgerThemed(.ink)
        limit.isHidden = period.limit == nil
        let label = LedgerUI.label(period.label, font: LedgerUI.font(LedgerType.tiny, period.selected ? .semibold : .regular),
                                   color: .ledgerThemed(period.selected ? .ink : .meta), lines: 1)
        for line in [figure, label] {
            line.textAlignment = .center
            line.adjustsFontSizeToFitWidth = true
            line.minimumScaleFactor = 0.6
            line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        hold(LedgerUI.stack([chart, label], spacing: 6))
        accessibilityLabel = period.spoken
        accessibilityTraits = period.selected ? [.button, .selected] : .button
        // It had no such budget then, so there is nothing to show.
        guard period.limit == nil else { return }
        isEnabled = false
        accessibilityTraits.insert(.notEnabled)
        alpha = 0.5
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let chart = bar.superview else { return }
        chart.layoutIfNeeded()
        let wide = bounds.width, foot = Self.height + Self.headroom
        let high = max(2, Self.height * CGFloat(period.used))
        bar.frame = CGRect(x: 0, y: foot - high, width: wide, height: high)
        bar.layer.cornerRadius = min(6, high / 2)
        let line = ceil(figure.intrinsicContentSize.height)
        figure.frame = CGRect(x: 0, y: foot - high - 4 - line, width: wide, height: line)
        if let most = period.limit { limit.frame = CGRect(x: 0, y: foot - Self.height * CGFloat(most) - 1.5, width: wide, height: 1.5) }
    }
}

/// 最近流水, and a button for all of it.
struct LedgerUIBudgetRecent: LedgerUIFormContent, LedgerUIInsetContent {
    var hasMore: Bool
    var insets: NSDirectionalEdgeInsets
    var showAll: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { RecentView(self) }

    private final class RecentView: LedgerUIInsetContentView<LedgerUIBudgetRecent> {
        private let title = UILabel()
        private let word = UILabel()
        private let all = LedgerUIEntryControl()

        override func build() {
            title.accessibilityTraits = .header
            word.textAlignment = .right
            all.hold(word, centered: true)
            all.accessibilityIdentifier = "budget-all-transactions"
            all.tap = { [weak self] in self?.content.showAll.run(()) }
            let row = UIView()
            for view in [title, all] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(view)
            }
            NSLayoutConstraint.activate([
                all.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
                all.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                all.topAnchor.constraint(equalTo: row.topAnchor),
                all.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                all.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                title.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                title.trailingAnchor.constraint(lessThanOrEqualTo: all.leadingAnchor, constant: -LedgerSpace.small),
                title.firstBaselineAnchor.constraint(equalTo: word.firstBaselineAnchor),
            ])
            pin(row, content.insets, least: 44)
        }

        override func fill() {
            let words = String(localized: "全部")
            LedgerUI.set(title, String(localized: "最近流水"), font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(word, words, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            word.textAlignment = .right
            all.accessibilityLabel = words
            // Hidden, but it keeps the row's height.
            all.alpha = content.hasMore ? 1 : 0
            all.isEnabled = content.hasMore
            all.isAccessibilityElement = content.hasMore
        }
    }
}

/// A transaction with what of it this budget covers.
struct LedgerUIBudgetTransaction: LedgerUIFormContent, LedgerUIInsetContent {
    var id: String
    var title: String
    var detail: String
    var amount: LedgerUIEventFigure
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { TransactionView(self) }

    private final class TransactionView: LedgerUIInsetContentView<LedgerUIBudgetTransaction> {
        private let press = LedgerUIPressable()
        private let title = UILabel()
        private let detail = UILabel()
        private let amount = LedgerUIEventMoney.label()

        override func build() {
            press.radius = LedgerRound.inset
            press.onTap = { [weak self] in self?.content.tap.run(()) }
            for label in [title, detail] {
                label.numberOfLines = 1
                label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let row = LedgerUI.stack([LedgerUI.stack([title, detail], spacing: 2), amount], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            press.hold(row, insets: UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0))
            let rule = UIView()
            rule.isUserInteractionEnabled = false
            rule.backgroundColor = .ledgerThemed(.rule)
            rule.translatesAutoresizingMaskIntoConstraints = false
            press.addSubview(rule)
            NSLayoutConstraint.activate([
                rule.leadingAnchor.constraint(equalTo: press.leadingAnchor),
                rule.trailingAnchor.constraint(equalTo: press.trailingAnchor),
                rule.bottomAnchor.constraint(equalTo: press.bottomAnchor),
                rule.heightAnchor.constraint(equalToConstant: 0.5),
            ])
            pin(press, content.insets, least: 56)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            content.amount.show(in: amount)
            press.accessibilityIdentifier = "budget-transaction-" + content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.detail, content.amount.spoken])
            press.words = [title, detail, amount]
        }
    }
}
#endif
