package app

import (
	"context"
	"encoding/csv"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	"github.com/deb-sig/double-entry-generator/v2/pkg/ir"
	pdf "github.com/ledongthuc/pdf"
	"gopkg.in/yaml.v3"
)

var cmbCheckingCSVHeaders = []string{"记账日期", "货币", "交易金额", "联机余额", "交易摘要", "对手信息", "客户摘要"}
var cmbCheckingPDFHeaders = cmbCheckingCSVHeaders[:6]

type cmbCheckingRow struct {
	Date          string
	Currency      string
	Amount        string
	OnlineBalance string
	Summary       string
	Counterparty  string
	RowNumber     int
}

func (s *Server) prepareCmbCheckingInput(inputFile, originalFilename, importID string) (preparedImportInput, error) {
	ext := strings.ToLower(filepath.Ext(originalFilename))
	if ext != ".pdf" {
		return preparedImportInput{InputFile: inputFile}, nil
	}
	result, err := parseCmbCheckingPDFToCSV(inputFile)
	if err != nil {
		return preparedImportInput{}, err
	}
	outputFile := previewPath(s.cfg, importID, "cmb-checking-normalized.csv")
	if err := os.MkdirAll(filepath.Dir(outputFile), 0o700); err != nil {
		return preparedImportInput{}, err
	}
	if err := os.WriteFile(outputFile, []byte(result.CSV), 0o600); err != nil {
		return preparedImportInput{}, err
	}
	return preparedImportInput{InputFile: outputFile, Warnings: result.Warnings, RawRowCount: result.RowCount, FilteredRowCount: result.RowCount, StatementRowCount: result.RowCount}, nil
}

func readCmbCheckingCSVRows(inputFile string) ([]cmbCheckingRow, error) {
	raw, err := os.ReadFile(inputFile)
	if err != nil {
		return nil, err
	}
	text, err := decodeAlipayCSV(raw)
	if err != nil {
		return nil, err
	}
	reader := csv.NewReader(strings.NewReader(normalizeCmbCSVText(text)))
	reader.FieldsPerRecord = -1
	reader.LazyQuotes = true
	reader.TrimLeadingSpace = true
	header, err := reader.Read()
	if err != nil {
		return nil, err
	}
	columns := map[string]int{}
	for index, name := range header {
		columns[strings.TrimSpace(name)] = index
	}
	for _, name := range cmbCheckingPDFHeaders {
		if _, ok := columns[name]; !ok {
			return nil, fmt.Errorf("招商银行储蓄卡 CSV 缺少字段: %s", name)
		}
	}
	rows := []cmbCheckingRow{}
	rowNumber := 0
	for {
		record, err := reader.Read()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, err
		}
		if csvRecordEmpty(record) {
			continue
		}
		rowNumber++
		row := cmbCheckingRow{
			Date:          csvField(record, columns["记账日期"]),
			Currency:      valueOr(csvField(record, columns["货币"]), "CNY"),
			Amount:        csvField(record, columns["交易金额"]),
			OnlineBalance: csvField(record, columns["联机余额"]),
			Summary:       csvField(record, columns["交易摘要"]),
			Counterparty:  csvField(record, columns["对手信息"]),
			RowNumber:     rowNumber,
		}
		if row.Date == "" && row.Amount == "" {
			continue
		}
		if !regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`).MatchString(row.Date) {
			return nil, fmt.Errorf("第 %d 行记账日期无效: %s", rowNumber, row.Date)
		}
		rows = append(rows, row)
	}
	return rows, nil
}

// readCmbCheckingCurrencies gives DEG's orders the currency DEG reads and
// drops; without it a foreign amount is booked in the default currency.
func readCmbCheckingCurrencies(inputFile string, orders []ir.Order) error {
	rows, err := readCmbCheckingCSVRows(inputFile)
	if err != nil {
		return err
	}
	if len(rows) != len(orders) {
		return fmt.Errorf("招商银行储蓄卡流水有 %d 行，只读出 %d 笔，已停止导入", len(rows), len(orders))
	}
	for index, row := range rows {
		if abs(cents(row.Amount)) != degCents(orders[index].Money) {
			return fmt.Errorf("招商银行储蓄卡流水第 %d 行金额核对失败，已停止导入", row.RowNumber)
		}
		orders[index].Currency = row.Currency
	}
	return nil
}

// markExchangeRows pairs the two rows of a currency exchange, which the bank
// lists one after the other.
func markExchangeRows(rows []statementRow) {
	for index := 0; index+1 < len(rows); index++ {
		left, right := &rows[index], &rows[index+1]
		if left.Date != right.Date || left.Description != right.Description || left.Counterparty != right.Counterparty ||
			left.Currency == right.Currency || left.Amount == 0 || right.Amount == 0 || sign(left.Amount) == sign(right.Amount) ||
			!strings.Contains(cmbCheckingSummary(*left), "售汇") && !strings.Contains(cmbCheckingSummary(*left), "结汇") {
			continue
		}
		left.ExchangeLine, right.ExchangeLine = right.Line, left.Line
		index++
	}
}

// cmbCheckingSummary is the 交易摘要 DEG keeps only for its rules.
func cmbCheckingSummary(row statementRow) string {
	if order, ok := row.source.(*ir.Order); ok {
		return order.TxTypeOriginal
	}
	return ""
}

var cmbCheckingAccountNoRe = regexp.MustCompile(`\s*\d{6,}$`)

// bookCmbCheckingStatement books by the YAML rules, puts foreign money in the
// account the configuration names for its currency, and joins the two rows of
// an exchange into one entry.
func bookCmbCheckingStatement(ctx context.Context, s *Server, input importEngineInput, statement importStatement) (importBooking, error) {
	without := s.lacksImportConfig(input.Config.Config)
	book := bookDEGStatement
	if without {
		book = bookWithoutConfig
		for index := range statement.Rows {
			row := &statement.Rows[index]
			summary := cmbCheckingSummary(*row)
			row.Counterparty = valueOr(cmbCheckingAccountNoRe.ReplaceAllString(valueOr(row.Counterparty, row.Description), ""), summary)
			row.Description = summary
		}
	}
	booking, err := book(ctx, s, input, statement)
	if err != nil {
		return booking, err
	}
	accounts := map[string]string{}
	if !without {
		if accounts, err = s.cmbCheckingCurrencyAccounts(ctx, input.Config.Config); err != nil {
			return booking, err
		}
	}
	rows := make(map[int]statementRow, len(statement.Rows))
	for _, row := range statement.Rows {
		rows[row.Line] = row
	}
	entries := make(map[int]*bookedEntry, len(booking.Entries))
	for index := range booking.Entries {
		entry := &booking.Entries[index]
		if len(entry.Lines) != 1 {
			continue
		}
		row := rows[entry.Lines[0]]
		entries[row.Line] = entry
		if own := entry.sidePosting(row.Amount, true); own >= 0 && accounts[row.Currency] != "" {
			entry.Postings[own].Account = accounts[row.Currency]
		}
	}
	joined := booking.Entries[:0]
	for index := range booking.Entries {
		entry := booking.Entries[index]
		if len(entry.Lines) != 1 {
			joined = append(joined, entry)
			continue
		}
		row := rows[entry.Lines[0]]
		other := entries[row.ExchangeLine]
		if other == nil {
			joined = append(joined, entry)
			continue
		}
		if row.ExchangeLine < row.Line {
			continue
		}
		joined = append(joined, exchangeEntry(entry, row, *other, rows[row.ExchangeLine]))
	}
	booking.Entries = joined
	return booking, nil
}

// exchangeEntry writes the foreign amount at the total price the bank took.
func exchangeEntry(left bookedEntry, leftRow statementRow, right bookedEntry, rightRow statementRow) bookedEntry {
	home, homeRow, foreign, foreignRow := left, leftRow, right, rightRow
	if leftRow.Currency != "CNY" && rightRow.Currency == "CNY" {
		home, homeRow, foreign, foreignRow = right, rightRow, left, leftRow
	}
	entry := left
	entry.Lines = []int{leftRow.Line, rightRow.Line}
	entry.Postings = nil
	account := func(entry bookedEntry, row statementRow) string {
		return entry.Postings[entry.sidePosting(row.Amount, true)].Account
	}
	foreignAccount := account(foreign, foreignRow)
	if foreignAccount == unknownFunding {
		foreignAccount = unknownTransferOther
	}
	entry.Postings = append(entry.Postings, bookedPosting{Account: foreignAccount, Amount: foreignRow.Amount, Currency: foreignRow.Currency,
		TotalCost: abs(homeRow.Amount), CostCurrency: homeRow.Currency})
	entry.post(account(home, homeRow), homeRow.Amount, homeRow.Currency)
	return entry
}

// cmbCheckingCurrencyAccounts reads currencyAccounts, which DEG does not know.
func (s *Server) cmbCheckingCurrencyAccounts(ctx context.Context, path string) (map[string]string, error) {
	raw, err := s.readLedgerFileContent(ctx, path)
	if err != nil {
		return nil, err
	}
	var config struct {
		CurrencyAccounts map[string]string `yaml:"currencyAccounts"`
	}
	if err := yaml.Unmarshal(raw, &config); err != nil {
		return nil, err
	}
	return config.CurrencyAccounts, nil
}

type cmbCheckingPDFResult struct {
	CSV      string
	RowCount int
	Warnings []string
}

func parseCmbCheckingPDFToCSV(inputFile string) (cmbCheckingPDFResult, error) {
	if result, err := parseCmbCheckingPDFWithPDFium(inputFile); err == nil && result.RowCount > 0 {
		return result, nil
	}

	file, reader, err := pdf.Open(inputFile)
	if err != nil {
		return cmbCheckingPDFResult{}, err
	}
	defer file.Close()
	if reader.NumPage() == 0 {
		return cmbCheckingPDFResult{}, errors.New("招商银行储蓄卡 PDF 没有页面")
	}
	headerInfo, err := extractCmbCheckingPDFHeaderInfo(reader.Page(1))
	if err == nil {
		rows := [][]string{}
		for pageNo := 1; pageNo <= reader.NumPage(); pageNo++ {
			for _, row := range extractCmbCheckingPDFRows(reader.Page(pageNo), headerInfo) {
				if looksLikeCmbCheckingPDFDataRow(row) {
					rows = append(rows, row)
				}
			}
		}
		if len(rows) > 0 {
			return cmbCheckingPDFRowsResult(rows), nil
		}
	}
	rows := [][]string{}
	lineRe := regexp.MustCompile(`^\s*(\d{4}-\d{2}-\d{2})\s+([A-Z][A-Z0-9]*)\s+(-?[\d,]+\.\d{2})\s+(-?[\d,]+\.\d{2})\s+(.+?)\s{2,}(.+?)\s*$`)
	for pageNo := 1; pageNo <= reader.NumPage(); pageNo++ {
		lines := groupPDFTextLines(pageTextItems(reader.Page(pageNo)))
		for _, line := range lines {
			text := strings.TrimSpace(compactPDFLineText(line))
			m := lineRe.FindStringSubmatch(text)
			if m == nil {
				continue
			}
			rows = append(rows, []string{m[1], m[2], m[3], m[4], strings.TrimSpace(m[5]), strings.TrimSpace(m[6])})
		}
	}
	if len(rows) == 0 {
		return cmbCheckingPDFResult{}, errors.New("未从招商银行储蓄卡 PDF 中解析到交易明细，请上传已转换 CSV")
	}
	return cmbCheckingPDFRowsResult(rows), nil
}

func parseCmbCheckingPDFWithPDFium(inputFile string) (cmbCheckingPDFResult, error) {
	text, err := extractPDFPlainText(inputFile)
	if err != nil {
		return cmbCheckingPDFResult{}, err
	}
	return parseCmbCheckingPDFLayoutText(text)
}

func parseCmbCheckingPDFLayoutText(text string) (cmbCheckingPDFResult, error) {
	rows := [][]string{}
	lineRe := regexp.MustCompile(`^\s*(\d{4}-\d{2}-\d{2})\s+([A-Z][A-Z0-9]*)\s+(-?[\d,]+\.\d{2})\s+(-?[\d,]+\.\d{2})\s+(.+?)\s*$`)
	for _, rawLine := range strings.Split(strings.ReplaceAll(text, "\r\n", "\n"), "\n") {
		line := strings.TrimSpace(rawLine)
		if line == "" {
			continue
		}
		m := lineRe.FindStringSubmatch(line)
		if m != nil {
			summary, counterparty := splitCmbCheckingPDFSummaryCounterparty(m[5])
			rows = append(rows, []string{m[1], m[2], m[3], m[4], summary, counterparty})
			continue
		}
		if len(rows) == 0 || !looksLikeCmbCheckingPDFContinuation(line) {
			continue
		}
		last := rows[len(rows)-1]
		last[5] = strings.TrimSpace(strings.Join([]string{last[5], line}, " "))
	}
	if len(rows) == 0 {
		return cmbCheckingPDFResult{}, errors.New("未从招商银行储蓄卡 PDF 中解析到交易明细")
	}
	return cmbCheckingPDFRowsResult(rows), nil
}

func splitCmbCheckingPDFSummaryCounterparty(value string) (string, string) {
	value = strings.TrimSpace(value)
	summaries := []string{
		"银联线上有卡支付",
		"结售汇即时售汇",
		"结售汇即时结汇",
		"掌上生活还款",
		"银联快捷支付",
		"快捷支付",
		"快捷退款",
		"网联收款",
		"汇入汇款",
		"代发款项",
	}
	for _, summary := range summaries {
		if value == summary {
			return summary, ""
		}
		if strings.HasPrefix(value, summary+" ") {
			return summary, strings.TrimSpace(strings.TrimPrefix(value, summary))
		}
	}
	if m := regexp.MustCompile(`^(.+?)\s{2,}(.+)$`).FindStringSubmatch(value); m != nil {
		return strings.TrimSpace(m[1]), strings.TrimSpace(m[2])
	}
	fields := strings.Fields(value)
	if len(fields) >= 2 {
		return fields[0], strings.Join(fields[1:], " ")
	}
	return value, ""
}

func looksLikeCmbCheckingPDFContinuation(line string) bool {
	if strings.Contains(line, "温馨提示") || strings.Contains(line, "招商银行交易流水") || strings.Contains(line, "Transaction Statement") {
		return false
	}
	if regexp.MustCompile(`^\d+/\d+$`).MatchString(line) || strings.Contains(line, "————") {
		return false
	}
	if regexp.MustCompile(`^\d{4}-\d{2}-\d{2}\s+`).MatchString(line) {
		return false
	}
	if strings.Contains(line, "记账日期") || strings.Contains(line, "Date Currency") || strings.Contains(line, "Amount Balance") {
		return false
	}
	return true
}

func cmbCheckingPDFRowsResult(rows [][]string) cmbCheckingPDFResult {
	csvRows := []string{csvLine(cmbCheckingCSVHeaders)}
	for _, row := range rows {
		csvRows = append(csvRows, csvLine(padCSVRow(row, len(cmbCheckingCSVHeaders))))
	}
	return cmbCheckingPDFResult{
		CSV:      strings.Join(csvRows, "\n"),
		RowCount: len(rows),
		Warnings: []string{"招商银行储蓄卡 PDF 已转换为 CSV；请在预览中核对商户、金额和分类。"},
	}
}

func extractCmbCheckingPDFHeaderInfo(page pdf.Page) (cmbPDFHeaderInfo, error) {
	lines := groupPDFTextLines(pageTextItems(page))
	var headerLine pdfTextLine
	for _, line := range lines {
		text := compactPDFLineText(line)
		matchesAllHeaders := true
		for _, header := range cmbCheckingPDFHeaders {
			if !strings.Contains(text, header) {
				matchesAllHeaders = false
				break
			}
		}
		if matchesAllHeaders {
			headerLine = line
			break
		}
	}
	if len(headerLine.Items) == 0 {
		return cmbPDFHeaderInfo{}, fmt.Errorf("未找到招行储蓄卡 PDF 表头: %s", strings.Join(cmbCheckingPDFHeaders, ", "))
	}
	ranges := []cmbPDFColumnRange{}
	for index, header := range cmbCheckingPDFHeaders {
		x, ok := findHeaderX(headerLine, header)
		if !ok {
			return cmbPDFHeaderInfo{}, fmt.Errorf("未找到招行储蓄卡 PDF 表头: %s", header)
		}
		ranges = append(ranges, cmbPDFColumnRange{Title: header, Index: index, Left: x, Right: 9999})
	}
	sort.Slice(ranges, func(i, j int) bool { return ranges[i].Left < ranges[j].Left })
	for i := range ranges {
		if i+1 < len(ranges) {
			ranges[i].Right = ranges[i+1].Left - 0.01
		}
	}
	sort.Slice(ranges, func(i, j int) bool { return ranges[i].Index < ranges[j].Index })
	return cmbPDFHeaderInfo{Title: "招商银行储蓄卡交易流水", Ranges: ranges}, nil
}

func extractCmbCheckingPDFRows(page pdf.Page, headerInfo cmbPDFHeaderInfo) [][]string {
	lines := groupPDFTextLines(pageTextItems(page))
	rows := [][]string{}
	for _, line := range lines {
		cells := make([]string, len(cmbCheckingPDFHeaders))
		hasCell := false
		for _, item := range line.Items {
			col := cmbPDFColumnForX(item.X, headerInfo.Ranges)
			if col < 0 {
				continue
			}
			cells[col] += strings.TrimSpace(item.Text)
			hasCell = true
		}
		if hasCell {
			rows = append(rows, cells)
		}
	}
	return rows
}

func looksLikeCmbCheckingPDFDataRow(row []string) bool {
	if len(row) < len(cmbCheckingPDFHeaders) {
		return false
	}
	dateRe := regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`)
	moneyRe := regexp.MustCompile(`^-?\d[\d,]*\.\d{2}$`)
	return dateRe.MatchString(strings.TrimSpace(row[0])) &&
		strings.TrimSpace(row[1]) != "" &&
		moneyRe.MatchString(strings.TrimSpace(row[2])) &&
		moneyRe.MatchString(strings.TrimSpace(row[3])) &&
		strings.TrimSpace(row[4]) != ""
}
