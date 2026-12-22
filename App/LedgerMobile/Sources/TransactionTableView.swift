import SwiftUI
import UIKit

/// What the wide-screen table can do with a set of rows, from the selection
/// bar, the context menu or a key.
enum TransactionTableAction: Equatable {
    case open, copy, category, addTags, removeTags, payee, delete
}

/// 流水 as a table, on an iPad or a Mac window wide enough for columns
/// (`TransactionsView.usesTable`). Rows are the loaded windows, sorted by
/// the clicked column; the date column keeps days readable by printing a
/// repeated day faintly. Selection is the table's own: ⌘-click and ⇧-click
/// (or 选择 for touch) pick rows, the context menu acts on the rows under
/// the pointer, and the row's primary action (a double click on a Mac
/// window, a tap on an iPad) opens its detail.
struct TransactionLedgerTable: View {
    @EnvironmentObject private var session: LedgerSession
    let rows: [TransactionTableRow]
    @Binding var selection: Set<LedgerTransaction.ID>
    @Binding var sortOrder: [KeyPathComparator<TransactionTableRow>]
    @Binding var editMode: EditMode
    let accountCurrency: String
    let canWrite: Bool
    let onAction: (TransactionTableAction, Set<LedgerTransaction.ID>) -> Void
    /// A row near the end came on screen; called for several rows in a row.
    let onReachEnd: () -> Void

    private static let currentYear = LedgerDateRange.calendar.component(.year, from: Date())

    var body: some View {
        let dayStarts = TransactionTableSorting.dayStarts(rows)
        let tail = Set(rows.suffix(TransactionListCache.lookahead).map(\.id))
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("日期", value: \.date) { row in
                HStack(spacing: 8) {
                    if Self.drawsOwnCheckboxes && editMode.isEditing { checkbox(row) }
                    dateCell(row, startsDay: dayStarts.contains(row.id))
                }
            }
            .width(min: 84, ideal: Self.drawsOwnCheckboxes ? 128 : 104, max: 170)
            TableColumn("收款方", value: \.payee) { row in
                Text(row.payee).balancedFont(size: LedgerType.note, weight: .text)
                    .foregroundStyle(BalancedPalette.ink).lineLimit(1)
            }
            .width(min: 110, ideal: 180)
            TableColumn("备注") { row in
                Text(row.note).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary).lineLimit(1)
            }
            .width(min: 90, ideal: 200)
            TableColumn("账户") { row in
                Text(row.accounts).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary).lineLimit(1)
            }
            .width(min: 110, ideal: 210)
            TableColumn("分类", value: \.category) { row in
                Text(row.isRefund ? String(localized: "退款") + " · " + row.category : row.category)
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary).lineLimit(1)
            }
            .width(min: 80, ideal: 140)
            TableColumn("标签") { row in
                Text(row.tagText).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta).lineLimit(1)
            }
            .width(min: 60, ideal: 110)
            TableColumn("金额", value: \.signedMinorUnits) { row in
                amountCell(row)
                    .onAppear { if tail.contains(row.id) { onReachEnd() } }
            }
            .width(min: 90, ideal: 120, max: 180)
        }
        .environment(\.editMode, tableEditMode)
        // The app's tint is ink, and the table fills a selected row with its
        // tint: black by day and near white at night, which swallowed the
        // ink payee and amount on it. `selected` is the soft grey band the
        // history drawer uses, with every column still legible on it.
        .tint(BalancedPalette.selected)
        .contextMenu(forSelectionType: LedgerTransaction.ID.self) { ids in
            menu(for: ids)
        } primaryAction: { ids in
            if ids.count == 1 { onAction(.open, ids) }
        }
        .scrollContentBackground(.hidden)
        .background(BalancedPalette.page)
        .accessibilityIdentifier("transaction-table")
    }

    @ViewBuilder
    private func menu(for ids: Set<LedgerTransaction.ID>) -> some View {
        if !ids.isEmpty {
            if ids.count == 1 {
                Button("打开详情", systemImage: "doc.text.magnifyingglass") { onAction(.open, ids) }
                // A ledger linked to a folder on disk (Mac): Finder and the editor.
                if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                    LedgerDiskFolderSourceMenuItems(source: row.transaction.source)
                }
            }
            Button(ids.count == 1 ? String(localized: "复制为表格") : String(localized: "复制 \(ids.count) 笔为表格"),
                   systemImage: "doc.on.doc") {
                onAction(.copy, ids)
            }
            Divider()
            Group {
                Button("改分类…", systemImage: "square.grid.2x2") { onAction(.category, ids) }
                Button("改收款方…", systemImage: "person.text.rectangle") { onAction(.payee, ids) }
                Button("添加标签…", systemImage: "tag") { onAction(.addTags, ids) }
                Button("移除标签…", systemImage: "tag.slash") { onAction(.removeTags, ids) }
            }
            .disabled(!canWrite)
            Divider()
            Button(ids.count == 1 ? String(localized: "删除…") : String(localized: "删除 \(ids.count) 笔…"),
                   systemImage: "trash", role: .destructive) {
                onAction(.delete, ids)
            }
            .disabled(!canWrite)
        }
    }

    /// A Mac window draws its own check circles in 选择 mode and keeps the
    /// table out of edit mode: the system's circles were filled with the
    /// tint, and clicks there did not add one row at a time. Each circle
    /// toggles its own row; ⌘-click and ⇧-click still extend the selection
    /// as anywhere on a Mac. An iPad keeps the system's edit mode, where a
    /// tap toggles the row.
    #if targetEnvironment(macCatalyst)
    private static let drawsOwnCheckboxes = true
    #else
    private static let drawsOwnCheckboxes = false
    #endif

    private var tableEditMode: Binding<EditMode> {
        Self.drawsOwnCheckboxes ? .constant(.inactive) : $editMode
    }

    private func checkbox(_ row: TransactionTableRow) -> some View {
        let checked = selection.contains(row.id)
        return Button {
            if checked { selection.remove(row.id) } else { selection.insert(row.id) }
        } label: {
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(checked ? BalancedPalette.ink : BalancedPalette.edge)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(checked ? String(localized: "取消选择") : String(localized: "选择"))
        .accessibilityIdentifier("transaction-table-check-\(row.transaction.source.line)")
    }

    private func dateCell(_ row: TransactionTableRow, startsDay: Bool) -> some View {
        Text(Self.dateLabel(row.date))
            .balancedFont(size: LedgerType.note, weight: startsDay ? .medium : .regular)
            .monospacedDigit()
            .foregroundStyle(startsDay ? BalancedPalette.secondary : BalancedPalette.meta.opacity(0.7))
            .lineLimit(1)
            .accessibilityLabel(TransactionDateHeaderFormatter.format(row.date))
    }

    /// `12/14 周六`, with the year in front when it is not this year's.
    static func dateLabel(_ raw: String) -> String {
        guard let date = LedgerDateRange.parse(raw) else { return raw }
        let parts = LedgerDateRange.calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day, let weekday = parts.weekday else { return raw }
        let monthDay = String(format: "%02d/%02d", month, day)
        let prefix = year == currentYear ? "" : "\(year)/"
        return prefix + monthDay + " " + LedgerDateLabel.weekday(number: weekday)
    }

    /// The list row's figure: a sign instead of colour for spending, the
    /// income colour for money in, no currency unless it is a foreign one.
    private func amountCell(_ row: TransactionTableRow) -> some View {
        let text: String
        if session.amountsVisible {
            let sign = row.kind == .expense ? "−" : row.kind == .income ? "+" : ""
            text = sign + MoneyText.format(minorUnits: abs(row.signedMinorUnits), currency: row.currency,
                                           showsCurrency: row.currency != accountCurrency)
        } else {
            text = "••••••"
        }
        return Text(text)
            .font(BalancedWeight.medium.font(size: LedgerType.note, relativeTo: .body))
            .monospacedDigit()
            .foregroundStyle(row.kind == .income ? BalancedPalette.income : BalancedPalette.ink)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityIdentifier("transaction-table-amount-\(row.transaction.source.line)")
    }
}

/// The bar above the table while rows are selected: how many, what they add
/// up to (masked with the amounts), and the batch actions.
struct TransactionTableSelectionBar: View {
    @EnvironmentObject private var session: LedgerSession
    let rows: [TransactionTableRow]
    let accountCurrency: String
    let canWrite: Bool
    let onAction: (TransactionTableAction) -> Void
    let onClear: () -> Void

    private var totals: String {
        var expense = 0, income = 0
        for row in rows where row.currency == accountCurrency {
            switch row.kind {
            case .expense: expense &+= -row.signedMinorUnits
            case .income: income &+= row.signedMinorUnits
            case .transfer: break
            }
        }
        func figure(_ value: Int) -> String {
            session.amountsVisible ? MoneyText.format(minorUnits: value, currency: accountCurrency) : "••••••"
        }
        var parts: [String] = []
        if expense > 0 { parts.append(String(localized: "支出 \(figure(expense))")) }
        if income > 0 { parts.append(String(localized: "收入 \(figure(income))")) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 14) {
            Text("已选 \(rows.count) 笔")
                .balancedFont(size: LedgerType.note, weight: .medium).monospacedDigit()
                .foregroundStyle(BalancedPalette.ink)
            if !totals.isEmpty {
                Text(totals).balancedFont(size: LedgerType.note).monospacedDigit().foregroundStyle(BalancedPalette.meta)
            }
            Spacer(minLength: 8)
            barButton("改分类", "square.grid.2x2", .category).disabled(!canWrite)
            barButton("改收款方", "person.text.rectangle", .payee).disabled(!canWrite)
            barButton("加标签", "tag", .addTags).disabled(!canWrite)
            barButton("去标签", "tag.slash", .removeTags).disabled(!canWrite)
            barButton("复制", "doc.on.doc", .copy)
            Button(role: .destructive) { onAction(.delete) } label: {
                Label("删除", systemImage: "trash")
            }
            .disabled(!canWrite)
            .foregroundStyle(canWrite ? BalancedPalette.expense : BalancedPalette.meta)
            Button("取消选择", action: onClear)
                .foregroundStyle(BalancedPalette.secondary)
        }
        .balancedFont(size: LedgerType.note)
        .buttonStyle(.plain)
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 16)
        .frame(minHeight: 40)
        .background(BalancedPalette.sunken, in: RoundedRectangle(cornerRadius: LedgerRound.small, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transaction-table-selection-bar")
    }

    private func barButton(_ title: LocalizedStringKey, _ image: String, _ action: TransactionTableAction) -> some View {
        Button { onAction(action) } label: { Label(title, systemImage: image) }
            .foregroundStyle(BalancedPalette.ink)
    }
}

/// The table's keys, as hidden buttons so a hardware keyboard on an iPad or
/// a Mac reaches them through the responder chain. A focused text field
/// keeps its own ⌘A, ⌘C, ⌫ and Return (key commands yield to text input).
struct TransactionTableKeyCommands: View {
    let enabled: Bool
    let selectionCount: Int
    let onSelectAll: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    let onOpen: () -> Void
    let onClear: () -> Void

    var body: some View {
        ZStack {
            Button("全选流水", action: onSelectAll)
                .keyboardShortcut("a", modifiers: .command)
            Button("拷贝所选流水", action: onCopy)
                .keyboardShortcut("c", modifiers: .command)
                .disabled(selectionCount == 0)
            Button("删除所选流水", action: onDelete)
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(selectionCount == 0)
            Button("删除所选流水", action: onDelete)
                .keyboardShortcut(.deleteForward, modifiers: [])
                .disabled(selectionCount == 0)
            Button("打开所选流水", action: onOpen)
                .keyboardShortcut(.return, modifiers: [])
                .disabled(selectionCount != 1)
            Button("取消选择", action: onClear)
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(selectionCount == 0)
        }
        .disabled(!enabled)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A batch action waiting for its input and confirmation.
struct TransactionTableBatchRequest: Identifiable {
    enum Kind: Equatable { case category, addTags, removeTags, payee, delete }
    let id = UUID()
    let kind: Kind
    /// The selected rows as shown. The write re-reads each from the ledger.
    let transactions: [LedgerTransaction]
}

/// Input, preview and confirmation for one batch action. Edits and deletions
/// go through `LedgerSession.applyTransactionBatchEdit` / `deleteTransactions`
/// (one validated revision for the batch); tags through the existing batch
/// tag write.
struct TransactionTableBatchSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let request: TransactionTableBatchRequest
    let onDone: (String) -> Void

    @State private var category = ""
    @State private var payee = ""
    @State private var tagInput = ""
    @State private var removedTags: Set<String> = []
    @State private var reason = ""
    @State private var working = false
    @State private var errorMessage: String?
    @State private var failureFeedback = 0

    private var count: Int { request.transactions.count }

    private var title: String {
        switch request.kind {
        case .category: String(localized: "批量改分类")
        case .payee: String(localized: "批量改收款方")
        case .addTags: String(localized: "批量添加标签")
        case .removeTags: String(localized: "批量移除标签")
        case .delete: String(localized: "删除 \(count) 笔交易")
        }
    }

    private var categoryChoices: [LedgerAccountChoice] {
        (session.ledger?.accounts ?? [])
            .filter { TransactionBatchPlan.isValidCategoryTarget($0.account) && $0.active }
            .map { account in
                LedgerAccountChoice(account: account.account,
                                    label: account.alias?.isEmpty == false ? account.alias! : account.label,
                                    group: account.group, active: account.active)
            }
    }

    /// Tags the selected rows carry, for 移除标签 to offer.
    private var presentTags: [String] {
        Array(Set(request.transactions.flatMap { $0.tags ?? [] }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var edit: TransactionBatchEdit? {
        switch request.kind {
        case .category: TransactionBatchPlan.isValidCategoryTarget(category) ? .category(category) : nil
        case .payee: TransactionBatchPlan.normalizedPayee(payee).isEmpty ? nil : .payee(payee)
        case .removeTags: removedTags.isEmpty ? nil : .removeTags(Array(removedTags))
        case .addTags, .delete: nil
        }
    }

    private var typedTags: [String] { (try? LedgerTagRules.parse(tagInput)) ?? [] }

    private var canApply: Bool {
        guard !working else { return false }
        switch request.kind {
        case .addTags: return !typedTags.isEmpty
        case .delete: return true
        default:
            guard let edit else { return false }
            return TransactionBatchPlan.preview(request.transactions, edit: edit).changes > 0
        }
    }

    var body: some View {
        NavigationStack {
            List {
                inputSection
                previewSection
                if let errorMessage {
                    Section { StatusBanner(message: errorMessage) { self.errorMessage = nil } }
                }
            }
            .scrollContentBackground(.hidden)
            .background(BalancedPalette.page)
            .disabled(working)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button("取消") { dismiss() }
                        .buttonStyle(.balanced(.quiet))
                        .disabled(working)
                    Button { Task { await apply() } } label: {
                        HStack(spacing: 8) {
                            Text(applyTitle)
                            if working { ProgressView().controlSize(.small) }
                        }
                    }
                    .buttonStyle(.balanced(request.kind == .delete ? .risk : .primary, disabled: !canApply))
                    .disabled(!canApply)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("transaction-table-batch-apply")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(BalancedPalette.page)
            }
            .navigationTitle(title)
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled(working)
        .sensoryFeedback(.error, trigger: failureFeedback)
        .onAppear(perform: prefill)
    }

    private var applyTitle: String {
        if working { return String(localized: "正在验证并写入") }
        switch request.kind {
        case .delete: return String(localized: "确认删除")
        case .addTags: return String(localized: "应用 \(typedTags.count) 个标签")
        default: return String(localized: "应用修改")
        }
    }

    @ViewBuilder
    private var inputSection: some View {
        switch request.kind {
        case .category:
            Section {
                NavigationLink {
                    LedgerAccountPicker(title: String(localized: "选择分类"), accounts: categoryChoices, selection: $category)
                } label: {
                    HStack {
                        Text("新分类").foregroundStyle(BalancedPalette.secondary)
                        Spacer()
                        Text(category.isEmpty ? String(localized: "未选择") : categoryLabel(category))
                            .foregroundStyle(category.isEmpty ? BalancedPalette.meta : BalancedPalette.ink)
                    }
                    .balancedFont(size: LedgerType.body)
                }
                .accessibilityIdentifier("transaction-table-batch-category")
            } footer: {
                Text("只改每笔交易唯一的支出或收入分类；支出只能改成支出分类，收入只能改成收入分类。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        case .payee:
            Section {
                TextField("收款方", text: $payee)
                    .balancedFont(size: LedgerType.body)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .accessibilityIdentifier("transaction-table-batch-payee")
            } footer: {
                Text("备注、金额和账户保持不变。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        case .addTags:
            Section {
                TextField("#", text: $tagInput)
                    .balancedMono(size: LedgerType.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .accessibilityIdentifier("transaction-table-batch-tags")
            } footer: {
                Text("使用空格或逗号分隔多个标签。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        case .removeTags:
            Section {
                if presentTags.isEmpty {
                    Text("所选交易没有标签。").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
                }
                ForEach(presentTags, id: \.self) { tag in
                    Button {
                        if removedTags.contains(tag) { removedTags.remove(tag) } else { removedTags.insert(tag) }
                    } label: {
                        HStack {
                            Text("#" + tag).balancedFont(size: LedgerType.body, weight: .text).foregroundStyle(BalancedPalette.ink)
                            Spacer()
                            if removedTags.contains(tag) {
                                Image(systemName: "checkmark").foregroundStyle(BalancedPalette.ink)
                            }
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(removedTags.contains(tag) ? .isSelected : [])
                }
            } footer: {
                Text("勾选要从这些交易上移除的标签。由 pushtag 带上的标签不在交易行里，不会被移除。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        case .delete:
            Section {
                TextField("例如：重复导入", text: $reason, axis: .vertical)
                    .balancedFont(size: LedgerType.body)
                    .lineLimit(2...4)
            } header: {
                TerminalSectionLabel(text: String(localized: "删除原因（可选）"))
            } footer: {
                Text("确认后从流水和统计中移除，原交易会作为注释保留在账本文件中。")
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        }
    }

    @ViewBuilder
    private var previewSection: some View {
        Section {
            if let edit {
                let preview = TransactionBatchPlan.preview(request.transactions, edit: edit)
                Text(preview.skipped == 0
                     ? String(localized: "将修改 \(preview.changes) 笔交易。")
                     : String(localized: "将修改 \(preview.changes) 笔，跳过 \(preview.skipped) 笔（转账、多分类或无需修改）。"))
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
            } else if request.kind == .delete || request.kind == .addTags {
                Text(request.kind == .delete
                     ? String(localized: "将删除 \(count) 笔交易，作为一次修改写入并校验。")
                     : String(localized: "将添加到 \(count) 笔交易。"))
                    .balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.secondary)
            }
            ForEach(request.transactions.prefix(8)) { transaction in
                HStack {
                    Text(TransactionTableLedgerRowLabel.title(transaction)).lineLimit(1)
                    Spacer()
                    Text(TransactionLedgerTable.dateLabel(transaction.date)).monospacedDigit()
                        .foregroundStyle(BalancedPalette.meta)
                }
                .balancedFont(size: LedgerType.note)
            }
            if count > 8 {
                Text("以及另外 \(count - 8) 笔").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        } header: {
            TerminalSectionLabel(text: String(localized: "所选交易"))
        }
    }

    private func categoryLabel(_ account: String) -> String {
        let labels = TransactionCategoryPresentation.accountLabels(session.ledger?.accounts ?? [])
        return TransactionCategoryPresentation(key: .category(account), accountLabels: labels).label
    }

    private func prefill() {
        let payees = Set(request.transactions.map(\.payee))
        if payees.count == 1, let only = payees.first { payee = only }
    }

    private func apply() async {
        guard canApply else { return }
        working = true
        errorMessage = nil
        defer { working = false }
        let sources = request.transactions.map(\.source)
        do {
            let message: String
            switch request.kind {
            case .addTags:
                let tags = try LedgerTagRules.parse(tagInput)
                try await session.addTransactionTags(sources: sources, tags: tags)
                message = String(localized: "已验证，并为 \(sources.count) 条交易添加标签。")
            case .delete:
                try await session.deleteTransactions(sources,
                    reason: reason.trimmingCharacters(in: .whitespacesAndNewlines))
                message = String(localized: "已验证，并删除 \(sources.count) 笔交易。")
            case .category, .payee, .removeTags:
                guard let edit else { return }
                let plan = try await session.applyTransactionBatchEdit(edit, to: sources)
                guard !plan.changes.isEmpty else {
                    errorMessage = String(localized: "按账本里的最新内容，这些交易都不需要修改。")
                    failureFeedback &+= 1
                    return
                }
                message = plan.skipped.isEmpty
                    ? String(localized: "已验证，并修改 \(plan.changes.count) 笔交易。")
                    : String(localized: "已验证，并修改 \(plan.changes.count) 笔交易；\(plan.skipped.count) 笔不适用，未改动。")
            }
            dismiss()
            onDone(message)
        } catch {
            errorMessage = error.localizedDescription
            failureFeedback &+= 1
        }
    }
}

/// The table's row title outside the table (the batch sheet's list).
enum TransactionTableLedgerRowLabel {
    static func title(_ transaction: LedgerTransaction) -> String {
        TransactionPresentation(transaction: transaction).title
    }
}
