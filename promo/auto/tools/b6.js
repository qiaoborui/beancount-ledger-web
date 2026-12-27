const m = await record('auto-tx', async () => { await wait(600); mark('go'); await wait(9500); }); return m;
