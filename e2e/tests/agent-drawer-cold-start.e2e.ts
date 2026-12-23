// The assistant's history drawer opened straight after a cold launch was a
// skeleton, every row a grey block, now and then. SwiftUI draws
// privacy-sensitive content twice, as it is and redacted, and can update
// the page from the redacted drawing with the app in front; the drawer took
// its redaction from that, so both of its drawings were redacted.
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { BUNDLE, tabLocator, tapUntil } from './support.ts';

test('the history drawer opened right after a cold launch is drawn, not a skeleton', async ({ device, screen }) => {
  // The history button shows only with a model set up; nothing on the page
  // asks the stand-in key's provider.
  const launch = await openLocal(device, {
    env: { LEDGER_TEST_AGENT_KEY: 'ui-test-key', LEDGER_TEST_ASSISTANT_ACCESS: 'lifetime' },
    args: ['-ledger.agent.suggestions', 'NO', '-ledger.agent.assists', 'NO', '-ledger.agent.memory', 'NO'],
  });
  await createEmptyLedger(screen);

  const history = screen.getByTestId('ledger-agent-history').or(screen.getByRole('button', '历史对话')).first();
  const list = screen.getByTestId('ledger-agent-history-list');
  // What the drawer is drawn with (debug builds): "drawn" or "privacy-redacted".
  const probe = screen.getByTestId('ledger-agent-history-redaction');
  const coldOpen = async (extra: string[] = []) => {
    await device.openApp(BUNDLE, { relaunch: true, launchArguments: [...launch.launchArguments, ...extra] });
    // A tap while the launch screen still fades is lost now and then.
    await tapUntil(tabLocator(screen, 'Pilot'), () => history.isVisible(), 5_000);
    await expect(history).toBeVisible({ timeout: 30_000 });
    await history.tap();
    await expect(list).toBeVisible({ timeout: 10_000 });
  };
  const close = async () => {
    await screen.getByTestId('ledger-agent-history-dismiss').tap();
    await expect(list).not.toBeVisible({ timeout: 10_000 });
  };

  // Cold, straight onto Pilot and into the drawer.
  await coldOpen();
  await expect(probe).toHaveText('drawn', { timeout: 3_000 });
  await close();

  // Cold, with the environment the drawer is handed carrying `.privacy` for
  // a few seconds after the page shows (`LEDGER_TEST_LAUNCH_REDACTION`), as
  // SwiftUI can hand it: the drawer opened then is drawn all the same.
  await coldOpen(['--env', 'LEDGER_TEST_LAUNCH_REDACTION=8']);
  await expect(probe).toHaveText('drawn', { timeout: 3_000 });
  await expect(screen.getByTestId('ledger-agent-drawer-memory')).toHaveText('记忆');
  await close();
});
