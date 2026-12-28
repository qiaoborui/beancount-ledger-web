await screen.getByText('查询').first().tap(); await wait(2500); await shot('cx2','try');
await screen.getByRole('button',/商户排行/).first().tap().catch(()=>{}); await wait(2500); await shot('cx3','try'); return 'ok';
