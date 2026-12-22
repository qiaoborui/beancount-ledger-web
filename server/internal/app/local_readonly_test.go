package app

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"reflect"
	"strconv"
	"strings"
	"testing"
)

// readOnlyStreamFixture is the ordinary stream fixture as the runtime exports
// it for a ledger whose plugins it left out.
func readOnlyStreamFixture(t *testing.T, plugins ...string) []byte {
	t.Helper()
	lines := bytes.SplitAfter(canonicalStreamForLedgerFixture(t), []byte("\n"))
	option, err := json.Marshal(map[string]any{"type": "option", "key": localUnsupportedPluginsOption, "value": strings.Join(plugins, "\n")})
	if err != nil {
		t.Fatal(err)
	}
	// Header, the new option, then everything but the old footer.
	body := append(append(append([]byte{}, lines[0]...), option...), '\n')
	entries := 0
	for _, line := range lines[1:] {
		if len(line) == 0 || bytes.Contains(line, []byte(`"type":"footer"`)) {
			continue
		}
		if bytes.Contains(line, []byte(`"type":"entry"`)) {
			entries++
		}
		body = append(body, line...)
	}
	digest := sha256.Sum256(body)
	return append(body, []byte(`{"type":"footer","entries":`+strconv.Itoa(entries)+`,"sha256":"`+hex.EncodeToString(digest[:])+"\"}\n")...)
}

func readOnlyRequest(input LocalRequest, handle, method, path string, body string) LocalRequest {
	input.ModelHandle, input.Method, input.Path = handle, method, path
	input.Body = json.RawMessage(body)
	return input
}

func bootstrapPagePlugins(t *testing.T, input LocalRequest, handle string) []string {
	t.Helper()
	request := readOnlyRequest(input, handle, http.MethodGet, "/api/ledger/bootstrap/page", "")
	request.Body = nil
	request.Query = map[string]string{"start": "2026-05-01", "end": "2026-06-01", "today": "2026-05-31", "valuationCurrency": "CNY"}
	status, raw, err := DispatchLocalRequest(request)
	if err != nil || status != http.StatusOK {
		t.Fatal(status, err)
	}
	var page localBootstrapPage
	if err := json.Unmarshal(raw, &page); err != nil {
		t.Fatal(err)
	}
	return page.UnsupportedPlugins
}

func TestLocalReadOnlyLedgerReadsAndRefusesEveryMutation(t *testing.T) {
	generation := localTestRequest(t)
	handle, _ := registerStreamHandleFixture(t, generation, readOnlyStreamFixture(t, "example.first", "example.second"))
	want := []string{"example.first", "example.second"}
	if got := bootstrapPagePlugins(t, generation, handle); !reflect.DeepEqual(got, want) {
		t.Fatal(got)
	}
	// A stage inherits the model the way every preview and commit does.
	stage := stageClone(t, generation)
	before, err := LocalModelSourceVersion(stage)
	if err != nil {
		t.Fatal(err)
	}
	for _, mutation := range []struct{ method, path string }{
		{http.MethodPost, "/api/ledger/append"},
		{http.MethodPost, "/api/ledger/append-batch"},
		{http.MethodPost, "/api/ledger/transactions"},
		{http.MethodPost, "/api/ledger/transactions/tags"},
		{http.MethodPost, "/api/ledger/accounts"},
		{http.MethodPost, "/api/ledger/accounts/operations"},
		{http.MethodPost, "/api/ledger/reconciliation"},
		{http.MethodPost, "/api/ledger/imports/commit"},
		{http.MethodPost, "/api/ledger/imports/post-date-backfill/apply"},
		{http.MethodPut, "/api/ledger/transactions"},
		{http.MethodPut, "/api/ledger/editor/file"},
		{http.MethodDelete, "/api/ledger/transactions"},
	} {
		// A stage registration serves one request.
		staged, _ := registerStreamHandleFixture(t, stage, readOnlyStreamFixture(t, "example.first", "example.second"))
		status, _, err := DispatchLocalRequest(readOnlyRequest(stage, staged, mutation.method, mutation.path, `{}`))
		var readOnly *LocalReadOnlyError
		if status != http.StatusConflict || !errors.As(err, &readOnly) || !reflect.DeepEqual(readOnly.Plugins, want) ||
			!strings.Contains(err.Error(), "example.first") {
			t.Errorf("%s %s: %d %v", mutation.method, mutation.path, status, err)
		}
	}
	after, err := LocalModelSourceVersion(stage)
	if err != nil || after != before {
		t.Fatal("a refused mutation changed the ledger", err)
	}
}

func TestLocalReadOnlyFollowsTheCurrentContent(t *testing.T) {
	generation := localTestRequest(t)
	for _, stream := range [][]byte{readOnlyStreamFixture(t, "example.first"), canonicalStreamForLedgerFixture(t)} {
		handle, _ := registerStreamHandleFixture(t, generation, stream)
		plugins := bootstrapPagePlugins(t, generation, handle)
		if plugins == nil {
			t.Fatal("the page must always say which plugins did not run")
		}
		stage := stageClone(t, generation)
		staged, _ := registerStreamHandleFixture(t, stage, stream)
		_, _, err := DispatchLocalRequest(readOnlyRequest(stage, staged, http.MethodPost, "/api/ledger/transactions", `{}`))
		var readOnly *LocalReadOnlyError
		if errors.As(err, &readOnly) != (len(plugins) > 0) {
			t.Fatal(plugins, err)
		}
		ReleaseLocalModel(staged)
		ReleaseLocalModel(handle)
	}
}
