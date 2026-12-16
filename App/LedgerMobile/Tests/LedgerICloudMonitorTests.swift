import Foundation
import XCTest
@testable import LedgerMobile

/// The iCloud monitor reports a file when its content changes, not when
/// iCloud only moves it along an upload.
final class LedgerICloudMonitorTests: XCTestCase {
    typealias Signature = LedgerICloudMonitor.Signature

    func testOnlyContentChangesAreReported() {
        var known: [String: Signature] = [:]
        let path = "/Assistant/ledgers/a/files/c.json"
        let written = Signature(modified: Date(timeIntervalSince1970: 100), downloading: "current", size: 10)

        // Seen for the first time, it counts.
        XCTAssertEqual(LedgerICloudMonitor.changed([(path, written)], known: &known), [path])
        // Its upload going on and finishing reports the same signature.
        XCTAssertEqual(LedgerICloudMonitor.changed([(path, written), (path, written)], known: &known), [])

        // Another device's version: newer content, still downloading, then here.
        let remote = Signature(modified: Date(timeIntervalSince1970: 200), downloading: "notDownloaded", size: 12)
        XCTAssertEqual(LedgerICloudMonitor.changed([(path, remote)], known: &known), [path])
        var downloaded = remote
        downloaded.downloading = "current"
        XCTAssertEqual(LedgerICloudMonitor.changed([(path, downloaded)], known: &known), [path])

        // Other files are told apart.
        let other = "/Assistant/ledgers/a/files/d.json"
        XCTAssertEqual(LedgerICloudMonitor.changed([(path, downloaded), (other, written)], known: &known), [other])
    }
}
