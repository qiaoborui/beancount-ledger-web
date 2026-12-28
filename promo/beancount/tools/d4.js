await open(LANG); await wait(3000); await shot('b-ov','out'); await tapTab(screen,T.ac); await wait(1800); await shot('b-ac','out');
await tapTab(screen,T.more); await wait(1000); await screen.getByRole('button','投资').first().tap(); await wait(2500); await shot('b-inv','out'); await screen.getByRole('button',T.back).first().tap(); await wait(1000);
await screen.getByRole('button','预算').first().tap(); await wait(2000); await shot('b-bud','out'); await screen.getByRole('button',T.back).first().tap(); await wait(1000);
await tapTab(screen,T.tx); await wait(1000); await screen.getByText('餐厅').first().tap(); await wait(1800); await shot('b-tx','out'); return 'ok';
