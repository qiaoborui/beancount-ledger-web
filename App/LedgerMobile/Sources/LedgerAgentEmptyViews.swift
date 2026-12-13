#if os(iOS)
import Observation
import UIKit

// MARK: - The empty conversation

/// 豆豆, the greeting and its question: what stays on the empty page while the
/// keyboard is up, risen into the room above the raised composer. Laid out by
/// Auto Layout and placed by frame (`LedgerAgentChatController`).
@MainActor
final class LedgerAgentGreetingView: UIView {
    private let model: LedgerAgentChatModel
    /// 豆豆 at the launch screen's size, so the hand-off only moves it. A
    /// fixed size: it is a character, not text, and a centred column keeps it
    /// over the greeting at any type size. Tapping it gets a hop; while the
    /// field is being written in, its eyes drop to it and each key nudges its
    /// sprout.
    let mascot: LedgerAgentMascotSlotView
    private let title = UILabel()
    private let question = UILabel()
    private var shownGreeting = ""

    static let mascotSize: CGFloat = 96

    init(model: LedgerAgentChatModel) {
        self.model = model
        mascot = LedgerAgentMascotSlotView(dock: model.mascots, place: .greeting, size: Self.mascotSize)
        super.init(frame: .zero)
        backgroundColor = .clear

        title.font = LedgerAgentRowType.font(28, .semibold, relativeTo: .title1)
        title.textColor = .label
        title.textAlignment = .center
        title.numberOfLines = 0
        question.font = LedgerAgentRowType.font(15)
        question.textColor = .secondaryLabel
        question.textAlignment = .center
        question.numberOfLines = 0
        question.text = String(localized: "今天想查点什么？")
        for view in [mascot, title, question] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // It stands in the middle of its 64-unit square, about 8pt above its
        // frame's foot; the gap under it takes most of that back.
        NSLayoutConstraint.activate([
            mascot.topAnchor.constraint(equalTo: topAnchor),
            mascot.centerXAnchor.constraint(equalTo: centerXAnchor),
            mascot.widthAnchor.constraint(equalToConstant: Self.mascotSize),
            mascot.heightAnchor.constraint(equalToConstant: Self.mascotSize),
            title.topAnchor.constraint(equalTo: mascot.bottomAnchor, constant: 8 - 6),
            title.leadingAnchor.constraint(equalTo: leadingAnchor),
            title.trailingAnchor.constraint(equalTo: trailingAnchor),
            question.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            question.leadingAnchor.constraint(equalTo: leadingAnchor),
            question.trailingAnchor.constraint(equalTo: trailingAnchor),
            question.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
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
            title.attributedText = NSAttributedString(string: greeting, attributes: [.kern: -0.4])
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

/// The starters, and the refresh beside them, under the greeting.
@MainActor
final class LedgerAgentStartersView: UIView {
    private let model: LedgerAgentChatModel
    private let column = UIStackView()
    private let header = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let refresh = UIButton(type: .custom)
    private var shown: [String]?

    init(model: LedgerAgentChatModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .clear
        column.axis = .vertical
        column.alignment = .center
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let tryLabel = UILabel()
        tryLabel.text = String(localized: "试试")
        tryLabel.font = LedgerAgentRowType.font(12.5, .medium)
        tryLabel.textColor = .secondaryLabel
        spinner.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        spinner.color = .secondaryLabel
        let arrow = UIImageView(image: LedgerAgentRowType.symbol("arrow.clockwise", size: 11, weight: .semibold))
        arrow.tintColor = .secondaryLabel
        arrow.isUserInteractionEnabled = false
        arrow.translatesAutoresizingMaskIntoConstraints = false
        refresh.addSubview(arrow)
        NSLayoutConstraint.activate([
            arrow.centerXAnchor.constraint(equalTo: refresh.centerXAnchor),
            arrow.centerYAnchor.constraint(equalTo: refresh.centerYAnchor),
        ])
        refresh.accessibilityLabel = String(localized: "换一批")
        refresh.accessibilityIdentifier = "ledger-agent-starters-refresh"
        refresh.addAction(UIAction { [weak model] _ in model?.refreshStarters(force: true) }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            refresh.widthAnchor.constraint(equalToConstant: 32),
            refresh.heightAnchor.constraint(equalToConstant: 28),
        ])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 4
        for view in [tryLabel, spinner, refresh] { header.addArrangedSubview(view) }
        column.addArrangedSubview(header)
    }

    required init?(coder: NSCoder) { nil }

    func apply() {
        let loading = model.starters.loading
        spinner.isHidden = !loading
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        refresh.isHidden = loading || !model.settings.assists
        let suggestions = model.starters.suggestions
        guard suggestions != shown else { return }
        shown = suggestions
        for view in column.arrangedSubviews where view !== header { view.removeFromSuperview() }
        for suggestion in suggestions {
            let pill = pill(suggestion)
            column.addArrangedSubview(pill)
            pill.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true
        }
        invalidateIntrinsicContentSize()
    }

    private func pill(_ suggestion: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.attributedTitle = AttributedString(suggestion, attributes: AttributeContainer([
            .font: LedgerAgentRowType.font(14.5), .foregroundColor: UIColor.label,
        ]))
        configuration.titleAlignment = .center
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16)
        configuration.background.backgroundColor = .ledgerThemed(.sunken)
        configuration.background.cornerRadius = 0
        configuration.cornerStyle = .capsule
        let button = UIButton(configuration: configuration)
        button.configurationUpdateHandler = { $0.alpha = $0.isHighlighted ? 0.7 : 1 }
        button.accessibilityLabel = suggestion
        button.titleLabel?.numberOfLines = 0
        button.addAction(UIAction { [weak model] _ in model?.send(suggestion) }, for: .touchUpInside)
        return button
    }
}
#endif
