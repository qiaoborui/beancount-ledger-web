#if os(iOS)
import SwiftUI
import UIKit

// A sheet that chooses what shows and in what order: the shown rows, each
// with a button that takes it out and a grip, the rest under 可添加, and
// 恢复默认. The SwiftUI sheet keeps the choice; this draws it.

/// One thing that can show.
struct LedgerUIArrangeRow: Equatable {
    var id: String
    var symbol: String
    var title: String
    var detail: String?
    /// What tests find the row's button by, and how VoiceOver says the one that takes it out.
    var identifier: String
    var spoken: String?
}

struct LedgerUIArrangement: Equatable {
    var heading: String
    var footnote: String
    var shown: [LedgerUIArrangeRow]
    var hidden: [LedgerUIArrangeRow]
    /// Whether another one fits.
    var takesMore = true
    var resetIdentifier: String
    var least: CGFloat = 44
}

struct LedgerUIArrangeActions {
    var order: ([String]) -> Void
    var remove: (String) -> Void
    var add: (String) -> Void
    var reset: () -> Void
}

@MainActor
final class LedgerUIArrangeController: LedgerUIPlainListController {
    private enum Part: Hashable { case shown, hidden, reset }

    private struct Item: Hashable {
        var part: Part
        var id: String
    }

    private let identifier: String
    private var arrangement: LedgerUIArrangement?
    private var actions: LedgerUIArrangeActions?
    private var typeSize: DynamicTypeSize?
    private var source: UICollectionViewDiffableDataSource<Part, Item>!

    init(identifier: String) {
        self.identifier = identifier
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func makeLayout() -> UICollectionViewLayout {
        let whole = UICollectionViewCompositionalLayoutConfiguration()
        whole.interSectionSpacing = 8
        return UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            var list = UICollectionLayoutListConfiguration(appearance: .plain)
            list.backgroundColor = .clear
            list.showsSeparators = false
            let part = self?.source?.sectionIdentifier(for: index)
            list.headerMode = part == .reset ? .none : .supplementary
            list.footerMode = part == .shown ? .supplementary : .none
            list.headerTopPadding = 0
            let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
            // The words scroll with their rows.
            section.boundarySupplementaryItems.forEach { $0.pinToVisibleBounds = false }
            return section
        }, configuration: whole)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.accessibilityIdentifier = identifier
        collection.contentInset.top = 22
        let rows = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in self?.fill(cell, item) }
        let captions = { [weak self] (kind: String) in
            UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: kind) { [weak self] cell, kind, index in
                self?.caption(cell, footer: kind == UICollectionView.elementKindSectionFooter, section: index.section)
            }
        }
        let headers = captions(UICollectionView.elementKindSectionHeader)
        let footers = captions(UICollectionView.elementKindSectionFooter)
        source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, index, item in
            collection.dequeueConfiguredReusableCell(using: rows, for: index, item: item)
        }
        source.supplementaryViewProvider = { collection, kind, index in
            collection.dequeueConfiguredReusableSupplementary(using: kind == UICollectionView.elementKindSectionHeader ? headers : footers, for: index)
        }
        source.reorderingHandlers.canReorderItem = { $0.part == .shown }
        source.reorderingHandlers.didReorder = { [weak self] change in
            guard let self else { return }
            let order = change.finalSnapshot.itemIdentifiers(inSection: .shown).map(\.id)
            arrangement?.shown.sort { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
            actions?.order(order)
        }
    }

    func show(_ next: LedgerUIArrangement, actions: LedgerUIArrangeActions, typeSize: DynamicTypeSize) {
        loadViewIfNeeded()
        self.actions = actions
        let first = arrangement == nil || typeSize != self.typeSize
        guard first || next != arrangement else { return }
        let last = arrangement
        arrangement = next
        self.typeSize = typeSize
        var snapshot = NSDiffableDataSourceSnapshot<Part, Item>()
        snapshot.appendSections([.shown])
        snapshot.appendItems(next.shown.map { Item(part: .shown, id: $0.id) })
        if !next.hidden.isEmpty {
            snapshot.appendSections([.hidden])
            snapshot.appendItems(next.hidden.map { Item(part: .hidden, id: $0.id) })
        }
        snapshot.appendSections([.reset])
        snapshot.appendItems([Item(part: .reset, id: "reset")])
        if first {
            source.applySnapshotUsingReloadData(snapshot)
            return
        }
        // A button can start or stop working though its row stays the same.
        let known = Set(source.snapshot().itemIdentifiers)
        let same = last?.shown == next.shown && last?.hidden == next.hidden && last?.takesMore == next.takesMore
        if !same { snapshot.reconfigureItems(snapshot.itemIdentifiers.filter(known.contains)) }
        source.apply(snapshot, animatingDifferences: view.window != nil && !UIAccessibility.isReduceMotionEnabled)
        if let index = source.index(for: .shown), let cell = collection.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: index)) as? UICollectionViewListCell {
            caption(cell, footer: false, section: index)
        }
    }

    // MARK: Drawing

    private func caption(_ cell: UICollectionViewListCell, footer: Bool, section: Int) {
        guard let arrangement else { return }
        let text = footer ? arrangement.footnote
            : source.sectionIdentifier(for: section) == .shown ? arrangement.heading : String(localized: "可添加")
        cell.contentConfiguration = LedgerUIFormWords(text: text, insets: NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20),
                                                       least: footer ? leastRow : 26)
        cell.backgroundConfiguration = .clear()
    }

    /// A system list's row: a line of body text and its margins.
    private var leastRow: CGFloat {
        let line = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
        return line + (traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 20 : 32)
    }

    private func fill(_ cell: UICollectionViewListCell, _ item: Item) {
        guard let arrangement else { return }
        cell.backgroundConfiguration = .clear()
        cell.accessories = []
        // What VoiceOver calls the row by when it speaks of its grip.
        cell.accessibilityLabel = arrangement.shown.first { $0.id == item.id }?.title
        switch item.part {
        case .shown:
            guard let row = arrangement.shown.first(where: { $0.id == item.id }) else { return }
            cell.contentConfiguration = ArrangeRow(row: row, shown: true, enabled: arrangement.shown.count > 1, least: max(arrangement.least, leastRow),
                                                   tap: LedgerUIFormAction { [weak self] in self?.actions?.remove(row.id) })
            #if targetEnvironment(macCatalyst)
            cell.accessories = [grip(row.id)]
            #else
            cell.accessories = [.reorder(displayed: .always)]
            #endif
        case .hidden:
            guard let row = arrangement.hidden.first(where: { $0.id == item.id }) else { return }
            cell.contentConfiguration = ArrangeRow(row: row, shown: false, enabled: arrangement.takesMore, least: max(arrangement.least, leastRow),
                                                   tap: LedgerUIFormAction { [weak self] in self?.actions?.add(row.id) })
        case .reset:
            cell.contentConfiguration = ArrangeReset(identifier: arrangement.resetIdentifier, least: leastRow,
                                                     tap: LedgerUIFormAction { [weak self] in self?.actions?.reset() })
        }
    }

    private func move(_ id: String, by step: Int) {
        guard var order = arrangement?.shown.map(\.id), let index = order.firstIndex(of: id), order.indices.contains(index + step) else { return }
        order.swapAt(index, index + step)
        actions?.order(order)
    }

    // MARK: Moving rows

    /// A row stays among the shown ones.
    @objc(collectionView:targetIndexPathForMoveOfItemFromOriginalIndexPath:atCurrentIndexPath:toProposedIndexPath:)
    func collectionView(_ collectionView: UICollectionView, targetIndexPathForMoveOfItemFromOriginalIndexPath original: IndexPath,
                        atCurrentIndexPath current: IndexPath, toProposedIndexPath proposed: IndexPath) -> IndexPath {
        guard proposed.section != original.section else { return proposed }
        let last = collectionView.numberOfItems(inSection: original.section) - 1
        return IndexPath(item: proposed.section < original.section ? 0 : last, section: original.section)
    }

    /// 上移 / 下移 on a right click.
    @objc(collectionView:contextMenuConfigurationForItemsAtIndexPaths:point:)
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        #if targetEnvironment(macCatalyst)
        guard let index = indexPaths.first, let item = source.itemIdentifier(for: index), item.part == .shown,
              let shown = arrangement?.shown.map(\.id) else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(children: [
                UIAction(title: String(localized: "上移"), image: UIImage(systemName: "arrow.up"),
                         attributes: shown.first == item.id ? .disabled : []) { _ in self?.move(item.id, by: -1) },
                UIAction(title: String(localized: "下移"), image: UIImage(systemName: "arrow.down"),
                         attributes: shown.last == item.id ? .disabled : []) { _ in self?.move(item.id, by: 1) },
            ])
        })
        #else
        return nil
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// A Mac's pointer does not start the list's own reorder drag, so the
    /// grip takes a plain one.
    private func grip(_ id: String) -> UICellAccessory {
        let grip = ArrangeGrip(id: id)
        grip.isAccessibilityElement = true
        grip.accessibilityIdentifier = "overview-section-grip-\(id)"
        grip.accessibilityLabel = String(localized: "调整顺序")
        grip.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: String(localized: "上移")) { [weak self] _ in self?.move(id, by: -1); return true },
            UIAccessibilityCustomAction(name: String(localized: "下移")) { [weak self] _ in self?.move(id, by: 1); return true },
        ]
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
        return .customView(configuration: .init(customView: grip, placement: .trailing(displayed: .always), reservedLayoutWidth: .actual))
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        let place = pan.location(in: collection)
        switch pan.state {
        case .began:
            guard let grip = pan.view as? ArrangeGrip, let index = source.indexPath(for: Item(part: .shown, id: grip.id)) else { return }
            collection.beginInteractiveMovementForItem(at: index)
        case .changed: collection.updateInteractiveMovementTargetPosition(CGPoint(x: collection.bounds.midX, y: place.y))
        case .ended: collection.endInteractiveMovement()
        default: collection.cancelInteractiveMovement()
        }
    }
    #endif
}

#if targetEnvironment(macCatalyst)
private final class ArrangeGrip: UIView {
    let id: String

    init(id: String) {
        self.id = id
        super.init(frame: CGRect(x: 0, y: 0, width: 36, height: 44))
        let image = LedgerUI.symbol("line.3.horizontal", size: 15, weight: .medium, color: .ledgerThemed(.meta))
        image.frame = bounds
        image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(image)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize { CGSize(width: 36, height: 44) }
}
#endif

// MARK: - Rows

private struct ArrangeRow: LedgerUIFormContent {
    var row: LedgerUIArrangeRow
    var shown: Bool
    var enabled: Bool
    var least: CGFloat
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { RowView(self) }

    private final class RowView: LedgerUIFormContentView<ArrangeRow> {
        private let symbol = UIImageView()
        private let title = UILabel()
        private let detail = UILabel()
        private let words = UIView()
        private let button = UIButton(type: .custom)
        private let press = LedgerUIPressable()

        /// A shown row and a hidden one are laid out differently.
        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard let next = configuration as? ArrangeRow else { return false }
            return next.shown == content.shown && next.least == content.least
        }

        override func build() {
            symbol.contentMode = .center
            symbol.tintColor = .ledgerThemed(.ink)
            symbol.widthAnchor.constraint(equalToConstant: 24).isActive = true
            title.numberOfLines = 0
            detail.numberOfLines = 1
            let text = LedgerUI.stack([title, detail], spacing: 2)
            text.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let line = LedgerUI.stack([symbol, text], axis: .horizontal, spacing: 12, alignment: .center)
            line.translatesAutoresizingMaskIntoConstraints = false
            words.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: words.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: words.trailingAnchor),
                line.topAnchor.constraint(equalTo: words.topAnchor),
                line.bottomAnchor.constraint(equalTo: words.bottomAnchor),
            ])
            words.isAccessibilityElement = content.shown
            words.accessibilityTraits = .staticText
            if content.shown {
                button.widthAnchor.constraint(equalToConstant: 44).isActive = true
                button.heightAnchor.constraint(equalToConstant: 44).isActive = true
                button.addAction(UIAction { [weak self] _ in self?.content.tap.run(()) }, for: .touchUpInside)
                #if targetEnvironment(macCatalyst)
                let beforeGrip: CGFloat = 4
                #else
                let beforeGrip: CGFloat = 20
                #endif
                pin(LedgerUI.stack([words, button], axis: .horizontal, spacing: 8, alignment: .center),
                    NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: beforeGrip), least: content.least)
            } else {
                let plus = LedgerUI.symbol("plus.circle.fill", size: 17, weight: .medium, color: .ledgerThemed(.ink))
                press.pressedFill = .clear
                press.onTap = { [weak self] in self?.content.tap.run(()) }
                press.hold(LedgerUI.stack([words, plus], axis: .horizontal, spacing: 8, alignment: .center))
                pin(press, NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20), least: content.least)
            }
        }

        override func fill() {
            let row = content.row
            symbol.image = LedgerAgentRowType.symbol(row.symbol, size: 15)
            LedgerUI.set(title, row.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            detail.isHidden = row.detail == nil
            LedgerUI.set(detail, row.detail ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            let spoken = LedgerUI.spoken([row.title, row.detail ?? ""])
            guard content.shown else {
                press.isEnabled = content.enabled
                press.alpha = content.enabled ? 1 : 0.5
                press.accessibilityIdentifier = row.identifier
                press.accessibilityLabel = spoken
                press.accessibilityTraits = content.enabled ? .button : [.button, .notEnabled]
                return
            }
            words.accessibilityLabel = spoken
            button.setImage(LedgerAgentRowType.symbol("minus.circle.fill", size: 17, weight: .medium), for: .normal)
            button.tintColor = .ledgerThemed(content.enabled ? .expense : .meta)
            button.isEnabled = content.enabled
            button.alpha = content.enabled ? 1 : 0.5
            button.accessibilityIdentifier = row.identifier
            button.accessibilityLabel = row.spoken
        }
    }
}

private struct ArrangeReset: LedgerUIFormContent {
    var identifier: String
    var least: CGFloat
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { ResetView(self) }

    private final class ResetView: LedgerUIFormContentView<ArrangeReset> {
        private let press = LedgerUIPressable()
        private let label = UILabel()

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            (configuration as? ArrangeReset)?.least == content.least
        }

        override func build() {
            press.pressedFill = .clear
            press.onTap = { [weak self] in self?.content.tap.run(()) }
            press.hold(label, insets: UIEdgeInsets(top: 15, left: 0, bottom: 15, right: 0))
            pin(press, NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16), least: content.least)
        }

        override func fill() {
            let title = String(localized: "恢复默认")
            LedgerUI.set(label, title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
            press.accessibilityIdentifier = content.identifier
            press.accessibilityLabel = title
        }
    }
}

/// The sheet's list in SwiftUI's stack.
struct LedgerUIArrangePage: View {
    let identifier: String
    let arrangement: LedgerUIArrangement
    let actions: LedgerUIArrangeActions
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        LedgerUIListPage(make: { [identifier] in LedgerUIArrangeController(identifier: identifier) }, update: { controller in
            controller.show(arrangement, actions: actions, typeSize: dynamicTypeSize)
        })
    }
}
#endif
