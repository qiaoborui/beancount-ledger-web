import Foundation

/// The surface and text tones every page is drawn in, as one light and one
/// dark set. There is no colour scheme to pick: the app follows the system
/// appearance. Income and expense text keeps its hues; chart marks take
/// `chart`.
///
/// This file is portable (no UIKit) so the package tests can check the tones'
/// contrast. `BalancedPalette` turns the tokens into colours.
enum LedgerTheme {
    /// 素白: a near-white canvas with grey wells, monochrome ink, green only
    /// for income.
    static func tokens(dark: Bool) -> LedgerThemeTokens {
        if dark {
            return LedgerThemeTokens(page: 0x0B0B0C, sunken: 0x19191B, ink: 0xF3F3F4, secondary: 0xC2C2C8, meta: 0x8E8E95,
                                     rule: 0x1F1F21, ruleStrong: 0x34343A, edge: 0x707077, income: 0x34D27B, expense: 0xFF6369,
                                     card: 0x19191B, well: 0x262628, selected: 0x252527,
                                     chart: LedgerChartTokens(accent: 0xF3F3F4, income: 0x34D27B, expense: 0xFF6369, series: [0xF3F3F4, 0xFF6369, 0x34D27B, 0x6E9BFF, 0xE3A33B, 0x9A9AA1]))
        }
        return LedgerThemeTokens(page: 0xFAFAFA, sunken: 0xF0F0F1, ink: 0x0B0B0C, secondary: 0x4A4A4F, meta: 0x6B6B71,
                                 rule: 0xE8E8EA, ruleStrong: 0xD4D4D8, edge: 0x8A8A90, income: 0x0E7A45, expense: 0xC62F35,
                                 card: 0xF0F0F1, well: 0xE5E5E7, selected: 0xE5E5E7,
                                 chart: LedgerChartTokens(accent: 0x0B0B0C, income: 0x14995A, expense: 0xE5484D, series: [0x0B0B0C, 0xE5484D, 0x14995A, 0x3D6FE0, 0xB07612, 0x6B6B71]))
    }

    /// The tones as CSS variables, light and dark, for HTML the app renders
    /// (agent artifacts), so a page matches the ground it sits on.
    static var css: String {
        func variables(_ t: LedgerThemeTokens) -> String {
            "--page:\(t.css(\.page));--sunken:\(t.css(\.sunken));--ink:\(t.css(\.ink));--secondary:\(t.css(\.secondary));"
                + "--meta:\(t.css(\.meta));--rule:\(t.css(\.rule));--rule-strong:\(t.css(\.ruleStrong));"
                + "--income:\(t.css(\.income));--expense:\(t.css(\.expense));"
        }
        return ":root{\(variables(tokens(dark: false)))--blue:#0A64D6;--orange:#C46A12;--purple:#7445B5;--teal:#147D86;color-scheme:light dark}\n"
            + "@media (prefers-color-scheme:dark){:root{\(variables(tokens(dark: true)))--blue:#5AA2FF;--orange:#F0A04B;--purple:#B48CF0;--teal:#4CC3C9}}"
    }
}

/// The app's tones for one appearance, as 0xRRGGBB.
struct LedgerThemeTokens: Equatable, Sendable {
    var page: UInt32
    var sunken: UInt32
    var ink: UInt32
    var secondary: UInt32
    var meta: UInt32
    /// Decorative hairlines.
    var rule: UInt32
    var ruleStrong: UInt32
    /// Control boundaries; must clear 3:1 against `page` and `sunken`.
    var edge: UInt32
    var income: UInt32
    var expense: UInt32
    /// Raised cards on the page (account groups).
    var card: UInt32
    /// An icon well inside a card.
    var well: UInt32
    /// A selected row on the sunken ground (the history drawer).
    var selected: UInt32
    /// Data marks in charts.
    var chart: LedgerChartTokens

    func value(_ token: LedgerThemeToken) -> UInt32 {
        switch token {
        case .page: page
        case .sunken: sunken
        case .ink: ink
        case .secondary: secondary
        case .meta: meta
        case .rule: rule
        case .ruleStrong: ruleStrong
        case .edge: edge
        case .income: income
        case .expense: expense
        case .card: card
        case .well: well
        case .selected: selected
        case .chartAccent: chart.accent
        case .chartIncome: chart.income
        case .chartExpense: chart.expense
        case let .chartSeries(index): chart.series[((index % chart.series.count) + chart.series.count) % chart.series.count]
        }
    }

    fileprivate func css(_ keyPath: KeyPath<LedgerThemeTokens, UInt32>) -> String {
        let hex = String(self[keyPath: keyPath], radix: 16, uppercase: true)
        return "#" + String(repeating: "0", count: max(0, 6 - hex.count)) + hex
    }
}

/// Chart colours. They only need to clear 3:1 against the ground as graphics,
/// so they can be brighter than the text tones.
struct LedgerChartTokens: Equatable, Sendable {
    /// The single-series mark: a balance line, a bar, the 留存 slab.
    var accent: UInt32
    var income: UInt32
    var expense: UInt32
    /// Multi-series charts take these in order.
    var series: [UInt32]
}

/// Names a token without a key path, so a `@Sendable` colour provider can
/// carry it.
enum LedgerThemeToken: Sendable, Hashable {
    case page, sunken, ink, secondary, meta, rule, ruleStrong, edge, income, expense, card, well, selected
    case chartAccent, chartIncome, chartExpense
    case chartSeries(Int)
}

/// WCAG relative-luminance contrast between two 0xRRGGBB colours.
enum LedgerContrast {
    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private static func luminance(_ hex: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let c = Double((hex >> shift) & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}
