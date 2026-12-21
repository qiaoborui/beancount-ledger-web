// With the purchase switched off (LedgerAssistantAccess.purchasesEnabled,
// forced off here with LEDGER_TEST_PURCHASES=0) nobody is asked to buy. The assistant is open with the user's own key, and
// neither 更多 nor the assistant's pages show a purchase entry.
// assistant-unlock.e2e.ts and builtin-model.e2e.ts set it to 1 to test the
// purchase itself.
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { dismissOpenInAlert, tapTab } from './support.ts';

const OFF = ['-ledger.agent.suggestions', 'NO', '-ledger.agent.assists', 'NO', '-ledger.agent.memory', 'NO'];

test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

test('with the purchase switched off the assistant is open and nothing sells anything', async ({ device, screen }) => {
  // Nothing bought and no built-in model: before the switch this locked the
  // assistant behind a purchase.
  await openLocal(device, { env: { LEDGER_TEST_AGENT_KEY: 'ui-test-key', LEDGER_TEST_PURCHASES: '0' }, args: OFF });
  await createEmptyLedger(screen);

  await tapTab(screen, 'Pilot');
  await expect(screen.getByTestId('ledger-agent-list')).toBeVisible({ timeout: 20_000 });
  await expect(screen.getByTestId('ledger-agent-locked-message')).toHaveCount(0);
  await expect(screen.getByRole('button', '查看购买方案')).toHaveCount(0);

  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible({ timeout: 15_000 });
  await expect(screen.getByTestId('assistant-entry')).toHaveCount(0);
  await expect(screen.getByTestId('more-imports')).toBeVisible();
});
