package mobilecore

import (
	"encoding/json"
	"testing"
)

func summarize(t *testing.T, files ...changeSummaryFileV1) changeSummaryV1 {
	t.Helper()
	request, err := json.Marshal(changeSummaryRequestV1{Version: 1, Files: files})
	if err != nil {
		t.Fatal(err)
	}
	var response changeSummaryResponseV1
	if err := json.Unmarshal([]byte(ChangeSummaryJSON(string(request))), &response); err != nil {
		t.Fatal(err)
	}
	if !response.OK || response.Result == nil {
		t.Fatalf("unexpected response: %#v", response)
	}
	return *response.Result
}

func text(value string) *string { return &value }

const summaryLedger = `2026-01-01 open Assets:Cash CNY
2026-01-01 open Expenses:Food CNY
2026-01-01 open Expenses:Transport CNY

2026-12-01 * "麦当劳" "午餐"
  Expenses:Food  35.00 CNY
  Assets:Cash

`

func TestChangeSummaryListsAddedTransactionsWithCategories(t *testing.T) {
	after := summaryLedger + `2026-12-02 * "滴滴" "打车"
  Expenses:Transport  18.50 CNY
  Assets:Cash

2026-12-03 * "星巴克" "咖啡"
  Expenses:Food  28.00 CNY
  Assets:Cash
`
	got := summarize(t, changeSummaryFileV1{Path: "main.bean", Before: text(summaryLedger), After: text(after)})
	if len(got.Added) != 2 || len(got.Removed) != 0 || len(got.Modified) != 0 {
		t.Fatalf("want 2 added only, got %+v", got)
	}
	first := got.Added[0]
	if first.Date != "2026-12-02" || first.Payee != "滴滴" || first.Postings[0].Account != "Expenses:Transport" || first.Postings[0].Amount != 1850 {
		t.Fatalf("first added = %+v", first)
	}
	if got.Added[1].Postings[0].Account != "Expenses:Food" || got.Added[1].Postings[0].Amount != 2800 {
		t.Fatalf("second added = %+v", got.Added[1])
	}
}

func TestChangeSummaryPairsAnEditedTransaction(t *testing.T) {
	after := `2026-01-01 open Assets:Cash CNY
2026-01-01 open Expenses:Food CNY
2026-01-01 open Expenses:Transport CNY

2026-12-01 * "麦当劳" "午餐"
  Expenses:Transport  35.00 CNY
  Assets:Cash
`
	got := summarize(t, changeSummaryFileV1{Path: "main.bean", Before: text(summaryLedger), After: text(after)})
	if len(got.Modified) != 1 || len(got.Added) != 0 || len(got.Removed) != 0 {
		t.Fatalf("want one edit, got %+v", got)
	}
	edit := got.Modified[0]
	if edit.Before.Postings[0].Account != "Expenses:Food" || edit.After.Postings[0].Account != "Expenses:Transport" {
		t.Fatalf("edit = %+v", edit)
	}
}

func TestChangeSummaryTreatsMovedTransactionsAsUnchanged(t *testing.T) {
	transaction := `2026-12-01 * "麦当劳" "午餐"
  Expenses:Food  35.00 CNY
  Assets:Cash
`
	got := summarize(t,
		changeSummaryFileV1{Path: "a.bean", Before: text(transaction), After: text("")},
		changeSummaryFileV1{Path: "b.bean", Before: nil, After: text(transaction)})
	if len(got.Added)+len(got.Removed)+len(got.Modified) != 0 {
		t.Fatalf("a move is not a change: %+v", got)
	}
}

func TestChangeSummaryReportsRemovalsAndNewFiles(t *testing.T) {
	got := summarize(t,
		changeSummaryFileV1{Path: "main.bean", Before: text(summaryLedger), After: text("2026-01-01 open Assets:Cash CNY\n")},
		changeSummaryFileV1{Path: "2026/new.bean", Before: nil, After: text("2026-12-04 * \"x\"\n  Expenses:Food 1.00 CNY\n  Assets:Cash\n")})
	if len(got.Removed) != 1 || got.Removed[0].Payee != "麦当劳" {
		t.Fatalf("removed = %+v", got.Removed)
	}
	if len(got.Added) != 1 || got.Added[0].File != "2026/new.bean" {
		t.Fatalf("added = %+v", got.Added)
	}
	kinds := map[string]summaryDirectivesV1{}
	for _, other := range got.Other {
		kinds[other.Kind] = other
	}
	if kinds["open"].Removed != 2 {
		t.Fatalf("other = %+v", got.Other)
	}
}

func TestChangeSummaryCountsOpenedAccounts(t *testing.T) {
	after := summaryLedger + "2026-12-02 open Expenses:Pets CNY\n"
	got := summarize(t, changeSummaryFileV1{Path: "main.bean", Before: text(summaryLedger), After: text(after)})
	if len(got.Other) != 1 || got.Other[0].Kind != "open" || got.Other[0].Added != 1 {
		t.Fatalf("other = %+v", got.Other)
	}
}

func TestChangeSummarySkipsTextOverTheLimit(t *testing.T) {
	huge := make([]byte, maxTextBytes+1)
	for index := range huge {
		huge[index] = '\n'
	}
	got := summarize(t, changeSummaryFileV1{Path: "big.bean", Before: text(string(huge)), After: text("")})
	if len(got.Skipped) != 1 || got.Skipped[0] != "big.bean" {
		t.Fatalf("skipped = %+v", got.Skipped)
	}
}

func TestChangeSummaryRejectsABadRequest(t *testing.T) {
	var response changeSummaryResponseV1
	if err := json.Unmarshal([]byte(ChangeSummaryJSON(`{"version":2,"files":[]}`)), &response); err != nil {
		t.Fatal(err)
	}
	if response.OK || len(response.Diagnostics) != 1 {
		t.Fatalf("response = %+v", response)
	}
	if err := json.Unmarshal([]byte(ChangeSummaryJSON(`not json`)), &response); err != nil || response.OK {
		t.Fatalf("response = %+v, err = %v", response, err)
	}
}
