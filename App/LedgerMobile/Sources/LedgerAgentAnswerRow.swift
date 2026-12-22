#if os(iOS)
import SwiftUI
import UIKit

/// What a UIKit row needs from the list it is in: the page's SwiftUI
/// environment for the SwiftUI pieces inside it, and the way links open.
@MainActor
struct LedgerAgentRowContext {
    var host: (AnyView) -> AnyView
    var pause: LedgerAgentFollowPause?
    var openLink: (URL) -> Void

    /// A SwiftUI piece of a UIKit row, in the page's environment.
    func leaf(_ view: AnyView) -> UIHostingConfiguration<AnyView, EmptyView> {
        let host = self.host
        let pause = self.pause
        return UIHostingConfiguration {
            host(AnyView(view
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.ledgerAgentFollowPause, pause)))
        }
        .margins(.all, 0)
    }
}

/// A reply on the page, drawn by UIKit: its blocks one under another, 14pt
/// apart, and its actions 6pt under them. Text blocks (prose, headings,
/// lists, quotes, tables, rules, code) are UIKit's; the rest (the reads
/// behind it, charts and visuals, choices, cards) are SwiftUI pieces inside
/// it, kept from one update to the next so they keep their state (a list of
/// reads left open). Sized by Auto Layout, so a piece that grows resizes the
/// row.
struct LedgerAgentAnswerContent {
    enum Block {
        case text(LedgerAgentTextBlock)
        case leaf(AnyView)
        /// The steps behind it (`LedgerAgentStepsView`).
        case timeline([LedgerAgentStepRecord], onAsk: (String) -> Void)
        /// A piece UIKit draws: the write card, the choices, a line under it.
        case native(LedgerAgentNativeBlock)
    }

    /// A block, with what names it from one update to the next.
    var blocks: [(key: String, block: Block)]
    var actions: LedgerAgentAnswerActionsContent
    var handlers: LedgerAgentAnswerActionHandlers
    /// 豆豆 under the latest reply, made when the row first shows it.
    var mascot: @MainActor () -> UIView
}

@MainActor
final class LedgerAgentAnswerRow: UIView {
    private let stack = UIStackView()
    private let blocks = UIStackView()
    private var shown: [String: UIView] = [:]
    private var texts: [String: LedgerAgentTextBlock] = [:]
    private let actions = LedgerAgentAnswerActionsView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        blocks.axis = .vertical
        blocks.spacing = 14
        blocks.alignment = .fill
        stack.axis = .vertical
        stack.spacing = 6
        stack.alignment = .fill
        stack.addArrangedSubview(blocks)
        stack.addArrangedSubview(actions)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// What is under `piece` takes its new place at once and is drawn
    /// `delta` back from it, then slides there (0.2s, ease in and out, as
    /// the fold's mask). A transform, so the list laying the row out
    /// meanwhile does not stop it.
    func slide(below piece: UIView, by delta: CGFloat) {
        guard let index = blocks.arrangedSubviews.firstIndex(of: piece) else { return }
        let moving = Array(blocks.arrangedSubviews[(index + 1)...]) + [actions]
        UIView.performWithoutAnimation {
            for view in moving {
                // Still sliding from an earlier change: from where it shows.
                let shown = view.layer.presentation()?.affineTransform().ty ?? view.transform.ty
                view.layer.removeAllAnimations()
                view.transform = CGAffineTransform(translationX: 0, y: shown - delta)
            }
        }
        UIView.animate(withDuration: LedgerAgentUnfold.duration, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            for view in moving { view.transform = .identity }
        }
    }

    func show(_ content: LedgerAgentAnswerContent, context: LedgerAgentRowContext) {
        var next: [String: UIView] = [:]
        var order: [UIView] = []
        for (key, block) in content.blocks {
            let view: UIView
            switch block {
            case let .text(text):
                if let old = shown[key] as? LedgerAgentTextBlockView {
                    if texts[key] != text { old.show(text, context: context) }
                    view = old
                } else {
                    let made = LedgerAgentTextBlockView()
                    made.show(text, context: context)
                    view = made
                }
                texts[key] = text
            case let .timeline(steps, onAsk):
                let timeline = (shown[key] as? LedgerAgentStepsView) ?? LedgerAgentStepsView()
                timeline.show(steps: steps, onAsk: onAsk, context: context)
                view = timeline
                texts[key] = nil
            case let .native(native):
                if let old = shown[key], type(of: old) == native.type {
                    view = old
                } else {
                    view = native.make()
                }
                native.update(view, context)
                texts[key] = nil
            case let .leaf(leaf):
                let hosted = (shown[key] as? LedgerAgentLeafView) ?? LedgerAgentLeafView()
                hosted.show(leaf, context: context)
                view = hosted
                texts[key] = nil
            }
            next[key] = view
            order.append(view)
        }
        for (key, view) in shown where next[key] !== view { view.removeFromSuperview() }
        for key in texts.keys where next[key] == nil { texts[key] = nil }
        shown = next
        if blocks.arrangedSubviews != order {
            for view in blocks.arrangedSubviews { blocks.removeArrangedSubview(view) }
            for view in order { blocks.addArrangedSubview(view) }
        }

        actions.show(content.actions, handlers: content.handlers, mascot: content.mascot)
    }
}

// MARK: - SwiftUI pieces

/// A SwiftUI piece of a UIKit row that may change its height on its own (a
/// list of reads opened or closed): it reports the height it takes, and the
/// row, and the list's cell around it, follow.
@MainActor
final class LedgerAgentLeafView: UIView {
    private let host = UIHostingController(rootView: AnyView(EmptyView()))
    private var height: NSLayoutConstraint!
    private var measuredWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view)
        // Required: until the list sizes the cell again, the cell's old
        // height must give, not this.
        height = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
            height,
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ view: AnyView, context: LedgerAgentRowContext) {
        let wrap = context.host
        let pause = context.pause
        // At its own height whatever the frame, so what it reports is what
        // it needs.
        host.rootView = wrap(AnyView(view
            .environment(\.ledgerAgentFollowPause, pause)
            // A fold here opens or closes at once: the row animates it,
            // with what is under it, so SwiftUI and UIKit never both move it.
            .transaction { transaction in
                if transaction.animation == LedgerMotion.disclose || transaction.animation == LedgerMotion.expand {
                    transaction.animation = nil
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            // Folds here take their new height at once, so this is the height
            // the row moves to.
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak self] in self?.follow($0) }
            .frame(maxHeight: .infinity, alignment: .top)))
        measuredWidth = 0
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A first height before SwiftUI reports one, and again for a new width.
        guard bounds.width > 0, bounds.width != measuredWidth else { return }
        measuredWidth = bounds.width
        resize(to: host.sizeThatFits(in: CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height)
    }

    /// The piece changed its height: the row moves what is under it there
    /// with the fold (0.2s, ease in and out, as `LedgerMotion.disclose`).
    private func follow(_ value: CGFloat) {
        let animated = height.constant > 0 && window != nil && !UIAccessibility.isReduceMotionEnabled
        resize(to: value, animated: animated)
    }

    private var unfolding: (() -> Void)?

    /// The list gives a cell its new height at once (see
    /// `LedgerAgentListCollectionView`), and the row lays out at once too;
    /// the piece unfolds and what is under it slides from where it was.
    private func resize(to value: CGFloat, animated: Bool = false) {
        let scale = window?.screen.scale ?? 3
        let value = ceil(value * scale) / scale
        let old = height.constant
        guard abs(value - old) > 0.5 else { return }
        if animated {
            unfolding?()
            // What is on screen still shows it as it was.
            let picture = value < old ? host.view.snapshotView(afterScreenUpdates: false) : nil
            unfolding = LedgerAgentUnfold.run(self, content: host.view, from: old, to: value, picture: picture)
        }
        height.constant = value
        LedgerAgentUnfold.resized(self, by: value - old, animated: animated)
    }
}

/// A piece of a reply changing its height in place: the list gives the cell
/// its new height at once and the row lays out at once (see
/// `LedgerAgentListCollectionView`); opened, the piece shows from the top
/// down to its new height, closed, a picture of it as it was shrinks from
/// the bottom up, and what is under it in the row slides from where it was.
/// Over 0.2s, ease in and out. All in UIKit, so nothing animates the change
/// twice.
@MainActor
enum LedgerAgentUnfold {
    static let duration: TimeInterval = 0.2

    /// Starts the piece's unfolding; the answer ends it at once.
    static func run(_ view: UIView, content: UIView, from old: CGFloat, to new: CGFloat,
                    picture: UIView?) -> () -> Void {
        let width = view.bounds.width
        if new > old {
            let mask = UIView(frame: CGRect(x: -width, y: 0, width: width * 3, height: old))
            mask.backgroundColor = .black
            view.mask = mask
            let done = { [weak view] in if view?.mask === mask { view?.mask = nil } }
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                mask.frame.size.height = new
            } completion: { _ in done() }
            return done
        }
        guard let picture else { return {} }
        let clip = UIView(frame: CGRect(x: 0, y: 0, width: width, height: old))
        clip.clipsToBounds = true
        clip.isUserInteractionEnabled = false
        picture.frame = CGRect(x: 0, y: 0, width: width, height: old)
        clip.addSubview(picture)
        view.addSubview(clip)
        content.alpha = 0
        let done = { [weak clip, weak content] in
            clip?.removeFromSuperview()
            content?.alpha = 1
        }
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            clip.frame.size.height = new
        } completion: { _ in done() }
        return done
    }

    /// The piece is `delta` taller: its cell measures itself again, and
    /// what is under it in its answer slides there.
    static func resized(_ piece: UIView, by delta: CGFloat, animated: Bool) {
        var view = piece.superview
        var row: LedgerAgentAnswerRow?
        while let current = view, !(current is UICollectionViewCell) {
            if row == nil, let found = current as? LedgerAgentAnswerRow { row = found }
            (current as? LedgerAgentLiveView)?.forgetHeight()
            view = current.superview
        }
        (view as? UICollectionViewCell)?.contentView.invalidateIntrinsicContentSize()
        if animated { row?.slide(below: piece, by: delta) }
    }

    static var animates: Bool { !UIAccessibility.isReduceMotionEnabled }
}

// MARK: - Text blocks

/// A block of a reply that is only text, as UIKit sets it.
enum LedgerAgentTextBlock: Equatable {
    case prose(String, secondary: Bool = false)
    case heading(level: Int, String)
    case list([LedgerAgentReplyText.ListItem])
    case quote(String)
    case table(header: [String], rows: [[String]])
    case rule
    case code(String)
    /// A quiet line: 已停止, the time a reply took, 已压缩.
    case note(String, centered: Bool, identifier: String?)

    /// The block for a segment, or nil for one SwiftUI draws.
    static func of(_ segment: LedgerAgentReplyText.Segment) -> Self? {
        switch segment {
        case let .prose(text): .prose(text)
        case let .heading(level, text): .heading(level: level, text)
        case let .list(_, items): .list(items)
        case let .quote(text): .quote(text)
        case let .table(header, rows): .table(header: header, rows: rows)
        case .rule: .rule
        case let .code(code): .code(code)
        default: nil
        }
    }
}

/// The reading type of replies, as `BalancedReading` sets it for SwiftUI.
@MainActor
enum LedgerAgentReading {
    static func font(_ size: CGFloat = BalancedReading.size, _ weight: UIFont.Weight = .regular,
                     relativeTo style: UIFont.TextStyle = .body) -> UIFont {
        LedgerAgentRowType.font(size, weight, relativeTo: style)
    }

    private static var cache: [String: NSAttributedString] = [:]

    /// Inline Markdown: bold in semibold, italics, code in the monospaced
    /// face, links underlined in the text's colour (`ledger://` ones open the
    /// page they name). Set once per text and face.
    static func inline(_ text: String, font: UIFont, color: UIColor, lineSpacing: CGFloat = 0) -> NSAttributedString {
        let key = "\(font.pointSize)|\(font.fontDescriptor.symbolicTraits.rawValue)|\(font.fontName)|\(lineSpacing)|\(color.hash)|\(text)"
        if let cached = cache[key] { return cached }
        let markdown = LedgerAgentReplyText.encodingLedgerLinks(text)
        let parsed = (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        let output = NSMutableAttributedString()
        let weight = (font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat
        let baseWeight = UIFont.Weight(weight ?? UIFont.Weight.regular.rawValue)
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            var runFont = font
            if intent.contains(.code) {
                runFont = .monospacedSystemFont(ofSize: font.pointSize, weight: baseWeight)
            } else if intent.contains(.stronglyEmphasized) {
                runFont = .systemFont(ofSize: font.pointSize, weight: baseWeight.rawValue > UIFont.Weight.semibold.rawValue ? baseWeight : .semibold)
            }
            if intent.contains(.emphasized), let italic = runFont.fontDescriptor.withSymbolicTraits(
                runFont.fontDescriptor.symbolicTraits.union(.traitItalic)) {
                runFont = UIFont(descriptor: italic, size: runFont.pointSize)
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: runFont, .foregroundColor: color, .paragraphStyle: paragraph]
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                attributes[.link] = link
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            output.append(NSAttributedString(string: piece, attributes: attributes))
        }
        if cache.count > 400 { cache.removeAll(keepingCapacity: true) }
        cache[key] = output
        return output
    }

    /// Prose as replies read: body size, lines 6pt apart.
    static func prose(_ text: String, color: UIColor = .label) -> NSAttributedString {
        inline(text, font: font(), color: color, lineSpacing: BalancedReading.lineSpacing)
    }
}

/// Selectable reply text: no insets, no scrolling, links that open the
/// page they name rather than a browser.
final class LedgerAgentReplyTextView: UITextView, UITextViewDelegate {
    var openLink: (URL) -> Void = { _ in }

    init() {
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        linkTextAttributes = [:]
        delegate = self
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem,
                  defaultAction: UIAction) -> UIAction? {
        guard case let .link(url) = textItem.content else { return defaultAction }
        return UIAction { [weak self] _ in self?.openLink(url) }
    }
}

/// One text block, laid out with Auto Layout inside the answer's stack.
@MainActor
final class LedgerAgentTextBlockView: UIView {
    private var block: LedgerAgentTextBlock?
    private var copyHaptic: UINotificationFeedbackGenerator?
    /// The paragraph's text as set, without the fading a reveal gives its
    /// newest characters.
    private(set) var prose: NSAttributedString?

    func show(_ block: LedgerAgentTextBlock, context: LedgerAgentRowContext) {
        // Prose being written takes its new text in place, at its end when
        // it only grew: a new text view, or all of the text set again, on
        // each frame of the stream cost more than the text.
        if case let .prose(string, secondary) = block, case let .prose(_, wasSecondary)? = self.block,
           secondary == wasSecondary, subviews.count == 1, let shown = subviews.first as? LedgerAgentReplyTextView {
            self.block = block
            let text = LedgerAgentReading.prose(string, color: secondary ? .secondaryLabel : .label)
            prose = text
            LedgerAgentStepsView.write(text, in: shown)
            shown.openLink = context.openLink
            return
        }
        self.block = block
        prose = nil
        for view in subviews { view.removeFromSuperview() }
        accessibilityIdentifier = nil
        let content: UIView
        switch block {
        case let .prose(string, secondary):
            let text = LedgerAgentReading.prose(string, color: secondary ? .secondaryLabel : .label)
            prose = text
            content = self.text(text, context)
        case let .heading(level, string):
            let size = level == 1 ? LedgerType.title : LedgerType.body
            let view = text(LedgerAgentReading.inline(string, font: LedgerAgentReading.font(size, .semibold, relativeTo: .headline),
                                                      color: .label), context)
            view.accessibilityTraits.insert(.header)
            content = padded(view, top: 4)
        case let .list(items):
            content = list(items, context)
        case let .quote(string):
            content = quote(string, context)
        case let .table(header, rows):
            content = LedgerAgentTableBlockView(header: header, rows: rows)
        case .rule:
            content = rule()
        case let .code(code):
            content = codeBand(code)
        case let .note(string, centered, identifier):
            let label = UILabel()
            label.text = string
            label.font = LedgerAgentRowType.font(LedgerType.note)
            label.textColor = .secondaryLabel
            label.numberOfLines = 0
            label.textAlignment = centered ? .center : .natural
            label.accessibilityIdentifier = identifier
            content = label
        }
        pin(content, in: self)
    }

    private func pin(_ view: UIView, in container: UIView, insets: UIEdgeInsets = .zero) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: insets.right),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: insets.bottom),
        ])
    }

    private func padded(_ view: UIView, top: CGFloat) -> UIView {
        let container = UIView()
        pin(view, in: container, insets: UIEdgeInsets(top: top, left: 0, bottom: 0, right: 0))
        return container
    }

    private func text(_ string: NSAttributedString, _ context: LedgerAgentRowContext) -> LedgerAgentReplyTextView {
        let view = LedgerAgentReplyTextView()
        view.attributedText = string
        view.openLink = context.openLink
        return view
    }

    /// Items 6pt apart, each a marker (numbers medium, bullets regular, in
    /// the quiet colour) right-aligned in at least 14pt, 8pt before its text,
    /// nested 16pt a level.
    private func list(_ items: [LedgerAgentReplyText.ListItem], _ context: LedgerAgentRowContext) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.alignment = .fill
        for item in items {
            let row = UIView()
            let marker = UILabel()
            let numbered = item.marker.hasSuffix(".")
            marker.font = .monospacedDigitSystemFont(ofSize: LedgerTextSizeOverride.scaledValue(BalancedReading.size, style: .body),
                                                     weight: numbered ? .medium : .regular)
            marker.text = item.marker
            marker.textColor = .secondaryLabel
            marker.textAlignment = .right
            marker.setContentHuggingPriority(.required, for: .horizontal)
            marker.setContentCompressionResistancePriority(.required, for: .horizontal)
            let body = text(LedgerAgentReading.prose(item.text), context)
            for view in [marker, body] {
                view.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(view)
            }
            NSLayoutConstraint.activate([
                marker.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: CGFloat(min(item.depth, 4)) * 16),
                marker.widthAnchor.constraint(greaterThanOrEqualToConstant: 14),
                marker.topAnchor.constraint(equalTo: body.topAnchor),
                body.leadingAnchor.constraint(equalTo: marker.trailingAnchor, constant: 8),
                body.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                body.topAnchor.constraint(equalTo: row.topAnchor),
                body.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                marker.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
            ])
            stack.addArrangedSubview(row)
        }
        return stack
    }

    /// The quote's text in the secondary colour, 12pt from a 2pt bar.
    private func quote(_ string: String, _ context: LedgerAgentRowContext) -> UIView {
        let container = UIView()
        let bar = UIView()
        bar.backgroundColor = .opaqueSeparator
        bar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bar)
        pin(text(LedgerAgentReading.prose(string, color: .secondaryLabel), context), in: container,
            insets: UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 0))
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.topAnchor.constraint(equalTo: container.topAnchor),
            bar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            bar.widthAnchor.constraint(equalToConstant: 2),
        ])
        return container
    }

    /// A 1pt rule with 4pt above and below.
    private func rule() -> UIView {
        let container = UIView()
        let line = UIView()
        line.backgroundColor = .separator
        pin(line, in: container, insets: UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0))
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return container
    }

    /// Code in a grey band with 22pt corners: 复制 at the top right, the
    /// code in the monospaced face, scrolling sideways rather than wrapping.
    private func codeBand(_ code: String) -> UIView {
        let band = UIView()
        band.backgroundColor = .ledgerThemed(.sunken)
        band.layer.cornerRadius = 22
        band.layer.cornerCurve = .continuous

        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        configuration.image = LedgerAgentRowType.symbol("doc.on.doc", size: 12)
        configuration.imagePadding = 10
        configuration.baseForegroundColor = .secondaryLabel
        configuration.attributedTitle = AttributedString(String(localized: "复制"),
                                                         attributes: AttributeContainer([.font: LedgerAgentRowType.font(LedgerType.note)]))
        let copy = UIButton(configuration: configuration)
        copy.accessibilityLabel = String(localized: "复制代码")
        copy.accessibilityIdentifier = "ledger-agent-code-copy"
        copy.addAction(UIAction { [weak self] _ in
            UIPasteboard.general.string = code
            let haptic = UINotificationFeedbackGenerator()
            haptic.notificationOccurred(.success)
            self?.copyHaptic = haptic
        }, for: .touchUpInside)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        let codeText = UITextView()
        codeText.isEditable = false
        codeText.isScrollEnabled = false
        codeText.backgroundColor = .clear
        codeText.textContainerInset = .zero
        codeText.textContainer.lineFragmentPadding = 0
        codeText.font = .monospacedSystemFont(ofSize: LedgerTextSizeOverride.scaledValue(LedgerType.note, style: .footnote), weight: .regular)
        codeText.textColor = .label
        codeText.text = code
        // Its own width: the band scrolls rather than wraps.
        codeText.textContainer.widthTracksTextView = false
        codeText.textContainer.size = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let measured = (code as NSString).boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: codeText.font as Any], context: nil)
        let scale = UIScreen.main.scale
        let codeSize = CGSize(width: ceil(measured.width * scale) / scale + 1, height: ceil(measured.height * scale) / scale)

        for view in [copy, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            band.addSubview(view)
        }
        codeText.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(codeText)
        NSLayoutConstraint.activate([
            copy.topAnchor.constraint(equalTo: band.topAnchor, constant: 14),
            copy.trailingAnchor.constraint(equalTo: band.trailingAnchor, constant: -16),
            copy.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            scroll.topAnchor.constraint(equalTo: copy.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: band.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: band.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: band.bottomAnchor, constant: -14),
            scroll.heightAnchor.constraint(equalToConstant: codeSize.height),
            codeText.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            codeText.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            codeText.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            codeText.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            codeText.widthAnchor.constraint(equalToConstant: codeSize.width),
            codeText.heightAnchor.constraint(equalToConstant: codeSize.height),
        ])
        return band
    }
}

/// A Markdown table: the header in quiet note text over a strong rule, each
/// row in body text with tabular digits, 44pt tall over a light rule, columns
/// at least 16pt apart, amount columns aligned right. It fills the reply's
/// width (up to 480pt), what is left going before the first amount; wider than
/// the reply, it scrolls sideways.
@MainActor
final class LedgerAgentTableBlockView: UIView {
    private let scroll = UIScrollView()
    private let grid = UIView()
    private var labels: [[UILabel]] = []
    private var lines: [UIView] = []
    private var columnWidths: [CGFloat] = []
    private var rowHeights: [CGFloat] = []
    private var trailing: [Bool] = []
    private var height: NSLayoutConstraint!

    init(header: [String], rows: [[String]]) {
        super.init(frame: .zero)
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        scroll.addSubview(grid)
        let columns = header.count
        trailing = (0..<columns).map { Self.isAmountColumn($0, rows) }
        let headerFont = LedgerAgentRowType.font(LedgerType.note)
        let cellFont = UIFont.monospacedDigitSystemFont(ofSize: LedgerTextSizeOverride.scaledValue(LedgerType.body, style: .body), weight: .regular)
        func cell(_ text: String, font: UIFont, color: UIColor) -> UILabel {
            let label = UILabel()
            label.attributedText = LedgerAgentReading.inline(text, font: font, color: color)
            grid.addSubview(label)
            return label
        }
        labels.append(header.map { cell($0, font: headerFont, color: .secondaryLabel) })
        for row in rows {
            labels.append((0..<columns).map { cell($0 < row.count ? row[$0] : "", font: cellFont, color: .label) })
        }
        columnWidths = (0..<columns).map { column in
            labels.map { ceil($0[column].intrinsicContentSize.width) }.max() ?? 0
        }
        rowHeights = labels.enumerated().map { index, row in
            let line = row.map { ceil($0.intrinsicContentSize.height) }.max() ?? 0
            return index == 0 ? line + 12 : max(43, line + 16)
        }
        for index in labels.indices {
            let line = UIView()
            line.backgroundColor = index == 0 ? .opaqueSeparator : .separator
            grid.addSubview(line)
            lines.append(line)
        }
        let total = rowHeights.reduce(0) { $0 + $1 + 1 }
        height = heightAnchor.constraint(equalToConstant: total)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            height,
        ])
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let natural = columnWidths.reduce(0, +) + CGFloat(max(0, columnWidths.count - 1)) * 16
        let slack = max(0, min(bounds.width, 480) - natural)
        let width = natural + slack
        // Before the first amount; with none, shared between the columns.
        let firstAmount = trailing.firstIndex(of: true).flatMap { $0 > 0 ? $0 : nil }
        let share = firstAmount == nil && columnWidths.count > 1 ? slack / CGFloat(columnWidths.count - 1) : 0
        var y: CGFloat = 0
        for (index, row) in labels.enumerated() {
            var x: CGFloat = 0
            for (column, label) in row.enumerated() {
                if column == firstAmount { x += slack }
                let size = label.intrinsicContentSize
                let cellX = trailing[column] ? x + columnWidths[column] - ceil(size.width) : x
                label.frame = CGRect(x: cellX, y: y + (rowHeights[index] - ceil(size.height)) / 2,
                                     width: ceil(size.width), height: ceil(size.height))
                x += columnWidths[column] + 16 + share
            }
            y += rowHeights[index]
            lines[index].frame = CGRect(x: 0, y: y, width: width, height: 1)
            y += 1
        }
        grid.frame = CGRect(x: 0, y: 0, width: width, height: y)
        scroll.contentSize = grid.frame.size
    }

    /// Amount columns align right so their digits line up.
    private static func isAmountColumn(_ column: Int, _ rows: [[String]]) -> Bool {
        let cells = rows.compactMap { column < $0.count ? $0[column] : nil }.filter { !$0.isEmpty }
        return !cells.isEmpty && cells.allSatisfy(isAmount)
    }

    private static func isAmount(_ cell: String) -> Bool {
        cell.replacingOccurrences(of: "*", with: "")
            .range(of: #"^[-+¥$€£]?\s?-?[\d,]+(\.\d+)?\s?([A-Z]{3}|元|%)?$"#, options: .regularExpression) != nil
    }
}
#endif
