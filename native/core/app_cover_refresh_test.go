package core

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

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
