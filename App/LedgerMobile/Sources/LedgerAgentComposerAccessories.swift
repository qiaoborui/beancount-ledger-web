#if os(iOS)
import Combine
import UIKit

// What stands around the composer's field, drawn by UIKit: the notices over
// the dock, its second row (the model chip, or the recording bar), and what
// the microphone shows while held.

@MainActor
private enum LedgerAgentAccessory {
    static func label(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor,
                      lines: Int = 1) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = LedgerAgentRowType.font(size, weight)
        label.textColor = color
        label.numberOfLines = lines
        return label
    }

    static func icon(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .regular, color: UIColor) -> UIImageView {
        let view = UIImageView(image: LedgerAgentRowType.symbol(name, size: size, weight: weight))
        view.tintColor = color
        view.contentMode = .center
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        return view
    }

    /// A symbol button of a fixed size that dims while pressed.
    static func symbolButton(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight, color: UIColor,
                             width: CGFloat, height: CGFloat, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: name)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: size, weight: weight)
        configuration.baseForegroundColor = color
        configuration.contentInsets = .zero
        configuration.background.backgroundColorTransformer = UIConfigurationColorTransformer { _ in .clear }
        let button = UIButton(configuration: configuration)
        button.configurationUpdateHandler = { $0.alpha = $0.isHighlighted ? 0.6 : 1 }
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(equalToConstant: height),
        ])
        return button
    }

    /// A horizontal fade at the leading edge, as a layer mask.
    static func fade(_ view: UIView, until stop: CGFloat) -> CAGradientLayer {
        let mask = CAGradientLayer()
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        mask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
        mask.locations = [0, NSNumber(value: Double(stop))]
        view.layer.mask = mask
        return mask
    }

    /// The view controller that shows `view`, for what it presents.
    static func controller(of view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let next = responder?.next {
            if let controller = next as? UIViewController { return controller }
            responder = next
        }
        return nil
    }
}

// MARK: - Voice

/// The waveform of the voice input: a history of bars that slides left
/// continuously, the newest growing out of the right edge. Quiet stretches
/// are rows of small dots and speech swells them into bars, so the strip is
/// never empty before anything is said. It redraws on every frame while it
/// runs, from the level history the recorder fills from the audio thread;
/// with 减弱动态效果 on it redraws at the sampling rate, so it steps.
@MainActor
final class LedgerVoiceStripView: UIView {
    private let levels: LedgerAgentVoiceRecorder.VoiceLevels
    private let bar: UIColor
    private let dot: UIColor
    private let barWidth: CGFloat
    private let pitch: CGFloat
    private var link: CADisplayLink?
    private var fadeMask: CAGradientLayer?
    /// Whether it is on screen; its owner says so.
    var running = false {
        didSet { if running != oldValue { updateClock() } }
    }

    init(levels: LedgerAgentVoiceRecorder.VoiceLevels, bar: UIColor = .label, dot: UIColor = .opaqueSeparator,
         barWidth: CGFloat = 2, pitch: CGFloat = 4, fadeUntil: CGFloat? = nil) {
        self.levels = levels
        self.bar = bar
        self.dot = dot
        self.barWidth = barWidth
        self.pitch = pitch
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        if let fadeUntil { fadeMask = LedgerAgentAccessory.fade(self, until: fadeUntil) }
    }

    required init?(coder: NSCoder) { nil }

    deinit { MainActor.assumeIsolated { link?.invalidate() } }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateClock()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask?.frame = bounds
        CATransaction.commit()
    }

    private func updateClock() {
        let runs = running && window != nil
        if runs, link == nil {
            let link = CADisplayLink(target: LedgerVoiceStripClock(self), selector: #selector(LedgerVoiceStripClock.fire))
            if UIAccessibility.isReduceMotionEnabled {
                let rate = Float(1 / LedgerVoiceWaveform.interval)
                link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
            }
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !runs, let link {
            link.invalidate()
            self.link = nil
        }
        setNeedsDisplay()
    }

    func tick() { setNeedsDisplay() }

    override func draw(_ rect: CGRect) {
        guard let cg = UIGraphicsGetCurrentContext() else { return }
        let size = bounds.size
        let now = ProcessInfo.processInfo.systemUptime
        let span = size.width / pitch * LedgerVoiceWaveform.interval + LedgerVoiceWaveform.interval
        let bars = levels.snapshot().bars(at: now, span: span)
        let midY = size.height / 2
        let barColor = bar.resolvedColor(with: traitCollection).cgColor
        let dotColor = dot.resolvedColor(with: traitCollection).cgColor
        var oldestSlots = -1.0
        for entry in bars {
            oldestSlots = entry.slots
            let x = size.width - entry.slots * pitch - barWidth / 2
            guard x > -barWidth else { continue }
            let barHeight = max(barWidth, entry.height * size.height)
            let rect = CGRect(x: x - barWidth / 2, y: midY - barHeight / 2, width: barWidth, height: barHeight)
            // A bar that has not grown past a dot is drawn as one.
            let isDot = barHeight <= barWidth * 1.5
            cg.setFillColor(isDot ? dotColor : barColor)
            cg.addPath(UIBezierPath(roundedRect: rect, cornerRadius: barWidth / 2).cgPath)
            cg.fillPath()
        }
        // Before the first level the strip is dots all the way across, on the
        // same grid as the bars, so the history scrolls over them.
        cg.setFillColor(dotColor)
        var slots = oldestSlots + 1
        while true {
            let x = size.width - slots * pitch - barWidth / 2
            if x < -barWidth { break }
            cg.fillEllipse(in: CGRect(x: x - barWidth / 2, y: midY - barWidth / 2, width: barWidth, height: barWidth))
            slots += 1
        }
    }
}

private final class LedgerVoiceStripClock: NSObject {
    private weak var strip: LedgerVoiceStripView?
    init(_ strip: LedgerVoiceStripView) { self.strip = strip }
    @MainActor @objc func fire() { strip?.tick() }
}

/// The recording timer, ticking from the moment the microphone opened.
@MainActor
final class LedgerVoiceClockLabel: UILabel {
    private let recorder: LedgerAgentVoiceRecorder
    private var timer: Timer?
    var running = false {
        didSet { if running != oldValue { updateTimer() } }
    }

    init(recorder: LedgerAgentVoiceRecorder, color: UIColor) {
        self.recorder = recorder
        super.init(frame: .zero)
        let size = LedgerTextSizeOverride.scaledValue(LedgerType.body, style: .body)
        font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        textColor = color
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        update()
    }

    required init?(coder: NSCoder) { nil }

    deinit { MainActor.assumeIsolated { timer?.invalidate() } }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateTimer()
    }

    private func updateTimer() {
        let runs = running && window != nil
        if runs, timer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !runs, let timer {
            timer.invalidate()
            self.timer = nil
        }
        update()
    }

    func update() {
        let started = recorder.startedUptime
        let elapsed = recorder.phase == .idle || started == 0 ? 0 : ProcessInfo.processInfo.systemUptime - started
        let text = LedgerVoiceTranscript.clock(elapsed)
        if self.text != text { self.text = text }
    }
}

/// The red dot that says the microphone is open; it pulses.
@MainActor
final class LedgerVoiceDotView: UIView {
    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 7, height: 7))
        backgroundColor = .systemRed
        layer.cornerRadius = 3.5
        isAccessibilityElement = false
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 7), heightAnchor.constraint(equalToConstant: 7)])
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize { CGSize(width: 7, height: 7) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        layer.removeAnimation(forKey: "pulse")
        guard window != nil, !UIAccessibility.isReduceMotionEnabled, LedgerMotion.allowsAmbientMotion else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.45
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(pulse, forKey: "pulse")
    }
}

/// The dock's second row while a tapped recording runs: cancel, timer and
/// waveform, and confirm. The send circle is the dock's own, pinned over the
/// row's trailing corner, so the row leaves room for it.
@MainActor
final class LedgerVoiceBarView: UIView {
    private let clock: LedgerVoiceClockLabel
    private let strip: LedgerVoiceStripView

    init(recorder: LedgerAgentVoiceRecorder, onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void) {
        clock = LedgerVoiceClockLabel(recorder: recorder, color: .secondaryLabel)
        strip = LedgerVoiceStripView(levels: recorder.levels, fadeUntil: 0.08)
        super.init(frame: .zero)
        let cancel = LedgerAgentAccessory.symbolButton("xmark", size: 15, weight: .medium, color: .secondaryLabel,
                                                       width: 36, height: 40, action: onCancel)
        cancel.accessibilityLabel = String(localized: "取消语音输入")
        cancel.accessibilityIdentifier = "ledger-agent-voice-cancel"
        let confirm = LedgerAgentAccessory.symbolButton("checkmark", size: 16, weight: .medium, color: .label,
                                                        width: 36, height: 40, action: onConfirm)
        confirm.accessibilityLabel = String(localized: "完成，文字放进输入框")
        confirm.accessibilityIdentifier = "ledger-agent-voice-confirm"
        let recording = UIStackView(arrangedSubviews: [LedgerVoiceDotView(), clock])
        recording.spacing = 6
        recording.alignment = .center
        recording.isAccessibilityElement = true
        recording.accessibilityLabel = String(localized: "正在录音")
        strip.heightAnchor.constraint(equalToConstant: 24).isActive = true
        strip.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [cancel, recording, strip, confirm])
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -44),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    var running = false {
        didSet {
            clock.running = running
            strip.running = running
        }
    }
}

/// The floating pill over the dock while the microphone button is held.
/// It is dark in both appearances, like the system's own recording cues.
@MainActor
final class LedgerVoicePillView: UIView {
    private let clock: LedgerVoiceClockLabel
    private let strip: LedgerVoiceStripView

    init(recorder: LedgerAgentVoiceRecorder) {
        clock = LedgerVoiceClockLabel(recorder: recorder, color: UIColor.white.withAlphaComponent(0.72))
        strip = LedgerVoiceStripView(levels: recorder.levels, bar: .white, dot: UIColor.white.withAlphaComponent(0.32))
        super.init(frame: .zero)
        backgroundColor = UIColor(red: 0.08, green: 0.06, blue: 0.05, alpha: 1)
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 7
        layer.shadowOffset = CGSize(width: 0, height: 6)
        let hint = LedgerAgentAccessory.label(String(localized: "松开插入"), size: LedgerType.body, color: UIColor.white.withAlphaComponent(0.92))
        NSLayoutConstraint.activate([
            strip.widthAnchor.constraint(equalToConstant: 96),
            strip.heightAnchor.constraint(equalToConstant: 20),
        ])
        let row = UIStackView(arrangedSubviews: [LedgerVoiceDotView(), strip, clock, hint])
        row.spacing = 10
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 48),
        ])
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "正在录音，松开后文字放进输入框")
        accessibilityIdentifier = "ledger-agent-voice-pill"
    }

    required init?(coder: NSCoder) { nil }

    override var isHidden: Bool {
        didSet {
            clock.running = !isHidden
            strip.running = !isHidden
        }
    }
}

/// What the dock shows while the field itself is held down: a stop circle
/// where the attach button sits, 松开以停止, the waveform, and the send
/// circle dimmed, since letting go puts the words in the field rather than
/// sending them. It lies over the whole dock and takes no touches, so the
/// finger that is holding keeps talking to the field underneath.
@MainActor
final class LedgerVoiceFieldHoldView: UIView {
    private let strip: LedgerVoiceStripView

    init(recorder: LedgerAgentVoiceRecorder) {
        strip = LedgerVoiceStripView(levels: recorder.levels, barWidth: 3, pitch: 5, fadeUntil: 0.15)
        super.init(frame: .zero)
        backgroundColor = .ledgerThemed(.page)
        isUserInteractionEnabled = false

        let stop = UIView()
        stop.backgroundColor = .systemBlue
        stop.layer.cornerRadius = 20
        let square = UIView()
        square.backgroundColor = .white
        square.layer.cornerRadius = 4
        square.layer.cornerCurve = .continuous
        square.translatesAutoresizingMaskIntoConstraints = false
        stop.addSubview(square)
        let hint = LedgerAgentAccessory.label(String(localized: "松开以停止"), size: LedgerType.body, color: .secondaryLabel)
        hint.setContentCompressionResistancePriority(.required, for: .horizontal)
        hint.setContentHuggingPriority(.required, for: .horizontal)
        let send = UIView()
        send.backgroundColor = .ledgerThemed(.well)
        send.layer.cornerRadius = 20
        let arrow = LedgerAgentAccessory.icon("arrow.up", size: 16, weight: .semibold, color: .secondaryLabel)
        arrow.translatesAutoresizingMaskIntoConstraints = false
        send.addSubview(arrow)
        // The waveform at most 120pt wide, against the send circle.
        let room = UIView()
        strip.translatesAutoresizingMaskIntoConstraints = false
        room.addSubview(strip)
        let row = UIStackView(arrangedSubviews: [stop, hint, room, send])
        row.spacing = 10
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let wide = strip.widthAnchor.constraint(equalTo: room.widthAnchor)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            stop.widthAnchor.constraint(equalToConstant: 40),
            stop.heightAnchor.constraint(equalToConstant: 40),
            square.widthAnchor.constraint(equalToConstant: 13),
            square.heightAnchor.constraint(equalToConstant: 13),
            square.centerXAnchor.constraint(equalTo: stop.centerXAnchor),
            square.centerYAnchor.constraint(equalTo: stop.centerYAnchor),
            send.widthAnchor.constraint(equalToConstant: 40),
            send.heightAnchor.constraint(equalToConstant: 40),
            arrow.centerXAnchor.constraint(equalTo: send.centerXAnchor),
            arrow.centerYAnchor.constraint(equalTo: send.centerYAnchor),
            room.heightAnchor.constraint(equalToConstant: 22),
            strip.trailingAnchor.constraint(equalTo: room.trailingAnchor),
            strip.topAnchor.constraint(equalTo: room.topAnchor),
            strip.bottomAnchor.constraint(equalTo: room.bottomAnchor),
            strip.widthAnchor.constraint(lessThanOrEqualToConstant: 120),
            wide,
        ])
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "正在录音，松开后文字放进输入框")
        accessibilityIdentifier = "ledger-agent-voice-field-hold"
    }

    required init?(coder: NSCoder) { nil }

    override var isHidden: Bool {
        didSet { strip.running = !isHidden }
    }
}

// MARK: - The notices over the dock

/// What stands over the dock: the busy hint, the edit banner, the staged
/// files, and what the microphone has to say. Built again only when what it
/// shows changes; it never touches focus, the keyboard or the safe area.
@MainActor
final class LedgerAgentComposerNoticesView: UIView {
    private let model: LedgerAgentChatModel
    private let column = UIStackView()
    private var shown: Inputs?

    private struct Inputs: Equatable {
        let busy: Bool
        let editing: Int?
        let staged: [LedgerAgentAttachment]
        let attaching: Bool
        let attachError: String?
        let failure: LedgerAgentVoiceRecorder.Failure?
        let notice: String?
    }

    /// Whether there is anything to show, so the composer can leave it out.
    static func hasContent(_ model: LedgerAgentChatModel) -> Bool {
        model.sessions.busyElsewhere || model.editedQuestion != nil || !model.conversation.staged.isEmpty
            || model.attaching || model.attachError != nil || model.voice.failure != nil || model.voice.notice != nil
    }

    init(model: LedgerAgentChatModel) {
        self.model = model
        super.init(frame: .zero)
        column.axis = .vertical
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func apply() {
        let inputs = Inputs(busy: model.sessions.busyElsewhere, editing: model.editedQuestion?.number,
                            staged: model.conversation.staged, attaching: model.attaching, attachError: model.attachError,
                            failure: model.voice.failure, notice: model.voice.notice)
        guard inputs != shown else { return }
        shown = inputs
        for view in column.arrangedSubviews { view.removeFromSuperview() }
        if inputs.busy {
            column.addArrangedSubview(inset(LedgerAgentAccessory.label(
                String(localized: "已有 \(LedgerAgentSessions.maximumRunning) 个对话在回答，等其中一个答完再提问"), size: LedgerType.note, color: .secondaryLabel, lines: 0)))
        }
        if let number = inputs.editing { column.addArrangedSubview(editBanner(number)) }
        if !inputs.staged.isEmpty || inputs.attaching || inputs.attachError != nil {
            column.addArrangedSubview(stagedFiles(inputs))
        }
        if let failure = inputs.failure { column.addArrangedSubview(voiceFailure(failure)) }
        if let notice = inputs.notice {
            let line = UIStackView(arrangedSubviews: [
                LedgerAgentAccessory.icon("waveform", size: 12, color: .secondaryLabel),
                LedgerAgentAccessory.label(notice, size: LedgerType.note, color: .secondaryLabel, lines: 2),
            ])
            line.spacing = 8
            line.alignment = .center
            line.isAccessibilityElement = true
            line.accessibilityLabel = notice
            line.accessibilityIdentifier = "ledger-agent-voice-notice"
            column.addArrangedSubview(inset(line))
        }
    }

    /// 6pt in from each side, the content at the leading edge.
    private func inset(_ content: UIView) -> UIView {
        let box = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            content.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -6),
            content.topAnchor.constraint(equalTo: box.topAnchor),
            content.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    private func editBanner(_ number: Int) -> UIView {
        var configuration = UIButton.Configuration.plain()
        configuration.attributedTitle = AttributedString(String(localized: "取消"), attributes: AttributeContainer([
            .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: UIColor.label,
        ]))
        configuration.contentInsets = .zero
        configuration.background.backgroundColorTransformer = UIConfigurationColorTransformer { _ in .clear }
        let cancel = UIButton(configuration: configuration)
        cancel.configurationUpdateHandler = { $0.alpha = $0.isHighlighted ? 0.6 : 1 }
        cancel.accessibilityLabel = String(localized: "取消编辑")
        cancel.accessibilityIdentifier = "ledger-agent-edit-cancel"
        cancel.addAction(UIAction { [weak model] _ in model?.cancelEditing() }, for: .touchUpInside)
        cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        let dot = LedgerAgentAccessory.label("·", size: LedgerType.note, color: .secondaryLabel)
        dot.isAccessibilityElement = false
        let title = LedgerAgentAccessory.label(String(localized: "正在编辑第 \(number) 个问题"), size: LedgerType.note, color: .secondaryLabel)
        let line = UIStackView(arrangedSubviews: [
            LedgerAgentAccessory.icon("pencil", size: 11, weight: .semibold, color: .secondaryLabel), title, dot, cancel,
        ])
        line.spacing = 6
        line.alignment = .center
        line.accessibilityIdentifier = "ledger-agent-edit-banner"
        return inset(line)
    }

    private func stagedFiles(_ inputs: Inputs) -> UIView {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        scroll.accessibilityIdentifier = "ledger-agent-staged"
        let row = UIStackView()
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        for file in inputs.staged {
            row.addArrangedSubview(LedgerAgentAttachmentChipView(file: file, onPreview: { [weak model] in
                model?.previewAttachment(file)
            }, onRemove: { [weak model] in
                model?.conversation.unstage(file.id)
            }))
        }
        if inputs.attaching {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            let line = UIStackView(arrangedSubviews: [
                spinner, LedgerAgentAccessory.label(String(localized: "正在读取附件…"), size: LedgerType.note, color: .secondaryLabel),
            ])
            line.spacing = 6
            line.alignment = .center
            line.isLayoutMarginsRelativeArrangement = true
            line.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
            line.heightAnchor.constraint(equalToConstant: 44).isActive = true
            row.addArrangedSubview(line)
        }
        if let error = inputs.attachError {
            let button = UIButton(type: .custom)
            let line = UIStackView(arrangedSubviews: [
                LedgerAgentAccessory.icon("exclamationmark.circle", size: 12.5, color: .ledgerThemed(.expense)),
                LedgerAgentAccessory.label(error, size: LedgerType.note, color: .ledgerThemed(.expense), lines: 2),
            ])
            line.spacing = 8
            line.alignment = .center
            line.isUserInteractionEnabled = false
            line.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                line.topAnchor.constraint(equalTo: button.topAnchor),
                line.bottomAnchor.constraint(equalTo: button.bottomAnchor),
                button.widthAnchor.constraint(lessThanOrEqualToConstant: 260),
            ])
            button.accessibilityLabel = error
            button.accessibilityHint = String(localized: "轻点关闭")
            button.addAction(UIAction { [weak model] _ in model?.attachError = nil }, for: .touchUpInside)
            row.addArrangedSubview(button)
        }
        return scroll
    }

    private func voiceFailure(_ failure: LedgerAgentVoiceRecorder.Failure) -> UIView {
        let button = UIButton(type: .custom)
        let line = UIStackView(arrangedSubviews: [
            LedgerAgentAccessory.icon("mic.slash", size: 12.5, color: .ledgerThemed(.expense)),
            LedgerAgentAccessory.label(failure.message, size: LedgerType.note, color: .ledgerThemed(.expense), lines: 2),
        ])
        line.spacing = 8
        line.alignment = .center
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 6),
            line.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: -6),
            line.topAnchor.constraint(equalTo: button.topAnchor),
            line.bottomAnchor.constraint(equalTo: button.bottomAnchor),
        ])
        button.accessibilityLabel = failure.message
        button.accessibilityHint = failure.opensSettings ? String(localized: "轻点打开系统设置") : String(localized: "轻点关闭")
        button.accessibilityIdentifier = "ledger-agent-voice-error"
        button.addAction(UIAction { [weak model] _ in
            if failure.opensSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            model?.voice.dismissFailure()
        }, for: .touchUpInside)
        return button
    }
}

/// A file staged for the next question: its symbol, name and size, a tap to
/// preview it, and a cross that takes it off.
@MainActor
final class LedgerAgentAttachmentChipView: UIView {
    init(file: LedgerAgentAttachment, onPreview: @escaping () -> Void, onRemove: @escaping () -> Void) {
        super.init(frame: .zero)
        backgroundColor = .ledgerThemed(.sunken)
        layer.cornerCurve = .continuous
        let name = LedgerAgentAccessory.label(file.name, size: LedgerType.note, color: .label)
        name.lineBreakMode = .byTruncatingMiddle
        let detail = LedgerAgentAccessory.label(file.detail, size: LedgerType.note, color: .secondaryLabel)
        let text = UIStackView(arrangedSubviews: [name, detail])
        text.axis = .vertical
        text.spacing = 1
        text.alignment = .leading
        text.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        let icon = LedgerAgentAccessory.icon(file.symbol, size: 14, color: .secondaryLabel)
        for view in [icon, name, detail] { view.isAccessibilityElement = false }
        text.isAccessibilityElement = false
        let remove = LedgerAgentAccessory.symbolButton("xmark", size: 10, weight: .semibold, color: .secondaryLabel,
                                                       width: 28, height: 28, action: onRemove)
        remove.accessibilityLabel = String(localized: "移除 \(file.name)")
        let row = UIStackView(arrangedSubviews: [icon, text, remove])
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let preview = UIButton(type: .custom)
        preview.backgroundColor = .clear
        preview.accessibilityLabel = file.name
        preview.accessibilityHint = String(localized: "轻点预览附件")
        preview.accessibilityIdentifier = "ledger-agent-attachment-preview"
        preview.addAction(UIAction { _ in onPreview() }, for: .touchUpInside)
        preview.translatesAutoresizingMaskIntoConstraints = false
        addSubview(preview)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            preview.leadingAnchor.constraint(equalTo: leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: remove.leadingAnchor),
            preview.topAnchor.constraint(equalTo: topAnchor),
            preview.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

// MARK: - The second row

/// The dock's second row: the recording bar while dictating, otherwise the
/// model and thinking chip with the context meter.
@MainActor
final class LedgerAgentComposerSecondRowView: UIView {
    private let model: LedgerAgentChatModel
    private let quick: LedgerAgentQuickSwitchView
    private let voiceBar: LedgerVoiceBarView
    private var quickTrailing: NSLayoutConstraint!

    /// The dock's corner buttons at this row's end.
    var trailingRoom: CGFloat = LedgerAgentComposerView.reserve {
        didSet { quickTrailing.constant = -trailingRoom }
    }

    init(model: LedgerAgentChatModel) {
        self.model = model
        quick = LedgerAgentQuickSwitchView { [weak model] in model?.present(.settings(modelOnly: false)) }
        voiceBar = LedgerVoiceBarView(recorder: model.voice, onCancel: { [weak model] in model?.cancelVoice() },
                                      onConfirm: { [weak model] in Task { await model?.commitVoice() } })
        super.init(frame: .zero)
        // The chip's menu takes the focus when it opens, which would fold the
        // row with it: a touch holds it open.
        quick.onTouch = { [weak model] in model?.rowPinned = true }
        let reserve = LedgerAgentComposerView.reserve
        for view in [quick, voiceBar] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: reserve),
                view.topAnchor.constraint(equalTo: topAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
                view.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            ])
        }
        quickTrailing = quick.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -reserve)
        quickTrailing.isActive = true
        voiceBar.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        apply()
    }

    required init?(coder: NSCoder) { nil }

    func apply() {
        let docked = model.voiceDocked
        voiceBar.isHidden = !docked
        voiceBar.running = docked
        quick.isHidden = docked
        quick.apply(usage: model.conversation.usage)
    }
}

/// The model chip, and its thinking half, each a menu; and the context meter
/// once the conversation's usage is known.
@MainActor
final class LedgerAgentQuickSwitchView: UIView {
    private let settings = LedgerAgentSettings.shared
    private let manage: () -> Void
    private let modelButton = UIButton(type: .system)
    private let thinkingButton = UIButton(type: .system)
    private let meter = LedgerAgentContextMeterView()
    private var watch: AnyCancellable?
    var onTouch: (() -> Void)?

    init(manage: @escaping () -> Void) {
        self.manage = manage
        super.init(frame: .zero)
        let chip = UIView()
        // A tint rather than the sunken fill, which is what the dock itself
        // is drawn in before iOS 26.
        chip.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.1)
        chip.layer.cornerRadius = 16
        chip.layer.cornerCurve = .continuous
        chip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chip)
        meter.translatesAutoresizingMaskIntoConstraints = false
        addSubview(meter)
        let halves = UIStackView(arrangedSubviews: [modelButton, thinkingButton])
        halves.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(halves)
        NSLayoutConstraint.activate([
            chip.leadingAnchor.constraint(equalTo: leadingAnchor),
            chip.centerYAnchor.constraint(equalTo: centerYAnchor),
            chip.trailingAnchor.constraint(lessThanOrEqualTo: meter.leadingAnchor, constant: -6),
            halves.leadingAnchor.constraint(equalTo: chip.leadingAnchor),
            halves.trailingAnchor.constraint(equalTo: chip.trailingAnchor),
            halves.topAnchor.constraint(equalTo: chip.topAnchor),
            halves.bottomAnchor.constraint(equalTo: chip.bottomAnchor),
            meter.trailingAnchor.constraint(equalTo: trailingAnchor),
            meter.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        for (button, leading, trailing) in [(modelButton, 12.0, 4.0), (thinkingButton, 4.0, 12.0)] {
            var configuration = UIButton.Configuration.plain()
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: leading, bottom: 0, trailing: trailing)
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.background.backgroundColorTransformer = UIConfigurationColorTransformer { _ in .clear }
            button.configuration = configuration
            button.showsMenuAsPrimaryAction = true
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            button.addAction(UIAction { [weak self] _ in self?.onTouch?() }, for: .touchDown)
            button.addAction(UIAction { [weak self] _ in self?.onTouch?() }, for: .menuActionTriggered)
        }
        // A long model name gives way before the effort does.
        modelButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        thinkingButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        modelButton.accessibilityIdentifier = "ledger-agent-quick-model"
        thinkingButton.accessibilityIdentifier = "ledger-agent-quick-thinking"
        modelButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.modelItems() ?? [])
        }])
        thinkingButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.thinkingItems() ?? [])
        }])
        watch = settings.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.applyTitles() }
        }
        applyTitles()
    }

    required init?(coder: NSCoder) { nil }

    func apply(usage: LedgerAgentUsage?) {
        meter.apply(usage)
        applyTitles()
    }

    private func applyTitles() {
        set(modelButton, settings.modelTitle, color: .label)
        modelButton.accessibilityLabel = String(localized: "模型：\(settings.modelTitle)")
        let thinking = settings.effectiveThinking.title
        set(thinkingButton, thinking, color: .secondaryLabel)
        thinkingButton.accessibilityLabel = String(localized: "思考强度：\(thinking)")
    }

    private func set(_ button: UIButton, _ title: String, color: UIColor) {
        guard var configuration = button.configuration else { return }
        let text = AttributedString(title, attributes: AttributeContainer([
            .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: color,
        ]))
        guard configuration.attributedTitle != text else { return }
        configuration.attributedTitle = text
        configuration.baseForegroundColor = color
        button.configuration = configuration
    }

    private func modelItems() -> [UIMenuElement] {
        let settings = self.settings
        let manage = self.manage
        let current = LedgerAgentSettings.identity(settings.choice)
        var first: [UIMenuElement] = []
        if !settings.currentIsFavorite {
            let action = UIAction(title: settings.modelTitle, subtitle: settings.providerTitle, state: .on) { _ in }
            first.append(action)
        }
        for favorite in settings.favorites {
            let provider = settings.providerTitle(for: favorite.choice.provider)
            let subtitle = settings.hasKey(for: favorite.choice.provider) ? provider : String(localized: "\(provider) · 未保存 Key")
            first.append(UIAction(title: favorite.title, subtitle: subtitle, state: favorite.id == current ? .on : .off) { _ in
                settings.select(favorite: favorite)
                if !settings.hasKey { manage() }
            })
        }
        let heading = settings.favorites.isEmpty ? String(localized: "当前模型") : String(localized: "收藏")
        let starred = settings.currentIsFavorite
        let star = UIAction(title: starred ? String(localized: "取消收藏当前模型") : String(localized: "收藏当前模型"),
                            image: UIImage(systemName: starred ? "star.slash" : "star")) { _ in
            settings.toggleFavoriteForCurrent()
        }
        let open = UIAction(title: String(localized: "Pilot 设置…"), image: UIImage(systemName: "slider.horizontal.3")) { _ in manage() }
        return [UIMenu(title: heading, options: .displayInline, children: first),
                UIMenu(options: .displayInline, children: [star, open])]
    }

    private func thinkingItems() -> [UIMenuElement] {
        let settings = self.settings
        let current = settings.effectiveThinking
        let levels = settings.supportedThinking.reversed().map { level in
            UIAction(title: level.title, state: level == current ? .on : .off) { _ in settings.select(thinking: level) }
        }
        var items: [UIMenuElement] = [UIMenu(options: [.displayInline, .singleSelection], children: levels)]
        if settings.thinkingIsAssumed {
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(title: String(localized: "这个模型是否支持推理无从得知，不支持时由服务端忽略"), attributes: .disabled) { _ in },
            ]))
        }
        return items
    }
}

/// How full the conversation's context is: a ring and the percent, which
/// warns from 80%. A tap shows the token counts.
@MainActor
final class LedgerAgentContextMeterView: UIControl, UIPopoverPresentationControllerDelegate {
    private let track = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let label = UILabel()
    private var usage: LedgerAgentUsage?
    private var percent = 0

    /// From here on the meter warns that the conversation is nearly full.
    static let warningPercent = 80

    override init(frame: CGRect) {
        super.init(frame: frame)
        let ringView = UIView()
        ringView.isUserInteractionEnabled = false
        let path = UIBezierPath(arcCenter: CGPoint(x: 6, y: 6), radius: 6, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        for shape in [track, ring] {
            shape.path = path
            shape.fillColor = nil
            shape.lineWidth = 2
            shape.lineCap = .round
            ringView.layer.addSublayer(shape)
        }
        label.font = LedgerAgentRowType.mono(LedgerType.note)
        let row = UIStackView(arrangedSubviews: [ringView, label])
        row.spacing = 4
        row.alignment = .center
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            ringView.widthAnchor.constraint(equalToConstant: 12),
            ringView.heightAnchor.constraint(equalToConstant: 12),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            heightAnchor.constraint(greaterThanOrEqualTo: row.heightAnchor, constant: 10),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        accessibilityIdentifier = "ledger-agent-context-meter"
        isAccessibilityElement = true
        accessibilityTraits = .button
        addAction(UIAction { [weak self] _ in self?.showDetail() }, for: .touchUpInside)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerAgentContextMeterView, _) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }

    func apply(_ usage: LedgerAgentUsage?) {
        guard let usage, let fraction = usage.fraction else {
            isHidden = true
            self.usage = nil
            return
        }
        isHidden = false
        guard usage != self.usage else { return }
        self.usage = usage
        percent = Int((fraction * 100).rounded())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.strokeEnd = CGFloat(fraction)
        CATransaction.commit()
        label.text = "\(percent)%"
        accessibilityLabel = String(localized: "上下文已用 \(percent)%")
        paint()
    }

    private func paint() {
        // From the percent shown, so "80%" is never drawn in the calm tint.
        let tint: UIColor = percent >= Self.warningPercent ? .ledgerThemed(.expense) : .secondaryLabel
        label.textColor = tint
        track.strokeColor = UIColor.secondaryLabel.withAlphaComponent(0.2).resolvedColor(with: traitCollection).cgColor
        ring.strokeColor = tint.resolvedColor(with: traitCollection).cgColor
    }

    private func showDetail() {
        guard let usage, let host = LedgerAgentAccessory.controller(of: self) else { return }
        let detail = UIViewController()
        let text = LedgerAgentAccessory.label(
            String(localized: "上下文已用 \(percent)% · \(usage.contextTokens.formatted()) / \(usage.contextWindow.formatted()) tokens"),
            size: LedgerType.note, color: .label, lines: 0)
        text.translatesAutoresizingMaskIntoConstraints = false
        detail.view.addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: detail.view.leadingAnchor, constant: 14),
            text.trailingAnchor.constraint(equalTo: detail.view.trailingAnchor, constant: -14),
            text.topAnchor.constraint(equalTo: detail.view.safeAreaLayoutGuide.topAnchor, constant: 10),
        ])
        let fits = text.systemLayoutSizeFitting(CGSize(width: 300, height: 0), withHorizontalFittingPriority: .fittingSizeLevel,
                                                verticalFittingPriority: .fittingSizeLevel)
        detail.preferredContentSize = CGSize(width: min(fits.width, 300) + 28, height: fits.height + 20)
        detail.modalPresentationStyle = .popover
        detail.popoverPresentationController?.sourceView = self
        detail.popoverPresentationController?.sourceRect = bounds
        detail.popoverPresentationController?.delegate = self
        host.present(detail, animated: true)
    }

    nonisolated func adaptivePresentationStyle(for controller: UIPresentationController,
                                               traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }
}
#endif
