#if os(iOS)
import SwiftUI
import UIKit

// 对账 in UIKit: the accounts with their standing, and the form that asserts
// one's balance. `ReconciliationView` keeps the reading and the writing.

enum ReconciliationListItem: Hashable {
    case summary, filters, message, loading, empty
    case group(String)
    case account(String)
}

enum ReconciliationListContent: Equatable {
    case summary([Count])
    case filters([LedgerUIFilterBar.Item])
    /// The read failed: why, over a button that tries again.
    case message(String)
    case loading
    case empty(String)
    case group(title: String, count: Int)
    case account(Account)

    struct Count: Equatable {
        var title: String
        /// Nil while it is unknown: a dash, never a zero.
        var count: Int?
        var token: LedgerThemeToken
    }

    /// An account over its standing, and its balance at the right.
    struct Account: Equatable {
        var path: String
        var title: String
        var symbol: String
        var token: LedgerThemeToken
        var standing: String
        var balance: LedgerUIFigure
    }
}

@MainActor
struct ReconciliationListActions {
    var selectFilter: (Int) -> Void = { _ in }
    var retry: () -> Void = {}
    var open: (String) -> Void = { _ in }
}

@MainActor
final class ReconciliationListController: LedgerUIEntriesController<ReconciliationListItem, ReconciliationListContent> {
    var actions = ReconciliationListActions()

    private lazy var summary = register(ReconciliationSummaryCell.self) { [weak self] cell, content, _ in
        guard let self, case .summary(let counts) = content else { return }
        cell.show(counts, insets: rowInsets(LedgerSpace.page))
    }
    private lazy var filters = register(ReconciliationFilterCell.self) { [weak self] cell, content, _ in
        guard let self, case .filters(let items) = content else { return }
        cell.onSelect = { [weak self] in self?.actions.selectFilter($0) }
        cell.show(items, insets: rowInsets(LedgerSpace.page))
    }
    private lazy var message = register(ReconciliationMessageCell.self) { [weak self] cell, content, _ in
        guard let self, case .message(let text) = content else { return }
        cell.show(text, insets: rowInsets(LedgerSpace.page)) { [weak self] in self?.actions.retry() }
    }
    private lazy var group = register(ReconciliationGroupCell.self) { [weak self] cell, content, _ in
        guard let self, case .group(let title, let count) = content else { return }
        cell.show(title, count: count, insets: rowInsets(LedgerSpace.page))
    }
    private lazy var account = register(ReconciliationAccountCell.self) { [weak self] cell, content, _ in
        guard let self, case .account(let account) = content else { return }
        cell.show(account, insets: rowInsets(LedgerSpace.page))
    }
    private lazy var hosted = register(UICollectionViewListCell.self) { [weak self] cell, content, _ in
        guard let self else { return }
        cell.backgroundConfiguration = .clear()
        let sides = rowInsets(LedgerSpace.page)
        if case .empty(let title) = content {
            cell.contentConfiguration = UIHostingConfiguration {
                BalancedEmptyState(glyph: "checkmark.seal", title: title, detail: String(localized: "调整筛选条件后再试一次。"))
            }
            .margins(.vertical, 15).margins(.leading, sides.leading).margins(.trailing, sides.trailing)
        } else {
            cell.contentConfiguration = UIHostingConfiguration { LedgerLoadingView(title: String(localized: "正在读取对账账户…")) }
                .margins(.vertical, 15).margins(.leading, sides.leading).margins(.trailing, sides.trailing)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.accessibilityIdentifier = "reconciliation-list"
    }

    override func prepareCells() { _ = (summary, filters, message, group, account, hosted) }

    override func cell(at index: IndexPath, for item: ReconciliationListItem) -> UICollectionViewCell {
        switch item {
        case .summary: collection.dequeueConfiguredReusableCell(using: summary, for: index, item: item)
        case .filters: collection.dequeueConfiguredReusableCell(using: filters, for: index, item: item)
        case .message: collection.dequeueConfiguredReusableCell(using: message, for: index, item: item)
        case .group: collection.dequeueConfiguredReusableCell(using: group, for: index, item: item)
        case .account: collection.dequeueConfiguredReusableCell(using: account, for: index, item: item)
        case .loading, .empty: collection.dequeueConfiguredReusableCell(using: hosted, for: index, item: item)
        }
    }

    override func opens(_ item: ReconciliationListItem) -> Bool {
        if case .account = item { true } else { false }
    }

    override func open(_ item: ReconciliationListItem) {
        if case .account(let path) = item { actions.open(path) }
    }
}

// MARK: - The list's rows

/// `balancedBand`: a rounded grey well around `view`.
@MainActor
private func reconciliationBand(_ view: UIView) -> UIView {
    let well = LedgerUIWell(radius: LedgerRound.card)
    view.translatesAutoresizingMaskIntoConstraints = false
    well.addSubview(view)
    NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 16),
        view.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -16),
        view.topAnchor.constraint(equalTo: well.topAnchor, constant: 14),
        view.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -14),
    ])
    return well
}

/// 已核平 in `income`, 待对账 in ink (not classified one way or the other yet),
/// 异常 in `expense`.
@MainActor
private final class ReconciliationSummaryCell: UICollectionViewListCell {
    private let rows = UIStackView()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        rows.axis = .vertical
        pins = LedgerUIPins(reconciliationBand(rows), in: contentView, top: 10)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ counts: [ReconciliationListContent.Count], insets: NSDirectionalEdgeInsets) {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for count in counts {
            let title = LedgerUI.label(count.title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
            let value = LedgerUI.label(count.count.map { String(localized: "\($0) 个账户") } ?? "–",
                                       font: LedgerUI.font(LedgerType.body).ledgerMonospacedDigits,
                                       color: .ledgerThemed(count.count == nil ? .meta : count.token))
            let line = LedgerUI.stack([title, LedgerUI.spacer(), value], axis: .horizontal, spacing: 8, alignment: .firstBaseline)
            rows.addArrangedSubview(LedgerUI.padded(line, UIEdgeInsets(top: 3, left: 0, bottom: 3, right: 0)))
        }
        pins.set(insets)
    }
}

@MainActor
private final class ReconciliationFilterCell: UICollectionViewListCell {
    var onSelect: (Int) -> Void { get { bar.onSelect } set { bar.onSelect = newValue } }
    private let bar = LedgerUIFilterBar(spacings: [LedgerSpace.page])
    private var pins: LedgerUIPins!
    private var font: UIFont?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        // A list's row is at least 52 points high; the tabs' own are 44.
        pins = LedgerUIPins(bar, in: contentView, top: 6, bottom: 2)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ items: [LedgerUIFilterBar.Item], insets: NSDirectionalEdgeInsets) {
        let font = LedgerUI.font(LedgerType.body)
        bar.set(items, force: font != self.font)
        self.font = font
        pins.set(insets)
    }
}

@MainActor
private final class ReconciliationMessageCell: UICollectionViewListCell {
    private let text = UILabel()
    private let column: UIStackView
    private var pins: LedgerUIPins!
    private var retry: () -> Void = {}

    override init(frame: CGRect) {
        text.numberOfLines = 0
        column = LedgerUI.stack([text], spacing: LedgerSpace.medium)
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        pins = LedgerUIPins(column, in: contentView, top: 15, bottom: 4)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ message: String, insets: NSDirectionalEdgeInsets, retry: @escaping () -> Void) {
        self.retry = retry
        LedgerUI.set(text, message, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        while column.arrangedSubviews.count > 1 { column.arrangedSubviews.last?.removeFromSuperview() }
        column.addArrangedSubview(LedgerUI.quiet(String(localized: "重试")) { [weak self] in self?.retry() })
        pins.set(insets)
    }
}

@MainActor
private final class ReconciliationGroupCell: UICollectionViewListCell {
    private let title = UILabel()
    private let count = UILabel()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        title.accessibilityTraits = .header
        pins = LedgerUIPins(LedgerUI.stack([title, LedgerUI.spacer(), count], axis: .horizontal, spacing: 8, alignment: .center),
                            in: contentView, top: 10, bottom: 10)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ title: String, count: Int, insets: NSDirectionalEdgeInsets) {
        let font = LedgerUI.font(LedgerType.note)
        LedgerUI.set(self.title, title, font: font, color: .ledgerThemed(.meta))
        LedgerUI.set(self.count, String(localized: "\(count) 个"), font: font.ledgerMonospacedDigits, color: .ledgerThemed(.meta))
        pins.set(insets)
    }
}

@MainActor
private final class ReconciliationAccountCell: UICollectionViewListCell {
    private let title = UILabel()
    private let symbol = UIImageView()
    private let standing = UILabel()
    private let balance = UILabel()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        for view in [symbol, balance] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
        }
        balance.adjustsFontSizeToFitWidth = true
        balance.minimumScaleFactor = 0.45
        for label in [title, standing] {
            label.numberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let words = LedgerUI.stack([title, LedgerUI.stack([symbol, standing], axis: .horizontal, spacing: 4, alignment: .center)], spacing: 3)
        let row = LedgerUI.stack([words, balance], axis: .horizontal, spacing: 20, alignment: .top)
        let rule = LedgerUIRule()
        let body = UIView()
        for view in [row, rule] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
        }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            row.topAnchor.constraint(equalTo: body.topAnchor, constant: 11),
            row.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -11),
            rule.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])
        pins = LedgerUIPins(body, in: contentView)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: ReconciliationListContent.Account, insets: NSDirectionalEdgeInsets) {
        LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
        symbol.image = LedgerAgentRowType.symbol(content.symbol, size: 11, weight: .medium)
        symbol.tintColor = .ledgerThemed(content.token)
        LedgerUI.set(standing, content.standing, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(content.token))
        balance.font = LedgerUI.font(LedgerType.body).ledgerMonospacedDigits
        balance.textColor = .ledgerThemed(content.balance.token)
        balance.text = content.balance.text
        pins.set(insets)
        accessibilityIdentifier = "reconciliation-row-" + content.path
        accessibilityLabel = LedgerUI.spoken([content.title, content.standing, content.balance.spoken])
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = state.isHighlighted ? .ledgerThemed(.sunken) : .clear
        backgroundConfiguration = background
    }

    /// VoiceOver reads the row as one button; tests still find its parts.
    override var automationElements: [Any]? {
        get { [title, standing, balance] }
        set {}
    }
}

// MARK: - The form

struct ReconciliationFormContent: Equatable {
    struct Key: Equatable {
        var title: String
        var minorUnits: Int
        var prefix = ""
        var token: LedgerThemeToken = .ink
    }

    var account: String
    var currency: String
    var amountsVisible: Bool
    /// 账本余额, 实际余额 and 差异.
    var keys: [Key]
    /// 断言后余额, over the double rule: the book and the count agree.
    var total: Key
    var note: String
    var hint: String?
    var showsRetry: Bool
    var amount: String
    var date: String
    /// What will be written, line by line.
    var preview: [String]
    var error: String?
    var submitting: Bool
    var canSubmit: Bool
    /// What 100 points of body text measure at the current text size.
    var textSize: CGFloat
}

@MainActor
struct ReconciliationFormActions {
    var amount: (String) -> Void = { _ in }
    var date: (String) -> Void = { _ in }
    var retry: () -> Void = {}
    var later: () -> Void = {}
    var submit: () -> Void = {}
}

/// The figures, the counted balance and its day, what will be written, and
/// the two buttons.
@MainActor
final class ReconciliationFormController: LedgerUIColumnController {
    var actions = ReconciliationFormActions()
    private var content: ReconciliationFormContent?
    private var shown: ReconciliationFormContent?

    private let path = UILabel()
    private let keys = UIStackView()
    private let note = UILabel()
    private let hint = UILabel()
    private let retry = UIStackView()
    private let amountTitle = UILabel()
    private let amount = UITextField()
    private let dateTitle = UILabel()
    private let date = UILabel()
    private let dateRow = LedgerUIPressable()
    private var dateField: UIView?
    private let written = UIStackView()
    private let error = UILabel()
    private let buttons = UIStackView()

    init() { super.init(margin: 20, top: 8, bottom: 32) }

    required init?(coder: NSCoder) { nil }

    override func build() {
        for stack in [keys, retry, written] { stack.axis = .vertical }
        for label in [path, note, hint, error] { label.numberOfLines = 0 }
        buttons.spacing = 12
        buttons.distribution = .fillEqually

        amount.keyboardType = .decimalPad
        amount.tintColor = .ledgerThemed(.fill)
        amount.textColor = .ledgerThemed(.ink)
        amount.accessibilityIdentifier = "reconciliation-actual-amount"
        amount.accessibilityLabel = String(localized: "实际余额")
        amount.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            actions.amount(amount.text ?? "")
        }, for: .editingChanged)

        let line = LedgerUI.stack([date, LedgerUI.spacer(), LedgerUI.chevron()], axis: .horizontal, spacing: 8, alignment: .center)
        dateRow.radius = 0
        dateRow.pressedFill = .clear
        dateRow.hold(line)
        dateRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        dateRow.accessibilityIdentifier = "reconciliation-balance-date"
        dateRow.onTap = { [weak self] in self?.pickDate() }

        add(path)
        add(reconciliationBand(keys), gap: 14)
        add(note)
        add(hint, gap: 8)
        add(retry, gap: 8)
        add(field(amountTitle, amount), gap: 18)
        add(field(dateTitle, dateRow), gap: 18)
        dateField = column.arrangedSubviews.last
        add(written, gap: 20)
        add(error, gap: 10)
        add(buttons, gap: 20)
    }

    /// A small title over its control, on a line of its own.
    private func field(_ title: UILabel, _ control: UIView) -> UIView {
        let column = LedgerUI.stack([title, control], spacing: 4)
        let box = LedgerUI.padded(column, UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0))
        let rule = UIView()
        rule.backgroundColor = .ledgerThemed(.ruleStrong)
        rule.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(rule)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
        ])
        return box
    }

    func show(_ content: ReconciliationFormContent) {
        self.content = content
        if isViewLoaded { apply() }
    }

    override func apply() {
        guard let content, content != shown else { return }
        let last = shown
        shown = content
        let small = LedgerUI.font(LedgerType.note), body = LedgerUI.font(LedgerType.body)
        column.accessibilityIdentifier = "reconciliation-card-" + content.account
        LedgerUI.set(path, content.account, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
        showKeys(content)
        LedgerUI.set(note, content.note, font: small, color: .ledgerThemed(.meta), lineSpacing: 2)
        hint.isHidden = content.hint == nil
        LedgerUI.set(hint, content.hint ?? "", font: small, color: .ledgerThemed(.meta), lineSpacing: 2)
        retry.isHidden = !content.showsRetry || content.hint != nil
        retry.arrangedSubviews.forEach { $0.removeFromSuperview() }
        retry.addArrangedSubview(LedgerUI.quiet(String(localized: "重试")) { [weak self] in self?.actions.retry() })

        LedgerUI.set(amountTitle, String(localized: "实际余额"), font: small, color: .ledgerThemed(.meta))
        LedgerUI.set(dateTitle, String(localized: "对账日期"), font: small, color: .ledgerThemed(.meta))
        amount.font = body
        amount.attributedPlaceholder = NSAttributedString(string: String(localized: "输入实际金额"), attributes: [
            .font: body, .foregroundColor: UIColor.placeholderText,
        ])
        if amount.text != content.amount { amount.text = content.amount }
        LedgerUI.set(date, content.date, font: body, color: .ledgerThemed(.ink))
        dateRow.accessibilityLabel = LedgerUI.spoken([String(localized: "对账日期"), content.date])

        if last?.preview != content.preview || last?.textSize != content.textSize { showPreview(content.preview) }
        error.isHidden = content.error == nil
        LedgerUI.set(error, content.error ?? "", font: small, color: .ledgerThemed(.expense))
        showButtons(content)
        fitGaps()
    }

    /// The gap under a row depends on which row is next: a hidden one still
    /// leaves the small gap it asked for.
    private func fitGaps() {
        let explained = !hint.isHidden || !retry.isHidden
        column.setCustomSpacing(explained ? 8 : 18, after: note)
        column.setCustomSpacing(18, after: hint)
        let foot: CGFloat = error.isHidden ? 20 : 10
        column.setCustomSpacing(foot, after: written)
        if let dateField { column.setCustomSpacing(written.isHidden ? 20 + foot : 20, after: dateField) }
    }

    private func showKeys(_ content: ReconciliationFormContent) {
        keys.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func row(_ key: ReconciliationFormContent.Key, total: Bool) -> UIView {
            let title = LedgerUI.label(key.title, font: LedgerUI.font(LedgerType.body, total ? .medium : .regular),
                                       color: .ledgerThemed(total ? .ink : .secondary))
            let value = UILabel()
            value.attributedText = LedgerUI.total(
                key.minorUnits, content.currency, size: total ? LedgerType.title : LedgerType.body, currencyScale: total ? 0.62 : 0.78,
                prefix: key.prefix, token: key.token, amountsVisible: content.amountsVisible)
            value.setContentHuggingPriority(.required, for: .horizontal)
            value.adjustsFontSizeToFitWidth = true
            value.minimumScaleFactor = 0.5
            if !content.amountsVisible { value.accessibilityLabel = String(localized: "金额已隐藏") }
            let line = LedgerUI.stack([title, LedgerUI.spacer(), value], axis: .horizontal, spacing: 12, alignment: .firstBaseline)
            return LedgerUI.padded(line, UIEdgeInsets(top: total ? 10 : 3, left: 0, bottom: total ? 5 : 3, right: 0))
        }
        for key in content.keys { keys.addArrangedSubview(row(key, total: false)) }
        let rule = UIView()
        rule.backgroundColor = .ledgerThemed(.rule)
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        keys.addArrangedSubview(LedgerUI.padded(rule, UIEdgeInsets(top: 12, left: 0, bottom: 12, right: 0)))
        let total = row(content.total, total: true)
        // The double rule: closed and verified.
        for offset in [CGFloat(0), -2] {
            let line = UIView()
            line.backgroundColor = .ledgerThemed(.ink)
            line.translatesAutoresizingMaskIntoConstraints = false
            total.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: total.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: total.trailingAnchor),
                line.bottomAnchor.constraint(equalTo: total.bottomAnchor, constant: offset),
                line.heightAnchor.constraint(equalToConstant: 1),
            ])
        }
        keys.addArrangedSubview(total)
    }

    private func showPreview(_ lines: [String]) {
        written.isHidden = lines.isEmpty
        written.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !lines.isEmpty else { return }
        written.addArrangedSubview(LedgerUISectionLabel(String(localized: "将写入"), aside: "main.bean"))
        written.addArrangedSubview(reconciliationBand(LedgerUI.stack(lines.map {
            LedgerUI.label($0, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.ink))
        }, spacing: 3)))
    }

    private func showButtons(_ content: ReconciliationFormContent) {
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buttons.addArrangedSubview(LedgerUI.quiet(String(localized: "稍后")) { [weak self] in self?.actions.later() })
        let submit = LedgerUI.capsule(content.submitting ? String(localized: "正在写入…") : String(localized: "写入断言"),
                                      font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.onFill), fill: .ledgerThemed(.fill),
                                      height: 48, horizontal: 18) { [weak self] in self?.actions.submit() }
        submit.accessibilityIdentifier = "reconciliation-submit"
        submit.configurationUpdateHandler = { $0.alpha = !$0.isEnabled ? 0.38 : $0.isHighlighted ? 0.75 : 1 }
        submit.isEnabled = content.canSubmit
        buttons.addArrangedSubview(submit)
    }

    private func pickDate() {
        view.endEditing(true)
        let page = ReconciliationDateController(LedgerReconciliationDates.date(from: content?.date ?? "") ?? Date()) { [weak self] in
            self?.actions.date(LedgerReconciliationDates.string(from: $0))
        }
        let sheet = UINavigationController(rootViewController: page)
        sheet.sheetPresentationController?.detents = [.medium()]
        present(sheet, animated: true)
    }
}

/// A month to pick the day in, with 完成.
@MainActor
private final class ReconciliationDateController: UIViewController {
    private let picker = UIDatePicker()

    init(_ date: Date, changed: @escaping (Date) -> Void) {
        super.init(nibName: nil, bundle: nil)
        picker.datePickerMode = .date
        picker.preferredDatePickerStyle = .inline
        picker.date = date
        picker.addAction(UIAction { [weak picker] _ in
            if let picker { changed(picker.date) }
        }, for: .valueChanged)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "对账日期")
        view.backgroundColor = .ledgerThemed(.page)
        view.tintColor = .ledgerThemed(.fill)
        navigationController?.view.tintColor = .ledgerThemed(.fill)
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "完成"), primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        picker.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(picker)
        NSLayoutConstraint.activate([
            picker.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            picker.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        ])
    }
}
#endif
