#if os(iOS)
import SwiftUI
import UIKit

// The page 记一笔 is written on, in UIKit: a bar of its own, a column that
// scrolls, and a foot (chips, keypad) that stays over the keyboard. The page
// (`ManualEntryView`) keeps the draft and says what each piece shows.

/// One piece of the page, which keeps its view while it stays there.
struct LedgerUIEntryPart: Equatable {
    var id: String
    var content: any LedgerUIFormContent

    init(_ id: String, _ content: any LedgerUIFormContent) {
        self.id = id
        self.content = content
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.content.same(as: rhs.content) }
}

/// A piece of the foot that takes less room on a short page.
@MainActor
protocol LedgerUIEntryFitting: UIView {
    func fit(pageHeight: CGFloat)
}

struct LedgerUIEntryPage: View {
    let bar: LedgerUIEntryPart
    let parts: [LedgerUIEntryPart]
    let foot: [LedgerUIEntryPart]
    var enabled = true
    /// The room under the last piece, at the end of the scroll.
    var end = LedgerSpace.card
    @Binding var errorMessage: String?
    /// Whether the caret is in one of the page's fields.
    var writing: (Bool) -> Void = { _ in }
    /// No wider than this, in the middle.
    var width = LedgerUIEntryController.width
    /// Which of the page's faces is shown: another starts at its top, at once.
    var face = 0
    /// Bounces also where it all fits.
    var bounces = false
    /// The foot's height with the keyboard under it: the toast stays over it.
    @State private var footHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ZStack {
            LedgerUIKitPage(make: { [width, bounces] in LedgerUIEntryController(width: width, bounces: bounces) }, update: { controller in
                controller.measured = { footHeight = $0 }
                controller.writing = writing
                controller.end = end
                controller.show(bar: bar, parts: parts, foot: foot, face: face, typeSize: dynamicTypeSize)
                controller.view.isUserInteractionEnabled = enabled
            })
            Color.clear
                .allowsHitTesting(false)
                .ledgerToast($errorMessage)
                .frame(maxWidth: width)
                .padding(.bottom, footHeight)
                .ignoresSafeArea(.keyboard)
        }
        .background(BalancedPalette.page.ignoresSafeArea())
    }
}

@MainActor
final class LedgerUIEntryController: UIViewController, LedgerUIKitSideInsets {
    static let width: CGFloat = 560

    var swiftUISides = LedgerUIListInsets() { didSet { if swiftUISides != oldValue { fitSides() } } }
    var measured: (CGFloat) -> Void = { _ in }
    var writing: (Bool) -> Void = { _ in }
    var end = LedgerSpace.card { didSet { if end != oldValue { scroll.contentInset.bottom = end } } }
    private let scroll = EntryScrollView()
    private let bar = UIStackView()
    private let column = UIStackView()
    private let foot = UIStackView()
    private var views: [String: any UIView & UIContentView] = [:]
    private var typeSize: DynamicTypeSize?
    private var footHeight: CGFloat = -1
    private var scrollHeight: CGFloat = 0
    private weak var field: UITextField?
    private let width: CGFloat
    private let bounces: Bool
    private var face = 0

    init(width: CGFloat, bounces: Bool) {
        self.width = width
        self.bounces = bounces
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ledgerThemed(.page)
        view.tintColor = .ledgerThemed(.ink)
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        scroll.keyboardDismissMode = .interactive
        scroll.contentInset.bottom = end
        let middle = UILayoutGuide()
        view.addLayoutGuide(middle)
        for stack in [bar, column, foot] {
            stack.axis = .vertical
            stack.translatesAutoresizingMaskIntoConstraints = false
        }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(column)
        view.addSubview(bar)
        view.addSubview(foot)
        let safe = view.safeAreaLayoutGuide
        let across = middle.widthAnchor.constraint(equalTo: safe.widthAnchor)
        // Over what any piece of the page would rather measure.
        across.priority = .init(999)
        let rest = foot.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        rest.priority = .defaultHigh
        NSLayoutConstraint.activate([
            middle.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            middle.widthAnchor.constraint(lessThanOrEqualToConstant: width),
            middle.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor),
            across,
            bar.topAnchor.constraint(equalTo: safe.topAnchor),
            bar.leadingAnchor.constraint(equalTo: middle.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: middle.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: middle.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: middle.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: foot.topAnchor),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            foot.leadingAnchor.constraint(equalTo: middle.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: middle.trailingAnchor),
            foot.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor),
            foot.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor),
            rest,
        ])
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(began), name: UITextField.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(ended), name: UITextField.textDidEndEditingNotification, object: nil)
    }

    @objc private func began(_ note: Notification) {
        guard let field = note.object as? UITextField, field.isDescendant(of: view) else { return }
        if self.field == nil { writing(true) }
        self.field = field
    }

    @objc private func ended(_ note: Notification) {
        guard let left = note.object as? UITextField, left === field else { return }
        // Moving from one field to another passes straight through.
        DispatchQueue.main.async { [weak self] in
            guard let self, let field, !field.isFirstResponder else { return }
            self.field = nil
            writing(false)
        }
    }

    func show(bar nextBar: LedgerUIEntryPart, parts: [LedgerUIEntryPart], foot nextFoot: [LedgerUIEntryPart], face: Int, typeSize: DynamicTypeSize) {
        loadViewIfNeeded()
        if typeSize != self.typeSize {
            // Every font changes with the text's size.
            views = [:]
            self.typeSize = typeSize
        }
        var kept: [String: any UIView & UIContentView] = [:]
        var fresh: [UIView] = []
        func lay(_ parts: [LedgerUIEntryPart], in stack: UIStackView) {
            var order: [UIView] = []
            for part in parts where kept[part.id] == nil {
                let view: any UIView & UIContentView
                if let old = views[part.id], old.supports(part.content) {
                    old.configuration = part.content
                    view = old
                } else {
                    view = part.content.makeContentView()
                    fresh.append(view)
                }
                kept[part.id] = view
                order.append(view)
            }
            guard stack.arrangedSubviews != order else { return }
            for old in stack.arrangedSubviews where !order.contains(old) { old.removeFromSuperview() }
            for (index, view) in order.enumerated() where !stack.arrangedSubviews.indices.contains(index) || stack.arrangedSubviews[index] !== view {
                stack.insertArrangedSubview(view, at: index)
            }
        }
        let first = views.isEmpty
        lay([nextBar], in: bar)
        lay(parts, in: column)
        lay(nextFoot, in: foot)
        views = kept
        fitFoot()
        if face != self.face {
            self.face = face
            scroll.setContentOffset(.zero, animated: false)
            return
        }
        guard !first, !fresh.isEmpty, view.window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        UIView.performWithoutAnimation {
            for view in fresh { view.alpha = 0 }
        }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]) {
            for view in fresh { view.alpha = 1 }
            self.view.layoutIfNeeded()
        }
    }

    private func fitFoot() {
        let height = view.safeAreaLayoutGuide.layoutFrame.height
        guard height > 0 else { return }
        for case let part as any LedgerUIEntryFitting in foot.arrangedSubviews { part.fit(pageHeight: height) }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        fitFoot()
        // A short page scrolls too while the keyboard is up: a pull puts it away.
        scroll.alwaysBounceVertical = bounces || view.keyboardLayoutGuide.layoutFrame.minY < view.safeAreaLayoutGuide.layoutFrame.maxY - 1
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if scroll.bounds.height < scrollHeight, let field, field.isDescendant(of: column) {
            // The keyboard came up: the field being written in stays in sight.
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, field.window != nil else { return }
                scroll.scrollRectToVisible(field.convert(field.bounds, to: scroll).insetBy(dx: 0, dy: -16), animated: true)
            }
        }
        scrollHeight = scroll.bounds.height
        let height = max(0, view.safeAreaLayoutGuide.layoutFrame.maxY - scroll.frame.maxY)
        guard abs(height - footHeight) > 0.5 else { return }
        footHeight = height
        // Not while SwiftUI is still updating.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            measured(footHeight)
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fitSides()
    }
}

/// Scrolls also when the finger rested on a button first.
private final class EntryScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

// MARK: - Controls

/// A control that dims under the finger, and shrinks where it is a key or a
/// tile (`PressScaleButtonStyle`).
@MainActor
class LedgerUIEntryControl: UIControl {
    var tap: (() -> Void)?
    private let shrinks: Bool

    init(shrinks: Bool = false) {
        self.shrinks = shrinks
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
        addAction(UIAction { [weak self] _ in self?.tap?() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            let small = shrinks && isHighlighted && !UIAccessibility.isReduceMotionEnabled
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.alpha = self.isHighlighted ? (self.shrinks ? 0.88 : 0.75) : 1
                self.transform = small ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity
            }
        }
    }

    /// Lays `view` in; touches go to the control.
    func hold(_ view: UIView, _ insets: NSDirectionalEdgeInsets = .zero, centered: Bool = false) {
        view.isUserInteractionEnabled = false
        view.translatesAutoresizingMaskIntoConstraints = false
        if let image = view as? UIImageView {
            // A symbol keeps to its own width, and a key is wider than it.
            image.setContentHuggingPriority(.defaultLow, for: .horizontal)
            image.contentMode = .center
        }
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.leading),
            trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: insets.trailing),
        ] + (centered ? [
            view.centerYAnchor.constraint(equalTo: centerYAnchor),
            view.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: insets.top),
        ] : [
            view.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: insets.bottom),
        ]))
    }
}

/// A 44pt round button of the page's bar.
@MainActor
final class LedgerUIRoundButton: UIButton {
    init(_ symbol: String, id: String, spoken: String) {
        super.init(frame: .zero)
        setImage(LedgerAgentRowType.symbol(symbol, size: 15, weight: .medium), for: .normal)
        tintColor = .ledgerThemed(.ink)
        backgroundColor = .ledgerThemed(.sunken)
        layer.cornerRadius = 22
        accessibilityIdentifier = id
        accessibilityLabel = spoken
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 44),
            heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.75 : 1 } }
}

// MARK: - The bar

/// A line of the bar's menu.
struct LedgerUIEntryMenuLine: Equatable {
    var id: String
    var title: String
    var symbol: String
    var tap: LedgerUIFormAction<Void>
}

/// The cross, 支出 / 收入 / 转账 and the menu.
struct LedgerUIEntryBar: LedgerUIFormContent {
    var kind: ManualEntryKind
    var label: String
    var lines: [LedgerUIEntryMenuLine]
    var close: LedgerUIFormAction<Void>
    var select: LedgerUIFormAction<ManualEntryKind>

    func makeContentView() -> any UIView & UIContentView { BarView(self) }

    private final class BarView: LedgerUIFormContentView<LedgerUIEntryBar> {
        private let close = LedgerUIRoundButton("xmark", id: "transaction-edit-cancel", spoken: String(localized: "取消"))
        private let more = LedgerUIRoundButton("ellipsis", id: "manual-entry-more", spoken: String(localized: "更多"))
        private let kinds = LedgerUIKindKeys(identifier: "manual-entry-kind")

        override func build() {
            close.addAction(UIAction { [weak self] _ in self?.content.close.run(()) }, for: .touchUpInside)
            more.showsMenuAsPrimaryAction = true
            kinds.pick = { [weak self] in self?.content.select.run($0) }
            let whole = UIView()
            for view in [close, kinds, more] {
                view.translatesAutoresizingMaskIntoConstraints = false
                whole.addSubview(view)
            }
            pin(whole, NSDirectionalEdgeInsets(top: 14, leading: LedgerSpace.page, bottom: 6, trailing: LedgerSpace.page))
            NSLayoutConstraint.activate([
                close.leadingAnchor.constraint(equalTo: whole.leadingAnchor),
                close.topAnchor.constraint(equalTo: whole.topAnchor),
                close.bottomAnchor.constraint(equalTo: whole.bottomAnchor),
                more.trailingAnchor.constraint(equalTo: whole.trailingAnchor),
                more.centerYAnchor.constraint(equalTo: whole.centerYAnchor),
                kinds.centerXAnchor.constraint(equalTo: whole.centerXAnchor),
                kinds.centerYAnchor.constraint(equalTo: whole.centerYAnchor),
                kinds.leadingAnchor.constraint(greaterThanOrEqualTo: close.trailingAnchor, constant: LedgerSpace.small),
            ])
        }

        override func fill() {
            kinds.fill(content.kind, label: content.label)
            rebind()
        }

        override func rebind() {
            more.menu = UIMenu(children: content.lines.map { line in
                let action = UIAction(title: line.title, image: UIImage(systemName: line.symbol)) { _ in line.tap.run(()) }
                action.accessibilityIdentifier = line.id
                return action
            })
        }
    }
}

/// 支出 / 收入 / 转账, in a capsule.
@MainActor
final class LedgerUIKindKeys: UIView {
    var pick: (ManualEntryKind) -> Void = { _ in }
    private let keys = ManualEntryKind.allCases.map { _ in KindKey() }

    init(identifier: String) {
        super.init(frame: .zero)
        let ground = LedgerUIWell(radius: nil)
        let row = LedgerUI.stack(keys, axis: .horizontal)
        LedgerUIPins(ground, in: self).set(.zero)
        LedgerUIPins(row, in: self).set(NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        accessibilityContainerType = .semanticGroup
        for (key, kind) in zip(keys, ManualEntryKind.allCases) {
            key.accessibilityIdentifier = "\(identifier)-\(kind.rawValue)"
            key.tap = { [weak self] in self?.pick(kind) }
        }
    }

    required init?(coder: NSCoder) { nil }

    func fill(_ chosen: ManualEntryKind, label: String) {
        accessibilityLabel = label
        for (key, kind) in zip(keys, ManualEntryKind.allCases) { key.fill(kind.title, selected: kind == chosen) }
    }

    private final class KindKey: LedgerUIEntryControl {
        private let ground = LedgerUIWell(color: .ledgerThemed(.mark), radius: nil)
        private let title = UILabel()

        init() {
            super.init()
            ground.isUserInteractionEnabled = false
            ground.translatesAutoresizingMaskIntoConstraints = false
            addSubview(ground)
            title.numberOfLines = 1
            title.adjustsFontSizeToFitWidth = true
            title.minimumScaleFactor = 0.7
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            hold(title, NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14), centered: true)
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 44),
                ground.heightAnchor.constraint(equalToConstant: 36),
                ground.centerYAnchor.constraint(equalTo: centerYAnchor),
                ground.leadingAnchor.constraint(equalTo: leadingAnchor),
                ground.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ text: String, selected: Bool) {
            let font = LedgerUI.font(LedgerType.body, selected ? .medium : .regular)
            // Large text keeps to the height of the key.
            LedgerUI.set(title, text, font: font.withSize(font.pointSize * max(0.7, min(1, 36 / font.lineHeight))),
                         color: .ledgerThemed(selected ? .onMark : .secondary))
            accessibilityLabel = text
            accessibilityTraits = selected ? [.button, .selected] : .button
            LedgerUIEntryMotion.toggle(self) { self.ground.alpha = selected ? 1 : 0 }
        }
    }
}

/// The same alone, in the middle of a page.
struct LedgerUIEntryKinds: LedgerUIFormContent {
    var kind: ManualEntryKind
    var label: String
    var identifier: String
    var foot: CGFloat
    var select: LedgerUIFormAction<ManualEntryKind>

    func makeContentView() -> any UIView & UIContentView { KindsView(self) }

    private final class KindsView: LedgerUIFormContentView<LedgerUIEntryKinds> {
        private var keys: LedgerUIKindKeys!

        override func build() {
            keys = LedgerUIKindKeys(identifier: content.identifier)
            keys.pick = { [weak self] in self?.content.select.run($0) }
            pin(LedgerUI.stack([keys], alignment: .center), NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: content.foot, trailing: 0))
        }

        override func fill() { keys.fill(content.kind, label: content.label) }
    }
}

@MainActor
enum LedgerUIEntryMotion {
    /// `LedgerMotion.toggle`, once `view` is on screen.
    static func toggle(_ view: UIView, _ change: @escaping () -> Void) {
        guard view.window != nil, !UIAccessibility.isReduceMotionEnabled else { return change() }
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState], animations: change)
    }

    /// One label's words giving way to others.
    static func swap(_ label: UILabel, to text: String, font: UIFont, color: UIColor) {
        guard label.window != nil, let last = label.attributedText?.string, last != text, !UIAccessibility.isReduceMotionEnabled else {
            return LedgerUI.set(label, text, font: font, color: color)
        }
        UIView.transition(with: label, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            LedgerUI.set(label, text, font: font, color: color)
        }
    }
}

// MARK: - The amount

struct LedgerUIEntryAmount: LedgerUIFormContent {
    var symbol: String
    var digits: String
    var token: LedgerThemeToken
    /// The keypad writes here.
    var caret: Bool
    var spoken: String
    var currency: String
    var currencies: [String]
    /// What a sum comes to, while it is typed.
    var result: String?
    var tap: LedgerUIFormAction<Void>
    var pick: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { AmountView(self) }

    private final class AmountView: LedgerUIFormContentView<LedgerUIEntryAmount> {
        private let press = LedgerUIEntryControl()
        private let symbol = UILabel()
        private let digits = LedgerUIRollingLabel()
        private let caret = UIView()
        private let menu = MenuButton(type: .custom)
        private let currency = UILabel()
        private let result = UILabel()
        private var onCurrency: NSLayoutConstraint!
        private var onResult: NSLayoutConstraint!

        override func build() {
            digits.numberOfLines = 1
            digits.adjustsFontSizeToFitWidth = true
            digits.minimumScaleFactor = 0.4
            digits.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            digits.setContentHuggingPriority(.required, for: .horizontal)
            symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
            caret.backgroundColor = .ledgerThemed(.ink)
            caret.layer.cornerRadius = 1
            result.numberOfLines = 1
            let chevron = LedgerUI.symbol("chevron.down", size: 9, weight: .semibold, color: .ledgerThemed(.meta))
            let name = LedgerUI.stack([currency, chevron], axis: .horizontal, spacing: 4, alignment: .center)
            name.isUserInteractionEnabled = false
            menu.showsMenuAsPrimaryAction = true
            let homes: [(UIView, UIView)] = [(symbol, press), (digits, press), (caret, press), (name, menu), (press, self), (menu, self), (result, self)]
            for (view, home) in homes {
                view.translatesAutoresizingMaskIntoConstraints = false
                if home === press { view.isUserInteractionEnabled = false }
                home.addSubview(view)
            }
            for view in [currency, result] { view.setContentCompressionResistancePriority(.required, for: .horizontal) }
            onCurrency = currency.lastBaselineAnchor.constraint(equalTo: digits.lastBaselineAnchor)
            onResult = result.lastBaselineAnchor.constraint(equalTo: digits.lastBaselineAnchor)
            // As low as its two sides let it be.
            let low = heightAnchor.constraint(equalToConstant: 0)
            low.priority = .fittingSizeLevel
            NSLayoutConstraint.activate([
                low,
                press.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LedgerSpace.page + 4),
                press.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: LedgerSpace.medium),
                bottomAnchor.constraint(greaterThanOrEqualTo: press.bottomAnchor, constant: LedgerSpace.medium),
                symbol.leadingAnchor.constraint(equalTo: press.leadingAnchor),
                symbol.lastBaselineAnchor.constraint(equalTo: digits.lastBaselineAnchor),
                digits.leadingAnchor.constraint(equalTo: symbol.trailingAnchor, constant: 4),
                digits.topAnchor.constraint(equalTo: press.topAnchor),
                digits.bottomAnchor.constraint(equalTo: press.bottomAnchor),
                caret.leadingAnchor.constraint(equalTo: digits.trailingAnchor, constant: 4),
                caret.widthAnchor.constraint(equalToConstant: 2),
                caret.heightAnchor.constraint(equalToConstant: 34),
                caret.bottomAnchor.constraint(equalTo: digits.lastBaselineAnchor),
                caret.trailingAnchor.constraint(equalTo: press.trailingAnchor),
                menu.leadingAnchor.constraint(greaterThanOrEqualTo: press.trailingAnchor, constant: LedgerSpace.small * 3),
                menu.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LedgerSpace.page - 4),
                menu.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: LedgerSpace.medium),
                menu.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
                menu.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
                bottomAnchor.constraint(greaterThanOrEqualTo: menu.bottomAnchor, constant: LedgerSpace.medium),
                name.trailingAnchor.constraint(equalTo: menu.trailingAnchor),
                name.leadingAnchor.constraint(greaterThanOrEqualTo: menu.leadingAnchor),
                name.centerYAnchor.constraint(equalTo: menu.centerYAnchor),
                name.topAnchor.constraint(greaterThanOrEqualTo: menu.topAnchor),
                result.topAnchor.constraint(equalTo: menu.bottomAnchor),
                result.trailingAnchor.constraint(equalTo: menu.trailingAnchor),
                result.leadingAnchor.constraint(greaterThanOrEqualTo: press.trailingAnchor, constant: LedgerSpace.small * 3),
            ])
            let snug = menu.heightAnchor.constraint(equalToConstant: 32)
            snug.priority = .defaultHigh
            snug.isActive = true
            press.accessibilityIdentifier = "manual-entry-amount"
            press.tap = { [weak self] in self?.content.tap.run(()) }
        }

        override func fill() {
            LedgerUI.set(symbol, content.symbol, font: LedgerAgentRowType.font(LedgerType.title, .medium, relativeTo: .title1),
                         color: .ledgerThemed(.meta))
            caret.isHidden = !content.caret
            press.accessibilityLabel = content.spoken
            LedgerUI.set(currency, content.currency, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            menu.accessibilityLabel = String(localized: "选择货币，当前\(content.currency)")
            result.isHidden = content.result == nil
            LedgerUIEntryMotion.swap(result, to: content.result ?? "", font: LedgerUI.font(LedgerType.title).ledgerMonospacedDigits,
                                     color: .ledgerThemed(.secondary))
            onCurrency.isActive = false
            onResult.isActive = false
            (content.result == nil ? onCurrency : onResult).isActive = true
            digits.roll(to: figure())
            setNeedsLayout()
            rebind()
        }

        override func rebind() {
            menu.menu = UIMenu(title: "", options: .singleSelection, children: content.currencies.map { code in
                UIAction(title: code, state: code == content.currency ? .on : .off) { [weak self] _ in self?.content.pick.run(code) }
            })
        }

        /// The digits, in a smaller font where the row is too narrow for them:
        /// the row is then lower too.
        private func figure() -> NSAttributedString {
            let font = LedgerAgentRowType.font(LedgerType.entry, .semibold, relativeTo: .largeTitle).ledgerMonospacedDigits
            func text(_ font: UIFont) -> NSAttributedString {
                NSAttributedString(string: content.digits, attributes: [
                    .font: font, .foregroundColor: UIColor.ledgerThemed(content.token), .kern: -1,
                ])
            }
            let full = text(font)
            guard bounds.width > 0 else { return full }
            let side = max(44, currency.intrinsicContentSize.width + 20, content.result == nil ? 0 : result.intrinsicContentSize.width)
            let room = bounds.width - 2 * (LedgerSpace.page + 4) - symbol.intrinsicContentSize.width - 10 - LedgerSpace.small * 3 - side
            // The kern stays as it is.
            let kerns = CGFloat(content.digits.count)
            let scale = (room + kerns) / (full.size().width + kerns)
            return scale < 1 ? text(font.withSize((font.pointSize * max(0.4, scale) * 4).rounded(.down) / 4)) : full
        }

        override func layoutSubviews() {
            let next = figure()
            if digits.attributedText?.size() != next.size() { digits.attributedText = next }
            super.layoutSubviews()
            press.layoutIfNeeded()
            digits.play()
        }
    }

    private final class MenuButton: UIButton {
        override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.75 : 1 } }
    }
}

/// A figure whose new digits rise into place as the old ones leave
/// (`contentTransition(.numericText())`). Its owner calls `play` once the
/// label has its new size.
@MainActor
final class LedgerUIRollingLabel: UILabel {
    private var last: NSAttributedString?
    private var ghosts: [UILabel] = []

    func roll(to next: NSAttributedString) {
        if let shown = attributedText, shown.string != next.string, window != nil, !UIAccessibility.isReduceMotionEnabled { last = shown }
        attributedText = next
    }

    /// Shows `next` at once, whatever is still rolling.
    func settle(on next: NSAttributedString) {
        last = nil
        if !ghosts.isEmpty { sweep() }
        attributedText = next
    }

    func play() {
        guard let last, let next = attributedText else { return }
        self.last = nil
        sweep()
        // Digits made smaller to fit just change.
        func font(_ text: NSAttributedString) -> UIFont? { text.length == 0 ? nil : text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont }
        guard bounds.width > 0, next.size().width <= bounds.width + 1, font(last) == font(next) else { return }
        let shared = zip(last.string, next.string).prefix { $0 == $1 }.count
        func piece(_ text: NSAttributedString, from start: Int, to end: Int) -> UILabel? {
            guard end > start else { return nil }
            let label = UILabel()
            label.attributedText = text.attributedSubstring(from: NSRange(location: start, length: end - start))
            let before = start == 0 ? 0 : text.attributedSubstring(from: NSRange(location: 0, length: start)).size().width
            label.frame = CGRect(x: before, y: 0, width: label.attributedText!.size().width.rounded(.up) + 1, height: bounds.height)
            addSubview(label)
            ghosts.append(label)
            return label
        }
        _ = piece(next, from: 0, to: shared)
        let old = piece(last, from: shared, to: last.length)
        let new = piece(next, from: shared, to: next.length)
        setNeedsDisplay()
        let step = bounds.height * 0.35
        new?.alpha = 0
        new?.transform = CGAffineTransform(translationX: 0, y: step)
        let mine = ghosts
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            new?.alpha = 1
            new?.transform = .identity
            old?.alpha = 0
            old?.transform = CGAffineTransform(translationX: 0, y: -step)
        } completion: { [weak self] _ in
            guard let self, ghosts == mine else { return }
            sweep()
        }
    }

    private func sweep() {
        for ghost in ghosts { ghost.removeFromSuperview() }
        ghosts = []
        setNeedsDisplay()
    }

    /// The pieces show the figure while it rolls.
    override func drawText(in rect: CGRect) {
        if ghosts.isEmpty { super.drawText(in: rect) }
    }
}

// MARK: - Payee and note

/// The two lines to write in, the first of them ready to be written.
struct LedgerUIEntryFields: LedgerUIFormContent {
    enum Field: Hashable { case payee, narration }

    var payeeTitle: String
    var payee: String
    var narration: String
    var first: Field
    var write: LedgerUIFormAction<(Field, String)>
    /// Where the caret is; nil once it left both.
    var focus: LedgerUIFormAction<Field?>
    var done: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { FieldsView(self) }

    private final class FieldsView: LedgerUIFormContentView<LedgerUIEntryFields>, UITextFieldDelegate {
        private let payee = UITextField()
        private let narration = UITextField()
        private let payeeTitle = UILabel()
        private let narrationTitle = UILabel()
        private var began = false

        override func build() {
            let rows = LedgerUI.stack([box(payeeTitle, payee), box(narrationTitle, narration)], spacing: 6)
            pin(rows, NSDirectionalEdgeInsets(top: LedgerSpace.medium, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
            payee.returnKeyType = .next
            narration.returnKeyType = .done
            payee.accessibilityIdentifier = "manual-entry-payee"
            narration.accessibilityIdentifier = "manual-entry-narration"
            for (field, value) in [(payee, Field.payee), (narration, .narration)] {
                field.delegate = self
                // The caret is the system's, not the page's ink.
                field.tintColor = .systemBlue
                field.addAction(UIAction { [weak self, weak field] _ in
                    self?.content.write.run((value, field?.text ?? ""))
                }, for: .editingChanged)
            }
        }

        private func box(_ title: UILabel, _ field: UITextField) -> UIView {
            title.setContentHuggingPriority(.required, for: .horizontal)
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            title.isAccessibilityElement = false
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let well = LedgerUIWell(radius: LedgerRound.inset)
            let row = LedgerUI.stack([title, field], axis: .horizontal, spacing: LedgerSpace.card, alignment: .center)
            row.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: LedgerSpace.card),
                row.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -LedgerSpace.card),
                row.topAnchor.constraint(equalTo: well.topAnchor),
                row.bottomAnchor.constraint(equalTo: well.bottomAnchor),
                well.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
                field.heightAnchor.constraint(equalTo: row.heightAnchor),
            ])
            well.addGestureRecognizer(FieldTap(field))
            return well
        }

        override func fill() {
            for (label, field, title) in [(payeeTitle, payee, content.payeeTitle), (narrationTitle, narration, String(localized: "备注"))] {
                LedgerUI.set(label, title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
                field.font = LedgerUI.font(LedgerType.body, .medium)
                field.textColor = .ledgerThemed(.ink)
                field.placeholder = String(localized: "选填")
                field.accessibilityLabel = title
            }
            rebind()
        }

        override func rebind() {
            // Setting the same words would move the caret and end a word half typed.
            for (field, text) in [(payee, content.payee), (narration, content.narration)] where field.markedTextRange == nil && field.text != text {
                field.text = text
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !began else { return }
            began = true
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil else { return }
                (content.first == .payee ? payee : narration).becomeFirstResponder()
            }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            content.focus.run(textField === payee ? .payee : .narration)
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            // Moving from one field to the other passes straight through.
            DispatchQueue.main.async { [weak self] in
                guard let self, !payee.isFirstResponder, !narration.isFirstResponder else { return }
                content.focus.run(nil)
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if textField === payee { narration.becomeFirstResponder() } else { content.done.run(()) }
            return true
        }
    }

    /// Beside the words, a box still puts the caret in its field.
    private final class FieldTap: UITapGestureRecognizer {
        private weak var field: UITextField?

        init(_ field: UITextField) {
            self.field = field
            super.init(target: nil, action: nil)
            addTarget(self, action: #selector(begin))
            cancelsTouchesInView = false
        }

        @objc private func begin() { field?.becomeFirstResponder() }
    }
}

/// Merchants written before, under the payee.
struct LedgerUIEntrySuggestions: LedgerUIFormContent {
    struct Line: Equatable {
        var id: String
        var symbol: String
        var title: String
        var detail: String?
        var aside: String
    }

    var lines: [Line]
    var pick: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { SuggestionsView(self) }

    private final class SuggestionsView: LedgerUIFormContentView<LedgerUIEntrySuggestions> {
        private let rows = UIStackView()

        override func build() {
            rows.axis = .vertical
            pin(rows, NSDirectionalEdgeInsets(top: LedgerSpace.small, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
        }

        override func fill() {
            for old in rows.arrangedSubviews { old.removeFromSuperview() }
            for line in content.lines { rows.addArrangedSubview(row(line)) }
        }

        private func row(_ line: Line) -> UIView {
            let title = LedgerUI.label(line.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: 1)
            let detail = line.detail.map { LedgerUI.label($0, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1) }
            let words = LedgerUI.stack([title, detail].compactMap(\.self), spacing: 2)
            let aside = LedgerUI.label(line.aside, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
            aside.setContentCompressionResistancePriority(.required, for: .horizontal)
            aside.setContentHuggingPriority(.required, for: .horizontal)
            let whole = LedgerUI.stack([LedgerUIRoundSymbol(line.symbol), words, aside], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            let press = LedgerUIEntryControl()
            press.hold(whole, NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12), centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
            press.accessibilityIdentifier = "manual-entry-merchant-\(line.id)"
            press.accessibilityLabel = LedgerUI.spoken([line.title, line.detail ?? "", line.aside])
            press.tap = { [weak self] in self?.content.pick.run(line.id) }
            return press
        }
    }
}

/// A 34pt symbol in a round well.
@MainActor
final class LedgerUIRoundSymbol: UIView {
    private let image = UIImageView()

    init(_ symbol: String = "folder") {
        super.init(frame: .zero)
        backgroundColor = LedgerUIPalette.entryWell
        layer.cornerRadius = 17
        image.contentMode = .center
        image.tintColor = .ledgerThemed(.ink)
        image.translatesAutoresizingMaskIntoConstraints = false
        addSubview(image)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 34),
            heightAnchor.constraint(equalToConstant: 34),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        set(symbol)
    }

    required init?(coder: NSCoder) { nil }

    func set(_ symbol: String) { image.image = LedgerAgentRowType.symbol(symbol, size: 15) }
}

extension LedgerUIPalette {
    /// `BalancedPalette.well`.
    static let entryWell = UIColor.ledgerThemed(.well)
    /// `BalancedPalette.raised`: the lifted half of a well.
    static let raised = UIColor { $0.userInterfaceStyle == .dark ? .ledgerThemed(.mark).resolvedColor(with: $0) : .white }
}

// MARK: - The foot

/// Payee and note, date, tags, split: small capsules over the keypad.
struct LedgerUIEntryChips: LedgerUIFormContent {
    struct Chip: Equatable {
        var id: String
        var symbol: String
        var text: String?
        var quiet = false
        /// Takes the room the others leave.
        var fills = false
        var spoken: String
        var tap: LedgerUIFormAction<Void>
    }

    var chips: [Chip]

    func makeContentView() -> any UIView & UIContentView { ChipsView(self) }

    private final class ChipsView: LedgerUIFormContentView<LedgerUIEntryChips> {
        private let row = UIStackView()
        private var views: [String: ChipView] = [:]

        override func build() {
            row.spacing = LedgerSpace.small
            pin(row, NSDirectionalEdgeInsets(top: LedgerSpace.small, leading: LedgerSpace.page, bottom: LedgerSpace.medium, trailing: LedgerSpace.page))
        }

        override func fill() {
            for (index, chip) in content.chips.enumerated() {
                let view = views[chip.id] ?? ChipView(fills: chip.fills)
                views[chip.id] = view
                view.fill(chip)
                view.isHidden = false
                if view.superview == nil { row.insertArrangedSubview(view, at: min(index, row.arrangedSubviews.count)) }
            }
            let shown = Set(content.chips.map(\.id))
            for (id, view) in views where !shown.contains(id) { view.isHidden = true }
            rebind()
        }

        override func rebind() {
            for chip in content.chips { views[chip.id]?.tap = { chip.tap.run(()) } }
        }
    }

    private final class ChipView: LedgerUIEntryControl {
        private let image = UIImageView()
        private let label = UILabel()

        init(fills: Bool) {
            super.init()
            backgroundColor = .ledgerThemed(.sunken)
            layer.cornerCurve = .continuous
            image.contentMode = .center
            image.setContentHuggingPriority(.required, for: .horizontal)
            image.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.numberOfLines = 1
            label.setContentCompressionResistancePriority(fills ? .defaultLow : .required, for: .horizontal)
            let row = LedgerUI.stack([image, label], axis: .horizontal, spacing: 6, alignment: .center)
            row.isUserInteractionEnabled = false
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            let end = trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: 14)
            end.priority = fills ? .fittingSizeLevel : .init(999)
            NSLayoutConstraint.activate([
                widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
                heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                row.centerYAnchor.constraint(equalTo: centerYAnchor),
                row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
                trailingAnchor.constraint(greaterThanOrEqualTo: row.trailingAnchor, constant: 14),
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                end,
            ])
            setContentHuggingPriority(fills ? .defaultLow - 1 : .required, for: .horizontal)
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ chip: Chip) {
            let color = UIColor.ledgerThemed(chip.quiet ? .meta : .ink)
            image.image = LedgerAgentRowType.symbol(chip.symbol, size: 13)
            image.tintColor = color
            label.isHidden = chip.text == nil
            LedgerUI.set(label, chip.text ?? "", font: LedgerUI.font(LedgerType.body).ledgerMonospacedDigits, color: color)
            accessibilityIdentifier = chip.id
            accessibilityLabel = chip.spoken
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = bounds.height / 2
        }
    }
}

/// `ManualEntryKeypadView`: digits, plus and minus, and the action, which is
/// two keys tall and turns into `=` while a sum is waiting.
struct LedgerUIEntryKeypad: LedgerUIFormContent {
    enum Key: Equatable { case digit(String), sign(String), delete, clear, action }

    var title: String
    var saving: Bool
    var press: LedgerUIFormAction<Key>

    func makeContentView() -> any UIView & UIContentView { KeypadView(self) }

    private final class KeypadView: LedgerUIFormContentView<LedgerUIEntryKeypad>, LedgerUIEntryFitting {
        private let action = KeyView(token: .fill)
        private let wheel = UIActivityIndicatorView(style: .medium)
        private var heights: [NSLayoutConstraint] = []
        private var tall: NSLayoutConstraint!
        private let gap: CGFloat = 6

        override func build() {
            let columns = [["7", "4", "1", "."], ["8", "5", "2", "0"], ["9", "6", "3"]].map { digits in digits.map(digit) }
            let keys = [columns[0], columns[1], columns[2] + [deleteKey()],
                        [sign("+", "plus", String(localized: "加")), sign("-", "minus", String(localized: "减")), action]]
            let stacks = keys.map { LedgerUI.stack($0, spacing: gap) }
            let row = LedgerUI.stack(stacks, axis: .horizontal, spacing: gap)
            row.distribution = .fillEqually
            pin(row, NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page, bottom: LedgerSpace.small, trailing: LedgerSpace.page))
            heights = keys.joined().filter { $0 !== action }.map { $0.heightAnchor.constraint(equalToConstant: 52) }
            tall = action.heightAnchor.constraint(equalToConstant: 104 + gap)
            // The columns are as tall as each other; the sums may round apart.
            for height in heights + [tall!] { height.priority = .init(998) }
            NSLayoutConstraint.activate(heights + [tall])
            action.accessibilityIdentifier = "transaction-edit-save"
            action.tap = { [weak self] in self?.content.press.run(.action) }
            wheel.color = .ledgerThemed(.onFill)
            wheel.translatesAutoresizingMaskIntoConstraints = false
            action.addSubview(wheel)
            NSLayoutConstraint.activate([
                wheel.centerXAnchor.constraint(equalTo: action.centerXAnchor),
                wheel.centerYAnchor.constraint(equalTo: action.centerYAnchor),
            ])
        }

        func fit(pageHeight: CGFloat) {
            let height: CGFloat = pageHeight < 700 ? 44 : 52
            guard heights.first?.constant != height else { return }
            for constraint in heights { constraint.constant = height }
            tall.constant = height * 2 + gap
        }

        override func fill() {
            action.show(content.saving ? "" : content.title)
            action.isEnabled = !content.saving
            if content.saving { wheel.startAnimating() } else { wheel.stopAnimating() }
            action.accessibilityLabel = content.saving ? String(localized: "正在验证并保存")
                : content.title == "=" ? String(localized: "等于") : content.title
        }

        private func run(_ key: Key) {
            LedgerFeedback.light()
            content.press.run(key)
        }

        private func digit(_ digit: String) -> KeyView {
            let key = KeyView(token: .sunken)
            key.show(digit)
            key.accessibilityLabel = digit == "." ? String(localized: "小数点") : digit
            key.accessibilityIdentifier = "manual-entry-key-\(digit)"
            key.tap = { [weak self] in self?.run(.digit(digit)) }
            return key
        }

        private func sign(_ operation: String, _ symbol: String, _ label: String) -> KeyView {
            let key = KeyView(token: .well)
            key.show(symbol: symbol, size: 17, weight: .medium)
            key.accessibilityLabel = label
            key.accessibilityIdentifier = "manual-entry-key-\(symbol)"
            key.tap = { [weak self] in self?.run(.sign(operation)) }
            return key
        }

        /// Held, it empties the amount.
        private func deleteKey() -> KeyView {
            let key = KeyView(token: .sunken)
            key.show(symbol: "delete.left", size: 18, weight: .regular)
            key.accessibilityLabel = String(localized: "删除")
            key.accessibilityTraits = [.button, .keyboardKey]
            key.accessibilityIdentifier = "manual-entry-key-delete"
            key.tap = { [weak self] in self?.run(.delete) }
            key.accessibilityCustomActions = [UIAccessibilityCustomAction(name: String(localized: "清空")) { [weak self] _ in
                self?.run(.clear)
                return true
            }]
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(emptied))
            hold.minimumPressDuration = 0.4
            key.addGestureRecognizer(hold)
            return key
        }

        @objc private func emptied(_ hold: UILongPressGestureRecognizer) {
            if hold.state == .began { run(.clear) }
        }
    }

    private final class KeyView: LedgerUIEntryControl {
        private let label = UILabel()
        private let strong: Bool
        private var color: UIColor { .ledgerThemed(strong ? .onFill : .ink) }

        init(token: LedgerThemeToken) {
            strong = token == .fill
            super.init(shrinks: true)
            backgroundColor = .ledgerThemed(token)
            layer.cornerRadius = LedgerRound.inset
            layer.cornerCurve = .continuous
        }

        required init?(coder: NSCoder) { nil }

        func show(_ text: String) {
            if label.superview == nil {
                label.numberOfLines = 1
                label.adjustsFontSizeToFitWidth = true
                label.minimumScaleFactor = 0.6
                hold(label, NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6), centered: true)
            }
            LedgerUIEntryMotion.swap(label, to: text, font: LedgerUI.font(LedgerType.title, strong ? .semibold : .medium), color: color)
            label.textAlignment = .center
        }

        func show(symbol: String, size: CGFloat, weight: UIImage.SymbolWeight) {
            hold(LedgerUI.symbol(symbol, size: size, weight: weight, color: color), centered: true)
        }
    }
}

/// `.balanced(.primary)`, `.balanced(.outline)` or bare words across the page.
struct LedgerUIEntryButton: LedgerUIFormContent {
    var id: String
    var title: String
    var spoken: String?
    var look = Look.primary
    var busy = false
    var enabled = true
    var insets = NSDirectionalEdgeInsets(top: LedgerSpace.small, leading: LedgerSpace.page, bottom: LedgerSpace.small, trailing: LedgerSpace.page)
    var tap: LedgerUIFormAction<Void>

    enum Look { case primary, outline, words }

    func makeContentView() -> any UIView & UIContentView { ButtonView(self) }

    private final class ButtonView: LedgerUIFormContentView<LedgerUIEntryButton> {
        private let press = LedgerUIEntryControl()
        private let ground = LedgerUIWell(radius: nil)
        private let label = UILabel()
        private let wheel = UIActivityIndicatorView(style: .medium)

        override func build() {
            press.hold(ground)
            let row = LedgerUI.stack([wheel, label], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
            row.isUserInteractionEnabled = false
            row.translatesAutoresizingMaskIntoConstraints = false
            press.addSubview(row)
            wheel.color = .ledgerThemed(.onFill)
            pin(press, content.insets, least: 48)
            NSLayoutConstraint.activate([
                row.centerXAnchor.constraint(equalTo: press.centerXAnchor),
                row.centerYAnchor.constraint(equalTo: press.centerYAnchor),
                row.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor),
                row.leadingAnchor.constraint(greaterThanOrEqualTo: press.leadingAnchor, constant: 18),
            ])
            press.tap = { [weak self] in self?.content.tap.run(()) }
        }

        override func fill() {
            let enabled = content.enabled && !content.busy
            let color: LedgerThemeToken = switch content.look {
            case .primary: .onFill
            case .outline: .ink
            case .words: .secondary
            }
            ground.backgroundColor = content.look == .words ? .clear : .ledgerThemed(content.look == .primary ? .fill : .sunken)
            LedgerUI.set(label, content.title, font: LedgerUI.font(LedgerType.body, content.look == .words ? .regular : .medium), color: .ledgerThemed(color))
            if content.busy { wheel.startAnimating() } else { wheel.stopAnimating() }
            press.isEnabled = enabled
            press.accessibilityTraits = enabled ? .button : [.button, .notEnabled]
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = content.spoken ?? content.title
        }
    }
}
#endif
