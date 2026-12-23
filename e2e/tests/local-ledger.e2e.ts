// Port of App/LedgerMobile/UITests/LocalLedgerUITests.swift.
//
// Not ported, kept in XCUITest: testWidgetAgentLinkLandsOnAssistantWithoutOverview
// and testFirstDrawerOpenAfterLockedColdLaunchIsNotRedacted cold-launch the app
// from a link, and e2e opens a link without the launch arguments that select
// the test sandbox; testPadAgentHistoryIsOneLeftPanelBesideTheSidebar needs an
// iPad simulator.
import { expect } from 'e2e';
import type { Locator, Screen } from 'e2e';

type Device = { isKeyboardShown(): Promise<boolean>; viewport(): Promise<{ width: number; height: number }> };
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, createLedgerFromMenu, openLocal, relaunch, revealLedgerSetupMenu } from './local.ts';
import { dismissOpenInAlert, backButton, openAppLink, openPostings, replaceText, scrollClearOfTabBar, swipeUntilVisible, tabLocator, tapTab, tapUntil } from './support.ts';

// An alert an earlier test left up would block this file's launches.
test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

const quickSearch = (screen: Screen) => screen.getByTestId('transaction-quick-search');
const rows = (screen: Screen) => screen.getByTestId(/^transaction-row-/);
const detailTitle = (screen: Screen) => screen.getByText('交易详情').first();

/** 流水, tapped again if the first tap after creating the ledger was lost. */
async function openTransactions(screen: Screen) {
  await tapTab(screen, '流水');
  try {
    await expect(quickSearch(screen)).toBeVisible({ timeout: 3_000 });
  } catch {
    await tapTab(screen, '流水');
  }
  await expect(quickSearch(screen)).toBeVisible({ timeout: 10_000 });
}

/** Closes the posting editor's keyboard with the 完成 above it, which `dismissKeyboard` does not always do here. */
async function closeKeyboard(device: Device, screen: Screen) {
  if (!(await device.isKeyboardShown())) return;
  await tapUntil(screen.getByTestId('transaction-edit-keyboard-done'), async () => !(await device.isKeyboardShown()));
  await expect.poll(() => device.isKeyboardShown()).toBe(false);
}

/** Confirms the checked entry and waits for the editor sheet to close over 流水. */
async function confirmSave(screen: Screen) {
  await screen.getByTestId('bookkeeping-confirm-save').tap();
  await expect(screen.getByTestId('bookkeeping-confirm-save')).toHaveCount(0, { timeout: 30_000 });
  await expect(screen.getByTestId('transaction-edit-save')).toHaveCount(0, { timeout: 30_000 });
  await expect(quickSearch(screen)).toBeVisible({ timeout: 30_000 });
}

/** Swipes a row from its trailing edge leftwards, to its trailing actions. */
async function swipeRowLeft(screen: Screen, row: Locator) {
  const box = (await row.boundingBox())!;
  const y = box.y + box.height / 2;
  await screen.swipe({ from: { x: '95%', y }, to: { x: '30%', y }, duration: 300 });
}

/** Adds a 12.34 transaction to `payee` through the local editor and confirms it. */
async function addTransaction(device: Device, screen: Screen, payee: string) {
  await screen.getByTestId('transaction-create-local').tap();
  await openPostings(screen);
  await screen.getByTestId('transaction-edit-payee').fill(payee);
  for (const [row, amount] of [[0, '12.34'], [1, '-12.34']] as const) {
    await closeKeyboard(device, screen);
    // The amount rows start below the fold.
    const field = screen.getByTestId(`transaction-edit-posting-amount-${row}`);
    for (let i = 0; i < 4; i++) {
      const box = await field.boundingBox();
      if (box && box.y > 80 && box.y + box.height < (await device.viewport()).height * 0.7) break;
      await screen.swipe({ from: { x: '50%', y: '70%' }, to: { x: '50%', y: '40%' }, duration: 250 });
    }
    await replaceText(field, amount);
  }
  await closeKeyboard(device, screen);
  await screen.getByTestId('transaction-edit-save').tap();
  await expect(screen.getByTestId('bookkeeping-confirm-save')).toBeVisible({ timeout: 30_000 });
}

async function seedPaginationLedger(screen: Screen) {
  await screen.getByTestId('test-import-pagination-ledger').tap();
  await expect(screen.getByTestId('pagination-fixture-ready').or(screen.getByText('pagination-fixture-ready')).first())
    .toBeAttached({ timeout: 30_000 });
}

test('overview pull to refresh keeps expense ranking', async ({ device, screen }) => {
  await openLocal(device, { args: ['--pagination-ui-testing'] });
  await seedPaginationLedger(screen);
  // The expense ranking sits below the fold: scroll to it, back to the top to
  // pull, and to it again after each refresh.
  const percentage = screen.getByText('100.0%').first();
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 20_000 });
  await swipeUntilVisible(screen, percentage, 'up', 6);
  await expect(percentage).toBeVisible({ timeout: 20_000 });
  for (let i = 0; i < 3; i++) {
    await swipeUntilVisible(screen, screen.getByText('财务概览'), 'down', 6);
    await screen.swipe({ from: { x: '50%', y: '30%' }, to: { x: '50%', y: '75%' }, duration: 300 });
    await swipeUntilVisible(screen, percentage, 'up', 6);
    await expect(percentage).toBeVisible({ timeout: 10_000 });
    await expect(screen.getByText('所选范围暂无支出')).toHaveCount(0);
    await expect(screen.getByText(/CancellationError/)).toHaveCount(0);
  }
});

test('292 transactions scroll loads every row without jumping', async ({ device, screen }) => {
  await openLocal(device, { args: ['--pagination-ui-testing'] });
  await seedPaginationLedger(screen);
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 30_000 });
  await openTransactions(screen);
  // The 全部 filter carries the count.
  await expect(screen.getByRole('button', '全部、292')).toBeVisible();
  // The newest row leads the list.
  await expect(screen.getByTestId('transaction-row-4')).toBeVisible();
  expect((await rows(screen).first().boundingBox())!.y).toBe((await screen.getByTestId('transaction-row-4').boundingBox())!.y);

  // Scroll forward. The next windows are read ahead of the scroll, so rows
  // must keep growing and the list must end on 已全部加载.
  const footnote = screen.getByText(/已全部加载/).first();
  let sawSecondWindow = false;
  for (let i = 0; i < 90 && !(await footnote.isVisible()); i++) {
    await screen.swipe({ from: { x: '50%', y: '80%' }, to: { x: '50%', y: '15%' }, duration: 120 });
    if (await screen.getByText(/^Pagination 1\d\d$/).first().isVisible()) sawSecondWindow = true;
  }
  await expect(footnote).toBeVisible({ timeout: 20_000 });
  expect(sawSecondWindow, 'scrolling must append the next window instead of replacing rows').toBe(true);
  await expect(screen.getByText(/Pagination 292/).first()).toBeVisible();
  await expect(screen.getByTestId('transaction-load-more')).toHaveCount(0);

  // The appended windows are cumulative: scrolling back reaches the original first row.
  const top = screen.getByTestId('transaction-row-4');
  for (let i = 0; i < 90 && !(await top.isVisible()); i++) {
    await screen.swipe({ from: { x: '50%', y: '20%' }, to: { x: '50%', y: '85%' }, duration: 120 });
  }
  await expect(top).toBeVisible();

  await screen.getByTestId('transaction-actions').tap();
  await screen.getByTestId('transaction-storage').tap();
  await expect(screen.getByText('存储与同步').first()).toBeVisible();
  await screen.getByRole('button', '完成').tap();
  await screen.getByTestId('transaction-actions').tap();
  await screen.getByTestId('transaction-tag-selection').tap();
  await expect(screen.getByTestId(/^transaction-select-row-/).first()).toBeVisible();
  await screen.getByRole('button', '完成多选').tap();
  await rows(screen).first().tap();
  await expect(detailTitle(screen)).toBeVisible();
  await expect(screen.getByText('正在读取交易')).toHaveCount(0);
  await screen.getByRole('button', /DailySpendingAccount/).first().tap();
  await expect(screen.getByText('资金分录').first()).toBeVisible();
  await expect(screen.getByText('Assets:Bank:International:DailySpendingAccount')).toBeVisible();
});

test('slow local unlock keeps one launch surface', async ({ device, screen }) => {
  const launch = await openLocal(device);
  await createEmptyLedger(screen);
  await device.openApp('com.qiaoborui.ledger', {
    relaunch: true,
    launchArguments: [...launch.launchArguments, '--env', 'LEDGER_TEST_UNLOCK_DELAY=10'],
  });
  // The old privacy splash must not replace the new launch while authentication is pending.
  // Only the new launch's cover may carry that text, no second splash.
  // The engine's first read of a relaunched app alone takes over 2 s; 8 s is
  // still inside the 10 s the unlock is held for.
  await expect(screen.getByTestId('ledger-privacy-cover')).toBeAttached({ timeout: 8_000 });
  await expect(screen.getByText(/敏感数据已隐藏/)).toHaveCount(1);
  await expect(tabLocator(screen, '概览'), 'protected content stays inaccessible during authentication').toHaveCount(0);
  await expect(screen.getByTestId('ledger-privacy-cover')).toBeAttached();
  await expect(screen.getByTestId('local-ledger-create')).toHaveCount(0);
  await expect(screen.getByRole('button', '选择其他账本')).toHaveCount(0);
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 30_000 });
});

test('local restart does not show passive loading cards', { tags: ['smoke'] }, async ({ device, screen }) => {
  const launch = await openLocal(device);
  await createEmptyLedger(screen);
  await relaunch(device, launch);
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 30_000 });
  await expect(screen.getByText('正在加载概览汇总…')).toHaveCount(0);
  await expect(screen.getByText('流水统计加载中…')).toHaveCount(0);
  await tapTab(screen, '流水');
  await expect(quickSearch(screen)).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByText('正在读取流水')).toHaveCount(0);
  await expect(screen.getByText('统计中…')).toHaveCount(0);
});

/**
 * A new local ledger with one 12.34 transaction to `payee`, on 流水; returns
 * its row. Each context-action test starts from its own ledger, so one that
 * fails leaves the others to run, and a retry repeats only its own steps.
 */
async function ledgerWithOneTransaction(device: Device & Parameters<typeof openLocal>[0], screen: Screen, payee: string) {
  await openLocal(device);
  await createEmptyLedger(screen);
  await openTransactions(screen);
  await addTransaction(device, screen, payee);
  await confirmSave(screen);
  // 已记账 covers the header for three seconds after the save. The banner takes
  // no touches, but a tap at the toolbar's coordinates while it is up is still
  // an unstable test, so wait until the page is settled.
  await expect(screen.getByTestId('ledger-save-toast')).toHaveCount(0, { timeout: 15_000 });
  const row = screen.getByText(payee).first();
  await expect(row).toBeVisible({ timeout: 10_000 });
  return row;
}

/** 流水's selection mode with the first row selected. */
async function selectFirstRow(screen: Screen) {
  await screen.getByTestId('transaction-actions').tap();
  await screen.getByTestId('transaction-tag-selection').tap();
  await screen.getByTestId(/^transaction-select-row-/).first().tap();
}

test('local context menu and detail editors cancel, then an edit commits', async ({ device, screen }) => {
  const row = await ledgerWithOneTransaction(device, screen, 'Synthetic context action');
  const cancel = screen.getByRole('button', '取消').first();

  for (const action of ['edit', 'tags', 'delete']) {
    await row.longPress({ duration: 1000 });
    await screen.getByTestId(`transaction-context-${action}`).first().tap();
    const control = action === 'edit' ? cancel
      : screen.getByTestId(action === 'tags' ? 'transaction-bulk-tag-input' : 'transaction-delete-confirm');
    await expect(control).toBeVisible({ timeout: 15_000 });
    await cancel.tap();
    await expect(control).toHaveCount(0);
  }

  // The detail screen also hydrates and prepares fresh authority; opening and
  // cancelling either editor must not revoke a later action.
  await row.tap();
  await expect(detailTitle(screen)).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByText('正在读取交易')).toHaveCount(0);
  const edit = screen.getByTestId('transaction-edit');
  await expect(edit).toBeEnabled({ timeout: 15_000 });
  await edit.tap();
  await expect(cancel).toBeVisible({ timeout: 15_000 });
  await cancel.tap();
  await expect(cancel).toHaveCount(0);
  await screen.getByTestId('transaction-delete').tap();
  await expect(screen.getByTestId('transaction-delete-confirm')).toBeVisible({ timeout: 15_000 });
  await cancel.tap();
  await expect(screen.getByTestId('transaction-delete-confirm')).toHaveCount(0);
  await edit.tap();
  await openPostings(screen);
  await replaceText(screen.getByTestId('transaction-edit-payee'), 'Synthetic action edited');
  await closeKeyboard(device, screen);
  await screen.getByTestId('transaction-edit-save').tap();
  await expect(detailTitle(screen)).toBeHidden({ timeout: 30_000 });
  const editedRow = screen.getByText('Synthetic action edited').first();
  await expect(editedRow).toBeVisible({ timeout: 15_000 });
});

test('local swipe edit cancels and a selection exports as text', async ({ device, screen }) => {
  const row = await ledgerWithOneTransaction(device, screen, 'Synthetic swipe action');
  const cancel = screen.getByRole('button', '取消').first();

  // Swipe actions use the same exact-source authority, not a summary draft.
  await swipeRowLeft(screen, row);
  await screen.getByRole('button', '编辑').first().tap();
  await expect(cancel).toBeVisible({ timeout: 15_000 });
  await cancel.tap();
  await expect(cancel).toHaveCount(0);

  await selectFirstRow(screen);
  // Held at the button's centre, as the XCUITest did: closed tab menus overlap
  // it, so an element press finds no touch point the button owns (CALL-19).
  const shareBox = (await screen.getByTestId('transaction-batch-share').boundingBox())!;
  const shareCentre = { x: shareBox.x + shareBox.width / 2, y: shareBox.y + shareBox.height / 2 };
  await screen.swipe({ from: shareCentre, to: shareCentre, duration: 1000 });
  await screen.getByRole('button', '导出完整文字文件').first().tap();
  const exportShare = screen.getByTestId('transaction-text-export-share');
  await expect(exportShare).toBeVisible({ timeout: 20_000 });
  await expect(screen.getByText(/共 1 笔/).first()).toBeVisible();
  await screen.getByRole('button', '完成').first().tap();
  await expect(exportShare).toHaveCount(0);
});

test('local bulk tag reaches the event report and global search', async ({ device, screen }) => {
  const row = await ledgerWithOneTransaction(device, screen, 'Synthetic tagged action');
  await selectFirstRow(screen);
  await screen.getByRole('button', '添加标签').tap();
  const tagInput = screen.getByTestId('transaction-bulk-tag-input');
  await expect(tagInput).toBeVisible({ timeout: 15_000 });
  await tagInput.fill('synthetic-reviewed');
  // Typing adds the 将应用 row above the button and moves it down; tap it once
  // it has settled, and again if the first tap landed on its old place.
  const apply = screen.getByTestId('transaction-bulk-tag-apply');
  await expect(apply).toHaveAccessibleName('应用 1 个标签');
  await apply.tap();
  const closed = await expect(tagInput).toHaveCount(0, { timeout: 3_000 }).then(() => true, () => false);
  if (!closed && (await apply.isVisible())) await apply.tap();
  await expect(tagInput).toHaveCount(0, { timeout: 30_000 });
  await expect(screen.getByText('已验证，并为 1 条交易添加标签。')).toBeVisible({ timeout: 10_000 });

  await screen.getByTestId('transaction-actions').tap();
  await screen.getByRole('button', '事件与项目核算').first().tap();
  const event = screen.getByTestId('event-tag-summary-synthetic-reviewed');
  await expect(event).toBeVisible({ timeout: 20_000 });
  await event.tap();
  await expect(screen.getByTestId('event-report-count')).toHaveAccessibleName('1 笔流水', { timeout: 20_000 });
  await expect(screen.getByTestId('event-report-page')).toBeAttached({ timeout: 20_000 });
  const eventRow = screen.getByTestId(/^event-report-row-/).first();
  await scrollClearOfTabBar(screen, eventRow);
  await eventRow.tap();
  await expect(detailTitle(screen)).toBeVisible({ timeout: 10_000 });
  await backButton(screen).tap();
  await expect(screen.getByTestId('event-report-count')).toBeVisible({ timeout: 15_000 });
  await screen.getByTestId('event-report-export-menu').tap();
  await screen.getByRole('button', '导出完整 Markdown 文件').tap();
  const eventFile = screen.getByTestId('event-report-file-share');
  await expect(eventFile).toBeVisible({ timeout: 20_000 });
  await screen.getByRole('button', '完成').first().tap();
  await expect(eventFile).toHaveCount(0);
  await backButton(screen).tap();
  await screen.getByRole('button', '关闭').first().tap();

  // Native global search uses complete metadata candidates; drill-down must
  // survive refresh. On a local ledger search opens from 更多.
  await expect(tabLocator(screen, 'Pilot')).toBeVisible();
  await tapTab(screen, '更多');
  await screen.getByTestId('more-search').tap();
  const search = screen.getByRole('textbox', '搜索整个账本').or(screen.getByRole('searchbox')).first();
  await search.fill('synthetic');
  const searchRow = rows(screen).first();
  await expect(searchRow).toBeVisible({ timeout: 20_000 });
  await searchRow.tap();
  await expect(detailTitle(screen)).toBeVisible({ timeout: 10_000 });
  await backButton(screen).tap();
  const tagLink = screen.getByTestId('global-search-tag-synthetic-reviewed');
  await expect(tagLink).toBeVisible({ timeout: 15_000 });
  await tagLink.tap();
  await expect(screen.getByText('#synthetic-reviewed').first()).toBeVisible({ timeout: 10_000 });
  await expect(row).toBeVisible({ timeout: 15_000 });
  await backButton(screen).tap();
});

test('local account history and widget day reach the transaction, and a delete commits', async ({ device, screen }) => {
  const row = await ledgerWithOneTransaction(device, screen, 'Synthetic linked action');

  await openAppLink(device, screen, 'ledger://accounts?account=Assets%3ABank&currency=CNY', screen.getByText(/ 笔$/).first());
  // Account history is an infinite-scroll list: no page buttons.
  await expect(screen.getByText(/ 笔$/).first()).toBeVisible({ timeout: 20_000 });
  await expect(screen.getByTestId('account-history-previous')).toHaveCount(0);
  await expect(screen.getByTestId('account-history-page')).toHaveCount(0);
  await expect(screen.getByTestId('account-balance-trend-chart')).toBeAttached({ timeout: 20_000 });
  await screen.getByTestId('account-reconcile').first().tap();
  await expect(screen.getByTestId('reconciliation-card-Assets:Bank').first()).toBeAttached({ timeout: 20_000 });
  await screen.getByRole('button', '取消').first().tap();
  await expect(screen.getByTestId('reconciliation-card-Assets:Bank').first()).toHaveCount(0, { timeout: 10_000 });
  const accountRow = screen.getByTestId(/^account-history-row-/).first();
  await expect(accountRow).toBeAttached({ timeout: 10_000 });
  // From above the trend chart, which keeps a drag that starts on it.
  await screen.swipe({ from: { x: '50%', y: '45%' }, to: { x: '50%', y: '15%' }, duration: 250 });
  await scrollClearOfTabBar(screen, accountRow);
  await accountRow.tap();
  await expect(detailTitle(screen)).toBeVisible({ timeout: 10_000 });
  await backButton(screen).tap();
  await expect(screen.getByText(/ 笔$/).first()).toBeVisible({ timeout: 15_000 });

  await tapTab(screen, '流水');
  await expect(row).toBeVisible({ timeout: 15_000 });
  const day = new Date().toLocaleDateString('sv-SE');
  await openAppLink(device, screen, `ledger://transactions?date=${day}`, screen.getByTestId('day-sheet-title'));
  // One page of rows: no pager, and the total comes from the full-day summary.
  await expect(screen.getByTestId('day-sheet-total')).toBeVisible({ timeout: 20_000 });
  await expect(screen.getByTestId('widget-day-page')).toHaveCount(0);
  await rows(screen).first().tap();
  await expect(detailTitle(screen)).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByTestId('transaction-edit')).toHaveCount(0);
  await backButton(screen).tap();
  await screen.getByTestId('day-sheet-close').tap();

  await openTransactions(screen);
  await expect(row).toBeVisible({ timeout: 15_000 });
  await row.longPress({ duration: 1000 });
  await screen.getByTestId('transaction-context-delete').first().tap();
  const confirm = screen.getByTestId('transaction-delete-confirm');
  await confirm.tap();
  await expect(confirm).toHaveCount(0, { timeout: 30_000 });
  await expect(row).toHaveCount(0, { timeout: 15_000 });
});

test('local pending inbox hydrates payee, cancel, reopen and commit', async ({ device, screen }) => {
  await openLocal(device, { args: ['--pending-ui-testing'] });
  await createEmptyLedger(screen);
  await openTransactions(screen);
  // A generic payee with blank narration counts as missing-payee in the inbox.
  await addTransaction(device, screen, '商户');
  await confirmSave(screen);
  await screen.getByTestId('test-open-pending-inbox').tap();
  await expect(screen.getByTestId('pending-inbox-total')).toHaveAccessibleName('1 笔待办', { timeout: 20_000 });
  const edit = screen.getByTestId(/^pending-edit-payee-/).first();
  await edit.tap();
  const input = screen.getByTestId('pending-payee-input');
  await expect(input).toBeVisible({ timeout: 15_000 });
  await screen.getByRole('button', '取消').first().tap();
  await expect(input).toHaveCount(0);
  await edit.tap();
  await replaceText(input, 'Synthetic pending resolved');
  await screen.getByRole('button', '保存').first().tap();
  await expect(input).toHaveCount(0, { timeout: 30_000 });
  await expect(screen.getByText('账本全部整理完毕！')).toBeVisible({ timeout: 20_000 });
  await screen.getByRole('button', '关闭').first().tap();
  await expect(screen.getByText('Synthetic pending resolved').first()).toBeVisible({ timeout: 15_000 });
});

test('create offline ledger, add a transaction and restart', async ({ device, screen }) => {
  const launch = await openLocal(device);
  await revealLedgerSetupMenu(screen);
  await expect(screen.getByPlaceholder('https://ledger.example.com')).toHaveCount(0);
  await createLedgerFromMenu(screen);
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 30_000 });
  await openTransactions(screen);
  await addTransaction(device, screen, 'Offline coffee');
  await expect(screen.getByText('账本校验通过')).toBeVisible();
  await confirmSave(screen);
  await expect(screen.getByText('Offline coffee').first()).toBeVisible({ timeout: 10_000 });
  await relaunch(device, launch);
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 30_000 });
  await tapTab(screen, '流水');
  await expect(screen.getByText('Offline coffee').first()).toBeVisible({ timeout: 10_000 });
});
