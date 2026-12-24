package app

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"sort"
	"strings"
	"time"
)

// Native GET /api/ledger/budget: one month's budgets with what was spent
// under each. A budget is Fava's directive, in any file of the ledger:
//
//	2026-12-01 custom "budget" Expenses:Food "monthly" 2400.00 CNY
//
// It holds from its date's month on, until a later one for the same account;
// an amount of 0 ends it. A posting counts toward the nearest budgeted
// account above it, once, so the lines add up to the total.

const localBudgetMonths = 6

type localBudget struct {
	Month    string `json:"month"`
	Currency string `json:"currency"`
	// Months are the localBudgetMonths months ending with Month; every
	// Spending below lists them in this order.
	Months []string `json:"months"`
	// FirstMonth is the ledger's first month with a transaction, or empty.
	FirstMonth string            `json:"firstMonth"`
	Budgets    []localBudgetLine `json:"budgets"`
	// Unbudgeted is what no budget covers, by first-level category.
	Unbudgeted []localBudgetSpending `json:"unbudgeted"`
	// Accounts is every category with spending, its subcategories included.
	Accounts []localBudgetSpending `json:"accounts"`
	// Projected is the budgeted spending expected at the end of the month in
	// progress; null for other months and for a ledger too new to tell.
	Projected *int `json:"projected"`
	// Sources are the files that hold budget directives.
	Sources []string `json:"sources"`
	// Ignored counts budget directives this page cannot use.
	Ignored int `json:"ignored"`
}

type localBudgetLine struct {
	Account string `json:"account"`
	// Amount is valued in the reply's currency; Number and NativeCurrency are
	// as the directive says. Valued is false without a price between them.
	Amount         int    `json:"amount"`
	Valued         bool   `json:"valued"`
	Number         string `json:"number"`
	NativeCurrency string `json:"nativeCurrency"`
	Spending       []int  `json:"spending"`
}

type localBudgetSpending struct {
	Account  string `json:"account"`
	Spending []int  `json:"spending"`
}

type localBudgetDirective struct {
	account, number, currency string
	date                      string
	amount                    int
}

func localBudgetResponse(cfg Config, snapshot *LedgerSnapshot, query map[string]string) (int, json.RawMessage, error) {
	for key := range query {
		if key != "month" && key != "today" && key != "valuationCurrency" {
			return http.StatusBadRequest, nil, errors.New("unsupported budget query parameter")
		}
	}
	month, err := time.Parse("2006-01", query["month"])
	if err != nil {
		return http.StatusBadRequest, nil, errors.New("invalid budget month")
	}
	today := query["today"]
	if _, err := time.Parse("2006-01-02", today); err != nil {
		return http.StatusBadRequest, nil, errors.New("invalid budget date")
	}
	if snapshot == nil {
		return http.StatusInternalServerError, nil, errors.New("missing budget snapshot")
	}
	currency := ValidValuationCurrency(query["valuationCurrency"], snapshot.Commodities)
	raw, err := json.Marshal(buildLocalBudget(cfg, snapshot, month, today, currency))
	return http.StatusOK, raw, err
}

func buildLocalBudget(cfg Config, snapshot *LedgerSnapshot, month time.Time, today, currency string) localBudget {
	priceIndex := snapshotPriceIndex(snapshot)
	result := localBudget{Month: month.Format("2006-01"), Currency: currency, Budgets: []localBudgetLine{},
		Unbudgeted: []localBudgetSpending{}, Accounts: []localBudgetSpending{}, Sources: []string{}}
	index := map[string]int{}
	for i := range localBudgetMonths {
		name := month.AddDate(0, i-localBudgetMonths+1, 0).Format("2006-01")
		index[name] = i
		result.Months = append(result.Months, name)
	}

	active := localActiveBudgets(cfg, snapshot, &result)
	lines := make(map[string][]int, len(active))
	for account := range active {
		lines[account] = make([]int, localBudgetMonths)
	}
	unbudgeted, accounts := map[string][]int{}, map[string][]int{}
	add := func(totals map[string][]int, account string, at, value int) {
		if totals[account] == nil {
			totals[account] = make([]int, localBudgetMonths)
		}
		totals[account][at] += value
	}
	// The budgeted postings of the last months alone, for the forecast.
	budgeted := []Transaction{}
	for _, txn := range snapshot.Transactions {
		if len(txn.Date) < 7 {
			continue
		}
		name := txn.Date[:7]
		if result.FirstMonth == "" || name < result.FirstMonth {
			result.FirstMonth = name
		}
		at, ok := index[name]
		if !ok {
			continue
		}
		covered := []Posting{}
		for _, posting := range txn.Postings {
			if !strings.HasPrefix(posting.Account, "Expenses:") {
				continue
			}
			value := postingValuationWithPriceIndex(posting, priceIndex, "", currency)
			parts := strings.Split(posting.Account, ":")
			budget := ""
			for depth := 2; depth <= len(parts); depth++ {
				parent := strings.Join(parts[:depth], ":")
				add(accounts, parent, at, value)
				if _, ok := active[parent]; ok {
					budget = parent
				}
			}
			if budget == "" {
				add(unbudgeted, strings.Join(parts[:2], ":"), at, value)
				continue
			}
			lines[budget][at] += value
			covered = append(covered, posting)
		}
		if len(covered) > 0 {
			txn.Postings = covered
			budgeted = append(budgeted, txn)
		}
	}

	for account, directive := range active {
		amount, valued := priceIndex.Valuation(directive.amount, directive.currency, currency, "")
		result.Budgets = append(result.Budgets, localBudgetLine{Account: account, Amount: amount, Valued: valued,
			Number: directive.number, NativeCurrency: directive.currency, Spending: lines[account]})
	}
	sort.Slice(result.Budgets, func(i, j int) bool { return result.Budgets[i].Account < result.Budgets[j].Account })
	result.Accounts = sortedBudgetSpending(accounts)
	for _, item := range sortedBudgetSpending(unbudgeted) {
		if item.Spending[localBudgetMonths-1] != 0 {
			result.Unbudgeted = append(result.Unbudgeted, item)
		}
	}
	if len(active) > 0 && strings.HasPrefix(today, result.Month) {
		result.Projected = localBudgetProjection(snapshot, budgeted, active, result, priceIndex, today)
	}
	return result
}

// localActiveBudgets reads every budget directive and keeps the ones in force
// in the reply's month.
func localActiveBudgets(cfg Config, snapshot *LedgerSnapshot, result *localBudget) map[string]localBudgetDirective {
	active := map[string]localBudgetDirective{}
	for _, entry := range snapshot.BeanEntries {
		if entry.Kind != "custom" || entry.CustomType != "budget" {
			continue
		}
		if file := ledgerRelativeSourcePath(cfg, entry.File); file != "" && !slices.Contains(result.Sources, file) {
			result.Sources = append(result.Sources, file)
		}
		directive, ok := parseLocalBudget(entry)
		if !ok {
			result.Ignored++
			continue
		}
		// Dated any day of a month, it holds for that whole month.
		if len(entry.Date) < 7 || entry.Date[:7] > result.Month {
			continue
		}
		if current, ok := active[directive.account]; !ok || directive.date >= current.date {
			active[directive.account] = directive
		}
	}
	sort.Strings(result.Sources)
	for account, directive := range active {
		if directive.amount == 0 {
			delete(active, account)
		}
	}
	return active
}

func parseLocalBudget(entry BeanEntry) (localBudgetDirective, bool) {
	if len(entry.CustomValues) != 3 {
		return localBudgetDirective{}, false
	}
	text := func(at int) string { return strings.TrimSpace(fmt.Sprint(entry.CustomValues[at])) }
	parts := strings.Fields(text(2))
	if !strings.HasPrefix(text(0), "Expenses:") || text(1) != "monthly" || len(parts) != 2 {
		return localBudgetDirective{}, false
	}
	amount := cents(parts[0])
	if amount < 0 {
		return localBudgetDirective{}, false
	}
	return localBudgetDirective{account: text(0), number: strings.ReplaceAll(parts[0], ",", ""), currency: parts[1],
		date: entry.Date, amount: amount}, true
}

// localBudgetProjection is the overview's month-end forecast over the
// budgeted postings alone.
func localBudgetProjection(snapshot *LedgerSnapshot, budgeted []Transaction, active map[string]localBudgetDirective,
	result localBudget, priceIndex PriceIndex, today string) *int {
	trend := make([]MonthlyExpensePoint, 0, localBudgetMonths)
	for at, name := range result.Months {
		if result.FirstMonth == "" || name < result.FirstMonth {
			continue
		}
		point := MonthlyExpensePoint{Month: name}
		for _, line := range result.Budgets {
			point.Expense += line.Spending[at]
		}
		trend = append(trend, point)
	}
	// A planned expense counts when its category has a budget.
	planned := []BeanEntry{}
	for _, entry := range snapshot.BeanEntries {
		if entry.Kind != "custom" || entry.CustomType != plannedExpenseCustomType || len(entry.CustomValues) < 3 {
			continue
		}
		account := strings.TrimSpace(fmt.Sprint(entry.CustomValues[2]))
		for budget := range active {
			if account == budget || strings.HasPrefix(account, budget+":") {
				planned = append(planned, entry)
				break
			}
		}
	}
	forecast := BuildMonthlyExpenseForecast(budgeted, planned, priceIndex, trend, today, result.Currency)
	if forecast == nil {
		return nil
	}
	return &forecast.Projected
}

func sortedBudgetSpending(totals map[string][]int) []localBudgetSpending {
	out := make([]localBudgetSpending, 0, len(totals))
	for account, spending := range totals {
		out = append(out, localBudgetSpending{Account: account, Spending: spending})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Account < out[j].Account })
	return out
}
