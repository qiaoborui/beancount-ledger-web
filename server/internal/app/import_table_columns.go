package app

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"gopkg.in/yaml.v3"
)

// errTableNeedsColumns asks for the columns of a table seen for the first
// time; importTableColumns answers what to show.
var errTableNeedsColumns = errors.New("第一次见到这种表格，需要先确认哪一列是日期、哪一列是金额。请在 App 的导入页打开这份文件")

// tableColumnNames are the headers banks use, best first. A bill that has
// both the transaction's and the posted amount is read by the posted one,
// which is what the balance changed by.
var tableColumnNames = []struct {
	column func(*tableColumns) **int
	names  []string
	// parts match a header that only contains the word; used for a guess.
	parts []string
}{
	{func(c *tableColumns) **int { return &c.Date },
		[]string{"交易日期", "交易日", "交易时间", "日期", "transactiondate", "transdate", "date", "记账日期", "记账日", "入账日期", "银行记账日", "dateposted", "postingdate", "postdate", "posteddate", "posted", "starteddate", "completeddate"},
		[]string{"日期", "时间", "date"}},
	{func(c *tableColumns) **int { return &c.PostDate },
		[]string{"记账日期", "记账日", "入账日期", "银行记账日", "dateposted", "postingdate", "postdate", "posteddate", "posted", "completeddate"}, nil},
	{func(c *tableColumns) **int { return &c.Outflow },
		[]string{"记账金额(支出)", "交易金额(支出)", "支出", "支出金额", "取出金额", "转出金额", "借方发生额", "借方金额", "借方", "debit", "debitamount", "withdrawal", "withdrawals", "paidout", "moneyout"},
		[]string{"支出", "取出", "转出", "借方", "withdraw"}},
	{func(c *tableColumns) **int { return &c.Inflow },
		[]string{"记账金额(收入)", "交易金额(收入)", "收入", "收入金额", "存入", "存入金额", "转入金额", "贷方发生额", "贷方金额", "贷方", "credit", "creditamount", "deposit", "deposits", "paidin", "moneyin"},
		[]string{"收入", "存入", "转入", "贷方", "deposit"}},
	{func(c *tableColumns) **int { return &c.Amount },
		[]string{"入账币种/金额", "结算金额", "记账金额", "入账金额", "人民币金额", "交易金额", "金额", "发生额", "billingamount", "transactionamount", "amount", "gross"},
		[]string{"金额", "发生额", "amount"}},
	{func(c *tableColumns) **int { return &c.Direction },
		[]string{"借贷", "借/贷", "借贷标志", "收/支", "收支", "收支类型", "交易方向", "credit/debit", "debit/credit", "transactiontype", "type"}, []string{"借贷", "收支"}},
	{func(c *tableColumns) **int { return &c.Balance },
		[]string{"账户余额", "本次余额", "联机余额", "余额", "交易后余额", "balance", "runningbalance"}, []string{"余额", "balance"}},
	{func(c *tableColumns) **int { return &c.Currency },
		[]string{"入账币种", "结算币种", "记账币种", "币种", "币别", "货币", "交易币种", "billingcurrency", "currency"}, []string{"币种", "币别", "currency"}},
	{func(c *tableColumns) **int { return &c.Payee },
		[]string{"交易对方", "对方户名", "对方账户名", "对方名称", "交易对手名称", "交易对手", "对手户名", "对手信息", "商户名称", "收款人", "merchantname", "merchant", "payee", "name"},
		[]string{"对方", "对手", "商户", "merchant", "payee"}},
	{func(c *tableColumns) **int { return &c.Description },
		[]string{"交易描述", "交易说明", "交易摘要", "摘要", "交易名称", "附言", "交易附言", "交易类型", "商品说明", "备注", "description", "memo", "narrative", "narration", "details", "particulars", "reference"},
		[]string{"摘要", "说明", "描述", "附言", "备注", "description", "memo"}},
	{func(c *tableColumns) **int { return &c.Card },
		[]string{"卡号后四位", "卡号末四位", "卡末四位", "借记卡号", "卡号", "card#", "cardnumber", "cardno.", "cardlastfourdigits", "firstbankcard"}, nil},
}

var tableHeaderNoise = strings.NewReplacer(" ", "", "\t", "", "\u3000", "", "（", "(", "）", ")", "：", "", ":", "", "_", "",
	"(元)", "", "(人民币)", "", "(cny)", "", "(rmb)", "")

func normalizeTableHeader(name string) string {
	return tableHeaderNoise.Replace(strings.ToLower(strings.TrimSpace(name)))
}

// matchTableHeader names the columns by their headers alone.
func matchTableHeader(header []string, loose bool) tableColumns {
	names := make([]string, len(header))
	for index, name := range header {
		names[index] = normalizeTableHeader(name)
	}
	var columns tableColumns
	taken := map[int]bool{}
	find := func(matches func(string) bool) *int {
		for index, name := range names {
			if name != "" && !taken[index] && matches(name) {
				taken[index] = true
				return &index
			}
		}
		return nil
	}
	for _, rule := range tableColumnNames {
		target := rule.column(&columns)
		for _, name := range rule.names {
			if *target = find(func(candidate string) bool { return candidate == name }); *target != nil {
				break
			}
		}
	}
	if loose {
		for _, rule := range tableColumnNames {
			for _, part := range rule.parts {
				if target := rule.column(&columns); *target == nil {
					*target = find(func(candidate string) bool { return strings.Contains(candidate, part) })
				}
			}
		}
	}
	if columns.Outflow != nil && columns.Inflow != nil {
		columns.Amount = nil
	} else if columns.Amount != nil {
		columns.Outflow, columns.Inflow = nil, nil
	}
	return columns
}

// bankTableLayout is a bank export this app knows, recognised by its header.
type bankTableLayout struct {
	label      string
	header     []string
	sign       tableSign
	dateOrder  string
	currency   string
	creditCard bool
	// feeOnTop is set where the fee column is not part of the amount.
	feeOnTop bool
	// confirm asks once, for an export that differs by the user's country.
	confirm bool
}

var bankTableLayouts = []bankTableLayout{
	{label: "农业银行", header: []string{"交易日期", "交易时间", "交易摘要", "交易金额", "本次余额", "对手信息"}, currency: "CNY"},
	{label: "中国银行", header: []string{"记账日期", "币别", "金额", "余额", "交易名称", "附言", "对方账户名"}, currency: "CNY"},
	{label: "中国银行信用卡", header: []string{"交易日", "银行记账日", "卡号后四位", "交易描述", "存入", "支出", "币种"}, currency: "CNY", creditCard: true},
	{label: "交通银行", header: []string{"序号", "交易日期", "交易类型", "借贷", "交易金额", "余额", "对方户名"}, currency: "CNY"},
	{label: "交通银行信用卡", header: []string{"交易日期", "记账日期", "交易说明", "交易币种/金额", "入账币种/金额"}, sign: tableSignWords, currency: "CNY", creditCard: true},
	{label: "建设银行", header: []string{"记账日", "交易日期", "支出", "收入", "账户余额", "币种", "摘要"}, currency: "CNY"},
	{label: "工商银行信用卡", header: []string{"交易日期", "记账日期", "摘要", "交易场所", "记账金额(收入)", "记账金额(支出)", "记账币种"}, currency: "CNY", creditCard: true},
	{label: "工商银行", header: []string{"交易日期", "摘要", "交易场所", "钞/汇", "记账金额(收入)", "记账金额(支出)", "记账币种", "余额"}, currency: "CNY"},
	{label: "浦发银行", header: []string{"交易日期", "交易类型", "存入金额", "取出金额", "余额", "交易对手名称", "附言"}, currency: "CNY"},
	{label: "中信银行信用卡", header: []string{"交易日期", "入账日期", "交易描述", "卡末四位", "结算币种", "结算金额"}, sign: tableSignPositiveOut, currency: "CNY", creditCard: true},
	{label: "汇丰香港", header: []string{"Date", "Description", "Billing amount", "Billing currency", "Balance", "Balance currency"}, dateOrder: "dmy", currency: "HKD"},
	{label: "BMO", header: []string{"First Bank Card", "Transaction Type", "Date Posted", "Transaction Amount", "Description"}, currency: "CAD"},
	{label: "BMO 信用卡", header: []string{"Item #", "Card #", "Transaction Date", "Posting Date", "Transaction Amount", "Description"}, sign: tableSignPositiveOut, currency: "CAD", creditCard: true},
	{label: "Revolut", header: []string{"Type", "Product", "Started Date", "Completed Date", "Description", "Amount", "Fee", "Currency", "State", "Balance"}, feeOnTop: true},
	{label: "Wise", header: []string{"TransferWise ID", "Date", "Amount", "Currency", "Description", "Payment Reference", "Running Balance"}, dateOrder: "dmy"},
	{label: "Capital One", header: []string{"Transaction Date", "Posted Date", "Card No.", "Description", "Category", "Debit", "Credit"}, currency: "USD", creditCard: true},
	{label: "PayPal", header: []string{"Date", "Time", "TimeZone", "Name", "Type", "Status", "Currency", "Gross", "Fee", "Net"}, feeOnTop: true, confirm: true},
}

func knownBankTable(header []string) (bankTableLayout, bool) {
	names := map[string]bool{}
	for _, name := range header {
		names[normalizeTableHeader(name)] = true
	}
	for _, layout := range bankTableLayouts {
		matches := true
		for _, name := range layout.header {
			matches = matches && names[normalizeTableHeader(name)]
		}
		if matches {
			return layout, true
		}
	}
	return bankTableLayout{}, false
}

// guessTableColumns fills in what the header and the values suggest. known is
// true for a layout this app has been tested with.
func guessTableColumns(table bankTable, filename string) (columns tableColumns, known bool) {
	layout, known := knownBankTable(table.Header)
	columns = matchTableHeader(table.Header, !known)
	if columns.Date == nil || (columns.Payee == nil && columns.Description == nil) {
		columns.guessByValues(table)
	}
	// 交易类型 or "Type" is a direction only when its values say so.
	if columns.Direction != nil {
		filled, read := 0, 0
		for _, row := range table.Rows {
			if cell := table.cell(row, columns.Direction); cell != "" {
				filled++
				read += abs(tableDirection(cell))
			}
		}
		if filled == 0 || read*2 < filled {
			if columns.Description == nil {
				columns.Description = columns.Direction
			}
			columns.Direction = nil
		}
	}
	if known {
		columns.Name, columns.Sign, columns.DateOrder = layout.label, layout.sign, layout.dateOrder
		columns.DefaultCurrency, columns.CreditCard = layout.currency, layout.creditCard
		if columns.Amount != nil && columns.Direction == nil && columns.Sign == "" {
			columns.Sign = tableSignNegativeOut
		}
		if layout.confirm && columns.DateOrder == "" {
			columns.DateOrder = guessDateOrder(table, columns.Date)
		}
		return columns, !layout.confirm
	}
	columns.Name = guessTableName(table, filename)
	columns.CreditCard = strings.Contains(columns.Name, "信用卡")
	if columns.DateOrder == "" {
		columns.DateOrder = guessDateOrder(table, columns.Date)
	}
	if columns.Amount != nil && columns.Direction == nil {
		columns.guessSign(table)
	}
	return columns, false
}

func (columns *tableColumns) guessSign(table bankTable) {
	positive, negative := 0, 0
	for _, row := range table.Rows {
		if amount, _, ok := parseTableAmount(table.cell(row, columns.Amount)); ok {
			if amount > 0 {
				positive++
			} else if amount < 0 {
				negative++
			}
		}
	}
	switch {
	case negative == 0:
		columns.Sign = tableSignWords
	case columns.Balance == nil && (positive > negative*2 || columns.CreditCard && positive > negative):
		// A card bill: spending is positive, the odd repayment negative.
		columns.Sign, columns.CreditCard = tableSignPositiveOut, true
	default:
		columns.Sign = tableSignNegativeOut
	}
}

// guessByValues names the columns of a table without a usable header: the
// dates, and the amounts that explain the balance.
func (columns *tableColumns) guessByValues(table bankTable) {
	width := len(table.Header)
	dates, amounts, texts := make([]int, width), make([]int, width), make([]int, width)
	sample := table.Rows[:min(len(table.Rows), 200)]
	for _, row := range sample {
		for index, cell := range row {
			if cell == "" {
				continue
			}
			if _, ok := parseTableDate(cell, ""); ok {
				dates[index]++
			} else if _, _, ok := parseTableAmount(cell); ok {
				amounts[index]++
			} else {
				texts[index]++
			}
		}
	}
	var numeric []int
	for index := range width {
		index := index
		switch {
		case dates[index]*10 >= len(sample)*6 && columns.Date == nil:
			columns.Date = &index
		case amounts[index] > 0 && dates[index] == 0 && texts[index] == 0:
			numeric = append(numeric, index)
		case columns.Description == nil && texts[index]*2 >= len(sample):
			columns.Description = &index
		}
	}
	if columns.Amount != nil || columns.Outflow != nil || columns.Inflow != nil || columns.Date == nil {
		return
	}
	best := 0
	try := func(candidate tableColumns) {
		check := readBankTable(table, candidate).Balance
		if check.Matched > best && check.Matched*10 >= check.Checked*6 {
			best = check.Matched
			columns.Amount, columns.Outflow, columns.Inflow, columns.Balance = candidate.Amount, candidate.Outflow, candidate.Inflow, candidate.Balance
		}
	}
	for _, balance := range numeric {
		for _, first := range numeric {
			if first == balance {
				continue
			}
			try(tableColumns{Date: columns.Date, Amount: &first, Balance: &balance, Sign: tableSignNegativeOut})
			for _, second := range numeric {
				if second != balance && second != first {
					try(tableColumns{Date: columns.Date, Outflow: &first, Inflow: &second, Balance: &balance})
				}
			}
		}
	}
	if best == 0 && len(numeric) == 1 {
		columns.Amount = &numeric[0]
	}
}

// guessDateOrder settles 03/04/2026 by the other rows: a part above 12, or
// the order that keeps the dates sorted, or closer together. Empty when the dates need none.
func guessDateOrder(table bankTable, date *int) string {
	ambiguous := false
	jumps, spans := map[string]int{}, map[string]time.Duration{}
	for _, order := range []string{"dmy", "mdy"} {
		previous, up, down := "", 0, 0
		var values []string
		for _, row := range table.Rows {
			cell := table.cell(row, date)
			if !tableYearLastRe.MatchString(cell) {
				continue
			}
			ambiguous = true
			value, ok := parseTableDate(cell, order)
			if !ok {
				jumps[order] += len(table.Rows)
				continue
			}
			if previous != "" && value > previous {
				up++
			} else if previous != "" && value < previous {
				down++
			}
			previous = value
			values = append(values, value)
		}
		jumps[order] += min(up, down)
		if len(values) > 0 {
			from, _ := time.Parse("2006-01-02", slices.Min(values))
			to, _ := time.Parse("2006-01-02", slices.Max(values))
			spans[order] = to.Sub(from)
		}
	}
	switch {
	case !ambiguous:
		return ""
	case jumps["mdy"] < jumps["dmy"], jumps["mdy"] == jumps["dmy"] && spans["mdy"] < spans["dmy"]:
		return "mdy"
	default:
		return "dmy"
	}
}

var (
	tableBankNameRe = regexp.MustCompile(`[\p{Han}]{2,8}银行(?:信用卡)?`)
	tableNameTrimRe = regexp.MustCompile(`[-_. ()（）\d]+$|^[-_. \d]+`)
)

func guessTableName(table bankTable, filename string) string {
	base := strings.TrimSuffix(filename, filepath.Ext(filename))
	for _, text := range append([]string{base}, joinedRows(table.Cover)...) {
		if name := tableBankNameRe.FindString(text); name != "" {
			if !strings.HasSuffix(name, "信用卡") && strings.Contains(text, "信用卡") {
				name += "信用卡"
			}
			return name
		}
	}
	if name := tableNameTrimRe.ReplaceAllString(base, ""); name != "" && len([]rune(name)) <= 20 {
		return name
	}
	return "银行账单"
}

func joinedRows(rows [][]string) []string {
	out := make([]string, 0, len(rows))
	for _, row := range rows {
		out = append(out, strings.Join(row, " "))
	}
	return out
}

// rememberedTable is a choice of columns the user confirmed.
type rememberedTable struct {
	Header  []string     `yaml:"header,flow"`
	Columns tableColumns `yaml:"columns"`
}

type rememberedTableFile struct {
	Tables []rememberedTable `yaml:"tables"`
}

const (
	rememberedTablePath   = "imports/table-columns.yaml"
	rememberedTableHeader = "# 导入表格时确认过的列（从 0 数起）。下次遇到同样的表头会直接使用。\n"
)

func (s *Server) rememberedTables() ([]rememberedTable, error) {
	if githubAPIEnabled(s.cfg) {
		return nil, nil
	}
	entry, err := os.ReadFile(mainBeanPath(s.cfg))
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	raw, err := s.readImportFile(AppLayoutPath(entry, rememberedTablePath))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return parseRememberedTables(raw)
}

func parseRememberedTables(raw []byte) ([]rememberedTable, error) {
	var file rememberedTableFile
	if err := yaml.Unmarshal(raw, &file); err != nil {
		return nil, fmt.Errorf("%s 读取失败：%w", rememberedTablePath, err)
	}
	return file.Tables, nil
}

func (s *Server) rememberTable(tx *LedgerWriteTransaction, layout ledgerLayout, choice *rememberedTable) error {
	if choice == nil {
		return nil
	}
	path := layout.place(filepath.Join(s.cfg.LedgerRoot, filepath.FromSlash(rememberedTablePath)))
	raw, err := tx.ReadFile(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	tables, err := parseRememberedTables(raw)
	if err != nil {
		return err
	}
	tables = slices.DeleteFunc(tables, func(table rememberedTable) bool { return slices.Equal(table.Header, choice.Header) })
	encoded, err := yaml.Marshal(rememberedTableFile{Tables: append(tables, *choice)})
	if err != nil {
		return err
	}
	return tx.WriteFile(path, append([]byte(rememberedTableHeader), encoded...), 0o644)
}

// resolveTableColumns finds the columns of a table. confirmed is false when
// they are only a guess.
func (s *Server) resolveTableColumns(content []byte, filename string, chosen *tableColumns) (bankTable, tableColumns, bool, error) {
	rows, err := readTableCells(content, strings.ToLower(filepath.Ext(filename)))
	if err != nil {
		return bankTable{}, tableColumns{}, false, err
	}
	table, ok := splitBankTable(rows)
	if !ok {
		return table, tableColumns{}, false, errors.New("这份表格里没有找到带日期和金额的交易")
	}
	if chosen != nil {
		columns := *chosen
		columns.Name = valueOr(strings.TrimSpace(columns.Name), guessTableName(table, filename))
		return table, columns, true, columns.validate(len(table.Header))
	}
	remembered, err := s.rememberedTables()
	if err != nil {
		return table, tableColumns{}, false, err
	}
	for _, choice := range remembered {
		if slices.Equal(choice.Header, table.Header) && choice.Columns.validate(len(table.Header)) == nil {
			// "第 1 列, 第 2 列" fits any file without a header.
			return table, choice.Columns, !table.Unnamed, nil
		}
	}
	columns, known := guessTableColumns(table, filename)
	return table, columns, known && columns.validate(len(table.Header)) == nil, nil
}

// detectTable tells whether a file no channel claimed is a table that can be
// read without asking.
func (s *Server) detectTable(filename string, content []byte, chosen *tableColumns) (providerDetection, bool, error) {
	if !stringIn(strings.ToLower(filepath.Ext(filename)), tableExtensions) {
		return providerDetection{}, false, nil
	}
	_, columns, confirmed, err := s.resolveTableColumns(content, filename, chosen)
	if chosen != nil && err != nil {
		return providerDetection{}, false, err
	}
	if err != nil {
		return providerDetection{}, false, nil
	}
	if !confirmed {
		return providerDetection{}, false, errTableNeedsColumns
	}
	return providerDetection{Provider: tableProviderID, Reason: "按表头识别为" + columns.Name, Confidence: "high"}, true, nil
}

type tableChoice struct {
	Header     []string          `json:"header"`
	Rows       [][]string        `json:"rows"`
	Columns    tableColumns      `json:"columns"`
	Sample     []tableSampleRow  `json:"sample"`
	RowCount   int               `json:"rowCount"`
	Unread     int               `json:"unreadCount"`
	Balance    tableBalanceCheck `json:"balance"`
	Problem    string            `json:"problem,omitempty"`
	Recognized bool              `json:"recognized"`
}

type tableSampleRow struct {
	Date        string `json:"date"`
	Amount      string `json:"amount"`
	Currency    string `json:"currency"`
	Payee       string `json:"payee"`
	Description string `json:"description"`
}

// tableColumnChoice is what the app shows to confirm the columns: the guess,
// or the user's own choice, and how the first rows read with it.
func (s *Server) tableColumnChoice(ctx context.Context, input importUpload, chosen *tableColumns) (*tableChoice, error) {
	if len(input.Content) > 10*1024*1024 {
		return nil, errors.New("账单文件超过 10MB")
	}
	if strings.EqualFold(filepath.Ext(input.Filename), ".eml") {
		if attachment, ok := s.billAttachment(input); ok {
			input = attachment
		}
	}
	if !stringIn(strings.ToLower(filepath.Ext(input.Filename)), tableExtensions) {
		return nil, errors.New("只有表格可以选择列")
	}
	if detection, err := s.importerRegistry().Detect(input.Filename, input.Content, ""); err == nil {
		if importer, ok := s.importerRegistry().Lookup(detection.Provider); ok {
			return nil, fmt.Errorf("这是%s的账单，不需要选择列", importer.ProviderLabel())
		}
	}
	table, columns, recognized, err := s.resolveTableColumns(input.Content, input.Filename, chosen)
	if len(table.Rows) == 0 {
		return nil, err
	}
	choice := &tableChoice{Header: table.Header, Rows: table.Rows[:min(len(table.Rows), 5)], Columns: columns,
		Sample: []tableSampleRow{}, Recognized: recognized && chosen == nil}
	if err == nil {
		err = columns.validate(len(table.Header))
	}
	if err != nil {
		choice.Problem = err.Error()
		return choice, nil
	}
	snapshot, err := s.ledgerSnapshotLite(ctx)
	if err != nil {
		return nil, err
	}
	currency, err := localDefaultImportCurrency(snapshot.OptionsMap["operating_currency"], snapshot.Commodities)
	if err != nil {
		return nil, err
	}
	reading := readBankTable(table, columns)
	choice.RowCount, choice.Unread, choice.Balance = len(reading.Statement.Rows), len(reading.Unread), reading.Balance
	if choice.RowCount == 0 {
		choice.Problem = "按这样选，一笔交易都读不出来"
	}
	for _, row := range reading.Statement.Rows[:min(len(reading.Statement.Rows), 3)] {
		choice.Sample = append(choice.Sample, tableSampleRow{Date: row.Date, Amount: fromCents(row.Amount), Currency: valueOr(row.Currency, currency),
			Payee: row.Counterparty, Description: row.Description})
	}
	return choice, nil
}
