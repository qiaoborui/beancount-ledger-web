import Foundation
import XCTest
@testable import LedgerMobile

final class AcknowledgementsTests: XCTestCase {
    /// CRATES.md is scripts/collect-rust-runtime-licenses.py's table; each row
    /// names the `<name>-<version>` folder that holds that crate's licences.
    func testRuntimeCratesComeFromTheIndexWithTheirLicenceFiles() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Acknowledgements-" + UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let serde = folder.appendingPathComponent("serde-1.0.0", isDirectory: true)
        try FileManager.default.createDirectory(at: serde, withIntermediateDirectories: true)
        try Data("MIT".utf8).write(to: serde.appendingPathComponent("LICENSE-MIT"))
        try Data("Apache".utf8).write(to: serde.appendingPathComponent("LICENSE-APACHE"))
        let index = """
        # Crates linked into the embedded Beancount runtime

        | Crate | Version | Licence | Source |
        |---|---|---|---|
        | serde | 1.0.0 | MIT OR Apache-2.0 | https://github.com/serde-rs/serde |
        | rustledger-core | 0.25.0 | GPL-3.0-only |  |
        """

        let crates = RuntimeCrate.parse(index: index, folder: folder)

        XCTAssertEqual(crates.map(\.id), ["serde-1.0.0", "rustledger-core-0.25.0"])
        XCTAssertEqual(crates[0].license, "MIT OR Apache-2.0")
        XCTAssertEqual(crates[0].files.map(\.lastPathComponent), ["LICENSE-APACHE", "LICENSE-MIT"])
        // A row whose folder is missing still lists the crate, with no files.
        XCTAssertEqual(crates[1].files, [])
    }
}
