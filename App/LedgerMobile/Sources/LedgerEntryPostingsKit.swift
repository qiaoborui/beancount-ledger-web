#if os(iOS)
import UIKit

// The pieces 分录 is written with, in UIKit: a title bar, the wells of
// details, postings and metadata, and the lines that add to them.

/// A page's name between the cross and the way back to the keypad.
struct LedgerUIEntryTitleBar: LedgerUIFormContent {
    var title: String
    var close: LedgerUIFormAction<Void>
    /// nil when the keypad page cannot hold the entry.
    var keypad: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { TitleBarView(self) }

    private final class TitleBarView: LedgerUIFormContentView<LedgerUIEntryTitleBar> {
        private let close = LedgerUIRoundButton("xmark", id: "transaction-edit-cancel", spoken: String(localized: "取消"))
        private let keypad = LedgerUIRoundButton("circle.grid.3x3", id: "manual-entry-keypad", spoken: String(localized: "回到键盘记账"))
        private let title = UILabel()

        override func build() {
            title.numberOfLines = 1
            title.accessibilityTraits = .header
            close.addAction(UIAction { [weak self] _ in self?.content.close.run(()) }, for: .touchUpInside)
            keypad.addAction(UIAction { [weak self] _ in self?.content.keypad?.run(()) }, for: .touchUpInside)
            let whole = UIView()
            for view in [close, title, keypad] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                whole.addSubview(view)
            }
            pin(whole, NSDirectionalEdgeInsets(top: 14, leading: LedgerSpace.page, bottom: 6, trailing: LedgerSpace.page))
            NSLayoutConstraint.activate([
                close.leadingAnchor.constraint(equalTo: whole.leadingAnchor),
                close.topAnchor.constraint(equalTo: whole.topAnchor),
                close.bottomAnchor.constraint(equalTo: whole.bottomAnchor),
                keypad.trailingAnchor.constraint(equalTo: whole.trailingAnchor),
                keypad.centerYAnchor.constraint(equalTo: whole.centerYAnchor),
                title.centerXAnchor.constraint(equalTo: whole.centerXAnchor),
                title.centerYAnchor.constraint(equalTo: whole.centerYAnchor),
                title.leadingAnchor.constraint(greaterThanOrEqualTo: close.trailingAnchor, constant: LedgerSpace.small),
            ])
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            rebind()
        }

        override func rebind() { keypad.isHidden = content.keypad == nil }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.title == rhs.title && (lhs.keypad == nil) == (rhs.keypad == nil) }
}

/// A part's name, and at its end how it stands.
struct LedgerUIEntryHeading: LedgerUIFormContent {
    var title: String
    var aside: String?
    var token = LedgerThemeToken.meta

    func makeContentView() -> any UIView & UIContentView { HeadingView(self) }

    private final class HeadingView: LedgerUIFormContentView<LedgerUIEntryHeading> {
        private let title = UILabel()
        private let aside = UILabel()
        private let row = UIStackView()

        override func build() {
            title.accessibilityTraits = .header
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.spacing = LedgerSpace.small
            for view in [title, LedgerUI.spacer(), aside] { row.addArrangedSubview(view) }
            pin(row,
                NSDirectionalEdgeInsets(top: 22, leading: LedgerSpace.page + 4, bottom: 10, trailing: LedgerSpace.page + 4))
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(aside, content.aside ?? "", font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(content.token))
            aside.isHidden = content.aside == nil
            // Against a bare spacer a baseline would add height.
            row.alignment = content.aside == nil ? .center : .firstBaseline
        }
    }
}

/// 添加分录, 添加字段.
struct LedgerUIEntryAdd: LedgerUIFormContent {
    var id: String
    var title: String
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { AddView(self) }

    private final class AddView: LedgerUIFormContentView<LedgerUIEntryAdd> {
        private let press = LedgerUIEntryControl()
        private let label = UILabel()

        override func build() {
            let plus = LedgerUI.symbol("plus", size: LedgerType.body, color: .ledgerThemed(.secondary))
            // Grows with the words beside it.
            plus.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(font: LedgerUI.font(LedgerType.body)))
            press.hold(LedgerUI.stack([plus, label], axis: .horizontal, spacing: 8, alignment: .center),
                       NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4), centered: true)
            press.translatesAutoresizingMaskIntoConstraints = false
            addSubview(press)
            NSLayoutConstraint.activate([
                press.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LedgerSpace.page),
                press.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -LedgerSpace.page),
                press.topAnchor.constraint(equalTo: topAnchor),
                press.bottomAnchor.constraint(equalTo: bottomAnchor),
                press.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            ])
            press.tap = { [weak self] in
                LedgerFeedback.light()
                self?.content.tap.run(())
            }
        }

        override func fill() {
            LedgerUI.set(label, content.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.secondary))
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = content.title
        }
    }
}

// MARK: - Fields

/// A field in a well, which says what it holds as it is typed.
@MainActor
private final class WellField: UITextField, UITextFieldDelegate {
    var wrote: ((String) -> Void)?

    init(end: Bool = false) {
        super.init(frame: .zero)
        // The system's caret, not the page's ink.
        tintColor = .systemBlue
        autocorrectionType = .no
        autocapitalizationType = .none
        textAlignment = end ? .right : .natural
        delegate = self
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        addAction(UIAction { [weak self] _ in self?.wrote?(self?.text ?? "") }, for: .editingChanged)
    }

    required init?(coder: NSCoder) { nil }

    /// Setting the same words would move the caret and end a word half typed.
    func hold(_ words: String) {
        if markedTextRange == nil, text != words { text = words }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        resignFirstResponder()
        return true
    }
}

@MainActor
private enum Well {
    /// Rows on a card between the page's margins.
    static func card(_ rows: UIStackView, in view: UIView, top: CGFloat = 0, insets: UIEdgeInsets = .zero) {
        let card = LedgerAgentCardSurface()
        rows.axis = .vertical
        for (inner, outer) in [(rows as UIView, card as UIView), (card, view)] {
            inner.translatesAutoresizingMaskIntoConstraints = false
            outer.addSubview(inner)
        }
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: insets.left),
            rows.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -insets.right),
            rows.topAnchor.constraint(equalTo: card.topAnchor, constant: insets.top),
            rows.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -insets.bottom),
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: LedgerSpace.page),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -LedgerSpace.page),
            card.topAnchor.constraint(equalTo: view.topAnchor, constant: top),
            card.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}

// MARK: - Details

/// 商户, 说明, 日期, 标签: the first ones are written, the others open a sheet.
struct LedgerUIEntryDetails: LedgerUIFormContent {
    struct Row: Equatable {
        var id: String
        var title: String
        var value: String
        var writes = false
    }

    /// Which rows there are does not change.
    var rows: [Row]
    var write: LedgerUIFormAction<(String, String)>
    var open: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { DetailsView(self) }

    private final class DetailsView: LedgerUIFormContentView<LedgerUIEntryDetails> {
        private var titles: [UILabel] = []
        private var fields: [String: WellField] = [:]
        private var values: [String: (press: LedgerUIEntryControl, label: UILabel)] = [:]

        override func build() {
            let stack = UIStackView()
            for (index, row) in content.rows.enumerated() {
                if index > 0 { stack.addArrangedSubview(rule()) }
                let title = UILabel()
                title.setContentCompressionResistancePriority(.required, for: .horizontal)
                title.setContentHuggingPriority(.required, for: .horizontal)
                titles.append(title)
                stack.addArrangedSubview(row.writes ? field(row, title) : button(row, title))
            }
            Well.card(stack, in: self, top: LedgerSpace.medium)
        }

        private func field(_ row: Row, _ title: UILabel) -> UIView {
            title.isAccessibilityElement = false
            let field = WellField(end: true)
            field.accessibilityIdentifier = row.id
            field.accessibilityLabel = row.title
            field.placeholder = String(localized: "选填")
            field.wrote = { [weak self] in self?.content.write.run((row.id, $0)) }
            fields[row.id] = field
            let line = LedgerUI.stack([title, field], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            field.heightAnchor.constraint(equalTo: line.heightAnchor).isActive = true
            let box = LedgerUI.padded(line, UIEdgeInsets(top: 0, left: LedgerSpace.card, bottom: 0, right: LedgerSpace.card))
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
            return box
        }

        private func button(_ row: Row, _ title: UILabel) -> UIView {
            let press = LedgerUIEntryControl()
            let value = UILabel()
            value.numberOfLines = 1
            value.textAlignment = .right
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            press.hold(LedgerUI.stack([title, value], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center),
                       NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card), centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
            press.accessibilityIdentifier = row.id
            press.tap = { [weak self] in self?.content.open.run(row.id) }
            values[row.id] = (press, value)
            return press
        }

        private func rule() -> UIView {
            let line = UIView()
            line.backgroundColor = .ledgerThemed(.rule)
            line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
            return LedgerUI.padded(line, UIEdgeInsets(top: 0, left: LedgerSpace.card, bottom: 0, right: LedgerSpace.card))
        }

        override func fill() {
            for (title, row) in zip(titles, content.rows) {
                LedgerUI.set(title, row.title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
                fields[row.id]?.font = LedgerUI.font(LedgerType.body, .medium)
                fields[row.id]?.textColor = .ledgerThemed(.ink)
                if let value = values[row.id] {
                    LedgerUI.set(value.label, row.value, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
                    value.label.textAlignment = .right
                    value.press.accessibilityLabel = LedgerUI.spoken([row.title, row.value])
                }
            }
            rebind()
        }

        override func rebind() {
            for row in content.rows { fields[row.id]?.hold(row.value) }
        }
    }
}

// MARK: - A posting

struct LedgerUIPostingWell: LedgerUIFormContent {
    var index: Int
    /// nil until an account is chosen.
    var name: String?
    var account: String
    var amount: String
    var amountHint: String
    var currency: String
    var currencyHint: String
    /// Without an amount it takes what the others leave.
    var balances: Bool
    /// Its cost and price; empty where it could have them, nil where not.
    var costs: [String]?
    var removable: Bool
    var choose: LedgerUIFormAction<Void>
    var writeAmount: LedgerUIFormAction<String>
    var writeCurrency: LedgerUIFormAction<String>
    var cost: LedgerUIFormAction<Void>
    var remove: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { PostingView(self) }

    private final class PostingView: LedgerUIFormContentView<LedgerUIPostingWell> {
        private let press = LedgerUIEntryControl()
        private let name = UILabel()
        private let path = UILabel()
        private let amount = WellField(end: true)
        private let currency = WellField(end: true)
        private let cost = LedgerUIEntryControl()
        private let costs = UIStackView()
        private let balances = CapsuleView()
        private let cross = LedgerUIEntryControl()
        private let foot = UIStackView()

        override func build() {
            for label in [name, path] {
                label.numberOfLines = 1
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            press.hold(LedgerUI.stack([name, path], spacing: 2), centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            press.tap = { [weak self] in self?.content.choose.run(()) }
            amount.keyboardType = .numbersAndPunctuation
            currency.autocapitalizationType = .allCharacters
            amount.wrote = { [weak self] in self?.content.writeAmount.run($0) }
            currency.wrote = { [weak self] in self?.content.writeCurrency.run($0) }
            let figures = LedgerUI.stack([amount, currency])
            figures.widthAnchor.constraint(equalToConstant: 112).isActive = true
            let head = LedgerUI.stack([press, figures], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)

            costs.spacing = 6
            costs.alignment = .center
            cost.hold(costs, centered: true)
            cost.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            cost.tap = { [weak self] in self?.content.cost.run(()) }
            let minus = LedgerUI.symbol("minus.circle", size: 15, color: .ledgerThemed(.meta))
            minus.translatesAutoresizingMaskIntoConstraints = false
            cross.addSubview(minus)
            cross.tap = { [weak self] in self?.content.remove.run(()) }
            NSLayoutConstraint.activate([
                minus.trailingAnchor.constraint(equalTo: cross.trailingAnchor),
                minus.centerYAnchor.constraint(equalTo: cross.centerYAnchor),
                cross.widthAnchor.constraint(equalToConstant: 44),
                cross.heightAnchor.constraint(equalToConstant: 32),
            ])
            foot.spacing = 6
            foot.alignment = .center
            for view in [balances, cost, LedgerUI.spacer(), cross] { foot.addArrangedSubview(view) }
            let rows = LedgerUI.stack([head, foot], spacing: LedgerSpace.small)
            Well.card(rows, in: self, top: content.index == 0 ? 0 : 6,
                      insets: UIEdgeInsets(top: 10, left: LedgerSpace.card, bottom: 8, right: LedgerSpace.card))
        }

        /// The first posting has no gap over it, so it is laid out anew.
        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard let next = configuration as? LedgerUIPostingWell else { return false }
            return (next.index == 0) == (content.index == 0)
        }

        override func fill() {
            let number = content.index + 1
            LedgerUI.set(name, content.name ?? String(localized: "选择账户"), font: LedgerUI.font(LedgerType.body, .medium),
                         color: .ledgerThemed(content.name == nil ? .expense : .ink))
            LedgerUI.set(path, content.account, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
            path.lineBreakMode = .byTruncatingMiddle
            path.isHidden = content.name == nil
            press.accessibilityIdentifier = "transaction-edit-posting-account-\(content.index)"
            press.accessibilityLabel = content.name.map { LedgerUI.spoken([$0, content.account]) } ?? String(localized: "选择账户")
            amount.font = LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits
            amount.textColor = .ledgerThemed(.ink)
            amount.placeholder = content.amountHint
            amount.accessibilityLabel = String(localized: "第 \(number) 条分录金额")
            amount.accessibilityIdentifier = "transaction-edit-posting-amount-\(content.index)"
            currency.font = LedgerUI.font(LedgerType.note)
            currency.textColor = .ledgerThemed(.meta)
            currency.placeholder = content.currencyHint
            currency.accessibilityLabel = String(localized: "第 \(number) 条分录币种")
            currency.accessibilityIdentifier = "transaction-edit-posting-currency-\(content.index)"

            balances.fill(String(localized: "自动配平"), filled: true)
            balances.isHidden = !content.balances
            cost.isHidden = content.costs == nil
            for old in costs.arrangedSubviews { old.removeFromSuperview() }
            let said = content.costs ?? []
            for text in said.isEmpty ? [String(localized: "＋ 成本或价格")] : said {
                let capsule = CapsuleView()
                capsule.fill(text, filled: !said.isEmpty)
                costs.addArrangedSubview(capsule)
            }
            cost.accessibilityIdentifier = "transaction-edit-posting-cost-\(content.index)"
            cost.accessibilityLabel = LedgerUI.spoken(said.isEmpty ? [String(localized: "＋ 成本或价格")] : said)
            cross.isHidden = !content.removable
            cross.accessibilityLabel = String(localized: "删除第 \(number) 条分录")
            foot.isHidden = !content.balances && content.costs == nil && !content.removable
            rebind()
        }

        override func rebind() {
            amount.hold(content.amount)
            currency.hold(content.currency)
        }
    }

    private final class CapsuleView: UIView {
        private let label = UILabel()
        private var sides: [NSLayoutConstraint] = []

        init() {
            super.init(frame: .zero)
            layer.cornerCurve = .continuous
            label.numberOfLines = 1
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            sides = [label.leadingAnchor.constraint(equalTo: leadingAnchor), trailingAnchor.constraint(equalTo: label.trailingAnchor)]
            NSLayoutConstraint.activate(sides + [
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
                label.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
                heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
            ])
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ text: String, filled: Bool) {
            LedgerUI.set(label, text, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(filled ? .ink : .meta))
            backgroundColor = filled ? LedgerUIPalette.entryWell : .clear
            for side in sides { side.constant = filled ? 10 : 0 }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = bounds.height / 2
        }
    }
}

// MARK: - Metadata

struct LedgerUIEntryMetadata: LedgerUIFormContent {
    struct Row: Equatable {
        var id: UUID
        var key: String
        var text: String
    }

    var rows: [Row]
    var write: LedgerUIFormAction<Row>
    var remove: LedgerUIFormAction<UUID>

    func makeContentView() -> any UIView & UIContentView { MetadataView(self) }

    private final class MetadataView: LedgerUIFormContentView<LedgerUIEntryMetadata> {
        private let stack = UIStackView()
        private var views: [UUID: RowView] = [:]

        override func build() {
            Well.card(stack, in: self)
            accessibilityContainerType = .semanticGroup
            accessibilityIdentifier = "transaction-edit-metadata"
        }

        override func fill() {
            let known = Set(content.rows.map(\.id))
            for (id, view) in views where !known.contains(id) {
                view.removeFromSuperview()
                views[id] = nil
            }
            for (index, row) in content.rows.enumerated() {
                let view = views[row.id] ?? RowView()
                views[row.id] = view
                if view.superview == nil { stack.insertArrangedSubview(view, at: min(index, stack.arrangedSubviews.count)) }
                view.fill(row)
                view.write = { [weak self] in self?.content.write.run($0) }
                view.remove = { [weak self] in self?.content.remove.run(row.id) }
            }
        }

        override func rebind() {
            for row in content.rows { views[row.id]?.hold(row) }
        }
    }

    private final class RowView: UIView {
        var write: ((Row) -> Void)?
        var remove: (() -> Void)?
        private let key = WellField()
        private let value = WellField(end: true)
        private let cross = LedgerUIEntryControl()
        private var id: UUID?

        init() {
            super.init(frame: .zero)
            key.placeholder = String(localized: "字段名")
            key.accessibilityLabel = String(localized: "字段名")
            value.placeholder = String(localized: "内容")
            cross.hold(LedgerUI.symbol("minus.circle", size: 15, color: .ledgerThemed(.meta)), centered: true)
            let row = LedgerUI.stack([key, value, cross], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            let half = key.widthAnchor.constraint(equalTo: value.widthAnchor)
            half.priority = .defaultHigh
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LedgerSpace.card),
                row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LedgerSpace.small),
                row.topAnchor.constraint(equalTo: topAnchor),
                row.bottomAnchor.constraint(equalTo: bottomAnchor),
                heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
                key.heightAnchor.constraint(equalTo: row.heightAnchor),
                value.heightAnchor.constraint(equalTo: row.heightAnchor),
                key.widthAnchor.constraint(lessThanOrEqualToConstant: 130),
                half,
                cross.widthAnchor.constraint(equalToConstant: 32),
                cross.heightAnchor.constraint(equalToConstant: 44),
            ])
            key.wrote = { [weak self] _ in self?.changed() }
            value.wrote = { [weak self] _ in self?.changed() }
            cross.tap = { [weak self] in self?.remove?() }
        }

        required init?(coder: NSCoder) { nil }

        private func changed() {
            guard let id else { return }
            write?(Row(id: id, key: key.text ?? "", text: value.text ?? ""))
        }

        func fill(_ row: Row) {
            id = row.id
            for field in [key, value] { field.font = LedgerUI.mono(LedgerType.note) }
            key.textColor = .ledgerThemed(.secondary)
            value.textColor = .ledgerThemed(.ink)
            value.accessibilityLabel = String(localized: "\(row.key) 的内容")
            cross.accessibilityLabel = String(localized: "删除字段 \(row.key)")
            hold(row)
        }

        func hold(_ row: Row) {
            key.hold(row.key)
            value.hold(row.text)
        }
    }
}
#endif
