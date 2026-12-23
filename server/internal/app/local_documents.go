package app

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

// Native GET /api/ledger/documents: every canonical Document entry with the
// transactions that share a link with it. The caller supplies a committed
// snapshot. Sizes, missing files and files no entry names are the client's to
// find, since only the generation's tree has them.

type localDocuments struct {
	Documents []localDocument `json:"documents"`
	// Roots are the ledger-relative folders of the entry file's
	// `option "documents"` lines, which Beancount searches by itself.
	Roots []string `json:"roots"`
	// Accounts the ledger opens: discovery skips the folders of any other.
	Accounts []string `json:"accounts"`
}

type localDocument struct {
	Date    string   `json:"date"`
	Account string   `json:"account"`
	Path    string   `json:"path"`
	Tags    []string `json:"tags"`
	Links   []string `json:"links"`
	// Null for a file `option "documents"` found: it has no directive.
	SourceFile   *string                    `json:"sourceFile"`
	SourceLine   *int                       `json:"sourceLine"`
	Transactions []localDocumentTransaction `json:"transactions"`
}

type localDocumentTransaction struct {
	Source    TransactionSource `json:"source"`
	Date      string            `json:"date"`
	Payee     string            `json:"payee"`
	Narration string            `json:"narration"`
}

var (
	// The runtime exports a document's path as absolute. A cached or promoted
	// model carries the tree it was exported from, which may be a stage, an assistant draft or an
	// earlier app container, so the path is cut at its own workspace directory.
	localWorkspacePathRe   = regexp.MustCompile(`^.*?/(?:generations|staging|agent)/[^/]+/workspace/`)
	localDocumentsOptionRe = regexp.MustCompile(`(?m)^option[ \t]+"documents"[ \t]+"([^"\r\n]+)"`)
)

func localDocumentsResponse(cfg Config, snapshot *LedgerSnapshot, query map[string]string) (int, json.RawMessage, error) {
	if len(query) != 0 {
		return http.StatusBadRequest, nil, errors.New("unsupported documents query parameter")
	}
	if snapshot == nil {
		return http.StatusInternalServerError, nil, errors.New("missing documents snapshot")
	}
	result := localDocuments{Documents: []localDocument{}, Accounts: []string{}}
	linked := map[string][]int{}
	for _, entry := range snapshot.BeanEntries {
		if entry.Kind != "document" {
			continue
		}
		path, ok := localDocumentPath(cfg.LedgerRoot, entry.Filename)
		if !ok {
			continue
		}
		document := localDocument{Date: entry.Date, Account: entry.Account, Path: path,
			Tags: append([]string{}, entry.Tags...), Links: append([]string{}, entry.Links...),
			Transactions: []localDocumentTransaction{}}
		if entry.File != "" && entry.Line > 0 {
			file, line := ledgerRelativeSourcePath(cfg, entry.File), entry.Line
			document.SourceFile, document.SourceLine = &file, &line
		}
		result.Documents = append(result.Documents, document)
	}
	sort.SliceStable(result.Documents, func(i, j int) bool {
		if result.Documents[i].Date != result.Documents[j].Date {
			return result.Documents[i].Date > result.Documents[j].Date
		}
		return result.Documents[i].Path < result.Documents[j].Path
	})
	for index, document := range result.Documents {
		for _, link := range document.Links {
			linked[link] = append(linked[link], index)
		}
	}
	if len(linked) > 0 {
		transactions := snapshotTransactionsDesc(snapshot)
		for index := 0; index < transactions.Len(); index++ {
			transaction := transactions.At(index)
			seen := map[int]bool{}
			for _, link := range transaction.Links {
				for _, document := range linked[link] {
					if seen[document] {
						continue
					}
					seen[document] = true
					source := transaction.Source
					source.File = ledgerRelativeSourcePath(cfg, source.File)
					result.Documents[document].Transactions = append(result.Documents[document].Transactions,
						localDocumentTransaction{Source: source, Date: transaction.Date,
							Payee: transaction.Payee, Narration: transaction.Narration})
				}
			}
		}
	}
	for _, account := range snapshot.Accounts {
		result.Accounts = append(result.Accounts, account.Account)
	}
	roots, err := localDocumentRoots(cfg)
	if err != nil {
		return http.StatusInternalServerError, nil, errors.New("cannot read the ledger entry file")
	}
	result.Roots = roots
	raw, err := json.Marshal(result)
	return http.StatusOK, raw, err
}

// localDocumentPath is an exported document path relative to the ledger root.
func localDocumentPath(root, file string) (string, bool) {
	file = filepath.ToSlash(file)
	if match := localWorkspacePathRe.FindString(file); match != "" {
		file = file[len(match):]
	} else {
		file = strings.TrimPrefix(file, filepath.ToSlash(root)+"/")
	}
	file = filepath.ToSlash(filepath.Clean(file))
	if file == "." || file == ".." || strings.HasPrefix(file, "../") || strings.HasPrefix(file, "/") {
		return "", false
	}
	return file, true
}

// Beancount takes this option from the top-level file only, relative to it.
func localDocumentRoots(cfg Config) ([]string, error) {
	entry := mainBeanPath(cfg)
	text, err := os.ReadFile(entry)
	if err != nil {
		return nil, err
	}
	roots := []string{}
	for _, match := range localDocumentsOptionRe.FindAllSubmatch(text, -1) {
		folder := filepath.FromSlash(string(match[1]))
		if filepath.IsAbs(folder) {
			continue
		}
		relative, err := filepath.Rel(cfg.LedgerRoot, filepath.Join(filepath.Dir(entry), folder))
		if err != nil || relative == ".." || strings.HasPrefix(relative, ".."+string(filepath.Separator)) {
			continue
		}
		roots = append(roots, filepath.ToSlash(relative))
	}
	return roots, nil
}
