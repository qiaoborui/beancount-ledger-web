import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerDocumentThumbnailStoreTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("thumbnails-" + UUID().uuidString)
    private let ledger = UUID()

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func file(_ path: String = "documents/2026-10-18.invoice.pdf", bytes: Int = 10,
                      modified: TimeInterval = 1.25) -> LedgerDocumentFileVersion {
        .init(path: path, bytes: bytes, modified: Date(timeIntervalSinceReferenceDate: modified))
    }

    private func key(_ file: LedgerDocumentFileVersion, ledger: UUID? = nil, width: Int = 60) -> LedgerDocumentThumbnailKey {
        .init(ledgerID: ledger ?? self.ledger, file: file, width: width, height: 75)
    }

    func testADrawingIsFoundOnTheNextLaunchOnlyForTheSameFile() async {
        let drawing = Data("drawing".utf8)
        await LedgerDocumentThumbnailStore(root: root).save(drawing, for: key(file()))

        let next = LedgerDocumentThumbnailStore(root: root)
        let same = await next.data(for: key(file()))
        XCTAssertEqual(same, drawing)
        for other in [key(file("documents/other.pdf")), key(file(bytes: 11)), key(file(modified: 1.5)),
                      key(file(), ledger: UUID()), key(file(), width: 120)] {
            let found = await next.data(for: other)
            XCTAssertNil(found, "\(other)")
        }
    }

    func testFileNamesAreNotKeptOnDisk() async throws {
        await LedgerDocumentThumbnailStore(root: root).save(Data([1]), for: key(file()))
        let names = try FileManager.default.subpathsOfDirectory(atPath: root.path)
        XCTAssertEqual(names.count, 2)
        XCTAssertFalse(names.contains { $0.contains("invoice") })
    }

    func testPruningDropsDeletedAndReplacedFilesOfOneLedger() async {
        let store = LedgerDocumentThumbnailStore(root: root), other = UUID()
        let kept = file(), replaced = file("documents/b.pdf"), deleted = file("documents/c.pdf")
        for key in [key(kept), key(kept, width: 120), key(replaced), key(deleted), key(deleted, ledger: other)] {
            await store.save(Data([1]), for: key)
        }
        await store.prune(ledgerID: ledger, keeping: [kept, file("documents/b.pdf", modified: 9)])

        for (key, isKept) in [(key(kept), true), (key(kept, width: 120), true), (key(replaced), false),
                              (key(deleted), false), (key(deleted, ledger: other), true)] {
            let found = await store.data(for: key)
            XCTAssertEqual(found != nil, isKept, "\(key)")
        }
    }

    func testRemovingALedgerTakesItsDrawings() async {
        let store = LedgerDocumentThumbnailStore(root: root), other = UUID()
        await store.save(Data([1]), for: key(file()))
        await store.save(Data([2]), for: key(file(), ledger: other))
        await store.remove(ledgerID: ledger)
        let removed = await store.data(for: key(file())), left = await store.data(for: key(file(), ledger: other))
        XCTAssertNil(removed)
        XCTAssertEqual(left, Data([2]))
    }

    func testTheOnesUnusedForLongestGoWhenThereAreTooMany() async throws {
        let store = LedgerDocumentThumbnailStore(root: root, maximumBytes: 25, savesPerTrim: 1)
        let old = key(file("a")), used = key(file("b")), new = key(file("c"))
        let drawing = Data(count: 10)
        await store.save(drawing, for: old)
        await store.save(drawing, for: used)
        for name in try FileManager.default.subpathsOfDirectory(atPath: root.path) where name.contains("/") {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)],
                                                  ofItemAtPath: root.appendingPathComponent(name).path)
        }
        _ = await store.data(for: used)
        await store.save(drawing, for: new)

        for (key, isKept) in [(old, false), (used, true), (new, true)] {
            let found = await store.data(for: key)
            XCTAssertEqual(found != nil, isKept, "\(key)")
        }
    }
}
