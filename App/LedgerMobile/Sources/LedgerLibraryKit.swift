#if os(iOS)
import SwiftUI
import UIKit

// What the ledgers' library draws in its lists: the way to start with Pilot,
// a ledger with what can be done to it, and the wheel of a list that waits.

/// A content whose row can be swiped from its end.
protocol LedgerUISwipedContent {
    @MainActor func swipe() -> UISwipeActionsConfiguration?
}

// MARK: - Starting

/// A band with a title, what it is about, and its buttons one under another.
struct LedgerUILibraryStart: LedgerUIFormContent {
    var title: String
    var note: String
    var detail: String
    var buttons: [LedgerUIFormButtons.Button]
    var insets = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 18, trailing: 20)

    func makeContentView() -> any UIView & UIContentView { StartView(self) }

    private final class StartView: LedgerUIFormContentView<LedgerUILibraryStart> {
        private let title = UILabel()
        private let note = UILabel()
        private let detail = UILabel()
        private let column = UIStackView()
        private var capsules: [any UIView & UIContentView] = []

        override func build() {
            for label in [title, note, detail] { label.numberOfLines = 0 }
            note.setContentHuggingPriority(.required, for: .horizontal)
            note.setContentCompressionResistancePriority(.required, for: .horizontal)
            column.axis = .vertical
            column.spacing = 10
            column.addArrangedSubview(LedgerUI.stack([title, note], axis: .horizontal, spacing: 8, alignment: .firstBaseline))
            column.addArrangedSubview(detail)
            let well = LedgerUIWell(radius: LedgerRound.card)
            let inside = LedgerUI.padded(column, UIEdgeInsets(top: 18, left: 16, bottom: 16, right: 16))
            inside.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(inside)
            NSLayoutConstraint.activate([
                inside.leadingAnchor.constraint(equalTo: well.leadingAnchor),
                inside.trailingAnchor.constraint(equalTo: well.trailingAnchor),
                inside.topAnchor.constraint(equalTo: well.topAnchor),
                inside.bottomAnchor.constraint(equalTo: well.bottomAnchor),
            ])
            pin(well, content.insets)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(note, content.note, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary), lineSpacing: 3)
            rebind()
        }

        override func rebind() {
            let rows = content.buttons.map { LedgerUIFormButtons(buttons: [$0], insets: .zero) }
            guard rows.count != capsules.count else {
                for (view, row) in zip(capsules, rows) { view.configuration = row }
                return
            }
            for view in capsules { view.removeFromSuperview() }
            capsules = rows.map { $0.makeContentView() }
            for view in capsules { column.addArrangedSubview(view) }
        }
    }
}

// MARK: - A ledger

/// A ledger of the library: tapped it opens, and its menu, a long press and a
/// swipe have the rest.
struct LedgerUILibraryLedger: LedgerUIFormContent, LedgerUISwipedContent {
    /// The ledger's own, which its identifiers are made of.
    var key: String
    var name: String
    /// Where it is kept, and the file it starts from.
    var place: String
    var file: String
    var enabled = true
    var open: LedgerUIFormAction<Void>
    var edit: LedgerUIFormAction<Void>
    var remove: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { LedgerView(self) }

    @MainActor func swipe() -> UISwipeActionsConfiguration? {
        guard enabled else { return nil }
        let remove = UIContextualAction(style: .destructive, title: String(localized: "删除")) { _, _, done in
            self.remove.run(())
            // The row stays until the question is answered.
            done(false)
        }
        remove.image = UIImage(systemName: "trash")
        let edit = UIContextualAction(style: .normal, title: String(localized: "编辑")) { _, _, done in
            self.edit.run(())
            done(true)
        }
        edit.image = UIImage(systemName: "pencil")
        edit.backgroundColor = .ledgerThemed(.fill)
        let swipe = UISwipeActionsConfiguration(actions: [remove, edit])
        swipe.performsFirstActionWithFullSwipe = false
        return swipe
    }

    private final class LedgerView: LedgerUIFormContentView<LedgerUILibraryLedger>, UIContextMenuInteractionDelegate {
        private let press = LibraryPress()
        private let more = UIButton(type: .system)
        private let name = UILabel()
        private let place = UILabel()
        private let dot = UILabel()
        private let file = UILabel()
        private var half: NSLayoutConstraint!

        override func build() {
            for label in [name, place, file] { label.numberOfLines = 0 }
            dot.setContentHuggingPriority(.required, for: .horizontal)
            dot.setContentCompressionResistancePriority(.required, for: .horizontal)
            place.setContentHuggingPriority(.required, for: .horizontal)
            place.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            let kept = LedgerUI.stack([place, dot, file], axis: .horizontal, spacing: 4, alignment: .center)
            let words = LedgerUI.stack([name, kept], spacing: 2)
            words.isUserInteractionEnabled = false
            words.translatesAutoresizingMaskIntoConstraints = false
            press.addSubview(words)
            press.isAccessibilityElement = true
            press.words = [name, place, file]
            press.addAction(UIAction { [weak self] _ in self?.content.open.run(()) }, for: .touchUpInside)
            var look = UIButton.Configuration.plain()
            look.image = UIImage(systemName: "ellipsis")
            look.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium, scale: .medium)
            look.contentInsets = .zero
            look.baseForegroundColor = .ledgerThemed(.ink)
            more.configuration = look
            more.showsMenuAsPrimaryAction = true
            // It does not fade under a sheet.
            more.tintAdjustmentMode = .normal
            more.accessibilityLabel = String(localized: "更多")
            // Large words share the line, so that a file's name is not broken for the place.
            half = place.widthAnchor.constraint(lessThanOrEqualTo: words.widthAnchor, multiplier: 0.5, constant: -8)
            let row = LedgerUI.stack([press, more], axis: .horizontal, alignment: .center)
            NSLayoutConstraint.activate([
                words.leadingAnchor.constraint(equalTo: press.leadingAnchor),
                words.trailingAnchor.constraint(equalTo: press.trailingAnchor, constant: -8),
                words.centerYAnchor.constraint(equalTo: press.centerYAnchor),
                words.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor),
                press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                more.widthAnchor.constraint(equalToConstant: 44),
                more.heightAnchor.constraint(equalToConstant: 44),
            ])
            // Two points over and under the row, in the middle of a list's least height.
            let box = LedgerUI.padded(row, UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0))
            box.translatesAutoresizingMaskIntoConstraints = false
            let space = UIView()
            space.addSubview(box)
            NSLayoutConstraint.activate([
                box.leadingAnchor.constraint(equalTo: space.leadingAnchor),
                box.trailingAnchor.constraint(equalTo: space.trailingAnchor),
                box.centerYAnchor.constraint(equalTo: space.centerYAnchor),
                box.topAnchor.constraint(greaterThanOrEqualTo: space.topAnchor),
            ])
            pin(space, NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20), least: LedgerUIFormStyle.plain.leastRow)
            LedgerUIFormLine.under(box, in: self)
            addInteraction(UIContextMenuInteraction(delegate: self))
        }

        override func fill() {
            LedgerUI.set(name, content.name, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            LedgerUI.set(place, content.place, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(dot, "·", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(file, content.file, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
            half.isActive = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            press.isEnabled = content.enabled
            press.alpha = content.enabled ? 1 : 0.5
            press.accessibilityIdentifier = "local-ledger-\(content.key)"
            press.accessibilityLabel = LedgerUI.spoken([content.name, content.place, content.file])
            press.accessibilityTraits = content.enabled ? .button : [.button, .notEnabled]
            // What a swipe has, for who cannot swipe.
            press.accessibilityCustomActions = content.enabled ? [
                UIAccessibilityCustomAction(name: String(localized: "编辑")) { [weak self] _ in
                    self?.content.edit.run(())
                    return true
                },
                UIAccessibilityCustomAction(name: String(localized: "删除")) { [weak self] _ in
                    self?.content.remove.run(())
                    return true
                },
            ] : nil
            more.isUserInteractionEnabled = content.enabled
            more.alpha = content.enabled ? 1 : 0.5
            more.accessibilityTraits = content.enabled ? .button : [.button, .notEnabled]
            more.accessibilityIdentifier = "local-ledger-menu-\(content.key)"
            more.menu = menu()
        }

        /// It asks for the content as it is then, so it need not be made again.
        private func menu() -> UIMenu {
            let open = UIAction(title: String(localized: "打开账本"), image: UIImage(systemName: "arrow.right.circle")) { [weak self] _ in
                self?.content.open.run(())
            }
            let edit = UIAction(title: String(localized: "编辑信息"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                self?.content.edit.run(())
            }
            let remove = UIAction(title: String(localized: "删除账本"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.content.remove.run(())
            }
            return UIMenu(children: [open, edit, UIMenu(options: .displayInline, children: [remove])])
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard content.enabled else { return nil }
            return UIContextMenuConfiguration(actionProvider: { [weak self] _ in self?.menu() })
        }
    }
}

/// A row's own button, whose words tests still find.
@MainActor
private final class LibraryPress: UIControl {
    var words: [UIView] = []

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : isEnabled ? 1 : 0.5 } }

    override var automationElements: [Any]? {
        get { words }
        set {}
    }
}

// MARK: - Waiting

/// `ProgressView` with its words, as a list has it.
struct LedgerUILibraryWait: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { WaitView(self) }

    private final class WaitView: LedgerUIFormContentView<LedgerUILibraryWait> {
        private let wheel = UIActivityIndicatorView(style: .medium)
        private let words = UILabel()

        override func build() {
            words.numberOfLines = 0
            words.textAlignment = .center
            wheel.color = .ledgerThemed(.fill)
            wheel.startAnimating()
            // The wheel over the middle of its words, which start where a row's do.
            let column = LedgerUI.stack([wheel, words], spacing: 6 + 2 / 3, alignment: .center)
            let line = LedgerUI.stack([column, LedgerUI.spacer()], axis: .horizontal)
            pin(line, NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16))
        }

        override func fill() {
            LedgerUI.set(words, content.text, font: .preferredFont(forTextStyle: .body), color: .secondaryLabel)
            // A cell taken again has stopped it.
            wheel.startAnimating()
        }
    }
}
#endif
