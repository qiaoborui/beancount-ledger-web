// IOS-80: the assistant's history drawer pushes its page into a card at the
// right. The phone's icon bar is drawn by the tabs shell, outside that page,
// and must move with the card instead of standing across the bottom over the
// drawer.
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { tabLocator, tapTab } from './support.ts';

test('the icon bar moves with the assistant page when its history drawer opens', async ({ device, screen }) => {
  // The history button shows only with a model set up; nothing on the page
  // asks the stand-in key's provider.
  await openLocal(device, {
    env: { LEDGER_TEST_AGENT_KEY: 'ui-test-key', LEDGER_TEST_ASSISTANT_ACCESS: 'lifetime' },
    args: ['-ledger.agent.suggestions', 'NO', '-ledger.agent.assists', 'NO', '-ledger.agent.memory', 'NO'],
  });
  await createEmptyLedger(screen);
  await tapTab(screen, '助手');

  const history = screen.getByTestId('ledger-agent-history').or(screen.getByRole('button', '历史对话')).first();
  await expect(history).toBeVisible({ timeout: 20_000 });

  const viewport = await device.viewport();
  const agentTab = tabLocator(screen, '助手');
  const more = tabLocator(screen, '更多');
  await expect(more).toBeInViewport();
  const agentBefore = (await agentTab.boundingBox())!;
  expect(agentBefore.x).toBeLessThan(viewport.width / 3);

  await history.tap();
  const list = screen.getByTestId('ledger-agent-history-list');
  await expect(list).toBeVisible({ timeout: 10_000 });

  // The page is a card pushed aside with 40pt left on screen; the bar went
  // with it: the first tab now sits in that sliver at the right edge and
  // 更多 has left the screen. Left in place, the bar would still be across
  // the bottom of the drawer (IOS-80).
  await expect.poll(async () => (await agentTab.boundingBox())?.x ?? -1, { timeout: 5_000 })
    .toBeGreaterThanOrEqual(viewport.width - 45);
  await expect(more).not.toBeInViewport();

  // The card is the screen: 20pt inside the *screen's* safe area at the
  // bottom, whose row the closed bar's bottom marks. Taken from the page —
  // whose safe area also carries the icon bar's row — it was drawn back 64pt
  // too far and left the ground bare under it (IOS-80 follow-up).
  const safeBottom = viewport.height - (agentBefore.y + agentBefore.height);
  const card = (await screen.getByTestId('ledger-agent-history-dismiss').boundingBox())!;
  const cardBottom = card.y + card.height;
  expect(Math.abs(cardBottom - (viewport.height - safeBottom - 20))).toBeLessThanOrEqual(2);

  // The drawer's own content reaches that row too: the bar's row is the
  // page's, not the drawer's.
  const footer = (await screen.getByTestId('ledger-agent-history-more').boundingBox())!;
  expect(footer.y + footer.height).toBeGreaterThan(viewport.height - safeBottom - 20);

  // The bar keeps the home indicator's row inside the card instead of being
  // laid out again flush with the card's bottom edge.
  const agentAfter = (await agentTab.boundingBox())!;
  if (safeBottom > 8) {
    expect(cardBottom - (agentAfter.y + agentAfter.height)).toBeGreaterThan(safeBottom * 0.5);
  }

  // Closing brings the page, and the bar with it, back exactly.
  await screen.getByTestId('ledger-agent-new').tap();
  await expect(list).not.toBeVisible({ timeout: 10_000 });
  await expect(more).toBeInViewport();
  await expect.poll(async () => (await agentTab.boundingBox())?.x ?? Infinity, { timeout: 5_000 })
    .toBeLessThanOrEqual(agentBefore.x + 2);
});
