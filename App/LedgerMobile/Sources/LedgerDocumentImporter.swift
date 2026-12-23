import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if canImport(VisionKit) && !targetEnvironment(macCatalyst)
import VisionKit
#endif

/// A file chosen for the ledger, copied unchanged into a temporary folder of
/// its own until it is added.
struct LedgerPickedDocument: Equatable, Sendable {
    let url: URL
    let bytes: Int

    /// The folder is this file's alone.
    func discard() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

enum LedgerDocumentImportError: LocalizedError, Equatable {
    case tooLarge(Int)
    case notAFile
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case let .tooLarge(bytes):
            String(localized: "这个文件有 \(LedgerDocumentPresentation.size(bytes))，附件最大 25 MB。请先压缩或拆分。")
        case .notAFile: String(localized: "这是一个文件夹，不能作为附件。请选择单个文件。")
        case let .unreadable(reason): String(localized: "读取文件失败：") + reason
        }
    }
}

/// Copies chosen files into temporary storage; everything here runs off the
/// main thread.
enum LedgerDocumentIntake {
    static func copy(_ source: URL) async throws -> LedgerPickedDocument {
        try await Task.detached(priority: .userInitiated) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            var result: Result<LedgerPickedDocument, Error> = .failure(LedgerDocumentImportError.unreadable(""))
            var coordination: NSError?
            // Coordinated, so a file still in iCloud is downloaded first.
            NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordination) { url in
                result = Result { try copyNow(url, name: source.lastPathComponent) }
            }
            if let coordination { throw LedgerDocumentImportError.unreadable(coordination.localizedDescription) }
            return try result.get()
        }.value
    }

    static func copyNow(_ url: URL, name: String) throws -> LedgerPickedDocument {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        guard values.isDirectory != true else { throw LedgerDocumentImportError.notAFile }
        let bytes = values.fileSize ?? 0
        guard bytes <= LedgerDocumentPresentation.maximumBytes else { throw LedgerDocumentImportError.tooLarge(bytes) }
        let target = try place(for: name)
        do {
            try FileManager.default.copyItem(at: url, to: target)
        } catch {
            try? FileManager.default.removeItem(at: target.deletingLastPathComponent())
            throw LedgerDocumentImportError.unreadable(error.localizedDescription)
        }
        return LedgerPickedDocument(url: target, bytes: bytes)
    }

    static func store(_ data: Data, name: String) async throws -> LedgerPickedDocument {
        try await Task.detached(priority: .userInitiated) {
            guard data.count <= LedgerDocumentPresentation.maximumBytes else { throw LedgerDocumentImportError.tooLarge(data.count) }
            let target = try place(for: name)
            try data.write(to: target, options: [.atomic, .completeFileProtectionUnlessOpen])
            return LedgerPickedDocument(url: target, bytes: data.count)
        }.value
    }

    /// Scanned pages as one PDF. Pages are kept as JPEG: the renderer would
    /// otherwise store each one uncompressed.
    static func store(scan pages: [UIImage], name: String) async throws -> LedgerPickedDocument {
        let data = await Task.detached(priority: .userInitiated) {
            let first = pages.first?.size ?? CGSize(width: 595, height: 842)
            return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: first)).pdfData { context in
                for page in pages {
                    autoreleasepool {
                        let bounds = CGRect(origin: .zero, size: page.size)
                        context.beginPage(withBounds: bounds, pageInfo: [:])
                        let image = page.jpegData(compressionQuality: 0.7).flatMap(UIImage.init(data:)) ?? page
                        image.draw(in: bounds)
                    }
                }
            }
        }.value
        return try await store(data, name: name)
    }

    private static func place(for name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ledger-documents", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name.isEmpty ? "file" : name)
    }

    /// Clears copies left by a sheet that was closed without its buttons, such
    /// as when the app locked or quit.
    static func discardLeftovers() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-documents", isDirectory: true)
        let kept = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for url in kept {
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if Date().timeIntervalSince(created) > 3_600 { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// What the device reads from the file, for finding its transaction.
    /// Nothing leaves the device.
    static func read(_ url: URL) async -> LedgerDocumentFacts {
        await Task.detached(priority: .userInitiated) {
            switch LedgerDocumentKind(path: url.path) {
            case .pdf:
                return LedgerDocumentFacts(text: LedgerAgentAttachments.pdfText(url).text)
            case .image:
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      let image = LedgerAgentAttachments.downscaledImage(data) else { return LedgerDocumentFacts() }
                return LedgerDocumentFacts(text: LedgerAgentAttachments.recognizeText(in: image.cgImage))
            case .table, .other:
                return LedgerDocumentFacts()
            }
        }.value
    }
}

/// Where a new attachment comes from.
enum LedgerDocumentOrigin: String, CaseIterable, Identifiable {
    case camera, scan, photos, files

    var id: String { rawValue }

    @MainActor static var available: [LedgerDocumentOrigin] {
        allCases.filter { origin in
            switch origin {
            case .camera: LedgerCameraPicker.isAvailable
            case .scan: LedgerDocumentScanner.isAvailable
            case .photos, .files: true
            }
        }
    }

    var title: String {
        switch self {
        case .camera: String(localized: "拍照")
        case .scan: String(localized: "扫描文稿")
        case .photos: String(localized: "从照片选择")
        case .files: String(localized: "从文件选择")
        }
    }

    var systemImage: String {
        switch self {
        case .camera: "camera"
        case .scan: "doc.viewfinder"
        case .photos: "photo.on.rectangle"
        case .files: "folder"
        }
    }
}

/// The choice of origins behind every 添加, 更换 and 重新选择文件.
struct LedgerDocumentOriginMenu<Label: View>: View {
    let onSelect: (LedgerDocumentOrigin) -> Void
    @ViewBuilder var label: Label

    var body: some View {
        Menu {
            ForEach(LedgerDocumentOrigin.available) { origin in
                Button(origin.title, systemImage: origin.systemImage) { onSelect(origin) }
                    .accessibilityIdentifier("documents-origin-\(origin.rawValue)")
            }
        } label: { label }
    }
}

extension View {
    /// Presents the picker for `origin` and hands over the chosen file.
    func ledgerDocumentImporter(_ origin: Binding<LedgerDocumentOrigin?>, busy: Binding<Bool>,
                                onPick: @escaping (Result<LedgerPickedDocument, Error>) -> Void) -> some View {
        modifier(LedgerDocumentImporter(origin: origin, busy: busy, onPick: onPick))
    }
}

private struct LedgerDocumentImporter: ViewModifier {
    @Binding var origin: LedgerDocumentOrigin?
    @Binding var busy: Bool
    let onPick: (Result<LedgerPickedDocument, Error>) -> Void
    @State private var photo: PhotosPickerItem?

    private func shows(_ value: LedgerDocumentOrigin) -> Binding<Bool> {
        Binding(get: { origin == value }, set: { if !$0, origin == value { origin = nil } })
    }

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: shows(.files), allowedContentTypes: [.item]) { result in
                switch result {
                case let .success(url): take { try await LedgerDocumentIntake.copy(url) }
                case let .failure(error): onPick(.failure(error))
                }
            }
            // `.current` keeps the original file, HEIC included.
            .photosPicker(isPresented: shows(.photos), selection: $photo, matching: .images, preferredItemEncoding: .current)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                take {
                    guard let file = try await item.loadTransferable(type: LedgerDocumentPhoto.self) else {
                        throw LedgerDocumentImportError.unreadable(String(localized: "照片无法读取"))
                    }
                    return try file.result.get()
                }
            }
            .fullScreenCover(isPresented: shows(.camera)) {
                LedgerCameraPicker { data in
                    take { try await LedgerDocumentIntake.store(data, name: String(localized: "照片") + ".jpg") }
                }
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: shows(.scan)) {
                LedgerDocumentScanner { result in
                    switch result {
                    case let .success(pages):
                        take { try await LedgerDocumentIntake.store(scan: pages, name: String(localized: "扫描件") + ".pdf") }
                    case let .failure(error): onPick(.failure(error))
                    }
                }
                .ignoresSafeArea()
            }
    }

    private func take(_ work: @escaping @MainActor () async throws -> LedgerPickedDocument) {
        busy = true
        Task {
            do {
                let picked = try await work()
                busy = false
                onPick(.success(picked))
            } catch {
                busy = false
                onPick(.failure(error))
            }
        }
    }
}

/// A photo as the file the library holds.
private struct LedgerDocumentPhoto: Transferable {
    /// Kept as a result: a thrown error reaches the page as a generic
    /// transfer failure, without the reason.
    let result: Result<LedgerPickedDocument, Error>

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            LedgerDocumentPhoto(result: Result {
                try LedgerDocumentIntake.copyNow(received.file, name: received.file.lastPathComponent)
            })
        }
    }
}

#if canImport(VisionKit) && !targetEnvironment(macCatalyst)
/// The system's document scanner: straightened pages, several to a file.
struct LedgerDocumentScanner: UIViewControllerRepresentable {
    static let isAvailable: Bool = VNDocumentCameraViewController.isSupported

    let onScan: (Result<[UIImage], Error>) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
        let parent: LedgerDocumentScanner
        init(_ parent: LedgerDocumentScanner) { self.parent = parent }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let pages = (0..<scan.pageCount).map(scan.imageOfPage(at:))
            parent.dismiss()
            if !pages.isEmpty { parent.onScan(.success(pages)) }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.dismiss() }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            parent.dismiss()
            parent.onScan(.failure(error))
        }
    }
}
#else
struct LedgerDocumentScanner: View {
    static let isAvailable = false
    let onScan: (Result<[UIImage], Error>) -> Void
    var body: some View { EmptyView() }
}
#endif
