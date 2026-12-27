package app

import (
	"bytes"
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/shakinm/xlsReader/xls"
	"github.com/xuri/excelize/v2"
	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/encoding/unicode"
)

// A bank table (CSV, Excel, or in a web page or an email) is read by its columns. The columns come from
// a layout this file knows, from what the user confirmed for the same header
// before, or from a guess the user is asked to confirm.

const tableProviderID = "table"

var tableExtensions = []string{".csv", ".xlsx", ".xls", ".tsv", ".txt", ".html", ".htm", ".eml"}

// tableColumns says what each column of a table is, by position. It is what
// the user confirms and what a ledger remembers.
type tableColumns struct {
	// Name is what the bill is called on the review page and in the ledger.
	Name string `json:"name,omitempty" yaml:"name,omitempty"`
	Date *int   `json:"date,omitempty" yaml:"date,omitempty"`
	// PostDate stands in for an empty Date.
	PostDate *int `json:"postDate,omitempty" yaml:"postDate,omitempty"`
	// Amount is one column of amounts; Outflow and Inflow are two.
	Amount      *int `json:"amount,omitempty" yaml:"amount,omitempty"`
	Outflow     *int `json:"outflow,omitempty" yaml:"outflow,omitempty"`
	Inflow      *int `json:"inflow,omitempty" yaml:"inflow,omitempty"`
	Direction   *int `json:"direction,omitempty" yaml:"direction,omitempty"`
	Payee       *int `json:"payee,omitempty" yaml:"payee,omitempty"`
	Description *int `json:"description,omitempty" yaml:"description,omitempty"`
	Currency    *int `json:"currency,omitempty" yaml:"currency,omitempty"`
	Balance     *int `json:"balance,omitempty" yaml:"balance,omitempty"`
	Card        *int `json:"card,omitempty" yaml:"card,omitempty"`
	// Sign tells money out in Amount when there is no Direction column.
	Sign tableSign `json:"sign,omitempty" yaml:"sign,omitempty"`
	// DateOrder is dmy or mdy for dates such as 03/04/2026.
	DateOrder string `json:"dateOrder,omitempty" yaml:"dateOrder,omitempty"`
	// DefaultCurrency is used where the table names none.
	DefaultCurrency string `json:"defaultCurrency,omitempty" yaml:"defaultCurrency,omitempty"`
	CreditCard      bool   `json:"creditCard,omitempty" yaml:"creditCard,omitempty"`
}

type tableSign string

const (
	tableSignNegativeOut tableSign = "negativeOut"
	tableSignPositiveOut tableSign = "positiveOut"
	// tableSignWords is for amounts that are all positive: the description
	// tells a repayment or refund from spending.
	tableSignWords tableSign = "words"
)

func (columns tableColumns) indexes() []*int {
	return []*int{columns.Date, columns.PostDate, columns.Amount, columns.Outflow, columns.Inflow, columns.Direction,
		columns.Payee, columns.Description, columns.Currency, columns.Balance, columns.Card}
}

// validate checks a choice that came from outside.
func (columns tableColumns) validate(width int) error {
	for _, index := range columns.indexes() {
		if index != nil && (*index < 0 || *index >= width) {
			return errors.New("列的选择和这份表格对不上，请重新选择")
		}
	}
	if columns.Date == nil {
		return errors.New("请选出哪一列是日期")
	}
	if columns.Amount == nil && columns.Outflow == nil && columns.Inflow == nil {
		return errors.New("请选出哪一列是金额")
	}
	switch columns.Sign {
	case "", tableSignNegativeOut, tableSignPositiveOut, tableSignWords:
	default:
		return errors.New("金额正负的选择无效")
	}
	if columns.DateOrder != "" && columns.DateOrder != "dmy" && columns.DateOrder != "mdy" {
		return errors.New("日期顺序的选择无效")
	}
	if columns.DefaultCurrency != "" && normalizeTableCurrency(columns.DefaultCurrency) == "" {
		return errors.New("币种无效")
	}
	return nil
}

// bankTable is a table with its cover lines taken off.
type bankTable struct {
	Cover [][]string
	// Header is "第 N 列" for a file without one.
	Header   []string
	Unnamed  bool
	Rows     [][]string
	RowLines []int
}

// readTableCells reads every sheet's rows as trimmed text.
func readTableCells(content []byte, ext string) (rows [][]string, err error) {
	// The XLS reader panics on some damaged files.
	defer func() {
		if recovered := recover(); recovered != nil {
			rows, err = nil, errors.New("无法读取这份表格，文件可能已损坏")
		}
	}()
	switch {
	case ext == ".eml":
		if rows, err = readEmailCells(content); err != nil {
			return nil, err
		}
	case looksLikeHTML(content):
		// Many a bank's ".xls" is a web page too.
		if rows, err = readHTMLCells(content, ""); err != nil {
			return nil, err
		}
	case bytes.HasPrefix(content, []byte("PK\x03\x04")):
		book, err := excelize.OpenReader(bytes.NewReader(content))
		if err != nil {
			return nil, fmt.Errorf("无法读取 XLSX：%w", err)
		}
		defer book.Close()
		for _, sheet := range book.GetSheetList() {
			cells, err := book.GetRows(sheet)
			if err != nil {
				return nil, fmt.Errorf("无法读取工作表 %s：%w", sheet, err)
			}
			rows = append(rows, cells...)
		}
	case bytes.HasPrefix(content, []byte{0xD0, 0xCF, 0x11, 0xE0}):
		book, err := xls.OpenReader(bytes.NewReader(content))
		if err != nil {
			return nil, fmt.Errorf("无法读取 XLS：%w", err)
		}
		for index := 0; index < book.GetNumberSheets(); index++ {
			sheet, err := book.GetSheet(index)
			if err != nil {
				return nil, fmt.Errorf("无法读取 XLS：%w", err)
			}
			for number := 0; number <= sheet.GetNumberRows(); number++ {
				row, err := sheet.GetRow(number)
				if err != nil {
					continue
				}
				var cells []string
				for _, cell := range row.GetCols() {
					cells = append(cells, cell.GetString())
				}
				rows = append(rows, cells)
			}
		}
	default:
		text, err := decodeTableText(content)
		if err != nil {
			return nil, err
		}
		reader := csv.NewReader(strings.NewReader(text))
		reader.Comma = tableDelimiter(text)
		reader.FieldsPerRecord = -1
		reader.LazyQuotes = true
		reader.TrimLeadingSpace = true
		for {
			record, err := reader.Read()
			if errors.Is(err, io.EOF) {
				break
			}
			if err != nil {
				return nil, fmt.Errorf("无法读取这份表格：%w", err)
			}
			rows = append(rows, record)
		}
	}
	for _, row := range rows {
		for index := range row {
			row[index] = strings.Trim(row[index], " \t\r\n\u00a0\u3000\ufeff'")
		}
	}
	return rows, nil
}

func decodeTableText(content []byte) (string, error) {
	if bytes.HasPrefix(content, []byte{0xFF, 0xFE}) || bytes.HasPrefix(content, []byte{0xFE, 0xFF}) {
		decoded, err := unicode.UTF16(unicode.LittleEndian, unicode.UseBOM).NewDecoder().Bytes(content)
		return string(decoded), err
	}
	content = bytes.TrimPrefix(content, []byte("\xef\xbb\xbf"))
	if !utf8.Valid(content) {
		decoded, err := simplifiedchinese.GB18030.NewDecoder().Bytes(content)
		if err != nil {
			return "", errors.New("无法识别文件的文字编码")
		}
		content = decoded
	}
	if bytes.IndexByte(content, 0) >= 0 {
		return "", errors.New("这不是文本表格")
	}
	return string(content), nil
}

func tableDelimiter(text string) rune {
	best, most := ',', 0
	for _, candidate := range []rune{',', '\t', ';', '|'} {
		if count := strings.Count(text, string(candidate)); count > most {
			best, most = candidate, count
		}
	}
	return best
}

// tableHeaderScan is how many rows may come before the header.
const tableHeaderScan = 200

// splitBankTable finds the header: the row that names the most columns, else
// the row above the first transaction, else none.
func splitBankTable(rows [][]string) (bankTable, bool) {
	header, best := -1, 0
	for index, row := range rows[:min(len(rows), tableHeaderScan)] {
		named := matchTableHeader(row, false)
		if named.Date == nil || (named.Amount == nil && named.Outflow == nil && named.Inflow == nil) {
			continue
		}
		count := 0
		for _, column := range named.indexes() {
			if column != nil {
				count++
			}
		}
		if count > best {
			header, best = index, count
		}
	}
	table := bankTable{}
	first := header + 1
	if header < 0 {
		first = firstTableTransaction(rows)
		if first < 0 {
			return table, false
		}
		if first > 0 && filledCells(rows[first-1])*3 >= filledCells(rows[first])*2 && !looksLikeTransaction(rows[first-1]) {
			header = first - 1
		}
	}
	width := 0
	for _, row := range rows[first:] {
		width = max(width, len(row))
	}
	if header >= 0 {
		table.Cover, table.Header = rows[:header], append([]string(nil), rows[header]...)
	} else {
		table.Cover, table.Unnamed = rows[:first], true
	}
	for len(table.Header) > width && table.Header[len(table.Header)-1] == "" {
		table.Header = table.Header[:len(table.Header)-1]
	}
	for len(table.Header) < width {
		table.Header = append(table.Header, "")
	}
	for index, name := range table.Header {
		if name == "" {
			table.Header[index] = fmt.Sprintf("第 %d 列", index+1)
		}
	}
	for offset, row := range rows[first:] {
		if filledCells(row) == 0 || (header >= 0 && sameTableRow(row, rows[header])) {
			continue
		}
		table.Rows = append(table.Rows, row)
		table.RowLines = append(table.RowLines, first+offset+1)
	}
	return table, len(table.Rows) > 0
}

func filledCells(row []string) int {
	count := 0
	for _, cell := range row {
		if cell != "" {
			count++
		}
	}
	return count
}

func sameTableRow(left, right []string) bool {
	return strings.TrimRight(strings.Join(left, "\x00"), "\x00") == strings.TrimRight(strings.Join(right, "\x00"), "\x00")
}

func looksLikeTransaction(row []string) bool {
	dates, amounts := 0, 0
	for _, cell := range row {
		if _, ok := parseTableDate(cell, ""); ok {
			dates++
		} else if _, _, ok := parseTableAmount(cell); ok && strings.Contains(cell, ".") {
			amounts++
		}
	}
	return dates > 0 && amounts > 0
}

func firstTableTransaction(rows [][]string) int {
	for index, row := range rows[:min(len(rows), tableHeaderScan)] {
		if looksLikeTransaction(row) && (index+1 == len(rows) || looksLikeTransaction(rows[index+1]) || filledCells(rows[index+1]) == 0) {
			return index
		}
	}
	return -1
}

func (table bankTable) cell(row []string, column *int) string {
	if column == nil || *column >= len(row) {
		return ""
	}
	return row[*column]
}

var tableCardRe = regexp.MustCompile(`(?i)(?:卡号|账号|帐号|account|card)[^0-9*]{0,12}([0-9*xX\- ]*[0-9]{4})(?:[^0-9]|$)`)

// coverTail is the last four digits of the account named above the table.
func (table bankTable) coverTail() string {
	for _, row := range table.Cover {
		text := strings.NewReplacer("\u3000", "", " ", "").Replace(strings.Join(row, " "))
		if match := tableCardRe.FindStringSubmatch(text); match != nil {
			return match[1][len(match[1])-4:]
		}
	}
	return ""
}

// tableReading is a table read with a choice of columns.
type tableReading struct {
	Statement importStatement
	// Unread lists rows that look like transactions but cannot be read.
	Unread  []string
	Balance tableBalanceCheck
	// FeeUnclear is set when the bill has fees that nothing proves to be
	// outside of the amounts.
	FeeUnclear bool
}

type tableBalanceCheck struct {
	Checked int `json:"checked"`
	Matched int `json:"matched"`
}

var (
	tableTotalRe    = regexp.MustCompile(`(?i)合计|总计|小计|累计|期初|期末|承前|total|opening balance|closing balance`)
	tableInflowRe   = regexp.MustCompile(`(?i)退货|退款|还款|还入|存入|存款|利息|结息|返现|入账|payment.{0,3}thank|payment received|refund|deposit`)
	tableRefundRe   = regexp.MustCompile(`(?i)退货|退款|退票|refund|return:`)
	tableCardPaidRe = regexp.MustCompile(`信用卡.{0,4}还款|自动还款|还信用卡`)
)

func readBankTable(table bankTable, columns tableColumns) tableReading {
	type rawRow struct {
		row      statementRow
		value    int
		balance  int
		balanced bool
		out, in  bool
	}
	var reading tableReading
	var raws []rawRow
	tail := table.coverTail()
	latest := time.Time{}
	status, fee := table.statusColumn(), table.feeColumn()
	hasFee := false
	for index, cells := range table.Rows {
		line := table.RowLines[index]
		text := strings.Join(cells, " ")
		dateCell := valueOr(table.cell(cells, columns.Date), table.cell(cells, columns.PostDate))
		date, hasDate := parseTableDate(dateCell, columns.DateOrder)
		if !hasDate && tableShortDateRe.MatchString(dateCell) {
			if latest.IsZero() {
				latest = pdfLatestDay(strings.Join(append(joinedRows(table.Cover), joinedRows(table.Rows)...), "\n"))
			}
			date = tableShortDate(dateCell, columns.DateOrder, latest)
			hasDate = date != ""
		}
		raw, currency, hasAmount := rawRow{}, "", false
		if columns.Amount != nil {
			raw.value, currency, hasAmount = parseTableAmount(table.cell(cells, columns.Amount))
		} else {
			var out, in int
			var okOut, okIn bool
			var other string
			out, currency, okOut = parseTableAmount(table.cell(cells, columns.Outflow))
			in, other, okIn = parseTableAmount(table.cell(cells, columns.Inflow))
			currency = valueOr(currency, other)
			hasAmount = okOut || okIn
			if raw.out = out != 0; raw.out {
				raw.value = out
				if in != 0 {
					raw.out, raw.value = false, in-abs(out)
				}
			} else if raw.in = in != 0; raw.in {
				raw.value = in
			}
		}
		if !hasDate || !hasAmount {
			if (hasDate || hasAmount) && filledCells(cells) > 1 && !tableTotalRe.MatchString(text) {
				reason := "没有能识别的日期"
				if hasDate {
					reason = "没有能识别的金额"
				}
				reading.Unread = append(reading.Unread, fmt.Sprintf("第 %d 行%s，没有导入：%s", line, reason, shortTableText(text)))
			}
			continue
		}
		if reason := unbookedStatus(table.cell(cells, status)); reason != "" {
			reading.Unread = append(reading.Unread, fmt.Sprintf("第 %d 行的状态是“%s”，没有导入：%s", line, reason, shortTableText(text)))
			continue
		}
		if name := table.cell(cells, columns.Currency); name != "" && name != "-" {
			named := normalizeTableCurrency(name)
			if named == "" {
				reading.Unread = append(reading.Unread, fmt.Sprintf("第 %d 行的币种“%s”认不出，没有导入", line, name))
				continue
			}
			currency = valueOr(currency, named)
		}
		switch direction := tableDirection(table.cell(cells, columns.Direction)); direction {
		case -1:
			raw.out, raw.in = true, false
		case 1:
			raw.out, raw.in = false, true
		}
		payee, description := table.cell(cells, columns.Payee), table.cell(cells, columns.Description)
		if strings.Trim(payee, "-—/ ") == "" {
			payee = ""
		}
		if strings.Trim(description, "-—/ ") == "" {
			description = ""
		}
		card := digitsOnly(table.cell(cells, columns.Card))
		if len(card) > 4 {
			card = card[len(card)-4:]
		}
		raw.row = statementRow{
			Date: date, Currency: valueOr(currency, normalizeTableCurrency(columns.DefaultCurrency)),
			Counterparty: valueOr(payee, valueOr(description, columns.Name)), Description: valueOr(description, valueOr(payee, columns.Name)),
			Instrument: cardInstrument(columns.Name, valueOr(card, tail)),
		}
		if value, _, ok := parseTableAmount(table.cell(cells, fee)); ok {
			raw.row.Fee = abs(value)
		}
		raw.balance, _, raw.balanced = parseTableAmount(table.cell(cells, columns.Balance))
		raws = append(raws, raw)
	}
	// In a column that is all money out, some banks print a minus and some do
	// not; a value against the usual sign is a reversal.
	outSign, inSign := 0, 0
	for _, raw := range raws {
		if raw.out {
			outSign += sign(raw.value)
		}
		if raw.in {
			inSign += sign(raw.value)
		}
	}
	var balances, balancesAfterFee []tableBalance
	for _, raw := range raws {
		row := raw.row
		words := row.Counterparty + " " + row.Description
		switch {
		case raw.out:
			row.Amount = -raw.value
			if outSign < 0 {
				row.Amount = raw.value
			}
		case raw.in:
			row.Amount = raw.value
			if inSign < 0 {
				row.Amount = -raw.value
			}
		case columns.Sign == tableSignPositiveOut:
			row.Amount = -raw.value
		case columns.Sign == tableSignWords && !tableInflowRe.MatchString(words):
			row.Amount = -raw.value
		default:
			row.Amount = raw.value
		}
		row.Line = len(reading.Statement.Rows) + 1
		row.classify(columns.CreditCard, words)
		row.Metadata = []bookedMetadata{{Key: "source", Value: columns.Name}, {Key: "method", Value: row.Instrument}}
		if raw.balanced {
			balance := tableBalance{group: row.Currency + row.Instrument, amount: row.Amount, balance: raw.balance}
			balances = append(balances, balance)
			balance.amount -= row.Fee
			balancesAfterFee = append(balancesAfterFee, balance)
		}
		hasFee = hasFee || row.Fee != 0
		reading.Statement.Rows = append(reading.Statement.Rows, row)
	}
	reading.Balance = checkTableBalances(balances)
	if !hasFee {
		return reading
	}
	// A fee is on top of the amount, or already in it. The balance tells.
	layout, _ := knownBankTable(table.Header)
	afterFee := checkTableBalances(balancesAfterFee)
	if layout.feeOnTop || afterFee.Matched > reading.Balance.Matched {
		reading.Balance = afterFee
		return reading
	}
	for index := range reading.Statement.Rows {
		reading.Statement.Rows[index].Fee = 0
	}
	reading.FeeUnclear = reading.Balance.Checked == 0 || reading.Balance.Matched < reading.Balance.Checked
	return reading
}

type tableBalance struct {
	group           string
	amount, balance int
}

// checkTableBalances follows the balance column from row to row, whichever
// way the bill is sorted. A card bill counts the debt, so it may run opposite.
func checkTableBalances(rows []tableBalance) tableBalanceCheck {
	groups := map[string][]tableBalance{}
	for _, row := range rows {
		groups[row.group] = append(groups[row.group], row)
	}
	var total tableBalanceCheck
	for _, group := range groups {
		best := 0
		for _, direction := range []int{1, -1} {
			oldestFirst, newestFirst := 0, 0
			for index := 1; index < len(group); index++ {
				change := direction * (group[index].balance - group[index-1].balance)
				if change == group[index].amount {
					oldestFirst++
				}
				if -change == group[index-1].amount {
					newestFirst++
				}
			}
			best = max(best, oldestFirst, newestFirst)
		}
		total.Checked += len(group) - 1
		total.Matched += best
	}
	return total
}

func (reading tableReading) balanceWarning() string {
	check := reading.Balance
	switch {
	case check.Checked < 2:
		return ""
	case check.Matched == check.Checked:
		return "余额核对通过：每一笔都和账单里的余额对得上。"
	default:
		return fmt.Sprintf("余额核对：%d 处里有 %d 处对不上，账单可能缺了几笔，或者列选得不对，请留意。", check.Checked, check.Checked-check.Matched)
	}
}

func shortTableText(text string) string {
	text = strings.Join(strings.Fields(text), " ")
	if runes := []rune(text); len(runes) > 40 {
		return string(runes[:40]) + "…"
	}
	return text
}

func digitsOnly(text string) string {
	return strings.Map(func(r rune) rune {
		if r >= '0' && r <= '9' {
			return r
		}
		return -1
	}, text)
}

// tableDirection reads a 借贷 or 收/支 cell: -1 is money out, 1 is money in.
func tableDirection(cell string) int {
	cell = strings.ToUpper(strings.TrimSpace(cell))
	switch {
	case cell == "":
		return 0
	case strings.HasPrefix(cell, "借"), strings.HasPrefix(cell, "支"), strings.HasPrefix(cell, "转出"), cell == "DR", cell == "D", cell == "DEBIT", cell == "出":
		return -1
	case strings.HasPrefix(cell, "贷"), strings.HasPrefix(cell, "收"), strings.HasPrefix(cell, "转入"), cell == "CR", cell == "C", cell == "CREDIT", cell == "入":
		return 1
	}
	return 0
}

// statusColumn and feeColumn are found by name alone: nobody has to confirm
// them, since they only leave rows out or add what the bill states.
func (table bankTable) statusColumn() *int {
	return table.columnNamed("state", "status", "transactionstatus", "状态", "交易状态", "当前状态")
}

func (table bankTable) feeColumn() *int {
	return table.columnNamed("fee", "fees", "feeamount", "手续费", "手续费金额")
}

func (table bankTable) columnNamed(names ...string) *int {
	for index, header := range table.Header {
		if stringIn(normalizeTableHeader(header), names) {
			return &index
		}
	}
	return nil
}

var tableUnbookedRe = regexp.MustCompile(`(?i)^(?:pending|reverted|declined|failed|denied|cancell?ed|expired|voided|rejected|blocked)$|失败|撤销|关闭|取消|待入账|未入账|处理中`)

// unbookedStatus is the status of a row that did not move money, or not yet.
func unbookedStatus(status string) string {
	if tableUnbookedRe.MatchString(status) {
		return status
	}
	return ""
}

// prepareTableInput reads the table and hands the engine its rows.
func (s *Server) prepareTableInput(input importFileInput) (preparedImportInput, error) {
	content, err := os.ReadFile(input.InputFile)
	if err != nil {
		return preparedImportInput{}, err
	}
	table, columns, confirmed, err := s.resolveTableColumns(content, input.OriginalFilename, input.TableColumns)
	if err != nil {
		return preparedImportInput{}, err
	}
	if !confirmed {
		return preparedImportInput{}, errTableNeedsColumns
	}
	reading := readBankTable(table, columns)
	warnings := reading.Unread
	const listed = 20
	if len(warnings) > listed {
		warnings = append(warnings[:listed:listed], fmt.Sprintf("另外还有 %d 行没有读懂。", len(reading.Unread)-listed))
	}
	if warning := reading.balanceWarning(); warning != "" {
		warnings = append(warnings, warning)
	}
	if reading.FeeUnclear {
		warnings = append(warnings, "账单里有手续费一列，看不出是否已经算在金额里，所以没有单独记。如果没算在内，请自行补上。")
	}
	if columns.Card == nil && table.coverTail() == "" {
		warnings = append(warnings, fmt.Sprintf("账单里没有写卡号，都算作同一个“%s”账户。如果你有不止一张，请核对付款账户。", columns.Name))
	}
	prepared, err := s.writeParsedStatement(input.ImportID, reading.Statement, len(reading.Unread), warnings)
	if input.TableColumns != nil {
		prepared.Table = &rememberedTable{Header: table.Header, Columns: columns}
	}
	return prepared, err
}

// writeParsedStatement passes rows read while preparing on to
// parsedStatementEngine.
func (s *Server) writeParsedStatement(importID string, statement importStatement, unread int, warnings []string) (preparedImportInput, error) {
	encoded, err := json.Marshal(statement)
	if err != nil {
		return preparedImportInput{}, err
	}
	output := previewPath(s.cfg, importID, "statement.json")
	if err := os.MkdirAll(filepath.Dir(output), 0o700); err != nil {
		return preparedImportInput{}, err
	}
	if err := os.WriteFile(output, encoded, 0o600); err != nil {
		return preparedImportInput{}, err
	}
	return preparedImportInput{InputFile: output, Warnings: warnings, RawRowCount: len(statement.Rows) + unread,
		FilteredRowCount: len(statement.Rows), StatementRowCount: len(statement.Rows)}, nil
}

// parsedStatementEngine books rows that were read while preparing the file.
// These channels have no YAML configuration.
func parsedStatementEngine() importEngine {
	return statementImportEngine{id: "statement", ownBooking: true, noConfig: true, book: bookWithoutConfig,
		parse: func(input importEngineInput) (importStatement, error) {
			var statement importStatement
			raw, err := os.ReadFile(input.InputFile)
			if err != nil {
				return statement, err
			}
			return statement, json.Unmarshal(raw, &statement)
		}}
}
