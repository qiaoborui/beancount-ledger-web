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

// Native GET /api/ledger/budget: every budget in force on a day, with what
// was spent under each. Three directives, in any file of the ledger:
//
//	2026-12-01 custom "budget" Expenses:Food "monthly" 2400.00 CNY
//	  name: "吃饭"
//	  rollover: TRUE
//	2026-12-27 custom "budget-plan" "香港" "once" 4000.00 HKD
//	  until: 2026-12-31
//	  accounts: "Expenses:Food Expenses:Transport"
//	  tags: "hk-trip"
//	  paid-from: "Liabilities:Card"
//	2026-12-24 custom "budget-adjust" "Expenses:Food" 80.00 CNY
//
// The first is Fava's and covers one category. The second covers whatever its
// metadata picks out, all spending without any. Both hold from the period
// their date is in until a later one of the same account or name; an amount of
// 0 ends it. The third adds to (or takes from) the one period its date is in.
// Every budget counts by itself, so one posting may count toward several.
//
// App/LedgerMobile/Sources/LedgerBudgetFile.swift and
// server/mobileagent/planning_budget.go write the format; keep the three together.

const (
	// localBudgetMonths is how many months of spending the reply lists.
	localBudgetMonths = 6
	// localBudgetPeriods is how many periods of each budget it lists.
	localBudgetPeriods = 6
	// localBudgetRun bounds the periods a rollover is followed through.
	localBudgetRun = 600
)

type localBudget struct {
	// Date is the day the budgets are read on.
	Date string `json:"date"`
	// Currency values Accounts and Unbudgeted; a budget is in its own.
	Currency string `json:"currency"`
	// Months are the localBudgetMonths months ending with the day's; every
	// Spending below lists them in this order.
	Months []string `json:"months"`
	// FirstMonth is the ledger's first month with a transaction, or empty.
	FirstMonth string            `json:"firstMonth"`
	Budgets    []localBudgetLine `json:"budgets"`
	// Unbudgeted is the month's spending no budget covers, by first-level category.
	Unbudgeted []localBudgetPart `json:"unbudgeted"`
	// Accounts is every category with spending, its subcategories included.
	Accounts []localBudgetSpending `json:"accounts"`
	// Sources are the files that hold budget directives.
	Sources []string `json:"sources"`
	// Ignored counts budget directives that cannot be used.
	Ignored int `json:"ignored"`
}

type localBudgetLine struct {
	// Key is the account of a "budget" and the name of a "budget-plan".
	Key  string `json:"key"`
	Plan bool   `json:"plan"`
	// Name is empty for a category without a name of its own.
	Name     string   `json:"name"`
	Accounts []string `json:"accounts"`
	Tags     []string `json:"tags"`
	PaidFrom []string `json:"paidFrom"`
	// Period is weekly, monthly, quarterly, yearly or once.
	Period string `json:"period"`
	// Start and End are the first and last day of the period shown.
	Start string `json:"start"`
	End   string `json:"end"`
	// State is current, or upcoming or ended for a "once" out of its days.
	State string `json:"state"`
	// Number is Amount as the directive writes it.
	Number   string `json:"number"`
	Currency string `json:"currency"`
	Amount   int    `json:"amount"`
	// CarryLeft and CarryOver say what goes on to the next period.
	CarryLeft bool `json:"carryLeft"`
	CarryOver bool `json:"carryOver"`
	Alert     bool `json:"alert"`
	// Limit is Amount, what the last period left, and the adjustments.
	Limit       int                     `json:"limit"`
	Carried     int                     `json:"carried"`
	Adjustments []localBudgetAdjustment `json:"adjustments"`
	Used        int                     `json:"used"`
	// Count is the transactions in Used; Unpriced the ones left out of it
	// because no price leads to the budget's currency.
	Count    int `json:"count"`
	Unpriced int `json:"unpriced"`
	// Periods end with the shown one, oldest first.
	Periods []localBudgetPeriod `json:"periods"`
	Parts   []localBudgetPart   `json:"parts"`
}

type localBudgetAdjustment struct {
	Date   string `json:"date"`
	Amount int    `json:"amount"`
	// With is the key of the budget it was moved from or to.
	With string `json:"with,omitempty"`
}

type localBudgetPeriod struct {
	Start string `json:"start"`
	End   string `json:"end"`
	// Limit is null for a period the budget did not have.
	Limit *int `json:"limit"`
	Used  int  `json:"used"`
}

type localBudgetPart struct {
	Account string `json:"account"`
	Amount  int    `json:"amount"`
}

type localBudgetSpending struct {
	Account  string `json:"account"`
	Spending []int  `json:"spending"`
}

func localBudgetResponse(cfg Config, snapshot *LedgerSnapshot, query map[string]string) (int, json.RawMessage, error) {
	for key := range query {
		if key != "date" && key != "valuationCurrency" {
			return http.StatusBadRequest, nil, errors.New("unsupported budget query parameter")
		}
	}
	day, err := time.Parse(time.DateOnly, query["date"])
	if err != nil {
		return http.StatusBadRequest, nil, errors.New("invalid budget date")
	}
	if snapshot == nil {
		return http.StatusInternalServerError, nil, errors.New("missing budget snapshot")
	}
	currency := ValidValuationCurrency(query["valuationCurrency"], snapshot.Commodities)
	raw, err := json.Marshal(buildLocalBudget(cfg, snapshot, day, currency))
	return http.StatusOK, raw, err
}

func buildLocalBudget(cfg Config, snapshot *LedgerSnapshot, day time.Time, currency string) localBudget {
	prices := snapshotPriceIndex(snapshot)
	result := localBudget{Date: day.Format(time.DateOnly), Currency: currency, Budgets: []localBudgetLine{},
		Unbudgeted: []localBudgetPart{}, Accounts: []localBudgetSpending{}, Sources: []string{}}
	index := map[string]int{}
	month := time.Date(day.Year(), day.Month(), 1, 0, 0, 0, 0, time.UTC)
	for i := range localBudgetMonths {
		name := month.AddDate(0, i-localBudgetMonths+1, 0).Format("2006-01")
		index[name] = i
		result.Months = append(result.Months, name)
	}
	counters := []*budgetCounter{}
	history, adjustments := localBudgetDirectives(cfg, snapshot, &result)
	for key, directives := range history {
		if counter := newBudgetCounter(directives, adjustments[key], day); counter != nil {
			counters = append(counters, counter)
		}
	}

	unbudgeted, accounts := map[string]int{}, map[string][]int{}
	for _, txn := range snapshot.Transactions {
		if len(txn.Date) < 10 {
			continue
		}
		name := txn.Date[:7]
		if result.FirstMonth == "" || name < result.FirstMonth {
			result.FirstMonth = name
		}
		for _, counter := range counters {
			counter.add(txn, prices)
		}
		at, ok := index[name]
		if !ok {
			continue
		}
		for _, posting := range txn.Postings {
			if !strings.HasPrefix(posting.Account, "Expenses:") {
				continue
			}
			value := postingValuationWithPriceIndex(posting, prices, "", currency)
			parts := strings.Split(posting.Account, ":")
			for depth := 2; depth <= len(parts); depth++ {
				parent := strings.Join(parts[:depth], ":")
				if accounts[parent] == nil {
					accounts[parent] = make([]int, localBudgetMonths)
				}
				accounts[parent][at] += value
			}
			if at == localBudgetMonths-1 && !slices.ContainsFunc(counters, func(c *budgetCounter) bool { return c.covers(txn, posting) }) {
				unbudgeted[strings.Join(parts[:2], ":")] += value
			}
		}
	}

	for _, counter := range counters {
		result.Budgets = append(result.Budgets, counter.line())
	}
	sort.Slice(result.Budgets, func(i, j int) bool { return result.Budgets[i].Key < result.Budgets[j].Key })
	result.Unbudgeted = budgetParts(unbudgeted)
	for account, spending := range accounts {
		result.Accounts = append(result.Accounts, localBudgetSpending{Account: account, Spending: spending})
	}
	sort.Slice(result.Accounts, func(i, j int) bool { return result.Accounts[i].Account < result.Accounts[j].Account })
	return result
}

// budgetParts lists the amounts that are not 0, largest first.
func budgetParts(totals map[string]int) []localBudgetPart {
	parts := make([]localBudgetPart, 0, len(totals))
	for account, amount := range totals {
		if amount != 0 {
			parts = append(parts, localBudgetPart{Account: account, Amount: amount})
		}
	}
	sort.Slice(parts, func(i, j int) bool {
		if parts[i].Amount != parts[j].Amount {
			return parts[i].Amount > parts[j].Amount
		}
		return parts[i].Account < parts[j].Account
	})
	return parts
}

// MARK: Directives

type localBudgetDirective struct {
	key, name                string
	plan                     bool
	date, until              string
	period, number, currency string
	amount                   int
	accounts, tags, paidFrom []string
	carryLeft, carryOver     bool
	alert                    bool
}

// LocalBudgetPeriods are the periods a budget may have, "once" being a range
// of days for a budget-plan alone.
var LocalBudgetPeriods = []string{"weekly", "monthly", "quarterly", "yearly", "once"}

// localBudgetDirectives reads every budget directive: what each key said over
// time, oldest first, and its adjustments.
func localBudgetDirectives(cfg Config, snapshot *LedgerSnapshot, result *localBudget) (map[string][]localBudgetDirective, map[string][]budgetAdjustment) {
	history, adjustments := map[string][]localBudgetDirective{}, map[string][]budgetAdjustment{}
	for _, entry := range snapshot.BeanEntries {
		if entry.Kind != "custom" || entry.CustomType != "budget" && entry.CustomType != "budget-plan" && entry.CustomType != "budget-adjust" {
			continue
		}
		if file := ledgerRelativeSourcePath(cfg, entry.File); file != "" && !slices.Contains(result.Sources, file) {
			result.Sources = append(result.Sources, file)
		}
		if entry.CustomType == "budget-adjust" {
			if key, adjustment, ok := parseLocalBudgetAdjustment(entry); ok {
				adjustments[key] = append(adjustments[key], adjustment)
			} else {
				result.Ignored++
			}
			continue
		}
		if directive, ok := parseLocalBudget(entry); ok {
			history[directive.key] = append(history[directive.key], directive)
		} else {
			result.Ignored++
		}
	}
	sort.Strings(result.Sources)
	for _, directives := range history {
		sort.SliceStable(directives, func(i, j int) bool { return directives[i].date < directives[j].date })
	}
	return history, adjustments
}

func parseLocalBudget(entry BeanEntry) (localBudgetDirective, bool) {
	if len(entry.CustomValues) != 3 {
		return localBudgetDirective{}, false
	}
	meta := func(key string) string { return strings.TrimSpace(metadataString(entry.Metadata[key])) }
	directive := localBudgetDirective{key: budgetText(entry, 0), plan: entry.CustomType == "budget-plan", date: entry.Date,
		period: budgetText(entry, 1), alert: !strings.EqualFold(meta("alert"), "false")}
	parts := strings.Fields(budgetText(entry, 2))
	if directive.key == "" || len(parts) != 2 || !validDay(directive.date) || !slices.Contains(LocalBudgetPeriods, directive.period) {
		return localBudgetDirective{}, false
	}
	directive.number, directive.currency, directive.amount = strings.ReplaceAll(parts[0], ",", ""), parts[1], cents(parts[0])
	if directive.amount < 0 {
		return localBudgetDirective{}, false
	}
	switch meta("rollover") {
	case "left":
		directive.carryLeft = true
	case "over":
		directive.carryOver = true
	case "TRUE", "true", "True":
		directive.carryLeft, directive.carryOver = true, true
	}
	if !directive.plan {
		directive.name, directive.accounts = meta("name"), []string{directive.key}
		return directive, strings.HasPrefix(directive.key, "Expenses:") && directive.period != "once"
	}
	directive.name = directive.key
	directive.accounts, directive.paidFrom = strings.Fields(meta("accounts")), strings.Fields(meta("paid-from"))
	for _, tag := range strings.Fields(meta("tags")) {
		directive.tags = append(directive.tags, strings.TrimPrefix(tag, "#"))
	}
	if directive.period == "once" {
		directive.until = meta("until")
		return directive, validDay(directive.until) && directive.until >= directive.date
	}
	return directive, true
}

func budgetText(entry BeanEntry, at int) string {
	return strings.TrimSpace(metadataString(entry.CustomValues[at]))
}

type budgetAdjustment struct {
	date, currency, with string
	amount               int
}

func parseLocalBudgetAdjustment(entry BeanEntry) (string, budgetAdjustment, bool) {
	if len(entry.CustomValues) != 2 || !validDay(entry.Date) {
		return "", budgetAdjustment{}, false
	}
	key, parts := budgetText(entry, 0), strings.Fields(budgetText(entry, 1))
	if key == "" || len(parts) != 2 {
		return "", budgetAdjustment{}, false
	}
	return key, budgetAdjustment{date: entry.Date, amount: cents(parts[0]), currency: parts[1],
		with: strings.TrimSpace(metadataString(entry.Metadata["with"]))}, true
}

// MARK: Periods

// LocalBudgetPeriod is the first and last day of the period a day is in. A
// week begins on Monday.
func LocalBudgetPeriod(period string, day time.Time) (start, end time.Time) {
	day = time.Date(day.Year(), day.Month(), day.Day(), 0, 0, 0, 0, time.UTC)
	month := func(m time.Month) time.Time { return time.Date(day.Year(), m, 1, 0, 0, 0, 0, time.UTC) }
	switch period {
	case "weekly":
		start = day.AddDate(0, 0, -(int(day.Weekday())+6)%7)
		return start, start.AddDate(0, 0, 6)
	case "quarterly":
		start = month((day.Month()-1)/3*3 + 1)
		return start, start.AddDate(0, 3, -1)
	case "yearly":
		return month(time.January), month(time.December).AddDate(0, 1, -1)
	}
	start = month(day.Month())
	return start, start.AddDate(0, 1, -1)
}

// MARK: Counting

// budgetCounter adds up one budget over the periods it needs: the listed ones
// and, before them, the ones a rollover comes through.
type budgetCounter struct {
	budget     localBudgetDirective
	directives []localBudgetDirective
	changes    []budgetAdjustment
	state      string
	// periods is oldest first and ends with the shown one.
	periods []budgetPeriodCount
	// at finds a day's period; days without one map to -1.
	at    map[string]int
	parts map[string]int
	count int
	// unpriced counts the shown period's transactions without a price.
	unpriced int
}

type budgetPeriodCount struct {
	start, end string
	// directive is the one in force, nil when the budget was another then.
	directive *localBudgetDirective
	used      int
}

// newBudgetCounter is nil when the budget has not begun or is over.
func newBudgetCounter(directives []localBudgetDirective, changes []budgetAdjustment, day time.Time) *budgetCounter {
	counter := &budgetCounter{directives: directives, changes: changes, state: "current", at: map[string]int{}, parts: map[string]int{}}
	found := false
	for _, directive := range directives {
		if _, end := LocalBudgetPeriod(directive.period, day); directive.period == "once" || directive.date <= end.Format(time.DateOnly) {
			counter.budget, found = directive, true
		}
	}
	if !found || counter.budget.amount == 0 {
		return nil
	}
	budget := counter.budget
	if budget.period == "once" {
		switch today := day.Format(time.DateOnly); {
		case today < budget.date:
			counter.state = "upcoming"
		case today > budget.until:
			counter.state = "ended"
		}
		counter.periods = []budgetPeriodCount{{start: budget.date, end: budget.until, directive: &budget}}
		return counter
	}
	start, _ := LocalBudgetPeriod(budget.period, day)
	for at := 0; at < localBudgetRun; at++ {
		first, last := LocalBudgetPeriod(budget.period, start)
		directive := counter.inForce(last.Format(time.DateOnly))
		if at >= localBudgetPeriods && directive == nil {
			break
		}
		counter.periods = append(counter.periods, budgetPeriodCount{start: first.Format(time.DateOnly), end: last.Format(time.DateOnly), directive: directive})
		start = first.AddDate(0, 0, -1)
	}
	slices.Reverse(counter.periods)
	return counter
}

// inForce is the directive of a period of the shown budget's kind, nil when
// there was none, it had ended, or it had another period or currency.
func (c *budgetCounter) inForce(end string) *localBudgetDirective {
	var found *localBudgetDirective
	for at := range c.directives {
		if c.directives[at].date <= end {
			found = &c.directives[at]
		}
	}
	if found == nil || found.amount == 0 || found.period != c.budget.period || found.currency != c.budget.currency {
		return nil
	}
	return found
}

func (c *budgetCounter) periodAt(day string) int {
	if day < c.periods[0].start || day > c.periods[len(c.periods)-1].end {
		return -1
	}
	at, ok := c.at[day]
	if !ok {
		at = sort.Search(len(c.periods), func(i int) bool { return c.periods[i].end >= day })
		c.at[day] = at
	}
	return at
}

func underAccount(account string, parents []string) string {
	for _, parent := range parents {
		if account == parent || strings.HasPrefix(account, parent+":") {
			return parent
		}
	}
	return ""
}

// takes reports whether the transaction's tags and accounts are the budget's.
func (c *budgetCounter) takes(txn Transaction) bool {
	if len(c.budget.tags) > 0 && !slices.ContainsFunc(txn.Tags, func(tag string) bool {
		return slices.Contains(c.budget.tags, strings.TrimPrefix(tag, "#"))
	}) {
		return false
	}
	return len(c.budget.paidFrom) == 0 || slices.ContainsFunc(txn.Postings, func(posting Posting) bool {
		return underAccount(posting.Account, c.budget.paidFrom) != ""
	})
}

func (c *budgetCounter) counts(posting Posting) bool {
	return strings.HasPrefix(posting.Account, "Expenses:") &&
		(len(c.budget.accounts) == 0 || underAccount(posting.Account, c.budget.accounts) != "")
}

func (c *budgetCounter) covers(txn Transaction, posting Posting) bool {
	return c.counts(posting) && c.periodAt(txn.Date) >= 0 && c.takes(txn)
}

func (c *budgetCounter) add(txn Transaction, prices PriceIndex) {
	at := c.periodAt(txn.Date)
	if at < 0 || !slices.ContainsFunc(txn.Postings, c.counts) || !c.takes(txn) {
		return
	}
	shown, counted, unpriced := at == len(c.periods)-1, false, false
	for _, posting := range txn.Postings {
		if !c.counts(posting) {
			continue
		}
		value, ok := prices.Valuation(posting.Amount, posting.Currency, c.budget.currency, "")
		if !ok {
			unpriced = true
			continue
		}
		counted = true
		c.periods[at].used += value
		if shown {
			c.parts[c.part(posting.Account)] += value
		}
	}
	if shown && counted {
		c.count++
	}
	if shown && unpriced {
		c.unpriced++
	}
}

// part is the line of 花在哪 an account belongs to: the level under a single
// category, the category picked when there are several, else the first level.
func (c *budgetCounter) part(account string) string {
	depth := 2
	switch len(c.budget.accounts) {
	case 0:
	case 1:
		depth = strings.Count(c.budget.accounts[0], ":") + 2
	default:
		return underAccount(account, c.budget.accounts)
	}
	parts := strings.Split(account, ":")
	return strings.Join(parts[:min(depth, len(parts))], ":")
}

func (c *budgetCounter) line() localBudgetLine {
	budget, last := c.budget, len(c.periods)-1
	line := localBudgetLine{Key: budget.key, Plan: budget.plan, Name: budget.name, Accounts: orEmpty(budget.accounts), Tags: orEmpty(budget.tags),
		PaidFrom: orEmpty(budget.paidFrom), Period: budget.period, Start: c.periods[last].start, End: c.periods[last].end, State: c.state,
		Number: budget.number, Currency: budget.currency, Amount: budget.amount, CarryLeft: budget.carryLeft, CarryOver: budget.carryOver,
		Alert: budget.alert, Adjustments: []localBudgetAdjustment{}, Used: c.periods[last].used, Count: c.count, Unpriced: c.unpriced,
		Periods: []localBudgetPeriod{}, Parts: budgetParts(c.parts)}
	carried := 0
	for at, period := range c.periods {
		listed := localBudgetPeriod{Start: period.start, End: period.end, Used: period.used}
		if period.directive == nil {
			carried = 0
		} else {
			limit := period.directive.amount + carried
			for _, change := range c.changes {
				if change.date < period.start || change.date > period.end || change.currency != budget.currency {
					continue
				}
				limit += change.amount
				if at == last {
					line.Adjustments = append(line.Adjustments, localBudgetAdjustment{Date: change.date, Amount: change.amount, With: change.with})
				}
			}
			if at == last {
				line.Limit, line.Carried = limit, carried
			}
			listed.Limit = &limit
			carried = limit - period.used
			if carried > 0 && !period.directive.carryLeft || carried < 0 && !period.directive.carryOver {
				carried = 0
			}
		}
		if at > last-localBudgetPeriods {
			line.Periods = append(line.Periods, listed)
		}
	}
	return line
}

func orEmpty(list []string) []string {
	if list == nil {
		return []string{}
	}
	return list
}

// ValidateLocalBudgetName reports a name that cannot be a budget-plan's key.
func ValidateLocalBudgetName(name string) error {
	if name == "" || strings.ContainsAny(name, "\"\\\n\r") || strings.Contains(name, ":") {
		return fmt.Errorf("name %q 不能为空，也不能有引号、反斜杠、冒号或换行", name)
	}
	return nil
}
