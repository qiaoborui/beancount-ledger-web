#if os(iOS)
import SwiftUI
import UIKit

// 待整理 in UIKit: how much is unsettled and the filters over the rows by
// day. `PendingInboxView` keeps the reading, the writing and the sheets.

enum PendingInboxItem: Hashable {
    case day(String)
    case row(LedgerTransaction.ID)
    case more
}

enum PendingInboxContent: Equatable {
    /// `first`: under the filters, where a plain list keeps room over it.
    case day(String, count: Int, first: Bool)
    case row(Row)
    case more(loading: Bool)

    struct Row: Equatable {
        var transaction: LedgerTransaction
        var title: String
        /// Why it waits: 未分类, 待核对, 缺商户…
        var reason: String
        var category: String
        var minorUnits: Int
        var currency: String
        var income: Bool
        var amountsVisible: Bool
        /// It carries a flag that 已核对 takes off.
        var flagged: Bool
        var enabled: Bool
    }
}

/// What stays above the list while it scrolls.
struct PendingInboxHead: Equatable {
    var error: String?
    /// One figure per currency; they are never added up.
    var totals: [LedgerUIFigure]
    var count: Int
    var filters: [LedgerUIFilterBar.Item]
    /// What 100 points of body text measure at the current text size.
    var textSize: CGFloat
}

@MainActor
struct PendingInboxActions {
    var retry: () -> Void = {}
    var selectFilter: (Int) -> Void = { _ in }
    var categorize: (LedgerTransaction) -> Void = { _ in }
    var editPayee: (LedgerTransaction) -> Void = { _ in }
    var verify: (LedgerTransaction) -> Void = { _ in }
    var edit: (LedgerTransaction) -> Void = { _ in }
    var loadMore: () -> Void = {}
}

@MainActor
final class PendingInboxController: LedgerUIEntriesController<PendingInboxItem, PendingInboxContent> {
    var actions = PendingInboxActions()
    private let head = PendingInboxHeadView()
    private let nothing = PendingInboxNothingView()

    private lazy var day = register(PendingInboxDayCell.self) { [weak self] cell, content, _ in
        guard let self, case .day(let date, let count, let first) = content else { return }
        cell.show(date, count: count, first: first, insets: rowInsets(LedgerSpace.page))
    }
    private lazy var row = register(PendingInboxRowCell.self) { [weak self] cell, content, _ in
        guard let self, case .row(let row) = content else { return }
        cell.show(row, insets: rowInsets(LedgerSpace.page)) { [weak self] in self?.actions.editPayee(row.transaction) }
    }
    private lazy var more = register(PendingInboxMoreCell.self) { [weak self] cell, content, _ in
        guard let self, case .more(let loading) = content else { return }
        cell.show(loading: loading, insets: rowInsets(LedgerSpace.page)) { [weak self] in self?.actions.loadMore() }
    }

    override var headAnchor: NSLayoutYAxisAnchor { head.bottomAnchor }

    override func viewDidLoad() {
        for view in [head, nothing] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(view)
        }
        head.onRetry = { [weak self] in self?.actions.retry() }
        head.onSelect = { [weak self] in self?.actions.selectFilter($0) }
        super.viewDidLoad()
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            head.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: LedgerSpace.page),
            head.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -LedgerSpace.page),
            head.topAnchor.constraint(equalTo: safe.topAnchor),
            nothing.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            nothing.trailingAnchor.constraint(equalTo: head.trailingAnchor),
            nothing.topAnchor.constraint(equalTo: head.bottomAnchor),
            nothing.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
        ])
        view.bringSubviewToFront(nothing)
    }

    /// `empty`: the filter holds nothing.
    func show(_ content: PendingInboxHead, empty: Bool) {
        head.show(content)
        nothing.isHidden = !empty
        nothing.draw()
    }

    override func prepareCells() { _ = (day, row, more) }

    override func cell(at index: IndexPath, for item: PendingInboxItem) -> UICollectionViewCell {
        switch item {
        case .day: collection.dequeueConfiguredReusableCell(using: day, for: index, item: item)
        case .row: collection.dequeueConfiguredReusableCell(using: row, for: index, item: item)
        case .more: collection.dequeueConfiguredReusableCell(using: more, for: index, item: item)
        }
    }

    // MARK: Taps, menus and swipes

    /// The row, while it can be changed.
    private func editable(_ item: PendingInboxItem) -> PendingInboxContent.Row? {
        guard case .row(let row)? = content(of: item), row.enabled else { return nil }
        return row
    }

    override func opens(_ item: PendingInboxItem) -> Bool { editable(item) != nil }

    override func open(_ item: PendingInboxItem) {
        if let row = editable(item) { actions.categorize(row.transaction) }
    }

    override func menu(for item: PendingInboxItem) -> UIMenu? {
        guard let row = editable(item) else { return nil }
        let transaction = row.transaction
        var items = [
            UIAction(title: String(localized: "改分类")) { [weak self] _ in self?.actions.categorize(transaction) },
            UIAction(title: String(localized: "补商户")) { [weak self] _ in self?.actions.editPayee(transaction) },
        ]
        if row.flagged {
            items.append(UIAction(title: String(localized: "标为已核对")) { [weak self] _ in self?.actions.verify(transaction) })
        }
        items.append(UIAction(title: String(localized: "完整编辑")) { [weak self] _ in self?.actions.edit(transaction) })
        return UIMenu(children: items)
    }

    override func trailingSwipe(_ item: PendingInboxItem) -> UISwipeActionsConfiguration? {
        guard let row = editable(item) else { return nil }
        let transaction = row.transaction
        let payee = UIContextualAction(style: .normal, title: String(localized: "补商户")) { [weak self] _, _, done in
            self?.actions.editPayee(transaction)
            done(true)
        }
        payee.backgroundColor = .ledgerThemed(.fill)
        var all = [payee]
        if row.flagged {
            let verify = UIContextualAction(style: .normal, title: String(localized: "已核对")) { [weak self] _, _, done in
                self?.actions.verify(transaction)
                done(true)
            }
            verify.backgroundColor = .ledgerThemed(.income)
            all.append(verify)
        }
        let configuration = UISwipeActionsConfiguration(actions: all)
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    override func willShow(_ item: PendingInboxItem) {
        if case .more(loading: false)? = content(of: item) { actions.loadMore() }
    }
}

// MARK: - Above the list

@MainActor
private final class PendingInboxHeadView: UIView {
    var onRetry: () -> Void = {}
    var onSelect: (Int) -> Void { get { filters.onSelect } set { filters.onSelect = newValue } }
    private let error = UILabel()
    private let retry = UIStackView()
    private let totalTitle = UILabel()
    private let totals = UIStackView()
    private let countTitle = UILabel()
    private let count = UILabel()
    private let note = UILabel()
    private let filters = LedgerUIFilterBar(spacings: [LedgerSpace.page])
    private let column: UIStackView
    private var shown: PendingInboxHead?

    init() {
        totals.axis = .vertical
        totals.spacing = 2
        totals.alignment = .trailing
        func line(_ title: UIView, _ value: UIView) -> UIView {
            LedgerUI.padded(LedgerUI.stack([title, LedgerUI.spacer(), value], axis: .horizontal, spacing: 8, alignment: .firstBaseline),
                            UIEdgeInsets(top: 3, left: 0, bottom: 3, right: 0))
        }
        let band = LedgerUIWell(radius: LedgerRound.card)
        let words = LedgerUI.stack([line(totalTitle, totals), line(countTitle, count), note])
        words.setCustomSpacing(8, after: words.arrangedSubviews[1])
        words.translatesAutoresizingMaskIntoConstraints = false
        band.addSubview(words)
        column = LedgerUI.stack([error, retry, band, filters])
        super.init(frame: .zero)
        column.setCustomSpacing(8, after: error)
        column.setCustomSpacing(10, after: retry)
        column.setCustomSpacing(14, after: band)
        for label in [error, note] { label.numberOfLines = 0 }
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            words.leadingAnchor.constraint(equalTo: band.leadingAnchor, constant: 16),
            words.trailingAnchor.constraint(equalTo: band.trailingAnchor, constant: -16),
            words.topAnchor.constraint(equalTo: band.topAnchor, constant: 14),
            words.bottomAnchor.constraint(equalTo: band.bottomAnchor, constant: -14),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // As low as its content: the filters scroll, and would take the page.
        let height = heightAnchor.constraint(equalToConstant: 0)
        height.priority = .defaultLow
        height.isActive = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: PendingInboxHead) {
        guard content != shown else { return }
        let resized = content.textSize != shown?.textSize
        shown = content
        let small = LedgerUI.font(LedgerType.note), figure = LedgerUI.font(LedgerType.body).ledgerMonospacedDigits
        error.isHidden = content.error == nil
        retry.isHidden = content.error == nil
        LedgerUI.set(error, content.error ?? "", font: small, color: .ledgerThemed(.meta))
        retry.arrangedSubviews.forEach { $0.removeFromSuperview() }
        retry.addArrangedSubview(LedgerUI.quiet(String(localized: "重新读取待整理账单")) { [weak self] in self?.onRetry() })

        LedgerUI.set(totalTitle, String(localized: "待整理金额"), font: small, color: .ledgerThemed(.secondary))
        totals.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for total in content.totals {
            let label = LedgerUI.label(total.text, font: figure, color: .ledgerThemed(total.token), lines: 1)
            label.accessibilityLabel = total.spoken
            totals.addArrangedSubview(label)
        }
        LedgerUI.set(countTitle, String(localized: "涉及笔数"), font: small, color: .ledgerThemed(.secondary))
        LedgerUI.set(count, "\(content.count)", font: figure, color: .ledgerThemed(.ink))
        LedgerUI.set(note, String(localized: "这些流水已经写入，只是分类或商户还空着。补全不会改变金额。"), font: small, color: .ledgerThemed(.meta),
                     lineSpacing: 2)
        filters.set(content.filters, force: resized)
    }
}

/// The filter holds nothing: a tick and a line, in the middle.
@MainActor
private final class PendingInboxNothingView: UIView {
    private let tick = UIImageView()
    private let text = UILabel()

    init() {
        super.init(frame: .zero)
        isHidden = true
        isUserInteractionEnabled = false
        tick.tintColor = .ledgerThemed(.meta)
        tick.contentMode = .center
        text.numberOfLines = 0
        text.textAlignment = .center
        let column = LedgerUI.stack([tick, text], spacing: 14, alignment: .center)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.centerYAnchor.constraint(equalTo: centerYAnchor),
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func draw() {
        guard !isHidden else { return }
        tick.image = UIImage(systemName: "checkmark.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .regular))
        LedgerUI.set(text, String(localized: "该分类下没有待整理账单"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
    }
}

// MARK: - Rows

@MainActor
private final class PendingInboxDayCell: UICollectionViewListCell {
    private let date = UILabel()
    private let count = UILabel()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        date.accessibilityTraits = .header
        let line = LedgerUI.stack([date, LedgerUI.spacer(), count], axis: .horizontal, spacing: 8, alignment: .center)
        let rule = UIView()
        rule.backgroundColor = .ledgerThemed(.ruleStrong)
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        let box = LedgerUI.padded(line, UIEdgeInsets(top: 12, left: 0, bottom: 5, right: 0))
        rule.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(rule)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        pins = LedgerUIPins(box, in: contentView)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ day: String, count: Int, first: Bool, insets: NSDirectionalEdgeInsets) {
        let font = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
        LedgerUI.set(date, day, font: font, color: .ledgerThemed(.meta))
        LedgerUI.set(self.count, String(localized: "\(count) 笔"), font: font, color: .ledgerThemed(.meta))
        pins.set(insets, top: first ? 22 : 0)
    }
}

/// Who, over why it waits and what it was, and the amount flush to the
/// right. The pencil edits the payee, so it follows the payee.
@MainActor
private final class PendingInboxRowCell: UICollectionViewListCell {
    private let title = UILabel()
    private let pencil = UIButton(type: .custom)
    private let reason = UILabel()
    private let badge = LedgerUIWell(color: .clear, radius: nil)
    private let category = UILabel()
    private let amount = UILabel()
    private var onPencil: () -> Void = {}
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        title.numberOfLines = 1
        title.setContentHuggingPriority(.required, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        category.numberOfLines = 1
        category.setContentCompressionResistancePriority(.defaultLow + 10, for: .horizontal)
        reason.numberOfLines = 1
        for label in [reason, amount] {
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
        }
        amount.textAlignment = .right
        pencil.setImage(LedgerAgentRowType.symbol("pencil", size: 10, weight: .medium), for: .normal)
        pencil.tintColor = .ledgerThemed(.edge)
        pencil.accessibilityLabel = String(localized: "补充商户")
        pencil.addAction(UIAction { [weak self] _ in self?.onPencil() }, for: .touchUpInside)

        reason.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(reason)
        badge.setContentHuggingPriority(.required, for: .horizontal)
        let context = LedgerUI.stack([badge, category, LedgerUI.spacer()], axis: .horizontal, spacing: 6, alignment: .center)
        let rule = LedgerUIRule()
        let body = UIView()
        for view in [title, context, amount, rule, pencil] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
        }
        let foot = body.bottomAnchor.constraint(equalTo: context.bottomAnchor, constant: 11)
        foot.priority = .init(998)
        NSLayoutConstraint.activate([
            reason.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 8),
            reason.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -8),
            reason.topAnchor.constraint(equalTo: badge.topAnchor, constant: 3),
            reason.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -3),
            title.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 20),
            title.centerYAnchor.constraint(equalTo: body.topAnchor, constant: 22),
            pencil.leadingAnchor.constraint(equalTo: title.trailingAnchor),
            pencil.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            pencil.widthAnchor.constraint(equalToConstant: 44),
            pencil.heightAnchor.constraint(equalToConstant: 44),
            pencil.trailingAnchor.constraint(lessThanOrEqualTo: amount.leadingAnchor, constant: -8),
            context.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            context.trailingAnchor.constraint(equalTo: amount.leadingAnchor, constant: -8),
            context.topAnchor.constraint(equalTo: body.topAnchor, constant: 36),
            amount.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            amount.topAnchor.constraint(equalTo: body.topAnchor, constant: 11),
            amount.widthAnchor.constraint(greaterThanOrEqualToConstant: 78),
            foot,
            body.bottomAnchor.constraint(greaterThanOrEqualTo: amount.bottomAnchor, constant: 11),
            rule.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])
        pins = LedgerUIPins(body, in: contentView)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ row: PendingInboxContent.Row, insets: NSDirectionalEdgeInsets, editPayee: @escaping () -> Void) {
        onPencil = editPayee
        let note = LedgerUI.font(LedgerType.note)
        LedgerUI.set(title, row.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
        pencil.accessibilityIdentifier = "pending-edit-payee-" + row.transaction.id
        pencil.isUserInteractionEnabled = row.enabled
        badge.isHidden = row.reason.isEmpty
        let tint = UIColor.ledgerThemed(.expense)
        badge.backgroundColor = UIColor { tint.resolvedColor(with: $0).withAlphaComponent(0.12) }
        LedgerUI.set(reason, row.reason, font: LedgerUI.font(LedgerType.note, .medium), color: tint)
        LedgerUI.set(category, row.category, font: note, color: .ledgerThemed(.meta))
        let token: LedgerThemeToken = row.income ? .income : .ink
        if row.amountsVisible {
            amount.attributedText = LedgerUI.amount(row.minorUnits, row.currency, size: LedgerType.body, currencyScale: 0.78, token: token)
            amount.accessibilityLabel = MoneyText.format(minorUnits: row.minorUnits, currency: row.currency)
        } else {
            LedgerUI.set(amount, "••••••", font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(token))
            amount.accessibilityLabel = String(localized: "金额已隐藏")
        }
        pins.set(insets)
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        backgroundConfiguration = .clear()
    }
}

/// Tail of the list. Appearing reads the next rows in place; a tap tries a
/// stalled read again.
@MainActor
private final class PendingInboxMoreCell: UICollectionViewListCell {
    private let button = UIButton()
    private var onTap: () -> Void = {}
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        button.accessibilityIdentifier = "pending-inbox-load-more"
        button.addAction(UIAction { [weak self] _ in self?.onTap() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        pins = LedgerUIPins(button, in: contentView, top: 6, bottom: 16)
    }

    required init?(coder: NSCoder) { nil }

    func show(loading: Bool, insets: NSDirectionalEdgeInsets, more: @escaping () -> Void) {
        onTap = more
        var configuration = UIButton.Configuration.plain()
        configuration.attributedTitle = AttributedString(
            loading ? String(localized: "正在加载更多待整理账单…") : String(localized: "继续加载"),
            attributes: AttributeContainer([.font: LedgerUI.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.meta)]))
        configuration.image = LedgerAgentRowType.symbol("arrow.down.circle", size: 14)
        configuration.showsActivityIndicator = loading
        configuration.imagePadding = 8
        configuration.baseForegroundColor = .ledgerThemed(.meta)
        button.configuration = configuration
        button.isUserInteractionEnabled = !loading
        button.accessibilityLabel = loading ? String(localized: "正在加载更多待整理账单") : String(localized: "继续加载更多待整理账单")
        pins.set(insets)
    }
}
#endif
