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
	server := &http3.Server{
		TLSConfig: &tls.Config{Certificates: []tls.Certificate{certificate}},
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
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
	network.pools[group] = old
	network.advertised[net.JoinHostPort(host, fmt.Sprint(socket.LocalAddr().(*net.UDPAddr).Port))+"|"+group] = time.Now().Add(time.Minute)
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
	network.networkChanged()
	if len(network.pools) != 0 || len(resolver.snapshot()) != 0 {
		t.Fatal("network change kept the previous pool or resolver cache")
	}
	body, err := io.ReadAll(resp.Body)
	if err != nil || string(body) != host || resp.ProtoMajor != 3 {
		t.Fatalf("protocol = %s, SNI = %q, error = %v", resp.Proto, body, err)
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
		target := fast.Listener.Addr()
		if strings.HasPrefix(address, "1.1.1.1:") {
			target = slow.Listener.Addr()
		}
		return (&net.Dialer{}).DialContext(ctx, network, target.String())
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://example.com/cover.jpg", nil)
	if err != nil {
		t.Fatal(err)
	}
	cdn := newCDNTransport(base, newDNSResolver(base))
	defer cdn.CloseIdleConnections()
	response, address, err := cdn.raceCover(request, cdn.routeKey(request), []string{"1.1.1.1", "8.8.8.8"})
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	if err != nil || address != "8.8.8.8" || string(body) != "cover" {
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
