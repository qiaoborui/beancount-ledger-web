package app

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Recurring entries (周期记账) as the App keeps them, one directive per rule:
//
//	2026-01-31 custom "recurring" "3f2a9c1e" "房租"
//	  every: "1 month"
//	  next: 2026-02-28
//	  amount: 3500.00 CNY
//	  from-account: Assets:Bank
//	  to-account: Expenses:Rent
//
// The date is the schedule's anchor and next the first period not recorded or
// skipped. App/LedgerMobile/Sources/LedgerRecurring.swift is the other half of
// the format; the two must be edited together.

// RecurringFileName is the rules' file, spelled for a root layout.
const RecurringFileName = "recurring.bean"

// maxRecurringDue bounds the waiting periods listed for one rule.
const maxRecurringDue = 100

var recurringUnits = []string{"day", "week", "month", "year"}

// RecurringRule is one recurring entry. Days are YYYY-MM-DD and Amount a
// positive decimal, as written.
type RecurringRule struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Start    string `json:"start"`
	Interval int    `json:"interval"`
	Unit     string `json:"unit"`
	Next     string `json:"next"`
	Until    string `json:"until,omitempty"`
	Paused   bool   `json:"paused,omitempty"`
	Amount   string `json:"amount"`
	Currency string `json:"currency"`
	From     string `json:"from"`
	To       string `json:"to"`
	Payee    string `json:"payee,omitempty"`
	// unknown are metadata lines this version does not read, kept as written.
	unknown []string
}

var (
	recurringAmount   = regexp.MustCompile(`^\d{1,12}(\.\d{1,8})?$`)
	recurringCurrency = regexp.MustCompile(`^[A-Z][A-Z0-9'._-]*$`)
	recurringAccount  = regexp.MustCompile(`^(Assets|Liabilities|Income|Expenses|Equity):[^\s"]+$`)
	recurringHeader   = regexp.MustCompile(`^(\d{4}-\d{2}-\d{2})\s+custom\s+"recurring"\s+"((?:[^"\\]|\\.)*)"\s+"((?:[^"\\]|\\.)*)"\s*(?:;.*)?$`)
	recurringAnyRule  = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}\s+custom\s+"recurring"`)
	recurringField    = regexp.MustCompile(`^\s+([a-z][A-Za-z0-9_-]*):\s*(.*)$`)
)

func validDay(day string) bool {
	_, err := time.Parse(time.DateOnly, day)
	return err == nil
}

// Validate reports the first field that cannot be written.
func (r RecurringRule) Validate() error {
	amount, _ := strconv.ParseFloat(r.Amount, 64)
	switch {
	case strings.TrimSpace(r.Name) == "":
		return errors.New("name 不能为空")
	case !recurringAmount.MatchString(r.Amount) || amount <= 0:
		return fmt.Errorf("amount %q 要是大于 0 的数字，例如 3500.00", r.Amount)
	case !recurringCurrency.MatchString(r.Currency):
		return fmt.Errorf("currency %q 不是币种代码", r.Currency)
	case !recurringAccount.MatchString(r.From) || !recurringAccount.MatchString(r.To) || r.From == r.To:
		return errors.New("from 和 to 要是两个不同的完整账户名")
	case !slices.Contains(recurringUnits, r.Unit):
		return fmt.Errorf("unit %q 只能是 day、week、month 或 year", r.Unit)
	case r.Interval < 1 || r.Interval > 999:
		return errors.New("interval 要在 1 到 999 之间")
	case !validDay(r.Start) || !validDay(r.Next):
		return errors.New("start 和 next 要写成 YYYY-MM-DD")
	case r.Until != "" && (!validDay(r.Until) || r.Until < r.Start):
		return errors.New("until 要写成 YYYY-MM-DD，且不早于 start")
	}
	return nil
}

// PeriodAfter is the first period strictly after day. Every period counts
// from the anchor, so a rule on the 31st falls on the last day of a shorter
// month and on the 31st again after it.
func (r RecurringRule) PeriodAfter(day string) string {
	start, err := time.Parse(time.DateOnly, r.Start)
	after, err2 := time.Parse(time.DateOnly, day)
	if err != nil || err2 != nil || r.Interval < 1 {
		return ""
	}
	if after.Before(start) {
		return r.Start
	}
	days := int(after.Sub(start).Hours() / 24)
	index := 0
	switch r.Unit {
	case "day":
		index = days / r.Interval
	case "week":
		index = days / (7 * r.Interval)
	case "month":
		index = days / 31 / r.Interval
	case "year":
		index = days / 366 / r.Interval
	default:
		return ""
	}
	for ; ; index++ {
		if period := r.period(start, index); period.After(after) {
			return period.Format(time.DateOnly)
		}
	}
}

func (r RecurringRule) period(start time.Time, index int) time.Time {
	steps := index * r.Interval
	switch r.Unit {
	case "day":
		return start.AddDate(0, 0, steps)
	case "week":
		return start.AddDate(0, 0, 7*steps)
	case "year":
		steps *= 12
	}
	first := time.Date(start.Year(), start.Month()+time.Month(steps), 1, 0, 0, 0, 0, time.UTC)
	return first.AddDate(0, 0, min(start.Day(), daysInMonth(first.Year(), int(first.Month())))-1)
}

// Due lists the periods waiting to be recorded on today, oldest first.
func (r RecurringRule) Due(today string) []string {
	due := []string{}
	if r.Paused {
		return due
	}
	last := today
	if r.Until != "" && r.Until < last {
		last = r.Until
	}
	for day := r.Next; day != "" && day <= last && len(due) < maxRecurringDue; day = r.PeriodAfter(day) {
		due = append(due, day)
	}
	return due
}

// RecurringFile is the rules' file as text. Saving replaces only the rule it
// is about; comments and anything else stay.
type RecurringFile struct{ lines []string }

type recurringBlock struct {
	start, end int
	rule       *RecurringRule
}

// ParseRecurringFile reads the file's text; "" is a file without rules.
func ParseRecurringFile(text string) *RecurringFile {
	text = strings.TrimRight(strings.ReplaceAll(text, "\r\n", "\n"), "\n")
	if text == "" {
		return &RecurringFile{}
	}
	return &RecurringFile{lines: strings.Split(text, "\n")}
}

// Text is the whole file.
func (f *RecurringFile) Text() string {
	if len(f.lines) == 0 {
		return ""
	}
	return strings.Join(f.lines, "\n") + "\n"
}

// Rules are the rules that can be read, and how many cannot.
func (f *RecurringFile) Rules() (rules []RecurringRule, unreadable int) {
	rules = []RecurringRule{}
	for _, block := range f.blocks() {
		if block.rule == nil {
			unreadable++
		} else {
			rules = append(rules, *block.rule)
		}
	}
	return rules, unreadable
}

// Save replaces the rule with the same id, or adds it at the end.
func (f *RecurringFile) Save(rule RecurringRule) error {
	if err := rule.Validate(); err != nil {
		return err
	}
	for _, block := range f.blocks() {
		if block.rule != nil && block.rule.ID == rule.ID {
			f.lines = slices.Replace(f.lines, block.start, block.end, rule.directive()...)
			return nil
		}
	}
	if len(f.lines) > 0 {
		f.lines = append(f.lines, "")
	}
	f.lines = append(f.lines, rule.directive()...)
	return nil
}

// Remove takes a rule out, with the blank line before it.
func (f *RecurringFile) Remove(id string) bool {
	for _, block := range f.blocks() {
		if block.rule == nil || block.rule.ID != id {
			continue
		}
		start := block.start
		if start > 0 && f.lines[start-1] == "" && (block.end >= len(f.lines) || f.lines[block.end] == "") {
			start--
		}
		f.lines = slices.Delete(f.lines, start, block.end)
		return true
	}
	return false
}

func (f *RecurringFile) blocks() []recurringBlock {
	blocks := []recurringBlock{}
	for index := 0; index < len(f.lines); index++ {
		if !recurringAnyRule.MatchString(f.lines[index]) {
			continue
		}
		end := index + 1
		for end < len(f.lines) && strings.TrimLeft(f.lines[end], " \t") != f.lines[end] && strings.TrimSpace(f.lines[end]) != "" {
			end++
		}
		blocks = append(blocks, recurringBlock{start: index, end: end, rule: parseRecurringRule(f.lines[index:end])})
		index = end - 1
	}
	return blocks
}

func parseRecurringRule(lines []string) *RecurringRule {
	header := recurringHeader.FindStringSubmatch(lines[0])
	if header == nil {
		return nil
	}
	rule := RecurringRule{ID: recurringString(header[2]), Name: recurringString(header[3]), Start: header[1], Next: header[1]}
	for _, line := range lines[1:] {
		match := recurringField.FindStringSubmatch(line)
		if match == nil {
			rule.unknown = append(rule.unknown, line)
			continue
		}
		value := recurringValue(match[2])
		switch match[1] {
		case "every":
			interval, unit, _ := strings.Cut(value, " ")
			rule.Interval, _ = strconv.Atoi(interval)
			rule.Unit = strings.TrimSpace(unit)
		case "next":
			rule.Next = value
		case "until":
			rule.Until = value
		case "paused":
			rule.Paused = value == "TRUE"
		case "amount":
			if parts := strings.Fields(value); len(parts) == 2 {
				rule.Amount, rule.Currency = strings.ReplaceAll(parts[0], ",", ""), parts[1]
			}
		case "from-account":
			rule.From = value
		case "to-account":
			rule.To = value
		case "payee":
			rule.Payee = value
		default:
			rule.unknown = append(rule.unknown, line)
		}
	}
	if rule.ID == "" || rule.Validate() != nil {
		return nil
	}
	return &rule
}

// recurringValue is a metadata value without its quotes or a comment.
func recurringValue(text string) string {
	text = strings.TrimSpace(text)
	if !strings.HasPrefix(text, `"`) {
		text, _, _ = strings.Cut(text, ";")
		return strings.TrimSpace(text)
	}
	for end := 1; end < len(text); end++ {
		switch text[end] {
		case '\\':
			end++
		case '"':
			return recurringString(text[1:end])
		}
	}
	return ""
}

// recurringString undoes the escapes of a quoted Beancount string.
func recurringString(text string) string {
	return strings.NewReplacer(`\\`, `\`, `\"`, `"`, `\n`, "\n").Replace(text)
}

func quotedString(text string) string {
	line := strings.Join(strings.FieldsFunc(text, func(r rune) bool { return r == '\n' || r == '\r' }), " ")
	return `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(line) + `"`
}

func (r RecurringRule) directive() []string {
	lines := []string{
		fmt.Sprintf(`%s custom "recurring" %s %s`, r.Start, quotedString(r.ID), quotedString(r.Name)),
		fmt.Sprintf(`  every: "%d %s"`, r.Interval, r.Unit),
		"  next: " + r.Next,
	}
	if r.Until != "" {
		lines = append(lines, "  until: "+r.Until)
	}
	if r.Paused {
		lines = append(lines, "  paused: TRUE")
	}
	lines = append(lines, fmt.Sprintf("  amount: %s %s", r.Amount, r.Currency), "  from-account: "+r.From, "  to-account: "+r.To)
	if r.Payee != "" {
		lines = append(lines, "  payee: "+quotedString(r.Payee))
	}
	return append(lines, r.unknown...)
}

// Entry is the transaction that records one period, as the App writes it.
func (r RecurringRule) Entry(date, amount string) string {
	title := quotedString(r.Name)
	if r.Payee != "" {
		title = quotedString(r.Payee) + " " + title
	}
	return fmt.Sprintf("%s * %s\n  recurring: %s\n  %s  %s %s\n  %s  -%s %s\n",
		date, title, quotedString(r.ID), r.To, amount, r.Currency, r.From, amount, r.Currency)
}

// AppFilePath is where the App keeps one of its files (budgets.bean,
// recurring.bean) in the ledger under root: the place its layout says, unless
// the file is already at the other one.
func AppFilePath(root fs.FS, entrypoint, name string) string {
	entry, _ := fs.ReadFile(root, filepath.ToSlash(entrypoint))
	placed := AppLayoutPath(entry, name)
	for _, path := range []string{placed, name, ManagedSubtreeDir + "/" + name} {
		if info, err := fs.Stat(root, path); err == nil && info.Mode().IsRegular() {
			return path
		}
	}
	return placed
}

// localRecurringRules reads the rules of the committed ledger.
func localRecurringRules(cfg Config) ([]RecurringRule, error) {
	file, err := localRecurringFile(cfg)
	if err != nil {
		return nil, err
	}
	rules, _ := file.Rules()
	return rules, nil
}

func localRecurringFile(cfg Config) (*RecurringFile, error) {
	root := os.DirFS(cfg.LedgerRoot)
	text, err := fs.ReadFile(root, AppFilePath(root, firstNonEmpty(cfg.localEntrypoint, "main.bean"), RecurringFileName))
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	return ParseRecurringFile(string(text)), nil
}
