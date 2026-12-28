package app

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"iter"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/borui/beancount-ledger-web/server/internal/ledgercore"
)

type Transaction struct {
	Date      string                   `json:"date"`
	Payee     string                   `json:"payee"`
	Narration string                   `json:"narration"`
	Metadata  map[string]MetadataValue `json:"metadata,omitempty"`
	Tags      []string                 `json:"tags,omitempty"`
	Links     []string                 `json:"links,omitempty"`
	Postings  []Posting                `json:"postings"`
	Entry     *LedgerEntry             `json:"entry,omitempty"`
	// Native pending-candidate evidence only; nil on canonical/legacy models.
	PendingReviewFlag *bool             `json:"pendingReviewFlag,omitempty"`
	Source            TransactionSource `json:"source"`
}

type TransactionSource struct {
	File   string `json:"file"`
	Line   int    `json:"line"`
	Hash   string `json:"hash,omitempty"`
	GitSHA string `json:"gitSha,omitempty"`
}

type BalanceAssertion struct {
	Date     string `json:"date"`
	Account  string `json:"account"`
	Amount   int    `json:"amount"`
	Currency string `json:"currency"`
}

type Price struct {
	Date          string     `json:"date"`
	Currency      string     `json:"currency"`
	Amount        int        `json:"amount"`
	AmountValue   BeanAmount `json:"-"`
	QuoteCurrency string     `json:"quoteCurrency"`
}

type AccountBalance struct {
	Account                string `json:"account"`
	Currency               string `json:"currency"`
	Amount                 int    `json:"amount"`
	ValuationCurrency      string `json:"valuationCurrency"`
	Valuation              int    `json:"valuation"`
	ValuationMissing       bool   `json:"valuationMissing,omitempty"`
	OpeningAmount          int    `json:"openingAmount"`
	ClosingAmount          int    `json:"closingAmount"`
	PeriodChange           int    `json:"periodChange"`
	OpeningValuation       int    `json:"openingValuation"`
	ClosingValuation       int    `json:"closingValuation"`
	PeriodValuationChange  int    `json:"periodValuationChange"`
	PeriodValuationMissing bool   `json:"periodValuationMissing,omitempty"`
	PeriodAvailable        bool   `json:"periodAvailable,omitempty"`
}

type Account struct {
	Account   string                   `json:"account"`
	OpenDate  string                   `json:"openDate"`
	CloseDate *string                  `json:"closeDate"`
	Currency  string                   `json:"currency"`
	Alias     *string                  `json:"alias"`
	Label     string                   `json:"label"`
	Group     string                   `json:"group"`
	Active    bool                     `json:"active"`
	Metadata  map[string]MetadataValue `json:"metadata,omitempty"`
}

type AccountStatus struct {
	Account         string  `json:"account"`
	Status          string  `json:"status"`
	LastEntryDate   *string `json:"lastEntryDate"`
	LastEntryType   *string `json:"lastEntryType"`
	AssertionAmount *int    `json:"assertionAmount"`
	ComputedBalance *int    `json:"computedBalance"`
	// The assertion the two amounts above belong to; absent when the account was
	// never asserted. TransactionsSince counts the transactions dated on or
	// after the latest assertion, which it does not cover (all, with none).
	AssertionDate     *string `json:"assertionDate,omitempty"`
	AssertionCurrency *string `json:"assertionCurrency,omitempty"`
	TransactionsSince *int    `json:"transactionsSince,omitempty"`
}

type Summary struct {
	Currency   string                    `json:"currency"`
	Income     int                       `json:"income"`
	Expense    int                       `json:"expense"`
	Net        int                       `json:"net"`
	Days       map[string]map[string]int `json:"days"`
	Categories map[string]int            `json:"categories"`
}

type IncomeStatementNode struct {
	Account  string                `json:"account"`
	Alias    *string               `json:"alias,omitempty"`
	Label    string                `json:"label"`
	Amount   int                   `json:"amount"`
	Children []IncomeStatementNode `json:"children"`
	Depth    int                   `json:"depth"`
	TxCount  int                   `json:"txCount"`
}

func ApplyIncomeStatementAccountLabels(nodes []IncomeStatementNode, accounts []Account) []IncomeStatementNode {
	return applyIncomeStatementAccountLabels(nodes, accountByName(accounts))
}

func applyIncomeStatementAccountLabels(nodes []IncomeStatementNode, accountMap map[string]Account) []IncomeStatementNode {
	out := make([]IncomeStatementNode, len(nodes))
	for i, node := range nodes {
		label, alias := accountLabelAlias(node.Account, accountMap)
		node.Label = label
		node.Alias = alias
		node.Children = applyIncomeStatementAccountLabels(node.Children, accountMap)
		out[i] = node
	}
	return out
}

type NetWorthPoint struct {
	Date        string `json:"date"`
	Assets      int    `json:"assets"`
	Liabilities int    `json:"liabilities"`
	NetWorth    int    `json:"netWorth"`
}

type AccountDetailRow struct {
	Date      string      `json:"date"`
	Payee     string      `json:"payee"`
	Narration string      `json:"narration"`
	Change    int         `json:"change"`
	Balance   int         `json:"balance"`
	Txn       Transaction `json:"txn"`
}

var (
	commodityPattern    = `[A-Z][A-Z0-9._-]*`
	includeRe           = regexp.MustCompile(`^include\s+"([^"]+)"\s*$`)
	creditCardAccountRe = regexp.MustCompile(`(?i)(^|:)(CreditCard|Credit|Card)(:|$)|信用卡|贷记卡`)
	wealthAccountRe     = regexp.MustCompile(`(?i)(^|:)(Wealth|Fund|Stock|Bond|HousingFund|Insurance)(:|$)|理财|稳利宝|增利宝|余利宝|余额宝|零钱通|基金|债券|股票|保险|黄金|存单|定期`)
)

func mainBeanPath(cfg Config) string {
	if cfg.localTransport && cfg.localEntrypoint != "" {
		return filepath.Join(cfg.LedgerRoot, cfg.localEntrypoint)
	}
	return filepath.Join(cfg.LedgerRoot, "main.bean")
}
func accountsBeanPath(cfg Config) string { return filepath.Join(cfg.LedgerRoot, "accounts.bean") }
func transactionsDir(cfg Config) string  { return filepath.Join(cfg.LedgerRoot, "transactions") }

func transactionFileForDate(cfg Config, date string) string {
	if len(date) < 7 {
		return filepath.Join(transactionsDir(cfg), "invalid.bean")
	}
	return filepath.Join(transactionsDir(cfg), date[:4], date[5:7]+".bean")
}

func ReadLedgerLines(entry string, seen map[string]bool) ([]BeanLine, error) {
	full, err := filepath.Abs(entry)
	if err != nil {
		return nil, err
	}
	if seen[full] {
		return nil, nil
	}
	seen[full] = true
	text, err := os.ReadFile(full)
	if err != nil {
		return nil, err
	}
	dir := filepath.Dir(full)
	var out []BeanLine
	for i, line := range strings.Split(string(text), "\n") {
		line = strings.TrimSuffix(line, "\r")
		if m := includeRe.FindStringSubmatch(strings.TrimSpace(line)); m != nil {
			out = append(out, BeanLine{File: full, Line: i + 1, Text: line})
			files, err := includedFiles(dir, m[1])
			if err != nil {
				return nil, err
			}
			for _, file := range files {
				lines, err := ReadLedgerLines(file, seen)
				if err != nil {
					return nil, err
				}
				out = append(out, lines...)
			}
			continue
		}
		out = append(out, BeanLine{File: full, Line: i + 1, Text: line})
	}
	return out, nil
}

// includedFiles names the files an include directive in dir covers: one for a
// plain path, whether or not it exists, and every match of a glob.
func includedFiles(dir, include string) ([]string, error) {
	pattern := filepath.Join(dir, include)
	if !strings.ContainsAny(include, "*?[") {
		return []string{pattern}, nil
	}
	files, err := filepath.Glob(pattern)
	if err == nil && len(files) == 0 {
		err = fmt.Errorf("ledger include has no matching files: %s", include)
	}
	return files, err
}

func transactionHash(lines []string) string {
	h := sha256.Sum256([]byte(strings.TrimRight(strings.Join(lines, "\n"), "\n")))
	return hex.EncodeToString(h[:])[:16]
}

func ParseTransactions(lines []BeanLine) []Transaction {
	return TransactionsFromBeanEntries(ParseBeanLines(lines).Entries)
}

func TransactionsFromBeanEntries(entries []BeanEntry) []Transaction {
	txns := make([]Transaction, 0, len(entries))
	balances := map[string]map[string]int{}
	pads := map[string]BeanEntry{}
	for _, entry := range entries {
		switch entry.Kind {
		case "transaction":
			txn := Transaction{
				Date:      entry.Date,
				Payee:     entry.Payee,
				Narration: entry.Narration,
				Metadata:  entry.Metadata,
				Tags:      entry.Tags,
				Links:     entry.Links,
				Postings:  finalizeParsedPostings(entry.Postings),
				Entry:     EditableLedgerEntryFromBeanTransaction(entry),
				Source:    TransactionSource{File: entry.File, Line: entry.Line, Hash: transactionHash(entry.RawLines)},
			}
			txns = append(txns, txn)
			applyPostingsToBalances(balances, txn.Postings)
		case "pad":
			pads[entry.Account] = entry
		case "balance":
			pad, ok := pads[entry.Account]
			if !ok {
				continue
			}
			diff := entry.Amount - balances[entry.Account][entry.Currency]
			if diff != 0 {
				txn := Transaction{
					Date:      pad.Date,
					Narration: "Padding inserted for Balance of " + fromCents(entry.Amount) + " " + entry.Currency + " for difference " + fromCents(diff) + " " + entry.Currency,
					Postings: []Posting{
						{Account: entry.Account, Amount: diff, Currency: entry.Currency},
						{Account: pad.Account2, Amount: -diff, Currency: entry.Currency},
					},
					Source: TransactionSource{File: pad.File, Line: pad.Line, Hash: transactionHash(pad.RawLines)},
				}
				txns = append(txns, txn)
				applyPostingsToBalances(balances, txn.Postings)
			}
			delete(pads, entry.Account)
		}
	}
	return txns
}

func LedgerEntryFromBeanTransaction(entry BeanEntry) LedgerEntry {
	postings := make([]EntryPosting, 0, len(entry.Postings))
	costSpecs := transactionPostingCostSpecs(entry.RawLines)
	for index, posting := range entry.Postings {
		row := EntryPosting{
			Account:  posting.Account,
			Flag:     posting.Flag,
			Amount:   posting.Quantity.Number,
			Currency: posting.Quantity.Currency,
		}
		if index < len(costSpecs) {
			row.CostSpec = costSpecs[index]
		}
		if posting.CostCurrency != "" {
			row.CostKind = "unit"
			if posting.TotalCost {
				row.CostKind = "total"
			}
			row.CostAmount = posting.Cost.Number
			row.CostCurrency = posting.Cost.Currency
		}
		if posting.PriceCurrency != "" {
			row.PriceKind = "unit"
			if posting.TotalPrice {
				row.PriceKind = "total"
			}
			row.PriceAmount = posting.Price.Number
			row.PriceCurrency = posting.Price.Currency
		}
		postings = append(postings, row)
	}
	currency := ""
	for _, posting := range postings {
		if posting.Currency != "" {
			currency = posting.Currency
			break
		}
	}
	return LedgerEntry{
		Kind:        "transaction",
		Date:        entry.Date,
		Flag:        entry.Flag,
		Payee:       entry.Payee,
		Narration:   entry.Narration,
		Metadata:    entry.Metadata,
		Tags:        append([]string{}, entry.Tags...),
		Links:       append([]string{}, entry.Links...),
		Postings:    postings,
		Currency:    currency,
		Confidence:  1,
		NeedsReview: false,
		Questions:   []string{},
	}
}

func EditableLedgerEntryFromBeanTransaction(entry BeanEntry) *LedgerEntry {
	// Blank and whole-line comment lines after the last posting or metadata line
	// belong to the gap before the next directive, not to this entry. The writer
	// leaves them in place, so they cannot be lost by an edit.
	entry.RawLines = entry.RawLines[:ledgercore.TrailingTriviaStart(entry.RawLines)]
	if !transactionMetadataRoundTrips(entry) || !transactionNumbersRoundTrip(entry) || !transactionStringsRoundTrip(entry) {
		return nil
	}
	editable := LedgerEntryFromBeanTransaction(entry)
	return &editable
}

func transactionNumbersRoundTrip(entry BeanEntry) bool {
	for lineIndex, rawLine := range entry.RawLines {
		if lineIndex == 0 {
			continue
		}
		tokens := scanBeanLine(strings.TrimSpace(rawLine))
		if len(tokens) == 0 {
			continue
		}
		index := 0
		if isPostingFlag(tokens[index].Value) {
			index++
		}
		if index >= len(tokens) || !isBeanAccount(tokens[index].Value) {
			continue
		}
		index++
		if index == len(tokens) {
			continue
		}
		if _, next, ok := parseBeanAmountTokens(tokens[index:]); ok {
			if _, direct := directNumberText(tokens[index : index+next-1]); !direct {
				return false
			}
			index += next
		} else {
			return false
		}
		for index < len(tokens) {
			switch tokens[index].Value {
			case "{", "{{":
				_, next, ok := parseCostTokenSpan(tokens[index:])
				if !ok {
					return false
				}
				if err := validateCostSpec(renderBeanTokens(tokens[index : index+next])); err != nil {
					return false
				}
				index += next
			case "@", "@@":
				_, next, ok := parseBeanAmountTokens(tokens[index+1:])
				if !ok {
					return false
				}
				if _, direct := directNumberText(tokens[index+1 : index+next]); !direct {
					return false
				}
				index += next + 1
			default:
				return false
			}
		}
	}
	return true
}

func transactionStringsRoundTrip(entry BeanEntry) bool {
	for _, rawLine := range entry.RawLines {
		inQuote, escaped := false, false
		for _, char := range rawLine {
			if escaped {
				switch char {
				case '"', '\\', 'n', 't', 'r', 'b', 'f':
				default:
					return false
				}
				escaped = false
				continue
			}
			if inQuote && char == '\\' {
				escaped = true
				continue
			}
			if char == '"' {
				inQuote = !inQuote
			}
		}
		if inQuote || escaped {
			return false
		}
	}
	return true
}

func transactionMetadataRoundTrips(entry BeanEntry) bool {
	rawMetadataKeys := map[string]bool{}
	postingIndent := -1
	for index, rawLine := range entry.RawLines {
		if hasBeanComment(rawLine) {
			return false
		}
		if index == 0 {
			continue
		}
		trimmed := strings.TrimSpace(rawLine)
		if trimmed == "" || strings.HasPrefix(trimmed, ";") {
			continue
		}
		tokens := scanBeanLine(trimmed)
		if _, ok := parsePostingTokens(tokens); ok {
			postingIndent = beanIndentWidth(rawLine)
			continue
		}
		key, _, ok := parseMetadataLine(tokens)
		if !ok {
			continue
		}
		if postingIndent >= 0 && beanIndentWidth(rawLine) > postingIndent {
			return false
		}
		if !metadataTokensRoundTrip(tokens[1:]) {
			return false
		}
		rawMetadataKeys[key] = true
	}
	if len(rawMetadataKeys) != len(entry.Metadata) {
		return false
	}
	for key := range entry.Metadata {
		if !rawMetadataKeys[key] {
			return false
		}
	}
	return true
}

func hasBeanComment(rawLine string) bool {
	inQuote, escaped := false, false
	for _, char := range rawLine {
		if escaped {
			escaped = false
			continue
		}
		if inQuote && char == '\\' {
			escaped = true
			continue
		}
		if char == '"' {
			inQuote = !inQuote
			continue
		}
		if char == ';' && !inQuote {
			return true
		}
	}
	return false
}

func metadataTokensRoundTrip(tokens []beanToken) bool {
	if len(tokens) == 0 {
		return true
	}
	if len(tokens) != 1 {
		return false
	}
	if tokens[0].Kind == beanTokenString {
		return true
	}
	switch tokens[0].Value {
	case "TRUE", "FALSE", "NULL":
		return true
	default:
		return false
	}
}

func beanIndentWidth(value string) int {
	width := 0
	for _, char := range value {
		switch char {
		case ' ':
			width++
		case '\t':
			width += 4
		default:
			return width
		}
	}
	return width
}

func transactionPostingCostSpecs(rawLines []string) []string {
	specs := []string{}
	for _, rawLine := range rawLines {
		tokens := scanBeanLine(strings.TrimSpace(rawLine))
		if _, ok := parsePostingTokens(tokens); !ok {
			continue
		}
		spec := ""
		for index, token := range tokens {
			if token.Value != "{" && token.Value != "{{" {
				continue
			}
			if _, next, ok := parseCostTokenSpan(tokens[index:]); ok {
				spec = renderBeanTokens(tokens[index : index+next])
			}
			break
		}
		specs = append(specs, spec)
	}
	return specs
}

func renderBeanTokens(tokens []beanToken) string {
	parts := make([]string, len(tokens))
	for index, token := range tokens {
		switch token.Kind {
		case beanTokenString:
			parts[index] = `"` + escapeBean(token.Value) + `"`
		case beanTokenTag:
			parts[index] = "#" + token.Value
		case beanTokenLink:
			parts[index] = "^" + token.Value
		default:
			parts[index] = token.Value
		}
	}
	return strings.Join(parts, " ")
}

func AttachEditableTransactionEntries(transactions []Transaction, entries []BeanEntry) {
	bySource := make(map[string]LedgerEntry, len(entries))
	for _, entry := range entries {
		if entry.Kind != "transaction" {
			continue
		}
		if editable := EditableLedgerEntryFromBeanTransaction(entry); editable != nil {
			key := fmt.Sprintf("%s:%d", entry.File, entry.Line)
			bySource[key] = *editable
		}
	}
	for index := range transactions {
		key := fmt.Sprintf("%s:%d", transactions[index].Source.File, transactions[index].Source.Line)
		if entry, ok := bySource[key]; ok {
			entryCopy := entry
			transactions[index].Entry = &entryCopy
		}
	}
}

func applyPostingsToBalances(balances map[string]map[string]int, postings []Posting) {
	for _, posting := range postings {
		currency := posting.Currency
		if currency == "" {
			currency = "CNY"
		}
		if balances[posting.Account] == nil {
			balances[posting.Account] = map[string]int{}
		}
		balances[posting.Account][currency] += posting.Amount
	}
}

func finalizeParsedPostings(parsed []parsedPosting) []Posting {
	blankCount := 0
	var inferred *Posting
	for _, posting := range parsed {
		if posting.Blank {
			blankCount++
		}
	}
	if blankCount == 1 {
		imbalance := map[string]int{}
		for _, posting := range parsed {
			if posting.Blank {
				continue
			}
			amount := posting.Amount
			currency := posting.Currency
			switch {
			case posting.TotalCost && posting.CostCurrency != "":
				amount = posting.CostAmount
				currency = posting.CostCurrency
			case posting.CostAmount != 0 && posting.CostCurrency != "":
				amount = int(math.Round(float64(posting.Amount) * float64(posting.CostAmount) / 100))
				currency = posting.CostCurrency
			case posting.TotalPrice && posting.PriceCurrency != "":
				amount = posting.PriceAmount
				currency = posting.PriceCurrency
			case posting.PriceAmount != 0 && posting.PriceCurrency != "":
				amount = int(math.Round(float64(posting.Amount) * float64(posting.PriceAmount) / 100))
				currency = posting.PriceCurrency
			}
			if currency != "" {
				imbalance[currency] += amount
			}
		}
		var currency string
		var amount int
		for itemCurrency, itemAmount := range imbalance {
			if itemAmount == 0 {
				continue
			}
			if currency != "" {
				currency = ""
				break
			}
			currency = itemCurrency
			amount = itemAmount
		}
		if currency != "" {
			inferred = &Posting{Amount: -amount, Currency: currency}
		}
	}
	out := make([]Posting, 0, len(parsed))
	for _, posting := range parsed {
		if posting.Blank {
			if inferred != nil {
				out = append(out, Posting{Account: posting.Account, Amount: inferred.Amount, Currency: inferred.Currency})
			}
			continue
		}
		out = append(out, posting.Posting)
	}
	return out
}

func ParseBalances(lines []BeanLine) []BalanceAssertion {
	return BalanceAssertionsFromBeanEntries(ParseBeanLines(lines).Entries)
}

func BalanceAssertionsFromBeanEntries(entries []BeanEntry) []BalanceAssertion {
	var out []BalanceAssertion
	for _, entry := range entries {
		if entry.Kind == "balance" {
			out = append(out, BalanceAssertion{Date: entry.Date, Account: entry.Account, Amount: entry.Amount, Currency: entry.Currency})
		}
	}
	return out
}

func ParseCommodities(lines []BeanLine) []string {
	return CommoditiesFromBeanEntries(ParseBeanLines(lines).Entries)
}

func CommoditiesFromBeanEntries(entries []BeanEntry) []string {
	seen := map[string]bool{}
	for _, entry := range entries {
		if entry.Kind == "commodity" {
			seen[entry.Currency] = true
		}
	}
	out := make([]string, 0, len(seen))
	for commodity := range seen {
		out = append(out, commodity)
	}
	sort.Strings(out)
	return out
}

func ParsePrices(lines []BeanLine) []Price {
	return PricesFromBeanEntries(ParseBeanLines(lines).Entries)
}

func PricesFromBeanEntries(entries []BeanEntry) []Price {
	var out []Price
	for _, entry := range entries {
		if entry.Kind == "price" {
			out = append(out, Price{Date: entry.Date, Currency: entry.Currency, Amount: entry.Amount, AmountValue: entry.AmountValue, QuoteCurrency: entry.QuoteCurrency})
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Date == out[j].Date {
			if out[i].Currency == out[j].Currency {
				return out[i].QuoteCurrency < out[j].QuoteCurrency
			}
			return out[i].Currency < out[j].Currency
		}
		return out[i].Date < out[j].Date
	})
	return out
}

func ParseAccounts(cfg Config) ([]Account, error) {
	lines, err := ReadLedgerLines(mainBeanPath(cfg), map[string]bool{})
	if err != nil {
		return nil, err
	}
	return AccountsFromBeanEntries(ParseBeanLines(lines).Entries), nil
}

func AccountsFromBeanEntries(entries []BeanEntry) []Account {
	accounts := map[string]*Account{}
	for _, entry := range entries {
		switch entry.Kind {
		case "open":
			acct := &Account{Account: entry.Account, OpenDate: entry.Date, Currency: primaryOpenCurrency(strings.Join(entry.Currencies, ",")), Label: entry.Account, Group: accountGroup(entry.Account, nil, nil), Active: true, Metadata: map[string]MetadataValue{}}
			for key, value := range entry.Metadata {
				acct.Metadata[key] = value
			}
			applyAccountMetadata(acct)
			accounts[entry.Account] = acct
		case "close":
			if acct := accounts[entry.Account]; acct != nil {
				closeDate := entry.Date
				acct.CloseDate = &closeDate
				acct.Active = false
			}
		}
	}
	out := make([]Account, 0, len(accounts))
	for _, acct := range accounts {
		out = append(out, *acct)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Account < out[j].Account })
	return out
}

func primaryOpenCurrency(raw string) string {
	parts := strings.Split(raw, ",")
	if len(parts) == 0 {
		return ""
	}
	return strings.TrimSpace(parts[0])
}

func applyAccountMetadata(acct *Account) {
	if acct == nil {
		return
	}
	if value, ok := acct.Metadata["alias"]; ok {
		if alias, ok := value.(string); ok {
			acct.Alias = &alias
			label := strings.TrimSpace(strings.Split(alias, "/")[0])
			if label != "" {
				acct.Label = label
			}
		}
	}
	acct.Group = accountGroup(acct.Account, acct.Metadata, acct.Alias)
}

func defaultAccountCurrency(account, currency string) string {
	currency = strings.TrimSpace(currency)
	if currency != "" {
		return currency
	}
	if strings.HasPrefix(account, "Assets:") || strings.HasPrefix(account, "Liabilities:") {
		return "CNY"
	}
	return ""
}

func accountGroup(account string, metadata map[string]MetadataValue, alias *string) string {
	if metadata != nil {
		for _, key := range []string{"group", "account-group", "asset-class", "type"} {
			if value, ok := metadata[key].(string); ok {
				if group := normalizeGroup(value); group != "" {
					return group
				}
			}
		}
	}
	haystack := account
	if alias != nil {
		haystack += " " + *alias
	}
	switch {
	case strings.HasPrefix(account, "Expenses:"):
		return "expense"
	case strings.HasPrefix(account, "Income:"):
		return "income"
	case strings.HasPrefix(account, "Equity:"):
		return "equity"
	case strings.HasPrefix(account, "Assets:Receivable"), strings.HasPrefix(account, "Liabilities:Payable"):
		return "receivable"
	case strings.HasPrefix(account, "Liabilities:") && creditCardAccountRe.MatchString(haystack):
		return "credit"
	case strings.HasPrefix(account, "Liabilities:"):
		return "liability"
	case wealthAccountRe.MatchString(haystack):
		return "wealth"
	case strings.HasPrefix(account, "Assets:"):
		return "cash"
	default:
		return "other"
	}
}

func normalizeGroup(value string) string {
	aliases := map[string]string{
		"cash": "cash", "checking": "cash", "bank": "cash", "现金": "cash", "活期": "cash",
		"wealth": "wealth", "investment": "wealth", "invest": "wealth", "asset": "wealth", "理财": "wealth", "投资": "wealth", "基金": "wealth",
		"credit": "credit", "credit-card": "credit", "creditcard": "credit", "信用卡": "credit",
		"liability": "liability", "liabilities": "liability", "debt": "liability", "负债": "liability", "债务": "liability",
		"receivable": "receivable", "payable": "receivable", "应收": "receivable", "应付": "receivable",
		"expense": "expense", "expenses": "expense", "支出": "expense",
		"income": "income", "收入": "income",
		"equity": "equity", "权益": "equity",
		"other": "other", "其他": "other",
	}
	normalized := strings.ReplaceAll(strings.ReplaceAll(strings.ToLower(strings.TrimSpace(value)), " ", "-"), "_", "-")
	if group := aliases[normalized]; group != "" {
		return group
	}
	return aliases[strings.TrimSpace(value)]
}

func CurrentBalances(txns []Transaction) map[string]map[string]int {
	balances := map[string]map[string]int{}
	for _, txn := range txns {
		for _, posting := range txn.Postings {
			currency := posting.Currency
			if currency == "" {
				currency = "CNY"
			}
			if balances[posting.Account] == nil {
				balances[posting.Account] = map[string]int{}
			}
			balances[posting.Account][currency] += posting.Amount
		}
	}
	return balances
}

func NativeAccountBalances(balances map[string]map[string]int, accounts []Account) map[string]int {
	return nativeAccountBalances(balances, accountByName(accounts))
}

func nativeAccountBalances(balances map[string]map[string]int, accountMap map[string]Account) map[string]int {
	out := map[string]int{}
	for account, byCurrency := range balances {
		if acct, ok := accountMap[account]; ok && acct.Currency != "" {
			out[account] = byCurrency[acct.Currency]
			continue
		}
		if len(byCurrency) == 1 {
			for _, amount := range byCurrency {
				out[account] = amount
			}
		}
	}
	return out
}

func AccountBalanceRows(balances map[string]map[string]int, prices []Price, date string) []AccountBalance {
	return AccountBalanceRowsInCurrency(balances, prices, date, "CNY")
}

func AccountBalanceRowsInCurrency(balances map[string]map[string]int, prices []Price, date, valuationCurrency string) []AccountBalance {
	return AccountBalanceRowsWithPriceIndex(balances, NewPriceIndex(prices), date, valuationCurrency)
}

func AccountBalanceRowsWithPriceIndex(balances map[string]map[string]int, priceIndex PriceIndex, date string, rawValuationCurrency ...string) []AccountBalance {
	valuationCurrency := normalizeValuationCurrency(firstRawValuationCurrency(rawValuationCurrency))
	rows := []AccountBalance{}
	for account, byCurrency := range balances {
		for currency, amount := range byCurrency {
			valuation, ok := priceIndex.Valuation(amount, currency, valuationCurrency, date)
			rows = append(rows, AccountBalance{
				Account:           account,
				Currency:          currency,
				Amount:            amount,
				ValuationCurrency: valuationCurrency,
				Valuation:         valuation,
				ValuationMissing:  !ok,
			})
		}
	}
	sort.Slice(rows, func(i, j int) bool {
		if rows[i].Account == rows[j].Account {
			return rows[i].Currency < rows[j].Currency
		}
		return rows[i].Account < rows[j].Account
	})
	return rows
}

func firstRawValuationCurrency(values []string) string {
	if len(values) == 0 {
		return "CNY"
	}
	return values[0]
}

type PriceIndex struct {
	byPair map[string][]Price
	// rates holds the exact rate of each byPair row, at the same position.
	rates    map[string][]priceRate
	pairKeys []string
}

func NewPriceIndex(prices []Price) PriceIndex {
	index := PriceIndex{byPair: map[string][]Price{}, rates: map[string][]priceRate{}}
	for _, price := range prices {
		key := pricePairKey(price.Currency, price.QuoteCurrency)
		if _, ok := index.byPair[key]; !ok {
			index.pairKeys = append(index.pairKeys, key)
		}
		index.byPair[key] = append(index.byPair[key], price)
	}
	sort.Strings(index.pairKeys)
	for key := range index.byPair {
		rows := index.byPair[key]
		// Stable: of two prices on one day the later one in the ledger wins.
		sort.SliceStable(rows, func(i, j int) bool { return rows[i].Date < rows[j].Date })
		rates := make([]priceRate, len(rows))
		for i := range rows {
			rates[i] = newPriceRate(rows[i])
		}
		index.rates[key] = rates
	}
	return index
}

func (index PriceIndex) Valuation(amount int, currency, targetCurrency string, date string) (int, bool) {
	return index.valuation(amount, currency, targetCurrency, date, nil)
}

// valuation keeps the currencies already tried on the way in seen, which is
// nil until a value has to go through another one.
func (index PriceIndex) valuation(amount int, currency, targetCurrency string, date string, seen map[string]bool) (int, bool) {
	currency = normalizeValuationCurrency(currency)
	targetCurrency = normalizeValuationCurrency(targetCurrency)
	if currency == targetCurrency {
		return amount, true
	}
	if rate, ok := index.latestRate(currency, targetCurrency, date); ok {
		return rate.convert(amount)
	}
	if rate, ok := index.latestRate(targetCurrency, currency, date); ok && rate.units != 0 {
		return rate.invert(amount)
	}
	if seen[currency] {
		return 0, false
	}
	if seen == nil {
		seen = map[string]bool{}
	}
	seen[currency] = true
	for _, key := range index.pairKeys {
		base, quote := splitPricePairKey(key)
		if base == currency {
			if value, ok := index.convertVia(base, quote, date, amount); ok {
				if converted, ok := index.valuation(value, quote, targetCurrency, date, cloneSeenCurrencies(seen)); ok {
					return converted, true
				}
			}
		}
		if quote == currency {
			if value, ok := index.invertVia(base, quote, date, amount); ok {
				if converted, ok := index.valuation(value, base, targetCurrency, date, cloneSeenCurrencies(seen)); ok {
					return converted, true
				}
			}
		}
	}
	return 0, false
}

// convertVia values amount, in base, at the latest base/quote rate.
func (index PriceIndex) convertVia(base, quote, date string, amount int) (int, bool) {
	rate, ok := index.latestRate(base, quote, date)
	if !ok {
		return 0, false
	}
	return rate.convert(amount)
}

// invertVia values amount, in quote, at the inverse of the latest base/quote rate.
func (index PriceIndex) invertVia(base, quote, date string, amount int) (int, bool) {
	rate, ok := index.latestRate(base, quote, date)
	if !ok || rate.units == 0 {
		return 0, false
	}
	return rate.invert(amount)
}

func (index PriceIndex) latestRate(currency, quoteCurrency string, date string) (priceRate, bool) {
	key := pricePairKey(currency, quoteCurrency)
	prices := index.byPair[key]
	i := len(prices)
	if date != "" {
		i = sort.Search(len(prices), func(i int) bool { return prices[i].Date > date })
	}
	if i == 0 {
		return priceRate{}, false
	}
	return index.rates[key][i-1], true
}

func pricePairKey(currency, quoteCurrency string) string {
	return normalizeValuationCurrency(currency) + "\x00" + normalizeValuationCurrency(quoteCurrency)
}

func splitPricePairKey(key string) (string, string) {
	currency, quoteCurrency, _ := strings.Cut(key, "\x00")
	return currency, quoteCurrency
}

func cloneSeenCurrencies(seen map[string]bool) map[string]bool {
	out := make(map[string]bool, len(seen))
	for currency, value := range seen {
		out[currency] = value
	}
	return out
}

func ValuationInCNY(amount int, currency string, prices []Price, date string) (int, bool) {
	return ValuationInCurrency(amount, currency, "CNY", prices, date)
}

func ValuationInCurrency(amount int, currency, targetCurrency string, prices []Price, _ string) (int, bool) {
	return NewPriceIndex(prices).Valuation(amount, currency, targetCurrency, "")
}

func ValuationInCurrencyAt(amount int, currency, targetCurrency string, prices []Price, date string) (int, bool) {
	return NewPriceIndex(prices).Valuation(amount, currency, targetCurrency, date)
}

func normalizeValuationCurrency(currency string) string {
	currency = strings.ToUpper(strings.TrimSpace(currency))
	if currency == "" {
		return "CNY"
	}
	return currency
}

func ValidValuationCurrency(raw string, commodities []string) string {
	currency := normalizeValuationCurrency(raw)
	for _, commodity := range commodities {
		if currency == commodity {
			return currency
		}
	}
	return "CNY"
}

func postingValuationInCNY(posting Posting, prices []Price, date string) int {
	return postingValuationInCurrency(posting, prices, date, "CNY")
}

func postingValuationInCurrency(posting Posting, prices []Price, date, valuationCurrency string) int {
	value, ok := NewPriceIndex(prices).Valuation(posting.Amount, posting.Currency, valuationCurrency, "")
	if !ok {
		return 0
	}
	return value
}

func postingValuationWithPriceIndex(posting Posting, priceIndex PriceIndex, date, valuationCurrency string) int {
	value, ok := priceIndex.Valuation(posting.Amount, posting.Currency, valuationCurrency, date)
	if !ok {
		return 0
	}
	return value
}

func MonthSummary(start, end string, txns []Transaction, prices []Price) Summary {
	return MonthSummaryInCurrency(start, end, txns, prices, "CNY")
}

func MonthSummaryInCurrency(start, end string, txns []Transaction, prices []Price, valuationCurrency string) Summary {
	return MonthSummaryWithPriceIndex(start, end, txns, NewPriceIndex(prices), valuationCurrency)
}

func MonthSummaryWithPriceIndex(start, end string, txns []Transaction, priceIndex PriceIndex, valuationCurrency string) Summary {
	valuationCurrency = normalizeValuationCurrency(valuationCurrency)
	summary := Summary{Days: map[string]map[string]int{}, Categories: map[string]int{}}
	for _, txn := range txns {
		if txn.Date < start || txn.Date >= end {
			continue
		}
		day := txn.Date[8:10]
		if summary.Days[day] == nil {
			summary.Days[day] = map[string]int{"income": 0, "expense": 0}
		}
		for _, posting := range txn.Postings {
			amount := postingValuationWithPriceIndex(posting, priceIndex, "", valuationCurrency)
			if strings.HasPrefix(posting.Account, "Income:") {
				summary.Income += -amount
				summary.Days[day]["income"] += -amount
			}
			if strings.HasPrefix(posting.Account, "Expenses:") {
				summary.Expense += amount
				summary.Days[day]["expense"] += amount
				summary.Categories[posting.Account] += amount
			}
		}
	}
	summary.Net = summary.Income - summary.Expense
	summary.Currency = valuationCurrency
	return summary
}

type incomeStatementAggregate struct {
	Amount int
	Txns   map[string]struct{}
}

type incomeStatementBuildNode struct {
	Node IncomeStatementNode
	Txns map[string]struct{}
}

func IncomeStatementTree(start, end string, txns []Transaction) ([]IncomeStatementNode, []IncomeStatementNode, int, int, int) {
	return IncomeStatementTreeInCurrency(start, end, txns, nil, "CNY")
}

func IncomeStatementTreeInCurrency(start, end string, txns []Transaction, prices []Price, valuationCurrency string) ([]IncomeStatementNode, []IncomeStatementNode, int, int, int) {
	incomeMap := map[string]incomeStatementAggregate{}
	expenseMap := map[string]incomeStatementAggregate{}
	priceIndex := NewPriceIndex(prices)

	for i, txn := range txns {
		if txn.Date < start || txn.Date >= end {
			continue
		}
		txnID := txn.Source.File + ":" + strconv.Itoa(txn.Source.Line)
		if txnID == ":0" {
			txnID = txn.Date + ":" + strconv.Itoa(i)
		}
		for _, posting := range txn.Postings {
			if strings.HasPrefix(posting.Account, "Income:") {
				addIncomeStatementAmount(incomeMap, posting.Account, -postingValuationWithPriceIndex(posting, priceIndex, "", valuationCurrency), txnID)
			}
			if strings.HasPrefix(posting.Account, "Expenses:") {
				addIncomeStatementAmount(expenseMap, posting.Account, postingValuationWithPriceIndex(posting, priceIndex, "", valuationCurrency), txnID)
			}
		}
	}

	income := publicIncomeStatementNodes(buildIncomeStatementNodes("Income", incomeMap))
	expense := publicIncomeStatementNodes(buildIncomeStatementNodes("Expenses", expenseMap))
	totalIncome := 0
	for _, node := range income {
		totalIncome += node.Amount
	}
	totalExpense := 0
	for _, node := range expense {
		totalExpense += node.Amount
	}
	return income, expense, totalIncome, totalExpense, totalIncome - totalExpense
}

func addIncomeStatementAmount(target map[string]incomeStatementAggregate, account string, amount int, txnID string) {
	entry := target[account]
	if entry.Txns == nil {
		entry.Txns = map[string]struct{}{}
	}
	entry.Amount += amount
	entry.Txns[txnID] = struct{}{}
	target[account] = entry
}

func buildIncomeStatementNodes(root string, data map[string]incomeStatementAggregate) []incomeStatementBuildNode {
	prefix := root + ":"
	direct := map[string]incomeStatementAggregate{}
	for account, aggregate := range data {
		if !strings.HasPrefix(account, prefix) {
			continue
		}
		rest := strings.TrimPrefix(account, prefix)
		childKey := rest
		if colon := strings.Index(rest, ":"); colon >= 0 {
			childKey = rest[:colon]
		}
		childFull := root + ":" + childKey
		node := direct[childFull]
		if node.Txns == nil {
			node.Txns = map[string]struct{}{}
		}
		if childFull == account {
			node.Amount += aggregate.Amount
			for txnID := range aggregate.Txns {
				node.Txns[txnID] = struct{}{}
			}
		}
		direct[childFull] = node
	}

	keys := make([]string, 0, len(direct))
	for account := range direct {
		keys = append(keys, account)
	}
	sort.Strings(keys)

	nodes := make([]incomeStatementBuildNode, 0, len(keys))
	for _, account := range keys {
		directNode := direct[account]
		children := buildIncomeStatementNodes(account, data)
		amount := directNode.Amount
		txns := map[string]struct{}{}
		for txnID := range directNode.Txns {
			txns[txnID] = struct{}{}
		}
		for _, child := range children {
			amount += child.Node.Amount
			for txnID := range child.Txns {
				txns[txnID] = struct{}{}
			}
		}
		publicChildren := publicIncomeStatementNodes(children)
		nodes = append(nodes, incomeStatementBuildNode{
			Node: IncomeStatementNode{
				Account:  account,
				Label:    account[strings.LastIndex(account, ":")+1:],
				Amount:   amount,
				Children: publicChildren,
				Depth:    strings.Count(account, ":") - 1,
				TxCount:  len(txns),
			},
			Txns: txns,
		})
	}

	sort.Slice(nodes, func(i, j int) bool {
		if nodes[i].Node.Amount == nodes[j].Node.Amount {
			return nodes[i].Node.Account < nodes[j].Node.Account
		}
		return nodes[i].Node.Amount > nodes[j].Node.Amount
	})
	return nodes
}

func publicIncomeStatementNodes(nodes []incomeStatementBuildNode) []IncomeStatementNode {
	public := make([]IncomeStatementNode, 0, len(nodes))
	for _, node := range nodes {
		public = append(public, node.Node)
	}
	return public
}

func NetWorthHistory(txns []Transaction, prices []Price) []NetWorthPoint {
	return NetWorthHistoryInCurrency(txns, prices, "CNY")
}

func NetWorthHistoryInCurrency(txns []Transaction, prices []Price, valuationCurrency string) []NetWorthPoint {
	sorted := append([]Transaction(nil), txns...)
	sort.Slice(sorted, func(i, j int) bool { return sorted[i].Date < sorted[j].Date })
	return netWorthHistoryInCurrencyAsc(sorted, prices, valuationCurrency)
}

func netWorthHistoryInCurrencyAsc(sorted []Transaction, prices []Price, valuationCurrency string) []NetWorthPoint {
	return netWorthHistoryInCurrencySequence(slices.Values(sorted), prices, valuationCurrency)
}

func netWorthHistoryInCurrencySequence(sorted iter.Seq[Transaction], prices []Price, valuationCurrency string) []NetWorthPoint {
	return netWorthHistoryWithPriceIndex(sorted, NewPriceIndex(prices), valuationCurrency)
}

// netWorthHistoryWithPriceIndex values the balances once at the end of each
// day that has transactions, not after every transaction of it.
func netWorthHistoryWithPriceIndex(sorted iter.Seq[Transaction], priceIndex PriceIndex, valuationCurrency string) []NetWorthPoint {
	valuationCurrency = normalizeValuationCurrency(valuationCurrency)
	// Only these two groups count, so no other balance is kept.
	assets, liabilities := map[string]map[string]int{}, map[string]map[string]int{}
	total := func(balances map[string]map[string]int, date string) int {
		sum := 0
		for _, byCurrency := range balances {
			for currency, amount := range byCurrency {
				if value, ok := priceIndex.Valuation(amount, currency, valuationCurrency, date); ok {
					sum += value
				}
			}
		}
		return sum
	}
	var rows []NetWorthPoint
	started, day := false, ""
	closeDay := func() {
		owned := total(assets, day)
		// Signed, as in balanceTotals: an overpaid card reduces debt.
		owed := -total(liabilities, day)
		rows = append(rows, NetWorthPoint{Date: day, Assets: owned, Liabilities: owed, NetWorth: owned - owed})
	}
	for txn := range sorted {
		if started && txn.Date != day {
			closeDay()
		}
		started, day = true, txn.Date
		for _, posting := range txn.Postings {
			balances := assets
			if strings.HasPrefix(posting.Account, "Liabilities:") {
				balances = liabilities
			} else if !strings.HasPrefix(posting.Account, "Assets:") {
				continue
			}
			currency := posting.Currency
			if currency == "" {
				currency = "CNY"
			}
			if balances[posting.Account] == nil {
				balances[posting.Account] = map[string]int{}
			}
			balances[posting.Account][currency] += posting.Amount
		}
	}
	if started {
		closeDay()
	}
	return rows
}

// Net-worth trend budgets for the accounts chart, which offers 1月…全部 windows
// over the complete history. Day resolution covers the longest bounded window
// (1年) with room for a period that closed a month earlier; older history keeps
// at least one point a week, so no window changes resolution visibly halfway.
const (
	netWorthTrendDailyDays      = 400
	netWorthTrendOlderStepDays  = 7
	netWorthTrendMaxOlderPoints = 600
)

// NetWorthTrendPoints bounds a complete net-worth history for chart display:
// the opening point, the last point of each step before the final
// netWorthTrendDailyDays, then every point inside them. A step is a week, or
// longer once the older history would exceed netWorthTrendMaxOlderPoints, which
// keeps the bootstrap payload small without dropping any stretch of the ledger.
// `rows` must be date-ascending; every point returned is one of them.
func NetWorthTrendPoints(rows []NetWorthPoint) []NetWorthPoint {
	if len(rows) < 2 {
		return rows
	}
	first, firstErr := time.Parse(time.DateOnly, rows[0].Date)
	last, lastErr := time.Parse(time.DateOnly, rows[len(rows)-1].Date)
	if firstErr != nil || lastErr != nil {
		return rows
	}
	daysBetween := func(from, to time.Time) int { return int(to.Sub(from).Hours() / 24) }
	cutoff := last.AddDate(0, 0, -netWorthTrendDailyDays)
	olderDays := daysBetween(first, cutoff)
	if olderDays <= 0 {
		return rows
	}
	step := max(netWorthTrendOlderStepDays, (olderDays+netWorthTrendMaxOlderPoints-1)/netWorthTrendMaxOlderPoints)

	trend := []NetWorthPoint{rows[0]}
	previousStep := -1
	for _, row := range rows[1:] {
		date, err := time.Parse(time.DateOnly, row.Date)
		if err != nil {
			continue
		}
		if !date.Before(cutoff) {
			trend = append(trend, row)
			continue
		}
		// Steps count from the opening day, which stands on its own.
		current := (daysBetween(first, date) - 1) / step
		if current == previousStep {
			trend[len(trend)-1] = row
		} else {
			trend = append(trend, row)
		}
		previousStep = current
	}
	return trend
}

// MonthlyExpensePoint is one calendar month of the overview's spending trend.
type MonthlyExpensePoint struct {
	Month   string `json:"month"`
	Expense int    `json:"expense"`
}

const monthlyExpenseTrendMonths = 12

// MonthlyExpenseTrend returns expense per calendar month for the
// monthlyExpenseTrendMonths months ending with the month that holds the
// period's last day (`end` is exclusive), or today's month when the period
// reaches past today, so 本年 does not chart months that have not happened.
// Months before the ledger's first transaction are left out, so a new ledger
// does not chart an empty history. Postings are valued like
// MonthSummaryWithPriceIndex, so the final month of a one-month period equals
// that period's expense total.
func MonthlyExpenseTrend(txns []Transaction, priceIndex PriceIndex, end, today, valuationCurrency string) []MonthlyExpensePoint {
	endDate, err := time.Parse("2006-01-02", end)
	if err != nil {
		return []MonthlyExpensePoint{}
	}
	last := endDate.AddDate(0, 0, -1)
	if todayDate, err := time.Parse("2006-01-02", today); err == nil && todayDate.Before(last) {
		last = todayDate
	}
	first := time.Date(last.Year(), last.Month(), 1, 0, 0, 0, 0, time.UTC).AddDate(0, -(monthlyExpenseTrendMonths - 1), 0)
	valuationCurrency = normalizeValuationCurrency(valuationCurrency)
	points := make([]MonthlyExpensePoint, monthlyExpenseTrendMonths)
	index := make(map[string]int, monthlyExpenseTrendMonths)
	for i := range points {
		points[i].Month = first.AddDate(0, i, 0).Format("2006-01")
		index[points[i].Month] = i
	}
	windowEnd := first.AddDate(0, monthlyExpenseTrendMonths, 0).Format("2006-01-02")
	earliest := ""
	for _, txn := range txns {
		if len(txn.Date) < 7 || txn.Date >= windowEnd {
			continue
		}
		if earliest == "" || txn.Date < earliest {
			earliest = txn.Date
		}
		i, ok := index[txn.Date[:7]]
		if !ok {
			continue
		}
		for _, posting := range txn.Postings {
			if strings.HasPrefix(posting.Account, "Expenses:") {
				points[i].Expense += postingValuationWithPriceIndex(posting, priceIndex, "", valuationCurrency)
			}
		}
	}
	if earliest == "" {
		return []MonthlyExpensePoint{}
	}
	for len(points) > 0 && points[0].Month < earliest[:7] {
		points = points[1:]
	}
	return points
}

func AccountDetail(account string, txns []Transaction) []AccountDetailRow {
	sorted := append([]Transaction(nil), txns...)
	sort.Slice(sorted, func(i, j int) bool {
		if sorted[i].Date != sorted[j].Date {
			return sorted[i].Date < sorted[j].Date
		}
		return sorted[i].Source.Line < sorted[j].Source.Line
	})
	return AccountDetailFromSorted(account, sorted)
}

func AccountDetailFromSorted(account string, sortedTxns []Transaction) []AccountDetailRow {
	return AccountDetailFromSortedInCurrency(account, "", sortedTxns)
}

func AccountDetailFromSortedInCurrency(account, currency string, sortedTxns []Transaction) []AccountDetailRow {
	return accountDetailFromSequenceInCurrency(account, currency, slices.Values(sortedTxns))
}

func accountDetailFromSequenceInCurrency(account, currency string, sortedTxns iter.Seq[Transaction]) []AccountDetailRow {
	var balance int
	out := make([]AccountDetailRow, 0)
	for txn := range sortedTxns {
		var change int
		matched := false
		for _, posting := range txn.Postings {
			postingCurrency := posting.Currency
			if postingCurrency == "" {
				postingCurrency = "CNY"
			}
			if posting.Account == account && (currency == "" || postingCurrency == currency) {
				change += posting.Amount
				matched = true
			}
		}
		if matched {
			balance += change
			out = append(out, AccountDetailRow{Date: txn.Date, Payee: txn.Payee, Narration: txn.Narration, Change: change, Balance: balance, Txn: txn})
		}
	}

	return out
}

func balanceBefore(account, currency string, txns []Transaction, date string) int {
	var balance int
	for _, txn := range txns {
		if txn.Date >= date {
			continue
		}
		for _, posting := range txn.Postings {
			postingCurrency := posting.Currency
			if postingCurrency == "" {
				postingCurrency = "CNY"
			}
			if posting.Account == account && (currency == "" || postingCurrency == currency) {
				balance += posting.Amount
			}
		}
	}
	return balance
}
