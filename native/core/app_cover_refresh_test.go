package core

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"
)

func TestNativeCoverDownloadsWithSuffixHeadersAndCachesVariants(t *testing.T) {
	const referer = "https://video.example.com/watch?item=cover"
	var downloads atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/redirect" && r.URL.RawQuery == "x=a%40b" {
			http.Redirect(w, r, "/image", http.StatusFound)
			return
		}
		if r.URL.Path != "/image" || r.Referer() != referer ||
			r.UserAgent() != "Cover Agent" || r.Header.Get("Origin") != "https://video.example.com" ||
			(r.Header.Get("Cookie") != "session=one%2F" && r.Header.Get("Cookie") != "session=two%2F") {
			http.Error(w, "unexpected image request", http.StatusForbidden)
			return
		}
		downloads.Add(1)
		_, _ = w.Write([]byte("\x89PNG\r\n\x1a\ncover"))
	}))
	defer server.Close()
	cache := newNativeCoverCache(t.TempDir(), &Downloader{client: server.Client()})
	address := server.URL + "/redirect?x=a%40b@Referer=" + referer + "@User-Agent=Cover Agent@Origin=https://video.example.com@Cookie=session="
	load := func(session string) string {
		t.Helper()
		cover := NativeNormalize(Drama{ID: "example:1", Cover: address + session})
		path, err := cache.loadAddress(context.Background(), cover, false)
		if err != nil {
			t.Fatal(err)
		}
		return path
	}
	one, two := load("one%2F"), load("two%2F")
	if one == two || load("one%2F") != one || downloads.Load() != 2 {
		t.Fatalf("cache did not distinguish header variants; downloads = %d", downloads.Load())
	}
}

func TestNativeCoverDoesNotForwardSuffixHeadersAcrossOrigins(t *testing.T) {
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Referer() == "https://video.example.com/watch" || r.UserAgent() == "CoverAgent" ||
			r.Header.Get("Cookie") != "" || r.Header.Get("Origin") != "" {
			http.Error(w, "unexpected cover headers", http.StatusBadRequest)
			return
		}
		_, _ = w.Write([]byte("\x89PNG\r\n\x1a\ncover"))
	}))
	defer target.Close()
	source := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Referer() != "https://video.example.com/watch" || r.UserAgent() != "CoverAgent" ||
			r.Header.Get("Cookie") != "session=fixture" || r.Header.Get("Origin") != "https://video.example.com" {
			http.Error(w, "missing cover headers", http.StatusBadRequest)
			return
		}
		http.Redirect(w, r, target.URL+"/cover.png", http.StatusFound)
	}))
	defer source.Close()
	cache := newNativeCoverCache(t.TempDir(), &Downloader{client: source.Client()})
	drama := LibraryDrama{ID: "example:1", Cover: source.URL + "/cover@Referer=https://video.example.com/watch@User-Agent=CoverAgent@Cookie=session=fixture@Origin=https://video.example.com"}
	if _, err := cache.loadAddress(context.Background(), drama, false); err != nil {
		t.Fatal(err)
	}
}

func TestNativeCoverRepairKeepsHeaderVariantsSeparate(t *testing.T) {
	const source = "coverrepairfixture"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/new" || (r.UserAgent() != "FixtureOne" && r.UserAgent() != "FixtureTwo") {
			http.Error(w, "unexpected cover request", http.StatusForbidden)
			return
		}
		_, _ = w.Write([]byte("\x89PNG\r\n\x1a\ncover"))
	}))
	defer server.Close()
	data := t.TempDir()
	writeBrowserModuleFixture(t, data, source, fmt.Sprintf(
		`{"id":%q,"name":"Cover fixture","runtime":"js","api":1,"adult":false,"baseUrl":%q,"hosts":["127.0.0.1"],"capabilities":["cover"]}`,
		source, server.URL,
	), `exports.coverAddress = (drama) => drama.cover.replace('/old@', '/new@');`)
	engine, err := newNativeEngine(data, t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	engine.downloader.client = server.Client()
	one := LibraryDrama{ID: source + ":1", Source: source, Cover: server.URL + "/old@User-Agent=FixtureOne"}
	two := LibraryDrama{ID: one.ID, Source: source, Cover: server.URL + "/old@User-Agent=FixtureTwo"}
	engine.catalogs[source] = []LibraryDrama{one}
	engine.catalogs[source+"|other"] = []LibraryDrama{two}
	first, err := engine.loadCover(context.Background(), one, false, false)
	if err != nil {
		t.Fatal(err)
	}
	if got := engine.catalogs[source][0].Cover; got != server.URL+"/new@User-Agent=FixtureOne" {
		t.Fatalf("repaired cover = %q", got)
	}
	if got := engine.catalogs[source+"|other"][0].Cover; got != two.Cover {
		t.Fatalf("repair overwrote the other variant: %q", got)
	}
	second, err := engine.loadCover(context.Background(), two, false, false)
	if err != nil {
		t.Fatal(err)
	}
	if first["path"] == second["path"] {
		t.Fatal("cover repair reused the first variant")
	}
}

func TestStaleCoverReturnsBeforeConditionalRefresh(t *testing.T) {
	started, finish := make(chan string, 1), make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if tag := r.Header.Get("If-None-Match"); tag != "" {
			started <- tag
			select {
			case <-finish:
				w.WriteHeader(http.StatusNotModified)
			case <-r.Context().Done():
			}
			return
		}
		w.Header().Set("ETag", `"cover-v1"`)
		_, _ = w.Write([]byte("\x89PNG\r\n\x1a\ncover"))
	}))
	defer server.Close()
	defer close(finish)
	cache := newNativeCoverCache(t.TempDir(), &Downloader{client: server.Client()})
	drama := LibraryDrama{ID: "test", Cover: server.URL}
	path, err := cache.loadAddress(context.Background(), drama, false)
	if err != nil {
		t.Fatal(err)
	}
	cache.mu.Lock()
	for key, entry := range cache.entries {
		entry.updatedAt = time.Now().Add(-nativeCoverTTL - time.Hour)
		cache.entries[key] = entry
	}
	cache.mu.Unlock()
	// The server holds the refresh open, so a foreground wait would time out.
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	got, err := cache.loadAddress(ctx, drama, false)
	if err != nil || got != path {
		t.Fatalf("stale cover = %q, %v", got, err)
	}
	select {
	case tag := <-started:
		if tag != `"cover-v1"` {
			t.Fatalf("validator = %s", tag)
		}
	case <-ctx.Done():
		t.Fatal("conditional refresh did not start")
	}
	cache.mu.Lock()
	var pending *nativeCoverCall
	for _, call := range cache.pending {
		pending = call
	}
	cache.mu.Unlock()
	if pending == nil {
		t.Fatal("refresh was not in progress")
	}
	finish <- struct{}{}
	<-pending.done
	if pending.err != nil || pending.path != path {
		t.Fatalf("refresh = %q, %v", pending.path, pending.err)
	}
}

func TestCoverCancelsOnlyWhenLastWaiterLeaves(t *testing.T) {
	started, stopped := make(chan struct{}), make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-r.Context().Done()
		close(stopped)
	}))
	cache := newNativeCoverCache(t.TempDir(), &Downloader{client: server.Client()})
	defer server.Close()
	a, cancelA := context.WithCancel(context.Background())
	defer cancelA()
	b, cancelB := context.WithCancel(context.Background())
	defer cancelB()
	drama := LibraryDrama{ID: "test", Cover: server.URL}
	results := make(chan error, 2)
	go func() { _, err := cache.loadAddress(a, drama, false); results <- err }()
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("cover request did not start")
	}
	go func() { _, err := cache.loadAddress(b, drama, false); results <- err }()
	joined := false
	for deadline := time.Now().Add(time.Second); time.Now().Before(deadline); {
		cache.mu.Lock()
		for _, call := range cache.pending {
			joined = call.waiters == 2
		}
		cache.mu.Unlock()
		if joined {
			break
		}
		time.Sleep(time.Millisecond)
	}
	if !joined {
		t.Fatal("second cover caller did not join")
	}
	cancelA()
	if err := <-results; !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	cache.mu.Lock()
	var remaining *nativeCoverCall
	for _, call := range cache.pending {
		remaining = call
	}
	cache.mu.Unlock()
	if remaining == nil {
		t.Fatal("first cancellation removed the shared request")
	}
	select {
	case <-stopped:
		t.Fatal("first cancellation stopped the shared download")
	default:
	}
	cancelB()
	if err := <-results; !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	select {
	case <-stopped:
	case <-time.After(time.Second):
		t.Fatal("last cancellation did not stop the download")
	}
}
