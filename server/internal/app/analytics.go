package app

import (
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"
)

type NetWorthDelta struct {
	Baseline    *NetWorthPoint `json:"baseline"`
	Change      *int           `json:"change"`
	ChangeRatio *float64       `json:"changeRatio"`
}

type NetWorthWindows struct {
	Latest           *NetWorthPoint `json:"latest"`
	PreviousMonthEnd *NetWorthPoint `json:"previousMonthEnd"`
	MonthChange      *int           `json:"monthChange"`
	SixMonth         NetWorthDelta  `json:"sixMonth"`
	TwelveMonth      NetWorthDelta  `json:"twelveMonth"`
}

type CreditCardAnalytics struct {
	Account          string  `json:"account"`
	Alias            *string `json:"alias,omitempty"`
	Label            string  `json:"label"`
	Balance          int     `json:"balance"`
	Outstanding      int     `json:"outstanding"`
	PeriodSpend      int     `json:"periodSpend"`
	PeriodRepayments int     `json:"periodRepayments"`
	BillCycleSpend   int     `json:"billCycleSpend"`
	BillCycleStart   string  `json:"billCycleStart"`
	BillCycleEnd     string  `json:"billCycleEnd"`
	StatementDate    string  `json:"statementDate"`
	DueDate          string  `json:"dueDate"`
	TxCount          int     `json:"txCount"`
	RepaymentCount   int     `json:"repaymentCount"`
	LastActivityDate *string `json:"lastActivityDate"`
}

type PayeeAnalytics struct {
	Payee   string `json:"payee"`
	Amount  int    `json:"amount"`
	TxCount int    `json:"txCount"`
}

type AccountAnalytics struct {
	Account string  `json:"account"`
	Alias   *string `json:"alias,omitempty"`
	Label   string  `json:"label"`
	Amount  int     `json:"amount"`
	TxCount int     `json:"txCount"`
}

type ExpenseCategoryAnalytics struct {
	Account        string           `json:"account"`
	Alias          *string          `json:"alias,omitempty"`
	Label          string           `json:"label"`
	Amount         int              `json:"amount"`
	TxCount        int              `json:"txCount"`
	Share          *float64         `json:"share"`
	PreviousAmount int              `json:"previousAmount"`
	ChangeRatio    *float64         `json:"changeRatio"`
	TopPayees      []PayeeAnalytics `json:"topPayees"`
}

func MonthEndNetWorth(rows []NetWorthPoint) []NetWorthPoint {
	sorted := append([]NetWorthPoint(nil), rows...)
	sort.Slice(sorted, func(i, j int) bool { return sorted[i].Date < sorted[j].Date })
	byMonth := map[string]NetWorthPoint{}
	keys := []string{}
	for _, row := range sorted {
		month := row.Date[:7]
		if _, ok := byMonth[month]; !ok {
			keys = append(keys, month)
		}
		byMonth[month] = row
	}
	sort.Strings(keys)
	out := make([]NetWorthPoint, 0, len(keys))
	for _, key := range keys {
		out = append(out, byMonth[key])
	}
	return out
}

func NetWorthChangeWindows(rows []NetWorthPoint) NetWorthWindows {
	monthly := MonthEndNetWorth(rows)
	var latest *NetWorthPoint
	if len(rows) > 0 {
		latest = &rows[len(rows)-1]
	}
	var previous *NetWorthPoint
	if len(monthly) >= 2 {
		previous = &monthly[len(monthly)-2]
	}
	var monthChange *int
	if latest != nil && previous != nil {
		value := latest.NetWorth - previous.NetWorth
		monthChange = &value
	}
	return NetWorthWindows{Latest: latest, PreviousMonthEnd: previous, MonthChange: monthChange, SixMonth: deltaFromMonthly(monthly, latest, 6), TwelveMonth: deltaFromMonthly(monthly, latest, 12)}
}

func deltaFromMonthly(monthly []NetWorthPoint, latest *NetWorthPoint, months int) NetWorthDelta {
	if latest == nil || len(monthly) == 0 {
		return NetWorthDelta{}
	}
	index := 0
	if len(monthly) > months {
		index = len(monthly) - months - 1
	}
	baseline := monthly[index]
	change := latest.NetWorth - baseline.NetWorth
	var ratio *float64
	if baseline.NetWorth != 0 {
		value := float64(change) / float64(abs(baseline.NetWorth))
		ratio = &value
	}
	return NetWorthDelta{Baseline: &baseline, Change: &change, ChangeRatio: ratio}
}

func CreditCards(txns []Transaction, balances map[string]int, accounts []Account, start, end string) []CreditCardAnalytics {
	return CreditCardsInCurrency(txns, balances, accounts, start, end, nil, "CNY")
}

func CreditCardsInCurrency(txns []Transaction, balances map[string]int, accounts []Account, start, end string, prices []Price, valuationCurrency string) []CreditCardAnalytics {
	return creditCardsFromBalances(txns, CurrentBalances(txns), balances, accounts, start, end, NewPriceIndex(prices), valuationCurrency)
}

func creditCardsFromBalances(txns []Transaction, rawBalances map[string]map[string]int, balances map[string]int, accounts []Account, start, end string, priceIndex PriceIndex, valuationCurrency string) []CreditCardAnalytics {
	asOf := time.Now().Format("2006-01-02")
	var out []CreditCardAnalytics
	for _, account := range accounts {
		if account.Group != "credit" || !strings.HasPrefix(account.Account, "Liabilities:") {
			continue
		}
		cycleStart, cycleEnd, statementDate, dueDate := creditCardBillingCycleForAccount(asOf, account)
		row := CreditCardAnalytics{Account: account.Account, Alias: account.Alias, Label: accountDisplayLabel(account.Account, account.Label), BillCycleStart: cycleStart, BillCycleEnd: cycleEnd, StatementDate: statementDate, DueDate: dueDate}
		for _, txn := range txns {
			if !slices.ContainsFunc(txn.Postings, func(posting Posting) bool { return posting.Account == account.Account }) {
				continue
			}
			cardTotals := map[string]int{}
			expenseAmounts := map[string]int{}
			assetOutflows := map[string]int{}
			for _, posting := range txn.Postings {
				if posting.Account == account.Account {
					cardTotals[postingCurrency(posting)] += posting.Amount
				}
				if strings.HasPrefix(posting.Account, "Expenses:") {
					expenseAmounts[postingCurrency(posting)] += posting.Amount
				}
				if strings.HasPrefix(posting.Account, "Assets:") && posting.Amount < 0 {
					assetOutflows[postingCurrency(posting)] += -posting.Amount
				}
			}
			if row.LastActivityDate == nil || txn.Date > *row.LastActivityDate {
				date := txn.Date
				row.LastActivityDate = &date
			}
			var txnSpend, txnRepayment int
			for currency, cardTotal := range cardTotals {
				expenseAmount := expenseAmounts[currency]
				cardSpend := 0
				if expenseAmount > 0 && cardTotal < 0 {
					cardSpend = min(expenseAmount, -cardTotal)
				}
				if txn.Date >= cycleStart && txn.Date < cycleEnd && cardSpend > 0 {
					row.BillCycleSpend += valuationOrZeroWithPriceIndex(cardSpend, currency, priceIndex, "", valuationCurrency)
				}
				if txn.Date < start || txn.Date >= end {
					continue
				}
				if cardSpend > 0 {
					txnSpend += valuationOrZeroWithPriceIndex(cardSpend, currency, priceIndex, "", valuationCurrency)
					continue
				}
				if assetOutflow := assetOutflows[currency]; assetOutflow > 0 && cardTotal > 0 {
					txnRepayment += valuationOrZeroWithPriceIndex(min(assetOutflow, cardTotal), currency, priceIndex, "", valuationCurrency)
				}
			}
			if txnSpend > 0 {
				row.PeriodSpend += txnSpend
				row.TxCount++
			} else if txnRepayment > 0 {
				row.PeriodRepayments += txnRepayment
				row.RepaymentCount++
			}
		}
		row.Balance = accountBalanceValuationWithPriceIndex(rawBalances[account.Account], priceIndex, end, valuationCurrency)
		if row.Balance == 0 && rawBalances[account.Account] == nil {
			row.Balance = valuationOrZeroWithPriceIndex(balances[account.Account], defaultAccountCurrency(account.Account, account.Currency), priceIndex, "", valuationCurrency)
		}
		row.Outstanding = max(0, abs(min(row.Balance, 0)))
		out = append(out, row)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Outstanding != out[j].Outstanding {
			return out[i].Outstanding > out[j].Outstanding
		}
		if out[i].PeriodSpend != out[j].PeriodSpend {
			return out[i].PeriodSpend > out[j].PeriodSpend
		}
		return out[i].Label < out[j].Label
	})
	return out
}

func postingCurrency(posting Posting) string {
	if posting.Currency == "" {
		return "CNY"
	}
	return posting.Currency
}

func accountBalanceValuation(balance map[string]int, prices []Price, date, valuationCurrency string) int {
	return accountBalanceValuationWithPriceIndex(balance, NewPriceIndex(prices), date, valuationCurrency)
}

func accountBalanceValuationWithPriceIndex(balance map[string]int, priceIndex PriceIndex, date, valuationCurrency string) int {
	total := 0
	for currency, amount := range balance {
		total += valuationOrZeroWithPriceIndex(amount, currency, priceIndex, "", valuationCurrency)
	}
	return total
}

func valuationOrZero(amount int, currency string, prices []Price, date, valuationCurrency string) int {
	return valuationOrZeroWithPriceIndex(amount, currency, NewPriceIndex(prices), "", valuationCurrency)
}

func valuationOrZeroWithPriceIndex(amount int, currency string, priceIndex PriceIndex, date, valuationCurrency string) int {
	value, ok := priceIndex.Valuation(amount, currency, valuationCurrency, date)
	if !ok {
		return 0
	}
	return value
}

func ExpenseAnalytics(txns []Transaction, start, end string, accounts []Account) ([]ExpenseCategoryAnalytics, []PayeeAnalytics, []AccountAnalytics) {
	return ExpenseAnalyticsInCurrency(txns, start, end, accounts, nil, "CNY")
}

func ExpenseAnalyticsInCurrency(txns []Transaction, start, end string, accounts []Account, prices []Price, valuationCurrency string) ([]ExpenseCategoryAnalytics, []PayeeAnalytics, []AccountAnalytics) {
	priceIndex := NewPriceIndex(prices)
	current := collectExpenseCategoriesWithPriceIndex(txns, start, end, priceIndex, valuationCurrency)
	prevStart, prevEnd := previousRange(start, end)
	previous := collectExpenseCategoriesWithPriceIndex(txns, prevStart, prevEnd, priceIndex, valuationCurrency)
	accountMap := accountByName(accounts)
	totalExpense := 0
	for _, row := range current {
		totalExpense += row.amount
	}

	categories := []ExpenseCategoryAnalytics{}
	for account, row := range current {
		if row.amount <= 0 {
			continue
		}
		share := (*float64)(nil)
		if totalExpense > 0 {
			value := float64(row.amount) / float64(totalExpense)
			share = &value
		}
		previousAmount := previous[account].amount
		var changeRatio *float64
		if previousAmount == 0 {
			if row.amount == 0 {
				value := 0.0
				changeRatio = &value
			}
		} else {
			value := float64(row.amount-previousAmount) / float64(previousAmount)
			changeRatio = &value
		}
		label, alias := accountLabelAlias(account, accountMap)
		categories = append(categories, ExpenseCategoryAnalytics{
			Account:        account,
			Alias:          alias,
			Label:          label,
			Amount:         row.amount,
			TxCount:        len(row.txns),
			Share:          share,
			PreviousAmount: previousAmount,
			ChangeRatio:    changeRatio,
			TopPayees:      categoryTopPayees(row.payees),
		})
	}
	sort.Slice(categories, func(i, j int) bool {
		if categories[i].Amount == categories[j].Amount {
			return categories[i].Account < categories[j].Account
		}
		return categories[i].Amount > categories[j].Amount
	})
	return categories, summarizePayeesWithPriceIndex(txns, start, end, priceIndex, valuationCurrency), summarizePaymentAccountsWithPriceIndex(txns, start, end, accountMap, priceIndex, valuationCurrency)
}

type expenseCategoryAccumulator struct {
	amount int
	txns   map[string]bool
	payees map[string]expensePayeeAccumulator
}

type expensePayeeAccumulator struct {
	amount int
	txns   map[string]bool
}

func collectExpenseCategories(txns []Transaction, start, end string, prices []Price, valuationCurrency string) map[string]expenseCategoryAccumulator {
	return collectExpenseCategoriesWithPriceIndex(txns, start, end, NewPriceIndex(prices), valuationCurrency)
}

func collectExpenseCategoriesWithPriceIndex(txns []Transaction, start, end string, priceIndex PriceIndex, valuationCurrency string) map[string]expenseCategoryAccumulator {
	categories := map[string]expenseCategoryAccumulator{}
	for index, txn := range txns {
		if txn.Date < start || txn.Date >= end {
			continue
		}
		id := transactionID(txn, index)
		for _, posting := range txn.Postings {
			if !strings.HasPrefix(posting.Account, "Expenses:") {
				continue
			}
			row := categories[posting.Account]
			if row.txns == nil {
				row.txns = map[string]bool{}
			}
			if row.payees == nil {
				row.payees = map[string]expensePayeeAccumulator{}
			}
			amount := postingValuationWithPriceIndex(posting, priceIndex, "", valuationCurrency)
			row.amount += amount
			if posting.Amount > 0 {
				row.txns[id] = true
			}

			payeeName := txn.Payee
			if payeeName == "" {
				payeeName = "（无商户）"
			}
			payee := row.payees[payeeName]
			if payee.txns == nil {
				payee.txns = map[string]bool{}
			}
			payee.amount += amount
			if posting.Amount > 0 {
				payee.txns[id] = true
			}
			row.payees[payeeName] = payee
			categories[posting.Account] = row
		}
	}
	return categories
}

func categoryTopPayees(rows map[string]expensePayeeAccumulator) []PayeeAnalytics {
	out := []PayeeAnalytics{}
	for payee, row := range rows {
		if row.amount > 0 {
			out = append(out, PayeeAnalytics{Payee: payee, Amount: row.amount, TxCount: len(row.txns)})
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Amount != out[j].Amount {
			return out[i].Amount > out[j].Amount
		}
		if out[i].TxCount != out[j].TxCount {
			return out[i].TxCount > out[j].TxCount
		}
		return out[i].Payee < out[j].Payee
	})
	if len(out) > 3 {
		out = out[:3]
	}
	return out
}

func previousRange(start, end string) (string, string) {
	startDate, errStart := time.Parse("2006-01-02", start)
	endDate, errEnd := time.Parse("2006-01-02", end)
	if errStart != nil || errEnd != nil {
		return start, start
	}
	duration := endDate.Sub(startDate)
	return startDate.Add(-duration).Format("2006-01-02"), start
}

func transactionID(txn Transaction, index int) string {
	id := txn.Source.File + ":" + formatInt(txn.Source.Line)
	if id == ":0" {
		return txn.Date + ":" + formatInt(index)
	}
	return id
}

func summarizePayees(txns []Transaction, start, end string, prices []Price, valuationCurrency string) []PayeeAnalytics {
	return summarizePayeesWithPriceIndex(txns, start, end, NewPriceIndex(prices), valuationCurrency)
}

func summarizePayeesWithPriceIndex(txns []Transaction, start, end string, priceIndex PriceIndex, valuationCurrency string) []PayeeAnalytics {
	type acc struct {
		amount int
		txns   map[string]bool
	}
	rows := map[string]acc{}
	for _, txn := range txns {
		if txn.Date < start || txn.Date >= end {
			continue
		}
		var expense int
		for _, posting := range txn.Postings {
			if strings.HasPrefix(posting.Account, "Expenses:") {
				expense += postingValuationWithPriceIndex(posting, priceIndex, "", valuationCurrency)
			}
		}
		if expense == 0 {
			continue
		}
		payee := txn.Payee
		if payee == "" {
			payee = "（无商户）"
		}
		row := rows[payee]
		if row.txns == nil {
			row.txns = map[string]bool{}
		}
		row.amount += expense
		if expense > 0 {
			row.txns[txn.Source.File+":"+formatInt(txn.Source.Line)] = true
		}
		rows[payee] = row
	}
	out := []PayeeAnalytics{}
	for payee, row := range rows {
		if row.amount > 0 {
			out = append(out, PayeeAnalytics{Payee: payee, Amount: row.amount, TxCount: len(row.txns)})
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Amount > out[j].Amount })
	if len(out) > 8 {
		out = out[:8]
	}
	return out
}

func summarizePaymentAccounts(txns []Transaction, start, end string, accounts map[string]Account, prices []Price, valuationCurrency string) []AccountAnalytics {
	return summarizePaymentAccountsWithPriceIndex(txns, start, end, accounts, NewPriceIndex(prices), valuationCurrency)
}

func summarizePaymentAccountsWithPriceIndex(txns []Transaction, start, end string, accounts map[string]Account, priceIndex PriceIndex, valuationCurrency string) []AccountAnalytics {
	type acc struct {
		amount int
		txns   map[string]bool
	}
	type paymentOutflow struct {
		account string
		amount  int
	}
	rows := map[string]acc{}
	for _, txn := range txns {
		if txn.Date < start || txn.Date >= end {
			continue
		}
		expense := 0
		for _, posting := range txn.Postings {
			if strings.HasPrefix(posting.Account, "Expenses:") {
				expense += postingValuationWithPriceIndex(posting, priceIndex, "", valuationCurrency)
			}
		}
		if expense == 0 {
			continue
		}

		if expense < 0 {
			refundAmount := -expense
			for _, posting := range txn.Postings {
				if !(strings.HasPrefix(posting.Account, "Assets:") || strings.HasPrefix(posting.Account, "Liabilities:")) {
					continue
				}
				account := accounts[posting.Account]
				group := account.Group
				if group == "" {
					group = accountGroup(posting.Account, account.Metadata, account.Alias)
				}
				if group != "cash" && group != "credit" && group != "liability" {
					continue
				}
				inflow := posting.Amount
				if inflow <= 0 {
					continue
				}
				inflow, ok := priceIndex.Valuation(inflow, posting.Currency, valuationCurrency, "")
				if !ok {
					continue
				}
				row := rows[posting.Account]
				row.amount -= min(inflow, refundAmount)
				rows[posting.Account] = row
			}
			continue
		}

		outflowsByAccount := map[string]int{}
		for _, posting := range txn.Postings {
			if !(strings.HasPrefix(posting.Account, "Assets:") || strings.HasPrefix(posting.Account, "Liabilities:")) {
				continue
			}
			account := accounts[posting.Account]
			group := account.Group
			if group == "" {
				group = accountGroup(posting.Account, account.Metadata, account.Alias)
			}
			if group != "cash" && group != "credit" && group != "liability" {
				continue
			}
			outflow := -posting.Amount
			if outflow <= 0 {
				continue
			}
			outflow, ok := priceIndex.Valuation(outflow, posting.Currency, valuationCurrency, "")
			if !ok {
				continue
			}
			outflowsByAccount[posting.Account] += outflow
		}
		if len(outflowsByAccount) == 0 {
			continue
		}

		outflows := make([]paymentOutflow, 0, len(outflowsByAccount))
		totalOutflow := 0
		for account, amount := range outflowsByAccount {
			outflows = append(outflows, paymentOutflow{account: account, amount: amount})
			totalOutflow += amount
		}
		sort.Slice(outflows, func(i, j int) bool { return outflows[i].account < outflows[j].account })

		id := txn.Source.File + ":" + formatInt(txn.Source.Line)
		remainingExpense := min(expense, totalOutflow)
		for index, outflow := range outflows {
			amount := outflow.amount
			if totalOutflow > expense {
				if index == len(outflows)-1 {
					amount = remainingExpense
				} else {
					amount = int(int64(outflow.amount) * int64(expense) / int64(totalOutflow))
				}
			}
			if amount <= 0 {
				continue
			}
			remainingExpense -= amount
			row := rows[outflow.account]
			if row.txns == nil {
				row.txns = map[string]bool{}
			}
			row.amount += amount
			row.txns[id] = true
			rows[outflow.account] = row
		}
	}
	out := []AccountAnalytics{}
	for account, row := range rows {
		if row.amount > 0 {
			label, alias := accountLabelAlias(account, accounts)
			out = append(out, AccountAnalytics{Account: account, Alias: alias, Label: label, Amount: row.amount, TxCount: len(row.txns)})
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Amount > out[j].Amount })
	if len(out) > 8 {
		out = out[:8]
	}
	return out
}

func creditCardBillingCycle(asOf string) (string, string, string, string) {
	return creditCardBillingCycleWithDays(asOf, 18, 5)
}

func creditCardBillingCycleForAccount(asOf string, account Account) (string, string, string, string) {
	statementDay, statementAtMonthEnd := metadataStatementDay(account.Metadata, 18, "statement-day", "statementDay", "bill-day", "billing-day", "billingDay", "posting-day", "accounting-day", "book-day", "账单日", "记账日")
	dueDay := metadataDay(account.Metadata, 5, "due-day", "dueDay", "payment-due-day", "paymentDueDay", "repayment-day", "repaymentDay", "还款日")
	if statementAtMonthEnd {
		return creditCardMonthEndBillingCycle(asOf, dueDay)
	}
	return creditCardBillingCycleWithDays(asOf, statementDay, dueDay)
}

func creditCardBillingCycleWithDays(asOf string, statementDay, dueDay int) (string, string, string, string) {
	date, err := time.Parse("2006-01-02", asOf)
	if err != nil {
		date = time.Now()
	}
	statementDay = clampDay(statementDay)
	dueDay = clampDay(dueDay)
	boundaryDay := statementDay - 1
	year, month, _ := date.Date()
	boundaryThisMonth := monthlyBoundary(year, month, boundaryDay)
	cycleStart := monthlyBoundary(year, month, boundaryDay)
	cycleEnd := monthlyBoundary(year, month+1, boundaryDay)
	if date.Before(boundaryThisMonth) {
		cycleStart = monthlyBoundary(year, month-1, boundaryDay)
		cycleEnd = boundaryThisMonth
	}
	statementDate := cycleEnd.AddDate(0, 0, 1)
	dueDate := dateWithDay(statementDate.Year(), statementDate.Month(), dueDay)
	if !dueDate.After(statementDate) {
		dueDate = dateWithDay(statementDate.Year(), statementDate.Month()+1, dueDay)
	}
	return cycleStart.Format("2006-01-02"), cycleEnd.Format("2006-01-02"), statementDate.Format("2006-01-02"), dueDate.Format("2006-01-02")
}

func creditCardMonthEndBillingCycle(asOf string, dueDay int) (string, string, string, string) {
	date, err := time.Parse("2006-01-02", asOf)
	if err != nil {
		date = time.Now()
	}
	dueDay = clampDay(dueDay)
	year, month, _ := date.Date()
	cycleStart := time.Date(year, month, 1, 0, 0, 0, 0, time.UTC)
	cycleEnd := time.Date(year, month+1, 1, 0, 0, 0, 0, time.UTC)
	statementDate := cycleEnd.AddDate(0, 0, -1)
	dueDate := dateWithDay(statementDate.Year(), statementDate.Month(), dueDay)
	if !dueDate.After(statementDate) {
		dueDate = dateWithDay(statementDate.Year(), statementDate.Month()+1, dueDay)
	}
	return cycleStart.Format("2006-01-02"), cycleEnd.Format("2006-01-02"), statementDate.Format("2006-01-02"), dueDate.Format("2006-01-02")
}

func metadataStatementDay(metadata map[string]MetadataValue, fallback int, keys ...string) (int, bool) {
	if metadata == nil {
		return fallback, false
	}
	for _, key := range keys {
		value, ok := metadata[key]
		if !ok {
			continue
		}
		switch typed := value.(type) {
		case int:
			return typed, false
		case float64:
			return int(typed), false
		case string:
			trimmed := strings.TrimSpace(typed)
			if isMonthEndStatementDay(trimmed) {
				return fallback, true
			}
			if parsed, err := strconv.Atoi(trimmed); err == nil {
				return parsed, false
			}
		}
	}
	return fallback, false
}

func metadataDay(metadata map[string]MetadataValue, fallback int, keys ...string) int {
	if metadata == nil {
		return fallback
	}
	for _, key := range keys {
		value, ok := metadata[key]
		if !ok {
			continue
		}
		switch typed := value.(type) {
		case int:
			return typed
		case float64:
			return int(typed)
		case string:
			if parsed, err := strconv.Atoi(strings.TrimSpace(typed)); err == nil {
				return parsed
			}
		}
	}
	return fallback
}

func isMonthEndStatementDay(value string) bool {
	normalized := strings.ToLower(strings.TrimSpace(value))
	normalized = strings.ReplaceAll(normalized, "_", "-")
	switch normalized {
	case "month-end", "month end", "end-of-month", "eom", "月底", "月末", "月终":
		return true
	default:
		return false
	}
}

func clampDay(day int) int {
	if day < 1 {
		return 1
	}
	if day > 31 {
		return 31
	}
	return day
}

func monthlyBoundary(year int, month time.Month, day int) time.Time {
	if day <= 0 {
		return time.Date(year, month+1, 0, 0, 0, 0, 0, time.UTC)
	}
	return dateWithDay(year, month, day)
}

func dateWithDay(year int, month time.Month, day int) time.Time {
	lastDay := time.Date(year, month+1, 0, 0, 0, 0, 0, time.UTC).Day()
	if day > lastDay {
		day = lastDay
	}
	return time.Date(year, month, day, 0, 0, 0, 0, time.UTC)
}

func dateString(year int, month int, day int) string {
	return time.Date(year, time.Month(month), day, 0, 0, 0, 0, time.UTC).Format("2006-01-02")
}

func labelFor(account string) string {
	base := filepath.Base(strings.ReplaceAll(account, ":", string(filepath.Separator)))
	if base == "." {
		return account
	}
	return base
}

func accountByName(accounts []Account) map[string]Account {
	out := map[string]Account{}
	for _, account := range accounts {
		out[account.Account] = account
	}
	return out
}

func accountLabelAlias(account string, accounts map[string]Account) (string, *string) {
	if acct, ok := accounts[account]; ok {
		return accountDisplayLabel(account, acct.Label), acct.Alias
	}
	return labelFor(account), nil
}

func accountDisplayLabel(account, label string) string {
	if strings.TrimSpace(label) != "" {
		return label
	}
	return labelFor(account)
}

func abs(value int) int {
	if value < 0 {
		return -value
	}
	return value
}
