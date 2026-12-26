package app

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	"gopkg.in/yaml.v3"
)

// Placeholders for accounts the user still has to choose. The review page
// treats every account with "Unknown" in its name as not chosen.
const (
	unknownFunding       = "Assets:Unknown"
	unknownTransferOther = "Assets:Unknown:Transfer"
	unknownExpense       = "Expenses:Unknown"
	unknownIncome        = "Income:Unknown"
)

func isMissingImportAccount(account string) bool {
	return account == "" || strings.Contains(strings.ToLower(account), "unknown")
}

// importPlaceholders are the accounts an entry waits under until the person
// chooses one, with the names a ledger shows for them.
var importPlaceholders = []struct{ account, alias string }{
	{unknownFunding, "待确认账户"}, {unknownTransferOther, "待确认的转账对方"},
	{unknownExpense, "待分类支出"}, {unknownIncome, "待分类收入"},
}

// missingImportPlaceholders is the open directives for the placeholders the
// entries use and the ledger lacks. They carry no currency and an early date,
// so a later bill in another currency or from an earlier month fits too.
func missingImportPlaceholders(entries []ImportEntry, open map[string]bool) string {
	used := map[string]bool{}
	for _, entry := range entries {
		used[entry.CategoryAccount], used[entry.FundingAccount] = true, true
		for _, posting := range entry.Postings {
			used[posting.Account] = true
		}
	}
	var directives strings.Builder
	for _, placeholder := range importPlaceholders {
		if used[placeholder.account] && !open[placeholder.account] {
			fmt.Fprintf(&directives, "1970-01-01 open %s\n  alias: %q\n", placeholder.account, placeholder.alias)
		}
	}
	return directives.String()
}

// bookWithoutConfig books a statement in a ledger that has no YAML
// configuration for its channel: both sides start unknown, and
// fillImportAccounts fills in what it can tell.
func bookWithoutConfig(ctx context.Context, s *Server, input importEngineInput, statement importStatement) (importBooking, error) {
	snapshot, err := s.ledgerSnapshotLite(ctx)
	if err != nil {
		return importBooking{}, err
	}
	fallback, err := localDefaultImportCurrency(snapshot.OptionsMap["operating_currency"], snapshot.Commodities)
	if err != nil {
		return importBooking{}, err
	}
	var booking importBooking
	for _, row := range statement.Rows {
		if row.Amount == 0 {
			booking.skip(row, fmt.Sprintf("金额为 0：%s %s %s", row.Date, row.Counterparty, row.Description))
			continue
		}
		// Meituan and JD orders paid through a wallet arrive with that wallet's bill.
		if (input.ProviderID == "meituan" || input.ProviderID == "jd") && (strings.Contains(row.Instrument, "微信") || strings.Contains(row.Instrument, "支付宝")) {
			booking.skip(row, fmt.Sprintf("由%s支付，在那边的账单里导入：%s %s %s", row.Instrument, row.Date, row.Description, fromCents(row.Amount)))
			continue
		}
		if input.ProviderID == "jd" && (strings.HasPrefix(row.Description, "冻结-") || strings.HasPrefix(row.Description, "解冻-")) {
			booking.skip(row, fmt.Sprintf("只是冻结或解冻，没有花钱：%s %s %s", row.Date, row.Description, fromCents(row.Amount)))
			continue
		}
		if input.ProviderID == "cmb" {
			row.Counterparty = row.Description
		}
		currency := valueOr(row.Currency, fallback)
		other := unknownExpense
		switch row.Kind {
		case statementRowIncome:
			other = unknownIncome
		case statementRowTransfer:
			other = unknownTransferOther
		}
		entry := bookedEntry{Lines: []int{row.Line}, Date: row.Date, Payee: row.Counterparty, Narration: row.Description, Metadata: row.Metadata, Unverified: row.Unverified}
		entry.post(other, -row.Amount, currency)
		entry.post(unknownFunding, row.Amount, currency)
		booking.Entries = append(booking.Entries, entry)
		if row.Fee != 0 {
			fee := bookedEntry{FeeOf: row.Line, Date: row.Date, Payee: "手续费", Narration: strings.TrimSpace(row.Counterparty + " " + row.Description)}
			for _, item := range row.Metadata {
				if item.Key == "orderId" {
					item.Value += "-fee"
				}
				fee.Metadata = append(fee.Metadata, item)
			}
			fee.post(unknownExpense, row.Fee, currency)
			fee.post(unknownFunding, -row.Fee, currency)
			booking.Entries = append(booking.Entries, fee)
		}
	}
	return booking, nil
}

// lacksImportConfig reports a local ledger without the channel's YAML file.
func (s *Server) lacksImportConfig(path string) bool {
	if !s.cfg.localTransport {
		return false
	}
	_, err := s.readImportFile(path)
	return errors.Is(err, os.ErrNotExist)
}

// fillImportAccounts chooses accounts in the order the user would expect:
// what they chose before, then the YAML rules (already applied by the
// booker), then what the ledger did last time, then what the bill says. What
// is still unknown stays for the user.
func (s *Server) fillImportAccounts(ctx context.Context, provider string, statement importStatement, booking *importBooking) error {
	remembered, err := s.rememberedImportAccounts()
	if err != nil {
		return err
	}
	accounts := map[string]string{}
	for _, item := range remembered {
		if item.Provider == provider {
			accounts[item.Method] = item.Account
		}
	}
	rows := make(map[int]statementRow, len(statement.Rows))
	for _, row := range statement.Rows {
		rows[row.Line] = row
	}
	var resolver *importAccountResolver
	for index := range booking.Entries {
		entry := &booking.Entries[index]
		line := entry.FeeOf
		if len(entry.Lines) > 0 {
			line = entry.Lines[0]
		}
		row, ok := rows[line]
		if !ok || len(entry.Postings) < 2 {
			continue
		}
		if entry.FeeOf != 0 {
			row.Kind, row.Amount, row.Counterparty, row.CategoryHint = statementRowExpense, -row.Fee, entry.Payee, ""
			row.CounterInstrument = ""
		}
		entry.Hints.Instrument, entry.Hints.CounterInstrument = row.Instrument, row.CounterInstrument
		funding := entry.sidePosting(row.Amount, true)
		if funding < 0 {
			continue
		}
		// A remembered account wins over the YAML rules, except where they
		// tell the two ends of a transfer apart by themselves.
		if account := accounts[row.Instrument]; account != "" && (isMissingImportAccount(entry.Postings[funding].Account) ||
			(row.Kind != statementRowTransfer && row.Kind != statementRowUnknown)) {
			entry.replaceAccount(entry.Postings[funding].Account, account)
		}
		other := entry.sidePosting(row.Amount, false)
		needsFunding := isMissingImportAccount(entry.Postings[funding].Account)
		needsOther := other >= 0 && isMissingImportAccount(entry.Postings[other].Account)
		if !needsFunding && !needsOther {
			continue
		}
		if resolver == nil {
			if resolver, err = s.newImportAccountResolver(ctx); err != nil {
				return err
			}
		}
		if needsFunding {
			if account, basis := resolver.instrument(row.Instrument); account != "" {
				entry.replaceAccount(entry.Postings[funding].Account, account)
				entry.Hints.FundingBasis = basis
			}
		}
		if !needsOther {
			continue
		}
		if len(entry.Lines) > 1 {
			// Both sides of an exchange are the same bank account, unless the
			// configuration says otherwise.
			if !isMissingImportAccount(entry.Postings[funding].Account) {
				entry.replaceAccount(unknownTransferOther, entry.Postings[funding].Account)
			}
			continue
		}
		var account, basis string
		if row.Kind == statementRowTransfer {
			if account = accounts[row.CounterInstrument]; account == "" {
				account, basis = resolver.instrument(row.CounterInstrument)
			}
		} else {
			account, basis = resolver.category(row)
		}
		if account != "" && account != entry.Postings[funding].Account {
			entry.replaceAccount(entry.Postings[other].Account, account)
			entry.Hints.CategoryBasis = basis
		}
	}
	return nil
}

// sidePosting finds the first posting that moves money the way the billed
// account's balance did (own), or the other way.
func (entry *bookedEntry) sidePosting(amount int, own bool) int {
	for index, posting := range entry.Postings {
		if posting.Amount != 0 && (sign(posting.Amount) == sign(amount)) == own {
			return index
		}
	}
	return -1
}

func (entry *bookedEntry) replaceAccount(from, to string) {
	for index := range entry.Postings {
		if entry.Postings[index].Account == from {
			entry.Postings[index].Account = to
		}
	}
}

// importAccountResolver answers from the ledger's accounts and transactions.
type importAccountResolver struct {
	open        []Account
	instruments map[string]string
	categories  map[string]string
}

func (s *Server) newImportAccountResolver(ctx context.Context) (*importAccountResolver, error) {
	snapshot, err := s.alipaySmallPurseSnapshot(ctx)
	if err != nil {
		return nil, err
	}
	return buildImportAccountResolver(snapshot.Accounts, snapshot.Transactions), nil
}

// importHistoryDepth is how many of a merchant's latest transactions must
// agree before their category is suggested.
const importHistoryDepth = 5

func buildImportAccountResolver(accounts []Account, transactions []Transaction) *importAccountResolver {
	resolver := &importAccountResolver{}
	open := map[string]bool{}
	for _, account := range accounts {
		if account.Active {
			open[account.Account] = true
			resolver.open = append(resolver.open, account)
		}
	}
	latest := append([]Transaction(nil), transactions...)
	sort.SliceStable(latest, func(i, j int) bool { return latest[i].Date > latest[j].Date })
	instruments, categories := map[string][]string{}, map[string][]string{}
	note := func(votes map[string][]string, key, account string) {
		if key != "" && open[account] && !isMissingImportAccount(account) && len(votes[key]) < importHistoryDepth {
			votes[key] = append(votes[key], account)
		}
	}
	for _, transaction := range latest {
		category, funding := simpleTransactionAccounts(transaction.Postings)
		if category == "" {
			continue
		}
		note(instruments, metadataString(transaction.Metadata["method"]), funding)
		note(categories, importHistoryKey(category, transaction.Payee, transaction.Narration), category)
	}
	resolver.instruments, resolver.categories = unanimous(instruments), unanimous(categories)
	return resolver
}

// simpleTransactionAccounts returns the category and the funding account of a
// transaction that has exactly one of each.
func simpleTransactionAccounts(postings []Posting) (string, string) {
	category, funding := "", ""
	for _, posting := range postings {
		side := &category
		if importDuplicateFundingAccount(posting.Account) {
			side = &funding
		}
		if *side != "" && *side != posting.Account {
			return "", ""
		}
		*side = posting.Account
	}
	if category == "" || funding == "" || strings.HasPrefix(category, "Equity:") {
		return "", ""
	}
	return category, funding
}

func unanimous(votes map[string][]string) map[string]string {
	out := map[string]string{}
	for key, accounts := range votes {
		agreed := true
		for _, account := range accounts {
			agreed = agreed && account == accounts[0]
		}
		if agreed {
			out[key] = accounts[0]
		}
	}
	return out
}

// importHistoryKey is the merchant a category is remembered for. DEG calls
// every merchant of a CMB card bill "CMB"; the description names it.
func importHistoryKey(category, payee, narration string) string {
	payee = strings.ToLower(strings.TrimSpace(payee))
	if payee == "cmb" {
		payee = strings.ToLower(strings.TrimSpace(narration))
	}
	if payee == "" || payee == "/" {
		return ""
	}
	root, _, _ := strings.Cut(category, ":")
	return root + "|" + payee
}

var importCardTailRe = regexp.MustCompile(`(\d{4})[)）]?$`)

// instrument finds the ledger's account for a wallet or card of the bill.
func (resolver *importAccountResolver) instrument(name string) (string, string) {
	name = strings.TrimSpace(name)
	if name == "" || name == "/" {
		return "", ""
	}
	if account := resolver.instruments[name]; account != "" {
		return account, "history"
	}
	if match := importCardTailRe.FindStringSubmatch(name); match != nil {
		tail := regexp.MustCompile(`(^|\D)` + match[1] + `($|\D)`)
		if account := resolver.onlyFunding(func(account Account) bool {
			return tail.MatchString(account.Account) || tail.MatchString(accountDisplayName(account))
		}); account != "" {
			return account, "card"
		}
	}
	if account := resolver.onlyFunding(func(account Account) bool { return accountDisplayName(account) == name }); account != "" {
		return account, "name"
	}
	return "", ""
}

func accountDisplayName(account Account) string {
	if account.Alias != nil && *account.Alias != "" {
		return *account.Alias
	}
	return account.Label
}

func (resolver *importAccountResolver) onlyFunding(matches func(Account) bool) string {
	found := ""
	for _, account := range resolver.open {
		if !importDuplicateFundingAccount(account.Account) || !matches(account) {
			continue
		}
		if found != "" {
			return ""
		}
		found = account.Account
	}
	return found
}

func (resolver *importAccountResolver) category(row statementRow) (string, string) {
	root := "Expenses"
	if row.Kind == statementRowIncome {
		root = "Income"
	}
	if account := resolver.categories[importHistoryKey(root, row.Counterparty, row.Description)]; account != "" {
		return account, "history"
	}
	if root == "Income" {
		return "", ""
	}
	for _, word := range importCategoryWords[row.CategoryHint] {
		if account := resolver.expenseNamed(word); account != "" {
			return account, "bill"
		}
	}
	return "", ""
}

// expenseNamed finds the broadest open expense account with the word as a
// path segment or in its name.
func (resolver *importAccountResolver) expenseNamed(word string) string {
	best := ""
	for _, account := range resolver.open {
		path, ok := strings.CutPrefix(account.Account, "Expenses:")
		if !ok {
			continue
		}
		matches := strings.Contains(accountDisplayName(account), word)
		for _, segment := range strings.Split(path, ":") {
			matches = matches || strings.EqualFold(segment, word)
		}
		if matches && (best == "" || strings.Count(account.Account, ":") < strings.Count(best, ":")) {
			best = account.Account
		}
	}
	return best
}

// importCategoryWords is how ledgers usually name Alipay's 交易分类.
var importCategoryWords = map[string][]string{
	"餐饮美食": {"餐饮", "Food", "Dining", "Meals"},
	"日用百货": {"日用", "Daily", "Groceries", "Household", "购物", "Shopping"},
	"服饰装扮": {"服饰", "Clothing", "Clothes", "购物", "Shopping"},
	"数码电器": {"数码", "Electronics", "Digital", "购物", "Shopping"},
	"家居家装": {"家居", "居家", "Home", "Furniture"},
	"交通出行": {"交通", "Transport", "Transportation"},
	"爱车养车": {"汽车", "养车", "Car", "Vehicle"},
	"住房物业": {"住房", "居住", "Housing", "Rent"},
	"酒店旅游": {"旅行", "旅游", "Travel"},
	"充值缴费": {"缴费", "水电", "Utilities", "通讯", "Phone", "Communication"},
	"医疗健康": {"医疗", "Health", "Medical", "Healthcare"},
	"文化休闲": {"娱乐", "Entertainment", "Leisure"},
	"教育培训": {"教育", "Education"},
	"运动户外": {"运动", "Sports", "Fitness"},
	"美容美发": {"美容", "Beauty", "PersonalCare"},
	"母婴亲子": {"育儿", "母婴", "Kids", "Children"},
	"宠物":   {"宠物", "Pets", "Pet"},
	"公益捐赠": {"捐赠", "Donations", "Charity"},
}

// RememberedImportAccount is an account the user chose for a payment method
// or card while importing, kept in the ledger for the next bill.
type RememberedImportAccount struct {
	Provider string `json:"-" yaml:"provider"`
	Method   string `json:"method" yaml:"method"`
	Account  string `json:"account" yaml:"account"`
}

type rememberedImportFile struct {
	Accounts []RememberedImportAccount `yaml:"accounts"`
}

const rememberedImportPath = "imports/remembered-accounts.yaml"

const rememberedImportHeader = "# 导入账单时选过的账户。下次遇到同样的付款方式会直接使用，优先于各渠道的规则。\n"

// readImportFile reads a ledger file as it is, without the built-in defaults.
func (s *Server) readImportFile(relative string) ([]byte, error) {
	if githubAPIEnabled(s.cfg) {
		return s.readLedgerFileContent(context.Background(), relative)
	}
	return os.ReadFile(filepath.Join(s.cfg.LedgerRoot, filepath.FromSlash(relative)))
}

func (s *Server) rememberedImportAccounts() ([]RememberedImportAccount, error) {
	// The GitHub-backed server has no page to choose accounts on.
	if githubAPIEnabled(s.cfg) {
		return nil, nil
	}
	entry, err := os.ReadFile(mainBeanPath(s.cfg))
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	raw, err := s.readImportFile(AppLayoutPath(entry, rememberedImportPath))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return parseRememberedImportAccounts(raw)
}

func parseRememberedImportAccounts(raw []byte) ([]RememberedImportAccount, error) {
	var file rememberedImportFile
	if err := yaml.Unmarshal(raw, &file); err != nil {
		return nil, fmt.Errorf("%s 读取失败：%w", rememberedImportPath, err)
	}
	return file.Accounts, nil
}

// rememberImportAccounts adds the choices to the ledger with the import.
func (s *Server) rememberImportAccounts(tx *LedgerWriteTransaction, layout ledgerLayout, chosen []RememberedImportAccount) error {
	if len(chosen) == 0 {
		return nil
	}
	path := layout.place(filepath.Join(s.cfg.LedgerRoot, filepath.FromSlash(rememberedImportPath)))
	raw, err := tx.ReadFile(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	known, err := parseRememberedImportAccounts(raw)
	if err != nil {
		return err
	}
	for _, choice := range chosen {
		replaced := false
		for index := range known {
			if known[index].Provider == choice.Provider && known[index].Method == choice.Method {
				known[index], replaced = choice, true
			}
		}
		if !replaced {
			known = append(known, choice)
		}
	}
	encoded, err := yaml.Marshal(rememberedImportFile{Accounts: known})
	if err != nil {
		return err
	}
	return tx.WriteFile(path, append([]byte(rememberedImportHeader), encoded...), 0o644)
}

// dropLateDuplicates leaves out entries the ledger already has that the
// preview could not recognise because their account was not chosen yet: a card
// payment another bill booked, or the other end of a transfer.
func (s *Server) dropLateDuplicates(ctx context.Context, meta importMeta, entries []ImportEntry) ([]ImportEntry, int, error) {
	if len(entries) == 0 || meta.DedupedFileKey == "" {
		return entries, 0, nil
	}
	file, ok, err := s.runtime().GetFile(ctx, "imports", meta.DedupedFileKey)
	if err != nil || !ok {
		return entries, 0, err
	}
	previewed, err := parsePreviewEntries(transactionOnlyBeanText(string(file.Content)))
	if err != nil {
		return nil, 0, err
	}
	undecided := map[string]bool{}
	for _, entry := range previewed {
		for _, posting := range entry.Postings {
			if isMissingImportAccount(posting.Account) && importDuplicateFundingAccount(posting.Account) {
				undecided[entry.ID] = true
			}
		}
	}
	if len(undecided) == 0 {
		return entries, 0, nil
	}
	snapshot, err := s.ledgerSnapshotLite(ctx)
	if err != nil {
		return nil, 0, err
	}
	index := newImportDuplicateIndex(snapshot.Transactions)
	kept := make([]ImportEntry, 0, len(entries))
	for _, entry := range entries {
		if undecided[entry.ID] && index.seenPostings(entry) {
			continue
		}
		kept = append(kept, entry)
	}
	return kept, len(entries) - len(kept), nil
}

func (index importDuplicateIndex) seenPostings(entry ImportEntry) bool {
	postings := make([]Posting, 0, len(entry.Postings))
	for _, posting := range entry.Postings {
		postings = append(postings, Posting{Account: posting.Account, Amount: cents(posting.Amount), Currency: posting.Currency})
	}
	for _, signature := range importDuplicatePostingSignatures(entry.Date, postings) {
		if index.postingSignatures[signature] {
			return true
		}
	}
	return false
}
