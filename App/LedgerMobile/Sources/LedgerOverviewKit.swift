#if os(iOS)
import SwiftUI
import UIKit

// What 概览 is made of, in UIKit: the period's result over its bar, tiles of
// two figures, tables under hairlines that stop at the page's margins, the
// months' spending, the budget put first, and what Pilot made for the page.

// MARK: - Parts

/// Capsules or slices beside each other, each as wide as its share.
@MainActor
private final class OverviewShareBar: UIView {
    struct Slice: Equatable {
        var share: Double
        var token: LedgerThemeToken
        var alpha: CGFloat = 1
    }

    private let gap: CGFloat
    /// The slices together are one capsule, else each is its own.
    private let joined: Bool
    private var slices: [Slice] = []

    init(gap: CGFloat, joined: Bool) {
        self.gap = gap
        self.joined = joined
        super.init(frame: .zero)
        clipsToBounds = joined
        layer.cornerRadius = joined ? 3 : 0
        accessibilityElementsHidden = true
        heightAnchor.constraint(equalToConstant: 6).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    /// The last takes what is left.
    func show(_ next: [Slice]) {
        guard next != slices else { return }
        slices = next
        for view in subviews { view.removeFromSuperview() }
        for slice in next { addSubview(LedgerUIWell(color: .ledgerThemed(slice.token).withAlphaComponent(slice.alpha), radius: joined ? 0 : nil)) }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let room = bounds.width - gap * CGFloat(max(0, slices.count - 1))
        var x: CGFloat = 0
        for (index, slice) in slices.enumerated() {
            let part = max(joined ? 2 : 0, room * CGFloat(slice.share))
            let width = index == slices.count - 1 && !joined ? max(0, bounds.width - x) : part
            subviews[index].frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + gap
        }
    }
}

/// Something with words in it that reads as one; UI tests still find the words.
@MainActor
private final class OverviewPress: LedgerUIEntryControl {
    var words: [UILabel] = []

    override var automationElements: [Any]? {
        get { words.filter { !$0.isHidden } }
        set { super.automationElements = newValue }
    }

    /// Whether it can be tapped; without, it is only read.
    func opens(_ opens: Bool) {
        isUserInteractionEnabled = opens
        accessibilityTraits = opens ? .button : .staticText
    }
}

@MainActor
private func overviewRule(on view: UIView, in box: UIView, foot: Bool = false) {
    let line = LedgerUIRule()
    line.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(line)
    NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        foot ? line.bottomAnchor.constraint(equalTo: view.bottomAnchor) : line.topAnchor.constraint(equalTo: view.topAnchor),
    ])
}

@MainActor
private func overviewLabel(least: CGFloat? = nil, lines: Int = 1) -> UILabel {
    let label = UILabel()
    label.numberOfLines = lines
    if let least {
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = least
    }
    return label
}

// MARK: - 本期净结余

/// The page's one headline: what the period kept, the share of the income
/// that is, and the same as a bar.
struct LedgerUIOverviewHero: LedgerUIFormContent, LedgerUIInsetContent {
    var prefix: String
    /// Nil while amounts are hidden.
    var symbol: String?
    var amount: String
    var token: LedgerThemeToken
    var spoken: String
    var rate: String
    /// What of the bar is filled; nil where nothing came in or went out.
    var kept: Double?
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { HeroView(self) }

    private final class HeroView: LedgerUIInsetContentView<LedgerUIOverviewHero> {
        private let title = overviewLabel(lines: 0)
        private let amount = overviewLabel()
        private let rate = overviewLabel(lines: 0)
        private let bar = OverviewShareBar(gap: 3, joined: false)
        /// The width the amount was last drawn for.
        private var drawn: CGFloat = 0

        override func build() {
            amount.accessibilityIdentifier = "overview-monthly-net"
            let column = LedgerUI.stack([title, amount, rate, bar], alignment: .leading)
            column.setCustomSpacing(4, after: title)
            column.setCustomSpacing(4, after: amount)
            column.setCustomSpacing(16, after: rate)
            bar.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            pin(LedgerUI.padded(column, UIEdgeInsets(top: 12, left: 0, bottom: 16, right: 0)), content.insets)
        }

        override func fill() {
            let small = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
            LedgerUI.set(title, String(localized: "本期净结余"), font: small, color: .ledgerThemed(.meta))
            LedgerUI.set(rate, content.rate, font: small, color: .ledgerThemed(.meta))
            amount.accessibilityLabel = content.spoken
            if let kept = content.kept {
                bar.show([.init(share: kept, token: .chartAccent), .init(share: 1 - kept, token: .ruleStrong)])
            } else {
                bar.show([.init(share: 1, token: .rule)])
            }
            drawn = 0
            fit(bounds.width - content.insets.leading - content.insets.trailing)
        }

        /// The figure, smaller where it is too wide, and no taller than it then
        /// is; a label that shrinks its text by itself keeps the full height.
        private func fit(_ width: CGFloat) {
            guard width != drawn || width <= 0 else { return }
            drawn = width
            let size = LedgerType.hero
            func attributes(_ size: CGFloat, _ style: UIFont.TextStyle, _ scale: CGFloat) -> [NSAttributedString.Key: Any] {
                let font = LedgerAgentRowType.font(size, .medium, relativeTo: style).ledgerMonospacedDigits
                return [.font: font.withSize(font.pointSize * scale), .foregroundColor: UIColor.ledgerThemed(content.token),
                        .kern: -0.025 * LedgerType.hero * scale]
            }
            func words(_ scale: CGFloat) -> NSAttributedString {
                let text = NSMutableAttributedString(string: content.prefix, attributes: attributes(size, .title1, scale))
                text.append(NSAttributedString(string: content.symbol ?? "", attributes: attributes(size * 0.65, .body, scale)))
                text.append(NSAttributedString(string: content.amount, attributes: attributes(size, .title1, scale)))
                return text
            }
            let whole = words(1), needs = ceil(whole.size().width)
            amount.attributedText = width > 0 && needs > width ? words(max(0.45, width / needs)) : whole
        }

        override func systemLayoutSizeFitting(_ target: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
                                              verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
            if target.width > 0 { fit(target.width - content.insets.leading - content.insets.trailing) }
            return super.systemLayoutSizeFitting(target, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical)
        }

        override func layoutSubviews() {
            fit(bounds.width - content.insets.leading - content.insets.trailing)
            super.layoutSubviews()
        }
    }
}

/// A bar of shares on its own.
struct LedgerUIOverviewBar: LedgerUIFormContent, LedgerUIInsetContent {
    enum Look: Equatable {
        /// One share against the rest.
        case ratio(Double)
        /// Shares of one whole, each paler than the one before.
        case shares([Double])
    }

    var look: Look
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { BarView(self) }

    private final class BarView: LedgerUIInsetContentView<LedgerUIOverviewBar> {
        private var bar: OverviewShareBar!

        private var joined: Bool { if case .shares = content.look { true } else { false } }

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard super.supports(configuration), let next = configuration as? LedgerUIOverviewBar else { return false }
            return switch (next.look, content.look) {
            case (.ratio, .ratio), (.shares, .shares): true
            default: false
            }
        }

        override func build() {
            bar = OverviewShareBar(gap: joined ? 2 : 3, joined: joined)
            pin(bar, content.insets)
        }

        override func fill() {
            switch content.look {
            case let .ratio(share):
                bar.show([.init(share: share, token: .chartAccent), .init(share: 1 - share, token: .ruleStrong)])
            case let .shares(shares):
                bar.show(shares.enumerated().map { index, share in
                    .init(share: share, token: .chartAccent, alpha: max(0.22, 1 - CGFloat(index) * 0.2))
                })
            }
        }
    }
}

// MARK: - 本期指标

/// Two figures beside each other, each with its name over it and a quiet line
/// under it. One that can be tapped says more.
struct LedgerUIOverviewTiles: LedgerUIFormContent, LedgerUIInsetContent {
    struct Tile: Equatable {
        var title: String
        var value: String
        var token = LedgerThemeToken.ink
        var caption: String
        var tap: LedgerUIFormAction<Void>?
    }

    var tiles: [Tile]
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { TilesView(self) }

    private final class TilesView: LedgerUIInsetContentView<LedgerUIOverviewTiles> {
        private var tiles: [(press: OverviewPress, title: UILabel, value: UILabel, caption: UILabel)] = []

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            super.supports(configuration) && (configuration as? LedgerUIOverviewTiles)?.tiles.count == content.tiles.count
        }

        override func build() {
            tiles = content.tiles.indices.map { index in
                let title = overviewLabel(lines: 0), value = overviewLabel(least: 0.6), caption = overviewLabel()
                let press = OverviewPress()
                press.words = [title, value, caption]
                press.hold(LedgerUI.stack([title, value, caption], spacing: 4))
                press.tap = { [weak self] in self?.content.tiles[index].tap?.run(()) }
                return (press, title, value, caption)
            }
            let row = LedgerUI.stack(tiles.map(\.press), axis: .horizontal, spacing: 16, alignment: .top)
            row.distribution = .fillEqually
            let box = LedgerUI.padded(row, UIEdgeInsets(top: 12, left: 0, bottom: 12, right: 0))
            pin(box, content.insets)
            overviewRule(on: box, in: self)
        }

        override func fill() {
            let small = LedgerUI.font(LedgerType.note)
            for (tile, next) in zip(tiles, content.tiles) {
                LedgerUI.set(tile.title, next.title, font: small, color: .ledgerThemed(.secondary))
                LedgerUI.set(tile.value, next.value, font: LedgerAgentRowType.font(LedgerType.title, .medium, relativeTo: .title2).ledgerMonospacedDigits,
                             color: .ledgerThemed(next.token))
                LedgerUI.set(tile.caption, next.caption, font: small.ledgerMonospacedDigits, color: .ledgerThemed(.meta))
                tile.press.accessibilityLabel = LedgerUI.spoken([next.title, next.value, next.caption])
                tile.press.accessibilityHint = next.tap == nil ? nil : String(localized: "查看比较口径")
                tile.press.opens(next.tap != nil)
            }
        }

        override func rebind() {
            for (tile, next) in zip(tiles, content.tiles) { tile.press.opens(next.tap != nil) }
        }
    }
}

// MARK: - Tables

/// A line of a table: a name, an amount and maybe a share, between the page's
/// margins with a hairline as wide.
struct LedgerUIOverviewLine: LedgerUIFormContent, LedgerUIInsetContent {
    enum Look: Equatable {
        /// The names of the columns.
        case columns
        /// Over a hairline; the name may take two lines.
        case over
        /// Under a hairline.
        case under
        /// Under a hairline, at least as high as a button.
        case settled
    }

    var title: String
    /// A quieter word after the name.
    var aside: String?
    /// A line under the name.
    var caption: String?
    var captionToken = LedgerThemeToken.meta
    var amount: String
    var token = LedgerThemeToken.ink
    var share: String?
    var look: Look
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { LineView(self) }

    private final class LineView: LedgerUIInsetContentView<LedgerUIOverviewLine> {
        private let title = overviewLabel()
        private let aside = overviewLabel()
        private let caption = overviewLabel()
        private let amount = overviewLabel(least: 0.6)
        private let share = overviewLabel()
        private let press = OverviewPress()
        /// In large text the name has a line of its own, or there is no room for it.
        private lazy var stacked = large
        private var large: Bool {
            content.share != nil && content.look != .columns && traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        }

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard super.supports(configuration), let next = configuration as? LedgerUIOverviewLine else { return false }
            return stacked == large && next.look == content.look && (next.share == nil) == (content.share == nil)
                && (next.caption == nil) == (content.caption == nil) && (next.aside == nil) == (content.aside == nil)
        }

        override func build() {
            title.numberOfLines = content.look == .over || stacked ? 2 : 1
            for label in [aside, caption] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            title.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
            amount.setContentHuggingPriority(.required, for: .horizontal)
            share.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            share.setContentCompressionResistancePriority(.required, for: .horizontal)
            share.textAlignment = .right
            var names: UIView = title
            if content.aside != nil {
                names = LedgerUI.stack([title, aside, LedgerUI.spacer()], axis: .horizontal, spacing: 6, alignment: .firstBaseline)
            }
            if content.caption != nil { names = LedgerUI.stack([names, caption], spacing: 3) }
            names.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            var views = [stacked ? LedgerUI.spacer() : names, amount]
            if content.share != nil {
                // Grows past 54pt at large text sizes rather than cut "68.4%" short.
                share.widthAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
                views.append(share)
            }
            var row = LedgerUI.stack(views, axis: .horizontal, spacing: LedgerSpace.card, alignment: .firstBaseline)
            if stacked {
                row = LedgerUI.stack([names, row], spacing: 2)
            } else if content.share != nil {
                row.setCustomSpacing(8, after: names)
            }
            press.words = [title, aside, caption, amount, share]
            press.opens(false)
            let pad: CGFloat = switch content.look {
            case .columns, .settled: 0
            case .over, .under: 11
            }
            press.hold(row, NSDirectionalEdgeInsets(top: pad, leading: 0, bottom: pad, trailing: 0), centered: content.look != .columns)
            if content.look == .columns {
                pin(LedgerUI.padded(press, UIEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)), content.insets)
                overviewRule(on: self.subviews[0], in: self, foot: true)
            } else {
                pin(press, content.insets, least: content.look == .settled ? 48 : 0)
                overviewRule(on: press, in: self, foot: content.look == .over)
            }
        }

        override func fill() {
            let head = content.look == .columns
            let small = LedgerUI.font(LedgerType.note, head ? .medium : .regular).ledgerMonospacedDigits
            let body = LedgerUI.font(LedgerType.body)
            LedgerUI.set(title, content.title, font: head ? small : body, color: .ledgerThemed(head ? .meta : .ink))
            LedgerUI.set(aside, content.aside ?? "", font: small, color: .ledgerThemed(.meta))
            LedgerUI.set(caption, content.caption ?? "", font: small, color: .ledgerThemed(content.captionToken))
            LedgerUI.set(amount, content.amount, font: head ? small : LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits,
                         color: .ledgerThemed(head ? .meta : content.token))
            LedgerUI.set(share, content.share ?? "", font: head ? small : body.ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            share.textAlignment = .right
            aside.isHidden = content.aside == nil
            caption.isHidden = content.caption == nil
            share.isHidden = content.share == nil
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.aside ?? "", content.caption ?? "", content.amount, content.share ?? ""])
        }
    }
}

// MARK: - 支出趋势

/// What the months' chart is set to. The page keeps it, so it is still so when
/// the chart comes back into sight.
@MainActor
final class LedgerOverviewTrendChoice {
    var window = OverviewExpenseTrend.windows[0]
    /// Nil follows the last bar, which is the period the page is showing.
    var month: Int?
}

/// Monthly expense bars (design: docs/design/ios-balanced/home-trend.html, variant A).
/// Only the selected bar carries the expense colour; the month in progress adds a
/// dashed, hatched box for its month-end estimate, and a dotted rule marks the
/// mean of the ended months. The estimate is the engine's forecast when it sent
/// one, and a line under the summary says what went into it.
struct LedgerUIOverviewTrend: LedgerUIFormContent, LedgerUIInsetContent {
    var points: [LedgerMonthlyExpensePoint]
    var forecast: LedgerMonthlyExpenseForecast?
    var words: LedgerOverviewTrendWords
    var today: Date
    var range: LedgerDateRange
    var loading: Bool
    var choice: LedgerOverviewTrendChoice
    var insets: NSDirectionalEdgeInsets
    var open: LedgerUIFormAction<LedgerDateRange>

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.points == rhs.points && lhs.forecast == rhs.forecast && lhs.words == rhs.words
            && LedgerDateRange.calendar.isDate(lhs.today, inSameDayAs: rhs.today) && lhs.range == rhs.range
            && lhs.loading == rhs.loading && lhs.choice === rhs.choice && lhs.insets == rhs.insets
    }

    func makeContentView() -> any UIView & UIContentView { TrendView(self) }

    private final class TrendView: LedgerUIInsetContentView<LedgerUIOverviewTrend> {
        private let title = overviewLabel(lines: 0)
        private let windows = OverviewWindowPicker()
        private let figure = overviewLabel(least: 0.7)
        private let detail = overviewLabel(least: 0.8)
        private let basis = overviewLabel(least: 0.8)
        private let summary = UIView()
        private var least: NSLayoutConstraint!
        /// Room for the choice of months, where there is one.
        private var tall: NSLayoutConstraint!
        private let chart = OverviewMonthBars()
        private let notes = overviewLabel(least: 0.8)
        private let link = OverviewPress()
        private let linkWords = overviewLabel()
        private let foot = OverviewReach()
        private let nothing = overviewLabel(lines: 0)
        private var trend: OverviewExpenseTrend?

        private var selected: OverviewExpenseTrend.Bar? {
            trend.flatMap { trend in trend.bars.first { $0.id == content.choice.month } ?? trend.bars.last }
        }

        override func build() {
            title.accessibilityTraits = .header
            windows.choose = { [weak self] in self?.pick(window: $0) }
            chart.choose = { [weak self] in self?.pick(month: $0) }
            let head = UIView()
            for view in [title, windows] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                head.addSubview(view)
            }
            // The heading keeps 18 over it and 10 under it; the choices stand
            // out of that by 12 on each side.
            tall = head.heightAnchor.constraint(greaterThanOrEqualTo: windows.heightAnchor, constant: 28 - 24)
            let lines = LedgerUI.stack([figure, detail, basis], spacing: 2)
            lines.translatesAutoresizingMaskIntoConstraints = false
            summary.addSubview(lines)
            summary.isUserInteractionEnabled = false
            summary.isAccessibilityElement = true
            summary.accessibilityTraits = .staticText
            least = summary.heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
            let snug = summary.bottomAnchor.constraint(equalTo: lines.bottomAnchor)
            snug.priority = .defaultLow

            let line = LedgerUIWell(color: .ledgerThemed(.ruleStrong), radius: 0)
            linkWords.translatesAutoresizingMaskIntoConstraints = false
            linkWords.setContentCompressionResistancePriority(.required, for: .horizontal)
            link.hold(linkWords, centered: true)
            link.words = [linkWords]
            line.isUserInteractionEnabled = false
            line.translatesAutoresizingMaskIntoConstraints = false
            link.addSubview(line)
            link.tap = { [weak self] in
                guard let self, let selected else { return }
                content.open.run(.month(year: selected.year, month: selected.month))
            }
            for view in [notes, link] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                foot.addSubview(view)
            }
            NSLayoutConstraint.activate([
                title.leadingAnchor.constraint(equalTo: head.leadingAnchor),
                title.topAnchor.constraint(greaterThanOrEqualTo: head.topAnchor, constant: 18),
                title.bottomAnchor.constraint(lessThanOrEqualTo: head.bottomAnchor, constant: -10),
                title.centerYAnchor.constraint(equalTo: head.centerYAnchor, constant: 4),
                title.trailingAnchor.constraint(lessThanOrEqualTo: windows.leadingAnchor, constant: -14),
                windows.trailingAnchor.constraint(equalTo: head.trailingAnchor),
                windows.centerYAnchor.constraint(equalTo: title.centerYAnchor),
                least, snug,
                lines.leadingAnchor.constraint(equalTo: summary.leadingAnchor),
                lines.trailingAnchor.constraint(equalTo: summary.trailingAnchor),
                lines.topAnchor.constraint(equalTo: summary.topAnchor),
                summary.bottomAnchor.constraint(greaterThanOrEqualTo: lines.bottomAnchor),
                line.leadingAnchor.constraint(equalTo: linkWords.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: linkWords.trailingAnchor),
                line.bottomAnchor.constraint(equalTo: linkWords.bottomAnchor, constant: 1),
                line.heightAnchor.constraint(equalToConstant: 1),
                link.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                link.trailingAnchor.constraint(equalTo: foot.trailingAnchor),
                linkWords.firstBaselineAnchor.constraint(equalTo: notes.firstBaselineAnchor),
                notes.leadingAnchor.constraint(equalTo: foot.leadingAnchor),
                notes.topAnchor.constraint(equalTo: foot.topAnchor),
                notes.bottomAnchor.constraint(equalTo: foot.bottomAnchor),
                notes.trailingAnchor.constraint(lessThanOrEqualTo: link.leadingAnchor, constant: -12),
            ])
            let column = LedgerUI.stack([head, summary, chart, foot, nothing])
            column.setCustomSpacing(8, after: summary)
            column.setCustomSpacing(6, after: chart)
            pin(LedgerUI.padded(column, UIEdgeInsets(top: 0, left: 0, bottom: 4, right: 0)), content.insets)
        }

        override func fill() {
            let words = content.words
            self.trend = OverviewExpenseTrend(points: content.points, months: content.choice.window, today: content.today, forecast: content.forecast)
            LedgerUI.set(title, String(localized: "支出趋势"), font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            // A twelve-month window over six months of history draws the same chart.
            let missing = self.trend == nil
            windows.isHidden = missing || content.points.count <= OverviewExpenseTrend.windows[0]
            windows.show(content.choice.window)
            tall.isActive = !windows.isHidden
            for view in [summary, chart, foot] { view.isHidden = missing }
            nothing.isHidden = !missing
            guard let trend = self.trend, let selected = self.selected else {
                LedgerUI.set(nothing, String(localized: "记满两个月后显示趋势"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
                return
            }
            fillSummary(trend, selected)
            chart.show(trend, selected: selected, words: words)
            let small = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
            LedgerUI.set(notes, words.notes(trend), font: small, color: .ledgerThemed(.meta))
            let month = LedgerDateRange.month(year: selected.year, month: selected.month)
            link.isHidden = content.range == month
            link.isEnabled = !content.loading
            LedgerUI.set(linkWords, String(localized: "查看该月"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
            link.accessibilityLabel = String(localized: "查看 \(LedgerOverviewTrendWords.yearMonth(year: selected.year, month: selected.month))")
        }

        private func fillSummary(_ trend: OverviewExpenseTrend, _ bar: OverviewExpenseTrend.Bar) {
            let words = content.words, small = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
            let meta: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: UIColor.ledgerThemed(.meta)]
            var strong: [NSAttributedString.Key: Any] = [
                .font: LedgerAgentRowType.font(LedgerType.title, .medium, relativeTo: .title3).ledgerMonospacedDigits,
                .foregroundColor: UIColor.ledgerThemed(.ink),
            ]
            if words.visible { strong[.kern] = -0.3 }
            let head = NSMutableAttributedString(string: words.visible ? words.money(bar.expense) : "••••••", attributes: strong)
            head.append(NSAttributedString(string: "  " + words.caption(bar, in: trend), attributes: meta))
            figure.attributedText = head
            let (pace, change) = words.detail(bar, in: trend)
            let line = NSMutableAttributedString(string: pace ?? "", attributes: meta)
            if let change {
                if pace != nil { line.append(NSAttributedString(string: "，", attributes: meta)) }
                line.append(NSAttributedString(string: change, attributes: [.font: small, .foregroundColor: UIColor.ledgerThemed(.secondary)]))
            }
            detail.attributedText = line
            detail.isHidden = line.length == 0
            let reasons = words.basis(trend.forecast), current = words.isInProgress(bar, in: trend)
            LedgerUI.set(basis, reasons ?? "", font: small, color: .ledgerThemed(.meta))
            basis.isHidden = reasons == nil || !current
            // Room for the last line whichever bar is selected, so picking a month does not move the chart.
            least.constant = reasons == nil ? 40 : 58
            summary.accessibilityLabel = LedgerUI.spoken([head.string, line.string, basis.isHidden ? "" : reasons ?? ""])
        }

        private func pick(window: Int) {
            guard window != content.choice.window else { return }
            content.choice.window = window
            content.choice.month = nil
            turn(0.18)
        }

        private func pick(month: Int) {
            content.choice.month = month == trend?.bars.last?.id ? nil : month
            turn(0.15)
        }

        private func turn(_ duration: TimeInterval) {
            guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return fill() }
            UIView.transition(with: self, duration: duration, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.fill()
                self.layoutIfNeeded()
                self.chart.layer.displayIfNeeded()
            }
        }
    }
}

/// A line whose button is taller than its words.
@MainActor
private final class OverviewReach: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: 0, dy: -16).contains(point) }
}

/// 6 月 | 12 月: a small capsule for each, the chosen one filled.
@MainActor
private final class OverviewWindowPicker: UIView {
    var choose: (Int) -> Void = { _ in }
    private var choices: [(months: Int, press: OverviewPress, words: UILabel, ground: UIView)] = []

    init() {
        super.init(frame: .zero)
        let well = LedgerUIWell(radius: nil)
        choices = OverviewExpenseTrend.windows.map { months in
            let words = overviewLabel(), ground = LedgerUIWell(color: .clear, radius: nil), press = OverviewPress()
            words.setContentCompressionResistancePriority(.required, for: .horizontal)
            LedgerUIPins(words, in: ground).set(NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10), top: 4, bottom: 4)
            press.hold(ground, centered: true)
            press.words = [words]
            press.accessibilityLabel = String(localized: "近 \(months) 月")
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            press.tap = { [weak self] in self?.choose(months) }
            return (months, press, words, ground)
        }
        let row = LedgerUI.stack(choices.map(\.press), axis: .horizontal)
        for view in [well, row] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: 2),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            well.leadingAnchor.constraint(equalTo: leadingAnchor),
            well.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        if let ground = choices.first?.ground {
            NSLayoutConstraint.activate([
                well.topAnchor.constraint(equalTo: ground.topAnchor, constant: -2),
                well.bottomAnchor.constraint(equalTo: ground.bottomAnchor, constant: 2),
            ])
        }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ window: Int) {
        for choice in choices {
            let on = choice.months == window
            LedgerUI.set(choice.words, String(localized: "\(choice.months) 月"), font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits,
                         color: .ledgerThemed(on ? .onMark : .secondary))
            choice.ground.backgroundColor = on ? .ledgerThemed(.mark) : .clear
            choice.press.accessibilityTraits = on ? [.button, .selected] : .button
        }
    }
}

/// The bars, the months under them, the mean and the chosen bar's figure.
@MainActor
private final class OverviewMonthBars: UIView {
    private static let top: CGFloat = 22
    private static let most: CGFloat = 104
    private static let foot: CGFloat = 24
    private static let base = top + most

    var choose: (Int) -> Void = { _ in }
    private var trend: OverviewExpenseTrend?
    private var selected: OverviewExpenseTrend.Bar?
    private var words: LedgerOverviewTrendWords?
    private var width: CGFloat = 0
    private var labels: [UILabel] = []

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        heightAnchor.constraint(equalToConstant: Self.base + Self.foot).isActive = true
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: OverviewMonthBars, _: UITraitCollection) in view.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ trend: OverviewExpenseTrend, selected: OverviewExpenseTrend.Bar, words: LedgerOverviewTrendWords) {
        self.trend = trend
        self.selected = selected
        self.words = words
        accessibilityLabel = String(localized: "近 \(trend.bars.count) 月支出")
        width = 0
        setNeedsLayout()
        setNeedsDisplay()
    }

    private var band: CGFloat { bounds.width / CGFloat(max(1, trend?.bars.count ?? 1)) }

    private func height(_ amount: Int) -> CGFloat {
        guard let trend else { return 0 }
        return CGFloat(Double(amount) / (Double(trend.scaleMaximum) * 1.08)) * Self.most
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard let bars = trend?.bars, band > 0 else { return }
        let index = Int(tap.location(in: self).x / band)
        if bars.indices.contains(index) { choose(bars[index].id) }
    }

    private func add(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular, token: LedgerThemeToken) -> UILabel {
        let label = LedgerUI.label(text, font: LedgerUI.font(size, weight).ledgerMonospacedDigits, color: .ledgerThemed(token), lines: 1)
        label.sizeToFit()
        addSubview(label)
        labels.append(label)
        return label
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.width != width, let trend, let selected, let words else { return }
        width = bounds.width
        for label in labels { label.removeFromSuperview() }
        labels = []
        var elements: [Any] = []
        for (index, bar) in trend.bars.enumerated() {
            let chosen = bar == selected, center = band * (CGFloat(index) + 0.5), month = LedgerDateLabel.month(number: bar.month)
            // Twelve labels crowd a phone; every other month, and always the selected one.
            if trend.bars.count <= 6 || index % 2 == 0 || chosen {
                let label = add(month, size: LedgerType.note, weight: chosen ? .semibold : .regular, token: chosen ? .ink : .meta)
                label.frame.origin = CGPoint(x: center - label.bounds.width / 2, y: Self.base + 5)
            }
            let element = OverviewMonthElement(accessibilityContainer: self)
            element.accessibilityLabel = month
            element.accessibilityValue = words.spoken(bar, in: trend)
            element.accessibilityTraits = chosen ? [.button, .selected] : .button
            element.accessibilityFrameInContainerSpace = CGRect(x: band * CGFloat(index), y: 0, width: band, height: bounds.height)
            element.choose = { [weak self] in self?.choose(bar.id) }
            elements.append(element)
        }
        accessibilityElements = elements
        if let average = trend.average, average > 0 {
            let label = add(words.visible ? String(localized: "均") + " " + words.compact(average) : String(localized: "均值"),
                            size: LedgerType.tiny, token: .meta)
            label.backgroundColor = .ledgerThemed(.page)
            label.textAlignment = .center
            label.frame = CGRect(x: 0, y: Self.base - height(average) - 16, width: label.bounds.width + 4, height: label.bounds.height)
        }
        if words.visible, let index = trend.bars.firstIndex(of: selected) {
            let about = selected.projected != nil ? String(localized: "约") + " " : ""
            let value = selected.projected ?? selected.expense
            let label = add(about + words.compact(value), size: LedgerType.note, weight: .medium, token: .ink)
            // Centred on its bar, slid inward by its own width at either edge.
            let x = min(max(band * (CGFloat(index) + 0.5) - label.bounds.width / 2, 0), bounds.width - label.bounds.width)
            label.frame.origin = CGPoint(x: x, y: Self.base - height(value) - 6 - label.bounds.height)
        }
    }

    override func draw(_ rect: CGRect) {
        guard let trend, let context = UIGraphicsGetCurrentContext() else { return }
        UIColor.ledgerThemed(.ruleStrong).setFill()
        context.fill(CGRect(x: 0, y: Self.base, width: bounds.width, height: 1))
        let wide = min(22, band * 0.5)
        for (index, bar) in trend.bars.enumerated() {
            let color = UIColor.ledgerThemed(bar == selected ? .chartAccent : .chartMuted)
            let high = height(bar.expense)
            let box = CGRect(x: band * CGFloat(index) + (band - wide) / 2, y: Self.base - high, width: wide, height: high)
            color.setFill()
            if let projected = bar.projected, projected > bar.expense {
                context.fill(box)
                let top = Self.base - height(projected)
                estimate(CGRect(x: box.minX, y: top, width: wide, height: max(0, box.minY - top)), color, in: context)
            } else {
                rounded(box, min(4, high / 2)).fill()
            }
        }
        guard let average = trend.average, average > 0 else { return }
        let mean = UIBezierPath(), y = Self.base - height(average)
        mean.move(to: CGPoint(x: 0, y: y))
        mean.addLine(to: CGPoint(x: bounds.width, y: y))
        mean.lineWidth = 1
        mean.setLineDash([2, 3], count: 2, phase: 0)
        UIColor.ledgerThemed(.meta).setStroke()
        mean.stroke()
    }

    private func rounded(_ box: CGRect, _ radius: CGFloat) -> UIBezierPath {
        UIBezierPath(roundedRect: box, byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: radius, height: radius))
    }

    /// The month-end estimate: 45° hatching, 5pt apart, in a dashed box.
    private func estimate(_ box: CGRect, _ color: UIColor, in context: CGContext) {
        guard box.height > 0 else { return }
        context.saveGState()
        rounded(box, 4).addClip()
        let lines = UIBezierPath()
        var x = box.minX - box.height
        while x < box.maxX {
            lines.move(to: CGPoint(x: x, y: box.maxY))
            lines.addLine(to: CGPoint(x: x + box.height, y: box.minY))
            x += 5
        }
        color.withAlphaComponent(0.35).setStroke()
        lines.stroke()
        context.restoreGState()
        let edge = rounded(box.insetBy(dx: 0.75, dy: 0.75), 3.25)
        edge.lineWidth = 1.5
        edge.setLineDash([3, 2.5], count: 2, phase: 0)
        color.setStroke()
        edge.stroke()
    }
}

@MainActor
private final class OverviewMonthElement: UIAccessibilityElement {
    var choose: () -> Void = {}

    override func accessibilityActivate() -> Bool {
        choose()
        return true
    }
}

// MARK: - 预算

/// The budget put first, and the others that are over or ahead of the days.
struct LedgerUIOverviewBudget: LedgerUIFormContent, LedgerUIInsetContent {
    struct Line: Equatable {
        var title: String
        var status: String
        var over: Bool
    }

    var used: String
    var title: String
    var amount: String
    var over: Bool
    var progress: LedgerUIBudgetProgress
    var note: String
    var others: [Line]
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { BudgetView(self) }

    private final class BudgetView: LedgerUIInsetContentView<LedgerUIOverviewBudget> {
        private let press = OverviewPress()
        private let heading = overviewLabel()
        private let used = overviewLabel(least: 0.7)
        private let title = overviewLabel()
        private let amount = overviewLabel(least: 0.6)
        private let bar = LedgerUIBudgetBar(height: 6)
        private let note = overviewLabel(lines: 0)
        private let others = UIStackView()

        override func build() {
            others.axis = .vertical
            for label in [heading, title] { label.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal) }
            let head = LedgerUI.stack([heading, LedgerUI.spacer(), used], axis: .horizontal, spacing: LedgerSpace.small, alignment: .firstBaseline)
            let line = LedgerUI.stack([title, LedgerUI.spacer(), amount], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .firstBaseline)
            let column = LedgerUI.stack([head, line, bar, note, others])
            column.setCustomSpacing(LedgerSpace.medium, after: head)
            column.setCustomSpacing(10, after: line)
            column.setCustomSpacing(10, after: bar)
            column.setCustomSpacing(10, after: note)
            press.hold(column, NSDirectionalEdgeInsets(top: LedgerSpace.section, leading: 0, bottom: 0, trailing: 0))
            press.accessibilityIdentifier = "overview-budget"
            press.accessibilityHint = String(localized: "打开预算")
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, content.insets)
        }

        override func fill() {
            let small = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, body = LedgerUI.font(LedgerType.body)
            LedgerUI.set(heading, String(localized: "预算"), font: LedgerUI.font(LedgerType.title, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(used, content.used, font: small, color: .ledgerThemed(.meta))
            LedgerUI.set(title, content.title, font: body, color: .ledgerThemed(.ink))
            LedgerUI.set(amount, content.amount, font: LedgerUI.font(LedgerType.title, .medium).ledgerMonospacedDigits,
                         color: .ledgerThemed(content.over ? .expense : .ink))
            bar.show(content.progress)
            LedgerUI.set(note, content.note, font: small, color: .ledgerThemed(.meta))
            for view in others.arrangedSubviews { view.removeFromSuperview() }
            var words = [heading, used, title, amount, note]
            for line in content.others {
                let name = LedgerUI.label(line.title, font: body, color: .ledgerThemed(.ink), lines: 1)
                let status = LedgerUI.label(line.status, font: body.ledgerMonospacedDigits, color: .ledgerThemed(line.over ? .expense : .secondary), lines: 1)
                for label in [name, status] {
                    label.adjustsFontSizeToFitWidth = true
                    label.minimumScaleFactor = 0.7
                }
                name.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
                let row = LedgerUI.stack([name, LedgerUI.spacer(), status], axis: .horizontal, spacing: LedgerSpace.small, alignment: .firstBaseline)
                let box = LedgerUI.padded(row, UIEdgeInsets(top: 11, left: 0, bottom: 11, right: 0))
                overviewRule(on: box, in: box)
                others.addArrangedSubview(box)
                words += [name, status]
            }
            others.isHidden = content.others.isEmpty
            press.words = words
            press.accessibilityLabel = LedgerUI.spoken(words.map { $0.text ?? "" })
        }
    }
}

// MARK: - 比较口径

/// A row of the sheet a tile opens, or the heading over some, as a plain list
/// of the system's draws them.
struct LedgerUIOverviewBasis: LedgerUIFormContent {
    enum Value: Equatable {
        case none
        case amount(String)
        case words(String)
    }

    var title: String
    var value = Value.none
    var heading = false
    /// The first heading of the sheet, or the last row under a heading.
    var ends = false
    /// The last row of all, over the page's end.
    var last = false

    func makeContentView() -> any UIView & UIContentView { BasisView(self) }

    private final class BasisView: LedgerUIFormContentView<LedgerUIOverviewBasis> {
        private let title = UILabel()
        private let value = UILabel()
        private lazy var stacked = large
        private var large: Bool { traitCollection.preferredContentSizeCategory.isAccessibilityCategory }

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard let next = configuration as? LedgerUIOverviewBasis else { return false }
            return stacked == large && next.heading == content.heading && next.ends == content.ends && next.last == content.last
                && (next.value == .none) == (content.value == .none)
        }

        override func build() {
            var line: UIView = title
            if content.value != .none {
                title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                value.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
                line = LedgerUI.stack([title, value], axis: stacked ? .vertical : .horizontal, spacing: stacked ? 4 : 8,
                                      alignment: stacked ? .leading : .firstBaseline)
            }
            let box = UIView()
            box.addSubview(line)
            line.translatesAutoresizingMaskIntoConstraints = false
            let top: CGFloat = content.heading ? (content.ends ? 10 : 18) : 15
            let bottom: CGFloat = content.heading ? 10 : 15
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16),
                line.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -16),
                line.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor, constant: top),
                line.centerYAnchor.constraint(equalTo: box.centerYAnchor, constant: (top - bottom) / 2),
            ])
            if !content.heading {
                box.backgroundColor = .systemBackground
                if !content.ends || content.last {
                    // As high as a plain list's, which is more than a hairline.
                    let rule = UIView()
                    rule.backgroundColor = .separator
                    rule.translatesAutoresizingMaskIntoConstraints = false
                    box.addSubview(rule)
                    NSLayoutConstraint.activate([
                        rule.leadingAnchor.constraint(equalTo: line.leadingAnchor),
                        rule.trailingAnchor.constraint(equalTo: line.trailingAnchor),
                        rule.bottomAnchor.constraint(equalTo: box.bottomAnchor),
                        rule.heightAnchor.constraint(equalToConstant: 1),
                    ])
                }
            }
            pin(box, .zero, least: content.heading ? 0 : 52 + 1 / 3)
        }

        override func fill() {
            let body = UIFont.preferredFont(forTextStyle: .body)
            title.numberOfLines = 0
            LedgerUI.set(title, content.title, font: body, color: content.heading ? .secondaryLabel : .label)
            title.accessibilityTraits = content.heading ? .header : .staticText
            switch content.value {
            case .none: break
            case let .amount(text):
                LedgerUI.set(value, text, font: LedgerUI.font(LedgerType.body).ledgerMonospacedDigits, color: .ledgerThemed(.ink))
            case let .words(text): LedgerUI.set(value, text, font: body, color: .secondaryLabel)
            }
        }
    }
}

// MARK: - 产物

/// An artifact's title, which opens it full screen.
struct LedgerUIOverviewArtifactTitle: LedgerUIFormContent, LedgerUIInsetContent {
    var id: String
    var title: String
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { TitleView(self) }

    private final class TitleView: LedgerUIInsetContentView<LedgerUIOverviewArtifactTitle> {
        private let press = OverviewPress()
        private let title = overviewLabel()

        override func build() {
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let mark = LedgerUI.symbol("arrow.up.left.and.arrow.down.right", size: 12, weight: .medium, color: .ledgerThemed(.meta))
            press.hold(LedgerUI.stack([title, LedgerUI.spacer(), mark], axis: .horizontal, spacing: 6, alignment: .center))
            press.words = [title]
            press.accessibilityHint = String(localized: "全屏打开这个产物")
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, content.insets)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            press.accessibilityLabel = content.title
            press.accessibilityIdentifier = "overview-artifact-open-\(content.id)"
        }
    }
}

/// A view of SwiftUI's among the contents, made again when `key` changes.
struct LedgerUIOverviewHosted: LedgerUIFormContent, LedgerUIInsetContent {
    var key: String
    var insets: NSDirectionalEdgeInsets
    var view: () -> AnyView

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key && lhs.insets == rhs.insets }

    func makeContentView() -> any UIView & UIContentView { HostedView(self) }

    private final class HostedView: LedgerUIInsetContentView<LedgerUIOverviewHosted> {
        private var held: (any UIView & UIContentView)?

        private var hosted: UIHostingConfiguration<AnyView, EmptyView> { UIHostingConfiguration { content.view() }.margins(.all, 0) }

        override func build() {
            let held = hosted.makeContentView()
            held.backgroundColor = .clear
            self.held = held
            pin(held, content.insets)
        }

        override func fill() { held?.configuration = hosted }
    }
}
#endif
