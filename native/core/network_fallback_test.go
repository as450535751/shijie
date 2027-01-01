package core

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func mockDNS(base *http.Transport, reply func(*http.Request) string) *dnsResolver {
	resolver := newDNSResolver(base)
	resolver.endpoints = []string{"https://resolver.example.test/dns"}
	resolver.client.Transport = networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
		body := reply(req)
		if err := req.Context().Err(); err != nil {
			return nil, err
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}, nil
	})
	return resolver
}

func TestCDNTransportNeverRepeatsPOSTAfterFallbackConnected(t *testing.T) {
	const host = "api.example.test"
	for _, method := range []string{"POST", "PUT", "DELETE", "GET"} {
		t.Run(method, func(t *testing.T) {
			var calls, extraDials atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				body, err := io.ReadAll(r.Body)
				if err != nil || string(body) != "sample" {
					t.Errorf("body = %q, err = %v", body, err)
				}
				calls.Add(1)
				conn, _, err := w.(http.Hijacker).Hijack()
				if err != nil {
					t.Error(err)
					return
				}
				_ = conn.Close()
			}))
			defer server.Close()
			base := newCoreTransport(nil, false)
			base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
				switch addr {
				case host + ":80":
					return nil, &net.DNSError{Err: "no such host", Name: host}
				case "1.1.1.1:80":
					return nil, &net.OpError{Op: "dial", Err: errors.New("offline")}
				case "1.1.1.2:80":
					return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
				default:
					extraDials.Add(1)
					return nil, errors.New("unexpected dial")
				}
			}
			r := newDNSResolver(base)
			r.endpoints = []string{}
			seedResolverCache(r, host, "", "1.1.1.1", "1.1.1.2", "1.1.1.3")
			seedResolverCache(r, host, dnsAlternateSubnet, "1.1.1.4")
			cdn := newCDNTransport(base, r)
			defer cdn.CloseIdleConnections()
			ctx := context.WithValue(t.Context(), nativeCoverNetworkKey{}, true)
			req, _ := http.NewRequestWithContext(ctx, method, "http://"+host+"/submit", strings.NewReader("sample"))
			res, err := cdn.RoundTrip(req)
			if res != nil {
				res.Body.Close()
			}
			if calls.Load() != 1 || err == nil || extraDials.Load() != 0 {
				t.Fatalf("received=%d unexpected dials=%d err=%v", calls.Load(), extraDials.Load(), err)
			}
		})
	}
}

func TestCDNTransportIPv6Fallback(t *testing.T) {
	const host = "assets.example.test"
	const ip = "2606:4700:4700::1111"
	for _, port := range []string{"", ":8443"} {
		t.Run("https"+port, func(t *testing.T) {
			server, pool := newTLSServerForHost(t, host, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Host != host+port || r.TLS.ServerName != host || r.Header.Get("Range") != "bytes=42-" {
					t.Error("lost original host, SNI or Range")
				}
				w.WriteHeader(http.StatusPartialContent)
				_, _ = io.WriteString(w, "video")
			}))
			base := newCoreTransport(nil, false)
			base.TLSClientConfig.RootCAs = pool
			targetPort := port
			if targetPort == "" {
				targetPort = ":443"
			}
			var attempts atomic.Int32
			base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
				switch addr {
				case host + targetPort:
					return nil, &net.DNSError{Err: "no data", Name: host}
				case "1.1.1.1" + targetPort:
					attempts.Add(1)
					return nil, errors.New("unreachable")
				case "[" + ip + "]" + targetPort:
					return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
				default:
					t.Errorf("unexpected dial: %s", addr)
					return nil, errors.New("wrong order")
				}
			}
			resolver := mockDNS(base, func(req *http.Request) string {
				if req.URL.Query().Get("type") == "AAAA" {
					return `{"Answer":[{"type":28,"TTL":60,"data":"2606:4700:4700::1111"}]}`
				}
				if port == "" {
					return `{}`
				}
				return `{"Answer":[{"type":1,"TTL":60,"data":"1.1.1.1"},{"type":1,"TTL":60,"data":"1.0.0.1"}]}`
			})
			cdn := newCDNTransport(base, resolver)
			defer cdn.CloseIdleConnections()
			req, _ := http.NewRequest("GET", "https://"+host+port+"/clip", nil)
			req.Header.Set("Range", "bytes=42-")
			res, err := cdn.RoundTrip(req)
			if err != nil {
				t.Fatal(err)
			}
			defer res.Body.Close()
			b, err := io.ReadAll(res.Body)
			if err != nil || string(b) != "video" || res.Request != req || res.StatusCode != 206 ||
				cdn.preferred[cdn.routeKey(req)].address != ip || (port != "" && attempts.Load() != 1) {
				t.Fatalf("fallback response %q, %v, route=%v", b, err, cdn.preferred)
			}
		})
	}
}

func TestCDNTransportStalePreferredRetriesHostname(t *testing.T) {
	const host = "assets.example.test"
	const ip = "1.1.1.1"
	server, pool := newTLSServerForHost(t, host, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(204)
	}))
	base := newCoreTransport(nil, false)
	base.TLSClientConfig.RootCAs = pool
	var pins, domains atomic.Int32
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr == host+":443" {
			domains.Add(1)
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		}
		pins.Add(1)
		return nil, errors.New("stale cached IP")
	}
	cdn := newCDNTransport(base, newDNSResolver(base))
	defer cdn.CloseIdleConnections()
	ctx := context.WithValue(t.Context(), nativeCoverNetworkKey{}, true)
	req, _ := http.NewRequestWithContext(ctx, "GET", "https://"+host+"/cover", nil)
	key := cdn.routeKey(req)
	cdn.preferred[key] = cdnRoute{address: ip, expires: time.Now().Add(time.Minute)}
	res, err := cdn.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if res.StatusCode != 204 || pins.Load() != 1 || domains.Load() != 1 || cdn.preferred[key].address != "" {
		t.Fatalf("status=%d pinCalls=%d hostnameCalls=%d routes=%v", res.StatusCode, pins.Load(), domains.Load(), cdn.preferred)
	}
}

func TestDNSResolverRejectsUnsafeAAAA(t *testing.T) {
	for _, ip := range []string{"::1", "fd00::1", "fe80::1", "2001:db8::1", "::ffff:1.1.1.1", "64:ff9b::101:101", "1.1.1.1"} {
		r := mockDNS(newCoreTransport(nil, false), func(*http.Request) string {
			return fmt.Sprintf(`{"Answer":[{"type":28,"TTL":60,"data":%q}]}`, ip)
		})
		if _, _, err := r.lookup(t.Context(), "example.test", "", "AAAA", r.generation.Load()); err == nil || len(r.cache) != 0 {
			t.Errorf("accepted %s", ip)
		}
	}
}

func TestDNSResolverRestoresDualStackByGroup(t *testing.T) {
	const host = "assets.example.test"
	r := newDNSResolver(newCoreTransport(nil, false))
	r.endpoints = []string{}
	ctx := withProxySource(t.Context(), "global")
	expiry := time.Now().Add(time.Minute)
	v4 := dnsPersistEntry{[]string{"1.1.1.1"}, expiry}
	v6 := dnsPersistEntry{[]string{"2606:4700:4700::1111"}, expiry}
	r.restore(map[string]dnsPersistEntry{
		"global|assets.example.test|":      v4,
		"global|assets.example.test||AAAA": v6,
		"cn|assets.example.test|":          v6,
		"cn|assets.example.test||AAAA":     v4,
	})
	if len(r.snapshot()) != 2 {
		t.Fatalf("restored invalid addresses: %v", r.snapshot())
	}
	for kind, want := range map[string]dnsPersistEntry{"A": v4, "AAAA": v6} {
		got, hit, err := r.lookup(ctx, host, "", kind, r.generation.Load())
		if err != nil || !hit || got.addresses[0] != want.Addresses[0] {
			t.Fatalf("lookup %s = %v, %v, %v", kind, got, hit, err)
		}
		if _, _, err := r.lookup(withProxySource(ctx, "cn"), host, "", kind, r.generation.Load()); err == nil {
			t.Fatal("cache crossed proxy groups")
		}
	}
}

func TestCDNTransportRefreshesOnceAndDeduplicates(t *testing.T) {
	const host = "example.test"
	base := newCoreTransport(nil, false)
	var stale, fresh, refresh atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) }))
	defer server.Close()
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		switch addr {
		case "1.1.1.1:80":
			stale.Add(1)
		case "1.1.1.2:80":
			fresh.Add(1)
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		}
		return nil, &net.OpError{Op: "dial", Err: errors.New("hidden")}
	}
	r := mockDNS(base, func(req *http.Request) string {
		if req.URL.Query().Get("type") == "AAAA" {
			return `{}`
		}
		refresh.Add(1)
		return `{"Answer":[{"type":1,"TTL":30,"data":"1.1.1.1"},{"type":1,"TTL":30,"data":"1.1.1.2"}]}`
	})
	seedResolverCache(r, host, "", "1.1.1.1")
	cdn := newCDNTransport(base, r)
	defer cdn.CloseIdleConnections()
	var event diagnosticEvent
	cdn.record = func(e diagnosticEvent) { event = e }
	req, _ := http.NewRequest("GET", "http://"+host+"/private?token=hidden", nil)
	req.Header.Set("Cookie", "session=hidden")
	res, err := cdn.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if stale.Load() != 1 || fresh.Load() != 1 || refresh.Load() != 1 || event.HTTPStatus != 204 ||
		strings.Contains(fmt.Sprint(event), "hidden") || !strings.Contains(event.Message, "duplicates=1 attempts=2") {
		t.Fatalf("stale=%d fresh=%d refresh=%d event=%+v", stale.Load(), fresh.Load(), refresh.Load(), event)
	}
}

func TestCDNTransportExhaustedCachedCandidates(t *testing.T) {
	const host = "api.example.test"
	base := newCoreTransport(nil, false)
	var pins atomic.Int32
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr != host+":80" {
			pins.Add(1)
		}
		return nil, &net.OpError{Op: "dial", Err: errors.New("offline")}
	}
	r := newDNSResolver(base)
	r.endpoints = []string{}
	seedResolverCache(r, host, "", "1.1.1.1", "1.1.1.2", "1.1.1.3", "1.1.1.4", "1.1.1.5")
	cdn := newCDNTransport(base, r)
	defer cdn.CloseIdleConnections()
	req, _ := http.NewRequest("GET", "http://"+host, nil)
	_, err := cdn.RoundTrip(req)
	if err == nil || pins.Load() != 4 || len(r.cache) != 0 {
		t.Fatalf("attempts=%d cache=%v err=%v", pins.Load(), r.cache, err)
	}
}

func TestCDNTransportSlowAAAAStillTriesRemainingIPv4(t *testing.T) {
	const host = "api.example.test"
	base := newCoreTransport(nil, false)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) }))
	defer server.Close()
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr == "1.1.1.2:80" {
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		}
		return nil, &net.OpError{Op: "dial", Err: errors.New("offline")}
	}
	r := mockDNS(base, func(req *http.Request) string { <-req.Context().Done(); return "" })
	seedResolverCache(r, host, "", "1.1.1.1", "1.1.1.2")
	cdn := newCDNTransport(base, r)
	defer cdn.CloseIdleConnections()
	ctx, cancel := context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", "http://"+host, nil)
	res, err := cdn.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
}

func TestBoundedRoundTripHeadersAndBody(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		req, _ := http.NewRequestWithContext(ctx, "GET", "https://example.test", nil)
		wait := func(r *http.Request) (*http.Response, error) { <-r.Context().Done(); return nil, r.Context().Err() }
		if _, err := boundedRoundTrip(req, time.Second, wait); !errors.Is(err, context.DeadlineExceeded) {
			t.Fatalf("timeout=%v", err)
		}
		var stream context.Context
		send := func(r *http.Request) (*http.Response, error) {
			stream = r.Context()
			return &http.Response{Body: io.NopCloser(strings.NewReader("segment"))}, nil
		}
		res, err := boundedRoundTrip(req, time.Second, send)
		if err != nil {
			t.Fatal(err)
		}
		time.Sleep(time.Minute)
		if stream.Err() != nil || res.Request != req {
			t.Fatal("header timeout canceled the stream")
		}
		body, err := io.ReadAll(res.Body)
		res.Body.Close()
		if err != nil || string(body) != "segment" || stream.Err() == nil {
			t.Fatal("stream lifecycle mismatch")
		}
		res, err = boundedRoundTrip(req, time.Second, send)
		if err != nil {
			t.Fatal(err)
		}
		cancel()
		defer res.Body.Close()
		if !errors.Is(stream.Err(), context.Canceled) {
			t.Fatal("parent cancellation not propagated")
		}
	})
}

func TestDNSResolverConcurrentFailureAndCancellation(t *testing.T) {
	for _, cancelLeader := range []bool{false, true} {
		t.Run(fmt.Sprintf("cancelLeader=%t", cancelLeader), func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				leader, cancel := context.WithCancel(t.Context())
				defer cancel()
				release := make(chan struct{})
				var calls atomic.Int32
				r := mockDNS(newCoreTransport(nil, false), func(req *http.Request) string {
					if calls.Add(1) == 1 {
						select {
						case <-req.Context().Done():
						case <-release:
						}
						return `{"Status":2}`
					}
					return `{"Answer":[{"type":1,"TTL":30,"data":"1.1.1.1"}]}`
				})
				lookup := func(ctx context.Context) error {
					_, err := r.lookupEntry(ctx, "example.test", "")
					return err
				}
				first := make(chan error, 1)
				go func() { first <- lookup(leader) }()
				synctest.Wait()
				waiters := make(chan error, 8)
				for range cap(waiters) {
					go func() { waiters <- lookup(t.Context()) }()
				}
				synctest.Wait()
				if cancelLeader {
					cancel()
				} else {
					close(release)
				}
				if err := <-first; err == nil {
					t.Fatal("leader unexpectedly succeeded")
				}
				for range cap(waiters) {
					if err := <-waiters; (err == nil) != cancelLeader {
						t.Fatalf("waiter error=%v", err)
					}
				}
				want := int32(1)
				if cancelLeader {
					want++
				}
				if calls.Load() != want {
					t.Fatalf("queries=%d want %d", calls.Load(), want)
				}
			})
		})
	}
}

func TestDNSResolverResetDuringLookup(t *testing.T) {
	const host = "assets.example.test"
	started, release := make(chan struct{}), make(chan struct{})
	var calls atomic.Int32
	r := mockDNS(newCoreTransport(nil, false), func(req *http.Request) string {
		n := calls.Add(1)
		if n == 1 {
			close(started)
			<-release
		}
		return fmt.Sprintf(`{"Answer":[{"type":1,"TTL":200,"data":"1.1.1.%d"}]}`, n)
	})
	done := make(chan error, 1)
	go func() { _, err := r.lookupEntry(t.Context(), host, ""); done <- err }()
	<-started
	r.reset()
	got, err := r.lookupEntry(t.Context(), host, "")
	close(release)
	if stale := <-done; !errors.Is(stale, errNetworkChanged) || err != nil || got.addresses[0] != "1.1.1.2" {
		t.Fatalf("stale error=%v new lookup=%v, %v", stale, got, err)
	}
	if got, err := r.lookupEntry(t.Context(), host, ""); err != nil || calls.Load() != 2 || got.addresses[0] != "1.1.1.2" {
		t.Fatalf("old network overwrote cache: %v, %v", got, err)
	}
}

func TestDNSResetReleasesPendingLookups(t *testing.T) {
	for _, kind := range []string{"A", "AAAA", "HTTPS"} {
		t.Run(kind, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				const host = "switch.example.test"
				var calls atomic.Int32
				r := mockDNS(newCoreTransport(nil, false), func(req *http.Request) string {
					if calls.Add(1) == 1 {
						<-req.Context().Done()
						return ""
					}
					return `{"Answer":[{"type":1,"TTL":60,"data":"1.1.1.1"},{"type":28,"TTL":60,"data":"2606:4700:4700::1111"}]}`
				})
				lookup := func() error {
					if kind == "HTTPS" {
						_, err := r.lookupECH(t.Context(), host)
						return err
					}
					_, _, err := r.lookup(t.Context(), host, "", kind, r.generation.Load())
					return err
				}
				done := make(chan error, 4)
				for range cap(done) {
					go func() { done <- lookup() }()
				}
				synctest.Wait()
				if calls.Load() != 1 {
					t.Fatalf("initial lookups = %d", calls.Load())
				}
				switched := time.Now()
				r.reset()
				for range cap(done) {
					if err := <-done; !errors.Is(err, errNetworkChanged) {
						t.Errorf("old lookup returned %v", err)
					}
				}
				if elapsed := time.Since(switched); elapsed != 0 || calls.Load() != 1 {
					t.Fatalf("old lookups waited %s after reset, calls=%d", elapsed, calls.Load())
				}
				for range 2 {
					if err := lookup(); err != nil {
						t.Fatal(err)
					}
				}
				if calls.Load() != 2 {
					t.Fatalf("new network did not reuse its own answer: calls=%d", calls.Load())
				}
			})
		})
	}
}

func TestDNSResolverECHSharesFailuresAndRespectsDeadlines(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		const host = "slow.example.test"
		var calls atomic.Int32
		r := mockDNS(newCoreTransport(nil, false), func(req *http.Request) string {
			calls.Add(1)
			select {
			case <-req.Context().Done():
			case <-time.After(100 * time.Millisecond):
			}
			return `{"Status":2}`
		})
		start := time.Now()
		short, cancel := context.WithTimeout(t.Context(), 25*time.Millisecond)
		defer cancel()
		first := make(chan error, 1)
		go func() {
			_, err := r.lookupECH(short, host)
			first <- err
		}()
		synctest.Wait()
		waiters := make(chan error, 8)
		for range cap(waiters) {
			go func() {
				_, err := r.lookupECH(t.Context(), host)
				waiters <- err
			}()
		}
		if err := <-first; !errors.Is(err, context.DeadlineExceeded) || time.Since(start) != 25*time.Millisecond {
			t.Errorf("short lookup returned %v after %s", err, time.Since(start))
		}
		for range cap(waiters) {
			if err := <-waiters; err == nil || errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
				t.Fatalf("shared failure = %v", err)
			}
		}
		if calls.Load() != 2 || time.Since(start) != 125*time.Millisecond {
			t.Fatalf("calls=%d elapsed=%s", calls.Load(), time.Since(start))
		}
	})
}

func TestCDNTransportResetDuringConnection(t *testing.T) {
	const host = "api.example.test"
	base := newCoreTransport(nil, false)
	r := newDNSResolver(base)
	seedResolverCache(r, host, "", "1.1.1.1")
	cdn := newCDNTransport(base, r)
	defer cdn.CloseIdleConnections()
	generation := r.generation.Load()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		cdn.CloseIdleConnections()
		w.WriteHeader(204)
	}))
	defer server.Close()
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr == host+":80" {
			return nil, &net.DNSError{Err: "not found", Name: host}
		}
		return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
	}
	req, _ := http.NewRequest("GET", "http://"+host, nil)
	res, err := cdn.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if len(cdn.preferred) != 0 || len(cdn.transports) != 0 || cdn.pinnedTransport(host, host, "1.1.1.1", generation) != nil {
		t.Fatal("previous network restored cached route")
	}
	seedResolverCache(r, host, "", "1.1.1.2")
	if _, _, err := r.lookup(t.Context(), host, "", "A", generation); !errors.Is(err, errNetworkChanged) {
		t.Fatalf("stale lookup: %v", err)
	}
}
