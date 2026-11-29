import SwiftUI
import UIKit

struct TransactionContextLine: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let transaction: LedgerTransaction
    let accountLabels: [String: String]

    var body: some View {
        let category = TransactionCategoryPresentation(transaction: transaction, accountLabels: accountLabels).label
        let note = transaction.payee.isEmpty ? "" : transaction.narration
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 4))
        layout {
            Text(category)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LedgerPalette.olive)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .layoutPriority(1)
                .accessibilityIdentifier("transaction-category-\(transaction.source.line)")
            if !note.isEmpty {
                Text("· \(note)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let tags = transaction.tags, !tags.isEmpty {
                Image(systemName: "tag")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel(tags.map { "#\($0)" }.joined(separator: " "))
            }
        }
    }
}

struct TransactionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let transaction: LedgerTransaction
    let accountLabels: [String: String]
    let selectionState: Bool?
    let mutationPhase: LedgerTransactionMutationPhase?

    init(
        transaction: LedgerTransaction,
        accountLabels: [String: String] = [:],
        selectionState: Bool? = nil,
        mutationPhase: LedgerTransactionMutationPhase? = nil
    ) {
        self.transaction = transaction
        self.accountLabels = accountLabels
        self.selectionState = selectionState
        self.mutationPhase = mutationPhase
    }

    private var presentation: TransactionPresentation {
        TransactionPresentation(transaction: transaction)
    }

    private var headingLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
    }

    private var categoryVisual: TransactionVisualCategory {
        TransactionVisualCategory.resolve(
            transaction: transaction,
            presentation: presentation,
            accountLabels: accountLabels
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: LedgerRadius.sm, style: .continuous)
                    .fill(categoryVisual.color.opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: categoryVisual.iconName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(categoryVisual.color)
            }

            VStack(alignment: .leading, spacing: 4) {
                headingLayout {
                    Text(presentation.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(LedgerPalette.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    AmountLabel(
                        minorUnits: presentation.minorUnits,
                        currency: presentation.currency,
                        prefix: amountPrefix(presentation.kind),
                        font: .system(size: 15.5, weight: .semibold, design: .monospaced),
                        color: amountColor(presentation.kind)
                    )
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityIdentifier("transaction-card-amount-\(transaction.source.line)")

                    if let selectionState {
                        Image(systemName: selectionState ? "checkmark.circle.fill" : "circle")
                            .font(.system(.title3, design: .default, weight: .semibold))
                            .foregroundStyle(selectionState ? LedgerPalette.cobalt : LedgerPalette.secondary)
                            .frame(width: 28, height: 28)
                            .accessibilityIdentifier("transaction-card-selection-\(transaction.source.line)")
                    }
                }

                TransactionContextLine(transaction: transaction, accountLabels: accountLabels)

                if let mutationPhase {
                    TransactionMutationBadge(phase: mutationPhase)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, LedgerLayout.rowVerticalInset)
        .contentShape(Rectangle())
    }
}

struct TransactionMutationBadge: View {
    let phase: LedgerTransactionMutationPhase

    private var presentation: (title: String, image: String, color: Color) {
        switch phase {
        case .pending: (String(localized: "正在验证并保存"), "clock.arrow.circlepath", LedgerPalette.cobalt)
        case .confirmed: (String(localized: "已保存 · 正在更新"), "checkmark.circle", LedgerPalette.success)
        case .failed: (String(localized: "未保存 · 已恢复"), "arrow.uturn.backward.circle", LedgerPalette.risk)
        }
    }

    var body: some View {
        Label(presentation.title, systemImage: presentation.image)
            .font(.system(.caption2, design: .default, weight: .semibold))
            .foregroundStyle(presentation.color)
            .contentTransition(.opacity)
            .accessibilityIdentifier("transaction-mutation-state")
    }
}

struct TransactionMoneyFlowLeg: Identifiable, Sendable {
    let id: String
    let account: String
    let label: String
    let iconName: String
    let iconColor: Color
    let amount: Int
    let currency: String
}

struct TransactionMoneyFlow: Sendable {
    let fromLegs: [TransactionMoneyFlowLeg]
    let toLegs: [TransactionMoneyFlowLeg]

    static func build(
        transaction: LedgerTransaction,
        accountLabels: [String: String],
        defaultCurrency: String
    ) -> TransactionMoneyFlow {
        var outflows: [TransactionMoneyFlowLeg] = []
        var inflows: [TransactionMoneyFlowLeg] = []
        for (index, posting) in transaction.postings.enumerated() where posting.amount != 0 {
            let alias = accountLabels[posting.account].flatMap { $0 == posting.account ? nil : $0 }
            let label = alias ?? posting.account.split(separator: ":").last.map(String.init) ?? posting.account
            let visual = TransactionVisualCategory.resolve(account: posting.account, label: label)
            let leg = TransactionMoneyFlowLeg(
                id: "\(posting.account)-\(index)", account: posting.account, label: label,
                iconName: visual.iconName, iconColor: visual.color,
                amount: posting.amount, currency: posting.currency ?? defaultCurrency)
            if posting.amount < 0 { outflows.append(leg) }
            else { inflows.append(leg) }
        }
        return TransactionMoneyFlow(fromLegs: outflows, toLegs: inflows)
    }
}

/// Stable columns for both simple and split transactions. Each leg keeps its
/// own currency; unrelated currencies must never be added into a flow total.
struct TransactionMoneyFlowView: View {
    let flow: TransactionMoneyFlow
    var compact: Bool = false
    var isShareReceipt: Bool = false
    @State private var selectedLeg: TransactionMoneyFlowLeg?

    var body: some View {
        if !flow.fromLegs.isEmpty || !flow.toLegs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("资金流向").balancedFont(size: 12.5, weight: .medium).foregroundStyle(BalancedPalette.meta)
                HStack(alignment: .top, spacing: 12) {
                    column(String(localized: "来源"), legs: flow.fromLegs)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(BalancedPalette.edge)
                        .padding(.top, 38)
                        .accessibilityHidden(true)
                    column(String(localized: "去向"), legs: flow.toLegs)
                }
            }
            .accessibilityIdentifier("transaction-money-flow")
            .sheet(item: $selectedLeg) { leg in
                NavigationStack {
                    List {
                        Section {
                            Text(leg.label).balancedFont(size: 15)
                            Text(leg.account).balancedMono(size: 11.5).foregroundStyle(BalancedPalette.meta).textSelection(.enabled)
                        } header: { TerminalSectionLabel(text: String(localized: "账户")) }
                        Section {
                            AmountLabel(minorUnits: leg.amount, currency: leg.currency,
                                font: BalancedWeight.text.font(size: 15))
                                .monospacedDigit()
                        } header: { TerminalSectionLabel(text: String(localized: "本笔金额")) }
                    }
                    .navigationTitle("资金分录")
                    .terminalNativeChrome()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { selectedLeg = nil }
                    } }
                }
                .presentationDetents([.medium, .large])
                .ledgerPrivacyProtectedSheet()
            }
        }
    }

    private func column(_ title: String, legs: [TransactionMoneyFlowLeg]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
            ForEach(legs) { leg in
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: outlineGlyph(leg.iconName))
                        .font(.system(size: 15, weight: .light))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(BalancedPalette.ink)
                        .frame(width: 28, height: 28)
                        .overlay {
                            Circle().stroke(BalancedPalette.edge, lineWidth: 1)
                        }
                    Text(leg.label)
                        .balancedFont(size: 14, weight: .medium)
                        .foregroundStyle(BalancedPalette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(leg.account)
                        .balancedMono(size: 11)
                        .foregroundStyle(BalancedPalette.meta)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Group {
                        if isShareReceipt {
                            // ImageRenderer has no LedgerSession environment. Explicit exports
                            // use the same standalone amount presentation as the receipt header.
                            ShareAmountText(minorUnits: leg.amount, currency: leg.currency,
                                font: BalancedWeight.medium.font(size: 14))
                        } else {
                            AmountLabel(minorUnits: leg.amount, currency: leg.currency,
                                font: BalancedWeight.medium.font(size: 14),
                                color: BalancedPalette.ink)
                        }
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .contentShape(Rectangle())
                .onTapGesture { if !compact { selectedLeg = leg } }
                .accessibilityAddTraits(compact ? [] : .isButton)
                .accessibilityHint(compact ? "" : "查看账户全称与金额")
            }
            if legs.isEmpty {
                Text("无对应分录").balancedFont(size: 12).foregroundStyle(BalancedPalette.meta)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}
