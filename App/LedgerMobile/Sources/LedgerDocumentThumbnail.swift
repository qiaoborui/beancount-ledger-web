import QuickLookThumbnailing
import SwiftUI

/// A page's place for a document file: the ledger's own, or one just picked.
enum LedgerDocumentFileSource: Hashable, Sendable {
    case ledger(LedgerDocumentFileVersion)
    case picked(URL)
    /// The directive's file is gone.
    case missing(path: String)

    init(_ document: LedgerDocument) {
        self = document.exists ? .ledger(document.file) : .missing(path: document.path)
    }

    var kind: LedgerDocumentKind {
        switch self {
        case let .ledger(file): LedgerDocumentKind(path: file.path)
        case let .missing(path): LedgerDocumentKind(path: path)
        case let .picked(url): LedgerDocumentKind(path: url.path)
        }
    }

    @MainActor func url(in session: LedgerSession) async throws -> URL {
        switch self {
        case let .ledger(file): try await session.documentFile(path: file.path)
        case let .missing(path): try await session.documentFile(path: path)
        case let .picked(url): url
        }
    }
}

/// Quick Look thumbnails drawn from the actual files: in memory for the run,
/// and on disk for a ledger's own files. iOS may empty the memory one whenever
/// the app leaves the screen.
@MainActor
private enum LedgerDocumentThumbnails {
    struct Key: Hashable {
        let source: LedgerDocumentFileSource
        /// Two ledgers may hold the same path.
        let ledgerID: UUID?
        let size: CGSize
        let scale: CGFloat

        /// Nil for a file that is not a ledger's own.
        var stored: LedgerDocumentThumbnailKey? {
            guard case let .ledger(file) = source, let ledgerID else { return nil }
            return .init(ledgerID: ledgerID, file: file, width: Int(size.width * scale), height: Int(size.height * scale))
        }
    }

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        return cache
    }()

    private static func name(_ key: Key) -> NSString {
        let file = switch key.source {
        // A date on its own prints whole seconds only.
        case let .ledger(file): "\(file.path)|\(file.bytes ?? -1)|\(file.modified?.timeIntervalSinceReferenceDate ?? 0)"
        case let .picked(url): url.absoluteString
        case let .missing(path): path
        }
        return "\(key.ledgerID?.uuidString ?? "")|\(file)|\(key.size)|\(key.scale)" as NSString
    }

    static func cached(_ key: Key) -> UIImage? { cache.object(forKey: name(key)) }

    static func image(_ key: Key, in session: LedgerSession) async -> UIImage? {
        if let image = cached(key) { return image }
        let image: UIImage
        if let stored = key.stored, let data = await LedgerDocumentThumbnailStore.shared.data(for: stored),
           let read = UIImage(data: data, scale: key.scale) {
            image = await read.byPreparingForDisplay() ?? read
        } else {
            guard !Task.isCancelled, let url = try? await key.source.url(in: session) else { return nil }
            // A ledger's file comes as a copy in a folder of its own.
            defer { if case .ledger = key.source { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
            guard !Task.isCancelled, let drawn = await generate(url, size: key.size, scale: key.scale) else { return nil }
            image = drawn
            if let stored = key.stored { save(drawn, for: stored) }
        }
        cache.setObject(image, forKey: name(key))
        return image
    }

    private static func save(_ image: UIImage, for key: LedgerDocumentThumbnailKey) {
        Task.detached(priority: .utility) {
            guard let data = image.pngData() else { return }
            await LedgerDocumentThumbnailStore.shared.save(data, for: key)
        }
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
    private var key: LedgerDocumentThumbnails.Key {
        .init(source: source, ledgerID: session.localLedgerID, size: requested, scale: displayScale)
    }
    private var revealed: Bool { session.amountsVisible && !session.privacyShielded }

    private struct LoadKey: Equatable {
        let key: LedgerDocumentThumbnails.Key
        let revealed: Bool
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if case .missing = source {
                BalancedPalette.page
                Image(systemName: "exclamationmark.circle").font(.system(size: 15)).foregroundStyle(BalancedPalette.expense)
            } else if revealed, let image = LedgerDocumentThumbnails.cached(key) ?? image {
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
        .task(id: LoadKey(key: key, revealed: revealed)) { await load() }
    }

    private func load() async {
        guard revealed else { image = nil; return }
        if case .missing = source { return }
        let key = self.key
        // The page draws one that is in memory at once, without the placeholder.
        if let cached = LedgerDocumentThumbnails.cached(key) { image = cached; return }
        image = nil
        let loaded = await LedgerDocumentThumbnails.image(key, in: session)
        guard !Task.isCancelled else { return }
        image = loaded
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

// MARK: - UIKit

/// What a thumbnail shows, and where it reads the file.
struct LedgerUIDocumentPaper: Equatable {
    let source: LedgerDocumentFileSource
    let ledgerID: UUID?
    /// Not while amounts are hidden: an invoice's thumbnail shows what it cost.
    let revealed: Bool
    let session: LedgerSession

    @MainActor init(_ source: LedgerDocumentFileSource, in session: LedgerSession) {
        self.source = source
        ledgerID = session.localLedgerID
        revealed = session.amountsVisible && !session.privacyShielded
        self.session = session
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.ledgerID == rhs.ledgerID && lhs.revealed == rhs.revealed && lhs.session === rhs.session
    }
}

/// `LedgerDocumentThumbnail` for the pages of UIKit. Without a paper it is
/// the drawing of an empty sheet.
@MainActor
final class LedgerUIDocumentThumbnail: UIView {
    private let size: CGSize
    private let drawing = LedgerUIDocumentDrawing()
    private let picture = UIImageView()
    private let lost = UIImageView()
    private let edge = CAShapeLayer()
    private var paper: LedgerUIDocumentPaper?
    private var loading: Task<Void, Never>?
    /// What `picture` shows or is loading.
    private var key: LedgerDocumentThumbnails.Key?

    init(size: CGSize, radius: CGFloat) {
        self.size = size
        super.init(frame: CGRect(origin: .zero, size: size))
        clipsToBounds = true
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        lost.image = LedgerAgentRowType.symbol("exclamationmark.circle", size: 15)
        lost.tintColor = .ledgerThemed(.expense)
        lost.contentMode = .center
        for view in [drawing, picture, lost] as [UIView] { addSubview(view) }
        edge.fillColor = nil
        edge.lineWidth = 1
        edge.path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5), cornerRadius: radius - 0.5).cgPath
        layer.addSublayer(edge)
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
            setContentHuggingPriority(.required, for: axis)
            setContentCompressionResistancePriority(.required, for: axis)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIDocumentThumbnail, _: UITraitCollection) in view.paint() }
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize { size }

    func show(_ paper: LedgerUIDocumentPaper?) {
        self.paper = paper
        paint()
        load()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            loading?.cancel()
            loading = nil
            if picture.image == nil { key = nil }
        } else {
            load()
        }
    }

    private var isMissing: Bool { if case .missing = paper?.source { true } else { false } }

    private func paint() {
        drawing.kind = paper?.source.kind ?? .pdf
        drawing.isHidden = isMissing || picture.image != nil
        lost.isHidden = !isMissing
        backgroundColor = .ledgerThemed(isMissing ? .page : .card)
        edge.strokeColor = UIColor.ledgerThemed(isMissing ? .expense : .ruleStrong).resolvedColor(with: traitCollection).cgColor
        edge.lineDashPattern = isMissing ? [4, 3] : nil
    }

    private func set(_ image: UIImage?) {
        picture.image = image
        drawing.isHidden = isMissing || image != nil
        setNeedsLayout()
    }

    private func load() {
        guard let paper, paper.revealed, !isMissing else {
            loading?.cancel()
            key = nil
            return set(nil)
        }
        guard window != nil else { return }
        // Made a little larger than drawn, so a filled frame stays sharp.
        let next = LedgerDocumentThumbnails.Key(source: paper.source, ledgerID: paper.ledgerID,
                                                size: CGSize(width: size.width * 1.5, height: size.height * 1.5), scale: traitCollection.displayScale)
        guard next != key else { return }
        key = next
        loading?.cancel()
        if let cached = LedgerDocumentThumbnails.cached(next) { return set(cached) }
        set(nil)
        loading = Task { [weak self, session = paper.session] in
            let image = await LedgerDocumentThumbnails.image(next, in: session)
            guard !Task.isCancelled, let self, key == next else { return }
            set(image)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        drawing.frame = bounds
        lost.frame = bounds
        // Fills the frame from the top, as a page is read.
        guard let image = picture.image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
        let filled = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        picture.frame = CGRect(x: (bounds.width - filled.width) / 2, y: 0, width: filled.width, height: filled.height)
    }
}

/// `LedgerDocumentPlaceholder`: a page, a photo or a sheet, scaled to its frame.
@MainActor
private final class LedgerUIDocumentDrawing: UIView {
    var kind = LedgerDocumentKind.pdf { didSet { if kind != oldValue { setNeedsDisplay() } } }

    init() {
        super.init(frame: .zero)
        isOpaque = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIDocumentDrawing, _: UITraitCollection) in view.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        let size = bounds.size
        let line = UIColor.ledgerThemed(.ruleStrong), strong = UIColor.ledgerThemed(.edge)
        let unit = min(size.width / 40, size.height / 50)
        UIColor.ledgerThemed(kind == .image ? .sunken : .card).setFill()
        UIBezierPath(rect: bounds).fill()
        func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: UIColor) {
            color.setFill()
            UIBezierPath(roundedRect: CGRect(x: x * unit, y: y * unit, width: width, height: height * unit), cornerRadius: height * unit / 2).fill()
        }
        switch kind {
        case .image:
            let ground = size.height * 0.62
            line.setFill()
            UIBezierPath(rect: CGRect(x: 0, y: ground, width: size.width, height: size.height - ground)).fill()
            UIBezierPath(ovalIn: CGRect(x: size.width * 0.62, y: size.height * 0.18, width: 8 * unit, height: 8 * unit)).fill()
            let hill = UIBezierPath()
            hill.move(to: CGPoint(x: 0, y: ground))
            hill.addLine(to: CGPoint(x: size.width * 0.36, y: size.height * 0.36))
            hill.addLine(to: CGPoint(x: size.width * 0.72, y: ground))
            hill.fill()
        case .table:
            let grid = UIBezierPath()
            for column in 1..<3 {
                let x = size.width * CGFloat(column) / 3
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            for row in 1..<6 {
                let y = size.height * CGFloat(row) / 6
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            line.setStroke()
            grid.stroke()
        case .pdf, .other:
            let full = size.width - 14 * unit
            bar(7, 8, full * 0.55, 4, strong)
            for row in 0..<3 { bar(7, 17 + CGFloat(row) * 6, full, 2, line) }
            bar(7, 35, full * 0.6, 2, line)
        }
    }
}
