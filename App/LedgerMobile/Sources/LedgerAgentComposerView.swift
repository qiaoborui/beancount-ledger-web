#if os(iOS)
import SwiftUI
import UIKit

// MARK: - SwiftUI leaves

/// What stands over the dock: the busy hint, the edit banner, the staged
/// files, and what the microphone has to say. Drawn by SwiftUI, from the
/// model, and placed by UIKit; it never touches focus, the keyboard or the
/// safe area.
struct LedgerAgentComposerNotices: View {
    @ObservedObject var model: LedgerAgentChatModel

    /// Whether there is anything to show, so UIKit can leave the row out.
    @MainActor static func hasContent(_ model: LedgerAgentChatModel) -> Bool {
        model.sessions.busyElsewhere || model.editedQuestion != nil || !model.conversation.staged.isEmpty
            || model.attaching || model.attachError != nil || model.voice.failure != nil || model.voice.notice != nil
    }

    var body: some View {
        VStack(spacing: 8) {
            if model.sessions.busyElsewhere {
                Text("另一个对话正在回答，答完后才能在这里提问")
                    .balancedFont(size: 12).foregroundStyle(LedgerAgentPalette.meta)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
            }
            if model.editedQuestion != nil { editBanner }
            if !model.conversation.staged.isEmpty || model.attaching || model.attachError != nil { stagedFiles }
            if let failure = model.voice.failure { voiceFailureNotice(failure) }
            if let notice = model.voice.notice { voiceNotice(notice) }
        }
    }

    private var editBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "pencil").font(.system(size: 11, weight: .semibold))
            Text("正在编辑第 \(model.editedQuestion?.number ?? 0) 个问题")
            Text("·").accessibilityHidden(true)
            Button("取消") { model.cancelEditing() }
                .buttonStyle(.plain)
                .foregroundStyle(LedgerAgentPalette.ink)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
                .accessibilityLabel("取消编辑")
                .accessibilityIdentifier("ledger-agent-edit-cancel")
        }
        .balancedFont(size: 12).foregroundStyle(LedgerAgentPalette.meta)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("ledger-agent-edit-banner")
    }

    private var stagedFiles: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.conversation.staged) { file in
                    LedgerAgentAttachmentChip(name: file.name, symbol: file.symbol, detail: file.detail) {
                        model.conversation.unstage(file.id)
                    }
                }
                if model.attaching {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在读取附件…").balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.meta)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 44)
                }
                if let error = model.attachError {
                    Button { model.attachError = nil } label: {
                        Label(error, systemImage: "exclamationmark.circle")
                            .balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.expense)
                            .lineLimit(2)
                            .frame(maxWidth: 260, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("轻点关闭")
                }
            }
            .padding(.horizontal, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier("ledger-agent-staged")
    }

    private func voiceFailureNotice(_ failure: LedgerAgentVoiceRecorder.Failure) -> some View {
        Button {
            if failure.opensSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            model.voice.dismissFailure()
        } label: {
            Label(failure.message, systemImage: "mic.slash")
                .balancedFont(size: 12.5).foregroundStyle(LedgerAgentPalette.expense)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
        .accessibilityHint(failure.opensSettings ? "轻点打开系统设置" : "轻点关闭")
        .accessibilityIdentifier("ledger-agent-voice-error")
    }

    /// Says a long recording was split, so the user knows why the recognizer
    /// paused and that nothing already said is missing.
    private func voiceNotice(_ notice: String) -> some View {
        Label(notice, systemImage: "waveform")
            .balancedFont(size: 12)
            .foregroundStyle(LedgerAgentPalette.meta)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .accessibilityIdentifier("ledger-agent-voice-notice")
    }
}

/// The dock's second row: the recording bar while dictating, otherwise the
/// model and thinking chip with the context meter.
struct LedgerAgentComposerSecondRow: View {
    @ObservedObject var model: LedgerAgentChatModel

    var body: some View {
        Group {
            if model.voiceDocked {
                LedgerVoiceBar(recorder: model.voice, onCancel: { model.cancelVoice() },
                               onConfirm: { Task { await model.commitVoice() } })
                    .frame(minHeight: 40)
                    .padding(.leading, LedgerAgentComposerView.reserve)
            } else {
                LedgerAgentQuickSwitch(usage: model.conversation.usage) { model.present(.settings(modelOnly: false)) }
                    .frame(minHeight: 40)
                    .padding(.leading, LedgerAgentComposerView.reserve)
                    .padding(.trailing, LedgerAgentComposerView.reserve)
                    // The chip's menu takes the focus when it opens, which
                    // would fold the row with it: a touch holds it open.
                    .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in model.rowPinned = true })
            }
        }
    }
}

// MARK: - The field

/// A text view that reads Return on a hardware keyboard: Return sends, and
/// Shift-Return is a newline.
final class LedgerAgentComposerTextView: UITextView {
    var onReturn: (() -> Void)?
    var onShiftReturn: (() -> Void)?

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            guard let key = press.key, key.keyCode == .keyboardReturnOrEnter else { continue }
            if key.modifierFlags.contains(.shift) {
                onShiftReturn?()
                break
            }
            if markedTextRange == nil {
                onReturn?()
                return
            }
        }
        super.pressesBegan(presses, with: event)
    }
}

/// The microphone: a touch target the press gesture records from, which
/// VoiceOver activates with a double tap.
final class LedgerAgentVoiceButton: UIView {
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }
}

// MARK: - The dock

/// 账本助手's composer, laid out by UIKit. At rest it is one floating row:
/// the attach button, the field and the solid send circle inside one glass
/// capsule. With something to send it grows a second row under the field with
/// the model chip, and the field takes the first row's whole width. The attach
/// button and the send circle are pinned to the bottom corners in both states,
/// so they never move and always sit on the dock's last row. What stands over
/// the dock (hints, the edit banner, attachment chips) stays outside it.
///
/// The view knows nothing of the keyboard: its owner pins it to the keyboard
/// layout guide.
@MainActor
final class LedgerAgentComposerView: UIView, UITextViewDelegate {
    /// A corner button's 40pt and the row's 4pt gap beside it.
    nonisolated static let reserve: CGFloat = 44
    /// One row of the dock: the 42pt field and 5pt above and below it; the
    /// dock's corner radius is half of it.
    nonisolated static let dockHeight: CGFloat = 52
    /// The keyboard's own spring (UIKit's keyboard curve), so what moves with
    /// the keyboard moves in step with it.
    static var spring: UISpringTimingParameters {
        UISpringTimingParameters(mass: 3, stiffness: 1000, damping: 500, initialVelocity: .zero)
    }

    private let model: LedgerAgentChatModel
    /// Laid out again, in the same animation, when the dock changes size.
    weak var layoutHost: UIView?

    private let column = UIStackView()
    private let noticesHost: UIView
    private let dock = UIView()
    private let dockBackground: UIView
    private let dockContent = UIStackView()
    private let fieldRow = UIStackView()
    private let textView = LedgerAgentComposerTextView()
    private let hintLabel = UILabel()
    private let pressOverlay = UIView()
    private let ghostButton = UIButton(type: .system)
    private let voiceButton = LedgerAgentVoiceButton()
    private let voiceIcon = UIImageView()
    private let secondRowHost: UIView
    private let attachButton = UIButton(type: .system)
    private let sendButton = UIButton(type: .system)
    private let sendIcon = UIImageView()
    private let fieldHoldHost: UIView
    private let pillHost: UIView
    private var textHeight: NSLayoutConstraint!
    private var lastExpanded: Bool?
    private var lastSendRest: Bool?
    private var lastSendRunning: Bool?
    private var applying = false

    private var bodyFont: UIFont { UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 15)) }
    private var cornerRadius: CGFloat { Self.dockHeight / 2 }
    /// One line of the field: the line and 11pt above and below it, as
    /// SwiftUI's field was. The dock's 52pt is the rounder figure its corner
    /// is drawn from.
    private var oneLine: CGFloat {
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        return ceil((bodyFont.lineHeight + 22) * scale) / scale
    }

    init(model: LedgerAgentChatModel) {
        self.model = model
        noticesHost = ledgerAgentLeaf(LedgerAgentComposerNotices(model: model), model: model)
        secondRowHost = ledgerAgentLeaf(LedgerAgentComposerSecondRow(model: model), model: model)
        fieldHoldHost = ledgerAgentLeaf(LedgerVoiceFieldHold(recorder: model.voice), model: model)
        pillHost = ledgerAgentLeaf(LedgerVoicePill(recorder: model.voice), model: model)
        if #available(iOS 26.0, *) {
            let effect = UIVisualEffectView(effect: UIGlassEffect())
            effect.cornerConfiguration = .corners(radius: .fixed(Self.dockHeight / 2))
            dockBackground = effect
        } else {
            dockBackground = UIView()
        }
        super.init(frame: .zero)
        build()
        registerTraitObservers()
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Building

    private func build() {
        backgroundColor = .clear
        accessibilityIdentifier = "ledger-agent-composer"

        column.axis = .vertical
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        column.addArrangedSubview(noticesHost)
        column.addArrangedSubview(dock)

        // The dock: glass on iOS 26, the sunken well before it.
        dockBackground.translatesAutoresizingMaskIntoConstraints = false
        dock.addSubview(dockBackground)
        if !LedgerGlass.isAvailable {
            dockBackground.backgroundColor = .ledgerThemed(.sunken)
            dockBackground.layer.cornerRadius = cornerRadius
            dockBackground.layer.cornerCurve = .continuous
            dockBackground.layer.borderWidth = 1
            dockBackground.layer.borderColor = UIColor.separator.cgColor
        }
        NSLayoutConstraint.activate([
            dockBackground.leadingAnchor.constraint(equalTo: dock.leadingAnchor),
            dockBackground.trailingAnchor.constraint(equalTo: dock.trailingAnchor),
            dockBackground.topAnchor.constraint(equalTo: dock.topAnchor),
            dockBackground.bottomAnchor.constraint(equalTo: dock.bottomAnchor),
        ])
        let glassHost: UIView = (dockBackground as? UIVisualEffectView)?.contentView ?? dockBackground

        dockContent.axis = .vertical
        dockContent.spacing = 4
        dockContent.translatesAutoresizingMaskIntoConstraints = false
        glassHost.addSubview(dockContent)
        NSLayoutConstraint.activate([
            dockContent.leadingAnchor.constraint(equalTo: glassHost.leadingAnchor, constant: 5),
            dockContent.trailingAnchor.constraint(equalTo: glassHost.trailingAnchor, constant: -5),
            dockContent.topAnchor.constraint(equalTo: glassHost.topAnchor, constant: 5),
            dockContent.bottomAnchor.constraint(equalTo: glassHost.bottomAnchor, constant: -5),
        ])

        // First row: the field, the suggestion's edit button, the microphone.
        fieldRow.axis = .horizontal
        fieldRow.alignment = .bottom
        fieldRow.spacing = 4
        // The corner buttons' room on either side, as the row's margins so
        // the 4pt spacing stays between the row's own controls.
        fieldRow.isLayoutMarginsRelativeArrangement = true
        fieldRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: Self.reserve, bottom: 0, trailing: Self.reserve)
        buildField()
        buildButtons()
        fieldRow.addArrangedSubview(textView)
        fieldRow.addArrangedSubview(ghostButton)
        fieldRow.addArrangedSubview(voiceButton)
        dockContent.addArrangedSubview(fieldRow)
        dockContent.addArrangedSubview(secondRowHost)
        secondRowHost.isHidden = true

        // The corner buttons float over the rows, on the dock's last one.
        for button in [attachButton, sendButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            glassHost.addSubview(button)
        }
        NSLayoutConstraint.activate([
            attachButton.leadingAnchor.constraint(equalTo: glassHost.leadingAnchor, constant: 5),
            attachButton.bottomAnchor.constraint(equalTo: glassHost.bottomAnchor, constant: -5),
            attachButton.widthAnchor.constraint(equalToConstant: 40),
            attachButton.heightAnchor.constraint(equalToConstant: 40),
            sendButton.trailingAnchor.constraint(equalTo: glassHost.trailingAnchor, constant: -5),
            sendButton.bottomAnchor.constraint(equalTo: glassHost.bottomAnchor, constant: -5),
            sendButton.widthAnchor.constraint(equalToConstant: 40),
            sendButton.heightAnchor.constraint(equalToConstant: 40),
        ])

        // A hold on the field records; its bar covers the dock.
        fieldHoldHost.translatesAutoresizingMaskIntoConstraints = false
        fieldHoldHost.isHidden = true
        fieldHoldHost.alpha = 0
        fieldHoldHost.layer.cornerRadius = cornerRadius
        fieldHoldHost.layer.cornerCurve = .continuous
        fieldHoldHost.clipsToBounds = true
        fieldHoldHost.isUserInteractionEnabled = false
        glassHost.addSubview(fieldHoldHost)
        NSLayoutConstraint.activate([
            fieldHoldHost.leadingAnchor.constraint(equalTo: glassHost.leadingAnchor),
            fieldHoldHost.trailingAnchor.constraint(equalTo: glassHost.trailingAnchor),
            fieldHoldHost.topAnchor.constraint(equalTo: glassHost.topAnchor),
            fieldHoldHost.bottomAnchor.constraint(equalTo: glassHost.bottomAnchor),
        ])

        // The held microphone's pill, over the dock so it moves nothing.
        pillHost.translatesAutoresizingMaskIntoConstraints = false
        pillHost.isHidden = true
        pillHost.isUserInteractionEnabled = false
        addSubview(pillHost)
        NSLayoutConstraint.activate([
            pillHost.centerXAnchor.constraint(equalTo: dock.centerXAnchor),
            pillHost.topAnchor.constraint(equalTo: dock.topAnchor, constant: -60),
        ])
    }

    private func buildField() {
        textView.delegate = self
        textView.backgroundColor = .clear
        textView.font = bodyFont
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = .label
        textView.textContainerInset = UIEdgeInsets(top: 11, left: 0, bottom: 11, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        textView.returnKeyType = .send
        textView.enablesReturnKeyAutomatically = false
        textView.accessibilityIdentifier = "ledger-agent-input"
        textView.onReturn = { [weak self] in self?.model.submit() }
        textView.onShiftReturn = { [weak self] in self?.model.newlineRequested = true }
        textView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textHeight = textView.heightAnchor.constraint(equalToConstant: oneLine)
        textHeight.isActive = true

        hintLabel.font = bodyFont
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.numberOfLines = 1
        hintLabel.isUserInteractionEnabled = false
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.isAccessibilityElement = false
        textView.addSubview(hintLabel)
        NSLayoutConstraint.activate([
            hintLabel.leadingAnchor.constraint(equalTo: textView.frameLayoutGuide.leadingAnchor),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: textView.frameLayoutGuide.trailingAnchor),
            hintLabel.topAnchor.constraint(equalTo: textView.topAnchor, constant: 11),
        ])

        // At rest the field answers a tap by taking the focus and a hold by
        // recording until the finger lifts. Once focused it is left to the
        // system, whose own hold moves the cursor.
        let press = UILongPressGestureRecognizer(target: self, action: #selector(fieldPressed(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        pressOverlay.addGestureRecognizer(press)
        pressOverlay.isAccessibilityElement = false
        pressOverlay.translatesAutoresizingMaskIntoConstraints = false
        textView.addSubview(pressOverlay)
        NSLayoutConstraint.activate([
            pressOverlay.leadingAnchor.constraint(equalTo: textView.frameLayoutGuide.leadingAnchor),
            pressOverlay.trailingAnchor.constraint(equalTo: textView.frameLayoutGuide.trailingAnchor),
            pressOverlay.topAnchor.constraint(equalTo: textView.frameLayoutGuide.topAnchor),
            pressOverlay.bottomAnchor.constraint(equalTo: textView.frameLayoutGuide.bottomAnchor),
        ])
    }

    private func buildButtons() {
        var attach = UIButton.Configuration.plain()
        attach.image = UIImage(systemName: "plus")
        // The medium scale SwiftUI draws a symbol at for the same font size;
        // a button's own default drew it a size larger.
        attach.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium, scale: .medium)
        attach.baseForegroundColor = .label
        attachButton.configuration = attach
        attachButton.showsMenuAsPrimaryAction = true
        attachButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.attachMenuItems() ?? [])
        }])
        attachButton.accessibilityLabel = String(localized: "添加附件")
        attachButton.accessibilityIdentifier = "ledger-agent-attach"

        sendButton.backgroundColor = .label
        sendButton.layer.cornerRadius = 20
        sendButton.layer.cornerCurve = .continuous
        sendIcon.tintColor = .ledgerThemed(.page)
        sendIcon.isUserInteractionEnabled = false
        sendIcon.translatesAutoresizingMaskIntoConstraints = false
        sendButton.addSubview(sendIcon)
        NSLayoutConstraint.activate([
            sendIcon.centerXAnchor.constraint(equalTo: sendButton.centerXAnchor),
            sendIcon.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
        ])
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        sendButton.addTarget(self, action: #selector(sendDown), for: [.touchDown, .touchDragEnter])
        sendButton.addTarget(self, action: #selector(sendUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        sendButton.accessibilityIdentifier = "ledger-agent-send"

        var ghost = UIButton.Configuration.plain()
        ghost.image = UIImage(systemName: "text.insert")
        ghost.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium, scale: .medium)
        ghost.baseForegroundColor = .secondaryLabel
        ghostButton.configuration = ghost
        ghostButton.addTarget(self, action: #selector(ghostTapped), for: .touchUpInside)
        ghostButton.accessibilityIdentifier = "ledger-agent-ghost-edit"
        ghostButton.isHidden = true
        NSLayoutConstraint.activate([
            ghostButton.widthAnchor.constraint(equalToConstant: 32),
            ghostButton.heightAnchor.constraint(equalToConstant: 40),
        ])

        // One button for both ways in: a tap starts a recording the dock keeps
        // until it is confirmed, and holding records only while the finger is
        // down. Recording starts on touch-down either way, so no first word
        // is lost to the decision.
        voiceIcon.image = UIImage(systemName: "mic", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        voiceIcon.tintColor = .secondaryLabel
        voiceIcon.translatesAutoresizingMaskIntoConstraints = false
        voiceButton.addSubview(voiceIcon)
        NSLayoutConstraint.activate([
            voiceIcon.centerXAnchor.constraint(equalTo: voiceButton.centerXAnchor),
            voiceIcon.centerYAnchor.constraint(equalTo: voiceButton.centerYAnchor),
            voiceButton.widthAnchor.constraint(equalToConstant: 36),
            voiceButton.heightAnchor.constraint(equalToConstant: 40),
        ])
        let press = UILongPressGestureRecognizer(target: self, action: #selector(voicePressed(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        voiceButton.addGestureRecognizer(press)
        voiceButton.isAccessibilityElement = true
        voiceButton.accessibilityTraits = .button
        voiceButton.accessibilityLabel = String(localized: "语音输入")
        voiceButton.accessibilityHint = String(localized: "双击开始录音，再点完成")
        voiceButton.accessibilityIdentifier = "ledger-agent-voice"
        voiceButton.onActivate = { [weak self] in self?.model.startVoice(mode: .dock) }
    }

    // MARK: Actions

    private func attachMenuItems() -> [UIMenuElement] {
        var items: [UIMenuElement] = [
            UIAction(title: String(localized: "选择文件（CSV、Excel、PDF）"), image: UIImage(systemName: "doc")) { [weak self] _ in
                self?.model.present(.files)
            },
            UIAction(title: String(localized: "从相册选截图或照片"), image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
                self?.model.present(.photos)
            },
        ]
        if LedgerCameraPicker.isAvailable {
            items.append(UIAction(title: String(localized: "拍照"), image: UIImage(systemName: "camera")) { [weak self] _ in
                self?.model.present(.camera)
            })
        }
        // Bills shared into Ledger from another app wait in the import inbox;
        // the assistant can reconcile them from there.
        if !model.inboxItems.isEmpty {
            let inbox = model.inboxItems.map { item in
                UIAction(title: item.name) { [weak self] _ in self?.model.attach([.inbox(item)]) }
            }
            items.append(UIMenu(title: String(localized: "待导入收件箱里的账单"), image: UIImage(systemName: "tray"), children: inbox))
        }
        return items
    }

    @objc private func sendTapped() { model.sendOrStop() }

    @objc private func sendDown() { setSendPressed(true) }

    @objc private func sendUp() { setSendPressed(false) }

    private func setSendPressed(_ pressed: Bool) {
        let rest = model.sendIsResting
        let scale: CGFloat = pressed ? 0.92 : (rest ? 0.92 : 1)
        UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.sendButton.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }

    @objc private func ghostTapped() {
        guard let ghost = model.ghost else { return }
        // Puts the suggestion in the field for editing; the send button
        // sends it as it is.
        model.draft = ghost
        model.setFieldFocus(true)
    }

    @objc private func fieldPressed(_ press: UILongPressGestureRecognizer) {
        switch press.state {
        case .began:
            fieldPressOrigin = press.location(in: self)
            model.fieldPressBegan()
        case .changed:
            let now = press.location(in: self)
            if hypot(now.x - fieldPressOrigin.x, now.y - fieldPressOrigin.y) > 10 { model.fieldPressMoved() }
        case .ended, .cancelled, .failed:
            model.fieldPressEnded()
        default:
            break
        }
    }

    private var fieldPressOrigin = CGPoint.zero

    @objc private func voicePressed(_ press: UILongPressGestureRecognizer) {
        switch press.state {
        case .began: model.voicePressBegan()
        case .ended, .cancelled, .failed: model.voicePressEnded()
        default: break
        }
    }

    // MARK: UITextViewDelegate

    func textViewDidBeginEditing(_ textView: UITextView) {
        model.composerFocused = true
        model.rowPinned = false
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        model.composerFocused = false
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !applying else { return }
        if model.draft != textView.text { model.draft = textView.text }
        updateHeight()
    }

    // MARK: State

    /// Brings the dock to what the model says. Cheap when nothing changed.
    func apply() {
        applying = true
        defer { applying = false }
        let model = self.model

        if textView.text != model.draft, textView.markedTextRange == nil {
            textView.text = model.draft
            updateHeight()
        }
        let ghost = model.ghost
        hintLabel.text = ghost ?? model.placeholder
        // VoiceOver reads the field by its placeholder, as SwiftUI's field did.
        textView.accessibilityLabel = model.placeholder
        hintLabel.textColor = ghost == nil ? .secondaryLabel : .systemGray3
        hintLabel.isHidden = !textView.text.isEmpty
        pressOverlay.isHidden = model.composerFocused
        ghostButton.isHidden = ghost == nil
        ghostButton.accessibilityLabel = ghost.map { String(localized: "编辑建议：\($0)") }

        let running = model.conversation.isRunning
        voiceButton.isHidden = model.voiceDocked || running
        voiceButton.alpha = model.sessions.busyElsewhere ? 0.38 : 1
        attachButton.isEnabled = model.conversation.canAttach && !model.attaching && !running
        sendButton.isEnabled = running || model.canSend
        sendButton.accessibilityLabel = running ? String(localized: "停止") : String(localized: "发送")
        updateSend(running: running, resting: model.sendIsResting)

        let hasNotices = LedgerAgentComposerNotices.hasContent(model)
        if noticesHost.isHidden == hasNotices { noticesHost.isHidden = !hasNotices }

        let holdShown = model.voiceMode == .fieldHold && model.voice.isActive
        if fieldHoldHost.isHidden == holdShown {
            fieldHoldHost.isHidden = false
            UIView.animate(withDuration: 0.15, delay: 0, options: .curveEaseOut) {
                self.fieldHoldHost.alpha = holdShown ? 1 : 0
            } completion: { _ in
                if !holdShown { self.fieldHoldHost.isHidden = true }
            }
        }
        pillHost.isHidden = !(model.voiceMode == .hold && model.voice.phase == .recording)

        setExpanded(model.composerExpanded)
    }

    private func updateSend(running: Bool, resting: Bool) {
        if lastSendRunning != running {
            let name = running ? "stop.fill" : "arrow.up"
            let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
            if lastSendRunning == nil {
                sendIcon.image = image
            } else if let image {
                sendIcon.setSymbolImage(image, contentTransition: .replace)
            }
            lastSendRunning = running
        }
        guard lastSendRest != resting else { return }
        let first = lastSendRest == nil
        lastSendRest = resting
        // Wakes from its resting look with a small settle rather than a snap.
        let change = {
            // The circle and the arrow fade each on its own, the arrow over
            // the faded circle, as SwiftUI's opacity drew them; fading the
            // button as one kept the arrow white.
            let alpha: CGFloat = resting ? 0.38 : 1
            self.sendButton.backgroundColor = UIColor { UIColor.label.resolvedColor(with: $0).withAlphaComponent(alpha) }
            self.sendIcon.alpha = alpha
            let scale: CGFloat = resting ? 0.92 : 1
            self.sendButton.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        if first || UIAccessibility.isReduceMotionEnabled {
            change()
        } else {
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState], animations: change)
        }
    }

    /// One row at rest, two once the dock is in use. The second row opens
    /// upward from the dock's bottom edge in the keyboard's spring: focus opens
    /// it as the keyboard comes up, and two springs at once read as a stutter.
    private func setExpanded(_ expanded: Bool) {
        guard lastExpanded != expanded else { return }
        let first = lastExpanded == nil
        lastExpanded = expanded
        let change = {
            self.fieldRow.directionalLayoutMargins = NSDirectionalEdgeInsets(
                top: 0, leading: expanded ? 9 : Self.reserve, bottom: 0, trailing: expanded ? 0 : Self.reserve)
            self.secondRowHost.isHidden = !expanded
            self.secondRowHost.alpha = expanded ? 1 : 0
            self.layoutHost?.layoutIfNeeded()
            self.layoutIfNeeded()
        }
        if first || UIAccessibility.isReduceMotionEnabled || window == nil {
            change()
        } else {
            let animator = UIViewPropertyAnimator(duration: 0.4, timingParameters: Self.spring)
            animator.addAnimations(change)
            animator.startAnimation()
        }
    }

    /// The field grows to five lines, then scrolls.
    private func updateHeight() {
        let width = textView.bounds.width > 0 ? textView.bounds.width : 200
        let fitted = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let line = bodyFont.lineHeight
        let minimum = oneLine
        let maximum = ceil(line * 5) + 22
        let height = min(max(fitted, minimum), maximum)
        textView.isScrollEnabled = fitted > maximum + 0.5
        if abs(textHeight.constant - height) > 0.5 {
            textHeight.constant = height
            layoutHost?.setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The width is known now: a wrapped draft may need another line.
        if textView.bounds.width > 0 { updateHeight() }
    }

    /// Takes the focus into the field (or gives it up).
    func setFocus(_ focused: Bool) {
        if focused { textView.becomeFirstResponder() } else { textView.resignFirstResponder() }
    }

    private func registerTraitObservers() {
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.textView.font = view.bodyFont
            view.hintLabel.font = view.bodyFont
            view.updateHeight()
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
            if !LedgerGlass.isAvailable { view.dockBackground.layer.borderColor = UIColor.separator.cgColor }
        }
    }
}
#endif
