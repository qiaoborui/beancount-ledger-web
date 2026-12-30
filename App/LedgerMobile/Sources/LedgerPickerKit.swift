#if os(iOS)
import SwiftUI
import UIKit

// What the pages that choose an account or an institution draw: a heading,
// and rows that share one card though the list makes each as it comes.

/// `LedgerCardLabel` in a list, or the room alone where it says nothing.
struct LedgerUIPickerLabel: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { LabelView(self) }

    private final class LabelView: LedgerUIFormContentView<LedgerUIPickerLabel> {
        private let label = UILabel()

        override func build() {
            label.numberOfLines = 0
            label.accessibilityTraits = .header
            pin(label, NSDirectionalEdgeInsets(top: 24, leading: LedgerSpace.page + 16, bottom: 8, trailing: LedgerSpace.page + 16))
        }

        override func fill() { LedgerUI.set(label, content.text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta)) }
    }
}

/// An account, or a category found by its name: its symbol in a circle, its
/// name over its path, its balance, and a tick on the chosen one.
struct LedgerUIPickerRow: LedgerUIFormContent {
    var id: String
    var symbol: String
    var title: String
    var path: String?
    var balance: String?
    var selected: Bool
    /// At the top of its card, and at its foot.
    var first: Bool
    var last: Bool
    var dimmed = false
    /// Room over the card.
    var over: CGFloat = 0
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { RowView(self) }

    private final class RowView: LedgerUIFormContentView<LedgerUIPickerRow> {
        private let ground = UIView()
        private let control = LedgerUIEntryControl()
        private let circle = LedgerUISymbolCircle(size: 36)
        private let title = UILabel()
        private let path = UILabel()
        private let balance = UILabel()
        private let tick = LedgerUI.symbol("checkmark", size: 14, weight: .semibold, color: .ledgerThemed(.ink))
        private let rule = LedgerUIRule()
        private var top: NSLayoutConstraint!

        override func build() {
            ground.backgroundColor = LedgerUIPalette.surface
            ground.layer.cornerCurve = .continuous
            title.numberOfLines = 2
            path.numberOfLines = 2
            balance.numberOfLines = 1
            balance.adjustsFontSizeToFitWidth = true
            balance.minimumScaleFactor = 0.8
            balance.setContentHuggingPriority(.required, for: .horizontal)
            balance.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            let words = LedgerUI.stack([title, path], spacing: 2)
            for view in [title, path, words] as [UIView] {
                view.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let line = LedgerUI.stack([circle, words, balance, tick], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            control.hold(line, NSDirectionalEdgeInsets(top: 10, leading: LedgerSpace.card, bottom: 10, trailing: LedgerSpace.card), centered: true)
            control.tap = { [weak self] in self?.content.tap.run(()) }
            for view in [ground, control, rule] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            top = control.topAnchor.constraint(equalTo: topAnchor)
            let foot = bottomAnchor.constraint(equalTo: control.bottomAnchor)
            foot.priority = .init(999)
            let shrink = control.heightAnchor.constraint(equalToConstant: 0)
            shrink.priority = .init(60)
            NSLayoutConstraint.activate([
                top, foot, shrink,
                // A large amount leaves the name half of the line.
                words.widthAnchor.constraint(greaterThanOrEqualTo: balance.widthAnchor),
                control.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LedgerSpace.page),
                trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: LedgerSpace.page),
                control.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
                ground.leadingAnchor.constraint(equalTo: control.leadingAnchor),
                ground.trailingAnchor.constraint(equalTo: control.trailingAnchor),
                ground.topAnchor.constraint(equalTo: control.topAnchor),
                ground.bottomAnchor.constraint(equalTo: bottomAnchor),
                rule.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 64),
                rule.trailingAnchor.constraint(equalTo: control.trailingAnchor),
                rule.topAnchor.constraint(equalTo: control.topAnchor),
            ])
        }

        override func fill() {
            top.constant = content.over
            var corners: CACornerMask = []
            if content.first { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
            if content.last { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
            ground.layer.maskedCorners = corners
            ground.layer.cornerRadius = corners.isEmpty ? 0 : LedgerRound.card
            rule.isHidden = content.first
            circle.set(content.symbol, style: content.selected ? .selected : .plain)
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, content.selected ? .semibold : .medium), color: .ledgerThemed(.ink))
            path.isHidden = content.path == nil
            LedgerUI.set(path, content.path ?? "", font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
            // The words' own style would cut the second line without a mark.
            for label in [title, path] { label.lineBreakMode = .byTruncatingTail }
            balance.isHidden = content.balance == nil
            LedgerUI.set(balance, content.balance ?? "", font: LedgerUI.font(LedgerType.body).ledgerMonospacedDigits, color: .ledgerThemed(.secondary))
            tick.isHidden = !content.selected
            alpha = content.dimmed ? 0.6 : 1
            control.accessibilityIdentifier = content.id
            control.accessibilityLabel = LedgerUI.spoken([content.title, content.path ?? "", content.balance ?? ""])
            control.accessibilityTraits = content.selected ? [.button, .selected] : .button
        }
    }
}

/// Institutions on one card: symbol, name, the account each starts with, and
/// its currency, or a chevron where the row opens something.
struct LedgerUIPickerCard: LedgerUIFormContent {
    struct Row: Equatable {
        var symbol: String
        var title: String
        var detail: String
        var pill: String?
        var chevron = false
    }

    var rows: [Row]
    var large: Bool
    var pick: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { CardView(self) }

    private final class CardView: LedgerUIFormContentView<LedgerUIPickerCard> {
        private var card: LedgerUIListCard?

        override func fill() {
            card?.removeFromSuperview()
            let next = LedgerUIListCard(content.rows.enumerated().map { index, row -> UIView in
                let end: UIView? = if row.chevron { LedgerUI.chevron() } else if let pill = row.pill { LedgerUIStatusPill(pill) } else { nil }
                return LedgerUIListCardRow(symbol: row.symbol, title: row.title, detail: row.detail, large: content.large, trailing: end,
                                           onTap: { [weak self] in self?.content.pick.run(index) })
            })
            pin(next, .zero)
            card = next
        }
    }
}
#endif
