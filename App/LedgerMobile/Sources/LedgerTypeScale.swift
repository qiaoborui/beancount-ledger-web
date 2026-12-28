import CoreGraphics

/// The app's one type scale: five sizes, one for an amount being typed, and
/// three for Pilot's drawer.
/// Weights are regular, medium and semibold. Page text takes its size from
/// here, never from a number of its own (SwiftLint's `type_scale` rule).
///
/// - `entry` (semibold): the amount being typed on 记一笔, and nothing else.
/// - `hero` (medium): the one figure a page is about.
/// - `title` (semibold): a tab's own title, a greeting; medium for a figure.
/// - `body`: semibold for a section's, card's or pushed page's title, medium
///   for a row's title, an amount or a button, regular for everything read.
/// - `note` (regular, quiet): subtitles, dates, group labels, explanations.
/// - `tiny` (regular): chart axes and badges only.
/// - `drawerTitle`, `drawerRow`, `drawerNote`: the iPhone's Pilot drawer, a list
///   of names to pick from with no figures beside them, set at the system's
///   own list sizes rather than the ledger's denser ones.
enum LedgerType {
    static let entry: CGFloat = 46
    static let hero: CGFloat = 28
    static let title: CGFloat = 18
    static let body: CGFloat = 14
    static let note: CGFloat = 11
    static let tiny: CGFloat = 10

    static let drawerTitle: CGFloat = 22
    static let drawerRow: CGFloat = 17
    static let drawerNote: CGFloat = 13
}

/// The app's spacing steps.
enum LedgerSpace {
    /// A title and its subtitle.
    static let tight: CGFloat = 4
    /// Controls of one group, neighbouring cards.
    static let small: CGFloat = 8
    /// A symbol and its text, a section's title and its content.
    static let medium: CGFloat = 12
    /// Inside a card, between paragraphs.
    static let card: CGFloat = 16
    /// A page's side margins.
    static let page: CGFloat = 20
    /// Between two sections.
    static let section: CGFloat = 32
}
