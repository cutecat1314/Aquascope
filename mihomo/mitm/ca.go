// Package mitm implements the Aquascope HTTPS interception proxy.
//
// The proxy is a loopback HTTP proxy (CONNECT tunnel) that terminates TLS with
// a locally generated CA, captures HTTP/1.1 exchanges, and forwards them to the
// origin. It deliberately lives outside the fixed mihomo kernel: the kernel
// (v1.19.35) has no MITM hook, so interception is a separate, opt-in component
// that the kernel reaches through a `type: http` outbound proxy.
package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const maxLeafCacheEntries = 512

type inflightLeaf struct {
	done chan struct{}
	cert *tls.Certificate
	err  error
}

// certificateAuthority is a self-signed CA used to sign per-host leaf certs.
type certificateAuthority struct {
	cert    *x509.Certificate
	key     *ecdsa.PrivateKey
	pemCert []byte

	mu       sync.Mutex
	cache    map[string]*tls.Certificate
	order    []string
	inflight map[string]*inflightLeaf
}

// loadOrCreateCA reads ca.crt/ca.key from dir, generating them on first use.
// The key file is written with 0600; both files are intentionally small PEM.
func loadOrCreateCA(dir string) (*certificateAuthority, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("ca dir: %w", err)
	}
	certPath := filepath.Join(dir, "ca.crt")
	keyPath := filepath.Join(dir, "ca.key")
	certPEM, keyPEM, readErr := readPair(certPath, keyPath)
	if readErr == nil {
		ca, parseErr := parseCA(certPEM, keyPEM)
		if parseErr == nil {
			return ca, nil
		}
		// A pair that both exists and contains certificate material is not a
		// first-run condition. Replacing it silently would strand the CA the
		// user already installed and make every client refuse the new one.
		if len(certPEM) > 0 || len(keyPEM) > 0 {
			return nil, fmt.Errorf("ca pair is invalid (kept unchanged): %w", parseErr)
		}
	}
	ca, certPEM, keyPEM, err := generateCA()
	if err != nil {
		return nil, err
	}
	if err := os.WriteFile(certPath, certPEM, 0o644); err != nil {
		return nil, fmt.Errorf("write ca.crt: %w", err)
	}
	if err := os.WriteFile(keyPath, keyPEM, 0o600); err != nil {
		return nil, fmt.Errorf("write ca.key: %w", err)
	}
	return ca, nil
}

func readPair(certPath, keyPath string) ([]byte, []byte, error) {
	certPEM, err := os.ReadFile(certPath)
	if err != nil {
		return nil, nil, err
	}
	keyPEM, err := os.ReadFile(keyPath)
	if err != nil {
		return nil, nil, err
	}
	return certPEM, keyPEM, nil
}

func parseCA(certPEM, keyPEM []byte) (*certificateAuthority, error) {
	certBlock, _ := pem.Decode(certPEM)
	keyBlock, _ := pem.Decode(keyPEM)
	if certBlock == nil || keyBlock == nil {
		return nil, errors.New("ca: pem decode failed")
	}
	cert, err := x509.ParseCertificate(certBlock.Bytes)
	if err != nil {
		return nil, fmt.Errorf("ca cert: %w", err)
	}
	key, err := x509.ParseECPrivateKey(keyBlock.Bytes)
	if err != nil {
		return nil, fmt.Errorf("ca key: %w", err)
	}
	if !cert.BasicConstraintsValid || !cert.IsCA || cert.KeyUsage&x509.KeyUsageCertSign == 0 {
		return nil, errors.New("ca cert: not a certificate-signing CA")
	}
	publicKey, ok := cert.PublicKey.(*ecdsa.PublicKey)
	if !ok || !publicKey.Equal(&key.PublicKey) {
		return nil, errors.New("ca cert/key pair: public and private keys do not match")
	}
	if err := cert.CheckSignatureFrom(cert); err != nil {
		return nil, fmt.Errorf("ca cert/key pair: %w", err)
	}
	now := time.Now()
	if now.Before(cert.NotBefore) || now.After(cert.NotAfter) {
		return nil, fmt.Errorf("ca cert: outside its validity period (%s to %s)", cert.NotBefore, cert.NotAfter)
	}
	// CAs written before the SKI/AKI fix remain trusted on the device. Keep
	// their DER (and therefore their fingerprint) unchanged, but derive the
	// identifiers used by newly signed leaves instead of rotating the CA.
	cert.SubjectKeyId = subjectKeyID(&key.PublicKey)
	cert.AuthorityKeyId = append([]byte(nil), cert.SubjectKeyId...)
	return &certificateAuthority{
		cert:     cert,
		key:      key,
		pemCert:  certPEM,
		cache:    map[string]*tls.Certificate{},
		inflight: map[string]*inflightLeaf{},
	}, nil
}

func subjectKeyID(pub *ecdsa.PublicKey) []byte {
	der, err := x509.MarshalPKIXPublicKey(pub)
	if err != nil {
		return nil
	}
	sum := sha256.Sum256(der)
	return sum[:20]
}

func generateCA() (*certificateAuthority, []byte, []byte, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, nil, nil, err
	}
	serial, err := randomSerial()
	if err != nil {
		return nil, nil, nil, err
	}
	ski := subjectKeyID(&key.PublicKey)
	now := time.Now()
	tmpl := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: "Aquascope MITM CA", Organization: []string{"Aquascope"}, OrganizationalUnit: []string{"Local debugging"}},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.AddDate(10, 0, 0),
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageDigitalSignature | x509.KeyUsageCRLSign,
		BasicConstraintsValid: true,
		IsCA:                  true,
		MaxPathLenZero:        true,
		SubjectKeyId:          ski,
		AuthorityKeyId:        ski,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		return nil, nil, nil, err
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		return nil, nil, nil, err
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		return nil, nil, nil, err
	}
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})
	return &certificateAuthority{
		cert:     cert,
		key:      key,
		pemCert:  certPEM,
		cache:    map[string]*tls.Certificate{},
		inflight: map[string]*inflightLeaf{},
	}, certPEM, keyPEM, nil
}

func randomSerial() (*big.Int, error) {
	limit := new(big.Int).Lsh(big.NewInt(1), 128)
	return rand.Int(rand.Reader, limit)
}

func normalizeLeafHost(host string) string {
	return strings.TrimSuffix(strings.ToLower(strings.TrimSpace(host)), ".")
}

// leafFor returns a cached TLS certificate for host, signed by the CA.
// The returned chain includes the CA certificate so strict clients can verify
// it, and the cache is bounded to maxLeafCacheEntries with expiry checks.
// Signing runs outside ca.mu with per-host in-flight deduplication so cache
// hits and parallel handshakes for distinct hosts never block on ECDSA keygen.
func (ca *certificateAuthority) leafFor(host string) (*tls.Certificate, error) {
	keyHost := normalizeLeafHost(host)
	ca.mu.Lock()
	if cert, ok := ca.cache[keyHost]; ok {
		if cert.Leaf != nil && time.Now().Add(time.Hour).Before(cert.Leaf.NotAfter) {
			ca.mu.Unlock()
			return cert, nil
		}
		delete(ca.cache, keyHost)
	}
	if ca.inflight == nil {
		ca.inflight = map[string]*inflightLeaf{}
	}
	if call, ok := ca.inflight[keyHost]; ok {
		ca.mu.Unlock()
		<-call.done
		return call.cert, call.err
	}
	call := &inflightLeaf{done: make(chan struct{})}
	ca.inflight[keyHost] = call
	ca.mu.Unlock()

	cert, err := ca.signLeaf(keyHost)

	ca.mu.Lock()
	delete(ca.inflight, keyHost)
	if err == nil {
		if len(ca.cache) >= maxLeafCacheEntries {
			for len(ca.order) > 0 && len(ca.cache) >= maxLeafCacheEntries {
				oldest := ca.order[0]
				ca.order = ca.order[1:]
				delete(ca.cache, oldest)
			}
		}
		if _, exists := ca.cache[keyHost]; !exists {
			ca.order = append(ca.order, keyHost)
		}
		ca.cache[keyHost] = cert
	}
	call.cert = cert
	call.err = err
	close(call.done)
	ca.mu.Unlock()
	return cert, err
}

func (ca *certificateAuthority) signLeaf(host string) (*tls.Certificate, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	serial, err := randomSerial()
	if err != nil {
		return nil, err
	}
	now := time.Now()
	tmpl := &x509.Certificate{
		SerialNumber:   serial,
		Subject:        pkix.Name{CommonName: host},
		NotBefore:      now.Add(-time.Hour),
		NotAfter:       now.AddDate(1, 0, 0),
		KeyUsage:       x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:    []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		SubjectKeyId:   subjectKeyID(&key.PublicKey),
		AuthorityKeyId: ca.cert.SubjectKeyId,
	}
	if ip := net.ParseIP(host); ip != nil {
		tmpl.IPAddresses = []net.IP{ip}
	} else {
		tmpl.DNSNames = []string{host}
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, ca.cert, &key.PublicKey, ca.key)
	if err != nil {
		return nil, err
	}
	leaf, _ := x509.ParseCertificate(der)
	return &tls.Certificate{
		Certificate: [][]byte{der, ca.cert.Raw},
		PrivateKey:  key,
		Leaf:        leaf,
	}, nil
}

// certPool returns a pool containing only this CA (used by tests/clients that
// want to trust the proxy).
func (ca *certificateAuthority) certPool() *x509.CertPool {
	pool := x509.NewCertPool()
	pool.AppendCertsFromPEM(ca.pemCert)
	return pool
}
