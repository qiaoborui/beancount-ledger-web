import QuickLookThumbnailing
import SwiftUI

/// A page's place for a document file: the ledger's own, or one just picked.
enum LedgerDocumentFileSource: Hashable, Sendable {
    /// A path from the ledger root, and its size so a replaced file is drawn again.
    case ledger(path: String, bytes: Int?)
    case picked(URL)
    /// The directive's file is gone.
    case missing(path: String)

    init(_ document: LedgerDocument) {
        self = document.exists ? .ledger(path: document.path, bytes: document.bytes) : .missing(path: document.path)
    }

    var kind: LedgerDocumentKind {
        switch self {
        case let .ledger(path, _), let .missing(path): LedgerDocumentKind(path: path)
        case let .picked(url): LedgerDocumentKind(path: url.path)
        }
    }

    @MainActor func url(in session: LedgerSession) async throws -> URL {
        switch self {
        case let .ledger(path, _), let .missing(path): try await session.documentFile(path: path)
        case let .picked(url): url
        }
    }
}

/// Quick Look thumbnails drawn from the actual files, kept for the run.
@MainActor
private enum LedgerDocumentThumbnails {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        return cache
    }()

    static func key(_ source: LedgerDocumentFileSource, ledger: String, size: CGSize) -> NSString {
        "\(ledger)|\(source)|\(Int(size.width))x\(Int(size.height))" as NSString
    }

    static func cached(_ key: NSString) -> UIImage? { cache.object(forKey: key) }

    static func image(for url: URL, key: NSString, size: CGSize, scale: CGFloat) async -> UIImage? {
        guard let image = await generate(url, size: size, scale: scale) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    private nonisolated static func generate(_ url: URL, size: CGSize, scale: CGFloat) async -> UIImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumbnail, _ in
                continuation.resume(returning: thumbnail?.uiImage)
            }
        }
    }
}

/// A document's first page at a small size. A drawing of its type stands in
/// while it loads, when it has none, and whenever amounts are hidden: an
/// invoice's thumbnail shows what it cost.
struct LedgerDocumentThumbnail: View {
    @EnvironmentObject private var session: LedgerSession
    @Environment(\.displayScale) private var displayScale

    let source: LedgerDocumentFileSource
    var width: CGFloat? = 40
    var height: CGFloat = 50
    var cornerRadius: CGFloat = 7

    @State private var image: UIImage?

    /// Thumbnails are made a little larger than drawn, so a filled frame stays sharp.
    private var requested: CGSize { CGSize(width: (width ?? height) * 1.5, height: height * 1.5) }
    private var revealed: Bool { session.amountsVisible && !session.privacyShielded }

    private struct LoadKey: Equatable {
        let source: LedgerDocumentFileSource
        let revealed: Bool
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if case .missing = source {
                BalancedPalette.page
                Image(systemName: "exclamationmark.circle").font(.system(size: 15)).foregroundStyle(BalancedPalette.expense)
            } else if revealed, let image {
                BalancedPalette.card
                Color.clear.overlay(alignment: .top) { Image(uiImage: image).resizable().scaledToFill() }
            } else {
                LedgerDocumentPlaceholder(kind: source.kind)
            }
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .clipShape(shape)
        .overlay {
            if case .missing = source {
                shape.strokeBorder(BalancedPalette.expense, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            } else {
                shape.strokeBorder(BalancedPalette.ruleStrong, lineWidth: 1)
            }
        }
        .accessibilityHidden(true)
        .task(id: LoadKey(source: source, revealed: revealed)) { await load() }
    }

    private func load() async {
        guard revealed else { image = nil; return }
        if case .missing = source { return }
        let key = LedgerDocumentThumbnails.key(source, ledger: session.localLedgerKey, size: requested)
        if let cached = LedgerDocumentThumbnails.cached(key) { image = cached; return }
        image = nil
        guard let url = try? await source.url(in: session), !Task.isCancelled else { return }
        let loaded = await LedgerDocumentThumbnails.image(for: url, key: key, size: requested, scale: displayScale)
        guard !Task.isCancelled else { return }
        image = loaded
    }
}

private extension LedgerSession {
    /// Two ledgers may hold the same path.
    var localLedgerKey: String {
        if case let .local(id) = location { return id.uuidString }
        return ""
    }
}

/// A drawing of a page, a photo or a sheet, scaled to its frame.
struct LedgerDocumentPlaceholder: View {
    let kind: LedgerDocumentKind

    var body: some View {
        Canvas { context, size in
            let line = GraphicsContext.Shading.color(BalancedPalette.ruleStrong)
            let strong = GraphicsContext.Shading.color(BalancedPalette.edge)
            let unit = min(size.width / 40, size.height / 50)
            func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ shading: GraphicsContext.Shading) {
                let rect = CGRect(x: x * unit, y: y * unit, width: width, height: height * unit)
                context.fill(Path(roundedRect: rect, cornerRadius: height * unit / 2), with: shading)
            }
            switch kind {
            case .image:
                let ground = size.height * 0.62
                context.fill(Path(CGRect(x: 0, y: ground, width: size.width, height: size.height - ground)), with: line)
                context.fill(Path(ellipseIn: CGRect(x: size.width * 0.62, y: size.height * 0.18, width: 8 * unit, height: 8 * unit)), with: line)
                var hill = Path()
                hill.move(to: CGPoint(x: 0, y: ground))
                hill.addLine(to: CGPoint(x: size.width * 0.36, y: size.height * 0.36))
                hill.addLine(to: CGPoint(x: size.width * 0.72, y: ground))
                context.fill(hill, with: line)
            case .table:
                var grid = Path()
                for column in 1..<3 {
                    let x = size.width * CGFloat(column) / 3
                    grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height))
                }
                for row in 1..<6 {
                    let y = size.height * CGFloat(row) / 6
                    grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: line, lineWidth: 1)
            case .pdf, .other:
                let full = size.width - 14 * unit
                bar(7, 8, full * 0.55, 4, strong)
                for row in 0..<3 { bar(7, 17 + CGFloat(row) * 6, full, 2, line) }
                bar(7, 35, full * 0.6, 2, line)
            }
        }
        .background(kind == .image ? BalancedPalette.sunken : BalancedPalette.card)
        .accessibilityHidden(true)
    }
}
