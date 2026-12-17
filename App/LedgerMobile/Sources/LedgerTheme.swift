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
            // 素白·夜: a warm charcoal rather than black, paper-white text at
            // about 14:1 rather than 18:1, and calmer income and expense hues.
            // Selection is a lighter grey step (`mark`), not a white capsule;
            // only a primary action is filled in paper (`fill`).
            return LedgerThemeTokens(page: 0x161615, sunken: 0x22211F, ink: 0xE6E3DC, secondary: 0xB4B0A8, meta: 0x8F8B83,
                                     rule: 0x2A2927, ruleStrong: 0x3A3935, edge: 0x77736C, income: 0x6CC496, expense: 0xEE8277,
                                     card: 0x22211F, well: 0x2D2C29, selected: 0x2D2C29,
                                     mark: 0x3A3936, onMark: 0xE6E3DC, fill: 0xDEDAD2, onFill: 0x161615,
                                     chart: LedgerChartTokens(accent: 0xCFCBC2, income: 0x6CC496, expense: 0xEE8277, muted: 0x4A4844, series: [0xCFCBC2, 0xEE8277, 0x6CC496, 0x7FA2E8, 0xD9A55A, 0x8F8B83]))
        }
        return LedgerThemeTokens(page: 0xFAFAFA, sunken: 0xF0F0F1, ink: 0x0B0B0C, secondary: 0x4A4A4F, meta: 0x6B6B71,
                                 rule: 0xE8E8EA, ruleStrong: 0xD4D4D8, edge: 0x8A8A90, income: 0x0E7A45, expense: 0xC62F35,
                                 card: 0xF0F0F1, well: 0xE5E5E7, selected: 0xE5E5E7,
                                 mark: 0x0B0B0C, onMark: 0xFAFAFA, fill: 0x0B0B0C, onFill: 0xFAFAFA,
                                 chart: LedgerChartTokens(accent: 0x0B0B0C, income: 0x14995A, expense: 0xE5484D, muted: 0x8A8A90, series: [0x0B0B0C, 0xE5484D, 0x14995A, 0x3D6FE0, 0xB07612, 0x6B6B71]))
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
            + "@media (prefers-color-scheme:dark){:root{\(variables(tokens(dark: true)))--blue:#7FA2E8;--orange:#D9A55A;--purple:#A88FD8;--teal:#62B9BC}}"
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
    /// A selected chip, segment or day: ink by day, a lighter grey step at
    /// night so selection never reads as a white block.
    var mark: UInt32
    /// Text and symbols on `mark`.
    var onMark: UInt32
    /// A primary action (one per screen), a switch that is on, a tick: ink by
    /// day, paper at night.
    var fill: UInt32
    /// Text and symbols on `fill`.
    var onFill: UInt32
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
        case .mark: mark
        case .onMark: onMark
        case .fill: fill
        case .onFill: onFill
        case .chartAccent: chart.accent
        case .chartIncome: chart.income
        case .chartExpense: chart.expense
        case .chartMuted: chart.muted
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
    /// The context marks beside a highlighted one (the months that are not
    /// selected): `edge` by day, a quieter step at night so only the
    /// selected bar draws the eye.
    var muted: UInt32
    /// Multi-series charts take these in order.
    var series: [UInt32]
}

/// Names a token without a key path, so a `@Sendable` colour provider can
/// carry it.
enum LedgerThemeToken: Sendable, Hashable {
    case page, sunken, ink, secondary, meta, rule, ruleStrong, edge, income, expense, card, well, selected, mark, onMark, fill, onFill
    case chartAccent, chartIncome, chartExpense, chartMuted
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
