package app

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
)

// errImportNeedsAccount reports that the ledger has no account an import
// could book its funding side to. The preview shows it as the reason, so the
// user creates an account first instead of committing to a name the ledger
// never opened.
var errImportNeedsAccount = errors.New("账本里还没有可用的账户")

// Local defaults use accounts already present in the user's ledger. The import
// preview exposes every mapping for the user to inspect and edit. A ledger's
// own YAML configuration always takes precedence over these defaults.
func (s *Server) localDefaultImportConfig(path string) ([]byte, bool, error) {
	provider := map[string]string{
		"imports/alipay-config.yaml":             "alipay",
		"imports/wechat-config.yaml":             "wechat",
		"imports/cmb-checking-config.yaml":       "cmb-checking",
		"imports/cmb-credit-card-config.yaml":    "cmb",
		"imports/ccb-credit-card-config.yaml":    "ccb-credit",
		"imports/hsbchk-credit-card-config.yaml": "hsbchk-credit",
		"imports/meituan-config.yaml":            "meituan",
	}[path]
	if provider == "" {
		return nil, false, nil
	}
	snapshot, err := s.ledgerSnapshotLite(context.Background())
	if err != nil {
		return nil, true, err
	}
	// account returns preferred when the ledger has it open, otherwise the
	// first open account under prefix, otherwise "" (the ledger has none).
	account := func(preferred, prefix string) string {
		for _, item := range snapshot.Accounts {
			if item.Active && item.Account == preferred {
				return preferred
			}
		}
		for _, item := range snapshot.Accounts {
			if item.Active && strings.HasPrefix(item.Account, prefix) {
				return item.Account
			}
		}
		return ""
	}
	creditCard := provider == "cmb" || provider == "ccb-credit" || provider == "hsbchk-credit"
	cash, fundingPrefix := account("Assets:Bank", "Assets:"), "Assets:"
	if creditCard {
		cash, fundingPrefix = account("Liabilities:CreditCard", "Liabilities:"), "Liabilities:"
	}
	if cash == "" {
		return nil, true, fmt.Errorf("%w：请先在「账户」中添加一个 %s 开头的账户，再导入这份账单", errImportNeedsAccount, fundingPrefix)
	}
	// A bill's category side is only used by rows of that direction, so a
	// ledger without, say, an Income account can still import its expenses.
	// The generator needs some name; the preview flags any entry that still
	// refers to an account the ledger lacks (missingImportAccountsWarning).
	expense := valueOr(account("Expenses:Other", "Expenses:"), "Expenses:Other")
	income := valueOr(account("Income:Salary", "Income:"), "Income:Other")
	currency, err := localDefaultImportCurrency(snapshot.OptionsMap["operating_currency"], snapshot.Commodities)
	if err != nil {
		return nil, true, err
	}
	minus, plus := income, expense
	if provider == "cmb-checking" {
		minus, plus = expense, income
	}
	if creditCard {
		minus, plus = expense, expense
	}
	config := map[string]any{
		"title": "本地账单导入", "defaultCurrency": currency,
		"defaultMinusAccount": minus, "defaultPlusAccount": plus, "defaultCashAccount": cash,
		// The native CMB checking importer reads its own key names.
		"defaultDebitAccount": expense, "defaultCreditAccount": income, "cashAccount": cash,
		"alipay": map[string]any{"rules": []any{map[string]any{"methodAccount": cash}}},
		"wechat": map[string]any{"rules": []any{map[string]any{"methodAccount": cash}}},
		// Meituan orders paid through WeChat Pay or Alipay already arrive with
		// those bills; the preview lists them as ignored.
		"mt": map[string]any{"rules": []any{
			map[string]any{"methodAccount": cash},
			map[string]any{"method": "微信支付", "ignore": true},
			map[string]any{"method": "支付宝", "ignore": true},
		}},
		"alipaySmallPurse": map[string]any{"cashAccount": cash, "sharedExpenseSplit": false},
	}
	encoded, err := json.Marshal(config)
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
		if name != "" && !open[name] && !seen[name] {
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
