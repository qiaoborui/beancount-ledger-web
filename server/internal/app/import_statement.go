package app

// Reading a bill and deciding where it is booked are separate steps. A parser
// turns a file into importStatement: what the bill says, with no ledger
// accounts. A booker (import_booking.go) then gives every row its accounts.

// importStatement is the content of one bill.
type importStatement struct {
	Rows []statementRow
	// Warnings are rows read on an assumption the user should check.
	Warnings []string
}

type statementRowKind string

const (
	statementRowExpense statementRowKind = "expense"
	statementRowIncome  statementRowKind = "income"
	// statementRowRefund is money back for an earlier expense.
	statementRowRefund statementRowKind = "refund"
	// statementRowTransfer moves money from Instrument to CounterInstrument,
	// or the other way when Amount is positive.
	statementRowTransfer statementRowKind = "transfer"
	// statementRowUnknown is a row whose direction the bill does not state,
	// such as Alipay's 不计收支. Its Amount is negative by convention.
	statementRowUnknown statementRowKind = "unknown"
)

// statementRow is one transaction as the bill states it.
type statementRow struct {
	// Line is the row's position among the transactions, counted from 1.
	Line int
	Date string
	// Amount is the change of the billed account's balance in cents: money in
	// is positive, money out is negative.
	Amount       int
	Currency     string
	Counterparty string
	Description  string
	// Instrument is the wallet or card Amount belongs to, as the bill names it.
	Instrument string
	// CounterInstrument is the other end of a transfer, when the bill names it.
	CounterInstrument string
	Kind              statementRowKind
	// Fee is charged on top of Amount, in cents.
	Fee     int
	OrderID string
	// CategoryHint is the bill's own category, such as Alipay's 交易分类.
	CategoryHint string
	// Unverified is set when the row was read by guessing, not by a format.
	Unverified bool
	// ExchangeLine is the row with the other currency of an exchange.
	ExchangeLine int
	// Metadata is written with the entry.
	Metadata []bookedMetadata
	// source is the parser's own record, which the YAML rules match against.
	source any
}

func statementKindForAmount(amount int) statementRowKind {
	switch {
	case amount > 0:
		return statementRowIncome
	case amount < 0:
		return statementRowExpense
	default:
		return statementRowUnknown
	}
}

// classify tells refunds and card repayments from income and spending by the
// words of the bill.
func (row *statementRow) classify(creditCard bool, words string) {
	row.Kind = statementKindForAmount(row.Amount)
	switch {
	case creditCard:
		row.Kind = creditCardRowKind(row.Amount, words)
	case row.Amount > 0 && tableRefundRe.MatchString(words):
		row.Kind = statementRowRefund
	case row.Amount < 0 && tableCardPaidRe.MatchString(words):
		row.asTransfer(row.Instrument, "")
	}
}
