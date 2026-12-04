package mobileagent

import (
	"strings"
	"testing"
)

// What an import or a reconciliation lists as missing must say which category
// each row belongs to, from the ledger's own history or from the statement,
// and flag the rows it cannot place, so the answer never has to guess.
var categoryHistory = fakeLedger{
	{Date: "2025-11-20", Payee: "星巴克", Narration: "咖啡", Account: "Assets:Alipay", Amount: -3200, Currency: "CNY", Category: "Expenses:Food"},
	{Date: "2025-12-02", Payee: "星巴克", Narration: "拿铁", Account: "Assets:Alipay", Amount: -3600, Currency: "CNY", Category: "Expenses:Food"},
	{Date: "2025-12-09", Payee: "滴滴出行", Narration: "打车", Account: "Assets:Alipay", Amount: -1800, Currency: "CNY", Category: "Expenses:Transport"},
	{Date: "2025-12-10", Payee: "工资", Narration: "", Account: "Assets:Alipay", Amount: 500000, Currency: "CNY", Category: "Income:Salary"},
}

func TestReconcileSuggestsACategoryFromSimilarLedgerTransactions(t *testing.T) {
	rows := `{"rows":[
		{"date":"2026-01-05","amount":"-38.00","description":"星巴克咖啡（国贸店）"},
		{"date":"2026-01-06","amount":"-20.00","description":"滴滴出行 快车"},
		{"date":"2026-01-07","amount":"-99.00","description":"神秘商户"}],
		"accounts":["Assets:Alipay"],"end":"2026-02-01"}`
	result := asJSON(t, must(reconcile(nil, categoryHistory, []byte(rows))))
	missing := result["missingInLedger"].([]any)
	if len(missing) != 3 {
		t.Fatalf("missing = %v", missing)
	}
	coffee := missing[0].(map[string]any)
	if coffee["suggestedCategory"] != "Expenses:Food" || coffee["needsCategory"] != nil {
		t.Fatalf("coffee = %v", coffee)
	}
	if coffee["suggestedBasis"] != "账本里 2 笔相似交易记在这个分类" {
		t.Fatalf("basis = %v", coffee["suggestedBasis"])
	}
	if ride := missing[1].(map[string]any); ride["suggestedCategory"] != "Expenses:Transport" {
		t.Fatalf("ride = %v", ride)
	}
	unknown := missing[2].(map[string]any)
	if unknown["suggestedCategory"] != nil || unknown["needsCategory"] != true {
		t.Fatalf("a row nothing is like must be flagged, not guessed: %v", unknown)
	}
}

func TestReconcileDoesNotSuggestAnIncomeCategoryForSpending(t *testing.T) {
	history := fakeLedger{{Date: "2025-12-10", Payee: "星巴克", Account: "Assets:Alipay", Amount: 3000, Currency: "CNY", Category: "Income:Refund"}}
	rows := `{"rows":[{"date":"2026-01-05","amount":"-38.00","description":"星巴克咖啡"}],"accounts":["Assets:Alipay"],"end":"2026-02-01"}`
	missing := asJSON(t, must(reconcile(nil, history, []byte(rows))))["missingInLedger"].([]any)
	if entry := missing[0].(map[string]any); entry["suggestedCategory"] != nil || entry["needsCategory"] != true {
		t.Fatalf("spending must not borrow an income category: %v", entry)
	}
}

func TestReconcileCarriesTheStatementsOwnCategory(t *testing.T) {
	runtime := t.TempDir()
	statement := "交易时间,交易分类,交易对方,收/支,金额\n2026-01-05 12:01:02,餐饮美食,食堂,支出,25.00\n2026-01-08 19:30:00,交通出行,滴滴出行,支出,30.00\n"
	path := writeAttachment(t, runtime, "alipay.csv", []byte(statement))
	set := mustOpen(t, runtime, attachmentV1{ID: "a1", Name: "alipay.csv", Path: path})
	result := asJSON(t, must(reconcile(set, fakeLedger{}, []byte(`{"id":"a1","dateColumn":"交易时间","amountColumn":"金额","directionColumn":"收/支",
		"descriptionColumns":["交易对方"],"accounts":["Assets:Alipay"],"end":"2026-02-01"}`))))
	if result["mapping"].(map[string]any)["categoryColumn"] != "交易分类" {
		t.Fatalf("category column not found: %v", result["mapping"])
	}
	missing := result["missingInLedger"].([]any)
	if len(missing) != 2 || missing[0].(map[string]any)["statementCategory"] != "餐饮美食" ||
		missing[1].(map[string]any)["statementCategory"] != "交通出行" {
		t.Fatalf("statement categories not carried: %v", missing)
	}
}

func TestReconcileListsTheCategoryOfExtraLedgerRows(t *testing.T) {
	ledger := fakeLedger{{Date: "2026-01-05", Payee: "便利店", Account: "Assets:Alipay", Amount: -990, Currency: "CNY", Category: "Expenses:Food", File: "a.bean", Line: 3}}
	rows := `{"rows":[{"date":"2026-01-06","amount":"-1.00","description":"别的"}],"accounts":["Assets:Alipay"],"start":"2026-01-01","end":"2026-02-01"}`
	extra := asJSON(t, must(reconcile(nil, ledger, []byte(rows))))["extraInLedger"].([]any)
	if len(extra) != 1 || extra[0].(map[string]any)["category"] != "Expenses:Food" {
		t.Fatalf("extra = %v", extra)
	}
}

func TestAttachmentPromptTellsTheModelToShowCategories(t *testing.T) {
	for _, want := range []string{"suggestedCategory", "statementCategory", "needsCategory", "每一笔都要写明归入的分类"} {
		if !strings.Contains(attachmentPrompt, want) {
			t.Fatalf("attachment prompt lost %q", want)
		}
	}
}
