package app

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"mime/multipart"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"

	"golang.org/x/sync/singleflight"
)

type ImportEntry struct {
	ID              string               `json:"id"`
	Date            string               `json:"date"`
	Flag            string               `json:"flag"`
	Payee           string               `json:"payee"`
	Narration       string               `json:"narration"`
	Source          string               `json:"source,omitempty"`
	OrderID         string               `json:"orderId,omitempty"`
	MerchantID      string               `json:"merchantId,omitempty"`
	PayTime         string               `json:"payTime,omitempty"`
	Method          string               `json:"method,omitempty"`
	TxType          string               `json:"txType,omitempty"`
	Status          string               `json:"status,omitempty"`
	Type            string               `json:"type,omitempty"`
	CategoryAccount string               `json:"categoryAccount"`
	FundingAccount  string               `json:"fundingAccount"`
	Amount          float64              `json:"amount"`
	Currency        string               `json:"currency"`
	Tags            []string             `json:"tags,omitempty"`
	Metadata        map[string]string    `json:"metadata"`
	Postings        []EntryPosting       `json:"postings"`
	DuplicateHint   *ImportDuplicateHint `json:"duplicateHint,omitempty"`
	importHints
}

type importProviderConfig struct {
	Config        string
	Output        string
	Extensions    []string
	Label         string
	Detail        string
	DEGProviderID string
}

type providerDetection struct {
	Provider   string `json:"provider"`
	Reason     string `json:"reason"`
	Confidence string `json:"confidence"`
}

type importMeta struct {
	Provider           string            `json:"provider"`
	OriginalFilename   string            `json:"originalFilename"`
	InputFilename      string            `json:"inputFilename,omitempty"`
	InputFile          string            `json:"inputFile"`
	InputFileKey       string            `json:"inputFileKey,omitempty"`
	DocumentFile       string            `json:"documentFile,omitempty"`
	DocumentFileKey    string            `json:"documentFileKey,omitempty"`
	GeneratedFileKey   string            `json:"generatedFileKey,omitempty"`
	DedupedFileKey     string            `json:"dedupedFileKey,omitempty"`
	ProviderDetection  providerDetection `json:"providerDetection"`
	StatementHash      string            `json:"statementHash"`
	DateStart          string            `json:"dateStart,omitempty"`
	DateEnd            string            `json:"dateEnd,omitempty"`
	ExpectedEntryCount *int              `json:"expectedEntryCount,omitempty"`
	// Table is the choice of columns to remember when the import is written.
	Table *rememberedTable `json:"table,omitempty"`
}

type preparedImportInput struct {
	Generation       *importGenerationSummary
	InputFile        string
	Warnings         []string
	RawRowCount      int
	FilteredRowCount int
	// StatementRowCount is how many rows the parser must read from InputFile,
	// when preparing it counted them.
	StatementRowCount int
	PrefilterSkipped  int
	DateStart         string
	DateEnd           string
	// Table is a choice of columns to remember with the import.
	Table *rememberedTable
}

type beanSummary struct {
	CandidateCount int
	DateStart      string
	DateEnd        string
}

type ImportDocument struct {
	Path      string `json:"path"`
	Name      string `json:"name"`
	Year      string `json:"year"`
	Ext       string `json:"ext"`
	Provider  string `json:"provider,omitempty"`
	DateStart string `json:"dateStart,omitempty"`
	DateEnd   string `json:"dateEnd,omitempty"`
	Size      int64  `json:"size"`
	ModTime   string `json:"modTime"`
}

type importUpload struct {
	Filename string
	Content  []byte
	// TableColumns is the user's choice for a table seen for the first time.
	TableColumns *tableColumns
}

func (s *Server) createImportPreview(ctx context.Context, providerOverride string, alipayFundRounding bool, archivePassword string, header *multipart.FileHeader, originalHeader *multipart.FileHeader, columns *tableColumns) (ginH, error) {
	input, err := importUploadFromMultipart(header)
	if err != nil {
		return nil, err
	}
	input.TableColumns = columns
	var original *importUpload
	if originalHeader != nil {
		value, err := importUploadFromMultipart(originalHeader)
		if err != nil {
			return nil, err
		}
		original = &value
	}
	if strings.EqualFold(filepath.Ext(input.Filename), ".zip") {
		passwordCandidates, err := manualImportZipPasswordCandidates(archivePassword, s.cfg.GmailZipPasswords)
		if err != nil {
			return nil, err
		}
		timeoutSeconds := s.cfg.GmailZipTimeoutSeconds
		if timeoutSeconds <= 0 {
			timeoutSeconds = 20
		}
		zipContext, cancel := context.WithTimeout(ctx, time.Duration(timeoutSeconds)*time.Second)
		extracted, _, err := s.extractImportZIP(zipContext, input.Content, passwordCandidates)
		cancel()
		if err != nil {
			return nil, err
		}
		if original == nil {
			archive := input
			original = &archive
		}
		input = extracted
	}
	return s.createImportPreviewFromUploads(ctx, providerOverride, alipayFundRounding, input, original)
}

func manualImportZipPasswordCandidates(provided string, configured []string) ([]string, error) {
	if len([]byte(provided)) > 256 {
		return nil, errors.New("压缩包密码超过 256 字节")
	}
	candidates := make([]string, 0, len(configured)+1)
	if provided != "" {
		candidates = append(candidates, provided)
	}
	for _, candidate := range configured {
		if candidate != "" && candidate != provided {
			candidates = append(candidates, candidate)
		}
	}
	return candidates, nil
}

func importUploadFromMultipart(header *multipart.FileHeader) (importUpload, error) {
	if header == nil {
		return importUpload{}, errors.New("账单文件不能为空")
	}
	if header.Size > 10*1024*1024 {
		return importUpload{}, errors.New("账单文件超过 10MB")
	}
	content, err := readMultipartFile(header)
	if err != nil {
		return importUpload{}, err
	}
	return importUpload{Filename: header.Filename, Content: content}, nil
}

func (s *Server) createImportPreviewFromUploads(ctx context.Context, providerOverride string, alipayFundRounding bool, input importUpload, original *importUpload) (result ginH, resultErr error) {
	return s.createImportPreviewFromUploadsWithID(ctx, randomID(), providerOverride, alipayFundRounding, input, original)
}

func (s *Server) createImportPreviewFromUploadsWithID(ctx context.Context, importID, providerOverride string, alipayFundRounding bool, input importUpload, original *importUpload) (result ginH, resultErr error) {
	if !regexp.MustCompile(`^[a-zA-Z0-9_-]+$`).MatchString(importID) {
		return nil, errors.New("导入 ID 无效")
	}
	defer os.RemoveAll(importRuntimeDir(s.cfg, importID))
	defer func() {
		if resultErr != nil {
			_ = s.cleanupImportRuntime(context.Background(), importID)
		}
	}()
	upload, err := s.saveImportUpload(ctx, input, original, providerOverride, importID)
	if err != nil {
		return nil, err
	}
	importer, err := s.ensureImportRequirements(upload.Provider)
	if err != nil {
		return nil, err
	}

	generatedFile := previewPath(s.cfg, importID, importer.ProviderConfig().Output)
	dedupedFile := previewPath(s.cfg, importID, upload.Provider+"-preview-deduped.bean")
	inputFilename := upload.InputFilename
	if inputFilename == "" {
		inputFilename = upload.OriginalFilename
	}
	prepared, err := importer.Prepare(s, importFileInput{InputFile: upload.InputFile, OriginalFilename: inputFilename, ImportID: importID, TableColumns: input.TableColumns})
	if err != nil {
		return nil, err
	}
	if err := importer.Generate(ctx, s, prepared, generatedFile); err != nil {
		return nil, err
	}
	prepared.Warnings = append(prepared.Warnings, prepared.Generation.Warnings...)
	upload.Table = prepared.Table
	rawGeneratedBean, err := os.ReadFile(generatedFile)
	if err != nil {
		return nil, err
	}
	generatedKey, err := s.putImportFile(ctx, importID, "generated", rawGeneratedBean)
	if err != nil {
		return nil, err
	}
	upload.GeneratedFileKey = generatedKey
	sourceAnalysis, sourceWarnings := importer.AnalyzeSource(s, prepared, string(rawGeneratedBean))
	prepared.Warnings = append(prepared.Warnings, sourceWarnings...)
	generatedBean := transactionOnlyBeanText(string(rawGeneratedBean))
	generatedSummary := parseBeanSummary(generatedBean)
	if generatedSummary.CandidateCount == 0 && prepared.RawRowCount == 0 && sourceAnalysis.RawRowCount == 0 && prepared.Generation.ParsedCount == 0 {
		return nil, fmt.Errorf("没有从这份文件里读到任何交易（按%s解析）。请确认文件是该渠道导出的原始账单，或手动指定渠道再试", importer.ProviderLabel())
	}
	dedupInputBean, dedupInputFile := generatedBean, generatedFile
	postDateMatch := postDateMatchResult{}
	if upload.Provider == "hsbchk-credit" && generatedSummary.CandidateCount > 0 {
		snapshot, err := s.ledgerSnapshotLite(ctx)
		if err != nil {
			return nil, err
		}
		postDateMatch, err = matchImportPostDates(snapshot.Transactions, generatedBean)
		if err != nil {
			return nil, err
		}
		if len(postDateMatch.Fills) > 0 {
			dedupInputBean = strings.Join(postDateMatch.Kept, "\n\n")
			dedupInputFile = previewPath(s.cfg, importID, upload.Provider+"-preview-unmatched.bean")
			if err := os.WriteFile(dedupInputFile, []byte(dedupInputBean+"\n"), 0o600); err != nil {
				return nil, err
			}
		}
		if err := s.savePostDateMatch(ctx, importID, postDateMatch); err != nil {
			return nil, err
		}
	}
	dedupReport := ""
	_, filteredForDedup := importer.RowCounts(prepared, sourceAnalysis)
	if generatedSummary.CandidateCount == 0 && prepared.RawRowCount > 0 && filteredForDedup == 0 {
		dedupReport = "过滤后没有候选交易，已跳过去重。"
		if err := os.WriteFile(dedupedFile, []byte(""), 0o600); err != nil {
			return nil, err
		}
	} else if len(postDateMatch.Fills) > 0 && len(postDateMatch.Kept) == 0 {
		dedupReport = "所有交易都已匹配到已有分录，只补写记账日。"
		if err := os.WriteFile(dedupedFile, []byte(""), 0o600); err != nil {
			return nil, err
		}
	} else if githubAPIEnabled(s.cfg) || s.cfg.localTransport {
		dedupedBean, skipped, err := s.dedupGeneratedBeanWithReadModel(ctx, dedupInputBean, upload.StatementHash)
		if err != nil {
			return nil, err
		}
		dedupReport = fmt.Sprintf("账本快照去重：生成 %d 条，跳过 %d 条已存在，待写入 %d 条。", generatedSummary.CandidateCount, skipped+len(postDateMatch.Fills), generatedSummary.CandidateCount-skipped-len(postDateMatch.Fills))
		if err := os.WriteFile(dedupedFile, []byte(dedupedBean), 0o600); err != nil {
			return nil, err
		}
	} else {
		dedupReport, err = s.runDedup(importer, dedupInputFile, "", alipayFundRounding, true)
		if err != nil {
			return nil, err
		}
		if err := s.runDedupToFile(importer, dedupInputFile, dedupedFile, alipayFundRounding); err != nil {
			return nil, err
		}
	}
	dedupedRaw := []byte{}
	if raw, err := os.ReadFile(dedupedFile); err == nil {
		dedupedRaw = raw
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	dedupedKey, err := s.putImportFile(ctx, importID, "deduped", dedupedRaw)
	if err != nil {
		return nil, err
	}
	upload.DedupedFileKey = dedupedKey

	dedupedBean := transactionOnlyBeanText(string(dedupedRaw))
	entries, err := parsePreviewEntries(dedupedBean)
	if err != nil {
		return nil, err
	}
	importer.DecorateEntries(upload, entries)
	decoratePostDateHints(entries, postDateMatch.Hints)
	summary := parseBeanSummary(dedupedBean)
	skippedDuplicateCount := generatedSummary.CandidateCount - summary.CandidateCount - len(postDateMatch.Fills)
	if skippedDuplicateCount < 0 {
		skippedDuplicateCount = 0
	}
	warnings := append([]string{}, prepared.Warnings...)
	if githubAPIEnabled(s.cfg) {
		warnings = append(warnings, "GitHub API 写入模式使用 Postgres 读模型做预览去重；提交后等待本地 worker 索引更新。")
	}
	if summary.CandidateCount == 0 && len(postDateMatch.Fills) == 0 {
		warnings = append(warnings, "去重后没有发现可写入的新交易。")
	}
	if warning := postDateMatchWarning(postDateMatch); warning != "" {
		warnings = append(warnings, warning)
	}
	if !strings.Contains(generatedBean, "orderId") {
		warnings = append(warnings, "生成结果中没有发现 orderId，将只能使用 fallback 去重。")
	}
	if snapshot, err := s.ledgerSnapshotLite(ctx); err != nil {
		return nil, err
	} else if warning := missingImportAccountsWarning(entries, snapshot.Accounts); warning != "" {
		warnings = append(warnings, warning)
	}
	providerWarnings, err := importer.PreviewWarnings(prepared, sourceAnalysis, generatedSummary, summary, generatedBean)
	if err != nil {
		return nil, err
	}
	warnings = append(warnings, providerWarnings...)
	dateStart := valueOr(summary.DateStart, prepared.DateStart)
	dateEnd := valueOr(summary.DateEnd, prepared.DateEnd)
	expected := len(entries)
	upload.ExpectedEntryCount = &expected
	upload.DateStart = dateStart
	upload.DateEnd = dateEnd
	if err := s.writeImportMeta(ctx, importID, upload); err != nil {
		return nil, err
	}
	accountOptions, err := s.importAccountOptions()
	if err != nil {
		return nil, err
	}
	rawRowCount, filteredRowCount := importer.RowCounts(prepared, sourceAnalysis)
	result = ginH{
		"importId":              importID,
		"provider":              upload.Provider,
		"providerDetection":     upload.ProviderDetection,
		"originalFilename":      upload.OriginalFilename,
		"generatedBean":         generatedBean,
		"dedupReport":           dedupReport,
		"entries":               entries,
		"accountOptions":        accountOptions,
		"candidateCount":        summary.CandidateCount,
		"rawRowCount":           rawRowCount,
		"filteredRowCount":      filteredRowCount,
		"generatedCount":        generatedSummary.CandidateCount,
		"excludedRowCount":      rawRowCount - filteredRowCount,
		"skippedDuplicateCount": skippedDuplicateCount,
		"dateStart":             nullableString(dateStart),
		"dateEnd":               nullableString(dateEnd),
		"warnings":              warnings,
		"postDateFills":         postDateFillsOrEmpty(postDateMatch.Fills),
	}
	if err := s.writeImportPreview(ctx, importID, result); err != nil {
		return nil, err
	}
	return result, nil
}

func (s *Server) dedupGeneratedBeanWithReadModel(ctx context.Context, beanText, statementHash string) (string, int, error) {
	snapshot, err := s.ledgerSnapshotLite(ctx)
	if err != nil {
		return "", 0, err
	}
	return dedupImportBeanText(snapshot.Transactions, beanText, statementHash)
}

func dedupImportBeanText(existing []Transaction, beanText, statementHash string) (string, int, error) {
	result := ParseBeanLines(beanTextLines("<import-dedup>", beanText))
	if len(result.Errors) > 0 {
		return "", 0, result.Errors[0]
	}
	index := newImportDuplicateIndex(existing)
	kept := []string{}
	skipped := 0
	for _, entry := range result.Entries {
		if entry.Kind != "transaction" || len(entry.RawLines) == 0 {
			continue
		}
		if index.seenBeanEntry(entry, statementHash) {
			skipped++
			continue
		}
		kept = append(kept, strings.TrimRight(strings.Join(entry.RawLines, "\n"), "\n"))
	}
	return strings.TrimSpace(strings.Join(kept, "\n\n")), skipped, nil
}

type importDuplicateIndex struct {
	orderIDs            map[string]bool
	signatures          map[string]bool
	postingSignatures   map[string]bool
	statementSignatures map[string]bool
}

func newImportDuplicateIndex(existing []Transaction) importDuplicateIndex {
	index := importDuplicateIndex{
		orderIDs:            map[string]bool{},
		signatures:          map[string]bool{},
		postingSignatures:   map[string]bool{},
		statementSignatures: map[string]bool{},
	}
	for _, txn := range existing {
		if orderID := metadataString(txn.Metadata["orderId"]); orderID != "" {
			index.orderIDs[orderID] = true
		}
		signature := transactionDuplicateSignature(txn.Date, txn.Payee, txn.Narration, txn.Postings)
		if signature != "" {
			index.signatures[signature] = true
			if statementHash := metadataString(txn.Metadata["statementHash"]); statementHash != "" {
				index.statementSignatures[statementHash+"|"+signature] = true
			}
		}
		for _, signature := range importDuplicatePostingSignatures(txn.Date, txn.Postings) {
			index.postingSignatures[signature] = true
		}
	}
	return index
}

func (index importDuplicateIndex) seenBeanEntry(entry BeanEntry, fallbackStatementHash string) bool {
	if orderID := metadataString(entry.Metadata["orderId"]); orderID != "" && index.orderIDs[orderID] {
		return true
	}
	signature := beanEntryDuplicateSignature(entry)
	if signature == "" {
		return false
	}
	statementHash := metadataString(entry.Metadata["statementHash"])
	if statementHash == "" {
		statementHash = fallbackStatementHash
	}
	if statementHash != "" && index.statementSignatures[statementHash+"|"+signature] {
		return true
	}
	for _, postingSignature := range beanEntryDuplicatePostingSignatures(entry) {
		if index.postingSignatures[postingSignature] {
			return true
		}
	}
	return index.signatures[signature]
}

func beanEntryDuplicateSignature(entry BeanEntry) string {
	postings := make([]Posting, 0, len(entry.Postings))
	for _, posting := range entry.Postings {
		if posting.Account == "" {
			continue
		}
		postings = append(postings, Posting{Account: posting.Account, Amount: posting.Amount, Currency: posting.Currency})
	}
	return transactionDuplicateSignature(entry.Date, entry.Payee, entry.Narration, postings)
}

func transactionDuplicateSignature(date, payee, narration string, postings []Posting) string {
	if date == "" || len(postings) == 0 {
		return ""
	}
	parts := make([]string, 0, len(postings))
	for _, posting := range postings {
		if posting.Account == "" {
			continue
		}
		parts = append(parts, fmt.Sprintf("%s:%d:%s", posting.Account, posting.Amount, posting.Currency))
	}
	if len(parts) == 0 {
		return ""
	}
	sort.Strings(parts)
	return strings.Join([]string{date, strings.TrimSpace(payee), strings.TrimSpace(narration), strings.Join(parts, ",")}, "|")
}

func beanEntryDuplicatePostingSignatures(entry BeanEntry) []string {
	postings := make([]Posting, 0, len(entry.Postings))
	for _, posting := range entry.Postings {
		if posting.Account == "" {
			continue
		}
		postings = append(postings, Posting{Account: posting.Account, Amount: posting.Amount, Currency: posting.Currency})
	}
	return importDuplicatePostingSignatures(entry.Date, postings)
}

func importDuplicatePostingSignatures(date string, postings []Posting) []string {
	if date == "" {
		return nil
	}
	signatures := []string{}
	for _, posting := range postings {
		if !importDuplicateFundingAccount(posting.Account) || posting.Amount == 0 {
			continue
		}
		signatures = append(signatures, fmt.Sprintf("%s|%s|%d|%s", date, posting.Account, posting.Amount, posting.Currency))
	}
	sort.Strings(signatures)
	return signatures
}

func importDuplicateFundingAccount(account string) bool {
	return strings.HasPrefix(account, "Assets:") || strings.HasPrefix(account, "Liabilities:")
}

func (s *Server) commitImport(ctx context.Context, importID, provider string, entries []ImportEntry) (ginH, error) {
	return s.commitImportRequest(ctx, ImportCommitRequest{ImportID: importID, Provider: provider, Entries: entries})
}

func (s *Server) commitImportRequest(ctx context.Context, request ImportCommitRequest) (ginH, error) {
	importID, provider, entries := request.ImportID, request.Provider, request.Entries
	if _, err := s.ensureImportRequirements(provider); err != nil {
		return nil, err
	}
	meta, err := s.readImportMeta(ctx, importID)
	if err != nil {
		return nil, errors.New("找不到导入预览，请重新上传账单")
	}
	if meta.Provider != provider {
		return nil, errors.New("导入 provider 与预览不一致")
	}
	if err := s.materializeImportMetaFiles(ctx, importID, &meta); err != nil {
		return nil, err
	}
	defer os.RemoveAll(importRuntimeDir(s.cfg, importID))
	hash, err := fileSHA256(meta.InputFile)
	if err != nil {
		return nil, err
	}
	if meta.StatementHash != "" && hash != meta.StatementHash {
		return nil, errors.New("原始账单文件哈希与预览不一致，请重新上传账单")
	}
	if meta.ExpectedEntryCount != nil && len(entries) > *meta.ExpectedEntryCount {
		return nil, fmt.Errorf("待写入交易数量超过预览数量：预览 %d 条，提交 %d 条，请重新生成预览", *meta.ExpectedEntryCount, len(entries))
	}
	postDateMatch, err := s.loadPostDateMatch(ctx, importID)
	if err != nil {
		return nil, err
	}
	fills := selectPostDateFills(postDateMatch.Fills, request.ExcludedPostDateFills)
	entries, duplicates, err := s.dropLateDuplicates(ctx, meta, entries)
	if err != nil {
		return nil, err
	}
	beanText := ""
	summary := beanSummary{DateStart: meta.DateStart, DateEnd: meta.DateEnd}
	if len(entries) > 0 {
		var err error
		beanText, err = s.validateAndRenderImportEntries(entries)
		if err != nil {
			return nil, err
		}
		summary = parseBeanSummary(beanText)
	}
	if summary.DateStart == "" || summary.DateEnd == "" {
		return nil, errors.New("账单没有可归档的日期范围，请重新上传账单")
	}
	snapshot, err := s.ledgerSnapshot(ctx)
	if err != nil {
		return nil, err
	}
	accountSet := map[string]bool{}
	for _, account := range snapshot.Accounts {
		accountSet[account.Account] = true
	}
	remembered := request.RememberedAccounts
	for index := range remembered {
		remembered[index].Provider = provider
		if strings.TrimSpace(remembered[index].Method) == "" || !accountSet[remembered[index].Account] {
			return nil, fmt.Errorf("无法记住付款方式“%s”：账户不存在: %s", remembered[index].Method, remembered[index].Account)
		}
	}
	fallbackDocumentAccount := ""
	if len(entries) > 0 {
		fallbackDocumentAccount = entries[0].FundingAccount
		if fallbackDocumentAccount == "" && len(entries[0].Postings) > 0 {
			fallbackDocumentAccount = entries[0].Postings[len(entries[0].Postings)-1].Account
		}
	}
	outputFile := importOutputPath(s.cfg, summary.DateStart, summary.DateEnd, provider, importID)
	documentFile := importDocumentPath(s.cfg, summary.DateStart, summary.DateEnd, provider, meta.OriginalFilename, importID)
	monthFile := transactionFileForDate(s.cfg, summary.DateStart)
	documentAccount := s.providerDocumentAccount(provider, accountSet, fallbackDocumentAccount)
	sourceDocumentFile := meta.InputFile
	if meta.DocumentFile != "" {
		sourceDocumentFile = meta.DocumentFile
	}
	written, err := s.writeImportedBeanFileWithPostDates(outputFile, monthFile, beanText, provider, summary.DateStart, summary.DateEnd, sourceDocumentFile, documentFile, documentAccount, importID, fills, meta.StatementHash, func(tx *LedgerWriteTransaction, layout ledgerLayout) error {
		if err := s.rememberImportAccounts(tx, layout, remembered); err != nil {
			return err
		}
		if err := s.rememberTable(tx, layout, meta.Table); err != nil {
			return err
		}
		if placeholders := missingImportPlaceholders(entries, accountSet); placeholders != "" {
			return s.writer.appendToAccountsFile(tx, placeholders)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	result := ginH{"ok": true, "outputFile": written.OutputFile, "includeFile": written.MonthFile, "documentFile": written.DocumentFile, "count": summary.CandidateCount, "postDateFillCount": len(fills), "skippedDuplicateCount": duplicates, "beanText": beanText, "readModelPending": ledgerReadModelEnabled(s.cfg)}
	if written.GitSHA != "" {
		result["indexGitSHA"] = written.GitSHA
	}
	if err := s.cleanupImportRuntime(ctx, importID); err != nil {
		result["runtimeCleanupError"] = err.Error()
	}
	return result, nil
}

func (s *Server) listImportDocuments(ctx context.Context) ([]ImportDocument, error) {
	if githubAPIEnabled(s.cfg) {
		cfg := s.cfg
		key := githubImportDocumentsCacheKey(s.cfg)
		documents, generation, ok := s.importDocuments.lookup(key)
		if ok {
			s.metrics.observeCache(cacheGitHubImportDocs, cacheResultHit)
			return documents, nil
		}
		s.metrics.observeCache(cacheGitHubImportDocs, cacheResultMiss)
		request := s.importDocuments.refresh.DoChan(fmt.Sprintf("%x:%d", key, generation), func() (any, error) {
			if documents, _, ok := s.importDocuments.lookup(key); ok {
				return documents, nil
			}
			client, err := newGitHubLedgerClient(cfg)
			if err != nil {
				return nil, err
			}
			requestCtx, cancel := context.WithTimeout(context.Background(), githubImportDocumentsReadTimeout)
			defer cancel()
			documents, err := client.listImportDocuments(requestCtx)
			if err != nil {
				return nil, err
			}
			s.importDocuments.store(key, generation, documents)
			return documents, nil
		})
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case result := <-request:
			if result.Err != nil {
				return nil, result.Err
			}
			return append([]ImportDocument(nil), result.Val.([]ImportDocument)...), nil
		}
	}
	documents := []ImportDocument{}
	// Originals sit under transactions/ for a ledger laid out the app's way,
	// under the app's subtree for one the user laid out themselves.
	for _, root := range []string{transactionsDir(s.cfg), filepath.Join(s.cfg.LedgerRoot, ManagedSubtreeDir, "transactions")} {
		found, err := s.listLocalImportDocuments(root)
		if err != nil {
			return nil, err
		}
		documents = append(documents, found...)
	}
	sort.Slice(documents, func(i, j int) bool {
		if documents[i].ModTime == documents[j].ModTime {
			return documents[i].Path > documents[j].Path
		}
		return documents[i].ModTime > documents[j].ModTime
	})
	return documents, nil
}

func (s *Server) listLocalImportDocuments(root string) ([]ImportDocument, error) {
	documents := []ImportDocument{}
	entries, err := os.ReadDir(root)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return documents, nil
		}
		return nil, err
	}
	for _, yearEntry := range entries {
		if !yearEntry.IsDir() || !regexp.MustCompile(`^\d{4}$`).MatchString(yearEntry.Name()) {
			continue
		}
		dir := filepath.Join(root, yearEntry.Name(), "documents", "imports")
		files, err := os.ReadDir(dir)
		if err != nil {
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			return nil, err
		}
		for _, file := range files {
			if file.IsDir() {
				continue
			}
			info, err := file.Info()
			if err != nil {
				return nil, err
			}
			rel, err := filepath.Rel(s.cfg.LedgerRoot, filepath.Join(dir, file.Name()))
			if err != nil {
				return nil, err
			}
			document := importDocumentInfo(filepath.ToSlash(rel), yearEntry.Name(), info.Name(), info.Size(), info.ModTime())
			documents = append(documents, document)
		}
	}
	return documents, nil
}

const (
	githubImportDocumentsCacheTTL    = 30 * time.Second
	githubImportDocumentsReadTimeout = 10 * time.Second
)

type githubImportDocumentsCache struct {
	mu         sync.Mutex
	documents  []ImportDocument
	key        [sha256.Size]byte
	loadedAt   time.Time
	generation uint64
	refresh    singleflight.Group
}

func (c *githubImportDocumentsCache) lookup(key [sha256.Size]byte) ([]ImportDocument, uint64, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.key == key && !c.loadedAt.IsZero() && time.Since(c.loadedAt) < githubImportDocumentsCacheTTL {
		return append([]ImportDocument(nil), c.documents...), c.generation, true
	}
	return nil, c.generation, false
}

func (c *githubImportDocumentsCache) store(key [sha256.Size]byte, generation uint64, documents []ImportDocument) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.generation != generation {
		return
	}
	c.documents = append([]ImportDocument(nil), documents...)
	c.key = key
	c.loadedAt = time.Now()
}

func githubImportDocumentsCacheKey(cfg Config) [sha256.Size]byte {
	return sha256.Sum256([]byte(strings.Join([]string{
		cfg.LedgerStorage,
		cfg.LedgerGitHubAPIURL,
		cfg.LedgerGitHubOwner,
		cfg.LedgerGitHubRepo,
		cfg.LedgerGitBranch,
		cfg.LedgerGitHubToken,
	}, "\x00")))
}

func (s *Server) invalidateImportDocumentsCache() {
	s.importDocuments.mu.Lock()
	defer s.importDocuments.mu.Unlock()
	s.importDocuments.documents = nil
	s.importDocuments.key = [sha256.Size]byte{}
	s.importDocuments.loadedAt = time.Time{}
	s.importDocuments.generation++
}

func importDocumentInfo(path, year, name string, size int64, modTime time.Time) ImportDocument {
	document := ImportDocument{
		Path:    path,
		Name:    name,
		Year:    year,
		Ext:     strings.ToLower(filepath.Ext(name)),
		Size:    size,
		ModTime: modTime.Format(time.RFC3339),
	}
	base := strings.TrimSuffix(name, filepath.Ext(name))
	if before, after, ok := strings.Cut(base, "_"); ok {
		document.DateStart = before
		if len(after) > len("2006-01-02-") && after[10] == '-' {
			document.DateEnd = after[:10]
			providerPart := after[11:]
			providers := importProviderIDs()
			sort.Slice(providers, func(i, j int) bool { return len(providers[i]) > len(providers[j]) })
			for _, provider := range providers {
				if providerPart == provider || strings.HasPrefix(providerPart, provider+"-") {
					document.Provider = provider
					break
				}
			}
		}
	}
	return document
}

func cleanImportDocumentPath(cfg Config, rawPath string) (string, string, error) {
	path, err := cleanImportDocumentRel(rawPath)
	if err != nil {
		return "", "", err
	}
	full := filepath.Join(cfg.LedgerRoot, filepath.FromSlash(path))
	rel, err := filepath.Rel(cfg.LedgerRoot, full)
	if err != nil || strings.HasPrefix(rel, ".."+string(os.PathSeparator)) || rel == ".." || filepath.IsAbs(rel) {
		return "", "", errors.New("invalid import document path")
	}
	if githubAPIEnabled(cfg) {
		return path, full, nil
	}
	info, err := os.Stat(full)
	if err != nil {
		return "", "", err
	}
	if info.IsDir() {
		return "", "", errors.New("import document path is a directory")
	}
	return path, full, nil
}

// importDocumentYear is the year of an archived original's path,
// transactions/<year>/documents/imports/<name> with or without the app's
// subtree in front, and whether the path is one.
func importDocumentYear(path string) (string, bool) {
	parts := strings.Split(strings.TrimPrefix(path, ManagedSubtreeDir+"/"), "/")
	if len(parts) != 5 || parts[0] != "transactions" || !regexp.MustCompile(`^\d{4}$`).MatchString(parts[1]) || parts[2] != "documents" || parts[3] != "imports" || parts[4] == "" {
		return "", false
	}
	return parts[1], true
}

func cleanImportDocumentRel(rawPath string) (string, error) {
	trimmed := strings.TrimSpace(rawPath)
	if trimmed == "" {
		return "", errors.New("path is required")
	}
	if strings.Contains(trimmed, "\x00") || filepath.IsAbs(trimmed) {
		return "", errors.New("invalid import document path")
	}
	path := filepath.ToSlash(filepath.Clean(trimmed))
	if path == "." || strings.HasPrefix(path, "../") || strings.Contains(path, "/../") {
		return "", errors.New("invalid import document path")
	}
	if _, ok := importDocumentYear(path); !ok {
		return "", errors.New("path is outside import documents")
	}
	return path, nil
}

func (s *Server) saveImportUpload(ctx context.Context, input importUpload, original *importUpload, providerOverride, importID string) (importMeta, error) {
	if len(input.Content) > 10*1024*1024 {
		return importMeta{}, errors.New("账单文件超过 10MB")
	}
	originalName := input.Filename
	if strings.TrimSpace(originalName) == "" {
		originalName = "bill"
	}
	ext := strings.ToLower(filepath.Ext(originalName))
	content := input.Content
	detection, err := s.detectImport(originalName, content, providerOverride, input.TableColumns)
	if err != nil {
		return importMeta{}, err
	}
	cfg, ok := s.importerRegistry().Config(detection.Provider)
	if !ok {
		return importMeta{}, fmt.Errorf("provider must be %s", strings.Join(s.importerRegistry().IDs(), ", "))
	}
	if !stringIn(ext, cfg.Extensions) {
		return importMeta{}, fmt.Errorf("%s账单文件类型不正确，应为 %s", cfg.Label, strings.Join(cfg.Extensions, "/"))
	}
	dir := importRuntimeDir(s.cfg, importID)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return importMeta{}, err
	}
	inputFile := filepath.Join(dir, "original"+ext)
	inputFileKey, err := s.putImportFile(ctx, importID, "original", content)
	if err != nil {
		return importMeta{}, err
	}
	if err := os.WriteFile(inputFile, content, 0o600); err != nil {
		return importMeta{}, err
	}
	meta := importMeta{Provider: detection.Provider, OriginalFilename: originalName, InputFilename: originalName, InputFile: inputFile, InputFileKey: inputFileKey, ProviderDetection: detection, StatementHash: sha256Hex(content)}
	if original != nil {
		if len(original.Content) > 10*1024*1024 {
			return importMeta{}, errors.New("原始账单文件超过 10MB")
		}
		originalDocumentName := strings.TrimSpace(original.Filename)
		if originalDocumentName == "" {
			originalDocumentName = originalName
		}
		originalContent := original.Content
		originalExt := strings.ToLower(filepath.Ext(originalDocumentName))
		if originalExt == "" {
			originalExt = ".pdf"
		}
		documentFile := filepath.Join(dir, "document"+originalExt)
		documentFileKey, err := s.putImportFile(ctx, importID, "document", originalContent)
		if err != nil {
			return importMeta{}, err
		}
		if err := os.WriteFile(documentFile, originalContent, 0o600); err != nil {
			return importMeta{}, err
		}
		meta.OriginalFilename = originalDocumentName
		meta.DocumentFile = documentFile
		meta.DocumentFileKey = documentFileKey
	}
	if err := s.writeImportMeta(ctx, importID, meta); err != nil {
		return importMeta{}, err
	}
	return meta, nil
}

// detectImport asks the channels first; what none of them claims may be a
// table with known columns.
func (s *Server) detectImport(filename string, content []byte, override string, columns *tableColumns) (providerDetection, error) {
	if columns == nil {
		detection, err := s.importerRegistry().Detect(filename, content, override)
		if err == nil || override != "" {
			return detection, err
		}
	}
	detection, ok, err := s.detectTable(filename, content, columns)
	if err == nil && !ok {
		detection, ok, err = detectPDF(filename, content)
	}
	if err != nil {
		return providerDetection{}, err
	}
	if !ok {
		return providerDetection{}, errorsUnsupportedBillType()
	}
	return detection, nil
}

func (s *Server) ensureImportRequirements(provider string) (billImporter, error) {
	importer, ok := s.importerRegistry().Lookup(provider)
	if !ok {
		return nil, fmt.Errorf("provider must be %s", strings.Join(s.importerRegistry().IDs(), ", "))
	}
	cfg := importer.ProviderConfig()
	if s.cfg.localTransport {
		if _, err := s.readLedgerFileContent(context.Background(), cfg.Config); err != nil {
			return nil, err
		}
		return importer, nil
	}
	if githubAPIEnabled(s.cfg) {
		// GitHub-backed engines read and validate their config during generation;
		// main.bean and the local dedup script are not used by this path.
		return importer, nil
	}
	required := importer.ImportEngine().RequiredFiles(cfg)
	for _, relative := range required {
		if _, err := os.Stat(filepath.Join(s.cfg.LedgerRoot, relative)); err != nil {
			return nil, fmt.Errorf("账本缺少必要文件: %s", relative)
		}
	}
	return importer, nil
}

func (s *Server) readLedgerFileContent(ctx context.Context, relative string) ([]byte, error) {
	relative = filepath.ToSlash(filepath.Clean(relative))
	if relative == "." || strings.HasPrefix(relative, "../") || strings.Contains(relative, "/../") {
		return nil, errors.New("invalid ledger file path")
	}
	if githubAPIEnabled(s.cfg) {
		client, err := newGitHubLedgerClient(s.cfg)
		if err != nil {
			return nil, err
		}
		return client.readLedgerFile(ctx, relative)
	}
	content, err := os.ReadFile(filepath.Join(s.cfg.LedgerRoot, filepath.FromSlash(relative)))
	if s.cfg.localTransport && errors.Is(err, os.ErrNotExist) {
		if defaults, supported, defaultErr := s.localDefaultImportConfig(relative); supported {
			return defaults, defaultErr
		}
	}
	return content, err
}

func (s *Server) prepareCmbInput(inputFile, originalFilename, importID string) (preparedImportInput, error) {
	ext := strings.ToLower(filepath.Ext(originalFilename))
	warnings := []string{}
	normalizedFile := inputFile
	if ext == ".pdf" {
		converted, err := writeCmbPDFCSV(inputFile, previewPath(s.cfg, importID, "cmb-normalized.csv"))
		if err != nil {
			return preparedImportInput{}, err
		}
		normalizedFile = converted.InputFile
		warnings = append(warnings, converted.Warnings...)
	} else if ext == ".csv" {
		warnings = append(warnings, "当前上传的是招商银行信用卡 CSV；如 CSV 来自外部 PDF 转换且卡号列错位，建议改传原始 PDF。")
	}
	prefilteredFile := previewPath(s.cfg, importID, "cmb-prefiltered.csv")
	prefilter, err := s.prefilterCmbCSV(normalizedFile, prefilteredFile)
	if err != nil {
		return preparedImportInput{}, err
	}
	warnings = append(warnings, prefilter.Warnings...)
	return preparedImportInput{InputFile: prefilteredFile, Warnings: warnings, RawRowCount: prefilter.RawRowCount, FilteredRowCount: prefilter.FilteredRowCount, StatementRowCount: prefilter.FilteredRowCount, PrefilterSkipped: prefilter.Skipped}, nil
}

type cmbCSVPrefilter struct {
	RawRowCount      int
	FilteredRowCount int
	Skipped          int
	Warnings         []string
}

func (s *Server) prefilterCmbCSV(inputFile, outputFile string) (cmbCSVPrefilter, error) {
	textBytes, err := os.ReadFile(inputFile)
	if err != nil {
		return cmbCSVPrefilter{}, err
	}
	text := normalizeCmbCSVText(string(textBytes))
	lines := nonEmptyLines(text)
	if len(lines) < 2 {
		return cmbCSVPrefilter{}, errors.New("招商银行信用卡 CSV 缺少表头")
	}
	title, header, body := lines[0], lines[1], lines[2:]
	prefixes := s.cmbPaymentSourcePrefixes()
	kept := []string{}
	skipped, suspicious := 0, 0
	amountShiftRe := regexp.MustCompile(`^-?\d[\d,]*\.\d{2}\([A-Z]+\)$`)
	for _, line := range body {
		cells := parseCSVLine(line)
		if len(cells) > 4 && amountShiftRe.MatchString(cells[4]) && (len(cells) <= 5 || cells[5] == "") {
			suspicious++
		}
		summary := ""
		if len(cells) > 2 {
			summary = cells[2]
		}
		handledExternally := false
		for _, prefix := range prefixes {
			if strings.HasPrefix(summary, prefix) {
				handledExternally = true
				break
			}
		}
		if handledExternally {
			skipped++
			continue
		}
		kept = append(kept, line)
	}
	warnings := []string{fmt.Sprintf("招商银行信用卡账单 Web 前置过滤 %d 条严格前缀匹配的支付宝/财付通/微信支付明细，避免重复导入。", skipped)}
	if suspicious > 0 {
		warnings = append(warnings, fmt.Sprintf("检测到 %d 条 CSV 疑似卡号末四位丢失/列错位；建议上传原始 PDF 以恢复卡号列。", suspicious))
	}
	if err := os.WriteFile(outputFile, []byte(strings.Join(append([]string{title, header}, kept...), "\n")), 0o600); err != nil {
		return cmbCSVPrefilter{}, err
	}
	return cmbCSVPrefilter{RawRowCount: len(body), FilteredRowCount: len(kept), Skipped: skipped, Warnings: warnings}, nil
}

func (s *Server) runDedup(importer billImporter, generatedFile, outputFile string, alipayFundRounding bool, dryRun bool) (string, error) {
	args := []string{"scripts/dedup_import.py", generatedFile}
	args = append(args, importer.DedupArgs(importDedupOptions{AlipayFundRounding: alipayFundRounding})...)
	if dryRun {
		args = append(args, "--dry-run")
	}
	if outputFile != "" {
		args = append(args, "-o", outputFile)
	}
	return s.runCommand(env("PYTHON_BIN", "python3"), args)
}

func (s *Server) runDedupToFile(importer billImporter, generatedFile, outputFile string, alipayFundRounding bool) error {
	_, err := s.runDedup(importer, generatedFile, outputFile, alipayFundRounding, false)
	return err
}

func (s *Server) runCommand(command string, args []string) (string, error) {
	cmd := exec.Command(command, args...)
	cmd.Dir = s.cfg.LedgerRoot
	cmd.Env = commandEnv()
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		if errors.Is(err, exec.ErrNotFound) {
			return "", fmt.Errorf("找不到命令 %s。请设置 PYTHON_BIN 为绝对路径，或确认 Web 服务 PATH 中可以访问 python3", command)
		}
		detail := strings.TrimSpace(strings.Join([]string{stderr.String(), stdout.String(), err.Error()}, "\n"))
		return "", errors.New(detail)
	}
	return stdout.String(), nil
}

func commandEnv() []string {
	pathParts := []string{os.Getenv("PATH")}
	if home := os.Getenv("HOME"); home != "" {
		pathParts = append(pathParts, filepath.Join(home, ".local", "bin"))
	}
	pathParts = append(pathParts, "/opt/homebrew/bin", "/usr/local/bin")
	envs := os.Environ()
	envs = append(envs, "PATH="+strings.Join(pathParts, string(os.PathListSeparator)))
	return envs
}

func (s *Server) validateAndRenderImportEntries(entries []ImportEntry) (string, error) {
	snapshot, err := s.ledgerSnapshot(context.Background())
	if err != nil {
		return "", err
	}
	accountSet := map[string]bool{}
	for _, account := range snapshot.Accounts {
		accountSet[account.Account] = true
	}
	// Entries written before their accounts are chosen wait under these; the
	// commit opens the ones the ledger lacks.
	for _, placeholder := range importPlaceholders {
		accountSet[placeholder.account] = true
	}
	blocks := make([]string, 0, len(entries))
	for index, entry := range entries {
		if !regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`).MatchString(entry.Date) {
			return "", fmt.Errorf("第 %d 条日期无效", index+1)
		}
		if !accountSet[entry.CategoryAccount] {
			return "", fmt.Errorf("账户不存在: %s", entry.CategoryAccount)
		}
		if entry.FundingAccount != "" && !accountSet[entry.FundingAccount] {
			return "", fmt.Errorf("账户不存在: %s", entry.FundingAccount)
		}
		postings := append([]EntryPosting{}, entry.Postings...)
		if len(postings) == 0 {
			amount := cents(fmt.Sprintf("%.2f", entry.Amount))
			postings = []EntryPosting{{Account: entry.CategoryAccount, Amount: fromCents(amount), Currency: entry.Currency}, {Account: entry.FundingAccount, Amount: fromCents(-amount), Currency: entry.Currency}}
		}
		categoryIndex := -1
		for i, posting := range postings {
			if posting.Account == entry.CategoryAccount || strings.HasPrefix(posting.Account, "Expenses:") || strings.HasPrefix(posting.Account, "Income:") {
				categoryIndex = i
				break
			}
		}
		if categoryIndex >= 0 {
			postings[categoryIndex].Account = entry.CategoryAccount
		}
		for _, posting := range postings {
			if !accountSet[posting.Account] {
				return "", fmt.Errorf("账户不存在: %s", posting.Account)
			}
			if err := validateKnownCurrency("currency", posting.Currency, snapshot.Commodities); err != nil {
				return "", fmt.Errorf("第 %d 条: %w", index+1, err)
			}
			if posting.PriceCurrency != "" {
				if err := validateKnownCurrency("priceCurrency", posting.PriceCurrency, snapshot.Commodities); err != nil {
					return "", fmt.Errorf("第 %d 条: %w", index+1, err)
				}
			}
		}
		metadata := map[string]MetadataValue{}
		for key, value := range entry.Metadata {
			if key == "filename" || strings.TrimSpace(value) == "" || !regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_-]*$`).MatchString(key) {
				continue
			}
			metadata[key] = value
		}
		flag := entry.Flag
		if flag != "!" {
			flag = "*"
		}
		// Without its own category to stand out by, an entry whose money
		// account is still open is flagged for review.
		if strings.HasPrefix(entry.CategoryAccount, unknownFunding) || strings.HasPrefix(entry.FundingAccount, unknownFunding) {
			flag = "!"
		}
		tags := normalizeTransactionTags(entry.Tags)
		tagText := ""
		if len(tags) > 0 {
			tagText = " #" + strings.Join(tags, " #")
		}
		lines := []string{fmt.Sprintf(`%s %s "%s" "%s"%s`, entry.Date, flag, escapeBean(entry.Payee), escapeBean(entry.Narration), tagText)}
		keys := make([]string, 0, len(metadata))
		for key := range metadata {
			keys = append(keys, key)
		}
		sort.Strings(keys)
		for _, key := range keys {
			lines = append(lines, fmt.Sprintf("  %s: %s", key, metadataValueToBean(metadata[key])))
		}
		for _, posting := range postings {
			currency := posting.Currency
			if currency == "" {
				currency = "CNY"
			}
			posting.Currency = currency
			lines = append(lines, renderEntryPosting(posting))
		}
		blocks = append(blocks, strings.Join(lines, "\n"))
	}
	return strings.TrimSpace(strings.Join(blocks, "\n\n")), nil
}

type writtenImportFiles struct {
	OutputFile   string
	MonthFile    string
	DocumentFile string
	GitSHA       string
}

func (s *Server) writeImportedBeanFile(outputFile, monthFile, beanText, provider, start, end, sourceFile, documentFile, documentAccount, importID string) (writtenImportFiles, error) {
	return s.writeImportedBeanFileWithPostDates(outputFile, monthFile, beanText, provider, start, end, sourceFile, documentFile, documentAccount, importID, nil, "", nil)
}

func (s *Server) writeImportedBeanFileWithPostDates(outputFile, monthFile, beanText, provider, start, end, sourceFile, documentFile, documentAccount, importID string, fills []importPostDateFill, statementHash string, alongside func(*LedgerWriteTransaction, ledgerLayout) error) (writtenImportFiles, error) {
	written := writtenImportFiles{MonthFile: monthFile}
	gitSHA, err := s.writer.RunTransactionWithSourceResult(ledgerWriteSourceImportCommit, func(tx *LedgerWriteTransaction) error {
		if err := tx.PrefetchFiles([]string{mainBeanPath(s.cfg)}); err != nil {
			return err
		}
		// The paths come spelled for a root layout; a ledger the user laid
		// out themselves keeps them under the app's subtree.
		layout, err := s.writer.layout(tx)
		if err != nil {
			return err
		}
		outputFile, monthFile, documentFile := layout.place(outputFile), layout.place(monthFile), layout.place(documentFile)
		written.MonthFile = monthFile
		prefetchFiles := []string{monthFile, outputFile}
		if documentFile != "" {
			prefetchFiles = append(prefetchFiles, documentFile)
		}
		if err := tx.PrefetchFiles(prefetchFiles); err != nil {
			return err
		}
		marker := "; import-id: " + importID
		if existing, readErr := tx.ReadFile(outputFile); readErr == nil && strings.Contains(string(existing), marker) {
			written.OutputFile = outputFile
			if documentFile != "" {
				written.DocumentFile = documentFile
			}
			return nil
		} else if readErr != nil && !errors.Is(readErr, os.ErrNotExist) {
			return readErr
		}
		if err := applyPostDateFills(tx, s.cfg, fills, statementHash); err != nil {
			return err
		}
		if alongside != nil {
			if err := alongside(tx, layout); err != nil {
				return err
			}
		}
		outputFile, err = tx.UniquePath(outputFile)
		if err != nil {
			return err
		}
		written.OutputFile = outputFile
		if err := s.writer.ensureMonthlyFileAndInclude(tx, layout, monthFile, start); err != nil {
			return err
		}
		documentLine := ""
		if sourceFile != "" && documentFile != "" {
			documentFile, err = tx.UniquePath(documentFile)
			if err != nil {
				return err
			}
			if err := tx.CopyFile(sourceFile, documentFile, 0o600); err != nil {
				return err
			}
			written.DocumentFile = documentFile
			documentLine = documentDirective(end, documentAccount, outputFile, documentFile) + "\n\n"
		}
		header := fmt.Sprintf("; %s import: %s .. %s\n%s\n", s.importProviderTitle(provider), start, end, marker)
		if err := tx.WriteFile(outputFile, []byte(header+documentLine+strings.TrimRight(beanText, "\n")+"\n"), 0o644); err != nil {
			return err
		}
		includeLine := includeLineRelative(monthFile, outputFile)
		monthBefore, err := tx.ReadFile(monthFile)
		if err != nil {
			return err
		}
		hasInclude := false
		for _, line := range strings.Split(string(monthBefore), "\n") {
			if strings.TrimSpace(line) == includeLine {
				hasInclude = true
				break
			}
		}
		if !hasInclude {
			sep := ""
			if !strings.HasSuffix(string(monthBefore), "\n") {
				sep = "\n"
			}
			if err := tx.WriteFile(monthFile, []byte(string(monthBefore)+sep+includeLine+"\n"), 0o644); err != nil {
				return err
			}
		}
		return nil
	})
	written.GitSHA = gitSHA
	if err == nil && written.DocumentFile != "" {
		s.invalidateImportDocumentsCache()
	}
	return written, err
}
