package mobileagent

import (
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/borui/beancount-ledger-web/server/internal/app"
)

// The budget tools. server/internal/app/local_budget.go describes the
// directives, and LedgerBudgetFile.swift writes the same ones for the App.

const budgetFileName = "budgets.bean"

type budgetDirective struct {
	file                             string
	start, end                       int
	date, kind, key                  string
	period, number, currency         string
	name, until, rollover, with      string
	accounts, tags, paidFrom, others []string
}

func (d budgetDirective) once() bool { return d.period == "once" }

var (
	budgetHeader = regexp.MustCompile(`^(\d{4})[-/](\d{1,2})[-/](\d{1,2})\s+custom\s+"(budget|budget-plan|budget-adjust)"\s+(.*)$`)
	budgetValue  = regexp.MustCompile(`"((?:[^"\\]|\\.)*)"|;.*|[^\s"]+`)
	budgetMeta   = regexp.MustCompile(`^\s+([a-z][\w-]*):\s*(.*?)\s*$`)
)

// budgetValues reads the values of a line up to its comment, unquoted.
func budgetValues(text string) []string {
	values := []string{}
	for _, match := range budgetValue.FindAllStringSubmatch(text, -1) {
		switch {
		case strings.HasPrefix(match[0], ";"):
			return values
		case strings.HasPrefix(match[0], `"`):
			values = append(values, match[1])
		default:
			values = append(values, match[0])
		}
	}
	return values
}

func budgetDirectives(file string, lines []string) []budgetDirective {
	found := []budgetDirective{}
	for index := 0; index < len(lines); index++ {
		match := budgetHeader.FindStringSubmatch(strings.TrimSuffix(lines[index], "\r"))
		if match == nil {
			continue
		}
		directive := budgetDirective{file: file, start: index, end: index + 1, kind: match[4],
			date: match[1] + "-" + pad(match[2]) + "-" + pad(match[3])}
		for directive.end < len(lines) && strings.TrimSpace(lines[directive.end]) != "" && strings.TrimLeft(lines[directive.end], " \t") != lines[directive.end] {
			directive.meta(strings.TrimSuffix(lines[directive.end], "\r"))
			directive.end++
		}
		index = directive.end - 1
		values := budgetValues(match[5])
		if directive.kind == "budget-adjust" && len(values) == 3 {
			directive.key, directive.number, directive.currency = values[0], values[1], values[2]
		} else if directive.kind != "budget-adjust" && len(values) == 4 {
			directive.key, directive.period, directive.number, directive.currency = values[0], values[1], values[2], values[3]
		} else {
			continue
		}
		found = append(found, directive)
	}
	return found
}

func pad(number string) string {
	if len(number) == 1 {
		return "0" + number
	}
	return number
}

func (d *budgetDirective) meta(line string) {
	match := budgetMeta.FindStringSubmatch(line)
	value := ""
	if match != nil {
		value = strings.Join(budgetValues(match[2]), " ")
	}
	switch {
	case match == nil:
		d.others = append(d.others, line)
	case match[1] == "name":
		d.name = value
	case match[1] == "until":
		d.until = value
	case match[1] == "with":
		d.with = value
	case match[1] == "rollover":
		d.rollover = strings.ToLower(value)
		if d.rollover == "true" {
			d.rollover = "both"
		}
	case match[1] == "accounts":
		d.accounts = strings.Fields(value)
	case match[1] == "tags":
		d.tags = strings.Fields(value)
	case match[1] == "paid-from":
		d.paidFrom = strings.Fields(value)
	default:
		d.others = append(d.others, line)
	}
}

func (d budgetDirective) lines() []string {
	key := d.key
	if d.kind == "budget-plan" {
		key = `"` + key + `"`
	}
	lines := []string{fmt.Sprintf(`%s custom "%s" %s "%s" %s %s`, d.date, d.kind, key, d.period, d.number, d.currency)}
	quoted := func(name, value string) {
		if value != "" {
			lines = append(lines, "  "+name+`: "`+value+`"`)
		}
	}
	if d.kind == "budget" {
		quoted("name", d.name)
	} else {
		if d.until != "" {
			lines = append(lines, "  until: "+d.until)
		}
		quoted("accounts", strings.Join(d.accounts, " "))
		quoted("tags", strings.Join(d.tags, " "))
		quoted("paid-from", strings.Join(d.paidFrom, " "))
	}
	switch d.rollover {
	case "both":
		lines = append(lines, "  rollover: TRUE")
	case "left", "over":
		quoted("rollover", d.rollover)
	}
	return append(lines, d.others...)
}

// budgetFiles is the draft's files with budgets, and the App's own even when
// it is not there yet; new directives go at its end.
type budgetFiles struct {
	target  string
	names   []string
	lines   map[string][]string
	changed map[string]bool
}

func (p planning) budgetFiles() (*budgetFiles, error) {
	target := app.AppFilePath(p.files.root.FS(), p.files.entrypoint, budgetFileName)
	files := &budgetFiles{target: target, names: []string{target}, lines: map[string][]string{}, changed: map[string]bool{}}
	err := p.eachLedgerFile(func(name, text string) {
		lines := []string{}
		if text != "" {
			lines = strings.Split(strings.TrimSuffix(text, "\n"), "\n")
		}
		if name == target {
			files.lines[name] = lines
		} else if len(budgetDirectives(name, lines)) > 0 {
			files.lines[name], files.names = lines, append(files.names, name)
		}
	})
	return files, err
}

func (f *budgetFiles) directives() []budgetDirective {
	all := []budgetDirective{}
	for _, name := range f.names {
		all = append(all, budgetDirectives(name, f.lines[name])...)
	}
	return all
}

// remove deletes the directives that match.
func (f *budgetFiles) remove(matches func(budgetDirective) bool) {
	for _, name := range f.names {
		for _, directive := range slices.Backward(budgetDirectives(name, f.lines[name])) {
			if matches(directive) {
				f.lines[name] = slices.Delete(f.lines[name], directive.start, directive.end)
				f.changed[name] = true
			}
		}
	}
}

func (f *budgetFiles) add(lines ...string) {
	f.lines[f.target] = append(f.lines[f.target], lines...)
	f.changed[f.target] = true
}

// rekey gives the adjustments of a budget from a day on, and the directives of
// a renamed plan, their new key.
func (f *budgetFiles) rekey(old, key, from string, plans bool) {
	for _, directive := range f.directives() {
		lines := f.lines[directive.file]
		for at := directive.start; at < directive.end; at++ {
			match := budgetMeta.FindStringSubmatch(lines[at])
			adjustment := directive.kind == "budget-adjust" && directive.date >= from
			header := at == directive.start && directive.key == old && (adjustment || directive.kind == "budget-plan" && plans)
			if header || at > directive.start && adjustment && match != nil && match[1] == "with" {
				lines[at] = strings.Replace(lines[at], `"`+old+`"`, `"`+key+`"`, 1)
				f.changed[directive.file] = true
			}
		}
	}
}

func (p planning) saveBudgets(files *budgetFiles) error {
	for _, name := range files.names {
		if !files.changed[name] {
			continue
		}
		write := p.save
		if name != files.target {
			write = func(name, text string) error { return p.files.write(name, []byte(text)) }
		}
		if err := write(name, joinLines(files.lines[name])); err != nil {
			return err
		}
	}
	return nil
}

func budgetStart(period string, day time.Time) string {
	start, _ := app.LocalBudgetPeriod(period, day)
	return start.Format(time.DateOnly)
}

// budget is the directive in force on a day, nil when there is none.
func (f *budgetFiles) budget(key string, day time.Time) *budgetDirective {
	var found *budgetDirective
	all := f.directives()
	slices.SortStableFunc(all, func(a, b budgetDirective) int { return strings.Compare(a.date, b.date) })
	for at, directive := range all {
		if directive.kind == "budget-adjust" || directive.key != key {
			continue
		}
		if _, end := app.LocalBudgetPeriod(directive.period, day); directive.once() || directive.date <= end.Format(time.DateOnly) {
			found = &all[at]
		}
	}
	if found == nil || strings.Trim(found.number, "0.,") == "" {
		return nil
	}
	return found
}

func (p planning) getBudget(raw json.RawMessage) (any, error) {
	var input struct {
		Date string `json:"date"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	return p.session.Budgets(input.Date, p.now())
}

func (p planning) setBudget(raw json.RawMessage) (any, error) {
	var input struct {
		Budget   string    `json:"budget"`
		Name     *string   `json:"name"`
		Amount   string    `json:"amount"`
		Currency string    `json:"currency"`
		Period   string    `json:"period"`
		Accounts *[]string `json:"accounts"`
		Tags     *[]string `json:"tags"`
		PaidFrom *[]string `json:"paid_from"`
		Start    string    `json:"start"`
		Until    string    `json:"until"`
		Rollover string    `json:"rollover"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	amount := amountText(input.Amount)
	if !plainAmount.MatchString(amount) {
		return nil, fmt.Errorf("amount %q 要是不小于 0 的数字，最多两位小数", input.Amount)
	}
	if !strings.Contains(amount, ".") {
		amount += ".00"
	}
	files, err := p.budgetFiles()
	if err != nil {
		return nil, err
	}
	today, err := time.Parse(time.DateOnly, p.today())
	if err != nil {
		return nil, err
	}
	next, old := budgetDirective{period: "monthly"}, files.budget(input.Budget, today)
	switch {
	case old != nil:
		next = *old
		if next.kind == "budget" {
			next.accounts = []string{next.key}
		} else {
			next.name = next.key
		}
	case input.Budget != "":
		return nil, fmt.Errorf("没有叫 %q 的预算，先用 get_budget 查", input.Budget)
	}
	before := strings.TrimSpace(next.number + " " + next.currency)
	if old != nil && strings.Trim(amount, "0.") == "" {
		files.end(*old, today)
		files.dropAdjustments(*old, today)
		return map[string]any{"path": files.target, "budget": old.key, "ended": true, "before": before}, p.saveBudgets(files)
	}
	next.number = amount
	for _, field := range []struct {
		value string
		to    *string
	}{{input.Currency, &next.currency}, {input.Period, &next.period}, {input.Until, &next.until}} {
		if value := strings.TrimSpace(field.value); value != "" {
			*field.to = value
		}
	}
	if input.Name != nil {
		next.name = strings.TrimSpace(*input.Name)
	}
	for _, field := range []struct {
		value *[]string
		to    *[]string
	}{{input.Accounts, &next.accounts}, {input.Tags, &next.tags}, {input.PaidFrom, &next.paidFrom}} {
		if field.value != nil {
			*field.to = slices.Clone(*field.value)
		}
	}
	for at, tag := range next.tags {
		next.tags[at] = strings.TrimPrefix(strings.TrimSpace(tag), "#")
	}
	switch input.Rollover {
	case "":
	case "none":
		next.rollover = ""
	case "left", "over", "both":
		next.rollover = input.Rollover
	default:
		return nil, errors.New("rollover 只能是 none、left、over 或 both")
	}
	if err := p.checkBudget(next); err != nil {
		return nil, err
	}
	if next.once() {
		if input.Start != "" {
			next.date = input.Start
		} else if old == nil || !old.once() {
			next.date = p.today()
		}
		next.rollover = ""
		if !validDate(next.date) || !validDate(next.until) || next.until < next.date {
			return nil, errors.New("once 要有 start 和 until，写成 YYYY-MM-DD，until 不早于 start")
		}
	} else {
		next.date, next.until = budgetStart(next.period, today), ""
	}
	// Fava knows "budget"; what it cannot say goes in a "budget-plan", and so
	// does a second budget of a category, which goes by its name.
	single := len(next.accounts) == 1 && len(next.tags) == 0 && len(next.paidFrom) == 0 && !next.once()
	if single && next.name != "" && (old == nil || old.key != next.accounts[0]) && files.budget(next.accounts[0], today) != nil {
		single = false
	}
	if single {
		next.kind, next.key = "budget", next.accounts[0]
	} else {
		next.kind, next.key = "budget-plan", next.name
		if err := app.ValidateLocalBudgetName(next.name); err != nil {
			return nil, err
		}
	}
	if old == nil || old.key != next.key {
		if files.budget(next.key, today) != nil {
			return nil, fmt.Errorf("已经有 %q 这条预算了，要改它就把 budget 设成它", next.key)
		}
	}
	switch {
	case old == nil || old.key == next.key:
	case old.kind == "budget-plan" && next.kind == "budget-plan":
		// A new name is the same budget, its past included.
		files.rekey(old.key, next.key, "", true)
	default:
		files.end(*old, today)
		files.rekey(old.key, next.key, budgetStart(old.period, today), false)
	}
	files.remove(func(d budgetDirective) bool {
		return d.kind != "budget-adjust" && d.key == next.key && (d.once() || d.date >= next.date)
	})
	files.add(next.lines()...)
	if err := p.saveBudgets(files); err != nil {
		return nil, err
	}
	return map[string]any{"path": files.target, "budget": next.key, "from": next.date, "period": next.period, "amount": amount,
		"currency": next.currency, "before": before}, nil
}

// end stops a budget with this period, keeping the periods before.
func (f *budgetFiles) end(budget budgetDirective, day time.Time) {
	start := budgetStart(budget.period, day)
	f.remove(func(d budgetDirective) bool {
		return d.kind != "budget-adjust" && d.key == budget.key && (d.once() || budget.once() || d.date >= start)
	})
	if !slices.ContainsFunc(f.directives(), func(d budgetDirective) bool { return d.kind != "budget-adjust" && d.key == budget.key }) {
		return
	}
	f.add(budgetDirective{date: start, kind: budget.kind, key: budget.key, period: budget.period, number: "0.00", currency: budget.currency}.lines()...)
}

// dropAdjustments removes the adjustments of a budget that ended, so that a new
// one does not get them; what it was given goes back where that period still
// runs.
func (f *budgetFiles) dropAdjustments(budget budgetDirective, day time.Time) {
	from := func(d budgetDirective) string {
		if d.once() {
			return ""
		}
		return budgetStart(d.period, day)
	}
	own, starts := from(budget), map[string]string{}
	for _, item := range f.directives() {
		if item.kind == "budget-adjust" && item.with == budget.key {
			if giver := f.budget(item.key, day); giver != nil {
				starts[item.key] = from(*giver)
			}
		}
	}
	f.remove(func(d budgetDirective) bool {
		if d.kind != "budget-adjust" {
			return false
		}
		if d.key == budget.key {
			return d.date >= own
		}
		start, runs := starts[d.key]
		return d.with == budget.key && strings.HasPrefix(d.number, "-") && runs && d.date >= start
	})
}

func validDate(day string) bool {
	_, err := time.Parse(time.DateOnly, day)
	return err == nil
}

func (p planning) checkBudget(budget budgetDirective) error {
	switch {
	case strings.Trim(budget.number, "0.") == "":
		return errors.New("新预算的 amount 要大于 0；取消预算时 budget 填要取消的那条")
	case !commodityName.MatchString(budget.currency):
		return fmt.Errorf("currency %q 不是币种代码", budget.currency)
	case !slices.Contains(app.LocalBudgetPeriods, budget.period):
		return fmt.Errorf("period 只能是 %s", strings.Join(app.LocalBudgetPeriods, "、"))
	case strings.ContainsAny(budget.name, "\"\\\n\r"):
		return errors.New("name 不能有引号、反斜杠或换行")
	}
	for _, tag := range budget.tags {
		if tag == "" || strings.ContainsAny(tag, " \t\"\\\n\r") {
			return fmt.Errorf("tags 里的 %q 不是标签", tag)
		}
	}
	for _, account := range budget.accounts {
		if !strings.HasPrefix(account, "Expenses:") {
			return errors.New("accounts 只能是 Expenses: 开头的支出分类")
		}
	}
	for _, account := range slices.Concat(budget.accounts, budget.paidFrom) {
		if known, err := p.knownAccount(account); err != nil {
			return err
		} else if !known {
			return fmt.Errorf("账本里没有 %s 这个账户，先用 get_accounts 查", account)
		}
	}
	return nil
}

func (p planning) adjustBudget(raw json.RawMessage) (any, error) {
	var input struct {
		Budget string `json:"budget"`
		Amount string `json:"amount"`
		From   string `json:"from"`
		Date   string `json:"date"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	amount := amountText(input.Amount)
	number := strings.TrimPrefix(amount, "-")
	if !plainAmount.MatchString(number) || strings.Trim(number, "0.") == "" {
		return nil, fmt.Errorf("amount %q 要是不为 0 的数字，最多两位小数", input.Amount)
	}
	if !strings.Contains(number, ".") {
		number, amount = number+".00", amount+".00"
	}
	if input.Date == "" {
		input.Date = p.today()
	}
	day, err := time.Parse(time.DateOnly, input.Date)
	if err != nil {
		return nil, errors.New("date 要写成 YYYY-MM-DD")
	}
	files, err := p.budgetFiles()
	if err != nil {
		return nil, err
	}
	find := func(key string) (*budgetDirective, error) {
		budget := files.budget(key, day)
		if budget == nil {
			return nil, fmt.Errorf("%s 没有叫 %q 的预算，先用 get_budget 查", input.Date, key)
		}
		return budget, nil
	}
	budget, err := find(input.Budget)
	if err != nil {
		return nil, err
	}
	if input.From != "" {
		from, err := find(input.From)
		switch {
		case err != nil:
			return nil, err
		case from.key == budget.key || strings.HasPrefix(amount, "-"):
			return nil, errors.New("挪预算要两条不同的预算，amount 是正数")
		case from.currency != budget.currency:
			return nil, fmt.Errorf("两条预算币种不同（%s、%s），不能挪", from.currency, budget.currency)
		}
		files.add(adjustmentLines(from.within(input.Date), from.key, "-"+number, from.currency, budget.key)...)
	}
	files.add(adjustmentLines(budget.within(input.Date), budget.key, amount, budget.currency, input.From)...)
	if err := p.saveBudgets(files); err != nil {
		return nil, err
	}
	return map[string]any{"path": files.target, "budget": budget.key, "amount": amount, "currency": budget.currency, "from": input.From}, nil
}

// within moves a day into the days of a "once" budget.
func (d budgetDirective) within(day string) string {
	if !d.once() {
		return day
	}
	return min(max(day, d.date), d.until)
}

func adjustmentLines(day, key, amount, currency, with string) []string {
	lines := []string{fmt.Sprintf(`%s custom "budget-adjust" "%s" %s %s`, day, key, amount, currency)}
	if with != "" {
		lines = append(lines, `  with: "`+with+`"`)
	}
	return lines
}
