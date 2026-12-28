package app

import (
	"encoding/json"
	"reflect"
	"slices"
	"testing"
	"time"
)

var cashFlowTestAccounts = []Account{
	{Account: "Assets:Cash", Active: true, Group: "cash"},
	{Account: "Assets:Yuebao", Label: "余额宝", Active: true, Group: "wealth"},
	{Account: "Assets:Funds", Label: "基金", Active: true, Group: "wealth"},
	{Account: "Assets:Closed", Active: false, Group: "cash"},
	{Account: "Liabilities:Card", Label: "Card", Active: true, Group: "credit",
		Metadata: map[string]MetadataValue{"statement-day": "10", "due-day": "28"}},
}

func cashFlowTxn(date, payee, from, to string, amount int) Transaction {
	return Transaction{Date: date, Payee: payee, Postings: []Posting{
		{Account: to, Amount: amount, Currency: "CNY"}, {Account: from, Amount: -amount, Currency: "CNY"}}}
}

func plannedEntry(date, id, name, amount string) BeanEntry {
	return BeanEntry{Kind: "custom", CustomType: "cash-flow", Date: date, CustomValues: []MetadataValue{id, name, amount},
		Metadata: map[string]MetadataValue{"added": "2026-04-01"}}
}

func cashFlowOn(date string, txns []Transaction, rules []RecurringRule, chosen []string, entries ...BeanEntry) localCashFlow {
	day, _ := time.Parse(time.DateOnly, date)
	snapshot := &LedgerSnapshot{Transactions: txns, BeanEntries: entries, Accounts: cashFlowTestAccounts, Commodities: []string{"CNY"}}
	return buildLocalCashFlow(Config{}, snapshot, rules, day, "CNY", chosen)
}

func cashFlowFrom(result localCashFlow, source string) []cashFlowItem {
	items := []cashFlowItem{}
	for _, item := range result.Flows {
		if item.Source == source {
			items = append(items, item)
		}
	}
	return items
}

// cashFlowUntil is the flows up to a day, for the ones that go on all year.
func cashFlowUntil(items []cashFlowItem, last string) []cashFlowItem {
	return slices.DeleteFunc(slices.Clone(items), func(item cashFlowItem) bool { return item.Date > last })
}

func TestCashFlowStartsFromTheEverydayAccounts(t *testing.T) {
	txns := []Transaction{
		cashFlowTxn("2026-04-01", "Opening", "Equity:Opening", "Assets:Cash", 100_000),
		cashFlowTxn("2026-04-02", "Opening", "Equity:Opening", "Assets:Yuebao", 50_000),
		cashFlowTxn("2026-04-03", "Opening", "Equity:Opening", "Assets:Funds", 900_000),
		cashFlowTxn("2026-04-08", "Move", "Assets:Cash", "Assets:Yuebao", 20_000),
		cashFlowTxn("2026-04-09", "Shop", "Assets:Cash", "Expenses:Food", 1_000),
		cashFlowTxn("2026-04-15", "Rent", "Assets:Cash", "Expenses:Rent", 30_000),
	}
	result := cashFlowOn("2026-04-10", txns, nil, nil)
	want := []cashFlowAccount{{"Assets:Funds", "基金", 900_000, false}, {"Assets:Cash", accountDisplayLabel("Assets:Cash", ""), 79_000, true}, {"Assets:Yuebao", "余额宝", 70_000, true}}
	if !reflect.DeepEqual(result.Accounts, want) {
		t.Fatalf("accounts: %+v", result.Accounts)
	}
	last := len(result.Past) - 1
	if result.Past[last] != 149_000 || result.Past[last-2] != 150_000 || result.Past[last-8] != 150_000 || result.Past[last-9] != 100_000 || last != 9 {
		t.Fatalf("past: %v", result.Past)
	}
	if ledger := cashFlowFrom(result, "ledger"); len(ledger) != 1 || ledger[0].Date != "2026-04-15" || ledger[0].Amount != -30_000 {
		t.Fatalf("already in the ledger: %+v", ledger)
	}
	if chosen := cashFlowOn("2026-04-10", txns, nil, []string{"Assets:Yuebao"}); chosen.Past[last] != 70_000 {
		t.Fatalf("chosen accounts: %v", chosen.Past)
	}
}

func TestCashFlowPaysCardBillsOnTheirDueDays(t *testing.T) {
	// The bill made out on 4/10 is due 4/28, the open one 5/28.
	txns := []Transaction{
		cashFlowTxn("2026-01-20", "Shop", "Liabilities:Card", "Expenses:Food", 30_000),
		cashFlowTxn("2026-02-20", "Shop", "Liabilities:Card", "Expenses:Food", 30_000),
		cashFlowTxn("2026-03-01", "Repay", "Assets:Cash", "Liabilities:Card", 30_000),
		cashFlowTxn("2026-03-20", "Shop", "Liabilities:Card", "Expenses:Food", 60_000),
		cashFlowTxn("2026-04-01", "Repay", "Assets:Cash", "Liabilities:Card", 30_000),
		cashFlowTxn("2026-04-15", "Shop", "Liabilities:Card", "Expenses:Food", 5_000),
	}
	result := cashFlowOn("2026-04-20", txns, nil, nil)
	got := []cashFlowItem{}
	for _, item := range cashFlowUntil(cashFlowFrom(result, "card"), "2026-07-19") {
		item.Name, item.Source, item.Key = "", "", ""
		got = append(got, item)
	}
	want := []cashFlowItem{{Date: "2026-04-28", Amount: -60_000, Basis: "billed"}, {Date: "2026-05-28", Amount: -40_000, Basis: "usual"},
		{Date: "2026-06-28", Amount: -40_000, Basis: "usual"}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("bills: %+v", got)
	}
	if len(result.Cards) != 1 || result.Cards[0].DueFrom != "ledger" || result.Cards[0].DueDay != 28 {
		t.Fatalf("cards: %+v", result.Cards)
	}
	// Nothing on the card is everyday spending of the accounts.
	if len(result.Daily.Parts) != 0 || result.Daily.Days[0] != 0 {
		t.Fatalf("daily: %+v", result.Daily)
	}
	// A repayment entered ahead is that bill, not one more.
	ahead := cashFlowOn("2026-04-20", append(slices.Clone(txns), cashFlowTxn("2026-04-27", "Repay", "Assets:Cash", "Liabilities:Card", 60_000)), nil, nil)
	if !reflect.DeepEqual(ahead.Flows, result.Flows) {
		t.Fatalf("ahead: %+v", ahead.Flows)
	}
	// A bill past its day is still to be paid.
	late := cashFlowFrom(cashFlowOn("2026-05-03", txns, nil, nil), "card")
	if late[0].Date != "2026-05-04" || late[0].Due != "2026-04-28" || late[0].Amount != -60_000 {
		t.Fatalf("late: %+v", late[0])
	}
}

func TestCashFlowGuessesAMissingDueDay(t *testing.T) {
	previous := cashFlowTestAccounts
	defer func() { cashFlowTestAccounts = previous }()
	cashFlowTestAccounts = slices.Clone(previous)
	cashFlowTestAccounts[4].Metadata = nil
	txns := []Transaction{
		cashFlowTxn("2026-01-20", "Shop", "Liabilities:Card", "Expenses:Food", 30_000),
		cashFlowTxn("2026-03-22", "Repay", "Assets:Cash", "Liabilities:Card", 10_000),
	}
	if card := cashFlowOn("2026-04-20", txns, nil, nil).Cards[0]; card.DueDay != 5 || card.DueFrom != "default" {
		t.Fatalf("one repayment says nothing: %+v", card)
	}
	txns = append(txns, cashFlowTxn("2026-02-23", "Repay", "Assets:Cash", "Liabilities:Card", 5_000), cashFlowTxn("2026-04-23", "Repay", "Assets:Cash", "Liabilities:Card", 1))
	if card := cashFlowOn("2026-04-24", txns, nil, nil).Cards[0]; card.DueDay != 23 || card.DueFrom != "history" {
		t.Fatalf("history: %+v", card)
	}
	if cashFlowTestAccounts[4].Metadata != nil {
		t.Fatal("the snapshot was changed")
	}
}

func TestCashFlowFollowsRecurringRules(t *testing.T) {
	rule := RecurringRule{ID: "rent", Name: "房租", Interval: 1, Unit: "month", Start: "2026-01-31", Next: "2026-04-30", Amount: "3000.00", Currency: "CNY", From: "Assets:Cash", To: "Expenses:Rent"}
	late, paused, card, within, saving := rule, rule, rule, rule, rule
	late.ID, late.Next, late.Until = "late", "2026-04-15", "2026-04-20"
	paused.ID, paused.Paused = "paused", true
	card.ID, card.To = "card", "Liabilities:Card"
	within.ID, within.To = "within", "Assets:Yuebao"
	saving.ID, saving.To, saving.Until = "saving", "Assets:Funds", "2026-05-01"
	result := cashFlowOn("2026-04-20", nil, []RecurringRule{rule, late, paused, card, within, saving}, nil)
	got := []string{}
	for _, item := range cashFlowUntil(result.Flows, "2026-07-19") {
		if item.Amount != -300_000 {
			t.Fatalf("amount: %+v", item)
		}
		got = append(got, item.Date+" "+item.Key)
	}
	want := []string{"2026-04-21 late", "2026-04-30 rent", "2026-04-30 saving", "2026-05-31 rent", "2026-06-30 rent"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("flows: %v", got)
	}
}

func TestCashFlowFindsWhatComesEveryMonth(t *testing.T) {
	txns := []Transaction{}
	for _, month := range []string{"2026-01", "2026-02", "2026-03"} {
		txns = append(txns,
			cashFlowTxn(month+"-10", "Employer", "Income:Salary", "Assets:Cash", 1_000_000),
			cashFlowTxn(month+"-05", "Video", "Assets:Cash", "Expenses:Fun", 2_500),
			cashFlowTxn(month+"-07", "Landlord", "Assets:Cash", "Expenses:Rent", 300_000),
			// The same shop every month, never the same sum.
			cashFlowTxn(month+"-08", "Market", "Assets:Cash", "Expenses:Food", 5_000*len(txns)+1_000))
	}
	rules := []RecurringRule{{ID: "rent", Name: "房租", Interval: 1, Unit: "month", Start: "2026-04-07", Next: "2026-04-07", Amount: "3100", Currency: "CNY", From: "Assets:Cash", To: "Expenses:Rent"}}
	result := cashFlowOn("2026-04-06", txns, rules, nil)
	if len(result.Found) != 2 || result.Found[0].Name != "Employer" || result.Found[0].Day != 10 || result.Found[1].Amount != -2_500 {
		t.Fatalf("found: %+v", result.Found)
	}
	got := []string{}
	for _, item := range cashFlowUntil(cashFlowFrom(result, "found"), "2026-07-05") {
		got = append(got, item.Date+" "+item.Name+" "+item.Due)
	}
	want := []string{"2026-04-07 Video 2026-04-05", "2026-04-10 Employer ", "2026-05-05 Video ", "2026-05-10 Employer ", "2026-06-05 Video ", "2026-06-10 Employer ", "2026-07-05 Video "}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("flows: %v", got)
	}
	// Entered ahead: the ledger's own stands for that month's.
	ahead := cashFlowOn("2026-04-06", append(slices.Clone(txns), cashFlowTxn("2026-04-09", "Employer", "Income:Salary", "Assets:Cash", 1_100_000)), rules, nil)
	if ledger := cashFlowFrom(ahead, "ledger"); len(ledger) != 1 || len(cashFlowUntil(cashFlowFrom(ahead, "found"), "2026-07-05")) != len(want)-1 {
		t.Fatalf("ahead: %+v", ahead.Flows)
	}
	// Cancelled: it has not come for six weeks.
	if later := cashFlowOn("2026-05-20", txns, rules, nil); len(later.Found) != 0 {
		t.Fatalf("later: %+v", later.Found)
	}
}

func TestCashFlowExpectsWhatWasPlanned(t *testing.T) {
	txns := []Transaction{
		// Before the entry was planned, so another payment.
		cashFlowTxn("2026-03-30", "Insurer", "Assets:Cash", "Expenses:Insurance", 260_000),
		cashFlowTxn("2026-04-12", "Dentist", "Assets:Cash", "Expenses:Health", 80_000),
	}
	yearly := plannedEntry("2024-02-29", "f", "Licence", "-50 CNY")
	yearly.Metadata["every"] = "1 year"
	if next := cashFlowOn("2027-01-20", nil, nil, nil, yearly); len(next.Flows) != 1 || next.Flows[0].Date != "2027-02-28" || !next.Planned[0].Yearly {
		t.Fatalf("yearly: %+v", next)
	}
	// Twice when the year takes in two of its days, and next year's when this one's is paid.
	paid := cashFlowTxn("2027-02-20", "Office", "Assets:Cash", "Expenses:Car", 5_000)
	for _, txns := range [][]Transaction{nil, {paid}} {
		flows := cashFlowFrom(cashFlowOn("2027-02-25", txns, nil, nil, yearly), "planned")
		if len(flows) != 2-len(txns) || flows[len(flows)-1].Date != "2028-02-29" {
			t.Fatalf("yearly with %d paid: %+v", len(txns), flows)
		}
	}
	result := cashFlowOn("2026-04-20", txns, nil, nil,
		plannedEntry("2026-04-10", "a", "Insurance", "-2600.00 CNY"),
		plannedEntry("2026-04-15", "b", "Dentist", "-800 CNY"),
		plannedEntry("2026-05-15", "c", "Bonus", "5,000 CNY"),
		plannedEntry("2026-04-02", "d", "Gift", "-100 CNY"),
		plannedEntry("2026-04-02", "e", "Broken", "CNY"))
	states := map[string]string{}
	for _, planned := range result.Planned {
		states[planned.ID] = planned.State
	}
	if !reflect.DeepEqual(states, map[string]string{"a": "waiting", "b": "done", "c": "waiting", "d": "past"}) || result.Ignored != 1 {
		t.Fatalf("states: %v, ignored %d", states, result.Ignored)
	}
	ahead := cashFlowOn("2026-04-20", []Transaction{cashFlowTxn("2026-05-16", "Employer", "Income:Bonus", "Assets:Cash", 500_000)}, nil, nil,
		plannedEntry("2026-05-15", "c", "Bonus", "5,000 CNY"))
	if len(ahead.Flows) != 1 || ahead.Flows[0].Source != "ledger" || ahead.Planned[0].State != "done" {
		t.Fatalf("entered ahead: %+v", ahead.Flows)
	}
	flows := cashFlowFrom(result, "planned")
	if len(flows) != 2 || flows[0].Date != "2026-04-21" || flows[0].Due != "2026-04-10" || flows[1].Amount != 500_000 {
		t.Fatalf("flows: %+v", flows)
	}
}

func TestCashFlowSpendsByBudgetAndAverage(t *testing.T) {
	txns := []Transaction{}
	start, _ := time.Parse(time.DateOnly, "2026-01-11")
	for at := range 90 {
		day := start.AddDate(0, 0, at).Format(time.DateOnly)
		txns = append(txns, cashFlowTxn(day, "Canteen", "Assets:Cash", "Expenses:Food", 5_000), cashFlowTxn(day, "Metro", "Assets:Cash", "Expenses:Transport", 1_000),
			cashFlowTxn(day, "Dinner", "Liabilities:Card", "Expenses:Food", 5_000))
	}
	txns = append(txns, cashFlowTxn("2026-03-01", "Laptop", "Assets:Cash", "Expenses:Digital", 1_000_000))
	if plain := cashFlowOn("2026-04-10", txns, nil, nil).Daily; plain.Days[0] != 6_000 || plain.Days[89] != 6_000 || len(plain.Parts) != 1 {
		t.Fatalf("average: %+v", plain)
	}
	// 10 days in, 100,000 used of 220,000; half of it is paid in cash.
	budget := budgetEntry("2026-01-01", "budgets.bean", "Expenses:Food", "monthly", "2200 CNY")
	daily := cashFlowOn("2026-04-10", txns, nil, nil, budget).Daily
	if len(daily.Parts) != 2 || daily.Parts[0].Budget != "Expenses:Food" || daily.Parts[0].Until != "2026-04-30" || daily.Parts[1].Amount != 1_000 {
		t.Fatalf("parts: %+v", daily.Parts)
	}
	if amount := daily.Parts[0].Amount; amount < 2_900 || amount > 3_100 || daily.Days[19] != amount+1_000 || daily.Days[20] != 6_000 {
		t.Fatalf("budget: %+v", daily)
	}
	// Used up: people go on eating.
	budget.CustomValues[2] = "500 CNY"
	if over := cashFlowOn("2026-04-10", txns, nil, nil, budget).Daily; over.Days[0] != 6_000 {
		t.Fatalf("over: %+v", over)
	}
}

func TestCashFlowCoversWholeMonths(t *testing.T) {
	txns := []Transaction{
		cashFlowTxn("2025-06-01", "Opening", "Equity:Opening", "Assets:Cash", 1_000_000),
		cashFlowTxn("2025-12-31", "Employer", "Income:Salary", "Assets:Cash", 1),
		cashFlowTxn("2026-01-10", "Employer", "Income:Salary", "Assets:Cash", 900_000),
		cashFlowTxn("2026-02-01", "Repay", "Assets:Cash", "Liabilities:Card", 40_000),
		cashFlowTxn("2026-02-02", "", "Assets:Cash", "Assets:Funds", 50_000),
		cashFlowTxn("2026-02-03", "Laptop", "Assets:Cash", "Expenses:Digital", 800_000),
	}
	start, _ := time.Parse(time.DateOnly, "2026-01-11")
	for at := range 90 {
		txns = append(txns, cashFlowTxn(start.AddDate(0, 0, at).Format(time.DateOnly), "Canteen", "Assets:Cash", "Expenses:Food", 5_000))
	}
	result := cashFlowOn("2026-04-10", txns, nil, nil)
	// From January 1st to the end of April next year.
	if len(result.Past) != 100 || len(result.Daily.Days) != 385 {
		t.Fatalf("%d days back, %d ahead", len(result.Past), len(result.Daily.Days))
	}
	got := []string{}
	for _, item := range result.Passed {
		got = append(got, item.Date+" "+item.Name)
	}
	want := []string{"2026-01-10 Employer", "2026-02-01 Card", "2026-02-02 基金", "2026-02-03 Laptop"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("passed: %v", got)
	}
}

func TestCashFlowIsServedToTheApp(t *testing.T) {
	snapshot := &LedgerSnapshot{Accounts: cashFlowTestAccounts, Commodities: []string{"CNY"}}
	status, raw, err := localCashFlowResponse(Config{LedgerRoot: t.TempDir()}, snapshot, map[string]string{"date": "2026-04-10", "accounts": "Assets:Funds"})
	var result localCashFlow
	if err != nil || status != 200 || json.Unmarshal(raw, &result) != nil || len(result.Accounts) != 3 || !result.Accounts[slices.IndexFunc(result.Accounts, func(a cashFlowAccount) bool { return a.Account == "Assets:Funds" })].Counted {
		t.Fatalf("status %d, %v: %s", status, err, raw)
	}
	for _, query := range []map[string]string{{}, {"date": "x"}, {"date": "2026-04-10", "month": "2026-04"}} {
		if status, _, err := localCashFlowResponse(Config{}, snapshot, query); err == nil || status != 400 {
			t.Fatalf("query %v: %d", query, status)
		}
	}
}
