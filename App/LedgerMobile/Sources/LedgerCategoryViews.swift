import SwiftUI

// The one way a list of transactions says what each one was booked to: the
// category tag and the transaction line. The assistant's write summary, its
// `transactions` visual and the import review use them, so a category reads
// the same everywhere and a missing one is as hard to miss in each.

private struct LedgerAccountLabelsKey: EnvironmentKey {
    static let defaultValue: [String: String] = [:]
}

extension EnvironmentValues {
    /// Account → the name the person gave it, as `TransactionCategoryPresentation`
    /// takes them. Empty where the page has no ledger.
    var ledgerAccountLabels: [String: String] {
        get { self[LedgerAccountLabelsKey.self] }
        set { self[LedgerAccountLabelsKey.self] = newValue }
    }
}

/// A category as a capsule. Uncategorized is outlined in the expense colour
/// with a question mark, so it stands out from the filled, quiet ones. The
/// text wraps instead of truncating: at accessibility sizes the name is the
/// point.
struct LedgerCategoryTag: View {
    let label: LedgerCategoryLabel
    var identifier: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if label.isUncategorized {
                Image(systemName: "questionmark.circle.fill").font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(verbatim: label.text)
                .balancedFont(size: LedgerType.note, weight: label.isUncategorized ? .semibold : .regular, relativeTo: .caption)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .foregroundStyle(label.isUncategorized ? BalancedPalette.expense : BalancedPalette.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background {
            if label.isUncategorized {
                Capsule().strokeBorder(BalancedPalette.expense, lineWidth: 1)
                    .background(Capsule().fill(BalancedPalette.expense.opacity(0.10)))
            } else {
                Capsule().fill(LedgerCardPalette.well)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label.isUncategorized ? String(localized: "未分类") : String(localized: "分类：\(label.text)"))
        .accessibilityIdentifier(identifier ?? (label.isUncategorized ? "ledger-category-uncategorized" : "ledger-category-tag"))
    }
}

/// One transaction as a line: what it was, when, the amount, and its category
/// tag. Side by side at ordinary sizes; stacked at accessibility sizes, where
/// nothing is cut to fit.
struct LedgerTransactionLine: View {
    let title: String
    var subtitle: String? = nil
    let amount: String
    var isIncome = false
    let category: LedgerCategoryLabel
    /// A short note under the line, such as what an edit changed.
    var note: String? = nil
    var strikesThrough = false
    var showsAmountSign = true

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    titleBlock
                    HStack(alignment: .firstTextBaseline, spacing: 8) { amountText; Spacer(minLength: 0) }
                    LedgerCategoryTag(label: category)
                    noteText
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        titleBlock.frame(maxWidth: .infinity, alignment: .leading)
                        amountText
                    }
                    LedgerCategoryTag(label: category)
                    noteText
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
                .strikethrough(strikesThrough)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var amountText: some View {
        Text(verbatim: (showsAmountSign ? (isIncome ? "+" : "−") : "") + amount)
            .balancedFont(size: LedgerType.body, weight: .medium).monospacedDigit()
            .foregroundStyle(isIncome ? BalancedPalette.income : BalancedPalette.ink)
            .strikethrough(strikesThrough)
            .fixedSize()
    }

    @ViewBuilder private var noteText: some View {
        if let note, !note.isEmpty {
            Text(verbatim: note).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
