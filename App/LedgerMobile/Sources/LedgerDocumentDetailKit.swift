#if os(iOS)
import PDFKit
import SwiftUI
import UIKit

// What one document's page and 添加附件 show, in UIKit: the file itself, the
// 账户 / 日期 / 标签 card, a related transaction, the file being added and the
// text that goes into the ledger, and the strip an event or a transaction has.
// Each is a content of a page of cards, which has the margins.

// MARK: - The file

/// The file fitted into a panel, or why it is not there.
struct LedgerUIDocumentPanel: LedgerUIFormContent {
    enum State: Equatable {
        case lost
        /// Amounts are hidden, and the file would show them.
        case hidden
        case failed(String)
        case loading
        case file(URL, LedgerDocumentKind)
    }

    var state: State
    /// The document's name, as VoiceOver says it.
    var name: String
    /// Reads a file that has no preview of its own here.
    var session: LedgerSession
    var reveal: LedgerUIFormAction<Void>
    var enlarge: LedgerUIFormAction<URL>

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state == rhs.state && lhs.name == rhs.name && lhs.session === rhs.session
    }

    func makeContentView() -> any UIView & UIContentView { PanelView(self) }

    private final class PanelView: LedgerUIFormContentView<LedgerUIDocumentPanel> {
        private let well = LedgerUIWell(color: LedgerUIPalette.well, radius: LedgerRound.card)
        private let enlarge = UIButton(type: .custom)
        private var shown: UIView?
        private var file: LedgerUIDocumentFile?

        override func build() {
            well.clipsToBounds = true
            well.heightAnchor.constraint(equalToConstant: 300).isActive = true
            enlarge.setImage(LedgerAgentRowType.symbol("arrow.up.left.and.arrow.down.right", size: 14, weight: .medium)?
                .withRenderingMode(.alwaysTemplate), for: .normal)
            enlarge.tintColor = .ledgerThemed(.ink)
            enlarge.backgroundColor = .ledgerThemed(.page)
            enlarge.layer.cornerRadius = 22
            enlarge.accessibilityLabel = String(localized: "全屏查看")
            enlarge.accessibilityIdentifier = "documents-full-screen"
            enlarge.addAction(UIAction { [weak self] _ in
                guard let self, case let .file(url, _) = content.state else { return }
                content.enlarge.run(url)
            }, for: .touchUpInside)
            enlarge.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(enlarge)
            NSLayoutConstraint.activate([
                enlarge.widthAnchor.constraint(equalToConstant: 44),
                enlarge.heightAnchor.constraint(equalToConstant: 44),
                enlarge.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -LedgerSpace.medium),
                enlarge.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -LedgerSpace.medium),
            ])
            pin(well, .zero)
        }

        override func fill() {
            enlarge.isHidden = true
            if case let .file(url, kind) = content.state {
                enlarge.isHidden = false
                let view = file?.kind == kind ? file ?? LedgerUIDocumentFile(kind) : LedgerUIDocumentFile(kind)
                if view !== file { place(view, inset: LedgerSpace.card) }
                file = view
                view.show(url, in: content.session)
                view.accessibilityLabel = String(localized: "\(content.name) 的预览")
                return
            }
            file = nil
            switch content.state {
            case .lost: place(note("exclamationmark.circle", String(localized: "找不到文件"), .expense), inset: nil)
            case let .failed(message): place(note("exclamationmark.circle", message, .expense), inset: nil)
            case .hidden:
                let button = LedgerUIFormButtons(buttons: [.init(
                    id: "documents-reveal", title: String(localized: "显示金额"), variant: .quiet,
                    tap: LedgerUIFormAction { [weak self] _ in self?.content.reveal.run(()) })], insets: .zero).makeContentView()
                place(LedgerUI.stack([note("eye.slash", String(localized: "金额已隐藏，附件内容也不显示"), .meta), button],
                                     spacing: LedgerSpace.small), inset: nil)
            case .loading, .file:
                let view = UIHostingConfiguration {
                    LedgerLoadingView(title: String(localized: "正在读取文件"), layout: .page)
                }.margins(.all, 0).makeContentView()
                view.backgroundColor = .clear
                place(view, inset: 0)
            }
        }

        /// Over the whole panel, or in its middle without an `inset`.
        private func place(_ view: UIView, inset: CGFloat?) {
            shown?.removeFromSuperview()
            shown = view
            view.translatesAutoresizingMaskIntoConstraints = false
            well.insertSubview(view, belowSubview: enlarge)
            var pins = [
                view.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: inset ?? 0),
                view.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -(inset ?? 0)),
            ]
            if let inset {
                pins += [view.topAnchor.constraint(equalTo: well.topAnchor, constant: inset),
                         view.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -inset)]
            } else {
                pins.append(view.centerYAnchor.constraint(equalTo: well.centerYAnchor))
            }
            NSLayoutConstraint.activate(pins)
        }

        private func note(_ symbol: String, _ text: String, _ token: LedgerThemeToken) -> UIView {
            let label = LedgerUI.label(text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(token))
            label.textAlignment = .center
            return LedgerUI.padded(LedgerUI.stack([LedgerUI.symbol(symbol, size: 22, color: .ledgerThemed(token)), label],
                                                  spacing: LedgerSpace.small, alignment: .center),
                                   UIEdgeInsets(top: LedgerSpace.page, left: LedgerSpace.page, bottom: LedgerSpace.page, right: LedgerSpace.page))
        }
    }
}

/// PDF pages that scroll, a photo drawn at screen size, or the Quick Look
/// thumbnail of anything else.
@MainActor
private final class LedgerUIDocumentFile: UIView {
    let kind: LedgerDocumentKind
    private let pages = PDFView()
    private let picture = UIImageView()
    private let paper = LedgerUIDocumentThumbnail(size: CGSize(width: 200, height: 260), radius: 9)
    private var waiting: UIView?
    private var url: URL?
    /// Read, and not shown until the view has its size.
    private var book: PDFDocument?
    private var loading: Task<Void, Never>?

    init(_ kind: LedgerDocumentKind) {
        self.kind = kind
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .image
        switch kind {
        case .pdf:
            pages.autoScales = true
            pages.displayMode = .singlePageContinuous
            pages.backgroundColor = .clear
            pages.pageShadowsEnabled = false
            addSubview(pages)
        case .image:
            picture.layer.cornerRadius = 4
            picture.layer.cornerCurve = .continuous
            picture.clipsToBounds = true
            let view = UIHostingConfiguration {
                LedgerLoadingView(title: String(localized: "正在读取文件"), layout: .page)
            }.margins(.all, 0).makeContentView()
            view.backgroundColor = .clear
            waiting = view
            addSubview(view)
            addSubview(picture)
        case .table, .other:
            addSubview(paper)
        }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ url: URL, in session: LedgerSession) {
        guard url != self.url else { return }
        self.url = url
        loading?.cancel()
        switch kind {
        case .pdf:
            loading = Task { [weak self] in
                let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url, options: .mappedIfSafe) }.value
                guard !Task.isCancelled, let self, let data else { return }
                book = PDFDocument(data: data)
                setNeedsLayout()
            }
        case .image:
            loading = Task { [weak self] in
                let image = await Task.detached(priority: .userInitiated) {
                    (try? Data(contentsOf: url, options: .mappedIfSafe))
                        .flatMap { LedgerAgentAttachments.downscaledImage($0) }
                        .map { UIImage(cgImage: $0.cgImage) }
                }.value
                guard !Task.isCancelled, let self else { return }
                picture.image = image
                waiting?.isHidden = image != nil
                setNeedsLayout()
            }
        case .table, .other:
            paper.show(LedgerUIDocumentPaper(.picked(url), in: session))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if kind == .pdf {
            pages.frame = bounds
            // Given to a view of no size yet, the first page would stand a little low.
            if let book, bounds.width > 0, bounds.height > 0 {
                self.book = nil
                pages.document = book
                pages.autoScales = true
            }
        }
        waiting?.frame = bounds
        let size = paper.intrinsicContentSize
        paper.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        // Fitted whole; its corners are the picture's own.
        guard let image = picture.image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let fitted = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        picture.frame = CGRect(x: (bounds.width - fitted.width) / 2, y: (bounds.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
    }
}

// MARK: - What the record says

/// 账户, 日期 and 标签 on a card; each opens its editor.
struct LedgerUIDocumentFields: LedgerUIFormContent {
    struct Row: Equatable {
        var field: LedgerDocumentField
        /// nil where it is not set.
        var value: String?
        var note: String?
    }

    var rows: [Row]
    var editable: Bool
    var large: Bool
    var edit: LedgerUIFormAction<LedgerDocumentField>

    func makeContentView() -> any UIView & UIContentView { FieldsView(self) }

    private final class FieldsView: LedgerUIFormContentView<LedgerUIDocumentFields> {
        private let column = UIStackView()

        override func build() {
            let card = LedgerAgentCardSurface()
            card.clipsToBounds = true
            column.axis = .vertical
            column.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(column)
            NSLayoutConstraint.activate([
                column.leadingAnchor.constraint(equalTo: card.leadingAnchor), column.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                column.topAnchor.constraint(equalTo: card.topAnchor), column.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            ])
            pin(card, .zero)
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            for (index, row) in content.rows.enumerated() { column.addArrangedSubview(view(row, ruled: index > 0)) }
        }

        private func view(_ row: Row, ruled: Bool) -> UIView {
            let title = LedgerUI.label(row.field.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.secondary))
            let value = LedgerUI.label(row.value ?? String(localized: "未设置"), font: LedgerUI.font(LedgerType.body, .medium).ledgerMonospacedDigits,
                                       color: .ledgerThemed(row.value == nil ? .meta : .ink))
            let note = LedgerUI.label(row.note ?? "", font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            note.isHidden = row.note == nil
            for label in [value, note] {
                label.textAlignment = content.large ? .natural : .right
                label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            title.setContentHuggingPriority(.required, for: .horizontal)
            title.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            let words = LedgerUI.stack([value, note], spacing: 2)
            let end = LedgerUI.stack(content.editable ? [words, LedgerUI.chevron()] : [words], axis: .horizontal,
                                     spacing: LedgerSpace.medium, alignment: .center)
            let line = content.large
                ? LedgerUI.stack([title, end], spacing: LedgerSpace.tight)
                : LedgerUI.stack([title, end], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            let press = LedgerUIPressable()
            press.radius = 0
            line.isUserInteractionEnabled = false
            line.translatesAutoresizingMaskIntoConstraints = false
            press.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: press.leadingAnchor, constant: LedgerSpace.card),
                line.trailingAnchor.constraint(equalTo: press.trailingAnchor, constant: -LedgerSpace.card),
                line.centerYAnchor.constraint(equalTo: press.centerYAnchor),
                line.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor, constant: 10),
                press.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
            ])
            if ruled {
                let rule = UIView()
                rule.backgroundColor = .ledgerThemed(.rule)
                rule.translatesAutoresizingMaskIntoConstraints = false
                press.addSubview(rule)
                NSLayoutConstraint.activate([
                    rule.leadingAnchor.constraint(equalTo: line.leadingAnchor), rule.trailingAnchor.constraint(equalTo: line.trailingAnchor),
                    rule.topAnchor.constraint(equalTo: press.topAnchor, constant: -0.5), rule.heightAnchor.constraint(equalToConstant: 0.5),
                ])
            }
            press.words = [title, value, note]
            press.isEnabled = content.editable
            press.accessibilityIdentifier = "documents-field-" + row.field.rawValue
            press.accessibilityLabel = LedgerUI.spoken([row.field.title, value.text ?? "", row.note ?? ""])
            press.onTap = { [weak self] in self?.content.edit.run(row.field) }
            return press
        }
    }
}

/// A transaction on a card: who, its accounts and day, and the amount.
struct LedgerUIDocumentTransaction: LedgerUIFormContent {
    var id: String
    var title: String
    var detail: String
    var amount: LedgerUIEventFigure
    var selected = false
    var large: Bool
    var insets = NSDirectionalEdgeInsets.zero
    /// nil where it only says which one.
    var tap: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { TransactionView(self) }

    private final class TransactionView: LedgerUIFormContentView<LedgerUIDocumentTransaction> {
        private let press = LedgerUIPressable()
        private let card = LedgerAgentCardSurface()
        private let title = UILabel()
        private let detail = UILabel()
        private let amount = UILabel()

        override func build() {
            for label in [title, detail] {
                label.numberOfLines = 0
                label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            amount.adjustsFontSizeToFitWidth = true
            amount.minimumScaleFactor = 0.65
            amount.setContentHuggingPriority(.required, for: .horizontal)
            amount.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            let words = LedgerUI.stack([title, detail], spacing: 2)
            let line = content.large
                ? LedgerUI.stack([words, amount], spacing: LedgerSpace.tight, alignment: .leading)
                : LedgerUI.stack([words, amount], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            press.radius = LedgerRound.card
            press.words = [title, detail, amount]
            press.onTap = { [weak self] in self?.content.tap?.run(()) }
            press.hold(card)
            line.isUserInteractionEnabled = false
            line.translatesAutoresizingMaskIntoConstraints = false
            press.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: press.leadingAnchor, constant: LedgerSpace.card),
                line.trailingAnchor.constraint(equalTo: press.trailingAnchor, constant: -LedgerSpace.card),
                line.centerYAnchor.constraint(equalTo: press.centerYAnchor),
                line.topAnchor.constraint(greaterThanOrEqualTo: press.topAnchor, constant: LedgerSpace.medium),
            ])
            pin(press, content.insets, least: 60)
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TransactionView, _: UITraitCollection) in view.edge() }
        }

        private func edge() {
            card.layer.borderWidth = content.selected ? 1.5 : 0
            card.layer.borderColor = UIColor.ledgerThemed(.ink).resolvedColor(with: traitCollection).cgColor
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            content.amount.show(in: amount, weight: .medium)
            edge()
            press.isUserInteractionEnabled = content.tap != nil
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.detail, content.amount.spoken])
            var traits: UIAccessibilityTraits = content.tap == nil ? .staticText : .button
            if content.selected { traits.insert(.selected) }
            press.accessibilityTraits = traits
        }
    }
}

// MARK: - Adding a file

/// The chosen file: its first page, its name to change, and 更换.
struct LedgerUIDocumentChosen: LedgerUIFormContent {
    var paper: LedgerUIDocumentPaper
    var name: String
    var detail: String
    /// nil for a file that is in the folder already and keeps its name.
    var rename: LedgerUIFormAction<String>?
    var replace: LedgerUIFormAction<LedgerDocumentOrigin>?

    func makeContentView() -> any UIView & UIContentView { ChosenView(self) }

    private final class ChosenView: LedgerUIFormContentView<LedgerUIDocumentChosen>, LedgerUIFormWriting, UITextFieldDelegate {
        private let paper = LedgerUIDocumentThumbnail(size: CGSize(width: 56, height: 70), radius: 9)
        private let field = UITextField()
        private let name = UILabel()
        private let detail = UILabel()
        private let replace = LedgerUIDocumentPill(String(localized: "更换"))
        var writing: UIView? { field.isFirstResponder ? field : nil }

        override func build() {
            field.delegate = self
            field.returnKeyType = .done
            field.textColor = .ledgerThemed(.ink)
            field.tintColor = .ledgerThemed(.ink)
            field.placeholder = String(localized: "附件名称")
            field.accessibilityLabel = String(localized: "附件名称")
            field.accessibilityIdentifier = "documents-add-name"
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.rename?.run(field.text ?? "")
            }, for: .editingChanged)
            for label in [name, detail] { label.numberOfLines = 0 }
            for view in [field, name, detail] as [UIView] {
                view.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            replace.offerOrigins { [weak self] in self?.content.replace?.run($0) }
            replace.accessibilityIdentifier = "documents-add-replace"
            pin(LedgerUI.stack([paper, LedgerUI.stack([field, name, detail], spacing: 2), replace], axis: .horizontal, spacing: 14, alignment: .center), .zero)
        }

        override func fill() {
            paper.show(content.paper)
            field.font = LedgerUI.font(LedgerType.body, .medium)
            field.isHidden = content.rename == nil
            name.isHidden = content.rename != nil
            replace.isHidden = content.replace == nil
            LedgerUI.set(name, content.name, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            rebind()
        }

        override func rebind() {
            if field.markedTextRange == nil, field.text != content.name { field.text = content.name }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}

/// A row on a card that asks where a file comes from.
struct LedgerUIDocumentOffer: LedgerUIFormContent {
    var id: String
    var title: String
    var detail: String
    /// A plus at the end rather than a chevron.
    var adds = false
    var spoken: String?
    var large: Bool
    var choose: LedgerUIFormAction<LedgerDocumentOrigin>

    func makeContentView() -> any UIView & UIContentView { OfferView(self) }

    private final class OfferView: LedgerUIFormContentView<LedgerUIDocumentOffer> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let card = LedgerAgentCardSurface()
            card.clipsToBounds = true
            let row = LedgerUIListCardRow(symbol: "paperclip", title: content.title, detail: content.detail, large: content.large,
                                          trailing: content.adds ? LedgerUI.symbol("plus", size: 14, color: .ledgerThemed(.secondary)) : LedgerUI.chevron())
            row.accessibilityElementsHidden = true
            let button = LedgerUIDocumentMenu { [weak self] in self?.content.choose.run($0) }
            button.accessibilityIdentifier = content.id
            button.accessibilityLabel = content.spoken ?? LedgerUI.spoken([content.title, content.detail])
            for view in [row, button] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                card.addSubview(view)
                NSLayoutConstraint.activate([
                    view.leadingAnchor.constraint(equalTo: card.leadingAnchor), view.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                    view.topAnchor.constraint(equalTo: card.topAnchor), view.bottomAnchor.constraint(equalTo: card.bottomAnchor),
                ])
            }
            pin(card, .zero)
        }
    }
}

/// Lies over what is drawn, and opens the places a file can come from.
@MainActor
private final class LedgerUIDocumentMenu: UIButton {
    init(_ choose: @escaping (LedgerDocumentOrigin) -> Void) {
        super.init(frame: .zero)
        showsMenuAsPrimaryAction = true
        menu = LedgerDocumentOrigin.menu(choose)
        // No taller than what it lies over.
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] { setContentCompressionResistancePriority(.init(1), for: axis) }
    }

    required init?(coder: NSCoder) { nil }
}

/// A quiet line that does something, with a card's margins but no card.
struct LedgerUIDocumentLine: LedgerUIFormContent {
    var id: String
    var title: String
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { LineView(self) }

    private final class LineView: LedgerUIFormContentView<LedgerUIDocumentLine> {
        private let press = LedgerUIPressable()
        private let title = UILabel()

        override func build() {
            title.numberOfLines = 0
            press.pressedFill = .clear
            press.words = [title]
            press.onTap = { [weak self] in self?.content.tap.run(()) }
            press.hold(title, insets: UIEdgeInsets(top: 0, left: LedgerSpace.card, bottom: 0, right: LedgerSpace.card))
            pin(press, .zero, least: 44)
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.secondary))
            press.accessibilityIdentifier = content.id
            press.accessibilityLabel = content.title
        }
    }
}

/// 只挂在账户上: no transaction at all.
struct LedgerUIDocumentUnrelated: LedgerUIFormContent {
    var chosen: Bool
    var large: Bool
    var insets: NSDirectionalEdgeInsets
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { UnrelatedView(self) }

    private final class UnrelatedView: LedgerUIFormContentView<LedgerUIDocumentUnrelated> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            let card = LedgerAgentCardSurface()
            card.clipsToBounds = true
            let row = LedgerUIListCardRow(symbol: nil, title: String(localized: "只挂在账户上"), detail: String(localized: "不关联任何交易"), large: content.large,
                                          trailing: content.chosen ? LedgerUI.symbol("checkmark", size: 14, color: .ledgerThemed(.ink)) : nil,
                                          onTap: { [weak self] in self?.content.tap.run(()) })
            row.press.accessibilityIdentifier = "documents-transaction-none"
            row.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: card.leadingAnchor), row.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                row.topAnchor.constraint(equalTo: card.topAnchor), row.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            ])
            pin(card, content.insets)
        }
    }
}

/// The text that goes into the ledger, on a card, or what is still missing.
struct LedgerUIDocumentWriting: LedgerUIFormContent {
    enum State: Equatable {
        /// The file it goes into, the directive, and what else changes.
        case text(into: String, directive: String, also: String?)
        case failed(String)
        case waiting(String)
    }

    var state: State
    /// Something changed since the text was made.
    var stale: Bool

    func makeContentView() -> any UIView & UIContentView { WritingView(self) }

    private final class WritingView: LedgerUIFormContentView<LedgerUIDocumentWriting> {
        private let head = UILabel()
        private let source = LedgerAgentRowText()
        private let also = UILabel()

        override func build() {
            for label in [head, also] { label.numberOfLines = 0 }
            source.accessibilityIdentifier = "documents-add-directive"
            let card = LedgerAgentCardSurface()
            let column = LedgerUI.stack([head, source, also], spacing: LedgerSpace.small)
            column.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(column)
            NSLayoutConstraint.activate([
                column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: LedgerSpace.card),
                column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -LedgerSpace.card),
                column.topAnchor.constraint(equalTo: card.topAnchor, constant: LedgerSpace.card),
                column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -LedgerSpace.card),
            ])
            pin(card, .zero)
        }

        override func fill() {
            alpha = content.stale ? 0.5 : 1
            head.accessibilityIdentifier = nil
            var directive: String?, more: String?
            switch content.state {
            case let .text(into, text, note):
                set(head, String(localized: "写入 \(into)"), .meta)
                directive = text
                more = note
            case let .failed(message):
                set(head, message, .expense)
                head.accessibilityIdentifier = "documents-add-preview-error"
            case let .waiting(message): set(head, message, .meta)
            }
            source.isHidden = directive == nil
            also.isHidden = more == nil
            set(also, more ?? "", .meta)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            source.attributedText = NSAttributedString(string: directive ?? "", attributes: [
                .font: LedgerUI.mono(LedgerType.note), .foregroundColor: UIColor.ledgerThemed(.ink), .paragraphStyle: paragraph,
            ])
        }

        private func set(_ label: UILabel, _ text: String, _ token: LedgerThemeToken) {
            LedgerUI.set(label, text, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(token))
        }
    }
}

// MARK: - The strip

/// The 附件 section of an event or a transaction: a heading with the count,
/// the documents beside each other, and 添加.
struct LedgerUIDocumentStrip: LedgerUIFormContent {
    struct Tile: Equatable {
        var document: LedgerDocument
        var paper: LedgerUIDocumentPaper
        var name: String
        var detail: String
    }

    var tiles: [Tile]
    var large: Bool
    var open: LedgerUIFormAction<LedgerDocument>
    /// nil hides 添加.
    var add: LedgerUIFormAction<LedgerDocumentOrigin>?

    func makeContentView() -> any UIView & UIContentView { StripView(self) }

    private final class StripView: LedgerUIFormContentView<LedgerUIDocumentStrip> {
        private let column = UIStackView()
        private let grid = UIStackView()
        private var fitted: CGFloat = 0

        override func build() {
            column.axis = .vertical
            column.spacing = LedgerSpace.medium
            grid.axis = .vertical
            grid.spacing = LedgerSpace.medium
            grid.alignment = .leading
            accessibilityIdentifier = "documents-strip"
            pin(column, .zero)
        }

        override func fill() {
            for old in column.arrangedSubviews { old.removeFromSuperview() }
            fitted = 0
            guard !content.tiles.isEmpty else {
                guard content.add != nil else { return }
                column.addArrangedSubview(LedgerUIDocumentOffer(
                    id: "documents-strip-add", title: String(localized: "添加附件"), detail: String(localized: "拍照或选文件"), adds: true,
                    spoken: String(localized: "添加附件"), large: content.large,
                    choose: LedgerUIFormAction { [weak self] in self?.content.add?.run($0) }).makeContentView())
                return
            }
            column.addArrangedSubview(LedgerUIDocumentHeading(
                title: String(localized: "附件"), trailing: String(localized: "\(content.tiles.count) 份"), top: 0, bottom: 0, side: 0).makeContentView())
            column.addArrangedSubview(grid)
            fit(bounds.width)
        }

        /// As many beside each other as are wide enough, none too wide.
        private func fit(_ width: CGFloat) {
            guard width > 0, width != fitted, !content.tiles.isEmpty else { return }
            fitted = width
            for old in grid.arrangedSubviews { old.removeFromSuperview() }
            let least: CGFloat = content.large ? 140 : 80
            let columns = max(1, Int((width + LedgerSpace.small) / (least + LedgerSpace.small)))
            let each = min(180, (width - LedgerSpace.small * CGFloat(columns - 1)) / CGFloat(columns))
            var views = content.tiles.map { tile($0) }
            if content.add != nil { views.append(addTile()) }
            for view in views {
                let wide = view.widthAnchor.constraint(equalToConstant: each)
                wide.priority = .init(999)
                wide.isActive = true
            }
            for start in stride(from: 0, to: views.count, by: columns) {
                grid.addArrangedSubview(LedgerUI.stack(Array(views[start..<min(start + columns, views.count)]), axis: .horizontal,
                                                       spacing: LedgerSpace.small, alignment: .top))
            }
        }

        override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
                                              verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
            fit(targetSize.width)
            return super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical)
        }

        override func layoutSubviews() {
            fit(bounds.width)
            super.layoutSubviews()
        }

        private func tile(_ tile: Tile) -> UIView {
            let paper = LedgerUIDocumentThumbnail(size: CGSize(width: UIView.noIntrinsicMetric, height: 98), radius: 12)
            paper.show(tile.paper)
            let words = caption(tile.name, tile.detail)
            let press = LedgerUIPressable()
            press.pressedFill = .clear
            press.hold(LedgerUI.stack([paper, LedgerUI.stack(words, spacing: 2)], spacing: LedgerSpace.small))
            press.words = words
            press.accessibilityIdentifier = "documents-tile-" + tile.document.name
            press.accessibilityLabel = LedgerUI.spoken([tile.name, tile.detail])
            press.onTap = { [weak self] in self?.content.open.run(tile.document) }
            return press
        }

        private func addTile() -> UIView {
            let frame = LedgerUIDocumentDashes()
            let stack = LedgerUI.stack([frame, LedgerUI.stack(caption(String(localized: "添加"), String(localized: "拍照或选文件")), spacing: 2)],
                                       spacing: LedgerSpace.small)
            stack.accessibilityElementsHidden = true
            let box = LedgerUI.padded(stack, .zero)
            let button = LedgerUIDocumentMenu { [weak self] in self?.content.add?.run($0) }
            button.accessibilityLabel = String(localized: "添加附件")
            button.accessibilityIdentifier = "documents-strip-add"
            button.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: box.leadingAnchor), button.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                button.topAnchor.constraint(equalTo: box.topAnchor), button.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            ])
            return box
        }

        private func caption(_ title: String, _ detail: String) -> [UILabel] {
            let labels = [LedgerUI.label(title, font: LedgerUI.font(LedgerType.note, .medium), color: .ledgerThemed(.ink), lines: 2),
                          LedgerUI.label(detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta), lines: 1)]
            for label in labels { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            return labels
        }
    }
}

/// An empty place for one more document.
@MainActor
private final class LedgerUIDocumentDashes: UIView {
    private let edge = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        edge.fillColor = nil
        edge.lineWidth = 1
        edge.lineDashPattern = [4, 3]
        layer.addSublayer(edge)
        let plus = LedgerUI.symbol("plus", size: 17, color: .ledgerThemed(.secondary))
        plus.translatesAutoresizingMaskIntoConstraints = false
        addSubview(plus)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 98),
            plus.centerXAnchor.constraint(equalTo: centerXAnchor), plus.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIDocumentDashes, _: UITraitCollection) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    private func paint() { edge.strokeColor = UIColor.ledgerThemed(.edge).resolvedColor(with: traitCollection).cgColor }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1 else { return }
        edge.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 11.5).cgPath
    }
}

/// A content of UIKit's on a page that is still SwiftUI's.
struct LedgerUIFormContentHost<Content: LedgerUIFormContent>: UIViewRepresentable {
    /// As wide as what it holds, where that is less than the room.
    var hugs = false
    let content: Content

    func makeUIView(context: Context) -> LedgerUIFormContentBox { LedgerUIFormContentBox(content.makeContentView()) }

    func updateUIView(_ view: LedgerUIFormContentBox, context: Context) { view.held.configuration = content }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LedgerUIFormContentBox, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        // What is inside breaks its lines by the width it is laid out at.
        if uiView.held.bounds.width != width {
            uiView.held.frame.size = CGSize(width: width, height: max(uiView.held.bounds.height, 1))
        }
        uiView.held.layoutIfNeeded()
        let size = uiView.held.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                                       verticalFittingPriority: .fittingSizeLevel)
        guard hugs else { return CGSize(width: width, height: size.height) }
        return CGSize(width: min(width, uiView.held.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width), height: size.height)
    }
}

@MainActor
final class LedgerUIFormContentBox: UIView {
    let held: any UIView & UIContentView

    init(_ held: any UIView & UIContentView) {
        self.held = held
        super.init(frame: .zero)
        addSubview(held)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        held.frame = bounds
    }
}
#endif
