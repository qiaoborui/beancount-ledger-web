#!/usr/bin/env python3
"""Build examples/sample-ledger-en from examples/preview-ledger.

The App's 示例账本 opens the Chinese sample in Chinese and this English copy
otherwise. Only the quoted text (payees, narrations, account aliases) and
comments change; accounts, amounts, dates and structure stay identical, so
both samples validate the same way. Run after changing preview-ledger:

    python3 scripts/make-sample-ledger-en.py

It fails on any quoted Chinese text the table below does not cover.
"""
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "examples" / "preview-ledger"
TARGET = ROOT / "examples" / "sample-ledger-en"

EN = {
    "AI 服务": "AI service", "一周食材": "Groceries for the week", "临停": "Short-stay parking",
    "主力储蓄卡 / 工资卡": "Main checking / salary account", "主力储蓄卡期初余额": "Main checking opening balance",
    "书店": "Bookstore", "买入": "Buy", "买入活钱理财": "Buy money-market fund", "买入短期理财": "Buy short-term fund",
    "买药": "Pharmacy", "买菜日用品": "Groceries and household items", "云存储订阅": "Cloud storage subscription",
    "互联网银行": "Digital bank", "互联网银行月度理财": "Digital bank monthly fund",
    "互联网银行活钱理财": "Digital bank money-market fund",
    "互联网银行活钱理财期初余额": "Digital bank money-market opening balance",
    "互联网银行短期理财": "Digital bank short-term fund", "亲友红包": "Gift money from family",
    "亲友转账": "Transfer from family", "代付三人晚餐": "Paid dinner for three", "代付下午茶": "Paid for afternoon tea",
    "代付四人晚餐": "Paid dinner for four", "住房公积金期初余额": "Housing fund opening balance",
    "住房公积金缴存": "Housing fund contribution", "住房公积金账户": "Housing fund account",
    "体检中心": "Health check center", "体检补贴": "Health check allowance", "余额充值": "Top-up",
    "余额调整": "Balance adjustment", "便利蜂": "Convenience store", "信用卡": "Credit card",
    "信用卡上期账单": "Credit card previous statement", "信用卡还款": "Credit card payment",
    "停车场": "Parking lot", "停车费": "Parking", "健身房": "Gym",
    "偿还一月账单": "Pay January statement", "偿还三月账单": "Pay March statement",
    "偿还上期账单": "Pay previous statement", "偿还二月账单": "Pay February statement",
    "偿还五月账单": "Pay May statement", "偿还六月账单": "Pay June statement",
    "元旦采购": "New Year shopping", "公共交通": "Public transport", "公司报销": "Expense reimbursement",
    "公积金缴存": "Housing fund contribution", "其他交通": "Other transport", "其他居住": "Other housing",
    "其他收入": "Other income", "其他购物": "Other shopping", "冰美式": "Iced americano",
    "副业收入": "Side income", "加班回家": "Ride home after overtime", "医院": "Hospital", "午餐": "Lunch",
    "发红包": "Gift money sent", "周末住宿": "Weekend stay", "周末停车": "Weekend parking",
    "周末晚餐": "Weekend dinner", "周末民宿": "Weekend guesthouse", "咖啡店": "Coffee shop",
    "咨询服务费": "Consulting fee", "咨询费": "Consulting fee", "商场停车": "Mall parking",
    "商场餐厅": "Mall restaurant", "地铁": "Metro", "城际出行": "Intercity travel",
    "备用储蓄卡": "Backup checking", "备用储蓄卡期初余额": "Backup checking opening balance",
    "夏季日用品": "Summer essentials", "夏装": "Summer clothes", "外卖平台": "Food delivery",
    "奖金": "Bonus", "娱乐休闲": "Entertainment", "定投买入": "Regular investment",
    "客户 A": "Client A", "客户 B": "Client B", "客户 C": "Client C", "家居收纳": "Home storage",
    "家居日用品": "Home supplies", "家庭宽带": "Home broadband", "家庭聚餐": "Family dinner",
    "家庭餐厅": "Family restaurant", "宽带网络": "Broadband", "宽带运营商": "Broadband provider",
    "小项目尾款": "Final payment for a small project", "工资": "Salary", "市郊出行": "Suburban trip",
    "常备药": "Medicine cabinet", "年度体检": "Annual check-up", "归还民宿款": "Repaid guesthouse share",
    "归还门票款": "Repaid ticket share", "待分类支出": "Uncategorized spending", "微信支付": "WeChat Pay",
    "微信零钱": "WeChat balance", "微信零钱期初余额": "WeChat balance opening balance", "感冒药": "Cold medicine",
    "房租": "Rent", "手机话费": "Mobile plan", "手续费": "Fees", "打车": "Taxi", "技术书": "Tech book",
    "投资亏损": "Investment loss", "报销收入": "Reimbursements", "拿铁": "Latte", "支付宝": "Alipay",
    "支付宝余额 / 余额宝现金": "Alipay balance / Yu'ebao cash", "支付宝余额期初余额": "Alipay balance opening balance",
    "支付宝基金": "Alipay funds", "支付宝基金 / 理财持仓": "Alipay funds / holdings",
    "支付宝基金收益": "Alipay fund returns", "支付宝基金期初余额": "Alipay funds opening balance",
    "收回下午茶 AA": "Afternoon tea split repaid", "收回聚餐 AA": "Dinner split repaid",
    "数字订阅": "Digital subscriptions", "数码电器": "Electronics", "数码设备": "Gadgets",
    "新年日用品": "New Year supplies", "日料小店": "Japanese diner", "日用品": "Household items",
    "日用购物": "Everyday shopping", "早餐": "Breakfast", "早餐和水果": "Breakfast and fruit",
    "春节前采购": "Lunar New Year shopping", "春节红包": "Lunar New Year gift money", "春装": "Spring clothes",
    "显示器支架": "Monitor arm", "晚餐": "Dinner", "晚餐食材": "Dinner groceries", "暴雨打车": "Taxi in the rain",
    "月卡": "Monthly pass", "月度理财": "Monthly fund", "月度理财期初余额": "Monthly fund opening balance",
    "月度订阅": "Monthly subscription", "朋友 AA / 代付待收款": "Friends' shares / owed to me",
    "朋友代付": "Friend paid for me", "朋友婚礼": "Friend's wedding", "朋友生日": "Friend's birthday",
    "朋友聚餐": "Dinner with friends", "朋友转账": "Transfer from a friend", "服饰店": "Clothing store",
    "服饰鞋包": "Clothing and shoes", "期初": "Opening", "期初余额": "Opening balance", "机场去程": "Ride to the airport",
    "机械键盘": "Mechanical keyboard", "模型订阅": "AI model subscription", "欠朋友的钱": "Owed to friends",
    "水果和牛奶": "Fruit and milk", "水果和蔬菜": "Fruit and vegetables", "水电燃气": "Utilities",
    "汇丰香港": "HSBC Hong Kong", "汇丰香港信用卡": "HSBC Hong Kong credit card",
    "汇丰香港港币账户": "HSBC Hong Kong HKD account", "汇丰香港美元账户": "HSBC Hong Kong USD account",
    "活期利息": "Savings interest", "港币晚餐": "Dinner in HKD", "港币账户期初余额": "HKD account opening balance",
    "港式茶餐厅": "Hong Kong diner", "演唱会门票": "Concert tickets", "火车票": "Train tickets", "火锅": "Hotpot",
    "牙科商业保险报销": "Dental insurance claim", "牙科检查": "Dental check-up", "物业公司": "Property management",
    "物业费": "Property fee", "现金分红": "Cash dividend", "理财平台": "Investment platform",
    "生日红包": "Birthday gift money", "电商平台": "Online store", "电子商城": "Electronics store",
    "盒马鲜生": "Fresh market", "看病就医": "Medical", "短住": "Short stay", "短期理财到期": "Short-term fund matured",
    "短期理财期初余额": "Short-term fund opening balance", "短途租车": "Short car rental", "示例公司": "Example Co.",
    "礼物": "Gifts", "礼物购物": "Gift shopping", "礼金": "Gift money", "礼金支出": "Gift money given",
    "礼金收入": "Gift money received", "私教课": "Personal training", "租车": "Car rental",
    "租车平台": "Car rental app", "租金收入": "Rental income", "移动硬盘": "External drive",
    "红包支出": "Red envelopes given", "红包收入": "Red envelopes received", "维生素": "Vitamins",
    "网约车": "Ride-hailing", "美元订阅": "USD subscription", "美元账户期初余额": "USD account opening balance",
    "美团余额": "Meituan balance", "美式": "Americano", "自动化脚本服务费": "Automation script fee",
    "节日红包": "Holiday red envelope", "药房": "Pharmacy", "菜市场": "Wet market", "衬衫": "Shirt",
    "视频会员": "Video streaming", "请客聚餐": "Treated friends to dinner", "货币基金收益": "Money-market returns",
    "赎回部分活钱理财": "Redeem part of money-market fund", "超市": "Supermarket",
    "转入活钱理财": "Move to money-market fund", "运动健身": "Fitness", "返乡高铁": "High-speed rail home",
    "追加活钱理财": "Add to money-market fund", "通信运营商": "Carrier", "通勤": "Commute", "酒店": "Hotel",
    "酒店民宿": "Hotels and stays", "银行": "Bank", "银行利息": "Bank interest", "银行活钱理财": "Bank money-market fund",
    "银行活钱理财期初余额": "Bank money-market opening balance", "银行理财": "Bank fund",
    "门诊商业保险报销": "Outpatient insurance claim", "门诊检查": "Outpatient visit", "零钱充值": "Wallet top-up",
    "餐厅": "Restaurant", "餐饮正餐": "Dining", "饮品咖啡": "Drinks and coffee",
}

CHINESE = re.compile(r"[一-鿿]")
QUOTED = re.compile(r'"([^"]*)"')


def translate(text: str, missing: set) -> str:
    def quoted(match):
        value = match.group(1)
        if not CHINESE.search(value):
            return match.group(0)
        if value not in EN:
            missing.add(value)
            return match.group(0)
        return '"' + EN[value] + '"'

    out = []
    for line in text.split("\n"):
        code, sep, comment = line.partition(";")
        code = QUOTED.sub(quoted, code)
        # Comments are not shown in the App; drop Chinese ones.
        if sep and CHINESE.search(comment):
            comment = ""
            sep = "" if not code.strip() else ""
        out.append((code + sep + comment).rstrip() if sep or code.strip() else code.rstrip())
    return "\n".join(out)


def main() -> int:
    if TARGET.exists():
        shutil.rmtree(TARGET)
    missing: set = set()
    for path in SOURCE.rglob("*"):
        rel = path.relative_to(SOURCE)
        if rel.parts and rel.parts[0] in {"imports", "scripts"}:
            continue
        dest = TARGET / rel
        if path.is_dir():
            dest.mkdir(parents=True, exist_ok=True)
        elif path.suffix == ".bean":
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(translate(path.read_text(encoding="utf-8"), missing), encoding="utf-8")
    if missing:
        print("No English for:", *sorted(missing), sep="\n  ", file=sys.stderr)
        return 1
    print(f"wrote {TARGET.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
