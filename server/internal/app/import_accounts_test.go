package app

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func importLedger(t *testing.T, extra ...string) LocalRequest {
	t.Helper()
	return emptyLedgerImportRequest(t, append([]string{
		"2026-01-01 commodity CNY",
		"2026-01-01 open Assets:Wallet:Change CNY",
		`  alias: "零钱"`,
		"2026-01-01 open Assets:Bank:Demo:1234 CNY",
		"2026-01-01 open Assets:Bank:Other CNY",
		"2026-01-01 open Expenses:Food CNY",
		"2026-01-01 open Expenses:Fees CNY",
		"2026-01-01 open Income:Other CNY",
	}, extra...)...)
}

func previewWechat(t *testing.T, input LocalRequest, rows ...[]any) testImportPreview {
	t.Helper()
	input.ImportFile = &LocalImportFile{Name: "wechat.xlsx", Data: base64.StdEncoding.EncodeToString(wechatXLSXFixture(t, rows...))}
	input.Body = json.RawMessage(`{"provider":""}`)
	return decodeImportPreview(t, localTestDispatch(t, input))
}

// commitImported writes the entries as the app does and makes the result the
// ledger the next request reads.
func commitImported(t *testing.T, input *LocalRequest, preview testImportPreview, remembered ...RememberedImportAccount) map[string]any {
	t.Helper()
	stage := filepath.Join(filepath.Dir(filepath.Dir(filepath.Dir(input.WorkspaceRoot))), "staging", preview.ImportID, "workspace")
	if err := os.CopyFS(stage, os.DirFS(input.WorkspaceRoot)); err != nil {
		t.Fatal(err)
	}
	commit := *input
	commit.WorkspaceRoot, commit.Path, commit.Staging, commit.ImportFile = stage, "/api/ledger/imports/commit", true, nil
	commit.Body, _ = json.Marshal(map[string]any{"importId": preview.ImportID, "provider": preview.Provider, "entries": preview.Entries, "rememberedAccounts": remembered})
	var result map[string]any
	if err := json.Unmarshal(localTestDispatch(t, commit), &result); err != nil {
		t.Fatal(err)
	}
	if err := os.RemoveAll(input.WorkspaceRoot); err != nil {
		t.Fatal(err)
	}
	if err := os.CopyFS(input.WorkspaceRoot, os.DirFS(stage)); err != nil {
		t.Fatal(err)
	}
	return result
}

func TestImportWithoutConfigurationUsesWhatTheBillAndLedgerSay(t *testing.T) {
	preview := previewWechat(t, importLedger(t),
		[]any{"2026-01-02 10:00:00", "商户消费", "某餐厅", "午饭", "支出", 28.16, "零钱", "支付成功", "wx1", "m1", "/"},
		[]any{"2026-01-03 10:00:00", "零钱提现", "示例银行", "/", "/", 100.1, "示例银行(1234)", "提现已到账", "wx2", "/", "服务费¥0.10"},
		[]any{"2026-01-04 10:00:00", "商户消费", "某书店", "书", "支出", 30, "别的银行(5678)", "支付成功", "wx3", "m3", "/"},
		[]any{"2026-01-05 10:00:00", "二维码收款", "某人", "/", "收入", 5, "/", "已收钱", "wx4", "/", "/"},
	)
	type sides struct{ category, funding, instrument, amount string }
	var got []sides
	for _, entry := range preview.Entries {
		got = append(got, sides{entry.CategoryAccount, entry.FundingAccount, entry.Instrument, entry.Postings[1].Amount})
	}
	want := []sides{
		{unknownExpense, "Assets:Wallet:Change", "零钱", "-28.16"},
		{"Assets:Bank:Demo:1234", "Assets:Wallet:Change", "零钱", "-100.00"},
		{unknownExpense, "Assets:Wallet:Change", "零钱", "-0.10"},
		{unknownExpense, unknownFunding, "别的银行(5678)", "-30.00"},
		{unknownIncome, "Assets:Wallet:Change", "零钱", "5.00"},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got  %v\nwant %v", got, want)
	}
	if transfer := preview.Entries[1]; transfer.CounterInstrument != "示例银行(1234)" || transfer.CategoryBasis != "card" || transfer.FundingBasis != "name" {
		t.Fatalf("transfer hints = %#v", transfer.importHints)
	}
}

func TestImportRemembersTheChosenAccountAndTheMerchantsCategory(t *testing.T) {
	input := importLedger(t)
	row := func(date, order string) []any {
		return []any{date + " 10:00:00", "商户消费", "某书店", "书", "支出", 30, "别的银行(5678)", "支付成功", order, "/", "/"}
	}
	preview := previewWechat(t, input, row("2026-01-04", "wx1"))
	chooseAccounts(&preview.Entries[0], "Expenses:Food", "Assets:Bank:Other")
	commitImported(t, &input, preview, RememberedImportAccount{Method: "别的银行(5678)", Account: "Assets:Bank:Other"})

	next := previewWechat(t, input, row("2026-02-04", "wx2")).Entries[0]
	if next.FundingAccount != "Assets:Bank:Other" || next.FundingBasis != "" {
		t.Fatalf("the remembered account is not used as chosen: %#v", next)
	}
	if next.CategoryAccount != "Expenses:Food" || next.CategoryBasis != "history" {
		t.Fatalf("the merchant's category is not suggested: %#v", next)
	}
}

func TestImportDropsATransactionAnotherBillBookedOnceItsAccountIsChosen(t *testing.T) {
	input := importLedger(t, `2026-01-04 * "Statement" "card payment"`, "  Expenses:Food 30.00 CNY", "  Assets:Bank:Other -30.00 CNY")
	preview := previewWechat(t, input,
		[]any{"2026-01-04 10:00:00", "商户消费", "某书店", "书", "支出", 30, "别的银行(5678)", "支付成功", "wx1", "/", "/"},
		[]any{"2026-01-05 10:00:00", "商户消费", "某书店", "书", "支出", 31, "别的银行(5678)", "支付成功", "wx2", "/", "/"})
	for index := range preview.Entries {
		chooseAccounts(&preview.Entries[index], "Expenses:Food", "Assets:Bank:Other")
	}
	if result := commitImported(t, &input, preview); result["count"] != 1.0 || result["skippedDuplicateCount"] != 1.0 {
		t.Fatalf("commit = %v", result)
	}
}

func chooseAccounts(entry *ImportEntry, category, funding string) {
	for index := range entry.Postings {
		switch entry.Postings[index].Account {
		case entry.CategoryAccount:
			entry.Postings[index].Account = category
		case entry.FundingAccount:
			entry.Postings[index].Account = funding
		}
	}
	entry.CategoryAccount, entry.FundingAccount = category, funding
}

func TestImportAccountResolver(t *testing.T) {
	alias := func(value string) *string { return &value }
	accounts := []Account{
		{Account: "Assets:Bank:A:1234", Active: true}, {Account: "Assets:Bank:B", Alias: alias("乙银行 5678"), Active: true},
		{Account: "Liabilities:Card:5678", Active: true}, {Account: "Expenses:Food", Active: true},
		{Account: "Expenses:Food:Coffee", Active: true}, {Account: "Expenses:Fun", Active: true}, {Account: "Expenses:Closed"},
	}
	spend := func(date, payee, category string) Transaction {
		return Transaction{Date: date, Payee: payee, Postings: []Posting{{Account: category, Amount: 100}, {Account: "Assets:Bank:A:1234", Amount: -100}}}
	}
	resolver := buildImportAccountResolver(accounts, []Transaction{
		spend("2026-01-01", "Cafe", "Expenses:Food:Coffee"), spend("2026-01-02", "cafe ", "Expenses:Food:Coffee"),
		spend("2026-01-01", "Mall", "Expenses:Food"), spend("2026-01-02", "Mall", "Expenses:Fun"),
		spend("2026-01-02", "Old", "Expenses:Closed"),
	})
	for name, want := range map[string]string{"甲银行(1234)": "Assets:Bank:A:1234", "乙银行(5678)": "", "/": "", "没见过": ""} {
		if got, _ := resolver.instrument(name); got != want {
			t.Errorf("instrument(%s) = %q, want %q", name, got, want)
		}
	}
	for _, tc := range []struct{ payee, hint, want string }{
		{"CAFE", "", "Expenses:Food:Coffee"}, {"Mall", "", ""}, {"Old", "", ""}, {"New", "餐饮美食", "Expenses:Food"}, {"New", "宠物", ""},
	} {
		if got, _ := resolver.category(statementRow{Kind: statementRowExpense, Counterparty: tc.payee, CategoryHint: tc.hint}); got != tc.want {
			t.Errorf("category(%s, %s) = %q, want %q", tc.payee, tc.hint, got, tc.want)
		}
	}
}

// Writing before every account is chosen keeps the entry under a placeholder,
// which the ledger then has open, from any month and in any currency.
func TestImportWritesUndecidedEntriesUnderPlaceholders(t *testing.T) {
	input := importLedger(t)
	preview := previewWechat(t, input, []any{"2026-05-10 12:00:00", "商户消费", "新店", "午餐", "支出", 12, "没见过的卡(9999)", "支付成功", "wx-undecided", "", "/"})
	if len(preview.Entries) != 1 || preview.Entries[0].FundingAccount != unknownFunding {
		t.Fatalf("entries = %#v", preview.Entries)
	}
	if text := commitImported(t, &input, preview)["beanText"].(string); !strings.Contains(text, `2026-05-10 ! "新店"`) {
		t.Fatalf("not flagged for review: %s", text)
	}
	input.Path, input.Method, input.Body, input.ImportFile = "/api/ledger/accounts", "GET", nil, nil
	accounts := string(localTestDispatch(t, input))
	if !strings.Contains(accounts, unknownFunding) || strings.Contains(accounts, unknownTransferOther) {
		t.Fatalf("placeholders opened: %s", accounts)
	}
}
