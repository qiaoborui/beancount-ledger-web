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
    /// Reads the page again; the pull's spinner stays until it returns.
    var onRefresh: (() async -> Void)?
    /// The list started or stopped moving.
    var onRest: (Bool) -> Void = { _ in }
    private var insets = LedgerUIListInsets()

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
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self, weak refresh] _ in
            Task { @MainActor in
                await self?.onRefresh?()
                refresh?.endRefreshing()
            }
        }, for: .valueChanged)
        collection.refreshControl = refresh
        collection.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collection)
        NSLayoutConstraint.activate([
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collection.topAnchor.constraint(equalTo: view.topAnchor),
            collection.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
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
/// overflow, over a hairline.
@MainActor
final class LedgerUIFilterBar: UIView {
    struct Item: Equatable {
        var title: String
        var count: Int?
        var selected: Bool
    }

    var onSelect: (Int) -> Void = { _ in }
    private let scroll = UIScrollView()
    private let row = UIStackView()
    private let rule = LedgerUIRule()
    private var items: [Item] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.showsHorizontalScrollIndicator = false
        // The status bar scrolls the page, not this.
        scroll.scrollsToTop = false
        row.spacing = 24
        addSubview(scroll)
        scroll.addSubview(row)
        addSubview(rule)
        for view in [scroll, row, rule] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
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
        }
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
