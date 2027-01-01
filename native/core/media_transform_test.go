package core

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"hash/crc32"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func mediaTransformPNGChunk(name string, data []byte) []byte {
	body := binary.BigEndian.AppendUint32(nil, uint32(len(data)))
	body = append(body, name...)
	body = append(body, data...)
	return binary.BigEndian.AppendUint32(body, crc32.ChecksumIEEE(body[4:]))
}

func mediaTransformWrappedPNG(body []byte, compressed bool) []byte {
	data := append([]byte("\x89PNG\r\n\x1a\n"), mediaTransformPNGChunk("IHDR", make([]byte, 13))...)
	if body != nil {
		payload := append([]byte{0}, body...)
		if compressed {
			var packed bytes.Buffer
			packed.WriteByte(1)
			writer := zlib.NewWriter(&packed)
			_, _ = writer.Write(body)
			_ = writer.Close()
			payload = packed.Bytes()
		}
		data = append(data, mediaTransformPNGChunk("roUd", payload)...)
	}
	return append(data, mediaTransformPNGChunk("IEND", nil)...)
}

func mediaTransformTS() []byte {
	packet := make([]byte, 188)
	packet[0] = 0x47
	packet[3] = 0x10
	return bytes.Repeat(packet, 8)
}

func TestMediaTransformDecodeRejectsInvalidData(t *testing.T) {
	ctx := context.Background()
	ts := mediaTransformTS()
	if decoded, err := decodeHLS(ctx, mediaTransformWrappedPNG(ts, true), "pngChunk:roUd", false, 4096); err != nil || !bytes.Equal(decoded, ts) {
		t.Fatalf("compressed TS = %v", err)
	}
	if decoded, err := decodeHLS(ctx, mediaTransformWrappedPNG(ts, false), "pngChunk:roUd", false, 4096); err != nil || !bytes.Equal(decoded, ts) {
		t.Fatalf("plain TS = %v", err)
	}
	if decoded, err := decodeHLS(ctx, append(mediaTransformWrappedPNG(nil, false), ts...), "pngPrefix", false, 4096); err != nil || !bytes.Equal(decoded, ts) {
		t.Fatalf("PNG prefix = %v", err)
	}
	for _, rules := range []MediaTransform{
		{Playlist: "pngPrefix"},
		{Playlist: "pngChunk:IDAT"},
		{Segment: "pngChunk:bad"},
		{Segment: "unknown"},
	} {
		if err := rules.validate(); err == nil {
			t.Fatalf("accepted invalid rules %+v", rules)
		}
	}
	badCRC := mediaTransformWrappedPNG(ts, false)
	badCRC[45] ^= 1
	for name, data := range map[string][]byte{
		"crc":       badCRC,
		"truncated": mediaTransformWrappedPNG(ts, true)[:len(mediaTransformWrappedPNG(ts, true))-3],
		"bad TS":    mediaTransformWrappedPNG(append([]byte{0}, ts[1:]...), true),
		"empty":     mediaTransformWrappedPNG(nil, false),
	} {
		if _, err := decodeHLS(ctx, data, "pngChunk:roUd", false, 4096); err == nil {
			t.Errorf("accepted %s", name)
		}
	}
	if _, err := decodeHLS(ctx, mediaTransformWrappedPNG(bytes.Repeat(ts, 16), true), "pngChunk:roUd", false, 4096); err == nil {
		t.Fatal("accepted oversized output")
	}
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := decodeHLS(cancelled, mediaTransformWrappedPNG(ts, true), "pngChunk:roUd", false, 4096); err != context.Canceled {
		t.Fatalf("cancel = %v", err)
	}
	media := ProviderMedia{MediaTransform: MediaTransform{Segment: "pngPrefix"}, Playlist: "#EXTM3U\n" + strings.Repeat(" ", hlsPlaylistLimit)}
	if err := media.validateTransforms(); !errors.Is(err, errWrappedMedia) {
		t.Fatalf("oversized inline playlist: %v", err)
	}
	media.Playlist, media.CENCKey = "", []byte{1}
	if err := (ProviderMedia{Variants: []ProviderMedia{media}}).validateTransforms(); !errors.Is(err, errMediaTransform) {
		t.Fatalf("incompatible variant: %v", err)
	}
}

func TestMediaTransformSkipsUnsupportedHLSAssets(t *testing.T) {
	const playlist = `#EXTM3U
#EXT-X-BYTERANGE:188@0
range.jpg
#EXTINF:1,
plain.ts
#EXT-X-KEY:METHOD=AES-128,URI="key.key"
#EXTINF:1,
encrypted.jpg
#EXT-X-KEY:METHOD=NONE
#EXTINF:1,
wrapped.png
#EXT-X-MAP:URI="init.mp4"
#EXTINF:1,
mapped.jpg
#EXT-X-ENDLIST`
	rules := MediaTransform{Segment: "pngPrefix"}
	session := &nativeStreamSession{transform: rules, assets: map[string]nativeStreamAsset{}}
	stream := &nativeStreamServer{downloader: &Downloader{}}
	rewritten, err := stream.nativeRewrite("token", session, playlist, "https://cdn.example/index.m3u8")
	if err != nil {
		t.Fatal(err)
	}
	transformed := 0
	for _, asset := range session.assets {
		if asset.transform != "" {
			transformed++
		}
	}
	if transformed != 2 || strings.Contains(rewritten, "range.jpg") {
		t.Fatalf("rewritten assets=%d playlist=%s", transformed, rewritten)
	}
	manager := &nativeDownloads{}
	bundle, err := manager.downloadBundle(context.Background(), ProviderMedia{
		URL:            "https://cdn.example/index.m3u8",
		Playlist:       playlist,
		MediaTransform: rules,
	}, 0)
	if err != nil {
		t.Fatal(err)
	}
	transformed = 0
	for _, asset := range bundle.assets {
		if asset.transform != "" {
			transformed++
		}
	}
	if transformed != 2 {
		t.Fatalf("download transformed assets=%d", transformed)
	}
}

func TestMediaTransformModuleField(t *testing.T) {
	module, err := readModule(writeTestModule(t,
		`{"id":"transform-module","name":"transform","runtime":"js","api":1,"adult":false,"hosts":["cdn.example"]}`,
		`module.exports={resolveMedia(){return {url:"https://cdn.example/index.png",mediaTransform:{playlist:"pngChunk:roUd",segment:"pngPrefix"},variants:[{url:"https://cdn.example/other.png",mediaTransform:{segment:"pngChunk:roUd"}}]};}};`))
	if err != nil {
		t.Fatal(err)
	}
	media, err := module.provider(&moduleTestHost{}).ResolveMedia(context.Background(), Task{})
	if err != nil || media.MediaTransform.Playlist != "pngChunk:roUd" ||
		media.MediaTransform.Segment != "pngPrefix" || len(media.Variants) != 1 ||
		media.Variants[0].MediaTransform.Segment != "pngChunk:roUd" {
		t.Fatalf("media transform = %+v, %v", media, err)
	}
}

func TestMediaTransformPlaybackAndRange(t *testing.T) {
	ts := mediaTransformTS()
	playlist := "#EXTM3U\n#EXTINF:5,\nclip.png\n#EXT-X-ENDLIST\n"
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		var body []byte
		switch request.URL.Path {
		case "/index.png":
			body = mediaTransformWrappedPNG([]byte(playlist), true)
		case "/clip.png":
			body = mediaTransformWrappedPNG(ts, true)
		default:
			http.NotFound(writer, request)
			return
		}
		writer.Header().Set("Content-Type", "image/png")
		_, _ = writer.Write(body)
	}))
	defer server.Close()
	stream, err := newNativeStreamServer(&Downloader{client: server.Client()})
	if err != nil {
		t.Fatal(err)
	}
	defer stream.server.Close()
	entry, token := stream.nativeOpen("transform-test", ProviderMedia{
		URL:            server.URL + "/index.png",
		Referer:        "https://site.example/watch",
		MediaTransform: MediaTransform{Playlist: "pngChunk:roUd", Segment: "pngChunk:roUd"},
	})
	defer stream.nativeRelease(token)
	serve := func(method, address, byteRange string) *httptest.ResponseRecorder {
		request := httptest.NewRequest(method, address, nil)
		if byteRange != "" {
			request.Header.Set("Range", byteRange)
		}
		writer := httptest.NewRecorder()
		stream.nativeServe(writer, request)
		return writer
	}
	entryResponse := serve(http.MethodGet, entry, "")
	if entryResponse.Code != http.StatusOK || !strings.HasPrefix(entryResponse.Body.String(), "#EXTM3U\n") {
		t.Fatalf("entry = %d %q", entryResponse.Code, entryResponse.Body.String())
	}
	var segment string
	for _, line := range strings.Split(entryResponse.Body.String(), "\n") {
		if strings.HasPrefix(line, "http://") {
			segment = line
			break
		}
	}
	if segment == "" {
		t.Fatal("rewritten segment missing")
	}
	response := serve(http.MethodGet, segment, "bytes=188-375")
	if response.Code != http.StatusPartialContent || response.Header().Get("Content-Range") != "bytes 188-375/1504" ||
		!bytes.Equal(response.Body.Bytes(), ts[188:376]) {
		t.Fatalf("range = %d %v", response.Code, response.Header())
	}
	head := serve(http.MethodHead, segment, "")
	if head.Code != http.StatusOK || head.Body.Len() != 0 || head.Header().Get("Content-Length") != "1504" {
		t.Fatalf("head = %d %v", head.Code, head.Header())
	}
}

func TestMediaTransformWarmAndDownload(t *testing.T) {
	ts := mediaTransformTS()
	playlist := "#EXTM3U\n#EXTINF:5,\nclip.png\n#EXT-X-ENDLIST\n"
	origin, engine := newWarmTestOrigin(t, func(writer http.ResponseWriter, request *http.Request) {
		switch request.URL.Path {
		case "/index.png":
			_, _ = writer.Write(mediaTransformWrappedPNG([]byte(playlist), true))
		case "/clip.png":
			_, _ = writer.Write(mediaTransformWrappedPNG(ts, true))
		default:
			http.NotFound(writer, request)
		}
	})
	media := ProviderMedia{
		URL:            origin.URL + "/index.png",
		MediaTransform: MediaTransform{Playlist: "pngChunk:roUd", Segment: "pngChunk:roUd"},
	}
	plan := openWarmTestPlan(t, engine, media)
	warmed, err := engine.nativeWarmPlayback(context.Background(), plan.Session, 5)
	if err != nil || warmed.PrefetchedSeconds < 5 || warmed.PrefetchedBytes <= 0 {
		t.Fatalf("warm = %+v, %v", warmed, err)
	}
	manager := newTestDownloadManager(t, "transform-download")
	manager.engine = &nativeEngine{downloader: &Downloader{client: origin.Client()}}
	job := nativeDownloadJob{ID: "wrapped"}
	result, err := manager.transferMedia(context.Background(), job, media)
	if err != nil || result.file != "index.m3u8" {
		t.Fatalf("download = %+v, %v", result, err)
	}
	index, err := os.ReadFile(filepath.Join(manager.jobDirectory(job), "index.m3u8"))
	if err != nil || !strings.HasPrefix(string(index), "#EXTM3U\n") {
		t.Fatalf("downloaded index = %q, %v", index, err)
	}
	segments, err := filepath.Glob(filepath.Join(manager.jobDirectory(job), "*.ts"))
	if err != nil || len(segments) != 1 {
		t.Fatalf("downloaded segments = %v, %v", segments, err)
	}
	segment, err := os.ReadFile(segments[0])
	if err != nil || !bytes.Equal(segment, ts) {
		t.Fatalf("downloaded segment = %v, %v", err, len(segment))
	}
}

func TestMediaTransformModuleReusesDecodedPlaylist(t *testing.T) {
	const playlist = "#EXTM3U\n#EXTINF:5,\nclip.png\n#EXT-X-ENDLIST"
	var requests atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, req *http.Request) {
		if requests.Add(1) != 1 || req.Header.Get("Cookie") != "fixture=ok" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		_, _ = w.Write(mediaTransformWrappedPNG([]byte(playlist), true))
	})
	module, err := readModule(writeTestModule(t,
		`{"id":"transform-host","name":"transform","runtime":"js","api":1,"adult":false,"hosts":["cdn.example"]}`,
		`module.exports = {resolveMedia() {
			const media = {url:"`+origin.URL+`/entry", credentials:{origin:"`+origin.URL+`",cookie:"fixture=ok"},
				mediaTransform:{playlist:"pngChunk:roUd",segment:"pngPrefix"}};
			media.playlist = host.fetchPlaylist(media).playlist;
			return host.finishMedia(host.prepareWebMedia(media, "fixture"));
		}};`))
	if err != nil {
		t.Fatal(err)
	}
	media, err := module.provider(engine.downloader).ResolveMedia(t.Context(), Task{})
	if err != nil || requests.Load() != 1 || media.Playlist != playlist || media.Duration != 5*time.Second ||
		media.MediaTransform.Segment != "pngPrefix" || media.Credentials == nil || media.Credentials.Cookie != "fixture=ok" {
		t.Fatalf("host calls=%d duration=%s rule=%q error=%v", requests.Load(), media.Duration, media.MediaTransform.Segment, err)
	}
}

func TestMediaTransformOpaqueMasterCastAndCache(t *testing.T) {
	const master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=123456\nsub/child"
	const child = "#EXTM3U\n#EXTINF:5,\nclip.jpg\n#EXT-X-ENDLIST"
	ts := mediaTransformTS()
	files := map[string][]byte{
		"/entry":        mediaTransformWrappedPNG([]byte(master), true),
		"/sub/child":    mediaTransformWrappedPNG([]byte(child), false),
		"/sub/clip.jpg": append(mediaTransformWrappedPNG(nil, false), ts...),
	}
	var segments atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, req *http.Request) {
		data, exists := files[req.URL.Path]
		if !exists || req.Header.Get("Cookie") != "fixture=ok" || req.Header.Get("Referer") != "https://site.example/watch" || req.Header.Get("Range") != "" {
			t.Errorf("unexpected upstream request for %q", req.URL.Path)
			w.WriteHeader(http.StatusForbidden)
			return
		}
		if req.URL.Path == "/sub/clip.jpg" {
			segments.Add(1)
		}
		w.Header().Set("Content-Type", "image/png")
		w.Header().Set("ETag", `"png"`)
		_, _ = w.Write(data)
	})
	media := ProviderMedia{
		URL:            origin.URL + "/entry",
		Credentials:    &MediaCredentials{Origin: origin.URL, Cookie: "fixture=ok", Referer: "https://site.example/watch"},
		MediaTransform: MediaTransform{Playlist: "pngChunk:roUd", Segment: "pngPrefix"},
	}
	fixture := newPlaybackCacheFixture(t, engine)
	plan, input := fixture.open(t, media)
	serve := func(address, byteRange string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodGet, address, nil)
		req.Host = "cast.example:8080"
		if byteRange != "" {
			req.Header.Set("Range", byteRange)
		}
		w := httptest.NewRecorder()
		engine.stream.nativeServe(w, req)
		return w
	}
	next := func(address string) string {
		t.Helper()
		res := serve(address, "")
		lines := strings.Split(res.Body.String(), "\n")
		if res.Code != 200 || len(lines) < 3 || !strings.HasPrefix(lines[2], "http://cast.example:8080/") {
			t.Fatalf("cast playlist: %d %.80s", res.Code, res.Body.String())
		}
		return lines[2]
	}
	clip := next(next(plan.URL))
	_, _, session, _ := engine.nativeSharedPlaybackSession(plan.Session)
	if session.hlsAddress != origin.URL+"/sub/child" || session.hlsTotal != int64(len(child)) {
		t.Error("the decoded child playlist was not recorded for cache validation")
	}
	fixture.command(t, input, "start")
	engine.downloads.workers.Wait()
	if status, err := engine.nativePlaybackCacheStatus(plan.Session); err != nil || status.Mode != "complete-hls" {
		t.Errorf("cache status=%+v err=%v", status, err)
	}
	res := serve(clip, "bytes=188-375")
	if res.Code != 206 || res.Header().Get("Content-Type") != "video/mp2t" || res.Header().Get("ETag") != "" ||
		!bytes.Equal(res.Body.Bytes(), ts[188:376]) || segments.Load() != 1 {
		t.Errorf("cached range status=%d type=%s segment requests=%d", res.Code, res.Header().Get("Content-Type"), segments.Load())
	}
	progress, err := engine.nativeWarmPlayback(t.Context(), plan.Session, 5)
	if err != nil || progress.PrefetchedSeconds != 5 || segments.Load() != 1 {
		t.Errorf("warm=%+v err=%v segment requests=%d", progress, err, segments.Load())
	}
	if !bytes.Equal(serve(next(next(plan.URL)), "").Body.Bytes(), ts) || segments.Load() != 1 {
		t.Error("cast did not reuse the downloaded TS segment after warming")
	}
}

func TestMediaTransformDownloadRefresh(t *testing.T) {
	ts := mediaTransformTS()
	var requests atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, req *http.Request) {
		requests.Add(1)
		_, _ = w.Write(mediaTransformWrappedPNG(ts, true))
	})
	media := ProviderMedia{URL: origin.URL + "/entry", Playlist: "#EXTM3U\n#EXTINF:5,\nclip.png?token=old\n#EXT-X-ENDLIST",
		MediaTransform: MediaTransform{Segment: "pngChunk:roUd"}}
	stale := media
	stale.MediaTransform.Segment = "pngPrefix"
	manager := newTestDownloadManager(t, "transform-refresh")
	manager.engine = engine
	manager.resolve = func(context.Context, nativeDownloadJob) (ProviderMedia, error) { return media, nil }
	job := nativeDownloadJob{ID: "wrapped", cachedMedia: &stale}
	if _, err := manager.transfer(t.Context(), job); err != nil {
		t.Fatalf("replacement route with a different rule was skipped: %v", err)
	}
	media.Playlist = strings.ReplaceAll(media.Playlist, "token=old", "token=new")
	if _, err := manager.transferMedia(t.Context(), job, media); err != nil || requests.Load() != 2 {
		t.Fatalf("signed URL refresh requests=%d err=%v", requests.Load(), err)
	}
}

func TestMediaTransformCacheCompatibility(t *testing.T) {
	media := ProviderMedia{URL: "https://cdn.example/index.m3u8", Quality: 720}
	legacy := sha256HexString(media.URL, media.Quality, media.HLSKey, media.CENCKey, "", "", "", "")
	if nativeHLSProof(media).identity() != legacy {
		t.Error("existing plain HLS cache no longer matches")
	}
	media.MediaTransform.Segment = "pngPrefix"
	if nativeHLSProof(media).identity() == legacy {
		t.Error("wrapped media reused plain HLS cache")
	}
}

func TestMediaTransformMixedRangeCache(t *testing.T) {
	prefix, ts := mediaTransformWrappedPNG(nil, false), mediaTransformTS()
	wrapped := append(prefix, ts...)
	var calls atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, req *http.Request) {
		calls.Add(1)
		_, _ = w.Write(wrapped)
	})
	fixture := newPlaybackCacheFixture(t, engine)
	playlist := fmt.Sprintf("#EXTM3U\n#EXTINF:1,\n#EXT-X-BYTERANGE:188@%d\npart.jpg\n#EXTINF:5,\npart.jpg\n#EXT-X-ENDLIST", len(prefix))
	plan, input := fixture.open(t, ProviderMedia{URL: origin.URL + "/index.m3u8", Playlist: playlist, MediaTransform: MediaTransform{Segment: "pngPrefix"}})
	fixture.command(t, input, "start")
	engine.downloads.workers.Wait()
	client := origin.Client()
	lines := strings.Split(string(getWarmTestBody(t, client, plan.URL, "", 200)), "\n")
	if len(lines) < 7 || lines[3] == lines[5] {
		t.Fatalf("mixed playlist: %v", lines)
	}
	raw := getWarmTestBody(t, client, lines[3], fmt.Sprintf("bytes=%d-%d", len(prefix), len(prefix)+187), 206)
	decoded := getWarmTestBody(t, client, lines[5], "", 200)
	if !bytes.Equal(raw, ts[:188]) || !bytes.Equal(decoded, ts) || calls.Load() != 2 {
		t.Fatalf("mixed cache: range match=%t decoded size=%d requests=%d", bytes.Equal(raw, ts[:188]), len(decoded), calls.Load())
	}
}

func TestMediaTransformDownloadSteadyProgress(t *testing.T) {
	file := filepath.Join(t.TempDir(), "part.ts")
	ts := mediaTransformTS()
	wrapped := mediaTransformWrappedPNG(ts, false)
	synctest.Test(t, func(t *testing.T) {
		client := &http.Client{Transport: networkTestRoundTrip(func(req *http.Request) (*http.Response, error) {
			reader, writer := io.Pipe()
			go func() {
				defer writer.Close()
				for _, chunk := range [][]byte{wrapped[:512], wrapped[512:1024], wrapped[1024:]} {
					select {
					case <-time.After(12 * time.Second):
					case <-req.Context().Done():
						_ = writer.CloseWithError(req.Context().Err())
						return
					}
					if _, err := writer.Write(chunk); err != nil {
						return
					}
				}
			}()
			return &http.Response{StatusCode: 200, Header: http.Header{}, Body: reader, ContentLength: int64(len(wrapped))}, nil
		})}
		manager := &nativeDownloads{engine: &nativeEngine{downloader: &Downloader{client: client}}}
		manager.rate.set(1)
		asset := nativeDownloadAsset{address: "https://cdn.example/part", transform: "pngChunk:roUd"}
		n, err := manager.downloadTransformedSegment(t.Context(), asset, "", file)
		if err != nil || n != int64(len(ts)) || manager.rate.next.IsZero() {
			t.Fatalf("steady download: bytes=%d applied rate=%t err=%v", n, !manager.rate.next.IsZero(), err)
		}
	})
}

func TestMediaTransformPrefixStreamsBeforeEOF(t *testing.T) {
	ts := bytes.Repeat(mediaTransformTS(), 32)
	wrapped := append(mediaTransformWrappedPNG(nil, false), ts...)
	resume := make(chan struct{})
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, req *http.Request) {
		if req.Header.Get("Range") != "" {
			t.Error("forwarded the decoded byte range to the PNG origin")
		}
		w.Header().Set("Content-Length", fmt.Sprint(len(wrapped)))
		_, _ = w.Write(wrapped[:8192])
		w.(http.Flusher).Flush()
		select {
		case <-resume:
			_, _ = w.Write(wrapped[8192:])
		case <-req.Context().Done():
		}
	})
	log := newDiagnosticLog(t.TempDir())
	engine.downloader.diagnostics = log
	plan := openWarmTestPlan(t, engine, ProviderMedia{
		URL:            origin.URL + "/entry",
		Playlist:       "#EXTM3U\n#EXTINF:3,\nclip.jpg?token=fixture-private\n#EXT-X-ENDLIST",
		MediaTransform: MediaTransform{Segment: "pngPrefix"},
	})
	client := &http.Client{Timeout: 5 * time.Second}
	lines := strings.Split(string(getWarmTestBody(t, client, plan.URL, "", 200)), "\n")
	if len(lines) < 3 {
		t.Fatal("missing segment")
	}
	request, err := http.NewRequestWithContext(t.Context(), http.MethodGet, lines[2], nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Range", "bytes=0-")
	response, err := client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	first := make([]byte, 188)
	if _, err := io.ReadFull(response.Body, first); err != nil || !bytes.Equal(first, ts[:188]) {
		t.Fatalf("first packet before origin finished: %v", err)
	}
	close(resume)
	tail, err := io.ReadAll(response.Body)
	if err != nil || response.StatusCode != 206 || response.ContentLength != int64(len(ts)) || !bytes.Equal(tail, ts[188:]) {
		t.Fatalf("stream: status=%d length=%d err=%v", response.StatusCode, response.ContentLength, err)
	}
	choice, stream, _, _ := engine.nativeSharedPlaybackSession(plan.Session)
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	if err := stream.server.Shutdown(ctx); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(log.path)
	if err != nil || !bytes.Contains(data, []byte("stream.segment")) || bytes.Contains(data, []byte("fixture-private")) ||
		bytes.Contains(data, []byte(choice.streamSession)) {
		t.Fatalf("missing or unsafe segment diagnostics: %v", err)
	}
}
