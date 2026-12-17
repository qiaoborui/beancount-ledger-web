import Foundation

/// 文字与界面大小: the app's own text size, over the system's Dynamic Type.
/// Each step is one of UIKit's content size categories, counted on its
/// ladder from extra small (0) to extra extra extra large (6); the
/// accessibility sizes stay the system's to choose.
///
/// A Mac runs the app in the iPad's idiom scaled to 77%, so the standard
/// size reads as about 13pt body text and 10pt captions there: a Mac starts
/// one step larger (较大). An iPad and a phone follow the system unless a
/// size is chosen.
enum LedgerTextSize: String, CaseIterable, Sendable {
    case smaller
    case standard
    case larger
    case largest

    static let defaultsKey = "ledgerTextSize"
    /// Stored for 跟随系统.
    static let systemValue = "system"

    /// The step's place on UIKit's content size ladder.
    var categoryIndex: Int {
        switch self {
        case .smaller: 2
        case .standard: 3
        case .larger: 4
        case .largest: 5
        }
    }

    /// The size used when none was chosen; nil follows the system.
    static func defaultSize(isMac: Bool) -> LedgerTextSize? {
        isMac ? .larger : nil
    }

    /// The size a stored value means. A Mac has no 跟随系统: its system size
    /// never changes, so it reads as the default there.
    static func resolve(stored: String?, isMac: Bool) -> LedgerTextSize? {
        guard let stored, stored != systemValue else { return defaultSize(isMac: isMac) }
        return LedgerTextSize(rawValue: stored) ?? defaultSize(isMac: isMac)
    }

    /// What to store for `size`.
    static func stored(_ size: LedgerTextSize?) -> String {
        size?.rawValue ?? systemValue
    }

    /// The step nearest to a place on UIKit's ladder; an accessibility size
    /// (7 and above) is nearest the largest step.
    static func nearest(categoryIndex: Int) -> LedgerTextSize {
        allCases.min { abs($0.categoryIndex - categoryIndex) < abs($1.categoryIndex - categoryIndex) } ?? .standard
    }

    /// `delta` steps from here, held at either end.
    func stepped(by delta: Int) -> LedgerTextSize {
        let cases = Self.allCases
        let index = cases.firstIndex(of: self) ?? 0
        return cases[min(max(index + delta, 0), cases.count - 1)]
    }

    /// ⌘+ / ⌘-: `delta` steps from the size chosen, or from the system's
    /// own size (at `systemCategoryIndex`) when following it.
    static func step(from current: LedgerTextSize?, systemCategoryIndex: Int, by delta: Int) -> LedgerTextSize {
        (current ?? nearest(categoryIndex: systemCategoryIndex)).stepped(by: delta)
    }

    var canGrow: Bool { self != Self.allCases.last }
    var canShrink: Bool { self != Self.allCases.first }
}
