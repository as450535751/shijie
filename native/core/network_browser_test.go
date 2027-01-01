package core

import (
	"context"
	"crypto/tls"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	fhttp "github.com/bogdanfinn/fhttp"
	"github.com/quic-go/quic-go/http3"
)

func writeBrowserModuleFixture(t *testing.T, data, id, manifest, script string) {
	t.Helper()
	directory := filepath.Join(data, moduleDirectory, id)
	if err := os.MkdirAll(directory, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, moduleManifest), []byte(manifest), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, moduleEntry), []byte(script), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { Unregister(id) })
}

func TestBrowserFingerprintFollowsLoadedModules(t *testing.T) {
	data := t.TempDir()
	writeBrowserModuleFixture(t, data, "fingerprinttest", `{"id":"fingerprinttest","name":"指纹测试","version":"1.0.0","runtime":"js","api":1,"adult":false,
"hosts":["fp.example.invalid","www.fp.example.invalid","cdn.example.invalid","*.media.example.invalid"],"aliases":["www.fp.example.invalid"],
"baseUrl":"https://fp.example.invalid","browserFingerprint":true}`, `module.exports = {};`)
	writeBrowserModuleFixture(t, data, "fingerprintoff", `{"id":"fingerprintoff","name":"普通测试","version":"1.0.0","runtime":"js","api":1,"adult":false,
"hosts":["cdn.example.invalid"],"baseUrl":"https://other.example.invalid"}`, `module.exports = {};`)
	engine, err := newNativeEngine(data, t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	transport := engine.downloader.client.Transport.(*http3FallbackTransport).tcp.(*huangguoBrowserTransport)
	for _, test := range []struct {
		name, method, source, address, body string
		want, manifestHost                  bool
	}{
		{name: "base without source", address: "https://fp.example.invalid", want: true},
		{name: "alias without source", address: "https://www.fp.example.invalid", want: true},
		{name: "base with port", address: "https://fp.example.invalid:443", want: true},
		{name: "exact", source: "fingerprinttest", address: "https://cdn.example.invalid", want: true, manifestHost: true},
		{name: "wildcard", method: http.MethodHead, source: "fingerprinttest", address: "https://one.media.example.invalid:443", want: true, manifestHost: true},
		{name: "bare wildcard", source: "fingerprinttest", address: "https://media.example.invalid"},
		{name: "lookalike", source: "fingerprinttest", address: "https://notmedia.example.invalid"},
		{name: "missing source", address: "https://cdn.example.invalid"},
		{name: "source alias", source: "www.fp.example.invalid", address: "https://cdn.example.invalid"},
		{name: "disabled source", source: "fingerprintoff", address: "https://cdn.example.invalid"},
		{name: "other source", source: "unregistered", address: "https://cdn.example.invalid"},
		{name: "undeclared", source: "fingerprinttest", address: "https://other.example.invalid"},
		{name: "http scoped host", source: "fingerprinttest", address: "http://cdn.example.invalid"},
		{name: "post", method: http.MethodPost, source: "fingerprinttest", address: "https://cdn.example.invalid"},
		{name: "get with body", source: "fingerprinttest", address: "https://cdn.example.invalid", body: "request"},
	} {
		t.Run(test.name, func(t *testing.T) {
			ctx := withProxySource(context.Background(), test.source)
			request, err := http.NewRequestWithContext(ctx, test.method, test.address, strings.NewReader(test.body))
			if err != nil {
				t.Fatal(err)
			}
			request.Header.Set("Referer", "https://fp.example.invalid/watch")
			source, scoped := transport.route(request)
			if (source != "") != test.want || scoped != test.manifestHost {
				t.Fatalf("route = %q, %v", source, scoped)
			}
		})
	}
	Unregister("fingerprinttest")
	if source := transport.source(&url.URL{Scheme: "https", Host: "fp.example.invalid"}); source != "" {
		t.Fatalf("unregistered module matched %q", source)
	}
}

type browserFixtureClient func(*fhttp.Request) (*fhttp.Response, error)

func (fixture browserFixtureClient) Do(request *fhttp.Request) (*fhttp.Response, error) {
	return fixture(request)
}

func (browserFixtureClient) CloseIdleConnections() {}

func TestBrowserCoverPreservesSuffixHeaders(t *testing.T) {
	const source = "browsercoverfixture"
	const address = "https://covers.example.invalid/cover.jpg"
	const referer = "https://site.example.invalid/catalog"
	data := t.TempDir()
	writeBrowserModuleFixture(t, data, source, `{"id":"browsercoverfixture","name":"Cover fixture","runtime":"js","api":1,"adult":false,
"hosts":["covers.example.invalid"],"baseUrl":"https://covers.example.invalid","browserFingerprint":true}`, `module.exports = {};`)
	engine, err := newNativeEngine(data, t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	browser := engine.downloader.client.Transport.(*http3FallbackTransport).tcp.(*huangguoBrowserTransport)
	browser.newClient = func(_ string, ownCookies bool) (browserHTTPClient, error) {
		if !ownCookies {
			t.Error("browser client should use the cover request's cookies")
		}
		return browserFixtureClient(func(r *fhttp.Request) (*fhttp.Response, error) {
			want := map[string]string{
				"user-agent": "CoverAgent", "referer": referer, "cookie": "session=fixture",
				"origin": "https://site.example.invalid", "sec-fetch-dest": "image",
			}
			for name, value := range want {
				if got := r.Header[name]; len(got) != 1 || got[0] != value {
					t.Errorf("%s = %v, want %q", name, got, value)
				}
			}
			if r.URL.String() != address {
				t.Errorf("request address = %s", r.URL)
			}
			body := strings.NewReader("\x89PNG\r\n\x1a\ncover")
			return &fhttp.Response{StatusCode: http.StatusOK, Body: io.NopCloser(body), ContentLength: int64(body.Len())}, nil
		}), nil
	}
	drama := LibraryDrama{ID: source + ":1", Source: source,
		Cover: address + "@Referer=" + referer + "@User-Agent=CoverAgent@Cookie=session=fixture@Origin=https://site.example.invalid"}
	if _, err := engine.covers.loadAddress(context.Background(), drama, false); err != nil {
		t.Fatal(err)
	}
}

func TestBrowserMediaTransportPreservesPlaybackAndDownloadRequests(t *testing.T) {
	const source = "browsermediafixture"
	const origin = "https://cdn.media.example.invalid"
	const externalKey = "https://keys.example.invalid/key"
	const key = "0123456789abcdef"
	const movie = "abcdefghij"
	data := t.TempDir()
	writeBrowserModuleFixture(t, data, source, `{"id":"browsermediafixture","name":"Media fixture","version":"1.0.0","runtime":"js","api":1,"adult":false,
"hosts":["list.media.example.invalid","cdn.media.example.invalid"],"baseUrl":"https://list.media.example.invalid","browserFingerprint":true}`,
		`module.exports = { resolveMedia() {
		  host.fetch({url: "https://cdn.media.example.invalid/resolve", method: "GET"});
		  return {url: "https://cdn.media.example.invalid/live.m3u8", credentials: {
		    cookie: "session=fixture", origin: "https://cdn.media.example.invalid", userAgent: "FixtureMedia/1",
		    referer: "https://list.media.example.invalid/watch", omitFetchMetadata: true
		  }};
		} };`)
	engine, err := newNativeEngine(data, t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	d := engine.downloader
	network := d.client.Transport.(*http3FallbackTransport)
	browser := network.tcp.(*huangguoBrowserTransport)
	fixture := httptest.NewServer(http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/resolve" {
			fmt.Fprint(response, "ok")
			return
		}
		if request.URL.Path == "/cover.jpg" {
			if request.Header.Get("Cookie") != "" || request.Header.Get("Sec-Fetch-Mode") != "no-cors" ||
				request.Header.Get("Sec-Fetch-Dest") != "image" || !strings.Contains(request.Header.Get("Accept"), "image/jpeg") ||
				request.Referer() != "https://list.media.example.invalid/watch" || request.Header.Get("If-None-Match") != `"fixture-cover"` {
				t.Errorf("cover request headers = %v", request.Header)
			}
			response.WriteHeader(http.StatusNotModified)
			return
		}
		if request.Header.Get("Cookie") != "session=fixture" || request.UserAgent() != "FixtureMedia/1" ||
			request.Referer() != "https://list.media.example.invalid/watch" || request.Header.Get("Sec-Fetch-Mode") != "" || request.Header.Get("Sec-Fetch-Dest") != "" {
			t.Errorf("media request headers = %v", request.Header)
		}
		switch request.URL.Path {
		case "/live.m3u8":
			response.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			fmt.Fprint(response, "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n#EXTINF:6,\nsegment.ts\n#EXT-X-ENDLIST\n")
		case "/segment.ts":
			response.Header().Set("Content-Type", "video/mp2t")
			fmt.Fprint(response, "segment-fixture")
		case "/key":
			http.Redirect(response, request, externalKey, http.StatusFound)
		case "/movie.mp4":
			response.Header().Set("Content-Type", "video/mp4")
			response.Header().Set("ETag", `"fixture-etag"`)
			http.ServeContent(response, request, "movie.mp4", time.Time{}, strings.NewReader(movie))
		default:
			http.NotFound(response, request)
		}
	}))
	defer fixture.Close()
	local, err := url.Parse(fixture.URL)
	if err != nil {
		t.Fatal(err)
	}
	client := &fhttp.Client{Transport: &fhttp.Transport{}, CheckRedirect: func(*fhttp.Request, []*fhttp.Request) error {
		return fhttp.ErrUseLastResponse
	}}
	defer client.CloseIdleConnections()
	browser.router.mu.Lock()
	proxy := &url.URL{Scheme: "http", Host: "127.0.0.1:9"}
	browser.router.sources[source] = proxyRoute{mode: "manual", manual: proxy}
	browser.router.mu.Unlock()
	browser.newClient = func(proxyURL string, ownCookies bool) (browserHTTPClient, error) {
		if proxyURL != proxy.String() || !ownCookies {
			t.Errorf("browser client proxy = %q, request-owned cookies = %v", proxyURL, ownCookies)
		}
		return browserFixtureClient(func(request *fhttp.Request) (*fhttp.Response, error) {
			if request.URL.Hostname() != "cdn.media.example.invalid" {
				return nil, fmt.Errorf("unexpected browser request: %s", request.URL)
			}
			request = request.Clone(request.Context())
			request.URL.Scheme, request.URL.Host, request.Host = local.Scheme, local.Host, local.Host
			return client.Do(request)
		}), nil
	}
	browser.base = networkTestRoundTrip(func(request *http.Request) (*http.Response, error) {
		if request.URL.String() != externalKey || request.Method != http.MethodGet || request.Header.Get("Cookie") != "" {
			return nil, fmt.Errorf("unexpected fallback request: %s %s (cookie set: %v)", request.Method, request.URL, request.Header.Get("Cookie") != "")
		}
		return &http.Response{StatusCode: http.StatusOK, Header: http.Header{"Content-Type": {"application/octet-stream"}},
			Body: io.NopCloser(strings.NewReader(key)), ContentLength: int64(len(key)), Request: request}, nil
	})
	media, err := d.resolveProviderMedia(ctx, Task{DramaID: source + ":1"})
	if err != nil {
		t.Fatal(err)
	}
	cover, err := engine.covers.download(withProxySource(ctx, source), coverFetchRequest{
		source: source, kind: "cover", address: nativeCoverURL(origin + "/cover.jpg"), referer: "https://list.media.example.invalid/watch",
	}, coverValidators{ETag: `"fixture-cover"`})
	if err != nil || !cover.notModified {
		t.Fatalf("cover revalidation = %v, %v", cover.notModified, err)
	}
	stream, err := newNativeStreamServer(d)
	if err != nil {
		t.Fatal(err)
	}
	defer stream.server.Close()
	playlistURL, token := stream.nativeOpen(source, media)
	defer stream.nativeRelease(token)
	gateway := &http.Client{Transport: &http.Transport{}}
	defer gateway.CloseIdleConnections()
	readGateway := func(method, address, byteRange, ifRange string, status int) (string, http.Header) {
		t.Helper()
		request, err := http.NewRequestWithContext(ctx, method, address, nil)
		if err != nil {
			t.Fatal(err)
		}
		if byteRange != "" {
			request.Header.Set("Range", byteRange)
			request.Header.Set("If-Range", ifRange)
		}
		response, err := gateway.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		body, err := io.ReadAll(response.Body)
		if err != nil || response.StatusCode != status {
			t.Fatalf("gateway %s status=%d, body=%q, error=%v", method, response.StatusCode, body, err)
		}
		return string(body), response.Header
	}
	playlist, _ := readGateway(http.MethodGet, playlistURL, "", "", http.StatusOK)
	keyURL := nativePlaylistURI.FindStringSubmatch(playlist)
	if len(keyURL) != 2 || !strings.HasPrefix(keyURL[1], stream.address+"/") {
		t.Fatalf("playlist key was not rewritten: %q", playlist)
	}
	if body, _ := readGateway(http.MethodGet, keyURL[1], "", "", http.StatusOK); body != key {
		t.Fatalf("key = %q", body)
	}
	segmentURL := ""
	for _, line := range strings.Split(playlist, "\n") {
		if strings.HasPrefix(line, stream.address+"/") {
			segmentURL = line
		}
	}
	if body, _ := readGateway(http.MethodGet, segmentURL, "", "", http.StatusOK); body != "segment-fixture" {
		t.Fatalf("segment = %q", body)
	}
	media.URL = origin + "/movie.mp4"
	movieURL, token := stream.nativeOpen(source, media)
	defer stream.nativeRelease(token)
	readGateway(http.MethodPost, movieURL, "", "", http.StatusMethodNotAllowed)
	body, headers := readGateway(http.MethodHead, movieURL, "bytes=4-6", `"fixture-etag"`, http.StatusPartialContent)
	if body != "" || headers.Get("Content-Range") != "bytes 4-6/10" {
		t.Fatalf("HEAD body = %q, headers = %v", body, headers)
	}
	body, headers = readGateway(http.MethodGet, movieURL, "bytes=4-6", `"fixture-etag"`, http.StatusPartialContent)
	if body != "efg" || headers.Get("Content-Range") != "bytes 4-6/10" {
		t.Fatalf("GET body = %q, headers = %v", body, headers)
	}
	downloadCtx := providerMediaContext(withProxySource(ctx, source), media.Credentials)
	target := filepath.Join(t.TempDir(), "movie.mp4")
	if err := os.WriteFile(target+".part", []byte(movie[:4]), 0o600); err != nil {
		t.Fatal(err)
	}
	old := nativeDownloadFileState{URL: media.URL, Validator: `"fixture-etag"`, Total: int64(len(movie))}
	if _, changed, err := engine.downloads.downloadFileAttempt(downloadCtx, media.URL, "", target, false, 4, old, func(int64, int64) {}); err != nil || changed {
		t.Fatalf("resume = %v, %v", changed, err)
	}
	if body, err := os.ReadFile(target); err != nil || string(body) != movie {
		t.Fatalf("download body = %q, error = %v", body, err)
	}
}

func TestBrowserDirectHTTP3PreservesRange(t *testing.T) {
	certSource := httptest.NewTLSServer(http.NotFoundHandler())
	defer certSource.Close()
	socket, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer socket.Close()
	server := &http3.Server{
		TLSConfig: &tls.Config{Certificates: certSource.TLS.Certificates},
		Handler: http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
			if request.ProtoMajor != 3 || request.Method != http.MethodGet || request.Header.Get("Range") != "bytes=1-2" ||
				request.Header.Get("Accept-Encoding") != "identity" {
				t.Errorf("upstream = %s %s, headers = %v", request.Proto, request.Method, request.Header)
			}
			http.ServeContent(response, request, "movie.mp4", time.Time{}, strings.NewReader("abcd"))
		}),
	}
	go func() { _ = server.Serve(socket) }()
	defer server.Close()
	data := t.TempDir()
	origin := "https://" + socket.LocalAddr().String()
	writeBrowserModuleFixture(t, data, "fingerprintquic", fmt.Sprintf(`{"id":"fingerprintquic","name":"QUIC fixture","version":"1.0.0","runtime":"js","api":1,"adult":false,"hosts":["127.0.0.1"],"baseUrl":%q,"browserFingerprint":true}`, origin), `module.exports = {};`)
	engine, err := newNativeEngine(data, t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	d := engine.downloader
	network := d.client.Transport.(*http3FallbackTransport)
	network.tcp.(*huangguoBrowserTransport).insecure = true
	defer network.CloseIdleConnections()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, origin+"/movie.mp4", nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Range", "bytes=1-2")
	request.Header.Set("Accept-Encoding", "identity")
	response, err := d.doMediaRequest(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	if err != nil || response.ProtoMajor != 3 || response.StatusCode != http.StatusPartialContent || string(body) != "bc" {
		t.Fatalf("QUIC protocol=%s status=%d body=%q error=%v", response.Proto, response.StatusCode, body, err)
	}
}
