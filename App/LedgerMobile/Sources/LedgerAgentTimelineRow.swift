#if os(iOS)
import SwiftUI
import UIKit

/// The steps behind a saved answer, drawn by UIKit as `LedgerAgentStepTimeline`
/// draws them: each round under its dim title (`思考了 3 秒 · 读取了账本 2 次`),
/// its thoughts and calls on a rail, and the text the model wrote between
/// rounds between them. What is open (a round, a call, a run of calls, a
/// thought, the earlier steps) is kept from one update to the next; opening
/// or closing one unfolds in place (`LedgerAgentUnfold`).
@MainActor
final class LedgerAgentStepsView: UIView {
    private let stack = UIStackView()
    private var steps: [LedgerAgentStepRecord] = []
    private var context: LedgerAgentRowContext?
    private var onAsk: (String) -> Void = { _ in }
    private var display = LedgerAgentStepsView.storedDisplay
    private var unfolding: (() -> Void)?

    /// What the reader opened, by the step that starts it.
    private var toggledRounds: Set<Int> = []
    private var earlierShown: Set<Int> = []
    private var openCalls: Set<Int> = []
    private var openGroups: Set<Int> = []
    private var openThoughts: Set<Int> = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // 助手设置 › 显示 changed: rounds fold or open as it says.
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged),
                                               name: UserDefaults.didChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    private static var storedDisplay: LedgerAgentStepsDisplay {
        UserDefaults.standard.string(forKey: LedgerAgentStepsDisplay.storageKey)
            .flatMap(LedgerAgentStepsDisplay.init(rawValue:)) ?? .standard
    }

    @objc private func defaultsChanged() {
        let display = Self.storedDisplay
        guard display != self.display else { return }
        self.display = display
        rebuild()
        LedgerAgentUnfold.resized(self, by: 0, animated: false)
    }

    func show(steps: [LedgerAgentStepRecord], onAsk: @escaping (String) -> Void, context: LedgerAgentRowContext) {
        self.onAsk = onAsk
        self.context = context
        guard steps != self.steps || stack.arrangedSubviews.isEmpty else { return }
        self.steps = steps
        rebuild()
    }

    // MARK: Changes

    /// The reader opened or closed something: it unfolds in place.
    private func change(_ body: () -> Void) {
        context?.pause?.pause()
        let old = bounds.height
        let picture = snapshotView(afterScreenUpdates: false)
        body()
        rebuild()
        let new = systemLayoutSizeFitting(CGSize(width: bounds.width, height: 0),
                                          withHorizontalFittingPriority: .required,
                                          verticalFittingPriority: .fittingSizeLevel).height
        let animated = window != nil && old > 0 && LedgerAgentUnfold.animates
        if animated {
            unfolding?()
            unfolding = LedgerAgentUnfold.run(self, content: stack, from: old, to: new, picture: new < old ? picture : nil)
        }
        LedgerAgentUnfold.resized(self, by: new - old, animated: animated)
    }

    // MARK: Building

    private func rebuild() {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        for block in LedgerAgentRound.blocks(steps) {
            switch block {
            case let .round(indices):
                stack.addArrangedSubview(round(indices))
            case let .text(index):
                stack.addArrangedSubview(reply(steps[index].text))
            }
        }
    }

    /// Text the model wrote between rounds, as a finished answer's.
    private func reply(_ text: String) -> UIView {
        let column = UIStackView()
        column.axis = .vertical
        column.spacing = 14
        guard let context else { return column }
        for segment in LedgerAgentReplyText.segments(text, ending: .finished) {
            if let block = LedgerAgentTextBlock.of(segment) {
                let view = LedgerAgentTextBlockView()
                view.show(block, context: context)
                column.addArrangedSubview(view)
            } else {
                let leaf = LedgerAgentLeafView()
                leaf.show(AnyView(LedgerAgentReplyBlock(segment: segment, onAsk: onAsk)), context: context)
                column.addArrangedSubview(leaf)
            }
        }
        return column
    }

    /// A round: its title, and its steps on a rail under it unless folded.
    private func round(_ indices: [Int]) -> UIView {
        let key = indices.first ?? 0
        let folds = display == .folded || display == .thoughtsFolded
        let collapsed = folds != toggledRounds.contains(key)
        let hasContent = indices.contains { index in
            guard steps.indices.contains(index) else { return false }
            let step = steps[index]
            return step.call != nil || step.redacted
                || !step.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let title = LedgerAgentRound.title(steps, indices)
        let column = UIStackView()
        column.axis = .vertical
        column.alignment = .fill

        let header = LedgerAgentTapRow { [weak self] in
            guard let self else { return }
            self.change { self.toggledRounds.formSymmetricDifference([key]) }
        }
        header.isEnabled = hasContent
        let label = UILabel()
        label.text = title
        label.font = LedgerAgentRowType.font(15)
        label.textColor = .secondaryLabel
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [label])
        line.axis = .horizontal
        line.spacing = 6
        line.alignment = .center
        // Folded, the round still says what it looked at: the glyphs of the
        // tools it used, overlapped.
        if collapsed && hasContent {
            let glyphs = UIStackView()
            glyphs.spacing = -4
            for symbol in symbols(indices) { glyphs.addArrangedSubview(LedgerAgentGlyphView(symbol: symbol, side: 15)) }
            if !glyphs.arrangedSubviews.isEmpty { line.addArrangedSubview(glyphs) }
        }
        line.addArrangedSubview(UIView())
        header.fill(with: line, minHeight: 28)
        header.isAccessibilityElement = true
        header.accessibilityLabel = title
        header.accessibilityValue = hasContent ? (collapsed ? "已收起" : "已展开") : nil
        header.accessibilityTraits = hasContent ? .button : .staticText
        header.accessibilityIdentifier = "ledger-agent-process"
        column.addArrangedSubview(header)

        guard hasContent, !collapsed else { return column }
        let rail = UIStackView()
        rail.axis = .vertical
        rail.alignment = .fill
        let items = shownItems(indices, key: key)
        for (position, item) in items.enumerated() {
            let content: UIView
            switch item {
            case let .step(index):
                if let call = steps[index].call {
                    content = toolRow(call, index: index)
                } else {
                    content = thoughtRow(steps[index], index: index)
                }
            case let .group(members):
                content = groupRow(members.compactMap { steps[$0].call }, key: members.first ?? 0)
            case let .earlier(count):
                content = earlierRow(count, key: key)
            }
            rail.addArrangedSubview(LedgerAgentRailItemView(content, first: position == 0, last: position == items.count - 1))
        }
        let padded = UIView()
        rail.translatesAutoresizingMaskIntoConstraints = false
        padded.addSubview(rail)
        NSLayoutConstraint.activate([
            rail.topAnchor.constraint(equalTo: padded.topAnchor, constant: 6),
            rail.leadingAnchor.constraint(equalTo: padded.leadingAnchor),
            rail.trailingAnchor.constraint(equalTo: padded.trailingAnchor),
            rail.bottomAnchor.constraint(equalTo: padded.bottomAnchor),
        ])
        column.addArrangedSubview(padded)
        return column
    }

    /// Runs of the same call merged (unless everything is to be shown), then
    /// only the latest few, the rest behind one row.
    private func shownItems(_ indices: [Int], key: Int) -> [LedgerAgentRailItem] {
        let full = display == .expanded
        let items = full ? indices.map(LedgerAgentRailItem.step) : LedgerAgentRailItem.merged(indices, steps: steps)
        let hidden = items.count - LedgerAgentRailItem.latest
        guard !full, !earlierShown.contains(key), hidden >= 2 else { return items }
        return [.earlier(hidden)] + items.suffix(LedgerAgentRailItem.latest)
    }

    /// The distinct glyphs of the round's tools, at most four, in order.
    private func symbols(_ indices: [Int]) -> [String] {
        var seen: [String] = []
        for index in indices {
            guard let symbol = steps[index].call?.symbol, !seen.contains(symbol) else { continue }
            seen.append(symbol)
            if seen.count == 4 { break }
        }
        return seen
    }

    // MARK: Rows

    private func earlierRow(_ count: Int, key: Int) -> UIView {
        let row = LedgerAgentTapRow { [weak self] in
            guard let self else { return }
            self.change { _ = self.earlierShown.insert(key) }
        }
        let node = UIImageView(image: LedgerAgentRowType.symbol("ellipsis", size: 9, weight: .bold))
        node.tintColor = .secondaryLabel
        node.contentMode = .center
        node.backgroundColor = .ledgerThemed(.page)
        let label = UILabel()
        label.text = String(localized: "前面还有 \(count) 步")
        label.font = LedgerAgentRowType.font(13)
        label.textColor = .secondaryLabel
        let chevron = UIImageView(image: LedgerAgentRowType.symbol("chevron.right", size: 9, weight: .semibold))
        chevron.tintColor = .secondaryLabel
        let words = UIStackView(arrangedSubviews: [label, chevron])
        words.spacing = 4
        words.alignment = .center
        let line = UIStackView(arrangedSubviews: [node, words, UIView()])
        line.spacing = LedgerAgentRail.gap
        line.alignment = .center
        NSLayoutConstraint.activate([
            node.widthAnchor.constraint(equalToConstant: LedgerAgentRail.node),
            node.heightAnchor.constraint(equalToConstant: LedgerAgentRail.line),
        ])
        row.fill(with: line, minHeight: LedgerAgentRail.line)
        row.isAccessibilityElement = true
        row.accessibilityLabel = label.text
        row.accessibilityTraits = .button
        row.accessibilityIdentifier = "ledger-agent-earlier-steps"
        return row
    }

    /// A thought: a hollow dot, the thought in small dim text. Folded (unless
    /// everything is shown), its first line, and a tap opens the rest.
    private func thoughtRow(_ step: LedgerAgentStepRecord, index: Int) -> UIView {
        let text = step.redacted ? String(localized: "（模型的思考内容已加密）")
            : step.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let row = UIStackView()
        row.alignment = .top
        row.spacing = LedgerAgentRail.gap
        row.addArrangedSubview(LedgerAgentRailDot())
        guard !text.isEmpty else { return row }
        let font = LedgerAgentRowType.font(13)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let body = LedgerAgentReplyTextView()
        body.attributedText = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: paragraph,
        ])
        guard display != .expanded else {
            body.accessibilityIdentifier = "ledger-agent-thinking"
            row.addArrangedSubview(body)
            return row
        }
        let open = openThoughts.contains(index)
        let tap = LedgerAgentTapRow { [weak self] in
            guard let self else { return }
            self.change { self.openThoughts.formSymmetricDifference([index]) }
        }
        body.isUserInteractionEnabled = false
        let clip = UIView()
        clip.clipsToBounds = true
        body.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(body)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: clip.topAnchor),
            body.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
        ])
        if open {
            body.bottomAnchor.constraint(equalTo: clip.bottomAnchor).isActive = true
        } else {
            clip.heightAnchor.constraint(equalToConstant: ceil(font.lineHeight * 3) / 3).isActive = true
        }
        let chevron = UIImageView(image: LedgerAgentRowType.symbol("chevron.down", size: 10, weight: .semibold))
        chevron.tintColor = .secondaryLabel
        chevron.contentMode = .center
        chevron.transform = open ? CGAffineTransform(rotationAngle: .pi) : .identity
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.heightAnchor.constraint(equalToConstant: 17).isActive = true
        let line = UIStackView(arrangedSubviews: [clip, chevron])
        line.spacing = 4
        line.alignment = .top
        tap.fill(with: line, insets: UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0))
        tap.isAccessibilityElement = true
        tap.accessibilityLabel = text
        tap.accessibilityHint = open ? "收起思考" : "展开思考"
        tap.accessibilityTraits = .button
        tap.accessibilityIdentifier = "ledger-agent-thinking"
        row.addArrangedSubview(tap)
        return row
    }

    /// A call: its glyph, what it did, what it was about, its state; a
    /// failure's first line at once; a tap opens its arguments and result.
    private func toolRow(_ call: LedgerAgentToolCall, index: Int) -> UIView {
        let details = LedgerAgentToolRow.hasDetails(call)
        let failed = call.isError && call.interrupted != true
        let open = openCalls.contains(index)
        let row = UIStackView()
        row.alignment = .top
        row.spacing = LedgerAgentRail.gap
        row.addArrangedSubview(LedgerAgentGlyphView(
            symbol: call.symbol, tint: failed ? .ledgerThemed(.expense) : .secondaryLabel,
            fill: failed ? UIColor.ledgerThemed(.expense).withAlphaComponent(0.14) : .ledgerThemed(.sunken),
            column: LedgerAgentRail.line))
        let column = UIStackView()
        column.axis = .vertical
        column.alignment = .fill

        let header = LedgerAgentTapRow { [weak self] in
            guard let self else { return }
            self.change { self.openCalls.formSymmetricDifference([index]) }
        }
        header.isEnabled = details
        let name = UILabel()
        name.text = call.label
        name.font = LedgerAgentRowType.font(13, .semibold)
        name.textColor = failed ? .ledgerThemed(.expense) : .label
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        name.setContentHuggingPriority(.required, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [name])
        line.spacing = 6
        line.alignment = .center
        if let about = LedgerAgentToolRow.about(call) {
            line.addArrangedSubview(Self.mono(about, size: 11, color: .secondaryLabel, breaks: .byTruncatingTail))
        }
        line.addArrangedSubview(UIView())
        if call.interrupted == true {
            line.addArrangedSubview(Self.mono(String(localized: "已停止"), size: 10.5, color: .secondaryLabel))
        } else if failed {
            let label = UILabel()
            label.text = String(localized: "失败")
            label.font = LedgerAgentRowType.font(11, .semibold)
            label.textColor = .ledgerThemed(.expense)
            line.addArrangedSubview(label)
        } else if let duration = LedgerAgentToolRow.duration(call) {
            line.addArrangedSubview(Self.mono(duration, size: 10.5, color: UIColor.secondaryLabel.withAlphaComponent(0.75)))
        }
        header.fill(with: line, minHeight: LedgerAgentRail.line)
        header.isAccessibilityElement = true
        header.accessibilityLabel = LedgerAgentToolRow.accessibilityLabel(call, isRunning: false)
        header.accessibilityValue = details ? (open ? "已展开" : "已收起") : nil
        header.accessibilityTraits = details ? .button : [.button, .notEnabled]
        header.accessibilityIdentifier = "ledger-agent-tools"
        column.addArrangedSubview(header)

        if failed, !(open && details), let error = LedgerAgentToolRow.nonEmpty(call.errorText) {
            let band = Self.band(UIColor.ledgerThemed(.expense).withAlphaComponent(0.08), radius: 7)
            let label = Self.mono(error, size: 10.5, color: .ledgerThemed(.expense), breaks: .byTruncatingTail)
            Self.pin(label, in: band, insets: UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8))
            column.addArrangedSubview(Self.padded(band, top: 5))
        }
        if details && open {
            let cards = UIStackView()
            cards.axis = .vertical
            cards.spacing = 6
            if let source = call.source ?? call.argumentsText {
                cards.addArrangedSubview(Self.card(call.source == nil ? String(localized: "参数") : String(localized: "查询"),
                                                   text: source, isError: false))
            }
            if let result = LedgerAgentToolRow.result(call) {
                cards.addArrangedSubview(Self.card(result.isError ? String(localized: "错误") : String(localized: "结果"),
                                                   text: result.text, isError: result.isError))
            }
            column.addArrangedSubview(Self.padded(cards, top: 5, bottom: 4))
        }
        row.addArrangedSubview(column)
        return row
    }

    /// A run of one call merged: 读取文件 × 5, the first one's subject and 等,
    /// their time together; opened, each call on its own line.
    private func groupRow(_ calls: [LedgerAgentToolCall], key: Int) -> UIView {
        guard let first = calls.first else { return UIView() }
        let open = openGroups.contains(key)
        let row = UIStackView()
        row.alignment = .top
        row.spacing = LedgerAgentRail.gap
        row.addArrangedSubview(LedgerAgentGlyphView(symbol: first.symbol, column: LedgerAgentRail.line))
        let column = UIStackView()
        column.axis = .vertical
        column.alignment = .fill
        let header = LedgerAgentTapRow { [weak self] in
            guard let self else { return }
            self.change { self.openGroups.formSymmetricDifference([key]) }
        }
        let name = UILabel()
        let title = NSMutableAttributedString(string: first.label, attributes: [
            .font: LedgerAgentRowType.font(13, .semibold), .foregroundColor: UIColor.label,
        ])
        title.append(NSAttributedString(string: " × \(calls.count)", attributes: [
            .font: LedgerAgentRowType.font(13), .foregroundColor: UIColor.secondaryLabel,
        ]))
        name.attributedText = title
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        name.setContentHuggingPriority(.required, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [name])
        line.spacing = 6
        line.alignment = .center
        if let about = first.detail {
            line.addArrangedSubview(Self.mono(String(localized: "\(about) 等"), size: 11, color: .secondaryLabel,
                                              breaks: .byTruncatingMiddle))
        }
        line.addArrangedSubview(UIView())
        if let total = LedgerAgentToolGroupRow.total(calls) {
            line.addArrangedSubview(Self.mono(total, size: 10.5, color: UIColor.secondaryLabel.withAlphaComponent(0.75)))
        }
        header.fill(with: line, minHeight: LedgerAgentRail.line)
        header.isAccessibilityElement = true
        header.accessibilityLabel = String(localized: "\(first.label)，\(calls.count) 次")
        header.accessibilityValue = open ? "已展开" : "已收起"
        header.accessibilityTraits = .button
        header.accessibilityIdentifier = "ledger-agent-tool-group"
        column.addArrangedSubview(header)
        if open {
            let lines = UIStackView()
            lines.axis = .vertical
            lines.spacing = 3
            for call in calls {
                let label = Self.mono(call.detail ?? call.label, size: 11, color: .secondaryLabel, breaks: .byTruncatingMiddle)
                let line = UIStackView(arrangedSubviews: [label, UIView()])
                line.spacing = 6
                if let time = LedgerAgentToolRow.duration(call) {
                    line.addArrangedSubview(Self.mono(time, size: 10.5, color: UIColor.secondaryLabel.withAlphaComponent(0.75)))
                }
                lines.addArrangedSubview(line)
            }
            column.addArrangedSubview(Self.padded(lines, top: 3, bottom: 4))
        }
        row.addArrangedSubview(column)
        return row
    }

    // MARK: Pieces

    private static func mono(_ text: String, size: CGFloat, color: UIColor,
                             breaks: NSLineBreakMode = .byTruncatingTail) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = LedgerAgentRowType.mono(size)
        label.textColor = color
        label.lineBreakMode = breaks
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    /// A card of a call's details: a small title, then the text, selectable.
    private static func card(_ title: String, text: String, isError: Bool) -> UIView {
        let band = band(isError ? UIColor.ledgerThemed(.expense).withAlphaComponent(0.08) : .ledgerThemed(.sunken), radius: 8)
        let heading = UILabel()
        heading.text = title
        heading.font = LedgerAgentRowType.font(10.5, .semibold)
        heading.textColor = .secondaryLabel
        let body = LedgerAgentReplyTextView()
        body.attributedText = NSAttributedString(string: text, attributes: [
            .font: LedgerAgentRowType.mono(11),
            .foregroundColor: isError ? UIColor.ledgerThemed(.expense) : .secondaryLabel,
        ])
        let column = UIStackView(arrangedSubviews: [heading, body])
        column.axis = .vertical
        column.spacing = 3
        pin(column, in: band, insets: UIEdgeInsets(top: 7, left: 9, bottom: 7, right: 9))
        return band
    }

    private static func band(_ color: UIColor, radius: CGFloat) -> UIView {
        let band = UIView()
        band.backgroundColor = color
        band.layer.cornerRadius = radius
        band.layer.cornerCurve = .continuous
        return band
    }

    private static func pin(_ view: UIView, in container: UIView, insets: UIEdgeInsets) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: insets.right),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: insets.bottom),
        ])
    }

    private static func padded(_ view: UIView, top: CGFloat, bottom: CGFloat = 0) -> UIView {
        let container = UIView()
        pin(view, in: container, insets: UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0))
        return container
    }
}

/// A row that answers a tap, dimming a little while pressed, holding one
/// view laid out with Auto Layout.
final class LedgerAgentTapRow: UIControl {
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        addAction(UIAction { [weak self] _ in self?.action() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    func fill(with view: UIView, minHeight: CGFloat = 0, insets: UIEdgeInsets = .zero) {
        view.isUserInteractionEnabled = false
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        let fits = heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: insets.top),
            view.centerYAnchor.constraint(equalTo: centerYAnchor, constant: (insets.top - insets.bottom) / 2),
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: insets.right),
            fits,
        ])
        let hug = heightAnchor.constraint(equalToConstant: 0)
        hug.priority = .defaultLow
        hug.isActive = true
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }
}

/// One row on a round's rail, 1pt above and below, and its piece of the
/// line: from its node's centre (the first row) or its top, to its node's
/// centre (the last row) or its bottom, behind the node.
final class LedgerAgentRailItemView: UIView {
    private let line = UIView()
    private let first: Bool
    private let last: Bool

    init(_ content: UIView, first: Bool, last: Bool) {
        self.first = first
        self.last = last
        super.init(frame: .zero)
        line.backgroundColor = .separator
        line.isHidden = first && last
        addSubview(line)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: 1),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let centre = 1 + LedgerAgentRail.line / 2
        let top: CGFloat = first ? centre : 0
        let bottom: CGFloat = last ? centre : bounds.height
        line.frame = CGRect(x: (LedgerAgentRail.node - 1) / 2, y: top, width: 1, height: max(0, bottom - top))
    }
}

/// A thought's node: a small hollow dot in the rail's column.
final class LedgerAgentRailDot: UIView {
    private let dot = UIView()

    init() {
        super.init(frame: .zero)
        dot.backgroundColor = .ledgerThemed(.page)
        dot.layer.cornerRadius = 3
        dot.layer.borderWidth = 1.2
        addSubview(dot)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: LedgerAgentRail.node),
            heightAnchor.constraint(equalToConstant: LedgerAgentRail.line),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.recolor() }
        recolor()
    }

    required init?(coder: NSCoder) { nil }

    private func recolor() {
        dot.layer.borderColor = UIColor.systemGray3.resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dot.frame = CGRect(x: (bounds.width - 6) / 2, y: (bounds.height - 6) / 2, width: 6, height: 6)
    }
}

/// A tool's glyph: its symbol in a small rounded square, in a ring of page
/// so the rail stops short of it. In the rail's column, `column` tall.
final class LedgerAgentGlyphView: UIView {
    init(symbol: String, side: CGFloat = LedgerAgentRail.node, tint: UIColor = .secondaryLabel,
         fill: UIColor = .ledgerThemed(.sunken), column: CGFloat? = nil) {
        super.init(frame: .zero)
        let ring = UIView()
        ring.backgroundColor = .ledgerThemed(.page)
        ring.layer.cornerRadius = side * 0.28 + 1.5
        ring.layer.cornerCurve = .continuous
        let square = UIView()
        square.backgroundColor = fill
        square.layer.cornerRadius = side * 0.28
        square.layer.cornerCurve = .continuous
        let image = UIImageView(image: LedgerAgentRowType.symbol(symbol, size: side * 0.53, weight: .semibold))
        image.tintColor = tint
        image.contentMode = .center
        for view in [ring, square, image] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: column ?? side),
            square.widthAnchor.constraint(equalToConstant: side),
            square.heightAnchor.constraint(equalToConstant: side),
            square.centerXAnchor.constraint(equalTo: centerXAnchor),
            square.centerYAnchor.constraint(equalTo: centerYAnchor),
            ring.widthAnchor.constraint(equalToConstant: side + 3),
            ring.heightAnchor.constraint(equalToConstant: side + 3),
            ring.centerXAnchor.constraint(equalTo: centerXAnchor),
            ring.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }
}
#endif
