package core

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/url"
	"strings"
	"syscall"
	"time"

	"github.com/dop251/goja"
)

type siteAttempt struct {
	epoch     uint64
	before    siteAccess
	preferred string
	candidate string
	failed    map[string]bool
	unsafe    bool
	blocked   bool
	missing   bool
	moved     bool
	success   bool
	pageURL   string
	body      string
}

func (a *siteAttempt) trial() bool { return a != nil && a.candidate != "" }

func (p *jsProvider) beginSiteCall(function string) *siteAttempt {
	if p.module.manifest.AutoSiteRecovery == nil {
		return nil
	}
	switch function {
	case "catalogPage", "search", "detail", "resolveMedia":
	default:
		return nil
	}
	s := &p.recovery
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.access.PolicyID == "" || s.selecting || s.retired {
		return nil
	}
	return &siteAttempt{epoch: s.epoch, before: s.access, preferred: p.preferredSite(), failed: map[string]bool{}}
}

func (a *siteAttempt) recordThrown(vm *goja.Runtime, err error) {
	var exception *goja.Exception
	if !errors.As(err, &exception) {
		return
	}
	if thrown, ok := exception.Value().(*goja.Object); ok {
		if value := thrown.Get("siteMoved"); value != nil && value.SameAs(vm.ToValue(true)) {
			a.moved = true
		}
		if login := thrown.Get("loginRequired"); login != nil && login.ToBoolean() {
			a.blocked = true
		}
	}
}

func (i *jsInstance) guardSiteMembers(members map[string]any) {
	for _, name := range []string{"resolveRedirects", "fetchPlaylist", "prepareWebMedia", "finishMedia", moduleRenderCapability,
		"saveState", "setDynamicHosts", "reportProgress", "rememberSite"} {
		member, exists := members[name]
		if !exists {
			continue
		}
		fn, _ := goja.AssertFunction(i.vm.ToValue(member))
		members[name] = func(call goja.FunctionCall) goja.Value {
			if a := i.attempt; a != nil {
				if a.trial() {
					switch name {
					case "saveState", "reportProgress", "rememberSite":
						return goja.Undefined()
					}
					a.unsafe = true
					i.fail(errors.New("试用站点时仅可读取主站页面"), false)
				}
				if name != "rememberSite" {
					a.unsafe = true
				}
			}
			result, err := fn(call.This, call.Arguments...)
			if err != nil {
				if exception, ok := err.(*goja.Exception); ok {
					panic(exception)
				}
				panic(i.vm.NewGoError(err))
			}
			return result
		}
	}
	if !i.attempt.trial() {
		return
	}
	for _, name := range []string{"cacheSet", "log", "sleep"} {
		members[name] = func(...any) {}
	}
	members["cacheGet"] = func() goja.Value { return goja.Null() }
	members["loadState"] = func() string { return "" }
	members["reserve"] = func() uint64 { return 0 }
	members["isKnown"] = func() bool { return false }
	for _, name := range []string{"dynamicHosts", "discoveredHosts"} {
		if _, ok := members[name]; ok {
			members[name] = func() []string { return []string{} }
		}
	}
}

func (p *jsProvider) siteRoute(u *url.URL) (auto, granted bool) {
	if !p.module.manifest.HostRotation {
		return false, false
	}
	p.recovery.mu.Lock()
	defer p.recovery.mu.Unlock()
	_, granted = p.grantedOrigin(u)
	return granted && p.recovery.access.Active != "", granted
}

func safeSiteFetch(r jsFetchRequest, body []byte) bool {
	if !r.SiteRequest || r.Binary || len(body) != 0 || r.Method != "" && !strings.EqualFold(r.Method, http.MethodGet) {
		return false
	}
	for key, value := range r.Headers {
		if value != "" && (siteSensitiveParam.MatchString(key) || strings.EqualFold(key, "Proxy-Authorization")) {
			return false
		}
	}
	return true
}

func safeSiteText(r jsTextRequest) bool {
	return r.SiteRequest && r.Body == "" && r.Cookie == ""
}

func (p *jsProvider) readAutoFetch(ctx context.Context, r jsFetchRequest, body []byte) (HTTPResponse, error) {
	if !safeSiteFetch(r, body) {
		return HTTPResponse{}, errors.New("自动站点仅允许公开主站读取")
	}
	follow := !(r.NoRedirect && p.module.manifest.API >= 2)
	response, err := p.readPublicSite(ctx, r.URL, time.Duration(r.TimeoutMS)*time.Millisecond, r.Limit, follow)
	if err == nil && !siteGrantStatusOK(response.Status) && !r.AnyStatus && (follow || response.Status < 300 || response.Status >= 400) {
		err = inspectSourceResponse(&http.Response{StatusCode: response.Status, Header: http.Header(response.Header)}, response.Body)
	}
	return response, err
}

func (p *jsProvider) readAutoText(ctx context.Context, r jsTextRequest) (jsTextResponse, error) {
	response, err := p.readAutoFetch(ctx, jsFetchRequest{URL: r.URL, SiteRequest: r.SiteRequest && r.Cookie == ""}, []byte(r.Body))
	return jsTextResponse{Body: string(response.Body), URL: response.URL}, err
}

func (p *jsProvider) siteFetch(i *jsInstance, r jsFetchRequest, body []byte) (HTTPResponse, error) {
	a := i.attempt
	if a == nil {
		return p.fetch(i.ctx, r, body)
	}
	record := safeSiteFetch(r, body)
	if !record {
		a.unsafe = true
	}
	if a.trial() {
		if !a.trialTarget(r.URL) {
			return HTTPResponse{}, errors.New("试用站点请求超出范围")
		}
		if !record {
			return HTTPResponse{}, errors.New("试用站点仅允许公开主站读取")
		}
		response, err := p.readAutoFetch(i.ctx, r, body)
		a.observe(p.module, r.URL, response, err)
		return response, err
	}
	response, err := p.fetch(i.ctx, r, body)
	if record {
		a.observe(p.module, r.URL, response, err)
	}
	return response, err
}

func (p *jsProvider) siteFetchText(i *jsInstance, r jsTextRequest) (jsTextResponse, error) {
	a := i.attempt
	if a == nil {
		return p.fetchText(i.ctx, r)
	}
	record := safeSiteText(r)
	if !record {
		a.unsafe = true
	}
	if a.trial() {
		if !a.trialTarget(r.URL) {
			return jsTextResponse{}, errors.New("试用站点请求超出范围")
		}
		if !record {
			return jsTextResponse{}, errors.New("试用站点仅允许公开主站读取")
		}
		response, err := p.readAutoText(i.ctx, r)
		a.observeText(p.module, r.URL, response, err)
		return response, err
	}
	ctx := i.ctx
	if !a.unsafe {
		ctx = context.WithValue(ctx, moduleFetchTraceKey{}, moduleFetchTrace(func(method, raw string, started time.Time, response HTTPResponse, err error) {
			p.logFetch(method, raw, started, response, err)
			if record && err != nil {
				a.observe(p.module, raw, response, err)
			}
		}))
	}
	var mirrors []string
	if p.module.manifest.AutoSiteRecovery != nil && len(r.Mirrors) > 0 && r.Body == "" {
		mirrors = r.Mirrors
		r.Mirrors = nil
	}
	for {
		response, err := p.fetchText(ctx, r)
		if record {
			a.observeText(p.module, r.URL, response, err)
		}
		if err == nil || ctx.Err() != nil || len(mirrors) == 0 || r.Cookie != "" || a.blocked {
			return response, err
		}
		r.URL, mirrors = mirrors[0], mirrors[1:]
		r.Referer = ""
	}
}

func (a *siteAttempt) trialTarget(raw string) bool {
	origin, err := siteOrigin(raw)
	if err != nil || origin != a.candidate {
		a.unsafe = true
	}
	return !a.unsafe
}

func (a *siteAttempt) observeText(m *jsModule, requested string, response jsTextResponse, err error) {
	r := HTTPResponse{URL: response.URL, Body: []byte(response.Body)}
	if err == nil {
		r.Status = 200
	}
	a.observe(m, requested, r, err)
}

func (a *siteAttempt) observe(m *jsModule, raw string, r HTTPResponse, err error) {
	if a.blocked {
		return
	}
	u, parseErr := url.Parse(raw)
	origin, originErr := siteOrigin(raw)
	if parseErr != nil || originErr != nil || privateSiteRequest(u) || m.manifest.AutoSiteRecovery.publication(u.Host) ||
		siteResourceName.MatchString(siteRedirectHost(u.Host)) ||
		origin != a.candidate && origin != a.before.Active && !exactSiteHost(m.manifest.Hosts, u.Host) {
		a.blocked = true
		return
	}
	if r.URL != "" {
		final, parseErr := url.Parse(r.URL)
		if parseErr != nil || !siteSameSite(final.Hostname(), u.Hostname()) || privateSiteRequest(final) {
			a.blocked = true
			return
		}
	}
	var backoff *RequestBackoff
	var status sourceResponseError
	var dns *net.DNSError
	if r.Status == 0 && errors.As(err, &status) {
		r.Status = status.status
	}
	code := FirstNonEmpty(r.Code, sourceErrorCode(err))
	if code == "" && err != nil {
		code = sourceErrorCode(classifyTransportFailure(err))
	}
	if r.Blocked || r.Oversized || errors.As(err, &backoff) || retryAfter(http.Header(r.Header), time.Now()) > 0 ||
		errors.Is(err, context.Canceled) || errors.Is(err, errNetworkChanged) ||
		errors.Is(err, syscall.ENETUNREACH) || errors.Is(err, syscall.ENETDOWN) ||
		code == sourceChallengeCode || code == sourceRateLimitCode || code == sourceForbiddenCode || code == "source_unauthenticated" || code == "source_tls_certificate" {
		a.blocked = true
		return
	}
	if siteGrantStatusOK(r.Status) && err == nil {
		a.success = true
		a.pageURL = FirstNonEmpty(r.URL, raw)
		if len(r.Body) <= siteGrantBodyLimit {
			a.body = string(r.Body)
		} else {
			a.body = ""
		}
		return
	}
	switch {
	case r.Status == 502 || r.Status == 503 || r.Status == 504:
	case r.Status != 0:
		a.blocked = true
		return
	case code == "source_dns_error":
		if errors.As(err, &dns) && dns.IsNotFound {
			a.missing = true
		}
	case code == "source_timeout" || code == sourceResetCode || code == "source_connect_error" || code == "source_connection_closed":
	default:
		a.blocked = true
		return
	}
	a.failed[siteRedirectHost(u.Host)] = true
}

func (a *siteAttempt) recoverable(ctx context.Context, m *jsModule) bool {
	if a.blocked || ctx.Err() != nil {
		return false
	}
	if !a.success {
		return len(a.failed) > 0
	}
	if !a.moved || strings.TrimSpace(a.body) == "" {
		return false
	}
	result, err := m.siteEval(ctx, "siteVerify", a.pageURL, a.body)
	u, parseErr := url.Parse(a.pageURL)
	if err != nil || parseErr != nil || string(result) != "false" {
		return false
	}
	a.failed[siteRedirectHost(u.Host)] = true
	return true
}
