// Port of the search, navigation and deep-link tests of
// App/LedgerMobile/UITests/LedgerMobileUITests.swift (iPhone only; the
// XCUITest class's iPad branches and screenshot captures are left out).
import { expect } from 'e2e';
import type { Locator, Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { dismissOpenInAlert, BUNDLE, backButton, launchArguments, openAppLink, swipeUntilVisible, tabLocator, tapTab } from './support.ts';

// An alert an earlier test left up would block this file's launches.
test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

const overviewTitle = (screen: Screen) => screen.getByText('财务概览').first();
const searchField = (screen: Screen) => screen.getByRole('textbox', '搜索整个账本');
const row88 = (screen: Screen) => screen.getByTestId('transaction-row-88').first();

/** Selects a tab of the system bar and waits until it is the selected one. */
async function openTab(screen: Screen, name: string) {
  const tab = tabLocator(screen, name);
  for (let i = 0; i < 3; i++) {
    await tapTab(screen, name);
    if (await expect(tab).toBeSelected({ timeout: 3_000 }).then(() => true, () => false)) return;
  }
  await expect(tab).toBeSelected();
}

/** Opens the 搜索 tab and types `text`, then submits it. */
async function search(screen: Screen, text: string) {
  const field = searchField(screen);
  if (!(await field.isVisible())) await tapTab(screen, '搜索');
  await expect(field).toBeVisible({ timeout: 5_000 });
  await field.fill(text);
  await field.press('Enter');
}

/** Opens a row of the 更多 list, scrolling to it first. */
async function openMoreRow(screen: Screen, id: string) {
  await expect(screen.getByTestId('more-list')).toBeVisible({ timeout: 5_000 });
  const entry = screen.getByTestId(id);
  await swipeUntilVisible(screen, entry, 'up');
  await entry.tap();
}

async function launch(app: { open(): Promise<void> }, screen: Screen) {
  await app.open();
  await expect(overviewTitle(screen)).toBeVisible({ timeout: 15_000 });
}

async function longPress(row: Locator) {
  await row.longPress({ duration: 1000 });
}

test('analysis native back and cached reentry', async ({ app, screen }) => {
  await launch(app, screen);
  await tapTab(screen, '更多');
  const entry = screen.getByTestId('more-analysis-incomeExpense');
  await expect(entry).toBeVisible({ timeout: 5_000 });
  await entry.tap();
  await expect(screen.getByTestId('analysis-content-incomeExpense')).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByTestId('balanced-cashflow-chart').first()).toBeAttached({ timeout: 5_000 });
  // The native interactive pop starts at the very left edge (x 1; 0 is outside
  // the usable area) and needs a deliberate drag: a 300 ms flick from x 2 did
  // not start it on an iPhone 18 Pro. Start beside the summary cards, clear of
  // the charts' own drag gestures, and try once more if the system missed it.
  const moreList = screen.getByTestId('more-list');
  for (let i = 0; i < 2; i++) {
    await screen.swipe({ from: { x: 1, y: '25%' }, to: { x: '90%', y: '25%' }, duration: 600 });
    if (await expect(moreList).toBeVisible({ timeout: 2_500 }).then(() => true, () => false)) break;
  }
  await expect(moreList).toBeVisible({ timeout: 5_000 });
  await entry.tap();
  await expect(screen.getByTestId('analysis-content-incomeExpense')).toBeVisible({ timeout: 5_000 });
  await expect(screen.getByText('正在整理收支分析数据')).toHaveCount(0);
});

test('widget day sheet opens details and returns to the original month', async ({ app, device, screen }) => {
  await launch(app, screen);
  const range = screen.getByTestId('navigation-time-range');
  await expect(range).toHaveAccessibleName(/2026年8月/);
  const title = screen.getByTestId('day-sheet-title');
  await openAppLink(device, screen, 'ledger://transactions?date=2026-08-28', title);
  await expect(title).toHaveAccessibleName(/8月28日/, { timeout: 8_000 });
  await expect(screen.getByTestId('day-sheet-total')).toBeVisible({ timeout: 5_000 });
  await expect(row88(screen)).toBeVisible({ timeout: 5_000 });
  await row88(screen).tap();
  await expect(screen.getByText('交易详情').first()).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByText('交易来源已变化')).toHaveCount(0);
  await expect(screen.getByTestId('transaction-edit')).toHaveCount(0);
  await backButton(screen).tap();
  // The arrows move the sheet between days without closing it.
  await screen.getByTestId('day-sheet-previous').tap();
  await expect(title).toHaveAccessibleName(/8月27日/, { timeout: 3_000 });
  await screen.getByTestId('day-sheet-close').tap();
  await expect(overviewTitle(screen)).toBeVisible({ timeout: 3_000 });
  await expect(range).toHaveAccessibleName(/2026年8月/);
});

test('search and confirmed deletion', async ({ app, device, screen }) => {
  await launch(app, screen);
  await openTab(screen, '流水');
  expect((await screen.getByRole('tab', '流水').boundingBox())!.y).toBeGreaterThan((await device.viewport()).height * 0.65);
  await expect(row88(screen)).toBeVisible({ timeout: 3_000 });
  await row88(screen).tap();
  await screen.getByTestId('transaction-delete').tap();
  await expect(screen.getByTestId('transaction-delete-confirm')).toBeVisible({ timeout: 3_000 });
  await screen.getByRole('button', '取消').first().tap();
  await expect(screen.getByTestId('transaction-delete')).toBeVisible({ timeout: 3_000 });
  await screen.getByTestId('transaction-delete').tap();
  await screen.getByTestId('transaction-delete-confirm').tap();
  await expect(screen.getByTestId('transaction-quick-search')).toBeVisible({ timeout: 5_000 });
  await expect(screen.getByTestId('transaction-row-88')).toHaveCount(0, { timeout: 5_000 });
  await search(screen, '不存在的交易');
  await expect(screen.getByText(/不存在的交易/).first()).toBeVisible({ timeout: 3_000 });
});

test('system deep links reach account, date and search', async ({ app, device, screen }) => {
  await launch(app, screen);
  await openAppLink(device, screen, 'ledger://accounts?account=Assets%3ABank%3ADaily&currency=CNY', screen.getByText('Assets:Bank:Daily').first());
  await expect(screen.getByText('Assets:Bank:Daily').first()).toBeVisible({ timeout: 20_000 });
  await expect(screen.getByText('日常账户').first()).toBeVisible();
  await openAppLink(device, screen, 'ledger://transactions?date=2026-08-28', row88(screen));
  await expect(row88(screen)).toBeVisible({ timeout: 5_000 });
  await expect(screen.getByTestId('transaction-row-82')).toHaveCount(0);
  await openAppLink(device, screen, 'ledger://search?q=%E5%9F%8E%E5%B8%82', searchField(screen));
  await expect(searchField(screen)).toBeVisible({ timeout: 5_000 });
  await expect(searchField(screen)).toHaveValue('城市');
  await expect(row88(screen)).toBeVisible({ timeout: 5_000 });
});

test('transaction context menu opens native actions', async ({ app, screen }) => {
  await launch(app, screen);
  await openTab(screen, '流水');
  const row = row88(screen);
  await expect(row).toBeVisible({ timeout: 4_000 });
  await longPress(row);
  await expect(screen.getByTestId('transaction-context-copy').first()).toBeVisible({ timeout: 3_000 });
  await screen.getByTestId('transaction-context-edit').first().tap();
  await expect(screen.getByRole('button', '取消').first()).toBeVisible({ timeout: 3_000 });
  await screen.getByRole('button', '取消').first().tap();
  await expect(screen.getByText('编辑交易')).toHaveCount(0, { timeout: 3_000 });
  await longPress(row);
  await screen.getByTestId('transaction-context-tags').first().tap();
  const tagInput = screen.getByTestId('transaction-bulk-tag-input');
  await expect(tagInput).toBeVisible({ timeout: 3_000 });
  await screen.getByRole('button', '取消').first().tap();
  await expect(tagInput).toHaveCount(0, { timeout: 3_000 });
  await longPress(row);
  await screen.getByTestId('transaction-context-delete').first().tap();
  await expect(screen.getByTestId('transaction-delete-confirm')).toBeVisible({ timeout: 3_000 });
  await screen.getByRole('button', '取消').first().tap();
  await expect(row).toBeVisible({ timeout: 3_000 });
});

test('global search scopes, filters and recent queries', async ({ app, screen }) => {
  await launch(app, screen);
  await search(screen, '城市');
  await expect(row88(screen)).toBeVisible({ timeout: 5_000 });
  // The search page's scope bar: a tab list of its own.
  const scope = (name: string) => screen.getByTestId('scopeBar').getByRole('tab', name);
  await expect(scope('流水')).toBeVisible({ timeout: 3_000 });
  await scope('账户').tap();
  await expect(screen.getByTestId('transaction-row-88')).toHaveCount(0, { timeout: 3_000 });
  await scope('流水').tap();
  await expect(row88(screen)).toBeVisible({ timeout: 3_000 });
  await screen.getByTestId('global-search-filters').tap();
  await screen.getByTestId('global-search-tag-filter').tap();
  await screen.getByRole('button', '#learning').first().tap();
  const apply = screen.getByTestId('global-search-apply-filters');
  if (!(await apply.isVisible())) await backButton(screen).tap();
  await apply.tap();
  await expect(row88(screen)).toBeVisible({ timeout: 3_000 });
  await screen.getByTestId('global-search-filters').tap();
  await screen.getByRole('button', '清除全部筛选').tap();
  await screen.getByTestId('global-search-apply-filters').tap();
  await scope('全部').tap();
  await searchField(screen).clear();
  await expect(screen.getByText('最近搜索')).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByRole('button', '城市').first()).toBeVisible();
});

test('shared import inbox review cancellation keeps the file', async ({ device, screen }) => {
  await device.openApp(BUNDLE, {
    relaunch: true,
    launchArguments: [...launchArguments('UICTContentSizeCategoryL'), '--safe-shared-import'],
  });
  await expect(overviewTitle(screen)).toBeVisible({ timeout: 15_000 });
  await openAppLink(device, screen, 'ledger://imports', screen.getByTestId('shared-import-review-shared-preview.csv'));
  const item = screen.getByTestId('shared-import-review-shared-preview.csv');
  await expect(item).toBeVisible({ timeout: 5_000 });
  await item.tap();
  // The shared file parses straight into review; leaving without edits keeps it.
  await expect(screen.getByText('可以写入了').first()).toBeVisible({ timeout: 8_000 });
  await screen.getByTestId('import-close').tap();
  await expect(item).toBeVisible({ timeout: 5_000 });
});

test('search from 更多 returns to 更多 without a nested search', async ({ app, screen }) => {
  await launch(app, screen);
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible({ timeout: 3_000 });
  await tapTab(screen, '搜索');
  await expect(searchField(screen)).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByText('搜索').first()).toBeVisible();
  await search(screen, '城市');
  await expect(row88(screen)).toBeVisible({ timeout: 5_000 });
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible({ timeout: 3_000 });
  await expect(searchField(screen)).toBeHidden();
  await tapTab(screen, '概览');
  await expect(overviewTitle(screen)).toBeVisible({ timeout: 3_000 });
  await tapTab(screen, '更多');
  await tapTab(screen, '搜索');
  await search(screen, '城市');
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible({ timeout: 3_000 });
  await expect(searchField(screen)).toBeHidden();
});

test('global search tab alignment and results', async ({ app, screen }) => {
  await launch(app, screen);
  const mid = async (name: string) => {
    const box = (await tabLocator(screen, name).boundingBox())!;
    return box.y + box.height / 2;
  };
  await expect(tabLocator(screen, '更多')).toBeVisible({ timeout: 3_000 });
  const overview = await mid('概览');
  expect(Math.abs(overview - (await mid('更多')))).toBeLessThanOrEqual(5);
  expect(Math.abs(overview - (await mid('搜索')))).toBeLessThanOrEqual(5);
  await search(screen, '城市');
  await expect(row88(screen)).toBeVisible({ timeout: 5_000 });
  await row88(screen).tap();
  await expect(screen.getByText('交易详情').first()).toBeVisible({ timeout: 3_000 });
});

test('import action surface', async ({ device, screen }) => {
  await device.openApp(BUNDLE, {
    relaunch: true,
    launchArguments: [...launchArguments('UICTContentSizeCategoryL'), '--safe-import-flow'],
  });
  await expect(overviewTitle(screen)).toBeVisible({ timeout: 15_000 });
  await tapTab(screen, '更多');
  await openMoreRow(screen, 'more-imports');
  await expect(screen.getByText('可以写入了').first()).toBeVisible({ timeout: 8_000 });
  const commit = screen.getByTestId('import-commit');
  await expect(commit).toBeVisible({ timeout: 3_000 });
  await expect(commit).toBeEnabled();
  const box = (await commit.boundingBox())!;
  expect(box.x + box.width).toBeLessThanOrEqual((await device.viewport()).width);
});

test('account groups start collapsed and support search', async ({ app, screen }) => {
  await launch(app, screen);
  await openTab(screen, '账户');
  const daily = screen.getByText('日常账户');
  await expect(screen.getByTestId('account-category-picker')).toHaveCount(0);
  await expect(screen.getByTestId('account-filter-assets')).toHaveCount(0);
  // Group cards start collapsed; tapping a header opens its accounts.
  const cash = screen.getByTestId('account-group-cash').first();
  await expect(cash).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByTestId('account-groups-toggle-all')).toHaveCount(0);
  await expect(daily).toHaveCount(0);
  await cash.tap();
  await expect(daily.first()).toBeVisible({ timeout: 3_000 });

  await search(screen, '日常');
  await expect(daily.first()).toBeVisible({ timeout: 3_000 });
  await openTab(screen, '账户');
  await expect(daily.first()).toBeVisible({ timeout: 3_000 });
});
