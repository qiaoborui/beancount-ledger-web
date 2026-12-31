#if os(iOS)
import SwiftUI
import UIKit

// What the sheets over 流水 hold, in UIKit: the tags to filter by, the tags
// to add, and the transaction that is about to go.

// MARK: - 筛选交易

/// A field to look for a tag in, among a list's rows.
struct LedgerUITagSearch: LedgerUIFormContent {
    var text: String
    var change: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { SearchView(self) }

    private final class SearchView: LedgerUIFormContentView<LedgerUITagSearch>, LedgerUIFormWriting, UITextFieldDelegate {
        private let field = UITextField()
        var writing: UIView? { field.isFirstResponder ? field : nil }

        override func build() {
            field.delegate = self
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.textColor = .label
            field.placeholder = String(localized: "搜索标签")
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.change.run(field.text ?? "")
            }, for: .editingChanged)
            let glass = LedgerUI.symbol("magnifyingglass", size: 13, color: .ledgerThemed(.meta))
            glass.setContentHuggingPriority(.required, for: .horizontal)
            pin(LedgerUI.stack([glass, field], axis: .horizontal, spacing: 8, alignment: .center),
                NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16), least: 22 + 1 / 3)
        }

        override func fill() {
            field.font = LedgerUI.font(LedgerType.body)
            rebind()
        }

        override func rebind() {
            if field.markedTextRange == nil, field.text != content.text { field.text = content.text }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}

/// A tag to filter by, ticked while it is one of them.
struct LedgerUITagChoice: LedgerUIFormContent {
    var tag: String
    var chosen: Bool
    /// What tests find it by, if not as a filter.
    var id: String?
    var least: CGFloat = 22 + 1 / 3
    /// Its tick is as large as a word.
    var broad = false
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { ChoiceView(self) }

    private final class ChoiceView: LedgerUIFormContentView<LedgerUITagChoice> {
        private let press = ImportPress()
        private let name = UILabel()
        private lazy var tick = content.broad ? LedgerUI.symbol("checkmark", size: LedgerType.body, color: .ledgerThemed(.ink))
            : LedgerUI.symbol("checkmark", size: 13, weight: .semibold, color: .ledgerThemed(.ink))

        override func build() {
            name.numberOfLines = 0
            tick.setContentHuggingPriority(.required, for: .horizontal)
            tick.setContentCompressionResistancePriority(.required, for: .horizontal)
            let line = LedgerUI.stack([name, LedgerUI.spacer(), tick], axis: .horizontal, spacing: 8, alignment: .center)
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: content.least).isActive = true
            press.hold(line, NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16))
            press.words = [name]
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, .zero)
        }

        override func fill() {
            LedgerUI.set(name, "#\(content.tag)", font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            // It keeps its place, so a name breaks its lines where it did.
            tick.alpha = content.chosen ? 1 : 0
            press.accessibilityIdentifier = content.id ?? "transaction-tag-filter-\(content.tag)"
            press.accessibilityLabel = "#\(content.tag)"
            press.accessibilityValue = content.chosen ? String(localized: "已选择") : String(localized: "未选择")
        }
    }
}

/// How several tags are read, and the way to what each came to.
struct LedgerUITagFoot: LedgerUIFormContent {
    var open: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { FootView(self) }

    private final class FootView: LedgerUIFormContentView<LedgerUITagFoot> {
        private let link = LedgerUIEntryControl()

        override func build() {
            let note = ImportPiece.words(String(localized: "选择多个标签时，显示包含其中任一标签的交易。"), lines: 0)
            let title = ImportPiece.words(String(localized: "查看全部事件"), LedgerType.note, .medium, .ink)
            let line = LedgerUIWell(color: .ledgerThemed(.ruleStrong), radius: 0)
            line.heightAnchor.constraint(equalToConstant: 1).isActive = true
            link.hold(LedgerUI.stack([title, line]))
            link.accessibilityLabel = String(localized: "查看全部事件")
            link.tap = { [weak self] in self?.content.open?.run(()) }
            pin(LedgerUI.stack([note, LedgerUI.stack([link, LedgerUI.spacer()], axis: .horizontal)], spacing: 10),
                // The gap between two sections is the rest of it.
                NSDirectionalEdgeInsets(top: 7, leading: 16, bottom: 15, trailing: 16))
        }

        override func fill() { link.superview?.isHidden = content.open == nil }
    }
}

// MARK: - 添加标签

/// A line of the sheet: a name, and a value or a tick at its end.
struct LedgerUITagLine: LedgerUIFormContent {
    var title: String
    /// Without one the line is a tag, with its tick.
    var value: String?

    func makeContentView() -> any UIView & UIContentView { LineView(self) }

    private final class LineView: LedgerUIFormContentView<LedgerUITagLine> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = content.value == nil
                ? ImportPiece.words(content.title, LedgerType.body, .regular, .ink, lines: 0)
                : ImportPiece.words(content.title, LedgerType.note, .regular, .secondary, lines: 0)
            let end: UIView = if let value = content.value {
                ImportPiece.words(value, LedgerType.body, .regular, .ink, figures: true)
            } else {
                LedgerUI.symbol("checkmark", size: 13, color: .ledgerThemed(.ink))
            }
            end.setContentHuggingPriority(.required, for: .horizontal)
            end.setContentCompressionResistancePriority(.required, for: .horizontal)
            let line = LedgerUI.stack([title, LedgerUI.spacer(), end], axis: .horizontal, spacing: 8, alignment: .center)
            pin(line, NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20), least: 44)
            LedgerUIFormLine.under(line, in: self)
        }
    }
}

/// `BalancedSectionLabel` among a page's contents.
struct LedgerUITagHeading: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { HeadingView(self) }

    private final class HeadingView: LedgerUIFormContentView<LedgerUITagHeading> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            pin(LedgerUISectionLabel(content.text), NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
        }
    }
}

// MARK: - 删除交易

/// What is asked, over what it means.
struct LedgerUIDeleteHead: LedgerUIFormContent {
    var title: String
    var detail: String

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUIDeleteHead> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = LedgerUI.label(content.title, font: LedgerAgentRowType.font(LedgerType.title, .semibold, relativeTo: .title1), color: .ledgerThemed(.ink))
            title.accessibilityTraits = .header
            pin(LedgerUI.stack([title, ImportPiece.words(content.detail, LedgerType.note, .regular, .secondary, lines: 0)], spacing: LedgerSpace.medium), .zero)
        }
    }
}

/// `StatusBanner`: something that went wrong, and stays.
struct LedgerUIFailureBanner: LedgerUIFormContent {
    var message: String

    func makeContentView() -> any UIView & UIContentView { BannerView(self) }

    private final class BannerView: LedgerUIFormContentView<LedgerUIFailureBanner> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let icon = LedgerUI.symbol("exclamationmark.triangle.fill", size: UIFont.preferredFont(forTextStyle: .body).pointSize, color: .ledgerThemed(.expense))
            icon.setContentHuggingPriority(.required, for: .horizontal)
            icon.setContentCompressionResistancePriority(.required, for: .horizontal)
            let words = LedgerUI.label(content.message, font: .preferredFont(forTextStyle: .footnote), color: .ledgerThemed(.ink))
            let well = LedgerUIWell(radius: LedgerRound.card)
            LedgerUIPins(LedgerUI.stack([icon, words], axis: .horizontal, spacing: LedgerSpacing.sm, alignment: .top), in: well,
                         top: LedgerSpacing.md, bottom: LedgerSpacing.md)
                .set(NSDirectionalEdgeInsets(top: 0, leading: LedgerSpacing.md + 4, bottom: 0, trailing: LedgerSpacing.md + 4))
            pin(well, .zero)
            UIAccessibility.post(notification: .announcement, argument: content.message)
        }
    }
}

/// Two buttons of the system's side by side: the way back, and what the sheet does.
struct LedgerUIDeleteButtons: LedgerUIFormContent {
    var busy: Bool
    var cancel: LedgerUIFormAction<Void>
    var confirm: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { ButtonsView(self) }

    private final class ButtonsView: LedgerUIFormContentView<LedgerUIDeleteButtons> {
        private let back = UIButton(type: .system)
        private let go = UIButton(type: .system)

        override func build() {
            back.accessibilityIdentifier = "transaction-delete-cancel"
            go.accessibilityIdentifier = "transaction-delete-confirm"
            back.addAction(UIAction { [weak self] _ in self?.content.cancel.run(()) }, for: .touchUpInside)
            go.addAction(UIAction { [weak self] _ in self?.content.confirm.run(()) }, for: .touchUpInside)
            let row = LedgerUI.stack([back, go], axis: .horizontal, spacing: LedgerSpace.medium)
            row.distribution = .fillEqually
            for button in [back, go] { button.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true }
            pin(row, .zero)
        }

        override func fill() {
            let glass: (UIButton.Configuration, UIButton.Configuration)
            if #available(iOS 26.0, *) {
                glass = (.glass(), .prominentGlass())
            } else {
                glass = (.gray(), .filled())
            }
            dress(back, glass.0, String(localized: "取消"), .ledgerThemed(.ink))
            var confirm = glass.1
            confirm.baseBackgroundColor = .ledgerThemed(.expense)
            // The wheel stands in for the words, not beside them.
            confirm.showsActivityIndicator = content.busy
            dress(go, confirm, content.busy ? "" : String(localized: "确认删除"), .ledgerThemed(.page))
            go.accessibilityLabel = String(localized: "确认删除")
        }

        private func dress(_ button: UIButton, _ configuration: UIButton.Configuration, _ title: String, _ color: UIColor) {
            var configuration = configuration
            configuration.cornerStyle = .capsule
            configuration.baseForegroundColor = color
            configuration.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: LedgerUI.font(LedgerType.body, .semibold)]))
            button.configuration = configuration
            button.isEnabled = !content.busy
        }
    }
}
#endif
