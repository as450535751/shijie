package core

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
)

type linkForeignTestTransport func(*http.Request) (*http.Response, error)

func (f linkForeignTestTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	return f(request)
}

func linkForeignTestClient() *http.Client {
	return &http.Client{Transport: linkForeignTestTransport(func(request *http.Request) (*http.Response, error) {
		return &http.Response{
			StatusCode: http.StatusOK,
			Header: http.Header{
				"Content-Type":  []string{"video/mp4"},
				"Content-Range": []string{"bytes 0-15/1000"},
			},
			Body:    io.NopCloser(bytes.NewReader([]byte("\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00"))),
			Request: request,
		}, nil
	})}
}

func TestLinkParseForeignIDs(t *testing.T) {
	twitterCases := []struct {
		input string
		user  string
		id    string
	}{
		{"https://x.com/jack/status/20", "jack", "20"},
		{"https://twitter.com/i/status/1234567890", "i", "1234567890"},
		{"https://x.com/user/status/42/video/1", "user", "42"},
		{"https://x.com/user", "", ""},
	}
	for _, test := range twitterCases {
		user, id := linkParseTwitter(test.input)
		if user != test.user || id != test.id {
			t.Fatalf("twitter parse %q = (%q, %q)", test.input, user, id)
		}
	}
	youtubeCases := map[string]string{
		"https://www.youtube.com/watch?v=dQw4w9WgXcQ":         "dQw4w9WgXcQ",
		"https://youtu.be/dQw4w9WgXcQ":                        "dQw4w9WgXcQ",
		"https://www.youtube.com/shorts/dQw4w9WgXcQ":          "dQw4w9WgXcQ",
		"https://m.youtube.com/watch?v=dQw4w9WgXcQ&t=10":      "dQw4w9WgXcQ",
		"https://www.youtube.com/live/dQw4w9WgXcQ?feature=hi": "dQw4w9WgXcQ",
		"https://www.youtube.com/watch?v=short":               "",
	}
	for input, want := range youtubeCases {
		if got := linkParseYoutubeID(input); got != want {
			t.Fatalf("youtube parse %q = %q, want %q", input, got, want)
		}
	}
	if got := linkParseTiktokID("https://www.tiktok.com/@user/video/6718335390845095173"); got != "6718335390845095173" {
		t.Fatalf("tiktok id = %q", got)
	}
	if kind, code := linkParseInstagram("https://www.instagram.com/reel/ABC123_-/"); kind != "reel" || code != "ABC123_-" {
		t.Fatalf("instagram parse = %q %q", kind, code)
	}
	if id, hash := linkParseVimeo("https://vimeo.com/76979871/abcdef1234"); id != "76979871" || hash != "abcdef1234" {
		t.Fatalf("vimeo parse = %q %q", id, hash)
	}
	if id := linkParseDailymotion("https://www.dailymotion.com/video/x84sh5a"); id != "x84sh5a" {
		t.Fatalf("dailymotion parse = %q", id)
	}
}

func TestLinkParseFxTwitter(t *testing.T) {
	body := []byte(`{"code":200,"tweet":{"text":"hello video","author":{"name":"NASA","screen_name":"NASA"},` +
		`"media":{"videos":[{"url":"https://video.twimg.com/a.mp4","variants":[` +
		`{"url":"https://video.twimg.com/low.mp4","bitrate":256000,"content_type":"video/mp4"},` +
		`{"url":"https://video.twimg.com/high.mp4","bitrate":2176000,"content_type":"video/mp4"}]}]}}}`)
	candidates := linkParseFxTwitter(context.Background(), linkForeignTestClient(), body, "https://x.com/NASA/status/1")
	if len(candidates) != 1 || candidates[0].URL != "https://video.twimg.com/high.mp4" {
		t.Fatalf("candidates = %+v", candidates)
	}
	if candidates[0].Title != "NASA: hello video" {
		t.Fatalf("title = %q", candidates[0].Title)
	}
}

func TestLinkYoutubeCandidates(t *testing.T) {
	payload := map[string]any{
		"playabilityStatus": map[string]any{"status": "OK"},
		"videoDetails": map[string]any{
			"title":  "Test Video",
			"author": "Channel",
		},
		"streamingData": map[string]any{
			"formats": []any{
				map[string]any{
					"url":      "https://rr1.googlevideo.com/videoplayback?itag=18",
					"mimeType": `video/mp4; codecs="avc1"`,
					"height":   float64(360),
					"bitrate":  float64(500000),
				},
			},
			"adaptiveFormats": []any{
				map[string]any{
					"url":      "https://rr1.googlevideo.com/videoplayback?itag=137",
					"mimeType": `video/mp4; codecs="avc1"`,
					"height":   float64(1080),
					"bitrate":  float64(4000000),
				},
				map[string]any{
					"url":      "https://rr1.googlevideo.com/videoplayback?itag=140",
					"mimeType": `audio/mp4; codecs="mp4a"`,
				},
			},
		},
	}
	candidates, reason := linkYoutubeCandidates(context.Background(), linkForeignTestClient(), payload, "dQw4w9WgXcQ", "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
	if reason != "" {
		t.Fatalf("reason = %q", reason)
	}
	if len(candidates) != 1 || !strings.Contains(candidates[0].URL, "itag=18") {
		t.Fatalf("candidates = %+v", candidates)
	}
	if candidates[0].Title != "Test Video - Channel" {
		t.Fatalf("title = %q", candidates[0].Title)
	}
	ciphered := map[string]any{
		"streamingData": map[string]any{
			"formats": []any{
				map[string]any{"signatureCipher": "s=abc", "mimeType": "video/mp4"},
			},
		},
	}
	if _, reason := linkYoutubeCandidates(context.Background(), linkForeignTestClient(), ciphered, "dQw4w9WgXcQ", ""); reason == "" {
		t.Fatal("expected cipher reason")
	}
}

func TestLinkParseTiktokPage(t *testing.T) {
	payload, _ := json.Marshal(map[string]any{
		"__DEFAULT_SCOPE__": map[string]any{
			"webapp.video-detail": map[string]any{
				"itemInfo": map[string]any{
					"itemStruct": map[string]any{
						"desc": "tik tok clip",
						"video": map[string]any{
							"playAddr": "https://v16.tiktokcdn.com/play.mp4",
							"bitrateInfo": []any{
								map[string]any{
									"Bitrate": float64(1000),
									"PlayAddr": map[string]any{
										"UrlList": []any{"https://v16.tiktokcdn.com/best.mp4"},
									},
								},
							},
						},
					},
				},
			},
		},
	})
	body := []byte(`<html><script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">` + string(payload) + `</script></html>`)
	candidates := linkParseTiktokPage(context.Background(), linkForeignTestClient(), body, "1", "https://www.tiktok.com/@u/video/1")
	if len(candidates) < 1 || candidates[0].URL != "https://v16.tiktokcdn.com/play.mp4" {
		t.Fatalf("candidates = %+v", candidates)
	}
	if candidates[0].Title != "tik tok clip" {
		t.Fatalf("title = %q", candidates[0].Title)
	}
}

func TestLinkParseInstagramEmbed(t *testing.T) {
	body := []byte(`<html><head><meta property="og:title" content="Reel Title"></head>` +
		`<script>"video_url":"https:\/\/scontent.cdninstagram.com\/v.mp4"</script></html>`)
	candidates := linkParseInstagramEmbed(context.Background(), linkForeignTestClient(), body, "https://www.instagram.com/reel/ABC/")
	if len(candidates) != 1 || candidates[0].URL != "https://scontent.cdninstagram.com/v.mp4" {
		t.Fatalf("candidates = %+v", candidates)
	}
	if candidates[0].Title != "Reel Title" {
		t.Fatalf("title = %q", candidates[0].Title)
	}
}

func TestLinkParseFacebookPage(t *testing.T) {
	body := []byte(`<html><head><meta property="og:title" content="FB Video"></head>` +
		`<script>{"playable_url_quality_hd":"https:\/\/video.xx.fbcdn.net\/hd.mp4"}</script></html>`)
	candidates := linkParseFacebookPage(context.Background(), linkForeignTestClient(), body, "https://www.facebook.com/watch/?v=1")
	if len(candidates) != 1 || candidates[0].URL != "https://video.xx.fbcdn.net/hd.mp4" {
		t.Fatalf("candidates = %+v", candidates)
	}
	if candidates[0].Title != "FB Video" {
		t.Fatalf("title = %q", candidates[0].Title)
	}
}

func TestLinkRedditCandidates(t *testing.T) {
	post := map[string]any{
		"title": "Reddit Clip",
		"secure_media": map[string]any{
			"reddit_video": map[string]any{
				"hls_url":      "https://v.redd.it/abc/HLSPlaylist.m3u8",
				"fallback_url": "https://v.redd.it/abc/DASH_720.mp4",
			},
		},
	}
	candidates := linkRedditCandidates(context.Background(), linkForeignTestClient(), post, "https://www.reddit.com/r/test/comments/abc/")
	if len(candidates) != 2 {
		t.Fatalf("candidates = %+v", candidates)
	}
	if candidates[0].Ext != "m3u8" || candidates[1].Ext != "mp4" {
		t.Fatalf("exts = %q %q", candidates[0].Ext, candidates[1].Ext)
	}
}

func TestResolveForeignLinkSiteRoutesUnknown(t *testing.T) {
	candidates, handled, err := resolveForeignLinkSite(context.Background(), linkForeignTestClient(), "https://example.com/video")
	if handled || err != nil || len(candidates) != 0 {
		t.Fatalf("unexpected foreign handling: %v %v %v", handled, err, candidates)
	}
}
