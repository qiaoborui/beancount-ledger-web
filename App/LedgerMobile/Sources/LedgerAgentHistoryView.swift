#if os(iOS)
import Combine
import SwiftUI
import UIKit

/// What a drawer's content is told by the drawer around it.
@MainActor
protocol LedgerAgentDrawerContent: AnyObject {
    /// The safe area the drawer lays its content out in.
    func drawerInsetsChanged(_ insets: UIEdgeInsets)
    /// The drawer has gone all the way in, out of sight.
    func drawerClosed()
}

/// Saved conversations of this ledger, as the content of the drawer that
/// opens beside the chat from the left: the title with 新对话 beside it, the
/// assistant's places, 已置顶 then 最近 (the rest, in the order of
/// `LedgerAgentHistoryGroup`), and settings and search at the bottom.
/// Picking a conversation switches the page to it; a running one keeps
/// running. A row can be renamed, pinned, shared as plain text or deleted
/// from its long-press menu, and pinned by a swipe from the left. A drag to
/// the left anywhere on it closes the drawer, so rows have no swipe from the
/// right.
///
/// Laid out by UIKit. While the scene may not show the ledger (the app is
/// not in front, and no unlock is revealing it) the conversations' names are
/// grey bars; the rest of the drawer names nothing of the ledger.
@MainActor
final class LedgerAgentHistoryController: UIViewController, UICollectionViewDelegate, UITextFieldDelegate,
    LedgerAgentDrawerContent {
    private enum Item: Hashable {
        case place(LedgerAgentDrawerRoute)
        case title(LedgerAgentHistoryRow.Section)
        case conversation(UUID)
        case note(Note)
    }

    private enum Note: Hashable { case empty, noMatch, footer }

    /// What a conversation's row shows; a row is drawn again only when it
    /// changed.
    private struct RowState: Equatable {
        var title: String
        var selected: Bool
        var running: Bool
        var unwritten: Bool
        var pinned: Bool
    }

    let actions: LedgerAgentDrawerActions
    private let session: LedgerSession
    private let sessions = LedgerAgentSessions.shared

    private let header = UIView()
    private let titleLabel = UILabel()
    private let searchBox = UIView()
    private let searchField = UITextField()
    private let headerButton = UIButton(type: .system)
    private var collection: UICollectionView!
    private var source: UICollectionViewDiffableDataSource<Int, Item>!
    private let footer = UIView()
    private let settingsButton = UIButton(type: .system)
    private let searchButton = UIButton(type: .system)
    #if DEBUG
    /// What the drawer was drawn with, for the UI test of its first open.
    private let redactionProbe = UIView()
    #endif

    private var headerTop: NSLayoutConstraint!
    private var headerLeading: NSLayoutConstraint!
    private var headerTrailing: NSLayoutConstraint!
    private var footerBottom: NSLayoutConstraint!
    private var footerOverKeyboard: NSLayoutConstraint!
    private var insets: UIEdgeInsets?

    private var bag = Set<AnyCancellable>()
    private var reloadScheduled = false
    private var query = ""
    private var searching = false
    private var rows: [UUID: RowState] = [:]
    private var saved: [UUID: LedgerAgentSavedConversation] = [:]
    private var applicationActive = UIApplication.shared.applicationState == .active
    private var redacted = false

    init(session: LedgerSession, actions: LedgerAgentDrawerActions) {
        self.session = session
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    /// Whether the conversations' names are hidden: the scene may not show
    /// the ledger. Face ID that just unlocked it leaves the scene inactive
    /// for about a second more while its sheet goes away, with the ledger
    /// already shown (`LedgerSession.authenticationRevealsInactiveScene`).
    nonisolated static func redacts(active: Bool, revealing: Bool) -> Bool {
        !(active || revealing)
    }

    // MARK: Building

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildHeader()
        buildList()
        buildFooter()
        #if DEBUG
        // A redacted drawer still reads to VoiceOver: the UI test reads the
        // redaction it was drawn with here instead.
        redactionProbe.isAccessibilityElement = true
        redactionProbe.accessibilityIdentifier = "ledger-agent-history-redaction"
        redactionProbe.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        view.addSubview(redactionProbe)
        #endif

        sessions.objectWillChange.sink { [weak self] _ in self?.scheduleReload() }.store(in: &bag)
        // A conversation starting or ending an answer shows on its row.
        sessions.$current.map(\.objectWillChange).switchToLatest()
            .sink { [weak self] _ in self?.scheduleReload() }.store(in: &bag)
        sessions.$background.map { $0?.objectWillChange.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher() }
            .switchToLatest().sink { [weak self] _ in self?.scheduleReload() }.store(in: &bag)
        session.$authenticationRevealsInactiveScene.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateRedaction() }.store(in: &bag)
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didBecomeActiveNotification).sink { [weak self] _ in
            self?.applicationActive = true
            self?.updateRedaction()
        }.store(in: &bag)
        center.publisher(for: UIApplication.willResignActiveNotification).sink { [weak self] _ in
            self?.applicationActive = false
            self?.updateRedaction()
        }.store(in: &bag)
        redacted = Self.redacts(active: applicationActive, revealing: session.authenticationRevealsInactiveScene)
        updateProbe()
        applyInsets()
        reload(animated: false)
    }

    private static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular,
                             relativeTo style: UIFont.TextStyle = .body) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight))
    }

    private static func symbol(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .regular) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight, scale: .medium))
    }

    /// The title, or the search field in its place, and the round button
    /// that swaps them. Closing the search clears it.
    private func buildHeader() {
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        titleLabel.text = String(localized: "账本助手")
        titleLabel.font = Self.font(20, relativeTo: .title2)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.7
        titleLabel.accessibilityTraits = .header

        searchBox.backgroundColor = .ledgerThemed(.selected)
        searchBox.layer.cornerRadius = 22
        searchBox.layer.cornerCurve = .continuous
        searchBox.alpha = 0
        searchBox.isHidden = true
        let glass = UIImageView(image: Self.symbol("magnifyingglass", size: 14, weight: .medium))
        glass.tintColor = .secondaryLabel
        glass.setContentHuggingPriority(.required, for: .horizontal)
        searchField.placeholder = String(localized: "搜索标题、问题和回答")
        searchField.font = Self.font(15)
        searchField.adjustsFontForContentSizeCategory = true
        searchField.returnKeyType = .search
        searchField.autocorrectionType = .no
        searchField.delegate = self
        searchField.accessibilityIdentifier = "ledger-agent-history-search-field"
        searchField.addAction(UIAction { [weak self] _ in self?.queryChanged() }, for: .editingChanged)
        let searchRow = UIStackView(arrangedSubviews: [glass, searchField])
        searchRow.spacing = 8
        searchRow.alignment = .center
        searchRow.translatesAutoresizingMaskIntoConstraints = false
        searchBox.addSubview(searchRow)

        // FlowDown's header: the name, and 新对话 as a round floating button
        // beside it. A search under way puts its close there.
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) {
            configuration = .glass()
        } else {
            configuration = .plain()
            configuration.background.backgroundColor = .ledgerThemed(.selected)
            configuration.background.cornerRadius = 22
        }
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .zero
        headerButton.configuration = configuration
        headerButton.addAction(UIAction { [weak self] _ in self?.headerButtonTapped() }, for: .touchUpInside)

        for subview in [titleLabel, searchBox, headerButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(subview)
        }
        // The title starts on the rows' line: the glyphs of the places below
        // and 已置顶 / 最近, so the drawer reads down one edge.
        NSLayoutConstraint.activate([
            headerButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            headerButton.topAnchor.constraint(equalTo: header.topAnchor),
            headerButton.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            headerButton.widthAnchor.constraint(equalToConstant: 44),
            headerButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: headerButton.leadingAnchor, constant: -12),
            titleLabel.centerYAnchor.constraint(equalTo: headerButton.centerYAnchor),
            searchBox.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 24),
            searchBox.trailingAnchor.constraint(equalTo: headerButton.leadingAnchor, constant: -12),
            searchBox.centerYAnchor.constraint(equalTo: headerButton.centerYAnchor),
            searchBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            searchRow.leadingAnchor.constraint(equalTo: searchBox.leadingAnchor, constant: 14),
            searchRow.trailingAnchor.constraint(equalTo: searchBox.trailingAnchor, constant: -14),
            searchRow.topAnchor.constraint(equalTo: searchBox.topAnchor),
            searchRow.bottomAnchor.constraint(equalTo: searchBox.bottomAnchor),
        ])
        headerTop = header.topAnchor.constraint(equalTo: view.topAnchor)
        headerLeading = header.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        headerTrailing = view.trailingAnchor.constraint(equalTo: header.trailingAnchor)
        NSLayoutConstraint.activate([headerTop, headerLeading, headerTrailing])
        updateHeader(animated: false)
    }

    private func buildList() {
        var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
        configuration.showsSeparators = false
        configuration.backgroundColor = .clear
        // Only from the left: a drag to the left closes the drawer, and
        // deleting is in the menu a long press opens.
        configuration.leadingSwipeActionsConfigurationProvider = { [weak self] path in
            self?.swipeActions(at: path)
        }
        collection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout.list(using: configuration))
        collection.backgroundColor = .clear
        collection.keyboardDismissMode = .onDrag
        collection.delegate = self
        collection.accessibilityIdentifier = "ledger-agent-history-list"
        collection.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collection)

        let rowCell = UICollectionView.CellRegistration<LedgerAgentHistoryRowCell, Item> { [weak self] cell, _, item in
            self?.configure(cell, item)
        }
        let textCell = UICollectionView.CellRegistration<LedgerAgentHistoryTextCell, Item> { cell, _, item in
            switch item {
            case .title(let section):
                cell.show(section == .pinned ? String(localized: "已置顶") : String(localized: "最近"), size: 14,
                          insets: NSDirectionalEdgeInsets(top: 25, leading: 24, bottom: 11, trailing: 16), header: true)
            case .note(let note):
                let text = switch note {
                case .empty: String(localized: "还没有历史对话。问过的问题会按账本存在本机。")
                case .noMatch: String(localized: "没有匹配的对话。")
                case .footer: String(localized: "对话跟着账本存在本机，不进 Git 同步、备份或导出。置顶的对话不会因为数量太多被自动清理。")
                }
                cell.show(text, size: 13, insets: NSDirectionalEdgeInsets(top: 14, leading: 24, bottom: 14, trailing: 20),
                          header: false)
            default:
                break
            }
        }
        source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, path, item in
            switch item {
            case .place, .conversation:
                collection.dequeueConfiguredReusableCell(using: rowCell, for: path, item: item)
            case .title, .note:
                collection.dequeueConfiguredReusableCell(using: textCell, for: path, item: item)
            }
        }
    }

    private func footerButton(_ button: UIButton, symbol: String, label: String, identifier: String) {
        var configuration = UIButton.Configuration.plain()
        configuration.image = Self.symbol(symbol, size: 18)
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .zero
        button.configuration = configuration
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(button)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
            button.topAnchor.constraint(equalTo: footer.topAnchor),
            button.bottomAnchor.constraint(equalTo: footer.bottomAnchor),
        ])
    }

    /// FlowDown's footer: settings at the leading end and search at the
    /// trailing end, two plain symbols with nothing between them. The
    /// settings button's menu also holds 清空历史.
    private func buildFooter() {
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)
        footerButton(settingsButton, symbol: "gearshape", label: String(localized: "设置"), identifier: "ledger-agent-history-more")
        settingsButton.showsMenuAsPrimaryAction = true
        settingsButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.settingsMenu() ?? [])
        }])
        footerButton(searchButton, symbol: "magnifyingglass", label: String(localized: "搜索"), identifier: "ledger-agent-history-search")
        searchButton.addAction(UIAction { [weak self] _ in self?.startSearch() }, for: .touchUpInside)

        let keyboard = view.keyboardLayoutGuide
        keyboard.usesBottomSafeArea = false
        footerBottom = view.bottomAnchor.constraint(equalTo: footer.bottomAnchor)
        footerBottom.priority = .defaultHigh
        footerOverKeyboard = footer.bottomAnchor.constraint(lessThanOrEqualTo: keyboard.topAnchor, constant: -4)
        NSLayoutConstraint.activate([
            settingsButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 20),
            searchButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -20),
            footer.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            footerBottom,
            footerOverKeyboard,
            // The list ends above the footer instead of running under it.
            collection.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            collection.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            collection.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: header.trailingAnchor),
        ])
    }

    // MARK: Insets

    func drawerInsetsChanged(_ insets: UIEdgeInsets) {
        guard self.insets != insets else { return }
        self.insets = insets
        applyInsets()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        if insets == nil { applyInsets() }
    }

    /// The drawer's safe area when a drawer holds it; its own in a sheet.
    private func applyInsets() {
        guard isViewLoaded else { return }
        let insets = self.insets ?? view.safeAreaInsets
        headerTop.constant = insets.top + 4
        headerLeading.constant = insets.left
        headerTrailing.constant = insets.right
        footerBottom.constant = insets.bottom + 4
        // Over the keyboard it keeps the home indicator's room as well.
        footerOverKeyboard.constant = -(insets.bottom + 4)
    }

    // MARK: Rows

    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            reloadScheduled = false
            reload(animated: view.window != nil)
        }
    }

    private func isRunning(_ id: UUID) -> Bool {
        (sessions.current.id == id && sessions.current.isRunning)
            || (sessions.background?.id == id && sessions.background?.isRunning == true)
    }

    /// Lists the rows again from the history and the search. Rows that
    /// stayed are only drawn again when what they show changed; a
    /// conversation pinned or unpinned keeps its identity and slides to its
    /// new place.
    private func reload(animated: Bool) {
        guard isViewLoaded else { return }
        let all = sessions.saved
        // Grouped once per update: a search reads every message.
        let groups = LedgerAgentHistoryGroup.grouping(all.filter { $0.matches(query) })
        let pinned = groups.first { $0.kind == .pinned }?.items ?? []
        // Everything not pinned, newest first, as the groups order it.
        let recent = groups.filter { $0.kind != .pinned }.flatMap(\.items)

        var items: [Item] = []
        // Claude puts its places (项目, Code, …) above the conversations;
        // these are the assistant's. A search is about conversations, so they
        // step aside while one is typed.
        if query.isEmpty { items += LedgerAgentDrawerRoute.available.map(Item.place) }
        if all.isEmpty {
            items.append(.note(.empty))
        } else if groups.isEmpty {
            items.append(.note(.noMatch))
        }
        var next: [UUID: RowState] = [:]
        var changed: [Item] = []
        for row in LedgerAgentHistoryRow.rows(pinned: pinned, recent: recent) {
            switch row {
            case .title(let section):
                items.append(.title(section))
            case .conversation(let item):
                let state = RowState(title: item.title, selected: item.id == sessions.current.id,
                                     running: isRunning(item.id), unwritten: item.unwrittenChange,
                                     pinned: item.pinnedAt != nil)
                next[item.id] = state
                if let old = rows[item.id], old != state { changed.append(.conversation(item.id)) }
                items.append(.conversation(item.id))
            }
        }
        if !all.isEmpty { items.append(.note(.footer)) }
        rows = next
        saved = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
        snapshot.appendSections([0])
        snapshot.appendItems(items)
        let current = source.snapshot()
        snapshot.reconfigureItems(changed.filter { current.indexOfItem($0) != nil })
        guard snapshot.itemIdentifiers != current.itemIdentifiers || !changed.isEmpty else { return }
        source.apply(snapshot, animatingDifferences: animated && !UIAccessibility.isReduceMotionEnabled)
    }

    private func configure(_ cell: LedgerAgentHistoryRowCell, _ item: Item) {
        switch item {
        case .place(let route):
            cell.showPlace(route)
        case .conversation(let id):
            guard let state = rows[id] else { return }
            cell.showConversation(title: state.title, selected: state.selected, running: state.running,
                                  unwritten: state.unwritten, redacted: redacted)
        default:
            break
        }
    }

    // MARK: Redaction

    private func updateRedaction() {
        let now = Self.redacts(active: applicationActive, revealing: session.authenticationRevealsInactiveScene)
        guard now != redacted else { return }
        redacted = now
        updateProbe()
        var snapshot = source.snapshot()
        let conversations = snapshot.itemIdentifiers.filter { if case .conversation = $0 { true } else { false } }
        guard !conversations.isEmpty else { return }
        snapshot.reconfigureItems(conversations)
        source.apply(snapshot, animatingDifferences: false)
    }

    private func updateProbe() {
        #if DEBUG
        redactionProbe.accessibilityLabel = redacted ? "privacy-redacted" : "drawn"
        #endif
    }

    // MARK: Picking

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        switch source.itemIdentifier(for: indexPath) {
        case .place, .conversation: true
        default: false
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        switch source.itemIdentifier(for: indexPath) {
        case .place(let route):
            // Pushed over the open drawer, which closes out of sight once
            // the page covers it: closing it while the page came in ran two
            // slides at once.
            actions.openRoute(route)
        case .conversation(let id):
            sessions.open(id)
            // The page builds the conversation first, while nothing moves,
            // and the drawer closes over it after: building it during the
            // slide dropped a tenth of a second of the close.
            closeSoon()
        default:
            break
        }
    }

    private func closeSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.actions.close() }
    }

    /// How the rows move when one is pinned, unpinned or deleted.
    private func changeRows(after delay: TimeInterval, _ change: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { change() }
    }

    private func pinAction(_ id: UUID, afterMenu: Bool) -> () -> Void {
        { [weak self] in
            guard let self, let item = saved[id] else { return }
            // The swipe's button folds away first; the long press's menu
            // finishes going away (changed under it, the lifted row flew back
            // to where another row now stood).
            changeRows(after: afterMenu ? 0.4 : 0.25) { [sessions] in sessions.setPinned(id, item.pinnedAt == nil) }
        }
    }

    private func swipeActions(at path: IndexPath) -> UISwipeActionsConfiguration? {
        guard case .conversation(let id) = source.itemIdentifier(for: path), let state = rows[id] else { return nil }
        let pin = pinAction(id, afterMenu: false)
        let action = UIContextualAction(style: .normal, title: state.pinned ? String(localized: "取消置顶") : String(localized: "置顶")) { _, _, done in
            done(true)
            pin()
        }
        action.image = UIImage(systemName: state.pinned ? "pin.slash.fill" : "pin.fill")
        action.backgroundColor = .secondaryLabel
        let configuration = UISwipeActionsConfiguration(actions: [action])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    // MARK: The long press

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let path = indexPaths.first,
              case .conversation(let id) = source.itemIdentifier(for: path), let item = saved[id] else { return nil }
        return UIContextMenuConfiguration(identifier: id.uuidString as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var top: [UIMenuElement] = [
                UIAction(title: String(localized: "重命名"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                    self?.rename(item)
                },
                UIAction(title: item.pinnedAt == nil ? String(localized: "置顶") : String(localized: "取消置顶"),
                         image: UIImage(systemName: item.pinnedAt == nil ? "pin" : "pin.slash")) { [weak self] _ in
                    self?.pinAction(id, afterMenu: true)()
                },
            ]
            // A conversation is not shared as text while privacy protection
            // masks amounts.
            if session.amountsVisible {
                top.append(UIAction(title: String(localized: "分享"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                    self?.share(item, from: path)
                })
            }
            var children: [UIMenuElement] = [UIMenu(options: .displayInline, children: top)]
            if !isRunning(id) {
                children.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: String(localized: "删除"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.changeRows(after: 0.4) { LedgerAgentSessions.shared.delete(id) }
                    },
                ]))
            }
            return UIMenu(children: children)
        }
    }

    /// The row's own pill is what lifts, as FlowDown's: the pill, the row
    /// and the preview are one shape.
    private func pillPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let raw = configuration.identifier as? String, let id = UUID(uuidString: raw),
              let path = source.indexPath(for: .conversation(id)),
              let cell = collection.cellForItem(at: path) as? LedgerAgentHistoryRowCell else { return nil }
        let parameters = UIPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: cell.pill.bounds, cornerRadius: LedgerAgentHistoryRowCell.pillRadius)
        return UITargetedPreview(view: cell.pill, parameters: parameters)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
                        highlightPreviewForItemAt indexPath: IndexPath) -> UITargetedPreview? {
        pillPreview(for: configuration)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
                        dismissalPreviewForItemAt indexPath: IndexPath) -> UITargetedPreview? {
        pillPreview(for: configuration)
    }

    /// Names a conversation; saving an empty name gives it back its generated
    /// one.
    private func rename(_ item: LedgerAgentSavedConversation) {
        let shown = item.title
        let alert = UIAlertController(title: String(localized: "重命名对话"), message: String(localized: "留空就用自动起的名字。"),
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = shown
            field.placeholder = String(localized: "名称")
            field.clearButtonMode = .whileEditing
            field.accessibilityIdentifier = "ledger-agent-rename-field"
        }
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "保存"), style: .default) { [weak alert] _ in
            LedgerAgentSessions.shared.rename(item.id, to: alert?.textFields?.first?.text ?? "", shown: shown)
        })
        present(alert, animated: true)
    }

    private func share(_ item: LedgerAgentSavedConversation, from path: IndexPath) {
        let sheet = UIActivityViewController(activityItems: [item.plainTextExport()], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController, let cell = collection.cellForItem(at: path) {
            popover.sourceView = cell
            popover.sourceRect = cell.bounds
        }
        present(sheet, animated: true)
    }

    // MARK: Header and footer

    private func headerButtonTapped() {
        if searching {
            endSearch()
        } else {
            sessions.startNew()
            // As for a picked conversation: built first, then closed.
            closeSoon()
        }
    }

    private func updateHeader(animated: Bool) {
        headerButton.configuration?.image = Self.symbol(searching ? "xmark" : "square.and.pencil", size: 17, weight: .medium)
        headerButton.accessibilityLabel = searching ? String(localized: "关闭搜索") : String(localized: "新对话")
        headerButton.accessibilityIdentifier = searching ? "ledger-agent-history-search-close" : "ledger-agent-new"
        searchButton.isEnabled = !searching
        let searching = self.searching
        if searching { searchBox.isHidden = false } else { titleLabel.isHidden = false }
        let change = {
            self.searchBox.alpha = searching ? 1 : 0
            self.titleLabel.alpha = searching ? 0 : 1
        }
        let done = { (_: Bool) in
            guard self.searching == searching else { return }
            self.searchBox.isHidden = !searching
            self.titleLabel.isHidden = searching
        }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: change, completion: done)
        } else {
            change()
            done(true)
        }
    }

    private func startSearch() {
        searching = true
        updateHeader(animated: true)
        searchField.becomeFirstResponder()
    }

    private func endSearch() {
        searchField.resignFirstResponder()
        searching = false
        searchField.text = ""
        updateHeader(animated: true)
        queryChanged()
    }

    private func queryChanged() {
        let text = searchField.text ?? ""
        guard text != query else { return }
        query = text
        reload(animated: false)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    private func settingsMenu() -> [UIMenuElement] {
        var items: [UIMenuElement] = [
            UIAction(title: String(localized: "助手设置…"), image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.actions.close()
                self?.actions.openSettings()
            },
        ]
        if !sessions.saved.isEmpty {
            items.append(UIAction(title: String(localized: "清空历史"), image: UIImage(systemName: "trash"),
                                  attributes: .destructive) { [weak self] _ in self?.confirmClear() })
        }
        return items
    }

    private func confirmClear() {
        let sheet = UIAlertController(title: String(localized: "清空这本账本的全部历史对话？"), message: nil,
                                      preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: String(localized: "清空"), style: .destructive) { _ in
            LedgerAgentSessions.shared.deleteAll()
        })
        sheet.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = settingsButton
            popover.sourceRect = settingsButton.bounds
        }
        present(sheet, animated: true)
    }

    /// Out of sight now: a search in it is put away.
    func drawerClosed() {
        guard isViewLoaded, searching || !query.isEmpty else { return }
        searchField.resignFirstResponder()
        searching = false
        searchField.text = ""
        updateHeader(animated: false)
        queryChanged()
    }
}

/// A place or a conversation: its symbol and name on one line, 50pt tall,
/// the name starting 60pt in. A conversation sits on a rounded pill (filled
/// when it is the one on screen), which is also what a long press lifts; one
/// answering shows a spinner at the end, and one holding a change not yet
/// written a dot.
final class LedgerAgentHistoryRowCell: UICollectionViewListCell {
    static let pillRadius: CGFloat = 16

    let pill = UIView()
    private let icon = UIImageView()
    private let label = UILabel()
    private let redaction = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let dot = UIView()
    private var pillLeading: NSLayoutConstraint!
    private var pillTrailing: NSLayoutConstraint!
    private var iconLeading: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        pill.layer.cornerRadius = Self.pillRadius
        pill.layer.cornerCurve = .continuous
        icon.tintColor = .label
        icon.contentMode = .center
        label.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        redaction.backgroundColor = .systemGray5
        redaction.layer.cornerRadius = 4
        redaction.isHidden = true
        dot.backgroundColor = .secondaryLabel
        dot.layer.cornerRadius = 3.5
        spinner.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        for view in [pill, icon, label, redaction, spinner, dot] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        contentView.addSubview(pill)
        for view in [icon, label, redaction, spinner, dot] { pill.addSubview(view) }
        pillLeading = pill.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
        pillTrailing = contentView.trailingAnchor.constraint(equalTo: pill.trailingAnchor)
        iconLeading = icon.leadingAnchor.constraint(equalTo: pill.leadingAnchor)
        let tall = pill.heightAnchor.constraint(greaterThanOrEqualToConstant: 50)
        NSLayoutConstraint.activate([
            pillLeading, pillTrailing, iconLeading, tall,
            pill.topAnchor.constraint(equalTo: contentView.topAnchor),
            pill.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            icon.widthAnchor.constraint(equalToConstant: 26),
            icon.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            label.topAnchor.constraint(greaterThanOrEqualTo: pill.topAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: spinner.leadingAnchor, constant: -4),
            redaction.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            redaction.widthAnchor.constraint(equalTo: label.widthAnchor),
            redaction.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            redaction.heightAnchor.constraint(equalTo: label.heightAnchor, multiplier: 0.7),
            spinner.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
            spinner.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            dot.centerXAnchor.constraint(equalTo: spinner.centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        ])
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { nil }

    private func setSymbol(_ name: String) {
        icon.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular, scale: .medium))
    }

    func showPlace(_ route: LedgerAgentDrawerRoute) {
        pillLeading.constant = 22
        pillTrailing.constant = 22
        iconLeading.constant = 0
        pill.backgroundColor = .clear
        setSymbol(route.symbol)
        label.text = route.name
        label.textColor = .label
        redaction.isHidden = true
        spinner.stopAnimating()
        spinner.isHidden = true
        dot.isHidden = true
        accessibilityLabel = route.name
        accessibilityValue = nil
        accessibilityTraits = .button
        accessibilityIdentifier = "ledger-agent-drawer-\(route.rawValue)"
    }

    func showConversation(title: String, selected: Bool, running: Bool, unwritten: Bool, redacted: Bool) {
        pillLeading.constant = 12
        pillTrailing.constant = 12
        iconLeading.constant = 10
        // An unselected row is filled with the drawer's own colour: invisible
        // in the list, and a solid pill when a long press lifts it.
        pill.backgroundColor = selected ? .ledgerThemed(.selected) : .ledgerThemed(.page)
        setSymbol("bubble.left")
        label.text = title
        label.textColor = redacted ? .clear : .label
        redaction.isHidden = !redacted
        spinner.isHidden = !running
        if running { spinner.startAnimating() } else { spinner.stopAnimating() }
        dot.isHidden = running || !unwritten
        accessibilityLabel = title
        accessibilityValue = running ? String(localized: "正在回答…") : unwritten ? String(localized: "有未写入的草稿改动") : nil
        accessibilityTraits = selected ? [.button, .selected] : .button
        accessibilityIdentifier = nil
    }

    override var isHighlighted: Bool {
        didSet { pill.alpha = isHighlighted ? 0.6 : 1 }
    }
}

/// A section's title (已置顶, 最近) or a note, in the quiet colour.
final class LedgerAgentHistoryTextCell: UICollectionViewListCell {
    private let label = UILabel()
    private var edges: [NSLayoutConstraint] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        label.numberOfLines = 0
        label.textColor = .secondaryLabel
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: String, size: CGFloat, insets: NSDirectionalEdgeInsets, header: Bool) {
        label.text = text
        label.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: size))
        label.accessibilityTraits = header ? .header : .staticText
        NSLayoutConstraint.deactivate(edges)
        edges = [
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: insets.leading),
            contentView.trailingAnchor.constraint(equalTo: label.trailingAnchor, constant: insets.trailing),
            label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: insets.top),
            contentView.bottomAnchor.constraint(equalTo: label.bottomAnchor, constant: insets.bottom),
        ]
        NSLayoutConstraint.activate(edges)
    }
}

/// History as a sheet, in a regular width: built at each open, so a search
/// starts empty.
struct LedgerAgentHistorySheet: UIViewControllerRepresentable {
    let session: LedgerSession
    let actions: LedgerAgentDrawerActions

    func makeUIViewController(context: Context) -> LedgerAgentHistoryController {
        LedgerAgentHistoryController(session: session, actions: actions)
    }

    func updateUIViewController(_ controller: LedgerAgentHistoryController, context: Context) {}
}

/// A row of the history list below its places: a section's title or a
/// conversation, keyed so that a conversation keeps its key in either
/// section.
enum LedgerAgentHistoryRow: Identifiable {
    enum Section { case pinned, recent }

    case title(Section)
    case conversation(LedgerAgentSavedConversation)

    var id: String {
        switch self {
        case .title(let section): "title-\(section)"
        case .conversation(let item): item.id.uuidString
        }
    }

    static func rows(pinned: [LedgerAgentSavedConversation], recent: [LedgerAgentSavedConversation]) -> [Self] {
        var rows: [Self] = []
        if !pinned.isEmpty { rows.append(.title(.pinned)); rows += pinned.map(Self.conversation) }
        if !recent.isEmpty { rows.append(.title(.recent)); rows += recent.map(Self.conversation) }
        return rows
    }
}

/// The places at the top of the drawer, pushed on the chat page's stack:
/// the built-in Linux's terminal and files when the engine is in this
/// build, then the assistant's artifacts, skills and memory.
enum LedgerAgentDrawerRoute: String, Identifiable, Hashable, CaseIterable {
    case terminal, files, artifacts, skills, memory

    var id: String { rawValue }

    var name: String {
        switch self {
        case .terminal: String(localized: "终端")
        case .files: String(localized: "Linux 文件")
        case .artifacts: String(localized: "产物")
        case .skills: String(localized: "技能")
        case .memory: String(localized: "记忆")
        }
    }

    var symbol: String {
        switch self {
        case .terminal: "terminal"
        case .files: "folder"
        case .artifacts: "rectangle.stack"
        case .skills: "book.pages"
        case .memory: "brain"
        }
    }

    static var available: [LedgerAgentDrawerRoute] {
        LedgerLinuxMachine.engineAvailable ? allCases : [.artifacts, .skills, .memory]
    }
}

/// What the drawer's content does on its own: close, open 助手设置, open a
/// place. Kept in one box the drawer creates once, so the history list sees
/// the same value on every frame of a drag and is not rebuilt while the
/// finger moves (closures never compare equal, so passing them directly
/// re-ran the list's body on every frame).
@MainActor
final class LedgerAgentDrawerActions {
    var close: () -> Void = {}
    var openSettings: () -> Void = {}
    var openRoute: (LedgerAgentDrawerRoute) -> Void = { _ in }
}

/// A conversation being renamed, with the name it showed when the field
/// opened and the name typed so far.
struct LedgerAgentRenameTarget: Identifiable, Equatable {
    let id: UUID
    let shown: String
    var name: String

    init(id: UUID, shown: String) {
        self.id = id
        self.shown = shown
        self.name = shown
    }
}
#endif
