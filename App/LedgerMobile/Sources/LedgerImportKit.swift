#if os(iOS)
import SwiftUI
import UIKit

// What 导入 is made of, in UIKit: what waits for the person, a tile per
// channel, the archived bills, and where each app exports its own.

/// A row or a tile that can be tapped; UI tests find its words.
@MainActor
final class ImportPress: LedgerUIEntryControl {
    var words: [UILabel] = []

    /// Drawn quieter, and deaf, while it cannot be used.
    func allow(_ allowed: Bool) {
        isEnabled = allowed
        alpha = allowed ? 1 : 0.5
        accessibilityTraits = allowed ? .button : [.button, .notEnabled]
    }

    override var automationElements: [Any]? {
        get { words }
        set { super.automationElements = newValue }
    }
}

/// Words read as one, whose texts UI tests still find by themselves.
@MainActor
final class ImportWords: UIView {
    private let words: [UILabel]

    init(_ view: UIView, words: [UILabel], identifier: String? = nil) {
        self.words = words
        super.init(frame: .zero)
        LedgerUIPins(view, in: self).set(.zero)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityIdentifier = identifier
        accessibilityLabel = LedgerUI.spoken(words.map { $0.text ?? "" })
    }

    required init?(coder: NSCoder) { nil }

    override var automationElements: [Any]? {
        get { words }
        set { super.automationElements = newValue }
    }
}

/// A 4pt bar, on the grey of a card or the page, filled as far as `progress`.
@MainActor
final class ImportBar: UIView {
    init(_ progress: Double, token: LedgerThemeToken, ground: LedgerThemeToken = .edge) {
        super.init(frame: .zero)
        let track = LedgerUIWell(color: .ledgerThemed(ground), radius: 2), mark = LedgerUIWell(color: .ledgerThemed(token), radius: nil)
        for view in [track, mark] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.topAnchor.constraint(equalTo: topAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 4),
            track.trailingAnchor.constraint(equalTo: trailingAnchor),
            mark.widthAnchor.constraint(equalTo: widthAnchor, multiplier: max(0.0001, min(1, progress))),
        ])
    }

    required init?(coder: NSCoder) { nil }
}

/// A line made smaller until it fits, and no higher than it is then.
@MainActor
private final class ImportFit: UILabel {
    private let full: UIFont
    private let least: CGFloat

    init(_ text: String, font: UIFont, color: UIColor, least: CGFloat) {
        full = font
        self.least = least
        super.init(frame: .zero)
        numberOfLines = 1
        LedgerUI.set(self, text, font: font, color: color)
    }

    required init?(coder: NSCoder) { nil }

    /// As wide as the whole line, so that it grows again where there is room.
    override var intrinsicContentSize: CGSize {
        CGSize(width: ceil(((text ?? "") as NSString).size(withAttributes: [.font: full]).width), height: super.intrinsicContentSize.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let fits = LedgerUI.fitted(text ?? "", full, width: bounds.width, least: least)
        guard fits.pointSize != font.pointSize else { return }
        LedgerUI.set(self, text ?? "", font: fits, color: textColor)
        invalidateIntrinsicContentSize()
    }
}

@MainActor
enum ImportPiece {
    static func words(_ text: String, _ size: CGFloat = LedgerType.note, _ weight: UIFont.Weight = .regular,
                      _ token: LedgerThemeToken = .meta, lines: Int = 1, least: CGFloat? = nil, figures: Bool = false) -> UILabel {
        let font = switch size {
        case LedgerType.hero: LedgerAgentRowType.font(size, weight, relativeTo: .largeTitle)
        case LedgerType.title: LedgerAgentRowType.font(size, weight, relativeTo: .title2)
        default: LedgerUI.font(size, weight)
        }
        let drawn = figures ? font.ledgerMonospacedDigits : font
        if let least { return ImportFit(text, font: drawn, color: .ledgerThemed(token), least: least) }
        return LedgerUI.label(text, font: drawn, color: .ledgerThemed(token), lines: lines)
    }

    /// A row's symbol on a round ground.
    static func glyph(_ name: String) -> UIView {
        let ground = LedgerUIWell(color: .ledgerThemed(.well), radius: 18)
        let image = LedgerUI.symbol(name, size: 16, color: .ledgerThemed(.ink))
        image.translatesAutoresizingMaskIntoConstraints = false
        ground.addSubview(image)
        NSLayoutConstraint.activate([
            ground.widthAnchor.constraint(equalToConstant: 36),
            ground.heightAnchor.constraint(equalToConstant: 36),
            image.centerXAnchor.constraint(equalTo: ground.centerXAnchor),
            image.centerYAnchor.constraint(equalTo: ground.centerYAnchor),
        ])
        return ground
    }

    static func symbol(_ name: String) -> UIView {
        let image = LedgerUI.symbol(name, size: 15, color: .ledgerThemed(.ink))
        image.widthAnchor.constraint(equalToConstant: 20).isActive = true
        // The name beside it says how high the line is.
        image.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return image
    }

    /// Room that grows, and is never less than `least`.
    static func room(_ least: CGFloat) -> UIView {
        let view = UIView()
        view.setContentHuggingPriority(.defaultLow - 1, for: .vertical)
        view.heightAnchor.constraint(greaterThanOrEqualToConstant: least).isActive = true
        return view
    }

    static func rule(over view: UIView) {
        let line = LedgerUIRule()
        line.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.topAnchor.constraint(equalTo: view.topAnchor),
        ])
    }
}

/// A content drawn anew, in one column, whenever it says something else.
@MainActor
class ImportColumnView<Content: LedgerUIFormContent & LedgerUIInsetContent>: LedgerUIInsetContentView<Content> {
    let column = UIStackView()

    override func build() {
        column.axis = .vertical
        pin(column, content.insets)
    }

    final override func fill() {
        for view in column.arrangedSubviews { view.removeFromSuperview() }
        draw()
    }

    func draw() {}
}

// MARK: - What waits

/// An unfinished review and the files shared from other apps, in one card.
struct LedgerUIImportPending: LedgerUIFormContent, LedgerUIInsetContent {
    /// The unfinished review: how many entries wait, and how far it is.
    struct Draft: Equatable {
        var symbol: String
        var title: String
        var detail: String
        /// Ready entries of all of them; nil before the bill was read.
        var ready: Int?
        var total: Int
        var tap: LedgerUIFormAction<Void>
    }

    struct File: Equatable {
        var id: String
        var name: String
        var open: LedgerUIFormAction<Void>
        var remove: LedgerUIFormAction<Void>
    }

    var draft: Draft?
    var problem: String?
    var files: [File]
    var enabled: Bool
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { PendingView(self) }

    private final class PendingView: ImportColumnView<LedgerUIImportPending> {
        private let rows = UIStackView()

        override func build() {
            rows.axis = .vertical
            let card = LedgerAgentCardSurface()
            LedgerUIPins(rows, in: card, top: LedgerSpace.card, bottom: LedgerSpace.card)
                .set(NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card))
            pin(card, content.insets)
        }

        override func draw() {
            for view in rows.arrangedSubviews { view.removeFromSuperview() }
            if let draft = content.draft { rows.addArrangedSubview(review(draft)) }
            if let problem = content.problem {
                let label = ImportPiece.words(problem, LedgerType.note, .regular, .expense, lines: 0)
                rows.addArrangedSubview(LedgerUI.padded(label, UIEdgeInsets(top: LedgerSpace.small, left: 0, bottom: LedgerSpace.small, right: 0)))
            }
            for (index, file) in content.files.enumerated() {
                if index > 0 || content.draft != nil {
                    rows.addArrangedSubview(LedgerUI.padded(LedgerUIRule(), UIEdgeInsets(top: LedgerSpace.medium, left: 0, bottom: LedgerSpace.medium, right: 0)))
                }
                rows.addArrangedSubview(row(file, at: index))
            }
        }

        private func review(_ draft: Draft) -> UIView {
            let title = ImportPiece.words(draft.title, LedgerType.title, .semibold, .ink, least: 0.7)
            let detail = ImportPiece.words(draft.detail, least: 0.7)
            let go = ImportPiece.words(String(localized: "继续"), LedgerType.body, .semibold, .onFill)
            go.setContentCompressionResistancePriority(.required, for: .horizontal)
            go.setContentHuggingPriority(.required, for: .horizontal)
            let capsule = LedgerUIWell(color: .ledgerThemed(.fill), radius: nil)
            LedgerUIPins(go, in: capsule).set(NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
            capsule.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            let names = LedgerUI.stack([title, detail], spacing: 2)
            names.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let column = LedgerUI.stack([
                LedgerUI.stack([ImportPiece.glyph(draft.symbol), names, capsule], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center),
            ])
            var words = [title, detail, go]
            if let ready = draft.ready, draft.total > 0 {
                let done = ImportPiece.words(String(localized: "\(ready) 笔已就绪"), figures: true)
                let all = ImportPiece.words(String(localized: "共 \(draft.total) 笔"), figures: true)
                let bar = ImportBar(Double(ready) / Double(draft.total), token: .ink)
                column.addArrangedSubview(bar)
                column.addArrangedSubview(LedgerUI.stack([done, LedgerUI.spacer(), all], axis: .horizontal))
                column.setCustomSpacing(LedgerSpace.card, after: column.arrangedSubviews[0])
                column.setCustomSpacing(LedgerSpace.small, after: bar)
                words += [done, all]
            }
            let press = ImportPress()
            press.words = words
            press.hold(column)
            press.tap = { [weak self] in self?.content.draft?.tap.run(()) }
            press.accessibilityIdentifier = "import-continue-draft"
            press.accessibilityLabel = LedgerUI.spoken(words.map { $0.text ?? "" })
            press.allow(content.enabled)
            return press
        }

        private func row(_ file: File, at index: Int) -> UIView {
            let name = ImportPiece.words(file.name, LedgerType.body, .medium, .ink)
            name.lineBreakMode = .byTruncatingMiddle
            let detail = ImportPiece.words(String(localized: "从其他 App 分享，还没核对"), lines: 0)
            let names = LedgerUI.stack([name, detail], spacing: 2)
            names.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let press = ImportPress()
            press.words = [name, detail]
            press.hold(LedgerUI.stack([ImportPiece.glyph(LedgerImportChannel.genericImage), names], axis: .horizontal,
                                      spacing: LedgerSpace.medium, alignment: .center), centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            press.tap = { [weak self] in self?.content.files[index].open.run(()) }
            press.accessibilityIdentifier = "shared-import-review-\(file.name)"
            press.accessibilityLabel = LedgerUI.spoken([file.name, detail.text ?? ""])
            press.allow(content.enabled)
            let bin = LedgerUIEntryControl()
            bin.hold(LedgerUI.symbol("trash", size: 14, color: .ledgerThemed(.meta)), centered: true)
            bin.tap = { [weak self] in self?.content.files[index].remove.run(()) }
            bin.accessibilityLabel = String(localized: "移除待导入文件")
            NSLayoutConstraint.activate([
                bin.widthAnchor.constraint(equalToConstant: 44),
                bin.heightAnchor.constraint(equalToConstant: 44),
            ])
            return LedgerUI.stack([press, bin], axis: .horizontal, alignment: .center)
        }
    }
}

// MARK: - Channels

/// A section's name, and a quiet word at its end.
struct LedgerUIImportHeading: LedgerUIFormContent, LedgerUIInsetContent {
    var title: String
    var aside: String
    var identifier: String
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { HeadingView(self) }

    private final class HeadingView: ImportColumnView<LedgerUIImportHeading> {
        override func draw() {
            let title = ImportPiece.words(content.title, LedgerType.body, .semibold, .ink, lines: 0)
            let aside = ImportPiece.words(content.aside)
            aside.setContentCompressionResistancePriority(.required, for: .horizontal)
            let words = ImportWords(LedgerUI.stack([title, LedgerUI.spacer(), aside], axis: .horizontal, spacing: LedgerSpace.small / 2,
                                                   alignment: .firstBaseline),
                                    words: [title, aside], identifier: content.identifier)
            words.accessibilityTraits = .header
            column.addArrangedSubview(words)
        }
    }
}

/// A channel with a bill, and how long ago its last one ends; then the
/// channels with none, in one outlined tile.
struct LedgerUIImportTiles: LedgerUIFormContent, LedgerUIInsetContent {
    struct Tile: Equatable {
        var id: String
        var symbol: String
        var title: String
        var age: String
        var day: String?
        /// The bar is full, and red with the age, once a new bill is due.
        var late: Bool
        var progress: Double
        var tap: LedgerUIFormAction<Void>
    }

    struct Others: Equatable {
        var names: String
        var tap: LedgerUIFormAction<Void>
    }

    var tiles: [Tile]
    var others: Others?
    /// How many stand in a row.
    var across: Int
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { TilesView(self) }

    private final class TilesView: ImportColumnView<LedgerUIImportTiles> {
        override func draw() {
            column.spacing = LedgerSpace.small
            var views: [UIView] = content.tiles.indices.map(tile)
            if let others = content.others { views.append(rest(others)) }
            let across = max(1, content.across)
            for start in stride(from: 0, to: views.count, by: across) {
                var row = Array(views[start..<min(start + across, views.count)])
                while row.count < across { row.append(UIView()) }
                let line = LedgerUI.stack(row, axis: .horizontal, spacing: LedgerSpace.small, alignment: .center)
                line.distribution = .fillEqually
                column.addArrangedSubview(line)
            }
        }

        private func hold(_ parts: UIStackView, on ground: UIView, words: [UILabel]) -> ImportPress {
            let press = ImportPress(shrinks: true)
            press.words = words
            press.hold(ground)
            let side = LedgerSpace.card
            press.hold(parts, NSDirectionalEdgeInsets(top: side, leading: side, bottom: side, trailing: side))
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 116).isActive = true
            press.accessibilityLabel = LedgerUI.spoken(words.map { $0.text ?? "" })
            return press
        }

        private func tile(_ index: Int) -> UIView {
            let tile = content.tiles[index]
            let name = ImportPiece.words(tile.title, LedgerType.body, .regular, .ink, least: 0.8)
            let age = ImportPiece.words(tile.age, LedgerType.title, .semibold, tile.late ? .expense : .ink, least: 0.7, figures: true)
            var words = [name, age]
            var figures: [UIView] = [age, LedgerUI.spacer()]
            if let text = tile.day {
                let day = ImportPiece.words(text, least: 0.7, figures: true)
                day.setContentHuggingPriority(.required, for: .horizontal)
                words.append(day)
                figures.append(day)
            }
            let last = LedgerUI.stack(figures, axis: .horizontal, spacing: LedgerSpace.tight / 2, alignment: .firstBaseline)
            let parts = LedgerUI.stack([
                LedgerUI.stack([ImportPiece.symbol(tile.symbol), name], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center),
                ImportPiece.room(LedgerSpace.section), last, ImportBar(tile.progress, token: tile.late ? .expense : .ink),
            ])
            parts.setCustomSpacing(10, after: last)
            let press = hold(parts, on: LedgerAgentCardSurface(), words: words)
            press.tap = { [weak self] in self?.content.tiles[index].tap.run(()) }
            press.accessibilityHint = String(localized: "查看这个渠道的归档账单")
            press.accessibilityIdentifier = "import-provider-\(tile.id)"
            return press
        }

        private func rest(_ others: Others) -> UIView {
            let name = ImportPiece.words(String(localized: "其他渠道"), LedgerType.body, .regular, .ink, lines: 0)
            let names = ImportPiece.words(others.names, lines: 2)
            names.lineBreakMode = .byTruncatingTail
            let parts = LedgerUI.stack([
                LedgerUI.stack([ImportPiece.symbol("plus"), name], axis: .horizontal, spacing: LedgerSpace.small, alignment: .center),
                ImportPiece.room(LedgerSpace.section), names,
            ])
            let press = hold(parts, on: ImportOutline(), words: [name, names])
            press.tap = { [weak self] in self?.content.others?.tap.run(()) }
            press.accessibilityHint = String(localized: "查看怎么导出账单")
            press.accessibilityIdentifier = "import-other-channels"
            return press
        }
    }
}

/// A card that is only its edge.
@MainActor
private final class ImportOutline: UIView {
    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        let edge = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: LedgerRound.card - 0.5)
        edge.lineWidth = 1
        UIColor.ledgerThemed(.edge).setStroke()
        edge.stroke()
    }
}

// MARK: - Archive

/// The card that opens the archived bills.
struct LedgerUIImportArchive: LedgerUIFormContent, LedgerUIInsetContent {
    var count: Int
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { ArchiveView(self) }

    private final class ArchiveView: ImportColumnView<LedgerUIImportArchive> {
        override func draw() {
            let title = ImportPiece.words(String(localized: "归档"), LedgerType.body, .medium, .ink)
            let count = ImportPiece.words(String(localized: "\(content.count) 份账单"), figures: true)
            let press = ImportPress(shrinks: true)
            press.words = [title, count]
            press.hold(LedgerAgentCardSurface())
            press.hold(LedgerUI.stack([title, LedgerUI.spacer(), count, LedgerUI.chevron()], axis: .horizontal,
                                      spacing: LedgerSpace.small, alignment: .center),
                       NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card), centered: true)
            press.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
            press.tap = { [weak self] in self?.content.tap.run(()) }
            press.accessibilityIdentifier = "import-open-archive"
            press.accessibilityLabel = LedgerUI.spoken(press.words.map { $0.text ?? "" })
            column.addArrangedSubview(press)
        }
    }
}

/// An archived bill: its channel and the days it covers, its file, and when
/// it was archived.
struct LedgerUIImportDocument: LedgerUIFormContent, LedgerUIInsetContent {
    var id: String
    var channel: String
    /// The app no longer reads this channel.
    var removed: Bool
    var coverage: String
    var name: String
    var archived: String
    var size: String?
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { DocumentView(self) }

    private final class DocumentView: ImportColumnView<LedgerUIImportDocument> {
        override func draw() {
            var head = [ImportPiece.words(content.channel, LedgerType.body, .medium, .ink, lines: 0)]
            if content.removed { head.append(ImportPiece.words(String(localized: "渠道已移除"))) }
            head.append(ImportPiece.words(content.coverage, lines: 0, figures: true))
            let name = ImportPiece.words(content.name, lines: 2)
            name.lineBreakMode = .byTruncatingTail
            var last = [ImportPiece.words(content.archived, lines: 0, figures: true)]
            if let size = content.size { last += ["·", size].map { ImportPiece.words($0, figures: true) } }
            let first = line(head, spacing: 10)
            if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
                // A long name breaks too, and leaves the days half the line.
                head[0].widthAnchor.constraint(lessThanOrEqualTo: first.widthAnchor, multiplier: 0.5, constant: -5).isActive = true
            }
            column.addArrangedSubview(ImportWords(
                LedgerUI.stack([first, name, line(last, spacing: LedgerSpace.small)], spacing: 4),
                words: head + [name] + last, identifier: "import-document-\(content.id)"))
        }

        /// Words one after the other; the last take the room that is left. Not
        /// a stack, which shares the width out between labels that may break.
        private func line(_ labels: [UILabel], spacing: CGFloat) -> UIView {
            let box = UIView()
            var before: UILabel?
            for label in labels {
                label.translatesAutoresizingMaskIntoConstraints = false
                label.setContentHuggingPriority(label === labels.last ? .defaultLow - 1 : .defaultHigh, for: .horizontal)
                if label.numberOfLines == 1 || label === labels.first, label !== labels.last {
                    label.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
                }
                box.addSubview(label)
                NSLayoutConstraint.activate([
                    label.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
                    label.bottomAnchor.constraint(lessThanOrEqualTo: box.bottomAnchor),
                    before.map { label.leadingAnchor.constraint(equalTo: $0.trailingAnchor, constant: spacing) }
                        ?? label.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                ])
                if let before { label.firstBaselineAnchor.constraint(equalTo: before.firstBaselineAnchor).isActive = true }
                // No higher than its words ask for.
                for edge in [label.topAnchor.constraint(equalTo: box.topAnchor), label.bottomAnchor.constraint(equalTo: box.bottomAnchor)] {
                    edge.priority = .defaultLow
                    edge.isActive = true
                }
                before = label
            }
            before?.trailingAnchor.constraint(equalTo: box.trailingAnchor).isActive = true
            return box
        }
    }
}

// MARK: - Where to export

/// Where each app exports its bill, and what files the import takes; on a
/// first visit under a word of welcome.
struct LedgerUIImportGuide: LedgerUIFormContent, LedgerUIInsetContent {
    var welcomes = false
    var insets: NSDirectionalEdgeInsets

    func makeContentView() -> any UIView & UIContentView { GuideView(self) }

    private static var rows: [(title: String, detail: String)] {
        [
            (String(localized: "支付宝 · CSV"), String(localized: "我的 → 账单 → 开具交易流水证明")),
            (String(localized: "微信支付 · XLSX"), String(localized: "我 → 服务 → 钱包 → 账单 → 下载账单")),
            (String(localized: "银行流水 · PDF / 压缩包 · ZIP"), String(localized: "网银导出的对账单；加密压缩包在解析时输入密码")),
            (String(localized: "Beancount · .bean"), String(localized: "保留原始分录、注释和元数据，直接追加交易")),
        ]
    }

    private final class GuideView: ImportColumnView<LedgerUIImportGuide> {
        override func draw() {
            if content.welcomes {
                let title = ImportPiece.words(String(localized: "还没有导入过账单"), LedgerType.title, .semibold, .ink, lines: 0)
                let detail = ImportPiece.words(
                    String(localized: "从支付宝或微信导出账单，用系统分享发到 BeanPilot，或在下面选择文件。账单会先生成预览，核对后才写入。"), lines: 0)
                column.addArrangedSubview(title)
                column.addArrangedSubview(detail)
                column.setCustomSpacing(LedgerSpace.small, after: title)
                column.setCustomSpacing(LedgerSpace.small + LedgerSpace.medium, after: detail)
            }
            let card = LedgerAgentCardSurface()
            card.accessibilityIdentifier = "import-first-guide"
            let lines = UIStackView()
            lines.axis = .vertical
            LedgerUIPins(lines, in: card).set(.zero)
            for (index, row) in LedgerUIImportGuide.rows.enumerated() {
                let title = ImportPiece.words(row.title, lines: 0)
                let detail = ImportPiece.words(row.detail, LedgerType.body, .regular, .ink, lines: 0)
                let line = ImportWords(LedgerUI.padded(LedgerUI.stack([title, detail], spacing: 4), UIEdgeInsets(
                    top: LedgerSpace.medium, left: LedgerSpace.card, bottom: LedgerSpace.medium, right: LedgerSpace.card)), words: [title, detail])
                if index > 0 { ImportPiece.rule(over: line) }
                lines.addArrangedSubview(line)
            }
            column.addArrangedSubview(card)
            column.setCustomSpacing(10, after: card)
            column.addArrangedSubview(ImportPiece.words(
                String(localized: "支持 CSV、Excel、PDF、邮件、ZIP 和 OFX 等银行格式，最大 10MB。账单先生成预览，确认后才写入账本。"), lines: 0))
        }
    }
}
#endif
