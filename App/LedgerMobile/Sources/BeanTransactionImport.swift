import SwiftUI
import CryptoKit

struct BeanTransactionImportView: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let file: LedgerImportSelectedFile
    var onSaved: () -> Void = {}
    @State private var text = ""
    @State private var error: String?
    @State private var busy = false
    @State private var preview: PreparedBookkeepingChange?

    var body: some View {
        NavigationStack {
            LedgerUIFormPage(style: .sheet, sections: [fileSection, textSection])
            .ledgerToast($error)
            .navigationTitle("导入 Beancount 交易")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        LedgerFeedback.light()
                        dismiss()
                    }
                    .disabled(busy)
                }
            }
        }
        .onAppear {
            if let decoded = String(data: file.data, encoding: .utf8) {
                text = decoded
            } else {
                error = String(localized: "请选择 UTF-8 编码的 .bean 文件。")
            }
        }
        .sheet(item: $preview) { prepared in
            BookkeepingPreviewView(preview: prepared) { _ in
                onSaved()
                dismiss()
            }
        }
        .interactiveDismissDisabled(busy)
        .ledgerPrivacyProtectedSheet()
    }

    private var fileSection: LedgerUIFormSection {
        LedgerUIFormSection(id: "file", items: [
            .content(id: "file", LedgerUIBeanFile(name: file.name, detail: String(localized: "\(file.data.count) 字节 · UTF-8 编码")), ruled: true),
        ], rule: LedgerUIBeanFile.rule, ruleEnd: 0).listed
    }

    private var textSection: LedgerUIFormSection {
        LedgerUIFormSection(
            id: "text", header: String(localized: "交易内容"),
            footer: String(localized: "系统保留原始分录、注释、标签与自定义元数据。完整包含 accounts、options 或 plugin 的账本，请从账本管理导入完整目录。"),
            items: [
                .content(id: "text", LedgerUIBeanText(text: text, enabled: !busy, change: LedgerUIFormAction { text = $0 }), ruled: true),
                .content(id: "check", LedgerUIBeanAction(
                    title: String(localized: "生成并校验预览"), symbol: "checkmark.shield.fill", busy: busy ? String(localized: "校验中…") : nil,
                    enabled: !busy && !text.isEmpty, tap: LedgerUIFormAction {
                        LedgerFeedback.light()
                        LedgerUI.endEditing()
                        Task { await prepare() }
                    }), ruled: true),
            ], footStyle: .caption2).listed
    }

    private func prepare() async {
        guard !busy, let repository = session.localRepository, session.phase == .ready, !session.privacyShielded else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let result = try await repository.prepareBeanTransactions(text)
            guard session.currentLocalLedgerDescriptor?.id == repository.descriptor.id,
                  session.phase == .ready, !session.privacyShielded else {
                await repository.discardPrepared(result)
                return
            }
            preview = result
        } catch {
            self.error = error.localizedDescription
        }
    }
}
