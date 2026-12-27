package app

import (
	"errors"
	"fmt"
	"strings"
)

// importBooking is a statement with accounts: every row is either in an entry
// or skipped with a reason.
type importBooking struct {
	Entries  []bookedEntry
	Skipped  []skippedRow
	Warnings []string
}

// bookedEntry is one transaction to write.
type bookedEntry struct {
	// Lines are the statement rows it books; a currency exchange has two.
	Lines []int
	// FeeOf is the row whose fee this entry books, when it has no Lines.
	FeeOf     int
	Date      string
	Payee     string
	Narration string
	Tags      []string
	Metadata  []bookedMetadata
	Postings  []bookedPosting
	Hints     importHints
	// Unverified entries are flagged ! until the user has checked them.
	Unverified bool
}

type bookedMetadata struct {
	Key   string
	Value string
}

type bookedPosting struct {
	Account  string
	Amount   int
	Currency string
	// TotalCost and CostCurrency are the @@ price of a currency exchange.
	TotalCost    int
	CostCurrency string
}

type skippedRow struct {
	Line   int
	Reason string
}

func (entry *bookedEntry) meta(key, value string) {
	entry.Metadata = append(entry.Metadata, bookedMetadata{Key: key, Value: value})
}

func (entry *bookedEntry) post(account string, amount int, currency string) {
	entry.Postings = append(entry.Postings, bookedPosting{Account: account, Amount: amount, Currency: currency})
}

func (booking *importBooking) skip(row statementRow, reason string) {
	booking.Skipped = append(booking.Skipped, skippedRow{Line: row.Line, Reason: reason})
}

// checkBookingCoversStatement holds every importer to the same rule: each row
// of the bill is booked once or skipped with a reason.
func checkBookingCoversStatement(statement importStatement, booking importBooking) error {
	seen := make(map[int]int, len(statement.Rows))
	for _, entry := range booking.Entries {
		if len(entry.Lines) == 0 && entry.FeeOf == 0 {
			return errors.New("生成了一笔不对应账单明细的交易，已停止导入")
		}
		for _, line := range entry.Lines {
			seen[line]++
		}
	}
	for _, skipped := range booking.Skipped {
		if skipped.Reason == "" {
			return fmt.Errorf("第 %d 笔交易被跳过但没有原因，已停止导入", skipped.Line)
		}
		seen[skipped.Line]++
	}
	for _, row := range statement.Rows {
		if count := seen[row.Line]; count != 1 {
			return fmt.Errorf("第 %d 笔交易（%s %s %s）处理了 %d 次，应为 1 次，已停止导入", row.Line, row.Date, row.Counterparty, fromCents(row.Amount), count)
		}
		delete(seen, row.Line)
	}
	if len(seen) > 0 {
		return fmt.Errorf("生成了 %d 笔账单里没有的交易，已停止导入", len(seen))
	}
	return nil
}

func renderBookedEntries(entries []bookedEntry) string {
	var out strings.Builder
	for index, entry := range entries {
		if index > 0 {
			out.WriteString("\n")
		}
		entry.render(&out)
	}
	return out.String()
}

func (entry bookedEntry) render(out *strings.Builder) {
	flag := "*"
	if entry.Unverified {
		flag = "!"
	}
	fmt.Fprintf(out, `%s %s "%s"`, entry.Date, flag, escapeBean(entry.Payee))
	if entry.Narration != "" {
		fmt.Fprintf(out, ` "%s"`, escapeBean(entry.Narration))
	}
	for _, tag := range entry.Tags {
		out.WriteString(" #" + tag)
	}
	out.WriteString("\n")
	for _, item := range entry.Metadata {
		if item.Value != "" {
			fmt.Fprintf(out, "  %s: \"%s\"\n", item.Key, escapeBean(item.Value))
		}
	}
	for _, item := range entry.Hints.metadata() {
		fmt.Fprintf(out, "  %s: \"%s\"\n", item.Key, escapeBean(item.Value))
	}
	for _, posting := range entry.Postings {
		fmt.Fprintf(out, "  %s %s %s", posting.Account, fromCents(posting.Amount), posting.Currency)
		if posting.CostCurrency != "" {
			fmt.Fprintf(out, " @@ %s %s", fromCents(posting.TotalCost), posting.CostCurrency)
		}
		out.WriteString("\n")
	}
}
