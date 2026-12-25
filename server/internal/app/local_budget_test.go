package app

import (
	"encoding/json"
	"reflect"
	"testing"
	"time"
)

func budgetEntry(date, file string, values ...MetadataValue) BeanEntry {
	return BeanEntry{Kind: "custom", CustomType: "budget", Date: date, File: file, CustomValues: values}
}

func planEntry(date, name, period, amount string, metadata map[string]MetadataValue) BeanEntry {
	return BeanEntry{Kind: "custom", CustomType: "budget-plan", Date: date, File: "budgets.bean", Metadata: metadata,
		CustomValues: []MetadataValue{name, period, amount}}
}

func adjustEntry(date, key, amount string) BeanEntry {
	return BeanEntry{Kind: "custom", CustomType: "budget-adjust", Date: date, File: "budgets.bean", CustomValues: []MetadataValue{key, amount}}
}

func budgetOn(t *testing.T, date string, txns []Transaction, entries ...BeanEntry) localBudget {
	t.Helper()
	snapshot := &LedgerSnapshot{Transactions: txns, BeanEntries: entries, Commodities: []string{"CNY"}}
	status, raw, err := localBudgetResponse(Config{}, snapshot, map[string]string{"date": date})
	if err != nil || status != 200 {
		t.Fatalf("status %d: %v", status, err)
	}
	var result localBudget
	if err := json.Unmarshal(raw, &result); err != nil {
		t.Fatal(err)
	}
	return result
}

func onlyBudget(t *testing.T, result localBudget) localBudgetLine {
	t.Helper()
	if len(result.Budgets) != 1 {
		t.Fatalf("budgets: %+v", result.Budgets)
	}
	return result.Budgets[0]
}

func TestEveryBudgetCountsByItself(t *testing.T) {
	txns := []Transaction{
		expenseTestTxn("2026-03-04", "Cafe", "Expenses:Food:Coffee", 3_000),
		expenseTestTxn("2026-04-02", "Canteen", "Expenses:Food:Lunch", 10_000),
		expenseTestTxn("2026-04-03", "Cafe", "Expenses:Food:Coffee", 2_000),
		expenseTestTxn("2026-04-04", "Metro", "Expenses:Transport:Metro", 500),
		// Shares letters, not a path.
		expenseTestTxn("2026-04-05", "Other", "Expenses:Foodie", 700),
	}
	result := budgetOn(t, "2026-04-10", txns,
		budgetEntry("2026-01-01", "budgets.bean", "Expenses:Food", "monthly", "300.00 CNY"),
		budgetEntry("2026-01-01", "budgets.bean", "Expenses:Food:Coffee", "monthly", "50 CNY"))
	if len(result.Budgets) != 2 || result.Currency != "CNY" || result.FirstMonth != "2026-03" {
		t.Fatalf("result: %+v", result)
	}
	food, coffee := result.Budgets[0], result.Budgets[1]
	if food.Limit != 30_000 || food.Number != "300.00" || food.Used != 12_000 || food.Count != 2 || food.Start != "2026-04-01" || food.End != "2026-04-30" {
		t.Fatalf("food: %+v", food)
	}
	if !reflect.DeepEqual(food.Parts, []localBudgetPart{{"Expenses:Food:Lunch", 10_000}, {"Expenses:Food:Coffee", 2_000}}) {
		t.Fatalf("parts: %+v", food.Parts)
	}
	if coffee.Used != 2_000 || len(coffee.Periods) != localBudgetPeriods || coffee.Periods[4].Used != 3_000 {
		t.Fatalf("coffee: %+v", coffee)
	}
	if !reflect.DeepEqual(result.Unbudgeted, []localBudgetPart{{"Expenses:Foodie", 700}, {"Expenses:Transport", 500}}) {
		t.Fatalf("unbudgeted: %+v", result.Unbudgeted)
	}
	for _, account := range result.Accounts {
		if account.Account == "Expenses:Food" && account.Spending[5] != 12_000 {
			t.Fatalf("a category includes its subcategories: %+v", account)
		}
	}
}

func TestBudgetTakesTheDirectiveInForce(t *testing.T) {
	entries := []BeanEntry{
		budgetEntry("2026-01-01", "a.bean", "Expenses:Food", "monthly", "100 CNY"),
		budgetEntry("2026-03-15", "b.bean", "Expenses:Food", "monthly", "200 CNY"),
		budgetEntry("2026-05-01", "b.bean", "Expenses:Food", "monthly", "0 CNY"),
		budgetEntry("2026-01-01", "a.bean", "Expenses:Home", "daily", "100 CNY"),
		budgetEntry("2026-01-01", "a.bean", "x"),
		planEntry("2026-01-01", "Trip", "once", "100 CNY", nil),
	}
	for date, want := range map[string]int{"2025-12-31": -1, "2026-02-01": 10_000, "2026-03-01": 20_000, "2026-04-30": 20_000, "2026-05-01": -1} {
		result := budgetOn(t, date, nil, entries...)
		got := -1
		if len(result.Budgets) == 1 {
			got = result.Budgets[0].Limit
		}
		if got != want {
			t.Errorf("%s: %d, want %d", date, got, want)
		}
		if result.Ignored != 3 || !reflect.DeepEqual(result.Sources, []string{"a.bean", "b.bean", "budgets.bean"}) {
			t.Errorf("%s: ignored %d, sources %v", date, result.Ignored, result.Sources)
		}
	}
}

func TestBudgetPeriods(t *testing.T) {
	day := time.Date(2026, 12, 27, 0, 0, 0, 0, time.UTC) // a Sunday
	for period, want := range map[string][2]string{
		"weekly": {"2026-12-21", "2026-12-27"}, "monthly": {"2026-12-01", "2026-12-31"},
		"quarterly": {"2026-10-01", "2026-12-31"}, "yearly": {"2026-01-01", "2026-12-31"},
	} {
		start, end := LocalBudgetPeriod(period, day)
		if got := [2]string{start.Format(time.DateOnly), end.Format(time.DateOnly)}; got != want {
			t.Errorf("%s: %v", period, got)
		}
	}
}

func TestBudgetRollsOverAndAdjusts(t *testing.T) {
	txns := []Transaction{
		expenseTestTxn("2026-01-05", "a", "Expenses:Food", 6_000),
		expenseTestTxn("2026-02-05", "a", "Expenses:Food", 15_000),
		expenseTestTxn("2026-03-05", "a", "Expenses:Food", 1_000),
	}
	budget := func(rollover MetadataValue) BeanEntry {
		entry := budgetEntry("2026-01-01", "a.bean", "Expenses:Food", "monthly", "100 CNY")
		entry.Metadata = map[string]MetadataValue{"rollover": rollover, "name": "吃饭", "alert": "FALSE"}
		return entry
	}
	// January leaves 40; February, with 20 more, has 160 and leaves 10.
	adjust := adjustEntry("2026-02-20", "Expenses:Food", "20 CNY")
	line := onlyBudget(t, budgetOn(t, "2026-03-10", txns, budget("TRUE"), adjust))
	if line.Carried != 1_000 || line.Limit != 11_000 || line.Name != "吃饭" || line.Alert || len(line.Adjustments) != 0 || !line.CarryLeft || !line.CarryOver {
		t.Fatalf("both: %+v", line)
	}
	if got := onlyBudget(t, budgetOn(t, "2026-02-10", txns, budget("TRUE"), adjust)); got.Limit != 16_000 || len(got.Adjustments) != 1 {
		t.Fatalf("february: %+v", got)
	}
	for rollover, want := range map[string]int{"over": 5_000, "left": 10_000, "FALSE": 10_000} {
		// Without the extra 20, only February's own 100 (140 with January's).
		if got := onlyBudget(t, budgetOn(t, "2026-03-10", txns, budget(rollover))).Limit; got != want {
			t.Errorf("%s: %d, want %d", rollover, got, want)
		}
	}
	// Rolling over begins with the month that turns it on.
	later := budgetEntry("2026-02-01", "a.bean", "Expenses:Food", "monthly", "200 CNY")
	later.Metadata = map[string]MetadataValue{"rollover": "TRUE"}
	line = onlyBudget(t, budgetOn(t, "2026-03-10", txns, budgetEntry("2026-01-01", "a.bean", "Expenses:Food", "monthly", "100 CNY"), later))
	if line.Carried != 5_000 || line.Limit != 25_000 || *line.Periods[4].Limit != 20_000 || line.Periods[2].Limit != nil {
		t.Fatalf("later: %+v", line)
	}
}

func TestBudgetPlanMatchesTagsAccountsAndDays(t *testing.T) {
	tagged := expenseTestTxn("2026-04-03", "Hotel", "Expenses:Hotel", 8_000)
	tagged.Tags = []string{"trip"}
	card := expenseTestTxn("2026-04-04", "Cafe", "Expenses:Food", 700)
	card.Postings[1].Account = "Liabilities:Card:Gold"
	txns := []Transaction{tagged, card, expenseTestTxn("2026-04-05", "Metro", "Expenses:Transport", 500)}
	entries := []BeanEntry{
		planEntry("2026-04-01", "Trip", "once", "100 CNY", map[string]MetadataValue{"until": "2026-04-03", "tags": "#trip"}),
		planEntry("2026-04-01", "Card", "weekly", "50 CNY", map[string]MetadataValue{"paid-from": "Liabilities:Card"}),
		planEntry("2026-04-01", "Out", "yearly", "50 CNY", map[string]MetadataValue{"accounts": "Expenses:Food Expenses:Transport"}),
	}
	result := budgetOn(t, "2026-04-04", txns, entries...)
	used := map[string]int{}
	for _, line := range result.Budgets {
		used[line.Key+" "+line.State] = line.Used
	}
	if !reflect.DeepEqual(used, map[string]int{"Trip ended": 8_000, "Card current": 700, "Out current": 1_200}) {
		t.Fatalf("used: %v", used)
	}
	if len(result.Unbudgeted) != 0 {
		t.Fatalf("unbudgeted: %+v", result.Unbudgeted)
	}
	if line := budgetOn(t, "2026-03-31", txns, entries[0]); onlyBudget(t, line).State != "upcoming" {
		t.Fatalf("trip: %+v", line.Budgets)
	}
}

func TestBudgetCountsWhatHasNoPrice(t *testing.T) {
	txns := []Transaction{expenseTestTxn("2026-04-03", "a", "Expenses:Food", 700)}
	line := onlyBudget(t, budgetOn(t, "2026-04-10", txns, budgetEntry("2026-01-01", "a.bean", "Expenses:Food", "monthly", "100 USD")))
	if line.Currency != "USD" || line.Unpriced != 1 || line.Used != 0 || line.Count != 0 {
		t.Fatalf("line: %+v", line)
	}
}

func TestLocalBudgetRoute(t *testing.T) {
	input := localTestRequest(t)
	input.Path = "/api/ledger/budget"
	input.Query = map[string]string{"date": "2026-05-31", "valuationCurrency": "CNY"}
	localTestDispatch(t, input)
	staged := input
	staged.Staging = true
	for _, query := range []map[string]string{{"date": "2026-5"}, {}, {"date": "2026-05-31", "x": "1"}} {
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
