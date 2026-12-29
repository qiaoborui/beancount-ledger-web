// Port of the editing, import and chart tests of
// App/LedgerMobile/UITests/LedgerMobileUITests.swift (iPhone only; the
// XCUITest class's iPad branches, screenshot captures and timing attachments
// are left out).
import { expect } from 'e2e';
import type { Locator, Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { dismissOpenInAlert,
  BUNDLE, backButton, launchArguments, replaceText, scrollClearOfTabBar, swipeUntilVisible, tabLocator, tapTab, tapUntil, openPostings,
} from './support.ts';

// An alert an earlier test left up would block this file's launches.
test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

type Device = {
  isKeyboardShown(): Promise<boolean>;
  viewport(): Promise<{ width: number; height: number }>;
  openApp(app: string, options?: { relaunch?: boolean; launchArguments?: readonly string[] }): Promise<void>;
};

const overviewTitle = (screen: Screen) => screen.getByText('财务概览').first();
const row88 = (screen: Screen) => screen.getByTestId('transaction-row-88').first();
const moreList = (screen: Screen) => screen.getByTestId('more-list');
const reviewTitle = (screen: Screen) => screen.getByText('核对交易').first();
/** The list's own back button: a covered 返回上一页 of the page below also matches backButton. */
const reviewBack = (screen: Screen) => screen.getByTestId('核对交易').getByTestId('BackButton');

async function launch(device: Device, screen: Screen, extra: string[] = []) {
  await device.openApp(BUNDLE, { relaunch: true, launchArguments: [...launchArguments('UICTContentSizeCategoryL'), ...extra] });
  await expect(overviewTitle(screen)).toBeVisible({ timeout: 15_000 });
}

/** Selects a tab of the system bar and waits until it is the selected one. */
async function openTab(screen: Screen, name: string) {
  const tab = tabLocator(screen, name);
  for (let i = 0; i < 3; i++) {
    await tapTab(screen, name);
    if (await expect(tab).toBeSelected({ timeout: 3_000 }).then(() => true, () => false)) return;
  }
  await expect(tab).toBeSelected();
}

async function openMoreRow(screen: Screen, id: string, direction: 'up' | 'down' = 'up') {
  await expect(moreList(screen)).toBeVisible({ timeout: 5_000 });
  const entry = screen.getByTestId(id);
  await swipeUntilVisible(screen, entry, direction);
  await scrollClearOfTabBar(screen, entry);
  await entry.tap();
}

/** Opens the safe import, whose entries all have accounts: it starts on the page before writing. */
async function openImportSummary(screen: Screen) {
  await tapTab(screen, '更多');
  await openMoreRow(screen, 'more-imports');
  await expect(screen.getByText('可以写入了').first()).toBeVisible({ timeout: 8_000 });
}

/** The safe import's list of every entry. */
async function openImports(screen: Screen) {
  await openImportSummary(screen);
  // The import page is still coming up: a tap in its last moments is lost.
  await tapUntil(screen.getByTestId('import-open-list'), () => reviewTitle(screen).isVisible(), 2_500);
  await expect(reviewTitle(screen)).toBeVisible({ timeout: 4_000 });
}

/**
 * Scrolls the import review until `element` sits between the sticky header and
 * the commit bar, with short drags along the right edge so it does not
 * overshoot: both overlap rows that still read as on screen.
 */
async function revealAboveImportActions(screen: Screen, element: Locator) {
  const header = (await screen.getByTestId('核对交易').or(reviewTitle(screen)).first().boundingBox())!;
  const safeTop = header.y + header.height + 80;
  const safeBottom = (await screen.getByTestId('import-commit').boundingBox())!.y - 64;
  const centre = (safeTop + safeBottom) / 2;
  for (let i = 0; i < 10; i++) {
    let distance = -150;
    if (await element.isVisible()) {
      const box = (await element.boundingBox())!;
      if (box.y > safeTop && box.y + box.height < safeBottom) return;
      distance = Math.max(-150, Math.min(150, centre - (box.y + box.height / 2)));
    }
    await screen.swipe({ from: { x: '96%', y: centre }, to: { x: '96%', y: centre + distance }, duration: 400 });
  }
  const box = (await element.boundingBox())!;
  expect(box.y).toBeGreaterThan(safeTop);
  expect(box.y + box.height).toBeLessThan(safeBottom);
}

/**
 * Scrolls the import editor until `element` is above its 跳过 / 保存，下一条
 * bar, which overlaps the last fields. The drag starts mid-list: one from
 * inside the bar would fire 保存，下一条.
 */
async function revealAboveEditorBar(device: Device, screen: Screen, element: Locator) {
  // Lower the keyboard first: it covers the fields and focus can move to
  // another field after a 完成.
  const done = screen.getByTestId('import-edit-keyboard-done');
  for (let i = 0; i < 3 && (await device.isKeyboardShown()); i++) {
    if (await done.isVisible()) await done.tap();
    await expect.poll(() => device.isKeyboardShown(), { timeout: 2_000 }).toBe(false).catch(() => undefined);
  }
  const bar = screen.getByTestId('import-edit-save-next');
  const safeBottom = ((await bar.isVisible()) ? (await bar.boundingBox())!.y : (await device.viewport()).height) - 12;
  for (let i = 0; i < 6; i++) {
    if (await element.isVisible()) {
      const box = (await element.boundingBox())!;
      if (box.y > 100 && box.y + box.height < safeBottom) return;
    }
    await screen.swipe({ from: { x: '50%', y: '55%' }, to: { x: '50%', y: '35%' }, duration: 500 });
  }
  const box = (await element.boundingBox())!;
  expect(box.y + box.height).toBeLessThan(safeBottom);
}

/** Opens 查询 from 更多. It is the last row, partly under the floating tab bar. */
async function openBQLWorkbench(screen: Screen) {
  const workbench = screen.getByTestId('bql-workbench');
  await openMoreRow(screen, 'more-query');
  for (let i = 0; i < 2 && !(await workbench.isVisible()); i++) {
    const entry = screen.getByTestId('more-query');
    if (!(await entry.isVisible())) break;
    const box = (await entry.boundingBox())!;
    await entry.tap({ position: { x: box.width / 2, y: box.height * 0.25 } });
    await expect(workbench).toBeVisible({ timeout: 4_000 }).catch(() => undefined);
  }
  await expect(workbench).toBeVisible({ timeout: 10_000 });
}

/** A press-and-drag across the middle of a chart, as a finger reading values. */
async function dragAcrossChart(screen: Screen, chart: Locator) {
  const box = (await chart.boundingBox())!;
  const y = box.y + box.height * 0.54;
  await screen.swipe({ from: { x: box.x + box.width * 0.22, y }, to: { x: box.x + box.width * 0.72, y }, duration: 600 });
}

/** Scrolls by dragging along the left gutter, clear of the charts' own gestures. */
async function scrollUpThroughGutter(screen: Screen) {
  await screen.swipe({ from: { x: 8, y: '80%' }, to: { x: 8, y: '25%' }, duration: 300 });
}

test('compact tab bar can add, reorder and open a destination', async ({ device, screen }) => {
  await launch(device, screen);
  await tapTab(screen, '更多');
  await openMoreRow(screen, 'more-settings', 'down');
  const configuration = screen.getByTestId('settings-compact-tabs');
  await expect(configuration).toBeVisible({ timeout: 3_000 });
  await configuration.tap();
  await expect(screen.getByText('底部标签栏').first()).toBeVisible({ timeout: 5_000 });
  await expect(screen.getByText('已显示 3/3').first()).toBeVisible();
  await screen.getByTestId('compact-tab-remove-overview').tap();
  await expect(screen.getByText('已显示 2/3').first()).toBeVisible({ timeout: 3_000 });

  // The system labels reorder controls in the simulator's language.
  const handles = screen.getByRole('button', /^Reorder|重新排列|重新排序/);
  await expect(handles).toHaveCount(2);
  const accounts = screen.getByTestId('compact-tab-remove-accounts');
  const transactions = screen.getByTestId('compact-tab-remove-transactions');
  const top = async (locator: Locator) => (await locator.boundingBox())!.y;
  // After 概览 is removed the bar keeps the default order: 流水, then 账户.
  expect(await top(transactions)).toBeLessThan(await top(accounts));
  // Drag 账户's handle above 流水's; pair handles with rows by height.
  for (let i = 0; i < 3 && (await top(accounts)) > (await top(transactions)); i++) {
    const boxes = [(await handles.nth(0).boundingBox())!, (await handles.nth(1).boundingBox())!].sort((a, b) => a.y - b.y);
    const [upper, lower] = boxes.map((b) => ({ x: b.x + b.width / 2, y: b.y + b.height / 2 }));
    await screen.swipe({ from: lower!, to: { x: upper!.x, y: upper!.y - 10 }, duration: 1500 });
  }
  expect(await top(accounts)).toBeLessThan(await top(transactions));

  // Scroll down the middle: the reorder handles sit at the right edge, and a
  // drag that starts on one moves a row instead of the list.
  const addIncomeExpense = screen.getByTestId('compact-tab-add-incomeExpense');
  await swipeUntilVisible(screen, addIncomeExpense, 'up', 5, '50%');
  await addIncomeExpense.tap();
  await expect(screen.getByText('已显示 3/3').first()).toBeVisible({ timeout: 3_000 });
  await screen.getByTestId('compact-tab-save').tap();
  await screen.getByRole('button', '返回上一页').tap();
  await expect(screen.getByTestId('more-overview')).toBeVisible({ timeout: 3_000 });
  await expect(tabLocator(screen, '收支')).toBeVisible({ timeout: 3_000 });
  await expect(tabLocator(screen, '更多')).toBeVisible();
  await expect(screen.getByRole('tab', '概览')).toHaveCount(0);
  expect((await tabLocator(screen, '账户').boundingBox())!.x).toBeLessThan((await tabLocator(screen, '流水').boundingBox())!.x);

  await tapTab(screen, '收支');
  await expect(screen.getByText('收支分析').first()).toBeVisible({ timeout: 4_000 });
  await tapTab(screen, '更多');
  const overviewEntry = screen.getByTestId('more-overview');
  await expect(overviewEntry).toBeVisible({ timeout: 3_000 });
  await overviewEntry.tap();
  await expect(overviewTitle(screen)).toBeVisible({ timeout: 3_000 });
  await screen.getByRole('button', '返回上一页').tap();
  await expect(moreList(screen)).toBeVisible({ timeout: 3_000 });

  // The bar lives in UserDefaults: put the default tabs back before finishing.
  await openMoreRow(screen, 'more-settings', 'down');
  await screen.getByTestId('settings-compact-tabs').tap();
  await expect(screen.getByText('底部标签栏').first()).toBeVisible({ timeout: 5_000 });
  const reset = screen.getByTestId('compact-tab-reset');
  await swipeUntilVisible(screen, reset, 'up', 5, '50%');
  await reset.tap();
  await expect(screen.getByText('已显示 3/3').first()).toBeVisible({ timeout: 5_000 });
  await screen.getByTestId('compact-tab-save').tap();
  await expect(tabLocator(screen, '概览')).toBeVisible({ timeout: 10_000 });
});

test('import preview final row stays above the commit surface', async ({ device, screen }) => {
  await launch(device, screen, ['--safe-import-flow']);
  await openImports(screen);
  const lastEdit = screen.getByTestId('import-entry-edit-safe-import-2');
  await revealAboveImportActions(screen, lastEdit);
  await lastEdit.tap();
  await expect(screen.getByText('编辑交易').first()).toBeVisible({ timeout: 3_000 });
});

test('import preview lists the payment methods and maps one to an account', async ({ device, screen }) => {
  await launch(device, screen, ['--safe-import-flow']);
  await openImportSummary(screen);
  await screen.getByTestId('import-open-funding').tap();
  // Each payment method in the bill is a row; a wallet or card the ledger lacks
  // is created from here when the import is written.
  await expect(screen.getByTestId('import-funding-row-零钱')).toBeVisible({ timeout: 5_000 });
  await expect(screen.getByTestId('import-funding-row-银行卡')).toBeVisible({ timeout: 3_000 });
  await screen.getByTestId('import-funding-menu-银行卡').tap();
  const pick = screen.getByRole('button', '选择已有账户…').first();
  await expect(pick).toBeVisible({ timeout: 3_000 });
  await pick.tap();
  await expect(screen.getByText('选择付款账户').first()).toBeVisible({ timeout: 3_000 });
});

/** The import preview of the safe import flow, with the given failures. */
async function openImportPreview(device: Device, screen: Screen) {
  await launch(device, screen, ['--safe-import-flow', '--safe-import-block-index-baseline', '--safe-import-observe-commit',
    '--safe-import-fail-first-commit', '--safe-import-lose-success-response']);
  await openImports(screen);
}

const importCommit = (screen: Screen) => screen.getByTestId('import-commit');
const importEdit = (screen: Screen) => screen.getByTestId('import-entry-edit-safe-import-1');

test('import preview options, selection and batch tags', async ({ device, screen }) => {
  await openImportPreview(device, screen);

  // Picking the file parses it straight away; channel options are under 解析选项.
  await screen.getByTestId('import-parse-options').tap();
  await expect(screen.getByText('解析选项').first()).toBeVisible({ timeout: 3_000 });
  await screen.getByTestId('import-provider-menu').tap();
  await expect(screen.getByRole('button', '招商银行信用卡').first()).toBeVisible({ timeout: 2_000 });
  await expect(screen.getByRole('button', 'Gmail 自动账单')).toHaveCount(0);
  await screen.getByRole('button', '自动识别').first().tap();
  await screen.getByRole('button', '取消').first().tap();
  await expect(screen.getByTestId('import-provider-menu')).toHaveCount(0, { timeout: 3_000 });

  const commit = importCommit(screen);
  await expect(commit).toHaveAccessibleName('写入 2 条交易', { timeout: 3_000 });
  await expect(screen.getByTestId('import-preview-summary').first()).toBeAttached({ timeout: 3_000 });
  const toggle = screen.getByTestId('import-entry-toggle-safe-import-1');
  await revealAboveImportActions(screen, toggle);
  await toggle.tap();
  await expect(commit).toHaveAccessibleName('写入 1 条交易', { timeout: 3_000 });
  await expect(toggle).toHaveAccessibleName(/^包含/);
  await revealAboveImportActions(screen, toggle);
  await toggle.tap();
  await expect(commit).toHaveAccessibleName('写入 2 条交易', { timeout: 3_000 });

  // Batch edits act on the checked entries of the current filter.
  await screen.getByTestId('import-batch').tap();
  const bulkTag = screen.getByTestId('import-bulk-tag-input');
  await expect(bulkTag).toBeVisible({ timeout: 3_000 });
  await replaceText(bulkTag, 'travel dining');
  // The keyboard covers 添加标签 (a tap there types into the field): submit
  // with Return, which lowers it, and use the button only if that did not add.
  // Adding the tags empties the field.
  await bulkTag.press('Enter');
  if ((await bulkTag.inputValue()) !== '') {
    await tapUntil(screen.getByTestId('import-bulk-tag-add'), async () => (await bulkTag.inputValue()) === '');
  }
  await screen.getByTestId('import-batch-done').tap();
  await expect(screen.getByText('批量修改')).toHaveCount(0, { timeout: 3_000 });
  await expect(screen.getByText('#dining #learning').first()).toBeVisible({ timeout: 3_000 });

  // The batch's tags join the entry's own.
  const edit = importEdit(screen);
  await revealAboveImportActions(screen, edit);
  await edit.tap();
  await expect(screen.getByText('编辑交易').first()).toBeVisible({ timeout: 3_000 });
  const tags = screen.getByTestId('import-edit-tags');
  await revealAboveEditorBar(device, screen, tags);
  await expect(tags).toHaveValue('dining learning travel');
});

test('import preview edits are kept when the entry reopens', async ({ device, screen }) => {
  await openImportPreview(device, screen);
  await expect(importCommit(screen)).toHaveAccessibleName('写入 2 条交易', { timeout: 5_000 });

  const edit = importEdit(screen);
  await revealAboveImportActions(screen, edit);
  await edit.tap();
  await expect(screen.getByText('编辑交易').first()).toBeVisible({ timeout: 3_000 });
  const payee = screen.getByTestId('import-edit-payee');
  const narration = screen.getByTestId('import-edit-narration');
  const amount = screen.getByTestId('import-edit-amount');
  const tags = screen.getByTestId('import-edit-tags');
  const keyboardDone = screen.getByTestId('import-edit-keyboard-done');
  await replaceText(payee, '新城市书房');
  await replaceText(narration, '九月阅读计划');
  await keyboardDone.tap();
  await revealAboveEditorBar(device, screen, amount);
  await replaceText(amount, '368.50');
  await keyboardDone.tap();
  await revealAboveEditorBar(device, screen, tags);
  // Focus first and let the keyboard settle: the field switches to the ASCII
  // keyboard and the 跳过 / 保存，下一条 bar rises with it, and typing while
  // they still move was lost or failed in the engine, each try costing 10-25 s.
  await tags.tap();
  await expect.poll(() => device.isKeyboardShown(), { timeout: 5_000 }).toBe(true);
  await expect(tags).toBeFocused();
  await replaceText(tags, 'learning travel personal');
  await keyboardDone.tap();
  await expect(tags).toHaveValue('learning travel personal');
  await screen.getByTestId('import-edit-save').tap();

  await expect(screen.getByText('编辑交易')).toHaveCount(0, { timeout: 3_000 });
  await expect(reviewTitle(screen)).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByTestId('import-edit-saved-status').first()).toBeAttached({ timeout: 1_500 });
  await expect(screen.getByText('新城市书房').first()).toBeVisible({ timeout: 3_000 });
  await revealAboveImportActions(screen, edit);
  await edit.tap();
  await expect(screen.getByText('编辑交易').first()).toBeVisible({ timeout: 3_000 });
  await expect(payee).toHaveValue('新城市书房');
  await expect(narration).toHaveValue('九月阅读计划');
  await swipeUntilVisible(screen, tags, 'up');
  await expect(tags).toHaveValue('learning personal travel');
  await expect(amount).toHaveValue('368.50');
  const posting = screen.getByText('Expenses:Education:Books').first();
  await swipeUntilVisible(screen, posting, 'up');
  await expect(posting).toBeAttached();
  await expect(screen.getByText('368.50 CNY').first()).toBeAttached();
  await screen.getByRole('button', '取消').first().tap();
  await expect(reviewTitle(screen)).toBeVisible({ timeout: 3_000 });
});

test('import commit keeps the edits after a failed write and confirms a lost response', async ({ device, screen }) => {
  await openImportPreview(device, screen);
  const commit = importCommit(screen);
  await expect(commit).toHaveAccessibleName('写入 2 条交易', { timeout: 5_000 });
  const edit = importEdit(screen);
  await revealAboveImportActions(screen, edit);
  await edit.tap();
  await expect(screen.getByText('编辑交易').first()).toBeVisible({ timeout: 3_000 });
  await replaceText(screen.getByTestId('import-edit-payee'), '新城市书房');
  await screen.getByTestId('import-edit-keyboard-done').tap();
  await screen.getByTestId('import-edit-save').tap();
  await expect(screen.getByText('编辑交易')).toHaveCount(0, { timeout: 3_000 });
  await expect(reviewTitle(screen)).toBeVisible({ timeout: 3_000 });

  await commit.tap();
  const confirmTitle = screen.getByText('确认写入账本？').first();
  await expect(confirmTitle).toBeVisible({ timeout: 3_000 });
  // iOS reports a UIAlertController as `alert` on some simulator runtimes and
  // as `group` on others; accept either so the same test runs on both.
  const confirm = screen.getByRole('alert', '确认写入账本？').or(screen.getByRole('group', '确认写入账本？'))
    .getByRole('button', '写入 2 条交易');
  await confirm.tap();
  // The first write fails: the button shows it is working, the entries lock,
  // then an error leaves the edits in place.
  await expect(commit).toHaveAccessibleName('正在验证并写入账本', { timeout: 2_000 });
  await expect(screen.getByTestId('import-batch')).toBeDisabled();
  await expect(screen.getByTestId('import-commit-error').first()).toBeAttached({ timeout: 5_000 });
  const preserved = screen.getByText('新城市书房').first();
  await swipeUntilVisible(screen, preserved, 'up');
  await expect(preserved).toBeAttached({ timeout: 3_000 });

  await commit.tap();
  await expect(confirmTitle).toBeVisible({ timeout: 3_000 });
  await confirm.tap();
  // The retry's response is lost; the import archive confirms the write.
  await expect(screen.getByTestId('native-import-complete')).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByText('已写入 2 条交易').first()).toBeAttached();
  await expect(screen.getByText('归档位置').first()).toBeAttached();
  await expect(screen.getByText('保存响应中断，但已通过导入归档确认账本写入完成。').first()).toBeAttached();
  await screen.getByRole('button', '完成').first().tap();
  await expect(screen.getByTestId('import-history-content')).toBeVisible({ timeout: 4_000 });
  const openArchive = screen.getByTestId('import-open-archive');
  await swipeUntilVisible(screen, openArchive, 'up', 5);
  await openArchive.tap();
  const archive = screen.getByTestId(
    'import-document-transactions/2026/documents/imports/2026-08-01_2026-08-30-wechat-safe-import-preview.xlsx').first();
  await swipeUntilVisible(screen, archive, 'up', 5);
  await expect(archive).toBeAttached({ timeout: 4_000 });
});

test('import review draft requires an explicit discard', async ({ device, screen }) => {
  await launch(device, screen, ['--safe-import-flow']);
  await openImports(screen);
  const toggle = screen.getByTestId('import-entry-toggle-safe-import-1');
  await revealAboveImportActions(screen, toggle);
  await toggle.tap();
  const commit = screen.getByTestId('import-commit');
  await expect(commit).toHaveAccessibleName('写入 1 条交易', { timeout: 3_000 });
  // The page before writing counts what the list left checked.
  await reviewBack(screen).tap();
  const close = screen.getByTestId('import-close');
  await close.tap();
  await screen.getByRole('button', '继续编辑').tap();
  await expect(screen.getByTestId('import-write')).toHaveAccessibleName('写入 1 条交易', { timeout: 3_000 });
  // Drafts are stored per local ledger, so this remote fixture offers no
  // draft to keep and leaving means discarding the review.
  await close.tap();
  await expect(screen.getByRole('button', '放弃修改')).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByTestId('import-exit-keep-draft')).toHaveCount(0);
  await screen.getByRole('button', '放弃修改').tap();
  await expect(screen.getByTestId('import-history-content')).toBeVisible({ timeout: 4_000 });
  await expect(screen.getByTestId('import-continue-draft')).toHaveCount(0);
});

test('a transaction draft keeps its changes until discarded', async ({ device, screen }) => {
  await launch(device, screen);
  await openTab(screen, '流水');
  await row88(screen).tap();
  const edit = screen.getByTestId('transaction-edit');
  await edit.tap();
  await openPostings(screen);
  const advanced = screen.getByTestId('transaction-edit-payee');
  const cancel = screen.getByTestId('transaction-edit-cancel');
  await cancel.tap();
  await expect(advanced).toHaveCount(0, { timeout: 3_000 });
  await edit.tap();
  await openPostings(screen);
  const payee = screen.getByTestId('transaction-edit-payee');
  await replaceText(payee, '待保存的书店');
  await cancel.tap();
  await screen.getByTestId('transaction-edit-continue').first().tap();
  await expect(payee).toHaveValue('待保存的书店');
  // Pulling the sheet down does not dismiss an edited draft.
  await screen.swipe({ from: { x: '50%', y: '12%' }, to: { x: '50%', y: '85%' }, duration: 400 });
  await expect(advanced.first()).toBeVisible({ timeout: 3_000 });
  await expect(payee).toHaveValue('待保存的书店');
  await cancel.tap();
  const discard = screen.getByTestId('transaction-edit-discard').first();
  await expect(discard).toBeVisible({ timeout: 3_000 });
  await discard.tap();
  await expect(advanced).toHaveCount(0, { timeout: 3_000 });
  await edit.tap();
  await openPostings(screen);
  await expect(payee).not.toHaveValue('待保存的书店');
});

test('transaction editing and bulk tagging', async ({ device, screen }) => {
  await launch(device, screen, ['--safe-slow-transaction-write']);
  await openTab(screen, '流水');
  await expect(row88(screen)).toBeVisible({ timeout: 4_000 });
  await row88(screen).tap();
  await expect(screen.getByText('交易详情').first()).toBeVisible({ timeout: 3_000 });
  await screen.getByTestId('transaction-edit').tap();
  await openPostings(screen);
  await replaceText(screen.getByTestId('transaction-edit-payee'), '新城市书房');
  await replaceText(screen.getByTestId('transaction-edit-narration'), '九月阅读计划');
  await screen.getByTestId('transaction-edit-tags').tap();
  await screen.getByTestId('manual-entry-tag-field').fill('learning travel');
  // The sheet still grows for the keyboard, moving its 完成.
  await tapUntil(screen.getByTestId('manual-entry-tag-done'),
    async () => (await screen.getByTestId('manual-entry-tag-field').count()) === 0);
  const editStarted = Date.now();
  const save = screen.getByTestId('transaction-edit-save');
  await save.tap();
  // The save shows its progress at once (the button turns into a status) and
  // takes the slow write's second.
  await expect(save).toHaveAccessibleName('正在验证并保存', { timeout: 1_500 });
  // The write is validated by the embedded Beancount runtime, which takes
  // several seconds on a busy CI Mac (the editor closed after 4 to 6 s there);
  // 10 s still catches a save that hangs.
  await expect(screen.getByTestId('transaction-edit-payee')).toHaveCount(0, { timeout: 10_000 });
  await expect(screen.getByText('新城市书房').first()).toBeVisible({ timeout: 3_000 });
  expect(Date.now() - editStarted).toBeGreaterThanOrEqual(900);
  // Tags are buttons labelled "#travel" in the detail sheet.
  await expect(screen.getByLabel('#travel').or(screen.getByText('#travel')).first()).toBeAttached();
  await backButton(screen).tap();

  await screen.getByTestId('transaction-actions').tap();
  await screen.getByTestId('transaction-tag-selection').tap();
  const selectable = screen.getByTestId('transaction-select-row-88');
  await expect(selectable).toBeVisible({ timeout: 3_000 });
  await selectable.tap();
  await screen.getByRole('button', '添加标签').first().tap();
  const tagInput = screen.getByTestId('transaction-bulk-tag-input');
  await replaceText(tagInput, 'reviewed');
  const apply = screen.getByTestId('transaction-bulk-tag-apply');
  await expect(apply).toHaveAccessibleName(/应用 1 个标签/);
  const tagStarted = Date.now();
  // The progress label shows within a moment of the tap that takes.
  // One read per check: an expect with a short timeout can give up before it
  // reads the screen at all.
  const working = screen.getByRole('button', '正在验证标签').or(screen.getByRole('status', '正在验证标签')).first();
  await tapUntil(apply, () => working.isVisible(), 1_500);
  await expect(screen.getByText('已验证，并为 1 条交易添加标签。').first()).toBeVisible({ timeout: 4_000 });
  expect(Date.now() - tagStarted).toBeGreaterThanOrEqual(900);
  await expect(screen.getByTestId('transaction-actions')).toBeVisible({ timeout: 3_000 });
  await row88(screen).tap();
  await expect(screen.getByLabel('#reviewed').or(screen.getByText('#reviewed')).first()).toBeAttached({ timeout: 3_000 });
});

test('bulk tag selection keeps the amount clear of the selection control', async ({ device, screen }) => {
  await launch(device, screen);
  await openTab(screen, '流水');
  await screen.getByTestId('transaction-actions').tap();
  await screen.getByTestId('transaction-tag-selection').tap();
  const selectable = screen.getByTestId('transaction-select-row-88');
  await expect(selectable).toBeVisible({ timeout: 3_000 });
  const amount = (await screen.getByTestId('transaction-card-amount-88').first().boundingBox())!;
  const selection = (await screen.getByTestId('transaction-card-selection-88').first().boundingBox())!;
  // The selection checkbox leads the row and the amount closes it.
  expect(selection.x + selection.width).toBeLessThanOrEqual(amount.x);
  await selectable.tap();
  // The row announces its state as a value and the selected trait.
  await expect(selectable).toHaveValue('已选择');
  await expect(selectable).toBeSelected();
});

test('charts keep time spacing and touch shows selections', async ({ device, screen }) => {
  await launch(device, screen);
  await openTab(screen, '账户');
  const cash = screen.getByTestId('account-group-cash').first();
  await expect(cash).toBeVisible({ timeout: 3_000 });
  await cash.tap();
  const daily = screen.getByTestId('account-link-Assets:Bank:Daily-CNY');
  await expect(daily).toBeVisible({ timeout: 3_000 });
  await daily.tap();
  const trend = screen.getByTestId('account-balance-trend-chart').first();
  await expect(trend).toBeVisible({ timeout: 4_000 });
  await expect(trend).toHaveValue('真实时间轴');
  await dragAcrossChart(screen, trend);
  await expect(screen.getByTestId('account-balance-chart-selection').first()).toBeAttached({ timeout: 3_000 });

  await tapTab(screen, '更多');
  await openBQLWorkbench(screen);
  await screen.getByTestId('bql-run-all').tap();
  const result = screen.getByTestId('bql-result-1').first();
  await swipeUntilVisible(screen, result, 'up', 5);
  await expect(result).toBeAttached({ timeout: 4_000 });
  const bar = screen.getByRole('button', '柱状图').first();
  await swipeUntilVisible(screen, bar, 'up');
  await bar.tap();
  const barChart = screen.getByTestId('bql-bar-chart').first();
  for (let i = 0; i < 4 && !(await barChart.isVisible()); i++) await scrollUpThroughGutter(screen);
  await scrollClearOfTabBar(screen, barChart);
  await dragAcrossChart(screen, barChart);
  await expect(screen.getByTestId('bql-chart-selection').first()).toBeAttached({ timeout: 3_000 });

  const pie = screen.getByRole('button', '饼图').first();
  await swipeUntilVisible(screen, pie, 'down');
  await pie.tap();
  const pieChart = screen.getByTestId('bql-pie-chart').first();
  await expect(pieChart).toBeVisible({ timeout: 3_000 });
  const box = (await pieChart.boundingBox())!;
  await pieChart.tap({ position: { x: box.width * 0.76, y: box.height * 0.52 } });
  await expect(screen.getByTestId('bql-chart-selection').first()).toBeAttached({ timeout: 3_000 });
});

test('a time range refresh keeps the detail content visible', async ({ device, screen }) => {
  await launch(device, screen);
  await tapTab(screen, '更多');
  await screen.getByTestId('more-analysis-incomeExpense').tap();
  const content = screen.getByTestId('analysis-content-incomeExpense');
  await expect(content).toBeVisible({ timeout: 4_000 });
  await expect(screen.getByText(/^收支分析$/)).toHaveCount(1);
  await screen.getByRole('button', /^选择时间范围/).first().tap();
  await expect(screen.getByText('时间范围').first()).toBeVisible({ timeout: 3_000 });
  await screen.getByTestId('time-range-mode-quarter').tap();
  await screen.getByTestId('apply-time-range').tap();
  // While the picker's sheet closes, iOS lists only the sheet's window, so the
  // page below cannot be read (XCUITest's `exists` saw both windows). Wait for
  // the new period, then check the page came back with its report instead of a
  // loading placeholder: `load` keeps the cached report while it refetches.
  await expect(screen.getByRole('button', /^选择时间范围，当前为2026年第3季度/).first())
    .toBeVisible({ timeout: 4_000 });
  await expect(content).toBeVisible({ timeout: 3_000 });
  await expect(screen.getByText(/^正在整理收支分析数据$/)).toHaveCount(0);
});
