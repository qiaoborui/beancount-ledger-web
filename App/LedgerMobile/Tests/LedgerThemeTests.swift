import XCTest
@testable import LedgerMobile

final class LedgerThemeTests: XCTestCase {
    func testLightAndDarkTones() {
        let light = LedgerTheme.tokens(dark: false)
        XCTAssertEqual(light.page, 0xFAFAFA)
        XCTAssertEqual(light.sunken, 0xF0F0F1)
        XCTAssertEqual(light.ink, 0x0B0B0C)
        let dark = LedgerTheme.tokens(dark: true)
        XCTAssertEqual(dark.page, 0x0B0B0C)
        XCTAssertEqual(dark.sunken, 0x19191B)
        XCTAssertEqual(dark.ink, 0xF3F3F4)
    }

    /// Text and control boundaries stay legible on both grounds.
    func testTextAndControlContrast() {
        for dark in [false, true] {
            let t = LedgerTheme.tokens(dark: dark)
            for ground in [t.page, t.sunken] {
                let label = "dark=\(dark)"
                XCTAssertGreaterThanOrEqual(LedgerContrast.ratio(t.ink, ground), 7, label)
                XCTAssertGreaterThanOrEqual(LedgerContrast.ratio(t.secondary, ground), 7, label)
                XCTAssertGreaterThanOrEqual(LedgerContrast.ratio(t.meta, ground), 4.5, label)
                XCTAssertGreaterThanOrEqual(LedgerContrast.ratio(t.income, ground), 4.5, label)
                XCTAssertGreaterThanOrEqual(LedgerContrast.ratio(t.expense, ground), 4.5, label)
                XCTAssertGreaterThanOrEqual(LedgerContrast.ratio(t.edge, ground), 3, label)
            }
        }
    }

    /// Chart marks are graphics: 3:1 against both grounds, six distinct series.
    func testChartColoursAreVisibleAndDistinct() {
        for dark in [false, true] {
            let t = LedgerTheme.tokens(dark: dark)
            let label = "dark=\(dark)"
            for mark in [t.chart.accent, t.chart.income, t.chart.expense] {
                for ground in [t.page, t.sunken] {
                    XCTAssertGreaterThanOrEqual(LedgerContrast.ratio(mark, ground), 3, label)
                }
            }
            XCTAssertEqual(t.chart.series.count, 6, label)
            XCTAssertEqual(Set(t.chart.series).count, 6, label)
            XCTAssertEqual(t.value(.chartSeries(6)), t.chart.series[0], label)
            XCTAssertEqual(t.value(.chartSeries(-1)), t.chart.series[5], label)
        }
    }

    /// The artifact page carries both appearances so it follows the system.
    func testArtifactCSSFollowsTheSystemAppearance() {
        let css = LedgerTheme.css
        XCTAssertTrue(css.contains("--page:#FAFAFA;"))
        XCTAssertTrue(css.contains("--page:#0B0B0C;"))
        XCTAssertTrue(css.contains("color-scheme:light dark"))
        XCTAssertTrue(css.contains("@media (prefers-color-scheme:dark)"))
        XCTAssertTrue(LedgerAgentArtifactHTML.theme.contains(css))
        XCTAssertTrue(LedgerAgentArtifactHTML.theme.contains("html,body{margin:0;background:var(--page)"))
    }
}
