package app

import (
	"context"
	"errors"
	"strings"
	"time"
)

// What Pilot reads of 预算, 周期记账, 汇率与价格 and 账本体检: the same numbers
// the App's pages show, in major units.

// LocalAgentBudget is one month's budgets.
type LocalAgentBudget struct {
	Month      string `json:"month"`
	Currency   string `json:"currency"`
	AmountUnit string `json:"amountUnit"`
	// Total, Spent and Remaining add up the lines below that have a price.
	Total     string                 `json:"total"`
	Spent     string                 `json:"spent"`
	Remaining string                 `json:"remaining"`
	DaysLeft  int                    `json:"daysLeft,omitempty"`
	Projected string                 `json:"projected,omitempty"`
	Lines     []LocalAgentBudgetLine `json:"lines"`
	// Unbudgeted is the month's spending without a budget, by category.
	Unbudgeted map[string]string `json:"unbudgeted"`
	// Sources are the files with budget directives; Ignored counts the
	// directives in them the App cannot use.
	Sources []string `json:"sources"`
	Ignored int      `json:"ignored,omitempty"`
}

// LocalAgentBudgetLine is one category's budget. Number and NativeCurrency are
// as the directive says; the rest is in the reply's currency.
type LocalAgentBudgetLine struct {
	Account        string `json:"account"`
	Number         string `json:"number"`
	NativeCurrency string `json:"nativeCurrency"`
	Amount         string `json:"amount,omitempty"`
	Spent          string `json:"spent"`
	Remaining      string `json:"remaining,omitempty"`
	// History is the spending of the months before, by month.
	History map[string]string `json:"history"`
}

func (s *LocalAgentSession) snapshot() (*LedgerSnapshot, error) {
	if err := requireAgentSensitive(s.page); err != nil {
		return nil, err
	}
	if s.server == nil || s.server.snapshotPort == nil {
		return nil, errors.New("ledger is not available")
	}
	return s.server.snapshotPort.Snapshot(context.Background())
}

// Budget reads the budgets in force in month (YYYY-MM, empty for this one).
func (s *LocalAgentSession) Budget(month, currency string, now time.Time) (LocalAgentBudget, error) {
	snapshot, err := s.snapshot()
	if err != nil {
		return LocalAgentBudget{}, err
	}
	first, err := time.Parse("2006-01", firstNonEmpty(month, now.Format("2006-01")))
	if err != nil {
		return LocalAgentBudget{}, errors.New("month 要写成 YYYY-MM")
	}
	today := now.Format(time.DateOnly)
	report := buildLocalBudget(s.server.cfg, snapshot, first, today,
		ValidValuationCurrency(strings.ToUpper(strings.TrimSpace(currency)), snapshot.Commodities))
	result := LocalAgentBudget{Month: report.Month, Currency: report.Currency, AmountUnit: "major", Lines: []LocalAgentBudgetLine{},
		Unbudgeted: map[string]string{}, Sources: report.Sources, Ignored: report.Ignored}
	total, spent := 0, 0
	for _, budget := range report.Budgets {
		used := budget.Spending[localBudgetMonths-1]
		line := LocalAgentBudgetLine{Account: budget.Account, Number: budget.Number, NativeCurrency: budget.NativeCurrency,
			Spent: fromCents(used), History: map[string]string{}}
		if budget.Valued {
			line.Amount, line.Remaining = fromCents(budget.Amount), fromCents(budget.Amount-used)
			total += budget.Amount
			spent += used
		}
		for at, name := range report.Months[:localBudgetMonths-1] {
			if report.FirstMonth != "" && name >= report.FirstMonth {
				line.History[name] = fromCents(budget.Spending[at])
			}
		}
		result.Lines = append(result.Lines, line)
	}
	result.Total, result.Spent, result.Remaining = fromCents(total), fromCents(spent), fromCents(total-spent)
	for _, item := range report.Unbudgeted {
		result.Unbudgeted[item.Account] = fromCents(item.Spending[localBudgetMonths-1])
	}
	if strings.HasPrefix(today, report.Month) {
		result.DaysLeft = daysInMonth(now.Year(), int(now.Month())) - now.Day() + 1
	}
	if report.Projected != nil {
		result.Projected = fromCents(*report.Projected)
	}
	return result, nil
}

// LocalAgentPrice is the newest price of one commodity in one currency.
type LocalAgentPrice struct {
	Commodity string `json:"commodity"`
	Price     string `json:"price"`
	Currency  string `json:"currency"`
	Date      string `json:"date"`
}

// Prices lists the newest price of each pair, or of one commodity's pairs.
func (s *LocalAgentSession) Prices(commodity string) ([]LocalAgentPrice, error) {
	snapshot, err := s.snapshot()
	if err != nil {
		return nil, err
	}
	commodity = strings.ToUpper(strings.TrimSpace(commodity))
	latest := map[[2]string]int{}
	order := [][2]string{}
	for index, price := range snapshot.Prices {
		if commodity != "" && price.Currency != commodity {
			continue
		}
		key := [2]string{price.Currency, price.QuoteCurrency}
		current, ok := latest[key]
		if !ok {
			order = append(order, key)
		}
		if !ok || price.Date >= snapshot.Prices[current].Date {
			latest[key] = index
		}
	}
	prices := make([]LocalAgentPrice, 0, len(order))
	for _, key := range order {
		price := snapshot.Prices[latest[key]]
		number := priceDecimalString(price.AmountValue.Number)
		if number == "" {
			number = fromCents(price.Amount)
		}
		prices = append(prices, LocalAgentPrice{Commodity: key[0], Price: number, Currency: key[1], Date: price.Date})
	}
	return prices, nil
}

// Check runs 账本体检 and words the findings for the model.
func (s *LocalAgentSession) Check(now time.Time) (map[string]any, error) {
	snapshot, err := s.snapshot()
	if err != nil {
		return nil, err
	}
	report, err := buildLocalCheck(s.server.cfg, snapshot, now.Format(time.DateOnly))
	if err != nil {
		return nil, err
	}
	findings := make([]map[string]any, 0, len(report.Findings))
	for _, finding := range report.Findings {
		item := map[string]any{"kind": finding.Kind, "date": finding.Date, "account": finding.Account, "currency": finding.Currency}
		amount, compared := fromCents(finding.Amount), fromCents(finding.Compared)
		switch finding.Kind {
		case checkAssertion:
			item["asserted"], item["book"], item["difference"] = amount, compared, fromCents(finding.Amount-finding.Compared)
		case checkUnusual:
			item["amount"], item["typical"] = amount, compared
		case checkRecurring:
			item["rule"], item["periods"] = finding.Rule, finding.Periods
		default:
			item["amount"] = amount
		}
		if len(finding.Transactions) > 0 {
			item["transactions"] = agentTransactionsForModel(finding.Transactions)
		}
		findings = append(findings, item)
	}
	return map[string]any{"today": report.Today, "since": report.Since, "checked": report.Checked, "counts": report.Counts,
		"amountUnit": "major", "findings": findings}, nil
}

// Recurring is the committed ledger's recurring entries.
func (s *LocalAgentSession) Recurring() (*RecurringFile, error) {
	if err := requireAgentSensitive(s.page); err != nil {
		return nil, err
	}
	if s.server == nil {
		return nil, errors.New("ledger is not available")
	}
	return localRecurringFile(s.server.cfg)
}
