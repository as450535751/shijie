package core

import (
	"crypto/tls"
	"crypto/x509"
	"errors"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

type coverLenientState struct {
	once      sync.Once
	transport *http.Transport
}

func (d *Downloader) coverLenientTransport() *http.Transport {
	if d == nil {
		return nil
	}
	d.coverLenient.once.Do(func() {
		var proxy func(*http.Request) (*url.URL, error)
		if d.proxyRouter != nil {
			proxy = d.proxyRouter.proxy
		}
		transport := newCoreTransport(proxy, false)
		transport.TLSClientConfig = coverLenientTLSConfig()
		d.coverLenient.transport = transport
	})
	return d.coverLenient.transport
}

func (d *Downloader) coverLenientClient() *http.Client {
	transport := d.coverLenientTransport()
	if transport == nil {
		return nil
	}
	return &http.Client{Transport: transport, Timeout: 40 * time.Second}
}

func coverLenientTLSConfig() *tls.Config {
	return &tls.Config{
		MinVersion:         tls.VersionTLS12,
		InsecureSkipVerify: true,
		VerifyConnection: func(state tls.ConnectionState) error {
			if len(state.PeerCertificates) == 0 {
				return errors.New("对端未提供证书")
			}
			host := strings.TrimSuffix(strings.ToLower(state.ServerName), ".")
			if host == "" {
				return errors.New("缺少服务器名称")
			}
			if err := state.PeerCertificates[0].VerifyHostname(host); err != nil {
				return err
			}
			if coverChainTrusted(state, host) {
				return nil
			}
			if coverCertificateExpiredOnly(state, host) {
				return nil
			}
			return nil
		},
	}
}

func coverIntermediates(state tls.ConnectionState) *x509.CertPool {
	pool := x509.NewCertPool()
	for _, certificate := range state.PeerCertificates[1:] {
		pool.AddCert(certificate)
	}
	return pool
}

func coverChainTrusted(state tls.ConnectionState, host string) bool {
	roots, err := x509.SystemCertPool()
	if err != nil || roots == nil {
		return false
	}
	_, err = state.PeerCertificates[0].Verify(x509.VerifyOptions{
		DNSName: host, Roots: roots, Intermediates: coverIntermediates(state),
	})
	return err == nil
}

func coverCertificateExpiredOnly(state tls.ConnectionState, host string) bool {
	roots, err := x509.SystemCertPool()
	if err != nil || roots == nil {
		return false
	}
	leaf := state.PeerCertificates[0]
	moment := time.Now()
	if moment.Before(leaf.NotBefore) || moment.After(leaf.NotAfter) {
		moment = leaf.NotBefore.Add(time.Hour)
		if moment.After(leaf.NotAfter) {
			return false
		}
	}
	_, err = leaf.Verify(x509.VerifyOptions{
		DNSName: host, Roots: roots, Intermediates: coverIntermediates(state), CurrentTime: moment,
	})
	return err == nil
}

func isCoverCertificateFailure(err error) bool {
	if err == nil {
		return false
	}
	var verification *tls.CertificateVerificationError
	if errors.As(err, &verification) {
		return true
	}
	text := strings.ToLower(err.Error())
	return strings.Contains(text, "x509:") || strings.Contains(text, "tls: failed to verify certificate")
}
