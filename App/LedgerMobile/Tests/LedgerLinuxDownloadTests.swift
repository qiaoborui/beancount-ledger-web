import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerLinuxDownloadTests: XCTestCase {
    func testRootFilesystemComesFromAlpineOverHTTPSWithAPinnedDigest() {
        XCTAssertEqual(LedgerLinuxMachine.rootfsURL.scheme, "https")
        XCTAssertEqual(LedgerLinuxMachine.rootfsURL.host, "dl-cdn.alpinelinux.org")
        XCTAssertEqual(LedgerLinuxMachine.rootfsSHA256.count, 64)
    }

    func testAFileThatIsNotThePinnedReleaseIsRefused() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rootfs-\(UUID().uuidString).tar.gz")
        try Data("not alpine".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try LedgerLinuxMachine.verify(archiveAt: file))
    }

    func testTheBuildScriptPinsTheSameRelease() throws {
        // scripts/build-linux-ios.sh and the App must agree on the release.
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../scripts/build-linux-ios.sh").standardizedFileURL
        guard let text = try? String(contentsOf: script, encoding: .utf8) else {
            throw XCTSkip("the repository is not readable from this test host")
        }
        XCTAssertTrue(text.contains(LedgerLinuxMachine.rootfsSHA256))
        XCTAssertTrue(text.contains("ALPINE_VERSION=3.22.8"))
        XCTAssertTrue(LedgerLinuxMachine.rootfsURL.lastPathComponent.contains("3.22.8"))
    }
}
