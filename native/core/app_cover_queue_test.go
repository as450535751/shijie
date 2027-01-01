package core

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestCoverQueueWaitDoesNotConsumeDownloadTimeout(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		writer.Header().Set("Content-Type", "image/png")
		_, _ = writer.Write([]byte("\x89PNG\r\n\x1a\ncover"))
	}))
	defer server.Close()
	previous := nativeCoverDownloadTimeout
	nativeCoverDownloadTimeout = 80 * time.Millisecond
	defer func() { nativeCoverDownloadTimeout = previous }()
	cache := newNativeCoverCache(t.TempDir(), &Downloader{client: server.Client()})
	for index := 0; index < cap(cache.slots); index++ {
		cache.slots <- struct{}{}
	}
	done := make(chan error, 1)
	go func() {
		_, err := cache.loadAddress(context.Background(), LibraryDrama{ID: "queued", Cover: server.URL + "/cover.png"}, false)
		done <- err
	}()
	time.Sleep(3 * nativeCoverDownloadTimeout)
	select {
	case err := <-done:
		t.Fatalf("cover returned while waiting for a slot: %v", err)
	default:
	}
	for index := 0; index < cap(cache.slots); index++ {
		<-cache.slots
	}
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("cover failed after slot became free: %v", err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("cover did not finish after slot became free")
	}
}

func TestCoverQueueCancelExitsWhileWaiting(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		writer.Header().Set("Content-Type", "image/png")
		_, _ = writer.Write([]byte("\x89PNG\r\n\x1a\ncover"))
	}))
	defer server.Close()
	cache := newNativeCoverCache(t.TempDir(), &Downloader{client: server.Client()})
	for index := 0; index < cap(cache.slots); index++ {
		cache.slots <- struct{}{}
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		_, err := cache.loadAddress(ctx, LibraryDrama{ID: "cancel-queued", Cover: server.URL + "/cover.png"}, false)
		done <- err
	}()
	time.Sleep(50 * time.Millisecond)
	cancel()
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("err = %v, want context.Canceled", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("queued cover did not exit after parent cancel")
	}
	for index := 0; index < cap(cache.slots); index++ {
		<-cache.slots
	}
}
