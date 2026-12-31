#!/usr/bin/env python3
"""Read one bill into the rows file build_ledger.py books.

  read_bill.py wechat.xlsx -o work/wechat.csv
  read_bill.py bank.csv                      prints the table, to pick columns
  read_bill.py bank.csv -o work/cmb.csv --instrument "招商银行储蓄卡(1234)" \\
      --date 交易日期 --out 支出 --in 收入 --payee 对方户名 --narration 摘要

Alipay and WeChat Pay exports are recognised by their header. Any other CSV or
XLSX needs its columns named. No dependencies outside the standard library.
"""
from __future__ import annotations

import argparse
import csv
import io
import re
import sys
import zipfile
from collections import Counter
from datetime import date, timedelta
from decimal import Decimal, InvalidOperation
from pathlib import Path
from xml.etree import ElementTree

# amount is the change of the instrument's balance: money out is negative. A
# transfer always leaves instrument for counter. fee comes on top of amount.
FIELDS = ["id", "provider", "date", "kind", "amount", "fee", "currency", "payee", "narration",
          "instrument", "counter", "counter_amount", "hint", "order_id", "skip"]

CURRENCIES = {"人民币": "CNY", "RMB": "CNY", "￥": "CNY", "¥": "CNY", "元": "CNY", "美元": "USD", "港币": "HKD",
              "港元": "HKD", "日元": "JPY", "欧元": "EUR", "英镑": "GBP", "新加坡元": "SGD", "澳元": "AUD", "加元": "CAD"}


class BillError(Exception):
    pass


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("bill", type=Path)
    parser.add_argument("-o", "--output", type=Path, help="rows file to write; its name prefixes the row ids")
    parser.add_argument("--date", help="column with the date")
    parser.add_argument("--amount", help="column with a signed amount, money out negative")
    parser.add_argument("--in", dest="money_in", help="column with money in")
    parser.add_argument("--out", dest="money_out", help="column with money out")
    parser.add_argument("--direction", help="column saying in or out, for an unsigned --amount")
    parser.add_argument("--payee", help="column with the counterparty")
    parser.add_argument("--narration", help="column with the description")
    parser.add_argument("--order-id", help="column with the transaction number")
    parser.add_argument("--currency", default="CNY", help="column with the currency, or its code (default CNY)")
    parser.add_argument("--instrument", help="the account this statement belongs to, such as 招商银行储蓄卡(1234)")
    parser.add_argument("--spend-positive", action="store_true", help="a credit card bill that writes spending as positive")
    parser.add_argument("--day-first", action="store_true", help="dates such as 03/12/2026 are 3 December")
    parser.add_argument("--month-first", action="store_true", help="dates such as 03/12/2026 are 12 March")
    args = parser.parse_args()
    try:
        table = read_table(args.bill)
        header, reader = find_wallet(table)
        if reader is None and not args.date:
            print_table(table)
            return 0
        if args.output is None:
            raise BillError("给出 -o 输出文件")
        rows = reader(records(table, header)) if reader else read_columns(table, args)
        if not rows:
            raise BillError("没有读到任何交易")
        for number, row in enumerate(rows, 1):
            row["id"] = f"{args.output.stem}:{number}"
        args.output.parent.mkdir(parents=True, exist_ok=True)
        with args.output.open("w", encoding="utf-8", newline="") as file:
            writer = csv.DictWriter(file, FIELDS, restval="")
            writer.writeheader()
            writer.writerows(rows)
        summarise(rows, args.output)
    except (BillError, OSError) as error:
        print(f"读取失败：{error}", file=sys.stderr)
        return 1
    return 0


# ---- files -----------------------------------------------------------------

def read_table(path: Path) -> list[list[str]]:
    raw = path.read_bytes()
    if raw.startswith(b"PK"):
        if path.suffix.lower() == ".zip":
            raise BillError("这是压缩包，请先解压（支付宝、微信的解压码在他们发的消息里）")
        return read_xlsx(path)
    if raw.startswith(b"\xd0\xcf\x11\xe0"):
        raise BillError("这是旧版 .xls，请先另存为 .xlsx 或 .csv")
    if raw.startswith(b"%PDF"):
        raise BillError("这是 PDF，请先把每一笔抄成 CSV，再用列名参数读取")
    for encoding in ("utf-8-sig", "gb18030", "utf-16"):
        try:
            text = raw.decode(encoding)
            break
        except UnicodeDecodeError:
            continue
    else:
        raise BillError("认不出文件编码")
    sample = text[:4000]
    delimiter = max(",\t;", key=sample.count)
    return [[clean(cell) for cell in row] for row in csv.reader(io.StringIO(text), delimiter=delimiter)]


def read_xlsx(path: Path) -> list[list[str]]:
    def tag(node: ElementTree.Element) -> str:
        return node.tag.rsplit("}", 1)[-1]

    def text_of(node: ElementTree.Element) -> str:
        # Phonetic guides (rPh) are not part of the text.
        return "".join(child.text or "" if tag(child) == "t" else text_of(child) if tag(child) == "r" else ""
                       for child in node)

    try:
        with zipfile.ZipFile(path) as book:
            names = book.namelist()
            shared = []
            if "xl/sharedStrings.xml" in names:
                shared = [text_of(item) for item in ElementTree.fromstring(book.read("xl/sharedStrings.xml"))]
            sheets = sorted((name for name in names if re.fullmatch(r"xl/worksheets/sheet\d+\.xml", name)),
                            key=lambda name: int(re.findall(r"\d+", name)[-1]))
            tables = []
            for sheet in sheets:
                table = []
                for row in ElementTree.fromstring(book.read(sheet)).iter():
                    if tag(row) != "row":
                        continue
                    cells: list[str] = []
                    for cell in row:
                        letters = re.match(r"[A-Z]+", cell.get("r", ""))
                        column = len(cells)
                        if letters:
                            column = 0
                            for letter in letters.group():
                                column = column * 26 + ord(letter) - 64
                            column -= 1
                        value = next((child for child in cell if tag(child) in ("v", "is")), None)
                        text = "" if value is None else text_of(value) if tag(value) == "is" else value.text or ""
                        if cell.get("t") == "s" and text:
                            text = shared[int(text)]
                        cells += [""] * (column - len(cells)) + [clean(text)]
                    table.append(cells)
                tables.append(table)
    except (zipfile.BadZipFile, KeyError, ElementTree.ParseError, IndexError, ValueError) as error:
        raise BillError(f"这个 Excel 文件读不出来（{error}），请另存为 .csv 再试") from error
    # The transactions are on the longest sheet.
    return max(tables, key=len, default=[])


def clean(cell: str) -> str:
    return re.sub(r"\s+", " ", cell.replace("\ufeff", "")).strip()


def records(table: list[list[str]], header: int) -> list[dict[str, str]]:
    names = table[header]
    return [dict(zip(names, row + [""] * (len(names) - len(row)))) for row in table[header + 1:] if any(row)]


def print_table(table: list[list[str]]) -> None:
    print(f"认不出这份账单的格式。共 {len(table)} 行，前 30 行如下；用 --date 等参数指明各列的名字。")
    for number, row in enumerate(table[:30], 1):
        print(f"{number}\t" + " | ".join(row))


def parse_date(text: str, args: argparse.Namespace | None = None) -> str:
    text = text.strip()
    if re.fullmatch(r"\d{5}(\.\d+)?", text):  # Excel serial day
        return (date(1899, 12, 30) + timedelta(days=int(float(text)))).isoformat()
    match = re.match(r"(\d{4})\D?(\d{1,2})\D?(\d{1,2})(?!\d{3})", text) if not re.match(r"\d{8}", text) else \
        re.match(r"(\d{4})(\d{2})(\d{2})", text)
    if match:
        year, month, day = map(int, match.groups())
    else:
        match = re.match(r"(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})", text)
        if not match:
            raise BillError(f"认不出日期 {text!r}")
        first, second, year = map(int, match.groups())
        if first > 12 or (args and args.day_first):
            day, month = first, second
        elif second > 12 or (args and args.month_first):
            month, day = first, second
        else:
            raise BillError(f"日期 {text!r} 分不清日和月，加上 --day-first 或 --month-first")
    try:
        return date(year, month, day).isoformat()
    except ValueError as error:
        raise BillError(f"认不出日期 {text!r}") from error


def parse_amount(text: str) -> Decimal:
    plain = re.sub(r"[,，\s¥￥$€£元]|CNY|RMB|USD|HKD", "", text)
    if re.fullmatch(r"\(.+\)", plain):
        plain = "-" + plain[1:-1]
    if plain in ("", "-", "--", "/"):
        return Decimal(0)
    try:
        value = Decimal(plain)
    except InvalidOperation as error:
        raise BillError(f"认不出金额 {text!r}") from error
    cents = value.quantize(Decimal("0.01"))
    if abs(cents - value) > Decimal("0.000001"):  # 28.160000000000001 is Excel's 28.16
        raise BillError(f"金额 {text!r} 超过两位小数，软件只记到分")
    return cents


# ---- Alipay and WeChat Pay ---------------------------------------------------
# The same reading as server/internal/app/import_deg_rows.go, so a row gets the
# wallet, direction and order number the app's own import would give it.

def find_wallet(table: list[list[str]]):
    for index, row in enumerate(table[:60]):
        cells = set(row)
        if {"交易时间", "交易订单号", "收/付款方式", "收/支"} <= cells:
            return index, read_alipay
        if {"交易时间", "交易单号", "支付方式", "收/支"} <= cells:
            return index, read_wechat
    return -1, None


def blank(text: str) -> str:
    return "" if text.strip() in ("/", "-") else text.strip()


def transfer(row: dict, source: str, target: str) -> None:
    row.update(kind="transfer", instrument=source, counter=target, amount=-abs(row["amount"]))


def read_wechat(entries: list[dict[str, str]]) -> list[dict]:
    rows = []
    for entry in entries:
        kind, side, status = entry["交易类型"], entry["收/支"], entry.get("当前状态", "")
        amount = parse_amount(next(entry[name] for name in entry if name.startswith("金额")))
        method = blank(entry["支付方式"]) or "零钱"
        row = {"provider": "wechat", "date": parse_date(entry["交易时间"]), "currency": "CNY",
               "payee": blank(entry["交易对方"]), "narration": blank(entry.get("商品", "")) or kind,
               "instrument": method, "hint": kind, "order_id": entry["交易单号"],
               "kind": {"支出": "expense", "收入": "income"}.get(side, "unknown"),
               "amount": amount if side == "收入" else -amount}
        fee = re.search(r"服务费\D*([\d.]+)", entry.get("备注", ""))
        if fee and side != "收入":
            row["fee"] = parse_amount(fee.group(1))
            row["amount"] += row["fee"]
        if kind == "零钱提现":
            transfer(row, "零钱", method)
        elif kind == "零钱充值":
            transfer(row, method, "零钱")
        elif kind.startswith("转入零钱通"):
            transfer(row, kind.partition("来自")[2] or method, "零钱通")
        elif kind.startswith("零钱通转出"):
            transfer(row, "零钱通", kind.partition("到")[2] or "零钱")
        elif kind == "信用卡还款":
            transfer(row, method, re.sub("还款$", "", row["payee"]))
        elif kind == "购买理财通":
            transfer(row, method, "理财通")
        elif "退款" in kind and side == "收入":
            row["kind"] = "refund"
        if any(word in status for word in ("支付失败", "已撤销", "未支付")):
            row["skip"] = f"没有成交：{status}"
        rows.append(row)
    return rows


def read_alipay(entries: list[dict[str, str]]) -> list[dict]:
    fund = "余额宝"
    rows = []
    for entry in entries:
        if not entry["交易时间"]:
            continue
        item, side, status = entry["商品说明"], entry["收/支"], entry["交易状态"]
        category = entry["交易分类"]
        amount = parse_amount(entry["金额"])
        # "招商银行信用卡(1234)&红包" is still that card.
        method = blank(entry["收/付款方式"]).split("&")[0].strip()
        row = {"provider": "alipay", "date": parse_date(entry["交易时间"]), "currency": "CNY",
               "payee": blank(entry["交易对方"]), "narration": blank(item), "instrument": method,
               "hint": category, "order_id": entry["交易订单号"],
               "kind": {"支出": "expense", "收入": "income"}.get(side, "unknown"),
               "amount": amount if side == "收入" else -amount}
        if item.startswith("退款-") or category == "退款" or status == "退款成功":
            row.update(kind="refund", amount=amount)
        elif side in ("支出", "收入"):
            pass
        elif fund in item and "收益" in item:
            row.update(kind="income", amount=amount, instrument=fund)
        elif "至" + fund in item:
            transfer(row, "基金", fund)
        elif fund in item and "转入" in item:
            transfer(row, "余额" if method in ("", fund) else method, fund)
        elif fund in item and "转出" in item:
            transfer(row, fund, "余额" if method in ("", fund) else method)
        elif "花呗" in item and "还款" in item:
            transfer(row, method, "花呗")
        elif "信用卡还款" in item or category == "信用借还":
            transfer(row, method, "")
        elif item.startswith("提现"):
            transfer(row, "余额", method)
        elif category == "投资理财" and "买入" in item:
            transfer(row, method, "基金")
        # A closed order that was paid has its own refund row; both are booked.
        if "关闭" in status and not (side == "支出" and method):
            row["skip"] = f"没有成交：{status}"
        elif "失败" in status or "等待付款" in status:
            row["skip"] = f"没有成交：{status}"
        rows.append(row)
    return rows


# ---- any other table ---------------------------------------------------------

def read_columns(table: list[list[str]], args: argparse.Namespace) -> list[dict]:
    if not args.instrument:
        raise BillError("用 --instrument 写明这是哪个账户的账单")
    if not args.amount and not (args.money_in or args.money_out):
        raise BillError("用 --amount，或 --in 和 --out，指明金额列")
    wanted = [name for name in (args.date, args.amount, args.money_in, args.money_out, args.direction,
                                args.payee, args.narration, args.order_id) if name]
    header = next((index for index, row in enumerate(table) if set(wanted) <= set(row)), None)
    if header is None:
        raise BillError("没有哪一行同时有这些列：" + "、".join(wanted))
    currency_column = args.currency in table[header]
    rows, ignored = [], []
    for entry in records(table, header):
        if not re.search(r"\d", entry[args.date]):
            ignored.append(" | ".join(filter(None, entry.values())))
            continue
        if args.amount:
            amount = parse_amount(entry[args.amount])
            if args.direction:
                word = entry[args.direction]
                outgoing = re.search(r"支|借|出|消费|debit|^dr?$", word, re.I)
                if bool(outgoing) == bool(re.search(r"收|贷|入|credit|^cr?$", word, re.I)):
                    raise BillError(f"收支方向 {word!r} 看不出是进还是出")
                amount = -abs(amount) if outgoing else abs(amount)
            elif args.spend_positive:
                amount = -amount
        else:
            amount = (abs(parse_amount(entry[args.money_in])) if args.money_in else Decimal(0)) - \
                     (abs(parse_amount(entry[args.money_out])) if args.money_out else Decimal(0))
        currency = entry[args.currency] if currency_column else args.currency
        row = {"provider": "statement", "date": parse_date(entry[args.date], args), "amount": amount,
               "currency": CURRENCIES.get(currency, currency).upper(),
               "payee": blank(entry[args.payee]) if args.payee else "",
               "narration": blank(entry[args.narration]) if args.narration else "",
               "instrument": args.instrument, "order_id": entry[args.order_id] if args.order_id else ""}
        words = row["payee"] + " " + row["narration"]
        row["kind"] = "income" if amount > 0 else "expense"
        if amount > 0 and re.search("退款|退货|refund", words, re.I):
            row["kind"] = "refund"
        elif re.search("还款|還款", words):
            # On the card's own bill money comes in, so the other end pays.
            row["kind"] = "transfer"
        if amount == 0:
            row["skip"] = "金额为 0"
        rows.append(row)
    if ignored:
        print(f"没有日期、当作说明略过的行：{len(ignored)} 行，例如 {ignored[0][:80]}")
    return rows


def summarise(rows: list[dict], output: Path) -> None:
    live = [row for row in rows if not row.get("skip")]
    days = sorted(row["date"] for row in rows)
    print(f"{output}：{len(rows)} 笔，{days[0]} 到 {days[-1]}")
    for kind, label in (("expense", "支出"), ("income", "收入"), ("refund", "退款"), ("transfer", "转账"),
                        ("unknown", "方向不明，要你判断")):
        chosen = [row for row in live if row["kind"] == kind]
        if chosen:
            print(f"  {label} {len(chosen)} 笔，合计 {sum(row['amount'] for row in chosen)}")
    for reason, count in Counter(row["skip"] for row in rows if row.get("skip")).items():
        print(f"  不记 {count} 笔：{reason}")
    names = Counter(name for row in live for name in (row["instrument"], row.get("counter", "")) if name)
    print("  出现的钱包和卡：" + "，".join(f"{name} {count}" for name, count in names.most_common()))
    if any(not row["instrument"] for row in live):
        print("  有的行没写付款方式：" + "，".join(row["id"] for row in live if not row["instrument"])[:300])
    print("  常见商户：" + "，".join(f"{name} {count}" for name, count in
                                 Counter(row["payee"] for row in live if row["kind"] == "expense").most_common(15)))


if __name__ == "__main__":
    sys.exit(main())
