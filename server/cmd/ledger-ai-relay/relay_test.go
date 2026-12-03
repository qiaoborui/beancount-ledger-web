package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/asn1"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"os"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

var testNow = time.Date(2026, 12, 3, 12, 0, 0, 0, time.UTC)

// fakeApple is a stand-in for Apple's App Store signing chain.
type fakeApple struct {
	roots *x509.CertPool
	chain []string
	key   *ecdsa.PrivateKey
}

func newFakeApple(t *testing.T, markers bool) fakeApple {
	t.Helper()
	certificate := func(template, parent *x509.Certificate, key *ecdsa.PrivateKey, signer *ecdsa.PrivateKey) *x509.Certificate {
		der, err := x509.CreateCertificate(rand.Reader, template, parent, &key.PublicKey, signer)
		if err != nil {
			t.Fatal(err)
		}
		parsed, _ := x509.ParseCertificate(der)
		return parsed
	}
	newKey := func() *ecdsa.PrivateKey {
		key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		return key
	}
	validity := func(serial int64, name string, ca bool) *x509.Certificate {
		return &x509.Certificate{SerialNumber: big.NewInt(serial), Subject: pkix.Name{CommonName: name},
			NotBefore: testNow.AddDate(-1, 0, 0), NotAfter: testNow.AddDate(1, 0, 0), IsCA: ca, BasicConstraintsValid: true,
			KeyUsage: x509.KeyUsageCertSign | x509.KeyUsageDigitalSignature}
	}
	marker := func(oid asn1.ObjectIdentifier) []pkix.Extension {
		if !markers {
			return nil
		}
		return []pkix.Extension{{Id: oid, Value: []byte{5, 0}}}
	}
	rootKey, interKey, leafKey := newKey(), newKey(), newKey()
	rootTemplate := validity(1, "Fake Apple Root", true)
	root := certificate(rootTemplate, rootTemplate, rootKey, rootKey)
	interTemplate := validity(2, "Fake WWDR", true)
	interTemplate.ExtraExtensions = marker(oidWWDRIntermedia)
	inter := certificate(interTemplate, root, interKey, rootKey)
	leafTemplate := validity(3, "Fake StoreKit", false)
	leafTemplate.ExtraExtensions = marker(oidReceiptSigner)
	leaf := certificate(leafTemplate, inter, leafKey, interKey)
	roots := x509.NewCertPool()
	roots.AddCert(root)
	encode := func(c *x509.Certificate) string { return base64.StdEncoding.EncodeToString(c.Raw) }
	return fakeApple{roots: roots, chain: []string{encode(leaf), encode(inter), encode(root)}, key: leafKey}
}

func (a fakeApple) sign(t *testing.T, payload transaction) string {
	t.Helper()
	header, _ := json.Marshal(map[string]any{"alg": "ES256", "x5c": a.chain})
	body, _ := json.Marshal(payload)
	signing := base64.RawURLEncoding.EncodeToString(header) + "." + base64.RawURLEncoding.EncodeToString(body)
	digest := sha256.Sum256([]byte(signing))
	r, s, err := ecdsa.Sign(rand.Reader, a.key, digest[:])
	if err != nil {
		t.Fatal(err)
	}
	signature := make([]byte, 64)
	r.FillBytes(signature[:32])
	s.FillBytes(signature[32:])
	return signing + "." + base64.RawURLEncoding.EncodeToString(signature)
}

func subscription(expires time.Time) transaction {
	return transaction{BundleID: "com.example.ledger", ProductID: "pro.monthly", OriginalTransactionID: "1000",
		ExpiresDate: expires.UnixMilli(), Environment: "Production"}
}

type harness struct {
	relay    *relay
	server   *httptest.Server
	apple    fakeApple
	upstream *httptest.Server
	// seen is the last body DeepSeek received, and its Authorization.
	seen, seenKey string
}

// newHarness runs the relay in front of a fake DeepSeek that answers with
// reply, which it builds from the request body.
func newHarness(t *testing.T, reply func(w http.ResponseWriter, body map[string]any)) *harness {
	t.Helper()
	h := &harness{apple: newFakeApple(t, true)}
	h.upstream = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		h.seen, h.seenKey = string(raw), r.Header.Get("Authorization")
		var body map[string]any
		_ = json.Unmarshal(raw, &body)
		reply(w, body)
	}))
	t.Cleanup(h.upstream.Close)
	now := func() time.Time { return testNow }
	ledger, err := openSpendLedger(t.TempDir(), now)
	if err != nil {
		t.Fatal(err)
	}
	h.relay = &relay{
		verifier:    &verifier{roots: h.apple.roots, bundleID: "com.example.ledger", now: now},
		tokens:      tokens{secret: []byte(strings.Repeat("s", 32)), ttl: time.Hour, now: now},
		ledger:      ledger,
		upstream:    h.upstream.URL,
		upstreamKey: "deepseek-key",
		client:      h.upstream.Client(),
		proProducts: []string{"pro.monthly"},
		limits:      map[string]int64{tierFree: 10_000, tierPro: 3_000_000},
		prices:      map[string]price{"deepseek-flash": {input: 0.3, cachedInput: 0.006, output: 1.2}},
		now:         now,
		inFlight:    map[string]int{},
	}
	h.server = httptest.NewServer(h.relay.routes())
	t.Cleanup(h.server.Close)
	return h
}

func (h *harness) post(t *testing.T, path, token string, body any) (*http.Response, string) {
	t.Helper()
	raw, _ := json.Marshal(body)
	request, _ := http.NewRequest(http.MethodPost, h.server.URL+path, strings.NewReader(string(raw)))
	if token != "" {
		request.Header.Set("Authorization", "Bearer "+token)
	}
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	text, _ := io.ReadAll(response.Body)
	return response, string(text)
}

func (h *harness) session(t *testing.T, body sessionRequest) sessionResponse {
	t.Helper()
	response, text := h.post(t, "/v1/session", "", body)
	if response.StatusCode != http.StatusOK {
		t.Fatalf("session: %d %s", response.StatusCode, text)
	}
	var parsed sessionResponse
	_ = json.Unmarshal([]byte(text), &parsed)
	return parsed
}

func streamingReply(w http.ResponseWriter, _ map[string]any) {
	w.Header().Set("Content-Type", "text/event-stream")
	_, _ = io.WriteString(w, "data: {\"choices\":[{\"delta\":{\"content\":\"好\"}}],\"usage\":null}\n\n")
	_, _ = io.WriteString(w, "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":1000,\"completion_tokens\":100,\"prompt_cache_hit_tokens\":800}}\n\n")
	_, _ = io.WriteString(w, "data: [DONE]\n\n")
}

func TestSubscriberGetsTheProTierUntilTheSubscriptionEnds(t *testing.T) {
	h := newHarness(t, streamingReply)
	expires := testNow.Add(30 * time.Minute)
	got := h.session(t, sessionRequest{SignedTransaction: h.apple.sign(t, subscription(expires))})
	if got.Tier != tierPro || got.LimitUSD != 3 || !got.ExpiresAt.Equal(expires.Truncate(time.Second)) {
		t.Fatalf("session = %+v", got)
	}
	who, err := h.relay.tokens.parse(got.Token)
	if err != nil || who.Subject != "sub:1000" {
		t.Fatalf("token claims = %+v, %v", who, err)
	}
}

func TestLapsedOrUnknownProductFallsBackToTheFreeTier(t *testing.T) {
	h := newHarness(t, streamingReply)
	lapsed := subscription(testNow.Add(-time.Hour))
	other := subscription(testNow.Add(time.Hour))
	other.ProductID = "tip.jar"
	revoked := subscription(testNow.Add(time.Hour))
	revoked.RevocationDate = testNow.UnixMilli()
	for name, purchase := range map[string]transaction{"lapsed": lapsed, "other product": other, "revoked": revoked} {
		got := h.session(t, sessionRequest{SignedTransaction: h.apple.sign(t, purchase), DeviceID: "device-0123456789abcdef"})
		if got.Tier != tierFree {
			t.Fatalf("%s: tier %s", name, got.Tier)
		}
	}
}

func TestForgedTransactionsAreRefused(t *testing.T) {
	h := newHarness(t, streamingReply)
	stranger := newFakeApple(t, true)
	unmarked := newFakeApple(t, false)
	otherApp := subscription(testNow.Add(time.Hour))
	otherApp.BundleID = "com.other.app"
	sandbox := subscription(testNow.Add(time.Hour))
	sandbox.Environment = "Sandbox"
	valid := h.apple.sign(t, subscription(testNow.Add(time.Hour)))
	parts := strings.Split(valid, ".")
	tampered := parts[0] + "." + base64.RawURLEncoding.EncodeToString([]byte(`{"bundleId":"com.example.ledger","productId":"pro.monthly","originalTransactionId":"9","expiresDate":9999999999999,"environment":"Production"}`)) + "." + parts[2]
	for name, jws := range map[string]string{
		"unknown root":     stranger.sign(t, subscription(testNow.Add(time.Hour))),
		"no Apple markers": unmarked.sign(t, subscription(testNow.Add(time.Hour))),
		"tampered payload": tampered,
		"other app":        h.apple.sign(t, otherApp),
		"sandbox":          h.apple.sign(t, sandbox),
		"not a JWS":        "abc",
	} {
		if name == "no Apple markers" {
			h.relay.verifier.roots.AddCert(mustParse(t, unmarked.chain[2]))
		}
		response, _ := h.post(t, "/v1/session", "", sessionRequest{SignedTransaction: jws, DeviceID: "device-0123456789abcdef"})
		if response.StatusCode != http.StatusUnauthorized {
			t.Fatalf("%s: status %d", name, response.StatusCode)
		}
	}
}

func mustParse(t *testing.T, encoded string) *x509.Certificate {
	der, _ := base64.StdEncoding.DecodeString(encoded)
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	return cert
}

func TestChatStreamsThroughAndChargesTheReportedUsage(t *testing.T) {
	h := newHarness(t, streamingReply)
	token := h.session(t, sessionRequest{SignedTransaction: h.apple.sign(t, subscription(testNow.Add(time.Hour)))}).Token
	response, text := h.post(t, "/v1/chat/completions", token, map[string]any{"model": "deepseek-flash", "stream": true,
		"messages": []any{map[string]string{"role": "user", "content": "hi"}}})
	if response.StatusCode != http.StatusOK || !strings.Contains(text, "好") || !strings.Contains(text, "[DONE]") {
		t.Fatalf("stream = %d %q", response.StatusCode, text)
	}
	if h.seenKey != "Bearer deepseek-key" || !strings.Contains(h.seen, `"include_usage":true`) {
		t.Fatalf("upstream got key %q body %s", h.seenKey, h.seen)
	}
	// 200 uncached × 0.3 + 800 cached × 0.006 + 100 output × 1.2 = 184.8 µ$.
	if spent, _ := h.relay.ledger.spentBy("sub:1000"); spent != 185 {
		t.Fatalf("spent = %d", spent)
	}
}

func TestChatRefusesWithoutATokenOrForAnotherModel(t *testing.T) {
	h := newHarness(t, streamingReply)
	token := h.session(t, sessionRequest{DeviceID: "device-0123456789abcdef"}).Token
	if response, _ := h.post(t, "/v1/chat/completions", "", map[string]any{"model": "deepseek-flash"}); response.StatusCode != http.StatusUnauthorized {
		t.Fatalf("no token: %d", response.StatusCode)
	}
	if response, _ := h.post(t, "/v1/chat/completions", token+"x", map[string]any{"model": "deepseek-flash"}); response.StatusCode != http.StatusUnauthorized {
		t.Fatalf("bad token: %d", response.StatusCode)
	}
	if response, _ := h.post(t, "/v1/chat/completions", token, map[string]any{"model": "deepseek-reasoner-xl"}); response.StatusCode != http.StatusBadRequest {
		t.Fatalf("other model: %d", response.StatusCode)
	}
	if h.seen != "" {
		t.Fatal("a refused request reached DeepSeek")
	}
}

func TestSpentAllowanceIsRefusedUntilNextMonth(t *testing.T) {
	h := newHarness(t, streamingReply)
	token := h.session(t, sessionRequest{DeviceID: "device-0123456789abcdef"}).Token
	if err := h.relay.ledger.charge("dev:device-0123456789abcdef", 10_000); err != nil {
		t.Fatal(err)
	}
	response, text := h.post(t, "/v1/chat/completions", token, map[string]any{"model": "deepseek-flash", "stream": true})
	if response.StatusCode != http.StatusPaymentRequired || !strings.Contains(text, "quota_exceeded") {
		t.Fatalf("spent allowance: %d %s", response.StatusCode, text)
	}
	h.relay.ledger.(*spendLedger).now = func() time.Time { return testNow.AddDate(0, 1, 0) }
	if spent, _ := h.relay.ledger.spentBy("dev:device-0123456789abcdef"); spent != 0 {
		t.Fatalf("next month starts at %d", spent)
	}
}

func TestAStreamWithoutUsageIsChargedAnEstimate(t *testing.T) {
	h := newHarness(t, func(w http.ResponseWriter, _ map[string]any) {
		w.Header().Set("Content-Type", "text/event-stream")
		_, _ = io.WriteString(w, "data: {\"choices\":[{\"delta\":{\"content\":\""+strings.Repeat("x", 300)+"\"}}]}\n\n")
	})
	token := h.session(t, sessionRequest{DeviceID: "device-0123456789abcdef"}).Token
	h.post(t, "/v1/chat/completions", token, map[string]any{"model": "deepseek-flash", "stream": true})
	if spent, _ := h.relay.ledger.spentBy("dev:device-0123456789abcdef"); spent <= 0 {
		t.Fatal("a stream without usage was free")
	}
}

func TestUpstreamErrorsPassThroughUncharged(t *testing.T) {
	h := newHarness(t, func(w http.ResponseWriter, _ map[string]any) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusServiceUnavailable)
		_, _ = io.WriteString(w, `{"error":{"message":"Server is busy"}}`)
	})
	token := h.session(t, sessionRequest{DeviceID: "device-0123456789abcdef"}).Token
	response, text := h.post(t, "/v1/chat/completions", token, map[string]any{"model": "deepseek-flash", "stream": true})
	if response.StatusCode != http.StatusServiceUnavailable || !strings.Contains(text, "Server is busy") {
		t.Fatalf("upstream error: %d %s", response.StatusCode, text)
	}
	if spent, _ := h.relay.ledger.spentBy("dev:device-0123456789abcdef"); spent != 0 {
		t.Fatalf("a failed request was charged %d", spent)
	}
}

func TestSpendSurvivesARestart(t *testing.T) {
	dir := t.TempDir()
	now := func() time.Time { return testNow }
	first, _ := openSpendLedger(dir, now)
	if err := first.charge("dev:a", 42); err != nil {
		t.Fatal(err)
	}
	second, _ := openSpendLedger(dir, now)
	if spent, _ := second.spentBy("dev:a"); spent != 42 {
		t.Fatalf("after restart: %d", spent)
	}
}

func TestEmbeddedAppleRootAndCatalogPrices(t *testing.T) {
	if _, err := newVerifier("com.example.ledger", false); err != nil {
		t.Fatal(err)
	}
	prices := deepSeekPrices()
	if len(prices) == 0 {
		t.Fatal("PiG lists no DeepSeek models")
	}
	for id, p := range prices {
		if p.input <= 0 || p.output <= 0 {
			t.Fatalf("%s has no price: %+v", id, p)
		}
	}
}

func TestConfigurationIsRequired(t *testing.T) {
	env := map[string]string{"DEEPSEEK_API_KEY": "k", "RELAY_TOKEN_SECRET": strings.Repeat("s", 32), "RELAY_DATA_DIR": t.TempDir()}
	if _, err := fromEnvironment(func(name string) string { return env[name] }); err != nil {
		t.Fatal(err)
	}
	for _, missing := range []string{"DEEPSEEK_API_KEY", "RELAY_TOKEN_SECRET"} {
		saved := env[missing]
		env[missing] = ""
		if _, err := fromEnvironment(func(name string) string { return env[name] }); err == nil {
			t.Fatalf("starts without %s", missing)
		}
		env[missing] = saved
	}
}

// TestPostgresSpend runs against RELAY_TEST_DATABASE_URL when it is set,
// e.g. a throwaway Postgres container.
func TestPostgresSpend(t *testing.T) {
	url := os.Getenv("RELAY_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("RELAY_TEST_DATABASE_URL is not set")
	}
	month := testNow
	store, err := openPGSpend(context.Background(), url, func() time.Time { return month })
	if err != nil {
		t.Fatal(err)
	}
	subject := "dev:pg-" + strconv.FormatInt(time.Now().UnixNano(), 10)
	if spent, err := store.spentBy(subject); err != nil || spent != 0 {
		t.Fatalf("fresh subject: %d, %v", spent, err)
	}
	var wg sync.WaitGroup
	for range 20 {
		wg.Add(1)
		go func() { defer wg.Done(); _ = store.charge(subject, 5) }()
	}
	wg.Wait()
	if spent, _ := store.spentBy(subject); spent != 100 {
		t.Fatalf("concurrent charges lost: %d", spent)
	}
	month = testNow.AddDate(0, 1, 0)
	if spent, _ := store.spentBy(subject); spent != 0 {
		t.Fatalf("next month starts at %d", spent)
	}
	// A second instance sees the same totals.
	month = testNow
	other, err := openPGSpend(context.Background(), url, func() time.Time { return month })
	if err != nil {
		t.Fatal(err)
	}
	if spent, _ := other.spentBy(subject); spent != 100 {
		t.Fatalf("second instance sees %d", spent)
	}
}

func TestFreeSessionsAreBrakedPerAddress(t *testing.T) {
	h := newHarness(t, streamingReply)
	now := testNow
	h.relay.freeSessions = newFreeSessionLimit(2, false, func() time.Time { return now })
	device := func(n int) sessionRequest { return sessionRequest{DeviceID: fmt.Sprintf("device-%016d", n)} }
	for n := range 2 {
		h.session(t, device(n))
	}
	// The same devices refresh freely; a third new one is refused.
	h.session(t, device(0))
	if response, text := h.post(t, "/v1/session", "", device(2)); response.StatusCode != http.StatusTooManyRequests {
		t.Fatalf("third device: %d %s", response.StatusCode, text)
	}
	// A subscriber is never braked.
	got := h.session(t, sessionRequest{SignedTransaction: h.apple.sign(t, subscription(testNow.Add(time.Hour)))})
	if got.Tier != tierPro {
		t.Fatalf("subscriber tier %s", got.Tier)
	}
	// An hour later the address starts over.
	now = testNow.Add(time.Hour)
	h.session(t, device(2))
}

func TestClientAddressTrustsForwardedOnlyBehindAProxy(t *testing.T) {
	request := httptest.NewRequest(http.MethodPost, "/v1/session", nil)
	request.RemoteAddr = "10.0.0.1:5000"
	request.Header.Set("X-Forwarded-For", "203.0.113.7, 10.0.0.2")
	if got := newFreeSessionLimit(1, false, time.Now).clientAddress(request); got != "10.0.0.1" {
		t.Fatalf("direct: %s", got)
	}
	if got := newFreeSessionLimit(1, true, time.Now).clientAddress(request); got != "203.0.113.7" {
		t.Fatalf("behind proxy: %s", got)
	}
}
