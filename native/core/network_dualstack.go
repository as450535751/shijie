package core

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptrace"
	"net/netip"
	"strings"
	"sync/atomic"
	"time"
)

var errRouteSuperseded = errors.New("已选用其他可用地址")

func dialValidatedAddresses(ctx context.Context, network, port string, addresses []netip.Addr, dial func(context.Context, string, string) (net.Conn, error)) (net.Conn, error) {
	var first, alternate []netip.Addr
	for _, addr := range addresses {
		if network == "tcp4" && !addr.Is4() || network == "tcp6" && !addr.Is6() {
			continue
		}
		if len(first) == 0 || first[0].Is4() == addr.Is4() {
			first = append(first, addr)
		} else {
			alternate = append(alternate, addr)
		}
	}
	if len(first) == 0 {
		return nil, errors.New("没有匹配的公网地址")
	}
	ctx, cancel := context.WithTimeout(ctx, coreDialTimeout)
	defer cancel()
	serial := func(group []netip.Addr) (net.Conn, error) {
		var lastErr error
		for _, addr := range group {
			if err := ctx.Err(); err != nil {
				return nil, err
			}
			conn, err := dial(ctx, network, net.JoinHostPort(addr.String(), port))
			if err == nil {
				return conn, nil
			}
			lastErr = err
		}
		return nil, lastErr
	}
	if len(alternate) == 0 {
		return serial(first)
	}
	type outcome struct {
		conn net.Conn
		err  error
	}
	results := make(chan outcome)
	start := func(group []netip.Addr) {
		go func() {
			conn, err := serial(group)
			select {
			case results <- outcome{conn, err}:
			case <-ctx.Done():
				if conn != nil {
					_ = conn.Close()
				}
			}
		}()
	}
	start(first)
	deadline, _ := ctx.Deadline()
	delay := time.After(min(200*time.Millisecond, time.Until(deadline)/5))
	var failure error
	for {
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-delay:
			delay = nil
			start(alternate)
		case result := <-results:
			if result.err == nil {
				if ctx.Err() != nil {
					_ = result.conn.Close()
					return nil, ctx.Err()
				}
				return result.conn, nil
			}
			if failure != nil {
				return nil, result.err
			}
			failure = result.err
			if delay != nil {
				delay = nil
				start(alternate)
			}
		}
	}
}

func retryableGateway(res *http.Response) bool {
	switch res.StatusCode {
	case http.StatusBadGateway, http.StatusServiceUnavailable, http.StatusGatewayTimeout:
		return !strings.EqualFold(strings.TrimSpace(res.Header.Get("Cf-Mitigated")), "challenge") && retryAfter(res.Header, time.Now()) == 0
	}
	return false
}

func (transport *cdnTransport) tryPreferred(request *http.Request, key string, preferred cdnRoute, tried map[string]bool, generation uint64) (*http.Response, error) {
	limit := 4 * time.Second
	if deadline, ok := request.Context().Deadline(); ok {
		limit = min(limit, time.Until(deadline)/2)
	}
	ctx, cancel := context.WithTimeout(request.Context(), limit)
	defer cancel()
	f := fallbackRequest{transport: transport, request: request, key: key, generation: generation,
		tried: tried, safeRetry: true, batchSize: 1}
	res, err := f.raceFamilies(ctx, "", &fallbackLookup{}, &fallbackLookup{}, preferred)
	if res != nil || err != nil {
		return res, err
	}
	if f.stats.lastErr != nil {
		return nil, f.stats.lastErr
	}
	return nil, context.DeadlineExceeded
}

func (f *fallbackRequest) startLookup(ctx context.Context, subnet, kind string, limit time.Duration) <-chan fallbackLookup {
	result := make(chan fallbackLookup, 1)
	go func() {
		lookup, cancel := context.WithTimeout(ctx, limit)
		defer cancel()
		result <- f.lookup(lookup, subnet, kind)
	}()
	return result
}

type addressAttempt struct {
	route  cdnRoute
	cancel context.CancelCauseFunc
	res    *http.Response
	err    error
}

func (f *fallbackRequest) startAddress(route cdnRoute, limit time.Duration, connected *atomic.Bool, results chan<- *addressAttempt) *addressAttempt {
	ctx, cancel := context.WithCancelCause(f.request.Context())
	attempt := &addressAttempt{route: route, cancel: cancel}
	ctx = httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
		GotConn: func(httptrace.GotConnInfo) { connected.Store(true) },
	})
	request := f.request.Clone(ctx)
	go func() {
		attempt.res, attempt.err = boundedRoundTrip(request, limit, func(req *http.Request) (*http.Response, error) {
			return f.transport.roundTripAddress(req, f.key, route.address, f.generation)
		})
		select {
		case results <- attempt:
		case <-ctx.Done():
			if attempt.res != nil {
				_ = attempt.res.Body.Close()
			}
		}
	}()
	return attempt
}

func (f *fallbackRequest) tryDualStack(ctx context.Context, subnet string, v4, v6 *fallbackLookup) (*http.Response, error) {
	return f.raceFamilies(ctx, subnet, v4, v6, cdnRoute{})
}

func (f *fallbackRequest) raceFamilies(ctx context.Context, subnet string, v4, v6 *fallbackLookup, preferred cdnRoute) (*http.Response, error) {
	deadline, _ := ctx.Deadline()
	budget := time.Until(deadline)
	lookupCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	var dns4, dns6 <-chan fallbackLookup
	var start6, stagger <-chan time.Time
	var ready *fallbackLookup
	if preferred.address == "" {
		dns4 = f.startLookup(lookupCtx, subnet, "A", budget/2)
		start6 = time.After(min(50*time.Millisecond, budget/8))
	} else {
		ready = &fallbackLookup{entry: dnsCacheEntry{[]string{preferred.address}, preferred.expires}}
	}
	var connected atomic.Bool
	results := make(chan *addressAttempt)
	var attempts []*addressAttempt
	var winner, gateway *addressAttempt
	defer func() {
		for _, attempt := range attempts {
			if attempt != winner {
				attempt.cancel(errRouteSuperseded)
			}
		}
		if gateway != nil && gateway != winner {
			_ = gateway.res.Body.Close()
		}
	}()
	active := 0
	for winner == nil && f.active(ctx) {
		if ready != nil && (active == 0 || stagger == nil) {
			addresses := f.takeBatch(ctx, &ready.entry)
			if len(addresses) > 0 {
				limit := min(4*time.Second, time.Until(deadline))
				if len(attempts) == 0 {
					if preferred.address == "" {
						limit = min(limit, budget/2)
					}
					stagger = time.After(min(200*time.Millisecond, budget/5))
				}
				route := cdnRoute{addresses[0], ready.entry.expires}
				attempts = append(attempts, f.startAddress(route, limit, &connected, results))
				active++
			}
			ready = nil
		}
		if start6 != nil && dns4 == nil && active == 0 {
			start6 = nil
			limit := time.Until(deadline)
			if len(v4.entry.addresses) > 0 || v4.cached {
				limit = min(750*time.Millisecond, limit/3)
			}
			dns6 = f.startLookup(lookupCtx, subnet, "AAAA", limit)
		}
		if dns4 == nil && start6 == nil && dns6 == nil && active == 0 {
			break
		}
		select {
		case <-ctx.Done():
			continue
		case <-start6:
			start6 = nil
			dns6 = f.startLookup(lookupCtx, subnet, "AAAA", budget/2)
		case result := <-dns4:
			dns4, *v4, ready = nil, result, v4
			f.recordLookup(result)
		case result := <-dns6:
			dns6, *v6, ready = nil, result, v6
			f.recordLookup(result)
		case <-stagger:
			stagger = nil
			if active > 0 && len(attempts) == 1 && connected.Swap(false) {
				stagger = time.After(min(300*time.Millisecond, budget/5))
			} else if active > 0 && preferred.address != "" && len(attempts) == 1 {
				if strings.Contains(preferred.address, ":") {
					dns4 = f.startLookup(lookupCtx, subnet, "A", time.Until(deadline))
				} else {
					dns6 = f.startLookup(lookupCtx, subnet, "AAAA", time.Until(deadline))
				}
			}
		case attempt := <-results:
			active--
			f.stats.lastErr = attempt.err
			if attempt.err != nil {
				if f.request.Context().Err() != nil {
					return nil, f.request.Context().Err()
				}
				if attempt.route.address != preferred.address {
					f.transport.invalidateRoute(f.key, attempt.route.address, f.generation)
				}
				continue
			}
			if retryableGateway(attempt.res) {
				if gateway == nil {
					gateway = attempt
				} else {
					_ = attempt.res.Body.Close()
				}
				continue
			}
			winner = attempt
		}
	}
	if winner == nil {
		if gateway == nil || f.request.Context().Err() != nil || f.generation != f.transport.resolver.generation.Load() {
			return nil, nil
		}
		winner = gateway
	}
	if winner.res.StatusCode < 400 && winner.route.address != preferred.address {
		f.transport.rememberRoute(f.key, winner.route, f.generation)
	}
	winner.res.Request = f.request
	winner.res.Body = networkResponseBody{winner.res.Body, func() { winner.cancel(nil) }}
	return winner.res, nil
}
