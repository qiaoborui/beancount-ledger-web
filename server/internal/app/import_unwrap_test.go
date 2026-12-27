package app

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// lockedPDFFixture is a two-line bill that opens with "demo-pass".
const lockedPDFFixture = `
JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovVHlwZSAvQ2F0YWxvZwovUGFnZXMgMiAwIFIKPj4KZW5kb2JqCjIgMCBvYmoKPDwKL1R5cGUgL1BhZ2VzCi9L
aWRzIFsgMyAwIFIgXQovQ291bnQgMQo+PgplbmRvYmoKMyAwIG9iago8PAovVHlwZSAvUGFnZQovUGFyZW50IDIgMCBSCi9NZWRpYUJveCBbIDAgMCA1OTUg
ODQyIF0KL0NvbnRlbnRzIDQgMCBSCi9SZXNvdXJjZXMgPDwKL0ZvbnQgPDwKL0YxIDUgMCBSCj4+Cj4+Cj4+CmVuZG9iago0IDAgb2JqCjw8Ci9MZW5ndGgg
MTc2Cj4+CnN0cmVhbQoSUq8c1ccgMfMt6VJUJZXmy+yeIgHJnxTuGJXOqgw4Eldl5Xw4uBtrMvxpYYnShhzHYCbrJtiGzI6dvXoG33xrIBU4UXuaA0XqBpeJ
ck2BA5on2rkjdIx2m6htyZ/inz2bcbEnX+45PlboJvBcjlJFPdhbdzWh00ZJ0l6KllLpfkyS6mbnTN8vrGZhVNLBT61pAm4xPw9NniSkAIutg8t7QNVFzJj5
G7enA1xb47SRNgplbmRzdHJlYW0KZW5kb2JqCjUgMCBvYmoKPDwKL1R5cGUgL0ZvbnQKL1N1YnR5cGUgL1R5cGUxCi9CYXNlRm9udCAvSGVsdmV0aWNhCj4+
CmVuZG9iago2IDAgb2JqCjw8Ci9WIDIKL1IgMwovTGVuZ3RoIDEyOAovUCA0Mjk0OTY3MjkyCi9GaWx0ZXIgL1N0YW5kYXJkCi9PIDxkN2IzNjlkZWEyYjdh
YzkyNTAzYzhmODFkN2QxNzFjOWY0YmJlMTRhY2U0ZWUyMDBkNDcwYzk5YTljYTZmNTM1PgovVSA8NzA5YjM3ZGFlYmU4NjU1MmNkMjk0N2M2Yzc5ZWUzYjYy
OGJmNGU1ZTRlNzU4YTQxNjQwMDRlNTZmZmZhMDEwOD4KPj4KZW5kb2JqCnhyZWYKMCA3CjAwMDAwMDAwMDAgNjU1MzUgZiAKMDAwMDAwMDAxNSAwMDAwMCBu
IAowMDAwMDAwMDY0IDAwMDAwIG4gCjAwMDAwMDAxMjMgMDAwMDAgbiAKMDAwMDAwMDI1MSAwMDAwMCBuIAowMDAwMDAwNDc4IDAwMDAwIG4gCjAwMDAwMDA1
NDggMDAwMDAgbiAKdHJhaWxlcgo8PAovU2l6ZSA3Ci9Sb290IDEgMCBSCi9JRCBbIDwzODMwMzE2NTM5MzQ2NTMwNjM2NTMxNjYzMDM1MzQzMjM2MzEzMTM4
NjIzNzM0MzkzODM2MzI2NDY2Mzg2MjY0PiA8MzgzMDMxNjUzOTM0NjUzMDYzNjUzMTY2MzAzNTM0MzIzNjMxMzEzODYyMzczNDM5MzgzNjMyNjQ2NjM4NjI2
ND4gXQovRW5jcnlwdCA2IDAgUgo+PgpzdGFydHhyZWYKNzYzCiUlRU9GCg==
`

func readTestTable(t *testing.T, name, content string) (tableReading, tableColumns, bool) {
	t.Helper()
	table, columns, known, err := (&Server{cfg: Config{LedgerRoot: t.TempDir()}}).resolveTableColumns([]byte(content), name, nil)
	if err != nil {
		t.Fatal(err)
	}
	return readBankTable(table, columns), columns, known
}

func tableRowsText(reading tableReading) string {
	var out []string
	for _, row := range reading.Statement.Rows {
		out = append(out, fmt.Sprintf("%s|%s|%s|%s|%s|%s", row.Date, fromCents(row.Amount), row.Currency, fromCents(row.Fee), row.Kind, row.Counterparty))
	}
	return strings.Join(out, "\n")
}

func wrappedCell(text string) string {
	return "<td><table><tr><td></td><td><div>" + text + "</div></td></tr></table></td>"
}

func emailRow(cells ...string) string {
	var row strings.Builder
	for _, cell := range cells {
		row.WriteString(wrappedCell(cell))
	}
	return "<table><tr>" + row.String() + "</tr></table>"
}

// Bank mail wraps the whole page and every cell in tables of their own, and
// leaves the year out of the dates.
func TestEmailBillIsReadAsATable(t *testing.T) {
	page := "<html><body><table><tr><td><p>示例银行信用卡电子账单</p><p>账单日 2027年01月05日</p>" +
		"<table><tr><td>本期应还</td><td>93.50</td></tr></table>" +
		emailRow("交易日", "记账日", "交易摘要", "人民币金额", "卡号末四位") +
		emailRow("1230", "1231", "示例 咖啡", "13.50", "1234") +
		emailRow("0102", "0103", "示例书店", "100.00", "1234") +
		emailRow("0103", "0103", "示例书店 退款", "-20.00", "1234") +
		"</td></tr></table></body></html>"
	mail := "From: bill@example.com\r\nSubject: bill\r\nMIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=out\r\n\r\n" +
		"--out\r\nContent-Type: multipart/alternative; boundary=in\r\n\r\n--in\r\nContent-Type: text/plain\r\n\r\nsee html\r\n" +
		"--in\r\nContent-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" + base64.StdEncoding.EncodeToString([]byte(page)) + "\r\n--in--\r\n--out--\r\n"
	want := "2026-12-30|-13.50||0.00|expense|示例 咖啡\n2027-01-02|-100.00||0.00|expense|示例书店\n2027-01-03|20.00||0.00|refund|示例书店 退款"
	for name, content := range map[string]string{"bill.eml": mail, "bill.html": page, "bill.xls": page} {
		reading, columns, known := readTestTable(t, name, content)
		if got := tableRowsText(reading); got != want || known || !columns.CreditCard {
			t.Errorf("%s: %+v\n%s\nunread %v", name, columns, got, reading.Unread)
		}
		if reading.Statement.Rows[0].Instrument != cardInstrument(columns.Name, "1234") || columns.Name != "示例银行信用卡" {
			t.Errorf("%s: instrument = %q", name, reading.Statement.Rows[0].Instrument)
		}
	}
}

func attachmentMail(name string, content []byte) string {
	return "From: bill@example.com\r\nMIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\nContent-Type: text/html\r\n\r\n<p>Your statement is attached.</p>\r\n" +
		"--b\r\nContent-Type: application/octet-stream\r\nContent-Disposition: attachment; filename=\"" + name + "\"\r\nContent-Transfer-Encoding: base64\r\n\r\n" +
		base64.StdEncoding.EncodeToString(content) + "\r\n--b--\r\n"
}

func TestBillIsTakenOutOfItsWrapping(t *testing.T) {
	locked, err := base64.StdEncoding.DecodeString(strings.ReplaceAll(strings.TrimSpace(lockedPDFFixture), "\n", ""))
	if err != nil {
		t.Fatal(err)
	}
	server := &Server{cfg: Config{LedgerRoot: t.TempDir()}}
	var archive bytes.Buffer
	writer := zip.NewWriter(&archive)
	file, _ := writer.Create("may.pdf")
	_, _ = file.Write(locked)
	_ = writer.Close()
	for name, content := range map[string][]byte{"may.pdf": locked, "mail.eml": []byte(attachmentMail("may.pdf", locked)), "zipped.eml": []byte(attachmentMail("may.zip", archive.Bytes()))} {
		input := importUpload{Filename: name, Content: content}
		if _, err := server.unwrapBill(context.Background(), input, ""); !errors.Is(err, errPDFNeedsPassword) {
			t.Errorf("%s without password: %v", name, err)
		}
		if _, err := server.unwrapBill(context.Background(), input, "wrong"); !errors.Is(err, errPDFWrongPassword) {
			t.Errorf("%s with a wrong password: %v", name, err)
		}
		bill, err := server.unwrapBill(context.Background(), input, "demo-pass")
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		text, err := extractPDFPlainTextFromBytes(bill.Content)
		if err != nil || bill.Filename != "may.pdf" || len(readPDFStatement(text, bill.Filename).Statement.Rows) != 2 {
			t.Errorf("%s: %q %v\n%s", name, bill.Filename, err, text)
		}
	}
	open := pdfFixture("Demo Bank Statement")
	if bill, err := server.unwrapBill(context.Background(), importUpload{Filename: "a.pdf", Content: open}, "unused"); err != nil || !bytes.Equal(bill.Content, open) {
		t.Errorf("open PDF: %v", err)
	}
}

// The columns of a table attached to an email are confirmed like any other's,
// and the ledger keeps the email.
func TestAttachedTableIsConfirmedAndTheEmailKept(t *testing.T) {
	input := importLedger(t)
	mail := attachmentMail("demo.csv", []byte("Posted,Text,Amount,Balance\n2026-05-01,Coffee,-5.00,95.00\n2026-05-02,Pay,5.00,100.00\n"))
	var choice tableChoice
	if err := json.Unmarshal(localTestDispatch(t, tableRequest(t, input, "/api/ledger/imports/columns", "mail.eml", mail, nil)), &choice); err != nil {
		t.Fatal(err)
	}
	preview := decodeImportPreview(t, localTestDispatch(t, tableRequest(t, input, "/api/ledger/imports/preview", "mail.eml", mail, choice.Columns)))
	if preview.Provider != tableProviderID || len(preview.Entries) != 2 {
		t.Fatalf("preview = %+v", preview)
	}
	for index := range preview.Entries {
		chooseAccounts(&preview.Entries[index], "Expenses:Food", "Assets:Bank:Other")
	}
	commitImported(t, &input, preview)
	kept := false
	_ = filepath.WalkDir(input.WorkspaceRoot, func(path string, _ os.DirEntry, _ error) error {
		if filepath.Ext(path) == ".eml" {
			raw, _ := os.ReadFile(path)
			kept = string(raw) == mail
		}
		return nil
	})
	if !kept {
		t.Fatal("the email is not in the ledger")
	}
}

func TestStatusAndFeeColumns(t *testing.T) {
	for _, tc := range []struct {
		name, bill, rows string
		unread           int
		unclear, known   bool
	}{
		{"Revolut", "Type,Product,Started Date,Completed Date,Description,Amount,Fee,Currency,State,Balance\n" +
			"CARD_PAYMENT,Current,2026-05-01 10:00:00,2026-05-02 10:00:00,Coffee,-5.00,0.00,EUR,COMPLETED,95.00\n" +
			"EXCHANGE,Current,2026-05-03 10:00:00,2026-05-03 10:00:00,Abroad,-10.00,1.00,EUR,COMPLETED,84.00\n" +
			"CARD_PAYMENT,Current,2026-05-04 10:00:00,,Hotel,-50.00,0.00,EUR,REVERTED,\n",
			"2026-05-01|-5.00|EUR|0.00|expense|Coffee\n2026-05-03|-10.00|EUR|1.00|expense|Abroad", 1, false, true},
		{"Capital One", "Transaction Date,Posted Date,Card No.,Description,Category,Debit,Credit\n2026-05-01,2026-05-02,1234,COFFEE,Dining,5.00,\n2026-05-03,2026-05-03,1234,PAYMENT RECEIVED,Payment/Credit,,5.00\n",
			"2026-05-01|-5.00|USD|0.00|expense|COFFEE\n2026-05-03|5.00|USD|0.00|transfer|PAYMENT RECEIVED", 0, false, true},
		{"Wise", "\"TransferWise ID\",Date,Amount,Currency,Description,\"Payment Reference\",\"Running Balance\",\"Exchange From\",\"Exchange To\",\"Exchange Rate\",\"Payer Name\",\"Payee Name\",\"Payee Account Number\",Merchant,\"Card Last Four Digits\",\"Card Holder Full Name\",Attachment,Note,\"Total fees\"\n" +
			"CARD-1,04-05-2026,-10.00,EUR,Card transaction,,90.00,,,,,,,Bakery,1234,,,,0.40\n",
			"2026-05-04|-10.00|EUR|0.00|expense|Bakery", 0, false, true},
		{"PayPal asks once", "Date,Time,TimeZone,Name,Type,Status,Currency,Gross,Fee,Net,Balance\n05/13/2026,10:00:00,PST,Buyer,Payment,Completed,USD,100.00,-3.00,97.00,97.00\n05/14/2026,10:00:00,PST,Shop,Payment,Pending,USD,-9.00,0.00,-9.00,97.00\n",
			"2026-05-13|100.00|USD|3.00|income|Buyer", 1, false, false},
		{"fee in the amount", "日期,摘要,金额,手续费,余额\n2026-05-01,取现,-10.00,1.00,90.00\n2026-05-02,转账,-20.00,2.00,70.00\n2026-05-03,转账,-20.00,2.00,50.00\n",
			"2026-05-01|-10.00||0.00|expense|取现\n2026-05-02|-20.00||0.00|expense|转账\n2026-05-03|-20.00||0.00|expense|转账", 0, false, false},
		{"fee nobody can place", "日期,摘要,金额,手续费\n2026-05-01,取现,-10.00,1.00\n", "2026-05-01|-10.00||0.00|expense|取现", 0, true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			reading, columns, known := readTestTable(t, "export.csv", tc.bill)
			if got := tableRowsText(reading); got != tc.rows {
				t.Errorf("rows =\n%s\nwant\n%s\n%+v", got, tc.rows, columns)
			}
			if len(reading.Unread) != tc.unread || reading.FeeUnclear != tc.unclear || known != tc.known {
				t.Errorf("unread %v, unclear %v, known %v", reading.Unread, reading.FeeUnclear, known)
			}
			if check := reading.Balance; check.Matched != check.Checked {
				t.Errorf("balance = %+v", check)
			}
		})
	}
}

// A note next to the bill is not the bill, and a second bill is not dropped
// without a word.
func TestArchiveNamesWhatItLeavesOut(t *testing.T) {
	var archive bytes.Buffer
	writer := zip.NewWriter(&archive)
	for _, name := range []string{"readme.txt", "may.ofx", "june.ofx"} {
		file, _ := writer.Create(name)
		_, _ = file.Write([]byte(strings.NewReplacer("EUR", "CNY", "CHF", "CNY").Replace(ofxXMLFixture)))
	}
	_ = writer.Close()
	preview := decodeImportPreview(t, localTestDispatch(t, tableRequest(t, importLedger(t), "/api/ledger/imports/preview", "bills.zip", archive.String(), nil)))
	if preview.Provider != bankFileProviderID || !strings.Contains(strings.Join(preview.Warnings, "\n"), "还有 1 份账单没有导入，这次只读了 may.ofx") {
		t.Fatalf("preview = %+v", preview)
	}
}
