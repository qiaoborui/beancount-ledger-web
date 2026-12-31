#if os(iOS)
import SwiftUI
import UIKit

// 交易详情 in UIKit: what waits to be checked, the transaction on a card with
// the way its money went, its postings, and the line it was read from.

/// Why the transaction still has to be looked at.
struct LedgerUITransactionNotice: LedgerUIFormContent {
    var reasons: String

    func makeContentView() -> any UIView & UIContentView { NoticeView(self) }

    private final class NoticeView: LedgerUIFormContentView<LedgerUITransactionNotice> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let title = String(localized: "待核对交易")
            let words = LedgerUI.stack([ImportPiece.words(title, LedgerType.note, .medium, .expense, lines: 0), ImportPiece.words(content.reasons, lines: 0)], spacing: 2)
            pin(LedgerUI.stack([LedgerUI.symbol("exclamationmark.circle", size: 13, color: .ledgerThemed(.expense)), words],
                               axis: .horizontal, spacing: 8, alignment: .top), .zero)
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityLabel = LedgerUI.spoken([title, content.reasons])
        }
    }
}

// MARK: - The transaction

struct LedgerUITransactionHero: LedgerUIFormContent {
    struct Leg: Equatable {
        var symbol: String
        var name: String
        var account: String
        var figure: LedgerUIFigure
    }

    var category: String
    var date: String
    var kind: String
    var kindToken: LedgerThemeToken
    var figure: LedgerUIFigure
    var title: String
    var subtitle: String
    var sources: [Leg]
    var targets: [Leg]
    var time: String
    var tags: [String]
    /// A leg by its place among the sources, or after them the targets.
    var openLeg: LedgerUIFormAction<Int>
    var openTag: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { HeroView(self) }

    private final class HeroView: LedgerUIFormContentView<LedgerUITransactionHero> {
        private let column = UIStackView()

        override func build() {
            column.axis = .vertical
            let well = LedgerUIWell(radius: LedgerRound.card)
            LedgerUIPins(column, in: well, top: 18, bottom: 16).set(NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            pin(well, .zero)
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            func add(_ view: UIView, after: CGFloat) {
                column.addArrangedSubview(view)
                column.setCustomSpacing(after, after: view)
            }
            add(head(), after: 22)
            add(middle(), after: 16)
            add(rule(), after: 14)
            if !content.sources.isEmpty || !content.targets.isEmpty { add(flow(), after: 14) }
            add(rule(), after: 10)
            add(pair(String(localized: "交易时间"), ImportPiece.words(content.time, LedgerType.note, .medium, .ink, lines: 0)), after: 10)
            if !content.tags.isEmpty { add(pair(String(localized: "交易标签"), tags()), after: 0) }
        }

        private func rule() -> UIView {
            let rule = LedgerUIWell(color: .ledgerThemed(.rule), radius: 0)
            rule.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
            return rule
        }

        private func head() -> UIView {
            let category = ImportPiece.words(content.category, LedgerType.body, .regular, .ink, lines: 0)
            let date = ImportPiece.words(content.date)
            let label = ImportPiece.words(content.kind, LedgerType.note, .medium, content.kindToken)
            let badge = LedgerUIWell(color: .ledgerThemed(content.kindToken).withAlphaComponent(0.12), radius: nil)
            LedgerUIPins(label, in: badge, top: 3, bottom: 3).set(NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
                badge.setContentHuggingPriority(.required, for: axis)
                label.setContentHuggingPriority(.required, for: axis)
                label.setContentCompressionResistancePriority(.required, for: axis)
            }
            let words = LedgerUI.stack([category, date], spacing: 2)
            let held = UIView()
            badge.translatesAutoresizingMaskIntoConstraints = false
            held.addSubview(badge)
            let line = LedgerUI.stack([words, held], axis: .horizontal, spacing: 10)
            // On one baseline with the category.
            let level = label.firstBaselineAnchor.constraint(equalTo: category.firstBaselineAnchor)
            level.priority = .init(999)
            NSLayoutConstraint.activate([
                badge.leadingAnchor.constraint(equalTo: held.leadingAnchor), badge.trailingAnchor.constraint(equalTo: held.trailingAnchor),
                badge.topAnchor.constraint(greaterThanOrEqualTo: held.topAnchor), badge.bottomAnchor.constraint(lessThanOrEqualTo: held.bottomAnchor),
                level,
            ])
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            return line
        }

        private func middle() -> UIView {
            let amount = LedgerUIFitLabel(least: 0.6)
            amount.show(content.figure.text, short: content.figure.short, font: LedgerUI.font(LedgerType.hero, .medium).ledgerMonospacedDigits, color: .ledgerThemed(content.figure.token))
            amount.accessibilityLabel = content.figure.spoken
            var parts: [UILabel] = [amount, ImportPiece.words(content.title, LedgerType.body, .medium, .ink, lines: 0)]
            if !content.subtitle.isEmpty { parts.append(ImportPiece.words(content.subtitle, lines: 0)) }
            for part in parts { part.textAlignment = .center }
            return LedgerUI.stack(parts, spacing: 4)
        }

        // MARK: Where the money went

        private func flow() -> UIView {
            let from = side(String(localized: "来源"), content.sources, first: 0)
            let to = side(String(localized: "去向"), content.targets, first: content.sources.count)
            let arrow = LedgerUI.symbol("arrow.right", size: 11, weight: .semibold, color: .ledgerThemed(.edge))
            let held = LedgerUI.padded(arrow, UIEdgeInsets(top: 37 + 1 / 3, left: 0, bottom: 0, right: 0))
            held.setContentHuggingPriority(.required, for: .horizontal)
            let line = LedgerUI.stack([from, held, to], axis: .horizontal, spacing: 12, alignment: .top)
            from.widthAnchor.constraint(equalTo: to.widthAnchor).isActive = true
            let column = LedgerUI.stack([ImportPiece.words(String(localized: "资金流向"), LedgerType.note, .medium, .meta), line], spacing: 10)
            column.accessibilityIdentifier = "transaction-money-flow"
            return column
        }

        private func side(_ title: String, _ legs: [Leg], first: Int) -> UIView {
            var parts: [UIView] = [ImportPiece.words(title)]
            for (index, leg) in legs.enumerated() { parts.append(press(leg, first + index)) }
            if legs.isEmpty { parts.append(ImportPiece.words(String(localized: "无对应分录"), lines: 0)) }
            return LedgerUI.stack(parts, spacing: 10)
        }

        private func press(_ leg: Leg, _ index: Int) -> UIView {
            let ring = Ring(leg.symbol)
            let name = ImportPiece.words(leg.name, LedgerType.body, .medium, .ink)
            let account = LedgerUI.label(leg.account, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
            let amount = LedgerUIFitLabel(least: 0.8)
            amount.show(leg.figure.text, short: leg.figure.short, font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits, color: .ledgerThemed(.ink))
            for label in [name, account] {
                label.lineBreakMode = .byTruncatingMiddle
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let press = ImportPress()
            press.hold(LedgerUI.stack([LedgerUI.stack([ring, LedgerUI.spacer()], axis: .horizontal), name, account, amount], spacing: 4))
            press.words = [name, account, amount]
            press.accessibilityLabel = LedgerUI.spoken([leg.name, leg.account, leg.figure.spoken])
            press.accessibilityHint = String(localized: "查看账户全称与金额")
            press.tap = { [weak self] in self?.content.openLeg.run(index) }
            return press
        }

        // MARK: The rest

        private func pair(_ name: String, _ value: UIView) -> UIView {
            let title = ImportPiece.words(name)
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            return LedgerUI.stack([title, LedgerUI.spacer(), value], axis: .horizontal, spacing: 8, alignment: .center)
        }

        private func tags() -> UIView {
            // Side by side they do not fit there, so each breaks over lines.
            let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory && content.tags.count > 1
            let row = LedgerUI.stack(content.tags.map { tag in
                let words = ImportPiece.words("#\(tag)", LedgerType.note, .regular, .ink, lines: large ? 0 : 1)
                if large { words.lineBreakMode = .byCharWrapping }
                let line = LedgerUIWell(color: .ledgerThemed(.ruleStrong), radius: 0)
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                let control = LedgerUIEntryControl(shrinks: true)
                control.hold(LedgerUI.stack([words, line]))
                control.accessibilityLabel = "#\(tag)"
                control.tap = { [weak self] in self?.content.openTag.run(tag) }
                return control
            }, axis: .horizontal, spacing: 10)
            if large { row.distribution = .fillEqually }
            return row
        }
    }

    /// A symbol in a thin circle.
    private final class Ring: UIView {
        private let edge = UIView()

        init(_ symbol: String) {
            super.init(frame: .zero)
            let image = LedgerUI.symbol(symbol, size: 15, color: .ledgerThemed(.ink))
            image.translatesAutoresizingMaskIntoConstraints = false
            addSubview(image)
            NSLayoutConstraint.activate([
                widthAnchor.constraint(equalToConstant: 28), heightAnchor.constraint(equalToConstant: 28),
                image.centerXAnchor.constraint(equalTo: centerXAnchor), image.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            // Half of the line lies outside.
            edge.isUserInteractionEnabled = false
            edge.layer.cornerRadius = 14.5
            edge.layer.borderWidth = 1
            LedgerUIPins(edge, in: self).set(NSDirectionalEdgeInsets(top: -0.5, leading: -0.5, bottom: -0.5, trailing: -0.5))
            paint()
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Ring, _) in view.paint() }
        }

        required init?(coder: NSCoder) { nil }

        private func paint() { edge.layer.borderColor = UIColor.ledgerThemed(.edge).resolvedColor(with: traitCollection).cgColor }
    }
}

// MARK: - Its postings

/// The double entry, line by line; each opens its account.
struct LedgerUITransactionPostings: LedgerUIFormContent {
    struct Line: Equatable {
        var name: String
        var account: String
        var figure: LedgerUIFigure
    }

    var lines: [Line]
    var open: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { PostingsView(self) }

    private final class PostingsView: LedgerUIFormContentView<LedgerUITransactionPostings> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let tick = LedgerUI.symbol("checkmark", size: 10, weight: .bold, color: .ledgerThemed(.income))
            let even = LedgerUI.stack([LedgerUI.spacer(), tick, ImportPiece.words(String(localized: "借贷平衡"), LedgerType.note, .regular, .income)],
                                      axis: .horizontal, spacing: 4, alignment: .center)
            let rows = LedgerUI.stack(content.lines.enumerated().map { row($1, $0) })
            let column = LedgerUI.stack([LedgerUISectionLabel(String(localized: "复式分录")), even, rows])
            column.setCustomSpacing(4, after: even)
            pin(column, .zero)
        }

        private func row(_ line: Line, _ index: Int) -> UIView {
            let name = ImportPiece.words(line.name, LedgerType.body, .regular, .ink)
            name.lineBreakMode = .byTruncatingMiddle
            let account = LedgerUI.label(line.account, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
            for label in [name, account] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            let amount = LedgerUIFitLabel(least: 0.65)
            amount.show(line.figure.text, short: line.figure.short, font: LedgerUI.font(LedgerType.body).ledgerMonospacedDigits, color: .ledgerThemed(.ink))
            amount.textAlignment = .right
            amount.setContentHuggingPriority(.required, for: .horizontal)
            amount.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            let words = LedgerUI.stack([name, account], spacing: 2)
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let press = Row()
            let arrow = LedgerUI.chevron()
            let all = LedgerUI.stack([words, amount, arrow], axis: .horizontal, spacing: 12, alignment: .center)
            all.setCustomSpacing(32, after: words)
            press.hold(all, centered: true)
            // Half of what the gaps and the arrow leave.
            amount.widthAnchor.constraint(lessThanOrEqualTo: all.widthAnchor, multiplier: 0.5, constant: -(44 + arrow.intrinsicContentSize.width) / 2).isActive = true
            press.words = [name, account, amount]
            press.accessibilityLabel = LedgerUI.spoken([line.name, line.account, line.figure.spoken])
            press.tap = { [weak self] in self?.content.open.run(index) }
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            let rule = LedgerUIWell(color: .ledgerThemed(.rule), radius: 0)
            let box = UIView()
            LedgerUIPins(press, in: box).set(.zero)
            rule.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(rule)
            NSLayoutConstraint.activate([
                rule.heightAnchor.constraint(equalToConstant: 0.5),
                rule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                rule.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                rule.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            ])
            return box
        }
    }

    /// Shrinks under the finger; tests still find its words.
    private final class Row: LedgerUIEntryControl {
        var words: [UILabel] = []

        init() { super.init(shrinks: true) }

        required init?(coder: NSCoder) { nil }

        override var automationElements: [Any]? {
            get { words }
            set { super.automationElements = newValue }
        }
    }
}

// MARK: - Its source

/// The file and line it was read from, folded away.
struct LedgerUITransactionSource: LedgerUIFormContent {
    struct Tool: Equatable {
        var title: String
        var tap: LedgerUIFormAction<Void>
    }

    var place: String
    var hash: String?
    var tools: [Tool]
    var open: Bool
    var toggle: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { SourceView(self) }

    private final class SourceView: LedgerUIFormContentView<LedgerUITransactionSource> {
        private let head = LedgerUIEntryControl()
        private let arrow = UIImageView()
        private let place = LedgerAgentRowText()
        private let print = UILabel()
        private let tools = LedgerUI.stack([], axis: .horizontal, spacing: 8)
        private lazy var body = LedgerUI.stack([place, print, tools], spacing: 4)

        override func build() {
            let title = ImportPiece.words(String(localized: "账本源码来源"), LedgerType.note, .regular, .secondary, lines: 0)
            title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            arrow.image = LedgerAgentRowType.symbol("chevron.right", size: LedgerUI.font(LedgerType.body).pointSize, weight: .semibold)
            arrow.tintColor = .ledgerThemed(.fill)
            arrow.setContentHuggingPriority(.required, for: .horizontal)
            head.hold(LedgerUI.stack([title, arrow], axis: .horizontal, spacing: 8, alignment: .center),
                      NSDirectionalEdgeInsets(top: 2 + 2 / 3, leading: 0, bottom: 2 + 2 / 3, trailing: 0))
            head.accessibilityLabel = String(localized: "账本源码来源")
            head.tap = { [weak self] in self?.content.toggle.run(()) }
            tools.distribution = .fillEqually
            body.setCustomSpacing(8, after: print)
            let column = LedgerUI.stack([head, body], spacing: 8)
            let well = LedgerUIWell(radius: LedgerRound.card)
            LedgerUIPins(column, in: well, top: 14, bottom: 14).set(NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            pin(well, .zero)
        }

        override func fill() {
            place.attributedText = NSAttributedString(string: content.place, attributes: [
                .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.secondary),
            ])
            print.isHidden = content.hash == nil
            LedgerUI.set(print, content.hash.map { String(localized: "哈希指纹 \($0)") } ?? "", font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
            for old in tools.arrangedSubviews { old.removeFromSuperview() }
            for (index, tool) in content.tools.enumerated() {
                tools.addArrangedSubview(LedgerUIFormCapsule(.init(id: "transaction-source-tool-\(index)", title: tool.title, variant: .quiet, tap: LedgerUIFormAction { _ in })) { [weak self] _ in
                    guard let self, content.tools.indices.contains(index) else { return }
                    content.tools[index].tap.run(())
                })
            }
            tools.isHidden = content.tools.isEmpty
            body.isHidden = !content.open
            head.accessibilityValue = content.open ? String(localized: "已展开") : String(localized: "已收起")
            let turned = content.open ? CGAffineTransform(rotationAngle: effectiveUserInterfaceLayoutDirection == .rightToLeft ? -.pi / 2 : .pi / 2) : .identity
            UIView.animate(withDuration: window == nil || UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) { self.arrow.transform = turned }
        }
    }
}
#endif
