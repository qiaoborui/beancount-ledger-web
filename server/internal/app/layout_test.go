package app

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestAppLayoutDirKeepsLedgersLaidOutTheAppsWay(t *testing.T) {
	for _, tc := range []struct {
		name  string
		entry string
		want  string
	}{
		{"app month include", "option \"title\" \"T\"\ninclude \"transactions/2026/12.bean\"\n", ""},
		{"app month include with CRLF", "include \"transactions/2026/12.bean\"\r\n", ""},
		{"empty", "", ManagedSubtreeDir},
		{"single file", "1970-01-01 open Assets:Cash CNY\n", ManagedSubtreeDir},
		{"user yearly files", "include \"transactions/2025.bean\"\n", ManagedSubtreeDir},
		{"user tree", "include \"ledger/*.bean\"\ninclude \"accounts.bean\"\n", ManagedSubtreeDir},
		{"commented app include", "; include \"transactions/2026/12.bean\"\n", ManagedSubtreeDir},
		{"already managed", "include \"beanpilot/index.bean\"\n", ManagedSubtreeDir},
	} {
		if got := AppLayoutDir([]byte(tc.entry)); got != tc.want {
			t.Errorf("%s: AppLayoutDir = %q, want %q", tc.name, got, tc.want)
		}
	}
	if got := AppLayoutPath([]byte("include \"ledger/a.bean\"\n"), "transactions/2026/x.csv"); got != "beanpilot/transactions/2026/x.csv" {
		t.Errorf("AppLayoutPath = %q", got)
	}
}

func layoutTestWriter(t *testing.T, files map[string]string) (string, *LedgerWriter) {
	t.Helper()
	dir := t.TempDir()
	for name, text := range files {
		mustWrite(t, filepath.Join(dir, filepath.FromSlash(name)), text)
	}
	beanCheck := filepath.Join(t.TempDir(), "bean-check")
	mustWrite(t, beanCheck, "#!/bin/sh\nexit 0\n")
	if err := os.Chmod(beanCheck, 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("BEAN_CHECK_BIN", beanCheck)
	cfg := Config{LedgerRoot: dir}
	return dir, NewLedgerWriter(cfg, NewLedgerCache(cfg))
}

const layoutTestTransaction = "2026-12-03 * \"Cafe\" \"Lunch\"\n  Expenses:Food 12.00 CNY\n  Assets:Cash -12.00 CNY\n"

func TestAppendTransactionToUserLedgerGoesToSubtree(t *testing.T) {
	userMain := "option \"operating_currency\" \"CNY\"\ninclude \"books/accounts.bean\"\ninclude \"books/2026.bean\"\n"
	userAccounts := "1970-01-01 commodity CNY\n1970-01-01 open Assets:Cash CNY\n1970-01-01 open Expenses:Food CNY\n"
	userYear := "2026-01-05 * \"Shop\"\n  Expenses:Food 3.00 CNY\n  Assets:Cash -3.00 CNY\n"
	dir, writer := layoutTestWriter(t, map[string]string{
		"main.bean": userMain, "books/accounts.bean": userAccounts, "books/2026.bean": userYear,
	})

	for range 2 {
		if err := writer.AppendBeanText("2026-12-03", layoutTestTransaction); err != nil {
			t.Fatal(err)
		}
	}

	if got := string(mustRead(t, filepath.Join(dir, "main.bean"))); got != userMain+"include \"beanpilot/index.bean\"\n" {
		t.Fatalf("main.bean:\n%s", got)
	}
	if got := string(mustRead(t, filepath.Join(dir, "books", "accounts.bean"))); got != userAccounts {
		t.Fatalf("the user's accounts changed:\n%s", got)
	}
	if got := string(mustRead(t, filepath.Join(dir, "books", "2026.bean"))); got != userYear {
		t.Fatalf("the user's transactions changed:\n%s", got)
	}
	index := string(mustRead(t, filepath.Join(dir, "beanpilot", "index.bean")))
	if strings.Count(index, "include \"transactions/2026/12.bean\"") != 1 {
		t.Fatalf("index.bean:\n%s", index)
	}
	month := string(mustRead(t, filepath.Join(dir, "beanpilot", "transactions", "2026", "12.bean")))
	if strings.Count(month, "\"Cafe\" \"Lunch\"") != 2 {
		t.Fatalf("month file:\n%s", month)
	}
	if _, err := os.Stat(filepath.Join(dir, "transactions")); !os.IsNotExist(err) {
		t.Fatalf("a root transactions directory was created: %v", err)
	}
}

func TestAppendTransactionToAppLaidOutLedgerKeepsRootLayout(t *testing.T) {
	main := "option \"operating_currency\" \"CNY\"\n1970-01-01 commodity CNY\n1970-01-01 open Assets:Cash CNY\n1970-01-01 open Expenses:Food CNY\ninclude \"transactions/2026/11.bean\"\n"
	dir, writer := layoutTestWriter(t, map[string]string{
		"main.bean": main, "transactions/2026/11.bean": "; 2026-11 交易记录\n",
	})

	if err := writer.AppendBeanText("2026-12-03", layoutTestTransaction); err != nil {
		t.Fatal(err)
	}

	if got := string(mustRead(t, filepath.Join(dir, "main.bean"))); got != main+"include \"transactions/2026/12.bean\"\n" {
		t.Fatalf("main.bean:\n%s", got)
	}
	if month := string(mustRead(t, filepath.Join(dir, "transactions", "2026", "12.bean"))); !strings.Contains(month, "\"Cafe\" \"Lunch\"") {
		t.Fatalf("month file:\n%s", month)
	}
	if _, err := os.Stat(filepath.Join(dir, ManagedSubtreeDir)); !os.IsNotExist(err) {
		t.Fatalf("a subtree was created for an app-laid-out ledger: %v", err)
	}
}

func TestAccountUpdateEditsTheFileThatOpensIt(t *testing.T) {
	userAccounts := "1970-01-01 commodity CNY\n1970-01-01 open Assets:Cash CNY\n"
	dir, writer := layoutTestWriter(t, map[string]string{
		"main.bean": "include \"books/accounts.bean\"\n", "books/accounts.bean": userAccounts,
	})

	if _, err := writer.ApplyAccountOperations([]AccountOperation{{Kind: "update", Date: "2026-12-03", Account: "Assets:Cash", Alias: "现金"}}); err != nil {
		t.Fatal(err)
	}

	if got := string(mustRead(t, filepath.Join(dir, "books", "accounts.bean"))); !strings.Contains(got, "1970-01-01 open Assets:Cash CNY\n  alias: \"现金\"") {
		t.Fatalf("books/accounts.bean:\n%s", got)
	}
	// Nothing was added, so the subtree is not started.
	if got := string(mustRead(t, filepath.Join(dir, "main.bean"))); got != "include \"books/accounts.bean\"\n" {
		t.Fatalf("main.bean:\n%s", got)
	}
	if _, err := os.Stat(filepath.Join(dir, ManagedSubtreeDir)); !os.IsNotExist(err) {
		t.Fatalf("an update alone created the subtree: %v", err)
	}
}

func TestImportDocumentsUnderTheSubtreeAreListed(t *testing.T) {
	for path, want := range map[string]string{
		"transactions/2026/documents/imports/a.csv":           "2026",
		"beanpilot/transactions/2025/documents/imports/b.csv": "2025",
	} {
		if year, ok := importDocumentYear(path); !ok || year != want {
			t.Errorf("importDocumentYear(%q) = %q, %v", path, year, ok)
		}
	}
	for _, path := range []string{"beanpilot/documents/imports/a.csv", "other/transactions/2026/documents/imports/a.csv", "transactions/20x6/documents/imports/a.csv"} {
		if _, ok := importDocumentYear(path); ok {
			t.Errorf("importDocumentYear(%q) accepted", path)
		}
	}

	dir := t.TempDir()
	mustWrite(t, filepath.Join(dir, "beanpilot", "transactions", "2026", "documents", "imports", "2026-11-01_2026-11-30-alipay.csv"), "x")
	mustWrite(t, filepath.Join(dir, "transactions", "2025", "documents", "imports", "2025-01-01_2025-01-31-wechat.xlsx"), "y")
	server := &Server{cfg: Config{LedgerRoot: dir}}
	documents, err := server.listImportDocuments(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	paths := []string{}
	for _, document := range documents {
		paths = append(paths, document.Path)
	}
	if got := strings.Join(paths, ","); !strings.Contains(got, "beanpilot/transactions/2026/documents/imports/2026-11-01_2026-11-30-alipay.csv") || !strings.Contains(got, "transactions/2025/documents/imports/2025-01-01_2025-01-31-wechat.xlsx") {
		t.Fatalf("documents: %s", got)
	}
}

func TestImportedBillOfUserLedgerGoesToSubtree(t *testing.T) {
	userMain := "option \"operating_currency\" \"CNY\"\n1970-01-01 commodity CNY\n1970-01-01 open Assets:Cash CNY\n1970-01-01 open Expenses:Food CNY\n"
	dir, writer := layoutTestWriter(t, map[string]string{"main.bean": userMain})
	cfg := writer.cfg
	server := &Server{cfg: cfg, cache: NewLedgerCache(cfg), writer: writer}
	sourceFile := filepath.Join(t.TempDir(), "statement.csv")
	mustWrite(t, sourceFile, "date,payee,amount\n2026-06-01,Shop,8.00\n")
	beanText := "2026-06-01 * \"Shop\" \"Snack\"\n  Expenses:Food  8.00 CNY\n  Assets:Cash  -8.00 CNY"

	written, err := server.writeImportedBeanFile(
		importOutputPath(cfg, "2026-06-01", "2026-06-02", "alipay", "id1"), transactionFileForDate(cfg, "2026-06-01"), beanText, "alipay",
		"2026-06-01", "2026-06-02", sourceFile, importDocumentPath(cfg, "2026-06-01", "2026-06-02", "alipay", "statement.csv", "id1"), "Assets:Cash", "id1")
	if err != nil {
		t.Fatal(err)
	}

	sub := filepath.Join(dir, ManagedSubtreeDir, "transactions", "2026")
	if written.OutputFile != filepath.Join(sub, "imports", "2026-06-01_2026-06-02-alipay-id1.bean") ||
		written.MonthFile != filepath.Join(sub, "06.bean") ||
		written.DocumentFile != filepath.Join(sub, "documents", "imports", "2026-06-01_2026-06-02-alipay-id1.csv") {
		t.Fatalf("written=%#v", written)
	}
	if month := string(mustRead(t, written.MonthFile)); !strings.Contains(month, "include \"imports/2026-06-01_2026-06-02-alipay-id1.bean\"") {
		t.Fatalf("month file:\n%s", month)
	}
	if got := string(mustRead(t, filepath.Join(dir, "main.bean"))); got != userMain+"include \"beanpilot/index.bean\"\n" {
		t.Fatalf("main.bean:\n%s", got)
	}
	if exists, err := server.importCommitExists(t.Context(), importOutputPath(cfg, "2026-06-01", "2026-06-02", "alipay", "id1"), "id1"); err != nil || !exists {
		t.Fatalf("the predicted output path does not find the commit: %v %v", exists, err)
	}
}

func TestAccountIconIsWrittenBesideTheAlias(t *testing.T) {
	dir, writer := layoutTestWriter(t, map[string]string{
		"main.bean":           "include \"books/accounts.bean\"\n",
		"books/accounts.bean": "1970-01-01 open Expenses:Food:Coffee\n  alias: \"咖啡\"\n\n1970-01-01 open Expenses:Food:Coffee:Beans\n",
	})
	operation := AccountOperation{Kind: "update", Date: "2026-12-03", Account: "Expenses:Food:Coffee", Alias: "咖啡奶茶", Icon: "cup.and.saucer.fill"}
	for range 2 {
		if _, err := writer.ApplyAccountOperations([]AccountOperation{operation}); err != nil {
			t.Fatal(err)
		}
	}
	want := "1970-01-01 open Expenses:Food:Coffee\n  alias: \"咖啡奶茶\"\n  icon: \"cup.and.saucer.fill\"\n\n1970-01-01 open Expenses:Food:Coffee:Beans\n"
	if got := string(mustRead(t, filepath.Join(dir, "books", "accounts.bean"))); got != want {
		t.Fatalf("books/accounts.bean:\n%s", got)
	}
	if err := (AccountOperation{Kind: "update", Date: "2026-12-03", Account: "Expenses:Food", Icon: "a\"\nb"}).Validate(); err == nil {
		t.Fatal("an icon that is not a symbol name was accepted")
	}
}

func TestEnableRemovesTheCloseWhereItIsWritten(t *testing.T) {
	dir, writer := layoutTestWriter(t, map[string]string{
		"main.bean":           "include \"books/accounts.bean\"\ninclude \"books/closed.bean\"\n",
		"books/accounts.bean": "1970-01-01 open Expenses:Gym\n1970-01-01 open Expenses:Gym:Coach\n",
		"books/closed.bean":   "2026-01-01 close Expenses:Gym\n  note: \"moved\"\n2026-01-01 close Expenses:Gym:Coach\n",
	})
	enable := []AccountOperation{{Kind: "enable", Date: "2026-12-03", Account: "Expenses:Gym"}}
	if _, err := writer.ApplyAccountOperations(enable); err != nil {
		t.Fatal(err)
	}
	if got := string(mustRead(t, filepath.Join(dir, "books", "closed.bean"))); got != "2026-01-01 close Expenses:Gym:Coach\n" {
		t.Fatalf("books/closed.bean:\n%s", got)
	}
	if _, err := writer.ApplyAccountOperations(enable); err == nil {
		t.Fatal("an open account was enabled again")
	}
}
