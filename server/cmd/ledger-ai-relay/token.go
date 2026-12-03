package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"strings"
	"time"
)

// Tiers a token grants.
const (
	tierFree = "free"
	tierPro  = "pro"
)

// claims are what a relay token carries. Subject is whose allowance a
// request spends: "sub:<originalTransactionId>" for a subscriber,
// "dev:<device id>" for the free tier.
type claims struct {
	Subject string `json:"sub"`
	Tier    string `json:"tier"`
	Expires int64  `json:"exp"`
}

// tokens are short-lived and signed with HMAC-SHA256, so the relay keeps no
// session state: a token is the claims, a dot, and their signature.
type tokens struct {
	secret []byte
	ttl    time.Duration
	now    func() time.Time
}

func (t tokens) issue(subject, tier string, notAfter time.Time) (string, time.Time) {
	expires := t.now().Add(t.ttl)
	if !notAfter.IsZero() && notAfter.Before(expires) {
		expires = notAfter
	}
	body, _ := json.Marshal(claims{Subject: subject, Tier: tier, Expires: expires.Unix()})
	encoded := base64.RawURLEncoding.EncodeToString(body)
	return encoded + "." + t.sign(encoded), expires
}

func (t tokens) parse(token string) (claims, error) {
	encoded, signature, ok := strings.Cut(strings.TrimSpace(token), ".")
	if !ok || !hmac.Equal([]byte(signature), []byte(t.sign(encoded))) {
		return claims{}, errors.New("invalid token")
	}
	raw, err := base64.RawURLEncoding.DecodeString(encoded)
	if err != nil {
		return claims{}, errors.New("invalid token")
	}
	var parsed claims
	if err := json.Unmarshal(raw, &parsed); err != nil || parsed.Subject == "" {
		return claims{}, errors.New("invalid token")
	}
	if t.now().Unix() >= parsed.Expires {
		return claims{}, errors.New("token expired")
	}
	return parsed, nil
}

func (t tokens) sign(encoded string) string {
	mac := hmac.New(sha256.New, t.secret)
	mac.Write([]byte(encoded))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}
