package app

import (
	"encoding/xml"
	"errors"
	"fmt"
	"html"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"unicode/utf8"

	"golang.org/x/net/html/charset"
	"golang.org/x/text/encoding/charmap"
)

// Banks around the world export the same few formats made for accounting
// software: OFX (also named QFX and QBO), QIF, CAMT.053 and MT940. Each says
// itself what is money in, so one reader covers every bank.

const bankFileProviderID = "bank-file"

var bankFileExtensions = []string{".ofx", ".qfx", ".qbo", ".qif", ".xml", ".sta", ".mt940", ".940", ".txt"}

// bankFileStatement is one account's part of a file.
type bankFileStatement struct {
	Bank       string
	Account    string
	Currency   string
	CreditCard bool
	Rows       []bankFileRow
	// Opening and Closing are the balances around the rows, when stated.
	Opening, Closing *int
}

type bankFileRow struct {
	Date        string
	Amount      int
	Currency    string
	Payee       string
	Description string
	// TransferTo is the user's other account, when the file names it.
	TransferTo string
	Reference  string
}

type bankFileReading struct {
	Statements []bankFileStatement
	Warnings   []string
	// Unread counts transactions the warnings list as not imported.
	Unread int
}

func (reading *bankFileReading) leaveOut(format string, args ...any) {
	reading.Unread++
	reading.Warnings = append(reading.Warnings, fmt.Sprintf(format, args...))
}

var (
	ofxStartRe   = regexp.MustCompile(`(?i)<OFX>|^\s*OFXHEADER`)
	qifStartRe   = regexp.MustCompile(`(?i)^\s*!(?:type|account|option|clear)\b`)
	camtStartRe  = regexp.MustCompile(`<(?:\w+:)?(?:BkToCstmrStmt|BkToCstmrAcctRpt)\b`)
	mt940StartRe = regexp.MustCompile(`(?m)^:6[01][FM]?:`)
)

func detectBankFile(_, sample, ext string) (providerDetection, bool) {
	name := bankFileFormat(sample)
	if name == "" || !stringIn(ext, bankFileExtensions) {
		return providerDetection{}, false
	}
	return providerDetection{Provider: bankFileProviderID, Reason: "文件内容是 " + name + " 格式", Confidence: "high"}, true
}

func bankFileFormat(text string) string {
	text = strings.TrimPrefix(text, "\ufeff")
	switch {
	case ofxStartRe.MatchString(text):
		return "OFX"
	case qifStartRe.MatchString(text):
		return "QIF"
	case camtStartRe.MatchString(text):
		return "CAMT"
	case mt940StartRe.MatchString(text):
		return "MT940"
	}
	return ""
}

func readBankFile(content []byte) (bankFileReading, error) {
	switch format := bankFileFormat(string(content)); format {
	case "OFX":
		text, err := decodeBankText(content)
		if err != nil {
			return bankFileReading{}, err
		}
		return readOFX(text), nil
	case "CAMT":
		return readCAMT(content)
	case "QIF", "MT940":
		text, err := decodeBankText(content)
		if err != nil {
			return bankFileReading{}, err
		}
		if format == "QIF" {
			return readQIF(text), nil
		}
		return readMT940(text), nil
	}
	return bankFileReading{}, errors.New("这不是能识别的 OFX、QIF、CAMT.053 或 MT940 账单")
}

// decodeBankText adds the Windows encoding western banks use to what tables
// are read in; only an OFX header tells it from GB18030.
func decodeBankText(content []byte) (string, error) {
	head := strings.ToUpper(string(content[:min(len(content), 1024)]))
	if !utf8.Valid(content) && (strings.Contains(head, "CHARSET:1252") || strings.Contains(head, "ISO-8859-1") || strings.Contains(head, "WINDOWS-1252")) {
		decoded, err := charmap.Windows1252.NewDecoder().Bytes(content)
		return string(decoded), err
	}
	return decodeTableText(content)
}

// parseBankAmount reads an amount of a format without thousands separators,
// where a comma is the decimal point.
func parseBankAmount(text string) (int, bool) {
	text = strings.TrimSpace(text)
	if strings.Count(text, ",") == 1 && !strings.Contains(text, ".") {
		text = strings.TrimSuffix(strings.Replace(text, ",", ".", 1), ".")
	}
	amount, _, ok := parseTableAmount(text)
	return amount, ok
}

// OFX

var (
	// OFX 1 leaves the end tags of values out; OFX 2 is XML.
	ofxTagRe        = regexp.MustCompile(`<(/?)([A-Za-z0-9.]+)>([^<\r\n]*)`)
	ofxInvestmentRe = regexp.MustCompile(`(?i)^(?:BUY|SELL|REINVEST|INCOME|INVEXPENSE|RETOFCAP|SPLIT|JRNLSEC|TRANSFER)`)
)

func readOFX(text string) bankFileReading {
	var reading bankFileReading
	var statement *bankFileStatement
	var fields map[string]string
	bank, inBankAccount, investments := "", false, 0
	finish := func() {
		if fields == nil {
			return
		}
		date, hasDate := ofxDate(valueOr(fields["DTPOSTED"], fields["DTUSER"]))
		amount, hasAmount := parseBankAmount(fields["TRNAMT"])
		payee, memo := fields["NAME"], fields["MEMO"]
		if !hasDate || !hasAmount {
			reading.leaveOut("有一笔交易的日期或金额读不出，没有导入：%s", shortTableText(strings.Join([]string{fields["DTPOSTED"], fields["TRNAMT"], payee, memo}, " ")))
		} else {
			// CURRENCY says the amount is in another currency than the
			// account; ORIGCURRENCY only what it was converted from.
			statement.Rows = append(statement.Rows, bankFileRow{Date: date, Amount: amount, Currency: fields["CURRENCY"],
				Payee: payee, Description: valueOr(memo, payee), Reference: fields["FITID"]})
		}
		fields = nil
	}
	inCurrency := false
	for _, match := range ofxTagRe.FindAllStringSubmatch(text, -1) {
		tag, value := strings.ToUpper(match[2]), strings.TrimSpace(html.UnescapeString(match[3]))
		if match[1] != "" {
			switch tag {
			case "STMTTRN":
				finish()
			case "CURRENCY":
				inCurrency = false
			case "BANKACCTFROM", "CCACCTFROM", "INVACCTFROM":
				inBankAccount = false
			}
			continue
		}
		switch tag {
		case "ORG":
			bank = value
			continue
		case "STMTRS", "CCSTMTRS", "INVSTMTRS":
			reading.Statements = append(reading.Statements, bankFileStatement{Bank: bank, CreditCard: tag == "CCSTMTRS"})
			statement = &reading.Statements[len(reading.Statements)-1]
			continue
		}
		if statement == nil {
			continue
		}
		switch tag {
		case "CURDEF":
			statement.Currency = value
		case "BANKACCTFROM", "CCACCTFROM", "INVACCTFROM":
			inBankAccount = true
		case "ACCTID":
			if inBankAccount && fields == nil {
				statement.Account = value
			}
		case "STMTTRN":
			finish()
			fields = map[string]string{}
		case "CURRENCY":
			inCurrency = fields != nil
		case "CURSYM":
			if inCurrency {
				fields["CURRENCY"] = value
			}
		default:
			if fields != nil && value != "" && fields[tag] == "" {
				fields[tag] = value
			} else if fields == nil && value == "" && ofxInvestmentRe.MatchString(tag) {
				investments++
			}
		}
	}
	if statement != nil {
		finish()
	}
	if investments > 0 {
		reading.leaveOut("文件里还有证券买卖或分红记录，目前只导入现金收支，这部分没有导入")
	}
	return reading
}

func ofxDate(text string) (string, bool) {
	if len(text) < 8 {
		return "", false
	}
	return parseTableDate(text[:8], "")
}

// QIF

func readQIF(text string) bankFileReading {
	type record struct {
		fields map[byte]string
		line   int
	}
	var reading bankFileReading
	var dates [][]string
	records := map[int][]record{}
	section, account, skipped := "", "", 0
	fields := map[byte]string{}
	for number, line := range strings.Split(strings.ReplaceAll(text, "\r", "\n"), "\n") {
		line = strings.TrimSpace(strings.TrimPrefix(line, "\ufeff"))
		if line == "" {
			continue
		}
		if line[0] == '!' {
			section = strings.ToLower(strings.TrimSpace(line))
			fields = map[byte]string{}
			switch kind := strings.TrimPrefix(section, "!type:"); kind {
			case "bank", "cash", "ccard", "oth a", "oth l":
				reading.Statements = append(reading.Statements, bankFileStatement{Bank: account, CreditCard: kind == "ccard"})
				section = "transactions"
			}
			continue
		}
		if line[0] != '^' {
			// The first of a split's lines are the whole transaction's.
			if fields[line[0]] == "" {
				fields[line[0]] = strings.TrimSpace(line[1:])
			}
			continue
		}
		switch section {
		case "!account":
			account = fields['N']
		case "transactions":
			index := len(reading.Statements) - 1
			records[index] = append(records[index], record{fields: fields, line: number + 1})
			dates = append(dates, []string{qifDate(fields['D'])})
		case "!type:invst":
			skipped++
		}
		fields = map[byte]string{}
	}
	first := 0
	order := guessDateOrder(bankTable{Rows: dates}, &first)
	for index := range reading.Statements {
		for _, record := range records[index] {
			date, hasDate := parseTableDate(qifDate(record.fields['D']), order)
			amount, _, hasAmount := parseTableAmount(valueOr(record.fields['T'], record.fields['U']))
			payee, memo := record.fields['P'], record.fields['M']
			if !hasDate || !hasAmount {
				reading.leaveOut("第 %d 行结束的交易，日期或金额读不出，没有导入：%s", record.line, shortTableText(strings.Join([]string{record.fields['D'], record.fields['T'], payee, memo}, " ")))
				continue
			}
			row := bankFileRow{Date: date, Amount: amount, Payee: payee, Description: valueOr(memo, payee), Reference: record.fields['N']}
			if other := record.fields['L']; strings.HasPrefix(other, "[") && strings.Contains(other, "]") {
				row.TransferTo = other[1:strings.Index(other, "]")]
			}
			reading.Statements[index].Rows = append(reading.Statements[index].Rows, row)
		}
	}
	if skipped > 0 {
		reading.leaveOut("文件里还有 %d 条证券投资记录，目前只导入现金收支，这部分没有导入", skipped)
	}
	return reading
}

// qifDate turns Quicken's 6/ 1'26 into 6/1/26.
func qifDate(text string) string {
	return strings.NewReplacer("'", "/", " ", "").Replace(text)
}

// CAMT.053 and CAMT.052

type camtDocument struct {
	Statements []camtStatement `xml:"BkToCstmrStmt>Stmt"`
	Reports    []camtStatement `xml:"BkToCstmrAcctRpt>Rpt"`
}

type camtStatement struct {
	Account struct {
		IBAN     string `xml:"Id>IBAN"`
		Other    string `xml:"Id>Othr>Id"`
		Currency string `xml:"Ccy"`
		Bank     string `xml:"Svcr>FinInstnId>Nm"`
	} `xml:"Acct"`
	Balances []struct {
		Code      string     `xml:"Tp>CdOrPrtry>Cd"`
		Amount    camtAmount `xml:"Amt"`
		Direction string     `xml:"CdtDbtInd"`
	} `xml:"Bal"`
	Entries []camtEntry `xml:"Ntry"`
}

type camtAmount struct {
	Value    string `xml:",chardata"`
	Currency string `xml:"Ccy,attr"`
}

type camtEntry struct {
	Amount    camtAmount `xml:"Amt"`
	Direction string     `xml:"CdtDbtInd"`
	// Status is text up to version 7 and has a Cd since version 8.
	Status struct {
		Text string `xml:",chardata"`
		Code string `xml:"Cd"`
	} `xml:"Sts"`
	Booked struct {
		Day  string `xml:"Dt"`
		Time string `xml:"DtTm"`
	} `xml:"BookgDt"`
	Valued struct {
		Day  string `xml:"Dt"`
		Time string `xml:"DtTm"`
	} `xml:"ValDt"`
	Reference string `xml:"AcctSvcrRef"`
	Info      string `xml:"AddtlNtryInf"`
	Details   []struct {
		Debtor       camtParty `xml:"RltdPties>Dbtr"`
		Creditor     camtParty `xml:"RltdPties>Cdtr"`
		Unstructured []string  `xml:"RmtInf>Ustrd"`
		Info         string    `xml:"AddtlTxInf"`
	} `xml:"NtryDtls>TxDtls"`
}

type camtParty struct {
	Name string `xml:"Nm"`
	// Party holds the name since version 8.
	Party string `xml:"Pty>Nm"`
}

func readCAMT(content []byte) (bankFileReading, error) {
	var reading bankFileReading
	var document camtDocument
	decoder := xml.NewDecoder(strings.NewReader(string(content)))
	decoder.CharsetReader = func(label string, input io.Reader) (io.Reader, error) { return charset.NewReaderLabel(label, input) }
	if err := decoder.Decode(&document); err != nil {
		return reading, fmt.Errorf("无法读取这份 XML 账单：%w", err)
	}
	for _, source := range append(document.Statements, document.Reports...) {
		statement := bankFileStatement{Bank: source.Account.Bank, Account: valueOr(source.Account.IBAN, source.Account.Other), Currency: source.Account.Currency}
		pending := false
		for _, entry := range source.Entries {
			date, hasDate := "", false
			for _, day := range []string{entry.Booked.Day, entry.Booked.Time, entry.Valued.Day, entry.Valued.Time} {
				if len(day) >= 10 && !hasDate {
					date, hasDate = parseTableDate(day[:10], "")
				}
			}
			amount, ok := signedBankAmount(entry.Amount.Value, entry.Direction)
			row := bankFileRow{Date: date, Amount: amount, Currency: entry.Amount.Currency, Reference: strings.TrimSpace(entry.Reference)}
			if len(entry.Details) == 1 {
				detail := entry.Details[0]
				other := detail.Creditor
				if amount > 0 {
					other = detail.Debtor
				}
				row.Payee = strings.TrimSpace(valueOr(other.Name, other.Party))
				row.Description = strings.Join(strings.Fields(valueOr(strings.Join(detail.Unstructured, " "), detail.Info)), " ")
			} else if len(entry.Details) > 1 {
				row.Description = fmt.Sprintf("批量入账 %d 笔", len(entry.Details))
			}
			row.Description = valueOr(row.Description, strings.Join(strings.Fields(entry.Info), " "))
			if status := strings.TrimSpace(valueOr(entry.Status.Code, strings.TrimSpace(entry.Status.Text))); status == "PDNG" || status == "INFO" {
				pending = true
				reading.leaveOut("还没有入账，没有导入：%s %s %s", date, entry.Amount.Value, shortTableText(valueOr(row.Payee, row.Description)))
				continue
			}
			if !hasDate || !ok {
				reading.leaveOut("有一笔交易的日期或金额读不出，没有导入：%s", shortTableText(strings.Join([]string{entry.Booked.Day, entry.Amount.Value, row.Payee, row.Description}, " ")))
				continue
			}
			statement.Rows = append(statement.Rows, row)
		}
		for _, balance := range source.Balances {
			if amount, ok := signedBankAmount(balance.Amount.Value, balance.Direction); ok && !pending {
				switch balance.Code {
				case "OPBD", "PRCD":
					statement.Opening = &amount
				case "CLBD":
					statement.Closing = &amount
				}
			}
		}
		reading.Statements = append(reading.Statements, statement)
	}
	return reading, nil
}

func signedBankAmount(value, direction string) (int, bool) {
	amount, ok := parseBankAmount(value)
	switch direction {
	case "CRDT", "C", "RD":
		return amount, ok
	case "DBIT", "D", "RC":
		return -amount, ok
	}
	return 0, false
}

// MT940

var (
	mt940FieldRe = regexp.MustCompile(`^:(\d{2}[A-Z]?):(.*)$`)
	// The date, the entry day, the direction, the currency's third letter,
	// the amount, the type and the reference.
	mt940LineRe    = regexp.MustCompile(`^(\d{6})(\d{4})?(RC|RD|C|D)([A-Z])?(\d+,\d*)([A-Z][A-Z0-9]{3})?([^/]*)(?://(.*))?$`)
	mt940BalanceRe = regexp.MustCompile(`^([CD])\d{6}([A-Z]{3})(\d+,\d*)`)
	mt940SubRe     = regexp.MustCompile(`\?(\d{2})`)
	mt940NameRe    = regexp.MustCompile(`/NAME/([^/]*)`)
	mt940RemitRe   = regexp.MustCompile(`/REMI/(?:USTD//)?(.*?)(?:/[A-Z]{3,4}/|$)`)
)

func readMT940(text string) bankFileReading {
	var reading bankFileReading
	var statement *bankFileStatement
	type field struct{ tag, value string }
	var fields []field
	for _, line := range strings.Split(strings.ReplaceAll(text, "\r", ""), "\n") {
		line = strings.TrimRight(line, " ")
		if match := mt940FieldRe.FindStringSubmatch(line); match != nil {
			fields = append(fields, field{match[1], match[2]})
		} else if len(fields) > 0 && line != "" && !strings.HasPrefix(line, "-") && !strings.HasPrefix(line, "{") {
			fields[len(fields)-1].value += "\n" + line
		}
	}
	// :86: belongs to the transaction right before it.
	described := false
	for _, field := range fields {
		switch field.tag {
		case "20":
			reading.Statements = append(reading.Statements, bankFileStatement{})
			statement = &reading.Statements[len(reading.Statements)-1]
			described = false
			continue
		case "61", "86", "25", "60F", "60M", "62F", "62M":
		default:
			described = false
			continue
		}
		if statement == nil {
			reading.Statements = append(reading.Statements, bankFileStatement{})
			statement = &reading.Statements[0]
		}
		first, extra, _ := strings.Cut(field.value, "\n")
		switch field.tag {
		case "25":
			statement.Account = strings.TrimRight(first, "ABCDEFGHIJKLMNOPQRSTUVWXYZ ")
		case "60F", "60M", "62F", "62M":
			described = false
			match := mt940BalanceRe.FindStringSubmatch(first)
			if match == nil {
				continue
			}
			statement.Currency = match[2]
			if amount, ok := signedBankAmount(match[3], match[1]); ok && field.tag[:2] == "60" {
				statement.Opening = &amount
			} else if ok {
				statement.Closing = &amount
			}
		case "61":
			described = false
			match := mt940LineRe.FindStringSubmatch(first)
			if match == nil {
				reading.leaveOut("有一笔交易读不出，没有导入：%s", shortTableText(first))
				continue
			}
			date, hasDate := parseTableDate("20"+match[1], "")
			amount, ok := signedBankAmount(match[5], match[3])
			if !hasDate || !ok {
				reading.leaveOut("有一笔交易的日期或金额读不出，没有导入：%s", shortTableText(first))
				continue
			}
			statement.Rows = append(statement.Rows, bankFileRow{Date: mt940EntryDate(date, match[2]), Amount: amount,
				Description: strings.Join(strings.Fields(extra), " "), Reference: strings.TrimSpace(match[8])})
			described = true
		case "86":
			if described {
				row := &statement.Rows[len(statement.Rows)-1]
				payee, description := mt940Info(field.value)
				row.Payee, row.Description = payee, valueOr(description, row.Description)
				described = false
			}
		}
	}
	return reading
}

// mt940EntryDate is the day the bank booked the value-dated transaction,
// which carries no year.
func mt940EntryDate(value, entry string) string {
	if entry == "" {
		return value
	}
	year, _ := strconv.Atoi(value[:4])
	switch {
	case value[5:7] == "12" && entry[:2] == "01":
		year++
	case value[5:7] == "01" && entry[:2] == "12":
		year--
	}
	if date, ok := validTableDate(strconv.Itoa(year), entry[:2], entry[2:]); ok {
		return date
	}
	return value
}

// mt940Info reads the two common ways to structure :86:, and plain text.
func mt940Info(text string) (payee, description string) {
	joined := strings.ReplaceAll(text, "\n", "")
	if marks := mt940SubRe.FindAllStringSubmatchIndex(joined, -1); len(marks) > 1 {
		var names, purposes []string
		kind := ""
		for index, mark := range marks {
			end := len(joined)
			if index+1 < len(marks) {
				end = marks[index+1][0]
			}
			value := joined[mark[1]:end]
			switch code := joined[mark[2]:mark[3]]; {
			case code == "00":
				kind = value
			case code == "32" || code == "33":
				names = append(names, value)
			case code >= "20" && code <= "29" || code >= "60" && code <= "63":
				purposes = append(purposes, value)
			}
		}
		return strings.TrimSpace(strings.Join(names, "")), strings.TrimSpace(valueOr(strings.Join(purposes, ""), kind))
	}
	if match := mt940NameRe.FindStringSubmatch(joined); match != nil {
		payee = strings.TrimSpace(match[1])
	}
	if match := mt940RemitRe.FindStringSubmatch(joined); match != nil {
		return payee, strings.TrimSpace(match[1])
	}
	if payee != "" {
		return payee, ""
	}
	return "", strings.Join(strings.Fields(strings.ReplaceAll(text, "\n", " ")), " ")
}

// prepareBankFileInput turns the file's statements into rows.
func (s *Server) prepareBankFileInput(input importFileInput) (preparedImportInput, error) {
	content, err := os.ReadFile(input.InputFile)
	if err != nil {
		return preparedImportInput{}, err
	}
	reading, err := readBankFile(content)
	if err != nil {
		return preparedImportInput{}, err
	}
	statement, warnings := reading.statement(input.OriginalFilename)
	const listed = 20
	if len(reading.Warnings) > listed {
		reading.Warnings = append(reading.Warnings[:listed:listed], fmt.Sprintf("另外还有 %d 条没有导入。", len(reading.Warnings)-listed))
	}
	return s.writeParsedStatement(input.ImportID, statement, reading.Unread, append(reading.Warnings, warnings...))
}

func (reading bankFileReading) statement(filename string) (importStatement, []string) {
	var statement importStatement
	checked, matched := 0, 0
	seen := map[string]int{}
	for _, source := range reading.Statements {
		name := valueOr(source.Bank, guessTableName(bankTable{}, filepath.Base(filename)))
		if source.CreditCard && !strings.Contains(name, "信用卡") {
			name += " 信用卡"
		}
		tail := digitsOnly(source.Account)
		if len(tail) > 4 {
			tail = tail[len(tail)-4:]
		}
		instrument, sum := cardInstrument(name, tail), 0
		for _, item := range source.Rows {
			row := statementRow{Line: len(statement.Rows) + 1, Date: item.Date, Amount: item.Amount,
				Currency:     normalizeTableCurrency(valueOr(item.Currency, source.Currency)),
				Counterparty: valueOr(item.Payee, valueOr(item.Description, name)), Description: valueOr(item.Description, valueOr(item.Payee, name)),
				Instrument: instrument}
			row.classify(source.CreditCard, row.Counterparty+" "+row.Description)
			if item.TransferTo != "" {
				row.Kind, row.CounterInstrument = statementRowTransfer, item.TransferTo
			}
			row.Metadata = []bookedMetadata{{Key: "source", Value: name}, {Key: "method", Value: instrument}}
			if item.Reference != "" {
				// Banks number per account, and some start over: the reference
				// alone would drop new transactions as already imported.
				id := strings.Join([]string{tail, item.Date, fromCents(item.Amount), item.Reference}, "-")
				if seen[id]++; seen[id] > 1 {
					id = fmt.Sprintf("%s-%d", id, seen[id])
				}
				row.Metadata = append(row.Metadata, bookedMetadata{Key: "orderId", Value: id})
			}
			statement.Rows = append(statement.Rows, row)
			sum += item.Amount
		}
		if source.Opening != nil && source.Closing != nil {
			checked++
			if *source.Opening+sum == *source.Closing {
				matched++
			}
		}
	}
	switch {
	case checked == 0:
		return statement, nil
	case matched == checked:
		return statement, []string{"余额核对通过：期初余额加上所有交易等于期末余额。"}
	default:
		return statement, []string{fmt.Sprintf("余额核对：%d 段里有 %d 段的期初余额加上交易不等于期末余额，账单可能缺了几笔，请留意。", checked, checked-matched)}
	}
}
