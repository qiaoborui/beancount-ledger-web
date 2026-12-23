package app

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func documentsFixture(t *testing.T) (LocalRequest, *LocalCanonicalModel) {
	t.Helper()
	input := localTestRequest(t)
	main := `option "title" "x"
option "documents" "documents"
; option "documents" "commented"
option "documents" "../outside"
2026-01-01 open Assets:Cash CNY
2026-01-01 open Expenses:Home CNY
2026-10-18 * "Mover" "Move" ^doc-20261018-1 ^trip
  Expenses:Home  10 CNY
  Assets:Cash
2026-10-19 document Expenses:Home "documents/a.pdf" #moving ^doc-20261018-1 ^trip
`
	if err := os.WriteFile(filepath.Join(input.WorkspaceRoot, "main.bean"), []byte(main), 0o600); err != nil {
		t.Fatal(err)
	}
	posting := func(account, number string) parsedPosting {
		return parsedPosting{Posting: Posting{Account: account}, Quantity: BeanAmount{Number: number, Currency: "CNY"}}
	}
	// As the runtime exports it. The absolute paths are of the stage the
	// model came from, on an earlier app container.
	stage := "/private/var/old/ledger/staging/ABC/workspace/"
	model := &LocalCanonicalModel{Version: 1, Options: map[string]string{}, Entries: []BeanEntry{
		{Kind: "open", Date: "2026-01-01", Account: "Assets:Cash", File: "main.bean", Line: 5},
		{Kind: "open", Date: "2026-01-01", Account: "Expenses:Home", File: "main.bean", Line: 6},
		{Kind: "document", Date: "2026-02-01", Account: "Assets:Cash", File: "main.bean",
			Filename: stage + "documents/Assets/Cash/2026-02-01.found.pdf"},
		{Kind: "transaction", Date: "2026-10-18", Flag: "*", Payee: "Mover", Narration: "Move", File: "main.bean", Line: 7,
			Links:    []string{"doc-20261018-1", "trip"},
			Postings: []parsedPosting{posting("Expenses:Home", "10"), posting("Assets:Cash", "-10")}},
		{Kind: "document", Date: "2026-10-19", Account: "Expenses:Home", File: "main.bean", Line: 10,
			Filename: stage + "documents/a.pdf", Tags: []string{"moving"}, Links: []string{"doc-20261018-1", "trip"}},
	}}
	input.Path, input.Query = "/api/ledger/documents", nil
	return input, model
}

func TestLocalDocumentsRoute(t *testing.T) {
	input, model := documentsFixture(t)
	input.Canonical = model
	var result localDocuments
	raw := localTestDispatch(t, input)
	if err := json.Unmarshal(raw, &result); err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(result.Roots, []string{"documents"}) || !reflect.DeepEqual(result.Accounts, []string{"Assets:Cash", "Expenses:Home"}) {
		t.Fatalf("roots=%v accounts=%v", result.Roots, result.Accounts)
	}
	if len(result.Documents) != 2 {
		t.Fatalf("documents: %s", raw)
	}
	written, found := result.Documents[0], result.Documents[1]
	if written.Path != "documents/a.pdf" || *written.SourceFile != "main.bean" || *written.SourceLine != 10 ||
		!reflect.DeepEqual(written.Tags, []string{"moving"}) || len(written.Transactions) != 1 {
		t.Fatalf("written: %s", raw)
	}
	transaction := written.Transactions[0]
	if transaction.Source.File != "main.bean" || transaction.Source.Line != 7 || transaction.Source.Hash == "" || transaction.Payee != "Mover" {
		t.Fatalf("transaction: %+v", transaction)
	}
	if found.Path != "documents/Assets/Cash/2026-02-01.found.pdf" || found.SourceFile != nil || found.SourceLine != nil ||
		found.Tags == nil || found.Links == nil || found.Transactions == nil {
		t.Fatalf("found: %s", raw)
	}
	// The hash resolves the transaction, as the app checks before a write.
	detail := input
	detail.Path = "/api/ledger/transactions/detail"
	detail.Query = map[string]string{"file": "main.bean", "line": "7", "hash": transaction.Source.Hash}
	localTestDispatch(t, detail)
}

func TestLocalDocumentsRouteRejectsWhatItDoesNotServe(t *testing.T) {
	input, model := documentsFixture(t)
	input.Canonical = model
	staged := input
	staged.Staging = true
	filtered := input
	filtered.Query = map[string]string{"tag": "x"}
	for _, request := range []LocalRequest{staged, filtered} {
		if status, _, err := DispatchLocalRequest(request); status != 400 || err == nil {
			t.Fatalf("accepted: %d %v", status, err)
		}
	}
}

func TestLocalDocumentPath(t *testing.T) {
	for file, want := range map[string]string{
		"/x/generations/A/workspace/docs/a.pdf":             "docs/a.pdf",
		"/x/runtime/agent/A/workspace/docs/a.pdf":           "docs/a.pdf",
		"/x/staging/A/workspace/staging/B/workspace/a.pdf":  "staging/B/workspace/a.pdf",
		"/ledger/docs/a.pdf":                                "docs/a.pdf",
		"/elsewhere/a.pdf":                                  "",
		"/x/generations/A/workspace/../../../../secret.pdf": "",
	} {
		if got, ok := localDocumentPath("/ledger", file); got != want || ok != (want != "") {
			t.Errorf("%s: %q %v", file, got, ok)
		}
	}
}
