await screen.getByTestId('manual-entry-more').tap(); await wait(900); await screen.getByTestId('manual-entry-postings').or(screen.getByRole('button','分录与元数据')).first().tap(); await wait(1500); await shot('b-post-ok','out');
const a=screen.getByTestId('transaction-edit-posting-amount-1'); await a.fill('-35.8'); await wait(600); await screen.getByTestId('transaction-edit-keyboard-done').tap().catch(()=>{}); await wait(1000); await shot('b-post-off','out');
await screen.getByTestId('transaction-edit-save').tap(); await wait(1500); await shot('b-post-err','out'); return 'ok';
