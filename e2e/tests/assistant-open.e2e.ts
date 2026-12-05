// The purchase is switched off for now (LedgerAssistantAccess.purchasesEnabled,
// off while the Paid Apps Agreement is not in effect): the build as shipped
// asks nobody to buy. The assistant is open with the user's own key, and
// neither 更多 nor the assistant's pages show a purchase entry. This test
// launches without LEDGER_TEST_PURCHASES, which assistant-unlock.e2e.ts and
// builtin-model.e2e.ts set to test the purchase itself.
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { dismissOpenInAlert, tapTab } from './support.ts';

const OFF = ['-ledger.agent.suggestions', 'NO', '-ledger.agent.assists', 'NO', '-ledger.agent.memory', 'NO'];

test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

test('with the purchase switched off the assistant is open and nothing sells anything', async ({ device, screen }) => {
  // Nothing bought and no built-in model: before the switch this locked the
  // assistant behind a purchase.
  await openLocal(device, { env: { LEDGER_TEST_AGENT_KEY: 'ui-test-key' }, args: OFF });
  await createEmptyLedger(screen);

  await tapTab(screen, '助手');
  await expect(screen.getByTestId('ledger-agent-list')).toBeVisible({ timeout: 20_000 });
  await expect(screen.getByTestId('ledger-agent-locked-message')).toHaveCount(0);
  await expect(screen.getByRole('button', '查看购买方案')).toHaveCount(0);

  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible({ timeout: 15_000 });
  await expect(screen.getByTestId('assistant-entry')).toHaveCount(0);
  await expect(screen.getByTestId('more-imports')).toBeVisible();
});
