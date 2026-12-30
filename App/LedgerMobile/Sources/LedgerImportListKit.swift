#if os(iOS)
import SwiftUI
import UIKit

// 核对交易 in UIKit: every entry of a bill with a box to check, and the bank
// rows whose day is written onto entries the ledger already has.

/// A square box, filled once it is checked.
@MainActor
private final class ImportBox: UIView {
    init(on: Bool) {
        super.init(frame: .zero)
        let token: LedgerThemeToken = on ? .ink : .edge
        let box = UIView()
        box.backgroundColor = on ? .ledgerThemed(.ink) : .clear
        // The line lies half outside the 18pt box.
        box.layer.borderWidth = 1
        box.layer.borderColor = UIColor.ledgerThemed(token).resolvedColor(with: traitCollection).cgColor
        box.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: UIView, _) in
            view.layer.borderColor = UIColor.ledgerThemed(token).resolvedColor(with: view.traitCollection).cgColor
        }
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 44),
            heightAnchor.constraint(equalToConstant: 44),
            box.widthAnchor.constraint(equalToConstant: 19),
            box.heightAnchor.constraint(equalToConstant: 19),
            box.centerXAnchor.constraint(equalTo: centerXAnchor),
            box.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }
}

/// A row that is written or left out: its box, who and when, what it is
/// booked to, and the amount. Without `edit` the whole row turns the box.
struct LedgerUIImportRow: LedgerUIFormContent {
    /// A line under the row's name, and what tests find it by.
    struct Note: Equatable {
        var text: String
        var identifier: String
    }

    var title: String
    var detail: String
    var amount: String
    var on: Bool
    var category: LedgerCategoryLabel?
    var categoryID = ""
    var suggestion: Note?
    var tags: String?
    var hint: Note?
    /// Why the row still waits for the person.
    var attention: Note?
    /// The day that is written, in the code face.
    var stamp: String?
    var enabled = true
    var toggleID: String
    var toggleLabel: String
    var editID = ""
    var toggle: LedgerUIFormAction<Void>
    var edit: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { RowView(self) }

    private final class RowView: LedgerUIFormContentView<LedgerUIImportRow> {
        private let row = UIStackView()

        override func build() {
            row.axis = .horizontal
            row.alignment = .top
            pin(row, NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 16))
            // Under a row that opens, over the list's own.
            if content.edit != nil { LedgerUIFormLine.under(row, in: self) }
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            let box = ImportPress()
            box.tap = { [weak self] in self?.content.toggle.run(()) }
            box.accessibilityIdentifier = content.toggleID
            box.accessibilityLabel = content.toggleLabel
            let words = ImportPress()
            let line = facts(words)
            guard content.edit != nil else {
                // The box and the words are one button.
                box.words = words.words
                box.hold(LedgerUI.stack([ImportBox(on: content.on), line], axis: .horizontal, spacing: 12, alignment: .top),
                         NSDirectionalEdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0))
                box.allow(content.enabled)
                row.addArrangedSubview(box)
                return
            }
            box.hold(ImportBox(on: content.on))
            box.setContentHuggingPriority(.required, for: .horizontal)
            box.allow(content.enabled)
            words.hold(line, NSDirectionalEdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0))
            words.tap = { [weak self] in self?.content.edit?.run(()) }
            words.accessibilityIdentifier = content.editID
            words.accessibilityLabel = LedgerUI.spoken([
                content.title, content.detail, content.category.map { $0.isUncategorized ? $0.text : String(localized: "分类：\($0.text)") } ?? "",
                content.suggestion?.text ?? "", content.tags ?? "", content.hint?.text ?? "", content.attention?.text ?? "", content.amount,
            ])
            words.accessibilityHint = String(localized: "打开编辑")
            words.allow(content.enabled)
            row.addArrangedSubview(box)
            row.addArrangedSubview(words)
            row.setCustomSpacing(12, after: box)
        }

        /// What the row says, whose words `press` answers for.
        private func facts(_ press: ImportPress) -> UIView {
            let token: LedgerThemeToken = content.on ? .ink : .meta
            let title = ImportPiece.words(content.title, LedgerType.body, .medium, token)
            let detail = ImportPiece.words(content.detail, figures: true)
            let amount = ImportPiece.words(content.amount, LedgerType.body, .medium, token, figures: true)
            amount.setContentCompressionResistancePriority(.required, for: .horizontal)
            amount.setContentHuggingPriority(.required, for: .horizontal)
            press.words = [title, detail]
            let column = LedgerUI.stack([title, detail], spacing: 4, alignment: .leading)
            func add(_ note: Note, _ size: CGFloat, _ token: LedgerThemeToken, _ weight: UIFont.Weight = .regular) -> UILabel {
                let label = ImportPiece.words(note.text, size, weight, token, lines: 0)
                label.accessibilityIdentifier = note.identifier
                press.words.append(label)
                return label
            }
            /// Two points more over it than between the others.
            func apart(_ view: UIView) {
                if let last = column.arrangedSubviews.last { column.setCustomSpacing(6, after: last) }
                column.addArrangedSubview(view)
            }
            if let category = content.category {
                let tag = LedgerAgentCategoryTag(category)
                tag.accessibilityIdentifier = content.categoryID
                press.others.append(tag)
                column.addArrangedSubview(tag)
            }
            if let note = content.suggestion { column.addArrangedSubview(add(note, LedgerType.tiny, .meta)) }
            if let tags = content.tags {
                let label = ImportPiece.words(tags, LedgerType.tiny)
                press.words.append(label)
                column.addArrangedSubview(label)
            }
            if let note = content.hint { apart(add(note, LedgerType.note, .secondary)) }
            if let note = content.attention {
                let ring = LedgerUIWell(color: .clear, radius: nil)
                ring.layer.borderWidth = 1.5
                ring.layer.borderColor = UIColor.ledgerThemed(.ink).resolvedColor(with: traitCollection).cgColor
                ring.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIWell, _) in
                    view.layer.borderColor = UIColor.ledgerThemed(.ink).resolvedColor(with: view.traitCollection).cgColor
                }
                // Half its line lies outside the 6pt it takes.
                let mark = UIView()
                ring.translatesAutoresizingMaskIntoConstraints = false
                mark.addSubview(ring)
                NSLayoutConstraint.activate([
                    mark.widthAnchor.constraint(equalToConstant: 6),
                    mark.heightAnchor.constraint(equalToConstant: 6),
                    ring.widthAnchor.constraint(equalToConstant: 7.5),
                    ring.heightAnchor.constraint(equalToConstant: 7.5),
                    ring.centerXAnchor.constraint(equalTo: mark.centerXAnchor),
                    ring.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
                ])
                apart(LedgerUI.stack([mark, add(note, LedgerType.note, .ink, .semibold)], axis: .horizontal, spacing: 6, alignment: .center))
            }
            if let stamp = content.stamp {
                let label = LedgerUI.label(stamp, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.secondary))
                press.words.append(label)
                column.addArrangedSubview(label)
            }
            press.words.append(amount)
            column.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            return LedgerUI.stack([column, LedgerUI.spacer(), amount], axis: .horizontal, spacing: 6, alignment: .firstBaseline)
        }
    }
}

/// The working sets of the page and how many each has, in one glass capsule.
struct LedgerUIImportFilters: LedgerUIFormContent {
    struct Choice: Equatable {
        var id: String
        var title: String
        var count: Int
    }

    var choices: [Choice]
    var chosen: Int
    var enabled = true
    var choose: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { FiltersView(self) }

    private final class FiltersView: LedgerUIFormContentView<LedgerUIImportFilters> {
        private let row = UIStackView()

        /// A set's name and count in the middle of its part: smaller where they
        /// do not fit, and then the name cut short right before the count.
        private final class Words: UIView {
            private let name = UILabel(), count = UILabel()
            private let title: String
            private let picked: Bool
            private var scale: CGFloat = 1

            init(_ title: String, count number: Int, picked: Bool) {
                self.title = title
                self.picked = picked
                super.init(frame: .zero)
                name.textColor = .ledgerThemed(picked ? .ink : .meta)
                count.textColor = .ledgerThemed(.meta)
                count.text = "\(number)"
                addSubview(name)
                addSubview(count)
                write()
            }

            required init?(coder: NSCoder) { nil }

            private func write() {
                let words = LedgerUI.font(LedgerType.body, picked ? .semibold : .regular)
                name.font = words.withSize(words.pointSize * scale)
                count.font = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
                name.text = title
            }

            override var intrinsicContentSize: CGSize {
                let sizes = (name.intrinsicContentSize, count.intrinsicContentSize)
                return CGSize(width: UIView.noIntrinsicMetric, height: max(sizes.0.height, sizes.1.height))
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                guard bounds.width > 0 else { return }
                let before = scale
                scale = 1
                write()
                let digits = count.intrinsicContentSize, room = bounds.width - 4 - digits.width
                scale = min(1, max(0.8, room / name.intrinsicContentSize.width))
                if scale < 1 { write() }
                var kept = title
                while name.intrinsicContentSize.width > room + 0.5, !kept.isEmpty {
                    kept.removeLast()
                    name.text = kept + "…"
                }
                let size = name.intrinsicContentSize
                let left = max(0, (bounds.width - size.width - 4 - digits.width) / 2)
                name.frame = CGRect(x: left, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
                count.frame = CGRect(x: left + size.width + 4, y: (bounds.height - digits.height) / 2, width: digits.width, height: digits.height)
                if before != scale { invalidateIntrinsicContentSize() }
            }
        }

        override func build() {
            row.spacing = 2
            row.distribution = .fillEqually
            let ground = UIView()
            var host = ground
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
            LedgerUIPins(row, in: host, top: 3, bottom: 3).set(NSDirectionalEdgeInsets(top: 0, leading: 3, bottom: 0, trailing: 3))
            pin(ground, NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16), least: 42)
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            for (index, choice) in content.choices.enumerated() {
                let picked = index == content.chosen
                let label = Words(choice.title, count: choice.count, picked: picked)
                let key = LedgerUIEntryControl()
                if picked {
                    let mark = LedgerUIWell(color: UIColor.ledgerThemed(.ink).withAlphaComponent(0.08), radius: nil)
                    mark.isUserInteractionEnabled = false
                    LedgerUIPins(mark, in: key).set(.zero)
                }
                key.hold(label, centered: true)
                key.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
                key.tap = { [weak self] in self?.content.choose.run(index) }
                key.isEnabled = content.enabled
                key.alpha = content.enabled ? 1 : 0.5
                key.accessibilityIdentifier = choice.id
                key.accessibilityLabel = LedgerUI.spoken([choice.title, "\(choice.count)"])
                key.accessibilityTraits = picked ? [.button, .selected] : .button
                if !content.enabled { key.accessibilityTraits.insert(.notEnabled) }
                row.addArrangedSubview(key)
            }
        }
    }
}

/// A title that opens the lines after it, as a `DisclosureGroup` in a list.
struct LedgerUIImportFold: LedgerUIFormContent {
    /// Where the lines it opens start.
    static let inset: CGFloat = 36

    var id: String
    var title: String
    var open: Bool
    var enabled = true
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { FoldView(self) }

    private final class FoldView: LedgerUIFormContentView<LedgerUIImportFold> {
        private let press = ImportPress()
        private let title = UILabel()
        private let arrow = LedgerUI.symbol("chevron.right", size: 13.8, weight: .semibold, color: .ledgerThemed(.fill))

        override func build() {
            title.numberOfLines = 0
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            press.hold(LedgerUI.stack([title, arrow], axis: .horizontal, spacing: 12, alignment: .center),
                       NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16), centered: true)
            press.words = [title]
            press.tap = { [weak self] in self?.content.tap.run(()) }
            pin(press, .zero, least: LedgerUIFormStyle.plain.leastRow)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
            // The arrow grows with the words, as a list's own does.
            arrow.image = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(
                pointSize: LedgerTextSizeOverride.scaledValue(13.8, style: .body), weight: .semibold))
            press.allow(content.enabled)
            // Only the rows under it fade while the page is busy.
            press.alpha = 1
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = content.title
            press.accessibilityValue = content.open ? String(localized: "已展开") : String(localized: "已收起")
            let turn = { [self] in arrow.transform = content.open ? CGAffineTransform(rotationAngle: .pi / 2) : .identity }
            if window != nil, !UIAccessibility.isReduceMotionEnabled { UIView.animate(withDuration: 0.25, animations: turn) } else { turn() }
        }
    }
}

/// A small name and its value at the end of the line.
struct LedgerUIImportPair: LedgerUIFormContent {
    var title: String
    var value: String

    func makeContentView() -> any UIView & UIContentView { PairView(self) }

    private final class PairView: LedgerUIFormContentView<LedgerUIImportPair> {
        private let row = UIStackView()

        override func build() {
            row.alignment = .center
            pin(row, NSDirectionalEdgeInsets(top: 15, leading: LedgerUIImportFold.inset, bottom: 15, trailing: 16), least: LedgerUIFormStyle.plain.leastWords)
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            let title = ImportPiece.words(content.title, lines: 0)
            let value = ImportPiece.words(content.value, LedgerType.note, .regular, .secondary, lines: 0)
            value.textAlignment = .right
            // The name keeps its width and the value wraps in all that is left.
            title.setContentHuggingPriority(.required, for: .horizontal)
            title.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            value.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            row.addArrangedSubview(ImportWords(LedgerUI.stack([title, value], axis: .horizontal, spacing: 12, alignment: .center),
                                               words: [title, value]))
        }
    }
}

// MARK: - Bank rows

/// Entries of the ledger that a bank row speaks of, for the person to look
/// at: who and how much, and what is known of each.
struct LedgerUIImportFindings: LedgerUIFormContent {
    struct Line: Equatable {
        var title: String
        var amount: String
        var hint: String?
        var code: String
        /// The code is a file's place, cut in the middle.
        var place = false
    }

    var lines: [Line]

    func makeContentView() -> any UIView & UIContentView { FindingsView(self) }

    private final class FindingsView: LedgerUIFormContentView<LedgerUIImportFindings> {
        private let column = UIStackView()

        override func build() {
            column.axis = .vertical
            column.spacing = 6
            pin(column, NSDirectionalEdgeInsets(top: 21, leading: 16, bottom: 21, trailing: 16))
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            for line in content.lines {
                let title = ImportPiece.words(line.title, LedgerType.body, .medium, .ink)
                let amount = ImportPiece.words(line.amount, LedgerType.body, .regular, .ink, figures: true)
                amount.setContentCompressionResistancePriority(.required, for: .horizontal)
                amount.setContentHuggingPriority(.required, for: .horizontal)
                let code = LedgerUI.label(line.code, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta), lines: line.place ? 1 : 0)
                if line.place { code.lineBreakMode = .byTruncatingMiddle }
                var words = [title, amount]
                var views: [UIView] = [LedgerUI.stack([title, LedgerUI.spacer(), amount], axis: .horizontal, spacing: 4, alignment: .firstBaseline)]
                if let hint = line.hint {
                    let label = ImportPiece.words(hint, LedgerType.note, .regular, .secondary, lines: 0)
                    words.append(label)
                    views.append(label)
                }
                words.append(code)
                views.append(code)
                column.addArrangedSubview(ImportWords(LedgerUI.stack(views, spacing: line.place ? 2 : 4), words: words))
            }
        }
    }
}

/// The page is being read.
struct LedgerUIImportBusy: LedgerUIFormContent {
    var text: String
    /// Where its words, and the hairlines around it, start.
    @MainActor static var inset: CGFloat { 26 + LedgerUISmallWheel.room }

    func makeContentView() -> any UIView & UIContentView { BusyView(self) }

    private final class BusyView: LedgerUIFormContentView<LedgerUIImportBusy> {
        private let row = UIStackView()

        override func build() { pin(row, NSDirectionalEdgeInsets(top: 23, leading: 16, bottom: 23, trailing: 16)) }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            let words = ImportPiece.words(content.text, lines: 0)
            let wheel = LedgerUISmallWheel(roomy: true)
            wheel.setContentHuggingPriority(.required, for: .horizontal)
            row.addArrangedSubview(ImportWords(LedgerUI.stack([wheel, words], axis: .horizontal, spacing: 10, alignment: .center), words: [words]))
        }
    }
}

extension LedgerUIImportRow {
    /// A bank row matched to an entry that is there: the day the import, or
    /// 补写记账日, writes onto it.
    static func fill(_ fill: LedgerImportPostDateFill, on: Bool, enabled: Bool, toggle: @escaping () -> Void) -> LedgerUIFormItem {
        let name = fill.payee.isEmpty ? fill.narration : fill.payee
        let payee = name.isEmpty ? String(localized: "未命名交易") : name
        let amount = fill.amount.hasPrefix("-") ? String(fill.amount.dropFirst()) : fill.amount
        return .content(id: "fill-\(fill.id)", LedgerUIImportRow(
            title: payee, detail: String(localized: "\(fill.date) · 银行 \(fill.bankPayee)"), amount: "\(amount) \(fill.currency)", on: on,
            stamp: String(localized: "记账日 \(fill.postDate)"), enabled: enabled, toggleID: "import-post-date-fill-\(fill.id)",
            toggleLabel: on ? String(localized: "跳过为 \(payee) 补写记账日") : String(localized: "为 \(payee) 补写记账日"),
            toggle: LedgerUIFormAction { toggle() }), ruled: true)
    }
}
#endif
