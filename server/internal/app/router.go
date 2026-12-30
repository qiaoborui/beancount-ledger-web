package app

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
)

func (s *Server) ledgerVersion(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	version, err := s.queryPort.Version(c.Request.Context())
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, version)
}

func (s *Server) snapshot(c *gin.Context, sensitive bool) (*LedgerSnapshot, bool) {
	return s.snapshotWithLoader(c, sensitive, s.ledgerSnapshot)
}

func (s *Server) snapshotLite(c *gin.Context, sensitive bool) (*LedgerSnapshot, bool) {
	return s.snapshotWithLoader(c, sensitive, s.ledgerSnapshotLite)
}

func (s *Server) snapshotWithLoader(c *gin.Context, sensitive bool, load func(context.Context) (*LedgerSnapshot, error)) (*LedgerSnapshot, bool) {
	if sensitive {
		if !requireSensitive(c) {
			return nil, false
		}
	} else if !requireAuth(c) {
		return nil, false
	}
	snapshot, err := load(c.Request.Context())
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return nil, false
	}
	return snapshot, true
}

func (s *Server) ledgerBootstrap(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	start, end := parseTimeParams(c)
	unlocked := isSensitiveUnlocked(c)
	isLite := c.Query("lite") == "1"
	options, err := ledgerReadOptions(c)
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	var payload BootstrapResult
	if isLite {
		payload, err = s.queryPort.BootstrapLite(start, end, unlocked, options)
	} else {
		payload, err = s.queryPort.Bootstrap(start, end, unlocked, options)
	}
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, payload)
}

func (s *Server) ledgerEntries(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	snapshot, err := s.ledgerSnapshot(c.Request.Context())
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	result := BeanLoadResultFromEntries(snapshot.BeanEntries, snapshot.BeanErrors)
	if s.cfg.localTransport && s.cfg.localCanonical != nil {
		// The canonical loader consumes source controls while transforming
		// semantic entries. Keep the source-only SDK fields from the raw parse.
		result.OptionsMap = copyStringMap(snapshot.OptionsMap)
		controls := snapshotSourceControls(snapshot)
		result.Plugins = SDKPluginsFromBeanEntries(controls)
		result.Includes = SDKIncludesFromBeanEntries(controls)
		result.Directives = SDKControlEntriesFromBeanEntries(controls)
	}
	c.JSON(http.StatusOK, result)
}

func (s *Server) summary(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	start, end := parseTimeParams(c)
	options, err := ledgerReadOptions(c)
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	payload, err := s.queryPort.Summary(start, end, isSensitiveUnlocked(c), options)
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, payload)
}

func ledgerReadOptions(c *gin.Context) (LedgerReadOptions, error) {
	comparisonDate := c.Query("today")
	if comparisonDate != "" {
		if _, err := time.Parse("2006-01-02", comparisonDate); err != nil {
			return LedgerReadOptions{}, errors.New("invalid today: expected YYYY-MM-DD")
		}
	}
	return LedgerReadOptions{ValuationCurrency: c.Query("valuationCurrency"), ComparisonDate: comparisonDate}, nil
}

func (s *Server) transactions(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	start, end := parseTimeParams(c)
	payload, err := s.queryPort.Transactions(start, end, isSensitiveUnlocked(c), c.Query("q"))
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, payload)
}

func (s *Server) bql(c *gin.Context) {
	if !requireSensitive(c) {
		return
	}
	if !s.limiter.Check(c, "bql.run", 120, time.Minute) {
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, bqlMaxRequestBodyLength)
	var input BQLRequest
	if !bindJSON(c, &input) {
		return
	}
	payload, err := s.queryPort.BQL(c.Request.Context(), input.Query, input.ValuationCurrency)
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, payload)
}

func (s *Server) balances(c *gin.Context) {
	if !requireSensitive(c) {
		return
	}
	if s.queryPort == nil {
		snapshot, err := s.ledgerSnapshotLite(c.Request.Context())
		if err != nil {
			errorJSON(c, http.StatusBadRequest, err)
			return
		}
		c.JSON(http.StatusOK, gin.H{"balances": snapshot.Balances, "assertions": snapshot.BalanceAssertions})
		return
	}
	balances, assertions, err := s.queryPort.Balances(c.Request.Context())
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"balances": balances, "assertions": assertions})
}

func (s *Server) incomeStatement(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	start, end := parseTimeParams(c)
	payload, err := s.queryPort.IncomeStatement(start, end, isSensitiveUnlocked(c), c.Query("valuationCurrency"))
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, payload)
}

func (s *Server) dashboard(c *gin.Context) {
	snapshot, ok := s.snapshotLite(c, true)
	if !ok {
		return
	}
	start, end := parseTimeParams(c)
	filters, err := parseDashboardFilters(c)
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	start, end = transactionQueryEffectiveRange(start, end, filters.query)
	c.JSON(http.StatusOK, BuildDashboardSummaryWithFiltersInCurrency(s.counted(snapshot), start, end, filters, c.Query("valuationCurrency")))
}

func (s *Server) homeReport(c *gin.Context) {
	snapshot, ok := s.snapshot(c, true)
	if !ok {
		return
	}
	start, end := parseTimeParams(c)
	c.JSON(http.StatusOK, BuildHomeReportInCurrency(s.counted(snapshot), start, end, c.Query("valuationCurrency")))
}

func (s *Server) investments(c *gin.Context) {
	snapshot, ok := s.snapshot(c, true)
	if !ok {
		return
	}
	c.JSON(http.StatusOK, BuildInvestmentSummaryFromSnapshot(s.counted(snapshot)))
}

func (s *Server) portfolio(c *gin.Context) {
	snapshot, ok := s.snapshot(c, true)
	if !ok {
		return
	}
	today := c.Query("today")
	if _, err := time.Parse("2006-01-02", today); err != nil {
		today = time.Now().Format("2006-01-02")
	}
	c.JSON(http.StatusOK, BuildPortfolio(s.counted(snapshot), c.Query("valuationCurrency"), today))
}

func parseDashboardFilters(c *gin.Context) (DashboardFilters, error) {
	filters := DashboardFilters{
		Categories: splitDashboardFilterValues(c.Query("category")),
		Accounts:   splitDashboardFilterValues(c.Query("account")),
		Payees:     splitDashboardFilterValues(c.Query("payee")),
		Tags:       splitDashboardFilterValues(c.Query("tag")),
		Types:      splitDashboardFilterValues(c.Query("type")),
		Query:      strings.TrimSpace(c.Query("q")),
	}
	if filters.Query != "" {
		query, err := ParseTransactionQuery(filters.Query)
		if err != nil {
			return DashboardFilters{}, err
		}
		filters.query = query
	}
	if raw := strings.TrimSpace(c.Query("minAmount")); raw != "" {
		value := cents(raw)
		filters.MinAmount = &value
	}
	if raw := strings.TrimSpace(c.Query("maxAmount")); raw != "" {
		value := cents(raw)
		filters.MaxAmount = &value
	}
	return filters, nil
}

func splitDashboardFilterValues(raw string) []string {
	values := []string{}
	for _, value := range strings.Split(raw, ",") {
		trimmed := strings.TrimSpace(value)
		if trimmed != "" {
			values = append(values, trimmed)
		}
	}
	return values
}

func (s *Server) accounts(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	accounts, err := s.accountService.List()
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"accounts": accounts})
}

func (s *Server) appendAccount(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	var input AccountInput
	if !bindJSON(c, &input) {
		return
	}
	account, err := s.accountService.Append(input)
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "account": account})
}

func (s *Server) applyAccountOperations(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	var input AccountOperationsRequest
	if !bindJSON(c, &input) {
		return
	}
	texts, err := s.accountService.ApplyOperations(input.Operations)
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "count": len(input.Operations), "beanTexts": texts})
}

func (s *Server) accountDetail(c *gin.Context) {
	if !requireSensitive(c) {
		return
	}
	detail, err := s.accountService.Detail(c.Query("account"), c.Query("currency"), c.Query("start"), c.Query("end"))
	if errors.Is(err, ErrAccountRequired) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "account is required"})
		return
	}
	if errors.Is(err, ErrAccountNotFound) {
		c.JSON(http.StatusNotFound, gin.H{"error": "account not found"})
		return
	}
	if errors.Is(err, ErrAccountRange) {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, detail)
}

func (s *Server) accountStatus(c *gin.Context) {
	if !requireSensitive(c) {
		return
	}
	statuses, err := s.accountService.Statuses()
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"statuses": statuses})
}

func (s *Server) reconciliation(c *gin.Context) {
	snapshot, ok := s.snapshotLite(c, true)
	if !ok {
		return
	}
	start, end := parseTimeParams(c)
	c.JSON(http.StatusOK, gin.H{"start": start, "end": end, "monthPrefix": start[:7], "rows": buildReconciliationRows(s.counted(snapshot), start, end)})
}

func buildReconciliationRows(snapshot *LedgerSnapshot, start, end string) []ReconciliationRow {
	rows := []ReconciliationRow{}
	for _, account := range snapshot.Accounts {
		if !account.Active || !(strings.HasPrefix(account.Account, "Assets:") || strings.HasPrefix(account.Account, "Liabilities:")) {
			continue
		}
		rows = append(rows, reconciliationRowForAccount(snapshot, account, start, end))
	}
	return rows
}

// Shared by complete legacy rows and the independently bounded native snapshot.
func reconciliationRowForAccount(snapshot *LedgerSnapshot, account Account, start, end string) ReconciliationRow {
	status := "pending"
	var last *BalanceAssertion
	for i := range snapshot.BalanceAssertions {
		assertion := snapshot.BalanceAssertions[i]
		if assertion.Account != account.Account {
			continue
		}
		if last == nil || assertion.Date > last.Date {
			last = &assertion
		}
		if assertion.Date >= start && assertion.Date < end {
			status = "asserted"
		}
	}
	return ReconciliationRow{
		Account:       account.Account,
		Alias:         account.Alias,
		Label:         account.Label,
		Currency:      defaultAccountCurrency(account.Account, account.Currency),
		LedgerBalance: snapshot.Balances[account.Account],
		Status:        status,
		LastAssertion: last,
	}
}

func ledgerWriteErrorStatus(err error) int {
	if errors.Is(err, errAppendIdempotencyConflict) {
		return http.StatusConflict
	}
	if errors.Is(err, errLedgerWriteTimeout) || errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
		return http.StatusGatewayTimeout
	}
	return http.StatusBadRequest
}

func (s *Server) appendEntry(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	var entry LedgerEntry
	if !bindJSON(c, &entry) {
		return
	}
	ids := []string{c.GetHeader("Idempotency-Key")}
	if ids[0] == "" {
		ids = newAppendOperationIDs(1)
	}
	texts, err := s.writer.AppendEntriesWithOperationIDs(ledgerWriteSourceAppendEntry, []LedgerEntry{entry}, ids)
	if err != nil {
		errorJSON(c, ledgerWriteErrorStatus(err), err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "beanText": texts[0]})
}

func (s *Server) appendBatch(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	var input AppendBatchRequest
	if !bindJSON(c, &input) {
		return
	}
	if len(input.OperationIDs) == 0 {
		input.OperationIDs = newAppendOperationIDs(len(input.Entries))
	}
	texts, err := s.writer.AppendEntriesWithOperationIDs(ledgerWriteSourceAppendBatch, input.Entries, input.OperationIDs)
	if err != nil {
		errorJSON(c, ledgerWriteErrorStatus(err), err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "count": len(input.Entries), "beanTexts": texts})
}

func (s *Server) reverseTransaction(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	var input ReverseTransactionRequest
	if !bindJSON(c, &input) {
		return
	}
	entry, err := s.txService.Reverse(input)
	if err != nil {
		errorJSON(c, ledgerWriteErrorStatus(err), err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "entry": entry})
}

func (s *Server) updateTransaction(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	var input UpdateTransactionRequest
	if !bindJSON(c, &input) {
		return
	}
	if err := s.txService.Update(input.Source, input.Entry); err != nil {
		errorJSON(c, ledgerWriteErrorStatus(err), err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

func (s *Server) addTransactionTags(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 256<<10)
	var input AddTransactionTagsRequest
	if !bindJSON(c, &input) {
		return
	}
	if err := s.txService.AddTags(input.Sources, input.Tags); err != nil {
		errorJSON(c, ledgerWriteErrorStatus(err), err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

func (s *Server) deleteTransaction(c *gin.Context) {
	if !requireAuth(c) {
		return
	}
	var input DeleteTransactionRequest
	if !bindJSON(c, &input) {
		return
	}
	if err := s.txService.Delete(input.Source, input.Reason); err != nil {
		errorJSON(c, ledgerWriteErrorStatus(err), err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

// reconciliationBalance returns the balance a reconciliation write on `date`
// diffs against, so the client's 差异 and preview match what will be written.
func (s *Server) reconciliationBalance(c *gin.Context) {
	if !requireSensitive(c) {
		return
	}
	account, date := c.Query("account"), c.Query("date")
	if err := validateAccount("account", account); err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	if err := validateDate("date", date); err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	snapshot, ok := s.snapshotLite(c, true)
	if !ok {
		return
	}
	balance, _, err := ReconciliationBalanceAsOf(snapshot, account, date)
	if err != nil {
		errorJSON(c, http.StatusBadRequest, err)
		return
	}
	c.JSON(http.StatusOK, balance)
}

func (s *Server) reconcile(c *gin.Context) {
	if !requireSensitive(c) {
		return
	}
	var input ReconcileRequest
	if !bindJSON(c, &input) {
		return
	}
	result, err := s.reconcileService.Reconcile(input)
	if err != nil {
		errorJSON(c, ledgerWriteErrorStatus(err), err)
		return
	}
	c.JSON(http.StatusOK, result)
}

func (s *Server) staticFallback(c *gin.Context) {
	path := c.Request.URL.Path
	if strings.HasPrefix(path, "/api/") {
		c.JSON(http.StatusNotFound, gin.H{"error": "not found"})
		return
	}
	if path == "/" {
		setStaticCacheHeaders(c, "index.html")
		c.File(filepath.Join(s.cfg.StaticDir, "index.html"))
		return
	}
	if isSensitiveStaticProbe(path) {
		c.JSON(http.StatusNotFound, gin.H{"error": "not found"})
		return
	}
	if !strings.Contains(filepath.Base(path), ".") {
		setStaticCacheHeaders(c, "index.html")
		c.File(filepath.Join(s.cfg.StaticDir, "index.html"))
		return
	}
	cleanPath, ok := cleanStaticAssetPath(path)
	if !ok {
		c.JSON(http.StatusNotFound, gin.H{"error": "not found"})
		return
	}
	fullPath := filepath.Join(s.cfg.StaticDir, cleanPath)
	if info, err := os.Stat(fullPath); err != nil || info.IsDir() {
		c.JSON(http.StatusNotFound, gin.H{"error": "not found"})
		return
	}
	setStaticCacheHeaders(c, cleanPath)
	c.File(fullPath)
}

func cleanStaticAssetPath(path string) (string, bool) {
	cleanPath := filepath.Clean(strings.TrimPrefix(path, "/"))
	if cleanPath == "." || cleanPath == ".." || filepath.IsAbs(cleanPath) || strings.HasPrefix(cleanPath, ".."+string(filepath.Separator)) {
		return "", false
	}
	return cleanPath, true
}

func isSensitiveStaticProbe(path string) bool {
	cleanPath, ok := cleanStaticAssetPath(path)
	if !ok {
		return true
	}
	for _, part := range strings.Split(filepath.ToSlash(cleanPath), "/") {
		switch {
		case part == ".git", part == ".ssh", part == ".runtime", part == ".env":
			return true
		case strings.HasPrefix(part, ".env."):
			return true
		}
	}
	return false
}

func setStaticCacheHeaders(c *gin.Context, path string) {
	switch {
	case path == "index.html", strings.HasSuffix(path, "/index.html"), strings.HasSuffix(path, "sw.js"):
		c.Header("Cache-Control", "public, max-age=0, must-revalidate")
	case strings.HasPrefix(path, "assets/"), strings.Contains(path, "/assets/"):
		c.Header("Cache-Control", "public, max-age=31536000, immutable")
	default:
		c.Header("Cache-Control", "public, max-age=3600, stale-while-revalidate=86400")
	}
}

func parseTimeParams(c *gin.Context) (string, string) {
	start, end := c.Query("start"), c.Query("end")
	month := c.Query("month")
	if (start == "" || end == "") && month != "" {
		if start == "" {
			start = month + "-01"
		}
		if end == "" {
			end = monthEnd(month)
		}
	}
	if start == "" {
		now := time.Now()
		start = now.Format("2006-01") + "-01"
	}
	if end == "" {
		end = monthEnd(start[:7])
	}
	return start, end
}

func monthEnd(month string) string {
	t, _ := time.Parse("2006-01-02", month+"-01")
	return t.AddDate(0, 1, 0).Format("2006-01-02")
}

func truthyFormValue(value string) bool {
	switch strings.ToLower(strings.TrimSpace(value)) {
	case "1", "true", "yes", "on":
		return true
	default:
		return false
	}
}

func statusMap(ok bool, value map[string]int) map[string]int {
	if ok {
		return value
	}
	return map[string]int{}
}
func statusAccountBalances(ok bool, value []AccountBalance) []AccountBalance {
	if ok {
		return value
	}
	return []AccountBalance{}
}
func statusInt(ok bool, value int) int {
	if ok {
		return value
	}
	return 0
}
func status(ok bool, yes, no int) int {
	if ok {
		return yes
	}
	return no
}

// statusInvestments keeps the legacy bootstrap's investment summary on the wire
// while letting the native page omit it entirely.
func statusInvestments(unlocked bool, summary InvestmentSummary, include bool) *InvestmentSummary {
	if !unlocked || !include {
		return nil
	}
	return &summary
}
