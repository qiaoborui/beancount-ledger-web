#if os(iOS)
import SwiftUI
import UIKit

// The conversation column of a wide page: its header, the field to search in,
// and the conversations in sections whose headings stay under the field.

/// The column's sizes, which grow with the text.
private struct ColumnType: Equatable {
    var category: UIContentSizeCategory

    static let mac: Bool = {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }()

    private func scaled(_ size: CGFloat, _ style: UIFont.TextStyle) -> CGFloat {
        UIFontMetrics(forTextStyle: style).scaledValue(for: size, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    var header: UIFont { .systemFont(ofSize: scaled(LedgerType.title, .headline), weight: .semibold) }
    var search: UIFont { .systemFont(ofSize: scaled(LedgerType.body, .subheadline)) }
    var title: UIFont { .systemFont(ofSize: scaled(LedgerType.body, .subheadline), weight: .medium) }
    var preview: UIFont { .systemFont(ofSize: scaled(LedgerType.note, .footnote)) }
    var empty: UIFont { .systemFont(ofSize: scaled(LedgerType.note, .footnote), weight: .medium) }
    var time: UIFont { UIFont.systemFont(ofSize: scaled(LedgerType.note, .caption2)).ledgerMonospacedDigits }
    var section: UIFont { .systemFont(ofSize: scaled(LedgerType.note, .caption1), weight: .semibold) }
    var field: CGFloat { scaled(Self.mac ? 40 : 36, .body) }
}

/// What the column shows, and what it tells of.
struct LedgerUIHistoryColumn: UIViewControllerRepresentable {
    var content: LedgerAgentHistoryColumnContent
    var query: String
    var redacted: Bool
    var canShare: Bool
    /// The search field is written in each time this grows.
    var focus: Int
    var write: (String) -> Void
    var actions: LedgerAgentHistoryColumnActions
    var rename: (LedgerAgentHistoryEntry) -> Void
    var delete: (LedgerAgentHistoryEntry) -> Void
    var clear: () -> Void

    func makeUIViewController(context: Context) -> LedgerUIHistoryColumnController {
        LedgerUIHistoryColumnController(category: UIContentSizeCategory(context.environment.dynamicTypeSize))
    }

    func updateUIViewController(_ controller: LedgerUIHistoryColumnController, context: Context) {
        controller.show(self, category: UIContentSizeCategory(context.environment.dynamicTypeSize))
    }
}

@MainActor
final class LedgerUIHistoryColumnController: UIViewController {
    private typealias Section = LedgerAgentHistoryListing.Section

    private var type: ColumnType
    private var column: LedgerUIHistoryColumn?
    private var entries: [UUID: LedgerAgentHistoryEntry] = [:]
    /// The row under the pointer, and the one the keyboard is on.
    private var hovered: UUID?
    private var cursor: UUID?
    private var focus = 0

    private let name = UILabel()
    private let more = ColumnIcon("ellipsis", label: String(localized: "更多"), identifier: "ledger-agent-history-more")
    private let compose = ColumnIcon("square.and.pencil", label: String(localized: "新对话"), identifier: "ledger-agent-history-new")
    private let close = ColumnIcon("sidebar.right", label: String(localized: "关闭"), identifier: nil)
    private let box = ColumnField()
    private let nothing = ColumnEmpty()
    private var collection: UICollectionView!
    private var source: UICollectionViewDiffableDataSource<Section, UUID>!

    init(category: UIContentSizeCategory) {
        type = ColumnType(category: category)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "ledger-agent-history-column"
        name.text = String(localized: "历史对话")
        name.textColor = .ledgerThemed(.ink)
        name.accessibilityTraits = .header
        name.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        more.showsMenuAsPrimaryAction = true
        compose.toolTip = String(localized: "新对话") + " (⇧⌘N)"
        compose.addAction(UIAction { [weak self] _ in self?.column?.actions.new() }, for: .touchUpInside)
        close.toolTip = String(localized: "关闭")
        close.addAction(UIAction { [weak self] _ in self?.column?.actions.close?() }, for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [name, more, compose, close])
        header.spacing = 2
        header.setCustomSpacing(10, after: name)
        header.alignment = .center

        box.field.addAction(UIAction { [weak self] _ in self?.wrote() }, for: .editingChanged)
        box.clear.addAction(UIAction { [weak self] _ in self?.empty() }, for: .touchUpInside)
        box.field.move = { [weak self] in self?.move($0) }
        box.field.leave = { [weak self] in self?.leave() }
        box.field.submit = { [weak self] in self?.openCursor() }

        collection = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        collection.backgroundColor = .clear
        collection.delegate = self
        collection.keyboardDismissMode = .interactive
        collection.alwaysBounceVertical = true
        collection.contentInset.bottom = 16
        collection.contentInsetAdjustmentBehavior = .never
        // The headings have a ground of their own; the system's would be a
        // lighter band past both of their ends.
        if #available(iOS 26.0, *) { collection.topEdgeEffect.isHidden = true }
        collection.accessibilityIdentifier = "ledger-agent-history-list"

        for part in [header, box, collection!, nothing] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            // The Mac toolbar's height under it, the assistant bar's on an
            // iPad, so the two read as one row.
            header.heightAnchor.constraint(equalToConstant: ColumnType.mac ? 40 : LedgerAgentBarView.contentHeight),
            box.topAnchor.constraint(equalTo: header.bottomAnchor),
            box.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            box.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            collection.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 6),
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collection.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            nothing.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            nothing.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            // Somewhat over the middle.
            nothing.centerYAnchor.constraint(equalTo: collection.centerYAnchor, constant: -30),
        ])
        makeSource()
        dress()
    }

    // MARK: What it shows

    func show(_ next: LedgerUIHistoryColumn, category: UIContentSizeCategory) {
        loadViewIfNeeded()
        let last = column
        column = next
        let grown = category != type.category
        if grown {
            type = ColumnType(category: category)
            dress()
        }
        if box.field.markedTextRange == nil, box.field.text != next.query { box.field.text = next.query }
        box.clear.isHidden = next.query.isEmpty
        close.isHidden = next.actions.close == nil
        if last?.content.total != next.content.total { more.menu = menu(of: next.content) }

        let order = next.content.order
        if last?.query != next.query { cursor = next.query.isEmpty ? nil : order.first }
        if last?.content.order != order {
            if let kept = cursor, !order.contains(kept) { cursor = nil }
            if !next.query.isEmpty, cursor == nil { cursor = order.first }
            if let kept = hovered, !order.contains(kept) { hovered = nil }
        }

        let old = entries
        entries = Dictionary(next.content.groups.flatMap(\.entries).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let all = grown || last?.redacted != next.redacted
        if all || last?.content != next.content {
            var snapshot = NSDiffableDataSourceSnapshot<Section, UUID>()
            for group in next.content.groups {
                snapshot.appendSections([group.section])
                snapshot.appendItems(group.entries.map(\.id), toSection: group.section)
            }
            // The first heading has less room over it than the others.
            if all || last?.content.groups.map(\.section) != next.content.groups.map(\.section) {
                source.applySnapshotUsingReloadData(snapshot)
            } else {
                snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { old[$0] != nil && old[$0] != entries[$0] })
                source.apply(snapshot, animatingDifferences: false)
            }
        }
        collection.isUserInteractionEnabled = !next.redacted
        // Grey bars say nothing.
        collection.accessibilityElementsHidden = next.redacted
        collection.isHidden = next.content.isEmpty
        nothing.isHidden = !next.content.isEmpty
        nothing.show(searched: next.content.hasHistory, font: type.empty)
        // The first match is the one Return opens: in sight.
        if last?.query != next.query, !next.query.isEmpty { collection.contentOffset.y = 0 }
        mark()
        if focus != next.focus {
            focus = next.focus
            DispatchQueue.main.async { [weak self] in self?.box.field.becomeFirstResponder() }
        }
    }

    private func dress() {
        name.font = type.header
        box.dress(font: type.search, height: type.field)
    }

    private func menu(of content: LedgerAgentHistoryColumnContent) -> UIMenu {
        guard content.hasHistory else {
            return UIMenu(children: [UIAction(title: String(localized: "还没有对话"), attributes: .disabled) { _ in }])
        }
        return UIMenu(children: [UIMenu(title: String(localized: "\(content.total) 个对话"), options: .displayInline, children: [
            UIAction(title: String(localized: "清空历史…"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.column?.clear()
            },
        ])])
    }

    // MARK: The list

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { index, _ in
            let gap: CGFloat = ColumnType.mac ? 4 : 1
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(54))
            let section = NSCollectionLayoutSection(group: .vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)]))
            section.interGroupSpacing = gap
            section.contentInsets = NSDirectionalEdgeInsets(top: gap, leading: 8, bottom: gap, trailing: 8)
            let heading = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(index == 0 ? 28 : 36)),
                elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)
            heading.pinToVisibleBounds = true
            section.boundarySupplementaryItems = [heading]
            return section
        }
    }

    private func makeSource() {
        let rows = UICollectionView.CellRegistration<ColumnCell, UUID> { [weak self] cell, _, id in
            guard let self, let entry = entries[id] else { return }
            cell.fill(entry, type: type, redacted: column?.redacted == true)
            cell.mark(current: entry.current, lit: lit(id))
            cell.hover = { [weak self] inside in self?.hover(id, inside) }
        }
        let headings = UICollectionView.SupplementaryRegistration<ColumnHeading>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, index in
            guard let self, let groups = column?.content.groups, groups.indices.contains(index.section) else { return }
            view.fill(groups[index.section].section.title, font: type.section, first: index.section == 0, redacted: column?.redacted == true)
        }
        source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, index, id in
            collection.dequeueConfiguredReusableCell(using: rows, for: index, item: id)
        }
        source.supplementaryViewProvider = { collection, _, index in
            collection.dequeueConfiguredReusableSupplementary(using: headings, for: index)
        }
    }

    private func lit(_ id: UUID) -> Bool { id == hovered || id == cursor }

    private func hover(_ id: UUID, _ inside: Bool) {
        if inside { hovered = id } else if hovered == id { hovered = nil }
        mark()
    }

    /// Draws the rows' grounds anew.
    private func mark() {
        for index in collection.indexPathsForVisibleItems {
            guard let id = source.itemIdentifier(for: index), let cell = collection.cellForItem(at: index) as? ColumnCell else { continue }
            cell.mark(current: entries[id]?.current == true, lit: lit(id))
        }
    }

    // MARK: The keyboard

    private func wrote() {
        guard let column, box.field.text != column.query else { return }
        column.write(box.field.text ?? "")
    }

    private func empty() {
        box.field.text = ""
        column?.write("")
    }

    /// Esc clears the search, then leaves it.
    private func leave() {
        guard box.field.text?.isEmpty != false else { return empty() }
        box.field.resignFirstResponder()
        column?.actions.close?()
    }

    private func move(_ delta: Int) {
        guard let column, !column.redacted else { return }
        let start = cursor ?? (column.query.isEmpty ? column.content.groups.flatMap(\.entries).first(where: \.current)?.id : nil)
        cursor = LedgerAgentHistoryListing.step(from: start, by: delta, in: column.content.order)
        mark()
        guard let cursor, let index = source.indexPath(for: cursor), let row = collection.layoutAttributesForItem(at: index)?.frame else { return }
        // Clear of the heading that stays over it.
        let heading = collection.layoutAttributesForSupplementaryElement(ofKind: UICollectionView.elementKindSectionHeader,
                                                                         at: IndexPath(item: 0, section: index.section))?.frame.height ?? 0
        collection.scrollRectToVisible(CGRect(x: row.minX, y: row.minY - heading, width: row.width, height: row.height + heading), animated: false)
        mark()
    }

    private func openCursor() {
        guard let column, !column.redacted, let id = cursor ?? (column.query.isEmpty ? nil : column.content.order.first) else { return }
        column.actions.open(id)
    }
}

extension LedgerUIHistoryColumnController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let id = source.itemIdentifier(for: indexPath) else { return }
        column?.actions.open(id)
    }

    /// A row that comes in from outside may have been lit or not since it was drawn.
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let id = source.itemIdentifier(for: indexPath) else { return }
        (cell as? ColumnCell)?.mark(current: entries[id]?.current == true, lit: lit(id))
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let index = indexPaths.first, let id = source.itemIdentifier(for: index), let entry = entries[id] else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in self?.menu(for: entry) }
    }

    private func menu(for entry: LedgerAgentHistoryEntry) -> UIMenu {
        var actions = [
            UIAction(title: String(localized: "重命名…"), image: UIImage(systemName: "pencil")) { [weak self] _ in self?.column?.rename(entry) },
            UIAction(title: entry.pinned ? String(localized: "取消置顶") : String(localized: "置顶"),
                     image: UIImage(systemName: entry.pinned ? "pin.slash" : "pin")) { [weak self] _ in
                self?.column?.actions.setPinned(entry.id, !entry.pinned)
            },
        ]
        // Not as text while privacy protection masks amounts.
        if column?.canShare == true {
            actions.append(UIAction(title: String(localized: "分享"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.column?.actions.share(entry.id)
            })
        }
        // The one answering cannot be deleted.
        guard !entry.running else { return UIMenu(children: actions) }
        let delete = UIAction(title: String(localized: "删除…"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.column?.delete(entry)
        }
        return UIMenu(children: actions + [UIMenu(options: .displayInline, children: [delete])])
    }
}

// MARK: - Header and field

/// A header button: `secondary`, ink and a faint rounded fill under the
/// pointer or a press, on a 36pt target.
@MainActor
private final class ColumnIcon: UIButton {
    private var hovering = false

    init(_ symbol: String, label: String, identifier: String?) {
        super.init(frame: .zero)
        // The same while pressed, or it would be drawn darker.
        for state in [UIControl.State.normal, .highlighted] { setImage(LedgerAgentRowType.symbol(symbol, size: 16), for: state) }
        accessibilityLabel = label
        accessibilityIdentifier = identifier
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 36), heightAnchor.constraint(equalToConstant: 36)])
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered)))
        paint()
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool { didSet { paint() } }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        hovering = recognizer.state == .began || recognizer.state == .changed
        paint()
    }

    private func paint() {
        tintColor = .ledgerThemed(hovering || isHighlighted ? .ink : .secondary)
        backgroundColor = .ledgerThemed(.ink).withAlphaComponent(isHighlighted ? 0.09 : hovering ? 0.05 : 0)
    }
}

/// The search field on the page's colour, with a line that darkens while it
/// is written in. A tap anywhere on it writes.
@MainActor
private final class ColumnField: UIView {
    let field = ColumnTextField()
    let clear = UIButton(type: .custom)
    private lazy var tall = heightAnchor.constraint(equalToConstant: 36)

    init() {
        super.init(frame: .zero)
        backgroundColor = .ledgerThemed(.page)
        layer.cornerRadius = LedgerRound.small
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        field.placeholder = String(localized: "搜索对话")
        field.textColor = .ledgerThemed(.ink)
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.returnKeyType = .search
        field.accessibilityIdentifier = "ledger-agent-history-search-field"
        field.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        for event in [UIControl.Event.editingDidBegin, .editingDidEnd] {
            field.addAction(UIAction { [weak self] _ in self?.paint() }, for: event)
        }
        clear.setImage(LedgerAgentRowType.symbol("xmark.circle.fill", size: 15), for: .normal)
        clear.tintColor = .ledgerThemed(.meta)
        clear.accessibilityLabel = String(localized: "清除")
        let glass = LedgerUI.symbol("magnifyingglass", size: 13, weight: .medium, color: .ledgerThemed(.meta))
        let row = LedgerUI.stack([glass, field, clear], axis: .horizontal, spacing: 6, alignment: .center)
        LedgerUIPins(row, in: self).set(NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
        NSLayoutConstraint.activate([tall, clear.widthAnchor.constraint(equalToConstant: 20), clear.heightAnchor.constraint(equalToConstant: 20)])
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ColumnField, _) in view.paint() }
        paint()
    }

    required init?(coder: NSCoder) { nil }

    func dress(font: UIFont, height: CGFloat) {
        field.font = font
        tall.constant = height
    }

    @objc private func tapped() { field.becomeFirstResponder() }

    private func paint() {
        layer.borderColor = UIColor.ledgerThemed(field.isFirstResponder ? .edge : .rule).resolvedColor(with: traitCollection).cgColor
    }
}

/// A field whose ↑ ↓ and Esc are the list's.
@MainActor
private final class ColumnTextField: UITextField, UITextFieldDelegate {
    var move: (Int) -> Void = { _ in }
    var leave: () -> Void = {}
    var submit: () -> Void = {}

    init() {
        super.init(frame: .zero)
        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    override var keyCommands: [UIKeyCommand]? {
        // While words are being composed the keys choose among them.
        guard markedTextRange == nil else { return super.keyCommands }
        let own = [
            UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(down)),
            UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(up)),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape)),
        ]
        for command in own { command.wantsPriorityOverSystemBehavior = true }
        return (super.keyCommands ?? []) + own
    }

    @objc private func down() { move(1) }
    @objc private func up() { move(-1) }
    @objc private func escape() { leave() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submit()
        textField.resignFirstResponder()
        return true
    }
}

/// Nothing saved, or nothing found.
@MainActor
private final class ColumnEmpty: UIView {
    private let icon = UIImageView()
    private let words = UILabel()

    init() {
        super.init(frame: .zero)
        icon.tintColor = .ledgerThemed(.meta)
        words.textColor = .ledgerThemed(.secondary)
        words.textAlignment = .center
        words.numberOfLines = 0
        LedgerUIPins(LedgerUI.stack([icon, words], spacing: 10, alignment: .center), in: self).set(.zero)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityIdentifier = "ledger-agent-history-empty"
    }

    required init?(coder: NSCoder) { nil }

    func show(searched: Bool, font: UIFont) {
        icon.image = LedgerAgentRowType.symbol(searched ? "magnifyingglass" : "bubble.left.and.text.bubble.right", size: 28)
        words.font = font
        words.text = searched ? String(localized: "没有匹配的对话。") : String(localized: "还没有对话")
        accessibilityLabel = words.text
    }
}

// MARK: - Rows

/// A line that a grey bar stands for while it may not be read.
@MainActor
private final class ColumnLine: UILabel {
    var redacted = false { didSet { if redacted != oldValue { setNeedsDisplay() } } }

    override func drawText(in rect: CGRect) {
        guard redacted else { return super.drawText(in: rect) }
        // As SwiftUI draws a placeholder: half an em for a character, however wide it is.
        let width = min(rect.width, CGFloat(text?.count ?? 0) * font.pointSize * 0.48), height = font.capHeight
        let color = textColor.resolvedColor(with: traitCollection)
        color.withAlphaComponent(color.cgColor.alpha * 0.16).setFill()
        let trailing = (effectiveUserInterfaceLayoutDirection == .rightToLeft) != (textAlignment == .right)
        UIBezierPath(roundedRect: CGRect(x: trailing ? rect.maxX - width : rect.minX, y: rect.midY - height / 2,
                                         width: width, height: height), cornerRadius: 2).fill()
    }
}

/// Small semibold text with room above it, on the column's own ground.
@MainActor
private final class ColumnHeading: UICollectionReusableView {
    private let words = ColumnLine()
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .ledgerThemed(.sunken)
        words.textColor = .ledgerThemed(.meta)
        words.accessibilityTraits = .header
        pins = LedgerUIPins(words, in: self, bottom: 4)
    }

    required init?(coder: NSCoder) { nil }

    func fill(_ text: String, font: UIFont, first: Bool, redacted: Bool) {
        words.text = text
        words.font = font
        words.redacted = redacted
        pins.set(NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 0), top: first ? 8 : ColumnType.mac ? 22 : 16)
    }
}

/// One conversation: its title over the last reply on the left, the time over
/// its status on the right. The one on screen lies on the `selected` fill, the
/// pointer's and the keyboard's on a fainter one.
@MainActor
private final class ColumnCell: UICollectionViewCell {
    var hover: (Bool) -> Void = { _ in }
    private let ground = UIView()
    private let title = ColumnLine()
    private let preview = ColumnLine()
    private let time = ColumnLine()
    private let dot = LedgerUIWell(color: .ledgerThemed(.secondary), radius: nil)
    private let wheel = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        ground.layer.cornerRadius = 7
        ground.layer.cornerCurve = .continuous
        LedgerUIPins(ground, in: contentView).set(.zero)
        title.textColor = .ledgerThemed(.ink)
        preview.textColor = .ledgerThemed(.meta)
        time.textColor = .tertiaryLabel
        time.textAlignment = .right
        for line in [title, preview] {
            line.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            line.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        }
        time.setContentHuggingPriority(.required, for: .horizontal)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        wheel.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        let status = UIView()
        for view in [dot, wheel] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            status.addSubview(view)
            NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo: status.centerXAnchor), view.centerYAnchor.constraint(equalTo: status.centerYAnchor)])
        }
        NSLayoutConstraint.activate([
            status.widthAnchor.constraint(equalToConstant: 12), status.heightAnchor.constraint(equalToConstant: 12),
            dot.widthAnchor.constraint(equalToConstant: 6), dot.heightAnchor.constraint(equalToConstant: 6),
        ])
        let mac = ColumnType.mac
        let words = LedgerUI.stack([title, preview], spacing: mac ? 5 : 2)
        let end = LedgerUI.padded(LedgerUI.stack([time, status], spacing: 6, alignment: .trailing), UIEdgeInsets(top: 1, left: 0, bottom: 0, right: 0))
        end.setContentHuggingPriority(.required, for: .horizontal)
        let row = LedgerUI.stack([words, end], axis: .horizontal, spacing: 20, alignment: .top)
        let over: CGFloat = mac ? 13 : 9, side: CGFloat = mac ? 14 : 10
        LedgerUIPins(row, in: ground, top: over, bottom: over).set(NSDirectionalEdgeInsets(top: 0, leading: side, bottom: 0, trailing: side))
        ground.isAccessibilityElement = true
        contentView.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered)))
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool { didSet { ground.alpha = isHighlighted ? 0.75 : 1 } }

    override func prepareForReuse() {
        super.prepareForReuse()
        hover = { _ in }
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began: hover(true)
        case .ended, .cancelled, .failed: hover(false)
        default: break
        }
    }

    func fill(_ entry: LedgerAgentHistoryEntry, type: ColumnType, redacted: Bool) {
        title.text = entry.title.isEmpty ? String(localized: "新对话") : entry.title
        title.font = type.title
        // An empty line is as tall as a full one.
        preview.text = entry.preview.isEmpty ? " " : entry.preview
        preview.font = type.preview
        time.text = entry.time
        time.font = type.time
        for line in [title, preview, time] { line.redacted = redacted }
        dot.isHidden = entry.running || !entry.unwritten
        wheel.isHidden = !entry.running
        if wheel.isHidden { wheel.stopAnimating() } else { wheel.startAnimating() }
        var spoken = [entry.time]
        if entry.running { spoken.append(String(localized: "正在回答…")) }
        if entry.unwritten { spoken.append(String(localized: "有未写入的草稿改动")) }
        ground.accessibilityLabel = title.text
        ground.accessibilityValue = spoken.joined(separator: ", ")
        ground.accessibilityTraits = entry.current ? [.button, .selected] : .button
    }

    func mark(current: Bool, lit: Bool) {
        let color: UIColor = current ? .ledgerThemed(.selected) : .ledgerThemed(.ink).withAlphaComponent(lit ? 0.05 : 0)
        guard ground.backgroundColor != color else { return }
        UIView.animate(withDuration: window == nil ? 0 : 0.12, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.ground.backgroundColor = color }
    }
}
#endif
