#if os(iOS)
import SwiftUI
import UIKit

// The cards of the conversation a ledger is set up in: what the assistant asks
// with chips and fields instead of one question after another, and the ways to
// bring a ledger in. A card is a column of things known by name, so that one
// comes or goes while the rest, and whatever is being written, stay.

/// One thing on a card.
struct LedgerUISetupItem: Equatable {
    var id: String
    var content: any LedgerUIFormContent
    /// The space over it, where that is not the card's own.
    var gap: CGFloat?

    init(_ id: String, _ content: any LedgerUIFormContent, gap: CGFloat? = nil) {
        self.id = id
        self.content = content
        self.gap = gap
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.gap == rhs.gap && lhs.content.same(as: rhs.content) }
}

/// Views under one another, each kept for as long as its item is there.
@MainActor
private final class SetupColumn: UIStackView {
    private var kept: [String: any UIView & UIContentView] = [:]
    private var order: [String] = []

    init(spacing: CGFloat) {
        super.init(frame: .zero)
        axis = .vertical
        self.spacing = spacing
    }

    required init(coder: NSCoder) { fatalError("SetupColumn is made in code") }

    /// Whether other things are there than were.
    @discardableResult
    func show(_ items: [LedgerUISetupItem]) -> Bool {
        let names = items.map(\.id), changed = names != order
        for id in order where !names.contains(id) { kept.removeValue(forKey: id)?.removeFromSuperview() }
        var before: UIView?
        for (index, item) in items.enumerated() {
            let view: any UIView & UIContentView
            if let old = kept[item.id], old.supports(item.content) {
                old.configuration = item.content
                view = old
            } else {
                kept[item.id]?.removeFromSuperview()
                view = item.content.makeContentView()
                kept[item.id] = view
            }
            // Moved only where it has to be: a field taken out would stop its writing.
            if !arrangedSubviews.indices.contains(index) || arrangedSubviews[index] !== view { insertArrangedSubview(view, at: index) }
            if let before { setCustomSpacing(item.gap ?? UIStackView.spacingUseDefault, after: before) }
            before = view
        }
        order = names
        return changed
    }

    /// Where each view stands in its own column, here and in the columns within.
    func places() -> [(view: UIView, y: CGFloat)] {
        arrangedSubviews.flatMap { view in
            [(view, view.center.y - view.bounds.height / 2)] + ((view as? any SetupNest)?.column.places() ?? [])
        }
    }
}

/// A view that is a column of others.
@MainActor
private protocol SetupNest: UIView {
    var column: SetupColumn { get }
}

/// A rounded ground with a line around it; a capsule without `radius`.
@MainActor
private final class SetupGround: UIView {
    private let radius: CGFloat?
    private var token = LedgerThemeToken.rule

    init(radius: CGFloat? = LedgerRound.inset) {
        self.radius = radius
        super.init(frame: .zero)
        backgroundColor = .ledgerThemed(.page)
        layer.cornerRadius = radius ?? 0
        layer.cornerCurve = .continuous
        edge(.rule, 0.5)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: SetupGround, _) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    func edge(_ token: LedgerThemeToken, _ width: CGFloat) {
        self.token = token
        layer.borderWidth = width
        paint()
    }

    private func paint() { layer.borderColor = UIColor.ledgerThemed(token).resolvedColor(with: traitCollection).cgColor }

    override func layoutSubviews() {
        super.layoutSubviews()
        if radius == nil { layer.cornerRadius = min(bounds.width, bounds.height) / 2 }
    }
}

@MainActor
private enum SetupPiece {
    static func words(_ text: String, _ size: CGFloat, _ token: LedgerThemeToken, weight: UIFont.Weight = .regular, lines: Int = 0,
                      lineSpacing: CGFloat = 0) -> UILabel {
        LedgerUI.label(text, font: LedgerUI.font(size, weight), color: .ledgerThemed(token), lines: lines, lineSpacing: lineSpacing)
    }

    /// `view` in the middle of a row at least so high.
    static func row(_ view: UIView, least: CGFloat, leading: CGFloat = 14, trailing: CGFloat = 14, pad: CGFloat = 0) -> UIView {
        let box = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: leading),
            view.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -trailing),
            view.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            view.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor, constant: pad),
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: least),
        ])
        return box
    }

    /// Only as wide as it has to be.
    static func snug(_ view: UIView) {
        let none = view.widthAnchor.constraint(equalToConstant: 0)
        none.priority = .init(200)
        none.isActive = true
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// A gap that takes what is left of a line.
    static func gap(_ least: CGFloat) -> UIView {
        let view = LedgerUI.spacer()
        view.widthAnchor.constraint(greaterThanOrEqualToConstant: least).isActive = true
        return view
    }

    /// A field's width: this much where there is room, less where there is not.
    static func wide(_ view: UIView, _ most: CGFloat) {
        let whole = view.widthAnchor.constraint(equalToConstant: most)
        whole.priority = .init(700)
        NSLayoutConstraint.activate([whole, view.widthAnchor.constraint(lessThanOrEqualToConstant: most)])
    }
}

// MARK: - The card

/// `ledgerCard`: a column of things on the grey ground.
struct LedgerUISetupCard: LedgerUIFormContent {
    var id: String?
    var items: [LedgerUISetupItem]
    var spacing: CGFloat = 10
    var padding: CGFloat = 12
    var enabled = true

    func makeContentView() -> any UIView & UIContentView { CardView(self) }

    private final class CardView: LedgerUIFormContentView<LedgerUISetupCard> {
        private var column: SetupColumn!

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard let next = configuration as? LedgerUISetupCard else { return false }
            return next.spacing == content.spacing && next.padding == content.padding
        }

        override func build() {
            backgroundColor = LedgerUIPalette.surface
            tintColor = .ledgerThemed(.fill)
            layer.cornerRadius = LedgerRound.card
            layer.cornerCurve = .continuous
            // Its height may still be on the way to what it holds.
            clipsToBounds = true
            column = SetupColumn(spacing: content.spacing)
            column.translatesAutoresizingMaskIntoConstraints = false
            addSubview(column)
            let foot = bottomAnchor.constraint(equalTo: column.bottomAnchor, constant: content.padding)
            // More than the size it is asked for without a height, and less
            // than any view's own: the column never gives way to the card.
            foot.priority = .init(55)
            NSLayoutConstraint.activate([
                column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: content.padding),
                trailingAnchor.constraint(equalTo: column.trailingAnchor, constant: content.padding),
                column.topAnchor.constraint(equalTo: topAnchor, constant: content.padding),
                foot,
            ])
        }

        override func fill() {
            accessibilityIdentifier = content.id
            isUserInteractionEnabled = content.enabled
            guard window != nil, bounds.width > 0, !UIAccessibility.isReduceMotionEnabled else {
                column.show(content.items)
                return
            }
            // What stays slides from where it was; what is new fades in.
            var before: [ObjectIdentifier: CGFloat] = [:]
            for place in column.places() { before[ObjectIdentifier(place.view)] = place.y }
            column.show(content.items)
            layoutIfNeeded()
            var moved: [UIView] = [], fresh: [UIView] = []
            for place in column.places() {
                if let old = before[ObjectIdentifier(place.view)] {
                    guard abs(old - place.y) > 0.5 else { continue }
                    place.view.transform = CGAffineTransform(translationX: 0, y: old - place.y)
                    moved.append(place.view)
                } else {
                    place.view.alpha = 0
                    fresh.append(place.view)
                }
            }
            guard !moved.isEmpty || !fresh.isEmpty else { return }
            UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                for view in moved { view.transform = .identity }
                for view in fresh { view.alpha = 1 }
            }
        }

        override func rebind() { column.show(content.items) }
    }
}

/// `ledgerInsetWell`: rows on the page's color with a line around them and
/// between them, which starts at `inset`.
struct LedgerUISetupRows: LedgerUIFormContent {
    var id: String?
    var items: [LedgerUISetupItem]
    var inset: CGFloat = 14

    func makeContentView() -> any UIView & UIContentView { RowsView(self) }

    private final class RowsView: LedgerUIFormContentView<LedgerUISetupRows>, SetupNest {
        let column = SetupColumn(spacing: 1 / max(1, UITraitCollection.current.displayScale))
        private let ground = SetupGround()
        private var lines: [UIView] = []

        override func build() {
            ground.clipsToBounds = true
            LedgerUIPins(column, in: ground).set(.zero)
            pin(ground, .zero)
        }

        override func fill() {
            accessibilityIdentifier = content.id
            if column.show(content.items) { rule() }
        }

        override func rebind() { column.show(content.items) }

        private func rule() {
            for line in lines { line.removeFromSuperview() }
            lines = column.arrangedSubviews.dropLast().map { row in
                let line = UIView()
                line.backgroundColor = .ledgerThemed(.rule)
                line.isUserInteractionEnabled = false
                line.translatesAutoresizingMaskIntoConstraints = false
                ground.addSubview(line)
                NSLayoutConstraint.activate([
                    line.leadingAnchor.constraint(equalTo: ground.leadingAnchor, constant: content.inset),
                    line.trailingAnchor.constraint(equalTo: ground.trailingAnchor),
                    line.topAnchor.constraint(equalTo: row.bottomAnchor),
                    line.heightAnchor.constraint(equalToConstant: column.spacing),
                ])
                return line
            }
        }
    }
}

// MARK: - Words

/// A card's title, with a line under it or a promise beside it.
struct LedgerUISetupHead: LedgerUIFormContent {
    var title: String
    var detail: String?
    /// After a lock, at the line's end.
    var lock: String?

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUISetupHead> {
        private let column = UIStackView()

        override func build() {
            column.axis = .vertical
            column.spacing = 3
            pin(column, NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            let title = SetupPiece.words(content.title, LedgerType.body, .ink, weight: .medium)
            title.accessibilityTraits = .header
            if let lock = content.lock {
                let icon = LedgerUI.symbol("lock.fill", size: LedgerUI.font(LedgerType.note).pointSize, color: .ledgerThemed(.income))
                let promise = LedgerUI.stack([icon, SetupPiece.words(lock, LedgerType.note, .income)], axis: .horizontal, spacing: 6, alignment: .center)
                promise.setContentHuggingPriority(.required, for: .horizontal)
                column.addArrangedSubview(LedgerUI.stack([title, SetupPiece.gap(8), promise], axis: .horizontal, spacing: 8, alignment: .firstBaseline))
            } else {
                column.addArrangedSubview(title)
            }
            if let detail = content.detail { column.addArrangedSubview(SetupPiece.words(detail, LedgerType.note, .meta, lineSpacing: 2)) }
        }
    }
}

/// A line of words between a card's things.
struct LedgerUISetupNote: LedgerUIFormContent {
    var text: String
    var size = LedgerType.note
    var token = LedgerThemeToken.meta
    var strong = false
    /// Before the words; it hops when they change.
    var symbol: String?
    var lineSpacing: CGFloat = 0
    var lines = 0
    var side: CGFloat = 4

    func makeContentView() -> any UIView & UIContentView { NoteView(self) }

    private final class NoteView: LedgerUIFormContentView<LedgerUISetupNote> {
        private let words = UILabel()
        private let icon = LedgerUI.symbol("link", size: 12, weight: .semibold, color: .ledgerThemed(.ink))
        private var shown: String?

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            (configuration as? LedgerUISetupNote)?.side == content.side
        }

        override func build() {
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            pin(LedgerUI.stack([icon, words], axis: .horizontal, spacing: 6, alignment: .center),
                NSDirectionalEdgeInsets(top: 0, leading: content.side, bottom: 0, trailing: content.side))
        }

        override func fill() {
            words.numberOfLines = content.lines
            LedgerUI.set(words, content.text, font: LedgerUI.font(content.size, content.strong ? .medium : .regular),
                         color: .ledgerThemed(content.token), lineSpacing: content.lineSpacing)
            icon.isHidden = content.symbol == nil
            if let symbol = content.symbol {
                icon.image = LedgerAgentRowType.symbol(symbol, size: 12, weight: .semibold)
                icon.tintColor = .ledgerThemed(content.token)
                if let shown, shown != content.text, window != nil { icon.addSymbolEffect(.bounce) }
            }
            shown = content.text
        }
    }
}

/// A line of words with one more thing to tap at its end.
struct LedgerUISetupPromise: LedgerUIFormContent {
    var text: String
    var more: String?
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { PromiseView(self) }

    private final class PromiseView: LedgerUIFormContentView<LedgerUISetupPromise> {
        private let words = UILabel()
        private let title = UILabel()
        private let press = ImportPress()

        override func build() {
            words.numberOfLines = 0
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            press.hold(title, centered: true)
            press.words = [title]
            press.tap = { [weak self] in self?.content.tap.run(()) }
            SetupPiece.snug(press)
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = LedgerUI.stack([words, press], axis: .horizontal, spacing: 16, alignment: .center)
            pin(row, NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        }

        override func fill() {
            LedgerUI.set(words, content.text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(title, content.more ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.ink))
            press.isHidden = content.more == nil
            press.accessibilityLabel = content.more
        }
    }
}

/// `ProgressView` over its words, in the middle.
struct LedgerUISetupOpening: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { OpeningView(self) }

    private final class OpeningView: LedgerUIFormContentView<LedgerUISetupOpening> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let wheel = UIActivityIndicatorView(style: .medium)
            wheel.startAnimating()
            let words = LedgerUI.label(content.text, font: .preferredFont(forTextStyle: .body), color: .secondaryLabel)
            words.textAlignment = .center
            pin(LedgerUI.stack([wheel, words], spacing: 8, alignment: .center), .zero)
        }
    }
}

/// The small wheel and what is being waited for.
struct LedgerUISetupWait: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { WaitView(self) }

    private final class WaitView: LedgerUIFormContentView<LedgerUISetupWait> {
        private let words = UILabel()

        override func build() {
            words.numberOfLines = 0
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let wheel = LedgerUISmallWheel()
            wheel.setContentHuggingPriority(.required, for: .horizontal)
            pin(SetupPiece.row(LedgerUI.stack([wheel, words], axis: .horizontal, spacing: 10, alignment: .center), least: 44), .zero)
        }

        override func fill() { LedgerUI.set(words, content.text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary)) }
    }
}

// MARK: - Chips

/// Something that is on or off, or a way to more of them.
struct LedgerUISetupChip: Equatable {
    var id: String
    var title: String
    var on: Bool
    /// It adds something: a plus, and a dashed line.
    var adds = false
    var identifier: String?
    var tap: LedgerUIFormAction<Void>
}

/// Chips on as many lines as they need.
struct LedgerUISetupChips: LedgerUIFormContent {
    var chips: [LedgerUISetupChip]

    func makeContentView() -> any UIView & UIContentView { ChipsView(self) }

    private final class ChipsView: LedgerUIFormContentView<LedgerUISetupChips> {
        private let flow = SetupFlow()

        override func build() { pin(flow, .zero) }
        override func fill() { flow.show(content.chips) }
        override func rebind() { flow.show(content.chips) }
    }
}

/// `LedgerToggleChip`: a capsule that dips under the finger, so a tap is felt
/// before the card moves.
@MainActor
private final class SetupChip: UIControl {
    private(set) var chip: LedgerUISetupChip?
    private let icon = UIImageView()
    private let title = UILabel()
    private let dashes = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        layer.cornerCurve = .continuous
        dashes.fillColor = nil
        dashes.lineWidth = 0.8
        dashes.lineDashPattern = [3, 3]
        layer.addSublayer(dashes)
        icon.contentMode = .center
        for view in [icon, title] as [UIView] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let line = LedgerUI.stack([icon, title], axis: .horizontal, spacing: 5, alignment: .center)
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        // A chip on its way to another width keeps its words whole.
        let end = trailingAnchor.constraint(equalTo: line.trailingAnchor, constant: 12)
        end.priority = .init(998)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            end,
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])
        isAccessibilityElement = true
        addAction(UIAction { [weak self] _ in self?.press() }, for: .touchUpInside)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: SetupChip, _) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    /// The size its words need, whatever it has now.
    var whole: CGSize {
        let words = title.intrinsicContentSize, mark = icon.isHidden ? 0 : icon.intrinsicContentSize.width + 5
        return CGSize(width: ceil(words.width + mark) + 24, height: max(32, ceil(words.height)))
    }

    private func press() {
        guard let chip else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        chip.tap.run(())
    }

    func show(_ next: LedgerUISetupChip) {
        let changed = chip != next
        chip = next
        guard changed else { return }
        LedgerUI.set(title, next.title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(next.on ? .onMark : .ink))
        title.numberOfLines = 1
        icon.isHidden = !next.on && !next.adds
        icon.image = LedgerAgentRowType.symbol(next.on ? "checkmark" : "plus", size: 10, weight: .bold)
        icon.tintColor = .ledgerThemed(next.on ? .onMark : .meta)
        accessibilityLabel = next.title
        accessibilityIdentifier = next.identifier
        accessibilityTraits = next.on ? [.button, .selected] : .button
        paint()
    }

    private func paint() {
        guard let chip else { return }
        backgroundColor = .ledgerThemed(chip.on ? .mark : .page)
        let rule = UIColor.ledgerThemed(.rule).resolvedColor(with: traitCollection).cgColor
        let dashed = chip.adds && !chip.on
        layer.borderWidth = chip.on || dashed ? 0 : 0.8
        layer.borderColor = rule
        dashes.isHidden = !dashed
        dashes.strokeColor = rule
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
        dashes.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.4, dy: 0.4), cornerRadius: max(0, bounds.height / 2 - 0.4)).cgPath
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            let scale: CGFloat = isHighlighted && !UIAccessibility.isReduceMotionEnabled ? 0.94 : 1
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
        }
    }
}

/// `LedgerSetupFlow`, whose chips glide to their new places.
@MainActor
private final class SetupFlow: UIView {
    private static let spacing: CGFloat = 6
    private var chips: [(view: SetupChip, size: CGSize)] = []
    private var height: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        height = heightAnchor.constraint(equalToConstant: 0)
        height.priority = .init(999)
        height.isActive = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ next: [LedgerUISetupChip]) {
        var old = Dictionary(chips.compactMap { chip in chip.view.chip.map { ($0.id, chip) } }, uniquingKeysWith: { first, _ in first })
        chips = next.map { chip -> (view: SetupChip, size: CGSize) in
            let kept = old.removeValue(forKey: chip.id)
            let view = kept?.view ?? SetupChip()
            if let kept, view.chip == chip {
                view.show(chip)
                return kept
            }
            view.show(chip)
            if kept == nil { addSubview(view) }
            return (view: view, size: view.whole)
        }
        for gone in old.values { gone.view.removeFromSuperview() }
        // VoiceOver reads them in their order, not in the order they were made.
        accessibilityElements = chips.map(\.view)
        measure()
        // Before it is on screen, a pass asked for here may never come.
        if window == nil { place() } else { setNeedsLayout() }
    }

    /// Each chip's place at this width, and the height of them all.
    private func frames(_ width: CGFloat) -> (places: [CGRect], height: CGFloat) {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        let places = chips.map { chip -> CGRect in
            let wide = min(chip.size.width, width)
            if x > 0, x + wide > width { (x, y, line) = (0, y + line + Self.spacing, 0) }
            defer {
                x += wide + Self.spacing
                line = max(line, chip.size.height)
            }
            return CGRect(x: x, y: y, width: wide, height: chip.size.height)
        }
        return (places, y + line)
    }

    private func measure() {
        let tall = bounds.width > 0 ? frames(bounds.width).height : chips.map(\.size.height).max() ?? 0
        if height.constant != tall { height.constant = tall }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        measure()
        place()
    }

    private func place() {
        guard bounds.width > 0 else { return }
        let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let calm = window == nil || UIAccessibility.isReduceMotionEnabled
        for (chip, place) in zip(chips, frames(bounds.width).places) {
            let view = chip.view
            let middle = CGPoint(x: mirrored ? bounds.width - place.midX : place.midX, y: place.midY)
            guard view.center != middle || view.bounds.size != place.size else { continue }
            // By its middle: it may be small under the finger.
            let move = {
                view.bounds.size = place.size
                view.center = middle
                view.layoutIfNeeded()
            }
            if calm || view.bounds.width == 0 {
                UIView.performWithoutAnimation(move)
            } else {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.75, initialSpringVelocity: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState], animations: move)
            }
        }
    }
}

/// A group of categories: its symbol and name, how many are chosen, and the
/// chips under it while it is open.
struct LedgerUISetupGroup: LedgerUIFormContent {
    var title: String
    var symbol: String
    var count: String?
    var open: Bool
    var chips: [LedgerUISetupChip]
    var turn: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { GroupView(self) }

    private final class GroupView: LedgerUIFormContentView<LedgerUISetupGroup> {
        private let press = ImportPress()
        private let icon = LedgerUI.symbol("circle", size: 13, color: .ledgerThemed(.secondary))
        private let title = UILabel()
        private let count = UILabel()
        private let chevron = LedgerUI.symbol("chevron.down", size: 10, weight: .semibold, color: .ledgerThemed(.meta))
        private let flow = SetupFlow()
        private var room: UIView!

        override func build() {
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            title.numberOfLines = 0
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            count.setContentHuggingPriority(.required, for: .horizontal)
            count.setContentCompressionResistancePriority(.required, for: .horizontal)
            press.hold(LedgerUI.stack([icon, title, count, chevron], axis: .horizontal, spacing: 8, alignment: .center), centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
            press.words = [title, count]
            press.tap = { [weak self] in self?.content.turn.run(()) }
            room = LedgerUI.padded(flow, UIEdgeInsets(top: 8, left: 0, bottom: 10, right: 0))
            pin(LedgerUI.stack([press, room]), NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
        }

        override func fill() {
            icon.image = LedgerAgentRowType.symbol(content.symbol, size: 13)
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            count.isHidden = content.count == nil
            LedgerUI.set(count, content.count ?? "", font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.ink))
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.count ?? ""])
            press.accessibilityValue = content.open ? String(localized: "已展开") : String(localized: "已收起")
            let opens = room.isHidden && content.open && window != nil && !UIAccessibility.isReduceMotionEnabled
            room.isHidden = !content.open
            let turned = content.open ? CGAffineTransform(rotationAngle: .pi) : .identity
            if window != nil, chevron.transform != turned {
                if opens { room.alpha = 0 }
                UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                    self.chevron.transform = turned
                    self.room.alpha = 1
                }
            } else {
                chevron.transform = turned
            }
            flow.show(content.chips)
        }

        override func rebind() { flow.show(content.chips) }
    }
}

// MARK: - Menus

struct LedgerUISetupMenu: Equatable {
    enum Look { case currency, kind, line }

    var title: String
    var choices: [String]
    /// The one with the tick, where the menu shows it.
    var chosen: Int?
    var look = Look.kind
    var spoken: String?
    var identifier: String?
    var choose: LedgerUIFormAction<Int>
}

/// A word and two arrows, on a grey capsule or alone across its line.
@MainActor
private final class SetupMenuButton: UIButton {
    private let word = UILabel()
    private let ground = LedgerUIWell(radius: nil)

    /// One element to UI tests, whose title would take its taps.
    override var automationElements: [Any]? {
        get { [] }
        set { super.automationElements = newValue }
    }

    init(_ look: LedgerUISetupMenu.Look) {
        super.init(frame: .zero)
        showsMenuAsPrimaryAction = true
        let line = look == .line
        let arrows = LedgerUI.symbol("chevron.up.chevron.down", size: line ? 11 : 8, weight: line ? .medium : .semibold,
                                     color: .ledgerThemed(line ? .meta : look == .currency ? .secondary : .ink))
        let row = LedgerUI.stack(line ? [word, SetupPiece.gap(4), arrows] : [word, arrows], axis: .horizontal, spacing: line ? 4 : 3, alignment: .center)
        let side: CGFloat = switch look {
        case .currency: 8
        case .kind: 10
        case .line: 0
        }
        ground.isHidden = line
        for view in [ground, row] as [UIView] {
            view.isUserInteractionEnabled = false
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            ground.leadingAnchor.constraint(equalTo: leadingAnchor),
            ground.trailingAnchor.constraint(equalTo: trailingAnchor),
            ground.topAnchor.constraint(equalTo: topAnchor),
            ground.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: look == .currency ? 26 : look == .kind ? 32 : 44),
        ])
        if !line {
            word.setContentCompressionResistancePriority(.required, for: .horizontal)
            SetupPiece.snug(self)
        }
    }

    /// As wide as its word and arrows, not as a button without a title.
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric) }

    required init?(coder: NSCoder) { nil }

    func show(_ next: LedgerUISetupMenu) {
        let font = switch next.look {
        case .currency: LedgerUI.mono(LedgerType.note)
        case .kind: LedgerUI.font(LedgerType.note)
        case .line: LedgerUI.font(LedgerType.body)
        }
        LedgerUI.set(word, next.title, font: font, color: .ledgerThemed(next.look == .currency ? .secondary : .ink))
        word.numberOfLines = 1
        accessibilityLabel = next.spoken ?? next.title
        accessibilityIdentifier = next.identifier
        menu = UIMenu(children: next.choices.enumerated().map { index, choice in
            UIAction(title: choice, image: index == next.chosen ? UIImage(systemName: "checkmark") : nil) { _ in next.choose.run(index) }
        })
    }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.75 : 1 } }
}

// MARK: - Rows

/// An account: its name and kind, what is in it, its currency, and a way off the card.
struct LedgerUISetupAccount: LedgerUIFormContent {
    struct Amount: Equatable {
        var text: String
        var wrong: Bool
        var spoken: String
        var write: LedgerUIFormAction<String>
    }

    struct Removal: Equatable {
        var spoken: String
        var tap: LedgerUIFormAction<Void>
    }

    var name: String
    var detail: String
    var detailSize = LedgerType.tiny
    var token = LedgerThemeToken.meta
    var amount: Amount?
    var currency: LedgerUISetupMenu
    var removal: Removal?

    func makeContentView() -> any UIView & UIContentView { AccountView(self) }

    private final class AccountView: LedgerUIFormContentView<LedgerUISetupAccount> {
        private let name = UILabel()
        private let detail = UILabel()
        private let field = UITextField()
        private let menu = SetupMenuButton(.currency)
        private let remove = LedgerUIEntryControl()

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard let next = configuration as? LedgerUISetupAccount else { return false }
            return (next.amount == nil) == (content.amount == nil) && (next.removal == nil) == (content.removal == nil)
        }

        override func build() {
            for label in [name, detail] {
                label.numberOfLines = 1
                label.setContentCompressionResistancePriority(.init(740), for: .horizontal)
            }
            let names = LedgerUI.stack([name, detail], spacing: 1)
            // Larger, the amount would leave the account's name no room beside it.
            let apart = content.amount != nil && LedgerTextSizeOverride.isLarge
            if apart { detail.numberOfLines = 0 }
            var views: [UIView] = (apart ? [] : [names]) + [SetupPiece.gap(6)]
            if content.amount != nil {
                LedgerUIFormField.Kind.amount.dress(field)
                field.textAlignment = .right
                field.placeholder = "0.00"
                SetupPiece.wide(field, 130)
                field.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    content.amount?.write.run(field.text ?? "")
                }, for: .editingChanged)
                views.append(field)
                // Anywhere on the row is the field.
                addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(begin)))
            }
            views.append(menu)
            if content.removal != nil {
                remove.hold(LedgerUI.symbol("xmark", size: 11, weight: .semibold, color: .ledgerThemed(.meta)))
                remove.tap = { [weak self] in self?.content.removal?.tap.run(()) }
                NSLayoutConstraint.activate([remove.widthAnchor.constraint(equalToConstant: 28), remove.heightAnchor.constraint(equalToConstant: 28)])
                views.append(remove)
            }
            let line = LedgerUI.stack(views, axis: .horizontal, spacing: 8, alignment: .center)
            pin(SetupPiece.row(apart ? LedgerUI.stack([names, line], spacing: 6) : line,
                               least: content.amount == nil ? 46 : 48, trailing: content.removal == nil ? 8 : 6), .zero)
        }

        @objc private func begin() { field.becomeFirstResponder() }

        override func fill() {
            LedgerUI.set(name, content.name, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(content.detailSize), color: .ledgerThemed(content.token))
            menu.show(content.currency)
            remove.accessibilityLabel = content.removal?.spoken
            guard let amount = content.amount else { return }
            field.font = LedgerUI.mono(LedgerType.body)
            field.textColor = .ledgerThemed(amount.wrong ? .expense : .ink)
            field.accessibilityLabel = amount.spoken
            write(amount.text)
        }

        override func rebind() {
            menu.show(content.currency)
            if let amount = content.amount { write(amount.text) }
        }

        /// Setting the same words would move the caret.
        private func write(_ text: String) {
            if field.markedTextRange == nil, field.text != text { field.text = text }
        }
    }
}

/// A card, the wallets it is linked to, and the digits it ends in.
struct LedgerUISetupLink: LedgerUIFormContent {
    struct Tail: Equatable {
        var id: String
        var text: String
        /// It has to be told from another card.
        var needed: Bool
        var note: String
        var write: LedgerUIFormAction<String>
    }

    var name: String
    var detail: String
    var wallets: [LedgerUISetupChip]
    var tail: Tail?

    func makeContentView() -> any UIView & UIContentView { LinkView(self) }

    private final class LinkView: LedgerUIFormContentView<LedgerUISetupLink> {
        private let name = UILabel()
        private let detail = UILabel()
        private let line = UIStackView()
        private var chips: [String: SetupChip] = [:]
        private let caption = UILabel()
        private let field = UITextField()
        private let ground = SetupGround(radius: nil)
        private let note = UILabel()
        private var foot: UIStackView!
        private var needed = false

        override func build() {
            for label in [name, detail] {
                label.numberOfLines = 1
                label.setContentCompressionResistancePriority(.init(740), for: .horizontal)
            }
            line.spacing = 8
            line.alignment = .center
            let names = LedgerUI.stack([name, detail], spacing: 1)
            // Larger, the wallets would leave the card's name no room beside them.
            let top = LedgerTextSizeOverride.isLarge
                ? LedgerUI.stack([names, line], spacing: 8, alignment: .leading)
                : LedgerUI.stack([names, SetupPiece.gap(6), line], axis: .horizontal, spacing: 8, alignment: .center)
            LedgerUIFormField.Kind.code.dress(field)
            field.keyboardType = .numberPad
            field.addAction(UIAction { [weak self] _ in self?.wrote() }, for: .editingChanged)
            LedgerUIPins(field, in: ground).set(NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
            ground.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
            SetupPiece.wide(ground, 110)
            caption.setContentHuggingPriority(.required, for: .horizontal)
            caption.setContentCompressionResistancePriority(.required, for: .horizontal)
            note.numberOfLines = 0
            note.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            foot = LedgerUI.stack([caption, ground, note], axis: .horizontal, spacing: 8, alignment: .center)
            pin(LedgerUI.stack([top, foot], spacing: 8), NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
        }

        /// The last four digits of a card, and no more.
        private func wrote() {
            let kept = String((field.text ?? "").filter(\.isNumber).prefix(4))
            if field.text != kept { field.text = kept }
            content.tail?.write.run(kept)
        }

        override func fill() {
            LedgerUI.set(name, content.name, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.tiny), color: .ledgerThemed(.meta))
            rebind()
            let comes = foot.isHidden && content.tail != nil && window != nil
            foot.isHidden = content.tail == nil
            guard let tail = content.tail else {
                needed = false
                return
            }
            if comes {
                foot.alpha = 0
                UIView.animate(withDuration: 0.32, delay: 0, options: .allowUserInteraction) { self.foot.alpha = 1 }
            }
            LedgerUI.set(caption, String(localized: "尾号"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(tail.needed ? .ink : .meta))
            LedgerUI.set(note, tail.note, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            field.font = LedgerUI.mono(LedgerType.body)
            field.textColor = .label
            field.placeholder = String(localized: "4 位数字")
            field.accessibilityIdentifier = tail.id
            field.accessibilityLabel = LedgerUI.spoken([content.name, String(localized: "尾号")])
            ground.edge(tail.needed ? .ink : .rule, tail.needed ? 1.2 : 0.5)
            if tail.needed, !needed, window != nil, !comes { nudge() }
            needed = tail.needed
        }

        override func rebind() {
            let names = content.wallets.map(\.id)
            for (id, chip) in chips where !names.contains(id) {
                chip.removeFromSuperview()
                chips[id] = nil
            }
            for (index, wallet) in content.wallets.enumerated() {
                let chip = chips[wallet.id] ?? SetupChip()
                if chips[wallet.id] == nil {
                    SetupPiece.snug(chip)
                    chips[wallet.id] = chip
                }
                chip.show(wallet)
                if !line.arrangedSubviews.indices.contains(index) || line.arrangedSubviews[index] !== chip {
                    line.insertArrangedSubview(chip, at: index)
                }
            }
            if let tail = content.tail, field.text != tail.text { field.text = tail.text }
        }

        /// A small sideways shake, once, when it needs the person's eye.
        private func nudge() {
            guard !UIAccessibility.isReduceMotionEnabled else { return }
            let shake = CAKeyframeAnimation(keyPath: "position.x")
            shake.values = [0, 3, 0, 3, 0]
            shake.duration = 0.4
            shake.isAdditive = true
            ground.layer.add(shake, forKey: "nudge")
        }
    }
}

/// A name to add what is not built in by, of the kind the menu says.
struct LedgerUISetupAdd: LedgerUIFormContent {
    var kind: LedgerUISetupMenu
    var placeholder: String
    var text: String
    var write: LedgerUIFormAction<String>
    var add: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { AddView(self) }

    private final class AddView: LedgerUIFormContentView<LedgerUISetupAdd>, UITextFieldDelegate {
        private let menu = SetupMenuButton(.kind)
        private let field = UITextField()
        private let row = UIStackView()
        private var button: LedgerUIFormCapsule?
        private var ready: Bool?

        override func build() {
            LedgerUIFormField.Kind.words.dress(field)
            field.returnKeyType = .done
            field.delegate = self
            // Below `SetupPiece.snug`, or the button would take the room.
            field.setContentHuggingPriority(.init(100), for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.write.run(field.text ?? "")
            }, for: .editingChanged)
            row.spacing = 8
            row.alignment = .center
            for view in [menu, field] as [UIView] { row.addArrangedSubview(view) }
            pin(row, NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 4))
        }

        override func fill() {
            field.font = LedgerUI.font(LedgerType.body)
            field.textColor = .label
            field.placeholder = content.placeholder
            field.accessibilityLabel = content.placeholder
            rebind()
        }

        override func rebind() {
            menu.show(content.kind)
            if field.markedTextRange == nil, field.text != content.text { field.text = content.text }
            let ready = !content.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard ready != self.ready else { return }
            self.ready = ready
            button?.removeFromSuperview()
            let next = LedgerUIFormCapsule(.init(id: "", title: String(localized: "添加"), variant: .quiet, held: !ready,
                                                 tap: LedgerUIFormAction { _ in })) { [weak self] _ in self?.content.add.run(()) }
            SetupPiece.snug(next)
            row.addArrangedSubview(next)
            button = next
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            content.add.run(())
            textField.resignFirstResponder()
            return true
        }
    }
}

/// A name in its own column and a field beside it.
struct LedgerUISetupField: LedgerUIFormContent {
    var id: String?
    var label: String
    var width: CGFloat
    var placeholder: String
    var text: String
    var kind = LedgerUIFormField.Kind.code
    var mono = false
    var enabled = true
    var write: LedgerUIFormAction<String>
    /// The return key's, which is 完成 then.
    var done: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { FieldView(self) }

    private final class FieldView: LedgerUIFormContentView<LedgerUISetupField>, UITextFieldDelegate {
        private let label = UILabel()
        private let field = UITextField()

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            (configuration as? LedgerUISetupField)?.width == content.width
        }

        override func build() {
            label.numberOfLines = 0
            label.widthAnchor.constraint(equalToConstant: content.width).isActive = true
            field.delegate = self
            field.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.write.run(field.text ?? "")
            }, for: .editingChanged)
            pin(SetupPiece.row(LedgerUI.stack([label, field], axis: .horizontal, spacing: 10, alignment: .center), least: 46), .zero)
        }

        override func fill() {
            LedgerUI.set(label, content.label, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            content.kind.dress(field)
            // Neither a key nor a token is a password of this app's to keep.
            field.textContentType = nil
            field.returnKeyType = content.done == nil ? .default : .done
            field.font = content.mono ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.body)
            field.textColor = .label
            field.placeholder = content.placeholder
            field.isEnabled = content.enabled
            field.accessibilityIdentifier = content.id
            field.accessibilityLabel = LedgerUI.spoken([content.label, content.placeholder])
            rebind()
        }

        override func rebind() {
            if field.markedTextRange == nil, field.text != content.text { field.text = content.text }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            content.done?.run(())
            return true
        }
    }
}

/// A name in its own column and a choice beside it, or a way to where it is made.
struct LedgerUISetupChoice: LedgerUIFormContent {
    var label: String
    var width: CGFloat
    var menu: LedgerUISetupMenu
    /// Instead of the menu.
    var tap: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { ChoiceView(self) }

    private final class ChoiceView: LedgerUIFormContentView<LedgerUISetupChoice> {
        private let label = UILabel()
        private let button = SetupMenuButton(.line)

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            (configuration as? LedgerUISetupChoice)?.width == content.width
        }

        override func build() {
            label.numberOfLines = 0
            label.widthAnchor.constraint(equalToConstant: content.width).isActive = true
            button.addAction(UIAction { [weak self] _ in self?.content.tap?.run(()) }, for: .touchUpInside)
            pin(SetupPiece.row(LedgerUI.stack([label, button], axis: .horizontal, spacing: 10, alignment: .center), least: 46), .zero)
        }

        override func fill() {
            LedgerUI.set(label, content.label, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            rebind()
        }

        override func rebind() {
            button.show(content.menu)
            button.showsMenuAsPrimaryAction = content.tap == nil
            if content.tap != nil { button.menu = nil }
        }
    }
}

/// The day the ledger starts on, today at the latest.
struct LedgerUISetupDay: LedgerUIFormContent {
    var title: String
    var date: Date
    var pick: LedgerUIFormAction<Date>

    func makeContentView() -> any UIView & UIContentView { DayView(self) }

    private final class DayView: LedgerUIFormContentView<LedgerUISetupDay> {
        private let title = UILabel()
        private let picker = UIDatePicker()

        override func build() {
            title.isAccessibilityElement = false
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            picker.datePickerMode = .date
            picker.preferredDatePickerStyle = .compact
            picker.maximumDate = Date()
            picker.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.pick.run(picker.date)
            }, for: .valueChanged)
            pin(LedgerUI.stack([title, LedgerUI.spacer(), picker], axis: .horizontal, spacing: 8, alignment: .center),
                NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body), color: .label)
            picker.accessibilityLabel = content.title
            if picker.date != content.date { picker.date = content.date }
        }
    }
}

// MARK: - Buttons

/// The foot of a card: a hint, and buttons as wide as their words.
struct LedgerUISetupFoot: LedgerUIFormContent {
    var hint: String
    var buttons: [LedgerUIFormButtons.Button]

    func makeContentView() -> any UIView & UIContentView { FootView(self) }

    private final class FootView: LedgerUIFormContentView<LedgerUISetupFoot> {
        private let row = UIStackView()
        private lazy var column = LedgerUI.stack([row], spacing: 8)

        override func build() {
            row.spacing = 8
            row.alignment = .center
            pin(column, NSDirectionalEdgeInsets(top: 2, leading: 4, bottom: 0, trailing: 4))
        }

        override func fill() {
            for old in row.arrangedSubviews + column.arrangedSubviews where old !== row { old.removeFromSuperview() }
            if !content.hint.isEmpty {
                // It takes the room the buttons leave, and a second line there.
                let hint = FlowLabel()
                hint.numberOfLines = 2
                LedgerUI.set(hint, content.hint, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
                hint.lineBreakMode = .byTruncatingTail
                hint.setContentHuggingPriority(.init(100), for: .horizontal)
                hint.setContentCompressionResistancePriority(.init(740), for: .horizontal)
                // Larger, two buttons would leave it a letter.
                if LedgerTextSizeOverride.isLarge, content.buttons.count > 1 {
                    column.insertArrangedSubview(hint, at: 0)
                    row.addArrangedSubview(SetupPiece.gap(8))
                } else {
                    row.addArrangedSubview(hint)
                    row.setCustomSpacing(24, after: hint)
                }
            } else {
                row.addArrangedSubview(SetupPiece.gap(8))
            }
            for (index, button) in content.buttons.enumerated() {
                let view = LedgerUIFormCapsule(button) { [weak self] source in
                    guard let self, content.buttons.indices.contains(index) else { return }
                    content.buttons[index].tap.run(source)
                }
                SetupPiece.snug(view)
                row.addArrangedSubview(view)
            }
        }
    }
}

/// One of a few ways, with a tick on the chosen one.
struct LedgerUISetupOption: LedgerUIFormContent {
    var id: String
    var title: String
    var detail: String
    var symbol: String
    var on: Bool
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { OptionView(self) }

    private final class OptionView: LedgerUIFormContentView<LedgerUISetupOption> {
        private let press = ImportPress()

        override func build() {
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, .zero)
        }

        override func fill() {
            for old in press.subviews { old.removeFromSuperview() }
            let icon = LedgerUI.symbol(content.symbol, size: 15, weight: .medium, color: .ledgerThemed(.ink))
            let title = SetupPiece.words(content.title, LedgerType.body, .ink)
            let detail = SetupPiece.words(content.detail, LedgerType.note, .meta, lineSpacing: 2)
            let ground = SetupGround()
            ground.edge(content.on ? .ink : .rule, content.on ? 1.2 : 0.5)
            let words = LedgerUI.stack([title, detail], spacing: 2)
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let row = LedgerUI.stack([icon, words, LedgerAgentTick(on: content.on, ground: .fill, mark: .onFill)], axis: .horizontal, spacing: 12, alignment: .top)
            NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 22), icon.heightAnchor.constraint(equalToConstant: 22)])
            // An open space of eight points at least comes between, with twelve on either side.
            row.setCustomSpacing(32, after: words)
            LedgerUIPins(row, in: ground, top: 12, bottom: 12).set(NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
            press.hold(ground)
            press.words = [title, detail]
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.detail])
            press.accessibilityTraits = content.on ? [.button, .selected] : .button
        }
    }
}

/// An answer to the assistant's question: sent at a tap, or ticked first where
/// there can be several.
struct LedgerUISetupAnswer: LedgerUIFormContent {
    var id: String
    var title: String
    /// Whether it is ticked, where it can be.
    var ticked: Bool?
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { AnswerView(self) }

    private final class AnswerView: LedgerUIFormContentView<LedgerUISetupAnswer> {
        private let press = ImportPress()

        override func build() {
            press.tap = { [weak self] in self?.content.tap.run(()) }
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            pin(press, .zero)
        }

        override func fill() {
            for old in press.subviews { old.removeFromSuperview() }
            let on = content.ticked == true
            let title = SetupPiece.words(content.title, LedgerType.body, .ink)
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            var views: [UIView] = [LedgerUI.padded(title, UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0))]
            if content.ticked != nil {
                views.insert(LedgerAgentTick(on: on, ground: .fill, mark: .onFill), at: 0)
            } else {
                views += [SetupPiece.gap(12), LedgerUI.symbol("arrow.up", size: 12, weight: .semibold, color: .ledgerThemed(.edge))]
            }
            let ground = SetupGround(radius: LedgerRound.card)
            ground.edge(on ? .ink : .rule, on ? 1.2 : 0.5)
            press.hold(ground)
            press.hold(LedgerUI.stack(views, axis: .horizontal, spacing: 10, alignment: .center),
                       NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16), centered: true)
            press.words = [title]
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = content.title
            press.accessibilityTraits = on ? [.button, .selected] : .button
        }
    }
}

/// A place a ledger can come from.
struct LedgerUISetupDoor: LedgerUIFormContent {
    var id: String?
    var title: String
    var detail: String
    var symbol: String
    var enabled: Bool
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { DoorView(self) }

    private final class DoorView: LedgerUIFormContentView<LedgerUISetupDoor> {
        private let press = ImportPress()

        override func build() {
            press.tap = { [weak self] in self?.content.tap.run(()) }
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            pin(press, .zero)
        }

        override func fill() {
            for old in press.subviews { old.removeFromSuperview() }
            let icon = LedgerUI.symbol(content.symbol, size: 15, color: .ledgerThemed(.secondary))
            icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
            let title = SetupPiece.words(content.title, LedgerType.body, .ink)
            let detail = SetupPiece.words(content.detail, LedgerType.note, .meta)
            let words = LedgerUI.stack([title, detail], spacing: 1)
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let row = LedgerUI.stack([icon, words, LedgerUI.symbol("chevron.right", size: 11, weight: .semibold, color: .ledgerThemed(.edge))],
                                     axis: .horizontal, spacing: 12, alignment: .center)
            row.setCustomSpacing(32, after: words)
            press.hold(SetupGround(radius: LedgerRound.card))
            press.hold(row, NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16), centered: true)
            press.words = [title, detail]
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.detail])
            press.allow(content.enabled)
        }
    }
}

// MARK: - In the conversation

/// A card among the bubbles, which are SwiftUI's.
struct LedgerSetupCardHost: View {
    let card: LedgerUISetupCard
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        // Its fonts are the text size's it was made at.
        LedgerUIFormContentHost(content: shown).id(typeSize)
    }

    private var shown: LedgerUISetupCard {
        var card = card
        card.enabled = isEnabled
        return card
    }
}
#endif
