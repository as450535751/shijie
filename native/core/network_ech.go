package core

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"io"
	"net"
	"net/http"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	echClientLabel      = "ECH"
	echPreferredTTL     = 30 * time.Minute
	echRetryConfigTTL   = 10 * time.Minute
	echRejectedTTL      = 10 * time.Minute
	echFallbackCooldown = 30 * time.Second
	echIdleConnTimeout  = 60 * time.Second
)

var errECHUnavailable = errors.New("当前主机未提供可用的 ECH 配置")

type echHostClient struct {
	config    []byte
	transport *http.Transport
}

type echTransport struct {
	resolver    *dnsResolver
	insecure    bool
	rootCAs     *x509.CertPool
	dialContext func(context.Context, string, string) (net.Conn, error)
	mu          sync.Mutex
	hosts       map[string]*echHostClient
	preferred   map[string]time.Time
	rejected    map[string]time.Time
	fallback    map[string]time.Time
	doRoundTrip func(*http.Request, string, []byte) (*http.Response, error)
}

func newECHTransport(resolver *dnsResolver, insecure bool) *echTransport {
	ech := &echTransport{
		resolver: resolver, insecure: insecure,
		hosts: map[string]*echHostClient{}, preferred: map[string]time.Time{},
		rejected: map[string]time.Time{}, fallback: map[string]time.Time{},
	}
	ech.doRoundTrip = ech.roundTrip
	return ech
}

func normalizeECHHost(host string) string {
	return strings.TrimSuffix(strings.ToLower(strings.TrimSpace(host)), ".")
}

func stampECHHost(states map[string]time.Time, host string, ttl time.Duration) {
	host = normalizeECHHost(host)
	if len(states) >= 256 {
		now := time.Now()
		for key, expires := range states {
			if !now.Before(expires) {
				delete(states, key)
			}
		}
		if len(states) >= 256 {
			clear(states)
		}
	}
	states[host] = time.Now().Add(ttl)
}

func (ech *echTransport) isPreferred(host string) bool {
	if ech == nil {
		return false
	}
	host = normalizeECHHost(host)
	ech.mu.Lock()
	defer ech.mu.Unlock()
	expires, found := ech.preferred[host]
	if !found || !time.Now().Before(expires) {
		return false
	}
	return true
}

func (ech *echTransport) markPreferred(host string) {
	if ech == nil {
		return
	}
	ech.mu.Lock()
	stampECHHost(ech.preferred, host, echPreferredTTL)
	delete(ech.rejected, normalizeECHHost(host))
	ech.mu.Unlock()
}

func (ech *echTransport) clearPreferred(host string) {
	if ech == nil {
		return
	}
	ech.mu.Lock()
	delete(ech.preferred, normalizeECHHost(host))
	ech.mu.Unlock()
}

func (ech *echTransport) markRejected(host string) {
	if ech == nil {
		return
	}
	ech.mu.Lock()
	stampECHHost(ech.rejected, host, echRejectedTTL)
	ech.mu.Unlock()
}

func (ech *echTransport) isRejected(host string) bool {
	if ech == nil {
		return false
	}
	ech.mu.Lock()
	defer ech.mu.Unlock()
	expires, found := ech.rejected[normalizeECHHost(host)]
	return found && time.Now().Before(expires)
}

func (ech *echTransport) allowFallback(host string) bool {
	if ech == nil {
		return false
	}
	ech.mu.Lock()
	defer ech.mu.Unlock()
	expires, found := ech.fallback[normalizeECHHost(host)]
	return !found || !time.Now().Before(expires)
}

func (ech *echTransport) markFallback(host string) {
	if ech == nil {
		return
	}
	ech.mu.Lock()
	stampECHHost(ech.fallback, host, echFallbackCooldown)
	ech.mu.Unlock()
}

func (ech *echTransport) updateForNetwork(generation uint64, change func()) {
	ech.resolver.mu.Lock()
	defer ech.resolver.mu.Unlock()
	if generation == ech.resolver.generation.Load() {
		change()
	}
}

func (ech *echTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	if ech == nil || ech.resolver == nil || request == nil || request.URL == nil || request.URL.Scheme != "https" || !canRetryWithoutBody(request) {
		return nil, errECHUnavailable
	}
	generation := ech.resolver.generation.Load()
	host := normalizeECHHost(request.URL.Hostname())
	if !isPublicDNSName(host) || ech.isRejected(host) {
		return nil, errECHUnavailable
	}
	config, err := ech.config(request.Context(), host)
	if cause := request.Context().Err(); cause != nil {
		return nil, cause
	}
	if generation != ech.resolver.generation.Load() {
		return nil, errNetworkChanged
	}
	if err != nil || len(config) == 0 {
		return nil, errECHUnavailable
	}
	response, err := ech.doRoundTrip(request, host, config)
	var rejection *tls.ECHRejectionError
	if err == nil || !errors.As(err, &rejection) {
		return response, err
	}
	if !validECHConfigList(rejection.RetryConfigList) {
		ech.updateForNetwork(generation, func() { ech.markRejected(host) })
		return response, err
	}
	refreshed := append([]byte(nil), rejection.RetryConfigList...)
	if bytes.Equal(refreshed, config) {
		return response, err
	}
	if !ech.resolver.storeECHForNetwork(request.Context(), host, refreshed, echRetryConfigTTL, generation) {
		return nil, errNetworkChanged
	}
	return ech.doRoundTrip(request, host, refreshed)
}

func (ech *echTransport) config(ctx context.Context, host string) ([]byte, error) {
	if ech.resolver == nil {
		return nil, errECHUnavailable
	}
	config, err := ech.resolver.lookupECH(ctx, host)
	if err != nil {
		return nil, err
	}
	if len(config) == 0 {
		return nil, errECHUnavailable
	}
	return config, nil
}

func (ech *echTransport) roundTrip(request *http.Request, host string, config []byte) (*http.Response, error) {
	transport := ech.transportFor(host, config)
	return transport.RoundTrip(request)
}

func (ech *echTransport) transportFor(host string, config []byte) *http.Transport {
	ech.mu.Lock()
	defer ech.mu.Unlock()
	if existing := ech.hosts[host]; existing != nil && bytes.Equal(existing.config, config) {
		return existing.transport
	}
	if existing := ech.hosts[host]; existing != nil {
		existing.transport.CloseIdleConnections()
		delete(ech.hosts, host)
	}
	if len(ech.hosts) >= 32 {
		for key, old := range ech.hosts {
			old.transport.CloseIdleConnections()
			delete(ech.hosts, key)
			break
		}
	}
	tlsConfig := &tls.Config{
		MinVersion:                     tls.VersionTLS13,
		ServerName:                     host,
		EncryptedClientHelloConfigList: append([]byte(nil), config...),
		InsecureSkipVerify:             ech.insecure,
		RootCAs:                        ech.rootCAs,
	}
	transport := &http.Transport{
		DialContext:            ech.dial,
		TLSClientConfig:        tlsConfig,
		ForceAttemptHTTP2:      true,
		TLSHandshakeTimeout:    coreTLSHandshakeTimeout,
		ResponseHeaderTimeout:  coreResponseHeaderTimeout,
		IdleConnTimeout:        echIdleConnTimeout,
		MaxIdleConns:           16,
		MaxIdleConnsPerHost:    8,
		MaxResponseHeaderBytes: 1 << 20,
		HTTP2: &http.HTTP2Config{
			SendPingTimeout:               coreHTTP2ReadIdleTimeout,
			PingTimeout:                   coreHTTP2PingTimeout,
			WriteByteTimeout:              coreHTTP2WriteByteTimeout,
			MaxReceiveBufferPerConnection: 3 << 20,
		},
	}
	ech.hosts[host] = &echHostClient{config: append([]byte(nil), config...), transport: transport}
	return transport
}

func (ech *echTransport) dial(ctx context.Context, network, address string) (net.Conn, error) {
	if ech.dialContext != nil {
		return ech.dialContext(ctx, network, address)
	}
	return dialPublicSafeContext(ech.dialResolved)(ctx, network, address)
}

func (ech *echTransport) dialResolved(ctx context.Context, network, address string) (net.Conn, error) {
	dialer := &net.Dialer{Timeout: coreDialTimeout, KeepAlive: coreDialKeepAlive}
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	if net.ParseIP(host) != nil || !isPublicDNSName(host) || ech.resolver == nil {
		return dialer.DialContext(ctx, network, address)
	}
	entry, lookupErr := ech.resolver.lookupEntry(ctx, host, "")
	if errors.Is(lookupErr, errNetworkChanged) {
		return nil, lookupErr
	}
	if lookupErr == nil {
		var lastErr error
		for index, ip := range entry.addresses {
			if index >= 4 {
				break
			}
			conn, dialErr := dialer.DialContext(ctx, network, net.JoinHostPort(ip, port))
			if dialErr == nil {
				return conn, nil
			}
			lastErr = dialErr
		}
		if lastErr != nil {
			return nil, lastErr
		}
	}
	return dialer.DialContext(ctx, network, address)
}

func (ech *echTransport) reset(host string) {
	if ech == nil {
		return
	}
	ech.mu.Lock()
	defer ech.mu.Unlock()
	for _, states := range []map[string]time.Time{ech.preferred, ech.rejected, ech.fallback} {
		if host == "" {
			clear(states)
		} else {
			delete(states, host)
		}
	}
	for name, client := range ech.hosts {
		if host == "" || name == host {
			client.transport.CloseIdleConnections()
			delete(ech.hosts, name)
		}
	}
}

func (ech *echTransport) CloseIdleConnections() {
	if ech == nil {
		return
	}
	ech.mu.Lock()
	clients := make([]*http.Transport, 0, len(ech.hosts))
	for _, host := range ech.hosts {
		clients = append(clients, host.transport)
	}
	ech.mu.Unlock()
	for _, client := range clients {
		client.CloseIdleConnections()
	}
}

func shouldRetryWithECH(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return false
	}
	var dnsErr *net.DNSError
	var certificateErr *tls.CertificateVerificationError
	var hostnameErr x509.HostnameError
	var unknownAuthorityErr x509.UnknownAuthorityError
	var invalidCertificateErr x509.CertificateInvalidError
	var recordErr tls.RecordHeaderError
	if errors.As(err, &dnsErr) || errors.As(err, &certificateErr) || errors.As(err, &hostnameErr) ||
		errors.As(err, &unknownAuthorityErr) || errors.As(err, &invalidCertificateErr) || errors.As(err, &recordErr) {
		return false
	}
	const winsockConnectionReset = syscall.Errno(10054)
	switch {
	case errors.Is(err, syscall.ECONNRESET), runtime.GOOS == "windows" && errors.Is(err, winsockConnectionReset):
		return true
	case errors.Is(err, io.EOF), errors.Is(err, io.ErrUnexpectedEOF), errors.Is(err, syscall.EPIPE),
		errors.Is(err, syscall.ECONNABORTED):
		return true
	}
	message := strings.ToLower(err.Error())
	for _, needle := range []string{
		"connection was forcibly closed", "connection reset", "connection aborted", "unexpected eof",
		"broken pipe", "http/3 request failed", "http3 racing",
		"both protocols failed",
	} {
		if strings.Contains(message, needle) {
			return true
		}
	}
	return false
}
