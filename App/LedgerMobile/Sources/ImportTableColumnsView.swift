import SwiftUI

/// 确认各列: shown once for a bank's table the app has not seen. The first rows
/// are read with the columns below them, so a wrong guess is plain to see
/// before anything is imported.
struct ImportTableColumnsView: View {
    let file: LedgerImportSelectedFile
    let onConfirm: (LedgerImportTableColumns) -> Void

    @EnvironmentObject private var session: LedgerSession
    @State private var choice: LedgerImportTableChoice
    @State private var columns: LedgerImportTableColumns
    @State private var twoAmounts: Bool
    @State private var name: String
    /// The columns `choice` was read with.
    @State private var readColumns: LedgerImportTableColumns
    @State private var errorMessage: String?

    init(file: LedgerImportSelectedFile, choice: LedgerImportTableChoice,
         onConfirm: @escaping (LedgerImportTableColumns) -> Void) {
        self.file = file
        self.onConfirm = onConfirm
        _choice = State(initialValue: choice)
        _columns = State(initialValue: choice.columns)
        _readColumns = State(initialValue: choice.columns)
        _twoAmounts = State(initialValue: choice.columns.usesTwoAmounts)
        _name = State(initialValue: choice.columns.name ?? "")
    }

    private var isReading: Bool { columns != readColumns }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var problem: String? { errorMessage ?? choice.problem }
    private var canConfirm: Bool { !isReading && problem == nil && !trimmedName.isEmpty }

    var body: some View {
        List {
            sampleSection
            nameSection
            columnSections
            tableSection
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .listRowSeparatorTint(BalancedPalette.rule)
        .tint(BalancedPalette.fill)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("import-table-columns")
        .task(id: columns) { await read() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("按这样导入") {
                var confirmed = columns
                confirmed.name = trimmedName
                onConfirm(confirmed)
            }
            .buttonStyle(.balanced(.primary, disabled: !canConfirm))
            .disabled(!canConfirm)
            .accessibilityIdentifier("import-table-confirm")
            .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
            .ledgerGlassDock()
        }
    }

    private func read() async {
        guard isReading else { return }
        // Two pickers changed in a row are read once.
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let asked = columns
        do {
            let updated = try await session.importTableChoice(file: file, columns: asked)
            guard !Task.isCancelled else { return }
            choice = updated
            errorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        readColumns = asked
    }

    // MARK: 读出来的结果

    private var sampleSection: some View {
        Section {
            if let problem {
                Text(problem).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.expense)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("import-table-problem")
            } else {
                ForEach(Array(choice.sample.enumerated()), id: \.offset) { _, row in sampleRow(row) }
            }
        } header: {
            header(String(localized: "这样读对吗"))
        } footer: {
            if problem == nil { footer(readingSummary) }
        }
        .opacity(isReading ? 0.5 : 1)
    }

    private func sampleRow(_ row: LedgerImportTableChoice.Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).balancedFont(size: LedgerType.body).foregroundStyle(BalancedPalette.ink).lineLimit(1)
                Text(row.detail).balancedFont(size: LedgerType.note).monospacedDigit()
                    .foregroundStyle(BalancedPalette.meta).lineLimit(1)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
                Text(row.amount + " " + row.currency).balancedFont(size: LedgerType.body).monospacedDigit()
                    .foregroundStyle(row.isOutflow ? BalancedPalette.expense : BalancedPalette.income)
                Text(row.isOutflow ? "支出" : "收入").balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var readingSummary: String {
        var parts = [String(localized: "共读出 \(choice.rowCount) 笔。")]
        if choice.unreadCount > 0 { parts.append(String(localized: "有 \(choice.unreadCount) 行没有读懂，导入后会列出来。")) }
        if choice.balance.holds {
            parts.append(String(localized: "逐笔加减和余额列对得上。"))
        } else if choice.balance.checked > 0 {
            parts.append(String(localized: "和余额列有 \(choice.balance.checked - choice.balance.matched) 处对不上，请看看金额或正负有没有选对。"))
        }
        return parts.joined(separator: " ")
    }

    // MARK: 名称

    private var nameSection: some View {
        Section {
            TextField("例如 某某银行储蓄卡", text: $name)
                .balancedFont(size: LedgerType.body)
                .accessibilityIdentifier("import-table-name")
        } header: {
            header(String(localized: "这是哪张卡"))
        } footer: {
            footer(String(localized: "核对时会用这个名称问你对应哪个账户。"))
        }
    }

    // MARK: 各列

    @ViewBuilder
    private var columnSections: some View {
        Section {
            columnPicker(String(localized: "日期"), \.date, optional: false)
            if columns.dateOrder != nil {
                Picker("日期顺序", selection: $columns.dateOrder) {
                    Text("日 / 月 / 年").tag(LedgerImportTableColumns.DateOrder?.some(.dmy))
                    Text("月 / 日 / 年").tag(LedgerImportTableColumns.DateOrder?.some(.mdy))
                }
                .balancedFont(size: LedgerType.body)
            }
            columnPicker(String(localized: "商户或对方"), \.payee)
            columnPicker(String(localized: "说明"), \.description)
        } header: {
            header(String(localized: "每一列是什么"))
        }

        Section {
            Picker("金额的写法", selection: Binding(get: { twoAmounts }, set: { two in
                guard two != twoAmounts else { return }
                twoAmounts = two
                columns.useTwoAmounts(two)
            })) {
                Text("一列金额").tag(false)
                Text("支出、收入各一列").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if twoAmounts {
                columnPicker(String(localized: "支出"), \.outflow)
                columnPicker(String(localized: "收入"), \.inflow)
            } else {
                columnPicker(String(localized: "金额"), \.amount, optional: false)
                columnPicker(String(localized: "收支方向"), \.direction)
                if columns.direction == nil {
                    Picker("正负的意思", selection: Binding(get: { columns.sign ?? .negativeOut }, set: { columns.sign = $0 })) {
                        Text("负数是支出").tag(LedgerImportTableColumns.Sign.negativeOut)
                        Text("正数是支出").tag(LedgerImportTableColumns.Sign.positiveOut)
                        Text("不分正负，看说明").tag(LedgerImportTableColumns.Sign.words)
                    }
                    .balancedFont(size: LedgerType.body)
                    .accessibilityIdentifier("import-table-sign")
                }
            }
            columnPicker(String(localized: "币种"), \.currency)
            columnPicker(String(localized: "余额"), \.balance)
            columnPicker(String(localized: "卡号"), \.card)
            Toggle("这是信用卡", isOn: Binding(get: { columns.creditCard ?? false }, set: { columns.creditCard = $0 }))
                .balancedFont(size: LedgerType.body).toggleStyle(BalancedToggleStyle())
        } header: {
            header(String(localized: "金额"))
        } footer: {
            footer(String(localized: "确认一次就会记住，下次同样的表格直接导入。"))
        }
    }

    private func columnPicker(_ title: String, _ key: WritableKeyPath<LedgerImportTableColumns, Int?>,
                              optional: Bool = true) -> some View {
        Picker(title, selection: Binding(get: { columns[keyPath: key] }, set: { columns[keyPath: key] = $0 })) {
            if optional || columns[keyPath: key] == nil { Text(optional ? "没有" : "请选择").tag(Int?.none) }
            ForEach(choice.header.indices, id: \.self) { index in
                Text(columnTitle(index)).tag(Int?.some(index))
            }
        }
        .balancedFont(size: LedgerType.body)
    }

    private func columnTitle(_ index: Int) -> String {
        let title = choice.header[index].isEmpty ? String(localized: "第 \(index + 1) 列") : choice.header[index]
        let example = choice.example(index)
        return example.isEmpty ? title : title + " · " + String(example.prefix(16))
    }

    // MARK: 原始表格

    private var tableSection: some View {
        Section {
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        ForEach(choice.header.indices, id: \.self) { index in
                            cell(choice.header[index]).foregroundStyle(BalancedPalette.ink)
                        }
                    }
                    ForEach(Array(choice.rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(choice.header.indices, id: \.self) { index in
                                cell(row.indices.contains(index) ? row[index] : "").foregroundStyle(BalancedPalette.meta)
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        } header: {
            header(String(localized: "表格的前几行"))
        }
    }

    private func cell(_ text: String) -> some View {
        Text(text).balancedFont(size: LedgerType.note).monospacedDigit().lineLimit(1).frame(maxWidth: 200, alignment: .leading)
    }

    private func header(_ text: String) -> some View {
        TerminalSectionLabel(text: text).listRowBackground(BalancedPalette.page)
    }

    private func footer(_ text: String) -> some View {
        Text(text).balancedFont(size: LedgerType.note).foregroundStyle(BalancedPalette.meta)
    }
}
