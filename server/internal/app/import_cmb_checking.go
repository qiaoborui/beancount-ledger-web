package app

import (
	"context"
	"crypto/sha256"
	"encoding/csv"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	pdf "github.com/ledongthuc/pdf"
	"gopkg.in/yaml.v3"
)

var cmbCheckingCSVHeaders = []string{"记账日期", "货币", "交易金额", "联机余额", "交易摘要", "对手信息", "客户摘要"}
var cmbCheckingPDFHeaders = cmbCheckingCSVHeaders[:6]

type cmbCheckingConfig struct {
	DefaultDebitAccount  string                   `yaml:"defaultDebitAccount"`
	DefaultCreditAccount string                   `yaml:"defaultCreditAccount"`
	CashAccount          string                   `yaml:"cashAccount"`
	CurrencyAccounts     map[string]string        `yaml:"currencyAccounts"`
	DefaultCurrency      string                   `yaml:"defaultCurrency"`
	Title                string                   `yaml:"title"`
	CMBChecking          cmbCheckingConfigSection `yaml:"cmbChecking"`
}

type cmbCheckingConfigSection struct {
	Rules []cmbCheckingRule `yaml:"rules"`
}

type cmbCheckingRule struct {
	Item          string `yaml:"item"`
	TargetAccount string `yaml:"targetAccount"`
}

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

func (s *Server) generateCmbCheckingBean(inputFile, outputFile string) error {
	config, err := s.loadCmbCheckingConfig()
	if err != nil {
		return err
	}
	rows, err := readCmbCheckingCSVRows(inputFile)
	if err != nil {
		return err
	}
	blocks := make([]string, 0, len(rows))
	for index := 0; index < len(rows); index++ {
		row := rows[index]
		amount := cents(row.Amount)
		if amount == 0 {
			continue
		}
		if index+1 < len(rows) && cmbCheckingRowsAreFXPair(row, rows[index+1], config.DefaultCurrency) {
			block, err := renderCmbCheckingFXEntry(row, rows[index+1], config)
			if err != nil {
				return err
			}
			blocks = append(blocks, block)
			index++
			continue
		}
		blocks = append(blocks, renderCmbCheckingEntry(row, amount, config))
	}
	if len(blocks) == 0 {
		return errors.New("招商银行储蓄卡流水没有可生成的交易")
	}
	if err := os.MkdirAll(filepath.Dir(outputFile), 0o700); err != nil {
		return err
	}
	return os.WriteFile(outputFile, []byte(strings.Join(blocks, "\n\n")+"\n"), 0o600)
}

func (s *Server) loadCmbCheckingConfig() (cmbCheckingConfig, error) {
	config := cmbCheckingConfig{
		DefaultDebitAccount:  "Expenses:Unknown",
		DefaultCreditAccount: "Income:Other",
		CashAccount:          "Assets:CN:CMB:Checking",
		DefaultCurrency:      "CNY",
		Title:                "招商银行储蓄卡流水",
	}
	raw, err := s.readLedgerFileContent(context.Background(), "imports/cmb-checking-config.yaml")
	if err != nil {
		return config, err
	}
	if err := yaml.Unmarshal(raw, &config); err != nil {
		return config, err
	}
	if config.DefaultDebitAccount == "" {
		config.DefaultDebitAccount = "Expenses:Unknown"
	}
	if config.DefaultCreditAccount == "" {
		config.DefaultCreditAccount = "Income:Other"
	}
	if config.CashAccount == "" {
		config.CashAccount = "Assets:CN:CMB:Checking"
	}
	if config.CurrencyAccounts == nil {
		config.CurrencyAccounts = map[string]string{}
	}
	if config.CurrencyAccounts["CNY"] == "" {
		config.CurrencyAccounts["CNY"] = config.CashAccount
	}
	if config.DefaultCurrency == "" {
		config.DefaultCurrency = "CNY"
	}
	return config, nil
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

func renderCmbCheckingEntry(row cmbCheckingRow, amount int, config cmbCheckingConfig) string {
	target := cmbCheckingTargetAccount(row, amount, config)
	currency := valueOr(row.Currency, config.DefaultCurrency)
	payee := cmbCheckingPayee(row.Counterparty, row.Summary)
	orderID := cmbCheckingOrderID(row)
	txType := "credit"
	if amount < 0 {
		txType = "debit"
	}
	lines := []string{fmt.Sprintf(`%s * "%s" "%s"`, row.Date, escapeBean(payee), escapeBean(row.Summary))}
	lines = append(lines,
		fmt.Sprintf(`  method: "%s"`, escapeBean(row.Summary)),
		fmt.Sprintf(`  onlineBalance: "%s"`, escapeBean(row.OnlineBalance)),
		fmt.Sprintf(`  orderId: "%s"`, orderID),
		fmt.Sprintf(`  row: "%d"`, row.RowNumber),
		`  source: "cmb-checking"`,
		fmt.Sprintf(`  txType: "%s"`, txType),
	)
	if strings.TrimSpace(row.Counterparty) != "" {
		lines = append(lines, fmt.Sprintf(`  counterparty: "%s"`, escapeBean(row.Counterparty)))
	}
	if amount < 0 {
		lines = append(lines,
			fmt.Sprintf("  %-34s %12s %s", target, fromCents(-amount), currency),
			fmt.Sprintf("  %-34s %12s %s", config.CashAccount, fromCents(amount), currency),
		)
		return strings.Join(lines, "\n")
	}
	lines = append(lines,
		fmt.Sprintf("  %-34s %12s %s", config.CashAccount, fromCents(amount), currency),
		fmt.Sprintf("  %-34s %12s %s", target, fromCents(-amount), currency),
	)
	return strings.Join(lines, "\n")
}

func cmbCheckingRowsAreFXPair(left, right cmbCheckingRow, defaultCurrency string) bool {
	if left.Date != right.Date {
		return false
	}
	if !cmbCheckingFXSummary(left.Summary) || left.Summary != right.Summary {
		return false
	}
	if strings.TrimSpace(left.Counterparty) != strings.TrimSpace(right.Counterparty) {
		return false
	}
	leftCurrency := valueOr(left.Currency, defaultCurrency)
	rightCurrency := valueOr(right.Currency, defaultCurrency)
	if leftCurrency == rightCurrency {
		return false
	}
	if leftCurrency != defaultCurrency && rightCurrency != defaultCurrency {
		return false
	}
	leftAmount := cents(left.Amount)
	rightAmount := cents(right.Amount)
	return leftAmount != 0 && rightAmount != 0 && sign(leftAmount) != sign(rightAmount)
}

func cmbCheckingFXSummary(summary string) bool {
	return strings.Contains(summary, "结售汇即时售汇") || strings.Contains(summary, "结售汇即时结汇")
}

func renderCmbCheckingFXEntry(left, right cmbCheckingRow, config cmbCheckingConfig) (string, error) {
	defaultCurrency := valueOr(config.DefaultCurrency, "CNY")
	cnyRow, foreignRow := left, right
	if valueOr(left.Currency, defaultCurrency) != defaultCurrency {
		cnyRow, foreignRow = right, left
	}
	cnyAmount := cents(cnyRow.Amount)
	foreignAmount := cents(foreignRow.Amount)
	foreignCurrency := valueOr(foreignRow.Currency, defaultCurrency)
	cnyAccount := cmbCheckingCurrencyAccount(defaultCurrency, config)
	foreignAccount := cmbCheckingCurrencyAccount(foreignCurrency, config)
	if cnyAccount == "" {
		return "", fmt.Errorf("招商银行储蓄卡换汇缺少 %s 币种账户配置", defaultCurrency)
	}
	if foreignAccount == "" {
		return "", fmt.Errorf("招商银行储蓄卡换汇缺少 %s 币种账户配置", foreignCurrency)
	}
	rate := cmbCheckingFXRate(cnyAmount, foreignAmount)
	payee := cmbCheckingPayee(left.Counterparty, left.Summary)
	lines := []string{fmt.Sprintf(`%s * "%s" "%s"`, left.Date, escapeBean(payee), escapeBean(left.Summary))}
	lines = append(lines,
		fmt.Sprintf(`  method: "%s"`, escapeBean(left.Summary)),
		fmt.Sprintf(`  onlineBalanceCny: "%s"`, escapeBean(cnyRow.OnlineBalance)),
		fmt.Sprintf(`  onlineBalanceForeign: "%s"`, escapeBean(foreignRow.OnlineBalance)),
		fmt.Sprintf(`  foreignCurrency: "%s"`, escapeBean(foreignCurrency)),
		fmt.Sprintf(`  orderId: "%s"`, cmbCheckingFXOrderID(left, right)),
		fmt.Sprintf(`  rows: "%d,%d"`, left.RowNumber, right.RowNumber),
		`  source: "cmb-checking"`,
		`  txType: "fx"`,
		fmt.Sprintf(`  fxRate: "%s %s/%s"`, rate, defaultCurrency, foreignCurrency),
	)
	if strings.TrimSpace(left.Counterparty) != "" {
		lines = append(lines, fmt.Sprintf(`  counterparty: "%s"`, escapeBean(left.Counterparty)))
	}
	if cnyAmount > 0 {
		lines = append(lines,
			fmt.Sprintf("  %-34s %12s %s", cnyAccount, fromCents(cnyAmount), defaultCurrency),
			fmt.Sprintf("  %-34s %12s %s @@ %s %s", foreignAccount, fromCents(foreignAmount), foreignCurrency, fromCents(cnyAmount), defaultCurrency),
		)
		return strings.Join(lines, "\n"), nil
	}
	lines = append(lines,
		fmt.Sprintf("  %-34s %12s %s @@ %s %s", foreignAccount, fromCents(foreignAmount), foreignCurrency, fromCents(-cnyAmount), defaultCurrency),
		fmt.Sprintf("  %-34s %12s %s", cnyAccount, fromCents(cnyAmount), defaultCurrency),
	)
	return strings.Join(lines, "\n"), nil
}

func cmbCheckingCurrencyAccount(currency string, config cmbCheckingConfig) string {
	if account := strings.TrimSpace(config.CurrencyAccounts[currency]); account != "" {
		return account
	}
	if currency == valueOr(config.DefaultCurrency, "CNY") {
		return config.CashAccount
	}
	return ""
}

func cmbCheckingFXRate(cnyAmount, foreignAmount int) string {
	cnyAmount = abs(cnyAmount)
	foreignAmount = abs(foreignAmount)
	if foreignAmount == 0 {
		return "0.000000"
	}
	return strings.TrimRight(strings.TrimRight(fmt.Sprintf("%.6f", float64(cnyAmount)/float64(foreignAmount)), "0"), ".")
}

func cmbCheckingTargetAccount(row cmbCheckingRow, amount int, config cmbCheckingConfig) string {
	text := row.Summary + " " + row.Counterparty
	for _, rule := range config.CMBChecking.Rules {
		for _, item := range strings.FieldsFunc(rule.Item, func(r rune) bool { return r == ',' || r == '，' }) {
			item = strings.TrimSpace(item)
			if item != "" && strings.Contains(text, item) && rule.TargetAccount != "" {
				return rule.TargetAccount
			}
		}
	}
	if amount > 0 {
		return config.DefaultCreditAccount
	}
	return config.DefaultDebitAccount
}

func cmbCheckingPayee(counterparty, summary string) string {
	payee := strings.TrimSpace(counterparty)
	payee = regexp.MustCompile(`\s*\d{6,}$`).ReplaceAllString(payee, "")
	payee = strings.TrimSpace(payee)
	if payee != "" {
		return payee
	}
	return valueOr(strings.TrimSpace(summary), "招商银行储蓄卡")
}

func cmbCheckingOrderID(row cmbCheckingRow) string {
	canonical := strings.Join([]string{row.Date, row.Currency, row.Amount, row.OnlineBalance, row.Summary, row.Counterparty}, "\x00")
	sum := sha256.Sum256([]byte(canonical))
	return "cmb-checking-" + hex.EncodeToString(sum[:8])
}

func cmbCheckingFXOrderID(left, right cmbCheckingRow) string {
	canonical := strings.Join([]string{
		left.Date, left.Currency, left.Amount, left.OnlineBalance, left.Summary, left.Counterparty,
		right.Date, right.Currency, right.Amount, right.OnlineBalance, right.Summary, right.Counterparty,
	}, "\x00")
	sum := sha256.Sum256([]byte(canonical))
	return "cmb-checking-fx-" + hex.EncodeToString(sum[:8])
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
