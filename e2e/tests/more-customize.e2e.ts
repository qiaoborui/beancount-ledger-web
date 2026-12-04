// The 更多 page's 常用 tiles and its edit mode, and the 助手设置 page's card
// controls (思考强度, 写入账本, 对话显示) that act in place.
//
// SHOTS_DIR=<dir> also saves screenshots of each page, to compare a change
// against its design by eye; CI leaves it unset.
import { execFileSync } from 'node:child_process';
import { expect } from 'e2e';
import type { Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { dismissOpenInAlert, scrollClearOfTabBar, swipeUntilVisible, tapMenuItem, tapTab } from './support.ts';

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

  await screen.getByTestId('more-edit').tap();
  await expect(screen.getByTestId('more-unpin-incomeExpense')).toBeVisible({ timeout: 3_000 });
  await tapMore(screen, 'more-pin-categories');
  await tapMore(screen, 'more-unpin-categories', 'down');
  await tapMore(screen, 'more-pin-categories');
  await expect(screen.getByTestId('more-unpin-categories')).toHaveCount(1);
  await tapMore(screen, 'more-hide-query');
  await expect(screen.getByTestId('more-pin-query')).toHaveCount(0);
  shot('more-editing');

  await swipeUntilVisible(screen, screen.getByTestId('more-edit'), 'down', 6);
  await screen.getByTestId('more-edit').tap();
  await expect(screen.getByTestId('more-unpin-incomeExpense')).toHaveCount(0);
  await expect(screen.getByTestId('more-query')).toHaveCount(0);
  const footer = screen.getByTestId('more-hidden-footer');
  await scrollClearOfTabBar(screen, footer, 6);
  await footer.tap();

  // 恢复默认布局 puts 查询 back and 分类管理 back in its list.
  await tapMore(screen, 'more-reset-layout');
  await expect(screen.getByTestId('more-unpin-categories')).toHaveCount(0);
  await swipeUntilVisible(screen, screen.getByTestId('more-edit'), 'down', 6);
  await screen.getByTestId('more-edit').tap();
  await expect(screen.getByTestId('more-hidden-footer')).toHaveCount(0);
  await tapMore(screen, 'more-query');
  await expect(screen.getByTestId('more-list')).toBeHidden({ timeout: 5_000 });
});

test('助手设置 changes the write policy and steps display in place', async ({ device, screen }) => {
  await openLocal(device, {
    env: { LEDGER_TEST_AGENT_KEY: 'ui-test-key' },
    args: ['-ledger.agent.suggestions', 'NO', '-ledger.agent.assists', 'NO', '-ledger.agent.memory', 'NO'],
  });
  await createEmptyLedger(screen);
  await tapTab(screen, '助手');
  // The page's identifier reaches its controls, so the menu is found by its glyph.
  const menu = screen.getByTestId('chevron.down').first();
  await expect(menu).toBeVisible({ timeout: 20_000 });
  await menu.tap();
  await tapMenuItem(screen.getByTestId('ledger-agent-settings').or(screen.getByRole('button', '助手设置')).first());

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
  await expect(screen.getByText('思考只显示最新一行，点开看全文；工具调用照常显示。')).toBeVisible();

  const advanced = screen.getByTestId('ledger-agent-advanced');
  await swipeUntilVisible(screen, advanced, 'up', 6);
  shot('agent-settings-bottom');
  await expect(screen.getByTestId('ledger-agent-skills')).toBeVisible();
});
