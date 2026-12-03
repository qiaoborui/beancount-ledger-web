package mobileagent

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/MichaelKinsy/PiG/ai"
)

// builtinProvider is the catalog id of the App's own model service: DeepSeek's
// official models reached through the relay (cmd/ledger-ai-relay), which
// keeps the DeepSeek key and meters each user's allowance. The shell sends
// either the relay's base URL in custom.baseURL and a relay token as the API
// key, or, as the App does, a builtinCredential as the API key, which the
// core exchanges for a token itself (see builtinSession); nothing else
// differs from the deepseek provider.
const builtinProvider = "builtin"

// builtinUpstream is the PiG provider whose models the relay serves.
const builtinUpstream = "deepseek"

// catalogSource is the PiG provider whose models a catalog entry lists.
func catalogSource(provider string) string {
	if provider == builtinProvider {
		return builtinUpstream
	}
	return provider
}

// builtinModel is the DeepSeek model id served at the relay. The model keeps
// its DeepSeek provider id, so PiG still applies DeepSeek's wire quirks
// (thinking format, reasoning_content replay) to a URL that is not
// deepseek.com.
func builtinModel(id string, endpoint *customEndpointV1) (*ai.Model, error) {
	base, err := builtinBaseURL(endpoint)
	if err != nil {
		return nil, err
	}
	catalogued := resolveModel(builtinUpstream, strings.TrimSpace(id))
	if catalogued == nil {
		return nil, fmt.Errorf("unknown built-in model %s", id)
	}
	model := *catalogued
	model.ProviderMeta.BaseURL = base
	return &model, nil
}

// builtinBaseURL checks the relay address the shell configured: https, or
// http to this machine for tests and local development.
func builtinBaseURL(endpoint *customEndpointV1) (string, error) {
	if endpoint == nil || strings.TrimSpace(endpoint.BaseURL) == "" {
		return "", errors.New("the built-in model needs the relay address in custom.baseURL")
	}
	if endpoint.API != "" && endpoint.API != "openai-completions" {
		return "", errors.New("the built-in model speaks openai-completions only")
	}
	base, err := url.Parse(strings.TrimSpace(endpoint.BaseURL))
	if err != nil || base.Host == "" || base.User != nil || base.RawQuery != "" || base.Fragment != "" {
		return "", errors.New("the relay address must be an https URL without credentials or query")
	}
	switch base.Scheme {
	case "https":
	case "http":
		if ip := net.ParseIP(base.Hostname()); base.Hostname() != "localhost" && (ip == nil || !ip.IsLoopback()) {
			return "", errors.New("the relay address must use https")
		}
	default:
		return "", errors.New("the relay address must use https")
	}
	return strings.TrimRight(base.String(), "/"), nil
}

// builtinListed is the relay's model list: the catalog's, with no request.
func builtinListed() []listedModelV1 {
	models := []listedModelV1{}
	for _, model := range ai.GetBuiltinModels(builtinUpstream) {
		if model.Type != "" && model.Type != ai.ModelTypeChat {
			continue
		}
		models = append(models, listedModelV1{ID: model.ID, Title: model.DisplayName, Known: true,
			ThinkingLevels: ai.GetSupportedThinkingLevels(model), ContextWindow: model.Capabilities.ContextWindow,
			MaxOutputTokens: model.Capabilities.MaxOutputTokens})
	}
	return models
}

// builtinCredential is the API key the App sends for the built-in service:
// where the relay is and what entitles this install, never a secret of the
// relay's. The core trades it for a short-lived token at /v1/session.
type builtinCredential struct {
	Relay string `json:"relay"`
	// DeviceID keys the free tier; SignedTransaction, the JWS of the current
	// subscription transaction, the paid one.
	DeviceID          string `json:"deviceId"`
	SignedTransaction string `json:"signedTransaction,omitempty"`
	// Grant is what the relay gave this install for an App Attest key; it
	// keys the free tier by that key instead of the device id.
	Grant string `json:"grant,omitempty"`
}

// builtinToken is a relay token and when it stops working.
type builtinToken struct {
	token   string
	expires time.Time
}

// builtinTokens caches tokens by credential for the life of the process, so
// most turns cost no session request.
var (
	builtinTokensMu sync.Mutex
	builtinTokens   = map[string]builtinToken{}
	// builtinTokenMargin is how long a cached token must still last to be
	// reused: longer than any turn.
	builtinTokenMargin = 20 * time.Minute
)

// builtinSession resolves the endpoint and key of a turn. For any provider
// but builtin, and for a builtin key that is a bare token, it changes
// nothing. A builtinCredential becomes the relay endpoint and a token.
func builtinSession(ctx context.Context, client *http.Client, provider, key string, custom *customEndpointV1) (*customEndpointV1, string, error) {
	trimmed := strings.TrimSpace(key)
	if provider != builtinProvider || !strings.HasPrefix(trimmed, "{") {
		return custom, key, nil
	}
	var credential builtinCredential
	if err := json.Unmarshal([]byte(trimmed), &credential); err != nil {
		return nil, "", errors.New("内置模型的凭证格式不对")
	}
	if custom == nil || strings.TrimSpace(custom.BaseURL) == "" {
		custom = &customEndpointV1{API: "openai-completions", BaseURL: credential.Relay}
	}
	base, err := builtinBaseURL(custom)
	if err != nil {
		return nil, "", err
	}
	digest := sha256.Sum256([]byte(base + "\x1f" + credential.DeviceID + "\x1f" + credential.SignedTransaction + "\x1f" + credential.Grant))
	cacheKey := hex.EncodeToString(digest[:])
	builtinTokensMu.Lock()
	cached, ok := builtinTokens[cacheKey]
	builtinTokensMu.Unlock()
	if ok && time.Until(cached.expires) > builtinTokenMargin {
		return custom, cached.token, nil
	}
	fresh, err := requestBuiltinToken(ctx, client, base, credential)
	if err != nil {
		return nil, "", err
	}
	builtinTokensMu.Lock()
	builtinTokens[cacheKey] = fresh
	builtinTokensMu.Unlock()
	return custom, fresh.token, nil
}

func requestBuiltinToken(ctx context.Context, client *http.Client, base string, credential builtinCredential) (builtinToken, error) {
	body, _ := json.Marshal(map[string]string{"deviceId": credential.DeviceID, "signedTransaction": credential.SignedTransaction,
		"grant": credential.Grant})
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, base+"/session", bytes.NewReader(body))
	if err != nil {
		return builtinToken{}, err
	}
	request.Header.Set("Content-Type", "application/json")
	response, err := client.Do(request)
	if err != nil {
		return builtinToken{}, fmt.Errorf("连不上内置模型服务：%w", err)
	}
	defer response.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(response.Body, 64<<10))
	if response.StatusCode != http.StatusOK {
		return builtinToken{}, fmt.Errorf("内置模型服务拒绝了请求（HTTP %d）：%s", response.StatusCode, errorText(raw))
	}
	var session struct {
		Token     string    `json:"token"`
		ExpiresAt time.Time `json:"expiresAt"`
	}
	if err := json.Unmarshal(raw, &session); err != nil || session.Token == "" {
		return builtinToken{}, errors.New("内置模型服务的回复格式不对")
	}
	return builtinToken{token: session.Token, expires: session.ExpiresAt}, nil
}
