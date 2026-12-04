package mobilecore

import (
	"encoding/json"
	"fmt"
	"sort"
	"strings"

	"github.com/borui/beancount-ledger-web/server/internal/ledgercore"
)

// ChangeSummaryJSON reports which transactions a ledger change added, removed
// or edited, read from the files' before and after text with the same parser
// every other mobilecore entry point uses. The shell calls it for a change the
// assistant wrote, so the summary under the answer comes from the commit and
// not from what the model says it did.
//
// A transaction that only moved between files, or only changed position in
// one, is not a change. A removed and an added transaction that look like the
// same one edited (same day and merchant, or same day and accounts) are
// reported as one edit.
func ChangeSummaryJSON(requestJSON string) string {
	var request changeSummaryRequestV1
	if diagnostic := decodeRequestJSON(requestJSON, &request); diagnostic != nil {
		return encodeChangeSummary(changeSummaryResponseV1{Operation: "change-summary", Diagnostics: []diagnosticV1{*diagnostic}})
	}
	if request.Version != parseAPIVersion {
		return encodeChangeSummary(changeSummaryResponseV1{Operation: "change-summary", Diagnostics: []diagnosticV1{{
			Code: "request.unsupported_version", Severity: "error", Message: "supported change summary request version is 1"}}})
	}
	result := summarizeChange(request.Files)
	return encodeChangeSummary(changeSummaryResponseV1{Operation: "change-summary", OK: true, Result: &result, Diagnostics: []diagnosticV1{}})
}

const maxSummaryFiles = 64

type changeSummaryRequestV1 struct {
	Version int                   `json:"version"`
	Files   []changeSummaryFileV1 `json:"files"`
}

// changeSummaryFileV1 is one changed file. A nil Before is a file the change
// created, a nil After one it deleted.
type changeSummaryFileV1 struct {
	Path   string  `json:"path"`
	Before *string `json:"before"`
	After  *string `json:"after"`
}

type changeSummaryResponseV1 struct {
	Version     int              `json:"version"`
	Operation   string           `json:"operation"`
	OK          bool             `json:"ok"`
	Result      *changeSummaryV1 `json:"result,omitempty"`
	Diagnostics []diagnosticV1   `json:"diagnostics"`
}

type changeSummaryV1 struct {
	Added    []summaryTransactionV1 `json:"added"`
	Removed  []summaryTransactionV1 `json:"removed"`
	Modified []summaryEditV1        `json:"modified"`
	// Other counts the directives that are not transactions, by kind, such as
	// the accounts a change opened.
	Other []summaryDirectivesV1 `json:"other"`
	// Skipped names the files that could not be read as ledger text.
	Skipped []string `json:"skipped"`
}

type summaryPostingV1 struct {
	Account  string `json:"account"`
	Amount   int    `json:"amount"`
	Currency string `json:"currency,omitempty"`
}

type summaryTransactionV1 struct {
	File      string             `json:"file"`
	Line      int                `json:"line"`
	Date      string             `json:"date"`
	Flag      string             `json:"flag,omitempty"`
	Payee     string             `json:"payee"`
	Narration string             `json:"narration"`
	Tags      []string           `json:"tags,omitempty"`
	Postings  []summaryPostingV1 `json:"postings"`
}

type summaryEditV1 struct {
	Before summaryTransactionV1 `json:"before"`
	After  summaryTransactionV1 `json:"after"`
}

type summaryDirectivesV1 struct {
	Kind    string `json:"kind"`
	Added   int    `json:"added"`
	Removed int    `json:"removed"`
}

func encodeChangeSummary(response changeSummaryResponseV1) string {
	response.Version = parseAPIVersion
	encoded, err := json.Marshal(response)
	if err != nil || len(encoded) > maxResponseBytes {
		return `{"version":1,"operation":"change-summary","ok":false,"diagnostics":[{"code":"summary.response_limit","severity":"error","message":"change summary exceeds supported limits"}]}`
	}
	return string(encoded)
}

type summaryEntry struct {
	transaction summaryTransactionV1
	identity    string
	paired      bool
	matched     bool
}

func summarizeChange(files []changeSummaryFileV1) changeSummaryV1 {
	result := changeSummaryV1{Added: []summaryTransactionV1{}, Removed: []summaryTransactionV1{},
		Modified: []summaryEditV1{}, Other: []summaryDirectivesV1{}, Skipped: []string{}}
	var before, after []*summaryEntry
	otherKinds := map[string]string{}
	otherSeen := map[string]int{}
	for index, file := range files {
		if index >= maxSummaryFiles {
			result.Skipped = append(result.Skipped, file.Path)
			continue
		}
		old, oldOther, oldOK := readSummaryFile(file.Path, file.Before)
		now, nowOther, nowOK := readSummaryFile(file.Path, file.After)
		if !oldOK || !nowOK {
			result.Skipped = append(result.Skipped, file.Path)
			continue
		}
		before = append(before, old...)
		after = append(after, now...)
		for identity, kind := range oldOther {
			otherSeen[identity]--
			otherKinds[identity] = kind
		}
		for identity, kind := range nowOther {
			otherSeen[identity]++
			otherKinds[identity] = kind
		}
	}

	// Identical transactions cancel out, wherever they sit.
	remaining := map[string][]*summaryEntry{}
	for _, entry := range before {
		remaining[entry.identity] = append(remaining[entry.identity], entry)
	}
	var added, removed []*summaryEntry
	for _, entry := range after {
		if queue := remaining[entry.identity]; len(queue) > 0 {
			queue[0].matched = true
			remaining[entry.identity] = queue[1:]
			continue
		}
		added = append(added, entry)
	}
	for _, entry := range before {
		if !entry.matched {
			removed = append(removed, entry)
		}
	}

	// What is left on both sides and looks alike is one edited transaction.
	for _, key := range []func(summaryTransactionV1) string{
		func(t summaryTransactionV1) string {
			return strings.Join([]string{t.Date, t.Payee, t.Narration}, "\x00")
		},
		func(t summaryTransactionV1) string { return t.Date + "\x00" + summaryAccounts(t) },
		func(t summaryTransactionV1) string {
			return strings.Join([]string{t.Payee, t.Narration, summaryAccounts(t)}, "\x00")
		},
	} {
		waiting := map[string][]*summaryEntry{}
		for _, entry := range removed {
			if !entry.paired {
				waiting[key(entry.transaction)] = append(waiting[key(entry.transaction)], entry)
			}
		}
		for _, entry := range added {
			if entry.paired {
				continue
			}
			k := key(entry.transaction)
			if queue := waiting[k]; len(queue) > 0 {
				match := queue[0]
				waiting[k] = queue[1:]
				match.paired, entry.paired = true, true
				result.Modified = append(result.Modified, summaryEditV1{Before: match.transaction, After: entry.transaction})
			}
		}
	}
	for _, entry := range added {
		if !entry.paired {
			result.Added = append(result.Added, entry.transaction)
		}
	}
	for _, entry := range removed {
		if !entry.paired {
			result.Removed = append(result.Removed, entry.transaction)
		}
	}
	sort.SliceStable(result.Modified, func(i, j int) bool { return result.Modified[i].After.Date < result.Modified[j].After.Date })

	counts := map[string]*summaryDirectivesV1{}
	for identity, delta := range otherSeen {
		if delta == 0 {
			continue
		}
		kind := otherKinds[identity]
		if counts[kind] == nil {
			counts[kind] = &summaryDirectivesV1{Kind: kind}
		}
		if delta > 0 {
			counts[kind].Added += delta
		} else {
			counts[kind].Removed -= delta
		}
	}
	for _, directives := range counts {
		result.Other = append(result.Other, *directives)
	}
	sort.Slice(result.Other, func(i, j int) bool { return result.Other[i].Kind < result.Other[j].Kind })
	sort.Strings(result.Skipped)
	return result
}

func summaryAccounts(transaction summaryTransactionV1) string {
	accounts := make([]string, len(transaction.Postings))
	for index, posting := range transaction.Postings {
		accounts[index] = posting.Account
	}
	sort.Strings(accounts)
	return strings.Join(accounts, ",")
}

// readSummaryFile parses one side of a file. A missing side is empty; text the
// parser's limits refuse reports ok=false. Directives other than transactions
// come back keyed by their text, so the same directive in both versions
// cancels out.
func readSummaryFile(path string, text *string) (transactions []*summaryEntry, other map[string]string, ok bool) {
	if text == nil {
		return nil, nil, true
	}
	if len(*text) > maxTextBytes || validateScopeLimits(sourceLines(path, *text)) != nil {
		return nil, nil, false
	}
	other = map[string]string{}
	for _, entry := range ledgercore.ParseText(path, *text).Entries {
		if entry.Kind != "transaction" {
			if entry.Kind == "" || entry.Kind == "include" || entry.Kind == "option" || entry.Kind == "plugin" {
				continue
			}
			other[fmt.Sprint(entry.Kind, "\x00", entry.Date, "\x00", entry.Account, "\x00", entry.Account2, "\x00", entry.Name, "\x00",
				entry.Value, "\x00", entry.Currency, "\x00", entry.Amount, "\x00", entry.Currencies, "\x00", path)] = entry.Kind
			continue
		}
		transaction := summaryTransactionV1{File: path, Line: entry.Line, Date: entry.Date, Flag: entry.Flag, Payee: entry.Payee,
			Narration: entry.Narration, Tags: entry.Tags, Postings: make([]summaryPostingV1, 0, len(entry.Postings))}
		for _, posting := range entry.Postings {
			transaction.Postings = append(transaction.Postings, summaryPostingV1{Account: posting.Account, Amount: posting.Amount, Currency: posting.Currency})
		}
		transactions = append(transactions, &summaryEntry{transaction: transaction, identity: summaryIdentity(transaction)})
	}
	return transactions, other, true
}

func summaryIdentity(transaction summaryTransactionV1) string {
	var builder strings.Builder
	builder.WriteString(transaction.Date + "\x00" + transaction.Flag + "\x00" + transaction.Payee + "\x00" + transaction.Narration)
	tags := append([]string(nil), transaction.Tags...)
	sort.Strings(tags)
	builder.WriteString("\x00" + strings.Join(tags, ","))
	for _, posting := range transaction.Postings {
		builder.WriteString("\x00" + posting.Account + " " + fmt.Sprint(posting.Amount) + " " + posting.Currency)
	}
	return builder.String()
}
