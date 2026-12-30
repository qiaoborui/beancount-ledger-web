#if os(iOS)
import UIKit

// What 记一笔 and the import's 逐笔确认 choose with, in UIKit: the 从 → 到 well, the split, and the
// grids of categories and accounts under them.

/// The lifted half of a well.
@MainActor
private final class RaisedGround: UIView {
    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = LedgerUIPalette.raised
        layer.cornerRadius = LedgerRound.card - 5
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.07
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
        alpha = 0
    }

    required init?(coder: NSCoder) { nil }

    func lay(in view: UIView) {
        translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(self, at: 0)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: view.leadingAnchor),
            trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topAnchor.constraint(equalTo: view.topAnchor),
            bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}

private extension UILabel {
    /// One line that shrinks a little before it is cut.
    func fitOneLine(_ least: CGFloat = 0.8) {
        numberOfLines = 1
        adjustsFontSizeToFitWidth = true
        minimumScaleFactor = least
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
}

// MARK: - From and to

/// Where the money leaves and where it goes. The raised half is the one the
/// choices below set.
struct LedgerUIFlowWell: LedgerUIFormContent {
    struct Side: Equatable {
        /// The account or category; nil while it is still to be chosen.
        var name: String?
        var caption: String?
        var selected: Bool
    }

    var from: Side
    var to: Side
    var identifier = "manual-entry"
    /// True for a transfer, whose two accounts can change places.
    var swaps: Bool
    /// True for where it goes.
    var choose: LedgerUIFormAction<Bool>
    var swap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { FlowView(self) }

    private final class FlowView: LedgerUIFormContentView<LedgerUIFlowWell> {
        private let from = HalfView(trailing: false)
        private let to = HalfView(trailing: true)
        private let button = LedgerUIEntryControl()
        private let arrow = UIImageView()

        override func build() {
            let card = LedgerAgentCardSurface()
            let halves = LedgerUI.stack([from, to], axis: .horizontal, spacing: 5)
            halves.distribution = .fillEqually
            halves.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(halves)
            pin(card, NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
            let ring = LedgerUIWell(radius: 16)
            let disc = LedgerUIWell(color: .ledgerThemed(.mark), radius: 13)
            arrow.contentMode = .center
            arrow.tintColor = .ledgerThemed(.onMark)
            button.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(button)
            for view in [ring, disc, arrow] as [UIView] {
                view.isUserInteractionEnabled = false
                view.translatesAutoresizingMaskIntoConstraints = false
                button.addSubview(view)
                view.centerXAnchor.constraint(equalTo: button.centerXAnchor).isActive = true
                view.centerYAnchor.constraint(equalTo: button.centerYAnchor).isActive = true
            }
            NSLayoutConstraint.activate([
                halves.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 5),
                halves.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -5),
                halves.topAnchor.constraint(equalTo: card.topAnchor, constant: 5),
                halves.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -5),
                button.centerXAnchor.constraint(equalTo: card.centerXAnchor),
                button.centerYAnchor.constraint(equalTo: card.centerYAnchor),
                button.widthAnchor.constraint(equalToConstant: 44),
                button.heightAnchor.constraint(equalToConstant: 44),
                ring.widthAnchor.constraint(equalToConstant: 32),
                ring.heightAnchor.constraint(equalToConstant: 32),
                disc.widthAnchor.constraint(equalToConstant: 26),
                disc.heightAnchor.constraint(equalToConstant: 26),
            ])
            button.accessibilityLabel = String(localized: "对调转出和转入账户")
            button.tap = { [weak self] in self?.content.swap.run(()) }
            from.tap = { [weak self] in self?.content.choose.run(false) }
            to.tap = { [weak self] in self?.content.choose.run(true) }
        }

        override func fill() {
            from.fill(content.from, title: String(localized: "从"), id: content.identifier + "-from")
            to.fill(content.to, title: String(localized: "到"), id: content.identifier + "-to")
            button.isUserInteractionEnabled = content.swaps
            button.isAccessibilityElement = content.swaps
            arrow.image = LedgerAgentRowType.symbol(content.swaps ? "arrow.left.arrow.right" : "arrow.right", size: 11, weight: .semibold)
        }
    }

    private final class HalfView: LedgerUIEntryControl {
        private let ground = RaisedGround()
        private let title = UILabel()
        private let name = UILabel()
        private let caption = UILabel()

        init(trailing: Bool) {
            super.init()
            for label in [title, name, caption] { label.fitOneLine() }
            hold(LedgerUI.stack([title, name, caption], spacing: 2),
                 NSDirectionalEdgeInsets(top: 10, leading: trailing ? 20 : 12, bottom: 10, trailing: trailing ? 10 : 18))
            ground.lay(in: self)
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ side: Side, title text: String, id: String) {
            let missing = String(localized: "请选择")
            LedgerUI.set(title, text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUIEntryMotion.swap(name, to: side.name ?? missing, font: LedgerUI.font(LedgerType.body, .semibold),
                                     color: .ledgerThemed(side.name == nil ? .expense : .ink))
            LedgerUI.set(caption, side.caption ?? " ", font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            accessibilityLabel = [text, side.name ?? missing, side.caption].compactMap(\.self).joined(separator: "，")
            accessibilityTraits = side.selected ? [.button, .selected] : .button
            accessibilityIdentifier = id
            LedgerUIEntryMotion.toggle(self) { self.ground.alpha = side.selected ? 1 : 0 }
        }
    }
}

// MARK: - The grids

/// Round categories, five to a row.
struct LedgerUIRoundChoices: LedgerUIFormContent {
    struct Choice: Equatable {
        var id: String
        var title: String
        var symbol: String
        var selected = false
        var spoken: String?
    }

    var choices: [Choice]
    var pick: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { RoundsView(self) }

    private final class RoundsView: LedgerUIFormContentView<LedgerUIRoundChoices> {
        private let grid = ChoiceGrid<RoundView>(across: 5, gap: 4, spacing: 14)

        override func build() {
            pin(grid, NSDirectionalEdgeInsets(top: LedgerSpace.page, leading: 14, bottom: 0, trailing: 14))
        }

        override func fill() {
            grid.show(content.choices.count, make: { RoundView() }, fill: { [content] index, view in view.fill(content.choices[index]) })
            rebind()
        }

        override func rebind() {
            for (choice, view) in zip(content.choices, grid.tiles) {
                view.tap = { [weak self] in
                    LedgerFeedback.selection()
                    self?.content.pick.run(choice.id)
                }
            }
        }
    }

    private final class RoundView: LedgerUIEntryControl {
        private let disc = LedgerUIWell(radius: 25)
        private let image = UIImageView()
        private let title = UILabel()

        init() {
            super.init(shrinks: true)
            image.contentMode = .center
            image.translatesAutoresizingMaskIntoConstraints = false
            disc.addSubview(image)
            title.fitOneLine()
            let column = LedgerUI.stack([disc, title], spacing: 6, alignment: .center)
            hold(column)
            NSLayoutConstraint.activate([
                disc.widthAnchor.constraint(equalToConstant: 50),
                disc.heightAnchor.constraint(equalToConstant: 50),
                image.centerXAnchor.constraint(equalTo: disc.centerXAnchor),
                image.centerYAnchor.constraint(equalTo: disc.centerYAnchor),
                title.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
            ])
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ choice: Choice) {
            disc.backgroundColor = .ledgerThemed(choice.selected ? .mark : .sunken)
            image.image = LedgerAgentRowType.symbol(outlineGlyph(choice.symbol), size: 19)
            image.tintColor = .ledgerThemed(choice.selected ? .onMark : .ink)
            LedgerUI.set(title, choice.title, font: LedgerUI.font(LedgerType.note, choice.selected ? .semibold : .regular),
                         color: .ledgerThemed(choice.selected ? .ink : .secondary))
            accessibilityIdentifier = choice.id
            accessibilityLabel = choice.spoken ?? choice.title
            accessibilityTraits = choice.selected ? [.button, .selected] : .button
        }
    }
}

/// Accounts with their balances, two to a row.
struct LedgerUIAccountChoices: LedgerUIFormContent {
    struct Choice: Equatable {
        var id: String
        var title: String
        var caption: String?
        var symbol: String
        var selected = false
    }

    var choices: [Choice]
    var pick: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { AccountsView(self) }

    private final class AccountsView: LedgerUIFormContentView<LedgerUIAccountChoices> {
        private let grid = ChoiceGrid<AccountView>(across: 2, gap: 8, spacing: 8)

        override func build() {
            pin(grid, NSDirectionalEdgeInsets(top: LedgerSpace.card, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
        }

        override func fill() {
            grid.show(content.choices.count, make: { AccountView() }, fill: { [content] index, view in view.fill(content.choices[index]) })
            rebind()
        }

        override func rebind() {
            for (choice, view) in zip(content.choices, grid.tiles) {
                view.tap = { [weak self] in
                    LedgerFeedback.selection()
                    self?.content.pick.run(choice.id)
                }
            }
        }
    }

    private final class AccountView: LedgerUIEntryControl {
        private let image = UIImageView()
        private let title = LedgerUIFitLabel(least: 0.8)
        private let caption = LedgerUIFitLabel(least: 0.8)

        init() {
            super.init(shrinks: true)
            layer.cornerRadius = LedgerRound.inset
            layer.cornerCurve = .continuous
            image.contentMode = .center
            for label in [title, caption] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            let row = LedgerUI.stack([image, LedgerUI.stack([title, caption], spacing: 2)], axis: .horizontal, spacing: 10, alignment: .center)
            hold(row, NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 24), centered: true)
            NSLayoutConstraint.activate([
                image.widthAnchor.constraint(equalToConstant: 20),
                heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
            ])
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ choice: Choice) {
            let color = UIColor.ledgerThemed(choice.selected ? .onMark : .ink)
            backgroundColor = .ledgerThemed(choice.selected ? .mark : .sunken)
            image.image = LedgerAgentRowType.symbol(choice.symbol, size: 16)
            image.tintColor = color
            title.show(choice.title, font: LedgerUI.font(LedgerType.body, .medium), color: color)
            caption.isHidden = choice.caption == nil
            caption.show(choice.caption ?? "", font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits,
                         color: choice.selected ? color.withAlphaComponent(0.75) : .ledgerThemed(.meta))
            accessibilityIdentifier = choice.id
            accessibilityLabel = LedgerUI.spoken([choice.title, choice.caption ?? ""])
            accessibilityTraits = choice.selected ? [.button, .selected] : .button
        }
    }
}

/// Tiles of one size, some to a row; each place keeps its tile.
@MainActor
private final class ChoiceGrid<Tile: UIView>: UIView {
    private(set) var tiles: [Tile] = []
    private let rows = UIStackView()
    private let across: Int
    private let gap: CGFloat

    init(across: Int, gap: CGFloat, spacing: CGFloat) {
        self.across = across
        self.gap = gap
        super.init(frame: .zero)
        rows.axis = .vertical
        rows.spacing = spacing
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
            rows.topAnchor.constraint(equalTo: topAnchor),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ count: Int, make: () -> Tile, fill: (Int, Tile) -> Void) {
        if count != tiles.count {
            while tiles.count > count { tiles.removeLast().removeFromSuperview() }
            while tiles.count < count { tiles.append(make()) }
            for row in rows.arrangedSubviews { row.removeFromSuperview() }
            for start in stride(from: 0, to: count, by: across) {
                let line = tiles[start..<min(start + across, count)].map { $0 as UIView }
                let empty = (line.count..<across).map { _ in UIView() }
                let row = LedgerUI.stack(line + empty, axis: .horizontal, spacing: gap)
                row.distribution = .fillEqually
                rows.addArrangedSubview(row)
            }
        }
        for (index, tile) in tiles.enumerated() { fill(index, tile) }
    }
}

// MARK: - The split

/// One side's account, and the items the other side is split into.
struct LedgerUISplitWell: LedgerUIFormContent {
    struct Line: Equatable {
        var id: String
        var symbol: String
        var name: String
        var caption: String?
        var amount: String
        var negative = false
        /// Takes what the other items leave.
        var automatic = false
        /// The keypad writes here.
        var active = false
    }

    var whole: Line
    var items: [Line]
    /// Income comes from its items.
    var itemsFirst: Bool
    /// The item, or nil for the undivided side.
    var pick: LedgerUIFormAction<Int?>
    var edit: LedgerUIFormAction<Int>
    var remove: LedgerUIFormAction<Int>
    var add: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { SplitView(self) }

    private final class SplitView: LedgerUIFormContentView<LedgerUISplitWell> {
        private let column = UIStackView()
        private let from = UILabel()
        private let to = UILabel()
        private lazy var fromHead = head(from)
        private lazy var toHead = head(to)
        private let whole = WholeView()
        private let add = LedgerUIEntryControl()
        private var items: [String: ItemView] = [:]

        override func build() {
            let card = LedgerAgentCardSurface()
            column.axis = .vertical
            column.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(column)
            pin(card, NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
            let plus = LedgerUI.symbol("plus", size: LedgerType.body, color: .ledgerThemed(.secondary))
            // Grows with the words beside it.
            plus.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(font: LedgerUI.font(LedgerType.body)))
            let words = LedgerUI.label(String(localized: "再加一项"), font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.secondary))
            add.hold(LedgerUI.stack([plus, words, LedgerUI.spacer()], axis: .horizontal, spacing: 8, alignment: .center),
                     NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20), centered: true)
            add.accessibilityLabel = String(localized: "再加一项")
            add.tap = { [weak self] in self?.content.add.run(()) }
            whole.tap = { [weak self] in self?.content.pick.run(nil) }
            NSLayoutConstraint.activate([
                add.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 5),
                column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -5),
                column.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
                column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            ])
        }

        private func head(_ label: UILabel) -> UIView {
            LedgerUI.padded(label, UIEdgeInsets(top: 6, left: 12, bottom: 2, right: 12))
        }

        override func fill() {
            for (label, text) in [(from, String(localized: "从")), (to, String(localized: "到"))] {
                LedgerUI.set(label, text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            }
            whole.fill(content.whole)
            var kept: [String: ItemView] = [:]
            var rows: [UIView] = []
            for (index, line) in content.items.enumerated() {
                let view = items[line.id] ?? ItemView()
                view.fill(line, index: index)
                view.pick = { [weak self] in self?.content.pick.run(index) }
                view.edit = { [weak self] in self?.content.edit.run(index) }
                view.remove = { [weak self] in self?.content.remove.run(index) }
                kept[line.id] = view
                rows.append(view)
            }
            items = kept
            rows.append(add)
            let order: [UIView] = content.itemsFirst ? [fromHead] + rows + [toHead, whole] : [fromHead, whole, toHead] + rows
            guard column.arrangedSubviews != order else { return }
            for old in column.arrangedSubviews where !order.contains(old) { old.removeFromSuperview() }
            for (index, view) in order.enumerated() where !column.arrangedSubviews.indices.contains(index) || column.arrangedSubviews[index] !== view {
                column.insertArrangedSubview(view, at: index)
            }
        }
    }

    /// A symbol, a name and what is said about it.
    private final class NameView: UIView {
        private let circle = LedgerUIRoundSymbol()
        private let name = UILabel()
        private let caption = UILabel()

        init() {
            super.init(frame: .zero)
            for label in [name, caption] { label.fitOneLine() }
            let row = LedgerUI.stack([circle, LedgerUI.stack([name, caption], spacing: 2)], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LedgerSpace.medium),
                row.centerYAnchor.constraint(equalTo: centerYAnchor),
                row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
                heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
            ])
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ line: Line) {
            circle.set(line.symbol)
            LedgerUI.set(name, line.name, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            caption.isHidden = line.caption == nil
            LedgerUI.set(caption, line.caption ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        }
    }

    private final class AmountView: UIView {
        private let rest = LedgerUI.label(String(localized: "余下"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
        private let figure = UILabel()

        init() {
            super.init(frame: .zero)
            figure.numberOfLines = 1
            for label in [rest, figure] {
                label.setContentCompressionResistancePriority(.required, for: .horizontal)
                label.setContentHuggingPriority(.required, for: .horizontal)
            }
            let row = LedgerUI.stack([rest, figure], axis: .horizontal, spacing: 6, alignment: .firstBaseline)
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            let snug = widthAnchor.constraint(equalToConstant: 60)
            snug.priority = .defaultHigh
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
                row.trailingAnchor.constraint(equalTo: trailingAnchor),
                row.centerYAnchor.constraint(equalTo: centerYAnchor),
                widthAnchor.constraint(greaterThanOrEqualToConstant: 60),
                snug,
            ])
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ line: Line) {
            rest.isHidden = !line.automatic
            LedgerUIEntryMotion.swap(figure, to: line.amount, font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits,
                                     color: .ledgerThemed(line.negative ? .expense : .ink))
        }

        static func spoken(_ line: Line) -> String {
            LedgerUI.spoken([line.automatic ? String(localized: "余下") : "", line.amount])
        }
    }

    /// The undivided side: one button that chooses its account.
    private final class WholeView: LedgerUIEntryControl {
        private let name = NameView()
        private let amount = AmountView()

        init() {
            super.init()
            hold(LedgerUI.stack([name, amount], axis: .horizontal), NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 36))
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ line: Line) {
            name.fill(line)
            amount.fill(line)
            accessibilityLabel = LedgerUI.spoken([line.name, line.caption ?? "", AmountView.spoken(line)])
        }
    }

    private final class ItemView: UIView {
        var pick: (() -> Void)?
        var edit: (() -> Void)?
        var remove: (() -> Void)?
        private let ground = RaisedGround()
        private let name = NameView()
        private let amount = AmountView()
        private let namePress = LedgerUIEntryControl()
        private let amountPress = LedgerUIEntryControl()
        private let cross = LedgerUIEntryControl()

        init() {
            super.init(frame: .zero)
            namePress.hold(name)
            amountPress.hold(amount)
            cross.hold(LedgerUI.symbol("minus.circle", size: 15, color: .ledgerThemed(.meta)), centered: true)
            let row = LedgerUI.stack([namePress, amountPress, cross], axis: .horizontal)
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            ground.lay(in: self)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor),
                row.trailingAnchor.constraint(equalTo: trailingAnchor),
                row.topAnchor.constraint(equalTo: topAnchor),
                row.bottomAnchor.constraint(equalTo: bottomAnchor),
                cross.widthAnchor.constraint(equalToConstant: 36),
            ])
            namePress.tap = { [weak self] in self?.pick?() }
            amountPress.tap = { [weak self] in self?.edit?() }
            cross.tap = { [weak self] in self?.remove?() }
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ line: Line, index: Int) {
            name.fill(line)
            amount.fill(line)
            namePress.accessibilityIdentifier = "manual-entry-item-\(index)"
            namePress.accessibilityLabel = LedgerUI.spoken([line.name, line.caption ?? ""])
            amountPress.isEnabled = !line.automatic
            amountPress.alpha = line.automatic ? 0.5 : 1
            amountPress.accessibilityTraits = line.automatic ? [.button, .notEnabled] : .button
            amountPress.accessibilityIdentifier = "manual-entry-item-amount-\(index)"
            amountPress.accessibilityLabel = AmountView.spoken(line)
            cross.accessibilityLabel = String(localized: "删除第 \(index + 1) 项")
            LedgerUIEntryMotion.toggle(self) { self.ground.alpha = line.active ? 1 : 0 }
        }
    }
}
#endif
