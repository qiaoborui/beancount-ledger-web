#if os(iOS)
import SwiftUI
import UIKit

// What the 附件 pages show, in UIKit: a document as a row, a month's and a
// folder's heading, an account's folder, and what is to be put right. Each is
// a content of a list (`LedgerUIFormItem.content`) with the page's margins.

/// A section's title with a count or a note at the end, or under it where
/// the two do not fit on a line.
struct LedgerUIDocumentHeading: LedgerUIFormContent {
    var title: String
    var trailing: String?
    var top: CGFloat = 28
    var bottom: CGFloat = LedgerSpace.tight
    /// The page's margin, where the page has none itself.
    var side: CGFloat = LedgerSpace.page

    func makeContentView() -> any UIView & UIContentView { HeadingView(self) }

    private final class HeadingView: LedgerUIFormContentView<LedgerUIDocumentHeading> {
        private let title = UILabel()
        private let trailing = UILabel()
        private var line: UIStackView!
        private var fitted: CGFloat = 0

        /// Its insets are laid once, so a cell of others makes a new one.
        override func supports(_ configuration: any UIContentConfiguration) -> Bool {
            guard let next = configuration as? LedgerUIDocumentHeading else { return false }
            return next.top == content.top && next.bottom == content.bottom && next.side == content.side
        }

        override func build() {
            for label in [title, trailing] { label.numberOfLines = 0 }
            trailing.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            line = LedgerUI.stack([title, trailing])
            pin(line, NSDirectionalEdgeInsets(top: content.top, leading: content.side, bottom: content.bottom, trailing: content.side))
            isAccessibilityElement = true
            accessibilityTraits = .header
        }

        override func fill() {
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .semibold), color: .ledgerThemed(.ink))
            LedgerUI.set(trailing, content.trailing ?? "", font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            trailing.isHidden = content.trailing == nil
            accessibilityLabel = LedgerUI.spoken([content.title, content.trailing ?? ""])
            fitted = 0
            fit(bounds.width)
        }

        private func fit(_ width: CGFloat) {
            guard width > 0, width != fitted else { return }
            fitted = width
            let words = ceil(title.intrinsicContentSize.width) + LedgerSpace.medium + ceil(trailing.intrinsicContentSize.width)
            let beside = trailing.isHidden || words <= width - content.side * 2
            // Of labels that may wrap, the stack would give each half the line.
            for label in [title, trailing] { label.numberOfLines = beside ? 1 : 0 }
            line.axis = beside ? .horizontal : .vertical
            line.alignment = beside ? .firstBaseline : .leading
            line.spacing = beside ? LedgerSpace.medium : LedgerSpace.tight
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
    }
}

/// One document: thumbnail, name, account and relation, date.
struct LedgerUIDocumentRow: LedgerUIFormContent {
    var id: String
    var paper: LedgerUIDocumentPaper
    var name: String
    var detail: String
    /// Its file is gone, and `detail` says so.
    var missing: Bool
    var date: String
    var spokenDate: String
    /// A hairline under it.
    var ruled: Bool
    var side = LedgerSpace.page
    var large: Bool
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { RowView(self) }

    private final class RowView: LedgerUIFormContentView<LedgerUIDocumentRow> {
        private let press = LedgerUIPressable()
        private let paper = LedgerUIDocumentThumbnail(size: CGSize(width: 40, height: 50), radius: 7)
        private let name = UILabel()
        private let detail = UILabel()
        private let date = UILabel()
        private let rule = LedgerUIDocumentRule()

        override func build() {
            press.radius = LedgerRound.inset
            press.onTap = { [weak self] in self?.content.tap.run(()) }
            press.words = [name, detail, date]
            name.numberOfLines = 2
            detail.numberOfLines = 0
            for label in [name, detail] {
                label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let words = LedgerUI.stack([name, detail], spacing: 2)
            let line = content.large
                ? LedgerUI.stack([words, date], spacing: 2, alignment: .leading)
                : LedgerUI.stack([words, date], axis: .horizontal, spacing: LedgerSpace.medium, alignment: .center)
            press.hold(LedgerUI.stack([paper, line], axis: .horizontal, spacing: 14, alignment: .center),
                       insets: UIEdgeInsets(top: LedgerSpace.small, left: 0, bottom: LedgerSpace.small, right: 0))
            pin(press, NSDirectionalEdgeInsets(top: 0, leading: content.side, bottom: 0, trailing: content.side))
            rule.stand(under: press, in: self)
        }

        override func fill() {
            paper.show(content.paper)
            LedgerUI.set(name, content.name, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(content.missing ? .expense : .meta))
            LedgerUI.set(date, content.date, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            rule.isHidden = !content.ruled
            press.accessibilityIdentifier = "documents-row-" + content.id
            press.accessibilityLabel = LedgerUI.spoken([content.name, content.detail, content.spokenDate])
        }
    }
}

/// The hairline under a row.
@MainActor
final class LedgerUIDocumentRule: UIView {
    init() {
        super.init(frame: .zero)
        backgroundColor = .ledgerThemed(.rule)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    func stand(under row: UIView, in view: UIView) {
        translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 0.5),
            leadingAnchor.constraint(equalTo: row.leadingAnchor),
            trailingAnchor.constraint(equalTo: row.trailingAnchor),
            bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ])
    }
}

/// 按时间 or 按账户: two halves of a capsule.
struct LedgerUIDocumentModes: LedgerUIFormContent {
    var titles: [String]
    var identifiers: [String]
    var chosen: Int
    var choose: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { ModesView(self) }

    private final class ModesView: LedgerUIFormContentView<LedgerUIDocumentModes> {
        private let well = LedgerUIWell(color: .ledgerThemed(.sunken), radius: nil)
        private let mark = LedgerUIWell(color: .ledgerThemed(.mark), radius: nil)
        private var halves: [(control: UIControl, title: UILabel)] = []
        private var place: NSLayoutConstraint?

        override func build() {
            halves = content.titles.indices.map { index in
                let control = UIControl()
                let title = UILabel()
                title.numberOfLines = 0
                title.translatesAutoresizingMaskIntoConstraints = false
                control.addSubview(title)
                NSLayoutConstraint.activate([
                    control.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
                    title.centerXAnchor.constraint(equalTo: control.centerXAnchor),
                    title.centerYAnchor.constraint(equalTo: control.centerYAnchor),
                    title.leadingAnchor.constraint(greaterThanOrEqualTo: control.leadingAnchor),
                    title.topAnchor.constraint(greaterThanOrEqualTo: control.topAnchor),
                ])
                control.isAccessibilityElement = true
                control.accessibilityIdentifier = content.identifiers[index]
                control.addAction(UIAction { [weak self] _ in self?.content.choose.run(index) }, for: .touchUpInside)
                return (control, title)
            }
            let row = LedgerUI.stack(halves.map(\.control), axis: .horizontal)
            row.distribution = .fillEqually
            for view in [mark, row] as [UIView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                well.addSubview(view)
            }
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: LedgerSpace.tight),
                row.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -LedgerSpace.tight),
                row.topAnchor.constraint(equalTo: well.topAnchor, constant: LedgerSpace.tight),
                row.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -LedgerSpace.tight),
                mark.topAnchor.constraint(equalTo: row.topAnchor),
                mark.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                mark.widthAnchor.constraint(equalTo: halves[0].control.widthAnchor),
            ])
            pin(well, NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
        }

        override func fill() {
            let first = place == nil
            place?.isActive = false
            place = mark.leadingAnchor.constraint(equalTo: halves[content.chosen].control.leadingAnchor)
            place?.isActive = true
            let change = { [self] in
                for (index, half) in halves.enumerated() {
                    let selected = index == content.chosen
                    LedgerUI.set(half.title, content.titles[index], font: LedgerUI.font(LedgerType.body, selected ? .medium : .regular),
                                 color: .ledgerThemed(selected ? .onMark : .secondary))
                    half.title.textAlignment = .center
                    half.control.accessibilityLabel = content.titles[index]
                    half.control.accessibilityTraits = selected ? [.button, .selected] : .button
                }
                well.layoutIfNeeded()
            }
            guard !first, window != nil, !UIAccessibility.isReduceMotionEnabled else { return change() }
            UIView.transition(with: well, duration: 0.15, options: [.transitionCrossDissolve, .allowUserInteraction], animations: change)
        }
    }
}

/// The types of document there are, in a line that scrolls under the page's edges.
struct LedgerUIDocumentKinds: LedgerUIFormContent {
    struct Kind: Equatable {
        var id: String
        var title: String
    }

    var kinds: [Kind]
    var chosen: Int
    var choose: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { KindsView(self) }

    private final class KindsView: LedgerUIFormContentView<LedgerUIDocumentKinds> {
        private let scroll = UIScrollView()
        private let row = UIStackView()

        override func build() {
            scroll.showsHorizontalScrollIndicator = false
            row.spacing = LedgerSpace.small
            row.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(row)
            pin(scroll, NSDirectionalEdgeInsets(top: LedgerSpace.small, leading: 0, bottom: 0, trailing: 0))
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: LedgerSpace.page),
                row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -LedgerSpace.page),
                row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            ])
        }

        override func fill() {
            for old in row.arrangedSubviews { old.removeFromSuperview() }
            for (index, kind) in content.kinds.enumerated() { row.addArrangedSubview(chip(kind, index)) }
        }

        private func chip(_ kind: Kind, _ index: Int) -> UIView {
            let selected = index == content.chosen
            let control = UIControl()
            let ground = LedgerUIWell(color: .ledgerThemed(selected ? .mark : .sunken), radius: nil)
            let title = LedgerUI.label(kind.title, font: LedgerUI.font(LedgerType.body).ledgerMonospacedDigits,
                                       color: .ledgerThemed(selected ? .onMark : .secondary), lines: 1)
            for view in [ground, title] as [UIView] {
                view.isUserInteractionEnabled = false
                view.translatesAutoresizingMaskIntoConstraints = false
                control.addSubview(view)
            }
            let shrink = control.heightAnchor.constraint(equalToConstant: 44)
            shrink.priority = .defaultLow
            NSLayoutConstraint.activate([
                shrink,
                control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                control.heightAnchor.constraint(greaterThanOrEqualTo: ground.heightAnchor),
                ground.leadingAnchor.constraint(equalTo: control.leadingAnchor),
                ground.trailingAnchor.constraint(equalTo: control.trailingAnchor),
                ground.centerYAnchor.constraint(equalTo: control.centerYAnchor),
                title.leadingAnchor.constraint(equalTo: ground.leadingAnchor, constant: 13),
                title.trailingAnchor.constraint(equalTo: ground.trailingAnchor, constant: -13),
                title.topAnchor.constraint(equalTo: ground.topAnchor, constant: 6),
                title.bottomAnchor.constraint(equalTo: ground.bottomAnchor, constant: -6),
            ])
            control.isAccessibilityElement = true
            control.accessibilityLabel = kind.title
            control.accessibilityIdentifier = "documents-kind-" + kind.id
            control.accessibilityTraits = selected ? [.button, .selected] : .button
            control.addAction(UIAction { [weak self] _ in self?.content.choose.run(index) }, for: .touchUpInside)
            return control
        }
    }
}

/// How many documents need something done, and the way there.
struct LedgerUIDocumentAttention: LedgerUIFormContent {
    var title: String
    var detail: String
    var top: CGFloat
    var tap: LedgerUIFormAction<Void>

    func makeContentView() -> any UIView & UIContentView { AttentionView(self) }

    private final class AttentionView: LedgerUIFormContentView<LedgerUIDocumentAttention> {
        private let title = UILabel()
        private let detail = UILabel()
        private let press = LedgerUIPressable()
        private var head: NSLayoutConstraint!

        override func build() {
            for label in [title, detail] { label.numberOfLines = 0 }
            press.radius = LedgerRound.card
            press.words = [title, detail]
            press.accessibilityIdentifier = "documents-attention"
            press.onTap = { [weak self] in self?.content.tap.run(()) }
            press.hold(LedgerAgentCardSurface())
            let words = LedgerUI.stack([title, detail], spacing: 2)
            words.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            let line = LedgerUI.stack([LedgerUI.symbol("exclamationmark.circle", size: 16, color: .ledgerThemed(.expense)), words, LedgerUI.chevron()],
                                      axis: .horizontal, spacing: LedgerSpace.card, alignment: .center)
            press.hold(line, insets: UIEdgeInsets(top: LedgerSpace.medium, left: LedgerSpace.card, bottom: LedgerSpace.medium, right: LedgerSpace.card))
            let space = UIView()
            head = space.heightAnchor.constraint(equalToConstant: 0)
            head.isActive = true
            pin(LedgerUI.stack([space, press]), NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
        }

        override func fill() {
            head.constant = content.top
            LedgerUI.set(title, content.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            LedgerUI.set(detail, content.detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
            press.accessibilityLabel = LedgerUI.spoken([content.title, content.detail])
        }
    }
}

/// A group's accounts as folders, as many beside each other as fit.
struct LedgerUIDocumentFolders: LedgerUIFormContent {
    struct Folder: Equatable {
        var account: String
        var title: String
        var detail: String
        /// The newest, at most three.
        var papers: [LedgerUIDocumentPaper]
    }

    var folders: [Folder]
    var large: Bool
    var open: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { FoldersView(self) }

    private final class FoldersView: LedgerUIFormContentView<LedgerUIDocumentFolders> {
        private let grid = UIStackView()
        private var columns = 0

        override func build() {
            grid.axis = .vertical
            grid.spacing = LedgerSpace.small
            pin(grid, NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
        }

        override func fill() {
            columns = 0
            fit(bounds.width)
        }

        private func fit(_ width: CGFloat) {
            guard width > 0 else { return }
            let least: CGFloat = content.large ? 280 : 150
            let next = max(1, Int((width - LedgerSpace.page * 2 + LedgerSpace.small) / (least + LedgerSpace.small)))
            guard next != columns else { return }
            columns = next
            for old in grid.arrangedSubviews { old.removeFromSuperview() }
            for start in stride(from: 0, to: content.folders.count, by: columns) {
                let cards = (start..<(start + columns)).map { index -> UIView in
                    content.folders.indices.contains(index) ? card(content.folders[index]) : UIView()
                }
                let row = LedgerUI.stack(cards, axis: .horizontal, spacing: LedgerSpace.small, alignment: .top)
                row.distribution = .fillEqually
                grid.addArrangedSubview(row)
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

        private func card(_ folder: Folder) -> UIView {
            let pile = UIView()
            pile.heightAnchor.constraint(equalToConstant: 56).isActive = true
            for (index, paper) in folder.papers.prefix(3).enumerated().reversed() {
                let sheet = LedgerUIDocumentThumbnail(size: CGSize(width: 44, height: 56), radius: 8)
                sheet.show(paper)
                sheet.translatesAutoresizingMaskIntoConstraints = false
                pile.addSubview(sheet)
                sheet.leadingAnchor.constraint(equalTo: pile.leadingAnchor).isActive = true
                sheet.topAnchor.constraint(equalTo: pile.topAnchor).isActive = true
                sheet.transform = CGAffineTransform(rotationAngle: [0, 3, 7][index] * .pi / 180)
                    .concatenating(CGAffineTransform(translationX: CGFloat(index) * 17, y: [0, -4, -8][index]))
            }
            let title = LedgerUI.label(folder.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink), lines: 2)
            let detail = LedgerUI.label(folder.detail, font: LedgerUI.font(LedgerType.note).ledgerMonospacedDigits, color: .ledgerThemed(.meta))
            let column = LedgerUI.stack([pile, LedgerUI.stack([title, detail], spacing: 2)], spacing: LedgerSpace.card)
            let press = LedgerUIPressable()
            press.radius = LedgerRound.card
            press.hold(LedgerAgentCardSurface())
            press.hold(column, insets: UIEdgeInsets(top: LedgerSpace.card + LedgerSpace.small, left: LedgerSpace.card,
                                                    bottom: LedgerSpace.card, right: LedgerSpace.card))
            press.words = [title, detail]
            press.accessibilityIdentifier = "documents-folder-" + folder.account
            press.accessibilityLabel = LedgerUI.spoken([folder.title, folder.detail])
            press.onTap = { [weak self] in self?.content.open.run(folder.account) }
            return press
        }
    }
}

/// Words in the middle of a page with nothing to list, under a symbol or a
/// drawn sheet, over a way to add the first document.
struct LedgerUIDocumentNothing: LedgerUIFormContent {
    enum Emblem: Equatable { case none, check, sheet }

    var id: String
    var emblem = Emblem.none
    var title: String
    var detail: String?
    /// Where a first document can come from; nil shows no button.
    var add: LedgerUIFormAction<LedgerDocumentOrigin>?

    func makeContentView() -> any UIView & UIContentView { NothingView(self) }

    private final class NothingView: LedgerUIFormContentView<LedgerUIDocumentNothing> {
        override func fill() {
            for old in subviews { old.removeFromSuperview() }
            var views: [UIView] = []
            switch content.emblem {
            case .none: break
            case .check: views.append(LedgerUI.symbol("checkmark", size: 22, color: .ledgerThemed(.ink)))
            case .sheet:
                let sheet = LedgerUIDocumentThumbnail(size: CGSize(width: 56, height: 70), radius: 9)
                sheet.show(nil)
                views.append(sheet)
            }
            let title: UILabel = switch content.emblem {
            case .none: LedgerUI.label(content.title, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.meta))
            case .check: LedgerUI.label(content.title, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
            case .sheet: LedgerUI.label(content.title, font: LedgerUI.font(LedgerType.title, .medium), color: .ledgerThemed(.ink))
            }
            title.textAlignment = .center
            title.accessibilityIdentifier = content.id
            views.append(title)
            if let text = content.detail {
                let detail = LedgerUI.label(text, font: LedgerUI.font(LedgerType.body), color: .ledgerThemed(.meta))
                detail.textAlignment = .center
                views.append(detail)
            }
            if content.add != nil {
                let pill = LedgerUIDocumentPill(String(localized: "添加附件"), fill: .ledgerThemed(.sunken))
                pill.offerOrigins { [weak self] in self?.content.add?.run($0) }
                pill.accessibilityIdentifier = "documents-empty-add"
                views.append(pill)
            }
            let column = LedgerUI.stack(views, spacing: content.emblem == .sheet ? LedgerSpace.medium : LedgerSpace.small, alignment: .center)
            let box = UIView()
            column.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(column)
            NSLayoutConstraint.activate([
                column.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                column.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
                column.leadingAnchor.constraint(greaterThanOrEqualTo: box.leadingAnchor),
                column.topAnchor.constraint(equalTo: box.topAnchor),
                column.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            ])
            pin(box, NSDirectionalEdgeInsets(top: content.emblem == .none ? 48 : 96, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
        }
    }
}

/// A round button on a well, for one action in a row.
@MainActor
final class LedgerUIDocumentPill: UIButton {
    init(_ title: String, fill: UIColor = LedgerUIPalette.well, expands: Bool = false) {
        super.init(frame: .zero)
        var style = UIButton.Configuration.plain()
        style.attributedTitle = AttributedString(title, attributes: AttributeContainer([
            .font: LedgerUI.font(LedgerType.body, .medium), .foregroundColor: UIColor.ledgerThemed(.ink),
        ]))
        style.titleLineBreakMode = .byTruncatingTail
        // The capsule is lower than what takes the tap.
        let rest: CGFloat = expands ? 0 : 4
        style.contentInsets = NSDirectionalEdgeInsets(top: 8 + rest, leading: 14, bottom: 8 + rest, trailing: 14)
        style.background.backgroundInsets = NSDirectionalEdgeInsets(top: rest, leading: 0, bottom: rest, trailing: 0)
        style.background.backgroundColor = fill
        style.cornerStyle = .capsule
        configuration = style
        configurationUpdateHandler = { $0.alpha = $0.isHighlighted ? 0.75 : 1 }
        heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        if !expands {
            setContentHuggingPriority(.required, for: .horizontal)
            setContentCompressionResistancePriority(.required, for: .horizontal)
        }
    }

    required init?(coder: NSCoder) { nil }

    /// Asks first where the file comes from.
    func offerOrigins(_ choose: @escaping (LedgerDocumentOrigin) -> Void) {
        showsMenuAsPrimaryAction = true
        menu = LedgerDocumentOrigin.menu(choose)
    }
}

extension LedgerDocumentOrigin {
    /// Where a file can come from, as a button's menu.
    @MainActor
    static func menu(_ choose: @escaping (LedgerDocumentOrigin) -> Void) -> UIMenu {
        UIMenu(children: available.map { origin in
            let action = UIAction(title: origin.title, image: UIImage(systemName: origin.systemImage)) { _ in choose(origin) }
            action.accessibilityIdentifier = "documents-origin-" + origin.rawValue
            return action
        })
    }
}

/// A file no directive names, and the button that registers it.
struct LedgerUIDocumentLoose: LedgerUIFormContent {
    /// The file's name, which tests find the button by.
    var id: String
    var paper: LedgerUIDocumentPaper
    var name: String
    var detail: String
    var ruled: Bool
    var register: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { LooseView(self) }

    private final class LooseView: LedgerUIFormContentView<LedgerUIDocumentLoose> {
        private let paper = LedgerUIDocumentThumbnail(size: CGSize(width: 40, height: 50), radius: 7)
        private let words = LedgerUIDocumentWords()
        private let button = LedgerUIDocumentPill(String(localized: "登记"))
        private let rule = LedgerUIDocumentRule()

        override func build() {
            button.addAction(UIAction { [weak self] _ in self?.content.register?.run(()) }, for: .touchUpInside)
            let line = LedgerUI.stack([paper, words, button], axis: .horizontal, spacing: 14, alignment: .center)
            let box = LedgerUI.padded(line, UIEdgeInsets(top: LedgerSpace.small, left: 0, bottom: LedgerSpace.small, right: 0))
            pin(box, NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
            rule.stand(under: box, in: self)
        }

        override func fill() {
            paper.show(content.paper)
            words.show(name: content.name, detail: content.detail)
            button.isHidden = content.register == nil
            button.accessibilityIdentifier = "documents-register-" + content.id
            button.accessibilityLabel = String(localized: "登记 \(content.name)")
            rule.isHidden = !content.ruled
        }
    }
}

/// A directive whose file is gone: choose the file again, or drop the record.
struct LedgerUIDocumentLost: LedgerUIFormContent {
    var id: String
    var paper: LedgerUIDocumentPaper
    var name: String
    var detail: String
    var path: String
    var ruled: Bool
    var choose: LedgerUIFormAction<LedgerDocumentOrigin>?
    var remove: LedgerUIFormAction<Void>?

    func makeContentView() -> any UIView & UIContentView { LostView(self) }

    private final class LostView: LedgerUIFormContentView<LedgerUIDocumentLost> {
        private let paper = LedgerUIDocumentThumbnail(size: CGSize(width: 40, height: 50), radius: 7)
        private let words = LedgerUIDocumentWords()
        private let choose = LedgerUIDocumentPill(String(localized: "重新选择文件"), fill: .ledgerThemed(.sunken), expands: true)
        private let remove = LedgerUIDocumentPill(String(localized: "删除这条记录"), fill: .ledgerThemed(.sunken), expands: true)
        private var buttons: UIStackView!
        private let rule = LedgerUIDocumentRule()

        override func build() {
            choose.offerOrigins { [weak self] in self?.content.choose?.run($0) }
            remove.addAction(UIAction { [weak self] _ in self?.content.remove?.run(()) }, for: .touchUpInside)
            buttons = LedgerUI.stack([choose, remove], axis: .horizontal, spacing: LedgerSpace.small)
            buttons.distribution = .fillEqually
            let line = LedgerUI.stack([paper, words], axis: .horizontal, spacing: 14, alignment: .top)
            let column = LedgerUI.stack([line, buttons], spacing: LedgerSpace.small)
            let box = LedgerUI.padded(column, UIEdgeInsets(top: LedgerSpace.medium, left: 0, bottom: LedgerSpace.medium, right: 0))
            pin(box, NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.page, bottom: 0, trailing: LedgerSpace.page))
            rule.stand(under: box, in: self)
        }

        override func fill() {
            paper.show(content.paper)
            words.show(name: content.name, detail: content.detail, path: content.path)
            buttons.isHidden = content.choose == nil
            remove.isHidden = content.remove == nil
            choose.accessibilityIdentifier = "documents-missing-choose-" + content.id
            remove.accessibilityIdentifier = "documents-missing-remove-" + content.id
            rule.isHidden = !content.ruled
        }
    }
}

/// A file's name, what is known of it, and its path; read as one.
@MainActor
private final class LedgerUIDocumentWords: UIView {
    private let name = UILabel()
    private let detail = UILabel()
    private let path = UILabel()

    init() {
        super.init(frame: .zero)
        for label in [name, detail, path] { label.numberOfLines = 0 }
        let column = LedgerUI.stack([name, detail, path], spacing: 2)
        column.setCustomSpacing(2 + LedgerSpace.tight, after: detail)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor), column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor), column.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    required init?(coder: NSCoder) { nil }

    func show(name: String, detail: String, path: String? = nil) {
        LedgerUI.set(self.name, name, font: LedgerUI.font(LedgerType.body, .medium), color: .ledgerThemed(.ink))
        LedgerUI.set(self.detail, detail, font: LedgerUI.font(LedgerType.note), color: .ledgerThemed(.meta))
        LedgerUI.set(self.path, path ?? "", font: LedgerUI.mono(LedgerType.note), color: .ledgerThemed(.meta))
        self.path.isHidden = path == nil
        accessibilityLabel = LedgerUI.spoken([name, detail, path ?? ""])
    }
}
#endif
