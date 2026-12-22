#if os(iOS)
import SwiftUI
import UIKit

/// The steps behind an answer, drawn by UIKit: each round under its dim
/// title (`思考了 3 秒 · 读取了账本 2 次`), its thoughts and calls on a rail,
/// and the text the model wrote between rounds between them. What is open
/// (a round, a call, a run of calls, a thought, the earlier steps) is kept
/// from one update to the next; opening or closing one unfolds in place
/// (`LedgerAgentUnfold`).
///
/// `live`, it draws the running turn as it streams in: the last round is at
/// work (its title shimmers, a call under way spins), the reply is drawn in
/// place and its new text writes in, and new rows fade in. Each update keeps
/// every view whose step has not changed, so a frame of the stream redraws
/// the row being written, not the rounds and text already finished.
@MainActor
final class LedgerAgentStepsView: UIView {
    var live = false
    private let stack = UIStackView()
    private var steps: [LedgerAgentStepRecord] = []
    private var running: Set<Int> = []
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

    /// The views on screen, by the block's first step.
    private var rounds: [Int: LedgerAgentRoundParts] = [:]
    private var replies: [Int: LedgerAgentReplyParts] = [:]
    /// Each thought's writing-in, by its step, kept as its row is redrawn.
    private var thoughtReveals: [Int: LedgerAgentTextReveal] = [:]
    /// Each thought's text on screen, by its step: a thought being written
    /// takes its new text in place rather than as a new row every frame.
    private var thoughtTexts: [Int: (body: LedgerAgentReplyTextView, row: UIView?)] = [:]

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
        // Pilot 设置 › 显示 changed: rounds fold or open as it says.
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
        sync()
        LedgerAgentUnfold.resized(self, by: 0, animated: false)
    }

    /// Whether anything changed.
    @discardableResult
    func show(steps: [LedgerAgentStepRecord], running: Set<Int> = [], onAsk: @escaping (String) -> Void,
              context: LedgerAgentRowContext) -> Bool {
        self.onAsk = onAsk
        self.context = context
        guard steps != self.steps || running != self.running || stack.arrangedSubviews.isEmpty else { return false }
        self.steps = steps
        self.running = running
        sync()
        return true
    }

    // MARK: Changes

    /// The reader opened or closed something: it unfolds in place.
    /// The reader opened or closed something, before it is measured again.
    var onToggle: (() -> Void)?

    private func change(_ body: () -> Void) {
        context?.pause?.pause()
        onToggle?()
        let old = bounds.height
        let picture = snapshotView(afterScreenUpdates: false)
        body()
        sync()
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

    /// New rows and blocks of the running turn fade in; nothing moves.
    private var fades: Bool { live && window != nil && !UIAccessibility.isReduceMotionEnabled }

    private func fadeIn(_ view: UIView) {
        guard fades else { return }
        view.alpha = 0
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) { view.alpha = 1 }
    }

    // MARK: Building

    private func sync() {
        let blocks = LedgerAgentRound.blocks(steps, includesAnswer: live)
        var order: [UIView] = []
        var keptRounds: [Int: LedgerAgentRoundParts] = [:]
        var keptReplies: [Int: LedgerAgentReplyParts] = [:]
        for (position, block) in blocks.enumerated() {
            switch block {
            case let .round(indices):
                let fresh = rounds[block.id] == nil
                let parts = rounds[block.id] ?? LedgerAgentRoundParts()
                update(parts, indices: indices, isActive: live && position == blocks.count - 1)
                keptRounds[block.id] = parts
                order.append(parts.column)
                if fresh { fadeIn(parts.column) }
            case let .text(index):
                let fresh = replies[block.id] == nil
                let parts = replies[block.id] ?? LedgerAgentReplyParts()
                if let context {
                    parts.update(steps[index].text, streaming: live && index == steps.indices.last,
                                 reveals: live, onAsk: onAsk, context: context)
                }
                keptReplies[block.id] = parts
                order.append(parts.column)
                if fresh { fadeIn(parts.column) }
            }
        }
        rounds = keptRounds
        replies = keptReplies
        Self.arrange(stack, order)
        thoughtReveals = thoughtReveals.filter { steps.indices.contains($0.key) }
        thoughtTexts = thoughtTexts.filter { steps.indices.contains($0.key) }
    }

    /// A round: its title, and its steps on a rail under it unless folded.
    private func update(_ parts: LedgerAgentRoundParts, indices: [Int], isActive: Bool) {
        let key = indices.first ?? 0
        let folds = display == .folded || (display == .thoughtsFolded && !isActive)
        let collapsed = folds != toggledRounds.contains(key)
        let hasContent = indices.contains { index in
            guard steps.indices.contains(index) else { return false }
            let step = steps[index]
            return step.call != nil || step.redacted
                || !step.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let title = LedgerAgentRound.title(steps, indices, isActive: isActive,
                                           runningTool: isActive && indices.contains { running.contains($0) })
        parts.header.action = { [weak self] in
            guard let self else { return }
            self.change { self.toggledRounds.formSymmetricDifference([key]) }
        }
        parts.header.isEnabled = hasContent
        // `正在思考…` settling into `思考了 2 秒` crossfades.
        if parts.title.text != title {
            if parts.title.text != nil, fades {
                UIView.transition(with: parts.title, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                    parts.title.text = title
                }
            } else {
                parts.title.text = title
            }
        }
        parts.shimmer.shimmering = isActive
        // Folded, the round still says what it looked at: the glyphs of the
        // tools it used, overlapped.
        let symbols = collapsed && hasContent ? symbols(indices) : []
        if symbols != parts.symbols {
            parts.symbols = symbols
            for view in parts.glyphs.arrangedSubviews { view.removeFromSuperview() }
            for symbol in symbols { parts.glyphs.addArrangedSubview(LedgerAgentGlyphView(symbol: symbol, side: 15)) }
            parts.glyphs.isHidden = symbols.isEmpty
        }
        parts.header.accessibilityLabel = title
        parts.header.accessibilityValue = hasContent ? (collapsed ? "已收起" : "已展开") : nil
        parts.header.accessibilityTraits = hasContent ? .button : .staticText

        guard hasContent, !collapsed else {
            parts.railBox.removeFromSuperview()
            parts.items = [:]
            return
        }
        if parts.railBox.superview == nil { parts.column.addArrangedSubview(parts.railBox) }
        let items = shownItems(indices, key: key)
        var kept: [String: (LedgerAgentRailSignature, LedgerAgentRailItemView)] = [:]
        var order: [UIView] = []
        for (position, item) in items.enumerated() {
            let signature = signature(item, active: isActive && item == .step(indices.last ?? -1))
            let view: LedgerAgentRailItemView
            if let (old, existing) = parts.items[item.id], old == signature {
                view = existing
            } else if let (old, existing) = parts.items[item.id], case let .step(index) = item,
                      old.differsInThoughtOnly(from: signature), retext(index) {
                view = existing
            } else {
                view = LedgerAgentRailItemView(content(item, key: key, active: signature.active))
                // A row joining a round already on screen fades in.
                if parts.items[item.id] == nil, !parts.items.isEmpty { fadeIn(view) }
            }
            view.first = position == 0
            view.last = position == items.count - 1
            kept[item.id] = (signature, view)
            order.append(view)
        }
        parts.items = kept
        LedgerAgentStepsView.arrange(parts.rail, order)
    }

    /// Puts `order` in the stack, moving only the views that changed: the
    /// rows of a long round stay put, with their constraints, while the one
    /// being written is replaced on each frame of the stream.
    static func arrange(_ stack: UIStackView, _ order: [UIView]) {
        guard stack.arrangedSubviews != order else { return }
        let keep = Set(order.map(ObjectIdentifier.init))
        for view in stack.arrangedSubviews where !keep.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        for (position, view) in order.enumerated() {
            let shown = stack.arrangedSubviews
            guard position >= shown.count || shown[position] !== view else { continue }
            stack.insertArrangedSubview(view, at: position)
        }
    }

    /// A thought's new text set in its row as it stands, when the row has
    /// its text view.
    private func retext(_ index: Int) -> Bool {
        let step = steps[index]
        let text = step.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !step.redacted, !text.isEmpty, let shown = thoughtTexts[index] else { return false }
        let thought = Self.thought(shownThought(text, index: index))
        Self.write(thought, in: shown.body)
        shown.row?.accessibilityLabel = text
        if live, display == .expanded { thoughtReveals[index]?.attach(shown.body, original: thought) }
        return true
    }

    /// Puts `text` in a text view, adding only what is new when the view
    /// already holds the start of it: a thought being written grows on every
    /// frame, and setting all of it again laid all of it out again, where
    /// added text leaves the paragraphs before it laid out as they were.
    static func write(_ text: NSAttributedString, in view: UITextView) {
        let storage = view.textStorage
        let held = storage.length
        if held > 0, held < text.length,
           (text.string as NSString).range(of: storage.string, options: [.anchored, .literal]).location == 0 {
            storage.append(text.attributedSubstring(from: NSRange(location: held, length: text.length - held)))
        } else if storage.length != text.length || storage.string != text.string {
            view.attributedText = text
        }
    }

    /// What a thought's text view holds. A closed thought of the running
    /// turn shows only its latest line, so it gets only the end of the
    /// thought: a reasoning model writes thoughts of 20,000 characters, and
    /// laying out all of one on every frame it grew (to size the text view)
    /// kept the main thread busy and the phone hot through a long turn. The
    /// end starts at a paragraph, where lines break afresh, so the line shown
    /// is the one the whole text ends with.
    private func shownThought(_ text: String, index: Int) -> String {
        guard live, display != .expanded, !openThoughts.contains(index) else { return text }
        return Self.ending(of: text)
    }

    /// At most `limit` characters from the end of `text`, from the start of a
    /// paragraph when one begins within them. Without one, the cut moves in
    /// steps of half the limit, so between steps the text view only has text
    /// added at its end: a cut that moved with every character replaced all
    /// of its text on every frame. The limit is a few lines: the text view
    /// is laid out whole (twice, for its size and its baseline) on each
    /// frame it grows, and 600 characters of it there still came to a
    /// quarter of the main thread through a long turn.
    static func ending(of text: String, limit: Int = 160) -> String {
        let count = text.count
        guard count > limit else { return text }
        let step = limit / 2
        let cut = (count - limit + step - 1) / step * step
        let start = text.index(text.startIndex, offsetBy: cut)
        let tail = text[start...]
        if let newline = tail.firstIndex(where: \.isNewline), tail.index(after: newline) < tail.endIndex {
            return String(tail[tail.index(after: newline)...])
        }
        return String(tail)
    }

    private static func thought(_ text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        return NSAttributedString(string: text, attributes: [
            .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: paragraph,
        ])
    }

    /// What a rail row draws; a row whose signature is unchanged is kept.
    private func signature(_ item: LedgerAgentRailItem, active: Bool) -> LedgerAgentRailSignature {
        let members: [Int] = switch item {
        case let .step(index): [index]
        case let .group(members): members
        case .earlier: []
        }
        let key = members.first ?? -1
        let open = switch item {
        case .step: openCalls.contains(key) || openThoughts.contains(key)
        case .group: openGroups.contains(key)
        case .earlier: false
        }
        return LedgerAgentRailSignature(item: item, records: members.map { steps[$0] },
                                        running: members.map { running.contains($0) },
                                        open: open, active: active, display: display)
    }

    private func content(_ item: LedgerAgentRailItem, key: Int, active: Bool) -> UIView {
        switch item {
        case let .step(index):
            if let call = steps[index].call { return toolRow(call, index: index, isRunning: running.contains(index)) }
            return thoughtRow(steps[index], index: index, active: active)
        case let .group(members):
            return groupRow(members.compactMap { steps[$0].call }, key: members.first ?? 0,
                            isRunning: members.contains { running.contains($0) })
        case let .earlier(count):
            return earlierRow(count, key: key)
        }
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
        label.font = LedgerAgentRowType.font(LedgerType.note)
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
    private func thoughtRow(_ step: LedgerAgentStepRecord, index: Int, active: Bool) -> UIView {
        let text = step.redacted ? String(localized: "（模型的思考内容已加密）")
            : step.text.trimmingCharacters(in: .whitespacesAndNewlines)
        thoughtTexts[index] = nil
        let row = UIStackView()
        row.alignment = .top
        row.spacing = LedgerAgentRail.gap
        row.addArrangedSubview(LedgerAgentRailDot(active: active))
        guard !text.isEmpty else { return row }
        let font = LedgerAgentRowType.font(LedgerType.note)
        let body = LedgerAgentReplyTextView()
        body.attributedText = Self.thought(step.redacted ? text : shownThought(text, index: index))
        guard display != .expanded else {
            body.accessibilityIdentifier = "ledger-agent-thinking"
            row.addArrangedSubview(body)
            thoughtTexts[index] = (body, nil)
            // The live turn's thought writes in, a glyph at a time.
            if live {
                let reveal = thoughtReveals[index] ?? LedgerAgentTextReveal()
                thoughtReveals[index] = reveal
                reveal.attach(body)
            }
            return row
        }
        let open = openThoughts.contains(index)
        let tap = LedgerAgentTapRow { [weak self] in
            guard let self else { return }
            self.change { self.openThoughts.formSymmetricDifference([index]) }
        }
        body.isUserInteractionEnabled = false
        // Nothing here can be selected, and a selectable text view works out
        // its selection again whenever its text changes.
        body.isSelectable = false
        let clip = UIView()
        clip.clipsToBounds = true
        body.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
        ])
        if open {
            body.topAnchor.constraint(equalTo: clip.topAnchor).isActive = true
            body.bottomAnchor.constraint(equalTo: clip.bottomAnchor).isActive = true
        } else {
            clip.heightAnchor.constraint(equalToConstant: ceil(font.lineHeight * 3) / 3).isActive = true
            // While the model is still writing it, the clip keeps to its
            // latest line.
            if live {
                body.bottomAnchor.constraint(equalTo: clip.bottomAnchor).isActive = true
            } else {
                body.topAnchor.constraint(equalTo: clip.topAnchor).isActive = true
            }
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
        thoughtTexts[index] = (body, tap)
        return row
    }

    /// A call: its glyph, what it did, what it was about, its state; a
    /// failure's first line at once; a tap opens its arguments and result.
    private func toolRow(_ call: LedgerAgentToolCall, index: Int, isRunning: Bool) -> UIView {
        let details = !isRunning && LedgerAgentToolRow.hasDetails(call)
        let failed = call.isError && call.interrupted != true
        let open = openCalls.contains(index)
        let row = UIStackView()
        row.alignment = .top
        row.spacing = LedgerAgentRail.gap
        row.addArrangedSubview(LedgerAgentGlyphView(
            symbol: call.symbol, tint: failed ? .ledgerThemed(.expense) : isRunning ? .label : .secondaryLabel,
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
        name.font = LedgerAgentRowType.font(LedgerType.note, .semibold)
        name.textColor = failed ? .ledgerThemed(.expense) : .label
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        name.setContentHuggingPriority(.required, for: .horizontal)
        // A call under way shimmers like 正在思考, its name and what it is
        // about together.
        let words = UIStackView(arrangedSubviews: [name])
        words.spacing = 6
        words.alignment = .center
        if let about = LedgerAgentToolRow.about(call) {
            words.addArrangedSubview(Self.mono(about, size: LedgerType.note, color: .secondaryLabel, breaks: .byTruncatingTail))
        }
        let line = UIStackView(arrangedSubviews: [Self.shimmering(words, isRunning), UIView()])
        line.spacing = 6
        line.alignment = .center
        if isRunning {
            line.addArrangedSubview(Self.spinner())
        } else if call.interrupted == true {
            line.addArrangedSubview(Self.mono(String(localized: "已停止"), size: LedgerType.note, color: .secondaryLabel))
        } else if failed {
            let label = UILabel()
            label.text = String(localized: "失败")
            label.font = LedgerAgentRowType.font(LedgerType.note, .semibold)
            label.textColor = .ledgerThemed(.expense)
            line.addArrangedSubview(label)
        } else if let duration = LedgerAgentToolRow.duration(call) {
            line.addArrangedSubview(Self.mono(duration, size: LedgerType.note, color: UIColor.secondaryLabel.withAlphaComponent(0.75)))
        }
        header.fill(with: line, minHeight: LedgerAgentRail.line)
        header.isAccessibilityElement = true
        // Nothing to open (a call under way, or one with no details): dimmed
        // as a disabled button is.
        line.alpha = details ? 1 : 0.5
        header.accessibilityLabel = LedgerAgentToolRow.accessibilityLabel(call, isRunning: isRunning)
        header.accessibilityValue = details ? (open ? "已展开" : "已收起") : nil
        header.accessibilityTraits = details ? .button : [.button, .notEnabled]
        header.accessibilityIdentifier = "ledger-agent-tools"
        column.addArrangedSubview(header)

        if failed, !(open && details), let error = LedgerAgentToolRow.nonEmpty(call.errorText) {
            let band = Self.band(UIColor.ledgerThemed(.expense).withAlphaComponent(0.08), radius: 7)
            let label = Self.mono(error, size: LedgerType.note, color: .ledgerThemed(.expense), breaks: .byTruncatingTail)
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
    private func groupRow(_ calls: [LedgerAgentToolCall], key: Int, isRunning: Bool) -> UIView {
        guard let first = calls.first else { return UIView() }
        let open = openGroups.contains(key)
        let row = UIStackView()
        row.alignment = .top
        row.spacing = LedgerAgentRail.gap
        row.addArrangedSubview(LedgerAgentGlyphView(symbol: first.symbol, tint: isRunning ? .label : .secondaryLabel,
                                                    column: LedgerAgentRail.line))
        let column = UIStackView()
        column.axis = .vertical
        column.alignment = .fill
        let header = LedgerAgentTapRow { [weak self] in
            guard let self else { return }
            self.change { self.openGroups.formSymmetricDifference([key]) }
        }
        let name = UILabel()
        let title = NSMutableAttributedString(string: first.label, attributes: [
            .font: LedgerAgentRowType.font(LedgerType.note, .semibold), .foregroundColor: UIColor.label,
        ])
        title.append(NSAttributedString(string: " × \(calls.count)", attributes: [
            .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: UIColor.secondaryLabel,
        ]))
        name.attributedText = title
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        name.setContentHuggingPriority(.required, for: .horizontal)
        let words = UIStackView(arrangedSubviews: [name])
        words.spacing = 6
        words.alignment = .center
        if let about = first.detail {
            words.addArrangedSubview(Self.mono(String(localized: "\(about) 等"), size: LedgerType.note, color: .secondaryLabel,
                                               breaks: .byTruncatingMiddle))
        }
        let line = UIStackView(arrangedSubviews: [Self.shimmering(words, isRunning), UIView()])
        line.spacing = 6
        line.alignment = .center
        if isRunning {
            line.addArrangedSubview(Self.spinner())
        } else if let total = LedgerAgentToolGroupRow.total(calls) {
            line.addArrangedSubview(Self.mono(total, size: LedgerType.note, color: UIColor.secondaryLabel.withAlphaComponent(0.75)))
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
                let label = Self.mono(call.detail ?? call.label, size: LedgerType.note, color: .secondaryLabel, breaks: .byTruncatingMiddle)
                let line = UIStackView(arrangedSubviews: [label, UIView()])
                line.spacing = 6
                if let time = LedgerAgentToolRow.duration(call) {
                    line.addArrangedSubview(Self.mono(time, size: LedgerType.note, color: UIColor.secondaryLabel.withAlphaComponent(0.75)))
                }
                lines.addArrangedSubview(line)
            }
            column.addArrangedSubview(Self.padded(lines, top: 3, bottom: 4))
        }
        row.addArrangedSubview(column)
        return row
    }

    // MARK: Pieces

    private static func shimmering(_ view: UIView, _ active: Bool) -> UIView {
        let shimmer = LedgerAgentShimmerView(view)
        shimmer.shimmering = active
        return shimmer
    }

    /// A call under way: a small spinner in the quiet colour.
    private static func spinner() -> UIView {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = .secondaryLabel
        spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
        spinner.startAnimating()
        spinner.setContentHuggingPriority(.required, for: .horizontal)
        spinner.widthAnchor.constraint(equalToConstant: 14).isActive = true
        return spinner
    }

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
        heading.font = LedgerAgentRowType.font(LedgerType.note, .semibold)
        heading.textColor = .secondaryLabel
        let body = LedgerAgentReplyTextView()
        body.attributedText = NSAttributedString(string: text, attributes: [
            .font: LedgerAgentRowType.mono(LedgerType.note),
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
    var action: () -> Void

    init(action: @escaping () -> Void = {}) {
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
    var first = false { didSet { if first != oldValue { placeLine() } } }
    var last = false { didSet { if last != oldValue { placeLine() } } }

    init(_ content: UIView) {
        super.init(frame: .zero)
        line.backgroundColor = .separator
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
        placeLine()
    }

    private func placeLine() {
        line.isHidden = first && last
        let centre = 1 + LedgerAgentRail.line / 2
        let top: CGFloat = first ? centre : 0
        let bottom: CGFloat = last ? centre : bounds.height
        line.frame = CGRect(x: (LedgerAgentRail.node - 1) / 2, y: top, width: 1, height: max(0, bottom - top))
    }
}

/// A thought's node: a small hollow dot in the rail's column.
final class LedgerAgentRailDot: UIView {
    private let dot = UIView()
    /// Darker while the thought is being written.
    private let active: Bool

    init(active: Bool = false) {
        self.active = active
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
        dot.layer.borderColor = (active ? UIColor.label : .systemGray3).resolvedColor(with: traitCollection).cgColor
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
/// What a rail row draws: a row whose signature is unchanged is kept.
struct LedgerAgentRailSignature: Equatable {
    let item: LedgerAgentRailItem
    let records: [LedgerAgentStepRecord]
    let running: [Bool]
    let open: Bool
    /// A thought being written.
    let active: Bool
    let display: LedgerAgentStepsDisplay

    /// The same thought row, its text (or the time it took) changed.
    func differsInThoughtOnly(from other: Self) -> Bool {
        guard item == other.item, running == other.running, open == other.open, active == other.active,
              display == other.display, records.count == 1, other.records.count == 1 else { return false }
        let a = records[0], b = other.records[0]
        return a.kind == .thinking && b.kind == .thinking && a.call == nil && b.call == nil
            && !a.redacted && !b.redacted
    }
}

/// A round's views, kept from one update to the next.
@MainActor
final class LedgerAgentRoundParts {
    let column = UIStackView()
    let header = LedgerAgentTapRow()
    let title = UILabel()
    let shimmer: LedgerAgentShimmerView
    let glyphs = UIStackView()
    var symbols: [String] = []
    let rail = UIStackView()
    let railBox = UIView()
    var items: [String: (LedgerAgentRailSignature, LedgerAgentRailItemView)] = [:]

    init() {
        column.axis = .vertical
        column.alignment = .fill
        title.font = LedgerAgentRowType.font(LedgerType.body)
        title.textColor = .secondaryLabel
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        shimmer = LedgerAgentShimmerView(title)
        shimmer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        glyphs.spacing = -4
        glyphs.isHidden = true
        let line = UIStackView(arrangedSubviews: [shimmer, glyphs, UIView()])
        line.axis = .horizontal
        line.spacing = 6
        line.alignment = .center
        header.fill(with: line, minHeight: 28)
        header.isAccessibilityElement = true
        header.accessibilityIdentifier = "ledger-agent-process"
        column.addArrangedSubview(header)
        rail.axis = .vertical
        rail.alignment = .fill
        rail.translatesAutoresizingMaskIntoConstraints = false
        railBox.addSubview(rail)
        NSLayoutConstraint.activate([
            rail.topAnchor.constraint(equalTo: railBox.topAnchor, constant: 6),
            rail.leadingAnchor.constraint(equalTo: railBox.leadingAnchor),
            rail.trailingAnchor.constraint(equalTo: railBox.trailingAnchor),
            rail.bottomAnchor.constraint(equalTo: railBox.bottomAnchor),
        ])
    }
}

/// Text the model wrote between rounds, or the live turn's reply: its
/// blocks, each kept while it is unchanged, so a paragraph already written
/// is left alone while the next one streams in.
@MainActor
final class LedgerAgentReplyParts {
    let column = UIStackView()
    private var segments: [LedgerAgentReplyText.Segment] = []
    private var views: [UIView] = []
    private var reveals: [Int: LedgerAgentTextReveal] = [:]

    init() {
        column.axis = .vertical
        column.spacing = 14
        column.alignment = .fill
    }

    func update(_ text: String, streaming: Bool, reveals revealing: Bool, onAsk: @escaping (String) -> Void,
                context: LedgerAgentRowContext) {
        let next = Self.shown(LedgerAgentReplyText.segments(text, ending: streaming ? .streaming : .finished),
                              of: text, streaming: streaming)
        for (offset, segment) in next.enumerated() {
            if offset < segments.count, segments[offset] == segment { continue }
            let old = offset < views.count ? views[offset] : nil
            let view: UIView
            if let block = LedgerAgentTextBlock.of(segment) {
                let blockView = old as? LedgerAgentTextBlockView ?? LedgerAgentTextBlockView()
                blockView.show(block, context: context)
                view = blockView
                if revealing {
                    let reveal = reveals[offset] ?? LedgerAgentTextReveal()
                    reveals[offset] = reveal
                    reveal.attach(blockView, original: blockView.prose)
                }
            } else {
                let leaf = old as? LedgerAgentLeafView ?? LedgerAgentLeafView()
                leaf.show(AnyView(LedgerAgentReplyBlock(segment: segment, revealsNewText: revealing, onAsk: onAsk)),
                          context: context)
                view = leaf
            }
            if let old, old !== view {
                old.removeFromSuperview()
                column.insertArrangedSubview(view, at: offset)
                views[offset] = view
            } else if old == nil {
                column.addArrangedSubview(view)
                views.append(view)
            }
        }
        while views.count > next.count { views.removeLast().removeFromSuperview() }
        reveals = reveals.filter { $0.key < next.count }
        segments = next
    }

    /// The segments drawn: a table being written leaves out the row still
    /// on its line, so it is built again once a row, not each character.
    static func shown(_ segments: [LedgerAgentReplyText.Segment], of text: String,
                      streaming: Bool) -> [LedgerAgentReplyText.Segment] {
        guard streaming, !text.hasSuffix("\n"), case let .table(header, rows)? = segments.last, !rows.isEmpty else {
            return segments
        }
        var shown = segments
        shown[shown.count - 1] = .table(header: header, rows: Array(rows.dropLast()))
        return shown
    }
}

/// New text writing in, a glyph at a time, as `LedgerAgentRevealText` draws
/// it in SwiftUI: each character of the text views under a block is drawn
/// at the share of the reveal it has been on screen
/// (`LedgerAgentRevealStore`). Only the colours of the newest characters
/// change, so nothing lays out again. Off under Reduce Motion and in UI test
/// runs, where text simply shows.
@MainActor
final class LedgerAgentTextReveal {
    private let store = LedgerAgentRevealStore()
    private var texts: [(view: UITextView, original: NSAttributedString, count: Int)] = []
    /// Where each view's faded characters began last frame (UTF-16).
    private var touched: [ObjectIdentifier: Int] = [:]
    private var link: CADisplayLink?

    static var allowed: Bool { LedgerMotion.allowsAmbientMotion && !UIAccessibility.isReduceMotionEnabled }

    /// `original` is the text of a single text view as set, without the
    /// fading the reveal gives it: text added to a view that is fading keeps
    /// that fading in its attributes.
    func attach(_ root: UIView, original: NSAttributedString? = nil) {
        guard Self.allowed else { return }
        let views = Self.textViews(in: root)
        texts = views.map { view in
            let text = views.count == 1 ? original ?? view.attributedText : view.attributedText
            let shown = text ?? NSAttributedString()
            return (view, shown, shown.string.count)
        }
        // Text added to a view keeps the fading it had: what faded there
        // last frame is restored from where it began.
        let kept = Set(views.map(ObjectIdentifier.init))
        touched = touched.filter { kept.contains($0.key) }
        let now = Date.timeIntervalSinceReferenceDate
        store.note(texts.map(\.original.string).joined(), now: now)
        apply(now: now)
        if link == nil, !store.isSettled(now: now) {
            let link = CADisplayLink(target: LedgerAgentWeakTarget(self), selector: #selector(LedgerAgentWeakTarget.tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    deinit { MainActor.assumeIsolated { link?.invalidate() } }

    fileprivate func tick() {
        let now = Date.timeIntervalSinceReferenceDate
        apply(now: now)
        if store.isSettled(now: now) {
            link?.invalidate()
            link = nil
        }
    }

    private static func textViews(in view: UIView) -> [UITextView] {
        if let text = view as? LedgerAgentReplyTextView { return [text] }
        return view.subviews.flatMap(textViews(in:))
    }

    private func apply(now: TimeInterval) {
        let counts = texts.map(\.count)
        let appeared = store.appearances(glyphs: counts.reduce(0, +), now: now)
        func opacity(_ index: Int) -> Double {
            index < appeared.count ? LedgerAgentRevealStore.opacity(appeared: appeared[index], now: now) : 1
        }
        var base = 0
        for (position, (view, original, _)) in texts.enumerated() {
            defer { base += counts[position] }
            let string = original.string
            // Times grow along the text: the faded characters are its end.
            var start = string.endIndex
            var count = counts[position]
            var fades: [(Range<String.Index>, Double)] = []
            while start > string.startIndex {
                let alpha = opacity(base + count - 1)
                guard alpha < 1 else { break }
                let previous = string.index(before: start)
                fades.append((previous..<start, alpha))
                start = previous
                count -= 1
            }
            let id = ObjectIdentifier(view)
            let from = NSRange(start..<string.endIndex, in: string).location
            let was = touched[id] ?? from
            guard was < string.utf16.count || !fades.isEmpty else { continue }
            let storage = view.textStorage
            guard storage.length == original.length else { continue }
            storage.beginEditing()
            // What faded last frame and is whole now takes its colour back.
            let restore = NSRange(location: min(was, from), length: original.length - min(was, from))
            original.enumerateAttribute(.foregroundColor, in: restore) { value, range, _ in
                if let value { storage.addAttribute(.foregroundColor, value: value, range: range) }
            }
            for (range, alpha) in fades {
                let nsRange = NSRange(range, in: string)
                let color = original.attribute(.foregroundColor, at: nsRange.location, effectiveRange: nil) as? UIColor ?? .label
                let resolved = color.resolvedColor(with: view.traitCollection)
                storage.addAttribute(.foregroundColor, value: resolved.withAlphaComponent(resolved.cgColor.alpha * alpha),
                                     range: nsRange)
            }
            storage.endEditing()
            touched[id] = fades.isEmpty ? string.utf16.count : from
        }
    }
}

/// A display link's target that does not keep its owner alive.
private final class LedgerAgentWeakTarget: NSObject {
    private weak var reveal: LedgerAgentTextReveal?
    init(_ reveal: LedgerAgentTextReveal) { self.reveal = reveal }
    @MainActor @objc func tick() { reveal?.tick() }
}

/// A band of light sweeping across a line whose work is under way, as
/// FlowDown's thinking title does: the line rests a little dimmed and the
/// band brightens it as it passes, sized to the line. Every shimmer
/// keeps one clock, so a line drawn again carries on where it was. Off under
/// Reduce Motion and in UI test runs.
final class LedgerAgentShimmerView: UIView {
    private static let period: CFTimeInterval = 1.6
    private var band: CAGradientLayer?
    private var sweptWidth: CGFloat = -1

    var shimmering = false {
        didSet { if shimmering != oldValue { refresh() } }
    }

    init(_ content: UIView) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sweptWidth = -1
        setNeedsLayout()
    }

    private func refresh() {
        guard shimmering, LedgerMotion.allowsAmbientMotion, !UIAccessibility.isReduceMotionEnabled else {
            layer.mask = nil
            band = nil
            return
        }
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.withAlphaComponent(0.5).cgColor
        let band = CAGradientLayer()
        band.colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.cgColor,
                       UIColor.black.withAlphaComponent(0).cgColor]
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        mask.addSublayer(band)
        layer.mask = mask
        self.band = band
        sweptWidth = -1
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let band, let mask = layer.mask else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = bounds
        let width = max(bounds.width * 0.45, 48)
        band.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        band.position = CGPoint(x: -width / 2, y: bounds.height / 2)
        CATransaction.commit()
        guard bounds.width != sweptWidth, window != nil else { return }
        sweptWidth = bounds.width
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -width / 2
        sweep.toValue = bounds.width + width / 2
        sweep.duration = Self.period
        sweep.repeatCount = .infinity
        sweep.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: Self.period)
        band.add(sweep, forKey: "sweep")
    }
}
#endif
