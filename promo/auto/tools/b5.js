await screen.getByTestId('BackButton').first().tap(); await wait(1200);
const m = await record('auto-import2', async () => { await wait(500); mark('w'); await screen.getByRole('button',/写入 9/).first().tap(); mark('w2'); await wait(2500); await shot('ic0','try'); await screen.getByRole('button',/确认保存/).first().tap(); mark('c'); await wait(4500); });
await shot('auto-i-done','out'); await screen.getByRole('button',/^完成/).first().tap().catch(()=>{}); await wait(2000); await shot('auto-i-home2','out');
await open(LANG); await wait(3500); await shot('ic1','try'); await tapTab(screen,T.ov); await wait(2200); await shot('auto-ov-2','out'); await tapTab(screen,T.tx); await wait(2200); await shot('auto-tx-2','out'); return m;
