// Ports of TabMenuUITests, LocalSyncToolbarUITests, LocalOnlySurfaceUITests and
// ImportLayoutUITests: a fresh local ledger in a simulator sandbox.
import { expect } from 'e2e';
import type { Locator, Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, createLedgerFromMenu, openLocal, relaunch } from './local.ts';
import { dismissOpenInAlert, backButton, scrollClearOfTabBar, tabBar, swipeUntilVisible, tabLocator, tapTab, tapUntil } from './support.ts';

// An alert an earlier test left up would block this file's launches.
test.beforeEach(({ screen }) => dismissOpenInAlert(screen));


async function openSettings(screen: Screen) {
  await tapTab(screen, '更多');
  const settings = screen.getByTestId('more-settings');
  await swipeUntilVisible(screen, settings, 'up', 5);
  await settings.tap();
}

/** Taps a switch row at its trailing control, as the XCUITest classes do. */
async function toggle(row: Locator) {
  const box = (await row.boundingBox())!;
  await row.tap({ position: { x: box.width * 0.9, y: box.height / 2 } });
}

/**
 * Goes back from 设置 to 更多. The header floats over the list, and the engine
 * refuses a plain tap when a row has scrolled under the back button, though the
 * button is on top and takes the tap: tap its place on the screen instead. Such
 * a tap is lost while the page above is still sliding away, so tap until 更多 shows.
 */
async function leaveSettings(screen: Screen) {
  const back = backButton(screen);
  const more = screen.getByTestId('more-list');
  // A page that slides away takes the back button to the right edge with it;
  // a tap there lands on 设置's sync button. Wait for 设置's own, at rest.
  await expect.poll(async () => (await back.boundingBox())?.x ?? Infinity, { timeout: 5_000 }).toBeLessThan(40);
  for (let i = 0; i < 3 && !(await more.isVisible()); i++) {
    const box = await back.boundingBox();
    if (box) await back.tap({ position: { x: box.width / 2, y: box.height / 2 } });
    await expect(more).toBeVisible({ timeout: 2_000 }).catch(() => undefined);
  }
  await expect(more).toBeVisible();
}

// TabMenuUITests: the menus a held tab opens exist only while open (IOS-19, IOS-32).
test('closed tab menus leave no rows in the accessibility tree', async ({ device, screen }) => {
  await openLocal(device);
  await createEmptyLedger(screen);
  const more = tabLocator(screen, '更多');
  await expect(more).toBeVisible({ timeout: 10_000 });
  const rows = screen.getByTestId(/^ledger-tab-menu-/);
  await expect(rows).toHaveCount(0);
  // Holding 更多 opens its menu; letting go without choosing a row closes it.
  await more.longPress({ duration: 1500 });
  await expect(rows).toHaveCount(0, { timeout: 5_000 });
});

// LocalSyncToolbarUITests
test('local-only overview hides sync, a configured one opens its details', async ({ device, screen }) => {
  await openLocal(device, { args: ['--local-sync-ui-testing'] });
  await createEmptyLedger(screen);
  await expect(screen.getByTestId('navigation-time-range')).toBeVisible();
  const toolbar = screen.getByTestId('ledger-sync-status');
  await expect(toolbar).toHaveCount(0);
  await tapTab(screen, '账户');
  await expect(screen.getByTestId('accounts-list')).toBeVisible();
  await expect(toolbar).toHaveCount(0);

  await openSettings(screen);
  const storage = screen.getByRole('button', '存储与同步').or(screen.getByTestId('local-storage-settings')).first();
  await swipeUntilVisible(screen, storage, 'up', 5);
  // A long swipe can carry the row under the navigation bar, where a tap
  // lands on the bar; bring it into the open first.
  await scrollClearOfTabBar(screen, storage);
  const repository = screen.getByTestId('local-git-url');
  await tapUntil(storage, () => repository.isVisible());
  await expect(repository).toBeVisible();
  await repository.fill('https://example.invalid/ledger.git');
  await repository.press('Enter');
  const save = screen.getByTestId('local-git-save');
  await scrollClearOfTabBar(screen, save);
  await save.tap();
  await expect(screen.getByText('Git 工作区')).toBeVisible({ timeout: 10_000 });
  await swipeUntilVisible(screen, screen.getByTestId('local-git-auto-sync').first(), 'up');
  await expect(screen.getByTestId('local-git-auto-sync').first()).toBeVisible({ timeout: 10_000 });
  await backButton(screen).tap();

  const pending = async () => {
    await expect(toolbar).toHaveAccessibleName('等待同步', { timeout: 10_000 });
    await expect(toolbar).toBeEnabled();
  };
  await tapTab(screen, '账户');
  await pending();
  await toolbar.tap();
  await expect(screen.getByText('存储与同步').first()).toBeVisible();
  await expect(screen.getByText('同步这个 Git 工作区？')).toHaveCount(0);
  await screen.getByRole('button', '完成').tap();
  await pending();
  await tapTab(screen, '概览');
  await pending();
  await toolbar.tap();
  await expect(screen.getByText('存储与同步').first()).toBeVisible();
  await expect(screen.getByText('同步这个 Git 工作区？')).toHaveCount(0);
  await screen.getByRole('button', '完成').tap();
  await pending();
});

// LocalOnlySurfaceUITests
test('local privacy switch persists and updates lock controls', async ({ device, screen }) => {
  const launch = await openLocal(device);
  await createEmptyLedger(screen);
  await openSettings(screen);
  const auth = screen.getByTestId('settings-local-authentication').first();
  const cover = screen.getByTestId('settings-local-privacy-cover').first();
  await expect(auth).toBeChecked();
  await toggle(auth);
  await expect(auth).not.toBeChecked();
  await expect(screen.getByRole('button', '立即锁定')).toHaveCount(0);
  await expect(cover, 'disabling authentication must not disable the cover').toBeChecked();
  await toggle(cover);
  await expect(cover).not.toBeChecked();

  await relaunch(device, launch);
  await expect(tabLocator(screen, '更多')).toBeVisible({ timeout: 20_000 });
  await openSettings(screen);
  await expect(auth).not.toBeChecked();
  await expect(cover).not.toBeChecked();
  await toggle(auth);
  await expect(screen.getByRole('button', '立即锁定')).toBeVisible();
  await expect(cover, 'enabling authentication must not enable the cover').not.toBeChecked();
  await toggle(cover);
  await expect(auth).toBeChecked();
  await expect(cover).toBeChecked();
});

test('local settings and imports expose device features', async ({ device, screen }) => {
  await openLocal(device);
  // With no ledger the app opens on the setup conversation; Git is one of the
  // ways in under 我已有账本, and the file based ways are in its menu too.
  await screen.getByTestId('local-ledger-have-ledger').tap();
  await expect(screen.getByTestId('local-ledger-add-git')).toBeVisible({ timeout: 15_000 });
  await screen.getByTestId('ledger-setup-more').tap();
  await expect(screen.getByTestId('local-ledger-create')).toBeVisible();
  await expect(screen.getByTestId('local-ledger-import')).toBeVisible();
  await expect(screen.getByTestId('ledger-remote-connect')).toHaveCount(0);
  await createLedgerFromMenu(screen);
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 40_000 });
  // A local-only ledger has nothing to sync, so the overview shows no indicator.
  await expect(screen.getByTestId('ledger-sync-status')).toHaveCount(0);
  await expect(screen.getByRole('button', '隐藏金额')).toHaveCount(0);
  await expect(screen.getByRole('button', '显示金额')).toHaveCount(0);

  await openSettings(screen);
  // The device-only rows sit below the general sections.
  const localFiles = screen.getByTestId('settings-local-files');
  await swipeUntilVisible(screen, localFiles, 'up');
  await expect(localFiles).toBeVisible();
  const storage = screen.getByTestId('local-storage-settings');
  await swipeUntilVisible(screen, storage, 'up');
  await expect(storage).toBeVisible();
  await expect(screen.getByRole('button', '更换服务器')).toHaveCount(0);
  await expect(screen.getByText('服务器', { exact: true })).toHaveCount(0);
  await expect(screen.getByTestId('settings-widget-background-refresh')).toHaveCount(0);

  const gitURL = screen.getByTestId('local-git-url');
  await scrollClearOfTabBar(screen, storage);
  await tapUntil(storage, () => gitURL.isVisible());
  await expect(screen.getByText('存储与同步').first()).toBeVisible();
  // The combined row label uses the locale's list separator, so match the value.
  await expect(screen.getByText(/^状态.*已保存到本机/).first()).toBeVisible();
  await expect(gitURL).toBeVisible();
  await expect(screen.getByTestId('local-git-branch')).toBeVisible();
  await expect(screen.getByTestId('local-git-save')).toBeDisabled();
  await expect(screen.getByTestId('local-git-sync')).toHaveCount(0);
  // Isolated fixture sessions keep networking disabled: this exercises the
  // persisted automatic-sync control without reaching a remote repository.
  await gitURL.fill('https://example.invalid/auto-sync-fixture.git');
  await gitURL.press('Enter');
  const saveGit = screen.getByTestId('local-git-save');
  await scrollClearOfTabBar(screen, saveGit);
  await saveGit.tap();
  const automaticSync = screen.getByTestId('local-git-auto-sync').first();
  await expect(automaticSync).toBeVisible();
  await scrollClearOfTabBar(screen, automaticSync);
  await expect(automaticSync).toBeChecked();
  await toggle(automaticSync);
  await expect(automaticSync).not.toBeChecked();
  await expect(screen.getByTestId('local-git-sync')).toBeVisible();
  await backButton(screen).tap();

  const files = screen.getByTestId('settings-local-files');
  await swipeUntilVisible(screen, files, 'up');
  const mainBean = screen.getByRole('button', 'main.bean');
  await scrollClearOfTabBar(screen, files);
  await tapUntil(files, () => mainBean.isVisible());
  await expect(mainBean).toBeVisible();
  await expect(screen.getByRole('button', '准备导出账本')).toBeVisible();
  await screen.getByRole('button', 'main.bean').tap();
  await expect(screen.getByTestId('local-ledger-file-editor')).toBeVisible();
  await expect(screen.getByTestId('local-ledger-file-save')).toBeDisabled();
  // Each page must be gone before the next tap: one during the pop is refused.
  await backButton(screen).tap();
  await expect(screen.getByTestId('local-ledger-file-editor')).toHaveCount(0);
  await backButton(screen).tap();
  await expect(mainBean).toHaveCount(0);
  await leaveSettings(screen);
  const imports = screen.getByTestId('more-imports');
  await swipeUntilVisible(screen, imports, 'up');
  await imports.tap();
  await expect(screen.getByTestId('import-select-file')).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByText('Gmail 自动账单')).toHaveCount(0);
  await expect(screen.getByTestId('gmail-connect')).toHaveCount(0);
  await expect(screen.getByTestId('gmail-sync')).toHaveCount(0);
});

// ImportLayoutUITests: 导入 on a local ledger, under the app's own icon bar.
for (const dark of [false, true]) {
  test(`local import page clears the icon bar (${dark ? 'dark' : 'light'})`, async ({ device, screen }) => {
    // `--ui-test-dark` makes the app ask for the dark scheme itself.
    await openLocal(device, { args: dark ? ['--ui-test-dark'] : [] });
    await createEmptyLedger(screen);
    await tapTab(screen, '更多');
    const imports = screen.getByTestId('more-imports');
    await swipeUntilVisible(screen, imports, 'up');
    await imports.tap();
    const select = screen.getByTestId('import-select-file');
    await expect(select).toBeVisible({ timeout: 10_000 });
    // Scrolled to the end, the button must still rest above the bar.
    for (let i = 0; i < 4; i++) await screen.swipe({ from: { x: '50%', y: '70%' }, to: { x: '50%', y: '30%' }, duration: 250 });
    const bar = tabBar(screen);
    await expect(bar).toBeVisible();
    await expect(select).toBeVisible();
    const button = (await select.boundingBox())!;
    const barBox = (await bar.boundingBox())!;
    expect(button.y + button.height, '选择账单文件 overlaps the icon bar').toBeLessThanOrEqual(barBox.y - 8);
  });
}
