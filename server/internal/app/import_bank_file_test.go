package app

import (
	"fmt"
	"slices"
	"strings"
	"testing"

	"golang.org/x/text/encoding/charmap"
)

const (
	ofxSGMLFixture = `OFXHEADER:100
DATA:OFXSGML
VERSION:102
ENCODING:USASCII
CHARSET:1252

<OFX><SIGNONMSGSRSV1><SONRS><FI><ORG>Demo Bank<FID>1</FI></SONRS></SIGNONMSGSRSV1>
<BANKMSGSRSV1><STMTTRNRS><STMTRS><CURDEF>USD
<BANKACCTFROM><BANKID>000<ACCTID>00001234<ACCTTYPE>CHECKING</BANKACCTFROM>
<BANKTRANLIST><DTSTART>20260501<DTEND>20260531
<STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20260502120000[-5:EST]<TRNAMT>-4.50<FITID>A1<NAME>CAF` + "\u00c9" + ` &amp; BAR<MEMO>Card purchase</STMTTRN>
<STMTTRN><TRNTYPE>XFER<DTPOSTED>20260503<TRNAMT>1000,00<FITID>A2<NAME>PAYROLL</STMTTRN>
<STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20260503<TRNAMT>oops<FITID>A3<NAME>BROKEN</STMTTRN>
</BANKTRANLIST><LEDGERBAL><BALAMT>995.50<DTASOF>20260531</LEDGERBAL></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>`

	ofxXMLFixture = `<?xml version="1.0"?><?OFX OFXHEADER="200"?><OFX><CREDITCARDMSGSRSV1><CCSTMTTRNRS><CCSTMTRS><CURDEF>EUR</CURDEF>
<CCACCTFROM><ACCTID>XXXX9876</ACCTID></CCACCTFROM><BANKTRANLIST>
<STMTTRN><DTPOSTED>20260504</DTPOSTED><TRNAMT>-12.00</TRNAMT><FITID>B1</FITID><NAME>Book shop</NAME></STMTTRN>
<STMTTRN><DTPOSTED>20260505</DTPOSTED><TRNAMT>12.00</TRNAMT><FITID>B2</FITID><NAME>Refund book shop</NAME></STMTTRN>
<STMTTRN><DTPOSTED>20260506</DTPOSTED><TRNAMT>-9.00</TRNAMT><FITID>B3</FITID><NAME>Train</NAME><CURRENCY><CURRATE>1.1</CURRATE><CURSYM>CHF</CURSYM></CURRENCY></STMTTRN>
</BANKTRANLIST></CCSTMTRS></CCSTMTTRNRS></CREDITCARDMSGSRSV1></OFX>`

	qifFixture = "!Account\nNEveryday\nTBank\n^\n!Type:Bank\nD5/13'26\nT-1,004.50\nPCoffee Shop\nMBeans\nLFood\n^\nD5/ 2/26\nT-50.00\nPMove to savings\nL[Savings]\n^\n!Type:Invst\nD5/2/26\nNBuy\n^\n"

	camtFixture = `<?xml version="1.0" encoding="UTF-8"?>
<Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.08"><BkToCstmrStmt><Stmt>
<Acct><Id><IBAN>DE00000000000000005678</IBAN></Id><Ccy>EUR</Ccy><Svcr><FinInstnId><Nm>Beispielbank</Nm></FinInstnId></Svcr></Acct>
<Bal><Tp><CdOrPrtry><Cd>OPBD</Cd></CdOrPrtry></Tp><Amt Ccy="EUR">100.00</Amt><CdtDbtInd>CRDT</CdtDbtInd></Bal>
<Bal><Tp><CdOrPrtry><Cd>CLBD</Cd></CdOrPrtry></Tp><Amt Ccy="EUR">105.00</Amt><CdtDbtInd>CRDT</CdtDbtInd></Bal>
<Ntry><Amt Ccy="EUR">15.00</Amt><CdtDbtInd>DBIT</CdtDbtInd><Sts><Cd>BOOK</Cd></Sts><BookgDt><Dt>2026-05-02</Dt></BookgDt><AcctSvcrRef>R1</AcctSvcrRef>
<NtryDtls><TxDtls><RltdPties><Dbtr><Pty><Nm>Me</Nm></Pty></Dbtr><Cdtr><Pty><Nm>Stadtwerke</Nm></Pty></Cdtr></RltdPties><RmtInf><Ustrd>Strom Mai</Ustrd></RmtInf></TxDtls></NtryDtls></Ntry>
<Ntry><Amt Ccy="EUR">20.00</Amt><CdtDbtInd>CRDT</CdtDbtInd><Sts>BOOK</Sts><BookgDt><DtTm>2026-05-03T10:00:00</DtTm></BookgDt><AddtlNtryInf>Gutschrift</AddtlNtryInf></Ntry>
</Stmt></BkToCstmrStmt></Document>`

	mt940Fixture = ":20:STARTUMS\r\n:25:00000000/0000004321EUR\r\n:28C:1/1\r\n:60F:C260430EUR100,00\r\n" +
		":61:2605020502D15,00NMSCNONREF//REF1\r\n:86:177?00SEPA?20Strom?21 Mai?32Stadtwerke?33 Nord\r\n" +
		":61:2512310102RD20,NTRFNONREF\r\n:86:/NAME/Demo GmbH/REMI/Invoice 7/EREF/X\r\n" +
		":61:2605041,00\r\n:62F:C260531EUR105,00\r\n:86:closing text\r\n-\r\n"
)

func bankFileRows(t *testing.T, content []byte) (string, bankFileReading, importStatement, []string) {
	t.Helper()
	reading, err := readBankFile(content)
	if err != nil {
		t.Fatal(err)
	}
	statement, warnings := reading.statement("export.ofx")
	var out []string
	for _, row := range statement.Rows {
		out = append(out, fmt.Sprintf("%s|%s|%s|%s|%s|%s|%s", row.Date, fromCents(row.Amount), row.Currency, row.Kind, row.Counterparty, row.Description, row.Instrument))
	}
	return strings.Join(out, "\n"), reading, statement, warnings
}

func TestBankFileFormats(t *testing.T) {
	windows, err := charmap.Windows1252.NewEncoder().String(ofxSGMLFixture)
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name, ext, content, rows string
		unread                   int
		balanced                 bool
	}{
		{"OFX 1", ".qfx", windows, "2026-05-02|-4.50|USD|expense|CAF\u00c9 & BAR|Card purchase|" + cardInstrument("Demo Bank", "1234") + "\n" +
			"2026-05-03|1000.00|USD|income|PAYROLL|PAYROLL|" + cardInstrument("Demo Bank", "1234"), 1, false},
		{"OFX 2 card", ".ofx", ofxXMLFixture, "2026-05-04|-12.00|EUR|expense|Book shop|Book shop|" + cardInstrument("export 信用卡", "9876") + "\n" +
			"2026-05-05|12.00|EUR|refund|Refund book shop|Refund book shop|" + cardInstrument("export 信用卡", "9876") + "\n" +
			"2026-05-06|-9.00|CHF|expense|Train|Train|" + cardInstrument("export 信用卡", "9876"), 0, false},
		{"QIF", ".qif", qifFixture, "2026-05-13|-1004.50||expense|Coffee Shop|Beans|Everyday\n2026-05-02|-50.00||transfer|Move to savings|Move to savings|Everyday", 1, false},
		{"CAMT", ".xml", camtFixture, "2026-05-02|-15.00|EUR|expense|Stadtwerke|Strom Mai|" + cardInstrument("Beispielbank", "5678") + "\n" +
			"2026-05-03|20.00|EUR|income|Gutschrift|Gutschrift|" + cardInstrument("Beispielbank", "5678"), 0, true},
		{"MT940", ".sta", mt940Fixture, "2026-05-02|-15.00|EUR|expense|Stadtwerke Nord|Strom Mai|" + cardInstrument("export", "4321") + "\n" +
			"2026-01-02|20.00|EUR|income|Demo GmbH|Invoice 7|" + cardInstrument("export", "4321"), 1, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			detection, err := detectImportProvider("export"+tc.ext, []byte(tc.content), "")
			if err != nil || detection.Provider != bankFileProviderID {
				t.Fatalf("detection = %+v, %v", detection, err)
			}
			rows, reading, _, warnings := bankFileRows(t, []byte(tc.content))
			if rows != tc.rows {
				t.Errorf("rows =\n%s\nwant\n%s", rows, tc.rows)
			}
			if reading.Unread != tc.unread || len(reading.Warnings) != tc.unread {
				t.Errorf("unread = %d %v", reading.Unread, reading.Warnings)
			}
			if balanced := len(warnings) == 1 && strings.Contains(warnings[0], "核对通过"); balanced != tc.balanced {
				t.Errorf("warnings = %v", warnings)
			}
		})
	}
}

func TestBankFileRefusesOtherText(t *testing.T) {
	for name, content := range map[string]string{"a.xml": "<html><body>hello</body></html>", "a.txt": "Dear customer, :61: is a tag", "a.csv": qifFixture} {
		if detection, err := detectImportProvider(name, []byte(content), ""); err == nil {
			t.Errorf("%s: %+v", name, detection)
		}
	}
}

// A reversal carries the direction the money really moved, and what is not
// booked yet is left out by name.
func TestCAMTPendingAndMT940Reversal(t *testing.T) {
	pending := strings.Replace(camtFixture, "<Sts>BOOK</Sts>", "<Sts>PDNG</Sts>", 1)
	rows, reading, _, warnings := bankFileRows(t, []byte(pending))
	if strings.Count(rows, "\n") != 0 || reading.Unread != 1 || !strings.Contains(reading.Warnings[0], "还没有入账") || len(warnings) != 0 {
		t.Fatalf("rows = %s, %v %v", rows, reading.Warnings, warnings)
	}
	reversal, _, _, _ := bankFileRows(t, []byte(":20:X\n:25:4321\n:61:260502RC5,00NMSCNONREF\n:86:Storno\n"))
	if !strings.Contains(reversal, "|-5.00|") {
		t.Fatal(reversal)
	}
}

// Importing an overlapping export again skips what the ledger has, and keeps
// apart two transactions a bank gave one reference.
func TestBankFileIsImportedOnce(t *testing.T) {
	bill := strings.NewReplacer("<FITID>B2<", "<FITID>B1<", "EUR", "CNY", "CHF", "CNY").Replace(ofxXMLFixture)
	input := importLedger(t)
	preview := decodeImportPreview(t, localTestDispatch(t, tableRequest(t, input, "/api/ledger/imports/preview", "card.ofx", bill, nil)))
	if preview.Provider != bankFileProviderID || len(preview.Entries) != 3 {
		t.Fatalf("preview = %+v", preview)
	}
	var ids []string
	for index := range preview.Entries {
		ids = append(ids, preview.Entries[index].OrderID)
		chooseAccounts(&preview.Entries[index], "Expenses:Food", "Assets:Bank:Other")
	}
	slices.Sort(ids)
	if ids[0] == "" || len(slices.Compact(ids)) != 3 {
		t.Fatalf("order ids = %v", ids)
	}
	commitImported(t, &input, preview)
	next := strings.Replace(bill, "</BANKTRANLIST>", "<STMTTRN><DTPOSTED>20260601</DTPOSTED><TRNAMT>-3.00</TRNAMT><FITID>B1</FITID><NAME>Tea</NAME></STMTTRN></BANKTRANLIST>", 1)
	again := decodeImportPreview(t, localTestDispatch(t, tableRequest(t, input, "/api/ledger/imports/preview", "june.ofx", next, nil)))
	if len(again.Entries) != 1 || again.Entries[0].Date != "2026-06-01" {
		t.Fatalf("again = %+v", again.Entries)
	}
}
