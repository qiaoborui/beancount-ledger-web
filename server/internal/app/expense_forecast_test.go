package app

import (
	"fmt"
	"strings"
	"testing"
)

func expenseTestTxn(date, payee, account string, amount int) Transaction {
	return Transaction{Date: date, Payee: payee, Postings: []Posting{
		{Account: account, Amount: amount, Currency: "CNY"},
		{Account: "Assets:Cash", Amount: -amount, Currency: "CNY"},
	}}
}

// Three ended months of ¥3,000 rent on the 3rd and ¥100 of food every day,
// then April up to and including throughDay.
func steadyForecastLedger(throughDay int, payRent bool) []Transaction {
	txns := []Transaction{}
	for month, days := range map[int]int{1: 31, 2: 28, 3: 31, 4: throughDay} {
		for day := 1; day <= days; day++ {
			date := fmt.Sprintf("2026-%02d-%02d", month, day)
			txns = append(txns, expenseTestTxn(date, "Canteen", "Expenses:Food", 10_000))
			if day == 3 && (month < 4 || payRent) {
				txns = append(txns, expenseTestTxn(date, "Landlord", "Expenses:Housing:Rent", 300_000))
			}
		}
	}
	return txns
}

func forecastFor(t *testing.T, txns []Transaction, entries []BeanEntry, today string) *MonthlyExpenseForecast {
	t.Helper()
	priceIndex := NewPriceIndex(nil)
	trend := MonthlyExpenseTrend(txns, priceIndex, "2026-05-01", today, "CNY")
	return BuildMonthlyExpenseForecast(txns, entries, priceIndex, trend, today, "CNY")
}

// Straight-line pace on the 10th reads (3,000 + 1,000) ÷ 10 × 30 = ¥12,000.
// Rent already paid is not run forward, so the month ends near ¥6,000.
func TestExpenseForecastDoesNotRunRecurringPaymentsForward(t *testing.T) {
	forecast := forecastFor(t, steadyForecastLedger(10, true), nil, "2026-04-10")
	if forecast == nil {
		t.Fatal("no forecast for the month in progress")
	}
	if forecast.Spent != 400_000 || forecast.RecurringRemaining != 0 || forecast.DailyRate != 10_000 {
		t.Fatalf("forecast = %+v, want spent 4000, nothing recurring left, 100 a day", *forecast)
	}
	if forecast.Projected != 600_000 {
		t.Fatalf("projected = %d, want 600000", forecast.Projected)
	}
	if forecast.Month != "2026-04" || forecast.Day != 10 || forecast.Days != 30 {
		t.Fatalf("progress = %s day %d/%d", forecast.Month, forecast.Day, forecast.Days)
	}
}

func TestExpenseForecastExpectsRecurringPaymentsNotYetMade(t *testing.T) {
	forecast := forecastFor(t, steadyForecastLedger(2, false), nil, "2026-04-02")
	if forecast.RecurringRemaining != 300_000 {
		t.Fatalf("recurring remaining = %d, want the month's rent", forecast.RecurringRemaining)
	}
	if forecast.Projected != 20_000+300_000+28*10_000 {
		t.Fatalf("projected = %d, want spent + rent + 28 days of food", forecast.Projected)
	}
}

// Bank feeds rename payees; a rent-sized payment to the rent account still
// settles the month's rent.
func TestExpenseForecastMatchesRecurringPaymentsByAccount(t *testing.T) {
	txns := append(steadyForecastLedger(10, false), expenseTestTxn("2026-04-04", "New Lettings Co", "Expenses:Housing:Rent", 300_000))
	forecast := forecastFor(t, txns, nil, "2026-04-10")
	if forecast.RecurringRemaining != 0 {
		t.Fatalf("recurring remaining = %d, want rent settled by the renamed payee", forecast.RecurringRemaining)
	}
	if forecast.OneOffCount != 1 || forecast.OneOff != 300_000 {
		t.Fatalf("one-off = %d×%d, want the unfamiliar payee's payment counted once", forecast.OneOffCount, forecast.OneOff)
	}
	if forecast.Projected != 600_000 {
		t.Fatalf("projected = %d, want 600000", forecast.Projected)
	}
}

func TestExpenseForecastCountsLargePurchasesOnce(t *testing.T) {
	txns := append(steadyForecastLedger(10, true), expenseTestTxn("2026-04-05", "Apple Store", "Expenses:Shopping", 800_000))
	forecast := forecastFor(t, txns, nil, "2026-04-10")
	if forecast.OneOff != 800_000 || forecast.OneOffCount != 1 {
		t.Fatalf("one-off = %d×%d, want the laptop once", forecast.OneOffCount, forecast.OneOff)
	}
	if forecast.DailyRate != 10_000 || forecast.Projected != 1_400_000 {
		t.Fatalf("forecast = %+v, want 100 a day and 6000 + 8000", *forecast)
	}
}

// A refund is netted once; run forward it would shave every day left.
func TestExpenseForecastDoesNotRunRefundsForward(t *testing.T) {
	txns := append(steadyForecastLedger(10, true), expenseTestTxn("2026-04-06", "Canteen", "Expenses:Food", -5_000))
	forecast := forecastFor(t, txns, nil, "2026-04-10")
	if forecast.Spent != 395_000 || forecast.DailyRate != 10_000 || forecast.OneOffCount != 0 {
		t.Fatalf("forecast = %+v, want spent 3950 at 100 a day and no one-off", *forecast)
	}
	if forecast.Projected != 395_000+20*10_000 {
		t.Fatalf("projected = %d, want 5950", forecast.Projected)
	}
}

// January's landlord is renamed in February, when January's late rent is
// paid too: two recurring payees, but one rent to expect.
func TestExpenseForecastExpectsARenamedRecurringPaymentOnce(t *testing.T) {
	txns := []Transaction{
		expenseTestTxn("2026-01-03", "Landlord", "Expenses:Housing:Rent", 300_000),
		expenseTestTxn("2026-02-01", "Landlord", "Expenses:Housing:Rent", 300_000),
		expenseTestTxn("2026-02-03", "New Lettings Co", "Expenses:Housing:Rent", 300_000),
		expenseTestTxn("2026-03-03", "New Lettings Co", "Expenses:Housing:Rent", 300_000),
	}
	for month, days := range map[int]int{1: 31, 2: 28, 3: 31, 4: 2} {
		for day := 1; day <= days; day++ {
			txns = append(txns, expenseTestTxn(fmt.Sprintf("2026-%02d-%02d", month, day), "Canteen", "Expenses:Food", 10_000))
		}
	}
	forecast := forecastFor(t, txns, nil, "2026-04-02")
	if forecast.RecurringRemaining != 300_000 {
		t.Fatalf("recurring remaining = %d, want one rent", forecast.RecurringRemaining)
	}
}

func plannedEntries(t *testing.T, text ...string) []BeanEntry {
	t.Helper()
	lines := make([]BeanLine, 0, len(text))
	for i, line := range text {
		lines = append(lines, BeanLine{File: "main.bean", Line: i + 1, Text: line})
	}
	result := ParseBeanLines(lines)
	if len(result.Errors) > 0 {
		t.Fatalf("parse errors: %v", result.Errors)
	}
	return result.Entries
}

func TestExpenseForecastAddsPlannedExpensesUntilRecorded(t *testing.T) {
	entries := plannedEntries(t,
		`2026-04-20 custom "planned-expense" "Disney tickets" 1200.00 CNY`,
		`2026-03-20 custom "planned-expense" "Last month" 50.00 CNY`,
		`2026-04-01 custom "budget" "Expenses:Food" "monthly" 3000.00 CNY`,
	)
	forecast := forecastFor(t, steadyForecastLedger(10, true), entries, "2026-04-10")
	want := []PlannedExpense{{Date: "2026-04-20", Label: "Disney tickets", Amount: 120_000}}
	if fmt.Sprint(forecast.Planned) != fmt.Sprint(want) {
		t.Fatalf("planned = %+v, want %+v", forecast.Planned, want)
	}
	if forecast.Projected != 600_000+120_000 {
		t.Fatalf("projected = %d, want 6000 + the tickets", forecast.Projected)
	}

	recorded := append(steadyForecastLedger(10, true), expenseTestTxn("2026-04-08", "Shanghai Disney Resort", "Expenses:Fun", 119_900))
	forecast = forecastFor(t, recorded, entries, "2026-04-10")
	if len(forecast.Planned) != 0 {
		t.Fatalf("planned = %+v, want the recorded tickets to settle it", forecast.Planned)
	}
	if forecast.OneOffCount != 1 || forecast.Projected != 600_000+119_900 {
		t.Fatalf("forecast = %+v, want the tickets counted once at their recorded price", *forecast)
	}
}

func TestExpenseForecastMatchesPlannedExpensesByAccountOrHanWords(t *testing.T) {
	entries := plannedEntries(t,
		`2026-04-20 custom "planned-expense" "迪士尼门票" 1200.00 CNY`,
		`2026-04-25 custom "planned-expense" "Flights home" 900.00 CNY "Expenses:Travel"`,
	)
	txns := append(steadyForecastLedger(10, true),
		expenseTestTxn("2026-04-06", "上海迪士尼度假区", "Expenses:Fun", 118_000),
		expenseTestTxn("2026-04-07", "CTRIP", "Expenses:Travel:Flight", 92_000),
	)
	forecast := forecastFor(t, txns, entries, "2026-04-10")
	if len(forecast.Planned) != 0 {
		t.Fatalf("planned = %+v, want both settled", forecast.Planned)
	}
}

func TestExpenseForecastNeedsTheMonthInProgressAndTwoEndedMonths(t *testing.T) {
	if forecast := forecastFor(t, steadyForecastLedger(10, true), nil, "2026-05-10"); forecast != nil {
		t.Fatalf("forecast for a month without spending yet = %+v", *forecast)
	}
	priceIndex := NewPriceIndex(nil)
	ended := steadyForecastLedger(10, true)
	trend := MonthlyExpenseTrend(ended, priceIndex, "2026-04-01", "2026-04-10", "CNY")
	if forecast := BuildMonthlyExpenseForecast(ended, nil, priceIndex, trend, "2026-04-10", "CNY"); forecast != nil {
		t.Fatalf("forecast for a period that ended = %+v", *forecast)
	}
	young := []Transaction{}
	for _, txn := range ended {
		if txn.Date >= "2026-03-01" {
			young = append(young, txn)
		}
	}
	if forecast := forecastFor(t, young, nil, "2026-04-10"); forecast != nil {
		t.Fatalf("forecast from one ended month = %+v", *forecast)
	}
}

func TestBootstrapCarriesTheExpenseForecast(t *testing.T) {
	snapshot := &LedgerSnapshot{Transactions: steadyForecastLedger(10, true), BeanEntries: plannedEntries(t,
		`2026-04-20 custom "planned-expense" "Disney tickets" 1200.00 CNY`)}
	result := BuildLedgerBootstrapLite(snapshot, "2026-04-01", "2026-05-01", true, "CNY", "2026-04-10")
	if result.MonthlyExpenseForecast == nil || result.MonthlyExpenseForecast.Projected != 720_000 {
		t.Fatalf("bootstrap forecast = %+v", result.MonthlyExpenseForecast)
	}
	if !strings.HasPrefix(result.MonthlyExpenseTrend[len(result.MonthlyExpenseTrend)-1].Month, "2026-04") {
		t.Fatalf("trend = %v", result.MonthlyExpenseTrend)
	}
}
