#if os(iOS)
import ImageIO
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
        .systemFont(ofSize: LedgerTextSizeOverride.scaledValue(size, style: style), weight: weight)
    }

    static func mono(_ size: CGFloat) -> UIFont {
        .monospacedSystemFont(ofSize: LedgerTextSizeOverride.scaledValue(size, style: .footnote), weight: .regular)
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

/// One file sent with a question, as the bubble draws it.
struct LedgerAgentQuestionAttachment: Equatable {
    var name: String
    var symbol: String
    var detail: String
    /// The local image for an inline preview; nil for other files or when the
    /// file is not on this device.
    var imageURL: URL?
}

struct LedgerAgentQuestionContent: Equatable {
    var text: String
    var attachments: [LedgerAgentQuestionAttachment]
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
    var preview: (String) -> Void
}

/// A question: right-aligned in a round grey bubble, the files sent with it
/// listed over the text, outlined while it is in the composer being edited.
/// Edit stands beside the bubble, on its last line. Under it, only when there
/// is one: the way back to the earlier answer when a regenerate left it
/// without one, and the switch between its versions.
@MainActor
final class LedgerAgentQuestionRow: UIView, LedgerAgentSizedRow {
    /// Room kept free beside the bubble.
    static let lead: CGFloat = 48 + 8
    static let padding: CGFloat = 16
    static let paddingV: CGFloat = 10

    private var content: LedgerAgentQuestionContent?
    private var actions: LedgerAgentQuestionActions?
    private let bubble = UIView()
    private var cards: [LedgerAgentAttachmentCardView] = []
    private var thumbnailURLs: [Int: URL] = [:]
    private var thumbnailTokens: [Int: UUID] = [:]
    private var thumbnailRatios: [Int: CGFloat] = [:]
    private let text = LedgerAgentRowText()
    private let edit = UIButton(type: .system)
    private let latest = UIButton(type: .system)
    private let versions = LedgerAgentVersionSwitchView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        bubble.backgroundColor = .ledgerThemed(.sunken)
        bubble.layer.cornerRadius = LedgerRound.bubble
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
        plain.baseForegroundColor = .ledgerThemed(.edge)
        edit.configuration = plain
        edit.accessibilityLabel = String(localized: "编辑后重新发送")
        edit.accessibilityIdentifier = "ledger-agent-edit-question"
        edit.addAction(UIAction { [weak self] _ in self?.actions?.edit() }, for: .touchUpInside)
        addSubview(edit)

        var back = UIButton.Configuration.plain()
        back.contentInsets = .zero
        // As SwiftUI's `Label`: the symbol at the text's size, beside it.
        back.image = LedgerAgentRowType.symbol("arrow.uturn.backward", size: 13)
        back.imagePadding = 8
        back.baseForegroundColor = .secondaryLabel
        back.attributedTitle = AttributedString(String(localized: "回到之前的回答"),
                                                attributes: AttributeContainer([.font: LedgerAgentRowType.font(LedgerType.note)]))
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
        while cards.count < content.attachments.count {
            let card = LedgerAgentAttachmentCardView()
            bubble.addSubview(card)
            cards.append(card)
        }
        for (index, card) in cards.enumerated() {
            let shown = index < content.attachments.count
            card.isHidden = !shown
            guard shown else { continue }
            let attachment = content.attachments[index]
            card.configure(attachment) { [weak self] in
                guard let self, let content = self.content, content.attachments.indices.contains(index) else { return }
                self.actions?.preview(content.attachments[index].name)
            }
            let imageURL = attachment.imageURL
            if thumbnailURLs[index] != imageURL {
                thumbnailURLs[index] = imageURL
                let token = UUID()
                thumbnailTokens[index] = token
                thumbnailRatios[index] = 4 / 3
                card.imageAspectRatio = 4 / 3
                card.thumbnailImage = nil
                if let imageURL {
                    Task.detached(priority: .userInitiated) { [weak self] in
                        let ratio = Self.imageAspectRatio(at: imageURL) ?? 4 / 3
                        let image = Self.thumbnailImage(at: imageURL, maxPixel: 480)
                        await MainActor.run {
                            guard let self, self.thumbnailTokens[index] == token else { return }
                            self.cards[index].thumbnailImage = image
                            if abs((self.thumbnailRatios[index] ?? ratio) - ratio) > 0.001 {
                                self.thumbnailRatios[index] = ratio
                                self.cards[index].imageAspectRatio = ratio
                                self.setNeedsLayout()
                            }
                        }
                    }
                }
            }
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
            .font: LedgerAgentRowType.font(LedgerType.body), .foregroundColor: UIColor.label, .paragraphStyle: paragraph,
        ])
    }

    /// Where everything goes for a width, and how tall that is.
    private struct Layout {
        var bubble: CGRect = .zero
        var cards: [CGRect] = []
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
        let textSize = LedgerAgentRowType.size(of: Self.body(content.text), width: inner)
        let cardSizes = content.attachments.indices.map { index -> CGSize in
            cards[index].imageAspectRatio = thumbnailRatios[index] ?? 4 / 3
            return cards[index].fittingSize(maxWidth: inner)
        }
        let contentWidth = min(inner, max(textSize.width, cardSizes.map(\.width).max() ?? 0))
        var y = Self.paddingV
        let right = Self.padding + contentWidth
        for index in content.attachments.indices {
            if index > 0 { y += 8 }
            let size = cardSizes[index]
            layout.cards.append(CGRect(x: right - size.width, y: y, width: size.width, height: size.height))
            y += size.height
        }
        if !content.text.isEmpty {
            if !content.attachments.isEmpty { y += 8 }
            layout.text = CGRect(x: right - textSize.width, y: y, width: textSize.width, height: textSize.height)
            y += textSize.height
        }
        y += Self.paddingV
        let bubbleWidth = contentWidth + Self.padding * 2
        layout.bubble = CGRect(x: width - bubbleWidth, y: 0, width: bubbleWidth, height: y)

        // Edit beside it, level with its last line.
        let editSize: CGFloat = 32
        if content.showsEdit {
            let line = LedgerAgentRowType.font(LedgerType.body).lineHeight
            layout.edit = CGRect(x: layout.bubble.minX - 4 - editSize, y: max(0, y - Self.paddingV - line / 2 - editSize / 2),
                                 width: editSize, height: editSize)
        }

        // The row under it, right-aligned; with a pointer (a Mac) closer.
        let pointer = Self.pointerSized
        var x = width - (pointer ? Self.padding / 2 : 0)
        let top = y + (pointer ? 2 : 4)
        let actionHeight: CGFloat = pointer ? 24 : 32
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
        layout.height = any ? top + actionHeight : y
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

    /// The display aspect ratio of an image, read from its header only, so the
    /// bubble can size its thumbnail before the image itself is decoded.
    nonisolated private static func imageAspectRatio(at url: URL) -> CGFloat? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return orientation >= 5 ? CGFloat(height / width) : CGFloat(width / height)
    }

    /// A downscaled copy of an image file for the bubble, read off the main
    /// thread. Nil when the file is not a readable image.
    nonisolated private static func thumbnailImage(at url: URL, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let layout = layout(for: bounds.width)
        bubble.frame = layout.bubble
        for (index, frame) in layout.cards.enumerated() {
            cards[index].frame = frame
        }
        text.frame = layout.text
        edit.frame = layout.edit
        latest.frame = layout.latest
        versions.frame = layout.versions
    }
}

/// One file sent with a question: a document card with its type and size, or
/// an image with its name overlaid and an expand mark. The whole card opens
/// the preview.
@MainActor
final class LedgerAgentAttachmentCardView: UIView {
    private static let fileHeight: CGFloat = 58
    private static let fileMinWidth: CGFloat = 188
    private static let iconSide: CGFloat = 36
    private static let captionHeight: CGFloat = 24

    private let thumbnail = UIImageView()
    private let iconWell = UIView()
    private let icon = UIImageView()
    private let name = UILabel()
    private let detail = UILabel()
    private let chevron = UIImageView()
    private let caption = UIView()
    private let captionLabel = UILabel()
    private let badge = UIView()
    private let badgeIcon = UIImageView()
    private let placeholder = UIImageView()
    private let button = UIButton(type: .custom)
    private var isImageCard = false
    private var onTap: (() -> Void)?
    var imageAspectRatio: CGFloat = 4 / 3

    var thumbnailImage: UIImage? {
        get { thumbnail.image }
        set {
            thumbnail.image = newValue
            placeholder.isHidden = newValue != nil || !isImageCard
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        clipsToBounds = true
        updateBorderColor()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerAgentAttachmentCardView, _) in
            view.updateBorderColor()
        }
        isAccessibilityElement = false

        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.backgroundColor = .ledgerThemed(.well)
        thumbnail.isAccessibilityElement = false
        thumbnail.isHidden = true

        iconWell.backgroundColor = .ledgerThemed(.well)
        iconWell.layer.cornerRadius = 10
        iconWell.layer.cornerCurve = .continuous
        iconWell.isUserInteractionEnabled = false
        iconWell.isAccessibilityElement = false
        icon.tintColor = .secondaryLabel
        icon.contentMode = .center
        icon.isAccessibilityElement = false
        iconWell.addSubview(icon)

        name.font = LedgerAgentRowType.font(LedgerType.note, .medium)
        name.textColor = .label
        name.lineBreakMode = .byTruncatingMiddle
        name.isAccessibilityElement = false
        detail.font = LedgerAgentRowType.font(LedgerType.note)
        detail.textColor = .secondaryLabel
        detail.lineBreakMode = .byTruncatingMiddle
        detail.isAccessibilityElement = false
        chevron.image = LedgerAgentRowType.symbol("chevron.right", size: 10, weight: .semibold)
        chevron.tintColor = .tertiaryLabel
        chevron.contentMode = .center
        chevron.isAccessibilityElement = false

        caption.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        caption.clipsToBounds = true
        caption.isAccessibilityElement = false
        captionLabel.font = LedgerAgentRowType.font(LedgerType.note, .medium)
        captionLabel.textColor = .white
        captionLabel.lineBreakMode = .byTruncatingMiddle
        captionLabel.isAccessibilityElement = false
        caption.addSubview(captionLabel)

        badge.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        badge.clipsToBounds = true
        badge.isAccessibilityElement = false
        badgeIcon.image = LedgerAgentRowType.symbol("arrow.up.left.and.arrow.down.right", size: 9, weight: .semibold)
        badgeIcon.tintColor = .white
        badgeIcon.contentMode = .center
        badgeIcon.isAccessibilityElement = false
        badge.addSubview(badgeIcon)

        placeholder.image = LedgerAgentRowType.symbol("photo", size: 20)
        placeholder.tintColor = .tertiaryLabel
        placeholder.contentMode = .center
        placeholder.isAccessibilityElement = false
        placeholder.isHidden = true

        button.backgroundColor = .clear
        button.accessibilityHint = String(localized: "轻点预览附件")
        button.accessibilityIdentifier = "ledger-agent-attachment"
        button.addAction(UIAction { [weak self] _ in self?.alpha = 0.72 }, for: .touchDown)
        button.addAction(UIAction { [weak self] _ in self?.alpha = 1 },
                         for: [.touchUpInside, .touchUpOutside, .touchCancel])
        button.addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)

        for view in [thumbnail, placeholder, iconWell, name, detail, chevron, caption, badge, button] as [UIView] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { nil }

    private func updateBorderColor() {
        layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    func configure(_ attachment: LedgerAgentQuestionAttachment, onTap: @escaping () -> Void) {
        self.onTap = onTap
        let imageCard = attachment.imageURL != nil
        isImageCard = imageCard
        backgroundColor = .ledgerThemed(imageCard ? .well : .page)
        thumbnail.isHidden = !imageCard
        placeholder.isHidden = true
        caption.isHidden = !imageCard
        badge.isHidden = !imageCard
        iconWell.isHidden = imageCard
        name.isHidden = imageCard
        detail.isHidden = imageCard || attachment.detail.isEmpty
        chevron.isHidden = imageCard
        if imageCard {
            captionLabel.text = attachment.name
        } else {
            thumbnail.image = nil
            icon.image = LedgerAgentRowType.symbol(attachment.symbol, size: 16)
            name.text = attachment.name
            detail.text = attachment.detail
        }
        button.accessibilityLabel = attachment.name
        button.accessibilityValue = imageCard ? nil : attachment.detail
        setNeedsLayout()
    }

    /// The card's size in the bubble: images keep their ratio inside a
    /// 200×220 box; files fit their two lines up to the bubble's width.
    func fittingSize(maxWidth: CGFloat) -> CGSize {
        if isImageCard {
            let ratio = max(0.2, imageAspectRatio)
            var width = min(200, maxWidth)
            var height = width / ratio
            if height > 220 {
                height = 220
                width = height * ratio
            }
            return CGSize(width: max(1, width), height: max(88, height))
        }
        let nameWidth = ceil(((name.text ?? "") as NSString).size(withAttributes: [.font: name.font as Any]).width)
        let detailWidth = detail.isHidden ? 0
            : ceil(((detail.text ?? "") as NSString).size(withAttributes: [.font: detail.font as Any]).width)
        let textWidth = max(nameWidth, detailWidth)
        return CGSize(width: min(maxWidth, max(Self.fileMinWidth, textWidth + 88)), height: Self.fileHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = bounds
        if isImageCard {
            thumbnail.frame = bounds
            placeholder.isHidden = thumbnail.image != nil
            placeholder.frame = bounds
            let labelMax = max(0, bounds.width - 26)
            let labelWidth = min(labelMax, ceil(((captionLabel.text ?? "") as NSString)
                .size(withAttributes: [.font: captionLabel.font as Any]).width))
            let captionWidth = labelWidth + 14
            caption.frame = CGRect(x: 6, y: bounds.height - 6 - Self.captionHeight, width: captionWidth,
                                   height: Self.captionHeight)
            caption.layer.cornerRadius = 8
            caption.layer.cornerCurve = .continuous
            captionLabel.frame = CGRect(x: 7, y: 0, width: labelWidth, height: Self.captionHeight)
            let badgeSide: CGFloat = 22
            badge.frame = CGRect(x: bounds.width - 6 - badgeSide, y: 6, width: badgeSide, height: badgeSide)
            badge.layer.cornerRadius = badgeSide / 2
            badgeIcon.frame = badge.bounds
        } else {
            placeholder.frame = .zero
            let iconSide = Self.iconSide
            iconWell.frame = CGRect(x: 12, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide)
            icon.frame = iconWell.bounds
            let chevronSize = chevron.image?.size ?? .zero
            let chevronX = bounds.width - 12 - chevronSize.width
            chevron.frame = CGRect(x: chevronX, y: (bounds.height - chevronSize.height) / 2,
                                   width: chevronSize.width, height: chevronSize.height)
            let textX: CGFloat = 12 + iconSide + 10
            let textWidth = max(0, chevronX - 8 - textX)
            let nameHeight = ceil(name.font.lineHeight)
            let detailHeight = detail.isHidden ? 0 : ceil(detail.font.lineHeight)
            let spacing: CGFloat = detail.isHidden ? 0 : 1
            var y = (bounds.height - (nameHeight + spacing + detailHeight)) / 2
            name.frame = CGRect(x: textX, y: y, width: textWidth, height: nameHeight)
            y += nameHeight + spacing
            if !detail.isHidden {
                detail.frame = CGRect(x: textX, y: y, width: textWidth, height: detailHeight)
            }
        }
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
        label.font = LedgerAgentRowType.mono(LedgerType.note)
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
            label.font = LedgerAgentRowType.font(LedgerType.note)
            box.isHidden = false
            icon.isHidden = true
        case let .mark(symbol):
            label.font = LedgerAgentRowType.font(LedgerType.note)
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
