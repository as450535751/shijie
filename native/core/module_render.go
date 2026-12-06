package core

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"runtime"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

const (
	moduleRenderCapability = "renderPage"
	moduleRenderMaxTimeout = 15_000
	moduleRenderMaxHosts   = 128
	moduleRenderMaxURL     = 4096
	moduleRenderMaxHTML    = 1 << 20
)

var (
	moduleRenderEndpoint atomic.Pointer[renderBridgeEndpoint]
	moduleRenderSlots    = make(chan struct{}, 4)
	moduleRenderClient   = &http.Client{
		Transport: &http.Transport{IdleConnTimeout: time.Minute, ResponseHeaderTimeout: 16 * time.Second},
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
)

type moduleRenderAccess interface {
	renderPage(context.Context, jsRenderRequest) (jsRenderResult, error)
}

type renderBridgeEndpoint struct {
	port  int
	token string
}

type jsRenderRequest struct {
	URL           string `json:"url"`
	ReadySelector string `json:"readySelector"`
	TimeoutMs     int    `json:"timeoutMs"`
}

type jsRenderResult struct {
	HTML string `json:"html"`
	URL  string `json:"url"`
}

type renderBridgeRequest struct {
	jsRenderRequest
	Hosts         []string `json:"hosts"`
	DeadlineMs    int64    `json:"deadlineMs"`
	ResourcePort  int      `json:"resourcePort,omitempty"`
	ResourceToken string   `json:"resourceToken,omitempty"`
}

func renderUnavailable(message string) error {
	return sourceNetworkError{code: "render_unavailable", message: message}
}

func supportsModuleRender() bool {
	return runtime.GOOS == "android" || runtime.GOOS == "windows"
}

func setRenderBridge(port int, token string) (map[string]any, error) {
	if !supportsModuleRender() {
		return nil, renderUnavailable("当前平台的站源网页渲染能力不可用")
	}
	if _, err := hex.DecodeString(token); port < 1 || port > 65535 || len(token) != 64 || err != nil {
		return nil, errors.New("模块网页渲染桥接凭据无效")
	}
	moduleRenderEndpoint.Store(&renderBridgeEndpoint{port: port, token: token})
	return map[string]any{"ok": true}, nil
}

func validRenderHost(host string) bool {
	tld := strings.LastIndexByte(host, '.') + 1
	return tld > 0 && tld < len(host) && host[tld] >= 'a' && host[tld] <= 'z' && validHealthProbeHost(host)
}

func (module *jsModule) allowsRenderURL(raw string) bool {
	if len(raw) > moduleRenderMaxURL || strings.ContainsAny(raw, "\\\t\r\n ") {
		return false
	}
	address, err := url.Parse(raw)
	if err != nil || address.Scheme != "https" || address.User != nil || address.Opaque != "" {
		return false
	}
	host := strings.ToLower(address.Hostname())
	authority := strings.ToLower(address.Host)
	return validRenderHost(host) && (authority == host || authority == host+":443") && module.allowsHost(host)
}

func (p *jsProvider) renderPage(ctx context.Context, request jsRenderRequest) (jsRenderResult, error) {
	if background, _ := ctx.Value(BackgroundCatalogKey{}).(bool); background {
		return jsRenderResult{}, errors.New("模块网页渲染仅可在前台调用")
	}
	if !p.module.allowsRenderURL(request.URL) {
		return jsRenderResult{}, errors.New("渲染地址必须是模块 hosts 声明的 HTTPS 域名")
	}
	request.ReadySelector = strings.TrimSpace(request.ReadySelector)
	if request.ReadySelector == "" || len(request.ReadySelector) > 512 || strings.ContainsRune(request.ReadySelector, 0) {
		return jsRenderResult{}, errors.New("模块网页渲染需要有效的就绪 CSS 选择器")
	}
	if request.TimeoutMs == 0 {
		request.TimeoutMs = 10_000
	}
	if request.TimeoutMs < 1_000 || request.TimeoutMs > moduleRenderMaxTimeout {
		return jsRenderResult{}, errors.New("网页渲染超时须在 1000 到 15000 毫秒之间")
	}
	if !supportsModuleRender() {
		return jsRenderResult{}, renderUnavailable("当前平台的站源网页渲染能力不可用")
	}
	// Only the application host can use the registered renderer. Module validation
	// and other standalone hosts do not run browser requests.
	if _, ok := p.host.(*Downloader); !ok {
		return jsRenderResult{}, renderUnavailable("当前模块宿主的站源网页渲染能力不可用")
	}
	bridge := moduleRenderEndpoint.Load()
	if bridge == nil {
		return jsRenderResult{}, renderUnavailable("当前站源网页渲染能力不可用：WebView 或独立渲染会话未就绪")
	}
	select {
	case moduleRenderSlots <- struct{}{}:
		defer func() { <-moduleRenderSlots }()
	default:
		return jsRenderResult{}, errors.New("模块网页渲染队列已满")
	}
	hosts := make([]string, 0, min(len(p.module.manifest.Hosts), moduleRenderMaxHosts))
	for _, pattern := range p.module.manifest.Hosts {
		pattern = strings.ToLower(strings.TrimSpace(pattern))
		if validRenderHost(strings.TrimPrefix(pattern, "*.")) {
			hosts = append(hosts, pattern)
		}
	}
	if len(hosts) > moduleRenderMaxHosts {
		return jsRenderResult{}, errors.New("模块网页渲染允许的域名过多")
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(request.TimeoutMs)*time.Millisecond)
	defer cancel()
	deadline, _ := ctx.Deadline()
	input := renderBridgeRequest{jsRenderRequest: request, Hosts: hosts, DeadlineMs: deadline.UnixMilli()}
	if runtime.GOOS == "windows" {
		closeResources, err := p.prepareRenderResources(ctx, &input)
		if err != nil {
			return jsRenderResult{}, err
		}
		defer closeResources()
	}
	result, err := bridge.render(ctx, input)
	if err != nil {
		return jsRenderResult{}, err
	}
	if !p.module.allowsRenderURL(result.URL) {
		return jsRenderResult{}, errors.New("网页渲染的最终地址不在模块 hosts 声明范围内")
	}
	return result, nil
}

func (bridge renderBridgeEndpoint) render(ctx context.Context, input renderBridgeRequest) (jsRenderResult, error) {
	payload, err := json.Marshal(input)
	if err != nil {
		return jsRenderResult{}, err
	}
	address := "http://127.0.0.1:" + strconv.Itoa(bridge.port) + "/render"
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, address, bytes.NewReader(payload))
	if err != nil {
		return jsRenderResult{}, err
	}
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Authorization", "Bearer "+bridge.token)
	response, err := moduleRenderClient.Do(request)
	if err != nil {
		if ctx.Err() != nil {
			return jsRenderResult{}, ctx.Err()
		}
		return jsRenderResult{}, errors.New("模块网页渲染桥接请求失败")
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return jsRenderResult{}, fmt.Errorf("模块网页渲染桥接返回 HTTP %d", response.StatusCode)
	}
	// JSON can represent an HTML byte with up to six escaped bytes.
	const bodyLimit = 6*moduleRenderMaxHTML + 8192
	body, err := io.ReadAll(io.LimitReader(response.Body, bodyLimit+1))
	var result struct {
		jsRenderResult
		OK    bool   `json:"ok"`
		Error string `json:"error"`
		Code  string `json:"code"`
	}
	if err != nil || len(body) > bodyLimit || json.Unmarshal(body, &result) != nil {
		return jsRenderResult{}, errors.New("模块网页渲染桥接响应无效")
	}
	if !result.OK {
		if result.Error == "" || len(result.Error) > 512 {
			return jsRenderResult{}, errors.New("模块网页渲染失败")
		}
		switch result.Code {
		case "render_unavailable":
			return jsRenderResult{}, renderUnavailable(result.Error)
		case sourceChallengeCode:
			return jsRenderResult{}, sourceNetworkError{code: sourceChallengeCode, message: result.Error}
		default:
			return jsRenderResult{}, errors.New(result.Error)
		}
	}
	if result.HTML == "" || len(result.HTML) > moduleRenderMaxHTML || result.URL == "" {
		return jsRenderResult{}, errors.New("网页渲染返回的 HTML 或地址无效")
	}
	return result.jsRenderResult, nil
}
