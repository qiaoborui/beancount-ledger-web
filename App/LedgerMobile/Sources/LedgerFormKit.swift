#if os(iOS)
import SwiftUI
import UIKit

// Settings-like pages in UIKit: sections of rows with a heading and a
// footnote. A SwiftUI page says what the rows are (`LedgerUIForm`) and what
// each does; the controller draws them and redraws only those that changed.

/// What a row does. Two rows that differ only in this are drawn alike, so it
/// takes no part in their comparison.
struct LedgerUIFormAction<Value>: Equatable {
    var run: (Value) -> Void

    init(_ run: @escaping (Value) -> Void) { self.run = run }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

struct LedgerUIFormRow: Equatable {
    enum End: Equatable {
        case none
        case chevron
        case toggle(Bool)
        /// A menu over the whole row; the title of each choice, and the chosen one.
        case menu([String], chosen: Int)
        /// A build's commit under its version, which can be selected.
        case stamp(String?)
        /// The system's own controls, as the plain pages have them.
        case systemToggle(Bool)
        case disclosure
        /// A menu on the value.
        case picker([String], chosen: Int)
        case time(Date)
        case day(Date)
        case spinner
        case symbol(String, LedgerThemeToken)
    }

    /// Unique in the form, and what tests find the row by.
    var id: String
    var icon: String?
    var title: String
    /// A quieter word after the title, such as a version.
    var aside: String?
    var detail: String?
    var value: String?
    var end = End.none
    /// Its line of detail is an account or a path.
    var code = false
    /// The title's colour, and the symbol's where it is not ink.
    var token = LedgerThemeToken.ink
    var enabled = true
    var tap: LedgerUIFormAction<Void>?
    var set: LedgerUIFormAction<Bool>?
    var choose: LedgerUIFormAction<Int>?
    var pick: LedgerUIFormAction<Date>?
    /// The first day that can be picked.
    var earliest: Date?
    /// The row can be swiped away.
    var delete: LedgerUIFormAction<Void>?
    /// Held down, it offers to share this and to be deleted.
    var holds = false
    var share: URL?
    /// Its value stays on one line, cut in the middle.
    var brief = false
    /// Hairlines around the row.
    var ruled = true
    /// Its symbol grows with the text, as a `Label`'s in a list does.
    var labelled = false
    /// Its least height, where that is not the form's.
    var least: CGFloat?
    /// Between its title and its line of detail.
    var spread: CGFloat = 2
    /// Between its edge and its content, where that is not the form's.
    var side: CGFloat?
    /// Its words are in the system's fonts and colours.
    var typed = false
    /// Drawn as a button or a `Label` of SwiftUI's in a plain list is: a large
    /// symbol, a footnote for its detail, and only its words faint where it is off.
    var stock = false
    /// Its symbol is in the system's blue on the system's ground, as a `Label`'s in a form is, and
    /// its value is the app's quiet grey, close after the title.
    var tinted = false
}

enum LedgerUIFormItem: Equatable {
    case row(LedgerUIFormRow)
    /// A line of words on the page, between the cards' rows.
    case note(id: String, text: String, token: LedgerThemeToken)
    /// A view of SwiftUI's, for a control the kit does not draw.
    case hosted(id: String)
    /// Something other than a title and its value, on the page's ground.
    case content(id: String, any LedgerUIFormContent, ruled: Bool = false)

    var id: String {
        switch self {
        case let .row(row): row.id
        case let .note(id, _, _), let .hosted(id), let .content(id, _, _): id
        }
    }

    var ruled: Bool {
        switch self {
        case let .row(row): row.ruled
        case let .content(_, _, ruled): ruled
        case .note, .hosted: true
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.row(left), .row(right)): left == right
        case let (.note(id, text, token), .note(otherID, otherText, otherToken)): id == otherID && text == otherText && token == otherToken
        case let (.hosted(left), .hosted(right)): left == right
        case let (.content(id, left, ruled), .content(otherID, right, otherRuled)): id == otherID && ruled == otherRuled && left.same(as: right)
        default: false
        }
    }
}

struct LedgerUIFormSection: Equatable {
    var id: String
    var header: String?
    var footer: String?
    var items: [LedgerUIFormItem]
    /// After the heading, which is then the stronger of the two; empty for a strong heading alone.
    var aside: String?
    /// Behind the rows of a page whose rows are not on cards.
    var ground: UIColor?
    /// The footnote lies on it too.
    var footed = false
    /// Where the hairlines between its rows start, where that is not the rows' edge.
    var rule: CGFloat?
    /// Where they end, where that is not the rows' edge.
    var ruleEnd: CGFloat?
    /// The same of the hairline under its last row.
    var closing: CGFloat?
    /// The footnote's colour and font, where they are not the page's.
    var footToken: LedgerThemeToken?
    var footStyle: UIFont.TextStyle?
    /// Its heading has the measures of a plain list's, where the page has its own.
    var plainlyHeaded = false

    /// On the system's own ground, footnote and all, as a plain list of SwiftUI's lies.
    var listed: LedgerUIFormSection {
        var section = self
        section.ground = .systemBackground
        section.footed = true
        return section
    }
}

/// The measures of a form.
struct LedgerUIFormStyle {
    /// Rows on cards set in from the sides, else edge to edge.
    var cards = true
    /// Between a row's edge and its content.
    var side: CGFloat = 16
    var leastRow: CGFloat = 52
    /// Between two sections.
    var gap: CGFloat = 20
    /// Over the first section.
    var top: CGFloat = 12
    /// Over and under what a row holds.
    var pad: CGFloat = 0
    /// The least height of a row that can be tapped.
    var leastTap: CGFloat = 52
    /// The least height of a heading and of a footnote, whose words are in
    /// the middle, and what is kept over and under the words.
    var leastHeader: CGFloat = 28
    var leastFooter: CGFloat = 28
    var headerPad: CGFloat = 0
    var footerPad: CGFloat = 0
    /// Between a heading's or a footnote's edge and its words, where that is not `side`.
    var captionSide: CGFloat?
    /// A form in the system's own colours rather than the app's.
    var native = false
    /// The system's cards on the page's own ground.
    var paper = false
    /// Its words in the system's fonts and colours, on the page's ground.
    var typed = false
    /// Contents alone on the page, which draw their own hairlines and margins.
    var bare = false
    /// Under the last section of a page without cards.
    var foot: CGFloat = 0
    /// A hairline over the first row of a page without cards or a heading.
    var capped = true
    /// Any drag puts the keyboard away.
    var hushes = false
    /// A footnote keeps the hairline under it before a heading too.
    var lined = false
    /// Rows come and go at once, but for the lines of a fold.
    var steady = false

    /// The least height of words between a row's margins.
    var leastWords: CGFloat { max(0, leastRow - 2 * pad) }

    /// `Form` as SwiftUI draws it.
    static var system: LedgerUIFormStyle {
        LedgerUIFormStyle(side: 20, leastRow: 52, gap: 0, top: 0, leastHeader: 40 + 1 / 3, leastFooter: 28, headerPad: 10, footerPad: 5, native: true)
    }

    /// A page of the app's that draws all it shows, in a list that makes a row as it comes.
    static var page: LedgerUIFormStyle {
        LedgerUIFormStyle(cards: false, side: LedgerSpace.page, leastRow: 0, gap: 0, top: 6, bare: true, foot: 24)
    }

    /// The same, to pick one thing from.
    static var picker: LedgerUIFormStyle {
        var style = page
        style.top = 0
        style.foot = LedgerSpace.section
        style.hushes = true
        return style
    }

    /// The same, with nothing over the first and as much under the last as a plain list.
    static var rows: LedgerUIFormStyle {
        var style = page
        style.top = 0
        style.foot = 8
        return style
    }

    /// Rows edge to edge on the page, as a plain list has them.
    static var plain: LedgerUIFormStyle {
        LedgerUIFormStyle(cards: false, side: 16, leastRow: 52 + 1 / 3, gap: 8, top: 0, pad: 15, leastTap: 74,
                          leastHeader: 0, leastFooter: 52 + 1 / 3, headerPad: 10, footerPad: 15)
    }

    /// The same in the system's fonts, as the editors that come up in a sheet have them.
    static var sheet: LedgerUIFormStyle {
        var style = plain
        style.typed = true
        return style
    }

    /// The same, with headings and footnotes in line with a band and its fields.
    static var banded: LedgerUIFormStyle {
        var style = plain
        style.captionSide = 20
        style.leastHeader = 26
        style.headerPad = 0
        style.footerPad = 0
        return style
    }
}

/// A place on a page to open it at: an item, or a view in it by its identifier.
struct LedgerUIFormPlace: Equatable {
    var item: String
    var view: String?
}

@MainActor
final class LedgerUIFormController: LedgerUIPlainListController {
    private struct Item: Hashable {
        enum Kind: Hashable { case row, note, hosted, content }
        var id: String
        var kind: Kind
    }

    /// Makes the view of a `hosted` item.
    var host: (String) -> AnyView = { _ in AnyView(EmptyView()) }
    private let style: LedgerUIFormStyle
    private var sections: [LedgerUIFormSection] = []
    private var items: [Item: LedgerUIFormItem] = [:]
    private var typeSize: DynamicTypeSize?
    private var listHeight: CGFloat = 0
    /// What the keyboard takes of a list that runs on behind it, above what
    /// the page keeps clear at its foot.
    private var keyboard: CGFloat = 0

    override var runsOn: Bool { style.typed }
    private var place: LedgerUIFormPlace?
    private var placed = false
    private var source: UICollectionViewDiffableDataSource<String, Item>!

    init(style: LedgerUIFormStyle = LedgerUIFormStyle()) {
        self.style = style
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func makeLayout() -> UICollectionViewLayout {
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.interSectionSpacing = style.gap
        return UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            var list = UICollectionLayoutListConfiguration(appearance: self?.style.cards == false ? .plain : .insetGrouped)
            // A form of the system's has its own ground, clear on a sheet of glass.
            if self?.style.native != true || self?.style.paper == true { list.backgroundColor = .clear }
            list.headerTopPadding = 0
            list.itemSeparatorHandler = { [weak self] index, separator in
                guard let self, let item = source.itemIdentifier(for: index) else { return separator }
                var separator = separator
                if style.bare || items[item]?.ruled == false {
                    separator.topSeparatorVisibility = .hidden
                    separator.bottomSeparatorVisibility = .hidden
                } else if !style.cards {
                    // Also over the first row of a page without a heading, and
                    // under a section's last, unless a heading comes next.
                    let last = index.item == collection.numberOfItems(inSection: index.section) - 1
                    let bare = last && titled(after: index.section) && sections[index.section].footer == nil
                    separator.bottomSeparatorVisibility = bare ? .hidden : .visible
                    let caps = style.capped && index == IndexPath(item: 0, section: 0) && sections[0].header == nil
                    separator.topSeparatorVisibility = caps ? .visible : .hidden
                    // A fold's own line starts at its title.
                    if let rule = Self.folds(items[item]) == nil ? sections[index.section].rule : nil {
                        let insets = NSDirectionalEdgeInsets(top: 0, leading: rule, bottom: 0, trailing: sections[index.section].ruleEnd ?? style.side)
                        separator.topSeparatorInsets = insets
                        separator.bottomSeparatorInsets = insets
                    }
                    if last {
                        // The hairline starts at the titles.
                        let label: CGFloat? = if case let .row(row) = items[item], row.labelled {
                            style.side + LedgerUIFormLabel.width + LedgerUIFormLabel.spacing
                        } else { nil }
                        separator.bottomSeparatorInsets = NSDirectionalEdgeInsets(top: 0, leading: label ?? sections[index.section].closing ?? style.side, bottom: 0, trailing: style.side)
                    }
                }
                return separator
            }
            list.trailingSwipeActionsConfigurationProvider = { [weak self] index in
                guard let item = self?.source.itemIdentifier(for: index) else { return nil }
                if case let .content(_, content, _) = self?.items[item] { return (content as? any LedgerUISwipedContent)?.swipe() }
                let id = item.id
                guard self?.row(id)?.delete != nil else { return nil }
                return UISwipeActionsConfiguration(actions: [
                    UIContextualAction(style: .destructive, title: String(localized: "删除")) { _, _, done in
                        self?.row(id)?.delete?.run(())
                        done(true)
                    },
                ])
            }
            if let self, sections.indices.contains(index) {
                list.headerMode = sections[index].header == nil ? .none : .supplementary
                list.footerMode = sections[index].footer == nil ? .none : .supplementary
            }
            let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
            section.contentInsets.top = 0
            section.contentInsets.bottom = 0
            // A pinned footnote would lie over the rows.
            for caption in section.boundarySupplementaryItems { caption.pinToVisibleBounds = false }
            return section
        }, configuration: configuration)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if style.native, style.paper {
            view.backgroundColor = .clear
        } else if style.native {
            view.backgroundColor = .clear
            collection.backgroundColor = nil
            // The same ground behind the keyboard, where the list ends.
            let ground = UITableView(frame: view.bounds, style: .insetGrouped)
            ground.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            ground.isUserInteractionEnabled = false
            ground.accessibilityElementsHidden = true
            view.insertSubview(ground, at: 0)
        }
        collection.contentInset = UIEdgeInsets(top: style.top, left: 0, bottom: style.cards ? style.gap : style.foot, right: 0)
        collection.selfSizingInvalidation = .enabledIncludingConstraints
        if style.hushes { collection.keyboardDismissMode = .onDrag }
        let rows = UICollectionView.CellRegistration<LedgerUIFormCell, Item> { [weak self] cell, index, item in
            guard let self, case let .row(row) = items[item] else { return }
            cell.plain = ground(at: index.section) ?? .ledgerThemed(.page)
            cell.fill(row, style: style, form: self)
        }
        let notes = UICollectionView.CellRegistration<LedgerUIFormNoteCell, Item> { [weak self] cell, _, item in
            guard let self, case let .note(_, text, token) = items[item] else { return }
            cell.fill(text, token: token, least: style.leastRow)
        }
        let hosted = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in
            guard let self else { return }
            cell.contentConfiguration = UIHostingConfiguration { self.host(item.id) }
                .margins(.horizontal, style.side).margins(.vertical, 0)
            cell.backgroundConfiguration = style.bare ? .clear() : LedgerUIFormCell.ground
        }
        let contents = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, index, item in
            guard let self, case let .content(_, content, _) = items[item] else { return }
            cell.contentConfiguration = content
            if style.native {
                cell.backgroundConfiguration = cell.defaultBackgroundConfiguration()
                return
            }
            // None at all would be the tint.
            var ground = UIBackgroundConfiguration.clear()
            ground.backgroundColor = self.ground(at: index.section) ?? .clear
            cell.backgroundConfiguration = ground
        }
        let headers = UICollectionView.SupplementaryRegistration<LedgerUIFormCaption>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, index in
            self?.fill(view, header: true, section: index.section)
        }
        let footers = UICollectionView.SupplementaryRegistration<LedgerUIFormCaption>(elementKind: UICollectionView.elementKindSectionFooter) { [weak self] view, _, index in
            self?.fill(view, header: false, section: index.section)
        }
        source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, index, item in
            switch item.kind {
            case .row: collection.dequeueConfiguredReusableCell(using: rows, for: index, item: item)
            case .note: collection.dequeueConfiguredReusableCell(using: notes, for: index, item: item)
            case .hosted: collection.dequeueConfiguredReusableCell(using: hosted, for: index, item: item)
            case .content: collection.dequeueConfiguredReusableCell(using: contents, for: index, item: item)
            }
        }
        source.supplementaryViewProvider = { collection, kind, index in
            kind == UICollectionView.elementKindSectionHeader
                ? collection.dequeueConfiguredReusableSupplementary(using: headers, for: index)
                : collection.dequeueConfiguredReusableSupplementary(using: footers, for: index)
        }
    }

    private func ground(at section: Int) -> UIColor? {
        sections.indices.contains(section) ? sections[section].ground : nil
    }

    private func fill(_ view: LedgerUIFormCaption, header: Bool, section: Int) {
        guard sections.indices.contains(section) else { return }
        var under = UIBackgroundConfiguration.clear()
        under.backgroundColor = !header && sections[section].footed ? ground(at: section) ?? .clear : .clear
        view.backgroundConfiguration = under
        if header {
            var measures = style
            if sections[section].plainlyHeaded {
                // On a wide page it starts where the page's others do.
                if traitCollection.horizontalSizeClass != .regular { measures.captionSide = nil }
                measures.leastHeader = LedgerUIFormStyle.plain.leastHeader
                measures.headerPad = LedgerUIFormStyle.plain.headerPad
            }
            view.fill(sections[section].header ?? "", header: true, first: section == 0, ruled: false, style: measures,
                      aside: sections[section].aside)
        } else {
            // A plain list draws a footnote as one more row, unless a heading comes next.
            view.fill(sections[section].footer ?? "", header: false, first: false, ruled: !style.cards && (style.lined || !titled(after: section)), style: style,
                      token: sections[section].footToken, font: sections[section].footStyle)
        }
    }

    /// Writes the headings and footnotes that only say something else where
    /// they stand. A section drawn again would end the writing in its fields.
    private func reword(_ changed: [LedgerUIFormSection]) {
        let context = UICollectionViewLayoutInvalidationContext()
        for section in changed {
            guard let index = sections.firstIndex(of: section) else { continue }
            for (kind, header) in [(UICollectionView.elementKindSectionHeader, true), (UICollectionView.elementKindSectionFooter, false)] {
                let place = IndexPath(item: 0, section: index)
                guard let view = collection.supplementaryView(forElementKind: kind, at: place) as? LedgerUIFormCaption else { continue }
                fill(view, header: header, section: index)
                context.invalidateSupplementaryElements(ofKind: kind, at: [place])
            }
        }
        collection.collectionViewLayout.invalidateLayout(with: context)
    }

    /// The section after this one has a heading.
    private func titled(after section: Int) -> Bool {
        sections.indices.contains(section + 1) && sections[section + 1].header != nil
    }

    func show(_ sections: [LedgerUIFormSection], typeSize: DynamicTypeSize) {
        let first = self.typeSize == nil
        let textChanged = typeSize != self.typeSize
        self.typeSize = typeSize
        let last = items
        let lastSections = self.sections
        items = [:]
        self.sections = sections
        var snapshot = NSDiffableDataSourceSnapshot<String, Item>()
        for section in sections {
            snapshot.appendSections([section.id])
            for content in section.items {
                let kind: Item.Kind = switch content {
                case .row: .row
                case .note: .note
                case .hosted: .hosted
                case .content: .content
                }
                let item = Item(id: content.id, kind: kind)
                // The data source stops on an identity given twice.
                if items.updateValue(content, forKey: item) == nil { snapshot.appendItems([item], toSection: section.id) }
            }
        }
        if first || textChanged {
            source.applySnapshotUsingReloadData(snapshot)
            return
        }
        // A heading or a footnote that changed is a section drawn again.
        func caption(_ section: LedgerUIFormSection, _ all: [LedgerUIFormSection]) -> [String?] {
            let index = all.firstIndex(of: section) ?? 0
            let titled = all.indices.contains(index + 1) && all[index + 1].header != nil
            return [section.header.map { $0 + (section.aside ?? "") }, section.footer, index == 0 ? "first" : nil, titled ? "titled" : nil]
        }
        let captions = Dictionary(lastSections.map { ($0.id, caption($0, lastSections)) }, uniquingKeysWith: { first, _ in first })
        let renamed = sections.filter { section in captions[section.id].map { $0 != caption(section, sections) } ?? false }
        // So is one that lies on another ground, which its rows do not say.
        let grounds = Dictionary(lastSections.map { ($0.id, $0.ground) }, uniquingKeysWith: { first, _ in first })
        let moved = sections.filter { section in grounds[section.id].map { $0 != section.ground } ?? false }.map(\.id)
        // A view that looks the same still has to be told what it does now.
        for (item, content) in items where item.kind == .content {
            guard case let .content(_, content, _) = content, let index = source.indexPath(for: item),
                  let cell = collection.cellForItem(at: index) as? UICollectionViewListCell else { continue }
            if last[item] == items[item] { cell.contentConfiguration = content }
        }
        let redrawn = snapshot.itemIdentifiers.filter { last[$0] != nil && last[$0] != items[$0] }
        let structureChanged = source.snapshot().itemIdentifiers != snapshot.itemIdentifiers
            || source.snapshot().sectionIdentifiers != snapshot.sectionIdentifiers
        guard structureChanged || !redrawn.isEmpty || !renamed.isEmpty || !moved.isEmpty else { return }
        func shape(_ caption: [String?]) -> [String?] { [caption[0].map { _ in "" }, caption[1].map { _ in "" }, caption[2], caption[3]] }
        let reworded = structureChanged ? [] : renamed.filter { section in
            !moved.contains(section.id) && captions[section.id].map { shape($0) == shape(caption(section, sections)) } ?? false
        }
        defer { if !reworded.isEmpty { reword(reworded) } }
        snapshot.reloadSections(renamed.map(\.id).filter { id in !reworded.contains { $0.id == id } && !moved.contains(id) } + moved)
        snapshot.reconfigureItems(redrawn)
        let folds = redrawn.contains { items[$0].map(Self.folds) != last[$0].map(Self.folds) }
        // A page of contents changes at once, as it did in SwiftUI.
        source.apply(snapshot, animatingDifferences: structureChanged && !style.bare && (!style.steady || folds) && view.window != nil && !UIAccessibility.isReduceMotionEnabled)
    }

    /// Whether a fold is open; nil for anything else.
    private static func folds(_ item: LedgerUIFormItem?) -> Bool? {
        guard case let .content(_, content, _) = item else { return nil }
        return (content as? LedgerUIImportFold)?.open
    }

    /// Opens the page with this in the middle, once.
    func open(at place: LedgerUIFormPlace?) {
        guard let place, self.place == nil else { return }
        self.place = place
        view.setNeedsLayout()
    }

    private func reach() {
        guard let place, !placed, view.window != nil, collection.bounds.height > 0,
              let index = source.indexPath(for: Item(id: place.item, kind: .content)) else { return }
        placed = true
        // The rows on the way are only as high as the list guessed at first.
        for _ in 0..<3 {
            collection.scrollToItem(at: index, at: .centeredVertically, animated: false)
            collection.layoutIfNeeded()
        }
        guard let id = place.view, let cell = collection.cellForItem(at: index), let view = Self.find(id, in: cell) else { return }
        let inset = collection.adjustedContentInset
        let middle = view.convert(view.bounds, to: collection).midY - (collection.bounds.height + inset.top - inset.bottom) / 2
        let most = max(-inset.top, collection.contentSize.height + inset.bottom - collection.bounds.height)
        collection.setContentOffset(CGPoint(x: 0, y: min(most, max(-inset.top, middle))), animated: false)
    }

    private static func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for child in view.subviews { if let found = find(id, in: child) { return found } }
        return nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        reach()
        if runsOn {
            let taken = max(0, view.bounds.maxY - view.keyboardLayoutGuide.layoutFrame.minY - view.safeAreaInsets.bottom)
            if abs(taken - keyboard) > 0.5 {
                collection.contentInset.bottom += taken - keyboard
                collection.verticalScrollIndicatorInsets.bottom += taken - keyboard
                keyboard = taken
            }
        }
        // The keyboard came up: the field being written in stays in sight.
        let height = collection.bounds.height - (runsOn ? collection.adjustedContentInset.bottom : 0)
        defer { listHeight = height }
        guard height < listHeight, let row = collection.visibleCells.lazy.compactMap({
            ($0 as? UICollectionViewListCell)?.contentView as? any LedgerUIFormWriting
        }).first(where: { $0.writing != nil }) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let field = row.writing else { return }
            let place = field.convert(row.caret ?? field.bounds, to: collection).insetBy(dx: 0, dy: -4)
            guard runsOn else { return collection.scrollRectToVisible(place, animated: true) }
            // In place at once, and drawn on its way: a tap that follows meets
            // the field, not the bar that a list still moving has under it.
            UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.collection.scrollRectToVisible(place, animated: false)
            }
        }
    }

    /// The row as it was last told, with what it does now.
    func row(_ id: String) -> LedgerUIFormRow? {
        guard case let .row(row) = items[Item(id: id, kind: .row)], row.enabled else { return nil }
        return row
    }

    private func tappable(_ index: IndexPath) -> LedgerUIFormRow? {
        guard let item = source.itemIdentifier(for: index), let row = row(item.id), row.tap != nil else { return nil }
        return row
    }

    @objc(collectionView:shouldHighlightItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool { tappable(indexPath) != nil }

    @objc(collectionView:shouldSelectItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool { tappable(indexPath) != nil }

    @objc(collectionView:didSelectItemAtIndexPath:)
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        tappable(indexPath)?.tap?.run(())
    }

    @objc(collectionView:contextMenuConfigurationForItemsAtIndexPaths:point:)
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let index = indexPaths.first, let id = source.itemIdentifier(for: index)?.id, let row = row(id), row.holds else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions: [UIAction] = []
            if let url = row.share {
                actions.append(UIAction(title: String(localized: "分享"), image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    guard let self else { return }
                    LedgerUI.share([url], from: self.collection.cellForItem(at: index) ?? self.collection)
                })
            }
            actions.append(UIAction(title: String(localized: "删除"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                self?.row(id)?.delete?.run(())
            })
            return UIMenu(children: actions)
        }
    }
}

/// A form in SwiftUI's stack.
struct LedgerUIFormPage: View {
    var style = LedgerUIFormStyle()
    /// What tests find the list by.
    var identifier: String?
    var refresh: (() async -> Void)?
    let sections: [LedgerUIFormSection]
    /// Where the page opens, once it is told; its top without.
    var opens: LedgerUIFormPlace?
    var host: (String) -> AnyView = { _ in AnyView(EmptyView()) }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        LedgerUIListPage(make: { [style] in LedgerUIFormController(style: style) }, update: { controller in
            controller.host = host
            if let identifier { controller.collection.accessibilityIdentifier = identifier }
            if (controller.onRefresh == nil) != (refresh == nil) || refresh != nil { controller.onRefresh = refresh }
            controller.show(sections, typeSize: dynamicTypeSize)
            controller.open(at: opens)
        })
    }
}

// MARK: - Rows

/// A row: its symbol, its title over a line of detail, its value, and what
/// ends it. VoiceOver reads it as one button or switch.
@MainActor
private final class LedgerUIFormCell: UICollectionViewListCell {
    private let body = LedgerUIFormRowBody()
    private let icon = UIImageView()
    private lazy var iconWidth = icon.widthAnchor.constraint(equalToConstant: 26)
    private let title = UILabel()
    private let detail = UILabel()
    private let value = UILabel()
    private let chevron = LedgerUI.symbol("chevron.right", size: 12, weight: .semibold, color: .ledgerThemed(.meta))
    private let updown = LedgerUI.symbol("chevron.up.chevron.down", size: 11, weight: .semibold, color: .ledgerThemed(.meta))
    private let toggle = LedgerUISwitch()
    private let commit = LedgerAgentRowText()
    private let words: UIStackView
    private let end: UIStackView
    private let menu = UIButton(type: .custom)
    /// The control of a row that has one of the system's.
    private let tail = UIStackView()
    private var tailKind: LedgerUIFormRow.End?
    /// The size of a picker's choice on one line, which its button is held to:
    /// one drawn again is laid out with insets that it no longer has.
    private var choice = CGSize.zero
    private var choiceSize: (width: NSLayoutConstraint, height: NSLayoutConstraint)?
    private var grounded = true
    /// On the system's own cards.
    private var native = false
    /// How much of the row its value has, where that is worked out here.
    private lazy var share = end.widthAnchor.constraint(equalToConstant: 0)
    private var brief = false
    /// Its value can go under its name.
    private var stacks = false
    /// What a row that is on no card lies on.
    var plain = UIColor.ledgerThemed(.page)
    private var line: UIStackView!
    private var sides: [NSLayoutConstraint] = []
    private var least: NSLayoutConstraint!
    private var head: NSLayoutConstraint!
    private var tailHead: NSLayoutConstraint!

    /// The arrow of a row that cannot be used.
    private static let faint = UIColor { traits in
        let arrow = UIColor.tertiaryLabel.resolvedColor(with: traits)
        return arrow.withAlphaComponent(arrow.cgColor.alpha / 2)
    }

    static var ground: UIBackgroundConfiguration {
        var ground = UIBackgroundConfiguration.listGroupedCell()
        ground.backgroundColor = LedgerUIPalette.surface
        return ground
    }

    override init(frame: CGRect) {
        words = LedgerUI.stack([title, detail], spacing: 2)
        end = LedgerUI.stack([value, commit], spacing: 2, alignment: .trailing)
        super.init(frame: frame)
        icon.contentMode = .center
        title.numberOfLines = 0
        detail.numberOfLines = 0
        value.numberOfLines = 1
        value.textAlignment = .right
        line = LedgerUI.stack([icon, words, end, chevron, updown, toggle, tail], axis: .horizontal, spacing: 12, alignment: .center)
        for view in [title, words] {
            view.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            view.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        }
        value.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        tail.setContentHuggingPriority(.required, for: .horizontal)
        value.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        for view in [body, menu, line!] as [UIView] { view.translatesAutoresizingMaskIntoConstraints = false }
        contentView.addSubview(body)
        body.addSubview(line)
        body.addSubview(menu)
        menu.showsMenuAsPrimaryAction = true
        menu.isAccessibilityElement = false
        least = body.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        // The cell shrinks to its least height, not to the list's estimate.
        let shrink = body.heightAnchor.constraint(equalToConstant: 0)
        shrink.priority = .init(1)
        // The value takes no more than its own width, and the title the rest.
        let narrow = end.widthAnchor.constraint(equalToConstant: 0)
        narrow.priority = .defaultLow
        let foot = body.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        foot.priority = .init(999)
        sides = [
            line.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: line.trailingAnchor),
        ]
        head = words.topAnchor.constraint(greaterThanOrEqualTo: body.topAnchor)
        tailHead = tail.topAnchor.constraint(greaterThanOrEqualTo: body.topAnchor)
        NSLayoutConstraint.activate(sides + [
            body.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            body.topAnchor.constraint(equalTo: contentView.topAnchor),
            foot, least, shrink, narrow,
            line.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            head, tailHead,
            line.topAnchor.constraint(greaterThanOrEqualTo: body.topAnchor),
            menu.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            menu.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            menu.topAnchor.constraint(equalTo: body.topAnchor),
            menu.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            iconWidth,
            icon.heightAnchor.constraint(equalToConstant: 26),
            // The hairline starts at the titles.
            separatorLayoutGuide.leadingAnchor.constraint(equalTo: words.leadingAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func fill(_ row: LedgerUIFormRow, style: LedgerUIFormStyle, form: LedgerUIFormController) {
        least.constant = row.least ?? (row.tap == nil ? style.leastRow : style.leastTap)
        head.constant = style.pad
        // A switch is taller than its row's words and does not push the row.
        if case .systemToggle = row.end { tailHead.constant = 0 } else { tailHead.constant = style.pad }
        for constraint in sides { constraint.constant = row.side ?? style.side }
        // The system's arrow keeps some of its own.
        if row.end == .disclosure { sides[1].constant -= style.typed ? 8 : 6 }
        grounded = style.cards
        native = style.native
        share.isActive = row.tinted && row.value != nil
        if !share.isActive { title.preferredMaxLayoutWidth = 0 }
        brief = row.brief
        accessories = row.end == .disclosure ? [.disclosureIndicator(options: .init(tintColor: row.enabled ? .tertiaryLabel : Self.faint))] : []
        icon.isHidden = row.icon == nil
        icon.image = row.icon.flatMap { LedgerAgentRowType.symbol($0, size: row.labelled ? LedgerUIFormLabel.symbol * (row.stock ? 1.27 : 1) : 17) }
        iconWidth.constant = row.labelled ? LedgerUIFormLabel.width - (row.stock ? 2 : 0) : 26
        line.setCustomSpacing(row.labelled ? LedgerUIFormLabel.spacing + (row.stock ? 4 : 0) : 12, after: icon)
        icon.tintColor = row.tinted && !style.paper && row.token == .ink ? .systemBlue : .ledgerThemed(row.token == .ink && !row.stock ? .secondary : row.token)
        let typed = style.native || style.typed || row.typed
        let color: UIColor = if row.stock, !row.enabled { .tertiaryLabel }
            else if row.stock, row.token == .expense { .systemRed }
            else if typed, row.token == .ink { .label }
            else { .ledgerThemed(row.token) }
        LedgerUI.set(title, row.title, font: typed ? .preferredFont(forTextStyle: .body) : LedgerUI.font(LedgerType.body), color: color)
        if let aside = row.aside {
            let text = NSMutableAttributedString(attributedString: title.attributedText ?? NSAttributedString())
            let space = NSTextAttachment()
            space.image = UIImage()
            space.bounds = CGRect(x: 0, y: 0, width: 6, height: 0)
            text.append(NSAttributedString(attachment: space))
            text.append(NSAttributedString(string: aside, attributes: [
                .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.meta), .baselineOffset: 1,
            ]))
            title.attributedText = text
        }
        words.spacing = row.spread
        detail.isHidden = row.detail == nil
        LedgerUI.set(detail, row.detail ?? "", font: row.stock ? .preferredFont(forTextStyle: .footnote) : row.code ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.note),
                     color: row.stock ? .secondaryLabel : .ledgerThemed(.meta))
        value.isHidden = row.value == nil
        value.numberOfLines = typed ? 0 : 1
        LedgerUI.set(value, row.value ?? "", font: typed ? .preferredFont(forTextStyle: .body) : LedgerUI.font(LedgerType.note),
                     color: typed && !row.tinted ? .secondaryLabel : .ledgerThemed(.meta))
        // Its text came with an alignment of its own.
        value.textAlignment = .right
        if row.brief {
            value.numberOfLines = 1
            value.lineBreakMode = .byTruncatingMiddle
        }
        stacks = style.typed

        chevron.isHidden = row.end != .chevron
        updown.isHidden = true
        toggle.isHidden = true
        commit.isHidden = true
        menu.isHidden = true
        menu.menu = nil
        let id = row.id
        switch row.end {
        case .none, .chevron, .disclosure: break
        case .systemToggle, .picker, .time, .day, .spinner, .symbol: break
        case let .toggle(on):
            toggle.isHidden = false
            toggle.isEnabled = row.enabled
            toggle.set(on, animated: window != nil)
            toggle.onChange = { [weak form, weak toggle] on in
                form?.row(id)?.set?.run(on)
                // A page may refuse the change; the row then says so.
                // It draws again first, so ask a moment later.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if let row = form?.row(id), case let .toggle(kept) = row.end { toggle?.set(kept, animated: true) }
                }
            }
        case let .menu(choices, chosen):
            updown.isHidden = false
            menu.isHidden = false
            menu.isEnabled = row.enabled
            menu.menu = UIMenu(options: .singleSelection, children: choices.enumerated().map { index, choice in
                UIAction(title: choice, state: index == chosen ? .on : .off) { [weak form] _ in form?.row(id)?.choose?.run(index) }
            })
        case let .stamp(hash):
            commit.isHidden = hash == nil
            commit.attributedText = NSAttributedString(string: hash ?? "", attributes: [
                .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.meta),
            ])
            commit.accessibilityLabel = String(localized: "构建提交 \(hash ?? "")")
        }
        end.isHidden = value.isHidden && commit.isHidden
        let switches = if case .systemToggle = row.end { true } else { !toggle.isHidden }
        line.setCustomSpacing(switches ? 8 : row.tinted ? 12 : 32, after: words)
        fillTail(row, form: form)
        fold(in: contentView.bounds.width)
        line.alpha = row.enabled || switches || row.stock ? 1 : 0.5

        // One name, on the control that answers to it.
        body.accessibilityIdentifier = body.control == nil ? row.id : nil
        body.commit = commit
        body.shown = [title, detail, value].filter { !$0.isHidden }
        body.accessibilityLabel = LedgerUI.spoken([row.title, row.aside ?? "", row.detail ?? "", row.value ?? ""])
        switch row.end {
        case let .toggle(on), let .systemToggle(on):
            // What a `UISwitch` is to VoiceOver and to the tests.
            body.accessibilityTraits = LedgerUISwitch.traits
            body.accessibilityValue = on ? "1" : "0"
            body.activate = { [weak self] in
                guard let self else { return }
                if let system = tail.arrangedSubviews.first as? UISwitch {
                    system.setOn(!system.isOn, animated: true)
                    system.sendActions(for: .valueChanged)
                } else {
                    toggle.flip()
                }
            }
        case .menu:
            body.accessibilityTraits = .button
            body.accessibilityValue = nil
            // Before 17.4 VoiceOver taps the row instead, and so the menu.
            if #available(iOS 17.4, *) {
                body.activate = { [weak self] in self?.menu.performPrimaryAction() }
            } else {
                body.activate = nil
            }
        default:
            body.accessibilityTraits = row.tap == nil ? .staticText : .button
            body.accessibilityValue = nil
            body.activate = row.tap == nil ? nil : { [weak form] in form?.row(id)?.tap?.run(()) }
        }
        if !row.enabled { body.accessibilityTraits.insert(.notEnabled) }
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        fold(in: attributes.size.width)
        return super.preferredLayoutAttributesFitting(attributes)
    }

    private static let folded = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 0)

    /// A choice too long to stand beside the row's title goes under it, on
    /// one line, as a `Picker` in a list puts it, and so does any in large text.
    private func fold(in width: CGFloat) {
        guard width > 0 else { return }
        let button = if case .picker = tailKind { tail.arrangedSubviews.first as? UIButton } else { UIButton?.none }
        var folded = false
        if let button {
            let room = width - sides[0].constant - sides[1].constant - (icon.isHidden ? 0 : 38) - 8
            // Not the label's own size, which it reports as endless while it is filled again.
            let name = title.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).width
            folded = name + choice.width > room || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            let insets = folded ? Self.folded : .zero
            if button.configuration?.contentInsets != insets { button.configuration?.contentInsets = insets }
            choiceSize?.width.constant = choice.width + insets.leading
            choiceSize?.height.constant = choice.height + insets.top + insets.bottom
            line.setCustomSpacing(folded ? 10 / 3 : 8, after: words)
        } else if share.isActive {
            // The title has what the value leaves it, and a brief value what the title does.
            let room = width - sides[0].constant - sides[1].constant - iconWidth.constant - line.customSpacing(after: icon) - 12
            func natural(_ label: UILabel) -> CGFloat {
                ceil(label.attributedText?.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                                        options: .usesLineFragmentOrigin, context: nil).width ?? 0) + 1
            }
            let wide = natural(value)
            share.constant = min(wide, max(brief ? room / 2 : room * 0.65, room - natural(title)))
            title.preferredMaxLayoutWidth = room - share.constant
        } else if stacks {
            // In large text a value goes under its name.
            let day = if case .day = tailKind { true } else { false }
            folded = traitCollection.preferredContentSizeCategory.isAccessibilityCategory && (day || !value.isHidden)
            line.setCustomSpacing(folded ? (day ? 2 : 5) : day ? 8 : 32, after: words)
            value.textAlignment = folded ? .natural : .right
        }
        let axis: NSLayoutConstraint.Axis = folded ? .vertical : .horizontal
        guard line.axis != axis else { return }
        line.axis = axis
        line.alignment = folded ? .leading : .center
    }

    /// The system's controls are kept while the row has the same one.
    private func fillTail(_ row: LedgerUIFormRow, form: LedgerUIFormController) {
        let id = row.id
        func put(_ view: UIView) {
            for old in tail.arrangedSubviews { old.removeFromSuperview() }
            tail.addArrangedSubview(view)
        }
        tail.isHidden = false
        body.control = nil
        switch row.end {
        case let .systemToggle(on):
            if let kept = tail.arrangedSubviews.first as? UISwitch, case .systemToggle = tailKind {
                if kept.isOn != on { kept.setOn(on, animated: window != nil) }
            } else {
                let made = LedgerUI.toggle(on, identifier: nil, label: row.title) { [weak form] on in form?.row(id)?.set?.run(on) }
                made.onTintColor = .ledgerThemed(.fill)
                put(made)
            }
            (tail.arrangedSubviews.first as? UISwitch)?.isEnabled = row.enabled
        case let .picker(choices, chosen):
            let button = (tail.arrangedSubviews.first as? UIButton) ?? UIButton(configuration: .plain())
            if button.superview == nil {
                put(button)
                let size = (width: button.widthAnchor.constraint(lessThanOrEqualToConstant: 0), height: button.heightAnchor.constraint(equalToConstant: 0))
                NSLayoutConstraint.activate([size.width, size.height])
                choiceSize = size
            }
            var look = UIButton.Configuration.plain()
            // The hair space keeps the first letter whole: the button cuts it at its edge.
            look.attributedTitle = AttributedString(choices.indices.contains(chosen) ? "\u{200A}" + choices[chosen] : "",
                                                    attributes: AttributeContainer([.font: UIFont.preferredFont(forTextStyle: .body)]))
            look.indicator = .popup
            look.titleLineBreakMode = .byTruncatingMiddle
            look.contentInsets = .zero
            look.baseForegroundColor = .ledgerThemed(.fill)
            choice = UIButton(configuration: look).intrinsicContentSize
            look.contentInsets = line.axis == .vertical ? Self.folded : .zero
            button.configuration = look
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.showsMenuAsPrimaryAction = true
            button.isEnabled = row.enabled
            button.accessibilityIdentifier = id
            button.accessibilityLabel = row.title
            button.accessibilityValue = choices.indices.contains(chosen) ? choices[chosen] : nil
            button.menu = UIMenu(options: .singleSelection, children: choices.enumerated().map { index, choice in
                UIAction(title: choice, state: index == chosen ? .on : .off) { [weak form] _ in form?.row(id)?.choose?.run(index) }
            })
            body.control = button
        case let .time(date), let .day(date):
            let picker = (tail.arrangedSubviews.first as? UIDatePicker) ?? UIDatePicker()
            if picker.superview == nil {
                picker.datePickerMode = if case .day = row.end { .date } else { .time }
                picker.preferredDatePickerStyle = .compact
                picker.addAction(UIAction { [weak form, weak picker] _ in
                    if let picker { form?.row(id)?.pick?.run(picker.date) }
                }, for: .valueChanged)
                put(picker)
            }
            picker.accessibilityIdentifier = id
            picker.accessibilityLabel = row.title
            picker.minimumDate = row.earliest
            if picker.date != date { picker.date = date }
            body.control = picker
        case .spinner:
            let wheel = UIActivityIndicatorView(style: .medium)
            if row.stock { wheel.color = .ledgerThemed(.fill) }
            put(wheel)
            wheel.startAnimating()
        case let .symbol(name, token):
            put(LedgerUI.symbol(name, size: 17, color: .ledgerThemed(token)))
        default:
            tail.isHidden = true
            for old in tail.arrangedSubviews { old.removeFromSuperview() }
        }
        tailKind = row.end
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        // A control of the last row would answer for it.
        for old in tail.arrangedSubviews { old.removeFromSuperview() }
        tailKind = nil
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        if native {
            // A row that is no button stays as it is under a finger.
            backgroundConfiguration = .listGroupedCell().updated(for: state)
            return
        }
        var ground = Self.ground
        if !grounded { ground.backgroundColor = plain }
        if state.isHighlighted || state.isSelected { ground.backgroundColor = LedgerUIPalette.well }
        backgroundConfiguration = ground
    }
}

/// The room of a symbol that grows with the text.
private enum LedgerUIFormLabel {
    /// 0 at the standard size, 1 at the largest.
    static var grown: CGFloat { max(0, (LedgerTextSizeOverride.growth - 1) / 1.84) }
    static var symbol: CGFloat { 17 + 14 * grown }
    static var width: CGFloat { 26 + 41 * grown }
    static var spacing: CGFloat { 12 + 4.7 * grown }
}

/// The one element a row is.
@MainActor
private final class LedgerUIFormRowBody: UIView {
    var activate: (() -> Void)?
    var shown: [UIView] = []
    weak var commit: UIView?
    /// A control that speaks for itself: the row is then its title and it.
    weak var control: UIView? {
        didSet {
            isAccessibilityElement = control == nil
            // It says the row's title itself.
            accessibilityElements = control.map { [$0] }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityActivate() -> Bool {
        guard let activate else { return false }
        activate()
        return true
    }

    /// Tests still find the row's words.
    override var automationElements: [Any]? {
        get { shown + [commit, control].compactMap { $0 }.filter { !$0.isHidden } }
        set {}
    }
}

/// `BalancedToggleStyle`: a capsule and its knob.
@MainActor
final class LedgerUISwitch: UIControl {
    static let traits = UISwitch().accessibilityTraits
    var onChange: (Bool) -> Void = { _ in }
    private(set) var isOn = false
    private let knob = UIView()

    init() {
        super.init(frame: .zero)
        layer.cornerRadius = 15.5
        knob.isUserInteractionEnabled = false
        knob.layer.cornerRadius = 13.5
        knob.layer.shadowOpacity = 0.15
        knob.layer.shadowRadius = 2
        knob.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(knob)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 51),
            heightAnchor.constraint(equalToConstant: 31),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        addAction(UIAction { [weak self] _ in self?.flip() }, for: .touchUpInside)
        paint()
    }

    required init?(coder: NSCoder) { nil }

    override var isEnabled: Bool { didSet { alpha = isEnabled ? 1 : 0.5 } }

    func flip() {
        guard isEnabled else { return }
        set(!isOn, animated: true)
        onChange(isOn)
    }

    func set(_ on: Bool, animated: Bool) {
        guard on != isOn else { return }
        isOn = on
        guard animated else { return paint() }
        UIView.animate(springDuration: 0.3, bounce: 0.2, options: [.beginFromCurrentState, .allowUserInteraction]) { self.paint() }
    }

    private func paint() {
        backgroundColor = isOn ? .ledgerThemed(.fill) : .ledgerThemed(.well)
        knob.backgroundColor = isOn ? .ledgerThemed(.onFill) : .white
        let right = isOn != (effectiveUserInterfaceLayoutDirection == .rightToLeft)
        knob.frame = CGRect(x: right ? 22 : 2, y: 2, width: 27, height: 27)
    }
}

/// Words on the page between two rows.
@MainActor
private final class LedgerUIFormNoteCell: UICollectionViewListCell {
    private let label = UILabel()
    private var least: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        least = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        least.priority = .init(999)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor, constant: 3),
            label.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 6),
            least,
        ])
        var ground = UIBackgroundConfiguration.listGroupedCell()
        ground.backgroundColor = .ledgerThemed(.page)
        backgroundConfiguration = ground
    }

    required init?(coder: NSCoder) { nil }

    func fill(_ text: String, token: LedgerThemeToken, least: CGFloat) {
        self.least.constant = least
        LedgerUI.set(label, text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(token))
    }
}

/// A section's heading or footnote.
@MainActor
private final class LedgerUIFormCaption: UICollectionViewListCell {
    private let label = UILabel()
    private let rule = UIView()
    private var least: NSLayoutConstraint!
    private var pad: NSLayoutConstraint!
    private var ruleEnd: NSLayoutConstraint!
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        let box = UIView()
        box.addSubview(label)
        least = box.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
        // No higher than that or its words, whatever the list's estimate.
        let shrink = box.heightAnchor.constraint(equalToConstant: 0)
        shrink.priority = .init(60)
        pad = label.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor)
        rule.backgroundColor = .separator
        rule.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(rule)
        ruleEnd = rule.trailingAnchor.constraint(equalTo: box.trailingAnchor)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            ruleEnd,
            rule.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            pad, least, shrink,
        ])
        pins = LedgerUIPins(box, in: contentView)
        backgroundConfiguration = .clear()
    }

    required init?(coder: NSCoder) { nil }

    func fill(_ text: String, header: Bool, first: Bool, ruled: Bool, style: LedgerUIFormStyle,
              token: LedgerThemeToken? = nil, font: UIFont.TextStyle? = nil, aside: String? = nil) {
        least.constant = header ? style.leastHeader : style.leastFooter
        pad.constant = header ? style.headerPad : style.footerPad
        rule.isHidden = !ruled
        if style.native || style.typed {
            // A plain list sets both in the body font, and a footnote like its rows.
            LedgerUI.set(label, text, font: .preferredFont(forTextStyle: font ?? (style.typed ? .body : header ? .headline : .footnote)),
                         color: token.map { UIColor.ledgerThemed($0) } ?? (style.typed && !header ? .label : .secondaryLabel))
        } else {
            LedgerUI.set(label, text, font: LedgerUI.font(LedgerType.note, aside == nil ? .regular : .medium), color: .ledgerThemed(.meta))
        }
        if let aside, !aside.isEmpty {
            let whole = NSMutableAttributedString(attributedString: label.attributedText ?? NSAttributedString())
            if whole.length > 0 { whole.addAttribute(.kern, value: 8, range: NSRange(location: whole.length - 1, length: 1)) }
            whole.append(NSAttributedString(string: aside, attributes: [.font: LedgerUI.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.meta)]))
            label.attributedText = whole
        }
        label.accessibilityTraits = header ? .header : .staticText
        // A plain list keeps this over its first heading.
        let side = style.captionSide ?? style.side
        ruleEnd.constant = side - style.side
        pins.set(NSDirectionalEdgeInsets(top: 0, leading: side, bottom: 0, trailing: side),
                 top: first && !style.cards ? 22 : style.native && !header ? 5 / 3 : 0, bottom: 0)
    }
}
#endif
