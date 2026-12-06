package core

import (
	"context"
	"errors"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"sync"

	"golang.org/x/net/publicsuffix"
)

type moduleSessionKey struct{}

type moduleSession struct {
	allows func(string) error
	mu     sync.Mutex
	jars   map[string]*cookiejar.Jar
}

func newModuleSession(allows func(string) error) *moduleSession {
	return &moduleSession{allows: allows, jars: make(map[string]*cookiejar.Jar)}
}

func (session *moduleSession) jar(address *url.URL, create bool) *cookiejar.Jar {
	if session.allows(address.String()) != nil {
		return nil
	}
	origin := ProviderMediaOrigin(address)
	session.mu.Lock()
	defer session.mu.Unlock()
	jar := session.jars[origin]
	if jar == nil && create {
		if len(session.jars) >= 64 {
			return nil
		}
		jar, _ = cookiejar.New(&cookiejar.Options{PublicSuffixList: publicsuffix.List})
		session.jars[origin] = jar
	}
	return jar
}

func (session *moduleSession) SetCookies(address *url.URL, cookies []*http.Cookie) {
	if jar := session.jar(address, true); jar != nil {
		jar.SetCookies(address, cookies)
	}
}

func (session *moduleSession) Cookies(address *url.URL) []*http.Cookie {
	if jar := session.jar(address, false); jar != nil {
		return jar.Cookies(address)
	}
	return nil
}

type moduleRequestCookies struct {
	*moduleSession
	explicitOrigin string
}

func (jar moduleRequestCookies) Cookies(address *url.URL) []*http.Cookie {
	if ProviderMediaOrigin(address) == jar.explicitOrigin {
		return nil
	}
	return jar.moduleSession.Cookies(address)
}

func (p *jsProvider) withSession(ctx context.Context) context.Context {
	if p.session == nil {
		return ctx
	}
	return context.WithValue(ctx, moduleSessionKey{}, p.session)
}

func moduleSessionFromContext(ctx context.Context) *moduleSession {
	session, _ := ctx.Value(moduleSessionKey{}).(*moduleSession)
	return session
}

func stripCrossOriginCredentials(origin *url.URL, next *http.Request) {
	if ProviderMediaOrigin(next.URL) != ProviderMediaOrigin(origin) {
		next.Header.Del("Cookie")
		next.Header.Del("Cookie2")
		next.Header.Del("Authorization")
	}
}

func moduleSessionClient(base *http.Client, request *http.Request) *http.Client {
	session := moduleSessionFromContext(request.Context())
	explicitCookie := request.Header.Get("Cookie") != "" || request.Header.Get("Cookie2") != ""
	if session == nil && !explicitCookie && request.Header.Get("Authorization") == "" {
		return base
	}
	client := *base
	if session != nil {
		jar := moduleRequestCookies{moduleSession: session}
		if explicitCookie {
			jar.explicitOrigin = ProviderMediaOrigin(request.URL)
		}
		client.Jar = jar
	}
	client.CheckRedirect = func(next *http.Request, via []*http.Request) error {
		if len(via) >= 10 {
			return errors.New("站源会话重定向过多")
		}
		if session != nil {
			if err := session.allows(next.URL.String()); err != nil {
				return err
			}
		}
		if via[0].URL.Scheme == "https" && next.URL.Scheme != "https" {
			return errors.New("站源会话不允许降级到 HTTP")
		}
		stripCrossOriginCredentials(request.URL, next)
		if base.CheckRedirect != nil {
			return base.CheckRedirect(next, via)
		}
		return nil
	}
	return &client
}
