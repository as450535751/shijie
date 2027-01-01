package core

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptrace"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type cdnRoute struct {
	address string
	expires time.Time
}

type cdnTransport struct {
	base       *http.Transport
	origins    *originTransport
	resolver   *dnsResolver
	record     func(diagnosticEvent)
	mu         sync.Mutex
	transports map[string]*http.Transport
	preferred  map[string]cdnRoute
	warmed     map[string]time.Time
}

func newCDNTransport(base *http.Transport, resolver *dnsResolver) *cdnTransport {
	return &cdnTransport{base: base, origins: newOriginTransport(base), resolver: resolver, transports: map[string]*http.Transport{}, preferred: map[string]cdnRoute{}}
}

func canRetryWithoutBody(request *http.Request) bool {
	return (request.Method == http.MethodGet || request.Method == http.MethodHead) &&
		(request.Body == nil || request.Body == http.NoBody)
}

func (transport *cdnTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	generation := transport.resolver.generation.Load()
	if !canRetryWithoutBody(request) || !canFallbackToDoH(request) {
		return transport.roundTripWithFallback(request, generation)
	}
	if transport.base.Proxy == nil {
		return transport.roundTripDirect(request, generation)
	}
	proxy, err := transport.base.Proxy(request)
	if err != nil {
		return nil, err
	}
	send := transport.origins.send
	if proxy == nil {
		send = func(req *http.Request) (*http.Response, error) {
			return transport.roundTripDirect(req, generation)
		}
	}
	if decision := decidedProxy(request); decision != nil && decision.cdn == transport {
		return send(request)
	}
	return transport.withProxyDecision(request, generation, proxy, send)(request)
}

func (transport *cdnTransport) roundTripDirect(request *http.Request, generation uint64) (*http.Response, error) {
	host := request.URL.Hostname()
	fastPath := request.URL.Scheme == "https" &&
		(protectedCDNHost(host) || request.Context().Value(nativeCoverNetworkKey{}) == true)
	routeKey := transport.routeKey(request)
	tried := map[string]bool{}
	if fastPath || (request.URL.Scheme == "https" && request.Context().Value(mediaRequestKey{}) == true) {
		transport.mu.Lock()
		preferred := transport.preferred[routeKey]
		transport.mu.Unlock()
		if preferred.address != "" && time.Now().Before(preferred.expires) {
			response, err := transport.tryPreferred(request, routeKey, preferred, tried, generation)
			if err == nil && !retryableGateway(response) {
				return response, nil
			}
			if request.Context().Err() != nil || generation != transport.resolver.generation.Load() {
				if response != nil {
					_ = response.Body.Close()
				}
				if cause := request.Context().Err(); cause != nil {
					return nil, cause
				}
				return nil, errNetworkChanged
			}
			transport.invalidateRoute(routeKey, preferred.address, generation)
			if transport.record != nil {
				source, _ := request.Context().Value(proxySourceKey{}).(string)
				event := diagnosticEvent{Event: "network.preferred_failed", Level: "warning", Source: source,
					Message: "retry=hostname cause=" + nativeStreamError(err)}
				if response != nil {
					event.HTTPStatus = response.StatusCode
					event.Message = "retry=hostname cause=gateway"
				}
				transport.record(event)
			}
			if response != nil {
				retry, retryErr := transport.roundTripHostname(request, routeKey, tried, generation, fastPath)
				if retryErr != nil && request.Context().Err() == nil && generation == transport.resolver.generation.Load() {
					return response, nil
				}
				_ = response.Body.Close()
				return retry, retryErr
			}
		}
	}
	return transport.roundTripHostname(request, routeKey, tried, generation, fastPath)
}

func (transport *cdnTransport) roundTripHostname(request *http.Request, routeKey string, tried map[string]bool, generation uint64, fastPath bool) (*http.Response, error) {
	response, err := transport.origins.send(request)
	if err == nil || request.Context().Err() != nil || (!fastPath && !isPreConnectTransportError(err)) || transport.hasProxy(request) {
		return response, err
	}
	if ip := dialErrorIP(err); ip != "" {
		tried[ip] = true
	}
	subnets := []string{"", dnsAlternateSubnet}
	if fastPath {
		subnets = []string{dnsAlternateSubnet, ""}
	}
	return transport.roundTripResolved(request, routeKey, subnets, tried, err, generation)
}

func (transport *cdnTransport) prewarm(tcp http.RoundTripper, source, origin string) {
	ctx, cancel := context.WithTimeout(withProxySource(context.Background(), source), 5*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodHead, origin, nil)
	if err != nil {
		return
	}
	key := transport.routeKey(request)
	transport.mu.Lock()
	now := time.Now()
	if len(transport.warmed) >= 32 {
		for warmed, expires := range transport.warmed {
			if !now.Before(expires) {
				delete(transport.warmed, warmed)
			}
		}
	}
	if now.Before(transport.warmed[key]) || len(transport.warmed) >= 32 {
		transport.mu.Unlock()
		return
	}
	if transport.warmed == nil {
		transport.warmed = map[string]time.Time{}
	}
	transport.warmed[key] = time.Now().Add(time.Minute)
	generation := transport.resolver.generation.Load()
	transport.mu.Unlock()
	send := tcp.RoundTrip
	if transport.base.Proxy != nil {
		proxy, err := transport.base.Proxy(request)
		if err != nil || ctx.Err() != nil {
			return
		}
		send = transport.withProxyDecision(request, generation, proxy, send)
		if proxy == nil {
			go func() {
				dnsCtx, done := context.WithTimeout(withProxySource(context.Background(), source), 4*time.Second)
				defer done()
				_, _, _ = transport.resolver.lookup(dnsCtx, request.URL.Hostname(), "", "A", generation)
			}()
		}
	}
	response, err := send(request)
	if err == nil {
		_ = response.Body.Close()
	}
}

func (transport *cdnTransport) routeKey(request *http.Request) string {
	source, _ := request.Context().Value(proxySourceKey{}).(string)
	return ProviderMediaOrigin(request.URL) + "|" + proxyGroup(source)
}

func (transport *cdnTransport) invalidateRoute(routeKey, address string, generation uint64) {
	transport.mu.Lock()
	if generation != transport.resolver.generation.Load() {
		transport.mu.Unlock()
		return
	}
	if current, ok := transport.preferred[routeKey]; ok && current.address == address {
		delete(transport.preferred, routeKey)
	}
	key := routeKey + "|" + address
	pinned := transport.transports[key]
	delete(transport.transports, key)
	transport.mu.Unlock()
	if pinned != nil {
		pinned.CloseIdleConnections()
	}
}

type networkResponseBody struct {
	io.ReadCloser
	done func()
}

func (body networkResponseBody) Close() error {
	defer body.done()
	return body.ReadCloser.Close()
}

func (transport *cdnTransport) raceCover(request *http.Request, routeKey string, addresses []string, generation uint64) (*http.Response, string, error) {
	type result struct {
		response *http.Response
		index    int
		err      error
	}
	results := make(chan result)
	cancellations := make([]context.CancelFunc, len(addresses))
	for index, address := range addresses {
		ctx, cancel := context.WithCancel(request.Context())
		cancellations[index] = cancel
		go func() {
			if index > 0 {
				timer := time.NewTimer(150 * time.Millisecond)
				defer timer.Stop()
				select {
				case <-timer.C:
				case <-ctx.Done():
					return
				}
			}
			response, err := transport.roundTripAddress(request.WithContext(ctx), routeKey, address, generation)
			select {
			case results <- result{response, index, err}:
			case <-ctx.Done():
				if response != nil {
					_ = response.Body.Close()
				}
			}
		}()
	}
	var lastErr error
	var gateway *result
	winner := func(item result) (*http.Response, string, error) {
		for i, cancel := range cancellations {
			if i != item.index {
				cancel()
			}
		}
		if gateway != nil && gateway.index != item.index {
			_ = gateway.response.Body.Close()
		}
		item.response.Body = networkResponseBody{item.response.Body, cancellations[item.index]}
		return item.response, addresses[item.index], nil
	}
	for range addresses {
		select {
		case <-request.Context().Done():
			lastErr = request.Context().Err()
		case item := <-results:
			if item.err != nil {
				lastErr = item.err
				continue
			}
			if retryableGateway(item.response) {
				if gateway == nil {
					gateway = &item
				} else {
					_ = item.response.Body.Close()
				}
				continue
			}
			return winner(item)
		}
		break
	}
	if gateway != nil {
		if request.Context().Err() == nil {
			return winner(*gateway)
		}
		_ = gateway.response.Body.Close()
	}
	for _, cancel := range cancellations {
		cancel()
	}
	return nil, "", lastErr
}

func (transport *cdnTransport) roundTripAddress(request *http.Request, routeKey, address string, generation uint64) (*http.Response, error) {
	pinned := transport.pinnedTransport(request.URL.Hostname(), routeKey, address, generation)
	if pinned == nil {
		return nil, errNetworkChanged
	}
	upstream := request.Clone(request.Context())
	upstream.Host = request.Host
	if upstream.Host == "" {
		upstream.Host = request.URL.Host
	}
	upstream.URL.Host = address
	if request.Body != nil && request.Body != http.NoBody {
		body, err := request.GetBody()
		if err != nil {
			return nil, err
		}
		upstream.Body = body
	}
	if port := request.URL.Port(); port != "" {
		upstream.URL.Host = net.JoinHostPort(address, port)
	} else if strings.Contains(address, ":") {
		upstream.URL.Host = "[" + address + "]"
	}
	response, err := pinned.RoundTrip(upstream)
	if err != nil && errors.Is(context.Cause(request.Context()), errRouteSuperseded) {
		pinned.CloseIdleConnections()
	}
	if response != nil {
		response.Request = request
	}
	return response, err
}

func (transport *cdnTransport) pinnedTransport(host, routeKey, address string, generation uint64) *http.Transport {
	transport.mu.Lock()
	defer transport.mu.Unlock()
	if generation != transport.resolver.generation.Load() {
		return nil
	}
	key := routeKey + "|" + address
	if existing := transport.transports[key]; existing != nil {
		return existing
	}
	pinned := transport.base.Clone()
	if pinned.TLSClientConfig == nil {
		pinned.TLSClientConfig = &tls.Config{}
	}
	pinned.TLSClientConfig.ServerName = host
	pinned.Proxy = nil
	if len(transport.transports) >= 32 {
		for expiredKey, expiredTransport := range transport.transports {
			expiredTransport.CloseIdleConnections()
			delete(transport.transports, expiredKey)
			break
		}
	}
	transport.transports[key] = pinned
	return pinned
}

func (transport *cdnTransport) roundTripWithFallback(request *http.Request, generation uint64) (*http.Response, error) {
	if !canFallbackToDoH(request) {
		return transport.origins.send(request)
	}
	var gotConn atomic.Bool
	var preConnectFailed atomic.Bool
	var attemptedMu sync.Mutex
	attemptedIPs := map[string]bool{}
	trace := &httptrace.ClientTrace{
		GotConn: func(httptrace.GotConnInfo) {
			gotConn.Store(true)
		},
		DNSDone: func(info httptrace.DNSDoneInfo) {
			if info.Err != nil {
				preConnectFailed.Store(true)
			}
		},
		ConnectDone: func(_, addr string, err error) {
			if err != nil {
				preConnectFailed.Store(true)
			}
			if host, _, splitErr := net.SplitHostPort(addr); splitErr == nil {
				if ip := net.ParseIP(host); ip != nil {
					attemptedMu.Lock()
					attemptedIPs[ip.String()] = true
					attemptedMu.Unlock()
				}
			}
		},
		TLSHandshakeDone: func(_ tls.ConnectionState, err error) {
			if err != nil {
				preConnectFailed.Store(true)
			}
		},
	}
	tracedRequest := request.WithContext(httptrace.WithClientTrace(request.Context(), trace))
	response, err := transport.origins.send(tracedRequest)
	if err == nil {
		if response != nil {
			response.Request = request
		}
		return response, nil
	}
	if request.Context().Err() != nil || gotConn.Load() || (!preConnectFailed.Load() && !isPreConnectTransportError(err)) {
		return nil, err
	}
	if transport.hasProxy(request) {
		return nil, err
	}
	tried := map[string]bool{}
	attemptedMu.Lock()
	for ip := range attemptedIPs {
		tried[ip] = true
	}
	attemptedMu.Unlock()
	if ip := dialErrorIP(err); ip != "" {
		tried[ip] = true
	}
	return transport.roundTripResolved(request, transport.routeKey(request), []string{"", dnsAlternateSubnet}, tried, err, generation)
}

func (transport *cdnTransport) hasProxy(request *http.Request) bool {
	if transport.base.Proxy == nil {
		return false
	}
	proxyURL, proxyErr := transport.base.Proxy(request)
	return proxyErr != nil || proxyURL != nil
}

func canFallbackToDoH(request *http.Request) bool {
	if request.URL == nil || (request.URL.Scheme != "http" && request.URL.Scheme != "https") {
		return false
	}
	if !isPublicDNSName(request.URL.Hostname()) {
		return false
	}
	return request.Body == nil || request.Body == http.NoBody || request.GetBody != nil
}

func isPreConnectTransportError(err error) bool {
	var lookupErr *net.DNSError
	if errors.As(err, &lookupErr) {
		return true
	}
	var dialErr *net.OpError
	if errors.As(err, &dialErr) && dialErr.Op == "dial" {
		return true
	}
	var certVerifyErr *tls.CertificateVerificationError
	var recordHeaderErr tls.RecordHeaderError
	var alertErr tls.AlertError
	var hostnameErr x509.HostnameError
	var unknownAuthErr x509.UnknownAuthorityError
	var certInvalidErr x509.CertificateInvalidError
	return errors.As(err, &certVerifyErr) ||
		errors.As(err, &recordHeaderErr) ||
		errors.As(err, &alertErr) ||
		errors.As(err, &hostnameErr) ||
		errors.As(err, &unknownAuthErr) ||
		errors.As(err, &certInvalidErr)
}

func dialErrorIP(err error) string {
	var dialErr *net.OpError
	if !errors.As(err, &dialErr) || dialErr.Op != "dial" {
		return ""
	}
	address, ok := dialErr.Addr.(*net.TCPAddr)
	if !ok || address == nil || address.IP == nil {
		return ""
	}
	return address.IP.String()
}

type dnsNetworkState struct {
	Resolver map[string]dnsPersistEntry `json:"resolver"`
}

func loadNetworkDNSState(path string, resolver *dnsResolver) {
	data, err := os.ReadFile(path)
	if err != nil {
		return
	}
	var state dnsNetworkState
	if json.Unmarshal(data, &state) == nil {
		resolver.restore(state.Resolver)
	}
}

func saveNetworkDNSState(path string, resolver *dnsResolver) {
	data, err := json.Marshal(dnsNetworkState{Resolver: resolver.snapshot()})
	if err == nil {
		_ = nativeDownloadWrite(path, data)
	}
}

func (transport *cdnTransport) closeIdlePool() {
	transport.origins.CloseIdleConnections()
	transport.mu.Lock()
	defer transport.mu.Unlock()
	for _, pinned := range transport.transports {
		pinned.CloseIdleConnections()
	}
}

func (transport *cdnTransport) CloseIdleConnections() {
	transport.origins.CloseIdleConnections()
	transport.mu.Lock()
	defer transport.mu.Unlock()
	transport.resolver.reset()
	for key, pinned := range transport.transports {
		pinned.CloseIdleConnections()
		delete(transport.transports, key)
	}
	transport.preferred = map[string]cdnRoute{}
	clear(transport.warmed)
}
