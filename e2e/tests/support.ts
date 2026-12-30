// Shared by the tests: what App/LedgerMobile/UITests/UITestTabBar.swift does
// for the XCUITest suite.
import { expect } from 'e2e';
import type { Locator, Screen } from 'e2e';

export const BUNDLE = 'com.qiaoborui.ledger';

/** The launch arguments of e2e.config.ts with another text size. */
export const launchArguments = (contentSize: string) => ['--safe-preview', '-AppleLanguages', '(zh-Hans)',
  '-AppleLocale', 'zh_CN', '-UIPreferredContentSizeCategoryName', contentSize];

/**
 * A tab of the compact tab bar by its name: the system bar's tab on a server
 * ledger, the icon bar's `ledger-tab-<name>` button on a local one. The search
 * page's scope bar has tabs of the same names (流水, 账户) above the tab bar,
 * so the last match is the bar's.
 */
export const tabLocator = (screen: Screen, name: string): Locator =>
  screen.getByRole('tab', name).or(screen.getByTestId(`ledger-tab-${name}`)).last();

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
export async function swipeUntilVisible(screen: Screen, locator: Locator, direction: 'up' | 'down', tries = 4,
  x: `${number}%` = '90%') {
  // A long drag: a direction-only swipe is too short to move some lists. It
  // runs near the right edge by default because one that starts on a chart is
  // taken by the chart; a list with reorder handles there passes another `x`.
  const [from, to] = (direction === 'up' ? ['75%', '30%'] : ['30%', '75%']) as `${number}%`[];
  for (let i = 0; i < tries && !(await locator.isVisible()); i++) {
    await screen.swipe({ from: { x, y: from }, to: { x, y: to }, duration: 250 });
  }
}

/**
 * One date header, level with the sync button, at least 44pt tall: what the
 * XCUITest classes check as `assertHeader`.
 */
export async function assertDateHeader(screen: Screen) {
  const date = screen.getByTestId('navigation-time-range');
  // The page below keeps its own sync button until the push has ended.
  const sync = screen.getByTestId('ledger-sync-status');
  await expect(sync).toHaveCount(1);
  await expect(date).toHaveCount(1);
  const d = (await date.boundingBox())!;
  const s = (await sync.boundingBox())!;
  expect(Math.abs(d.y + d.height / 2 - (s.y + s.height / 2))).toBeLessThanOrEqual(2);
  expect(d.height).toBeGreaterThanOrEqual(44);
}

/**
 * Taps a popover menu item near its lower edge: iOS 26 draws the popover's
 * pointer over the first item's upper half and swallows a tap at its centre.
 */
export async function tapMenuItem(item: Locator) {
  await expect(item).toBeVisible();
  const box = (await item.boundingBox())!;
  await item.tap({ position: { x: box.width / 2, y: box.height * 0.85 } });
}

/**
 * The status bar and a page's navigation bar at the top of the screen, in
 * points; about the same on every iPhone with a Dynamic Island.
 */
const TOP_BARS = 100;

/**
 * The locator's frame once a swipe's momentum has stopped moving it: read
 * while the list still glides, a row can pass under a bar after the check.
 */
async function settledBox(locator: Locator) {
  let box = (await locator.boundingBox())!;
  for (let i = 0; i < 10; i++) {
    await new Promise((resolve) => setTimeout(resolve, 150));
    const next = await locator.boundingBox();
    if (!next) return box;
    if (Math.abs(next.y - box.y) < 1) return next;
    box = next;
  }
  return box;
}

/**
 * Swipes until `locator` is on screen, wholly above the bottom tab bar and
 * below the status bar: a row half under either is visible, but a tap at its
 * centre lands on the bar, and one on the status bar scrolls the page back to
 * the top. At the largest text sizes rows are tall enough for a swipe to
 * carry one past the bottom bar and under the top.
 */
export async function scrollClearOfTabBar(screen: Screen, locator: Locator, tries = 5) {
  const bar = tabBar(screen);
  for (let i = 0; i <= tries; i++) {
    let down = false;
    if (await locator.isVisible()) {
      const box = await settledBox(locator);
      const barBox = (await bar.isVisible()) ? await bar.boundingBox() : null;
      down = box.y < TOP_BARS;
      if (!down && (!barBox || box.y + box.height <= barBox.y)) return;
    }
    if (i < tries) {
      const [from, to] = (down ? ['40%', '60%'] : ['70%', '40%']) as `${number}%`[];
      await screen.swipe({ from: { x: '90%', y: from }, to: { x: '90%', y: to }, duration: 250 });
    }
  }
}

/** Taps a sheet's button and waits for the sheet's title to go, tapping again if the first tap was lost. */
export async function dismissSheet(screen: Screen, button: string, title: string) {
  for (let i = 0; i < 3; i++) {
    await screen.getByRole('button', button).first().tap();
    try {
      await expect(screen.getByText(title)).toBeHidden({ timeout: 2_000 });
      return;
    } catch {}
  }
  await expect(screen.getByText(title)).toBeHidden();
}

/**
 * The bottom bar of either kind: the system tab bar, or the local ledger's
 * icon bar, whose container is not in e2e's tree, so one of its buttons
 * (`ledger-tab-<name>`, not a `ledger-tab-menu-` row) stands for its top edge.
 */
export const tabBar = (screen: Screen): Locator =>
  screen.getByRole('tablist').or(screen.getByTestId(/^ledger-tab-(?!menu-)/)).first();

/** A page's back control: the system back button (with or without its ID) or the app's own header button. */
export const backButton = (screen: Screen): Locator =>
  screen.getByTestId('BackButton').or(screen.getByRole('button', '返回上一页'))
    .or(screen.getByRole('button', '返回')).first();

/** The simulator's "在“BeanPilot”中打开？" alert, asked for a link the app did not open itself. */
const openInAlert = (screen: Screen) => screen.getByRole('alert', /在“BeanPilot”中打开/);

/**
 * Opens a `ledger://` link in the running app and waits for `landed`, the
 * page the link leads to. The simulator may ask "在“BeanPilot”中打开？" first,
 * seconds after the link on a busy machine; it is answered whenever it shows.
 * An alert left up survives relaunching the app and blocks every later test.
 */
export async function openAppLink(device: { openLink(url: string): Promise<void> }, screen: Screen, url: string,
  landed: Locator, timeout = 20_000) {
  await device.openLink(url);
  const open = openInAlert(screen).getByRole('button', '打开');
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    if (await open.isVisible()) await open.tap();
    else if (await landed.isVisible()) return;
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  await expect(landed).toBeVisible();
}

/**
 * Cancels an "在“BeanPilot”中打开？" alert an earlier test left up: it outlives
 * the app's relaunch. Every test file runs it before each test. With no
 * session yet (the run's first launch) or no app running (an earlier test's
 * app quit) there is nothing to read; the test's own launch follows, so pass
 * rather than fail every later test for an earlier one's crash.
 */
export async function dismissOpenInAlert(screen: Screen) {
  const alert = openInAlert(screen);
  const shown = () => alert.isVisible().catch((error: unknown) => {
    if (/No active session|is not running/.test(String(error))) return false;
    throw error;
  });
  for (let i = 0; i < 3 && (await shown()); i++) {
    await alert.getByRole('button', '取消').tap();
    await expect(alert).toHaveCount(0, { timeout: 3_000 }).catch(() => undefined);
  }
}

/**
 * Replaces a field's text. A fill sometimes types after the old text rather
 * than over it (an amount of 0.00 became 12.340.00); the value is checked and
 * the field cleared and filled again until it holds `text`.
 */
export async function replaceText(field: Locator, text: string) {
  for (let i = 0; i < 3; i++) {
    if (i > 0) await field.clear().catch(() => undefined);
    // fill checks what it typed and throws when a keystroke was lost, which a
    // busy simulator does now and then; type it again instead.
    const filled = await field.fill(text).then(() => true, () => false);
    if (filled && (await field.inputValue()) === text) return;
  }
  await expect(field).toHaveValue(text);
}

/**
 * Taps `target` until `done` holds, at most three times. A tap just after
 * typing can land while the keyboard or a new row still moves the button,
 * and is lost; `done` is what the tap should have changed.
 */
export async function tapUntil(target: Locator, done: () => Promise<boolean>, wait = 1_500) {
  for (let i = 0; i < 3; i++) {
    if (i > 0 && !(await target.isVisible())) break;
    await target.tap();
    const deadline = Date.now() + wait;
    while (Date.now() < deadline) {
      if (await done()) return;
      await new Promise((resolve) => setTimeout(resolve, 150));
    }
  }
  expect(await done(), 'the tap did not take effect').toBe(true);
}

/** From 记一笔 or 编辑交易's keypad page, opens the posting view (分录与元数据); a no-op when it opened there. */
export async function openPostings(screen: Screen) {
  const postings = screen.getByTestId('transaction-edit-payee');
  const more = screen.getByTestId('manual-entry-more');
  await expect(postings.or(more).first()).toBeVisible({ timeout: 10_000 });
  if (await postings.isVisible()) return;
  const entry = screen.getByTestId('manual-entry-postings').or(screen.getByRole('button', '分录与元数据')).first();
  await tapUntil(more, () => entry.isVisible());
  await tapUntil(entry, () => postings.isVisible());
}
