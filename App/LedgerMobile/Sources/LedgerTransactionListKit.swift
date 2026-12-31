#if os(iOS)
import UIKit

// What 流水 shows over its rows while it is filtered, in UIKit: what the
// filter came to, and the filters in force.

/// `.settle`: a kind's rows by category over their one coloured total, in
/// place of the days' own totals.
struct LedgerUIFilterSettle: LedgerUIFormContent {
    struct Row: Equatable {
        var label: String
        var figure: String
    }

    var rows: [Row]
    var total: String
    var token: LedgerThemeToken
    var count: Int
    /// The text's size, which the words are measured by.
    var textSize: CGFloat = 0
    /// Between the page's edges and the ground.
    var sides = NSDirectionalEdgeInsets.zero

    func makeContentView() -> any UIView & UIContentView { SettleView(self) }

    private final class SettleView: LedgerUIFormContentView<LedgerUIFilterSettle> {
        private final class Line: UIStackView {
            let name = UILabel()
            let figure = LedgerUIRollingLabel()

            init() {
                super.init(frame: .zero)
                figure.setContentHuggingPriority(.required, for: .horizontal)
                figure.setContentCompressionResistancePriority(.required, for: .horizontal)
                name.numberOfLines = 0
                alignment = .firstBaseline
                spacing = 24
                for view in [name, figure] { addArrangedSubview(view) }
            }

            required init(coder: NSCoder) { fatalError("made in code") }

            func show(_ text: String, font: UIFont, color: UIColor, tracking: CGFloat = 0, rolls: Bool) {
                var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                if tracking != 0 { attributes[.kern] = tracking }
                let next = NSAttributedString(string: text, attributes: attributes)
                guard rolls else { return figure.settle(on: next) }
                figure.roll(to: next)
                figure.layoutIfNeeded()
                figure.play()
            }
        }

        private let title = UILabel()
        private let count = UILabel()
        private let list = UIStackView()
        private let total = Line()
        private var pins: LedgerUIPins!

        override func build() {
            count.setContentHuggingPriority(.required, for: .horizontal)
            count.setContentCompressionResistancePriority(.required, for: .horizontal)
            let head = LedgerUI.stack([title, count], axis: .horizontal, spacing: 12, alignment: .firstBaseline)
            list.axis = .vertical
            let rule = LedgerUIWell(color: .ledgerThemed(.ink), radius: 0)
            rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
            let column = LedgerUI.stack([head, list, rule, total], spacing: 0)
            column.setCustomSpacing(10, after: head)
            // The line lies on the room over the total.
            column.setCustomSpacing(13, after: rule)
            let ground = LedgerUIWell(radius: 0)
            LedgerUIPins(column, in: ground, top: 18, bottom: 16).set(NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
            pins = LedgerUIPins(ground, in: self)
        }

        override func fill() {
            pins.set(content.sides)
            let note = LedgerUI.font(LedgerType.note), body = LedgerUI.font(LedgerType.body)
            LedgerUI.set(title, String(localized: "筛选结果"), font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.secondary))
            LedgerUI.set(count, String(localized: "\(content.count) 笔"), font: note.ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            // A row that keeps its category rolls to its new sum.
            let same = list.arrangedSubviews.compactMap { ($0 as? Line)?.name.text } == content.rows.map(\.label)
            if !same {
                for old in list.arrangedSubviews { old.removeFromSuperview() }
                for _ in content.rows {
                    let line = Line()
                    line.isLayoutMarginsRelativeArrangement = true
                    line.insetsLayoutMarginsFromSafeArea = false
                    line.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
                    list.addArrangedSubview(line)
                }
            }
            for case let (row, line as Line) in zip(content.rows, list.arrangedSubviews) {
                LedgerUI.set(line.name, row.label, font: body, color: .ledgerThemed(.secondary))
                line.show(row.figure, font: body.ledgerMonospacedDigits, color: .ledgerThemed(.ink), rolls: same)
            }
            LedgerUI.set(total.name, String(localized: "合计"), font: note, color: .ledgerThemed(.meta))
            total.show(content.total, font: LedgerAgentRowType.font(LedgerType.hero, .medium, relativeTo: .title1).ledgerMonospacedDigits,
                       color: .ledgerThemed(content.token), tracking: -0.75, rolls: same)
        }
    }
}

/// The filters in force, each taken away by a tap, in one line that scrolls.
struct LedgerUIFilterChips: LedgerUIFormContent {
    struct Chip: Equatable {
        var title: String
        var remove: LedgerUIFormAction<Void>
    }

    var chips: [Chip]
    var clear: LedgerUIFormAction<Void>
    var textSize: CGFloat = 0
    var sides = NSDirectionalEdgeInsets.zero

    func makeContentView() -> any UIView & UIContentView { ChipsView(self) }

    private final class ChipsView: LedgerUIFormContentView<LedgerUIFilterChips> {
        /// A name over an ink line, with a cross.
        private final class ChipControl: LedgerUIEntryControl {
            private let words = UILabel()

            override var isHighlighted: Bool {
                didSet { if isHighlighted, !oldValue, !UIAccessibility.isReduceMotionEnabled { LedgerFeedback.light() } }
            }

            init() {
                super.init(shrinks: true)
                let cross = LedgerUI.symbol("xmark", size: 9, weight: .semibold, color: .ledgerThemed(.secondary))
                let row = LedgerUI.stack([words, cross], axis: .horizontal, spacing: 5, alignment: .center)
                let line = LedgerUIWell(color: .ledgerThemed(.ink), radius: 0)
                for view in [row, line] {
                    view.isUserInteractionEnabled = false
                    view.translatesAutoresizingMaskIntoConstraints = false
                    addSubview(view)
                }
                NSLayoutConstraint.activate([
                    heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
                    row.leadingAnchor.constraint(equalTo: leadingAnchor),
                    row.trailingAnchor.constraint(equalTo: trailingAnchor),
                    row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
                    row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
                    line.leadingAnchor.constraint(equalTo: leadingAnchor),
                    line.trailingAnchor.constraint(equalTo: trailingAnchor),
                    line.bottomAnchor.constraint(equalTo: bottomAnchor),
                    line.heightAnchor.constraint(equalToConstant: 2),
                ])
            }

            required init?(coder: NSCoder) { nil }

            func show(_ title: String) {
                LedgerUI.set(words, title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
                words.numberOfLines = 1
                accessibilityLabel = String(localized: "移除筛选：\(title)")
            }
        }

        private let scroll = UIScrollView()
        private let row = UIStackView()
        private let clear = LedgerUIEntryControl()
        private let clearing = UILabel()
        private var pins: LedgerUIPins!

        override func build() {
            scroll.showsHorizontalScrollIndicator = false
            // The status bar scrolls the page, not this.
            scroll.scrollsToTop = false
            row.spacing = LedgerSpacing.sm
            row.alignment = .center
            row.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(row)
            clear.hold(clearing, centered: true)
            clear.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            clear.tap = { [weak self] in self?.content.clear.run(()) }
            row.addArrangedSubview(clear)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: LedgerSpacing.lg),
                row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -LedgerSpacing.lg),
                row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                scroll.heightAnchor.constraint(equalTo: row.heightAnchor),
            ])
            pins = LedgerUIPins(scroll, in: self)
        }

        override func fill() {
            pins.set(content.sides, top: content.sides.top, bottom: content.sides.bottom)
            var held = row.arrangedSubviews.compactMap { $0 as? ChipControl }
            while held.count > content.chips.count { held.removeLast().removeFromSuperview() }
            while held.count < content.chips.count {
                let chip = ChipControl()
                row.insertArrangedSubview(chip, at: held.count)
                held.append(chip)
            }
            for (chip, view) in zip(content.chips, held) { view.show(chip.title) }
            LedgerUI.set(clearing, String(localized: "清除筛选"), font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.ink))
            clearing.numberOfLines = 1
            clear.accessibilityLabel = String(localized: "清除筛选")
            rebind()
        }

        override func rebind() {
            for case let (chip, view as ChipControl) in zip(content.chips, row.arrangedSubviews) { view.tap = { chip.remove.run(()) } }
        }
    }
}
#endif
