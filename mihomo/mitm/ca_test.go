package main

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"math/big"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

// writeLegacyCAPair recreates the pre-explicit-SKI/AKI on-disk shape. The Go
// version used here auto-fills CA SKI, as older versions also did. Upgrading
// must not rotate this CA: its fingerprint may already be user-trusted.
func writeLegacyCAPair(t *testing.T, dir string) ([]byte, []byte) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(42),
		Subject:      pkix.Name{CommonName: "Aquascope MITM CA"},
		NotBefore:    now.Add(-time.Hour), NotAfter: now.AddDate(1, 0, 0),
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageDigitalSignature | x509.KeyUsageCRLSign,
		BasicConstraintsValid: true, IsCA: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})
	if err := os.WriteFile(filepath.Join(dir, "ca.crt"), certPEM, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "ca.key"), keyPEM, 0o600); err != nil {
		t.Fatal(err)
	}
	return certPEM, keyPEM
}

func TestLegacyCAKeepsIdentityAndSignsWithKeyIdentifiers(t *testing.T) {
	dir := t.TempDir()
	certPEM, keyPEM := writeLegacyCAPair(t, dir)
	before, err := x509.ParseCertificate(mustCertificateDER(t, certPEM))
	if err != nil {
		t.Fatal(err)
	}
	if len(before.AuthorityKeyId) != 0 {
		t.Fatal("fixture must be a legacy CA without an explicit AKI")
	}
	ca, err := loadOrCreateCA(dir)
	if err != nil {
		t.Fatalf("load legacy CA: %v", err)
	}
	if !bytes.Equal(ca.cert.Raw, before.Raw) {
		t.Fatal("loading a legacy CA must not change its DER or fingerprint")
	}
	if len(ca.cert.SubjectKeyId) != 20 || !bytes.Equal(ca.cert.SubjectKeyId, ca.cert.AuthorityKeyId) {
		t.Fatalf("in-memory CA identifiers were not derived: SKI=%x AKI=%x", ca.cert.SubjectKeyId, ca.cert.AuthorityKeyId)
	}
	leaf, err := ca.leafFor("legacy.example")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(leaf.Leaf.AuthorityKeyId, ca.cert.SubjectKeyId) || len(leaf.Leaf.SubjectKeyId) != 20 {
		t.Fatalf("leaf lacks the CA/leaf key identifiers: AKI=%x SKI=%x", leaf.Leaf.AuthorityKeyId, leaf.Leaf.SubjectKeyId)
	}
	if err := leaf.Leaf.CheckSignatureFrom(ca.cert); err != nil {
		t.Fatalf("leaf does not chain to the preserved CA: %v", err)
	}
	for name, want := range map[string][]byte{"ca.crt": certPEM, "ca.key": keyPEM} {
		got, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil || !bytes.Equal(got, want) {
			t.Fatalf("%s changed while loading a valid legacy CA", name)
		}
	}
}

func TestInvalidCAPairIsReportedAndNeverSilentlyRotated(t *testing.T) {
	dir := t.TempDir()
	certPEM, keyPEM := writeLegacyCAPair(t, dir)
	otherKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	otherDER, err := x509.MarshalECPrivateKey(otherKey)
	if err != nil {
		t.Fatal(err)
	}
	mismatched := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: otherDER})
	if err := os.WriteFile(filepath.Join(dir, "ca.key"), mismatched, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := loadOrCreateCA(dir); err == nil {
		t.Fatal("a mismatched CA/key pair must fail instead of issuing untrusted leaves")
	}
	gotCert, _ := os.ReadFile(filepath.Join(dir, "ca.crt"))
	gotKey, _ := os.ReadFile(filepath.Join(dir, "ca.key"))
	if !bytes.Equal(gotCert, certPEM) || !bytes.Equal(gotKey, mismatched) || bytes.Equal(gotKey, keyPEM) {
		t.Fatal("an invalid pair must be kept unchanged for explicit user reset")
	}
}

func TestLeafForNormalizesHostAndDeduplicatesConcurrentSign(t *testing.T) {
	ca, err := loadOrCreateCA(t.TempDir())
	if err != nil {
		t.Fatalf("create CA: %v", err)
	}
	variants := []string{"API.Example.COM.", "api.example.com", "Api.Example.Com", " api.example.com. "}
	const workers = 16
	certs := make([]*tls.Certificate, workers)
	errs := make([]error, workers)
	start := make(chan struct{})
	var wg sync.WaitGroup
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			<-start
			certs[idx], errs[idx] = ca.leafFor(variants[idx%len(variants)])
		}(i)
	}
	close(start)
	wg.Wait()

	var first *tls.Certificate
	for i := 0; i < workers; i++ {
		if errs[i] != nil {
			t.Fatalf("worker %d failed: %v", i, errs[i])
		}
		if certs[i] == nil || certs[i].Leaf == nil {
			t.Fatalf("worker %d returned nil cert", i)
		}
		if first == nil {
			first = certs[i]
		} else if certs[i] != first {
			t.Fatalf("concurrent leafFor signed duplicate certs for normalized host: serial %v != %v",
				certs[i].Leaf.SerialNumber, first.Leaf.SerialNumber)
		}
	}
	if len(first.Leaf.DNSNames) != 1 || first.Leaf.DNSNames[0] != "api.example.com" {
		t.Fatalf("normalized DNSNames = %v, want [api.example.com]", first.Leaf.DNSNames)
	}
}

func mustCertificateDER(t *testing.T, certPEM []byte) []byte {
	t.Helper()
	block, _ := pem.Decode(certPEM)
	if block == nil {
		t.Fatal("certificate PEM is missing")
	}
	return block.Bytes
}
