package core

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestPlaybackCacheHoldAndKeep(t *testing.T) {
	job := &nativeDownloadRecord{
		Origin:            nativePlaybackCacheOrigin,
		cacheOwners:       map[string]bool{"player": true, "window": true},
		nativeDownloadJob: nativeDownloadJob{ID: "fixture", State: "downloading"},
	}
	cancelled := 0
	manager := nativeDownloads{
		root:   t.TempDir(),
		jobs:   map[string]*nativeDownloadRecord{job.ID: job},
		active: map[string]context.CancelFunc{job.ID: func() { cancelled++ }},
	}
	if state, err := manager.settlePlaybackCache(job.ID, "player", "hold"); err != nil || state != "incomplete" || cancelled != 0 {
		t.Fatalf("first hold: state=%q cancelled=%d err=%v", state, cancelled, err)
	}
	if state, err := manager.settlePlaybackCache(job.ID, "window", "hold"); err != nil || state != "incomplete" || cancelled != 1 || job.State != "paused" {
		t.Fatalf("last hold: state=%q job=%q cancelled=%d err=%v", state, job.State, cancelled, err)
	}
	if _, err := manager.settlePlaybackCache(job.ID, "window", "keep"); err != nil || job.Origin != "" || job.State != "queued" {
		t.Fatalf("keep: origin=%q job=%q err=%v", job.Origin, job.State, err)
	}
	if state, err := manager.settlePlaybackCache(job.ID, "player", "discard"); err != nil || state != "" || manager.jobs[job.ID] == nil {
		t.Fatalf("old owner affected promoted download: state=%q err=%v", state, err)
	}
}

func TestPlaybackCacheDiscardRemovesCompletedFiles(t *testing.T) {
	job := &nativeDownloadRecord{
		Origin:            nativePlaybackCacheOrigin,
		cacheOwners:       map[string]bool{"player": true},
		nativeDownloadJob: nativeDownloadJob{ID: "fixture", State: "converting"},
	}
	manager := nativeDownloads{root: t.TempDir(), jobs: map[string]*nativeDownloadRecord{job.ID: job}}
	folder := manager.jobDirectory(job.nativeDownloadJob)
	if err := os.MkdirAll(folder, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(folder, "media.mp4"), []byte("fixture"), 0600); err != nil {
		t.Fatal(err)
	}
	if state, err := manager.settlePlaybackCache(job.ID, "player", "hold"); err != nil || state != "complete" {
		t.Fatalf("hold: state=%q err=%v", state, err)
	}
	if _, err := manager.settlePlaybackCache(job.ID, "player", "discard"); err != nil || manager.jobs[job.ID] != nil {
		t.Fatalf("discard failed: %v", err)
	}
	if _, err := os.Stat(folder); !os.IsNotExist(err) {
		t.Fatalf("discard left the job directory: %v", err)
	}
}

func TestPlaybackCacheStatusWire(t *testing.T) {
	var input nativeInput
	if err := json.Unmarshal([]byte(`{"action":"playbackCache","command":"status","playbackSession":"plan"}`), &input); err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{playbacks: map[string]nativePlaybackChoice{"plan": {}}}
	status, err := engine.nativePlaybackCache(context.Background(), input)
	value, ok := status.(nativePlaybackCacheStatus)
	if !ok || err != nil || value.Mode != "legacy" || value.Reason != "local-playback" {
		t.Fatalf("wire status = %#v, %v", status, err)
	}
	body, err := json.Marshal(value)
	if err != nil || string(body) != `{"mode":"legacy","reason":"local-playback","ranges":[]}` {
		t.Fatalf("wire status json = %s, %v", body, err)
	}
}
