// 周期记账 (更多 → 周期记账): a bill is added, recorded through the change
// preview, skipped, paused, changed and deleted, on a fresh local ledger with
// the real engine. A new bill's first day is today, so it is due at once.
//
// SHOTS_DIR=<dir> also saves screenshots of each page; CI leaves it unset.
import { execFileSync } from 'node:child_process';
import { expect } from 'e2e';
import type { Device } from '@e2e-dev/mobile';
import type { Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal, relaunch } from './local.ts';
import { backButton, dismissOpenInAlert, openAppLink, replaceText, scrollClearOfTabBar, swipeUntilVisible, tapTab, tapUntil } from './support.ts';

const shotsDir = process.env.SHOTS_DIR ?? '';
const shot = (name: string) => {
  if (shotsDir) execFileSync('xcrun', ['simctl', 'io', process.env.E2E_IOS_DEVICE!, 'screenshot', `${shotsDir}/${name}.png`], { stdio: 'ignore' });
};

test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

const due = (screen: Screen, name: string) => screen.getByTestId(`recurring-due-${name}`);
const rule = (screen: Screen, name: string) => screen.getByTestId(`recurring-rule-${name}`);

/** 更多 → 周期记账, from a ledger's overview. */
async function openRecurring(screen: Screen) {
  await tapTab(screen, '更多');
  const entry = screen.getByTestId('more-recurring');
  await swipeUntilVisible(screen, entry, 'up', 6);
  await scrollClearOfTabBar(screen, entry, 3);
  await tapUntil(entry, async () => (await screen.getByTestId('recurring-add').count()) > 0, 3_000);
}

/** Closes the keyboard with its toolbar's 完成, so it covers no row. */
async function closeKeyboard(device: Device, screen: Screen) {
  if (!(await device.isKeyboardShown())) return;
  await screen.getByRole('toolbar').getByRole('button', '完成').first().tap();
  await expect.poll(() => device.isKeyboardShown()).toBe(false);
}

/** Adds a monthly 餐饮美食 bill starting today and waits for its row. */
async function addBill(device: Device, screen: Screen, name: string, amount: string) {
  await tapUntil(screen.getByTestId('recurring-add'), async () => (await screen.getByTestId('recurring-name').count()) > 0, 3_000);
  await replaceText(screen.getByTestId('recurring-name'), name);
  await replaceText(screen.getByTestId('recurring-amount'), amount);
  await closeKeyboard(device, screen);
  const category = screen.getByTestId('account-choice-Expenses:Food');
  await tapUntil(screen.getByTestId('recurring-to'), () => category.isVisible(), 3_000);
  await tapUntil(category, async () => (await screen.getByTestId('recurring-name').count()) > 0, 3_000);
  await expect(screen.getByTestId('recurring-to')).toContainText('餐饮美食');
}

/** Leaves the page's sheet with its back button. */
const closePage = (screen: Screen) =>
  tapUntil(backButton(screen), async () => (await screen.getByTestId('recurring-add').count()) === 0, 4_000);

async function saveBill(screen: Screen) {
  await tapUntil(screen.getByTestId('recurring-save'), async () => (await screen.getByTestId('recurring-save').count()) === 0, 20_000);
}

/** Confirms the change preview, which closes with whatever sheet led to it. */
async function confirm(screen: Screen) {
  const save = screen.getByTestId('bookkeeping-confirm-save');
  await expect(save).toBeVisible({ timeout: 30_000 });
  await save.tap();
  await expect(save).toHaveCount(0, { timeout: 30_000 });
}

test('周期记账 records a due bill, moves it to the next month and keeps it after a relaunch', async ({ device, screen }) => {
  const launch = await openLocal(device);
  await createEmptyLedger(screen);
  await openRecurring(screen);
  await expect(screen.getByText('还没有周期账单')).toBeVisible({ timeout: 10_000 });
  shot('recurring-empty');

  await addBill(device, screen, '房租', '3500');
  shot('recurring-editor');
  await saveBill(screen);
  await expect(due(screen, '房租')).toBeVisible({ timeout: 20_000 });
  shot('recurring-due');

  // The overview says so, and its row opens the page as a sheet.
  await tapTab(screen, '概览');
  const banner = screen.getByTestId('overview-recurring-due');
  await expect(banner).toContainText('1 笔周期账单待记账', { timeout: 20_000 });
  shot('recurring-overview');
  await tapUntil(banner, async () => (await screen.getByTestId('recurring-add').count()) > 0, 4_000);

  // Record it, with this month's amount corrected.
  await tapUntil(due(screen, '房租'), async () => (await screen.getByTestId('recurring-record-amount').count()) > 0, 3_000);
  await replaceText(screen.getByTestId('recurring-record-amount'), '3600.50');
  await closeKeyboard(device, screen);
  shot('recurring-record');
  await screen.getByTestId('recurring-record-preview').tap();
  await expect(screen.getByTestId('bookkeeping-confirm-save')).toBeVisible({ timeout: 30_000 });
  shot('recurring-preview');
  await confirm(screen);
  await expect(due(screen, '房租')).toHaveCount(0, { timeout: 20_000 });
  await expect(rule(screen, '房租')).toContainText('下次');
  // The rule keeps its own amount.
  await expect(rule(screen, '房租')).toContainText('3500');
  shot('recurring-recorded');
  await closePage(screen);
  await expect(banner).toHaveCount(0, { timeout: 20_000 });

  // The transaction is in 流水, once.
  await tapTab(screen, '流水');
  await expect(screen.getByTestId(/^transaction-row-/)).toHaveCount(1, { timeout: 20_000 });
  await expect(screen.getByText('房租').first()).toBeVisible();
  await expect(screen.getByText(/3,600\.50/).first()).toBeVisible();

  await relaunch(device, launch);
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 40_000 });
  await openRecurring(screen);
  await expect(rule(screen, '房租')).toBeVisible({ timeout: 20_000 });
  await expect(due(screen, '房租')).toHaveCount(0);
});

test('周期记账 records several at once, skips, pauses and deletes', async ({ device, screen }) => {
  await openLocal(device);
  await createEmptyLedger(screen);
  // A due reminder opens the page over the current tab.
  await openAppLink(device, screen, 'ledger://recurring', screen.getByTestId('recurring-add'));
  for (const [name, amount] of [['视频会员', '25'], ['健身房', '199.9']] as const) {
    await addBill(device, screen, name, amount);
    await saveBill(screen);
    await expect(due(screen, name)).toBeVisible({ timeout: 20_000 });
  }
  const all = screen.getByTestId('recurring-record-all');
  await expect(all).toBeVisible();
  shot('recurring-several');
  await tapUntil(all, async () => (await screen.getByTestId('bookkeeping-confirm-save').count()) > 0, 20_000);
  await confirm(screen);
  await expect(due(screen, '视频会员')).toHaveCount(0, { timeout: 20_000 });
  await expect(due(screen, '健身房')).toHaveCount(0);

  // Skipping writes no transaction and leaves nothing due.
  await addBill(device, screen, '网费', '99');
  await saveBill(screen);
  await tapUntil(due(screen, '网费'), async () => (await screen.getByTestId('recurring-record-skip').count()) > 0, 5_000);
  await screen.getByTestId('recurring-record-skip').tap();
  await screen.getByTestId('recurring-skip-confirm').first().tap();
  await expect(due(screen, '网费')).toHaveCount(0, { timeout: 20_000 });
  await expect(rule(screen, '网费')).toContainText('下次');
  // The rows behind the sheet can be read, but not tapped, until its backdrop
  // is gone too: that is a second 关闭 beside the page's own.
  await expect(screen.getByRole('button', '关闭')).toHaveCount(1, { timeout: 20_000 });

  // Pause it, then delete it.
  await tapUntil(rule(screen, '网费'), async () => (await screen.getByTestId('recurring-name').count()) > 0, 3_000);
  const paused = screen.getByTestId('recurring-paused');
  await swipeUntilVisible(screen, paused, 'up', 4);
  await paused.tap();
  shot('recurring-edit');
  await saveBill(screen);
  await expect(rule(screen, '网费')).toContainText('已暂停', { timeout: 20_000 });
  await tapUntil(rule(screen, '网费'), async () => (await screen.getByTestId('recurring-name').count()) > 0, 3_000);
  const remove = screen.getByTestId('recurring-delete');
  await swipeUntilVisible(screen, remove, 'up', 4);
  await remove.tap();
  await screen.getByTestId('recurring-delete-confirm').first().tap();
  await expect(rule(screen, '网费')).toHaveCount(0, { timeout: 20_000 });
  await expect(rule(screen, '健身房')).toBeVisible();

  // Only the two recorded ones are in 流水.
  await closePage(screen);
  await tapTab(screen, '流水');
  await expect(screen.getByTestId(/^transaction-row-/)).toHaveCount(2, { timeout: 20_000 });
});

test('周期记账 refuses an incomplete bill and stays usable at the largest text size', async ({ device, screen }) => {
  await openLocal(device, { args: ['-UIPreferredContentSizeCategoryName', 'UICTContentSizeCategoryAccessibilityXXXL'] });
  await createEmptyLedger(screen);
  await openAppLink(device, screen, 'ledger://recurring', screen.getByTestId('recurring-add'));
  shot('recurring-xxxl');
  await tapUntil(screen.getByTestId('recurring-add'), async () => (await screen.getByTestId('recurring-name').count()) > 0, 3_000);
  await screen.getByTestId('recurring-save').tap();
  await expect(screen.getByText('请填写名称。')).toBeVisible({ timeout: 10_000 });
  await replaceText(screen.getByTestId('recurring-name'), '房租');
  await closeKeyboard(device, screen);
  await screen.getByTestId('recurring-save').tap();
  await expect(screen.getByText('请填写大于 0 的金额。')).toBeVisible({ timeout: 10_000 });
  shot('recurring-editor-xxxl');
  // Nothing in the form is wider than the screen, which would cut off every row.
  const { width } = await device.viewport();
  for (const id of ['recurring-kind-expense', 'recurring-kind-transfer', 'recurring-to']) {
    const box = (await screen.getByTestId(id).boundingBox())!;
    expect(box.x, id).toBeGreaterThanOrEqual(0);
    expect(box.x + box.width, id).toBeLessThanOrEqual(width);
  }
  await expect(screen.getByTestId('recurring-cancel')).toBeVisible();
});
