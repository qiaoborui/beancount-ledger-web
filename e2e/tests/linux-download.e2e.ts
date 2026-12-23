// 内置 Linux is not part of the App: its settings page offers the download,
// and only a tap fetches Alpine's root filesystem (from Alpine's mirror,
// checked against a pinned SHA-256) and unpacks it. Needs the network.
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { swipeUntilVisible, tapMenuItem, tapTab } from './support.ts';

test('the built-in Linux is downloaded only when the user asks', async ({ device, screen }) => {
  await openLocal(device, {
    env: { LEDGER_TEST_AGENT_KEY: 'ui-test-key', LEDGER_TEST_ASSISTANT_ACCESS: 'lifetime' },
  });
  await createEmptyLedger(screen);
  // Pilot 设置 › 内置 Linux.
  await tapTab(screen, 'Pilot');
  const menu = screen.getByTestId('ledger-agent-more');
  await expect(menu).toBeVisible({ timeout: 20_000 });
  await menu.tap();
  await tapMenuItem(screen.getByTestId('ledger-agent-settings').or(screen.getByRole('button', 'Pilot 设置')).first());
  const linux = screen.getByTestId('ledger-agent-linux');
  await swipeUntilVisible(screen, linux, 'up', 8);
  await linux.tap();

  // run-ios.sh installs the App afresh, so nothing is downloaded yet.
  const card = screen.getByTestId('ledger-linux-install-card');
  await expect(card).toBeVisible({ timeout: 15_000 });
  await screen.getByTestId('ledger-linux-install').tap();
  // Downloaded, checked and unpacked: the card goes, and the terminal opens without one.
  await expect(card).not.toBeVisible({ timeout: 120_000 });
  await screen.getByTestId('ledger-linux-terminal').tap();
  await expect(screen.getByTestId('ledger-linux-install')).toHaveCount(0);
});
