package app

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"testing"

	degcompiler "github.com/deb-sig/double-entry-generator/v2/pkg/compiler"
	"github.com/deb-sig/double-entry-generator/v2/pkg/consts"
	degprovider "github.com/deb-sig/double-entry-generator/v2/pkg/provider"
)

func (s *Server) generateAlipaySmallPurseBean(ctx context.Context, inputFile, outputFile string) error {
	return alipaySmallPurseImportEngine().Generate(ctx, s, importEngineInput{InputFile: inputFile, OutputFile: outputFile})
}

func (s *Server) generateCcbCreditBean(ctx context.Context, inputFile, outputFile string) error {
	return ccbCreditImportEngine().Generate(ctx, s, importEngineInput{InputFile: inputFile, OutputFile: outputFile})
}

// stubImportEngine reads any file as one 12.34 CNY purchase.
func stubImportEngine(id, date string) importEngine {
	return statementImportEngine{
		id: id,
		parse: func(importEngineInput) (importStatement, error) {
			return importStatement{Rows: []statementRow{{Line: 1, Date: date, Amount: -1234, Currency: "CNY"}}}, nil
		},
		book: func(context.Context, *Server, importEngineInput, importStatement) (importBooking, error) {
			entry := bookedEntry{Lines: []int{1}, Date: date, Payee: "测试商户", Narration: "招商银行信用卡 PDF"}
			entry.meta("source", "cmb")
			entry.post("Expenses:Food", 1234, "CNY")
			entry.post("Assets:Cash", -1234, "CNY")
			return importBooking{Entries: []bookedEntry{entry}}, nil
		},
	}
}

func TestEveryStatementRowIsBookedOnceOrSkippedWithAReason(t *testing.T) {
	statement := importStatement{Rows: []statementRow{{Line: 1}, {Line: 2}, {Line: 3}}}
	booked := func(lines ...int) bookedEntry { return bookedEntry{Lines: lines} }
	cases := map[string]struct {
		booking importBooking
		want    string
	}{
		"complete":       {importBooking{Entries: []bookedEntry{booked(1, 2)}, Skipped: []skippedRow{{3, "配置忽略"}}}, ""},
		"lost":           {importBooking{Entries: []bookedEntry{booked(1), booked(2)}}, "第 3 笔交易"},
		"twice":          {importBooking{Entries: []bookedEntry{booked(1), booked(1, 2), booked(3)}}, "处理了 2 次"},
		"without reason": {importBooking{Entries: []bookedEntry{booked(1, 2)}, Skipped: []skippedRow{{3, ""}}}, "没有原因"},
		"invented":       {importBooking{Entries: []bookedEntry{booked(1, 2, 3), booked(4)}}, "账单里没有"},
	}
	for name, tc := range cases {
		err := checkBookingCoversStatement(statement, tc.booking)
		if (tc.want == "") != (err == nil) || !strings.Contains(errString(err), tc.want) {
			t.Errorf("%s: %v", name, err)
		}
	}
}

// DEG ships a sample bill and a configuration for every provider. Booking them
// here must give the entries DEG's own compiler gives, so a ledger's existing
// YAML configuration keeps its meaning.
func TestBookingMatchesTheDEGCompiler(t *testing.T) {
	examples := degExampleDir(t)
	for _, bill := range []struct{ provider, folder string }{
		{"alipay", "alipay"}, {"wechat", "wechat"}, {"mt", "mt"},
		{"cmb", "cmb/credit"}, {"cmb", "cmb/debit"},
		{"hsbchk", "hsbchk/credit"}, {"hsbchk", "hsbchk/debit"},
	} {
		t.Run(bill.folder, func(t *testing.T) {
			folder := filepath.Join(examples, filepath.FromSlash(bill.folder))
			cfg := testLedger(t)
			mustWrite(t, filepath.Join(cfg.LedgerRoot, "imports", "config.yaml"), string(mustRead(t, filepath.Join(folder, "config.yaml"))))
			server := &Server{cfg: cfg}
			bills := sampleBills(t, folder)
			for _, file := range bills {
				input := importEngineInput{ProviderID: bill.provider, Config: importProviderConfig{Config: "imports/config.yaml"}, InputFile: file, OutputFile: filepath.Join(t.TempDir(), "new.bean")}
				want := degCompilerEntries(t, server, input)
				if err := degImportEngine().Generate(context.Background(), server, input); err != nil {
					t.Fatal(err)
				}
				got := comparableEntries(t, string(mustRead(t, input.OutputFile)))
				if len(want) == 0 || len(got) != len(want) {
					t.Fatalf("%s: %d entries, want %d", filepath.Base(file), len(got), len(want))
				}
				for index := range want {
					if !reflect.DeepEqual(got[index], want[index]) {
						t.Errorf("%s entry %d:\n got %#v\nwant %#v", filepath.Base(file), index, got[index], want[index])
					}
				}
			}
		})
	}
}

func sampleBills(t *testing.T, folder string) []string {
	t.Helper()
	files, err := os.ReadDir(folder)
	if err != nil {
		t.Fatal(err)
	}
	var bills []string
	for _, file := range files {
		switch filepath.Ext(file.Name()) {
		case ".csv", ".xlsx", ".xls":
			bills = append(bills, filepath.Join(folder, file.Name()))
		}
	}
	if len(bills) == 0 {
		t.Fatalf("no sample bill in %s", folder)
	}
	return bills
}

func degCompilerEntries(t *testing.T, server *Server, input importEngineInput) []ImportEntry {
	t.Helper()
	config, err := loadDEGModuleConfig(context.Background(), server, input.Config)
	if err != nil {
		t.Fatal(err)
	}
	provider, err := degprovider.New(input.ProviderID)
	if err != nil {
		t.Fatal(err)
	}
	keepUnknownWechatRows(provider)
	bill, err := provider.Translate(input.InputFile)
	if err != nil {
		t.Fatal(err)
	}
	output := filepath.Join(t.TempDir(), "deg.bean")
	compiler, err := degcompiler.New(input.ProviderID, consts.CompilerBeanCount, output, false, config, bill)
	if err != nil {
		t.Fatal(err)
	}
	if err := compiler.Compile(); err != nil {
		t.Fatal(err)
	}
	return comparableEntries(t, transactionOnlyBeanText(string(mustRead(t, output))))
}

// comparableEntries puts entries in an order that does not depend on how rows
// with the same time were sorted.
func comparableEntries(t *testing.T, bean string) []ImportEntry {
	t.Helper()
	entries, err := parsePreviewEntries(bean)
	if err != nil {
		t.Fatal(err)
	}
	for index := range entries {
		if entries[index].OrderID == "" {
			entries[index].ID = ""
		}
		entries[index].importHints = importHints{}
		for posting := range entries[index].Postings {
			if entries[index].Postings[posting].Amount == "-0.00" {
				entries[index].Postings[posting].Amount = "0.00"
			}
		}
	}
	key := func(entry ImportEntry) string {
		return strings.Join([]string{entry.Date, entry.PayTime, entry.OrderID, entry.Payee, entry.Narration, entry.Postings[0].Account, entry.Postings[0].Amount}, "\x00")
	}
	sort.SliceStable(entries, func(i, j int) bool { return key(entries[i]) < key(entries[j]) })
	return entries
}

// degExampleDir holds the example bills shipped with double-entry-generator.
func degExampleDir(t *testing.T) string {
	t.Helper()
	module, err := exec.Command("go", "list", "-m", "-f", "{{.Dir}}", "github.com/deb-sig/double-entry-generator/v2").Output()
	if err != nil {
		t.Fatal(err)
	}
	return filepath.Join(strings.TrimSpace(string(module)), "example")
}
