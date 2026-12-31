#if os(iOS)
import SwiftUI
import UIKit

// 搜索 in UIKit: the results under the field, or what was searched before
// and what can be searched. `GlobalSearchView` keeps the searching.

enum GlobalSearchItem: Hashable {
    case loading, message, documentMessage, empty, start, columnTitles, pages, more
    case heading(GlobalSearchSection)
    case recent(String)
    case hint(String)
    case destination(LedgerDestination)
    case tag(String)
    /// `wide` rows are columns, which are another cell: a row that becomes
    /// one is another row.
    case account(String, wide: Bool)
    case transaction(LedgerTransaction.ID, wide: Bool)
    case document(LedgerImportDocument.ID, wide: Bool)
}

enum GlobalSearchSection: Hashable {
    case recent, hints, destinations, accounts, tags, transactions, documents

    var title: String {
        switch self {
        case .recent: String(localized: "最近搜索")
        case .hints: String(localized: "可以搜什么")
        case .destinations: String(localized: "功能")
        case .accounts: String(localized: "账户")
        case .tags: String(localized: "标签")
        case .transactions: String(localized: "流水")
        case .documents: String(localized: "导入文件")
        }
    }
}

enum GlobalSearchContent: Equatable {
    /// With what is read.
    case loading(String)
    /// Why a read failed, over a button that tries again.
    case message(String, retry: String)
    case blank(title: String, detail: String)
    /// `gap` is the room over it, after the rows of another section.
    case heading(GlobalSearchSection, aside: String?, gap: CGFloat = 0)
    case recent(String)
    case hint(label: String, value: String, mono: Bool)
    case line(Line)
    case columns([Column], chevron: Bool)
    case columnTitles([Column])
    case transaction(Transaction)
    case pages(index: Int, back: Bool, forward: Bool)
    case more

    /// A name, with a symbol before it or a quiet line under it.
    struct Line: Equatable {
        var symbol: String?
        var title: String
        var detail: String?
        /// The detail keeps to one line.
        var short = false
        var identifier: String?
        var enabled = true
    }

    /// A cell of a wide page's row. Without a width it takes what is left.
    struct Column: Equatable {
        enum Face { case body, strong, note, noteMedium, mono }

        var text: String
        var face: Face
        var token: LedgerThemeToken
        var width: CGFloat?
        var trailing = false
        var middle = false
        /// A second line beneath.
        var detail = ""
        var spoken: String?
    }

    struct Transaction: Equatable {
        var transaction: LedgerTransaction
        var day: String
        var title: String
        var category: String
        var tags: [String]
        var amount: LedgerUIFigure
        var minorUnits: Int
        var currency: String
        var amountsVisible: Bool
        /// The row as columns, on a wide page.
        var columns: [Column]?
        var preparing: Bool
        var enabled: Bool
    }
}

extension GlobalSearchContent.Transaction {
    /// No sign here, as in the design: money in takes colour. The columns
    /// carry the sign the 流水 table does.
    init(_ transaction: LedgerTransaction, labels: [String: String], amountsVisible: Bool,
         columns: [GlobalSearchContent.Column]? = nil, preparing: Bool, enabled: Bool) {
        let presentation = TransactionPresentation(transaction: transaction)
        let visual = TransactionVisualCategory.resolve(transaction: transaction, presentation: presentation, accountLabels: labels)
        // The day's column drops the year from `yyyy-MM-dd`.
        let day = transaction.date.split(separator: "-")
        self.init(
            transaction: transaction, day: day.count == 3 ? "\(day[1])-\(day[2])" : transaction.date,
            title: presentation.title, category: visual.categoryLabel, tags: transaction.tags ?? [],
            amount: LedgerUIFigure(presentation.minorUnits, presentation.currency, token: presentation.kind == .income ? .income : .ink,
                                   amountsVisible: amountsVisible),
            minorUnits: presentation.minorUnits, currency: presentation.currency, amountsVisible: amountsVisible,
            columns: columns, preparing: preparing, enabled: enabled)
    }
}

@MainActor
struct GlobalSearchActions {
    var open: (GlobalSearchItem) -> Void = { _ in }
    var retry: () -> Void = {}
    var retryDocuments: () -> Void = {}
    var clearRecent: () -> Void = {}
    var turn: (Int) -> Void = { _ in }
    var more: () -> Void = {}
    var menu: (LedgerTransaction) -> UIMenu? = { _ in nil }
}

@MainActor
final class GlobalSearchController: LedgerUIEntriesController<GlobalSearchItem, GlobalSearchContent> {
    var actions = GlobalSearchActions()

    private lazy var hosted = register(UICollectionViewListCell.self) { [weak self] cell, content, _ in
        guard let self else { return }
        cell.backgroundConfiguration = .clear()
        let sides = rowInsets(GlobalSearchMetrics.side)
        if case .blank(let title, let detail) = content {
            cell.contentConfiguration = UIHostingConfiguration { BalancedEmptyState(glyph: "magnifyingglass", title: title, detail: detail) }
                .margins(.vertical, GlobalSearchMetrics.pad).margins(.leading, sides.leading).margins(.trailing, sides.trailing)
        } else if case .loading(let title) = content {
            cell.contentConfiguration = UIHostingConfiguration {
                LedgerLoadingView(title: title).accessibilityIdentifier("global-search-loading")
            }
            .margins(.vertical, GlobalSearchMetrics.pad).margins(.leading, sides.leading).margins(.trailing, sides.trailing)
        }
    }
    private lazy var message = register(GlobalSearchMessageCell.self) { [weak self] cell, content, item in
        guard let self, case .message(let text, let retry) = content else { return }
        cell.show(text, retry: retry, insets: rowInsets(GlobalSearchMetrics.side)) { [weak self] in
            if item == .message { self?.actions.retry() } else { self?.actions.retryDocuments() }
        }
    }
    private lazy var heading = register(GlobalSearchHeadingCell.self) { [weak self] cell, content, _ in
        guard let self, case .heading(let section, let aside, let gap) = content else { return }
        cell.show(section, aside: aside, gap: gap, insets: rowInsets(GlobalSearchMetrics.side)) { [weak self] in self?.actions.clearRecent() }
    }
    private lazy var line = register(GlobalSearchLineCell.self) { [weak self] cell, content, _ in
        guard let self else { return }
        let insets = rowInsets(GlobalSearchMetrics.side)
        switch content {
        case .recent(let text): cell.show(.init(title: text), recent: true, insets: insets)
        case .line(let line): cell.show(line, insets: insets)
        default: break
        }
    }
    private lazy var hint = register(GlobalSearchHintCell.self) { [weak self] cell, content, _ in
        guard let self, case .hint(let label, let value, let mono) = content else { return }
        cell.show(label, value: value, mono: mono, insets: rowInsets(GlobalSearchMetrics.side))
    }
    private lazy var columns = register(GlobalSearchColumnsCell.self) { [weak self] cell, content, _ in
        guard let self else { return }
        let insets = rowInsets(GlobalSearchMetrics.side)
        switch content {
        case .columns(let columns, let chevron): cell.show(columns, chevron: chevron, insets: insets)
        case .columnTitles(let columns): cell.showTitles(columns, insets: insets)
        case .transaction(let transaction): cell.show(transaction, insets: insets)
        default: break
        }
    }
    private lazy var transaction = register(GlobalSearchTransactionCell.self) { [weak self] cell, content, _ in
        guard let self, case .transaction(let transaction) = content else { return }
        cell.show(transaction, insets: rowInsets(GlobalSearchMetrics.side))
    }
    private lazy var pages = register(GlobalSearchPagesCell.self) { [weak self] cell, content, _ in
        guard let self else { return }
        let insets = rowInsets(GlobalSearchMetrics.side)
        if case .pages(let index, let back, let forward) = content {
            cell.show(index: index, back: back, forward: forward, insets: insets) { [weak self] in self?.actions.turn($0) }
        } else {
            cell.showMore(insets: insets) { [weak self] in self?.actions.more() }
        }
    }

    /// Results land as they are; they do not slide past one another.
    override func animatesChange(from last: [GlobalSearchItem: GlobalSearchContent],
                                 to next: [GlobalSearchItem: GlobalSearchContent]) -> Bool { false }

    override func prepareCells() {
        _ = (hosted, message, heading, line, hint)
        _ = (columns, transaction, pages)
    }

    override func cell(at index: IndexPath, for item: GlobalSearchItem) -> UICollectionViewCell {
        switch item {
        case .message, .documentMessage: collection.dequeueConfiguredReusableCell(using: message, for: index, item: item)
        case .heading: collection.dequeueConfiguredReusableCell(using: heading, for: index, item: item)
        case .hint: collection.dequeueConfiguredReusableCell(using: hint, for: index, item: item)
        case .columnTitles, .account(_, wide: true), .transaction(_, wide: true), .document(_, wide: true):
            collection.dequeueConfiguredReusableCell(using: columns, for: index, item: item)
        case .recent, .destination, .tag, .account, .document:
            collection.dequeueConfiguredReusableCell(using: line, for: index, item: item)
        case .transaction: collection.dequeueConfiguredReusableCell(using: transaction, for: index, item: item)
        case .pages, .more: collection.dequeueConfiguredReusableCell(using: pages, for: index, item: item)
        case .loading, .empty, .start: collection.dequeueConfiguredReusableCell(using: hosted, for: index, item: item)
        }
    }

    override func opens(_ item: GlobalSearchItem) -> Bool {
        switch content(of: item) {
        case .recent, .columns: true
        case .line(let line): line.enabled
        case .transaction(let transaction): transaction.enabled
        default: false
        }
    }

    override func open(_ item: GlobalSearchItem) { actions.open(item) }

    override func menu(for item: GlobalSearchItem) -> UIMenu? {
        guard case .transaction(let transaction)? = content(of: item), transaction.enabled else { return nil }
        return actions.menu(transaction.transaction)
    }
}

// MARK: - Rows

enum GlobalSearchMetrics {
    /// A plain list's own side margins.
    static let side: CGFloat = 16
    /// The room a plain list keeps above and below a row's content.
    static let pad: CGFloat = 15
    /// The least height of a plain list's row, which grows with the text up
    /// to the accessibility sizes: 52.33 points, 59.33 at the largest other.
    @MainActor
    static var least: CGFloat { min(60, pad * 2 + LedgerTextSizeOverride.scaledValue(22.33, style: .body)) }
    /// Between a section's last row and the next section's name.
    static let sectionGap: CGFloat = 22

    /// Keeps a cell no higher than its content: with only least heights in
    /// it, a cell stays at the list's estimate of 52 points.
    @MainActor
    static func shrink(_ view: UIView) {
        let height = view.heightAnchor.constraint(equalToConstant: 0)
        height.priority = .fittingSizeLevel + 10
        height.isActive = true
    }
}

/// A row's content between the page's sides, over a list's separator,
/// centred when it is lower than a list's row. Grey while it is held.
@MainActor
private class GlobalSearchRowCell: UICollectionViewListCell {
    let body = UIView()
    /// The row's own hairline, above the room a list keeps under its content.
    let rule = LedgerUIRule()
    let separator = UIView()
    private var separatorLeading: NSLayoutConstraint!
    private var top: NSLayoutConstraint?
    private let least: NSLayoutConstraint
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        least = body.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        pins = LedgerUIPins(body, in: contentView)
        least.priority = .init(998)
        least.isActive = true
        GlobalSearchMetrics.shrink(body)
        rule.isHidden = true
        separator.backgroundColor = .separator
        separator.isUserInteractionEnabled = false
        for line in [rule, separator] {
            line.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(line)
            line.trailingAnchor.constraint(equalTo: body.trailingAnchor).isActive = true
        }
        separatorLeading = separator.leadingAnchor.constraint(equalTo: body.leadingAnchor)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            rule.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -GlobalSearchMetrics.pad),
            separatorLeading,
            separator.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func hold(_ view: UIView, pad: CGFloat = GlobalSearchMetrics.pad) {
        view.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(view)
        let top = view.topAnchor.constraint(greaterThanOrEqualTo: body.topAnchor, constant: pad)
        self.top = top
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            view.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            top,
        ])
    }

    /// The least room over and under the content, and the lines beneath.
    func draw(pad: CGFloat = GlobalSearchMetrics.pad, rule: Bool = false, separator: Bool = true, from leading: CGFloat = 0) {
        top?.constant = pad
        self.rule.isHidden = !rule
        self.separator.isHidden = !separator
        separatorLeading.constant = leading
    }

    func fit(_ insets: NSDirectionalEdgeInsets) {
        pins.set(insets)
        least.constant = GlobalSearchMetrics.least
    }

    /// The row does something when tapped, and reads as one button.
    func setButton(_ enabled: Bool) {
        isAccessibilityElement = true
        accessibilityTraits = enabled ? .button : [.button, .notEnabled]
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = state.isHighlighted ? .ledgerThemed(.sunken) : .clear
        backgroundConfiguration = background
    }
}

@MainActor
private final class GlobalSearchLineCell: GlobalSearchRowCell {
    private static let symbolSpacing: CGFloat = 16
    private let symbol = UIImageView()
    private let title = UILabel()
    private let detail = UILabel()
    private let chevron = LedgerUI.chevron()
    private let line: UIStackView
    private let symbolWidth, symbolHeight, chevronHeight: NSLayoutConstraint
    private let least: NSLayoutConstraint
    /// Kept, as no one else holds it.
    private lazy var button = UIAccessibilityElement(accessibilityContainer: self)

    override init(frame: CGRect) {
        let words = LedgerUI.stack([title, detail], spacing: 2)
        line = LedgerUI.stack([symbol, words, chevron], axis: .horizontal, spacing: 16, alignment: .center)
        symbolWidth = symbol.widthAnchor.constraint(equalToConstant: 24)
        symbolHeight = symbol.heightAnchor.constraint(equalToConstant: 0)
        chevronHeight = chevron.heightAnchor.constraint(equalToConstant: 0)
        least = line.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        super.init(frame: frame)
        symbol.contentMode = .center
        NSLayoutConstraint.activate([symbolWidth, symbolHeight, chevronHeight])
        title.numberOfLines = 0
        line.isLayoutMarginsRelativeArrangement = true
        line.insetsLayoutMarginsFromSafeArea = false
        hold(line)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ line: GlobalSearchContent.Line, recent: Bool = false, insets: NSDirectionalEdgeInsets) {
        least.isActive = recent
        // The system's disclosure mark, which grows with the text; a search
        // made before has the app's own.
        let size = LedgerTextSizeOverride.scaledValue(17, style: .body)
        chevron.image = recent ? LedgerAgentRowType.symbol("chevron.right", size: 12, weight: .semibold)
            : UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold, scale: .small))
        // A symbol is as high as it is drawn, not as a line of its size.
        chevronHeight.constant = chevron.image?.size.height ?? 0
        chevron.tintColor = recent ? .ledgerThemed(.edge) : .tertiaryLabel
        self.line.directionalLayoutMargins = .init(top: 0, leading: 0, bottom: 0, trailing: recent ? 0 : size / 10)
        // At accessibility sizes a list draws a label's symbol smaller, and
        // its separator from the side.
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        symbolWidth.constant = LedgerTextSizeOverride.scaledValue(24, style: .body)
        draw(rule: recent, separator: !recent, from: line.symbol == nil || large ? 0 : symbolWidth.constant + Self.symbolSpacing)
        symbol.isHidden = line.symbol == nil
        if let name = line.symbol {
            symbol.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(
                pointSize: LedgerUI.font(LedgerType.body).pointSize, weight: .regular, scale: large ? .medium : .large))
            symbolHeight.constant = symbol.image?.size.height ?? 0
            symbol.tintColor = .ledgerThemed(.ink)
        }
        LedgerUI.set(title, line.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
        detail.isHidden = line.detail == nil
        detail.numberOfLines = line.short ? 1 : 0
        LedgerUI.set(detail, line.detail ?? "", font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
        fit(insets)
        setButton(line.enabled)
        accessibilityIdentifier = line.identifier
        accessibilityLabel = LedgerUI.spoken([line.title, line.detail ?? ""])
    }

    /// VoiceOver reads the row as one button; tests still find its parts,
    /// and a search made before as the button it was: a cell is a cell to them.
    override var automationElements: [Any]? {
        get {
            let parts: [Any] = [title, detail].filter { !$0.isHidden }
            guard least.isActive else { return parts }
            button.accessibilityLabel = accessibilityLabel
            button.accessibilityTraits = .button
            button.accessibilityFrameInContainerSpace = bounds
            return [button] + parts
        }
        set {}
    }
}

@MainActor
private final class GlobalSearchHintCell: GlobalSearchRowCell {
    private let label = UILabel()
    private let value = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        value.setContentHuggingPriority(.required, for: .horizontal)
        hold(LedgerUI.stack([label, LedgerUI.spacer(), value], axis: .horizontal, spacing: 6, alignment: .firstBaseline),
             pad: GlobalSearchMetrics.pad + 5)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: String, value sample: String, mono: Bool, insets: NSDirectionalEdgeInsets) {
        LedgerUI.set(label, text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
        LedgerUI.set(value, sample, font: mono ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
        fit(insets)
    }
}

/// A section's name, with how many it holds or 清除 at the right.
@MainActor
private final class GlobalSearchHeadingCell: UICollectionViewListCell {
    private let title = UILabel()
    private let aside = UILabel()
    private let clear = UIButton(type: .system)
    private var onClear: () -> Void = {}
    private var least: NSLayoutConstraint!
    private var pins: LedgerUIPins!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        title.accessibilityTraits = .header
        clear.addAction(UIAction { [weak self] _ in self?.onClear() }, for: .touchUpInside)
        clear.setContentHuggingPriority(.required, for: .horizontal)
        clear.configuration = .plain()
        clear.configuration?.contentInsets = .zero
        let line = LedgerUI.stack([title, LedgerUI.spacer(), aside, clear], axis: .horizontal, spacing: 10, alignment: .center)
        let box = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            line.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
        ])
        least = box.heightAnchor.constraint(greaterThanOrEqualToConstant: 28)
        GlobalSearchMetrics.shrink(box)
        pins = LedgerUIPins(box, in: contentView, top: 10, bottom: 10)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ section: GlobalSearchSection, aside count: String?, gap: CGFloat, insets: NSDirectionalEdgeInsets,
              clear: @escaping () -> Void) {
        onClear = clear
        let font = LedgerUI.font(LedgerType.note, section == .recent ? .medium : .regular)
        LedgerUI.set(title, section.title, font: font, color: .ledgerThemed(.meta))
        aside.isHidden = count == nil
        LedgerUI.set(aside, count ?? "", font: font, color: .ledgerThemed(.meta))
        self.clear.isHidden = section != .recent
        self.clear.configuration?.attributedTitle = AttributedString(String(localized: "清除"), attributes: AttributeContainer([
            .font: LedgerUI.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.secondary),
        ]))
        least.isActive = section != .recent
        pins.set(insets, top: 10 + gap)
    }
}

@MainActor
private final class GlobalSearchMessageCell: UICollectionViewListCell {
    private let text = UILabel()
    private let column: UIStackView
    private var pins: LedgerUIPins!
    private var onRetry: () -> Void = {}

    override init(frame: CGRect) {
        text.numberOfLines = 0
        column = LedgerUI.stack([text], spacing: GlobalSearchMetrics.pad * 2)
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        pins = LedgerUIPins(column, in: contentView, top: GlobalSearchMetrics.pad, bottom: GlobalSearchMetrics.pad)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ message: String, retry: String, insets: NSDirectionalEdgeInsets, onRetry: @escaping () -> Void) {
        self.onRetry = onRetry
        LedgerUI.set(text, message, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        while column.arrangedSubviews.count > 1 { column.arrangedSubviews.last?.removeFromSuperview() }
        column.addArrangedSubview(LedgerUI.quiet(retry) { [weak self] in self?.onRetry() })
        pins.set(insets)
    }
}

/// The day, who over what it was, and the amount flush to the right.
@MainActor
private final class GlobalSearchTransactionCell: GlobalSearchRowCell {
    private let day = UILabel()
    private let title = UILabel()
    private let context = UIStackView()
    private let amount = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var insets = NSDirectionalEdgeInsets.zero
    private var contextWidths: [NSLayoutConstraint] = []
    private static let dayWidth: CGFloat = 34
    private static let spacing: CGFloat = 12
    private static let amountSpacing: CGFloat = 32

    override init(frame: CGRect) {
        super.init(frame: frame)
        day.numberOfLines = 0
        title.numberOfLines = 1
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.spacing = 6
        context.alignment = .center
        amount.numberOfLines = 1
        amount.adjustsFontSizeToFitWidth = true
        amount.minimumScaleFactor = 0.45
        amount.setContentHuggingPriority(.required, for: .horizontal)
        amount.setContentCompressionResistancePriority(.defaultHigh + 10, for: .horizontal)
        let lede = LedgerUI.padded(day, UIEdgeInsets(top: 2, left: 0, bottom: 0, right: 0))
        lede.widthAnchor.constraint(equalToConstant: Self.dayWidth).isActive = true
        let words = LedgerUI.stack([title, LedgerUI.stack([context, LedgerUI.spacer()], axis: .horizontal)], spacing: 3)
        let line = LedgerUI.stack([lede, words, amount], axis: .horizontal, spacing: Self.spacing, alignment: .top)
        line.setCustomSpacing(Self.amountSpacing, after: words)
        hold(line)
        draw(pad: 11 + GlobalSearchMetrics.pad, rule: true)
        spinner.hidesWhenStopped = true
        spinner.accessibilityLabel = String(localized: "正在读取交易")
        spinner.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            spinner.centerYAnchor.constraint(equalTo: body.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ row: GlobalSearchContent.Transaction, insets: NSDirectionalEdgeInsets) {
        let note = LedgerUI.font(LedgerType.note)
        LedgerUI.set(day, row.day, font: note.ledgerMonospacedDigits, color: .ledgerThemed(.meta))
        LedgerUI.set(title, row.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.ink))
        context.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for text in [row.category] + row.tags.map({ "#" + $0 }) {
            let label = LedgerUI.label(text, font: note, color: .ledgerThemed(.meta))
            context.addArrangedSubview(label)
        }
        contextWidths = context.arrangedSubviews.map { $0.widthAnchor.constraint(equalToConstant: 0) }
        contextWidths.forEach { $0.priority = .init(999) }
        NSLayoutConstraint.activate(contextWidths)
        amount.attributedText = row.amountsVisible
            ? LedgerUI.amount(row.minorUnits, row.currency, size: LedgerType.body, currencyScale: 0.78, token: row.amount.token)
            : NSAttributedString(string: row.amount.text, attributes: [
                .font: LedgerUI.font(LedgerType.body), .foregroundColor: UIColor.ledgerThemed(row.amount.token),
            ])
        if row.preparing { spinner.startAnimating() } else { spinner.stopAnimating() }
        self.insets = insets
        fit(insets)
        fitContext(in: bounds.width)
        setButton(row.enabled)
        accessibilityIdentifier = "transaction-row-\(row.transaction.source.line)"
        accessibilityLabel = LedgerUI.spoken([row.day, row.title, row.category] + row.tags.map { "#" + $0 } + [row.amount.spoken])
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        fitContext(in: attributes.size.width)
        return super.preferredLayoutAttributesFitting(attributes)
    }

    /// Shares the second line out as SwiftUI does: each text, the shortest
    /// first, takes its own width or an even share of what is left, and wraps
    /// in it. Labels that wrap do not agree on this by themselves.
    private func fitContext(in width: CGFloat) {
        let scale = max(1, traitCollection.displayScale)
        let texts = context.arrangedSubviews.compactMap { view in
            (view as? UILabel)?.attributedText.map { ($0.size().width * scale).rounded(.up) / scale }
        }
        guard width > 0, texts.count == contextWidths.count else { return }
        let taken = insets.leading + insets.trailing + Self.dayWidth + Self.spacing + Self.amountSpacing + amount.intrinsicContentSize.width
        // A very long amount shrinks before the words are gone.
        var left = max(60, width - taken) - context.spacing * CGFloat(texts.count - 1)
        for (place, index) in texts.indices.sorted(by: { texts[$0] < texts[$1] }).enumerated() {
            // A point over is let through: the widths are rounded up.
            let even = left / CGFloat(texts.count - place)
            let share = max(0, texts[index] <= even + 1 ? texts[index] : even)
            left -= share
            if contextWidths[index].constant != share { contextWidths[index].constant = share }
        }
    }

    override var automationElements: [Any]? {
        get { [day, title] + context.arrangedSubviews + [amount] }
        set {}
    }
}

/// A result as one line of columns, on a page wide enough for them.
@MainActor
private final class GlobalSearchColumnsCell: GlobalSearchRowCell {
    private let row = UIStackView()
    private var labels: [UILabel] = []
    private var least: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        row.alignment = .firstBaseline
        row.spacing = GlobalSearchColumns.spacing
        hold(row)
        least = row.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ columns: [GlobalSearchContent.Column], chevron: Bool, insets: NSDirectionalEdgeInsets) {
        fill(columns)
        least.isActive = true
        draw()
        if chevron { row.addArrangedSubview(LedgerUI.chevron()) }
        fit(insets)
        setButton(true)
        accessibilityIdentifier = nil
    }

    func showTitles(_ columns: [GlobalSearchContent.Column], insets: NSDirectionalEdgeInsets) {
        fill(columns)
        least.isActive = false
        draw(pad: 2 + GlobalSearchMetrics.pad, rule: true, separator: false)
        fit(insets)
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        accessibilityIdentifier = nil
    }

    func show(_ transaction: GlobalSearchContent.Transaction, insets: NSDirectionalEdgeInsets) {
        fill(transaction.columns ?? [])
        least.isActive = false
        draw(pad: 9 + GlobalSearchMetrics.pad, rule: true)
        fit(insets)
        setButton(transaction.enabled)
        accessibilityIdentifier = "transaction-row-\(transaction.transaction.source.line)"
    }

    private func fill(_ columns: [GlobalSearchContent.Column]) {
        accessibilityElementsHidden = false
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        labels = []
        for column in columns {
            let label = UILabel()
            label.numberOfLines = 1
            LedgerUI.set(label, column.text, font: Self.font(column.face), color: .ledgerThemed(column.token))
            if column.middle { label.lineBreakMode = .byTruncatingMiddle }
            if column.trailing {
                label.textAlignment = .right
                label.adjustsFontSizeToFitWidth = true
                label.minimumScaleFactor = 0.7
            }
            labels.append(label)
            var view: UIView = label
            if !column.detail.isEmpty {
                let under = LedgerUI.label(column.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
                labels.append(under)
                view = LedgerUI.stack([label, under], spacing: 3)
            }
            if let width = column.width {
                view.widthAnchor.constraint(equalToConstant: width).isActive = true
            } else {
                for label in labels.suffix(column.detail.isEmpty ? 1 : 2) {
                    label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                }
            }
            row.addArrangedSubview(view)
        }
        accessibilityLabel = LedgerUI.spoken(columns.flatMap { [$0.spoken ?? $0.text, $0.detail] })
    }

    private static func font(_ face: GlobalSearchContent.Column.Face) -> UIFont {
        switch face {
        case .body: LedgerUI.font(LedgerType.body)
        case .strong: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits
        case .note: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits
        case .noteMedium: LedgerUI.font(LedgerType.note, .medium)
        case .mono: LedgerUI.mono(LedgerType.note)
        }
    }

    override var automationElements: [Any]? {
        get { labels }
        set {}
    }
}

/// 上一页, where it is, and 下一页; or one button for more.
@MainActor
private final class GlobalSearchPagesCell: GlobalSearchRowCell {
    private let row = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        row.alignment = .center
        row.distribution = .equalSpacing
        row.spacing = 8
        hold(row)
    }

    required init?(coder: NSCoder) { nil }

    func show(index: Int, back: Bool, forward: Bool, insets: NSDirectionalEdgeInsets, turn: @escaping (Int) -> Void) {
        let label = LedgerUI.label(String(localized: "第 \(index + 1) 页"), font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        label.textAlignment = .center
        fill([button(String(localized: "上一页"), enabled: back) { turn(-1) }, label,
              button(String(localized: "下一页"), enabled: forward) { turn(1) }], insets: insets)
    }

    func showMore(insets: NSDirectionalEdgeInsets, more: @escaping () -> Void) {
        fill([button(String(localized: "显示更多流水"), enabled: true, action: more)], insets: insets)
    }

    private func fill(_ views: [UIView], insets: NSDirectionalEdgeInsets) {
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach { row.addArrangedSubview($0) }
        fit(insets)
    }

    private func button(_ title: String, enabled: Bool, action: @escaping () -> Void) -> UIButton {
        let button = LedgerUI.quiet(title, action: action)
        button.isEnabled = enabled
        return button
    }
}

extension LedgerUI {
    /// `BalancedAmount` with a smaller, quieter symbol before the figure.
    static func amount(_ minorUnits: Int, _ currency: String, size: CGFloat, currencyScale: CGFloat,
                       token: LedgerThemeToken = .ink) -> NSAttributedString {
        let text = NSMutableAttributedString(string: MoneyText.currencySymbol(for: currency), attributes: [
            .font: font(size * currencyScale), .foregroundColor: UIColor.ledgerThemed(.meta),
        ])
        text.append(NSAttributedString(string: MoneyText.format(minorUnits: abs(minorUnits), currency: currency, showsCurrency: false), attributes: [
            .font: font(size).ledgerMonospacedDigits, .foregroundColor: UIColor.ledgerThemed(token),
        ]))
        return text
    }
}
#endif
