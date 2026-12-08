// Screenshots of the time-range sheet and the day sheet on the safe preview
// ledger, to compare a change against its design by eye
// (docs/design/ios-balanced/time-range.html). Only runs with SHOTS_DIR set:
//   SHOTS_DIR=$PWD/shots bash e2e/run-ios.sh tests/time-range-shots.e2e.ts
import { execFileSync } from 'node:child_process';
import { expect } from 'e2e';
import type { Locator, Screen } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { dismissOpenInAlert, openAppLink } from './support.ts';

const shotsDir = process.env.SHOTS_DIR ?? '';
const shot = (name: string) => {
  execFileSync('xcrun', ['simctl', 'io', process.env.E2E_IOS_DEVICE!, 'screenshot', `${shotsDir}/${name}.png`], { stdio: 'ignore' });
};
const settle = () => new Promise((resolve) => setTimeout(resolve, 900));

test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

/** A mode of the sheet: the redesign's segment, or the old segmented control's tab. */
const mode = (screen: Screen, id: string, oldName: string): Locator =>
  screen.getByTestId(`time-range-mode-${id}`).or(screen.getByRole('tab', oldName)).first();

test('time range and day sheet screenshots', async ({ app, device, screen }) => {
  test.skip(!shotsDir, 'SHOTS_DIR is not set');
  await app.open();
  const range = screen.getByTestId('navigation-time-range');
  await expect(range).toBeVisible({ timeout: 15_000 });

  await range.tap();
  await expect(screen.getByTestId('apply-time-range')).toBeVisible({ timeout: 5_000 });
  await settle();
  shot('range-month');
  for (const [id, name] of [['quarter', '本季度'], ['year', '今年'], ['custom', '自定义']]) {
    await mode(screen, id, name).tap();
    await settle();
    shot(`range-${id}`);
  }
  // The redesign's calendar: a first tap picks the start, a second the end.
  const start = screen.getByTestId('time-range-day-2026-01-12');
  if (await start.isVisible()) {
    await start.tap();
    await settle();
    shot('range-custom-start');
    await screen.getByTestId('time-range-day-2026-01-23').tap();
    await settle();
    shot('range-custom-picked');
  }
  await screen.getByRole('button', '取消').first().tap();
  await expect(screen.getByTestId('apply-time-range')).toHaveCount(0, { timeout: 5_000 });

  const sheet = screen.getByTestId('day-sheet-title').or(screen.getByText('2026-08-28 支出')).first();
  await openAppLink(device, screen, 'ledger://transactions?date=2026-08-28', sheet);
  await settle();
  await settle();
  shot('day-medium');
  // Drag the sheet up by its top edge, just above its title.
  const top = (await sheet.boundingBox())!;
  await screen.swipe({ from: { x: top.x + top.width / 2, y: top.y - 14 }, to: { x: top.x + top.width / 2, y: 60 }, duration: 500 });
  await settle();
  shot('day-large');
  const previous = screen.getByTestId('day-sheet-previous');
  if (await previous.isVisible()) {
    for (let i = 0; i < 2; i++) await previous.tap();
    await settle();
    shot('day-switched');
  }
});
