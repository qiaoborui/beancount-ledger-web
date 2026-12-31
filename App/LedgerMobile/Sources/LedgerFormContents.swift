#if os(iOS)
import SwiftUI
import UIKit

// What a form's row can hold beside the usual title and value: a button, a
// card of figures, a line of choices, words. Each is a content configuration
// that knows whether it changed.

protocol LedgerUIFormContent: UIContentConfiguration, Equatable {}

extension LedgerUIFormContent {
    func updated(for state: any UIConfigurationState) -> Self { self }

    func same(as other: any LedgerUIFormContent) -> Bool { (other as? Self) == self }
}

/// A content view over its configuration: `fill` draws it, first and after.
@MainActor
class LedgerUIFormContentView<Content: LedgerUIFormContent>: UIView, UIContentView {
    var content: Content { didSet { if content != oldValue { fill() } else { rebind() } } }

    var configuration: any UIContentConfiguration {
        get { content }
        set { if let next = newValue as? Content { content = next } }
    }

    init(_ content: Content) {
        self.content = content
        super.init(frame: .zero)
        build()
        fill()
    }

    required init?(coder: NSCoder) { nil }

    func supports(_ configuration: any UIContentConfiguration) -> Bool { configuration is Content }

    /// Lays the view out once.
    func build() {}
    /// Draws what changes.
    func fill() {}
    /// Drawn alike, though what it does is new; `content` already has it.
    func rebind() {}

    /// Lays `view` in with these insets; the foot gives way to an estimate.
    func pin(_ view: UIView, _ insets: NSDirectionalEdgeInsets, least: CGFloat = 0) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        let foot = bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: insets.bottom)
        foot.priority = .init(999)
        // The list asks for a size without a height, at `fittingSizeLevel`:
        // a view with no height of its own would answer an endless one.
        let shrink = view.heightAnchor.constraint(equalToConstant: 0)
        shrink.priority = .init(60)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.leading),
            trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: insets.trailing),
            view.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            view.heightAnchor.constraint(greaterThanOrEqualToConstant: least),
            foot, shrink,
        ])
    }
}

/// A content that is set in from its edges where it is among others.
protocol LedgerUIInsetContent {
    var insets: NSDirectionalEdgeInsets { get }
}

/// A view whose insets are laid once: it does not take a content with others.
@MainActor
class LedgerUIInsetContentView<Content: LedgerUIFormContent & LedgerUIInsetContent>: LedgerUIFormContentView<Content> {
    override func supports(_ configuration: any UIContentConfiguration) -> Bool {
        (configuration as? Content)?.insets == content.insets
    }
}

// MARK: - Words

/// Words of the page's own, which may be long, and may be selected.
struct LedgerUIFormWords: LedgerUIFormContent {
    var text: String
    var token = LedgerThemeToken.meta
    var mono = false
    var selectable = false
    var insets = NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16)
    var least: CGFloat = 0
    /// Taller words scroll inside this height.
    var most: CGFloat?
    /// A hairline under the words, between the row's margins.
    var underlined = false
    var size = LedgerType.note
    /// What the words grow with.
    var style = UIFont.TextStyle.body
    var centered = false
    /// The words are a title.
    var strong = false
    /// Its digits are all as wide.
    var figures = false
    /// What tests find the words by.
    var identifier: String?
    /// In the system's body font.
    var typed = false

    func makeContentView() -> any UIView & UIContentView { WordsView(self) }

    private final class WordsView: LedgerUIFormContentView<LedgerUIFormWords> {
        private let words = LedgerAgentRowText()

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard let next = configuration as? LedgerUIFormWords else { return false }
            return next.insets == content.insets && next.least == content.least && next.most == content.most
                && next.underlined == content.underlined
        }

        override func build() {
            let box = UIView()
            if let most = content.most {
                let scroll = UIScrollView()
                scroll.addSubview(words)
                for view in [words, scroll] { view.translatesAutoresizingMaskIntoConstraints = false }
                let whole = scroll.heightAnchor.constraint(equalTo: words.heightAnchor)
                whole.priority = .defaultHigh
                NSLayoutConstraint.activate([
                    words.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                    words.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                    words.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                    words.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                    words.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
                    scroll.heightAnchor.constraint(lessThanOrEqualToConstant: most), whole,
                ])
                pin(scroll, content.insets, least: content.least)
                return
            }
            words.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(words)
            NSLayoutConstraint.activate([
                words.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                words.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                words.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                words.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
            ])
            pin(box, content.insets, least: content.least)
            if content.underlined { LedgerUIFormLine.under(box, in: self) }
        }

        override func fill() {
            words.isSelectable = content.selectable
            words.isUserInteractionEnabled = content.selectable
            let lines = NSMutableParagraphStyle()
            lines.lineBreakStrategy = .standard
            words.attributedText = NSAttributedString(string: content.text, attributes: [
                .font: content.typed ? UIFont.preferredFont(forTextStyle: .body) : content.mono ? LedgerUI.mono(content.size)
                    : content.figures ? LedgerUI.font(content.size).ledgerMonospacedDigits : LedgerAgentRowType.font(content.size, content.strong ? .semibold : .regular, relativeTo: content.style),
                .foregroundColor: UIColor.ledgerThemed(content.token),
                .paragraphStyle: lines,
            ])
            words.textAlignment = content.centered ? .center : .natural
            words.accessibilityLabel = content.text
            words.accessibilityIdentifier = content.identifier
            words.accessibilityValue = ""
            words.accessibilityTraits = .staticText
        }
    }
}

// MARK: - Text pages

/// A page of plain text files, one after another, that can be selected.
@MainActor
final class LedgerUITextPageController: UIViewController, LedgerUIKitTopInset {
    struct Part: Equatable {
        var heading: String?
        var text: String
    }

    var swiftUITop: CGFloat = 0 { didSet { if swiftUITop != oldValue { fitTop() } } }
    private let page = UITextView()
    private let identifier: String
    private var shown: ([Part], DynamicTypeSize)?

    init(identifier: String) {
        self.identifier = identifier
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ledgerThemed(.page)
        page.isEditable = false
        page.backgroundColor = .clear
        page.alwaysBounceVertical = true
        page.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        page.textContainer.lineFragmentPadding = 0
        page.accessibilityIdentifier = identifier
        page.frame = view.bounds
        page.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(page)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fitTop()
    }

    func show(_ parts: [Part], typeSize: DynamicTypeSize) {
        loadViewIfNeeded()
        guard shown?.0 != parts || shown?.1 != typeSize else { return }
        shown = (parts, typeSize)
        let text = NSMutableAttributedString()
        func add(_ string: String, _ token: LedgerThemeToken, before: CGFloat) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacingBefore = before
            paragraph.lineBreakStrategy = .standard
            text.append(NSAttributedString(string: string, attributes: [
                .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(token), .paragraphStyle: paragraph,
            ]))
        }
        for (index, part) in parts.enumerated() {
            if index > 0 { add("\n", .secondary, before: 0) }
            if let heading = part.heading { add(heading + "\n", .ink, before: index == 0 ? 0 : 20) }
            add(part.text, .secondary, before: 0)
        }
        page.attributedText = text
    }
}

extension LedgerUI {
    /// The system's share sheet, from `source` on an iPad.
    static func share(_ items: [Any], from source: UIView) {
        var responder: UIResponder? = source
        while let next = responder, !(next is UIViewController) { responder = next.next }
        guard let controller = responder as? UIViewController else { return }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = source
        sheet.popoverPresentationController?.sourceRect = source.bounds
        controller.present(sheet, animated: true)
    }
}

// MARK: - A text to edit

/// A whole text in one field, as `TextEditor` has it.
@MainActor
final class LedgerUITextEditorController: UIViewController, LedgerUIKitTopInset, UITextViewDelegate {
    var swiftUITop: CGFloat = 0 { didSet { if swiftUITop != oldValue { fitTop() } } }
    var onChange: (String) -> Void = { _ in }
    private let editor = UITextView()
    private let identifier: String
    private var typeSize: DynamicTypeSize?

    init(identifier: String) {
        self.identifier = identifier
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ledgerThemed(.page)
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        editor.backgroundColor = .clear
        editor.textColor = .label
        editor.tintColor = .ledgerThemed(.fill)
        editor.autocapitalizationType = .none
        editor.autocorrectionType = .no
        editor.alwaysBounceVertical = true
        editor.keyboardDismissMode = .interactive
        editor.delegate = self
        editor.accessibilityIdentifier = identifier
        editor.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(editor)
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            editor.topAnchor.constraint(equalTo: view.topAnchor),
            editor.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fitTop()
    }

    func show(_ text: String, editable: Bool, typeSize: DynamicTypeSize) {
        loadViewIfNeeded()
        if self.typeSize != typeSize {
            self.typeSize = typeSize
            // The text style's own design keeps the style's line height.
            let body = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .body)
            editor.font = UIFont(descriptor: body.withDesign(.monospaced) ?? body, size: 0)
        }
        // Setting the same text would move the caret and end a word half typed.
        if editor.markedTextRange == nil, editor.text != text { editor.text = text }
        if editor.isEditable != editable { editor.isEditable = editable }
    }

    func textViewDidChange(_ textView: UITextView) { onChange(textView.text) }
}

// MARK: - Buttons

/// `BalancedButtonStyle`: full-width capsules, one or a few in a line.
struct LedgerUIFormButtons: LedgerUIFormContent {
    enum Variant { case outline, primary, quiet, risk }

    struct Button: Equatable {
        var id: String
        var title: String
        var symbol: String?
        /// The symbol is as in a list: larger than the words, in a column.
        var listed = true
        var variant = Variant.outline
        var token: LedgerThemeToken?
        var enabled = true
        /// Does nothing for now, and looks no different.
        var held = false
        /// A wheel in place of its words.
        var busy = false
        /// It shows its symbol alone.
        var bare = false
        /// Given the button, for what opens beside it.
        var tap: LedgerUIFormAction<UIView>
    }

    var buttons: [Button]
    var insets = NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16)
    /// Between two of them.
    var spacing: CGFloat = 10

    func makeContentView() -> any UIView & UIContentView { ButtonsView(self) }

    private final class ButtonsView: LedgerUIFormContentView<LedgerUIFormButtons> {
        private let row = UIStackView()

        override func build() {
            row.distribution = .fillEqually
            pin(row, content.insets)
        }

        override func fill() {
            row.spacing = content.spacing
            for view in row.arrangedSubviews { view.removeFromSuperview() }
            for (index, button) in content.buttons.enumerated() {
                let view = LedgerUIFormCapsule(button) { [weak self] source in
                    guard let self, content.buttons.indices.contains(index) else { return }
                    content.buttons[index].tap.run(source)
                }
                row.addArrangedSubview(view)
            }
        }
    }
}

@MainActor
final class LedgerUIFormCapsule: UIControl {
    private let resting: CGFloat

    init(_ button: LedgerUIFormButtons.Button, tap: @escaping (UIView) -> Void) {
        resting = button.enabled ? 1 : 0.38
        super.init(frame: .zero)
        let color: UIColor = switch button.variant {
        case .outline: .ledgerThemed(button.token ?? .ink)
        case .primary: .ledgerThemed(button.token ?? .onFill)
        case .quiet: .ledgerThemed(button.token ?? .secondary)
        case .risk: .ledgerThemed(button.token ?? .expense)
        }
        let ground: UIColor = switch button.variant {
        case .outline: .ledgerThemed(.sunken)
        case .primary: .ledgerThemed(.fill)
        case .quiet, .risk: .clear
        }
        let capsule = LedgerUIWell(color: ground, radius: nil)
        if button.variant == .risk {
            capsule.layer.borderWidth = 1
            capsule.layer.borderColor = UIColor.ledgerThemed(.ruleStrong).resolvedColor(with: traitCollection).cgColor
            capsule.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIWell, _) in
                view.layer.borderColor = UIColor.ledgerThemed(.ruleStrong).resolvedColor(with: view.traitCollection).cgColor
            }
        }
        let title = LedgerUI.label(button.title, font: LedgerUI.font(LedgerType.body, .medium), color: color)
        title.textAlignment = .center
        // The words fade against their capsule as well as with it.
        if button.variant == .primary { title.alpha = button.enabled ? 1 : 0.38 }
        let icon = button.symbol.map { LedgerUI.symbol($0, size: LedgerUI.font(LedgerType.body).pointSize * (button.listed ? 1.27 : button.bare ? 16 / LedgerType.body : 1), weight: .medium, color: color) }
        icon?.contentMode = .center
        title.isHidden = button.bare
        if button.listed { icon?.widthAnchor.constraint(equalToConstant: 22).isActive = true }
        let line = LedgerUI.stack([icon, title].compactMap { $0 }, axis: .horizontal, spacing: button.listed ? 17 : 8, alignment: .center)
        for view in [capsule, line] {
            view.isUserInteractionEnabled = false
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            capsule.leadingAnchor.constraint(equalTo: leadingAnchor),
            capsule.trailingAnchor.constraint(equalTo: trailingAnchor),
            capsule.topAnchor.constraint(equalTo: topAnchor),
            capsule.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.centerXAnchor.constraint(equalTo: centerXAnchor),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 18),
            line.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
        ])
        if button.busy {
            title.isHidden = true
            let wheel = UIActivityIndicatorView(style: .medium)
            wheel.color = color
            wheel.startAnimating()
            wheel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(wheel)
            NSLayoutConstraint.activate([wheel.centerXAnchor.constraint(equalTo: centerXAnchor), wheel.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }
        isEnabled = button.enabled && !button.held
        alpha = resting
        isAccessibilityElement = true
        accessibilityLabel = button.title
        accessibilityIdentifier = button.id
        accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            tap(self)
        }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.75 : resting } }
}

// MARK: - A card of figures

/// `balancedBand(lead:)` with its pairs of a name and a value.
struct LedgerUIFormKeys: LedgerUIFormContent {
    struct Pair: Equatable {
        var label: String
        var value: String
        var token = LedgerThemeToken.ink
        var mono = false
        /// The value's lines; 0 for as many as it takes.
        var lines = 1
        /// The value drawn as an amount, beside a label as large as it.
        var figure: NSAttributedString?
    }

    var pairs: [Pair]
    var insets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 18, trailing: 16)

    func makeContentView() -> any UIView & UIContentView { KeysView(self) }

    private final class KeysView: LedgerUIFormContentView<LedgerUIFormKeys> {
        private let column = UIStackView()

        override func build() {
            column.axis = .vertical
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
            for view in column.arrangedSubviews { view.removeFromSuperview() }
            for pair in content.pairs {
                let label = LedgerUI.label(pair.label, font: LedgerUI.font(pair.figure != nil ? LedgerType.body : LedgerType.note), color: .ledgerThemed(.secondary), lines: 1)
                let value = LedgerUI.label(pair.value, font: pair.mono ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.body),
                                           color: .ledgerThemed(pair.token), lines: pair.lines)
                if let figure = pair.figure { value.attributedText = figure }
                label.setContentCompressionResistancePriority(.required, for: .horizontal)
                let row = LedgerUI.stack([label, LedgerUI.spacer(), value], axis: .horizontal, spacing: 12, alignment: .firstBaseline)
                // VoiceOver reads the pair as one element; tests still find its words.
                let box = PairView(words: [label, value])
                let pins = LedgerUIPins(row, in: box)
                pins.set(.zero, top: 3, bottom: 3)
                box.isAccessibilityElement = true
                box.accessibilityTraits = .staticText
                box.accessibilityLabel = LedgerUI.spoken([pair.label, pair.value])
                column.addArrangedSubview(box)
            }
        }
    }

    private final class PairView: UIView {
        private let words: [UILabel]

        init(words: [UILabel]) {
            self.words = words
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override var automationElements: [Any]? {
            get { words }
            set {}
        }
    }
}

// MARK: - Choices in a line

/// Capsules of which any number can be on, across the row.
struct LedgerUIFormChips: LedgerUIFormContent {
    struct Chip: Equatable {
        var title: String
        var on: Bool
    }

    var chips: [Chip]
    var toggle: LedgerUIFormAction<Int>
    var insets = NSDirectionalEdgeInsets(top: 21, leading: 16, bottom: 21, trailing: 16)

    func makeContentView() -> any UIView & UIContentView { ChipsView(self) }

    private final class ChipsView: LedgerUIFormContentView<LedgerUIFormChips> {
        private let row = UIStackView()

        override func build() {
            row.spacing = 6
            row.distribution = .fillEqually
            pin(row, content.insets, least: 32)
        }

        override func fill() {
            for view in row.arrangedSubviews { view.removeFromSuperview() }
            for (index, chip) in content.chips.enumerated() {
                row.addArrangedSubview(LedgerUIFormChip(chip) { [weak self] in self?.content.toggle.run(index) })
            }
        }
    }
}

@MainActor
private final class LedgerUIFormChip: UIControl {
    init(_ chip: LedgerUIFormChips.Chip, tap: @escaping () -> Void) {
        super.init(frame: .zero)
        // The ring lies half over the capsule, as a stroke does.
        let capsule = LedgerUIWell(color: chip.on ? .ledgerThemed(.mark) : .clear, radius: nil)
        let ring = LedgerUIWell(color: .clear, radius: nil)
        ring.layer.borderWidth = 1
        ring.layer.borderColor = UIColor.ledgerThemed(.rule).resolvedColor(with: traitCollection).cgColor
        ring.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIWell, _) in
            view.layer.borderColor = UIColor.ledgerThemed(.rule).resolvedColor(with: view.traitCollection).cgColor
        }
        let title = LedgerUI.label(chip.title, font: LedgerUI.font(LedgerType.note, chip.on ? .medium : .regular),
                                   color: chip.on ? .ledgerThemed(.onMark) : .ledgerThemed(.ink))
        title.textAlignment = .center
        for (view, out) in [(capsule, -0.5), (ring, 0.5), (title, 0)] as [(UIView, CGFloat)] {
            view.isUserInteractionEnabled = false
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -out),
                view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: out),
                view.topAnchor.constraint(equalTo: topAnchor, constant: -out),
                view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: out),
            ])
        }
        heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        isAccessibilityElement = true
        accessibilityLabel = chip.title
        accessibilityTraits = chip.on ? [.button, .selected] : .button
        addAction(UIAction { _ in tap() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
}

// MARK: - Fields

/// A row that can be written in.
@MainActor
protocol LedgerUIFormWriting: UIView {
    /// The field that is being written in.
    var writing: UIView? { get }
    /// The part of it to keep in sight, where the field can be taller than the page.
    var caret: CGRect? { get }
}

extension LedgerUIFormWriting {
    var caret: CGRect? { nil }
}

/// A field to write in, under its name where the page gives it one.
struct LedgerUIFormField: LedgerUIFormContent {
    enum Kind { case words, name, code, address, secret, capitals, amount, ascii }

    /// What tests find the field by.
    var id: String
    /// Over the field.
    var label: String?
    var placeholder: String
    var text: String
    var kind = Kind.words
    var mono = false
    var size: CGFloat = LedgerType.body
    /// A strong line under the field.
    var underlined = false
    var enabled = true
    var insets = NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16)
    /// 完成 on the keyboard does this.
    var submit: LedgerUIFormAction<Void>?
    var change: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { FieldView(self) }

    private final class FieldView: LedgerUIFormContentView<LedgerUIFormField>, LedgerUIFormWriting, UITextFieldDelegate {
        private let label = UILabel()
        private let field = UITextField()
        var writing: UIView? { field.isFirstResponder ? field : nil }

        override func build() {
            label.isAccessibilityElement = true
            let line = LedgerUI.padded(field, UIEdgeInsets(top: 0, left: 0, bottom: content.underlined ? 10 : 0, right: 0))
            let column = LedgerUI.stack([label, line], spacing: 2)
            pin(column, content.insets, least: content.label == nil ? 22 + 1 / 3 : 0)
            if content.underlined { LedgerUIFormLine.under(column, in: self, strong: true) }
            field.delegate = self
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.change.run(field.text ?? "")
            }, for: .editingChanged)
        }

        override func fill() {
            label.isHidden = content.label == nil
            LedgerUI.set(label, content.label ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            field.font = content.mono ? LedgerUI.mono(content.size) : LedgerUI.font(content.size)
            field.textColor = .ledgerThemed(.ink)
            field.placeholder = content.placeholder
            field.isEnabled = content.enabled
            content.kind.dress(field)
            field.returnKeyType = content.submit == nil ? .default : .done
            field.accessibilityIdentifier = content.id
            field.accessibilityLabel = content.label ?? content.placeholder
            // Setting the same words would move the caret and end a word half typed.
            if field.text != content.text { field.text = content.text }
        }

        override func rebind() {
            // A page may turn a change down; the field then says what it kept.
            if field.markedTextRange == nil, field.text != content.text { field.text = content.text }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            content.submit?.run(())
            return true
        }
    }
}

extension LedgerUIFormField.Kind {
    /// The keyboard a field of this kind brings up.
    @MainActor
    func dress(_ field: UITextField) {
        field.isSecureTextEntry = self == .secret
        field.keyboardType = switch self {
        case .address: .URL
        case .amount: .decimalPad
        case .ascii: .asciiCapable
        default: .default
        }
        field.textContentType = switch self {
        case .address: .URL
        case .secret: .password
        default: nil
        }
        field.autocapitalizationType = switch self {
        case .words, .name: .sentences
        case .capitals: .allCharacters
        default: .none
        }
        field.autocorrectionType = self == .words ? .default : .no
    }
}

/// A hairline in the page's own colours, under a row's content.
@MainActor
enum LedgerUIFormLine {
    static func under(_ view: UIView, in box: UIView, strong: Bool = false) {
        let line = UIView()
        line.backgroundColor = .ledgerThemed(strong ? .ruleStrong : .rule)
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: strong ? 1 : 0.5),
        ])
    }
}

// MARK: - Facts

/// `LabeledContent`: a name, and its value in the system's grey.
struct LedgerUIFormFact: LedgerUIFormContent {
    var title: String
    var value: String
    var mono = false
    var insets = NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16)

    func makeContentView() -> any UIView & UIContentView { FactView(self) }

    private final class FactView: LedgerUIFormContentView<LedgerUIFormFact> {
        private let title = UILabel()
        private let value = UILabel()

        override func build() {
            title.numberOfLines = 0
            value.numberOfLines = 0
            value.textAlignment = .right
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = LedgerUI.stack([title, LedgerUI.spacer(), value], axis: .horizontal, spacing: 8, alignment: .firstBaseline)
            pin(row, content.insets, least: 22 + 1 / 3)
            isAccessibilityElement = true
            accessibilityTraits = .staticText
        }

        override func fill() {
            let font = content.mono ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.body)
            LedgerUI.set(title, content.title, font: font, color: .label)
            LedgerUI.set(value, content.value, font: font, color: .secondaryLabel)
            accessibilityLabel = LedgerUI.spoken([content.title, content.value])
        }
    }
}

// MARK: - Entries

/// `.row row--tap`: a title over its detail, a value or a chevron, and a
/// hairline between the page's margins.
struct LedgerUIFormEntry: LedgerUIFormContent {
    var id: String?
    var title: String
    var monoTitle = false
    var detail: String?
    var monoDetail = false
    var value: String?
    var chevron = false
    var enabled = true
    /// A row of the ledger library: drawn faint while it cannot be used, with
    /// more space before the chevron, and no more than its words when they are tall.
    var library = false
    /// In the middle of a row of a plain list's least height.
    var insets = NSDirectionalEdgeInsets(top: 4 + 1 / 6, leading: 20, bottom: 4 + 1 / 6, trailing: 20)
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { EntryView(self) }

    private final class EntryView: LedgerUIFormContentView<LedgerUIFormEntry> {
        private let press = LedgerUIFormPress()
        private let title = UILabel()
        private let detail = UILabel()
        private let value = UILabel()
        private let chevron = LedgerUI.symbol("chevron.right", size: 12, weight: .semibold, color: .ledgerThemed(.edge))
        private var line: UIStackView!

        override func build() {
            let words = LedgerUI.stack([title, detail], spacing: 2)
            // The value sits on the title's line, not at the middle of both.
            line = LedgerUI.stack([words, value], axis: .horizontal, spacing: 12)
            // The symbol's own box sits a point high in a line.
            chevron.transform = CGAffineTransform(translationX: 0, y: content.library ? 1 / 3 : 1)
            let row = LedgerUI.stack([line, chevron], axis: .horizontal, spacing: content.library ? 32 : 12, alignment: .center)
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            for view in [value, chevron] as [UIView] {
                view.setContentHuggingPriority(.required, for: .horizontal)
                view.setContentCompressionResistancePriority(.required, for: .horizontal)
            }
            title.numberOfLines = 0
            detail.numberOfLines = 0
            row.isUserInteractionEnabled = false
            row.translatesAutoresizingMaskIntoConstraints = false
            press.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: press.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: press.trailingAnchor),
                row.centerYAnchor.constraint(equalTo: press.centerYAnchor),
                row.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor),
            ])
            if content.library {
                let space = UIView()
                press.translatesAutoresizingMaskIntoConstraints = false
                space.addSubview(press)
                NSLayoutConstraint.activate([
                    press.leadingAnchor.constraint(equalTo: space.leadingAnchor),
                    press.trailingAnchor.constraint(equalTo: space.trailingAnchor),
                    press.centerYAnchor.constraint(equalTo: space.centerYAnchor),
                    press.topAnchor.constraint(greaterThanOrEqualTo: space.topAnchor),
                    press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                ])
                pin(space, NSDirectionalEdgeInsets(top: 0, leading: content.insets.leading, bottom: 0, trailing: content.insets.trailing),
                    least: 44 + content.insets.top + content.insets.bottom)
            } else {
                pin(press, content.insets, least: 44)
            }
            LedgerUIFormLine.under(press, in: self)
            press.isAccessibilityElement = true
            press.addAction(UIAction { [weak self] _ in self?.content.tap.run(()) }, for: .touchUpInside)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: content.monoTitle ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.body),
                         color: .ledgerThemed(.ink))
            detail.isHidden = content.detail == nil
            LedgerUI.set(detail, content.detail ?? "", font: content.monoDetail ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.note),
                         color: .ledgerThemed(.meta))
            value.isHidden = content.value == nil
            line.alignment = content.value == nil ? .center : .firstBaseline
            LedgerUI.set(value, content.value ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            chevron.isHidden = !content.chevron
            press.isEnabled = content.enabled
            alpha = content.library && !content.enabled ? 0.5 : 1
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.detail ?? "", content.value ?? ""])
            press.accessibilityTraits = content.enabled ? .button : [.button, .notEnabled]
        }
    }
}

@MainActor
private final class LedgerUIFormPress: UIControl {
    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
}
#endif
