#if os(iOS)
import SwiftUI
import UIKit

// What the 产物 page and an artifact's card in a reply are made of. They are
// in the conversation's colours, which are the system's own.

@MainActor
private enum ArtifactPiece {
    /// The same grey on glass, which would mix its own from the system's.
    static let onGlass = UIColor { UIColor.secondaryLabel.resolvedColor(with: $0) }

    static func words(_ text: String, _ size: CGFloat = LedgerType.note, _ color: UIColor = .secondaryLabel, weight: UIFont.Weight = .regular,
                      lines: Int = 0) -> UILabel {
        let label = LedgerUI.label(text, font: LedgerUI.font(size, weight), color: color, lines: lines)
        // Cut at the end of its last line.
        if lines > 1 { label.lineBreakMode = .byTruncatingTail }
        return label
    }

    static func soft(_ view: UIView) -> UIView {
        view.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        return view
    }

    /// The stack of pages that stands for an artifact, on a tile of the page's.
    static func tile(_ size: CGFloat) -> UIView {
        let tile = ArtifactGround(.ledgerThemed(.page), radius: LedgerRound.small)
        let icon = LedgerUI.symbol("rectangle.stack", size: size, color: .secondaryLabel)
        icon.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(icon)
        tile.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 38),
            tile.heightAnchor.constraint(equalToConstant: 38),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        ])
        return tile
    }

    static let pad = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
    /// Between the words and the symbol at the card's end.
    static let gap: CGFloat = 32
}

/// Breathes on its own while it is on screen (`ledgerPulse`).
@MainActor
private final class ArtifactPulse: UIView {
    init(_ content: UIView) {
        super.init(frame: .zero)
        LedgerUIPins(content, in: self).set(.zero)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        layer.removeAnimation(forKey: "pulse")
        guard window != nil, !UIAccessibility.isReduceMotionEnabled, LedgerMotion.allowsAmbientMotion else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.55
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // It goes on after the App was in the background.
        pulse.isRemovedOnCompletion = false
        layer.add(pulse, forKey: "pulse")
    }
}

/// A rounded ground with a hairline that lies half over its edge, as a stroke does.
@MainActor
private final class ArtifactGround: UIView {
    private let ring = CAShapeLayer()
    private let radius: CGFloat

    init(_ color: UIColor = .ledgerThemed(.sunken), radius: CGFloat = LedgerRound.inset) {
        self.radius = radius
        super.init(frame: .zero)
        backgroundColor = color
        isUserInteractionEnabled = false
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        ring.fillColor = nil
        ring.lineWidth = 1
        layer.addSublayer(ring)
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ArtifactGround, _) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    private func paint() { ring.strokeColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor }

    override func layoutSubviews() {
        super.layoutSubviews()
        ring.path = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
    }
}

// MARK: - In a reply

/// An artifact in a reply: its title over what it is; tapped, it opens.
struct LedgerUIArtifactCard: LedgerUIFormContent {
    var id: String
    var title: String
    var detail: String
    /// None while the reply is still writing it.
    var open: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { CardView(self) }

    private final class CardView: LedgerUIFormContentView<LedgerUIArtifactCard> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = ArtifactPiece.words(content.title, LedgerType.body, .label, weight: .semibold, lines: 2)
            let detail = ArtifactPiece.words(content.detail, lines: 2)
            let text = ArtifactPiece.soft(LedgerUI.stack([title, detail], spacing: 3))
            var views = [ArtifactPiece.tile(17), text]
            if content.open != nil {
                views.append(LedgerUI.symbol("arrow.up.left.and.arrow.down.right", size: 13, weight: .medium, color: .secondaryLabel))
            }
            let row = LedgerUI.stack(views, axis: .horizontal, spacing: 12, alignment: .center)
            row.setCustomSpacing(ArtifactPiece.gap, after: text)
            let ground = ArtifactGround()
            guard content.open != nil else {
                var pad = ArtifactPiece.pad
                pad.trailing += 20
                LedgerUIPins(ArtifactPulse(row), in: ground, top: 14, bottom: 14).set(pad)
                return pin(ImportWords(ground, words: [title, detail], identifier: content.id), .zero)
            }
            let press = ImportPress()
            LedgerUIPins(ground, in: press).set(.zero)
            press.hold(row, ArtifactPiece.pad)
            press.words = [title, detail]
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.detail])
            press.accessibilityHint = String(localized: "全屏打开这个产物")
            press.tap = { [weak self] in self?.content.open?.run(()) }
            pin(press, .zero)
        }
    }
}

/// A program that could not be drawn, and a way to have it mended.
struct LedgerUIProgramFailure: LedgerUIFormContent {
    var text: String
    var mend: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { FailureView(self) }

    private final class FailureView: LedgerUIFormContentView<LedgerUIProgramFailure> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            accessibilityIdentifier = "ledger-agent-program-failure"
            let title = String(localized: "让 Pilot 修一下")
            let label = ArtifactPiece.words(title, LedgerType.body, .label, weight: .medium)
            let press = ImportPress()
            press.hold(label, centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
            press.words = [label]
            press.accessibilityLabel = title
            press.tap = { [weak self] in self?.content.mend.run(()) }
            pin(LedgerUI.stack([ArtifactPiece.words(content.text), LedgerUI.stack([press, LedgerUI.spacer()], axis: .horizontal)], spacing: 8), .zero)
        }
    }
}

// MARK: - The page of them all

/// The page's name, set large.
struct LedgerUIArtifactTitle: LedgerUIFormContent {
    var text: String
    /// Closer to what is under it.
    var tight: Bool

    func makeContentView() -> any UIView & UIContentView { TitleView(self) }

    private final class TitleView: LedgerUIFormContentView<LedgerUIArtifactTitle> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = LedgerUI.label(content.text, font: LedgerUI.font(LedgerType.hero, .semibold), color: .label)
            title.accessibilityTraits = .header
            pin(title, NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: content.tight ? 0 : 4, trailing: 0))
        }
    }
}

/// The field to search in, of glass where there is any; it is written in as
/// soon as it is on the page.
struct LedgerUIArtifactSearch: LedgerUIFormContent {
    var text: String
    var write: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { SearchView(self) }

    private final class SearchView: LedgerUIFormContentView<LedgerUIArtifactSearch>, UITextFieldDelegate {
        private let field = UITextField()
        private let clear = UIButton(type: .custom)
        private var began = false

        override func build() {
            let ground = LedgerUIWell(color: .clear, radius: 22)
            ground.clipsToBounds = true
            var host: UIView = ground
            if #available(iOS 26.0, *) {
                let effect = UIGlassEffect()
                effect.isInteractive = true
                let glass = UIVisualEffectView(effect: effect)
                glass.cornerConfiguration = .capsule()
                LedgerUIPins(glass, in: ground).set(.zero)
                host = glass.contentView
            } else {
                ground.backgroundColor = .ledgerThemed(.sunken)
            }
            field.delegate = self
            field.font = LedgerUI.font(LedgerType.body)
            field.placeholder = String(localized: "搜索产物")
            field.returnKeyType = .search
            field.accessibilityIdentifier = "ledger-agent-artifacts-query"
            field.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
            field.addAction(UIAction { [weak self] _ in self?.wrote() }, for: .editingChanged)
            clear.setImage(LedgerAgentRowType.symbol("xmark.circle.fill", size: 17), for: .normal)
            clear.tintColor = ArtifactPiece.onGlass
            clear.accessibilityLabel = String(localized: "清除")
            clear.setContentHuggingPriority(.required, for: .horizontal)
            clear.setContentCompressionResistancePriority(.required, for: .horizontal)
            clear.addAction(UIAction { [weak self] _ in
                self?.field.text = ""
                self?.wrote()
            }, for: .touchUpInside)
            let line = LedgerUI.stack([LedgerUI.symbol("magnifyingglass", size: 15, color: ArtifactPiece.onGlass), field, clear], axis: .horizontal, spacing: 8, alignment: .center)
            LedgerUIPins(line, in: host).set(NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
            ground.heightAnchor.constraint(equalToConstant: 44).isActive = true
            // The whole height of it can be tapped.
            field.heightAnchor.constraint(equalToConstant: 44).isActive = true
            pin(ground, .zero)
        }

        override func fill() {
            if field.markedTextRange == nil, field.text != content.text { field.text = content.text }
            clear.isHidden = content.text.isEmpty
        }

        private func wrote() { content.write.run(field.text ?? "") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !began else { return }
            began = true
            if !UIAccessibility.isReduceMotionEnabled {
                alpha = 0
                UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction]) { self.alpha = 1 }
            }
            // Once it is in its place: the page scrolls to where it is written.
            DispatchQueue.main.async { [weak self] in
                guard let self, content.text.isEmpty else { return }
                field.becomeFirstResponder()
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}

/// What the page says before there is an artifact.
struct LedgerUIArtifactEmpty: LedgerUIFormContent {
    var title: String
    var text: String

    func makeContentView() -> any UIView & UIContentView { NothingView(self) }

    private final class NothingView: LedgerUIFormContentView<LedgerUIArtifactEmpty> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = ArtifactPiece.words(content.title, LedgerType.body, .label, weight: .medium)
            let text = ArtifactPiece.words(content.text)
            for label in [title, text] { label.textAlignment = .center }
            let icon = LedgerUI.symbol("rectangle.stack", size: 30, color: .secondaryLabel)
            pin(LedgerUI.stack([icon, title, text], spacing: 10, alignment: .center), NSDirectionalEdgeInsets(top: 80, leading: 24, bottom: 0, trailing: 24))
        }
    }
}

/// Nothing is called what was searched for.
struct LedgerUIArtifactUnfound: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { UnfoundView(self) }

    private final class UnfoundView: LedgerUIFormContentView<LedgerUIArtifactUnfound> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let label = ArtifactPiece.words(content.text)
            label.textAlignment = .center
            pin(label, NSDirectionalEdgeInsets(top: 40, leading: 0, bottom: 0, trailing: 0))
        }
    }
}

/// An artifact on the 产物 page: what it is and when it changed. Held, it
/// opens, is changed or is deleted.
struct LedgerUIArtifactRow: LedgerUIFormContent {
    var title: String
    var summary: String?
    var detail: String
    var open: LedgerUIFormAction<Void>
    var revise: LedgerUIFormAction<Void>?
    var delete: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { RowView(self) }

    private final class RowView: LedgerUIFormContentView<LedgerUIArtifactRow>, UIContextMenuInteractionDelegate {
        private let press = ArtifactPress()

        override func build() {
            press.accessibilityIdentifier = "ledger-agent-artifact-row"
            press.accessibilityHint = String(localized: "全屏打开这个产物")
            press.addAction(UIAction { [weak self] _ in self?.content.open.run(()) }, for: .touchUpInside)
            press.addInteraction(UIContextMenuInteraction(delegate: self))
            pin(press, .zero)
        }

        override func fill() {
            for old in press.subviews { old.removeFromSuperview() }
            let title = ArtifactPiece.words(content.title, LedgerType.body, .label, weight: .semibold, lines: 2)
            let summary = content.summary.map { ArtifactPiece.words($0, lines: 2) }
            let detail = ArtifactPiece.words(content.detail, lines: 1)
            let text = ArtifactPiece.soft(LedgerUI.stack([title, summary, detail].compactMap { $0 }, spacing: 3))
            let chevron = LedgerUI.symbol("chevron.right", size: 12, weight: .semibold, color: .secondaryLabel)
            let row = LedgerUI.stack([ArtifactPiece.tile(16), text, LedgerUI.padded(chevron, UIEdgeInsets(top: 3, left: 0, bottom: 0, right: 0))],
                                     axis: .horizontal, spacing: 12, alignment: .top)
            row.setCustomSpacing(ArtifactPiece.gap, after: text)
            row.isUserInteractionEnabled = false
            LedgerUIPins(ArtifactGround(), in: press).set(.zero)
            LedgerUIPins(row, in: press, top: 14, bottom: 14).set(ArtifactPiece.pad)
            press.words = [title, summary, detail].compactMap { $0 }
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.summary ?? "", content.detail])
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in self?.menu() }
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                    highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
            let shape = UIPreviewParameters()
            shape.backgroundColor = .clear
            shape.visiblePath = UIBezierPath(roundedRect: press.bounds, cornerRadius: LedgerRound.inset)
            return UITargetedPreview(view: press, parameters: shape)
        }

        private func menu() -> UIMenu {
            var actions = [UIAction(title: String(localized: "打开"), image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { [weak self] _ in
                self?.content.open.run(())
            }]
            if content.revise != nil {
                actions.append(UIAction(title: String(localized: "继续修改"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                    self?.content.revise?.run(())
                })
            }
            actions.append(UIAction(title: String(localized: "删除"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.content.delete.run(())
            })
            return UIMenu(children: actions)
        }
    }
}

/// It goes in a little under the finger, the way Claude's cards answer a touch.
@MainActor
private final class ArtifactPress: UIControl {
    var words: [UILabel] = []

    init() {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { nil }

    override var automationElements: [Any]? {
        get { words }
        set { super.automationElements = newValue }
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            let small = isHighlighted && !UIAccessibility.isReduceMotionEnabled
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.75, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.transform = small ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
            }
        }
    }
}
#endif
