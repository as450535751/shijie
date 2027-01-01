package core

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func sharedMP4Fixture(payload int) (ftyp, moov, mdat []byte) {
	ftyp = cencTestBox("ftyp", []byte("isom\x00\x00\x00\x00isom"))
	entries := cencTestBox("stsd", []byte{0, 0, 0, 0, 0, 0, 0, 1}, cencTestBox("avc1", make([]byte, 78)))
	moov = cencTestBox("moov", cencTestBox("trak", cencTestBox("mdia", cencTestBox("minf", cencTestBox("stbl", entries)))))
	data := make([]byte, payload)
	for i := range data {
		data[i] = byte(i % 251)
	}
	mdat = cencTestBox("mdat", data)
	return
}

func TestNativeSharedMP4PlaybackAndTransferReuseCachedRanges(t *testing.T) {
	ftyp, moov, mdat := sharedMP4Fixture((5 << 20) + 123)
	data := bytes.Join([][]byte{ftyp, moov, mdat}, nil)
	var mu sync.Mutex
	requests := make(map[string]int)
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		requests[r.Header.Get("Range")]++
		mu.Unlock()
		w.Header().Set("ETag", `"fixture-v1"`)
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "movie.mp4", time.Time{}, bytes.NewReader(data))
	})
	configureVideoDisk(t, engine)
	media := ProviderMedia{URL: origin.URL + "/movie.mp4"}
	plan := openWarmTestPlan(t, engine, media)
	_, stream, session, _ := engine.nativeSharedPlaybackSession(plan.Session)
	job := nativeDownloadJob{ID: "shared-playback-test", Drama: LibraryDrama{ID: "fixture:one"}, Index: 1}
	if progress, err := engine.nativeWarmPlayback(context.Background(), plan.Session, 8); err != nil || progress.PrefetchedBytes != nativePreloadLimit {
		t.Fatalf("warm count %+v, error %v", progress, err)
	}
	engine.nativeAttachSharedMP4(stream, session, job.ID, media)
	client := &http.Client{Timeout: 5 * time.Second}
	const seek = (5 << 20) + 2
	body := getWarmTestBody(t, client, plan.URL, fmt.Sprintf("bytes=%d-%d", seek, seek+15), http.StatusPartialContent)
	if !bytes.Equal(body, data[seek:seek+16]) {
		t.Fatal("cache returned incorrect seek bytes")
	}
	status, err := engine.nativePlaybackCacheStatus(plan.Session)
	wantRanges := []nativeCachedBytes{{0, nativePreloadLimit}, {5 << 20, int64(len(data))}}
	if err != nil || status.Mode != "shared-mp4" || status.TotalBytes != int64(len(data)) || !reflect.DeepEqual(status.Ranges, wantRanges) {
		t.Fatalf("after seek = %+v, %v", status, err)
	}
	manager := &nativeDownloads{engine: engine, root: t.TempDir()}
	result, err := manager.transferMedia(context.Background(), job, media)
	if err != nil {
		t.Fatalf("transfer through shared range reader: %v", err)
	}
	saved, err := os.ReadFile(filepath.Join(manager.jobDirectory(job), result.file))
	if err != nil || !bytes.Equal(saved, data) {
		t.Fatalf("written media size %d, error %v", len(saved), err)
	}
	body = getWarmTestBody(t, client, plan.URL, "bytes=-10", http.StatusPartialContent)
	if !bytes.Equal(body, data[len(data)-10:]) {
		t.Fatal("suffix range differs from upstream")
	}
	wantRequests := map[string]int{
		fmt.Sprintf("bytes=0-%d", nativePreloadLimit-1): 1,
		fmt.Sprintf("bytes=%d-%d", 4<<20, (5<<20)-1):    1,
		fmt.Sprintf("bytes=%d-%d", 5<<20, len(data)-1):  1,
	}
	mu.Lock()
	matches := reflect.DeepEqual(requests, wantRequests)
	mu.Unlock()
	if !matches {
		t.Fatalf("origin requests %v, want %v", requests, wantRequests)
	}
	held, readDone := manager.openNativePlaybackDownload(context.Background(), job, media)
	readDone = sync.OnceFunc(readDone)
	t.Cleanup(readDone)
	engine.nativeReleasePlayback(plan.Session)
	if files, _ := os.ReadDir(engine.cacheDirectory); len(files) != 1 {
		t.Fatal("expected one shared cache directory")
	}
	heldRequest, _ := http.NewRequestWithContext(held, http.MethodGet, media.URL, nil)
	heldRequest.Header.Set("Range", "bytes=0-15")
	response, err := manager.nativePlaybackDownloadRequest(heldRequest, client)
	if err != nil {
		t.Fatal("held download could not read after session release")
	}
	heldBytes, err := io.ReadAll(response.Body)
	_ = response.Body.Close()
	if err != nil || !bytes.Equal(heldBytes, data[:16]) || held.Value(nativePlaybackDownloadKey{}) == nil {
		t.Fatal("held download returned incorrect bytes")
	}
	readDone()
	if engine.videoDisk.info().Bytes != int64(len(data)) {
		t.Fatal("session release discarded reusable ranges")
	}
}

func TestNativeSharedMP4UnsupportedLayoutUsesOriginalPlayback(t *testing.T) {
	ftyp, moov, mdat := sharedMP4Fixture(4096)
	data := bytes.Join([][]byte{ftyp, mdat, moov}, nil)
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("ETag", `"tail-v1"`)
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "tail.mp4", time.Time{}, bytes.NewReader(data))
	})
	engine.cacheDirectory = t.TempDir()
	media := ProviderMedia{URL: origin.URL + "/tail.mp4"}
	plan := openWarmTestPlan(t, engine, media)
	_, stream, session, _ := engine.nativeSharedPlaybackSession(plan.Session)
	engine.nativeAttachSharedMP4(stream, session, "tail", media)
	body := getWarmTestBody(t, &http.Client{Timeout: 5 * time.Second}, plan.URL, "", http.StatusOK)
	if !bytes.Equal(body, data) {
		t.Fatal("original tail-moov response differs")
	}
	status, err := engine.nativePlaybackCacheStatus(plan.Session)
	if err != nil || status.Mode != "legacy" || status.Reason != "mp4-tail-moov" || len(status.Ranges) != 0 {
		t.Fatalf("tail-moov status = %+v, %v", status, err)
	}
}

func TestNativeSharedMP4OriginVersionChangeInvalidatesRanges(t *testing.T) {
	ftyp, moov, mdat := sharedMP4Fixture(2 << 20)
	data := bytes.Join([][]byte{ftyp, moov, mdat}, nil)
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		etag := `"original"`
		if r.Header.Get("If-Range") != "" {
			etag = `"changed"`
		}
		w.Header().Set("ETag", etag)
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "movie.mp4", time.Time{}, bytes.NewReader(data))
	})
	engine.cacheDirectory = t.TempDir()
	media := ProviderMedia{URL: origin.URL + "/movie.mp4"}
	plan := openWarmTestPlan(t, engine, media)
	_, stream, session, _ := engine.nativeSharedPlaybackSession(plan.Session)
	engine.nativeAttachSharedMP4(stream, session, "version-change", media)
	client := &http.Client{Timeout: 5 * time.Second}
	request, err := http.NewRequest(http.MethodGet, plan.URL, nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Range", "bytes=1048576-1048586")
	response, err := client.Do(request)
	if err == nil {
		defer response.Body.Close()
		if body, readErr := io.ReadAll(response.Body); readErr == nil || len(body) != 0 {
			t.Fatalf("changed origin leaked %d bytes, error %v", len(body), readErr)
		}
	}
	status, err := engine.nativePlaybackCacheStatus(plan.Session)
	if err != nil || status.Mode != "legacy" || status.Reason != "media-version-changed" || len(status.Ranges) != 0 {
		t.Fatalf("changed origin status = %+v, %v", status, err)
	}
	body := getWarmTestBody(t, client, plan.URL, "bytes=1048576-1048586", http.StatusPartialContent)
	if !bytes.Equal(body, data[1048576:1048587]) {
		t.Fatal("legacy retry did not recover correct bytes")
	}
}

func TestNativeSharedMP4ExpiredPrefixCannotFeedDownload(t *testing.T) {
	ftyp, moov, mdat := sharedMP4Fixture(4096)
	before := bytes.Join([][]byte{ftyp, moov, mdat}, nil)
	after := append([]byte(nil), before...)
	after[0] = 1
	var changed atomic.Bool
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		body, etag := before, `"original"`
		if changed.Load() {
			body, etag = after, `"changed"`
		}
		w.Header().Set("ETag", etag)
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "movie.mp4", time.Time{}, bytes.NewReader(body))
	})
	configureVideoDisk(t, engine)
	media := ProviderMedia{URL: origin.URL + "/movie.mp4"}
	plan := openWarmTestPlan(t, engine, media)
	_, stream, session, _ := engine.nativeSharedPlaybackSession(plan.Session)
	job := nativeDownloadJob{ID: "expired-prefix"}
	engine.nativeAttachSharedMP4(stream, session, job.ID, media)
	manager := &nativeDownloads{engine: engine}
	held, release := manager.openNativePlaybackDownload(context.Background(), job, media)
	defer release()
	if held.Value(nativePlaybackDownloadKey{}) == nil {
		t.Fatal("download did not attach to the shared prefix")
	}

	key := session.videoCache.assetKey(nativeStreamAsset{address: media.URL, kind: "media"})
	session.videoCache.mu.Lock()
	version := session.videoCache.known[key]
	version.validUntil = time.Now().Add(-time.Second)
	session.videoCache.known[key] = version
	session.videoCache.mu.Unlock()
	changed.Store(true)
	client := &http.Client{Timeout: 5 * time.Second}
	request, _ := http.NewRequestWithContext(held, http.MethodGet, media.URL, nil)
	request.Header.Set("Range", "bytes=0-15")
	if response, err := manager.nativePlaybackDownloadRequest(request, client); !errors.Is(err, errSharedMediaChanged) {
		if response != nil {
			_ = response.Body.Close()
		}
		t.Fatal("expired shared prefix was accepted for download")
	}
	if got := getWarmTestBody(t, client, plan.URL, "bytes=0-15", http.StatusPartialContent); !bytes.Equal(got, after[:16]) {
		t.Fatal("playback did not fall back to the changed version")
	}
}
