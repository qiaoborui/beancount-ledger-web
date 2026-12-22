// Local-ledger launches: what LedgerSetupUITestSupport.swift and the
// `--local-ui-testing` setup of the XCUITest classes do.
import { randomUUID } from 'node:crypto';
import { expect } from 'e2e';
import type { Screen } from 'e2e';
import { BUNDLE, tapUntil } from './support.ts';

type Device = { openApp(app: string, options?: { relaunch?: boolean; launchArguments?: readonly string[] }): Promise<void> };

export interface LocalLaunch {
  /** The arguments of this launch, to relaunch the same sandbox. */
  readonly launchArguments: readonly string[];
}

/**
 * Launches the app on a fresh local-ledger sandbox: `--local-ui-testing` with a
 * new `LEDGER_LOCAL_TEST_ID`, passed as `--env` since e2e sets no environment.
 */
export async function openLocal(device: Device, options: { args?: readonly string[]; env?: Record<string, string> } = {}): Promise<LocalLaunch> {
  const env = { LEDGER_LOCAL_TEST_ID: randomUUID().toUpperCase(), ...options.env };
  const launchArguments = ['--local-ui-testing', '-AppleLanguages', '(zh-Hans)', '-AppleLocale', 'zh_CN',
    ...(options.args ?? []), ...Object.entries(env).flatMap(([key, value]) => ['--env', `${key}=${value}`])];
  await device.openApp(BUNDLE, { relaunch: true, launchArguments });
  return { launchArguments };
}

/** Relaunches the same sandbox. */
export const relaunch = (device: Device, launch: LocalLaunch) =>
  device.openApp(BUNDLE, { relaunch: true, launchArguments: launch.launchArguments });

/** From the setup conversation of a fresh sandbox, opens its menu. */
export async function revealLedgerSetupMenu(screen: Screen) {
  const more = screen.getByTestId('ledger-setup-more');
  await expect(more.or(screen.getByTestId('local-ledger-create')).first()).toBeVisible({ timeout: 15_000 });
  const create = screen.getByTestId('local-ledger-create');
  // A tap just after an alert closes can be lost; open the menu until it shows.
  for (let attempt = 0; attempt < 3 && !(await create.isVisible()); attempt++) {
    if (await more.isVisible()) await more.tap();
    await expect(create).toBeVisible({ timeout: 3_000 }).catch(() => undefined);
  }
  await expect(create).toBeVisible();
}

/**
 * From the open setup menu, 新建空账本 and then 创建 on its sheet. A tap while
 * the menu still opens or the sheet still slides up is lost, so each repeats
 * until it took effect; creating the ledger closes the sheet.
 */
export async function createLedgerFromMenu(screen: Screen) {
  const create = screen.getByTestId('local-ledger-confirm-create');
  await tapUntil(screen.getByTestId('local-ledger-create'), () => create.isVisible(), 4_000);
  await tapUntil(create, async () => !(await create.isVisible()), 8_000);
}

/** Creates an empty local ledger and waits for its overview. */
export async function createEmptyLedger(screen: Screen) {
  await revealLedgerSetupMenu(screen);
  await createLedgerFromMenu(screen);
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 40_000 });
}
