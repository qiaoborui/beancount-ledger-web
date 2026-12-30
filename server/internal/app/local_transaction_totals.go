package app

import (
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/http"
	"slices"
	"strings"
	"time"
)

// Totals over a date range, counted here because sending every row of a large
// ledger to Swift only to add it up takes seconds. The rules are those of
// Swift's LocalTransactionScan and LocalEventTagSummaryScan, which still count
// whatever this file refuses (Complete is false): text queries, sums that could
// overflow and lists past the scans' limits.

const (
	localTotalsPath    = "/api/ledger/transactions/totals"
	localEventTagsPath = "/api/ledger/transactions/event-tags"

	localTotalsNameLimit = 10_000
	localTotalsDayLimit  = 16_384
	// Sum of absolute amounts below which no partial sum can overflow.
	localTotalsAmountLimit = 1 << 61

	localEventTagDayLimit  = 1_000
	localEventTagsDayLimit = 40_000
)

type localTransactionTotals struct {
	Revision          string               `json:"revision"`
	Complete          bool                 `json:"complete"`
	SensitiveUnlocked bool                 `json:"sensitiveUnlocked"`
	FullRangeCount    int                  `json:"fullRangeCount"`
	Accounts          []string             `json:"accounts"`
	Tags              []string             `json:"tags"`
	Expense           int                  `json:"expense"`
	Income            int                  `json:"income"`
	Transfer          int                  `json:"transfer"`
	Days              []localTotalsDay     `json:"days"`
	Categories        []*localCategoryRows `json:"categories"`
}

type localTotalsDay struct {
	Date          string `json:"date"`
	Count         int    `json:"count"`
	SignedExpense int    `json:"signedExpense"`
	Income        int    `json:"income"`
	Expense       int    `json:"expense"`
	Transfer      bool   `json:"transfer"`
}

// localCategoryKey mirrors Swift's TransactionCategoryKey. An empty From or To
// of a transfer stands for several accounts.
type localCategoryKey struct {
	Kind    string `json:"kind"`
	Account string `json:"account,omitempty"`
	From    string `json:"from,omitempty"`
	To      string `json:"to,omitempty"`
}

type localCategoryRows struct {
	localCategoryKey
	Count int `json:"count"`
	Total int `json:"total"`
}

// localAmountBudget reports false once sums of the amounts added so far might
// not fit an int.
type localAmountBudget int

func (b *localAmountBudget) add(postings []Posting) bool {
	for i := range postings {
		amount := postings[i].Amount
		if amount >= localTotalsAmountLimit || amount <= -localTotalsAmountLimit {
			return false
		}
		if *b += localAmountBudget(abs(amount)); *b >= localTotalsAmountLimit {
			return false
		}
	}
	return true
}

func localTotalsRange(snapshot *LedgerSnapshot, query map[string]string) (revision, start, end string, err error) {
	start, end = query["start"], query["end"]
	for _, date := range []string{start, end} {
		if _, err := time.Parse("2006-01-02", date); err != nil {
			return "", "", "", errors.New("invalid transaction totals date")
		}
	}
	if start >= end {
		return "", "", "", errors.New("invalid transaction totals range")
	}
	return fmt.Sprintf("%s:%d", snapshot.Version, snapshot.localReadModelID), start, end, nil
}

// eachTransactionDesc calls visit for the range's transactions, newest first,
// until it returns false.
func eachTransactionDesc(snapshot *LedgerSnapshot, start, end string, visit func(*Transaction) bool) bool {
	order := snapshotTransactionsDesc(snapshot).listed(snapshot)
	for i := firstTransactionIndexBefore(order, end); i < order.Len(); i++ {
		index := order.indices[i]
		txn := &order.transactions[index]
		if postings, ok := order.whole[index]; ok {
			row := *txn
			row.Postings = postings
			txn = &row
		}
		if txn.Date < start {
			break
		}
		if !visit(txn) {
			return false
		}
	}
	return true
}

func localTransactionTotalsResponse(snapshot *LedgerSnapshot, query map[string]string) (int, json.RawMessage, error) {
	revision, start, end, err := localTotalsRange(snapshot, query)
	if err != nil {
		return http.StatusBadRequest, nil, err
	}
	kind := query["kind"]
	switch kind {
	case "", "all", "expense", "income", "transfer":
	default:
		return http.StatusBadRequest, nil, errors.New("invalid transaction kind")
	}
	var wantedTags []string
	if raw := query["tags"]; raw != "" {
		if err := json.Unmarshal([]byte(raw), &wantedTags); err != nil {
			return http.StatusBadRequest, nil, errors.New("invalid transaction tags")
		}
	}
	result, ok := countTransactionTotals(snapshot, start, end, kind, query["account"], wantedTags)
	if !ok {
		result = localTransactionTotals{}
	}
	result.Revision, result.Complete, result.SensitiveUnlocked = revision, ok, true
	raw, err := json.Marshal(result)
	return http.StatusOK, raw, err
}

func countTransactionTotals(snapshot *LedgerSnapshot, start, end, kind, account string, wantedTags []string) (localTransactionTotals, bool) {
	result := localTransactionTotals{Days: []localTotalsDay{}, Categories: []*localCategoryRows{}}
	accounts, tags := map[string]bool{}, map[string]bool{}
	categories := map[localCategoryKey]*localCategoryRows{}
	var budget localAmountBudget
	ok := eachTransactionDesc(snapshot, start, end, func(txn *Transaction) bool {
		if !budget.add(txn.Postings) {
			return false
		}
		result.FullRangeCount++
		for i := range txn.Postings {
			if name := txn.Postings[i].Account; !accounts[name] {
				accounts[name] = true
			}
		}
		for _, tag := range txn.Tags {
			if tag != "" && !tags[tag] {
				tags[tag] = true
			}
		}
		if len(accounts) > localTotalsNameLimit || len(tags) > localTotalsNameLimit {
			return false
		}
		if account != "" && !transactionHasAccountPrefix(*txn, account) {
			return true
		}
		if len(wantedTags) > 0 && !slices.ContainsFunc(txn.Tags, func(tag string) bool { return slices.Contains(wantedTags, tag) }) {
			return true
		}
		shown, amount, signedExpense := presentedTransaction(txn.Postings)
		switch shown {
		case "expense":
			result.Expense++
		case "income":
			result.Income++
		default:
			result.Transfer++
		}
		if kind != "" && kind != "all" && kind != shown {
			return true
		}
		key := categoryKeyOf(txn.Postings)
		category := categories[key]
		if category == nil {
			if len(categories) == localTotalsNameLimit {
				return false
			}
			category = &localCategoryRows{localCategoryKey: key}
			categories[key] = category
			result.Categories = append(result.Categories, category)
		}
		category.Count++
		category.Total += amount
		if last := len(result.Days) - 1; last < 0 || result.Days[last].Date != txn.Date {
			if len(result.Days) == localTotalsDayLimit {
				return false
			}
			result.Days = append(result.Days, localTotalsDay{Date: txn.Date})
		}
		day := &result.Days[len(result.Days)-1]
		day.Count++
		day.SignedExpense += signedExpense
		switch shown {
		case "expense":
			day.Expense += amount
		case "income":
			day.Income += amount
		default:
			day.Transfer = true
		}
		return true
	})
	result.Accounts = slices.AppendSeq([]string{}, maps.Keys(accounts))
	result.Tags = slices.AppendSeq([]string{}, maps.Keys(tags))
	return result, ok
}

// presentedTransaction mirrors Swift's TransactionPresentation: the kind and
// the amount a row is listed with. signedExpense is negative for a refund.
func presentedTransaction(postings []Posting) (kind string, amount, signedExpense int) {
	income, largest := 0, 0
	for i := range postings {
		posting := &postings[i]
		largest = max(largest, abs(posting.Amount))
		if strings.HasPrefix(posting.Account, "Expenses:") {
			signedExpense += posting.Amount
		} else if strings.HasPrefix(posting.Account, "Income:") {
			income += posting.Amount
		}
	}
	switch {
	case signedExpense > 0:
		return "expense", signedExpense, signedExpense
	case signedExpense < 0:
		return "income", -signedExpense, signedExpense
	case income > 0:
		return "expense", income, 0
	case income < 0:
		return "income", -income, 0
	default:
		return "transfer", largest, 0
	}
}

func categoryKeyOf(postings []Posting) localCategoryKey {
	category, outgoing, incoming := "", "", ""
	manyOutgoing, manyIncoming, equity := false, false, false
	note := func(name *string, many *bool, account string) {
		if *name == "" {
			*name = account
		} else if *name != account {
			*many = true
		}
	}
	for i := range postings {
		account, amount := postings[i].Account, postings[i].Amount
		if amount == 0 {
			continue
		}
		switch {
		case strings.HasPrefix(account, "Expenses:"), strings.HasPrefix(account, "Income:"):
			multiple := false
			if note(&category, &multiple, account); multiple {
				return localCategoryKey{Kind: "multiple"}
			}
		case strings.HasPrefix(account, "Assets:"), strings.HasPrefix(account, "Liabilities:"):
			if amount < 0 {
				note(&outgoing, &manyOutgoing, account)
			} else {
				note(&incoming, &manyIncoming, account)
			}
		case strings.HasPrefix(account, "Equity:"):
			equity = true
		}
	}
	switch {
	case category != "":
		return localCategoryKey{Kind: "category", Account: category}
	case outgoing != "" && incoming != "":
		if manyOutgoing {
			outgoing = ""
		}
		if manyIncoming {
			incoming = ""
		}
		return localCategoryKey{Kind: "transfer", From: outgoing, To: incoming}
	case equity:
		return localCategoryKey{Kind: "equity"}
	default:
		return localCategoryKey{Kind: "uncategorized"}
	}
}

type localEventTags struct {
	Revision          string           `json:"revision"`
	Complete          bool             `json:"complete"`
	SensitiveUnlocked bool             `json:"sensitiveUnlocked"`
	Tags              []*localEventTag `json:"tags"`
}

type localEventTag struct {
	Tag     string `json:"tag"`
	Count   int    `json:"count"`
	Expense int    `json:"expense"`
	Income  int    `json:"income"`
	// Of the oldest transaction with an expense, like the scan.
	Currency string             `json:"currency"`
	Start    string             `json:"start"`
	End      string             `json:"end"`
	Amounts  []localEventAmount `json:"amounts"`
	Days     []localEventDay    `json:"days"`

	droppedDays bool
}

type localEventDay struct {
	Date    string             `json:"date"`
	Count   int                `json:"count"`
	Amounts []localEventAmount `json:"amounts"`
}

type localEventAmount struct {
	Currency string `json:"currency"`
	Spend    int    `json:"spend"`
	Income   int    `json:"income"`
}

func mergeEventAmounts(into, amounts []localEventAmount) []localEventAmount {
	for _, amount := range amounts {
		at := slices.IndexFunc(into, func(known localEventAmount) bool { return known.Currency == amount.Currency })
		if at < 0 {
			into = append(into, amount)
			continue
		}
		into[at].Spend += amount.Spend
		into[at].Income += amount.Income
	}
	return into
}

func localEventTagsResponse(snapshot *LedgerSnapshot, query map[string]string) (int, json.RawMessage, error) {
	revision, start, end, err := localTotalsRange(snapshot, query)
	if err != nil {
		return http.StatusBadRequest, nil, err
	}
	tags, ok := countEventTags(snapshot, start, end)
	if !ok {
		tags = nil
	}
	raw, err := json.Marshal(localEventTags{Revision: revision, Complete: ok, SensitiveUnlocked: true, Tags: tags})
	return http.StatusOK, raw, err
}

func countEventTags(snapshot *LedgerSnapshot, start, end string) ([]*localEventTag, bool) {
	tags, byName := []*localEventTag{}, map[string]*localEventTag{}
	var budget localAmountBudget
	retainedDays := 0
	var one []localEventAmount
	ok := eachTransactionDesc(snapshot, start, end, func(txn *Transaction) bool {
		if !slices.ContainsFunc(txn.Tags, func(tag string) bool { return tag != "" }) {
			return true
		}
		if !budget.add(txn.Postings) {
			return false
		}
		one = one[:0]
		expense, income, currency := 0, 0, ""
		for i := range txn.Postings {
			posting := &txn.Postings[i]
			amount := localEventAmount{Currency: posting.Currency}
			switch {
			case strings.HasPrefix(posting.Account, "Expenses:"):
				expense += posting.Amount
				amount.Spend = posting.Amount
				if posting.Currency != "" {
					currency = posting.Currency
				}
			case strings.HasPrefix(posting.Account, "Income:"):
				income += posting.Amount
				amount.Income = -posting.Amount
			default:
				continue
			}
			if amount.Currency == "" {
				amount.Currency = "CNY"
			}
			one = mergeEventAmounts(one, []localEventAmount{amount})
		}
		for i, name := range txn.Tags {
			if name == "" || slices.Contains(txn.Tags[:i], name) {
				continue
			}
			tag := byName[name]
			if tag == nil {
				if len(tags) == localTotalsNameLimit {
					return false
				}
				tag = &localEventTag{Tag: name, Currency: "CNY", End: txn.Date, Amounts: []localEventAmount{}, Days: []localEventDay{}}
				byName[name] = tag
				tags = append(tags, tag)
			}
			tag.Count++
			tag.Expense += expense
			tag.Income += max(0, -income)
			tag.Start = txn.Date
			if currency != "" {
				tag.Currency = currency
			}
			tag.Amounts = mergeEventAmounts(tag.Amounts, one)
			if tag.droppedDays {
				continue
			}
			if last := len(tag.Days) - 1; last < 0 || tag.Days[last].Date != txn.Date {
				tag.Days = append(tag.Days, localEventDay{Date: txn.Date, Amounts: []localEventAmount{}})
				retainedDays++
			}
			day := &tag.Days[len(tag.Days)-1]
			day.Count++
			day.Amounts = mergeEventAmounts(day.Amounts, one)
			if len(tag.Days) > localEventTagDayLimit || retainedDays > localEventTagsDayLimit {
				retainedDays -= len(tag.Days)
				tag.Days, tag.droppedDays = []localEventDay{}, true
			}
		}
		return true
	})
	byCurrency := func(a, b localEventAmount) int { return strings.Compare(a.Currency, b.Currency) }
	for _, tag := range tags {
		slices.Reverse(tag.Days)
		slices.SortFunc(tag.Amounts, byCurrency)
		for i := range tag.Days {
			slices.SortFunc(tag.Days[i].Amounts, byCurrency)
		}
	}
	return tags, ok
}
