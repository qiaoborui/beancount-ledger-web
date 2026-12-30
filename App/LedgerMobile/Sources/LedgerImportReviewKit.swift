#if os(iOS)
import SwiftUI
import UIKit

// What an import is reviewed with, in UIKit: the entry on 逐笔确认, the rows
// of 确认各列, and what is about to be written.

// MARK: - One entry

/// How far the review is, then who, how much and when. A tap opens the
/// entry's other fields.
struct LedgerUIImportEntryHead: LedgerUIFormContent {
    var progress: Double
    var payee: String
    var amount: String
    var income: Bool
    var detail: String
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUIImportEntryHead> {
        private let bar = UIStackView()
        private let press = ImportPress()
        private let payee = UILabel()
        private let amount = UIStackView()
        private let detail = UILabel()

        override func build() {
            bar.axis = .vertical
            for label in [payee, detail] {
                label.numberOfLines = 2
                label.textAlignment = .center
            }
            let pencil = LedgerUI.symbol("pencil", size: LedgerType.note, color: .ledgerThemed(.meta))
            // Grows with the words beside it.
            pencil.image = UIImage(systemName: "pencil", withConfiguration: UIImage.SymbolConfiguration(font: LedgerUI.font(LedgerType.note)))
            let column = LedgerUI.stack([payee, amount, LedgerUI.stack([detail, pencil], axis: .horizontal, spacing: 5, alignment: .center)],
                                        spacing: LedgerSpace.tight, alignment: .center)
            press.hold(column, NSDirectionalEdgeInsets(top: LedgerSpace.section, leading: LedgerSpace.page,
                                                       bottom: LedgerSpace.section, trailing: LedgerSpace.page))
            press.tap = { [weak self] in self?.content.tap.run(()) }
            press.accessibilityHint = String(localized: "编辑日期、标题和标签")
            press.accessibilityIdentifier = "import-confirm-edit"
            let track = LedgerUI.padded(bar, UIEdgeInsets(top: LedgerSpace.small, left: LedgerSpace.page, bottom: 0, right: LedgerSpace.page))
            pin(LedgerUI.stack([track, press]), .zero)
        }

        override func fill() {
            for old in bar.arrangedSubviews { old.removeFromSuperview() }
            bar.addArrangedSubview(ImportBar(content.progress, token: .ink, ground: .well))
            LedgerUI.set(payee, content.payee, font: LedgerAgentRowType.font(LedgerType.title, .semibold, relativeTo: .title2),
                         color: .ledgerThemed(.ink))
            for old in amount.arrangedSubviews { old.removeFromSuperview() }
            let figure = ImportPiece.words(content.amount, LedgerType.hero, .medium, content.income ? .income : .ink, least: 0.5, figures: true)
            amount.addArrangedSubview(figure)
            press.words = [payee, figure, detail]
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            // Their text came with an alignment of its own.
            for label in [payee, detail] {
                label.textAlignment = .center
                label.lineBreakMode = .byTruncatingTail
            }
            press.accessibilityLabel = LedgerUI.spoken([content.payee, content.amount, content.detail])
        }
    }
}

/// Words on the page with the app's switch at their end.
struct LedgerUIImportSwitch: LedgerUIFormContent {
    var id: String
    var title: String
    var on: Bool
    var insets: NSDirectionalEdgeInsets
    var set: LedgerUIFormAction<Bool>

    func makeContentView() -> any UIView & UIContentView { SwitchView(self) }

    private final class SwitchView: LedgerUIFormContentView<LedgerUIImportSwitch> {
        private let title = UILabel()
        private let toggle = LedgerUISwitch()

        override func build() {
            title.numberOfLines = 0
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            toggle.onChange = { [weak self] on in
                self?.accessibilityValue = on ? "1" : "0"
                self?.content.set.run(on)
            }
            pin(LedgerUI.stack([title, toggle], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center), content.insets)
            isAccessibilityElement = true
            accessibilityTraits = LedgerUISwitch.traits
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body), color: .label)
            toggle.set(content.on, animated: window != nil)
            accessibilityIdentifier = content.id
            accessibilityLabel = content.title
            accessibilityValue = content.on ? "1" : "0"
        }

        override func accessibilityActivate() -> Bool {
            toggle.flip()
            return true
        }

        /// A tap in the middle of the row, where VoiceOver and tests aim, is on
        /// the words: the switch alone answers to a finger, as it did.
        override var accessibilityActivationPoint: CGPoint {
            get { UIAccessibility.convertToScreenCoordinates(toggle.frame, in: toggle.superview ?? self).middle }
            set { super.accessibilityActivationPoint = newValue }
        }
    }
}

private extension CGRect {
    var middle: CGPoint { CGPoint(x: midX, y: midY) }
}

// MARK: - A table's columns

/// A row of the table as it reads: who and when, how much and which way.
struct LedgerUIImportSample: LedgerUIFormContent {
    var title: String
    var detail: String
    var amount: String
    var out: Bool
    /// It is being read again.
    var dimmed: Bool

    func makeContentView() -> any UIView & UIContentView { SampleView(self) }

    private final class SampleView: LedgerUIFormContentView<LedgerUIImportSample> {
        private let row = UIStackView()

        override func build() {
            row.axis = .vertical
            pin(row, NSDirectionalEdgeInsets(top: 21, leading: 16, bottom: 21, trailing: 16))
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            let title = ImportPiece.words(content.title, LedgerType.body, .regular, .ink)
            let detail = ImportPiece.words(content.detail, figures: true)
            let amount = ImportPiece.words(content.amount, LedgerType.body, .regular, content.out ? .expense : .income, figures: true)
            let way = ImportPiece.words(content.out ? String(localized: "支出") : String(localized: "收入"))
            for label in [amount, way] {
                label.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
                label.setContentHuggingPriority(.required, for: .horizontal)
            }
            amount.numberOfLines = 0
            amount.lineBreakMode = .byWordWrapping
            amount.textAlignment = .right
            let names = LedgerUI.stack([title, detail], spacing: 3)
            names.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let line = LedgerUI.stack([names, LedgerUI.stack([amount, way], spacing: 3, alignment: .trailing)], axis: .horizontal,
                                      spacing: LedgerSpace.medium, alignment: .top)
            // No more than half, so that the name is read in large text too.
            amount.widthAnchor.constraint(lessThanOrEqualTo: line.widthAnchor, multiplier: 0.5, constant: -LedgerSpace.medium).isActive = true
            row.addArrangedSubview(ImportWords(line, words: [title, detail, amount, way]))
            alpha = content.dimmed ? 0.5 : 1
        }
    }
}

/// The first rows of a file as they are, which scroll sideways.
struct LedgerUIImportTable: LedgerUIFormContent {
    var header: [String]
    var rows: [[String]]

    func makeContentView() -> any UIView & UIContentView { TableView(self) }

    private final class TableView: LedgerUIFormContentView<LedgerUIImportTable> {
        private let columns = UIStackView()

        override func build() {
            columns.axis = .horizontal
            columns.spacing = 16
            columns.translatesAutoresizingMaskIntoConstraints = false
            let scroll = UIScrollView()
            scroll.addSubview(columns)
            pin(scroll, NSDirectionalEdgeInsets(top: 21, leading: 16, bottom: 21, trailing: 16))
            NSLayoutConstraint.activate([
                columns.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                columns.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                columns.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                columns.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                columns.heightAnchor.constraint(equalTo: scroll.heightAnchor),
            ])
        }

        override func fill() {
            for old in columns.arrangedSubviews { old.removeFromSuperview() }
            for (index, name) in content.header.enumerated() {
                let cells = content.rows.map { $0.indices.contains(index) ? $0[index] : "" }
                // An empty cell still takes its line.
                let labels = [ImportPiece.words(name.isEmpty ? " " : name, LedgerType.note, .regular, .ink, figures: true)]
                    + cells.map { ImportPiece.words($0.isEmpty ? " " : $0, figures: true) }
                let column = LedgerUI.stack(labels, spacing: 8, alignment: .leading)
                column.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
                columns.addArrangedSubview(column)
            }
        }
    }
}

// MARK: - What is written

/// The spending of the import over a bar of its categories, or how many
/// entries there are where nothing was spent.
struct LedgerUIImportTotal: LedgerUIFormContent, LedgerUIInsetContent {
    static let shades: [CGFloat] = [1, 0.78, 0.6, 0.45, 0.32, 0.2]

    static func shade(_ index: Int) -> UIColor {
        .ledgerThemed(.ink).withAlphaComponent(shades[min(index, shades.count - 1)])
    }

    var title: String
    var symbol: String?
    var figure: String
    var shares: [Double]
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { TotalView(self) }

    private final class TotalView: ImportColumnView<LedgerUIImportTotal> {
        override func draw() {
            let title = ImportPiece.words(content.title, lines: 0)
            let symbol = ImportPiece.words(content.symbol ?? "", LedgerType.title, .medium, .ink)
            symbol.isHidden = content.symbol == nil
            symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
            symbol.setContentHuggingPriority(.required, for: .horizontal)
            let figure = ImportPiece.words(content.figure, LedgerType.hero, .medium, .ink, least: 0.5, figures: true)
            let words = [title] + (content.symbol == nil ? [] : [symbol]) + [figure]
            let whole = LedgerUI.stack([title, LedgerUI.stack([symbol, figure], axis: .horizontal, alignment: .lastBaseline)], spacing: 2)
            if !content.shares.isEmpty {
                let bar = ShareBar(content.shares)
                whole.addArrangedSubview(bar)
                whole.setCustomSpacing(16, after: whole.arrangedSubviews[1])
            }
            column.addArrangedSubview(ImportWords(whole, words: words, identifier: "import-write-summary"))
        }
    }

    /// Each category's part, two points apart, in one capsule.
    private final class ShareBar: UIView {
        private let shares: [Double]
        private let parts: [UIView]

        init(_ shares: [Double]) {
            self.shares = shares
            parts = shares.indices.map { index in
                let part = UIView()
                part.backgroundColor = LedgerUIImportTotal.shade(index)
                return part
            }
            super.init(frame: .zero)
            layer.cornerRadius = 6
            clipsToBounds = true
            for part in parts { addSubview(part) }
            heightAnchor.constraint(equalToConstant: 12).isActive = true
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            let width = bounds.width - CGFloat(shares.count - 1) * 2
            var x: CGFloat = 0
            for (part, share) in zip(parts, shares) {
                let own = max(2, width * share)
                part.frame = CGRect(x: x, y: 0, width: own, height: bounds.height)
                x += own + 2
            }
        }
    }
}

/// Entries that still wait, and a way back to them.
struct LedgerUIImportWaiting: LedgerUIFormContent, LedgerUIInsetContent {
    var title: String
    var detail: String
    var enabled = true
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { WaitingView(self) }

    private final class WaitingView: ImportColumnView<LedgerUIImportWaiting> {
        override func draw() {
            let title = ImportPiece.words(content.title, LedgerType.body, .semibold, .ink, lines: 0)
            let detail = ImportPiece.words(content.detail, lines: 0)
            let word = ImportPiece.words(String(localized: "继续"), LedgerType.body, .medium, .onFill)
            word.setContentCompressionResistancePriority(.required, for: .horizontal)
            word.setContentHuggingPriority(.required, for: .horizontal)
            let go = LedgerUIEntryControl()
            go.hold(LedgerUIWell(color: .ledgerThemed(.fill), radius: nil))
            go.hold(word, NSDirectionalEdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18), centered: true)
            go.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            go.tap = { [weak self] in self?.content.tap.run(()) }
            go.accessibilityLabel = word.text
            go.accessibilityIdentifier = "import-continue-confirm"
            // Keeps its colour while it cannot be used.
            go.isEnabled = content.enabled
            if !content.enabled { go.accessibilityTraits = [.button, .notEnabled] }
            let names = LedgerUI.stack([title, detail], spacing: 2)
            names.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let row = LedgerUI.stack([names, go], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            let ground = LedgerAgentCardSurface()
            let side = LedgerSpace.card
            LedgerUIPins(row, in: ground, top: side, bottom: side).set(NSDirectionalEdgeInsets(top: 0, leading: side, bottom: 0, trailing: side))
            column.addArrangedSubview(ground)
        }
    }
}

/// Rows of a card: a name and a word about it, then an amount or a chevron.
struct LedgerUIImportLines: LedgerUIFormContent, LedgerUIInsetContent {
    struct Line: Equatable {
        var id: String
        /// The place of its colour in the spending bar.
        var shade: Int?
        var title: String
        var detail: String
        var value: String?
        var token = LedgerThemeToken.ink
        /// The row opens a page.
        var tap: LedgerUIFormAction<Void>?
    }

    var lines: [Line]
    /// Whether its rows open their pages now; not while the import is written.
    var enabled = true
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { LinesView(self) }

    private final class LinesView: ImportColumnView<LedgerUIImportLines> {
        override func draw() {
            let rows = LedgerUI.stack(content.lines.indices.map(row))
            let card = LedgerAgentCardSurface()
            LedgerUIPins(rows, in: card).set(.zero)
            column.addArrangedSubview(card)
        }

        private func row(_ index: Int) -> UIView {
            let line = content.lines[index]
            let title = ImportPiece.words(line.title, LedgerType.body, .medium, .ink)
            let detail = ImportPiece.words(line.detail, figures: true)
            // The longer of the two is cut, a short name never for a count.
            let long = title.intrinsicContentSize.width > detail.intrinsicContentSize.width * 2
            title.setContentCompressionResistancePriority(long ? .defaultHigh - 1 : .defaultHigh + 1, for: .horizontal)
            title.setContentHuggingPriority(.required, for: .horizontal)
            var words = [title, detail]
            let names = LedgerUI.stack([title, detail, LedgerUI.spacer()], axis: .horizontal, spacing: LedgerSpace.small, alignment: .firstBaseline)
            var pieces: [UIView] = [names]
            if let shade = line.shade {
                let dot = LedgerUIWell(color: LedgerUIImportTotal.shade(shade), radius: 3.5)
                NSLayoutConstraint.activate([
                    dot.widthAnchor.constraint(equalToConstant: 7),
                    dot.heightAnchor.constraint(equalToConstant: 7),
                ])
                pieces.insert(dot, at: 0)
            }
            if let text = line.value {
                let value = ImportPiece.words(text, LedgerType.body, .medium, line.token, figures: true)
                value.setContentCompressionResistancePriority(.required, for: .horizontal)
                value.setContentHuggingPriority(.required, for: .horizontal)
                words.append(value)
                pieces.append(value)
            }
            if line.tap != nil { pieces.append(LedgerUI.chevron()) }
            let parts = LedgerUI.stack(pieces, axis: .horizontal, spacing: 10, alignment: .center)
            let side = NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card)
            let box: UIView
            if line.tap == nil {
                let whole = UIView()
                parts.translatesAutoresizingMaskIntoConstraints = false
                whole.addSubview(parts)
                NSLayoutConstraint.activate([
                    parts.leadingAnchor.constraint(equalTo: whole.leadingAnchor, constant: side.leading),
                    whole.trailingAnchor.constraint(equalTo: parts.trailingAnchor, constant: side.trailing),
                    parts.centerYAnchor.constraint(equalTo: whole.centerYAnchor),
                    parts.topAnchor.constraint(greaterThanOrEqualTo: whole.topAnchor),
                ])
                box = ImportWords(whole, words: words)
            } else {
                let press = ImportPress()
                press.words = words
                press.hold(parts, side, centered: true)
                press.tap = { [weak self] in self?.content.lines[index].tap?.run(()) }
                press.accessibilityIdentifier = line.id
                press.accessibilityLabel = LedgerUI.spoken(words.map { $0.text ?? "" })
                press.allow(content.enabled)
                box = press
            }
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            if index > 0 { ImportPiece.rule(over: box) }
            return box
        }
    }
}
#endif
