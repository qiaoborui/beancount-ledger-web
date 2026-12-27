// The guide to exporting a bill from each app and bank, at /bills/.
// An item is [name, rows]; a row is [kind, recognized, path, text]. `recognized`
// says that LedgerCore knows the file (server/internal/app/import_providers.go
// and import_table_columns.go); the rest goes through its general table, email
// or PDF reader, and the page says so. Steps name the menus of other people's
// apps, so look at them now and then, and move the date in `checked` when you do.

const zh = {
  title: '账单怎么导出',
  lead: '先在来源那边导出文件，再交给 BeanPilot。下面是每一家的入口，以及导进来会怎样。',
  link: '每一家怎么导出',
  footer: '账单导出指南',
  checked: '2026 年 12 月整理。各家的入口常会调整，对不上时先在它的 App 里搜“账单”或“流水”，也欢迎<a href="{issues}">告诉我们</a>。',
  steps: [
    ['导出', '在支付 App、手机银行或网银里导出，多数会发到你的邮箱。能选格式就选 CSV 或 Excel，读起来最准。'],
    ['交给 BeanPilot', '在邮件或“文件”里点分享，选“存入 BeanPilot”；也可以打开 App 的导入页选文件。压缩包不用先解开。'],
    ['核对，再写入', '有密码就输入一次，只用来打开这份账单，不会保存。逐笔看过，确认后才进账本。'],
  ],
  recognized: '直接识别',
  general: '可以试',
  legend: '“直接识别”是 App 认得的格式。“可以试”走通用读取，PDF 要逐笔核对，表格第一次要确认哪一列是日期和金额。',
  groups: [
    { id: 'pay', title: '支付和购物', items: [
      ['支付宝', [['CSV', 1, ['我的', '账单', '右上角“…”', '开具交易流水证明', '用于个人对账'], '一次最长 12 个月，压缩包发到邮箱。解压密码不在邮件里，回支付宝的“开具记录”查看。别选“用于材料证明”，那是盖章的 PDF。']]],
      ['微信支付', [['Excel', 1, ['我', '服务', '钱包', '账单', '右上角“…”', '下载账单', '用于个人对账'], '一次最长一年。接收方式选“微信”，文件由“微信支付”服务号发来，没有密码，7 天内有效；选“邮箱”的话，解压码也在这个服务号里。']]],
      ['美团', [['CSV', 1, ['我的', '钱包', '账单', '右上角“下载账单”'], '在美团 App 里操作，外卖 App 不能导出。一次最长 3 个月，发到邮箱。美团余额和月付不在导出范围里。']]],
      ['京东', [['CSV', 1, ['我的', '我的钱包', '账单', '右上角菜单', '账单导出（仅限个人对账）'], '发到邮箱。白条付款的订单也在里面。']]],
    ] },
    { id: 'banks', title: '内地银行', lead: '储蓄卡流水，手机银行大多只给 PDF；信用卡最省事的是电子邮件账单。邮件可以存成 EML，或者打印成 PDF 再导入。', items: [
      ['招商银行', [
        ['信用卡', 1, ['掌上生活', '搜索“账单补寄”', '选账单月份'], 'PDF 发到邮箱。'],
        ['储蓄卡', 0, ['招商银行 App', '搜索“流水打印”', '高级筛选'], '打开“展示交易对手信息”和“展示完整卡号”。得到加密的 PDF，解压码在申请记录里。'],
      ]],
      ['建设银行', [
        ['信用卡', 1, ['邮箱里的电子账单'], '直接导入邮件即可，EML、网页和 PDF 都认得。'],
        ['储蓄卡', 1, ['账户查询', '明细', '右上角“…”', '明细导出'], '能选格式就选 Excel，并勾选完整显示对方户名。只给 PDF 时也可以试。'],
      ]],
      ['工商银行', [
        ['网银 CSV', 1, ['个人网银', '账户明细查询', '下载'], '储蓄卡和信用卡的 CSV 都认得。'],
        ['储蓄卡', 0, ['手机银行', '账户', '更多', '历史明细打印'], '申请时把“是否加密”选成“否”，PDF 发到邮箱。'],
      ]],
      ['中信银行', [
        ['信用卡', 1, ['信用卡网站', '扫码登录', '账单查询', '账单下载'], '得到 Excel。邮件账单要选“电邮明细账单”，总账版没有逐笔交易。'],
        ['储蓄卡', 0, ['手机银行', '账户', '交易明细', '右上角“…”', '流水证明'], 'PDF，可以直接下载。'],
      ]],
      ['浦发银行', [
        ['储蓄卡', 1, ['个人网银', '交易明细', '下载 Excel'], '只用手机的话，在 App 里搜“打印交易流水”，PDF 也可以试。'],
        ['信用卡', 0, ['信用卡网银', '账单查询', '下载'], '邮件里只有链接，没有账单，要到网银下载。'],
      ]],
      ['农业银行', [
        ['储蓄卡', 0, ['我的账户', '明细查询', '右上角导出'], '加密的 PDF 发到邮箱，解压码在申请记录里。'],
        ['信用卡', 0, ['邮箱里的电子对账单'], '导入邮件，核对一遍列。'],
      ]],
      ['中国银行', [
        ['储蓄卡', 0, ['更多', '助手', '交易流水打印'], 'PDF 可以在申请记录里直接下载，密码也在那里，保留 7 天。超过 3500 笔要分几次。'],
        ['信用卡', 0, ['邮箱里的电子对账单'], '账单日后第三天发出。'],
      ]],
      ['交通银行', [
        ['储蓄卡', 0, ['搜索“交易明细”', '导出交易明细', '电子版'], '打开“展示对方账户信息”。PDF 发到邮箱。'],
        ['信用卡', 0, ['买单吧', '搜索“账单补发”', '选账单月份'], '账单发到邮箱。'],
      ]],
      ['兴业银行', [
        ['储蓄卡', 0, ['我的', '账户查询', '交易明细', '导出明细'], '不发邮箱，会发到微信或 QQ，从那里分享给 BeanPilot。'],
      ]],
      ['广发银行', [
        ['储蓄卡', 0, ['账户查询', '交易明细', '右上角“流水打印”'], '压缩包发到邮箱，解压密码在申请记录里。'],
      ]],
    ] },
    { id: 'abroad', title: '香港和海外', lead: '多数要用电脑浏览器登录网页版。Wise 和 Revolut 在手机 App 里就能导。', items: [
      ['汇丰香港', [
        ['信用卡、储蓄', 1, ['网上理财', '选账户或信用卡', '交易记录', '下载', 'CSV'], '信用卡和储蓄户口的 CSV 都认得。'],
        ['结单', 0, ['eStatements & eAdvices', '选月份'], '只有 PDF，可以查到近 7 年。上面的 CSV 更准。'],
      ]],
      ['PayPal', [['CSV', 1, ['Activity', '下载图标', 'Custom', '选 CSV'], '一次最长 12 个月，最早到 7 年前。日期写法随地区不同，第一次要确认一下。']]],
      ['Wise', [['CSV', 1, ['头像', 'Statements and reports', 'Statements', 'CSV'], '网页和 App 都可以，一次最长 365 天。']]],
      ['Revolut', [['Excel', 1, ['Accounts', '选币种账户', '…', 'Statement', 'Excel'], '每个币种的账户各导一份。没入账和被撤销的交易不会导入。']]],
      ['Capital One', [['CSV', 1, ['选信用卡', 'Statements & documents', 'Download transactions', 'CSV'], '在网页上操作，日期范围自己选。']]],
      ['BMO', [['CSV', 1, ['Online Banking', '选账户', 'Transactions', 'Download', 'CSV'], '一次最长 123 天。']]],
      ['TD 加拿大', [['CSV', 0, ['EasyWeb', '选账户', 'Account Activity', '页面底部', 'Spreadsheet (.CSV)'], '文件没有表头，第一次要确认哪一列是什么。']]],
      ['其他银行', [['标准格式', 1, ['网银', '下载或导出交易', 'OFX、QFX、QBO、QIF、CAMT.053 或 MT940'], '这些是银行通用的格式，哪家的都能读。没有的话选 CSV 或 Excel。']]],
    ] },
  ],
  notes: [
    ['同一笔出现在两份账单里', '用微信付的京东订单，微信和京东的账单里各有一笔。同一天、同金额的会标成重复，默认不写入；两边日期或金额不一样时要自己看一眼。'],
    ['压缩包打不开', '少数银行用的加密方式 App 读不了。在电脑上解开，再导入里面的文件。'],
    ['扫描件和截图', '里面没有文字，读不出来。换成 CSV 或 Excel；设置过 Pilot 的话也可以交给它读，文件会发给你选的模型。'],
    ['证券和加密货币', '盈透、海通、华西、火币、OKLink 这类记录带着持仓和成本，现在还不能导入。'],
    ['文件大小', '一份最大 10 MB，太大就按时间分几次导出。'],
  ],
  notesTitle: '导入时会遇到的',
};

const en = {
  title: 'How to export your statements',
  lead: 'Export the file where the money moved, then hand it to BeanPilot. Here is where each one keeps it, and what happens when you import it.',
  link: 'How to export from each one',
  footer: 'Export guide',
  checked: 'Put together in December 2026. Menus move often: if one doesn’t match, search the app for “statement”, and <a href="{issues}">let us know</a>.',
  steps: [
    ['Export', 'Use the payment app, the bank’s website or its app. Pick CSV or Excel when you can; they read most accurately.'],
    ['Hand it over', 'Share the file from Mail or Files and choose Save to BeanPilot, or open Import in the app. ZIP files can stay zipped.'],
    ['Review, then write', 'Type the password once if there is one. It only opens this file and isn’t saved. Nothing enters the ledger until you confirm.'],
  ],
  recognized: 'Recognized',
  general: 'Worth a try',
  legend: '“Recognized” is a format the app knows. “Worth a try” goes through the general reader: check each entry of a PDF, and confirm the date and amount columns of a table once.',
  groups: [
    { id: 'abroad', title: 'Banks and wallets', lead: 'Most need the website on a computer. Wise and Revolut also export from the phone app.', items: [
      ['PayPal', [['CSV', 1, ['Activity', 'Download icon', 'Custom', 'CSV'], 'Up to 12 months at a time, back to 7 years ago. Dates are written differently by region, so you confirm them once.']]],
      ['Wise', [['CSV', 1, ['Your initials', 'Statements and reports', 'Statements', 'CSV'], 'On the web or in the app, up to 365 days at a time.']]],
      ['Revolut', [['Excel', 1, ['Accounts', 'Pick a currency', '…', 'Statement', 'Excel'], 'One file for each currency. Pending and reverted transactions are left out.']]],
      ['Capital One', [['CSV', 1, ['Your card', 'Statements & documents', 'Download transactions', 'CSV'], 'On the website, for the dates you choose.']]],
      ['BMO', [['CSV', 1, ['Online Banking', 'Your account', 'Transactions', 'Download', 'CSV'], 'Up to 123 days at a time.']]],
      ['TD Canada', [['CSV', 0, ['EasyWeb', 'Your account', 'Account Activity', 'Bottom of the page', 'Spreadsheet (.CSV)'], 'The file has no header row, so you say once which column is which.']]],
      ['HSBC Hong Kong', [
        ['Cards, savings', 1, ['Online Banking', 'Your card or account', 'Transaction history', 'Download', 'CSV'], 'Card and savings files are both recognized.'],
        ['Statements', 0, ['eStatements & eAdvices', 'Pick a month'], 'PDF only, going back 7 years. The CSV above is more accurate.'],
      ]],
      ['Any other bank', [['Standard files', 1, ['Website', 'Download or export transactions', 'OFX, QFX, QBO, QIF, CAMT.053 or MT940'], 'These formats are the same at every bank. If yours has none of them, pick CSV or Excel.']]],
    ] },
    { id: 'pay', title: 'Chinese wallets and shops', items: [
      ['Alipay', [['CSV', 1, ['我的', '账单', '…', '开具交易流水证明', '用于个人对账'], 'Up to 12 months, sent to your email as a ZIP. The password isn’t in the email: look under 开具记录 in Alipay.']]],
      ['WeChat Pay', [['Excel', 1, ['我', '服务', '钱包', '账单', '…', '下载账单', '用于个人对账'], 'Up to a year. Have it sent by WeChat (微信) and there is no password; by email, the code comes from the WeChat Pay account.']]],
      ['Meituan', [['CSV', 1, ['我的', '钱包', '账单', '下载账单'], 'Up to 3 months, by email. Use the Meituan app, not Meituan Waimai.']]],
      ['JD', [['CSV', 1, ['我的', '我的钱包', '账单', '☰', '账单导出（仅限个人对账）'], 'Sent to your email.']]],
    ] },
    { id: 'banks', title: 'Banks in mainland China', lead: 'Bank apps mostly give a PDF for debit cards. For credit cards the emailed statement is easiest: save the email as EML, or print it to PDF.', items: [
      ['China Merchants Bank', [
        ['Credit', 1, ['掌上生活', '账单补寄'], 'A PDF by email.'],
        ['Debit', 0, ['招商银行 App', '流水打印', '高级筛选'], 'Turn on 展示交易对手信息. The PDF is locked; its code is in the request history.'],
      ]],
      ['CCB', [
        ['Credit', 1, ['Emailed statement'], 'Import the email itself, as EML, a web page or PDF.'],
        ['Debit', 1, ['账户查询', '明细', '…', '明细导出'], 'Pick Excel if it is offered. A PDF is worth a try.'],
      ]],
      ['ICBC', [
        ['Online CSV', 1, ['个人网银', '账户明细查询', '下载'], 'Debit and credit card files are both recognized.'],
        ['Debit', 0, ['手机银行', '账户', '更多', '历史明细打印'], 'Choose 否 for encryption to get an open PDF.'],
      ]],
      ['CITIC', [
        ['Credit', 1, ['Card website', '账单查询', '账单下载'], 'An Excel file.'],
        ['Debit', 0, ['手机银行', '交易明细', '…', '流水证明'], 'A PDF you can download right away.'],
      ]],
      ['SPDB', [['Debit', 1, ['个人网银', '交易明细', 'Excel'], 'In the app, search for 打印交易流水 to get a PDF instead.']]],
      ['ABC', [['Debit', 0, ['我的账户', '明细查询', 'Export, top right'], 'A locked PDF by email; its code is in the request history.']]],
      ['Bank of China', [['Debit', 0, ['更多', '助手', '交易流水打印'], 'Download the PDF from the request history, where its password is too.']]],
      ['Bank of Communications', [
        ['Debit', 0, ['交易明细', '导出交易明细', '电子版'], 'A PDF by email.'],
        ['Credit', 0, ['买单吧', '账单补发'], 'The statement comes by email.'],
      ]],
      ['CIB', [['Debit', 0, ['我的', '账户查询', '交易明细', '导出明细'], 'Goes to WeChat or QQ; share it to BeanPilot from there.']]],
      ['CGB', [['Debit', 0, ['账户查询', '交易明细', '流水打印'], 'A ZIP by email; its password is in the request history.']]],
    ] },
  ],
  notes: [
    ['One purchase on two statements', 'A shop order paid with a wallet is on both statements. The same day and amount is marked as a duplicate and left out; when either differs, have a look yourself.'],
    ['A ZIP that won’t open', 'A few banks use an encryption the app can’t read. Unzip it on a computer and import the file inside.'],
    ['Scans and screenshots', 'There is no text in them to read. Use CSV or Excel, or hand the file to Pilot, which sends it to the model you chose.'],
    ['Stocks and crypto', 'Records from brokers and exchanges, such as Interactive Brokers, carry holdings and cost, and can’t be imported yet.'],
    ['File size', 'Up to 10 MB each. Export a shorter period if yours is larger.'],
  ],
  notesTitle: 'Good to know',
};

export default { zh, en };
