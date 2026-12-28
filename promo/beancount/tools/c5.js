const Q="SELECT month, sum(value) AS total\nFROM postings\nWHERE account LIKE 'Expenses:Food:%'\n  AND date >= '2026-07-01'\nGROUP BY month\nORDER BY month";
await screen.getByRole('button','返回上一页').first().tap(); await wait(1200); await screen.getByText('查询').first().tap(); await wait(2000); await shot('cx4','try');
const ed=screen.getByRole('textbox').first(); await ed.fill(Q); await wait(700); await shot('b-bql-q','out'); await screen.getByText('全部运行').first().tap(); await wait(3000); await shot('b-bql-r','out'); return 'ok';
