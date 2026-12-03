package main

import (
	"bytes"
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	_ "embed"
	"encoding/asn1"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"time"

	"github.com/fxamacker/cbor/v2"
)

// appAttestRoot is Apple App Attestation Root CA, fetched from
// https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem
// (SHA-256 1C:B9:82:3B:A2:8B:A6:AD:2D:33:A0:06:94:1D:E2:AE:4F:51:3E:F1:D4:E8:31:B9:F7:E0:FA:7B:62:42:C9:32).
//
//go:embed AppleAppAttestationRootCA.pem
var appAttestRoot []byte

// oidAttestNonce is the credential certificate's extension that carries the
// attestation nonce.
var oidAttestNonce = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 8, 2}

var (
	aaguidProduction  = append([]byte("appattest"), make([]byte, 7)...)
	aaguidDevelopment = []byte("appattestdevelop")
)

// attestVerifier checks App Attest attestations the way Apple's
// "Validating apps that connect to your server" describes, so the free tier
// can be keyed by a key that only a genuine install of this App on a real
// device holds, instead of an id the client makes up.
type attestVerifier struct {
	roots *x509.CertPool
	// appID is "<team id>.<bundle id>".
	appID string
	// development accepts keys from the development App Attest environment
	// (builds installed from Xcode); TestFlight and the App Store use
	// production.
	development bool
	now         func() time.Time
}

func newAttestVerifier(appID string, development bool) (*attestVerifier, error) {
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(appAttestRoot) {
		return nil, errors.New("embedded App Attest root does not parse")
	}
	return &attestVerifier{roots: roots, appID: appID, development: development, now: time.Now}, nil
}

type attestationStatement struct {
	X5C     [][]byte `cbor:"x5c"`
	Receipt []byte   `cbor:"receipt"`
}

type attestationObject struct {
	Fmt      string               `cbor:"fmt"`
	AttStmt  attestationStatement `cbor:"attStmt"`
	AuthData []byte               `cbor:"authData"`
}

// verify checks that attestation attests keyID (base64, as DCAppAttestService
// returns it) for this App, over clientData (the challenge the App hashed).
func (v *attestVerifier) verify(keyID string, attestation, clientData []byte) error {
	key, err := base64.StdEncoding.DecodeString(keyID)
	if err != nil || len(key) != sha256.Size {
		return errors.New("key id is not a base64 SHA-256 hash")
	}
	var object attestationObject
	if err := cbor.Unmarshal(attestation, &object); err != nil {
		return fmt.Errorf("attestation is not CBOR: %w", err)
	}
	if object.Fmt != "apple-appattest" || len(object.AttStmt.X5C) < 2 {
		return errors.New("attestation is not an Apple App Attest statement")
	}
	// 1. The certificate chain ends in Apple's App Attest root.
	certs := make([]*x509.Certificate, len(object.AttStmt.X5C))
	for i, der := range object.AttStmt.X5C {
		if certs[i], err = x509.ParseCertificate(der); err != nil {
			return fmt.Errorf("x5c[%d]: %w", i, err)
		}
	}
	intermediates := x509.NewCertPool()
	for _, cert := range certs[1:] {
		intermediates.AddCert(cert)
	}
	credential := certs[0]
	if _, err := credential.Verify(x509.VerifyOptions{Roots: v.roots, Intermediates: intermediates,
		CurrentTime: v.now(), KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny}}); err != nil {
		return fmt.Errorf("certificate chain: %w", err)
	}
	// 2–4. The nonce in the credential certificate is
	// SHA-256(authData ‖ SHA-256(clientData)).
	clientHash := sha256.Sum256(clientData)
	nonce := sha256.Sum256(append(append([]byte{}, object.AuthData...), clientHash[:]...))
	certNonce, err := attestNonce(credential)
	if err != nil {
		return err
	}
	if !bytes.Equal(certNonce, nonce[:]) {
		return errors.New("attestation nonce does not match the challenge")
	}
	// 5. The key id is the SHA-256 of the credential's public key.
	public, ok := credential.PublicKey.(*ecdsa.PublicKey)
	if !ok {
		return errors.New("credential key is not ECDSA")
	}
	point, err := public.ECDH()
	if err != nil {
		return err
	}
	if digest := sha256.Sum256(uncompressed(point)); !bytes.Equal(digest[:], key) {
		return errors.New("attested key is not the key id")
	}
	// 6–9. authData: this App, a fresh key, the right environment, the key id.
	data := object.AuthData
	if len(data) < 55 {
		return errors.New("authenticator data is too short")
	}
	if appHash := sha256.Sum256([]byte(v.appID)); !bytes.Equal(data[:32], appHash[:]) {
		return errors.New("attestation is for another App")
	}
	if binary.BigEndian.Uint32(data[33:37]) != 0 {
		return errors.New("attestation counter is not zero")
	}
	switch aaguid := data[37:53]; {
	case bytes.Equal(aaguid, aaguidProduction):
	case bytes.Equal(aaguid, aaguidDevelopment) && v.development:
	default:
		return errors.New("attestation is from another App Attest environment")
	}
	length := int(binary.BigEndian.Uint16(data[53:55]))
	if len(data) < 55+length || !bytes.Equal(data[55:55+length], key) {
		return errors.New("credential id is not the key id")
	}
	return nil
}

func attestNonce(cert *x509.Certificate) ([]byte, error) {
	for _, extension := range cert.Extensions {
		if !extension.Id.Equal(oidAttestNonce) {
			continue
		}
		// SEQUENCE { [1] EXPLICIT OCTET STRING nonce }
		var value struct {
			Nonce []byte `asn1:"explicit,tag:1"`
		}
		if _, err := asn1.Unmarshal(extension.Value, &value); err != nil {
			return nil, fmt.Errorf("nonce extension: %w", err)
		}
		return value.Nonce, nil
	}
	return nil, errors.New("credential certificate has no nonce")
}

func uncompressed(key *ecdh.PublicKey) []byte { return key.Bytes() }

// challenges are stateless one-time values: an expiry, random bytes and an
// HMAC over both. Reusing one within its five minutes only re-attests the
// same key, which earns nothing.
type challenges struct {
	secret []byte
	now    func() time.Time
}

const challengeTTL = 5 * time.Minute

func (c challenges) issue() string {
	body := make([]byte, 8+16)
	binary.BigEndian.PutUint64(body, uint64(c.now().Add(challengeTTL).Unix()))
	_, _ = rand.Read(body[8:])
	return base64.RawURLEncoding.EncodeToString(append(body, c.sign(body)...))
}

func (c challenges) valid(challenge string) bool {
	raw, err := base64.RawURLEncoding.DecodeString(challenge)
	if err != nil || len(raw) != 8+16+16 {
		return false
	}
	body, signature := raw[:24], raw[24:]
	if !hmac.Equal(signature, c.sign(body)) {
		return false
	}
	return c.now().Unix() < int64(binary.BigEndian.Uint64(body[:8]))
}

func (c challenges) sign(body []byte) []byte {
	mac := hmac.New(sha256.New, c.secret)
	mac.Write(body)
	return mac.Sum(nil)[:16]
}
