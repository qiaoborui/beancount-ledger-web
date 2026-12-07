#if os(iOS)
import SwiftUI
import UIKit
import WebKit

/// Turns an artifact into a file to share: one tall PDF page, vector where it
/// can be, and a long image drawn from that same page. The file holds what
/// the screen shows, the heading included, and nothing reaches the network.
enum LedgerAgentArtifactExport {
    enum Format: String, CaseIterable, Identifiable {
        case image
        case pdf

        var id: String { rawValue }
        var fileExtension: String { self == .image ? "png" : "pdf" }
    }

    enum ExportError: Error { case empty, unreadable }

    /// The width a native artifact is laid out at, a phone's.
    static let nativeWidth: CGFloat = 390
    static let margin: CGFloat = 18
    /// A long image is drawn at up to 3x, fewer for very long pages, so it
    /// stays well inside an image's memory.
    static let maximumPixels: CGFloat = 48_000_000
    static let maximumScale: CGFloat = 3

    /// A native artifact: the heading and its blocks, laid out once at a
    /// phone's width.
    @MainActor
    static func pdf<Content: View>(native content: Content, scheme: ColorScheme) throws -> Data {
        let page = content
            .padding(.horizontal, margin)
            .padding(.vertical, 20)
            .frame(width: nativeWidth, alignment: .leading)
            .background(LedgerAgentPalette.page)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: page)
        renderer.proposedSize = ProposedViewSize(width: nativeWidth, height: nil)
        var result: Data?
        renderer.render { size, draw in
            guard size.width > 0, size.height > 0 else { return }
            result = drawPDF(size: size, scheme: scheme) { context in draw(context) }
        }
        guard let result else { throw ExportError.empty }
        return result
    }

    /// An HTML artifact: the heading drawn natively above the page the web
    /// view shows now, its queries already answered.
    @MainActor
    static func pdf<Heading: View>(web webView: WKWebView, heading: Heading, scheme: ColorScheme) async throws -> Data {
        let configuration = WKPDFConfiguration()
        // The page's own height, not the view's: a short page would carry the
        // view's empty bottom along.
        let width = webView.bounds.width
        if width > 0, let height = try? await webView.evaluateJavaScript(
            "Math.ceil(Math.max(document.body.scrollHeight, document.body.offsetHeight))") as? Double, height > 0 {
            configuration.rect = CGRect(x: 0, y: 0, width: width, height: CGFloat(height))
        }
        let webData = try await webView.pdf(configuration: configuration)
        guard let provider = CGDataProvider(data: webData as CFData),
              let web = CGPDFDocument(provider),
              let webPage = web.page(at: 1) else { throw ExportError.unreadable }
        let webBox = webPage.getBoxRect(.mediaBox)
        guard webBox.width > 0, webBox.height > 0 else { throw ExportError.empty }

        let renderer = ImageRenderer(content: heading
            .frame(width: webBox.width, alignment: .leading)
            .environment(\.colorScheme, scheme))
        renderer.proposedSize = ProposedViewSize(width: webBox.width, height: nil)
        let top: CGFloat = 20, gap: CGFloat = 10
        var result: Data?
        renderer.render { headingSize, drawHeading in
            let size = CGSize(width: webBox.width + margin * 2,
                              height: top + headingSize.height + gap + webBox.height)
            // PDF space rises from the bottom: the page sits at the bottom,
            // the heading above it.
            result = drawPDF(size: size, scheme: scheme) { context in
                context.saveGState()
                context.translateBy(x: margin - webBox.minX, y: -webBox.minY)
                context.drawPDFPage(webPage)
                context.restoreGState()
                context.saveGState()
                context.translateBy(x: margin, y: webBox.height + gap)
                drawHeading(context)
                context.restoreGState()
            }
        }
        guard let result else { throw ExportError.empty }
        return result
    }

    /// One page of `size`, filled with the page's ground first.
    private static func drawPDF(size: CGSize, scheme: ColorScheme, content: (CGContext) -> Void) -> Data? {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        context.setFillColor(ground(scheme).cgColor)
        context.fill(box)
        content(context)
        context.endPDFPage()
        context.closePDF()
        return data.length > 0 ? data as Data : nil
    }

    static func ground(_ scheme: ColorScheme) -> UIColor {
        UIColor.ledgerThemed(.page)
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))
    }

    /// The scale a page of `size` is drawn at as an image.
    static func imageScale(for size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        let fits = (maximumPixels / (size.width * size.height)).squareRoot()
        return max(min(maximumScale, fits), 0.5)
    }

    /// The PDF's first page as a PNG, its ground opaque.
    static func png(fromPDF data: Data, scheme: ColorScheme) throws -> Data {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { throw ExportError.unreadable }
        let box = page.getBoxRect(.mediaBox)
        let format = UIGraphicsImageRendererFormat()
        format.scale = imageScale(for: box.size)
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: box.size, format: format).image { renderer in
            let context = renderer.cgContext
            context.setFillColor(ground(scheme).cgColor)
            context.fill(CGRect(origin: .zero, size: box.size))
            context.translateBy(x: 0, y: box.height)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(page)
        }
        guard let png = image.pngData() else { throw ExportError.empty }
        return png
    }

    /// A file name from the artifact's title, without characters a file
    /// system or a share target would trip on.
    static func fileName(title: String, format: Format) -> String {
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t").union(.controlCharacters)
        let cleaned = title.unicodeScalars.map { banned.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".-")))
        let base = cleaned.isEmpty ? "Artifact" : String(cleaned.prefix(60))
        return "\(base).\(format.fileExtension)"
    }
}

/// Holds the web view an HTML artifact shows, so the screen can export the
/// page as it is.
@MainActor
final class LedgerAgentArtifactWebHandle {
    weak var webView: WKWebView?
}

/// The system share sheet for a file the screen made.
struct LedgerAgentShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
