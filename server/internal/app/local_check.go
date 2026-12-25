package app

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"sort"
	"strings"
	"time"
)

// Native GET /api/ledger/check: 账本体检, fixed rules over the committed
// ledger that never call a model. It runs when the person opens the page or
// Pilot calls check_ledger, never on a schedule. The findings are facts; the
// App words them.

const (
	localCheckDays = 180
	// maxLocalCheckFindings bounds each kind; Counts still has them all.
	maxLocalCheckFindings = 50
	// A bank books a card payment up to this many days after it was made.
	localCheckDuplicateDays = 3
	// A payee needs this many other entries before one can stand out.
	localCheckUnusualOthers = 5
	// Smaller amounts, in minor units, are never unusual.
	localCheckUnusualMinimum = 50_00
	// How far from its day a period may have been recorded by hand.
	localCheckRecurringDays = 5
)

// Finding kinds, in the order the page lists them.
const (
	checkAssertion     = "assertion"
	checkRecurring     = "recurring"
	checkDuplicate     = "duplicate"
	checkUncategorized = "uncategorized"
	checkUnusual       = "unusual"
)

var localCheckKinds = []string{checkAssertion, checkRecurring, checkDuplicate, checkUncategorized, checkUnusual}

// LocalCheckFinding is one problem. ID is a fingerprint of its content, so a
// finding the person dismissed stays dismissed when lines move.
type LocalCheckFinding struct {
	ID       string `json:"id"`
	Kind     string `json:"kind"`
	Date     string `json:"date"`
	Account  string `json:"account"`
	Currency string `json:"currency"`
	// Amount is the asserted balance, the duplicated amount, the unusual
	// expense or the rule's amount, in minor units.
	Amount int `json:"amount"`
	// Compared is what the book has for a failed assertion, and what the
	// payee usually costs for an unusual amount.
	Compared int `json:"compared"`
	// Transactions are the entries the finding is about; for a recurring
	// entry, ones that may already record it.
	Transactions []Transaction  `json:"transactions"`
	Rule         *RecurringRule `json:"rule,omitempty"`
	// Periods are the days a recurring entry is waiting to be recorded for.
	Periods []string `json:"periods,omitempty"`
}

// LocalCheckReport is everything one run found.
type LocalCheckReport struct {
	Today string `json:"today"`
	// Since is the first day the transaction checks looked at.
	Since string `json:"since"`
	// Checked is how many transactions they looked at.
	Checked  int                 `json:"checked"`
	Findings []LocalCheckFinding `json:"findings"`
	// Counts is how many of each kind there are, also beyond the listed ones.
	Counts map[string]int `json:"counts"`
}

func localCheckResponse(cfg Config, snapshot *LedgerSnapshot, query map[string]string) (int, json.RawMessage, error) {
	for key := range query {
		if key != "today" {
			return http.StatusBadRequest, nil, errors.New("unsupported check query parameter")
		}
	}
	if !validDay(query["today"]) {
		return http.StatusBadRequest, nil, errors.New("invalid check date")
	}
	if snapshot == nil {
		return http.StatusInternalServerError, nil, errors.New("missing check snapshot")
	}
	report, err := buildLocalCheck(cfg, snapshot, query["today"])
	if err != nil {
		return http.StatusInternalServerError, nil, err
	}
	raw, err := json.Marshal(report)
	return http.StatusOK, raw, err
}

func buildLocalCheck(cfg Config, snapshot *LedgerSnapshot, today string) (LocalCheckReport, error) {
	day, err := time.Parse(time.DateOnly, today)
	if err != nil {
		return LocalCheckReport{}, err
	}
	rules, err := localRecurringRules(cfg)
	if err != nil {
		return LocalCheckReport{}, err
	}
	check := localCheck{cfg: cfg, report: LocalCheckReport{Today: today, Since: day.AddDate(0, 0, -localCheckDays).Format(time.DateOnly),
		Findings: []LocalCheckFinding{}, Counts: map[string]int{}}}
	// A year for what a payee usually costs; the newest of it is checked.
	history := day.AddDate(-1, 0, 0).Format(time.DateOnly)
	for _, txn := range snapshot.Transactions {
		if txn.Date >= history && txn.Date <= today {
			check.year = append(check.year, txn)
		}
	}
	sort.SliceStable(check.year, func(i, j int) bool { return check.year[i].Date < check.year[j].Date })
	first := sort.Search(len(check.year), func(i int) bool { return check.year[i].Date >= check.report.Since })
	check.recent = check.year[first:]
	check.report.Checked = len(check.recent)

	check.assertions(snapshot)
	check.recurring(rules)
	check.duplicates()
	check.uncategorized()
	check.unusual()
	check.finish()
	return check.report, nil
}

type localCheck struct {
	cfg          Config
	year, recent []Transaction
	report       LocalCheckReport
}

// add keeps the finding, its transactions named by workspace-relative files.
func (c *localCheck) add(finding LocalCheckFinding, fingerprint ...string) {
	c.report.Counts[finding.Kind]++
	sum := sha256.Sum256([]byte(strings.Join(fingerprint, "\x00")))
	finding.ID = finding.Kind + ":" + hex.EncodeToString(sum[:])[:12]
	transactions := make([]Transaction, 0, len(finding.Transactions))
	for _, txn := range finding.Transactions {
		txn.Source.File = ledgerRelativeSourcePath(c.cfg, txn.Source.File)
		if txn.Postings == nil {
			txn.Postings = []Posting{}
		}
		txn.Entry = nil
		transactions = append(transactions, txn)
	}
	finding.Transactions = transactions
	c.report.Findings = append(c.report.Findings, finding)
}

// finish puts the findings in the page's order, newest first within a kind,
// tells identical ones apart, and keeps the newest of a kind with too many.
func (c *localCheck) finish() {
	findings := c.report.Findings
	sort.SliceStable(findings, func(i, j int) bool {
		a, b := findings[i], findings[j]
		if a.Kind != b.Kind {
			return slices.Index(localCheckKinds, a.Kind) < slices.Index(localCheckKinds, b.Kind)
		}
		if a.Date != b.Date {
			return a.Date > b.Date
		}
		return a.ID < b.ID
	})
	kept, listed, seen := findings[:0], map[string]int{}, map[string]int{}
	for _, finding := range findings {
		if listed[finding.Kind]++; listed[finding.Kind] > maxLocalCheckFindings {
			continue
		}
		if seen[finding.ID]++; seen[finding.ID] > 1 {
			finding.ID += fmt.Sprintf("-%d", seen[finding.ID])
		}
		kept = append(kept, finding)
	}
	c.report.Findings = kept
}

// assertions finds open accounts whose latest balance assertion the book
// does not match.
func (c *localCheck) assertions(snapshot *LedgerSnapshot) {
	for _, status := range AccountStatusIndicators(snapshot.Transactions, snapshot.BalanceAssertions, snapshot.Accounts) {
		if status.Status != "red" || status.AssertionDate == nil || status.AssertionAmount == nil ||
			status.ComputedBalance == nil || status.AssertionCurrency == nil {
			continue
		}
		c.add(LocalCheckFinding{Kind: checkAssertion, Date: *status.AssertionDate, Account: status.Account,
			Currency: *status.AssertionCurrency, Amount: *status.AssertionAmount, Compared: *status.ComputedBalance},
			status.Account, *status.AssertionCurrency, *status.AssertionDate, fmt.Sprint(*status.AssertionAmount), fmt.Sprint(*status.ComputedBalance))
	}
}

// recurring finds rules with periods not recorded yet, with the entries that
// look like the person recorded them another way.
func (c *localCheck) recurring(rules []RecurringRule) {
	for _, rule := range rules {
		periods := rule.Due(c.report.Today)
		if len(periods) == 0 {
			continue
		}
		amount := cents(rule.Amount)
		matches := []Transaction{}
		for _, txn := range c.year {
			if metadataString(txn.Metadata["recurring"]) != "" || len(matches) >= 10 || !recordsRule(txn, rule, amount) {
				continue
			}
			for _, period := range periods {
				if dayDistance(txn.Date, period) <= localCheckRecurringDays {
					matches = append(matches, txn)
					break
				}
			}
		}
		// The fingerprint leaves out later periods: one more coming due is
		// not a new finding.
		c.add(LocalCheckFinding{Kind: checkRecurring, Date: periods[0], Account: rule.To, Currency: rule.Currency,
			Amount: amount, Transactions: matches, Rule: &rule, Periods: periods}, rule.ID, periods[0])
	}
}

func recordsRule(txn Transaction, rule RecurringRule, amount int) bool {
	for _, posting := range txn.Postings {
		if posting.Account == rule.To && posting.Currency == rule.Currency && abs(posting.Amount-amount)*10 <= amount {
			return true
		}
	}
	return false
}

// duplicates finds two entries that move the same amount through the same
// account and look like one purchase recorded twice: the same payee on the
// same day, or within a few days from two sources (a card statement and an
// Alipay bill, or a bill and an entry by hand). Two rides at one price on one
// day carry two order numbers when they were imported, and stay out.
func (c *localCheck) duplicates() {
	type leg struct {
		account, currency string
		amount            int
	}
	legs := map[leg][]int{}
	order := []leg{}
	for index, txn := range c.recent {
		seen := map[leg]bool{}
		for _, posting := range txn.Postings {
			key := leg{posting.Account, posting.Currency, posting.Amount}
			if !fundingAccount(posting.Account) || posting.Amount == 0 || seen[key] {
				continue
			}
			seen[key] = true
			if legs[key] == nil {
				order = append(order, key)
			}
			legs[key] = append(legs[key], index)
		}
	}
	used := map[int]bool{}
	for _, key := range order {
		indexes := legs[key]
		for i, first := range indexes {
			for _, second := range indexes[i+1:] {
				left, right := c.recent[first], c.recent[second]
				if dayDistance(left.Date, right.Date) > localCheckDuplicateDays {
					break
				}
				if used[first] || used[second] || !recordedTwice(left, right) {
					continue
				}
				// Other entries of this amount around these days make a
				// match across payees a coincidence.
				if normalizedPayee(left) != normalizedPayee(right) && c.countNear(indexes, left.Date) > 2 {
					continue
				}
				used[first], used[second] = true, true
				keys := []string{transactionKey(left), transactionKey(right)}
				sort.Strings(keys)
				c.add(LocalCheckFinding{Kind: checkDuplicate, Date: right.Date, Account: key.account, Currency: key.currency,
					Amount: key.amount, Transactions: []Transaction{left, right}}, keys...)
			}
		}
	}
}

func (c *localCheck) countNear(indexes []int, date string) int {
	count := 0
	for _, index := range indexes {
		if dayDistance(c.recent[index].Date, date) <= localCheckDuplicateDays {
			count++
		}
	}
	return count
}

func recordedTwice(left, right Transaction) bool {
	if sharesLink(left, right) {
		return false
	}
	order := func(txn Transaction) string { return metadataString(txn.Metadata["orderId"]) }
	source := func(txn Transaction) string { return metadataString(txn.Metadata["source"]) }
	if source(left) != source(right) {
		return true
	}
	if a, b := order(left), order(right); a != "" && b != "" && a != b {
		return false
	}
	payee := normalizedPayee(left)
	return left.Date == right.Date && payee != "" && payee == normalizedPayee(right)
}

// uncategorized finds entries still on a placeholder account.
func (c *localCheck) uncategorized() {
	for index := len(c.recent) - 1; index >= 0; index-- {
		txn := c.recent[index]
		for _, posting := range txn.Postings {
			if name := strings.ToLower(posting.Account); !strings.Contains(name, "unknown") && !strings.Contains(name, "uncategorized") {
				continue
			}
			c.add(LocalCheckFinding{Kind: checkUncategorized, Date: txn.Date, Account: posting.Account, Currency: posting.Currency,
				Amount: posting.Amount, Transactions: []Transaction{txn}}, transactionKey(txn), txn.Source.Hash)
			break
		}
	}
}

// unusual finds an expense far above everything else paid to its payee in a
// year, as a misplaced decimal point is.
func (c *localCheck) unusual() {
	type payeeKey struct{ payee, currency string }
	type expense struct{ index, amount int }
	byPayee := map[payeeKey][]expense{}
	order := []payeeKey{}
	for index, txn := range c.year {
		if strings.TrimSpace(txn.Payee) == "" {
			continue
		}
		totals := map[string]int{}
		for _, posting := range txn.Postings {
			if strings.HasPrefix(posting.Account, "Expenses:") {
				totals[posting.Currency] += posting.Amount
			}
		}
		for currency, amount := range totals {
			if amount <= 0 {
				continue
			}
			key := payeeKey{normalizedPayee(txn), currency}
			if byPayee[key] == nil {
				order = append(order, key)
			}
			byPayee[key] = append(byPayee[key], expense{index, amount})
		}
	}
	for _, key := range order {
		expenses := byPayee[key]
		if len(expenses) <= localCheckUnusualOthers {
			continue
		}
		sort.SliceStable(expenses, func(i, j int) bool { return expenses[i].amount > expenses[j].amount })
		largest, others := expenses[0], make([]int, 0, len(expenses)-1)
		for _, other := range expenses[1:] {
			others = append(others, other.amount)
		}
		typical := medianInt(others)
		txn := c.year[largest.index]
		if txn.Date < c.report.Since || largest.amount < localCheckUnusualMinimum ||
			largest.amount < 3*others[0] || largest.amount < 5*typical {
			continue
		}
		c.add(LocalCheckFinding{Kind: checkUnusual, Date: txn.Date, Account: transactionCategory(txn.Postings), Currency: key.currency,
			Amount: largest.amount, Compared: typical, Transactions: []Transaction{txn}}, transactionKey(txn))
	}
}
