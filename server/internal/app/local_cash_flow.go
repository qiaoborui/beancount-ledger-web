package app

import (
	"encoding/json"
	"errors"
	"maps"
	"math"
	"net/http"
	"regexp"
	"slices"
	"sort"
	"strings"
	"time"
)

// Native GET /api/ledger/cash-flow: where the money in the everyday accounts
// is heading over the next year. Everything here is an
// estimate made of parts the App can show and leave out one by one:
//
//   - credit card bills, on their due days;
//   - recurring entries (recurring.bean);
//   - monthly income and payments found in the history without a rule;
//   - what the user expects, one directive each in cash-flow.bean:
//     2027-01-28 custom "cash-flow" "3f2a9c1e" "车险" -2600.00 CNY
//     added: 2026-12-28
//     every: "1 year", for one that comes back
//   - entries already in the ledger under a later day;
//   - everyday spending, a sum for each day.
//
// Spending on a credit card leaves the accounts with its bill, so the everyday
// sum counts only what the accounts paid themselves.
//
// App/LedgerMobile/Sources/LedgerCashFlowFile.swift writes the directive; keep
// the two together.

const (
	// cashFlowMonthsAhead and cashFlowMonthsBack are how far the balance goes
	// either way. Both ends are whole months, so that each can be summed up.
	cashFlowMonthsAhead = 12
	cashFlowMonthsBack  = 3
	// cashFlowHistory is how many days everyday spending is averaged over.
	cashFlowHistory = 90
	// cashFlowSeriesHistory is how far back monthly series are looked for.
	cashFlowSeriesHistory = 200
	// cashFlowMissedDays is how long something expected and not in the ledger
	// yet is still taken to be on its way.
	cashFlowMissedDays = 14
	// cashFlowMissedPeriods bounds how late a recurring period may be.
	cashFlowMissedPeriods = 31
)

// cashFlowEverydayRe names accounts that are grouped with investments but
// spent like cash.
var cashFlowEverydayRe = regexp.MustCompile(`(?i)余额宝|零钱通|余利宝|增利宝|稳利宝|(^|:)(MoneyMarket|Yuebao|Yulibao)(:|$)`)

type localCashFlow struct {
	Date     string `json:"date"`
	Currency string `json:"currency"`
	// Accounts are the ones that could count, largest balance first.
	Accounts []cashFlowAccount `json:"accounts"`
	// Past is the balance of the counted accounts at the end of each day,
	// the last one today's.
	Past []int `json:"past"`
	// Passed is what stands out in those days: income, bills, transfers and
	// large payments. The rest of a day's change is everyday spending.
	Passed []cashFlowItem `json:"passed"`
	Flows  []cashFlowItem `json:"flows"`
	Cards  []cashFlowCard `json:"cards"`
	// Found is what the history repeats every month without a rule.
	Found   []cashFlowFound   `json:"found"`
	Planned []cashFlowPlanned `json:"planned"`
	Daily   cashFlowDaily     `json:"daily"`
	// Ignored counts cash-flow directives that cannot be used.
	Ignored int `json:"ignored"`
}

type cashFlowAccount struct {
	Account string `json:"account"`
	Label   string `json:"label"`
	Balance int    `json:"balance"`
	Counted bool   `json:"counted"`
}

// cashFlowItem is one sum on one day; a positive amount comes in.
type cashFlowItem struct {
	Date   string `json:"date"`
	Name   string `json:"name"`
	Amount int    `json:"amount"`
	// Source is card, recurring, found, planned or ledger.
	Source string `json:"source"`
	// Key is the card, rule, found series or planned entry it comes from,
	// empty for an entry of the ledger.
	Key string `json:"key"`
	// Basis says what a card's bill was made from: billed, open or usual.
	Basis string `json:"basis,omitempty"`
	// Due is the day it was expected, when that has passed; Date is tomorrow then.
	Due string `json:"due,omitempty"`
}

type cashFlowCard struct {
	Account string `json:"account"`
	Label   string `json:"label"`
	DueDay  int    `json:"dueDay"`
	// DueFrom is ledger, history (the days it was repaid on) or default.
	DueFrom string `json:"dueFrom"`
	// Counted is false when the card is repaid from an account left out.
	Counted bool `json:"counted"`
}

type cashFlowFound struct {
	Key     string `json:"key"`
	Name    string `json:"name"`
	Account string `json:"account"`
	Amount  int    `json:"amount"`
	Day     int    `json:"day"`
}

type cashFlowPlanned struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	// Date is this year's day of a yearly one.
	Date     string `json:"date"`
	Yearly   bool   `json:"yearly"`
	Currency string `json:"currency"`
	Amount   int    `json:"amount"`
	Added    string `json:"added"`
	// State is waiting, done (the ledger has it) or past (it never came).
	State string `json:"state"`
}

type cashFlowDaily struct {
	// Days is what goes out on each day from tomorrow.
	Days  []int              `json:"days"`
	Parts []cashFlowDailySum `json:"parts"`
	// History is how many days the averages are over.
	History int `json:"history"`
}

// cashFlowDailySum is a day's spending under one budget, or outside them all
// when Budget is empty.
type cashFlowDailySum struct {
	Budget   string   `json:"budget"`
	Name     string   `json:"name"`
	Accounts []string `json:"accounts"`
	Amount   int      `json:"amount"`
	// Until is the last day a budget's own sum is used.
	Until string `json:"until,omitempty"`
}

func localCashFlowResponse(cfg Config, snapshot *LedgerSnapshot, query map[string]string) (int, json.RawMessage, error) {
	for key := range query {
		if key != "date" && key != "valuationCurrency" && key != "accounts" {
			return http.StatusBadRequest, nil, errors.New("unsupported cash flow query parameter")
		}
	}
	day, err := time.Parse(time.DateOnly, query["date"])
	if err != nil {
		return http.StatusBadRequest, nil, errors.New("invalid cash flow date")
	}
	if snapshot == nil {
		return http.StatusInternalServerError, nil, errors.New("missing cash flow snapshot")
	}
	rules, err := localRecurringFile(cfg)
	if err != nil {
		return http.StatusInternalServerError, nil, err
	}
	recurring, _ := rules.Rules()
	currency := ValidValuationCurrency(query["valuationCurrency"], snapshot.Commodities)
	raw, err := json.Marshal(buildLocalCashFlow(cfg, snapshot, recurring, day, currency, strings.Fields(query["accounts"])))
	return http.StatusOK, raw, err
}

type cashFlowBuilder struct {
	today, currency string
	day             time.Time
	prices          PriceIndex
	accounts        map[string]Account
	counted         map[string]bool
	rules           []RecurringRule
	result          localCashFlow
	// entries are the transactions up to today that moved the counted accounts.
	entries []cashFlowEntry
	// later are the ones already entered for a coming day.
	later []cashFlowEntry
	first string
	// days is how many days the forecast covers, and last the last of them.
	days int
	last string
}

// cashFlowEntry is a transaction as the counted accounts see it.
type cashFlowEntry struct {
	txn Transaction
	// change is what the counted accounts gained.
	change int
	// other is the largest posting outside them, in value.
	other string
	// key joins the entries of one series.
	key       string
	recurring bool
}

func buildLocalCashFlow(cfg Config, snapshot *LedgerSnapshot, rules []RecurringRule, day time.Time, currency string, chosen []string) localCashFlow {
	b := &cashFlowBuilder{today: day.Format(time.DateOnly), currency: currency, day: day, prices: snapshotPriceIndex(snapshot),
		accounts: accountByName(snapshot.Accounts), counted: map[string]bool{}, rules: rules}
	end := time.Date(day.Year(), day.Month()+cashFlowMonthsAhead+1, 0, 0, 0, 0, 0, time.UTC)
	b.days, b.last = cashFlowDays(day, end), end.Format(time.DateOnly)
	b.result = localCashFlow{Date: b.today, Currency: currency, Accounts: []cashFlowAccount{}, Passed: []cashFlowItem{}, Flows: []cashFlowItem{},
		Cards: []cashFlowCard{}, Found: []cashFlowFound{}, Planned: []cashFlowPlanned{}}
	b.readAccounts(snapshot, chosen)
	b.readEntries(snapshot.Transactions)
	b.addCards(snapshot)
	b.addRules()
	found := b.addFound()
	b.addPlanned(snapshot)
	b.addDaily(buildLocalBudget(cfg, snapshot, day, currency).Budgets, found)
	b.addPassed(found)
	sort.SliceStable(b.result.Flows, func(i, j int) bool {
		left, right := b.result.Flows[i], b.result.Flows[j]
		if left.Date != right.Date {
			return left.Date < right.Date
		}
		return abs(left.Amount) > abs(right.Amount)
	})
	return b.result
}

func (b *cashFlowBuilder) value(posting Posting) int {
	return postingValuationWithPriceIndex(posting, b.prices, "", b.currency)
}

// cashFlowDays is the number of days from one to another.
func cashFlowDays(from, to time.Time) int { return int(math.Round(to.Sub(from).Hours() / 24)) }

// after is the day a number of days from today.
func (b *cashFlowBuilder) after(days int) string {
	return b.day.AddDate(0, 0, days).Format(time.DateOnly)
}

// add puts a sum on its day, or on tomorrow when the day has passed and the
// ledger does not have it yet. Days past the end are left out.
func (b *cashFlowBuilder) add(item cashFlowItem) {
	if item.Amount == 0 || item.Date > b.last {
		return
	}
	if item.Date <= b.today {
		item.Due, item.Date = item.Date, b.after(1)
	}
	b.result.Flows = append(b.result.Flows, item)
}

// MARK: Accounts

func (b *cashFlowBuilder) readAccounts(snapshot *LedgerSnapshot, chosen []string) {
	balances := map[string]int{}
	for _, txn := range snapshot.Transactions {
		if txn.Date > b.today {
			continue
		}
		for _, posting := range txn.Postings {
			if strings.HasPrefix(posting.Account, "Assets:") {
				balances[posting.Account] += b.value(posting)
			}
		}
	}
	for _, account := range snapshot.Accounts {
		if !strings.HasPrefix(account.Account, "Assets:") || !account.Active || account.Group != "cash" && account.Group != "wealth" {
			continue
		}
		label := accountDisplayLabel(account.Account, account.Label)
		counted := account.Group == "cash" || cashFlowEverydayRe.MatchString(account.Account+" "+label)
		if len(chosen) > 0 {
			counted = slices.Contains(chosen, account.Account)
		}
		if counted {
			b.counted[account.Account] = true
		}
		b.result.Accounts = append(b.result.Accounts, cashFlowAccount{Account: account.Account, Label: label,
			Balance: balances[account.Account], Counted: counted})
	}
	sort.SliceStable(b.result.Accounts, func(i, j int) bool { return b.result.Accounts[i].Balance > b.result.Accounts[j].Balance })
}

func (b *cashFlowBuilder) readEntries(txns []Transaction) {
	past, balance := map[string]int{}, 0
	for _, account := range b.result.Accounts {
		if account.Counted {
			balance += account.Balance
		}
	}
	for _, txn := range txns {
		if len(txn.Date) < 10 {
			continue
		}
		if b.first == "" || txn.Date < b.first {
			b.first = txn.Date
		}
		entry, largest := cashFlowEntry{txn: txn, recurring: metadataString(txn.Metadata["recurring"]) != ""}, 0
		touched := false
		for _, posting := range txn.Postings {
			if b.counted[posting.Account] {
				entry.change += b.value(posting)
				touched = true
			} else if value := abs(b.value(posting)); entry.other == "" || value > largest {
				entry.other, largest = posting.Account, value
			}
		}
		if !touched || entry.change == 0 {
			continue
		}
		entry.key = strings.ToLower(cashFlowName(txn)) + "|" + entry.other
		if txn.Date > b.today {
			// A repayment is in the card's bill.
			if !b.isCard(entry.other) {
				b.later = append(b.later, entry)
				b.add(cashFlowItem{Date: txn.Date, Name: cashFlowName(txn), Amount: entry.change, Source: "ledger"})
			}
			continue
		}
		past[txn.Date] += entry.change
		b.entries = append(b.entries, entry)
	}
	sort.SliceStable(b.entries, func(i, j int) bool { return b.entries[i].txn.Date < b.entries[j].txn.Date })
	// From before the ledger there is nothing to show.
	start := time.Date(b.day.Year(), b.day.Month()-cashFlowMonthsBack, 1, 0, 0, 0, 0, time.UTC)
	if first, err := time.Parse(time.DateOnly, b.first); err != nil {
		start = b.day
	} else if first.After(start) {
		start = first
	}
	days := max(0, cashFlowDays(start, b.day))
	b.result.Past = make([]int, days+1)
	for at := days; at >= 0; at-- {
		b.result.Past[at] = balance
		balance -= past[b.after(at-days)]
	}
}

func cashFlowName(txn Transaction) string {
	return firstNonEmpty(strings.TrimSpace(txn.Payee), strings.TrimSpace(txn.Narration))
}

// MARK: Credit cards

func (b *cashFlowBuilder) isCard(account string) bool {
	return strings.HasPrefix(account, "Liabilities:") && b.accounts[account].Group == "credit"
}

func (b *cashFlowBuilder) addCards(snapshot *LedgerSnapshot) {
	for _, account := range snapshot.Accounts {
		if b.isCard(account.Account) && account.Active {
			b.addCard(account, snapshot.Transactions)
		}
	}
}

func (b *cashFlowBuilder) addCard(account Account, txns []Transaction) {
	charges, owed, first := map[string]int{}, 0, ""
	repaidDays, repaidFrom, repaidOn := []int{}, "", ""
	since := b.after(-cashFlowSeriesHistory)
	for _, txn := range txns {
		if txn.Date > b.today || len(txn.Date) < 10 {
			continue
		}
		change, touched, from := 0, false, ""
		for _, posting := range txn.Postings {
			if posting.Account == account.Account {
				change += b.value(posting)
				touched = true
			} else if strings.HasPrefix(posting.Account, "Assets:") && posting.Amount < 0 {
				from = posting.Account
			}
		}
		if !touched {
			continue
		}
		owed -= change
		if first == "" || txn.Date < first {
			first = txn.Date
		}
		if change <= 0 || from == "" {
			charges[txn.Date] -= change
			continue
		}
		if txn.Date >= repaidOn {
			repaidFrom, repaidOn = from, txn.Date
		}
		if at, err := time.Parse(time.DateOnly, txn.Date); err == nil && txn.Date > since {
			repaidDays = append(repaidDays, at.Day())
		}
	}
	if first == "" {
		return
	}

	card := cashFlowCard{Account: account.Account, Label: accountDisplayLabel(account.Account, account.Label), DueFrom: "ledger",
		Counted: repaidFrom == "" || b.counted[repaidFrom]}
	card.DueDay = metadataDay(account.Metadata, 0, "due-day", "dueDay", "payment-due-day", "paymentDueDay", "repayment-day", "repaymentDay", "还款日")
	if card.DueDay < 1 {
		if len(repaidDays) > 1 {
			sort.Ints(repaidDays)
			card.DueDay, card.DueFrom = repaidDays[len(repaidDays)/2], "history"
		} else {
			card.DueDay, card.DueFrom = 5, "default"
		}
		account.Metadata = maps.Clone(account.Metadata)
		if account.Metadata == nil {
			account.Metadata = map[string]MetadataValue{}
		}
		account.Metadata["due-day"] = card.DueDay
	}

	spent := func(start, end string) (total int) {
		for day, amount := range charges {
			if day >= start && day < end {
				total += amount
			}
		}
		return max(total, 0)
	}
	before := func(day string) string {
		at, _ := time.Parse(time.DateOnly, day)
		return at.AddDate(0, 0, -1).Format(time.DateOnly)
	}
	start, end, _, due := creditCardBillingCycleForAccount(b.today, account)
	open := min(spent(start, end), max(owed, 0))
	billed := max(owed, 0) - open

	usual, cycles, lastDue := 0, 0, ""
	for from := start; cycles < 3; {
		begin, until, _, cycleDue := creditCardBillingCycleForAccount(before(from), account)
		if lastDue == "" {
			lastDue = cycleDue
		}
		if until <= first {
			break
		}
		usual += spent(begin, until)
		cycles++
		from = begin
	}
	if cycles > 0 {
		usual /= cycles
	}
	if owed <= 0 && usual == 0 {
		return
	}
	b.result.Cards = append(b.result.Cards, card)
	if !card.Counted {
		return
	}

	bill := func(date string, amount int, basis string) {
		b.add(cashFlowItem{Date: date, Name: card.Label, Amount: -amount, Source: "card", Key: card.Account, Basis: basis})
	}
	bill(lastDue, billed, "billed")
	if usual > open {
		bill(due, usual, "usual")
	} else {
		bill(due, open, "open")
	}
	for due <= b.last {
		if _, end, _, due = creditCardBillingCycleForAccount(end, account); usual > 0 {
			bill(due, usual, "usual")
		}
	}
}

// MARK: Recurring entries

func (b *cashFlowBuilder) addRules() {
	for _, rule := range b.rules {
		// A repayment is in the card's bill.
		if rule.Paused || b.isCard(rule.To) {
			continue
		}
		amount := 0
		if b.counted[rule.To] {
			amount += b.value(Posting{Amount: cents(rule.Amount), Currency: rule.Currency})
		}
		if b.counted[rule.From] {
			amount -= b.value(Posting{Amount: cents(rule.Amount), Currency: rule.Currency})
		}
		for day := rule.Next; day != "" && day <= b.last && (rule.Until == "" || day <= rule.Until); day = rule.PeriodAfter(day) {
			if day >= b.after(-cashFlowMissedPeriods) {
				b.add(cashFlowItem{Date: day, Name: rule.Name, Amount: amount, Source: "recurring", Key: rule.ID})
			}
		}
	}
}

// ruled reports whether a rule already stands for sums like this one.
func (b *cashFlowBuilder) ruled(account string, amount int) bool {
	return slices.ContainsFunc(b.rules, func(rule RecurringRule) bool {
		if rule.From != account && rule.To != account {
			return false
		}
		planned := abs(b.value(Posting{Amount: cents(rule.Amount), Currency: rule.Currency}))
		return abs(abs(amount)-planned)*10 <= planned*3
	})
}

// MARK: Found in the history

// addFound looks for income and payments that came once a month for the last
// three months, and returns the keys of their entries.
func (b *cashFlowBuilder) addFound() map[string]bool {
	series, keys := map[string][]cashFlowEntry{}, []string{}
	since := b.after(-cashFlowSeriesHistory)
	for _, entry := range b.entries {
		income := strings.HasPrefix(entry.other, "Income:") && entry.change > 0
		payment := entry.change < 0 && (strings.HasPrefix(entry.other, "Expenses:") || strings.HasPrefix(entry.other, "Liabilities:") && !b.isCard(entry.other))
		if entry.txn.Date <= since || entry.recurring || strings.HasPrefix(entry.key, "|") || !income && !payment {
			continue
		}
		if series[entry.key] == nil {
			keys = append(keys, entry.key)
		}
		// Two on one day are one payment.
		if at := len(series[entry.key]) - 1; at >= 0 && series[entry.key][at].txn.Date == entry.txn.Date {
			series[entry.key][at].change += entry.change
		} else {
			series[entry.key] = append(series[entry.key], entry)
		}
	}
	found := map[string]bool{}
	for _, key := range keys {
		item, last, ok := cashFlowMonthly(series[key], b.day)
		if !ok || b.ruled(item.Account, item.Amount) {
			continue
		}
		found[key] = true
		b.result.Found = append(b.result.Found, item)
		month := time.Date(last.Year(), last.Month(), 1, 0, 0, 0, 0, time.UTC)
		for at := 1; ; at++ {
			next := month.AddDate(0, at, 0)
			date := dateWithDay(next.Year(), next.Month(), item.Day).Format(time.DateOnly)
			if date > b.last {
				break
			}
			if date >= b.after(-cashFlowMissedDays) && !b.entered(key, date) {
				b.add(cashFlowItem{Date: date, Name: item.Name, Amount: item.Amount, Source: "found", Key: key})
			}
		}
	}
	sort.SliceStable(b.result.Found, func(i, j int) bool { return abs(b.result.Found[i].Amount) > abs(b.result.Found[j].Amount) })
	return found
}

// entered reports whether the ledger already has this one of a series.
func (b *cashFlowBuilder) entered(key, date string) bool {
	return slices.ContainsFunc(b.later, func(entry cashFlowEntry) bool { return entry.key == key && cashFlowNear(entry.txn.Date, date) })
}

// cashFlowNear reports whether two days are at most two weeks apart.
func cashFlowNear(left, right string) bool {
	from, errFrom := time.Parse(time.DateOnly, left)
	to, errTo := time.Parse(time.DateOnly, right)
	return errFrom == nil && errTo == nil && math.Abs(to.Sub(from).Hours()) <= 24*cashFlowMissedDays
}

// cashFlowMonthly reads the last three entries of a series as a monthly sum.
func cashFlowMonthly(entries []cashFlowEntry, today time.Time) (cashFlowFound, time.Time, bool) {
	if len(entries) < 3 {
		return cashFlowFound{}, time.Time{}, false
	}
	entries = entries[len(entries)-3:]
	amounts, days, previous := []int{}, []int{}, time.Time{}
	for at, entry := range entries {
		day, err := time.Parse(time.DateOnly, entry.txn.Date)
		if err != nil {
			return cashFlowFound{}, time.Time{}, false
		}
		if gap := int(math.Round(day.Sub(previous).Hours() / 24)); at > 0 && (gap < 25 || gap > 37) {
			return cashFlowFound{}, time.Time{}, false
		}
		amounts, days, previous = append(amounts, abs(entry.change)), append(days, day.Day()), day
	}
	last, latest := entries[2], previous
	if today.Sub(latest).Hours()/24 > 31+cashFlowMissedDays {
		return cashFlowFound{}, time.Time{}, false
	}
	sort.Ints(amounts)
	sort.Ints(days)
	// A salary varies more than a subscription does.
	allowed := 110
	if last.change > 0 {
		allowed = 150
	}
	if amounts[2]*100 > amounts[0]*allowed {
		return cashFlowFound{}, time.Time{}, false
	}
	amount, day := amounts[1], days[1]
	if days[2]-days[0] > 12 { // around the end of the month
		day = latest.Day()
	}
	if last.change < 0 {
		amount = -amount
	}
	return cashFlowFound{Key: last.key, Name: cashFlowName(last.txn), Account: last.other, Amount: amount, Day: day}, latest, true
}

// MARK: Days before today

// addPassed lists what stands out in the days before today, and leaves out
// what the forecast takes for everyday spending too.
func (b *cashFlowBuilder) addPassed(found map[string]bool) {
	since, usual := b.after(1-len(b.result.Past)), 0
	for _, part := range b.result.Daily.Parts {
		usual += part.Amount
	}
	for _, entry := range b.entries {
		if entry.txn.Date < since {
			continue
		}
		large := usual > 0 && -entry.change >= usual*10
		if strings.HasPrefix(entry.other, "Expenses:") && !entry.recurring && !found[entry.key] && !large && !b.ruled(entry.other, entry.change) {
			continue
		}
		name := cashFlowName(entry.txn)
		if entry.other != "" && (name == "" || b.isCard(entry.other)) {
			name = accountDisplayLabel(entry.other, b.accounts[entry.other].Label)
		}
		b.result.Passed = append(b.result.Passed, cashFlowItem{Date: entry.txn.Date, Name: name, Amount: entry.change, Source: "ledger"})
	}
}

// MARK: Planned by the user

func (b *cashFlowBuilder) addPlanned(snapshot *LedgerSnapshot) {
	taken := map[int]bool{}
	for _, entry := range snapshot.BeanEntries {
		if entry.Kind != "custom" || entry.CustomType != "cash-flow" {
			continue
		}
		planned, ok := parseCashFlowPlanned(entry)
		if !ok {
			b.result.Ignored++
			continue
		}
		if day, _ := time.Parse(time.DateOnly, planned.Date); planned.Yearly {
			for years := 1; planned.Date < b.after(-cashFlowMissedDays); years++ {
				planned.Date = dateWithDay(day.Year()+years, day.Month(), day.Day()).Format(time.DateOnly)
			}
		}
		planned.State = "waiting"
		amount := b.value(Posting{Amount: planned.Amount, Currency: planned.Currency})
		if at := b.paid(planned, amount, taken); at >= 0 {
			taken[at] = true
			planned.State = "done"
		} else if planned.Date < b.after(-cashFlowMissedDays) {
			planned.State = "past"
		} else {
			b.add(cashFlowItem{Date: planned.Date, Name: planned.Name, Amount: amount, Source: "planned", Key: planned.ID})
		}
		if day, _ := time.Parse(time.DateOnly, entry.Date); planned.Yearly {
			this, _ := time.Parse(time.DateOnly, planned.Date)
			next := dateWithDay(this.Year()+1, day.Month(), day.Day()).Format(time.DateOnly)
			b.add(cashFlowItem{Date: next, Name: planned.Name, Amount: amount, Source: "planned", Key: planned.ID})
		}
		b.result.Planned = append(b.result.Planned, planned)
	}
	sort.SliceStable(b.result.Planned, func(i, j int) bool { return b.result.Planned[i].Date < b.result.Planned[j].Date })
}

// paid finds the entry a planned one became: about the same sum, within two
// weeks of its day, and recorded for a day after it was planned.
func (b *cashFlowBuilder) paid(planned cashFlowPlanned, amount int, taken map[int]bool) int {
	for at, entry := range append(slices.Clone(b.entries), b.later...) {
		if !taken[at] && cashFlowNear(entry.txn.Date, planned.Date) && entry.txn.Date > planned.Added &&
			(entry.change < 0) == (amount < 0) && abs(entry.change-amount)*100 <= abs(amount) {
			return at
		}
	}
	return -1
}

func parseCashFlowPlanned(entry BeanEntry) (cashFlowPlanned, bool) {
	if len(entry.CustomValues) != 3 || !validDay(entry.Date) {
		return cashFlowPlanned{}, false
	}
	parts := strings.Fields(budgetText(entry, 2))
	if len(parts) != 2 {
		return cashFlowPlanned{}, false
	}
	planned := cashFlowPlanned{ID: budgetText(entry, 0), Name: budgetText(entry, 1), Date: entry.Date, Currency: parts[1],
		Yearly: strings.TrimSpace(metadataString(entry.Metadata["every"])) == "1 year", Amount: cents(parts[0]), Added: strings.TrimSpace(metadataString(entry.Metadata["added"]))}
	return planned, planned.ID != "" && planned.Name != "" && planned.Amount != 0
}

// MARK: Everyday spending

type cashFlowSpending struct {
	amount int
	// accounts is the amount by expense account.
	accounts map[string]int
}

func (b *cashFlowBuilder) addDaily(budgets []localBudgetLine, found map[string]bool) {
	since := b.after(-cashFlowHistory)
	history := cashFlowHistory
	if first, err := time.Parse(time.DateOnly, b.first); err == nil {
		history = max(7, min(history, int(b.day.Sub(first).Hours()/24)+1))
	}
	spending := []cashFlowSpending{}
	for _, entry := range b.entries {
		if entry.txn.Date <= since || entry.recurring || found[entry.key] || !strings.HasPrefix(entry.other, "Expenses:") ||
			entry.change < 0 && b.ruled(entry.other, entry.change) {
			continue
		}
		item, total := cashFlowSpending{amount: -entry.change, accounts: map[string]int{}}, 0
		for _, posting := range entry.txn.Postings {
			if strings.HasPrefix(posting.Account, "Expenses:") {
				value := b.value(posting)
				item.accounts[posting.Account] += value
				total += value
			}
		}
		if total == 0 {
			continue
		}
		// Part of it may have been paid another way.
		for account, value := range item.accounts {
			item.accounts[account] = int(int64(value) * int64(item.amount) / int64(total))
		}
		spending = append(spending, item)
	}
	spending = withoutOneOffs(spending, history)

	daily := cashFlowDaily{Days: make([]int, b.days), Parts: []cashFlowDailySum{}, History: history}
	rest := map[string]int{}
	for _, item := range spending {
		for account, value := range item.accounts {
			rest[account] += value
		}
	}
	// The narrowest budget takes a category first.
	sort.SliceStable(budgets, func(i, j int) bool { return cashFlowDepth(budgets[i]) > cashFlowDepth(budgets[j]) })
	for _, budget := range budgets {
		if !b.steers(budget) {
			continue
		}
		paid, all := 0, 0
		for account, value := range rest {
			if underAccount(account, budget.Accounts) != "" {
				paid += value
				delete(rest, account)
			}
		}
		if paid <= 0 {
			continue
		}
		for _, period := range budget.Periods[max(0, len(budget.Periods)-4):] {
			all += period.Used
		}
		end, _ := time.Parse(time.DateOnly, budget.End)
		left, average := int(end.Sub(b.day).Hours()/24), paid/history
		amount := average
		if left > 0 {
			// Only the part of the budget these accounts pay for, and never
			// more than twice the usual: a budget is a limit, not a plan.
			share := 1.0
			if days := b.periodDays(budget); all > 0 && days > 0 {
				share = math.Min(share, float64(average)*float64(days)/float64(all))
			}
			amount = min(int(float64(budget.Limit-budget.Used)*share)/left, average*2)
		}
		for at := range daily.Days {
			if at < left {
				daily.Days[at] += amount
			} else {
				daily.Days[at] += average
			}
		}
		daily.Parts = append(daily.Parts, cashFlowDailySum{Budget: budget.Key, Name: budget.Name, Accounts: budget.Accounts, Amount: amount, Until: budget.End})
	}
	other := 0
	for _, value := range rest {
		other += value
	}
	if other = max(0, other/history); other > 0 {
		for at := range daily.Days {
			daily.Days[at] += other
		}
		daily.Parts = append(daily.Parts, cashFlowDailySum{Accounts: []string{}, Amount: other})
	}
	b.result.Daily = daily
}

// steers reports whether what is left of a budget says how much will be spent:
// it starts over every week or month, is not used up, and no payment that is
// counted by itself is in it.
func (b *cashFlowBuilder) steers(budget localBudgetLine) bool {
	if budget.State != "current" || budget.Period != "weekly" && budget.Period != "monthly" || budget.Currency != b.currency ||
		len(budget.Accounts) == 0 || len(budget.Tags)+len(budget.PaidFrom) > 0 || budget.Used >= budget.Limit {
		return false
	}
	return !slices.ContainsFunc(b.rules, func(rule RecurringRule) bool { return underAccount(rule.To, budget.Accounts) != "" }) &&
		!slices.ContainsFunc(b.result.Found, func(found cashFlowFound) bool { return underAccount(found.Account, budget.Accounts) != "" })
}

func cashFlowDepth(budget localBudgetLine) int {
	depth := 0
	for _, account := range budget.Accounts {
		depth = max(depth, strings.Count(account, ":"))
	}
	return depth
}

// periodDays is how many days of the budget's last four periods the ledger has.
func (b *cashFlowBuilder) periodDays(budget localBudgetLine) int {
	periods := budget.Periods[max(0, len(budget.Periods)-4):]
	if len(periods) == 0 {
		return 0
	}
	start, err := time.Parse(time.DateOnly, max(periods[0].Start, b.first))
	if err != nil {
		return 0
	}
	return int(b.day.Sub(start).Hours()/24) + 1
}

// withoutOneOffs drops the few entries that are each worth more than ten days
// of all the others: a laptop says nothing about next Tuesday.
func withoutOneOffs(spending []cashFlowSpending, days int) []cashFlowSpending {
	sort.SliceStable(spending, func(i, j int) bool { return spending[i].amount > spending[j].amount })
	total := 0
	for _, item := range spending {
		total += item.amount
	}
	for range len(spending) / 20 {
		rest := total - spending[0].amount
		if rest <= 0 || spending[0].amount*days <= rest*10 {
			break
		}
		total, spending = rest, spending[1:]
	}
	return spending
}
