#if os(iOS)
import Combine
import SwiftUI
import UIKit

/// The running turn, drawn by UIKit. Before anything streams, one status
/// line: 豆豆 thinking (or holding its magnifier while a tool runs) in a
/// breathing glow, what the turn is doing and for how long, and a hint. Once
/// the turn streams, its rounds and reply as they come in
/// (`LedgerAgentStepsView`, live), and under them 豆豆 and the same hints.
/// It watches the conversation's live feed itself, so a frame of the stream
/// redraws this row and nothing else.
@MainActor
final class LedgerAgentLiveView: UIView, LedgerAgentSizedRow {
    private let column = UIStackView()
    private let steps = LedgerAgentStepsView()
    private let compacting = UILabel()
    private let footer = UIView()
    private let footerHints = LedgerAgentHintPair()
    private let running = UIView()
    private let runningTitle = UILabel()
    private let runningSeconds = UILabel()
    private let runningStep = UILabel()
    private let runningHint = UILabel()
    private var tallest: NSLayoutConstraint!

    private var conversation: LedgerAgentConversation?
    private var mascots: LedgerAgentMascotDock?
    private var context: LedgerAgentRowContext?
    private var step: LedgerAgentStep?
    private var since = Date()
    private var turn: LedgerAgentLiveTurn?
    private var feed: AnyCancellable?
    private var timer: Timer?
    private var mascot: LedgerAgentMascotSlotView?
    /// The glow behind 豆豆 while it waits on the model alone.
    private let halo = LedgerAgentThinkingHaloView()
    /// When the step last changed, for 豆豆's nod.
    private var nudge: Date?

    /// A step quiet this long gets the hint to stop and send again.
    static let slowAfter: TimeInterval = 45
    private static var leaveHint: String { String(localized: "可以离开这一页或切到后台，答完会通知你") }
    private static var slowHint: String { String(localized: "模型这一步比较慢。网络不好时可以点停止，再发一次。") }

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "ledger-agent-live"
        column.axis = .vertical
        column.spacing = 14
        column.alignment = .fill
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        // Not held at the bottom: the column takes the height its rows need,
        // and the row reads it from there (`height(for:)`).
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        steps.live = true
        // Streamed text only grows, but its Markdown does not (a table's rows
        // read as prose until the rule under the header arrives), so the turn
        // can come out a few points shorter. The page at the bottom would drop
        // by that much and be pushed back up on the next frame; the turn keeps
        // the tallest height it reached.
        tallest = steps.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
        tallest.priority = .init(999)
        tallest.isActive = true
        // Only while it streams: what the reader opens and closes again
        // gives its height back.
        steps.onToggle = { [weak self] in
            self?.tallest.constant = 0
        }
        compacting.text = String(localized: "正在压缩较早的对话…")
        compacting.font = LedgerAgentRowType.font(LedgerType.note)
        compacting.textColor = .secondaryLabel
        compacting.textAlignment = .center
        buildFooter()
        buildRunning()
        column.addArrangedSubview(running)
    }

    required init?(coder: NSCoder) { nil }

    deinit { MainActor.assumeIsolated { timer?.invalidate() } }

    /// What its rows need at a width, measured on their own: the cell then
    /// takes this height, rather than the list's estimate it was first laid
    /// out at.
    /// Measured once for each change: the list asks again for every layout
    /// pass, and a long turn is costly to measure.
    func height(for width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        if let measured, measured.width == width { return measured.height }
        let height: CGFloat
        if window != nil, bounds.width == width {
            // Laid out where it is: the window's layout works out only what
            // changed. Measuring it on its own (`systemLayoutSizeFitting`)
            // set up every constraint of the turn again, each frame of the
            // stream, longer with every round.
            layoutIfNeeded()
            if column.arrangedSubviews.contains(steps), steps.bounds.height > tallest.constant {
                tallest.constant = steps.bounds.height
            }
            height = column.frame.height
        } else {
            height = column.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                    withHorizontalFittingPriority: .required,
                                                    verticalFittingPriority: .fittingSizeLevel).height
        }
        let scale = window?.screen.scale ?? 3
        let rounded = ceil(height * scale) / scale
        measured = (width, rounded)
        return rounded
    }

    private var measured: (width: CGFloat, height: CGFloat)?

    /// Something in the row changed: it is measured again, and its cell
    /// takes the new height.
    private func remeasure() {
        measured = nil
        LedgerAgentUnfold.resized(self, by: 0, animated: false)
    }

    /// A piece inside it changed its height (`LedgerAgentUnfold.resized`).
    func forgetHeight() { measured = nil }

    // MARK: Pieces

    /// 豆豆 at the start of the hint, at the live edge.
    private func buildFooter() {
        footerHints.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(footerHints)
        NSLayoutConstraint.activate([
            footerHints.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: Self.textInset),
            footerHints.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            footerHints.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            footerHints.topAnchor.constraint(greaterThanOrEqualTo: footer.topAnchor),
        ])
        // Below required: a hidden row is squeezed to nothing.
        let fits = footer.heightAnchor.constraint(greaterThanOrEqualToConstant: LedgerAgentMascotPlace.avatar)
        fits.priority = .init(999)
        fits.isActive = true
        let hug = footer.heightAnchor.constraint(equalToConstant: 0)
        hug.priority = .defaultLow
        hug.isActive = true
        footer.isAccessibilityElement = true
        footer.accessibilityLabel = String(localized: "正在回答")
        footer.accessibilityIdentifier = "ledger-agent-running"
    }

    /// 豆豆 (from -5, 6pt before the text), then the text 29pt in.
    private static let textInset: CGFloat = -5 + LedgerAgentMascotPlace.avatar + 6

    private func buildRunning() {
        runningTitle.font = LedgerAgentRowType.font(LedgerType.body)
        runningTitle.textColor = .label
        runningTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        runningSeconds.font = LedgerAgentRowType.mono(LedgerType.note)
        runningSeconds.textColor = .secondaryLabel
        runningSeconds.setContentCompressionResistancePriority(.required, for: .horizontal)
        runningStep.font = LedgerAgentRowType.mono(LedgerType.note)
        runningStep.textColor = .secondaryLabel
        runningHint.font = LedgerAgentRowType.font(LedgerType.note)
        runningHint.numberOfLines = 0
        // No spacer: a view without text in a row on its baseline has no
        // height of its own and pulls the text down.
        runningTitle.setContentHuggingPriority(.required, for: .horizontal)
        let first = UIStackView(arrangedSubviews: [runningTitle, runningSeconds])
        first.spacing = 6
        first.alignment = .firstBaseline
        let lines = UIStackView(arrangedSubviews: [first, runningStep, runningHint])
        lines.axis = .vertical
        lines.spacing = 3
        lines.alignment = .leading
        lines.translatesAutoresizingMaskIntoConstraints = false
        running.addSubview(lines)
        NSLayoutConstraint.activate([
            lines.topAnchor.constraint(equalTo: running.topAnchor),
            lines.leadingAnchor.constraint(equalTo: running.leadingAnchor, constant: Self.textInset),
            lines.trailingAnchor.constraint(equalTo: running.trailingAnchor),
            lines.bottomAnchor.constraint(equalTo: running.bottomAnchor),
            runningHint.widthAnchor.constraint(equalTo: lines.widthAnchor),
            first.widthAnchor.constraint(lessThanOrEqualTo: lines.widthAnchor),
        ])
        let fits = running.heightAnchor.constraint(greaterThanOrEqualToConstant: LedgerAgentMascotPlace.avatar - 4)
        fits.priority = .init(999)
        fits.isActive = true
        running.isAccessibilityElement = true
        running.accessibilityIdentifier = "ledger-agent-running"
    }

    // MARK: Updates

    func show(conversation: LedgerAgentConversation, step: LedgerAgentStep?, since: Date,
              mascots: LedgerAgentMascotDock, context: LedgerAgentRowContext) {
        self.context = context
        self.mascots = mascots
        if self.step?.title != step?.title, self.step != nil { nudge = Date() }
        self.step = step
        self.since = since
        if self.conversation !== conversation {
            self.conversation = conversation
            turn = conversation.liveFeed.turn
            feed = conversation.liveFeed.$turn.dropFirst().sink { [weak self] turn in
                // Sent before the feed changes: the new turn is this one.
                self?.turn = turn
                self?.render()
            }
        }
        render()
        startClock()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            timer?.invalidate()
            timer = nil
        } else {
            startClock()
            // Shown in its cell: the cell measures it again, as it was
            // first sized before it held the row.
            DispatchQueue.main.async { [weak self] in self?.remeasure() }
        }
    }

    /// Ticks on the turn's whole seconds.
    private func startClock() {
        guard timer == nil, window != nil else { return }
        let elapsed = Date().timeIntervalSince(since)
        let timer = Timer(fire: since.addingTimeInterval(floor(max(elapsed, 0)) + 1), interval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private var stepSince: Date { conversation?.stepSince ?? since }

    private var live: LedgerAgentLiveTurn? {
        turn.flatMap { !$0.isEmpty || $0.compacting ? $0 : nil }
    }

    private func render() {
        guard let context else { return }
        if let live {
            arrange(live.compacting ? [steps, compacting, footer] : [steps, footer])
            steps.show(steps: live.steps, running: live.running, onAsk: { _ in }, context: context)
            placeMascot(in: footer, state: live.running.isEmpty ? .thinking : .tool, nudge: nil)
        } else {
            arrange([running])
            let state: LedgerMascotState = switch step?.kind {
            case .tool: .tool
            case .preparing: .idle
            default: .thinking
            }
            // A glow breathes behind it, and a new step gives it a nod.
            placeMascot(in: running, state: state, nudge: nudge)
        }
        tick()
        remeasure()
    }

    /// The rows shown; the others leave the column, so nothing hidden is
    /// squeezed against its own constraints.
    private func arrange(_ views: [UIView]) {
        guard column.arrangedSubviews != views else { return }
        for view in column.arrangedSubviews where !views.contains(view) { view.removeFromSuperview() }
        for (position, view) in views.enumerated() where column.arrangedSubviews.firstIndex(of: view) != position {
            column.insertArrangedSubview(view, at: position)
        }
    }

    /// The seconds, and the hints, which a slow step changes.
    private func tick() {
        let now = Date()
        let quiet = now.timeIntervalSince(stepSince)
        let slow = quiet >= Self.slowAfter
        if live != nil {
            let wasSlow = footerHints.slow
            footerHints.slow = slow
            footer.accessibilityValue = [turn?.activity?.text, slow ? Self.slowHint : Self.leaveHint]
                .compactMap { $0 }.joined(separator: "，")
            if wasSlow != slow { remeasure() }
            return
        }
        let elapsed = max(Int(now.timeIntervalSince(since).rounded(.down)), 0)
        runningTitle.text = step?.title ?? String(localized: "正在准备")
        runningSeconds.text = String(localized: "\(elapsed) 秒")
        // Which step, and how long this one has been going, so a slow model
        // reads as slow rather than stuck.
        let count = conversation?.stepCount ?? 0
        runningStep.isHidden = count == 0
        runningStep.text = String(localized: "第 \(count) 步 · 这一步 \(max(Int(quiet.rounded(.down)), 0)) 秒")
        let hint = slow ? Self.slowHint : Self.leaveHint
        let wasHint = runningHint.text
        runningHint.text = hint
        runningHint.textColor = .secondaryLabel
        running.accessibilityLabel = [runningTitle.text, runningSeconds.text,
                                      runningStep.isHidden ? nil : runningStep.text, hint]
            .compactMap { $0 }.joined(separator: "，")
        if wasHint != nil, wasHint != hint { remeasure() }
    }

    /// 豆豆 at the start of the line in `container`: one view, moved as the
    /// line changes, so the dock never sees two of it at the live edge.
    private func placeMascot(in container: UIView, state: LedgerMascotState, nudge: Date?) {
        guard let mascots else { return }
        let mascot: LedgerAgentMascotSlotView
        if let existing = self.mascot {
            mascot = existing
        } else {
            mascot = LedgerAgentMascotSlotView(dock: mascots, place: .live)
            mascot.translatesAutoresizingMaskIntoConstraints = false
            halo.translatesAutoresizingMaskIntoConstraints = false
            self.mascot = mascot
        }
        mascot.character.state = state
        mascot.character.nudge = nudge
        guard mascot.superview !== container else { return }
        mascot.removeFromSuperview()
        halo.removeFromSuperview()
        let glows = container === running
        if glows { container.addSubview(halo) }
        container.addSubview(mascot)
        let size = LedgerAgentMascotPlace.avatar
        var constraints = [
            mascot.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: -5),
            mascot.widthAnchor.constraint(equalToConstant: size),
            mascot.heightAnchor.constraint(equalToConstant: size),
        ]
        if container === footer {
            constraints.append(mascot.centerYAnchor.constraint(equalTo: footerHints.centerYAnchor))
        } else {
            constraints.append(mascot.topAnchor.constraint(equalTo: container.topAnchor, constant: -4))
        }
        if glows {
            constraints += [
                halo.centerXAnchor.constraint(equalTo: mascot.centerXAnchor),
                halo.centerYAnchor.constraint(equalTo: mascot.centerYAnchor),
                halo.widthAnchor.constraint(equalToConstant: 44),
                halo.heightAnchor.constraint(equalToConstant: 44),
            ]
        }
        NSLayoutConstraint.activate(constraints)
    }
}

/// The two hints laid out together and one shown, so the longer slow hint
/// wrapping cannot grow the page and then shrink it.
final class LedgerAgentHintPair: UIView {
    private let leave = UILabel()
    private let slowLabel = UILabel()

    var slow = false {
        didSet {
            leave.alpha = slow ? 0 : 1
            slowLabel.alpha = slow ? 1 : 0
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        leave.text = String(localized: "可以离开这一页或切到后台，答完会通知你")
        slowLabel.text = String(localized: "模型这一步比较慢。网络不好时可以点停止，再发一次。")
        slowLabel.alpha = 0
        for label in [leave, slowLabel] {
            label.font = LedgerAgentRowType.font(LedgerType.note)
            label.textColor = .secondaryLabel
            label.numberOfLines = 0
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: topAnchor),
                label.leadingAnchor.constraint(equalTo: leadingAnchor),
                label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
                label.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            ])
        }
        let hug = heightAnchor.constraint(equalToConstant: 0)
        hug.priority = .defaultLow
        hug.isActive = true
    }

    required init?(coder: NSCoder) { nil }
}
#endif
