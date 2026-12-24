package core

import (
	"crypto/tls"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"

	fhttp "github.com/bogdanfinn/fhttp"
	tlsclient "github.com/bogdanfinn/tls-client"
	"github.com/bogdanfinn/tls-client/profiles"
)

const huangguoBrowserProfile = "Chrome 150"

type browserHTTPClient interface {
	Do(*fhttp.Request) (*fhttp.Response, error)
	CloseIdleConnections()
}

type huangguoBrowserTransport struct {
	base      http.RoundTripper
	router    *proxyRouter
	baseURL   func(string) string
	provider  func(string) (Provider, bool)
	insecure  bool
	record    func(diagnosticEvent)
	ech       *echTransport
	mu        sync.Mutex
	clients   map[string]browserHTTPClient
	newClient func(string, bool) (browserHTTPClient, error)
}

func newHuangguoBrowserTransport(base http.RoundTripper, downloader *Downloader) *huangguoBrowserTransport {
	transport := &huangguoBrowserTransport{
		base: base, router: downloader.proxyRouter, baseURL: downloader.providerBaseURL,
		provider: downloader.provider, insecure: downloader.cfg.InsecureTLS, record: downloader.recordDiagnostic,
		clients: make(map[string]browserHTTPClient),
	}
	if cdn, ok := base.(*cdnTransport); ok && cdn.resolver != nil {
		transport.ech = newECHTransport(cdn.resolver, downloader.cfg.InsecureTLS)
		if cdn.base != nil && cdn.base.TLSClientConfig != nil {
			transport.ech.rootCAs = cdn.base.TLSClientConfig.RootCAs
		}
	}
	transport.newClient = transport.createClient
	return transport
}

func (transport *huangguoBrowserTransport) matches(request *http.Request) bool {
	source, _ := transport.route(request)
	return source != ""
}

func (transport *huangguoBrowserTransport) route(request *http.Request) (source string, manifestHost bool) {
	address := request.URL
	if !canRetryWithoutBody(request) || address.Scheme != "http" && address.Scheme != "https" {
		return "", false
	}
	if source := transport.source(address); source != "" {
		return source, false
	}
	if address.Scheme != "https" || address.User != nil || !isPublicDNSName(address.Hostname()) {
		return "", false
	}
	source, _ = request.Context().Value(proxySourceKey{}).(string)
	if descriptor, ok := registeredDescriptor(source); !ok || !descriptor.BrowserFingerprint {
		return "", false
	}
	provider, _ := transport.provider(source)
	module, ok := provider.(*jsProvider)
	if !ok || module.module.manifest.ID != source || !module.module.manifest.BrowserFingerprint || !module.module.allowsHost(address.Hostname()) {
		return "", false
	}
	return source, true
}

func (transport *huangguoBrowserTransport) source(address *url.URL) string {
	host, hostname := strings.ToLower(address.Host), strings.ToLower(address.Hostname())
	for _, descriptor := range registeredDescriptors() {
		if !descriptor.BrowserFingerprint {
			continue
		}
		names := descriptor.Aliases
		if configured, err := url.Parse(transport.baseURL(descriptor.ID)); err == nil && configured.Host != "" {
			names = append([]string{configured.Host}, names...)
		}
		for _, name := range names {
			if name = strings.ToLower(name); name == host || name == hostname {
				return descriptor.ID
			}
		}
		if descriptor.MatchesHost != nil && descriptor.MatchesHost(hostname) {
			return descriptor.ID
		}
	}
	return ""
}

func (transport *huangguoBrowserTransport) createClient(proxy string, ownCookies bool) (browserHTTPClient, error) {
	idleTimeout := coreIdleConnTimeout
	dialer := net.Dialer{Timeout: coreDialTimeout, KeepAlive: coreDialKeepAlive}
	options := []tlsclient.HttpClientOption{
		tlsclient.WithClientProfile(profiles.Chrome_150),
		tlsclient.WithRandomTLSExtensionOrder(),
		tlsclient.WithNotFollowRedirects(),
		tlsclient.WithTimeoutSeconds(30),
		tlsclient.WithTransportOptions(&tlsclient.TransportOptions{
			IdleConnTimeout: &idleTimeout, MaxIdleConns: 8, MaxIdleConnsPerHost: 4,
			MaxResponseHeaderBytes: 1 << 20,
		}),
	}
	if proxy == "" {
		options = append(options, tlsclient.WithProtocolRacing())
	} else {
		options = append(options, tlsclient.WithDisableHttp3(), tlsclient.WithProxyUrl(proxy), tlsclient.WithDialer(dialer))
	}
	if !ownCookies {
		options = append(options, tlsclient.WithCookieJar(tlsclient.NewCookieJar()))
	}
	if transport.insecure {
		options = append(options, tlsclient.WithInsecureSkipVerify())
	}
	return tlsclient.NewHttpClient(tlsclient.NewNoopLogger(), options...)
}

func (transport *huangguoBrowserTransport) client(request *http.Request, ownCookies bool) (browserHTTPClient, error) {
	transport.mu.Lock()
	defer transport.mu.Unlock()
	proxy, err := transport.router.proxy(request)
	if err != nil {
		return nil, err
	}
	proxyURL := ""
	if proxy != nil {
		proxyURL = proxy.String()
	}
	key := request.URL.Scheme + "://" + strings.ToLower(request.URL.Host) + "|" + proxyURL
	if ownCookies {
		key += "|request-cookies"
	}
	if client := transport.clients[key]; client != nil {
		return client, nil
	}
	client, err := transport.newClient(proxyURL, ownCookies)
	if err != nil {
		return nil, err
	}
	if len(transport.clients) >= 8 {
		for key, old := range transport.clients {
			old.CloseIdleConnections()
			delete(transport.clients, key)
			break
		}
	}
	transport.clients[key] = client
	return client, nil
}

func huangguoBrowserHeaders(request *http.Request) fhttp.Header {
	headers := fhttp.Header{
		"sec-ch-ua":                 {`"Chromium";v="150", "Google Chrome";v="150", "Not_A Brand";v="24"`},
		"sec-ch-ua-mobile":          {"?0"},
		"sec-ch-ua-platform":        {`"macOS"`},
		"upgrade-insecure-requests": {"1"},
		"user-agent":                {"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36"},
		"accept":                    {"text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8"},
		"sec-fetch-site":            {"same-origin"},
		"sec-fetch-mode":            {"navigate"},
		"sec-fetch-user":            {"?1"},
		"sec-fetch-dest":            {"document"},
		"accept-language":           {"zh-CN,zh;q=0.9"},
		fhttp.HeaderOrderKey:        {"sec-ch-ua", "sec-ch-ua-mobile", "sec-ch-ua-platform", "upgrade-insecure-requests", "user-agent", "accept", "sec-fetch-site", "sec-fetch-mode", "sec-fetch-user", "sec-fetch-dest", "referer", "accept-encoding", "accept-language", "cookie"},
	}
	if mode := request.Header.Get("Sec-Fetch-Mode"); mode != "" && mode != "navigate" {
		headers["accept"] = []string{FirstNonEmpty(request.Header.Get("Accept"), "*/*")}
		headers["sec-fetch-mode"] = []string{mode}
		headers["sec-fetch-dest"] = []string{FirstNonEmpty(request.Header.Get("Sec-Fetch-Dest"), "empty")}
		delete(headers, "upgrade-insecure-requests")
		delete(headers, "sec-fetch-user")
	}
	for key, values := range request.Header {
		lower := strings.ToLower(key)
		if _, fixed := headers[lower]; fixed || lower == "host" || lower == "connection" {
			continue
		}
		switch lower {
		case "accept-encoding", "range", "if-range":
			lower = http.CanonicalHeaderKey(lower)
		}
		headers[lower] = append([]string(nil), values...)
	}
	if referer := request.Header.Get("Referer"); referer == "" {
		headers["sec-fetch-site"] = []string{"none"}
	} else if parsed, err := url.Parse(referer); err == nil && !strings.EqualFold(parsed.Host, request.URL.Host) {
		headers["sec-fetch-site"] = []string{"cross-site"}
	}
	return headers
}

func standardBrowserHeaders(headers fhttp.Header) http.Header {
	result := make(http.Header, len(headers))
	for key, values := range headers {
		if key == fhttp.HeaderOrderKey || key == fhttp.PHeaderOrderKey {
			continue
		}
		result[http.CanonicalHeaderKey(key)] = append([]string(nil), values...)
	}
	return result
}

func (transport *huangguoBrowserTransport) echPreferred(request *http.Request) bool {
	return transport.ech != nil && request != nil && request.URL != nil && request.URL.Scheme == "https" &&
		transport.ech.isPreferred(request.URL.Hostname())
}

func (transport *huangguoBrowserTransport) echAllowed(request *http.Request) bool {
	if transport.ech == nil || request == nil || request.URL == nil || request.URL.Scheme != "https" ||
		!isPublicDNSName(request.URL.Hostname()) || !canRetryWithoutBody(request) {
		return false
	}
	if transport.router != nil {
		proxy, err := transport.router.proxy(request)
		if err != nil || proxy != nil {
			return false
		}
	}
	return true
}

func (transport *huangguoBrowserTransport) tryECH(request *http.Request, headers fhttp.Header, source string, fallback bool) (*http.Response, bool) {
	if !transport.echAllowed(request) {
		return nil, false
	}
	if fallback {
		if !transport.ech.allowFallback(request.URL.Hostname()) {
			return nil, false
		}
	}
	retry := request.Clone(request.Context())
	if headers != nil {
		retry.Header = standardBrowserHeaders(headers)
	} else {
		retry.Header = request.Header.Clone()
	}
	response, err := transport.ech.RoundTrip(retry)
	if err == nil && response != nil {
		response.Request = request
		wasPreferred := transport.ech.isPreferred(request.URL.Hostname())
		transport.ech.markPreferred(request.URL.Hostname())
		if transport.record != nil && !wasPreferred {
			transport.record(diagnosticEvent{Event: "network.ech_request", Level: "info", Source: source,
				Host: request.URL.Hostname(), Client: echClientLabel, Protocol: response.Proto,
				HTTPStatus: response.StatusCode, CFRay: Truncate(response.Header.Get("Cf-Ray"), 128),
				ResponseType: Truncate(response.Header.Get("Content-Type"), 128), Message: "ECH 握手成功，连接已恢复"})
		}
		return response, true
	}
	if fallback {
		transport.ech.markFallback(request.URL.Hostname())
	}
	if err != nil && !errors.Is(err, errECHUnavailable) && transport.record != nil && request.Context().Err() == nil {
		transport.record(diagnosticEvent{Event: "network.ech_request", Level: "warning", Source: source,
			Host: request.URL.Hostname(), Client: echClientLabel, Message: "ECH 连接失败：" + Truncate(err.Error(), 120)})
	}
	return nil, false
}

func (transport *huangguoBrowserTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	source, manifestHost := transport.route(request)
	if source == "" {
		if transport.echPreferred(request) {
			if response, ok := transport.tryECH(request, nil, "", false); ok {
				return response, nil
			}
			if transport.echAllowed(request) {
				transport.ech.clearPreferred(request.URL.Hostname())
			}
		}
		response, err := transport.base.RoundTrip(request)
		if err != nil && transport.echAllowed(request) && shouldRetryWithECH(err) {
			if retried, ok := transport.tryECH(request, nil, "", true); ok {
				if response != nil && response.Body != nil {
					response.Body.Close()
				}
				return retried, nil
			}
		}
		return response, err
	}
	credentials, _ := request.Context().Value(MediaCredentialsKey{}).(*MediaCredentials)
	preserveHeaders := manifestHost || credentials != nil
	if requiresPublicNetworkOnly(request.Context()) {
		if _, hostErr := normalizeDynamicHost(request.URL.Hostname()); hostErr != nil {
			return nil, hostErr
		}
	}
	upstream, err := fhttp.NewRequestWithContext(request.Context(), request.Method, request.URL.String(), request.Body)
	if err != nil {
		return nil, err
	}
	if preserveHeaders {
		upstream.Header = fhttp.Header(request.Header.Clone())
		upstream.Header.Del("Host")
		upstream.Header.Del("Connection")
	} else {
		upstream.Header = huangguoBrowserHeaders(request)
	}
	upstream.Host = request.Host
	upstream.ContentLength = request.ContentLength
	upstream.GetBody = request.GetBody
	if transport.echPreferred(request) {
		if response, ok := transport.tryECH(request, upstream.Header, source, false); ok {
			return response, nil
		}
		if transport.echAllowed(request) {
			transport.ech.clearPreferred(request.URL.Hostname())
		}
	}
	client, err := transport.client(request, preserveHeaders || moduleSessionFromContext(request.Context()) != nil)
	if err != nil {
		return nil, fmt.Errorf("浏览器指纹客户端初始化失败：%w", PublicError(err))
	}
	response, err := client.Do(upstream)
	if err != nil {
		if response != nil && response.Body != nil {
			response.Body.Close()
		}
		if transport.echAllowed(request) && shouldRetryWithECH(err) {
			if retried, ok := transport.tryECH(request, upstream.Header, source, true); ok {
				return retried, nil
			}
		}
		if transport.record != nil {
			failure := classifyTransportFailure(err)
			transport.record(diagnosticEvent{Event: "network.browser_request", Level: "error", Source: source,
				Host: request.URL.Hostname(), Client: huangguoBrowserProfile, Code: sourceErrorCode(failure), Message: diagnosticRequestFailure(failure)})
		}
		if shouldResetOnTransportError(request.Context(), err) {
			client.CloseIdleConnections()
		}
		return nil, PublicError(err)
	}
	result := &http.Response{
		Status: response.Status, StatusCode: response.StatusCode,
		Proto: response.Proto, ProtoMajor: response.ProtoMajor, ProtoMinor: response.ProtoMinor,
		Header: standardBrowserHeaders(response.Header), Body: response.Body,
		ContentLength: response.ContentLength, TransferEncoding: response.TransferEncoding,
		Close: response.Close, Uncompressed: response.Uncompressed,
		Trailer: standardBrowserHeaders(response.Trailer), Request: request,
	}
	if state := response.TLS; state != nil {
		result.TLS = &tls.ConnectionState{Version: state.Version, HandshakeComplete: state.HandshakeComplete,
			DidResume: state.DidResume, CipherSuite: state.CipherSuite, NegotiatedProtocol: state.NegotiatedProtocol,
			ServerName: state.ServerName, PeerCertificates: state.PeerCertificates, VerifiedChains: state.VerifiedChains}
	}
	if transport.record != nil && (result.StatusCode >= 400 || strings.EqualFold(result.Header.Get("Cf-Mitigated"), "challenge")) {
		transport.record(diagnosticEvent{Event: "network.browser_request", Level: "warning", Source: source,
			Host: request.URL.Hostname(), HTTPStatus: result.StatusCode, Client: huangguoBrowserProfile,
			Protocol: result.Proto, CFRay: Truncate(result.Header.Get("Cf-Ray"), 128),
			ResponseType: Truncate(result.Header.Get("Content-Type"), 128), Message: "浏览器指纹请求异常"})
	}
	return result, nil
}

func (transport *huangguoBrowserTransport) closeIdlePool() {
	transport.mu.Lock()
	clients := make([]browserHTTPClient, 0, len(transport.clients))
	for _, client := range transport.clients {
		clients = append(clients, client)
	}
	transport.mu.Unlock()
	for _, client := range clients {
		client.CloseIdleConnections()
	}
	transport.ech.CloseIdleConnections()
	if soft, ok := transport.base.(interface{ closeIdleConnectionsOnly() }); ok {
		soft.closeIdleConnectionsOnly()
		return
	}
	if closer, ok := transport.base.(interface{ CloseIdleConnections() }); ok {
		closer.CloseIdleConnections()
	}
}

func (transport *huangguoBrowserTransport) CloseIdleConnections() {
	transport.mu.Lock()
	for key, client := range transport.clients {
		client.CloseIdleConnections()
		delete(transport.clients, key)
	}
	transport.mu.Unlock()
	transport.ech.CloseIdleConnections()
	if closer, ok := transport.base.(interface{ CloseIdleConnections() }); ok {
		closer.CloseIdleConnections()
	}
}
