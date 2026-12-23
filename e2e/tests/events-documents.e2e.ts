// 事件 and 附件 (更多): the demo ledger with a few made-up attachments. An event
// is named and dated, a loose file is registered, a record whose file is gone
// is deleted, and a document is opened from its transaction and its event.
//
// The files are put into the sandbox between two launches, since the system's
// file picker is out of the tests' reach.
//
// SHOTS_DIR=<dir> also saves screenshots of each page; CI leaves it unset.
import { execFileSync } from 'node:child_process';
import { appendFileSync, cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect } from 'e2e';
import type { Screen } from 'e2e';
import type { Device } from '@e2e-dev/mobile';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal, relaunch } from './local.ts';
import type { LocalLaunch } from './local.ts';
import { BUNDLE, backButton, dismissOpenInAlert, replaceText, scrollClearOfTabBar, swipeUntilVisible, tapTab, tapUntil } from './support.ts';

const udid = process.env.E2E_IOS_DEVICE!;
const simctl = (...args: string[]) => execFileSync('xcrun', ['simctl', ...args], { encoding: 'utf8' }).trim();
const shotsDir = process.env.SHOTS_DIR ?? '';
const shot = (name: string) => {
  if (shotsDir) simctl('io', udid, 'screenshot', `${shotsDir}/${name}.png`);
};
const demo = join(dirname(fileURLToPath(import.meta.url)), '../../examples/demo-ledger');

test.beforeEach(({ screen }) => dismissOpenInAlert(screen));

/** A one-page PDF with a few lines of Latin text. */
function pdf(lines: string[]): string {
  const text = lines.map((line, i) => `BT /F1 ${i ? 16 : 26} Tf 60 ${760 - i * 34} Td (${line}) Tj ET`).join('\n');
  const objects = ['<< /Type /Catalog /Pages 2 0 R >>', '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
    `<< /Length ${text.length} >>\nstream\n${text}\nendstream`, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'];
  let out = '%PDF-1.4\n';
  const offsets = objects.map((body, i) => {
    const at = out.length;
    out += `${i + 1} 0 obj\n${body}\nendobj\n`;
    return at;
  });
  const xref = out.length;
  out += `xref\n0 6\n0000000000 65535 f \n${offsets.map((at) => `${String(at).padStart(10, '0')} 00000 n \n`).join('')}`;
  return `${out}trailer << /Size 6 /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
}

/** The folder of the sandbox ledger's current version. */
function workspace(launch: LocalLaunch): string {
  const id = launch.launchArguments.join(' ').match(/LEDGER_LOCAL_TEST_ID=(\S+)/)![1];
  const found: string[] = [];
  const walk = (folder: string, depth: number) => {
    for (const name of readdirSync(folder)) {
      const path = join(folder, name);
      if (!statSync(path).isDirectory()) continue;
      if (name === 'workspace' && path.includes('/generations/')) found.push(path);
      else if (depth < 6) walk(path, depth + 1);
    }
  };
  walk(join(simctl('get_app_container', udid, BUNDLE, 'data'), 'tmp', `LocalUITest-${id}`), 0);
  return found.sort((a, b) => statSync(b).mtimeMs - statSync(a).mtimeMs)[0];
}

/** A fresh local ledger holding the demo ledger and the attachments. */
async function openDemo(device: Device, screen: Screen): Promise<{ launch: LocalLaunch; root: () => string }> {
  const launch = await openLocal(device);
  await createEmptyLedger(screen);
  simctl('terminate', udid, BUNDLE);
  const root = workspace(launch);
  // The app keeps what it derived from a version, and this rewrites one in place.
  const ledger = root.slice(0, root.indexOf('/generations/'));
  for (const name of readdirSync(ledger)) {
    if (/^\.[a-z-]+-presentation/.test(name)) rmSync(join(ledger, name), { recursive: true });
  }
  cpSync(demo, root, { recursive: true });
  const put = (path: string, lines: string[]) => {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), pdf(lines));
  };
  put('documents/Expenses/Travel/Hotel/2026-05-01.新宿酒店订单.pdf', ['Hotel booking', '5 nights, 2 guests', 'Shinjuku']);
  put('documents/Expenses/Travel/Tickets/2026-05-01.东京机票行程单.pdf', ['E-ticket itinerary', 'SHA - HND']);
  put('documents/Expenses/Housing/Rent/2026-01-05.租房合同.pdf', ['Lease agreement', '12 months']);
  put('documents/Expenses/Health/Medical/2026-10-12.体检报告.pdf', ['Health report']);
  const may = join(root, 'transactions/2026/05.bean');
  writeFileSync(may, readFileSync(may, 'utf8').replace('"新宿酒店 5 晚" #tokyo-trip', '"新宿酒店 5 晚" #tokyo-trip ^doc-20260501-1'));
  appendFileSync(may, `
2026-05-01 document Expenses:Travel:Hotel "../../documents/Expenses/Travel/Hotel/2026-05-01.新宿酒店订单.pdf" #tokyo-trip ^doc-20260501-1
2026-05-01 document Expenses:Travel:Tickets "../../documents/Expenses/Travel/Tickets/2026-05-01.东京机票行程单.pdf" #tokyo-trip
`);
  appendFileSync(join(root, 'transactions/2026/01.bean'), `
2026-01-05 document Expenses:Housing:Rent "../../documents/Expenses/Housing/Rent/2026-01-05.租房合同.pdf"
2026-01-08 document Expenses:Shopping:Electronics "../../documents/Expenses/Shopping/Electronics/2026-01-08.耳机发票.pdf"
`);
  await relaunch(device, launch);
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 60_000 });
  return { launch, root: () => workspace(launch) };
}

async function openFromMore(screen: Screen, entry: string, page: string) {
  await tapTab(screen, '更多');
  const row = screen.getByTestId(entry);
  await swipeUntilVisible(screen, row, 'up', 6);
  await scrollClearOfTabBar(screen, row, 3);
  await tapUntil(row, async () => (await screen.getByTestId(page).count()) > 0, 4_000);
}

test('附件 lists documents, registers a loose file and deletes a lost record', async ({ device, screen }) => {
  const { root } = await openDemo(device, screen);
  await openFromMore(screen, 'more-documents', 'documents-list');
  await expect(screen.getByTestId('documents-row-新宿酒店订单')).toBeVisible({ timeout: 30_000 });
  await expect(screen.getByTestId('documents-attention')).toBeVisible();
  shot('documents');
  const folder = screen.getByTestId('documents-folder-Expenses:Housing:Rent');
  await tapUntil(screen.getByTestId('documents-mode-account'), async () => (await folder.count()) > 0, 3_000);
  shot('documents-by-account');
  await tapUntil(screen.getByTestId('documents-mode-time'), async () => (await folder.count()) === 0, 3_000);

  await tapUntil(screen.getByTestId('documents-row-新宿酒店订单'), async () => (await screen.getByTestId('documents-detail').count()) > 0, 4_000);
  await expect(screen.getByTestId(/^documents-transaction-/).first()).toBeVisible({ timeout: 20_000 });
  shot('document');
  // Its transaction shows it too.
  const strip = screen.getByTestId('documents-tile-新宿酒店订单');
  await tapUntil(screen.getByTestId(/^documents-transaction-/).first(), () => screen.getByText('交易详情').first().isVisible(), 4_000);
  await swipeUntilVisible(screen, strip, 'up', 4);
  await expect(strip).toBeVisible();
  shot('transaction');
  await tapUntil(backButton(screen), async () => (await strip.count()) === 0, 4_000);
  await tapUntil(backButton(screen), async () => (await screen.getByTestId('documents-detail').count()) === 0, 4_000);

  await tapUntil(screen.getByTestId('documents-attention'), async () => (await screen.getByTestId('documents-attention-list').count()) > 0, 4_000);
  shot('documents-attention');
  const register = screen.getByTestId('documents-register-2026-10-12.体检报告.pdf');
  await tapUntil(register, async () => (await screen.getByTestId('documents-add-save').count()) > 0, 4_000);
  await expect(screen.getByTestId('documents-add-directive')).toBeVisible({ timeout: 20_000 });
  shot('document-register');
  await tapUntil(screen.getByTestId('documents-add-save'), async () => (await screen.getByTestId('documents-add-save').count()) === 0, 30_000);
  await expect(register).toHaveCount(0, { timeout: 30_000 });
  expect(readFileSync(join(root(), 'transactions/2026/10.bean'), 'utf8')).toContain(
    '2026-10-12 document Expenses:Health:Medical "../../documents/Expenses/Health/Medical/2026-10-12.体检报告.pdf"');

  await screen.getByTestId('documents-missing-remove-耳机发票').tap();
  await screen.getByTestId('documents-missing-remove-confirm').first().tap();
  await expect(screen.getByTestId('documents-attention-done').first()).toBeVisible({ timeout: 30_000 });
  expect(readFileSync(join(root(), 'transactions/2026/01.bean'), 'utf8')).not.toContain('耳机发票');
});

test('事件 names a tag, keeps its days in the ledger and shows its attachments', async ({ device, screen }) => {
  const { launch, root } = await openDemo(device, screen);
  await openFromMore(screen, 'more-events', 'events-list');
  const tokyo = screen.getByTestId('event-tag-summary-tokyo-trip');
  await expect(tokyo).toBeVisible({ timeout: 30_000 });
  shot('events');
  await tapUntil(tokyo, async () => (await screen.getByTestId('event-report-more').count()) > 0, 5_000);
  await expect(screen.getByText('5 个分类')).toBeVisible({ timeout: 30_000 });
  shot('event');
  // The diary is below the figures, with each day's documents under its entries.
  const count = screen.getByTestId('event-report-count');
  await swipeUntilVisible(screen, count, 'up', 4);
  await expect(count).toHaveAccessibleName('18 笔流水');
  const paper = screen.getByTestId('documents-row-新宿酒店订单');
  await swipeUntilVisible(screen, paper, 'up', 4);
  await expect(paper).toBeVisible();
  shot('event-diary');

  await screen.getByTestId('event-report-more').tap();
  const name = screen.getByTestId('event-name');
  await tapUntil(screen.getByTestId('event-report-edit'), async () => (await name.count()) > 0, 4_000);
  await replaceText(name, '东京');
  await screen.getByRole('toolbar').getByRole('button', '完成').first().tap();
  await expect.poll(() => device.isKeyboardShown()).toBe(false);
  shot('event-edit');
  await tapUntil(screen.getByTestId('event-save'), async () => (await screen.getByTestId('event-save').count()) === 0, 30_000);
  await expect(screen.getByText('东京').first()).toBeVisible({ timeout: 30_000 });
  const file = join(root(), 'events.bean');
  expect(existsSync(file)).toBe(true);
  const text = readFileSync(file, 'utf8');
  expect(text).toContain('custom "event" "tokyo-trip"');
  expect(text).toContain('name: "东京"');
  expect(text).toContain('start: 2026-05-01');

  await relaunch(device, launch);
  await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 60_000 });
  await openFromMore(screen, 'more-events', 'events-list');
  await expect(tokyo).toContainText('东京', { timeout: 30_000 });
});
