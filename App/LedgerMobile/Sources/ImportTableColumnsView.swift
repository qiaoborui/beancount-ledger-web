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
        LedgerUIFormPage(style: .plain, identifier: "import-table-columns",
                         sections: [sampleSection, nameSection, columnSection, amountSection, tableSection].map { section in
                             var section = section
                             section.ground = .systemBackground
                             section.footed = true
                             return section
                         })
        .ledgerListInPlace()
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

    private var sampleSection: LedgerUIFormSection {
        var section = LedgerUIFormSection(id: "sample", header: String(localized: "这样读对吗"), items: [])
        if let problem {
            section.items = [.content(id: "problem", LedgerUIFormWords(
                text: problem, token: .expense, insets: NSDirectionalEdgeInsets(top: 21, leading: 16, bottom: 21, trailing: 16),
                size: LedgerType.body, identifier: "import-table-problem"), ruled: true)]
        } else {
            section.footer = readingSummary
            section.items = choice.sample.enumerated().map { index, row in
                .content(id: "sample-\(index)", LedgerUIImportSample(title: row.title, detail: row.detail, amount: row.amount + " " + row.currency,
                                                                     out: row.isOutflow, dimmed: isReading), ruled: true)
            }
        }
        return section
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

    private var nameSection: LedgerUIFormSection {
        LedgerUIFormSection(id: "name", header: String(localized: "这是哪张卡"), footer: String(localized: "核对时会用这个名称问你对应哪个账户。"), items: [
            .content(id: "name", LedgerUIFormField(id: "import-table-name", placeholder: String(localized: "例如 某某银行储蓄卡"), text: name,
                                                   change: LedgerUIFormAction { name = $0 }), ruled: true),
        ])
    }

    // MARK: 各列

    private var columnSection: LedgerUIFormSection {
        var items = [column("date", String(localized: "日期"), \.date, optional: false)]
        if let order = columns.dateOrder {
            let orders: [LedgerImportTableColumns.DateOrder] = [.dmy, .mdy]
            items.append(.row(LedgerUIFormRow(
                id: "import-table-date-order", title: String(localized: "日期顺序"),
                end: .picker([String(localized: "日 / 月 / 年"), String(localized: "月 / 日 / 年")], chosen: orders.firstIndex(of: order) ?? 0),
                choose: LedgerUIFormAction { columns.dateOrder = orders[$0] })))
        }
        items.append(column("payee", String(localized: "商户或对方"), \.payee))
        items.append(column("description", String(localized: "说明"), \.description))
        return LedgerUIFormSection(id: "columns", header: String(localized: "每一列是什么"), items: items)
    }

    private var amountSection: LedgerUIFormSection {
        var items: [LedgerUIFormItem] = [
            .content(id: "layout", LedgerUIFormPicker(
                label: String(localized: "金额的写法"), titles: [String(localized: "一列金额"), String(localized: "支出、收入各一列")],
                chosen: twoAmounts ? 1 : 0, side: 16, choose: LedgerUIFormAction { index in
                    let two = index == 1
                    guard two != twoAmounts else { return }
                    twoAmounts = two
                    columns.useTwoAmounts(two)
                }), ruled: true),
        ]
        if twoAmounts {
            items += [column("outflow", String(localized: "支出"), \.outflow), column("inflow", String(localized: "收入"), \.inflow)]
        } else {
            items += [column("amount", String(localized: "金额"), \.amount, optional: false),
                      column("direction", String(localized: "收支方向"), \.direction)]
            if columns.direction == nil { items.append(signRow) }
        }
        items += [column("currency", String(localized: "币种"), \.currency), column("balance", String(localized: "余额"), \.balance),
                  column("card", String(localized: "卡号"), \.card)]
        items.append(.row(LedgerUIFormRow(id: "import-table-credit-card", title: String(localized: "这是信用卡"),
                                          end: .toggle(columns.creditCard ?? false), set: LedgerUIFormAction { columns.creditCard = $0 }, least: 61)))
        return LedgerUIFormSection(id: "amount", header: String(localized: "金额"),
                                   footer: String(localized: "确认一次就会记住，下次同样的表格直接导入。"), items: items)
    }

    private var signRow: LedgerUIFormItem {
        let signs: [LedgerImportTableColumns.Sign] = [.negativeOut, .positiveOut, .words]
        return .row(LedgerUIFormRow(
            id: "import-table-sign", title: String(localized: "正负的意思"),
            end: .picker([String(localized: "负数是支出"), String(localized: "正数是支出"), String(localized: "不分正负，看说明")],
                         chosen: signs.firstIndex(of: columns.sign ?? .negativeOut) ?? 0),
            choose: LedgerUIFormAction { columns.sign = signs[$0] }))
    }

    /// Which column of the table a part of an entry is in.
    private func column(_ id: String, _ title: String, _ key: WritableKeyPath<LedgerImportTableColumns, Int?>,
                        optional: Bool = true) -> LedgerUIFormItem {
        let chosen = columns[keyPath: key]
        let none = optional || chosen == nil ? [optional ? String(localized: "没有") : String(localized: "请选择")] : []
        return .row(LedgerUIFormRow(
            id: "import-table-column-\(id)", title: title,
            end: .picker(none + choice.header.indices.map(columnTitle), chosen: chosen.map { $0 + none.count } ?? 0),
            choose: LedgerUIFormAction { index in columns[keyPath: key] = index < none.count ? nil : index - none.count }))
    }

    private func columnTitle(_ index: Int) -> String {
        let title = choice.header[index].isEmpty ? String(localized: "第 \(index + 1) 列") : choice.header[index]
        let example = choice.example(index)
        return example.isEmpty ? title : title + " · " + String(example.prefix(16))
    }

    // MARK: 原始表格

    private var tableSection: LedgerUIFormSection {
        LedgerUIFormSection(id: "table", header: String(localized: "表格的前几行"), items: [
            .content(id: "table", LedgerUIImportTable(header: choice.header, rows: choice.rows), ruled: true),
        ])
    }
}
