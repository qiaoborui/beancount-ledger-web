#if os(iOS)
import SwiftUI
import UIKit

// 账户's list in UIKit. `AccountsView` keeps the page's state, bar and sheets
// and says what each row holds; this draws the rows and says what was tapped.

/// One row's place in the list.
enum AccountListItem: Hashable {
    /// The list beside a detail opens with this row (`AccountsView`'s split).
    case overview
    case worth, trend, range, filters
    case group(String)
    case account(String)
    case empty
}

/// What a row is drawn with. A row is drawn again only when this changes.
enum AccountListContent: Equatable {
    case worth(Worth)
    case trend(Trend)
    case range(NetWorthTrendRange)
    case filters([LedgerUIFilterBar.Item], sidebar: Bool)
    case group(Group)
    case row(Row)
    case empty

    struct Worth: Equatable {
        var title: String
        var minorUnits: Int
        var currency: String
        var subtotal: String
        var amountsVisible: Bool
    }

    struct Trend: Equatable {
        var points: [LedgerNetWorthPoint]
        var currency: String
        var amountsVisible: Bool
    }

    struct Group: Equatable {
        var title: String
        var amount: String
        var share: String?
        var expanded: Bool
        /// On the page beside a detail, not a card.
        var sidebar: Bool
    }

    /// An account, or the overview.
    struct Row: Equatable {
        struct Figure: Equatable {
            var text: String
            var spoken: String
            var token: LedgerThemeToken = .ink
        }

        /// Where the row sits: in a group's card, or on the page beside a
        /// detail, on a ground while it is the one shown there.
        enum Place: Equatable {
            case card(last: Bool)
            case sidebar(selected: Bool)
        }

        var identifier: String
        var symbol: String
        var title: String
        var note = ""
        /// The standing's own symbol, before the note.
        var noteSymbol: String?
        var noteToken: LedgerThemeToken = .meta
        var amount: Figure
        var amountIsMedium = false
        /// The balance could not be valued: the words are set small.
        var amountIsNote = false
        var second: Figure?
        var place: Place
        var minHeight: CGFloat
    }
}

struct AccountListEntry: Equatable {
    var item: AccountListItem
    var content: AccountListContent
}

@MainActor
struct AccountListActions {
    var toggleAmounts: () -> Void = {}
    var selectRange: (NetWorthTrendRange) -> Void = { _ in }
    var selectFilter: (Int) -> Void = { _ in }
    var openOverview: () -> Void = {}
    var toggleGroup: (String) -> Void = { _ in }
    /// By `AccountBalanceRow.id`.
    var open: (String) -> Void = { _ in }
    var reconcile: (String) -> Void = { _ in }
}

@MainActor
final class AccountListController: LedgerUIPlainListController {
    fileprivate enum Section { case all }

    var actions = AccountListActions()
    /// An account can be reconciled: not in a ledger that is only read.
    var canReconcile = true
    private var contents: [AccountListItem: AccountListContent] = [:]
    private var order: [AccountListItem] = []
    private var textSize: CGFloat = 0
    private var typeSize: DynamicTypeSize?
    private var sides: NSDirectionalEdgeInsets?
    private let reveals = LedgerChartRevealMemory()
    private var source: UICollectionViewDiffableDataSource<Section, AccountListItem>!

    override func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] _, environment in
            var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
            configuration.showsSeparators = false
            configuration.headerTopPadding = 0
            configuration.backgroundColor = .clear
            configuration.trailingSwipeActionsConfigurationProvider = { [weak self] in self?.trailingSwipe($0) }
            let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
            // Rows run edge to edge; their content keeps clear of the sides.
            section.contentInsetsReference = .none
            return section
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.selfSizingInvalidation = .enabledIncludingConstraints
        collection.accessibilityIdentifier = "accounts-list"
        makeSource()
    }

    private func makeSource() {
        let worth = UICollectionView.CellRegistration<AccountListWorthCell, AccountListItem> { [weak self] cell, _, item in
            guard let self, case .worth(let content)? = contents[item] else { return }
            cell.onEye = { [weak self] in self?.actions.toggleAmounts() }
            cell.show(content, insets: rowInsets(0))
        }
        let range = UICollectionView.CellRegistration<AccountListRangeCell, AccountListItem> { [weak self] cell, _, item in
            guard let self, case .range(let selected)? = contents[item] else { return }
            cell.onSelect = { [weak self] in self?.actions.selectRange($0) }
            cell.show(selected, insets: rowInsets(LedgerSpace.card))
        }
        let filters = UICollectionView.CellRegistration<AccountListFilterCell, AccountListItem> { [weak self] cell, _, item in
            guard let self, case .filters(let items, let sidebar)? = contents[item] else { return }
            cell.onSelect = { [weak self] in self?.actions.selectFilter($0) }
            cell.show(items, sidebar: sidebar, insets: rowInsets(0))
        }
        let group = UICollectionView.CellRegistration<AccountListGroupCell, AccountListItem> { [weak self] cell, _, item in
            guard let self, case .group(let content)? = contents[item], case .group(let id) = item else { return }
            cell.accessibilityIdentifier = "account-group-\(id)"
            cell.show(content, insets: rowInsets(AccountListCard.margin))
        }
        let row = UICollectionView.CellRegistration<AccountListRowCell, AccountListItem> { [weak self] cell, _, item in
            guard let self, case .row(let content)? = contents[item] else { return }
            cell.show(content, insets: rowInsets(AccountListCard.margin))
        }
        let hosted = UICollectionView.CellRegistration<UICollectionViewListCell, AccountListItem> { [weak self] cell, _, item in
            self?.fillHosted(cell, item)
        }
        source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, index, item in
            switch item {
            case .worth: collection.dequeueConfiguredReusableCell(using: worth, for: index, item: item)
            case .range: collection.dequeueConfiguredReusableCell(using: range, for: index, item: item)
            case .filters: collection.dequeueConfiguredReusableCell(using: filters, for: index, item: item)
            case .group: collection.dequeueConfiguredReusableCell(using: group, for: index, item: item)
            case .overview, .account: collection.dequeueConfiguredReusableCell(using: row, for: index, item: item)
            case .trend, .empty: collection.dequeueConfiguredReusableCell(using: hosted, for: index, item: item)
            }
        }
    }

    /// What SwiftUI still draws: the chart (Swift Charts) and the empty state.
    private func fillHosted(_ cell: UICollectionViewListCell, _ item: AccountListItem) {
        cell.backgroundConfiguration = .clear()
        let sides = rowInsets(0)
        switch contents[item] {
        case .trend(let trend):
            cell.contentConfiguration = UIHostingConfiguration {
                AccountsNetWorthChart(points: trend.points, currency: trend.currency, amountsVisible: trend.amountsVisible)
                    .frame(height: 168)
                    .frame(maxWidth: .infinity)
                    .environment(\.ledgerChartRevealMemory, reveals)
                    .ledgerAnimation(LedgerMotion.segment, value: trend)
            }
            .margins(.vertical, 0).margins(.leading, sides.leading + 20).margins(.trailing, sides.trailing + 12)
        case .empty:
            cell.contentConfiguration = UIHostingConfiguration {
                BalancedEmptyState(glyph: "building.columns", title: String(localized: "暂无账户"),
                                   detail: String(localized: "当前筛选分类下暂无账户。"))
            }
            .margins(.vertical, 15).margins(.leading, sides.leading + 20).margins(.trailing, sides.trailing + 20)
        default: break
        }
    }

    // MARK: Showing the page

    func show(_ entries: [AccountListEntry], textSize: CGFloat, typeSize: DynamicTypeSize) {
        let first = self.typeSize == nil
        let textChanged = textSize != self.textSize || typeSize != self.typeSize
        self.textSize = textSize
        self.typeSize = typeSize
        // The data source stops on an identity given twice.
        var next: [AccountListItem: AccountListContent] = [:]
        var order: [AccountListItem] = []
        for entry in entries where next.updateValue(entry.content, forKey: entry.item) == nil { order.append(entry.item) }
        let last = contents
        let structureChanged = order != self.order
        contents = next
        self.order = order

        var snapshot = NSDiffableDataSourceSnapshot<Section, AccountListItem>()
        snapshot.appendSections([.all])
        snapshot.appendItems(order)
        if first || textChanged {
            // Every height changes with the text.
            source.applySnapshotUsingReloadData(snapshot)
            return
        }
        let redrawn = order.filter { last[$0] != nil && last[$0] != next[$0] }
        guard structureChanged || !redrawn.isEmpty else { return }
        snapshot.reconfigureItems(redrawn)
        let moves = structureChanged && !UIAccessibility.isReduceMotionEnabled && view.window != nil
        source.apply(snapshot, animatingDifferences: moves)
    }

    override func sideInsetsChanged() {
        let next = rowInsets(0)
        guard next != sides, source != nil else { return }
        sides = next
        guard !order.isEmpty else { return }
        var snapshot = source.snapshot()
        snapshot.reconfigureItems(order)
        source.apply(snapshot, animatingDifferences: false)
    }

    // MARK: Taps, menus and swipes

    // The delegate's optional methods carry their selectors: the superclass
    // is the one that says it is the delegate.

    private func opens(_ index: IndexPath) -> Bool {
        switch source.itemIdentifier(for: index) {
        case .overview, .group, .account: true
        default: false
        }
    }

    private func account(at index: IndexPath) -> String? {
        guard case .account(let id)? = source.itemIdentifier(for: index) else { return nil }
        return id
    }

    @objc(collectionView:shouldHighlightItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool { opens(indexPath) }

    @objc(collectionView:shouldSelectItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool { opens(indexPath) }

    @objc(collectionView:didSelectItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        switch source.itemIdentifier(for: indexPath) {
        case .overview: actions.openOverview()
        case .group(let id): actions.toggleGroup(id)
        case .account(let id): actions.open(id)
        default: break
        }
    }

    @objc(collectionView:contextMenuConfigurationForItemsAtIndexPaths:point:)
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let id = account(at: indexPaths[0]) else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            let action = UIAction(title: String(localized: "校对余额 (对账)"), image: UIImage(systemName: "checkmark.seal"),
                                  attributes: self?.canReconcile == true ? [] : .disabled) { [weak self] _ in
                self?.actions.reconcile(id)
            }
            return UIMenu(children: [action])
        }
    }

    private func trailingSwipe(_ index: IndexPath) -> UISwipeActionsConfiguration? {
        guard canReconcile, let id = account(at: index) else { return nil }
        let action = UIContextualAction(style: .normal, title: String(localized: "校对余额")) { [weak self] _, _, done in
            done(true)
            self?.actions.reconcile(id)
        }
        action.image = UIImage(systemName: "checkmark.seal")
        action.backgroundColor = .ledgerThemed(.fill)
        let configuration = UISwipeActionsConfiguration(actions: [action])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }
}

// MARK: - Grounds

private enum AccountListCard {
    /// A card's outer margin, its content's inner one, and the gap above it.
    static let margin: CGFloat = 20
    static let padding: CGFloat = 16
    static let gap: CGFloat = 8
    static let icon: CGFloat = 36
    static let iconSpacing: CGFloat = 12
}

/// What is under a row: part of a group's card, or the shown account's fill.
@MainActor
private final class AccountListGround: UIView {
    private let plate = UIView()
    /// Square off the plate's foot while rows follow it, so the rounded
    /// corners go and come back with those rows.
    private let feet = [UIView(), UIView()]
    private var leading, trailing, top, bottom: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        plate.layer.cornerCurve = .continuous
        plate.translatesAutoresizingMaskIntoConstraints = false
        addSubview(plate)
        leading = plate.leadingAnchor.constraint(equalTo: leadingAnchor)
        trailing = trailingAnchor.constraint(equalTo: plate.trailingAnchor)
        top = plate.topAnchor.constraint(equalTo: topAnchor)
        bottom = bottomAnchor.constraint(equalTo: plate.bottomAnchor)
        for side in [trailing, bottom] { side?.priority = .init(999) }
        for foot in feet {
            foot.alpha = 0
            foot.translatesAutoresizingMaskIntoConstraints = false
            addSubview(foot)
            foot.widthAnchor.constraint(equalToConstant: LedgerRound.card).isActive = true
            foot.heightAnchor.constraint(equalToConstant: LedgerRound.card).isActive = true
            foot.bottomAnchor.constraint(equalTo: plate.bottomAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            leading, trailing, top, bottom,
            feet[0].leadingAnchor.constraint(equalTo: plate.leadingAnchor),
            feet[1].trailingAnchor.constraint(equalTo: plate.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    var color: UIColor = .clear {
        didSet { for view in [plate] + feet { view.backgroundColor = color } }
    }

    var squaresFeet = false {
        didSet { for foot in feet { foot.alpha = squaresFeet ? 1 : 0 } }
    }

    func set(insets: NSDirectionalEdgeInsets, radius: CGFloat, corners: CACornerMask) {
        leading.constant = insets.leading
        trailing.constant = insets.trailing
        top.constant = insets.top
        bottom.constant = insets.bottom
        plate.layer.cornerRadius = corners.isEmpty ? 0 : radius
        plate.layer.maskedCorners = corners
    }
}

private extension CACornerMask {
    static let all: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    static let foot: CACornerMask = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
}

/// A row on a ground of its own that shows a touch.
@MainActor
private class AccountListGroundCell: UICollectionViewListCell {
    let ground = AccountListGround()
    var groundColor: UIColor = .clear
    var touchedColor: UIColor = .ledgerThemed(.selected)

    override func updateConfiguration(using state: UICellConfigurationState) {
        var background = UIBackgroundConfiguration.clear()
        background.customView = ground
        backgroundConfiguration = background
        ground.color = state.isHighlighted ? touchedColor : groundColor
    }
}

// MARK: - Net worth

/// The net worth, what it is made of, and the eye that hides every amount.
@MainActor
private final class AccountListWorthCell: UICollectionViewListCell {
    var onEye: () -> Void = {}
    private let title = UILabel()
    private let eye = UIButton(type: .custom)
    private let eyeImage = UIImageView()
    private let amount = UILabel()
    private let subtotal = UILabel()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        title.numberOfLines = 1
        for (label, scale) in [(amount, 0.5), (subtotal, 0.6)] {
            label.numberOfLines = 1
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = scale
        }
        let line = UIView()
        eyeImage.tintColor = .ledgerThemed(.ink)
        eyeImage.isAccessibilityElement = false
        for view in [title, eyeImage, eye] {
            view.translatesAutoresizingMaskIntoConstraints = false
            line.addSubview(view)
        }
        eye.addAction(UIAction { [weak self] _ in self?.onEye() }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            eye.widthAnchor.constraint(equalToConstant: 44),
            eye.heightAnchor.constraint(equalToConstant: 44),
            eye.trailingAnchor.constraint(equalTo: line.trailingAnchor),
            eye.topAnchor.constraint(equalTo: line.topAnchor),
            eye.bottomAnchor.constraint(equalTo: line.bottomAnchor),
            eyeImage.centerXAnchor.constraint(equalTo: eye.centerXAnchor),
            eyeImage.centerYAnchor.constraint(equalTo: eye.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: line.leadingAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: eye.leadingAnchor),
            title.firstBaselineAnchor.constraint(equalTo: eyeImage.firstBaselineAnchor),
        ])
        pins = LedgerUIPins(LedgerUI.stack([line, amount, subtotal], spacing: 8), in: contentView, top: 8, bottom: 12)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: AccountListContent.Worth, insets: NSDirectionalEdgeInsets) {
        let note = LedgerUI.font(LedgerType.note)
        LedgerUI.set(title, content.title, font: note, color: .ledgerThemed(.meta))
        LedgerUI.set(subtotal, content.subtotal, font: note.ledgerMonospacedDigits, color: .ledgerThemed(.meta))
        let figure = LedgerAgentRowType.font(LedgerType.hero, .medium, relativeTo: .title2)
        let text = NSMutableAttributedString()
        if content.amountsVisible {
            text.append(NSAttributedString(string: MoneyText.currencySymbol(for: content.currency), attributes: [
                .font: LedgerAgentRowType.font(LedgerType.hero * 0.65, relativeTo: .title2), .foregroundColor: UIColor.ledgerThemed(.meta),
            ]))
        }
        let number = content.amountsVisible
            ? MoneyText.format(minorUnits: abs(content.minorUnits), currency: content.currency, showsCurrency: false) : "••••••"
        text.append(NSAttributedString(string: number, attributes: [.font: figure, .foregroundColor: UIColor.ledgerThemed(.ink)]))
        amount.attributedText = text
        amount.accessibilityLabel = content.amountsVisible
            ? MoneyText.format(minorUnits: content.minorUnits, currency: content.currency) : String(localized: "金额已隐藏")
        eyeImage.image = LedgerAgentRowType.symbol(content.amountsVisible ? "eye" : "eye.slash", size: 15, weight: .medium)
        eye.accessibilityLabel = content.amountsVisible ? String(localized: "隐藏金额") : String(localized: "显示金额")
        pins.set(NSDirectionalEdgeInsets(top: 0, leading: insets.leading + 20, bottom: 0, trailing: insets.trailing + 12))
    }
}

/// How far back the chart looks: equal shares of the line, the chosen one on
/// a capsule.
@MainActor
private final class AccountListRangeCell: UICollectionViewListCell {
    var onSelect: (NetWorthTrendRange) -> Void = { _ in }
    private let buttons: [UIButton]
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        buttons = NetWorthTrendRange.allCases.map { _ in UIButton(configuration: .plain()) }
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        for (button, range) in zip(buttons, NetWorthTrendRange.allCases) {
            button.accessibilityIdentifier = "net-worth-trend-range"
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            button.addAction(UIAction { [weak self] _ in self?.onSelect(range) }, for: .touchUpInside)
        }
        let row = LedgerUI.stack(buttons, axis: .horizontal)
        row.distribution = .fillEqually
        // Ten points under the chart, in the middle of a system row's height.
        let box = LedgerUI.padded(row, UIEdgeInsets(top: 10, left: 0, bottom: 0, right: 0))
        let line = UIView()
        box.translatesAutoresizingMaskIntoConstraints = false
        line.addSubview(box)
        NSLayoutConstraint.activate([
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
            box.leadingAnchor.constraint(equalTo: line.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: line.trailingAnchor),
            box.centerYAnchor.constraint(equalTo: line.centerYAnchor),
            box.topAnchor.constraint(greaterThanOrEqualTo: line.topAnchor),
        ])
        pins = LedgerUIPins(line, in: contentView)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ selected: NetWorthTrendRange, insets: NSDirectionalEdgeInsets) {
        for (button, range) in zip(buttons, NetWorthTrendRange.allCases) {
            let chosen = range == selected
            var configuration = UIButton.Configuration.plain()
            configuration.attributedTitle = AttributedString(range.title, attributes: AttributeContainer([
                .font: LedgerUI.font(LedgerType.note, .medium), .foregroundColor: UIColor.ledgerThemed(chosen ? .ink : .meta),
            ]))
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.contentInsets = .zero
            configuration.background.backgroundColor = chosen ? .ledgerThemed(.sunken) : .clear
            configuration.cornerStyle = .capsule
            button.configuration = configuration
            button.accessibilityTraits = chosen ? [.button, .selected] : .button
        }
        pins.set(insets)
    }
}

/// 全部, 资金, 信用, 理财 and 应收 with how many accounts each holds.
@MainActor
private final class AccountListFilterCell: UICollectionViewListCell {
    var onSelect: (Int) -> Void { get { bar.onSelect } set { bar.onSelect = newValue } }
    private let bar = LedgerUIFilterBar(spacings: [24, LedgerSpace.card, LedgerSpace.page], margin: LedgerSpace.page, ruled: false)
    private var pins: LedgerUIPins!
    private var font: UIFont?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        pins = LedgerUIPins(bar, in: contentView)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ items: [LedgerUIFilterBar.Item], sidebar: Bool, insets: NSDirectionalEdgeInsets) {
        let spacings = sidebar ? [LedgerSpace.card, LedgerSpace.page] : [24, LedgerSpace.card, LedgerSpace.page]
        if bar.spacings != spacings { bar.spacings = spacings }
        let font = LedgerUI.font(LedgerType.body)
        bar.set(items, force: font != self.font)
        self.font = font
        pins.set(insets, top: sidebar ? 4 : 12)
    }
}

// MARK: - Groups and accounts

/// A group: its name, what it holds and its share of the assets. Tapping it
/// opens and closes its accounts.
@MainActor
private final class AccountListGroupCell: AccountListGroundCell {
    private let title = UILabel()
    private let amount = UILabel()
    private let share = UILabel()
    private let chevron = LedgerUI.chevron()
    private let body: UIStackView
    private let height: NSLayoutConstraint
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        let figures = LedgerUI.stack([amount, share], spacing: 2, alignment: .trailing)
        body = LedgerUI.stack([title, LedgerUI.spacer(), figures, chevron], axis: .horizontal, spacing: 12, alignment: .center)
        height = body.heightAnchor.constraint(greaterThanOrEqualToConstant: 64)
        super.init(frame: frame)
        for label in [title, amount, share] { label.numberOfLines = 1 }
        amount.adjustsFontSizeToFitWidth = true
        amount.minimumScaleFactor = 0.5
        amount.setContentCompressionResistancePriority(.defaultHigh - 1, for: .horizontal)
        height.isActive = true
        pins = LedgerUIPins(body, in: contentView)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: AccountListContent.Group, insets: NSDirectionalEdgeInsets) {
        let medium = LedgerUI.font(LedgerType.body, .medium)
        LedgerUI.set(title, content.title, font: medium, color: .ledgerThemed(.ink))
        amount.font = medium.ledgerMonospacedDigits
        amount.textColor = .ledgerThemed(.ink)
        amount.text = content.amount
        LedgerUI.set(share, content.share ?? "", font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
        share.isHidden = content.share == nil

        let gap = content.sidebar ? 6 : AccountListCard.gap
        let inner = content.sidebar ? 0 : AccountListCard.padding
        height.constant = content.sidebar ? 48 : 64
        pins.set(NSDirectionalEdgeInsets(top: 0, leading: insets.leading + inner, bottom: 0, trailing: insets.trailing + inner), top: gap)
        ground.set(insets: NSDirectionalEdgeInsets(top: gap, leading: insets.leading, bottom: 0, trailing: insets.trailing),
                   radius: LedgerRound.card, corners: .all)
        groundColor = content.sidebar ? .clear : LedgerUIPalette.surface
        touchedColor = content.sidebar ? .clear : LedgerUIPalette.well

        let turn = {
            self.chevron.transform = content.expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
            self.ground.squaresFeet = content.expanded && !content.sidebar
        }
        let label = LedgerUI.spoken([content.title, content.amount, content.share ?? ""])
        // The same group opening or closing on screen, not a cell reused.
        if window != nil, accessibilityLabel == label, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState], animations: turn)
        } else {
            UIView.performWithoutAnimation(turn)
        }
        accessibilityLabel = label
        accessibilityValue = content.expanded ? String(localized: "已展开") : String(localized: "已收起")
        setNeedsUpdateConfiguration()
    }

    override var automationElements: [Any]? {
        get { [title, amount, share].filter { !$0.isHidden } }
        set {}
    }
}

/// An account: its symbol, name and standing, and its balance.
@MainActor
private final class AccountListRowCell: AccountListGroundCell {
    private let icon = UIImageView()
    private let title = UILabel()
    private let noteImage = UIImageView()
    private let note = UILabel()
    private let noteLine: UIStackView
    private let amount = UILabel()
    private let second = UILabel()
    private let rule = LedgerUIRule()
    private let body = UIView()
    private let height: NSLayoutConstraint
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        noteLine = LedgerUI.stack([noteImage, note], axis: .horizontal, spacing: 4, alignment: .center)
        height = body.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
        super.init(frame: frame)
        for label in [title, note, amount, second] { label.numberOfLines = 1 }
        amount.adjustsFontSizeToFitWidth = true
        amount.minimumScaleFactor = 0.6
        icon.contentMode = .center
        icon.tintColor = .ledgerThemed(.ink)
        icon.backgroundColor = .ledgerThemed(.well)
        icon.layer.cornerRadius = AccountListCard.icon / 2
        noteImage.setContentHuggingPriority(.required, for: .horizontal)
        noteImage.setContentCompressionResistancePriority(.required, for: .horizontal)

        let words = LedgerUI.stack([title, noteLine], spacing: 2)
        let figures = LedgerUI.stack([amount, second], spacing: 2, alignment: .trailing)
        // The balance keeps its width; a long name is cut.
        for label in [amount, second] {
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
        }
        for label in [title, note] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let line = LedgerUI.stack([icon, words, figures], axis: .horizontal, spacing: AccountListCard.iconSpacing, alignment: .center)
        for view in [line, rule] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: AccountListCard.icon),
            icon.heightAnchor.constraint(equalToConstant: AccountListCard.icon),
            line.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            line.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            line.topAnchor.constraint(greaterThanOrEqualTo: body.topAnchor, constant: 10),
            rule.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: AccountListCard.icon + AccountListCard.iconSpacing),
            rule.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            height,
        ])
        pins = LedgerUIPins(body, in: contentView)
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ content: AccountListContent.Row, insets: NSDirectionalEdgeInsets) {
        icon.image = LedgerAgentRowType.symbol(content.symbol, size: 15, weight: .medium)
        LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
        noteLine.isHidden = content.note.isEmpty
        noteImage.isHidden = content.noteSymbol == nil
        noteImage.image = content.noteSymbol.flatMap { LedgerAgentRowType.symbol($0, size: 11, weight: .medium) }
        noteImage.tintColor = .ledgerThemed(content.noteToken)
        LedgerUI.set(note, content.note, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(content.noteToken))

        amount.font = content.amountIsNote ? LedgerUI.font(LedgerType.note, .medium)
            : LedgerUI.font(LedgerType.body, content.amountIsMedium ? .medium : .regular).ledgerMonospacedDigits
        amount.textColor = .ledgerThemed(content.amount.token)
        amount.text = content.amount.text
        second.isHidden = content.second == nil
        LedgerUI.set(second, content.second?.text ?? "",
                     font: LedgerAgentRowType.font(LedgerType.note, relativeTo: .caption1).ledgerMonospacedDigits,
                     color: .ledgerThemed(content.second?.token ?? .meta))
        height.constant = content.minHeight

        let selected: Bool
        switch content.place {
        case .card(let last):
            selected = false
            rule.isHidden = last
            pins.set(NSDirectionalEdgeInsets(top: 0, leading: insets.leading + AccountListCard.padding, bottom: 0,
                                             trailing: insets.trailing + AccountListCard.padding), bottom: last ? 6 : 0)
            ground.set(insets: insets, radius: LedgerRound.card, corners: last ? .foot : [])
            groundColor = LedgerUIPalette.surface
            touchedColor = LedgerUIPalette.well
        case .sidebar(let shown):
            selected = shown
            rule.isHidden = true
            pins.set(insets, bottom: 0)
            // The fill runs 12 points wider than the row's content.
            ground.set(insets: NSDirectionalEdgeInsets(top: 1, leading: insets.leading - 12, bottom: 1, trailing: insets.trailing - 12),
                       radius: LedgerRound.small, corners: .all)
            groundColor = shown ? .ledgerThemed(.sunken) : .clear
            touchedColor = .ledgerThemed(.sunken)
        }
        accessibilityIdentifier = content.identifier
        accessibilityLabel = LedgerUI.spoken([content.title, content.note, content.amount.spoken, content.second?.spoken ?? ""])
        accessibilityTraits = selected ? [.button, .selected] : .button
        setNeedsUpdateConfiguration()
    }

    /// VoiceOver reads the row as one button; tests still find its parts.
    override var automationElements: [Any]? {
        get { [title, noteLine.isHidden ? nil : note, amount, second.isHidden ? nil : second].compactMap { $0 } }
        set {}
    }
}
#endif
