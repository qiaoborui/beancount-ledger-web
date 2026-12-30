#if os(iOS)
import SwiftUI
import UIKit

// The editor of one entry of an import, and the page that takes a .bean
// file, in UIKit: plain rows in the system's own fonts.

// MARK: - Fields

/// `TextField` in a list, after a name where it has one, with 完成 over the
/// keyboard.
struct LedgerUISheetField: LedgerUIFormContent {
    /// What tests find the field by.
    var id: String
    var name: String?
    var placeholder: String
    var text: String
    var kind = LedgerUIFormField.Kind.words
    var content: UITextContentType?
    /// An amount: larger, its digits all as wide, at the line's end.
    var figure = false
    var enabled = true
    var done: String
    var change: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { FieldView(self) }

    private final class FieldView: LedgerUIFormContentView<LedgerUISheetField>, LedgerUIFormWriting, UITextFieldDelegate {
        private let name = UILabel()
        private let field = UITextField()
        private var row: UIStackView!
        var writing: UIView? { field.isFirstResponder ? field : nil }

        override func build() {
            row = LedgerUI.stack([name, field], axis: .horizontal, spacing: 8, alignment: .firstBaseline)
            name.setContentHuggingPriority(.required, for: .horizontal)
            name.setContentCompressionResistancePriority(.required, for: .horizontal)
            field.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.delegate = self
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.change.run(field.text ?? "")
            }, for: .editingChanged)
            let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
            let done = UIBarButtonItem(title: String(localized: "完成"), primaryAction: UIAction { [weak self] _ in
                self?.field.resignFirstResponder()
            })
            done.accessibilityIdentifier = content.done
            done.tintColor = .ledgerThemed(.fill)
            bar.items = [.flexibleSpace(), done]
            bar.sizeToFit()
            field.inputAccessoryView = bar
            pin(row, NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16), least: 22 + 1 / 3)
        }

        override func fill() {
            // In large text a value goes under its name.
            let stacks = content.name != nil && traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            row.axis = stacks ? .vertical : .horizontal
            row.alignment = stacks ? .fill : .firstBaseline
            row.spacing = stacks ? 5 : 8
            name.isHidden = content.name == nil
            LedgerUI.set(name, content.name ?? "", font: .preferredFont(forTextStyle: .body), color: .label)
            let font = UIFont.preferredFont(forTextStyle: content.figure ? .title2 : .body)
            field.font = content.figure ? .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular) : font
            field.textAlignment = content.figure ? .right : .natural
            field.textColor = .label
            // In its own font: the field shrinks a plain one.
            field.attributedPlaceholder = NSAttributedString(string: content.placeholder, attributes: [
                .font: field.font ?? font, .foregroundColor: UIColor.placeholderText,
            ])
            field.isEnabled = content.enabled
            content.kind.dress(field)
            if let type = content.content { field.textContentType = type }
            field.accessibilityIdentifier = content.id
            field.accessibilityLabel = content.name ?? content.placeholder
            rebind()
        }

        override func rebind() {
            // Setting the same words would move the caret and end a word half typed.
            if field.markedTextRange == nil, field.text != content.text { field.text = content.text }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}

/// `LabeledContent` with a name or a value in the code face, which can be
/// selected.
struct LedgerUISheetFact: LedgerUIFormContent {
    enum Face { case words, figures, code }

    var title: String
    var titleFace = Face.words
    var value: String
    var valueFace = Face.words

    func makeContentView() -> any UIView & UIContentView { FactView(self) }

    private final class FactView: LedgerUIFormContentView<LedgerUISheetFact> {
        private let row = UIStackView()

        override func build() {
            row.spacing = 8
            row.alignment = .top
            row.translatesAutoresizingMaskIntoConstraints = false
            let box = UIView()
            box.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                row.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
                row.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
            pin(box, NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16), least: 22 + 1 / 3)
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            row.axis = stacks ? .vertical : .horizontal
            row.alignment = stacks ? .leading : .top
            row.spacing = stacks ? 5 : 8
            let title = words(content.title, content.titleFace, .label, beside: !stacks)
            let value = words(content.value, content.valueFace, .secondaryLabel, beside: !stacks)
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            // A code is broken before an amount is.
            title.setContentCompressionResistancePriority(content.titleFace == .code ? .defaultLow : .defaultHigh + 1, for: .horizontal)
            value.setContentHuggingPriority(.required, for: .horizontal)
            (value as? UILabel)?.textAlignment = stacks ? .natural : .right
            row.addArrangedSubview(title)
            row.addArrangedSubview(value)
        }

        private func words(_ text: String, _ face: Face, _ color: UIColor, beside: Bool) -> UIView {
            let body = UIFont.preferredFont(forTextStyle: .body)
            guard face == .code else {
                return LedgerUI.label(text, font: face == .figures ? .monospacedDigitSystemFont(ofSize: body.pointSize, weight: .regular) : body, color: color)
            }
            let view = LedgerAgentRowText()
            view.attributedText = NSAttributedString(string: text, attributes: [.font: LedgerUI.mono(LedgerType.note), .foregroundColor: color])
            view.accessibilityLabel = text
            view.accessibilityValue = ""
            view.accessibilityTraits = .staticText
            view.textAlignment = beside && content.valueFace == .code ? .right : .natural
            // On the line of the larger words beside it: such a view has no baseline of its own.
            if beside { view.textContainerInset.top = max(0, body.ascender - LedgerUI.mono(LedgerType.note).ascender) }
            return view
        }
    }
}

/// Where the entry stands among those to go through, and the two keys to the
/// one before and the one after.
struct LedgerUIImportSteps: LedgerUIFormContent {
    var text: String
    var back: Bool
    var ahead: Bool
    var step: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { StepsView(self) }

    private final class StepsView: LedgerUIFormContentView<LedgerUIImportSteps> {
        private let words = UILabel()
        private var least: NSLayoutConstraint!
        private let keys = [("chevron.up", -1), ("chevron.down", 1)].map { name, step in (Key(name), step) }

        private final class Key: LedgerUIEntryControl {
            init(_ symbol: String) {
                super.init()
                hold(LedgerUI.symbol(symbol, size: 14, weight: .semibold, color: .ledgerThemed(.ink)), centered: true)
                NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 40), heightAnchor.constraint(equalToConstant: 36)])
            }

            required init?(coder: NSCoder) { nil }

            func allow(_ allowed: Bool) {
                isEnabled = allowed
                alpha = allowed ? 1 : 0.5
                accessibilityTraits = allowed ? .button : [.button, .notEnabled]
            }
        }

        override func build() {
            for (key, step) in keys { key.tap = { [weak self] in self?.content.step.run(step) } }
            keys[0].0.accessibilityLabel = String(localized: "上一条")
            keys[0].0.accessibilityIdentifier = "import-edit-previous"
            keys[1].0.accessibilityLabel = String(localized: "下一条")
            keys[1].0.accessibilityIdentifier = "import-edit-next"
            let pair = LedgerUI.stack(keys.map(\.0), axis: .horizontal)
            let ground = UIView()
            var host = ground
            if #available(iOS 26.0, *) {
                let effect = UIGlassEffect()
                effect.isInteractive = true
                let glass = UIVisualEffectView(effect: effect)
                glass.cornerConfiguration = .capsule()
                LedgerUIPins(glass, in: ground).set(.zero)
                host = glass.contentView
            }
            LedgerUIPins(pair, in: host).set(.zero)
            ground.setContentHuggingPriority(.required, for: .horizontal)
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let row = LedgerUI.stack([words, ground], axis: .horizontal, spacing: 12, alignment: .center)
            least = row.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
            least.isActive = true
            pin(row, NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 0))
        }

        override func fill() {
            // A row's least height grows with the text.
            least.constant = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 52 : 44 + 1 / 3
            LedgerUI.set(words, content.text, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            keys[0].0.allow(content.back)
            keys[1].0.allow(content.ahead)
        }
    }
}

// MARK: - A .bean file

/// The file whose entries are taken.
struct LedgerUIBeanFile: LedgerUIFormContent {
    var name: String
    var detail: String

    private static var symbol: UIImage? {
        UIImage(systemName: "doc.text.fill", withConfiguration: UIImage.SymbolConfiguration(textStyle: .title2))
    }

    /// Where the name starts, and the hairline over the row with it.
    static var rule: CGFloat { 16 + (symbol?.size.width ?? 0) + LedgerSpacing.md }

    func makeContentView() -> any UIView & UIContentView { FileView(self) }

    private final class FileView: LedgerUIFormContentView<LedgerUIBeanFile> {
        private let row = UIStackView()

        override func build() { pin(row, NSDirectionalEdgeInsets(top: 19, leading: 16, bottom: 19, trailing: 16)) }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            let mark = UIImageView(image: LedgerUIBeanFile.symbol)
            mark.tintColor = .ledgerThemed(.ink)
            mark.setContentHuggingPriority(.required, for: .horizontal)
            mark.setContentCompressionResistancePriority(.required, for: .horizontal)
            let name = LedgerUI.label(content.name, font: LedgerUI.systemBody(.semibold), color: .ledgerThemed(.ink))
            let detail = LedgerUI.label(content.detail, font: .preferredFont(forTextStyle: .caption2), color: .ledgerThemed(.secondary))
            row.addArrangedSubview(ImportWords(LedgerUI.stack([mark, LedgerUI.stack([name, detail], spacing: 2)], axis: .horizontal,
                                                              spacing: LedgerSpacing.md, alignment: .center), words: [name, detail]))
        }
    }
}

/// `TextEditor` in a list's row, as tall as its text.
struct LedgerUIBeanText: LedgerUIFormContent {
    var text: String
    var enabled: Bool
    var change: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { TextView(self) }

    private final class TextView: LedgerUIFormContentView<LedgerUIBeanText>, LedgerUIFormWriting, UITextViewDelegate {
        private let editor = UITextView()
        var writing: UIView? { editor.isFirstResponder ? editor : nil }
        var caret: CGRect? { editor.selectedTextRange.map { editor.caretRect(for: $0.end) } }

        override func build() {
            editor.isScrollEnabled = false
            editor.backgroundColor = .clear
            editor.textColor = .label
            editor.delegate = self
            editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
            pin(editor, NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16))
        }

        override func fill() {
            let footnote = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .footnote)
            editor.font = UIFont(descriptor: footnote.withDesign(.monospaced) ?? footnote, size: 0)
            editor.isEditable = content.enabled
            editor.accessibilityLabel = String(localized: "交易内容")
            rebind()
        }

        override func rebind() {
            if editor.markedTextRange == nil, editor.text != content.text { editor.text = content.text }
        }

        func textViewDidChange(_ textView: UITextView) {
            content.change.run(textView.text)
            // The row grows first, then the line being written comes into sight.
            DispatchQueue.main.async { [weak self] in self?.follow() }
        }

        private func follow() {
            var list = superview
            while let view = list, !(view is UICollectionView) { list = view.superview }
            guard let list = list as? UICollectionView, let caret, editor.isFirstResponder else { return }
            list.layoutIfNeeded()
            list.scrollRectToVisible(editor.convert(caret, to: list).insetBy(dx: 0, dy: -4), animated: false)
        }
    }
}

/// A button in a list's row, in the middle of it.
struct LedgerUIBeanAction: LedgerUIFormContent {
    var title: String
    var symbol: String
    var busy: String?
    var enabled: Bool
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { ActionView(self) }

    private final class ActionView: LedgerUIFormContentView<LedgerUIBeanAction> {
        private let press = ImportPress()
        private let row = UIStackView()

        override func build() {
            row.spacing = 6
            row.alignment = .center
            let box = UIView()
            row.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(row)
            NSLayoutConstraint.activate([
                row.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                row.leadingAnchor.constraint(greaterThanOrEqualTo: box.leadingAnchor),
                row.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
                row.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: 22 + 1 / 3).isActive = true
            press.hold(box, NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16))
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, .zero)
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            let color: UIColor = content.enabled ? .label : .tertiaryLabel
            let label = LedgerUI.label(content.busy ?? content.title, font: LedgerUI.systemBody(content.busy == nil ? .semibold : .regular), color: color)
            if content.busy == nil {
                let mark = UIImageView(image: UIImage(systemName: content.symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .body)))
                mark.tintColor = color
                mark.setContentHuggingPriority(.required, for: .horizontal)
                mark.setContentCompressionResistancePriority(.required, for: .horizontal)
                row.addArrangedSubview(mark)
            } else {
                row.addArrangedSubview(LedgerUISmallWheel())
            }
            row.addArrangedSubview(label)
            press.words = [label]
            press.isEnabled = content.enabled
            press.accessibilityLabel = label.text
            press.accessibilityTraits = content.enabled ? .button : [.button, .notEnabled]
        }
    }
}

extension LedgerUI {
    /// The system's body font, which a sheet's rows are set in.
    static func systemBody(_ weight: UIFont.Weight = .regular) -> UIFont {
        let body = UIFont.preferredFont(forTextStyle: .body)
        return weight == .regular ? body : .systemFont(ofSize: body.pointSize, weight: weight)
    }
}
#endif
