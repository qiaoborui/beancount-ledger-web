package app

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"mime"
	"mime/multipart"
	"net/mail"
	"net/textproto"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	pdfiumerrors "github.com/klippa-app/go-pdfium/errors"
	"github.com/klippa-app/go-pdfium/requests"
	"golang.org/x/net/html"
	"golang.org/x/net/html/charset"
)

// A bill may come wrapped: in a ZIP, attached to an email, behind a PDF
// password. unwrapBill takes the wrapping off; the channels only see the bill.

var (
	errPDFNeedsPassword = errors.New("这份 PDF 有密码，请输入密码后重试")
	errPDFWrongPassword = errors.New("PDF 密码不对，请重新输入")
)

// unwrapBill returns the bill inside input. Its file is input's own unless
// something was taken off.
func (s *Server) unwrapBill(ctx context.Context, input importUpload, password string) (importUpload, error) {
	bill := input
	// An attached ZIP with a PDF in it is as deep as bills come.
	for range 3 {
		var inner importUpload
		switch strings.ToLower(filepath.Ext(bill.Filename)) {
		case ".zip":
			candidates, err := manualImportZipPasswordCandidates(password, s.cfg.GmailZipPasswords)
			if err != nil {
				return importUpload{}, err
			}
			timeoutSeconds := s.cfg.GmailZipTimeoutSeconds
			if timeoutSeconds <= 0 {
				timeoutSeconds = 20
			}
			zipContext, cancel := context.WithTimeout(ctx, time.Duration(timeoutSeconds)*time.Second)
			inner, _, err = s.extractImportZIP(zipContext, bill.Content, candidates)
			cancel()
			if err != nil {
				return importUpload{}, err
			}
		case ".eml":
			attachment, ok := s.billAttachment(bill)
			if !ok {
				return bill, nil
			}
			inner = attachment
		case ".pdf":
			content, err := decryptPDF(bill.Content, password)
			if err != nil {
				return importUpload{}, err
			}
			bill.Content = content
			return bill, nil
		default:
			return bill, nil
		}
		inner.TableColumns = input.TableColumns
		inner.Others += bill.Others
		bill = inner
	}
	return bill, nil
}

// billAttachment is the bill attached to an email whose own text is not one.
func (s *Server) billAttachment(email importUpload) (importUpload, bool) {
	if _, err := s.importerRegistry().Detect(email.Filename, email.Content, ""); err == nil {
		return importUpload{}, false
	}
	if rows, err := readEmailCells(email.Content); err == nil {
		if table, ok := splitBankTable(rows); ok && !table.Unnamed {
			return importUpload{}, false
		}
	}
	message, err := parseGmailMessage(email.Content, 0)
	if err != nil {
		return importUpload{}, false
	}
	bills := slices.DeleteFunc(message.Attachments, func(file importUpload) bool { return billFileRank(file.Filename) == 0 })
	bills, others := bestBillFiles(bills, func(file importUpload) string { return file.Filename })
	if len(bills) == 0 {
		return importUpload{}, false
	}
	bills[0].Others = others
	return bills[0], true
}

// decryptPDF returns the PDF without its password, or as it is when it opens
// without one.
func decryptPDF(content []byte, password string) ([]byte, error) {
	if !bytes.Contains(content, []byte("/Encrypt")) {
		return content, nil
	}
	instance, err := pdfiumInstance()
	if err != nil {
		return nil, err
	}
	defer instance.Close()
	document, err := instance.OpenDocument(&requests.OpenDocument{File: &content})
	if err == nil {
		_, _ = instance.FPDF_CloseDocument(&requests.FPDF_CloseDocument{Document: document.Document})
		return content, nil
	}
	if !isPDFPasswordError(err) {
		return content, nil
	}
	if password == "" {
		return nil, errPDFNeedsPassword
	}
	document, err = instance.OpenDocument(&requests.OpenDocument{File: &content, Password: &password})
	if isPDFPasswordError(err) {
		return nil, errPDFWrongPassword
	}
	if err != nil {
		return nil, fmt.Errorf("打不开这份 PDF：%w", err)
	}
	defer instance.FPDF_CloseDocument(&requests.FPDF_CloseDocument{Document: document.Document})
	var plain bytes.Buffer
	if _, err := instance.FPDF_SaveAsCopy(&requests.FPDF_SaveAsCopy{Document: document.Document, Flags: requests.SaveFlagRemoveSecurity, FileWriter: &plain}); err != nil {
		return nil, fmt.Errorf("打不开这份 PDF：%w", err)
	}
	return plain.Bytes(), nil
}

func isPDFPasswordError(err error) bool {
	return err != nil && (errors.Is(err, pdfiumerrors.ErrPassword) || err.Error() == pdfiumerrors.ErrPassword.Error())
}

// readEmailCells reads the tables in an email's HTML text.
func readEmailCells(raw []byte) ([][]string, error) {
	message, err := mail.ReadMessage(bytes.NewReader(raw))
	if err != nil {
		return nil, fmt.Errorf("无法读取这封邮件：%w", err)
	}
	content, contentType, err := emailHTML(textprotoMIMEHeader(message.Header), message.Body, 0)
	if err != nil {
		return nil, err
	}
	if content == nil {
		return nil, errors.New("这封邮件里没有账单正文")
	}
	return readHTMLCells(content, contentType)
}

func emailHTML(header textproto.MIMEHeader, body io.Reader, depth int) ([]byte, string, error) {
	if depth > 8 {
		return nil, "", errors.New("邮件 MIME 嵌套过深")
	}
	contentType := header.Get("Content-Type")
	mediaType, params, _ := mime.ParseMediaType(contentType)
	if strings.HasPrefix(mediaType, "multipart/") {
		reader := multipart.NewReader(body, params["boundary"])
		for {
			// NextRawPart leaves the transfer encoding to readMIMEBody.
			part, err := reader.NextRawPart()
			if errors.Is(err, io.EOF) {
				return nil, "", nil
			}
			if err != nil {
				return nil, "", fmt.Errorf("无法读取这封邮件：%w", err)
			}
			if content, partType, err := emailHTML(part.Header, part, depth+1); content != nil || err != nil {
				return content, partType, err
			}
		}
	}
	if mediaType != "text/html" {
		return nil, "", nil
	}
	content, err := readMIMEBody(header.Get("Content-Transfer-Encoding"), body)
	return content, contentType, err
}

func looksLikeHTML(content []byte) bool {
	head := bytes.ToLower(content[:min(len(content), 4096)])
	return bytes.Contains(head, []byte("<html")) || bytes.Contains(head, []byte("<table")) || bytes.Contains(head, []byte("<!doctype html"))
}

// readHTMLCells reads a page as rows: each table row is one, and so is each
// text outside of them. Mail wraps single cells in tables of their own, so a
// row counts as one while none of its cells holds more than one text cell.
func readHTMLCells(content []byte, contentType string) ([][]string, error) {
	if !utf8.Valid(content) {
		reader, err := charset.NewReader(bytes.NewReader(content), contentType)
		if err != nil {
			return nil, errors.New("无法识别文件的文字编码")
		}
		if content, err = io.ReadAll(reader); err != nil {
			return nil, err
		}
	}
	root, err := html.Parse(bytes.NewReader(content))
	if err != nil {
		return nil, fmt.Errorf("无法读取这份网页账单：%w", err)
	}
	var rows [][]string
	var walk func(*html.Node)
	walk = func(node *html.Node) {
		switch {
		case node.Type == html.TextNode:
			if text := strings.Join(strings.Fields(node.Data), " "); text != "" {
				rows = append(rows, []string{text})
			}
			return
		case node.Type == html.ElementNode && (node.Data == "script" || node.Data == "style"):
			return
		case node.Type == html.ElementNode && node.Data == "tr":
			if row, ok := htmlTableRow(node); ok {
				if filledCells(row) > 0 {
					rows = append(rows, row)
				}
				return
			}
		}
		for child := node.FirstChild; child != nil; child = child.NextSibling {
			walk(child)
		}
	}
	walk(root)
	return rows, nil
}

func htmlTableRow(row *html.Node) ([]string, bool) {
	var cells []string
	for cell := row.FirstChild; cell != nil; cell = cell.NextSibling {
		if cell.Type != html.ElementNode || (cell.Data != "td" && cell.Data != "th") {
			continue
		}
		if htmlTextCells(cell) > 1 {
			return nil, false
		}
		cells = append(cells, htmlText(cell))
		for _, attribute := range cell.Attr {
			if attribute.Key == "colspan" {
				for span := digitsOnly(attribute.Val); len(span) == 1 && span[0] > '1'; span = string(span[0] - 1) {
					cells = append(cells, "")
				}
			}
		}
	}
	return cells, true
}

// htmlTextCells counts the innermost cells with text in a cell, itself
// included when it holds no table.
func htmlTextCells(cell *html.Node) int {
	inner, count := false, 0
	var walk func(*html.Node)
	walk = func(node *html.Node) {
		for child := node.FirstChild; child != nil; child = child.NextSibling {
			if child.Type == html.ElementNode && (child.Data == "td" || child.Data == "th") {
				inner = true
				count += htmlTextCells(child)
			} else {
				walk(child)
			}
		}
	}
	walk(cell)
	if !inner && htmlText(cell) != "" {
		return 1
	}
	return count
}

func htmlText(node *html.Node) string {
	var words []string
	var walk func(*html.Node)
	walk = func(node *html.Node) {
		if node.Type == html.TextNode {
			words = append(words, node.Data)
		} else if node.Type == html.ElementNode && (node.Data == "br" || node.Data == "div" || node.Data == "p" || node.Data == "table") {
			words = append(words, " ")
		}
		if node.Data == "script" || node.Data == "style" {
			return
		}
		for child := node.FirstChild; child != nil; child = child.NextSibling {
			walk(child)
		}
	}
	walk(node)
	return strings.Join(strings.Fields(strings.Join(words, "")), " ")
}
