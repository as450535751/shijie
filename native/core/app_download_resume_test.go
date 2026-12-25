package core

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestNativeDownloadChunkCount(t *testing.T) {
	cases := []struct {
		total     int64
		chunkSize int64
		want      int
	}{
		{0, 8 << 20, 1},
		{8 << 20, 8 << 20, 1},
		{8<<20 + 1, 8 << 20, 2},
		{24 << 20, 8 << 20, 3},
		{1, 0, 1},
	}
	for _, c := range cases {
		if got := nativeDownloadChunkCount(c.total, c.chunkSize); got != c.want {
			t.Fatalf("chunk count(%d, %d) = %d, want %d", c.total, c.chunkSize, got, c.want)
		}
	}
}

func TestNativeDownloadRange(t *testing.T) {
	if start, end, total, ok := nativeDownloadRange("bytes 0-8388607/25165824"); !ok || start != 0 || end != 8388607 || total != 25165824 {
		t.Fatalf("valid range parse failed: %d %d %d %v", start, end, total, ok)
	}
	if _, _, _, ok := nativeDownloadRange("bytes 5-3/10"); ok {
		t.Fatal("invalid range accepted")
	}
	if _, _, _, ok := nativeDownloadRange("bytes 0-10"); ok {
		t.Fatal("missing total accepted")
	}
}

func TestNativeDownloadProgressRoundTripAndSelfHeal(t *testing.T) {
	directory := t.TempDir()
	manager := &nativeDownloads{}
	progress := nativeDownloadProgress{
		Entry: "media.mp4", Fingerprint: "abc123", Quality: 720, Chunked: true, ChunkSize: 8 << 20,
		Assets: map[string]*nativeDownloadAssetProgress{
			"media.mp4": {URL: "https://example.test/v.mp4", Received: 12, Total: 100, Complete: false, Chunk: 1, Validator: `"etag"`},
		},
	}
	if err := manager.saveProgress(directory, progress); err != nil {
		t.Fatalf("save progress: %v", err)
	}
	loaded := manager.loadProgress(directory, "media.mp4", "abc123", 720)
	if loaded.Chunked != true || loaded.ChunkSize != 8<<20 {
		t.Fatalf("loaded progress mismatch: %+v", loaded)
	}
	asset := loaded.Assets["media.mp4"]
	if asset == nil || asset.Received != 12 || asset.Complete {
		t.Fatalf("loaded asset mismatch: %+v", asset)
	}
	// 损坏的状态文件应被丢弃重建，而不是让下载流程整体失败。
	if err := os.WriteFile(manager.progressPath(directory), []byte("{corrupt"), 0600); err != nil {
		t.Fatalf("write corrupt progress: %v", err)
	}
	rebuilt := manager.loadProgress(directory, "media.mp4", "abc123", 720)
	if rebuilt.Entry != "media.mp4" || rebuilt.Fingerprint != "abc123" || rebuilt.Assets == nil {
		t.Fatalf("corrupt progress not rebuilt: %+v", rebuilt)
	}
	if _, exists := rebuilt.Assets["media.mp4"]; exists {
		t.Fatalf("corrupt progress should drop assets: %+v", rebuilt.Assets)
	}
	// 指纹不一致时同样丢弃旧状态。
	if err := manager.saveProgress(directory, progress); err != nil {
		t.Fatalf("resave progress: %v", err)
	}
	stale := manager.loadProgress(directory, "media.mp4", "different", 720)
	if stale.Fingerprint != "different" || len(stale.Assets) != 0 {
		t.Fatalf("stale fingerprint progress not reset: %+v", stale)
	}
}

func TestNativeDownloadProgressPathTraversalGuard(t *testing.T) {
	directory := t.TempDir()
	manager := &nativeDownloads{}
	progress := nativeDownloadProgress{
		Entry: "media.mp4", Fingerprint: "abc", Quality: 720,
		Assets: map[string]*nativeDownloadAssetProgress{
			"../evil": {URL: "https://example.test/v.mp4"},
			"ok.ts":   {URL: "https://example.test/ok.ts"},
		},
	}
	if err := manager.saveProgress(directory, progress); err != nil {
		t.Fatalf("save progress: %v", err)
	}
	loaded := manager.loadProgress(directory, "media.mp4", "abc", 720)
	if _, exists := loaded.Assets["../evil"]; exists {
		t.Fatalf("path traversal asset accepted: %+v", loaded.Assets)
	}
	if _, exists := loaded.Assets["ok.ts"]; !exists {
		t.Fatalf("valid asset dropped: %+v", loaded.Assets)
	}
}

func TestNativeDownloadsNormalizeControlRetry(t *testing.T) {
	manager := &nativeDownloads{jobs: map[string]*nativeDownloadRecord{}}
	for _, job := range []nativeDownloadRecord{
		{nativeDownloadJob: nativeDownloadJob{ID: "id-1", Index: 1, State: "failed"}},
		{nativeDownloadJob: nativeDownloadJob{ID: "id-3", Index: 3, State: "failed"}},
	} {
		copy := job
		manager.jobs[copy.ID] = &copy
	}
	cases := []struct {
		id, action string
		wantAction string
		wantID     string
	}{
		{"", "retry", "retry", ""},
		{"id-1", "retry", "retry", "id-1"},
		{"", "retry failed", "retryAll", ""},
		{"", "retryFailed", "retryAll", ""},
		{"", "retryAll", "retryAll", ""},
		{"", "retry episode=3", "retry", "id-3"},
		{"", "retry episode=9", "retry episode=9", ""},
		{"source-x", "pauseSource", "pauseSource", "source-x"},
	}
	for _, c := range cases {
		action, id := manager.normalizeControl(c.id, c.action)
		if action != c.wantAction || id != c.wantID {
			t.Fatalf("normalize(%q, %q) = (%q, %q), want (%q, %q)", c.id, c.action, action, id, c.wantAction, c.wantID)
		}
	}
}

func TestNativeDownloadFileStateFieldsRoundTrip(t *testing.T) {
	directory := t.TempDir()
	path := filepath.Join(directory, "media.mp4.json")
	state := nativeDownloadFileState{URL: "https://example.test/v.mp4", Validator: `"tag"`, Total: 100, Complete: true, Received: 100, Chunk: 2}
	encoded, err := json.Marshal(state)
	if err != nil {
		t.Fatalf("marshal state: %v", err)
	}
	if err := nativeDownloadWrite(path, encoded); err != nil {
		t.Fatalf("write state: %v", err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read state: %v", err)
	}
	var loaded nativeDownloadFileState
	if err := json.Unmarshal(data, &loaded); err != nil {
		t.Fatalf("unmarshal state: %v", err)
	}
	if loaded.Received != 100 || loaded.Chunk != 2 || !loaded.Complete || loaded.Total != 100 {
		t.Fatalf("state round trip mismatch: %+v", loaded)
	}
}

func TestEstimateChunkedTotalGuards(t *testing.T) {
	if got := estimateChunkedTotal(3<<30, 1, 1048); got != 0 {
		t.Fatalf("tiny sample estimate = %d, want 0", got)
	}
	if got := estimateChunkedTotal(3<<30, 2, 1048); got != 0 {
		t.Fatalf("two sample estimate = %d, want 0", got)
	}
	if got := estimateChunkedTotal(800<<20, 8, 100); got != 100*(100<<20) {
		t.Fatalf("stable estimate = %d", got)
	}
	if got := estimateChunkedTotal(3<<30, 20, 1048); got > (3<<30)*20 {
		t.Fatalf("estimate %d exceeds the safety cap", got)
	}
	if got := estimateChunkedTotal(0, 10, 100); got != 0 {
		t.Fatalf("empty estimate = %d", got)
	}
}
