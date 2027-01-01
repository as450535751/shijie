package core

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/http3"
)

const (
	http3ConnectLimit = 250 * time.Millisecond
	tcpPreferenceTTL  = 10 * time.Second
)

type http3FallbackTransport struct {
	tcp        http.RoundTripper
	cdn        *cdnTransport
	mu         sync.Mutex
	pools      map[string]*http3Pool
	failed     map[string]time.Time
	advertised map[string]time.Time
	generation uint64
}

type http3Pool struct {
	transport *http3.Transport
	active    int
	retired   bool
	tcpUntil  time.Time
}

func newHTTP3Fallback(tcp http.RoundTripper, cdn *cdnTransport) *http3FallbackTransport {
	return &http3FallbackTransport{tcp: tcp, cdn: cdn, failed: map[string]time.Time{}, advertised: map[string]time.Time{}, pools: map[string]*http3Pool{}}
}

func (t *http3FallbackTransport) newQUIC() *http3Pool {
	return &http3Pool{transport: &http3.Transport{
		QUICConfig: &quic.Config{HandshakeIdleTimeout: 8 * time.Second, MaxIdleTimeout: 20 * time.Second},
		Dial:       t.dial,
	}}
}

func (t *http3FallbackTransport) dial(ctx context.Context, address string, config *tls.Config, options *quic.Config) (*quic.Conn, error) {
	ctx, cancel := context.WithTimeout(ctx, http3ConnectLimit)
	defer cancel()
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	entry, err := t.cdn.resolver.lookupEntry(ctx, host, "")
	if err != nil {
		return nil, err
	}
	// Retain the origin hostname for certificate and SNI verification.
	config = config.Clone()
	config.ServerName = host
	// The origin keeps the hostname for SNI; UDP cannot carry an HTTP CONNECT
	// authority, so IP pinning is safe here and every alternate address stays
	// within the same resolved origin.
	return quic.DialAddr(ctx, net.JoinHostPort(entry.addresses[0], port), config, options)
}

func (t *http3FallbackTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	return t.cdn.origins.observe(request, t.roundTrip, t.resetSite)
}

func (t *http3FallbackTransport) roundTrip(request *http.Request) (*http.Response, error) {
	host := request.URL.Hostname()
	if request.URL.Scheme != "https" || !isPublicDNSName(host) || !canRetryWithoutBody(request) {
		return t.tcp.RoundTrip(request)
	}
	tcp := t.tcp.RoundTrip
	if browser, ok := t.tcp.(*huangguoBrowserTransport); ok {
		source, manifest := browser.route(request)
		if source != "" || browser.echPreferred(request) {
			return browser.roundTrip(request, source, manifest)
		}
		tcp = func(req *http.Request) (*http.Response, error) {
			return browser.roundTrip(req, "", false)
		}
	}
	if t.cdn.base.Proxy != nil {
		generation := t.cdn.resolver.generation.Load()
		proxy, err := t.cdn.base.Proxy(request)
		if err != nil {
			return nil, err
		}
		tcp = t.cdn.withProxyDecision(request, generation, proxy, tcp)
		if proxy != nil {
			return tcp(request)
		}
	}
	group := dnsGroup(request.Context(), host)
	key := strings.ToLower(request.URL.Host) + "|" + group
	t.mu.Lock()
	now := time.Now()
	if now.Before(t.failed[key]) || !now.Before(t.advertised[key]) {
		generation := t.generation
		t.mu.Unlock()
		response, err := tcp(request)
		if err == nil {
			t.learnAltSvc(request, response, key, generation)
		}
		return response, err
	}

	pool, generation := t.pools[key], t.generation
	if pool == nil {
		if len(t.pools) >= originPoolLimit {
			for previous, old := range t.pools {
				if old.active == 0 {
					delete(t.pools, previous)
					_ = old.transport.Close()
					break
				}
			}
			if len(t.pools) >= originPoolLimit {
				t.mu.Unlock()
				return tcp(request)
			}
		}
		pool = t.newQUIC()
		t.pools[key] = pool
	}
	race := protocolRace{tcpFirst: now.Before(pool.tcpUntil)}
	pool.active++
	t.mu.Unlock()

	connectLimit, headerLimit := http3ConnectLimit, coreResponseHeaderTimeout
	if deadline, ok := request.Context().Deadline(); ok {
		remaining := time.Until(deadline)
		connectLimit = min(connectLimit, remaining/3)
		headerLimit = min(headerLimit, remaining-min(2*time.Second, remaining/2))
	}
	quicRequest := func(req *http.Request) (*http.Response, error) {
		t.mu.Lock()
		retired := pool.retired
		t.mu.Unlock()
		if retired {
			t.release(pool)
			return nil, errNetworkChanged
		}
		response, err := timedRoundTrip(req, connectLimit, headerLimit, pool.transport.RoundTrip)
		if err != nil {
			if req.Context().Err() == nil {
				t.markFailed(key, pool, err)
			} else if errors.Is(context.Cause(req.Context()), errRouteSuperseded) {
				pool.transport.CloseIdleConnections()
			}
			t.release(pool)
			return nil, err
		}
		response.Body = networkResponseBody{response.Body, sync.OnceFunc(func() { t.release(pool) })}
		return response, nil
	}
	response, err := race.roundTrip(request, connectLimit, quicRequest, tcp)
	if !race.quicStarted {
		t.release(pool)
	}
	if err != nil {
		return nil, err
	}
	if race.quicStarted && response.StatusCode >= 200 && response.StatusCode < 300 {
		t.mu.Lock()
		if !pool.retired {
			if !race.tcpWon {
				pool.tcpUntil = time.Time{}
			} else if !race.tcpFirst {
				pool.tcpUntil = time.Now().Add(tcpPreferenceTTL)
			}
		}
		t.mu.Unlock()
	}
	t.learnAltSvc(request, response, key, generation)
	return response, nil
}

func (t *http3FallbackTransport) markFailed(key string, pool *http3Pool, err error) {
	backoff := 10 * time.Minute
	if errors.Is(err, context.DeadlineExceeded) {
		backoff = 30 * time.Second
	}
	t.mu.Lock()
	if t.pools[key] == pool {
		if len(t.failed) >= 512 {
			clear(t.failed)
		}
		t.failed[key] = time.Now().Add(backoff)
	}
	t.mu.Unlock()
}

// Only use same-origin HTTP/3 advertisements. The dialer connects to the
// request origin, so advertisements for alternate hosts or ports are ignored.
func (t *http3FallbackTransport) learnAltSvc(req *http.Request, resp *http.Response, key string, generation uint64) {
	port := req.URL.Port()
	if port == "" {
		port = "443"
	}
	for _, header := range resp.Header.Values("Alt-Svc") {
		for _, alternative := range strings.Split(header, ",") {
			value := strings.TrimSpace(alternative)
			var ttl time.Duration
			if !strings.EqualFold(value, "clear") {
				fields := strings.Split(value, ";")
				protocol, address, ok := strings.Cut(strings.TrimSpace(fields[0]), "=")
				address = strings.TrimSpace(address)
				if !ok || strings.TrimSpace(protocol) != "h3" ||
					(address != strconv.Quote(":"+port) && address != strconv.Quote(req.URL.Hostname()+":"+port)) {
					continue
				}
				ttl = 24 * time.Hour
				for _, field := range fields[1:] {
					name, seconds, _ := strings.Cut(strings.TrimSpace(field), "=")
					if name == "ma" {
						if n, err := strconv.ParseUint(strings.Trim(seconds, "\""), 10, 32); err == nil {
							ttl = time.Duration(min(n, 7*86400)) * time.Second
						}
					}
				}
			}
			t.rememberAltSvc(key, generation, ttl)
			return
		}
	}
}

func (t *http3FallbackTransport) rememberAltSvc(key string, generation uint64, ttl time.Duration) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if generation != t.generation {
		return
	}
	if ttl == 0 {
		delete(t.advertised, key)
		return
	}
	if _, exists := t.advertised[key]; !exists && len(t.advertised) >= 512 {
		clear(t.advertised)
	}
	t.advertised[key] = time.Now().Add(ttl)
}

func (t *http3FallbackTransport) CloseIdleConnections() {
	t.mu.Lock()
	for _, pool := range t.pools {
		pool.transport.CloseIdleConnections()
	}
	t.mu.Unlock()
	closeIdlePool(t.tcp)
}

func (t *http3FallbackTransport) release(pool *http3Pool) {
	t.mu.Lock()
	pool.active--
	closePool := pool.retired && pool.active == 0
	t.mu.Unlock()
	if closePool {
		_ = pool.transport.Close()
	}
}

func (t *http3FallbackTransport) networkChanged() {
	t.mu.Lock()
	pools := t.pools
	var idle []*http3.Transport
	for _, pool := range pools {
		pool.retired = true
		if pool.active == 0 {
			idle = append(idle, pool.transport)
		}
	}
	t.pools = map[string]*http3Pool{}
	t.generation++
	clear(t.failed)
	clear(t.advertised)
	t.mu.Unlock()
	for _, transport := range idle {
		_ = transport.Close()
	}
	if closer, ok := t.tcp.(interface{ CloseIdleConnections() }); ok {
		closer.CloseIdleConnections()
	} else {
		t.cdn.CloseIdleConnections()
	}
}
