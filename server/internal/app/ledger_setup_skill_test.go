package app

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

const ledgerSetupSkill = "../../../.agents/skills/beancount-ledger-setup/scripts/"

func runLedgerSetup(t *testing.T, script string, args ...string) (string, error) {
	t.Helper()
	out, err := exec.Command("python3", append([]string{ledgerSetupSkill + script}, args...)...).CombinedOutput()
	return string(out), err
}

// setupLedger does what the beancount-ledger-setup skill has an assistant do
// with four invented bills, and returns the work folder and the new ledger.
func setupLedger(t *testing.T) (string, string) {
	t.Helper()
	if exec.Command("python3", "-c", "import beancount.loader").Run() != nil {
		if _, err := exec.LookPath("uv"); err != nil {
			t.Skip("python3 with beancount, or uv, is required to build a ledger")
		}
	}
	work := filepath.Join(t.TempDir(), "work")
	bills := "../../../examples/ledger-setup-bills/"
	for _, args := range [][]string{
		{bills + "alipay.csv", "-o", filepath.Join(work, "alipay.csv")},
		{bills + "wechat.csv", "-o", filepath.Join(work, "wechat.csv")},
		{bills + "cmb.csv", "-o", filepath.Join(work, "cmb.csv"), "--instrument", "招商银行储蓄卡(1234)",
			"--date", "交易日期", "--in", "收入", "--out", "支出", "--payee", "交易备注", "--narration", "交易类型"},
		{bills + "card.csv", "-o", filepath.Join(work, "card.csv"), "--instrument", "招商银行信用卡(5678)",
			"--date", "记账日", "--amount", "人民币金额", "--spend-positive", "--payee", "交易摘要"},
	} {
		if out, err := runLedgerSetup(t, "read_bill.py", args...); err != nil {
			t.Fatalf("%v: %v\n%s", args, err, out)
		}
	}
	mustWrite(t, filepath.Join(work, "plan.json"), string(mustRead(t, bills+"plan.json")))
	ledger := filepath.Join(t.TempDir(), "ledger", "generations", "initial", "workspace")
	if out, err := runLedgerSetup(t, "build_ledger.py", filepath.Join(work, "plan.json"), "-o", ledger); err != nil {
		t.Fatalf("build: %v\n%s", err, out)
	}
	return work, ledger
}

func TestLedgerSetupSkillBuildsALedgerTheAppReads(t *testing.T) {
	_, ledger := setupLedger(t)
	runtime := filepath.Join(filepath.Dir(filepath.Dir(filepath.Dir(ledger))), "runtime")
	input := LocalRequest{WorkspaceRoot: ledger, RuntimeRoot: runtime, Method: "GET", Query: map[string]string{"start": "2026-11-01", "end": "2026-12-01", "today": "2026-11-30", "month": "2026-11"}}
	for _, path := range []string{"summary", "dashboard", "balances", "bootstrap", "reconciliation", "investments"} {
		input.Path = "/api/ledger/" + path
		localTestDispatch(t, input)
	}
	if AppLayoutDir(mustRead(t, filepath.Join(ledger, "main.bean"))) != "" {
		t.Error("the app does not take the ledger for one laid out its way")
	}

	// The user's balances, in cents; the bank's own bill puts the balance
	// before its first row at 10000.00, which the opening must meet.
	snapshot, err := NewLedgerCache(Config{LedgerRoot: ledger}).Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	balances := CurrentBalances(snapshot.Transactions)
	for account, want := range map[string]int{
		"Assets:Bank:CMB CNY": 1987000, "Assets:Wallet:WeChat:LingQian CNY": 32050, "Assets:Wallet:Alipay:YuEBao CNY": 200000,
		"Assets:Bank:HSBC USD": 100000, "Liabilities:CreditCard:CMB CNY": -54300,
	} {
		name, currency, _ := strings.Cut(account, " ")
		if got := balances[name][currency]; got != want {
			t.Errorf("%s = %d, want %d", account, got, want)
		}
	}
	if opening := string(mustRead(t, filepath.Join(ledger, "opening.bean"))); !strings.Contains(opening, "Assets:Bank:CMB 10000.00 CNY") {
		t.Errorf("opening balances:\n%s", opening)
	}
	for _, account := range snapshot.Accounts {
		if account.Account == "Liabilities:CreditCard:CMB" && (account.Label != "招行信用卡(5678)" || account.Group != "credit") {
			t.Errorf("credit card = %#v", account)
		}
	}

	// The app knows every row it is given again, and where a new one goes.
	bill := string(mustRead(t, "../../../examples/ledger-setup-bills/wechat.csv"))
	input.Path, input.Method, input.Body = "/api/ledger/imports/preview", "POST", json.RawMessage(`{"provider":""}`)
	input.ImportFile = &LocalImportFile{Name: "wechat.csv", Data: base64.StdEncoding.EncodeToString([]byte(bill +
		"2026-12-01 08:10:11,商户消费,示例咖啡,美式,支出,¥19.00,招商银行(1234),支付成功,42000009\t,w9\t,/\n"))}
	preview := decodeImportPreview(t, localTestDispatch(t, input))
	if len(preview.Entries) != 1 {
		t.Fatalf("imported again: %#v", preview.Entries)
	}
	if entry := preview.Entries[0]; entry.FundingAccount != "Assets:Bank:CMB" || entry.CategoryAccount != "Expenses:Food:Coffee" {
		t.Errorf("new row books to %s and %s", entry.FundingAccount, entry.CategoryAccount)
	}
}

func TestLedgerSetupSkillWritesNothingItIsNotSureOf(t *testing.T) {
	work, ledger := setupLedger(t)
	plan := string(mustRead(t, filepath.Join(work, "plan.json")))
	build := func(content, folder string) (string, error) {
		mustWrite(t, filepath.Join(work, "plan.json"), content)
		return runLedgerSetup(t, "build_ledger.py", filepath.Join(work, "plan.json"), "-o", folder)
	}
	fresh := filepath.Join(t.TempDir(), "fresh")
	out, err := build(strings.Replace(plan, `"零钱"`, `"别的"`, 1), fresh)
	if err == nil || !strings.Contains(out, "零钱（3 笔）没有对应的账户") {
		t.Errorf("a payment method without an account: %v\n%s", err, out)
	}
	if _, err := os.Stat(fresh); err == nil {
		t.Error("a refused plan left a ledger behind")
	}
	// Putting the ledger in a Git repository is not a change to it.
	mustWrite(t, filepath.Join(ledger, ".git", "HEAD"), "ref: refs/heads/main\n")
	if out, err := build(strings.Replace(plan, `"我的账本"`, `"新名字"`, 1), ledger); err != nil {
		t.Errorf("building again: %v\n%s", err, out)
	}
	mustWrite(t, filepath.Join(ledger, "accounts.bean"), "; mine\n")
	if out, err := build(plan, ledger); err == nil || string(mustRead(t, filepath.Join(ledger, "accounts.bean"))) != "; mine\n" {
		t.Errorf("a changed ledger was overwritten: %v\n%s", err, out)
	}
}
