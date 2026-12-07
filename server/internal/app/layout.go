package app

import (
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// ManagedSubtreeDir holds everything the app writes into a ledger whose tree
// the user laid out themselves: new transactions, accounts, imported bills
// and their originals. The entry file gains one include of its index and is
// otherwise left alone, so the user's own structure stays as it was.
const ManagedSubtreeDir = "beanpilot"

const managedIndexName = "index.bean"

// legacyMonthIncludeRe matches the include the app has always added to the
// entry file for a month of transactions. An entry file carrying one is a
// ledger the app already lays out at its root, and keeps doing so.
var legacyMonthIncludeRe = regexp.MustCompile(`(?m)^[ \t]*include[ \t]+"transactions/\d{4}/\d{2}\.bean"[ \t]*\r?$`)

// AppLayoutDir is the directory, relative to the ledger root, that the app
// writes under for a ledger with this entry file: "" for a ledger laid out
// the app's way at its root, ManagedSubtreeDir for any other.
func AppLayoutDir(entryText []byte) string {
	if legacyMonthIncludeRe.Match(entryText) {
		return ""
	}
	return ManagedSubtreeDir
}

// AppLayoutPath places a path the app writes, relative to the ledger root and
// spelled for a root layout (transactions/2026/12.bean), in the layout of the
// ledger with this entry file.
func AppLayoutPath(entryText []byte, rel string) string {
	if dir := AppLayoutDir(entryText); dir != "" {
		return dir + "/" + rel
	}
	return rel
}

// ledgerLayout is where one write transaction puts the files the app adds.
type ledgerLayout struct {
	cfg     Config
	managed bool
}

func (w *LedgerWriter) layout(tx *LedgerWriteTransaction) (ledgerLayout, error) {
	text, err := tx.ReadFile(mainBeanPath(w.cfg))
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return ledgerLayout{}, err
	}
	return ledgerLayout{cfg: w.cfg, managed: AppLayoutDir(text) != ""}, nil
}

func (l ledgerLayout) root() string {
	if l.managed {
		return filepath.Join(l.cfg.LedgerRoot, ManagedSubtreeDir)
	}
	return l.cfg.LedgerRoot
}

// place moves a path computed for a root layout under the ledger's layout.
func (l ledgerLayout) place(file string) string {
	if !l.managed || file == "" {
		return file
	}
	rel, err := filepath.Rel(l.cfg.LedgerRoot, file)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return file
	}
	return filepath.Join(l.root(), rel)
}

func (l ledgerLayout) monthFile(date string) string {
	return l.place(transactionFileForDate(l.cfg, date))
}

func (l ledgerLayout) accountsFile() string {
	return filepath.Join(l.root(), "accounts.bean")
}

// includeParent is the file that includes what the app adds: the entry file
// for a root layout, the subtree's index otherwise.
func (l ledgerLayout) includeParent() string {
	if l.managed {
		return filepath.Join(l.root(), managedIndexName)
	}
	return mainBeanPath(l.cfg)
}

// include makes file reachable from the entry file: listed in the include
// parent, which a managed layout first creates and includes from the entry.
func (l ledgerLayout) include(tx *LedgerWriteTransaction, file string) error {
	parent := l.includeParent()
	if l.managed {
		exists, err := tx.Exists(parent)
		if err != nil {
			return err
		}
		if !exists {
			header := "; BeanPilot 写入的交易、账户和导入账单都在这个目录里。\n; 入口文件只 include 这一个文件，其余结构保持你自己的。\n"
			if err := tx.WriteFile(parent, []byte(header), 0o644); err != nil {
				return err
			}
		}
		if err := ensureIncludeLine(tx, mainBeanPath(l.cfg), parent); err != nil {
			return err
		}
	}
	return ensureIncludeLine(tx, parent, file)
}

// ensureIncludeLine appends an include of file to parent unless it has one.
func ensureIncludeLine(tx *LedgerWriteTransaction, parent, file string) error {
	if err := tx.Snapshot(parent); err != nil {
		return err
	}
	line := includeLineRelative(parent, file)
	before, err := tx.ReadFile(parent)
	if err != nil {
		return err
	}
	for _, existing := range strings.Split(string(before), "\n") {
		if strings.TrimSpace(existing) == line {
			return nil
		}
	}
	sep := ""
	if len(before) > 0 && !strings.HasSuffix(string(before), "\n") {
		sep = "\n"
	}
	return tx.WriteFile(parent, []byte(string(before)+sep+line+"\n"), 0o644)
}
