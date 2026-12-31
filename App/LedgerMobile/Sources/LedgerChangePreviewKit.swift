#if os(iOS)
import UIKit

// What a change is about to write into the ledger's files, before it is saved.

/// The ledger with the change in it passed its checks.
struct LedgerUIChangeChecked: LedgerUIFormContent {
    func makeContentView() -> any UIView & UIContentView { CheckedView(self) }

    private final class CheckedView: LedgerUIFormContentView<LedgerUIChangeChecked> {
        override func build() {
            let mark = LedgerUI.symbol("checkmark", size: 12, weight: .bold, color: .ledgerThemed(.income))
            mark.setContentHuggingPriority(.required, for: .horizontal)
            let title = String(localized: "完整账本校验通过"), detail = String(localized: "本地 Beancount 引擎已验证复式记账平衡与语法规范。")
            let words = LedgerUI.stack([
                LedgerUI.label(title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink)),
                LedgerUI.label(detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta)),
            ], spacing: 2)
            pin(LedgerUI.stack([mark, words], axis: .horizontal, spacing: 6, alignment: .center),
                NSDirectionalEdgeInsets(top: 19, leading: 16, bottom: 19, trailing: 16))
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityLabel = LedgerUI.spoken([title, detail])
        }
    }
}

/// Names and their figures: the change's totals on a band, or an
/// attachment's size before and after in a row.
struct LedgerUIChangePairs: LedgerUIFormContent {
    struct Pair: Equatable {
        var label: String
        var value: String
    }

    var pairs: [Pair]
    var attachment = false
    var identifier: String?

    func makeContentView() -> any UIView & UIContentView { PairsView(self) }

    private final class PairsView: LedgerUIFormContentView<LedgerUIChangePairs> {
        private let lines = LedgerUI.stack([], spacing: 10)

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            (configuration as? LedgerUIChangePairs)?.attachment == content.attachment
        }

        override func build() {
            backgroundColor = content.attachment ? .clear : .ledgerThemed(.sunken)
            let side: CGFloat = content.attachment ? 16 : 20
            let over = content.attachment ? 17.5 : 14 + 1 / 3.0
            pin(lines, NSDirectionalEdgeInsets(top: over, leading: side, bottom: content.attachment ? 17.5 : 14 + 2 / 3.0, trailing: side))
            isAccessibilityElement = true
            accessibilityTraits = .staticText
        }

        override func fill() {
            for old in lines.arrangedSubviews { old.removeFromSuperview() }
            for pair in content.pairs {
                let name = LedgerUI.label(pair.label, font: LedgerUI.font(LedgerType.body), color: content.attachment ? .label : .ledgerThemed(.secondary))
                let value = LedgerUI.label(pair.value, font: content.attachment ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.body).ledgerMonospacedDigits,
                                           color: .ledgerThemed(content.attachment ? .meta : .ink))
                value.textAlignment = .right
                name.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                name.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
                lines.addArrangedSubview(LedgerUI.stack([name, value], axis: .horizontal, spacing: 12, alignment: content.attachment ? .center : .firstBaseline))
            }
            accessibilityIdentifier = content.identifier
            accessibilityLabel = LedgerUI.spoken(content.pairs.flatMap { [$0.label, $0.value] })
        }
    }
}

/// A file's path over what changes in it.
struct LedgerUIChangeHead: LedgerUIFormContent {
    var path: String
    /// Only the lines that link other files change.
    var linksOnly: Bool

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUIChangeHead> {
        private let path = UILabel()
        private let aside = UILabel()
        private lazy var least = aside.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)

        override func build() {
            path.numberOfLines = 0
            aside.numberOfLines = 0
            path.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            // Where both do not fit, the words after the name turn over first.
            path.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            least.isActive = true
            aside.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            let line = LedgerUI.stack([path, aside, LedgerUI.spacer()], axis: .horizontal, spacing: 6, alignment: .center)
            line.setCustomSpacing(0, after: aside)
            pin(line, NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 2, trailing: 16))
            isAccessibilityElement = true
            accessibilityTraits = .header
        }

        override func fill() {
            LedgerUI.set(path, content.path, font: LedgerUI.mono(LedgerType.note, .medium), color: .ledgerThemed(.meta))
            let words = String(localized: "（入口关联引用）")
            LedgerUI.set(aside, words, font: LedgerUI.font(LedgerType.tiny), color: .ledgerThemed(.meta))
            aside.isHidden = !content.linksOnly
            least.constant = content.linksOnly ? min(aside.intrinsicContentSize.width, 120) : 0
            accessibilityLabel = LedgerUI.spoken([content.path, content.linksOnly ? words : ""])
        }
    }
}

/// The lines a file gains and loses, which can be selected and keep their
/// length: longer ones scroll sideways.
struct LedgerUIChangeDiff: LedgerUIFormContent {
    var diff: String

    func makeContentView() -> any UIView & UIContentView { DiffView(self) }

    private final class DiffView: LedgerUIFormContentView<LedgerUIChangeDiff> {
        private let lines = LedgerAgentRowText()
        private lazy var width = lines.widthAnchor.constraint(equalToConstant: 0)
        private lazy var height = lines.heightAnchor.constraint(equalToConstant: 0)

        override func build() {
            lines.accessibilityIdentifier = "bookkeeping-file-diff"
            let scroll = UIScrollView()
            scroll.showsHorizontalScrollIndicator = false
            scroll.showsVerticalScrollIndicator = false
            lines.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(lines)
            NSLayoutConstraint.activate([
                lines.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                lines.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                lines.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                lines.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                scroll.heightAnchor.constraint(equalTo: lines.heightAnchor), width, height,
            ])
            pin(scroll, NSDirectionalEdgeInsets(top: 22, leading: 16, bottom: 22, trailing: 16))
        }

        override func fill() {
            let paragraph = NSMutableParagraphStyle()
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: 18)]
            paragraph.lineBreakMode = .byClipping
            let mark = LedgerUI.mono(LedgerType.tiny, .medium), code = LedgerUI.mono(LedgerType.note)
            // The sign lies in the middle of its 12 points.
            paragraph.firstLineHeadIndent = max(0, (12 - ("+" as NSString).size(withAttributes: [.font: mark]).width) / 2)
            // On whole pixels, or the lines close up over a long change.
            paragraph.minimumLineHeight = ceil(code.lineHeight * 3) / 3
            let text = NSMutableAttributedString()
            let kept = content.diff.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            for (index, line) in kept.enumerated() {
                let sign = line.hasPrefix("+") ? "+" : line.hasPrefix("-") ? "-" : " "
                let token: LedgerThemeToken? = sign == "+" ? .income : sign == "-" ? .expense : nil
                let under = paragraph.mutableCopy() as? NSMutableParagraphStyle ?? paragraph
                under.paragraphSpacing = index == kept.count - 1 ? 0 : 4
                text.append(NSAttributedString(string: sign + "\t", attributes: [
                    .font: mark, .foregroundColor: UIColor.ledgerThemed(token ?? .meta), .paragraphStyle: under,
                ]))
                text.append(NSAttributedString(string: (line.count >= 2 ? String(line.dropFirst(2)) : line) + (index == kept.count - 1 ? "" : "\n"), attributes: [
                    .font: code, .foregroundColor: UIColor.ledgerThemed(token ?? .ink), .paragraphStyle: under,
                ]))
            }
            lines.attributedText = text
            let size = lines.sizeThatFits(CGSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude))
            width.constant = ceil(size.width)
            height.constant = ceil(size.height)
        }
    }
}
#endif
