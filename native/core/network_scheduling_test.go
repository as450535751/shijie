package core

import (
	"context"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/http/httptrace"
	"net/url"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func TestRequestGateForegroundDuringRefresh(t *testing.T) {
	for _, key := range []any{lowPriorityRequestKey{}, BackgroundCatalogKey{}} {
		synctest.Test(t, func(t *testing.T) {
			limiter := newRequestLimiter(3, 10*time.Millisecond)
			background := context.WithValue(t.Context(), key, true)
			acquire := func(ctx context.Context, method string, blocked bool) func() {
				t.Helper()
				wait, cancel := context.WithTimeout(ctx, 50*time.Millisecond)
				defer cancel()
				req, _ := http.NewRequestWithContext(wait, method, "https://catalog.example.test/video", nil)
				release, err := limiter.acquire(wait, req)
				if blocked && !errors.Is(err, context.DeadlineExceeded) || !blocked && err != nil {
					t.Fatalf("background=%v method=%s blocked=%v err=%v", backgroundRequest(ctx), method, blocked, err)
				}
				return release
			}
			releaseRefresh := acquire(background, "GET", false)
			start := time.Now()
			releaseForeground := acquire(t.Context(), "GET", false)
			if elapsed := time.Since(start); elapsed != limiter.interval {
				t.Fatalf("same-site interval: %s", elapsed)
			}
			acquire(t.Context(), "GET", true)
			acquire(background, "GET", true)
			releaseForeground()
			acquire(t.Context(), "POST", true)
			releaseNext := acquire(t.Context(), "HEAD", false)
			releaseRefresh()
			acquire(t.Context(), "GET", true)
			releaseNext()
			releaseWrite := acquire(background, "POST", false)
			acquire(t.Context(), "GET", true)
			releaseWrite()
			limiter.concurrency = 1
			releaseOnly := acquire(background, "GET", false)
			acquire(t.Context(), "GET", true)
			releaseOnly()
			if limiter.active != 0 || limiter.foregroundWaiting != 0 || limiter.parallelBackgroundActive != 0 {
				t.Fatal("leaked limiter slot")
			}
		})
	}
}

func TestRequestGateTicketedReads(t *testing.T) {
	for _, declared := range []string{"", "GET"} {
		synctest.Test(t, func(t *testing.T) {
			d := &Downloader{limiter: newRequestLimiter(3, 0)}
			const target = "https://catalog.example.test/"
			background := context.WithValue(t.Context(), BackgroundCatalogKey{}, true)
			started, release := make(chan struct{}), make(chan struct{})
			d.client = &http.Client{Transport: networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
				if backgroundRequest(req.Context()) {
					close(started)
					<-release
				}
				return &http.Response{Request: req, StatusCode: 200, Body: http.NoBody}, nil
			})}
			ticket, err := d.Reserve(context.WithValue(background, reservedMethodKey{}, declared), target, "")
			if err != nil {
				t.Fatal(err)
			}
			done := make(chan error, 1)
			go func() {
				_, err := d.Fetch(background, HTTPRequest{Method: "GET", URL: target, Ticket: ticket})
				done <- err
			}()
			<-started
			defer func() {
				close(release)
				if err := <-done; err != nil {
					t.Error(err)
				}
			}()
			_, err = d.Fetch(t.Context(), HTTPRequest{Method: "GET", URL: target, Timeout: 50 * time.Millisecond})
			if err != nil {
				t.Fatalf("GET blocked by background reservation: %v", err)
			}
			foreground, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
			defer cancel()
			for _, method := range []string{"GET", "HEAD"} {
				next, err := d.Reserve(context.WithValue(foreground, reservedMethodKey{}, method), target, "")
				if err != nil {
					t.Fatal(err)
				}
				_, err = d.Fetch(foreground, HTTPRequest{Method: method, URL: target + "?page=2", Ticket: next})
				if err != nil {
					t.Fatal(err)
				}
			}
			if _, err = d.Reserve(foreground, target, ""); !errors.Is(err, context.DeadlineExceeded) {
				t.Fatalf("unknown method overlapped: %v", err)
			}
		})
	}
}

func TestRequestGateRejectsMisusedReadReservation(t *testing.T) {
	d := &Downloader{limiter: newRequestLimiter(3, 0)}
	d.client = &http.Client{Transport: networkTestRoundTrip(func(*http.Request) (*http.Response, error) {
		t.Fatal("invalid reservation sent")
		return nil, nil
	})}
	const target = "https://catalog.example.test/text"
	for _, input := range []HTTPRequest{
		{Method: "POST", URL: target},
		{Method: "GET", URL: target, Body: []byte("body")},
		{Method: "GET", URL: "https://other.example.test/"},
	} {
		ticket, err := d.Reserve(context.WithValue(t.Context(), reservedMethodKey{}, "GET"), target, "")
		if err != nil {
			t.Fatal(err)
		}
		input.Ticket = ticket
		if _, err := d.Fetch(t.Context(), input); err == nil || d.limiter.active != 0 {
			t.Fatalf("err=%v active=%d", err, d.limiter.active)
		}
	}
}

func TestCatalogTimeoutIncludesQueue(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var sent, prepared int
		d := &Downloader{limiter: newRequestLimiter(3, 0)}
		d.client = &http.Client{Transport: networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
			sent++
			<-req.Context().Done()
			return nil, req.Context().Err()
		})}
		req, _ := http.NewRequestWithContext(t.Context(), "GET", "https://catalog.example.test/item", nil)
		for _, delay := range []time.Duration{180 * time.Millisecond, 30 * time.Millisecond} {
			release, err := d.limiter.acquire(t.Context(), req)
			if err != nil {
				t.Fatal(err)
			}
			time.AfterFunc(delay, release)
			start := time.Now()
			_, err = d.doPreparedCatalogRequest(req, 50*time.Millisecond, func(*http.Request) { prepared++ })
			release()
			if elapsed := time.Since(start); elapsed != 50*time.Millisecond || !errors.Is(err, context.DeadlineExceeded) {
				t.Fatalf("queued=%s elapsed=%s err=%v", delay, elapsed, err)
			}
		}
		if sent != 1 || prepared != 1 || d.limiter.active != 0 {
			t.Fatalf("sent=%d prepared=%d active=%d", sent, prepared, d.limiter.active)
		}
	})
}

func TestNetworkResetUnblocksQueuedForeground(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		router := &proxyRouter{mode: "direct"}
		base := newCoreTransport(router.proxy, false)
		base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
			return nil, &net.DNSError{Name: addr, Err: "offline"}
		}
		var queries, healthy atomic.Int32
		resolver := mockDNS(base, func(req *http.Request) string {
			queries.Add(1)
			<-req.Context().Done()
			return ""
		})
		cdn := newCDNTransport(base, resolver)
		network := newHTTP3Fallback(networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
			if req.URL.Host == "healthy.example.test" {
				healthy.Add(1)
				return &http.Response{Request: req, StatusCode: 200, Body: http.NoBody}, nil
			}
			return cdn.RoundTrip(req)
		}), cdn)
		d := &Downloader{client: &http.Client{Transport: network}, limiter: newRequestLimiter(3, 0), proxyRouter: router}
		fetch := func(ctx context.Context, host string) <-chan error {
			result := make(chan error, 1)
			go func() {
				_, err := d.Fetch(ctx, HTTPRequest{URL: "https://" + host + ".example.test/data", Timeout: time.Second})
				result <- err
			}()
			return result
		}
		background := context.WithValue(t.Context(), lowPriorityRequestKey{}, true)
		a, b := fetch(background, "a"), fetch(background, "b")
		synctest.Wait()
		start := time.Now()
		if err := <-fetch(t.Context(), "healthy"); err != nil || time.Since(start) != 0 {
			t.Fatalf("foreground with two slow refreshes: %v, elapsed=%s", err, time.Since(start))
		}
		sameSite := fetch(t.Context(), "a")
		synctest.Wait()
		next := fetch(t.Context(), "healthy")
		synctest.Wait()
		if d.limiter.active != 3 || d.limiter.foregroundWaiting != 1 || queries.Load() != 2 {
			t.Fatalf("active=%d waiting=%d lookups=%d", d.limiter.active, d.limiter.foregroundWaiting, queries.Load())
		}
		time.Sleep(80 * time.Millisecond)
		switched := time.Now()
		d.resetNetwork()
		if err := <-next; err != nil || time.Since(switched) != 0 || healthy.Load() != 2 {
			t.Fatalf("queued request: %v, elapsed after reset=%s, sent=%d", err, time.Since(switched), healthy.Load())
		}
		for _, result := range []<-chan error{a, b, sameSite} {
			if err := <-result; !errors.Is(err, errNetworkChanged) {
				t.Fatalf("stale request: %v", err)
			}
		}
		synctest.Wait()
		if d.limiter.active != 0 || d.limiter.foregroundWaiting != 0 || queries.Load() != 4 {
			t.Fatalf("after reset: active=%d waiting=%d lookups=%d", d.limiter.active, d.limiter.foregroundWaiting, queries.Load())
		}
	})
}

func TestNetworkForegroundDuringStalledRefresh(t *testing.T) {
	const media = "http://media.example.test"
	const healthy = "http://healthy.example.test"
	const failed = "http://failed.example.test"
	started, release := make(chan struct{}, 2), make(chan struct{})
	var gets, heads, active atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/refresh":
			active.Add(1)
			defer active.Add(-1)
			started <- struct{}{}
			select {
			case <-r.Context().Done():
				return
			case <-release:
			}
			if r.Host == "failed.example.test" {
				w.WriteHeader(http.StatusBadGateway)
			}
		case "/resolve":
			_, _ = io.WriteString(w, media+"/segment")
		case "/segment":
			if r.Header.Get("Range") != "bytes=8-" {
				t.Error("missing range")
			}
			w.WriteHeader(http.StatusPartialContent)
			if r.Method == http.MethodHead {
				heads.Add(1)
			} else {
				gets.Add(1)
				_, _ = io.WriteString(w, "segment")
			}
		default:
			t.Errorf("unexpected path %s", r.URL.Path)
		}
	}))
	defer server.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	base := newCoreTransport(nil, false)
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
	}
	cdn := newCDNTransport(base, newDNSResolver(base))
	cdn.resolver.endpoints = []string{}
	network := newHTTP3Fallback(cdn, cdn)
	defer network.networkChanged()
	d := &Downloader{client: &http.Client{Transport: network}, limiter: newRequestLimiter(3, 0)}
	refresh := make(chan error, 2)
	for _, origin := range []string{media, failed} {
		go func() {
			bg := context.WithValue(ctx, lowPriorityRequestKey{}, true)
			res, err := d.Fetch(bg, HTTPRequest{URL: origin + "/refresh", AnyStatus: true})
			if err == nil && (origin == failed && res.Status != 502 || origin == media && res.Status != 200) {
				err = errors.New("wrong refresh status")
			}
			refresh <- err
		}()
	}
	for range 2 {
		select {
		case <-started:
		case <-ctx.Done():
			t.Fatal("background refresh did not start")
		}
	}
	for _, origin := range []string{media, healthy} {
		target := origin + "/resolve"
		start := time.Now()
		ticket, err := d.Reserve(context.WithValue(ctx, reservedMethodKey{}, "GET"), target, "")
		if err != nil {
			t.Fatal(err)
		}
		queued := time.Since(start)
		result, err := d.Fetch(ctx, HTTPRequest{URL: target, Method: "GET", Ticket: ticket})
		if err != nil || string(result.Body) != media+"/segment" {
			t.Fatalf("foreground: %s, %v", result.Body, err)
		}
		t.Logf("same site=%t reservation=%s total=%s", origin == media, queued, time.Since(start))
	}
	for _, method := range []string{"GET", "HEAD", "GET", "GET", "GET", "GET"} {
		req, _ := http.NewRequestWithContext(ctx, method, media+"/segment", nil)
		req.Header.Set("Range", "bytes=8-")
		res, err := d.doMediaRequest(req)
		if err != nil {
			t.Fatal(err)
		}
		body, err := io.ReadAll(res.Body)
		res.Body.Close()
		if err != nil || res.StatusCode != 206 || method == "GET" && string(body) != "segment" {
			t.Fatalf("%s: status=%d body=%q err=%v", method, res.StatusCode, body, err)
		}
	}
	if active.Load() != 2 || gets.Load() != 5 || heads.Load() != 1 {
		t.Fatalf("active=%d GET=%d HEAD=%d", active.Load(), gets.Load(), heads.Load())
	}
	close(release)
	for range 2 {
		if err := <-refresh; err != nil {
			t.Fatal(err)
		}
	}
}

func TestNetworkRoutingOneDecisionPerRequest(t *testing.T) {
	const host = "media.example.test"
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/redirect" {
			http.Redirect(w, r, "/segment", http.StatusFound)
			return
		}
		w.WriteHeader(204)
	})
	plain := httptest.NewServer(handler)
	defer plain.Close()
	server, roots := newTLSServerForHost(t, host, handler)
	var calls atomic.Int32
	blocked := errors.New("proxy decision failed")
	base := newCoreTransport(func(req *http.Request) (*url.URL, error) {
		calls.Add(1)
		if req.URL.Path == "/blocked" {
			return nil, blocked
		}
		return nil, nil
	}, false)
	base.TLSClientConfig.RootCAs = roots
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		switch addr {
		case host + ":80":
			addr = plain.Listener.Addr().String()
		case host + ":443":
			addr = server.Listener.Addr().String()
		default:
			return nil, errors.New("unexpected dial")
		}
		return (&net.Dialer{}).DialContext(ctx, network, addr)
	}
	cdn := newCDNTransport(base, newDNSResolver(base))
	d := &Downloader{proxyRouter: &proxyRouter{mode: "direct"}}
	network := newHTTP3Fallback(newHuangguoBrowserTransport(cdn, d), cdn)
	defer network.networkChanged()
	client := &http.Client{Transport: network}
	for _, scheme := range []string{"http", "https"} {
		for _, path := range []string{"/segment", "/segment", "/redirect", "/blocked"} {
			calls.Store(0)
			req, _ := http.NewRequestWithContext(t.Context(), "GET", scheme+"://"+host+path, nil)
			res, err := client.Do(req)
			if res != nil {
				res.Body.Close()
			}
			want := int32(1)
			if path == "/redirect" {
				want = 2
			}
			if calls.Load() != want || path == "/blocked" && !errors.Is(err, blocked) || path != "/blocked" && err != nil {
				t.Fatalf("%s %s: proxy calls=%d want=%d err=%v", scheme, path, calls.Load(), want, err)
			}
		}
	}
}

func TestNetworkRoutingPrewarmHonorsProxyDecision(t *testing.T) {
	proxy := &url.URL{Scheme: "http", Host: "proxy.example.test:3128"}
	for _, tc := range []struct {
		name  string
		heads int
	}{
		{"proxy", 1},
		{"interrupted", 0},
		{"stale", 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var calls, heads int
			var resolver *dnsResolver
			base := newCoreTransport(func(*http.Request) (*url.URL, error) {
				calls++
				switch tc.name {
				case "interrupted":
					return nil, errNetworkChanged
				case "stale":
					resolver.reset()
				}
				return proxy, nil
			}, false)
			resolver = newDNSResolver(base)
			cdn := newCDNTransport(base, resolver)
			defer cdn.CloseIdleConnections()
			send := networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
				heads++
				selected, err := base.Proxy(req)
				if err != nil || selected != proxy || req.Method != http.MethodHead {
					t.Fatalf("prewarm route: %v %v %v", req.Method, selected, err)
				}
				return &http.Response{StatusCode: 204, Body: http.NoBody}, nil
			})
			cdn.prewarm(send, "fixture", "https://catalog.example.test/")
			if calls != 1 || heads != tc.heads {
				t.Fatalf("proxy calls=%d, HEAD requests=%d; want 1 and %d", calls, heads, tc.heads)
			}
		})
	}
}

func TestNetworkRoutingFingerprintIndexUpdates(t *testing.T) {
	const id = "routingfixture"
	var sites atomic.Int32
	d := &Downloader{proxyRouter: &proxyRouter{mode: "direct"}}
	d.RememberSite(id, "https://first.example.test")
	browser := newHuangguoBrowserTransport(networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader("ok"))}, nil
	}), d)
	browser.baseURL = func(source string) string {
		if source == id {
			sites.Add(1)
			return d.PreferredSite(id)
		}
		return ""
	}
	desc := SourceDescriptor{ID: id, BrowserFingerprint: true, Aliases: []string{"alias.example.test"}}
	factory := func(Host) Provider { return nil }
	Register(desc, factory)
	defer Unregister(id)
	base := newCoreTransport(nil, false)
	network := newHTTP3Fallback(browser, newCDNTransport(base, newDNSResolver(base)))
	req, _ := http.NewRequest("GET", "https://other.example.test", nil)
	res, err := network.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if sites.Load() != 1 {
		t.Errorf("evaluated configured site %d times", sites.Load())
	}
	check := func(host, want string) {
		t.Helper()
		if got := browser.source(&url.URL{Scheme: "https", Host: host}); got != want {
			t.Errorf("source(%q)=%q want %q", host, got, want)
		}
	}
	check("alias.example.test:443", id)
	check("first.example.test", id)
	for range 50 {
		check("other.example.test", "")
	}
	if sites.Load() != 1 {
		t.Fatalf("configuration scans for repeated queries: %d", sites.Load())
	}
	d.RememberSite(id, "https://second.example.test")
	check("first.example.test", "")
	check("second.example.test", id)
	desc.Aliases = []string{"new.example.test"}
	Replace(desc, factory)
	check("alias.example.test", "")
	check("new.example.test", id)
	Unregister(id)
	check("new.example.test", "")
}

func TestNetworkRoutingIsolatesSourceDNSAndNetworkChange(t *testing.T) {
	proxy := &url.URL{Scheme: "http", Host: "proxy.example.test:3128"}
	var calls int
	base := newCoreTransport(func(*http.Request) (*url.URL, error) {
		calls++
		return proxy, nil
	}, false)
	cdn := newCDNTransport(base, newDNSResolver(base))
	defer cdn.CloseIdleConnections()
	ctx := withProxySource(t.Context(), "first")
	req, _ := http.NewRequestWithContext(ctx, "GET", "https://catalog.example.test", nil)
	send := cdn.withProxyDecision(req, cdn.resolver.generation.Load(), nil, func(scoped *http.Request) (*http.Response, error) {
		if selected, err := base.Proxy(scoped); selected != nil || err != nil {
			t.Fatalf("direct route changed: %v %v", selected, err)
		}
		dns, _ := http.NewRequestWithContext(scoped.Context(), "GET", "https://resolver.example.test/dns", nil)
		other := scoped.WithContext(withProxySource(scoped.Context(), "second"))
		for _, request := range []*http.Request{other, dns} {
			if selected, err := base.Proxy(request); selected != proxy || err != nil {
				t.Fatalf("proxy decision leaked: %v %v", selected, err)
			}
		}
		cdn.resolver.reset()
		if _, err := base.Proxy(scoped); !errors.Is(err, errNetworkChanged) {
			t.Fatalf("reused decision after reset: %v", err)
		}
		return &http.Response{Request: scoped, Body: http.NoBody}, nil
	})
	res, err := send(req)
	if err != nil || res.Request != req || calls != 2 {
		t.Fatalf("request=%v calls=%d error=%v", res, calls, err)
	}
	if _, err := send(req); !errors.Is(err, errNetworkChanged) {
		t.Fatalf("accepted a stale route: %v", err)
	}
}

func TestNetworkTimingPhasesAndPrivacy(t *testing.T) {
	log := newDiagnosticLog(t.TempDir())
	synctest.Test(t, func(t *testing.T) {
		d := &Downloader{diagnostics: log, limiter: newRequestLimiter(2, 0)}
		d.client = &http.Client{Transport: networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
			trace := httptrace.ContextClientTrace(req.Context())
			trace.DNSStart(httptrace.DNSStartInfo{Host: req.URL.Host})
			time.Sleep(30 * time.Millisecond)
			trace.DNSDone(httptrace.DNSDoneInfo{})
			trace.ConnectStart("tcp", "secret-address")
			time.Sleep(70 * time.Millisecond)
			trace.ConnectDone("tcp", "secret-address", nil)
			trace.TLSHandshakeStart()
			time.Sleep(100 * time.Millisecond)
			trace.TLSHandshakeDone(tls.ConnectionState{}, nil)
			time.Sleep(300 * time.Millisecond)
			trace.GotFirstResponseByte()
			return &http.Response{Request: req, StatusCode: 200, Body: http.NoBody}, nil
		})}
		req, _ := http.NewRequestWithContext(t.Context(), "GET", "https://secret.example.test/private?token=secret", nil)
		req.Header.Set("Authorization", "secret-header")
		release, err := d.limiter.acquire(req.Context(), req)
		if err != nil {
			t.Fatal(err)
		}
		time.AfterFunc(100*time.Millisecond, release)
		if _, err := d.doCatalogRequestWithTimeout(req, 40*time.Millisecond); !errors.Is(err, context.DeadlineExceeded) {
			t.Fatal(err)
		}
		res, err := d.doCatalogRequestWithTimeout(req, time.Second)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
	})
	data, err := os.ReadFile(log.path)
	if err != nil {
		t.Fatal(err)
	}
	output := string(data)
	if strings.Count(output, "network.timing") != 2 || !strings.Contains(output, "queue_ms=40 dns_ms=-1") ||
		!strings.Contains(output, "queue_ms=60 dns_ms=30 connect_ms=70 tls_ms=100 ttfb_ms=500") ||
		strings.Contains(output, "secret") || strings.Contains(output, "private") {
		t.Fatalf("unexpected diagnostics: %s", output)
	}
}
