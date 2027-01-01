package core

import (
	"crypto/rand"
	"errors"
	"net"
	"net/http"
	"net/url"
	"sync"
	"time"
)

const pacCacheTTL = 30 * time.Second

type pacScript struct {
	source      string
	expires     time.Time
	timer       *time.Timer
	results     map[string]pacResult
	lookups     sync.WaitGroup
	redirectURL func() (string, error)
	server      *http.Server
}

func pacScriptLocked(source string) *pacScript {
	if current := pacCache.scripts[source]; current != nil {
		if time.Now().Before(current.expires) {
			return current
		}
		current.retireLocked()
	}
	script := &pacScript{source: source, expires: time.Now().Add(pacCacheTTL), results: map[string]pacResult{}}
	script.redirectURL = sync.OnceValues(script.startRedirect)
	pacCache.scripts[source] = script
	script.timer = time.AfterFunc(pacCacheTTL, func() {
		pacCache.Lock()
		if pacCache.scripts[source] == script {
			script.retireLocked()
		}
		pacCache.Unlock()
	})
	return script
}

func (s *pacScript) retireLocked() {
	delete(pacCache.scripts, s.source)
	s.timer.Stop()
	go func() {
		s.lookups.Wait()
		if s.server != nil {
			_ = s.server.Close()
		}
	}()
}

func (s *pacScript) startRedirect() (string, error) {
	address, err := url.Parse(s.source)
	if err != nil || address.Hostname() == "" || (address.Scheme != "http" && address.Scheme != "https") {
		return "", errors.New("自动代理脚本地址无效")
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return "", errors.New("无法初始化本机自动代理服务")
	}
	host, path := listener.Addr().String(), "/"+rand.Text()+".pac"
	s.server = &http.Server{
		ReadHeaderTimeout: 2 * time.Second, IdleTimeout: 5 * time.Second, MaxHeaderBytes: 8192,
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodGet || r.Host != host || r.RequestURI != path {
				http.NotFound(w, r)
				return
			}
			w.Header().Set("Cache-Control", "no-store")
			w.Header().Set("Location", s.source)
			w.WriteHeader(http.StatusTemporaryRedirect)
		}),
	}
	go s.server.Serve(listener)
	return "http://" + host + path, nil
}
