package core

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func openWarmTestPlan(t *testing.T, engine *nativeEngine, media ProviderMedia) nativePlan {
	t.Helper()
	ctx := context.WithValue(context.Background(), nativePreloadKey{}, true)
	plan, err := engine.nativeOpenPlayback(ctx, nativePlaybackChoices(media, 0))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	return plan
}

func newWarmTestOrigin(t *testing.T, handler http.HandlerFunc) (*httptest.Server, *nativeEngine) {
	t.Helper()
	origin := httptest.NewServer(handler)
	engine := &nativeEngine{downloader: &Downloader{client: origin.Client()}}
	t.Cleanup(origin.Close)
	t.Cleanup(func() {
		if engine.stream != nil {
			_ = engine.stream.server.Close()
		}
	})
	return origin, engine
}

func TestNativeWarmPlaybackHLSLoopbackReusesSegments(t *testing.T) {
	const playlist = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nseg-1.ts\n#EXTINF:4,\nseg-2.ts\n#EXTINF:4,\npartial.ts\n#EXT-X-ENDLIST\n"
	var first, second, partial atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/index.m3u8":
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			fmt.Fprint(w, playlist)
		case "/seg-1.ts":
			first.Add(1)
			fmt.Fprint(w, "segment-one")
		case "/seg-2.ts":
			second.Add(1)
			fmt.Fprint(w, "segment-two")
		case "/partial.ts":
			partial.Add(1)
			w.Header().Set("Content-Range", "bytes 0-2/12")
			w.Header().Set("ETag", `"one"`)
			w.WriteHeader(http.StatusPartialContent)
			fmt.Fprint(w, "abc")
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	})
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/index.m3u8"})
	ctx := context.Background()
	progress, err := engine.nativeWarmPlayback(ctx, plan.Session, 4)
	if want := (nativeWarmResult{int64(len(playlist) + len("segment-one")), 4}); err != nil || progress != want || first.Load() != 1 || second.Load() != 0 {
		t.Fatalf("first warm = %+v, %v; requests %d/%d", progress, err, first.Load(), second.Load())
	}
	progress, err = engine.nativeWarmPlayback(ctx, plan.Session, 12)
	if want := (nativeWarmResult{int64(len(playlist) + len("segment-one") + len("segment-two")), 8}); err != nil || progress != want || partial.Load() != 1 {
		t.Fatalf("second warm = %+v, %v, partial requests %d", progress, err, partial.Load())
	}
	client := &http.Client{Timeout: 3 * time.Second}
	body := getWarmTestBody(t, client, plan.URL, "", http.StatusOK)
	var streams []string
	for _, line := range strings.Split(string(body), "\n") {
		if strings.HasPrefix(line, "http://") {
			streams = append(streams, line)
		}
	}
	if len(streams) != 3 {
		t.Fatalf("unexpected loopback playlist %q", body)
	}
	for i, expected := range []string{"segment-one", "segment-two"} {
		if body := getWarmTestBody(t, client, streams[i], "", http.StatusOK); string(body) != expected {
			t.Fatalf("segment %d = %q", i, body)
		}
	}
	if first.Load() != 1 || second.Load() != 1 {
		t.Fatalf("loopback fetched segments again: %d/%d", first.Load(), second.Load())
	}
}

func getWarmTestBody(t *testing.T, client *http.Client, address, byteRange string, status int) []byte {
	t.Helper()
	request, err := http.NewRequest(http.MethodGet, address, nil)
	if err != nil {
		t.Fatal(err)
	}
	if byteRange != "" {
		request.Header.Set("Range", byteRange)
	}
	response, err := client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	if err != nil || response.StatusCode != status {
		t.Fatalf("status = %d, body error = %v, want %d", response.StatusCode, err, status)
	}
	return body
}

func TestNativeWarmPlaybackKeepsStartupAudioWithinSharedBudget(t *testing.T) {
	const master = "#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"main\",NAME=\"Main\",URI=\"audio.m3u8\"\n#EXT-X-STREAM-INF:BANDWIDTH=1000,AUDIO=\"main\"\nvideo.m3u8\n"
	const audio = "#EXTM3U\n#EXTINF:4,\naudio-1.aac\n#EXTINF:4,\naudio-2.aac\n#EXT-X-ENDLIST\n"
	const video = "#EXTM3U\n#EXTINF:4,\nvideo-1.ts\n#EXTINF:4,\nvideo-2.ts\n#EXT-X-ENDLIST\n"
	const firstAudio, firstVideo = "audio-1", "video-1"
	secondVideo := strings.Repeat("v", nativePreloadLimit-len(master)-len(video)-len(firstVideo)-len(audio))
	var firstAudioRequests, firstVideoRequests atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		var body string
		switch r.URL.Path {
		case "/index.m3u8":
			body = master
		case "/audio.m3u8":
			body = audio
		case "/video.m3u8":
			body = video
		case "/audio-1.aac":
			firstAudioRequests.Add(1)
			body = firstAudio
		case "/video-1.ts":
			firstVideoRequests.Add(1)
			body = firstVideo
		case "/video-2.ts":
			body = secondVideo
		default:
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Length", fmt.Sprint(len(body)))
		fmt.Fprint(w, body)
	})
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/index.m3u8"})
	got, err := engine.nativeWarmPlayback(context.Background(), plan.Session, 8)
	want := nativeWarmResult{int64(len(master) + len(audio) + len(video) + len(firstAudio) + len(firstVideo)), 4}
	if err != nil || got != want || firstAudioRequests.Load() != 1 || firstVideoRequests.Load() != 1 {
		t.Fatalf("warm = %+v, %v; audio/video requests = %d/%d", got, err, firstAudioRequests.Load(), firstVideoRequests.Load())
	}
}

func TestNativeWarmPlaybackAdaptiveMasterDoesNotAssumePlayerQuality(t *testing.T) {
	const master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000,RESOLUTION=640x360\nlow.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=2000,RESOLUTION=1280x720\nhigh.m3u8\n"
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/index.m3u8" {
			t.Errorf("warm requested unconfirmed rendition: %s", r.URL.Path)
			return
		}
		fmt.Fprint(w, master)
	})
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/index.m3u8", Quality: 720})
	got, err := engine.nativeWarmPlayback(context.Background(), plan.Session, 15)
	if err != nil || got.PrefetchedBytes != int64(len(master)) || got.PrefetchedSeconds != 0 {
		t.Fatalf("adaptive master warm = %+v, %v", got, err)
	}
}

func TestNativeWarmPlaybackMP4PrefixHasNoTimeAndReusesRange(t *testing.T) {
	data := append(warmTestMP4Header(), make([]byte, nativePreloadLimit+512)...)
	var requests atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		if r.Header.Get("Referer") != "https://example.test/watch" {
			t.Errorf("Referer = %q", r.Header.Get("Referer"))
		}
		w.Header().Set("ETag", `"fixture"`)
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "clip_30s.mp4", time.Time{}, bytes.NewReader(data))
	})
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/clip_30s.mp4", Referer: "https://example.test/watch"})
	for i := 0; i < 2; i++ {
		got, err := engine.nativeWarmPlayback(context.Background(), plan.Session, 1800)
		if err != nil || got != (nativeWarmResult{nativePreloadLimit, 0}) {
			t.Fatalf("warm %d = %+v, %v", i, got, err)
		}
	}
	body := getWarmTestBody(t, &http.Client{Timeout: 3 * time.Second}, plan.URL, "bytes=0-31", http.StatusPartialContent)
	if !bytes.Equal(body, data[:32]) || requests.Load() != 1 {
		t.Fatalf("prefix missed: %x, requests %d", body, requests.Load())
	}
}

func TestNativeWarmPlaybackCanCancelWhileWaitingAndRetainsBytes(t *testing.T) {
	const playlist = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nfirst.ts\n#EXTINF:4,\nslow.ts\n#EXT-X-ENDLIST\n"
	started := make(chan struct{})
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/index.m3u8":
			fmt.Fprint(w, playlist)
		case "/first.ts":
			fmt.Fprint(w, "first")
		case "/slow.ts":
			close(started)
			<-r.Context().Done()
		}
	})
	plan := openWarmTestPlan(t, engine, ProviderMedia{URL: origin.URL + "/index.m3u8"})
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	type result struct {
		progress nativeWarmResult
		err      error
	}
	finished := make(chan result, 1)
	go func() {
		progress, err := engine.nativeWarmPlayback(ctx, plan.Session, 8)
		finished <- result{progress, err}
	}()
	select {
	case <-started:
	case <-ctx.Done():
		t.Fatal("slow origin request did not start")
	}
	waiting, stopWaiting := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer stopWaiting()
	if _, err := engine.nativeWarmPlayback(waiting, plan.Session, 8); !errors.Is(err, context.DeadlineExceeded) || ctx.Err() != nil {
		t.Fatalf("queued warm cancellation = %v; running context = %v", err, ctx.Err())
	}
	cancel()
	got := <-finished
	want := nativeWarmResult{int64(len(playlist) + len("first")), 4}
	if !errors.Is(got.err, context.Canceled) || got.progress != want {
		t.Fatalf("canceled warm = %+v, %v", got.progress, got.err)
	}
	progress, err := engine.nativeWarmPlayback(context.Background(), plan.Session, 4)
	if err != nil || progress != want {
		t.Fatalf("warm after cancellation = %+v, %v", progress, err)
	}
}

func warmTestMP4Header() []byte {
	mvhd := make([]byte, 20)
	binary.BigEndian.PutUint32(mvhd[12:16], 1000)
	binary.BigEndian.PutUint32(mvhd[16:20], 4250)
	return append(cencTestBox("ftyp", []byte("isom")), cencTestBox("moov", cencTestBox("mvhd", mvhd), cencTestBox("trak"))...)
}

func TestNativeMP4Seconds(t *testing.T) {
	header := warmTestMP4Header()
	file := append(bytes.Clone(header), cencTestBox("mdat", []byte("fixture"))...)
	if got := nativeMP4Seconds(file); got != 4.25 {
		t.Fatalf("complete MP4 seconds = %v", got)
	}
	if got := nativeMP4Seconds(header); got != 0 {
		t.Fatalf("header-only seconds = %v", got)
	}
}

func TestNativeWarmPlaybackWire(t *testing.T) {
	var input nativeInput
	err := json.Unmarshal([]byte(`{"action":"warmPlayback","playbackSession":"plan","resolveOnly":true,"targetSeconds":1800}`), &input)
	if err != nil || input.Action != "warmPlayback" || input.PlaybackSession != "plan" || !input.ResolveOnly || input.TargetSeconds != 1800 {
		t.Fatalf("wire input = %+v, %v", input, err)
	}
	body, err := json.Marshal(nativeWarmResult{})
	if err != nil || string(body) != `{"prefetchedBytes":0,"prefetchedSeconds":0}` {
		t.Fatalf("wire result = %s, %v", body, err)
	}
}

func TestNativePlaybackPinsActiveAndReservesSlot(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{}}
	t.Cleanup(func() { _ = engine.stream.server.Close() })
	media := ProviderMedia{URL: "https://media.example/index.m3u8"}
	pinned := openWarmTestPlan(t, engine, media)
	if err := engine.nativePinPlayback(pinned.Session); err != nil {
		t.Fatal(err)
	}
	for range nativeStreamCapacity + 1 {
		openWarmTestPlan(t, engine, media)
	}
	if len(engine.playbacks) != nativeStreamCapacity-1 {
		t.Fatalf("speculative occupancy = %d", len(engine.playbacks))
	}
	active, err := engine.nativeOpenPlayback(context.Background(), nativePlaybackChoices(media, 0))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(active.Session) })
	if len(engine.playbacks) != nativeStreamCapacity || engine.nativePinPlayback(pinned.Session) != nil {
		t.Fatalf("foreground admission lost pinned plan or reserved slot: %d", len(engine.playbacks))
	}
}
