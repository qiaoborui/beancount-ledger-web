import SwiftUI

/// Fills bank post dates on existing HSBC HK card entries from the archived
/// statements. The scan is read-only; the selected fills are written only after
/// confirmation (local ledgers through the change preview). Possible double
/// bookings are listed for the person to resolve; nothing is deleted here.
struct PostDateBackfillView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    var onWritten: () -> Void = {}

    @State private var result: LedgerPostDateBackfill?
    @State private var selectedIDs: Set<String> = []
    @State private var isScanning = false
    @State private var isWriting = false
    @State private var errorMessage: String?
    @State private var notice: String?
    @State private var prepared: PreparedBookkeepingChange?

    private var busy: Bool { isScanning || isWriting }

    var body: some View {
        NavigationStack {
            LedgerUIFormPage(style: Self.style, refresh: { await scan() }, sections: sections)
            .ledgerToast(errorMessage.map { text in LedgerToast(message: text) { errorMessage = nil } }
                ?? notice.map { text in LedgerToast(message: text, style: .confirmed) { notice = nil } })
            .privacySensitive()
            .navigationTitle("补写汇丰记账日")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.disabled(isWriting)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let result, !result.fills.isEmpty {
                    Button {
                        Task { await write() }
                    } label: {
                        Text(isWriting ? "正在补写…" : "补写 \(selectedIDs.count) 笔记账日")
                    }
                    .buttonStyle(.balanced(.primary, disabled: busy || selectedIDs.isEmpty || session.isReadOnlyLedger))
                    .disabled(busy || selectedIDs.isEmpty || session.isReadOnlyLedger)
                    .accessibilityIdentifier("post-date-backfill-write")
                    .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
                    .ledgerGlassDock()
                }
            }
            .accessibilityIdentifier("post-date-backfill")
        }
        .task { if result == nil { await scan() } }
        .sheet(item: $prepared) { change in
            BookkeepingPreviewView(preview: change) { _ in
                finishWrite(count: selectedIDs.count)
            }
        }
        .interactiveDismissDisabled(isWriting)
        .ledgerPrivacyProtectedSheet()
    }

    private static let style: LedgerUIFormStyle = {
        var style = LedgerUIFormStyle.plain
        style.top = LedgerLayout.pageTopInset
        style.steady = true
        return style
    }()

    private var sections: [LedgerUIFormSection] {
        guard let result else {
            let busy = LedgerUIImportBusy(text: String(localized: "正在扫描已归档的汇丰账单…"))
            let inset = LedgerUIImportBusy.inset
            return isScanning ? [LedgerUIFormSection(id: "scan", items: [.content(id: "scan", busy, ruled: true)], rule: inset, closing: inset).listed] : []
        }
        return [summarySection(result), fillSection(result), reviewSection(result), duplicateSection(result)].compactMap { $0 }
    }

    private func summarySection(_ result: LedgerPostDateBackfill) -> LedgerUIFormSection {
        func words(_ id: String, _ text: String, _ token: LedgerThemeToken) -> LedgerUIFormItem {
            .content(id: id, LedgerUIFormWords(text: text, token: token, least: Self.style.leastWords), ruled: true)
        }
        var items = [words("scanned", String(localized: "扫描 \(result.documents) 份账单、\(result.bankRows) 条银行记录；账本里还有 \(result.missingPostDate) 笔卡片分录缺少记账日。"), .secondary)]
        for (index, warning) in result.warnings.enumerated() { items.append(words("warning-\(index)", warning, .ink)) }
        if result.fills.isEmpty && result.reviews.isEmpty && result.possibleDuplicates.isEmpty {
            items.append(words("nothing", String(localized: "没有可补写的记账日，也没有发现疑似重复。"), .meta))
        }
        return LedgerUIFormSection(id: "summary", items: items)
    }

    private func fillSection(_ result: LedgerPostDateBackfill) -> LedgerUIFormSection? {
        guard !result.fills.isEmpty else { return nil }
        return LedgerUIFormSection(
            id: "fills", header: String(localized: "补写记账日 \(selectedIDs.count) / \(result.fills.count)"),
            footer: String(localized: "这些已有分录与汇丰账单里的同一笔金额一致、日期相近，补写后可以按结单账期对账。"),
            items: result.fills.map { fill in
                LedgerUIImportRow.fill(fill, on: selectedIDs.contains(fill.id), enabled: !busy) {
                    if selectedIDs.contains(fill.id) { selectedIDs.remove(fill.id) } else { selectedIDs.insert(fill.id) }
                }
            }, rule: 64, closing: 64).listed
    }

    private func reviewSection(_ result: LedgerPostDateBackfill) -> LedgerUIFormSection? {
        guard !result.reviews.isEmpty else { return nil }
        return LedgerUIFormSection(
            id: "reviews", header: String(localized: "需要人工确认 \(result.reviews.count)"),
            footer: String(localized: "金额略有差异或有多条同金额候选，没有自动补写。确认是同一笔后，请在交易详情里修改金额并补上记账日。"),
            items: result.reviews.enumerated().map { index, review in
                .content(id: "review-\(index)", LedgerUIImportFindings(lines: [.init(
                    title: "\(review.bankDate) · \(review.bankPayee)", amount: Self.unsigned(review.amount, review.currency),
                    hint: review.hint.summary, code: String(localized: "记账日 \(review.postDate)"))]), ruled: true)
            }).listed
    }

    private func duplicateSection(_ result: LedgerPostDateBackfill) -> LedgerUIFormSection? {
        guard !result.possibleDuplicates.isEmpty else { return nil }
        func line(_ entry: LedgerPostDateBackfill.Entry) -> LedgerUIImportFindings.Line {
            .init(title: "\(entry.date) · \(entry.payee.isEmpty ? entry.narration : entry.payee)", amount: Self.unsigned(entry.amount, entry.currency),
                  code: "\(entry.source ?? "-") · \(entry.file):\(entry.line)", place: true)
        }
        return LedgerUIFormSection(
            id: "duplicates", header: String(localized: "疑似重复记账 \(result.possibleDuplicates.count)"),
            footer: String(localized: "同一张卡上，银行导入的分录与支付宝/微信/美团/手记分录金额接近、日期相近，可能记了两次。请核对后手动删除多余的一条，这里不会自动删除。"),
            items: result.possibleDuplicates.enumerated().map { index, pair in
                .content(id: "pair-\(index)", LedgerUIImportFindings(lines: [line(pair.bank), line(pair.existing)]), ruled: true)
            }).listed
    }

    private static func unsigned(_ amount: String, _ currency: String) -> String {
        "\(amount.hasPrefix("-") ? String(amount.dropFirst()) : amount) \(currency)"
    }

    private func scan() async {
        guard !isWriting else { return }
        isScanning = true
        defer { isScanning = false }
        do {
            let scanned = try await session.postDateBackfill()
            result = scanned
            selectedIDs = Set(scanned.fills.map(\.id))
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func write() async {
        let ids = selectedIDs
        guard !ids.isEmpty, !busy else { return }
        isWriting = true
        defer { isWriting = false }
        do {
            if session.isLocal, let repository = session.localRepository {
                prepared = try await repository.preparePostDateBackfill(fillIDs: Array(ids))
            } else {
                let applied = try await session.applyPostDateBackfill(fillIDs: Array(ids))
                finishWrite(count: applied.count)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func finishWrite(count: Int) {
        notice = String(localized: "已为 \(count) 笔分录补写记账日。")
        onWritten()
        Task { await scan() }
    }
}
