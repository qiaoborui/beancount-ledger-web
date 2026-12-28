#if os(iOS)
import UIKit

// MARK: - Change card

/// What the change card under a conversation shows.
struct LedgerAgentChangeContent: Equatable {
    let pending: LedgerAgentPendingEdit
    /// A turn is running: nothing can be written or discarded.
    let isBusy: Bool
    var labels: [String: String] = [:]
}

/// The draft's change against the ledger, drawn by UIKit: why it waits, the
/// transactions it touches with their categories, and the only write button.
/// The files' diffs are folded behind a line; a change that touches no
/// transaction shows them at once, the only file opened.
@MainActor
final class LedgerAgentChangeCard: UIView, LedgerAgentSizedRow {
    private let column = UIStackView()
    private var content: LedgerAgentChangeContent?
    private var onWrite: () -> Void = {}
    private var onDiscard: () -> Void = {}
    private var context: LedgerAgentRowContext?
    private var expanded: Set<String> = []
    /// Keys of `expanded` that are not a file's path.
    private static let rowsKey = "#rows", filesKey = "#files"
    private var unfolding: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .ledgerThemed(.sunken)
        layer.cornerRadius = LedgerRound.card
        layer.cornerCurve = .continuous
        accessibilityIdentifier = "ledger-agent-change"
        column.axis = .vertical
        column.alignment = .fill
        LedgerAgentCards.pin(column, in: self, insets: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func height(for width: CGFloat) -> CGFloat { LedgerAgentCards.height(of: column, width: width, insets: .zero) }

    func show(_ content: LedgerAgentChangeContent, onWrite: @escaping () -> Void, onDiscard: @escaping () -> Void,
              context: LedgerAgentRowContext) {
        self.onWrite = onWrite
        self.onDiscard = onDiscard
        self.context = context
        guard content != self.content else { return }
        // Another change starts folded again, but for a short list.
        if content.pending.review?.id != self.content?.pending.review?.id {
            expanded = content.pending.review?.summary.map(LedgerAgentChangeListing.startsOpen) == true ? [Self.rowsKey] : []
        }
        self.content = content
        rebuild()
    }

    /// A file or a list opened or closed: the card unfolds in place, and the list
    /// keeps following its end as before.
    private func toggle(_ path: String) {
        let old = bounds.height
        let picture = snapshotView(afterScreenUpdates: false)
        expanded.formSymmetricDifference([path])
        rebuild()
        let new = height(for: bounds.width)
        let animated = window != nil && old > 0 && LedgerAgentUnfold.animates
        if animated {
            unfolding?()
            unfolding = LedgerAgentUnfold.run(self, content: column, from: old, to: new, picture: new < old ? picture : nil)
        }
        LedgerAgentUnfold.resized(self, by: new - old, animated: animated)
    }

    private func rebuild() {
        guard let content else { return }
        let pending = content.pending
        for view in column.arrangedSubviews { view.removeFromSuperview() }

        let title = UILabel()
        title.text = Self.title(pending)
        title.font = LedgerAgentRowType.font(LedgerType.body, .semibold)
        title.textColor = .label
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [title, UIView()])
        header.alignment = .center
        header.spacing = 12
        let summary = pending.review?.summary.flatMap { $0.transactionCount > 0 ? $0 : nil }
        if let review = pending.review, summary == nil { header.addArrangedSubview(Self.counts(review.added, review.removed)) }
        column.addArrangedSubview(LedgerAgentCards.padded(header, UIEdgeInsets(top: 16, left: 16, bottom: 0, right: 16)))

        if let reason = pending.holdReason, pending.status == .ready {
            let label = UILabel()
            label.text = reason
            label.font = LedgerAgentRowType.font(LedgerType.body)
            label.textColor = .label
            label.numberOfLines = 0
            column.addArrangedSubview(LedgerAgentCards.padded(label, UIEdgeInsets(top: 4, left: 16, bottom: 0, right: 16)))
        }
        let note = note(pending)
        column.addArrangedSubview(LedgerAgentCards.padded(note, UIEdgeInsets(top: 4, left: 16, bottom: 12, right: 16)))

        if let summary {
            let listing = UIStackView(arrangedSubviews: LedgerAgentChangeListing.views(
                summary, labels: content.labels, open: expanded.contains(Self.rowsKey)) { [weak self] in self?.toggle(Self.rowsKey) })
            listing.axis = .vertical
            column.addArrangedSubview(LedgerAgentCards.padded(listing, UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)))
            let open = expanded.contains(Self.filesKey)
            let line = LedgerAgentChangeListing.toggle(open ? String(localized: "收起文件改动") : String(localized: "查看文件改动"), open: open,
                                                       identifier: "ledger-agent-change-files") { [weak self] in self?.toggle(Self.filesKey) }
            column.addArrangedSubview(LedgerAgentCards.padded(line, UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)))
        }

        if let review = pending.review, summary == nil || expanded.contains(Self.filesKey) {
            let files = UIStackView()
            files.axis = .vertical
            files.alignment = .fill
            for file in review.files { files.addArrangedSubview(fileRow(file, single: review.files.count == 1)) }
            column.addArrangedSubview(LedgerAgentCards.padded(files, UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)))
        }

        let busy = content.isBusy || pending.status == .writing
        let buttons = UIStackView()
        buttons.spacing = LedgerSpace.small
        let discard = LedgerAgentCapsuleButton(pending.review == nil ? String(localized: "放弃草稿") : String(localized: "放弃改动"),
                                               variant: .quiet) { [weak self] in self?.onDiscard() }
        discard.accessibilityIdentifier = "ledger-agent-discard"
        discard.isEnabled = !busy
        if pending.review != nil { discard.setContentHuggingPriority(.required, for: .horizontal) }
        discard.setContentCompressionResistancePriority(.required, for: .horizontal)
        buttons.addArrangedSubview(discard)
        if pending.review != nil {
            let write = LedgerAgentCapsuleButton(String(localized: "写入账本"), variant: .primary) { [weak self] in self?.onWrite() }
            write.accessibilityIdentifier = "ledger-agent-write"
            write.isEnabled = !busy && pending.status == .ready
            if pending.status == .writing {
                write.configuration?.showsActivityIndicator = true
                write.configuration?.attributedTitle = nil
                write.accessibilityLabel = String(localized: "写入账本")
            }
            buttons.addArrangedSubview(write)
        }
        column.addArrangedSubview(LedgerAgentCards.padded(buttons, UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)))
    }

    private func note(_ pending: LedgerAgentPendingEdit) -> UIView {
        let note = LedgerAgentReplyTextView()
        let lines = NSMutableParagraphStyle()
        lines.lineBreakStrategy = .standard
        note.attributedText = NSAttributedString(string: Self.note(pending), attributes: [
            .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: Self.noteColor(pending), .paragraphStyle: lines,
        ])
        return note
    }

    /// A file: its path, 新文件 or 删除, its counts and a chevron; opened, its
    /// diff. A hairline over each.
    private func fileRow(_ file: LedgerAgentFileDiff, single: Bool) -> UIView {
        let open = single || expanded.contains(file.path)
        let row = UIStackView()
        row.axis = .vertical
        row.spacing = 8
        let header = LedgerAgentTapRow { [weak self] in self?.toggle(file.path) }
        header.isEnabled = !single
        let path = UILabel()
        path.text = file.path
        path.font = LedgerAgentRowType.mono(LedgerType.note)
        path.textColor = .label
        path.lineBreakMode = .byTruncatingMiddle
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [path])
        line.spacing = 8
        line.alignment = .firstBaseline
        switch file.change {
        case .added: line.addArrangedSubview(Self.tag(String(localized: "新文件"), color: .secondaryLabel))
        case .removed: line.addArrangedSubview(Self.tag(String(localized: "删除"), color: .ledgerThemed(.expense)))
        case .modified: break
        }
        let spacer = UILabel()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        line.addArrangedSubview(spacer)
        line.addArrangedSubview(Self.counts(file.added, file.removed))
        if !single {
            let chevron = UIImageView(image: LedgerAgentRowType.symbol("chevron.down", size: 10, weight: .semibold))
            chevron.tintColor = .systemGray3
            chevron.transform = open ? CGAffineTransform(rotationAngle: .pi) : .identity
            chevron.setContentHuggingPriority(.required, for: .horizontal)
            let holder = UIView()
            chevron.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(chevron)
            NSLayoutConstraint.activate([
                chevron.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
                chevron.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                holder.widthAnchor.constraint(equalTo: chevron.widthAnchor),
                holder.heightAnchor.constraint(equalToConstant: 12),
            ])
            line.addArrangedSubview(holder)
            line.alignment = .center
        }
        header.fill(with: line, minHeight: 44)
        header.isAccessibilityElement = true
        header.accessibilityLabel = [file.path, file.change == .added ? String(localized: "新文件") : nil,
                                     file.added > 0 ? "+\(file.added)" : nil, file.removed > 0 ? "−\(file.removed)" : nil]
            .compactMap { $0 }.joined(separator: " ")
        header.accessibilityValue = open ? "已展开" : "已收起"
        header.accessibilityTraits = single ? [.button, .notEnabled] : .button
        row.addArrangedSubview(header)
        if open { row.addArrangedSubview(diff(file)) }
        let rule = UIView()
        rule.backgroundColor = .separator
        let container = LedgerAgentCards.padded(row, UIEdgeInsets(top: 0.5, left: 0, bottom: 0, right: 0))
        rule.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(rule)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rule.topAnchor.constraint(equalTo: container.topAnchor),
            rule.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        return container
    }

    /// The file's lines in a band of the page's colour that scrolls sideways.
    private func diff(_ file: LedgerAgentFileDiff) -> UIView {
        let text = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 1
        for (index, line) in file.lines.enumerated() {
            let (prefix, color): (String, UIColor) = switch line.kind {
            case .context: ("  ", .secondaryLabel)
            case .added: ("+ ", .ledgerThemed(.income))
            case .removed: ("- ", .ledgerThemed(.expense))
            case .gap: ("  … ", .systemGray3)
            }
            text.append(NSAttributedString(string: (index == 0 ? "" : "\n") + prefix + line.text, attributes: [
                .font: LedgerAgentRowType.mono(LedgerType.note), .foregroundColor: color, .paragraphStyle: paragraph,
            ]))
        }
        let body = LedgerAgentReplyTextView()
        body.attributedText = text
        let width = ceil(text.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin], context: nil).width) + 1
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        scroll.backgroundColor = .ledgerThemed(.page)
        scroll.layer.cornerRadius = LedgerRound.small
        scroll.layer.cornerCurve = .continuous
        body.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(body)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 10),
            body.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 12),
            scroll.contentLayoutGuide.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: 12),
            scroll.contentLayoutGuide.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: 10),
            body.widthAnchor.constraint(equalToConstant: width),
            scroll.frameLayoutGuide.heightAnchor.constraint(equalTo: scroll.contentLayoutGuide.heightAnchor),
        ])
        return LedgerAgentCards.padded(scroll, UIEdgeInsets(top: 0, left: 0, bottom: 12, right: 0))
    }

    private static func tag(_ text: String, color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = LedgerAgentRowType.font(LedgerType.note)
        label.textColor = color
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }

    /// `+3 −1`, green and red, in mono.
    static func counts(_ added: Int, _ removed: Int) -> UILabel {
        let text = NSMutableAttributedString()
        let font = LedgerAgentRowType.mono(LedgerType.note)
        if added > 0 { text.append(NSAttributedString(string: "+\(added)", attributes: [.font: font, .foregroundColor: UIColor.ledgerThemed(.income)])) }
        if removed > 0 {
            if added > 0 { text.append(NSAttributedString(string: " ", attributes: [.font: font, .kern: 6 - font.spaceWidth])) }
            text.append(NSAttributedString(string: "−\(removed)", attributes: [.font: font, .foregroundColor: UIColor.ledgerThemed(.expense)]))
        }
        let label = UILabel()
        label.attributedText = text
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }

    private static func title(_ pending: LedgerAgentPendingEdit) -> String {
        switch pending.status {
        case .conflict: String(localized: "和账本的新改动冲突")
        case .invalid: String(localized: "草稿没有通过校验")
        default: pending.review?.summary.flatMap { $0.headline.isEmpty ? nil : $0.headline }
            ?? String(localized: "改动 \(pending.review?.files.count ?? 0) 个文件")
        }
    }

    private static func note(_ pending: LedgerAgentPendingEdit) -> String {
        switch pending.status {
        case .ready:
            return String(localized: "校验通过，写入后可以撤回")
        case .writing: return String(localized: "正在写入…")
        case let .invalid(message): return message + "\n" + String(localized: "可以让 Pilot 接着修，或者放弃草稿。")
        case let .conflict(paths): return String(localized: "对话期间账本有了新的改动，和草稿改到了同一处：\(paths.joined(separator: "、"))。可以让 Pilot 基于最新账本重改这些地方，或者放弃草稿。")
        case let .failed(message): return String(localized: "没有写入：") + message
        }
    }

    private static func noteColor(_ pending: LedgerAgentPendingEdit) -> UIColor {
        switch pending.status {
        case .invalid, .conflict, .failed: .ledgerThemed(.expense)
        default: .secondaryLabel
        }
    }
}

// MARK: - Recap card

/// What the recap card shows.
struct LedgerAgentRecapContent: Equatable {
    let recap: LedgerAgentRecap?
    let isCurrent: Bool
    let isWorking: Bool
    let error: String?
}

/// The recap at the bottom of a conversation, drawn by UIKit: what was
/// asked, found and changed, so a user coming back knows where things
/// stand, under a hairline. Before there is one, a single quiet line that
/// asks for it.
@MainActor
final class LedgerAgentRecapCardView: UIView, LedgerAgentSizedRow {
    private let column = UIStackView()
    private let rule = UIView()
    private static let insets = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
    private var content: LedgerAgentRecapContent?
    private var onSummarize: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "ledger-agent-recap-card"
        rule.backgroundColor = .separator
        rule.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rule)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.topAnchor.constraint(equalTo: topAnchor),
            rule.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        column.axis = .vertical
        column.spacing = 8
        column.alignment = .fill
        LedgerAgentCards.pin(column, in: self, insets: Self.insets)
    }

    required init?(coder: NSCoder) { nil }

    func height(for width: CGFloat) -> CGFloat {
        LedgerAgentCards.height(of: column, width: width, insets: Self.insets)
    }

    func show(_ content: LedgerAgentRecapContent, onSummarize: @escaping () -> Void) {
        self.onSummarize = onSummarize
        guard content != self.content else { return }
        self.content = content
        rebuild()
    }

    private func rebuild() {
        guard let content else { return }
        for view in column.arrangedSubviews { view.removeFromSuperview() }
        let titled = content.recap != nil || content.isWorking
        rule.isHidden = !titled

        let label = UILabel()
        label.attributedText = NSAttributedString(string: String(localized: "回顾"), attributes: [
            .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: UIColor.secondaryLabel,
        ])
        // As `BalancedSectionLabel`: the label at the foot of 28pt, and what
        // stands at the end on its baseline.
        let header = UIView()
        label.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(label)
        let floor = header.heightAnchor.constraint(equalToConstant: 0)
        floor.priority = .fittingSizeLevel
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            label.bottomAnchor.constraint(equalTo: header.topAnchor, constant: 28),
            header.bottomAnchor.constraint(greaterThanOrEqualTo: label.bottomAnchor),
            floor,
        ])
        let font = LedgerAgentRowType.font(LedgerType.note)
        func end(_ view: UIView, baseline: Bool) {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
            NSLayoutConstraint.activate([
                header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                view.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
                view.topAnchor.constraint(greaterThanOrEqualTo: header.topAnchor),
                header.bottomAnchor.constraint(greaterThanOrEqualTo: view.bottomAnchor),
                // A button's title sits in its middle: its middle is half the
                // line above the label's baseline.
                baseline ? view.centerYAnchor.constraint(equalTo: label.firstBaselineAnchor, constant: -(font.ascender + font.descender) / 2)
                    : view.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            ])
        }
        if content.isWorking {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
            spinner.startAnimating()
            end(spinner, baseline: false)
        } else if content.recap != nil {
            let refresh = UIButton(configuration: .plain())
            refresh.configuration?.contentInsets = .zero
            refresh.configuration?.attributedTitle = AttributedString(
                content.isCurrent ? String(localized: "重新总结") : String(localized: "更新"),
                attributes: AttributeContainer([.font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: UIColor.secondaryLabel]))
            refresh.configuration?.background.backgroundColorTransformer = UIConfigurationColorTransformer { $0 }
            refresh.configurationUpdateHandler = { $0.alpha = $0.isHighlighted ? 0.6 : 1 }
            refresh.addAction(UIAction { [weak self] _ in self?.onSummarize() }, for: .touchUpInside)
            refresh.accessibilityIdentifier = "ledger-agent-recap-refresh"
            refresh.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
            end(refresh, baseline: true)
        }
        if titled { column.addArrangedSubview(header) }

        if let recap = content.recap {
            let points = UIStackView()
            points.axis = .vertical
            points.spacing = 6
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            paragraph.lineBreakStrategy = .standard
            for point in recap.points {
                let dot = UILabel()
                dot.text = "·"
                dot.font = LedgerAgentRowType.font(LedgerType.note, .semibold)
                dot.textColor = .secondaryLabel
                dot.setContentHuggingPriority(.required, for: .horizontal)
                let text = LedgerAgentReplyTextView()
                text.attributedText = NSAttributedString(string: point, attributes: [
                    .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: paragraph,
                ])
                let line = UIStackView(arrangedSubviews: [dot, text])
                line.spacing = 8
                line.alignment = .firstBaseline
                points.addArrangedSubview(line)
            }
            points.alpha = content.isCurrent ? 1 : 0.6
            column.addArrangedSubview(points)
            if !content.isCurrent {
                column.addArrangedSubview(Self.label(String(localized: "之后又聊了几句，点「更新」重新总结。"), size: LedgerType.note,
                                                     color: .secondaryLabel))
            }
        } else if !content.isWorking {
            let summarize = UIButton(configuration: .plain())
            var configuration = UIButton.Configuration.plain()
            configuration.contentInsets = .zero
            configuration.image = LedgerAgentRowType.symbol("text.append", size: 13)
            configuration.imagePadding = 4
            configuration.baseForegroundColor = .secondaryLabel
            configuration.attributedTitle = AttributedString(String(localized: "总结这次对话"), attributes: AttributeContainer([
                .font: LedgerAgentRowType.font(LedgerType.note), .foregroundColor: UIColor.secondaryLabel,
            ]))
            configuration.background.backgroundColorTransformer = UIConfigurationColorTransformer { $0 }
            summarize.configuration = configuration
            summarize.configurationUpdateHandler = { $0.alpha = $0.isHighlighted ? 0.6 : 1 }
            summarize.contentHorizontalAlignment = .leading
            summarize.addAction(UIAction { [weak self] _ in self?.onSummarize() }, for: .touchUpInside)
            summarize.accessibilityIdentifier = "ledger-agent-recap"
            summarize.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
            column.addArrangedSubview(summarize)
        } else {
            column.addArrangedSubview(Self.label(String(localized: "正在总结…"), size: LedgerType.note, color: .secondaryLabel))
        }
        if let error = content.error, !content.isWorking {
            let label = Self.label(error, size: LedgerType.note, color: .ledgerThemed(.expense))
            label.numberOfLines = 3
            column.addArrangedSubview(label)
        }
    }

    private static func label(_ text: String, size: CGFloat, color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = LedgerAgentRowType.font(size)
        label.textColor = color
        label.numberOfLines = 0
        return label
    }
}

/// Small layout helpers the cards share.
@MainActor
enum LedgerAgentCards {
    /// A card's height at a width: its column measured on its own, so the
    /// cell takes it rather than the list's estimate.
    static func height(of column: UIView, width: CGFloat, insets: UIEdgeInsets) -> CGFloat {
        guard width > 0 else { return 0 }
        let inner = column.systemLayoutSizeFitting(CGSize(width: width - insets.left - insets.right, height: 0),
                                                   withHorizontalFittingPriority: .required,
                                                   verticalFittingPriority: .fittingSizeLevel).height
        let scale = column.window?.screen.scale ?? 3
        return ceil((inner + insets.top + insets.bottom) * scale) / scale
    }

    static func pin(_ view: UIView, in container: UIView, insets: UIEdgeInsets) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: insets.right),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: insets.bottom),
        ])
    }

    static func padded(_ view: UIView, _ insets: UIEdgeInsets) -> UIView {
        let container = UIView()
        pin(view, in: container, insets: insets)
        return container
    }
}

private extension UIFont {
    var spaceWidth: CGFloat { (" " as NSString).size(withAttributes: [.font: self]).width }
}
#endif
