// 先看看示例账本: a new user (and App Review) can see the App on made-up
// data before telling it anything. The sample is examples/preview-ledger,
// bundled with the App and added as an ordinary local ledger.
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { openLocal } from './local.ts';
import { randomUUID } from 'node:crypto';
import { BUNDLE, tapTab } from './support.ts';

test('the welcome page opens the bundled sample ledger', async ({ device, screen }) => {
  await openLocal(device);
  const sample = screen.getByTestId('local-ledger-open-sample');
  await expect(sample).toBeVisible({ timeout: 15_000 });
  await sample.tap();
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 40_000 });

  // Its entries are there: the newest month's merchants are in 流水.
  await tapTab(screen, '流水');
  const newest = screen.getByText('港式茶餐厅').or(screen.getByText('港币晚餐')).or(screen.getByText('Cloud Service'));
  await expect(newest.first()).toBeVisible({ timeout: 15_000 });
});

test('in English the sample ledger is the English one', async ({ device, screen }) => {
  await device.openApp(BUNDLE, { relaunch: true, launchArguments: ['--local-ui-testing', '-AppleLanguages', '(en)', '-AppleLocale', 'en_US',
    '--env', `LEDGER_LOCAL_TEST_ID=${randomUUID().toUpperCase()}`] });
  const sample = screen.getByTestId('local-ledger-open-sample');
  await expect(sample).toBeVisible({ timeout: 15_000 });
  await sample.tap();
  await expect(screen.getByText('Overview').first()).toBeVisible({ timeout: 40_000 });
  await tapTab(screen, 'Transactions');
  const newest = screen.getByText('Hong Kong diner').or(screen.getByText('Dinner in HKD')).or(screen.getByText('Cloud Service'));
  await expect(newest.first()).toBeVisible({ timeout: 15_000 });
  await expect(screen.getByText('港式茶餐厅')).toHaveCount(0);
});
