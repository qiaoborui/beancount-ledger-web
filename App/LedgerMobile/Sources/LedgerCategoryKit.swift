#if os(iOS)
import SwiftUI
import UIKit

// The pieces 分类管理 and its sheets are drawn with, in UIKit: a grid of
// symbols, a search box, boxes to write in, a card for Pilot. Each is a
// content of a card page (`LedgerUICardPart.content`).

// MARK: - Symbols

/// `CategoryIconCircle`: a category's symbol in a round well.
@MainActor
final class LedgerUISymbolCircle: UIView {
    private let image = UIImageView()
    private let size: CGFloat
    private var style = CategoryTile.Style.plain
    private var name: String?

    init(size: CGFloat = 50) {
        self.size = size
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        // In the middle by the whole picture, as SwiftUI has it: constraints
        // would go by the symbol's alignment, a point higher.
        image.contentMode = .center
        image.frame = bounds
        image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(image)
        let width = widthAnchor.constraint(equalToConstant: size)
        let height = heightAnchor.constraint(equalToConstant: size)
        NSLayoutConstraint.activate([width, height])
    }

    required init?(coder: NSCoder) { nil }

    func set(_ symbol: String, style: CategoryTile.Style = .plain) {
        if symbol != name {
            let next = LedgerAgentRowType.symbol(symbol, size: size * 0.38, weight: .regular)
            if name != nil, window != nil, let next {
                image.setSymbolImage(next, contentTransition: .replace)
            } else {
                image.image = next
            }
            name = symbol
        }
        image.tintColor = switch style {
        case .plain: .ledgerThemed(.ink)
        case .selected: .ledgerThemed(.onFill)
        case .outline: .ledgerThemed(.meta)
        }
        self.style = style
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        switch style {
        case .plain, .selected:
            (style == .plain ? LedgerUIPalette.well : UIColor.ledgerThemed(.fill)).setFill()
            UIBezierPath(ovalIn: bounds).fill()
        case .outline:
            let ring = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            ring.setLineDash([3, 3], count: 2, phase: 0)
            UIColor.ledgerThemed(.edge).setStroke()
            ring.stroke()
        }
    }
}

/// A control that sinks a little under the finger (`CategoryTilePressStyle`).
@MainActor
class LedgerUISinkingControl: UIControl {
    /// How strongly it is drawn at rest.
    var rest: CGFloat = 1 { didSet { if !isHighlighted { alpha = rest } } }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
                self.alpha = self.isHighlighted ? 0.7 * self.rest : self.rest
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
            }
        }
    }
}

// MARK: - The grid

/// `CategoryTile`: a symbol over its name.
struct LedgerUITile: Equatable {
    /// Unique in its grid, and what tests find it by.
    var id: String
    var symbol: String
    var title: String
    var style = CategoryTile.Style.plain
    var dimmed = false
    var spoken: String?
    var hint: String?
    var tap: LedgerUIFormAction<Void>
}

/// `CategoryGridCard`: tiles across a card; rows at the accessibility sizes.
struct LedgerUITileGrid: LedgerUIFormContent {
    var tiles: [LedgerUITile]
    /// The text is at an accessibility size.
    var large = false
    /// The page's margin, where the page has none itself.
    var side: CGFloat = 0

    func makeContentView() -> any UIView & UIContentView { GridView(self) }

    private final class GridView: LedgerUIFormContentView<LedgerUITileGrid> {
        private let card = LedgerAgentCardSurface()
        private var views: [String: TileView] = [:]
        private var height: NSLayoutConstraint!

        override func build() {
            pin(card, NSDirectionalEdgeInsets(top: 0, leading: content.side, bottom: 0, trailing: content.side))
            height = card.heightAnchor.constraint(equalToConstant: 74)
            height.priority = .init(998)
            height.isActive = true
        }

        override func fill() {
            var kept: [String: TileView] = [:]
            for tile in content.tiles where kept[tile.id] == nil {
                let view = views[tile.id].flatMap { $0.large == content.large ? $0 : nil } ?? TileView(large: content.large)
                view.fill(tile)
                if view.superview == nil { card.addSubview(view) }
                kept[tile.id] = view
            }
            for (id, view) in views where kept[id] !== view { view.removeFromSuperview() }
            views = kept
            // VoiceOver goes through them in this order.
            card.accessibilityElements = content.tiles.compactMap { kept[$0.id] }
            place(across: bounds.width)
            setNeedsLayout()
        }

        override func rebind() {
            for tile in content.tiles { views[tile.id]?.tap = tile.tap }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            place(across: bounds.width)
        }

        /// A list asks for the height before it gives the width.
        override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
                                              verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
            place(across: targetSize.width)
            return super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical)
        }

        private func place(across room: CGFloat) {
            let whole = room - content.side * 2
            let width = whole - 24
            guard width > 0 else { return }
            let gap: CGFloat = 4
            let across = content.large ? 1 : max(1, Int((width + gap) / (68 + gap)))
            let side = (width - gap * CGFloat(across - 1)) / CGFloat(across)
            var seen: Set<String> = []
            let shown = content.tiles.filter { seen.insert($0.id).inserted }.compactMap { views[$0.id] }
            var top: CGFloat = 12
            for start in stride(from: 0, to: shown.count, by: across) {
                let line = shown[start..<min(start + across, shown.count)]
                let heights = line.map { $0.height(across: side) }
                for (index, view) in line.enumerated() {
                    let slot = 12 + CGFloat(index) * (side + gap)
                    let x = effectiveUserInterfaceLayoutDirection == .rightToLeft ? whole - slot - side : slot
                    // A pressed tile is scaled: its frame says something else then.
                    view.bounds = CGRect(x: 0, y: 0, width: side, height: heights[index])
                    view.center = CGPoint(x: x + side / 2, y: top + heights[index] / 2)
                    view.layoutIfNeeded()
                }
                top += (heights.max() ?? 0) + (content.large ? 4 : 8)
            }
            let total = max(24, top - (shown.isEmpty ? 0 : content.large ? 4 : 8) + 12)
            if abs(height.constant - total) > 0.1 { height.constant = total }
        }
    }

    private final class TileView: LedgerUISinkingControl {
        let large: Bool
        var tap: LedgerUIFormAction<Void>?
        private let circle = LedgerUISymbolCircle()
        private let title = UILabel()
        private var shown: LedgerUITile?
        /// The width its name was last written for.
        private var fitted: CGFloat?

        init(large: Bool) {
            self.large = large
            super.init(frame: .zero)
            circle.translatesAutoresizingMaskIntoConstraints = true
            title.numberOfLines = large ? 0 : 2
            title.isUserInteractionEnabled = false
            addSubview(circle)
            addSubview(title)
            isAccessibilityElement = true
            addAction(UIAction { [weak self] _ in self?.tap?.run(()) }, for: .touchUpInside)
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ tile: LedgerUITile) {
            tap = tile.tap
            circle.set(tile.symbol, style: tile.style)
            shown = tile
            fitted = nil
            write(small: false)
            rest = tile.dimmed ? 0.5 : 1
            accessibilityIdentifier = tile.id
            accessibilityLabel = tile.spoken ?? tile.title
            accessibilityHint = tile.hint
            accessibilityTraits = tile.style == .selected ? [.button, .selected] : .button
            setNeedsLayout()
        }

        private func write(small: Bool) {
            guard let tile = shown else { return }
            let bold = tile.style == .selected && !large
            let font = LedgerUI.font(large ? LedgerType.body : LedgerType.note, bold ? .semibold : .regular)
            LedgerUI.set(title, tile.title, font: small ? font.withSize(font.pointSize * 0.9) : font,
                         color: .ledgerThemed(tile.style == .outline ? .meta : .ink))
            title.textAlignment = large ? .natural : .center
            title.lineBreakMode = .byTruncatingTail
        }

        /// A name that two lines do not hold is written a little smaller, and
        /// cut where that is not enough.
        private func words(across width: CGFloat) -> CGSize {
            if !large, width > 0, width != fitted {
                fitted = width
                write(small: false)
                let two = title.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
                title.numberOfLines = 0
                let all = title.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
                title.numberOfLines = 2
                if all > two + 1 { write(small: true) }
            }
            let size = title.sizeThatFits(CGSize(width: max(0, large ? width - 64 : width), height: .greatestFiniteMagnitude))
            return CGSize(width: min(size.width.rounded(.up), width), height: size.height)
        }

        func height(across width: CGFloat) -> CGFloat {
            let text = words(across: width).height
            return max(44, large ? max(50, text) : 57 + text) + 12
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let text = words(across: bounds.width)
            if large {
                let rightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
                circle.center = CGPoint(x: rightToLeft ? bounds.width - 25 : 25, y: bounds.midY)
                title.frame = CGRect(x: rightToLeft ? 0 : 64, y: bounds.midY - text.height / 2, width: bounds.width - 64, height: text.height)
            } else {
                circle.center = CGPoint(x: bounds.midX, y: 31)
                title.frame = CGRect(x: 0, y: 63, width: bounds.width, height: text.height)
            }
        }
    }
}

// MARK: - Boxes to write in

/// One line to write in, in a box of its own.
struct LedgerUIInputBox: LedgerUIFormContent {
    var id: String
    var placeholder: String
    var text: String
    var kind = LedgerUIFormField.Kind.code
    var size: CGFloat = LedgerType.body
    var strong = false
    var mono = false
    var centered = false
    /// On a card the box is a well.
    var sunken = false
    var enabled = true
    var change: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { BoxView(self) }

    private final class BoxView: LedgerUIFormContentView<LedgerUIInputBox>, LedgerUIFormWriting, UITextFieldDelegate {
        private let field = UITextField()
        var writing: UIView? { field.isFirstResponder ? self : nil }

        override func build() {
            layer.cornerRadius = content.sunken ? LedgerRound.small : LedgerRound.inset
            layer.cornerCurve = .continuous
            backgroundColor = content.sunken ? LedgerUIPalette.well : LedgerUIPalette.surface
            let side: CGFloat = content.sunken ? 12 : 16
            pin(field, NSDirectionalEdgeInsets(top: 0, leading: side, bottom: 0, trailing: side), least: content.sunken ? 44 : 48)
            field.delegate = self
            field.returnKeyType = .done
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.change.run(field.text ?? "")
            }, for: .editingChanged)
        }

        override func fill() {
            field.font = content.mono ? LedgerUI.mono(content.size) : LedgerUI.font(content.size, content.strong ? .semibold : .regular)
            field.textColor = .ledgerThemed(content.sunken ? .secondary : .ink)
            field.textAlignment = content.centered ? .center : .natural
            field.placeholder = content.placeholder
            field.isEnabled = content.enabled
            content.kind.dress(field)
            field.autocorrectionType = .no
            field.accessibilityIdentifier = content.id
            field.accessibilityLabel = content.placeholder
            rebind()
        }

        override func rebind() {
            // Setting the same words would move the caret and end a word half typed.
            guard field.markedTextRange == nil, field.text != content.text else { return }
            // An emptied field stays empty while it is written in, though the
            // page may already have words of its own for it; so do its spaces.
            let written = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if field.isFirstResponder, written.isEmpty || written == content.text { return }
            field.text = content.text
        }

        func textFieldDidEndEditing(_ textField: UITextField) { rebind() }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}

/// A page's own search box, with a cross that empties it.
struct LedgerUISearchBox: LedgerUIFormContent {
    var id: String
    var placeholder: String
    var text: String
    var submit = UIReturnKeyType.default
    var change: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { SearchView(self) }

    private final class SearchView: LedgerUIFormContentView<LedgerUISearchBox>, UITextFieldDelegate {
        private let field = UITextField()
        private let clear = UIButton(type: .custom)
        private var end: NSLayoutConstraint!

        override func build() {
            layer.cornerRadius = LedgerRound.inset
            layer.cornerCurve = .continuous
            backgroundColor = LedgerUIPalette.well
            field.delegate = self
            field.textColor = .ledgerThemed(.ink)
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.returnKeyType = content.submit
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.change.run(field.text ?? "")
            }, for: .editingChanged)
            clear.setImage(LedgerAgentRowType.symbol("xmark.circle.fill", size: 15, weight: .regular), for: .normal)
            clear.tintColor = .ledgerThemed(.edge)
            clear.accessibilityLabel = String(localized: "清除搜索")
            clear.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                field.text = ""
                content.change.run("")
            }, for: .touchUpInside)
            clear.widthAnchor.constraint(equalToConstant: 44).isActive = true
            clear.heightAnchor.constraint(equalToConstant: 44).isActive = true
            field.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = LedgerUI.stack([LedgerUI.symbol("magnifyingglass", size: 14, color: .ledgerThemed(.meta)), field, clear],
                                     axis: .horizontal, spacing: 8, alignment: .center)
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            end = trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: 14)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                row.topAnchor.constraint(equalTo: topAnchor),
                row.bottomAnchor.constraint(equalTo: bottomAnchor),
                heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                field.heightAnchor.constraint(equalTo: row.heightAnchor),
                end,
            ])
        }

        override func fill() {
            field.font = LedgerUI.font(LedgerType.body)
            field.placeholder = content.placeholder
            field.accessibilityIdentifier = content.id
            field.accessibilityLabel = content.placeholder
            clear.isHidden = content.text.isEmpty
            end.constant = content.text.isEmpty ? 14 : 0
            rebind()
        }

        override func rebind() {
            if field.markedTextRange == nil, field.text != content.text { field.text = content.text }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}

/// A few lines to write in; more than `lines` scroll inside.
struct LedgerUIWritingBox: LedgerUIFormContent {
    var id: String
    var placeholder: String
    var text: String
    var lines = 3...6
    var padding: CGFloat = 14
    /// Beside the words, where that is not the same.
    var side: CGFloat?
    var ground = LedgerUIPalette.surface
    var enabled = true
    /// Kept as it is typed, without capitals and corrections.
    var code = false
    /// Written in as soon as it is on the page.
    var begins = false
    var change: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { WritingView(self) }

    private final class WritingView: LedgerUIFormContentView<LedgerUIWritingBox>, LedgerUIFormWriting, UITextViewDelegate {
        private let editor = UITextView()
        private let hint = UILabel()
        private var height: NSLayoutConstraint!
        private var began = false
        var writing: UIView? { editor.isFirstResponder ? self : nil }

        override func build() {
            layer.cornerRadius = LedgerRound.card
            layer.cornerCurve = .continuous
            editor.backgroundColor = .clear
            editor.textColor = .ledgerThemed(.ink)
            editor.textContainerInset = .zero
            editor.textContainer.lineFragmentPadding = 0
            editor.delegate = self
            if content.code {
                editor.autocapitalizationType = .none
                editor.autocorrectionType = .no
            }
            hint.numberOfLines = 0
            hint.isAccessibilityElement = false
            pin(editor, NSDirectionalEdgeInsets(top: content.padding, leading: content.side ?? content.padding,
                                                bottom: content.padding, trailing: content.side ?? content.padding))
            hint.translatesAutoresizingMaskIntoConstraints = false
            addSubview(hint)
            height = editor.heightAnchor.constraint(equalToConstant: CGFloat(content.lines.lowerBound) * 20)
            NSLayoutConstraint.activate([
                height,
                hint.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
                hint.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
                hint.topAnchor.constraint(equalTo: editor.topAnchor),
            ])
        }

        override func fill() {
            backgroundColor = content.ground
            editor.isEditable = content.enabled
            editor.font = LedgerUI.font(LedgerType.body)
            LedgerUI.set(hint, content.placeholder, font: LedgerUI.font(LedgerType.body), color: .placeholderText)
            editor.accessibilityIdentifier = content.id
            editor.accessibilityLabel = content.placeholder
            rebind()
        }

        override func rebind() {
            if editor.markedTextRange == nil, editor.text != content.text { editor.text = content.text }
            fit()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            fit()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, content.begins, !began else { return }
            began = true
            DispatchQueue.main.async { [weak self] in self?.editor.becomeFirstResponder() }
        }

        private func fit() {
            hint.isHidden = !editor.text.isEmpty
            guard editor.bounds.width > 0, let line = editor.font?.lineHeight else { return }
            let words = editor.sizeThatFits(CGSize(width: editor.bounds.width, height: .greatestFiniteMagnitude)).height
            let next = min(max(words, line * CGFloat(content.lines.lowerBound)), line * CGFloat(content.lines.upperBound))
            if abs(height.constant - next) > 0.2 { height.constant = next }
        }

        func textViewDidChange(_ textView: UITextView) {
            fit()
            content.change.run(textView.text)
        }
    }
}

// MARK: - Choices

/// `LedgerCardSegments` on the page itself.
struct LedgerUISegmentsBar: LedgerUIFormContent {
    var titles: [String]
    var identifiers: [String]
    var chosen: Int
    var choose: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { BarView(self) }

    private final class BarView: LedgerUIFormContentView<LedgerUISegmentsBar> {
        private var segments: LedgerUISegments<Int>!

        override func build() {
            segments = LedgerUISegments(marked: true, title: { [weak self] in self?.content.titles[$0] ?? "" },
                                        identifier: { [identifiers = content.identifiers] in identifiers.indices.contains($0) ? identifiers[$0] : nil })
            segments.onSelect = { [weak self] in self?.content.choose.run($0) }
            pin(segments, .zero)
        }

        override func fill() { segments.set(options: Array(content.titles.indices), selection: content.chosen) }
        override func rebind() { fill() }
    }
}

/// Three rows of symbols that scroll sideways, opened at the chosen one.
struct LedgerUISymbolStrip: LedgerUIFormContent {
    var symbols: [String]
    var chosen: String
    var enabled = true
    var choose: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { StripView(self) }

    private final class StripView: LedgerUIFormContentView<LedgerUISymbolStrip> {
        private let card = LedgerAgentCardSurface()
        private let scroll = UIScrollView()
        private var choices: [(symbol: String, control: LedgerUISinkingControl, circle: LedgerUISymbolCircle)] = []
        private var opened = false

        override func build() {
            card.clipsToBounds = true
            pin(card, .zero)
            scroll.showsHorizontalScrollIndicator = false
            scroll.alwaysBounceHorizontal = true
            scroll.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(scroll)
            NSLayoutConstraint.activate([
                card.heightAnchor.constraint(equalToConstant: 188),
                scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: card.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            ])
        }

        override func fill() {
            if choices.map(\.symbol) != content.symbols {
                for choice in choices { choice.control.removeFromSuperview() }
                choices = content.symbols.enumerated().map { index, symbol in
                    let control = LedgerUISinkingControl(frame: CGRect(x: 14 + (index / 3) * 58, y: 14 + (index % 3) * 56, width: 48, height: 48))
                    let circle = LedgerUISymbolCircle(size: 48)
                    circle.translatesAutoresizingMaskIntoConstraints = true
                    circle.frame = control.bounds
                    control.addSubview(circle)
                    control.isAccessibilityElement = true
                    control.accessibilityLabel = symbol
                    control.accessibilityIdentifier = "category-icon-\(symbol)"
                    control.addAction(UIAction { [weak self] _ in self?.content.choose.run(symbol) }, for: .touchUpInside)
                    scroll.addSubview(control)
                    return (symbol, control, circle)
                }
                let columns = (content.symbols.count + 2) / 3
                scroll.contentSize = CGSize(width: 28 + max(0, columns * 58 - 10), height: 188)
            }
            for choice in choices {
                let chosen = choice.symbol == content.chosen
                choice.circle.set(choice.symbol, style: chosen ? .selected : .plain)
                choice.control.isEnabled = content.enabled
                choice.control.accessibilityTraits = chosen ? [.button, .selected] : .button
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            card.layoutIfNeeded()
            guard !opened, scroll.bounds.width > 0, let chosen = choices.first(where: { $0.symbol == content.chosen }) else { return }
            opened = true
            let most = max(0, scroll.contentSize.width - scroll.bounds.width)
            scroll.contentOffset.x = min(max(0, chosen.control.center.x - scroll.bounds.width / 2), most)
        }
    }
}

// MARK: - Words and cards

/// A large symbol in the middle, with a line of words under it or none.
struct LedgerUIEmblem: LedgerUIFormContent {
    var symbol: String
    var size: CGFloat = 76

    func makeContentView() -> any UIView & UIContentView { EmblemView(self) }

    private final class EmblemView: LedgerUIFormContentView<LedgerUIEmblem> {
        private var circle: LedgerUISymbolCircle!

        override func build() {
            circle = LedgerUISymbolCircle(size: content.size)
            circle.translatesAutoresizingMaskIntoConstraints = false
            addSubview(circle)
            NSLayoutConstraint.activate([
                circle.centerXAnchor.constraint(equalTo: centerXAnchor),
                circle.topAnchor.constraint(equalTo: topAnchor),
                circle.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        override func fill() { circle.set(content.symbol) }
    }
}

/// Small words on the page, in the middle or at its start.
struct LedgerUILine: LedgerUIFormContent {
    var text: String
    var token = LedgerThemeToken.meta
    var centered = false
    var side: CGFloat = 0

    func makeContentView() -> any UIView & UIContentView { LineView(self) }

    private final class LineView: LedgerUIFormContentView<LedgerUILine> {
        private let label = UILabel()

        override func build() {
            label.numberOfLines = 0
            pin(label, NSDirectionalEdgeInsets(top: 0, leading: content.side, bottom: 0, trailing: content.side))
        }

        override func fill() {
            LedgerUI.set(label, content.text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(content.token))
            label.textAlignment = content.centered ? .center : .natural
        }
    }
}

/// `BalancedEmptyState`.
struct LedgerUIEmptyNote: LedgerUIFormContent {
    var symbol: String
    var title: String
    var detail: String
    /// The page's margin, where the page has none itself.
    var side: CGFloat = 0
    /// Under the symbol; some symbols are taller here than they look.
    var gap: CGFloat = 14

    func makeContentView() -> any UIView & UIContentView { NoteView(self) }

    private final class NoteView: LedgerUIFormContentView<LedgerUIEmptyNote> {
        private let image = UIImageView()
        private let title = UILabel()
        private let detail = UILabel()

        override func build() {
            image.contentMode = .center
            image.tintColor = .ledgerThemed(.meta)
            title.numberOfLines = 0
            detail.numberOfLines = 0
            let stack = LedgerUI.stack([image, title, detail], spacing: 14)
            stack.setCustomSpacing(content.gap, after: image)
            pin(stack, NSDirectionalEdgeInsets(top: 56, leading: content.side, bottom: 56, trailing: content.side))
        }

        override func fill() {
            image.image = LedgerAgentRowType.symbol(content.symbol, size: 30, weight: .regular)
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            title.textAlignment = .center
            detail.textAlignment = .center
        }
    }
}

/// What stands beside a sheet's question, or on Pilot's card.
enum LedgerUIPilotEmblem: Equatable {
    case mascot(CGFloat)
    case symbol(String)

    @MainActor
    func makeView() -> UIView {
        switch self {
        case let .mascot(size):
            let view = UIHostingConfiguration { LedgerAgentHostedScene(content: LedgerMascotView(size: size)) }.margins(.all, 0).makeContentView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            view.widthAnchor.constraint(equalToConstant: size).isActive = true
            view.heightAnchor.constraint(equalToConstant: size).isActive = true
            return view
        case let .symbol(name):
            let circle = LedgerUISymbolCircle()
            circle.set(name)
            return circle
        }
    }
}

/// A sheet's question over a quieter line, beside its emblem.
struct LedgerUIPilotHeading: LedgerUIFormContent {
    var emblem: LedgerUIPilotEmblem
    var title: String
    var caption: String

    func makeContentView() -> any UIView & UIContentView { HeadingView(self) }

    private final class HeadingView: LedgerUIFormContentView<LedgerUIPilotHeading> {
        private let title = UILabel()
        private let caption = UILabel()

        override func build() {
            title.numberOfLines = 2
            caption.numberOfLines = 0
            pin(LedgerUI.stack([content.emblem.makeView(), LedgerUI.stack([title, caption], spacing: 3)], axis: .horizontal, spacing: 14, alignment: .center),
                .zero)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.title, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(caption, content.caption, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        }
    }
}

/// The card that opens Pilot's sheet.
struct LedgerUIPilotCard: LedgerUIFormContent {
    var id: String
    var title: String
    var detail: String
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { CardView(self) }

    private final class CardView: LedgerUIFormContentView<LedgerUIPilotCard> {
        private let press = LedgerUIPressable()
        private let title = UILabel()
        private let detail = UILabel()

        override func build() {
            title.numberOfLines = 0
            detail.numberOfLines = 0
            press.radius = LedgerRound.card
            press.pressedFill = .clear
            press.hold(LedgerAgentCardSurface())
            let words = LedgerUI.stack([title, detail], spacing: 3)
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            press.hold(LedgerUI.stack([LedgerUIPilotEmblem.mascot(44).makeView(), words, LedgerUI.chevron()],
                                      axis: .horizontal, spacing: 14, alignment: .center),
                       insets: UIEdgeInsets(top: 14, left: LedgerSpace.card, bottom: 14, right: LedgerSpace.card))
            press.onTap = { [weak self] in self?.content.tap.run(()) }
            pin(press, .zero)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.detail])
        }
    }
}

/// A heading that folds what is under it.
struct LedgerUIFold: LedgerUIFormContent {
    var id: String
    var title: String
    var count: Int
    var open: Bool
    /// Without its arrow it stays as it is.
    var folds = true
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { FoldView(self) }

    private final class FoldView: LedgerUIFormContentView<LedgerUIFold> {
        private let press = LedgerUIPressable()
        private let title = UILabel()
        private let count = UILabel()
        private let arrow = LedgerUI.symbol("chevron.down", size: 11, weight: .semibold, color: .ledgerThemed(.meta))

        override func build() {
            let row = LedgerUI.stack([title, count, LedgerUI.spacer(), arrow], axis: .horizontal, spacing: 6, alignment: .center)
            row.isUserInteractionEnabled = false
            row.translatesAutoresizingMaskIntoConstraints = false
            press.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: press.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: press.trailingAnchor, constant: -16),
                row.centerYAnchor.constraint(equalTo: press.centerYAnchor),
                row.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor),
            ])
            press.pressedFill = .clear
            press.onTap = { [weak self] in self?.content.tap.run(()) }
            pin(press, .zero, least: 44)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(count, "\(content.count)", font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            press.isEnabled = content.folds
            arrow.isHidden = !content.folds
            let turn = content.open ? CGAffineTransform(rotationAngle: .pi) : .identity
            if window == nil { arrow.transform = turn } else { UIView.animate(withDuration: 0.2) { self.arrow.transform = turn } }
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, "\(content.count)"])
            press.accessibilityValue = content.open ? String(localized: "已展开") : String(localized: "已收起")
            press.accessibilityTraits = content.folds ? .button : [.button, .notEnabled]
        }
    }
}
#endif
