import Foundation
import XCTest
@testable import LedgerMobile

final class LedgerTextSizeTests: XCTestCase {
    func testStepsAreConsecutiveCategoriesAroundTheSystemDefault() {
        XCTAssertEqual(LedgerTextSize.allCases.map(\.categoryIndex), [2, 3, 4, 5])
        // UIKit's default (large) is the standard step.
        XCTAssertEqual(LedgerTextSize.standard.categoryIndex, 3)
    }

    func testMacDefaultsOneStepLargerAndOthersFollowTheSystem() {
        XCTAssertEqual(LedgerTextSize.defaultSize(isMac: true), .larger)
        XCTAssertNil(LedgerTextSize.defaultSize(isMac: false))
        XCTAssertEqual(LedgerTextSize.resolve(stored: nil, isMac: true), .larger)
        XCTAssertNil(LedgerTextSize.resolve(stored: nil, isMac: false))
    }

    func testResolvesStoredValues() {
        XCTAssertEqual(LedgerTextSize.resolve(stored: "smaller", isMac: false), .smaller)
        XCTAssertEqual(LedgerTextSize.resolve(stored: "largest", isMac: true), .largest)
        XCTAssertNil(LedgerTextSize.resolve(stored: "system", isMac: false))
        // A Mac has no 跟随系统.
        XCTAssertEqual(LedgerTextSize.resolve(stored: "system", isMac: true), .larger)
        // Something unknown (a later version's step) falls back to the default.
        XCTAssertEqual(LedgerTextSize.resolve(stored: "huge", isMac: true), .larger)
        XCTAssertNil(LedgerTextSize.resolve(stored: "huge", isMac: false))
    }

    func testStoredRoundTrips() {
        for size in LedgerTextSize.allCases {
            XCTAssertEqual(LedgerTextSize.resolve(stored: LedgerTextSize.stored(size), isMac: false), size)
        }
        XCTAssertEqual(LedgerTextSize.stored(nil), "system")
    }

    func testSteppingHoldsAtTheEnds() {
        XCTAssertEqual(LedgerTextSize.standard.stepped(by: 1), .larger)
        XCTAssertEqual(LedgerTextSize.larger.stepped(by: -2), .smaller)
        XCTAssertEqual(LedgerTextSize.largest.stepped(by: 1), .largest)
        XCTAssertEqual(LedgerTextSize.smaller.stepped(by: -3), .smaller)
        XCTAssertFalse(LedgerTextSize.largest.canGrow)
        XCTAssertFalse(LedgerTextSize.smaller.canShrink)
        XCTAssertTrue(LedgerTextSize.standard.canGrow && LedgerTextSize.standard.canShrink)
    }

    func testNearestStepToTheSystemSize() {
        XCTAssertEqual(LedgerTextSize.nearest(categoryIndex: 0), .smaller)
        XCTAssertEqual(LedgerTextSize.nearest(categoryIndex: 3), .standard)
        XCTAssertEqual(LedgerTextSize.nearest(categoryIndex: 6), .largest)
        // An accessibility size.
        XCTAssertEqual(LedgerTextSize.nearest(categoryIndex: 9), .largest)
    }

    func testCommandStepsFromTheChosenOrTheSystemSize() {
        XCTAssertEqual(LedgerTextSize.step(from: .standard, systemCategoryIndex: 6, by: 1), .larger)
        // Following the system at extra large: ⌘+ goes one past it.
        XCTAssertEqual(LedgerTextSize.step(from: nil, systemCategoryIndex: 4, by: 1), .largest)
        XCTAssertEqual(LedgerTextSize.step(from: nil, systemCategoryIndex: 1, by: -1), .smaller)
    }
}
