#if os(iOS)
import SwiftUI
import UIKit

// What the sheets over 待整理 hold, in UIKit: the category a transaction has
// now, the way to another, and the categories picked most.

/// The question, and what the answer is so far.
struct LedgerUIPendingHead: LedgerUIFormContent {
    var title: String
    var value: String

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUIPendingHead> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = ImportPiece.words(content.title, LedgerType.body, .medium, .ink, lines: 0)
            let value = ImportPiece.words(content.value, LedgerType.note, .regular, .expense, lines: 0)
            value.textAlignment = .right
            pin(LedgerUI.stack([title, LedgerUI.spacer(), value], axis: .horizontal, spacing: 8, alignment: .firstBaseline),
                NSDirectionalEdgeInsets(top: 8, leading: 0, bottom: 14, trailing: 0))
        }
    }
}

/// The category as it is, ticked; or that there is none.
struct LedgerUIPendingCategory: LedgerUIFormContent {
    var name: String
    var account: String?

    func makeContentView() -> any UIView & UIContentView { CategoryView(self) }

    private final class CategoryView: LedgerUIFormContentView<LedgerUIPendingCategory> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let name = ImportPiece.words(content.name, LedgerType.body, .regular, content.account == nil ? .meta : .ink, lines: 0)
            var line: UIView = name
            if let account = content.account {
                let path = LedgerUI.label(account, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
                let tick = LedgerUI.symbol("checkmark", size: 13, weight: .semibold, color: .ledgerThemed(.ink))
                tick.setContentHuggingPriority(.required, for: .horizontal)
                tick.setContentCompressionResistancePriority(.required, for: .horizontal)
                let words = ImportWords(LedgerUI.stack([name, path], spacing: 2), words: [name, path])
                words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                line = LedgerUI.stack([words, tick], axis: .horizontal, spacing: 12, alignment: .top)
            }
            let box = LedgerUI.padded(line, UIEdgeInsets(top: 11, left: 0, bottom: 11, right: 0))
            pin(box, .zero)
            LedgerUIFormLine.under(box, in: self)
        }
    }
}

/// A quiet line that opens more to choose from.
struct LedgerUIPendingMore: LedgerUIFormContent {
    var title: String
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { MoreView(self) }

    private final class MoreView: LedgerUIFormContentView<LedgerUIPendingMore> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = ImportPiece.words(content.title, LedgerType.note, .regular, .secondary, lines: 0)
            let arrow = LedgerUI.symbol("chevron.right", size: 12, weight: .semibold, color: .ledgerThemed(.edge))
            arrow.setContentHuggingPriority(.required, for: .horizontal)
            let press = ImportPress()
            press.hold(LedgerUI.stack([title, LedgerUI.spacer(), arrow], axis: .horizontal, spacing: 8, alignment: .center), centered: true)
            press.words = [title]
            press.accessibilityLabel = content.title
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, .zero, least: 44)
            LedgerUIFormLine.under(press, in: self)
        }
    }
}

/// Three to a line: a symbol on a square, and its name.
struct LedgerUIPresetGrid: LedgerUIFormContent {
    struct Preset: Equatable {
        var symbol: String
        var title: String
    }

    var presets: [Preset]
    var tap: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { GridView(self) }

    private final class GridView: LedgerUIFormContentView<LedgerUIPresetGrid> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let lines = stride(from: 0, to: content.presets.count, by: 3).map { start -> UIView in
                var cells: [UIView] = content.presets[start..<min(start + 3, content.presets.count)].enumerated().map { cell($1, start + $0) }
                while cells.count < 3 { cells.append(UIView()) }
                let line = LedgerUI.stack(cells, axis: .horizontal, spacing: 8)
                line.distribution = .fillEqually
                return line
            }
            pin(LedgerUI.stack(lines, spacing: 10), NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
        }

        private func cell(_ preset: Preset, _ index: Int) -> UIView {
            let square = LedgerUIWell(radius: 0)
            let icon = LedgerUI.symbol(preset.symbol, size: 16, color: .ledgerThemed(.ink))
            icon.translatesAutoresizingMaskIntoConstraints = false
            square.addSubview(icon)
            NSLayoutConstraint.activate([
                square.widthAnchor.constraint(equalToConstant: 44), square.heightAnchor.constraint(equalToConstant: 44),
                icon.centerXAnchor.constraint(equalTo: square.centerXAnchor), icon.centerYAnchor.constraint(equalTo: square.centerYAnchor),
            ])
            let title = ImportPiece.words(preset.title, LedgerType.note, .regular, .ink)
            title.textAlignment = .center
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let press = Press()
            let column = LedgerUI.stack([square, title], spacing: 6, alignment: .center)
            title.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true
            press.hold(column, NSDirectionalEdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            press.words = [title]
            press.accessibilityLabel = preset.title
            press.tap = { [weak self] in self?.content.tap.run(index) }
            return press
        }
    }

    private final class Press: LedgerUIEntryControl {
        var words: [UILabel] = []

        init() { super.init(shrinks: true) }

        required init?(coder: NSCoder) { nil }

        override var automationElements: [Any]? {
            get { words }
            set { super.automationElements = newValue }
        }
    }
}
#endif
