#if os(iOS)
import SwiftUI
import UIKit

/// A capsule button as `BalancedButtonStyle` draws one: body medium text,
/// at least 48pt tall, 18pt in from its ends; grey with ink text, or ink
/// with page-coloured text for the main action.
final class LedgerAgentCapsuleButton: UIButton {
    /// `quiet` is text alone, for the way out beside a card's main action.
    enum Variant { case outline, primary, quiet }

    init(_ title: String, variant: Variant, action: @escaping () -> Void) {
        super.init(frame: .zero)
        var configuration = UIButton.Configuration.filled()
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = variant == .primary ? .ledgerThemed(.fill) : variant == .quiet ? .clear : .ledgerThemed(.sunken)
        configuration.baseForegroundColor = variant == .primary ? .ledgerThemed(.onFill) : variant == .quiet ? .ledgerThemed(.secondary) : .ledgerThemed(.ink)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18)
        configuration.attributedTitle = AttributedString(title, attributes: AttributeContainer([
            .font: LedgerAgentRowType.font(LedgerType.body, .medium),
        ]))
        configuration.titleLineBreakMode = .byTruncatingTail
        // The press dims the button rather than darkening its fill.
        configuration.background.backgroundColorTransformer = UIConfigurationColorTransformer { $0 }
        self.configuration = configuration
        configurationUpdateHandler = { button in
            button.alpha = !button.isEnabled ? 0.38 : button.isHighlighted ? 0.75 : 1
        }
        addAction(UIAction { _ in action() }, for: .touchUpInside)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    }

    required init?(coder: NSCoder) { nil }
}

/// The view controller showing `view`, for a sheet from a row.
@MainActor
private func presenter(of view: UIView) -> UIViewController? {
    var controller = sequence(first: view as UIResponder, next: \.next).first { $0 is UIViewController } as? UIViewController
    while let presented = controller?.presentedViewController, !presented.isBeingDismissed { controller = presented }
    return controller
}

// MARK: - Under an answer

/// What the row under a finished answer shows.
struct LedgerAgentAnswerActionsContent: Equatable {
    var message: UUID
    /// The latest reply: 豆豆 stands at the start of its row.
    var latest: Bool
    var text: String
    var regenerateEnabled: Bool
    /// How long it took, at the row's far end.
    var duration: String?
    /// Shared text carries the amounts the privacy mask hides.
    var shares: Bool
    var version: Int
    var versions: Int
    var versionsEnabled: Bool
}

struct LedgerAgentAnswerActionHandlers {
    var copy: (String) -> Void
    var regenerate: () -> Void
    var step: (Int) -> Void
}

/// Copy, regenerate and share under a finished answer, 40×36 each with 13pt
/// symbols, starting 12pt left of the text for their touch area; the switch
/// between its versions at the far end. A long press on copy offers the
/// reply without its Markdown. 豆豆 stands first under the latest reply, in
/// room the row has anyway, and gives it back when the next question is
/// sent.
@MainActor
final class LedgerAgentAnswerActionsView: UIView {
    static let height: CGFloat = 36
    private var content: LedgerAgentAnswerActionsContent?
    private var handlers: LedgerAgentAnswerActionHandlers?
    private var mascot: UIView?
    private var mascotFor: UUID?
    private let copy = UIButton(type: .system)
    private let regenerate = UIButton(type: .system)
    private let share = UIButton(type: .system)
    private let duration = UILabel()
    private let versions = LedgerAgentVersionSwitchView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "ledger-agent-answer-actions"
        icon(copy, "doc.on.doc", label: String(localized: "复制"), identifier: "ledger-agent-copy") { [weak self] in
            guard let self, let content else { return }
            handlers?.copy(content.text)
        }
        copy.menu = UIMenu(children: [
            UIAction(title: String(localized: "复制为纯文本"), image: UIImage(systemName: "text.alignleft")) { [weak self] _ in
                self?.copyPlain()
            },
        ])
        copy.accessibilityCustomActions = [UIAccessibilityCustomAction(name: String(localized: "复制为纯文本")) { [weak self] _ in
            self?.copyPlain()
            return true
        }]
        icon(regenerate, "arrow.clockwise", label: String(localized: "重新生成"), identifier: "ledger-agent-regenerate") { [weak self] in
            self?.handlers?.regenerate()
        }
        icon(share, "square.and.arrow.up", label: String(localized: "分享"), identifier: "ledger-agent-share") { [weak self] in
            self?.presentShare()
        }
        versions.onStep = { [weak self] in self?.handlers?.step($0) }
        addSubview(versions)
        duration.font = LedgerAgentTransactionLine.digits(LedgerAgentRowType.font(LedgerType.note))
        duration.textColor = .secondaryLabel
        addSubview(duration)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: Self.height) }

    private func icon(_ button: UIButton, _ symbol: String, label: String, identifier: String,
                      action: @escaping () -> Void) {
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        configuration.image = LedgerAgentRowType.symbol(symbol, size: 13, weight: .medium)
        configuration.baseForegroundColor = .secondaryLabel
        button.configuration = configuration
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        addSubview(button)
    }

    private func copyPlain() {
        guard let content else { return }
        handlers?.copy(LedgerAgentReplyText.plainText(content.text))
    }

    private func presentShare() {
        guard let content, let controller = presenter(of: self) else { return }
        let sheet = UIActivityViewController(activityItems: [content.text], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = share
        sheet.popoverPresentationController?.sourceRect = share.bounds
        controller.present(sheet, animated: true)
    }

    func show(_ content: LedgerAgentAnswerActionsContent, handlers: LedgerAgentAnswerActionHandlers,
              mascot makeMascot: () -> UIView) {
        self.handlers = handlers
        let was = self.content
        guard content != was else { return }
        self.content = content
        if content.latest, mascot == nil || mascotFor != content.message {
            mascot?.removeFromSuperview()
            let view = makeMascot()
            view.backgroundColor = .clear
            addSubview(view)
            mascot = view
            mascotFor = content.message
            view.alpha = was == nil ? 1 : 0
        }
        copy.isHidden = content.text.isEmpty
        regenerate.isEnabled = content.regenerateEnabled
        share.isHidden = !(content.shares && !content.text.isEmpty)
        duration.text = content.duration
        duration.isHidden = content.duration == nil
        versions.isHidden = content.versions < 2
        versions.show(index: content.version, count: content.versions, enabled: content.versionsEnabled)
        let leaving = was?.latest == true && !content.latest
        let arriving = content.latest && mascot?.alpha == 0
        if (leaving || arriving), window != nil, !UIAccessibility.isReduceMotionEnabled {
            layoutIfNeeded()
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                self.mascot?.alpha = content.latest ? 1 : 0
                self.place()
            } completion: { _ in
                if !(self.content?.latest ?? false) { self.dropMascot() }
            }
        } else {
            mascot?.alpha = content.latest ? 1 : 0
            if !content.latest { dropMascot() }
            setNeedsLayout()
        }
    }

    private func dropMascot() {
        mascot?.removeFromSuperview()
        mascot = nil
        mascotFor = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    private func place() {
        let mid = bounds.height / 2
        var x: CGFloat = -12
        if let mascot, content?.latest == true {
            let size = LedgerAgentMascotPlace.avatar
            mascot.frame = CGRect(x: x + 7, y: mid - size / 2, width: size, height: size)
            x += 7 + size
        }
        for button in [copy, regenerate, share] where !button.isHidden {
            button.frame = CGRect(x: x, y: mid - 18, width: 40, height: 36)
            x += 40
        }
        let size = versions.fittingSize
        versions.frame = CGRect(x: bounds.width - size.width, y: mid - 16, width: size.width, height: 32)
        let time = duration.intrinsicContentSize
        let end = versions.isHidden ? bounds.width : versions.frame.minX - 12
        // Gives way to the buttons when a large type size leaves no room.
        duration.alpha = end - time.width >= x ? 1 : 0
        duration.frame = CGRect(x: end - time.width, y: mid - time.height / 2, width: time.width, height: time.height)
    }
}

// MARK: - A failed turn

/// What a failed question shows.
struct LedgerAgentFailureContent: Equatable {
    var headline: String
    var detail: String
    /// The way to what would fix it, when there is one.
    var fix: Fix?
    var question: String

    enum Fix: Equatable {
        case subscribe(String)
        case settings(String)
    }
}

struct LedgerAgentFailureHandlers {
    var unlock: () -> Void
    var settings: () -> Void
    var retry: (String) -> Void
}

/// A failed turn: 豆豆 upset beside the headline in the expense colour, why
/// it failed (selectable, it may hold a server's message), and the way to
/// fix it beside 重试.
@MainActor
final class LedgerAgentFailureRow: UIView {
    private var content: LedgerAgentFailureContent?
    private var handlers: LedgerAgentFailureHandlers?
    private let stack = UIStackView()
    private let headline = UILabel()
    private let detail = LedgerAgentReplyTextView()
    private let buttons = UIStackView()
    private var mascot: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "ledger-agent-error"
        headline.font = LedgerAgentRowType.font(LedgerType.body, .medium)
        headline.textColor = .ledgerThemed(.expense)
        headline.numberOfLines = 0
        buttons.axis = .horizontal
        buttons.spacing = 10
        buttons.distribution = .fillEqually
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 8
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

    func show(_ content: LedgerAgentFailureContent, handlers: LedgerAgentFailureHandlers, mascot makeMascot: () -> UIView) {
        self.handlers = handlers
        guard content != self.content else { return }
        self.content = content
        for view in stack.arrangedSubviews { view.removeFromSuperview() }

        let top = UIView()
        let mascot = self.mascot ?? makeMascot()
        mascot.backgroundColor = .clear
        self.mascot = mascot
        headline.text = content.headline
        for view in [mascot, headline] {
            view.translatesAutoresizingMaskIntoConstraints = false
            top.addSubview(view)
        }
        let size = LedgerAgentMascotPlace.avatar
        NSLayoutConstraint.activate([
            mascot.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: -5),
            mascot.widthAnchor.constraint(equalToConstant: size),
            mascot.heightAnchor.constraint(equalToConstant: size),
            mascot.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            mascot.topAnchor.constraint(greaterThanOrEqualTo: top.topAnchor),
            headline.leadingAnchor.constraint(equalTo: mascot.trailingAnchor, constant: 6),
            headline.trailingAnchor.constraint(lessThanOrEqualTo: top.trailingAnchor),
            headline.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            headline.topAnchor.constraint(greaterThanOrEqualTo: top.topAnchor),
            top.heightAnchor.constraint(greaterThanOrEqualToConstant: size),
        ])
        let heightHug = top.heightAnchor.constraint(equalToConstant: 0)
        heightHug.priority = .defaultLow
        heightHug.isActive = true
        stack.addArrangedSubview(top)

        detail.attributedText = NSAttributedString(string: content.detail, attributes: [
            .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: UIColor.secondaryLabel,
        ])
        stack.addArrangedSubview(detail)

        for view in buttons.arrangedSubviews { view.removeFromSuperview() }
        switch content.fix {
        case let .subscribe(title):
            let button = LedgerAgentCapsuleButton(title, variant: .outline) { [weak self] in self?.handlers?.unlock() }
            button.accessibilityIdentifier = "ledger-agent-subscribe"
            buttons.addArrangedSubview(button)
        case let .settings(title):
            buttons.addArrangedSubview(LedgerAgentCapsuleButton(title, variant: .outline) { [weak self] in
                self?.handlers?.settings()
            })
        case nil:
            break
        }
        let question = content.question
        let retry = LedgerAgentCapsuleButton(String(localized: "重试"), variant: .primary) { [weak self] in
            self?.handlers?.retry(question)
        }
        retry.accessibilityIdentifier = "ledger-agent-retry"
        buttons.addArrangedSubview(retry)
        stack.addArrangedSubview(buttons)
        // 4pt more above the buttons.
        stack.setCustomSpacing(12, after: detail)
    }
}
#endif
