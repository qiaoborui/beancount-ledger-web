import XCTest
@testable import LedgerMobile

final class LedgerThemeTests: XCTestCase {
    func testLightAndDarkTones() {
        let light = LedgerTheme.tokens(dark: false)
        XCTAssertEqual(light.page, 0xFAFAFA)
        XCTAssertEqual(light.sunken, 0xF0F0F1)
        XCTAssertEqual(light.ink, 0x0B0B0C)
        let dark = LedgerTheme.tokens(dark: true)
        XCTAssertEqual(dark.page, 0x161615)
        XCTAssertEqual(dark.sunken, 0x22211F)
        XCTAssertEqual(dark.ink, 0xE6E3DC)
    }

    /// 素白·夜 keeps night text below glare: legible, but well short of the
    /// 17:1 of white on black.
    func testDarkTextIsNotGlaring() {
        let dark = LedgerTheme.tokens(dark: true)
        XCTAssertLessThan(LedgerContrast.ratio(dark.ink, dark.page), 15)
        XCTAssertGreaterThan(LedgerContrast.ratio(dark.ink, dark.page), 12)
    }

    /// By day selection and primary actions are both ink. At night a selection
    /// is a grey step that still stands off its ground, and only a primary
    /// action is filled in paper.
    func testSelectionAndPrimaryFills() {
        let light = LedgerTheme.tokens(dark: false)
        XCTAssertEqual(light.mark, light.ink)
        XCTAssertEqual(light.fill, light.ink)
        XCTAssertEqual(light.onMark, light.page)
        XCTAssertEqual(light.onFill, light.page)
        for dark in [false, true] {
            let t = LedgerTheme.tokens(dark: dark)
            let label = "dark=\(dark)"
            XCTAssertGreaterThanOrEqual(LedgerContrast.ratio(t.onMark, t.mark), 7, label)
            XCTAssertGreaterThanOrEqual(LedgerContrast.ratio(t.onFill, t.fill), 7, label)
            XCTAssertGreaterThanOrEqual(LedgerContrast.ratio(t.mark, t.sunken), 1.3, label)
        }
        let dark = LedgerTheme.tokens(dark: true)
        XCTAssertLessThan(LedgerContrast.ratio(dark.mark, dark.page), 2, "a night selection is not a white block")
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
        XCTAssertTrue(css.contains("--page:#161615;"))
        XCTAssertTrue(css.contains("color-scheme:light dark"))
        XCTAssertTrue(css.contains("@media (prefers-color-scheme:dark)"))
        XCTAssertTrue(LedgerAgentArtifactHTML.theme.contains(css))
        XCTAssertTrue(LedgerAgentArtifactHTML.theme.contains("html,body{margin:0;background:var(--page)"))
    }
}
