import XCTest
@testable import LedgerMobile

/// The 更多 page's arrangement: what 常用 holds, what is hidden, and how it is kept.
final class LedgerMoreLayoutTests: XCTestCase {
    private let everything = Set(LedgerMoreEntry.allCases)

    func testEmptyOrUnreadableStorageIsTheStandardLayout() {
        XCTAssertEqual(LedgerMoreLayout(storage: ""), .standard)
        XCTAssertEqual(LedgerMoreLayout(storage: "nonsense"), .standard)
        XCTAssertEqual(LedgerMoreLayout.standard.pinned, [.incomeExpense, .investments, .imports, .search])
    }

    func testStorageRoundTripsAndSkipsUnknownEntries() {
        var layout = LedgerMoreLayout.standard
        layout.pin(.query)
        layout.toggleHidden(.categories)
        XCTAssertEqual(LedgerMoreLayout(storage: layout.storage), layout)
        // An entry a later version dropped (货币, 周报, Linux) is skipped, an empty pin list kept.
        XCTAssertEqual(LedgerMoreLayout(storage: "query,currencies,reports|linuxTerminal,linuxFiles,categories"),
                       LedgerMoreLayout(pinned: [.query], hidden: [.categories]))
        XCTAssertEqual(LedgerMoreLayout(storage: "|").pinned, [])
    }

    func testPinnedEntriesLeaveTheirGroupAndFollowAvailability() {
        let layout = LedgerMoreLayout.standard
        XCTAssertEqual(layout.listed(.analysis, available: everything, includingHidden: false), [.budget, .cashFlow, .events])
        let noSearch = everything.subtracting([.search])
        XCTAssertEqual(layout.pinnedEntries(available: noSearch), [.incomeExpense, .investments, .imports])
    }

    func testHidingUnpinsAndPinningShowsAgain() {
        var layout = LedgerMoreLayout.standard
        layout.toggleHidden(.imports)
        XCTAssertFalse(layout.isPinned(.imports))
        XCTAssertEqual(layout.listed(.tools, available: everything, includingHidden: false), [.documents, .recurring, .search, .categories, .query].filter { !layout.isPinned($0) })
        XCTAssertTrue(layout.listed(.tools, available: everything, includingHidden: true).contains(.imports))
        layout.pin(.imports)
        XCTAssertFalse(layout.isHidden(.imports))
        XCTAssertEqual(layout.pinned.last, .imports)
    }

    func testMovingAndShiftingReorderPinnedEntries() {
        var layout = LedgerMoreLayout.standard
        layout.move(.search, to: .incomeExpense)
        XCTAssertEqual(layout.pinned, [.search, .incomeExpense, .investments, .imports])
        layout.move(.search, to: .imports)
        XCTAssertEqual(layout.pinned, [.incomeExpense, .investments, .imports, .search])
        layout.shift(.incomeExpense, by: 1)
        XCTAssertEqual(layout.pinned, [.investments, .incomeExpense, .imports, .search])
        layout.shift(.investments, by: -1)
        XCTAssertEqual(layout.pinned.first, .investments)
    }
}
