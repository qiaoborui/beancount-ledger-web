await tapTab(screen, T.tx); await wait(2200); await shot('auto-tx-1','out');
await tapTab(screen, T.more); await wait(1200); await screen.getByText(/^导入/).first().tap(); await wait(2500); await shot('auto-i-home','out'); return 'ok';
