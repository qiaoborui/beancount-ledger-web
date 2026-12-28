const ed=screen.getByRole('textbox').first();
await ed.fill("SELECT payee, sum(value) AS total\nFROM transactions\nWHERE date >= '2026-12-01' AND type = 'expense'\nGROUP BY payee\nORDER BY total DESC\nLIMIT 6"); await wait(900); await shot('b-bql-q','out');
const m=await record('bean-bql', async()=>{await wait(500);mark('run');await screen.getByText('全部运行').first().tap();mark('ran');await wait(3500);}); await shot('b-bql-r','out');
return m;
