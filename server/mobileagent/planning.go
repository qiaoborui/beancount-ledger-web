package mobileagent

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/MichaelKinsy/PiG/agent"

	"github.com/borui/beancount-ledger-web/server/internal/app"
)

// Pilot's tools for the App's 预算, 周期记账, 汇率与价格 and 账本体检 pages. The
// read tools take the numbers the pages show; the write tools edit the draft
// the way the pages edit the ledger, so a change shows up there whoever made
// it. LedgerBudget.swift, LedgerRecurring.swift and LedgerPrices.swift are the
// other half of the file formats, and must be edited together with this file.

const planningPrompt = `

预算、周期记账、价格和账本体检：
- App 有「预算」「周期记账」「汇率与价格」「账本体检」页面，数据都在账本里。用下面的专门工具读写，不要自己翻文件或手写这些指令；写完和其他改动一样要 bean_check。
- 预算：「这个月还能花多少」「餐饮超了吗」用 get_budget，不要用汇总自己推。「餐饮预算改成 2000」用 set_budget，默认从本月起以后每月都用新数字；用户说「只有这个月」才用 scope=month；金额 0 是取消预算。预算只能设在支出分类上，按月算，上级分类的预算包含它下面没有单独预算的分类。
- 周期记账：「房租每月 1 号提醒我记」用 set_recurring 建账单（缺金额、付款账户或分类而账本里查不到时 ask_user）。到期不会自动入账，用户在周期记账页确认；用户让你记某一期时用 record_recurring，它会同时写交易并把下次日期往后移，不要另外手写交易。用户要提醒时再用 update_app_settings 打开 reminders.recurring。
- 价格：get_prices 看账本里最新的汇率和价格。App 会自动更新汇率；用户告诉你股票、基金价格或汇率时用 set_price 写入，不要编造价格。
- 账本体检：用户说「检查一下账本」「有没有记重」时用 check_ledger。它只列疑点：assertion 断言和账面对不上，recurring 周期账单到期没记，duplicate 疑似重复，uncategorized 还没分类，unusual 金额远高于这个商户平时。逐条查证后再改：重复的先比对商户、来源和单号，确认是同一笔才删一条，并说明删的是哪条；断言对不上先找漏记、重复或记错账户的交易，不要用改断言或加调整分录来凑平；recurring 里的 transactions 是可能已经手动记过的交易，记过的用 record_recurring 的 skip 跳过。拿不准的用 ask_user。`

// planning is the ledger a turn's planning tools read and, when it may edit,
// the draft they change.
type planning struct {
	session *app.LocalAgentSession
	files   *scratch
	now     func() time.Time
}

func (p planning) today() string { return p.now().Format(time.DateOnly) }

func (p planning) tools() []agent.AgentTool {
	str := func(description string) map[string]any {
		return map[string]any{"type": "string", "description": description}
	}
	number := func(description string) map[string]any {
		return map[string]any{"type": "integer", "description": description}
	}
	boolean := func(description string) map[string]any {
		return map[string]any{"type": "boolean", "description": description}
	}
	tools := []agent.AgentTool{
		fileTool{name: "get_budget", title: "读取预算",
			description: "读取某个月的预算：每个分类的预算、已花、剩余和前几个月的花费，合计，本月剩余天数，月底预计花费，以及没有预算的支出。金额是主单位。读的是改动前的账本。",
			parameters: objectParameters(map[string]any{"month": str("YYYY-MM，默认本月"),
				"currency": str("折算币种，默认账本的本位币")}), run: p.getBudget},
		fileTool{name: "get_recurring", title: "读取周期账单",
			description: "列出周期账单：名称、金额、账户、周期、下次日期，以及到今天为止待记账的日期（due）。",
			parameters:  objectParameters(nil), run: p.getRecurring},
		fileTool{name: "get_prices", title: "读取汇率和价格",
			description: "列出账本里每个币种、股票或基金最新的价格和日期。",
			parameters:  objectParameters(map[string]any{"commodity": str("只看这个代码，例如 USD；默认全部")}), run: p.getPrices},
		fileTool{name: "check_ledger", title: "账本体检",
			description: "按固定规则检查账本，列出疑点：断言对不上、周期账单到期没记、最近半年的疑似重复、未分类和异常金额。counts 是每类的总数，每类最多列 50 条。读的是改动前的账本。",
			parameters:  objectParameters(nil), run: p.checkLedger},
	}
	if p.files == nil {
		return tools
	}
	return append(tools,
		fileTool{name: "set_budget", title: "修改预算",
			description: "设定一个支出分类的月预算，写进草稿。已有的预算会被替换。",
			parameters: objectParameters(map[string]any{"account": str("支出分类账户，例如 Expenses:Food"),
				"amount": str("每月金额，例如 2000；0 表示取消预算"), "currency": str("币种，例如 CNY"),
				"month": str("从哪个月开始，YYYY-MM，默认本月"),
				"scope": map[string]any{"type": "string", "enum": []string{"onward", "month"},
					"description": "onward（默认）从这个月起每月都用；month 只改这一个月，下个月恢复原来的预算"}},
				"account", "amount", "currency"), run: p.setBudget},
		fileTool{name: "set_recurring", title: "修改周期账单",
			description: "新建或修改一个周期账单，写进草稿。不带 id 是新建，要给 name、amount、currency、from、to 和 start；带 id 只改给出的字段。改每月几号或周期时给新的 start。",
			parameters: objectParameters(map[string]any{"id": str("要修改的账单 id，来自 get_recurring；新建时不填"),
				"name": str("名称，例如 房租"), "amount": str("每期金额，正数"), "currency": str("币种，例如 CNY"),
				"from":     str("钱从哪个账户出：付款账户；收入类账单写 Income: 账户"),
				"to":       str("钱到哪个账户：支出分类；收入或转账写收款账户"),
				"interval": number("每几个周期一次，默认 1"),
				"unit":     map[string]any{"type": "string", "enum": []string{"day", "week", "month", "year"}, "description": "周期单位，默认 month"},
				"start":    str("第一期要记的日期 YYYY-MM-DD，一般是今天或之后的下一次，写过去的日期会补出之前每一期；之后都从这天推算；31 号在小月落在最后一天"),
				"next":     str("下一期待记的日期，默认和 start 相同"), "until": str("最后一天，不填一直继续；空字符串取消结束日期"),
				"payee": str("交易对方，可不填"), "paused": boolean("暂停")}), run: p.setRecurring},
		fileTool{name: "delete_recurring", title: "删除周期账单",
			description: "删除一个周期账单，写进草稿。已经入账的交易保留。",
			parameters:  objectParameters(map[string]any{"id": str("账单 id，来自 get_recurring")}, "id"), run: p.deleteRecurring},
		fileTool{name: "record_recurring", title: "记周期账单",
			description: "把一个周期账单从最早的待记日期开始入账：写交易并把下次日期往后移，写进草稿。skip 只移日期不写交易。",
			parameters: objectParameters(map[string]any{"id": str("账单 id，来自 get_recurring"),
				"count":  number("处理几期，默认 1"),
				"amount": str("这一期的实际金额，和账单不同时填；只能配 count=1"),
				"date":   str("实际日期 YYYY-MM-DD，和到期日不同时填；只能配 count=1"),
				"skip":   boolean("跳过，不写交易；这一期不用付，或已经手动记过")}, "id"), run: p.recordRecurring},
		fileTool{name: "set_price", title: "写入价格",
			description: "写入某天的汇率、股票或基金价格，写进草稿。同一天同一对已有的由 App 写入的价格会被替换。",
			parameters: objectParameters(map[string]any{"commodity": str("币种、股票或基金代码，例如 USD"),
				"price": str("一单位的价格，例如 7.0449"), "currency": str("计价币种，例如 CNY"),
				"date": str("日期 YYYY-MM-DD，默认今天")}, "commodity", "price", "currency"), run: p.setPrice},
	)
}

// MARK: Reading

func (p planning) getBudget(raw json.RawMessage) (any, error) {
	var input struct {
		Month    string `json:"month"`
		Currency string `json:"currency"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	return p.session.Budget(input.Month, input.Currency, p.now())
}

func (p planning) getPrices(raw json.RawMessage) (any, error) {
	var input struct {
		Commodity string `json:"commodity"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	prices, err := p.session.Prices(input.Commodity)
	if err != nil {
		return nil, err
	}
	return map[string]any{"prices": prices}, nil
}

func (p planning) checkLedger(json.RawMessage) (any, error) { return p.session.Check(p.now()) }

type listedRecurring struct {
	app.RecurringRule
	Due []string `json:"due"`
}

func (p planning) getRecurring(json.RawMessage) (any, error) {
	// The committed read also checks that amounts may be read.
	file, err := p.session.Recurring()
	if err != nil {
		return nil, err
	}
	if p.files != nil {
		if _, file, err = p.recurringDraft(); err != nil {
			return nil, err
		}
	}
	rules, unreadable := file.Rules()
	listed := make([]listedRecurring, 0, len(rules))
	for _, rule := range rules {
		listed = append(listed, listedRecurring{rule, rule.Due(p.today())})
	}
	result := map[string]any{"rules": listed, "today": p.today()}
	if unreadable > 0 {
		result["unreadable"] = fmt.Sprintf("有 %d 条写法无法识别，在 %s 里", unreadable, app.RecurringFileName)
	}
	return result, nil
}

// MARK: The draft's files

// text reads a draft file; a missing one is empty.
func (p planning) text(name string) (string, error) {
	_, data, err := p.files.read(name)
	if errors.Is(err, fs.ErrNotExist) {
		return "", nil
	}
	return string(data), err
}

func (p planning) place(name string) (string, error) {
	entry, err := p.text(p.files.entrypoint)
	return app.AppLayoutPath([]byte(entry), name), err
}

// save writes a draft file and makes it reachable from the entry file, as the
// App does: listed there, or in the index of the App's own directory.
func (p planning) save(name, text string) error {
	if err := p.files.write(name, []byte(text)); err != nil {
		return err
	}
	if name == p.files.entrypoint {
		return nil
	}
	if !strings.HasPrefix(name, app.ManagedSubtreeDir+"/") {
		return p.include(name, p.files.entrypoint, "")
	}
	index := app.ManagedSubtreeDir + "/index.bean"
	header := "; BeanPilot 写入的交易、账户和导入账单都在这个目录里。\n; 入口文件只 include 这一个文件，其余结构保持你自己的。\n"
	if err := p.include(name, index, header); err != nil {
		return err
	}
	return p.include(index, p.files.entrypoint, "")
}

func (p planning) include(target, parent, header string) error {
	text, err := p.text(parent)
	if err != nil {
		return err
	}
	if text == "" {
		text = header
	}
	relative, err := filepath.Rel(path.Dir(parent), target)
	if err != nil {
		return err
	}
	line := `include "` + filepath.ToSlash(relative) + `"`
	for _, existing := range strings.Split(text, "\n") {
		if strings.TrimSpace(existing) == line {
			return nil
		}
	}
	if text != "" && !strings.HasSuffix(text, "\n") {
		text += "\n"
	}
	return p.files.write(parent, []byte(text+line+"\n"))
}

// knownAccount reports whether the draft opens the account, or one below it.
func (p planning) knownAccount(account string) (bool, error) {
	open := regexp.MustCompile(`(?m)^\d{4}[-/]\d{1,2}[-/]\d{1,2}\s+open\s+` + regexp.QuoteMeta(account) + `(?:[:\s]|$)`)
	found := false
	err := p.eachLedgerFile(func(_, text string) { found = found || open.MatchString(text) })
	return found, err
}

func (p planning) eachLedgerFile(visit func(name, text string)) error {
	return fs.WalkDir(p.files.root.FS(), ".", func(name string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if name != "." && strings.HasPrefix(d.Name(), ".") {
			if d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if !d.Type().IsRegular() || path.Ext(name) != ".bean" {
			return nil
		}
		data, err := p.files.root.ReadFile(name)
		if err != nil {
			return err
		}
		visit(name, string(data))
		return nil
	})
}

var (
	plainAmount   = regexp.MustCompile(`^\d{1,12}(\.\d{1,2})?$`)
	plainPrice    = regexp.MustCompile(`^\d{1,12}(\.\d{1,12})?$`)
	commodityName = regexp.MustCompile(`^[A-Z](?:[A-Z0-9'._-]{0,22}[A-Z0-9])?$`)
	budgetLine    = regexp.MustCompile(`^(\d{4})[-/](\d{1,2})[-/]\d{1,2}\s+custom\s+"budget"\s+(Expenses:[^\s"]+)\s+"monthly"\s+([\d,.]+)\s+(\S+)`)
	priceLine     = regexp.MustCompile(`^(\d{4}-\d{2}-\d{2}) price ([A-Z][A-Z0-9'._-]*) ([+-]?[\d,]*\.?\d+) ([A-Z][A-Z0-9'._-]*)$`)
)

func amountText(raw string) string {
	return strings.ReplaceAll(strings.TrimSpace(raw), ",", "")
}

// MARK: Budgets

const budgetFileName = "budgets.bean"

type budgetDirective struct {
	start, end                       int
	month, account, number, currency string
}

func budgetDirectives(lines []string) []budgetDirective {
	found := []budgetDirective{}
	for index := 0; index < len(lines); index++ {
		match := budgetLine.FindStringSubmatch(lines[index])
		if match == nil {
			continue
		}
		end := index + 1
		for end < len(lines) && strings.TrimSpace(lines[end]) != "" && strings.TrimLeft(lines[end], " \t") != lines[end] {
			end++
		}
		month := match[2]
		if len(month) == 1 {
			month = "0" + month
		}
		found = append(found, budgetDirective{index, end, match[1] + "-" + month, match[3], match[4], match[5]})
		index = end - 1
	}
	return found
}

func (p planning) setBudget(raw json.RawMessage) (any, error) {
	var input struct {
		Account  string `json:"account"`
		Amount   string `json:"amount"`
		Currency string `json:"currency"`
		Month    string `json:"month"`
		Scope    string `json:"scope"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	account, amount, currency := strings.TrimSpace(input.Account), amountText(input.Amount), strings.TrimSpace(input.Currency)
	if input.Month == "" {
		input.Month = p.today()[:7]
	}
	month, err := time.Parse("2006-01", input.Month)
	switch {
	case err != nil:
		return nil, errors.New("month 要写成 YYYY-MM")
	case !plainAmount.MatchString(amount):
		return nil, fmt.Errorf("amount %q 要是不小于 0 的数字，最多两位小数", input.Amount)
	case !commodityName.MatchString(currency):
		return nil, fmt.Errorf("currency %q 不是币种代码", input.Currency)
	case !strings.HasPrefix(account, "Expenses:"):
		return nil, errors.New("预算只能设在 Expenses: 开头的支出分类上")
	case input.Scope != "" && input.Scope != "onward" && input.Scope != "month":
		return nil, errors.New("scope 只能是 onward 或 month")
	}
	if known, err := p.knownAccount(account); err != nil || !known {
		if err == nil {
			err = fmt.Errorf("账本里没有 %s 这个分类，先用 get_accounts 查", account)
		}
		return nil, err
	}
	if !strings.Contains(amount, ".") {
		amount += ".00"
	}
	target := app.AppFilePath(p.files.root.FS(), p.files.entrypoint, budgetFileName)
	next := month.AddDate(0, 1, 0).Format("2006-01")
	files := map[string][]string{target: {}}
	previous, resumes := budgetDirective{number: "0.00", currency: currency}, false
	names := []string{}
	if err := p.eachLedgerFile(func(name, text string) {
		lines := strings.Split(strings.TrimSuffix(text, "\n"), "\n")
		if text == "" {
			lines = []string{}
		}
		directives := budgetDirectives(lines)
		if len(directives) == 0 && name != target {
			return
		}
		files[name] = lines
		names = append(names, name)
		for _, directive := range directives {
			if directive.account != account {
				continue
			}
			resumes = resumes || directive.month == next
			if directive.month <= input.Month && directive.month >= previous.month {
				previous = directive
			}
		}
	}); err != nil {
		return nil, err
	}
	changed := map[string]bool{target: true}
	for _, name := range names {
		directives := budgetDirectives(files[name])
		for _, directive := range slices.Backward(directives) {
			if directive.account == account && (directive.month == input.Month || input.Scope != "month" && directive.month > input.Month) {
				files[name] = slices.Delete(files[name], directive.start, directive.end)
				changed[name] = true
			}
		}
	}
	write := func(month, number, currency string) {
		files[target] = append(files[target], fmt.Sprintf(`%s-01 custom "budget" %s "monthly" %s %s`, month, account, number, currency))
	}
	write(input.Month, amount, currency)
	// The month after goes back to what it was, unless it has its own.
	if input.Scope == "month" && !resumes {
		write(next, previous.number, previous.currency)
	}
	for _, name := range names {
		if changed[name] && name != target {
			if err := p.files.write(name, []byte(joinLines(files[name]))); err != nil {
				return nil, err
			}
		}
	}
	if err := p.save(target, joinLines(files[target])); err != nil {
		return nil, err
	}
	return map[string]any{"path": target, "account": account, "month": input.Month, "amount": amount, "currency": currency,
		"onlyThisMonth": input.Scope == "month", "before": previous.number + " " + previous.currency}, nil
}

func joinLines(lines []string) string {
	if len(lines) == 0 {
		return ""
	}
	return strings.Join(lines, "\n") + "\n"
}

// MARK: Recurring entries

func (p planning) recurringDraft() (string, *app.RecurringFile, error) {
	name := app.AppFilePath(p.files.root.FS(), p.files.entrypoint, app.RecurringFileName)
	text, err := p.text(name)
	return name, app.ParseRecurringFile(text), err
}

func findRule(file *app.RecurringFile, id string) (app.RecurringRule, error) {
	rules, _ := file.Rules()
	for _, rule := range rules {
		if rule.ID == strings.TrimSpace(id) {
			return rule, nil
		}
	}
	return app.RecurringRule{}, fmt.Errorf("没有 id 为 %q 的周期账单，先用 get_recurring 查", id)
}

func (p planning) setRecurring(raw json.RawMessage) (any, error) {
	var input struct {
		ID       string  `json:"id"`
		Name     *string `json:"name"`
		Amount   *string `json:"amount"`
		Currency *string `json:"currency"`
		From     *string `json:"from"`
		To       *string `json:"to"`
		Interval *int    `json:"interval"`
		Unit     *string `json:"unit"`
		Start    *string `json:"start"`
		Next     *string `json:"next"`
		Until    *string `json:"until"`
		Payee    *string `json:"payee"`
		Paused   *bool   `json:"paused"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	name, file, err := p.recurringDraft()
	if err != nil {
		return nil, err
	}
	id := make([]byte, 4)
	if _, err := rand.Read(id); err != nil {
		return nil, err
	}
	rule := app.RecurringRule{ID: hex.EncodeToString(id), Interval: 1, Unit: "month"}
	if input.ID != "" {
		if rule, err = findRule(file, input.ID); err != nil {
			return nil, err
		}
	} else if input.Start == nil {
		return nil, errors.New("新建周期账单要给 start（第一期的日期）")
	}
	before := rule
	set := func(field *string, value *string) {
		if value != nil {
			*field = strings.TrimSpace(*value)
		}
	}
	set(&rule.Name, input.Name)
	set(&rule.Currency, input.Currency)
	set(&rule.From, input.From)
	set(&rule.To, input.To)
	set(&rule.Unit, input.Unit)
	set(&rule.Until, input.Until)
	set(&rule.Payee, input.Payee)
	if input.Amount != nil {
		rule.Amount = amountText(*input.Amount)
	}
	if input.Interval != nil {
		rule.Interval = *input.Interval
	}
	if input.Paused != nil {
		rule.Paused = *input.Paused
	}
	switch {
	case input.Start != nil:
		rule.Start = strings.TrimSpace(*input.Start)
		rule.Next = rule.Start
		// The periods already dealt with stay so under the new schedule.
		if waiting, err := time.Parse(time.DateOnly, before.Next); err == nil {
			rule.Next = rule.PeriodAfter(waiting.AddDate(0, 0, -1).Format(time.DateOnly))
		}
	case rule.Unit != before.Unit || rule.Interval != before.Interval:
		// A changed schedule counts from the period it is waiting on.
		rule.Start = rule.Next
	}
	set(&rule.Next, input.Next)
	if err := rule.Validate(); err != nil {
		return nil, err
	}
	for _, account := range []string{rule.From, rule.To} {
		if known, err := p.knownAccount(account); err != nil || !known {
			if err == nil {
				err = fmt.Errorf("账本里没有开户 %s，先用 get_accounts 查", account)
			}
			return nil, err
		}
	}
	if err := file.Save(rule); err != nil {
		return nil, err
	}
	if err := p.save(name, file.Text()); err != nil {
		return nil, err
	}
	return map[string]any{"path": name, "created": input.ID == "", "rule": listedRecurring{rule, rule.Due(p.today())}}, nil
}

func (p planning) deleteRecurring(raw json.RawMessage) (any, error) {
	var input struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	name, file, err := p.recurringDraft()
	if err != nil {
		return nil, err
	}
	rule, err := findRule(file, input.ID)
	if err != nil {
		return nil, err
	}
	file.Remove(rule.ID)
	return map[string]any{"path": name, "deleted": rule.Name}, p.save(name, file.Text())
}

func (p planning) recordRecurring(raw json.RawMessage) (any, error) {
	var input struct {
		ID     string `json:"id"`
		Count  int    `json:"count"`
		Amount string `json:"amount"`
		Date   string `json:"date"`
		Skip   bool   `json:"skip"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	name, file, err := p.recurringDraft()
	if err != nil {
		return nil, err
	}
	rule, err := findRule(file, input.ID)
	if err != nil {
		return nil, err
	}
	count, amount := max(input.Count, 1), amountText(input.Amount)
	due := rule.Due(p.today())
	switch {
	case len(due) < count:
		return nil, fmt.Errorf("「%s」到今天只有 %d 期待记（下次 %s）", rule.Name, len(due), rule.Next)
	case count > 1 && (amount != "" || input.Date != ""):
		return nil, errors.New("amount 和 date 只能在 count 为 1 时用")
	case amount != "" && !plainAmount.MatchString(amount):
		return nil, fmt.Errorf("amount %q 要是正数，最多两位小数", input.Amount)
	}
	if amount == "" {
		amount = rule.Amount
	}
	if input.Date != "" {
		if _, err := time.Parse(time.DateOnly, input.Date); err != nil {
			return nil, errors.New("date 要写成 YYYY-MM-DD")
		}
	}
	written := []string{}
	for _, period := range due[:count] {
		rule.Next = rule.PeriodAfter(period)
		if input.Skip {
			continue
		}
		date := period
		if input.Date != "" {
			date = input.Date
		}
		month, err := p.place("transactions/" + date[:4] + "/" + date[5:7] + ".bean")
		if err != nil {
			return nil, err
		}
		text, err := p.text(month)
		if err != nil {
			return nil, err
		}
		if text = strings.TrimRight(text, "\n"); text != "" {
			text += "\n\n"
		}
		if err := p.save(month, text+rule.Entry(date, amount)); err != nil {
			return nil, err
		}
		written = append(written, date)
	}
	if err := file.Save(rule); err != nil {
		return nil, err
	}
	if err := p.save(name, file.Text()); err != nil {
		return nil, err
	}
	return map[string]any{"rule": rule.Name, "amount": amount + " " + rule.Currency, "recorded": written,
		"skipped": input.Skip, "next": rule.Next}, nil
}

// MARK: Prices

const pricesHeader = "; BeanPilot 写入的汇率和价格。"

func (p planning) setPrice(raw json.RawMessage) (any, error) {
	var input struct {
		Commodity string `json:"commodity"`
		Price     string `json:"price"`
		Currency  string `json:"currency"`
		Date      string `json:"date"`
	}
	if err := json.Unmarshal(raw, &input); err != nil {
		return nil, err
	}
	commodity, currency := strings.ToUpper(strings.TrimSpace(input.Commodity)), strings.ToUpper(strings.TrimSpace(input.Currency))
	price := amountText(input.Price)
	if input.Date == "" {
		input.Date = p.today()
	}
	if _, err := time.Parse(time.DateOnly, input.Date); err != nil {
		return nil, errors.New("date 要写成 YYYY-MM-DD")
	}
	if !commodityName.MatchString(commodity) || !commodityName.MatchString(currency) || commodity == currency {
		return nil, errors.New("commodity 和 currency 要是两个不同的代码，例如 USD 和 CNY")
	}
	if !plainPrice.MatchString(price) || strings.Trim(price, "0.") == "" {
		return nil, fmt.Errorf("price %q 要是大于 0 的数字", input.Price)
	}
	name, err := p.place("prices/" + input.Date[:4] + ".bean")
	if err != nil {
		return nil, err
	}
	text, err := p.text(name)
	if err != nil {
		return nil, err
	}
	// The App rewrites its price files whole, so it keeps out of one that
	// holds anything else.
	entries := map[[3]string]string{}
	for _, line := range strings.Split(strings.ReplaceAll(text, "\r\n", "\n"), "\n") {
		if strings.TrimSpace(line) == "" || line == pricesHeader {
			continue
		}
		match := priceLine.FindStringSubmatch(line)
		if match == nil {
			return nil, fmt.Errorf("%s 里有手写的内容，不能自动改；请用 edit_file 改，或问用户", name)
		}
		entries[[3]string{match[1], match[2], match[4]}] = line
	}
	line := fmt.Sprintf("%s price %s %s %s", input.Date, commodity, price, currency)
	entries[[3]string{input.Date, commodity, currency}] = line
	keys := make([][3]string, 0, len(entries))
	for key := range entries {
		keys = append(keys, key)
	}
	sort.Slice(keys, func(i, j int) bool { return slices.Compare(keys[i][:], keys[j][:]) < 0 })
	lines := []string{pricesHeader}
	for _, key := range keys {
		lines = append(lines, entries[key])
	}
	return map[string]any{"path": name, "written": line}, p.save(name, joinLines(lines))
}
