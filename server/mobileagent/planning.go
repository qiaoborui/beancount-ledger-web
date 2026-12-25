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

// Pilot's tools for the App's 预算, 周期记账 and 汇率与价格 pages. The
// read tools take the numbers the pages show; the write tools edit the draft
// the way the pages edit the ledger, so a change shows up there whoever made
// it. LedgerBudgetFile.swift, LedgerRecurring.swift and LedgerPrices.swift are the
// other half of the file formats, and must be edited together with this file.

const planningPrompt = `

预算、周期记账和价格：
- App 有「预算」「周期记账」「汇率与价格」页面，数据都在账本里。用下面的专门工具读写，不要自己翻文件或手写这些指令；写完和其他改动一样要 bean_check。
- 预算：「还能花多少」「餐饮超了吗」用 get_budget，不要用汇总自己推。每条预算各算各的：可以管一个或几个分类、某个标签、某个付款账户，按周、月、季、年重算，或只管一段日期（once，适合旅行）。同一笔支出可以算进几条预算，所以不要把几条加起来当总预算。「餐饮预算改成 2000」用 set_budget，从这一期起一直用新数字；「这个月多给 200」「从购物挪 100 过来」用 adjust_budget，只影响这一期。上级分类的预算包含它下面所有分类。金额 0 是取消预算。
- 周期记账：「房租每月 1 号提醒我记」用 set_recurring 建账单（缺金额、付款账户或分类而账本里查不到时 ask_user）。到期不会自动入账，用户在周期记账页确认；用户让你记某一期时用 record_recurring，它会同时写交易并把下次日期往后移，不要另外手写交易。用户要提醒时再用 update_app_settings 打开 reminders.recurring。
- 价格：get_prices 看账本里最新的汇率和价格。App 会自动更新汇率；用户告诉你股票、基金价格或汇率时用 set_price 写入，不要编造价格。`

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
	list := func(description string) map[string]any {
		return map[string]any{"type": "array", "items": map[string]any{"type": "string"}, "description": description}
	}
	boolean := func(description string) map[string]any {
		return map[string]any{"type": "boolean", "description": description}
	}
	tools := []agent.AgentTool{
		fileTool{name: "get_budget", title: "读取预算",
			description: "读取某一天生效的全部预算：每条管什么、周期、额度（含上期结转和临时加减）、已花、剩余、剩余天数、花在哪、前几期花费，以及当月没有预算管的支出。金额是主单位，每条用自己的币种。读的是改动前的账本。",
			parameters:  objectParameters(map[string]any{"date": str("YYYY-MM-DD，默认今天；看以前某一期就给那一期里的一天")}), run: p.getBudget},
		fileTool{name: "get_recurring", title: "读取周期账单",
			description: "列出周期账单：名称、金额、账户、周期、下次日期，以及到今天为止待记账的日期（due）。",
			parameters:  objectParameters(nil), run: p.getRecurring},
		fileTool{name: "get_prices", title: "读取汇率和价格",
			description: "列出账本里每个币种、股票或基金最新的价格和日期。",
			parameters:  objectParameters(map[string]any{"commodity": str("只看这个代码，例如 USD；默认全部")}), run: p.getPrices},
	}
	if p.files == nil {
		return tools
	}
	return append(tools,
		fileTool{name: "set_budget", title: "修改预算",
			description: "新建或修改一条预算，写进草稿，从这一期起生效，以前的期不变。只管一个分类时给 accounts 一个分类；这个分类已经有预算、想再加一条（例如按周）时也要给 name；管几个分类、标签、付款账户或一段日期时必须给 name。改已有的预算时 budget 填 get_budget 里的 budget，没给的字段保持原样。",
			parameters: objectParameters(map[string]any{"budget": str("要改的预算，来自 get_budget 的 budget；新建时不填"),
				"name":      str("名称，例如 打车；只管一个分类时可不填"),
				"amount":    str("每期金额，例如 2000；0 表示取消这条预算"),
				"currency":  str("币种，例如 CNY；改已有的预算可不填"),
				"period":    map[string]any{"type": "string", "enum": app.LocalBudgetPeriods, "description": "周期，默认 monthly；once 只管 start 到 until 这一段"},
				"accounts":  list("支出分类账户，例如 Expenses:Food；不填且有标签或付款账户时算所有支出"),
				"tags":      list("只算带这些标签之一的交易，不带 #"),
				"paid_from": list("只算从这些账户付的交易"),
				"start":     str("once 的第一天 YYYY-MM-DD"), "until": str("once 的最后一天 YYYY-MM-DD"),
				"rollover": map[string]any{"type": "string", "enum": []string{"none", "left", "over", "both"},
					"description": "到期后：left 没花完的留到下一期，over 超出的从下一期扣，both 两样都要，none（默认）都不要"}},
				"amount"), run: p.setBudget},
		fileTool{name: "adjust_budget", title: "临时加减预算",
			description: "只给这一期加或减额度，下一期恢复，写进草稿。给 from 就是从另一条同币种预算挪过来。",
			parameters: objectParameters(map[string]any{"budget": str("预算，来自 get_budget 的 budget"),
				"amount": str("加多少，例如 200；负数是减"), "from": str("从哪条预算挪，来自 get_budget 的 budget；不挪就不填"),
				"date": str("那一期里的一天 YYYY-MM-DD，默认今天")}, "budget", "amount"), run: p.adjustBudget},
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
	priceLine     = regexp.MustCompile(`^(\d{4}-\d{2}-\d{2}) price ([A-Z][A-Z0-9'._-]*) ([+-]?[\d,]*\.?\d+) ([A-Z][A-Z0-9'._-]*)$`)
)

func amountText(raw string) string {
	return strings.ReplaceAll(strings.TrimSpace(raw), ",", "")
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

func joinLines(lines []string) string {
	if len(lines) == 0 {
		return ""
	}
	return strings.Join(lines, "\n") + "\n"
}
