package app

import (
	"encoding/json"
	"reflect"
	"testing"
)

func budgetEntry(date, file string, values ...MetadataValue) BeanEntry {
	return BeanEntry{Kind: "custom", CustomType: "budget", Date: date, File: file, CustomValues: values}
}

func budgetFor(t *testing.T, month, today string, txns []Transaction, entries ...BeanEntry) localBudget {
	t.Helper()
	snapshot := &LedgerSnapshot{Transactions: txns, BeanEntries: entries, Commodities: []string{"CNY"}}
	status, raw, err := localBudgetResponse(Config{}, snapshot, map[string]string{"month": month, "today": today})
	if err != nil || status != 200 {
		t.Fatalf("status %d: %v", status, err)
	}
	var result localBudget
	if err := json.Unmarshal(raw, &result); err != nil {
		t.Fatal(err)
	}
	return result
}

func TestBudgetCountsSpendingTowardTheNearestBudget(t *testing.T) {
	txns := []Transaction{
		expenseTestTxn("2026-03-04", "Cafe", "Expenses:Food:Coffee", 3_000),
		expenseTestTxn("2026-04-02", "Canteen", "Expenses:Food:Lunch", 10_000),
		expenseTestTxn("2026-04-03", "Cafe", "Expenses:Food:Coffee", 2_000),
		expenseTestTxn("2026-04-04", "Metro", "Expenses:Transport:Metro", 500),
		// Shares letters, not a path.
		expenseTestTxn("2026-04-05", "Other", "Expenses:Foodie", 700),
	}
	result := budgetFor(t, "2026-04", "2026-04-10", txns,
		budgetEntry("2026-01-01", "budgets.bean", "Expenses:Food", "monthly", "300.00 CNY"),
		budgetEntry("2026-01-01", "budgets.bean", "Expenses:Food:Coffee", "monthly", "50 CNY"))
	if len(result.Budgets) != 2 || result.Currency != "CNY" || result.FirstMonth != "2026-03" {
		t.Fatalf("result: %+v", result)
	}
	food, coffee := result.Budgets[0], result.Budgets[1]
	if food.Amount != 30_000 || food.Number != "300.00" || !food.Valued ||
		!reflect.DeepEqual(food.Spending, []int{0, 0, 0, 0, 0, 10_000}) {
		t.Fatalf("food: %+v", food)
	}
	if !reflect.DeepEqual(coffee.Spending, []int{0, 0, 0, 0, 3_000, 2_000}) {
		t.Fatalf("coffee: %+v", coffee)
	}
	if !reflect.DeepEqual(result.Unbudgeted, []localBudgetSpending{
		{Account: "Expenses:Foodie", Spending: []int{0, 0, 0, 0, 0, 700}},
		{Account: "Expenses:Transport", Spending: []int{0, 0, 0, 0, 0, 500}},
	}) {
		t.Fatalf("unbudgeted: %+v", result.Unbudgeted)
	}
	for _, account := range result.Accounts {
		if account.Account == "Expenses:Food" && account.Spending[5] != 12_000 {
			t.Fatalf("a category includes its subcategories: %+v", account)
		}
	}
}

func TestBudgetTakesTheDirectiveInForceInTheMonth(t *testing.T) {
	entries := []BeanEntry{
		budgetEntry("2026-01-01", "a.bean", "Expenses:Food", "monthly", "100 CNY"),
		budgetEntry("2026-03-15", "b.bean", "Expenses:Food", "monthly", "200 CNY"),
		budgetEntry("2026-05-01", "b.bean", "Expenses:Food", "monthly", "0 CNY"),
		budgetEntry("2026-01-01", "a.bean", "Expenses:Home", "weekly", "100 CNY"),
		budgetEntry("2026-01-01", "a.bean", "x"),
	}
	for month, want := range map[string]int{"2025-12": -1, "2026-02": 10_000, "2026-03": 20_000, "2026-04": 20_000, "2026-05": -1} {
		result := budgetFor(t, month, "2026-04-10", nil, entries...)
		got := -1
		if len(result.Budgets) == 1 {
			got = result.Budgets[0].Amount
		}
		if got != want {
			t.Errorf("%s: %d, want %d", month, got, want)
		}
		if result.Ignored != 2 || !reflect.DeepEqual(result.Sources, []string{"a.bean", "b.bean"}) {
			t.Errorf("%s: ignored %d, sources %v", month, result.Ignored, result.Sources)
		}
	}
}

func TestBudgetProjectsOnlyBudgetedSpendingOfTheMonthInProgress(t *testing.T) {
	txns := steadyForecastLedger(10, true)
	food := budgetEntry("2026-01-01", "a.bean", "Expenses:Food", "monthly", "3000 CNY")
	result := budgetFor(t, "2026-04", "2026-04-10", txns, food)
	// 100 a day for 30 days; the rent has no budget.
	if result.Projected == nil || *result.Projected != 300_000 {
		t.Fatalf("projected: %v", result.Projected)
	}
	if result := budgetFor(t, "2026-03", "2026-04-10", txns, food); result.Projected != nil {
		t.Fatalf("an ended month was projected: %d", *result.Projected)
	}
	if result := budgetFor(t, "2026-04", "2026-04-10", txns); result.Projected != nil {
		t.Fatal("projected without a budget")
	}
}

func TestBudgetWithoutAPriceIsNotValued(t *testing.T) {
	result := budgetFor(t, "2026-04", "2026-04-10", nil, budgetEntry("2026-01-01", "a.bean", "Expenses:Food", "monthly", "100 USD"))
	if len(result.Budgets) != 1 || result.Budgets[0].Valued || result.Budgets[0].NativeCurrency != "USD" {
		t.Fatalf("budgets: %+v", result.Budgets)
	}
}

func TestLocalBudgetRoute(t *testing.T) {
	input := localTestRequest(t)
	input.Path = "/api/ledger/budget"
	input.Query = map[string]string{"month": "2026-05", "today": "2026-05-31", "valuationCurrency": "CNY"}
	localTestDispatch(t, input)
	staged := input
	staged.Staging = true
	for _, query := range []map[string]string{{"month": "2026-5", "today": "2026-05-31"}, {"month": "2026-05"}, {"month": "2026-05", "today": "2026-05-31", "x": "1"}} {
		bad := input
		bad.Query = query
		if status, _, err := DispatchLocalRequest(bad); status != 400 || err == nil {
			t.Fatalf("accepted %v: %d", query, status)
		}
	}
	if status, _, err := DispatchLocalRequest(staged); status != 400 || err == nil {
		t.Fatalf("accepted staging: %d", status)
	}
}
