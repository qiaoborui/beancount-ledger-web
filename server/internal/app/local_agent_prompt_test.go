package app

import (
	"encoding/json"
	"strings"
	"testing"
)

// Account links that carry no currency still open (the app resolves one),
// but the prompt asks for &currency= whenever the tools reported it.
func TestLocalAgentSystemPromptAccountLinksMentionCurrency(t *testing.T) {
	for _, canEdit := range []bool{false, true} {
		prompt := LocalAgentSystemPrompt(canEdit)
		if !strings.Contains(prompt, "ledger://accounts?account=Expenses:Food") {
			t.Fatalf("canEdit=%v: prompt lost the account link example", canEdit)
		}
		if !strings.Contains(prompt, "&currency=") {
			t.Fatalf("canEdit=%v: prompt does not tell the model to add &currency= to account links", canEdit)
		}
	}
}

// Writing is the app's decision, taken after validation: the model must not
// describe a change as written, and must not promise the user has to confirm
// every one of them.
func TestLocalAgentSystemPromptDoesNotClaimAWrite(t *testing.T) {
	prompt := LocalAgentSystemPrompt(true)
	if strings.Contains(prompt, "用户点「写入账本」才会真正写入") {
		t.Fatal("prompt still says the change card's button is the only way a change is written")
	}
	for _, want := range []string{"校验通过后会写入", "不能说「已记账」或「已写入」", "删除文件或一次删改很多行时会先让用户确认"} {
		if !strings.Contains(prompt, want) {
			t.Fatalf("prompt lost %q", want)
		}
	}
}

// A list of transactions the assistant shows after an import or a write must
// say where each one went: the prompt asks for the category in every
// transaction list, and tells the model what to write when there is none.
func TestLocalAgentSystemPromptAsksForACategoryInTransactionLists(t *testing.T) {
	for _, canEdit := range []bool{false, true} {
		prompt := LocalAgentSystemPrompt(canEdit)
		for _, want := range []string{"导入账单、记账后列出交易必须带分类", "没写 account 的显示为「未分类」", "加一列「分类」"} {
			if !strings.Contains(prompt, want) {
				t.Fatalf("canEdit=%v: prompt lost %q", canEdit, want)
			}
		}
	}
}

// What the person has to check comes right after the conclusion, and the
// app's own list of changed transactions is not repeated in the reply.
func TestLocalAgentSystemPromptPutsWhatNeedsCheckingFirst(t *testing.T) {
	for _, canEdit := range []bool{false, true} {
		if prompt := LocalAgentSystemPrompt(canEdit); !strings.Contains(prompt, "第一句就是结论或答案") || !strings.Contains(prompt, "「**需要你确认**」") {
			t.Fatalf("canEdit=%v: prompt does not lead with the conclusion and what needs checking", canEdit)
		}
	}
	if !strings.Contains(LocalAgentSystemPrompt(true), "回复里不要再逐笔列这些交易") {
		t.Fatal("prompt lets the reply repeat the change card")
	}
}

// The visual example is shown to the model as JSON to copy, so it must be
// valid JSON (the app's tests decode the same file) and stay in the prompt.
func TestLocalAgentSystemPromptVisualExampleIsValidJSON(t *testing.T) {
	var example struct {
		Blocks []map[string]any `json:"blocks"`
	}
	if err := json.Unmarshal([]byte(agentVisualExample), &example); err != nil {
		t.Fatalf("visual example is not valid JSON: %v", err)
	}
	if len(example.Blocks) == 0 {
		t.Fatal("visual example has no blocks")
	}
	prompt := LocalAgentSystemPrompt(false)
	if !strings.Contains(prompt, "```visual\n"+agentVisualExample+"```") {
		t.Fatal("prompt lost the visual example fence")
	}
}

// The examples are in yuan, and the model copied that onto counts and dollar
// amounts: the prompt says units follow the data.
func TestLocalAgentSystemPromptAsksForTheDataUnit(t *testing.T) {
	prompt := LocalAgentSystemPrompt(false)
	for _, want := range []string{"不要照抄示例里的「元」", "其他币种写币种代码", `"label":"笔数","value":86,"unit":"笔"`} {
		if !strings.Contains(prompt, want) {
			t.Fatalf("prompt lost %q", want)
		}
	}
}
