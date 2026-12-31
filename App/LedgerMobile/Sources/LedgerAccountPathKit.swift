#if os(iOS)
import SwiftUI
import UIKit

/// 高级 on 新建账户: a card that opens on the account's Beancount path, which
/// can be written by hand, and the name it goes by.
struct LedgerUIAccountPath: LedgerUIFormContent {
    var open: Bool
    var path: String
    var name: String
    /// Written by hand rather than made from the fields above.
    var edited: Bool
    var toggle: LedgerUIFormAction<Void>
    var write: LedgerUIFormAction<String>
    var restore: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { PathView(self) }

    private final class PathView: LedgerUIFormContentView<LedgerUIAccountPath>, LedgerUIFormWriting, UITextFieldDelegate {
        private let press = ImportPress()
        private let title = UILabel()
        private let arrow = LedgerUI.symbol("chevron.right", size: 13, weight: .semibold, color: .ledgerThemed(.fill))
        private let field = UITextField()
        private let alias = UILabel()
        private let name = UILabel()
        private let restore = UIButton(type: .system)
        private var inside: UIStackView!
        private var column: UIStackView!
        private lazy var least = press.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
        var writing: UIView? { field.isFirstResponder ? field : nil }

        override func build() {
            title.numberOfLines = 0
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            press.hold(LedgerUI.stack([title, arrow], axis: .horizontal, spacing: 12, alignment: .center), .zero, centered: true)
            press.words = [title]
            press.tap = { [weak self] in self?.content.toggle.run(()) }

            LedgerUIFormField.Kind.code.dress(field)
            field.delegate = self
            field.accessibilityIdentifier = "add-account-path"
            field.accessibilityLabel = String(localized: "Beancount 路径")
            field.placeholder = String(localized: "Beancount 路径")
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.write.run(field.text ?? "")
            }, for: .editingChanged)
            let well = LedgerUIWell(color: LedgerUIPalette.well, radius: LedgerRound.small)
            field.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 12),
                field.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -12),
                field.topAnchor.constraint(equalTo: well.topAnchor),
                field.bottomAnchor.constraint(equalTo: well.bottomAnchor),
                well.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
            alias.setContentHuggingPriority(.required, for: .horizontal)
            alias.setContentCompressionResistancePriority(.required, for: .horizontal)
            for label in [alias, name] { label.numberOfLines = 0 }
            let line = LedgerUI.stack([alias, name, LedgerUI.spacer()], axis: .horizontal, spacing: 8, alignment: .center)
            restore.contentHorizontalAlignment = .leading
            restore.tintColor = .ledgerThemed(.ink)
            restore.accessibilityIdentifier = "add-account-path-restore"
            restore.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            restore.addAction(UIAction { [weak self] _ in
                // The field would otherwise keep what is being written.
                self?.field.resignFirstResponder()
                self?.content.restore.run(())
            }, for: .touchUpInside)
            inside = LedgerUI.stack([well, line, restore], spacing: 10)
            column = LedgerUI.stack([press, inside], spacing: 10)
            let card = LedgerAgentCardSurface()
            card.clipsToBounds = true
            LedgerUIPins(column, in: card, top: 14, bottom: 14).set(NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
            pin(card, .zero)
            least.isActive = true
            inside.isHidden = !content.open
        }

        override func fill() {
            LedgerUI.set(title, String(localized: "高级：Beancount 路径规范"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
            // The system's own, for a line of body text.
            let body = UIFont.preferredFont(forTextStyle: .body)
            arrow.image = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(
                pointSize: body.pointSize, weight: .semibold, scale: .small))
            least.constant = ceil(body.lineHeight + body.leading)
            press.accessibilityIdentifier = "add-account-advanced"
            press.accessibilityTraits = .button
            press.accessibilityLabel = title.text
            press.accessibilityValue = content.open ? String(localized: "已展开") : String(localized: "已收起")
            field.font = LedgerUI.mono(LedgerType.note)
            field.textColor = .ledgerThemed(.secondary)
            write()
            LedgerUI.set(alias, String(localized: "中文别名 (alias):"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(name, content.name.isEmpty ? String(localized: "（空）") : content.name,
                         font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.ink))
            var look = UIButton.Configuration.plain()
            look.contentInsets = .zero
            look.attributedTitle = AttributedString(String(localized: "恢复自动生成路径"), attributes: AttributeContainer([
                .font: LedgerUI.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.ink),
            ]))
            restore.configuration = look
            restore.isHidden = !content.edited
            turn()
        }

        override func rebind() { write() }

        /// Setting the same words would move the caret and end a word half typed.
        private func write() {
            if field.markedTextRange == nil, field.text != content.path { field.text = content.path }
        }

        private func turn() {
            let turned = { [self] in arrow.transform = content.open ? CGAffineTransform(rotationAngle: .pi / 2) : .identity }
            guard inside.isHidden == content.open else { return turned() }
            guard window != nil, !UIAccessibility.isReduceMotionEnabled else {
                inside.isHidden = !content.open
                return turned()
            }
            UIView.animate(withDuration: 0.25) { [self] in
                inside.isHidden = !content.open
                inside.alpha = content.open ? 1 : 0
                turned()
                window?.layoutIfNeeded()
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}
#endif
