package app

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"github.com/deb-sig/double-entry-generator/v2/pkg/ir"
	degprovider "github.com/deb-sig/double-entry-generator/v2/pkg/provider"
)

func readExampleTable(t *testing.T, path string) (tableReading, tableColumns, bool, bankTable) {
	t.Helper()
	content := mustRead(t, path)
	rows, err := readTableCells(content, strings.ToLower(filepath.Ext(path)))
	if err != nil {
		t.Fatal(err)
	}
	table, ok := splitBankTable(rows)
	if !ok {
		t.Fatal("no table found")
	}
	columns, known := guessTableColumns(table, "export")
	return readBankTable(table, columns), columns, known, table
}

// The bank tables are read from their columns; DEG has a parser for each, so
// its reading of its own example bills is the reference.
func TestKnownBankTablesReadLikeDEG(t *testing.T) {
	examples := degExampleDir(t)
	cases := []struct{ provider, pattern, name string }{
		{"abc_debit", "abc_debit/*.csv", "农业银行"},
		{"boc", "boc/debit/*.csv", "中国银行"},
		{"boc", "boc/credit/*.csv", "中国银行信用卡"},
		{"bocom_debit", "bocom_debit/*.csv", "交通银行"},
		{"bocom_credit", "bocom_credit/*.csv", "交通银行信用卡"},
		{"ccb", "ccb/*.xls", "建设银行"},
		{"citic", "citic/credit/*.xls", "中信银行信用卡"},
		{"hsbchk", "hsbchk/debit/*.csv", "汇丰香港"},
		{"icbc", "icbc/credit/*.csv", "工商银行信用卡"},
		{"icbc", "icbc/debit-v1/*.csv", "工商银行"},
		{"icbc", "icbc/debit-v2/*.csv", "工商银行"},
		{"spdb_debit", "spdb_debit/*.xls", "浦发银行"},
		{"bmo", "bmo/debit/*.csv", "BMO"},
		{"bmo", "bmo/credit/*.csv", "BMO 信用卡"},
		{"td", "td/*.csv", "export"},
	}
	for _, tc := range cases {
		t.Run(tc.pattern, func(t *testing.T) {
			matches, _ := filepath.Glob(filepath.Join(examples, tc.pattern))
			if len(matches) != 1 {
				t.Fatalf("example bills = %v", matches)
			}
			reading, columns, known, table := readExampleTable(t, matches[0])
			if columns.CreditCard && tc.provider == "boc" {
				// DEG dates this one by posting; the bill has both.
				columns.Date = columns.PostDate
				reading = readBankTable(table, columns)
			}
			if columns.Name != tc.name || known == table.Unnamed {
				t.Errorf("read as %q, known=%v", columns.Name, known)
			}
			provider, err := degprovider.New(tc.provider)
			if err != nil {
				t.Fatal(err)
			}
			bill, err := provider.Translate(matches[0])
			if err != nil {
				t.Fatal(err)
			}
			line := func(date string, amount int) string { return date + " " + fromCents(amount) }
			var got, want []string
			for _, row := range reading.Statement.Rows {
				got = append(got, line(row.Date, row.Amount))
			}
			for _, order := range bill.Orders {
				amount := degCents(order.Money)
				if order.Type != ir.TypeRecv {
					amount = -amount
				}
				want = append(want, line(order.PayTime.Format("2006-01-02"), amount))
			}
			sort.Strings(got)
			sort.Strings(want)
			if strings.Join(got, "\n") != strings.Join(want, "\n") {
				t.Errorf("got %d rows:\n%s\nDEG read %d:\n%s\nunread: %v\ncolumns %s", len(got), strings.Join(got, "\n"), len(want), strings.Join(want, "\n"), reading.Unread, mustJSON(t, columns))
			}
		})
	}
}

func mustJSON(t *testing.T, value any) string {
	t.Helper()
	raw, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

func TestTableAmountsAndDates(t *testing.T) {
	for cell, want := range map[string]string{
		"1,234.50": "1234.50", "-3.00": "-3.00", "+0.01": "0.01", "(12.00)": "-12.00", "¥ 8.10": "8.10", "CNY13.50": "13.50 CNY",
		"-HK$5": "-5.00 HKD", "67": "67.00", "12.3400": "12.34", "100.00-": "-100.00", "1.234,56": "1234.56", "20 USD": "20.00 USD", ".5": "0.50",
		"1.2.3": "?", "n/a": "?", "": "?", "-": "?", "0.005": "?", "12,3": "?",
	} {
		amount, currency, ok := parseTableAmount(cell)
		got := "?"
		if ok {
			got = strings.TrimSpace(fromCents(amount) + " " + currency)
		}
		if got != want {
			t.Errorf("amount %q = %q, want %q", cell, got, want)
		}
	}
	for _, tc := range []struct{ cell, order, want string }{
		{"2026-01-02", "", "2026-01-02"}, {"2026/1/2 10:11:12", "", "2026-01-02"}, {"20260102", "", "2026-01-02"}, {"2026年1月2日", "", "2026-01-02"},
		{"03/04/2026", "dmy", "2026-04-03"}, {"03/04/2026", "mdy", "2026-03-04"}, {"04/13/26", "", "2026-04-13"}, {"2 Jan 2026", "", "2026-01-02"},
		{"2026-02-30", "", ""}, {"12345678", "", ""}, {"合计", "", ""},
	} {
		if got, _ := parseTableDate(tc.cell, tc.order); got != tc.want {
			t.Errorf("date %q (%s) = %q, want %q", tc.cell, tc.order, got, tc.want)
		}
	}
}

func TestTableGuess(t *testing.T) {
	cases := map[string]struct{ csv, want string }{
		"signed amounts": {"Account: 1234 5678\nPosted On,Ref,Transaction Amt Amount,Running Balance,Memo\n01/02/2026,a1,-5.00,95.00,Coffee\n01/13/2026,a2,20.00,115.00,Pay\n合计,,15.00,,\n",
			"2026-01-02 -5.00 expense|2026-01-13 20.00 income"},
		"dollar bank": {"Demo Bank statement\nAccount,****1234\nPosted,Description,Amount,Currency\n11/03/2026,\"Coffee, Corner\",-4.50,USD\n11/05/2026,Salary,\"2,000.00\",USD\n11/06/2026,Refund,(1.25),USD\n",
			"2026-11-03 -4.50 expense|2026-11-05 2000.00 income|2026-11-06 -1.25 expense"},
		"card bill": {"交易日期,交易说明,金额\n2026-01-02,咖啡,5.00\n2026-01-03,书,6.00\n2026-01-04,午饭,7.00\n2026-01-05,还款,-18.00\n",
			"2026-01-02 -5.00 expense|2026-01-03 -6.00 expense|2026-01-04 -7.00 expense|2026-01-05 18.00 transfer"},
		"direction": {"日期,收支,金额,备注\n2026-01-02,支出,5.00,咖啡\n2026-01-03,收入,6.00,红包\n2026-01-04,支出,-1.00,冲正\n",
			"2026-01-02 -5.00 expense|2026-01-03 6.00 income|2026-01-04 1.00 income"},
		"unknown header": {"何时,何处,多少\n2026-01-02,咖啡,-5.00\n2026-01-03,书,-6.00\n", "2026-01-02 -5.00 expense|2026-01-03 -6.00 expense"},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "x.csv")
			mustWrite(t, path, tc.csv)
			reading, columns, known, _ := readExampleTable(t, path)
			var got []string
			for _, row := range reading.Statement.Rows {
				got = append(got, row.Date+" "+fromCents(row.Amount)+" "+string(row.Kind))
			}
			if strings.Join(got, "|") != tc.want || known || len(reading.Unread) != 0 {
				t.Fatalf("got %v, known %v, unread %v, columns %s", got, known, reading.Unread, mustJSON(t, columns))
			}
		})
	}
}

func tableRequest(t *testing.T, input LocalRequest, path, name, content string, columns any) LocalRequest {
	t.Helper()
	input.Path, input.Method, input.Staging = path, "POST", false
	input.ImportFile = &LocalImportFile{Name: name, Data: base64.StdEncoding.EncodeToString([]byte(content))}
	body := map[string]any{"provider": ""}
	if columns != nil {
		body["columns"] = columns
	}
	input.Body, _ = json.Marshal(body)
	return input
}

// A table nobody has seen: the preview asks for its columns, the columns
// endpoint offers a guess, and the confirmed choice is used without asking
// for the next bill.
func TestUnknownTableIsConfirmedOnceAndRemembered(t *testing.T) {
	const bill = "Demo Bank,1234\nPosted,Text,Amount,Balance\n2026-05-01,Coffee,-5.00,95.00\n2026-05-02,Refund Coffee,5.00,100.00\n2026-05-03,Broken,abc,100.00\n"
	input := importLedger(t)
	status, _, err := DispatchLocalRequest(tableRequest(t, input, "/api/ledger/imports/preview", "demo.csv", bill, nil))
	if status == 200 || err == nil && status != 400 {
		t.Fatalf("status = %d, %v", status, err)
	}
	var choice tableChoice
	if err := json.Unmarshal(localTestDispatch(t, tableRequest(t, input, "/api/ledger/imports/columns", "demo.csv", bill, nil)), &choice); err != nil {
		t.Fatal(err)
	}
	if choice.Problem != "" || choice.Recognized || choice.RowCount != 2 || choice.Unread != 1 || choice.Balance != (tableBalanceCheck{1, 1}) ||
		choice.Sample[0].Amount != "-5.00" || choice.Columns.Name != "demo" {
		t.Fatalf("choice = %+v", choice)
	}
	choice.Columns.Name = "示例银行"
	preview := decodeImportPreview(t, localTestDispatch(t, tableRequest(t, input, "/api/ledger/imports/preview", "demo.csv", bill, choice.Columns)))
	if preview.Provider != tableProviderID || len(preview.Entries) != 2 || preview.Entries[0].Instrument != "示例银行" ||
		preview.Entries[1].CategoryAccount != unknownExpense || !strings.Contains(strings.Join(preview.Warnings, "\n"), "第 5 行没有能识别的金额") {
		t.Fatalf("preview = %+v", preview)
	}
	for index := range preview.Entries {
		chooseAccounts(&preview.Entries[index], "Expenses:Food", "Assets:Bank:Other")
	}
	commitImported(t, &input, preview, RememberedImportAccount{Method: "示例银行", Account: "Assets:Bank:Other"})
	if _, err := os.Stat(filepath.Join(input.WorkspaceRoot, "imports", "table-columns.yaml")); err != nil {
		t.Fatal(err)
	}
	const next = "Posted,Text,Amount,Balance\n2026-06-01,Coffee,-6.00,94.00\n"
	again := decodeImportPreview(t, localTestDispatch(t, tableRequest(t, input, "/api/ledger/imports/preview", "june.csv", next, nil)))
	if len(again.Entries) != 1 || again.Entries[0].FundingAccount != "Assets:Bank:Other" || again.Entries[0].CategoryAccount != "Expenses:Food" {
		t.Fatalf("again = %+v", again)
	}
}

// A bill with its own channel is never offered as a table to sort out.
func TestTableColumnsRefuseAKnownBill(t *testing.T) {
	const bill = "记账日期,货币,交易金额,联机余额,交易摘要,对手信息,客户摘要\n2026-05-08,CNY,-20.00,80.00,快捷支付,示例商店,\n"
	status, _, err := DispatchLocalRequest(tableRequest(t, importLedger(t), "/api/ledger/imports/columns", "cmb.csv", bill, nil))
	if status == 200 || err == nil && status != 400 {
		t.Fatalf("status = %d, %v", status, err)
	}
}

func TestJDBillWithoutConfiguration(t *testing.T) {
	const bill = "导出信息：\n京东账号名：demo\n\n交易时间,商户名称,交易说明,金额,收/付款方式,交易状态,收/支,交易分类,交易订单号,商家订单号,备注\n" +
		"2026-05-01 10:00:00\t,京东平台商户,示例商品 蓝色,131.77(已退款89.84),示例银行(1234),交易成功,支出,数码电器,1\t,2\t,\n" +
		"2026-05-02 10:00:00\t,京东平台商户,退款-示例商品 蓝色,89.84,示例银行(1234),退款成功,不计收支,网购,3\t,4\t,\n" +
		"2026-05-03 10:00:00\t,京东物流,寄件,10.20,微信支付,交易成功,支出,收发快递,5\t,6\t,\n"
	preview := decodeImportPreview(t, localTestDispatch(t, tableRequest(t, importLedger(t), "/api/ledger/imports/preview", "jd.csv", bill, nil)))
	if preview.Provider != "jd" || len(preview.Entries) != 2 {
		t.Fatalf("preview = %+v", preview)
	}
	for index, want := range []string{"-131.77", "89.84"} {
		entry := preview.Entries[index]
		if entry.FundingAccount != "Assets:Bank:Demo:1234" || entry.Postings[1].Amount != want || entry.CategoryAccount != unknownExpense {
			t.Errorf("entry %d = %+v", index, entry)
		}
	}
	if warnings := strings.Join(preview.Warnings, "\n"); !strings.Contains(warnings, "由微信支付支付") && !strings.Contains(warnings, "微信支付") {
		t.Errorf("warnings = %s", warnings)
	}
}

func TestCmbCheckingBooksForeignCurrencyAndExchange(t *testing.T) {
	const bill = "记账日期,货币,交易金额,联机余额,交易摘要,对手信息,客户摘要\n" +
		"2026-05-07,CNY,-86.86,\"11,322.78\",结售汇即时售汇,示例客户,\n" +
		"2026-05-07,HKD,100.00,100.00,结售汇即时售汇,示例客户,\n" +
		"2026-05-08,HKD,-20.00,80.00,快捷支付,示例商店,\n"
	accounts := []string{"2026-01-01 commodity HKD", "2026-01-01 open Assets:Bank:CMB", "2026-01-01 open Assets:Bank:CMB:HKD"}
	const config = "defaultMinusAccount: Income:Other\ndefaultPlusAccount: Expenses:Food\ndefaultCashAccount: Assets:Bank:CMB\ndefaultCurrency: CNY\ncurrencyAccounts:\n  HKD: Assets:Bank:CMB:HKD\n"
	for name, tc := range map[string]struct{ config, foreign, home string }{
		"without configuration": {"", unknownTransferOther, unknownFunding},
		"with configuration":    {config, "Assets:Bank:CMB:HKD", "Assets:Bank:CMB"},
	} {
		t.Run(name, func(t *testing.T) {
			input := importLedger(t, accounts...)
			if tc.config != "" {
				mustWrite(t, filepath.Join(input.WorkspaceRoot, "imports", "cmb-checking-config.yaml"), tc.config)
			}
			preview := decodeImportPreview(t, localTestDispatch(t, tableRequest(t, input, "/api/ledger/imports/preview", "cmb.csv", bill, nil)))
			if len(preview.Entries) != 2 {
				t.Fatalf("entries = %+v", preview.Entries)
			}
			exchange := preview.Entries[0].Postings
			if len(exchange) != 2 || exchange[0].Account != tc.foreign || exchange[0].Currency != "HKD" || exchange[0].PriceAmount != "86.86" ||
				exchange[1].Account != tc.home || exchange[1].Amount != "-86.86" {
				t.Errorf("exchange = %+v", exchange)
			}
			if spent := preview.Entries[1]; spent.Currency != "HKD" || (tc.config != "" && spent.FundingAccount != tc.foreign) {
				t.Errorf("foreign spending = %+v", spent)
			}
		})
	}
}
