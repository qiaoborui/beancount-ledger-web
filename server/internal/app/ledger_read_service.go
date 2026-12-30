package app

import (
	"context"
	"errors"
	"strings"
	"sync"
	"time"
)

type LedgerReadService struct {
	cache      *LedgerCache
	indexStore LedgerIndexPort
	indexErr   error
	strict     bool

	mu             sync.Mutex
	cachedVersion  string
	cachedSnapshot *LedgerSnapshot
	cachedFull     bool
	cachedRevision LedgerIndexRevision
	cachedRevAt    time.Time
	metrics        *Metrics
}

func NewLedgerReadService(cache *LedgerCache) *LedgerReadService {
	return &LedgerReadService{cache: cache}
}

func NewLedgerReadServiceWithIndex(cache *LedgerCache, indexStore LedgerIndexPort, indexErr error, strict bool) *LedgerReadService {
	return NewLedgerReadServiceWithIndexAndMetrics(cache, indexStore, indexErr, strict, nil)
}

func NewLedgerReadServiceWithIndexAndMetrics(cache *LedgerCache, indexStore LedgerIndexPort, indexErr error, strict bool, metrics *Metrics) *LedgerReadService {
	return &LedgerReadService{cache: cache, indexStore: indexStore, indexErr: indexErr, strict: strict, metrics: metrics}
}

// revisionCacheTTL controls how often we re-query ActiveRevision.
// The indexer runs every 5 min; a 10s TTL avoids redundant Neon queries.
const revisionCacheTTL = 10 * time.Second

func (s *LedgerReadService) cachedActiveRevision(ctx context.Context) (LedgerIndexRevision, bool, error) {
	s.mu.Lock()
	if time.Since(s.cachedRevAt) < revisionCacheTTL {
		rev := s.cachedRevision
		s.mu.Unlock()
		s.metrics.observeCache(cacheReadModelRevision, cacheResultHit)
		return rev, rev.ID != 0, nil
	}
	s.mu.Unlock()

	s.metrics.observeCache(cacheReadModelRevision, cacheResultMiss)
	started := time.Now()
	rev, ok, err := s.indexStore.ActiveRevision(ctx)
	s.metrics.observeOperation(operationReadModelRevision, operationAvailabilityResult(err, ok), started)
	if err != nil || !ok {
		return rev, ok, err
	}

	s.mu.Lock()
	s.cachedRevision = rev
	s.cachedRevAt = time.Now()
	s.mu.Unlock()
	return rev, true, nil
}

func (s *LedgerReadService) Snapshot(ctx context.Context) (*LedgerSnapshot, error) {
	return s.snapshot(ctx, true)
}

func (s *LedgerReadService) SnapshotLite(ctx context.Context) (*LedgerSnapshot, error) {
	return s.snapshot(ctx, false)
}

func (s *LedgerReadService) snapshot(ctx context.Context, includeBeanPayloads bool) (*LedgerSnapshot, error) {
	if s.indexErr != nil {
		return nil, s.indexErr
	}
	if s.indexStore != nil {
		indexCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
		defer cancel()
		revision, ok, err := s.cachedActiveRevision(indexCtx)
		if err != nil {
			return nil, err
		}
		if !ok {
			if s.strict {
				return nil, ErrLedgerReadModelUnavailable
			}
			return s.cache.Snapshot()
		}
		// Return cached snapshot when version hasn't changed.
		s.mu.Lock()
		if s.cachedSnapshot != nil && s.cachedVersion == revision.LedgerVersion.Version && (!includeBeanPayloads || s.cachedFull) {
			cached := s.cachedSnapshot
			s.mu.Unlock()
			s.metrics.observeCache(cacheReadModelSnapshot, cacheResultHit)
			return cached, nil
		}
		s.mu.Unlock()
		s.metrics.observeCache(cacheReadModelSnapshot, cacheResultMiss)
		// Version changed — reload full snapshot.
		snapCtx, snapCancel := context.WithTimeout(ctx, 30*time.Second)
		defer snapCancel()
		var snapshot *LedgerSnapshot
		var loaded bool
		operation := operationReadModelSnapshotLite
		if includeBeanPayloads {
			operation = operationReadModelSnapshotFull
		}
		started := time.Now()
		if includeBeanPayloads {
			snapshot, loaded, err = s.indexStore.ActiveSnapshot(snapCtx)
		} else {
			snapshot, loaded, err = s.indexStore.ActiveSnapshotLite(snapCtx)
		}
		s.metrics.observeOperation(operation, operationAvailabilityResult(err, loaded), started)
		if err != nil {
			return nil, err
		}
		if loaded {
			s.mu.Lock()
			s.cachedSnapshot = snapshot
			s.cachedVersion = snapshot.Version
			s.cachedFull = includeBeanPayloads
			s.mu.Unlock()
			return snapshot, nil
		}
		if s.strict {
			return nil, ErrLedgerReadModelUnavailable
		}
	}
	if s.strict {
		return nil, ErrLedgerReadModelUnavailable
	}
	return s.cache.Snapshot()
}

func (s *LedgerReadService) Version(ctx context.Context) (LedgerVersion, error) {
	if s.indexErr != nil {
		return LedgerVersion{}, s.indexErr
	}
	if s.indexStore != nil {
		indexCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
		defer cancel()
		revision, ok, err := s.cachedActiveRevision(indexCtx)
		if err != nil {
			return LedgerVersion{}, err
		}
		if ok {
			return revision.LedgerVersion, nil
		}
		if s.strict {
			return LedgerVersion{}, ErrLedgerReadModelUnavailable
		}
	}
	if s.strict {
		return LedgerVersion{}, ErrLedgerReadModelUnavailable
	}
	return s.cache.Version()
}

var ErrLedgerReadModelUnavailable = errors.New("ledger read model has no active revision; run ledger-indexer first")

func (s *LedgerReadService) Bootstrap(start, end string, unlocked bool, options LedgerReadOptions) (BootstrapResult, error) {
	loadSnapshot := s.SnapshotLite
	if unlocked {
		loadSnapshot = s.Snapshot
	}
	snapshot, err := loadSnapshot(context.Background())
	if err != nil {
		return BootstrapResult{}, err
	}
	return BuildLedgerBootstrap(s.counted(snapshot), start, end, unlocked, options.ValuationCurrency, comparisonToday(options.ComparisonDate)), nil
}

func (s *LedgerReadService) BootstrapLite(start, end string, unlocked bool, options LedgerReadOptions) (BootstrapResult, error) {
	snapshot, err := s.SnapshotLite(context.Background())
	if err != nil {
		return BootstrapResult{}, err
	}
	return BuildLedgerBootstrapLite(s.counted(snapshot), start, end, unlocked, options.ValuationCurrency, comparisonToday(options.ComparisonDate)), nil
}

func (s *LedgerReadService) Summary(start, end string, unlocked bool, options LedgerReadOptions) (SummaryQueryResult, error) {
	snapshot, err := s.SnapshotLite(context.Background())
	if err != nil {
		return SummaryQueryResult{}, err
	}
	return BuildLedgerSummary(s.counted(snapshot), start, end, unlocked, options.ValuationCurrency, comparisonToday(options.ComparisonDate)), nil
}

func (s *LedgerReadService) Transactions(start, end string, unlocked bool, rawQuery string) (TransactionQueryResult, error) {
	query, err := ParseTransactionQuery(rawQuery)
	if err != nil {
		return TransactionQueryResult{}, err
	}
	effectiveStart, effectiveEnd := transactionQueryEffectiveRange(start, end, query)
	if s.indexErr != nil {
		return TransactionQueryResult{}, s.indexErr
	}
	if s.indexStore != nil {
		indexCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		revision, ok, err := s.cachedActiveRevision(indexCtx)
		if err != nil {
			return TransactionQueryResult{}, err
		}
		if ok {
			started := time.Now()
			txns, err := s.indexStore.TransactionsForRevision(indexCtx, revision.ID, effectiveStart, effectiveEnd)
			s.metrics.observeOperation(operationReadModelTransactions, operationResult(err), started)
			if err != nil {
				return TransactionQueryResult{}, err
			}
			for index := range txns {
				txns[index].Source.GitSHA = revision.GitSHA
			}
			return BuildLedgerTransactionsFromIndexedRange(txns, effectiveStart, effectiveEnd, unlocked, query), nil
		}
		if s.strict {
			return TransactionQueryResult{}, ErrLedgerReadModelUnavailable
		}
	}
	snapshot, err := s.Snapshot(context.Background())
	if err != nil {
		return TransactionQueryResult{}, err
	}
	return BuildLedgerTransactions(s.counted(snapshot), effectiveStart, effectiveEnd, unlocked, query), nil
}

func (s *LedgerReadService) Balances(ctx context.Context) (map[string]int, []BalanceAssertion, error) {
	if s.indexErr != nil {
		return nil, nil, s.indexErr
	}
	if s.indexStore != nil {
		indexCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
		defer cancel()
		revision, ok, err := s.cachedActiveRevision(indexCtx)
		if err != nil {
			return nil, nil, err
		}
		if ok {
			started := time.Now()
			balances, assertions, err := s.indexStore.BalancesForRevision(indexCtx, revision.ID)
			s.metrics.observeOperation(operationReadModelBalances, operationResult(err), started)
			return balances, assertions, err
		}
		if s.strict {
			return nil, nil, ErrLedgerReadModelUnavailable
		}
	}
	if s.strict {
		return nil, nil, ErrLedgerReadModelUnavailable
	}
	snapshot, err := s.cache.Snapshot()
	if err != nil {
		return nil, nil, err
	}
	return snapshot.Balances, snapshot.BalanceAssertions, nil
}

func firstValuationCurrency(values []string) string {
	if len(values) == 0 {
		return ""
	}
	return values[0]
}

func comparisonToday(value string) string {
	if _, err := time.Parse("2006-01-02", value); err == nil {
		return value
	}
	return time.Now().Format("2006-01-02")
}

func (s *LedgerReadService) IncomeStatement(start, end string, unlocked bool, rawValuationCurrency ...string) (IncomeStatementQueryResult, error) {
	snapshot, err := s.SnapshotLite(context.Background())
	if err != nil {
		return IncomeStatementQueryResult{}, err
	}
	return BuildLedgerIncomeStatement(s.counted(snapshot), start, end, unlocked, firstValuationCurrency(rawValuationCurrency)), nil
}

func BuildLedgerBootstrap(snapshot *LedgerSnapshot, start, end string, unlocked bool, rawValuationCurrency, today string) BootstrapResult {
	return buildLedgerBootstrap(snapshot, start, end, unlocked, rawValuationCurrency, today, true, true, false)
}

// Native bounded bootstrap uses the same complete accounting projections but
// omits the legacy full-range transaction materialization. HTTP callers retain
// the original contract through BuildLedgerBootstrap above.
// includeInvestments is false for the native bootstrap page: its Swift model
// (LedgerBootstrap) has no investment member and the app fetches that detail
// from /api/ledger/investments, so building it only spent the page byte budget.
// The legacy bootstrap keeps including it because the web client reads it.
// scopePrices is true for the native page, which needs only the rates inside the
// visible range plus one anchor per currency pair rather than the whole history.
func buildLedgerBootstrap(snapshot *LedgerSnapshot, start, end string, unlocked bool, rawValuationCurrency, today string, includeTransactions, includeInvestments, scopePrices bool) BootstrapResult {
	valuationCurrency := ValidValuationCurrency(rawValuationCurrency, snapshot.Commodities)
	summary := scopedLedgerSummary(snapshot, start, end, unlocked, valuationCurrency)
	netWorthRows, monthEndRows, windows, creditCards, allNetWorthRows := scopedNetWorthSummary(snapshot, start, end, unlocked, valuationCurrency)
	accountBalances := snapshotAccountBalancesForRange(snapshot, start, end, valuationCurrency)
	reconciliationRows := []ReconciliationRow{}
	accountStatuses := []AccountStatus{}
	investments := InvestmentSummary{}
	if unlocked {
		reconciliationRows = buildReconciliationRows(snapshot, start, end)
		accountStatuses = AccountStatusIndicators(snapshot.Transactions, snapshot.BalanceAssertions, snapshot.Accounts)
		if includeInvestments {
			investments = BuildInvestmentSummaryFromSnapshot(snapshot)
		}
	}
	incomeStatement := buildLedgerIncomeStatementFields(snapshot, start, end, unlocked, valuationCurrency)
	transactions := []Transaction{}
	if includeTransactions {
		transactions = filterLedgerTransactionsDesc(snapshotTransactionsDesc(snapshotWithDrafts(snapshot, unlocked)).listed(snapshot), start, end, unlocked, nil)
	}
	expenseTrend, expenseForecast := monthlyExpenseTrendAndForecast(snapshot, end, today, valuationCurrency)
	return BootstrapResult{
		Start:                  start,
		End:                    end,
		Summary:                summary,
		Comparisons:            buildLedgerPeriodComparisons(snapshot, start, end, unlocked, valuationCurrency, allNetWorthRows, true, today),
		Balances:               statusMap(unlocked, snapshot.Balances),
		AccountBalances:        statusAccountBalances(unlocked, accountBalances),
		NetWorthHistory:        netWorthRows,
		NetWorthTrend:          NetWorthTrendPoints(allNetWorthRows),
		MonthlyExpenseTrend:    expenseTrend,
		MonthlyExpenseForecast: expenseForecast,
		MonthEndNetWorth:       monthEndRows,
		NetWorthWindows:        windows,
		CreditCards:            creditCards,
		Investments:            statusInvestments(unlocked, investments, includeInvestments),
		Transactions:           transactions,
		ReconciliationRows:     reconciliationRows,
		Accounts:               snapshot.everyAccount(),
		Commodities:            snapshot.Commodities,
		Prices:                 bootstrapPrices(snapshot, start, end, scopePrices),
		ValuationCurrency:      valuationCurrency,
		IncomeStatement:        incomeStatement,
		AccountStatuses:        accountStatuses,
		LedgerVersion:          snapshot.LedgerVersion,
		SensitiveUnlocked:      unlocked,
	}
}

func BuildLedgerBootstrapLite(snapshot *LedgerSnapshot, start, end string, unlocked bool, rawValuationCurrency, today string) BootstrapResult {
	valuationCurrency := ValidValuationCurrency(rawValuationCurrency, snapshot.Commodities)
	summary := scopedLedgerSummary(snapshot, start, end, unlocked, valuationCurrency)
	expense, _, _ := ExpenseAnalyticsInCurrency(snapshot.Transactions, start, end, snapshot.Accounts, snapshot.Prices, valuationCurrency)
	incomeStatement := IncomeStatementResult{
		Expense:            []IncomeStatementNode{},
		TotalExpense:       summary.Expense,
		ExpenseAnalytics:   expense,
		TopPayees:          []PayeeAnalytics{},
		TopPaymentAccounts: []AccountAnalytics{},
		Income:             []IncomeStatementNode{},
		TotalIncome:        statusInt(unlocked, summary.Income),
		NetIncome:          statusInt(unlocked, summary.Net),
		ValuationCurrency:  valuationCurrency,
	}
	expenseTrend, expenseForecast := monthlyExpenseTrendAndForecast(snapshot, end, today, valuationCurrency)
	return BootstrapResult{
		Start:                  start,
		End:                    end,
		Summary:                summary,
		Comparisons:            buildLedgerPeriodComparisons(snapshot, start, end, unlocked, valuationCurrency, nil, false, today),
		Balances:               statusMap(unlocked, snapshot.Balances),
		AccountBalances:        statusAccountBalances(unlocked, snapshotAccountBalancesForRange(snapshot, start, end, valuationCurrency)),
		NetWorthHistory:        []NetWorthPoint{},
		NetWorthTrend:          []NetWorthPoint{},
		MonthlyExpenseTrend:    expenseTrend,
		MonthlyExpenseForecast: expenseForecast,
		MonthEndNetWorth:       []NetWorthPoint{},
		NetWorthWindows:        nil,
		CreditCards:            []CreditCardAnalytics{},
		Investments:            &InvestmentSummary{},
		Transactions:           filterLedgerTransactionsDesc(snapshotTransactionsDesc(snapshotWithDrafts(snapshot, unlocked)).listed(snapshot), start, end, unlocked, nil),
		ReconciliationRows:     []ReconciliationRow{},
		Accounts:               snapshot.everyAccount(),
		Commodities:            snapshot.Commodities,
		Prices:                 snapshot.Prices,
		ValuationCurrency:      valuationCurrency,
		IncomeStatement:        incomeStatement,
		AccountStatuses:        []AccountStatus{},
		LedgerVersion:          snapshot.LedgerVersion,
		SensitiveUnlocked:      unlocked,
	}
}

func BuildLedgerSummary(snapshot *LedgerSnapshot, start, end string, unlocked bool, rawValuationCurrency, today string) SummaryQueryResult {
	valuationCurrency := ValidValuationCurrency(rawValuationCurrency, snapshot.Commodities)
	summary := scopedLedgerSummary(snapshot, start, end, unlocked, valuationCurrency)
	netWorthRows, monthEndRows, windows, creditCards, allNetWorthRows := scopedNetWorthSummary(snapshot, start, end, unlocked, valuationCurrency)
	accountBalances := snapshotAccountBalancesForRange(snapshot, start, end, valuationCurrency)
	return SummaryQueryResult{
		Start:             start,
		End:               end,
		Summary:           summary,
		Comparisons:       buildLedgerPeriodComparisons(snapshot, start, end, unlocked, valuationCurrency, allNetWorthRows, true, today),
		Balances:          statusMap(unlocked, snapshot.Balances),
		AccountBalances:   statusAccountBalances(unlocked, accountBalances),
		NetWorthHistory:   netWorthRows,
		MonthEndNetWorth:  monthEndRows,
		NetWorthWindows:   windows,
		CreditCards:       creditCards,
		Commodities:       snapshot.Commodities,
		Prices:            snapshot.Prices,
		ValuationCurrency: valuationCurrency,
		SensitiveUnlocked: unlocked,
	}
}

func BuildLedgerTransactions(snapshot *LedgerSnapshot, start, end string, unlocked bool, query ...*transactionQuery) TransactionQueryResult {
	return TransactionQueryResult{
		Start:             start,
		End:               end,
		Transactions:      filterLedgerTransactionsDesc(snapshotTransactionsDesc(snapshotWithDrafts(snapshot, unlocked)).listed(snapshot), start, end, unlocked, firstTransactionQuery(query)),
		SensitiveUnlocked: unlocked,
	}
}

func BuildLedgerTransactionsFromIndexedRange(txns []Transaction, start, end string, unlocked bool, query ...*transactionQuery) TransactionQueryResult {
	transactions := txns
	if !unlocked {
		transactions = filterSensitiveTransactions(txns)
	}
	transactions = FilterTransactionsByQuery(transactions, firstTransactionQuery(query))
	return TransactionQueryResult{Start: start, End: end, Transactions: transactions, SensitiveUnlocked: unlocked}
}

func BuildLedgerIncomeStatement(snapshot *LedgerSnapshot, start, end string, unlocked bool, rawValuationCurrency ...string) IncomeStatementQueryResult {
	valuationCurrency := ValidValuationCurrency(firstValuationCurrency(rawValuationCurrency), snapshot.Commodities)
	return IncomeStatementQueryResult{
		Start:                 start,
		End:                   end,
		IncomeStatementResult: buildLedgerIncomeStatementFields(snapshot, start, end, unlocked, valuationCurrency),
		SensitiveUnlocked:     unlocked,
	}
}

func buildLedgerIncomeStatementFields(snapshot *LedgerSnapshot, start, end string, unlocked bool, valuationCurrency string) IncomeStatementResult {
	expense, topPayees, topAccounts := ExpenseAnalyticsInCurrency(snapshot.Transactions, start, end, snapshot.Accounts, snapshot.Prices, valuationCurrency)
	allIncomeNodes, expenseNodes, totalIncome, totalExpense, netIncome := IncomeStatementTreeInCurrency(start, end, snapshot.Transactions, snapshot.Prices, valuationCurrency)
	accountMap := snapshotAccountMap(snapshot)
	allIncomeNodes = applyIncomeStatementAccountLabels(allIncomeNodes, accountMap)
	expenseNodes = applyIncomeStatementAccountLabels(expenseNodes, accountMap)
	incomeNodes := []IncomeStatementNode{}
	if unlocked {
		incomeNodes = allIncomeNodes
	}
	return IncomeStatementResult{
		Income:             incomeNodes,
		Expense:            expenseNodes,
		TotalIncome:        statusInt(unlocked, totalIncome),
		TotalExpense:       totalExpense,
		ExpenseAnalytics:   expense,
		TopPayees:          topPayees,
		TopPaymentAccounts: topAccounts,
		NetIncome:          statusInt(unlocked, netIncome),
		ValuationCurrency:  valuationCurrency,
	}
}

func FilterLedgerTransactions(txns []Transaction, start, end string, unlocked bool) []Transaction {
	_, desc := sortedTransactionViews(txns)
	return filterLedgerTransactionsDesc(desc, start, end, unlocked, nil)
}

func filterLedgerTransactionsDesc(txns transactionOrder, start, end string, unlocked bool, query *transactionQuery) []Transaction {
	filtered := make([]Transaction, 0, min(txns.Len(), 256))
	for txn := range txns.All() {
		if txn.Date < start || txn.Date >= end {
			continue
		}
		if !unlocked && transactionHasIncome(txn) {
			continue
		}
		if query != nil && !query.Matches(txn) {
			continue
		}
		if !unlocked {
			txn.Entry = nil
		}
		filtered = append(filtered, txn)
	}
	return filtered
}

func firstTransactionQuery(queries []*transactionQuery) *transactionQuery {
	if len(queries) == 0 {
		return nil
	}
	return queries[0]
}

func filterSensitiveTransactions(txns []Transaction) []Transaction {
	filtered := make([]Transaction, 0, min(len(txns), 256))
	for _, txn := range txns {
		if !transactionHasIncome(txn) {
			txn.Entry = nil
			filtered = append(filtered, txn)
		}
	}
	return filtered
}

func transactionHasIncome(txn Transaction) bool {
	for _, posting := range txn.Postings {
		if strings.HasPrefix(posting.Account, "Income:") {
			return true
		}
	}
	return false
}

func snapshotAccountBalances(snapshot *LedgerSnapshot, valuationCurrency string) []AccountBalance {
	if normalizeValuationCurrency(valuationCurrency) == "CNY" && snapshot.AccountBalances != nil {
		return snapshot.AccountBalances
	}
	return AccountBalanceRowsWithPriceIndex(snapshotRawBalances(snapshot), snapshotPriceIndex(snapshot), "", valuationCurrency)
}

func snapshotAccountBalancesForRange(snapshot *LedgerSnapshot, start, end, valuationCurrency string) []AccountBalance {
	rows := append([]AccountBalance(nil), snapshotAccountBalances(snapshot, valuationCurrency)...)
	openingBalances := accountBalancesBefore(snapshot.Transactions, start)
	closingBalances := accountBalancesBefore(snapshot.Transactions, end)
	priceIndex := snapshotPriceIndex(snapshot)
	openingDate := previousDate(start)
	closingDate := previousDate(end)

	for index := range rows {
		row := &rows[index]
		openingAmount := openingBalances[row.Account][row.Currency]
		closingAmount := closingBalances[row.Account][row.Currency]
		openingValuation, openingOK := priceIndex.Valuation(openingAmount, row.Currency, valuationCurrency, openingDate)
		closingValuation, closingOK := priceIndex.Valuation(closingAmount, row.Currency, valuationCurrency, closingDate)
		if openingAmount == 0 {
			openingValuation, openingOK = 0, true
		}
		if closingAmount == 0 {
			closingValuation, closingOK = 0, true
		}

		row.OpeningAmount = openingAmount
		row.ClosingAmount = closingAmount
		row.PeriodChange = closingAmount - openingAmount
		row.OpeningValuation = openingValuation
		row.ClosingValuation = closingValuation
		row.PeriodValuationChange = closingValuation - openingValuation
		row.PeriodValuationMissing = !openingOK || !closingOK
		row.PeriodAvailable = true
	}
	return rows
}

func accountBalancesBefore(transactions []Transaction, end string) map[string]map[string]int {
	balances := map[string]map[string]int{}
	for _, transaction := range transactions {
		if end != "" && transaction.Date >= end {
			continue
		}
		applyPostingsToBalances(balances, transaction.Postings)
	}
	return balances
}

func previousDate(value string) string {
	date, err := time.Parse("2006-01-02", value)
	if err != nil {
		return value
	}
	return date.AddDate(0, 0, -1).Format("2006-01-02")
}

func scopedLedgerSummary(snapshot *LedgerSnapshot, start, end string, unlocked bool, valuationCurrency string) Summary {
	summary := MonthSummaryWithPriceIndex(start, end, snapshot.Transactions, snapshotPriceIndex(snapshot), valuationCurrency)
	if unlocked {
		return summary
	}
	for day, value := range summary.Days {
		value["income"] = 0
		summary.Days[day] = value
	}
	summary.Income, summary.Net = 0, 0
	return summary
}

func scopedNetWorthSummary(snapshot *LedgerSnapshot, start, end string, unlocked bool, valuationCurrency string) ([]NetWorthPoint, []NetWorthPoint, *NetWorthWindows, []CreditCardAnalytics, []NetWorthPoint) {
	netWorthRows := []NetWorthPoint{}
	monthEndRows := []NetWorthPoint{}
	var windows *NetWorthWindows
	creditCards := []CreditCardAnalytics{}
	if !unlocked {
		return netWorthRows, monthEndRows, windows, creditCards, nil
	}
	allRows := snapshotNetWorthHistory(snapshot, valuationCurrency)
	for _, row := range allRows {
		if row.Date >= start && row.Date < end {
			netWorthRows = append(netWorthRows, row)
		}
	}
	monthEndRows = MonthEndNetWorth(netWorthRows)
	netWorthWindows := NetWorthChangeWindows(allRows)
	windows = &netWorthWindows
	creditCards = creditCardsFromBalances(snapshot.Transactions, snapshotRawBalances(snapshot), snapshot.Balances, snapshot.Accounts, start, end, snapshotPriceIndex(snapshot), valuationCurrency)
	return netWorthRows, monthEndRows, windows, creditCards, allRows
}

func monthlyExpenseTrendAndForecast(snapshot *LedgerSnapshot, end, today, valuationCurrency string) ([]MonthlyExpensePoint, *MonthlyExpenseForecast) {
	priceIndex := snapshotPriceIndex(snapshot)
	trend := MonthlyExpenseTrend(snapshot.Transactions, priceIndex, end, today, valuationCurrency)
	return trend, BuildMonthlyExpenseForecast(snapshot.Transactions, snapshot.BeanEntries, priceIndex, trend, today, valuationCurrency)
}
