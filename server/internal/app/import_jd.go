package app

import (
	"encoding/csv"
	"errors"
	"os"
	"path/filepath"
	"strings"
)

var jdHeader = []string{"交易时间", "商户名称", "交易说明", "金额", "收/付款方式", "交易状态", "收/支", "交易订单号"}

// degJDHeaderLine is where DEG expects the header; it skips that many lines
// whatever they say, so a bill with other cover lines would lose orders.
const degJDHeaderLine = 20

func (s *Server) prepareJDInput(inputFile, importID string) (preparedImportInput, error) {
	raw, err := os.ReadFile(inputFile)
	if err != nil {
		return preparedImportInput{}, err
	}
	rows, err := readTableCells(raw, ".csv")
	if err != nil {
		return preparedImportInput{}, err
	}
	header := -1
	for index, row := range rows {
		if sampleHasHeader(strings.Join(row, ","), jdHeader...) {
			header = index
			break
		}
	}
	if header < 0 {
		return preparedImportInput{}, errors.New("京东账单里没有找到表头")
	}
	output := previewPath(s.cfg, importID, "jd-normalized.csv")
	if err := os.MkdirAll(filepath.Dir(output), 0o700); err != nil {
		return preparedImportInput{}, err
	}
	var text strings.Builder
	text.WriteString(strings.Repeat("-\n", degJDHeaderLine-1))
	writer := csv.NewWriter(&text)
	count := 0
	for _, row := range rows[header:] {
		if filledCells(row) == 0 {
			continue
		}
		for len(row) < len(rows[header]) {
			row = append(row, "")
		}
		if err := writer.Write(row); err != nil {
			return preparedImportInput{}, err
		}
		count++
	}
	writer.Flush()
	if err := writer.Error(); err != nil {
		return preparedImportInput{}, err
	}
	if err := os.WriteFile(output, []byte(text.String()), 0o600); err != nil {
		return preparedImportInput{}, err
	}
	return preparedImportInput{InputFile: output, RawRowCount: count - 1, FilteredRowCount: count - 1, StatementRowCount: count - 1}, nil
}
