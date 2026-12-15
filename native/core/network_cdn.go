package core

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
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

const dnsGuardWindow = 30 * time.Second

type cdnTransport struct {
	base       *http.Transport
	resolver   *dnsResolver
	record     func(diagnosticEvent)
	mu         sync.Mutex
	transports map[string]*http.Transport
	preferred  map[string]cdnRoute
	lastGuard  map[string]time.Time
	generation uint64
	warmed     map[string]time.Time
}

func newCDNTransport(base *http.Transport, resolver *dnsResolver) *cdnTransport {
	return &cdnTransport{base: base, resolver: resolver, transports: map[string]*http.Transport{}, preferred: map[string]cdnRoute{}, lastGuard: map[string]time.Time{}}
}

func canRetryWithoutBody(request *http.Request) bool {
	return (request.Method == http.MethodGet || request.Method == http.MethodHead) &&
		(request.Body == nil || request.Body == http.NoBody)
}

func (transport *cdnTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	host := request.URL.Hostname()
	if !isPublicDNSName(host) || !canRetryWithoutBody(request) {
		return transport.roundTripWithFallback(request)
	}
	if transport.base.Proxy != nil {
		proxyURL, err := transport.base.Proxy(request)
		if err != nil {
			return nil, err
		}
		if proxyURL != nil {
			return transport.roundTripWithFallback(request)
		}
	}
	fastPath := request.URL.Scheme == "https" &&
		(protectedCDNHost(host) || request.Context().Value(nativeCoverNetworkKey{}) == true)
	routeKey := transport.routeKey(request)
	tried := map[string]bool{}
	if fastPath {
		transport.mu.Lock()
		preferred := transport.preferred[routeKey]
		transport.mu.Unlock()
		if preferred.address != "" && time.Now().Before(preferred.expires) {
			response, err := transport.roundTripAddress(request, routeKey, preferred.address)
			if err == nil || request.Context().Err() != nil {
				return response, err
			}
			tried[preferred.address] = true
			transport.invalidateRoute(routeKey, preferred.address)
		}
	}
	response, err := transport.base.RoundTrip(request)
	if err == nil || request.Context().Err() != nil || !transport.shouldGuard(request, err) {
		return response, err
	}
	subnets := []string{""}
	if fastPath {
		subnets = []string{dnsAlternateSubnet, ""}
	}
	return transport.roundTripResolved(request, routeKey, subnets, tried, err)
}

func (transport *cdnTransport) shouldGuard(request *http.Request, err error) bool {
	host := request.URL.Hostname()
	if !blockedHostLookup(request, err) && !dialFailure(err) {
		return false
	}
	transport.mu.Lock()
	defer transport.mu.Unlock()
	if last, ok := transport.lastGuard[host]; ok && time.Since(last) < dnsGuardWindow {
		return false
	}
	if len(transport.lastGuard) >= 256 {
		for expiredHost, last := range transport.lastGuard {
			if time.Since(last) >= dnsGuardWindow {
				delete(transport.lastGuard, expiredHost)
			}
		}
	}
	transport.lastGuard[host] = time.Now()
	return true
}

func (transport *cdnTransport) prewarm(tcp http.RoundTripper, source, origin string) {
	ctx, cancel := context.WithTimeout(withProxySource(context.Background(), source), 5*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodHead, origin, nil)
	if err != nil {
		return
	}
	key := transport.routeKey(request) + "|" + proxyGroup(source)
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
	transport.mu.Unlock()
	if transport.base.Proxy != nil {
		proxy, err := transport.base.Proxy(request)
		if err == nil && proxy == nil {
			go func() {
				dnsCtx, done := context.WithTimeout(withProxySource(context.Background(), source), 4*time.Second)
				defer done()
				_, _ = transport.resolver.lookupEntry(dnsCtx, request.URL.Hostname(), "")
			}()
		}
	}
	response, err := tcp.RoundTrip(request)
	if err == nil {
		_ = response.Body.Close()
	}
}

func (transport *cdnTransport) routeKey(request *http.Request) string {
	return request.URL.Host + "|" + dnsGroup(request.Context(), request.URL.Hostname())
}

func (transport *cdnTransport) invalidateRoute(routeKey, address string) {
	transport.mu.Lock()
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

func (transport *cdnTransport) roundTripResolved(request *http.Request, routeKey string, subnets []string, tried map[string]bool, lastErr error) (*http.Response, error) {
	transport.mu.Lock()
	generation := transport.generation
	transport.mu.Unlock()
	attempted := false
	hadLookupSuccess := false
	var lastLookupErr error
	for _, subnet := range subnets {
		entry, lookupErr := transport.resolver.lookupEntry(request.Context(), request.URL.Hostname(), subnet)
		if lookupErr != nil {
			if request.Context().Err() != nil {
				return nil, request.Context().Err()
			}
			lastLookupErr = lookupErr
			continue
		}
		hadLookupSuccess = true
		var addresses []string
		for _, address := range entry.addresses {
			if tried[address] || len(addresses) >= 4 {
				continue
			}
			tried[address] = true
			addresses = append(addresses, address)
		}
		for len(addresses) > 0 {
			attempted = true
			address := addresses[0]
			var response *http.Response
			var err error
			if len(addresses) > 1 && request.Method == http.MethodGet &&
				request.Context().Value(nativeCoverNetworkKey{}) == true {
				response, address, err = transport.raceCover(request, routeKey, addresses[:2])
				addresses = addresses[2:]
			} else {
				response, err = transport.roundTripAddress(request, routeKey, address)
				addresses = addresses[1:]
			}
			if err == nil {
				transport.mu.Lock()
				if generation == transport.generation && response.StatusCode < 400 {
					transport.preferred[routeKey] = cdnRoute{address: address, expires: entry.expires}
				}
				transport.mu.Unlock()
				transport.recordGuard(request, address)
				return response, nil
			}
			if request.Context().Err() != nil {
				return nil, request.Context().Err()
			}
			lastErr = err
		}
	}
	if !attempted {
		if !hadLookupSuccess && lastLookupErr != nil {
			return nil, fmt.Errorf("资源 %s 连接失败（备用 DNS 查询失败：%v）: %w", request.URL.Hostname(), PublicError(lastLookupErr), PublicError(lastErr))
		}
		return nil, fmt.Errorf("资源 %s 连接失败（备用 DNS 没有查到可再尝试的地址）: %w", request.URL.Hostname(), PublicError(lastErr))
	}
	return nil, fmt.Errorf("资源 %s 连接失败（已尝试备用 DNS 地址）: %w", request.URL.Hostname(), PublicError(lastErr))
}

type networkResponseBody struct {
	io.ReadCloser
	done func()
}

func (body networkResponseBody) Close() error {
	defer body.done()
	return body.ReadCloser.Close()
}

func (transport *cdnTransport) raceCover(request *http.Request, routeKey string, addresses []string) (*http.Response, string, error) {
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
			response, err := transport.roundTripAddress(request.WithContext(ctx), routeKey, address)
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
	for range addresses {
		select {
		case <-request.Context().Done():
			lastErr = request.Context().Err()
		case item := <-results:
			if item.err != nil {
				lastErr = item.err
				continue
			}
			for i, cancel := range cancellations {
				if i != item.index {
					cancel()
				}
			}
			item.response.Body = networkResponseBody{item.response.Body, cancellations[item.index]}
			return item.response, addresses[item.index], nil
		}
		break
	}
	for _, cancel := range cancellations {
		cancel()
	}
	return nil, "", lastErr
}

func (transport *cdnTransport) roundTripAddress(request *http.Request, routeKey, address string) (*http.Response, error) {
	pinned := transport.pinnedTransport(request.URL.Hostname(), routeKey, address)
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
	}
	response, err := pinned.RoundTrip(upstream)
	if response != nil {
		response.Request = request
	}
	return response, err
}

func (transport *cdnTransport) pinnedTransport(host, routeKey, address string) *http.Transport {
	transport.mu.Lock()
	defer transport.mu.Unlock()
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

func (transport *cdnTransport) roundTripWithFallback(request *http.Request) (*http.Response, error) {
	if !canFallbackToDoH(request) {
		response, err := transport.base.RoundTrip(request)
		if err != nil && shouldResetOnTransportError(request.Context(), err) {
			transport.base.CloseIdleConnections()
		}
		return response, err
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
	response, err := transport.base.RoundTrip(tracedRequest)
	if err == nil {
		if response != nil {
			response.Request = request
		}
		return response, nil
	}
	if shouldResetOnTransportError(request.Context(), err) {
		transport.base.CloseIdleConnections()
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
	return transport.roundTripResolved(request, transport.routeKey(request), []string{"", dnsAlternateSubnet}, tried, err)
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
	host := strings.TrimSuffix(request.URL.Hostname(), ".")
	if host == "" || net.ParseIP(host) != nil || strings.EqualFold(host, "localhost") || !strings.Contains(host, ".") {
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

func (transport *cdnTransport) closeIdleConnectionsOnly() {
	transport.base.CloseIdleConnections()
}

func (transport *cdnTransport) CloseIdleConnections() {
	transport.base.CloseIdleConnections()
	if transport.resolver != nil {
		transport.resolver.reset()
	}
	transport.mu.Lock()
	defer transport.mu.Unlock()
	for key, pinned := range transport.transports {
		pinned.CloseIdleConnections()
		delete(transport.transports, key)
	}
	transport.preferred = map[string]cdnRoute{}
	clear(transport.lastGuard)
	clear(transport.warmed)
	transport.generation++
}

func blockedHostLookup(request *http.Request, err error) bool {
	host := request.URL.Hostname()
	if net.ParseIP(host) != nil || strings.EqualFold(host, "localhost") {
		return false
	}
	if request.Body != nil && request.Body != http.NoBody && request.GetBody == nil {
		return false
	}
	var lookupErr *net.DNSError
	if errors.As(err, &lookupErr) {
		return lookupErr.IsNotFound
	}
	var dialErr *net.OpError
	if !errors.As(err, &dialErr) || dialErr.Op != "dial" {
		return false
	}
	address, ok := dialErr.Addr.(*net.TCPAddr)
	return ok && (address.IP.IsUnspecified() || address.IP.IsLoopback())
}

func dialFailure(err error) bool {
	var opErr *net.OpError
	return errors.As(err, &opErr) && opErr.Op == "dial"
}

func (transport *cdnTransport) recordGuard(request *http.Request, address string) {
	if transport.record == nil {
		return
	}
	transport.record(diagnosticEvent{Event: "network.dns_guard", Level: "info", Host: request.URL.Hostname(),
		Message: "备用 DNS 已解析并固定 IP：" + address})
}
