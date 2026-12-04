// 助手自动写入后的变更摘要，以及助手聊天里交易表格的分类列。
//
// A stand-in relay (see builtin-model.e2e.ts) plays the model: for the write
// test it asks the app for write_file, bean_check, then answers. The app
// writes the validated change at once (the default 自动写入 policy) and the
// card under the answer must say how many transactions it added and which
// category each went to, read from the commit and not from the model's words.
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { tapTab } from './support.ts';

/** `-ledger.agent.model-choice` as an old-style plist data value. */
function choiceArgument(choice: object) {
  return `<${Buffer.from(JSON.stringify(choice)).toString('hex')}>`;
}

const MODEL = ['-ledger.agent.model-choice', choiceArgument({ provider: 'builtin', model: 'deepseek-flash' }),
  '-ledger.agent.suggestions', 'NO', '-ledger.agent.assists', 'NO', '-ledger.agent.memory', 'NO'];

const LEDGER = `option "title" "e2e"
option "operating_currency" "CNY"

2026-01-01 open Assets:Cash CNY
2026-01-01 open Expenses:Food CNY
  alias: "餐饮"
2026-01-01 open Expenses:Transport CNY
  alias: "交通"

2026-12-01 * "麦当劳" "午餐"
  Expenses:Food  35.00 CNY
  Assets:Cash

2026-12-02 * "星巴克" "咖啡"
  Expenses:Food  28.00 CNY
  Assets:Cash

2026-12-03 * "滴滴" "打车"
  Expenses:Transport  18.50 CNY
  Assets:Cash
`;

type Reply = { text: string } | { tool: string; args: object };

/**
 * A relay whose model follows `script`: one entry per model call of the turn,
 * in order. A call after the script ends answers "好的".
 */
async function startRelay(script: Reply[]) {
  const seen = { chats: 0, tools: [] as string[] };
  const server = createServer((request, response) => {
    let body = '';
    request.on('data', (chunk) => { body += chunk; });
    request.on('end', () => {
      if (request.url === '/v1/session') {
        response.setHeader('Content-Type', 'application/json');
        response.end(JSON.stringify({
          token: 'e2e-token', expiresAt: new Date(Date.now() + 3_600_000).toISOString(),
          tier: 'free', limitUSD: 0.2, spentUSD: 0.05, resetsAt: '2027-01-01T00:00:00Z',
        }));
        return;
      }
      if (request.url === '/v1/chat/completions') {
        const step = script[seen.chats] ?? { text: '好的' };
        seen.chats += 1;
        response.setHeader('Content-Type', 'text/event-stream');
        const delta = 'text' in step
          ? { role: 'assistant', content: step.text }
          : { role: 'assistant', tool_calls: [{ index: 0, id: `call_${seen.chats}`, type: 'function',
              function: { name: step.tool, arguments: JSON.stringify(step.args) } }] };
        if ('tool' in step) seen.tools.push(step.tool);
        const chunks = [
          { choices: [{ index: 0, delta }] },
          { choices: [{ index: 0, delta: {}, finish_reason: 'text' in step ? 'stop' : 'tool_calls' }] },
          { choices: [], usage: { prompt_tokens: 100, completion_tokens: 10 } },
        ];
        for (const chunk of chunks) response.write(`data: ${JSON.stringify(chunk)}\n\n`);
        response.end('data: [DONE]\n\n');
        return;
      }
      response.statusCode = 404;
      response.end();
    });
  });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = (server.address() as AddressInfo).port;
  return { url: `http://127.0.0.1:${port}`, seen, close: () => new Promise((resolve) => server.close(resolve)) };
}

async function ask(screen: import('e2e').Screen, question: string) {
  await tapTab(screen, '助手');
  const input = screen.getByTestId('ledger-agent-input');
  await expect(input).toBeVisible({ timeout: 20_000 });
  await input.fill(question);
  await screen.getByTestId('ledger-agent-send').tap();
}

const WRITE_SCRIPT: Reply[] = [
  { tool: 'write_file', args: { path: 'main.bean', content: LEDGER } },
  { tool: 'bean_check', args: {} },
  { text: '已经整理好了三笔消费。' },
];

test('an automatic write shows how many transactions it added and each category', async ({ device, screen }) => {
  const relay = await startRelay(WRITE_SCRIPT);
  try {
    await openLocal(device, { env: { LEDGER_TEST_AI_RELAY_URL: relay.url }, args: MODEL });
    await createEmptyLedger(screen);
    await ask(screen, '记三笔：麦当劳午餐 35、星巴克咖啡 28、滴滴打车 18.5');

    // Written without asking, and the card is read from the commit.
    const card = screen.getByTestId('ledger-agent-written');
    await expect(card).toBeVisible({ timeout: 60_000 });
    expect(relay.seen.tools).toEqual(['write_file', 'bean_check']);
    await expect(screen.getByText('已写入账本').first()).toBeVisible();
    await expect(screen.getByTestId('ledger-agent-write-headline')).toHaveText('新增 3 笔');
    // 餐饮 2、交通 1, by the names the ledger gives the accounts.
    await expect(screen.getByTestId('ledger-agent-write-breakdown-added')).toHaveText(/餐饮 2、交通 1/);
    // Three rows fit without folding: each has its payee and its category.
    await expect(screen.getByTestId('ledger-agent-write-row')).toHaveCount(3);
    await expect(screen.getByText('麦当劳').first()).toBeVisible();
    await expect(screen.getByText('星巴克').first()).toBeVisible();
    await expect(screen.getByText('滴滴').first()).toBeVisible();
    await expect(screen.getByTestId('ledger-category-tag').first()).toBeVisible();

    // The way back is on the card, and says what was undone.
    await screen.getByTestId('ledger-agent-undo').tap();
    await expect(screen.getByText('已撤销这次写入')).toBeVisible({ timeout: 30_000 });
    await expect(screen.getByTestId('ledger-agent-undo')).not.toBeVisible();
  } finally {
    await relay.close();
  }
});

test('the write summary keeps every category readable at the largest text size', async ({ device, screen }) => {
  const relay = await startRelay(WRITE_SCRIPT);
  try {
    await openLocal(device, {
      env: { LEDGER_TEST_AI_RELAY_URL: relay.url },
      args: [...MODEL, '-UIPreferredContentSizeCategoryName', 'UICTContentSizeCategoryAccessibilityXXXL'],
    });
    await createEmptyLedger(screen);
    await ask(screen, '记三笔：麦当劳午餐 35、星巴克咖啡 28、滴滴打车 18.5');
    await expect(screen.getByTestId('ledger-agent-written')).toBeVisible({ timeout: 60_000 });
    // The category is its own line of text, not cut to fit beside the amount.
    await expect(screen.getByText(/餐饮/).first()).toBeVisible();
    await expect(screen.getByTestId('ledger-agent-undo')).toBeVisible();
  } finally {
    await relay.close();
  }
});

// The table a reply draws after an import: a transactions block always says
// where each entry went, and a table without a category column is pointed out.
const TABLE_REPLY = [
  '导入了三笔：',
  '```visual',
  JSON.stringify({ blocks: [
    { type: 'transactions', title: '本次导入', items: [
      { date: '2026-12-01', payee: '麦当劳', narration: '午餐', account: 'Expenses:Food', amount: -35 },
      { date: '2026-12-02', payee: '神秘商户', narration: '', amount: -99 },
    ] },
    { type: 'table', title: '明细', columns: ['日期', '商家', { title: '金额', numeric: true }], rows: [
      { cells: ['12-01', '麦当劳', '35.00'] },
      { cells: ['12-02', '神秘商户', '99.00'] },
    ] },
  ] }),
  '```',
].join('\n');

test('a table the assistant draws after an import shows categories and flags a missing column', async ({ device, screen }) => {
  const relay = await startRelay([{ text: TABLE_REPLY }]);
  try {
    await openLocal(device, { env: { LEDGER_TEST_AI_RELAY_URL: relay.url }, args: MODEL });
    await createEmptyLedger(screen);
    await ask(screen, '导入这份账单');
    await expect(screen.getByText('麦当劳').first()).toBeVisible({ timeout: 60_000 });
    // Each entry says where it went: the account the model gave, by the
    // name the ledger knows it by (a fresh ledger has none, so its path)...
    await expect(screen.getByText(/Food/).first()).toBeVisible();
    // ...and the entry it gave no account for reads 未分类, never nothing.
    await expect(screen.getByText(/未分类/).first()).toBeVisible();
    // The plain table has no 分类 column: the app says so and offers to ask.
    await expect(screen.getByTestId('ledger-agent-table-missing-category')).toBeVisible();
    await expect(screen.getByTestId('ledger-agent-table-ask-category')).toBeVisible();
  } finally {
    await relay.close();
  }
});
