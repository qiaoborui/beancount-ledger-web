await screen.getByText('浏览、编辑与导出文件').first().tap(); await wait(1800); await shot('b-files','out'); return 'ok';
