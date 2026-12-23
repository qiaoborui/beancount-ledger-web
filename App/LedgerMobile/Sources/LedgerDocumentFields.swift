import SwiftUI

// The pieces the 附件 pages share: section headings, the 账户 / 日期 / 标签 card
// and its editors, and a related transaction.

/// A section's title at the page's edge, with a count or a note at the end.
struct LedgerDocumentHeading: View {
    let title: String
    var trailing: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: LedgerSpace.medium) { titleText; Spacer(minLength: 0); note }
            VStack(alignment: .leading, spacing: LedgerSpace.tight) { titleText; note }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var titleText: some View {
        Text(title).balancedFont(size: LedgerType.body, weight: .semibold).foregroundStyle(BalancedPalette.ink)
    }

    @ViewBuilder private var note: some View {
        if let trailing {
            Text(trailing).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).monospacedDigit()
        }
    }
}

/// A round button on a well, for one action in a row.
struct LedgerDocumentPill: View {
    let title: String
    var fill = LedgerCardPalette.well
    var expands = false

    var body: some View {
        Text(title).balancedFont(size: LedgerType.body, weight: .medium).foregroundStyle(BalancedPalette.ink)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: expands ? .infinity : nil, minHeight: expands ? 44 : 36)
            .background(fill, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// What can be changed about a document without touching its file.
struct LedgerDocumentValues: Equatable, Sendable {
    var account: String
    var date: String
    var tags: [String]
}

enum LedgerDocumentField: String, Identifiable, CaseIterable {
    case account, date, tags

    var id: String { rawValue }
    var title: String {
        switch self {
        case .account: String(localized: "账户")
        case .date: String(localized: "日期")
        case .tags: String(localized: "标签")
        }
    }
}

struct LedgerDocumentFieldsCard: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let values: LedgerDocumentValues
    var tagNote: String?
    let editable: Bool
    let onEdit: (LedgerDocumentField) -> Void

    var body: some View {
        LedgerCard {
            ForEach(LedgerDocumentField.allCases) { field in
                Button { onEdit(field) } label: { row(field) }
                    .buttonStyle(LedgerCardPressStyle(cornerRadius: 0))
                    .disabled(!editable)
                    .accessibilityIdentifier("documents-field-\(field.rawValue)")
            }
        }
    }

    private func row(_ field: LedgerDocumentField) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: LedgerSpace.tight))
            : AnyLayout(HStackLayout(spacing: LedgerSpace.medium))
        return layout {
            Text(field.title).foregroundStyle(BalancedPalette.secondary).layoutPriority(1)
            HStack(spacing: LedgerSpace.medium) {
                VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                    Text(value(field) ?? String(localized: "未设置"))
                        .fontWeight(.medium)
                        .foregroundStyle(value(field) == nil ? BalancedPalette.meta : BalancedPalette.ink)
                        .monospacedDigit()
                    if field == .tags, !values.tags.isEmpty, let tagNote {
                        Text(tagNote).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    }
                }
                .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                if editable { LedgerCardChevron() }
            }
        }
        .balancedFont(size: LedgerType.body)
        .padding(.horizontal, LedgerSpace.card)
        .padding(.vertical, 10)
        .frame(minHeight: 50)
        .overlay(alignment: .top) {
            BalancedPalette.rule.frame(height: 0.5).padding(.horizontal, LedgerSpace.card).offset(y: -0.5)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func value(_ field: LedgerDocumentField) -> String? {
        switch field {
        case .account:
            guard !values.account.isEmpty else { return nil }
            return LedgerDocumentPresentation.accountLabel(values.account,
                labels: TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? []))
        case .date: return values.date.isEmpty ? nil : LedgerDocumentPresentation.longDate(values.date)
        case .tags: return values.tags.isEmpty ? nil : values.tags.map { "#" + $0 }.joined(separator: " ")
        }
    }
}

/// Changes one field in a sheet and hands back all of them.
struct LedgerDocumentFieldSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss

    let field: LedgerDocumentField
    let values: LedgerDocumentValues
    let onSave: (LedgerDocumentValues) -> Void

    @State private var day: Date
    @State private var tags: String
    @State private var errorMessage: String?
    @FocusState private var editingTags: Bool

    init(field: LedgerDocumentField, values: LedgerDocumentValues, onSave: @escaping (LedgerDocumentValues) -> Void) {
        self.field = field
        self.values = values
        self.onSave = onSave
        _day = State(initialValue: LedgerDateRange.parse(values.date) ?? Date())
        _tags = State(initialValue: values.tags.joined(separator: " "))
    }

    var body: some View {
        NavigationStack {
            Group {
                switch field {
                case .account: accountPicker
                case .date: datePicker
                case .tags: tagEditor
                }
            }
            .background(BalancedPalette.page)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                if field != .account {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成", action: save).accessibilityIdentifier("documents-field-done")
                    }
                }
            }
            .navigationTitle(field.title)
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(BalancedPalette.ink)
        .presentationDetents(field == .account ? [.large] : field == .date ? [.height(480), .large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// The picker closes the sheet by itself once an account is chosen.
    private var accountPicker: some View {
        LedgerAccountPicker(
            title: String(localized: "选择账户"),
            accounts: (session.ledger?.accounts ?? []).filter { $0.active || $0.account == values.account }
                .sorted { $0.displayLabel.localizedStandardCompare($1.displayLabel) == .orderedAscending }
                .map { LedgerAccountChoice(account: $0.account, label: $0.displayLabel, group: $0.group, active: $0.active) },
            selection: Binding(get: { values.account }, set: { account in
                var changed = values
                changed.account = account
                onSave(changed)
            }))
    }

    private var datePicker: some View {
        ScrollView {
            DatePicker("日期", selection: $day, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .padding(.horizontal, LedgerSpace.page)
        }
    }

    private var tagEditor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LedgerSpace.small) {
                TextField("例如 trip-2026", text: $tags, axis: .vertical)
                    .balancedFont(size: LedgerType.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($editingTags)
                    .padding(LedgerSpace.card)
                    .ledgerCardSurface(cornerRadius: LedgerRound.card)
                    .accessibilityIdentifier("documents-tags-input")
                Text(errorMessage ?? String(localized: "多个标签用空格分开。和事件用同一个标签，附件就会出现在那个事件里。"))
                    .balancedFont(size: LedgerType.note)
                    .foregroundStyle(errorMessage == nil ? BalancedPalette.meta : BalancedPalette.expense)
                    .padding(.horizontal, LedgerSpace.card)
            }
            .padding(LedgerSpace.page)
        }
        .onAppear { editingTags = true }
    }

    private func save() {
        var changed = values
        switch field {
        case .account: break
        case .date: changed.date = LedgerDateRange.format(day)
        case .tags:
            let blank = tags.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            do { changed.tags = blank ? [] : try LedgerTagRules.parse(tags) } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        dismiss()
        if changed != values { onSave(changed) }
    }
}

/// A transaction on a card: who, its accounts and day, and the amount.
struct LedgerDocumentTransactionCard: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let transaction: LedgerTransaction
    var selected = false

    var body: some View {
        let presentation = TransactionPresentation(transaction: transaction)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: LedgerSpace.tight))
            : AnyLayout(HStackLayout(spacing: LedgerSpace.medium))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(presentation.title).balancedFont(size: LedgerType.body, weight: .medium)
                    .foregroundStyle(BalancedPalette.ink)
                    .multilineTextAlignment(.leading)
                Text(detail).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            AmountLabel(minorUnits: presentation.minorUnits, currency: presentation.currency,
                        font: BalancedWeight.medium.font(size: LedgerType.body))
        }
        .padding(.horizontal, LedgerSpace.card)
        .padding(.vertical, LedgerSpace.medium)
        .frame(minHeight: 60)
        .ledgerCardSurface(cornerRadius: LedgerRound.card)
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous)
                    .strokeBorder(BalancedPalette.ink, lineWidth: 1.5)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: LedgerRound.card, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var detail: String {
        let labels = TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        var accounts: [String] = []
        if let category = LedgerDocumentPresentation.account(for: transaction) { accounts.append(category) }
        accounts += transaction.postings.map(\.account).filter { !accounts.contains($0) }
        let day = LedgerDateRange.parse(transaction.date).map(LedgerDateLabel.monthDay) ?? transaction.date
        return (accounts.prefix(2).map { LedgerDocumentPresentation.accountLabel($0, labels: labels) } + [day])
            .joined(separator: " · ")
    }
}
