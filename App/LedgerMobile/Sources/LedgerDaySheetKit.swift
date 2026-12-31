#if os(iOS)
import SwiftUI
import UIKit

// One day's spending in its sheet: the day and its arrows, the total against
// the month's average, the week in bars, the categories, and the rows.

// MARK: - Its head

/// The day between its arrows, the eye over the amounts, and the way out.
struct LedgerUIDayHead: LedgerUIFormContent {
    var title: String
    var meta: String
    var later: Bool
    var amountsVisible: Bool
    var step: LedgerUIFormAction<Int>
    var toggle: LedgerUIFormAction<Void>
    var close: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUIDayHead> {
        private let title = LedgerUIFitLabel(least: 0.7)
        private let meta = UILabel()
        private let words = UIView()
        private lazy var before = arrow("chevron.left", String(localized: "前一天"), "day-sheet-previous", -1)
        private lazy var after = arrow("chevron.right", String(localized: "后一天"), "day-sheet-next", 1)
        private let eye = LedgerUIEntryControl()
        private let mark = UIImageView()

        private func arrow(_ symbol: String, _ label: String, _ id: String, _ delta: Int) -> LedgerUIEntryControl {
            let control = LedgerUIEntryControl()
            let image = LedgerUI.symbol(symbol, size: 16, weight: .semibold, color: .ledgerThemed(.ink))
            control.hold(image)
            Self.size(control, 40)
            control.accessibilityLabel = label
            control.accessibilityIdentifier = id
            control.tap = { [weak self] in self?.content.step.run(delta) }
            return control
        }

        private static func size(_ view: UIView, _ width: CGFloat) {
            NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: width), view.heightAnchor.constraint(equalToConstant: 44)])
        }

        override func build() {
            LedgerUIPins(LedgerUI.stack([title, meta], spacing: 1), in: words).set(.zero)
            words.isAccessibilityElement = true
            words.accessibilityTraits = .staticText
            words.accessibilityIdentifier = "day-sheet-title"
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            for label in [title, meta] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            eye.hold(mark)
            Self.size(eye, 36)
            eye.tap = { [weak self] in self?.content.toggle.run(()) }
            let close = LedgerUIEntryControl()
            let disc = LedgerUIWell(radius: 15)
            let cross = LedgerUI.symbol("xmark", size: 12, weight: .semibold, color: .ledgerThemed(.secondary))
            for view in [disc, cross] {
                view.isUserInteractionEnabled = false
                view.translatesAutoresizingMaskIntoConstraints = false
                close.addSubview(view)
                NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo: close.centerXAnchor), view.centerYAnchor.constraint(equalTo: close.centerYAnchor)])
            }
            NSLayoutConstraint.activate([disc.widthAnchor.constraint(equalToConstant: 30), disc.heightAnchor.constraint(equalToConstant: 30)])
            Self.size(close, 44)
            close.accessibilityLabel = String(localized: "关闭")
            close.accessibilityIdentifier = "day-sheet-close"
            close.tap = { [weak self] in self?.content.close.run(()) }
            let line = LedgerUI.stack([before, words, after, eye, close], axis: .horizontal, alignment: .center)
            line.setCustomSpacing(2, after: before)
            pin(line, NSDirectionalEdgeInsets(top: 16, leading: 8, bottom: 2, trailing: 8))
        }

        override func fill() {
            title.show(content.title, font: LedgerAgentRowType.font(LedgerType.title, .semibold, relativeTo: .title2), color: .ledgerThemed(.ink))
            meta.text = content.meta
            meta.font = .monospacedDigitSystemFont(ofSize: LedgerType.note, weight: .regular)
            meta.textColor = .ledgerThemed(.meta)
            words.accessibilityLabel = LedgerUI.spoken([content.title, content.meta])
            after.isEnabled = content.later
            after.accessibilityTraits = content.later ? .button : [.button, .notEnabled]
            after.subviews.first?.tintColor = .ledgerThemed(content.later ? .ink : .ruleStrong)
            mark.image = LedgerAgentRowType.symbol(content.amountsVisible ? "eye.slash" : "eye", size: 14, weight: .medium)
            mark.tintColor = .ledgerThemed(.secondary)
            eye.accessibilityLabel = content.amountsVisible ? String(localized: "隐藏金额") : String(localized: "显示金额")
        }
    }
}

// MARK: - Its total

/// What the day came to against the month's daily average, closed by a double rule.
struct LedgerUIDayTotal: LedgerUIFormContent {
    var symbol: String
    /// Nothing while it is read.
    var figure: String?
    var average: [String]

    func makeContentView() -> any UIView & UIContentView { TotalView(self) }

    private final class TotalView: LedgerUIFormContentView<LedgerUIDayTotal> {
        private let total = UILabel()
        private let average = [UILabel(), UILabel()]
        private lazy var beside = LedgerUI.stack(average, spacing: 1)
        private lazy var share = beside.widthAnchor.constraint(equalToConstant: 0)

        override func build() {
            total.adjustsFontSizeToFitWidth = true
            total.minimumScaleFactor = 0.6
            total.accessibilityIdentifier = "day-sheet-total"
            total.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            total.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            for label in average {
                label.numberOfLines = 0
                label.textAlignment = .right
            }
            share.priority = .required - 1
            let line = LedgerUI.stack([total, beside], axis: .horizontal, spacing: 12, alignment: .bottom)
            let rules = (0..<2).map { _ in
                let rule = LedgerUIWell(color: .ledgerThemed(.ink), radius: 0)
                rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
                return rule
            }
            let column = LedgerUI.stack([line, rules[0], rules[1]], spacing: 2)
            column.setCustomSpacing(12, after: line)
            pin(column, NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 0, trailing: 20))
        }

        override func fill() {
            let font = LedgerAgentRowType.font(LedgerType.hero, .medium, relativeTo: .largeTitle).ledgerMonospacedDigits
            let text = NSMutableAttributedString()
            if let figure = content.figure {
                text.append(NSAttributedString(string: content.symbol, attributes: [
                    .font: UIFont.systemFont(ofSize: LedgerType.body), .foregroundColor: UIColor.ledgerThemed(.meta),
                ]))
                text.append(NSAttributedString(string: figure, attributes: [.font: font, .foregroundColor: UIColor.ledgerThemed(.expense)]))
            } else {
                text.append(NSAttributedString(string: "—", attributes: [.font: font, .foregroundColor: UIColor.ledgerThemed(.meta)]))
            }
            total.attributedText = text
            for (index, label) in average.enumerated() {
                label.text = content.average.indices.contains(index) ? content.average[index] : nil
                label.font = LedgerAgentRowType.font(LedgerType.note, relativeTo: .caption1).ledgerMonospacedDigits
                label.textColor = .ledgerThemed(.secondary)
                label.isHidden = label.text == nil
            }
            beside.isHidden = content.average.isEmpty
            setNeedsLayout()
        }

        /// Where both do not fit, the average wraps in no less than half.
        override func layoutSubviews() {
            let room = bounds.width - 40 - 12
            if room > 0, !beside.isHidden {
                let font = LedgerAgentRowType.font(LedgerType.note, relativeTo: .caption1).ledgerMonospacedDigits
                let wanted = content.average.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
                let width = min(wanted, max(room / 2, room - ceil(total.attributedText?.size().width ?? 0)))
                if share.constant != width || !share.isActive {
                    share.constant = width
                    share.isActive = true
                    for label in average { label.preferredMaxLayoutWidth = width }
                    invalidateIntrinsicContentSize()
                }
            }
            super.layoutSubviews()
        }
    }
}

// MARK: - Its week

/// The week's days in bars; another day is opened from its own.
struct LedgerUIDayWeek: LedgerUIFormContent {
    struct Day: Equatable {
        enum Bar: Equatable {
            case ahead
            case none
            /// Of the week's highest.
            case share(CGFloat)
        }

        var id: String
        var label: String
        var bar: Bar
        var selected: Bool
        var spoken: String
    }

    var days: [Day]
    var pick: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { WeekView(self) }

    private final class WeekView: LedgerUIFormContentView<LedgerUIDayWeek> {
        private let row = UIStackView()

        override func build() {
            row.distribution = .fillEqually
            row.spacing = 4
            row.translatesAutoresizingMaskIntoConstraints = false
            let box = UIView()
            box.addSubview(row)
            // Labels wider than their share push the days out over both edges.
            let fit = row.widthAnchor.constraint(equalTo: box.widthAnchor)
            fit.priority = .defaultHigh
            NSLayoutConstraint.activate([
                fit, row.widthAnchor.constraint(greaterThanOrEqualTo: box.widthAnchor), row.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                row.topAnchor.constraint(equalTo: box.topAnchor), row.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            ])
            pin(box, NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 4, trailing: 16))
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            for day in content.days { row.addArrangedSubview(column(day)) }
        }

        private func column(_ day: Day) -> UIView {
            let bar: UIView, height: CGFloat
            switch day.bar {
            case .ahead: (bar, height) = (DashedBox(), 10)
            case .none: (bar, height) = (LedgerUIWell(color: .ledgerThemed(.rule), radius: 0), 2)
            case let .share(share):
                let mark = LedgerUIWell(color: .ledgerThemed(day.selected ? .expense : .ruleStrong), radius: 3)
                mark.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
                (bar, height) = (mark, max(3, 58 * share))
            }
            let label = LedgerUI.label(day.label, font: LedgerAgentRowType.font(LedgerType.tiny, day.selected ? .semibold : .regular, relativeTo: .caption2),
                                       color: .ledgerThemed(day.selected ? .ink : .meta), lines: 1)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            let under = LedgerUIWell(color: day.selected ? .ledgerThemed(.ink) : .clear, radius: 0)
            let parts = [bar, label, under]
            let control = LedgerUIEntryControl()
            for part in parts {
                part.isUserInteractionEnabled = false
                part.translatesAutoresizingMaskIntoConstraints = false
                control.addSubview(part)
                part.centerXAnchor.constraint(equalTo: control.centerXAnchor).isActive = true
            }
            NSLayoutConstraint.activate([
                bar.widthAnchor.constraint(equalToConstant: 20), bar.heightAnchor.constraint(equalToConstant: height),
                under.widthAnchor.constraint(equalToConstant: 14), under.heightAnchor.constraint(equalToConstant: 2),
                bar.topAnchor.constraint(greaterThanOrEqualTo: control.topAnchor, constant: 5),
                label.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 5),
                under.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 3),
                under.bottomAnchor.constraint(equalTo: control.bottomAnchor),
                control.heightAnchor.constraint(greaterThanOrEqualToConstant: 92),
                control.widthAnchor.constraint(greaterThanOrEqualTo: label.widthAnchor),
            ])
            let enabled = day.bar != .ahead
            control.isEnabled = enabled
            // As SwiftUI greys the words of a button that is off.
            if !enabled { control.alpha = 0.5 }
            control.accessibilityLabel = day.spoken
            control.accessibilityIdentifier = "day-sheet-week-\(day.id)"
            var traits: UIAccessibilityTraits = .button
            if day.selected { traits.insert(.selected) }
            if !enabled { traits.insert(.notEnabled) }
            control.accessibilityTraits = traits
            control.tap = { [weak self] in
                if !day.selected { self?.content.pick.run(day.id) }
            }
            return control
        }
    }

    /// The place of a day that has yet to come.
    private final class DashedBox: UIView {
        private let line = CAShapeLayer()

        init() {
            super.init(frame: .zero)
            line.fillColor = nil
            line.lineWidth = 1
            line.lineDashPattern = [3, 3]
            layer.addSublayer(line)
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: DashedBox, _) in view.setNeedsLayout() }
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            line.frame = bounds
            line.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2.5).cgPath
            line.strokeColor = UIColor.ledgerThemed(.ruleStrong).resolvedColor(with: traitCollection).cgColor
        }
    }
}

// MARK: - Its categories

/// The day's largest categories as shares of one bar, and what each came to.
struct LedgerUIDaySplit: LedgerUIFormContent {
    struct Part: Equatable {
        var text: String
        var amount: Int
        var token: LedgerThemeToken
    }

    var parts: [Part]

    func makeContentView() -> any UIView & UIContentView { SplitView(self) }

    private final class SplitView: LedgerUIFormContentView<LedgerUIDaySplit> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let sum = CGFloat(max(1, content.parts.reduce(0) { $0 &+ $1.amount }))
            let bar = ShareBar(content.parts.map { (CGFloat($0.amount) / sum, UIColor.ledgerThemed($0.token)) })
            let font = LedgerAgentRowType.font(LedgerType.note, relativeTo: .caption1).ledgerMonospacedDigits
            let names = content.parts.map { part -> UIView in
                let swatch = LedgerUIWell(color: .ledgerThemed(part.token), radius: 2)
                NSLayoutConstraint.activate([swatch.widthAnchor.constraint(equalToConstant: 8), swatch.heightAnchor.constraint(equalToConstant: 8)])
                return LedgerUI.stack([swatch, LedgerUI.label(part.text, font: font, color: .ledgerThemed(.secondary), lines: 1)],
                                      axis: .horizontal, spacing: 6, alignment: .center)
            }
            pin(LedgerUI.stack([bar, LedgerUIBudgetFlow(names, spacing: 14, gap: 4)], spacing: 8), NSDirectionalEdgeInsets(top: 14, leading: 20, bottom: 0, trailing: 20))
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityLabel = content.parts.map(\.text).joined(separator: "，")
            accessibilityIdentifier = "day-sheet-categories"
        }
    }

    private final class ShareBar: UIView {
        private let shares: [CGFloat]

        init(_ parts: [(share: CGFloat, color: UIColor)]) {
            shares = parts.map(\.share)
            super.init(frame: .zero)
            layer.cornerRadius = 3
            layer.cornerCurve = .continuous
            clipsToBounds = true
            for part in parts { addSubview(LedgerUIWell(color: part.color, radius: 0)) }
            heightAnchor.constraint(equalToConstant: 8).isActive = true
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            let room = bounds.width - CGFloat(shares.count - 1) * 2
            let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
            var x: CGFloat = 0
            for (view, share) in zip(subviews, shares) {
                let width = max(2, room * share)
                view.frame = CGRect(x: mirrored ? bounds.width - x - width : x, y: 0, width: width, height: bounds.height)
                x += width + 2
            }
        }
    }
}

// MARK: - Its rows

/// One of the day's expenses: its category's symbol, what it was, and how much.
struct LedgerUIDayEntry: LedgerUIFormContent {
    var line: Int
    var symbol: String
    var color: UIColor
    var title: String
    var category: String
    var note: String
    var tags: [String]
    var figure: LedgerUIFigure
    /// In place of an amount that has no room.
    var short: String
    var enabled = true
    /// It stands on this alone, and opens nothing.
    var alone: UIColor?
    var tap: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { EntryView(self) }

    private final class EntryView: LedgerUIFormContentView<LedgerUIDayEntry> {
        private let amount = UILabel()
        private var shown = CGFloat.zero

        /// `ledgerScaledFont`: grows with the text size, but not past the last ordinary one.
        private static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
            .systemFont(ofSize: (size * min(LedgerTextSizeOverride.growth, 23.0 / 17)).rounded(.toNearestOrEven), weight: weight)
        }

        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let press = ImportPress()
            let large = LedgerTextSizeOverride.isLarge
            let ground = LedgerUIWell(color: content.color.withAlphaComponent(0.14), radius: nil)
            let icon = LedgerUI.symbol(content.symbol, size: 15, weight: .semibold, color: content.color)
            icon.translatesAutoresizingMaskIntoConstraints = false
            ground.addSubview(icon)
            NSLayoutConstraint.activate([
                ground.widthAnchor.constraint(equalToConstant: 38), ground.heightAnchor.constraint(equalToConstant: 38),
                icon.centerXAnchor.constraint(equalTo: ground.centerXAnchor), icon.centerYAnchor.constraint(equalTo: ground.centerYAnchor),
            ])
            let title = LedgerUI.label(content.title, font: Self.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: 1)
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            amount.text = content.figure.text
            amount.font = .monospacedDigitSystemFont(ofSize: LedgerType.body, weight: .semibold)
            amount.textColor = .ledgerThemed(content.figure.token)
            amount.adjustsFontSizeToFitWidth = true
            amount.minimumScaleFactor = 0.65
            amount.accessibilityIdentifier = "transaction-card-amount-\(content.line)"
            amount.setContentHuggingPriority(.required, for: .horizontal)
            amount.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            let head = LedgerUI.stack([title, amount], axis: large ? .vertical : .horizontal, spacing: large ? 8 : 12, alignment: large ? .leading : .firstBaseline)

            let category = LedgerUI.label(content.category, font: Self.font(LedgerType.note, .medium), color: .ledgerThemed(.secondary), lines: large ? 0 : 1)
            category.accessibilityIdentifier = "transaction-category-\(content.line)"
            category.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            category.setContentHuggingPriority(.required, for: .horizontal)
            var under: [UIView] = [category]
            let note = LedgerUI.label("· \(content.note)", font: Self.font(LedgerType.note), color: .secondaryLabel, lines: 1)
            if !content.note.isEmpty {
                note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                note.setContentHuggingPriority(.defaultHigh, for: .horizontal)
                under.append(note)
            }
            if !content.tags.isEmpty { under.append(LedgerUI.symbol("tag", size: 10, color: .tertiaryLabel)) }
            if !large { under.append(LedgerUI.spacer()) }
            let context = LedgerUI.stack(under, axis: large ? .vertical : .horizontal, spacing: large ? 2 : 4, alignment: large ? .leading : .center)
            let words = LedgerUI.stack([head, context], spacing: 4)
            let arrow = LedgerUI.symbol("chevron.right", size: UIFont.preferredFont(forTextStyle: .body).pointSize * 0.8, weight: .semibold, color: .tertiaryLabel)
            let shown = [title, amount, category] + (content.note.isEmpty ? [] : [note])
            if let color = content.alone {
                let well = LedgerUIWell(color: color, radius: LedgerRound.card)
                let row = LedgerUI.stack([ground, words], axis: .horizontal, spacing: 12, alignment: .center)
                LedgerUIPins(row, in: well, top: 10, bottom: 10).set(NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                pin(well, .zero)
                self.shown = 0
                return
            }
            let line = LedgerUI.stack([ground, words, arrow], axis: .horizontal, spacing: 12, alignment: .center)
            line.setCustomSpacing(10, after: words)
            press.hold(line, NSDirectionalEdgeInsets(top: 20.5, leading: 16, bottom: 20.5, trailing: 17 + 2 / 3))
            press.words = shown
            press.accessibilityIdentifier = "transaction-row-\(content.line)"
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.figure.spoken, content.category, content.note, content.tags.map { "#\($0)" }.joined(separator: " ")])
            press.allow(content.enabled)
            press.tap = { [weak self] in self?.content.tap?.run(()) }
            pin(press, .zero)
            let rule = LedgerUIWell(color: .separator, radius: 0)
            rule.translatesAutoresizingMaskIntoConstraints = false
            addSubview(rule)
            NSLayoutConstraint.activate([
                rule.heightAnchor.constraint(equalToConstant: 2 / 3),
                rule.leadingAnchor.constraint(equalTo: words.leadingAnchor),
                rule.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
                rule.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            self.shown = 0
        }

        /// An amount that would be cut is said in fewer figures.
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, bounds.width != shown else { return }
            shown = bounds.width
            let whole = (content.figure.text as NSString).size(withAttributes: [.font: amount.font as Any]).width
            // The symbol, the arrow and the gaps take the rest.
            amount.text = whole > bounds.width - 130 ? content.short : content.figure.text
        }
    }
}

extension LedgerUIDayEntry {
    init(_ transaction: LedgerTransaction, accountLabels: [String: String] = [:], amountsVisible: Bool) {
        let presentation = TransactionPresentation(transaction: transaction)
        let visual = TransactionVisualCategory.resolve(transaction: transaction, presentation: presentation, accountLabels: accountLabels)
        let prefix = amountPrefix(presentation.kind)
        let figure = LedgerUIFigure(presentation.minorUnits, presentation.currency, prefix: prefix, token: presentation.kind == .income ? .income : .ink,
                                    amountsVisible: amountsVisible)
        let short = prefix + MoneyText.formatCompact(minorUnits: presentation.minorUnits, currency: presentation.currency).replacingOccurrences(of: "-", with: "−")
        self.init(line: transaction.source.line, symbol: visual.iconName, color: UIColor(visual.color), title: presentation.title,
                  category: TransactionCategoryPresentation(transaction: transaction, accountLabels: accountLabels).label,
                  note: transaction.payee.isEmpty ? "" : transaction.narration, tags: transaction.tags ?? [], figure: figure,
                  short: amountsVisible ? short : figure.text)
    }
}

// MARK: - What else it says

/// The day had no expenses, or its rows are on their way.
struct LedgerUIDayEmpty: LedgerUIFormContent {
    func makeContentView() -> any UIView & UIContentView { EmptyView(self) }

    private final class EmptyView: LedgerUIFormContentView<LedgerUIDayEmpty> {
        override func build() {
            let title = LedgerUI.label(String(localized: "这一天没有花钱"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            let detail = LedgerUI.label(String(localized: "收入和转账不在这里显示"), font: LedgerAgentRowType.font(LedgerType.note, relativeTo: .caption1),
                                        color: .ledgerThemed(.meta))
            for label in [title, detail] { label.textAlignment = .center }
            title.accessibilityIdentifier = "day-sheet-empty"
            pin(LedgerUI.stack([title, detail], spacing: 4), NSDirectionalEdgeInsets(top: 26, leading: 20, bottom: 14, trailing: 20))
        }
    }
}

struct LedgerUIDaySkeleton: LedgerUIFormContent {
    func makeContentView() -> any UIView & UIContentView { SkeletonView(self) }

    private final class SkeletonView: LedgerUIFormContentView<LedgerUIDaySkeleton> {
        override func build() {
            let column = LedgerUI.stack([], spacing: 12, alignment: .leading)
            pin(column, NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20))
            for share in [1.0, 0.8, 0.64] {
                let bar = LedgerUIWell(radius: 3)
                column.addArrangedSubview(bar)
                NSLayoutConstraint.activate([bar.widthAnchor.constraint(equalTo: column.widthAnchor, multiplier: share), bar.heightAnchor.constraint(equalToConstant: 12)])
            }
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityLabel = String(localized: "正在读取当天支出")
        }
    }
}

/// What could not be read, and another try.
struct LedgerUIDayError: LedgerUIFormContent {
    var message: String
    var retry: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { ErrorView(self) }

    private final class ErrorView: LedgerUIFormContentView<LedgerUIDayError> {
        private let message = UILabel()

        override func build() {
            message.numberOfLines = 0
            let bar = LedgerUIWell(color: .ledgerThemed(.expense), radius: 0)
            bar.widthAnchor.constraint(equalToConstant: 2).isActive = true
            let again = LedgerUIEntryControl()
            let words = UILabel()
            words.attributedText = NSAttributedString(string: String(localized: "重试"), attributes: [
                .font: LedgerUI.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.ink), .underlineStyle: NSUnderlineStyle.single.rawValue,
            ])
            again.hold(words)
            again.accessibilityLabel = String(localized: "重试")
            again.tap = { [weak self] in self?.content.retry.run(()) }
            let title = LedgerUI.label(String(localized: "读取失败"), font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.ink))
            let column = LedgerUI.stack([title, message], spacing: 4)
            let line = LedgerUI.stack([again, LedgerUI.spacer()], axis: .horizontal)
            column.addArrangedSubview(line)
            pin(LedgerUI.stack([bar, LedgerUI.padded(column, UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0))], axis: .horizontal, spacing: 12),
                NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 0, trailing: 20))
        }

        override func fill() {
            LedgerUI.set(message, content.message, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
        }
    }
}

/// Where to go from the day.
struct LedgerUIDayActions: LedgerUIFormContent {
    struct Action: Equatable {
        var id: String
        var title: String
        var tap: LedgerUIFormAction<Void>
    }

    var actions: [Action]

    func makeContentView() -> any UIView & UIContentView { ActionsView(self) }

    private final class ActionsView: LedgerUIFormContentView<LedgerUIDayActions> {
        private let row = UIStackView()

        override func build() {
            row.spacing = 10
            row.distribution = .fillEqually
            pin(row, NSDirectionalEdgeInsets(top: 14, leading: 20, bottom: 20, trailing: 20))
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            for (index, action) in content.actions.enumerated() {
                let control = LedgerUIEntryControl()
                let title = LedgerUIFitLabel(least: 0.8)
                title.show(action.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
                title.textAlignment = .center
                control.hold(title, NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4), centered: true)
                control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                control.layer.cornerRadius = LedgerRound.small
                control.layer.cornerCurve = .continuous
                control.layer.borderWidth = 1
                control.layer.borderColor = UIColor.ledgerThemed(.edge).resolvedColor(with: traitCollection).cgColor
                control.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIEntryControl, _) in
                    view.layer.borderColor = UIColor.ledgerThemed(.edge).resolvedColor(with: view.traitCollection).cgColor
                }
                control.accessibilityLabel = action.title
                control.accessibilityIdentifier = action.id
                control.tap = { [weak self] in
                    guard let self, content.actions.indices.contains(index) else { return }
                    content.actions[index].tap.run(())
                }
                row.addArrangedSubview(control)
            }
        }
    }
}

/// The way through a day with more rows than are read at once.
struct LedgerUIDayPager: LedgerUIFormContent {
    var page: Int
    var before: Bool
    var after: Bool
    var step: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { PagerView(self) }

    private final class PagerView: LedgerUIFormContentView<LedgerUIDayPager> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let page = LedgerUI.label(String(localized: "第 \(content.page) 页"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
            page.accessibilityIdentifier = "widget-day-page"
            let line = LedgerUI.stack([key(String(localized: "上一页"), content.before, -1), page, key(String(localized: "下一页"), content.after, 1)],
                                      axis: .horizontal, spacing: 8, alignment: .center)
            line.distribution = .equalSpacing
            pin(line, NSDirectionalEdgeInsets(top: 11, leading: 16, bottom: 11, trailing: 16), least: 30)
            let rule = LedgerUIWell(color: .separator, radius: 0)
            rule.translatesAutoresizingMaskIntoConstraints = false
            addSubview(rule)
            NSLayoutConstraint.activate([
                rule.heightAnchor.constraint(equalToConstant: 2 / 3),
                rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
                rule.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
                rule.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        private func key(_ title: String, _ enabled: Bool, _ delta: Int) -> UIView {
            let press = ImportPress()
            let words = LedgerUI.label(title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.ink), lines: 1)
            press.hold(words, NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            press.accessibilityLabel = title
            press.allow(enabled)
            press.tap = { [weak self] in self?.content.step.run(delta) }
            return press
        }
    }
}
#endif
