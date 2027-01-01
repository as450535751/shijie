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
	"syscall"
	"testing"
	"time"
)

func TestExplorationPrefetchSharesTwoSlotsAndLeavesOneForForeground(t *testing.T) {
	d := &Downloader{limiter: newRequestLimiter(3, 0)}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	background := context.WithValue(ctx, lowPriorityRequestKey{}, true)
	reserve := func(ctx context.Context, address string) func() {
		t.Helper()
		ticket, err := d.Reserve(ctx, address, "")
		if err != nil {
			t.Fatal(err)
		}
		release, ok := d.takeReservation(ticket)
		if !ok {
			t.Fatal("reservation expired")
		}
		return release
	}
	blocked := func(address string) {
		t.Helper()
		short, stop := context.WithTimeout(background, 20*time.Millisecond)
		defer stop()
		if _, err := d.Reserve(short, address, ""); !errors.Is(err, context.DeadlineExceeded) {
			t.Fatalf("expected blocked request for %s, got %v", address, err)
		}
	}
	defer reserve(background, "https://a.example.test/detail")()
	blocked("https://a.example.test/resolve")
	defer reserve(background, "https://b.example.test/detail")()
	blocked("https://c.example.test/detail")
	defer reserve(ctx, "https://c.example.test/detail")()
}

func TestCancelledReservationReleasesRequestSlot(t *testing.T) {
	d := &Downloader{limiter: newRequestLimiter(1, 0)}
	const address = "https://example.test/catalog"
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	ticket, err := d.Reserve(ctx, address, "")
	if err != nil {
		t.Fatal(err)
	}
	cancel()

	foreground, stop := context.WithTimeout(context.Background(), time.Second)
	defer stop()
	next, err := d.Reserve(foreground, address, "")
	if err != nil {
		t.Fatal(err)
	}
	if release, ok := d.takeReservation(next); ok {
		release()
	}
	if _, ok := d.takeReservation(ticket); ok {
		t.Fatal("cancelled ticket was still available")
	}
}

func TestSourceTransportFailuresPreserveCause(t *testing.T) {
	cases := []struct {
		err  error
		code string
	}{
		{&net.OpError{Op: "read", Net: "tcp", Err: syscall.ECONNRESET}, sourceResetCode},
		{&net.OpError{Op: "read", Net: "udp", Err: syscall.ECONNRESET}, "source_request_failed"},
		{io.ErrUnexpectedEOF, "source_connection_closed"},
		{net.ErrClosed, "source_connection_closed"},
		{&net.DNSError{Err: "no such host", IsNotFound: true}, "source_dns_error"},
		{context.DeadlineExceeded, "source_timeout"},
		{context.Canceled, "source_canceled"},
	}
	for _, tc := range cases {
		classified := classifyTransportFailure(fmt.Errorf("transport: %w", tc.err))
		if sourceErrorCode(classified) != tc.code || !errors.Is(classified, tc.err) {
			t.Errorf("%v: code=%q, error=%v", tc.err, sourceErrorCode(classified), classified)
		}
	}
}

func TestFetchTruncatedResponseKeepsStatusAndCause(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		w.Header().Set("Content-Length", "100")
		_, _ = io.WriteString(w, "partial")
	}))
	defer server.Close()
	d := Downloader{client: server.Client()}
	response, err := d.Fetch(context.Background(), HTTPRequest{URL: server.URL})
	if response.Status != http.StatusOK || http.Header(response.Header).Get("Content-Type") != "text/plain" ||
		response.Oversized || len(response.Body) > 0 || !errors.Is(err, io.ErrUnexpectedEOF) || sourceErrorCode(err) != "source_body_read" {
		t.Fatalf("response=%+v, error=%v", response, err)
	}
}

func TestFetchAcceptedJSONStatusStillObservesRetryAfter(t *testing.T) {
	var count atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		count.Add(1)
		w.Header().Set("Retry-After", "60")
		w.WriteHeader(http.StatusTooManyRequests)
		_, _ = io.WriteString(w, `{"wait":true}`)
	}))
	defer server.Close()
	d := Downloader{client: server.Client(), limiter: newRequestLimiter(1, 0)}
	request := HTTPRequest{URL: server.URL, AcceptJSONStatus: []int{http.StatusTooManyRequests}}
	response, err := d.Fetch(context.Background(), request)
	if err != nil || response.Status != http.StatusTooManyRequests {
		t.Fatalf("response=%+v, error=%v", response, err)
	}
	_, err = d.Fetch(context.Background(), request)
	var backoff *RequestBackoff
	if count.Load() != 1 || !errors.As(err, &backoff) || sourceErrorCode(err) != sourceRateLimitCode {
		t.Fatalf("count=%d, error=%v", count.Load(), err)
	}
}

func TestModuleSourceFailuresPreserveStatusAndOrigin(t *testing.T) {
	for _, tc := range []struct {
		name   string
		status int
		header string
		body   string
		code   string
	}{
		{"500 service error", 500, "", "<html>server error</html>", sourceServerCode},
		{"500 with challenge body", 500, "", "<html><script>window._cf_chl_opt = {}</script></html>", sourceChallengeCode},
		{"200 with challenge header", 200, "challenge", "<html>verify</html>", sourceChallengeCode},
		{"403 with no challenge", 403, "", "<html>forbidden</html>", sourceForbiddenCode},
		{"401 login", 401, "", "{}", "source_unauthenticated"},
		{"429 rate limit", 429, "", "{}", sourceRateLimitCode},
		{"JSON mentioning a marker", 200, "", `{"value":"_cf_chl_opt"}`, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Cf-Mitigated", tc.header)
				w.WriteHeader(tc.status)
				fmt.Fprint(w, tc.body)
			}))
			defer server.Close()
			d := &Downloader{client: server.Client(), limiter: newRequestLimiter(1, 0)}
			p := sessionTestProvider(t, d, "")
			var result string
			err := p.call(context.Background(), "run", &result, server.URL+"/test?secret=omitted", false, "", true)
			if tc.code == "" {
				if err != nil || result != tc.body {
					t.Fatalf("result=%q err=%v", result, err)
				}
				return
			}
			var failure sourceResponseError
			if !errors.As(err, &failure) || failure.code != tc.code || failure.status != tc.status || failure.origin != server.URL {
				t.Fatalf("failure=%+v original=%v", failure, err)
			}
			if strings.Contains(err.Error(), "secret=") {
				t.Fatal("error contains request query")
			}
		})
	}
}

func TestSourceBackoffAndNonIdempotentRequests(t *testing.T) {
	var count atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		count.Add(1)
		if r.URL.Path == "/backoff" {
			w.Header().Set("Retry-After", "60")
		}
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	defer server.Close()
	d := &Downloader{client: server.Client(), limiter: newRequestLimiter(1, 0)}
	ctx := context.Background()
	_, err := d.FetchText(ctx, TextRequest{URL: server.URL, Body: []byte("{}")})
	if count.Load() != 1 || sourceErrorCode(err) != sourceServerCode {
		t.Fatalf("POST count=%d, error=%v", count.Load(), err)
	}
	_, err = d.FetchText(ctx, TextRequest{URL: server.URL + "/backoff"})
	var backoff *RequestBackoff
	if count.Load() != 2 || !errors.As(err, &backoff) || backoff.code != sourceServerCode || time.Until(backoff.until) < 50*time.Second {
		t.Fatalf("GET count=%d, backoff=%v, error=%v", count.Load(), backoff, err)
	}
	if _, err = d.FetchText(ctx, TextRequest{URL: server.URL + "/backoff"}); count.Load() != 2 || !errors.As(err, &backoff) {
		t.Fatalf("blocked GET count=%d, backoff=%v, error=%v", count.Load(), backoff, err)
	}
}
