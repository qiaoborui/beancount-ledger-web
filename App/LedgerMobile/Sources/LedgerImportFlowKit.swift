#if os(iOS)
import SwiftUI
import UIKit

// The pages around an import's review, in UIKit: the file being read, what
// went wrong, the accounts its payment methods book to, and what was written.

/// The system's small spinner, which UIKit has only in the next size up. It
/// is the large one in large text.
@MainActor
final class LedgerUISmallWheel: UIView {
    /// How wide it is in a line that makes room for the larger one.
    static var room: CGFloat { LedgerTextSizeOverride.isLarge ? 39.5 : 14 }

    private let side: CGFloat

    init(roomy: Bool = false) {
        let large = LedgerTextSizeOverride.isLarge
        side = roomy ? Self.room : 14
        super.init(frame: .zero)
        let wheel = UIActivityIndicatorView(style: large ? .large : .medium)
        wheel.color = .ledgerThemed(.fill)
        if !large { wheel.transform = CGAffineTransform(scaleX: 0.7, y: 0.7) }
        if large, roomy { wheel.transform = CGAffineTransform(scaleX: 1.13, y: 1.13) }
        wheel.startAnimating()
        wheel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(wheel)
        NSLayoutConstraint.activate([
            wheel.centerXAnchor.constraint(equalTo: centerXAnchor),
            wheel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize { CGSize(width: side, height: side) }
}

// MARK: - The file

/// The file being imported, a step of reading it, or why it was not read.
struct LedgerUIImportNote: LedgerUIFormContent {
    enum Step { case done, running, waiting }

    var step: Step?
    var title: String
    var strong = false
    var detail: String
    /// The detail in the words' own grey rather than a caption's.
    var plain = false
    var figures = false
    var hint: String?
    var identifier: String?

    func makeContentView() -> any UIView & UIContentView { NoteView(self) }

    private final class NoteView: LedgerUIFormContentView<LedgerUIImportNote> {
        private let row = UIStackView()

        override func build() {
            row.axis = .vertical
            pin(row, NSDirectionalEdgeInsets(top: 21, leading: 16, bottom: 21, trailing: 16))
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            let waits = content.step == .waiting
            let title = ImportPiece.words(content.title, LedgerType.body, content.strong ? .semibold : waits ? .regular : .medium,
                                          waits ? .meta : .ink, lines: 0)
            let detail = ImportPiece.words(content.detail, LedgerType.note, .regular, content.plain ? .secondary : .meta, lines: 0,
                                           figures: content.figures)
            var words = [title, detail]
            if let hint = content.hint { words.append(ImportPiece.words(hint, lines: 0)) }
            let column = LedgerUI.stack(words, spacing: content.hint != nil || content.strong ? 6 : content.step == nil ? 4 : 3)
            guard let step = content.step else {
                row.addArrangedSubview(ImportWords(column, words: words, identifier: content.identifier))
                return
            }
            let mark: UIView
            switch step {
            case .done: mark = LedgerUI.symbol("checkmark.circle.fill", size: 15, color: .ledgerThemed(.ink))
            case .waiting: mark = LedgerUI.symbol("circle", size: 15, color: .ledgerThemed(.edge))
            case .running:
                mark = LedgerUISmallWheel()
            }
            NSLayoutConstraint.activate([
                mark.widthAnchor.constraint(equalToConstant: 22),
                mark.heightAnchor.constraint(equalToConstant: 20),
            ])
            row.addArrangedSubview(ImportWords(LedgerUI.stack([mark, column, LedgerUI.spacer()], axis: .horizontal, spacing: 12, alignment: .top),
                                               words: words, identifier: content.identifier))
        }
    }
}

// MARK: - Payment accounts

/// A payment method of the bill, the account it books to, and a menu to
/// change that.
struct LedgerUIImportFunding: LedgerUIFormContent {
    struct Choice: Equatable {
        var title: String
        var tap: LedgerUIFormAction<Void>
    }

    var method: String
    var title: String
    var detail: String
    /// It has no account yet.
    var waits: Bool
    var choices: [Choice]

    func makeContentView() -> any UIView & UIContentView { FundingView(self) }

    /// One element to UI tests, whose title would take its taps.
    private final class MenuButton: UIButton {
        override var automationElements: [Any]? {
            get { [] }
            set { super.automationElements = newValue }
        }
    }

    private final class FundingView: LedgerUIFormContentView<LedgerUIImportFunding> {
        private let row = UIStackView()
        private let menu = MenuButton(type: .custom)

        override func build() {
            row.axis = .horizontal
            row.spacing = 12
            row.alignment = .center
            menu.showsMenuAsPrimaryAction = true
            menu.setContentHuggingPriority(.required, for: .horizontal)
            menu.setContentCompressionResistancePriority(.required, for: .horizontal)
            NSLayoutConstraint.activate([
                menu.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
                menu.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
            row.addArrangedSubview(menu)
            pin(row, NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16), least: 48)
        }

        override func fill() {
            // The button stays: it is the source of a menu that may still be closing.
            for old in row.arrangedSubviews where old !== menu { old.removeFromSuperview() }
            let title = ImportPiece.words(content.title, LedgerType.body, .regular, .ink)
            let detail = ImportPiece.words(content.detail, LedgerType.note, .regular, content.waits ? .secondary : .meta, lines: 2)
            detail.lineBreakMode = .byTruncatingTail
            let words = ImportWords(LedgerUI.stack([title, detail], spacing: 3), words: [title, detail],
                                    identifier: "import-funding-row-\(content.method)")
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            row.insertArrangedSubview(words, at: 0)
            let word = content.waits ? String(localized: "指定") : String(localized: "更改")
            menu.setAttributedTitle(NSAttributedString(string: word, attributes: [
                .font: LedgerUI.font(LedgerType.body, content.waits ? .semibold : .regular),
                .foregroundColor: UIColor.ledgerThemed(content.waits ? .ink : .meta),
            ]), for: .normal)
            menu.accessibilityLabel = word
            menu.accessibilityIdentifier = "import-funding-menu-\(content.method)"
            rebind()
        }

        override func rebind() {
            menu.menu = UIMenu(children: content.choices.map { choice in
                UIAction(title: choice.title) { _ in choice.tap.run(()) }
            })
        }
    }
}

// MARK: - Figures

/// Figures closed by a line and one larger count, on the grey of a card.
struct LedgerUIImportSettled: LedgerUIFormContent {
    struct Line: Equatable {
        var title: String
        var value: String
    }

    var headline: String?
    var aside: String?
    var lines: [Line]
    var title: String
    var value: String
    /// Around the block, and over its last line.
    var top: CGFloat
    var bottom: CGFloat
    var headRoom: CGFloat
    var lastRoom: CGFloat
    var identifier: String?

    func makeContentView() -> any UIView & UIContentView { SettledView(self) }

    private final class SettledView: LedgerUIFormContentView<LedgerUIImportSettled> {
        private let column = UIStackView()

        override func build() {
            backgroundColor = .ledgerThemed(.sunken)
            column.axis = .vertical
            pin(column, .zero)
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            var words: [UILabel] = []
            func pair(_ title: String, _ value: UILabel, size: CGFloat, token: LedgerThemeToken) -> UIView {
                let name = ImportPiece.words(title, size, .regular, token, lines: 0)
                value.setContentCompressionResistancePriority(.required, for: .horizontal)
                value.setContentHuggingPriority(.required, for: .horizontal)
                words += [name, value]
                return LedgerUI.stack([name, value], axis: .horizontal, spacing: 16, alignment: .firstBaseline)
            }
            let whole = UIStackView()
            whole.axis = .vertical
            if let headline = content.headline {
                let name = ImportPiece.words(headline, LedgerType.note, .medium, .secondary, lines: content.aside == nil ? 0 : 1)
                words.append(name)
                var pieces: [UIView] = [name]
                if let aside = content.aside {
                    pieces.append(LedgerUI.spacer())
                    let label = ImportPiece.words(aside, figures: true)
                    label.setContentCompressionResistancePriority(.required, for: .horizontal)
                    words.append(label)
                    pieces.append(label)
                }
                let line = LedgerUI.stack(pieces, axis: .horizontal, spacing: 6, alignment: .firstBaseline)
                whole.addArrangedSubview(LedgerUI.padded(line, UIEdgeInsets(top: 0, left: 0, bottom: content.headRoom, right: 0)))
            }
            for line in content.lines {
                let value = ImportPiece.words(line.value, LedgerType.body, .regular, .ink, figures: true)
                // Amounts in several currencies go under their name in large text.
                if line.value.contains(" · "), LedgerTextSizeOverride.isLarge {
                    let name = ImportPiece.words(line.title, LedgerType.body, .regular, .secondary, lines: 0)
                    value.numberOfLines = 0
                    words += [name, value]
                    whole.addArrangedSubview(LedgerUI.padded(LedgerUI.stack([name, value], spacing: 3),
                                                             UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)))
                    continue
                }
                whole.addArrangedSubview(LedgerUI.padded(pair(line.title, value, size: LedgerType.body, token: .secondary),
                                                         UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)))
            }
            let count = ImportPiece.words(content.value, LedgerType.title, .medium, .ink, figures: true)
            let last = LedgerUI.padded(pair(content.title, count, size: LedgerType.note, token: .meta),
                                       UIEdgeInsets(top: content.lastRoom, left: 0, bottom: 0, right: 0))
            let line = UIView()
            line.backgroundColor = .ledgerThemed(.ink)
            line.translatesAutoresizingMaskIntoConstraints = false
            last.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: last.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: last.trailingAnchor),
                line.topAnchor.constraint(equalTo: last.topAnchor),
                line.heightAnchor.constraint(equalToConstant: 1),
            ])
            whole.addArrangedSubview(last)
            let box = LedgerUI.padded(whole, UIEdgeInsets(top: content.top, left: LedgerSpace.page, bottom: content.bottom, right: LedgerSpace.page))
            column.addArrangedSubview(ImportWords(box, words: words, identifier: content.identifier))
        }
    }
}

// MARK: - What was written

/// The double rule that closes an account, and what the import did. The two
/// strokes draw in from the leading edge, one a beat after the other, and the
/// words settle after them, once.
struct LedgerUIImportClosing: LedgerUIFormContent {
    /// Whether the rule has been drawn in, whichever view did it.
    @MainActor
    final class Reveal: Equatable {
        fileprivate var played = false

        nonisolated static func == (lhs: Reveal, rhs: Reveal) -> Bool { lhs === rhs }
    }

    struct Line: Equatable {
        var text: String
        var identifier: String?
    }

    var title: String
    var lines: [Line]
    var drawn: Bool
    /// None where the page is drawn from the start.
    var reveal: Reveal?

    func makeContentView() -> any UIView & UIContentView { ClosingView(self) }

    private final class ClosingView: LedgerUIFormContentView<LedgerUIImportClosing> {
        private let strokes = [UIView(), UIView()]
        private let words = UIStackView()

        override func build() {
            for stroke in strokes {
                stroke.backgroundColor = .ledgerThemed(.ink)
                NSLayoutConstraint.activate([
                    stroke.widthAnchor.constraint(equalToConstant: 40),
                    stroke.heightAnchor.constraint(equalToConstant: 1),
                ])
            }
            words.axis = .vertical
            words.spacing = 6
            let rule = LedgerUI.stack(strokes, spacing: 2, alignment: .leading)
            let column = LedgerUI.stack([rule, words])
            // As the rule's own room, and the column's.
            column.setCustomSpacing(18, after: rule)
            pin(column, NSDirectionalEdgeInsets(top: 18, leading: LedgerSpace.page, bottom: 20, trailing: LedgerSpace.page))
        }

        override func fill() {
            for old in words.arrangedSubviews { old.removeFromSuperview() }
            words.addArrangedSubview(ImportPiece.words(content.title, LedgerType.title, .medium, .ink, lines: 0))
            for line in content.lines {
                let label = ImportPiece.words(line.text, lines: 0)
                label.accessibilityIdentifier = line.identifier
                words.addArrangedSubview(label)
            }
            show()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { show() }
        }

        private func show() {
            let waits = content.drawn && content.reveal?.played == false
            let drawn = content.drawn && !waits
            // Grown from the leading end.
            let flat = CGAffineTransform(translationX: -20, y: 0).scaledBy(x: 0.001, y: 1)
            for stroke in strokes { stroke.transform = drawn ? .identity : flat }
            words.alpha = drawn ? 1 : 0
            words.transform = drawn ? .identity : CGAffineTransform(translationX: 0, y: 6)
            // The list puts its rows in place without animation, and would take this one's.
            if waits { DispatchQueue.main.async { [weak self] in self?.play() } }
        }

        private func play() {
            guard window != nil, content.drawn, let reveal = content.reveal, !reveal.played else { return }
            reveal.played = true
            for (index, stroke) in strokes.enumerated() {
                UIView.animate(withDuration: 0.28, delay: Double(index) * 0.08, options: .curveEaseInOut) { stroke.transform = .identity }
            }
            UIView.animate(withDuration: 0.3, delay: 0.2, options: .curveEaseInOut) {
                self.words.alpha = 1
                self.words.transform = .identity
            }
        }
    }
}

/// A row under what was written: a fact, or something left to do.
struct LedgerUIImportOutcome: LedgerUIFormContent {
    var title: String
    var detail: String
    var mono = false
    var busy = false
    var least: CGFloat = 56
    var identifier: String?
    var value: String?
    var tap: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { OutcomeView(self) }

    private final class OutcomeView: LedgerUIFormContentView<LedgerUIImportOutcome> {
        private let column = UIStackView()

        override func build() {
            column.axis = .vertical
            pin(column, .zero)
            LedgerUIFormLine.under(column, in: self)
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            let title = ImportPiece.words(content.title, LedgerType.body, .regular, .ink, lines: 0)
            let detail = content.mono
                ? LedgerUI.label(content.detail, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta), lines: 2)
                : ImportPiece.words(content.detail, lines: 2)
            detail.lineBreakMode = .byTruncatingTail
            var words = [title, detail]
            let names = LedgerUI.stack([title, detail], spacing: 3)
            var pieces: [UIView] = [names, LedgerUI.spacer()]
            if let text = content.value {
                let value = ImportPiece.words(text)
                value.setContentCompressionResistancePriority(.required, for: .horizontal)
                value.setContentHuggingPriority(.required, for: .horizontal)
                words.append(value)
                pieces.append(value)
            }
            if content.tap != nil { pieces.append(LedgerUI.chevron()) }
            if content.busy {
                let wheel = LedgerUISmallWheel()
                wheel.setContentHuggingPriority(.required, for: .horizontal)
                pieces.append(wheel)
            }
            let row = LedgerUI.stack(pieces, axis: .horizontal, spacing: 14, alignment: .center)
            let press = ImportPress()
            press.words = words
            press.hold(row, NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page), centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: content.least).isActive = true
            press.accessibilityIdentifier = content.identifier
            press.accessibilityLabel = LedgerUI.spoken(words.map { $0.text ?? "" })
            if content.tap == nil {
                press.isUserInteractionEnabled = false
                press.accessibilityTraits = .staticText
            } else {
                press.tap = { [weak self] in self?.content.tap?.run(()) }
            }
            column.addArrangedSubview(press)
        }
    }
}
#endif
