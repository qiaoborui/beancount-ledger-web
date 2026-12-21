// 内置模型: with the App's relay the assistant needs no API key, only the
// user's consent to send the conversation. A stand-in
// relay runs in this process on the Mac, which the simulator reaches at
// 127.0.0.1; the debug build is pointed at it with LEDGER_TEST_AI_RELAY_URL.
// It answers /v1/session with a token and streams one reply, so the test
// covers the whole path: the App's credential, the native core's token
// exchange, and a turn sent to the relay with that token.
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { expect } from 'e2e';
import { test } from '@e2e-dev/mobile';
import { createEmptyLedger, openLocal } from './local.ts';
import { swipeUntilVisible, tapTab } from './support.ts';

// The purchase is switched off in the shipped build for now
// (LedgerAssistantAccess.purchasesEnabled); these tests turn it on.
const PURCHASES = { LEDGER_TEST_PURCHASES: '1', LEDGER_TEST_ASSISTANT_CACHE: 'none' };
const REPLY = '内置模型已接通，先说说你常用哪些卡？';

/** `-ledger.agent.model-choice` as an old-style plist data value. */
function choiceArgument(choice: object) {
  return `<${Buffer.from(JSON.stringify(choice)).toString('hex')}>`;
}

async function startRelay(options: { spent?: boolean } = {}) {
  const seen = { sessions: 0, chats: [] as string[] };
  const server = createServer((request, response) => {
    let body = '';
    request.on('data', (chunk) => { body += chunk; });
    request.on('end', () => {
      if (request.url === '/v1/session') {
        seen.sessions += 1;
        const parsed = JSON.parse(body || '{}');
        response.setHeader('Content-Type', 'application/json');
        response.end(JSON.stringify({
          token: 'e2e-token', expiresAt: new Date(Date.now() + 3_600_000).toISOString(),
          tier: parsed.signedTransaction ? 'pro' : 'free', limitUSD: 0.2, spentUSD: 0.05,
          resetsAt: '2027-01-01T00:00:00Z',
        }));
        return;
      }
      if (request.url === '/v1/chat/completions') {
        seen.chats.push(String(request.headers.authorization));
        if (options.spent) {
          response.statusCode = 402;
          response.setHeader('Content-Type', 'application/json');
          response.end(JSON.stringify({ error: { message: '本月的内置模型额度已用完', type: 'quota_exceeded', code: 'quota_exceeded' } }));
          return;
        }
        response.setHeader('Content-Type', 'text/event-stream');
        const chunks = [
          { choices: [{ index: 0, delta: { role: 'assistant', content: REPLY } }] },
          { choices: [{ index: 0, delta: {}, finish_reason: 'stop' }] },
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

test('AI 开账 runs on the built-in model with no API key', async ({ device, screen }) => {
  const relay = await startRelay();
  try {
    await openLocal(device, {
      env: { ...PURCHASES, LEDGER_TEST_AI_RELAY_URL: relay.url, LEDGER_TEST_ASK_AI_CONSENT: '1' },
      args: ['-ledger.agent.model-choice', choiceArgument({ provider: 'builtin', model: 'deepseek-flash' })],
    });

    await screen.getByTestId('local-ledger-open-ai-onboarding').tap();
    // No 接上模型 card; first the consent, naming who receives the
    // conversation (App Review 5.1.2(i)), and nothing is sent before it.
    await expect(screen.getByTestId('ai-consent')).toBeVisible({ timeout: 15_000 });
    await expect(screen.getByTestId('ai-onboarding-setup-model')).not.toBeVisible();
    expect(relay.seen.chats).toHaveLength(0);
    await screen.getByTestId('ai-consent-agree').tap();
    // Agreeing starts the conversation; its first answer came through the
    // relay.
    await expect(screen.getByText(REPLY)).toBeVisible({ timeout: 30_000 });
    await expect(screen.getByTestId('ai-onboarding-setup-model')).not.toBeVisible();
    expect(relay.seen.sessions).toBeGreaterThanOrEqual(1);
    expect(relay.seen.chats[0]).toBe('Bearer e2e-token');

    // 模型与密钥 shows the way to the one purchase page in place of a key;
    // the page shows the allowance and the install id.
    await screen.getByTestId('ledger-setup-more').tap();
    await screen.getByTestId('ledger-setup-model-settings').tap();
    await expect(screen.getByTestId('ledger-agent-api-key')).not.toBeVisible();
    await expect(screen.getByTestId('assistant-entry')).toBeVisible({ timeout: 10_000 });
    // The card is one button (UIKit); its state is read with its name.
    await expect(screen.getByTestId('assistant-entry')).toHaveAccessibleName(/试用中/);
    await screen.getByTestId('assistant-entry').tap();
    await expect(screen.getByTestId('assistant-unlock-page')).toBeVisible({ timeout: 10_000 });
    await swipeUntilVisible(screen, screen.getByTestId('assistant-allowance'), 'up', 8);
    await expect(screen.getByTestId('assistant-allowance')).toBeVisible({ timeout: 10_000 });
    // The install id the privacy policy tells a user to quote is on the page.
    await swipeUntilVisible(screen, screen.getByTestId('assistant-install-id'), 'up', 6);
    await expect(screen.getByTestId('assistant-install-id')).toBeVisible();
  } finally {
    await relay.close();
  }
});

test('a spent allowance during AI setup offers the subscription', async ({ device, screen }) => {
  const relay = await startRelay({ spent: true });
  try {
    await openLocal(device, {
      env: { ...PURCHASES, LEDGER_TEST_AI_RELAY_URL: relay.url },
      args: ['-ledger.agent.model-choice', choiceArgument({ provider: 'builtin', model: 'deepseek-flash' })],
    });
    await screen.getByTestId('local-ledger-open-ai-onboarding').tap();
    await expect(screen.getByTestId('ai-onboarding-error').first()).toBeVisible({ timeout: 30_000 });
    await expect(screen.getByText('本月的内置模型额度已用完').first()).toBeVisible();
    // The relay's JSON is not shown; what to do is.
    await expect(screen.getByText(/quota_exceeded/)).toHaveCount(0);
    await screen.getByRole('button', '查看额度与订阅').tap();
    await expect(screen.getByTestId('assistant-unlock-page')).toBeVisible({ timeout: 10_000 });
    await swipeUntilVisible(screen, screen.getByTestId('assistant-restore'), 'up', 8);
    await expect(screen.getByTestId('assistant-restore')).toBeVisible();
  } finally {
    await relay.close();
  }
});

test('a quick answer is not interrupted by the notification prompt', async ({ device, screen }) => {
  const relay = await startRelay();
  try {
    await openLocal(device, {
      env: { LEDGER_TEST_AI_RELAY_URL: relay.url },
      args: ['-ledger.agent.model-choice', choiceArgument({ provider: 'builtin', model: 'deepseek-flash' }), '-ledger.agent.assists', 'NO'],
    });
    await screen.getByTestId('local-ledger-open-sample').tap();
    await expect(screen.getByText('财务概览')).toBeVisible({ timeout: 40_000 });
    await tapTab(screen, 'Pilot');
    // The empty page's suggested question was written by the stand-in relay
    // too (suggestions are a model call), so it carries the reply's text.
    const starter = screen.getByRole('button', REPLY).first();
    await expect(starter).toBeVisible({ timeout: 15_000 });
    const before = relay.seen.chats.length;
    await starter.tap();
    await expect.poll(() => relay.seen.chats.length, { timeout: 30_000 }).toBeGreaterThan(before);
    // Permission is asked only when an answer runs long (8 s); this one
    // came at once, so no system prompt covers it.
    await new Promise((resolve) => setTimeout(resolve, 3_000));
    await expect(screen.getByRole('button', '不允许')).toHaveCount(0);
  } finally {
    await relay.close();
  }
});

test('an own key needs a purchase, and the trial can go back to the built-in model', async ({ device, screen }) => {
  const relay = await startRelay();
  try {
    await openLocal(device, {
      env: { ...PURCHASES, LEDGER_TEST_AI_RELAY_URL: relay.url, LEDGER_TEST_AGENT_KEY: 'ui-test-key' },
      args: ['-ledger.agent.model-choice', choiceArgument({ provider: 'anthropic', model: 'claude-sonnet-4-5' }),
        '-ledger.agent.suggestions', 'NO', '-ledger.agent.assists', 'NO', '-ledger.agent.memory', 'NO'],
    });
    await createEmptyLedger(screen);
    await tapTab(screen, 'Pilot');
    // Nothing bought: the saved key stays unused, and the trial's way back is offered.
    await expect(screen.getByTestId('ledger-agent-locked-message')).toBeVisible({ timeout: 20_000 });
    await expect(screen.getByRole('button', '查看购买方案')).toBeVisible();
    await screen.getByRole('button', '改用内置模型试用').tap();
    await expect(screen.getByTestId('ledger-agent-locked-message')).toBeHidden({ timeout: 10_000 });
    expect(relay.seen.chats).toHaveLength(0);
  } finally {
    await relay.close();
  }
});
