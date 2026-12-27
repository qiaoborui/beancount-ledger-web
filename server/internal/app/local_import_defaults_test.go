package app

import (
	"encoding/base64"
	"encoding/json"
	"errors"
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

func TestLocalImportWithoutAnyAccountLeavesBothSidesToTheUser(t *testing.T) {
	input := emptyLedgerImportRequest(t, "2026-01-01 commodity EUR", "2026-01-01 open Equity:Opening-Balances EUR")
	entry := decodeImportPreview(t, localTestDispatch(t, input)).Entries[0]
	if entry.FundingAccount != unknownFunding || entry.CategoryAccount != unknownExpense || entry.Currency != "EUR" {
		t.Fatalf("entry books to an account nobody chose: %#v", entry)
	}
	if entry.Instrument == "" || len(entry.Metadata) == 0 || entry.Metadata["import-hint-instrument"] != "" {
		t.Fatalf("hints belong beside the metadata: %#v", entry)
	}
}

func TestLocalImportNeedsACurrency(t *testing.T) {
	_, result, err := DispatchLocalRequest(emptyLedgerImportRequest(t))
	if !strings.Contains(string(result)+errString(err), "账本还没有声明币种") {
		t.Fatalf("err=%v result=%s", err, result)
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

type testImportPreview struct {
	ImportID string        `json:"importId"`
	Provider string        `json:"provider"`
	Entries  []ImportEntry `json:"entries"`
	Warnings []string      `json:"warnings"`
}

func decodeImportPreview(t *testing.T, raw []byte) testImportPreview {
	t.Helper()
	var preview testImportPreview
	if err := json.Unmarshal(raw, &preview); err != nil {
		t.Fatal(err)
	}
	if len(preview.Entries) == 0 {
		t.Fatalf("no entries: %s", raw)
	}
	return preview
}

func errString(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}
