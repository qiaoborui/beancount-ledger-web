#if os(iOS)
import Combine
import SwiftUI
import UIKit

// 更多 in UIKit: the settings card, 常用's tiles, the other entries by group,
// and the page's edit mode. `MoreView` keeps the layout and opens the pages.

/// What the page draws.
struct MoreContent: Equatable {
    struct Entry: Equatable {
        var id: LedgerMoreEntry
        var title: String
        var detail: String
        var symbol: String
        var identifier: String
        var hidden = false
    }

    struct Group: Equatable {
        var title: String
        var rows: [Entry]
    }

    var initial: String
    var ledger: String
    var pinned: [Entry]
    var groups: [Group]
    var hiddenCount: Int
    var editing: Bool
    var typeSize: DynamicTypeSize
}

struct MoreActions {
    var settings: () -> Void = {}
    var assistant: () -> Void = {}
    var open: (LedgerMoreEntry) -> Void = { _ in }
    var edit: (Bool) -> Void = { _ in }
    var reset: () -> Void = {}
    var pin: (LedgerMoreEntry) -> Void = { _ in }
    var unpin: (LedgerMoreEntry) -> Void = { _ in }
    var toggleHidden: (LedgerMoreEntry) -> Void = { _ in }
    var move: (LedgerMoreEntry, LedgerMoreEntry) -> Void = { _, _ in }
    var shift: (LedgerMoreEntry, Int) -> Void = { _, _ in }
}

@MainActor
final class MoreController: LedgerUIColumnController, LedgerUIKitSideInsets {
    var actions = MoreActions()
    var swiftUISides = LedgerUIListInsets() { didSet { if swiftUISides != oldValue { fitSides() } } }
    private var content: MoreContent?
    private let grid = MoreGrid()
    /// The page top to bottom.
    private var parts: [(key: String, view: UIView)] = []
    /// The rows on screen, by what they are drawn with, so an entry that
    /// stays keeps its view while the others move around it.
    private var rows: [LedgerMoreEntry: (content: MoreContent.Entry, editing: Bool, view: UIView)] = [:]

    init() { super.init(margin: 20, top: 6, bottom: 24) }

    required init?(coder: NSCoder) { nil }

    override func build() {
        scroll.accessibilityIdentifier = "more-list"
        view.tintColor = .ledgerThemed(.fill)
        grid.onMove = { [weak self] entry, target in self?.actions.move(entry, target) }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fitSides()
    }

    func show(_ next: MoreContent) {
        guard next != content else { return }
        let last = content
        content = next
        if last?.typeSize != next.typeSize {
            // Every font changes with the text's size.
            rows = [:]
            grid.clear()
        }
        let moves = last != nil && last?.typeSize == next.typeSize && view.window != nil && !UIAccessibility.isReduceMotionEnabled
        let before = moves ? places() : [:]
        lay(next)
        guard moves else { return }
        UIView.performWithoutAnimation { view.layoutIfNeeded() }
        slide(from: before)
    }

    /// Everything that moves, by a name that stays when it is drawn anew.
    private var moving: [(key: String, view: UIView)] {
        parts + rows.map { ("row-" + $0.key.rawValue, $0.value.view) } + grid.shown.map { ("tile-" + $0.key.rawValue, $0.value) }
    }

    private func places() -> [String: CGPoint] {
        Dictionary(moving.map { ($0.key, $0.view.center) }, uniquingKeysWith: { first, _ in first })
    }

    /// What was there slides to its new place; what is new fades in.
    private func slide(from before: [String: CGPoint]) {
        let now = moving.map { (view: $0.view, old: before[$0.key], center: $0.view.center) }
        UIView.performWithoutAnimation {
            for item in now {
                if let old = item.old { item.view.center = old } else { item.view.alpha = 0 }
            }
        }
        UIView.animate(springDuration: 0.25, bounce: 0.15, options: [.allowUserInteraction, .beginFromCurrentState]) {
            for item in now {
                if item.old == nil { item.view.alpha = 1 } else { item.view.center = item.center }
            }
        }
    }

    private func lay(_ content: MoreContent) {
        let large = content.typeSize.isAccessibilitySize
        parts = [("settings", settingsCard(content)), ("header", pinnedHeader(editing: content.editing))]
        let count = content.pinned.count
        // Three across where that fills the rows, or there are many; else two.
        grid.set(content.pinned, editing: content.editing, across: large ? 1 : count == 3 || count > 4 ? 3 : 2, actions: actions)
        parts.append(count == 0 ? ("empty", emptyPinned(editing: content.editing)) : ("grid", grid))
        var kept: Set<LedgerMoreEntry> = []
        for group in content.groups where !group.rows.isEmpty {
            parts.append(("label-" + group.title, LedgerUIListLabel(group.title)))
            parts.append(("card-" + group.title, LedgerUIListCard(group.rows.map { entry in
                kept.insert(entry.id)
                return row(entry, editing: content.editing, large: large)
            })))
        }
        rows = rows.filter { kept.contains($0.key) }
        parts.append(("footer", content.editing ? editingFooter() : footer(hiddenCount: content.hiddenCount)))
        for view in column.arrangedSubviews { view.removeFromSuperview() }
        for part in parts { add(part.view) }
    }

    // MARK: Parts

    /// 设置, fixed at the top: the ledger's initial, the page, and which ledger.
    private func settingsCard(_ content: MoreContent) -> UIView {
        let initial = LedgerUI.label(content.initial, font: LedgerUI.font(LedgerType.title, .semibold), color: .ledgerThemed(.onFill), lines: 1)
        initial.textAlignment = .center
        let mark = LedgerUIWell(color: .ledgerThemed(.fill), radius: LedgerRound.small)
        initial.translatesAutoresizingMaskIntoConstraints = false
        mark.addSubview(initial)
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: 40),
            mark.heightAnchor.constraint(equalToConstant: 40),
            initial.centerXAnchor.constraint(equalTo: mark.centerXAnchor),
            initial.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
        ])
        let title = String(localized: "设置")
        let text = LedgerUI.stack([
            LedgerUI.label(title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink)),
            LedgerUI.label(content.ledger, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1),
        ], spacing: 2)
        text.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        let press = LedgerUIPressable()
        press.radius = 0
        press.hold(LedgerUI.stack([mark, text, LedgerUI.chevron()], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center),
                   insets: UIEdgeInsets(top: LedgerSpace.card, left: LedgerSpace.card, bottom: LedgerSpace.card, right: LedgerSpace.card))
        press.accessibilityLabel = LedgerUI.spoken([title, content.ledger])
        press.accessibilityIdentifier = "more-settings"
        press.isEnabled = !content.editing
        press.onTap = { [weak self] in self?.actions.settings() }
        var views: [UIView] = [press]
        // The assistant is the one paid feature; its page stays in reach
        // whatever the layout below hides. Not while the purchase is
        // switched off.
        if LedgerAssistantAccess.purchasesEnabled {
            views.append(MoreAssistantRow(large: content.typeSize.isAccessibilitySize, enabled: !content.editing) { [weak self] in
                self?.actions.assistant()
            })
        }
        return LedgerUIListCard(views)
    }

    /// 常用's heading; while editing it says how and carries a 完成 within reach
    /// of the tiles, since the page's own 编辑 / 完成 is at the bottom.
    private func pinnedHeader(editing: Bool) -> UIView {
        let note = LedgerUI.font(LedgerType.note)
        let title = LedgerUI.label(String(localized: "常用"), font: note, color: .ledgerThemed(.meta))
        title.accessibilityTraits = .header
        guard editing else {
            return LedgerUI.padded(title, UIEdgeInsets(top: 24, left: 16, bottom: 8, right: 16))
        }
        let done = MoreCapsuleButton(String(localized: "完成"), height: 24, inset: 10, reach: 44) { [weak self] in self?.actions.edit(false) }
        done.accessibilityIdentifier = "more-edit-done"
        let hint = LedgerUI.label(String(localized: "拖动排序 · 点 − 移出"), font: note, color: .ledgerThemed(.meta))
        return LedgerUI.padded(LedgerUI.stack([title, LedgerUI.spacer(), hint, done], axis: .horizontal, spacing: 8, alignment: .center),
                               UIEdgeInsets(top: 8, left: 16, bottom: 0, right: 16))
    }

    private func emptyPinned(editing: Bool) -> UIView {
        let label = LedgerUI.label(editing ? String(localized: "在下面的列表里点 + 固定到这里") : String(localized: "还没有常用入口，点「编辑」固定"),
                                   font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        label.textAlignment = .center
        label.accessibilityIdentifier = "more-pinned-empty"
        let well = LedgerUIWell(radius: LedgerRound.card)
        let padded = LedgerUI.padded(label, UIEdgeInsets(top: 18, left: 18, bottom: 18, right: 18))
        padded.translatesAutoresizingMaskIntoConstraints = false
        well.addSubview(padded)
        NSLayoutConstraint.activate([
            padded.leadingAnchor.constraint(equalTo: well.leadingAnchor),
            padded.trailingAnchor.constraint(equalTo: well.trailingAnchor),
            padded.topAnchor.constraint(equalTo: well.topAnchor),
            padded.bottomAnchor.constraint(equalTo: well.bottomAnchor),
        ])
        return well
    }

    private func row(_ entry: MoreContent.Entry, editing: Bool, large: Bool) -> UIView {
        if let kept = rows[entry.id], kept.content == entry, kept.editing == editing { return kept.view }
        let view: UIView
        if editing {
            let hide = MoreRoundButton(entry.hidden ? "eye.slash" : "eye", filled: false,
                                       label: entry.hidden ? String(localized: "显示\(entry.title)") : String(localized: "隐藏\(entry.title)"),
                                       identifier: "more-hide-\(entry.id.rawValue)") { [weak self] in self?.actions.toggleHidden(entry.id) }
            let pin = entry.hidden ? nil : MoreRoundButton("plus", filled: true, label: String(localized: "固定\(entry.title)到常用"),
                                                           identifier: "more-pin-\(entry.id.rawValue)") { [weak self] in self?.actions.pin(entry.id) }
            view = LedgerUIListCardRow(symbol: entry.symbol, title: entry.title, detail: entry.hidden ? String(localized: "已隐藏") : nil,
                                   large: large, dimmed: entry.hidden,
                                   trailing: LedgerUI.stack([hide, pin].compactMap { $0 }, axis: .horizontal, spacing: 6))
            view.accessibilityIdentifier = entry.identifier
        } else {
            let row = LedgerUIListCardRow(symbol: entry.symbol, title: entry.title, large: large) { [weak self] in self?.actions.open(entry.id) }
            row.press.accessibilityIdentifier = entry.identifier
            row.press.accessibilityHint = entry.detail
            view = row
        }
        rows[entry.id] = (entry, editing, view)
        return view
    }

    /// The page's last line: 编辑, saying how many entries are hidden.
    private func footer(hiddenCount: Int) -> UIView {
        let note = LedgerUI.font(LedgerType.note)
        let count = LedgerUI.label(String(localized: "· 已隐藏 \(hiddenCount) 项"), font: note, color: .ledgerThemed(.meta))
        count.accessibilityIdentifier = "more-hidden-count"
        count.isHidden = hiddenCount == 0
        let title = String(localized: "编辑页面")
        let press = MoreFooterButton()
        press.count = count
        let line = LedgerUI.stack([
            LedgerUI.symbol("slider.horizontal.3", size: 13, weight: .medium, color: .ledgerThemed(.meta)),
            LedgerUI.label(title, font: note, color: .ledgerThemed(.meta)), count,
        ], axis: .horizontal, spacing: 6, alignment: .center)
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        press.addSubview(line)
        NSLayoutConstraint.activate([
            line.centerXAnchor.constraint(equalTo: press.centerXAnchor),
            line.centerYAnchor.constraint(equalTo: press.centerYAnchor),
            line.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor),
            line.leadingAnchor.constraint(greaterThanOrEqualTo: press.leadingAnchor),
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        press.pressedFill = .clear
        press.accessibilityLabel = LedgerUI.spoken([title, hiddenCount == 0 ? "" : count.text ?? ""])
        press.accessibilityIdentifier = "more-edit"
        press.onTap = { [weak self] in self?.actions.edit(true) }
        return LedgerUI.padded(press, UIEdgeInsets(top: 14, left: 0, bottom: 0, right: 0))
    }

    /// While editing: 恢复默认布局 beside 完成.
    private func editingFooter() -> UIView {
        let reset = MoreCapsuleButton(String(localized: "恢复默认布局"), size: LedgerType.body, weight: .medium, color: .ledgerThemed(.ink),
                                      fill: LedgerUIPalette.well, height: 44) { [weak self] in self?.actions.reset() }
        reset.accessibilityIdentifier = "more-reset-layout"
        let done = MoreCapsuleButton(String(localized: "完成"), size: LedgerType.body, height: 44) { [weak self] in self?.actions.edit(false) }
        done.accessibilityIdentifier = "more-edit"
        let row = LedgerUI.stack([reset, done], axis: .horizontal, spacing: 10)
        row.distribution = .fillEqually
        return LedgerUI.padded(row, UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
    }
}

/// The purchase's row under 设置: where it stands.
@MainActor
private final class MoreAssistantRow: UIView {
    private let store = LedgerAssistantStore.shared
    private let row: LedgerUIListCardRow
    private var watching: AnyCancellable?

    init(large: Bool, enabled: Bool, open: @escaping () -> Void) {
        row = LedgerUIListCardRow(symbol: "sparkles", title: String(localized: "Pilot"), detail: "", symbolWidth: 40, large: large, onTap: open)
        super.init(frame: .zero)
        row.press.isEnabled = enabled
        row.press.accessibilityIdentifier = "assistant-entry"
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        watching = store.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.apply() } }
        Task { [store] in await store.refreshAllowanceIfStale() }
        apply()
    }

    required init?(coder: NSCoder) { nil }

    private func apply() { row.set(title: String(localized: "Pilot"), detail: store.access.shortStatus) }
}

/// The footer's button; tests still find the count in it.
@MainActor
private final class MoreFooterButton: LedgerUIPressable {
    weak var count: UILabel?

    override var automationElements: [Any]? {
        get { [count].compactMap { $0 }.filter { !$0.isHidden } }
        set {}
    }
}

/// A filled capsule with its text; `reach` is the height that takes the tap.
@MainActor
private final class MoreCapsuleButton: UIControl {
    init(_ title: String, size: CGFloat = LedgerType.note, weight: UIFont.Weight = .semibold, color: UIColor = .ledgerThemed(.onFill),
         fill: UIColor = .ledgerThemed(.fill), height: CGFloat, inset: CGFloat = 0, reach: CGFloat? = nil, action: @escaping () -> Void) {
        super.init(frame: .zero)
        let capsule = LedgerUIWell(color: fill, radius: nil)
        capsule.isUserInteractionEnabled = false
        let label = LedgerUI.label(title, font: LedgerUI.font(size, weight), color: color, lines: 1)
        // Wider than its text where the capsule is.
        label.textAlignment = .center
        label.isAccessibilityElement = false
        for view in [capsule, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            capsule.leadingAnchor.constraint(equalTo: leadingAnchor),
            capsule.trailingAnchor.constraint(equalTo: trailingAnchor),
            capsule.centerYAnchor.constraint(equalTo: centerYAnchor),
            capsule.heightAnchor.constraint(equalToConstant: height),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: inset),
            heightAnchor.constraint(equalToConstant: reach ?? height),
        ])
        let fit = widthAnchor.constraint(equalTo: label.widthAnchor, constant: 2 * inset)
        fit.priority = .defaultHigh
        fit.isActive = true
        setContentCompressionResistancePriority(.required, for: .horizontal)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = title
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.75 : 1 } }
}

/// A round button of the edit mode.
@MainActor
private final class MoreRoundButton: UIControl {
    init(_ symbol: String, filled: Bool, label: String, identifier: String, action: @escaping () -> Void) {
        super.init(frame: .zero)
        let circle = LedgerUIWell(color: filled ? .ledgerThemed(.fill) : LedgerUIPalette.well, radius: 15)
        circle.isUserInteractionEnabled = false
        let image = LedgerUI.symbol(symbol, size: 13, weight: .semibold, color: filled ? .ledgerThemed(.onFill) : .ledgerThemed(.ink))
        for view in [circle, image] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 40),
            heightAnchor.constraint(equalToConstant: 44),
            circle.widthAnchor.constraint(equalToConstant: 30),
            circle.heightAnchor.constraint(equalToConstant: 30),
            circle.centerXAnchor.constraint(equalTo: centerXAnchor),
            circle.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = label
        accessibilityIdentifier = identifier
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
}

// MARK: - 常用

/// The tiles, laid out by hand so that one that moves keeps its view. While
/// editing, a held tile is dragged, and the others make room as it passes.
@MainActor
private final class MoreGrid: UIView, UIDropInteractionDelegate {
    var onMove: (LedgerMoreEntry, LedgerMoreEntry) -> Void = { _, _ in }
    private var tiles: [LedgerMoreEntry: MoreTile] = [:]
    var shown: [LedgerMoreEntry: UIView] { tiles }
    private var order: [LedgerMoreEntry] = []
    private var across = 2
    private var height: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        height = heightAnchor.constraint(equalToConstant: 0)
        height.priority = .required - 1
        height.isActive = true
        addInteraction(UIDropInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { nil }

    func clear() {
        for tile in tiles.values { tile.removeFromSuperview() }
        tiles = [:]
        order = []
    }

    func set(_ entries: [MoreContent.Entry], editing: Bool, across: Int, actions: MoreActions) {
        self.across = across
        order = entries.map(\.id)
        for (entry, tile) in tiles where !order.contains(entry) {
            tile.removeFromSuperview()
            tiles[entry] = nil
        }
        for (index, entry) in entries.enumerated() {
            let tile = tiles[entry.id] ?? MoreTile(entry)
            if tile.superview == nil {
                addSubview(tile)
                tiles[entry.id] = tile
            }
            tile.set(editing: editing, even: index % 2 == 0)
            tile.onOpen = { actions.open(entry.id) }
            tile.onUnpin = { actions.unpin(entry.id) }
            tile.onShift = { actions.shift(entry.id, $0) }
        }
        // The height is known before the column is laid out.
        place()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    private func place() {
        guard bounds.width > 0 else { return }
        let gap = LedgerSpace.small
        let width = (bounds.width - gap * CGFloat(across - 1)) / CGFloat(across)
        let sizes = order.compactMap { tiles[$0]?.fitted(width) }
        var top: CGFloat = 0
        for start in stride(from: 0, to: order.count, by: across) {
            let line = start..<min(start + across, order.count)
            let tallest = sizes[line].max() ?? 0
            for index in line {
                guard let tile = tiles[order[index]] else { continue }
                let slot = CGFloat(index - start) * (width + gap)
                let x = effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.width - slot - width : slot
                tile.frame = CGRect(x: x, y: top + (tallest - sizes[index]) / 2, width: width, height: sizes[index])
                tile.layoutIfNeeded()
            }
            top += tallest + gap
        }
        let total = max(0, top - gap)
        if abs(height.constant - total) > 0.1 { height.constant = total }
    }

    // MARK: Drop

    private func dragged(_ session: UIDropSession) -> LedgerMoreEntry? {
        session.localDragSession?.items.first?.localObject as? LedgerMoreEntry
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool { dragged(session) != nil }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        let point = session.location(in: self)
        if let entry = dragged(session), tiles[entry] != nil,
           let target = order.first(where: { tiles[$0]?.frame.contains(point) == true }), target != entry {
            onMove(entry, target)
        }
        return UIDropProposal(operation: .move)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {}
}

/// An entry's symbol over its title. While editing it
/// wobbles, carries a − and can be dragged.
@MainActor
private final class MoreTile: UIView, UIDragInteractionDelegate {
    var onOpen: () -> Void = {}
    var onUnpin: () -> Void = {}
    var onShift: (Int) -> Void = { _ in }
    private let entry: MoreContent.Entry
    private let press = LedgerUIPressable()
    private let title: UILabel
    private var remove: MoreRoundButton!
    private var drag: UIDragInteraction!
    private var wobble: Bool?

    init(_ entry: MoreContent.Entry) {
        self.entry = entry
        title = LedgerUI.label(entry.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: 2)
        super.init(frame: .zero)
        remove = MoreRoundButton("minus", filled: false, label: String(localized: "从常用移出\(entry.title)"),
                                 identifier: "more-unpin-\(entry.id.rawValue)") { [weak self] in self?.onUnpin() }
        let surface = LedgerAgentCardSurface()
        let symbol = LedgerUI.symbol(entry.symbol, size: 20, color: .ledgerThemed(.ink))
        symbol.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let text = LedgerUI.stack([symbol, title], spacing: LedgerSpace.medium, alignment: .leading)
        text.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(text)
        press.radius = LedgerRound.card
        press.pressedFill = .clear
        press.hold(surface)
        press.onTap = { [weak self] in self?.onOpen() }
        press.accessibilityLabel = entry.title
        press.accessibilityHint = entry.detail
        for view in [press, remove!] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let shortest = surface.heightAnchor.constraint(greaterThanOrEqualToConstant: 88)
        NSLayoutConstraint.activate([
            press.leadingAnchor.constraint(equalTo: leadingAnchor),
            press.trailingAnchor.constraint(equalTo: trailingAnchor),
            press.topAnchor.constraint(equalTo: topAnchor),
            press.bottomAnchor.constraint(equalTo: bottomAnchor),
            text.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: LedgerSpace.card),
            text.trailingAnchor.constraint(lessThanOrEqualTo: surface.trailingAnchor, constant: -LedgerSpace.card),
            text.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            text.topAnchor.constraint(greaterThanOrEqualTo: surface.topAnchor, constant: LedgerSpace.card),
            shortest,
            remove.topAnchor.constraint(equalTo: topAnchor, constant: LedgerSpace.tight),
            remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LedgerSpace.tight),
        ])
        drag = UIDragInteraction(delegate: self)
        addInteraction(drag)
        title.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: String(localized: "前移")) { [weak self] _ in self?.onShift(-1); return true },
            UIAccessibilityCustomAction(name: String(localized: "后移")) { [weak self] _ in self?.onShift(1); return true },
        ]
    }

    required init?(coder: NSCoder) { nil }

    func fitted(_ width: CGFloat) -> CGFloat {
        systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                verticalFittingPriority: .fittingSizeLevel).height
    }

    /// The tile is one button; while editing it holds its title and its −.
    func set(editing: Bool, even: Bool) {
        press.isUserInteractionEnabled = !editing
        press.isAccessibilityElement = !editing
        press.accessibilityIdentifier = editing ? nil : entry.identifier
        accessibilityIdentifier = editing ? entry.identifier : nil
        remove.isHidden = !editing
        drag.isEnabled = editing
        let next = editing && !UIAccessibility.isReduceMotionEnabled ? even : nil
        guard next != wobble else { return }
        wobble = next
        fitWobble()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        fitWobble()
    }

    private func fitWobble() {
        layer.removeAnimation(forKey: "wobble")
        guard let wobble, window != nil else { return }
        let tilt = 0.6 * CGFloat.pi / 180 * (wobble ? 1 : -1)
        let animation = CABasicAnimation(keyPath: "transform.rotation.z")
        animation.fromValue = -tilt
        animation.toValue = tilt
        animation.duration = 0.28
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: "wobble")
    }

    // MARK: Drag

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        let item = UIDragItem(itemProvider: NSItemProvider(object: entry.id.rawValue as NSString))
        item.localObject = entry.id
        return [item]
    }

    func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: UIDragSession) -> UITargetedDragPreview? {
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: bounds, cornerRadius: LedgerRound.card)
        return UITargetedDragPreview(view: self, parameters: parameters)
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: UIDragSession) { alpha = 0.35 }

    func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) { alpha = 1 }
}
#endif
