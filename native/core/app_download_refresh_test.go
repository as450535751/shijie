package core

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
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
