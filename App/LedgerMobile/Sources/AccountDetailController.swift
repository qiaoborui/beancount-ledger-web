#if os(iOS)
import SwiftUI
import UIKit

// An account's own page in UIKit: its balance, the trend, and its history.
// `AccountDetailView` keeps the reading, the bar and the sheets; this draws.

enum AccountDetailItem: Hashable {
    case summary, pilot, heading, empty
    /// By position: a date can recur if the rows are not strictly in order.
    case day(Int)
    case assertion(Int)
    case row(String)
    case more, note
}

enum AccountDetailContent: Equatable {
    case summary(AccountDetailHeroContent, sideBySide: Bool)
    case pilot
    case heading(count: Int)
    case empty
    case day(String)
    case assertion(Assertion)
    case row(Row)
    case more(loading: Bool)
    case note(String)

    struct Assertion: Equatable {
        var assertion: LedgerCheckedAssertion
        var currency: String
        var isLatest: Bool
        /// Transactions listed above the latest assertion.
        var transactionsSince: Int
        var amountsVisible: Bool
    }

    struct Row: Equatable {
        var row: LedgerAccountDetailRow
        var currency: String
        var category: String
        var amountsVisible: Bool
        var preparing: Bool
        var enabled: Bool
    }
}

/// What the balance card says.
struct AccountDetailHeroContent: Equatable {
    struct Line: Equatable {
        var symbol: String
        var token: LedgerThemeToken
        var text: String
        var amount: LedgerUIFigure?
    }

    /// Where 核对 sits: the card's main action while part of the balance is
    /// unverified, a small one beside the path otherwise.
    enum Reconcile { case none, main, small }

    var symbol: String
    var title: String
    var subtitle: String
    /// 已关闭 or 已隐藏, beside the name.
    var state: String?
    var balanceTitle: String
    var balance: Int
    var currency: String
    var amountsVisible: Bool
    /// The period's change, whose sign picks the arrow and the colour.
    var change: Int
    var opening: Int
    /// The assertions the balance rests on; nil when they are not known.
    var lines: [Line]?
    var reconcile: Reconcile
    var path: String

    init(detail: LedgerAccountDetail, hidden: Bool, amountsVisible: Bool, canReconcile: Bool) {
        let opening = detail.openingBalance ?? detail.rows.first.map { $0.balance - $0.change } ?? detail.currentBalance
        let closing = detail.closingBalance ?? detail.rows.last?.balance ?? opening
        symbol = AccountGroupSymbol.symbol(for: detail.group)
        title = detail.label
        // Alias (when it differs from the label), group and currency.
        subtitle = [detail.alias.flatMap { $0 == detail.label ? nil : $0 }, AccountGroupSymbol.title(for: detail.group), detail.currency]
            .compactMap { $0 }.joined(separator: " · ")
        state = hidden ? String(localized: "已隐藏") : detail.active ? nil : String(localized: "已关闭")
        balanceTitle = detail.account.hasPrefix("Liabilities:") ? String(localized: "期末待还") : String(localized: "期末余额")
        balance = closing
        currency = detail.currency
        self.amountsVisible = amountsVisible
        change = detail.periodChange ?? (closing - opening)
        self.opening = opening
        lines = detail.assertions.map { Self.lines($0, currency: detail.currency, amountsVisible: amountsVisible) }
        let asks = detail.active && detail.assertions.map { !$0.isSettled } == true
        reconcile = !canReconcile ? .none : asks ? .main : .small
        path = detail.account
    }

    /// Under the balance: the assertion it rests on, and what was booked since.
    private static func lines(_ assertions: LedgerAccountAssertions, currency: String, amountsVisible: Bool) -> [Line] {
        func line(_ standing: LedgerAssertionStanding, _ text: String, amount: Int? = nil, signed: Bool = false,
                  token: LedgerThemeToken = .ink) -> Line {
            Line(symbol: standing.symbol, token: standing.token, text: text, amount: amount.map {
                LedgerUIFigure(signed ? abs($0) : $0, currency, prefix: !signed || $0 == 0 ? "" : $0 > 0 ? "+" : "−",
                               token: token, amountsVisible: amountsVisible)
            })
        }
        if let covered = assertions.coveredBy {
            return [line(.balanced(date: covered.date), String(localized: "\(LedgerAssertionDate.short(covered.date)) 的断言已核平本期"))]
        }
        guard let latest = assertions.latest else {
            return [line(.neverAsserted, String(localized: "从未断言，还不能确认这个余额"))]
        }
        let day = LedgerAssertionDate.short(latest.date)
        var lines = [line(latest.holds ? .balanced(date: latest.date) : .failed(difference: nil, currency: nil),
                          latest.holds ? String(localized: "\(day) 核平") : String(localized: "\(day) 断言"), amount: latest.amount)]
        if !latest.holds {
            lines.append(line(.failed(difference: nil, currency: nil), String(localized: "账本与断言的差额"),
                              amount: latest.difference, signed: true, token: .expense))
        }
        if assertions.transactionsSince > 0 {
            lines.append(line(.unverified(count: nil), String(localized: "此后 \(assertions.transactionsSince) 笔未核"),
                              amount: assertions.changeSince, signed: true))
        }
        return lines
    }
}

@MainActor
struct AccountDetailActions {
    var reconcile: () -> Void = {}
    var askPilot: () -> Void = {}
    var open: (LedgerTransaction) -> Void = { _ in }
    var loadMore: () -> Void = {}
    var menu: (LedgerTransaction) -> UIMenu? = { _ in nil }
}

@MainActor
final class AccountDetailController: LedgerUIEntriesController<AccountDetailItem, AccountDetailContent> {
    var actions = AccountDetailActions()
    /// The trend: Swift Charts, drawn by SwiftUI inside the summary.
    var trend: AnyView?
    /// The content's side margin.
    var margin: CGFloat = LedgerSpacing.lg {
        didSet { if margin != oldValue { redrawAll() } }
    }

    private lazy var summary = register(AccountDetailSummaryCell.self) { [weak self] cell, content, _ in
        guard let self, case .summary(let hero, let sideBySide) = content else { return }
        cell.hero.onReconcile = { [weak self] in self?.actions.reconcile() }
        cell.show(hero, trend: trend, sideBySide: sideBySide, insets: rowInsets(margin))
    }
    private lazy var pilot = register(UICollectionViewListCell.self) { [weak self] cell, _, _ in
        guard let self else { return }
        cell.backgroundConfiguration = .clear()
        let sides = rowInsets(margin)
        cell.contentConfiguration = UIHostingConfiguration {
            LedgerAskPilotRow(title: String(localized: "问 Pilot 这个账户")) { [weak self] in self?.actions.askPilot() }
        }
        .margins(.top, LedgerSpacing.md).margins(.bottom, 0).margins(.leading, sides.leading).margins(.trailing, sides.trailing)
    }
    private lazy var heading = register(AccountDetailHeadingCell.self) { [weak self] cell, content, _ in
        guard let self, case .heading(let count) = content else { return }
        cell.show(count: count, insets: rowInsets(margin))
    }
    private lazy var empty = register(AccountDetailEmptyCell.self) { [weak self] cell, _, _ in
        guard let self else { return }
        cell.show(insets: rowInsets(margin))
    }
    private lazy var day = register(AccountDetailDayCell.self) { [weak self] cell, content, _ in
        guard let self, case .day(let date) = content else { return }
        cell.show(date, insets: rowInsets(margin))
    }
    private lazy var assertion = register(AccountDetailAssertionCell.self) { [weak self] cell, content, _ in
        guard let self, case .assertion(let assertion) = content else { return }
        cell.show(assertion, insets: rowInsets(margin))
    }
    private lazy var row = register(AccountDetailRowCell.self) { [weak self] cell, content, _ in
        guard let self, case .row(let row) = content else { return }
        cell.show(row, stacked: typeSize.isAccessibilitySize, insets: rowInsets(margin))
    }
    private lazy var more = register(AccountDetailMoreCell.self) { [weak self] cell, content, _ in
        guard let self, case .more(let loading) = content else { return }
        cell.onTap = { [weak self] in self?.actions.loadMore() }
        cell.show(loading: loading, insets: rowInsets(margin))
    }
    private lazy var note = register(AccountDetailNoteCell.self) { [weak self] cell, content, _ in
        guard let self, case .note(let text) = content else { return }
        cell.show(text, insets: rowInsets(margin))
    }

    override var foot: CGFloat { LedgerSpacing.lg + LedgerSpacing.xxl }

    /// Another period or another page of history lands as it is.
    override func animatesChange(from last: [AccountDetailItem: AccountDetailContent],
                                 to next: [AccountDetailItem: AccountDetailContent]) -> Bool { false }

    override func prepareCells() {
        _ = (summary, pilot, heading, empty, day)
        _ = (assertion, row, more, note)
    }

    override func cell(at index: IndexPath, for item: AccountDetailItem) -> UICollectionViewCell {
        switch item {
        case .summary: collection.dequeueConfiguredReusableCell(using: summary, for: index, item: item)
        case .pilot: collection.dequeueConfiguredReusableCell(using: pilot, for: index, item: item)
        case .heading: collection.dequeueConfiguredReusableCell(using: heading, for: index, item: item)
        case .empty: collection.dequeueConfiguredReusableCell(using: empty, for: index, item: item)
        case .day: collection.dequeueConfiguredReusableCell(using: day, for: index, item: item)
        case .assertion: collection.dequeueConfiguredReusableCell(using: assertion, for: index, item: item)
        case .row: collection.dequeueConfiguredReusableCell(using: row, for: index, item: item)
        case .more: collection.dequeueConfiguredReusableCell(using: more, for: index, item: item)
        case .note: collection.dequeueConfiguredReusableCell(using: note, for: index, item: item)
        }
    }

    // MARK: Taps and menus

    override func opens(_ item: AccountDetailItem) -> Bool {
        guard case .row(let row)? = content(of: item) else { return false }
        return row.enabled
    }

    override func open(_ item: AccountDetailItem) {
        guard case .row(let row)? = content(of: item) else { return }
        LedgerFeedback.light()
        actions.open(row.row.transaction)
    }

    override func menu(for item: AccountDetailItem) -> UIMenu? {
        guard case .row(let row)? = content(of: item), row.enabled else { return nil }
        return actions.menu(row.row.transaction)
    }

    override func willShow(_ item: AccountDetailItem) {
        if case .more(loading: false)? = content(of: item) { actions.loadMore() }
    }
}

// MARK: - Balance and trend

/// The balance card and the trend: one above the other, or side by side
/// where the page is wide enough.
@MainActor
private final class AccountDetailSummaryCell: UICollectionViewListCell {
    let hero = AccountDetailHero()
    private let pair: UIStackView
    private var trend: (UIView & UIContentView)?
    private var heroWidth: NSLayoutConstraint!
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        pair = LedgerUI.stack([hero], spacing: LedgerSpacing.md)
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        heroWidth = hero.widthAnchor.constraint(equalToConstant: 320)
        pins = LedgerUIPins(pair, in: contentView, top: LedgerSpacing.lg)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: AccountDetailHeroContent, trend view: AnyView?, sideBySide: Bool, insets: NSDirectionalEdgeInsets) {
        hero.show(content)
        let configuration = UIHostingConfiguration { view }.margins(.all, 0)
        if let trend {
            trend.configuration = configuration
        } else {
            let made = configuration.makeContentView()
            pair.addArrangedSubview(made)
            trend = made
        }
        pair.axis = sideBySide ? .horizontal : .vertical
        pair.alignment = sideBySide ? .top : .fill
        pair.spacing = sideBySide ? LedgerSpacing.lg : LedgerSpacing.md
        heroWidth.isActive = sideBySide
        pins.set(insets)
    }
}

/// A name and its figure, which VoiceOver reads as one; tests still find both.
@MainActor
private final class AccountDetailPart: UIStackView {
    override var automationElements: [Any]? {
        get { arrangedSubviews }
        set {}
    }
}

@MainActor
private final class AccountDetailHero: UIView {
    var onReconcile: () -> Void = {}

    private let symbol = UIImageView()
    private let title = UILabel()
    private let subtitle = UILabel()
    private let state = UILabel()
    private let statePill: LedgerUIWell
    private let balanceTitle = UILabel()
    private let balance = UILabel()
    private let arrow = UIImageView()
    private let change = UILabel()
    private let changePill = LedgerUIWell(color: .clear, radius: nil)
    private let openingTitle = UILabel()
    private let opening = UILabel()
    private let openingLine: AccountDetailPart
    private let assertions = UIStackView()
    private let assertionBlock: UIStackView
    private let main = UIView()
    private var mainButton: UIButton?
    private let path = LedgerAgentRowText()
    private let small = UIButton(type: .custom)

    init() {
        statePill = LedgerUIWell(color: .ledgerThemed(.page), radius: nil)
        openingLine = AccountDetailPart(arrangedSubviews: [openingTitle, opening])
        openingLine.spacing = 4
        openingLine.alignment = .firstBaseline
        assertions.axis = .vertical
        assertions.spacing = 8
        let rule = LedgerUI.padded(LedgerUIRule(), UIEdgeInsets(top: 16, left: 0, bottom: 16, right: 0))
        assertionBlock = LedgerUI.stack([rule, assertions, main])
        super.init(frame: .zero)
        backgroundColor = .ledgerThemed(.sunken)
        layer.cornerRadius = LedgerRound.card
        layer.cornerCurve = .continuous

        let tile = LedgerUIWell(color: .ledgerThemed(.page), radius: LedgerRound.small)
        symbol.contentMode = .center
        symbol.tintColor = .ledgerThemed(.ink)
        center(symbol, in: tile)
        title.numberOfLines = 2
        subtitle.numberOfLines = 1
        fill(statePill, with: state, horizontal: 10, height: 24)
        for view in [statePill, state] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let head = LedgerUI.stack([tile, LedgerUI.stack([title, subtitle], spacing: 2), statePill], axis: .horizontal,
                                  spacing: LedgerSpacing.md, alignment: .center)

        balance.numberOfLines = 1
        balance.adjustsFontSizeToFitWidth = true
        balance.minimumScaleFactor = 0.5

        let changeLine = LedgerUI.stack([arrow, change], axis: .horizontal, spacing: 3, alignment: .center)
        fill(changePill, with: changeLine, horizontal: 9, height: 24)
        changePill.isAccessibilityElement = true
        changePill.accessibilityTraits = .staticText
        openingLine.isAccessibilityElement = true
        for view in [arrow, change, openingTitle, opening] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
        }
        let period = LedgerUI.stack([changePill, openingLine, LedgerUI.spacer()], axis: .horizontal, spacing: LedgerSpacing.sm, alignment: .center)

        path.textContainer.maximumNumberOfLines = 2
        path.textContainer.lineBreakMode = .byTruncatingTail
        path.setContentHuggingPriority(.defaultLow, for: .horizontal)
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        small.addAction(UIAction { [weak self] _ in
            LedgerFeedback.light()
            self?.onReconcile()
        }, for: .touchUpInside)
        small.accessibilityLabel = String(localized: "校对余额")
        small.setContentHuggingPriority(.required, for: .horizontal)
        small.setContentCompressionResistancePriority(.required, for: .horizontal)
        let foot = LedgerUI.stack([path, small], axis: .horizontal, spacing: LedgerSpacing.md, alignment: .center)

        let lastRule = LedgerUIRule()
        let column = LedgerUI.stack([head, balanceTitle, balance, period, assertionBlock, lastRule, foot])
        column.setCustomSpacing(24, after: head)
        column.setCustomSpacing(2, after: balanceTitle)
        column.setCustomSpacing(10, after: balance)
        column.setCustomSpacing(18, after: assertionBlock)
        column.setCustomSpacing(6, after: lastRule)
        self.column = column
        self.period = period
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 40),
            tile.heightAnchor.constraint(equalToConstant: 40),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private var column: UIStackView!
    private var period: UIView!

    private func center(_ view: UIView, in box: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        view.centerXAnchor.constraint(equalTo: box.centerXAnchor).isActive = true
        view.centerYAnchor.constraint(equalTo: box.centerYAnchor).isActive = true
    }

    private func fill(_ box: UIView, with view: UIView, horizontal: CGFloat, height: CGFloat) {
        center(view, in: box)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: horizontal),
            view.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: height),
        ])
    }

    func show(_ content: AccountDetailHeroContent) {
        let note = LedgerUI.font(LedgerType.note), noteMedium = LedgerUI.font(LedgerType.note, .medium)
        symbol.image = LedgerAgentRowType.symbol(content.symbol, size: 17, weight: .medium)
        LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
        LedgerUI.set(subtitle, content.subtitle, font: note, color: .ledgerThemed(.meta))
        statePill.isHidden = content.state == nil
        LedgerUI.set(state, content.state ?? "", font: noteMedium, color: .ledgerThemed(.secondary))

        LedgerUI.set(balanceTitle, content.balanceTitle, font: noteMedium, color: .ledgerThemed(.meta))
        balance.attributedText = LedgerUI.total(content.balance, content.currency, size: LedgerType.hero, currencyScale: 0.65,
                                                tracking: -0.8, amountsVisible: content.amountsVisible)
        balance.accessibilityLabel = content.amountsVisible
            ? MoneyText.format(minorUnits: content.balance, currency: content.currency) : String(localized: "金额已隐藏")

        let up = content.change > 0
        let color = UIColor.ledgerThemed(up ? .income : .secondary)
        arrow.image = LedgerAgentRowType.symbol(up ? "arrow.up.right" : content.change < 0 ? "arrow.down.right" : "equal",
                                                size: 10, weight: .semibold)
        arrow.tintColor = color
        let moved = LedgerUIFigure(abs(content.change), content.currency, prefix: up ? "+" : content.change < 0 ? "−" : "",
                                   amountsVisible: content.amountsVisible)
        LedgerUI.set(change, moved.text, font: noteMedium.ledgerMonospacedDigits, color: color)
        changePill.backgroundColor = UIColor { color.resolvedColor(with: $0).withAlphaComponent(0.12) }
        changePill.accessibilityLabel = String(localized: "期间变化")
        changePill.accessibilityValue = moved.spoken
        let before = LedgerUIFigure(content.opening, content.currency, amountsVisible: content.amountsVisible)
        LedgerUI.set(openingTitle, String(localized: "期初"), font: note, color: .ledgerThemed(.meta))
        LedgerUI.set(opening, before.text, font: note.ledgerMonospacedDigits, color: .ledgerThemed(.secondary))
        openingLine.accessibilityLabel = LedgerUI.spoken([String(localized: "期初"), before.spoken])

        assertionBlock.isHidden = content.lines == nil
        // A hidden block takes its spacing with it.
        column.setCustomSpacing(content.lines == nil ? 18 : 0, after: period)
        assertions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for line in content.lines ?? [] { assertions.addArrangedSubview(Self.line(line)) }
        showMain(content.lines != nil && content.reconcile == .main)

        path.attributedText = NSAttributedString(string: content.path, attributes: [
            .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.meta),
        ])
        // Read as text, not as the contents of a nameless field.
        path.accessibilityLabel = content.path
        path.accessibilityValue = ""
        small.isHidden = content.reconcile != .small
        var configuration = UIButton.Configuration.plain()
        configuration.attributedTitle = AttributedString(String(localized: "校对"), attributes: AttributeContainer([
            .font: noteMedium, .foregroundColor: UIColor.ledgerThemed(.ink),
        ]))
        configuration.image = UIImage(systemName: "checkmark.seal", withConfiguration: UIImage.SymbolConfiguration(font: noteMedium))
        configuration.imagePadding = 8
        configuration.baseForegroundColor = .ledgerThemed(.ink)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        configuration.background.backgroundColor = .ledgerThemed(.page)
        configuration.background.backgroundInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        configuration.cornerStyle = .capsule
        small.configuration = configuration
        smallHeight.isActive = true
    }

    private lazy var smallHeight = small.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)

    /// 核对当前余额, filled, across the card.
    private func showMain(_ shown: Bool) {
        mainButton?.removeFromSuperview()
        mainButton = nil
        main.isHidden = !shown
        guard shown else { return }
        let button = LedgerUI.capsule(String(localized: "核对当前余额"), font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.onFill),
                                      fill: .ledgerThemed(.fill), height: 48, horizontal: 18) { [weak self] in self?.onReconcile() }
        button.accessibilityIdentifier = "account-reconcile"
        button.translatesAutoresizingMaskIntoConstraints = false
        main.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: main.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: main.trailingAnchor),
            button.topAnchor.constraint(equalTo: main.topAnchor, constant: 16),
            button.bottomAnchor.constraint(equalTo: main.bottomAnchor),
        ])
        mainButton = button
    }

    private static func line(_ line: AccountDetailHeroContent.Line) -> UIView {
        let font = LedgerUI.font(LedgerType.body).ledgerMonospacedDigits
        let text = LedgerUI.label(line.text, font: font, color: .ledgerThemed(line.token), lines: 2)
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var views: [UIView] = [LedgerUI.symbol(line.symbol, size: 13, weight: .medium, color: .ledgerThemed(line.token)), text]
        if let amount = line.amount {
            let figure = LedgerUI.label(amount.text, font: font, color: .ledgerThemed(amount.token), lines: 1)
            figure.setContentHuggingPriority(.required, for: .horizontal)
            figure.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
            views.append(figure)
        }
        let row = LedgerUI.stack(views, axis: .horizontal, spacing: 6, alignment: .center)
        row.isAccessibilityElement = true
        row.accessibilityLabel = LedgerUI.spoken([line.text, line.amount?.spoken ?? ""])
        return row
    }
}

// MARK: - History

/// 账户流水 and how many.
@MainActor
private final class AccountDetailHeadingCell: UICollectionViewListCell {
    private let title = UILabel()
    private let count = UILabel()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        title.accessibilityTraits = .header
        let row = LedgerUI.stack([title, LedgerUI.spacer(), count], axis: .horizontal, spacing: 8, alignment: .firstBaseline)
        pins = LedgerUIPins(row, in: contentView, top: LedgerSpacing.md * 2, bottom: LedgerSpacing.md)
    }

    required init?(coder: NSCoder) { nil }

    func show(count: Int, insets: NSDirectionalEdgeInsets) {
        LedgerUI.set(title, String(localized: "账户流水"), font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
        LedgerUI.set(self.count, String(localized: "\(count) 笔"), font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits,
                     color: .ledgerThemed(.meta))
        pins.set(insets)
    }
}

@MainActor
private final class AccountDetailEmptyCell: UICollectionViewListCell {
    private let text = UILabel()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        text.numberOfLines = 0
        let column = LedgerUI.stack([LedgerUI.symbol("tray", size: 22, color: .ledgerThemed(.meta)), text],
                                    spacing: LedgerSpacing.sm, alignment: .center)
        pins = LedgerUIPins(column, in: contentView, top: 40, bottom: 40)
    }

    required init?(coder: NSCoder) { nil }

    func show(insets: NSDirectionalEdgeInsets) {
        LedgerUI.set(text, String(localized: "这个账户暂无关联流水。"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
        text.textAlignment = .center
        pins.set(insets)
    }
}

/// A day in the account's history: date and weekday, then a rule to the edge,
/// as 流水's day headings read.
@MainActor
private final class AccountDetailDayCell: UICollectionViewListCell {
    private let label = UILabel()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
        label.accessibilityTraits = .header
        let row = LedgerUI.stack([label, LedgerUIRule()], axis: .horizontal, spacing: 10, alignment: .center)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 20).isActive = true
        pins = LedgerUIPins(row, in: contentView, top: 12, bottom: 2)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ date: String, insets: NSDirectionalEdgeInsets) {
        let parts = Self.parts(date)
        let text = NSMutableAttributedString(string: parts.date, attributes: [
            .font: LedgerAgentRowType.font(LedgerType.note, .semibold, relativeTo: .caption1).ledgerMonospacedDigits,
            .foregroundColor: UIColor.ledgerThemed(.secondary),
        ])
        text.append(NSAttributedString(string: " " + parts.weekday, attributes: [
            .font: LedgerAgentRowType.font(LedgerType.note, relativeTo: .caption1), .foregroundColor: UIColor.ledgerThemed(.meta),
        ]))
        label.attributedText = text
        pins.set(insets)
    }

    private static func parts(_ date: String) -> (date: String, weekday: String) {
        guard let day = LedgerDateRange.parse(date) else { return (date, "") }
        let components = LedgerDateRange.calendar.dateComponents([.year, .month, .day, .weekday], from: day)
        guard let year = components.year, let month = components.month, let dayNumber = components.day,
              let weekday = components.weekday else { return (date, "") }
        let thisYear = LedgerDateRange.calendar.component(.year, from: Date())
        let label = year == thisYear
            ? String(format: "%02d/%02d", month, dayNumber)
            : String(format: "%d/%02d/%02d", year, month, dayNumber)
        return (label, LedgerDateLabel.weekday(number: weekday))
    }
}

/// An assertion in the account's history, at the point it vouches for:
/// everything below it. The latest one stands out; older ones are a quiet line.
@MainActor
private final class AccountDetailAssertionCell: UICollectionViewListCell {
    private let symbol = LedgerUI.symbol("checkmark.circle.fill", size: 14, color: .clear)
    private let title = UILabel()
    private let detail = UILabel()
    private let amount = UILabel()
    private let ground = LedgerUIWell(color: .clear, radius: LedgerRound.inset)
    private let height: NSLayoutConstraint
    private var inner: LedgerUIPins!
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        height = ground.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        title.numberOfLines = 0
        let words = LedgerUI.stack([title, detail], spacing: 2)
        for view in [title, detail] { view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        amount.setContentHuggingPriority(.required, for: .horizontal)
        amount.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
        inner = LedgerUIPins(LedgerUI.stack([symbol, words, amount], axis: .horizontal, spacing: 10, alignment: .center), in: ground)
        height.isActive = true
        pins = LedgerUIPins(ground, in: contentView, top: 8)
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: AccountDetailContent.Assertion, insets: NSDirectionalEdgeInsets) {
        let assertion = content.assertion, latest = content.isLatest
        let token: LedgerThemeToken = assertion.holds ? .income : .expense
        let tint = UIColor.ledgerThemed(token)
        let note = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
        let strong = LedgerUI.font(latest ? LedgerType.body : LedgerType.note, .medium).ledgerMonospacedDigits
        symbol.image = LedgerAgentRowType.symbol(assertion.holds ? "checkmark.circle.fill" : "exclamationmark.circle.fill",
                                                 size: latest ? 18 : 14, weight: .medium)
        symbol.tintColor = tint
        let name = String(localized: "\(LedgerAssertionDate.short(assertion.date)) 余额断言")
        LedgerUI.set(title, name, font: strong, color: tint)

        var words = "", spoken = ""
        if !assertion.holds {
            let book = LedgerUIFigure(assertion.computedBalance, content.currency, amountsVisible: content.amountsVisible)
            words = String(localized: "账本是") + " " + book.text + " " + String(localized: "，差额在这之前")
            spoken = String(localized: "账本是") + book.spoken + String(localized: "，差额在这之前")
        } else if latest {
            words = content.transactionsSince > 0
                ? String(localized: "以上 \(content.transactionsSince) 笔未核，以下已核平") : String(localized: "以下已核平")
            spoken = words
        }
        detail.isHidden = words.isEmpty
        detail.numberOfLines = assertion.holds ? 0 : 1
        LedgerUI.set(detail, words, font: note, color: .ledgerThemed(.secondary))

        let figure = LedgerUIFigure(assertion.amount, content.currency, amountsVisible: content.amountsVisible)
        LedgerUI.set(amount, figure.text, font: strong, color: tint)
        let filled = latest || !assertion.holds
        ground.backgroundColor = filled ? UIColor { tint.resolvedColor(with: $0).withAlphaComponent(0.1) } : .clear
        height.constant = latest ? 56 : 36
        inner.set(NSDirectionalEdgeInsets(top: 0, leading: filled ? 14 : 0, bottom: 0, trailing: filled ? 14 : 0))
        pins.set(insets)
        accessibilityIdentifier = "account-assertion-" + assertion.date
        accessibilityLabel = LedgerUI.spoken([name, spoken, figure.spoken])
    }
}

/// A transaction as the account sees it: what it was, how it moved the
/// balance, and where that left it.
@MainActor
private final class AccountDetailRowCell: UICollectionViewListCell {
    private let title = UILabel()
    private let category = UILabel()
    private let note = UILabel()
    private let tagMark = LedgerUI.symbol("tag", size: 10, color: .tertiaryLabel)
    private let context: UIStackView
    private let amount = UILabel()
    private let balance = UILabel()
    private let figures: UIStackView
    private let columns: UIStackView
    /// As wide as its words: the rest of the line is the title's.
    private let figuresWidth: NSLayoutConstraint
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        context = LedgerUI.stack([category, note, tagMark, LedgerUI.spacer()], axis: .horizontal, spacing: 4, alignment: .center)
        let words = LedgerUI.stack([title, context], spacing: 3)
        figures = LedgerUI.stack([amount, balance], spacing: 3, alignment: .trailing)
        columns = LedgerUI.stack([words, figures], axis: .horizontal, spacing: LedgerSpacing.md, alignment: .top)
        figuresWidth = figures.widthAnchor.constraint(equalToConstant: 0)
        super.init(frame: frame)
        title.numberOfLines = 2
        category.setContentHuggingPriority(.required, for: .horizontal)
        category.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        figuresWidth.priority = .init(999)
        let rule = LedgerUIRule()
        let body = UIView()
        for view in [columns, rule] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
        }
        NSLayoutConstraint.activate([
            columns.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            columns.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            columns.topAnchor.constraint(equalTo: body.topAnchor, constant: 11),
            columns.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -11),
            rule.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])
        pins = LedgerUIPins(body, in: contentView)
        spinner.hidesWhenStopped = true
        spinner.accessibilityLabel = String(localized: "正在读取交易")
        spinner.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            spinner.centerYAnchor.constraint(equalTo: body.centerYAnchor),
        ])
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: AccountDetailContent.Row, stacked: Bool, insets: NSDirectionalEdgeInsets) {
        let row = content.row, transaction = row.transaction
        let name = !row.payee.isEmpty ? row.payee : !row.narration.isEmpty ? row.narration : String(localized: "未命名交易")
        let small = LedgerUI.font(LedgerType.note)
        LedgerUI.set(title, name, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
        title.lineBreakMode = .byTruncatingTail
        category.numberOfLines = stacked ? 0 : 1
        LedgerUI.set(category, content.category, font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.secondary))
        let said = transaction.payee.isEmpty ? "" : transaction.narration
        note.isHidden = said.isEmpty
        LedgerUI.set(note, "· " + said, font: small, color: .secondaryLabel)
        let tags = (transaction.tags ?? []).map { "#\($0)" }.joined(separator: " ")
        tagMark.isHidden = tags.isEmpty

        // As in 流水: only money in takes colour, money out keeps ink and a minus.
        let change = LedgerUIFigure(abs(row.change), content.currency, prefix: row.change > 0 ? "+" : row.change < 0 ? "−" : "",
                                    amountsVisible: content.amountsVisible)
        let left = LedgerUIFigure(row.balance, content.currency, amountsVisible: content.amountsVisible)
        let strong = LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits
        LedgerUI.set(amount, change.text, font: strong, color: .ledgerThemed(row.change > 0 ? .income : .ink))
        LedgerUI.set(balance, String(localized: "余额") + " " + left.text, font: small.ledgerMonospacedDigits, color: .ledgerThemed(.meta))
        figuresWidth.constant = ceil(max(amount.intrinsicContentSize.width, balance.intrinsicContentSize.width)) + 1

        // At the accessibility sizes the figures go under the words.
        figuresWidth.isActive = !stacked
        columns.axis = stacked ? .vertical : .horizontal
        columns.alignment = stacked ? .fill : .top
        columns.spacing = stacked ? 8 : LedgerSpacing.md
        figures.alignment = stacked ? .leading : .trailing
        context.axis = stacked ? .vertical : .horizontal
        context.alignment = stacked ? .leading : .center
        context.spacing = stacked ? 2 : 4

        if content.preparing { spinner.startAnimating() } else { spinner.stopAnimating() }
        pins.set(insets)
        category.accessibilityIdentifier = "transaction-category-\(transaction.source.line)"
        accessibilityIdentifier = "account-history-row-" + transaction.id
        accessibilityLabel = LedgerUI.spoken([name, content.category, note.isHidden ? "" : note.text ?? "", tags,
                                              change.spoken, String(localized: "余额"), left.spoken])
        accessibilityTraits = content.enabled ? .button : [.button, .notEnabled]
    }

    /// Shrinks a little under a touch (`PressScaleButtonStyle`).
    override func updateConfiguration(using state: UICellConfigurationState) {
        backgroundConfiguration = .clear()
        let pressed = state.isHighlighted
        let still = UIAccessibility.isReduceMotionEnabled
        UIView.animate(withDuration: still ? 0 : 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.contentView.alpha = pressed ? 0.88 : 1
            self.contentView.transform = pressed && !still ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity
        }
    }

    /// VoiceOver reads the row as one button; tests still find its parts.
    override var automationElements: [Any]? {
        get { [title, category, note, amount, balance].filter { !$0.isHidden } }
        set {}
    }
}

/// Tail of the history. Appearing appends the next window in place, so the
/// reader keeps its position; tapping retries a stalled fetch.
@MainActor
private final class AccountDetailMoreCell: UICollectionViewListCell {
    var onTap: () -> Void = {}
    private let button = UIButton()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        button.accessibilityIdentifier = "account-history-load-more"
        button.addAction(UIAction { [weak self] _ in self?.onTap() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        pins = LedgerUIPins(button, in: contentView, top: LedgerSpacing.md + LedgerSpacing.sm)
    }

    required init?(coder: NSCoder) { nil }

    func show(loading: Bool, insets: NSDirectionalEdgeInsets) {
        var configuration = UIButton.Configuration.plain()
        configuration.attributedTitle = AttributedString(
            loading ? String(localized: "正在加载更多流水…") : String(localized: "继续加载"),
            attributes: AttributeContainer([.font: UIFont.preferredFont(forTextStyle: .footnote),
                                            .foregroundColor: UIColor.ledgerThemed(.secondary)]))
        configuration.image = LedgerAgentRowType.symbol("arrow.down.circle", size: 14)
        configuration.showsActivityIndicator = loading
        configuration.imagePadding = 8
        configuration.baseForegroundColor = .ledgerThemed(.secondary)
        button.configuration = configuration
        button.isUserInteractionEnabled = !loading
        button.accessibilityLabel = loading ? String(localized: "正在加载更多账户流水") : String(localized: "继续加载更多账户流水")
        pins.set(insets)
    }
}

@MainActor
private final class AccountDetailNoteCell: UICollectionViewListCell {
    private let label = UILabel()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        label.numberOfLines = 0
        pins = LedgerUIPins(label, in: contentView, top: LedgerSpacing.md + LedgerSpacing.sm)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: String, insets: NSDirectionalEdgeInsets) {
        LedgerUI.set(label, text, font: .preferredFont(forTextStyle: .footnote), color: .ledgerThemed(.secondary))
        label.textAlignment = .center
        pins.set(insets)
    }
}
#endif
