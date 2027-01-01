package core

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"testing"
)

func TestModuleVideoSourcesHTML(t *testing.T) {
	html := `
<base target="_blank"><base href="../content/">
<video poster="cover.jpg" src="first.MP4?x=1&amp;y=a+b">
  <source src="first.MP4?x=1&amp;y=a+b">
  <source src="/manifest?id=2" type="application/vnd.apple.mpegurl">
  <source src="cover.jpg" type="video/mp4">
  <source src="/page?url=wrong.mp4">
  <source src="https://user:pass@cdn.example/invalid.mp4">
</video>
<picture><source srcset="cover.webp" src="picture.mp4"></picture>
<audio><source src="audio.m3u8" type="application/vnd.apple.mpegurl"></audio>
<video-js data-setup='{"sources":[{"src":"//cdn.example/third.webm"}]}'></video-js>
<script type="application/ld+json">{"@graph":[{"@type":"VideoObject","contentUrl":"fourth.mp4","embedUrl":"/embed/1"}]}</script>
<iframe data-src="/embed/1" src="about:blank"></iframe>
<embed src="inner/player.html">
<iframe src="javascript:alert(1)"></iframe>
<script>var player_aaaa = {"url": "fifth.mp4", "encrypt": 0};</script>
<script>window.mac_player = {"url": "unavailable.mp4", "encrypt": 2};</script>
<script>var unrelated = {"url": "tracking.mp4"};</script>`
	got, err := extractModuleVideoSources(html, "http://site.example/watch/final/index.html")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		"http://site.example/watch/content/first.MP4?x=1&y=a+b",
		"http://site.example/manifest?id=2",
		"http://cdn.example/third.webm",
		"http://site.example/watch/content/fourth.mp4",
		"http://site.example/watch/content/fifth.mp4",
	}
	if !slices.Equal(got.URLs, want) {
		t.Fatalf("video URLs = %v; want %v", got.URLs, want)
	}
	if want := []string{"http://site.example/embed/1", "http://site.example/watch/content/inner/player.html"}; !slices.Equal(got.Embeds, want) {
		t.Fatalf("embeds = %v; want %v", got.Embeds, want)
	}
}

func TestModuleVideoSourcesJSON(t *testing.T) {
	body := "\ufeff" + `{
		"data": {"sources":[{"file": "../live?id=1+2", "mimeType":"video/mp4"},
			{"hls": "//cdn.example/manifest?token=a%2Bb"},
			{"url":"../file.mp4"}, {"file":"../file.mp4"},
			{"src":"blob:https://site.example/fake.mp4"}, {"src":"../poster.jpg"}]},
		"cover": "unrelated.mp4",
		"embedUrl": "embed/1"
	}`
	got, err := extractModuleVideoSources(body, "https://site.example/api/play/final")
	want := []string{
		"https://site.example/api/live?id=1+2",
		"https://cdn.example/manifest?token=a%2Bb",
		"https://site.example/api/file.mp4",
	}
	if err != nil || !slices.Equal(got.URLs, want) ||
		!slices.Equal(got.Embeds, []string{"https://site.example/api/play/embed/1"}) {
		t.Fatalf("sources = %+v, %v", got, err)
	}
	empty, err := extractModuleVideoSources(`{"sources":[`, "https://site.example/")
	if err != nil || empty.URLs == nil || empty.Embeds == nil || len(empty.URLs)+len(empty.Embeds) > 0 {
		t.Fatalf("malformed JSON = %+v, %v", empty, err)
	}
}

func TestModuleVideoSourcesLimits(t *testing.T) {
	for _, base := range []string{"/play", "ftp://site.example/play", "https://user@site.example/play"} {
		if _, err := extractModuleVideoSources("", base); err == nil {
			t.Errorf("accepted invalid base %q", base)
		}
	}
	if _, err := extractModuleVideoSources(strings.Repeat("x", moduleHTMLBytes+1), "https://site.example/"); err == nil {
		t.Fatal("accepted oversized response")
	}
	var body strings.Builder
	for index := range moduleVideoCandidateLimit + 2 {
		fmt.Fprintf(&body, `<video src="/%d.mp4"></video><iframe src="/embed/%d"></iframe>`, index, index)
	}
	got, err := extractModuleVideoSources(body.String(), "https://site.example/")
	if err != nil || len(got.URLs) != moduleVideoCandidateLimit || len(got.Embeds) != moduleVideoCandidateLimit {
		t.Fatalf("video count %d, embed count %d, error %v", len(got.URLs), len(got.Embeds), err)
	}
}

func TestJSModuleExtractVideoSourcesResolveMedia(t *testing.T) {
	directory := writeTestModule(t, `{"id":"videofixture","name":"Video fixture","runtime":"js","api":1,"adult":false,"hosts":["site.example"]}`, `
module.exports = {
  resolveMedia() {
    const page = "https://site.example/player/watch.html";
    const result = host.extractVideoSources('<video><source src="//cdn.example/sample.m3u8"></video>', page);
    if (!Array.isArray(result.urls) || !Array.isArray(result.embeds) || result.embeds.length !== 0) {
      throw new Error("Unexpected candidate shape");
    }
    return { url: result.urls[0], referer: page };
  }
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	host := &moduleTestHost{}
	media, err := module.provider(host).ResolveMedia(context.Background(), Task{})
	if err != nil || media.URL != "https://cdn.example/sample.m3u8" || media.Referer != "https://site.example/player/watch.html" {
		t.Fatalf("media = %+v, %v", media, err)
	}
	if len(host.requests) != 0 {
		t.Fatal("extractVideoSources made a network request")
	}
}
