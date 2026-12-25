import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerPricesMergeTests: XCTestCase {
    private func tree(_ files: [String: String]) throws -> [String: StorageTree.File] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return try StorageTree.read(root)
    }

    func testRatesUpdatedOnTwoDevicesDoNotConflict() throws {
        let header = LedgerPricesFile.header + "\n"
        let local = header + "2026-12-24 price HKD 0.9049 CNY\n", remote = header + "2026-12-24 price USD 7.0449 CNY\n"
        let merged = StorageTree.merge(base: [:], local: try tree(["prices/2026.bean": local]),
                                       remote: try tree(["prices/2026.bean": remote]))
        XCTAssertEqual(merged.conflicts, [])
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(merged.files["prices/2026.bean"]).url, encoding: .utf8),
                       header + "2026-12-24 price HKD 0.9049 CNY\n2026-12-24 price USD 7.0449 CNY\n")
    }

    func testAHandEditedPriceFileIsStillReviewed() throws {
        let merged = StorageTree.merge(base: [:], local: try tree(["prices/2026.bean": "; mine\n"]),
                                       remote: try tree(["prices/2026.bean": LedgerPricesFile.header + "\n"]))
        XCTAssertEqual(merged.conflicts, ["prices/2026.bean"])
    }
}
