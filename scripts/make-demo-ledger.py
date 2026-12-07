#!/usr/bin/env python3
"""Build examples/demo-ledger, the ledger 演示模式 opens.

A year of a made-up person's money in Shanghai: salary and a year-end bonus,
rent, daily meals and coffee, groceries, transport, subscriptions, a credit
card repaid each month, monthly index-fund buys with prices, a Hong Kong
account in HKD, three trips tagged as events, AA dinners a friend pays back,
monthly balance assertions, and a few recent entries flagged ! for review.
Every name and number is invented; the random generator has a fixed seed,
so the output is the same on every run:

    python3 scripts/make-demo-ledger.py

The App moves every date forward so the newest entry falls on the day the
demo opens (LedgerSampleLedger.prepare), so the dates here only need to end
on END.
"""
import random
from datetime import date, timedelta
from decimal import ROUND_HALF_UP, Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TARGET = ROOT / "examples" / "demo-ledger"
START = date(2025, 12, 1)
END = date(2026, 11, 30)
OPEN = START - timedelta(days=1)

rng = random.Random(20261207)
CENT = Decimal("0.01")


def money(value) -> Decimal:
    return Decimal(str(value)).quantize(CENT, rounding=ROUND_HALF_UP)


def between(low: float, high: float) -> Decimal:
    return money(rng.uniform(low, high))


ACCOUNTS = [
    ("Assets:CN:Bank:CMB", "CNY", "招行储蓄卡 / 工资卡", "cash"),
    ("Assets:CN:Alipay:Balance", "CNY", "支付宝余额", None),
    ("Assets:CN:Wechat:Balance", "CNY", "微信零钱", None),
    ("Assets:CN:Alipay:Yuebao", "CNY", "余额宝", "wealth"),
    ("Assets:CN:Alipay:Fund", "CSI300,CNY", "支付宝基金 / 沪深300定投", "wealth"),
    ("Assets:CN:HousingFund", "CNY", "住房公积金", "wealth"),
    ("Assets:HK:HSBC:HKD", "HKD", "汇丰香港港币账户", "cash"),
    ("Assets:Receivable:Friends", "CNY", "朋友 AA 待收", None),
    ("Liabilities:CN:CreditCard:CMB", "CNY", "招行信用卡", None),
    ("Income:Salary", None, "工资", None),
    ("Income:Bonus", None, "年终奖", None),
    ("Income:Benefits:HousingFund", None, "公积金缴存", None),
    ("Income:Interest", None, "利息收益", None),
    ("Income:SideProject", None, "副业收入", None),
    ("Income:Reimbursement", None, "报销", None),
    ("Income:Social:RedPacket", None, "红包收入", None),
    ("Expenses:Housing:Rent", None, "房租", None),
    ("Expenses:Housing:Utilities", None, "水电燃气", None),
    ("Expenses:Food:Meals", None, "正餐外卖", None),
    ("Expenses:Food:Coffee", None, "咖啡饮品", None),
    ("Expenses:Food:Groceries", None, "买菜日用", None),
    ("Expenses:Transport:Metro", None, "地铁公交", None),
    ("Expenses:Transport:Taxi", None, "打车", None),
    ("Expenses:Communication", None, "话费宽带", None),
    ("Expenses:Digital:Subscription", None, "数字订阅", None),
    ("Expenses:Shopping:Daily", None, "日用购物", None),
    ("Expenses:Shopping:Clothing", None, "服饰鞋包", None),
    ("Expenses:Shopping:Electronics", None, "数码电器", None),
    ("Expenses:Health:Fitness", None, "运动健身", None),
    ("Expenses:Health:Medical", None, "看病买药", None),
    ("Expenses:Entertainment", None, "娱乐休闲", None),
    ("Expenses:Social:Treat", None, "请客聚餐", None),
    ("Expenses:Social:RedPacket", None, "红包礼金", None),
    ("Expenses:Travel:Tickets", None, "机票车票", None),
    ("Expenses:Travel:Hotel", None, "酒店民宿", None),
    ("Expenses:Travel:Food", None, "旅行吃喝", None),
    ("Expenses:Travel:Fun", None, "旅行游玩", None),
    ("Expenses:Education:Books", None, "书和课程", None),
    ("Expenses:Insurance", None, "保险", None),
    ("Expenses:Fees", None, "手续费", None),
    ("Equity:Opening-Balances", None, "期初余额", None),
]

OPENING = {
    "Assets:CN:Bank:CMB": money(42680),
    "Assets:CN:Alipay:Balance": money(1860),
    "Assets:CN:Wechat:Balance": money(1240),
    "Assets:CN:Alipay:Yuebao": money(58000),
    "Assets:CN:HousingFund": money(86400),
    "Liabilities:CN:CreditCard:CMB": money(-3960.40),
}
HKD_OPENING = money(12000)


class Ledger:
    def __init__(self):
        self.entries = []  # (date, order, text)
        self.balances = dict(OPENING)
        self.card_by_month = {}

    def add(self, day, payee, narration, postings, flag="*", tags=(), order=1):
        """postings: [(account, amount)], CNY; the last one may be None to balance."""
        total = sum((amount for _, amount in postings if amount is not None), Decimal(0))
        resolved = [(account, -total if amount is None else amount) for account, amount in postings]
        assert sum(amount for _, amount in resolved) == 0, (day, payee)
        for account, amount in resolved:
            self.balances[account] = self.balances.get(account, Decimal(0)) + amount
            if account == "Liabilities:CN:CreditCard:CMB" and amount < 0:
                key = (day.year, day.month)
                self.card_by_month[key] = self.card_by_month.get(key, Decimal(0)) - amount
        head = f'{day.isoformat()} {flag} "{payee}" "{narration}"'
        if tags:
            head += " " + " ".join("#" + tag for tag in tags)
        lines = [head] + [f"  {account:<36}{amount:>12} CNY" for account, amount in resolved]
        self.entries.append((day, order, "\n".join(lines)))

    def spend(self, day, payee, narration, expense, amount, source, **kwargs):
        self.add(day, payee, narration, [(expense, amount), (source, None)], **kwargs)

    def raw(self, day, text, order=1):
        self.entries.append((day, order, text))


ledger = Ledger()


def days():
    day = START
    while day <= END:
        yield day
        day += timedelta(days=1)


def workday(day):
    return day.weekday() < 5


def month_start(day):
    return day.replace(day=1)


def wallet():
    return rng.choice(["Assets:CN:Wechat:Balance", "Assets:CN:Alipay:Balance"])


CARD = "Liabilities:CN:CreditCard:CMB"
BANK = "Assets:CN:Bank:CMB"
TRIPS = {
    "spring-festival": (date(2026, 2, 13), date(2026, 2, 22)),
    "tokyo-trip": (date(2026, 5, 1), date(2026, 5, 6)),
    "hongkong-weekend": (date(2026, 7, 18), date(2026, 7, 19)),
    "chengdu-trip": (date(2026, 10, 2), date(2026, 10, 6)),
}


def trip_on(day):
    for tag, (first, last) in TRIPS.items():
        if first <= day <= last:
            return tag
    return None


CSI300_PRICE = Decimal("3.8620")
LUNCH = ["美团外卖", "食堂", "楼下面馆", "饿了么", "便利店", "沙拉店"]
DINNER = ["美团外卖", "家附近小馆", "饿了么", "兰州拉面", "日料小店"]
COFFEE = [("瑞幸咖啡", 9.9, 19.9), ("星巴克", 30, 42), ("Manner", 15, 25), ("喜茶", 16, 28)]
GROCER = ["盒马", "叮咚买菜", "山姆会员店", "全家"]
SHOPS = [
    ("淘宝", "Expenses:Shopping:Daily", "日用品", 29, 169),
    ("京东", "Expenses:Shopping:Daily", "纸巾洗衣液", 59, 199),
    ("优衣库", "Expenses:Shopping:Clothing", "衣服", 99, 499),
    ("拼多多", "Expenses:Shopping:Daily", "收纳盒", 19, 79),
]

for day in days():
    trip = trip_on(day)
    first = day.day == 1

    # Monthly fixed items.
    if first:
        ledger.spend(day, "房东", "房租", "Expenses:Housing:Rent", money(5800), BANK, order=0)
    if day.day == 5:
        ledger.add(day, "示例科技有限公司", "工资", [(BANK, money(22000)), ("Income:Salary", None)], order=0)
        ledger.add(day, "示例科技有限公司", "住房公积金", [("Assets:CN:HousingFund", money(2400)),
                                                    ("Income:Benefits:HousingFund", None)], order=0)
    if day.day == 8:
        previous = (day.replace(day=1) - timedelta(days=1))
        bill = ledger.card_by_month.get((previous.year, previous.month), Decimal(0))
        if day.month == START.month and day.year == START.year:
            bill = -OPENING[CARD]
        if bill:
            ledger.add(day, "招商银行", f"信用卡还款 {previous.month} 月账单", [(CARD, bill), (BANK, None)])
    if day.day == 10:
        ledger.spend(day, "中国移动", "话费", "Expenses:Communication", money(88), BANK)
        ledger.spend(day, "电信宽带", "宽带", "Expenses:Communication", money(99), BANK)
    if day.day == 12:
        winter = day.month in (12, 1, 2)
        summer = day.month in (7, 8)
        utilities = between(360, 460) if winter else between(320, 420) if summer else between(160, 230)
        ledger.spend(day, "国家电网", "水电燃气", "Expenses:Housing:Utilities", utilities, "Assets:CN:Alipay:Balance")
    if day.day == 15:
        units = (Decimal(2000) / CSI300_PRICE).quantize(CENT)
        cash = money(units * CSI300_PRICE)
        ledger.raw(day, f'{day.isoformat()} * "支付宝" "沪深300 定投"\n'
                        f"  Assets:CN:Alipay:Fund               {units} CSI300 {{{CSI300_PRICE} CNY}}\n"
                        f"  {BANK:<36}{-cash:>12} CNY")
        ledger.balances[BANK] -= cash
    if day.day == 16:
        ledger.add(day, "余额宝", "转入余额宝", [("Assets:CN:Alipay:Yuebao", money(4000)), (BANK, None)])
    if day.day == 28:
        interest = money(ledger.balances["Assets:CN:Alipay:Yuebao"] * Decimal("0.0013"))
        ledger.add(day, "余额宝", "收益", [("Assets:CN:Alipay:Yuebao", interest), ("Income:Interest", None)])
        ledger.raw(day, f"{day.isoformat()} price CSI300 {CSI300_PRICE} CNY", order=2)
        ledger.raw(day, f"{day.isoformat()} price HKD {money(rng.uniform(0.90, 0.93)):.4f} CNY", order=2)
        drift = Decimal(str(rng.uniform(-0.05, 0.065)))
        CSI300_PRICE = (CSI300_PRICE * (1 + drift)).quantize(Decimal("0.0001"))
    if day.day == 3:
        ledger.spend(day, "iCloud", "iCloud+ 200GB", "Expenses:Digital:Subscription", money(21), CARD)
    if day.day == 18:
        ledger.spend(day, "AI 助手", "AI 订阅", "Expenses:Digital:Subscription", money(145), CARD)
    if day.day == 21:
        ledger.spend(day, "网易云音乐", "音乐会员", "Expenses:Digital:Subscription", money(15), "Assets:CN:Alipay:Balance")
    if day.day == 25 and day.month % 3 == 0:
        ledger.spend(day, "视频网站", "季度会员", "Expenses:Digital:Subscription", money(68), CARD)
    if day.day == 2:
        ledger.spend(day, "健身房", "月卡", "Expenses:Health:Fitness", money(299), CARD)

    # Year-end bonus, side income, insurance, reimbursement.
    if day == date(2026, 2, 6):
        ledger.add(day, "示例科技有限公司", "年终奖", [(BANK, money(36000)), ("Income:Bonus", None)])
    if day.day == 20 and day.month in (1, 4, 7, 10):
        ledger.add(day, "设计工作室", "副业 · 插画稿费", [("Assets:CN:Alipay:Balance", between(2400, 4200)),
                                                ("Income:SideProject", None)])
    if day == date(2026, 3, 9):
        ledger.spend(day, "保险公司", "年度医疗险", "Expenses:Insurance", money(1260), BANK)
    if day == date(2026, 6, 24):
        ledger.spend(day, "航空公司", "北京出差机票", "Expenses:Travel:Tickets", money(1380), CARD)
    if day == date(2026, 7, 6):
        ledger.add(day, "示例科技有限公司", "出差报销", [(BANK, money(1380)), ("Income:Reimbursement", None)])

    # Top-ups keep the wallets above a few hundred yuan.
    for account in ("Assets:CN:Wechat:Balance", "Assets:CN:Alipay:Balance"):
        if ledger.balances[account] < 800:
            ledger.add(day, "招商银行", "转入" + ("微信零钱" if "Wechat" in account else "支付宝"),
                       [(account, money(1500)), (BANK, None)], order=0)

    if trip == "spring-festival":
        if day == TRIPS[trip][0]:
            ledger.spend(day, "12306", "上海—武汉高铁往返", "Expenses:Travel:Tickets", money(1076), CARD, tags=[trip])
        if day == date(2026, 2, 16):
            ledger.spend(day, "家人", "除夕红包", "Expenses:Social:RedPacket", money(3000), BANK, tags=[trip])
            ledger.add(day, "家人", "压岁钱", [("Assets:CN:Wechat:Balance", money(888)), ("Income:Social:RedPacket", None)], tags=[trip])
        if day == date(2026, 2, 18):
            ledger.spend(day, "商场", "给爸妈买羽绒服", "Expenses:Shopping:Clothing", money(1680), CARD, tags=[trip])
        if rng.random() < 0.5:
            ledger.spend(day, "便利店", "零食饮料", "Expenses:Food:Groceries", between(18, 66), wallet(), tags=[trip])
        continue
    if trip == "tokyo-trip":
        if day == TRIPS[trip][0]:
            ledger.spend(day, "航空公司", "上海—东京往返机票", "Expenses:Travel:Tickets", money(3860), CARD, tags=[trip])
            ledger.spend(day, "酒店预订平台", "新宿酒店 5 晚", "Expenses:Travel:Hotel", money(4350), CARD, tags=[trip])
        ledger.spend(day, "居酒屋", "晚饭", "Expenses:Travel:Food", between(180, 420), CARD, tags=[trip])
        ledger.spend(day, "便利店", "早餐", "Expenses:Travel:Food", between(30, 70), CARD, tags=[trip])
        if day.day in (2, 4):
            ledger.spend(day, "Suica", "交通卡充值", "Expenses:Travel:Fun", money(260), CARD, tags=[trip])
        if day.day == 3:
            ledger.spend(day, "美术馆", "门票", "Expenses:Travel:Fun", money(150), CARD, tags=[trip])
            ledger.spend(day, "药妆店", "伴手礼", "Expenses:Shopping:Daily", money(860), CARD, tags=[trip])
        continue
    if trip == "hongkong-weekend":
        if day == TRIPS[trip][0]:
            ledger.spend(day, "12306", "上海—香港高铁", "Expenses:Travel:Tickets", money(1120), CARD, tags=[trip])
        continue
    if trip == "chengdu-trip":
        if day == TRIPS[trip][0]:
            ledger.spend(day, "航空公司", "上海—成都往返机票", "Expenses:Travel:Tickets", money(1640), CARD, tags=[trip])
            ledger.spend(day, "民宿", "宽窄巷子民宿 4 晚", "Expenses:Travel:Hotel", money(1520), CARD, tags=[trip])
        ledger.spend(day, "火锅店", "火锅", "Expenses:Travel:Food", between(120, 320), wallet(), tags=[trip])
        if day.day == 4:
            ledger.spend(day, "熊猫基地", "门票", "Expenses:Travel:Fun", money(110), wallet(), tags=[trip])
        continue

    # Everyday spending.
    if workday(day):
        ledger.spend(day, "上海地铁", "通勤", "Expenses:Transport:Metro", money(rng.choice([4, 5, 6]) * 2), "Assets:CN:Alipay:Balance")
        ledger.spend(day, rng.choice(LUNCH), "午饭", "Expenses:Food:Meals", between(22, 48), wallet())
        if rng.random() < 0.55:
            payee, low, high = rng.choice(COFFEE)
            ledger.spend(day, payee, "咖啡", "Expenses:Food:Coffee", between(low, high), wallet())
        if rng.random() < 0.35:
            ledger.spend(day, rng.choice(DINNER), "晚饭", "Expenses:Food:Meals", between(28, 72), wallet())
        if rng.random() < 0.08:
            ledger.spend(day, "滴滴出行", "加班打车回家", "Expenses:Transport:Taxi", between(38, 86), CARD)
    else:
        if rng.random() < 0.7:
            ledger.spend(day, rng.choice(GROCER), "买菜", "Expenses:Food:Groceries", between(86, 360), CARD)
        if rng.random() < 0.4:
            ledger.spend(day, "滴滴出行", "打车", "Expenses:Transport:Taxi", between(22, 68), CARD)
        if rng.random() < 0.25:
            ledger.spend(day, "电影院", "看电影", "Expenses:Entertainment", between(45, 98), wallet())
        if rng.random() < 0.18:
            friend = rng.choice(["小周", "阿杰", "Lily"])
            total = between(320, 760)
            share = money(total / 2)
            ledger.add(day, "餐厅", f"和{friend}吃饭，我先付", [("Expenses:Social:Treat", total - share),
                                                         ("Assets:Receivable:Friends", share), (CARD, None)])
            ledger.add(min(day + timedelta(days=2), END), friend, "AA 还款", [("Assets:CN:Wechat:Balance", share),
                                                              ("Assets:Receivable:Friends", None)], order=3)
    if rng.random() < 0.09:
        payee, expense, narration, low, high = rng.choice(SHOPS)
        ledger.spend(day, payee, narration, expense, between(low, high), CARD)
    if rng.random() < 0.02:
        ledger.spend(day, "药房", "感冒药", "Expenses:Health:Medical", between(36, 128), wallet())
    if rng.random() < 0.025:
        ledger.spend(day, "书店", "买书", "Expenses:Education:Books", between(39, 128), CARD)

    if day == date(2026, 9, 12):
        ledger.spend(day, "Apple Store", "新手机", "Expenses:Shopping:Electronics", money(6999), CARD)
    if day == date(2026, 11, 11):
        ledger.spend(day, "京东", "双十一 · 空气净化器", "Expenses:Shopping:Electronics", money(1299), CARD)

# The Hong Kong weekend, from the HKD account.
hk_day = TRIPS["hongkong-weekend"][0]
hkd_lines = [("茶餐厅", "早餐", "Expenses:Travel:Food", 86), ("书店", "买书", "Expenses:Education:Books", 268),
             ("烧腊店", "晚饭", "Expenses:Travel:Food", 312), ("山顶缆车", "缆车票", "Expenses:Travel:Fun", 176)]
for index, (payee, narration, expense, amount) in enumerate(hkd_lines):
    day = hk_day + timedelta(days=index // 2)
    ledger.raw(day, f'{day.isoformat()} * "{payee}" "{narration}" #hongkong-weekend\n'
                    f"  {expense:<36}{money(amount):>12} HKD\n"
                    f"  {'Assets:HK:HSBC:HKD':<36}{-money(amount):>12} HKD")

# Monthly balance assertions on the bank card, the morning after each month.
running = OPENING[BANK]
bank_by_day = {}
for day, order, text in sorted(ledger.entries, key=lambda item: (item[0], item[1])):
    for line in text.splitlines()[1:]:
        parts = line.split()
        if parts and parts[0] == BANK:
            running += Decimal(parts[1])
    bank_by_day[day] = running
check = month_start(START)
while True:
    nxt = (check.replace(day=28) + timedelta(days=4)).replace(day=1)
    if nxt > END:
        break
    last = max(d for d in bank_by_day if d < nxt)
    ledger.raw(nxt, f"{nxt.isoformat()} balance {BANK} {bank_by_day[last]} CNY", order=-1)
    check = nxt

# The last few entries wait for review, the way shortcut and import entries do.
recent = [i for i, (day, order, text) in enumerate(ledger.entries)
          if day > END - timedelta(days=9) and ' * "' in text and "#" not in text.splitlines()[0]
          and any(word in text for word in ("滴滴", "淘宝", "京东", "拼多多", "盒马", "电影院"))]
for index in recent[-4:]:
    day, order, text = ledger.entries[index]
    ledger.entries[index] = (day, order, text.replace(" * ", " ! ", 1))


def write(path: Path, text: str):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def main():
    if TARGET.exists():
        for file in sorted(TARGET.rglob("*"), reverse=True):
            file.unlink() if file.is_file() else file.rmdir()
    months = sorted({(day.year, day.month) for day, _, _ in ledger.entries})
    includes = "\n".join(f'include "transactions/{y}/{m:02d}.bean"' for y, m in months)
    write(TARGET / "main.bean", f'''; 演示账本: made-up data for 演示模式 (scripts/make-demo-ledger.py).
option "title" "演示账本"
option "operating_currency" "CNY"
option "booking_method" "FIFO"

include "commodities.bean"
include "accounts.bean"
include "prices.bean"
{includes}
''')
    write(TARGET / "commodities.bean", f'''{OPEN.isoformat()} commodity CNY
{OPEN.isoformat()} commodity HKD
{OPEN.isoformat()} commodity CSI300
  name: "沪深300指数基金"
''')
    lines = ["; Made-up accounts for 演示模式."]
    for account, currency, alias, group in ACCOUNTS:
        head = f"{OPEN.isoformat()} open {account}" + (f" {currency}" if currency else "")
        lines.append(head)
        lines.append(f'  alias: "{alias}"')
        if group:
            lines.append(f'  group: "{group}"')
        lines.append("")
    write(TARGET / "accounts.bean", "\n".join(lines))
    opening = [f'{OPEN.isoformat()} * "期初余额" "开始记账时的余额"']
    for account, amount in OPENING.items():
        opening.append(f"  {account:<36}{amount:>12} CNY")
    opening.append(f"  {'Equity:Opening-Balances':<36}{-sum(OPENING.values()):>12} CNY")
    opening += ["", f'{OPEN.isoformat()} * "期初余额" "港币账户"',
                f"  {'Assets:HK:HSBC:HKD':<36}{HKD_OPENING:>12} HKD",
                f"  {'Equity:Opening-Balances':<36}{-HKD_OPENING:>12} HKD"]
    prices = [f"{OPEN.isoformat()} price HKD 0.9180 CNY", f"{OPEN.isoformat()} price CSI300 3.8620 CNY"]
    by_month = {}
    for day, order, text in ledger.entries:
        if " price " in text.splitlines()[0]:
            prices.append(text)
        else:
            by_month.setdefault((day.year, day.month), []).append((day, order, text))
    write(TARGET / "prices.bean", "; Made-up prices for valuation.\n" + "\n".join(prices) + "\n")
    for (year, month), entries in by_month.items():
        body = [text for _, _, text in sorted(entries, key=lambda item: (item[0], item[1]))]
        if (year, month) == months[0]:
            body = ["\n".join(opening)] + body
        write(TARGET / "transactions" / str(year) / f"{month:02d}.bean", "\n\n".join(body) + "\n")
    count = sum(1 for _, _, text in ledger.entries if '"' in text.splitlines()[0])
    print(f"wrote {TARGET.relative_to(ROOT)}: {count} transactions in {len(months)} months")


main()
