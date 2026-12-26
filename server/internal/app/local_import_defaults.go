package app

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
)

// errImportNeedsAccount reports a ledger that declares no currency a bill
// could be booked in.
var errImportNeedsAccount = errors.New("账本还不能导入")

// localDefaultImportConfig stands in for a channel configuration the ledger
// does not have. It names no account: bookWithoutConfig and
// fillImportAccounts choose them, and the importers that read their own
// settings (the small purse, the card bills' prefilter) get placeholders.
func (s *Server) localDefaultImportConfig(path string) ([]byte, bool, error) {
	if !strings.HasPrefix(path, "imports/") || !strings.HasSuffix(path, "-config.yaml") {
		return nil, false, nil
	}
	snapshot, err := s.ledgerSnapshotLite(context.Background())
	if err != nil {
		return nil, true, err
	}
	currency, err := localDefaultImportCurrency(snapshot.OptionsMap["operating_currency"], snapshot.Commodities)
	if err != nil {
		return nil, true, err
	}
	encoded, err := json.Marshal(map[string]any{
		"title": "本地账单导入", "defaultCurrency": currency,
		"defaultMinusAccount": unknownIncome, "defaultPlusAccount": unknownExpense, "defaultCashAccount": unknownFunding,
		"alipaySmallPurse": map[string]any{"cashAccount": unknownFunding, "sharedExpenseSplit": false},
	})
	return encoded, true, err
}

// localDefaultImportCurrency picks the currency a bill without one is booked
// in: the ledger's operating currency, else a common fiat currency it
// declares, else its first commodity. A ledger that declares none cannot
// accept the import, so the user is asked to add one.
func localDefaultImportCurrency(operating string, commodities []string) (string, error) {
	if operating = strings.TrimSpace(operating); operating != "" {
		return operating, nil
	}
	declared := map[string]bool{}
	for _, commodity := range commodities {
		declared[commodity] = true
	}
	for _, fiat := range []string{"CNY", "USD", "EUR", "HKD", "JPY", "GBP"} {
		if declared[fiat] {
			return fiat, nil
		}
	}
	if len(commodities) > 0 {
		return commodities[0], nil
	}
	return "", fmt.Errorf("%w：账本还没有声明币种，请先设置 operating_currency 或添加一个币种，再导入账单", errImportNeedsAccount)
}

// missingImportAccountsWarning names the accounts preview entries book to
// that the ledger has not opened, so the user creates or remaps them before
// committing instead of meeting "账户不存在" at commit.
func missingImportAccountsWarning(entries []ImportEntry, accounts []Account) string {
	open := map[string]bool{}
	for _, item := range accounts {
		if item.Active {
			open[item.Account] = true
		}
	}
	missing := []string{}
	seen := map[string]bool{}
	note := func(name string) {
		if !isMissingImportAccount(name) && !open[name] && !seen[name] {
			seen[name] = true
			missing = append(missing, name)
		}
	}
	for _, entry := range entries {
		note(entry.CategoryAccount)
		note(entry.FundingAccount)
		for _, posting := range entry.Postings {
			note(posting.Account)
		}
	}
	if len(missing) == 0 {
		return ""
	}
	return fmt.Sprintf("账本中还没有这些账户：%s。请先在「账户」中创建，或在预览中改选已有账户，再提交。", strings.Join(missing, "、"))
}
