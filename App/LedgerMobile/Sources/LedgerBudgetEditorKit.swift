#if os(iOS)
import UIKit

// What the sheet of one budget shows, in UIKit: its name and amount, and the
// spending it covers; and the two buttons under 整理预算. The name and amount
// stand on 加一笔预计 too.

/// The name over the amount with its currency, both in the middle, and what
/// the categories usually cost.
struct LedgerUIBudgetAmount: LedgerUIFormContent {
    enum Start { case name, amount }

    /// What tests find its fields by begins with this.
    var prefix = "budget"
    var name: String
    var suggestion: String
    var amount: String
    var valid: Bool
    var currency: String
    /// None where the currency cannot be changed.
    var currencies: [String] = []
    var usual: String?
    /// The field written in as soon as it is on the page.
    var begins: Start?
    var rename: LedgerUIFormAction<String>
    var write: LedgerUIFormAction<String>
    var choose: LedgerUIFormAction<String>?
    var useUsual: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { AmountView(self) }

    private final class AmountView: LedgerUIFormContentView<LedgerUIBudgetAmount>, LedgerUIFormWriting, UITextFieldDelegate {
        private let name = UITextField()
        private let amount = UITextField()
        private let currency = UIButton(type: .custom)
        private let symbol = UILabel()
        private let usual = LedgerUIEntryControl()
        private let words = UILabel()
        private var wide: NSLayoutConstraint!
        private var high: NSLayoutConstraint!
        private var baseline: NSLayoutConstraint!
        private var began = false
        var writing: UIView? { [name, amount].first(where: \.isFirstResponder) }

        override func build() {
            name.delegate = self
            name.returnKeyType = content.currencies.isEmpty ? .next : .done
            name.accessibilityLabel = String(localized: "名称")
            name.accessibilityIdentifier = content.prefix + "-name"
            name.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.rename.run(name.text ?? "")
            }, for: .editingChanged)
            amount.keyboardType = .decimalPad
            amount.placeholder = "0"
            amount.accessibilityLabel = String(localized: "金额")
            amount.accessibilityIdentifier = content.prefix + "-amount"
            amount.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                measure()
                content.write.run(amount.text ?? "")
            }, for: .editingChanged)
            currency.showsMenuAsPrimaryAction = true
            currency.accessibilityIdentifier = content.prefix + "-currency"
            symbol.isUserInteractionEnabled = false
            words.textAlignment = .center
            usual.hold(words, centered: true)
            usual.accessibilityHint = String(localized: "用这个金额")
            usual.accessibilityIdentifier = "budget-usual"
            usual.tap = { [weak self] in self?.content.useUsual?.run(()) }

            let line = UIView()
            for view in [symbol, currency, amount] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                line.addSubview(view)
            }
            symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
            wide = amount.widthAnchor.constraint(equalToConstant: 0)
            wide.priority = .defaultHigh
            // The caret's room is not part of what stands in the middle.
            let middle = amount.centerXAnchor.constraint(equalTo: line.centerXAnchor, constant: Self.caret / 2)
            middle.priority = .defaultHigh
            high = line.heightAnchor.constraint(equalToConstant: 44)
            // An empty field has its baseline elsewhere than its placeholder.
            baseline = symbol.firstBaselineAnchor.constraint(equalTo: line.topAnchor)
            NSLayoutConstraint.activate([
                wide, middle, high, baseline,
                amount.topAnchor.constraint(equalTo: line.topAnchor),
                amount.trailingAnchor.constraint(lessThanOrEqualTo: line.trailingAnchor),
                symbol.trailingAnchor.constraint(equalTo: amount.leadingAnchor, constant: -6),
                symbol.leadingAnchor.constraint(greaterThanOrEqualTo: line.leadingAnchor),
                currency.trailingAnchor.constraint(equalTo: symbol.trailingAnchor),
                currency.centerYAnchor.constraint(equalTo: symbol.centerYAnchor),
                currency.widthAnchor.constraint(greaterThanOrEqualTo: symbol.widthAnchor),
                currency.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
                currency.heightAnchor.constraint(equalToConstant: 44),
                name.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                usual.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            ])
            pin(LedgerUI.stack([name, line, usual], spacing: 2), NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: LedgerSpace.page, trailing: 0))
        }

        private static let caret: CGFloat = 3

        /// As wide as what is written, and the caret after it.
        private func measure() {
            wide.constant = LedgerUI.width(of: amount)
        }

        override func fill() {
            name.font = LedgerUI.font(LedgerType.title, .semibold)
            name.textColor = .ledgerThemed(.ink)
            name.textAlignment = .center
            name.placeholder = content.suggestion
            amount.font = LedgerUI.font(LedgerType.hero, .medium).ledgerMonospacedDigits
            amount.textColor = .ledgerThemed(content.valid ? .ink : .expense)
            LedgerUI.set(symbol, MoneyText.currencySymbol(for: content.currency), font: LedgerUI.font(LedgerType.title, .medium), color: .ledgerThemed(.ink))
            // The currency is 44 high at least, with its text in the middle, on the amount's baseline.
            if let figure = amount.font, let sign = symbol.font {
                let least = content.currencies.isEmpty ? sign.lineHeight : max(44, sign.lineHeight)
                let above = (least - sign.lineHeight) / 2 + sign.ascender
                baseline.constant = max(figure.ascender, above)
                high.constant = baseline.constant + max(least - above, figure.lineHeight - figure.ascender)
                // Without the menu the row is as high as the figure being written.
                if content.currencies.isEmpty { baseline.constant += 2 / 3; high.constant += 2 }
            }
            currency.accessibilityLabel = String(localized: "币种，当前为\(content.currency)")
            currency.menu = UIMenu(title: String(localized: "币种"), options: .singleSelection, children: content.currencies.map { code in
                UIAction(title: code, state: code == content.currency ? .on : .off) { [weak self] _ in self?.content.choose?.run(code) }
            })
            currency.isHidden = content.currencies.isEmpty
            LedgerUI.set(words, content.usual ?? "", font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            words.textAlignment = .center
            usual.accessibilityLabel = content.usual
            usual.isHidden = content.usual == nil
            rebind()
        }

        override func rebind() {
            // Setting the same words would move the caret and end a word half typed.
            for (field, text) in [(name, content.name), (amount, content.amount)] where field.markedTextRange == nil && field.text != text {
                field.text = text
            }
            measure()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let start = content.begins, !began else { return }
            began = true
            DispatchQueue.main.async { [weak self] in (start == .name ? self?.name : self?.amount)?.becomeFirstResponder() }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if textField.returnKeyType == .next { amount.becomeFirstResponder() } else { textField.resignFirstResponder() }
            return true
        }
    }
}

/// The card of what a budget covers: categories in capsules, tags, and the
/// accounts it is paid from.
struct LedgerUIBudgetScope: LedgerUIFormContent {
    enum Pick { case category, tags, payingAccount }

    struct Chip: Equatable {
        var account: String
        var title: String
    }

    var categories: [Chip]
    var tags: String
    var accounts: [Chip]
    var large: Bool
    var removeCategory: LedgerUIFormAction<String>
    var removeAccount: LedgerUIFormAction<String>
    var pick: LedgerUIFormAction<Pick>

    func makeContentView() -> any UIView & UIContentView { ScopeView(self) }

    private final class ScopeView: LedgerUIFormContentView<LedgerUIBudgetScope> {
        private let rows = UIStackView()

        override func build() {
            let card = LedgerAgentCardSurface()
            card.clipsToBounds = true
            rows.axis = .vertical
            rows.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(rows)
            NSLayoutConstraint.activate([
                rows.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                rows.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                rows.topAnchor.constraint(equalTo: card.topAnchor),
                rows.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            ])
            pin(card, .zero)
        }

        override func fill() {
            for old in rows.arrangedSubviews { old.removeFromSuperview() }
            let around = UIEdgeInsets(top: LedgerSpace.medium, left: LedgerSpace.medium, bottom: LedgerSpace.medium, right: LedgerSpace.medium)
            let categories = content.categories.map { chip in
                remover(chip) { [weak self] in self?.content.removeCategory.run(chip.account) }
            } + [adder(String(localized: "加分类"), id: "budget-add-category", .category)]
            rows.addArrangedSubview(LedgerUI.padded(LedgerUIBudgetFlow(categories), around))
            rows.addArrangedSubview(row(String(localized: "标签"), content.tags, id: "budget-tags", .tags))
            guard !content.accounts.isEmpty else {
                rows.addArrangedSubview(row(String(localized: "付款账户"), "", id: "budget-paid-from", .payingAccount))
                return
            }
            let title = LedgerUI.label(String(localized: "付款账户"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            let accounts = content.accounts.map { chip in
                remover(chip) { [weak self] in self?.content.removeAccount.run(chip.account) }
            } + [adder(String(localized: "加账户"), id: "budget-paid-from", .payingAccount)]
            let box = LedgerUI.padded(LedgerUI.stack([title, LedgerUIBudgetFlow(accounts)], spacing: LedgerSpace.small), around)
            let rule = UIView()
            rule.backgroundColor = .ledgerThemed(.rule)
            rule.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(rule)
            NSLayoutConstraint.activate([
                rule.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: LedgerSpace.card),
                rule.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -LedgerSpace.card),
                rule.topAnchor.constraint(equalTo: box.topAnchor),
                rule.heightAnchor.constraint(equalToConstant: 0.5),
            ])
            rows.addArrangedSubview(box)
        }

        private func row(_ title: String, _ value: String, id: String, _ pick: Pick) -> UIView {
            let shown = value.isEmpty ? String(localized: "不限") : value
            let label = LedgerUI.label(shown, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(value.isEmpty ? .secondary : .ink), lines: 1)
            let trailing = LedgerUI.stack([label, LedgerUI.chevron()], axis: .horizontal, spacing: 6, alignment: .center)
            let row = LedgerUIListCardRow(symbol: nil, title: title, large: content.large, trailing: trailing) { [weak self] in
                self?.content.pick.run(pick)
            }
            row.press.accessibilityIdentifier = id
            row.press.accessibilityLabel = LedgerUI.spoken([title, shown])
            return row
        }

        private func remover(_ chip: Chip, tap: @escaping () -> Void) -> UIView {
            let control = LedgerUIBudgetChip(chip.title, symbol: "xmark", tap: tap)
            control.accessibilityLabel = String(localized: "去掉\(chip.title)")
            return control
        }

        private func adder(_ title: String, id: String, _ pick: Pick) -> UIView {
            let control = LedgerUIBudgetChip(title, symbol: "plus") { [weak self] in self?.content.pick.run(pick) }
            control.accessibilityLabel = title
            control.accessibilityIdentifier = id
            return control
        }
    }
}

@MainActor
private final class LedgerUIBudgetChip: LedgerUIEntryControl {
    init(_ title: String, symbol: String, tap: @escaping () -> Void) {
        super.init()
        self.tap = tap
        let label = LedgerUI.label(title, font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.ink), lines: 1)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let words = LedgerUI.stack([label, LedgerUI.symbol(symbol, size: 10, weight: .semibold, color: .ledgerThemed(.ink))],
                                   axis: .horizontal, spacing: 6, alignment: .center)
        let ground = LedgerUIWell(color: LedgerUIPalette.well, radius: nil)
        words.translatesAutoresizingMaskIntoConstraints = false
        ground.addSubview(words)
        hold(ground, centered: true)
        let least = ground.heightAnchor.constraint(equalToConstant: 34)
        least.priority = .defaultLow
        let low = heightAnchor.constraint(equalToConstant: 44)
        low.priority = .defaultLow
        NSLayoutConstraint.activate([
            least, low,
            ground.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            words.leadingAnchor.constraint(equalTo: ground.leadingAnchor, constant: 12),
            words.trailingAnchor.constraint(equalTo: ground.trailingAnchor, constant: -12),
            words.centerYAnchor.constraint(equalTo: ground.centerYAnchor),
            words.topAnchor.constraint(greaterThanOrEqualTo: ground.topAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }
}

/// Views that wrap to the next line.
@MainActor
final class LedgerUIBudgetFlow: UIView {
    private let spacing, gap: CGFloat
    private let pieces: [UIView]
    private let sizes: [CGSize]
    private var height: NSLayoutConstraint!

    init(_ pieces: [UIView], spacing: CGFloat = LedgerSpace.small, gap: CGFloat = 0) {
        self.pieces = pieces
        self.spacing = spacing
        self.gap = gap
        sizes = pieces.map { $0.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize) }
        super.init(frame: .zero)
        for piece in pieces { addSubview(piece) }
        height = heightAnchor.constraint(equalToConstant: sizes.map(\.height).max() ?? 0)
        // The card may still be told another height while the chips move.
        height.priority = .init(999)
        height.isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let width = bounds.width
        let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for (piece, size) in zip(pieces, sizes) {
            let wide = min(ceil(size.width), width)
            if x > 0, x + wide > width { (x, y, line) = (0, y + line + gap, 0) }
            piece.frame = CGRect(x: mirrored ? width - x - wide : x, y: y, width: wide, height: size.height)
            x += wide + spacing
            line = max(line, size.height)
        }
        if height.constant != y + line { height.constant = y + line }
    }
}

/// 先不动 beside the button that merges, under 整理预算.
struct LedgerUIBudgetTidyFoot: LedgerUIFormContent {
    var title: String
    var busy: Bool
    /// Something is chosen to merge.
    var ready: Bool
    var decline: LedgerUIFormAction<Void>
    var save: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { FootView(self) }

    private final class FootView: LedgerUIFormContentView<LedgerUIBudgetTidyFoot> {
        private let row = UIStackView()

        override func build() {
            backgroundColor = .ledgerThemed(.page)
            row.spacing = LedgerSpace.small
            row.distribution = .fillEqually
            pin(row, NSDirectionalEdgeInsets(top: LedgerSpace.small, leading: LedgerSpace.page, bottom: LedgerSpace.small, trailing: LedgerSpace.page))
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            let title = String(localized: "先不动")
            let no = LedgerUIEntryControl()
            let label = LedgerUI.label(title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            label.textAlignment = .center
            no.hold(LedgerUIWell(color: LedgerUIPalette.surface, radius: LedgerRadius.md))
            no.hold(label, centered: true)
            no.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            no.accessibilityLabel = title
            no.accessibilityHint = String(localized: "不再提示合并")
            no.accessibilityIdentifier = "budget-tidy-decline"
            no.isEnabled = !content.busy
            no.alpha = content.busy ? 0.5 : 1
            no.tap = { [weak self] in self?.content.decline.run(()) }
            let yes = LedgerUICardButton(id: "budget-tidy-save", title: content.title, busy: content.busy, enabled: content.ready,
                                         tap: LedgerUIFormAction { [weak self] in self?.content.save.run(()) })
            if !content.ready {
                yes.alpha *= 0.4
                yes.layer.allowsGroupOpacity = false
            }
            row.addArrangedSubview(no)
            row.addArrangedSubview(yes)
        }
    }
}
#endif
