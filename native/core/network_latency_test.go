package core

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/http/httptrace"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func TestCDNTransportEarlyIPv6(t *testing.T) {
	const host = "video.example.test"
	const ip = "2606:4700:4700::1111"
	for _, stall := range []string{"dns", "dial", "headers"} {
		t.Run(stall, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), 6*time.Second)
			defer cancel()
			stopped := make(chan struct{})
			slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				<-r.Context().Done()
				close(stopped)
			}))
			defer slow.Close()
			fast := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Host != host || r.Header.Get("Range") != "bytes=42-" {
					t.Errorf("host=%q range=%q", r.Host, r.Header.Get("Range"))
				}
				w.WriteHeader(http.StatusPartialContent)
				_, _ = io.WriteString(w, "segment")
			}))
			defer fast.Close()
			base := newCoreTransport(nil, false)
			base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
				switch addr {
				case host + ":80":
					return nil, &net.DNSError{Err: "offline", Name: host}
				case "1.1.1.1:80":
					if stall == "dial" {
						<-ctx.Done()
						close(stopped)
						return nil, ctx.Err()
					}
					return (&net.Dialer{}).DialContext(ctx, network, slow.Listener.Addr().String())
				case "[" + ip + "]:80":
					return (&net.Dialer{}).DialContext(ctx, network, fast.Listener.Addr().String())
				}
				return nil, errors.New("unexpected dial")
			}
			r := mockDNS(base, func(req *http.Request) string {
				if req.URL.Query().Get("type") == "AAAA" {
					return `{"Answer":[{"type":28,"TTL":60,"data":"2606:4700:4700::1111"}]}`
				}
				if stall == "dns" {
					<-req.Context().Done()
					close(stopped)
					return ""
				}
				return `{"Answer":[{"type":1,"TTL":60,"data":"1.1.1.1"}]}`
			})
			cdn := newCDNTransport(base, r)
			defer cdn.CloseIdleConnections()
			req, _ := http.NewRequestWithContext(ctx, "GET", "http://"+host+"/segment", nil)
			req.Header.Set("Range", "bytes=42-")
			start := time.Now()
			res, err := cdn.RoundTrip(req)
			if err != nil {
				t.Fatal(err)
			}
			defer res.Body.Close()
			body, err := io.ReadAll(res.Body)
			if elapsed := time.Since(start); elapsed > 1500*time.Millisecond || err != nil || string(body) != "segment" ||
				res.Request != req || cdn.preferred[cdn.routeKey(req)].address != ip {
				t.Fatalf("elapsed=%s body=%q err=%v routes=%v", elapsed, body, err, cdn.preferred)
			}
			select {
			case <-stopped:
			case <-time.After(time.Second):
				t.Fatal("losing request was not canceled")
			}
		})
	}
}

func TestCDNTransportDualStackKeepsFirstRequestAlive(t *testing.T) {
	const host = "media.example.test"
	for _, abort := range []bool{false, true} {
		t.Run(map[bool]string{true: "caller cancel", false: "alternate fails"}[abort], func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
			defer cancel()
			release := make(chan struct{})
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				select {
				case <-r.Context().Done():
					return
				case <-release:
					w.WriteHeader(204)
				}
			}))
			defer server.Close()
			var hosts, pins atomic.Int32
			base := newCoreTransport(nil, false)
			base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
				switch addr {
				case host + ":80":
					hosts.Add(1)
					return nil, &net.DNSError{Err: "offline", Name: host}
				case "1.1.1.1:80":
					pins.Add(1)
					return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
				case "[2606:4700:4700::1111]:80":
					pins.Add(1)
					if abort {
						cancel()
					} else {
						close(release)
					}
					return nil, errors.New("IPv6 unavailable")
				}
				return nil, errors.New("unexpected dial")
			}
			r := newDNSResolver(base)
			r.endpoints = []string{}
			seedResolverCache(r, host, "", "1.1.1.1")
			r.cache[dnsCacheKey(ctx, host, "", "AAAA")] = dnsCacheEntry{[]string{"2606:4700:4700::1111"}, time.Now().Add(time.Minute)}
			cdn := newCDNTransport(base, r)
			defer cdn.CloseIdleConnections()
			req, _ := http.NewRequestWithContext(ctx, "GET", "http://"+host+"/item", nil)
			res, err := cdn.RoundTrip(req)
			if res != nil {
				res.Body.Close()
			}
			if pins.Load() != 2 || hosts.Load() != 1 {
				t.Fatalf("pins=%d hosts=%d", pins.Load(), hosts.Load())
			}
			if abort {
				if !errors.Is(err, context.Canceled) || len(cdn.preferred) != 0 {
					t.Fatalf("caller cancellation returned %v, preferred=%v", err, cdn.preferred)
				}
			} else if err != nil || res.StatusCode != 204 || cdn.preferred[cdn.routeKey(req)].address != "1.1.1.1" {
				t.Fatalf("lost working IPv4 connection: %v, preferred=%v", err, cdn.preferred)
			}
		})
	}
}

func TestHTTP3ColdStartReservesTCPTime(t *testing.T) {
	for _, mode := range []string{"slow DNS", "late DNS", "slow DoH headers", "canceled"} {
		synctest.Test(t, func(t *testing.T) {
			base := newCoreTransport(nil, false)
			var dns, tcp atomic.Int32
			r := mockDNS(base, func(req *http.Request) string {
				dns.Add(1)
				if mode == "slow DoH headers" {
					if trace := httptrace.ContextClientTrace(req.Context()); trace != nil && trace.GotConn != nil {
						trace.GotConn(httptrace.GotConnInfo{})
					}
				}
				if mode == "late DNS" {
					time.Sleep(300 * time.Millisecond)
				} else {
					<-req.Context().Done()
				}
				return ""
			})
			network := newHTTP3Fallback(networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
				tcp.Add(1)
				if deadline, ok := req.Context().Deadline(); !ok || time.Until(deadline) < 115*time.Millisecond {
					t.Error("TCP was not started during the QUIC attempt")
				}
				return &http.Response{Request: req, StatusCode: 200, Body: http.NoBody}, nil
			}), newCDNTransport(base, r))
			defer network.networkChanged()
			network.advertised["media.example.test|mixed"] = time.Now().Add(time.Minute)
			ctx, cancel := context.WithTimeout(t.Context(), 150*time.Millisecond)
			defer cancel()
			if mode == "canceled" {
				time.AfterFunc(10*time.Millisecond, cancel)
			}
			req, _ := http.NewRequestWithContext(ctx, "GET", "https://media.example.test/video", nil)
			res, err := network.RoundTrip(req)
			if res != nil {
				res.Body.Close()
			}
			synctest.Wait()
			if mode == "canceled" {
				if !errors.Is(err, context.Canceled) || tcp.Load() != 0 || len(network.failed) != 0 {
					t.Fatalf("cancel: tcp=%d failed=%v err=%v", tcp.Load(), network.failed, err)
				}
			} else if err != nil || tcp.Load() != 1 || dns.Load() != 1 || res.StatusCode != 200 {
				t.Fatalf("dns=%d tcp=%d err=%v", dns.Load(), tcp.Load(), err)
			}
			if mode == "late DNS" {
				time.Sleep(300 * time.Millisecond)
				synctest.Wait()
				if network.pools["media.example.test|mixed"].active != 0 || len(network.failed) != 0 {
					t.Fatal("late DNS kept a request active or recorded a false failure")
				}
			}
		})
	}
}

type fakeQUICTraceConn struct{ net.Conn }

func (fakeQUICTraceConn) RemoteAddr() net.Addr { return &net.UDPAddr{} }

func TestHTTP3NetworkResetDuringDNS(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		base := newCoreTransport(nil, false)
		var dns, tcp atomic.Int32
		resolver := mockDNS(base, func(req *http.Request) string {
			dns.Add(1)
			<-req.Context().Done()
			return ""
		})
		network := newHTTP3Fallback(networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
			tcp.Add(1)
			return &http.Response{Request: req, StatusCode: 206, Body: http.NoBody}, nil
		}), newCDNTransport(base, resolver))
		defer network.networkChanged()
		const key = "media.example.test|mixed"
		network.advertised[key] = time.Now().Add(time.Minute)
		send := func() error {
			req, _ := http.NewRequestWithContext(t.Context(), "GET", "https://media.example.test/segment", nil)
			res, err := network.RoundTrip(req)
			if res != nil {
				res.Body.Close()
			}
			return err
		}
		start := time.Now()
		time.AfterFunc(20*time.Millisecond, network.networkChanged)
		if err := send(); !errors.Is(err, errNetworkChanged) || time.Since(start) != 20*time.Millisecond || tcp.Load() != 0 {
			t.Fatalf("old request: %v, elapsed=%s TCP=%d", err, time.Since(start), tcp.Load())
		}
		if err := send(); err != nil || tcp.Load() != 1 || dns.Load() != 1 {
			t.Fatalf("new request: %v, TCP=%d DNS=%d", err, tcp.Load(), dns.Load())
		}
	})
}

func TestHTTP3ProtocolRace(t *testing.T) {
	for _, mode := range []string{"reuse", "TCP first", "H3 first", "TCP gateway", "TCP error", "H3 error", "cancel both"} {
		t.Run(mode, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				ctx, cancel := context.WithTimeout(t.Context(), time.Second)
				defer cancel()
				req, _ := http.NewRequestWithContext(ctx, "GET", "https://media.example.test/segment", nil)
				start := time.Now()
				var tcpCalls atomic.Int32
				var winner context.Context
				makeResponse := func(r *http.Request, name string, status int) *http.Response {
					return &http.Response{Request: r, StatusCode: status, Body: io.NopCloser(strings.NewReader(name))}
				}
				quic := func(r *http.Request) (*http.Response, error) {
					switch mode {
					case "reuse":
						httptrace.ContextClientTrace(r.Context()).GotConn(httptrace.GotConnInfo{Reused: true, Conn: fakeQUICTraceConn{}})
					case "H3 error":
						return nil, io.ErrUnexpectedEOF
					case "TCP first", "cancel both":
						<-r.Context().Done()
						return nil, r.Context().Err()
					}
					time.Sleep(140 * time.Millisecond)
					winner = r.Context()
					return makeResponse(r, "quic", 206), nil
				}
				tcp := func(r *http.Request) (*http.Response, error) {
					tcpCalls.Add(1)
					if mode != "H3 error" && time.Since(start) != 75*time.Millisecond {
						t.Error("wrong stagger")
					}
					switch mode {
					case "cancel both":
						cancel()
						return nil, r.Context().Err()
					case "H3 first":
						<-r.Context().Done()
						return nil, r.Context().Err()
					case "TCP gateway":
						return makeResponse(r, "gateway", 502), nil
					case "TCP error":
						return nil, io.ErrUnexpectedEOF
					}
					winner = r.Context()
					return makeResponse(r, "tcp", 206), nil
				}
				res, err := new(protocolRace).roundTrip(req, http3ConnectLimit, quic, tcp)
				if mode == "cancel both" {
					if !errors.Is(err, context.Canceled) || res != nil {
						t.Fatalf("cancel: %v %v", res, err)
					}
					return
				}
				if err != nil {
					t.Fatal(err)
				}
				want := "quic"
				if mode == "TCP first" || mode == "H3 error" {
					want = "tcp"
				}
				body, readErr := io.ReadAll(res.Body)
				if string(body) != want || readErr != nil || res.Request != req || winner.Err() != nil || (tcpCalls.Load() == 0) != (mode == "reuse") {
					t.Fatalf("body=%q err=%v calls=%d", body, readErr, tcpCalls.Load())
				}
				res.Body.Close()
				if winner.Err() == nil {
					t.Error("winning response context leaked")
				}
			})
		})
	}
}

func TestHTTP3ConnectedButStalledStartsTCP(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, cancel := context.WithTimeout(t.Context(), time.Second)
		defer cancel()
		req, _ := http.NewRequestWithContext(ctx, "GET", "https://media.example.test/segment", nil)
		start := time.Now()
		var tcpStarted time.Duration
		quic := func(r *http.Request) (*http.Response, error) {
			trace := httptrace.ContextClientTrace(r.Context())
			if trace.GotFirstResponseByte != nil {
				trace.GotFirstResponseByte()
			}
			trace.GotConn(httptrace.GotConnInfo{Conn: fakeQUICTraceConn{}})
			<-r.Context().Done()
			return nil, r.Context().Err()
		}
		tcp := func(r *http.Request) (*http.Response, error) {
			tcpStarted = time.Since(start)
			return &http.Response{Request: r, StatusCode: http.StatusPartialContent, Body: http.NoBody}, nil
		}
		response, err := new(protocolRace).roundTrip(req, http3ConnectLimit, quic, tcp)
		if err != nil || response == nil || tcpStarted != 200*time.Millisecond {
			t.Fatalf("response=%v err=%v tcp_started=%s", response, err, tcpStarted)
		}
		response.Body.Close()
	})
}

func TestHTTP3ConsecutiveSegmentsAfterTCPWin(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		base := newCoreTransport(nil, false)
		var dns, tcp atomic.Int32
		resolver := mockDNS(base, func(r *http.Request) string {
			dns.Add(1)
			<-r.Context().Done()
			return ""
		})
		network := newHTTP3Fallback(networkTestRoundTrip(func(r *http.Request) (*http.Response, error) {
			tcp.Add(1)
			if r.Header.Get("Range") != "bytes=8-" {
				t.Error("lost range")
			}
			return &http.Response{Request: r, StatusCode: 206, Body: http.NoBody}, nil
		}), newCDNTransport(base, resolver))
		defer network.networkChanged()
		const key = "media.example.test|mixed"
		network.advertised[key] = time.Now().Add(time.Minute)
		fetch := func(method string) time.Duration {
			t.Helper()
			req, _ := http.NewRequestWithContext(t.Context(), method, "https://media.example.test/segment", nil)
			req.Header.Set("Range", "bytes=8-")
			start := time.Now()
			res, err := network.RoundTrip(req)
			if err != nil {
				t.Fatal(err)
			}
			res.Body.Close()
			synctest.Wait()
			if res.Request != req || res.StatusCode != 206 || network.pools[key].active != 0 {
				t.Fatal("invalid response or outstanding request")
			}
			return time.Since(start)
		}
		if elapsed := fetch("GET"); elapsed != 75*time.Millisecond {
			t.Fatalf("cold request took %v", elapsed)
		}
		for _, method := range []string{"GET", "HEAD", "GET", "GET", "GET"} {
			if elapsed := fetch(method); elapsed != 0 {
				t.Errorf("repeated %s stalled for %v", method, elapsed)
			}
		}
		if tcp.Load() != 6 || dns.Load() != 1 {
			t.Fatalf("TCP=%d DNS=%d", tcp.Load(), dns.Load())
		}
		time.Sleep(10 * time.Second)
		if elapsed := fetch("GET"); elapsed != 75*time.Millisecond || dns.Load() != 2 {
			t.Fatalf("QUIC was not retried: elapsed=%s DNS=%d", elapsed, dns.Load())
		}
	})
}

func TestHTTP3ChallengeDoesNotStartSecondRequest(t *testing.T) {
	req, _ := http.NewRequestWithContext(t.Context(), "GET", "https://media.example.test/segment", nil)
	quic := func(r *http.Request) (*http.Response, error) {
		return &http.Response{Request: r, StatusCode: 503, Header: http.Header{"Cf-Mitigated": {"challenge"}}, Body: http.NoBody}, nil
	}
	tcp := func(*http.Request) (*http.Response, error) {
		t.Error("retried a challenge")
		return nil, io.ErrUnexpectedEOF
	}
	res, err := new(protocolRace).roundTrip(req, http3ConnectLimit, quic, tcp)
	if err != nil || res.StatusCode != 503 {
		t.Fatalf("wrong challenge response: %v %v", res, err)
	}
	res.Body.Close()
}

func TestHTTP3RecoversDuringTCPPreference(t *testing.T) {
	for _, mode := range []string{"stall", "gateway", "error", "retry after", "cancel"} {
		t.Run(mode, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				ctx, cancel := context.WithCancel(t.Context())
				defer cancel()
				req, _ := http.NewRequestWithContext(ctx, "GET", "https://media.example.test/segment", nil)
				race := protocolRace{tcpFirst: true}
				start := time.Now()
				quic := func(r *http.Request) (*http.Response, error) {
					return &http.Response{Request: r, StatusCode: 206, Body: http.NoBody}, nil
				}
				tcp := func(r *http.Request) (*http.Response, error) {
					switch mode {
					case "stall":
						<-r.Context().Done()
						return nil, r.Context().Err()
					case "error":
						return nil, io.ErrUnexpectedEOF
					case "cancel":
						cancel()
						return nil, r.Context().Err()
					}
					header := http.Header{}
					if mode == "retry after" {
						header.Set("Retry-After", "60")
					}
					return &http.Response{Request: r, StatusCode: 503, Header: header, Body: http.NoBody}, nil
				}
				res, err := race.roundTrip(req, http3ConnectLimit, quic, tcp)
				if res != nil {
					res.Body.Close()
				}
				if mode == "cancel" {
					if !errors.Is(err, context.Canceled) || race.quicStarted || res != nil {
						t.Fatalf("cancel: race=%+v err=%v", race, err)
					}
					return
				}
				var delay time.Duration
				if mode == "stall" {
					delay = http3ConnectLimit
				}
				wantTCP := mode == "retry after"
				if err != nil || time.Since(start) != delay || race.tcpWon != wantTCP || race.quicStarted == wantTCP ||
					(wantTCP && res.StatusCode != 503) || (!wantTCP && res.StatusCode != 206) {
					t.Fatalf("elapsed=%v race=%+v response=%v error=%v", time.Since(start), race, res, err)
				}
			})
		})
	}
}

func TestTimedRoundTripSeparatesConnectAndHeaderLimits(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		req, _ := http.NewRequestWithContext(t.Context(), "GET", "https://video.example.test/", nil)
		const connectLimit, headerLimit = 250 * time.Millisecond, time.Second
		for _, connected := range []bool{false, true} {
			start := time.Now()
			_, err := timedRoundTrip(req, connectLimit, headerLimit, func(r *http.Request) (*http.Response, error) {
				trace := httptrace.ContextClientTrace(r.Context())
				trace.GotConn(httptrace.GotConnInfo{})
				if connected {
					trace.GotConn(httptrace.GotConnInfo{Conn: fakeQUICTraceConn{}})
				}
				<-r.Context().Done()
				return nil, r.Context().Err()
			})
			want := connectLimit
			if connected {
				want = headerLimit
			}
			if elapsed := time.Since(start); !errors.Is(err, context.DeadlineExceeded) || elapsed != want {
				t.Fatalf("connected=%t elapsed=%s err=%v", connected, elapsed, err)
			}
		}
		var stream context.Context
		res, err := timedRoundTrip(req, connectLimit, headerLimit, func(r *http.Request) (*http.Response, error) {
			stream = r.Context()
			httptrace.ContextClientTrace(stream).GotConn(httptrace.GotConnInfo{Conn: fakeQUICTraceConn{}})
			time.Sleep(2 * connectLimit)
			return &http.Response{StatusCode: 200, Body: http.NoBody}, nil
		})
		if err != nil {
			t.Fatal(err)
		}
		time.Sleep(2 * headerLimit)
		if stream.Err() != nil || res.Request != req {
			t.Fatal("timers canceled active response body")
		}
		res.Body.Close()
		if stream.Err() == nil {
			t.Fatal("stream context leaked")
		}
	})
}

func TestFetchTextUsesOneDeadline(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		start := time.Now()
		calls := 0
		d := &Downloader{cfg: DefaultConfig(), limiter: newRequestLimiter(1, 0)}
		d.client = &http.Client{Transport: networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
			calls++
			if calls == 1 {
				time.Sleep(ProviderTimeout - time.Second)
				return nil, io.ErrUnexpectedEOF
			}
			<-req.Context().Done()
			return nil, req.Context().Err()
		})}
		_, err := d.FetchText(t.Context(), TextRequest{URL: "https://catalog.example.test/"})
		if calls != 2 || !errors.Is(err, context.DeadlineExceeded) || time.Since(start) != ProviderTimeout {
			t.Fatalf("calls=%d elapsed=%s err=%v", calls, time.Since(start), err)
		}
	})
}

func TestFetchTextRetryBudget(t *testing.T) {
	for _, tc := range []struct {
		name       string
		status     int
		retryAfter string
		post       bool
		wantCalls  int
	}{
		{"reset", 0, "", false, 2},
		{"timeout", 408, "", false, 2},
		{"temporary unavailable", 503, "", false, 2},
		{"retry after", 503, "60", false, 1},
		{"retry after timeout", 408, "2", false, 1},
		{"rate limited", 429, "", false, 1},
		{"not found", 404, "", false, 1},
		{"POST", 0, "", true, 1},
		{"canceled", 0, "", false, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				start := time.Now()
				ctx, cancel := context.WithTimeout(t.Context(), time.Second)
				defer cancel()
				if tc.name == "canceled" {
					time.AfterFunc(20*time.Millisecond, cancel)
				}
				calls := 0
				d := &Downloader{cfg: DefaultConfig(), limiter: newRequestLimiter(1, 0)}
				d.client = &http.Client{Transport: networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
					calls++
					status := 200
					header := http.Header{}
					if calls == 1 {
						if tc.status == 0 {
							return nil, io.ErrUnexpectedEOF
						}
						status = tc.status
						header.Set("Retry-After", tc.retryAfter)
					}
					return &http.Response{Request: req, StatusCode: status, Header: header, Body: io.NopCloser(strings.NewReader("ok"))}, nil
				})}
				input := TextRequest{URL: "https://catalog.example.test/text"}
				if tc.post {
					input.Body = []byte("{}")
				}
				out, err := d.FetchText(ctx, input)
				elapsed := time.Since(start)
				if calls != tc.wantCalls || elapsed > 500*time.Millisecond ||
					tc.wantCalls == 2 && (err != nil || out.Body != "ok" || elapsed == 0) ||
					tc.wantCalls == 1 && err == nil || tc.name == "canceled" && !errors.Is(err, context.Canceled) {
					t.Fatalf("calls=%d elapsed=%s body=%q err=%v", calls, elapsed, out.Body, err)
				}
			})
		})
	}
}
