#if os(iOS)
import SwiftUI
import UIKit

// What the BQL page draws: the query being written, the queries run before,
// and what each one found.

// MARK: - The query and its history

/// The editor and the history: beside each other on a wide page, else one
/// under the other.
struct LedgerUIQueryDesk: LedgerUIFormContent {
    var editor: LedgerUIQueryEditor
    var history: LedgerUIQueryHistory
    var wide: Bool

    func makeContentView() -> any UIView & UIContentView { DeskView(self) }

    private final class DeskView: LedgerUIFormContentView<LedgerUIQueryDesk>, LedgerUIFormWriting {
        private var editor: (any UIView & UIContentView)!
        private var history: (any UIView & UIContentView)!
        var writing: UIView? { (editor as? any LedgerUIFormWriting)?.writing }
        var caret: CGRect? { (editor as? any LedgerUIFormWriting)?.caret }

        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            (configuration as? LedgerUIQueryDesk)?.wide == content.wide
        }

        override func build() {
            editor = content.editor.makeContentView()
            history = content.history.makeContentView()
            if content.wide { history.widthAnchor.constraint(equalToConstant: 304).isActive = true }
            pin(LedgerUI.stack([editor, history], axis: content.wide ? .horizontal : .vertical, spacing: LedgerSpace.card,
                               alignment: content.wide ? .top : .fill), .zero)
        }

        override func fill() { rebind() }

        override func rebind() {
            editor.configuration = content.editor
            history.configuration = content.history
        }
    }
}

struct LedgerUIQueryEditor: LedgerUIFormContent {
    var text: String
    var count: String
    /// More than can be run.
    var long: Bool
    var running: Bool
    var enabled: Bool
    var change: LedgerUIFormAction<String>
    var run: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { EditorView(self) }

    private final class EditorView: LedgerUIFormContentView<LedgerUIQueryEditor>, LedgerUIFormWriting, UITextViewDelegate {
        private let count = FlowLabel()
        private let title = UILabel()
        private let button = LedgerUIEntryControl(shrinks: true)
        private let word = UILabel()
        private let play = LedgerUI.symbol("play.fill", size: 11, weight: .semibold, color: .ledgerThemed(.onFill))
        private let wheel = UIActivityIndicatorView(style: .medium)
        private let editor = UITextView()
        var writing: UIView? { editor.isFirstResponder ? editor : nil }
        var caret: CGRect? { editor.selectedTextRange.map { editor.caretRect(for: $0.end) } }

        override func build() {
            for label in [title, count] { label.numberOfLines = 0 }
            wheel.color = .ledgerThemed(.onFill)
            // Where the two do not fit, the button's word breaks and the title does not.
            word.numberOfLines = 0
            title.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            count.setContentCompressionResistancePriority(.init(300), for: .horizontal)
            let ground = LedgerUIWell(color: .ledgerThemed(.fill), radius: nil)
            let words = LedgerUI.stack([wheel, play, word], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
            words.translatesAutoresizingMaskIntoConstraints = false
            ground.addSubview(words)
            NSLayoutConstraint.activate([
                words.leadingAnchor.constraint(equalTo: ground.leadingAnchor, constant: LedgerSpace.card),
                words.trailingAnchor.constraint(equalTo: ground.trailingAnchor, constant: -LedgerSpace.card),
                words.centerYAnchor.constraint(equalTo: ground.centerYAnchor),
                words.topAnchor.constraint(greaterThanOrEqualTo: ground.topAnchor),
                ground.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            ])
            button.hold(ground)
            button.tap = { [weak self] in
                LedgerFeedback.light()
                self?.content.run.run(())
            }
            button.accessibilityIdentifier = "bql-run-all"
            word.setContentHuggingPriority(.required, for: .horizontal)
            // No wider than its word: the rest is the title's.
            let tight = button.widthAnchor.constraint(equalToConstant: 0)
            tight.priority = .init(260)
            tight.isActive = true
            let names = LedgerUI.stack([title, count], spacing: 2)
            for label in [title, count] { label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal) }
            let head = LedgerUI.stack([names, button], axis: .horizontal, spacing: LedgerSpace.medium * 2, alignment: .center)

            editor.isScrollEnabled = false
            editor.backgroundColor = .clear
            editor.textColor = .ledgerThemed(.ink)
            editor.autocapitalizationType = .none
            editor.autocorrectionType = .no
            editor.delegate = self
            editor.accessibilityIdentifier = "bql-editor"
            editor.accessibilityLabel = String(localized: "BQL 查询编辑器")
            editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 196 - 2 * LedgerSpace.small).isActive = true

            let hint = LedgerUI.label(String(localized: "⌘ Return 运行全部语句。支持 AND / OR / NOT、IN、BETWEEN、正则、DISTINCT 与 HAVING。"),
                                      font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
            func box(_ view: UIView, _ across: CGFloat, _ down: CGFloat, line: CGFloat = 0) -> UIView {
                LedgerUI.padded(view, UIEdgeInsets(top: down, left: across, bottom: down + line, right: across))
            }
            let first = box(head, LedgerSpace.card, LedgerSpace.card, line: 0.5), second = box(editor, LedgerSpace.medium, LedgerSpace.small, line: 0.5)
            let card = LedgerUIListCard([first, second, box(hint, LedgerSpace.card, LedgerSpace.card)])
            LedgerUIFormLine.under(first, in: card)
            LedgerUIFormLine.under(second, in: card)
            pin(card, .zero)
        }

        override func fill() {
            LedgerUI.set(title, String(localized: "查询编辑器"), font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(count, content.count, font: LedgerUI.font(LedgerType.note, .medium).ledgerMonospacedDigits,
                         color: .ledgerThemed(content.long ? .expense : .secondary))
            LedgerUI.set(word, content.running ? String(localized: "运行中") : String(localized: "全部运行"),
                         font: LedgerUI.font(LedgerType.note, .semibold), color: .ledgerThemed(.onFill))
            play.isHidden = content.running
            wheel.isHidden = !content.running
            if content.running { wheel.startAnimating() } else { wheel.stopAnimating() }
            button.isEnabled = content.enabled && !content.running
            button.subviews.first?.alpha = content.enabled ? 1 : 0.48
            button.accessibilityLabel = word.text
            button.accessibilityTraits = button.isEnabled ? .button : [.button, .notEnabled]
            editor.font = LedgerUI.mono(LedgerType.note)
            rebind()
        }

        /// Setting the same words would move the caret.
        override func rebind() {
            if editor.markedTextRange == nil, editor.text != content.text { editor.text = content.text }
        }

        func textViewDidChange(_ textView: UITextView) {
            content.change.run(textView.text)
            // The card grows first, then the line being written comes into sight.
            DispatchQueue.main.async { [weak self] in self?.follow() }
        }

        private func follow() {
            var page = superview
            while let view = page, !(view is UIScrollView) { page = view.superview }
            guard let page = page as? UIScrollView, let caret, editor.isFirstResponder else { return }
            page.layoutIfNeeded()
            page.scrollRectToVisible(editor.convert(caret, to: page).insetBy(dx: 0, dy: -4), animated: false)
        }
    }
}

/// The queries run before, or some to begin with.
struct LedgerUIQueryHistory: LedgerUIFormContent {
    struct Line: Equatable {
        var id: String
        var title: String
        var query: String
        /// When it was run; nil for an example, which has no menu either.
        var note: String?
        /// Something is being done to it.
        var busy = false
    }

    enum Deed { case run, rename, delete }

    var title: String
    var count: String?
    var loading: Bool
    var failure: String?
    var lines: [Line]
    var enabled: Bool
    var choose: LedgerUIFormAction<Int>
    var act: LedgerUIFormAction<(Int, Deed)>

    func makeContentView() -> any UIView & UIContentView { HistoryView(self) }

    private final class HistoryView: LedgerUIFormContentView<LedgerUIQueryHistory> {
        private let column = UIStackView()

        override func build() {
            column.axis = .vertical
            pin(column, .zero)
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            column.addArrangedSubview(LedgerUIListLabel(content.title, trailing: content.count))
            var rows: [UIView] = []
            if content.loading {
                rows.append(LedgerUI.padded(LedgerUI.waiting(String(localized: "正在加载查询历史")), around))
            } else {
                if let failure = content.failure {
                    rows.append(LedgerUI.padded(LedgerUI.label(failure, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.expense)), around))
                }
                rows += content.lines.enumerated().map { row($0.offset, $0.element) }
            }
            let card = LedgerUIListCard(rows)
            for row in rows.dropLast() {
                let line = UIView()
                line.backgroundColor = .ledgerThemed(.rule)
                line.isUserInteractionEnabled = false
                line.translatesAutoresizingMaskIntoConstraints = false
                card.addSubview(line)
                NSLayoutConstraint.activate([
                    line.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: LedgerSpace.card),
                    line.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -LedgerSpace.card),
                    line.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                    line.heightAnchor.constraint(equalToConstant: 0.5),
                ])
            }
            column.addArrangedSubview(card)
        }

        private var around: UIEdgeInsets {
            UIEdgeInsets(top: LedgerSpace.card, left: LedgerSpace.card, bottom: LedgerSpace.card, right: LedgerSpace.card)
        }

        private func row(_ index: Int, _ line: Line) -> UIView {
            let past = line.note != nil
            let title = LedgerUI.label(line.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: past ? 1 : 0)
            let query = LedgerUI.label(line.query, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.secondary), lines: 2)
            // The words' own style would cut the line without a mark.
            query.lineBreakMode = .byTruncatingTail
            let note = line.note.map {
                LedgerUI.label($0, font: LedgerUI.font(LedgerType.note, .medium).ledgerMonospacedDigits, color: .ledgerThemed(.secondary))
            }
            let words = LedgerUI.stack([title, query, note].compactMap { $0 }, spacing: 4)
            guard past else {
                let press = LedgerUIPressable()
                press.radius = 0
                press.hold(words, insets: around)
                press.words = [title, query]
                press.accessibilityLabel = String(localized: "使用示例：\(line.title)")
                press.onTap = { [weak self] in self?.content.choose.run(index) }
                return press
            }
            let press = ImportPress(shrinks: true)
            press.hold(words)
            press.words = [title, query, note].compactMap { $0 }
            press.accessibilityLabel = LedgerUI.spoken([line.title, line.query, line.note ?? ""])
            press.tap = { [weak self] in
                LedgerFeedback.light()
                self?.content.choose.run(index)
            }
            return LedgerUI.padded(LedgerUI.stack([press, menu(index, line)], axis: .horizontal, spacing: LedgerSpace.small, alignment: .top), around)
        }

        private func menu(_ index: Int, _ line: Line) -> UIView {
            func act(_ title: String, _ symbol: String, _ deed: Deed, _ attributes: UIMenuElement.Attributes = []) -> UIAction {
                UIAction(title: title, image: UIImage(systemName: symbol), attributes: attributes) { [weak self] _ in self?.content.act.run((index, deed)) }
            }
            let button = UIButton(type: .system)
            button.setImage(LedgerAgentRowType.symbol(line.busy ? "arrow.triangle.2.circlepath" : "ellipsis", size: 13, weight: .semibold), for: .normal)
            button.tintColor = .ledgerThemed(.ink)
            button.backgroundColor = LedgerUIPalette.well
            button.layer.cornerRadius = 20
            button.showsMenuAsPrimaryAction = true
            button.menu = UIMenu(children: [
                act(String(localized: "运行查询"), "play.fill", .run), act(String(localized: "重命名"), "pencil", .rename),
                act(String(localized: "删除"), "trash", .delete, .destructive),
            ])
            button.isEnabled = content.enabled && !line.busy
            button.accessibilityLabel = String(localized: "管理查询 \(line.title)")
            button.accessibilityIdentifier = "bql-history-menu-\(line.id)"
            button.setContentHuggingPriority(.required, for: .horizontal)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 40),
                button.heightAnchor.constraint(equalToConstant: 40),
            ])
            return button
        }
    }
}

/// Lines that break at the width they are given. A label beside others keeps
/// the first width it was measured at, and with it a wrong height.
private final class FlowLabel: UILabel {
    override func layoutSubviews() {
        super.layoutSubviews()
        if preferredMaxLayoutWidth != bounds.width { preferredMaxLayoutWidth = bounds.width }
    }
}

extension LedgerUI {
    /// `LedgerLoadingView`: SwiftUI's own, among UIKit's views.
    static func waiting(_ title: String) -> UIView {
        let view = UIHostingConfiguration { LedgerAgentHostedScene(content: LedgerLoadingView(title: title)) }.margins(.all, 0).makeContentView()
        view.backgroundColor = .clear
        return view
    }
}

// MARK: - A result

/// What a query found, as a table or a chart.
struct LedgerUIQueryResult: LedgerUIFormContent {
    struct Mode: Equatable {
        var title: String
        var symbol: String
        var enabled: Bool
    }

    enum Found: Equatable {
        case waiting
        case failed(String)
        case nothing
        case table
        /// Drawn by SwiftUI's charts.
        case chart(Int)
    }

    var id: UUID
    var number: Int
    var query: String
    var count: String?
    var modes: [Mode]
    var mode: Int
    var found: Found
    var result: BQLResult?
    var visible: Bool
    var wide: Bool
    var chart: (() -> AnyView)?
    var choose: LedgerUIFormAction<Int>

    /// A run's result does not change once it is there.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.number == rhs.number && lhs.query == rhs.query && lhs.count == rhs.count && lhs.modes == rhs.modes
            && lhs.mode == rhs.mode && lhs.found == rhs.found && lhs.visible == rhs.visible && lhs.wide == rhs.wide
    }

    func makeContentView() -> any UIView & UIContentView { ResultView(self) }

    private final class ResultView: LedgerUIFormContentView<LedgerUIQueryResult> {
        private let column = UIStackView()
        /// Kept from one kind of chart to the next, with the point chosen in it.
        private var chart: (any UIView & UIContentView)?

        override func build() {
            column.axis = .vertical
            let card = LedgerAgentCardSurface()
            card.clipsToBounds = true
            LedgerUIPins(column, in: card).set(.zero)
            pin(card, .zero)
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            let head = LedgerUI.padded(self.head(), UIEdgeInsets(top: LedgerSpace.medium, left: LedgerSpace.medium, bottom: LedgerSpace.medium + 0.5, right: LedgerSpace.medium))
            LedgerUIFormLine.under(head, in: head)
            column.addArrangedSubview(head)
            if let warnings = content.result?.warnings, !warnings.isEmpty { column.addArrangedSubview(notes(warnings)) }
            column.addArrangedSubview(body())
        }

        private func head() -> UIView {
            let title = LedgerUI.label(String(localized: "结果 \(content.number)"), font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            title.accessibilityIdentifier = "bql-result-\(content.number)"
            let query = FlowLabel()
            query.numberOfLines = 2
            LedgerUI.set(query, content.query, font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.secondary))
            query.lineBreakMode = .byTruncatingTail
            let words = LedgerUI.stack([title, query], spacing: 3)
            for label in [title, query] { label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal) }
            guard let count = content.count else { return words }
            let rows = LedgerUI.label(count, font: LedgerUI.font(LedgerType.note, .medium).ledgerMonospacedDigits, color: .ledgerThemed(.secondary))
            rows.setContentHuggingPriority(.required, for: .horizontal)
            rows.setContentCompressionResistancePriority(.defaultHigh - 2, for: .horizontal)
            let end = LedgerUI.stack([rows, buttons()], spacing: LedgerSpace.small, alignment: .trailing)
            // No wider than what is in it: the rest is the query's.
            let tight = end.widthAnchor.constraint(equalToConstant: 0)
            tight.priority = .defaultHigh - 1
            tight.isActive = true
            // In a plain view: next to a stack with lines of its own, a stack gets half the row.
            return LedgerUI.stack([words, LedgerUI.padded(end, .zero)], axis: .horizontal,
                                  spacing: LedgerSpace.medium, alignment: .top)
        }

        private func buttons() -> UIView {
            let row = LedgerUI.stack(content.modes.enumerated().map { index, mode in
                let on = index == content.mode
                let button = LedgerUIEntryControl(shrinks: true)
                let symbol = LedgerUI.symbol(mode.symbol, size: 11, weight: .semibold, color: .ledgerThemed(on ? .onMark : .secondary))
                symbol.contentMode = .center
                symbol.backgroundColor = on ? .ledgerThemed(.mark) : LedgerUIPalette.well
                symbol.alpha = mode.enabled ? 1 : 0.36
                button.hold(symbol)
                button.isEnabled = mode.enabled
                button.tap = { [weak self] in
                    LedgerFeedback.light()
                    self?.content.choose.run(index)
                }
                button.accessibilityLabel = mode.title
                if on { button.accessibilityTraits.insert(.selected) }
                if !mode.enabled { button.accessibilityTraits.insert(.notEnabled) }
                NSLayoutConstraint.activate([
                    button.widthAnchor.constraint(equalToConstant: 34),
                    button.heightAnchor.constraint(equalToConstant: 30),
                ])
                return button
            }, axis: .horizontal, spacing: 1)
            row.layer.cornerRadius = 15
            row.layer.cornerCurve = .continuous
            row.clipsToBounds = true
            return row
        }

        private func notes(_ warnings: [String]) -> UIView {
            let lines = LedgerUI.stack(warnings.map { warning in
                let dot = LedgerUIWell(color: .ledgerThemed(.ink), radius: 3)
                NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 6), dot.heightAnchor.constraint(equalToConstant: 6)])
                return LedgerUI.stack([
                    LedgerUI.padded(dot, UIEdgeInsets(top: 4, left: 0, bottom: 0, right: 0)),
                    LedgerUI.label(warning, font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.ink)),
                ], axis: .horizontal, spacing: LedgerSpace.small, alignment: .top)
            }, spacing: LedgerSpace.small)
            let box = LedgerUI.padded(lines, UIEdgeInsets(top: LedgerSpace.small, left: LedgerSpace.medium, bottom: LedgerSpace.small, right: LedgerSpace.medium))
            LedgerUIFormLine.under(box, in: box)
            return box
        }

        private func body() -> UIView {
            let around = UIEdgeInsets(top: LedgerSpace.card, left: LedgerSpace.card, bottom: LedgerSpace.card, right: LedgerSpace.card)
            if case .chart = content.found {} else { chart = nil }
            switch content.found {
            case .waiting:
                return LedgerUI.padded(LedgerUI.waiting(String(localized: "正在运行这条查询")), around)
            case let .failed(error):
                let words = LedgerAgentRowText()
                words.attributedText = NSAttributedString(string: error, attributes: [
                    .font: LedgerUI.font(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.ink),
                ])
                return LedgerUI.padded(line("exclamationmark.triangle.fill", .expense, words, alignment: .top), around)
            case .nothing:
                let words = LedgerUI.label(String(localized: "查询完成，没有返回行。"), font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.secondary))
                return LedgerUI.padded(line("tray", .ink, words, alignment: .center), around)
            case .table:
                guard let result = content.result else { return UIView() }
                return QueryTable(result, visible: content.visible, wide: content.wide)
            case .chart:
                guard let drawn = content.chart?() else { return UIView() }
                let configuration = UIHostingConfiguration { LedgerAgentHostedScene(content: drawn) }.margins(.all, 0)
                if let chart {
                    chart.configuration = configuration
                    return chart
                }
                let view = configuration.makeContentView()
                view.backgroundColor = .clear
                chart = view
                return view
            }
        }

        private func line(_ symbol: String, _ token: LedgerThemeToken, _ words: UIView, alignment: UIStackView.Alignment) -> UIView {
            let mark = LedgerUI.symbol(symbol, size: 17, color: .ledgerThemed(token))
            mark.setContentHuggingPriority(.required, for: .horizontal)
            mark.setContentCompressionResistancePriority(.required, for: .horizontal)
            return LedgerUI.stack([mark, words], axis: .horizontal, spacing: LedgerSpace.small, alignment: alignment)
        }
    }
}

// MARK: - The table

/// Columns that scroll sideways under their names. Only the rows in sight have
/// views, which move to others as the page scrolls.
@MainActor
private final class QueryTable: UIView, @preconcurrency UIEditMenuInteractionDelegate {
    private static let head: CGFloat = 36, row: CGFloat = 42
    private let result: BQLResult
    private let visible: Bool
    private let widths: [CGFloat]
    private let scroll = UIScrollView()
    private let sheet = UIView()
    private let names: Row
    private var rows: [Int: Row] = [:]
    private var spare: [Row] = []
    private var watching: [NSKeyValueObservation] = []
    private var menu: UIEditMenuInteraction!
    private var copied: String?

    init(_ result: BQLResult, visible: Bool, wide: Bool) {
        self.result = result
        self.visible = visible
        widths = result.columns.map { column in
            if column.isNumeric { return wide ? 144 : 104 }
            if column.isTimeDimension { return wide ? 120 : 80 }
            return wide ? 672 : 190
        }
        names = Row(widths: widths, columns: result.columns, font: Self.fitted(LedgerUI.mono(LedgerType.note, .medium)), color: .ledgerThemed(.secondary))
        super.init(frame: .zero)
        scroll.alwaysBounceVertical = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        scroll.addSubview(sheet)
        names.fill(result.columns.map(\.name), spoken: result.columns.map(\.name), ground: .ledgerThemed(.sunken), rule: .ledgerThemed(.ruleStrong))
        sheet.addSubview(names)
        accessibilityContainerType = .semanticGroup
        accessibilityLabel = String(localized: "BQL 查询结果表格，\(result.rowCount) 行")
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: Self.head + Self.row * CGFloat(result.rows.count)),
        ])
        menu = UIEditMenuInteraction(delegate: self)
        addInteraction(menu)
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(pressed)))
    }

    required init?(coder: NSCoder) { nil }

    /// The rows' heights are fixed, so their text stops growing here.
    private static func fitted(_ font: UIFont) -> UIFont { font.withSize(min(font.pointSize, LedgerType.note * 1.46)) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        watching = []
        guard window != nil else { return }
        var view = superview
        while let next = view {
            if let page = next as? UIScrollView {
                watching.append(page.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.showRows() } })
            }
            view = next.superview
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(widths.reduce(0, +), 320, bounds.width)
        let size = CGSize(width: width, height: bounds.height)
        if sheet.frame.size != size {
            sheet.frame = CGRect(origin: .zero, size: size)
            scroll.contentSize = size
            names.frame = CGRect(x: 0, y: 0, width: width, height: Self.head)
            for (index, row) in rows { row.frame = place(index) }
        }
        showRows()
    }

    private func place(_ index: Int) -> CGRect {
        CGRect(x: 0, y: Self.head + CGFloat(index) * Self.row, width: sheet.bounds.width, height: Self.row)
    }

    private func showRows() {
        guard let window, sheet.bounds.width > 0, !result.rows.isEmpty else { return }
        // A few more than are seen, so a quick scroll finds them there.
        let seen = convert(window.bounds, from: window).insetBy(dx: 0, dy: -6 * Self.row)
        let last = result.rows.count - 1
        let from = max(0, Int(((seen.minY - Self.head) / Self.row).rounded(.down))), to = min(last, Int(((seen.maxY - Self.head) / Self.row).rounded(.up)))
        let wanted = from <= to ? from...to : nil
        for (index, row) in rows where wanted?.contains(index) != true {
            row.isHidden = true
            spare.append(row)
            rows[index] = nil
        }
        guard let wanted else { return }
        for index in wanted where rows[index] == nil {
            let row = spare.popLast() ?? {
                let made = Row(widths: widths, columns: result.columns, font: nil, color: .ledgerThemed(.ink))
                sheet.addSubview(made)
                return made
            }()
            let texts = result.columns.indices.map { text(index, $0) }
            row.fill(texts, spoken: zip(result.columns, texts).map { $0.type == "money" && !visible ? String(localized: "金额已隐藏") : $1 },
                     ground: index.isMultiple(of: 2) ? .ledgerThemed(.sunken) : Self.stripe, rule: .ledgerThemed(.rule))
            row.frame = place(index)
            row.isHidden = false
            rows[index] = row
        }
    }

    private static let stripe = UIColor { traits in UIColor.ledgerThemed(.page).resolvedColor(with: traits).withAlphaComponent(0.54) }

    private func text(_ row: Int, _ column: Int) -> String {
        let cell = result.rows[row].indices.contains(column) ? result.rows[row][column] : .null
        switch result.columns[column].type {
        case "money":
            guard visible else { return "••••••" }
            return cell.numberValue.map(BQLNumberText.money) ?? cell.plainText
        case "number": return cell.numberValue.map(BQLNumberText.number) ?? cell.plainText
        default: return cell.plainText
        }
    }

    // MARK: Copying a cell

    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began else { return }
        let spot = press.location(in: sheet)
        let row = Int(((spot.y - Self.head) / Self.row).rounded(.down))
        guard spot.y >= Self.head, result.rows.indices.contains(row) else { return }
        var edge: CGFloat = 0
        for (column, width) in widths.enumerated() {
            edge += width
            guard spot.x < edge else { continue }
            let words = text(row, column)
            guard !words.isEmpty else { return }
            copied = words
            menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: press.location(in: self)))
            return
        }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        UIMenu(children: [UIAction(title: String(localized: "复制")) { [weak self] _ in
            if let copied = self?.copied { UIPasteboard.general.string = copied }
        }])
    }

    /// One line of cells, each as wide as its column.
    private final class Row: UIView {
        private let cells: [UILabel]
        private let widths: [CGFloat]
        private let line = UIView()

        init(widths: [CGFloat], columns: [BQLColumn], font: UIFont?, color: UIColor) {
            self.widths = widths
            cells = columns.map { column in
                let label = UILabel()
                label.font = font ?? QueryTable.fitted(LedgerUI.font(LedgerType.note, column.isNumeric ? .medium : .regular)).ledgerMonospacedDigits
                label.textColor = color
                label.textAlignment = column.isNumeric ? .right : .left
                label.lineBreakMode = .byTruncatingTail
                return label
            }
            super.init(frame: .zero)
            for cell in cells { addSubview(cell) }
            addSubview(line)
        }

        required init?(coder: NSCoder) { nil }

        func fill(_ texts: [String], spoken: [String], ground: UIColor, rule: UIColor) {
            for (index, cell) in cells.enumerated() {
                cell.text = texts[index]
                cell.accessibilityLabel = spoken[index]
            }
            backgroundColor = ground
            line.backgroundColor = rule
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            var edge: CGFloat = 0
            for (cell, width) in zip(cells, widths) {
                cell.frame = CGRect(x: edge + LedgerSpace.medium, y: 0, width: max(0, width - 2 * LedgerSpace.medium), height: bounds.height)
                edge += width
            }
            line.frame = CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5)
        }
    }
}
#endif
