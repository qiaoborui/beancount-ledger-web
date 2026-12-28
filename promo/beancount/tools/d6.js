await tapTab(screen,T.tx); await wait(1000); await screen.getByTestId('transaction-create-local').tap(); await wait(1200);
for(const c of '38.5')await screen.getByTestId('manual-entry-key-'+c).tap();
await screen.getByTestId('manual-entry-note').tap(); await wait(900); await screen.getByTestId('manual-entry-payee').fill('楼下面馆'); await screen.getByTestId('manual-entry-narration').fill('午饭'); await screen.getByTestId('manual-entry-note-done').tap(); await wait(1000);
await screen.getByTestId('manual-entry-more').tap(); await wait(800); await screen.getByTestId('manual-entry-postings').or(screen.getByRole('button','分录与元数据')).first().tap(); await wait(1300);
await screen.getByTestId('transaction-edit-save').tap(); await wait(2500); await shot('b-conf2','out');
await screen.getByTestId('bookkeeping-confirm-save').tap(); await wait(700); await shot('b-done0','out'); await wait(2500); await shot('b-done','out'); return 'ok';
