await shot('b-tx','out');
await tapTab(screen,T.more); await wait(1500); await shot('cx1','try');
const q=screen.getByText(/BQL/).first(); if(await q.isVisible()){await q.tap(); await wait(2000); await shot('cx2','try');} return 'ok';
