// App Store screenshots of the sample ledger in one language, taken only when
// STORE_SHOTS_DIR is set; otherwise (CI, nightly) the test does nothing.
//
//   U=<6.9-inch iPhone or 13-inch iPad simulator UDID>
//   xcrun simctl status_bar $U override --time 9:41 --batteryState charged --batteryLevel 100 \
//     --wifiBars 3 --cellularBars 4
//   E2E_IOS_DEVICE=$U STORE_LANG=en STORE_SHOTS_DIR=$PWD/shots bash e2e/run-ios.sh tests/store-screenshots.e2e.ts
//
// The status bar's date follows the simulator's own language, so set it to
// the screenshots' language first (then reboot the simulator):
//   xcrun simctl spawn $U defaults write -g AppleLanguages -array en
// An iPad is shot in landscape.
//
// The assistant's answer comes from a stand-in relay in this process, so no
// model or key is needed.
import { execFileSync } from 'node:child_process';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { randomUUID } from 'node:crypto';
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { BUNDLE, tapTab } from './support.ts';

const lang = process.env.STORE_LANG === 'en' ? 'en' : 'zh';
const dir = process.env.STORE_SHOTS_DIR ?? '';
const udid = process.env.E2E_IOS_DEVICE!;
const T = lang === 'en'
  ? { overview: 'Overview', tx: 'Transactions', accounts: 'Account', assistant: 'Assistant', more: 'More',
      question: 'How much did I spend this month, and on what',
      reply: 'Here is this month, by category. Dining and rent are the biggest; transport is down from last month.\n\n```visual\n{"title":"This month","unit":"CNY","blocks":[{"type":"stats","items":[{"label":"Spending","value":8645.3},{"label":"Income","value":21000},{"label":"Saved","value":12354.7}]},{"type":"treemap","items":[{"label":"Rent","value":4200},{"label":"Dining","value":2130.5},{"label":"Shopping","value":1180},{"label":"Transport","value":410.8},{"label":"Subscriptions","value":724}]}]}\n```' }
  : { overview: '概览', tx: '流水', accounts: '账户', assistant: '助手', more: '更多',
      question: '这个月花了多少，主要花在哪',
      reply: '这个月按分类看，房租和餐饮占大头；交通比上个月少了。\n\n```visual\n{"title":"本月","unit":"元","blocks":[{"type":"stats","items":[{"label":"支出","value":8645.3},{"label":"收入","value":21000},{"label":"结余","value":12354.7}]},{"type":"treemap","items":[{"label":"房租","value":4200},{"label":"餐饮","value":2130.5},{"label":"购物","value":1180},{"label":"交通","value":410.8},{"label":"订阅","value":724}]}]}\n```' };

const shot = (name: string) =>
  execFileSync('xcrun', ['simctl', 'io', udid, 'screenshot', `${dir}/${lang}-${name}.png`], { stdio: 'ignore' });

test(`store screenshots (${lang})`, async ({ device, screen }) => {
  if (!dir) return;
  const dismissAlert = async (timeout: number) => {
    const decline = screen.getByRole('button', '不允许').or(screen.getByRole('button', 'Don’t Allow')).or(screen.getByRole('button', "Don't Allow")).first();
    if (await expect(decline).toBeVisible({ timeout }).then(() => true, () => false)) await decline.tap();
  };
  const server = createServer((request, response) => {
    let body = '';
    request.on('data', (c) => { body += c; });
    request.on('end', () => {
      if (request.url === '/v1/session') {
        response.setHeader('Content-Type', 'application/json');
        response.end(JSON.stringify({ token: 't', expiresAt: new Date(Date.now() + 3600e3).toISOString(), tier: 'free', limitUSD: 0.2, spentUSD: 0.02, resetsAt: '2027-01-01T00:00:00Z' }));
        return;
      }
      response.setHeader('Content-Type', 'text/event-stream');
      for (const chunk of [{ choices: [{ index: 0, delta: { role: 'assistant', content: T.reply } }] }, { choices: [{ index: 0, delta: {}, finish_reason: 'stop' }] }])
        response.write(`data: ${JSON.stringify(chunk)}\n\n`);
      response.end('data: [DONE]\n\n');
    });
  });
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r));
  const relay = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  const choice = `<${Buffer.from(JSON.stringify({ provider: 'builtin', model: 'deepseek-flash' })).toString('hex')}>`;
  const locale = lang === 'en' ? ['-AppleLanguages', '(en)', '-AppleLocale', 'en_US'] : ['-AppleLanguages', '(zh-Hans)', '-AppleLocale', 'zh_CN'];
  await device.openApp(BUNDLE, { relaunch: true, launchArguments: ['--local-ui-testing', ...locale, '-ledger.agent.model-choice', choice,
    '-ledger.agent.assists', 'NO',
    '--env', `LEDGER_LOCAL_TEST_ID=${randomUUID().toUpperCase()}`, '--env', `LEDGER_TEST_AI_RELAY_URL=${relay}`] });
  // On an iPad, landscape: the sidebar stands beside the page instead of
  // covering it as it does in portrait.
  const viewport = await device.viewport();
  const tablet = Math.min(viewport.width, viewport.height) >= 700;
  if (tablet) await device.setOrientation('landscape-left');
  await new Promise((r) => setTimeout(r, 2000));
  await dismissAlert(3_000);
  shot('01-welcome');
  await screen.getByTestId('local-ledger-open-sample').tap();
  await new Promise((r) => setTimeout(r, 4000));
  shot('02-overview');
  // iPhone: the tab bar; iPad: the sidebar, whose rows are sidebar-<page>.
  const sidebar = await screen.getByTestId('ledger-sidebar').isVisible();
  const go = async (tab: string, page: string) =>
    sidebar ? screen.getByTestId(`sidebar-${page}`).tap() : tapTab(screen, tab);
  await go(T.tx, 'transactions'); await new Promise((r) => setTimeout(r, 2500)); shot('03-transactions');
  await go(T.accounts, 'accounts'); await new Promise((r) => setTimeout(r, 2500)); shot('04-accounts');
  await go(T.assistant, 'agent');
  const suggestion = screen.getByRole('button', T.question).first();
  await expect(suggestion).toBeVisible({ timeout: 15_000 });
  await suggestion.tap();
  // The first question asks for notification permission; decline it.
  await dismissAlert(8_000);
  await new Promise((r) => setTimeout(r, 4000));
  shot('05-assistant');
  if (tablet) await device.setOrientation('portrait');
  server.close();
});
