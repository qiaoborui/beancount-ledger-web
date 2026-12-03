package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/asn1"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"io"
	"math/big"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/fxamacker/cbor/v2"
)

const testAppID = "TEAM123456.com.example.ledger"

// fakeAttest stands in for Apple's App Attest CA.
type fakeAttest struct {
	roots    *x509.CertPool
	rootKey  *ecdsa.PrivateKey
	root     *x509.Certificate
	interKey *ecdsa.PrivateKey
	inter    *x509.Certificate
	appID    string
	aaguid   []byte
	counter  uint32
	badNonce bool
}

func newFakeAttest(t *testing.T) *fakeAttest {
	t.Helper()
	f := &fakeAttest{appID: testAppID, aaguid: aaguidProduction}
	f.rootKey, _ = ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	f.interKey, _ = ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	root := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "Fake App Attest Root"},
		NotBefore: testNow.AddDate(-1, 0, 0), NotAfter: testNow.AddDate(5, 0, 0), IsCA: true, BasicConstraintsValid: true,
		KeyUsage: x509.KeyUsageCertSign}
	der, _ := x509.CreateCertificate(rand.Reader, root, root, &f.rootKey.PublicKey, f.rootKey)
	f.root, _ = x509.ParseCertificate(der)
	inter := &x509.Certificate{SerialNumber: big.NewInt(2), Subject: pkix.Name{CommonName: "Fake App Attest CA 1"},
		NotBefore: testNow.AddDate(-1, 0, 0), NotAfter: testNow.AddDate(5, 0, 0), IsCA: true, BasicConstraintsValid: true,
		KeyUsage: x509.KeyUsageCertSign}
	der, _ = x509.CreateCertificate(rand.Reader, inter, f.root, &f.interKey.PublicKey, f.rootKey)
	f.inter, _ = x509.ParseCertificate(der)
	f.roots = x509.NewCertPool()
	f.roots.AddCert(f.root)
	return f
}

// attest makes what DCAppAttestService.attestKey would return for a new key
// over challenge: the key id and the attestation object.
func (f *fakeAttest) attest(t *testing.T, challenge string) (string, []byte) {
	t.Helper()
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	point, _ := key.PublicKey.ECDH()
	keyID := sha256.Sum256(point.Bytes())
	appHash := sha256.Sum256([]byte(f.appID))
	auth := append([]byte{}, appHash[:]...)
	auth = append(auth, 0x40)
	auth = binary.BigEndian.AppendUint32(auth, f.counter)
	auth = append(auth, f.aaguid...)
	auth = binary.BigEndian.AppendUint16(auth, uint16(len(keyID)))
	auth = append(auth, keyID[:]...)
	clientHash := sha256.Sum256([]byte(challenge))
	nonce := sha256.Sum256(append(append([]byte{}, auth...), clientHash[:]...))
	if f.badNonce {
		nonce[0] ^= 0xff
	}
	extension, _ := asn1.Marshal(struct {
		Nonce []byte `asn1:"explicit,tag:1"`
	}{nonce[:]})
	leaf := &x509.Certificate{SerialNumber: big.NewInt(3), Subject: pkix.Name{CommonName: "credential"},
		NotBefore: testNow.Add(-time.Hour), NotAfter: testNow.AddDate(0, 0, 30),
		ExtraExtensions: []pkix.Extension{{Id: oidAttestNonce, Value: extension}}}
	der, err := x509.CreateCertificate(rand.Reader, leaf, f.inter, &key.PublicKey, f.interKey)
	if err != nil {
		t.Fatal(err)
	}
	object, err := cbor.Marshal(attestationObject{Fmt: "apple-appattest",
		AttStmt: attestationStatement{X5C: [][]byte{der, f.inter.Raw}, Receipt: []byte("receipt")}, AuthData: auth})
	if err != nil {
		t.Fatal(err)
	}
	return base64.StdEncoding.EncodeToString(keyID[:]), object
}

func (h *harness) enableAttest(f *fakeAttest, development bool) {
	now := func() time.Time { return testNow }
	h.relay.attest = &attestVerifier{roots: f.roots, appID: testAppID, development: development, now: now}
	h.relay.challenges = challenges{secret: []byte("challenge-secret"), now: now}
	h.relay.grants = tokens{secret: []byte("grant-secret"), ttl: 180 * 24 * time.Hour, now: now}
}

func (h *harness) challenge(t *testing.T) string {
	t.Helper()
	response, err := http.Get(h.server.URL + "/v1/attest/challenge")
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	var body struct{ Challenge string }
	raw, _ := io.ReadAll(response.Body)
	_ = json.Unmarshal(raw, &body)
	if body.Challenge == "" {
		t.Fatalf("no challenge: %s", raw)
	}
	return body.Challenge
}

func attestedSession(keyID string, object []byte, challenge string) sessionRequest {
	return sessionRequest{DeviceID: "device-0123456789abcdef", Attestation: &attestationRequest{
		KeyID: keyID, Object: base64.StdEncoding.EncodeToString(object), Challenge: challenge}}
}

func TestAttestedKeyEarnsAGrantThatKeysTheFreeTier(t *testing.T) {
	h := newHarness(t, streamingReply)
	f := newFakeAttest(t)
	h.enableAttest(f, false)
	challenge := h.challenge(t)
	keyID, object := f.attest(t, challenge)
	first := h.session(t, attestedSession(keyID, object, challenge))
	if first.Grant == "" || first.Tier != tierFree {
		t.Fatalf("attested session = %+v", first)
	}
	if who, _ := h.relay.tokens.parse(first.Token); who.Subject != "att:"+keyID {
		t.Fatalf("subject %q", who.Subject)
	}
	// Later sessions present the grant alone, and get the same subject.
	again := h.session(t, sessionRequest{DeviceID: "another-device-0123456789", Grant: first.Grant})
	if who, _ := h.relay.tokens.parse(again.Token); who.Subject != "att:"+keyID || again.Grant != "" {
		t.Fatalf("grant session = %+v (%s)", again, who.Subject)
	}
	// A grant is not a chat token.
	if response, _ := h.post(t, "/v1/chat/completions", first.Grant, map[string]any{"model": "deepseek-flash"}); response.StatusCode != http.StatusUnauthorized {
		t.Fatalf("grant used as token: %d", response.StatusCode)
	}
}

func TestBadAttestationsAreRefused(t *testing.T) {
	for name, tweak := range map[string]func(f *fakeAttest){
		"another app":             func(f *fakeAttest) { f.appID = "TEAM123456.com.other.app" },
		"development key":         func(f *fakeAttest) { f.aaguid = aaguidDevelopment },
		"used key":                func(f *fakeAttest) { f.counter = 1 },
		"nonce not the challenge": func(f *fakeAttest) { f.badNonce = true },
	} {
		h := newHarness(t, streamingReply)
		f := newFakeAttest(t)
		h.enableAttest(f, false)
		tweak(f)
		challenge := h.challenge(t)
		keyID, object := f.attest(t, challenge)
		if response, text := h.post(t, "/v1/session", "", attestedSession(keyID, object, challenge)); response.StatusCode != http.StatusUnauthorized {
			t.Fatalf("%s: %d %s", name, response.StatusCode, text)
		}
	}
}

func TestAttestationNeedsOurChallengeAndRoot(t *testing.T) {
	h := newHarness(t, streamingReply)
	f := newFakeAttest(t)
	h.enableAttest(f, false)
	// A challenge the relay never issued.
	keyID, object := f.attest(t, "made-up-challenge")
	if response, _ := h.post(t, "/v1/session", "", attestedSession(keyID, object, "made-up-challenge")); response.StatusCode != http.StatusUnauthorized {
		t.Fatalf("foreign challenge: %d", response.StatusCode)
	}
	// An expired one.
	challenge := h.challenge(t)
	h.relay.challenges.now = func() time.Time { return testNow.Add(challengeTTL + time.Second) }
	keyID, object = f.attest(t, challenge)
	if response, _ := h.post(t, "/v1/session", "", attestedSession(keyID, object, challenge)); response.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expired challenge: %d", response.StatusCode)
	}
	h.relay.challenges.now = func() time.Time { return testNow }
	// A chain from someone else's CA.
	stranger := newFakeAttest(t)
	challenge = h.challenge(t)
	keyID, object = stranger.attest(t, challenge)
	if response, _ := h.post(t, "/v1/session", "", attestedSession(keyID, object, challenge)); response.StatusCode != http.StatusUnauthorized {
		t.Fatalf("foreign root: %d", response.StatusCode)
	}
}

func TestDevelopmentKeysOnlyWhenAllowed(t *testing.T) {
	h := newHarness(t, streamingReply)
	f := newFakeAttest(t)
	f.aaguid = aaguidDevelopment
	h.enableAttest(f, true)
	challenge := h.challenge(t)
	keyID, object := f.attest(t, challenge)
	if got := h.session(t, attestedSession(keyID, object, challenge)); got.Grant == "" {
		t.Fatalf("development key refused: %+v", got)
	}
}

func TestRequiredAttestationRefusesPlainDeviceIDs(t *testing.T) {
	h := newHarness(t, streamingReply)
	h.enableAttest(newFakeAttest(t), false)
	h.relay.attestRequired = true
	response, text := h.post(t, "/v1/session", "", sessionRequest{DeviceID: "device-0123456789abcdef"})
	if response.StatusCode != http.StatusUnauthorized || !strings.Contains(text, "attestation_required") {
		t.Fatalf("plain device id: %d %s", response.StatusCode, text)
	}
	// Subscribers need no attestation.
	if got := h.session(t, sessionRequest{SignedTransaction: h.apple.sign(t, subscription(testNow.Add(time.Hour)))}); got.Tier != tierPro {
		t.Fatalf("subscriber tier %s", got.Tier)
	}
}

func TestEmbeddedAppAttestRoot(t *testing.T) {
	if _, err := newAttestVerifier(testAppID, false); err != nil {
		t.Fatal(err)
	}
}
