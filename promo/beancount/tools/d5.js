await open(LANG); await wait(2800); await tapTab(screen,T.more); await wait(1000); await screen.getByRole('button',/^设置/).first().tap(); await wait(1500); return 'ok';
