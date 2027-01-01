package core

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func configureVideoDisk(t *testing.T, engine *nativeEngine) {
	t.Helper()
	data := testDataEngine(t, t.TempDir(), t.TempDir(), t.TempDir())
	engine.directory, engine.cacheDirectory = data.directory, data.cacheDirectory
	engine.covers, engine.downloads = data.covers, data.downloads
	engine.initVideoDiskCache()
	if engine.videoDisk == nil {
		t.Fatal("video cache initialization")
	}
}

func TestVideoDiskLimitsRestartAndClear(t *testing.T) {
	engine := &nativeEngine{}
	configureVideoDisk(t, engine)
	cache := engine.videoDisk
	if cache.info() != (nativeVideoCacheInfo{Capacity: nativeVideoCacheDefault}) {
		t.Fatal("default capacity")
	}
	for _, invalid := range []int64{-1, nativeVideoCacheMax + 1} {
		if cache.setCapacity(invalid) == nil {
			t.Fatal("capacity bounds")
		}
	}
	if cache.setCapacity(8) != nil {
		t.Fatal("set capacity")
	}
	key, version := nativeVideoCacheKey("movie"), nativeVideoCacheKey("v1")
	generation, _, _ := cache.start(key)
	for _, offset := range []int64{0, 4, 8} {
		if offset == 8 {
			if got, _ := cache.read(key, version, 0, 4); len(got) != 4 {
				t.Fatal("refresh recency")
			}
		}
		cache.write(generation, key, version, offset, []byte("data"))
	}
	if got, next := cache.read(key, version, 4, 12); len(got) != 0 || next != 8 || cache.info().Bytes != 8 {
		t.Fatal("least recently used eviction")
	}
	partial := filepath.Join(cache.directory, ".cache-write-test")
	writeDataFile(t, partial)
	engine.initVideoDiskCache()
	cache = engine.videoDisk
	if cache.info() != (nativeVideoCacheInfo{Bytes: 8, Capacity: 8}) {
		t.Fatal("reload disk capacity and ranges")
	}
	if _, err := os.Stat(partial); !os.IsNotExist(err) {
		t.Fatal("incomplete file cleanup")
	}
	if cache.setCapacity(4) != nil || cache.info().Bytes != 4 {
		t.Fatal("capacity reduction")
	}
	download := filepath.Join(engine.downloads.root, "movie.mp4")
	data := filepath.Join(engine.directory, "settings.json")
	writeDataFile(t, download)
	writeDataFile(t, data)
	if engine.clearCache() != nil || engine.cacheBytes() != 0 || cache.info().Bytes != 0 {
		t.Fatal("clear all caches")
	}
	cache.write(generation, key, version, 0, []byte("late"))
	if cache.info().Bytes != 0 {
		t.Fatal("old request wrote after clear")
	}
	for _, path := range []string{download, data, cache.settings} {
		if _, err := os.Stat(path); err != nil {
			t.Fatal("clearing affected persistent files")
		}
	}
	if cache.setCapacity(0) != nil {
		t.Fatal("disable")
	}
	engine.initVideoDiskCache()
	if engine.videoDisk.info().Capacity != 0 {
		t.Fatal("disabled capacity was reset")
	}
}

func TestVideoDiskBridge(t *testing.T) {
	engine := &nativeEngine{}
	configureVideoDisk(t, engine)
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = engine
	nativeState.Unlock()
	t.Cleanup(func() {
		nativeState.Lock()
		nativeState.engine = previous
		nativeState.Unlock()
	})
	for _, capacity := range []int64{nativeVideoCacheMax, 0, nativeVideoCacheDefault} {
		for _, set := range []bool{true, false} {
			input := map[string]any{"action": "videoCache"}
			if set {
				input["videoCacheBytes"] = capacity
			}
			encoded, _ := json.Marshal(input)
			var result struct {
				OK   bool                 `json:"ok"`
				Data nativeVideoCacheInfo `json:"data"`
			}
			if json.Unmarshal([]byte(NativeRequest(string(encoded))), &result) != nil ||
				!result.OK || result.Data.Capacity != capacity || result.Data.Bytes != 0 {
				t.Fatal("video cache bridge round trip")
			}
		}
	}
}

func TestVideoDiskRefusesOverlappingStorage(t *testing.T) {
	cache := t.TempDir()
	for _, root := range []string{cache, filepath.Join(cache, "downloads"), filepath.Dir(cache)} {
		engine := testDataEngine(t, t.TempDir(), cache, root)
		engine.initVideoDiskCache()
		if engine.videoDisk != nil || engine.clearCache() == nil {
			t.Fatal("download and cache roots overlap")
		}
	}
}

func TestVideoDiskMP4SeekReopenAndVersionChange(t *testing.T) {
	var gets, heads, version atomic.Int32
	var downloaded atomic.Int64
	data := []byte(strings.Repeat("abcdefgh", 1024))
	updated := bytes.Repeat([]byte("x"), len(data))
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		body := data
		if version.Load() == 1 {
			body = updated
		}
		if r.Method == http.MethodHead {
			heads.Add(1)
		} else {
			gets.Add(1)
			start, end, ok := cencRequestRange(r.Header.Get("Range"), int64(len(body)))
			if ok {
				downloaded.Add(end - start + 1)
			}
		}
		w.Header().Set("ETag", fmt.Sprintf(`"v%d"`, version.Load()))
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "movie.mp4", time.Time{}, bytes.NewReader(body))
	})
	configureVideoDisk(t, engine)
	media := ProviderMedia{URL: origin.URL + "/movie.mp4"}
	plan := openWarmTestPlan(t, engine, media)
	client := &http.Client{Timeout: 5 * time.Second}
	fetch := func(first, last int, want []byte) {
		t.Helper()
		got := getWarmTestBody(t, client, plan.URL, fmt.Sprintf("bytes=%d-%d", first, last), http.StatusPartialContent)
		if !bytes.Equal(got, want[first:last+1]) {
			t.Fatal("seek bytes")
		}
	}
	fetch(2048, 4095, data)
	fetch(2500, 3000, data)
	if gets.Load() != 1 || heads.Load() != 0 {
		t.Fatal("same session hit requested origin")
	}
	fetch(1024, 5119, data)
	if downloaded.Load() != 4096 {
		t.Fatal("overlapping ranges re-downloaded")
	}
	engine.nativeReleasePlayback(plan.Session)
	plan = openWarmTestPlan(t, engine, media)
	fetch(1024, 5119, data)
	if heads.Load() != 1 || downloaded.Load() != 4096 {
		t.Fatal("reopen should validate once and reuse ranges")
	}
	engine.nativeReleasePlayback(plan.Session)
	version.Store(1)
	plan = openWarmTestPlan(t, engine, media)
	fetch(1024, 5119, updated)
	if downloaded.Load() != 8192 {
		t.Fatal("new etag was not fetched")
	}
	if engine.videoDisk.setCapacity(0) != nil {
		t.Fatal("disable cache")
	}
	fetch(1024, 5119, updated)
	fetch(1024, 5119, updated)
	if engine.videoDisk.info().Bytes != 0 || downloaded.Load() != 16384 {
		t.Fatal("cache disabled")
	}
}

func TestVideoDiskConcurrentRequests(t *testing.T) {
	var gets atomic.Int32
	data := bytes.Repeat([]byte("a"), 64<<10)
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		gets.Add(1)
		w.Header().Set("ETag", `"first"`)
		http.ServeContent(w, r, "movie.mp4", time.Time{}, bytes.NewReader(data))
	})
	configureVideoDisk(t, engine)
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/movie.mp4"})
	client := &http.Client{Timeout: 5 * time.Second}
	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() {
			response, err := client.Get(plan.URL)
			if err != nil {
				t.Error("concurrent request")
				return
			}
			defer response.Body.Close()
			got, err := io.ReadAll(response.Body)
			if err != nil || !bytes.Equal(got, data) {
				t.Error("concurrent response")
			}
		})
	}
	wg.Wait()
	if gets.Load() != 1 {
		t.Fatal("duplicate concurrent fetch")
	}
}

func TestVideoDiskConcurrentOlderResponseDoesNotReplaceNewVersion(t *testing.T) {
	started := make(chan struct{})
	finish := make(chan struct{})
	resume := sync.OnceFunc(func() { close(finish) })
	var requests atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		data, etag := "new data", `"new"`
		if requests.Add(1) == 1 {
			data, etag = "old data", `"old"`
			close(started)
			<-finish
		}
		w.Header().Set("ETag", etag)
		http.ServeContent(w, r, "movie.mp4", time.Time{}, strings.NewReader(data))
	})
	defer resume()
	configureVideoDisk(t, engine)
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/movie.mp4"})
	client := &http.Client{Timeout: 5 * time.Second}
	first := make(chan bool, 1)
	go func() {
		request, _ := http.NewRequest(http.MethodGet, plan.URL, nil)
		request.Header.Set("Range", "bytes=0-2")
		response, err := client.Do(request)
		if err != nil {
			first <- false
			return
		}
		defer response.Body.Close()
		got, err := io.ReadAll(response.Body)
		first <- err == nil && string(got) == "old"
	}()
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		t.Fatal("older request did not start")
	}
	const recentRange = "bytes=0-3"
	if got := getWarmTestBody(t, client, plan.URL, recentRange, http.StatusPartialContent); string(got) != "new " {
		t.Fatal("newer request did not see the new version")
	}
	resume()
	if !<-first {
		t.Fatal("in-flight request did not finish with its own response")
	}
	if got := getWarmTestBody(t, client, plan.URL, "bytes=0-2", http.StatusPartialContent); string(got) != "new" || requests.Load() != 2 {
		t.Fatal("older response displaced the cached new version")
	}
}

func TestVideoDiskInterruptedPlaybackReusesReceivedPrefix(t *testing.T) {
	var gets atomic.Int32
	data := bytes.Repeat([]byte("movie"), 80<<10)
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		gets.Add(1)
		w.Header().Set("ETag", `"one"`)
		http.ServeContent(w, r, "movie.mp4", time.Time{}, bytes.NewReader(data))
	})
	configureVideoDisk(t, engine)
	media := ProviderMedia{URL: origin.URL + "/movie.mp4"}
	plan := openWarmTestPlan(t, engine, media)
	_, stream, session, _ := engine.nativeSharedPlaybackSession(plan.Session)
	asset := nativeStreamAsset{address: media.URL, kind: "media"}
	request, _ := http.NewRequest(http.MethodGet, media.URL, nil)
	response, err := stream.nativeVideoRequest(request, &session.videoCache, asset)
	if err != nil {
		t.Fatal("initial read")
	}
	_, err = io.CopyN(io.Discard, response.Body, 64<<10)
	_ = response.Body.Close()
	if err != nil || engine.videoDisk.info().Bytes != 64<<10 {
		t.Fatal("partial block not saved")
	}
	client := &http.Client{Timeout: 5 * time.Second}
	got := getWarmTestBody(t, client, plan.URL, "bytes=512-65535", http.StatusPartialContent)
	if !bytes.Equal(got, data[512:65536]) || gets.Load() != 1 {
		t.Fatal("interrupted seek did not reuse received bytes")
	}
}

func TestVideoDiskTruncatedOriginKeepsVerifiedPrefix(t *testing.T) {
	data := bytes.Repeat([]byte("movie"), 16<<10)
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("ETag", `"one"`)
		w.Header().Set("Accept-Ranges", "bytes")
		w.Header().Set("Content-Length", fmt.Sprint(len(data)))
		_, _ = w.Write(data[:16<<10])
	})
	configureVideoDisk(t, engine)
	media := ProviderMedia{URL: origin.URL + "/movie.mp4"}
	plan := openWarmTestPlan(t, engine, media)
	_, stream, session, _ := engine.nativeSharedPlaybackSession(plan.Session)
	asset := nativeStreamAsset{address: media.URL, kind: "media"}
	request, _ := http.NewRequest(http.MethodGet, media.URL, nil)
	response, err := stream.nativeVideoRequest(request, &session.videoCache, asset)
	if err != nil {
		t.Fatal("initial read")
	}
	_, err = io.Copy(io.Discard, response.Body)
	_ = response.Body.Close()
	if err != io.ErrUnexpectedEOF || engine.videoDisk.info().Bytes != 16<<10 {
		t.Fatal("truncated response did not preserve the received prefix")
	}
	client := &http.Client{Timeout: 5 * time.Second}
	if got := getWarmTestBody(t, client, plan.URL, "bytes=0-4095", http.StatusPartialContent); !bytes.Equal(got, data[:4096]) {
		t.Fatal("received prefix was not reusable")
	}
}

func TestVideoDiskRestartVerifiesOriginAndScope(t *testing.T) {
	var gets, heads atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			gets.Add(1)
		} else {
			heads.Add(1)
		}
		w.Header().Set("ETag", `"same"`)
		http.ServeContent(w, r, "movie.mp4", time.Time{}, strings.NewReader("data"))
	})
	configureVideoDisk(t, engine)
	client := &http.Client{Timeout: 5 * time.Second}
	media := ProviderMedia{URL: origin.URL + "/movie.mp4"}
	read := func(e *nativeEngine) {
		plan := openWarmTestPlan(t, e, media)
		got := getWarmTestBody(t, client, plan.URL, "", http.StatusOK)
		if string(got) != "data" {
			t.Fatal("restarted response")
		}
		e.nativeReleasePlayback(plan.Session)
	}
	read(engine)
	restarted := &nativeEngine{
		directory: engine.directory, cacheDirectory: engine.cacheDirectory,
		downloads: engine.downloads, downloader: engine.downloader,
	}
	restarted.initVideoDiskCache()
	read(restarted)
	defer restarted.stream.server.Close()
	if gets.Load() != 1 || heads.Load() != 1 {
		t.Fatal("cold index did not revalidate")
	}
	media.Quality = 720
	read(restarted)
	if gets.Load() != 2 {
		t.Fatal("quality isolation")
	}
}

func TestVideoDiskClearDuringRead(t *testing.T) {
	release := make(chan struct{})
	resume := sync.OnceFunc(func() { close(release) })
	started := make(chan struct{})
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "video/mp4")
		w.Header().Set("Content-Length", "1024")
		w.Header().Set("ETag", `"a"`)
		_, _ = w.Write(make([]byte, 512))
		w.(http.Flusher).Flush()
		close(started)
		<-release
		_, _ = w.Write(make([]byte, 512))
	})
	defer resume()
	configureVideoDisk(t, engine)
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/movie.mp4"})
	client := &http.Client{Timeout: 5 * time.Second}
	done := make(chan bool, 1)
	go func() {
		response, err := client.Get(plan.URL)
		if err != nil {
			done <- false
			return
		}
		defer response.Body.Close()
		n, err := io.Copy(io.Discard, response.Body)
		done <- n == 1024 && err == nil
	}()
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		t.Fatal("read did not start")
	}
	if engine.clearCache() != nil {
		t.Fatal("clear during active read")
	}
	resume()
	if !<-done || engine.videoDisk.info().Bytes != 0 {
		t.Fatal("late write or interrupted playback")
	}
}

func TestVideoDiskChangedVersionWithPartialHit(t *testing.T) {
	var changed atomic.Bool
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		data := "before"
		if changed.Load() {
			data = "second"
		}
		w.Header().Set("ETag", fmt.Sprintf(`"%s"`, data))
		http.ServeContent(w, r, "movie.mp4", time.Time{}, strings.NewReader(data))
	})
	configureVideoDisk(t, engine)
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/movie.mp4"})
	client := &http.Client{Timeout: 5 * time.Second}
	getWarmTestBody(t, client, plan.URL, "bytes=0-2", http.StatusPartialContent)
	changed.Store(true)
	if got := getWarmTestBody(t, client, plan.URL, "", http.StatusOK); string(got) != "second" {
		t.Fatal("mixed cached prefix and changed media")
	}
}

func TestVideoDiskWarmRedirectRevalidatesTarget(t *testing.T) {
	var changed atomic.Bool
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		body := "before"
		switch r.URL.Path {
		case "/movie.mp4":
			target := "/one.mp4"
			if changed.Load() {
				target = "/two.mp4"
			}
			http.Redirect(w, r, target, http.StatusFound)
			return
		case "/two.mp4":
			body = "second"
		}
		w.Header().Set("ETag", `"same"`)
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "movie.mp4", time.Time{}, strings.NewReader(body))
	})
	configureVideoDisk(t, engine)
	media := ProviderMedia{URL: origin.URL + "/movie.mp4"}
	plan := openWarmTestPlan(t, engine, media)
	if progress, err := engine.nativeWarmPlayback(context.Background(), plan.Session, 4); err != nil || progress.PrefetchedBytes != 6 {
		t.Fatal("warm redirect")
	}
	_, _, session, _ := engine.nativeSharedPlaybackSession(plan.Session)
	client := &http.Client{Timeout: 5 * time.Second}
	if got := getWarmTestBody(t, client, plan.URL, "", http.StatusOK); string(got) != "before" {
		t.Fatal("initial warmed response")
	}
	key := session.videoCache.assetKey(nativeStreamAsset{address: media.URL, kind: "media"})
	session.videoCache.mu.Lock()
	version := session.videoCache.known[key]
	version.validUntil = time.Now().Add(-time.Second)
	session.videoCache.known[key] = version
	session.videoCache.mu.Unlock()
	changed.Store(true)
	if got := getWarmTestBody(t, client, plan.URL, "", http.StatusOK); string(got) != "second" {
		t.Fatal("warmed prefix was reused from a different redirect target")
	}
}

func TestVideoDiskHLSWithoutValidatorAndLive(t *testing.T) {
	var gets atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			gets.Add(1)
		}
		w.Header().Set("Content-Type", "video/mp2t")
		http.ServeContent(w, r, "segment.ts", time.Time{}, strings.NewReader("part"))
	})
	configureVideoDisk(t, engine)
	const playlist = "#EXTM3U\n#EXTINF:4,\nsegment.ts\n"
	client := &http.Client{Timeout: 5 * time.Second}
	for i, suffix := range []string{"#EXT-X-ENDLIST", "#EXT-X-ENDLIST", ""} {
		plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/index.m3u8", Playlist: playlist + suffix})
		body := getWarmTestBody(t, client, plan.URL, "", http.StatusOK)
		url := strings.Split(string(body), "\n")[2]
		for range 2 {
			if got := getWarmTestBody(t, client, url, "", http.StatusOK); string(got) != "part" {
				t.Fatal("HLS response")
			}
		}
		engine.nativeReleasePlayback(plan.Session)
		if gets.Load() != []int32{1, 2, 4}[i] {
			t.Fatal("HLS session boundary or live caching")
		}
	}
}

func TestVideoDiskHLSWarmAndReplay(t *testing.T) {
	const playlist = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\npart.ts\n#EXT-X-ENDLIST\n"
	var gets, heads, version atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodHead {
			heads.Add(1)
		} else {
			gets.Add(1)
		}
		w.Header().Set("ETag", fmt.Sprintf(`"v%d"`, version.Load()))
		w.Header().Set("Content-Type", "video/mp2t")
		http.ServeContent(w, r, "part.ts", time.Time{}, strings.NewReader(fmt.Sprintf("part%d", version.Load())))
	})
	configureVideoDisk(t, engine)
	media := ProviderMedia{URL: origin.URL + "/index.m3u8", Playlist: playlist}
	client := &http.Client{Timeout: 5 * time.Second}
	for i := range 3 {
		if i == 2 {
			version.Store(1)
		}
		plan := openWarmTestPlan(t, engine, media)
		if i == 0 {
			if _, err := engine.nativeWarmPlayback(context.Background(), plan.Session, 4); err != nil {
				t.Fatal("warm HLS")
			}
		}
		body := getWarmTestBody(t, client, plan.URL, "", http.StatusOK)
		url := strings.Split(string(body), "\n")[3]
		for range 2 {
			got := getWarmTestBody(t, client, url, "bytes=2-4", http.StatusPartialContent)
			if string(got) != fmt.Sprintf("rt%d", version.Load()) {
				t.Fatal("HLS segment version")
			}
		}
		engine.nativeReleasePlayback(plan.Session)
	}
	if gets.Load() != 2 || heads.Load() != 2 {
		t.Fatalf("HLS counts: gets=%d heads=%d", gets.Load(), heads.Load())
	}
}

func TestVideoDiskCorruptRangeAndCachePolicy(t *testing.T) {
	var gets atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		gets.Add(1)
		if r.URL.Path == "/private" {
			w.Header().Set("Cache-Control", "private, no-store")
		}
		if r.URL.Path != "/missing" {
			w.Header().Set("ETag", `"same"`)
		}
		http.ServeContent(w, r, "movie.mp4", time.Time{}, strings.NewReader("safe"))
	})
	configureVideoDisk(t, engine)
	client := &http.Client{Timeout: 5 * time.Second}
	for _, suffix := range []string{"/private", "/missing"} {
		plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + suffix})
		for range 2 {
			getWarmTestBody(t, client, plan.URL, "", http.StatusOK)
		}
		engine.nativeReleasePlayback(plan.Session)
	}
	if gets.Load() != 4 || engine.videoDisk.info().Bytes != 0 {
		t.Fatal("cache policy bypass")
	}
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/movie.mp4"})
	getWarmTestBody(t, client, plan.URL, "", http.StatusOK)
	files, _ := os.ReadDir(engine.videoDisk.directory)
	if len(files) != 1 || os.WriteFile(filepath.Join(engine.videoDisk.directory, files[0].Name()), []byte("bad!"), 0600) != nil {
		t.Fatal("prepare corrupt range")
	}
	if got := getWarmTestBody(t, client, plan.URL, "", http.StatusOK); string(got) != "safe" || gets.Load() != 6 {
		t.Fatal("corrupt range was reused")
	}
}
