import XCTest
@testable import LedgerMobile

final class LedgerAppLayoutTests: XCTestCase {
    func testOnlyTheAppsMonthIncludeKeepsTheRootLayout() {
        XCTAssertFalse(LedgerAppLayout.isManaged(entryText: "option \"title\" \"T\"\ninclude \"transactions/2026/12.bean\"\n"))
        XCTAssertFalse(LedgerAppLayout.isManaged(entryText: "include \"transactions/2026/12.bean\"\r\n"))
        for entry in ["", "1970-01-01 open Assets:Cash CNY\n", "include \"transactions/2025.bean\"\n",
                      "; include \"transactions/2026/12.bean\"\n", "include \"beanpilot/index.bean\"\n"] {
            XCTAssertTrue(LedgerAppLayout.isManaged(entryText: entry), entry)
        }
        XCTAssertEqual(LedgerAppLayout.place("transactions/2026/documents/imports/a.csv", entryText: ""),
                       "beanpilot/transactions/2026/documents/imports/a.csv")
        XCTAssertEqual(LedgerAppLayout.place("transactions/2026/documents/imports/a.csv",
                                             entryText: "include \"transactions/2026/11.bean\""),
                       "transactions/2026/documents/imports/a.csv")
    }

    func testRelativeIncludePaths() {
        XCTAssertEqual(LedgerAppLayout.relative("beanpilot/index.bean", from: "main.bean"), "beanpilot/index.bean")
        XCTAssertEqual(LedgerAppLayout.relative("beanpilot/pasted.bean", from: "beanpilot/index.bean"), "pasted.bean")
        XCTAssertEqual(LedgerAppLayout.relative("beanpilot/index.bean", from: "ledger/main.bean"), "../beanpilot/index.bean")
    }

    func testIncludeCreatesTheIndexOnceAndLeavesTheEntryOtherwiseAlone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LedgerAppLayoutTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let entry = "option \"title\" \"Mine\"\ninclude \"books/2026.bean\""
        try Data(entry.utf8).write(to: root.appendingPathComponent("main.bean"))

        for _ in 0..<2 { try LedgerAppLayout.include("beanpilot/pasted.bean", root: root, entrypoint: "main.bean") }

        let main = try String(contentsOf: root.appendingPathComponent("main.bean"), encoding: .utf8)
        XCTAssertEqual(main, entry + "\ninclude \"beanpilot/index.bean\"\n")
        let index = try String(contentsOf: root.appendingPathComponent("beanpilot/index.bean"), encoding: .utf8)
        XCTAssertEqual(index.components(separatedBy: "include \"pasted.bean\"").count, 2)
        XCTAssertTrue(index.hasPrefix(";"))
    }
}
