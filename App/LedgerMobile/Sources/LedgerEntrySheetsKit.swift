#if os(iOS)
import UIKit

// What 记一笔's sheets show, in UIKit: a month to pick a day in, tags to pick
// and to write, and the entry as it is about to be written. Each is a content
// of a card page (`LedgerUICardPart.content`).

/// `DatePicker(...).datePickerStyle(.graphical)`.
struct LedgerUIDayCalendar: LedgerUIFormContent {
    var date: Date
    var pick: LedgerUIFormAction<Date>

    func makeContentView() -> any UIView & UIContentView { CalendarView(self) }

    private final class CalendarView: LedgerUIFormContentView<LedgerUIDayCalendar> {
        private let picker = UIDatePicker()

        override func build() {
            picker.datePickerMode = .date
            picker.preferredDatePickerStyle = .inline
            picker.tintColor = .ledgerThemed(.ink)
            picker.accessibilityLabel = String(localized: "日期")
            picker.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.pick.run(picker.date)
            }, for: .valueChanged)
            pin(picker, .zero)
        }

        override func fill() {
            if picker.date != content.date { picker.date = content.date }
        }
    }
}

/// A new tag, and 添加 once something is written.
struct LedgerUITagField: LedgerUIFormContent {
    var text: String
    /// The caret in the page's ink rather than the system's colour.
    var inked = false
    var change: LedgerUIFormAction<String>
    var add: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { FieldView(self) }

    private final class FieldView: LedgerUIFormContentView<LedgerUITagField>, LedgerUIFormWriting, UITextFieldDelegate {
        private let field = UITextField()
        private let add = LedgerUIEntryControl()
        private let label = UILabel()
        var writing: UIView? { field.isFirstResponder ? field : nil }

        override func build() {
            backgroundColor = LedgerUIPalette.surface
            layer.cornerRadius = LedgerRound.inset
            layer.cornerCurve = .continuous
            field.delegate = self
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.returnKeyType = .done
            field.textColor = .ledgerThemed(.ink)
            field.placeholder = String(localized: "新标签")
            field.accessibilityLabel = String(localized: "新标签")
            field.accessibilityIdentifier = "manual-entry-tag-field"
            field.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.change.run(field.text ?? "")
            }, for: .editingChanged)
            label.textAlignment = .center
            add.hold(label, centered: true)
            add.accessibilityLabel = String(localized: "添加")
            add.tap = { [weak self] in self?.content.add.run(()) }
            let row = LedgerUI.stack([field, add], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
            pin(row, NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card), least: 52)
            NSLayoutConstraint.activate([
                field.heightAnchor.constraint(equalTo: row.heightAnchor),
                add.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
                add.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
        }

        override func fill() {
            field.font = LedgerUI.font(LedgerType.body)
            field.tintColor = content.inked ? .ledgerThemed(.ink) : .systemBlue
            LedgerUI.set(label, String(localized: "添加"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            label.textAlignment = .center
            add.isHidden = content.text.isEmpty
            rebind()
        }

        override func rebind() {
            if field.markedTextRange == nil, field.text != content.text { field.text = content.text }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            content.add.run(())
            return true
        }
    }
}

/// Tags in capsules, as many to a row as are at least 140pt wide.
struct LedgerUITagGrid: LedgerUIFormContent {
    var tags: [String]
    var chosen: Set<String>
    var toggle: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { GridView(self) }

    private final class GridView: LedgerUIFormContentView<LedgerUITagGrid> {
        private var views: [String: TagView] = [:]
        private var height: NSLayoutConstraint!

        override func build() {
            height = heightAnchor.constraint(equalToConstant: 44)
            height.priority = .init(998)
            height.isActive = true
        }

        override func fill() {
            var kept: [String: TagView] = [:]
            for tag in content.tags where kept[tag] == nil {
                let view = views[tag] ?? TagView()
                view.fill(tag, chosen: content.chosen.contains(tag))
                view.tap = { [weak self] in self?.content.toggle.run(tag) }
                if view.superview == nil { addSubview(view) }
                kept[tag] = view
            }
            for (tag, view) in views where kept[tag] == nil { view.removeFromSuperview() }
            views = kept
            accessibilityElements = content.tags.compactMap { kept[$0] }
            place()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            place()
        }

        private func place() {
            guard bounds.width > 0 else { return }
            let gap: CGFloat = 8
            let across = max(1, Int((bounds.width + gap) / (140 + gap)))
            let side = (bounds.width - gap * CGFloat(across - 1)) / CGFloat(across)
            let tall = max(44, LedgerUI.font(LedgerType.body).lineHeight.rounded(.up))
            var seen: Set<String> = []
            let shown = content.tags.filter { seen.insert($0).inserted }.compactMap { views[$0] }
            for (index, view) in shown.enumerated() {
                let slot = CGFloat(index % across) * (side + gap)
                view.frame = CGRect(x: effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.width - slot - side : slot,
                                    y: CGFloat(index / across) * (tall + gap), width: side, height: tall)
            }
            let rows = CGFloat((shown.count + across - 1) / across)
            let total = max(0, rows * (tall + gap) - gap)
            if abs(height.constant - total) > 0.1 { height.constant = total }
        }
    }

    private final class TagView: LedgerUIEntryControl {
        private let label = UILabel()

        init() {
            super.init()
            label.numberOfLines = 1
            layer.cornerCurve = .continuous
            hold(label, NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12), centered: true)
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ tag: String, chosen: Bool) {
            LedgerUI.set(label, "#" + tag, font: LedgerUI.font(LedgerType.body, chosen ? .medium : .regular), color: .ledgerThemed(chosen ? .onMark : .ink))
            label.textAlignment = .center
            backgroundColor = .ledgerThemed(chosen ? .mark : .sunken)
            accessibilityLabel = "#" + tag
            accessibilityTraits = chosen ? [.button, .selected] : .button
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = bounds.height / 2
        }
    }
}

// MARK: - The entry about to be written

/// A line in the colour of income: the ledger was checked with the entry in.
struct LedgerUIEntryVerdict: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { VerdictView(self) }

    private final class VerdictView: LedgerUIFormContentView<LedgerUIEntryVerdict> {
        private let label = UILabel()
        private let check = LedgerUI.symbol("checkmark", size: LedgerType.body, weight: .medium, color: .ledgerThemed(.income))

        override func build() {
            label.numberOfLines = 0
            pin(LedgerUI.stack([check, label], axis: .horizontal, spacing: 8, alignment: .center), .zero)
        }

        override func fill() {
            let font = LedgerUI.font(LedgerType.body, .medium)
            // Grows with the words beside it.
            check.image = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(font: font))
            LedgerUI.set(label, content.text, font: font, color: .ledgerThemed(.income))
        }
    }
}

/// The amount and where it goes, or the entry's name, over a quiet line.
struct LedgerUIEntrySummary: LedgerUIFormContent {
    struct Route: Equatable {
        var symbol: String
        var amount: String
        var from: String
        var to: String
    }

    var route: Route?
    var title: String
    var caption: String

    func makeContentView() -> any UIView & UIContentView { SummaryView(self) }

    /// Drawn once: an entry about to be written does not change.
    private final class SummaryView: LedgerUIFormContentView<LedgerUIEntrySummary> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            var lines: [UIView] = []
            if let route = content.route {
                let figure = UILabel()
                figure.attributedText = NSAttributedString(string: route.amount, attributes: [
                    .font: LedgerAgentRowType.font(LedgerType.entry, .semibold, relativeTo: .largeTitle).ledgerMonospacedDigits,
                    .foregroundColor: UIColor.ledgerThemed(.ink), .kern: -1,
                ])
                figure.adjustsFontSizeToFitWidth = true
                figure.minimumScaleFactor = 0.4
                figure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                let symbol = LedgerUI.label(route.symbol, font: LedgerAgentRowType.font(LedgerType.title, .medium, relativeTo: .title1),
                                            color: .ledgerThemed(.meta), lines: 1)
                symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
                symbol.setContentHuggingPriority(.required, for: .horizontal)
                lines.append(LedgerUI.stack([symbol, figure], axis: .horizontal, spacing: 4, alignment: .lastBaseline))
                let ends = [route.from, route.to].map {
                    LedgerUI.label($0, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
                }
                ends[0].setContentHuggingPriority(.required, for: .horizontal)
                ends[1].setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                let arrow = LedgerUI.symbol("arrow.right", size: 11, weight: .semibold, color: .ledgerThemed(.ink))
                lines.append(LedgerUI.stack([ends[0], arrow, ends[1]], axis: .horizontal, spacing: 6, alignment: .center))
            } else {
                lines.append(LedgerUI.label(content.title, font: LedgerUI.font(LedgerType.title, .semibold), color: .ledgerThemed(.ink)))
            }
            lines.append(LedgerUI.label(content.caption, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta)))
            pin(LedgerUI.stack(lines, spacing: 4), .zero)
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            let said = content.route.map { [$0.symbol + $0.amount, $0.from, String(localized: "到"), $0.to] } ?? [content.title]
            accessibilityLabel = LedgerUI.spoken(said + [content.caption])
        }
    }
}

/// The lines a ledger file gains, which scroll sideways.
struct LedgerUIEntrySource: LedgerUIFormContent {
    var path: String
    var lines: String

    func makeContentView() -> any UIView & UIContentView { SourceView(self) }

    private final class SourceView: LedgerUIFormContentView<LedgerUIEntrySource> {
        private let path = UILabel()
        private let lines = UILabel()

        override func build() {
            backgroundColor = LedgerUIPalette.surface
            layer.cornerRadius = LedgerRound.inset
            layer.cornerCurve = .continuous
            path.numberOfLines = 0
            lines.numberOfLines = 0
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
                scroll.heightAnchor.constraint(equalTo: lines.heightAnchor),
            ])
            pin(LedgerUI.stack([path, scroll], spacing: 6), NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
        }

        override func fill() {
            LedgerUI.set(path, content.path, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
            // Its lines keep their length.
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            paragraph.lineBreakMode = .byClipping
            lines.attributedText = NSAttributedString(string: content.lines, attributes: [
                .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.ink), .paragraphStyle: paragraph,
            ])
        }
    }
}
#endif
