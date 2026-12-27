package app

import (
	"regexp"
	"strconv"
	"strings"
	"time"
)

var (
	tableYearFirstRe = regexp.MustCompile(`^(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})日?(?:[ T].*)?$`)
	tableCompactRe   = regexp.MustCompile(`^(\d{4})(\d{2})(\d{2})(?:\s?\d{6}|\s.*)?$`)
	tableYearLastRe  = regexp.MustCompile(`^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4}|\d{2})(?:\s.*)?$`)
)

// parseTableDate returns the date as yyyy-mm-dd. order is dmy or mdy; without
// it a date that could be either is read as dmy.
func parseTableDate(cell, order string) (string, bool) {
	cell = strings.TrimSpace(cell)
	parts := tableYearFirstRe.FindStringSubmatch(cell)
	if parts == nil {
		parts = tableCompactRe.FindStringSubmatch(cell)
	}
	if parts != nil {
		return validTableDate(parts[1], parts[2], parts[3])
	}
	if parts = tableYearLastRe.FindStringSubmatch(cell); parts != nil {
		year, day, month := parts[3], parts[1], parts[2]
		if len(year) == 2 {
			year = "20" + year
		}
		if second, _ := strconv.Atoi(parts[2]); order == "mdy" || (order == "" && second > 12) {
			day, month = month, day
		}
		return validTableDate(year, month, day)
	}
	for _, layout := range []string{"2 Jan 2006", "2-Jan-2006", "2-Jan-06", "2 Jan 06", "Jan 2, 2006", "Jan 2 2006", "January 2, 2006", "2 January 2006"} {
		if date, err := time.Parse(layout, cell); err == nil {
			return date.Format("2006-01-02"), true
		}
	}
	return "", false
}

// tableShortDateRe is a date without its year, as card bills print them.
var tableShortDateRe = regexp.MustCompile(`^(?:\d{1,2}[-/]\d{1,2}|\d{1,2}月\d{1,2}日?|\d{4})$`)

// tableShortDate gives the date its year from the last day the bill names.
func tableShortDate(cell, order string, latest time.Time) string {
	if len(cell) == 4 && digitsOnly(cell) == cell {
		cell = cell[:2] + "/" + cell[2:]
	}
	return pdfDate("", cell, order, latest)
}

func validTableDate(year, month, day string) (string, bool) {
	y, _ := strconv.Atoi(year)
	m, _ := strconv.Atoi(month)
	d, _ := strconv.Atoi(day)
	date := time.Date(y, time.Month(m), d, 0, 0, 0, 0, time.UTC)
	if y < 1970 || y > 2200 || date.Day() != d || int(date.Month()) != m {
		return "", false
	}
	return date.Format("2006-01-02"), true
}

var (
	tableNumberRe        = regexp.MustCompile(`^(?:\d+|\d{1,3}(?:,\d{3})+)?(?:\.(\d+))?$`)
	tableEuropeNumberRe  = regexp.MustCompile(`^\d{1,3}(?:\.\d{3})*,\d{2}$`)
	tableCurrencyMarkRe  = regexp.MustCompile(`^([A-Z]{2,3}\$?|[¥￥$€£]|HK\$|US\$)\s*`)
	tableCurrencyAfterRe = regexp.MustCompile(`\s*([A-Z]{3}|元)$`)
)

// parseTableAmount reads an amount into cents, with the currency the cell
// names. An amount finer than a cent is refused rather than rounded.
func parseTableAmount(cell string) (int, string, bool) {
	text := strings.NewReplacer(" ", "", "\u00a0", "", "，", ",", "−", "-", "－", "-", "（", "(", "）", ")").Replace(strings.ToUpper(cell))
	negative := false
	if strings.HasPrefix(text, "(") && strings.HasSuffix(text, ")") {
		negative, text = true, text[1:len(text)-1]
	}
	for _, suffix := range []string{"DR", "CR"} {
		text = strings.TrimSuffix(text, suffix)
	}
	takeSign := func() {
		switch {
		case strings.HasPrefix(text, "-"):
			negative, text = !negative, text[1:]
		case strings.HasPrefix(text, "+"):
			text = text[1:]
		}
	}
	currency := ""
	takeSign()
	if match := tableCurrencyMarkRe.FindStringSubmatch(text); match != nil {
		currency, text = normalizeTableCurrency(match[1]), text[len(match[0]):]
		if _, known := tableCurrencyNames[match[1]]; currency == "" && !known {
			return 0, "", false
		}
	}
	if match := tableCurrencyAfterRe.FindStringSubmatch(text); match != nil {
		currency, text = valueOr(currency, normalizeTableCurrency(match[1])), text[:len(text)-len(match[0])]
	}
	takeSign()
	if strings.HasSuffix(text, "-") {
		negative, text = !negative, text[:len(text)-1]
	}
	if tableEuropeNumberRe.MatchString(text) {
		text = strings.ReplaceAll(strings.ReplaceAll(text, ".", ""), ",", ".")
	}
	match := tableNumberRe.FindStringSubmatch(text)
	if match == nil || text == "" || text == "." {
		return 0, currency, false
	}
	whole, fraction, _ := strings.Cut(strings.ReplaceAll(text, ",", ""), ".")
	fraction = strings.TrimRight(fraction, "0")
	if len(fraction) > 2 || len(whole) > 13 {
		return 0, currency, false
	}
	amount, err := strconv.Atoi(whole + (fraction + "00")[:2])
	if err != nil {
		return 0, currency, false
	}
	if negative {
		amount = -amount
	}
	return amount, currency, true
}

var tableCurrencyNames = map[string]string{
	"人民币": "CNY", "RMB": "CNY", "¥": "", "￥": "", "$": "", "元": "", "€": "EUR", "£": "GBP",
	"港币": "HKD", "港元": "HKD", "HK$": "HKD", "美元": "USD", "US$": "USD", "欧元": "EUR", "英镑": "GBP",
	"日元": "JPY", "日圆": "JPY", "澳元": "AUD", "澳大利亚元": "AUD", "加元": "CAD", "加拿大元": "CAD",
	"新加坡元": "SGD", "新币": "SGD", "澳门元": "MOP", "台币": "TWD", "新台币": "TWD", "韩元": "KRW", "韩币": "KRW",
	"瑞士法郎": "CHF", "新西兰元": "NZD", "泰铢": "THB",
}

func normalizeTableCurrency(name string) string {
	name = strings.ToUpper(strings.TrimSpace(name))
	if code, ok := tableCurrencyNames[name]; ok {
		return code
	}
	if len(name) == 3 && strings.Trim(name, "ABCDEFGHIJKLMNOPQRSTUVWXYZ") == "" {
		return name
	}
	return ""
}
