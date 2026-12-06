package core

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
	"time"
)

const renderResourceLimit = 4 << 20

var renderResourceClient = &http.Client{
	Transport:     &http.Transport{DialContext: publicDialContext, IdleConnTimeout: 30 * time.Second, ForceAttemptHTTP2: true},
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

var renderResourceRequestHeaders = []string{
	"Accept", "Accept-Language", "Origin", "Referer", "Access-Control-Request-Method", "Access-Control-Request-Headers",
}

var renderResourceResponseHeaders = []string{
	"Content-Type", "Access-Control-Allow-Origin", "Access-Control-Allow-Credentials", "Access-Control-Allow-Methods",
	"Access-Control-Allow-Headers", "Access-Control-Expose-Headers", "Cross-Origin-Resource-Policy",
	"X-Content-Type-Options", "Referrer-Policy", "Content-Security-Policy",
}

type renderResource struct {
	URL      string            `json:"url"`
	Method   string            `json:"method"`
	Document bool              `json:"document"`
	Headers  map[string]string `json:"headers"`
}

type renderResourceSession struct {
	module   *jsModule
	client   *http.Client
	url      string
	document []byte
	headers  http.Header
	token    string
	requests atomic.Int32
	bytes    atomic.Int64
}

func (p *jsProvider) prepareRenderResources(ctx context.Context, input *renderBridgeRequest) (func(), error) {
	session := &renderResourceSession{module: p.module, client: renderResourceClient}
	if err := session.loadDocument(ctx, input); err != nil {
		return nil, err
	}
	var secret [32]byte
	if _, err := rand.Read(secret[:]); err != nil {
		return nil, renderUnavailable("站源网页渲染能力不可用：独立会话初始化失败")
	}
	session.token = hex.EncodeToString(secret[:])
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, renderUnavailable("站源网页渲染能力不可用：独立会话初始化失败")
	}
	server := &http.Server{
		Handler: http.HandlerFunc(session.serve), ReadHeaderTimeout: time.Second, ReadTimeout: 2 * time.Second,
		MaxHeaderBytes: 8192, BaseContext: func(net.Listener) context.Context { return ctx },
	}
	go server.Serve(listener)
	input.ResourcePort = listener.Addr().(*net.TCPAddr).Port
	input.ResourceToken = session.token
	return func() { _ = server.Close() }, nil
}

func (s *renderResourceSession) loadDocument(ctx context.Context, input *renderBridgeRequest) error {
	address := input.URL
	for hop := 0; hop < 6; hop++ {
		if !s.module.allowsRenderURL(address) {
			return errors.New("渲染页面重定向超出模块 hosts 声明范围")
		}
		status, headers, body, err := s.fetch(ctx, address, http.MethodGet, nil)
		if err != nil {
			return err
		}
		switch status {
		case 301, 302, 303, 307, 308:
			current, _ := url.Parse(address)
			location := headers.Get("Location")
			next, err := current.Parse(location)
			if location == "" || err != nil || strings.ContainsAny(location, "\\\t\r\n ") {
				return errors.New("渲染页面重定向无效")
			}
			if !strings.Contains(location, "#") {
				next.Fragment, next.RawFragment = current.Fragment, current.RawFragment
			}
			address = next.String()
			continue
		}
		kind, _, _ := mime.ParseMediaType(headers.Get("Content-Type"))
		if status < 200 || status >= 300 || (kind != "text/html" && kind != "application/xhtml+xml") || len(body) == 0 {
			return errors.New("站源渲染地址未返回可渲染的 HTML 页面")
		}
		input.URL = address
		s.url, s.document, s.headers = renderDocumentKey(address), body, headers
		sources := "https://" + strings.Join(input.Hosts, ":443 https://") + ":443"
		s.headers.Add("Content-Security-Policy", "default-src "+sources+"; script-src 'unsafe-inline' "+sources+
			"; style-src 'unsafe-inline' "+sources+"; img-src data: "+sources+"; font-src data: "+sources+
			"; connect-src "+sources+"; base-uri 'self'; frame-src 'none'; worker-src 'none'; object-src 'none'; "+
			"form-action 'none'; media-src 'none'; manifest-src 'none'; sandbox allow-scripts allow-same-origin")
		s.headers.Set("X-DNS-Prefetch-Control", "off")
		return nil
	}
	return errors.New("渲染页面重定向次数超限")
}

func renderDocumentKey(raw string) string {
	address, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	address.Host = strings.ToLower(address.Hostname())
	address.Fragment, address.RawFragment = "", ""
	if address.Path == "" {
		address.Path = "/"
	}
	return address.String()
}

func (s *renderResourceSession) fetch(ctx context.Context, address, method string, headers http.Header) (int, http.Header, []byte, error) {
	request, err := http.NewRequestWithContext(ctx, method, address, nil)
	if err != nil {
		return 0, nil, nil, err
	}
	for _, key := range renderResourceRequestHeaders {
		if value := headers.Get(key); value != "" {
			request.Header.Set(key, value)
		}
	}
	response, err := s.client.Do(request)
	if err != nil {
		return 0, nil, nil, classifyTransportFailure(err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(io.LimitReader(response.Body, renderResourceLimit+1))
	if err != nil || len(body) > renderResourceLimit || s.bytes.Add(int64(len(body))) > 16<<20 {
		return 0, nil, nil, errors.New("站源渲染资源读取失败或超过大小限制")
	}
	failure := inspectSourceResponse(response, body)
	if failure.code != "" {
		return 0, nil, nil, failure
	}
	return response.StatusCode, response.Header, body, nil
}

func (s *renderResourceSession) serve(w http.ResponseWriter, request *http.Request) {
	if request.URL.Path != "/resource" || request.Method != http.MethodPost ||
		subtle.ConstantTimeCompare([]byte(request.Header.Get("Authorization")), []byte("Bearer "+s.token)) != 1 {
		w.WriteHeader(http.StatusForbidden)
		return
	}
	var resource renderResource
	if json.NewDecoder(http.MaxBytesReader(w, request.Body, 16<<10)).Decode(&resource) != nil || !s.module.allowsRenderURL(resource.URL) {
		w.WriteHeader(http.StatusForbidden)
		return
	}
	if resource.Document {
		if resource.Method != http.MethodGet || renderDocumentKey(resource.URL) != s.url {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		writeRenderResource(w, http.StatusOK, s.headers, s.document)
		return
	}
	if (resource.Method != http.MethodGet && resource.Method != http.MethodHead && resource.Method != http.MethodOptions) || s.requests.Add(1) > 64 {
		w.WriteHeader(http.StatusForbidden)
		return
	}
	headers := make(http.Header)
	for key, value := range resource.Headers {
		headers.Set(key, value)
	}
	status, responseHeaders, body, err := s.fetch(request.Context(), resource.URL, resource.Method, headers)
	if err != nil || status < 200 || status >= 300 {
		w.WriteHeader(http.StatusForbidden)
		return
	}
	writeRenderResource(w, status, responseHeaders, body)
}

func writeRenderResource(w http.ResponseWriter, status int, headers http.Header, body []byte) {
	for _, key := range renderResourceResponseHeaders {
		for _, value := range headers.Values(key) {
			w.Header().Add(key, value)
		}
	}
	if headers.Get("X-DNS-Prefetch-Control") == "off" {
		w.Header().Set("X-DNS-Prefetch-Control", "off")
	}
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_, _ = w.Write(body)
}
