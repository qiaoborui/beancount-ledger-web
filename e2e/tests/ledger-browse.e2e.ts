// Port of the read-only browsing tests of
// App/LedgerMobile/UITests/LedgerMobileUITests.swift (iPhone only; the
// XCUITest class's iPad branches and screenshot captures are left out).
import { expect } from 'e2e';
import type { Locator, Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { dismissOpenInAlert,
  BUNDLE, backButton, launchArguments, scrollClearOfTabBar, swipeUntilVisible, tabLocator, tapMenuItem, tapTab,
} from './support.ts';

// An alert an earlier test left up would block this file's launches.
test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

const overviewTitle = (screen: Screen) => screen.getByText('财务概览').first();
const rangeButton = (screen: Screen) => screen.getByRole('button', /^选择时间范围/);
const moreList = (screen: Screen) => screen.getByTestId('more-list');
/** Texts whose whole label is `text`. */
const exactText = (screen: Screen, text: string) =>
  screen.getByText(new RegExp(`^${text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`));
const midY = async (locator: Locator) => {
  const box = (await locator.boundingBox())!;
  return box.y + box.height / 2;
};

async function launch(app: { open(): Promise<void> }, screen: Screen) {
  await app.open();
  await expect(overviewTitle(screen)).toBeVisible({ timeout: 15_000 });
}

/** Selects a tab of the system bar and waits until it is the selected one. */
async function openTab(screen: Screen, name: string) {
  const tab = tabLocator(screen, name);
  for (let i = 0; i < 3; i++) {
    await tapTab(screen, name);
    if (await expect(tab).toBeSelected({ timeout: 3_000 }).then(() => true, () => false)) return;
  }
  await expect(tab).toBeSelected();
}

/** Opens a row of the 更多 list, scrolling to it first. */
async function openMoreRow(screen: Screen, id: string, direction: 'up' | 'down' = 'up') {
  await expect(moreList(screen)).toBeVisible({ timeout: 5_000 });
  const entry = screen.getByTestId(id);
  await swipeUntilVisible(screen, entry, direction);
  await scrollClearOfTabBar(screen, entry);
  await entry.tap();
}

/** Selects the valuation currency USD on 货币与汇率 and waits for it to take. */
async function selectUSD(screen: Screen) {
  await expect(screen.getByTestId('currency-analysis-content')).toBeVisible({ timeout: 5_000 });
  const usd = screen.getByTestId('valuation-currency-USD');
  // The chips scroll sideways; USD is past the screen's right edge at first.
  const cny = (await screen.getByTestId('valuation-currency-CNY').boundingBox())!;
  const y = cny.y + cny.height / 2;
  for (let i = 0; i < 3 && !(await usd.isVisible()); i++) {
    await screen.swipe({ from: { x: '75%', y }, to: { x: '30%', y }, duration: 300 });
  }
  await expect(usd).toBeVisible({ timeout: 3_000 });
  await usd.tap();
  await expect(usd).toBeSelected({ timeout: 3_000 });
  return usd;
}

/** Leaves a compact overflow page for the 更多 list. */
async function backToMore(screen: Screen) {
  await screen.getByRole('button', '返回上一页').tap();
  await expect(moreList(screen)).toBeVisible({ timeout: 5_000 });
}

/** Opens 查询 from 更多. It is the last row, partly under the floating tab bar. */
async function openBQLWorkbench(screen: Screen) {
  const workbench = screen.getByTestId('bql-workbench');
  await openMoreRow(screen, 'more-query');
  for (let i = 0; i < 2 && !(await workbench.isVisible()); i++) {
    const entry = screen.getByTestId('more-query');
    if (!(await entry.isVisible())) break;
    const box = (await entry.boundingBox())!;
    await entry.tap({ position: { x: box.width / 2, y: box.height * 0.25 } });
    await expect(workbench).toBeVisible({ timeout: 4_000 }).catch(() => undefined);
  }
  await expect(workbench).toBeVisible({ timeout: 10_000 });
}

/** A press-and-drag across the middle of a chart, as a finger reading values. */
async function dragAcrossChart(screen: Screen, chart: Locator) {
  const box = (await chart.boundingBox())!;
  const y = box.y + box.height * 0.54;
  await screen.swipe({ from: { x: box.x + box.width * 0.22, y }, to: { x: box.x + box.width * 0.72, y }, duration: 600 });
}

test('navigation time range preserves its draft', async ({ app, screen }) => {
  await launch(app, screen);
  await openTab(screen, '流水');
  const date = screen.getByTestId('navigation-time-range');
  await expect(date).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByTestId('page-time-range')).toHaveCount(0);
  await expect(date).toHaveAccessibleName(/2026年8月/);
  await date.tap();
  await screen.getByRole('button', '上一周期').tap();
  await screen.getByRole('button', '取消').tap();
  await expect(date).toHaveAccessibleName(/2026年8月/);
  await date.tap();
  await screen.getByRole('button', '上一周期').tap();
  await screen.getByTestId('apply-time-range').tap();
  await expect(date).toHaveAccessibleName(/2026年7月/, { timeout: 3_000 });
  await date.tap();
  await screen.getByRole('button', '下一周期').tap();
  await screen.getByTestId('apply-time-range').tap();
  await expect(screen.getByTestId('transaction-category-88')).toBeVisible({ timeout: 3_000 });
});

test('compact ledger shows categories and aligned titles', async ({ app, screen }) => {
  await launch(app, screen);
  // Compact pages draw their title in a custom bar: one text whose label is
  // the full title (概览 reads as 财务概览).
  const titleMid = await midY(overviewTitle(screen));
  await openTab(screen, '流水');
  const category = screen.getByTestId('transaction-category-88');
  await expect(category).toBeVisible({ timeout: 3_000 });
  await expect(category).toHaveAccessibleName('图书');
  // A plain two-line row, not a card and not collapsed to one line.
  const row = (await screen.getByTestId('transaction-row-88').boundingBox())!;
  expect(row.height).toBeLessThanOrEqual(80);
  expect(row.height).toBeGreaterThanOrEqual(56);
  const heading = (title: string) => exactText(screen, title).first();
  expect(Math.abs((await midY(heading('流水'))) - titleMid)).toBeLessThanOrEqual(2);
  await expect(screen.getByTestId('transaction-row-52')).toBeVisible();
  for (const tab of ['账户', '更多']) {
    await openTab(screen, tab);
    await expect(heading(tab)).toBeVisible({ timeout: 3_000 });
    expect(Math.abs((await midY(heading(tab))) - titleMid)).toBeLessThanOrEqual(2);
  }
  await screen.getByTestId('more-analysis-incomeExpense').tap();
  await expect(heading('收支分析')).toBeVisible({ timeout: 3_000 });
  expect(Math.abs((await midY(heading('收支分析'))) - titleMid)).toBeLessThanOrEqual(2);
});

test('search keeps its query across tabs and detail navigation', async ({ app, screen }) => {
  await launch(app, screen);
  await openTab(screen, '流水');
  await tapTab(screen, '搜索');
  const search = screen.getByRole('textbox', '搜索整个账本');
  await expect(search).toBeVisible({ timeout: 3_000 });
  await search.fill('不存在的交易');
  await expect(screen.getByText(/不存在的交易/).first()).toBeVisible({ timeout: 3_000 });
  await search.clear();
  await search.fill('城市');
  await search.press('Enter');
  const row = screen.getByTestId('transaction-row-88').first();
  await expect(row).toBeVisible({ timeout: 3_000 });
  await row.tap();
  await expect(screen.getByText('交易详情').first()).toBeVisible({ timeout: 3_000 });
  await openTab(screen, '账户');
  await expect(screen.getByTestId('accounts-list')).toBeVisible({ timeout: 3_000 });
  await tapTab(screen, '搜索');
  await expect(screen.getByText('交易详情').first()).toBeVisible({ timeout: 3_000 });
  await backButton(screen).tap();
  await expect(search).toHaveValue('城市');
});

test('accessibility text size keeps the pages readable', async ({ device, screen }) => {
  await device.openApp(BUNDLE, { relaunch: true, launchArguments: launchArguments('UICTContentSizeCategoryAccessibilityXXXL') });
  await expect(overviewTitle(screen)).toBeVisible({ timeout: 15_000 });
  const heading = screen.getByText('本期净结余').first();
  await expect(heading).toBeVisible();
  const box = (await heading.boundingBox())!;
  expect(box.x).toBeGreaterThanOrEqual(0);
  expect(box.x + box.width).toBeLessThanOrEqual((await device.viewport()).width);
  await expect(screen.getByTestId('ledger-sync-status')).toBeVisible();
  await expect(screen.getByRole('button', '隐藏金额')).toHaveCount(0);
  await expect(screen.getByRole('button', '显示金额')).toHaveCount(0);
  await openTab(screen, '流水');
  await expect(screen.getByTestId('transaction-quick-search')).toBeVisible({ timeout: 3_000 });
  await openTab(screen, '账户');
  await expect(screen.getByTestId('accounts-list')).toBeVisible({ timeout: 3_000 });
});

test('更多 keeps its overflow page across tabs', async ({ app, screen }) => {
  await launch(app, screen);
  await tapTab(screen, '更多');
  await screen.getByTestId('more-analysis-incomeExpense').tap();
  const title = screen.getByText('收支分析').first();
  await expect(title).toBeVisible({ timeout: 3_000 });
  await tapTab(screen, '账户');
  await expect(screen.getByTestId('accounts-list')).toBeVisible({ timeout: 3_000 });
  await tapTab(screen, '更多');
  await expect(title).toBeVisible({ timeout: 3_000 });
  await backToMore(screen);
  await tapTab(screen, '账户');
  await tapTab(screen, '更多');
  await expect(moreList(screen)).toBeVisible({ timeout: 3_000 });
});

test('an overflow route pushes again after a pop', async ({ app, screen }) => {
  await launch(app, screen);
  await tapTab(screen, '更多');
  await openMoreRow(screen, 'more-currencies');
  await selectUSD(screen);
  // Popping back to 更多 must not swallow the next overflow push.
  await backToMore(screen);
  await openBQLWorkbench(screen);
});

test('read-only navigation and responsive surfaces', async ({ app, device, screen }) => {
  await launch(app, screen);
  // 本期指标 tiles each read as one element ("支出环比, +12.3%, 比上月 …").
  const monthOverMonth = screen.getByRole('button', /^支出环比/);
  await swipeUntilVisible(screen, monthOverMonth, 'up', 3);
  await expect(monthOverMonth).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByRole('button', /^支出同比/)).toBeAttached();
  // 总资产 heads 资产与负债, below 本期指标.
  const periodStats = screen.getByText('本期指标').first();
  await expect(periodStats).toBeAttached();
  const totalAssets = screen.getByText('总资产').first();
  await swipeUntilVisible(screen, totalAssets, 'up');
  await expect(totalAssets).toBeVisible({ timeout: 3_000 });
  // e2e drops what scrolled off the top, which is above 总资产 too.
  if (await periodStats.isVisible()) {
    expect((await totalAssets.boundingBox())!.y).toBeGreaterThan((await periodStats.boundingBox())!.y);
  }
  for (let i = 0; i < 4; i++) await screen.swipe({ from: { x: '90%', y: '30%' }, to: { x: '90%', y: '75%' }, duration: 250 });

  await expect(rangeButton(screen)).toHaveCount(1);
  await rangeButton(screen).tap();
  await expect(screen.getByText('时间范围').first()).toBeVisible({ timeout: 3_000 });
  await screen.getByRole('tab', '本季度').tap();
  await screen.getByTestId('apply-time-range').tap();
  // The headline names the period: a quarter by its title, a month as "8月".
  const quarter = screen.getByText('2026年第3季度');
  await expect(quarter.first()).toBeVisible({ timeout: 10_000 });
  await rangeButton(screen).tap();
  await expect(screen.getByText('时间范围').first()).toBeVisible({ timeout: 3_000 });
  await screen.getByRole('tab', '本月').tap();
  await screen.getByTestId('apply-time-range').tap();
  await expect(quarter).toHaveCount(0, { timeout: 3_000 });
  await expect(rangeButton(screen)).toHaveAccessibleName(/2026年8月/);

  await openTab(screen, '流水');
  await screen.getByTestId('transaction-actions').tap();
  await tapMenuItem(screen.getByRole('button', '筛选交易'));
  await expect(screen.getByText('筛选交易').first()).toBeVisible({ timeout: 5_000 });
  const learning = screen.getByTestId('transaction-tag-filter-learning');
  await swipeUntilVisible(screen, learning, 'up', 3);
  await learning.tap();
  await screen.getByRole('button', '完成').first().tap();
  // Rows show tags as labelled images; the footnote reports the filtered count.
  await expect(screen.getByTestId('#learning').or(screen.getByText('#learning')).first()).toBeAttached({ timeout: 3_000 });
  await expect(screen.getByText(/^已全部加载 1 笔/).first()).toBeAttached();
  const bookshop = screen.getByText('城市书房').first();
  await expect(bookshop).toBeVisible({ timeout: 3_000 });
  await bookshop.tap();
  await expect(screen.getByText('交易详情').first()).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByRole('button', '隐藏金额')).toHaveCount(0);
  await backButton(screen).tap();

  await openTab(screen, '账户');
  await expect(rangeButton(screen).first()).toBeAttached();
  const longName = '家庭长期储备与教育基金（含海外留学与应急资金）';
  const longAccount = screen.getByText(longName).first();
  // Group cards start collapsed: open 理财 before looking for its account.
  const wealth = screen.getByTestId('account-group-wealth').first();
  await swipeUntilVisible(screen, wealth, 'up');
  await scrollClearOfTabBar(screen, wealth);
  await wealth.tap();
  await swipeUntilVisible(screen, longAccount, 'up');
  await expect(longAccount).toBeVisible({ timeout: 3_000 });
  // Account filters are chips labelled with their counts ("信用、1").
  const credit = screen.getByRole('button', /^信用、/).first();
  await swipeUntilVisible(screen, credit, 'down');
  await credit.tap();
  await expect(screen.getByText(longName)).toHaveCount(0, { timeout: 3_000 });
  const creditCard = screen.getByText('信用卡').first();
  if (!(await creditCard.isVisible())) await screen.getByTestId(/^account-group-/).first().tap();
  await expect(creditCard).toBeVisible({ timeout: 3_000 });
  await screen.getByRole('button', /^全部、/).first().tap();
  await swipeUntilVisible(screen, longAccount, 'up');
  await expect(longAccount).toBeVisible({ timeout: 3_000 });
  // The 理财 header is still there after the filter changes.
  await expect(wealth).toBeAttached();
  await scrollClearOfTabBar(screen, longAccount);
  await longAccount.tap();
  await expect(screen.getByText(/期末余额/).first()).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByText(longName)).toHaveCount(1);
  await expect(screen.getByText('期初余额').first()).toBeAttached();
  await expect(screen.getByText('期间变化').first()).toBeAttached();
  await expect(rangeButton(screen).first()).toBeAttached();
  const trend = screen.getByTestId('account-balance-trend-chart').first();
  await expect(trend).toBeVisible({ timeout: 3_000 });
  await dragAcrossChart(screen, trend);
  await expect(screen.getByTestId('account-balance-chart-selection').first()).toBeAttached({ timeout: 3_000 });

  await tapTab(screen, '更多');
  await expect(moreList(screen)).toBeVisible({ timeout: 3_000 });
  for (const [id, kind, title] of [['more-analysis-incomeExpense', 'incomeExpense', '收支分析'], ['more-analysis-investments', 'investments', '投资']]) {
    await openMoreRow(screen, id!);
    await expect(screen.getByTestId(`analysis-content-${kind}`)).toBeVisible({ timeout: 3_000 });
    await expect(rangeButton(screen).first()).toBeAttached();
    // Compact pages hide the navigation bar and draw title, period and sync
    // status in their own top bar.
    await expect(exactText(screen, title!).first()).toBeVisible();
    await expect(screen.getByTestId('ledger-sync-status')).toBeVisible();
    await backToMore(screen);
    await swipeUntilVisible(screen, screen.getByTestId('more-analysis-investments'), 'down');
  }

  // Consecutive overflow pushes: the query workbench pops back to the same
  // page, and 货币与汇率 must still open from it.
  await openBQLWorkbench(screen);
  await expect(screen.getByTestId('bql-editor')).toBeAttached();
  await expect(screen.getByTestId('bql-run-all')).toBeAttached();
  await screen.getByTestId('bql-run-all').tap();
  const result = screen.getByTestId('bql-result-1').first();
  await swipeUntilVisible(screen, result, 'up', 5);
  await expect(result).toBeAttached({ timeout: 4_000 });
  const firstAmount = screen.getByText('3,800.00').first();
  await expect(firstAmount).toBeAttached({ timeout: 3_000 });
  await swipeUntilVisible(screen, firstAmount, 'up');
  await scrollClearOfTabBar(screen, firstAmount);
  const pie = screen.getByRole('button', '饼图').first();
  await swipeUntilVisible(screen, pie, 'up');
  await pie.tap();
  await expect(pie).toBeSelected();
  for (let i = 0; i < 5; i++) await screen.swipe({ from: { x: '90%', y: '30%' }, to: { x: '90%', y: '75%' }, duration: 250 });
  const historyMenu = screen.getByTestId('bql-history-menu-safe-preview-history');
  await expect(historyMenu).toBeVisible({ timeout: 3_000 });
  await historyMenu.tap();
  await tapMenuItem(screen.getByRole('button', '重命名'));
  const renameAlert = screen.getByText('重命名查询').first();
  await expect(renameAlert).toBeVisible({ timeout: 3_000 });
  // Leaving the app closes the rename alert.
  await device.home();
  await device.openApp(BUNDLE);
  await expect(screen.getByText('重命名查询')).toHaveCount(0, { timeout: 3_000 });
  await expect(exactText(screen, 'BQL 查询')).toHaveCount(1);
  await backToMore(screen);

  await openMoreRow(screen, 'more-currencies');
  await expect(screen.getByTestId('currency-missing-rate-warning').first()).toBeAttached({ timeout: 3_000 });
  await selectUSD(screen);
  const usdRow = screen.getByTestId('currency-rate-USD').first();
  await swipeUntilVisible(screen, usdRow, 'up', 3);
  await expect(usdRow).toBeAttached();
  await expect(screen.getByTestId('currency-sparkline-USD').first()).toBeAttached();
  await expect(exactText(screen, '货币与汇率')).toHaveCount(1);
  await backToMore(screen);

  await openMoreRow(screen, 'more-settings', 'down');
  await expect(screen.getByText('隐私与安全').first()).toBeVisible({ timeout: 3_000 });
});

test('currency switch keeps the selected currency visible', async ({ app, screen }) => {
  await launch(app, screen);
  await tapTab(screen, '更多');
  await openMoreRow(screen, 'more-currencies');
  const usd = await selectUSD(screen);
  await expect(usd).toBeVisible();
  expect((await usd.boundingBox())!.x).toBeGreaterThanOrEqual(16);
});

test('import history shows provider freshness and archived files', async ({ app, screen }) => {
  await launch(app, screen);
  await tapTab(screen, '更多');
  await openMoreRow(screen, 'more-imports');
  await expect(screen.getByTestId('import-history-content')).toBeVisible({ timeout: 4_000 });
  await expect(screen.getByTestId('import-select-file')).toBeAttached();
  await expect(screen.getByText('Gmail 自动账单')).toHaveCount(0);
  await expect(screen.getByTestId('gmail-sync')).toHaveCount(0);
  await expect(screen.getByTestId('gmail-connect')).toHaveCount(0);
  await expect(screen.getByTestId('import-channel-coverage').first()).toBeAttached({ timeout: 3_000 });
  // Channels are listed outright; nothing to expand.
  for (const provider of ['alipay', 'wechat', 'cmb']) {
    const row = screen.getByTestId(`import-provider-${provider}`).first();
    await swipeUntilVisible(screen, row, 'up', 5);
    await expect(row).toBeAttached();
  }
  const showAll = screen.getByTestId('import-documents-toggle');
  await swipeUntilVisible(screen, showAll, 'up', 5);
  if (await showAll.isVisible()) await showAll.tap();
  for (const name of [/ccb-credit-2026-08\.eml/, /alipay-2026-08\.csv/]) {
    const file = screen.getByText(name).first();
    await swipeUntilVisible(screen, file, 'up', 5);
    await expect(file).toBeAttached();
  }
});
