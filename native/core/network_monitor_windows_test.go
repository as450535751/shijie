package core

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func TestWindowsNetworkResetClearsPACCache(t *testing.T) {
	d := &Downloader{proxyRouter: &proxyRouter{}}
	defer resetPlatformPACCache()
	target := &url.URL{Scheme: "https", Host: "synthetic.example.test"}
	var calls int
	resolve := func(*pacScript, *url.URL) (*url.URL, error) {
		calls++
		if calls == 2 {
			d.resetNetwork()
		}
		return &url.URL{Scheme: "http", Host: "proxy.example.test:3128"}, nil
	}
	for i := 0; i < 2; i++ {
		if _, err := cachedPACProxy(t.Context(), "test-pac", target, resolve); err != nil || calls != 1 {
			t.Fatalf("expected cached PAC result: calls=%d, err=%v", calls, err)
		}
	}
	if proxy, err := cachedPACProxy(t.Context(), "other-pac", target, resolve); !errors.Is(err, errNetworkChanged) || proxy != nil {
		t.Fatalf("late PAC result: proxy=%v, err=%v", proxy, err)
	}
	for _, script := range []string{"test-pac", "other-pac"} {
		if _, err := cachedPACProxy(t.Context(), script, target, resolve); err != nil {
			t.Fatal(err)
		}
	}
	if calls != 4 {
		t.Errorf("network reset kept a cached or pending PAC result: calls=%d", calls)
	}
}

func TestWindowsPACCacheKeepsURLSpecificResults(t *testing.T) {
	defer resetPlatformPACCache()
	first := &url.URL{Scheme: "https", Host: "synthetic.example.test", Path: "/first"}
	second := &url.URL{Scheme: "https", Host: "synthetic.example.test", Path: "/second"}
	var calls int
	resolve := func(_ *pacScript, target *url.URL) (*url.URL, error) {
		calls++
		return &url.URL{Scheme: "http", Host: target.Path[1:] + ".proxy.test:3128"}, nil
	}
	for range 2 {
		proxy, err := cachedPACProxy(t.Context(), "path-pac", first, resolve)
		if err != nil || proxy == nil || proxy.Host != "first.proxy.test:3128" {
			t.Fatalf("first PAC result = %v, %v", proxy, err)
		}
	}
	proxy, err := cachedPACProxy(t.Context(), "path-pac", second, resolve)
	if err != nil || proxy == nil || proxy.Host != "second.proxy.test:3128" {
		t.Fatalf("second PAC result = %v, %v", proxy, err)
	}
	if calls != 2 {
		t.Fatalf("path-specific PAC calls = %d, want 2", calls)
	}
}

func TestWindowsPACSharesConcurrentLookups(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		defer resetPlatformPACCache()
		target := &url.URL{Scheme: "https", Host: "synthetic.example.test", Path: "/chunk"}
		var calls atomic.Int32
		resolve := func(*pacScript, *url.URL) (*url.URL, error) {
			calls.Add(1)
			time.Sleep(100 * time.Millisecond)
			return nil, nil
		}
		done := make(chan error, 8)
		for range cap(done) {
			go func() {
				_, err := cachedPACProxy(t.Context(), "shared-pac", target, resolve)
				done <- err
			}()
		}
		for range cap(done) {
			if err := <-done; err != nil {
				t.Fatal(err)
			}
		}
		if calls.Load() != 1 {
			t.Fatalf("PAC calls = %d, want one for concurrent requests", calls.Load())
		}
	})
}

func TestWindowsPACRespectsCallerAndNetworkLifetime(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		defer resetPlatformPACCache()
		target := &url.URL{Scheme: "https", Host: "synthetic.example.test", Path: "/segment", RawQuery: "part=1"}
		const script = "reset-pac"
		var calls atomic.Int32
		release := make(chan struct{})
		resolve := func(*pacScript, *url.URL) (*url.URL, error) {
			if calls.Add(1) == 1 {
				<-release
				return &url.URL{Scheme: "http", Host: "stale.example.test:3128"}, nil
			}
			return &url.URL{Scheme: "http", Host: "current.example.test:3128"}, nil
		}
		start := time.Now()
		short, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
		defer cancel()
		fetch := func(ctx context.Context) <-chan error {
			result := make(chan error, 1)
			go func() {
				_, err := cachedPACProxy(ctx, script, target, resolve)
				result <- err
			}()
			return result
		}
		first := fetch(short)
		synctest.Wait()
		second := fetch(t.Context())
		if err := <-first; !errors.Is(err, context.DeadlineExceeded) || time.Since(start) != 20*time.Millisecond {
			t.Fatalf("short request: %v, elapsed=%s", err, time.Since(start))
		}
		synctest.Wait()
		if calls.Load() != 1 || len(second) != 0 {
			t.Fatal("one caller's timeout interrupted a shared PAC lookup")
		}
		resetPlatformPACCache()
		if err := <-second; !errors.Is(err, errNetworkChanged) || time.Since(start) != 20*time.Millisecond {
			t.Fatalf("old network: %v, elapsed=%s", err, time.Since(start))
		}
		check := func(target *url.URL) {
			t.Helper()
			result, err := cachedPACProxy(t.Context(), script, target, resolve)
			if err != nil || result == nil || result.Host != "current.example.test:3128" {
				t.Fatalf("new PAC decision: %v, %v", result, err)
			}
		}
		check(target)
		close(release)
		synctest.Wait()
		check(target)
		other := *target
		other.RawQuery = "part=2"
		check(&other)
		if calls.Load() != 3 {
			t.Fatalf("unexpected calls after reset and query change: %d", calls.Load())
		}
	})
}

func TestWindowsPACExpiryRefreshesAllTargetsTogether(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		defer resetPlatformPACCache()
		const source = "expiry-pac"
		var scripts []*pacScript
		resolve := func(script *pacScript, _ *url.URL) (*url.URL, error) {
			scripts = append(scripts, script)
			return nil, nil
		}
		lookup := func(path string) {
			t.Helper()
			target := &url.URL{Scheme: "https", Host: "synthetic.example.test", Path: path}
			if _, err := cachedPACProxy(t.Context(), source, target, resolve); err != nil {
				t.Fatal(err)
			}
		}
		lookup("/first")
		time.Sleep(pacCacheTTL - time.Millisecond)
		lookup("/second")
		lookup("/first")
		if len(scripts) != 2 || scripts[0] != scripts[1] {
			t.Fatal("targets did not reuse the same PAC script before expiry")
		}
		time.Sleep(time.Millisecond)
		synctest.Wait()
		pacCache.Lock()
		idle := pacCache.scripts[source] == nil
		pacCache.Unlock()
		if !idle || len(scripts) != 2 {
			t.Fatal("idle PAC script was not released or was refreshed in the background")
		}
		lookup("/second")
		lookup("/first")
		if len(scripts) != 4 || scripts[2] == scripts[0] || scripts[2] != scripts[3] {
			t.Fatal("expired PAC script or decisions were reused")
		}
	})
}

func TestWindowsCanceledPACDoesNotSwitchToStaticProxy(t *testing.T) {
	router := &proxyRouter{systemOverride: true, system: nativeSystemProxy{PACURL: "test-pac", HTTPS: "http://static.example.test:3128"}}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	request, _ := http.NewRequestWithContext(ctx, "GET", "https://synthetic.example.test", nil)
	if proxy, err := router.resolveSystem(request); !errors.Is(err, context.Canceled) || proxy != nil || len(router.pacFailures) != 0 {
		t.Fatalf("canceled request: proxy=%v err=%v failures=%d", proxy, err, len(router.pacFailures))
	}
}

func TestWindowsPACScriptChange(t *testing.T) {
	if testing.Short() {
		t.Skip("requires WinHTTP AutoProxy")
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		port := 31001
		if r.URL.Path == "/second.pac" {
			port = 31002
		}
		w.Header().Set("Content-Type", "application/x-ns-proxy-autoconfig")
		fmt.Fprintf(w, `function FindProxyForURL(url, host) {
			if (host == "direct.example.test") return "DIRECT";
			return "PROXY 127.0.0.1:%d";
		}`, port)
	}))
	defer server.Close()
	defer resetPlatformPACCache()
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	router := &proxyRouter{}
	engine := &nativeEngine{downloader: &Downloader{proxyRouter: router}}
	for _, step := range []struct {
		script, port string
		changed      bool
	}{
		{"/first.pac", "31001", true},
		{"/first.pac", "31001", false},
		{"/second.pac", "31002", true},
		{"/first.pac", "31001", true},
	} {
		settings := nativeSystemProxy{PAC: true, PACURL: server.URL + step.script, HTTPS: "http://127.0.0.1:31003"}
		changed, err := engine.updateSystemProxy(settings)
		if err != nil || changed != step.changed {
			t.Fatalf("%s: changed=%t err=%v", step.script, changed, err)
		}
		for _, host := range []string{"proxied.example.test", "direct.example.test"} {
			req, _ := http.NewRequestWithContext(ctx, http.MethodGet, "https://"+host+"/segment", nil)
			proxy, err := router.proxy(req)
			if err != nil || host == "direct.example.test" && proxy != nil ||
				host == "proxied.example.test" && (proxy == nil || proxy.Port() != step.port) {
				t.Fatalf("%s %s: proxy=%v err=%v", step.script, host, proxy, err)
			}
		}
	}
}

func TestWindowsPACRefreshAtSameURL(t *testing.T) {
	if testing.Short() {
		t.Skip("requires WinHTTP AutoProxy")
	}
	const script = "/rules%20v1.pac?mode=video&group=a%2Fb&group=c"
	var downloads, port atomic.Int32
	port.Store(31001)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.RequestURI != script {
			t.Errorf("unexpected PAC request: %s %q", r.Method, r.RequestURI)
			http.NotFound(w, r)
			return
		}
		downloads.Add(1)
		w.Header().Set("Content-Type", "application/x-ns-proxy-autoconfig")
		w.Header().Set("Cache-Control", "public, max-age=86400")
		current := port.Load()
		if current == 0 {
			http.NotFound(w, r)
			return
		}
		fmt.Fprintf(w, `function FindProxyForURL(url, host) {
			if ((host == "direct.example.test" && %d == 31001) || url.indexOf("local=1") != -1) return "DIRECT";
			return "PROXY 127.0.0.1:%d";
		}`, current, current)
	}))
	defer server.Close()
	defer resetPlatformPACCache()
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	router := &proxyRouter{systemOverride: true, system: nativeSystemProxy{
		PAC: true, PACURL: server.URL + script, HTTP: "http://127.0.0.1:31003",
	}}
	d := &Downloader{proxyRouter: router}
	check := func(target, want string, count int32) {
		t.Helper()
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://"+target, nil)
		if err != nil {
			t.Fatal(err)
		}
		proxy, err := router.proxy(req)
		got := ""
		if proxy != nil {
			got = proxy.Port()
		}
		if err != nil || got != want || downloads.Load() != count {
			t.Fatalf("%s: port=%q err=%v downloads=%d, want %q and %d downloads", target, got, err, downloads.Load(), want, count)
		}
	}
	const target = "video.example.test/segment"
	check(target, "31001", 1)
	check("direct.example.test/segment", "", 1)
	port.Store(31002)
	check(target, "31001", 1)
	d.resetNetwork()
	check(target, "31002", 2)
	check("direct.example.test/segment", "31002", 2)
	check(target+"?local=1", "", 2)
	check(target+"?local=0", "31002", 2)
	check("video.example.test/next", "31002", 2)
	port.Store(0)
	d.resetNetwork()
	check(target, "31003", 3)
	check(target, "31003", 3)
	port.Store(31001)
	d.resetNetwork()
	check(target, "31001", 4)
	check("direct.example.test/segment", "", 4)
}

func TestWindowsNetworkChangesDebounce(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		changes := make(chan struct{})
		defer close(changes)
		var notifications atomic.Int32
		go watchWindowsNetworkChanges(changes, func() { notifications.Add(1) })

		changes <- struct{}{}
		time.Sleep(windowsNetworkQuietPeriod / 2)
		changes <- struct{}{}
		time.Sleep(windowsNetworkQuietPeriod / 2)
		synctest.Wait()
		if got := notifications.Load(); got != 0 {
			t.Fatalf("notified before the quiet period: %d", got)
		}
		time.Sleep(windowsNetworkQuietPeriod / 2)
		synctest.Wait()
		if got := notifications.Load(); got != 1 {
			t.Fatalf("want one notification for the burst, got %d", got)
		}

		changes <- struct{}{}
		time.Sleep(windowsNetworkQuietPeriod)
		synctest.Wait()
		if got := notifications.Load(); got != 2 {
			t.Fatalf("want one notification for each burst, got %d", got)
		}
	})
}

func TestWindowsNetworkChangesCapDelay(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		changes := make(chan struct{})
		defer close(changes)
		var notifications atomic.Int32
		go watchWindowsNetworkChanges(changes, func() { notifications.Add(1) })

		deadline := time.Now().Add(windowsNetworkMaxDelay)
		for time.Now().Before(deadline) {
			changes <- struct{}{}
			time.Sleep(min(windowsNetworkQuietPeriod/2, time.Until(deadline)))
		}
		synctest.Wait()
		if got := notifications.Load(); got != 1 {
			t.Fatalf("want one notification by the maximum delay, got %d", got)
		}
	})
}
