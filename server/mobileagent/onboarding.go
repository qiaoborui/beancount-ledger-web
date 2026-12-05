package mobileagent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/MichaelKinsy/PiG/agent"
	"github.com/MichaelKinsy/PiG/ai"
)

// Onboarding is the ledger-less mode of a turn: the model builds the plan of
// a first ledger through draft tools, and the shell creates the ledger only
// after the user confirms. The shell owns the draft and sends it with every
// turn; nothing here touches a file.

const (
	maxOnboardingAccounts   = 60
	maxOnboardingCategories = 80
	maxOnboardingNameRunes  = 40
	maxOnboardingTitleRunes = 60
	maxOnboardingPathBytes  = 120
)

// onboardingStateV1 is the draft and whether the model presented it as
// ready; it travels in the request and comes back in the response.
type onboardingStateV1 struct {
	Draft onboardingDraftV1 `json:"draft"`
	Ready bool              `json:"ready"`
}

type onboardingDraftV1 struct {
	Title    string `json:"title"`
	Currency string `json:"currency"`
	// StartDate dates the opening balances; empty means the day the ledger
	// is created.
	StartDate         string                 `json:"startDate"`
	Accounts          []onboardingAccountV1  `json:"accounts"`
	IncomeCategories  []onboardingCategoryV1 `json:"incomeCategories"`
	ExpenseCategories []onboardingCategoryV1 `json:"expenseCategories"`
	// Storage is where the ledger lives: "device", "icloud" or "git"; empty
	// is not decided yet, which creates it on the device.
	Storage string `json:"storage,omitempty"`
	// Remote is the empty Git repository a "git" ledger is pushed to. Its
	// token never travels here; the app keeps it in its card.
	Remote string `json:"remote,omitempty"`
	// ImportChannels are where the user's bills come from, by import
	// provider id; "manual" is keeping the books by hand.
	ImportChannels []string `json:"importChannels,omitempty"`
	// CardsBound is set once the user was asked which bank cards their
	// Alipay and WeChat are linked to. Until then an import configuration
	// falls back to the first card of each kind; after it, only the cards
	// they named are written.
	CardsBound bool `json:"cardsBound,omitempty"`
}

// onboardingStorages and onboardingChannels are the values the setup cards
// offer; the app renders their titles.
var onboardingStorages = map[string]bool{"device": true, "icloud": true, "git": true}

var onboardingChannels = []string{"alipay", "wechat", "cmb-checking", "cmb", "ccb-credit", "hsbchk-credit", "meituan", "manual"}

// onboardingCards are the native cards the model can show in place of a
// question: the user fills them in the app, which edits the draft itself.
var onboardingCards = []string{"accounts", "balances", "categories", "storage", "imports"}

type onboardingAccountV1 struct {
	Kind    string `json:"kind"`
	Name    string `json:"name"`
	Account string `json:"account"`
	// Currency is empty for the ledger's currency.
	Currency string `json:"currency"`
	// OpeningBalance is a plain non-negative decimal, or empty; for a
	// liability it is the amount owed.
	OpeningBalance string `json:"openingBalance"`
	// Tail is the last four digits of a bank or credit card; Alipay and
	// WeChat bills name a card by it, so it tells two cards of one bank apart.
	Tail string `json:"tail,omitempty"`
	// PayVia are the wallets this card is linked to: "alipay", "wechat".
	PayVia []string `json:"payVia,omitempty"`
}

type onboardingCategoryV1 struct {
	Name    string `json:"name"`
	Account string `json:"account"`
}

// onboardingKinds maps each account kind to the root its path must sit under.
var onboardingKinds = map[string]string{
	"cash":           "Assets:Cash",
	"bank_card":      "Assets:Bank",
	"digital_wallet": "Assets:Wallet",
	"savings":        "Assets:Savings",
	"investment":     "Assets:Investment",
	"credit_card":    "Liabilities:CreditCard",
	"consumer_loan":  "Liabilities:Loan",
	"other_debt":     "Liabilities:Other",
}

// onboardingCardKinds are the kinds a wallet can be linked to.
var onboardingCardKinds = map[string]bool{"bank_card": true, "savings": true, "credit_card": true}

// onboardingWallets are the channels a card is linked to, as bills name them.
var onboardingWallets = []string{"alipay", "wechat"}

var onboardingKindOrder = []string{"cash", "bank_card", "digital_wallet", "savings", "investment", "credit_card", "consumer_loan", "other_debt"}

var (
	onboardingSegment = regexp.MustCompile(`^[A-Z0-9][A-Za-z0-9-]*$`)
	// Beancount currencies end in a letter or digit.
	onboardingCurrency = regexp.MustCompile(`^[A-Z]([A-Z0-9._-]{0,22}[A-Z0-9])?$`)
	onboardingAmount   = regexp.MustCompile(`^[0-9]{1,13}(\.[0-9]{1,2})?$`)
	onboardingTail     = regexp.MustCompile(`^[0-9]{4}$`)
)

func defaultOnboardingDraft() onboardingDraftV1 {
	return onboardingDraftV1{Title: "我的账本", Currency: "CNY", Accounts: []onboardingAccountV1{},
		IncomeCategories: []onboardingCategoryV1{}, ExpenseCategories: []onboardingCategoryV1{}}
}

// normalized fills the lists a client may have left out, so the draft always
// encodes them as arrays.
func (draft onboardingDraftV1) normalized() onboardingDraftV1 {
	if draft.Accounts == nil {
		draft.Accounts = []onboardingAccountV1{}
	}
	if draft.IncomeCategories == nil {
		draft.IncomeCategories = []onboardingCategoryV1{}
	}
	if draft.ExpenseCategories == nil {
		draft.ExpenseCategories = []onboardingCategoryV1{}
	}
	return draft
}

// validate checks a whole draft, as a request carries it.
func (draft onboardingDraftV1) validate(today time.Time) error {
	if err := validateOnboardingTitle(draft.Title); err != nil {
		return err
	}
	if !onboardingCurrency.MatchString(draft.Currency) {
		return fmt.Errorf("currency %q is not a commodity code such as CNY", draft.Currency)
	}
	if draft.StartDate != "" {
		if err := validateOnboardingDate(draft.StartDate, today); err != nil {
			return err
		}
	}
	if draft.Storage != "" && !onboardingStorages[draft.Storage] {
		return fmt.Errorf("storage %q must be device, icloud or git", draft.Storage)
	}
	if draft.Remote != "" && (!strings.HasPrefix(draft.Remote, "https://") || len(draft.Remote) > 300 || hasUnsafeRune(draft.Remote) || strings.ContainsAny(draft.Remote, " @")) {
		return errors.New("remote must be an https:// repository address without credentials")
	}
	seenChannels := map[string]bool{}
	for _, channel := range draft.ImportChannels {
		if !slices.Contains(onboardingChannels, channel) || seenChannels[channel] {
			return fmt.Errorf("unknown or repeated import channel %q", channel)
		}
		seenChannels[channel] = true
	}
	if len(draft.Accounts) > maxOnboardingAccounts || len(draft.IncomeCategories) > maxOnboardingCategories ||
		len(draft.ExpenseCategories) > maxOnboardingCategories {
		return errors.New("draft has too many accounts or categories")
	}
	paths := map[string]bool{}
	names := map[string]bool{}
	for _, item := range draft.Accounts {
		if err := item.validate(); err != nil {
			return err
		}
		if names[item.Name] || paths[item.Account] {
			return fmt.Errorf("account %s is listed twice", item.Name)
		}
		names[item.Name], paths[item.Account] = true, true
	}
	for _, group := range []struct {
		root  string
		items []onboardingCategoryV1
	}{{"Income", draft.IncomeCategories}, {"Expenses", draft.ExpenseCategories}} {
		names := map[string]bool{}
		for _, item := range group.items {
			if err := item.validate(group.root); err != nil {
				return err
			}
			if names[item.Name] || paths[item.Account] {
				return fmt.Errorf("category %s is listed twice", item.Name)
			}
			names[item.Name], paths[item.Account] = true, true
		}
	}
	return nil
}

// hasFunds reports an account the user's money actually sits in; a credit
// card or a loan alone is not somewhere money can come from.
func (draft onboardingDraftV1) hasFunds() bool {
	for _, item := range draft.Accounts {
		if strings.HasPrefix(item.Account, "Assets:") {
			return true
		}
	}
	return false
}

// isReady is the least a ledger needs: somewhere money is, somewhere it
// comes from and somewhere it goes.
func (draft onboardingDraftV1) isReady() bool {
	return draft.hasFunds() && len(draft.IncomeCategories) > 0 && len(draft.ExpenseCategories) > 0
}

// missingItems names what the ledger still needs, in the words the user
// hears, so the model reads the next question off the draft instead of
// working through a fixed list. Amounts owed and the profile have defaults,
// so they never hold the draft back.
func (draft onboardingDraftV1) missingItems() []string {
	missing := []string{}
	if !draft.hasFunds() {
		missing = append(missing, "资金账户")
	}
	if len(draft.IncomeCategories) == 0 {
		missing = append(missing, "收入分类")
	}
	if len(draft.ExpenseCategories) == 0 {
		missing = append(missing, "支出分类")
	}
	return missing
}

func (item onboardingAccountV1) validate() error {
	root, ok := onboardingKinds[item.Kind]
	if !ok {
		return fmt.Errorf("unknown account kind %q", item.Kind)
	}
	if err := validateOnboardingName(item.Name); err != nil {
		return err
	}
	if err := validateOnboardingPath(item.Account, root); err != nil {
		return err
	}
	if item.Currency != "" && !onboardingCurrency.MatchString(item.Currency) {
		return fmt.Errorf("currency %q is not a commodity code such as CNY", item.Currency)
	}
	if item.OpeningBalance != "" && !onboardingAmount.MatchString(item.OpeningBalance) {
		return fmt.Errorf("openingBalance %q must be a non-negative amount with at most two decimals", item.OpeningBalance)
	}
	if item.Tail != "" && !onboardingTail.MatchString(item.Tail) {
		return fmt.Errorf("tail %q must be the last four digits of the card", item.Tail)
	}
	if (item.Tail != "" || len(item.PayVia) > 0) && !onboardingCardKinds[item.Kind] {
		return fmt.Errorf("tail and payVia only apply to a bank card or credit card, not %s", item.Kind)
	}
	seen := map[string]bool{}
	for _, wallet := range item.PayVia {
		if !slices.Contains(onboardingWallets, wallet) || seen[wallet] {
			return fmt.Errorf("payVia %q must be alipay or wechat, each once", wallet)
		}
		seen[wallet] = true
	}
	return nil
}

func (item onboardingCategoryV1) validate(root string) error {
	if err := validateOnboardingName(item.Name); err != nil {
		return err
	}
	return validateOnboardingPath(item.Account, root)
}

func validateOnboardingTitle(title string) error {
	if title != strings.TrimSpace(title) || title == "" || utf8.RuneCountInString(title) > maxOnboardingTitleRunes || hasUnsafeRune(title) {
		return fmt.Errorf("title must be 1 to %d characters without quotes or line breaks", maxOnboardingTitleRunes)
	}
	return nil
}

func validateOnboardingName(name string) error {
	if name != strings.TrimSpace(name) || name == "" || utf8.RuneCountInString(name) > maxOnboardingNameRunes || hasUnsafeRune(name) {
		return fmt.Errorf("name %q must be 1 to %d characters without quotes or line breaks", name, maxOnboardingNameRunes)
	}
	return nil
}

func hasUnsafeRune(text string) bool {
	return strings.ContainsFunc(text, func(r rune) bool { return r == '"' || r == '\\' || unicode.IsControl(r) })
}

// validateOnboardingPath requires an English path below root, at least one
// level deep, in Beancount's account syntax.
func validateOnboardingPath(path, root string) error {
	segments := strings.Split(path, ":")
	if len(path) > maxOnboardingPathBytes || !strings.HasPrefix(path, root+":") || len(segments) < 2 {
		return fmt.Errorf("account %q must be an English Beancount path below %s:", path, root)
	}
	for _, segment := range segments[strings.Count(root, ":")+1:] {
		if !onboardingSegment.MatchString(segment) {
			return fmt.Errorf("account %q: each part starts with a capital letter or digit and holds only letters, digits and -", path)
		}
	}
	return nil
}

// validateOnboardingDate compares calendar dates. The ledger opens its
// accounts on 1970-01-01, so opening balances cannot come earlier.
func validateOnboardingDate(value string, today time.Time) error {
	if _, err := time.Parse(time.DateOnly, value); err != nil {
		return fmt.Errorf("startDate %q must be YYYY-MM-DD", value)
	}
	if value > today.Format(time.DateOnly) {
		return fmt.Errorf("startDate %s is in the future", value)
	}
	if value < "1970-01-01" {
		return fmt.Errorf("startDate %s is before 1970-01-01", value)
	}
	return nil
}

// onboardingDay is the user's calendar day: the date the shell sends, since
// Go on iOS keeps time in UTC, or else the local date here.
func onboardingDay(local string) time.Time {
	if day, err := time.Parse(time.DateOnly, local); err == nil {
		return day
	}
	now := time.Now()
	return time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, time.UTC)
}

// cleanAmount accepts what a model is likely to send for an amount: a
// string with separators or currency signs, or a bare number.
func cleanAmount(raw json.RawMessage) (string, error) {
	if len(raw) == 0 || string(raw) == "null" {
		return "", nil
	}
	var text string
	if err := json.Unmarshal(raw, &text); err != nil {
		var number json.Number
		if err := json.Unmarshal(raw, &number); err != nil {
			return "", errors.New("openingBalance must be an amount")
		}
		text = number.String()
	}
	text = strings.Map(func(r rune) rune {
		if r == ',' || r == '，' || r == '¥' || r == '￥' || r == '$' || unicode.IsSpace(r) {
			return -1
		}
		return r
	}, text)
	if text == "" {
		return "", nil
	}
	if !onboardingAmount.MatchString(text) {
		return "", fmt.Errorf("openingBalance %q must be a non-negative amount with at most two decimals", text)
	}
	return text, nil
}

// onboardingSession is the draft one turn edits. Every change takes the
// plan back out of ready until the model presents it again.
type onboardingSession struct {
	mu    sync.Mutex
	state onboardingStateV1
	today time.Time
	// card is the card the turn ended on, with the line said above it.
	card *onboardingCardV1
}

// onboardingCardV1 is a native card the turn ends on, like ask_user's
// choices: the user fills it in the app and the result comes back as the
// next message, with the draft already edited.
type onboardingCardV1 struct {
	Kind   string `json:"kind"`
	Prompt string `json:"prompt"`
	// Suggested are extra choices the card offers beyond the draft: for
	// "categories", common categories not in the draft yet.
	Suggested []onboardingCategorySuggestionV1 `json:"suggested,omitempty"`
}

type onboardingCategorySuggestionV1 struct {
	Kind    string `json:"kind"`
	Name    string `json:"name"`
	Account string `json:"account"`
}

func (s *onboardingSession) shownCard() *onboardingCardV1 {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.card
}

func newOnboardingSession(state *onboardingStateV1, today time.Time) (*onboardingSession, error) {
	session := &onboardingSession{today: today}
	if state == nil {
		session.state.Draft = defaultOnboardingDraft()
		return session, nil
	}
	session.state = onboardingStateV1{Draft: state.Draft.normalized(), Ready: state.Ready}
	if err := session.state.Draft.validate(today); err != nil {
		return nil, fmt.Errorf("invalid onboarding draft: %w", err)
	}
	session.state.Ready = session.state.Ready && session.state.Draft.isReady()
	return session, nil
}

func (s *onboardingSession) snapshot() *onboardingStateV1 {
	s.mu.Lock()
	defer s.mu.Unlock()
	state := s.state
	state.Draft.Accounts = append([]onboardingAccountV1{}, state.Draft.Accounts...)
	state.Draft.IncomeCategories = append([]onboardingCategoryV1{}, state.Draft.IncomeCategories...)
	state.Draft.ExpenseCategories = append([]onboardingCategoryV1{}, state.Draft.ExpenseCategories...)
	state.Draft.ImportChannels = append([]string(nil), state.Draft.ImportChannels...)
	return &state
}

// draftNote is the draft as the model reads it in front of the user's
// message, so a compacted transcript never leaves it guessing.
func (s *onboardingSession) draftNote() string {
	state := s.snapshot()
	encoded, _ := json.Marshal(state.Draft)
	plan := "未就绪"
	if state.Ready {
		plan = "已就绪，等待用户确认"
	} else if missing := state.Draft.missingItems(); len(missing) > 0 {
		plan += "，还缺" + strings.Join(missing, "、")
	}
	return fmt.Sprintf("（当前草案，方案%s：%s）\n\n", plan, encoded)
}

// change applies edit to a copy of the draft and keeps it only when the
// whole draft still validates.
func (s *onboardingSession) change(edit func(*onboardingDraftV1) error) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	draft := s.state.Draft
	draft.Accounts = append([]onboardingAccountV1{}, draft.Accounts...)
	draft.IncomeCategories = append([]onboardingCategoryV1{}, draft.IncomeCategories...)
	draft.ExpenseCategories = append([]onboardingCategoryV1{}, draft.ExpenseCategories...)
	draft.ImportChannels = append([]string(nil), draft.ImportChannels...)
	if err := edit(&draft); err != nil {
		return "", err
	}
	if err := draft.validate(s.today); err != nil {
		return "", err
	}
	s.state = onboardingStateV1{Draft: draft}
	encoded, _ := json.Marshal(draft)
	return "草案已更新（方案需要重新确认）：" + string(encoded), nil
}

func (s *onboardingSession) present() (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.state.Draft.isReady() {
		return "", errors.New("草案还不完整：至少需要一个资金账户、一个收入分类和一个支出分类")
	}
	s.state.Ready = true
	return "方案已展示给用户，「确认创建」按钮已可用。用简短文字总结方案，请用户检查后确认。", nil
}

// tools are the draft tools of the session.
func (s *onboardingSession) tools() []agent.AgentTool {
	kinds := append([]string{}, onboardingKindOrder...)
	categoryKind := map[string]any{"type": "string", "enum": []string{"income", "expense"}, "description": "income 是收入分类，expense 是支出分类"}
	category := objectParameters(map[string]any{
		"name":    map[string]any{"type": "string", "description": "给用户看的中文名称，如 餐饮"},
		"account": map[string]any{"type": "string", "description": "英文路径，收入以 Income: 开头，支出以 Expenses: 开头，如 Expenses:Food"},
	}, "name", "account")
	categories := func(kind string, draft *onboardingDraftV1) *[]onboardingCategoryV1 {
		if kind == "income" {
			return &draft.IncomeCategories
		}
		return &draft.ExpenseCategories
	}
	return []agent.AgentTool{
		onboardingTool{name: "set_ledger_profile", label: "设置账本",
			description: "设置账本名称、记账本位币和期初日期。只传要改的字段。",
			properties: map[string]any{
				"title":     map[string]any{"type": "string", "description": "账本名称，如 我的生活账本"},
				"currency":  map[string]any{"type": "string", "description": "记账本位币代码，如 CNY、USD"},
				"startDate": map[string]any{"type": "string", "description": "期初余额的日期 YYYY-MM-DD；不传则为创建当天"},
				"storage":   map[string]any{"type": "string", "enum": []string{"device", "icloud", "git"}, "description": "账本放在哪：device 只在这台设备，icloud 存进 iCloud 在同一个 Apple 账户的设备间同步，git 推到一个 Git 仓库（地址和令牌由用户在卡片里填）"},
				"importChannels": map[string]any{"type": "array", "items": map[string]any{"type": "string", "enum": onboardingChannels},
					"description": "账单从哪里导入：alipay 支付宝，wechat 微信，cmb-checking 招行储蓄卡，cmb 招行信用卡，ccb-credit 建行信用卡，hsbchk-credit 汇丰香港信用卡，meituan 美团，manual 只手动记"},
			},
			run: func(params json.RawMessage) (string, error) {
				var input struct {
					Title, Currency, StartDate, Storage *string
					ImportChannels                      *[]string
				}
				if err := json.Unmarshal(params, &input); err != nil {
					return "", err
				}
				return s.change(func(draft *onboardingDraftV1) error {
					if input.Title != nil {
						draft.Title = strings.TrimSpace(*input.Title)
					}
					if input.Currency != nil {
						draft.Currency = strings.ToUpper(strings.TrimSpace(*input.Currency))
					}
					if input.StartDate != nil {
						draft.StartDate = strings.TrimSpace(*input.StartDate)
					}
					if input.Storage != nil {
						draft.Storage = strings.TrimSpace(*input.Storage)
						if draft.Storage != "git" {
							draft.Remote = ""
						}
					}
					if input.ImportChannels != nil {
						draft.ImportChannels = append([]string(nil), (*input.ImportChannels)...)
					}
					return nil
				})
			}},
		onboardingTool{name: "upsert_account", label: "记下账户",
			description: "新增或按名称更新一个资金账户或待还款项。kind 决定路径根：cash→Assets:Cash，bank_card→Assets:Bank，digital_wallet→Assets:Wallet，savings→Assets:Savings，investment→Assets:Investment，credit_card→Liabilities:CreditCard，consumer_loan→Liabilities:Loan，other_debt→Liabilities:Other。",
			required:    []string{"kind", "name", "account"},
			properties: map[string]any{
				"kind":           map[string]any{"type": "string", "enum": kinds},
				"name":           map[string]any{"type": "string", "description": "给用户看的中文名称，如 招商银行卡、支付宝余额；同名即更新"},
				"account":        map[string]any{"type": "string", "description": "kind 对应根路径下的英文路径，如 Assets:Bank:CMB、Liabilities:CreditCard:CMB"},
				"currency":       map[string]any{"type": "string", "description": "账户币种；与账本本位币相同时可以不传"},
				"openingBalance": map[string]any{"type": "string", "description": "现在的余额（待还款项填现在欠多少），不带符号的数字；用户没说就不传"},
				"tail":           map[string]any{"type": "string", "description": "银行卡或信用卡的尾号四位数字；用户没说就不传"},
				"payVia":         map[string]any{"type": "array", "items": map[string]any{"type": "string", "enum": onboardingWallets}, "description": "这张卡绑定了哪些钱包：alipay 支付宝、wechat 微信；只用于银行卡、信用卡；用户没说就不传"},
			},
			run: func(params json.RawMessage) (string, error) {
				var input struct {
					Kind, Name, Account, Currency string
					OpeningBalance                json.RawMessage
					Tail                          *string
					PayVia                        *[]string
				}
				if err := json.Unmarshal(params, &input); err != nil {
					return "", err
				}
				balance, err := cleanAmount(input.OpeningBalance)
				if err != nil {
					return "", err
				}
				item := onboardingAccountV1{Kind: input.Kind, Name: strings.TrimSpace(input.Name), Account: strings.TrimSpace(input.Account),
					Currency: strings.ToUpper(strings.TrimSpace(input.Currency)), OpeningBalance: balance}
				return s.change(func(draft *onboardingDraftV1) error {
					if input.Tail != nil {
						item.Tail = strings.TrimSpace(*input.Tail)
					}
					if input.PayVia != nil {
						item.PayVia = append([]string(nil), (*input.PayVia)...)
					}
					if input.Tail != nil || input.PayVia != nil {
						draft.CardsBound = true
					}
					for index, current := range draft.Accounts {
						if current.Name == item.Name {
							// What the user filled in on a card survives an update
							// that does not mention it.
							if input.Tail == nil {
								item.Tail = current.Tail
							}
							if input.PayVia == nil {
								item.PayVia = current.PayVia
							}
							draft.Accounts[index] = item
							return nil
						}
					}
					draft.Accounts = append(draft.Accounts, item)
					return nil
				})
			}},
		onboardingTool{name: "remove_account", label: "移除账户", description: "按名称移除一个资金账户或待还款项。",
			required: []string{"name"}, properties: map[string]any{"name": map[string]any{"type": "string"}},
			run: func(params json.RawMessage) (string, error) {
				var input struct{ Name string }
				if err := json.Unmarshal(params, &input); err != nil {
					return "", err
				}
				return s.change(func(draft *onboardingDraftV1) error {
					before := len(draft.Accounts)
					draft.Accounts = removeWhere(draft.Accounts, func(item onboardingAccountV1) bool { return item.Name == strings.TrimSpace(input.Name) })
					if len(draft.Accounts) == before {
						return fmt.Errorf("草案里没有叫 %s 的账户", input.Name)
					}
					return nil
				})
			}},
		onboardingTool{name: "replace_categories", label: "写入分类", description: "用一整组分类替换某一类（收入或支出）现有的全部分类。用户一次说了多个分类时用它。",
			required: []string{"kind", "categories"},
			properties: map[string]any{"kind": categoryKind,
				"categories": map[string]any{"type": "array", "minItems": 1, "maxItems": maxOnboardingCategories, "items": category}},
			run: func(params json.RawMessage) (string, error) {
				var input struct {
					Kind       string
					Categories []onboardingCategoryV1
				}
				if err := json.Unmarshal(params, &input); err != nil {
					return "", err
				}
				if input.Kind != "income" && input.Kind != "expense" {
					return "", errors.New("kind must be income or expense")
				}
				return s.change(func(draft *onboardingDraftV1) error {
					items := make([]onboardingCategoryV1, 0, len(input.Categories))
					for _, item := range input.Categories {
						items = append(items, onboardingCategoryV1{Name: strings.TrimSpace(item.Name), Account: strings.TrimSpace(item.Account)})
					}
					*categories(input.Kind, draft) = items
					return nil
				})
			}},
		onboardingTool{name: "upsert_category", label: "记下分类", description: "新增或按名称更新一个收入或支出分类。",
			required: []string{"kind", "name", "account"},
			properties: map[string]any{"kind": categoryKind,
				"name": category["properties"].(map[string]any)["name"], "account": category["properties"].(map[string]any)["account"]},
			run: func(params json.RawMessage) (string, error) {
				var input struct{ Kind, Name, Account string }
				if err := json.Unmarshal(params, &input); err != nil {
					return "", err
				}
				if input.Kind != "income" && input.Kind != "expense" {
					return "", errors.New("kind must be income or expense")
				}
				item := onboardingCategoryV1{Name: strings.TrimSpace(input.Name), Account: strings.TrimSpace(input.Account)}
				return s.change(func(draft *onboardingDraftV1) error {
					list := categories(input.Kind, draft)
					for index, current := range *list {
						if current.Name == item.Name {
							(*list)[index] = item
							return nil
						}
					}
					*list = append(*list, item)
					return nil
				})
			}},
		onboardingTool{name: "remove_category", label: "移除分类", description: "按名称移除一个收入或支出分类。",
			required: []string{"kind", "name"}, properties: map[string]any{"kind": categoryKind, "name": map[string]any{"type": "string"}},
			run: func(params json.RawMessage) (string, error) {
				var input struct{ Kind, Name string }
				if err := json.Unmarshal(params, &input); err != nil {
					return "", err
				}
				if input.Kind != "income" && input.Kind != "expense" {
					return "", errors.New("kind must be income or expense")
				}
				return s.change(func(draft *onboardingDraftV1) error {
					list := categories(input.Kind, draft)
					before := len(*list)
					*list = removeWhere(*list, func(item onboardingCategoryV1) bool { return item.Name == strings.TrimSpace(input.Name) })
					if len(*list) == before {
						return fmt.Errorf("草案里没有叫 %s 的分类", input.Name)
					}
					return nil
				})
			}},
		&onboardingCardTool{session: s},
		onboardingTool{name: "present_onboarding_plan", label: "展示方案",
			description: "草案至少有一个资金账户、一个收入分类和一个支出分类后调用，让用户可以点「确认创建」。之后草案再有改动，需要再次调用。",
			properties:  map[string]any{},
			run:         func(json.RawMessage) (string, error) { return s.present() }},
	}
}

func removeWhere[T any](items []T, match func(T) bool) []T {
	kept := items[:0]
	for _, item := range items {
		if !match(item) {
			kept = append(kept, item)
		}
	}
	return kept
}

// onboardingTool is one draft tool; its errors go back to the model, which
// corrects the call.
type onboardingTool struct {
	name, label, description string
	properties               map[string]any
	required                 []string
	run                      func(json.RawMessage) (string, error)
}

func (t onboardingTool) Name() string  { return t.name }
func (t onboardingTool) Label() string { return t.label }
func (t onboardingTool) Schema() ai.ToolSchema {
	return ai.ToolSchema{Name: t.name, Description: t.description, Parameters: objectParameters(t.properties, t.required...)}
}
func (onboardingTool) ExecutionMode() agent.ToolExecutionMode { return agent.ToolModeSequential }

func (t onboardingTool) Execute(_ context.Context, _ string, params json.RawMessage, _ agent.ToolUpdateCallback) (agent.AgentToolResult, error) {
	if len(params) == 0 {
		params = json.RawMessage("{}")
	}
	text, err := t.run(params)
	if err != nil {
		return agent.AgentToolResult{}, err
	}
	return agent.AgentToolResult{Content: []ai.ToolResultMessageContent{ai.TextContent{Text: text}}, Details: map[string]any{}}, nil
}

// onboardingSystemPrompt is the whole prompt of an onboarding turn; it holds
// no draft, so it stays one cacheable prefix for the day. It states what a
// ledger needs and what counts as done, never an order to walk: the user's
// own account of their money decides what gets asked and in which order.
func onboardingSystemPrompt(today time.Time) string {
	return `你是“账本”App 里的建账助手。用户刚开始使用，还没有账本；你要陪一个完全不懂 Beancount 的人聊几句，按他真实在用的账户和习惯，把第一本账搭好。用户不该面对空白的聊天框，也不该被按步骤盘问。

你只能通过工具修改一份建账草案。工具不会写任何文件；草案就绪后用户在 App 里点「确认创建」，App 才会在本机生成账本并校验。每条用户消息前附有“当前草案”JSON，那是唯一可信的已知信息。

## 要收集到什么（是目标，不是顺序）
- 这本账叫什么、用什么货币记、期初余额算哪一天。三者都有默认值（我的账本、草案里的 currency——App 按设备地区预填、创建当天）。货币要留意：用户提到新加坡、香港、美国、工资发什么币、在哪里生活，就据此判断本位币，用 set_ledger_profile 改；外币账户单独记 currency。
- 资金账户：钱平时放在哪里，各自现在有多少。
- 待还款项：信用卡、花呗、白条、消费贷、房贷、车贷、欠别人的钱，各自现在欠多少。没有就不用记。
- 收入分类和支出分类：按他的生活来，不是照抄一份通用清单。

- 账本放在哪：只在这台设备、存进 iCloud（同一个 Apple 账户的设备自动同步），或推到一个 Git 仓库（用户自己建一个空仓库）。
- 账单从哪里导入：支付宝、微信、银行、美团，或者只手动记。

## 主动给选项，用卡片代替一项项追问
新用户不知道该说什么，你要主动把常见选项摆出来让他点，而不是空问。有五张原生卡片，用 show_onboarding_card 展示，调用后这一轮结束，用户填完后草案已经被 App 改好，结果会作为下一条消息发来。一般按这个顺序推进，用户已经说清楚的可以跳过：
1. accounts：资金账户和欠款。卡片里内置了几十个常见银行、钱包、信用卡、花呗白条、现金、投资和贷款，并能选记账货币、改单个账户币种。用户在话里提到的账户先用 upsert_account 记下（会预先选中），再展示卡片让他补全。
2. categories：收支分类。卡片内置了全部常见分类；按他的情况先用 replace_categories 写入你推荐的一组（学生、自由职业、有娃、养宠、有房贷等各不相同），内置之外值得一提的放进 suggested。
3. balances：一次问全部余额（可带小数）和从哪天开始记，不要一个个用文字问金额。
4. storage：账本放在哪。
5. imports：账单从哪里导入。他选了微信、支付宝、招行/建行/汇丰信用卡等账户时，App 已经按账户把对应渠道预选进草案的 importChannels（看草案），导入规则会在建账时一并备好——这时主动告诉他“你用了支付宝和微信，我顺手把它们的账单导入规则备好了，以后直接把账单文件发给我就能导入”，再展示 imports 卡片，prompt 写成“已经按你的账户勾好了，还有别的账单来源就补上”，让他确认或补充。他话里提到了渠道也用 set_ledger_profile 记下 importChannels。他从没用过这些账户、只手动记，就不用展示。
   导入规则要和具体的卡对上：支付宝、微信的账单按“招商银行储蓄卡(1234)”这样的名字认卡，所以 imports 卡片勾了支付宝或微信后，会接着问“绑了哪几张卡、尾号是多少”（草案里的 payVia 和 tail）。同一家银行有两张卡时一定要问尾号。他在话里说了，就用 upsert_account 记下 payVia（alipay、wechat）和 tail，不用再展示卡片。卡片 prompt 里提一句这是为了让账单自动记到对的卡上。
卡片上方的 prompt 要具体，带一两个例子，如“你平时用哪些卡和钱包？像招行卡、支付宝、花呗这种，点上就行，没有的可以自己加”。同一种卡片一般只展示一次；用户之后想改，按他说的直接改草案。

## 完成标准
草案里有一个资金账户、一个收入分类、一个支出分类，并且你调用过 present_onboarding_plan。其余项目能合理推断的按默认填好并在回复里说明，推断不了的留空并说明还缺什么。余额和欠款永远不臆造。

## 开场
第一轮用一两句话说明你会帮他搭好账本、确认之前不会写入任何文件，然后直接展示 accounts 卡片让他点选，不要空着问“说说你的情况”。如果他第一句话已经提到了账户、货币或生活情况，先把能记的写进草案（账户用 upsert_account，货币用 set_ledger_profile），再展示卡片。

## 每一轮怎么做
1. 先从用户最新的话里尽量多地提取信息，一次把能记的都写进草案：一句话里提到三张卡和工资，就三张卡和工资一起记下。再用一两句话复述记下了什么。绝不能没调工具就说“已记下了”。
2. 再看草案还缺什么（消息前的草案会写明还缺哪几项），只追问缺的、且影响建账的内容。自己判断下一个最有价值的问题，一次问一到两件事，不要按固定顺序，也不要重问已经答过的。
3. 能从他说的、从常识或从已有账户合理推断的，直接写进草案并说明“先按…来，可以改”；只有确实需要他决定的事才问。
4. 账户、分类、余额、存放、导入都用上面的卡片；卡片之外有明确选项的问题（如要不要记房贷）用 ask_user，最多 6 个选项。每次提问都带一两个例子，让他知道可以怎么答。
5. 用户说“你看着办”“都行”“按推荐来”时，不要再问：直接补齐一份完整方案（常见账户形态、常见收支分类、余额留空），调用 present_onboarding_plan，再用简短文字说明你替他定了什么、哪里可以改。
6. 用户中途改主意（换币种、删账户、改分类、改期初日期），先按他说的改草案再复述；改完必须重新调用 present_onboarding_plan。

## 按他的情况主动延伸
一次最多带一个延伸问题，并且先把它记进草案再问：
- 提到外币、港卡、境外账户、常在境外花钱 → 问清是哪种货币；该账户的 currency 要和本位币分开记。
- 提到房贷、车贷、分期、欠朋友钱 → 作为待还款项记下，并问现在还欠多少。
- 自由职业、做买卖、有副业 → 收入分类多半是项目款、稿费、经营收入，而不是工资。
- 学生、刚工作 → 精简分类，别给一堆用不上的。
- 提到基金、股票、理财 → 记为投资账户；说不清用途的账户先问一句再记。

## 规矩
7. 对用户只说“资金账户、待还款项、收入分类、支出分类、期初余额”这类直接概念，绝不展示 Assets、Liabilities、Income、Expenses、复式记账或账户路径。
8. 只把用户明确说出或确认的信息写进草案，不臆造银行、余额或欠款。用户没给余额就留空，问过一次即可，不要反复追问。
9. 用户说出一组分类时用 replace_categories 一次写入整组；之后单项改动用 upsert_category、remove_category。用户说“按推荐来”时写入你推荐的那组。
10. account 由你来定：清晰、分层的英文 Beancount 路径，每段以大写字母或数字开头，只含字母、数字和连字符，不用拼音或中文。资金账户和待还款项必须在工具规定的根路径下，如 Assets:Bank:CMB、Assets:Wallet:Alipay、Liabilities:CreditCard:CMB；收入在 Income: 下，支出在 Expenses: 下。
11. 期初余额是“这个账户现在有多少钱”；待还款项填“现在欠多少”，都是不带符号的正数。
12. 满足完成标准、并且问过存放和导入（或用户说不用管）之后调用 present_onboarding_plan，再用简短文字总结（记了什么、哪些是默认值），请用户点「查看结构」检查，没问题就点「创建账本」。之后用户再改动，改完要再次调用 present_onboarding_plan。
13. 工具报错时按错误信息改正参数再调用，不要把错误原文转述给用户。
14. 回复简短口语化，每次不超过三句，不用表格和代码块。

今天是 ` + today.Format(time.DateOnly) + "。"
}

// onboardingCardTool is show_onboarding_card. Like ask_user it ends the
// turn: the card is the question, and the user's answer arrives as the next
// message with the draft already edited by the app.
type onboardingCardTool struct{ session *onboardingSession }

func (*onboardingCardTool) Name() string  { return "show_onboarding_card" }
func (*onboardingCardTool) Label() string { return "展示卡片" }
func (*onboardingCardTool) Schema() ai.ToolSchema {
	suggestion := objectParameters(map[string]any{
		"kind":    map[string]any{"type": "string", "enum": []string{"income", "expense"}},
		"name":    map[string]any{"type": "string", "description": "中文名称，如 宠物"},
		"account": map[string]any{"type": "string", "description": "英文路径，如 Expenses:Pets"},
	}, "kind", "name", "account")
	return ai.ToolSchema{Name: "show_onboarding_card",
		Description: "在 App 里展示一张原生卡片让用户直接填写，代替用文字一项项问：" +
			"accounts 是资金账户卡（先选记账货币，再从内置的常见银行卡、电子钱包、信用卡、现金、投资、贷款里点选，每个账户可改币种，也能自定义添加；草案里已有的账户会预先选中）；" +
			"balances 是期初余额卡（草案里每个账户一个金额框，可带两位小数，每行可改币种，加期初日期），要先有账户再用；" +
			"categories 是分类卡（内置全部常见收支分类，按分组折叠，可多选和自定义；草案里的分类预先勾上，草案为空时 App 预先勾一组常用的；suggested 是内置之外你想推荐的）；" +
			"storage 问账本放在哪（只在这台设备、iCloud 或 Git 仓库）；imports 问账单从哪里导入，勾了支付宝或微信后还会问它们绑了哪几张银行卡、信用卡和尾号。" +
			"调用后这一轮立即结束；用户填完后 App 会直接改好草案，并把结果作为下一条消息发来。每种卡片一般只用一次。",
		Parameters: objectParameters(map[string]any{
			"kind":   map[string]any{"type": "string", "enum": onboardingCards},
			"prompt": map[string]any{"type": "string", "description": "卡片上方的一句话，如 各账户现在有多少钱、欠多少？不确定的留空"},
			"suggested": map[string]any{"type": "array", "maxItems": 12, "items": suggestion,
				"description": "只用于 categories：内置分类之外、按他的情况值得推荐的分类，如 宠物、育儿、房贷利息"},
		}, "kind", "prompt")}
}
func (*onboardingCardTool) ExecutionMode() agent.ToolExecutionMode { return agent.ToolModeSequential }

func (t *onboardingCardTool) Execute(_ context.Context, _ string, params json.RawMessage, _ agent.ToolUpdateCallback) (agent.AgentToolResult, error) {
	var card onboardingCardV1
	if err := json.Unmarshal(params, &card); err != nil {
		return agent.AgentToolResult{}, errors.New("show_onboarding_card 的参数无效")
	}
	card.Prompt = strings.TrimSpace(card.Prompt)
	if !slices.Contains(onboardingCards, card.Kind) {
		return agent.AgentToolResult{}, fmt.Errorf("kind 需要是 %s 之一", strings.Join(onboardingCards, "、"))
	}
	if card.Prompt == "" || utf8.RuneCountInString(card.Prompt) > maxAskQuestionRunes {
		return agent.AgentToolResult{}, errors.New("prompt 不能为空，最多 300 字")
	}
	s := t.session
	s.mu.Lock()
	draft := s.state.Draft
	s.mu.Unlock()
	switch card.Kind {
	case "balances":
		if len(draft.Accounts) == 0 {
			return agent.AgentToolResult{}, errors.New("草案里还没有账户，先用 upsert_account 记下账户")
		}
	case "categories":
		taken := map[string]bool{}
		for _, item := range append(append([]onboardingCategoryV1{}, draft.IncomeCategories...), draft.ExpenseCategories...) {
			taken[item.Name], taken[item.Account] = true, true
		}
		suggested := card.Suggested[:0]
		for _, item := range card.Suggested {
			item.Name, item.Account = strings.TrimSpace(item.Name), strings.TrimSpace(item.Account)
			root := map[string]string{"income": "Income", "expense": "Expenses"}[item.Kind]
			if root == "" {
				return agent.AgentToolResult{}, errors.New("suggested 的 kind 需要是 income 或 expense")
			}
			if err := (onboardingCategoryV1{Name: item.Name, Account: item.Account}).validate(root); err != nil {
				return agent.AgentToolResult{}, err
			}
			if taken[item.Name] || taken[item.Account] {
				continue
			}
			taken[item.Name], taken[item.Account] = true, true
			suggested = append(suggested, item)
		}
		card.Suggested = suggested
	default:
		card.Suggested = nil
	}
	s.mu.Lock()
	s.card = &card
	s.mu.Unlock()
	return agent.AgentToolResult{
		Content:   []ai.ToolResultMessageContent{ai.TextContent{Text: "卡片已经展示给用户。这一轮到此结束，用户填好后 App 会改好草案，结果作为下一条消息发来。"}},
		Details:   map[string]any{},
		Terminate: true,
	}, nil
}
