package mobileagent

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestCatalogOffersTheBuiltInServiceFirst(t *testing.T) {
	var catalog struct {
		Providers []struct {
			ID     string
			Models []struct{ ID string }
		}
	}
	if err := json.Unmarshal([]byte(ModelCatalogJSON()), &catalog); err != nil {
		t.Fatal(err)
	}
	first := catalog.Providers[0]
	if first.ID != builtinProvider || len(first.Models) == 0 {
		t.Fatalf("built-in service is not first with models: %+v", catalog.Providers)
	}
	for _, model := range first.Models {
		if !strings.HasPrefix(model.ID, "deepseek") {
			t.Fatalf("built-in service lists %s", model.ID)
		}
	}
}

func TestBuiltInModelGoesToTheRelayAsDeepSeek(t *testing.T) {
	var hit, model, key string
	var thinking bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body map[string]any
		raw, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(raw, &body)
		hit, key = r.URL.Path, r.Header.Get("Authorization")
		model, _ = body["model"].(string)
		_, thinking = body["thinking"]
		w.WriteHeader(http.StatusPaymentRequired)
		_, _ = w.Write([]byte(`{"error":{"message":"本月额度已用完"}}`))
	}))
	defer server.Close()
	response := runTurnFor(t, map[string]any{"version": 1, "workspaceRoot": committedWorkspace(t), "provider": builtinProvider,
		"model": "deepseek-flash", "apiKey": "relay-token", "message": "hi", "thinking": "high",
		"custom": map[string]any{"api": "openai-completions", "baseURL": server.URL + "/v1/"}})
	if hit != "/v1/chat/completions" || model != "deepseek-flash" || key != "Bearer relay-token" {
		t.Fatalf("request went to %q for model %q with key %q", hit, model, key)
	}
	if !thinking {
		t.Fatal("DeepSeek's thinking parameter was not sent to the relay")
	}
	if response.OK || !strings.Contains(response.Error, "本月额度已用完") {
		t.Fatalf("relay error not surfaced: %+v", response)
	}
}

func TestBuiltInModelRejectsBadConfiguration(t *testing.T) {
	root := committedWorkspace(t)
	for name, request := range map[string]map[string]any{
		"no relay":       {"model": "deepseek-flash"},
		"plain http":     {"model": "deepseek-flash", "custom": map[string]any{"baseURL": "http://relay.example.com/v1"}},
		"other protocol": {"model": "deepseek-flash", "custom": map[string]any{"api": "anthropic-messages", "baseURL": "https://relay.example.com/v1"}},
		"credentials":    {"model": "deepseek-flash", "custom": map[string]any{"baseURL": "https://u:p@relay.example.com/v1"}},
		"unknown model":  {"model": "gpt-5", "custom": map[string]any{"baseURL": "https://relay.example.com/v1"}},
	} {
		request["version"], request["workspaceRoot"], request["message"], request["provider"] = 1, root, "hi", builtinProvider
		if response := runTurnFor(t, request); response.OK || response.Error == "" {
			t.Fatalf("%s accepted: %+v", name, response)
		}
	}
}

func TestListModelsAnswersTheBuiltInServiceWithoutARequest(t *testing.T) {
	var response listResponseV1
	if err := json.Unmarshal([]byte(ListModelsJSON(`{"version":1,"provider":"builtin"}`)), &response); err != nil {
		t.Fatal(err)
	}
	if !response.OK || len(response.Models) == 0 || !response.Models[0].Known {
		t.Fatalf("built-in list: %+v", response)
	}
}

func TestBuiltInCredentialIsExchangedForACachedToken(t *testing.T) {
	sessions, chats := 0, []string{}
	var sent map[string]string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/session":
			sessions++
			_ = json.NewDecoder(r.Body).Decode(&sent)
			_, _ = w.Write([]byte(`{"token":"tok-1","expiresAt":"` + time.Now().Add(time.Hour).Format(time.RFC3339) + `"}`))
		case "/v1/chat/completions":
			chats = append(chats, r.Header.Get("Authorization"))
			w.WriteHeader(http.StatusPaymentRequired)
			_, _ = w.Write([]byte(`{"error":{"message":"本月的内置模型额度已用完"}}`))
		}
	}))
	defer server.Close()
	credential, _ := json.Marshal(builtinCredential{Relay: server.URL + "/v1", DeviceID: "device-0123456789abcdef", SignedTransaction: "jws", Grant: "grant-1"})
	for range 2 {
		response := runTurnFor(t, map[string]any{"version": 1, "workspaceRoot": committedWorkspace(t), "provider": builtinProvider,
			"model": "deepseek-flash", "apiKey": string(credential), "message": "hi"})
		if response.OK || !strings.Contains(response.Error, "额度已用完") {
			t.Fatalf("relay error not surfaced: %+v", response)
		}
	}
	if sessions != 1 || sent["deviceId"] != "device-0123456789abcdef" || sent["signedTransaction"] != "jws" || sent["grant"] != "grant-1" {
		t.Fatalf("sessions = %d, sent %v", sessions, sent)
	}
	if len(chats) != 2 || chats[0] != "Bearer tok-1" || chats[1] != "Bearer tok-1" {
		t.Fatalf("chat authorizations = %v", chats)
	}
}

func TestBuiltInSessionRefusalIsShown(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = w.Write([]byte(`{"error":{"message":"订阅凭证无法验证"}}`))
	}))
	defer server.Close()
	credential, _ := json.Marshal(builtinCredential{Relay: server.URL + "/v1", DeviceID: "device-refused-0123456789", SignedTransaction: "bad"})
	response := runTurnFor(t, map[string]any{"version": 1, "workspaceRoot": committedWorkspace(t), "provider": builtinProvider,
		"model": "deepseek-flash", "apiKey": string(credential), "message": "hi"})
	if response.OK || !strings.Contains(response.Error, "订阅凭证无法验证") {
		t.Fatalf("session refusal not surfaced: %+v", response)
	}
}
