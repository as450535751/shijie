package core

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sync/atomic"
	"testing"
	"time"
)

func TestWindowsPACRedirectScope(t *testing.T) {
	const source = "https://rules.example.test/v1.pac?group=a%2Fb&group=c"
	script := &pacScript{source: source}
	redirect, err := script.startRedirect()
	if err != nil {
		t.Fatal(err)
	}
	defer script.server.Close()
	local, err := url.Parse(redirect)
	if err != nil || local.Hostname() != "127.0.0.1" || local.RawQuery != "" {
		t.Fatal("expected a loopback-only PAC redirect")
	}
	client := &http.Transport{DisableKeepAlives: true}
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	for _, tc := range []struct {
		method, host, path, location string
		status                       int
	}{
		{http.MethodGet, local.Host, local.Path, source, http.StatusTemporaryRedirect},
		{http.MethodPost, local.Host, local.Path, "", http.StatusNotFound},
		{http.MethodGet, "other.example.test", local.Path, "", http.StatusNotFound},
		{http.MethodGet, local.Host, "/", "", http.StatusNotFound},
		{http.MethodGet, local.Host, local.Path + "?extra=1", "", http.StatusNotFound},
	} {
		req, err := http.NewRequestWithContext(ctx, tc.method, "http://"+local.Host+tc.path, nil)
		if err != nil {
			t.Fatal(err)
		}
		req.Host = tc.host
		res, err := client.RoundTrip(req)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		if res.StatusCode != tc.status || res.Header.Get("Location") != tc.location {
			t.Fatalf("unexpected PAC redirect response: status=%d, want %d", res.StatusCode, tc.status)
		}
	}
}

func TestWindowsPACResetDuringDownload(t *testing.T) {
	if testing.Short() {
		t.Skip("requires WinHTTP AutoProxy")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	const target = "http://video.example.test/segment.ts?part=2"
	var hits [2]atomic.Int32
	var proxies [2]string
	for i := range proxies {
		proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.RequestURI != target {
				t.Error("proxy received an unexpected request")
			}
			hits[i].Add(1)
			w.WriteHeader(http.StatusNoContent)
		}))
		t.Cleanup(proxy.Close)
		proxies[i] = proxy.Listener.Addr().String()
	}
	entered, release := make(chan struct{}), make(chan struct{})
	var downloads atomic.Int32
	pac := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := downloads.Add(1)
		if n == 2 {
			close(entered)
			select {
			case <-release:
			case <-ctx.Done():
				return
			}
		}
		address := proxies[0]
		if n >= 3 {
			address = proxies[1]
		}
		w.Header().Set("Content-Type", "application/x-ns-proxy-autoconfig")
		fmt.Fprintf(w, `function FindProxyForURL(url, host) { return "PROXY %s"; }`, address)
	}))
	t.Cleanup(pac.Close)
	defer resetPlatformPACCache()
	router := &proxyRouter{systemOverride: true, system: nativeSystemProxy{PAC: true, PACURL: pac.URL + "/rules.pac"}}
	d := &Downloader{proxyRouter: router}
	base := newCoreTransport(router.proxy, false)
	dial := base.DialContext
	base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
		if address != proxies[0] && address != proxies[1] {
			return nil, errors.New("unexpected non-proxy dial")
		}
		return dial(ctx, network, address)
	}
	resolver := newDNSResolver(base)
	resolver.endpoints = nil
	cdn := newCDNTransport(base, resolver)
	d.client = &http.Client{Transport: newHTTP3Fallback(newHuangguoBrowserTransport(cdn, d), cdn)}
	defer d.client.CloseIdleConnections()
	get := func() error {
		req, _ := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
		res, err := d.client.Do(req)
		if err == nil {
			res.Body.Close()
		}
		return err
	}
	if err := get(); err != nil {
		t.Fatal(err)
	}
	d.resetNetwork()
	done := make(chan error, 1)
	go func() { done <- get() }()
	select {
	case <-entered:
	case <-ctx.Done():
		t.Fatal(ctx.Err())
	}
	d.resetNetwork()
	if err := <-done; !errors.Is(err, errNetworkChanged) {
		t.Fatalf("request on old network: %v", err)
	}
	close(release)
	if err := get(); err != nil {
		t.Fatal(err)
	}
	if downloads.Load() != 3 || hits[0].Load() != 1 || hits[1].Load() != 1 {
		t.Fatalf("downloads=%d, requests to old/new proxies=%d/%d", downloads.Load(), hits[0].Load(), hits[1].Load())
	}
}
