package core

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptrace"
	"sync"
	"sync/atomic"
	"time"
)

const maxFallbackAttempts = 4

var errNetworkChanged = errors.New("网络已切换")

type fallbackStats struct {
	attempts, answers, duplicates, hits, queries, refreshes int
	lookupTime                                              time.Duration
	lookupErr, lastErr                                      error
	retried                                                 bool
}

func (stats *fallbackStats) event(initial, result error, elapsed time.Duration) diagnosticEvent {
	event := diagnosticEvent{Event: "network.fallback", Level: "info"}
	if stats.retried {
		event.Event = "network.hostname_retry"
	}
	if result != nil {
		event.Level = "warning"
	}
	event.Message = fmt.Sprintf("initial=%s queries=%d cache_hits=%d refreshes=%d dns_ms=%d answers=%d duplicates=%d attempts=%d lookup=%s fallback=%s result=%s elapsed_ms=%d",
		nativeStreamError(initial), stats.queries, stats.hits, stats.refreshes, stats.lookupTime.Milliseconds(), stats.answers, stats.duplicates, stats.attempts,
		nativeStreamError(stats.lookupErr), nativeStreamError(stats.lastErr), nativeStreamError(result), elapsed.Milliseconds())
	return event
}

type fallbackRequest struct {
	transport  *cdnTransport
	request    *http.Request
	key        string
	generation uint64
	tried      map[string]bool
	safeRetry  bool
	batchSize  int
	stats      fallbackStats
}

func (f *fallbackRequest) active(ctx context.Context) bool {
	return f.stats.attempts < maxFallbackAttempts && ctx.Err() == nil && f.generation == f.transport.resolver.generation.Load()
}

type fallbackLookup struct {
	entry   dnsCacheEntry
	cached  bool
	elapsed time.Duration
	err     error
}

func (f *fallbackRequest) lookup(ctx context.Context, subnet, kind string) fallbackLookup {
	before := time.Now()
	entry, cached, err := f.transport.resolver.lookup(ctx, f.request.URL.Hostname(), subnet, kind, f.generation)
	return fallbackLookup{entry, cached, time.Since(before), err}
}

func (f *fallbackRequest) recordLookup(result fallbackLookup) {
	f.stats.queries++
	f.stats.lookupTime += result.elapsed
	if result.cached {
		f.stats.hits++
	}
	if result.err != nil {
		f.stats.lookupErr = result.err
	}
	f.stats.answers += len(result.entry.addresses)
}

func (f *fallbackRequest) takeBatch(ctx context.Context, entry *dnsCacheEntry) []string {
	var addresses []string
	for len(entry.addresses) > 0 && len(addresses) < f.batchSize && f.active(ctx) {
		address := entry.addresses[0]
		entry.addresses = entry.addresses[1:]
		if f.tried[address] {
			f.stats.duplicates++
			continue
		}
		f.tried[address] = true
		addresses = append(addresses, address)
		f.stats.attempts++
	}
	return addresses
}

func (f *fallbackRequest) tryBatch(ctx context.Context, entry *dnsCacheEntry) (*http.Response, error) {
	addresses := f.takeBatch(ctx, entry)
	if len(addresses) == 0 {
		return nil, nil
	}
	var connected atomic.Bool
	candidate := f.request
	if !f.safeRetry {
		trace := &httptrace.ClientTrace{GotConn: func(httptrace.GotConnInfo) { connected.Store(true) }}
		candidate = candidate.WithContext(httptrace.WithClientTrace(candidate.Context(), trace))
	}
	deadline, _ := ctx.Deadline()
	remaining := time.Until(deadline)
	limit := min(4*time.Second, remaining)
	if f.stats.attempts == len(addresses) {
		limit = min(limit, remaining/2)
	}
	address := addresses[0]
	res, err := boundedRoundTrip(candidate, limit, func(r *http.Request) (*http.Response, error) {
		if len(addresses) == 1 {
			return f.transport.roundTripAddress(r, f.key, address, f.generation)
		}
		response, winner, err := f.transport.raceCover(r, f.key, addresses, f.generation)
		address = winner
		return response, err
	})
	f.stats.lastErr = err
	if err == nil {
		if res.StatusCode < 400 {
			f.transport.rememberRoute(f.key, cdnRoute{address, entry.expires}, f.generation)
		}
		res.Request = f.request
		return res, nil
	}
	if cause := f.request.Context().Err(); cause != nil {
		return nil, cause
	}
	for _, ip := range addresses {
		f.transport.invalidateRoute(f.key, ip, f.generation)
	}
	if !f.safeRetry && (connected.Load() || !isPreConnectTransportError(err)) {
		return nil, err
	}
	return nil, nil
}

func (f *fallbackRequest) trySequential(ctx context.Context, subnet string, v4, v6 *fallbackLookup) (*http.Response, error) {
	deadline, _ := ctx.Deadline()
	lookup4, cancel4 := context.WithTimeout(ctx, time.Until(deadline)/2)
	*v4 = f.lookup(lookup4, subnet, "A")
	cancel4()
	f.recordLookup(*v4)
	if res, err := f.tryBatch(ctx, &v4.entry); res != nil || err != nil {
		return res, err
	}
	if f.active(ctx) {
		limit := time.Until(deadline)
		if len(v4.entry.addresses) > 0 || v4.cached {
			limit = min(750*time.Millisecond, limit/3)
		}
		lookup6, cancel6 := context.WithTimeout(ctx, limit)
		*v6 = f.lookup(lookup6, subnet, "AAAA")
		cancel6()
		f.recordLookup(*v6)
	}
	return nil, nil
}

func (f *fallbackRequest) trySubnet(ctx context.Context, subnet string) (*http.Response, error) {
	var v4, v6 fallbackLookup
	first := f.trySequential
	if f.safeRetry && f.batchSize == 1 && f.stats.attempts == 0 {
		first = f.tryDualStack
	}
	if res, err := first(ctx, subnet, &v4, &v6); res != nil || err != nil {
		return res, err
	}
	for (len(v6.entry.addresses) > 0 || len(v4.entry.addresses) > 0) && f.active(ctx) {
		for _, entry := range []*dnsCacheEntry{&v6.entry, &v4.entry} {
			if res, err := f.tryBatch(ctx, entry); res != nil || err != nil {
				return res, err
			}
		}
	}
	if f.request.Context().Err() != nil || (!v4.cached && !v6.cached) {
		return nil, nil
	}
	host := f.request.URL.Hostname()
	if v4.cached {
		f.transport.resolver.discard(ctx, host, subnet, "A", v4.entry, f.generation)
	}
	if v6.cached {
		f.transport.resolver.discard(ctx, host, subnet, "AAAA", v6.entry, f.generation)
	}
	if !f.active(ctx) || f.stats.refreshes != 0 {
		return nil, nil
	}
	f.stats.refreshes++
	kind := "A"
	if !v4.cached {
		kind = "AAAA"
	}
	fresh := f.lookup(ctx, subnet, kind)
	f.recordLookup(fresh)
	for len(fresh.entry.addresses) > 0 && f.active(ctx) {
		if res, err := f.tryBatch(ctx, &fresh.entry); res != nil || err != nil {
			return res, err
		}
	}
	return nil, nil
}

func (transport *cdnTransport) roundTripResolved(request *http.Request, routeKey string, subnets []string, tried map[string]bool, initialErr error, generation uint64) (response *http.Response, err error) {
	started := time.Now()
	deadline := started.Add(10 * time.Second)
	if limit, ok := request.Context().Deadline(); ok && limit.Before(deadline) {
		deadline = limit
	}
	f := fallbackRequest{transport: transport, request: request, key: routeKey, generation: generation,
		tried: tried, safeRetry: canRetryWithoutBody(request) && canFallbackToDoH(request), batchSize: 1}
	budget := time.Until(deadline)
	if f.safeRetry {
		budget -= min(2*time.Second, budget/4)
		if request.Method == http.MethodGet && request.Context().Value(nativeCoverNetworkKey{}) == true {
			f.batchSize = 2
		}
	}
	ctx, cancel := context.WithTimeout(request.Context(), budget)
	defer cancel()
	host := request.URL.Hostname()
	if transport.record != nil {
		defer func() {
			if errors.Is(request.Context().Err(), context.Canceled) {
				return
			}
			event := f.stats.event(initialErr, err, time.Since(started))
			event.Source, _ = request.Context().Value(proxySourceKey{}).(string)
			if response != nil {
				event.HTTPStatus = response.StatusCode
			}
			transport.record(event)
		}()
	}
	for _, subnet := range subnets {
		if !f.active(ctx) {
			break
		}
		if res, err := f.trySubnet(ctx, subnet); res != nil || err != nil {
			return res, err
		}
	}
	if cause := request.Context().Err(); cause != nil {
		return nil, cause
	}
	if generation != transport.resolver.generation.Load() {
		return nil, errNetworkChanged
	}
	if f.stats.attempts == 0 {
		if f.stats.answers == 0 && f.stats.lookupErr != nil {
			return nil, fmt.Errorf("资源 %s 连接失败: %w（备用 DNS 查询失败：%v）", host, PublicError(initialErr), PublicError(f.stats.lookupErr))
		}
		return nil, fmt.Errorf("资源 %s 连接失败: %w（备用 DNS 没有查到可再尝试的地址）", host, PublicError(initialErr))
	}
	if f.safeRetry && time.Now().Before(deadline) {
		f.stats.retried = true
		res, retryErr := boundedRoundTrip(request, time.Until(deadline), transport.origins.send)
		if retryErr == nil {
			return res, nil
		}
		if cause := request.Context().Err(); cause != nil {
			return nil, cause
		}
		return nil, fmt.Errorf("资源 %s 连接失败: %w（已尝试备用 DNS 地址，原始域名重试失败）", host, PublicError(retryErr))
	}
	return nil, fmt.Errorf("资源 %s 连接失败: %w（已尝试备用 DNS 地址）", host, PublicError(f.stats.lastErr))
}

func (transport *cdnTransport) rememberRoute(key string, route cdnRoute, generation uint64) {
	transport.mu.Lock()
	defer transport.mu.Unlock()
	if generation != transport.resolver.generation.Load() {
		return
	}
	if _, exists := transport.preferred[key]; !exists && len(transport.preferred) >= 128 {
		for old := range transport.preferred {
			delete(transport.preferred, old)
			break
		}
	}
	transport.preferred[key] = route
}

func boundedRoundTrip(request *http.Request, limit time.Duration, send func(*http.Request) (*http.Response, error)) (*http.Response, error) {
	return timedRoundTrip(request, 0, limit, send)
}

func timedRoundTrip(request *http.Request, connectLimit, limit time.Duration, send func(*http.Request) (*http.Response, error)) (*http.Response, error) {
	if err := request.Context().Err(); err != nil {
		return nil, err
	}
	if limit <= 0 {
		return nil, context.DeadlineExceeded
	}
	ctx, cancel := context.WithCancelCause(request.Context())
	timer := time.AfterFunc(limit, func() { cancel(context.DeadlineExceeded) })
	var stopConnect func()
	if connectLimit > 0 && connectLimit < limit {
		connectTimer := time.AfterFunc(connectLimit, func() { cancel(context.DeadlineExceeded) })
		stopConnect = sync.OnceFunc(func() {
			if !connectTimer.Stop() {
				cancel(context.DeadlineExceeded)
			}
		})
		ctx = httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
			GotConn: func(info httptrace.GotConnInfo) {
				if isQUICConnection(info) {
					stopConnect()
				}
			},
		})
	}
	response, err := send(request.WithContext(ctx))
	if stopConnect != nil {
		stopConnect()
	}
	if !timer.Stop() {
		cancel(context.DeadlineExceeded)
	}
	if cause := context.Cause(ctx); cause != nil {
		if response != nil {
			_ = response.Body.Close()
		}
		return nil, cause
	}
	if err != nil {
		cancel(err)
		return nil, err
	}
	response.Request = request
	response.Body = networkResponseBody{response.Body, func() { cancel(nil) }}
	return response, nil
}
