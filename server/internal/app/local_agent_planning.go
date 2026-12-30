package app

import (
	"context"
	"errors"
	"strings"
	"time"
)

// What Pilot reads of 预算, 周期记账 and 汇率与价格: the same numbers
// the App's pages show, in major units.

// LocalAgentBudgets is every budget in force on a day.
type LocalAgentBudgets struct {
	Date       string             `json:"date"`
	AmountUnit string             `json:"amountUnit"`
	Budgets    []LocalAgentBudget `json:"budgets"`
	// Unbudgeted is the month's spending no budget covers, by category, in
	// Currency.
	Unbudgeted map[string]string `json:"unbudgeted"`
	Currency   string            `json:"currency"`
	// Sources are the files with budget directives; Ignored counts the
	// directives in them the App cannot use.
	Sources []string `json:"sources"`
	Ignored int      `json:"ignored,omitempty"`
}

// LocalAgentBudget is one budget in its own currency. Without accounts it
// covers all spending its tags and paying accounts pick out.
type LocalAgentBudget struct {
	Budget   string   `json:"budget"`
	Name     string   `json:"name,omitempty"`
	Accounts []string `json:"accounts,omitempty"`
	Tags     []string `json:"tags,omitempty"`
	PaidFrom []string `json:"paidFrom,omitempty"`
	Period   string   `json:"period"`
	Start    string   `json:"start"`
	End      string   `json:"end"`
	State    string   `json:"state"`
	DaysLeft int      `json:"daysLeft,omitempty"`
	Currency string   `json:"currency"`
	Amount   string   `json:"amount"`
	Carried  string   `json:"carried,omitempty"`
	Adjusted string   `json:"adjusted,omitempty"`
	// Limit is Amount with what was carried and adjusted.
	Limit     string            `json:"limit"`
	Spent     string            `json:"spent"`
	Remaining string            `json:"remaining"`
	Unpriced  int               `json:"unpriced,omitempty"`
	Rollover  string            `json:"rollover,omitempty"`
	Parts     map[string]string `json:"parts,omitempty"`
	// History is the spending of the periods before, by first day.
	History map[string]string `json:"history,omitempty"`
}

func (s *LocalAgentSession) snapshot() (*LedgerSnapshot, error) {
	if err := requireAgentSensitive(s.page); err != nil {
		return nil, err
	}
	if s.server == nil || s.server.snapshotPort == nil {
		return nil, errors.New("ledger is not available")
	}
	snapshot, err := s.server.snapshotPort.Snapshot(context.Background())
	if err != nil {
		return nil, err
	}
	return s.server.counted(snapshot), nil
}

// Budgets reads the budgets in force on date (YYYY-MM-DD, empty for today).
func (s *LocalAgentSession) Budgets(date string, now time.Time) (LocalAgentBudgets, error) {
	snapshot, err := s.snapshot()
	if err != nil {
		return LocalAgentBudgets{}, err
	}
	day, err := time.Parse(time.DateOnly, firstNonEmpty(date, now.Format(time.DateOnly)))
	if err != nil {
		return LocalAgentBudgets{}, errors.New("date 要写成 YYYY-MM-DD")
	}
	report := buildLocalBudget(s.server.cfg, snapshot, day, ValidValuationCurrency("", snapshot.Commodities))
	result := LocalAgentBudgets{Date: report.Date, AmountUnit: "major", Budgets: []LocalAgentBudget{}, Unbudgeted: map[string]string{},
		Currency: report.Currency, Sources: report.Sources, Ignored: report.Ignored}
	for _, line := range report.Budgets {
		budget := LocalAgentBudget{Budget: line.Key, Name: line.Name, Accounts: line.Accounts, Tags: line.Tags, PaidFrom: line.PaidFrom,
			Period: line.Period, Start: line.Start, End: line.End, State: line.State, Currency: line.Currency, Amount: fromCents(line.Amount),
			Limit: fromCents(line.Limit), Spent: fromCents(line.Used), Remaining: fromCents(line.Limit - line.Used), Unpriced: line.Unpriced,
			Rollover: LocalBudgetRollover(line.CarryLeft, line.CarryOver), Parts: map[string]string{}, History: map[string]string{}}
		if line.Carried != 0 {
			budget.Carried = fromCents(line.Carried)
		}
		if adjusted := line.Limit - line.Amount - line.Carried; adjusted != 0 {
			budget.Adjusted = fromCents(adjusted)
		}
		if end, err := time.Parse(time.DateOnly, line.End); err == nil && line.State == "current" {
			budget.DaysLeft = int(end.Sub(day).Hours()/24) + 1
		}
		for _, part := range line.Parts {
			budget.Parts[part.Account] = fromCents(part.Amount)
		}
		for _, period := range line.Periods[:len(line.Periods)-1] {
			if report.FirstMonth != "" && period.End[:7] >= report.FirstMonth {
				budget.History[period.Start] = fromCents(period.Used)
			}
		}
		result.Budgets = append(result.Budgets, budget)
	}
	for _, item := range report.Unbudgeted {
		result.Unbudgeted[item.Account] = fromCents(item.Amount)
	}
	return result, nil
}

// LocalBudgetRollover is what goes on to the next period as get_budget and
// set_budget name it: left, over, both, or empty for nothing.
func LocalBudgetRollover(left, over bool) string {
	switch {
	case left && over:
		return "both"
	case left:
		return "left"
	case over:
		return "over"
	}
	return ""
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
