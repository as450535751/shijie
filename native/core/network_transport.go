package core

import (
	"context"
	"crypto/tls"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"time"
)

const (
	coreDialTimeout           = 10 * time.Second
	coreDialKeepAlive         = 15 * time.Second
	coreTLSHandshakeTimeout   = 10 * time.Second
	coreResponseHeaderTimeout = 20 * time.Second
	coreIdleConnTimeout       = 30 * time.Second
	coreHTTP2ReadIdleTimeout  = 15 * time.Second
	coreHTTP2PingTimeout      = 5 * time.Second
	coreHTTP2WriteByteTimeout = 10 * time.Second
)

func newCoreTransport(proxy func(*http.Request) (*url.URL, error), insecureTLS bool) *http.Transport {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	dialer := &net.Dialer{
		Timeout:   coreDialTimeout,
		KeepAlive: coreDialKeepAlive,
	}
	transport.DialContext = dialPublicSafeContext(dialer.DialContext)
	transport.TLSClientConfig = &tls.Config{
		MinVersion:         tls.VersionTLS12,
		InsecureSkipVerify: insecureTLS,
	}
	transport.TLSHandshakeTimeout = coreTLSHandshakeTimeout
	transport.ResponseHeaderTimeout = coreResponseHeaderTimeout
	transport.IdleConnTimeout = coreIdleConnTimeout
	transport.MaxIdleConns = 64
	transport.MaxIdleConnsPerHost = 16
	transport.ForceAttemptHTTP2 = true
	transport.HTTP2 = &http.HTTP2Config{
		SendPingTimeout:  coreHTTP2ReadIdleTimeout,
		PingTimeout:      coreHTTP2PingTimeout,
		WriteByteTimeout: coreHTTP2WriteByteTimeout,
	}
	transport.Proxy = wrapPublicSafeProxy(requestProxy(transport, proxy))
	return transport
}

type proxyDecisionKey struct{}

type proxyDecision struct {
	cdn        *cdnTransport
	generation uint64
	target     *url.URL
	source     string
	proxy      *url.URL
}

func decidedProxy(request *http.Request) *proxyDecision {
	decision, _ := request.Context().Value(proxyDecisionKey{}).(*proxyDecision)
	if decision == nil || decision.target != request.URL {
		return nil
	}
	source, _ := request.Context().Value(proxySourceKey{}).(string)
	if source != decision.source {
		return nil
	}
	return decision
}

func requestProxy(base *http.Transport, resolve func(*http.Request) (*url.URL, error)) func(*http.Request) (*url.URL, error) {
	if resolve == nil {
		return nil
	}
	return func(request *http.Request) (*url.URL, error) {
		decision := decidedProxy(request)
		if decision == nil || decision.cdn.base != base {
			return resolve(request)
		}
		if decision.generation != decision.cdn.resolver.generation.Load() {
			return nil, errNetworkChanged
		}
		return decision.proxy, nil
	}
}

func (cdn *cdnTransport) withProxyDecision(request *http.Request, generation uint64, proxy *url.URL, send networkRoundTrip) networkRoundTrip {
	source, _ := request.Context().Value(proxySourceKey{}).(string)
	decision := &proxyDecision{cdn: cdn, generation: generation, target: request.URL, source: source, proxy: proxy}
	return func(req *http.Request) (*http.Response, error) {
		if generation != cdn.resolver.generation.Load() {
			return nil, errNetworkChanged
		}
		scoped := req.WithContext(context.WithValue(req.Context(), proxyDecisionKey{}, decision))
		res, err := send(scoped)
		if res != nil && res.Request == scoped {
			res.Request = req
		}
		return res, err
	}
}

type networkRoundTrip func(*http.Request) (*http.Response, error)

func (engine *nativeEngine) resetNetwork() {
	if engine == nil || engine.downloader == nil {
		return
	}
	engine.downloader.resetNetwork()
	if engine.directory != "" {
		engine.dnsStateMu.Lock()
		_ = os.Remove(filepath.Join(engine.directory, "network-dns.json"))
		engine.dnsStateMu.Unlock()
	}
}

func (d *Downloader) resetNetwork() {
	if d == nil {
		return
	}
	if d.proxyRouter != nil {
		d.proxyRouter.resetCache()
	}
	if d.client != nil {
		if network, ok := d.client.Transport.(*http3FallbackTransport); ok {
			network.networkChanged()
		} else {
			d.client.CloseIdleConnections()
		}
	}
	d.directMu.Lock()
	direct := d.direct
	d.directMu.Unlock()
	if direct != nil {
		direct.CloseIdleConnections()
	}
	castClient.CloseIdleConnections()
}

func closeIdlePool(transport http.RoundTripper) {
	if transport == nil {
		transport = http.DefaultTransport
	}
	switch t := transport.(type) {
	case interface{ closeIdlePool() }:
		t.closeIdlePool()
	case interface{ CloseIdleConnections() }:
		t.CloseIdleConnections()
	}
}
