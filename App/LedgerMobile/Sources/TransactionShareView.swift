import SwiftUI
#if canImport(os)
import os
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Transaction Share Sheet

struct TransactionShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    let transactions: [LedgerTransaction]
    let currency: String
    let accountLabels: [String: String]

    enum ShareTab: String, CaseIterable, Identifiable {
        case card = "票据长图"
        case text = "文字清单"
        var id: String { rawValue }

        var title: String {
            switch self {
            case .card: String(localized: "票据长图")
            case .text: String(localized: "文字清单")
            }
        }
    }

    @State private var selectedTab: ShareTab = .card
    @State private var renderedUIImage: UIImage?
    @State private var tempImageURL: URL?
    @State private var imageDirectory = ShareImageDirectory()
    @State private var actionNotice: String?
    /// The notice says the picture is still being made.
    @State private var rendering = false
    @EnvironmentObject private var session: LedgerSession

    #if canImport(os)
    private static let logger = Logger(subsystem: "app.beancount.ledger", category: "transaction-share")
    #endif

    private var isSingle: Bool {
        transactions.count == 1
    }

    private var shareText: String {
        TransactionShareTextFormatter.format(
            transactions: transactions,
            currency: currency,
            accountLabels: accountLabels
        )
    }

    private var sheetTitle: String {
        if isSingle {
            return String(localized: "分享记账凭证")
        } else {
            return String(localized: "合并分享 · \(transactions.count) 笔流水")
        }
    }

    var body: some View {
        NavigationStack {
            LedgerUIEntryPage(
                bar: LedgerUIEntryPart("tabs", LedgerUIShareTabs(
                    titles: ShareTab.allCases.map(\.title), chosen: selectedTab == .card ? 0 : 1,
                    choose: LedgerUIFormAction { selectedTab = ShareTab.allCases[$0] })),
                parts: [preview], foot: [LedgerUIEntryPart("buttons", buttons)], end: 0, errorMessage: .constant(nil),
                width: 10_000, face: selectedTab == .card ? 0 : 1, bounces: true)
            .ledgerToast($actionNotice, style: rendering ? .pending : .confirmed)
            .background(BalancedPalette.page)
            .navigationTitle(sheetTitle)
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                await Task.yield()
                renderCard()
            }
            // Locking removes the on-disk receipt, as the text export promises;
            // unlocking renders a fresh one for the still-open sheet.
            .onChange(of: session.phase) { _, phase in
                if phase == .ready {
                    if tempImageURL == nil { renderCard() }
                } else {
                    imageDirectory.discard()
                    tempImageURL = nil
                    renderedUIImage = nil
                }
            }
        }
    }

    private var card: LedgerUIShareCard.Kind {
        if isSingle, let transaction = transactions.first { return .receipt(transaction, labels: accountLabels) }
        return .statement(transactions, labels: accountLabels)
    }

    private var preview: LedgerUIEntryPart {
        switch selectedTab {
        case .card: LedgerUIEntryPart("card", LedgerUIShareCard(kind: card, top: 16, bottom: 16))
        case .text: LedgerUIEntryPart("text", LedgerUIShareText(text: shareText))
        }
    }

    private var buttons: LedgerUIShareBar {
        switch selectedTab {
        case .card:
            LedgerUIShareBar(copyTitle: String(localized: "拷贝图片"), sendTitle: String(localized: "系统分享"), busy: tempImageURL == nil,
                             copy: LedgerUIFormAction { copyImage() },
                             send: LedgerUIFormAction { source in
                                 guard let tempImageURL else { return }
                                 let title = isSingle ? String(localized: "记账凭证") : String(localized: "消费对账清单")
                                 LedgerUI.share([LedgerUIShareItem(url: tempImageURL, title: title)], from: source)
                             })
        case .text:
            LedgerUIShareBar(copyTitle: String(localized: "拷贝文字"), sendTitle: String(localized: "分享文字"),
                             copy: LedgerUIFormAction { copyText() },
                             send: LedgerUIFormAction { LedgerUI.share([shareText], from: $0) })
        }
    }

    // MARK: - Helper Actions

    @MainActor
    private func renderCard() {
        let image = LedgerUIShareCard.picture(card, scale: 3)
        renderedUIImage = image
        guard let data = image.pngData() else { return }
        let safeDate = transactions.first?.date.replacingOccurrences(of: "-", with: "") ?? "tx"
        let fileName = isSingle ? "Ledger-Receipt-\(safeDate).png" : "Ledger-Statement-\(transactions.count)tx.png"
        do {
            tempImageURL = try imageDirectory.write(data, fileName: fileName)
        } catch {
            #if canImport(os)
            Self.logger.error("Failed to write temp image: \(error.localizedDescription, privacy: .public)")
            #endif
        }
    }

    private func copyImage() {
        #if canImport(UIKit)
        if let image = renderedUIImage {
            UIPasteboard.general.image = image
            rendering = false
            actionNotice = String(localized: "已拷贝长图到剪贴板")
            LedgerFeedback.success()
        } else if let url = tempImageURL, let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
            UIPasteboard.general.image = img
            rendering = false
            actionNotice = String(localized: "已拷贝长图到剪贴板")
            LedgerFeedback.success()
        } else {
            renderCard()
            rendering = true
            actionNotice = String(localized: "正在生成图片，请稍候")
        }
        #endif
    }

    private func copyText() {
        #if canImport(UIKit)
        UIPasteboard.general.string = shareText
        rendering = false
        actionNotice = String(localized: "已复制文字清单到剪贴板")
        LedgerFeedback.success()
        #endif
    }
}

/// Owns the rendered receipt's private temp directory, one per sheet. It lives
/// in the sheet's state, so it is released when the sheet ends, not when a
/// system share controller merely hides the sheet while still reading the file.
final class ShareImageDirectory {
    private var directory: URL?

    func write(_ data: Data, fileName: String) throws -> URL {
        discard()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ledger-share-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        self.directory = directory
        let fileURL = directory.appendingPathComponent(fileName)
        try data.write(to: fileURL, options: [.completeFileProtection])
        return fileURL
    }

    func discard() {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
        self.directory = nil
    }

    deinit { discard() }
}

/// Explicit file export leaves existing image/text/clipboard sharing unchanged.
/// Only the complete prepared file is shared; never read it back into one String.
struct TransactionTextExportSheet: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.dismiss) private var dismiss
    let export: LocalTransactionShareExport

    var body: some View {
        NavigationStack {
            LedgerUIFormPage(style: .plain, sections: [
                LedgerUIFormSection(id: "ready", items: [
                    .content(id: "title", LedgerUIShareLine(text: String(localized: "完整文字文件已准备"), symbol: "doc.text"), ruled: true),
                    .content(id: "count", LedgerUIShareLine(
                        text: String(localized: "共 \(export.count) 笔，包含当前筛选范围内的全部已选交易，不限于本页。"), secondary: true), ruled: true),
                ], ground: .systemBackground, rule: LedgerUIShareLine.text),
                LedgerUIFormSection(id: "share", items: [
                    .content(id: "share", LedgerUIShareLine(
                        id: "transaction-text-export-share", text: String(localized: "分享文字文件"), symbol: "square.and.arrow.up",
                        enabled: session.phase == .ready && !session.privacyShielded,
                        tap: LedgerUIFormAction { LedgerUI.share([export.url], from: $0) }), ruled: true),
                    .content(id: "note", LedgerUIShareLine(
                        text: String(localized: "这是完整的 UTF-8 文字文件。关闭此窗口或锁定账本后，会清除本机临时文件；已交给其他应用的副本不受此清理影响。")), ruled: true),
                ], ground: .systemBackground, rule: LedgerUIShareLine.text),
            ])
            .navigationTitle("导出流水文字")
            .terminalNativeChrome()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        // The presenting sheet owns cleanup via onDismiss. A system share
        // controller may hide this view without ending the export presentation.
    }
}
