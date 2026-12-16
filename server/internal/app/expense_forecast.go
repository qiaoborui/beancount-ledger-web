package app

import (
	"fmt"
	"math"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"
)

// MonthlyExpenseForecast estimates where the month in progress will end.
//
// A straight-line pace (spent so far ÷ days gone × days in month) multiplies
// whatever happened early in the month: rent paid on the 3rd reads as a
// month three times too expensive, and a one-off purchase is extrapolated as
// if it would recur every few days. The forecast instead splits spending:
//
//   - one-off: a single transaction large against the ledger's own months is
//     counted once and never extrapolated;
//   - recurring: a payee paid in at least two of the last three months at a
//     steady amount is expected once more if it has not been paid yet;
//   - planned: `custom "planned-expense"` directives the user knows about but
//     has not recorded, until a matching transaction is recorded;
//   - daily: everything else, run forward at a rate that blends this month's
//     pace with the recent months' median, trusting this month more as it
//     goes on.
//
// Projected = Spent + RecurringRemaining + planned + DailyRate × days left.
type MonthlyExpenseForecast struct {
	Month string `json:"month"`
	Day   int    `json:"day"`
	Days  int    `json:"days"`
	// Spent equals the month's expense in MonthlyExpenseTrend.
	Spent     int `json:"spent"`
	Projected int `json:"projected"`
	// Large single transactions this month, counted once, not run forward.
	OneOff      int `json:"oneOff"`
	OneOffCount int `json:"oneOffCount"`
	// Recurring payments expected later this month.
	RecurringRemaining int `json:"recurringRemaining"`
	// Planned expenses with no matching transaction yet.
	Planned []PlannedExpense `json:"planned"`
	// Expected daily spend for the days left.
	DailyRate int `json:"dailyRate"`
}

// PlannedExpense is a `custom "planned-expense"` directive:
//
//	2026-12-20 custom "planned-expense" "迪士尼门票" 1200.00 CNY
//	2026-12-20 custom "planned-expense" "迪士尼门票" 1200.00 CNY "Expenses:Fun"
type PlannedExpense struct {
	Date    string `json:"date"`
	Label   string `json:"label"`
	Amount  int    `json:"amount"`
	Account string `json:"account,omitempty"`
}

const (
	plannedExpenseCustomType = "planned-expense"
	forecastHistoryMonths    = 3
	// Fewer ended months than this and there is no baseline to blend with.
	forecastMinimumHistoryMonths = 2
	// A transaction at least this share of a typical month is one-off.
	forecastOneOffShare = 0.05
	// A recurring payment smaller than this share of a typical month is noise.
	forecastRecurringMinimumShare = 0.01
	// Monthly totals of one recurring payee stay within this spread.
	forecastRecurringTolerance = 0.25
	// A recorded transaction matches a planned expense within this spread.
	forecastPlannedTolerance = 0.10
)

type forecastTxn struct {
	day     int
	account string
	key     string
	text    string
	amount  int
	planned bool
}

// BuildMonthlyExpenseForecast returns nil unless today falls inside the
// trend's last month and the ledger has enough ended months to learn from.
func BuildMonthlyExpenseForecast(txns []Transaction, entries []BeanEntry, priceIndex PriceIndex, trend []MonthlyExpensePoint, today, valuationCurrency string) *MonthlyExpenseForecast {
	if len(trend) == 0 {
		return nil
	}
	todayDate, err := time.Parse("2006-01-02", today)
	if err != nil {
		return nil
	}
	month := todayDate.Format("2006-01")
	last := trend[len(trend)-1]
	if last.Month != month {
		return nil
	}
	history := []string{}
	for i := len(trend) - 2; i >= 0 && len(history) < forecastHistoryMonths; i-- {
		history = append(history, trend[i].Month)
	}
	if len(history) < forecastMinimumHistoryMonths {
		return nil
	}
	valuationCurrency = normalizeValuationCurrency(valuationCurrency)
	byMonth := forecastTransactionsByMonth(txns, priceIndex, valuationCurrency, append([]string{month}, history...))

	totals := make([]int, len(history))
	for i, m := range history {
		for _, txn := range byMonth[m] {
			totals[i] += txn.amount
		}
	}
	typical := medianInt(totals)
	if typical <= 0 {
		return nil
	}
	oneOffMinimum := int(math.Round(float64(typical) * forecastOneOffShare))
	recurring := forecastRecurring(byMonth, history, int(math.Round(float64(typical)*forecastRecurringMinimumShare)))

	current := byMonth[month]
	planned := matchPlannedExpenses(plannedExpenses(entries, month, priceIndex, valuationCurrency), current)

	day := todayDate.Day()
	days := daysInMonth(todayDate.Year(), int(todayDate.Month()))
	forecast := &MonthlyExpenseForecast{Month: month, Day: day, Days: days, Spent: last.Expense, Planned: planned}

	// A refund is already netted in Spent; run forward it would read as a
	// month of spending less, so it counts once like a one-off.
	isDaily := func(txn forecastTxn) bool {
		_, steady := recurring[txn.key]
		return !steady && !txn.planned && txn.amount > 0 && txn.amount < oneOffMinimum
	}
	dailySoFar := 0
	for _, txn := range current {
		_, steady := recurring[txn.key]
		switch {
		case isDaily(txn):
			if txn.day <= day {
				dailySoFar += txn.amount
			}
		case !steady && txn.amount > 0:
			forecast.OneOff += txn.amount
			forecast.OneOffCount++
		}
	}
	forecast.RecurringRemaining = forecastRecurringRemaining(recurring, byMonth, history, current)

	historyRates := make([]float64, len(history))
	for i, m := range history {
		daily := 0
		for _, txn := range byMonth[m] {
			if isDaily(txn) {
				daily += txn.amount
			}
		}
		monthDate, _ := time.Parse("2006-01", m)
		historyRates[i] = float64(daily) / float64(daysInMonth(monthDate.Year(), int(monthDate.Month())))
	}
	weight := float64(day) / float64(days)
	rate := weight*float64(dailySoFar)/float64(day) + (1-weight)*medianFloat(historyRates)
	forecast.DailyRate = max(0, int(math.Round(rate)))

	forecast.Projected = forecast.Spent + forecast.RecurringRemaining + forecast.DailyRate*(days-day)
	for _, item := range planned {
		forecast.Projected += item.Amount
	}
	return forecast
}

// forecastTransactionsByMonth values each transaction's expense postings once
// (like MonthlyExpenseTrend) and names it by its largest expense account and
// its payee, so splits of one purchase stay one purchase.
func forecastTransactionsByMonth(txns []Transaction, priceIndex PriceIndex, valuationCurrency string, months []string) map[string][]forecastTxn {
	wanted := make(map[string]bool, len(months))
	for _, m := range months {
		wanted[m] = true
	}
	out := make(map[string][]forecastTxn, len(months))
	for _, txn := range txns {
		if len(txn.Date) < 10 || !wanted[txn.Date[:7]] {
			continue
		}
		total, largest, account := 0, 0, ""
		for _, posting := range txn.Postings {
			if !strings.HasPrefix(posting.Account, "Expenses:") {
				continue
			}
			value := postingValuationWithPriceIndex(posting, priceIndex, "", valuationCurrency)
			total += value
			if account == "" || abs(value) > largest {
				largest, account = abs(value), posting.Account
			}
		}
		if account == "" || total == 0 {
			continue
		}
		day, err := strconv.Atoi(txn.Date[8:10])
		if err != nil {
			continue
		}
		counterparty := strings.TrimSpace(txn.Payee)
		if counterparty == "" {
			counterparty = strings.TrimSpace(txn.Narration)
		}
		out[txn.Date[:7]] = append(out[txn.Date[:7]], forecastTxn{
			day:     day,
			account: account,
			key:     account + "\x00" + counterparty,
			text:    txn.Payee + " " + txn.Narration,
			amount:  total,
		})
	}
	return out
}

type forecastRecurringPayment struct {
	account  string
	expected int
}

// forecastRecurring finds payees paid once or twice a month, in at least two
// of the history months, at a steady monthly amount.
func forecastRecurring(byMonth map[string][]forecastTxn, history []string, minimum int) map[string]forecastRecurringPayment {
	type monthly struct {
		count, total int
	}
	seen := map[string][]monthly{}
	accounts := map[string]string{}
	for i, m := range history {
		for _, txn := range byMonth[m] {
			if seen[txn.key] == nil {
				seen[txn.key] = make([]monthly, len(history))
				accounts[txn.key] = txn.account
			}
			seen[txn.key][i].count++
			seen[txn.key][i].total += txn.amount
		}
	}
	out := map[string]forecastRecurringPayment{}
	for key, months := range seen {
		hits := []int{}
		for _, m := range months {
			if m.count >= 1 && m.count <= 2 && m.total > 0 {
				hits = append(hits, m.total)
			}
		}
		if len(hits) < 2 {
			continue
		}
		low, high := slices.Min(hits), slices.Max(hits)
		if low < minimum || float64(high-low) > forecastRecurringTolerance*float64(high) {
			continue
		}
		out[key] = forecastRecurringPayment{account: accounts[key], expected: medianInt(hits)}
	}
	return out
}

// forecastRecurringRemaining expects each recurring account's usual monthly
// total less what it has received this month. Payments are matched by
// account, not payee, so a landlord renamed in the bank feed still counts as
// rent paid. The usual total is the median of what the account's recurring
// payees came to in each history month, not the sum of the payees: a renamed
// landlord is two recurring payees but one rent.
func forecastRecurringRemaining(recurring map[string]forecastRecurringPayment, byMonth map[string][]forecastTxn, history []string, current []forecastTxn) int {
	smallest := map[string]int{}
	for _, payment := range recurring {
		if low, ok := smallest[payment.account]; !ok || payment.expected < low {
			smallest[payment.account] = payment.expected
		}
	}
	monthly := map[string][]int{}
	for _, m := range history {
		totals := map[string]int{}
		for _, txn := range byMonth[m] {
			if payment, ok := recurring[txn.key]; ok {
				totals[payment.account] += txn.amount
			}
		}
		for account, total := range totals {
			if total > 0 {
				monthly[account] = append(monthly[account], total)
			}
		}
	}
	expected := map[string]int{}
	for account, totals := range monthly {
		if len(totals) >= 2 {
			expected[account] = medianInt(totals)
		}
	}
	remaining := 0
	for account, want := range expected {
		paid := 0
		for _, txn := range current {
			if txn.account != account {
				continue
			}
			if _, steady := recurring[txn.key]; steady || 2*txn.amount >= smallest[account] {
				paid += txn.amount
			}
		}
		if paid < want {
			remaining += want - paid
		}
	}
	return remaining
}

// plannedExpenses reads the month's `custom "planned-expense"` directives.
func plannedExpenses(entries []BeanEntry, month string, priceIndex PriceIndex, valuationCurrency string) []PlannedExpense {
	out := []PlannedExpense{}
	for _, entry := range entries {
		if entry.Kind != "custom" || entry.CustomType != plannedExpenseCustomType || len(entry.CustomValues) < 2 || !strings.HasPrefix(entry.Date, month) {
			continue
		}
		label := strings.TrimSpace(fmt.Sprint(entry.CustomValues[0]))
		parts := strings.Fields(fmt.Sprint(entry.CustomValues[1]))
		if label == "" || len(parts) != 2 {
			continue
		}
		amount, ok := priceIndex.Valuation(cents(parts[0]), parts[1], valuationCurrency, entry.Date)
		if !ok || amount <= 0 {
			continue
		}
		item := PlannedExpense{Date: entry.Date, Label: label, Amount: amount}
		if len(entry.CustomValues) > 2 {
			if account := strings.TrimSpace(fmt.Sprint(entry.CustomValues[2])); strings.HasPrefix(account, "Expenses:") {
				item.Account = account
			}
		}
		out = append(out, item)
	}
	slices.SortStableFunc(out, func(a, b PlannedExpense) int { return strings.Compare(a.Date, b.Date) })
	return out
}

// matchPlannedExpenses drops each planned expense that a recorded transaction
// now covers, and marks that transaction planned so it is not run forward.
// A match is a close amount plus either the planned account or a shared word.
func matchPlannedExpenses(planned []PlannedExpense, current []forecastTxn) []PlannedExpense {
	open := []PlannedExpense{}
	for _, item := range planned {
		matched := false
		for i := range current {
			txn := &current[i]
			if txn.planned || math.Abs(float64(txn.amount-item.Amount)) > forecastPlannedTolerance*float64(item.Amount) {
				continue
			}
			sameAccount := item.Account != "" && (txn.account == item.Account || strings.HasPrefix(txn.account, item.Account+":"))
			if sameAccount || sharesWord(item.Label, txn.text) {
				txn.planned, matched = true, true
				break
			}
		}
		if !matched {
			open = append(open, item)
		}
	}
	return open
}

// sharesWord reports whether text contains a Latin word of three or more
// letters from label, or two adjacent Han characters from it.
func sharesWord(label, text string) bool {
	text = strings.ToLower(text)
	words := strings.FieldsFunc(strings.ToLower(label), func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsNumber(r)
	})
	for _, word := range words {
		runes := []rune(word)
		han := false
		for _, r := range runes {
			if unicode.Is(unicode.Han, r) {
				han = true
				break
			}
		}
		if !han {
			if len(runes) >= 3 && strings.Contains(text, word) {
				return true
			}
			continue
		}
		for i := 0; i+1 < len(runes); i++ {
			if strings.Contains(text, string(runes[i:i+2])) {
				return true
			}
		}
	}
	return false
}

func medianInt(values []int) int {
	if len(values) == 0 {
		return 0
	}
	sorted := slices.Clone(values)
	slices.Sort(sorted)
	middle := len(sorted) / 2
	if len(sorted)%2 == 1 {
		return sorted[middle]
	}
	return (sorted[middle-1] + sorted[middle]) / 2
}

func medianFloat(values []float64) float64 {
	if len(values) == 0 {
		return 0
	}
	sorted := slices.Clone(values)
	slices.Sort(sorted)
	middle := len(sorted) / 2
	if len(sorted)%2 == 1 {
		return sorted[middle]
	}
	return (sorted[middle-1] + sorted[middle]) / 2
}
