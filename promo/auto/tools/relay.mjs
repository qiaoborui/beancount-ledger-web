// Stand-in relay for the footage: answers from the made-up ledgers' own figures.
import { createServer } from 'node:http';
import { readFileSync, readdirSync, appendFileSync } from 'node:fs';
const here = new URL('..', import.meta.url).pathname;
const TODAY = '2026-12-27', MONTH = '2026-12';
const r2 = (n) => Math.round(n * 100) / 100;
const fmt = (n) => n.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
function load(lang) {
  const cur = lang === 'zh' ? 'CNY' : 'USD', txs = [];
  for (const y of ['2025', '2026']) for (const f of readdirSync(`${here}ledgers/${lang}/transactions/${y}`).sort()) {
    let t = null;
    for (const l of readFileSync(`${here}ledgers/${lang}/transactions/${y}/${f}`, 'utf8').split('\n')) {
      const h = l.match(/^(\d{4}-\d\d-\d\d) [*!] "(.*?)" "(.*?)"(.*)$/);
      if (h) { t = { date: h[1], payee: h[2], narration: h[3], tags: h[4].match(/#\S+/g) ?? [], posts: [] }; txs.push(t); continue; }
      const p = l.match(/^  (\S+)\s+(-?[\d.]+) (\w+)$/);
      if (p && t && p[3] === cur) t.posts.push({ account: p[1], amount: +p[2] });
    }
  }
  return txs;
}
const isExp = (p) => p.account.startsWith('Expenses:');
const sum = (a) => a.reduce((x, y) => x + y, 0);
function facts(lang) {
  const txs = load(lang);
  const exp = (m) => sum(txs.filter((t) => t.date.startsWith(m)).flatMap((t) => t.posts.filter(isExp).map((p) => p.amount)));
  const inc = (m) => -sum(txs.filter((t) => t.date.startsWith(m)).flatMap((t) => t.posts.filter((p) => p.account.startsWith('Income:')).map((p) => p.amount)));
  const cats = (m) => { const c = {}; for (const t of txs) if (t.date.startsWith(m)) for (const p of t.posts) if (isExp(p)) { const k = p.account.split(':')[1]; c[k] = (c[k] ?? 0) + p.amount; } return Object.entries(c).sort((a, b) => b[1] - a[1]); };
  return { txs, exp, inc, cats };
}
const N = { zh: { Housing: '居住', Food: '餐饮', Transport: '交通', Communication: '通信', Digital: '数字订阅', Shopping: '购物', Health: '健康', Entertainment: '娱乐', Social: '人情', Travel: '旅行', Education: '学习', Insurance: '保险', Fees: '手续费' },
  en: { Housing: 'Housing', Food: 'Food', Transport: 'Transport', Communication: 'Phone & internet', Digital: 'Subscriptions', Shopping: 'Shopping', Health: 'Health', Entertainment: 'Entertainment', Social: 'Friends', Travel: 'Travel', Education: 'Books', Insurance: 'Insurance', Fees: 'Fees' } };
function trip(lang) {
  const zh = lang === 'zh', { txs } = facts(lang), e = txs.filter((t) => t.tags.includes('#tokyo-trip'));
  const by = {}, day = {};
  for (const t of e) for (const p of t.posts) if (isExp(p)) { by[p.account] = (by[p.account] ?? 0) + p.amount; if (!/Tickets|Hotel/.test(p.account)) day[t.date] = (day[t.date] ?? 0) + p.amount; }
  const total = sum(Object.values(by));
  const names = zh ? { 'Expenses:Travel:Tickets': '机票', 'Expenses:Travel:Hotel': '住宿', 'Expenses:Travel:Food': '吃饭', 'Expenses:Travel:Fun': '交通和门票', 'Expenses:Shopping:Daily': '伴手礼' }
    : { 'Expenses:Travel:Tickets': 'Flights', 'Expenses:Travel:Hotel': 'Hotel', 'Expenses:Travel:Food': 'Food', 'Expenses:Travel:Fun': 'Transit & tickets', 'Expenses:Shopping:Daily': 'Souvenirs' };
  const v = { unit: zh ? '元' : 'USD', blocks: [
    { type: 'stats', items: [{ label: zh ? '一共' : 'Total', value: r2(total) }, { label: zh ? '每天' : 'Per day', value: r2(total / 6) }] },
    { type: 'ranking', title: zh ? '花在哪' : 'Where it went', items: Object.entries(by).sort((a, b) => b[1] - a[1]).map(([k, x]) => ({ label: names[k], value: r2(x) })) },
    { type: 'chart', kind: 'bar', height: 130, title: zh ? '在当地每天花的' : 'Daily spending there', labels: Object.keys(day).sort().map((d) => zh ? `${+d.slice(8)}日` : `May ${+d.slice(8)}`), series: [{ name: zh ? '支出' : 'Spent', values: Object.keys(day).sort().map((d) => r2(day[d])) }] }] };
  const share = Math.round((by['Expenses:Travel:Tickets'] + by['Expenses:Travel:Hotel']) / total * 100);
  return [{ tool: 'search_transactions', args: { query: '#tokyo-trip', limit: 100 } },
    { text: zh ? `东京这趟 6 天一共花了 **${fmt(total)} 元**，机票和住宿占了 ${share}%。\n\n` : `The 6 days in Tokyo came to **$${fmt(total)}**. Flights and the hotel were ${share}% of it.\n\n`, visual: v,
      after: '' }];
}
function month(lang) {
  const zh = lang === 'zh', { exp, inc, cats } = facts(lang), c = cats(MONTH);
  const ms = ['2026-07', '2026-08', '2026-09', '2026-10', '2026-11', '2026-12'];
  const spent = exp(MONTH), got = inc(MONTH), top = c.slice(0, 6), rest = sum(c.slice(6).map((x) => x[1]));
  const EN = ['Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  const v = { unit: zh ? '元' : 'USD', blocks: [
    { type: 'stats', items: [{ label: zh ? '支出' : 'Spent', value: r2(spent) }, { label: zh ? '结余' : 'Saved', value: r2(got - spent) }] },
    { type: 'treemap', items: [...top.map(([k, x]) => ({ label: N[lang][k], value: r2(x) })), { label: zh ? '其他' : 'Other', value: r2(rest) }] },
    { type: 'chart', kind: 'bar', height: 130, title: zh ? '近 6 个月支出' : 'Spending, last 6 months', labels: ms.map((m, i) => zh ? `${+m.slice(5)}月` : EN[i]), series: [{ name: zh ? '支出' : 'Spent', values: ms.map((m) => r2(exp(m))) }] }] };
  const h = Math.round(c[0][1] / spent * 100);
  return [{ tool: 'get_ledger_summary', args: { start: '2026-12-01', end: '2027-01-01' } },
    { tool: 'run_bql', args: { query: "SELECT account, sum(value) AS total FROM postings WHERE account LIKE 'Expenses:%' AND date >= '2026-12-01' GROUP BY account ORDER BY total DESC" } },
    { text: zh ? `12 月到今天花了 **${fmt(spent)} 元**，存下 ${fmt(got - spent)} 元。${N.zh[c[0][0]]}占 ${h}%，其次是${N.zh[c[1][0]]}和${N.zh[c[2][0]]}。\n\n`
      : `You have spent **$${fmt(spent)}** so far in December and kept $${fmt(got - spent)}. ${N.en[c[0][0]]} is ${h}% of it, then ${N.en[c[1][0]].toLowerCase()} and ${N.en[c[2][0]].toLowerCase()}.\n\n`, visual: v, after: '' }];
}
function write(lang) {
  const zh = lang === 'zh', path = 'transactions/2026/12.bean', text = readFileSync(`${here}ledgers/${lang}/${path}`, 'utf8').trimEnd();
  const last = text.split('\n\n').at(-1);
  const entry = zh ? `${TODAY} * "日料店" "和小林吃午饭，AA"\n  Expenses:Food:Meals                       118.00 CNY\n  Assets:CN:Wechat:Balance                  118.00 CNY\n  Liabilities:CN:CreditCard:CMB            -236.00 CNY`
    : `${TODAY} * "Sushi bar" "Lunch with Sam, split"\n  Expenses:Food:Meals                        32.00 USD\n  Assets:Wallet:Venmo                        32.00 USD\n  Liabilities:CreditCard:Visa               -64.00 USD`;
  return [{ tool: 'get_accounts', args: { activeOnly: true } }, { tool: 'read_file', args: { path } },
    { tool: 'edit_file', args: { path, old_string: last, new_string: last + '\n\n' + entry } }, { tool: 'bean_check', args: {} },
    { text: zh ? '记好了：今天中午日料 236 元，招行信用卡付的。小林转来的 118 元进了微信零钱，所以你自己的餐饮支出是 **118 元**。'
      : 'Done: lunch today was $64 on the Visa. Sam’s $32 went to Venmo, so your own dining cost is **$32**.' }];
}
function bill() {
  const a = JSON.parse(readFileSync(`${here}tools/auto.json`, 'utf8')), path = 'transactions/2026/12.bean', text = readFileSync(`${here}ledgers/auto/${path}`, 'utf8').trimEnd(), last = text.split('\n\n').at(-1);
  const v = { unit: '元', blocks: [{ type: 'transactions', title: '补上的 7 笔', items: a.miss.map(([date, payee, narration, n, account]) => ({ date, payee, narration, account, amount: -n })) }] };
  return [{ tool: 'list_attachments', args: {} }, { tool: 'get_accounts', args: { activeOnly: true } },
    { tool: 'reconcile_attachment', args: { id: 'a1', headerRow: a.headerRow - 2, dateColumn: '交易时间', amountColumn: '金额', directionColumn: '收/支', descriptionColumns: ['交易对方', '商品说明'], accounts: ['Assets:CN:Alipay:Balance'], start: '2026-12-20', end: '2026-12-27', toleranceDays: 0 } },
    { tool: 'read_file', args: { path } }, { tool: 'edit_file', args: { path, old_string: last, new_string: last + '\n\n' + a.text } }, { tool: 'bean_check', args: {} },
    { tool: 'archive_statement', args: { id: 'a1', provider: 'alipay', dateStart: '2026-12-20', dateEnd: '2026-12-26' } },
    { text: `账单一共 **${a.n} 笔**，${fmt(a.total)} 元。${a.n - a.miss.length} 笔账本里已经有了，缺的 **${a.miss.length} 笔**补上了，共 ${fmt(a.sum)} 元。\n\n`, visual: v, after: '' }];
}
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
createServer((q, s) => {
  let b = ''; q.on('data', (c) => { b += c; });
  q.on('end', async () => {
    if (q.url === '/v1/session') { s.setHeader('Content-Type', 'application/json'); return s.end(JSON.stringify({ token: 't', expiresAt: new Date(Date.now() + 36e5).toISOString(), tier: 'pro', limitUSD: 5, spentUSD: 0.4, resetsAt: '2027-01-01T00:00:00Z' })); }
    if (q.url !== '/v1/chat/completions') { s.statusCode = 404; return s.end(); }
    const body = JSON.parse(b || '{}'), ms = body.messages ?? [], str = (c) => typeof c === 'string' ? c : (c ?? []).map((p) => p.text ?? '').join('');
    const at = ms.map((m) => m.role).lastIndexOf('user'), user = str(ms[at]?.content), done = ms.slice(at + 1).filter((m) => m.role === 'tool');
    const turn = body.tools?.length > 0;
    const lang = readFileSync(`${here}tools/lang`, 'utf8').trim();
    let script = [{ text: lang === 'zh' ? '好的。' : 'OK.' }];
    if (turn) script = /账单/.test(user) ? bill() : /东京|Tokyo/.test(user) ? trip(lang) : /小林|Sam/.test(user) ? write(lang) : month(lang);
    else if (/suggestions/.test(b)) {
      const L = readFileSync(`${here}tools/lang`, 'utf8').trim(), next = /预测记账 App/.test(b), zh = L === 'zh';
      const list = !next ? (zh ? ['东京那趟一共花了多少', '这个月花了多少，主要花在哪', '餐饮比上个月多了还是少了', '把这个月的订阅列出来'] : ['How much did the Tokyo trip cost', 'Where did my money go this month', 'Is dining up or down on last month', 'List my subscriptions'])
        : /东京|Tokyo/.test(b) ? (zh ? ['和成都那趟比呢'] : ['How does that compare with Denver?']) : /小林|Sam/.test(b) ? (zh ? ['这个月吃饭还剩多少预算'] : ['How much food budget is left?']) : (zh ? ['餐饮都花在哪几家'] : ['Which places did I eat at most?']);
      script = [{ text: JSON.stringify({ suggestions: list }) }];
    } else if (/东京|Tokyo/.test(b)) script = [{ text: lang === 'zh' ? '东京之行花费' : 'Tokyo trip cost' }];
    const step = script[done.length] ?? { text: '' };
    appendFileSync(`${here}logs/relay.log`, `${new Date().toISOString()} turn=${turn} step=${done.length} ${step.tool ?? 'text'} user=${user.slice(-60)} lastTool=${done.length ? str(done.at(-1).content).slice(0, 160).replace(/\n/g, ' ') : ''}\n`);
    s.setHeader('Content-Type', 'text/event-stream');
    const send = (o) => s.write(`data: ${JSON.stringify(o)}\n\n`), delta = (d, f = null) => send({ choices: [{ index: 0, delta: d, finish_reason: f }] });
    delta({ role: 'assistant' });
    if (step.tool) {
      await wait(450);
      delta({ tool_calls: [{ index: 0, id: `call_${Date.now()}`, type: 'function', function: { name: step.tool, arguments: JSON.stringify(step.args) } }] });
      delta({}, 'tool_calls');
    } else {
      if (turn) await wait(500);
      const out = async (t, n, ms) => { const c = [...t]; for (let i = 0; i < c.length; i += n) { delta({ content: c.slice(i, i + n).join('') }); if (turn) await wait(ms); } };
      const k = lang === 'zh' ? 1 : 3;
      await out(step.text, 2 * k, 60);
      if (step.visual) await out('```visual\n' + JSON.stringify(step.visual) + '\n```', 14, 24);
      if (step.after) await out(step.after, 2 * k, 60);
      delta({}, 'stop');
    }
    send({ choices: [], usage: { prompt_tokens: 100, completion_tokens: 10 } });
    s.end('data: [DONE]\n\n');
  });
}).listen(47813, '127.0.0.1');
if (process.argv[2] === 'dump') { for (const l of ['zh', 'en']) console.log(JSON.stringify([trip(l), month(l), write(l)], null, 1)); process.exit(); }
