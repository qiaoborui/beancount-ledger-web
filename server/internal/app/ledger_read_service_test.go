package app

import (
	"context"
	"encoding/json"
	"testing"
	"time"
)

type bootstrapIndexPort struct {
	snapshot      *LedgerSnapshot
	snapshotDelay time.Duration
	fullLoads     int64
	liteLoads     int64
}

func (p *bootstrapIndexPort) ActiveRevision(context.Context) (LedgerIndexRevision, bool, error) {
	return LedgerIndexRevision{ID: 1, LedgerVersion: p.snapshot.LedgerVersion}, true, nil
}

func (p *bootstrapIndexPort) ActiveSnapshot(context.Context) (*LedgerSnapshot, bool, error) {
	p.fullLoads++
	time.Sleep(p.snapshotDelay)
	return p.snapshot, true, nil
}

func (p *bootstrapIndexPort) ActiveSnapshotLite(context.Context) (*LedgerSnapshot, bool, error) {
	p.liteLoads++
	time.Sleep(p.snapshotDelay)
	return p.snapshot, true, nil
}

func (*bootstrapIndexPort) TransactionsForRevision(context.Context, int64, string, string) ([]Transaction, error) {
	return nil, nil
}

func (*bootstrapIndexPort) BalancesForRevision(context.Context, int64) (map[string]int, []BalanceAssertion, error) {
	return nil, nil, nil
}

func TestLedgerReadServiceTransactionsRespectSensitiveUnlock(t *testing.T) {
	service := NewLedgerReadService(NewLedgerCache(testLedger(t)))

	locked, err := service.Transactions("2026-05-01", "2026-06-01", false, "")
	if err != nil {
		t.Fatal(err)
	}
	lockedTxns := locked.Transactions
	if len(lockedTxns) != 1 || lockedTxns[0].Payee != "Cafe" {
		t.Fatalf("locked transaction feed should hide income transactions: %#v", lockedTxns)
	}
	if lockedTxns[0].Entry != nil {
		t.Fatalf("locked transaction feed should hide editable source fields: %#v", lockedTxns[0].Entry)
	}
	if locked.Start != "2026-05-01" || locked.End != "2026-06-01" || locked.SensitiveUnlocked {
		t.Fatalf("locked transaction query metadata changed: %#v", locked)
	}

	unlocked, err := service.Transactions("2026-05-01", "2026-06-01", true, "")
	if err != nil {
		t.Fatal(err)
	}
	unlockedTxns := unlocked.Transactions
	if len(unlockedTxns) != 2 || unlockedTxns[0].Payee != "Employer" || unlockedTxns[1].Payee != "Cafe" {
		t.Fatalf("unlocked transaction feed should include all transactions newest first: %#v", unlockedTxns)
	}
	if unlockedTxns[0].Entry == nil || unlockedTxns[1].Entry == nil {
		t.Fatalf("unlocked transaction feed should include editable source fields: %#v", unlockedTxns)
	}
	if !unlocked.SensitiveUnlocked {
		t.Fatalf("unlocked transaction query metadata changed: %#v", unlocked)
	}
}

func TestTransactionQueryResultJSONContract(t *testing.T) {
	payload := TransactionQueryResult{
		Start:             "2026-05-01",
		End:               "2026-06-01",
		Transactions:      []Transaction{},
		SensitiveUnlocked: false,
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	want := `{"start":"2026-05-01","end":"2026-06-01","transactions":[],"sensitiveUnlocked":false}`
	if string(raw) != want {
		t.Fatalf("transaction query JSON = %s, want %s", raw, want)
	}
}

func TestSummaryQueryResultJSONContract(t *testing.T) {
	payload := SummaryQueryResult{
		Start:             "2026-05-01",
		End:               "2026-06-01",
		Summary:           Summary{Currency: "CNY", Days: map[string]map[string]int{}, Categories: map[string]int{}},
		Balances:          map[string]int{},
		AccountBalances:   []AccountBalance{},
		NetWorthHistory:   []NetWorthPoint{},
		MonthEndNetWorth:  []NetWorthPoint{},
		CreditCards:       []CreditCardAnalytics{},
		Commodities:       []string{},
		Prices:            []Price{},
		ValuationCurrency: "CNY",
		SensitiveUnlocked: false,
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	want := `{"start":"2026-05-01","end":"2026-06-01","summary":{"currency":"CNY","income":0,"expense":0,"net":0,"days":{},"categories":{}},"comparisons":null,"balances":{},"accountBalances":[],"netWorthHistory":[],"monthEndNetWorth":[],"netWorthWindows":null,"creditCards":[],"commodities":[],"prices":[],"valuationCurrency":"CNY","sensitiveUnlocked":false}`
	if string(raw) != want {
		t.Fatalf("summary query JSON = %s, want %s", raw, want)
	}
}

func TestIncomeStatementQueryResultJSONContract(t *testing.T) {
	payload := IncomeStatementQueryResult{
		Start: "2026-05-01",
		End:   "2026-06-01",
		IncomeStatementResult: IncomeStatementResult{
			Income:             []IncomeStatementNode{},
			Expense:            []IncomeStatementNode{},
			ExpenseAnalytics:   []ExpenseCategoryAnalytics{},
			TopPayees:          []PayeeAnalytics{},
			TopPaymentAccounts: []AccountAnalytics{},
			ValuationCurrency:  "CNY",
		},
		SensitiveUnlocked: false,
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	want := `{"start":"2026-05-01","end":"2026-06-01","income":[],"expense":[],"totalIncome":0,"totalExpense":0,"expenseAnalytics":[],"topPayees":[],"topPaymentAccounts":[],"netIncome":0,"valuationCurrency":"CNY","sensitiveUnlocked":false}`
	if string(raw) != want {
		t.Fatalf("income statement query JSON = %s, want %s", raw, want)
	}
}

func TestBootstrapResultJSONContract(t *testing.T) {
	payload := BootstrapResult{
		Start:               "2026-05-01",
		End:                 "2026-06-01",
		Summary:             Summary{Currency: "CNY", Days: map[string]map[string]int{}, Categories: map[string]int{}},
		Balances:            map[string]int{},
		AccountBalances:     []AccountBalance{},
		NetWorthHistory:     []NetWorthPoint{},
		NetWorthTrend:       []NetWorthPoint{},
		MonthlyExpenseTrend: []MonthlyExpensePoint{},
		MonthEndNetWorth:    []NetWorthPoint{},
		CreditCards:         []CreditCardAnalytics{},
		Investments:         &InvestmentSummary{},
		Transactions:        []Transaction{},
		ReconciliationRows:  []ReconciliationRow{},
		Accounts:            []Account{},
		Commodities:         []string{},
		Prices:              []Price{},
		ValuationCurrency:   "CNY",
		IncomeStatement: IncomeStatementResult{
			Income:             []IncomeStatementNode{},
			Expense:            []IncomeStatementNode{},
			ExpenseAnalytics:   []ExpenseCategoryAnalytics{},
			TopPayees:          []PayeeAnalytics{},
			TopPaymentAccounts: []AccountAnalytics{},
			ValuationCurrency:  "CNY",
		},
		AccountStatuses:   []AccountStatus{},
		LedgerVersion:     LedgerVersion{Version: "version", LatestMtime: 1, FileCount: 2},
		SensitiveUnlocked: false,
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil {
		t.Fatal(err)
	}
	wantFields := []string{
		"start", "end", "summary", "comparisons", "balances", "accountBalances", "netWorthHistory",
		"netWorthTrend", "monthlyExpenseTrend", "monthlyExpenseForecast", "monthEndNetWorth", "netWorthWindows", "creditCards", "investments", "transactions",
		"reconciliationRows", "accounts", "commodities", "prices", "valuationCurrency",
		"incomeStatement", "accountStatuses", "ledgerVersion", "sensitiveUnlocked",
	}
	if len(fields) != len(wantFields) {
		t.Fatalf("bootstrap JSON fields = %d, want %d: %s", len(fields), len(wantFields), raw)
	}
	for _, field := range wantFields {
		if _, ok := fields[field]; !ok {
			t.Fatalf("bootstrap JSON missing %q: %s", field, raw)
		}
	}
	if string(fields["netWorthWindows"]) != "null" || string(fields["monthlyExpenseForecast"]) != "null" || string(fields["reconciliationRows"]) != "[]" || string(fields["sensitiveUnlocked"]) != "false" {
		t.Fatalf("bootstrap JSON empty and privacy semantics changed: %s", raw)
	}
}

func TestReconciliationRowJSONContract(t *testing.T) {
	alias := "现金"
	payload := ReconciliationRow{
		Account:       "Assets:Cash",
		Alias:         &alias,
		Label:         "现金",
		Currency:      "CNY",
		LedgerBalance: 98800,
		Status:        "asserted",
		LastAssertion: &BalanceAssertion{Date: "2026-05-31", Account: "Assets:Cash", Amount: 98800, Currency: "CNY"},
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	want := `{"account":"Assets:Cash","alias":"现金","label":"现金","currency":"CNY","ledgerBalance":98800,"status":"asserted","lastAssertion":{"date":"2026-05-31","account":"Assets:Cash","amount":98800,"currency":"CNY"}}`
	if string(raw) != want {
		t.Fatalf("reconciliation row JSON = %s, want %s", raw, want)
	}
}

func TestLedgerReadServiceBalancesFallsBackToCache(t *testing.T) {
	service := NewLedgerReadService(NewLedgerCache(testLedger(t)))

	balances, assertions, err := service.Balances(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if balances["Assets:Cash"] != 98800 || balances["Expenses:Food"] != 1200 {
		t.Fatalf("unexpected cache balances: %#v", balances)
	}
	if len(assertions) != 0 {
		t.Fatalf("unexpected cache assertions: %#v", assertions)
	}
}

func TestBuildLedgerBootstrapAccountBalancesReflectRange(t *testing.T) {
	snapshot, err := NewLedgerCache(testLedger(t)).Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	payload := BuildLedgerBootstrap(snapshot, "2026-05-02", "2026-06-01", true, "CNY", "2026-06-01")
	var cash *AccountBalance
	for index := range payload.AccountBalances {
		if payload.AccountBalances[index].Account == "Assets:Cash" {
			cash = &payload.AccountBalances[index]
			break
		}
	}
	if cash == nil {
		t.Fatal("Assets:Cash period balance missing")
	}
	if cash.Amount != 98800 || cash.OpeningAmount != -1200 || cash.ClosingAmount != 98800 || cash.PeriodChange != 100000 {
		t.Fatalf("cash period amounts = %#v", cash)
	}
	if cash.OpeningValuation != -1200 || cash.ClosingValuation != 98800 || cash.PeriodValuationChange != 100000 || cash.PeriodValuationMissing {
		t.Fatalf("cash period valuations = %#v", cash)
	}
	if !cash.PeriodAvailable {
		t.Fatalf("cash period projection is not marked available: %#v", cash)
	}
	for _, cached := range snapshot.AccountBalances {
		if cached.OpeningAmount != 0 || cached.ClosingAmount != 0 || cached.PeriodChange != 0 ||
			cached.OpeningValuation != 0 || cached.ClosingValuation != 0 || cached.PeriodValuationChange != 0 ||
			cached.PeriodValuationMissing || cached.PeriodAvailable {
			t.Fatalf("range query mutated cached account balance: %#v", cached)
		}
	}
}

func TestSnapshotAccountBalancesForRangeUsesBoundaryPricesAndKeepsHistoricalZeroAccounts(t *testing.T) {
	snapshot := &LedgerSnapshot{
		Transactions: []Transaction{
			{
				Date: "2026-04-01",
				Postings: []Posting{
					{Account: "Assets:Broker", Amount: 10000, Currency: "USD"},
					{Account: "Equity:Opening", Amount: -10000, Currency: "USD"},
					{Account: "Assets:Broker", Amount: 20000, Currency: "HKD"},
					{Account: "Equity:Opening", Amount: -20000, Currency: "HKD"},
				},
			},
			{
				Date: "2026-07-01",
				Postings: []Posting{
					{Account: "Assets:Broker", Amount: -10000, Currency: "USD"},
					{Account: "Equity:Closing", Amount: 10000, Currency: "USD"},
					{Account: "Assets:Broker", Amount: -20000, Currency: "HKD"},
					{Account: "Equity:Closing", Amount: 20000, Currency: "HKD"},
				},
			},
		},
		Prices: []Price{
			{Date: "2026-04-30", Currency: "USD", Amount: 700, QuoteCurrency: "CNY"},
			{Date: "2026-05-01", Currency: "USD", Amount: 800, QuoteCurrency: "CNY"},
			{Date: "2026-04-30", Currency: "HKD", Amount: 90, QuoteCurrency: "CNY"},
			{Date: "2026-05-01", Currency: "HKD", Amount: 92, QuoteCurrency: "CNY"},
		},
		AccountBalances: []AccountBalance{
			{Account: "Assets:Broker", Currency: "USD", Amount: 0, ValuationCurrency: "CNY", Valuation: 0},
			{Account: "Assets:Broker", Currency: "HKD", Amount: 0, ValuationCurrency: "CNY", Valuation: 0},
		},
	}

	rows := snapshotAccountBalancesForRange(snapshot, "2026-05-01", "2026-06-01", "CNY")
	if len(rows) != 2 {
		t.Fatalf("period rows = %#v, want historical zero-balance account", rows)
	}
	var usd, hkd *AccountBalance
	for index := range rows {
		switch rows[index].Currency {
		case "USD":
			usd = &rows[index]
		case "HKD":
			hkd = &rows[index]
		}
	}
	if usd == nil || hkd == nil {
		t.Fatalf("multi-currency period rows = %#v", rows)
	}
	row := *usd
	if row.Amount != 0 || row.OpeningAmount != 10000 || row.ClosingAmount != 10000 || row.PeriodChange != 0 {
		t.Fatalf("period amounts = %#v", row)
	}
	if row.OpeningValuation != 70000 || row.ClosingValuation != 80000 || row.PeriodValuationChange != 10000 || row.PeriodValuationMissing {
		t.Fatalf("boundary valuations = %#v", row)
	}
	if hkd.OpeningAmount != 20000 || hkd.ClosingAmount != 20000 || hkd.OpeningValuation != 18000 || hkd.ClosingValuation != 18400 {
		t.Fatalf("secondary currency period row = %#v", *hkd)
	}
}

func TestSnapshotAccountBalancesForRangeMarksMissingHistoricalPrices(t *testing.T) {
	snapshot := &LedgerSnapshot{
		Transactions: []Transaction{
			{
				Date: "2026-04-01",
				Postings: []Posting{
					{Account: "Assets:Broker", Amount: 10000, Currency: "USD"},
					{Account: "Equity:Opening", Amount: -10000, Currency: "USD"},
				},
			},
		},
		AccountBalances: []AccountBalance{
			{Account: "Assets:Broker", Currency: "USD", Amount: 10000, ValuationCurrency: "CNY", ValuationMissing: true},
		},
	}

	rows := snapshotAccountBalancesForRange(snapshot, "2026-05-01", "2026-06-01", "CNY")
	if len(rows) != 1 || !rows[0].PeriodValuationMissing {
		t.Fatalf("missing historical valuation = %#v", rows)
	}
}

func TestBuildLedgerTransactionsFromIndexedRangeRespectSensitiveUnlock(t *testing.T) {
	txns := []Transaction{
		{
			Date: "2026-05-31", Payee: "Employer",
			Postings: []Posting{
				{Account: "Assets:Cash", Amount: 100000, Currency: "CNY"},
				{Account: "Income:Salary", Amount: -100000, Currency: "CNY"},
			},
		},
		{
			Date: "2026-05-01", Payee: "Cafe",
			Entry: &LedgerEntry{Kind: "transaction", Metadata: map[string]MetadataValue{"receipt": "private"}},
			Postings: []Posting{
				{Account: "Expenses:Food", Amount: 1200, Currency: "CNY"},
				{Account: "Assets:Cash", Amount: -1200, Currency: "CNY"},
			},
		},
	}

	locked := BuildLedgerTransactionsFromIndexedRange(txns, "2026-05-01", "2026-06-01", false)
	lockedTxns := locked.Transactions
	if len(lockedTxns) != 1 || lockedTxns[0].Payee != "Cafe" {
		t.Fatalf("direct indexed feed should hide income transactions: %#v", lockedTxns)
	}
	if lockedTxns[0].Entry != nil {
		t.Fatalf("direct indexed feed should hide editable source fields: %#v", lockedTxns[0].Entry)
	}

	unlocked := BuildLedgerTransactionsFromIndexedRange(txns, "2026-05-01", "2026-06-01", true)
	unlockedTxns := unlocked.Transactions
	if len(unlockedTxns) != 2 || unlockedTxns[0].Payee != "Employer" || unlockedTxns[1].Payee != "Cafe" {
		t.Fatalf("direct indexed feed should preserve database order: %#v", unlockedTxns)
	}
	if unlockedTxns[1].Entry == nil {
		t.Fatalf("unlocked indexed feed should preserve editable source fields: %#v", unlockedTxns[1])
	}
}

func TestLedgerSnapshotCachesDerivedViews(t *testing.T) {
	cache := NewLedgerCache(testLedger(t))
	snapshot, err := cache.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if snapshot.RawBalances["Assets:Cash"]["CNY"] != 98800 {
		t.Fatalf("raw balances not cached correctly: %#v", snapshot.RawBalances)
	}
	if snapshot.transactionsAsc == nil || snapshot.transactionsDesc == nil {
		t.Fatal("transaction sort views should be prepared with the snapshot")
	}
	if snapshotTransactionsAsc(snapshot).Len() != 2 || snapshotTransactionsAsc(snapshot).At(0).Payee != "Cafe" || snapshotTransactionsAsc(snapshot).At(1).Payee != "Employer" {
		t.Fatalf("ascending transaction cache changed order: %#v", snapshotTransactionsAsc(snapshot))
	}
	if snapshotTransactionsDesc(snapshot).Len() != 2 || snapshotTransactionsDesc(snapshot).At(0).Payee != "Employer" || snapshotTransactionsDesc(snapshot).At(1).Payee != "Cafe" {
		t.Fatalf("descending transaction cache changed order: %#v", snapshotTransactionsDesc(snapshot))
	}
	_, sameDayDesc := sortedTransactionViews([]Transaction{
		{Date: "2026-05-02", Payee: "Second line", Source: TransactionSource{Line: 20}},
		{Date: "2026-05-02", Payee: "First line", Source: TransactionSource{Line: 10}},
	})
	if sameDayDesc.At(0).Payee != "First line" || sameDayDesc.At(1).Payee != "Second line" {
		t.Fatalf("descending cache should keep same-day ledger order: %#v", sameDayDesc)
	}

	payload := BuildLedgerTransactions(snapshot, "2026-05-01", "2026-06-01", false)
	txns := payload.Transactions
	if len(txns) != 1 || txns[0].Payee != "Cafe" {
		t.Fatalf("cached transaction filtering should preserve locked privacy: %#v", txns)
	}
}

func TestLedgerReadServiceSummaryAndIncomeStatementPrivacy(t *testing.T) {
	service := NewLedgerReadService(NewLedgerCache(testLedger(t)))

	locked, err := service.Summary("2026-05-01", "2026-06-01", false, LedgerReadOptions{})
	if err != nil {
		t.Fatal(err)
	}
	lockedSummary := locked.Summary
	if lockedSummary.Income != 0 || lockedSummary.Net != 0 || lockedSummary.Expense != 1200 {
		t.Fatalf("locked summary should hide income while preserving expense: %#v", lockedSummary)
	}
	if balances := locked.Balances; len(balances) != 0 {
		t.Fatalf("locked summary should hide balances: %#v", balances)
	}
	if locked.Start != "2026-05-01" || locked.End != "2026-06-01" || locked.SensitiveUnlocked || locked.NetWorthWindows != nil {
		t.Fatalf("locked summary query metadata changed: %#v", locked)
	}
	unlockedSummary, err := service.Summary("2026-05-01", "2026-06-01", true, LedgerReadOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if !unlockedSummary.SensitiveUnlocked || len(unlockedSummary.Balances) == 0 || unlockedSummary.NetWorthWindows == nil {
		t.Fatalf("unlocked summary query metadata changed: %#v", unlockedSummary)
	}

	lockedIncome, err := service.IncomeStatement("2026-05-01", "2026-06-01", false)
	if err != nil {
		t.Fatal(err)
	}
	if income := lockedIncome.Income; len(income) != 0 {
		t.Fatalf("locked income statement should hide income nodes: %#v", income)
	}
	if lockedIncome.TotalIncome != 0 || lockedIncome.NetIncome != 0 || lockedIncome.TotalExpense != 1200 {
		t.Fatalf("locked income statement totals should hide income: %#v", lockedIncome)
	}
	if lockedIncome.Start != "2026-05-01" || lockedIncome.End != "2026-06-01" || lockedIncome.SensitiveUnlocked {
		t.Fatalf("locked income statement query metadata changed: %#v", lockedIncome)
	}

	unlocked, err := service.IncomeStatement("2026-05-01", "2026-06-01", true)
	if err != nil {
		t.Fatal(err)
	}
	if income := unlocked.Income; len(income) != 1 || income[0].Account != "Income:Salary" {
		t.Fatalf("unlocked income statement should include income nodes: %#v", income)
	}
	if unlocked.TotalIncome != 100000 || unlocked.NetIncome != 98800 || !unlocked.SensitiveUnlocked {
		t.Fatalf("unlocked income statement totals should include income: %#v", unlocked)
	}
}

func TestLedgerBootstrapKeepsNestedIncomeStatementShape(t *testing.T) {
	service := NewLedgerReadService(NewLedgerCache(testLedger(t)))

	bootstrap, err := service.Bootstrap("2026-05-01", "2026-06-01", true, LedgerReadOptions{})
	if err != nil {
		t.Fatal(err)
	}
	incomeStatement := bootstrap.IncomeStatement
	raw, err := json.Marshal(incomeStatement)
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil {
		t.Fatal(err)
	}
	if _, ok := fields["start"]; ok {
		t.Fatalf("nested income statement should not include top-level date fields: %s", raw)
	}
	if incomeStatement.ValuationCurrency != "CNY" {
		t.Fatalf("nested income statement should include valuation currency: %#v", incomeStatement)
	}
	if incomeStatement.TotalIncome != 100000 || incomeStatement.NetIncome != 98800 {
		t.Fatalf("nested income statement totals changed: %#v", incomeStatement)
	}
	if !bootstrap.SensitiveUnlocked || len(bootstrap.Balances) == 0 || len(bootstrap.ReconciliationRows) == 0 || len(bootstrap.AccountStatuses) == 0 {
		t.Fatalf("full unlocked bootstrap fields changed: %#v", bootstrap)
	}

	lite, err := service.BootstrapLite("2026-05-01", "2026-06-01", true, LedgerReadOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if lite.NetWorthWindows != nil || len(lite.ReconciliationRows) != 0 || len(lite.AccountStatuses) != 0 {
		t.Fatalf("lite bootstrap should keep expensive derived fields empty: %#v", lite)
	}

	locked, err := service.Bootstrap("2026-05-01", "2026-06-01", false, LedgerReadOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if locked.SensitiveUnlocked || len(locked.Balances) != 0 || len(locked.ReconciliationRows) != 0 || len(locked.AccountStatuses) != 0 {
		t.Fatalf("locked bootstrap should hide sensitive fields: %#v", locked)
	}
}

func TestLedgerReadServiceBootstrapLoadsOnlyRequiredSnapshot(t *testing.T) {
	snapshot := &LedgerSnapshot{LedgerVersion: LedgerVersion{Version: "test"}}
	prepareLedgerSnapshot(snapshot)

	tests := []struct {
		name          string
		unlocked      bool
		wantFullLoads int64
		wantLiteLoads int64
	}{
		{name: "locked", wantLiteLoads: 1},
		{name: "unlocked", unlocked: true, wantFullLoads: 1},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			index := &bootstrapIndexPort{snapshot: snapshot}
			service := NewLedgerReadServiceWithIndex(nil, index, nil, true)
			if _, err := service.Bootstrap("2026-05-01", "2026-06-01", tt.unlocked, LedgerReadOptions{}); err != nil {
				t.Fatal(err)
			}
			if got := index.fullLoads; got != tt.wantFullLoads {
				t.Fatalf("full snapshot loads = %d, want %d", got, tt.wantFullLoads)
			}
			if got := index.liteLoads; got != tt.wantLiteLoads {
				t.Fatalf("lite snapshot loads = %d, want %d", got, tt.wantLiteLoads)
			}
		})
	}
}

func BenchmarkBuildLedgerTransactionsCached(b *testing.B) {
	snapshot := benchmarkLedgerSnapshot(2000)

	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		payload := BuildLedgerTransactions(snapshot, "2026-05-01", "2026-06-01", true)
		if len(payload.Transactions) != len(snapshot.Transactions) {
			b.Fatal("missing transactions")
		}
	}
}

func BenchmarkBuildLedgerTransactionsFromIndexedRange(b *testing.B) {
	snapshot := benchmarkLedgerSnapshot(2000)
	txns := make([]Transaction, 0, len(snapshot.Transactions))
	for txn := range snapshotTransactionsDesc(snapshot).All() {
		txns = append(txns, txn)
	}

	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		payload := BuildLedgerTransactionsFromIndexedRange(txns, "2026-05-01", "2026-06-01", true)
		if len(payload.Transactions) != len(snapshot.Transactions) {
			b.Fatal("missing transactions")
		}
	}
}

func BenchmarkFilterLedgerTransactionsSortEachCall(b *testing.B) {
	snapshot := benchmarkLedgerSnapshot(2000)

	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		txns := FilterLedgerTransactions(snapshot.Transactions, "2026-05-01", "2026-06-01", true)
		if len(txns) != len(snapshot.Transactions) {
			b.Fatal("missing transactions")
		}
	}
}

func BenchmarkLedgerReadServiceUnlockedBootstrap(b *testing.B) {
	snapshot := &LedgerSnapshot{LedgerVersion: LedgerVersion{Version: "benchmark"}}
	prepareLedgerSnapshot(snapshot)
	// Model a conservative storage round trip so duplicate snapshot loads stay visible.
	const snapshotDelay = time.Millisecond
	var fullLoads, liteLoads int64

	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		index := &bootstrapIndexPort{snapshot: snapshot, snapshotDelay: snapshotDelay}
		service := NewLedgerReadServiceWithIndex(nil, index, nil, true)
		if _, err := service.Bootstrap("2026-05-01", "2026-06-01", true, LedgerReadOptions{}); err != nil {
			b.Fatal(err)
		}
		fullLoads += index.fullLoads
		liteLoads += index.liteLoads
	}
	b.ReportMetric(float64(fullLoads)/float64(b.N), "full-loads/op")
	b.ReportMetric(float64(liteLoads)/float64(b.N), "lite-loads/op")
}

func benchmarkLedgerSnapshot(count int) *LedgerSnapshot {
	snapshot := &LedgerSnapshot{}
	for i := 0; i < count; i++ {
		date := "2026-05-01"
		if i%2 == 0 {
			date = "2026-05-31"
		}
		snapshot.Transactions = append(snapshot.Transactions, Transaction{
			Date:  date,
			Payee: "Cafe",
			Postings: []Posting{
				{Account: "Expenses:Food", Amount: 1200, Currency: "CNY"},
				{Account: "Assets:Cash", Amount: -1200, Currency: "CNY"},
			},
			Source: TransactionSource{Line: i + 1},
		})
	}
	prepareLedgerSnapshot(snapshot)
	return snapshot
}
