package app

import (
	"fmt"
	"math"
	"os"
	"strings"
	"testing"
	"time"
)

// TestExpenseForecastBacktest replays a real ledger to measure the monthly
// expense forecast. For each ended month it rewinds the ledger to a few days
// into that month, forecasts, and compares with what the month really cost.
// It never runs in CI and reads no ledger in this repository:
//
//	FORECAST_BACKTEST_LEDGER=~/my-ledger go test ./internal/app -run TestExpenseForecastBacktest -v
//
// FORECAST_BACKTEST_FROM=2026-04 starts the replay at that month (default:
// the first month with a forecast); FORECAST_BACKTEST_MONTHS=1 also prints
// each month's forecasts.
func TestExpenseForecastBacktest(t *testing.T) {
	root := os.Getenv("FORECAST_BACKTEST_LEDGER")
	if root == "" {
		t.Skip("set FORECAST_BACKTEST_LEDGER to a ledger directory")
	}
	if os.Getenv("AUTH_SECRET") == "" {
		t.Setenv("AUTH_SECRET", "test-auth-secret-with-enough-entropy")
	}
	snapshot, err := NewLedgerCache(Config{LedgerRoot: root, LedgerStorage: "filesystem"}).Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	priceIndex := snapshotPriceIndex(snapshot)
	result := backtestExpenseForecast(snapshot.Transactions, snapshot.BeanEntries, priceIndex, os.Getenv("FORECAST_BACKTEST_FROM"), time.Now())
	if os.Getenv("FORECAST_BACKTEST_MONTHS") != "" {
		for _, line := range result.months {
			t.Log(line)
		}
	}
	for _, line := range result.summary() {
		t.Log(line)
	}
}

var expenseForecastBacktestDays = []int{3, 5, 10, 15, 20, 25}

type expenseForecastBacktest struct {
	months []string
	// Relative errors, (forecast − actual) ÷ actual, by day of month.
	linear, forecast map[int][]float64
}

func backtestExpenseForecast(txns []Transaction, entries []BeanEntry, priceIndex PriceIndex, from string, now time.Time) expenseForecastBacktest {
	result := expenseForecastBacktest{linear: map[int][]float64{}, forecast: map[int][]float64{}}
	if len(txns) == 0 {
		return result
	}
	first := txns[0].Date
	for _, txn := range txns {
		if txn.Date < first {
			first = txn.Date
		}
	}
	start, err := time.Parse("2006-01", first[:7])
	if err != nil {
		return result
	}
	thisMonth := time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, time.UTC)
	for month := start; month.Before(thisMonth); month = month.AddDate(0, 1, 0) {
		label := month.Format("2006-01")
		if label < from {
			continue
		}
		end := month.AddDate(0, 1, 0).Format("2006-01-02")
		full := MonthlyExpenseTrend(txns, priceIndex, end, end, "CNY")
		if len(full) == 0 || full[len(full)-1].Expense <= 0 {
			continue
		}
		actual := float64(full[len(full)-1].Expense)
		line := fmt.Sprintf("%s actual %8.0f |", label, actual/100)
		for _, day := range expenseForecastBacktestDays {
			today := fmt.Sprintf("%s-%02d", label, day)
			known := make([]Transaction, 0, len(txns))
			for _, txn := range txns {
				if txn.Date <= today {
					known = append(known, txn)
				}
			}
			trend := MonthlyExpenseTrend(known, priceIndex, end, today, "CNY")
			forecast := BuildMonthlyExpenseForecast(known, entries, priceIndex, trend, today, "CNY")
			if forecast == nil {
				line += "        -"
				continue
			}
			linear := float64(forecast.Spent) * float64(forecast.Days) / float64(forecast.Day)
			result.linear[day] = append(result.linear[day], (linear-actual)/actual)
			result.forecast[day] = append(result.forecast[day], (float64(forecast.Projected)-actual)/actual)
			line += fmt.Sprintf(" %8.0f", float64(forecast.Projected)/100)
		}
		result.months = append(result.months, line)
	}
	return result
}

func (b expenseForecastBacktest) summary() []string {
	lines := []string{fmt.Sprintf("%d months; mean |error| and mean bias against the month's real expense", len(b.forecast[expenseForecastBacktestDays[0]]))}
	header := "            "
	for _, day := range expenseForecastBacktestDays {
		header += fmt.Sprintf("  day %-2d        ", day)
	}
	lines = append(lines, header)
	for _, row := range []struct {
		name   string
		errors map[int][]float64
	}{{"straight", b.linear}, {"forecast", b.forecast}} {
		var line strings.Builder
		fmt.Fprintf(&line, "%-10s", row.name)
		for _, day := range expenseForecastBacktestDays {
			absolute, bias := 0.0, 0.0
			for _, e := range row.errors[day] {
				absolute += math.Abs(e)
				bias += e
			}
			n := float64(max(1, len(row.errors[day])))
			fmt.Fprintf(&line, "  %5.1f%% %+6.1f%%", 100*absolute/n, 100*bias/n)
		}
		lines = append(lines, line.String())
	}
	return lines
}
