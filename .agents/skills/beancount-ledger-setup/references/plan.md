# plan.json

```json
{
  "title": "我的账本",
  "currency": "CNY",
  "asOf": "2026-11-30",
  "accounts": [
    {"name": "招商银行储蓄卡(1234)", "account": "Assets:Bank:CMB", "balance": "19870.00",
     "instruments": ["招商银行储蓄卡(1234)", "招商银行(1234)"]},
    {"name": "微信零钱", "account": "Assets:Wallet:WeChat:LingQian", "balance": "320.50", "instruments": ["零钱"]},
    {"name": "招行信用卡(5678)", "account": "Liabilities:CreditCard:CMB", "balance": "543.00", "dueDay": 18,
     "instruments": ["招商银行信用卡(5678)"]},
    {"name": "汇丰美元", "account": "Assets:Bank:HSBC", "currency": "USD", "balance": "1000.00"}
  ],
  "categories": [
    {"name": "餐饮", "account": "Expenses:Food"},
    {"name": "交通", "account": "Expenses:Transport"},
    {"name": "工资", "account": "Income:Career:Salary"}
  ],
  "rules": [
    {"match": "地铁|公交|滴滴", "account": "Expenses:Transport"},
    {"hint": "餐饮美食", "account": "Expenses:Food"},
    {"match": "信用卡还款", "account": "Liabilities:CreditCard:CMB"}
  ],
  "rows": {
    "wechat:12": {"account": "Expenses:Food"},
    "alipay:30": {"skip": "和 cmb:8 是同一笔"}
  },
  "rates": [{"date": "2026-11-30", "currency": "USD", "rate": "7.05"}],
  "bills": ["alipay.csv", "wechat.csv", "cmb.csv"]
}
```

| 字段 | 说明 |
| --- | --- |
| `title`、`currency` | 账本名称，主要币种 |
| `asOf` | 余额是哪天收盘时的，默认今天。这天之后的账单照记，不影响核对 |
| `start` | 从哪天开账，默认账单里最早的一天。更早的不记 |
| `accounts` | 用户自己的钱和债。`balance` 是现在的余额；负债写**欠多少，正数**，多还了写负数 |
| `accounts[].instruments` | 账单里怎么称呼它。支付宝、微信对同一张卡的写法不同，都列上，要和 `read_bill.py` 打印的一致 |
| `accounts[].dueDay` | 信用卡还款日，1 到 31，软件的现金流页会用 |
| `accounts[].group` | 软件里的分组，一般不写。可选 `cash`、`wealth`（理财）、`credit`、`liability`、`receivable`（应收） |
| `categories` | 收入和支出分类 |
| `rules` | 从上到下，第一条符合的生效。`match` 是正则，匹配“对方 摘要”；`hint` 等于明细里的 `hint` 列（支付宝的交易分类、微信的交易类型）。两个都写则都要符合。支出规则只管支出和退款，收入规则只管收入；指向 `Assets`、`Liabilities` 的规则把那一笔记成转账 |
| `rows` | 只改某一笔，键是明细的 `id`。`account` 是分类，或转账的另一头；`skip` 写不记的原因；明细里其他列也能改 |
| `rates` | 外币换成主要币种的汇率，可不写，软件里能更新 |
| `bills` | `read_bill.py` 写出的明细，相对 `plan.json` 的路径 |

期初余额不用填：脚本用现在的余额减去账单里的进出倒推。

## 明细的列

`amount` 是 `instrument` 这个账户的变化，出去是负数。`kind`：

- `expense`、`income`；`refund` 退款冲减原来的支出分类，没有规则时沿用同一商户的分类。
- `transfer` 自己账户之间，从 `instrument` 到 `counter`（`amount` 为正时反过来）。不同币种还要 `counter_amount`，写到账金额。
- `unknown` 账单没说方向，如支付宝的“不计收支”，必须在 `rows` 里写 `account`：支出或收入分类，或转去的账户。钱是从那个账户转来的，再写上正的 `amount`。

`fee` 是手续费，单独记一笔，进以 `:Fees` 结尾的分类。

## 账户怎么起名

路径用英文，每段以大写字母或数字开头，只含字母、数字和 `-`；`name` 用用户自己的叫法。有卡号的，把**尾号写进 `name`**，软件导入新账单时靠它认卡。一个账户只放一种币种，同一张卡有两种币种就开两个，如 `Assets:Bank:HSBC:HKD`、`Assets:Bank:HSBC:USD`。同一家银行两张卡，末尾加尾号：`Assets:Bank:CMB:1234`。

下面和软件自带的预设一致（`App/LedgerMobile/Sources/AccountPresetModels.swift`），优先用这些：

| 是什么 | 路径 |
| --- | --- |
| 储蓄卡 | `Assets:Bank:` + `ICBC` 工行、`CCB` 建行、`BOC` 中行、`ABC` 农行、`COMM` 交行、`PSBC` 邮储、`CMB` 招行、`SPDB` 浦发、`CITIC` 中信、`CMBC` 民生、`CIB` 兴业、`PAB` 平安、`CGB` 广发、`CEB` 光大、`HSBC` 汇丰、`Wise` |
| 信用卡 | `Liabilities:CreditCard:` + 同样的银行代码，`Huabei` 花呗、`Baitiao` 白条、`MeituanYuefu` 美团月付 |
| 钱包 | `Assets:Wallet:WeChat:LingQian` 零钱、`Assets:Wallet:WeChat:LingQianTong` 零钱通、`Assets:Wallet:Alipay:Balance` 支付宝余额、`Assets:Wallet:Alipay:YuEBao` 余额宝、`Assets:Wallet:PayPal` |
| 现金 | `Assets:Cash:CNY` |
| 理财 | `Assets:Investment:` + `Brokerage` 证券、`MutualFund` 基金、`Pension` 养老金。先按总市值记一个金额，持仓以后在软件里补 |
| 贷款 | `Liabilities:Loan:Mortgage` 房贷、`Liabilities:Loan:ConsumerLoan` |
| 别人欠我 | `Assets:Receivable:Lent`、`Assets:Receivable:Deposit` 押金 |

| 分类 | 路径 |
| --- | --- |
| 餐饮 | `Expenses:Food`，细分 `Dining`、`Takeaway`、`Groceries`、`Coffee`、`Snacks` |
| 购物 | `Expenses:Shopping`，`DailyGoods`、`Electronics`、`Appliances` |
| 交通 | `Expenses:Transport`，`Public`、`Taxi`、`Fuel`、`Parking`、`Travel` |
| 服饰美容 | `Expenses:Apparel`，`Clothing`、`Beauty`、`PersonalCare` |
| 居家 | `Expenses:Home`，`Rent`、`Utilities`、`Telecom`、`Maintenance` |
| 娱乐 | `Expenses:Entertainment`，`Leisure`、`Games`、`Subscriptions`、`Tourism` |
| 医疗、健身、教育 | `Expenses:Health`、`Expenses:Fitness`、`Expenses:Education` |
| 人情、宠物、养车 | `Expenses:Social`、`Expenses:Pets`、`Expenses:Vehicle` |
| 利息、手续费 | `Expenses:Finance:Interest`、`Expenses:Finance:Fees` |
| 收入 | `Income:Career:Salary`、`Income:Career:Bonus`、`Income:Freelance:Gig`、`Income:Investment:Interest`、`Income:Gifts:RedPacket`、`Income:Refund:Reimbursement` |

`Expenses:Other` 和 `Income:Other` 会自动加上，没分类的自动进 `Expenses:Unknown`、`Income:Unknown`。

## 生成的文件

```text
main.bean                         选项和 include
commodities.bean  accounts.bean   币种；账户和分类，中文名在 alias
prices.bean  opening.bean         汇率；期初余额
transactions/2026/11.bean         每月一个文件
imports/remembered-accounts.yaml  付款方式对应的账户，软件导入时用
```

- 入口文件直接 include 月份文件，软件才会按这套目录继续写，而不是另建 `beanpilot/`。
- 交易带账单的 `orderId` 和 `method`：软件靠前者跳过记过的，靠后者认付款方式。
- 没有 `balance` 断言：以后补导更早的账单会让它报错，整个账本都写不进去。余额由脚本在生成时核对。
- 不用插件，软件只支持 Beancount 自带的一部分。
- 一套完整的示例账单和 `plan.json` 在仓库的 `examples/ledger-setup-bills`。
- 自部署的网页版导入账单还要各渠道的规则文件，见 `examples/preview-ledger/imports`；App 不需要。
