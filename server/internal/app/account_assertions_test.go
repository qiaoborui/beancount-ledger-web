package app

import (
	"reflect"
	"testing"
	"time"
)

func cashTxn(date string, amount int) Transaction {
	return Transaction{Date: date, Postings: []Posting{
		{Account: "Assets:Cash", Currency: "CNY", Amount: amount},
		{Account: "Equity:Opening", Currency: "CNY", Amount: -amount},
	}}
}

func TestAccountStatusIndicators(t *testing.T) {
	day := func(offset int) string { return time.Now().AddDate(0, 0, offset).Format("2006-01-02") }
	accounts := []Account{{Account: "Assets:Cash", Currency: "CNY", Active: true}}
	assertion := func(offset, amount int) BalanceAssertion {
		return BalanceAssertion{Account: "Assets:Cash", Currency: "CNY", Date: day(offset), Amount: amount}
	}
	cases := []struct {
		name       string
		txns       []Transaction
		assertions []BalanceAssertion
		status     string
		since      int
	}{
		{"holds", []Transaction{cashTxn(day(-3), 100)}, []BalanceAssertion{assertion(-2, 100)}, "green", 0},
		{"still holds when old", []Transaction{cashTxn(day(-200), 100)}, []BalanceAssertion{assertion(-199, 100)}, "green", 0},
		{"transactions follow", []Transaction{cashTxn(day(-3), 100), cashTxn(day(-1), 5), cashTxn(day(0), 5)}, []BalanceAssertion{assertion(-2, 100)}, "yellow", 2},
		{"same-day transaction is not covered", []Transaction{cashTxn(day(-3), 100), cashTxn(day(-2), 5)}, []BalanceAssertion{assertion(-2, 100)}, "green", 1},
		{"failure outlasts later transactions", []Transaction{cashTxn(day(-3), 100), cashTxn(day(-1), 5)}, []BalanceAssertion{assertion(-2, 90)}, "red", 1},
		{"a later assertion clears a failure", []Transaction{cashTxn(day(-3), 100)}, []BalanceAssertion{assertion(-2, 90), assertion(-1, 100)}, "green", 0},
	}
	for _, test := range cases {
		t.Run(test.name, func(t *testing.T) {
			got := AccountStatusIndicators(test.txns, test.assertions, accounts)
			if len(got) != 1 || got[0].Status != test.status || got[0].TransactionsSince == nil || *got[0].TransactionsSince != test.since {
				t.Fatalf("got %+v, want %s with %d since", got, test.status, test.since)
			}
			if got[0].AssertionDate == nil || got[0].AssertionAmount == nil || got[0].ComputedBalance == nil {
				t.Fatalf("missing assertion evidence: %+v", got[0])
			}
		})
	}

	unasserted := AccountStatusIndicators([]Transaction{cashTxn(day(-1), 1)}, nil, accounts)[0]
	if unasserted.Status != "yellow" || unasserted.AssertionDate != nil || *unasserted.TransactionsSince != 1 {
		t.Fatalf("unasserted: %+v", unasserted)
	}
	if stale := AccountStatusIndicators([]Transaction{cashTxn(day(-90), 1)}, nil, accounts)[0]; stale.Status != "grey" {
		t.Fatalf("stale: %+v", stale)
	}
}

func TestAccountStatusChecksEachCurrencyAndSubAccounts(t *testing.T) {
	accounts := []Account{{Account: "Assets:Bank", Currency: "CNY", Active: true}, {Account: "Assets:Bank:Card", Currency: "CNY", Active: true}}
	txns := []Transaction{{Date: "2026-01-01", Postings: []Posting{
		{Account: "Assets:Bank:Card", Currency: "CNY", Amount: 100},
		{Account: "Assets:Bank", Currency: "USD", Amount: 7},
	}}}
	got := AccountStatusIndicators(txns, []BalanceAssertion{
		{Account: "Assets:Bank", Currency: "CNY", Date: "2026-01-02", Amount: 100},
		{Account: "Assets:Bank", Currency: "USD", Date: "2026-01-02", Amount: 7},
	}, accounts)
	if got[0].Status != "green" || *got[0].AssertionCurrency != "CNY" {
		t.Fatalf("parent: %+v", got[0])
	}
	got = AccountStatusIndicators(txns, []BalanceAssertion{
		{Account: "Assets:Bank", Currency: "USD", Date: "2026-01-02", Amount: 8},
		{Account: "Assets:Bank", Currency: "CNY", Date: "2026-01-03", Amount: 100},
	}, accounts)
	if got[0].Status != "red" || *got[0].AssertionCurrency != "USD" || *got[0].ComputedBalance != 7 {
		t.Fatalf("failed currency: %+v", got[0])
	}
}

func TestAccountAssertionsSplitThePeriod(t *testing.T) {
	txns := []Transaction{cashTxn("2026-01-10", 100), cashTxn("2026-02-05", 20), cashTxn("2026-02-10", 3), cashTxn("2026-03-02", 1)}
	assertions := []BalanceAssertion{
		{Account: "Assets:Cash", Currency: "CNY", Date: "2026-01-20", Amount: 100},
		{Account: "Assets:Cash", Currency: "CNY", Date: "2026-02-10", Amount: 130},
		{Account: "Assets:Other", Currency: "CNY", Date: "2026-02-11", Amount: 1},
	}
	got := accountAssertions(txns, assertions, "Assets:Cash", "CNY", "2026-02-01", "2026-03-01", 123)
	latest := CheckedAssertion{Date: "2026-02-10", Amount: 130, ComputedBalance: 120}
	want := &AccountAssertions{Rows: []CheckedAssertion{latest}, Latest: &latest, TransactionsSince: 1, ChangeSince: 3}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %+v, want %+v", got, want)
	}

	// An assertion from before the period still anchors it, without a row.
	got = accountAssertions(txns, assertions[:1], "Assets:Cash", "CNY", "2026-02-01", "2026-03-01", 123)
	if len(got.Rows) != 0 || got.Latest == nil || got.TransactionsSince != 2 || got.ChangeSince != 23 {
		t.Fatalf("before the period: %+v", got)
	}

	// One after the period vouches for it only when it holds.
	later := append(assertions[:1:1], BalanceAssertion{Account: "Assets:Cash", Currency: "CNY", Date: "2026-03-05", Amount: 124})
	if got = accountAssertions(txns, later, "Assets:Cash", "CNY", "2026-02-01", "2026-03-01", 123); got.CoveredBy == nil || got.CoveredBy.Date != "2026-03-05" {
		t.Fatalf("covered: %+v", got)
	}
	later[1].Amount = 1
	if got = accountAssertions(txns, later, "Assets:Cash", "CNY", "2026-02-01", "2026-03-01", 123); got.CoveredBy != nil {
		t.Fatalf("failed later assertion: %+v", got.CoveredBy)
	}

	children := append(txns[:4:4], Transaction{Date: "2026-01-01", Postings: []Posting{{Account: "Assets:Cash:Drawer", Currency: "CNY", Amount: 1}}})
	if got = accountAssertions(children, assertions, "Assets:Cash", "CNY", "", "", 0); got != nil {
		t.Fatalf("parent account: %+v", got)
	}
}
