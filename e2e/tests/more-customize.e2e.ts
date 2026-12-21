// The 更多 page's 常用 tiles and its edit mode, and the Pilot 设置 page's card
// controls (思考强度, 写入账本, 对话显示) that act in place.
//
// SHOTS_DIR=<dir> also saves screenshots of each page, to compare a change
// against its design by eye; CI leaves it unset.
import { execFileSync } from 'node:child_process';
import { expect } from 'e2e';
import type { Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { dismissOpenInAlert, scrollClearOfTabBar, swipeUntilVisible, tapMenuItem, tapTab, tapUntil } from './support.ts';

const shotsDir = process.env.SHOTS_DIR ?? '';
const shot = (name: string) => {
  if (shotsDir) execFileSync('xcrun', ['simctl', 'io', process.env.E2E_IOS_DEVICE!, 'screenshot', `${shotsDir}/${name}.png`], { stdio: 'ignore' });
};

test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

/** Scrolls the 更多 page to `id` and taps it. */
async function tapMore(screen: Screen, id: string, direction: 'up' | 'down' = 'up') {
  const target = screen.getByTestId(id);
  await swipeUntilVisible(screen, target, direction, 6);
  if (direction === 'up') await scrollClearOfTabBar(screen, target, 3);
  await target.tap();
}

test('更多 pins, hides and resets its entries', async ({ app, screen }) => {
  await app.open();
  await tapTab(screen, '更多');
  await expect(screen.getByTestId('more-list')).toBeVisible({ timeout: 15_000 });

  // The standard 常用: 收支, 投资, 导入 and 搜索 lead the page as tiles.
  await expect(screen.getByTestId('more-analysis-incomeExpense')).toBeVisible();
  await expect(screen.getByTestId('more-imports')).toBeVisible();
  shot('more');

  // 编辑 is the page's last line.
  await tapMore(screen, 'more-edit');
  await swipeUntilVisible(screen, screen.getByTestId('more-unpin-incomeExpense'), 'down', 6);
  await tapMore(screen, 'more-pin-categories');
  await tapMore(screen, 'more-unpin-categories', 'down');
  await tapMore(screen, 'more-pin-categories');
  await expect(screen.getByTestId('more-unpin-categories')).toHaveCount(1);
  await tapMore(screen, 'more-hide-query');
  await expect(screen.getByTestId('more-pin-query')).toHaveCount(0);
  await swipeUntilVisible(screen, screen.getByTestId('more-settings'), 'down', 6);
  shot('more-editing');

  // 完成 beside 常用 ends editing; the bottom line now counts the hidden entry.
  // A tap while the swipe still scrolls only stops the page.
  await tapUntil(screen.getByTestId('more-edit-done'), async () => (await screen.getByTestId('more-unpin-incomeExpense').count()) === 0);
  await expect(screen.getByTestId('more-query')).toHaveCount(0);
  const hidden = screen.getByTestId('more-hidden-count');
  await swipeUntilVisible(screen, hidden, 'up', 6);
  await scrollClearOfTabBar(screen, hidden, 3);
  shot('more-bottom');
  await tapMore(screen, 'more-edit');

  // 恢复默认布局 puts 查询 back and 分类管理 back in its list.
  await tapMore(screen, 'more-reset-layout');
  await expect(screen.getByTestId('more-unpin-categories')).toHaveCount(0);
  await tapMore(screen, 'more-edit');
  await expect(screen.getByTestId('more-reset-layout')).toHaveCount(0);
  await expect(screen.getByTestId('more-hidden-count')).toHaveCount(0);
  await tapMore(screen, 'more-query', 'down');
  await expect(screen.getByTestId('more-list')).toBeHidden({ timeout: 5_000 });
});

test('Pilot 设置 changes the write policy and steps display in place', async ({ device, screen }) => {
  await openLocal(device, {
    env: { LEDGER_TEST_AGENT_KEY: 'ui-test-key', LEDGER_TEST_ASSISTANT_ACCESS: 'lifetime' },
    args: ['-ledger.agent.suggestions', 'NO', '-ledger.agent.assists', 'NO', '-ledger.agent.memory', 'NO'],
  });
  await createEmptyLedger(screen);
  await tapTab(screen, 'Pilot');
  // The bar is UIKit's (LedgerAgentBarView); its menu is the 更多 circle.
  const menu = screen.getByTestId('ledger-agent-more');
  await expect(menu).toBeVisible({ timeout: 20_000 });
  await menu.tap();
  await tapMenuItem(screen.getByTestId('ledger-agent-settings').or(screen.getByRole('button', 'Pilot 设置')).first());

  await expect(screen.getByTestId('ledger-agent-settings-model')).toBeVisible({ timeout: 5_000 });
  await expect(screen.getByTestId('ledger-agent-write-policy-tiered')).toBeVisible();
  shot('agent-settings');

  await screen.getByTestId('ledger-agent-write-policy-confirm').tap();
  await expect(screen.getByTestId('ledger-agent-write-policy-confirm')).toBeSelected();
  await screen.getByTestId('ledger-agent-write-policy-tiered').tap();
  await expect(screen.getByTestId('ledger-agent-write-policy-tiered')).toBeSelected();

  const folded = screen.getByTestId('ledger-agent-steps-folded');
  await swipeUntilVisible(screen, folded, 'up', 4);
  await folded.tap();
  await expect(screen.getByText('每一轮只显示一行标题，点标题展开。')).toBeVisible();
  await screen.getByTestId('ledger-agent-steps-thoughtsFolded').tap();
  await expect(screen.getByText('进行中只显示最近几步，连续的同类调用合成一行；答完收成一行标题。思考只显示第一行，点开看全文。')).toBeVisible();

  const advanced = screen.getByTestId('ledger-agent-advanced');
  await swipeUntilVisible(screen, advanced, 'up', 6);
  shot('agent-settings-bottom');
  await expect(screen.getByTestId('ledger-agent-skills')).toBeVisible();

  // 模型与密钥: the model in use, the providers as chips, the key on a card.
  const model = screen.getByTestId('ledger-agent-settings-model');
  await swipeUntilVisible(screen, model, 'down', 6);
  await model.tap();
  await expect(screen.getByTestId('ledger-agent-current-model')).toBeVisible({ timeout: 5_000 });
  await expect(screen.getByTestId('ledger-agent-provider')).toBeVisible();
  await expect(screen.getByTestId('ledger-agent-api-key')).toBeVisible();
  shot('model-settings');
  await swipeUntilVisible(screen, screen.getByText('收藏的模型'), 'up', 4);
  shot('model-settings-bottom');
});
