#if os(iOS)
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What Pilot's page puts over itself: sheets, pickers and alerts, all
/// presented from UIKit by the page's controller. The sheets' content is still
/// SwiftUI, in a hosting controller handed the page's environment.
extension LedgerAgentChatController {
    func show(_ presentation: LedgerAgentChatPresentation) {
        switch presentation {
        case let .settings(modelOnly):
            sheet(NavigationStack { LedgerAgentSettingsView(modelOnly: modelOnly) }.ledgerPrivacyProtectedSheet())
        case .unlock:
            sheet(NavigationStack { LedgerAssistantUnlockView(showsDone: true) }.ledgerPrivacyProtectedSheet())
        case .memory:
            sheet(NavigationStack { LedgerAgentMemoryView() }.ledgerPrivacyProtectedSheet())
        case let .draftPreview(prepared):
            let controller = UIHostingController(rootView: host(BookkeepingPreviewView(preview: prepared) { _ in }))
            controller.modalPresentationStyle = .fullScreen
            presentOnTop(controller)
        case let .attachmentPreview(url, title):
            let preview = LedgerAgentAttachmentPreviewController(url: url, title: title)
            attachmentPreview = preview
            presentOnTop(preview)
        case .files:
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: LedgerAgentAttachments.pickerTypes)
            picker.allowsMultipleSelection = true
            picker.delegate = self
            presentOnTop(picker)
        case .photos:
            var configuration = PHPickerConfiguration()
            configuration.filter = .images
            configuration.selectionLimit = 6
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = self
            presentOnTop(picker)
        case .camera:
            guard LedgerCameraPicker.isAvailable else { return }
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.cameraCaptureMode = .photo
            picker.modalPresentationStyle = .fullScreen
            picker.delegate = self
            presentOnTop(picker)
        case let .rename(target):
            rename(target)
        case let .confirm(confirmation):
            confirm(confirmation)
        case let .notice(title, message):
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "好"), style: .cancel))
            presentOnTop(alert)
        }
    }

    /// A page sheet of SwiftUI content.
    private func sheet<Content: View>(_ content: Content) {
        let controller = UIHostingController(rootView: host(content))
        controller.modalPresentationStyle = .pageSheet
        presentOnTop(controller)
    }

    /// Over whatever is already up: a sheet's alert, a picker's sheet.
    private func presentOnTop(_ controller: UIViewController) {
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(controller, animated: true)
    }

    // MARK: Alerts

    /// The rename alert: saving an empty name gives the conversation back its
    /// generated one.
    private func rename(_ target: LedgerAgentRenameTarget) {
        let alert = UIAlertController(title: String(localized: "重命名对话"),
                                      message: String(localized: "留空就用自动起的名字。"), preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = String(localized: "名称")
            field.text = target.name
            field.clearButtonMode = .whileEditing
            field.accessibilityIdentifier = "ledger-agent-rename-field"
        }
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "保存"), style: .default) { [weak alert] _ in
            let name = alert?.textFields?.first?.text ?? ""
            LedgerAgentSessions.shared.rename(target.id, to: name, shown: target.shown)
        })
        presentOnTop(alert)
    }

    /// A regenerate, edit or switch that would replace written answers or an
    /// unreviewed draft waits for the user's word.
    private func confirm(_ confirmation: LedgerAgentBranchConfirmation) {
        let alert = UIAlertController(title: confirmation.title, message: confirmation.message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "继续"), style: .default) { [weak self] _ in
            self?.model.confirming = nil
            self?.model.perform(confirmation.action, confirmed: true)
        })
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel) { [weak self] _ in
            self?.model.confirming = nil
        })
        presentOnTop(alert)
    }
}

/// Quick Look for a file sent with a question: PDF, spreadsheet, CSV or image,
/// shown with the name the user knows it by rather than its stored file name.
@MainActor
final class LedgerAgentAttachmentPreviewController: QLPreviewController, QLPreviewControllerDataSource {
    private let item: LedgerAgentAttachmentPreviewItem

    init(url: URL, title: String) {
        item = LedgerAgentAttachmentPreviewItem(url: url, title: title)
        super.init(nibName: nil, bundle: nil)
        dataSource = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { item }
}

private final class LedgerAgentAttachmentPreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(url: URL, title: String) {
        previewItemURL = url
        previewItemTitle = title
    }
}

// MARK: - Pickers

extension LedgerAgentChatController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        model.attach(urls.map { .file($0) })
    }
}

extension LedgerAgentChatController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !results.isEmpty else { return }
        model.attach(results.enumerated().map { .photo($1.itemProvider, index: $0) })
    }
}

extension LedgerAgentChatController: UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        guard let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.85) else { return }
        model.attach([.imageData(data, suggestedName: String(localized: "票据照片") + ".jpg")])
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }
}
#endif
