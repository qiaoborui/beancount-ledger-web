package app

import (
	"bytes"
	"strings"
	"unicode/utf8"

	"github.com/xuri/excelize/v2"
	"golang.org/x/text/encoding/simplifiedchinese"
)

const (
	importSampleBytes = 32768
	// importSampleRows covers the cover lines a bill prints above its header.
	importSampleRows = 60
)

// importDetectionSample is the text the importers recognise a bill by: the
// start of the file, readable whatever the container. A PDF adds its text, a
// workbook its first rows (tab-separated), and a GB18030 export its decoding.
func importDetectionSample(content []byte, ext string) string {
	head := content
	if len(head) > importSampleBytes {
		head = head[:importSampleBytes]
	}
	sample := string(head)
	switch {
	case ext == ".pdf" && strings.HasPrefix(sample, "%PDF-"):
		if text, err := extractPDFPlainTextFromBytes(content); err == nil && strings.TrimSpace(text) != "" {
			sample += "\n" + text
		}
	case bytes.HasPrefix(content, []byte("PK\x03\x04")):
		if text := workbookSampleText(content); text != "" {
			return text
		}
	case !utf8.Valid(content):
		// The cut may split a character; the decoder replaces that one.
		if decoded, err := simplifiedchinese.GB18030.NewDecoder().Bytes(head); err == nil {
			sample += "\n" + string(decoded)
		}
	}
	return sample
}

// workbookSampleText is the first rows of every sheet, or "" for a file that
// is not a readable workbook.
func workbookSampleText(content []byte) string {
	book, err := excelize.OpenReader(bytes.NewReader(content))
	if err != nil {
		return ""
	}
	defer book.Close()
	var text strings.Builder
	for _, sheet := range book.GetSheetList() {
		rows, err := book.Rows(sheet)
		if err != nil {
			continue
		}
		for count := 0; count < importSampleRows && rows.Next(); count++ {
			cells, err := rows.Columns()
			if err != nil {
				break
			}
			text.WriteString(strings.Join(cells, "\t"))
			text.WriteByte('\n')
		}
		_ = rows.Close()
	}
	return text.String()
}

// sampleHasHeader reports whether one line of the sample has all the columns.
func sampleHasHeader(sample string, columns ...string) bool {
	for _, line := range strings.Split(sample, "\n") {
		found := true
		for _, column := range columns {
			if !strings.Contains(line, column) {
				found = false
				break
			}
		}
		if found {
			return true
		}
	}
	return false
}

func looksLikeWechatBill(sample string) bool {
	return strings.Contains(sample, "微信支付账单明细") ||
		sampleHasHeader(sample, "交易时间", "交易类型", "交易对方", "当前状态", "交易单号")
}

// looksLikeAlipayCSV accepts the current export and the pre-2021 one; the
// parser tells the user when it is the old format. Other wallets share
// single column names with Alipay (JD has 商家订单号), so one name is not enough.
func looksLikeAlipayCSV(sample string) bool {
	return sampleHasHeader(sample, "交易时间", "交易订单号", "交易对方", "收/支") ||
		sampleHasHeader(sample, "交易号", "商家订单号", "交易对方", "收/支")
}
