package core

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"slices"
	"strings"
	"time"

	"github.com/dop251/goja"
	"golang.org/x/net/html"
)

// 换源授权：用户手填发布页或候选域名，宿主固定 GET 发现和测速，用户确认后宿主
// 为当前模块持久化一个清单外的公开站点 origin。授权请求走独立通道，不走代理和
// 浏览器指纹链，拨号期校验解析结果必须是公网单播地址。
//
// 超时给得比常规请求宽：不少影视站的 TLS 握手要 10 秒以上，握手慢不代表站点死了，
// 8 秒会让「发布页抓取」频繁假失败，逼用户反复重试。
const (
	siteGrantState = "site-grant"
	// siteGrantTimeout 是换源操作（抓发布页、测速）的整体上限（连接 + 握手 + 首字节 + 读正文）。
	siteGrantTimeout = 20 * time.Second
	// siteGrantHandshakeTimeout 是 TLS 握手上限，比整体上限短一点，
	// 免得握手慢时拿不到可读的错误原因，只剩一句 deadline exceeded。
	siteGrantHandshakeTimeout = 15 * time.Second
	// siteGrantDialTimeout 是 TCP 连接上限，够慢但不会让死域名拖满整轮。
	siteGrantDialTimeout = 10 * time.Second
	// siteGrantEvalTimeout 只管模块纯函数的隔离求值，不含网络，保持短。
	siteGrantEvalTimeout = 8 * time.Second
	// siteGrantClientTimeout 是通道客户端的兜底上限，不作为换源操作的预算；
	// 换源操作由各自的 ctx 控制，模块自己发请求时按模块给的 timeoutMs 走。
	siteGrantClientTimeout = 45 * time.Second
	siteGrantBodyLimit     = 1 << 20
	siteGrantAccept        = "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8"
)

var siteGrantCommands = map[string]bool{
	"siteStatus":      true,
	"sitePublication": true,
	"siteProbe":       true,
	"siteActivate":    true,
	"siteReset":       true,
}

// siteOrigin 把用户输入或发布页抓到的地址规范化为 origin。
// 只接受不带端口和凭据的 HTTP(S) 域名，拒绝 IP 和纯内网名。
func siteOrigin(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	address, err := url.Parse(raw)
	if err != nil || address.Scheme != "https" && address.Scheme != "http" ||
		address.Hostname() == "" || address.User != nil || address.Host != address.Hostname() {
		return "", errors.New("站点地址须为 HTTP 或 HTTPS 域名，且不带端口或凭据")
	}
	host := strings.ToLower(address.Hostname())
	if _, err := netip.ParseAddr(host); err == nil || !validHealthProbeHost(host) || !strings.Contains(host, ".") {
		return "", errors.New("站点地址须为公网域名")
	}
	return address.Scheme + "://" + host, nil
}

// publicDialContext 在拨号期校验解析结果，只连公网单播地址。
func publicDialContext(ctx context.Context, network, address string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	ips, err := net.DefaultResolver.LookupIPAddr(ctx, host)
	if err != nil {
		return nil, err
	}
	var lastErr error
	for _, ip := range ips {
		parsed, ok := netip.AddrFromSlice(ip.IP)
		if !ok {
			continue
		}
		parsed = parsed.Unmap()
		if !parsed.IsGlobalUnicast() || parsed.IsPrivate() || parsed.IsLoopback() || parsed.IsLinkLocalUnicast() {
			lastErr = fmt.Errorf("站点解析到非公网地址：%s", parsed)
			continue
		}
		reserved := false
		for _, prefix := range nonPublicCDNNetworks {
			if prefix.Contains(parsed) {
				reserved = true
				break
			}
		}
		if reserved {
			lastErr = fmt.Errorf("站点解析到保留地址：%s", parsed)
			continue
		}
		dialer := net.Dialer{Timeout: siteGrantDialTimeout, KeepAlive: 30 * time.Second}
		conn, err := dialer.DialContext(ctx, network, net.JoinHostPort(ip.IP.String(), port))
		if err == nil {
			return conn, nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = errors.New("站点没有可用的公网地址")
	}
	return nil, lastErr
}

func newSiteGrantClient() *http.Client {
	transport := &http.Transport{
		TLSClientConfig:       baseTLSConfig(),
		DialContext:           publicDialContext,
		MaxIdleConns:          4,
		IdleConnTimeout:       30 * time.Second,
		TLSHandshakeTimeout:   siteGrantHandshakeTimeout,
		ResponseHeaderTimeout: siteGrantClientTimeout,
		Proxy:                 nil,
		ForceAttemptHTTP2:     false,
	}
	return &http.Client{Transport: transport, Timeout: siteGrantClientTimeout,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
}

func (d *Downloader) siteGrantClient() *http.Client {
	d.siteGrantOnce.Do(func() { d.siteGrant = newSiteGrantClient() })
	return d.siteGrant
}

func (p *jsProvider) siteGrantClient() *http.Client {
	if d, ok := p.host.(*Downloader); ok {
		return d.siteGrantClient()
	}
	return newSiteGrantClient()
}

// siteRedirectHost 去掉 www. 前缀后的主机名，用于判定重定向是否仍在同一站点。
func siteRedirectHost(host string) string {
	return strings.TrimPrefix(strings.ToLower(strings.TrimSpace(host)), "www.")
}

// siteSameSite 判断两个主机是否属于同一站点（忽略 www. 前缀差异）。
func siteSameSite(left, right string) bool {
	left, right = siteRedirectHost(left), siteRedirectHost(right)
	return left != "" && left == right
}

// siteGrantGet 固定只读 GET，返回状态码、最终地址和受限体积的正文。
func siteGrantGet(ctx context.Context, client *http.Client, target string) (int, string, string, error) {
	address, err := url.Parse(target)
	if err != nil || address.Scheme != "https" && address.Scheme != "http" ||
		address.Hostname() == "" || address.User != nil || address.Host != address.Hostname() {
		return 0, "", "", errors.New("地址无效")
	}
	if _, err := siteOrigin(address.Scheme + "://" + address.Host); err != nil {
		return 0, "", "", err
	}
	ctx, cancel := context.WithTimeout(ctx, siteGrantTimeout)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address.String(), nil)
	if err != nil {
		return 0, "", "", err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Accept", siteGrantAccept)
	request.Header.Set("Referer", address.Scheme+"://"+address.Host+"/")
	// 发布页与候选根经常 301/302 到 https、带斜杠路径或 www 变体，同站点跟随重定向；
	// 跨站或 https 降级仍拒绝，避免探测跳到一个不在授权范围内的站点。
	transport := *client
	transport.CheckRedirect = func(next *http.Request, via []*http.Request) error {
		if len(via) >= 5 {
			return errors.New("站点接口重定向地址异常")
		}
		if !siteSameSite(next.URL.Hostname(), address.Hostname()) ||
			address.Scheme == "https" && next.URL.Scheme != "https" {
			return errors.New("站点接口重定向地址异常")
		}
		return nil
	}
	response, err := transport.Do(request)
	if err != nil {
		return 0, "", "", err
	}
	defer response.Body.Close()
	body, err := io.ReadAll(io.LimitReader(response.Body, siteGrantBodyLimit))
	if err != nil {
		return 0, "", "", err
	}
	return response.StatusCode, response.Request.URL.String(), string(body), nil
}

func siteGrantStatusOK(status int) bool { return status >= 200 && status < 300 }

// siteEval 在全新 JS 实例里调用模块的纯函数，只给解析工具，不给网络和状态。
func (module *jsModule) siteEval(ctx context.Context, function string, arguments ...any) (json.RawMessage, error) {
	vm := goja.New()
	vm.SetFieldNameMapper(goja.TagFieldNameMapper("json", true))
	ctx, cancel := context.WithTimeout(ctx, siteGrantEvalTimeout)
	defer cancel()
	interrupted := make(chan struct{})
	stop := context.AfterFunc(ctx, func() {
		vm.Interrupt(ctx.Err())
		close(interrupted)
	})
	defer func() {
		if !stop() {
			<-interrupted
		}
		vm.ClearInterrupt()
	}()
	moduleObject, exports := vm.NewObject(), vm.NewObject()
	if err := moduleObject.Set("exports", exports); err != nil {
		return nil, err
	}
	wrapper, err := vm.RunProgram(module.program)
	if err != nil {
		return nil, err
	}
	host := vm.NewObject()
	_ = host.Set("parseUrl", parseModuleURL)
	_ = host.Set("resolveUrl", func(base, ref string) (string, error) {
		baseURL, err := url.Parse(base)
		if err != nil {
			return "", errors.New("地址无效")
		}
		refURL, err := url.Parse(ref)
		if err != nil {
			return "", errors.New("地址无效")
		}
		return baseURL.ResolveReference(refURL).String(), nil
	})
	_ = host.Set("parseHtml", func(text string) (any, error) {
		if len(text) > moduleHTMLBytes {
			return nil, errors.New("网页内容过大")
		}
		document, err := html.Parse(strings.NewReader(text))
		if err != nil {
			return nil, errors.New("网页无法解析")
		}
		return moduleHTMLTree(document), nil
	})
	_ = host.Set("log", func(string) {})
	load, _ := goja.AssertFunction(wrapper)
	if _, err := load(goja.Undefined(), moduleObject, exports, host); err != nil {
		return nil, moduleError(ctx, err)
	}
	invoker, err := vm.RunProgram(moduleInvoker)
	if err != nil {
		return nil, err
	}
	bind, _ := goja.AssertFunction(invoker)
	bound, err := bind(goja.Undefined(), moduleObject.Get("exports"))
	if err != nil {
		return nil, moduleError(ctx, err)
	}
	invoke, _ := goja.AssertFunction(bound)
	encoded, err := json.Marshal(arguments)
	if err != nil {
		return nil, err
	}
	value, err := invoke(goja.Undefined(), vm.ToValue(function), vm.ToValue(string(encoded)))
	if err != nil {
		return nil, moduleError(ctx, err)
	}
	raw := json.RawMessage(value.String())
	if len(raw) == 0 || string(raw) == "null" {
		return nil, nil
	}
	return raw, nil
}

func (p *jsProvider) currentSite() string {
	if site := p.grant.Load(); site != nil {
		return *site
	}
	return ""
}

func (p *jsProvider) loadSiteGrant() {
	if !p.module.manifest.HostRotation {
		return
	}
	data, err := p.host.LoadState(moduleStatePrefix + p.module.manifest.ID + "-" + siteGrantState)
	if err != nil || len(data) == 0 {
		return
	}
	origin, err := siteOrigin(string(data))
	if err != nil {
		return
	}
	p.grant.Store(&origin)
}

func (p *jsProvider) saveSiteGrant(origin string) error {
	if !p.module.manifest.HostRotation {
		return errors.New("该站源未开启换源授权")
	}
	p.grant.Store(&origin)
	return p.host.SaveState(moduleStatePrefix+p.module.manifest.ID+"-"+siteGrantState, []byte(origin))
}

func (p *jsProvider) clearSiteGrant() error {
	if !p.module.manifest.HostRotation {
		return errors.New("该站源未开启换源授权")
	}
	p.grant.Store(nil)
	return p.host.SaveState(moduleStatePrefix+p.module.manifest.ID+"-"+siteGrantState, nil)
}

func (p *jsProvider) siteStatus(ctx context.Context) (any, error) {
	result := map[string]any{"site": p.currentSite()}
	if raw, err := p.module.siteEval(ctx, "?sitePublishPage"); err == nil && raw != nil {
		var publish string
		if json.Unmarshal(raw, &publish) == nil && strings.TrimSpace(publish) != "" {
			result["publishPage"] = publish
		}
	}
	return result, nil
}

func (p *jsProvider) sitePublication(ctx context.Context, publish string) (any, error) {
	if strings.TrimSpace(publish) == "" {
		return nil, errors.New("先填发布页地址")
	}
	status, _, body, err := siteGrantGet(ctx, p.siteGrantClient(), strings.TrimSpace(publish))
	if err != nil {
		return nil, PublicError(err)
	}
	if !siteGrantStatusOK(status) {
		return nil, fmt.Errorf("发布页返回状态 %d", status)
	}
	raw, err := p.module.siteEval(ctx, "?siteCandidates", publish, body)
	if err != nil {
		return nil, err
	}
	if raw == nil {
		return map[string]any{"sites": []string{}}, nil
	}
	var candidates []string
	if err := json.Unmarshal(raw, &candidates); err != nil {
		return nil, errors.New("模块未返回有效域名候选")
	}
	sites := make([]string, 0, len(candidates))
	seen := map[string]bool{}
	for _, candidate := range candidates {
		origin, err := siteOrigin(candidate)
		if err != nil || seen[origin] {
			continue
		}
		seen[origin] = true
		sites = append(sites, origin)
	}
	return map[string]any{"sites": sites}, nil
}

func (p *jsProvider) siteProbe(ctx context.Context, candidate string) (any, error) {
	origin, err := siteOrigin(candidate)
	if err != nil {
		return nil, err
	}
	started := time.Now()
	status, finalURL, body, err := siteGrantGet(ctx, p.siteGrantClient(), origin+"/")
	elapsed := time.Since(started).Milliseconds()
	if err != nil {
		return map[string]any{"site": origin, "ok": false, "error": PublicError(err).Error()}, nil
	}
	if !siteGrantStatusOK(status) {
		return map[string]any{"site": origin, "ok": false, "error": fmt.Sprintf("返回状态 %d", status)}, nil
	}
	raw, err := p.module.siteEval(ctx, "?siteVerify", finalURL, body)
	if err != nil {
		return map[string]any{"site": origin, "ok": false, "error": err.Error()}, nil
	}
	verified := raw != nil && string(raw) == "true"
	if !verified {
		return map[string]any{"site": origin, "ok": false, "error": "不是该站点"}, nil
	}
	p.followDiscoveredAssetHosts([]byte(body), "text/html")
	return map[string]any{"site": origin, "ok": true, "latencyMs": elapsed}, nil
}

func (p *jsProvider) siteActivate(ctx context.Context, candidate string) (any, error) {
	result, err := p.siteProbe(ctx, candidate)
	if err != nil {
		return nil, err
	}
	probe, _ := result.(map[string]any)
	if probe["ok"] != true {
		message, _ := probe["error"].(string)
		if message == "" {
			message = "域名未通过校验"
		}
		return nil, errors.New(message)
	}
	origin, _ := probe["site"].(string)
	if err := p.saveSiteGrant(origin); err != nil {
		return nil, err
	}
	return map[string]any{"site": origin}, nil
}

func (p *jsProvider) siteReset(ctx context.Context) (any, error) {
	if err := p.clearSiteGrant(); err != nil {
		return nil, err
	}
	return map[string]any{"site": ""}, nil
}

// moduleSiteCommand 处理前端发来的换源授权命令。
func (engine *nativeEngine) moduleSiteCommand(ctx context.Context, p *jsProvider, command, target string) (any, error) {
	if p == nil || !p.module.manifest.HostRotation {
		return nil, errors.New("该站源未开启换源授权")
	}
	switch command {
	case "siteStatus":
		return p.siteStatus(ctx)
	case "sitePublication":
		return p.sitePublication(ctx, target)
	case "siteProbe":
		return p.siteProbe(ctx, target)
	case "siteActivate":
		return p.siteActivate(ctx, target)
	case "siteReset":
		return p.siteReset(ctx)
	}
	return nil, errors.New("不支持的换源操作")
}

// siteGrantText 在隔离通道上执行 fetchText 的等价请求。
func (p *jsProvider) siteGrantText(ctx context.Context, request jsTextRequest) (jsTextResponse, error) {
	method := http.MethodGet
	if len(request.Body) > 0 {
		method = http.MethodPost
	}
	header := map[string]string{}
	if request.Referer != "" {
		header["Referer"] = request.Referer
	}
	if request.UserAgent != "" {
		header["User-Agent"] = request.UserAgent
	}
	if request.Cookie != "" {
		header["Cookie"] = request.Cookie
	}
	response, finalURL, err := siteGrantRequest(ctx, p.siteGrantClient(), HTTPRequest{
		Label: p.module.manifest.Name, Method: method, URL: request.URL, Header: header,
		Body: []byte(request.Body), Timeout: siteGrantTimeout, FollowRedirects: true,
	})
	if err != nil {
		return jsTextResponse{}, err
	}
	return jsTextResponse{Body: string(response.Body), URL: finalURL}, nil
}

// grantedOrigin 返回当前模块已授权的 origin（仅当目标 host 不在清单白名单里时）。
func (p *jsProvider) grantedOrigin(address *url.URL) (string, bool) {
	if address == nil || p.module.allowsHost(address.Hostname()) {
		return "", false
	}
	site := p.grant.Load()
	if site == nil {
		return "", false
	}
	origin, err := siteOrigin(*site)
	if err != nil {
		return "", false
	}
	target := address.Scheme + "://" + strings.ToLower(address.Hostname())
	if origin != target {
		return "", false
	}
	return origin, true
}

// siteGrantRequest 用隔离通道执行一次模块常规请求，返回最终地址。
func siteGrantRequest(ctx context.Context, client *http.Client, input HTTPRequest) (HTTPResponse, string, error) {
	method := strings.ToUpper(input.Method)
	if method == "" {
		method = http.MethodGet
	}
	limit := input.Limit
	if limit <= 0 {
		limit = 4 << 20
	}
	if input.Timeout > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, input.Timeout)
		defer cancel()
	}
	address, err := url.Parse(input.URL)
	if err != nil || address.Scheme != "https" && address.Scheme != "http" ||
		address.Hostname() == "" || address.User != nil || address.Host != address.Hostname() {
		return HTTPResponse{}, "", errors.New("地址无效")
	}
	if _, err := siteOrigin(address.Scheme + "://" + address.Host); err != nil {
		return HTTPResponse{}, "", err
	}
	request, err := http.NewRequestWithContext(ctx, method, address.String(), bytes.NewReader(input.Body))
	if err != nil {
		return HTTPResponse{}, "", err
	}
	for key, value := range input.Header {
		request.Header.Set(key, value)
	}
	if request.Header.Get("User-Agent") == "" {
		request.Header.Set("User-Agent", UserAgent)
	}
	transport := *client
	if input.FollowRedirects {
		// 同站点跟随重定向（容忍 www. 变体），跨站与 https 降级拒绝。
		transport.CheckRedirect = func(next *http.Request, via []*http.Request) error {
			if len(via) >= 5 {
				return errors.New("站点接口重定向地址异常")
			}
			if !siteSameSite(next.URL.Hostname(), address.Hostname()) ||
				address.Scheme == "https" && next.URL.Scheme != "https" {
				return errors.New("站点接口重定向地址异常")
			}
			stripCrossOriginCredentials(address, next)
			return nil
		}
	}
	response, err := transport.Do(request)
	if err != nil {
		return HTTPResponse{}, "", classifyTransportFailure(err)
	}
	defer response.Body.Close()
	result, failure, bodyErr := readSourceResponse(response, limit)
	finalURL := response.Request.URL.String()
	if bodyErr == nil && slices.Contains(input.AcceptJSONStatus, result.Status) && !result.Blocked && json.Valid(result.Body) {
		return result, finalURL, nil
	}
	if !input.AnyStatus && (result.Status < 200 || result.Status >= 300 || result.Blocked) {
		if bodyErr == nil {
			return result, finalURL, failure
		}
		bodyErr = errors.Join(bodyErr, failure)
	}
	return result, finalURL, bodyErr
}
