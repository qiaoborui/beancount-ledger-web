#if os(iOS)
import SwiftUI
import UIKit

// What the app's long lists share in UIKit (流水 first): the collection view
// under SwiftUI's bar and the filter tabs over the rows.

/// The room SwiftUI keeps clear around a page: the app's own bar at the top,
/// a docked bar at the foot, and the margins of a readable column on an iPad.
struct LedgerUIListInsets: Equatable {
    var top: CGFloat = 0
    var leading: CGFloat = 0
    var bottom: CGFloat = 0
    var trailing: CGFloat = 0
}

/// A list page under SwiftUI's bar: a plain collection view that ends at the
/// keyboard, pulls to refresh, and says when it is at rest.
@MainActor
class LedgerUIPlainListController: UIViewController, UICollectionViewDelegate {
    private(set) var collection: UICollectionView!
    /// Reads the page again; the pull's spinner stays until it returns. A
    /// page without it does not pull.
    var onRefresh: (() async -> Void)? {
        didSet { collection?.refreshControl = onRefresh == nil ? nil : refresh }
    }
    private let refresh = UIRefreshControl()
    /// The list started or stopped moving.
    var onRest: (Bool) -> Void = { _ in }
    private var insets = LedgerUIListInsets()

    /// Where the list begins: under the page's head, where a page has one.
    var headAnchor: NSLayoutYAxisAnchor { view.topAnchor }

    /// The list runs on behind the keyboard, rather than end there.
    var runsOn: Bool { false }

    /// The list's layout.
    func makeLayout() -> UICollectionViewLayout { UICollectionViewCompositionalLayout.list(using: .init(appearance: .plain)) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ledgerThemed(.page)
        view.tintColor = .ledgerThemed(.fill)
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        collection = UICollectionView(frame: view.bounds, collectionViewLayout: makeLayout())
        collection.backgroundColor = .ledgerThemed(.page)
        collection.alwaysBounceVertical = true
        collection.keyboardDismissMode = .interactive
        collection.delegate = self
        // A tap on a control in a row is not held back to see if it scrolls.
        collection.delaysContentTouches = true
        if #available(iOS 26.0, *) { collection.topEdgeEffect.style = .soft }
        refresh.addAction(UIAction { [weak self] _ in
            Task { @MainActor in
                await self?.onRefresh?()
                self?.refresh.endRefreshing()
            }
        }, for: .valueChanged)
        collection.refreshControl = onRefresh == nil ? nil : refresh
        collection.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collection)
        NSLayoutConstraint.activate([
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collection.topAnchor.constraint(equalTo: headAnchor),
            collection.bottomAnchor.constraint(equalTo: runsOn ? view.bottomAnchor : view.keyboardLayoutGuide.topAnchor),
        ])
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        guard parent != nil else { return }
        loadViewIfNeeded()
        // The bars follow this scroll view, though the controller they ask is
        // SwiftUI's host around this one.
        var child: UIViewController = self
        while let next = child.parent, !(next is UINavigationController) { child = next }
        if child !== self { child.setContentScrollView(collection, for: [.top, .bottom]) }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        onRest(true)
    }

    // MARK: Insets

    func setInsets(_ insets: LedgerUIListInsets) {
        guard insets != self.insets else { return }
        self.insets = insets
        fitInsets()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fitInsets()
    }

    /// Adds what SwiftUI keeps clear and UIKit does not know of.
    private func fitInsets() {
        guard isViewLoaded else { return }
        let now = additionalSafeAreaInsets
        let safe = view.safeAreaInsets
        let rightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        func extra(_ wanted: CGFloat, _ current: CGFloat, _ added: CGFloat) -> CGFloat { max(0, wanted - (current - added)) }
        let next = UIEdgeInsets(
            top: extra(insets.top, safe.top, now.top),
            left: extra(rightToLeft ? insets.trailing : insets.leading, safe.left, now.left),
            bottom: extra(insets.bottom, safe.bottom, now.bottom),
            right: extra(rightToLeft ? insets.leading : insets.trailing, safe.right, now.right))
        if abs(next.top - now.top) > 0.5 || abs(next.left - now.left) > 0.5
            || abs(next.bottom - now.bottom) > 0.5 || abs(next.right - now.right) > 0.5 {
            additionalSafeAreaInsets = next
        }
        sideInsetsChanged()
    }

    /// The rows run edge to edge; their content keeps `base` from the safe
    /// area on both sides.
    func rowInsets(_ base: CGFloat) -> NSDirectionalEdgeInsets {
        let safe = view.safeAreaInsets
        let rightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        return NSDirectionalEdgeInsets(top: 0, leading: base + (rightToLeft ? safe.right : safe.left),
                                       bottom: 0, trailing: base + (rightToLeft ? safe.left : safe.right))
    }

    /// The safe area's sides may have changed.
    func sideInsetsChanged() {}

    // MARK: At rest

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { onRest(false) }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { onRest(true) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { onRest(true) }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { onRest(true) }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { onRest(true) }
}

/// A list page in SwiftUI's stack. It ignores the safe area, the keyboard's
/// too, and is handed what SwiftUI keeps clear (`LedgerUIListInsets`).
struct LedgerUIListPage<Controller: LedgerUIPlainListController>: View {
    let make: () -> Controller
    let update: (Controller) -> Void

    var body: some View {
        GeometryReader { proxy in
            Page(make: make, update: update, insets: LedgerUIListInsets(
                top: proxy.safeAreaInsets.top, leading: proxy.safeAreaInsets.leading,
                bottom: proxy.safeAreaInsets.bottom, trailing: proxy.safeAreaInsets.trailing))
                .ignoresSafeArea()
        }
        .ignoresSafeArea(.keyboard)
    }

    private struct Page: UIViewControllerRepresentable {
        let make: () -> Controller
        let update: (Controller) -> Void
        let insets: LedgerUIListInsets

        func makeUIViewController(context: Context) -> Controller { make() }

        func updateUIViewController(_ controller: Controller, context: Context) {
            controller.loadViewIfNeeded()
            controller.setInsets(insets)
            update(controller)
        }
    }
}

extension View {
    /// A list on a page that comes in with a transition: it stands where it
    /// ends up at once. Its frame first ends at the bar, and would be seen to
    /// slide under it.
    func ledgerListInPlace() -> some View {
        transaction { $0.animation = nil }
    }
}

// MARK: - A list of entries

/// One row: its place in the list and what it is drawn with.
struct LedgerUIEntry<Item: Hashable & Sendable, Content: Equatable>: Equatable {
    var item: Item
    var content: Content
}

/// A list page told its rows, top to bottom, on each update. It draws again
/// only the rows whose content changed; the subclass has a cell for each kind.
@MainActor
class LedgerUIEntriesController<Item: Hashable & Sendable, Content: Equatable>: LedgerUIPlainListController {
    private var contents: [Item: Content] = [:]
    private var order: [Item] = []
    private var textSize: CGFloat = 0
    private(set) var typeSize: DynamicTypeSize = .large
    private var shown = false
    private var sides: NSDirectionalEdgeInsets?
    private(set) var source: UICollectionViewDiffableDataSource<Int, Item>!

    // What a subclass says of its rows.

    /// Registers the cells: a registration is never made while a cell is asked for.
    func prepareCells() {}
    func cell(at index: IndexPath, for item: Item) -> UICollectionViewCell { fatalError("cell(at:for:) is the subclass's") }
    /// A tap on the row does something.
    func opens(_ item: Item) -> Bool { false }
    func open(_ item: Item) {}
    func menu(for item: Item) -> UIMenu? { nil }
    func trailingSwipe(_ item: Item) -> UISwipeActionsConfiguration? { nil }
    func willShow(_ item: Item) {}
    /// Room under the last row.
    var foot: CGFloat { 0 }

    final func content(of item: Item) -> Content? { contents[item] }

    final func register<Cell: UICollectionViewCell>(
        _ type: Cell.Type, _ fill: @escaping (Cell, Content, Item) -> Void
    ) -> UICollectionView.CellRegistration<Cell, Item> {
        .init { [weak self] cell, _, item in
            guard let content = self?.contents[item] else { return }
            fill(cell, content, item)
        }
    }

    override func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] _, environment in
            var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
            configuration.showsSeparators = false
            configuration.headerTopPadding = 0
            configuration.backgroundColor = .clear
            configuration.trailingSwipeActionsConfigurationProvider = { [weak self] index in
                guard let self, let item = source.itemIdentifier(for: index) else { return nil }
                return trailingSwipe(item)
            }
            let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
            // Rows run edge to edge; their content keeps clear of the sides.
            section.contentInsetsReference = .none
            section.contentInsets.bottom = self?.foot ?? 0
            return section
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.selfSizingInvalidation = .enabledIncludingConstraints
        prepareCells()
        source = UICollectionViewDiffableDataSource(collectionView: collection) { [weak self] _, index, item in
            self?.cell(at: index, for: item)
        }
    }

    /// `live` rows are drawn again each time: they hold a view of SwiftUI's,
    /// which cannot be compared.
    final func show(_ entries: [LedgerUIEntry<Item, Content>], live: Set<Item> = [], textSize: CGFloat, typeSize: DynamicTypeSize) {
        let first = !shown
        shown = true
        let textChanged = textSize != self.textSize || typeSize != self.typeSize
        self.textSize = textSize
        self.typeSize = typeSize
        let last = contents
        var next: [Item: Content] = [:]
        var order: [Item] = []
        // The data source stops on an identity given twice.
        for entry in entries where next.updateValue(entry.content, forKey: entry.item) == nil { order.append(entry.item) }
        let structureChanged = order != self.order
        contents = next
        self.order = order

        var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
        snapshot.appendSections([0])
        snapshot.appendItems(order)
        if first || textChanged {
            // Every height changes with the text.
            source.applySnapshotUsingReloadData(snapshot)
            return
        }
        let redrawn = order.filter { last[$0] != nil && (last[$0] != next[$0] || live.contains($0)) }
        guard structureChanged || !redrawn.isEmpty else { return }
        snapshot.reconfigureItems(redrawn)
        let moves = structureChanged && !UIAccessibility.isReduceMotionEnabled && view.window != nil
        source.apply(snapshot, animatingDifferences: moves && animatesChange(from: last, to: next))
    }

    /// Rows coming and going slide into place.
    func animatesChange(from last: [Item: Content], to next: [Item: Content]) -> Bool { true }

    /// Draws every row again as it is: the room around it changed.
    final func redrawAll() {
        guard shown else { return }
        var snapshot = source.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        source.apply(snapshot, animatingDifferences: false)
    }

    override func sideInsetsChanged() {
        let next = rowInsets(0)
        guard next != sides else { return }
        sides = next
        redrawAll()
    }

    // The delegate's optional methods carry their selectors: the superclass
    // is the one that says it is the delegate.

    private func opens(at index: IndexPath) -> Bool { source.itemIdentifier(for: index).map { opens($0) } ?? false }

    @objc(collectionView:shouldHighlightItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool { opens(at: indexPath) }

    @objc(collectionView:shouldSelectItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool { opens(at: indexPath) }

    @objc(collectionView:didSelectItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        if let item = source.itemIdentifier(for: indexPath), opens(item) { open(item) }
    }

    @objc(collectionView:contextMenuConfigurationForItemsAtIndexPaths:point:)
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let item = source.itemIdentifier(for: indexPaths[0]), let menu = menu(for: item) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    @objc(collectionView:willDisplayCell:forItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if let item = source.itemIdentifier(for: indexPath) { willShow(item) }
    }
}

/// An amount as `AmountLabel` words it: a true minus, a mask while amounts
/// are hidden, and a symbol VoiceOver names even where the eye is spared it.
struct LedgerUIFigure: Equatable {
    var text: String
    var spoken: String
    var token: LedgerThemeToken = .ink
    /// Said shorter (103.5w), for where the whole does not fit.
    var short: String?
}

extension LedgerUIFigure {
    init(_ minorUnits: Int, _ currency: String, prefix: String = "", token: LedgerThemeToken = .ink, showsCurrency: Bool = true,
         amountsVisible: Bool) {
        self.token = token
        if amountsVisible {
            text = prefix + MoneyText.format(minorUnits: minorUnits, currency: currency, showsCurrency: showsCurrency)
                .replacingOccurrences(of: "-", with: "−")
            spoken = prefix + MoneyText.format(minorUnits: minorUnits, currency: currency)
            short = prefix + MoneyText.formatCompact(minorUnits: minorUnits, currency: currency, showsCurrency: showsCurrency)
                .replacingOccurrences(of: "-", with: "−")
        } else {
            text = prefix + "••••••"
            spoken = prefix + String(localized: "金额已隐藏")
        }
    }
}

/// Pins a view inside a cell's content with insets that can change.
@MainActor
final class LedgerUIPins {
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

    /// The sides, and the top and bottom where they are given.
    func set(_ insets: NSDirectionalEdgeInsets, top: CGFloat? = nil, bottom: CGFloat? = nil) {
        if leading.constant != insets.leading { leading.constant = insets.leading }
        if trailing.constant != insets.trailing { trailing.constant = insets.trailing }
        if let top, self.top.constant != top { self.top.constant = top }
        if let bottom, self.bottom.constant != bottom { self.bottom.constant = bottom }
    }
}

// MARK: - Filter tabs

/// `LedgerFilterTab`: a name and its count over a 2pt ink line when selected.
@MainActor
final class LedgerUIFilterTab: UIControl {
    private let title = UILabel()
    private let count = UILabel()
    private let line = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let row = LedgerUI.stack([title, count], axis: .horizontal, spacing: 4, alignment: .firstBaseline)
        row.isUserInteractionEnabled = false
        for view in [row, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        line.isUserInteractionEnabled = false
        line.backgroundColor = .ledgerThemed(.ink)
        for label in [title, count] {
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.setContentHuggingPriority(.required, for: .horizontal)
        }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 2),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { nil }

    /// `count` is nil while it is unknown: a dash, never a zero.
    func set(title: String, count: Int?, selected: Bool) {
        let font = LedgerUI.font(LedgerType.body, selected ? .semibold : .regular)
        let color: UIColor = selected ? .ledgerThemed(.ink) : .ledgerThemed(.meta)
        let number = count.map { "\($0)" } ?? "–"
        LedgerUI.set(self.title, title, font: font, color: color)
        LedgerUI.set(self.count, number, font: font.ledgerMonospacedDigits, color: color)
        line.isHidden = !selected
        accessibilityLabel = LedgerUI.spoken([title, number])
        accessibilityTraits = selected ? [.button, .selected] : .button
    }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
}

/// The filters of a list in one line, left aligned, scrolling when they
/// overflow: over a hairline, or closer together (`spacings`) before they
/// scroll.
@MainActor
final class LedgerUIFilterBar: UIView {
    struct Item: Equatable {
        var title: String
        var count: Int?
        var selected: Bool
        var identifier: String?
    }

    var onSelect: (Int) -> Void = { _ in }
    private let scroll = UIScrollView()
    private let row = UIStackView()
    private let rule = LedgerUIRule()
    private var items: [Item] = []
    /// Between two filters: the first that fits the bar, else the last.
    var spacings: [CGFloat] { didSet { setNeedsLayout() } }
    private let margin: CGFloat

    /// `margin` is kept clear at both ends, inside what scrolls.
    init(spacings: [CGFloat] = [24], margin: CGFloat = 0, ruled: Bool = true) {
        self.spacings = spacings
        self.margin = margin
        super.init(frame: .zero)
        rule.isHidden = !ruled
        scroll.showsHorizontalScrollIndicator = false
        // The status bar scrolls the page, not this.
        scroll.scrollsToTop = false
        row.spacing = spacings.first ?? 0
        addSubview(scroll)
        scroll.addSubview(row)
        addSubview(rule)
        for view in [scroll, row, rule] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: margin),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -margin),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            row.heightAnchor.constraint(equalTo: heightAnchor),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        if spacings.count > 1, bounds.width > 0 {
            let tabs = row.arrangedSubviews
            let words = tabs.reduce(0) { $0 + $1.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width }
            let next = spacings.first { words + $0 * CGFloat(max(0, tabs.count - 1)) + margin * 2 <= bounds.width + 0.5 } ?? spacings[spacings.count - 1]
            if row.spacing != next { row.spacing = next }
        }
        super.layoutSubviews()
    }

    func set(_ items: [Item], force: Bool = false) {
        guard items != self.items || force else { return }
        self.items = items
        while row.arrangedSubviews.count > items.count { row.arrangedSubviews.last?.removeFromSuperview() }
        while row.arrangedSubviews.count < items.count {
            let index = row.arrangedSubviews.count
            let tab = LedgerUIFilterTab()
            tab.addAction(UIAction { [weak self] _ in self?.onSelect(index) }, for: .touchUpInside)
            row.addArrangedSubview(tab)
        }
        for (item, view) in zip(items, row.arrangedSubviews) {
            (view as? LedgerUIFilterTab)?.set(title: item.title, count: item.count, selected: item.selected)
            view.accessibilityIdentifier = item.identifier
        }
        setNeedsLayout()
    }
}

/// A half-point hairline.
@MainActor
final class LedgerUIRule: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .ledgerThemed(.rule)
        isUserInteractionEnabled = false
        heightAnchor.constraint(equalToConstant: 0.5).isActive = true
    }

    required init?(coder: NSCoder) { nil }
}

extension LedgerUI {
    /// `BalancedKeyTotalText`: a figure after a smaller, quieter symbol.
    static func total(_ minorUnits: Int, _ currency: String, size: CGFloat, currencyScale: CGFloat, tracking: CGFloat = 0,
                      prefix: String = "", token: LedgerThemeToken = .ink, amountsVisible: Bool) -> NSAttributedString {
        func attributes(_ font: UIFont, _ token: LedgerThemeToken) -> [NSAttributedString.Key: Any] {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.ledgerThemed(token)]
            // A kern of nought would undo the font's own kerning.
            if tracking != 0 { attributes[.kern] = tracking }
            return attributes
        }
        let figure = attributes(LedgerAgentRowType.font(size, .medium, relativeTo: .title2), token)
        guard amountsVisible else { return NSAttributedString(string: "••••••", attributes: figure) }
        let text = NSMutableAttributedString(string: prefix, attributes: figure)
        text.append(NSAttributedString(string: MoneyText.currencySymbol(for: currency), attributes:
            attributes(LedgerAgentRowType.font(size * currencyScale, relativeTo: .title2), .meta)))
        text.append(NSAttributedString(string: MoneyText.format(minorUnits: abs(minorUnits), currency: currency, showsCurrency: false),
                                       attributes: figure))
        return text
    }

    /// The quiet button of a pair: words alone, across its width.
    static func quiet(_ title: String, action: @escaping () -> Void) -> UIButton {
        capsule(title, font: font(LedgerType.body, .medium), color: .ledgerThemed(.secondary), fill: .clear, height: 48, horizontal: 18,
                action: action)
    }

    /// Parts of one element read as SwiftUI reads a combined element.
    static func spoken(_ parts: [String]) -> String {
        let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") ?? true
        return parts.filter { !$0.isEmpty }.joined(separator: chinese ? "、" : ", ")
    }
}

extension UIFont {
    /// `monospacedDigit()`.
    var ledgerMonospacedDigits: UIFont {
        let features: [[UIFontDescriptor.FeatureKey: Int]] = [[
            .type: kNumberSpacingType, .selector: kMonospacedNumbersSelector,
        ]]
        return UIFont(descriptor: fontDescriptor.addingAttributes([.featureSettings: features]), size: 0)
    }
}
#endif
