import SwiftUI

// What the 附件 pages share: a document's 账户 / 日期 / 标签, their editors, and
// how a related transaction is told.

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

extension LedgerUIDocumentFields {
    @MainActor
    init(_ values: LedgerDocumentValues, in session: LedgerSession, tagNote: String? = nil, editable: Bool, large: Bool,
         edit: @escaping (LedgerDocumentField) -> Void) {
        let labels = TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        self.init(rows: [
            Row(field: .account, value: values.account.isEmpty ? nil : LedgerDocumentPresentation.accountLabel(values.account, labels: labels)),
            Row(field: .date, value: values.date.isEmpty ? nil : LedgerDocumentPresentation.longDate(values.date)),
            Row(field: .tags, value: values.tags.isEmpty ? nil : values.tags.map { "#" + $0 }.joined(separator: " "),
                note: values.tags.isEmpty ? nil : tagNote),
        ], editable: editable, large: large, edit: LedgerUIFormAction(edit))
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
            .background(BalancedPalette.page.ignoresSafeArea())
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
        LedgerUICardFormPage(margin: LedgerSpace.page, bottom: 0, parts: [
            .content(id: "day", LedgerUIDayCalendar(date: day, pick: LedgerUIFormAction { day = $0 })),
        ])
    }

    private var tagEditor: some View {
        LedgerUICardFormPage(margin: LedgerSpace.page, top: LedgerSpace.page, bottom: LedgerSpace.page, parts: [
            .content(id: "tags", LedgerUIWritingBox(
                id: "documents-tags-input", placeholder: String(localized: "例如 trip-2026"), text: tags, lines: 1...99,
                padding: LedgerSpace.card, code: true, begins: true, change: LedgerUIFormAction { tags = $0 })),
            .content(id: "hint", LedgerUIFormWords(
                text: errorMessage ?? String(localized: "多个标签用空格分开。和事件用同一个标签，附件就会出现在那个事件里。"),
                token: errorMessage == nil ? .meta : .expense,
                insets: NSDirectionalEdgeInsets(top: 0, leading: LedgerSpace.card, bottom: 0, trailing: LedgerSpace.card)), gap: LedgerSpace.small),
        ])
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

extension LedgerUIDocumentTransaction {
    @MainActor
    init(_ transaction: LedgerTransaction, id: String, in session: LedgerSession, selected: Bool = false, large: Bool,
         insets: NSDirectionalEdgeInsets = .zero, tap: (() -> Void)? = nil) {
        let presentation = TransactionPresentation(transaction: transaction)
        let labels = TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        var accounts: [String] = []
        if let category = LedgerDocumentPresentation.account(for: transaction) { accounts.append(category) }
        accounts += transaction.postings.map(\.account).filter { !accounts.contains($0) }
        let day = LedgerDateRange.parse(transaction.date).map(LedgerDateLabel.monthDay) ?? transaction.date
        self.init(
            id: id, title: presentation.title,
            detail: (accounts.prefix(2).map { LedgerDocumentPresentation.accountLabel($0, labels: labels) } + [day]).joined(separator: " · "),
            amount: LedgerUIEventFigure(minorUnits: presentation.minorUnits, currency: presentation.currency, showsCurrency: true,
                                        visible: session.amountsVisible),
            selected: selected, large: large, insets: insets, tap: tap.map { tap in LedgerUIFormAction { tap() } })
    }
}
