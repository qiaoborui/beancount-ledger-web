import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerWideLayoutTests: XCTestCase {
    // MARK: Breakpoints

    func testPhoneNeverSplitsOrWidens() {
        // An iPhone in landscape can be wider than the breakpoints.
        XCTAssertFalse(LedgerWideLayout.splitsAccounts(width: 932, isPhone: true))
        XCTAssertEqual(LedgerWideLayout.columns(contentWidth: 1_000, isPhone: true), 1)
        XCTAssertFalse(LedgerWideLayout.usesColumns(contentWidth: 900, isPhone: true))
        XCTAssertFalse(LedgerWideLayout.accountDetailSideBySide(paneWidth: 1_000, isPhone: true))
    }

    func testAccountsSplitFromNineHundredPoints() {
        XCTAssertFalse(LedgerWideLayout.splitsAccounts(width: 0, isPhone: false))
        XCTAssertFalse(LedgerWideLayout.splitsAccounts(width: 899, isPhone: false))
        XCTAssertTrue(LedgerWideLayout.splitsAccounts(width: 900, isPhone: false))
    }

    func testAccountListWidthStaysWithinBounds() {
        XCTAssertEqual(LedgerWideLayout.accountListWidth(pageWidth: 900), 300)
        XCTAssertEqual(LedgerWideLayout.accountListWidth(pageWidth: 1_100), 330)
        XCTAssertEqual(LedgerWideLayout.accountListWidth(pageWidth: 2_000), 360)
    }

    func testReportColumnsNeedTheReadableColumn() {
        XCTAssertEqual(LedgerWideLayout.columns(contentWidth: nil, isPhone: false), 1)
        XCTAssertEqual(LedgerWideLayout.columns(contentWidth: 959, isPhone: false), 1)
        XCTAssertEqual(LedgerWideLayout.columns(contentWidth: 960, isPhone: false), 2)
    }

    func testColumnsRowsFromSevenHundredTwentyPoints() {
        XCTAssertFalse(LedgerWideLayout.usesColumns(contentWidth: nil, isPhone: false))
        XCTAssertFalse(LedgerWideLayout.usesColumns(contentWidth: 719, isPhone: false))
        XCTAssertTrue(LedgerWideLayout.usesColumns(contentWidth: 720, isPhone: false))
    }

    func testSearchColumnsFromNineHundredPoints() {
        XCTAssertFalse(LedgerWideLayout.usesSearchColumns(contentWidth: 1_000, isPhone: true))
        XCTAssertFalse(LedgerWideLayout.usesSearchColumns(contentWidth: nil, isPhone: false))
        XCTAssertFalse(LedgerWideLayout.usesSearchColumns(contentWidth: 899, isPhone: false))
        XCTAssertTrue(LedgerWideLayout.usesSearchColumns(contentWidth: 900, isPhone: false))
    }

    func testAccountDetailSideBySide() {
        XCTAssertFalse(LedgerWideLayout.accountDetailSideBySide(paneWidth: 819, isPhone: false))
        XCTAssertTrue(LedgerWideLayout.accountDetailSideBySide(paneWidth: 820, isPhone: false))
    }
}
