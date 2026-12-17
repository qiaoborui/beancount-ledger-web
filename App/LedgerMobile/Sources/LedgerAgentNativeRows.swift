#if os(iOS)
import UIKit

/// A row of the conversation drawn by UIKit rather than SwiftUI. It lays
/// itself out by hand and says how tall it is for a width, so the list sizes
/// its cell without Auto Layout or a SwiftUI measuring pass.
@MainActor
protocol LedgerAgentSizedRow: UIView {
    func height(for width: CGFloat) -> CGFloat
}

/// The list's cell. A UIKit row gives its own height; a SwiftUI row is
/// measured the usual way.
final class LedgerAgentListCell: UICollectionViewCell {
    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutAttributes {
        guard let row = contentView.subviews.first(where: { $0.tag == LedgerAgentListView.nativeTag }) as? LedgerAgentSizedRow,
              let fitted = attributes.copy() as? UICollectionViewLayoutAttributes else {
            return super.preferredLayoutAttributesFitting(attributes)
        }
        fitted.size.height = row.height(for: attributes.size.width)
        return fitted
    }
}

/// The type of the conversation, as SwiftUI's `balancedFont` and
/// `balancedMono` set it: the system faces, scaled for Dynamic Type.
enum LedgerAgentRowType {
    static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular,
                     relativeTo style: UIFont.TextStyle = .body) -> UIFont {
        .systemFont(ofSize: UIFontMetrics(forTextStyle: style).scaledValue(for: size, compatibleWith: LedgerTextSizeOverride.traits), weight: weight)
    }

    static func mono(_ size: CGFloat) -> UIFont {
        .monospacedSystemFont(ofSize: UIFontMetrics(forTextStyle: .footnote).scaledValue(for: size, compatibleWith: LedgerTextSizeOverride.traits), weight: .regular)
    }

    static func symbol(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .regular) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight, scale: .medium))
    }

    /// The size a string takes at most `width` wide, rounded up to pixels.
    @MainActor
    static func size(of text: NSAttributedString, width: CGFloat) -> CGSize {
        let rect = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let scale = UIScreen.main.scale
        return CGSize(width: ceil(rect.width * scale) / scale, height: ceil(rect.height * scale) / scale)
    }
}

/// Text that can be selected, sized by hand: no insets, no padding, no
/// scrolling.
final class LedgerAgentRowText: UITextView {
    init() {
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        adjustsFontForContentSizeCategory = false
    }

    required init?(coder: NSCoder) { nil }
}

// MARK: - A question

/// A question: right-aligned in a grey bubble with 12pt corners and padding
/// (FlowDown's shape), the files sent with it listed over the text, outlined
/// while it is in the composer being edited. Under it, right-aligned: edit,
/// the way back to the earlier answer when a regenerate left it without one,
/// and the switch between its versions.
struct LedgerAgentQuestionContent: Equatable {
    var text: String
    var attachments: [String]
    var editing: Bool
    var showsEdit: Bool
    var editEnabled: Bool
    var showsLatest: Bool
    var latestEnabled: Bool
    var version: Int
    var versions: Int
    var versionsEnabled: Bool
}

struct LedgerAgentQuestionActions {
    var edit: () -> Void
    var latest: () -> Void
    var step: (Int) -> Void
}

@MainActor
final class LedgerAgentQuestionRow: UIView, LedgerAgentSizedRow {
    /// Room kept free beside the bubble.
    static let lead: CGFloat = 48 + 8
    static let padding: CGFloat = 12

    private var content: LedgerAgentQuestionContent?
    private var actions: LedgerAgentQuestionActions?
    private let bubble = UIView()
    private var files: [(icon: UIImageView, name: UILabel)] = []
    private let text = LedgerAgentRowText()
    private let edit = UIButton(type: .system)
    private let latest = UIButton(type: .system)
    private let versions = LedgerAgentVersionSwitchView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        bubble.backgroundColor = .ledgerThemed(.sunken)
        bubble.layer.cornerRadius = 12
        bubble.layer.cornerCurve = .continuous
        addSubview(bubble)
        updateBorderColor()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.updateBorderColor()
        }
        bubble.addSubview(text)

        var plain = UIButton.Configuration.plain()
        plain.contentInsets = .zero
        plain.image = LedgerAgentRowType.symbol("pencil", size: 12, weight: .medium)
        plain.baseForegroundColor = .secondaryLabel
        edit.configuration = plain
        edit.accessibilityLabel = String(localized: "编辑后重新发送")
        edit.accessibilityIdentifier = "ledger-agent-edit-question"
        // The glyph keeps to the row's trailing edge, under the bubble's.
        if Self.pointerSized { edit.contentHorizontalAlignment = .trailing }
        edit.addAction(UIAction { [weak self] _ in self?.actions?.edit() }, for: .touchUpInside)
        addSubview(edit)

        var back = UIButton.Configuration.plain()
        back.contentInsets = .zero
        // As SwiftUI's `Label`: the symbol at the text's size, beside it.
        back.image = LedgerAgentRowType.symbol("arrow.uturn.backward", size: 12.5)
        back.imagePadding = 10.5
        back.baseForegroundColor = .secondaryLabel
        back.attributedTitle = AttributedString(String(localized: "回到之前的回答"),
                                                attributes: AttributeContainer([.font: LedgerAgentRowType.font(12.5)]))
        latest.configuration = back
        latest.accessibilityIdentifier = "ledger-agent-latest-answer"
        latest.addAction(UIAction { [weak self] _ in self?.actions?.latest() }, for: .touchUpInside)
        addSubview(latest)

        versions.onStep = { [weak self] in self?.actions?.step($0) }
        addSubview(versions)
    }

    required init?(coder: NSCoder) { nil }

    /// A layer's colour does not follow light and dark by itself.
    private func updateBorderColor() {
        bubble.layer.borderColor = UIColor.opaqueSeparator.resolvedColor(with: traitCollection).cgColor
    }

    func show(_ content: LedgerAgentQuestionContent, actions: LedgerAgentQuestionActions) {
        self.actions = actions
        guard content != self.content else { return }
        self.content = content
        while files.count < content.attachments.count {
            let icon = UIImageView()
            icon.tintColor = .secondaryLabel
            icon.contentMode = .center
            let name = UILabel()
            name.font = LedgerAgentRowType.font(12.5)
            name.textColor = .secondaryLabel
            name.lineBreakMode = .byTruncatingMiddle
            bubble.addSubview(icon)
            bubble.addSubview(name)
            files.append((icon, name))
        }
        for (index, file) in files.enumerated() {
            let shown = index < content.attachments.count
            file.icon.isHidden = !shown
            file.name.isHidden = !shown
            guard shown else { continue }
            let attachment = content.attachments[index]
            file.icon.image = LedgerAgentRowType.symbol(
                LedgerAgentAttachments.kind(of: attachment) == .image ? "photo" : "doc", size: 12.5)
            file.name.text = attachment
        }
        text.attributedText = Self.body(content.text)
        bubble.layer.borderWidth = content.editing ? 1 : 0
        edit.isHidden = !content.showsEdit
        edit.isEnabled = content.editEnabled
        latest.isHidden = !content.showsLatest
        latest.isEnabled = content.latestEnabled
        versions.isHidden = content.versions < 2
        versions.show(index: content.version, count: content.versions, enabled: content.versionsEnabled)
        setNeedsLayout()
    }

    private static func body(_ text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        return NSAttributedString(string: text, attributes: [
            .font: LedgerAgentRowType.font(15), .foregroundColor: UIColor.label, .paragraphStyle: paragraph,
        ])
    }

    /// Where everything goes for a width, and how tall that is.
    private struct Layout {
        var bubble: CGRect = .zero
        var files: [(icon: CGRect, name: CGRect)] = []
        var text: CGRect = .zero
        var edit: CGRect = .zero
        var latest: CGRect = .zero
        var versions: CGRect = .zero
        var height: CGFloat = 0
    }

    private func layout(for width: CGFloat) -> Layout {
        var layout = Layout()
        guard let content else { return layout }
        let inner = max(0, width - Self.lead - Self.padding * 2)
        let fileFont = LedgerAgentRowType.font(12.5)
        // As SwiftUI's `Label`: the symbol at its own width, 10pt before the
        // name, the line a pixel taller than the taller of them.
        let iconGap: CGFloat = 10
        var sizes: [CGSize] = []
        var iconWidths: [CGFloat] = []
        for (index, name) in content.attachments.enumerated() {
            let icon = files[index].icon.image?.size ?? .zero
            let measured = (name as NSString).size(withAttributes: [.font: fileFont])
            let line = Self.pixels(max(fileFont.lineHeight, icon.height)) + 1 / UIScreen.main.scale
            iconWidths.append(icon.width)
            sizes.append(CGSize(width: min(inner - icon.width - iconGap, ceil(measured.width)), height: line))
        }
        let textSize = LedgerAgentRowType.size(of: Self.body(content.text), width: inner)
        let fileWidths = zip(sizes, iconWidths).map { $0.width + $1 + iconGap }
        let contentWidth = min(inner, max(textSize.width, fileWidths.max() ?? 0))
        var y = Self.padding
        let right = Self.padding + contentWidth
        for (size, iconWidth) in zip(sizes, iconWidths) {
            let name = CGRect(x: right - size.width, y: y, width: size.width, height: size.height)
            let icon = CGRect(x: name.minX - iconGap - iconWidth, y: y, width: iconWidth, height: size.height)
            layout.files.append((icon, name))
            y += size.height + 6
        }
        layout.text = CGRect(x: right - textSize.width, y: y, width: textSize.width, height: textSize.height)
        y += textSize.height + Self.padding
        let bubbleWidth = contentWidth + Self.padding * 2
        layout.bubble = CGRect(x: width - bubbleWidth, y: 0, width: bubbleWidth, height: y)

        // The row under it, right-aligned. With a pointer (a Mac) it is a
        // smaller row close under the bubble, its glyphs in from the bubble's
        // corner rather than floating in a 32pt touch square.
        let pointer = Self.pointerSized
        var x = width - (pointer ? Self.padding / 2 : 0)
        let top = y + (pointer ? 2 : 4)
        let actionHeight: CGFloat = pointer ? 24 : 32
        let editWidth: CGFloat = pointer ? 24 : 32
        var any = false
        if content.versions > 1 {
            let size = versions.fittingSize
            x -= size.width
            layout.versions = CGRect(x: x, y: top, width: size.width, height: actionHeight)
            x -= 4
            any = true
        }
        if content.showsLatest {
            let size = latest.sizeThatFits(CGSize(width: width, height: actionHeight))
            x -= size.width
            layout.latest = CGRect(x: x, y: top, width: size.width, height: actionHeight)
            x -= 4
            any = true
        }
        if content.showsEdit {
            x -= editWidth
            layout.edit = CGRect(x: x, y: top, width: editWidth, height: actionHeight)
            any = true
        }
        layout.height = top + (any ? actionHeight : 0)
        return layout
    }

    func height(for width: CGFloat) -> CGFloat { layout(for: width).height }

    private static var pointerSized: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }

    private static func pixels(_ value: CGFloat) -> CGFloat {
        let scale = UIScreen.main.scale
        return ceil(value * scale) / scale
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let layout = layout(for: bounds.width)
        bubble.frame = layout.bubble
        for (index, frames) in layout.files.enumerated() {
            files[index].icon.frame = frames.icon
            files[index].name.frame = frames.name
        }
        text.frame = layout.text
        edit.frame = layout.edit
        latest.frame = layout.latest
        versions.frame = layout.versions
    }
}

/// '‹ 2/3 ›' between the versions of a question or an answer.
@MainActor
final class LedgerAgentVersionSwitchView: UIView {
    var onStep: (Int) -> Void = { _ in }
    private let back = UIButton(type: .system)
    private let forward = UIButton(type: .system)
    private let label = UILabel()
    private var index = 0
    private var count = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        for (button, symbol, name, offset) in [(back, "chevron.left", String(localized: "上一个版本"), -1),
                                               (forward, "chevron.right", String(localized: "下一个版本"), 1)] {
            var configuration = UIButton.Configuration.plain()
            configuration.contentInsets = .zero
            configuration.image = LedgerAgentRowType.symbol(symbol, size: 11, weight: .semibold)
            configuration.baseForegroundColor = .secondaryLabel
            button.configuration = configuration
            button.accessibilityLabel = name
            button.addAction(UIAction { [weak self] _ in self?.onStep(offset) }, for: .touchUpInside)
            addSubview(button)
        }
        label.font = LedgerAgentRowType.mono(12)
        label.textColor = .secondaryLabel
        label.isAccessibilityElement = false
        addSubview(label)
        accessibilityIdentifier = "ledger-agent-versions"
    }

    required init?(coder: NSCoder) { nil }

    func show(index: Int, count: Int, enabled: Bool) {
        self.index = index
        self.count = count
        label.text = "\(index + 1)/\(count)"
        back.isEnabled = enabled && index > 0
        forward.isEnabled = enabled && index < count - 1
        let value = "\(index + 1) / \(count)"
        back.accessibilityValue = value
        forward.accessibilityValue = value
        setNeedsLayout()
    }

    var fittingSize: CGSize {
        CGSize(width: 64 + ceil(label.intrinsicContentSize.width), height: 32)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let text = ceil(label.intrinsicContentSize.width)
        back.frame = CGRect(x: 0, y: 0, width: 32, height: bounds.height)
        label.frame = CGRect(x: 32, y: 0, width: text, height: bounds.height)
        forward.frame = CGRect(x: 32 + text, y: 0, width: 32, height: bounds.height)
    }
}

// MARK: - Notes under the conversation

/// A line of quiet text under the conversation: a notice in a sunken box,
/// or a done mark with its symbol.
struct LedgerAgentNoteContent: Equatable {
    enum Style: Equatable {
        /// 12.5pt in a sunken box with 16pt corners.
        case boxed
        /// 13pt after a symbol.
        case mark(symbol: String)
    }

    var text: String
    var style: Style
    var identifier: String?
}

@MainActor
final class LedgerAgentNoteRow: UIView, LedgerAgentSizedRow {
    private var content: LedgerAgentNoteContent?
    private let box = UIView()
    private let icon = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        box.backgroundColor = .ledgerThemed(.sunken)
        box.layer.cornerRadius = LedgerRound.inset
        box.layer.cornerCurve = .continuous
        addSubview(box)
        icon.tintColor = .secondaryLabel
        icon.contentMode = .center
        addSubview(icon)
        label.numberOfLines = 0
        label.textColor = .secondaryLabel
        addSubview(label)
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: LedgerAgentNoteContent) {
        guard content != self.content else { return }
        self.content = content
        label.text = content.text
        accessibilityLabel = content.text
        accessibilityIdentifier = content.identifier
        switch content.style {
        case .boxed:
            label.font = LedgerAgentRowType.font(12.5)
            box.isHidden = false
            icon.isHidden = true
        case let .mark(symbol):
            label.font = LedgerAgentRowType.font(13)
            box.isHidden = true
            icon.isHidden = false
            icon.image = LedgerAgentRowType.symbol(symbol, size: 12)
        }
        setNeedsLayout()
    }

    private func frames(for width: CGFloat) -> (box: CGRect, icon: CGRect, label: CGRect) {
        guard let content else { return (.zero, .zero, .zero) }
        switch content.style {
        case .boxed:
            let size = label.sizeThatFits(CGSize(width: width - 28, height: .greatestFiniteMagnitude))
            let text = CGRect(x: 14, y: 10, width: width - 28, height: ceil(size.height))
            return (CGRect(x: 0, y: 0, width: width, height: text.maxY + 10), .zero, text)
        case .mark:
            let line = ceil(label.font.lineHeight)
            let size = label.sizeThatFits(CGSize(width: width - 22, height: .greatestFiniteMagnitude))
            return (.zero, CGRect(x: 0, y: 0, width: 16, height: line),
                    CGRect(x: 22, y: 0, width: width - 22, height: ceil(size.height)))
        }
    }

    func height(for width: CGFloat) -> CGFloat {
        let frames = frames(for: width)
        return max(frames.box.maxY, frames.label.maxY)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let frames = frames(for: bounds.width)
        box.frame = frames.box
        icon.frame = frames.icon
        label.frame = frames.label
    }
}
#endif
