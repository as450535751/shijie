package core

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
)

const (
	originPoolLimit     = 64
	originFailureLimit  = 3
	originFailureWindow = time.Minute
)

type originPool struct {
	tcp                   *http.Transport
	lastUsed, lastFailure time.Time
	failures              int
}

type originTransport struct {
	base  *http.Transport
	mu    sync.Mutex
	sites map[string]*originPool
}

func newOriginTransport(base *http.Transport) *originTransport {
	return &originTransport{base: base, sites: make(map[string]*originPool)}
}

func originKey(req *http.Request) string {
	return req.URL.Scheme + "://" + strings.ToLower(req.URL.Host)
}

func (t *originTransport) pool(key string) *originPool {
	t.mu.Lock()
	defer t.mu.Unlock()
	p := t.sites[key]
	if p == nil {
		if len(t.sites) >= originPoolLimit {
			var oldest string
			for k, entry := range t.sites {
				if oldest == "" || entry.lastUsed.Before(t.sites[oldest].lastUsed) {
					oldest = k
				}
			}
			t.sites[oldest].tcp.CloseIdleConnections()
			delete(t.sites, oldest)
		}
		p = &originPool{tcp: t.base.Clone()}
		t.sites[key] = p
	}
	p.lastUsed = time.Now()
	return p
}

func (t *originTransport) send(req *http.Request) (*http.Response, error) {
	return t.pool(originKey(req)).tcp.RoundTrip(req)
}

func (t *originTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	return t.observe(req, t.send, nil)
}

func (t *originTransport) observe(req *http.Request, send networkRoundTrip, reset func(*http.Request)) (*http.Response, error) {
	key := originKey(req)
	p := t.pool(key)
	finish := func(err error) {
		if errors.Is(req.Context().Err(), context.Canceled) || errors.Is(err, context.Canceled) || errors.Is(err, errNetworkChanged) {
			return
		}
		if t.record(key, p, err != nil) {
			p.tcp.CloseIdleConnections()
			if reset != nil {
				reset(req)
			}
		}
	}
	res, err := send(req)
	switch {
	case err != nil:
		finish(err)
	case retryableGateway(res):
		finish(errors.New("上游网关不可用"))
	case res.Body == nil || res.Body == http.NoBody:
		finish(nil)
	default:
		res.Body = &originBody{ReadCloser: res.Body, finish: finish}
	}
	return res, err
}

func (t *originTransport) record(key string, p *originPool, failed bool) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.sites[key] != p {
		return false
	}
	if !failed {
		p.failures = 0
		return false
	}
	now := time.Now()
	if now.Sub(p.lastFailure) > originFailureWindow {
		p.failures = 0
	}
	p.failures++
	p.lastFailure = now
	if p.failures < originFailureLimit {
		return false
	}
	delete(t.sites, key)
	return true
}

type originBody struct {
	io.ReadCloser
	once   sync.Once
	finish func(error)
}

func (b *originBody) Read(data []byte) (int, error) {
	n, err := b.ReadCloser.Read(data)
	if err != nil {
		b.once.Do(func() {
			if err == io.EOF {
				b.finish(nil)
			} else {
				b.finish(err)
			}
		})
	}
	return n, err
}

func (b *originBody) Close() error {
	err := b.ReadCloser.Close()
	b.once.Do(func() { b.finish(err) })
	return err
}

func (t *originTransport) CloseIdleConnections() {
	t.mu.Lock()
	sites := t.sites
	t.sites = make(map[string]*originPool)
	t.mu.Unlock()
	for _, p := range sites {
		p.tcp.CloseIdleConnections()
	}
}

func (t *http3FallbackTransport) resetSite(req *http.Request) {
	host := strings.ToLower(strings.TrimSuffix(req.URL.Hostname(), "."))
	group := dnsGroup(req.Context(), host)
	key := strings.ToLower(req.URL.Host) + "|" + group
	t.mu.Lock()
	delete(t.failed, key)
	delete(t.advertised, key)
	pool := t.pools[key]
	idle := false
	if pool != nil {
		delete(t.pools, key)
		pool.retired = true
		idle = pool.active == 0
	}
	t.mu.Unlock()
	if idle {
		_ = pool.transport.Close()
	}
	if browser, ok := t.tcp.(*huangguoBrowserTransport); ok {
		prefix := originKey(req) + "|"
		browser.mu.Lock()
		for k, client := range browser.clients {
			if strings.HasPrefix(k, prefix) {
				client.CloseIdleConnections()
				delete(browser.clients, k)
			}
		}
		browser.mu.Unlock()
		browser.ech.reset(host)
	}
	cdn := t.cdn
	route := cdn.routeKey(req)
	cdn.mu.Lock()
	delete(cdn.preferred, route)
	delete(cdn.warmed, route)
	for k, pinned := range cdn.transports {
		if strings.HasPrefix(k, route+"|") {
			pinned.CloseIdleConnections()
			delete(cdn.transports, k)
		}
	}
	cdn.mu.Unlock()
	r := cdn.resolver
	r.mu.Lock()
	prefix := group + "|" + host + "|"
	for k := range r.cache {
		if strings.HasPrefix(k, prefix) {
			delete(r.cache, k)
		}
	}
	delete(r.echCache, group+"|"+host)
	r.mu.Unlock()
}
