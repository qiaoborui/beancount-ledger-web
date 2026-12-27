package app

import (
	"strings"

	"github.com/deb-sig/double-entry-generator/v2/pkg/ir"
)

// classifyDEGRow reads what a bill says in words rather than in a column:
// refunds, and money moved between the user's own wallets and cards.
func classifyDEGRow(provider string, order *ir.Order, row *statementRow) {
	switch provider {
	case "wechat":
		classifyWechatRow(order, row)
	case "alipay":
		classifyAlipayRow(order, row)
	case "meituan":
		if row.Kind == statementRowIncome {
			row.Kind = statementRowRefund
		}
	case "jd":
		classifyJDRow(order, row)
	case "cmb":
		row.Instrument = cardInstrument("招商银行信用卡", order.Method)
		row.Kind = creditCardRowKind(row.Amount, row.Description)
	case "hsbchk-credit":
		row.Instrument = "汇丰香港信用卡"
		row.Kind = creditCardRowKind(row.Amount, row.Description+" "+row.Counterparty)
	case "cmb-checking":
		row.Instrument = "招商银行储蓄卡"
		if strings.Contains(order.TxTypeOriginal, "信用卡还款") {
			row.asTransfer(row.Instrument, "招商银行信用卡")
		}
	}
}

func cardInstrument(name, last4 string) string {
	if last4 = strings.TrimSpace(last4); last4 == "" {
		return name
	}
	return name + "(" + last4 + ")"
}

// creditCardRowKind tells a repayment from a refund on a card bill.
func creditCardRowKind(amount int, description string) statementRowKind {
	if amount <= 0 {
		return statementKindForAmount(amount)
	}
	upper := strings.ToUpper(description)
	for _, word := range []string{"还款", "還款", "PAYMENT", "AUTOPAY"} {
		if strings.Contains(upper, word) {
			return statementRowTransfer
		}
	}
	return statementRowRefund
}

// asTransfer marks the row as money leaving one wallet or card for another.
func (row *statementRow) asTransfer(from, to string) {
	row.Kind = statementRowTransfer
	row.Instrument, row.CounterInstrument = from, to
	row.Amount = -abs(row.Amount)
}

func classifyWechatRow(order *ir.Order, row *statementRow) {
	const change, changePlus = "零钱", "零钱通"
	method := strings.Trim(order.Method, "/ ")
	if method == "" {
		method = change
	}
	row.Instrument = method
	kind := order.TxTypeOriginal
	switch {
	case kind == "零钱提现":
		row.asTransfer(change, method)
	case kind == "零钱充值":
		row.asTransfer(method, change)
	case strings.HasPrefix(kind, "转入零钱通"):
		if from := strings.TrimPrefix(kind, "转入零钱通-来自"); from != kind {
			method = from
		}
		row.asTransfer(method, changePlus)
	case strings.HasPrefix(kind, "零钱通转出"):
		to, _ := strings.CutPrefix(kind, "零钱通转出-到")
		if to == kind {
			to = change
		}
		row.asTransfer(changePlus, to)
	case kind == "信用卡还款":
		row.asTransfer(method, strings.TrimSuffix(order.Peer, "还款"))
	case kind == "购买理财通":
		row.asTransfer(method, "理财通")
	case strings.Contains(kind, "退款") && order.Type == ir.TypeRecv:
		row.Kind = statementRowRefund
	}
}

func classifyAlipayRow(order *ir.Order, row *statementRow) {
	const fund = "余额宝"
	item := order.Item
	switch {
	case strings.HasPrefix(item, "退款-") || order.Category == "退款" || order.Metadata["status"] == "退款成功":
		row.Kind, row.Amount = statementRowRefund, abs(row.Amount)
	case order.Type != ir.TypeUnknown:
	case strings.Contains(item, fund) && strings.Contains(item, "收益"):
		row.Kind, row.Amount, row.Instrument = statementRowIncome, abs(row.Amount), fund
	case strings.Contains(item, "至"+fund):
		row.Kind, row.Amount, row.Instrument = statementRowTransfer, abs(row.Amount), fund
	case strings.Contains(item, fund) && strings.Contains(item, "转入"):
		if row.Instrument == "" || row.Instrument == fund {
			row.Instrument = "余额"
		}
		row.asTransfer(row.Instrument, fund)
	case strings.Contains(item, fund) && strings.Contains(item, "转出"):
		to := row.Instrument
		if to == "" || to == fund {
			to = "余额"
		}
		row.asTransfer(fund, to)
	case strings.Contains(item, "花呗") && strings.Contains(item, "还款"):
		row.asTransfer(row.Instrument, "花呗")
	case strings.Contains(item, "信用卡还款") || order.Category == "信用借还":
		row.asTransfer(row.Instrument, "")
	}
}

func classifyJDRow(order *ir.Order, row *statementRow) {
	switch {
	case order.Metadata["status"] == "退款成功" || strings.HasPrefix(order.Item, "退款"):
		row.Kind, row.Amount = statementRowRefund, abs(row.Amount)
	case order.Type == ir.TypeUnknown && strings.Contains(order.Item, "白条") && strings.Contains(order.Item, "还款"):
		row.asTransfer(row.Instrument, "京东白条")
	case order.Type == ir.TypeUnknown:
		// An order that was refunded in full is 不计收支, and so is its refund.
		row.Kind = statementRowExpense
	}
}
