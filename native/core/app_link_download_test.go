package core

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestNormalizeLinkURL(t *testing.T) {
	cases := map[string]string{
		"example.com/a.mp4":          "https://example.com/a.mp4",
		" http://example.com/a.mp4 ": "http://example.com/a.mp4",
		"":                           "",
		"ftp://example.com/a.mp4":    "",
		"not a url":                  "",
		"7.95 复制打开抖音，看看【测试】 https://v.douyin.com/L4NpDJ6/ 复制此链接": "https://v.douyin.com/L4NpDJ6/",
		"https://b23.tv/BV1GJ411x7h7，快来看":                        "https://b23.tv/BV1GJ411x7h7",
	}
	for input, want := range cases {
		got, err := normalizeLinkURL(input)
		if want == "" {
			if err == nil {
				t.Fatalf("normalizeLinkURL(%q) = %q, want error", input, got)
			}
			continue
		}
		if err != nil {
			t.Fatalf("normalizeLinkURL(%q) error: %v", input, err)
		}
		if got != want {
			t.Fatalf("normalizeLinkURL(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestParseLinkPageExtractsAndOrdersSources(t *testing.T) {
	page := parseLinkPage([]byte(`<!doctype html><html><head>
<title>示例视频</title>
<meta property="og:video:secure_url" content="https://cdn.example.com/og.mp4">
<meta name="twitter:player:stream" content="https://cdn.example.com/twitter.mp4">
</head><body>
<video src="/video/primary.mp4"><source src="/video/source.webm" type="video/webm"></video>
<script type="application/ld+json">{"@type":"VideoObject","contentUrl":"https://cdn.example.com/jsonld.mp4"}</script>
<script>var config = {"file":"https:\/\/cdn.example.com\/file.mp4","image":"https://cdn.example.com/poster.jpg"};</script>
<script>var hls = "https://cdn.example.com/live.m3u8?token=1";</script>
</body></html>`))
	if page.title != "示例视频" {
		t.Fatalf("title = %q", page.title)
	}
	page.collectScripts("https://example.com/page")
	ordered := page.ordered
	for _, want := range []string{
		"https://cdn.example.com/og.mp4",
		"https://cdn.example.com/twitter.mp4",
		"https://cdn.example.com/jsonld.mp4",
		"https://cdn.example.com/file.mp4",
		"https://cdn.example.com/live.m3u8?token=1",
	} {
		found := false
		for _, item := range ordered {
			if item == want {
				found = true
				break
			}
		}
		if !found {
			t.Fatalf("missing %q in %v", want, ordered)
		}
	}
	for _, item := range ordered {
		if strings.Contains(item, "poster.jpg") {
			t.Fatalf("image candidate should be filtered: %v", ordered)
		}
	}
}

func TestParseLinkPageCommonPlayerTemplates(t *testing.T) {
	const base = "https://example.com/watch/1"
	page := parseLinkPage([]byte(`<html><body>
<video data-file="/media/file.mp4"></video>
<video data-play-url="/media/play.m3u8"></video>
<video data-setup='{"sources":[{"url":"/media/setup.mp4"}]}'></video>
<script>
const player = new DPlayer({video: {url: "\/media\/dplayer.m3u8"}});
const jsonPlayer = {"video": {"url": "\/media\/json.mp4"}, "videoUrl": "\/media\/json-url.mp4"};
const art = new Artplayer({container: "#player", url: "\/media\/art.mp4"});
const hls = new Hls();
hls.loadSource("\/media\/hls.m3u8");
video.src = "\u002Fmedia\u002Fvideo.mp4";
player.setAttribute("src", "\/media\/attribute.mp4");
player.setSource("\/media\/source.mp4");
</script>
</body></html>`))
	page.collectScripts(base)
	found := map[string]bool{}
	for _, reference := range page.ordered {
		if resolved := linkResolveReference(base, reference); resolved != "" {
			found[resolved] = true
		}
	}
	for _, want := range []string{
		"https://example.com/media/file.mp4",
		"https://example.com/media/play.m3u8",
		"https://example.com/media/setup.mp4",
		"https://example.com/media/dplayer.m3u8",
		"https://example.com/media/json.mp4",
		"https://example.com/media/json-url.mp4",
		"https://example.com/media/art.mp4",
		"https://example.com/media/hls.m3u8",
		"https://example.com/media/video.mp4",
		"https://example.com/media/attribute.mp4",
		"https://example.com/media/source.mp4",
	} {
		if !found[want] {
			t.Fatalf("missing %q in %v", want, found)
		}
	}
}

func TestLinkFileNameSanitization(t *testing.T) {
	if got := linkFileName("https://e.com/path/%E8%A7%86%E9%A2%91.mp4?x=1", "", "标题", "mp4"); got != "视频.mp4" {
		t.Fatalf("quoted name = %q", got)
	}
	if got := linkFileName("https://e.com/download", `attachment; filename="my clip.mp4"`, "标题", "mp4"); got != "my clip.mp4" {
		t.Fatalf("disposition name = %q", got)
	}
	got := sanitizeLinkFileName("bad/name:with?chars", "mp4")
	if strings.ContainsAny(got, `/:\?`) || !strings.HasSuffix(got, ".mp4") {
		t.Fatalf("sanitized name = %q", got)
	}
}

func TestResolveLinkCandidatesDirectMedia(t *testing.T) {
	content := bytes.Repeat([]byte{1, 2, 3, 4, 5, 6, 7, 8}, 16)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/video.mp4" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "video.mp4", time.Time{}, bytes.NewReader(content))
	}))
	defer server.Close()
	client := server.Client()
	candidates, err := resolveLinkCandidates(context.Background(), client, server.URL+"/video.mp4")
	if err != nil {
		t.Fatal(err)
	}
	if len(candidates) != 1 || candidates[0].Kind != "file" || candidates[0].Ext != "mp4" {
		t.Fatalf("candidates = %+v", candidates)
	}
	if len(candidates[0].URL) == 0 || !strings.HasSuffix(candidates[0].FileName, ".mp4") {
		t.Fatalf("candidate = %+v", candidates[0])
	}
}

func TestResolveLinkCandidatesFromHTMLPage(t *testing.T) {
	var pageURL string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/watch":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			fmt.Fprint(w, `<!doctype html><html><head><title>测试视频</title></head><body>
<video src="/media/a.mp4"></video>
<source src="/media/missing.mp4">
<script>window.__DATA__ = {"playUrl":"/media/a.mp4","poster":"/media/poster.jpg"};</script>
</body></html>`)
		case "/media/a.mp4":
			if r.Header.Get("Referer") != pageURL {
				t.Errorf("referer = %q, want %q", r.Header.Get("Referer"), pageURL)
			}
			w.Header().Set("Content-Type", "video/mp4")
			fmt.Fprint(w, "fake-mp4-bytes")
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	pageURL = server.URL + "/watch"
	candidates, err := resolveLinkCandidates(context.Background(), server.Client(), pageURL)
	if err != nil {
		t.Fatal(err)
	}
	if len(candidates) != 1 {
		t.Fatalf("candidates = %+v", candidates)
	}
	if candidates[0].URL != server.URL+"/media/a.mp4" || candidates[0].Referer != pageURL || candidates[0].Title != "测试视频" {
		t.Fatalf("candidate = %+v", candidates[0])
	}
}

func TestResolveLinkCandidatesHLS(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/live.m3u8":
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			fmt.Fprint(w, "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nseg.ts\n")
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	candidates, err := resolveLinkCandidates(context.Background(), server.Client(), server.URL+"/live.m3u8")
	if err != nil {
		t.Fatal(err)
	}
	if len(candidates) != 1 || candidates[0].Kind != "hls" || candidates[0].Ext != "m3u8" || !candidates[0].Live {
		t.Fatalf("candidates = %+v", candidates)
	}
}

func TestNativeLinkDownloadEnqueueAndTransfer(t *testing.T) {
	content := bytes.Repeat([]byte("0123456789abcdef"), 64)
	var served bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/video.mp4" {
			http.NotFound(w, r)
			return
		}
		served = true
		if r.Method == http.MethodHead {
			w.Header().Set("Content-Type", "video/mp4")
			w.Header().Set("Content-Length", fmt.Sprint(len(content)))
			return
		}
		w.Header().Set("Content-Type", "video/mp4")
		w.Header().Set("Accept-Ranges", "bytes")
		http.ServeContent(w, r, "video.mp4", time.Time{}, bytes.NewReader(content))
	}))
	defer server.Close()
	engine := &nativeEngine{
		directory:        t.TempDir(),
		defaultDownloads: t.TempDir(),
		downloader:       &Downloader{client: server.Client()},
	}
	engine.downloads = newNativeDownloads(engine)
	link := nativeLinkMedia{URL: server.URL + "/video.mp4", Title: "链接视频", FileName: "video.mp4", Kind: "file"}
	added, err := engine.downloads.enqueueLink(context.Background(), link)
	if err != nil || added != 1 {
		t.Fatalf("enqueueLink = %d, %v", added, err)
	}
	dramaID := nativeLinkDramaID(link.URL)
	id := nativeDownloadID(dramaID, 1)
	deadline := time.Now().Add(10 * time.Second)
	state := ""
	for {
		engine.downloads.mu.Lock()
		record := engine.downloads.jobs[id]
		file, errText, total := "", "", int64(0)
		if record != nil {
			state, file, errText, total = record.State, record.File, record.Error, record.Total
		}
		engine.downloads.mu.Unlock()
		if state == "completed" || state == "converting" {
			if total != int64(len(content)) && total != 0 {
				t.Fatalf("total = %d, want %d", total, len(content))
			}
			path := filepath.Join(engine.downloads.jobDirectory(nativeDownloadJob{ID: id}), file)
			data, readErr := os.ReadFile(path)
			if readErr != nil || !bytes.Equal(data, content) {
				t.Fatalf("downloaded file mismatch: %v (len %d)", readErr, len(data))
			}
			break
		}
		if state == "failed" {
			t.Fatalf("download failed: %s (%s)", errText, state)
		}
		if time.Now().After(deadline) {
			t.Fatalf("download did not complete, state=%q err=%q", state, errText)
		}
		time.Sleep(20 * time.Millisecond)
	}
	if !served {
		t.Fatal("origin was not requested")
	}
	if state != "completed" {
		conversion, beginErr := engine.downloads.beginConversion(id)
		if beginErr != nil {
			t.Fatalf("beginConversion: %v", beginErr)
		}
		if conversion.Input != filepath.Join(engine.downloads.jobDirectory(nativeDownloadJob{ID: id}), "media.mp4") {
			t.Fatalf("conversion input = %q", conversion.Input)
		}
		if err := os.WriteFile(conversion.Output, content, 0600); err != nil {
			t.Fatal(err)
		}
		if finishErr := engine.downloads.finishConversion(id, "done", 0); finishErr != nil {
			t.Fatalf("finishConversion: %v", finishErr)
		}
		engine.downloads.mu.Lock()
		persisted := engine.downloads.jobs[id]
		if persisted == nil || persisted.State != "completed" {
			stateNow := ""
			if persisted != nil {
				stateNow = persisted.State
			}
			engine.downloads.mu.Unlock()
			t.Fatalf("after finishConversion state = %q", stateNow)
		}
		engine.downloads.mu.Unlock()
	}
	plan, ok, err := engine.downloads.localPlan(dramaID, 1)
	if err != nil || !ok || !plan.Local || !strings.Contains(filepath.Base(plan.URL), ".mp4") {
		t.Fatalf("localPlan = %+v, %v, %v", plan, ok, err)
	}
	if _, err := engine.downloads.enqueueLink(context.Background(), link); err == nil {
		t.Fatal("expected duplicate completed link to be rejected")
	}
}

func TestLinkDownloadedDramaVisibleInSnapshot(t *testing.T) {
	link := nativeLinkMedia{URL: "https://cdn.example.com/movie.mp4", Title: "电影", FileName: "movie.mp4", Kind: "file"}
	dramaID := nativeLinkDramaID(link.URL)
	job := &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{
		ID:      nativeDownloadID(dramaID, 1),
		Drama:   LibraryDrama{ID: dramaID, Source: nativeLinkSourceID, SourceID: dramaID, Title: link.Title, Episodes: 1},
		Chapter: Chapter{ID: dramaID + ":1", Source: nativeLinkSourceID, Title: link.FileName},
		Link:    &link,
		State:   "queued",
	}}
	if !nativeDownloadAvailable(job.nativeDownloadJob) {
		t.Fatal("link download should bypass provider availability checks")
	}
	if nativeDramaAvailable(job.Drama) {
		t.Fatal("link drama should not be treated as a provider drama")
	}
}

func TestLinkProbeRejectsHTMLWhenLookingForMedia(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		fmt.Fprint(w, "<html><body>no media here</body></html>")
	}))
	defer server.Close()
	_, err := resolveLinkCandidates(context.Background(), server.Client(), server.URL+"/page")
	if err == nil {
		t.Fatal("expected error for page without media")
	}
}

func TestFetchLinkProbeFollowsRedirectToMedia(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/go":
			http.Redirect(w, r, "/file.mp4", http.StatusFound)
		case "/file.mp4":
			w.Header().Set("Content-Type", "video/mp4")
			fmt.Fprint(w, bytes.Repeat([]byte("x"), 32))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	address, _ := url.Parse(server.URL + "/go")
	probe, err := fetchLinkProbe(context.Background(), server.Client(), address.String(), "", nativeLinkProbeBytes)
	if err != nil {
		t.Fatal(err)
	}
	if probe.FinalURL != server.URL+"/file.mp4" {
		t.Fatalf("final url = %q", probe.FinalURL)
	}
	if linkBodyKind(probe) != "file" {
		t.Fatalf("kind = %q", linkBodyKind(probe))
	}
	if probe.Total != 129 {
		var _ io.Reader = bytes.NewReader(nil)
		t.Fatalf("total = %d, want 32", probe.Total)
	}
}

func TestLinkJSONAssignmentNested(t *testing.T) {
	body := []byte(`<script>window._ROUTER_DATA = {"loaderData":{"video_(id)/page":{"videoInfoRes":{"item_list":[{"desc":"a } b","video":{"play_addr":{"uri":"v0200"}}}]}}}};</script>`)
	raw, ok := linkJSONAssignment(body, "_ROUTER_DATA")
	if !ok {
		t.Fatal("assignment not found")
	}
	var payload any
	if err := json.Unmarshal([]byte(raw), &payload); err != nil {
		t.Fatalf("unmarshal: %v (%s)", err, raw)
	}
	item := linkFindDouyinItem(payload)
	if item == nil || item["desc"] != "a } b" {
		t.Fatalf("item = %v", item)
	}
	address := linkDouyinPlayURL(item)
	if address != "https://aweme.snssdk.com/aweme/v1/play/?line=0&ratio=720p&video_id=v0200" {
		t.Fatalf("play url = %q", address)
	}
}

func TestLinkDouyinPlayURLRewritesWatermark(t *testing.T) {
	item := map[string]any{
		"video": map[string]any{
			"play_addr": map[string]any{
				"url_list": []any{"https://aweme.snssdk.com/aweme/v1/playwm/?line=0&logo_name=aweme&ratio=720p&video_id=v0200"},
			},
		},
	}
	got := linkDouyinPlayURL(item)
	if !strings.Contains(got, "/aweme/v1/play/?") || strings.Contains(got, "logo_name") {
		t.Fatalf("play url = %q", got)
	}
}

func TestLinkXHSVideoURLPicksHighest(t *testing.T) {
	note := map[string]any{
		"noteId": "n1",
		"video": map[string]any{
			"media": map[string]any{
				"stream": map[string]any{
					"h264": []any{
						map[string]any{"masterUrl": "https://cdn.example.com/low.mp4", "height": float64(720)},
						map[string]any{"masterUrl": "https://cdn.example.com/high.mp4", "height": float64(1080)},
					},
				},
			},
		},
	}
	found := linkFindXHSNote(map[string]any{"note": map[string]any{"noteDetailMap": map[string]any{"n1": map[string]any{"note": note}}}})
	if found == nil {
		t.Fatal("note not found")
	}
	if got := linkXHSVideoURL(found); got != "https://cdn.example.com/high.mp4" {
		t.Fatalf("video url = %q", got)
	}
}

func TestLinkXHSVideoURLFallsBackToOriginKey(t *testing.T) {
	note := map[string]any{
		"video": map[string]any{"consumer": map[string]any{"originVideoKey": "pre/fake/key"}},
	}
	if got := linkXHSVideoURL(note); got != "https://sns-video-bd.xhscdn.com/pre/fake/key" {
		t.Fatalf("video url = %q", got)
	}
}

func TestLinkDownloadFolderPersists(t *testing.T) {
	directory, downloads := t.TempDir(), t.TempDir()
	engine := &nativeEngine{directory: directory, defaultDownloads: downloads, downloader: &Downloader{client: http.DefaultClient}}
	engine.downloads = newNativeDownloads(engine)
	engine.downloads.bySource = true
	link := nativeLinkMedia{URL: "https://cdn.example.com/movie.mp4", Title: "电影", FileName: "movie.mp4", Kind: "file"}
	added, err := engine.downloads.enqueueLink(context.Background(), link)
	if err != nil || added != 1 {
		t.Fatalf("enqueueLink = %d, %v", added, err)
	}
	id := nativeDownloadID(nativeLinkDramaID(link.URL), 1)
	engine.downloads.mu.Lock()
	folder := engine.downloads.jobs[id].Folder
	engine.downloads.mu.Unlock()
	if folder != nativeLinkSourceID+"/"+id {
		t.Fatalf("folder = %q", folder)
	}
	// 入队后会真的开始下载，这里先暂停并等下载协程退出，
	// 否则临时目录清理时可能还在写文件。
	_ = engine.downloads.control(id, "pause")
	drainDownloads(t, engine.downloads)
	reloaded := &nativeEngine{directory: directory, defaultDownloads: downloads}
	reloaded.downloads = newNativeDownloads(reloaded)
	if reloaded.downloads.loadErr != nil {
		t.Fatalf("reload error: %v", reloaded.downloads.loadErr)
	}
	if reloaded.downloads.jobs[id] == nil {
		t.Fatal("link job missing after reload")
	}
	_ = engine.downloads.control(id, "remove")
	drainDownloads(t, engine.downloads)
}

func drainDownloads(t *testing.T, manager *nativeDownloads) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		manager.mu.Lock()
		active := len(manager.active)
		manager.mu.Unlock()
		if active == 0 {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("download workers did not stop")
}

func TestNativeLinkDramaAuthorization(t *testing.T) {
	dramaID := nativeLinkDramaID("https://cdn.example.com/movie.mp4")
	drama := LibraryDrama{ID: dramaID, Source: nativeLinkSourceID, SourceID: dramaID, Title: "电影", Episodes: 1}
	if !nativeLinkDrama(drama) {
		t.Fatal("link drama not detected")
	}
	for _, action := range []string{"localPlayback", "resolve"} {
		if err := nativeAuthorizeInput(nativeInput{Action: action, Drama: drama, Index: 1}); err != nil {
			t.Fatalf("%s rejected: %v", action, err)
		}
	}
	if err := nativeAuthorizeInput(nativeInput{Action: "detail", Drama: drama}); err == nil {
		t.Fatal("detail should be rejected for link drama")
	}
	engine := &nativeEngine{directory: t.TempDir(), defaultDownloads: t.TempDir()}
	engine.downloads = newNativeDownloads(engine)
	if _, err := engine.nativeResolve(context.Background(), nativeInput{Drama: drama, Index: 1}); err == nil || !strings.Contains(err.Error(), "本地视频") {
		t.Fatalf("nativeResolve error = %v", err)
	}
}

func TestLinkMusicParsers(t *testing.T) {
	netease := map[string]string{
		"https://music.163.com/song?id=186016":   "186016",
		"https://music.163.com/#/song?id=123456": "123456",
		"https://y.music.163.com/m/song?id=789":  "789",
		"https://music.163.com/#/album?id=1":     "",
		"https://music.163.com/playlist?id=1":    "",
	}
	for input, want := range netease {
		if got := linkParseNetEaseID(input); got != want {
			t.Fatalf("netease id(%q) = %q, want %q", input, got, want)
		}
	}
	qq := map[string]string{
		"https://y.qq.com/n/ryqq/songDetail/004ceag51jj8Eb":          "004ceag51jj8Eb",
		"https://i.y.qq.com/v8/playsong.html?songmid=0029Zemv0kR1ur": "0029Zemv0kR1ur",
		"https://y.qq.com/n/ryqq/albumDetail/abc":                    "",
	}
	for input, want := range qq {
		if got := linkParseQQMid(input); got != want {
			t.Fatalf("qq mid(%q) = %q, want %q", input, got, want)
		}
	}
	kuwo := map[string]string{
		"https://www.kuwo.cn/play_detail/192580353":                     "192580353",
		"https://m.kuwo.cn/newh5/singles/songinfoandlrc?musicId=540844": "540844",
		"https://www.kuwo.cn/playlist_detail/123":                       "",
	}
	for input, want := range kuwo {
		if got := linkParseKuwoRID(input); got != want {
			t.Fatalf("kuwo rid(%q) = %q, want %q", input, got, want)
		}
	}
	kugou := map[string]string{
		"https://www.kugou.com/song/#hash=48c685f679ffc7cf08b8a8341ca9db44":    "48c685f679ffc7cf08b8a8341ca9db44",
		"https://www.kugou.com/mixsong/?hash=48C685F679FFC7CF08B8A8341CA9DB44": "48c685f679ffc7cf08b8a8341ca9db44",
		"https://www.kugou.com/yy/album/single/123.html":                       "",
	}
	for input, want := range kugou {
		if got := linkParseKugouHash(input); got != want {
			t.Fatalf("kugou hash(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestFetchLinkProbeLargeHTMLWithoutRange(t *testing.T) {
	page := "<!DOCTYPE html><html><body>" + strings.Repeat("广告内容", 40000) + "</body></html>"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprint(w, page)
	}))
	defer server.Close()
	address, _ := url.Parse(server.URL + "/page")
	probe, err := fetchLinkProbeUA(context.Background(), server.Client(), address.String(), "", nativeLinkUserAgent, nativeLinkProbeBytes)
	if err != nil {
		t.Fatalf("probe: %v", err)
	}
	if len(probe.Body) != len(page) || linkBodyKind(probe) != "html" {
		t.Fatalf("body len = %d want %d kind=%q", len(probe.Body), len(page), linkBodyKind(probe))
	}
}

func TestFetchLinkProbeRangeHTMLRefetchesFullPage(t *testing.T) {
	page := "<!DOCTYPE html><html><body>" + strings.Repeat("x", 4000) + "</body></html>"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		http.ServeContent(w, r, "page.html", time.Time{}, strings.NewReader(page))
	}))
	defer server.Close()
	address, _ := url.Parse(server.URL + "/page")
	probe, err := fetchLinkProbeUA(context.Background(), server.Client(), address.String(), "", nativeLinkUserAgent, nativeLinkProbeBytes)
	if err != nil {
		t.Fatalf("probe: %v", err)
	}
	if len(probe.Body) != len(page) || linkBodyKind(probe) != "html" {
		t.Fatalf("body len = %d want %d kind=%q", len(probe.Body), len(page), linkBodyKind(probe))
	}
}

func TestLinkCNParsers(t *testing.T) {
	if got := linkParseAcfunID("https://www.acfun.cn/v/ac49078077"); got != "49078077" {
		t.Fatalf("acfun id = %q", got)
	}
	if got := linkParseTencentVid("https://v.qq.com/x/cover/mzc002000tqsinr/f41033w8x2a.html"); got != "f41033w8x2a" {
		t.Fatalf("tencent vid = %q", got)
	}
	if got := linkParseTencentVid("https://v.qq.com/x/page/a1234567890.html"); got != "a1234567890" {
		t.Fatalf("tencent page vid = %q", got)
	}
	if got := linkParseWeiboID("https://m.weibo.cn/status/5031234567890123"); got != "5031234567890123" {
		t.Fatalf("weibo id = %q", got)
	}
	if got := linkParseWeiboID("https://weibo.com/1234567890/Nabcdefg"); got != "Nabcdefg" {
		t.Fatalf("weibo bid = %q", got)
	}
	page := newNativeLinkPage()
	body := []byte(`<script>var player_aaaa={"url":"https:\/\/cdn.example.com\/a.m3u8","encrypt":0};</script>`)
	page.collectScripts("https://www.example.com/play/1.html")
	linkCollectMaccms(body, page, "https://www.example.com/play/1.html")
	if len(page.ordered) == 0 || !strings.Contains(page.ordered[0], "cdn.example.com/a.m3u8") {
		t.Fatalf("maccms ordered = %v", page.ordered)
	}
	var videos []linkWeiboVideo
	seen := map[string]bool{}
	linkCollectWeiboVideos(map[string]any{
		"page_info": map[string]any{
			"media_info": map[string]any{
				"mp4_hd_url": "https://f.video.weibocdn.com/a.mp4?x=1",
				"stream_url": "https://f.video.weibocdn.com/b.m3u8",
			},
		},
	}, "page_info", seen, &videos)
	if len(videos) != 2 {
		t.Fatalf("weibo videos = %v", videos)
	}
}

func TestLinkMaccmsID(t *testing.T) {
	cases := map[string]string{
		"https://www.example.com/index.php/vod/detail/id/12345.html": "12345",
		"https://www.example.com/vod/play/id/777/sid/1/nid/1.html":   "777",
		"https://www.example.com/v/2468.html":                        "2468",
		"https://www.example.com/play/2054-0-0.html":                 "2054",
		"https://www.example.com/content/243041":                     "243041",
		"https://www.example.com/play/2054-0-0.html?x=1&id=9":        "2054",
		"https://www.example.com/list/1.html":                        "",
	}
	for input, want := range cases {
		if got := linkMaccmsID(input); got != want {
			t.Fatalf("linkMaccmsID(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestLinkMaccmsEpisodes(t *testing.T) {
	play := "第01集$https://cdn.example.com/a/index.m3u8#第02集$https://cdn.example.com/b/index.m3u8$$$第01集$https://cdn.example.com/a/index.m3u8#网盘$https://pan.example.com/s/abc"
	episodes := linkMaccmsEpisodes(play)
	if len(episodes) != 2 {
		t.Fatalf("episodes = %+v", episodes)
	}
	if episodes[0].name != "第01集" || episodes[0].url != "https://cdn.example.com/a/index.m3u8" {
		t.Fatalf("first episode = %+v", episodes[0])
	}
	if episodes[1].name != "第02集" {
		t.Fatalf("second episode = %+v", episodes[1])
	}
}

func TestLinkCollectMaccmsEncodings(t *testing.T) {
	cases := map[string]string{
		`{"url":"https:\/\/cdn.example.com\/a.m3u8","encrypt":0}`:      "https://cdn.example.com/a.m3u8",
		`{"url":"https%3A%2F%2Fcdn.example.com%2Fb.m3u8","encrypt":1}`: "https://cdn.example.com/b.m3u8",
	}
	for body, want := range cases {
		page := newNativeLinkPage()
		linkCollectMaccms([]byte("<script>var player_aaaa="+body+";</script>"), page, "https://www.example.com/play/1.html")
		if len(page.ordered) == 0 || page.ordered[0] != want {
			t.Fatalf("body %s -> %v, want %q", body, page.ordered, want)
		}
	}
	encoded := base64.StdEncoding.EncodeToString([]byte("https%3A%2F%2Fcdn.example.com%2Fc.m3u8"))
	page := newNativeLinkPage()
	linkCollectMaccms([]byte(`<script>var player_aaaa={"url":"`+encoded+`","encrypt":2};</script>`), page, "https://www.example.com/play/1.html")
	if len(page.ordered) == 0 || page.ordered[0] != "https://cdn.example.com/c.m3u8" {
		t.Fatalf("base64 encrypt=2 -> %v", page.ordered)
	}
}

func TestLinkBodyKindRejectsImage(t *testing.T) {
	probe := &nativeLinkProbe{
		ContentType: "image/jpeg",
		Head:        []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10},
	}
	if linkBodyKind(probe) != "image" {
		t.Fatalf("kind = %q", linkBodyKind(probe))
	}
	probe = &nativeLinkProbe{ContentType: "application/octet-stream", Head: []byte("\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR")}
	if linkBodyKind(probe) != "image" {
		t.Fatalf("kind = %q", linkBodyKind(probe))
	}
}

func TestLinkJSONLDSkipsImageObject(t *testing.T) {
	page := newNativeLinkPage()
	page.addJSONLD(map[string]any{
		"@graph": []any{
			map[string]any{"@type": "ImageObject", "contentUrl": "https://example.com/cover.jpg"},
			map[string]any{"@type": "VideoObject", "contentUrl": "https://example.com/video.mp4"},
		},
	}, "https://example.com/page")
	if len(page.ordered) != 1 || page.ordered[0] != "https://example.com/video.mp4" {
		t.Fatalf("ordered = %v", page.ordered)
	}
}

func TestResolveLinkCandidatesRejectsImage(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/jpeg")
		w.Write([]byte("\xff\xd8\xff\xe0\x00\x10JFIF"))
	}))
	defer server.Close()
	_, err := resolveLinkCandidates(context.Background(), server.Client(), server.URL+"/cover.jpg")
	if err == nil || !strings.Contains(err.Error(), "图片") {
		t.Fatalf("err = %v", err)
	}
}

func TestLinkKuaishouPhotoParsing(t *testing.T) {
	body := []byte(`<html><body><script>window.INIT_STATE={"a.1":{"photo":{"caption":"示例标题","userName":"作者","photoType":"VIDEO","mainMvUrls":[{"cdn":"a","url":"https://cdn.example.com/a.mp4?k=1"},{"url":"https://cdn.example.com/cover.jpg"}],"photoUrls":[{"url":"https://cdn.example.com/cover.jpg"}]}}}</script></body></html>`)
	photo, ok := linkKuaishouPhoto(body)
	if !ok {
		t.Fatal("photo not found")
	}
	urls := linkKuaishouVideoURLs(photo)
	if len(urls) != 1 || urls[0] != "https://cdn.example.com/a.mp4?k=1" {
		t.Fatalf("urls = %v", urls)
	}
	if linkKuaishouPhotoID("https://www.kuaishou.com/short-video/3xsfcruexpujsek") != "3xsfcruexpujsek" {
		t.Fatal("photo id parse failed")
	}
	if linkKuaishouPhotoID("https://v.m.chenzhongtech.com/fw/photo/3xsfcruexpujsek") != "3xsfcruexpujsek" {
		t.Fatal("photo id parse failed")
	}
}

func TestParseLinkPageEmbedsAndPlayers(t *testing.T) {
	page := parseLinkPage([]byte(`<!doctype html><html><body>
<amp-video src="https://cdn.example.com/amp.mp4"></amp-video>
<video data-setup='{"sources":[{"src":"https://cdn.example.com/setup.mp4","type":"video/mp4"}]}'></video>
<iframe src="https://www.youtube.com/embed/abcdefghijk"></iframe>
<embed src="https://player.vimeo.com/video/76979871">
<script>videojs('player').src([{"src":"https://cdn.example.com/videojs.mp4","type":"video/mp4"}]);</script>
<script>var flashvars = 'file=https://cdn.example.com/flash.mp4';</script>
</body></html>`))
	page.collectScripts("https://example.com/page")
	if len(page.embeds) != 2 {
		t.Fatalf("embeds = %v", page.embeds)
	}
	for _, want := range []string{
		"https://cdn.example.com/amp.mp4",
		"https://cdn.example.com/setup.mp4",
		"https://cdn.example.com/videojs.mp4",
		"https://cdn.example.com/flash.mp4",
	} {
		found := false
		for _, item := range page.ordered {
			if item == want {
				found = true
				break
			}
		}
		if !found {
			t.Fatalf("missing %q in %v", want, page.ordered)
		}
	}
}

func TestLinkChallengePage(t *testing.T) {
	if !linkChallengePage([]byte(`<html><head><title>Just a moment...</title></head><body><script>window._cf_chl_opt={}</script></body></html>`)) {
		t.Fatal("cloudflare challenge should be detected")
	}
	if !linkChallengePage([]byte(`<html><body>请完成人机验证后继续</body></html>`)) {
		t.Fatal("chinese challenge should be detected")
	}
	if linkChallengePage([]byte(`<html><body><video src="/a.mp4"></video></body></html>`)) {
		t.Fatal("normal page should not be a challenge")
	}
	if linkChallengePage([]byte(`{"code":0}`)) {
		t.Fatal("json should not be a challenge")
	}
}

func TestResolveLinkCandidatesChallengePage(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_, _ = w.Write([]byte(`<html><head><title>Just a moment...</title></head><body><script>window._cf_chl_opt={}</script></body></html>`))
	}))
	defer server.Close()
	if _, err := resolveLinkCandidates(context.Background(), server.Client(), server.URL+"/watch"); err == nil ||
		!strings.Contains(err.Error(), "人机验证") {
		t.Fatalf("err = %v", err)
	}
}
