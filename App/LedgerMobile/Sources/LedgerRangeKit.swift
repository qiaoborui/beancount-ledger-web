#if os(iOS)
import SwiftUI
import UIKit

// The time range sheet under its bar: the range and the steps beside it, the
// kinds of range, then a year's months, quarters or years to choose from, or
// a calendar for two days.

/// What the sheet shows.
struct LedgerUIRange: Equatable {
    struct Mode: Equatable {
        var id: String
        var title: String
    }

    struct Years: Equatable {
        /// Oldest first.
        var all: [Int]
        var chosen: Int
        var current: Int
    }

    struct Month: Equatable {
        var title: String
        var spoken: String
        /// What was spent in it, once that is known.
        var amount: String?
        var ratio: Double = 0
        var chosen: Bool
        var future: Bool
        var current: Bool
    }

    struct Period: Equatable {
        var id: String
        var title: String
        var badge: String?
        var note: String?
        var amount: String?
        var ratio: Double = 0
        var chosen: Bool
        var enabled: Bool
    }

    struct Shortcut: Equatable {
        var id: String
        var title: String
        var chosen: Bool
    }

    struct Days: Equatable {
        var shortcuts: [Shortcut]
        var start: String
        var end: String
        /// The first day is chosen, the last is still to be.
        var pending: Bool
        var today: String
        /// The first days of the months.
        var months: [Date]
        /// The days something was spent on.
        var spent: Set<String>
    }

    enum Choices: Equatable {
        case months(Years, [Month], sum: String?, note: String)
        case periods(Years?, [Period])
        case days(Days)
    }

    enum Action {
        case step(Int), mode(Int), year(Int), month(Int), period(Int), shortcut(Int), day(Date), apply
    }

    var title: String
    var meta: String
    var steps: Bool
    var modes: [Mode]
    var mode: Int
    var choices: Choices
    /// A line over the button, and what it ends in.
    var note: String?
    var count: String?
    var apply: String
}

struct LedgerUIRangePage: View {
    var range: LedgerUIRange
    var act: (LedgerUIRange.Action) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        LedgerUIKitPage(make: { LedgerUIRangeController() }, update: { controller in
            controller.act = act
            controller.show(range, typeSize: dynamicTypeSize)
        })
        .background(BalancedPalette.page.ignoresSafeArea())
    }
}

@MainActor
final class LedgerUIRangeController: UIViewController, LedgerUIKitTopInset, LedgerUIKitSideInsets, UITableViewDataSource, UITableViewDelegate {
    var swiftUITop: CGFloat = 0 { didSet { if swiftUITop != oldValue { fitTop() } } }
    var swiftUISides = LedgerUIListInsets() { didSet { if swiftUISides != oldValue { fitSides() } } }
    var act: (LedgerUIRange.Action) -> Void = { _ in }
    private var range: LedgerUIRange?
    private var typeSize: DynamicTypeSize?
    private let head = UIStackView()
    private let middle = UIView()
    private let foot = UIStackView()
    private let scroll = UIScrollView()
    private let column = UIStackView()
    private let table = UITableView(frame: .zero, style: .plain)
    private let years = RangeYears()
    private let shortcuts = RangeStrip(spacing: 6)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ledgerThemed(.page)
        foot.backgroundColor = .ledgerThemed(.page)
        for stack in [head, foot, column] { stack.axis = .vertical }
        foot.spacing = 9
        foot.isLayoutMarginsRelativeArrangement = true
        foot.insetsLayoutMarginsFromSafeArea = false
        foot.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 20, bottom: 8, trailing: 20)
        for each in [scroll, table] as [UIScrollView] {
            each.showsVerticalScrollIndicator = false
            each.alwaysBounceVertical = true
            each.contentInsetAdjustmentBehavior = .never
            each.backgroundColor = .clear
        }
        table.separatorStyle = .none
        // The start's month is brought to the top by the rows' own heights.
        table.estimatedRowHeight = 0
        table.allowsSelection = false
        table.dataSource = self
        table.delegate = self
        table.contentInset.bottom = 12
        table.register(RangeMonthCell.self, forCellReuseIdentifier: "month")
        years.choose = { [weak self] in self?.act(.year($0)) }
        for view in [head, middle, foot] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(view)
        }
        for each in [scroll, table] as [UIView] {
            each.translatesAutoresizingMaskIntoConstraints = false
            middle.addSubview(each)
            NSLayoutConstraint.activate([
                each.leadingAnchor.constraint(equalTo: middle.leadingAnchor),
                each.trailingAnchor.constraint(equalTo: middle.trailingAnchor),
                each.topAnchor.constraint(equalTo: middle.topAnchor),
                each.bottomAnchor.constraint(equalTo: middle.bottomAnchor),
            ])
        }
        column.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(column)
        let rule = UIView()
        rule.backgroundColor = .ledgerThemed(.rule)
        rule.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rule)
        // As low as what is in them: the rest is the middle's.
        for stack in [head, foot] {
            let low = stack.heightAnchor.constraint(equalToConstant: 0)
            low.priority = .init(240)
            low.isActive = true
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            head.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            head.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            head.topAnchor.constraint(equalTo: safe.topAnchor),
            middle.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            middle.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            middle.topAnchor.constraint(equalTo: head.bottomAnchor),
            middle.bottomAnchor.constraint(equalTo: foot.topAnchor),
            foot.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            foot.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            rule.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rule.topAnchor.constraint(equalTo: foot.topAnchor),
            rule.heightAnchor.constraint(equalToConstant: 0.5),
            column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fitTop()
        fitSides()
    }

    func show(_ next: LedgerUIRange, typeSize: DynamicTypeSize) {
        loadViewIfNeeded()
        guard next != range || typeSize != self.typeSize else { return }
        let before = range
        let entering = before?.mode != next.mode || typeSize != self.typeSize
        range = next
        self.typeSize = typeSize
        fillHead(next)
        fillFoot(next)
        let isDays = if case .days = next.choices { true } else { false }
        scroll.isHidden = isDays
        table.isHidden = !isDays
        if case let .days(days) = next.choices {
            var months: [Date] = []
            if case let .days(old)? = before?.choices { months = old.months }
            if entering || months != days.months {
                table.reloadData()
                if entering { bringStart(days) }
            } else {
                for case let cell as RangeMonthCell in table.visibleCells { cell.show(days) }
            }
            return
        }
        for old in column.arrangedSubviews where old !== years { old.removeFromSuperview() }
        switch next.choices {
        case let .months(all, months, sum, note):
            show(all, entering: entering)
            let grid = LedgerUI.stack((0..<4).map { row in
                let line = LedgerUI.stack((0..<3).map { monthCell(row * 3 + $0, months) }, axis: .horizontal, spacing: 6)
                line.distribution = .fillEqually
                return line
            }, spacing: 6)
            column.addArrangedSubview(LedgerUI.padded(grid, UIEdgeInsets(top: 10, left: 20, bottom: 0, right: 20)))
            if let sum {
                column.addArrangedSubview(LedgerUI.padded(pair(note, sum, halves: LedgerTextSizeOverride.isLarge), UIEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)))
            }
        case let .periods(all, periods):
            show(all, entering: entering)
            let rows = LedgerUI.stack(periods.enumerated().map { index, period in
                let row = RangePeriodRow(period)
                row.tap = { [weak self] in self?.act(.period(index)) }
                return row
            })
            column.addArrangedSubview(LedgerUI.padded(rows, UIEdgeInsets(top: all == nil ? 12 : 6, left: 20, bottom: 0, right: 20)))
        case .days: break
        }
        if entering { scroll.setContentOffset(.zero, animated: false) }
    }

    private func show(_ all: LedgerUIRange.Years?, entering: Bool) {
        column.isLayoutMarginsRelativeArrangement = true
        column.directionalLayoutMargins = NSDirectionalEdgeInsets(top: all == nil ? 0 : 8, leading: 0, bottom: 0, trailing: 0)
        guard let all else {
            years.removeFromSuperview()
            return
        }
        if years.superview == nil { column.insertArrangedSubview(years, at: 0) }
        years.show(all, entering: entering)
    }

    private func monthCell(_ index: Int, _ months: [LedgerUIRange.Month]) -> UIView {
        guard months.indices.contains(index) else { return UIView() }
        let cell = RangeMonth(months[index], id: "time-range-month-\(index + 1)")
        cell.tap = { [weak self] in self?.act(.month(index + 1)) }
        return cell
    }

    private func pair(_ first: String, _ last: String, halves: Bool = false) -> UIView {
        let font = LedgerUI.caption().ledgerMonospacedDigits
        // Where the two share the width, one that asks for its own again would never settle.
        let start = halves ? UILabel() : FlowLabel()
        start.text = first
        start.font = font
        start.textColor = .ledgerThemed(.meta)
        start.numberOfLines = 0
        let end = LedgerUI.label(last, font: font, color: .ledgerThemed(.meta))
        if !halves { end.setContentHuggingPriority(.required, for: .horizontal) }
        // A stack gives two texts of several lines half of it each, unless one is in a plain view.
        return LedgerUI.stack([
            start, halves ? end : LedgerUI.padded(end, .zero),
        ], axis: .horizontal, spacing: 16, alignment: .center)
    }

    // MARK: The head

    private func fillHead(_ range: LedgerUIRange) {
        for old in head.arrangedSubviews { old.removeFromSuperview() }
        head.addArrangedSubview(LedgerUI.padded(hero(range), UIEdgeInsets(top: 6, left: 8, bottom: 14, right: 8)))
        head.addArrangedSubview(LedgerUI.padded(modes(range), UIEdgeInsets(top: 0, left: 20, bottom: 0, right: 20)))
        guard case let .days(days) = range.choices else { return }
        shortcuts.show(days.shortcuts.enumerated().map { index, shortcut in
            let chip = RangeChip(shortcut.title, id: "time-range-shortcut-\(shortcut.id)", chosen: shortcut.chosen)
            chip.tap = { [weak self] in self?.act(.shortcut(index)) }
            return chip
        })
        head.addArrangedSubview(LedgerUI.padded(shortcuts, UIEdgeInsets(top: 6, left: 0, bottom: 0, right: 0)))
        let arrow = LedgerUI.label("→", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        arrow.isAccessibilityElement = false
        let first = end(String(localized: "开始"), days.start, active: false), last = end(String(localized: "结束"), days.pending ? nil : days.end, active: days.pending)
        let ends = LedgerUI.stack([first, LedgerUI.padded(arrow, UIEdgeInsets(top: 0, left: 0, bottom: 9, right: 0)), last], axis: .horizontal, spacing: 10,
                                  alignment: .bottom)
        first.widthAnchor.constraint(equalTo: last.widthAnchor).isActive = true
        head.addArrangedSubview(LedgerUI.padded(ends, UIEdgeInsets(top: 8, left: 20, bottom: 0, right: 20)))
        if days.pending { head.addArrangedSubview(LedgerUI.padded(hint(), UIEdgeInsets(top: 10, left: 20, bottom: 0, right: 20))) }
        head.addArrangedSubview(LedgerUI.padded(weekdays(), UIEdgeInsets(top: 14, left: 0, bottom: 0, right: 0)))
    }

    private func hero(_ range: LedgerUIRange) -> UIView {
        let title = LedgerUI.label(range.title, font: LedgerAgentRowType.font(LedgerType.title, .semibold, relativeTo: .title1).ledgerMonospacedDigits, color: .ledgerThemed(.ink), lines: 1)
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.6
        let meta = LedgerUI.label(range.meta, font: LedgerUI.caption().ledgerMonospacedDigits, color: .ledgerThemed(.meta), lines: 1)
        for label in [title, meta] {
            label.textAlignment = .center
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let words = ImportWords(LedgerUI.stack([title, meta], spacing: 3), words: [title, meta], identifier: "time-range-title")
        words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        func step(_ by: Int, _ symbol: String, _ spoken: String) -> UIView {
            let button = ImportPress()
            let arrow = LedgerUI.symbol(symbol, size: 17, weight: .semibold, color: .ledgerThemed(range.steps ? .ink : .ruleStrong))
            arrow.alpha = range.steps ? 1 : 0.5
            button.hold(arrow)
            button.isEnabled = range.steps
            button.tap = { [weak self] in self?.act(.step(by)) }
            button.accessibilityLabel = spoken
            if !range.steps { button.accessibilityTraits.insert(.notEnabled) }
            NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 44), button.heightAnchor.constraint(equalToConstant: 44)])
            return button
        }
        return LedgerUI.stack([
            step(-1, "chevron.left", String(localized: "上一周期")), words, step(1, "chevron.right", String(localized: "下一周期")),
        ], axis: .horizontal, spacing: 4, alignment: .center)
    }

    private func modes(_ range: LedgerUIRange) -> UIView {
        let row = LedgerUI.stack(range.modes.enumerated().map { index, mode in
            let on = index == range.mode
            let title = LedgerUI.label(mode.title, font: LedgerUI.font(LedgerType.body, on ? .medium : .regular), color: .ledgerThemed(on ? .ink : .meta))
            title.textAlignment = .center
            let press = ImportPress()
            press.hold(title, .zero, centered: true)
            press.words = [title]
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            if on { RangeLine.under(press, height: 2, token: .ink) }
            press.tap = { [weak self] in self?.act(.mode(index)) }
            press.accessibilityIdentifier = "time-range-mode-\(mode.id)"
            press.accessibilityLabel = mode.title
            if on { press.accessibilityTraits.insert(.selected) }
            return press
        }, axis: .horizontal)
        row.distribution = .fillEqually
        let box = UIView()
        LedgerUIPins(row, in: box).set(.zero)
        RangeLine.under(box, height: 0.5, token: .rule)
        return box
    }

    private func end(_ title: String, _ value: String?, active: Bool) -> UIView {
        let name = LedgerUI.label(title, font: LedgerUI.caption(LedgerType.note, .caption2), color: .ledgerThemed(.meta))
        let day = value.map { LedgerUI.label($0, font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits, color: .ledgerThemed(.ink), lines: 1) }
            ?? LedgerUI.label(String(localized: "点选日期"), font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.meta), lines: 1)
        day.adjustsFontSizeToFitWidth = true
        day.minimumScaleFactor = 0.4
        day.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let words = ImportWords(LedgerUI.stack([name, day], spacing: 1), words: [name, day])
        let box = LedgerUI.padded(words, UIEdgeInsets(top: 0, left: 0, bottom: active ? 6 : 7, right: 0))
        RangeLine.under(box, height: active ? 2 : 1, token: active ? .ink : .ruleStrong)
        return box
    }

    private func hint() -> UIView {
        let mark = LedgerUI.symbol("info.circle", size: 13, color: .ledgerThemed(.secondary))
        mark.setContentHuggingPriority(.required, for: .horizontal)
        let words = LedgerUI.label(String(localized: "只想看这一天？直接按“查看”，开始和结束都是这一天。"), font: LedgerUI.caption(), color: .ledgerThemed(.secondary),
                                   lines: LedgerTextSizeOverride.isLarge ? 1 : 0)
        // Larger, it would leave the calendar no room.
        let well = LedgerUIWell(radius: LedgerRound.small)
        LedgerUIPins(LedgerUI.stack([mark, words], axis: .horizontal, spacing: 8, alignment: .top), in: well, top: 9, bottom: 9)
            .set(NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
        return well
    }

    private func weekdays() -> UIView {
        let row = LedgerUI.stack([2, 3, 4, 5, 6, 7, 1].map { weekday in
            let label = LedgerUI.label(LedgerDateLabel.weekday(number: weekday).replacingOccurrences(of: "周", with: ""),
                                       font: LedgerUI.caption(LedgerType.note, .caption2), color: .ledgerThemed(.meta), lines: 1)
            label.textAlignment = .center
            return label
        }, axis: .horizontal)
        row.distribution = .fillEqually
        let box = LedgerUI.padded(row, UIEdgeInsets(top: 0, left: 16, bottom: 4, right: 16))
        RangeLine.under(box, height: 0.5, token: .rule)
        box.accessibilityElementsHidden = true
        return box
    }

    // MARK: The foot

    private func fillFoot(_ range: LedgerUIRange) {
        for old in foot.arrangedSubviews { old.removeFromSuperview() }
        if let note = range.note { foot.addArrangedSubview(pair(note, range.count ?? "")) }
        let title = LedgerUI.label(range.apply, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.onFill), lines: 1)
        title.textAlignment = .center
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.7
        let ground = LedgerUIWell(color: .ledgerThemed(.fill), radius: nil)
        title.translatesAutoresizingMaskIntoConstraints = false
        ground.addSubview(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: ground.leadingAnchor),
            title.trailingAnchor.constraint(equalTo: ground.trailingAnchor),
            title.centerYAnchor.constraint(equalTo: ground.centerYAnchor),
            title.topAnchor.constraint(greaterThanOrEqualTo: ground.topAnchor),
            ground.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
        ])
        let button = ImportPress()
        button.hold(ground)
        button.words = [title]
        button.tap = { [weak self] in self?.act(.apply) }
        button.accessibilityIdentifier = "apply-time-range"
        button.accessibilityLabel = range.apply
        foot.addArrangedSubview(button)
    }

    // MARK: The calendar

    private var days: LedgerUIRange.Days? {
        if case let .days(days)? = range?.choices { days } else { nil }
    }

    private func bringStart(_ days: LedgerUIRange.Days) {
        guard let start = LedgerDateRange.parse(days.start), let row = days.months.lastIndex(where: { $0 <= start }) else { return }
        view.layoutIfNeeded()
        guard table.numberOfRows(inSection: 0) > row else { return }
        table.scrollToRow(at: IndexPath(row: row, section: 0), at: .top, animated: false)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { days?.months.count ?? 0 }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard let days, days.months.indices.contains(indexPath.row) else { return 0 }
        return RangeMonthCell.height(of: days.months[indexPath.row])
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "month", for: indexPath)
        guard let cell = cell as? RangeMonthCell, let days, days.months.indices.contains(indexPath.row) else { return cell }
        cell.pick = { [weak self] in self?.act(.day($0)) }
        cell.show(month: days.months[indexPath.row], days)
        return cell
    }
}

// MARK: - Pieces

private extension LedgerUI {
    /// A note, which grows as a caption does.
    static func caption(_ size: CGFloat = LedgerType.note, _ style: UIFont.TextStyle = .caption1) -> UIFont {
        LedgerAgentRowType.font(size, relativeTo: style)
    }
}

private enum RangeLine {
    @MainActor
    static func under(_ view: UIView, height: CGFloat, token: LedgerThemeToken) {
        let line = UIView()
        line.backgroundColor = .ledgerThemed(token)
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: height),
        ])
    }
}

/// Things in a line that scrolls sideways, as tall as they are.
@MainActor
private class RangeStrip: UIScrollView {
    let row = UIStackView()

    init(spacing: CGFloat) {
        super.init(frame: .zero)
        showsHorizontalScrollIndicator = false
        contentInset = UIEdgeInsets(top: 0, left: 20, bottom: 0, right: 20)
        contentInsetAdjustmentBehavior = .never
        row.spacing = spacing
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ views: [UIView]) {
        for old in row.arrangedSubviews { old.removeFromSuperview() }
        for view in views { row.addArrangedSubview(view) }
    }

    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

/// The ledger's years, opened at the one that is shown.
@MainActor
private final class RangeYears: RangeStrip {
    var choose: ((Int) -> Void)?
    private var opens = false
    private var chosen: UIView?

    init() {
        super.init(spacing: 4)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ years: LedgerUIRange.Years, entering: Bool) {
        show(years.all.map { year in
            let on = year == years.chosen
            let chip = RangeChip(String(year), id: "time-range-year-\(year)", chosen: on, dotted: year == years.current)
            chip.accessibilityLabel = String(localized: "\(year, format: .number.grouping(.never))年")
            chip.tap = { [weak self] in self?.choose?(year) }
            if on { chosen = chip }
            return chip
        })
        if entering {
            opens = true
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard opens, bounds.width > 0, let chosen, contentSize.width > 0 else { return }
        opens = false
        // Its end at the page's end, as far as the line goes.
        let place = chosen.convert(chosen.bounds, to: self)
        let most = max(-contentInset.left, contentSize.width + contentInset.right - bounds.width)
        contentOffset.x = min(most, max(-contentInset.left, place.maxX - bounds.width))
    }
}

/// A year of the line (`dotted` given), or a range that ends today.
@MainActor
private final class RangeChip: LedgerUIEntryControl {
    private let ground = LedgerUIWell(color: .clear, radius: LedgerRound.small)
    private let edge: LedgerThemeToken?

    init(_ text: String, id: String, chosen: Bool, dotted: Bool? = nil) {
        let year = dotted != nil
        edge = year ? nil : chosen ? .ink : .edge
        super.init()
        let color = UIColor.ledgerThemed(chosen ? .onMark : year ? .meta : .secondary)
        let font = LedgerUI.font(year ? LedgerType.body : LedgerType.note, year && chosen ? .medium : .regular).ledgerMonospacedDigits
        var views: [UIView] = [LedgerUI.label(text, font: font, color: color, lines: 1)]
        if dotted == true {
            let dot = LedgerUIWell(color: color, radius: 2)
            dot.alpha = 0.7
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 4), dot.heightAnchor.constraint(equalToConstant: 4)])
            views.append(dot)
        }
        let words = LedgerUI.stack(views, axis: .horizontal, spacing: 5, alignment: .center)
        ground.backgroundColor = chosen ? .ledgerThemed(.mark) : .clear
        ground.isUserInteractionEnabled = false
        for view in [words, ground] as [UIView] { view.translatesAutoresizingMaskIntoConstraints = false }
        ground.addSubview(words)
        addSubview(ground)
        let sides: CGFloat = year ? 10 : 11
        NSLayoutConstraint.activate([
            words.leadingAnchor.constraint(equalTo: ground.leadingAnchor, constant: sides),
            words.trailingAnchor.constraint(equalTo: ground.trailingAnchor, constant: -sides),
            words.centerYAnchor.constraint(equalTo: ground.centerYAnchor),
            words.topAnchor.constraint(greaterThanOrEqualTo: ground.topAnchor),
            ground.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            ground.leadingAnchor.constraint(equalTo: leadingAnchor),
            ground.trailingAnchor.constraint(equalTo: trailingAnchor),
            ground.centerYAnchor.constraint(equalTo: centerYAnchor),
            ground.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        accessibilityIdentifier = id
        accessibilityLabel = text
        if chosen { accessibilityTraits.insert(.selected) }
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: RangeChip, _) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    private func paint() {
        guard let edge else { return }
        ground.layer.borderWidth = 1
        ground.layer.borderColor = UIColor.ledgerThemed(edge).resolvedColor(with: traitCollection).cgColor
    }
}

/// How much of the most was spent.
@MainActor
private final class RangeBar: UIView {
    init(_ ratio: Double, chosen: Bool) {
        super.init(frame: .zero)
        let track = LedgerUIWell(color: .ledgerThemed(chosen ? .onMark : .rule), radius: 1.5)
        let mark = LedgerUIWell(color: .ledgerThemed(chosen ? .onMark : .edge), radius: 1.5)
        if chosen {
            track.alpha = 0.2
            mark.alpha = 0.85
        }
        for view in [track, mark] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.topAnchor.constraint(equalTo: topAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 3),
            track.trailingAnchor.constraint(equalTo: trailingAnchor),
            mark.widthAnchor.constraint(equalTo: widthAnchor, multiplier: max(0.0001, min(1, ratio))),
        ])
    }

    required init?(coder: NSCoder) { nil }
}

/// A month of the year, with what was spent in it.
@MainActor
private final class RangeMonth: LedgerUIEntryControl {
    private let dashes = CAShapeLayer()

    init(_ month: LedgerUIRange.Month, id: String) {
        super.init()
        let ink = UIColor.ledgerThemed(month.chosen ? .onMark : .ink)
        let name = LedgerUI.label(month.title, font: LedgerUI.font(LedgerType.body, month.future ? .regular : .medium), color: month.future ? .ledgerThemed(.meta) : ink)
        var first: [UIView] = [name, LedgerUI.spacer()]
        if month.current {
            let badge = LedgerUI.label(String(localized: "本月"), font: LedgerUI.caption(LedgerType.tiny, .caption2), color: ink,
                                       lines: LedgerTextSizeOverride.isLarge ? 0 : 1)
            badge.alpha = 0.7
            badge.setContentHuggingPriority(.required, for: .horizontal)
            first.append(badge)
        }
        let gap = UIView()
        gap.heightAnchor.constraint(greaterThanOrEqualToConstant: 4).isActive = true
        gap.setContentHuggingPriority(.init(1), for: .vertical)
        let column = LedgerUI.stack([LedgerUI.stack(first, axis: .horizontal, spacing: 0, alignment: .firstBaseline), gap])
        if let amount = month.amount {
            let figure = LedgerUI.label(amount, font: LedgerUI.caption().ledgerMonospacedDigits, color: .ledgerThemed(month.chosen ? .onMark : .meta), lines: 1)
            if month.chosen { figure.alpha = 0.7 }
            column.addArrangedSubview(figure)
            column.setCustomSpacing(5, after: figure)
            column.addArrangedSubview(RangeBar(month.ratio, chosen: month.chosen))
        }
        hold(column, NSDirectionalEdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10))
        heightAnchor.constraint(greaterThanOrEqualToConstant: 68).isActive = true
        layer.cornerRadius = LedgerRound.small
        layer.cornerCurve = .continuous
        backgroundColor = month.chosen ? .ledgerThemed(.mark) : month.future ? .clear : .ledgerThemed(.sunken)
        isEnabled = !month.future
        if month.future {
            // As SwiftUI's plain button looks while it is disabled.
            alpha = 0.5
            dashes.fillColor = nil
            dashes.lineWidth = 1
            dashes.lineDashPattern = [3, 3]
            layer.addSublayer(dashes)
            paint()
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: RangeMonth, _) in view.paint() }
            accessibilityTraits.insert(.notEnabled)
        }
        accessibilityIdentifier = id
        accessibilityLabel = month.spoken
        if month.chosen { accessibilityTraits.insert(.selected) }
    }

    required init?(coder: NSCoder) { nil }

    private func paint() { dashes.strokeColor = UIColor.ledgerThemed(.ruleStrong).resolvedColor(with: traitCollection).cgColor }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard dashes.superlayer != nil else { return }
        dashes.frame = bounds
        dashes.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: LedgerRound.small - 0.5).cgPath
    }
}

/// A quarter or a year in a list, with what was spent in it.
@MainActor
private final class RangePeriodRow: LedgerUIEntryControl {
    init(_ period: LedgerUIRange.Period) {
        super.init()
        let note = LedgerUI.caption().ledgerMonospacedDigits
        let tick = LedgerUI.symbol("checkmark", size: 14, weight: .semibold, color: .ledgerThemed(.ink))
        tick.alpha = period.chosen ? 1 : 0
        tick.contentMode = .center
        tick.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let title = LedgerUI.label(period.title, font: LedgerUI.font(LedgerType.body, period.chosen ? .semibold : .regular),
                                   color: .ledgerThemed(period.enabled ? .ink : .meta))
        let badge = period.badge.map { LedgerUI.label($0, font: note, color: .ledgerThemed(.meta)) }
        let words = LedgerUI.stack([LedgerUI.stack([title, badge, LedgerUI.spacer()].compactMap { $0 }, axis: .horizontal, spacing: 6, alignment: .firstBaseline)], spacing: 2)
        if let text = period.note { words.addArrangedSubview(LedgerUI.label(text, font: note, color: .ledgerThemed(.meta))) }
        var views: [UIView] = [tick, words]
        if let amount = period.amount {
            if let last = words.arrangedSubviews.last { words.setCustomSpacing(7, after: last) }
            words.addArrangedSubview(RangeBar(period.ratio, chosen: false))
            let figure = LedgerUI.label(amount, font: LedgerUI.font(LedgerType.body).ledgerMonospacedDigits, color: .ledgerThemed(.ink))
            figure.setContentHuggingPriority(.required, for: .horizontal)
            figure.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            views.append(figure)
        }
        hold(LedgerUI.stack(views, axis: .horizontal, spacing: 12, alignment: .center), NSDirectionalEdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0),
             centered: true)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        RangeLine.under(self, height: 0.5, token: .rule)
        isEnabled = period.enabled
        if !period.enabled {
            alpha = 0.5
            accessibilityTraits.insert(.notEnabled)
        }
        accessibilityIdentifier = period.id
        accessibilityLabel = LedgerUI.spoken([period.title, period.badge ?? "", period.note ?? "", period.amount ?? ""])
        if period.chosen { accessibilityTraits.insert(.selected) }
    }

    required init?(coder: NSCoder) { nil }
}

/// A month of the calendar: its name over its days, Monday first.
@MainActor
private final class RangeMonthCell: UITableViewCell {
    private static let side: CGFloat = 40, gap: CGFloat = 4, over: CGFloat = 14, under: CGFloat = 6, margin: CGFloat = 16
    var pick: ((Date) -> Void)?
    private let title = UILabel()
    private var cells: [RangeDay] = []
    private var first: Date?
    private var leading = 0

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        title.accessibilityTraits = .header
        contentView.addSubview(title)
        cells = (0..<31).map { index in
            let cell = RangeDay()
            cell.tap = { [weak self] in
                guard let self, let first, let day = LedgerDateRange.calendar.date(byAdding: .day, value: index, to: first) else { return }
                pick?(day)
            }
            contentView.addSubview(cell)
            return cell
        }
    }

    required init?(coder: NSCoder) { nil }

    private static var font: UIFont { LedgerUI.font(LedgerType.body, .semibold) }
    private static func blanks(_ first: Date) -> Int { (LedgerDateRange.calendar.component(.weekday, from: first) + 5) % 7 }
    private static func count(_ first: Date) -> Int { LedgerDateRange.calendar.range(of: .day, in: .month, for: first)?.count ?? 30 }

    static func height(of first: Date) -> CGFloat {
        let weeks = CGFloat((blanks(first) + count(first) + 6) / 7)
        return over + ceil(font.lineHeight) + under + weeks * side + (weeks - 1) * gap
    }

    func show(month first: Date, _ days: LedgerUIRange.Days) {
        self.first = first
        leading = Self.blanks(first)
        LedgerUI.set(title, LedgerDateLabel.yearMonth(first), font: Self.font, color: .ledgerThemed(.ink))
        show(days)
        setNeedsLayout()
    }

    func show(_ days: LedgerUIRange.Days) {
        guard let first else { return }
        let count = Self.count(first)
        for (index, cell) in cells.enumerated() {
            cell.isHidden = index >= count
            guard index < count, let day = LedgerDateRange.calendar.date(byAdding: .day, value: index, to: first) else { continue }
            cell.show(index + 1, day, days)
        }
        // A cell reads as its title alone, and hides its days.
        accessibilityElements = [title] + Array(cells.prefix(count))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = contentView.bounds.width - 2 * Self.margin, height = ceil(Self.font.lineHeight)
        title.frame = CGRect(x: Self.margin + 4, y: Self.over, width: width - 8, height: height)
        let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (index, cell) in cells.enumerated() {
            let place = leading + index
            let column = CGFloat(mirrored ? 6 - place % 7 : place % 7), row = CGFloat(place / 7)
            let from = (width / 7 * column).rounded(), to = (width / 7 * (column + 1)).rounded()
            cell.frame = CGRect(x: Self.margin + from, y: Self.over + height + Self.under + row * (Self.side + Self.gap), width: to - from, height: Self.side)
        }
    }
}

@MainActor
private final class RangeDay: LedgerUIEntryControl {
    private let before = UIView(), after = UIView()
    private let square = LedgerUIWell(color: .clear, radius: LedgerRound.small)
    private let number = UILabel()
    private let dot = LedgerUIWell(color: .ledgerThemed(.meta), radius: 1.5)
    private var ringed = false

    init() {
        super.init()
        number.textAlignment = .center
        number.adjustsFontSizeToFitWidth = true
        number.minimumScaleFactor = 0.5
        for view in [before, after, square, number, dot] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        for half in [before, after] { half.backgroundColor = .ledgerThemed(.sunken) }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: RangeDay, _) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ day: Int, _ date: Date, _ days: LedgerUIRange.Days) {
        let key = LedgerDateRange.format(date)
        let end = days.pending ? days.start : days.end
        let isStart = key == days.start, isEnd = key == end, marked = isStart || isEnd
        let inside = key > days.start && key < end
        // The band runs edge to edge; its ends stop at the day's middle.
        before.isHidden = !(inside || (isEnd && !isStart))
        after.isHidden = !(inside || (isStart && !isEnd))
        square.backgroundColor = marked ? .ledgerThemed(.mark) : .clear
        ringed = key == days.today && !marked
        paint()
        number.text = String(day)
        number.font = LedgerUI.font(LedgerType.body, marked ? .semibold : .regular).ledgerMonospacedDigits
        number.textColor = .ledgerThemed(marked ? .onMark : .ink)
        dot.isHidden = marked || !days.spent.contains(key)
        for view in [square, number, dot] as [UIView] { view.alpha = days.pending && key < days.start ? 0.4 : 1 }
        accessibilityIdentifier = "time-range-day-\(key)"
        accessibilityLabel = LedgerDateLabel.yearMonthDay(date)
        accessibilityTraits = marked ? [.button, .selected] : .button
    }

    private func paint() {
        square.layer.borderWidth = ringed ? 1 : 0
        square.layer.borderColor = UIColor.ledgerThemed(.edge).resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let middle = bounds.midX, mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let left = CGRect(x: 0, y: 1, width: middle, height: bounds.height - 2), right = CGRect(x: middle, y: 1, width: bounds.width - middle, height: bounds.height - 2)
        before.frame = mirrored ? right : left
        after.frame = mirrored ? left : right
        square.frame = CGRect(x: middle - 19, y: bounds.midY - 19, width: 38, height: 38)
        number.frame = square.frame
        dot.frame = CGRect(x: middle - 1.5, y: bounds.midY + 12.5, width: 3, height: 3)
    }
}
#endif
