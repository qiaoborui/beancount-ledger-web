#if os(iOS)
import UIKit

// What an answer carries under its text, drawn by UIKit: the write it made
// (with 撤销), the App settings it changed, 已更新记忆, 核对并写入账本, the
// choices it asks between, and the tool calls of a reply from an older build.
// Each is a block of `LedgerAgentAnswerRow`, sized by Auto Layout; one that
// opens or closes unfolds in place (`LedgerAgentUnfold`).

/// A block of a reply that UIKit draws, kept from one update to the next
/// while its type stays the same.
struct LedgerAgentNativeBlock {
    let type: UIView.Type
    let make: () -> UIView
    let update: (UIView, LedgerAgentRowContext) -> Void

    init<View: UIView>(_ make: @escaping () -> View, update: @escaping (View, LedgerAgentRowContext) -> Void) {
        type = View.self
        self.make = make
        self.update = { view, context in
            if let view = view as? View { update(view, context) }
        }
    }
}

// MARK: - Shared pieces

@MainActor
private enum LedgerAgentExtras {
    static func label(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor,
                      lines: Int = 0) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = LedgerAgentRowType.font(size, weight)
        label.textColor = color
        label.numberOfLines = lines
        return label
    }

    /// A symbol and a line of text, as SwiftUI's `Label` sets them.
    static func iconLabel(_ symbol: String, _ text: String, size: CGFloat, color: UIColor) -> UIStackView {
        let icon = UIImageView(image: LedgerAgentRowType.symbol(symbol, size: size))
        icon.tintColor = color
        icon.contentMode = .center
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [icon, label(text, size: size, color: color)])
        line.spacing = 8
        line.alignment = .center
        return line
    }

    /// The quiet 撤销 of a write or a settings change: grey text ending on
    /// the row's edge, 44pt tall, a spinner while it runs.
    static func undoButton(undoing: Bool, enabled: Bool, size: CGFloat = LedgerType.body, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 0)
        configuration.baseForegroundColor = .ledgerThemed(.secondary)
        configuration.background.backgroundColorTransformer = UIConfigurationColorTransformer { _ in .clear }
        if undoing {
            configuration.showsActivityIndicator = true
        } else {
            configuration.attributedTitle = AttributedString(String(localized: "撤销"), attributes: AttributeContainer([
                .font: LedgerAgentRowType.font(size, size == LedgerType.body ? .medium : .regular), .foregroundColor: UIColor.ledgerThemed(.secondary),
            ]))
        }
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = String(localized: "撤销")
        button.isEnabled = enabled
        button.configurationUpdateHandler = { $0.alpha = !$0.isEnabled ? 0.38 : $0.isHighlighted ? 0.75 : 1 }
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    static func chevron(open: Bool, color: UIColor) -> UIImageView {
        let chevron = UIImageView(image: LedgerAgentRowType.symbol("chevron.down", size: 10, weight: .semibold))
        chevron.tintColor = color
        chevron.transform = open ? CGAffineTransform(rotationAngle: .pi) : .identity
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        return chevron
    }

    static func rule(on view: UIView, top: Bool) {
        let rule = UIView()
        rule.backgroundColor = .separator
        rule.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rule)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant: 0.5),
            top ? rule.topAnchor.constraint(equalTo: view.topAnchor) : rule.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    static func clear(_ stack: UIStackView) {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
    }
}

/// A piece that opens and closes: rebuilt, then unfolded from its old height
/// to its new one.
@MainActor
private final class LedgerAgentUnfolding {
    private var stop: (() -> Void)?

    func change(_ view: UIView, content: UIView, context: LedgerAgentRowContext?, _ body: () -> Void) {
        context?.pause?.pause()
        let old = view.bounds.height
        let picture = view.snapshotView(afterScreenUpdates: false)
        body()
        let new = view.systemLayoutSizeFitting(CGSize(width: view.bounds.width, height: 0),
                                               withHorizontalFittingPriority: .required,
                                               verticalFittingPriority: .fittingSizeLevel).height
        let animated = view.window != nil && old > 0 && LedgerAgentUnfold.animates
        if animated {
            stop?()
            stop = LedgerAgentUnfold.run(view, content: content, from: old, to: new, picture: new < old ? picture : nil)
        }
        LedgerAgentUnfold.resized(view, by: new - old, animated: animated)
    }
}

// MARK: - 核对并写入账本

/// The capsule under a reply with a Beancount draft: the main action while
/// that draft is what comes next, grey once it is behind.
@MainActor
final class LedgerAgentRecordButton: UIView {
    var action: () -> Void = {}

    var isPrimary = false {
        didSet { if isPrimary != oldValue { build() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    private func build() {
        for view in subviews { view.removeFromSuperview() }
        let button = LedgerAgentCapsuleButton(String(localized: "核对并写入账本"), variant: isPrimary ? .primary : .outline) { [weak self] in
            self?.action()
        }
        button.accessibilityIdentifier = "ledger-agent-record"
        LedgerAgentCards.pin(button, in: self, insets: .zero)
    }

    required init?(coder: NSCoder) { nil }
}

// MARK: - 已更新记忆

/// The line under a reply whose turn changed memory: it opens the memory.
@MainActor
final class LedgerAgentMemoryLine: UIView {
    var action: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        let row = LedgerAgentTapRow { [weak self] in self?.action() }
        row.fill(with: LedgerAgentExtras.iconLabel("brain", String(localized: "已更新记忆"), size: LedgerType.note, color: .secondaryLabel),
                 minHeight: 32)
        row.isAccessibilityElement = true
        row.accessibilityLabel = String(localized: "已更新记忆")
        row.accessibilityHint = String(localized: "查看和编辑记忆")
        row.accessibilityTraits = .button
        row.accessibilityIdentifier = "ledger-agent-memory-updated"
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }
}

// MARK: - Settings changed

struct LedgerAgentSettingsChangeContent: Equatable {
    let change: LedgerAgentAppSettingsChange
    let undoing: Bool
    let canUndo: Bool
    let undoFailure: String?
}

/// The record under an answer that changed the App's own settings, with the
/// way back. It reads like the write card beside it: both are things the
/// assistant did outside the conversation.
@MainActor
final class LedgerAgentSettingsChangeLine: UIView {
    private let column = UIStackView()
    private var content: LedgerAgentSettingsChangeContent?
    private var onUndo: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "ledger-agent-settings-changed"
        column.axis = .vertical
        column.spacing = 4
        column.alignment = .fill
        LedgerAgentCards.pin(column, in: self, insets: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: LedgerAgentSettingsChangeContent, onUndo: @escaping () -> Void) {
        self.onUndo = onUndo
        guard content != self.content else { return }
        self.content = content
        LedgerAgentExtras.clear(column)
        let change = content.change
        if change.undoneAt != nil {
            let line = LedgerAgentExtras.iconLabel("arrow.uturn.backward", String(localized: "已撤销设置改动 · \(change.titles)"),
                                               size: LedgerType.note, color: .ledgerThemed(.meta))
            line.alignment = .firstBaseline
            (line.arrangedSubviews.last as? UILabel)?.numberOfLines = 0
            column.addArrangedSubview(line)
        } else {
            let label = LedgerAgentExtras.iconLabel("slider.horizontal.3", String(localized: "已更改设置：\(change.titles)"),
                                                    size: LedgerType.note, color: .ledgerThemed(.meta))
            (label.arrangedSubviews.last as? UILabel)?.numberOfLines = 0
            let undo = LedgerAgentExtras.undoButton(undoing: content.undoing, enabled: content.canUndo,
                                                    size: LedgerType.note) { [weak self] in self?.onUndo() }
            undo.accessibilityIdentifier = "ledger-agent-undo-settings"
            // The line as wide as its text, 撤销 at the end.
            let row = UIView()
            for view in [label, undo] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(view)
            }
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                label.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
                undo.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
                undo.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                undo.topAnchor.constraint(equalTo: row.topAnchor),
                undo.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                row.bottomAnchor.constraint(greaterThanOrEqualTo: label.bottomAnchor),
            ])
            column.addArrangedSubview(row)
        }
        if let failure = content.undoFailure {
            let text = LedgerAgentReplyTextView()
            text.attributedText = NSAttributedString(string: failure, attributes: [
                .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.expense),
            ])
            column.addArrangedSubview(text)
        }
    }
}

// MARK: - Choices

/// The options of an `ask_user` card, as rows of one card with hairlines
/// between them, and how else to answer under it. One tap answers a single choice;
/// several choices are ticked, then sent together.
@MainActor
final class LedgerAgentChoicesCard: UIView {
    private let column = UIStackView()
    private let options = UIStackView()
    private let card = UIView()
    private var ask: LedgerAgentAsk?
    private var picked: Set<String> = []
    private var onAnswer: (String) -> Void = { _ in }

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = .ledgerThemed(.sunken)
        card.layer.cornerRadius = LedgerRound.card
        card.layer.cornerCurve = .continuous
        accessibilityIdentifier = "ledger-agent-ask"
        options.axis = .vertical
        options.alignment = .fill
        LedgerAgentCards.pin(options, in: card, insets: UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16))
        column.axis = .vertical
        column.spacing = LedgerSpace.medium
        column.alignment = .fill
        LedgerAgentCards.pin(column, in: self, insets: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ ask: LedgerAgentAsk, onAnswer: @escaping (String) -> Void) {
        self.onAnswer = onAnswer
        guard ask != self.ask else { return }
        self.ask = ask
        picked = []
        rebuild()
    }

    private func rebuild() {
        guard let ask else { return }
        LedgerAgentExtras.clear(column)
        LedgerAgentExtras.clear(options)
        for (index, option) in ask.options.enumerated() {
            let row = optionRow(option, multiple: ask.allowsMultiple)
            if index > 0 { LedgerAgentExtras.rule(on: row, top: true) }
            options.addArrangedSubview(row)
        }
        column.addArrangedSubview(card)
        let hint = LedgerAgentExtras.label(ask.allowsMultiple ? String(localized: "可多选；也可以直接在下面输入")
                                               : String(localized: "也可以直接在下面输入"),
                                           size: LedgerType.note, color: .ledgerThemed(.meta))
        let footer = UIStackView(arrangedSubviews: [hint, UIView()])
        footer.spacing = 10
        footer.alignment = .center
        if ask.allowsMultiple {
            let send = LedgerAgentCapsuleButton(String(localized: "发送"), variant: .primary) { [weak self] in
                guard let self, let ask = self.ask else { return }
                self.onAnswer(ask.answer(self.picked))
            }
            send.isEnabled = !picked.isEmpty
            send.setContentHuggingPriority(.required, for: .horizontal)
            send.setContentCompressionResistancePriority(.required, for: .horizontal)
            footer.addArrangedSubview(send)
        }
        column.addArrangedSubview(footer)
    }

    private func optionRow(_ option: String, multiple: Bool) -> UIView {
        let on = picked.contains(option)
        let row = LedgerAgentTapRow { [weak self] in
            guard let self else { return }
            if multiple {
                self.picked.formSymmetricDifference([option])
                self.rebuild()
            } else {
                self.onAnswer(option)
            }
        }
        let text = LedgerAgentExtras.label(option, size: LedgerType.body, color: .ledgerThemed(.ink))
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let line = UIStackView()
        line.spacing = 10
        line.alignment = .center
        if multiple { line.addArrangedSubview(LedgerAgentTick(on: on)) }
        line.addArrangedSubview(LedgerAgentCards.padded(text, UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)))
        let spacer = UIView()
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 2).isActive = true
        line.addArrangedSubview(spacer)
        if !multiple {
            let arrow = UIImageView(image: LedgerAgentRowType.symbol("arrow.up", size: 12, weight: .semibold))
            arrow.tintColor = .ledgerThemed(.edge)
            arrow.setContentHuggingPriority(.required, for: .horizontal)
            line.addArrangedSubview(arrow)
        }
        row.fill(with: line, minHeight: 48)
        row.isAccessibilityElement = true
        row.accessibilityLabel = option
        row.accessibilityTraits = multiple && on ? [.button, .selected] : .button
        row.accessibilityIdentifier = "ledger-agent-choice"
        return row
    }
}

// MARK: - What Pilot can do

/// The tiles under the greeting on a new ledger, two to a row (one at the
/// accessibility text sizes): a symbol, what it is, and a few words on it. A
/// tap asks for it.
@MainActor
final class LedgerAgentAbilityTiles: UIView {
    private let column = UIStackView()
    private var tiles: [LedgerAgentAsk.Tile] = []
    private var prompts: [String] = []
    private var onAsk: (String) -> Void = { _ in }

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "ledger-agent-abilities"
        column.axis = .vertical
        column.spacing = LedgerSpace.small
        LedgerAgentCards.pin(column, in: self, insets: .zero)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: LedgerAgentAbilityTiles, _) in view.rebuild() }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ tiles: [LedgerAgentAsk.Tile], prompts: [String], onAsk: @escaping (String) -> Void) {
        self.onAsk = onAsk
        guard tiles != self.tiles || prompts != self.prompts else { return }
        self.tiles = tiles
        self.prompts = prompts
        rebuild()
    }

    private func rebuild() {
        LedgerAgentExtras.clear(column)
        let views = zip(tiles, prompts).map { tile($0, prompt: $1) }
        let across = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 1 : 2
        for start in stride(from: 0, to: views.count, by: across) {
            var line = Array(views[start..<min(start + across, views.count)])
            while line.count < across { line.append(UIView()) }
            let row = UIStackView(arrangedSubviews: line)
            row.spacing = LedgerSpace.small
            row.distribution = .fillEqually
            column.addArrangedSubview(row)
        }
    }

    private func tile(_ tile: LedgerAgentAsk.Tile, prompt: String) -> UIView {
        let icon = UIImageView(image: LedgerAgentRowType.symbol(tile.symbol, size: 17, weight: .medium))
        icon.tintColor = .ledgerThemed(.ink)
        icon.contentMode = .center
        icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let text = UIStackView(arrangedSubviews: [
            icon,
            LedgerAgentExtras.label(tile.title, size: LedgerType.body, weight: .medium, color: .ledgerThemed(.ink)),
            LedgerAgentExtras.label(tile.detail, size: LedgerType.note, color: .ledgerThemed(.meta)),
        ])
        text.axis = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setCustomSpacing(10, after: icon)
        let view = LedgerAgentTapRow { [weak self] in self?.onAsk(prompt) }
        view.backgroundColor = .ledgerThemed(.sunken)
        view.layer.cornerRadius = LedgerRound.card
        view.layer.cornerCurve = .continuous
        view.fill(with: text, insets: UIEdgeInsets(top: 14, left: 16, bottom: 14, right: 12))
        view.isAccessibilityElement = true
        view.accessibilityLabel = tile.title
        view.accessibilityValue = tile.detail
        view.accessibilityHint = prompt
        view.accessibilityTraits = .button
        view.accessibilityIdentifier = "ledger-agent-ability"
        return view
    }
}

/// A round check for a multiple choice.
@MainActor
final class LedgerAgentTick: UIView {
    init(on: Bool, ground: LedgerThemeToken = .ink, mark: LedgerThemeToken = .page) {
        super.init(frame: .zero)
        layer.cornerRadius = 10
        layer.borderWidth = 1.5
        let stroke = on ? UIColor.ledgerThemed(.ink) : UIColor.ledgerThemed(.edge)
        layer.borderColor = stroke.resolvedColor(with: traitCollection).cgColor
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: UIView, _) in
            view.layer.borderColor = stroke.resolvedColor(with: view.traitCollection).cgColor
        }
        backgroundColor = on ? .ledgerThemed(ground) : .clear
        if on {
            let check = UIImageView(image: LedgerAgentRowType.symbol("checkmark", size: 10, weight: .bold))
            check.tintColor = .ledgerThemed(mark)
            check.translatesAutoresizingMaskIntoConstraints = false
            addSubview(check)
            NSLayoutConstraint.activate([
                check.centerXAnchor.constraint(equalTo: centerXAnchor),
                check.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 20), heightAnchor.constraint(equalToConstant: 20)])
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { nil }
}

// MARK: - Tool calls of older replies

/// The reads behind a reply from an older build, which saved only its tool
/// calls: a capsule naming them that opens the list.
@MainActor
final class LedgerAgentLegacyToolsView: UIView {
    private let column = UIStackView()
    private var calls: [LedgerAgentToolCall] = []
    private var open = false
    private var context: LedgerAgentRowContext?
    private let unfolding = LedgerAgentUnfolding()

    override init(frame: CGRect) {
        super.init(frame: frame)
        column.axis = .vertical
        column.alignment = .leading
        LedgerAgentCards.pin(column, in: self, insets: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ calls: [LedgerAgentToolCall], context: LedgerAgentRowContext) {
        self.context = context
        guard calls != self.calls else { return }
        self.calls = calls
        rebuild()
    }

    private func rebuild() {
        LedgerAgentExtras.clear(column)
        let capsule = UIStackView(arrangedSubviews: [
            LedgerAgentExtras.label(LedgerAgentProcess.toolSummary(calls), size: LedgerType.note, color: .secondaryLabel, lines: 1),
            LedgerAgentExtras.chevron(open: open, color: .systemGray3),
        ])
        capsule.spacing = 6
        capsule.alignment = .center
        let pill = UIView()
        pill.backgroundColor = .ledgerThemed(.sunken)
        pill.layer.cornerRadius = 15
        pill.layer.cornerCurve = .continuous
        LedgerAgentCards.pin(capsule, in: pill, insets: UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12))
        pill.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        let button = LedgerAgentTapRow { [weak self] in
            guard let self else { return }
            self.unfolding.change(self, content: self.column, context: self.context) {
                self.open.toggle()
                self.rebuild()
            }
        }
        button.fill(with: pill, minHeight: 44)
        button.isAccessibilityElement = true
        button.accessibilityLabel = LedgerAgentProcess.toolSummary(calls)
        button.accessibilityValue = open ? "已展开" : "已收起"
        button.accessibilityTraits = .button
        column.addArrangedSubview(button)
        guard open else { return }

        let well = UIView()
        well.backgroundColor = .ledgerThemed(.sunken)
        well.layer.cornerRadius = LedgerRound.inset
        well.layer.cornerCurve = .continuous
        let rows = UIStackView()
        rows.axis = .vertical
        for call in calls {
            let title = LedgerAgentExtras.label(call.title, size: LedgerType.note, color: .secondaryLabel, lines: 2)
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let name = UILabel()
            name.text = call.isError ? String(localized: "失败") : call.name
            name.font = LedgerAgentRowType.mono(LedgerType.note)
            name.textColor = call.isError ? .ledgerThemed(.expense) : .secondaryLabel
            name.setContentHuggingPriority(.required, for: .horizontal)
            name.setContentCompressionResistancePriority(.required, for: .horizontal)
            let spacer = UIView()
            spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true
            let head = UIStackView(arrangedSubviews: [title, spacer, name])
            head.alignment = .firstBaseline
            let entry = UIStackView(arrangedSubviews: [head])
            entry.axis = .vertical
            entry.spacing = 4
            if let source = call.source {
                let text = LedgerAgentReplyTextView()
                text.attributedText = NSAttributedString(string: source, attributes: [
                    .font: LedgerAgentRowType.mono(LedgerType.note), .foregroundColor: UIColor.secondaryLabel,
                ])
                entry.addArrangedSubview(LedgerAgentCards.padded(text, UIEdgeInsets(top: 2, left: 0, bottom: 0, right: 0)))
            }
            let padded = LedgerAgentCards.padded(entry, UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0))
            let rule = UIView()
            rule.backgroundColor = .separator
            rule.translatesAutoresizingMaskIntoConstraints = false
            padded.addSubview(rule)
            NSLayoutConstraint.activate([
                rule.leadingAnchor.constraint(equalTo: padded.leadingAnchor),
                rule.trailingAnchor.constraint(equalTo: padded.trailingAnchor),
                rule.bottomAnchor.constraint(equalTo: padded.bottomAnchor),
                rule.heightAnchor.constraint(equalToConstant: 1),
            ])
            rows.addArrangedSubview(padded)
        }
        LedgerAgentCards.pin(rows, in: well, insets: UIEdgeInsets(top: 2, left: 14, bottom: 2, right: 14))
        column.addArrangedSubview(well)
        well.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
    }
}

// MARK: - Written to the ledger

struct LedgerAgentWriteContent: Equatable {
    let write: LedgerAgentWriteRecord
    let undoing: Bool
    let canUndo: Bool
    let undoFailure: String?
    let labels: [String: String]
}

/// What the assistant wrote to the ledger, under its answer: how many
/// transactions it added, edited or removed, and each one's category, read
/// from the commit itself. 撤销 stays on the card, so the way back sits next
/// to what would be undone.
@MainActor
final class LedgerAgentWriteCardView: UIView {
    private let column = UIStackView()
    private var content: LedgerAgentWriteContent?
    private var expanded: Bool?
    private var onUndo: () -> Void = {}
    private var context: LedgerAgentRowContext?
    private let unfolding = LedgerAgentUnfolding()

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "ledger-agent-written"
        backgroundColor = .ledgerThemed(.sunken)
        layer.cornerRadius = LedgerRound.card
        layer.cornerCurve = .continuous
        column.axis = .vertical
        column.spacing = 10
        column.alignment = .fill
        LedgerAgentCards.pin(column, in: self, insets: UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: LedgerAgentWriteContent, onUndo: @escaping () -> Void, context: LedgerAgentRowContext) {
        self.onUndo = onUndo
        self.context = context
        guard content != self.content else { return }
        self.content = content
        rebuild()
    }

    private var summary: LedgerAgentChangeSummary? { content?.write.summary.flatMap { $0.isEmpty ? nil : $0 } }
    private var undone: Bool { content?.write.undoneAt != nil }
    private var isExpanded: Bool { expanded ?? (summary.map(LedgerAgentChangeListing.startsOpen) ?? true) }

    private func rebuild() {
        guard let content else { return }
        LedgerAgentExtras.clear(column)
        column.addArrangedSubview(header(content))
        if let summary {
            let views = LedgerAgentChangeListing.views(summary, labels: content.labels, open: isExpanded, strikes: undone) { [weak self] in
                guard let self else { return }
                self.unfolding.change(self, content: self.column, context: self.context) {
                    self.expanded = !self.isExpanded
                    self.rebuild()
                }
            }
            for view in views { column.addArrangedSubview(view) }
        }
        if let failure = content.undoFailure {
            let text = LedgerAgentReplyTextView()
            text.attributedText = NSAttributedString(string: failure, attributes: [
                .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.expense),
            ])
            text.accessibilityIdentifier = "ledger-agent-undo-failure"
            column.addArrangedSubview(text)
        }
    }

    // MARK: Header

    private func header(_ content: LedgerAgentWriteContent) -> UIView {
        let title = LedgerAgentExtras.label(undone ? String(localized: "已撤销这次写入") : String(localized: "已写入账本"),
                                            size: LedgerType.body, weight: .semibold,
                                            color: undone ? .ledgerThemed(.meta) : .ledgerThemed(.ink))
        let texts = UIStackView(arrangedSubviews: [title])
        texts.axis = .vertical
        texts.spacing = 2
        let detail = summary?.headline ?? String(localized: "\(content.write.files.count) 个文件")
        if !detail.isEmpty {
            let line = LedgerAgentExtras.label(detail, size: LedgerType.note, color: .ledgerThemed(.secondary))
            line.accessibilityIdentifier = "ledger-agent-write-headline"
            texts.addArrangedSubview(line)
        }
        let heading = UIStackView(arrangedSubviews: [iconWell(undone ? "arrow.uturn.backward" : "checkmark", inverted: !undone), texts])
        heading.spacing = 10
        heading.alignment = summary?.headline.isEmpty == false || !detail.isEmpty ? .top : .center
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        guard !undone else { return heading }
        let undo = LedgerAgentExtras.undoButton(undoing: content.undoing, enabled: content.canUndo) { [weak self] in self?.onUndo() }
        undo.accessibilityHint = String(localized: "把这次写入改回去")
        undo.accessibilityIdentifier = "ledger-agent-undo"
        if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            let stack = UIStackView(arrangedSubviews: [heading, undo])
            stack.axis = .vertical
            stack.spacing = 8
            stack.alignment = .leading
            return stack
        }
        let rest = UIView()
        rest.setContentHuggingPriority(.init(1), for: .horizontal)
        heading.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [heading, rest, undo])
        stack.spacing = 10
        stack.alignment = .center
        return stack
    }

    private func iconWell(_ symbol: String, inverted: Bool) -> UIView {
        let size: CGFloat = 26
        let well = UIView()
        well.backgroundColor = inverted ? .ledgerThemed(.fill) : .ledgerThemed(.selected)
        well.layer.cornerRadius = size / 2
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(
            pointSize: 12, weight: .semibold)))
        icon.tintColor = inverted ? .ledgerThemed(.onFill) : .ledgerThemed(.ink)
        icon.translatesAutoresizingMaskIntoConstraints = false
        well.addSubview(icon)
        well.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            well.widthAnchor.constraint(equalToConstant: size), well.heightAnchor.constraint(equalToConstant: size),
            icon.centerXAnchor.constraint(equalTo: well.centerXAnchor), icon.centerYAnchor.constraint(equalTo: well.centerYAnchor),
        ])
        well.isAccessibilityElement = false
        return well
    }
}

/// One transaction as a line, as `LedgerTransactionLine` draws it: what it
/// was, when, the amount, and its category tag. Side by side at ordinary
/// sizes; stacked at accessibility sizes, where nothing is cut to fit.
@MainActor
final class LedgerAgentTransactionLine: UIView {
    init(title: String, subtitle: String?, amount: String, isIncome: Bool, category: LedgerCategoryLabel,
         note: String?, strikesThrough: Bool) {
        super.init(frame: .zero)
        let strike: [NSAttributedString.Key: Any] = strikesThrough ? [.strikethroughStyle: NSUnderlineStyle.single.rawValue] : [:]
        let name = UILabel()
        name.attributedText = NSAttributedString(string: title, attributes: strike.merging([
            .font: LedgerAgentRowType.font(LedgerType.body, .medium), .foregroundColor: UIColor.ledgerThemed(.ink),
        ]) { $1 })
        name.numberOfLines = 0
        let titles = UIStackView(arrangedSubviews: [name])
        titles.axis = .vertical
        titles.spacing = 2
        if let subtitle, !subtitle.isEmpty {
            let sub = UILabel()
            sub.text = subtitle
            sub.font = Self.digits(LedgerAgentRowType.font(LedgerType.note))
            sub.textColor = .ledgerThemed(.meta)
            sub.numberOfLines = 0
            titles.addArrangedSubview(sub)
        }
        let money = UILabel()
        money.attributedText = NSAttributedString(string: (isIncome ? "+" : "−") + amount, attributes: strike.merging([
            .font: Self.digits(LedgerAgentRowType.font(LedgerType.body, .medium)),
            .foregroundColor: isIncome ? UIColor.ledgerThemed(.income) : UIColor.ledgerThemed(.ink),
        ]) { $1 })
        money.setContentHuggingPriority(.required, for: .horizontal)
        money.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .leading
        if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            stack.spacing = 4
            stack.addArrangedSubview(titles)
            stack.addArrangedSubview(money)
        } else {
            stack.spacing = 5
            titles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let top = UIStackView(arrangedSubviews: [titles, money])
            top.spacing = 10
            top.alignment = .firstBaseline
            stack.addArrangedSubview(top)
            top.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        stack.addArrangedSubview(LedgerAgentCategoryTag(category))
        if let note, !note.isEmpty {
            let label = UILabel()
            label.text = note
            label.font = LedgerAgentRowType.font(LedgerType.note)
            label.textColor = .ledgerThemed(.meta)
            label.numberOfLines = 0
            stack.addArrangedSubview(label)
        }
        LedgerAgentCards.pin(stack, in: self, insets: .zero)
    }

    required init?(coder: NSCoder) { nil }

    /// The font with digits of one width, as SwiftUI's `monospacedDigit`.
    static func digits(_ font: UIFont) -> UIFont {
        let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: [[
            UIFontDescriptor.FeatureKey.type: kNumberSpacingType, UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
        ]]])
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }
}

/// A category as a capsule, as `LedgerCategoryTag` draws it. Uncategorized is
/// outlined in the expense colour with a question mark.
@MainActor
final class LedgerAgentCategoryTag: UIView {
    init(_ label: LedgerCategoryLabel) {
        super.init(frame: .zero)
        let color: UIColor = label.isUncategorized ? .ledgerThemed(.expense) : .ledgerThemed(.secondary)
        let text = UILabel()
        text.text = label.text
        text.font = LedgerAgentRowType.font(LedgerType.note, label.isUncategorized ? .semibold : .regular, relativeTo: .caption1)
        text.textColor = color
        text.numberOfLines = 0
        text.setContentCompressionResistancePriority(.required, for: .vertical)
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        var start = leadingAnchor
        var gap: CGFloat = 9
        if label.isUncategorized {
            let icon = UIImageView(image: LedgerAgentRowType.symbol("questionmark.circle.fill", size: 11, weight: .semibold))
            icon.tintColor = color
            // On the words' first line, whose height alone makes the capsule's.
            icon.setContentHuggingPriority(.required, for: .horizontal)
            icon.setContentCompressionResistancePriority(.required, for: .horizontal)
            icon.translatesAutoresizingMaskIntoConstraints = false
            addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
                icon.firstBaselineAnchor.constraint(equalTo: text.firstBaselineAnchor),
            ])
            start = icon.trailingAnchor
            gap = 4
            backgroundColor = UIColor.ledgerThemed(.expense).withAlphaComponent(0.10)
            layer.borderWidth = 1
            layer.borderColor = UIColor.ledgerThemed(.expense).resolvedColor(with: traitCollection).cgColor
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: UIView, _) in
                view.layer.borderColor = UIColor.ledgerThemed(.expense).resolvedColor(with: view.traitCollection).cgColor
            }
        } else {
            backgroundColor = .ledgerThemed(.selected)
        }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: start, constant: gap),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            bottomAnchor.constraint(equalTo: text.bottomAnchor, constant: 3),
            trailingAnchor.constraint(equalTo: text.trailingAnchor, constant: 9),
        ])
        isAccessibilityElement = true
        accessibilityLabel = label.isUncategorized ? String(localized: "未分类") : String(localized: "分类：\(label.text)")
        accessibilityIdentifier = label.isUncategorized ? "ledger-category-uncategorized" : "ledger-category-tag"
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}
#endif
