package app

import (
	"context"
	"fmt"
	"regexp"
	"strings"
)

type importFileInput struct {
	InputFile        string
	OriginalFilename string
	ImportID         string
	// TableColumns is the user's choice for a table seen for the first time.
	TableColumns *tableColumns
}

type importDedupOptions struct {
	AlipayFundRounding bool
}

type billImporter interface {
	ProviderID() string
	ProviderLabel() string
	ProviderTitle() string
	DisplayOrder() int
	ProviderConfig() importProviderConfig
	ImportEngine() importEngine
	Detect(filename, sample, ext string) (providerDetection, bool)
	Prepare(*Server, importFileInput) (preparedImportInput, error)
	Generate(context.Context, *Server, preparedImportInput, string) error
	AnalyzeSource(*Server, preparedImportInput, string) (providerSourceAnalysis, []string)
	DedupArgs(importDedupOptions) []string
	DecorateEntries(importMeta, []ImportEntry)
	PreviewWarnings(preparedImportInput, providerSourceAnalysis, beanSummary, beanSummary, string) ([]string, error)
	RowCounts(preparedImportInput, providerSourceAnalysis) (int, int)
	DocumentAccount(map[string]bool, string) string
}

type staticBillImporter struct {
	id              string
	label           string
	title           string
	uiOrder         int
	config          importProviderConfig
	engine          importEngine
	detect          func(filename, sample, ext string) (providerDetection, bool)
	prepare         func(*Server, importFileInput) (preparedImportInput, error)
	analyze         func(*Server, preparedImportInput, string) (providerSourceAnalysis, []string)
	dedupArgs       func(importDedupOptions) []string
	decorateEntries func(importMeta, []ImportEntry)
	previewWarnings func(preparedImportInput, providerSourceAnalysis, beanSummary, beanSummary, string) ([]string, error)
	documentAccount string
}

func (i staticBillImporter) ProviderID() string {
	return i.id
}

func (i staticBillImporter) ProviderLabel() string {
	return i.label
}

func (i staticBillImporter) ProviderTitle() string {
	return i.title
}

func (i staticBillImporter) DisplayOrder() int {
	return i.uiOrder
}

func (i staticBillImporter) ProviderConfig() importProviderConfig {
	return i.config
}

func (i staticBillImporter) ImportEngine() importEngine {
	if i.engine != nil {
		return i.engine
	}
	return degImportEngine()
}

func (i staticBillImporter) Detect(filename, sample, ext string) (providerDetection, bool) {
	if i.detect == nil {
		return providerDetection{}, false
	}
	return i.detect(filename, sample, ext)
}

func (i staticBillImporter) Prepare(s *Server, input importFileInput) (preparedImportInput, error) {
	prepared := preparedImportInput{InputFile: input.InputFile}
	if i.prepare != nil {
		var err error
		if prepared, err = i.prepare(s, input); err != nil {
			return preparedImportInput{}, err
		}
	}
	prepared.Generation = &importGenerationSummary{}
	return prepared, nil
}

func (i staticBillImporter) Generate(ctx context.Context, s *Server, prepared preparedImportInput, outputFile string) error {
	engine := i.ImportEngine()
	return engine.Generate(ctx, s, importEngineInput{ProviderID: i.ProviderID(), Config: i.ProviderConfig(), InputFile: prepared.InputFile, OutputFile: outputFile, Generation: prepared.Generation})
}

func (i staticBillImporter) AnalyzeSource(s *Server, prepared preparedImportInput, generatedBean string) (providerSourceAnalysis, []string) {
	if i.analyze != nil {
		return i.analyze(s, prepared, generatedBean)
	}
	return providerSourceAnalysis{}, nil
}

func (i staticBillImporter) DedupArgs(options importDedupOptions) []string {
	if i.dedupArgs != nil {
		return i.dedupArgs(options)
	}
	return nil
}

func (i staticBillImporter) DecorateEntries(meta importMeta, entries []ImportEntry) {
	if i.decorateEntries != nil {
		i.decorateEntries(meta, entries)
	}
}

// PreviewWarnings checks that no row was lost between the file and the
// entries, and lists the rows the configuration left out.
func (i staticBillImporter) PreviewWarnings(prepared preparedImportInput, analysis providerSourceAnalysis, generated, deduped beanSummary, generatedBean string) ([]string, error) {
	warnings, err := i.rowCheckWarnings(prepared, generated, deduped)
	if err != nil || i.previewWarnings == nil {
		return warnings, err
	}
	extra, err := i.previewWarnings(prepared, analysis, generated, deduped, generatedBean)
	return append(warnings, extra...), err
}

func (i staticBillImporter) rowCheckWarnings(prepared preparedImportInput, generated, deduped beanSummary) ([]string, error) {
	summary := prepared.Generation
	if summary == nil {
		return nil, nil
	}
	if generated.CandidateCount != summary.EntryCount {
		return nil, fmt.Errorf("%s行数核对失败：应生成 %d 条，实际生成 %d 条。已停止导入", i.label, summary.EntryCount, generated.CandidateCount)
	}
	if prepared.StatementRowCount > 0 && prepared.StatementRowCount != summary.ParsedCount {
		return nil, fmt.Errorf("%s行数核对失败：账单明细 %d 条，只读出 %d 条。已停止导入，请检查账单格式", i.label, prepared.StatementRowCount, summary.ParsedCount)
	}
	raw := max(prepared.RawRowCount, summary.ParsedCount)
	filtered := ""
	if hidden := raw - summary.ParsedCount; hidden > 0 {
		filtered = fmt.Sprintf("前置过滤 %d 条，", hidden)
	}
	warnings := []string{fmt.Sprintf("%s行数核对通过：明细 %d 条，%s跳过 %d 条，生成 %d 条，去重后待写入 %d 条。", i.label, raw, filtered, len(summary.Ignored), generated.CandidateCount, deduped.CandidateCount)}
	const listed = 20
	if len(summary.Ignored) <= listed {
		return append(warnings, summary.Ignored...), nil
	}
	warnings = append(warnings, summary.Ignored[:listed]...)
	return append(warnings, fmt.Sprintf("另外还跳过 %d 条。", len(summary.Ignored)-listed)), nil
}

// RowCounts returns the rows in the file and the rows that were booked.
func (i staticBillImporter) RowCounts(prepared preparedImportInput, analysis providerSourceAnalysis) (int, int) {
	if analysis.RawRowCount > 0 {
		return analysis.RawRowCount, analysis.FilteredRowCount
	}
	if prepared.Generation == nil {
		return prepared.RawRowCount, prepared.FilteredRowCount
	}
	return max(prepared.RawRowCount, prepared.Generation.ParsedCount), prepared.Generation.ParsedCount - len(prepared.Generation.Ignored)
}

func (i staticBillImporter) DocumentAccount(accounts map[string]bool, fallback string) string {
	preferred := i.documentAccount
	if accounts[preferred] {
		return preferred
	}
	if fallback != "" && accounts[fallback] {
		return fallback
	}
	return preferred
}

var billImporters = []billImporter{
	staticBillImporter{
		id:              "alipay-small-purse",
		label:           "支付宝小荷包",
		title:           "Alipay Small Purse",
		uiOrder:         15,
		config:          importProviderConfig{Config: "imports/alipay-config.yaml", Output: "alipay-small-purse-output.bean", Extensions: []string{".xlsx"}, Label: "支付宝小荷包", Detail: "小荷包余额收支明细 XLSX，共同资金池消费"},
		engine:          alipaySmallPurseImportEngine(),
		documentAccount: alipaySmallPurseCashAccount,
		detect: func(filename, sample, ext string) (providerDetection, bool) {
			if ext != ".xlsx" {
				return providerDetection{}, false
			}
			// A WeChat bill can name the purse in one of its rows.
			if strings.Contains(filename, "支付宝小荷包") || (strings.Contains(sample, "支付宝小荷包") && !looksLikeWechatBill(sample)) {
				return providerDetection{Provider: "alipay-small-purse", Reason: "文件名或内容包含支付宝小荷包账单字段", Confidence: "high"}, true
			}
			return providerDetection{}, false
		},
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) {
			return s.prepareAlipaySmallPurseInput(input.InputFile, input.ImportID)
		},
	},
	staticBillImporter{
		id:              "wechat",
		label:           "微信支付",
		title:           "WeChat Pay",
		uiOrder:         20,
		config:          importProviderConfig{Config: "imports/wechat-config.yaml", Output: "wechat-output.bean", Extensions: []string{".xlsx", ".xls", ".csv"}, Label: "微信支付", Detail: "微信支付导出的明细表"},
		documentAccount: "Assets:CN:Wechat:Balance",
		detect: func(filename, sample, ext string) (providerDetection, bool) {
			if (ext == ".xlsx" || ext == ".xls" || ext == ".csv") && looksLikeWechatBill(sample) {
				return providerDetection{Provider: "wechat", Reason: "表格内容包含微信支付账单字段", Confidence: "high"}, true
			}
			return providerDetection{}, false
		},
	},
	staticBillImporter{
		id:              "cmb-checking",
		label:           "招商银行储蓄卡",
		title:           "CMB Checking",
		uiOrder:         40,
		config:          importProviderConfig{Config: "imports/cmb-checking-config.yaml", Output: "cmb-checking-output.bean", Extensions: []string{".pdf", ".csv"}, Label: "招商银行储蓄卡", Detail: "储蓄卡交易流水 CSV，PDF 可尝试", DEGProviderID: "cmb"},
		engine:          statementImportEngine{id: "deg-module", ownBooking: true, parse: parseDEGStatement, book: bookCmbCheckingStatement},
		documentAccount: "Assets:CN:CMB:Checking",
		detect: func(filename, sample, ext string) (providerDetection, bool) {
			if ext == ".pdf" && strings.HasPrefix(sample, "%PDF-") && (pdfCmbDebitRe.MatchString(filename) || pdfCmbDebitRe.MatchString(sample)) {
				return providerDetection{Provider: "cmb-checking", Reason: "PDF 包含招商银行交易流水", Confidence: "medium"}, true
			}
			if ext == ".csv" && regexp.MustCompile(`记账日期,货币,交易金额,联机余额,交易摘要,对手信息`).MatchString(sample) {
				return providerDetection{Provider: "cmb-checking", Reason: "CSV 内容包含招商银行储蓄卡流水字段", Confidence: "high"}, true
			}
			return providerDetection{}, false
		},
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) {
			return s.prepareCmbCheckingInput(input.InputFile, input.OriginalFilename, input.ImportID)
		},
		dedupArgs: func(options importDedupOptions) []string {
			return []string{"--bank-card"}
		},
		decorateEntries: decorateStatementHashEntries,
	},
	staticBillImporter{
		id:              "cmb",
		label:           "招商银行信用卡",
		title:           "CMB Credit Card",
		uiOrder:         30,
		config:          importProviderConfig{Config: "imports/cmb-credit-card-config.yaml", Output: "cmb-credit-output.bean", Extensions: []string{".pdf", ".csv"}, Label: "招商银行信用卡", Detail: "信用卡 PDF（支持 Gmail 附件）或已转换 CSV"},
		documentAccount: "Liabilities:CN:CMB:CreditCard:0016",
		detect: func(filename, sample, ext string) (providerDetection, bool) {
			if ext == ".pdf" && strings.HasPrefix(sample, "%PDF-") && (pdfIssuerRe.MatchString(filename) || pdfIssuerRe.MatchString(sample)) {
				return providerDetection{Provider: "cmb", Reason: "PDF 包含招商银行信用卡账单字样", Confidence: "high"}, true
			}
			if ext == ".csv" && regexp.MustCompile(`招商银行信用卡对账单|交易日,记账日,交易摘要,人民币金额,卡号末四位,交易地金额`).MatchString(sample) {
				return providerDetection{Provider: "cmb", Reason: "CSV 内容包含招商银行信用卡账单字段", Confidence: "high"}, true
			}
			return providerDetection{}, false
		},
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) {
			return s.prepareCmbInput(input.InputFile, input.OriginalFilename, input.ImportID)
		},
		dedupArgs: func(options importDedupOptions) []string {
			return []string{"--credit-card"}
		},
		decorateEntries: decorateStatementHashEntries,
	},
	staticBillImporter{
		id:              "ccb-credit",
		label:           "建设银行信用卡",
		title:           "CCB Credit Card",
		uiOrder:         35,
		config:          importProviderConfig{Config: "imports/ccb-credit-card-config.yaml", Output: "ccb-credit-output.bean", Extensions: []string{".eml", ".html", ".htm", ".pdf", ".csv"}, Label: "建设银行信用卡", Detail: "信用卡邮件 EML、HTML、PDF 或标准 CSV"},
		documentAccount: "Liabilities:CN:CCB:CreditCard:7720",
		detect: func(filename, sample, ext string) (providerDetection, bool) {
			ccbEmailSignature := regexp.MustCompile(`(?i)service@vip\.ccb\.com|vip\.ccb\.com|creditcard\.ccb\.com`)
			// "Credit Card Statement" alone could be any bank's PDF.
			ccbPDFSignature := regexp.MustCompile(`中国建设银行信用卡|建设银行信用卡|建行信用卡|龙卡信用卡|交易日\s+银行记账日\s+卡号后四位|T-Date\s+P-Date\s+Card\s+Number`)
			ccbStatementSignature := regexp.MustCompile(`(?i)中国建设银行信用卡电子账单|中国建设银行信用卡|建设银行信用卡|建行信用卡|龙卡信用卡对账单|龙卡信用卡|Credit Card Statement|交易日\s+银行记账日\s+卡号后四位|T-Date\s+P-Date\s+Card\s+Number`)
			if (ext == ".eml" || ext == ".html" || ext == ".htm") && (ccbStatementSignature.MatchString(filename) || ccbStatementSignature.MatchString(sample) || ccbEmailSignature.MatchString(sample)) {
				return providerDetection{Provider: "ccb-credit", Reason: "邮件内容包含建设银行信用卡账单字段", Confidence: "high"}, true
			}
			if ext == ".pdf" && strings.HasPrefix(sample, "%PDF-") && (ccbPDFSignature.MatchString(filename) || ccbPDFSignature.MatchString(sample)) {
				return providerDetection{Provider: "ccb-credit", Reason: "PDF 内容包含建设银行信用卡账单字段", Confidence: "high"}, true
			}
			if ext == ".csv" && regexp.MustCompile(`交易日,银行记账日,卡号后四位,交易描述,交易币种,交易金额,结算币种,结算金额|transactionDate,postingDate,cardLast4,description,transactionCurrency,transactionAmount,settlementCurrency,settlementAmount`).MatchString(sample) {
				return providerDetection{Provider: "ccb-credit", Reason: "CSV 内容包含建设银行信用卡标准字段", Confidence: "high"}, true
			}
			return providerDetection{}, false
		},
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) {
			return s.prepareCcbCreditInput(input.InputFile, input.OriginalFilename, input.ImportID)
		},
		engine: ccbCreditImportEngine(),
		dedupArgs: func(options importDedupOptions) []string {
			return []string{"--credit-card"}
		},
		decorateEntries: decorateStatementHashEntries,
	},
	staticBillImporter{
		id:              "hsbchk-credit",
		label:           "汇丰香港信用卡",
		title:           "HSBC HK Credit Card",
		uiOrder:         37,
		config:          importProviderConfig{Config: "imports/hsbchk-credit-card-config.yaml", Output: "hsbchk-credit-output.bean", Extensions: []string{".csv"}, Label: "汇丰香港信用卡", Detail: "HSBC HK 网上银行导出的信用卡交易 CSV", DEGProviderID: "hsbchk"},
		documentAccount: "Liabilities:HK:HSBC:CreditCard",
		detect: func(filename, sample, ext string) (providerDetection, bool) {
			if ext != ".csv" {
				return providerDetection{}, false
			}
			if looksLikeHsbcHKCreditCSV(sample) {
				return providerDetection{Provider: "hsbchk-credit", Reason: "CSV 内容包含 HSBC HK 信用卡交易字段", Confidence: "high"}, true
			}
			return providerDetection{}, false
		},
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) {
			return s.prepareHsbcHKCreditInput(input.InputFile, input.ImportID)
		},
		dedupArgs: func(options importDedupOptions) []string {
			return []string{"--credit-card"}
		},
		decorateEntries: decorateStatementHashEntries,
	},
	// Meituan exports share column names with Alipay (交易创建时间, 收/支), so
	// it is detected first.
	staticBillImporter{
		id:              "meituan",
		label:           "美团",
		title:           "Meituan",
		uiOrder:         25,
		config:          importProviderConfig{Config: "imports/meituan-config.yaml", Output: "meituan-output.bean", Extensions: []string{".csv"}, Label: "美团", Detail: "美团 App 导出的交易账单明细 CSV", DEGProviderID: "mt"},
		documentAccount: "Assets:CN:Meituan:Balance",
		detect: func(filename, sample, ext string) (providerDetection, bool) {
			if ext != ".csv" {
				return providerDetection{}, false
			}
			if looksLikeMeituanCSV(filename, sample) {
				return providerDetection{Provider: "meituan", Reason: "CSV 内容包含美团交易账单字段", Confidence: "high"}, true
			}
			return providerDetection{}, false
		},
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) {
			return s.prepareMeituanInput(input.InputFile, input.ImportID)
		},
		previewWarnings: func(prepared preparedImportInput, analysis providerSourceAnalysis, generated, deduped beanSummary, generatedBean string) ([]string, error) {
			if strings.Contains(strings.ToUpper(generatedBean), ":HSBC:") {
				return []string{"汇丰信用卡支付的美团订单暂无记账日：之后导入汇丰账单时会自动补写 post_date，已归档的汇丰账单可在导入记录里「补写汇丰记账日」。"}, nil
			}
			return nil, nil
		},
	},
	staticBillImporter{
		id:              "jd",
		label:           "京东",
		title:           "JD",
		uiOrder:         27,
		config:          importProviderConfig{Config: "imports/jd-config.yaml", Output: "jd-output.bean", Extensions: []string{".csv"}, Label: "京东", Detail: "京东 App 导出的账单 CSV"},
		documentAccount: "Assets:CN:JD:Balance",
		detect: func(filename, sample, ext string) (providerDetection, bool) {
			if ext == ".csv" && sampleHasHeader(sample, jdHeader...) {
				return providerDetection{Provider: "jd", Reason: "CSV 内容包含京东账单字段", Confidence: "high"}, true
			}
			return providerDetection{}, false
		},
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) {
			return s.prepareJDInput(input.InputFile, input.ImportID)
		},
	},
	staticBillImporter{
		id:      bankFileProviderID,
		label:   "银行标准格式",
		title:   "Bank File",
		uiOrder: 85,
		config:  importProviderConfig{Config: "imports/bank-file-config.yaml", Output: "bank-file-output.bean", Extensions: bankFileExtensions, Label: "银行标准格式", Detail: "各国银行导出的 OFX、QFX、QIF、CAMT.053 或 MT940"},
		engine:  parsedStatementEngine(),
		detect:  detectBankFile,
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) {
			return s.prepareBankFileInput(input)
		},
	},
	// Tables are recognised by detectTable, which needs the ledger.
	staticBillImporter{
		id:      tableProviderID,
		label:   "银行表格",
		title:   "Bank Table",
		uiOrder: 90,
		config:  importProviderConfig{Config: "imports/table-config.yaml", Output: "table-output.bean", Extensions: tableExtensions, Label: "银行表格", Detail: "其他银行的 CSV、Excel 流水，或账单邮件"},
		engine:  parsedStatementEngine(),
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) { return s.prepareTableInput(input) },
	},
	// PDFs no channel claims are recognised by detectPDF.
	staticBillImporter{
		id:      pdfProviderID,
		label:   "PDF 账单",
		title:   "PDF Statement",
		uiOrder: 95,
		config:  importProviderConfig{Config: "imports/pdf-config.yaml", Output: "pdf-output.bean", Extensions: []string{".pdf"}, Label: "PDF 账单", Detail: "其他银行的文字版 PDF，读出后逐笔核对"},
		engine:  parsedStatementEngine(),
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) { return s.preparePDFInput(input) },
	},
	staticBillImporter{
		id:              "alipay",
		label:           "支付宝",
		title:           "Alipay",
		uiOrder:         10,
		config:          importProviderConfig{Config: "imports/alipay-config.yaml", Output: "alipay-output.bean", Extensions: []string{".csv"}, Label: "支付宝", Detail: "CSV 账单，支持基金补差选项"},
		documentAccount: "Assets:CN:Alipay:Balance",
		detect: func(filename, sample, ext string) (providerDetection, bool) {
			if ext != ".csv" {
				return providerDetection{}, false
			}
			if looksLikeAlipayCSV(sample) {
				return providerDetection{Provider: "alipay", Reason: "CSV 内容包含支付宝账单字段", Confidence: "high"}, true
			}
			return providerDetection{}, false
		},
		prepare: func(s *Server, input importFileInput) (preparedImportInput, error) {
			return s.prepareAlipayCSVForDEG(input.InputFile, input.ImportID)
		},
		analyze: func(s *Server, prepared preparedImportInput, generatedBean string) (providerSourceAnalysis, []string) {
			analysis, err := s.analyzeAlipayImportSource(prepared.InputFile, generatedBean)
			if err != nil {
				return providerSourceAnalysis{}, []string{"支付宝原始明细核对失败：" + err.Error()}
			}
			return analysis, analysis.Warnings
		},
		dedupArgs: func(options importDedupOptions) []string {
			if options.AlipayFundRounding {
				return []string{"--alipay-fund-rounding"}
			}
			return nil
		},
	},
}

var defaultBillImporterRegistry = defaultBillImporters()

var importProviderConfigs = buildImportProviderConfigs()

func buildImportProviderConfigs() map[string]importProviderConfig {
	configs := make(map[string]importProviderConfig, len(defaultBillImporterRegistry.ordered))
	for _, importer := range defaultBillImporterRegistry.ordered {
		configs[importer.ProviderID()] = importer.ProviderConfig()
	}
	return configs
}

type importProviderOption struct {
	ID         string   `json:"id"`
	Label      string   `json:"label"`
	Detail     string   `json:"detail"`
	Extensions []string `json:"extensions"`
	Accept     string   `json:"accept"`
	Engine     string   `json:"engine"`
}

func importProviderOptions() []importProviderOption {
	return defaultBillImporterRegistry.Options()
}

func importProvider(provider string) (billImporter, bool) {
	return defaultBillImporterRegistry.Lookup(provider)
}

func importProviderIDs() []string {
	return defaultBillImporterRegistry.IDs()
}

func detectImportProvider(filename string, content []byte, override string) (providerDetection, error) {
	return defaultBillImporterRegistry.Detect(filename, content, override)
}

func errorsUnsupportedBillType() error {
	return fmt.Errorf("没见过这种账单，无法自动识别。目前支持支付宝 CSV、支付宝小荷包 XLSX、微信 XLSX/XLS/CSV、招商银行信用卡 PDF/CSV、建设银行信用卡 EML/HTML/PDF/CSV、汇丰香港信用卡 CSV、美团 CSV、京东 CSV、招商银行储蓄卡流水 PDF/CSV，以及各家银行的 CSV、Excel 流水、账单邮件、文字版 PDF 和 OFX、QIF、CAMT.053、MT940。如果就是其中一种，可以手动指定渠道再试。")
}

func decorateStatementHashEntries(meta importMeta, entries []ImportEntry) {
	for i := range entries {
		if entries[i].Metadata == nil {
			entries[i].Metadata = map[string]string{}
		}
		entries[i].Metadata["statementHash"] = meta.StatementHash
	}
}
