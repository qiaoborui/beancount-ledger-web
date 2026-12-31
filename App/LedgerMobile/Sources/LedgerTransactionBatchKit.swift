#if os(iOS)
import SwiftUI
import UIKit

// What the wide table of 流水 shows around its rows, in UIKit: the bar over
// it while some are selected, and what its batch sheet holds.

/// How many rows are selected, what they come to, and what can be done with them.
struct LedgerUIBatchBar: LedgerUIFormContent {
    struct Action: Equatable {
        var title: String
        var symbol: String?
        var token = LedgerThemeToken.ink
        var enabled = true
        var tap: LedgerUIFormAction<Void>
    }

    var title: String
    var totals: String
    var actions: [Action]

    func makeContentView() -> any UIView & UIContentView { BarView(self) }

    private final class BarView: LedgerUIFormContentView<LedgerUIBatchBar> {
        private let row = LedgerUI.stack([], axis: .horizontal, spacing: 14, alignment: .center)

        override func build() {
            let well = LedgerUIWell(radius: LedgerRound.small)
            row.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -16),
                row.centerYAnchor.constraint(equalTo: well.centerYAnchor),
                row.topAnchor.constraint(greaterThanOrEqualTo: well.topAnchor),
            ])
            pin(well, .zero, least: 40)
            accessibilityIdentifier = "transaction-table-selection-bar"
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            let title = ImportPiece.words(content.title, LedgerType.note, .medium, .ink, figures: true)
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.addArrangedSubview(title)
            if !content.totals.isEmpty {
                let totals = ImportPiece.words(content.totals, figures: true)
                // The first to be cut where the bar is short.
                totals.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                row.addArrangedSubview(totals)
            }
            row.addArrangedSubview(LedgerUI.spacer())
            for (index, action) in content.actions.enumerated() { row.addArrangedSubview(button(action, index)) }
        }

        private func button(_ action: Action, _ index: Int) -> UIView {
            let label = ImportPiece.words(action.title, LedgerType.note, .regular, action.token)
            let icon = action.symbol.map { LedgerUI.symbol($0, size: LedgerUI.font(LedgerType.note).pointSize, color: .ledgerThemed(action.token)) }
            let press = ImportPress()
            press.hold(LedgerUI.stack([icon, label].compactMap { $0 }, axis: .horizontal, spacing: 6, alignment: .center))
            press.words = [label]
            press.accessibilityLabel = action.title
            press.allow(action.enabled)
            press.setContentHuggingPriority(.required, for: .horizontal)
            press.tap = { [weak self] in
                guard let self, content.actions.indices.contains(index) else { return }
                content.actions[index].tap.run(())
            }
            return press
        }
    }
}

/// A name and the choice made for it, which opens a page to choose from.
struct LedgerUIBatchPick: LedgerUIFormContent {
    var id: String
    var title: String
    var value: String
    var chosen: Bool
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { PickView(self) }

    private final class PickView: LedgerUIFormContentView<LedgerUIBatchPick> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = ImportPiece.words(content.title, LedgerType.body, .regular, .secondary, lines: 0)
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            let value = ImportPiece.words(content.value, LedgerType.body, .regular, content.chosen ? .ink : .meta, lines: 0)
            value.textAlignment = .right
            let arrow = LedgerUI.symbol("chevron.right", size: 13, weight: .semibold, color: .tertiaryLabel)
            arrow.setContentHuggingPriority(.required, for: .horizontal)
            arrow.setContentCompressionResistancePriority(.required, for: .horizontal)
            let line = LedgerUI.stack([title, LedgerUI.spacer(), value, arrow], axis: .horizontal, spacing: 8, alignment: .center)
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: 22 + 1 / 3).isActive = true
            let press = ImportPress()
            press.hold(line, NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16))
            press.words = [title, value]
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.value])
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, .zero)
        }
    }
}

/// One of the transactions a batch is about: its title and its day.
struct LedgerUIBatchLine: LedgerUIFormContent {
    var title: String
    var date: String

    func makeContentView() -> any UIView & UIContentView { LineView(self) }

    private final class LineView: LedgerUIFormContentView<LedgerUIBatchLine> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = ImportPiece.words(content.title, LedgerType.note, .regular, .ink)
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let date = ImportPiece.words(content.date, figures: true)
            date.setContentHuggingPriority(.required, for: .horizontal)
            date.setContentCompressionResistancePriority(.required, for: .horizontal)
            pin(LedgerUI.stack([title, LedgerUI.spacer(), date], axis: .horizontal, spacing: 8, alignment: .center),
                NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16), least: 22 + 1 / 3)
        }
    }
}
#endif
