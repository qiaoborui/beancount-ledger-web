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

    func makeContentView() -> any UIView & UIContentView { WordsView(self) }

    private final class WordsView: LedgerUIFormContentView<LedgerUIFormWords> {
        private let words = LedgerAgentRowText()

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
        }

        override func fill() {
            words.isSelectable = content.selectable
            words.isUserInteractionEnabled = content.selectable
            words.attributedText = NSAttributedString(string: content.text, attributes: [
                .font: content.mono ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.note),
                .foregroundColor: UIColor.ledgerThemed(content.token),
            ])
            words.accessibilityLabel = content.text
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

// MARK: - Buttons

/// `BalancedButtonStyle`: full-width capsules, one or a few in a line.
struct LedgerUIFormButtons: LedgerUIFormContent {
    enum Variant { case outline, primary, quiet, risk }

    struct Button: Equatable {
        var id: String
        var title: String
        var symbol: String?
        var variant = Variant.outline
        var token: LedgerThemeToken?
        var enabled = true
        /// Given the button, for what opens beside it.
        var tap: LedgerUIFormAction<UIView>
    }

    var buttons: [Button]
    var insets = NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16)

    func makeContentView() -> any UIView & UIContentView { ButtonsView(self) }

    private final class ButtonsView: LedgerUIFormContentView<LedgerUIFormButtons> {
        private let row = UIStackView()

        override func build() {
            row.spacing = 10
            row.distribution = .fillEqually
            pin(row, content.insets)
        }

        override func fill() {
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
private final class LedgerUIFormCapsule: UIControl {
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
        let icon = button.symbol.map { LedgerUI.symbol($0, size: LedgerUI.font(LedgerType.body).pointSize * 1.27, weight: .medium, color: color) }
        // As a label in a list: a symbol larger than the words, in a column.
        icon?.contentMode = .center
        icon?.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let line = LedgerUI.stack([icon, title].compactMap { $0 }, axis: .horizontal, spacing: 17, alignment: .center)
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
        isEnabled = button.enabled
        alpha = resting
        isAccessibilityElement = true
        accessibilityLabel = button.title
        accessibilityIdentifier = button.id
        accessibilityTraits = button.enabled ? .button : [.button, .notEnabled]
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
                let label = LedgerUI.label(pair.label, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary), lines: 1)
                let value = LedgerUI.label(pair.value, font: pair.mono ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.body),
                                           color: .ledgerThemed(pair.token), lines: 1)
                label.setContentCompressionResistancePriority(.required, for: .horizontal)
                let row = LedgerUI.stack([label, LedgerUI.spacer(), value], axis: .horizontal, spacing: 12, alignment: .firstBaseline)
                let box = LedgerUI.padded(row, UIEdgeInsets(top: 3, left: 0, bottom: 3, right: 0))
                // VoiceOver reads the pair as one element.
                box.isAccessibilityElement = true
                box.accessibilityTraits = .staticText
                box.accessibilityLabel = LedgerUI.spoken([pair.label, pair.value])
                column.addArrangedSubview(box)
            }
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
#endif
