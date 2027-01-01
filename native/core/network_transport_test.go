package core

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/quic-go/quic-go/http3"
)

func TestDNSRaceUsesFirstValidAnswer(t *testing.T) {
	probed := make(chan struct{})
	cancelled := make(chan struct{})
	slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(probed)
		<-r.Context().Done()
		close(cancelled)
	}))
	defer slow.Close()
	bad := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"Status":0,"Answer":[{"type":1,"TTL":60,"data":"127.0.0.1"}]}`)
	}))
	defer bad.Close()
	good := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		<-probed
		fmt.Fprint(w, `{"Status":0,"Answer":[{"type":1,"TTL":60,"data":"1.1.1.1"}]}`)
	}))
	defer good.Close()

	resolver := newDNSResolver(&http.Transport{})
	resolver.endpoints = []string{slow.URL, bad.URL, good.URL}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	entry, err := resolver.lookupEntry(ctx, "example.com", "")
	if err != nil || len(entry.addresses) != 1 || entry.addresses[0] != "1.1.1.1" {
		t.Fatalf("lookup = %v, %v", entry, err)
	}
	select {
	case <-cancelled:
	case <-ctx.Done():
		t.Fatal("losing DNS request was not cancelled")
	}
	resolver.reset()
	if len(resolver.snapshot()) != 0 {
		t.Fatal("network switch kept old DNS entries")
	}
}

type networkTestRoundTrip func(*http.Request) (*http.Response, error)

func (fn networkTestRoundTrip) RoundTrip(req *http.Request) (*http.Response, error) { return fn(req) }

func TestHTTP3SkipsProxyAndNonIdempotentRequests(t *testing.T) {
	var calls atomic.Int32
	base := &http.Transport{Proxy: http.ProxyURL(&url.URL{Scheme: "http", Host: "proxy.invalid:3128"})}
	resolver := newDNSResolver(base)
	cdn := newCDNTransport(base, resolver)
	network := newHTTP3Fallback(networkTestRoundTrip(func(r *http.Request) (*http.Response, error) {
		calls.Add(1)
		return &http.Response{StatusCode: 200, Body: http.NoBody}, nil
	}), cdn)
	for _, method := range []string{http.MethodGet, http.MethodPost} {
		req, err := http.NewRequest(method, "https://example.com", nil)
		if err != nil {
			t.Fatal(err)
		}
		resp, err := network.RoundTrip(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
	}
	if calls.Load() != 2 || len(network.failed) != 0 {
		t.Fatal("proxy route unexpectedly tried QUIC")
	}
}

func TestHTTP3DialRetainsOriginSNI(t *testing.T) {
	certSource := httptest.NewTLSServer(http.NotFoundHandler())
	defer certSource.Close()
	certificate := certSource.TLS.Certificates[0]
	host := ""
	for _, name := range certSource.Certificate().DNSNames {
		if isPublicDNSName(name) && !strings.HasPrefix(name, "*.") {
			host = name
			break
		}
	}
	if host == "" {
		t.Fatal("test certificate has no origin name")
	}
	trust := x509.NewCertPool()
	trust.AddCert(certSource.Certificate())
	socket, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer socket.Close()
	sendBody := make(chan struct{})
	server := &http3.Server{
		TLSConfig: &tls.Config{Certificates: []tls.Certificate{certificate}},
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.(http.Flusher).Flush()
			select {
			case <-sendBody:
			case <-r.Context().Done():
				return
			}
			_, _ = io.WriteString(w, r.TLS.ServerName)
		}),
	}
	go func() { _ = server.Serve(socket) }()
	defer server.Close()

	base := &http.Transport{}
	resolver := newDNSResolver(base)
	resolver.cache[dnsGroup(context.Background(), host)+"|"+host+"|"] = dnsCacheEntry{
		addresses: []string{"127.0.0.1"}, expires: time.Now().Add(time.Minute),
	}
	network := newHTTP3Fallback(networkTestRoundTrip(func(r *http.Request) (*http.Response, error) {
		return nil, fmt.Errorf("unexpected TCP fallback: %s", r.URL)
	}), newCDNTransport(base, resolver))
	group := dnsGroup(context.Background(), host)
	old := network.newQUIC()
	old.transport.TLSClientConfig = &tls.Config{RootCAs: trust}
	key := net.JoinHostPort(host, fmt.Sprint(socket.LocalAddr().(*net.UDPAddr).Port)) + "|" + group
	network.pools[key] = old
	network.advertised[key] = time.Now().Add(time.Minute)
	defer old.transport.Close()
	_, port, err := net.SplitHostPort(socket.LocalAddr().String())
	if err != nil {
		t.Fatal(err)
	}
	req, err := http.NewRequest(http.MethodGet, "https://"+net.JoinHostPort(host, port), nil)
	if err != nil {
		t.Fatal(err)
	}
	resp, err := network.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	network.CloseIdleConnections()
	network.networkChanged()
	close(sendBody)
	if len(network.pools) != 0 || len(network.advertised) != 0 || len(resolver.snapshot()) != 0 {
		t.Fatal("network change kept the previous pool or resolver cache")
	}
	body, err := io.ReadAll(resp.Body)
	if err != nil || string(body) != host || resp.ProtoMajor != 3 {
		t.Fatalf("protocol = %s, SNI = %q, error = %v", resp.Proto, body, err)
	}
}

func TestHTTP3MediaProtocolRecovery(t *testing.T) {
	const host = "stream.example.test"
	socket, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer socket.Close()
	origin := net.JoinHostPort(host, fmt.Sprint(socket.LocalAddr().(*net.UDPAddr).Port))
	var tcp, quic atomic.Int32
	stopped := make(chan struct{})
	serve := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != origin || r.TLS.ServerName != host || r.Header.Get("Range") != "bytes=8-" {
			t.Error("lost origin, SNI or Range")
		}
		if r.ProtoMajor == 3 {
			quic.Add(1)
			if r.URL.Path == "/stall" {
				w.WriteHeader(http.StatusEarlyHints)
				<-r.Context().Done()
				close(stopped)
				return
			}
		} else {
			tcp.Add(1)
			if r.URL.Path == "/recover" {
				w.WriteHeader(http.StatusBadGateway)
				return
			}
		}
		w.WriteHeader(http.StatusPartialContent)
		if r.Method != http.MethodHead {
			_, _ = io.WriteString(w, r.URL.Path)
		}
	})
	server, roots := newTLSServerForHost(t, host, serve)
	h3 := &http3.Server{TLSConfig: &tls.Config{Certificates: server.TLS.Certificates}, Handler: serve}
	go func() { _ = h3.Serve(socket) }()
	defer h3.Close()
	base := newCoreTransport(nil, false)
	base.TLSClientConfig.RootCAs = roots
	base.DialContext = func(ctx context.Context, network, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
	}
	resolver := newDNSResolver(base)
	resolver.endpoints = []string{}
	seedResolverCache(resolver, host, "", "127.0.0.1")
	cdn := newCDNTransport(base, resolver)
	transport := newHTTP3Fallback(cdn, cdn)
	defer transport.networkChanged()
	key := origin + "|" + dnsGroup(t.Context(), host)
	pool := transport.newQUIC()
	pool.transport.TLSClientConfig = &tls.Config{RootCAs: roots}
	transport.pools[key] = pool
	transport.advertised[key] = time.Now().Add(time.Minute)
	d := &Downloader{client: &http.Client{Transport: transport}}
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	fetch := func(method, path string, wantHTTP3 bool) {
		t.Helper()
		req, err := http.NewRequestWithContext(ctx, method, "https://"+origin+path, nil)
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Range", "bytes=8-")
		start := time.Now()
		res, err := d.doMediaRequest(req)
		if err != nil {
			t.Fatal(err)
		}
		body, err := io.ReadAll(res.Body)
		res.Body.Close()
		t.Logf("%s %s: %s %s, total TCP=%d HTTP/3=%d", method, path, res.Proto, time.Since(start), tcp.Load(), quic.Load())
		if err != nil || res.StatusCode != 206 || (res.ProtoMajor == 3) != wantHTTP3 || method == "GET" && string(body) != path {
			t.Fatalf("status=%d body=%q err=%v", res.StatusCode, body, err)
		}
	}
	fetch("GET", "/stall", false)
	select {
	case <-stopped:
	case <-ctx.Done():
		t.Fatal("stalled HTTP/3 stream not canceled")
	}
	for i, method := range []string{"GET", "HEAD", "GET", "GET", "GET"} {
		fetch(method, fmt.Sprintf("/%d.ts", i), false)
	}
	if tcp.Load() != 6 || quic.Load() != 1 {
		t.Fatal("extra requests during TCP preference")
	}
	fetch("GET", "/recover", true)
	fetch("GET", "/next.ts", true)
	if tcp.Load() != 7 || quic.Load() != 3 {
		t.Fatal("HTTP/3 did not regain priority after recovery")
	}
	d.resetNetwork()
	fetch("GET", "/after-reset.ts", false)
	if tcp.Load() != 8 || quic.Load() != 3 {
		t.Fatal("network switch retained the previous protocol route")
	}
}

func TestCoverRaceKeepsWinnerBodyAndCancelsLoser(t *testing.T) {
	started := make(chan struct{})
	cancelled := make(chan struct{})
	slow := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-r.Context().Done()
		close(cancelled)
	}))
	defer slow.Close()
	fast := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		<-started
		_, _ = io.WriteString(w, "cover")
	}))
	defer fast.Close()
	base := fast.Client().Transport.(*http.Transport).Clone()
	base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
		if address == "example.com:443" {
			return nil, &net.DNSError{Name: "example.com", Err: "not found"}
		}
		target := fast.Listener.Addr()
		if strings.HasPrefix(address, "1.1.1.1:") {
			target = slow.Listener.Addr()
		}
		return (&net.Dialer{}).DialContext(ctx, network, target.String())
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	ctx = context.WithValue(ctx, nativeCoverNetworkKey{}, true)
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://example.com/cover.jpg", nil)
	if err != nil {
		t.Fatal(err)
	}
	cdn := newCDNTransport(base, newDNSResolver(base))
	defer cdn.CloseIdleConnections()
	cdn.resolver.endpoints = []string{}
	seedResolverCache(cdn.resolver, "example.com", dnsAlternateSubnet, "1.1.1.1", "8.8.8.8")
	response, err := cdn.RoundTrip(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	address := cdn.preferred[cdn.routeKey(request)].address
	if err != nil || address != "8.8.8.8" || string(body) != "cover" || response.Request != request {
		t.Fatalf("address = %s, body = %q, error = %v", address, body, err)
	}
	select {
	case <-cancelled:
	case <-ctx.Done():
		t.Fatal("losing cover request was not cancelled")
	}
}

func TestHTTP3LearnsSameOriginAdvertisementFromTCP(t *testing.T) {
	base := &http.Transport{}
	network := newHTTP3Fallback(networkTestRoundTrip(func(r *http.Request) (*http.Response, error) {
		return &http.Response{
			StatusCode: http.StatusOK, Body: http.NoBody,
			Header: http.Header{"Alt-Svc": {`h3=":8443"; ma=600, h3=":443"; ma=60`}},
		}, nil
	}), newCDNTransport(base, newDNSResolver(base)))
	req, err := http.NewRequest(http.MethodGet, "https://example.com", nil)
	if err != nil {
		t.Fatal(err)
	}
	resp, err := network.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	key := "example.com|mixed"
	if len(network.pools) != 0 || !time.Now().Before(network.advertised[key]) {
		t.Fatal("first request must use TCP and learn the origin advertisement")
	}
	network.learnAltSvc(req, &http.Response{Header: http.Header{"Alt-Svc": {"clear"}}}, key, network.generation)
	if _, exists := network.advertised[key]; exists {
		t.Fatal("clear did not discard cached advertisement")
	}
}
