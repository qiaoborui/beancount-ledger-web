// What a paying user sees after a relaunch. StoreKit's first answers can be
// empty (right after launch, after an install, in the sandbox), and the App
// used to read that as "nothing bought": the Pilot said 试用 and the user had to
// 恢复购买. A simulator install has no StoreKit configuration, so StoreKit has
// nothing to say here, exactly like those first answers. The debug hook
// LEDGER_TEST_ASSISTANT_CACHE=lifetime|subscribed plays what the device
// remembers of an earlier purchase.
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { dismissOpenInAlert, tapTab } from './support.ts';

const PURCHASES = { LEDGER_TEST_PURCHASES: '1' };
const OFF = ['-ledger.agent.suggestions', 'NO', '-ledger.agent.assists', 'NO', '-ledger.agent.memory', 'NO'];
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

test('a remembered 买断 opens the assistant at once and stays through the rechecks', async ({ device, screen }) => {
  await openLocal(device, {
    env: { ...PURCHASES, LEDGER_TEST_AGENT_KEY: 'ui-test-key', LEDGER_TEST_ASSISTANT_CACHE: 'lifetime' }, args: OFF,
  });
  await createEmptyLedger(screen);

  // First frames: never the lock, never 试用.
  await tapTab(screen, 'Pilot');
  await expect(screen.getByTestId('ledger-agent-list')).toBeVisible({ timeout: 20_000 });
  await expect(screen.getByTestId('ledger-agent-locked-message')).toHaveCount(0);
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('assistant-entry')).toBeVisible({ timeout: 15_000 });
  await expect(screen.getByText('已买断').first()).toBeVisible();
  await expect(screen.getByText('试用中').first()).toHaveCount(0);

  // StoreKit is asked again 1.5, 4 and 10 seconds after the launch's first
  // read and says nothing each time; the answer must not flip.
  await sleep(18_000);
  await expect(screen.getByText('已买断').first()).toBeVisible();
  await expect(screen.getByText('试用中').first()).toHaveCount(0);

  await screen.getByTestId('assistant-entry').tap();
  await expect(screen.getByText('Pilot 和自己的 API Key 已解锁，永久有效。')).toBeVisible({ timeout: 10_000 });
  await tapTab(screen, 'Pilot');
  await expect(screen.getByTestId('ledger-agent-list')).toBeVisible({ timeout: 10_000 });
});

test('a remembered subscription shows its state on 更多 and the assistant is open', async ({ device, screen }) => {
  await openLocal(device, {
    env: { ...PURCHASES, LEDGER_TEST_AGENT_KEY: 'ui-test-key', LEDGER_TEST_ASSISTANT_CACHE: 'subscribed' }, args: OFF,
  });
  await createEmptyLedger(screen);
  await tapTab(screen, 'Pilot');
  await expect(screen.getByTestId('ledger-agent-list')).toBeVisible({ timeout: 20_000 });
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('assistant-entry')).toBeVisible({ timeout: 15_000 });
  await expect(screen.getByText(/订阅至/).first()).toBeVisible();
});
