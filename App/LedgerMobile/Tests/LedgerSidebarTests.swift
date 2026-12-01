import UIKit
import XCTest
@testable import LedgerMobile

// The iPad sidebar's icons follow the tab bar's: a selected row shows the
// symbol's filled variant when there is one. Needs UIKit's symbol catalogue
// and the app target, so it stays out of the portable SwiftPM test target.
@MainActor
final class LedgerSidebarTests: XCTestCase {
    func testSelectedRowUsesTheFilledSymbolWhenThereIsOne() {
        XCTAssertEqual(LedgerSidebar.symbol("house", filled: true), "house.fill")
        XCTAssertEqual(LedgerSidebar.symbol("house", filled: false), "house")
    }

    func testSymbolWithoutAFilledVariantStaysAsItIs() {
        XCTAssertEqual(LedgerSidebar.symbol("ellipsis", filled: true), "ellipsis")
    }
}
