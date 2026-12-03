package mobileagent

import (
	"errors"
	"fmt"
	"net"
	"net/url"
	"strings"

	"github.com/MichaelKinsy/PiG/ai"
)

// builtinProvider is the catalog id of the App's own model service: DeepSeek's
// official models reached through the relay (cmd/ledger-ai-relay), which
// keeps the DeepSeek key and meters each user's allowance. The shell sends
// the relay's base URL in custom.baseURL and a short-lived relay token as the
// API key; nothing else differs from the deepseek provider.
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
