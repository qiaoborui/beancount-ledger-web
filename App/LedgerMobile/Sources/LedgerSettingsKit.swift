#if os(iOS)
import Combine
import SwiftUI
import UIKit

// The UIKit side of the card surfaces (`LedgerCardSurfaces.swift`) and of the
// pages that hold them, for 助手设置 and 记忆: the same cards, wells, pills,
// segments and rows, drawn by UIKit. The pages keep SwiftUI's navigation
// stack and bar (the app's other pages push and are pushed beside them); what
// is under the bar is a UIKit controller (`LedgerUIKitPage`).

enum LedgerUIPalette {
    /// `LedgerCardPalette.surface`.
    static let surface = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0x15 / 255, green: 0x15 / 255, blue: 0x17 / 255, alpha: 1) : .white }
    /// `LedgerCardPalette.well`, and the pressed fill.
    static let well = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0x23 / 255, green: 0x23 / 255, blue: 0x26 / 255, alpha: 1)
        : UIColor(red: 0xF0 / 255, green: 0xF0 / 255, blue: 0xF1 / 255, alpha: 1) }
}

@MainActor
enum LedgerUI {
    static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        LedgerAgentRowType.font(size, weight)
    }

    static func mono(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        .monospacedSystemFont(ofSize: UIFontMetrics(forTextStyle: .footnote).scaledValue(for: size, compatibleWith: LedgerTextSizeOverride.traits), weight: weight)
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
        paragraph.lineBreakMode = label.numberOfLines == 1 ? .byTruncatingTail : .byWordWrapping
        label.attributedText = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph, .kern: tracking,
        ])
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
        label(text, font: font(12), color: color)
    }

    static func notePadded(_ label: UILabel) -> UIView {
        padded(label, UIEdgeInsets(top: 6, left: 8, bottom: 2, right: 8))
    }
}

// MARK: - Surfaces

/// A card's ground (`ledgerCardSurface`): white on the light page with a soft
/// two-layer shadow, the raised dark tone without one at night.
@MainActor
class LedgerAgentCardSurface: UIView {
    private let near = CALayer()
    let radius: CGFloat

    init(radius: CGFloat = 20) {
        self.radius = radius
        super.init(frame: .zero)
        backgroundColor = LedgerUIPalette.surface
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 4)
        near.shadowColor = UIColor.black.cgColor
        near.shadowRadius = 0.5
        near.shadowOffset = CGSize(width: 0, height: 1)
        near.cornerRadius = radius
        near.cornerCurve = .continuous
        layer.insertSublayer(near, at: 0)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerAgentCardSurface, _) in view.paint() }
        paint()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        near.frame = bounds
        near.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        layer.shadowPath = near.shadowPath
    }

    private func paint() {
        let light = traitCollection.userInterfaceStyle != .dark
        layer.shadowOpacity = light ? 0.04 : 0
        near.shadowOpacity = light ? 0.04 : 0
        near.backgroundColor = LedgerUIPalette.surface.resolvedColor(with: traitCollection).cgColor
    }
}

/// `LedgerCard`: rows two points apart on a card, inset by `padding`.
@MainActor
final class LedgerUICard: LedgerAgentCardSurface {
    let rows = UIStackView()

    init(padding: CGFloat = 6, radius: CGFloat = 20, _ views: [UIView] = []) {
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

/// A plain rounded fill (a `sunken` well, a band).
@MainActor
final class LedgerUIWell: UIView {
    init(color: UIColor = .ledgerThemed(.sunken), radius: CGFloat) {
        super.init(frame: .zero)
        backgroundColor = color
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { nil }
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
        LedgerUI.set(label, text, font: LedgerUI.font(12), color: on ? .ledgerThemed(.income) : .ledgerThemed(.secondary))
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
        LedgerUI.set(title, text, font: LedgerUI.font(12.5, .medium), color: .ledgerThemed(.meta), tracking: 0.375)
        title.accessibilityTraits = .header
        setTrailing(trailing)
    }

    required init?(coder: NSCoder) { nil }

    func setTrailing(_ text: String?) {
        trailing.isHidden = text == nil
        LedgerUI.set(trailing, text ?? "", font: LedgerUI.font(12), color: .ledgerThemed(.meta))
    }
}

/// `BalancedSectionLabel`: 12.5pt, at the foot of a 28pt line, with an aside
/// at the trailing end.
@MainActor
final class LedgerUISectionLabel: UIView {
    private let aside = UILabel()

    init(_ text: String, aside: String? = nil) {
        super.init(frame: .zero)
        let title = LedgerUI.label(text, font: LedgerUI.font(12.5, .medium), color: .ledgerThemed(.meta), tracking: 0.375)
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
        LedgerUI.set(aside, text ?? "", font: LedgerUI.font(12.5), color: .ledgerThemed(.meta))
    }
}

// MARK: - Pressables

/// A control that fills softly while pressed (`LedgerCardPressStyle`) and
/// shrinks by a hair.
@MainActor
class LedgerUIPressable: UIControl {
    var pressedFill: UIColor = LedgerUIPalette.well
    var radius: CGFloat = 14 { didSet { layer.cornerRadius = radius } }
    var onTap: (() -> Void)?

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
        LedgerUI.set(self.title, title, font: LedgerUI.font(15, .medium), color: .ledgerThemed(.ink))
        self.detail.isHidden = detail == nil
        LedgerUI.set(self.detail, detail ?? "", font: LedgerUI.font(12), color: .ledgerThemed(.meta))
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

/// `LedgerCardSegments`: a full-width choice, the selected segment in ink.
@MainActor
final class LedgerUISegments<Value: Hashable>: UIView {
    private var options: [Value] = []
    private var buttons: [UIButton] = []
    private let row = UIStackView()
    private var selection: Value?
    private let title: (Value) -> String
    private let identifier: (Value) -> String?
    var onSelect: ((Value) -> Void)?

    init(title: @escaping (Value) -> String, identifier: @escaping (Value) -> String? = { _ in nil }) {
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
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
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
                button.backgroundColor = selected ? .ledgerThemed(.ink) : .clear
                button.setAttributedTitle(NSAttributedString(string: self.title(option), attributes: [
                    .font: LedgerUI.font(13, selected ? .semibold : .regular),
                    .foregroundColor: selected ? UIColor.ledgerThemed(.page) : .ledgerThemed(.meta),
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

/// `LedgerCardTile`: a square entry in a two-column grid.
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
        let titleLabel = LedgerUI.label(title, font: LedgerUI.font(15, .semibold), color: .ledgerThemed(.ink))
        let detailLabel = LedgerUI.label(detail ?? "", font: LedgerUI.font(12), color: .ledgerThemed(.meta), lines: 2)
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

/// `StatusBanner`: an error over the page, with a close button.
@MainActor
final class LedgerUIStatusBanner: UIView {
    private let message = UILabel()
    var onClose: (() -> Void)?

    init() {
        super.init(frame: .zero)
        backgroundColor = .ledgerThemed(.sunken)
        layer.borderWidth = 1
        let icon = UIImageView(image: UIImage(systemName: "exclamationmark.triangle.fill",
                                              withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline)))
        icon.tintColor = .ledgerThemed(.expense)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        message.numberOfLines = 0
        message.font = .preferredFont(forTextStyle: .caption1)
        message.textColor = .ledgerThemed(.ink)
        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .default)
            .applying(UIImage.SymbolConfiguration(weight: .semibold))), for: .normal)
        close.tintColor = .ledgerThemed(.secondary)
        close.accessibilityLabel = String(localized: "关闭提示")
        close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        let row = LedgerUI.stack([icon, message, close], axis: .horizontal, spacing: 8, alignment: .top)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIStatusBanner, _) in view.paintBorder() }
        paintBorder()
    }

    required init?(coder: NSCoder) { nil }

    private func paintBorder() {
        layer.borderColor = UIColor.ledgerThemed(.expense).withAlphaComponent(0.42).resolvedColor(with: traitCollection).cgColor
    }

    /// Shown with `text`, hidden with nil.
    func show(_ text: String?) {
        isHidden = text == nil
        guard let text, message.text != text else { return }
        message.text = text
        UIAccessibility.post(notification: .announcement, argument: text)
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
            column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: margin),
            column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -margin),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: top),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -bottom),
            column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -2 * margin),
        ])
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
            Page(make: make, update: update, top: proxy.safeAreaInsets.top)
                .ignoresSafeArea()
        }
        .ignoresSafeArea(.keyboard)
    }

    private struct Page: UIViewControllerRepresentable {
        let make: () -> Controller
        let update: (Controller) -> Void
        let top: CGFloat

        func makeUIViewController(context: Context) -> Controller { make() }

        func updateUIViewController(_ controller: Controller, context: Context) {
            (controller as? LedgerUIKitTopInset)?.swiftUITop = top
            update(controller)
        }
    }
}

/// A page that takes SwiftUI's top safe area where UIKit's is shorter.
@MainActor
protocol LedgerUIKitTopInset: UIViewController {
    var swiftUITop: CGFloat { get set }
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
            .tint(BalancedPalette.ink)
            .ledgerGlassNavigationBar()
            .toolbarColorScheme(nil, for: .navigationBar)
            .privacySensitive()
    }
}
#endif
