package core

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type playbackCacheFixture struct {
	engine  *nativeEngine
	drama   LibraryDrama
	chapter Chapter
	input   nativeInput
}

func newPlaybackCacheFixture(t *testing.T, engine *nativeEngine) playbackCacheFixture {
	t.Helper()
	const source = "complete-playback-test"
	manager := newTestDownloadManager(t, source)
	engine.downloads, manager.engine = manager, engine
	engine.cacheDirectory = t.TempDir()
	drama, chapter := testDownloadDrama(source, "drama"), testDownloadChapter(source, "drama", 1)
	return playbackCacheFixture{engine, drama, chapter, nativeInput{Command: "start", Drama: drama, Chapter: chapter, Index: 1, CacheOwner: "first"}}
}

func (fixture playbackCacheFixture) open(t *testing.T, media ProviderMedia) (nativePlan, nativeInput) {
	t.Helper()
	choice := nativePlaybackChoices(media, 0)
	choice.source, choice.dramaID, choice.episodeIndex, choice.chapter = fixture.drama.Source, fixture.drama.ID, 1, fixture.chapter
	plan, err := fixture.engine.nativeOpenPlayback(context.Background(), choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { fixture.engine.nativeReleasePlayback(plan.Session) })
	input := fixture.input
	input.PlaybackSession, input.Quality = plan.Session, plan.Quality
	return plan, input
}

func (fixture playbackCacheFixture) command(t *testing.T, input nativeInput, command string) map[string]string {
	t.Helper()
	input.Command = command
	result, err := fixture.engine.nativePlaybackCache(context.Background(), input)
	if err != nil {
		t.Fatal(err)
	}
	return result.(map[string]string)
}

func TestPlaybackCacheCompletedMP4SameURLAndOwners(t *testing.T) {
	ftyp, moov, mdat := sharedMP4Fixture(2 << 20)
	data := bytes.Join([][]byte{ftyp, mdat, moov}, nil)
	var count atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		count.Add(1)
		w.Header().Set("Content-Type", "video/mp4")
		w.Header().Set("ETag", `"video-v1"`)
		http.ServeContent(w, r, "video.mp4", time.Time{}, bytes.NewReader(data))
	})
	fixture := newPlaybackCacheFixture(t, engine)
	media := ProviderMedia{URL: origin.URL + "/video.mp4", Quality: 720}
	plan, input := fixture.open(t, media)
	client := origin.Client()
	getWarmTestBody(t, client, plan.URL, "bytes=0-31", 206)
	for _, change := range []func(*nativeInput){
		func(i *nativeInput) { i.PlaybackSession = "expired" }, func(i *nativeInput) { i.Drama.Source = "different" },
		func(i *nativeInput) { i.Index++ }, func(i *nativeInput) { i.Quality = 1080 }, func(i *nativeInput) { i.Chapter.ID += "2" },
	} {
		other := input
		change(&other)
		if _, err := engine.nativePlaybackCache(context.Background(), other); err == nil || len(engine.downloads.jobs) != 0 {
			t.Fatal("mismatched start created a job")
		}
	}
	id := fixture.command(t, input, "start")["id"]
	if id == "" {
		t.Fatal("missing cache id")
	}
	engine.downloads.workers.Wait()
	if jobs, err := engine.downloads.snapshot(); err != nil || len(jobs) != 0 {
		t.Fatalf("converter should not see temporary task: %v, %v", jobs, err)
	}
	if status, err := engine.nativePlaybackCacheStatus(plan.Session); err != nil || status.Mode != "complete-mp4" || status.TotalBytes != int64(len(data)) {
		t.Fatalf("status=%+v err=%v", status, err)
	}
	before := count.Load()
	for _, start := range []int{900000, 1600000, 16} {
		if get := getWarmTestBody(t, client, plan.URL, fmt.Sprintf("bytes=%d-%d", start, start+31), 206); !bytes.Equal(get, data[start:start+32]) {
			t.Fatal("incorrect seek bytes")
		}
	}
	if head, err := client.Head(plan.URL); err != nil {
		t.Fatal(err)
	} else {
		head.Body.Close()
		if head.ContentLength != int64(len(data)) || head.Header.Get("ETag") != `"video-v1"` {
			t.Fatal(head.Header)
		}
	}
	if count.Load() != before {
		t.Fatalf("completed seeks contacted origin %d -> %d", before, count.Load())
	}
	for _, m := range []ProviderMedia{{URL: media.URL + "?route=2", Quality: 720}, {URL: media.URL, Quality: 1080}, {URL: media.URL, Quality: 720, Referer: "https://other.example/"}, {URL: media.URL, Quality: 720, Credentials: &MediaCredentials{Origin: "https://other.example"}}} {
		otherPlan, other := fixture.open(t, m)
		other.CacheOwner = "other"
		if result := fixture.command(t, other, "start"); result["id"] != "" {
			t.Fatalf("cross-route job acquired: %v", result)
		}
		if status, _ := engine.nativePlaybackCacheStatus(otherPlan.Session); status.Mode != "legacy" {
			t.Fatalf("other route status %v", status)
		}
		engine.nativeReleasePlayback(otherPlan.Session)
	}
	if fixture.command(t, input, "hold")["state"] != "complete" {
		t.Fatal("missing complete state")
	}
	getWarmTestBody(t, client, plan.URL, "bytes=900000-900031", 206)
	if count.Load() != before+1 {
		t.Fatal("hold did not detach")
	}
	second := input
	second.CacheOwner = "second"
	if fixture.command(t, second, "start")["id"] != id {
		t.Fatal("could not reattach")
	}
	getWarmTestBody(t, client, plan.URL, "bytes=900000-900031", 206)
	if count.Load() != before+1 {
		t.Fatal("reattached seek contacted origin")
	}
	fixture.command(t, input, "discard")
	getWarmTestBody(t, client, plan.URL, "bytes=900000-900031", 206)
	if count.Load() != before+1 {
		t.Fatal("old owner detached newer owner")
	}
	job := engine.downloads.jobs[id]
	file := filepath.Join(engine.downloads.jobDirectory(job.nativeDownloadJob), job.File)
	if err := os.Truncate(file, 45); err != nil {
		t.Fatal(err)
	}
	getWarmTestBody(t, client, plan.URL, "bytes=900000-900031", 206)
	if count.Load() != before+2 {
		t.Fatal("truncated file used")
	}
	fixture.command(t, second, "discard")
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Fatalf("discard left raw file %v", err)
	}
	getWarmTestBody(t, client, plan.URL, "bytes=-8", 206)
	if count.Load() != before+3 {
		t.Fatal("discard failed to restore origin")
	}
	t.Logf("origin before complete seeks=%d, three seeks + HEAD=+0, hold=+1, reattach/old-discard=+0, truncated=+1, last-discard=+1", before)
}

func TestPlaybackCacheCompletedMP4Version(t *testing.T) {
	for _, scenario := range []string{"no-validator-first-local", "no-validator-online", "changed-validator"} {
		t.Run(scenario, func(t *testing.T) {
			ftyp, moov, mdat := sharedMP4Fixture(32768)
			data := bytes.Join([][]byte{ftyp, mdat, moov}, nil)
			var count atomic.Int32
			origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
				n := count.Add(1)
				w.Header().Set("Content-Type", "video/mp4")
				if scenario == "changed-validator" {
					tag := `"new"`
					if n == 1 {
						tag = `"old"`
					}
					w.Header().Set("ETag", tag)
				}
				http.ServeContent(w, r, "video.mp4", time.Time{}, bytes.NewReader(data))
			})
			fixture := newPlaybackCacheFixture(t, engine)
			plan, input := fixture.open(t, ProviderMedia{URL: origin.URL + "/video.mp4"})
			if scenario != "no-validator-first-local" {
				getWarmTestBody(t, origin.Client(), plan.URL, "bytes=0-15", 206)
			}
			fixture.command(t, input, "start")
			engine.downloads.workers.Wait()
			before := count.Load()
			for range 2 {
				if body := getWarmTestBody(t, origin.Client(), plan.URL, "bytes=-16", 206); !bytes.Equal(body, data[len(data)-16:]) {
					t.Fatal("incorrect bytes")
				}
			}
			want := int32(2)
			if got := count.Load() - before; got != want {
				t.Fatalf("origin delta %d want %d", got, want)
			}
			t.Logf("two identical seeks, upstream delta=%d", want)
		})
	}
}

func TestPlaybackCacheCompletedNoValidatorLocalFile(t *testing.T) {
	ftyp, moov, mdat := sharedMP4Fixture(1 << 20)
	data := bytes.Join([][]byte{ftyp, moov, mdat}, nil)
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "video.mp4", time.Time{}, bytes.NewReader(data))
	})
	manager := newTestDownloadManager(t, "complete-no-validator-test")
	engine.downloads, manager.engine = manager, engine
	root := manager.root
	filePath := filepath.Join(root, "no-validator", "media.mp4")
	if err := os.MkdirAll(filepath.Dir(filePath), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filePath, data, 0600); err != nil {
		t.Fatal(err)
	}
	id := "no-validator-id"
	manager.jobs[id] = &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: id, State: "completed", Bytes: int64(len(data))},
		File: "media.mp4", CompletedMedia: &nativeCompletedPlaybackMedia{Identity: "local", Size: int64(len(data))}}
	manager.jobs[id].CompletedMedia.ModTime = func() time.Time { info, _ := os.Stat(filePath); return info.ModTime() }()
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/video.mp4"})
	_, stream, session, _ := engine.nativeSharedPlaybackSession(plan.Session)
	session.mu.Lock()
	session.playbackCache = nativePlaybackCacheBinding{downloads: manager, id: id, owner: "no-validator", identity: "local"}
	session.mu.Unlock()
	_ = stream
	var count atomic.Int32
	client := &http.Client{Timeout: 5 * time.Second}
	for i := 0; i < 2; i++ {
		getWarmTestBody(t, client, plan.URL, "bytes=-32", 206)
	}
	if count.Load() != 0 {
		t.Fatalf("no-validator local serves contacted origin %d", count.Load())
	}
}

func TestPlaybackCacheCompletedHLSKeepsPlaylistAndSegments(t *testing.T) {
	var segments atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/index.m3u8":
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			fmt.Fprint(w, "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\npart.ts\n#EXT-X-ENDLIST\n")
		case "/part.ts":
			segments.Add(1)
			fmt.Fprint(w, "segment bytes")
		default:
			http.NotFound(w, r)
		}
	})
	fixture := newPlaybackCacheFixture(t, engine)
	plan, input := fixture.open(t, ProviderMedia{URL: origin.URL + "/index.m3u8"})
	fixture.command(t, input, "start")
	engine.downloads.workers.Wait()
	if job := engine.downloads.jobs[nativeDownloadID(fixture.drama.ID, 1)]; job == nil || job.State != "converting" || job.File != "index.m3u8" || job.HLSPlayback == nil || len(job.HLSPlayback.Assets) != 1 {
		t.Fatalf("HLS download = %+v", job)
	}
	if status, _ := engine.nativePlaybackCacheStatus(plan.Session); status.Mode != "complete-hls" || status.TotalBytes <= 0 {
		t.Fatalf("HLS status %+v", status)
	}
	client := origin.Client()
	body := getWarmTestBody(t, client, plan.URL, "", 200)
	var part string
	for line := range strings.SplitSeq(string(body), "\n") {
		if strings.HasPrefix(line, "http://") {
			part = line
		}
	}
	if part == "" || string(getWarmTestBody(t, client, part, "", 200)) != "segment bytes" || segments.Load() != 1 {
		t.Fatal("completed HLS segment was not served from the download")
	}
}

func TestPlaybackCacheIncompleteHLSHitsCompletedAndFallsBack(t *testing.T) {
	var segOne, segTwo atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/index.m3u8":
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			fmt.Fprint(w, "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\nseg-1.ts\n#EXTINF:2,\nseg-2.ts\n#EXT-X-ENDLIST\n")
		case "/seg-1.ts":
			segOne.Add(1)
			fmt.Fprint(w, "segment-one")
		case "/seg-2.ts":
			segTwo.Add(1)
			w.WriteHeader(http.StatusInternalServerError)
		default:
			http.NotFound(w, r)
		}
	})
	fixture := newPlaybackCacheFixture(t, engine)
	plan, input := fixture.open(t, ProviderMedia{URL: origin.URL + "/index.m3u8"})
	fixture.command(t, input, "start")
	engine.downloads.workers.Wait()
	if job := engine.downloads.jobs[nativeDownloadID(fixture.drama.ID, 1)]; job == nil || job.HLSPlayback == nil || len(job.HLSPlayback.Assets) == 0 {
		t.Fatalf("incomplete HLS job = %+v", job)
	}
	client := origin.Client()
	body := getWarmTestBody(t, client, plan.URL, "", 200)
	var parts []string
	for line := range strings.SplitSeq(string(body), "\n") {
		if strings.HasPrefix(line, "http://") {
			parts = append(parts, line)
		}
	}
	if len(parts) != 2 {
		t.Fatalf("unexpected playlist %q", body)
	}
	if got := string(getWarmTestBody(t, client, parts[0], "", 200)); got != "segment-one" || segOne.Load() != 1 {
		t.Fatalf("completed segment hit origin %d times, body %q", segOne.Load(), got)
	}
	before := segTwo.Load()
	response, err := client.Get(parts[1])
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusInternalServerError || segTwo.Load() != before+1 {
		t.Fatalf("incomplete segment did not fall back to origin, status %d, requests %d", response.StatusCode, segTwo.Load()-before)
	}
}

func TestPlaybackCacheHLSWarmReusesCompletedSegments(t *testing.T) {
	var segments atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/index.m3u8":
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			fmt.Fprint(w, "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\npart.ts\n#EXT-X-ENDLIST\n")
		case "/part.ts":
			segments.Add(1)
			fmt.Fprint(w, "segment bytes")
		default:
			http.NotFound(w, r)
		}
	})
	fixture := newPlaybackCacheFixture(t, engine)
	plan, input := fixture.open(t, ProviderMedia{URL: origin.URL + "/index.m3u8"})
	fixture.command(t, input, "start")
	engine.downloads.workers.Wait()
	before := segments.Load()
	progress, err := engine.nativeWarmPlayback(t.Context(), plan.Session, 4)
	if err != nil || progress.PrefetchedSeconds < 2 || segments.Load() != before {
		t.Fatalf("warm=%+v err=%v segments=%d->%d", progress, err, before, segments.Load())
	}
}

func TestPlaybackCacheHLSRejectsDifferentIdentity(t *testing.T) {
	var segments atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/index.m3u8":
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			fmt.Fprint(w, "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\npart.ts\n#EXT-X-ENDLIST\n")
		case "/part.ts":
			segments.Add(1)
			fmt.Fprint(w, "segment bytes")
		default:
			http.NotFound(w, r)
		}
	})
	fixture := newPlaybackCacheFixture(t, engine)
	plan, input := fixture.open(t, ProviderMedia{URL: origin.URL + "/index.m3u8"})
	fixture.command(t, input, "start")
	engine.downloads.workers.Wait()
	if status, _ := engine.nativePlaybackCacheStatus(plan.Session); status.Mode != "complete-hls" {
		t.Fatalf("owner status %+v", status)
	}
	otherPlan, other := fixture.open(t, ProviderMedia{URL: origin.URL + "/index.m3u8?route=2"})
	other.CacheOwner = "different-identity"
	if result := fixture.command(t, other, "start"); result["id"] != "" {
		t.Fatalf("cross-identity HLS cache acquired: %v", result)
	}
	if status, _ := engine.nativePlaybackCacheStatus(otherPlan.Session); status.Mode != "legacy" {
		t.Fatalf("cross-identity HLS status %+v", status)
	}
	client := origin.Client()
	body := getWarmTestBody(t, client, otherPlan.URL, "", 200)
	var part string
	for line := range strings.SplitSeq(string(body), "\n") {
		if strings.HasPrefix(line, "http://") {
			part = line
		}
	}
	before := segments.Load()
	if part == "" || string(getWarmTestBody(t, client, part, "", 200)) != "segment bytes" || segments.Load() != before+1 {
		t.Fatal("cross-identity segment was served from the download")
	}
}

func TestPlaybackCacheServesHLSAssetWhileDownloading(t *testing.T) {
	engine, err := newNativeEngine(t.TempDir(), t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	fixture := newPlaybackCacheFixture(t, engine)
	manager := engine.downloads
	media := ProviderMedia{URL: "https://cdn.media.example.invalid/index.m3u8"}
	plan, input := fixture.open(t, media)
	input.CacheOwner = "downloading-owner"
	if result := fixture.command(t, input, "start"); result["id"] == "" {
		t.Fatal("start returned no download id")
	}
	id := nativeDownloadID(fixture.drama.ID, 1)
	manager.mu.Lock()
	manager.jobs[id].State = "downloading"
	manager.mu.Unlock()
	directory := manager.jobDirectory(manager.jobs[id].nativeDownloadJob)
	if err := os.MkdirAll(directory, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, ".bundle"), []byte("fixture-fingerprint"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, "seg-1.ts"), []byte("segment-one"), 0600); err != nil {
		t.Fatal(err)
	}
	manager.publishHLSAsset(
		id,
		media,
		nativeDownloadBundle{quality: 0, original: map[string]string{"seg-1.ts": "https://cdn.media.example.invalid/seg-1.ts"}},
		"fixture-fingerprint",
		nativeDownloadAsset{address: "https://cdn.media.example.invalid/seg-1.ts", name: "seg-1.ts"},
		11,
	)
	_, stream, session, found := engine.nativeSharedPlaybackSession(plan.Session)
	if !found || session == nil {
		t.Fatal("playback session missing")
	}
	session.mu.Lock()
	session.hlsPlayback = nativePlaybackCacheBinding{
		downloads: manager, id: id, owner: "downloading-owner",
		identity: nativeHLSProof(media).identity(), identityURL: media.URL,
	}
	session.mu.Unlock()
	if opened, served := session.openHLSPlayback(false, "https://cdn.media.example.invalid/seg-1.ts", "segment"); !served {
		t.Fatal("downloading job did not serve its completed segment")
	} else {
		_ = opened.file.Close()
	}
	if _, missing := session.openHLSPlayback(false, "https://cdn.media.example.invalid/seg-2.ts", "segment"); missing {
		t.Fatal("incomplete segment was served from the downloading job")
	}
	_ = stream
}
