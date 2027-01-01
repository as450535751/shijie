package core

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
)

func TestResolvePublicVideoLinkSites(t *testing.T) {
	const (
		cctvPage = "https://tv.cctv.com/2026/12/27/VIDEexample261227.shtml"
		cctvAPI  = "https://vdn.apps.cntv.cn/api/getHttpVideoInfo.do?pid=00112233445566778899aabbccddeeff"
		cgtnPage = "https://news.cgtn.com/news/2026-12-27/Example/p.html"
		tedEmbed = "https://embed.ted.com/talks/example?language=zh-cn"
		tedPage  = "https://www.ted.com/talks/example?language=zh-cn"
		biliPage = "https://player.bilibili.com/player.html?aid=123"
		playlist = "#EXTM3U\n#EXTINF:2,\nsegment.ts\n#EXT-X-ENDLIST\n"
	)
	type fixture struct {
		contentType string
		referer     string
		body        string
	}
	cases := []struct {
		name, address, title, page, media, kind string
		fixtures                                map[string]fixture
	}{
		{
			name: "CCTV watch page", address: cctvPage, title: "央视节目", page: cctvPage,
			media: "https://media.example/cctv.m3u8?maxbr=2048", kind: "hls",
			fixtures: map[string]fixture{
				cctvPage: {"text/html", "", `<title>央视网</title><script>var guid = "00112233445566778899aabbccddeeff";</script>`},
				cctvAPI:  {"application/json", cctvPage, `{"title":"央视节目","hls_url":"https://media.example/cctv.m3u8?maxbr=2048"}`},
			},
		},
		{
			name: "CCTV legacy video ID", address: "https://tv.cntv.cn/video/C123/00112233445566778899aabbccddeeff",
			title: "央视节目", page: "https://tv.cntv.cn/video/C123/00112233445566778899aabbccddeeff",
			media: "https://media.example/cctv.m3u8", kind: "hls",
			fixtures: map[string]fixture{
				cctvAPI: {"application/json", "https://tv.cntv.cn/video/C123/00112233445566778899aabbccddeeff",
					`{"title":"央视节目","hls_url":"https://media.example/cctv.m3u8"}`},
			},
		},
		{
			name: "CGTN declared video", address: cgtnPage, title: "CGTN headline", page: cgtnPage,
			media: "https://media.example/cgtn.m3u8", kind: "hls",
			fixtures: map[string]fixture{
				cgtnPage: {"text/html", "", `<title>CGTN headline</title>
					<script type="application/ld+json">{"@type":"ReportageNewsArticle","contentUrl":"https://media.example/article.mp4"}</script>
					<script type="application/ld+json">{"@type":"VideoObject","contentUrl":"https://media.example/cgtn.m3u8"}</script>
					<video src="https://media.example/unrelated.mp4"></video>`},
			},
		},
		{
			name: "TED embed resolves the talk", address: tedEmbed, title: "TED talk", page: tedPage,
			media: "https://media.example/talk.m3u8?intro=7&language=zh-cn", kind: "hls",
			fixtures: map[string]fixture{
				tedPage: {"text/html", "", `<title>TED talk</title>
					<script type="application/ld+json">{"@graph":[{"@type":"VideoObject","contentUrl":"https://media.example/talk.m3u8?intro=7\u0026language=zh-cn"}]}</script>`},
			},
		},
		{
			name: "CGTN falls back to normal page parsing", address: cgtnPage, title: "CGTN headline", page: cgtnPage,
			media: "https://media.example/cgtn.mp4", kind: "file",
			fixtures: map[string]fixture{
				cgtnPage: {"text/html", "", `<title>CGTN headline</title><video src="https://media.example/cgtn.mp4"></video>`},
			},
		},
		{
			name: "Bilibili legacy embed", address: biliPage, title: "B 站视频", page: biliPage,
			media: "https://media.example/bili.mp4", kind: "file",
			fixtures: map[string]fixture{
				"https://api.bilibili.com/x/web-interface/view?aid=123": {"application/json", linkBilibiliReferer,
					`{"code":0,"data":{"aid":123,"cid":456}}`},
				"https://api.bilibili.com/x/player/playurl?avid=123&cid=456&fnval=0&high_quality=1&platform=html5&qn=80": {
					"application/json", linkBilibiliReferer, `{"code":0,"data":{"durl":[{"url":"https://media.example/bili.mp4"}]}}`},
			},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			client := &http.Client{Transport: linkForeignTestTransport(func(request *http.Request) (*http.Response, error) {
				address := request.URL.String()
				data, ok := tc.fixtures[address]
				if address == tc.media {
					data = fixture{"application/vnd.apple.mpegurl", tc.page, playlist}
					if tc.kind == "file" {
						data = fixture{"video/mp4", tc.page, "\x00\x00\x00\x18ftypmp42"}
					}
					if tc.address == biliPage {
						data.referer = linkBilibiliReferer
					}
					ok = true
				}
				if !ok {
					t.Errorf("unexpected request: %s", address)
					return nil, fmt.Errorf("missing fixture for %s", address)
				}
				if got := request.Referer(); got != data.referer {
					t.Errorf("referer for %s = %q, want %q", address, got, data.referer)
				}
				return &http.Response{
					StatusCode: http.StatusOK,
					Header:     http.Header{"Content-Type": {data.contentType}},
					Body:       io.NopCloser(strings.NewReader(data.body)),
					Request:    request,
				}, nil
			})}
			got, err := resolveLinkCandidates(context.Background(), client, tc.address)
			if err != nil || len(got) != 1 {
				t.Fatalf("resolve: %+v, %v", got, err)
			}
			item := got[0]
			if item.Title != tc.title || item.Page != tc.page || item.URL != tc.media ||
				item.Kind != tc.kind || item.Live || item.FileName == "" {
				t.Fatalf("candidate: %+v", item)
			}
		})
	}
}

func TestResolveCCTVWithoutPublicPlaylist(t *testing.T) {
	const address = "https://tv.cctv.com/?pid=00112233445566778899aabbccddeeff"
	client := &http.Client{Transport: linkForeignTestTransport(func(request *http.Request) (*http.Response, error) {
		if request.URL.Hostname() != "vdn.apps.cntv.cn" {
			t.Errorf("unexpected request to %s", request.URL)
			return nil, fmt.Errorf("unexpected request")
		}
		return &http.Response{
			StatusCode: http.StatusOK,
			Body:       io.NopCloser(strings.NewReader(`{"title":"仅有受限播放地址","manifest":{"hls_enc_url":"https://media.example/protected.m3u8"}}`)),
			Request:    request,
		}, nil
	})}
	candidates, err := resolveLinkCandidates(context.Background(), client, address)
	if len(candidates) != 0 || err == nil || !strings.Contains(err.Error(), "公开点播地址") {
		t.Fatalf("resolve: %+v, %v", candidates, err)
	}
}
