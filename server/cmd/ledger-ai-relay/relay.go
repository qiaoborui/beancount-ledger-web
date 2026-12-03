package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math"
	"net/http"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/MichaelKinsy/PiG/ai"
)

const (
	maxSessionBytes = 64 << 10
	// A turn carries the whole transcript; DeepSeek's 1M-token context is a
	// few megabytes of text.
	maxChatBytes = 16 << 20
	// Requests one subject may have in flight at once.
	maxInFlight = 3
)

// price is the upstream cost of a model in micro-dollars per token, which is
// the same number as dollars per million tokens.
type price struct{ input, cachedInput, output float64 }

// relay is the App's built-in model service: it exchanges a StoreKit
// transaction (or, without one, a device id) for a short-lived token, and
// forwards chat completions to DeepSeek with the relay's own key, charging
// each subject's monthly allowance by the usage DeepSeek reports. Request
// and response bodies are never logged or stored.
type relay struct {
	verifier    *verifier
	tokens      tokens
	ledger      spendStore
	upstream    string
	upstreamKey string
	client      *http.Client
	// proProducts are the subscription product ids that grant the pro tier.
	proProducts []string
	// limits are each tier's monthly allowance in micro-dollars.
	limits map[string]int64
	prices map[string]price
	now    func() time.Time
	// freeSessions brakes free-tier sessions per client address; nil: none.
	freeSessions *freeSessionLimit

	mu       sync.Mutex
	inFlight map[string]int
}

// deepSeekPrices reads DeepSeek's official prices from PiG's catalog, the
// same models the App's built-in provider offers.
func deepSeekPrices() map[string]price {
	prices := map[string]price{}
	for _, model := range ai.GetBuiltinModels("deepseek") {
		caps := model.Capabilities
		prices[model.ID] = price{input: caps.InputCostPer1M, cachedInput: caps.CacheReadCostPer1M, output: caps.OutputCostPer1M}
	}
	return prices
}

func (r *relay) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("ok")) })
	mux.HandleFunc("POST /v1/session", r.session)
	mux.HandleFunc("GET /v1/usage", r.usage)
	mux.HandleFunc("POST /v1/chat/completions", r.chat)
	return mux
}

type sessionRequest struct {
	// SignedTransaction is the JWS of the App's current subscription
	// transaction (StoreKit 2 VerificationResult.jwsRepresentation).
	SignedTransaction string `json:"signedTransaction"`
	// DeviceID identifies an install for the free tier.
	DeviceID string `json:"deviceId"`
}

type allowance struct {
	Tier     string    `json:"tier"`
	LimitUSD float64   `json:"limitUSD"`
	SpentUSD float64   `json:"spentUSD"`
	ResetsAt time.Time `json:"resetsAt"`
}

type sessionResponse struct {
	Token     string    `json:"token"`
	ExpiresAt time.Time `json:"expiresAt"`
	allowance
}

func (r *relay) session(w http.ResponseWriter, req *http.Request) {
	var body sessionRequest
	if err := json.NewDecoder(io.LimitReader(req.Body, maxSessionBytes)).Decode(&body); err != nil {
		writeError(w, http.StatusBadRequest, "invalid_request", "请求格式不对")
		return
	}
	subject, tier, notAfter := "", tierFree, time.Time{}
	if strings.TrimSpace(body.SignedTransaction) != "" {
		purchase, err := r.verifier.verify(body.SignedTransaction)
		if err != nil {
			slog.Warn("relay: refused transaction", "error", err)
			writeError(w, http.StatusUnauthorized, "invalid_transaction", "订阅凭证无法验证")
			return
		}
		if slices.Contains(r.proProducts, purchase.ProductID) && purchase.RevocationDate == 0 && purchase.expires().After(r.now()) {
			subject, tier, notAfter = "sub:"+purchase.OriginalTransactionID, tierPro, purchase.expires()
		}
	}
	if subject == "" {
		id := strings.TrimSpace(body.DeviceID)
		if len(id) < 16 || len(id) > 128 {
			writeError(w, http.StatusBadRequest, "invalid_request", "缺少设备标识")
			return
		}
		if !r.freeSessions.allow(r.freeSessions.clientAddress(req), id) {
			writeError(w, http.StatusTooManyRequests, "too_many_requests", "这个网络上新开的免费会话太多，请稍后再试")
			return
		}
		subject = "dev:" + id
	}
	token, expires := r.tokens.issue(subject, tier, notAfter)
	current, err := r.allowanceOf(subject, tier)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "server_error", "服务暂时不可用")
		return
	}
	writeJSON(w, http.StatusOK, sessionResponse{Token: token, ExpiresAt: expires, allowance: current})
}

func (r *relay) usage(w http.ResponseWriter, req *http.Request) {
	who, ok := r.authorize(w, req)
	if !ok {
		return
	}
	current, err := r.allowanceOf(who.Subject, who.Tier)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "server_error", "服务暂时不可用")
		return
	}
	writeJSON(w, http.StatusOK, current)
}

func (r *relay) allowanceOf(subject, tier string) (allowance, error) {
	spent, err := r.ledger.spentBy(subject)
	if err != nil {
		return allowance{}, err
	}
	return allowance{Tier: tier, LimitUSD: float64(r.limits[tier]) / 1e6, SpentUSD: float64(spent) / 1e6,
		ResetsAt: nextMonth(r.now())}, nil
}

func (r *relay) authorize(w http.ResponseWriter, req *http.Request) (claims, bool) {
	token, ok := strings.CutPrefix(req.Header.Get("Authorization"), "Bearer ")
	if !ok {
		writeError(w, http.StatusUnauthorized, "invalid_token", "需要重新登录内置模型")
		return claims{}, false
	}
	who, err := r.tokens.parse(token)
	if err != nil {
		writeError(w, http.StatusUnauthorized, "invalid_token", "需要重新登录内置模型")
		return claims{}, false
	}
	return who, true
}

func (r *relay) chat(w http.ResponseWriter, req *http.Request) {
	who, ok := r.authorize(w, req)
	if !ok {
		return
	}
	spent, err := r.ledger.spentBy(who.Subject)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "server_error", "服务暂时不可用")
		return
	}
	if spent >= r.limits[who.Tier] {
		writeError(w, http.StatusPaymentRequired, "quota_exceeded", "本月的内置模型额度已用完")
		return
	}
	if !r.enter(who.Subject) {
		writeError(w, http.StatusTooManyRequests, "too_many_requests", "同时进行的对话太多，请稍后再试")
		return
	}
	defer r.leave(who.Subject)

	raw, err := io.ReadAll(io.LimitReader(req.Body, maxChatBytes+1))
	if err != nil || len(raw) > maxChatBytes {
		writeError(w, http.StatusRequestEntityTooLarge, "invalid_request", "对话太长")
		return
	}
	body, model, streaming, err := r.prepare(raw)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid_request", err.Error())
		return
	}
	// The upstream call outlives a client that hangs up, so its usage is
	// still known and charged; it stops when the stream ends.
	upstreamCtx, cancel := context.WithTimeout(context.WithoutCancel(req.Context()), 15*time.Minute)
	defer cancel()
	upstreamReq, err := http.NewRequestWithContext(upstreamCtx, http.MethodPost, r.upstream+"/chat/completions", bytes.NewReader(body))
	if err != nil {
		writeError(w, http.StatusInternalServerError, "server_error", "服务暂时不可用")
		return
	}
	upstreamReq.Header.Set("Content-Type", "application/json")
	upstreamReq.Header.Set("Accept", req.Header.Get("Accept"))
	upstreamReq.Header.Set("Authorization", "Bearer "+r.upstreamKey)
	response, err := r.client.Do(upstreamReq)
	if err != nil {
		writeError(w, http.StatusBadGateway, "upstream_unavailable", "模型服务暂时连不上")
		return
	}
	defer response.Body.Close()

	w.Header().Set("Content-Type", response.Header.Get("Content-Type"))
	w.WriteHeader(response.StatusCode)
	if response.StatusCode/100 != 2 {
		// DeepSeek's own error, passed on; a refused request costs nothing.
		_, _ = io.Copy(w, io.LimitReader(response.Body, 1<<20))
		return
	}
	var used *usage
	var written int
	if streaming {
		used, written = relayStream(w, response.Body)
	} else {
		reply, _ := io.ReadAll(response.Body)
		written = len(reply)
		_, _ = w.Write(reply)
		var parsed struct{ Usage *usage }
		if json.Unmarshal(reply, &parsed) == nil {
			used = parsed.Usage
		}
	}
	if used == nil {
		// No usage (the stream broke off): charge an estimate of roughly
		// three bytes a token, so ending a stream early is never free.
		used = &usage{PromptTokens: len(raw) / 3, CompletionTokens: written / 3}
	}
	if err := r.ledger.charge(who.Subject, r.cost(model, *used)); err != nil {
		slog.Error("relay: could not record spend", "error", err)
	}
}

// prepare checks the request names a served model and makes a stream report
// its usage. Everything else is passed to DeepSeek as the App sent it.
func (r *relay) prepare(raw []byte) (body []byte, model string, streaming bool, err error) {
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil {
		return nil, "", false, errors.New("请求格式不对")
	}
	if err := json.Unmarshal(fields["model"], &model); err != nil || r.prices[model] == (price{}) {
		return nil, "", false, fmt.Errorf("内置服务不提供模型 %q", model)
	}
	_ = json.Unmarshal(fields["stream"], &streaming)
	if streaming {
		fields["stream_options"] = json.RawMessage(`{"include_usage":true}`)
	}
	body, err = json.Marshal(fields)
	return body, model, streaming, err
}

// usage is an OpenAI-style usage object; DeepSeek reports cache hits as
// prompt_cache_hit_tokens, others as prompt_tokens_details.cached_tokens.
type usage struct {
	PromptTokens         int `json:"prompt_tokens"`
	CompletionTokens     int `json:"completion_tokens"`
	PromptCacheHitTokens int `json:"prompt_cache_hit_tokens"`
	PromptTokensDetails  *struct {
		CachedTokens int `json:"cached_tokens"`
	} `json:"prompt_tokens_details"`
}

func (u usage) cached() int {
	cached := u.PromptCacheHitTokens
	if cached == 0 && u.PromptTokensDetails != nil {
		cached = u.PromptTokensDetails.CachedTokens
	}
	return min(cached, u.PromptTokens)
}

// cost is the upstream price of usage in micro-dollars, rounded up.
func (r *relay) cost(model string, used usage) int64 {
	p := r.prices[model]
	cached := used.cached()
	micros := float64(used.PromptTokens-cached)*p.input + float64(cached)*p.cachedInput + float64(used.CompletionTokens)*p.output
	return int64(math.Ceil(micros))
}

// relayStream copies a server-sent event stream to the client as it comes,
// flushing after each event, and returns the last usage the stream reported
// and how many bytes it carried.
func relayStream(w http.ResponseWriter, body io.Reader) (*usage, int) {
	flusher, _ := w.(http.Flusher)
	reader := bufio.NewReaderSize(body, 64<<10)
	var last *usage
	written := 0
	clientGone := false
	for {
		line, err := reader.ReadBytes('\n')
		if len(line) > 0 {
			written += len(line)
			if !clientGone {
				if _, werr := w.Write(line); werr != nil {
					clientGone = true
				} else if flusher != nil && len(bytes.TrimSpace(line)) == 0 {
					flusher.Flush()
				}
			}
			if data, ok := bytes.CutPrefix(bytes.TrimSpace(line), []byte("data:")); ok && bytes.Contains(data, []byte(`"usage"`)) {
				var chunk struct{ Usage *usage }
				if json.Unmarshal(bytes.TrimSpace(data), &chunk) == nil && chunk.Usage != nil {
					last = chunk.Usage
				}
			}
		}
		if err != nil {
			if flusher != nil && !clientGone {
				flusher.Flush()
			}
			return last, written
		}
	}
}

func (r *relay) enter(subject string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.inFlight[subject] >= maxInFlight {
		return false
	}
	r.inFlight[subject]++
	return true
}

func (r *relay) leave(subject string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.inFlight[subject]--; r.inFlight[subject] <= 0 {
		delete(r.inFlight, subject)
	}
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}

// writeError answers in the OpenAI error shape, whose message PiG shows to
// the user; code lets the App recognise the case.
func writeError(w http.ResponseWriter, status int, code, message string) {
	writeJSON(w, status, map[string]any{"error": map[string]string{"message": message, "type": code, "code": code}})
}
