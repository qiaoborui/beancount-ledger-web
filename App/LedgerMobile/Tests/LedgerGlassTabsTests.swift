import UIKit
import XCTest
@testable import LedgerMobile

// The tab bar's inputs. Its control rebuilds every icon whenever
// the items or the style it is handed differ from the last ones, so both must
// come out equal for the same tabs and width. Needs UIKit and the app target,
// so it stays out of the portable SwiftPM test target.
@MainActor
final class LedgerGlassTabsTests: XCTestCase {
    private static let five: [LedgerDestination] = [.agent, .overview, .transactions, .accounts, .settings]

    private func model(_ destinations: [LedgerDestination]) -> LedgerIconTabBarModel {
        LedgerIconTabBarModel(destinations: destinations, selection: destinations[1], select: { _ in })
    }

    func testStyleIsEqualForTheSameTabsAndWidth() {
        XCTAssertEqual(LedgerGlassTabs.style(count: 5, width: 393), LedgerGlassTabs.style(count: 5, width: 393))
    }

    func testMenuDimIsLighterThanTabs() {
        XCTAssertEqual(LedgerGlassTabs.style(count: 5, width: 393).menuDim, 0.1)
    }

    func testBarGroundIsOpaqueInLightAndDark() throws {
        let color = try XCTUnwrap(LedgerGlassTabs.style(count: 5, width: 393).barColor)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            XCTAssertEqual(resolved.cgColor.alpha, 1, "the bar's ground is opaque in \(style)")
        }
    }

    func testFiveTabsNarrowToFitAndFourKeepTabsSpacing() {
        let five = LedgerGlassTabs.style(count: 5, width: 393)
        XCTAssertLessThan(five.spacing, 82)
        XCTAssertLessThanOrEqual(five.spacing * 5, 393 - 24, "the row keeps 12pt from each edge")
        XCTAssertLessThan(five.segment.width, five.spacing, "each segment leaves a gap to the next")

        let four = LedgerGlassTabs.style(count: 4, width: 393)
        XCTAssertEqual(four.spacing, 82)
        XCTAssertEqual(four.pillSize.width, 66)
    }

    func testItemsAreEqualForTheSameModel() {
        let bar = model(Self.five)
        let first = LedgerGlassTabs.items(bar)
        XCTAssertEqual(first, LedgerGlassTabs.items(bar))
        XCTAssertEqual(first.map(\.title), Self.five.map(\.barTitle))
    }

    func testEachTabOffersItsOwnActionAboveRecordAndSearch() {
        let bar = model(Self.five)
        let global: [LedgerTabMenuItem] = [.link(.record), .link(.search)]
        XCTAssertEqual(bar.menu(.agent), [[.newConversation], global])
        XCTAssertEqual(bar.menu(.overview), [[.report], global])
        XCTAssertEqual(bar.menu(.transactions), [[.link(.imports)], global])
        XCTAssertEqual(bar.menu(.accounts), [global])
    }

    func testTransactionsLeavesImportToItsOwnTab() {
        let bar = model([.agent, .transactions, .imports, .settings])
        XCTAssertEqual(bar.menu(.transactions), [[.link(.record), .link(.search)]])
    }

    func testMoreListsThePagesNotInTheBar() {
        let groups = model(Self.five).menu(.settings)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first, [.link(.incomeExpense), .link(.investments), .link(.query), .link(.imports)])
    }

    func testEveryMenuRowOpensAParsedLinkOrStartsAConversation() throws {
        let bar = model(Self.five)
        for destination in Self.five {
            for item in bar.menu(destination).flatMap({ $0 }) {
                if let url = item.url {
                    XCTAssertNotNil(LedgerExternalRoute.parse(url), url.absoluteString)
                } else {
                    XCTAssertEqual(item, .newConversation)
                }
            }
        }
    }
}
