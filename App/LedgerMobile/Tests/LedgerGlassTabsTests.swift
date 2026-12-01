import UIKit
import XCTest
@testable import LedgerMobile

// The iOS 26 glass tab bar's inputs. Its control rebuilds every icon whenever
// the items or the style it is handed differ from the last ones, so both must
// come out equal for the same tabs and width. Needs UIKit and the app target,
// so it stays out of the portable SwiftPM test target.
@MainActor
final class LedgerGlassTabsTests: XCTestCase {
    private static let five: [LedgerDestination] = [.agent, .overview, .transactions, .accounts, .settings]

    private func model(_ destinations: [LedgerDestination]) -> LedgerIconTabBarModel {
        LedgerIconTabBarModel(destinations: destinations, selection: destinations[1], select: { _ in })
    }

    func testStyleIsEqualForTheSameTabsAndWidth() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("The glass bar needs iOS 26.") }
        XCTAssertEqual(LedgerGlassTabs.style(count: 5, width: 393), LedgerGlassTabs.style(count: 5, width: 393))
    }

    func testFiveTabsNarrowToFitAndFourKeepTabsSpacing() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("The glass bar needs iOS 26.") }
        let five = LedgerGlassTabs.style(count: 5, width: 393)
        XCTAssertLessThan(five.spacing, 82)
        XCTAssertLessThanOrEqual(five.spacing * 5, 393 - 24, "the row keeps 12pt from each edge")
        XCTAssertLessThan(five.segment.width, five.spacing, "each segment leaves a gap to the next")

        let four = LedgerGlassTabs.style(count: 4, width: 393)
        XCTAssertEqual(four.spacing, 82)
        XCTAssertEqual(four.pillSize.width, 66)
    }

    func testItemsAreEqualForTheSameModel() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("The glass bar needs iOS 26.") }
        let bar = model(Self.five)
        let first = LedgerGlassTabs.items(bar)
        XCTAssertEqual(first, LedgerGlassTabs.items(bar))
        XCTAssertEqual(first.map(\.title), Self.five.map(\.barTitle))
    }
}
