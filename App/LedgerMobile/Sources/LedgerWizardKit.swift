#if os(iOS)
import SwiftUI
import UIKit

// What the pages of 开账向导 draw: a currency to choose, accounts and
// categories to tick, the sums, and a look at the file that is written.

/// `BalancedSectionLabel` among a page's parts.
struct LedgerUIWizardLabel: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { LabelView(self) }

    private final class LabelView: LedgerUIFormContentView<LedgerUIWizardLabel> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            pin(LedgerUISectionLabel(content.text), .zero)
        }
    }
}

/// `OnboardingCheckbox`: a tick in a square.
@MainActor
private final class WizardBox: UIView {
    private let square = UIView()
    private let tick = LedgerUI.symbol("checkmark", size: 11, weight: .semibold, color: .ledgerThemed(.onFill))
    private var on = false

    init() {
        super.init(frame: .zero)
        square.layer.cornerRadius = 2.5
        square.layer.cornerCurve = .continuous
        square.layer.borderWidth = 1
        isUserInteractionEnabled = false
        for view in [square, tick] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 20),
            heightAnchor.constraint(equalToConstant: 20),
            // Its line is drawn half outside.
            square.widthAnchor.constraint(equalTo: widthAnchor, constant: 1),
            square.heightAnchor.constraint(equalTo: heightAnchor, constant: 1),
            square.centerXAnchor.constraint(equalTo: centerXAnchor),
            square.centerYAnchor.constraint(equalTo: centerYAnchor),
            tick.centerXAnchor.constraint(equalTo: centerXAnchor),
            tick.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: WizardBox, _) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    func set(_ on: Bool) {
        self.on = on
        paint()
    }

    private func paint() {
        tick.isHidden = !on
        square.backgroundColor = on ? .ledgerThemed(.fill) : .clear
        square.layer.borderColor = UIColor.ledgerThemed(on ? .ink : .edge).resolvedColor(with: traitCollection).cgColor
    }
}

/// Alone takes the touches of a row that has more in it, a finger wide.
@MainActor
private final class WizardCheck: LedgerUIEntryControl {
    let box = WizardBox()

    init() {
        super.init()
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.topAnchor.constraint(equalTo: topAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: -12, dy: -12).contains(point) }

    func set(_ on: Bool, name: String, id: String) {
        box.set(on)
        accessibilityIdentifier = id
        accessibilityLabel = name
        accessibilityTraits = on ? [.button, .selected] : .button
    }
}

// MARK: - The currency

/// Names over their codes, one of which has the tick.
struct LedgerUIWizardChoices: LedgerUIFormContent {
    struct Line: Equatable {
        var id: String
        var title: String
        var code: String
    }

    var lines: [Line]
    var chosen: Int?
    var choose: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { ChoicesView(self) }

    private final class ChoicesView: LedgerUIFormContentView<LedgerUIWizardChoices> {
        private let column = UIStackView()

        override func build() {
            column.axis = .vertical
            pin(column, .zero)
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            for (index, line) in content.lines.enumerated() {
                let title = LedgerUI.label(line.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
                let code = LedgerUI.label(line.code, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
                let tick = LedgerUI.symbol("checkmark", size: 14, weight: .semibold, color: .ledgerThemed(.ink))
                tick.isHidden = index != content.chosen
                tick.setContentHuggingPriority(.required, for: .horizontal)
                let row = LedgerUI.stack([LedgerUI.stack([title, code], spacing: 2), LedgerUI.spacer(), tick], axis: .horizontal, spacing: 12, alignment: .center)
                let press = ImportPress()
                press.hold(row, .zero, centered: true)
                press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                press.words = [title, code]
                press.tap = { [weak self] in self?.content.choose.run(index) }
                press.accessibilityIdentifier = line.id
                press.accessibilityLabel = LedgerUI.spoken([line.title, line.code])
                press.accessibilityTraits = index == content.chosen ? [.button, .selected] : .button
                LedgerUIFormLine.under(press, in: press)
                column.addArrangedSubview(press)
            }
        }
    }
}

// MARK: - Accounts

/// The heading of a group of accounts: how many of them are ticked, and more to choose from.
struct LedgerUIWizardHead: LedgerUIFormContent {
    var title: String
    var count: String
    /// The identifier of 更多…, where there is more.
    var more: String?
    var open: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { HeadView(self) }

    private final class HeadView: LedgerUIFormContentView<LedgerUIWizardHead> {
        private let title = UILabel()
        private let count = UILabel()
        private let press = ImportPress()
        private let more = UILabel()

        override func build() {
            title.numberOfLines = 0
            title.accessibilityTraits = .header
            for view in [count, press] as [UIView] {
                view.setContentHuggingPriority(.required, for: .horizontal)
                view.setContentCompressionResistancePriority(.required, for: .horizontal)
            }
            more.setContentCompressionResistancePriority(.required, for: .horizontal)
            press.hold(more)
            press.words = [more]
            press.tap = { [weak self] in self?.content.open.run(()) }
            let row = LedgerUI.stack([title, LedgerUI.spacer(), count, press], axis: .horizontal, spacing: 10, alignment: .firstBaseline)
            row.translatesAutoresizingMaskIntoConstraints = false
            let box = UIView()
            box.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                row.bottomAnchor.constraint(equalTo: box.bottomAnchor),
                row.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
            ])
            pin(box, .zero, least: 28)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.meta), tracking: 0.375)
            LedgerUI.set(count, content.count, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(more, String(localized: "更多…"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
            press.isHidden = content.more == nil
            press.accessibilityIdentifier = content.more
            press.accessibilityLabel = more.text
        }
    }
}

/// An account to tick, and what is in it to begin with.
struct LedgerUIWizardAccount: LedgerUIFormContent {
    var id: String
    var name: String
    var account: String
    var on: Bool
    var symbol: String
    var prompt: String
    var balance: String
    var toggle: LedgerUIFormAction<Void>
    var write: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { AccountView(self) }

    private final class AccountView: LedgerUIFormContentView<LedgerUIWizardAccount>, LedgerUIFormWriting {
        private let check = WizardCheck()
        private let name = UILabel()
        private let account = UILabel()
        private let symbol = UILabel()
        private let field = UITextField()
        private let dash = UILabel()
        private var entry: UIStackView!
        var writing: UIView? { field.isFirstResponder ? field : nil }

        override func build() {
            for label in [name, account] { label.numberOfLines = 0 }
            check.tap = { [weak self] in self?.content.toggle.run(()) }
            LedgerUIFormField.Kind.amount.dress(field)
            field.textAlignment = .right
            field.inputAccessoryView = LedgerUI.keyboardBar(for: field)
            field.widthAnchor.constraint(equalToConstant: 76).isActive = true
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.write.run(field.text ?? "")
            }, for: .editingChanged)
            entry = LedgerUI.stack([symbol, field], axis: .horizontal, spacing: 2, alignment: .center)
            for view in [entry, dash] as [UIView] {
                view.setContentHuggingPriority(.required, for: .horizontal)
                view.setContentCompressionResistancePriority(.required, for: .horizontal)
            }
            let words = LedgerUI.stack([name, account], spacing: 1)
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            symbol.setContentHuggingPriority(.required, for: .horizontal)
            let row = LedgerUI.stack([check, words, entry, dash], axis: .horizontal, spacing: 12, alignment: .center)
            // An open space of eight points at least comes between, with twelve on either side.
            row.setCustomSpacing(32, after: words)
            let box = LedgerUI.padded(row, UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0))
            pin(box, .zero)
            LedgerUIFormLine.under(box, in: self)
        }

        override func fill() {
            check.set(content.on, name: content.name, id: "wizard-account-\(content.id)")
            LedgerUI.set(name, content.name, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(content.on ? .ink : .meta))
            LedgerUI.set(account, content.account, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(symbol, content.symbol, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            LedgerUI.set(dash, "—", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            if !content.on { field.resignFirstResponder() }
            entry.isHidden = !content.on
            dash.isHidden = content.on
            field.font = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
            field.textColor = .label
            field.placeholder = content.prompt
            field.accessibilityIdentifier = "wizard-balance-\(content.id)"
            field.accessibilityLabel = LedgerUI.spoken([content.name, content.prompt])
            rebind()
        }

        /// Setting the same words would move the caret.
        override func rebind() {
            if field.markedTextRange == nil, field.text != content.balance { field.text = content.balance }
        }
    }
}

// MARK: - Categories

/// Two halves of a line, each a capsule in the middle (`BalancedMark`).
struct LedgerUIWizardTabs: LedgerUIFormContent {
    struct Tab: Equatable {
        var id: String
        var title: String
    }

    var tabs: [Tab]
    var chosen: Int
    var choose: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { TabsView(self) }

    private final class TabsView: LedgerUIFormContentView<LedgerUIWizardTabs> {
        private let row = UIStackView()

        override func build() {
            row.distribution = .fillEqually
            pin(row, .zero, least: 44)
            LedgerUIFormLine.under(row, in: self)
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            for (index, tab) in content.tabs.enumerated() {
                let on = index == content.chosen
                let title = LedgerUI.label(tab.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(on ? .onMark : .secondary), lines: 1)
                let mark = LedgerUIWell(color: .ledgerThemed(on ? .mark : .sunken), radius: nil)
                let press = ImportPress()
                mark.isUserInteractionEnabled = false
                for view in [title, mark] as [UIView] { view.translatesAutoresizingMaskIntoConstraints = false }
                mark.addSubview(title)
                press.addSubview(mark)
                NSLayoutConstraint.activate([
                    title.leadingAnchor.constraint(equalTo: mark.leadingAnchor, constant: 13),
                    title.trailingAnchor.constraint(equalTo: mark.trailingAnchor, constant: -13),
                    title.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
                    title.topAnchor.constraint(greaterThanOrEqualTo: mark.topAnchor),
                    mark.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
                    mark.centerXAnchor.constraint(equalTo: press.centerXAnchor),
                    mark.centerYAnchor.constraint(equalTo: press.centerYAnchor),
                    mark.leadingAnchor.constraint(greaterThanOrEqualTo: press.leadingAnchor),
                    mark.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor),
                ])
                press.words = [title]
                press.tap = { [weak self] in self?.content.choose.run(index) }
                press.accessibilityIdentifier = tab.id
                press.accessibilityLabel = tab.title
                press.accessibilityTraits = on ? [.button, .selected] : .button
                row.addArrangedSubview(press)
            }
        }
    }
}

/// Words that are buttons, one after another.
struct LedgerUIWizardLinks: LedgerUIFormContent {
    struct Link: Equatable {
        var id: String
        var title: String
        var tap: LedgerUIFormAction<Void>
    }

    var links: [Link]
    var size = LedgerType.note
    var token = LedgerThemeToken.secondary
    var least: CGFloat = 0

    func makeContentView() -> any UIView & UIContentView { LinksView(self) }

    private final class LinksView: LedgerUIFormContentView<LedgerUIWizardLinks> {
        private let row = UIStackView()

        override func build() {
            row.spacing = 14
            let box = UIView()
            row.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                row.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor),
                row.topAnchor.constraint(equalTo: box.topAnchor),
                row.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            ])
            pin(box, .zero, least: content.least)
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            for (index, link) in content.links.enumerated() {
                let title = LedgerUI.label(link.title, font: LedgerUI.font(content.size), color: .ledgerThemed(content.token))
                let press = ImportPress()
                press.hold(title, .zero, centered: true)
                press.words = [title]
                press.tap = { [weak self] in
                    guard let self, content.links.indices.contains(index) else { return }
                    content.links[index].tap.run(())
                }
                press.accessibilityIdentifier = link.id
                press.accessibilityLabel = link.title
                row.addArrangedSubview(press)
            }
        }
    }
}

/// A category to tick, with its account and what it holds.
struct LedgerUIWizardCategory: LedgerUIFormContent {
    var id: String
    var name: String
    var account: String
    var detail: String
    var on: Bool
    var toggle: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { CategoryView(self) }

    private final class CategoryView: LedgerUIFormContentView<LedgerUIWizardCategory> {
        private let check = WizardCheck()
        private let name = UILabel()
        private let account = UILabel()
        private let detail = UILabel()

        override func build() {
            for label in [name, account] { label.numberOfLines = 0 }
            detail.numberOfLines = 1
            check.tap = { [weak self] in self?.content.toggle.run(()) }
            let head = LedgerUI.stack([name, LedgerUI.spacer(), account], axis: .horizontal, spacing: 8, alignment: .center)
            let box = LedgerUI.padded(LedgerUI.stack([
                LedgerUI.padded(check, UIEdgeInsets(top: 2, left: 0, bottom: 0, right: 0)), LedgerUI.stack([head, detail], spacing: 2),
            ], axis: .horizontal, spacing: 12, alignment: .top), UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0))
            pin(box, .zero)
            LedgerUIFormLine.under(box, in: self)
        }

        override func fill() {
            check.set(content.on, name: content.name, id: "wizard-category-\(content.id)")
            LedgerUI.set(name, content.name, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            LedgerUI.set(account, content.account, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
            detail.isHidden = content.detail.isEmpty
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            // The words' own style would cut the line without a mark.
            detail.lineBreakMode = .byTruncatingTail
        }
    }
}

// MARK: - The sums

/// `balancedBand(lead:)` with what there is, what is owed, and the rest over a double rule.
struct LedgerUIWizardSums: LedgerUIFormContent {
    struct Line: Equatable {
        var label: String
        var minorUnits: Int
        var token = LedgerThemeToken.ink
    }

    var lines: [Line]
    var total: Line
    var currency: String
    var visible: Bool

    func makeContentView() -> any UIView & UIContentView { SumsView(self) }

    private final class SumsView: LedgerUIFormContentView<LedgerUIWizardSums> {
        private let column = UIStackView()

        override func build() {
            column.axis = .vertical
            let well = LedgerUIWell(radius: LedgerRound.card)
            LedgerUIPins(column, in: well, top: 18, bottom: 16).set(NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            pin(well, .zero)
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            for line in content.lines { column.addArrangedSubview(LedgerUI.padded(pair(line, total: false), UIEdgeInsets(top: 3, left: 0, bottom: 3, right: 0))) }
            let rule = UIView()
            rule.backgroundColor = .ledgerThemed(.rule)
            rule.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
            if let last = column.arrangedSubviews.last { column.setCustomSpacing(6, after: last) }
            column.addArrangedSubview(rule)
            column.setCustomSpacing(10, after: rule)
            let total = pair(content.total, total: true)
            column.addArrangedSubview(total)
            // Two lines a point apart, in the five points under the total.
            let lines = (0..<2).map { _ in
                let line = UIView()
                line.backgroundColor = .ledgerThemed(.ink)
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                return line
            }
            column.setCustomSpacing(2, after: total)
            column.addArrangedSubview(LedgerUI.stack(lines, spacing: 1))
        }

        private func pair(_ line: Line, total: Bool) -> UIView {
            let label = LedgerUI.label(line.label, font: LedgerUI.font(LedgerType.body, total ? .medium : .regular),
                                       color: .ledgerThemed(total ? .ink : .secondary))
            let size = total ? LedgerType.title : LedgerType.body
            let value = UILabel()
            value.numberOfLines = 0
            value.textAlignment = .right
            value.attributedText = LedgerUI.total(line.minorUnits, content.currency, size: size, currencyScale: total ? 0.62 : 0.78,
                                                  token: line.token, amountsVisible: content.visible)
            if !content.visible { value.accessibilityLabel = String(localized: "金额已隐藏") }
            value.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            return LedgerUI.stack([label, LedgerUI.spacer(), value], axis: .horizontal, spacing: 12, alignment: .firstBaseline)
        }
    }
}

/// Lines of a file on a band, as wide as they are.
struct LedgerUIWizardCode: LedgerUIFormContent {
    var text: String

    func makeContentView() -> any UIView & UIContentView { CodeView(self) }

    private final class CodeView: LedgerUIFormContentView<LedgerUIWizardCode> {
        private let words = UILabel()

        override func build() {
            words.numberOfLines = 0
            let scroll = UIScrollView()
            scroll.showsHorizontalScrollIndicator = false
            let well = LedgerUIWell(radius: LedgerRound.card)
            for view in [words, scroll] as [UIView] { view.translatesAutoresizingMaskIntoConstraints = false }
            scroll.addSubview(words)
            well.addSubview(scroll)
            NSLayoutConstraint.activate([
                words.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                words.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                words.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                words.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                words.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
                scroll.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 16),
                scroll.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -16),
                scroll.topAnchor.constraint(equalTo: well.topAnchor, constant: 14),
                scroll.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -14),
            ])
            pin(well, .zero)
        }

        override func fill() {
            LedgerUI.set(words, content.text, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.secondary), lineSpacing: 5)
            words.lineBreakMode = .byClipping
        }
    }
}
#endif
