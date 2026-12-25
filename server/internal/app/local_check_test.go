package app

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func checkFor(t *testing.T, snapshot *LedgerSnapshot, recurring string) LocalCheckReport {
	t.Helper()
	root := t.TempDir()
	if recurring != "" {
		if err := os.WriteFile(filepath.Join(root, RecurringFileName), []byte(recurring), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	status, raw, err := localCheckResponse(Config{LedgerRoot: root}, snapshot, map[string]string{"today": "2026-06-30"})
	if err != nil || status != 200 {
		t.Fatalf("status %d: %v", status, err)
	}
	var report LocalCheckReport
	if err := json.Unmarshal(raw, &report); err != nil {
		t.Fatal(err)
	}
	return report
}

func sourced(txn Transaction, source, order string) Transaction {
	txn.Metadata = map[string]MetadataValue{"source": source, "orderId": order}
	return txn
}

func TestCheckFindsAPurchaseRecordedTwice(t *testing.T) {
	cafe := func(date string) Transaction { return expenseTestTxn(date, "Cafe", "Expenses:Food", 3_000) }
	cases := map[string]struct {
		txns  []Transaction
		found int
	}{
		"same day by hand":           {[]Transaction{cafe("2026-06-01"), cafe("2026-06-01")}, 1},
		"next day by hand":           {[]Transaction{cafe("2026-06-01"), cafe("2026-06-02")}, 0},
		"two orders of one source":   {[]Transaction{sourced(cafe("2026-06-01"), "alipay", "1"), sourced(cafe("2026-06-01"), "alipay", "2")}, 0},
		"a bill and a card":          {[]Transaction{sourced(cafe("2026-06-01"), "alipay", "1"), sourced(expenseTestTxn("2026-06-03", "CAFE SG", "Expenses:Food", 3_000), "hsbc", "")}, 1},
		"too far apart":              {[]Transaction{sourced(cafe("2026-06-01"), "alipay", "1"), sourced(cafe("2026-06-09"), "hsbc", "")}, 0},
		"before the window":          {[]Transaction{cafe("2025-10-01"), cafe("2025-10-01")}, 0},
		"after today, not looked at": {[]Transaction{cafe("2026-07-01"), cafe("2026-07-01")}, 0},
	}
	for name, test := range cases {
		report := checkFor(t, &LedgerSnapshot{Transactions: test.txns}, "")
		if report.Counts[checkDuplicate] != test.found {
			t.Errorf("%s: %+v", name, report.Findings)
		}
	}
}

func TestCheckFindsUncategorizedAndUnusualEntries(t *testing.T) {
	txns := []Transaction{expenseTestTxn("2026-06-02", "Shop", "Expenses:Unknown", 1_000)}
	for _, date := range []string{"2026-01-05", "2026-02-05", "2026-03-05", "2026-04-05", "2026-05-05"} {
		txns = append(txns, expenseTestTxn(date, "Metro", "Expenses:Transport", 2_000))
	}
	txns = append(txns, expenseTestTxn("2026-06-05", "Metro", "Expenses:Transport", 200_000))
	report := checkFor(t, &LedgerSnapshot{Transactions: txns}, "")
	if len(report.Findings) != 2 || report.Findings[0].Kind != checkUncategorized || report.Findings[1].Kind != checkUnusual {
		t.Fatalf("findings = %+v", report.Findings)
	}
	unusual := report.Findings[1]
	if unusual.Amount != 200_000 || unusual.Compared != 2_000 || unusual.Account != "Expenses:Transport" {
		t.Fatalf("unusual = %+v", unusual)
	}
	// A rent twice the size of a smaller payee's median is not a slip.
	txns[len(txns)-1] = expenseTestTxn("2026-06-05", "Metro", "Expenses:Transport", 5_000)
	if report := checkFor(t, &LedgerSnapshot{Transactions: txns}, ""); report.Counts[checkUnusual] != 0 {
		t.Fatalf("an ordinary amount was reported: %+v", report.Findings)
	}
}

func TestCheckFindsAFailedAssertion(t *testing.T) {
	snapshot := &LedgerSnapshot{Transactions: []Transaction{expenseTestTxn("2026-06-01", "Cafe", "Expenses:Food", 3_000)},
		Accounts:          []Account{{Account: "Assets:Cash", Active: true}},
		BalanceAssertions: []BalanceAssertion{{Date: "2026-06-10", Account: "Assets:Cash", Amount: -2_000, Currency: "CNY"}}}
	report := checkFor(t, snapshot, "")
	if len(report.Findings) != 1 || report.Findings[0].Amount != -2_000 || report.Findings[0].Compared != -3_000 {
		t.Fatalf("findings = %+v", report.Findings)
	}
	id := report.Findings[0].ID
	if again := checkFor(t, snapshot, ""); again.Findings[0].ID != id {
		t.Fatal("the same finding has another id on the next run")
	}
	snapshot.BalanceAssertions[0].Amount = -3_000
	if report := checkFor(t, snapshot, ""); len(report.Findings) != 0 {
		t.Fatalf("a passing assertion was reported: %+v", report.Findings)
	}
}

func TestCheckFindsRecurringEntriesNotRecorded(t *testing.T) {
	rules := `2026-05-01 custom "recurring" "rent" "房租"
  every: "1 month"
  next: 2026-05-01
  amount: 3500 CNY
  from-account: Assets:Cash
  to-account: Expenses:Rent
`
	byHand := expenseTestTxn("2026-05-02", "房东", "Expenses:Rent", 350_000)
	recorded := expenseTestTxn("2026-06-01", "房东", "Expenses:Rent", 350_000)
	recorded.Metadata = map[string]MetadataValue{"recurring": "rent"}
	report := checkFor(t, &LedgerSnapshot{Transactions: []Transaction{byHand, recorded}}, rules)
	if len(report.Findings) != 1 {
		t.Fatalf("findings = %+v", report.Findings)
	}
	finding := report.Findings[0]
	if len(finding.Periods) != 2 || finding.Rule == nil || finding.Rule.Name != "房租" ||
		len(finding.Transactions) != 1 || finding.Transactions[0].Date != "2026-05-02" {
		t.Fatalf("finding = %+v", finding)
	}
}

func TestCheckRejectsABadQuery(t *testing.T) {
	for _, query := range []map[string]string{{}, {"today": "soon"}, {"today": "2026-06-30", "days": "1"}} {
		if status, _, err := localCheckResponse(Config{}, &LedgerSnapshot{}, query); status != 400 || err == nil {
			t.Fatalf("%v: status %d", query, status)
		}
	}
}
