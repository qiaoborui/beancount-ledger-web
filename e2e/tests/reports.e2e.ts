// Port of App/LedgerMobile/UITests/TerminalReportsUITests.swift
import { expect } from 'e2e';
import type { Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { dismissOpenInAlert, BUNDLE, assertDateHeader, launchArguments, scrollClearOfTabBar, swipeUntilVisible, tabLocator, tapTab } from './support.ts';

// An alert an earlier test left up would block this file's launches.
test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

async function openReport(screen: Screen, id: string) {
  await tapTab(screen, '更多');
  const button = screen.getByTestId(id);
  await swipeUntilVisible(screen, button, 'up', 5);
  await button.tap();
}

/** The report's date header, which also opens the date sheet. */
async function assertReportHeader(screen: Screen) {
  await assertDateHeader(screen);
  await screen.getByTestId('navigation-time-range').tap();
  await expect(screen.getByTestId('apply-time-range')).toBeVisible();
  await screen.getByRole('button', '取消').tap();
}

test('reports keep their header and drill-downs', async ({ app, screen }) => {
  await app.open();
  await expect(tabLocator(screen, '更多')).toBeVisible({ timeout: 15_000 });
  await openReport(screen, 'more-analysis-incomeExpense');
  await expect(screen.getByTestId('balanced-cashflow-chart')).toBeVisible({ timeout: 15_000 });
  await assertReportHeader(screen);
  // 收支分类 rows (label "居住、3,800.00、68.4%") open the transactions page filtered to 支出.
  const category = screen.getByRole('button', /^居住、/).first();
  await scrollClearOfTabBar(screen, category);
  await category.tap();
  await expect(screen.getByTestId('transaction-quick-search')).toBeVisible();
  await expect(screen.getByRole('button', /^支出、/).first()).toBeSelected();
  await tapTab(screen, '更多');
  const back = screen.getByRole('button', '返回上一页');
  if (await back.isVisible()) await back.tap();
  await openReport(screen, 'more-analysis-investments');
  // 投资 is about today, so its header has a currency and no date.
  await expect(screen.getByTestId('investments-total')).toBeVisible({ timeout: 15_000 });
  await expect(screen.getByTestId('investments-currency')).toBeVisible();
  await expect(screen.getByTestId('navigation-time-range')).toHaveCount(0);
});

test('transaction search, selection and detail', async ({ app, screen }) => {
  await app.open();
  await expect(tabLocator(screen, '流水')).toBeVisible({ timeout: 15_000 });
  await tapTab(screen, '流水');
  const search = screen.getByTestId('transaction-quick-search');
  await expect(search).toBeVisible({ timeout: 10_000 });
  await assertReportHeader(screen);
  await search.tap();
  await search.pressSequentially('城市书房');
  await search.press('Enter');
  const row = screen.getByTestId(/^transaction-row-/).first();
  await expect(row).toBeVisible();
  await row.tap();
  await expect(screen.getByText('交易详情')).toBeVisible();
  await screen.getByRole('button', '返回上一页').or(screen.getByRole('button', '流水')).first().tap();
  await expect(search).toHaveValue('城市书房');
  await screen.getByTestId('transaction-actions').tap();
  await screen.getByRole('button', '多选流水').tap();
  const selected = screen.getByTestId(/^transaction-select-row-/).first();
  await expect(selected).toBeVisible();
  await selected.tap();
  await expect(screen.getByRole('button', '完成多选')).toBeVisible();
  await screen.getByRole('button', '完成多选').tap();
  await expect(screen.getByTestId('transaction-actions')).toBeVisible();
});

test('report privacy hides charts and ratios', async ({ app, screen }) => {
  await app.open();
  await expect(tabLocator(screen, '账户')).toBeVisible({ timeout: 15_000 });
  await tapTab(screen, '账户');
  await screen.getByRole('button', '隐藏金额').tap();
  await openReport(screen, 'more-analysis-incomeExpense');
  await expect(screen.getByTestId('analysis-content-incomeExpense')).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByTestId('balanced-cashflow-chart')).toHaveCount(0);
  await expect(screen.getByText('金额已隐藏').first()).toBeVisible();
  await expect(screen.getByText(/%$/)).toHaveCount(0);
  // The setting outlives the launch; later tests expect amounts.
  await app.clearState();
});

test('report accessibility keeps header and sections reachable', async ({ device, screen }) => {
  await device.openApp(BUNDLE, { relaunch: true, launchArguments: launchArguments('UICTContentSizeCategoryAccessibilityXXXL') });
  await expect(tabLocator(screen, '更多')).toBeVisible({ timeout: 15_000 });
  await openReport(screen, 'more-analysis-incomeExpense');
  await expect(screen.getByTestId('analysis-content-incomeExpense')).toBeVisible({ timeout: 10_000 });
  await assertReportHeader(screen);
  const categories = screen.getByText('收支分类');
  await swipeUntilVisible(screen, categories, 'up', 5);
  await expect(categories).toBeVisible();
  await screen.getByRole('button', '返回上一页').tap();
  await expect(screen.getByTestId('more-list')).toBeVisible();
});
