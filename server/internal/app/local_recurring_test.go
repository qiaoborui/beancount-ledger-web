package app

import (
	"reflect"
	"strings"
	"testing"
	"testing/fstest"
)

// recurringFixture is written the way LedgerRecurring.swift writes it.
const recurringFixture = `; 我的账单

2026-01-31 custom "recurring" "3f2a9c1e" "房租"
  every: "1 month"
  next: 2026-02-28
  amount: 3500.00 CNY
  from-account: Assets:Bank
  to-account: Expenses:Rent
  payee: "房东 \"李\""
  note: "keep me"

2026-03-01 custom "recurring" "b" "健身"
  every: "2 week"
  next: 2026-03-01
  until: 2026-04-01
  paused: TRUE
  amount: 100 CNY
  from-account: Assets:Bank
  to-account: Expenses:Sport
`

func TestRecurringFileRoundTripsWhatTheAppWrites(t *testing.T) {
	file := ParseRecurringFile(recurringFixture)
	rules, unreadable := file.Rules()
	if len(rules) != 2 || unreadable != 0 {
		t.Fatalf("rules %+v, unreadable %d", rules, unreadable)
	}
	rent := rules[0]
	if rent.Name != "房租" || rent.Payee != `房东 "李"` || rent.Amount != "3500.00" || rent.From != "Assets:Bank" || rent.Unit != "month" {
		t.Fatalf("rent = %+v", rent)
	}
	for _, rule := range rules {
		if err := file.Save(rule); err != nil {
			t.Fatal(err)
		}
	}
	if file.Text() != recurringFixture {
		t.Fatalf("an unchanged save rewrote the file:\n%s", file.Text())
	}
	if !file.Remove("3f2a9c1e") || strings.Contains(file.Text(), "房租") || !strings.HasPrefix(file.Text(), "; 我的账单\n\n2026-03-01") {
		t.Fatalf("after remove:\n%s", file.Text())
	}
}

func TestRecurringPeriodsCountFromTheAnchor(t *testing.T) {
	rule := RecurringRule{Start: "2026-01-31", Next: "2026-01-31", Interval: 1, Unit: "month"}
	if due := rule.Due("2026-04-30"); !reflect.DeepEqual(due, []string{"2026-01-31", "2026-02-28", "2026-03-31", "2026-04-30"}) {
		t.Fatalf("due = %v", due)
	}
	rule.Until = "2026-03-01"
	if due := rule.Due("2026-04-30"); len(due) != 2 {
		t.Fatalf("due until = %v", due)
	}
	rule.Paused = true
	if due := rule.Due("2026-04-30"); len(due) != 0 {
		t.Fatalf("paused due = %v", due)
	}
	for _, test := range []struct {
		unit            string
		interval        int
		after, expected string
	}{
		{"day", 3, "2026-02-01", "2026-02-03"},
		{"week", 2, "2026-02-14", "2026-02-28"},
		{"year", 1, "2026-01-31", "2027-01-31"},
		{"month", 3, "2026-01-01", "2026-01-31"},
	} {
		rule := RecurringRule{Start: "2026-01-31", Interval: test.interval, Unit: test.unit}
		if next := rule.PeriodAfter(test.after); next != test.expected {
			t.Fatalf("%s after %s = %s, want %s", test.unit, test.after, next, test.expected)
		}
	}
}

func TestAppFilePathFollowsTheLayoutAndAnExistingFile(t *testing.T) {
	entry := &fstest.MapFile{Data: []byte("include \"beanpilot/index.bean\"\n")}
	managed := fstest.MapFS{"main.bean": entry, "beanpilot/index.bean": {}}
	if got := AppFilePath(managed, "main.bean", "budgets.bean"); got != AppLayoutPath(entry.Data, "budgets.bean") {
		t.Fatalf("placed at %s", got)
	}
	managed["budgets.bean"] = &fstest.MapFile{}
	delete(managed, "beanpilot/budgets.bean")
	if got := AppFilePath(managed, "main.bean", "budgets.bean"); got != "budgets.bean" {
		t.Fatalf("existing file at %s", got)
	}
}
