#if os(iOS)
import Combine
import SwiftUI
import UIKit

// 流水's list in UIKit. `TransactionsView` keeps the page's state, bar and
// sheets; this draws the rows and says what was tapped.

/// What a row is drawn with besides its transaction. Rows on screen are drawn
/// again when it changes.
struct TransactionListLook: Equatable {
    var labelsVersion = 0
    var accountCurrency = ""
    var amountsVisible = true
    var selecting = false
    /// Which rows are ticked: a local ledger's rules, or a remote one's ids.
    var localSelection: LocalTransactionSelection?
    var selectedIDs: Set<LedgerTransaction.ID> = []
    var phases: [String: LedgerTransactionMutationPhase] = [:]
    /// Day totals show only while no kind filter narrows the list.
    var showsDayTotals = true
    var dayCurrency = ""
    var days: [String: LocalTransactionScan.Day] = [:]
    /// What 100 points of body text measure at the current text size.
    var textSize: CGFloat = 100
    var typeSize: DynamicTypeSize = .large
}

/// The list as the page describes it on each update.
@MainActor
struct TransactionListPage {
    enum Status: Equatable {
        case none
        case loading
        case empty(String)
    }

    enum Tail: Equatable {
        case none
        /// More rows can be read.
        case more
        case note(String)
    }

    var content = TransactionListCache.Content()
    var look = TransactionListLook()
    var labels: [String: String] = [:]
    var searchText = ""
    var kinds: [LedgerUIFilterBar.Item] = []
    /// The filter's result block and the filters in force; nil when absent.
    var settle: AnyView?
    var chips: AnyView?
    var status: Status = .none
    var tail: Tail = .none
    var animatesDeletion = false
    var hiddenDeletions: Set<LedgerTransaction.ID> = []
}

/// What the list asks of the page.
@MainActor
struct TransactionListActions {
    var search: (String) -> Void = { _ in }
    var clearSearch: () -> Void = {}
    var selectKind: (Int) -> Void = { _ in }
    var openFilters: () -> Void = {}
    var open: (LedgerTransaction) -> Void = { _ in }
    var toggle: (LedgerTransaction) -> Void = { _ in }
    var share: (LedgerTransaction) -> Void = { _ in }
    var duplicate: (LedgerTransaction) -> Void = { _ in }
    var edit: (LedgerTransaction) -> Void = { _ in }
    var delete: (LedgerTransaction) -> Void = { _ in }
    var select: (LedgerTransaction) -> Void = { _ in }
    var rowAppeared: (LedgerTransaction) -> Void = { _ in }
    var loadMore: () -> Void = {}
}

@MainActor
final class TransactionListController: LedgerUIPlainListController {
    fileprivate enum Section: Hashable {
        case head, settle, chips, status, day(String), tail
    }

    fileprivate enum Item: Hashable {
        case head, settle, chips, loading, empty(String)
        /// A day's heading as a row, on a Mac (see `LedgerScrollingSection`).
        case day(String)
        case row(LedgerTransaction.ID)
        case more
        case note(String)
    }

    private let session: LedgerSession
    private let menu: LedgerTransactionActionModel
    var actions = TransactionListActions()

    private let head = TransactionListHead()
    private var page = TransactionListPage()
    private var rows: [LedgerTransaction.ID: LedgerTransaction] = [:]
    private var days: [String: TransactionDaySection] = [:]
    /// Counts the changes of what rows are drawn with, so a cell prepared
    /// before one is drawn again when it comes on screen.
    private var generation = 0
    private var shown = false
    private var preparingID: LedgerTransaction.ID?
    private var watching: Set<AnyCancellable> = []
    private var source: UICollectionViewDiffableDataSource<Section, Item>!

    #if targetEnvironment(macCatalyst)
    private static let pinsDays = false
    #else
    private static let pinsDays = true
    #endif

    init(session: LedgerSession, menu: LedgerTransactionActionModel) {
        self.session = session
        self.menu = menu
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Layout

    override func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] index, environment in
            var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
            configuration.showsSeparators = false
            configuration.headerTopPadding = 0
            configuration.backgroundColor = .clear
            if case .day? = self?.source?.sectionIdentifier(for: index) {
                configuration.headerMode = Self.pinsDays ? .supplementary : .none
                configuration.leadingSwipeActionsConfigurationProvider = { [weak self] in self?.leadingSwipe($0) }
                configuration.trailingSwipeActionsConfigurationProvider = { [weak self] in self?.trailingSwipe($0) }
            }
            let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
            // Rows run edge to edge; their content keeps clear of the sides.
            section.contentInsetsReference = .none
            return section
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.selfSizingInvalidation = .enabledIncludingConstraints
        head.onSearch = { [weak self] in self?.actions.search($0) }
        head.onClear = { [weak self] in self?.actions.clearSearch() }
        head.onKind = { [weak self] in self?.actions.selectKind($0) }
        head.onFilters = { [weak self] in self?.actions.openFilters() }
        makeSource()
        menu.$preparingID.removeDuplicates().sink { [weak self] id in
            guard let self, preparingID != id else { return }
            preparingID = id
            redraw()
        }.store(in: &watching)
    }

    private func makeSource() {
        let hosted = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in
            self?.fillHosted(cell, item)
        }
        let headCell = UICollectionView.CellRegistration<TransactionListHeadCell, Item> { [weak self] cell, _, _ in
            guard let self else { return }
            cell.hold(head, insets: rowInsets(20))
        }
        let row = UICollectionView.CellRegistration<TransactionListRowCell, Item> { [weak self] cell, _, item in
            guard let self, case .row(let id) = item, let transaction = rows[id] else { return }
            fill(cell, transaction)
        }
        let dayRow = UICollectionView.CellRegistration<TransactionListDayCell, Item> { [weak self] cell, _, item in
            guard case .day(let date) = item else { return }
            self?.fill(cell, date)
        }
        let more = UICollectionView.CellRegistration<TransactionListMoreCell, Item> { [weak self] cell, _, _ in
            guard let self else { return }
            cell.show(append: session.localTransactionAppend, insets: rowInsets(20)) { [weak self] in self?.actions.loadMore() }
        }
        let note = UICollectionView.CellRegistration<TransactionListNoteCell, Item> { [weak self] cell, _, item in
            guard let self, case .note(let text) = item else { return }
            cell.show(text, insets: rowInsets(20))
        }
        source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, index, item in
            switch item {
            case .head: collection.dequeueConfiguredReusableCell(using: headCell, for: index, item: item)
            case .settle, .chips, .loading, .empty: collection.dequeueConfiguredReusableCell(using: hosted, for: index, item: item)
            case .day: collection.dequeueConfiguredReusableCell(using: dayRow, for: index, item: item)
            case .row: collection.dequeueConfiguredReusableCell(using: row, for: index, item: item)
            case .more: collection.dequeueConfiguredReusableCell(using: more, for: index, item: item)
            case .note: collection.dequeueConfiguredReusableCell(using: note, for: index, item: item)
            }
        }
        let header = UICollectionView.SupplementaryRegistration<TransactionListDayCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] view, _, index in
            guard case .day(let date)? = self?.source.sectionIdentifier(for: index.section) else { return }
            self?.fill(view, date)
        }
        source.supplementaryViewProvider = { collection, _, index in
            collection.dequeueConfiguredReusableSupplementary(using: header, for: index)
        }
    }

    // MARK: Showing the page

    func show(_ next: TransactionListPage) {
        let last = page
        let first = !shown
        shown = true
        page = next
        let textChanged = last.look.textSize != next.look.textSize || last.look.typeSize != next.look.typeSize
        head.show(search: next.searchText, kinds: next.kinds, force: first || textChanged)

        let listChanged = first || last.content.version != next.content.version || last.content.rows.count != next.content.rows.count
        if listChanged {
            rows = Dictionary(next.content.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            days = Dictionary(next.content.sections.days.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let lookChanged = last.look != next.look || last.content.version != next.content.version
        if lookChanged { generation &+= 1 }
        let structureChanged = listChanged || last.status != next.status || last.tail != next.tail
            || (last.settle == nil) != (next.settle == nil) || (last.chips == nil) != (next.chips == nil)

        var snapshot = structureChanged ? makeSnapshot() : source.snapshot()
        if !first, textChanged {
            // Every height changes with the text.
            source.applySnapshotUsingReloadData(snapshot)
            return
        }
        // The blocks SwiftUI draws take their new values each time; rows only
        // when what they are drawn with changed.
        var redrawn: [Item] = []
        if next.settle != nil { redrawn.append(.settle) }
        if next.chips != nil { redrawn.append(.chips) }
        if lookChanged { redrawn += visibleRows() }
        redrawn = redrawn.filter { snapshot.indexOfItem($0) != nil && source.indexPath(for: $0) != nil }
        guard structureChanged || !redrawn.isEmpty else { return }
        snapshot.reconfigureItems(redrawn)

        let typing = head.isTyping
        let moves = !UIAccessibility.isReduceMotionEnabled && view.window != nil && !first
        let deleting = moves && next.animatesDeletion && last.hiddenDeletions != next.hiddenDeletions
        // A write starting or coming back opens its line under the row.
        let marking = moves && !structureChanged && last.look.phases != next.look.phases
        if moves, last.status == .loading, next.status != .loading {
            // Rows landing cross-fade over the loading placeholder.
            UIView.transition(with: collection, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.source.apply(snapshot, animatingDifferences: false)
            }
        } else {
            source.apply(snapshot, animatingDifferences: deleting || marking)
        }
        if lookChanged || listChanged { redrawDays() }
        // The search goes on when its results replace the rows under it.
        if typing, !head.isTyping {
            collection.layoutIfNeeded()
            head.focus()
        }
    }

    private func makeSnapshot() -> NSDiffableDataSourceSnapshot<Section, Item> {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        func add(_ section: Section, _ item: Item) {
            snapshot.appendSections([section])
            snapshot.appendItems([item])
        }
        add(.head, .head)
        if page.settle != nil { add(.settle, .settle) }
        if page.chips != nil { add(.chips, .chips) }
        switch page.status {
        case .none: break
        case .loading: add(.status, .loading)
        case .empty(let title): add(.status, .empty(title))
        }
        // The data source stops on an identity given twice.
        var seen: Set<LedgerTransaction.ID> = []
        for day in page.content.sections.days {
            let items = day.transactions.compactMap { seen.insert($0.id).inserted ? Item.row($0.id) : nil }
            snapshot.appendSections([.day(day.date)])
            if !Self.pinsDays { snapshot.appendItems([.day(day.date)]) }
            snapshot.appendItems(items)
        }
        switch page.tail {
        case .none: break
        case .more: add(.tail, .more)
        case .note(let text): add(.tail, .note(text))
        }
        return snapshot
    }

    private func visibleRows() -> [Item] {
        collection.indexPathsForVisibleItems.compactMap { source.itemIdentifier(for: $0) }.filter {
            switch $0 {
            case .row, .day: true
            default: false
            }
        }
    }

    /// Draws everything on screen again, as it is.
    private func redraw() {
        guard shown else { return }
        generation &+= 1
        var snapshot = source.snapshot()
        snapshot.reconfigureItems(collection.indexPathsForVisibleItems.compactMap { source.itemIdentifier(for: $0) })
        source.apply(snapshot, animatingDifferences: false)
        redrawDays()
    }

    private func redrawDays() {
        for index in collection.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionHeader) {
            guard case .day(let date)? = source.sectionIdentifier(for: index.section),
                  let view = collection.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader, at: index)
                    as? TransactionListDayCell else { continue }
            fill(view, date)
        }
    }

    private var sides: NSDirectionalEdgeInsets?

    override func sideInsetsChanged() {
        let next = rowInsets(20)
        guard next != sides else { return }
        sides = next
        redraw()
    }

    // MARK: Cells

    private func fill(_ cell: TransactionListRowCell, _ transaction: LedgerTransaction) {
        let look = page.look
        let selected = !look.selecting ? nil : look.localSelection?.contains(transaction) ?? look.selectedIDs.contains(transaction.id)
        cell.generation = generation
        cell.show(TransactionListRowText(transaction: transaction, labels: page.labels, labelsVersion: look.labelsVersion,
                                         accountCurrency: look.accountCurrency, amountsVisible: look.amountsVisible),
                  line: transaction.source.line, selected: selected,
                  phase: look.selecting ? nil : session.transactionMutationPhase(for: transaction),
                  preparing: preparingID == transaction.id, stacked: look.typeSize.isAccessibilitySize, insets: rowInsets(20))
    }

    private func fill(_ cell: TransactionListDayCell, _ date: String) {
        guard let day = days[date] else { return }
        let look = page.look
        cell.generation = generation
        let total = look.showsDayTotals
            ? BalancedDaySummary(day.transactions, day: look.days[date], currency: look.dayCurrency, amountsVisible: look.amountsVisible).text
            : ""
        cell.show(date: day.monthDay + " " + day.weekday, total: total, insets: rowInsets(20))
    }

    /// The blocks still drawn by SwiftUI.
    private func fillHosted(_ cell: UICollectionViewListCell, _ item: Item) {
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = .clear
        cell.backgroundConfiguration = background
        let sides = rowInsets(20), edges = rowInsets(0)
        switch item {
        case .settle:
            let view = page.settle
            cell.contentConfiguration = UIHostingConfiguration { view }
                .margins(.vertical, 0).margins(.leading, edges.leading).margins(.trailing, edges.trailing)
        case .chips:
            let view = page.chips
            cell.contentConfiguration = UIHostingConfiguration { view }
                .margins(.vertical, 8).margins(.leading, sides.leading).margins(.trailing, sides.trailing)
        case .loading:
            cell.contentConfiguration = UIHostingConfiguration {
                LedgerLoadingView(title: String(localized: "正在读取流水…"), layout: .page)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("transaction-list-loading")
            }
            .margins(.vertical, 0).margins(.leading, sides.leading).margins(.trailing, sides.trailing)
        case .empty(let title):
            cell.contentConfiguration = UIHostingConfiguration {
                BalancedEmptyState(glyph: "list.bullet.rectangle", title: title, detail: String(localized: "调整时间范围或搜索条件。"))
            }
            .margins(.vertical, 15).margins(.leading, sides.leading).margins(.trailing, sides.trailing)
        default: break
        }
    }

    // MARK: Taps, menus and swipes

    // The delegate's optional methods carry their selectors: the superclass
    // is the one that says it is the delegate.

    private func transaction(at index: IndexPath) -> LedgerTransaction? {
        guard case .row(let id)? = source.itemIdentifier(for: index) else { return nil }
        return rows[id]
    }

    @objc(collectionView:shouldHighlightItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        transaction(at: indexPath) != nil
    }

    @objc(collectionView:shouldSelectItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        transaction(at: indexPath) != nil
    }

    @objc(collectionView:didSelectItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let transaction = transaction(at: indexPath) else { return }
        if page.look.selecting { actions.toggle(transaction) } else { actions.open(transaction) }
    }

    @objc(collectionView:contextMenuConfigurationForItemsAtIndexPaths:point:)
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard !page.look.selecting, indexPaths.count == 1, let transaction = transaction(at: indexPaths[0]) else { return nil }
        return UIContextMenuConfiguration(identifier: transaction.id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return menu.menu(for: transaction, session: session)
        }
    }

    @objc(collectionView:willDisplayCell:forItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        switch cell {
        case let cell as TransactionListRowCell:
            guard let transaction = transaction(at: indexPath) else { return }
            if cell.generation != generation { fill(cell, transaction) }
            actions.rowAppeared(transaction)
        case is TransactionListMoreCell: actions.loadMore()
        case let cell as TransactionListDayCell where cell.generation != generation:
            if case .day(let date)? = source.itemIdentifier(for: indexPath) { fill(cell, date) }
        default: break
        }
    }

    @objc(collectionView:willDisplaySupplementaryView:forElementKind:atIndexPath:)
    func collectionView(_ collectionView: UICollectionView, willDisplaySupplementaryView view: UICollectionReusableView,
                        forElementKind elementKind: String, at indexPath: IndexPath) {
        guard let cell = view as? TransactionListDayCell, cell.generation != generation,
              case .day(let date)? = source.sectionIdentifier(for: indexPath.section) else { return }
        fill(cell, date)
    }

    private func swipe(_ title: String, _ symbol: String, color: UIColor? = nil, destructive: Bool = false,
                       perform: @escaping () -> Void) -> UIContextualAction {
        let action = UIContextualAction(style: destructive ? .destructive : .normal, title: title) { _, _, done in
            // The row leaves when the write goes through, not with the swipe.
            done(!destructive)
            perform()
        }
        action.image = UIImage(systemName: symbol)
        if let color { action.backgroundColor = color }
        return action
    }

    private func leadingSwipe(_ index: IndexPath) -> UISwipeActionsConfiguration? {
        guard !page.look.selecting, let transaction = transaction(at: index) else { return nil }
        var items = [swipe(String(localized: "分享"), "square.and.arrow.up", color: .ledgerThemed(.fill)) { [weak self] in
            LedgerFeedback.light()
            self?.actions.share(transaction)
        }]
        if session.isLocal, !session.isReadOnlyLedger {
            items.append(swipe(String(localized: "再记一笔"), "plus.square.on.square", color: .ledgerThemed(.fill)) { [weak self] in
                LedgerFeedback.light()
                self?.actions.duplicate(transaction)
            })
        }
        return UISwipeActionsConfiguration(actions: items)
    }

    private func trailingSwipe(_ index: IndexPath) -> UISwipeActionsConfiguration? {
        guard !page.look.selecting, let transaction = transaction(at: index) else { return nil }
        var items: [UIContextualAction] = []
        if menu.canWrite(transaction, session: session) {
            items.append(swipe(String(localized: "删除"), "trash", color: .ledgerThemed(.fill), destructive: true) { [weak self] in
                self?.actions.delete(transaction)
            })
            if session.isLocal {
                items.append(swipe(String(localized: "编辑"), "pencil", color: .systemOrange) { [weak self] in
                    LedgerFeedback.light()
                    self?.actions.edit(transaction)
                })
            }
        }
        items.append(swipe(String(localized: "多选"), "checklist", color: .ledgerThemed(.fill)) { [weak self] in
            self?.actions.select(transaction)
        })
        let configuration = UISwipeActionsConfiguration(actions: items)
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }
}

// MARK: - The head

/// The search field, the kinds and 筛选, above the first day. One view for the
/// list's life, so a field being typed in is never rebuilt.
@MainActor
private final class TransactionListHead: UIView, UITextFieldDelegate {
    var onSearch: (String) -> Void = { _ in }
    var onClear: () -> Void = {}
    var onKind: (Int) -> Void = { _ in } { didSet { kinds.onSelect = onKind } }
    var onFilters: () -> Void = {}

    private let field = UITextField()
    private let clear = UIButton(type: .system)
    private let kinds = LedgerUIFilterBar()
    private let findID = UUID()
    private var finding: AnyCancellable?

    init() {
        super.init(frame: .zero)
        let glass = LedgerUI.symbol("magnifyingglass", size: 15, color: .ledgerThemed(.meta))
        field.delegate = self
        field.autocorrectionType = .no
        field.textColor = .ledgerThemed(.meta)
        field.tintColor = .ledgerThemed(.fill)
        field.accessibilityIdentifier = "transaction-quick-search"
        field.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            clear.isHidden = field.text?.isEmpty != false
            onSearch(field.text ?? "")
        }, for: .editingChanged)
        clear.setImage(LedgerAgentRowType.symbol("xmark.circle", size: 17), for: .normal)
        clear.tintColor = .ledgerThemed(.meta)
        clear.accessibilityLabel = String(localized: "清除流水搜索")
        clear.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            field.text = ""
            clear.isHidden = true
            onClear()
        }, for: .touchUpInside)
        let box = LedgerUIWell(radius: LedgerRound.inset)
        let search = LedgerUI.stack([glass, field, clear], axis: .horizontal, spacing: 9, alignment: .center)
        search.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(search)

        let filters = UIButton(type: .system)
        filters.setImage(LedgerAgentRowType.symbol("line.3.horizontal.decrease", size: 17), for: .normal)
        filters.contentHorizontalAlignment = .trailing
        filters.tintColor = .ledgerThemed(.ink)
        filters.accessibilityLabel = String(localized: "筛选")
        filters.addAction(UIAction { [weak self] _ in self?.onFilters() }, for: .touchUpInside)
        kinds.accessibilityIdentifier = "transaction-kind-filter"
        let row = LedgerUI.stack([kinds, filters], axis: .horizontal, spacing: 8, alignment: .center)

        let column = LedgerUI.stack([box, row], spacing: 8)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            search.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
            search.topAnchor.constraint(equalTo: box.topAnchor),
            search.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            clear.widthAnchor.constraint(equalToConstant: 44),
            clear.heightAnchor.constraint(equalToConstant: 44),
            filters.widthAnchor.constraint(equalToConstant: 36),
            filters.heightAnchor.constraint(equalToConstant: 44),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // ⌘F (LedgerKeyboardCommands.swift).
        finding = LedgerFindCenter.shared.$request.dropFirst().sink { [weak self] request in
            guard let self, request?.target == findID else { return }
            field.becomeFirstResponder()
        }
    }

    required init?(coder: NSCoder) { nil }

    var isTyping: Bool { field.isFirstResponder }

    func focus() { field.becomeFirstResponder() }

    func show(search: String, kinds: [LedgerUIFilterBar.Item], force: Bool) {
        if force {
            field.font = LedgerUI.font(LedgerType.body)
            field.attributedPlaceholder = NSAttributedString(string: String(localized: "商户、备注或标签"), attributes: [
                .font: LedgerUI.font(LedgerType.body), .foregroundColor: UIColor.placeholderText,
            ])
        }
        // Not while an input method is still composing.
        if field.text != search, field.markedTextRange == nil { field.text = search }
        clear.isHidden = field.text?.isEmpty != false
        self.kinds.set(kinds, force: force)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { LedgerFindCenter.shared.register(findID) } else { LedgerFindCenter.shared.unregister(findID) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}

/// Pins a view inside a cell's content with insets that can change.
@MainActor
private final class TransactionListPins {
    private let leading, trailing, top, bottom: NSLayoutConstraint

    init(_ view: UIView, in box: UIView, top: CGFloat = 0, bottom: CGFloat = 0) {
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        leading = view.leadingAnchor.constraint(equalTo: box.leadingAnchor)
        trailing = box.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        self.top = view.topAnchor.constraint(equalTo: box.topAnchor, constant: top)
        self.bottom = box.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: bottom)
        // The cell's first, estimated height is not a conflict.
        self.bottom.priority = .init(999)
        trailing.priority = .init(999)
        NSLayoutConstraint.activate([leading, trailing, self.top, self.bottom])
    }

    func set(_ insets: NSDirectionalEdgeInsets) {
        if leading.constant != insets.leading { leading.constant = insets.leading }
        if trailing.constant != insets.trailing { trailing.constant = insets.trailing }
    }
}

@MainActor
private final class TransactionListHeadCell: UICollectionViewListCell {
    private var pins: TransactionListPins?

    func hold(_ head: UIView, insets: NSDirectionalEdgeInsets) {
        backgroundConfiguration = .clear()
        if head.superview !== contentView {
            contentView.subviews.forEach { $0.removeFromSuperview() }
            head.removeFromSuperview()
            pins = TransactionListPins(head, in: contentView, top: 6, bottom: 2)
        }
        pins?.set(insets)
    }
}

// MARK: - A row

/// A row's words, worked out from its transaction.
@MainActor
private struct TransactionListRowText {
    let title: String
    let detail: String
    let amount: String
    let category: String
    let income: Bool

    init(transaction: LedgerTransaction, labels: [String: String], labelsVersion: Int, accountCurrency: String, amountsVisible: Bool) {
        let presentation = TransactionPresentation(transaction: transaction)
        title = presentation.title
        detail = Self.transferPath(transaction, presentation, labels: labels, currency: accountCurrency) ?? presentation.subtitle
        income = presentation.kind == .income
        if presentation.isRefund {
            category = String(localized: "退款")
        } else if presentation.kind == .transfer {
            category = String(localized: "转账")
        } else {
            category = TransactionVisualCategory.resolve(transaction: transaction, presentation: presentation, accountLabels: labels,
                                                         labelsVersion: labelsVersion).categoryLabel
        }
        // No currency symbol on row amounts: only a settle total carries one.
        if amountsVisible {
            let sign = presentation.kind == .expense ? "−" : presentation.kind == .income ? "+" : ""
            amount = sign + MoneyText.format(minorUnits: abs(presentation.minorUnits), currency: presentation.currency,
                                             showsCurrency: presentation.currency != accountCurrency)
        } else {
            amount = "••••••"
        }
    }

    /// Same source as the detail page's money flow: the sign of each posting
    /// decides the direction, never the order the postings were written in.
    private static func transferPath(_ transaction: LedgerTransaction, _ presentation: TransactionPresentation,
                                     labels: [String: String], currency: String) -> String? {
        guard presentation.kind == .transfer else { return nil }
        let flow = TransactionMoneyFlow.build(transaction: transaction, accountLabels: labels, defaultCurrency: currency)
        guard !flow.fromLegs.isEmpty, !flow.toLegs.isEmpty else { return nil }
        return flow.fromLegs.map(\.label).joined(separator: "、") + " → " + flow.toLegs.map(\.label).joined(separator: "、")
    }
}

/// A transaction in two lines: what and from where, how much and what for.
@MainActor
private final class TransactionListRowCell: UICollectionViewListCell {
    var generation = -1
    private let title = UILabel()
    private let detail = UILabel()
    private let amount = UILabel()
    private let category = UILabel()
    private let tick = UIImageView()
    private let texts: UIStackView
    private let figures: UIStackView
    private let columns: UIStackView
    private let half: NSLayoutConstraint
    /// As wide as its words: the rest of the line is the title's.
    private let figuresWidth: NSLayoutConstraint
    private let badge = UIStackView()
    private let badgeImage = UIImageView()
    private let badgeText = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var pins: TransactionListPins!
    private var ticked = false

    override init(frame: CGRect) {
        texts = LedgerUI.stack([title, detail], spacing: 3)
        figures = LedgerUI.stack([amount, category], spacing: 3, alignment: .trailing)
        columns = LedgerUI.stack([texts, figures], axis: .horizontal, spacing: 12, alignment: .top)
        // Two equal shares at most: a long amount shrinks before it takes more.
        half = figures.widthAnchor.constraint(lessThanOrEqualTo: columns.widthAnchor, multiplier: 0.5, constant: -6)
        figuresWidth = figures.widthAnchor.constraint(equalToConstant: 0)
        super.init(frame: frame)
        title.numberOfLines = 2
        detail.numberOfLines = 2
        amount.numberOfLines = 1
        amount.adjustsFontSizeToFitWidth = true
        amount.minimumScaleFactor = 0.6
        category.numberOfLines = 0
        category.textAlignment = .right
        for label in [amount, category] {
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultHigh + 10, for: .horizontal)
        }
        figuresWidth.priority = .init(999)
        figuresWidth.isActive = true
        for label in [title, detail] {
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        }

        tick.contentMode = .center
        tick.tintColor = .ledgerThemed(.ink)
        tick.isHidden = true
        tick.setContentHuggingPriority(.required, for: .horizontal)
        tick.setContentCompressionResistancePriority(.required, for: .horizontal)
        let rule = LedgerUIRule()
        let body = UIView()
        for view in [columns, rule] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
        }
        NSLayoutConstraint.activate([
            columns.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            columns.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            columns.topAnchor.constraint(equalTo: body.topAnchor, constant: 12),
            columns.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -12),
            rule.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])
        let line = LedgerUI.stack([tick, body], axis: .horizontal, spacing: 8, alignment: .center)
        badge.spacing = 6
        badge.alignment = .center
        badge.isHidden = true
        for view in [badgeImage, badgeText] { badge.addArrangedSubview(view) }
        badgeImage.setContentHuggingPriority(.required, for: .horizontal)
        badge.isAccessibilityElement = false
        badgeText.accessibilityIdentifier = "transaction-mutation-state"
        let column = LedgerUI.stack([line, badge])
        pins = TransactionListPins(column, in: contentView)

        spinner.hidesWhenStopped = true
        spinner.accessibilityLabel = String(localized: "正在读取交易")
        spinner.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { nil }

    /// `selected` is nil outside 多选.
    func show(_ text: TransactionListRowText, line: Int, selected: Bool?, phase: LedgerTransactionMutationPhase?, preparing: Bool, stacked: Bool,
              insets: NSDirectionalEdgeInsets) {
        let body = LedgerUI.font(LedgerType.body, .medium), note = LedgerUI.font(LedgerType.note)
        LedgerUI.set(title, text.title, font: body, color: .ledgerThemed(.ink))
        LedgerUI.set(detail, text.detail, font: note, color: .ledgerThemed(.meta))
        amount.font = body.ledgerMonospacedDigits
        amount.textColor = text.income ? .ledgerThemed(.income) : .ledgerThemed(.ink)
        amount.text = text.amount
        LedgerUI.set(category, text.category, font: note, color: .ledgerThemed(.meta))
        for label in [title, detail] { label.lineBreakMode = .byTruncatingTail }

        // A point more than the string measures: a label rounds its own way.
        let widest = max(amount.intrinsicContentSize.width, (text.category as NSString).size(withAttributes: [.font: note]).width)
        figuresWidth.constant = ceil(widest) + 1

        // At the accessibility sizes the figures go under the words.
        if (columns.axis == .vertical) != stacked {
            half.isActive = false
            columns.axis = stacked ? .vertical : .horizontal
            columns.alignment = stacked ? .leading : .top
            columns.spacing = stacked ? 8 : 12
        }
        if half.isActive == stacked { half.isActive = !stacked }

        tick.isHidden = selected == nil
        ticked = selected == true
        if selected != nil {
            tick.image = LedgerAgentRowType.symbol(ticked ? "checkmark.square.fill" : "square", size: UIFont.preferredFont(forTextStyle: .body).pointSize)
        }
        showBadge(phase)
        if preparing { spinner.startAnimating() } else { spinner.stopAnimating() }
        pins.set(insets)

        accessibilityIdentifier = (selected == nil ? "transaction-row-" : "transaction-select-row-") + "\(line)"
        amount.accessibilityIdentifier = "transaction-card-amount-\(line)"
        category.accessibilityIdentifier = "transaction-category-\(line)"
        tick.accessibilityIdentifier = "transaction-card-selection-\(line)"
        accessibilityLabel = LedgerUI.spoken([text.title, text.detail, text.amount, text.category, badge.isHidden ? "" : badgeText.text ?? ""])
        accessibilityValue = selected.map { $0 ? String(localized: "已选择") : String(localized: "未选择") }
        accessibilityTraits = ticked ? [.button, .selected] : .button
        setNeedsUpdateConfiguration()
    }

    /// A write that is still running or came back. One that went through says
    /// so in a toast, not in its row.
    private func showBadge(_ phase: LedgerTransactionMutationPhase?) {
        let shown: (title: String, symbol: String, color: UIColor)?
        switch phase {
        case .pending: shown = (String(localized: "正在验证并保存"), "clock.arrow.circlepath", .ledgerThemed(.ink))
        case .failed: shown = (String(localized: "未保存 · 已恢复"), "arrow.uturn.backward.circle", .ledgerThemed(.expense))
        case .confirmed, nil: shown = nil
        }
        badge.isHidden = shown == nil
        guard let shown else { return }
        let font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .semibold))
        badgeText.font = font
        badgeText.textColor = shown.color
        badgeText.text = shown.title
        badgeImage.image = UIImage(systemName: shown.symbol, withConfiguration: UIImage.SymbolConfiguration(font: font))
        badgeImage.tintColor = shown.color
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = ticked || state.isHighlighted ? .ledgerThemed(.sunken) : .ledgerThemed(.page)
        backgroundConfiguration = background
    }

    /// VoiceOver reads the row as one button; tests still find its parts.
    override var automationElements: [Any]? {
        get { [title, detail, amount, category, tick, badgeText].filter { !$0.isHidden && $0.superview?.isHidden == false } }
        set {}
    }
}

// MARK: - A day

/// A day's heading: its date and weekday, the day's total at the trailing
/// end, and a hairline under both.
@MainActor
private final class TransactionListDayCell: UICollectionViewListCell {
    var generation = -1
    private let date = UILabel()
    private let total = UILabel()
    private var pins: TransactionListPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        let row = LedgerUI.stack([date, LedgerUI.spacer(), total], axis: .horizontal, spacing: 9, alignment: .center)
        let rule = LedgerUIRule()
        let body = UIView()
        for view in [row, rule] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
        }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            row.topAnchor.constraint(equalTo: body.topAnchor, constant: 20),
            row.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -8),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
            rule.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])
        date.accessibilityTraits = .header
        pins = TransactionListPins(body, in: contentView)
    }

    required init?(coder: NSCoder) { nil }

    func show(date: String, total: String, insets: NSDirectionalEdgeInsets) {
        let font = LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
        LedgerUI.set(self.date, date, font: font, color: .ledgerThemed(.secondary))
        LedgerUI.set(self.total, total, font: font, color: .ledgerThemed(.secondary))
        self.total.isHidden = total.isEmpty
        pins.set(insets)
    }

    #if targetEnvironment(macCatalyst)
    override func updateConfiguration(using state: UICellConfigurationState) {
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = .ledgerThemed(.page)
        backgroundConfiguration = background
    }
    #endif
}

// MARK: - The tail

/// The end of the rows so far. The rows before it normally asked for the next
/// window already; coming on screen asks again, and it is also a button so a
/// stalled read has an explicit retry.
@MainActor
private final class TransactionListMoreCell: UICollectionViewListCell {
    private let button = UIButton()
    private var pins: TransactionListPins!
    private var perform: () -> Void = {}
    private var watching: AnyCancellable?

    override init(frame: CGRect) {
        super.init(frame: frame)
        button.accessibilityIdentifier = "transaction-load-more"
        button.addAction(UIAction { [weak self] _ in self?.perform() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        pins = TransactionListPins(button, in: contentView, top: 6, bottom: 16)
    }

    required init?(coder: NSCoder) { nil }

    func show(append: LocalTransactionAppendState, insets: NSDirectionalEdgeInsets, perform: @escaping () -> Void) {
        backgroundConfiguration = .clear()
        self.perform = perform
        pins.set(insets)
        watching = append.$isLoading.sink { [weak self] in self?.show(loading: $0) }
    }

    private func show(loading: Bool) {
        var configuration = UIButton.Configuration.plain()
        configuration.attributedTitle = AttributedString(
            loading ? String(localized: "正在加载更多流水…") : String(localized: "继续加载"),
            attributes: AttributeContainer([.font: LedgerUI.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.meta)]))
        configuration.image = LedgerAgentRowType.symbol("arrow.down.circle", size: 14)
        configuration.showsActivityIndicator = loading
        configuration.imagePadding = 8
        configuration.baseForegroundColor = .ledgerThemed(.meta)
        button.configuration = configuration
        button.isUserInteractionEnabled = !loading
        button.accessibilityLabel = loading ? String(localized: "正在加载更多流水") : String(localized: "继续加载更多流水")
    }
}

/// The line under a list that has loaded in full.
@MainActor
private final class TransactionListNoteCell: UICollectionViewListCell {
    private let label = UILabel()
    private var pins: TransactionListPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 0
        pins = TransactionListPins(label, in: contentView, top: 12, bottom: 20)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: String, insets: NSDirectionalEdgeInsets) {
        backgroundConfiguration = .clear()
        LedgerUI.set(label, text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        pins.set(insets)
    }
}
#endif
