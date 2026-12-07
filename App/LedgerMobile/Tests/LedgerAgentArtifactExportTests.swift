#if os(iOS)
import SwiftUI
import XCTest
@testable import LedgerMobile

/// Sharing an artifact as a long image or a PDF.
@MainActor
final class LedgerAgentArtifactExportTests: XCTestCase {
    func testNativeArtifactBecomesOneTallPageAndAnImageOfIt() throws {
        let content = VStack(alignment: .leading, spacing: 12) {
            ForEach(0..<40) { index in Text(verbatim: "第 \(index) 行") }
        }
        let pdf = try LedgerAgentArtifactExport.pdf(native: content, scheme: .light)
        let provider = try XCTUnwrap(CGDataProvider(data: pdf as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(document.numberOfPages, 1)
        let box = try XCTUnwrap(document.page(at: 1)).getBoxRect(.mediaBox)
        XCTAssertEqual(box.width, LedgerAgentArtifactExport.nativeWidth)
        XCTAssertGreaterThan(box.height, 600)

        let png = try LedgerAgentArtifactExport.png(fromPDF: pdf, scheme: .dark)
        let image = try XCTUnwrap(UIImage(data: png))
        XCTAssertEqual(image.size.width * image.scale, box.width * LedgerAgentArtifactExport.imageScale(for: box.size),
                       accuracy: 1)
    }

    func testVeryLongPagesAreDrawnSmallerToStayInMemory() {
        XCTAssertEqual(LedgerAgentArtifactExport.imageScale(for: CGSize(width: 390, height: 2_000)), 3)
        let long = CGSize(width: 390, height: 60_000)
        let scale = LedgerAgentArtifactExport.imageScale(for: long)
        XCTAssertLessThan(scale, 3)
        XCTAssertLessThanOrEqual(long.width * long.height * scale * scale, LedgerAgentArtifactExport.maximumPixels + 1)
    }

    func testFileNameKeepsTheTitleWithoutPathCharacters() {
        XCTAssertEqual(LedgerAgentArtifactExport.fileName(title: "2026 年度/收支看板", format: .pdf), "2026 年度-收支看板.pdf")
        XCTAssertEqual(LedgerAgentArtifactExport.fileName(title: " ../ ", format: .image), "Artifact.png")
        XCTAssertEqual(LedgerAgentArtifactExport.fileName(title: "应急金计算器", format: .image), "应急金计算器.png")
    }
}
#endif
