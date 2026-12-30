#if os(iOS)
import SwiftUI
import UIKit

// What a report is made of, in UIKit: its totals in a grid, its charts (Swift
// Charts, hosted), and tables of names, amounts and shares; in two columns of
// sections where the page is wide.

// MARK: - Contents in contents

/// One content among others, each found again by its id.
struct LedgerUIReportPart: Equatable {
    var id: String
    var content: any LedgerUIFormContent

    init(_ id: String, _ content: any LedgerUIFormContent) {
        self.id = id
        self.content = content
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.content.same(as: rhs.content) }
}

/// Contents one under another. A view stays while its content is there.
@MainActor
private final class ReportStack: UIStackView {
    private var views: [String: any UIView & UIContentView] = [:]

    init() {
        super.init(frame: .zero)
        axis = .vertical
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ parts: [LedgerUIReportPart]) {
        var kept: [String: any UIView & UIContentView] = [:]
        for (index, part) in parts.enumerated() where kept[part.id] == nil {
            let view: any UIView & UIContentView
            if let old = views[part.id], old.supports(part.content) {
                old.configuration = part.content
                view = old
            } else {
                view = part.content.makeContentView()
            }
            kept[part.id] = view
            let place = min(index, arrangedSubviews.count)
            if arrangedSubviews.firstIndex(of: view) != place { insertArrangedSubview(view, at: place) }
        }
        for view in arrangedSubviews where !kept.values.contains(where: { $0 === view }) { view.removeFromSuperview() }
        views = kept
    }
}

/// Sections one under another, all in one: they keep their views while they are
/// out of sight. With `trailing`, two columns of them, for an iPad or a Mac.
struct LedgerUIReportColumns: LedgerUIFormContent, LedgerUIInsetContent {
    var leading: [LedgerUIReportPart]
    var trailing: [LedgerUIReportPart]?
    var spacing: CGFloat = 8
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { ColumnsView(self) }

    private final class ColumnsView: LedgerUIInsetContentView<LedgerUIReportColumns> {
        private let leading = ReportStack()
        private let trailing = ReportStack()

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            super.supports(configuration) && ((configuration as? LedgerUIReportColumns)?.trailing == nil) == (content.trailing == nil)
        }

        override func build() {
            guard content.trailing != nil else { return pin(leading, content.insets) }
            let row = LedgerUI.stack([leading, trailing], axis: .horizontal, spacing: content.spacing, alignment: .top)
            row.distribution = .fillEqually
            pin(row, content.insets)
        }

        override func fill() {
            leading.show(content.leading)
            trailing.show(content.trailing ?? [])
        }

        override func rebind() { fill() }
    }
}

/// Another content set in from the sides, over a hairline.
struct LedgerUIReportInset: LedgerUIFormContent, LedgerUIInsetContent {
    var part: LedgerUIReportPart
    /// Between the hairline's ends and the content.
    var side: CGFloat = LedgerSpace.page
    var ruled = true
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { InsetView(self) }

    private final class InsetView: LedgerUIInsetContentView<LedgerUIReportInset> {
        private let held = ReportStack()

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard super.supports(configuration), let next = configuration as? LedgerUIReportInset else { return false }
            return next.side == content.side && next.ruled == content.ruled
        }

        override func build() {
            let box = LedgerUI.padded(held, UIEdgeInsets(top: 0, left: content.side, bottom: 0, right: content.side))
            pin(box, content.insets)
            if content.ruled { ReportRule.foot(box, in: self) }
        }

        override func fill() { held.show([content.part]) }
        override func rebind() { fill() }
    }
}

// MARK: - Parts

@MainActor
private enum ReportRule {
    static func head(_ view: UIView, in box: UIView) { draw(on: view, in: box, foot: false) }
    static func foot(_ view: UIView, in box: UIView) { draw(on: view, in: box, foot: true) }

    private static func draw(on view: UIView, in box: UIView, foot: Bool) {
        let line = LedgerUIRule()
        line.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            foot ? line.bottomAnchor.constraint(equalTo: view.bottomAnchor) : line.topAnchor.constraint(equalTo: view.topAnchor),
        ])
    }
}

/// A row that can be tapped: it only dims, and UI tests find its words.
@MainActor
private final class ReportPress: LedgerUIEntryControl {
    var words: [UILabel] = []

    override var automationElements: [Any]? {
        get { words.filter { !$0.isHidden } }
        set { super.automationElements = newValue }
    }
}

/// Words read as one, whose texts UI tests still find by themselves.
@MainActor
private final class ReportWords: UIView {
    private let words: [UILabel]

    init(_ view: UIView, words: [UILabel]) {
        self.words = words
        super.init(frame: .zero)
        LedgerUIPins(view, in: self).set(.zero)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    required init?(coder: NSCoder) { nil }

    override var automationElements: [Any]? {
        get { words.filter { !$0.isHidden } }
        set { super.automationElements = newValue }
    }
}

// MARK: - Totals

/// A few figures side by side, or two and two, between hairlines.
struct LedgerUIReportMetrics: LedgerUIFormContent, LedgerUIInsetContent {
    struct Metric: Equatable {
        var title: String
        var amount: String
        var token = LedgerThemeToken.ink
        var note: String
    }

    var metrics: [Metric]
    /// How many stand in a row.
    var across: Int
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { MetricsView(self) }

    private final class MetricsView: LedgerUIInsetContentView<LedgerUIReportMetrics> {
        private var cells: [(title: UILabel, amount: UILabel, note: UILabel, box: ReportWords)] = []

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard super.supports(configuration), let next = configuration as? LedgerUIReportMetrics else { return false }
            return next.across == content.across && next.metrics.count == content.metrics.count
        }

        override func build() {
            let rows = UIStackView()
            rows.axis = .vertical
            for start in stride(from: 0, to: content.metrics.count, by: content.across) {
                let row = UIStackView()
                row.distribution = .fillEqually
                let end = min(start + content.across, content.metrics.count)
                for index in start..<end {
                    let cell = make()
                    row.addArrangedSubview(cell)
                    guard index < end - 1 else { continue }
                    let line = LedgerUIWell(color: .ledgerThemed(.rule), radius: 0)
                    line.translatesAutoresizingMaskIntoConstraints = false
                    cell.addSubview(line)
                    NSLayoutConstraint.activate([
                        line.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                        line.topAnchor.constraint(equalTo: cell.topAnchor),
                        line.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
                        line.widthAnchor.constraint(equalToConstant: 1),
                    ])
                }
                rows.addArrangedSubview(row)
            }
            pin(rows, content.insets)
            for row in rows.arrangedSubviews { ReportRule.head(row, in: self) }
        }

        private func make() -> UIView {
            let title = UILabel(), amount = UILabel(), note = UILabel()
            amount.adjustsFontSizeToFitWidth = true
            amount.minimumScaleFactor = 0.6
            note.numberOfLines = 0
            title.numberOfLines = 0
            let column = LedgerUI.stack([title, amount, note], spacing: 7)
            let page = LedgerSpace.page
            let box = ReportWords(LedgerUI.padded(column, UIEdgeInsets(top: 16, left: page, bottom: 16, right: page)), words: [title, amount, note])
            cells.append((title, amount, note, box))
            return box
        }

        override func fill() {
            let small = LedgerUI.font(LedgerType.note)
            for (cell, metric) in zip(cells, content.metrics) {
                LedgerUI.set(cell.title, metric.title, font: small, color: .ledgerThemed(.meta))
                LedgerUI.set(cell.amount, metric.amount, font: LedgerAgentRowType.font(LedgerType.title, .medium, relativeTo: .title2).ledgerMonospacedDigits,
                             color: .ledgerThemed(metric.token), tracking: -0.44)
                LedgerUI.set(cell.note, metric.note, font: small, color: .ledgerThemed(.meta))
                cell.box.accessibilityLabel = LedgerUI.spoken([metric.title, metric.amount, metric.note])
            }
        }
    }
}

// MARK: - Headings and words

/// A section's name with a quiet word at the end, under a hairline.
struct LedgerUIReportHeading: LedgerUIFormContent, LedgerUIInsetContent {
    var title: String
    var aside: String
    var ruled = true
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { HeadingView(self) }

    private final class HeadingView: LedgerUIInsetContentView<LedgerUIReportHeading> {
        private let title = UILabel()
        private let aside = UILabel()
        private var words: ReportWords!

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            super.supports(configuration) && (configuration as? LedgerUIReportHeading)?.ruled == content.ruled
        }

        override func build() {
            title.numberOfLines = 0
            aside.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = LedgerUI.stack([title, LedgerUI.spacer(), aside], axis: .horizontal, spacing: 7, alignment: .firstBaseline)
            let page = LedgerSpace.page
            words = ReportWords(LedgerUI.padded(row, UIEdgeInsets(top: 26, left: page, bottom: 10, right: page)), words: [title, aside])
            words.accessibilityTraits = .header
            pin(words, content.insets)
            if content.ruled { ReportRule.head(words, in: self) }
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(aside, content.aside, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            words.accessibilityLabel = LedgerUI.spoken([content.title, content.aside])
        }
    }
}

/// The two sides of a table, the chosen one over a line of ink.
struct LedgerUIReportTabs: LedgerUIFormContent, LedgerUIInsetContent {
    var titles: [String]
    var chosen: Int
    var insets: NSDirectionalEdgeInsets
    var choose: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { TabsView(self) }

    private final class TabsView: LedgerUIInsetContentView<LedgerUIReportTabs> {
        private var tabs: [(press: ReportPress, title: UILabel, line: UIView)] = []

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            super.supports(configuration) && (configuration as? LedgerUIReportTabs)?.titles.count == content.titles.count
        }

        override func build() {
            tabs = content.titles.indices.map { index in
                let press = ReportPress(), title = UILabel(), line = LedgerUIWell(color: .ledgerThemed(.ink), radius: 0)
                title.setContentCompressionResistancePriority(.required, for: .horizontal)
                press.words = [title]
                press.hold(title, centered: true)
                line.isUserInteractionEnabled = false
                line.translatesAutoresizingMaskIntoConstraints = false
                press.addSubview(line)
                NSLayoutConstraint.activate([
                    press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                    line.leadingAnchor.constraint(equalTo: press.leadingAnchor),
                    line.trailingAnchor.constraint(equalTo: press.trailingAnchor),
                    line.bottomAnchor.constraint(equalTo: press.bottomAnchor),
                    line.heightAnchor.constraint(equalToConstant: 2),
                ])
                press.tap = { [weak self] in self?.content.choose.run(index) }
                return (press, title, line)
            }
            let row = LedgerUI.stack(tabs.map(\.press) + [LedgerUI.spacer()], axis: .horizontal, spacing: 22)
            let page = LedgerSpace.page
            let box = LedgerUI.padded(row, UIEdgeInsets(top: 0, left: page, bottom: 0, right: page))
            pin(box, content.insets)
            ReportRule.foot(box, in: self)
        }

        override func fill() {
            for (index, tab) in tabs.enumerated() {
                let on = index == content.chosen
                LedgerUI.set(tab.title, content.titles[index], font: LedgerUI.font(LedgerType.body, on ? .semibold : .regular),
                             color: .ledgerThemed(on ? .ink : .meta))
                tab.line.isHidden = !on
                tab.press.accessibilityLabel = content.titles[index]
                tab.press.accessibilityTraits = on ? [.button, .selected] : .button
            }
        }
    }
}

/// A line of words that does something: words alone, or across the page with
/// an arrow that points on, or down once it is open.
struct LedgerUIReportLink: LedgerUIFormContent, LedgerUIInsetContent {
    enum Look: Equatable {
        case words
        case onward
        case fold(open: Bool)
    }

    var title: String
    var look: Look
    var identifier: String?
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { LinkView(self) }

    private final class LinkView: LedgerUIInsetContentView<LedgerUIReportLink> {
        private let press = ReportPress()
        private let title = UILabel()
        private var arrow: UIImageView?

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard super.supports(configuration), let next = configuration as? LedgerUIReportLink else { return false }
            return switch (next.look, content.look) {
            case (.words, .words), (.onward, .onward), (.fold, .fold): true
            default: false
            }
        }

        override func build() {
            title.numberOfLines = 0
            press.words = [title]
            press.tap = { [weak self] in self?.content.tap.run(()) }
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            let page = LedgerSpace.page
            switch content.look {
            case .words:
                press.hold(title, centered: true)
                let row = LedgerUI.stack([press, LedgerUI.spacer()], axis: .horizontal)
                pin(LedgerUI.padded(row, UIEdgeInsets(top: 0, left: page, bottom: 0, right: page)), content.insets)
            case .onward, .fold:
                let fold = content.look != .onward
                let arrow = fold ? LedgerUI.symbol("chevron.right", size: 11, weight: .semibold, color: .ledgerThemed(.edge)) : LedgerUI.chevron()
                self.arrow = arrow
                let row = LedgerUI.stack([title, LedgerUI.spacer(), arrow], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
                let pad: CGFloat = fold ? 13 : 0
                press.hold(row, NSDirectionalEdgeInsets(top: pad, leading: page, bottom: pad, trailing: page), centered: true)
                pin(press, content.insets)
                if fold { ReportRule.head(press, in: self) }
            }
        }

        override func fill() {
            if case let .fold(open) = content.look {
                LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
                arrow?.transform = open ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
                press.accessibilityValue = open ? String(localized: "已展开") : String(localized: "已收起")
            } else {
                LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.ink))
            }
            press.accessibilityLabel = content.title
            press.accessibilityIdentifier = content.identifier
        }
    }
}

// MARK: - Charts

/// A chart of Swift Charts', or why there is none. `chart` is made again only
/// when one of the values that tell it apart changes.
struct LedgerUIReportChart<Key: Equatable>: LedgerUIFormContent, LedgerUIInsetContent {
    /// All the chart is drawn from.
    var key: Key
    var height: CGFloat
    var insets: NSDirectionalEdgeInsets
    var chart: (Key) -> AnyView

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key && lhs.height == rhs.height && lhs.insets == rhs.insets }

    func makeContentView() -> any UIView & UIContentView { LedgerUIReportChartView(self) }

    fileprivate var hosted: UIHostingConfiguration<AnyView, EmptyView> {
        UIHostingConfiguration { AnyView(chart(key).frame(height: height)) }.margins(.all, 0)
    }
}

@MainActor
private final class LedgerUIReportChartView<Key: Equatable>: LedgerUIInsetContentView<LedgerUIReportChart<Key>> {
    private var plot: (any UIView & UIContentView)?

    override func build() {
        let plot = content.hosted.makeContentView()
        plot.backgroundColor = .clear
        self.plot = plot
        pin(plot, content.insets)
    }

    override func fill() { plot?.configuration = content.hosted }
}

/// What a chart's colours stand for, and how it was added up.
struct LedgerUIReportKeys: LedgerUIFormContent, LedgerUIInsetContent {
    struct Entry: Equatable {
        var title: String
        var token: LedgerThemeToken
    }

    var entries: [Entry]
    var note: String
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { KeysView(self) }

    private final class KeysView: LedgerUIInsetContentView<LedgerUIReportKeys> {
        private let row = UIStackView()
        private let note = UILabel()

        override func build() {
            row.spacing = LedgerSpace.page
            note.numberOfLines = 0
            let column = LedgerUI.stack([LedgerUI.stack([row, LedgerUI.spacer()], axis: .horizontal), note], spacing: 6)
            let page = LedgerSpace.page
            pin(LedgerUI.padded(column, UIEdgeInsets(top: 10, left: page, bottom: 4, right: page)), content.insets)
        }

        override func fill() {
            for view in row.arrangedSubviews { view.removeFromSuperview() }
            for entry in content.entries {
                let mark = LedgerUIWell(color: .ledgerThemed(entry.token), radius: 0)
                NSLayoutConstraint.activate([mark.widthAnchor.constraint(equalToConstant: 9), mark.heightAnchor.constraint(equalToConstant: 9)])
                let title = LedgerUI.label(entry.title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)
                row.addArrangedSubview(LedgerUI.stack([mark, title], axis: .horizontal, spacing: 6, alignment: .center))
            }
            LedgerUI.set(note, content.note, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        }
    }
}

// MARK: - Tables

/// A line of a table: a name, maybe over a quieter one, then its figures.
struct LedgerUIReportLine: LedgerUIFormContent, LedgerUIInsetContent {
    struct Figure: Equatable {
        var text: String
        var token = LedgerThemeToken.ink
        var size = LedgerType.body
        var strong = true
        /// A column of its own, as wide on every line.
        var width: CGFloat?
    }

    enum Look: Equatable {
        case plain
        /// The sum, on a band.
        case total
        /// Quieter, for the figures behind a chart.
        case data
    }

    var title: String
    var caption: String?
    /// The caption is an account's name.
    var mono = false
    var figures: [Figure]
    var look = Look.plain
    /// Over and under the words, and before them.
    var pad: CGFloat = 11
    var indent: CGFloat = 0
    var least: CGFloat = 0
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { LineView(self) }

    private final class LineView: LedgerUIInsetContentView<LedgerUIReportLine> {
        private let title = UILabel()
        private let caption = UILabel()
        private var figures: [UILabel] = []
        private var press: ReportPress?
        private var words: ReportWords?
        /// In large text the name has a line of its own, or there is no room for it.
        private lazy var stacked = large
        private var large: Bool {
            content.figures.contains { $0.width != nil } && traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        }

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard super.supports(configuration), let next = configuration as? LedgerUIReportLine else { return false }
            return stacked == large && next.look == content.look && next.pad == content.pad && next.indent == content.indent && next.least == content.least
                && next.figures.map(\.width) == content.figures.map(\.width) && (next.tap == nil) == (content.tap == nil)
                && (next.caption == nil) == (content.caption == nil)
        }

        override func build() {
            for label in [title, caption] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            figures = content.figures.map { figure in
                let label = UILabel()
                label.setContentHuggingPriority(.required, for: .horizontal)
                if let width = figure.width {
                    // Wider in large text, rather than cut its percentage short.
                    label.widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true
                    label.setContentCompressionResistancePriority(.required, for: .horizontal)
                } else {
                    label.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
                }
                return label
            }
            let names: UIView = content.caption == nil ? title : LedgerUI.stack([title, caption], spacing: content.figures.isEmpty ? 3 : 2)
            names.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            var row = LedgerUI.stack([stacked ? LedgerUI.spacer() : names] + figures, axis: .horizontal, spacing: content.look == .data ? 12 : 8,
                                     alignment: .firstBaseline)
            if stacked {
                title.numberOfLines = 2
                row = LedgerUI.stack([names, row], spacing: 2)
            } else if !figures.isEmpty {
                // Never closer to the name than two gaps.
                row.setCustomSpacing(content.look == .data ? 24 : 16, after: names)
            }
            let page = LedgerSpace.page
            let sides = NSDirectionalEdgeInsets(top: content.pad, leading: page + content.indent, bottom: content.pad, trailing: page)
            let labels = [title, caption] + figures
            if content.tap != nil {
                let press = ReportPress()
                press.words = labels
                press.hold(row, sides, centered: true)
                press.tap = { [weak self] in self?.content.tap?.run(()) }
                self.press = press
                pin(press, content.insets, least: content.least)
                ReportRule.foot(press, in: self)
            } else {
                let box = ReportWords(LedgerUI.padded(row, UIEdgeInsets(top: sides.top, left: sides.leading, bottom: sides.bottom, right: page)),
                                      words: labels)
                words = box
                pin(box, content.insets, least: content.least)
                if content.look == .total { box.backgroundColor = .ledgerThemed(.sunken) } else { ReportRule.foot(box, in: self) }
            }
        }

        override func fill() {
            let total = content.look == .total, body = LedgerType.body
            LedgerUI.set(title, content.title, font: LedgerUI.font(body, total ? .semibold : .regular),
                         color: .ledgerThemed(content.look == .data ? .secondary : .ink))
            caption.isHidden = content.caption == nil
            LedgerUI.set(caption, content.caption ?? "", font: content.mono ? LedgerUI.mono(LedgerType.note) : LedgerUI.font(LedgerType.note),
                         color: .ledgerThemed(.meta))
            for (label, figure) in zip(figures, content.figures) {
                let weight: UIFont.Weight = total ? .semibold : figure.strong ? .medium : .regular
                LedgerUI.set(label, figure.text, font: LedgerUI.font(figure.size, weight).ledgerMonospacedDigits, color: .ledgerThemed(figure.token))
                label.textAlignment = .right
            }
            let spoken = LedgerUI.spoken([content.title, content.caption ?? ""] + content.figures.map(\.text))
            press?.accessibilityLabel = spoken
            words?.accessibilityLabel = spoken
        }
    }
}

/// `LedgerLoadingView` among the contents of a page.
struct LedgerUIReportLoading: LedgerUIFormContent, LedgerUIInsetContent {
    var title: String
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { LoadingView(self) }

    private final class LoadingView: LedgerUIInsetContentView<LedgerUIReportLoading> {
        override func build() {
            let view = UIHostingConfiguration { LedgerLoadingView(title: content.title) }.margins(.all, 0).makeContentView()
            view.backgroundColor = .clear
            pin(view, content.insets)
        }
    }
}
#endif
