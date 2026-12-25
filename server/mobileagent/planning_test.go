package mobileagent

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/borui/beancount-ledger-web/server/internal/app"
)

const planningLedger = `option "operating_currency" "CNY"
include "budgets.bean"
include "recurring.bean"
2025-01-01 open Assets:Cash CNY
2025-01-01 open Expenses:Food CNY
2025-01-01 open Expenses:Rent CNY
2026-06-05 * "食堂" "午饭"
  Expenses:Food  25.00 CNY
  Assets:Cash   -25.00 CNY
2026-06-01 price USD 7.0449 CNY
`

const planningBudgets = `2026-01-01 custom "budget" Expenses:Food "monthly" 1500.00 CNY
2026-08-01 custom "budget" Expenses:Food "monthly" 1800.00 CNY
`

const planningRecurring = `2026-05-31 custom "recurring" "rent" "房租"
  every: "1 month"
  next: 2026-05-31
  amount: 3500.00 CNY
  from-account: Assets:Cash
  to-account: Expenses:Rent
`

// planningFor is the tools over a committed ledger and its draft, on
// 2026-06-30.
func planningFor(t *testing.T, files map[string]string) planning {
	t.Helper()
	base := t.TempDir()
	root := filepath.Join(base, "generations", "initial", "workspace")
	draft := filepath.Join(base, "draft")
	for _, directory := range []string{root, draft} {
		for name, text := range files {
			path := filepath.Join(directory, name)
			if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
				t.Fatal(err)
			}
		}
	}
	session, err := app.OpenLocalAgentSession(app.LocalRequest{WorkspaceRoot: root,
		RuntimeRoot: filepath.Join(base, "runtime"), Entrypoint: "main.bean"}, true)
	if err != nil {
		t.Fatal(err)
	}
	scratch, err := openScratch(draft, "main.bean")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(scratch.close)
	return planning{session: session, files: scratch, now: func() time.Time { return time.Date(2026, 6, 30, 12, 0, 0, 0, time.UTC) }}
}

func planningLedgerFiles() map[string]string {
	return map[string]string{"main.bean": planningLedger, "budgets.bean": planningBudgets, "recurring.bean": planningRecurring}
}

func (p planning) call(t *testing.T, name, params string) (map[string]any, error) {
	t.Helper()
	for _, tool := range p.tools() {
		if tool.Name() != name {
			continue
		}
		result, err := tool.Execute(context.Background(), "", json.RawMessage(params), nil)
		if err != nil {
			return nil, err
		}
		raw, _ := json.Marshal(result.Content[0])
		var content struct{ Text string }
		if err := json.Unmarshal(raw, &content); err != nil {
			t.Fatal(err)
		}
		var output map[string]any
		if err := json.Unmarshal([]byte(content.Text), &output); err != nil {
			t.Fatalf("%s: %v in %s", name, err, content.Text)
		}
		return output, nil
	}
	t.Fatalf("no tool %s", name)
	return nil, nil
}

func (p planning) must(t *testing.T, name, params string) map[string]any {
	t.Helper()
	output, err := p.call(t, name, params)
	if err != nil {
		t.Fatalf("%s: %v", name, err)
	}
	return output
}

func (p planning) file(t *testing.T, name string) string {
	t.Helper()
	text, err := p.text(name)
	if err != nil {
		t.Fatal(err)
	}
	return text
}

func TestPlanningReadsWhatThePagesShow(t *testing.T) {
	p := planningFor(t, planningLedgerFiles())
	budget := p.must(t, "get_budget", `{}`)["budgets"].([]any)[0].(map[string]any)
	if budget["budget"] != "Expenses:Food" || budget["limit"] != "1500.00" || budget["remaining"] != "1475.00" || budget["daysLeft"] != 1.0 {
		t.Fatalf("budget = %v", budget)
	}
	prices := p.must(t, "get_prices", `{"commodity":"usd"}`)["prices"].([]any)
	if len(prices) != 1 || prices[0].(map[string]any)["price"] != "7.0449" {
		t.Fatalf("prices = %v", prices)
	}
	rules := p.must(t, "get_recurring", `{}`)["rules"].([]any)
	if due := rules[0].(map[string]any)["due"].([]any); len(due) != 2 || due[1] != "2026-06-30" {
		t.Fatalf("due = %v", due)
	}
}

func TestSetBudgetChangesOnlyWhatIsGiven(t *testing.T) {
	p := planningFor(t, planningLedgerFiles())
	if output := p.must(t, "set_budget", `{"budget":"Expenses:Food","amount":"2,000","rollover":"left"}`); output["before"] != "1500.00 CNY" {
		t.Fatalf("output = %v", output)
	}
	// The later month's own budget goes too.
	want := `2026-01-01 custom "budget" Expenses:Food "monthly" 1500.00 CNY
2026-06-01 custom "budget" Expenses:Food "monthly" 2000.00 CNY
  rollover: "left"
`
	if got := p.file(t, "budgets.bean"); got != want {
		t.Fatalf("budgets:\n%s", got)
	}
	p.must(t, "set_budget", `{"budget":"Expenses:Food","amount":"2100"}`)
	if got := p.file(t, "budgets.bean"); got != strings.Replace(want, "2000.00", "2100.00", 1) {
		t.Fatalf("budgets:\n%s", got)
	}
	p.must(t, "set_budget", `{"budget":"Expenses:Food","amount":"0"}`)
	if got := p.file(t, "budgets.bean"); !strings.HasSuffix(got, `1500.00 CNY
2026-06-01 custom "budget" Expenses:Food "monthly" 0.00 CNY
`) {
		t.Fatalf("budgets:\n%s", got)
	}
	for _, params := range []string{
		`{"accounts":["Expenses:Fod"],"amount":"1","currency":"CNY"}`,
		`{"accounts":["Assets:Cash"],"amount":"1","currency":"CNY"}`,
		`{"accounts":["Expenses:Rent"],"amount":"-1","currency":"CNY"}`,
		`{"accounts":["Expenses:Rent"],"amount":"0","currency":"CNY"}`,
		`{"accounts":["Expenses:Rent"],"amount":"1"}`,
		`{"tags":["trip"],"amount":"1","currency":"CNY"}`,
		`{"name":"旅行","period":"once","amount":"1","currency":"CNY"}`,
		`{"budget":"没有","amount":"1"}`,
	} {
		if _, err := p.call(t, "set_budget", params); err == nil {
			t.Fatalf("%s was accepted", params)
		}
	}
}

func TestBudgetPlansAreRenamedAndAdjusted(t *testing.T) {
	p := planningFor(t, planningLedgerFiles())
	p.must(t, "set_budget", `{"name":"旅行","period":"once","start":"2026-07-01","until":"2026-07-05","tags":["#trip"],"amount":"4000","currency":"CNY"}`)
	if output := p.must(t, "set_budget", `{"name":"每周吃饭","period":"weekly","accounts":["Expenses:Food"],"amount":"400","currency":"CNY"}`); output["budget"] != "每周吃饭" {
		t.Fatalf("output = %v", output)
	}
	p.must(t, "set_budget", `{"budget":"每周吃饭","amount":"0"}`)
	p.must(t, "adjust_budget", `{"budget":"旅行","amount":"200","from":"Expenses:Food"}`)
	p.must(t, "set_budget", `{"budget":"旅行","name":"出差","amount":"5000"}`)
	if got := p.file(t, "budgets.bean"); got != planningBudgets+`2026-06-30 custom "budget-adjust" "Expenses:Food" -200.00 CNY
  with: "出差"
2026-07-01 custom "budget-adjust" "出差" 200.00 CNY
  with: "Expenses:Food"
2026-07-01 custom "budget-plan" "出差" "once" 5000.00 CNY
  until: 2026-07-05
  tags: "trip"
` {
		t.Fatalf("budgets:\n%s", got)
	}
	for _, params := range []string{
		`{"budget":"出差","amount":"0"}`, `{"budget":"出差","amount":"-1","from":"Expenses:Food"}`, `{"budget":"没有","amount":"1"}`,
	} {
		if _, err := p.call(t, "adjust_budget", params); err == nil {
			t.Fatalf("%s was accepted", params)
		}
	}
	// What the tools write is what the engine reads.
	read := planningFor(t, map[string]string{"main.bean": planningLedger, "budgets.bean": p.file(t, "budgets.bean"), "recurring.bean": ""})
	limits := map[string]any{}
	for _, item := range read.must(t, "get_budget", `{}`)["budgets"].([]any) {
		budget := item.(map[string]any)
		limits[budget["budget"].(string)+" "+budget["state"].(string)] = budget["limit"]
	}
	if limits["Expenses:Food current"] != "1300.00" || limits["出差 upcoming"] != "5200.00" {
		t.Fatalf("limits = %v", limits)
	}
	p.must(t, "set_budget", `{"budget":"出差","amount":"0"}`)
	if got := p.file(t, "budgets.bean"); strings.Contains(got, "budget-plan") || strings.Contains(got, "budget-adjust") {
		t.Fatalf("budgets:\n%s", got)
	}
}

func TestPlanningFilesAreIncludedOnce(t *testing.T) {
	entry := strings.NewReplacer("include \"budgets.bean\"\n", "", "include \"recurring.bean\"\n", "").Replace(planningLedger)
	root := planningFor(t, map[string]string{"main.bean": entry})
	root.must(t, "set_budget", `{"accounts":["Expenses:Food"],"amount":"2000","currency":"CNY"}`)
	root.must(t, "set_budget", `{"budget":"Expenses:Food","amount":"2100"}`)
	target := app.AppLayoutPath([]byte(entry), "budgets.bean")
	if strings.HasPrefix(target, app.ManagedSubtreeDir) {
		if got := root.file(t, "beanpilot/index.bean"); strings.Count(got, `include "budgets.bean"`) != 1 {
			t.Fatalf("index:\n%s", got)
		}
		target = "beanpilot/index.bean"
	}
	if got := root.file(t, "main.bean"); strings.Count(got, `include "`+target+`"`) != 1 {
		t.Fatalf("main:\n%s", got)
	}

	managed := planningFor(t, map[string]string{"main.bean": entry + "include \"beanpilot/index.bean\"\n", "beanpilot/index.bean": "; mine\n"})
	managed.must(t, "set_price", `{"commodity":"usd","price":"7.1","currency":"cny"}`)
	if got := managed.file(t, "beanpilot/index.bean"); got != "; mine\ninclude \"prices/2026.bean\"\n" {
		t.Fatalf("index:\n%s", got)
	}
	if got := managed.file(t, "main.bean"); strings.Count(got, "beanpilot/index.bean") != 1 {
		t.Fatalf("main:\n%s", got)
	}
}

func TestSetRecurringCreatesChangesAndDeletes(t *testing.T) {
	p := planningFor(t, planningLedgerFiles())
	created := p.must(t, "set_recurring", `{"name":"话费","amount":"59","currency":"CNY","from":"Assets:Cash","to":"Expenses:Food","start":"2026-07-05"}`)
	id := created["rule"].(map[string]any)["id"].(string)
	if len(id) != 8 || !strings.Contains(p.file(t, "recurring.bean"), `2026-07-05 custom "recurring" "`+id+`" "话费"`) {
		t.Fatalf("created = %v\n%s", created, p.file(t, "recurring.bean"))
	}
	// Another day of the month does not bring back periods already recorded.
	p.must(t, "record_recurring", `{"id":"rent","count":2}`)
	changed := p.must(t, "set_recurring", `{"id":"rent","start":"2026-05-10","amount":"3600"}`)["rule"].(map[string]any)
	if changed["next"] != "2026-08-10" || changed["amount"] != "3600" || changed["name"] != "房租" {
		t.Fatalf("changed = %v", changed)
	}
	p.must(t, "delete_recurring", `{"id":"rent"}`)
	if strings.Contains(p.file(t, "recurring.bean"), "房租") {
		t.Fatal("the rule is still there")
	}
	for _, params := range []string{`{"id":"nope","amount":"1"}`, `{"id":"` + id + `","from":"Assets:Nope"}`, `{"name":"x"}`} {
		if _, err := p.call(t, "set_recurring", params); err == nil {
			t.Fatalf("%s was accepted", params)
		}
	}
}

func TestRecordRecurringWritesTheEntryAndMovesOn(t *testing.T) {
	p := planningFor(t, planningLedgerFiles())
	if output := p.must(t, "record_recurring", `{"id":"rent","date":"2026-06-01","amount":"3400"}`); output["next"] != "2026-06-30" {
		t.Fatalf("output = %v", output)
	}
	month := app.AppLayoutPath([]byte(planningLedger), "transactions/2026/06.bean")
	if got := p.file(t, month); got != `2026-06-01 * "房租"
  recurring: "rent"
  Expenses:Rent  3400 CNY
  Assets:Cash  -3400 CNY
` {
		t.Fatalf("%s:\n%s", month, got)
	}
	if output := p.must(t, "record_recurring", `{"id":"rent","skip":true}`); output["next"] != "2026-07-31" {
		t.Fatalf("skip = %v", output)
	}
	if strings.Count(p.file(t, month), " * ") != 1 {
		t.Fatal("a skipped period was written")
	}
	if _, err := p.call(t, "record_recurring", `{"id":"rent"}`); err == nil {
		t.Fatal("a period not due yet was recorded")
	}
}

func TestSetPriceKeepsTheAppsFileInOrder(t *testing.T) {
	p := planningFor(t, planningLedgerFiles())
	for _, params := range []string{
		`{"commodity":"USD","price":"7.10","currency":"CNY"}`,
		`{"commodity":"USD","price":"7.00","currency":"CNY","date":"2026-06-02"}`,
		`{"commodity":"USD","price":"7.12","currency":"CNY"}`,
	} {
		p.must(t, "set_price", params)
	}
	name := app.AppLayoutPath([]byte(planningLedger), "prices/2026.bean")
	if got := p.file(t, name); got != "; BeanPilot 写入的汇率和价格。\n2026-06-02 price USD 7.00 CNY\n2026-06-30 price USD 7.12 CNY\n" {
		t.Fatalf("prices:\n%s", got)
	}
	if err := p.files.write(name, []byte("; 手写\n")); err != nil {
		t.Fatal(err)
	}
	if _, err := p.call(t, "set_price", `{"commodity":"USD","price":"7","currency":"CNY"}`); err == nil {
		t.Fatal("a hand-written file was overwritten")
	}
}

func TestPlanningWithoutADraftOnlyReads(t *testing.T) {
	for _, tool := range (planning{now: time.Now}).tools() {
		if strings.HasPrefix(tool.Name(), "set_") || strings.HasSuffix(tool.Name(), "_recurring") && tool.Name() != "get_recurring" {
			t.Fatalf("%s is offered without a draft", tool.Name())
		}
	}
}
