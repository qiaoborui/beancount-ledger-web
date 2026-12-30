package app

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// hiddenAccountLedger hides a card, a fund account and nothing else.
func hiddenAccountLedger(t *testing.T, hide bool) LocalRequest {
	t.Helper()
	mark := ""
	if hide {
		mark = "  hidden: TRUE\n"
	}
	root := filepath.Join(t.TempDir(), "generations", "initial", "workspace")
	if err := os.MkdirAll(root, 0o755); err != nil {
		t.Fatal(err)
	}
	ledger := `option "operating_currency" "CNY"
2026-01-01 commodity FUND
2026-01-01 open Assets:Bank CNY
2026-01-01 open Assets:Fund
` + mark + `2026-01-01 open Assets:Broker
2026-01-01 open Liabilities:Card CNY
` + mark + `2026-01-01 open Expenses:Food CNY
2026-01-01 open Income:Salary CNY
2026-01-01 open Equity:Opening CNY
2026-05-01 price FUND 12.00 CNY

2026-05-01 * "opening"
  Assets:Bank  1000.00 CNY
  Equity:Opening

2026-05-02 * "both sides visible"
  Expenses:Food  30.00 CNY
  Assets:Bank

2026-05-03 * "paid by hidden card" #trip
  Expenses:Food  50.00 CNY
  Liabilities:Card

2026-05-04 * "salary into hidden"
  Assets:Fund  400.00 CNY
  Income:Salary

2026-05-05 * "moved to hidden"
  Assets:Fund  200.00 CNY
  Assets:Bank

2026-05-06 * "hidden buys"
  Assets:Fund  10 FUND {10.00 CNY}
  Assets:Fund  -100.00 CNY

2026-05-07 * "visible buys"
  Assets:Broker  2 FUND {10.00 CNY}
  Assets:Bank  -20.00 CNY

2026-05-08 * "card repaid"
  Liabilities:Card  50.00 CNY
  Assets:Bank
`
	if err := os.WriteFile(filepath.Join(root, "main.bean"), []byte(ledger), 0o644); err != nil {
		t.Fatal(err)
	}
	return LocalRequest{WorkspaceRoot: root, RuntimeRoot: filepath.Join(filepath.Dir(filepath.Dir(filepath.Dir(root))), "runtime")}
}

func localRead(t *testing.T, input LocalRequest, path string, query map[string]string, into any) {
	t.Helper()
	input.Method, input.Path, input.Query = "GET", "/api/ledger/"+path, query
	if err := json.Unmarshal(localTestDispatch(t, input), into); err != nil {
		t.Fatal(err)
	}
}

func TestHiddenAccountsLeavePagesAndStatistics(t *testing.T) {
	input := hiddenAccountLedger(t, true)
	may := map[string]string{"start": "2026-05-01", "end": "2026-06-01"}

	var page struct {
		Bootstrap       BootstrapResult `json:"bootstrap"`
		TransactionPage struct {
			Transactions []Transaction `json:"transactions"`
		} `json:"transactionPage"`
	}
	localRead(t, input, "bootstrap/page", map[string]string{"start": "2026-05-01", "end": "2026-06-01", "today": "2026-05-31", "limit": "50"}, &page)
	if s := page.Bootstrap.Summary; s.Expense != 3000 || s.Income != 0 {
		t.Fatalf("summary counts a hidden account: %+v", s)
	}
	for _, row := range page.Bootstrap.AccountBalances {
		if row.Account == "Assets:Fund" || row.Account == "Liabilities:Card" {
			t.Fatalf("balance of a hidden account: %+v", row)
		}
	}
	// 1000 - 30 - 200 - 20 - 50 in the bank, and 2 FUND at 12.
	if trend := page.Bootstrap.NetWorthTrend; len(trend) == 0 || trend[len(trend)-1].NetWorth != 72400 {
		t.Fatalf("net worth = %+v", trend)
	}
	hidden := 0
	for _, account := range page.Bootstrap.Accounts {
		if account.hidden() {
			hidden++
		}
	}
	if hidden != 2 {
		t.Fatalf("the app cannot list the hidden accounts: %+v", page.Bootstrap.Accounts)
	}
	names := []string{}
	for _, txn := range page.TransactionPage.Transactions {
		names = append(names, txn.Narration)
		if len(txn.Postings) != 2 {
			t.Fatalf("a listed transaction lost a posting: %+v", txn)
		}
	}
	if got := strings.Join(names, ","); got != "card repaid,visible buys,moved to hidden,both sides visible,opening" {
		t.Fatalf("listed: %s", got)
	}

	var totals localTransactionTotals
	localRead(t, input, strings.TrimPrefix(localTotalsPath, "/api/ledger/"), may, &totals)
	if totals.Expense != 1 || totals.Income != 0 || totals.Transfer != 4 || len(totals.Tags) != 0 {
		t.Fatalf("totals: %+v", totals)
	}

	var report HomeReport
	localRead(t, input, "home-report", may, &report)
	if report.Current.KPIs.Expense != 3000 || report.Current.KPIs.Income != 0 {
		t.Fatalf("home report: %+v", report.Current.KPIs)
	}

	var portfolio Portfolio
	localRead(t, input, "portfolio", map[string]string{"today": "2026-05-31", "valuationCurrency": "CNY"}, &portfolio)
	if len(portfolio.Holdings) != 1 || len(portfolio.Holdings[0].Positions) != 1 || portfolio.Holdings[0].Positions[0].Account != "Assets:Broker" {
		t.Fatalf("portfolio: %+v", portfolio.Holdings)
	}

	var budget localBudget
	localRead(t, input, "budget", map[string]string{"date": "2026-05-31", "valuationCurrency": "CNY"}, &budget)
	if len(budget.Unbudgeted) != 1 || budget.Unbudgeted[0].Amount != 3000 {
		t.Fatalf("budget: %+v", budget.Unbudgeted)
	}
}

func TestHiddenAccountStillOpensWhole(t *testing.T) {
	input := hiddenAccountLedger(t, true)
	var page localAccountPage
	localRead(t, input, "accounts/detail/page", map[string]string{"account": "Assets:Fund", "currency": "CNY"}, &page)
	if page.RowCount != 3 || page.Detail.CurrentBalance != 50000 {
		t.Fatalf("hidden account page: %+v", page)
	}
	localRead(t, input, "accounts/detail/page", map[string]string{"account": "Assets:Bank", "currency": "CNY"}, &page)
	if page.Detail.CurrentBalance != 70000 {
		t.Fatalf("a visible account lost a transfer: %+v", page.Detail)
	}
	localRead(t, input, "accounts/detail/page", map[string]string{"account": "Expenses:Food", "currency": "CNY"}, &page)
	if page.RowCount != 1 {
		t.Fatalf("category page counts the hidden card: %+v", page)
	}

	input.Method, input.Path = "POST", "/api/ledger/bql"
	input.Body = json.RawMessage(`{"query":"SELECT account, sum(value) FROM postings WHERE account = 'Assets:Fund' GROUP BY account"}`)
	var result BQLResult
	if err := json.Unmarshal(localTestDispatch(t, input), &result); err != nil || result.RowCount != 1 {
		t.Fatalf("the BQL page must read the whole ledger: %+v %v", result, err)
	}
}

func TestPilotCountsOnlyVisibleAccounts(t *testing.T) {
	session, err := OpenLocalAgentSession(hiddenAccountLedger(t, true), true)
	if err != nil {
		t.Fatal(err)
	}
	for name, arguments := range map[string]string{
		"run_bql":             `{"query":"SELECT account, sum(value) FROM postings GROUP BY account"}`,
		"search_transactions": `{"query":"hidden card"}`,
	} {
		raw, err := session.Execute(t.Context(), name, json.RawMessage(arguments))
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(raw), "Liabilities:Card") {
			t.Fatalf("%s: %s", name, raw)
		}
	}
	accounts, err := session.Execute(t.Context(), "get_accounts", json.RawMessage(`{}`))
	if err != nil || !strings.Contains(string(accounts), "Liabilities:Card") {
		t.Fatalf("get_accounts: %s %v", accounts, err)
	}
	postings, err := session.Postings("2026-05-01", "2026-06-01", []string{"Liabilities:Card"})
	if err != nil || len(postings) != 2 {
		t.Fatalf("a statement is compared with the whole ledger: %+v %v", postings, err)
	}
}

func TestVisibleSnapshotIsTheSnapshotWhenNothingIsHidden(t *testing.T) {
	cfg, err := localConfig(hiddenAccountLedger(t, false))
	if err != nil {
		t.Fatal(err)
	}
	snapshot, err := NewLedgerCache(cfg).Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if visibleSnapshot(snapshot) != snapshot {
		t.Fatal("copied a ledger that hides nothing")
	}
}

func TestAccountOperationHidesAndShows(t *testing.T) {
	yes, no := true, false
	const text = "2026-01-01 open Assets:Fund CNY\n  alias: \"Fund\"\n\n2026-01-01 open Assets:Bank CNY\n"
	update := func(text string, hidden *bool) string {
		t.Helper()
		out, err := updateAccountMetadata(text, AccountOperation{Kind: "update", Account: "Assets:Fund", Hidden: hidden})
		if err != nil {
			t.Fatal(err)
		}
		return out
	}
	hidden := update(text, &yes)
	if hidden != strings.Replace(text, "\"Fund\"\n", "\"Fund\"\n  hidden: TRUE\n", 1) {
		t.Fatalf("hidden: %s", hidden)
	}
	if again := update(hidden, &yes); again != hidden {
		t.Fatalf("hidden twice: %s", again)
	}
	if shown := update(hidden, &no); shown != text {
		t.Fatalf("shown: %s", shown)
	}
	for _, operation := range []AccountOperation{
		{Kind: "update", Date: "2026-01-02", Account: "Expenses:Food", Hidden: &yes},
		{Kind: "disable", Date: "2026-01-02", Account: "Assets:Fund", Hidden: &yes},
	} {
		if operation.Validate() == nil {
			t.Fatalf("accepted %+v", operation)
		}
	}
}
