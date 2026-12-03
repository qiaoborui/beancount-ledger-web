// Command ledger-ai-relay is the App's built-in model service. The App's
// on-device agent talks to it as an OpenAI-compatible endpoint; the relay
// holds the DeepSeek API key, checks the caller's App Store subscription,
// and meters a monthly allowance per subscriber (or per install on the free
// tier). It stores only spend totals; conversations pass through unlogged.
//
// Configuration (environment):
//
//	DEEPSEEK_API_KEY        required
//	RELAY_TOKEN_SECRET      required, at least 32 bytes; signs relay tokens
//	RELAY_PRO_PRODUCTS      comma-separated subscription product ids
//	RELAY_BUNDLE_ID         the App's bundle id (com.qiaoborui.ledger)
//	RELAY_FREE_MONTHLY_USD  free tier's monthly upstream spend (0.20)
//	RELAY_PRO_MONTHLY_USD   subscriber's monthly upstream spend (3.00)
//	RELAY_SANDBOX           "true" to accept Sandbox/TestFlight transactions
//	RELAY_DATABASE_URL      Postgres for spend totals; required to run more
//	                        than one instance (Cloud Run). Unset: a file
//	RELAY_DATA_DIR          where spend totals are kept without a database
//	                        (./relay-data)
//	RELAY_FREE_SESSIONS_PER_IP  new free-tier devices one address may open
//	                        per hour (5; 0 turns the brake off)
//	RELAY_TRUST_PROXY       "true" behind a proxy that sets X-Forwarded-For
//	                        (Cloud Run)
//	RELAY_APP_ID            "<team id>.<bundle id>" for App Attest
//	                        (6YJVKL5GXV.com.qiaoborui.ledger)
//	RELAY_ATTEST            "off" turns App Attest off (on by default)
//	RELAY_ATTEST_DEVELOPMENT  "true" also accepts development App Attest keys
//	                        (builds installed from Xcode)
//	RELAY_ATTEST_REQUIRED   "true" refuses free-tier sessions without an
//	                        attested key
//	PORT                    listen port (8080)
//	DEEPSEEK_BASE_URL       upstream (https://api.deepseek.com)
package main

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
)

func main() {
	handler, err := fromEnvironment(os.Getenv)
	if err != nil {
		slog.Error("ledger-ai-relay: configuration", "error", err)
		os.Exit(2)
	}
	port := envOr(os.Getenv, "PORT", "8080")
	server := &http.Server{Addr: ":" + port, Handler: handler, ReadHeaderTimeout: 10 * time.Second}
	slog.Info("ledger-ai-relay listening", "port", port)
	if err := server.ListenAndServe(); err != nil {
		slog.Error("ledger-ai-relay", "error", err)
		os.Exit(1)
	}
}

func fromEnvironment(getenv func(string) string) (http.Handler, error) {
	key := strings.TrimSpace(getenv("DEEPSEEK_API_KEY"))
	if key == "" {
		return nil, errors.New("DEEPSEEK_API_KEY is required")
	}
	secret := getenv("RELAY_TOKEN_SECRET")
	if len(secret) < 32 {
		return nil, errors.New("RELAY_TOKEN_SECRET must be at least 32 bytes")
	}
	free, err := dollars(envOr(getenv, "RELAY_FREE_MONTHLY_USD", "0.20"))
	if err != nil {
		return nil, fmt.Errorf("RELAY_FREE_MONTHLY_USD: %w", err)
	}
	pro, err := dollars(envOr(getenv, "RELAY_PRO_MONTHLY_USD", "3.00"))
	if err != nil {
		return nil, fmt.Errorf("RELAY_PRO_MONTHLY_USD: %w", err)
	}
	verify, err := newVerifier(envOr(getenv, "RELAY_BUNDLE_ID", "com.qiaoborui.ledger"), getenv("RELAY_SANDBOX") == "true")
	if err != nil {
		return nil, err
	}
	var ledger spendStore
	if url := strings.TrimSpace(getenv("RELAY_DATABASE_URL")); url != "" {
		if ledger, err = openPGSpend(context.Background(), url, time.Now); err != nil {
			return nil, fmt.Errorf("RELAY_DATABASE_URL: %w", err)
		}
	} else if ledger, err = openSpendLedger(envOr(getenv, "RELAY_DATA_DIR", "relay-data"), time.Now); err != nil {
		return nil, err
	}
	perIP, err := strconv.Atoi(envOr(getenv, "RELAY_FREE_SESSIONS_PER_IP", "5"))
	if err != nil || perIP < 0 {
		return nil, errors.New("RELAY_FREE_SESSIONS_PER_IP must be a non-negative number")
	}
	var attest *attestVerifier
	if getenv("RELAY_ATTEST") != "off" {
		if attest, err = newAttestVerifier(envOr(getenv, "RELAY_APP_ID", "6YJVKL5GXV.com.qiaoborui.ledger"),
			getenv("RELAY_ATTEST_DEVELOPMENT") == "true"); err != nil {
			return nil, err
		}
	}
	var products []string
	for _, product := range strings.Split(getenv("RELAY_PRO_PRODUCTS"), ",") {
		if product = strings.TrimSpace(product); product != "" {
			products = append(products, product)
		}
	}
	r := &relay{
		verifier:       verify,
		tokens:         tokens{secret: []byte(secret), ttl: time.Hour, now: time.Now},
		ledger:         ledger,
		upstream:       strings.TrimRight(envOr(getenv, "DEEPSEEK_BASE_URL", "https://api.deepseek.com"), "/"),
		upstreamKey:    key,
		client:         &http.Client{Transport: &http.Transport{Proxy: http.ProxyFromEnvironment, ResponseHeaderTimeout: 5 * time.Minute}},
		proProducts:    products,
		limits:         map[string]int64{tierFree: free, tierPro: pro},
		prices:         deepSeekPrices(),
		now:            time.Now,
		inFlight:       map[string]int{},
		freeSessions:   newFreeSessionLimit(perIP, getenv("RELAY_TRUST_PROXY") == "true", time.Now),
		attest:         attest,
		challenges:     challenges{secret: derive(secret, "challenge"), now: time.Now},
		grants:         tokens{secret: derive(secret, "grant"), ttl: 180 * 24 * time.Hour, now: time.Now},
		attestRequired: getenv("RELAY_ATTEST_REQUIRED") == "true",
	}
	return r.routes(), nil
}

func envOr(getenv func(string) string, name, fallback string) string {
	if value := strings.TrimSpace(getenv(name)); value != "" {
		return value
	}
	return fallback
}

// dollars parses an amount in USD into micro-dollars.
func dollars(text string) (int64, error) {
	value, err := strconv.ParseFloat(text, 64)
	if err != nil || value < 0 {
		return 0, errors.New("must be a non-negative amount in USD")
	}
	return int64(value * 1e6), nil
}

// derive is a key for one purpose from the relay's secret, so a value signed
// for one purpose never verifies as another.
func derive(secret, purpose string) []byte {
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(purpose))
	return mac.Sum(nil)
}
