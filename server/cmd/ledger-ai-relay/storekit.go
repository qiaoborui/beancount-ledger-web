package main

import (
	"crypto/ecdsa"
	"crypto/sha256"
	"crypto/x509"
	_ "embed"
	"encoding/asn1"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"strings"
	"time"
)

// appleRootG3 is Apple Root CA - G3, which anchors every StoreKit 2 signed
// transaction. SHA-256 fingerprint
// 63:34:3A:BF:B8:9A:6A:03:EB:B5:7E:9B:3F:5F:A7:BE:7C:4F:5C:75:6F:30:17:B3:A8:C4:88:C3:65:3E:91:79.
//
//go:embed AppleRootCA-G3.pem
var appleRootG3 []byte

// The marker extensions Apple puts on the App Store signing chain: the leaf
// that signs receipts and the WWDR intermediate that issued it.
var (
	oidReceiptSigner  = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 11, 1}
	oidWWDRIntermedia = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 2, 1}
)

// transaction is the part of a JWSTransactionDecodedPayload the relay uses.
type transaction struct {
	BundleID              string `json:"bundleId"`
	ProductID             string `json:"productId"`
	OriginalTransactionID string `json:"originalTransactionId"`
	ExpiresDate           int64  `json:"expiresDate"`
	RevocationDate        int64  `json:"revocationDate"`
	Environment           string `json:"environment"`
}

func (t transaction) expires() time.Time { return time.UnixMilli(t.ExpiresDate) }

// verifier checks StoreKit 2 signed transactions offline, the way Apple's
// App Store Server Library does: an ES256 JWS whose x5c chain ends in Apple's
// root, with Apple's marker extensions on the leaf and intermediate.
type verifier struct {
	roots *x509.CertPool
	// bundleID is the App's; transactions of any other app are refused.
	bundleID string
	// sandbox accepts Sandbox and Xcode transactions (TestFlight, review).
	sandbox bool
	now     func() time.Time
}

func newVerifier(bundleID string, sandbox bool) (*verifier, error) {
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(appleRootG3) {
		return nil, errors.New("embedded Apple root does not parse")
	}
	return &verifier{roots: roots, bundleID: bundleID, sandbox: sandbox, now: time.Now}, nil
}

func (v *verifier) verify(jws string) (transaction, error) {
	parts := strings.Split(strings.TrimSpace(jws), ".")
	if len(parts) != 3 {
		return transaction{}, errors.New("signed transaction is not a JWS")
	}
	var header struct {
		Alg string   `json:"alg"`
		X5C []string `json:"x5c"`
	}
	if err := decodeSegment(parts[0], &header); err != nil {
		return transaction{}, fmt.Errorf("JWS header: %w", err)
	}
	if header.Alg != "ES256" || len(header.X5C) != 3 {
		return transaction{}, errors.New("JWS must be ES256 with a three-certificate x5c chain")
	}
	certs := make([]*x509.Certificate, len(header.X5C))
	for i, encoded := range header.X5C {
		der, err := base64.StdEncoding.DecodeString(encoded)
		if err != nil {
			return transaction{}, fmt.Errorf("x5c[%d]: %w", i, err)
		}
		if certs[i], err = x509.ParseCertificate(der); err != nil {
			return transaction{}, fmt.Errorf("x5c[%d]: %w", i, err)
		}
	}
	leaf, intermediate := certs[0], certs[1]
	if !hasExtension(leaf, oidReceiptSigner) || !hasExtension(intermediate, oidWWDRIntermedia) {
		return transaction{}, errors.New("certificate chain is not Apple's App Store chain")
	}
	intermediates := x509.NewCertPool()
	intermediates.AddCert(intermediate)
	// The chain is checked against now, not the signing date: an expired
	// signing certificate is refused rather than trusted for old receipts.
	if _, err := leaf.Verify(x509.VerifyOptions{Roots: v.roots, Intermediates: intermediates,
		CurrentTime: v.now(), KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny}}); err != nil {
		return transaction{}, fmt.Errorf("certificate chain: %w", err)
	}
	key, ok := leaf.PublicKey.(*ecdsa.PublicKey)
	if !ok {
		return transaction{}, errors.New("signing key is not ECDSA")
	}
	signature, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil || len(signature) != 64 {
		return transaction{}, errors.New("JWS signature is malformed")
	}
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	r, s := new(big.Int).SetBytes(signature[:32]), new(big.Int).SetBytes(signature[32:])
	if !ecdsa.Verify(key, digest[:], r, s) {
		return transaction{}, errors.New("JWS signature does not verify")
	}
	var payload transaction
	if err := decodeSegment(parts[1], &payload); err != nil {
		return transaction{}, fmt.Errorf("JWS payload: %w", err)
	}
	if payload.BundleID != v.bundleID {
		return transaction{}, fmt.Errorf("transaction belongs to %q", payload.BundleID)
	}
	if payload.Environment != "Production" && !v.sandbox {
		return transaction{}, fmt.Errorf("%s transactions are not accepted", payload.Environment)
	}
	if payload.OriginalTransactionID == "" {
		return transaction{}, errors.New("transaction has no originalTransactionId")
	}
	return payload, nil
}

func hasExtension(cert *x509.Certificate, oid asn1.ObjectIdentifier) bool {
	for _, extension := range cert.Extensions {
		if extension.Id.Equal(oid) {
			return true
		}
	}
	return false
}

func decodeSegment(segment string, into any) error {
	raw, err := base64.RawURLEncoding.DecodeString(segment)
	if err != nil {
		return err
	}
	return json.Unmarshal(raw, into)
}
