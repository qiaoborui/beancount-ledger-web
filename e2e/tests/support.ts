// Shared by the tests: what App/LedgerMobile/UITests/UITestTabBar.swift does
// for the XCUITest suite.
import type { Locator, Screen } from 'e2e';

export const BUNDLE = 'com.qiaoborui.ledger';

/** The launch arguments of e2e.config.ts with another text size. */
export const launchArguments = (contentSize: string) => ['--safe-preview', '-AppleLanguages', '(zh-Hans)',
  '-AppleLocale', 'zh_CN', '-UIPreferredContentSizeCategoryName', contentSize];

/**
 * A tab of the compact tab bar by its name: the system bar's tab on a server
 * ledger, the icon bar's `ledger-tab-<name>` button on a local one.
 */
export const tabLocator = (screen: Screen, name: string): Locator =>
  screen.getByRole('tab', name).or(screen.getByTestId(`ledger-tab-${name}`));

/**
 * Taps a tab. On iOS 26 the system bar minimizes while content scrolls,
 * leaving only the selected tab, reported as collapsed; tapping that expands
 * the bar first.
 */
export async function tapTab(screen: Screen, name: string) {
  const target = tabLocator(screen, name);
  if (!(await target.isVisible())) {
    const selected = screen.getByRole('tab', { selected: true });
    if (await selected.isVisible()) await selected.tap();
  }
  await target.tap();
}

/** Swipes until `locator` is on screen, at most `tries` times. */
export async function swipeUntilVisible(screen: Screen, locator: Locator, direction: 'up' | 'down', tries = 4) {
  for (let i = 0; i < tries && !(await locator.isVisible()); i++) await screen.swipe({ direction });
}
