//go:build windows

package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"os"
	"strings"
	"time"
)

// Local origin and relay of verify-mitm-upstream-host.ps1: a TLS origin under
// a name only the relay can resolve, and an HTTP CONNECT relay that may pipe,
// refuse, or chain every tunnel back to the proxy the way a kernel does with
// its MITM outbound. Host-only, like main_windows.go.

func runLocalOrigin(listen, certOut, logPath string, host string) error {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	serial, _ := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 120))
	now := time.Now()
	template := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: host},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.AddDate(1, 0, 0),
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		IsCA:                  true,
		DNSNames:              []string{host},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		return err
	}
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		return err
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})
	if err := os.WriteFile(certOut, certPEM, 0o644); err != nil {
		return err
	}
	keyFile := strings.TrimSuffix(certOut, ".crt") + ".key"
	if err := os.WriteFile(keyFile, keyPEM, 0o600); err != nil {
		return err
	}
	logger, err := newLineLogger(logPath)
	if err != nil {
		return err
	}
	server := &http.Server{
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			logger.logf("%s %s proto=%s", r.Method, r.URL.RequestURI(), r.Proto)
			fmt.Fprintf(w, "UPSTREAM-ORIGIN-OK %s", r.URL.Path)
		}),
		ReadHeaderTimeout: 10 * time.Second,
	}
	ln, err := net.Listen("tcp", listen)
	if err != nil {
		return err
	}
	fmt.Println("READY", ln.Addr().String())
	return server.ServeTLS(ln, certOut, keyFile)
}

// relaySpec is what the relay may do with a CONNECT target.
type relaySpec struct {
	// targets maps a host name to the address the relay dials for it.
	targets map[string]string
	// redirect, when set, makes the relay chain every tunnel to that proxy
	// address with a CONNECT of its own instead of dialing the target.
	redirect string
	refuse   bool
	logger   *lineLogger
}

func runLocalRelay(listen, mapping, redirect, logPath string, refuse bool) error {
	spec := &relaySpec{targets: map[string]string{}, redirect: redirect, refuse: refuse}
	for _, entry := range strings.Split(mapping, ",") {
		parts := strings.SplitN(strings.TrimSpace(entry), "=", 2)
		if len(parts) == 2 && parts[0] != "" && parts[1] != "" {
			spec.targets[strings.ToLower(parts[0])] = parts[1]
		}
	}
	logger, err := newLineLogger(logPath)
	if err != nil {
		return err
	}
	spec.logger = logger
	ln, err := net.Listen("tcp", listen)
	if err != nil {
		return err
	}
	fmt.Println("READY", ln.Addr().String())
	for {
		conn, err := ln.Accept()
		if err != nil {
			return err
		}
		go spec.handle(conn)
	}
}

func (s *relaySpec) handle(conn net.Conn) {
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(60 * time.Second))
	reader := bufio.NewReader(conn)
	req, err := http.ReadRequest(reader)
	if err != nil {
		return
	}
	target := req.RequestURI
	host, _, err := net.SplitHostPort(target)
	if err != nil {
		return
	}
	dial, mapped := s.targets[strings.ToLower(host)]
	s.logger.logf("CONNECT %s -> %s", target, dial)
	if !mapped || s.refuse {
		s.logger.logf("REFUSED %s", target)
		_, _ = io.WriteString(conn, "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
		return
	}
	if s.redirect != "" {
		dial = s.redirect
	}
	upstream, err := net.DialTimeout("tcp", dial, 5*time.Second)
	if err != nil {
		_, _ = io.WriteString(conn, "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
		return
	}
	defer upstream.Close()
	if s.redirect != "" {
		// Chained to the proxy: ask it for the target before anything travels.
		upstreamReader := bufio.NewReader(upstream)
		fmt.Fprintf(upstream, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", target, target)
		answer, err := http.ReadResponse(upstreamReader, nil)
		if err != nil || answer.StatusCode != http.StatusOK {
			_, _ = io.WriteString(conn, "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
			return
		}
		if _, err := io.WriteString(conn, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
			return
		}
		go func() {
			_, _ = io.Copy(upstream, reader)
			_ = upstream.Close()
		}()
		_, _ = io.Copy(conn, upstreamReader)
		return
	}
	if _, err := io.WriteString(conn, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
		return
	}
	go func() {
		_, _ = io.Copy(upstream, reader)
		_ = upstream.Close()
	}()
	_, _ = io.Copy(conn, upstream)
}

// lineLogger appends one line per event to a file the script reads afterwards.
type lineLogger struct {
	file *os.File
}

func newLineLogger(path string) (*lineLogger, error) {
	if path == "" {
		return &lineLogger{}, nil
	}
	file, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return nil, err
	}
	return &lineLogger{file: file}, nil
}

func (l *lineLogger) logf(format string, args ...any) {
	if l.file == nil {
		return
	}
	_, _ = fmt.Fprintf(l.file, format+"\n", args...)
}
