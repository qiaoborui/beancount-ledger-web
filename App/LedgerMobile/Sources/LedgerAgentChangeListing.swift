#if os(iOS)
import UIKit

/// The transactions a change touched, as the change card (before it is
/// written) and the written card (after) both list them, so a category that
/// is wrong shows at a glance. A few are listed in full. More are one block
/// per category with the payees that went there, uncategorized first, and the
/// full rows behind a button.
@MainActor
enum LedgerAgentChangeListing {
    static let listedAtOnce = 3

    static func startsOpen(_ summary: LedgerAgentChangeSummary) -> Bool { summary.items.count <= listedAtOnce }

    /// The listing's blocks, for a card's column. `strikes` crosses out rows
    /// of a write that was undone.
    static func views(_ summary: LedgerAgentChangeSummary, labels: [String: String], open: Bool, strikes: Bool = false,
                      onToggle: @escaping () -> Void) -> [UIView] {
        let groups = summary.groups(labels: labels)
        var views: [UIView] = []
        if !open, !groups.isEmpty { views.append(overview(groups, namesChange: Set(groups.map(\.change)).count > 1)) }
        if summary.items.count > listedAtOnce {
            views.append(toggle(open ? String(localized: "收起明细") : String(localized: "查看 \(summary.transactionCount) 笔明细"),
                                open: open, identifier: "ledger-agent-write-toggle", action: onToggle))
        }
        if open, !groups.isEmpty { views.append(rows(groups.flatMap(\.rows), strikes: strikes)) }
        for note in [
            summary.omitted > 0 ? String(localized: "另有 \(summary.omitted) 笔没有列出") : nil,
            summary.otherText.map { String(localized: "同时改动：\($0)") },
            summary.skippedFiles > 0 ? String(localized: "有 \(summary.skippedFiles) 个文件太大，没有逐笔统计") : nil,
        ].compactMap({ $0 }) {
            views.append(label(note, size: LedgerType.note, color: .ledgerThemed(.meta)))
        }
        return views
    }

    static func name(_ change: LedgerAgentChangeSummary.Change) -> String {
        switch change {
        case .added: String(localized: "新增")
        case .modified: String(localized: "修改")
        case .removed: String(localized: "删除")
        }
    }

    /// A line of quiet text and a chevron that opens or folds what follows.
    static func toggle(_ title: String, open: Bool, identifier: String, action: @escaping () -> Void) -> UIView {
        let chevron = UIImageView(image: LedgerAgentRowType.symbol("chevron.down", size: 10, weight: .semibold))
        chevron.tintColor = .ledgerThemed(.edge)
        chevron.transform = open ? CGAffineTransform(rotationAngle: .pi) : .identity
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        let rest = UIView()
        rest.setContentHuggingPriority(.init(1), for: .horizontal)
        let line = UIStackView(arrangedSubviews: [label(title, size: LedgerType.note, color: .ledgerThemed(.secondary)), chevron, rest])
        line.spacing = 6
        line.setCustomSpacing(0, after: chevron)
        line.alignment = .center
        let row = LedgerAgentTapRow(action: action)
        row.fill(with: line, minHeight: 44)
        row.isAccessibilityElement = true
        row.accessibilityLabel = title
        row.accessibilityValue = open ? String(localized: "已展开") : String(localized: "已收起")
        row.accessibilityTraits = .button
        row.accessibilityIdentifier = identifier
        return row
    }

    /// 餐饮 3 笔, and under it 麦当劳、星巴克 ×2: one block per category.
    private static func overview(_ groups: [LedgerAgentChangeSummary.Group], namesChange: Bool) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = LedgerSpace.medium
        for group in groups {
            let count = String(localized: "\(group.rows.count) 笔")
            let detail = label(namesChange ? name(group.change) + " " + count : count, size: LedgerType.note,
                               color: .ledgerThemed(.meta))
            detail.setContentCompressionResistancePriority(.required, for: .horizontal)
            let rest = UIView()
            rest.setContentHuggingPriority(.init(1), for: .horizontal)
            let head = UIStackView(arrangedSubviews: [LedgerAgentCategoryTag(group.category), detail, rest])
            head.spacing = LedgerSpace.small
            head.alignment = .center
            let block = UIStackView(arrangedSubviews: [head, label(group.payees(), size: LedgerType.body, color: .ledgerThemed(.ink))])
            block.axis = .vertical
            block.spacing = LedgerSpace.tight
            block.isAccessibilityElement = true
            block.accessibilityLabel = "\(group.category.text) \(detail.text ?? "")，\(group.payees())"
            block.accessibilityIdentifier = "ledger-agent-write-group"
            stack.addArrangedSubview(block)
        }
        return stack
    }

    private static func rows(_ rows: [LedgerAgentChangeSummary.Row], strikes: Bool) -> UIView {
        let list = UIStackView()
        list.axis = .vertical
        for (index, row) in rows.enumerated() {
            let line = LedgerAgentTransactionLine(
                title: row.title, subtitle: name(row.change) + " · " + row.date,
                amount: row.amount, isIncome: row.isIncome, category: row.category,
                note: row.was.map { String(localized: "原来：\($0)") },
                strikesThrough: strikes || row.change == .removed)
            line.accessibilityIdentifier = "ledger-agent-write-row"
            let padded = LedgerAgentCards.padded(line, UIEdgeInsets(top: 9, left: 0, bottom: 9, right: 0))
            if index > 0 {
                let rule = UIView()
                rule.backgroundColor = .separator
                rule.translatesAutoresizingMaskIntoConstraints = false
                padded.addSubview(rule)
                NSLayoutConstraint.activate([
                    rule.leadingAnchor.constraint(equalTo: padded.leadingAnchor),
                    rule.trailingAnchor.constraint(equalTo: padded.trailingAnchor),
                    rule.topAnchor.constraint(equalTo: padded.topAnchor),
                    rule.heightAnchor.constraint(equalToConstant: 0.5),
                ])
            }
            list.addArrangedSubview(padded)
        }
        return list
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
#endif
