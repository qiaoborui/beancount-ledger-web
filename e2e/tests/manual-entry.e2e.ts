// 记一笔 (流水 → +): the keypad page, its split, transfer and note, the
// posting view behind it and the last look before writing, on the sample
// ledger with the real engine.
//
// SHOTS_DIR=<dir> also saves screenshots of each page; CI leaves it unset.
import { execFileSync } from 'node:child_process';
import { expect } from 'e2e';
import type { Screen } from 'e2e';
import type { Device } from '@e2e-dev/mobile';
import { test } from '@e2e-dev/mobile';
import { openLocal } from './local.ts';
import { dismissOpenInAlert, openPostings, replaceText, swipeUntilVisible, tapTab, tapUntil } from './support.ts';

const shotsDir = process.env.SHOTS_DIR ?? '';
const shot = (name: string) => {
  if (shotsDir) execFileSync('xcrun', ['simctl', 'io', process.env.E2E_IOS_DEVICE!, 'screenshot', `${shotsDir}/${name}.png`], { stdio: 'ignore' });
};

test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

/** Opens 记一笔 on a fresh copy of the sample ledger. */
async function openEntry(device: Device, screen: Screen) {
  await openLocal(device);
  const sample = screen.getByTestId('local-ledger-open-sample');
  await expect(sample).toBeVisible({ timeout: 15_000 });
  await sample.tap();
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 40_000 });
  await tapTab(screen, '流水');
  await tapUntil(screen.getByTestId('transaction-create-local'), async () => (await screen.getByTestId('manual-entry-amount').count()) > 0, 5_000);
}

async function type(screen: Screen, keys: string) {
  for (const key of keys) {
    const name = key === '+' ? 'plus' : key === '-' ? 'minus' : key;
    await screen.getByTestId(`manual-entry-key-${name}`).tap();
  }
}

const amount = (screen: Screen) => screen.getByTestId('manual-entry-amount');
const save = (screen: Screen) => screen.getByTestId('transaction-edit-save');
const written = (screen: Screen) => screen.getByTestId('bookkeeping-file-diff').first();

/** Writes the entry and waits for the page to close over 流水. */
async function confirm(screen: Screen) {
  await screen.getByTestId('bookkeeping-confirm-save').tap();
  await expect(save(screen)).toHaveCount(0, { timeout: 30_000 });
}

test('an expense typed as a sum is checked, reviewed and written', async ({ device, screen }) => {
  await openEntry(device, screen);
  shot('home-empty');
  // Nothing to save yet: the page says so and stays.
  await save(screen).tap();
  await expect(screen.getByText('请输入有效金额')).toBeVisible();

  await type(screen, '32+6.5');
  await expect(save(screen)).toHaveAccessibleName('等于');
  shot('sum');
  await save(screen).tap();
  await expect(amount(screen)).toHaveAccessibleName('金额 38.5 CNY');
  await screen.getByTestId('manual-entry-category-Expenses:Food:Meals').tap();
  await screen.getByTestId('manual-entry-from').tap();
  await expect(screen.getByTestId('manual-entry-all-accounts')).toBeVisible();
  shot('from');
  await screen.getByTestId('manual-entry-account-Assets:CN:Alipay:Balance').tap();
  await screen.getByTestId('manual-entry-to').tap();
  shot('home');

  await screen.getByTestId('manual-entry-note').tap();
  await screen.getByTestId('manual-entry-payee').fill('港');
  await expect(screen.getByTestId(/^manual-entry-merchant-/).first()).toBeVisible();
  shot('note');
  await replaceText(screen.getByTestId('manual-entry-payee'), '示例面馆');
  await screen.getByTestId('manual-entry-narration').fill('午饭');
  await tapUntil(screen.getByTestId('manual-entry-note-done'), () => screen.getByTestId('manual-entry-note').isVisible());
  await expect(screen.getByTestId('manual-entry-note')).toHaveAccessibleName(/示例面馆 · 午饭/);

  await save(screen).tap();
  await expect(screen.getByText('账本校验通过')).toBeVisible({ timeout: 30_000 });
  await expect(written(screen)).toContainText('Expenses:Food:Meals');
  await expect(written(screen)).toContainText('Assets:CN:Alipay:Balance');
  shot('confirm');
  // Going back keeps the draft, and it can be saved again.
  await screen.getByTestId('bookkeeping-confirm-back').tap();
  await expect(amount(screen)).toHaveAccessibleName('金额 38.5 CNY');
  await save(screen).tap();
  await confirm(screen);
  await expect(screen.getByText('示例面馆').first()).toBeVisible({ timeout: 15_000 });
});

test('a split gives its last item the remainder', async ({ device, screen }) => {
  await openEntry(device, screen);
  await screen.getByTestId('manual-entry-category-Expenses:Food:Meals').tap();
  await type(screen, '128');
  await screen.getByTestId('manual-entry-split').tap();
  await type(screen, '86');
  await expect(screen.getByTestId('manual-entry-item-amount-1')).toContainText('42.00');
  shot('split');
  // 下一项 asks where the remainder goes.
  await save(screen).tap();
  await expect(screen.getByTestId(/^account-choice-frequent-Expenses:/).first()).toBeVisible();
  shot('picker-categories');
  await screen.getByTestId('account-choice-family-account').tap();
  const friends = screen.getByTestId('account-choice-Assets:Receivable:Friends');
  shot('picker-accounts');
  await swipeUntilVisible(screen, friends, 'up', 12);
  await friends.tap();
  await expect(screen.getByTestId('manual-entry-item-1')).toContainText(/Friends|朋友/);
  // Opened again, the picker is at the current choice, far down the page.
  const item = screen.getByTestId('manual-entry-item-1');
  const search = screen.getByTestId('account-choice-search');
  const fund = screen.getByTestId('account-choice-Assets:CN:HousingFund');
  await item.tap();
  await search.fill('HousingFund');
  await tapUntil(fund, async () => (await search.count()) === 0);
  await item.tap();
  await expect(fund).toBeInViewport();
  shot('picker-again');
  await search.fill('Receivable:Friends');
  await tapUntil(friends, async () => (await search.count()) === 0);
  shot('split-done');
  await save(screen).tap();
  await expect(written(screen)).toContainText('Assets:Receivable:Friends', { timeout: 30_000 });
  await expect(written(screen)).toContainText('42');
  shot('split-confirm');
  await confirm(screen);
});

test('a transfer swaps its sides and carries over to the postings', async ({ device, screen }) => {
  await openEntry(device, screen);
  await screen.getByTestId('manual-entry-kind-income').tap();
  await type(screen, '500');
  shot('income');
  await screen.getByTestId('manual-entry-kind-transfer').tap();
  await expect(amount(screen)).toHaveAccessibleName('金额 500 CNY');
  await screen.getByTestId('manual-entry-to').tap();
  // 全部账户 finds the same account by name.
  await screen.getByTestId('manual-entry-all-accounts').tap();
  await screen.getByTestId('account-choice-search').fill('wechat');
  const wechat = screen.getByTestId('account-choice-Assets:CN:Wechat:Balance');
  await expect(wechat).toBeVisible();
  shot('picker-search');
  await tapUntil(wechat, async () => (await screen.getByTestId('account-choice-search').count()) === 0);
  await screen.getByRole('button', '对调转出和转入账户').tap();
  shot('transfer');

  await openPostings(screen);
  await expect(screen.getByTestId('transaction-edit-posting-amount-0')).toHaveValue('500');
  await expect(screen.getByTestId('transaction-edit-posting-amount-1')).toHaveValue('-500');
  // The account picked as the destination pays after the swap.
  await expect(screen.getByTestId('transaction-edit-posting-account-1')).toContainText('Assets:CN:Wechat:Balance');
  await expect(screen.getByText('已配平')).toBeVisible();
  shot('postings');
  await screen.getByTestId('manual-entry-keypad').tap();
  await expect(amount(screen)).toHaveAccessibleName('金额 500 CNY');

  // An edited draft asks before it is thrown away.
  await screen.getByTestId('transaction-edit-cancel').tap();
  await screen.getByTestId('transaction-edit-discard').first().tap();
  await expect(save(screen)).toHaveCount(0);
});
