#if os(iOS)
import SwiftUI
import UIKit

// Pages of cards in UIKit: `LedgerCardLabel`, `LedgerCard`, `LedgerCardRow`,
// `LedgerCardField` and `LedgerCardSegments`, told as values. A part keeps its
// view while it stays on the page, so a field being written in, or an open
// calendar, is not taken away when something else changes.

/// A form row on a card: its name, and the control at the end.
struct LedgerUICardField: Equatable {
    enum Control: Equatable {
        /// A field to write in, and what follows it, such as a currency.
        case text(String, placeholder: String, kind: LedgerUIFormField.Kind, suffix: String? = nil)
        case date(Date)
        case time(Date)
        case stepper(Int, ClosedRange<Int>)
        case toggle(Bool)
        /// A value that opens a page to choose it; grey until one is chosen.
        case open(String, chosen: Bool)
        case value(String)
    }

    /// What tests find the control by.
    var id: String
    var title: String
    var control: Control
    var enabled = true
    /// Without a hairline over it, a little lower, and on one line at every text size.
    var bare = false
    /// The first day a date can be.
    var earliest: Date?
    /// What a value is written in.
    var token = LedgerThemeToken.meta
    /// An amount in large figures that takes the keyboard as it comes, on a
    /// page whose main button stands over the keyboard.
    var grand = false
    /// The app's own switch rather than the system's, whose white knob is
    /// lost on the light fill of dark mode.
    var own = false
    /// 完成 stands over its keyboard.
    var bar = true
    /// Before an amount that is as wide as what is written, such as a currency.
    var unit: String?
    var write: LedgerUIFormAction<String>?
    var pick: LedgerUIFormAction<Date>?
    var step: LedgerUIFormAction<Int>?
    var set: LedgerUIFormAction<Bool>?
    var tap: LedgerUIFormAction<Void>?
}

/// A row that says something, and may open it.
struct LedgerUICardEntry: Equatable {
    /// A symbol that ends the row, such as a tick.
    struct Mark: Equatable {
        var symbol: String
        var size: CGFloat
        var strong = false
        var token = LedgerThemeToken.ink
    }

    var id: String
    var symbol: String?
    var title: String
    var detail: String?
    var dimmed = false
    /// At the end of the row, and how VoiceOver says it.
    var value: String?
    var spokenValue: String?
    var token = LedgerThemeToken.ink
    /// The value in the weight of a title.
    var strong = true
    var chevron = false
    var mark: Mark?
    var selected = false
    /// Between the value and what follows it.
    var spacing: CGFloat = 12
    var enabled = true
    /// The row ends in the app's switch, which alone takes the touches.
    var on: Bool?
    var set: LedgerUIFormAction<Bool>?
    var tap: LedgerUIFormAction<Void>?
    /// The row opens a menu of these instead.
    var menu: [String] = []
    /// Before each of them, and the one with the tick.
    var menuSymbols: [String] = []
    var chosen: Int?
    /// The value is written small.
    var small = false
    /// The value goes under the title at the accessibility sizes.
    var stacked = false
    var choose: LedgerUIFormAction<Int>?
}

/// A full-width choice.
struct LedgerUICardChoice: Equatable {
    var id: String
    var titles: [String]
    /// What tests find each choice by.
    var identifiers: [String]
    var chosen: Int
    var padding: CGFloat = 12
    var choose: LedgerUIFormAction<Int>
}

enum LedgerUICardItem: Equatable {
    case field(LedgerUICardField)
    case entry(LedgerUICardEntry)
    case choice(LedgerUICardChoice)
    /// A quiet red or grey line that does something.
    case link(id: String, title: String, token: LedgerThemeToken, tap: LedgerUIFormAction<Void>)

    var id: String {
        switch self {
        case let .field(field): field.id
        case let .entry(entry): entry.id
        case let .choice(choice): choice.id
        case let .link(id, _, _, _): id
        }
    }
}

enum LedgerUICardPart: Equatable {
    case label(String, trailing: String? = nil, identifier: String? = nil)
    /// `gap` over the card, `inset` over and under its rows, `spacing` between them.
    case card(id: String, [LedgerUICardItem], gap: CGFloat = 0, inset: CGFloat = 0, spacing: CGFloat = 0)
    /// Words under a card.
    case note(id: String, String)
    /// The page's main button.
    case primary(id: String, title: String, busy: Bool = false, enabled: Bool = true, gap: CGFloat = 12, tap: LedgerUIFormAction<Void>)
    /// Words in the middle that are a button.
    case plain(id: String, title: String, token: LedgerThemeToken = .ink, enabled: Bool = true, gap: CGFloat = 8, tap: LedgerUIFormAction<Void>)
    /// A small filled capsule in the middle.
    case capsule(id: String, title: String, gap: CGFloat = 4, tap: LedgerUIFormAction<Void>)
    /// Something of its own, which keeps its view while it stays on the page.
    case content(id: String, any LedgerUIFormContent, gap: CGFloat = 0)
    /// A view of SwiftUI's; it is made again when `key` changes.
    case hosted(id: String, key: String = "", gap: CGFloat = 0)

    var id: String {
        switch self {
        case let .label(text, _, identifier): "label-" + (identifier ?? text)
        case let .card(id, _, _, _, _), let .note(id, _), let .primary(id, _, _, _, _, _), let .plain(id, _, _, _, _, _),
             let .capsule(id, _, _, _), let .content(id, _, _), let .hosted(id, _, _): id
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.label(text, trailing, id), .label(otherText, otherTrailing, otherID)):
            text == otherText && trailing == otherTrailing && id == otherID
        case let (.card(id, items, gap, inset, spacing), .card(otherID, otherItems, otherGap, otherInset, otherSpacing)):
            id == otherID && items == otherItems && gap == otherGap && inset == otherInset && spacing == otherSpacing
        case let (.note(id, text), .note(otherID, otherText)): id == otherID && text == otherText
        case let (.primary(id, title, busy, enabled, gap, _), .primary(otherID, otherTitle, otherBusy, otherEnabled, otherGap, _)):
            id == otherID && title == otherTitle && busy == otherBusy && enabled == otherEnabled && gap == otherGap
        case let (.plain(id, title, token, enabled, gap, _), .plain(otherID, otherTitle, otherToken, otherEnabled, otherGap, _)):
            id == otherID && title == otherTitle && token == otherToken && enabled == otherEnabled && gap == otherGap
        case let (.capsule(id, title, gap, _), .capsule(otherID, otherTitle, otherGap, _)):
            id == otherID && title == otherTitle && gap == otherGap
        case let (.content(id, content, gap), .content(otherID, other, otherGap)): id == otherID && gap == otherGap && content.same(as: other)
        case let (.hosted(id, key, gap), .hosted(otherID, otherKey, otherGap)): id == otherID && key == otherKey && gap == otherGap
        default: false
        }
    }

    /// From the part before; the first part starts at the page's top.
    fileprivate var gap: CGFloat {
        switch self {
        case .label: 0
        case let .card(_, _, gap, _, _): gap
        case .note: 8
        case let .primary(_, _, _, _, gap, _), let .plain(_, _, _, _, gap, _), let .capsule(_, _, gap, _),
             let .content(_, _, gap), let .hosted(_, _, gap): gap
        }
    }
}

/// The page's main button on a band of its own, over the keyboard.
struct LedgerUICardDock: Equatable {
    var id: String
    var title: String
    var enabled = true
    var busy = false
    /// The page's main button as a card's, which the keyboard covers: its
    /// 完成 stands there. Else a capsule that rides on the keyboard.
    var covered = false
    /// The main button as a card's, which rides on the keyboard.
    var rides = false
    /// The capsule keeps its colours and fades while it is off.
    var fades = false
    var tap: LedgerUIFormAction<Void>
}

@MainActor
final class LedgerUICardFormController: LedgerUIColumnController, LedgerUIKitSideInsets {
    var swiftUISides = LedgerUIListInsets() { didSet { if swiftUISides != oldValue { fitSides() } } }
    var host: (String) -> AnyView = { _ in AnyView(EmptyView()) }
    /// Reads the page again; one without it does not pull.
    var onRefresh: (() async -> Void)? {
        didSet { if (onRefresh == nil) != (scroll.refreshControl == nil) { scroll.refreshControl = onRefresh == nil ? nil : pull } }
    }
    private lazy var pull: UIRefreshControl = {
        let pull = UIRefreshControl()
        pull.addAction(UIAction { [weak self, weak pull] _ in
            Task { @MainActor in
                await self?.onRefresh?()
                pull?.endRefreshing()
            }
        }, for: .valueChanged)
        return pull
    }()
    private let identifier: String?
    private let clear: Bool
    private var parts: [LedgerUICardPart] = []
    private var views: [String: (part: LedgerUICardPart, view: UIView)] = [:]
    private var typeSize: DynamicTypeSize?
    private var pageHeight: CGFloat = 0
    private var dock: (part: LedgerUICardDock, button: LedgerUICardButton)?
    private let band: UIView?
    private var revealed: String?
    private var contentHeight: CGFloat = 0
    /// A page measured for its sheet does not bounce while it fits.
    var measured: ((CGFloat) -> Void)? { didSet { scroll.alwaysBounceVertical = measured == nil } }
    /// From the keyboard's top to the page's foot.
    private let covered = UIView()
    private var keyboard: CGFloat = 0
    private var room: CGFloat = 0

    init(identifier: String? = nil, margin: CGFloat = 16, top: CGFloat = 0, bottom: CGFloat = 24, docked: Bool = false, clear: Bool = false) {
        self.identifier = identifier
        self.clear = clear
        band = docked ? UIView() : nil
        super.init(margin: margin, top: top, bottom: bottom)
    }

    required init?(coder: NSCoder) { nil }

    override func build() {
        scroll.accessibilityIdentifier = identifier
        view.tintColor = .ledgerThemed(.fill)
        if clear { view.backgroundColor = .clear }
        covered.isHidden = true
        covered.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(covered)
        NSLayoutConstraint.activate([
            covered.topAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            covered.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            covered.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            covered.widthAnchor.constraint(equalToConstant: 0),
        ])
    }

    override var footAnchor: NSLayoutYAxisAnchor {
        guard let band else { return view.bottomAnchor }
        if band.superview == nil {
            band.backgroundColor = .ledgerThemed(.page)
            band.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(band)
            // Nothing at all until it has its button.
            let none = band.heightAnchor.constraint(equalToConstant: 0)
            none.priority = .init(1)
            NSLayoutConstraint.activate([
                none,
                band.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                band.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                band.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }
        return band.topAnchor
    }

    func show(dock next: LedgerUICardDock?) {
        loadViewIfNeeded()
        guard let band else { return }
        guard let next else {
            dock?.button.removeFromSuperview()
            dock = nil
            return
        }
        if let dock, dock.part == next {
            dock.button.tap = next.tap
            return
        }
        dock?.button.removeFromSuperview()
        let plain = next.covered || next.rides
        let button = plain
            ? LedgerUICardButton(id: next.id, title: next.title, busy: next.busy, enabled: next.enabled, tap: next.tap)
            : LedgerUICardButton(id: next.id, wide: next.title, busy: next.busy, enabled: next.enabled, fades: next.fades, tap: next.tap)
        if plain, !next.enabled {
            button.alpha *= 0.4
            // Its words fade over its ground, as SwiftUI's do.
            button.layer.allowsGroupOpacity = false
        }
        let space: CGFloat = plain || next.fades ? LedgerSpace.small : 12
        button.translatesAutoresizingMaskIntoConstraints = false
        band.addSubview(button)
        let rest = button.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -space)
        rest.priority = .defaultHigh
        // No taller than its words need: the page above has no height of its own.
        let least = button.heightAnchor.constraint(equalToConstant: 0)
        least.priority = .defaultLow
        NSLayoutConstraint.activate([
            least,
            button.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            button.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            button.topAnchor.constraint(equalTo: band.topAnchor, constant: space),
            button.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -space),
            rest,
        ])
        if !next.covered { button.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -space).isActive = true }
        dock = (next, button)
    }

    /// Brings a part to the page's top, once each time it is asked for.
    func reveal(_ id: String?) {
        defer { revealed = id }
        guard let id, id != revealed else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let part = views[id]?.view, part.window != nil else { return }
            view.layoutIfNeeded()
            let inset = scroll.adjustedContentInset
            let most = max(-inset.top, scroll.contentSize.height + inset.bottom - scroll.bounds.height)
            scroll.setContentOffset(CGPoint(x: 0, y: min(most, part.convert(part.bounds, to: scroll).minY - inset.top)), animated: true)
        }
    }

    /// Room under the page's end, such as for a toast over it.
    func leave(_ room: CGFloat) {
        loadViewIfNeeded()
        self.room = room
        clearFoot()
    }

    private func clearFoot() {
        if scroll.contentInset.bottom != room + keyboard { scroll.contentInset.bottom = room + keyboard }
        if scroll.verticalScrollIndicatorInsets.bottom != keyboard { scroll.verticalScrollIndicatorInsets.bottom = keyboard }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fitSides()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The page runs on behind the keyboard, and scrolls clear of it; with
        // a band at its foot it ends there, over the keyboard or behind it.
        let inset = if let band {
            dock?.part.covered == true ? max(0, covered.frame.height - band.frame.height) : 0
        } else {
            max(0, covered.frame.height - view.safeAreaInsets.bottom)
        }
        // Not through the keyboard's glass either.
        if dock?.part.covered == true { band?.isHidden = inset > 0.5 }
        if abs(inset - keyboard) > 0.5 {
            keyboard = inset
            clearFoot()
        }
        let content = scroll.contentSize.height
        if measured != nil, content > 0, abs(content - contentHeight) > 0.5 {
            contentHeight = content
            // Not while SwiftUI is still updating.
            DispatchQueue.main.async { [weak self] in self?.measured?(content) }
        }
        // The keyboard came up: the field being written in stays in sight.
        let height = scroll.bounds.height - keyboard
        defer { pageHeight = height }
        guard height < pageHeight, let row = views.values.lazy.compactMap({ kept -> UIView? in
            (kept.view as? any LedgerUIFormWriting)?.writing ?? (kept.view as? LedgerUICardView)?.writing
        }).first else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, row.window != nil else { return }
            // Not past the page's top, for a field right under it.
            var place = row.convert(row.bounds, to: scroll).insetBy(dx: 0, dy: -8)
            if place.minY < 0 { place = CGRect(x: place.minX, y: 0, width: place.width, height: place.maxY) }
            scroll.scrollRectToVisible(place, animated: true)
        }
    }

    func show(_ next: [LedgerUICardPart], typeSize: DynamicTypeSize) {
        loadViewIfNeeded()
        if typeSize != self.typeSize {
            // Every font changes with the text's size.
            views = [:]
            self.typeSize = typeSize
        }
        let large = typeSize.isAccessibilitySize
        var kept: [String: (part: LedgerUICardPart, view: UIView)] = [:]
        var order: [UIView] = []
        for part in next where kept[part.id] == nil {
            let view: UIView
            if case let .content(_, content, _) = part, let old = views[part.id]?.view as? any UIView & UIContentView, old.supports(content) {
                old.configuration = content
                view = old
            } else if let old = views[part.id], old.part == part {
                view = old.view
                // It looks the same, but may do something else now.
                (view as? LedgerUICardView)?.fill(part.items, large: large)
                (view as? LedgerUICardButton)?.tap = part.tap
            } else if let card = views[part.id]?.view as? LedgerUICardView, case let .card(_, items, _, inset, spacing) = part {
                card.space(inset: inset, spacing: spacing)
                card.fill(items, large: large)
                view = card
            } else {
                view = make(part, large: large)
            }
            kept[part.id] = (part, view)
            order.append(view)
        }
        views = kept
        parts = next
        if column.arrangedSubviews != order {
            for old in column.arrangedSubviews where !order.contains(old) { old.removeFromSuperview() }
            for (index, view) in order.enumerated() where !column.arrangedSubviews.indices.contains(index) || column.arrangedSubviews[index] !== view {
                column.insertArrangedSubview(view, at: index)
            }
        }
        for (index, part) in next.enumerated() where index > 0 && order.indices.contains(index) { column.setCustomSpacing(part.gap, after: order[index - 1]) }
    }

    private func make(_ part: LedgerUICardPart, large: Bool) -> UIView {
        switch part {
        case let .label(text, trailing, identifier):
            let label = LedgerUIListLabel(text, trailing: trailing)
            label.accessibilityIdentifier = identifier
            return label
        case let .card(_, items, _, inset, spacing):
            let card = LedgerUICardView()
            card.space(inset: inset, spacing: spacing)
            card.fill(items, large: large)
            return card
        case let .note(id, text):
            let label = LedgerUI.note(text)
            label.accessibilityIdentifier = id
            return LedgerUI.padded(label, UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16))
        case let .primary(id, title, busy, enabled, _, tap):
            return LedgerUICardButton(id: id, title: title, busy: busy, enabled: enabled, tap: tap)
        case let .plain(id, title, token, enabled, _, tap):
            return LedgerUICardButton(id: id, title: title, plain: token, enabled: enabled, tap: tap)
        case let .capsule(id, title, _, tap):
            return LedgerUICardButton(id: id, capsule: title, tap: tap)
        case let .content(_, content, _):
            return content.makeContentView()
        case let .hosted(id, _, _):
            let view = UIHostingConfiguration { host(id) }.margins(.all, 0).makeContentView()
            view.backgroundColor = .clear
            return view
        }
    }
}

private extension LedgerUICardPart {
    var items: [LedgerUICardItem] {
        if case let .card(_, items, _, _, _) = self { return items }
        return []
    }

    var tap: LedgerUIFormAction<Void>? {
        switch self {
        case let .primary(_, _, _, _, _, tap), let .plain(_, _, _, _, _, tap), let .capsule(_, _, _, tap): tap
        default: nil
        }
    }
}

/// A page of cards in SwiftUI's stack.
struct LedgerUICardFormPage: View {
    var identifier: String?
    var margin: CGFloat = 16
    var top: CGFloat = 0
    var bottom: CGFloat = 24
    /// The page's column is no wider than this.
    var widest: CGFloat?
    /// The sheet's own ground shows through.
    var clear = false
    let parts: [LedgerUICardPart]
    var dock: LedgerUICardDock?
    /// The page has a dock, though maybe not from the start.
    var docks = false
    /// The part to bring to the top, and room under the page's end.
    var reveal: String?
    var room: CGFloat = 0
    /// Told the height of the page's content, for a sheet no taller than it.
    var measured: ((CGFloat) -> Void)?
    var refresh: (() async -> Void)?
    var host: (String) -> AnyView = { _ in AnyView(EmptyView()) }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        LedgerUIKitPage(make: { [identifier, margin, top, bottom, clear, docked = docks || dock != nil] in
            LedgerUICardFormController(identifier: identifier, margin: margin, top: top, bottom: bottom, docked: docked, clear: clear)
        }, update: { controller in
            controller.host = host
            controller.widest = widest
            controller.show(parts, typeSize: dynamicTypeSize)
            controller.show(dock: dock)
            controller.leave(room)
            controller.reveal(reveal)
            controller.measured = measured
            controller.onRefresh = refresh
        })
        .background((clear ? Color.clear : BalancedPalette.page).ignoresSafeArea())
        .tint(BalancedPalette.fill)
    }
}

extension LedgerUI {
    /// What is written in a field, or its placeholder, and the caret after it.
    static func width(of field: UITextField) -> CGFloat {
        let text = field.text.flatMap { $0.isEmpty ? nil : $0 } ?? field.placeholder ?? ""
        return ceil((text as NSString).size(withAttributes: [.font: field.font ?? font(LedgerType.body)]).width) + 3
    }

    /// Ends whatever is being written, wherever the caret is.
    static func endEditing() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// 完成 over the keyboard, which a number pad has no key for.
    static func keyboardBar(for field: UITextField) -> UIToolbar {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        bar.items = [
            UIBarButtonItem(systemItem: .flexibleSpace),
            UIBarButtonItem(title: String(localized: "完成"), primaryAction: UIAction(title: String(localized: "完成")) { [weak field] _ in
                field?.resignFirstResponder()
            }),
        ]
        bar.sizeToFit()
        return bar
    }
}

// MARK: - The card

/// A card among the contents of a list (`LedgerUIFormStyle.page`), which has
/// no parts of its own.
struct LedgerUICardRows: LedgerUIFormContent, LedgerUIInsetContent {
    var items: [LedgerUICardItem]
    var insets = NSDirectionalEdgeInsets.zero
    var large: Bool

    func makeContentView() -> any UIView & UIContentView { RowsView(self) }

    private final class RowsView: LedgerUIInsetContentView<LedgerUICardRows> {
        private let card = LedgerUICardView()

        override func build() { pin(card, content.insets) }
        override func fill() { card.fill(content.items, large: content.large) }
        // It looks the same, but may do something else now.
        override func rebind() { fill() }
    }
}

@MainActor
private final class LedgerUICardView: LedgerAgentCardSurface {
    private let rows = UIStackView()
    private var pins: [NSLayoutConstraint] = []
    private var shown: [String: (item: LedgerUICardItem, view: UIView)] = [:]

    init() {
        super.init()
        clipsToBounds = true
        rows.axis = .vertical
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        pins = [
            rows.topAnchor.constraint(equalTo: topAnchor),
            bottomAnchor.constraint(equalTo: rows.bottomAnchor),
        ]
        NSLayoutConstraint.activate(pins + [
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    var writing: UIView? {
        shown.values.lazy.compactMap { $0.view as? LedgerUICardFieldRow }.first { $0.isWriting }
    }

    func space(inset: CGFloat, spacing: CGFloat) {
        for pin in pins { pin.constant = inset }
        rows.spacing = spacing
    }

    func fill(_ items: [LedgerUICardItem], large: Bool) {
        var kept: [String: (item: LedgerUICardItem, view: UIView)] = [:]
        var order: [UIView] = []
        for item in items where kept[item.id] == nil {
            let view: UIView
            if case let .field(field) = item, let row = shown[item.id]?.view as? LedgerUICardFieldRow, row.takes(field) {
                row.fill(field)
                view = row
            } else if let old = shown[item.id], old.item == item, let row = old.view as? LedgerUICardItemView {
                row.item = item
                view = row
            } else if let row = shown[item.id]?.view as? LedgerUICardItemView, row.turns(to: item) {
                view = row
            } else if case let .choice(choice) = item, let row = shown[item.id]?.view as? LedgerUICardChoiceRow {
                row.fill(choice)
                view = row
            } else {
                view = make(item, large: large)
            }
            kept[item.id] = (item, view)
            order.append(view)
        }
        shown = kept
        guard rows.arrangedSubviews != order else { return }
        for old in rows.arrangedSubviews where !order.contains(old) { old.removeFromSuperview() }
        for (index, view) in order.enumerated() where !rows.arrangedSubviews.indices.contains(index) || rows.arrangedSubviews[index] !== view {
            rows.insertArrangedSubview(view, at: index)
        }
    }

    private func make(_ item: LedgerUICardItem, large: Bool) -> UIView {
        switch item {
        case let .field(field): LedgerUICardFieldRow(field, large: large)
        case let .choice(choice): LedgerUICardChoiceRow(choice)
        case .entry, .link: LedgerUICardItemView(item, large: large)
        }
    }
}

/// A row drawn once for what it says; only what it does can change.
@MainActor
private final class LedgerUICardItemView: UIView {
    var item: LedgerUICardItem
    private var knob: LedgerUISwitch?

    init(_ item: LedgerUICardItem, large: Bool) {
        self.item = item
        super.init(frame: .zero)
        let content: UIView
        switch item {
        case let .entry(entry): content = row(entry, large: large)
        case let .link(id, title, token, _): content = link(id, title, token)
        case .field, .choice: content = UIView()
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// Whether `next` is the same row with its switch, or how dim it is, changed.
    func turns(to next: LedgerUICardItem) -> Bool {
        guard case var .entry(old) = item, case let .entry(new) = next, let knob, let on = new.on else { return false }
        (old.on, old.dimmed) = (new.on, new.dimmed)
        guard old == new else { return false }
        item = next
        knob.set(on, animated: window != nil)
        knob.accessibilityValue = on ? "1" : "0"
        (subviews.first as? LedgerUIListCardRow)?.dim(new.dimmed)
        return true
    }

    private func makeKnob(_ entry: LedgerUICardEntry, _ on: Bool) -> UIView {
        let knob = LedgerUISwitch()
        knob.set(on, animated: false)
        knob.isEnabled = entry.enabled
        knob.isAccessibilityElement = true
        knob.accessibilityTraits = entry.enabled ? LedgerUISwitch.traits : [LedgerUISwitch.traits, .notEnabled]
        knob.accessibilityIdentifier = entry.id
        knob.accessibilityLabel = entry.title
        knob.accessibilityValue = on ? "1" : "0"
        knob.onChange = { [weak self] on in
            guard let self, case let .entry(entry) = item else { return }
            entry.set?.run(on)
        }
        self.knob = knob
        return knob
    }

    private func run() {
        switch item {
        case let .entry(entry): entry.tap?.run(())
        case let .link(_, _, _, tap): tap.run(())
        case .field, .choice: break
        }
    }

    private func row(_ entry: LedgerUICardEntry, large: Bool) -> UIView {
        let value = entry.value.map { text in
            let label = LedgerUI.label(text, font: LedgerUI.font(entry.small ? LedgerType.note : LedgerType.body, entry.strong ? .medium : .regular).ledgerMonospacedDigits,
                                       color: .ledgerThemed(entry.token), lines: 1)
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.7
            label.accessibilityLabel = entry.spokenValue ?? text
            label.setContentHuggingPriority(.required, for: .horizontal)
            return label
        }
        let mark = entry.mark.map { LedgerUI.symbol($0.symbol, size: $0.size, weight: $0.strong ? .semibold : .regular, color: .ledgerThemed($0.token)) }
        let ends: [UIView] = [value as UIView?, mark, entry.on.map { makeKnob(entry, $0) }, entry.chevron ? LedgerUI.chevron() : nil].compactMap { $0 }
        let trailing = ends.count > 1 ? LedgerUI.stack(ends, axis: .horizontal, spacing: entry.spacing, alignment: .center) : ends.first
        let row = LedgerUIListCardRow(symbol: entry.symbol, title: entry.title, detail: entry.detail, large: large, stacked: entry.stacked, dimmed: entry.dimmed,
                                      trailing: trailing, onTap: entry.tap == nil && entry.menu.isEmpty ? nil : { [weak self] in self?.run() })
        if !entry.menu.isEmpty {
            choices(entry, over: row)
            return row
        }
        // Its words and its switch are read one by one.
        if entry.on != nil { return row }
        guard entry.tap != nil else {
            row.isAccessibilityElement = true
            row.accessibilityTraits = .staticText
            row.accessibilityIdentifier = entry.id
            row.accessibilityLabel = LedgerUI.spoken([entry.title, entry.detail ?? "", entry.spokenValue ?? entry.value ?? ""])
            return row
        }
        row.press.isEnabled = entry.enabled
        row.press.accessibilityIdentifier = entry.id
        row.press.accessibilityTraits = entry.enabled ? .button : [.button, .notEnabled]
        if entry.selected { row.press.accessibilityTraits.insert(.selected) }
        row.press.accessibilityLabel = LedgerUI.spoken([entry.title, entry.detail ?? "", entry.spokenValue ?? entry.value ?? ""])
        return row
    }

    /// The menu takes the row's touches; the row under it is only drawn.
    private func choices(_ entry: LedgerUICardEntry, over row: LedgerUIListCardRow) {
        row.press.isUserInteractionEnabled = false
        row.press.isAccessibilityElement = false
        let button = UIButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(options: entry.chosen == nil ? [] : .singleSelection, children: entry.menu.enumerated().map { index, title in
            let image = entry.menuSymbols.indices.contains(index) ? UIImage(systemName: entry.menuSymbols[index], withConfiguration: UIImage.SymbolConfiguration.preferringMonochrome()) : nil
            return UIAction(title: title, image: image, state: index == entry.chosen ? .on : .off) { [weak self] _ in
                guard let self, case let .entry(entry) = item else { return }
                entry.choose?.run(index)
            }
        })
        button.isEnabled = entry.enabled
        button.accessibilityIdentifier = entry.id
        button.accessibilityLabel = LedgerUI.spoken([entry.title, entry.detail ?? ""])
        button.accessibilityValue = entry.spokenValue ?? entry.value
        button.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            button.topAnchor.constraint(equalTo: row.topAnchor),
            button.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ])
    }

    private func link(_ id: String, _ title: String, _ token: LedgerThemeToken) -> UIView {
        let button = LedgerUIPressable()
        button.pressedFill = .clear
        button.hold(LedgerUI.label(title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(token)),
                    insets: UIEdgeInsets(top: 0, left: LedgerSpace.card, bottom: 0, right: LedgerSpace.card))
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.accessibilityIdentifier = id
        button.accessibilityLabel = title
        button.onTap = { [weak self] in self?.run() }
        return button
    }
}

@MainActor
private final class LedgerUICardChoiceRow: UIView {
    private var choice: LedgerUICardChoice
    private var segments: LedgerUISegments<Int>!

    init(_ choice: LedgerUICardChoice) {
        self.choice = choice
        super.init(frame: .zero)
        segments = LedgerUISegments(marked: true, title: { [weak self] index in self?.choice.titles[index] ?? "" },
                                    identifier: { choice.identifiers.indices.contains($0) ? choice.identifiers[$0] : nil })
        segments.onSelect = { [weak self] index in self?.choice.choose.run(index) }
        segments.translatesAutoresizingMaskIntoConstraints = false
        addSubview(segments)
        NSLayoutConstraint.activate([
            segments.leadingAnchor.constraint(equalTo: leadingAnchor, constant: choice.padding),
            segments.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -choice.padding),
            segments.topAnchor.constraint(equalTo: topAnchor, constant: choice.padding),
            segments.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -choice.padding),
        ])
        fill(choice)
    }

    required init?(coder: NSCoder) { nil }

    func fill(_ choice: LedgerUICardChoice) {
        self.choice = choice
        segments.set(options: Array(choice.titles.indices), selection: choice.chosen)
    }
}

// MARK: - A form row

@MainActor
private final class LedgerUICardFieldRow: UIView, UITextFieldDelegate {
    private var field: LedgerUICardField
    private let title = UILabel()
    private let controls = UIStackView()
    /// The row that opens a page takes the tap whole.
    private let press = LedgerUIPressable()
    private let input = UITextField()
    private let suffix = UILabel()
    private let unit = UILabel()
    private var wide: NSLayoutConstraint?
    private let picker = UIDatePicker()
    private let stepper = UIStepper()
    private let toggle = UISwitch()
    private let knob = LedgerUISwitch()
    private let value = UILabel()
    private var began = false

    var isWriting: Bool { input.isFirstResponder }

    init(_ field: LedgerUICardField, large: Bool) {
        self.field = field
        super.init(frame: .zero)
        LedgerUI.set(title, field.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
        title.numberOfLines = 0
        title.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        controls.spacing = 6
        controls.alignment = .center
        build()
        let line: UIStackView
        if large, !field.bare {
            line = LedgerUI.stack([title, LedgerUI.stack([LedgerUI.spacer(), controls], axis: .horizontal, spacing: 0, alignment: .center)], spacing: 4)
        } else {
            title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            line = LedgerUI.stack([title, LedgerUI.spacer(), controls], axis: .horizontal, spacing: 0, alignment: .center)
            line.setCustomSpacing(12, after: title)
        }
        let opens = if case .open = field.control { true } else { false }
        press.radius = 0
        for view in [press, line] as [UIView] { view.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(press)
        press.isUserInteractionEnabled = opens
        press.isAccessibilityElement = opens
        press.onTap = { [weak self] in self?.field.tap?.run(()) }
        let box: UIView = opens ? press : self
        line.isUserInteractionEnabled = !opens
        box.addSubview(line)
        if !field.bare {
            let rule = UIView()
            rule.backgroundColor = .ledgerThemed(.rule)
            rule.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(rule)
            NSLayoutConstraint.activate([
                rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LedgerSpace.card),
                rule.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LedgerSpace.card),
                rule.topAnchor.constraint(equalTo: topAnchor, constant: -0.5),
                rule.heightAnchor.constraint(equalToConstant: 0.5),
            ])
        }
        NSLayoutConstraint.activate([
            press.leadingAnchor.constraint(equalTo: leadingAnchor),
            press.trailingAnchor.constraint(equalTo: trailingAnchor),
            press.topAnchor.constraint(equalTo: topAnchor),
            press.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LedgerSpace.card),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LedgerSpace.card),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: field.bare ? 0 : 6),
            heightAnchor.constraint(greaterThanOrEqualToConstant: field.bare ? 44 : 48),
        ])
        fill(field)
    }

    required init?(coder: NSCoder) { nil }

    /// Whether the row's own control can show `next`.
    func takes(_ next: LedgerUICardField) -> Bool {
        guard next.title == field.title || !isWriting, next.bare == field.bare,
              next.grand == field.grand, (next.unit == nil) == (field.unit == nil), next.own == field.own else { return false }
        return switch (field.control, next.control) {
        case let (.text(_, _, old, _), .text(_, _, new, _)): old == new
        case (.date, .date), (.time, .time), (.stepper, .stepper), (.toggle, .toggle), (.open, .open), (.value, .value): true
        default: false
        }
    }

    private func build() {
        for view in [input, picker, stepper, toggle] as [UIView] { view.accessibilityIdentifier = field.id }
        switch field.control {
        case let .text(_, _, kind, _):
            input.delegate = self
            input.textAlignment = .right
            input.textColor = .ledgerThemed(.ink)
            input.font = field.grand ? LedgerUI.font(LedgerType.title, .medium).ledgerMonospacedDigits
                : kind == .amount ? LedgerUI.font(LedgerType.body).ledgerMonospacedDigits : LedgerUI.font(LedgerType.body)
            if field.bar, !field.grand, field.unit == nil { input.inputAccessoryView = LedgerUI.keyboardBar(for: input) }
            input.setContentHuggingPriority(.defaultLow - 2, for: .horizontal)
            input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            kind.dress(input)
            input.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                measure()
                field.write?.run(input.text ?? "")
            }, for: .editingChanged)
            suffix.setContentHuggingPriority(.required, for: .horizontal)
            suffix.setContentCompressionResistancePriority(.required, for: .horizontal)
            if field.unit != nil { controls.addArrangedSubview(unit) }
            controls.addArrangedSubview(input)
            controls.addArrangedSubview(suffix)
            // The field takes what the title leaves, unless it follows a unit.
            let wide = input.widthAnchor.constraint(equalToConstant: 2000)
            wide.priority = field.unit == nil ? .defaultLow - 1 : .defaultHigh - 1
            wide.isActive = true
            self.wide = wide
        case .date, .time:
            if case .time = field.control { picker.datePickerMode = .time } else { picker.datePickerMode = .date }
            picker.preferredDatePickerStyle = .compact
            // The system's date button does not wrap: larger, it is wider than the screen.
            if !field.bare { picker.maximumContentSizeCategory = .accessibilityMedium }
            picker.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                field.pick?.run(picker.date)
            }, for: .valueChanged)
            controls.addArrangedSubview(picker)
        case .stepper:
            stepper.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                field.step?.run(Int(stepper.value))
            }, for: .valueChanged)
            controls.addArrangedSubview(stepper)
        case .toggle where field.own:
            knob.isAccessibilityElement = true
            knob.accessibilityTraits = LedgerUISwitch.traits
            knob.accessibilityIdentifier = field.id
            knob.onChange = { [weak self] in self?.field.set?.run($0) }
            controls.addArrangedSubview(knob)
        case .toggle:
            toggle.onTintColor = .ledgerThemed(.fill)
            toggle.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                field.set?.run(toggle.isOn)
            }, for: .valueChanged)
            controls.addArrangedSubview(toggle)
        case .open, .value:
            value.numberOfLines = 1
            value.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            controls.addArrangedSubview(value)
            if case .open = field.control { controls.addArrangedSubview(LedgerUI.chevron()) }
        }
    }

    private func measure() {
        if field.unit != nil { wide?.constant = LedgerUI.width(of: input) }
    }

    func fill(_ next: LedgerUICardField) {
        if next.title != field.title { LedgerUI.set(title, next.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink)) }
        field = next
        for view in [input, picker, stepper, toggle, knob] as [UIView] { view.accessibilityLabel = next.title }
        for control in [input, picker, stepper, toggle, knob, press] as [UIControl] where control.isEnabled != next.enabled { control.isEnabled = next.enabled }
        switch next.control {
        case let .text(text, placeholder, _, unit):
            input.placeholder = placeholder
            // Setting the same words would move the caret and end a word half typed.
            if input.markedTextRange == nil, input.text != text { input.text = text }
            measure()
            LedgerUI.set(self.unit, next.unit ?? "", font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.meta))
            suffix.isHidden = unit == nil
            LedgerUI.set(suffix, unit ?? "", font: LedgerUI.font(next.grand ? LedgerType.note : LedgerType.body), color: .ledgerThemed(.meta))
        case let .date(date), let .time(date):
            if picker.minimumDate != next.earliest { picker.minimumDate = next.earliest }
            if picker.date != date { picker.date = date }
        case let .stepper(number, range):
            stepper.minimumValue = Double(range.lowerBound)
            stepper.maximumValue = Double(range.upperBound)
            stepper.value = Double(number)
            stepper.accessibilityValue = "\(number)"
        case let .toggle(on):
            if field.own {
                knob.set(on, animated: window != nil)
                knob.accessibilityValue = on ? "1" : "0"
            } else if toggle.isOn != on {
                toggle.setOn(on, animated: window != nil)
            }
        case let .open(text, chosen):
            LedgerUI.set(value, text, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(chosen ? .ink : .meta))
            press.accessibilityIdentifier = next.id
            press.accessibilityLabel = LedgerUI.spoken([next.title, text])
        case let .value(text):
            LedgerUI.set(value, text, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(next.token))
            value.accessibilityIdentifier = next.id
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard field.grand, window != nil, !began else { return }
        began = true
        DispatchQueue.main.async { [weak self] in self?.input.becomeFirstResponder() }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}

// MARK: - Buttons

/// `PrimaryButtonLabel`, words that are a button, or a capsule in the middle.
@MainActor
final class LedgerUICardButton: UIControl {
    var tap: LedgerUIFormAction<Void>?

    init(id: String, title: String, busy: Bool, enabled: Bool, tap: LedgerUIFormAction<Void>) {
        super.init(frame: .zero)
        let ground = LedgerUIWell(color: .ledgerThemed(.fill), radius: LedgerRadius.md)
        let label = LedgerUI.label(title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.onFill), lines: 1)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.82
        label.isHidden = busy
        fill(ground)
        put(label, sides: 16)
        if busy {
            let wheel = UIActivityIndicatorView(style: .medium)
            wheel.color = .ledgerThemed(.onFill)
            wheel.startAnimating()
            put(wheel, sides: 0)
        }
        finish(id: id, title: title, least: 48, enabled: enabled && !busy, tap: tap)
        accessibilityValue = busy ? String(localized: "处理中") : nil
    }

    init(id: String, title: String, plain token: LedgerThemeToken, enabled: Bool, tap: LedgerUIFormAction<Void>) {
        super.init(frame: .zero)
        let label = LedgerUI.label(title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(token))
        label.textAlignment = .center
        put(label, sides: 0)
        finish(id: id, title: title, least: 44, enabled: enabled, tap: tap)
    }

    init(id: String, capsule title: String, tap: LedgerUIFormAction<Void>) {
        super.init(frame: .zero)
        let ground = LedgerUIWell(color: .ledgerThemed(.fill), radius: nil)
        let label = LedgerUI.label(title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.onFill), lines: 1)
        label.translatesAutoresizingMaskIntoConstraints = false
        ground.addSubview(label)
        ground.isUserInteractionEnabled = false
        ground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(ground)
        NSLayoutConstraint.activate([
            ground.centerXAnchor.constraint(equalTo: centerXAnchor),
            ground.topAnchor.constraint(equalTo: topAnchor),
            ground.bottomAnchor.constraint(equalTo: bottomAnchor),
            ground.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            label.leadingAnchor.constraint(equalTo: ground.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: ground.trailingAnchor, constant: -20),
            label.centerYAnchor.constraint(equalTo: ground.centerYAnchor),
            label.topAnchor.constraint(greaterThanOrEqualTo: ground.topAnchor),
        ])
        finish(id: id, title: title, least: 44, enabled: true, tap: tap)
    }

    /// `CategoryCapsuleLabel` across the page.
    init(id: String, wide title: String, busy: Bool = false, enabled: Bool, fades: Bool = false, tap: LedgerUIFormAction<Void>) {
        super.init(frame: .zero)
        let lit = enabled || fades
        fill(LedgerUIWell(color: lit ? .ledgerThemed(.fill) : LedgerUIPalette.well, radius: nil))
        let label = LedgerUI.label(title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(lit ? .onFill : .meta))
        label.textAlignment = .center
        put(label, sides: 20)
        if fades, busy {
            label.alpha = 0
            let wheel = UIActivityIndicatorView(style: .medium)
            wheel.color = .ledgerThemed(.onFill)
            wheel.startAnimating()
            put(wheel, sides: 0)
        }
        finish(id: id, title: title, least: 50, enabled: enabled, tap: tap)
        guard fades, !enabled else { return }
        // On top of what a plain button of SwiftUI's loses while it is off.
        alpha *= busy ? 1 : 0.35
        layer.allowsGroupOpacity = false
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.7 : isEnabled ? 1 : 0.5 } }

    private func fill(_ view: UIView) {
        view.isUserInteractionEnabled = false
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// In the middle, clear of the sides.
    private func put(_ view: UIView, sides: CGFloat) {
        view.isUserInteractionEnabled = false
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: centerXAnchor),
            view.centerYAnchor.constraint(equalTo: centerYAnchor),
            view.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: sides),
            view.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
        ])
    }

    private func finish(id: String, title: String, least: CGFloat, enabled: Bool, tap: LedgerUIFormAction<Void>) {
        self.tap = tap
        // As SwiftUI's plain button looks while it is disabled.
        alpha = enabled ? 1 : 0.5
        heightAnchor.constraint(greaterThanOrEqualToConstant: least).isActive = true
        isEnabled = enabled
        isAccessibilityElement = true
        accessibilityIdentifier = id
        accessibilityLabel = title
        accessibilityTraits = enabled ? .button : [.button, .notEnabled]
        addAction(UIAction { [weak self] _ in self?.tap?.run(()) }, for: .touchUpInside)
    }
}
#endif
