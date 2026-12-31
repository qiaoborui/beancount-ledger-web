#!/usr/bin/env python3
"""Build a new BeanPilot ledger from plan.json and the rows of read_bill.py.

  build_ledger.py work/plan.json --preview          what would be booked, writes nothing
  build_ledger.py work/plan.json -o ~/Documents/我的账本

plan.json is described in references/plan.md. The ledger is written only when
every row is booked or skipped with a reason, every balance equals what the
user gave, and Beancount accepts it. Building again replaces the files of the
last build, and refuses once anything in the folder was changed since. No
dependencies outside the standard library.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
from collections import Counter, defaultdict
from datetime import date
from decimal import Decimal, InvalidOperation
from pathlib import Path

OWN = ("Assets:", "Liabilities:")
# The rule of server/mobileagent/onboarding.go: English parts, below a root.
ACCOUNT = re.compile(r"(Assets|Liabilities|Income|Expenses)(:[A-Z0-9][A-Za-z0-9-]*)+")
CURRENCY = re.compile(r"[A-Z]([A-Z0-9._-]{0,22}[A-Z0-9])?")
WALLETS = ("alipay", "wechat")
WALLET_WORDS = re.compile("支付宝|财付通|微信|余额宝|零钱|alipay|tenpay|wechat|weixin", re.I)
OPENING = "Equity:Opening-Balances"
UNKNOWN = {"Expenses": ("Expenses:Unknown", "待分类支出"), "Income": ("Income:Unknown", "待分类收入")}
GROUPS = ("cash", "wealth", "credit", "liability", "receivable")
BEANCOUNT = "beancount==3.2.3"
PLAN_KEYS = {"title", "currency", "start", "asOf", "accounts", "categories", "rules", "rows", "bills", "rates"}


class PlanError(Exception):
    """What has to be settled before a ledger can be written, one line each."""

    def __init__(self, *problems: str):
        super().__init__("\n".join(problems))
        self.problems = problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("plan", type=Path)
    parser.add_argument("-o", "--output", type=Path, help="folder of the new ledger")
    parser.add_argument("--preview", action="store_true", help="only report")
    args = parser.parse_args()
    if not args.preview and not args.output:
        parser.error("give -o FOLDER, or --preview")
    try:
        plan = Plan(args.plan)
        book = Book(plan)
        report(plan, book)
        if args.preview:
            return 0
        write(plan, book, args.output.expanduser(), args.plan.resolve().parent / "last-build.json")
    except PlanError as error:
        print("还不能建账本，先处理这些：", file=sys.stderr)
        for problem in error.problems:
            print(f"  - {problem}", file=sys.stderr)
        return 2
    except OSError as error:
        print(f"读写文件失败：{error}", file=sys.stderr)
        return 1
    return 0


# ---- plan --------------------------------------------------------------------

class Plan:
    def __init__(self, path: Path):
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except ValueError as error:
            raise PlanError(f"{path} 不是有效的 JSON：{error}") from error
        problems = [f"plan.json 里有不认识的字段 {key}" for key in sorted(set(data) - PLAN_KEYS)]
        today = date.today().isoformat()
        self.title = text(data.get("title") or "我的账本")
        self.currency = data.get("currency") or "CNY"
        self.as_of = data.get("asOf") or today
        self.start = data.get("start") or ""
        self.accounts = data.get("accounts") or []
        self.categories = data.get("categories") or []
        self.rates = data.get("rates") or []
        self.instruments: dict[str, str] = {}
        self.by_path: dict[str, dict] = {}

        for label, day in (("asOf", self.as_of), ("start", self.start or today)):
            if not valid_date(day):
                problems.append(f"{label} {day!r} 不是 YYYY-MM-DD 的日期")
            elif day > today:
                problems.append(f"{label} {day} 还没到")
        names = set()
        for item in self.accounts:
            name, account = text(item.get("name", "")), item.get("account", "")
            item.setdefault("currency", self.currency)
            if not account.startswith(OWN):
                problems.append(f"{name}：accounts 里只放 Assets 和 Liabilities，不能是 {account!r}")
            if not CURRENCY.fullmatch(item["currency"]):
                problems.append(f"{name}：币种 {item['currency']!r} 应是 CNY、USD 这样的代码")
            if item.get("group") and item["group"] not in GROUPS:
                problems.append(f"{name}：group 只能是 {'、'.join(GROUPS)}")
            if item.get("dueDay") is not None and item["dueDay"] not in range(1, 32):
                problems.append(f"{name}：dueDay 应是 1 到 31")
            if item.get("balance") is not None:
                try:
                    item["balance"] = money(item["balance"])
                except ValueError:
                    problems.append(f"{name}：余额 {item['balance']!r} 应是最多两位小数的数字")
            for instrument in item.get("instruments", []):
                if self.instruments.setdefault(key(instrument), account) != account:
                    problems.append(f"付款方式 {instrument} 同时写在两个账户下")
        for item in self.categories:
            if not item.get("account", "").startswith(("Income:", "Expenses:")):
                problems.append(f"{item.get('name')}：categories 里只放 Income 和 Expenses，不能是 {item.get('account')!r}")
        for item in self.accounts + self.categories:
            name, account = text(item.get("name", "")), item.get("account", "")
            if not ACCOUNT.fullmatch(account):
                problems.append(f"{name}：账户 {account!r} 要用英文，每段以大写字母或数字开头，只含字母、数字和 -")
            if not name:
                problems.append(f"{account} 没有 name")
            if account in self.by_path:
                problems.append(f"账户 {account} 写了两次")
            if (account.split(":")[0], name) in names:
                problems.append(f"名称 {name} 写了两次")
            names.add((account.split(":")[0], name))
            self.by_path[account] = item
        if not any(item.get("account", "").startswith("Assets:") for item in self.accounts):
            problems.append("至少要有一个放钱的账户（Assets）")
        for root in ("Income", "Expenses"):
            if not any(item.get("account", "").startswith(root + ":") for item in self.categories):
                problems.append(f"至少要有一个 {root} 分类")
        for rate in self.rates:
            try:
                good = valid_date(rate["date"]) and CURRENCY.fullmatch(rate["currency"]) and Decimal(str(rate["rate"])) > 0
            except (KeyError, InvalidOperation):
                good = False
            if not good:
                problems.append(f"汇率 {rate} 要有 date、currency 和大于 0 的 rate")

        self.rules = []
        for rule in data.get("rules") or []:
            target = rule.get("account", "")
            if target not in self.by_path:
                problems.append(f"规则 {rule} 指向没列出的账户")
            if not rule.get("match") and not rule.get("hint"):
                problems.append(f"规则 {rule} 要有 match 或 hint")
            try:
                self.rules.append((re.compile(rule.get("match") or "", re.I), rule.get("hint"), target))
            except re.error as error:
                problems.append(f"规则 {rule['match']!r} 不是有效的正则表达式：{error}")
        if problems:
            raise PlanError(*problems)
        self.rows = self.read_rows(path.parent, data.get("bills") or [], data.get("rows") or {})

    def read_rows(self, folder: Path, bills: list[str], overrides: dict[str, dict]) -> list[Row]:
        rows, problems, seen = [], [], set()
        for order, name in enumerate(bills):
            with (folder / name).open(encoding="utf-8", newline="") as file:
                for fields in csv.DictReader(file):
                    change = overrides.get(fields["id"], {})
                    if fields["id"] in seen:
                        problems.append(f"{fields['id']} 出现两次，两份明细要用不同的文件名")
                    seen.add(fields["id"])
                    unknown = set(change) - set(fields) - {"account"}
                    if unknown:
                        problems.append(f"rows 里 {fields['id']} 有不认识的字段：{'、'.join(sorted(unknown))}")
                    target = change.get("account")
                    if target and target not in self.by_path:
                        problems.append(f"rows 里 {fields['id']} 的账户 {target} 没列出")
                    try:
                        rows.append(Row({**fields, **{k: str(v) for k, v in change.items()}}, order, target or ""))
                    except ValueError as error:
                        problems.append(f"{fields['id']}：{error}")
        problems += [f"rows 里的 {name} 在明细里找不到" for name in sorted(set(overrides) - seen)]
        if problems:
            raise PlanError(*problems)
        return rows


class Row:
    def __init__(self, fields: dict[str, str], bill: int, chosen: str):
        self.id, self.provider, self.bill, self.chosen = fields["id"], fields["provider"], bill, chosen
        self.date, self.kind = fields["date"], fields["kind"]
        if not valid_date(self.date):
            raise ValueError(f"日期 {self.date!r} 无效")
        if self.kind not in ("expense", "income", "refund", "transfer", "unknown"):
            raise ValueError(f"kind {self.kind!r} 无效")
        self.amount = money(fields["amount"])
        self.fee = money(fields["fee"] or "0")
        self.counter_amount = money(fields["counter_amount"]) if fields["counter_amount"] else None
        self.currency, self.hint, self.order_id = fields["currency"], fields["hint"], fields["order_id"]
        self.payee, self.narration = text(fields["payee"]), text(fields["narration"])
        self.instrument, self.counter, self.skip = fields["instrument"], fields["counter"], fields["skip"]

    @property
    def statement(self) -> bool:
        """A bank's or card's own bill, as opposed to a wallet's."""
        return self.provider not in WALLETS

    def __str__(self) -> str:
        return " ".join(filter(None, (self.id, self.date, self.payee, self.narration, f"{self.amount} {self.currency}")))


# ---- booking -----------------------------------------------------------------

class Entry:
    """One transaction. legs are its postings on the user's own accounts."""

    def __init__(self, row: Row, own: str, counter: str):
        self.row, self.own, self.counter, self.category = row, own, counter, ""
        self.bills = {row.bill}

    def days_from(self, other: Entry) -> int:
        return abs((date.fromisoformat(self.row.date) - date.fromisoformat(other.row.date)).days)

    @property
    def transfer(self) -> bool:
        return self.row.kind == "transfer"

    def legs(self) -> set[tuple[str, Decimal]]:
        legs = {(self.own, self.row.amount)}
        if self.transfer and self.counter:
            legs.add((self.counter, self.counter_amount()))
        return legs

    def counter_amount(self) -> Decimal:
        given = self.row.counter_amount
        return -self.row.amount if given is None else abs(given).copy_sign(-self.row.amount)

    @property
    def flag(self) -> str:
        return "!" if self.category.endswith(":Unknown") else "*"


class Book:
    def __init__(self, plan: Plan):
        self.plan = plan
        self.skipped: Counter[str] = Counter()
        self.merged: list[tuple[Row, Row]] = []
        self.maybe: list[tuple[Row, Row]] = []
        self.entries: list[Entry] = []
        self.start = plan.start or min([row.date for row in plan.rows if not row.skip] + [plan.as_of])
        self.collect()
        self.settle()
        self.categorise()
        self.entries.sort(key=lambda entry: entry.row.date)
        self.open_accounts()

    def collect(self) -> None:
        orders: dict[tuple[str, str], int] = {}
        unmapped: Counter[str] = Counter()
        self.problems: list[str] = []
        bills: dict[int, list[Entry]] = defaultdict(list)
        for row in self.plan.rows:
            if row.skip:
                self.skipped[row.skip] += 1
                continue
            if row.date < self.start:
                self.skipped[f"早于开账日期 {self.start}"] += 1
                continue
            if row.order_id and orders.setdefault((row.provider, row.order_id), row.bill) != row.bill:
                self.skipped["同一笔在两份重叠的账单里"] += 1
                continue
            own = self.plan.instruments.get(key(row.instrument), "")
            if not own:
                unmapped[row.instrument or "（没写付款方式）"] += 1
                continue
            counter = self.plan.instruments.get(key(row.counter), "") if row.kind == "transfer" else ""
            # A row the plan books to an account of the user's own is a transfer.
            target = row.chosen or ("" if counter else self.match(row, OWN))
            if target.startswith(OWN):
                row.kind, counter = "transfer", target
            elif target and row.kind in ("transfer", "unknown"):
                row.kind = "income" if target.startswith("Income:") else "expense"
                if row.kind == "income":
                    row.amount = abs(row.amount)
            if row.kind == "unknown":
                self.problems.append(f"方向不明：{row}。在 rows 里写明 kind 或 account，或写 skip 说明为什么不记")
                continue
            if row.kind == "transfer" and row.counter and not counter:
                unmapped[row.counter] += 1
                continue
            bills[row.bill].append(Entry(row, own, counter))
        for entries in bills.values():
            self.add_bill(entries)
        self.problems = [f"{name}（{count} 笔）没有对应的账户：写进某个账户的 instruments"
                         for name, count in unmapped.most_common()] + self.problems

    def add_bill(self, entries: list[Entry]) -> None:
        # The closest dates pair up first, so a payment never takes the place
        # of another one of the same sum.
        for days in range(4):
            for entry in list(entries):
                twin = next((other for other in self.entries if self.same_payment(entry, other, days)), None)
                if twin:
                    self.merge(twin, entry)
                    entries.remove(entry)
        for entry in entries:
            near = next((other for other in self.entries if entry.row.bill not in other.bills
                         and entry.legs() & other.legs() and entry.days_from(other) <= 3
                         and (entry.row.statement or other.row.statement)), None)
            if near:
                self.maybe.append((near.row, entry.row))
        self.entries += entries

    @staticmethod
    def same_payment(entry: Entry, other: Entry, days: int) -> bool:
        """Whether two bills tell of one payment: a wallet's purchase on the
        card's own bill, or the two ends of a transfer."""
        if entry.row.bill in other.bills or entry.days_from(other) != days or not entry.legs() & other.legs():
            return False
        if entry.transfer and other.transfer:
            return not (entry.counter and other.counter) or entry.legs() == other.legs()
        statements = [row for row in (entry.row, other.row) if row.statement]
        if not statements:
            return False  # two wallets paid the same sum from one card
        return days == 0 or any(WALLET_WORDS.search(row.payee + row.narration) for row in statements)

    def merge(self, kept: Entry, entry: Entry) -> None:
        self.merged.append((kept.row, entry.row))
        kept.bills.add(entry.row.bill)
        # The one that knows more stays: a transfer with both ends, then any transfer.
        if (entry.transfer, bool(entry.counter)) > (kept.transfer, bool(kept.counter)):
            kept.row, kept.own, kept.counter = entry.row, entry.own, entry.counter

    def settle(self) -> None:
        for entry in self.entries:
            row = entry.row
            if entry.transfer and not entry.counter:
                self.problems.append(f"转账的另一头不明：{row}。在 rows 里写 account")
            elif entry.transfer and entry.counter == entry.own:
                self.problems.append(f"转账两头是同一个账户：{row}。在 rows 里写 skip")
            elif entry.transfer and row.counter_amount is None and \
                    self.currency(entry.counter) != self.currency(entry.own):
                self.problems.append(f"换汇要写到账金额：{row}。在 rows 里写 counter_amount")
            if row.currency != self.currency(entry.own):
                self.problems.append(f"{row} 的币种和账户 {entry.own}（{self.currency(entry.own)}）不同，给这个币种单独开一个账户")
        if self.problems:
            raise PlanError(*self.problems)

    def currency(self, account: str) -> str:
        return self.plan.by_path[account]["currency"]

    def categorise(self) -> None:
        self.unknown: list[Row] = []
        bought: dict[str, str] = {}
        fees = []
        for entry in sorted(self.entries, key=lambda entry: entry.row.date):
            row = entry.row
            if row.fee:
                fee = Entry(row, entry.own, "")
                fee.category = self.fee_category()
                fees.append(fee)
            if entry.transfer:
                continue
            root = "Income" if row.kind == "income" else "Expenses"
            entry.category = row.chosen or self.match(row, (root + ":",))
            if not entry.category and row.kind == "refund":
                entry.category = bought.get(row.payee, "")
            if not entry.category:
                entry.category = UNKNOWN[root][0]
                self.unknown.append(row)
            elif row.kind == "expense" and row.payee:
                bought[row.payee] = entry.category
        for fee in fees:
            fee.row = Row({**vars(fee.row), "kind": "expense", "amount": str(-abs(fee.row.fee)), "fee": "",
                           "payee": "手续费", "narration": f"{fee.row.payee} {fee.row.narration}", "skip": "",
                           "counter": "", "counter_amount": "",
                           "order_id": fee.row.order_id and fee.row.order_id + "-fee"}, fee.row.bill, "")
        self.entries += fees
        self.fees = len(fees)

    def fee_category(self) -> str:
        paths = [item["account"] for item in self.plan.categories if item["account"].startswith("Expenses:")]
        return next((path for path in paths if path.split(":")[-1] in ("Fees", "Fee")), UNKNOWN["Expenses"][0])

    def match(self, row: Row, roots: tuple[str, ...]) -> str:
        """The account of the first rule that fits and is below one of roots."""
        for pattern, hint, target in self.plan.rules:
            if target.startswith(roots) and hint in (None, row.hint) and pattern.search(f"{row.payee} {row.narration}"):
                return target
        return ""

    def open_accounts(self) -> None:
        """Works the opening balances back from what the user has now."""
        self.flows: dict[str, Decimal] = defaultdict(Decimal)
        after: dict[str, Decimal] = defaultdict(Decimal)
        for entry in self.entries:
            for account, amount in entry.legs():
                (self.flows if entry.row.date <= self.plan.as_of else after)[account] += amount
        self.opening: dict[str, Decimal] = {}
        self.final: dict[str, Decimal] = {}
        for item in self.plan.accounts:
            account, given = item["account"], item.get("balance")
            flow = self.flows[account]
            if given is None:
                self.opening[account] = Decimal(0)
            else:
                held = -given if account.startswith("Liabilities:") else given
                self.opening[account] = held - flow
            self.final[account] = self.opening[account] + flow + after[account]


# ---- report ------------------------------------------------------------------

def report(plan: Plan, book: Book) -> None:
    print(f"开账日期 {book.start}，余额按 {plan.as_of} 收盘时算")
    print(f"账单 {len(plan.rows)} 笔：记 {len(book.entries) - book.fees} 笔，和别的账单重复 {len(book.merged)} 笔，"
          f"不记 {sum(book.skipped.values())} 笔" + (f"；另记手续费 {book.fees} 笔" if book.fees else ""))
    for reason, count in book.skipped.most_common():
        print(f"  不记 {count} 笔：{reason}")
    print("\n账户：期初 → 现在（负债是负数）")
    for item in plan.accounts:
        account, opening = item["account"], book.opening[item["account"]]
        notes = []
        if item.get("balance") is None:
            notes.append("没有给余额，期初按 0 算")
        elif account.startswith("Assets:") and opening < 0:
            notes.append("推出的期初是负数：多半缺了收入或转入的账单，或者余额不对")
        elif account.startswith("Liabilities:") and opening > 0:
            notes.append("推出的期初是多还了钱：多半缺了消费的账单，或者欠款不对")
        print(f"  {text(item['name'])} {account}  {opening} → {book.final[account]} {item['currency']}"
              + (f"  ⚠ {notes[0]}" if notes else ""))
    totals: dict[tuple[str, str], list[Decimal]] = defaultdict(list)
    for entry in book.entries:
        if entry.category:
            totals[entry.category, entry.row.currency].append(-entry.row.amount)
    print("\n分类：")
    for (category, currency), amounts in sorted(totals.items()):
        shown = sum(amounts) if category.startswith("Expenses:") else -sum(amounts)
        print(f"  {category}  {len(amounts)} 笔  {shown} {currency}")
    if book.unknown:
        print(f"\n还没有分类 {len(book.unknown)} 笔（会标成待确认）：")
        payees = Counter(row.payee or row.narration for row in book.unknown)
        for payee, count in payees.most_common(40):
            sample = next(row for row in book.unknown if (row.payee or row.narration) == payee)
            print(f"  {payee} ×{count}，例如 {sample}" + (f"（{sample.hint}）" if sample.hint else ""))
    for title, pairs in (("当成同一笔、只记一次", book.merged), ("金额相同、日期相近，两笔都记了，请核对", book.maybe)):
        if pairs:
            print(f"\n{title}：{len(pairs)} 对")
            for kept, dropped in pairs[:40]:
                print(f"  {kept}  ＝  {dropped}")
            if len(pairs) > 40:
                print(f"  另外 {len(pairs) - 40} 对")


# ---- ledger ------------------------------------------------------------------

def render(plan: Plan, book: Book) -> dict[str, str]:
    currencies = sorted({plan.currency} | {item["currency"] for item in plan.accounts}
                        | {rate["currency"] for rate in plan.rates})
    accounts = [f"1970-01-01 open {OPENING}\n  alias: \"期初余额\"\n"]
    for item in plan.accounts:
        lines = [f"1970-01-01 open {item['account']} {item['currency']}", f"  alias: {quote(item['name'])}"]
        if item.get("group"):
            lines.append(f"  group: {quote(item['group'])}")
        if item.get("dueDay") is not None:
            lines.append(f"  due-day: {item['dueDay']}")
        accounts.append("\n".join(lines) + "\n")
    used = {entry.category for entry in book.entries}
    categories = [(item["account"], item["name"]) for item in plan.categories]
    # The app's own new ledgers always have these two.
    for account, name in (("Expenses:Other", "其他支出"), ("Income:Other", "其他收入")):
        if account not in plan.by_path:
            categories.append((account, name))
    categories += [pair for pair in UNKNOWN.values() if pair[0] in used and pair[0] not in plan.by_path]
    # Without a currency, so spending in any currency fits.
    accounts += [f"1970-01-01 open {account}\n  alias: {quote(name)}\n" for account, name in categories]

    opening = []
    for item in plan.accounts:
        amount = book.opening[item["account"]]
        if amount:
            opening.append(f"{book.start} * \"期初余额\" {quote(item['name'])}\n"
                           f"  {item['account']} {amount} {item['currency']}\n"
                           f"  {OPENING} {-amount} {item['currency']}\n")

    months: dict[str, list[str]] = defaultdict(list)
    for entry in book.entries:
        months[entry.row.date[:7]].append(render_entry(plan, entry))
    # An include of a month file is how the app knows a ledger is laid out its
    # way, so there is always one.
    months.setdefault(plan.as_of[:7], [])
    names = {month: f"transactions/{month[:4]}/{month[5:]}.bean" for month in sorted(months)}
    files = {
        "commodities.bean": "".join(f"1970-01-01 commodity {currency}\n" for currency in currencies),
        "accounts.bean": "\n".join(accounts),
        "prices.bean": "".join(f"{rate['date']} price {rate['currency']} {rate['rate']} {plan.currency}\n"
                               for rate in sorted(plan.rates, key=lambda rate: rate["date"])),
        "opening.bean": "\n".join(opening),
    }
    for month, name in names.items():
        files[name] = "\n".join([f"; {month} 交易记录\n"] + months[month])
    remembered = remembered_accounts(plan)
    includes = "".join(f'include "{name}"\n' for name in files)
    if remembered:
        files["imports/remembered-accounts.yaml"] = remembered
    files["main.bean"] = (f'option "title" {quote(plan.title)}\noption "operating_currency" "{plan.currency}"\n'
                          f'option "booking_method" "FIFO"\n\n{includes}')
    return files


def render_entry(plan: Plan, entry: Entry) -> str:
    row = entry.row
    # A single string would be the narration, and the app looks merchants up by payee.
    title = f"{quote(row.payee)} {quote(row.narration)}" if row.payee else quote(row.narration)
    lines = [f"{row.date} {entry.flag} {title}"]
    # orderId keeps the app from importing the row again; method teaches it
    # which account a wallet's payment method is.
    if row.order_id:
        lines.append(f"  orderId: {quote(row.order_id)}")
    if row.instrument and not row.statement:
        lines.append(f"  method: {quote(row.instrument)}")
    currency = plan.by_path[entry.own]["currency"]
    if entry.transfer:
        amount, other = entry.counter_amount(), plan.by_path[entry.counter]["currency"]
        price = f" @@ {abs(row.amount)} {currency}" if other != currency else ""
        lines.append(f"  {entry.counter} {amount} {other}{price}")
    else:
        lines.append(f"  {entry.category} {-row.amount} {currency}")
    lines.append(f"  {entry.own} {row.amount} {currency}")
    return "\n".join(lines) + "\n"


def remembered_accounts(plan: Plan) -> str:
    """The accounts of each wallet's payment methods, as the app keeps them."""
    pairs = sorted({(row.provider, name.strip()) for row in plan.rows if not row.statement and not row.skip
                    for name in (row.instrument, row.counter) if key(name) in plan.instruments})
    if not pairs:
        return ""
    lines = ["# 导入账单时选过的账户。下次遇到同样的付款方式会直接使用，优先于各渠道的规则。", "accounts:"]
    for provider, name in pairs:
        lines += [f"    - provider: {provider}", f"      method: {json.dumps(name, ensure_ascii=False)}",
                  f"      account: {plan.instruments[key(name)]}"]
    return "\n".join(lines) + "\n"


def write(plan: Plan, book: Book, target: Path, record: Path) -> None:
    files = render(plan, book)
    target = target.resolve()
    last = json.loads(record.read_text(encoding="utf-8")) if record.exists() else {}
    ours = last.get("files", {}) if last.get("folder") == str(target) else {}
    if target.exists():
        present = {path.relative_to(target).as_posix(): path for path in target.rglob("*")
                   if path.is_file() and path.name != ".DS_Store" and path.relative_to(target).parts[0] != ".git"}
        changed = [name for name, path in present.items() if digest(path.read_bytes()) != ours.get(name)]
        if changed:
            raise PlanError(f"{target} 里已有别的内容或改动（{'、'.join(sorted(changed)[:5])}），不会覆盖。换一个空文件夹")
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch) / "ledger"
        for name, content in files.items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content.encode())
        check(plan, book, root)
        for name in ours:
            (target / name).unlink(missing_ok=True)
        shutil.copytree(root, target, dirs_exist_ok=True)
    record.write_text(json.dumps({"folder": str(target), "files": {name: digest(content.encode())
                                                                  for name, content in files.items()}}), encoding="utf-8")
    print(f"\n账本已写到 {target}，入口文件 main.bean，共 {len(files)} 个文件")


def check(plan: Plan, book: Book, root: Path) -> None:
    """Beancount loads the files and its balances are the user's."""
    command = next((command for command in ([sys.executable], ["python3"]) if shutil.which(command[0]) and subprocess.run(
        [*command, "-c", "import beancount.loader"], capture_output=True).returncode == 0), None)
    if command is None and shutil.which("uv"):
        command = ["uv", "run", "--no-project", "--with", BEANCOUNT, "python"]
    if command is None:
        raise PlanError(f"找不到 beancount，不能校验。装上再运行：python3 -m venv work/venv && work/venv/bin/pip install {BEANCOUNT}，"
                        "然后用 work/venv/bin/python 运行这个脚本")
    result = subprocess.run([*command, "-c", LOAD, str(root / "main.bean"), plan.as_of], capture_output=True, text=True, encoding="utf-8")
    if result.returncode:
        raise PlanError("Beancount 校验没有运行起来：" + result.stderr.strip()[-600:])
    loaded = json.loads(result.stdout)
    problems = [f"Beancount 报错：{message}" for message in loaded["errors"][:20]]
    for item in plan.accounts:
        got = Decimal(loaded["balances"].get(f"{item['account']} {item['currency']}", "0"))
        given = item.get("balance")
        if given is not None:
            want = -given if item["account"].startswith("Liabilities:") else given
            got_then = Decimal(loaded["balances_then"].get(f"{item['account']} {item['currency']}", "0"))
            if got_then != want:
                problems.append(f"{item['name']} 在 {plan.as_of} 是 {got_then}，应为 {want}")
        if got != book.final[item["account"]]:
            problems.append(f"{item['name']} 算出 {got}，应为 {book.final[item['account']]}")
    if problems:
        raise PlanError(*problems)
    given = sum(item.get("balance") is not None for item in plan.accounts)
    print(f"\nBeancount 校验通过，{given} 个给了余额的账户都对上了")


LOAD = """
import collections, json, sys
from decimal import Decimal
from beancount import loader
from beancount.core.data import Transaction
entries, errors, _ = loader.load_file(sys.argv[1])
now, then = collections.defaultdict(Decimal), collections.defaultdict(Decimal)
for entry in entries:
    if isinstance(entry, Transaction):
        for posting in entry.postings:
            name = posting.account + " " + posting.units.currency
            now[name] += posting.units.number
            if entry.date.isoformat() <= sys.argv[2]:
                then[name] += posting.units.number
print(json.dumps({"errors": [f"{e.source.get('filename', '').rsplit('/', 1)[-1]}:{e.source.get('lineno')} {e.message}" for e in errors],
    "balances": {k: str(v) for k, v in now.items()}, "balances_then": {k: str(v) for k, v in then.items()}}))
"""


# ---- small things ------------------------------------------------------------

def valid_date(value: str) -> bool:
    try:
        return bool(re.fullmatch(r"\d{4}-\d{2}-\d{2}", value)) and date.fromisoformat(value) >= date(1970, 1, 1)
    except (TypeError, ValueError):
        return False


def money(value: object) -> Decimal:
    try:
        amount = Decimal(str(value).replace(",", "").strip())
    except InvalidOperation:
        raise ValueError(f"金额 {value!r} 无效") from None
    if not amount.is_finite() or amount != amount.quantize(Decimal("0.01")):
        raise ValueError(f"金额 {value!r} 超过两位小数")
    return amount.quantize(Decimal("0.01"))


def text(value: str) -> str:
    return re.sub(r"\s+", " ", str(value)).strip()


def quote(value: str) -> str:
    return '"' + text(value).replace("\\", "\\\\").replace('"', '\\"') + '"'


def key(instrument: str) -> str:
    return re.sub(r"\s", "", instrument).replace("（", "(").replace("）", ")")


def digest(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


if __name__ == "__main__":
    sys.exit(main())
