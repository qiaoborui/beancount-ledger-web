#if os(iOS)
import UIKit

// A picture to share is laid out by hand: its width is given, and each piece
// says how large it is within a width and then takes its place. The same
// view is on the page and in the picture.

@MainActor
struct LedgerUISharePiece {
    enum Edge { case leading, center, trailing }

    /// What it takes of a width, or all it would like without one.
    let size: (CGFloat?) -> CGSize
    /// Puts its views in a frame of the board's.
    let place: (CGRect, UIView) -> Void
    /// Takes all the width there is.
    var fills = false
    /// Room that gives way to everything else.
    var isSpace = false

    // MARK: Words and marks

    static func text(_ text: String, font: UIFont, color: UIColor, lines: Int = 0, centered: Bool = false, trailing: Bool = false,
                     tracking: CGFloat = 0, least: CGFloat = 1, cut: NSLineBreakMode = .byTruncatingTail) -> LedgerUISharePiece {
        let label = LedgerUI.label(text, font: font, color: color, lines: lines, tracking: tracking)
        let whole = LedgerAgentRowType.size(of: label.attributedText ?? NSAttributedString(), width: .greatestFiniteMagnitude)
        if centered { label.textAlignment = .center }
        if trailing { label.textAlignment = .right }
        if lines == 1 {
            label.lineBreakMode = cut
            if least < 1 {
                label.adjustsFontSizeToFitWidth = true
                label.minimumScaleFactor = least
                label.baselineAdjustment = .alignCenters
            }
        }
        return LedgerUISharePiece(size: { width in
            guard let width, width < whole.width else { return whole }
            if lines == 1 {
                let room = max(0, width)
                if least < 1 {
                    // Its line is as low as the letters have become.
                    let height = whole.height * max(least, room / max(1, whole.width))
                    return CGSize(width: room, height: (height * UIScreen.main.scale).rounded(.up) / UIScreen.main.scale)
                }
                return CGSize(width: cut == .byTruncatingTail ? cutWidth(label.attributedText, to: room) : room, height: whole.height)
            }
            return LedgerAgentRowType.size(of: label.attributedText ?? NSAttributedString(), width: max(1, width))
        }, place: { frame, board in
            label.frame = frame
            // A label drops one more letter where its cut line fits to the hair.
            if lines == 1, least == 1, cut == .byTruncatingTail, frame.width < whole.width {
                label.frame.size.width += 2
                if trailing { label.frame.origin.x -= 2 }
            }
            board.addSubview(label)
        })
    }

    /// What is left of a line that is cut, as wide as its letters are.
    private static func cutWidth(_ text: NSAttributedString?, to width: CGFloat) -> CGFloat {
        guard let text, text.length > 0 else { return 0 }
        var attributes = text.attributes(at: 0, effectiveRange: nil)
        attributes[.paragraphStyle] = nil
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text.string, attributes: attributes))
        let mark = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        guard let short = CTLineCreateTruncatedLine(line, Double(width), .end, mark) else { return width }
        let scale = UIScreen.main.scale
        return min(width, ceil(CTLineGetTypographicBounds(short, nil, nil, nil) * scale) / scale)
    }

    static func symbol(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .regular, color: UIColor) -> LedgerUISharePiece {
        let image = LedgerAgentRowType.symbol(name, size: size, weight: weight) ?? UIImage()
        return LedgerUISharePiece(size: { _ in image.size }, place: { frame, board in
            board.addSubview(LedgerUIShareDrawing(frame: frame) { bounds, traits in
                image.withTintColor(color.resolvedColor(with: traits), renderingMode: .alwaysOriginal).draw(in: bounds)
            })
        })
    }

    /// A line across.
    static func rule(_ color: UIColor = .ledgerThemed(.rule), height: CGFloat = 0.5) -> LedgerUISharePiece {
        LedgerUISharePiece(size: { CGSize(width: $0 ?? 0, height: height) }, place: { frame, board in
            let line = UIView(frame: frame)
            line.backgroundColor = color
            board.addSubview(line)
        }, fills: true)
    }

    static let space = LedgerUISharePiece(size: { CGSize(width: $0 ?? 8, height: 0) }, place: { _, _ in }, fills: true, isSpace: true)

    // MARK: Rows and columns

    /// Side by side: the narrowest is asked first, and each may take an even
    /// share of what is left. Without `spacing` there is none beside a space.
    static func row(_ pieces: [LedgerUISharePiece], spacing: CGFloat? = nil, top: Bool = false) -> LedgerUISharePiece {
        let gaps = pieces.indices.dropLast().map { index in
            spacing ?? (pieces[index].isSpace || pieces[index + 1].isSpace ? 0 : 8)
        }
        let fills = pieces.contains(where: \.fills)
        let wishes = pieces.map { $0.size(nil).width }

        func measure(_ width: CGFloat?) -> [CGSize] {
            guard let width else { return pieces.map { $0.size(nil) } }
            var sizes = pieces.map { _ in CGSize.zero }
            let spaces = pieces.indices.filter { pieces[$0].isSpace }
            var room = width - gaps.reduce(0, +) - CGFloat(spaces.count) * 8
            let order = pieces.indices.filter { !pieces[$0].isSpace }
                .sorted { (pieces[$0].fills ? .infinity : wishes[$0]) < (pieces[$1].fills ? .infinity : wishes[$1]) }
            for (done, index) in order.enumerated() {
                sizes[index] = pieces[index].size(max(0, room / CGFloat(order.count - done)))
                room -= sizes[index].width
            }
            for index in spaces { sizes[index].width = 8 + max(0, room) / CGFloat(spaces.count) }
            return sizes
        }

        return LedgerUISharePiece(size: { width in
            let sizes = measure(width)
            return CGSize(width: sizes.map(\.width).reduce(0, +) + gaps.reduce(0, +), height: sizes.map(\.height).max() ?? 0)
        }, place: { frame, board in
            var x = frame.minX
            for (index, size) in measure(frame.width).enumerated() {
                let y = top ? frame.minY : (frame.minY + (frame.height - size.height) / 2).ledgerPixel
                pieces[index].place(CGRect(x: x.ledgerPixel, y: y, width: size.width, height: size.height), board)
                x += size.width + (gaps.indices.contains(index) ? gaps[index] : 0)
            }
        }, fills: fills)
    }

    static func column(_ pieces: [LedgerUISharePiece], spacing: CGFloat = 0, edge: Edge = .center) -> LedgerUISharePiece {
        LedgerUISharePiece(size: { width in
            let sizes = pieces.map { $0.size(width) }
            return CGSize(width: sizes.map(\.width).max() ?? 0,
                          height: sizes.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, pieces.count - 1)))
        }, place: { frame, board in
            var y = frame.minY
            for piece in pieces {
                let size = piece.size(frame.width)
                let x = switch edge {
                case .leading: frame.minX
                case .center: frame.minX + (frame.width - size.width) / 2
                case .trailing: frame.maxX - size.width
                }
                piece.place(CGRect(x: x.ledgerPixel, y: y.ledgerPixel, width: size.width, height: size.height), board)
                y += size.height + spacing
            }
        }, fills: pieces.contains(where: \.fills))
    }

    // MARK: Around a piece

    /// From the start of all the width there is.
    var wide: LedgerUISharePiece {
        LedgerUISharePiece(size: { width in
            let inner = size(width)
            return CGSize(width: width ?? inner.width, height: inner.height)
        }, place: { frame, board in
            place(CGRect(origin: frame.origin, size: size(frame.width)), board)
        }, fills: true)
    }

    func padded(_ insets: UIEdgeInsets, ground: UIColor? = nil, capsule: Bool = false) -> LedgerUISharePiece {
        LedgerUISharePiece(size: { width in
            let inner = size(width.map { max(0, $0 - insets.left - insets.right) })
            return CGSize(width: inner.width + insets.left + insets.right, height: inner.height + insets.top + insets.bottom)
        }, place: { frame, board in
            if let ground {
                let view = UIView(frame: frame)
                view.backgroundColor = ground
                if capsule {
                    view.layer.cornerRadius = min(frame.width, frame.height) / 2
                    view.layer.cornerCurve = .continuous
                }
                board.addSubview(view)
            }
            place(frame.inset(by: insets), board)
        }, fills: fills)
    }

    func padded(_ all: CGFloat, ground: UIColor? = nil) -> LedgerUISharePiece {
        padded(UIEdgeInsets(top: all, left: all, bottom: all, right: all), ground: ground)
    }

    /// In the middle of a circle.
    func ringed(_ side: CGFloat, color: UIColor) -> LedgerUISharePiece {
        LedgerUISharePiece(size: { _ in CGSize(width: side, height: side) }, place: { frame, board in
            let inner = size(nil)
            place(CGRect(x: (frame.midX - inner.width / 2).ledgerPixel, y: (frame.midY - inner.height / 2).ledgerPixel,
                         width: inner.width, height: inner.height), board)
            board.addSubview(LedgerUIShareDrawing.outline(frame, radius: side / 2, color: color))
        })
    }

    /// Read as one by VoiceOver.
    func spoken(_ words: String) -> LedgerUISharePiece {
        LedgerUISharePiece(size: size, place: { frame, board in
            let group = UIView(frame: frame)
            group.isAccessibilityElement = true
            group.accessibilityLabel = words
            group.accessibilityTraits = .staticText
            board.addSubview(group)
            place(group.bounds, group)
        }, fills: fills)
    }
}

/// Something drawn, again whenever light turns to dark.
@MainActor
final class LedgerUIShareDrawing: UIView {
    private let paint: (CGRect, UITraitCollection) -> Void
    /// The colours of a picture, where they are not the screen's.
    var settled: UITraitCollection? { didSet { setNeedsDisplay() } }

    init(frame: CGRect, paint: @escaping (CGRect, UITraitCollection) -> Void) {
        self.paint = paint
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LedgerUIShareDrawing, _) in view.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) { paint(bounds, settled ?? traitCollection) }

    /// A point of line on the frame's edge, half of it outside.
    static func outline(_ frame: CGRect, radius: CGFloat, color: UIColor) -> LedgerUIShareDrawing {
        LedgerUIShareDrawing(frame: frame.insetBy(dx: -0.5, dy: -0.5)) { bounds, traits in
            let path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: radius)
            path.lineWidth = 1
            color.resolvedColor(with: traits).setStroke()
            path.stroke()
        }
    }
}

private extension CGFloat {
    /// On a pixel of the screen.
    @MainActor var ledgerPixel: CGFloat {
        let scale = UIScreen.main.scale
        return (self * scale).rounded() / scale
    }
}
#endif
