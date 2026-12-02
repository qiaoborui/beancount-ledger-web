package app

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// emptyLedgerImportRequest is a local ledger with no built-in preset: the
// given account and commodity declarations, no operating currency and no
// transactions.
func emptyLedgerImportRequest(t *testing.T, declarations ...string) LocalRequest {
	t.Helper()
	input := localTestRequest(t)
	root := input.WorkspaceRoot
	mustWrite(t, filepath.Join(root, "accounts.bean"), strings.Join(declarations, "\n")+"\n")
	mustWrite(t, filepath.Join(root, "commodities.bean"), "")
	mustWrite(t, filepath.Join(root, "transactions", "2026", "05.bean"), "")
	main := strings.ReplaceAll(string(mustRead(t, filepath.Join(root, "main.bean"))), `option "operating_currency" "CNY"`+"\n", "")
	mustWrite(t, filepath.Join(root, "main.bean"), main)
	input.Path, input.Method = "/api/ledger/imports/preview", "POST"
	input.ImportFile = &LocalImportFile{Name: "alipay.csv", Data: base64.StdEncoding.EncodeToString(alipayCSVFixture())}
	input.Body = json.RawMessage(`{"provider":"alipay"}`)
	return input
}

func TestLocalImportWithoutAnyAccountAsksForOneFirst(t *testing.T) {
	input := emptyLedgerImportRequest(t, "2026-01-01 commodity EUR", "2026-01-01 open Equity:Opening-Balances EUR")
	status, result, err := DispatchLocalRequest(input)
	if status == 200 || status >= 500 {
		t.Fatalf("status=%d err=%v result=%s", status, err, result)
	}
	if !strings.Contains(string(result)+errString(err), "请先在「账户」中添加一个 Assets: 开头的账户") {
		t.Fatalf("missing create-account guidance: err=%v result=%s", err, result)
	}
	if strings.Contains(string(result), "Assets:Bank") {
		t.Fatalf("preview fell back to an account the ledger never opened: %s", result)
	}
}

func TestLocalImportIntoCustomAccountsOfAnEmptyLedgerCommits(t *testing.T) {
	input := emptyLedgerImportRequest(t,
		"2026-01-01 commodity USD",
		"2026-01-01 open Assets:Demo:Checking USD",
		"2026-01-01 open Expenses:Groceries USD",
		"2026-01-01 open Equity:Opening-Balances USD",
	)
	result := localTestDispatch(t, input)
	var preview struct {
		ImportID string        `json:"importId"`
		Entries  []ImportEntry `json:"entries"`
		Warnings []string      `json:"warnings"`
	}
	if err := json.Unmarshal(result, &preview); err != nil {
		t.Fatal(err)
	}
	if len(preview.Entries) != 1 {
		t.Fatalf("entries=%d result=%s", len(preview.Entries), result)
	}
	entry := preview.Entries[0]
	if entry.FundingAccount != "Assets:Demo:Checking" || entry.CategoryAccount != "Expenses:Groceries" || entry.Currency != "USD" {
		t.Fatalf("entry does not use the ledger's own accounts and currency: %#v", entry)
	}
	for _, warning := range preview.Warnings {
		if strings.Contains(warning, "账本中还没有这些账户") {
			t.Fatalf("unexpected missing-account warning: %s", warning)
		}
	}
	stage := filepath.Join(filepath.Dir(filepath.Dir(filepath.Dir(input.WorkspaceRoot))), "staging", "import", "workspace")
	if err := os.CopyFS(stage, os.DirFS(input.WorkspaceRoot)); err != nil {
		t.Fatal(err)
	}
	input.WorkspaceRoot, input.Path, input.Staging, input.ImportFile = stage, "/api/ledger/imports/commit", true, nil
	input.Body, _ = json.Marshal(map[string]any{"importId": preview.ImportID, "provider": "alipay", "entries": preview.Entries})
	localTestDispatch(t, input)
	written := ""
	_ = filepath.WalkDir(stage, func(path string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() && strings.HasSuffix(path, ".bean") {
			written += string(mustRead(t, path))
		}
		return nil
	})
	if !strings.Contains(written, "Assets:Demo:Checking") || !strings.Contains(written, "6.50 USD") {
		t.Fatalf("committed import missing from the ledger:\n%s", written)
	}
}

func TestLocalImportPreviewFlagsCategoryAccountsTheLedgerLacks(t *testing.T) {
	input := emptyLedgerImportRequest(t,
		"2026-01-01 commodity USD",
		"2026-01-01 open Assets:Demo:Checking USD",
	)
	result := localTestDispatch(t, input)
	if !strings.Contains(string(result), "账本中还没有这些账户：Expenses:Other") {
		t.Fatalf("missing-account warning absent: %s", result)
	}
}

func TestLocalDefaultImportCurrencyComesFromTheLedger(t *testing.T) {
	cases := []struct {
		operating   string
		commodities []string
		want        string
	}{
		{"JPY", []string{"CNY"}, "JPY"},
		{"", []string{"AAPL", "CNY", "USD"}, "CNY"},
		{"", []string{"AAPL", "EUR"}, "EUR"},
		{"", []string{"AAPL", "SGD"}, "AAPL"},
	}
	for _, tc := range cases {
		if got, err := localDefaultImportCurrency(tc.operating, tc.commodities); err != nil || got != tc.want {
			t.Fatalf("localDefaultImportCurrency(%q, %v) = %q, %v; want %q", tc.operating, tc.commodities, got, err, tc.want)
		}
	}
	if _, err := localDefaultImportCurrency("", nil); !errors.Is(err, errImportNeedsAccount) {
		t.Fatalf("a ledger without commodities must ask for one, got %v", err)
	}
}

func errString(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}
