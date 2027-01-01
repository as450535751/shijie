package core

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"
)

func TestPlaybackSkipsExpiredCredentialsForSameURL(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{}}
	ctx := context.Background()
	address := "https://media.example/index.m3u8"
	media := ProviderMedia{URL: address, Quality: 1080,
		Credentials: &MediaCredentials{Cookie: "session=stale", Expires: time.Now().Add(-time.Minute)},
		Variants: []ProviderMedia{{URL: address, Quality: 1080,
			Credentials: &MediaCredentials{Cookie: "session=fresh", Expires: time.Now().Add(time.Hour)}}}}
	choice := nativePlaybackChoices(media, 1080)
	plan, err := engine.nativeOpenPlayback(ctx, choice)
	if engine.stream != nil {
		t.Cleanup(func() { _ = engine.stream.server.Close() })
		t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	}
	if err != nil || plan.RouteIndex != 1 || plan.RouteCount != 2 || plan.ExpiresAt != media.Variants[0].Credentials.Expires.UnixMilli() {
		t.Fatalf("plan = %+v, %v", plan, err)
	}
}

func TestPlaybackPreparationReusesPlaylistAndPreservesCredentials(t *testing.T) {
	const playlist = "#EXTM3U\n#EXTINF:4,\nsegment.ts\n#EXT-X-ENDLIST"
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Cookie") != "session=current" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		fmt.Fprint(w, playlist)
	}))
	defer origin.Close()
	media := ProviderMedia{URL: origin.URL + "/index.m3u8",
		Credentials: &MediaCredentials{Origin: origin.URL, Cookie: "session=current"}}
	d := &Downloader{client: origin.Client()}
	got, err := d.FinishMedia(context.Background(), media, "fixture")
	if err != nil || got.Playlist != playlist || got.Duration != 4*time.Second {
		t.Fatalf("fetched media = %+v, %v", got, err)
	}
	origin.Close()
	d = &Downloader{}
	got, err = d.PrepareWebMedia(context.Background(), got, "fixture")
	if err != nil || got.Playlist != playlist || got.Duration != 4*time.Second {
		t.Fatalf("reused media = %+v, %v", got, err)
	}
}

func TestPlaybackPrefetchLeavesSlidingPlaylistOnUpstream(t *testing.T) {
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/index.m3u8" {
			t.Errorf("prefetch requested a sliding playlist segment: %s", r.URL.Path)
		}
		w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		fmt.Fprint(w, "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:77\n#EXTINF:4,\nsegment.ts\n")
	}))
	defer origin.Close()
	ctx := context.Background()
	engine := &nativeEngine{downloader: &Downloader{client: origin.Client()}}
	plan, err := engine.nativeOpenPlayback(ctx, nativePlaybackChoices(ProviderMedia{URL: origin.URL + "/index.m3u8"}, 0))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = engine.stream.server.Close() })
	t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
	warmed, err := engine.nativeWarmPlayback(ctx, plan.Session, 8)
	if err != nil {
		t.Fatal(err)
	}
	if warmed.PrefetchedBytes != 0 {
		t.Fatalf("prefetched %d bytes of a sliding playlist", warmed.PrefetchedBytes)
	}
}

func TestPlaybackReopensUnreachableLoopback(t *testing.T) {
	ctx := context.Background()
	engine := &nativeEngine{downloader: &Downloader{}}
	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stream.server.Close() })

	choice := nativePlaybackChoices(ProviderMedia{
		URL:      "https://media.example/index.m3u8",
		Playlist: "#EXTM3U\n#EXTINF:4,\nsegment.ts\n#EXT-X-ENDLIST",
	}, 0)
	before, err := engine.nativeOpenPlayback(ctx, choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(before.Session) })
	if err := stream.server.Close(); err != nil {
		t.Fatal(err)
	}

	after, err := engine.nativeOpenPlayback(ctx, choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(after.Session) })
	oldURL, _ := url.Parse(before.URL)
	newURL, _ := url.Parse(after.URL)
	if oldURL.Host == newURL.Host {
		t.Fatalf("播放继续使用失效端口 %s", oldURL.Host)
	}
	client := &http.Client{Timeout: time.Second}
	response, err := client.Get(after.URL)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		t.Fatalf("新监听返回 HTTP %d", response.StatusCode)
	}
}
