// Port of App/LedgerMobile/UITests/TerminalOverviewUITests.swift
import { expect } from 'e2e';
import type { Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { dismissOpenInAlert, BUNDLE, launchArguments, swipeUntilVisible, tabLocator, tapTab, tapUntil } from './support.ts';

// An alert an earlier test left up would block this file's launches.
test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

const date = (screen: Screen) => screen.getByTestId('navigation-time-range');
// 支出环比 in 本期指标: one combined element whose label starts with its title.
const comparison = (screen: Screen) => screen.getByRole('button', /^支出环比/);
const searchField = (screen: Screen) => screen.getByRole('textbox', '搜索整个账本');

test('overview date draft and detail navigation', async ({ app, screen }) => {
  await app.open();
  await expect(date(screen)).toBeVisible({ timeout: 15_000 });
  await expect(date(screen)).toHaveCount(1);
  await expect(date(screen)).toHaveAccessibleName(/2026年8月/);
  expect((await date(screen).boundingBox())!.height).toBeGreaterThanOrEqual(44);
  await expect(screen.getByText('月度概览')).toBeHidden();
  await expect(screen.getByText('消费节奏')).toBeHidden();
  await expect(screen.getByText('本期净结余')).toBeVisible();
  const net = screen.getByTestId('overview-monthly-net');
  await expect(net).toBeVisible();
  expect((await net.boundingBox())!.height).toBeLessThan(50);
  const d = (await date(screen).boundingBox())!;
  const s = (await screen.getByTestId('ledger-sync-status').boundingBox())!;
  expect(Math.abs((d.y + d.height / 2) - (s.y + s.height / 2))).toBeLessThanOrEqual(2);
  expect(s.width).toBeLessThanOrEqual(44);

  await date(screen).tap();
  await screen.getByRole('button', '上一周期').tap();
  await screen.getByRole('button', '取消').tap();
  await expect(date(screen)).toHaveAccessibleName(/2026年8月/);
  await date(screen).tap();
  await screen.getByRole('button', '上一周期').tap();
  await screen.getByTestId('apply-time-range').tap();
  await expect(date(screen)).toHaveAccessibleName(/2026年7月/);
  await date(screen).tap();
  await screen.getByRole('button', '下一周期').tap();
  await screen.getByTestId('apply-time-range').tap();
  await expect(date(screen)).toHaveAccessibleName(/2026年8月/);

  await swipeUntilVisible(screen, comparison(screen), 'up');
  await comparison(screen).tap();
  await expect(screen.getByText('支出 · 比较口径')).toBeVisible();
  await screen.getByRole('button', '完成').tap();
  await expect(screen.getByText('支出 · 比较口径')).toBeHidden();
  await swipeUntilVisible(screen, date(screen), 'down');
  await expect(date(screen)).toHaveAccessibleName(/2026年8月/);
});

test('accessibility overview still reaches date and transactions', async ({ device, screen }) => {
  await device.openApp(BUNDLE, { relaunch: true, launchArguments: launchArguments('UICTContentSizeCategoryAccessibilityXXXL') });
  await expect(date(screen)).toBeVisible({ timeout: 15_000 });
  const amount = (await screen.getByTestId('overview-monthly-net').boundingBox())!;
  expect(amount.x).toBeGreaterThanOrEqual(16);
  // Clear of both edges of the 390pt-wide simulator screen.
  expect(amount.x + amount.width).toBeLessThanOrEqual((await device.viewport()).width - 16);
  await date(screen).tap();
  await screen.getByRole('button', '取消').tap();
  await tapTab(screen, '流水');
  await expect(screen.getByTestId('transaction-quick-search')).toBeVisible();
});

test('privacy masks overview amounts and category percentages', async ({ app, screen }) => {
  await app.open();
  await expect(date(screen)).toBeVisible({ timeout: 15_000 });
  await tapTab(screen, '账户');
  await screen.getByRole('button', '隐藏金额').tap();
  await tapTab(screen, '概览');
  await expect(screen.getByTestId('overview-monthly-net')).toHaveAccessibleName('金额已隐藏');
  await expect(screen.getByText(/¥/)).toHaveCount(0);
  await expect(screen.getByText(/%$/)).toHaveCount(0);
  // The setting outlives the launch; later tests expect amounts.
  await app.clearState();
});

test('flat navigation keeps search and overview reachable', { tags: ['smoke'] }, async ({ app, screen }) => {
  await app.open();
  await expect(date(screen)).toBeVisible({ timeout: 15_000 });
  await expect(screen.getByRole('tablist')).toBeVisible();
  await tapTab(screen, '搜索');
  await expect(searchField(screen)).toBeVisible();
  await tapTab(screen, '概览');
  await expect(date(screen)).toBeVisible();
});

test('native tabs scroll and search navigation', async ({ app, screen }) => {
  await app.open();
  await expect(tabLocator(screen, '概览')).toBeVisible({ timeout: 15_000 });
  await expect(screen.getByRole('tablist').getByRole('tab')).toHaveCount(5);
  await screen.swipe({ direction: 'up' });
  await screen.swipe({ direction: 'up' });
  await screen.swipe({ direction: 'down' });
  await screen.swipe({ direction: 'down' });
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible();
  await expect(date(screen)).toBeHidden();
  await tapTab(screen, '搜索');
  await expect(searchField(screen)).toBeVisible();
  // From iOS 27 the search tab is the bar's prominent tab: choosing it
  // brings up the floating search field in place of the tab row, and the
  // first tap on the collapsed bar returns to the tab before (更多).
  await tapUntil(tabLocator(screen, '概览'), () => date(screen).isVisible());
  await expect(date(screen)).toBeVisible();
  await expect(screen.getByRole('tablist').getByRole('tab')).toHaveCount(5);
});

test('latest overview comparisons and management date scope', async ({ app, screen }) => {
  await app.open();
  await expect(date(screen)).toBeVisible({ timeout: 15_000 });
  await swipeUntilVisible(screen, comparison(screen), 'up');
  await comparison(screen).tap();
  await expect(screen.getByText('支出 · 比较口径')).toBeVisible();
  await expect(screen.getByText('变化金额').first()).toBeVisible();
  await screen.getByRole('button', '完成').tap();
  // The sheet is the app's only readable window while it closes; wait for it
  // to go before tapping the tab bar, or the tap lands in its dismissal.
  await expect(screen.getByText('支出 · 比较口径')).toHaveCount(0, { timeout: 4_000 });
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible();
  await expect(date(screen)).toBeHidden();
});
