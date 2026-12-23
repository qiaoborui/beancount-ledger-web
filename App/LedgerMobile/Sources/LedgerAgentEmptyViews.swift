#if os(iOS)
import Observation
import UIKit

// MARK: - The empty conversation

/// 豆豆 over the greeting and its question, centred: the middle of the empty
/// page. Laid out by Auto Layout and placed by frame
/// (`LedgerAgentChatController`).
@MainActor
final class LedgerAgentGreetingView: UIView {
    private let model: LedgerAgentChatModel
    /// The launch screen's mark shrinks
    /// into it. A fixed size: it is a character, not text. Tapping it gets a
    /// hop; while the field is being written in, its eyes drop to it and each
    /// key nudges its sprout.
    let mascot: LedgerAgentMascotSlotView
    private let title = UILabel()
    private let question = UILabel()
    private var shownGreeting = ""

    static let mascotSize: CGFloat = 80

    init(model: LedgerAgentChatModel) {
        self.model = model
        mascot = LedgerAgentMascotSlotView(dock: model.mascots, place: .greeting, size: Self.mascotSize)
        super.init(frame: .zero)
        backgroundColor = .clear

        title.font = LedgerAgentRowType.font(LedgerType.title, .semibold, relativeTo: .title2)
        title.textColor = .label
        title.numberOfLines = 0
        title.textAlignment = .center
        question.font = LedgerAgentRowType.font(LedgerType.body)
        question.textColor = .secondaryLabel
        question.numberOfLines = 0
        question.textAlignment = .center
        question.text = String(localized: "今天想查点什么？")
        for view in [mascot, title, question] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            mascot.topAnchor.constraint(equalTo: topAnchor),
            mascot.centerXAnchor.constraint(equalTo: centerXAnchor),
            mascot.widthAnchor.constraint(equalToConstant: Self.mascotSize),
            mascot.heightAnchor.constraint(equalToConstant: Self.mascotSize),
            title.topAnchor.constraint(equalTo: mascot.bottomAnchor, constant: LedgerSpace.small),
            title.leadingAnchor.constraint(equalTo: leadingAnchor),
            title.trailingAnchor.constraint(equalTo: trailingAnchor),
            question.topAnchor.constraint(equalTo: title.bottomAnchor, constant: LedgerSpace.tight),
            question.leadingAnchor.constraint(equalTo: leadingAnchor),
            question.trailingAnchor.constraint(equalTo: trailingAnchor),
            question.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // No taller than they need.
        let hug = heightAnchor.constraint(equalToConstant: 0)
        hug.priority = .fittingSizeLevel
        hug.isActive = true
        mascot.onTap = { [weak model] in model?.cheerMascot() }
        followLanding()
    }

    required init?(coder: NSCoder) { nil }

    /// Brings it to what the model says.
    func apply() {
        mascot.character.state = model.mascotCheer ? .success : .idle
        mascot.character.attention = model.composerFocused ? .composer : .none
        mascot.character.nudge = model.typingNudge
        let greeting = LedgerAgentChatModel.greeting(at: model.greetingNow)
        if greeting != shownGreeting {
            shownGreeting = greeting
            title.attributedText = NSAttributedString(string: greeting, attributes: [.kern: -0.3])
            invalidateIntrinsicContentSize()
        }
        reportMark()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        reportMark()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        reportMark()
    }

    override var isHidden: Bool {
        didSet { reportMark() }
    }

    /// Where the launch cover's mark lands (`LedgerLaunchHandoff`): the
    /// mark's window frame while the empty conversation is on screen.
    func reportMark() {
        let shown = window != nil && !isHidden && model.tabSelected
        LedgerLaunchHandoff.greetingMark = shown ? mascot.convert(mascot.bounds, to: nil) : nil
    }

    /// The launch cover's mark stands in for this one while it lands.
    private func followLanding() {
        let landing = withObservationTracking {
            LedgerLaunchHandoff.flight.landing
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.followLanding() }
        }
        mascot.alpha = landing ? 0 : 1
    }
}

/// The starters as a list of questions over the composer, where a thumb
/// reaches them, with the refresh at the end of its label.
@MainActor
final class LedgerAgentStartersView: UIView {
    private let model: LedgerAgentChatModel
    private let column = UIStackView()
    private let header = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let refresh = UIButton(type: .custom)
    private var shown: [String]?
    private var shownDynamic = false

    init(model: LedgerAgentChatModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .clear
        column.axis = .vertical
        column.alignment = .fill
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let tryLabel = UILabel()
        tryLabel.text = String(localized: "试试")
        tryLabel.font = LedgerAgentRowType.font(LedgerType.note)
        tryLabel.textColor = .secondaryLabel
        spinner.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        spinner.color = .secondaryLabel
        let arrow = UIImageView(image: LedgerAgentRowType.symbol("arrow.clockwise", size: 12, weight: .medium))
        arrow.tintColor = .secondaryLabel
        arrow.isUserInteractionEnabled = false
        arrow.translatesAutoresizingMaskIntoConstraints = false
        refresh.addSubview(arrow)
        NSLayoutConstraint.activate([
            arrow.trailingAnchor.constraint(equalTo: refresh.trailingAnchor),
            arrow.centerYAnchor.constraint(equalTo: refresh.centerYAnchor),
        ])
        refresh.accessibilityLabel = String(localized: "换一批")
        refresh.accessibilityIdentifier = "ledger-agent-starters-refresh"
        refresh.addAction(UIAction { [weak model] _ in model?.refreshStarters(force: true) }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            refresh.widthAnchor.constraint(equalToConstant: 44),
            refresh.heightAnchor.constraint(equalToConstant: 32),
        ])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 4
        let rest = UIView()
        rest.setContentHuggingPriority(.init(1), for: .horizontal)
        for view in [tryLabel, rest, spinner, refresh] { header.addArrangedSubview(view) }
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        column.addArrangedSubview(header)
    }

    required init?(coder: NSCoder) { nil }

    func apply() {
        let loading = model.starters.loading
        spinner.isHidden = !loading
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        refresh.isHidden = loading || !model.settings.assists
        let suggestions = model.starters.suggestions
        // Only the model's suggestions learn from a dislike; the fixed ones
        // do not change.
        let dynamic = model.starters.isDynamic
        guard suggestions != shown || dynamic != shownDynamic else { return }
        shown = suggestions
        shownDynamic = dynamic
        for view in column.arrangedSubviews where view !== header { view.removeFromSuperview() }
        for suggestion in suggestions {
            column.addArrangedSubview(row(suggestion, dislikable: dynamic))
        }
        invalidateIntrinsicContentSize()
        // Placed by frame: the page fits the list to its new height.
        superview?.setNeedsLayout()
    }

    /// Leaves out the last questions when they would not fit in `room`, on a
    /// short screen or at a large text size.
    func fit(width: CGFloat, room: CGFloat) -> CGFloat {
        func height(_ view: UIView) -> CGFloat {
            view.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                         verticalFittingPriority: .fittingSizeLevel).height
        }
        var total = height(header)
        var full = false
        for view in column.arrangedSubviews where view !== header {
            let next = height(view)
            full = full || total + next > room
            if view.isHidden != full { view.isHidden = full }
            if !full { total += next }
        }
        return total
    }

    /// A question: a hairline over it, its text, and an arrow that says a tap
    /// sends it. A model's suggestion also has 不喜欢 at its end.
    private func row(_ suggestion: String, dislikable: Bool) -> UIView {
        let label = UILabel()
        label.text = suggestion
        label.font = LedgerAgentRowType.font(LedgerType.body)
        label.textColor = .label
        label.numberOfLines = 0
        let arrow = UIImageView(image: LedgerAgentRowType.symbol("arrow.up", size: 13, weight: .medium))
        arrow.tintColor = .ledgerThemed(.edge)
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        arrow.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [LedgerAgentCards.padded(label, UIEdgeInsets(top: 12, left: 0, bottom: 12, right: 0)), arrow])
        line.spacing = LedgerSpace.medium
        line.alignment = .center
        let row = LedgerAgentTapRow { [weak model] in model?.send(suggestion) }
        row.fill(with: line, minHeight: 48)
        row.isAccessibilityElement = true
        row.accessibilityLabel = suggestion
        row.accessibilityTraits = .button
        let rule = UIView()
        rule.backgroundColor = .separator
        rule.isUserInteractionEnabled = false
        rule.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(rule)
        NSLayoutConstraint.activate([
            rule.topAnchor.constraint(equalTo: row.topAnchor),
            rule.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            // On past the row, over 不喜欢.
            rule.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: dislikable ? 44 : 0),
            rule.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        guard dislikable else { return row }
        let dislike = UIButton(type: .custom)
        dislike.setImage(LedgerAgentRowType.symbol("hand.thumbsdown", size: 13, weight: .medium), for: .normal)
        dislike.tintColor = .secondaryLabel
        dislike.contentHorizontalAlignment = .trailing
        dislike.accessibilityLabel = String(localized: "不喜欢这类问题") + "，" + suggestion
        dislike.accessibilityIdentifier = "ledger-agent-starter-dislike"
        dislike.addAction(UIAction { [weak model] _ in
            model?.dislikeStarter(suggestion)
            UIAccessibility.post(notification: .announcement, argument: String(localized: "以后少推荐这类问题"))
        }, for: .touchUpInside)
        dislike.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let pair = UIStackView(arrangedSubviews: [row, dislike])
        pair.alignment = .fill
        return pair
    }
}
#endif
