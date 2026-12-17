#if os(iOS)
import SwiftUI
import UIKit

/// One row of the conversation: a question, an answer, the running turn, a
/// card under them. A row is drawn by SwiftUI inside a UIKit cell, or by a
/// UIKit view of its own (`LedgerAgentSizedRow`), and drawn again only when
/// its `token` changes; a keystroke, the keyboard or another row changing
/// leaves it alone.
struct LedgerAgentListRow {
    /// A row drawn by UIKit: makes its view, and shows the row in a view,
    /// answering false when the view is of another kind. A view that is a
    /// `LedgerAgentSizedRow` gives its own height; any other is sized by Auto
    /// Layout.
    struct Native {
        let make: @MainActor () -> UIView
        let update: @MainActor (UIView, LedgerAgentRowContext) -> Bool
    }

    enum Body {
        case swiftUI(AnyView)
        case native(Native)
    }

    let id: String
    let token: LedgerAgentRowToken
    let body: Body

    init<Token: Equatable, Content: View>(id: String, token: Token, @ViewBuilder content: () -> Content) {
        self.id = id
        self.token = LedgerAgentRowToken(token)
        body = .swiftUI(AnyView(content()))
    }

    init<Token: Equatable, Row: UIView>(id: String, token: Token, make: @escaping @MainActor () -> Row,
                                        update: @escaping @MainActor (Row, LedgerAgentRowContext) -> Void) {
        self.id = id
        self.token = LedgerAgentRowToken(token)
        body = .native(Native(make: { make() }, update: { view, context in
            guard let row = view as? Row else { return false }
            update(row, context)
            return true
        }))
    }
}

/// What a row shows, compared by value.
struct LedgerAgentRowToken: Equatable {
    private let value: Any
    private let same: (Any) -> Bool

    init<Value: Equatable>(_ value: Value) {
        self.value = value
        same = { ($0 as? Value) == value }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.same(rhs.value) }
}

/// What the page around the list needs from it: whether to show the jump
/// button, and the scrolls it asks for. Only `showsJump` is published, so
/// scrolling redraws the button alone.
@MainActor
final class LedgerAgentListModel: ObservableObject {
    @Published fileprivate(set) var showsJump = false
    fileprivate weak var list: LedgerAgentListView?

    /// The list this model drives.
    func attach(_ list: LedgerAgentListView) { self.list = list }

    /// Follows the conversation again and goes to its end.
    func jumpToBottom() { list?.jump() }

    /// New content: shown when the list follows, or always with `force` (a
    /// question just sent).
    func follow(force: Bool = false) { list?.follow(force: force) }

    /// The reader is reading back: new content no longer moves the list,
    /// and a row the reader opened or closed grows or shrinks where it is.
    func pause() { list?.hold() }
}

/// The column the conversation, its empty state and the composer share. On a
/// phone it is the page's width; on a wide iPad or Mac window it stops
/// growing at `width` and stays centred, as chat apps there do, so a line of
/// a reply stays readable and the composer sits under the text it answers.
enum LedgerAgentColumn {
    /// The column's widest, its side margins included.
    static let width: CGFloat = 800
    /// The text's margin inside the column; the composer's capsule keeps
    /// 16pt, a little outside the text on both sides.
    static let textMargin: CGFloat = 20

    /// What the column leaves on each side of a page `available` wide. A
    /// phone, even a large one on its side, keeps the page's width.
    static func extra(in available: CGFloat, idiom: UIUserInterfaceIdiom) -> CGFloat {
        guard idiom != .phone else { return 0 }
        return max(minimumExtra, ((available - width) / 2).rounded(.down))
    }

    /// On an iPad or a Mac even a narrow window keeps the composer's capsule
    /// 24pt from the page's sides (and the text 28pt), not a phone's 16pt.
    static let minimumExtra: CGFloat = 8

    /// Room under the composer over the page's own bottom inset. A Mac's
    /// window has no home indicator to keep clear of, so without it the
    /// capsule sat 8pt from the window's rounded bottom edge; elsewhere the
    /// safe area already gives it room.
    static var bottomExtra: CGFloat {
        #if targetEnvironment(macCatalyst)
        12
        #else
        0
        #endif
    }

    /// A side margin of `base` inside the column.
    static func margin(in available: CGFloat, idiom: UIUserInterfaceIdiom, base: CGFloat) -> CGFloat {
        base + extra(in: available, idiom: idiom)
    }
}

/// The conversation as a UIKit list, the way FlowDown's `MessageListView`
/// is one: cells keep their measured heights, only changed rows are drawn
/// again, and following the reply is a matter of the scroll view's offset
/// after each layout, not of SwiftUI scrolling to an anchor.
@MainActor
final class LedgerAgentListView: UIView, UICollectionViewDelegate, UIGestureRecognizerDelegate {
    /// Within this many points of the end still counts as at it.
    static let slack: CGFloat = 24
    static let spacing: CGFloat = 22
    /// Marks the view of a row drawn by UIKit in its cell.
    static let nativeTag = 0x1ed6e7

    weak var model: LedgerAgentListModel?
    var onTap: () -> Void = {}
    var running = false {
        didSet { if running != oldValue { updateJump() } }
    }
    /// New content moves the list to its end. Reading back turns it off;
    /// coming to rest at the end, the jump button or sending turns it on.
    var following = true {
        didSet { if following != oldValue { updateJump() } }
    }

    private let collection: LedgerAgentListCollectionView
    /// The scroll view under the page's bar.
    var scrollView: UIScrollView { collection }
    private var source: UICollectionViewDiffableDataSource<Int, String>!
    private var rows: [String: LedgerAgentListRow] = [:]
    private var order: [String] = []
    /// The view of each row drawn by UIKit, kept while the row is in the
    /// conversation, with the token it last showed. A cell scrolled back on
    /// takes its row's view as it was rather than drawing the row again:
    /// a long answer is dozens of views, and what the reader opened in it
    /// stays open.
    private var natives: [String: (view: UIView, token: LedgerAgentRowToken)] = [:]
    /// Puts a row in the page's SwiftUI environment.
    private var host: (AnyView) -> AnyView = { $0 }
    /// Opens a link in a reply drawn by UIKit.
    var openLink: (URL) -> Void = { _ in }
    private var pause: LedgerAgentFollowPause?
    private var insets = UIEdgeInsets.zero
    private var readerScrolling = false
    /// The offset kept while a row the reader opened takes its new height.
    private var held: (offset: CGFloat, until: CFTimeInterval)?

    override init(frame: CGRect) {
        let layout = UICollectionViewCompositionalLayout { _, environment in
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(120))
            let item = NSCollectionLayoutItem(layoutSize: size)
            let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = LedgerAgentListView.spacing
            // 20pt from the sides, in a column no wider than reads well.
            let side = LedgerAgentColumn.margin(in: environment.container.effectiveContentSize.width,
                                                idiom: environment.traitCollection.userInterfaceIdiom,
                                                base: LedgerAgentColumn.textMargin)
            section.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: side, bottom: 8, trailing: side)
            return section
        }
        collection = LedgerAgentListCollectionView(frame: frame, collectionViewLayout: layout)
        super.init(frame: frame)
        backgroundColor = .clear
        collection.backgroundColor = .clear
        collection.contentInsetAdjustmentBehavior = .never
        collection.automaticallyAdjustsScrollIndicatorInsets = false
        collection.alwaysBounceVertical = true
        collection.keyboardDismissMode = .interactive
        collection.delegate = self
        // Rows are not dragged, and a collection view that takes part in drag
        // and drop (on by default on iPad and Mac) claimed every drop over the
        // conversation and turned it away: files dropped anywhere on the page
        // go to the page's own drop target (`LedgerAgentChatController`).
        collection.dragInteractionEnabled = false
        collection.accessibilityIdentifier = "ledger-agent-list"
        if #available(iOS 26.0, *) {
            collection.topEdgeEffect.style = .soft
        }
        collection.didLayout = { [weak self] in self?.laidOut() }
        addSubview(collection)

        let registration = UICollectionView.CellRegistration<LedgerAgentListCell, String> { [weak self] cell, _, id in
            self?.configure(cell, id: id)
        }
        source = UICollectionViewDiffableDataSource(collectionView: collection) { view, path, id in
            view.dequeueConfiguredReusableCell(using: registration, for: path, item: id)
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        collection.addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        if collection.frame != bounds { collection.frame = bounds }
    }

    // MARK: Rows

    /// `host` puts a row in the page's environment. It hands over only the
    /// values the rows read: copying the whole environment (`\.self`) left
    /// them out of the accessibility tree (IOS-75).
    func apply(rows newRows: [LedgerAgentListRow], host: @escaping (AnyView) -> AnyView, pause: LedgerAgentListModel) {
        self.host = host
        if self.pause == nil {
            self.pause = LedgerAgentFollowPause { [weak pause] in pause?.pause() }
        }
        let ids = newRows.map(\.id)
        var changed: [String] = []
        var next: [String: LedgerAgentListRow] = [:]
        for row in newRows {
            if let old = rows[row.id], old.token != row.token { changed.append(row.id) }
            next[row.id] = row
        }
        rows = next
        natives = natives.filter { next[$0.key] != nil }
        if ids != order {
            order = ids
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(ids)
            source.apply(snapshot, animatingDifferences: false)
        }
        // A changed row on screen is drawn again in its cell; one off screen
        // is drawn when it comes on.
        for id in changed {
            guard let path = source.indexPath(for: id), let cell = collection.cellForItem(at: path) else { continue }
            configure(cell, id: id)
        }
        updateJump()
    }

    private func configure(_ cell: UICollectionViewCell, id: String) {
        guard let row = rows[id] else { return }
        cell.backgroundConfiguration = .clear()
        switch row.body {
        case let .swiftUI(content):
            cell.contentView.subviews.first { $0.tag == Self.nativeTag }?.removeFromSuperview()
            let host = self.host
            cell.contentConfiguration = UIHostingConfiguration {
                host(AnyView(content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // A reused cell is another row: its state starts afresh
                    // rather than carrying the last row's (a group left open).
                    .id(id)
                    // Opening a tool group or reasoning block is reading back:
                    // the rows it shows stay where they were tapped.
                    .environment(\.ledgerAgentFollowPause, pause)))
            }
            .margins(.all, 0)
        case let .native(native):
            if cell.contentConfiguration != nil { cell.contentConfiguration = nil }
            let pause = self.pause
            let context = LedgerAgentRowContext(host: host, pause: pause, openLink: { [weak self] in self?.openLink($0) })
            let shownView = cell.contentView.subviews.first { $0.tag == Self.nativeTag }
            let width = cell.contentView.bounds.width
            if let kept = natives[id] {
                // The row's own view, moved into this cell if another held it.
                let view = kept.view
                var resized = false
                if view.superview !== cell.contentView {
                    if let shownView, shownView !== view { shownView.removeFromSuperview() }
                    install(view, in: cell)
                    resized = true
                }
                if kept.token != row.token {
                    let before = Self.height(of: view, width: width)
                    guard native.update(view, context) else {
                        // Another kind of view now: made afresh.
                        view.removeFromSuperview()
                        natives[id] = nil
                        configure(cell, id: id)
                        return
                    }
                    natives[id] = (view, row.token)
                    // Taller or shorter now: the list measures the cell again.
                    if before != Self.height(of: view, width: width) {
                        view.setNeedsLayout()
                        resized = true
                    }
                }
                if resized { cell.contentView.invalidateIntrinsicContentSize() }
            } else {
                // A view of another row in the cell stays that row's.
                shownView?.removeFromSuperview()
                let view = native.make()
                view.tag = Self.nativeTag
                install(view, in: cell)
                _ = native.update(view, context)
                natives[id] = (view, row.token)
                cell.contentView.invalidateIntrinsicContentSize()
            }
        }
    }

    /// Puts a row's view in a cell, filling it.
    private func install(_ view: UIView, in cell: UICollectionViewCell) {
        view.removeFromSuperview()
        cell.contentView.addSubview(view)
        if view is LedgerAgentSizedRow {
            view.translatesAutoresizingMaskIntoConstraints = true
            view.frame = cell.contentView.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        } else {
            view.translatesAutoresizingMaskIntoConstraints = false
            let bottom = cell.contentView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            bottom.priority = .init(999)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                view.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
                cell.contentView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                bottom,
            ])
        }
    }

    /// The height a native row takes at `width`: its own answer, or what
    /// Auto Layout makes of it.
    private static func height(of view: UIView, width: CGFloat) -> CGFloat {
        if let sized = view as? LedgerAgentSizedRow { return sized.height(for: width) }
        return view.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                            withHorizontalFittingPriority: .required,
                                            verticalFittingPriority: .fittingSizeLevel).height
    }

    // MARK: Insets

    func setInsets(_ new: UIEdgeInsets, animated: Bool) {
        // Less than half a point is an animation's in-between value, not a
        // new bar or composer: setting it would lay the rows out again.
        guard abs(new.top - insets.top) >= 0.5 || abs(new.bottom - insets.bottom) >= 0.5 else { return }
        let atEnd = following || distanceToEnd <= Self.slack
        let grew = abs(new.bottom - insets.bottom) > 40
        insets = new
        let change = { [self] in
            collection.contentInset = new
            collection.verticalScrollIndicatorInsets = new
            // The keyboard or a taller composer covers the end: the list
            // keeps it in view, in the same motion.
            if atEnd { scrollToEnd() }
        }
        if animated || grew {
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: change)
        } else {
            change()
        }
    }

    // MARK: Following

    /// The content is taller than the space between the bar and the
    /// composer. Until it is, the list rests at its top.
    private var overflows: Bool {
        collection.contentSize.height > collection.bounds.height - insets.top - insets.bottom + 1
    }

    private var endOffset: CGFloat {
        guard overflows else { return -insets.top }
        return collection.contentSize.height + insets.bottom - collection.bounds.height
    }

    private var distanceToEnd: CGFloat { endOffset - collection.contentOffset.y }

    private func scrollToEnd(animated: Bool = false) {
        let target = CGPoint(x: 0, y: endOffset)
        guard abs(collection.contentOffset.y - target.y) > 0.5 else { return }
        collection.setContentOffset(target, animated: animated)
    }

    /// After each layout: rows took their heights, a reply grew. A list that
    /// follows keeps its end in view.
    /// A list that no longer follows (the reader opened a step) still never
    /// rests past its end: a step folding back shrinks the content under
    /// the offset, which would otherwise leave the space it took blank until
    /// the reader dragged.
    private func laidOut() {
        // A row whose top is above the screen grew: the collection view
        // moves the list by as much, to keep what is below in place, which
        // pushed the card the reader opened up off the screen. Put it back.
        if let held, !readerScrolling {
            if CACurrentMediaTime() < held.until {
                let target = min(held.offset, endOffset)
                if abs(collection.contentOffset.y - target) > 0.5 {
                    collection.setContentOffset(CGPoint(x: 0, y: target), animated: false)
                }
                updateJump()
                return
            }
            self.held = nil
        }
        if following && !readerScrolling {
            scrollToEnd()
        } else if !readerScrolling, collection.contentOffset.y > endOffset + 0.5 {
            collection.setContentOffset(CGPoint(x: 0, y: endOffset), animated: false)
        }
        updateJump()
    }

    /// The reader opened or closed something in a row: the list stays where
    /// it is while the row takes its new height, and no longer follows.
    func hold() {
        following = false
        held = (collection.contentOffset.y, CACurrentMediaTime() + 0.6)
    }

    func follow(force: Bool) {
        if force {
            held = nil
            following = true
        }
        guard following else { return }
        collection.layoutIfNeeded()
        scrollToEnd(animated: true)
    }

    func jump() {
        held = nil
        following = true
        // A list still coasting stops where it is told; an animated scroll
        // would be fought by it.
        scrollToEnd(animated: !readerScrolling)
        readerScrolling = false
    }

    private func updateJump() {
        let shows = !order.isEmpty && overflows && distanceToEnd > Self.slack && !(following && running)
        if model?.showsJump != shows { model?.showsJump = shows }
    }

    @objc private func tapped() { onTap() }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: UIScrollViewDelegate

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        readerScrolling = true
        held = nil
        following = false
        LedgerMotionProbe.shared.begin("list-scroll")
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { cameToRest() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { cameToRest() }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { following = false }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateJump() }

    /// Where the reader left the list decides whether it follows.
    private func cameToRest() {
        LedgerMotionProbe.shared.end("list-scroll")
        readerScrolling = false
        following = distanceToEnd <= Self.slack
    }
}

/// Reports each layout, after which the list may move to its end.
final class LedgerAgentListCollectionView: UICollectionView {
    var didLayout: (() -> Void)?
    // A row that changed height takes its new height at once. A hosting
    // cell's self-sizing is otherwise applied as an animated change that
    // crossfades the row's old and new text over a few frames: while a reply
    // streamed in, every new line made it jump up and settle back, and a
    // step opened or folded showed both layouts on top of each other. FlowDown
    // sizes a row before showing it; here the row's size is applied in the
    // frame it changed, and SwiftUI animates what moves inside it.
    private var lastContentHeight: CGFloat = -1
    private var lastHeight: CGFloat = -1

    override func layoutSubviews() {
        UIView.performWithoutAnimation { super.layoutSubviews() }
        guard contentSize.height != lastContentHeight || bounds.height != lastHeight else { return }
        lastContentHeight = contentSize.height
        lastHeight = bounds.height
        didLayout?()
    }
}
#endif
