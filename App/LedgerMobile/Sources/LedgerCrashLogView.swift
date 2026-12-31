import SwiftUI
import UIKit

/// Settings → 诊断: the crash reports this app wrote, plus the report the native
/// ledger engine leaves behind, without any third-party SDK.
///
/// Everything here comes from `Application Support/LedgerDiagnostics/` or the
/// ledger's own `runtime/` directory. Reports hold fixed app-authored context
/// only: no API key, amount or transaction is ever written.
struct LedgerCrashLogView: View {
    @EnvironmentObject private var session: LedgerSession
    @State private var entries: [LedgerCrashEntry] = []
    @State private var agentLog: LedgerCrashEntry?
    @State private var purchaseLog: LedgerCrashEntry?
    @State private var confirmingClear = false
    @State private var opened: LedgerCrashReportPage?

    var body: some View {
        LedgerUIFormPage(style: .plain, sections: sections)
        .terminalNativeChrome()
        .navigationTitle(String(localized: "诊断"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .navigationDestination(item: $opened) { report in
            LedgerCrashLogDetailView(entry: report.entry, onDelete: report.deletable ? { delete(report.entry) } : nil)
        }
        .confirmationDialog("清空全部崩溃日志？", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                LedgerCrashLog.shared.clear()
                reload()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除本机上的崩溃日志，不影响账本。")
        }
    }

    private var sections: [LedgerUIFormSection] {
        var sections = [LedgerUIFormSection(
            id: "crashes", header: String(localized: "崩溃日志"),
            footer: String(localized: "最近 20 条，超出后自动删掉最旧的。记录只有时间、App 版本、页面和操作路径，不含 API Key、金额或交易内容。点一条可以复制或分享给开发者。"),
            items: entries.isEmpty
                ? [.content(id: "diagnostics-empty", LedgerUIFormWords(text: String(localized: "没有崩溃记录"), least: 44), ruled: true)]
                : entries.map { row($0, id: $0.url.absoluteString, deletable: true) })]
        if let agentLog {
            sections.append(LedgerUIFormSection(
                id: "engine", header: String(localized: "账本引擎"),
                footer: String(localized: "设备端引擎留下的诊断信息。Pilot 页面仍会在下次打开时提示一次。"),
                items: [row(agentLog, id: "diagnostics-agent-entry", deletable: false)]))
        }
        if let purchaseLog {
            sections.append(LedgerUIFormSection(
                id: "purchases", header: String(localized: "内购"),
                footer: String(localized: "最近的购买和恢复结果。只有时间、版本、商品和错误码，不含 Apple 账户，也不会上传。"),
                items: [row(purchaseLog, id: "diagnostics-purchases-entry", deletable: false)]))
        }
        if !entries.isEmpty {
            sections.append(LedgerUIFormSection(id: "clear", items: [.row(LedgerUIFormRow(
                id: "diagnostics-clear", title: String(localized: "清空全部崩溃日志"), token: .expense,
                tap: LedgerUIFormAction { confirmingClear = true }, ruled: false, least: 52 + 1 / 3, side: 20))]))
        }
        return sections
    }

    private func row(_ entry: LedgerCrashEntry, id: String, deletable: Bool) -> LedgerUIFormItem {
        .row(LedgerUIFormRow(
            id: id, title: entry.title, detail: entry.date.formatted(date: .abbreviated, time: .shortened),
            value: ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file), end: .disclosure,
            tap: LedgerUIFormAction { opened = LedgerCrashReportPage(entry: entry, deletable: deletable) },
            delete: deletable ? LedgerUIFormAction { delete(entry) } : nil))
    }

    private func delete(_ entry: LedgerCrashEntry) {
        LedgerCrashLog.shared.delete(entry)
        reload()
    }

    private func reload() {
        entries = LedgerCrashLog.shared.entries()
        let purchases = LedgerPurchaseLog()
        purchaseLog = purchases.text().map { text in
            let date = try? purchases.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return LedgerCrashEntry(url: purchases.url, title: String(localized: "购买记录"),
                                    date: date ?? Date(), size: text.utf8.count, text: text)
        }
        agentLog = nil
        guard let repository = session.localRepository else { return }
        let runtime = repository.workspace.rootDirectory.appendingPathComponent("runtime")
        for name in [LedgerAgentCrashReport.fileName, "agent-crash.previous.log"] {
            let url = runtime.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { continue }
            let text = LedgerAgentCrashReport
                .crashingGoroutine(String(decoding: data.prefix(LedgerAgentCrashReport.maximumBytes), as: UTF8.self))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            agentLog = LedgerCrashEntry(url: url, title: String(localized: "账本引擎诊断"),
                                        date: date, size: data.count, text: text)
            break
        }
    }
}

/// A report 诊断 opens.
private struct LedgerCrashReportPage: Hashable {
    let entry: LedgerCrashEntry
    /// Not for a report another part of the app owns and shows itself.
    let deletable: Bool

    func hash(into hasher: inout Hasher) { hasher.combine(entry.url) }
}

private struct LedgerCrashLogDetailView: View {
    let entry: LedgerCrashEntry
    /// nil for a report another part of the app owns and shows itself.
    let onDelete: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var confirmingDelete = false

    private var buttons: [LedgerUIFormButtons.Button] {
        var buttons: [LedgerUIFormButtons.Button] = [
            .init(id: "diagnostics-copy", title: copied ? String(localized: "已复制") : String(localized: "复制"),
                  symbol: copied ? "checkmark" : "doc.on.doc", tap: LedgerUIFormAction { _ in
                      UIPasteboard.general.string = entry.text
                      copied = true
                  }),
            .init(id: "diagnostics-share", title: String(localized: "分享"), symbol: "square.and.arrow.up",
                  tap: LedgerUIFormAction { LedgerUI.share([entry.text], from: $0) }),
        ]
        if onDelete != nil {
            buttons.append(.init(id: "diagnostics-delete", title: String(localized: "删除"), symbol: "trash", token: .expense,
                                 tap: LedgerUIFormAction { _ in confirmingDelete = true }))
        }
        return buttons
    }

    var body: some View {
        LedgerUIFormPage(style: .plain, sections: [
            LedgerUIFormSection(id: "report", header: entry.date.formatted(date: .abbreviated, time: .shortened), items: [
                .content(id: "text", LedgerUIFormWords(text: entry.text, token: .secondary, mono: true, selectable: true, most: 460), ruled: true),
            ]),
            LedgerUIFormSection(id: "actions", footer: String(localized: "报告只含固定的诊断字段，不含 API Key、账本金额或交易内容。"), items: [
                .content(id: "buttons", LedgerUIFormButtons(buttons: buttons), ruled: true),
            ]),
        ])
        .terminalNativeChrome()
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("删除这条崩溃日志？", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                onDelete?()
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
    }
}
