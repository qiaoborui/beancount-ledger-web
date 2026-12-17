#if os(iOS)
import Combine
import UIKit

/// 账本助手's history on a Mac: a popover under the toolbar's clock, not a
/// sheet over the window. A search field on top that has the keyboard as it
/// opens, then the conversations in sections by date
/// (`LedgerAgentHistoryListing`) as compact rows with a short time, and a
/// footer with the count and 清空历史. ↑ ↓ move the highlighted row (as does
/// the pointer), Return opens it, Esc clears the search and then closes.
/// A right click on a row renames, pins, shares or deletes it (after asking).
/// The assistant's places (终端, 文件, 产物, 技能, 记忆) and its settings are in
/// the toolbar's 更多 menu instead (`LedgerAgentChatController`).
///
/// It names nothing of the ledger while the app hides it: it closes when the
/// app stops being in front or the privacy shield comes up, and does not
/// open under it.
@MainActor
final class LedgerAgentMacHistoryController: UIViewController, UICollectionViewDelegate, UITextFieldDelegate {
    typealias Section = LedgerAgentHistoryListing.Section

    static let preferredSize = CGSize(width: 360, height: 520)

    /// What a row shows; a row is drawn again only when it changed.
    struct Row: Equatable {
        var title: String
        var time: String
        var current: Bool
        var running: Bool
        var unwritten: Bool
        var pinned: Bool
    }

    private let session: LedgerSession
    private let sessions = LedgerAgentSessions.shared
    /// 新对话, as the toolbar's own button does it.
    private let onNew: () -> Void

    private let searchField = UISearchTextField()
    private let newButton = UIButton(type: .system)
    private var collection: UICollectionView!
    private var source: UICollectionViewDiffableDataSource<Section, UUID>!
    private let emptyLabel = UILabel()
    private let footer = UIView()
    private let countLabel = UILabel()
    private let clearButton = UIButton(type: .system)
    /// Kept here: the popover holds its delegate weakly.
    private let popoverAdaptivity = LedgerAgentPopoverDelegate()

    private var bag = Set<AnyCancellable>()
    private var reloadScheduled = false
    private var query = ""
    private var order: [UUID] = []
    private var rows: [UUID: Row] = [:]
    private var saved: [UUID: LedgerAgentSavedConversation] = [:]
    /// The highlighted row: Return opens it.
    private var cursor: UUID?

    init(session: LedgerSession, onNew: @escaping () -> Void) {
        self.session = session
        self.onNew = onNew
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .popover
        preferredContentSize = Self.preferredSize
        popoverPresentationController?.delegate = popoverAdaptivity
        popoverPresentationController?.permittedArrowDirections = [.up, .down]
    }

    required init?(coder: NSCoder) { nil }

    /// Whether the history may open now: not while the app hides the ledger.
    static func mayOpen(_ session: LedgerSession) -> Bool {
        !session.privacyShielded && UIApplication.shared.applicationState == .active
    }

    // MARK: Building

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildHeader()
        buildList()
        buildFooter()

        sessions.objectWillChange.sink { [weak self] _ in self?.scheduleReload() }.store(in: &bag)
        // A conversation starting or ending an answer shows on its row.
        sessions.$current.map(\.objectWillChange).switchToLatest()
            .sink { [weak self] _ in self?.scheduleReload() }.store(in: &bag)
        sessions.$background.map { $0?.objectWillChange.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher() }
            .switchToLatest().sink { [weak self] _ in self?.scheduleReload() }.store(in: &bag)
        // Nothing of the ledger stays up behind the privacy shield.
        session.$privacyShielded.filter { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.close() }.store(in: &bag)
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.close() }.store(in: &bag)
        reload(animated: false)
    }

    /// When the popover last went away. A click on the clock while it is up
    /// first closes it (a click outside) and then reaches the clock: that
    /// click must not open it again.
    private(set) static var closedAt: Date?

    static var justClosed: Bool {
        closedAt.map { Date().timeIntervalSince($0) < 0.35 } ?? false
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if presentedViewController == nil { Self.closedAt = Date() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        searchField.becomeFirstResponder()
        scrollToCursor()
    }

    private func buildHeader() {
        searchField.placeholder = String(localized: "搜索对话")
        searchField.font = .systemFont(ofSize: 13)
        searchField.autocorrectionType = .no
        searchField.returnKeyType = .go
        searchField.delegate = self
        searchField.accessibilityIdentifier = "ledger-agent-history-search-field"
        searchField.addAction(UIAction { [weak self] _ in self?.queryChanged() }, for: .editingChanged)

        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "square.and.pencil",
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .regular))
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .zero
        newButton.configuration = configuration
        newButton.accessibilityLabel = String(localized: "新对话")
        newButton.accessibilityIdentifier = "ledger-agent-new"
        newButton.toolTip = String(localized: "新对话") + " (⇧⌘N)"
        newButton.addAction(UIAction { [weak self] _ in self?.startNew() }, for: .touchUpInside)

        for subview in [searchField, newButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
            searchField.heightAnchor.constraint(equalToConstant: 28),
            newButton.leadingAnchor.constraint(equalTo: searchField.trailingAnchor, constant: 6),
            newButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            newButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            newButton.widthAnchor.constraint(equalToConstant: 28),
            newButton.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    private func buildList() {
        let layout = UICollectionViewCompositionalLayout { _, environment in
            var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
            configuration.showsSeparators = false
            configuration.backgroundColor = .clear
            configuration.headerMode = .supplementary
            configuration.headerTopPadding = 0
            let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
            // Headings scroll with their rows (see `LedgerScrollingSection`).
            for header in section.boundarySupplementaryItems { header.pinToVisibleBounds = false }
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 4, trailing: 6)
            return section
        }
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collection.backgroundColor = .clear
        collection.delegate = self
        collection.allowsSelection = true
        collection.accessibilityIdentifier = "ledger-agent-history-list"
        collection.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collection)

        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        let emptyHost = UIView()
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyHost.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.leadingAnchor.constraint(equalTo: emptyHost.leadingAnchor, constant: 28),
            emptyHost.trailingAnchor.constraint(equalTo: emptyLabel.trailingAnchor, constant: 28),
            emptyLabel.centerYAnchor.constraint(equalTo: emptyHost.centerYAnchor, constant: -20),
        ])
        collection.backgroundView = emptyHost

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        collection.addGestureRecognizer(hover)

        let rowCell = UICollectionView.CellRegistration<LedgerAgentMacHistoryCell, UUID> { [weak self] cell, _, id in
            guard let self, let row = rows[id] else { return }
            cell.show(row, cursor: id == cursor)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] cell, _, path in
            guard let self, let section = source.sectionIdentifier(for: path.section) else { return }
            var content = UIListContentConfiguration.plainHeader()
            content.text = section.title
            content.textProperties.font = .systemFont(ofSize: 11, weight: .semibold)
            content.textProperties.color = .secondaryLabel
            content.textProperties.transform = .none
            content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 3, trailing: 10)
            cell.contentConfiguration = content
            cell.backgroundConfiguration = .clear()
            cell.accessibilityTraits = .header
        }
        source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, path, id in
            collection.dequeueConfiguredReusableCell(using: rowCell, for: path, item: id)
        }
        source.supplementaryViewProvider = { collection, _, path in
            collection.dequeueConfiguredReusableSupplementary(using: header, for: path)
        }

        NSLayoutConstraint.activate([
            collection.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            collection.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
        ])
    }

    private func buildFooter() {
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabel
        var configuration = UIButton.Configuration.plain()
        configuration.title = String(localized: "清空历史")
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.systemFont(ofSize: 11)
            return attributes
        }
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4)
        clearButton.configuration = configuration
        clearButton.accessibilityIdentifier = "ledger-agent-history-clear"
        clearButton.addAction(UIAction { [weak self] _ in self?.confirmClear() }, for: .touchUpInside)

        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)
        for subview in [countLabel, clearButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            footer.topAnchor.constraint(equalTo: collection.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 30),
            countLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 16),
            countLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -10),
            clearButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            clearButton.leadingAnchor.constraint(greaterThanOrEqualTo: countLabel.trailingAnchor, constant: 8),
        ])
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

    private func reload(animated: Bool, resetCursor: Bool = false) {
        guard isViewLoaded else { return }
        let all = sessions.saved
        let listing = LedgerAgentHistoryListing(all, query: query)
        let now = Date()
        var next: [UUID: Row] = [:]
        var changed: [UUID] = []
        var snapshot = NSDiffableDataSourceSnapshot<Section, UUID>()
        for group in listing.groups {
            snapshot.appendSections([group.section])
            snapshot.appendItems(group.items.map(\.id), toSection: group.section)
            for item in group.items {
                let row = Row(title: item.title, time: LedgerAgentHistoryListing.shortTime(of: item.lastActive, now: now),
                              current: item.id == sessions.current.id, running: isRunning(item.id),
                              unwritten: item.unwrittenChange, pinned: item.pinnedAt != nil)
                if let old = rows[item.id], old != row { changed.append(item.id) }
                next[item.id] = row
            }
        }
        rows = next
        order = listing.order
        saved = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let oldCursor = cursor
        if resetCursor || cursor.map({ !order.contains($0) }) ?? true {
            cursor = LedgerAgentHistoryListing.initialCursor(current: sessions.current.id, searching: !query.isEmpty,
                                                             in: order)
        }
        for id in [oldCursor, cursor].compactMap({ $0 }) where oldCursor != cursor && next[id] != nil {
            if !changed.contains(id) { changed.append(id) }
        }

        emptyLabel.text = listing.hasHistory ? String(localized: "没有匹配的对话。")
            : String(localized: "还没有历史对话。问过的问题会按账本存在本机。")
        emptyLabel.isHidden = !listing.isEmpty
        countLabel.text = all.isEmpty ? nil : String(localized: "\(all.count) 个对话")
        clearButton.isHidden = all.isEmpty

        let current = source.snapshot()
        snapshot.reconfigureItems(changed.filter { current.indexOfItem($0) != nil && snapshot.indexOfItem($0) != nil })
        guard snapshot.sectionIdentifiers != current.sectionIdentifiers
            || snapshot.itemIdentifiers != current.itemIdentifiers || !changed.isEmpty else { return }
        source.apply(snapshot, animatingDifferences: animated && !UIAccessibility.isReduceMotionEnabled)
        if resetCursor { scrollToCursor() }
    }

    // MARK: The highlighted row

    private func moveCursor(to id: UUID?, scroll: Bool) {
        guard id != cursor else { return }
        let old = cursor
        cursor = id
        for id in [old, id].compactMap({ $0 }) {
            guard let path = source.indexPath(for: id), let row = rows[id],
                  let cell = collection.cellForItem(at: path) as? LedgerAgentMacHistoryCell else { continue }
            cell.show(row, cursor: id == cursor)
        }
        if scroll { scrollToCursor() }
    }

    private func scrollToCursor() {
        guard let cursor, let path = source.indexPath(for: cursor),
              let frame = collection.layoutAttributesForItem(at: path)?.frame else { return }
        // A heading above the first row of a section comes into view with it.
        collection.scrollRectToVisible(frame.insetBy(dx: 0, dy: -26), animated: false)
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            if let path = collection.indexPathForItem(at: recognizer.location(in: collection)),
               let id = source.itemIdentifier(for: path) {
                moveCursor(to: id, scroll: false)
            }
        default:
            break
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        // An alert of ours (重命名, 删除) has the keys to itself: the
        // responder chain runs from it through this controller.
        guard presentedViewController == nil else { return [] }
        let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(moveUp))
        let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(moveDown))
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapePressed))
        let open = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(openCursor))
        // Before the search field's own use of them (to the start or end of
        // its text, or nothing).
        for command in [up, down, escape] { command.wantsPriorityOverSystemBehavior = true }
        return [up, down, escape, open]
    }

    @objc private func moveUp() {
        moveCursor(to: LedgerAgentHistoryListing.step(from: cursor, by: -1, in: order), scroll: true)
    }

    @objc private func moveDown() {
        moveCursor(to: LedgerAgentHistoryListing.step(from: cursor, by: 1, in: order), scroll: true)
    }

    /// Clears a search first, as Spotlight does; with none it closes.
    @objc private func escapePressed() {
        if !(searchField.text ?? "").isEmpty {
            searchField.text = ""
            queryChanged()
        } else {
            close()
        }
    }

    @objc private func openCursor() {
        guard let cursor else { return }
        open(cursor)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        openCursor()
        return false
    }

    private func queryChanged() {
        let text = searchField.text ?? ""
        guard text != query else { return }
        query = text
        reload(animated: false, resetCursor: true)
    }

    // MARK: Opening

    private func open(_ id: UUID) {
        sessions.open(id)
        close()
    }

    private func startNew() {
        onNew()
        close()
    }

    private func close() {
        guard presentingViewController != nil, !isBeingDismissed else { return }
        // An alert of ours goes with it.
        presentingViewController?.dismiss(animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let id = source.itemIdentifier(for: indexPath) else { return }
        open(id)
    }

    // MARK: The right click

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let path = indexPaths.first,
              let id = source.itemIdentifier(for: path), let item = saved[id] else { return nil }
        return UIContextMenuConfiguration(identifier: id.uuidString as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var top: [UIMenuElement] = [
                UIAction(title: String(localized: "打开"), image: UIImage(systemName: "arrow.up.forward.app")) { [weak self] _ in
                    self?.open(id)
                },
                UIAction(title: String(localized: "重命名"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                    self?.rename(item)
                },
                UIAction(title: item.pinnedAt == nil ? String(localized: "置顶") : String(localized: "取消置顶"),
                         image: UIImage(systemName: item.pinnedAt == nil ? "pin" : "pin.slash")) { [weak self] _ in
                    self?.sessions.setPinned(id, item.pinnedAt == nil)
                },
            ]
            // A conversation is not shared as text while privacy protection
            // masks amounts.
            if session.amountsVisible {
                top.append(UIAction(title: String(localized: "分享"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                    self?.share(item)
                })
            }
            var children: [UIMenuElement] = [UIMenu(options: .displayInline, children: top)]
            // The one answering cannot be deleted.
            if !isRunning(id) {
                children.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: String(localized: "删除…"), image: UIImage(systemName: "trash"),
                             attributes: .destructive) { [weak self] _ in self?.confirmDelete(item) },
                ]))
            }
            return UIMenu(children: children)
        }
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
        let save = UIAlertAction(title: String(localized: "保存"), style: .default) { [weak alert] _ in
            LedgerAgentSessions.shared.rename(item.id, to: alert?.textFields?.first?.text ?? "", shown: shown)
        }
        alert.addAction(save)
        alert.preferredAction = save
        present(alert, animated: true)
    }

    private func confirmDelete(_ item: LedgerAgentSavedConversation) {
        let alert = UIAlertController(title: String(localized: "删除这个对话？"), message: item.title, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "删除"), style: .destructive) { _ in
            LedgerAgentSessions.shared.delete(item.id)
        })
        present(alert, animated: true)
    }

    private func confirmClear() {
        let alert = UIAlertController(title: String(localized: "清空这本账本的全部历史对话？"), message: nil,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "清空"), style: .destructive) { _ in
            LedgerAgentSessions.shared.deleteAll()
        })
        present(alert, animated: true)
    }

    private func share(_ item: LedgerAgentSavedConversation) {
        let sheet = UIActivityViewController(activityItems: [item.plainTextExport()], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            if let path = source.indexPath(for: item.id), let cell = collection.cellForItem(at: path) {
                popover.sourceView = cell
                popover.sourceRect = cell.bounds
            } else {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            }
        }
        present(sheet, animated: true)
    }
}

/// Keeps a popover a popover in every width.
@MainActor
final class LedgerAgentPopoverDelegate: NSObject, UIPopoverPresentationControllerDelegate {
    func adaptivePresentationStyle(for controller: UIPresentationController,
                                   traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}

/// One conversation in the Mac's history: its name on one line and the short
/// time at the end (正在回答… while it answers), about 30pt tall. The
/// conversation on screen is in semibold with a check before it; the
/// highlighted row (the keyboard's and the pointer's) sits on a rounded
/// fill. A pin marks a pinned one, a dot one with an unwritten change.
final class LedgerAgentMacHistoryCell: UICollectionViewListCell {
    private let mark = UIImageView()
    private let titleLabel = UILabel()
    private let timeLabel = UILabel()
    private let dot = UIView()
    private let fill = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        fill.layer.cornerRadius = 6
        fill.layer.cornerCurve = .continuous
        mark.contentMode = .center
        mark.tintColor = .secondaryLabel
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = .secondaryLabel
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        dot.backgroundColor = .secondaryLabel
        dot.layer.cornerRadius = 3
        for view in [fill, mark, titleLabel, timeLabel, dot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        let height = contentView.heightAnchor.constraint(equalToConstant: 30)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            fill.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            fill.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            fill.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
            fill.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
            mark.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            mark.widthAnchor.constraint(equalToConstant: 16),
            mark.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 4),
            titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 6),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            dot.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            dot.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            timeLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6),
            timeLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            timeLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
        ])
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ row: LedgerAgentMacHistoryController.Row, cursor: Bool) {
        let symbol = row.current ? "checkmark" : row.pinned ? "pin.fill" : nil
        mark.image = symbol.flatMap {
            UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        }
        mark.tintColor = row.current ? .label : .tertiaryLabel
        titleLabel.text = row.title
        titleLabel.font = .systemFont(ofSize: 13, weight: row.current ? .semibold : .regular)
        timeLabel.text = row.running ? String(localized: "正在回答…") : row.time
        dot.alpha = row.unwritten && !row.running ? 1 : 0
        fill.backgroundColor = cursor ? .ledgerThemed(.selected) : .clear
        accessibilityLabel = row.title
        var value: [String] = [row.time]
        if row.running { value.append(String(localized: "正在回答…")) }
        if row.unwritten { value.append(String(localized: "有未写入的草稿改动")) }
        accessibilityValue = value.joined(separator: ", ")
        accessibilityTraits = row.current ? [.button, .selected] : .button
    }

    override var isHighlighted: Bool {
        didSet { fill.alpha = isHighlighted ? 0.6 : 1 }
    }
}
#endif
