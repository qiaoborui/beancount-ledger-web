package app

import (
	"encoding/json"
	"fmt"
	"math"
	"reflect"
	"slices"
	"testing"
)

func totalsTransaction(date string, tags []string, postings ...any) Transaction {
	txn := Transaction{Date: date, Tags: tags}
	for i := 0; i < len(postings); i += 2 {
		txn.Postings = append(txn.Postings, Posting{Account: postings[i].(string), Amount: postings[i+1].(int), Currency: "CNY"})
	}
	return txn
}

func readTotals(t *testing.T, snapshot *LedgerSnapshot, query map[string]string) localTransactionTotals {
	t.Helper()
	for key, value := range map[string]string{"start": "2026-01-01", "end": "2027-01-01"} {
		if _, ok := query[key]; !ok {
			query[key] = value
		}
	}
	status, raw, err := localTransactionTotalsResponse(snapshot, query)
	if status != 200 || err != nil {
		t.Fatalf("%d %v", status, err)
	}
	var totals localTransactionTotals
	if err := json.Unmarshal(raw, &totals); err != nil {
		t.Fatal(err)
	}
	slices.Sort(totals.Accounts)
	slices.Sort(totals.Tags)
	return totals
}

func TestTransactionTotalsFollowTheListsRules(t *testing.T) {
	_, snapshot := overviewFixture(
		totalsTransaction("2025-12-31", nil, "Expenses:Old", 1, "Assets:Old", -1),
		totalsTransaction("2026-01-02", []string{"trip", ""}, "Expenses:Food", 300, "Expenses:Drink", 200, "Assets:Cash", -500),
		totalsTransaction("2026-01-02", nil, "Expenses:Food", -120, "Assets:Cash", 120),
		totalsTransaction("2026-01-03", []string{"work"}, "Income:Salary", -900, "Assets:Bank", 900),
		totalsTransaction("2026-01-03", nil, "Income:Salary", 40, "Assets:Bank", -40),
		totalsTransaction("2026-01-04", []string{"trip"}, "Assets:Bank", -70, "Assets:Cash", 30, "Liabilities:Card", 40),
		totalsTransaction("2026-01-05", nil, "Equity:Opening", -10, "Assets:Bank", 10, "Expenses:Food", 0),
		totalsTransaction("2027-01-01", nil, "Expenses:New", 1, "Assets:New", -1),
	)
	all := readTotals(t, snapshot, map[string]string{})
	if !all.Complete || all.FullRangeCount != 6 || all.Expense != 2 || all.Income != 2 || all.Transfer != 2 {
		t.Fatalf("%+v", all)
	}
	if want := []string{"Assets:Bank", "Assets:Cash", "Equity:Opening", "Expenses:Drink", "Expenses:Food", "Income:Salary", "Liabilities:Card"}; !slices.Equal(all.Accounts, want) {
		t.Fatalf("accounts %v", all.Accounts)
	}
	if !slices.Equal(all.Tags, []string{"trip", "work"}) {
		t.Fatalf("tags %v", all.Tags)
	}
	wantDays := []localTotalsDay{
		{Date: "2026-01-05", Count: 1, Transfer: true},
		{Date: "2026-01-04", Count: 1, Transfer: true},
		{Date: "2026-01-03", Count: 2, Income: 900, Expense: 40},
		{Date: "2026-01-02", Count: 2, SignedExpense: 380, Income: 120, Expense: 500},
	}
	if !reflect.DeepEqual(all.Days, wantDays) {
		t.Fatalf("days %+v", all.Days)
	}
	got := map[localCategoryKey][2]int{}
	for _, category := range all.Categories {
		got[category.localCategoryKey] = [2]int{category.Count, category.Total}
	}
	want := map[localCategoryKey][2]int{
		{Kind: "multiple"}:                           {1, 500},
		{Kind: "category", Account: "Expenses:Food"}: {1, 120},
		{Kind: "category", Account: "Income:Salary"}: {2, 940},
		{Kind: "transfer", From: "Assets:Bank"}:      {1, 70},
		{Kind: "equity"}:                             {1, 10},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("categories %+v", got)
	}

	// The tabs keep their counts; the days and categories follow the kind.
	income := readTotals(t, snapshot, map[string]string{"kind": "income"})
	if income.Expense != 2 || income.Transfer != 2 || len(income.Days) != 2 || income.Days[1].Count != 1 || len(income.Categories) != 2 {
		t.Fatalf("%+v", income)
	}
	account := readTotals(t, snapshot, map[string]string{"account": "Expenses"})
	if account.FullRangeCount != 6 || account.Expense+account.Income+account.Transfer != 3 || len(account.Accounts) != 7 {
		t.Fatalf("%+v", account)
	}
	if partial := readTotals(t, snapshot, map[string]string{"account": "Exp"}); len(partial.Days) != 0 {
		t.Fatalf("%+v", partial)
	}
	if tagged := readTotals(t, snapshot, map[string]string{"tags": `["trip","none"]`}); len(tagged.Days) != 2 || len(tagged.Tags) != 2 {
		t.Fatalf("%+v", tagged)
	}
}

func TestTransactionTotalsDeclineWhatMightOverflowOrPassALimit(t *testing.T) {
	for _, amounts := range [][2]int{{math.MinInt, 0}, {math.MaxInt, 1}, {1 << 60, -(1 << 60)}} {
		_, snapshot := overviewFixture(totalsTransaction("2026-01-02", []string{"trip"}, "Expenses:Food", amounts[0], "Assets:Cash", amounts[1]))
		if totals := readTotals(t, snapshot, map[string]string{}); totals.Complete || totals.FullRangeCount != 0 || totals.Revision == "" {
			t.Fatalf("%v: %+v", amounts, totals)
		}
		if _, ok := countEventTags(snapshot, "2026-01-01", "2027-01-01"); ok {
			t.Fatalf("%v: event totals accepted", amounts)
		}
	}
	txns := make([]Transaction, localTotalsNameLimit+1)
	for i := range txns {
		txns[i] = totalsTransaction("2026-01-02", nil, fmt.Sprintf("Expenses:A%d", i), 1)
	}
	_, snapshot := overviewFixture(txns...)
	if readTotals(t, snapshot, map[string]string{}).Complete {
		t.Fatal("too many accounts accepted")
	}
	for _, query := range []map[string]string{{}, {"start": "2026-01-02", "end": "2026-01-02"}, {"start": "2026-02-30", "end": "2026-03-01"},
		{"start": "2026-01-01", "end": "2026-02-01", "kind": "other"}, {"start": "2026-01-01", "end": "2026-02-01", "tags": "trip"}} {
		if status, _, err := localTransactionTotalsResponse(snapshot, query); status != 400 || err == nil {
			t.Fatalf("%v: %d %v", query, status, err)
		}
	}
}

func TestEventTagTotals(t *testing.T) {
	foreign := totalsTransaction("2026-01-05", []string{"trip", "trip", "work"}, "Expenses:Food", 700, "Assets:Cash", -700)
	foreign.Postings[0].Currency = "USD"
	_, snapshot := overviewFixture(
		totalsTransaction("2026-01-02", []string{"trip"}, "Expenses:Food", 300, "Assets:Cash", -300),
		totalsTransaction("2026-01-02", []string{"trip"}, "Income:Refund", -50, "Assets:Cash", 50),
		totalsTransaction("2026-01-03", []string{""}, "Expenses:Food", 1, "Assets:Cash", -1),
		foreign,
	)
	tags, ok := countEventTags(snapshot, "2026-01-01", "2027-01-01")
	if !ok || len(tags) != 2 {
		t.Fatalf("%v %v", tags, ok)
	}
	want := localEventTag{Tag: "trip", Count: 3, Expense: 1000, Income: 50, Currency: "CNY", Start: "2026-01-02", End: "2026-01-05",
		Amounts: []localEventAmount{{"CNY", 300, 50}, {"USD", 700, 0}},
		Days: []localEventDay{
			{"2026-01-02", 2, []localEventAmount{{"CNY", 300, 50}}},
			{"2026-01-05", 1, []localEventAmount{{"USD", 700, 0}}},
		}}
	if !reflect.DeepEqual(*tags[0], want) {
		t.Fatalf("%+v", *tags[0])
	}
	if tags[1].Tag != "work" || tags[1].Currency != "USD" || tags[1].Count != 1 {
		t.Fatalf("%+v", *tags[1])
	}
}

// Past the limit a tag keeps its totals but no days.
func TestEventTagTotalsDropTooManyDays(t *testing.T) {
	var txns []Transaction
	for i := range localEventTagDayLimit + 5 {
		date := fmt.Sprintf("%04d-%02d-%02d", 2000+i/336, 1+i%336/28, 1+i%28)
		txns = append(txns, totalsTransaction(date, []string{"daily"}, "Expenses:Food", 2, "Assets:Cash", -2))
	}
	_, snapshot := overviewFixture(txns...)
	tags, ok := countEventTags(snapshot, "0001-01-01", "9999-12-31")
	if !ok || tags[0].Count != len(txns) || tags[0].Amounts[0].Spend != 2*len(txns) || len(tags[0].Days) != 0 {
		t.Fatalf("%v %+v", ok, tags[0])
	}
}
