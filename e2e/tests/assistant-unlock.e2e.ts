// Pilot is the one paid feature: a locked assistant shows a guide to the
// purchase page, 更多 always has its entrance, and the page works at the
// largest text size. A simulator install has no StoreKit configuration, so
// the products may not load: the page must then say so and offer 重试, not
// spin. (Xcode runs use Supporting/Ledger.storekit and show the prices.)
//
// The purchase is switched off in the shipped build for now
// (LedgerAssistantAccess.purchasesEnabled), so these tests turn it on with
// LEDGER_TEST_PURCHASES; assistant-open.e2e.ts covers the build as shipped.
import { execFileSync } from 'node:child_process';
import { expect } from 'e2e';
import type { Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { dismissOpenInAlert, swipeUntilVisible, tapTab } from './support.ts';

// SHOTS_DIR=<dir> also saves screenshots of each page, to look at a change by
// eye; CI leaves it unset.
const shotsDir = process.env.SHOTS_DIR ?? '';
const shot = (name: string) => {
  if (shotsDir) execFileSync('xcrun', ['simctl', 'io', process.env.E2E_IOS_DEVICE!, 'screenshot', `${shotsDir}/${name}.png`], { stdio: 'ignore' });
};

const LARGE_TEXT = ['-UIPreferredContentSizeCategoryName', 'UICTContentSizeCategoryAccessibilityXXXL'];
const PURCHASES = { LEDGER_TEST_PURCHASES: '1', LEDGER_TEST_ASSISTANT_CACHE: 'none' };
const OFF = ['-ledger.agent.suggestions', 'NO', '-ledger.agent.assists', 'NO', '-ledger.agent.memory', 'NO'];

test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

/** Scrolls the purchase page to each part a reviewer or a buyer needs. */
async function expectWholePage(screen: Screen, name: string) {
  await expect(screen.getByTestId('assistant-status')).toBeVisible({ timeout: 10_000 });
  shot(`${name}-top`);
  // The three plans are named on the page.
  await swipeUntilVisible(screen, screen.getByText('包含什么'), 'up', 6);
  await expect(screen.getByText('免费').first()).toBeVisible();
  await swipeUntilVisible(screen, screen.getByText('买断').first(), 'up', 6);
  await expect(screen.getByText('买断').first()).toBeVisible();
  await swipeUntilVisible(screen, screen.getByText('订阅').first(), 'up', 6);
  await expect(screen.getByText('订阅').first()).toBeVisible();

  // Either the products or, where the store cannot be asked, the error with
  // its retry; never a spinner that stays.
  const buy = screen.getByTestId(/^assistant-buy-/).first();
  const failed = screen.getByTestId('assistant-products-error');
  await swipeUntilVisible(screen, buy.or(failed), 'up', 8);
  await expect(buy.or(failed).first()).toBeVisible({ timeout: 25_000 });
  shot(`${name}-products`);

  await swipeUntilVisible(screen, screen.getByTestId('assistant-restore'), 'up', 8);
  await expect(screen.getByTestId('assistant-restore')).toBeVisible();
  await swipeUntilVisible(screen, screen.getByTestId('assistant-manage'), 'up', 8);
  await expect(screen.getByTestId('assistant-manage')).toBeVisible();
  await swipeUntilVisible(screen, screen.getByTestId('assistant-privacy'), 'up', 8);
  await expect(screen.getByTestId('assistant-terms')).toBeVisible();
  await expect(screen.getByTestId('assistant-privacy')).toBeVisible();
  shot(`${name}-bottom`);
}

test('a locked assistant shows the guide, and it opens the purchase page', async ({ device, screen }) => {
  // The stand-in key stays unused: this build has no built-in model and
  // nothing is bought, so the key cannot run a turn.
  await openLocal(device, { env: { ...PURCHASES, LEDGER_TEST_AGENT_KEY: 'ui-test-key' }, args: OFF });
  await createEmptyLedger(screen);
  await tapTab(screen, 'Pilot');

  // The page's own identifier reaches its controls, so the guide is found by
  // its message and its button by name.
  await expect(screen.getByTestId('ledger-agent-locked-message')).toBeVisible({ timeout: 20_000 });
  shot('assistant-locked');
  await expect(screen.getByTestId('ledger-agent-list')).toHaveCount(0);
  await screen.getByRole('button', '查看购买方案').tap();
  await expect(screen.getByTestId('assistant-unlock-page')).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByText('Pilot 未解锁')).toBeVisible();
  await expectWholePage(screen, 'locked');

  // Where the store answers nothing, 重试 asks again and the page stays put.
  const failed = screen.getByTestId('assistant-products-error');
  if (await failed.isVisible()) {
    await screen.getByTestId('assistant-retry').tap();
    await expect(screen.getByTestId(/^assistant-buy-/).first().or(failed).first()).toBeVisible({ timeout: 25_000 });
  }
});

test('更多 keeps the purchase page in reach, also at the largest text size', async ({ device, screen }) => {
  await openLocal(device, { env: PURCHASES, args: [...OFF, ...LARGE_TEXT] });
  await createEmptyLedger(screen);
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible({ timeout: 15_000 });

  const entry = screen.getByTestId('assistant-entry');
  await expect(entry).toBeVisible();
  shot('more');
  await expect(screen.getByText('Pilot').first()).toBeVisible();
  await entry.tap();
  await expect(screen.getByTestId('assistant-unlock-page')).toBeVisible({ timeout: 10_000 });
  await expectWholePage(screen, 'large-text');
});

test('a lifetime purchase opens the assistant and shows on 更多', async ({ device, screen }) => {
  await openLocal(device, {
    env: { ...PURCHASES, LEDGER_TEST_AGENT_KEY: 'ui-test-key', LEDGER_TEST_ASSISTANT_ACCESS: 'lifetime' }, args: OFF,
  });
  await createEmptyLedger(screen);
  await tapTab(screen, 'Pilot');
  await expect(screen.getByTestId('ledger-agent-list')).toBeVisible({ timeout: 20_000 });
  await expect(screen.getByTestId('ledger-agent-locked-message')).toHaveCount(0);

  // Every other page is free whatever was bought; 更多 says what was.
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('assistant-entry')).toBeVisible({ timeout: 15_000 });
  await expect(screen.getByText('已买断').first()).toBeVisible();
  await screen.getByTestId('assistant-entry').tap();
  await expect(screen.getByText('Pilot 和自己的 API Key 已解锁，永久有效。')).toBeVisible({ timeout: 10_000 });
});

test('nothing but the assistant depends on a purchase', async ({ device, screen }) => {
  // Nothing bought, no built-in model: the assistant is locked while the
  // rest of the app works.
  await openLocal(device, { args: OFF });
  await createEmptyLedger(screen);
  await expect(screen.getByText('财务概览')).toBeVisible();
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-analysis-incomeExpense')).toBeVisible({ timeout: 15_000 });
  await expect(screen.getByTestId('more-imports')).toBeVisible();
});
