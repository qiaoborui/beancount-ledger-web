package app

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// pdfProviderID is the channel for a PDF no other channel reads: every line
// with a date and an amount is a transaction, and the user checks each.
const pdfProviderID = "pdf"

var (
	errPDFWithoutText = errors.New("这份 PDF 里没有文字，可能是扫描件或图片。请改用银行导出的 CSV 或 Excel；也可以交给 Pilot 读")
	errPDFWithoutRows = errors.New("这份 PDF 里没有找到带日期和金额的交易。请改用银行导出的 CSV 或 Excel；也可以交给 Pilot 读")
)

var (
	pdfDateRe = regexp.MustCompile(`(?i)^(?:(\d{4}\s?[-/.年]\s?\d{1,2}\s?[-/.月]\s?\d{1,2}日?|(?:19|20)\d{6}|\d{1,2}[-/.]\d{1,2}[-/.](?:\d{4}|\d{2})|\d{1,2}[ -](?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*[ -,]+\d{4}|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.? \d{1,2},? \d{4})|(\d{1,2}[-/]\d{1,2}|\d{1,2}月\d{1,2}日|\d{1,2} ?(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.? \d{1,2}))(?:\s+\d{1,2}:\d{2}(?::\d{2})?)?(?:\s+|$)`)
	// pdfMoneyRe wants two decimals: a bare number is as likely a reference.
	pdfMoneyRe = regexp.MustCompile(`(?i)^(?:[(（]?[-+−－]?\s?(?:[A-Z]{3}|HK\$|US\$|[¥￥$€£])?\s?[-+−－]?(?:\d{1,3}(?:,\d{3})+|\d+)\.\d{2}[)）]?-?)(?:CR|DR)?$`)
	pdfDayRe   = regexp.MustCompile(`(?i)(?:19|20)\d{2}\s?[-/.年]\s?\d{1,2}\s?[-/.月]\s?\d{1,2}|\d{1,2}[-/.]\d{1,2}[-/.](?:19|20)\d{2}|\d{1,2} (?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* (?:19|20)\d{2}|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* \d{1,2},? (?:19|20)\d{2}`)
	pdfRowNoRe = regexp.MustCompile(`^\d{1,4}\s+`)
	// pdfSummaryRe is for lines about the bill rather than a transaction.
	pdfSummaryRe    = regexp.MustCompile(`(?i)应还|到期|还款日|账单日|最低还款|额度|账单周期|本期账单|上期|statement|credit limit|minimum payment|amount due|due date|balance (?:brought|carried|forward)|brought forward|carried forward|previous balance|new balance|closing|page \d`)
	pdfPeriodRe     = regexp.MustCompile(`(?i)^(?:至|到|to\b|[-–—~～])`)
	pdfCreditCardRe = regexp.MustCompile(`(?i)信用卡|credit card|贷记卡`)
	pdfIssuerRe     = regexp.MustCompile(`(?i)招商银行信用卡|招行信用卡`)
	pdfCmbDebitRe   = regexp.MustCompile(`招商银行(?:股份有限公司)?.{0,12}交易流水`)
)

type pdfReading struct {
	Statement importStatement
	Unread    []string
	Balance   tableBalanceCheck
}

// pdfLine is a line that starts with a date.
type pdfLine struct {
	number  int
	date    string
	text    string
	amounts []pdfAmount
}

type pdfAmount struct {
	value    int
	currency string
	// credit and debit are a CR or DR after the amount.
	credit, debit bool
}

// readPDFStatement finds the transactions in a PDF's text. The meaning of the
// columns is lost there, so a running balance, when there is one, tells which
// amount is the transaction's and which way it went.
func readPDFStatement(text, filename string) pdfReading {
	lines := strings.Split(strings.ReplaceAll(text, "\r", "\n"), "\n")
	name := guessTableName(bankTable{Cover: pdfCover(lines)}, filename)
	card := pdfCreditCardRe.MatchString(text)
	if card && strings.HasSuffix(name, "银行") {
		name += "信用卡"
	}
	latest := pdfLatestDay(text)
	order := guessPDFDateOrder(lines)
	tail := bankTable{Cover: pdfCover(lines)}.coverTail()

	var reading pdfReading
	var found []pdfLine
	for index, raw := range lines {
		line, dated := parsePDFLine(raw, order, latest)
		if !dated || tableTotalRe.MatchString(raw) || pdfSummaryRe.MatchString(raw) {
			continue
		}
		line.number = index + 1
		if len(line.amounts) == 0 || line.date == "" {
			// A date on its own is a heading, and "a 至 b" is the bill's period.
			if line.text != "" && !pdfPeriodRe.MatchString(line.text) {
				reading.Unread = append(reading.Unread, "有日期但没有读到金额，没有导入："+shortTableText(raw))
			}
			continue
		}
		found = append(found, line)
	}

	amounts, explained, check := pdfAmountsByBalance(found)
	balanced := amounts != nil
	reading.Balance = check
	negatives := false
	for _, line := range found {
		negatives = negatives || line.amounts[0].value < 0
	}
	for index, line := range found {
		amount := line.amounts[0]
		words := line.text
		value := amount.value
		switch {
		case balanced:
			value = amounts[index]
		case amount.credit:
			value = abs(value)
		case amount.debit:
			value = -abs(value)
		case card:
			// A card bill counts what is owed: spending is positive.
			if value = -value; !negatives && tableInflowRe.MatchString(words) {
				value = abs(value)
			}
		case !negatives && !tableInflowRe.MatchString(words) && tableDirection(firstDirectionWord(words)) <= 0:
			value = -value
		}
		row := statementRow{Line: len(reading.Statement.Rows) + 1, Date: line.date, Amount: value, Currency: amount.currency,
			Counterparty: valueOr(words, name), Description: valueOr(words, name), Instrument: cardInstrument(name, tail),
			Unverified: !balanced || !explained[index]}
		row.Kind = statementKindForAmount(value)
		switch {
		case card:
			row.Kind = creditCardRowKind(value, words)
		case value > 0 && tableRefundRe.MatchString(words):
			row.Kind = statementRowRefund
		case value < 0 && tableCardPaidRe.MatchString(words):
			row.asTransfer(row.Instrument, "")
		}
		row.Metadata = []bookedMetadata{{Key: "source", Value: name}, {Key: "method", Value: row.Instrument}}
		reading.Statement.Rows = append(reading.Statement.Rows, row)
	}
	return reading
}

// pdfCover is where a bill names the bank and the card.
func pdfCover(lines []string) [][]string {
	var cover [][]string
	for _, line := range lines[:min(len(lines), 40)] {
		cover = append(cover, []string{strings.TrimSpace(line)})
	}
	return cover
}

// firstDirectionWord is a 支出 or 收入 that stands on its own in the line.
func firstDirectionWord(text string) string {
	for _, word := range strings.Fields(text) {
		if tableDirection(word) != 0 && utf8.RuneCountInString(word) <= 2 {
			return word
		}
	}
	return ""
}

// parsePDFLine reads a line that starts with a date, after an optional row
// number. date is empty when the day does not exist.
func parsePDFLine(raw, order string, latest time.Time) (pdfLine, bool) {
	rest := strings.Join(strings.Fields(strings.NewReplacer("\u00a0", " ", "\u3000", " ").Replace(raw)), " ")
	match := pdfDateRe.FindStringSubmatch(rest)
	if match == nil {
		trimmed := pdfRowNoRe.ReplaceAllString(rest, "")
		if match = pdfDateRe.FindStringSubmatch(trimmed); trimmed == rest || match == nil {
			return pdfLine{}, false
		}
		rest = trimmed
	}
	line := pdfLine{date: pdfDate(match[1], match[2], order, latest)}
	rest = rest[len(match[0]):]
	// The posting date after the transaction's.
	if match = pdfDateRe.FindStringSubmatch(rest); match != nil {
		rest = rest[len(match[0]):]
	}
	var words []string
	currency := ""
	for _, word := range strings.Fields(rest) {
		if pdfMoneyRe.MatchString(word) {
			if value, named, ok := parseTableAmount(word); ok {
				upper := strings.ToUpper(word)
				line.amounts = append(line.amounts, pdfAmount{value: value, currency: valueOr(named, currency),
					credit: strings.HasSuffix(upper, "CR"), debit: strings.HasSuffix(upper, "DR")})
				continue
			}
		}
		upper := strings.ToUpper(word)
		if len(line.amounts) > 0 && (upper == "CR" || upper == "DR") {
			last := &line.amounts[len(line.amounts)-1]
			last.credit, last.debit = upper == "CR", upper == "DR"
			continue
		}
		if code := normalizeTableCurrency(word); code != "" && word == upper && (tableCurrencyNames[upper] != "" || slices.Contains(pdfCurrencies, code)) {
			currency = code
			if len(line.amounts) > 0 && line.amounts[0].currency == "" {
				line.amounts[0].currency = code
			}
			continue
		}
		words = append(words, word)
	}
	line.text = strings.Join(words, " ")
	return line, true
}

// pdfCurrencies are the codes taken for a currency in running text, where any
// three capitals could be a shop.
var pdfCurrencies = []string{"CNY", "HKD", "USD", "EUR", "GBP", "JPY", "SGD", "AUD", "CAD", "MOP", "TWD", "KRW", "CHF", "NZD", "THB"}

// pdfLatestDay is the last full date the bill prints, which gives the year of
// dates without one.
func pdfLatestDay(text string) time.Time {
	latest := time.Time{}
	for _, match := range pdfDayRe.FindAllString(text, -1) {
		if value, ok := parsePDFDay(match, ""); ok {
			if day, err := time.Parse("2006-01-02", value); err == nil && day.After(latest) && day.Before(time.Now().AddDate(1, 0, 0)) {
				latest = day
			}
		}
	}
	if latest.IsZero() {
		return time.Now()
	}
	return latest
}

func parsePDFDay(text, order string) (string, bool) {
	text = strings.TrimSpace(strings.NewReplacer(" 年", "年", "年 ", "年", "月 ", "月", ".", "-").Replace(text))
	if strings.Contains(text, "年") && !strings.HasSuffix(text, "日") {
		text += "日"
	}
	if date, ok := parseTableDate(text, order); ok {
		return date, true
	}
	// "01 May 2026" and "May 1, 2026", whatever the month's spelling.
	fields := strings.FieldsFunc(text, func(r rune) bool { return r == ' ' || r == ',' || r == '-' })
	if len(fields) != 3 {
		return "", false
	}
	day, month := fields[0], fields[1]
	if _, err := strconv.Atoi(day); err != nil {
		day, month = month, day
	}
	if len(month) < 3 {
		return "", false
	}
	date, err := time.Parse("2 Jan 2006", strings.TrimLeft(day, "0")+" "+strings.ToUpper(month[:1])+strings.ToLower(month[1:3])+" "+fields[2])
	if err != nil {
		return "", false
	}
	return date.Format("2006-01-02"), true
}

// pdfDate reads a full date, or one without a year as its last occurrence
// before the bill was made.
func pdfDate(full, short, order string, latest time.Time) string {
	if full != "" {
		date, _ := parsePDFDay(full, order)
		return date
	}
	short = strings.TrimSpace(short)
	for _, year := range []int{latest.Year(), latest.Year() - 1} {
		text := fmt.Sprintf("%s %d", short, year)
		switch {
		case strings.Contains(short, "月"):
			text = fmt.Sprintf("%d年%s", year, short)
		case strings.ContainsAny(short, "/-"):
			first, second, _ := strings.Cut(strings.ReplaceAll(short, "-", "/"), "/")
			if order == "dmy" {
				first, second = second, first
			}
			text = fmt.Sprintf("%d-%s-%s", year, first, second)
		case short[0] >= '0' && short[0] <= '9' && !strings.Contains(short, " "):
			cut := strings.IndexFunc(short, func(r rune) bool { return r > '9' })
			text = fmt.Sprintf("%s %s %d", short[:cut], short[cut:], year)
		}
		date, ok := parsePDFDay(text, "")
		if !ok {
			continue
		}
		// Bills can hold a few days past the day they were closed.
		if day, err := time.Parse("2006-01-02", date); err == nil && !day.After(latest.AddDate(0, 0, 10)) {
			return date
		}
	}
	return ""
}

// guessPDFDateOrder reads 13/05 as day first. Without such a date, a full one
// is day first and a short one, as Chinese bills write it, month first.
func guessPDFDateOrder(lines []string) string {
	var short, full []string
	for _, line := range lines {
		match := pdfDateRe.FindStringSubmatch(strings.TrimSpace(line))
		if match == nil {
			continue
		}
		if match[1] != "" {
			full = append(full, match[1])
		} else if strings.ContainsAny(match[2], "/-") {
			short = append(short, match[2])
		}
	}
	for _, value := range append(full, short...) {
		parts := strings.FieldsFunc(value, func(r rune) bool { return r == '/' || r == '-' || r == '.' })
		if len(parts) < 2 || len(parts[0]) > 2 {
			continue
		}
		first, _ := strconv.Atoi(parts[0])
		second, _ := strconv.Atoi(parts[1])
		if first > 12 && second <= 12 {
			return "dmy"
		}
		if second > 12 && first <= 12 {
			return "mdy"
		}
	}
	if len(short) > 0 {
		return "mdy"
	}
	return ""
}

// pdfAmountsByBalance tells whether the last amount of each line is a running
// balance. If it is, the change from line to line says how much each
// transaction was and which way it went; explained says for which lines.
func pdfAmountsByBalance(lines []pdfLine) ([]int, []bool, tableBalanceCheck) {
	const enough = 3
	if len(lines) < enough || slices.ContainsFunc(lines, func(line pdfLine) bool { return len(line.amounts) < 2 }) {
		return nil, nil, tableBalanceCheck{}
	}
	last := func(index int) int { return lines[index].amounts[len(lines[index].amounts)-1].value }
	names := func(index, change int) bool {
		for _, amount := range lines[index].amounts[:len(lines[index].amounts)-1] {
			if change != 0 && abs(amount.value) == abs(change) {
				return true
			}
		}
		return false
	}
	pairs := len(lines) - 1
	for _, newestFirst := range []bool{false, true} {
		amounts, explained, matched := make([]int, len(lines)), make([]bool, len(lines)), 0
		for index := 1; index < len(lines); index++ {
			target, change := index, last(index)-last(index-1)
			if newestFirst {
				target, change = index-1, -change
			}
			if names(target, change) {
				amounts[target], explained[target] = change, true
				matched++
			}
		}
		if matched*10 < pairs*7 {
			continue
		}
		for index, line := range lines {
			if explained[index] {
				continue
			}
			// The first line, or one the balance does not explain, goes by
			// its own sign and words.
			amounts[index] = line.amounts[0].value
			if amounts[index] > 0 && !tableInflowRe.MatchString(line.text) && tableDirection(firstDirectionWord(line.text)) <= 0 && !line.amounts[0].credit {
				amounts[index] = -amounts[index]
			}
		}
		return amounts, explained, tableBalanceCheck{Checked: pairs, Matched: matched}
	}
	return nil, nil, tableBalanceCheck{}
}

// detectPDF reads a PDF no channel claimed.
func detectPDF(filename string, content []byte) (providerDetection, bool, error) {
	if strings.ToLower(filepath.Ext(filename)) != ".pdf" {
		return providerDetection{}, false, nil
	}
	text, err := extractPDFPlainTextFromBytes(content)
	if err != nil {
		return providerDetection{}, false, fmt.Errorf("打不开这份 PDF，可能有密码或已损坏：%w", err)
	}
	if len(strings.Fields(text)) < 5 {
		return providerDetection{}, false, errPDFWithoutText
	}
	if len(readPDFStatement(text, filename).Statement.Rows) == 0 {
		return providerDetection{}, false, errPDFWithoutRows
	}
	return providerDetection{Provider: pdfProviderID, Reason: "按 PDF 里带日期和金额的行读取", Confidence: "low"}, true, nil
}

func (s *Server) preparePDFInput(input importFileInput) (preparedImportInput, error) {
	content, err := os.ReadFile(input.InputFile)
	if err != nil {
		return preparedImportInput{}, err
	}
	text, err := extractPDFPlainTextFromBytes(content)
	if err != nil {
		return preparedImportInput{}, fmt.Errorf("打不开这份 PDF，可能有密码或已损坏：%w", err)
	}
	reading := readPDFStatement(text, input.OriginalFilename)
	if len(reading.Statement.Rows) == 0 {
		return preparedImportInput{}, errPDFWithoutRows
	}
	warnings := reading.Unread
	const listed = 20
	if len(warnings) > listed {
		warnings = append(warnings[:listed:listed], fmt.Sprintf("另外还有 %d 行没有读到金额。", len(reading.Unread)-listed))
	}
	unverified := 0
	for _, row := range reading.Statement.Rows {
		if row.Unverified {
			unverified++
		}
	}
	if unverified > 0 {
		warnings = append(warnings, fmt.Sprintf("PDF 是按行读的，共读出 %d 笔，其中 %d 笔请对照原文核对金额和收支方向，也看看有没有少。", len(reading.Statement.Rows), unverified))
	}
	if warning := (tableReading{Balance: reading.Balance}).balanceWarning(); warning != "" {
		warnings = append(warnings, warning)
	}
	return s.writeParsedStatement(input.ImportID, reading.Statement, len(reading.Unread), warnings)
}
