#if os(iOS)
import Combine
import SwiftUI
import UIKit

// The UIKit side of the card surfaces (`LedgerCardSurfaces.swift`) and of the
// pages that hold them, for Pilot 设置 and 记忆: the same cards, wells, pills,
// segments and rows, drawn by UIKit. The pages keep SwiftUI's navigation
// stack and bar (the app's other pages push and are pushed beside them); what
// is under the bar is a UIKit controller (`LedgerUIKitPage`).

enum LedgerUIPalette {
    /// `LedgerCardPalette.surface`.
    static let surface = UIColor.ledgerThemed(.sunken)
    /// `LedgerCardPalette.well`, and the pressed fill.
    static let well = UIColor.ledgerThemed(.selected)
}

@MainActor
enum LedgerUI {
    static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        LedgerAgentRowType.font(size, weight)
    }

    static func mono(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        .monospacedSystemFont(ofSize: LedgerTextSizeOverride.scaledValue(size, style: .footnote), weight: weight)
    }

    static func label(_ text: String = "", font: UIFont, color: UIColor, lines: Int = 0, lineSpacing: CGFloat = 0,
                      tracking: CGFloat = 0) -> UILabel {
        let label = UILabel()
        label.numberOfLines = lines
        set(label, text, font: font, color: color, lineSpacing: lineSpacing, tracking: tracking)
        return label
    }

    static func set(_ label: UILabel, _ text: String, font: UIFont, color: UIColor, lineSpacing: CGFloat = 0,
                    tracking: CGFloat = 0) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        // As SwiftUI breaks lines: no word or character alone on the last.
        paragraph.lineBreakStrategy = .standard
        paragraph.lineBreakMode = label.numberOfLines == 1 ? .byTruncatingTail : .byWordWrapping
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        // A kern of nought would undo the font's own kerning.
        if tracking != 0 { attributes[.kern] = tracking }
        label.attributedText = NSAttributedString(string: text, attributes: attributes)
    }

    /// Up to the next whole pixel, as text is measured.
    static func pixels(_ points: CGFloat) -> CGFloat {
        let scale = max(1, UITraitCollection.current.displayScale)
        return (points * scale).rounded(.up) / scale
    }

    /// `font`, made smaller until the line fits, down to `least` of it.
    static func fitted(_ text: String, _ font: UIFont, width: CGFloat, least: CGFloat, height: CGFloat = .infinity) -> UIFont {
        guard width > 0, !text.isEmpty else { return font }
        var fits = font.withSize(font.pointSize * max(least, min(1, height / font.lineHeight)))
        // Small letters stand wider apart, so the width is measured again.
        while fits.pointSize > font.pointSize * least, ceil((text as NSString).size(withAttributes: [.font: fits]).width) > width {
            fits = fits.withSize(max(font.pointSize * least, fits.pointSize - 0.5))
        }
        return fits.pointSize < font.pointSize ? fits : font
    }

    static func symbol(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .regular, color: UIColor) -> UIImageView {
        let view = UIImageView(image: LedgerAgentRowType.symbol(name, size: size, weight: weight))
        view.tintColor = color
        view.contentMode = .center
        view.isAccessibilityElement = false
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        return view
    }

    static func chevron() -> UIImageView {
        symbol("chevron.right", size: 12, weight: .semibold, color: .ledgerThemed(.edge))
    }

    static func stack(_ views: [UIView], axis: NSLayoutConstraint.Axis = .vertical, spacing: CGFloat = 0,
                      alignment: UIStackView.Alignment = .fill) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = axis
        stack.spacing = spacing
        stack.alignment = alignment
        if alignment == .firstBaseline || alignment == .lastBaseline {
            // On a baseline the stack is only as high as its first view: a
            // larger font after it would stand out of the stack.
            for view in views {
                view.topAnchor.constraint(greaterThanOrEqualTo: stack.topAnchor).isActive = true
                view.bottomAnchor.constraint(lessThanOrEqualTo: stack.bottomAnchor).isActive = true
            }
        }
        return stack
    }

    static func spacer() -> UIView {
        let view = UIView()
        view.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        return view
    }

    /// `view` inset by `insets` in a plain container.
    static func padded(_ view: UIView, _ insets: UIEdgeInsets) -> UIView {
        let box = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: insets.left),
            view.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -insets.right),
            view.topAnchor.constraint(equalTo: box.topAnchor, constant: insets.top),
            view.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -insets.bottom),
        ])
        return box
    }

    /// A switch in ink, as the SwiftUI pages tint theirs.
    static func toggle(_ on: Bool, identifier: String?, label: String, changed: @escaping (Bool) -> Void) -> UISwitch {
        let toggle = UISwitch()
        toggle.isOn = on
        toggle.onTintColor = .ledgerThemed(.ink)
        toggle.accessibilityIdentifier = identifier
        toggle.accessibilityLabel = label
        toggle.addAction(UIAction { [weak toggle] _ in changed(toggle?.isOn ?? false) }, for: .valueChanged)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        return toggle
    }

    /// A capsule text button: `fill` behind `color` text.
    static func capsule(_ title: String, font: UIFont, color: UIColor, fill: UIColor, height: CGFloat,
                        horizontal: CGFloat, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: font, .foregroundColor: color]))
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: horizontal, bottom: 0, trailing: horizontal)
        configuration.background.backgroundColor = fill
        configuration.cornerStyle = .capsule
        let button = UIButton(configuration: configuration)
        button.configurationUpdateHandler = { $0.alpha = $0.isHighlighted ? 0.75 : 1 }
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
        return button
    }

    /// The line under a card's control that says what the choice means
    /// (`agentSettingsNote`).
    static func note(_ text: String, color: UIColor = .ledgerThemed(.meta)) -> UILabel {
        label(text, font: font(LedgerType.note), color: color)
    }

    static func notePadded(_ label: UILabel) -> UIView {
        padded(label, UIEdgeInsets(top: 6, left: 8, bottom: 2, right: 8))
    }
}

// MARK: - Surfaces

/// A line made smaller until it fits, and no higher than it is then.
@MainActor
final class LedgerUIFitLabel: UILabel {
    private var full: UIFont = .preferredFont(forTextStyle: .body)
    private let least: CGFloat
    private var whole = ""
    private var short: String?

    init(least: CGFloat) {
        self.least = least
        super.init(frame: .zero)
        numberOfLines = 1
    }

    required init?(coder: NSCoder) { nil }

    /// With a `short` form, that one is shown, and only that one shrinks,
    /// where the whole does not fit.
    func show(_ text: String, short: String? = nil, font: UIFont, color: UIColor) {
        full = font
        whole = text
        self.short = short
        // At its last width, so that a page drawn again does not move.
        let (words, fits) = fitting()
        LedgerUI.set(self, words, font: fits, color: color)
        invalidateIntrinsicContentSize()
    }

    private var wholeWidth: CGFloat { ceil((whole as NSString).size(withAttributes: [.font: full]).width) }

    private func fitting() -> (String, UIFont) {
        guard let short, bounds.width > 0 else { return (whole, LedgerUI.fitted(whole, full, width: bounds.width, least: least)) }
        if wholeWidth <= ceil(bounds.width) { return (whole, full) }
        return (short, LedgerUI.fitted(short, full, width: bounds.width, least: 0.65))
    }

    /// As wide as the whole line, so that it grows again where there is room.
    override var intrinsicContentSize: CGSize {
        CGSize(width: wholeWidth, height: super.intrinsicContentSize.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let (words, fits) = fitting()
        guard fits.pointSize != font.pointSize || words != text else { return }
        LedgerUI.set(self, words, font: fits, color: textColor)
        invalidateIntrinsicContentSize()
    }
}

/// A card's ground (`ledgerCardSurface`): the sunken fill, no shadow.
@MainActor
class LedgerAgentCardSurface: UIView {
    let radius: CGFloat

    init(radius: CGFloat = LedgerRound.card) {
        self.radius = radius
        super.init(frame: .zero)
        backgroundColor = LedgerUIPalette.surface
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { nil }
}

/// `LedgerCard`: rows two points apart on a card, inset by `padding`.
@MainActor
final class LedgerUICard: LedgerAgentCardSurface {
    let rows = UIStackView()

    init(padding: CGFloat = 6, radius: CGFloat = LedgerRound.card, _ views: [UIView] = []) {
        super.init(radius: radius)
        rows.axis = .vertical
        rows.spacing = 2
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            rows.topAnchor.constraint(equalTo: topAnchor, constant: padding),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding),
        ])
        for view in views { rows.addArrangedSubview(view) }
    }

    required init?(coder: NSCoder) { nil }
}

/// `LedgerCard`: rows edge to edge, cut to the card's corners.
@MainActor
final class LedgerUIListCard: LedgerAgentCardSurface {
    init(_ rows: [UIView]) {
        super.init()
        clipsToBounds = true
        let stack = LedgerUI.stack(rows)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }
}

/// A plain rounded fill (a `sunken` well, a band); a capsule without `radius`.
@MainActor
final class LedgerUIWell: UIView {
    private let radius: CGFloat?

    init(color: UIColor = .ledgerThemed(.sunken), radius: CGFloat?) {
        self.radius = radius
        super.init(frame: .zero)
        backgroundColor = color
        layer.cornerRadius = radius ?? 0
        layer.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        if radius == nil { layer.cornerRadius = min(bounds.width, bounds.height) / 2 }
    }
}

/// `LedgerIconWell`: a symbol in a rounded square.
@MainActor
final class LedgerUIIconWell: UIView {
    private let image: UIImageView
    let size: CGFloat
    let inverted: Bool

    init(_ symbol: String, size: CGFloat = 34, inverted: Bool = false) {
        self.size = size
        self.inverted = inverted
        image = UIImageView()
        super.init(frame: .zero)
        backgroundColor = inverted ? .ledgerThemed(.ink) : LedgerUIPalette.well
        layer.cornerRadius = size * 0.3
        layer.cornerCurve = .continuous
        image.contentMode = .center
        image.tintColor = inverted ? .ledgerThemed(.page) : .ledgerThemed(.ink)
        image.translatesAutoresizingMaskIntoConstraints = false
        addSubview(image)
        isAccessibilityElement = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setSymbol(symbol)
    }

    required init?(coder: NSCoder) { nil }

    func setSymbol(_ symbol: String) {
        image.image = LedgerAgentRowType.symbol(symbol, size: size * 0.48)
    }
}

/// `LedgerAgentRowTile`: a leading symbol on a `sunken` (or page) tile.
@MainActor
final class LedgerUIRowTile: UIView {
    private let image = UIImageView()
    private let size: CGFloat

    init(_ symbol: String, size: CGFloat = 38, onWell: Bool = false) {
        self.size = size
        super.init(frame: .zero)
        backgroundColor = onWell ? .ledgerThemed(.page) : .ledgerThemed(.sunken)
        layer.cornerRadius = size * 0.28
        layer.cornerCurve = .continuous
        image.contentMode = .center
        image.translatesAutoresizingMaskIntoConstraints = false
        addSubview(image)
        isAccessibilityElement = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        image.image = LedgerAgentRowType.symbol(symbol, size: size * 0.43)
        setDimmed(false)
    }

    required init?(coder: NSCoder) { nil }

    func setDimmed(_ dimmed: Bool) {
        image.tintColor = dimmed ? .ledgerThemed(.meta) : .ledgerThemed(.ink)
    }
}

/// `LedgerStatusPill`: a value in a small capsule, green when on.
@MainActor
final class LedgerUIStatusPill: UIView {
    private let label = UILabel()

    init(_ text: String = "", on: Bool = false) {
        super.init(frame: .zero)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        set(text, on: on)
    }

    required init?(coder: NSCoder) { nil }

    func set(_ text: String, on: Bool) {
        LedgerUI.set(label, text, font: LedgerUI.font(LedgerType.note), color: on ? .ledgerThemed(.income) : .ledgerThemed(.secondary))
        backgroundColor = on ? UIColor.ledgerThemed(.income).withAlphaComponent(0.14) : LedgerUIPalette.well
        accessibilityLabel = text
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

/// The small heading above a group of cards (`LedgerCardLabel`).
@MainActor
final class LedgerUICardLabel: UIView {
    private let title = UILabel()
    private let trailing = UILabel()

    init(_ text: String, trailing: String? = nil) {
        super.init(frame: .zero)
        let row = LedgerUI.stack([title, LedgerUI.spacer(), self.trailing], axis: .horizontal, spacing: 8, alignment: .firstBaseline)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        LedgerUI.set(title, text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        title.accessibilityTraits = .header
        setTrailing(trailing)
    }

    required init?(coder: NSCoder) { nil }

    func setTrailing(_ text: String?) {
        trailing.isHidden = text == nil
        LedgerUI.set(trailing, text ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
    }
}

/// `BalancedSectionLabel`: note size, at the foot of a 28pt line, with an aside
/// at the trailing end.
@MainActor
final class LedgerUISectionLabel: UIView {
    private let aside = UILabel()

    init(_ text: String, aside: String? = nil) {
        super.init(frame: .zero)
        let title = LedgerUI.label(text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        title.accessibilityTraits = .header
        let row = LedgerUI.stack([title, LedgerUI.spacer(), self.aside], axis: .horizontal, spacing: 10, alignment: .firstBaseline)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
        setAside(aside)
    }

    required init?(coder: NSCoder) { nil }

    func setAside(_ text: String?) {
        aside.isHidden = text == nil
        LedgerUI.set(aside, text ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
    }
}

/// `LedgerCardLabel`: the heading above a card, in line with its rows.
@MainActor
final class LedgerUIListLabel: UIView {
    init(_ text: String, trailing: String? = nil) {
        super.init(frame: .zero)
        let title = LedgerUI.label(text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        title.accessibilityTraits = .header
        let aside = trailing.map { LedgerUI.label($0, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta)) }
        aside?.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = LedgerUI.stack([title, LedgerUI.spacer(), aside].compactMap { $0 }, axis: .horizontal, spacing: 0, alignment: .firstBaseline)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { nil }
}

// MARK: - Pressables

/// A control that fills softly while pressed (`LedgerCardPressStyle`) and
/// shrinks by a hair.
@MainActor
class LedgerUIPressable: UIControl {
    var pressedFill: UIColor = LedgerUIPalette.well
    var radius: CGFloat = 14 { didSet { layer.cornerRadius = radius } }
    var onTap: (() -> Void)?

    /// The texts on it that UI tests find by themselves, as they did in a
    /// SwiftUI button. VoiceOver reads the button's own label, once.
    var words: [UILabel] = []

    override var automationElements: [Any]? {
        get { words.isEmpty ? super.automationElements : words.filter { !$0.isHidden } }
        set { super.automationElements = newValue }
    }

    /// Its traits are its own, so UIKit does not add that it is dimmed.
    override var isEnabled: Bool {
        didSet { if isEnabled { accessibilityTraits.remove(.notEnabled) } else { accessibilityTraits.insert(.notEnabled) } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.backgroundColor = self.isHighlighted ? self.pressedFill : .clear
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.99, y: 0.99) : .identity
            }
        }
    }

    /// Lays `content` over the whole control, not taking its touches.
    func hold(_ content: UIView, insets: UIEdgeInsets = .zero) {
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            content.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
        ])
    }
}

/// `LedgerCardRow`: icon well, title over a line of detail, and the views
/// that end the row. Tappable when `onTap` is set; otherwise its trailing
/// control (a switch) takes the touches.
@MainActor
final class LedgerUICardRow: UIView {
    let well: LedgerUIIconWell?
    let title = UILabel()
    let detail = UILabel()
    let trailing: UIStackView
    private let press = LedgerUIPressable()

    init(symbol: String?, title: String, detail: String? = nil, trailing: [UIView] = [LedgerUI.chevron()],
         onTap: (() -> Void)? = nil) {
        well = symbol.map { LedgerUIIconWell($0) }
        self.trailing = LedgerUI.stack(trailing, axis: .horizontal, spacing: 8, alignment: .center)
        super.init(frame: .zero)
        self.title.numberOfLines = 1
        self.detail.numberOfLines = 1
        for label in [self.title, self.detail] {
            label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        }
        let text = LedgerUI.stack([self.title, self.detail], spacing: 2)
        let row = LedgerUI.stack([well, text, self.trailing].compactMap { $0 }, axis: .horizontal, spacing: 12, alignment: .center)
        text.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        press.radius = 14
        press.translatesAutoresizingMaskIntoConstraints = false
        addSubview(press)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            press.leadingAnchor.constraint(equalTo: leadingAnchor),
            press.trailingAnchor.constraint(equalTo: trailingAnchor),
            press.topAnchor.constraint(equalTo: topAnchor),
            press.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        set(title: title, detail: detail)
        if let onTap {
            press.onTap = onTap
            row.isUserInteractionEnabled = false
            press.accessibilityLabel = [title, detail].compactMap { $0 }.joined(separator: "，")
        } else {
            press.isUserInteractionEnabled = false
            press.isAccessibilityElement = false
        }
    }

    required init?(coder: NSCoder) { nil }

    /// Handed to the row's press, the one element the row is; the row
    /// itself names nothing, or the identifier would be found twice.
    override var accessibilityIdentifier: String? {
        get { nil }
        set { press.accessibilityIdentifier = newValue }
    }

    func set(title: String, detail: String?) {
        LedgerUI.set(self.title, title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
        self.detail.isHidden = detail == nil
        LedgerUI.set(self.detail, detail ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        if press.isAccessibilityElement { press.accessibilityLabel = [title, detail].compactMap { $0 }.joined(separator: "，") }
    }

    var isSelectedRow: Bool {
        get { press.accessibilityTraits.contains(.selected) }
        set { press.accessibilityTraits = newValue ? [.button, .selected] : .button }
    }

    var contextMenu: UIContextMenuInteraction? {
        didSet {
            if let oldValue { press.removeInteraction(oldValue) }
            if let contextMenu { press.addInteraction(contextMenu) }
        }
    }
}

/// `LedgerCardRow` as the app's pages draw it, edge to edge on its card:
/// symbol, title over one line of detail, what ends the row, and a hairline
/// over it, which the card cuts off the first row.
@MainActor
final class LedgerUIListCardRow: UIView {
    let press = LedgerUIPressable()
    private let title: UILabel
    private let detail: UILabel
    private let content: UIStackView
    private var least: NSLayoutConstraint!

    /// At the accessibility sizes (`large`) the symbol gives its room to the text,
    /// and what a `stacked` row ends in goes under it, as in the rows of a form.
    init(symbol: String?, title: String, detail: String? = nil, symbolWidth: CGFloat = 26, large: Bool = false, stacked: Bool = false,
         dimmed: Bool = false, trailing: UIView? = LedgerUI.chevron(), onTap: (() -> Void)? = nil) {
        let titleLabel = UILabel()
        let detailLabel = UILabel()
        self.title = titleLabel
        self.detail = detailLabel
        let text = LedgerUI.stack([titleLabel, detailLabel], spacing: 2)
        let icon = large ? nil : symbol.map { LedgerUI.symbol($0, size: 19, color: .ledgerThemed(.ink)) }
        icon?.widthAnchor.constraint(equalToConstant: symbolWidth).isActive = true
        let under = large && stacked
        if under, let trailing {
            content = LedgerUI.stack([text, LedgerUI.stack([LedgerUI.spacer(), trailing], axis: .horizontal, spacing: 0, alignment: .center)], spacing: 4)
        } else {
            content = LedgerUI.stack([icon, text, trailing].compactMap { $0 }, axis: .horizontal, spacing: 12, alignment: .center)
        }
        super.init(frame: .zero)
        titleLabel.numberOfLines = 0
        detailLabel.numberOfLines = large ? 0 : 1
        for view in [titleLabel, detailLabel, text] {
            view.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            view.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        }
        content.alpha = dimmed ? 0.45 : 1
        press.radius = 0
        let rule = UIView()
        rule.backgroundColor = .ledgerThemed(.rule)
        press.translatesAutoresizingMaskIntoConstraints = false
        addSubview(press)
        // What a press shrinks and fills is the whole row.
        let host: UIView = onTap == nil ? self : press
        for view in [content, rule] {
            view.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(view)
        }
        least = heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        NSLayoutConstraint.activate([
            press.leadingAnchor.constraint(equalTo: leadingAnchor),
            press.trailingAnchor.constraint(equalTo: trailingAnchor),
            press.topAnchor.constraint(equalTo: topAnchor),
            press.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LedgerSpace.card),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LedgerSpace.card),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: under ? 6 : 10),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LedgerSpace.card),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LedgerSpace.card),
            rule.topAnchor.constraint(equalTo: topAnchor, constant: -0.5),
            rule.heightAnchor.constraint(equalToConstant: 0.5),
            least,
        ])
        if let onTap {
            press.onTap = onTap
            content.isUserInteractionEnabled = false
            press.words = [titleLabel, detailLabel]
        } else {
            press.isUserInteractionEnabled = false
            press.isAccessibilityElement = false
        }
        set(title: title, detail: detail)
    }

    required init?(coder: NSCoder) { nil }

    func dim(_ dimmed: Bool) { content.alpha = dimmed ? 0.45 : 1 }

    func set(title: String, detail: String?) {
        LedgerUI.set(self.title, title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
        self.detail.isHidden = detail == nil
        LedgerUI.set(self.detail, detail ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        least.constant = detail == nil ? 48 : 56
        press.accessibilityLabel = LedgerUI.spoken([title, detail ?? ""])
    }
}

/// `LedgerCardSegments`: a full-width choice, the selected segment in ink, or
/// `marked` as a chosen thing on a page is.
@MainActor
final class LedgerUISegments<Value: Hashable>: UIView {
    private var options: [Value] = []
    private var buttons: [UIButton] = []
    private let row = UIStackView()
    private var selection: Value?
    private let title: (Value) -> String
    private let identifier: (Value) -> String?
    private let marked: Bool
    var onSelect: ((Value) -> Void)?

    init(marked: Bool = false, title: @escaping (Value) -> String, identifier: @escaping (Value) -> String? = { _ in nil }) {
        self.marked = marked
        self.title = title
        self.identifier = identifier
        super.init(frame: .zero)
        backgroundColor = LedgerUIPalette.well
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func set(options: [Value], selection: Value) {
        if options != self.options {
            self.options = options
            for button in buttons { button.removeFromSuperview() }
            buttons = options.map { option in
                let button = UIButton(type: .custom)
                button.layer.cornerRadius = 9
                button.layer.cornerCurve = .continuous
                button.titleLabel?.adjustsFontSizeToFitWidth = true
                button.titleLabel?.minimumScaleFactor = 0.8
                button.titleLabel?.lineBreakMode = .byTruncatingTail
                button.accessibilityIdentifier = identifier(option)
                // The words' own line, without what the button adds around it.
                button.heightAnchor.constraint(equalToConstant: max(32, LedgerUI.font(LedgerType.note).lineHeight.rounded(.up))).isActive = true
                button.addAction(UIAction { [weak self] _ in self?.tapped(option) }, for: .touchUpInside)
                row.addArrangedSubview(button)
                return button
            }
            self.selection = nil
        }
        paint(selection, animated: false)
    }

    private func tapped(_ option: Value) {
        paint(option, animated: true)
        onSelect?(option)
    }

    private func paint(_ selection: Value, animated: Bool) {
        guard selection != self.selection else { return }
        self.selection = selection
        let apply = {
            for (option, button) in zip(self.options, self.buttons) {
                let selected = option == selection
                button.backgroundColor = selected ? .ledgerThemed(self.marked ? .mark : .ink) : .clear
                button.setAttributedTitle(NSAttributedString(string: self.title(option), attributes: [
                    .font: LedgerUI.font(LedgerType.note, selected ? .semibold : .regular),
                    .foregroundColor: selected ? UIColor.ledgerThemed(self.marked ? .onMark : .page) : .ledgerThemed(.meta),
                ]), for: .normal)
                button.accessibilityTraits = selected ? [.button, .selected] : .button
            }
        }
        if animated {
            UIView.transition(with: self, duration: 0.15, options: [.transitionCrossDissolve, .allowUserInteraction], animations: apply)
        } else {
            apply()
        }
    }
}

/// A square entry in a two-column grid.
@MainActor
final class LedgerUICardTile: LedgerUIPressable {
    let badge: UIView

    init(symbol: String, title: String, detail: String?, badge: UIView) {
        self.badge = badge
        super.init(frame: .zero)
        radius = 20
        pressedFill = LedgerUIPalette.well.withAlphaComponent(0.5)
        let surface = LedgerAgentCardSurface(radius: 20)
        surface.isUserInteractionEnabled = false
        surface.translatesAutoresizingMaskIntoConstraints = false
        insertSubview(surface, at: 0)
        let icon = LedgerUI.symbol(symbol, size: 16, color: .ledgerThemed(.ink))
        let iconWell = LedgerUIWell(color: LedgerUIPalette.well, radius: 10)
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)
        let titleLabel = LedgerUI.label(title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
        let detailLabel = LedgerUI.label(detail ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 2)
        detailLabel.isHidden = detail == nil
        let top = LedgerUI.stack([iconWell, LedgerUI.spacer(), badge], axis: .horizontal, spacing: 4, alignment: .top)
        let text = LedgerUI.stack([titleLabel, detailLabel], spacing: 3)
        let column = UIView()
        top.translatesAutoresizingMaskIntoConstraints = false
        text.translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(top)
        column.addSubview(text)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            iconWell.widthAnchor.constraint(equalToConstant: 34),
            iconWell.heightAnchor.constraint(equalToConstant: 34),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            top.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            top.topAnchor.constraint(equalTo: column.topAnchor),
            text.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            // SwiftUI's column put its spacing on both sides of the spacer.
            text.topAnchor.constraint(greaterThanOrEqualTo: top.bottomAnchor, constant: 28),
            text.bottomAnchor.constraint(equalTo: column.bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 104),
        ])
        hold(column, insets: UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
        accessibilityLabel = [title, detail].compactMap { $0 }.joined(separator: "，")
    }

    required init?(coder: NSCoder) { nil }

    override var accessibilityValue: String? {
        get { badge.accessibilityLabel }
        set {}
    }
}

// MARK: - Pages

/// A page under SwiftUI's bar: a scrolling column on the page colour, its
/// end clear of the keyboard and of a bar docked at the foot.
@MainActor
class LedgerUIColumnController: UIViewController, LedgerUIKitTopInset {
    var swiftUITop: CGFloat = 0 { didSet { if swiftUITop != oldValue { fitTop() } } }
    let scroll = UIScrollView()
    let column = UIStackView()
    private let margin: CGFloat
    private let top: CGFloat
    private let bottom: CGFloat
    private var sides: [NSLayoutConstraint] = []
    /// The column, with its margins, is no wider, in the middle of a wide page.
    var widest: CGFloat? { didSet { if widest != oldValue { fitColumn() } } }
    /// What the page watches; each change draws it again, once per turn of
    /// the run loop.
    private var watching: Set<AnyCancellable> = []
    private var applyQueued = false

    init(margin: CGFloat = 16, top: CGFloat = 0, bottom: CGFloat = 24) {
        self.margin = margin
        self.top = top
        self.bottom = bottom
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ledgerThemed(.page)
        view.tintColor = .ledgerThemed(.ink)
        // The column runs under the home indicator, as SwiftUI's did; the
        // keyboard's guide meets the screen's foot without one.
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        if #available(iOS 26.0, *) { scroll.topEdgeEffect.style = .soft }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        column.axis = .vertical
        column.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(column)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: footAnchor),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: top),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -bottom),
        ])
        sides = [
            column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: margin),
            column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -margin),
            column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -2 * margin),
        ]
        NSLayoutConstraint.activate(sides)
        build()
        apply()
    }

    /// Where the scroll view ends: the keyboard's top, unless a page docks
    /// a bar there.
    var footAnchor: NSLayoutYAxisAnchor { view.keyboardLayoutGuide.topAnchor }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        // The navigation bar's scroll edge follows this scroll view, though
        // the controller it asks is SwiftUI's host around this one.
        var child: UIViewController = self
        while let next = child.parent, !(next is UINavigationController) { child = next }
        if child !== self { child.setContentScrollView(scroll, for: .top) }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fitTop()
        fitColumn()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if widest != nil { fitColumn() }
    }

    private func fitColumn() {
        guard sides.count == 3 else { return }
        // The column scrolls one way only, so the scroll view does not keep
        // it clear of the sides (a notch on its side, an iPad's margins).
        let safe = view.safeAreaInsets
        let rightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let spare = widest.map { max(0, (view.bounds.width - safe.left - safe.right - $0) / 2) } ?? 0
        let constants = [margin + spare + (rightToLeft ? safe.right : safe.left), -margin - spare - (rightToLeft ? safe.left : safe.right),
                         -2 * (margin + spare) - safe.left - safe.right]
        for (side, constant) in zip(sides, constants) where side.constant != constant { side.constant = constant }
    }

    /// Lays the page out once.
    func build() {}

    /// Draws what changes.
    func apply() {}

    /// Draws the page again when `publisher` fires.
    func watch<P: Publisher>(_ publisher: P) where P.Failure == Never {
        publisher.sink { [weak self] _ in self?.queueApply() }.store(in: &watching)
    }

    func queueApply() {
        guard !applyQueued else { return }
        applyQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            applyQueued = false
            apply()
        }
    }

    /// Adds `view` to the column, `gap` below the one before.
    func add(_ view: UIView, gap: CGFloat = 0) {
        if let last = column.arrangedSubviews.last { column.setCustomSpacing(gap, after: last) }
        column.addArrangedSubview(view)
    }

    /// Asks before something that cannot be undone, as an action sheet.
    func confirm(_ title: String, message: String? = nil, action: String, from source: UIView? = nil,
                 perform: @escaping () -> Void) {
        let sheet = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: action, style: .destructive) { _ in perform() })
        sheet.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = source ?? view
            popover.sourceRect = (source ?? view).bounds
        }
        present(sheet, animated: true)
    }
}

/// A UIKit page in SwiftUI's stack. The page ignores SwiftUI's safe area,
/// the keyboard's too: its scroll view takes the bar's inset and its foot
/// follows the keyboard itself. A bar SwiftUI draws itself (the app's glass
/// bar, `ledgerSubpageChrome`) is not in UIKit's safe area, so its height is
/// handed over (`LedgerUIKitTopInset`).
struct LedgerUIKitPage<Controller: UIViewController>: View {
    let make: () -> Controller
    var update: (Controller) -> Void = { _ in }

    var body: some View {
        // The reader keeps SwiftUI's safe area to measure it; the page
        // inside ignores it.
        GeometryReader { proxy in
            Page(make: make, update: update, insets: LedgerUIListInsets(
                top: proxy.safeAreaInsets.top, leading: proxy.safeAreaInsets.leading,
                bottom: proxy.safeAreaInsets.bottom, trailing: proxy.safeAreaInsets.trailing))
                .ignoresSafeArea()
        }
        .ignoresSafeArea(.keyboard)
    }

    private struct Page: UIViewControllerRepresentable {
        let make: () -> Controller
        let update: (Controller) -> Void
        let insets: LedgerUIListInsets

        func makeUIViewController(context: Context) -> Controller { make() }

        func updateUIViewController(_ controller: Controller, context: Context) {
            (controller as? LedgerUIKitTopInset)?.swiftUITop = insets.top
            (controller as? LedgerUIKitSideInsets)?.swiftUISides = insets
            update(controller)
        }
    }
}

/// A page that takes SwiftUI's top safe area where UIKit's is shorter.
@MainActor
protocol LedgerUIKitTopInset: UIViewController {
    var swiftUITop: CGFloat { get set }
}

/// A root page, which keeps clear of the app's tab bar and of an iPad's
/// margins too: UIKit's safe area knows of neither.
@MainActor
protocol LedgerUIKitSideInsets: UIViewController {
    var swiftUISides: LedgerUIListInsets { get set }
}

extension LedgerUIKitSideInsets {
    func fitSides() {
        guard isViewLoaded else { return }
        let now = additionalSafeAreaInsets
        let safe = view.safeAreaInsets
        let rightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        func extra(_ wanted: CGFloat, _ current: CGFloat, _ added: CGFloat) -> CGFloat { max(0, wanted - (current - added)) }
        let next = UIEdgeInsets(
            top: now.top,
            left: extra(rightToLeft ? swiftUISides.trailing : swiftUISides.leading, safe.left, now.left),
            bottom: extra(swiftUISides.bottom, safe.bottom, now.bottom),
            right: extra(rightToLeft ? swiftUISides.leading : swiftUISides.trailing, safe.right, now.right))
        if abs(next.left - now.left) > 0.5 || abs(next.bottom - now.bottom) > 0.5 || abs(next.right - now.right) > 0.5 {
            additionalSafeAreaInsets = next
        }
    }
}

extension LedgerUIKitTopInset {
    /// Adds what SwiftUI keeps clear at the top and UIKit does not know of.
    func fitTop() {
        guard isViewLoaded else { return }
        let base = view.safeAreaInsets.top - additionalSafeAreaInsets.top
        let extra = max(0, swiftUITop - base)
        if abs(additionalSafeAreaInsets.top - extra) > 0.5 { additionalSafeAreaInsets.top = extra }
    }
}

extension View {
    /// What every settings page under SwiftUI's bar shares: the page colour,
    /// the ink tint, and the bar.
    func ledgerUIKitPageChrome(_ title: String) -> some View {
        background(BalancedPalette.page.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .tint(BalancedPalette.fill)
            .ledgerGlassNavigationBar()
            .toolbarColorScheme(nil, for: .navigationBar)
            .privacySensitive()
    }
}
#endif
