package core

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func TestNetworkValidatedDualStackDial(t *testing.T) {
	v4 := netip.MustParseAddr("1.1.1.1")
	v6 := netip.MustParseAddr("2606:4700:4700::1111")
	for _, tc := range []struct {
		name  string
		order []netip.Addr
		want  time.Duration
	}{
		{"stalled v4", []netip.Addr{v4, v6}, 200 * time.Millisecond},
		{"stalled v6", []netip.Addr{v6, v4}, 200 * time.Millisecond},
		{"first failed", []netip.Addr{v4, v6}, 0},
		{"canceled", []netip.Addr{v4, v6}, 20 * time.Millisecond},
	} {
		t.Run(tc.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				ctx, cancel := context.WithCancel(t.Context())
				defer cancel()
				if tc.name == "canceled" {
					time.AfterFunc(tc.want, cancel)
				}
				start := time.Now()
				var attempts atomic.Int32
				winner, peer := net.Pipe()
				defer peer.Close()
				defer winner.Close()
				conn, err := dialValidatedAddresses(ctx, "tcp", "443", tc.order, func(ctx context.Context, _ string, addr string) (net.Conn, error) {
					attempts.Add(1)
					if addr == net.JoinHostPort(tc.order[0].String(), "443") {
						if tc.name == "first failed" {
							return nil, errors.New("failed")
						}
						<-ctx.Done()
						return nil, ctx.Err()
					}
					return winner, nil
				})
				if elapsed := time.Since(start); elapsed != tc.want {
					t.Fatalf("elapsed=%v", elapsed)
				}
				if tc.name == "canceled" {
					if !errors.Is(err, context.Canceled) || attempts.Load() != 1 {
						t.Fatal(err, attempts.Load())
					}
				} else if conn != winner || err != nil || attempts.Load() != 2 {
					t.Fatalf("conn=%v err=%v attempts=%d", conn, err, attempts.Load())
				}
			})
		})
	}
}

func TestCDNTransportMediaGatewayRecovery(t *testing.T) {
	const host = "segments.example.test"
	const ip = "1.1.1.1"
	for _, tc := range []struct {
		name           string
		status         int
		retryAfter     string
		offline, retry bool
	}{
		{"broken gateway", 502, "", false, true},
		{"service unavailable", 503, "", false, true},
		{"origin also unavailable", 504, "", true, true},
		{"retry after", 503, "30", false, false},
		{"auth", 403, "", false, false},
		{"rate limit", 429, "", false, false},
		{"not found", 404, "", false, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			origin, roots := newTLSServerForHost(t, host, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Host != host || r.Header.Get("Range") != "bytes=8-" {
					t.Error("lost origin or range")
				}
				w.WriteHeader(206)
				io.WriteString(w, "origin")
			}))
			bad, _ := newTLSServerForHost(t, host, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if tc.retryAfter != "" {
					w.Header().Set("Retry-After", tc.retryAfter)
				}
				w.WriteHeader(tc.status)
				io.WriteString(w, "preferred")
			}))
			roots.AddCert(bad.Certificate())
			var original atomic.Int32
			base := newCoreTransport(nil, false)
			base.TLSClientConfig.RootCAs = roots
			base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
				switch addr {
				case host + ":443":
					original.Add(1)
					if tc.offline {
						return nil, errors.New("offline")
					}
					return (&net.Dialer{}).DialContext(ctx, network, origin.Listener.Addr().String())
				case ip + ":443":
					return (&net.Dialer{}).DialContext(ctx, network, bad.Listener.Addr().String())
				}
				return nil, errors.New("unexpected dial")
			}
			cdn := newCDNTransport(base, newDNSResolver(base))
			defer cdn.CloseIdleConnections()
			cdn.resolver.endpoints = []string{}
			d := &Downloader{client: &http.Client{Transport: cdn}}
			req, _ := http.NewRequestWithContext(t.Context(), "GET", "https://"+host+"/seg", nil)
			req.Header.Set("Range", "bytes=8-")
			key := cdn.routeKey(req)
			cdn.preferred[key] = cdnRoute{ip, time.Now().Add(time.Minute)}
			res, err := d.doMediaRequest(req)
			if err != nil {
				t.Fatal(err)
			}
			body, err := io.ReadAll(res.Body)
			res.Body.Close()
			wantStatus, wantBody := tc.status, "preferred"
			if tc.retry && !tc.offline {
				wantStatus, wantBody = 206, "origin"
			}
			if err != nil || res.StatusCode != wantStatus || string(body) != wantBody || (original.Load() == 1) != tc.retry || (cdn.preferred[key].address == "") != tc.retry {
				t.Fatalf("status=%d body=%q origin dials=%d route=%v err=%v", res.StatusCode, body, original.Load(), cdn.preferred[key], err)
			}
		})
	}
}

func TestCDNTransportSlowPreferredAndGatewayRace(t *testing.T) {
	const host = "dual.example.test"
	const ip4, ip6 = "1.1.1.1", "2606:4700:4700::1111"
	for _, mode := range []string{"stalled IPv4", "stalled IPv6", "faster 502", "both gateways", "second dial fails"} {
		t.Run(mode, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
			defer cancel()
			preferred := strings.HasPrefix(mode, "stalled")
			first, second := ip4, ip6
			if mode == "stalled IPv6" {
				first, second = ip6, ip4
			}
			alternateStarted := make(chan struct{})
			firstServer, roots := newTLSServerForHost(t, host, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				select {
				case <-r.Context().Done():
					return
				case <-alternateStarted:
				}
				time.Sleep(75 * time.Millisecond)
				if mode == "both gateways" {
					w.WriteHeader(504)
				} else {
					w.WriteHeader(206)
				}
				io.WriteString(w, "first")
			}))
			other, _ := newTLSServerForHost(t, host, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if preferred {
					w.WriteHeader(206)
				} else {
					w.WriteHeader(502)
				}
				io.WriteString(w, "alternate")
				close(alternateStarted)
			}))
			roots.AddCert(other.Certificate())
			base := newCoreTransport(nil, false)
			base.TLSClientConfig.RootCAs = roots
			var origin atomic.Int32
			base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
				switch addr {
				case host + ":443":
					origin.Add(1)
					return nil, &net.DNSError{Err: "offline", Name: host}
				case net.JoinHostPort(first, "443"):
					if preferred {
						<-ctx.Done()
						return nil, ctx.Err()
					}
					return (&net.Dialer{}).DialContext(ctx, network, firstServer.Listener.Addr().String())
				case net.JoinHostPort(second, "443"):
					if mode == "second dial fails" {
						close(alternateStarted)
						return nil, errors.New("offline")
					}
					return (&net.Dialer{}).DialContext(ctx, network, other.Listener.Addr().String())
				}
				return nil, errors.New("unexpected dial")
			}
			r := newDNSResolver(base)
			r.endpoints = []string{}
			seedResolverCache(r, host, "", ip4)
			expiry := time.Now().Add(time.Minute)
			r.cache[dnsCacheKey(ctx, host, "", "AAAA")] = dnsCacheEntry{[]string{ip6}, expiry}
			cdn := newCDNTransport(base, r)
			defer cdn.CloseIdleConnections()
			d := &Downloader{client: &http.Client{Transport: cdn}}
			req, _ := http.NewRequestWithContext(ctx, "GET", "https://"+host+"/seg", nil)
			key := cdn.routeKey(req)
			if preferred {
				cdn.preferred[key] = cdnRoute{first, expiry}
			}
			start := time.Now()
			res, err := d.doMediaRequest(req)
			if err != nil {
				t.Fatal(err)
			}
			body, err := io.ReadAll(res.Body)
			res.Body.Close()
			status, want, route := 206, "first", first
			if preferred {
				want, route = "alternate", second
			}
			if mode == "both gateways" {
				status, want, route = 502, "alternate", ""
			}
			if elapsed := time.Since(start); err != nil || elapsed > 1600*time.Millisecond || res.StatusCode != status || string(body) != want || cdn.preferred[key].address != route || preferred && origin.Load() != 0 {
				t.Fatalf("elapsed=%v status=%d body=%q origin dials=%d route=%v err=%v", elapsed, res.StatusCode, body, origin.Load(), cdn.preferred[key], err)
			}
		})
	}
}
