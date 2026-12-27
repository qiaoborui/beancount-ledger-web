package app

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	degconfig "github.com/deb-sig/double-entry-generator/v2/pkg/config"
	"github.com/deb-sig/double-entry-generator/v2/pkg/provider/alipay"
	"github.com/xuri/excelize/v2"
	"golang.org/x/text/encoding/simplifiedchinese"
)

var wechatHeader = []any{"交易时间", "交易类型", "交易对方", "商品", "收/支", "金额(元)", "支付方式", "当前状态", "交易单号", "商户单号", "备注"}

// wechatXLSXFixture is a WeChat Pay export: 17 cover lines, the header, rows.
func wechatXLSXFixture(t *testing.T, rows ...[]any) []byte {
	t.Helper()
	return workbookFixture(t, append(append([][]any{{"微信支付账单明细"}}, make([][]any, 16)...), append([][]any{wechatHeader}, rows...)...))
}

func workbookFixture(t *testing.T, rows [][]any) []byte {
	t.Helper()
	book := excelize.NewFile()
	defer book.Close()
	for index, row := range rows {
		cell, _ := excelize.CoordinatesToCellName(1, index+1)
		if err := book.SetSheetRow("Sheet1", cell, &row); err != nil {
			t.Fatal(err)
		}
	}
	var out bytes.Buffer
	if err := book.Write(&out); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func TestUnknownBillsAreNotTakenForAnotherChannel(t *testing.T) {
	gbk := func(text string) []byte {
		raw, err := simplifiedchinese.GB18030.NewEncoder().Bytes([]byte(text))
		if err != nil {
			t.Fatal(err)
		}
		return raw
	}
	cases := map[string]struct {
		name    string
		content []byte
	}{
		"bank csv":          {"abc.csv", []byte("交易日期,交易时间,交易摘要,交易金额,本次余额,对手信息\n20260101,123456,转存,+100.00,200.00,支付宝\n")},
		"bank csv in gbk":   {"boc.csv", gbk("记账日期,币别,金额,余额,附言\n2026-01-01,人民币,-7.00,3.00,支付宝-某店\n")},
		"jd csv":            {"jd.csv", []byte("交易时间,商户名称,交易说明,金额,收/付款方式,交易状态,收/支,交易分类,交易订单号,商家订单号,备注\n")},
		"workbook":          {"bank.xlsx", workbookFixture(t, [][]any{{"交易日期", "金额", "余额"}, {"2026-01-01", "1.00", "2.00"}})},
		"unreadable xls":    {"bank.xls", []byte{0xD0, 0xCF, 0x11, 0xE0, 0, 1, 2}},
		"csv without words": {"export.csv", []byte("a,b,c\n1,2,3\n")},
	}
	for name, tc := range cases {
		if got, err := detectBillProvider(tc.name, tc.content, ""); err == nil {
			t.Errorf("%s: taken for %s (%s)", name, got.Provider, got.Reason)
		}
	}
}

func TestWalletBillsAreRecognisedByTheirContent(t *testing.T) {
	bill := wechatXLSXFixture(t, []any{"2026-01-02 10:00:00", "商户消费", "支付宝小荷包", "/", "支出", 1.5, "零钱", "支付成功", "1", "2", "/"})
	if got, err := detectBillProvider("export.xlsx", bill, ""); err != nil || got.Provider != "wechat" {
		t.Fatalf("wechat = %#v, %v", got, err)
	}
	for _, header := range []string{
		"交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注,",
		"交易号,商家订单号,交易创建时间,付款时间,最近修改时间,交易来源地,类型,交易对方,商品名称,金额（元）,收/支,交易状态",
	} {
		raw, err := simplifiedchinese.GB18030.NewEncoder().Bytes([]byte("导出信息\n" + header + "\n"))
		if err != nil {
			t.Fatal(err)
		}
		if got, err := detectBillProvider("export.csv", raw, ""); err != nil || got.Provider != "alipay" {
			t.Fatalf("alipay = %#v, %v", got, err)
		}
	}
}

// localImportPreview previews a bill in a ledger without configuration files.
func localImportPreview(t *testing.T, provider, name string, content []byte) (LocalRequest, int, string, error) {
	t.Helper()
	input := emptyLedgerImportRequest(t, "2026-01-01 commodity CNY", "2026-01-01 open Assets:Bank:Demo CNY",
		"2026-01-01 open Expenses:Other CNY", "2026-01-01 open Income:Other CNY")
	input.ImportFile = &LocalImportFile{Name: name, Data: base64.StdEncoding.EncodeToString(content)}
	input.Body, _ = json.Marshal(map[string]string{"provider": provider})
	status, result, err := DispatchLocalRequest(input)
	return input, status, string(result), err
}

// DEG exits the process for a fee without defaultCommissionAccount, so a
// regression here ends the whole test run.
func TestWechatFeesAndUnknownTypesImportWithoutConfiguration(t *testing.T) {
	bill := wechatXLSXFixture(t,
		[]any{"2026-01-02 10:00:00", "商户消费", "某餐厅", "午饭", "支出", 28.16, "零钱", "支付成功", "wx1", "m1", "/"},
		[]any{"2026-01-03 10:00:00", "零钱提现", "招商银行", "/", "/", 100.1, "招商银行", "提现已到账", "wx2", "/", "服务费¥0.10"},
		[]any{"2026-01-04 10:00:00", "以后的新类型", "某人", "/", "支出", 3, "零钱", "支付成功", "wx3", "m3", "/"},
	)
	input, status, result, err := localImportPreview(t, "", "wechat.xlsx", bill)
	if status != 200 {
		t.Fatalf("status=%d err=%v result=%s", status, err, result)
	}
	var preview struct {
		ImportID string        `json:"importId"`
		Entries  []ImportEntry `json:"entries"`
		Warnings []string      `json:"warnings"`
	}
	if err := json.Unmarshal([]byte(result), &preview); err != nil {
		t.Fatal(err)
	}
	if len(preview.Entries) != 3 {
		t.Fatalf("entries = %#v", preview.Entries)
	}
	warnings := strings.Join(preview.Warnings, "\n")
	for _, want := range []string{"有 1 笔交易带手续费", "以后的新类型"} {
		if !strings.Contains(warnings, want) {
			t.Errorf("warnings miss %q: %s", want, warnings)
		}
	}
	stage := filepath.Join(filepath.Dir(filepath.Dir(filepath.Dir(input.WorkspaceRoot))), "staging", "import", "workspace")
	if err := os.CopyFS(stage, os.DirFS(input.WorkspaceRoot)); err != nil {
		t.Fatal(err)
	}
	input.WorkspaceRoot, input.Path, input.Staging, input.ImportFile = stage, "/api/ledger/imports/commit", true, nil
	input.Body, _ = json.Marshal(map[string]any{"importId": preview.ImportID, "provider": "wechat", "entries": preview.Entries})
	if committed := string(localTestDispatch(t, input)); !strings.Contains(committed, "0.10 CNY") {
		t.Fatalf("the fee is missing from the written entries: %s", committed)
	}
}

func TestABillWithoutTransactionsIsNotASuccess(t *testing.T) {
	_, status, result, err := localImportPreview(t, "wechat", "wechat.xlsx", wechatXLSXFixture(t))
	if status == 200 || !strings.Contains(result+errString(err), "没有从这份文件里读到任何交易") {
		t.Fatalf("status=%d err=%v result=%s", status, err, result)
	}
}

func TestValidateDEGRulesRejectsWhatTheAnalysersExitOn(t *testing.T) {
	text := func(value string) *string { return &value }
	price := func(value float64) *float64 { return &value }
	cases := map[string]struct {
		rule alipay.Rule
		want string
	}{
		"valid":     {alipay.Rule{Time: text("11:00-13:30"), TimestampRange: text("1-2"), MinPrice: price(1), MaxPrice: price(2)}, ""},
		"time":      {alipay.Rule{Time: text("noon")}, "第 1 条规则：time"},
		"timestamp": {alipay.Rule{TimestampRange: text("today")}, "timestamp_range"},
		"price":     {alipay.Rule{MinPrice: price(2), MaxPrice: price(1)}, "minPrice"},
	}
	for name, tc := range cases {
		err := validateDEGRules(&degconfig.Config{Alipay: &alipay.Config{Rules: []alipay.Rule{tc.rule}}})
		if (tc.want == "") != (err == nil) || !strings.Contains(errString(err), tc.want) {
			t.Errorf("%s: %v", name, err)
		}
	}
}
