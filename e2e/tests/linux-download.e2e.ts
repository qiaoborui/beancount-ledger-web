// 内置 Linux is not part of the App: the terminal first offers the download,
// and only a tap fetches Alpine's root filesystem (from Alpine's mirror,
// checked against a pinned SHA-256) and unpacks it. Needs the network.
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { scrollClearOfTabBar, swipeUntilVisible, tapTab } from './support.ts';

test('the built-in Linux is downloaded only when the user asks', async ({ device, screen }) => {
  await openLocal(device);
  await createEmptyLedger(screen);
  await tapTab(screen, '更多');
  const terminal = screen.getByTestId('more-linux-terminal');
  await swipeUntilVisible(screen, terminal, 'up', 8);
  await scrollClearOfTabBar(screen, terminal);
  await terminal.tap();

  // run-ios.sh installs the App afresh, so nothing is downloaded yet.
  const card = screen.getByTestId('ledger-linux-install-card');
  await expect(card).toBeVisible({ timeout: 15_000 });
  await screen.getByTestId('ledger-linux-install').tap();
  // Downloaded, checked and unpacked: the terminal takes the card's place.
  await expect(card).not.toBeVisible({ timeout: 120_000 });
  await expect(screen.getByTestId('ledger-linux-install')).toHaveCount(0);
});
