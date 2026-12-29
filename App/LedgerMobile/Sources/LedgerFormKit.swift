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
    }

    /// Unique in the form, and what tests find the row by.
    var id: String
    var icon: String?
    var title: String
    var detail: String?
    var value: String?
    var end = End.none
    /// The title's colour, and the symbol's where it is not ink.
    var token = LedgerThemeToken.ink
    var enabled = true
    var tap: LedgerUIFormAction<Void>?
    var set: LedgerUIFormAction<Bool>?
    var choose: LedgerUIFormAction<Int>?
}

enum LedgerUIFormItem: Equatable {
    case row(LedgerUIFormRow)
    /// A line of words on the page, between the cards' rows.
    case note(id: String, text: String, token: LedgerThemeToken)
    /// A view of SwiftUI's, for a control the kit does not draw.
    case hosted(id: String)

    var id: String {
        switch self {
        case let .row(row): row.id
        case let .note(id, _, _), let .hosted(id): id
        }
    }
}

struct LedgerUIFormSection: Equatable {
    var id: String
    var header: String?
    var footer: String?
    var items: [LedgerUIFormItem]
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
    /// The least height of a heading and of a footnote, centred in it.
    var leastCaption: CGFloat = 28
    /// Between a heading and its rows, and between the rows and a footnote.
    var headerGap: CGFloat = 0
    var footerGap: CGFloat = 0
}

@MainActor
final class LedgerUIFormController: LedgerUIPlainListController {
    private struct Item: Hashable {
        enum Kind: Hashable { case row, note, hosted }
        var id: String
        var kind: Kind
    }

    /// Makes the view of a `hosted` item.
    var host: (String) -> AnyView = { _ in AnyView(EmptyView()) }
    private let style: LedgerUIFormStyle
    private var sections: [LedgerUIFormSection] = []
    private var items: [Item: LedgerUIFormItem] = [:]
    private var typeSize: DynamicTypeSize?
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
            list.backgroundColor = .clear
            list.headerTopPadding = 0
            if let self, sections.indices.contains(index) {
                list.headerMode = sections[index].header == nil ? .none : .supplementary
                list.footerMode = sections[index].footer == nil ? .none : .supplementary
            }
            let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
            section.contentInsets.top = 0
            section.contentInsets.bottom = 0
            return section
        }, configuration: configuration)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.contentInset = UIEdgeInsets(top: style.top, left: 0, bottom: style.gap, right: 0)
        collection.selfSizingInvalidation = .enabledIncludingConstraints
        let rows = UICollectionView.CellRegistration<LedgerUIFormCell, Item> { [weak self] cell, _, item in
            guard let self, case let .row(row) = items[item] else { return }
            cell.fill(row, side: style.side, least: style.leastRow, form: self)
        }
        let notes = UICollectionView.CellRegistration<LedgerUIFormNoteCell, Item> { [weak self] cell, _, item in
            guard let self, case let .note(_, text, token) = items[item] else { return }
            cell.fill(text, token: token, least: style.leastRow)
        }
        let hosted = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in
            guard let self else { return }
            cell.contentConfiguration = UIHostingConfiguration { self.host(item.id) }
                .margins(.horizontal, style.side).margins(.vertical, 0)
            cell.backgroundConfiguration = LedgerUIFormCell.ground
        }
        let headers = UICollectionView.SupplementaryRegistration<LedgerUIFormCaption>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, index in
            guard let self, sections.indices.contains(index.section) else { return }
            view.fill(sections[index.section].header ?? "", header: true, style: style)
        }
        let footers = UICollectionView.SupplementaryRegistration<LedgerUIFormCaption>(elementKind: UICollectionView.elementKindSectionFooter) { [weak self] view, _, index in
            guard let self, sections.indices.contains(index.section) else { return }
            view.fill(sections[index.section].footer ?? "", header: false, style: style)
        }
        source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, index, item in
            switch item.kind {
            case .row: collection.dequeueConfiguredReusableCell(using: rows, for: index, item: item)
            case .note: collection.dequeueConfiguredReusableCell(using: notes, for: index, item: item)
            case .hosted: collection.dequeueConfiguredReusableCell(using: hosted, for: index, item: item)
            }
        }
        source.supplementaryViewProvider = { collection, kind, index in
            kind == UICollectionView.elementKindSectionHeader
                ? collection.dequeueConfiguredReusableSupplementary(using: headers, for: index)
                : collection.dequeueConfiguredReusableSupplementary(using: footers, for: index)
        }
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
        let captions = Dictionary(lastSections.map { ($0.id, [$0.header, $0.footer]) }, uniquingKeysWith: { first, _ in first })
        let renamed = sections.filter { section in captions[section.id].map { $0 != [section.header, section.footer] } ?? false }
        let redrawn = snapshot.itemIdentifiers.filter { last[$0] != nil && last[$0] != items[$0] }
        let structureChanged = source.snapshot().itemIdentifiers != snapshot.itemIdentifiers
            || source.snapshot().sectionIdentifiers != snapshot.sectionIdentifiers
        guard structureChanged || !redrawn.isEmpty || !renamed.isEmpty else { return }
        snapshot.reloadSections(renamed.map(\.id))
        snapshot.reconfigureItems(redrawn)
        source.apply(snapshot, animatingDifferences: structureChanged && view.window != nil && !UIAccessibility.isReduceMotionEnabled)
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
}

/// A form in SwiftUI's stack.
struct LedgerUIFormPage: View {
    var style = LedgerUIFormStyle()
    var refresh: (() async -> Void)?
    let sections: [LedgerUIFormSection]
    var host: (String) -> AnyView = { _ in AnyView(EmptyView()) }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        LedgerUIListPage(make: { [style] in LedgerUIFormController(style: style) }, update: { controller in
            controller.host = host
            if (controller.onRefresh == nil) != (refresh == nil) || refresh != nil { controller.onRefresh = refresh }
            controller.show(sections, typeSize: dynamicTypeSize)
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
    private var line: UIStackView!
    private var sides: [NSLayoutConstraint] = []
    private var least: NSLayoutConstraint!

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
        line = LedgerUI.stack([icon, words, end, chevron, updown, toggle], axis: .horizontal, spacing: 12, alignment: .center)
        for view in [title, words] {
            view.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            view.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        }
        value.setContentHuggingPriority(.defaultHigh, for: .horizontal)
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
        NSLayoutConstraint.activate(sides + [
            body.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            body.topAnchor.constraint(equalTo: contentView.topAnchor),
            foot, least, shrink, narrow,
            line.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            line.topAnchor.constraint(greaterThanOrEqualTo: body.topAnchor),
            menu.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            menu.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            menu.topAnchor.constraint(equalTo: body.topAnchor),
            menu.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            icon.widthAnchor.constraint(equalToConstant: 26),
            icon.heightAnchor.constraint(equalToConstant: 26),
            // The hairline starts at the titles.
            separatorLayoutGuide.leadingAnchor.constraint(equalTo: words.leadingAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func fill(_ row: LedgerUIFormRow, side: CGFloat, least: CGFloat, form: LedgerUIFormController) {
        self.least.constant = least
        for constraint in sides { constraint.constant = side }
        icon.isHidden = row.icon == nil
        icon.image = row.icon.flatMap { LedgerAgentRowType.symbol($0, size: 17) }
        icon.tintColor = .ledgerThemed(row.token == .ink ? .secondary : row.token)
        LedgerUI.set(title, row.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(row.token))
        detail.isHidden = row.detail == nil
        LedgerUI.set(detail, row.detail ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        value.isHidden = row.value == nil
        LedgerUI.set(value, row.value ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        // Its text came with an alignment of its own.
        value.textAlignment = .right

        chevron.isHidden = row.end != .chevron
        updown.isHidden = true
        toggle.isHidden = true
        commit.isHidden = true
        menu.isHidden = true
        menu.menu = nil
        let id = row.id
        switch row.end {
        case .none, .chevron: break
        case let .toggle(on):
            toggle.isHidden = false
            toggle.isEnabled = row.enabled
            toggle.set(on, animated: window != nil)
            toggle.onChange = { [weak form, weak toggle] on in
                form?.row(id)?.set?.run(on)
                // A page may refuse the change; the row then says so.
                DispatchQueue.main.async {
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
        line.setCustomSpacing(toggle.isHidden ? 32 : 8, after: words)
        line.alpha = row.enabled || !toggle.isHidden ? 1 : 0.5

        body.accessibilityIdentifier = row.id
        body.commit = commit
        body.shown = [title, detail, value].filter { !$0.isHidden }
        body.accessibilityLabel = LedgerUI.spoken([row.title, row.detail ?? "", row.value ?? ""])
        switch row.end {
        case let .toggle(on):
            // What a `UISwitch` is to VoiceOver and to the tests.
            body.accessibilityTraits = LedgerUISwitch.traits
            body.accessibilityValue = on ? "1" : "0"
            body.activate = { [weak self] in self?.toggle.flip() }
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

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        var ground = Self.ground
        if state.isHighlighted || state.isSelected { ground.backgroundColor = LedgerUIPalette.well }
        backgroundConfiguration = ground
    }
}

/// The one element a row is.
@MainActor
private final class LedgerUIFormRowBody: UIView {
    var activate: (() -> Void)?
    var shown: [UIView] = []
    weak var commit: UIView?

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
        get { shown + [commit].compactMap { $0 }.filter { !$0.isHidden } }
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
    private var least: NSLayoutConstraint!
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
        shrink.priority = .init(1)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            label.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
            least, shrink,
        ])
        pins = LedgerUIPins(box, in: contentView)
        backgroundConfiguration = .clear()
    }

    required init?(coder: NSCoder) { nil }

    func fill(_ text: String, header: Bool, style: LedgerUIFormStyle) {
        least.constant = style.leastCaption
        LedgerUI.set(label, text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        label.accessibilityTraits = header ? .header : .staticText
        pins.set(NSDirectionalEdgeInsets(top: 0, leading: style.side, bottom: 0, trailing: style.side),
                 top: header ? 0 : style.footerGap, bottom: header ? style.headerGap : 0)
    }
}
#endif
