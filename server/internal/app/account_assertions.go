package app

import (
	"sort"
	"strings"
	"time"
)

// maxDetailAssertions bounds the assertions an account detail lists.
const maxDetailAssertions = 100

// CheckedAssertion is a balance assertion with the book balance it was checked
// against: everything dated before its day, sub-accounts included.
type CheckedAssertion struct {
	Date            string `json:"date"`
	Amount          int    `json:"amount"`
	ComputedBalance int    `json:"computedBalance"`
}

func (a CheckedAssertion) holds() bool { return a.Amount == a.ComputedBalance }

// AccountAssertions splits a period's closing balance at its latest assertion:
// Latest.ComputedBalance + ChangeSince is the closing balance.
type AccountAssertions struct {
	// Rows are the assertions dated from the period's start to its exclusive
	// end, newest first. One on the end day covers the whole period.
	Rows []CheckedAssertion `json:"rows"`
	// Latest is the newest assertion up to the period's end, which may be from
	// before the period.
	Latest            *CheckedAssertion `json:"latest"`
	TransactionsSince int               `json:"transactionsSince"`
	ChangeSince       int               `json:"changeSince"`
	// CoveredBy is the first assertion after the period that holds, and so
	// vouches for every transaction in it.
	CoveredBy *CheckedAssertion `json:"coveredBy,omitempty"`
}

// accountAssertions returns nil when the account's own transactions do not
// explain its asserted balances, as for a parent asserted over its children.
func accountAssertions(txns []Transaction, assertions []BalanceAssertion, account, currency, start, end string, closing int) *AccountAssertions {
	var own []BalanceAssertion
	for _, assertion := range assertions {
		if assertion.Account == account && defaultAccountCurrency(account, assertion.Currency) == currency {
			own = append(own, assertion)
		}
	}
	result := &AccountAssertions{Rows: []CheckedAssertion{}}
	if len(own) == 0 {
		return result
	}
	sort.SliceStable(own, func(i, j int) bool { return own[i].Date < own[j].Date })

	// Each transaction's change by day, then running totals up to each assertion.
	type movement struct {
		date   string
		change int
	}
	var movements []movement
	for _, txn := range txns {
		change, matched := 0, false
		for _, posting := range txn.Postings {
			if postingCurrency(posting) != currency {
				continue
			}
			if strings.HasPrefix(posting.Account, account+":") {
				return nil
			}
			if posting.Account == account {
				change += posting.Amount
				matched = true
			}
		}
		if matched {
			movements = append(movements, movement{txn.Date, change})
		}
	}
	sort.SliceStable(movements, func(i, j int) bool { return movements[i].date < movements[j].date })

	balance, next := 0, 0
	for _, assertion := range own {
		for next < len(movements) && movements[next].date < assertion.Date {
			balance += movements[next].change
			next++
		}
		checked := CheckedAssertion{Date: assertion.Date, Amount: assertion.Amount, ComputedBalance: balance}
		if end != "" && assertion.Date > end {
			if checked.holds() {
				result.CoveredBy = &checked
				break
			}
			continue
		}
		result.Latest = &checked
		if start == "" || assertion.Date >= start {
			result.Rows = append(result.Rows, checked)
		}
	}
	if result.Latest != nil {
		for _, move := range movements {
			if move.date >= result.Latest.Date && (end == "" || move.date < end) {
				result.TransactionsSince++
			}
		}
		result.ChangeSince = closing - result.Latest.ComputedBalance
	}
	for i, j := 0, len(result.Rows)-1; i < j; i, j = i+1, j-1 {
		result.Rows[i], result.Rows[j] = result.Rows[j], result.Rows[i]
	}
	if len(result.Rows) > maxDetailAssertions {
		result.Rows = result.Rows[:maxDetailAssertions]
	}
	return result
}

// AccountStatusIndicators rates each open asset and liability account:
//
//	red     its latest assertion does not match the book, however much was
//	        booked or time passed since
//	green   the latest assertion holds and nothing is dated after it
//	yellow  transactions follow the latest assertion, or it has none
//	grey    never asserted, with no activity in the last 60 days
func AccountStatusIndicators(txns []Transaction, assertions []BalanceAssertion, accounts []Account) []AccountStatus {
	type check struct {
		assertion BalanceAssertion
		computed  int
	}
	type tracked struct {
		// The latest assertion of each currency.
		checks      map[string]*check
		latestDate  string
		lastTxnDate string
		since       int
	}
	eligible := map[string]*tracked{}
	for _, account := range accounts {
		if account.Active && (strings.HasPrefix(account.Account, "Assets:") || strings.HasPrefix(account.Account, "Liabilities:")) {
			eligible[account.Account] = &tracked{checks: map[string]*check{}}
		}
	}
	for _, assertion := range assertions {
		state := eligible[assertion.Account]
		if state == nil {
			continue
		}
		assertion.Currency = defaultAccountCurrency(assertion.Account, assertion.Currency)
		if current := state.checks[assertion.Currency]; current == nil || assertion.Date > current.assertion.Date {
			state.checks[assertion.Currency] = &check{assertion: assertion}
		}
		state.latestDate = max(state.latestDate, assertion.Date)
	}

	for _, txn := range txns {
		for index, posting := range txn.Postings {
			// A parent's assertion covers its sub-accounts, as in Beancount.
			for name := posting.Account; name != ""; {
				if state := eligible[name]; state != nil {
					if check := state.checks[postingCurrency(posting)]; check != nil && txn.Date < check.assertion.Date {
						check.computed += posting.Amount
					}
				}
				cut := strings.LastIndexByte(name, ':')
				if cut < 0 {
					break
				}
				name = name[:cut]
			}
			state := eligible[posting.Account]
			if state == nil || postingRepeated(txn.Postings[:index], posting.Account) {
				continue
			}
			state.lastTxnDate = max(state.lastTxnDate, txn.Date)
			if txn.Date >= state.latestDate {
				state.since++
			}
		}
	}

	staleCutoff := time.Now().AddDate(0, 0, -60).Format("2006-01-02")
	var out []AccountStatus
	for _, account := range accounts {
		state := eligible[account.Account]
		if state == nil || !account.Active {
			continue
		}
		status := AccountStatus{Account: account.Account, Status: "grey", TransactionsSince: &state.since}
		if date := max(state.latestDate, state.lastTxnDate); date != "" {
			kind := "transaction"
			if state.latestDate != "" && state.latestDate >= state.lastTxnDate {
				kind = "balance"
			}
			status.LastEntryDate, status.LastEntryType = &date, &kind
		}
		if len(state.checks) == 0 {
			if state.lastTxnDate != "" && state.lastTxnDate >= staleCutoff {
				status.Status = "yellow"
			}
			out = append(out, status)
			continue
		}

		// The assertion to report: a failed one, else the newest, else the one
		// in the account's own currency.
		var shown *check
		better := func(candidate, current *check) bool {
			failed, currentFailed := candidate.computed != candidate.assertion.Amount, current.computed != current.assertion.Amount
			if failed != currentFailed {
				return failed
			}
			if candidate.assertion.Date != current.assertion.Date {
				return candidate.assertion.Date > current.assertion.Date
			}
			own := defaultAccountCurrency(account.Account, account.Currency)
			if (candidate.assertion.Currency == own) != (current.assertion.Currency == own) {
				return candidate.assertion.Currency == own
			}
			return candidate.assertion.Currency < current.assertion.Currency
		}
		for _, candidate := range state.checks {
			if shown == nil || better(candidate, shown) {
				shown = candidate
			}
		}
		switch {
		case shown.computed != shown.assertion.Amount:
			status.Status = "red"
		case state.latestDate >= state.lastTxnDate:
			status.Status = "green"
		default:
			status.Status = "yellow"
		}
		status.AssertionAmount, status.ComputedBalance = &shown.assertion.Amount, &shown.computed
		status.AssertionDate, status.AssertionCurrency = &shown.assertion.Date, &shown.assertion.Currency
		out = append(out, status)
	}
	return out
}

func postingRepeated(earlier []Posting, account string) bool {
	for _, posting := range earlier {
		if posting.Account == account {
			return true
		}
	}
	return false
}
