// Port of App/LedgerMobile/UITests/TerminalAccountsMoreUITests.swift
import { expect } from 'e2e';
import type { Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { dismissOpenInAlert, BUNDLE, assertDateHeader, dismissSheet, launchArguments, swipeUntilVisible, tabLocator, tapMenuItem, tapTab } from './support.ts';

// An alert an earlier test left up would block this file's launches.
test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

test('accounts and more navigation', async ({ app, screen }) => {
  await app.open();
  await expect(tabLocator(screen, '账户')).toBeVisible({ timeout: 15_000 });
  await tapTab(screen, '账户');
  await expect(screen.getByTestId('accounts-list')).toBeVisible({ timeout: 10_000 });
  await assertDateHeader(screen);

  await screen.getByLabel('账户操作').tap();
  await tapMenuItem(screen.getByTestId('accounts-add-button'));
  await expect(screen.getByText('新建账户')).toBeVisible();
  await dismissSheet(screen, '取消', '新建账户');

  // Group cards start collapsed: open the first one to reach an account.
  const group = screen.getByTestId(/^account-group-/).first();
  const account = screen.getByTestId(/^account-link-/).first();
  await expect(group).toBeVisible();
  await expect(account).toBeHidden();
  await group.tap();
  await expect(account).toBeVisible();
  await account.tap();
  await expect(screen.getByRole('button', /^(校对余额|核对当前余额)$/).first()).toBeVisible();
  await screen.getByRole('button', '返回上一页').tap();
  await expect(screen.getByTestId('accounts-list')).toBeVisible();

  await screen.getByRole('button', '隐藏金额').tap();
  await expect(screen.getByText('金额已隐藏').first()).toBeVisible();
  await screen.getByRole('button', '显示金额').tap();

  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible();
  await expect(screen.getByTestId('navigation-time-range')).toHaveCount(0);
  await screen.getByTestId('more-analysis-incomeExpense').tap();
  await expect(screen.getByText('收支分析')).toBeVisible({ timeout: 10_000 });
  await screen.getByRole('button', '返回上一页').tap();
  await expect(screen.getByTestId('more-list')).toBeVisible();
  await tapTab(screen, '搜索');
  await expect(searchField(screen)).toBeVisible();
});

test('accessibility keeps account filters and more reachable', { tags: ['smoke'] }, async ({ device, screen }) => {
  await device.openApp(BUNDLE, { relaunch: true, launchArguments: launchArguments('UICTContentSizeCategoryAccessibilityXXXL') });
  await expect(tabLocator(screen, '账户')).toBeVisible({ timeout: 15_000 });
  await tapTab(screen, '账户');
  await expect(screen.getByTestId('accounts-list')).toBeVisible();
  await assertDateHeader(screen);
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible();
  const query = screen.getByTestId('more-query');
  await swipeUntilVisible(screen, query, 'up', 8);
  await expect(query).toBeVisible();
});

const searchField = (screen: Screen) => screen.getByRole('textbox', '搜索整个账本');
