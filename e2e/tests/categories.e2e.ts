// The 分类管理 page (更多 → 分类管理): its card list, search, 支出 / 收入 switch,
// empty state and the 新建分类 sheet, on a fresh local ledger.
//
// SHOTS_DIR=<dir> also saves screenshots of each page, to compare a change
// against its design by eye; CI leaves it unset.
import { execFileSync } from 'node:child_process';
import { expect } from 'e2e';
import type { Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { dismissOpenInAlert, scrollClearOfTabBar, swipeUntilVisible, tapTab, tapUntil } from './support.ts';

const shotsDir = process.env.SHOTS_DIR ?? '';
const shot = (name: string) => {
  if (shotsDir) execFileSync('xcrun', ['simctl', 'io', process.env.E2E_IOS_DEVICE!, 'screenshot', `${shotsDir}/${name}.png`], { stdio: 'ignore' });
};

test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

/** 更多 → 分类管理, from a ledger's overview. */
async function openCategories(screen: Screen) {
  await tapTab(screen, '更多');
  const entry = screen.getByTestId('more-categories');
  await swipeUntilVisible(screen, entry, 'up', 6);
  await scrollClearOfTabBar(screen, entry, 3);
  // A tap while the swipe still scrolls only stops the page.
  await tapUntil(entry, async () => (await screen.getByTestId('categories-list').count()) > 0, 3_000);
  await expect(screen.getByTestId('categories-list')).toBeVisible({ timeout: 10_000 });
}

test('分类管理 adds a category, searches and switches between 支出 and 收入', async ({ device, screen }) => {
  await openLocal(device);
  await createEmptyLedger(screen);
  await openCategories(screen);
  shot('categories');

  // Both kinds are one tap away; the page opens on 支出.
  const income = screen.getByTestId('category-kind-Income');
  const expense = screen.getByTestId('category-kind-Expenses');
  await expect(expense).toBeVisible();
  await expect(income).toBeVisible();

  // A search with no match says so, and its clear button empties the field.
  const search = screen.getByTestId('category-search');
  await search.fill('不存在的分类名');
  await expect(screen.getByText('未找到匹配的分类。')).toBeVisible();
  await expect(screen.getByTestId('category-empty-add')).toHaveCount(0);
  // The keyboard can still move the field just after typing.
  await tapUntil(screen.getByRole('button', '清除搜索'), async () => (await screen.getByText('未找到匹配的分类。').count()) === 0);
  await expect(screen.getByText('未找到匹配的分类。')).toHaveCount(0);

  // 新建分类: a custom name becomes a category under 餐饮美食 and shows on its card.
  await screen.getByTestId('category-add').tap();
  const custom = screen.getByTestId('category-add-custom');
  await expect(custom).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByTestId('category-add-parent')).toBeVisible();
  await tapUntil(custom, async () => (await screen.getByTestId('category-add-name').count()) > 0);
  await screen.getByTestId('category-add-name').fill('私教课');
  shot('categories-add');
  await tapUntil(screen.getByTestId('category-add-save'), async () => (await screen.getByTestId('category-add-save').count()) === 0);
  await expect(screen.getByText('私教课')).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByTestId(/^category-row-Expenses:/).first()).toBeVisible();
  shot('categories-added');

  // Search finds it by its name; 收入 does not list it.
  await search.fill('私教');
  await expect(screen.getByText('私教课')).toBeVisible();
  await income.tap();
  await expect(screen.getByText('私教课')).toHaveCount(0);
  await expect(screen.getByTestId(/^category-row-Expenses:/)).toHaveCount(0);
});

test('分类管理 stays usable at the largest accessibility text size', async ({ device, screen }) => {
  await openLocal(device, { args: ['-UIPreferredContentSizeCategoryName', 'UICTContentSizeCategoryAccessibilityXXXL'] });
  await createEmptyLedger(screen);
  await openCategories(screen);
  shot('categories-xxxl');
  // The search field, the kind switch and the add button all stay on screen.
  await expect(screen.getByTestId('category-search')).toBeVisible();
  await expect(screen.getByTestId('category-kind-Expenses')).toBeVisible();
  await expect(screen.getByTestId('category-add')).toBeVisible();
});
