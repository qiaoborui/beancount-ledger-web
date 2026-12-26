package app

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"testing"
)

func pdfRows(reading pdfReading) string {
	var got []string
	for _, row := range reading.Statement.Rows {
		mark := ""
		if row.Unverified {
			mark = "?"
		}
		got = append(got, fmt.Sprintf("%s %s%s|%s|%s", row.Date, fromCents(row.Amount)+row.Currency, mark, row.Kind, row.Description))
	}
	return strings.Join(got, "\n")
}

func TestPDFLines(t *testing.T) {
	cases := map[string]struct{ text, want, instrument string }{
		"savings with a balance": {"示例银行个人账户明细\n卡号：6222 0000 0000 1234\n2026-01-01 至 2026-03-31\n序号 日期 摘要 金额 余额\n" +
			"1 2026-01-02 10:11:12 咖啡店 12.00 988.00\n2 2026-01-03 某公司 工资 5,000.00 5,988.00\n3 2026-01-05 超市 88.50 5,899.50\n支出合计 100.50\n",
			"2026-01-02 -12.00?|expense|咖啡店\n2026-01-03 5000.00|income|某公司 工资\n2026-01-05 -88.50|expense|超市", "示例银行(1234)"},
		"card without years": {"示例银行信用卡对账单\n账单周期 2025年12月08日-2026年01月07日\n到期还款日 2026年01月25日 应还 120.00\n" +
			"12/28 12/29 便利店 20.00\n01/03 01/04 书店 100.00\n01/05 01/05 手机还款 -300.00\n01/06 01/06 会员年费\n",
			"2025-12-28 -20.00?|expense|便利店\n2026-01-03 -100.00?|expense|书店\n2026-01-05 300.00?|transfer|手机还款", "示例银行信用卡"},
		"english": {"Demo Bank\nStatement period 01 Apr 2026 to 30 Apr 2026\n02 Apr COFFEE SHOP USD 4.50\n15 Apr REFUND BOOKS 10.00 CR\n30 Apr Closing balance 100.00\n",
			"2026-04-02 -4.50USD?|expense|COFFEE SHOP\n2026-04-15 10.00?|refund|REFUND BOOKS", "x"},
		"day first": {"Demo\n03/04/2026 Tea -3.00\n15/04/2026 Pay 9.00\n", "2026-04-03 -3.00?|expense|Tea\n2026-04-15 9.00?|income|Pay", "x"},
		"prose":     {"合同签于 2026-01-02，金额 100.00 元\n2026-01-02\n第 3 页\n", "", ""},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			reading := readPDFStatement(tc.text, "x.pdf")
			if got := pdfRows(reading); got != tc.want {
				t.Fatalf("got\n%s\nwant\n%s", got, tc.want)
			}
			if len(reading.Statement.Rows) > 0 && reading.Statement.Rows[0].Instrument != tc.instrument {
				t.Errorf("instrument = %q", reading.Statement.Rows[0].Instrument)
			}
			if unread := len(reading.Unread); (name == "card without years") != (unread == 1) {
				t.Errorf("unread = %v", reading.Unread)
			}
		})
	}
}

// pdfFixture is a one-page PDF with the lines as text.
func pdfFixture(lines ...string) []byte {
	var content strings.Builder
	content.WriteString("BT /F1 10 Tf 12 TL 40 800 Td\n")
	for _, line := range lines {
		fmt.Fprintf(&content, "(%s) Tj T*\n", strings.NewReplacer("(", `\(`, ")", `\)`).Replace(line))
	}
	content.WriteString("ET")
	objects := []string{
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
		"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
		fmt.Sprintf("<< /Length %d >>\nstream\n%s\nendstream", content.Len(), content.String()),
		"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
	}
	var out bytes.Buffer
	out.WriteString("%PDF-1.4\n")
	offsets := make([]int, len(objects))
	for index, object := range objects {
		offsets[index] = out.Len()
		fmt.Fprintf(&out, "%d 0 obj\n%s\nendobj\n", index+1, object)
	}
	xref := out.Len()
	fmt.Fprintf(&out, "xref\n0 %d\n0000000000 65535 f \n", len(objects)+1)
	for _, offset := range offsets {
		fmt.Fprintf(&out, "%010d 00000 n \n", offset)
	}
	fmt.Fprintf(&out, "trailer << /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(objects)+1, xref)
	return out.Bytes()
}

func TestPDFBillIsImportedForChecking(t *testing.T) {
	raw := pdfFixture("Demo Bank Credit Card Statement", "Statement date 07 May 2026", "02 May 03 May COFFEE SHOP 4.50", "05 May 06 May PAYMENT THANK YOU -20.00")
	input := importLedger(t)
	request := func(path string, body map[string]any, file []byte) LocalRequest {
		next := input
		next.Path, next.Method, next.Staging = path, "POST", false
		next.ImportFile = &LocalImportFile{Name: "may.pdf", Data: base64.StdEncoding.EncodeToString(file)}
		next.Body, _ = json.Marshal(body)
		return next
	}
	preview := decodeImportPreview(t, localTestDispatch(t, request("/api/ledger/imports/preview", map[string]any{"provider": ""}, raw)))
	if preview.Provider != pdfProviderID || len(preview.Entries) != 2 || preview.Entries[0].Flag != "!" || preview.Entries[0].Date != "2026-05-02" ||
		preview.Entries[0].FundingAccount != unknownFunding || !strings.Contains(strings.Join(preview.Warnings, "\n"), "请对照原文核对") {
		t.Fatalf("preview = %+v", preview)
	}
	for index := range preview.Entries {
		chooseAccounts(&preview.Entries[index], "Expenses:Food", "Assets:Bank:Other")
	}
	preview.Entries[1].Flag = "*"
	commitImported(t, &input, preview)

	for _, tc := range []struct {
		lines []string
		want  error
	}{{nil, errPDFWithoutText}, {[]string{"A letter about nothing in particular, signed yesterday"}, errPDFWithoutRows}} {
		_, _, err := detectPDF("x.pdf", pdfFixture(tc.lines...))
		if !errors.Is(err, tc.want) {
			t.Errorf("%v: %v", tc.lines, err)
		}
	}
}
