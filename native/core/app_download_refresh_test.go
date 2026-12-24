package core

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestNativeDownloadHLSRefreshesSameSourcePlaylist(t *testing.T) {
	const content = "abcdefghijklmnop"
	var phase atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		current := phase.Load()
		switch r.URL.Path {
		case "/index.m3u8":
			if current == 0 {
				fmt.Fprint(w, "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\nold1.ts\n#EXTINF:2,\nold2.ts\n#EXT-X-ENDLIST\n")
			} else {
				fmt.Fprint(w, "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\nnew1.ts\n#EXTINF:2,\nnew2.ts\n#EXT-X-ENDLIST\n")
			}
		case "/old1.ts", "/new1.ts", "/new2.ts":
			fmt.Fprint(w, content)
		case "/old2.ts":
			w.Header().Set("Content-Length", fmt.Sprint(len(content)))
			fmt.Fprint(w, content[:5])
		default:
			http.NotFound(w, r)
		}
	})
	manager := newTestDownloadManager(t, "hls-refresh-test")
	manager.engine = engine
	job := nativeDownloadJob{ID: "episode"}
	media := ProviderMedia{URL: origin.URL + "/index.m3u8"}
	if _, err := manager.transferMedia(context.Background(), job, media); !errors.Is(err, errNativeDownloadIncomplete) {
		t.Fatalf("interrupted transfer returned %v", err)
	}
	directory := manager.jobDirectory(job)
	oldAsset := filepath.Join(directory, nativeDownloadAssetName(origin.URL+"/old1.ts", ".ts"))
	if _, err := os.Stat(oldAsset); err != nil {
		t.Fatalf("old asset missing before refresh: %v", err)
	}
	phase.Store(1)
	result, err := manager.transferMedia(context.Background(), job, media)
	if err != nil {
		t.Fatalf("refreshed playlist transfer returned %v", err)
	}
	if result.file != "index.m3u8" {
		t.Fatalf("result file = %q", result.file)
	}
	if _, err := os.Stat(oldAsset); !os.IsNotExist(err) {
		t.Fatalf("stale asset was kept after refresh: %v", err)
	}
	for _, name := range []string{"new1.ts", "new2.ts"} {
		path := filepath.Join(directory, nativeDownloadAssetName(origin.URL+"/"+name, ".ts"))
		data, err := os.ReadFile(path)
		if err != nil || string(data) != content {
			t.Fatalf("new asset %s = %q, %v", name, data, err)
		}
	}
}

func TestNativeDownloadHLSSignedURLRefreshResumes(t *testing.T) {
	const content = "abcdefghijklmnop"
	var phase atomic.Int32
	var firstHits, lastHits atomic.Int32
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		token := "old"
		if phase.Load() == 1 {
			token = "new"
		}
		switch r.URL.Path {
		case "/index.m3u8":
			fmt.Fprintf(w, "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\nfirst.ts?auth_key=%s\n#EXTINF:2,\nlast.ts?auth_key=%s\n#EXT-X-ENDLIST\n", token, token)
		case "/first.ts":
			firstHits.Add(1)
			fmt.Fprint(w, content)
		case "/last.ts":
			lastHits.Add(1)
			w.Header().Set("ETag", `"hls"`)
			if phase.Load() == 0 {
				w.Header().Set("Content-Length", fmt.Sprint(len(content)))
				fmt.Fprint(w, content[:5])
				return
			}
			fmt.Fprint(w, content)
		default:
			http.NotFound(w, r)
		}
	})
	manager := newTestDownloadManager(t, "hls-signed-url-refresh-test")
	manager.engine = engine
	job := nativeDownloadJob{ID: "episode"}
	media := ProviderMedia{URL: origin.URL + "/index.m3u8?auth_key=old"}
	if _, err := manager.transferMedia(context.Background(), job, media); !errors.Is(err, errNativeDownloadIncomplete) {
		t.Fatalf("interrupted transfer returned %v", err)
	}
	phase.Store(1)
	media.URL = origin.URL + "/index.m3u8?auth_key=new"
	result, err := manager.transferMedia(context.Background(), job, media)
	if err != nil || result.file != "index.m3u8" {
		t.Fatalf("resumed transfer returned %+v, %v", result, err)
	}
	if firstHits.Load() != 1 {
		t.Fatalf("completed segment fetched %d times", firstHits.Load())
	}
	if lastHits.Load() != 2 {
		t.Fatalf("interrupted segment requests = %d, want 2", lastHits.Load())
	}
	index, err := os.ReadFile(filepath.Join(manager.jobDirectory(job), "index.m3u8"))
	if err != nil || !strings.Contains(string(index), nativeDownloadAssetName(origin.URL+"/first.ts?auth_key=new", ".ts")) {
		t.Fatalf("rewritten playlist = %q, %v", index, err)
	}
}

func TestNativeDownloadDetectsHLSBehindOpaqueAPI(t *testing.T) {
	for _, tc := range []struct {
		name, contentType string
		withContentType   bool
	}{
		{name: "Content-Type", contentType: "application/vnd.apple.mpegurl", withContentType: true},
		{name: "body only"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			const playlist = "#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-TARGETDURATION:20\n#EXTINF:20,\nseg0.ts\n#EXT-X-ENDLIST\n"
			const segment = "transport-stream-bytes"
			var segmentHits atomic.Int32
			origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
				if tc.withContentType {
					w.Header().Set("Content-Type", tc.contentType)
				}
				switch r.URL.Path {
				case "/api.php/m3u8/fzdecode":
					if r.Header.Get("Range") == "bytes=0-511" {
						w.Header().Set("Content-Range", fmt.Sprintf("bytes 0-511/%d", len(playlist)))
						w.Header().Set("Content-Length", "512")
						w.WriteHeader(http.StatusPartialContent)
						_, _ = w.Write([]byte(playlist))
						return
					}
					fmt.Fprint(w, playlist)
				case "/seg0.ts", "/api.php/m3u8/seg0.ts":
					segmentHits.Add(1)
					if tc.withContentType {
						w.Header().Set("Content-Type", "video/mp2t")
					}
					http.ServeContent(w, r, "seg0.ts", time.Time{}, bytes.NewReader([]byte(segment)))
				default:
					http.NotFound(w, r)
				}
			})
			manager := newTestDownloadManager(t, "opaque-hls-api")
			manager.engine = engine
			job := nativeDownloadJob{ID: "episode"}
			media := ProviderMedia{URL: origin.URL + "/api.php/m3u8/fzdecode?path=fangzhou%2Findex.m3u8&videoId=1"}
			result, err := manager.transferMedia(context.Background(), job, media)
			if err != nil || result.file != "index.m3u8" {
				t.Fatalf("transfer returned %+v, %v", result, err)
			}
			if segmentHits.Load() != 1 {
				t.Fatalf("segment requests = %d", segmentHits.Load())
			}
			directory := manager.jobDirectory(job)
			if _, err := os.Stat(filepath.Join(directory, "media.mp4")); !os.IsNotExist(err) {
				t.Fatalf("HLS API response was stored as media.mp4: %v", err)
			}
			index, err := os.ReadFile(filepath.Join(directory, "index.m3u8"))
			if err != nil || !strings.HasPrefix(string(index), "#EXTM3U") {
				t.Fatalf("playlist = %q, %v", index, err)
			}
			asset := nativeDownloadAssetName(origin.URL+"/api.php/m3u8/seg0.ts", ".ts")
			data, err := os.ReadFile(filepath.Join(directory, asset))
			if err != nil || string(data) != segment {
				t.Fatalf("segment = %q, %v", data, err)
			}
		})
	}
}

func TestNativeDownloadReplacesLegacyPlaylistTextInMediaMP4(t *testing.T) {
	const playlist = "#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-TARGETDURATION:20\n#EXTINF:20,\nseg0.ts\n#EXT-X-ENDLIST\n"
	const segment = "transport-stream-bytes"
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		switch r.URL.Path {
		case "/api.php/m3u8/fzdecode":
			if r.Header.Get("Range") == "bytes=0-511" {
				w.Header().Set("Content-Range", fmt.Sprintf("bytes 0-511/%d", len(playlist)))
				w.WriteHeader(http.StatusPartialContent)
			}
			fmt.Fprint(w, playlist)
		case "/seg0.ts", "/api.php/m3u8/seg0.ts":
			http.ServeContent(w, r, "seg0.ts", time.Time{}, bytes.NewReader([]byte(segment)))
		default:
			http.NotFound(w, r)
		}
	})
	manager := newTestDownloadManager(t, "legacy-hls-api")
	manager.engine = engine
	job := nativeDownloadJob{ID: "episode"}
	media := ProviderMedia{URL: origin.URL + "/api.php/m3u8/fzdecode?path=fangzhou%2Findex.m3u8&videoId=1"}
	directory := manager.jobDirectory(job)
	if err := os.MkdirAll(directory, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, "media.mp4"), []byte(playlist), 0600); err != nil {
		t.Fatal(err)
	}
	identity := "media.mp4\x00" + media.URL + "\x00\x00" + strconv.Itoa(media.Quality)
	digest := sha256.Sum256([]byte(identity))
	if err := os.WriteFile(filepath.Join(directory, ".bundle"), []byte(hex.EncodeToString(digest[:])), 0600); err != nil {
		t.Fatal(err)
	}
	result, err := manager.transferMedia(context.Background(), job, media)
	if err != nil || result.file != "index.m3u8" {
		t.Fatalf("legacy upgrade returned %+v, %v", result, err)
	}
	if _, err := os.Stat(filepath.Join(directory, "media.mp4")); !os.IsNotExist(err) {
		t.Fatalf("legacy playlist text kept: %v", err)
	}
	asset := nativeDownloadAssetName(origin.URL+"/api.php/m3u8/seg0.ts", ".ts")
	data, err := os.ReadFile(filepath.Join(directory, asset))
	if err != nil || string(data) != segment {
		t.Fatalf("segment = %q, %v", data, err)
	}
}

func TestNativeDownloadHLSContentSniffKeepsNonPlaylistResponse(t *testing.T) {
	const body = "not-a-playlist"
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/octet-stream")
		http.ServeContent(w, r, "clip", time.Time{}, bytes.NewReader([]byte(body)))
	})
	manager := newTestDownloadManager(t, "opaque-non-hls")
	manager.engine = engine
	job := nativeDownloadJob{ID: "episode"}
	result, err := manager.transferMedia(context.Background(), job, ProviderMedia{URL: origin.URL + "/api.php/download?id=1"})
	if err != nil || result.file != "media.mp4" {
		t.Fatalf("non-HLS response returned %+v, %v", result, err)
	}
	data, err := os.ReadFile(filepath.Join(manager.jobDirectory(job), "media.mp4"))
	if err != nil || string(data) != body {
		t.Fatalf("media = %q, %v", data, err)
	}
}
