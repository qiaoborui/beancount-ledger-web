import SwiftUI

/// What the assistant wrote to the ledger, under its answer: how many
/// transactions it added, edited or removed, and each one's category, read
/// from the commit itself. 撤销 stays on the card, so the way back sits next
/// to what would be undone.
struct LedgerAgentWriteCard: View {
    let write: LedgerAgentWriteRecord
    var undoing = false
    var canUndo = false
    var undoFailure: String? = nil
    var onUndo: () -> Void = {}

    @Environment(\.ledgerAccountLabels) private var labels
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var expanded: Bool?

    private var summary: LedgerAgentChangeSummary? {
        write.summary.flatMap { $0.isEmpty ? nil : $0 }
    }

    private var undone: Bool { write.undoneAt != nil }

    /// A few transactions are listed at once; more are folded behind a button.
    private var isExpanded: Bool {
        expanded ?? ((summary?.items.count ?? 0) <= Self.listedAtOnce && !undone)
    }

    static let listedAtOnce = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let summary {
                breakdown(summary)
                if !summary.items.isEmpty { listing(summary) }
                footnotes(summary)
            }
            if let undoFailure {
                Text(undoFailure).balancedFont(size: 12.5).foregroundStyle(BalancedPalette.expense)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("ledger-agent-undo-failure")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ledgerCardSurface(cornerRadius: 18)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ledger-agent-written")
    }

    // MARK: Header

    private var header: some View {
        let title = undone ? String(localized: "已撤销这次写入") : String(localized: "已写入账本")
        let detail = summary?.headline ?? String(localized: "\(write.files.count) 个文件")
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    heading(title: title, detail: detail)
                    undoButton
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    heading(title: title, detail: detail)
                    Spacer(minLength: 8)
                    undoButton
                }
            }
        }
    }

    private func heading(title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            LedgerIconWell(systemImage: undone ? "arrow.uturn.backward" : "checkmark", size: 32, inverted: !undone)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).balancedFont(size: 14.5, weight: .semibold).foregroundStyle(undone ? BalancedPalette.meta : BalancedPalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !detail.isEmpty {
                    Text(verbatim: detail).balancedFont(size: 13).foregroundStyle(BalancedPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("ledger-agent-write-headline")
                }
            }
        }
    }

    @ViewBuilder private var undoButton: some View {
        if !undone {
            Button(action: onUndo) {
                if undoing { ProgressView().controlSize(.small) } else { Text("撤销") }
            }
            .buttonStyle(.balanced(.quiet))
            .disabled(!canUndo)
            .accessibilityHint("把这次写入改回去")
            .accessibilityIdentifier("ledger-agent-undo")
        }
    }

    // MARK: Breakdown and listing

    /// 新增：餐饮 3、交通 2 — one line per kind of change, so the count and the
    /// categories are readable without opening the list.
    @ViewBuilder private func breakdown(_ summary: LedgerAgentChangeSummary) -> some View {
        let kinds: [LedgerAgentChangeSummary.Change] = [.added, .modified, .removed]
        let lines: [(LedgerAgentChangeSummary.Change, String)] = kinds.compactMap { change in
            let text = summary.breakdown(change, labels: labels)
            return text.isEmpty ? nil : (change, text)
        }
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.0) { change, text in
                    (Text(verbatim: Self.name(change) + "  ").foregroundStyle(BalancedPalette.meta)
                        + Text(verbatim: text).foregroundStyle(BalancedPalette.ink))
                        .balancedFont(size: 13)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("ledger-agent-write-breakdown-\(change.rawValue)")
                }
            }
        }
    }

    @ViewBuilder private func listing(_ summary: LedgerAgentChangeSummary) -> some View {
        let rows = summary.rows(labels: labels)
        if rows.count > Self.listedAtOnce {
            Button {
                withLedgerAnimation(LedgerMotion.expand) { expanded = !isExpanded }
            } label: {
                HStack(spacing: 6) {
                    Text(isExpanded ? String(localized: "收起明细") : String(localized: "查看 \(summary.transactionCount) 笔明细"))
                        .balancedFont(size: 13).foregroundStyle(BalancedPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(BalancedPalette.edge)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? String(localized: "已展开") : String(localized: "已收起"))
            .accessibilityIdentifier("ledger-agent-write-toggle")
        }
        if isExpanded {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    LedgerTransactionLine(
                        title: row.title,
                        subtitle: Self.name(row.change) + " · " + row.date,
                        amount: row.amount, isIncome: row.isIncome, category: row.category,
                        note: row.was.map { String(localized: "原来：\($0)") },
                        strikesThrough: undone || row.change == .removed)
                        .padding(.vertical, 9)
                        .overlay(alignment: .top) { if row.id != rows.first?.id { BalancedPalette.rule.frame(height: 1) } }
                        .accessibilityIdentifier("ledger-agent-write-row")
                }
            }
        }
    }

    @ViewBuilder private func footnotes(_ summary: LedgerAgentChangeSummary) -> some View {
        let notes = [
            summary.omitted > 0 ? String(localized: "另有 \(summary.omitted) 笔没有列出") : nil,
            summary.otherText.map { String(localized: "同时改动：\($0)") },
            summary.skippedFiles > 0 ? String(localized: "有 \(summary.skippedFiles) 个文件太大，没有逐笔统计") : nil,
        ].compactMap { $0 }
        ForEach(notes, id: \.self) { note in
            Text(verbatim: note).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func name(_ change: LedgerAgentChangeSummary.Change) -> String {
        switch change {
        case .added: String(localized: "新增")
        case .modified: String(localized: "修改")
        case .removed: String(localized: "删除")
        }
    }
}
