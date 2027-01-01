package core

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptrace"
	"sync"
	"time"
)

type networkPhase struct {
	active  int
	started time.Time
	total   time.Duration
}

func (p *networkPhase) milliseconds(now time.Time) int64 {
	if p.started.IsZero() {
		return -1
	}
	elapsed := p.total
	if p.active > 0 {
		elapsed += now.Sub(p.started)
	}
	return elapsed.Milliseconds()
}

type networkTiming struct {
	mu                sync.Mutex
	dns, connect, tls networkPhase
	start, firstByte  time.Time
}

func (t *networkTiming) begin(p *networkPhase) {
	t.mu.Lock()
	if p.active == 0 {
		p.started = time.Now()
	}
	p.active++
	t.mu.Unlock()
}

func (t *networkTiming) end(p *networkPhase) {
	t.mu.Lock()
	if p.active > 0 {
		p.active--
		if p.active == 0 {
			p.total += time.Since(p.started)
		}
	}
	t.mu.Unlock()
}

func (t *networkTiming) trace() *httptrace.ClientTrace {
	return &httptrace.ClientTrace{
		DNSStart:          func(httptrace.DNSStartInfo) { t.begin(&t.dns) },
		DNSDone:           func(httptrace.DNSDoneInfo) { t.end(&t.dns) },
		ConnectStart:      func(string, string) { t.begin(&t.connect) },
		ConnectDone:       func(string, string, error) { t.end(&t.connect) },
		TLSHandshakeStart: func() { t.begin(&t.tls) },
		TLSHandshakeDone:  func(tls.ConnectionState, error) { t.end(&t.tls) },
		GotFirstResponseByte: func() {
			t.mu.Lock()
			t.firstByte = time.Now()
			t.mu.Unlock()
		},
	}
}

func (t *networkTiming) record(d *Downloader, kind string, queued time.Duration, response *http.Response, err error) {
	now := time.Now()
	elapsed := queued
	if !t.start.IsZero() {
		elapsed += now.Sub(t.start)
	}
	if d.diagnostics == nil || errors.Is(err, context.Canceled) || err == nil && elapsed < 500*time.Millisecond {
		return
	}
	event := diagnosticEvent{Event: "network.timing", Level: "info", ElapsedMS: elapsed.Milliseconds()}
	if response != nil {
		event.HTTPStatus = response.StatusCode
	}
	if err != nil {
		event.Level = "warning"
	}
	t.mu.Lock()
	firstByte := int64(-1)
	if !t.firstByte.IsZero() {
		firstByte = t.firstByte.Sub(t.start).Milliseconds()
	}
	event.Message = fmt.Sprintf("kind=%s queue_ms=%d dns_ms=%d connect_ms=%d tls_ms=%d ttfb_ms=%d",
		kind, queued.Milliseconds(), t.dns.milliseconds(now), t.connect.milliseconds(now), t.tls.milliseconds(now), firstByte)
	t.mu.Unlock()
	d.recordDiagnostic(event)
}

func (d *Downloader) waitForRequest(request *http.Request, kind string) (func(), time.Duration, error) {
	start := time.Now()
	release, err := d.limiter.acquire(request.Context(), request)
	queued := time.Since(start)
	if err != nil {
		new(networkTiming).record(d, kind, queued, nil, err)
	}
	return release, queued, err
}

func (d *Downloader) timedRequest(client *http.Client, request *http.Request, kind string, queued time.Duration) (*http.Response, error) {
	if d.diagnostics == nil {
		return client.Do(request)
	}
	timing := &networkTiming{start: time.Now()}
	scoped := request.WithContext(httptrace.WithClientTrace(request.Context(), timing.trace()))
	res, err := client.Do(scoped)
	timing.record(d, kind, queued, res, err)
	if res != nil && res.Request == scoped {
		res.Request = request
	}
	return res, err
}
