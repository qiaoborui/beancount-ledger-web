import XCTest

extension XCUIApplication {
    /// A tab of the compact tab bar by its name.
    ///
    /// A local ledger draws its own icon bar (`LedgerIconTabs`), whose
    /// buttons are named `ledger-tab-<name>`; a remote ledger keeps the system
    /// tab bar. On iOS 26 that bar minimizes while content scrolls
    /// (`tabBarMinimizeBehavior(.onScrollDown)`), leaving only the selected
    /// tab, reported as collapsed; it is tapped to expand the bar first.
    func compactTab(_ label: String, timeout: TimeInterval = 5) -> XCUIElement {
        let icon = buttons["ledger-tab-\(label)"]
        let tab = tabBars.buttons[label]
        if icon.exists { return icon }
        if tab.exists { return tab }
        let collapsed = tabBars.buttons
            .matching(NSPredicate(format: "value IN %@", ["已折叠", "Collapsed"]))
            .firstMatch
        if collapsed.exists { collapsed.tap() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if icon.exists { return icon }
            if tab.exists { return tab }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return tabBars.firstMatch.exists ? tab : icon
    }

    /// Swipes up until `element` is hittable and clear of the bottom tab bar.
    ///
    /// The local ledger's bar sits over the page, and a row half under it
    /// still reports hittable, but a tap at its centre lands on the bar and
    /// does nothing; so the whole element must be above the bar's buttons.
    func scrollClearOfTabBar(_ element: XCUIElement, attempts: Int = 5) {
        func clear() -> Bool {
            guard element.isHittable else { return false }
            let icon = buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'ledger-tab-' AND NOT identifier BEGINSWITH 'ledger-tab-menu-'")).firstMatch
            let bar = icon.exists ? icon : tabBars.firstMatch
            return !bar.exists || element.frame.maxY <= bar.frame.minY
        }
        for _ in 0..<attempts where !clear() { swipeUp() }
    }

    /// The bottom bar of either kind, for checks that it is (not) on screen.
    var compactTabBarExists: Bool {
        tabBars.firstMatch.exists || otherElements["ledger-icon-tab-bar"].exists
            || buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'ledger-tab-'")).firstMatch.exists
    }
}
