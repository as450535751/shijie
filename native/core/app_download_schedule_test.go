package core

import (
	"context"
	"io"
	"sort"
	"testing"
	"time"
)

func TestDownloadPriorityAndAutomaticConditions(t *testing.T) {
	jobs := []*nativeDownloadRecord{
		{Origin: "follow", nativeDownloadJob: nativeDownloadJob{Created: 1}},
		{nativeDownloadJob: nativeDownloadJob{Created: 3}},
		{Origin: "watch", nativeDownloadJob: nativeDownloadJob{Created: 5}},
		{nativeDownloadJob: nativeDownloadJob{Created: 2}},
	}
	sort.SliceStable(jobs, func(i, j int) bool { return higherDownloadPriority(jobs[i], jobs[j]) })
	if jobs[0].Origin != "watch" || jobs[1].Created != 2 || jobs[2].Created != 3 || jobs[3].Origin != "follow" {
		t.Fatalf("download priorities = %v, %v, %v, %v", jobs[0], jobs[1], jobs[2], jobs[3])
	}

	day := time.Date(2026, 12, 1, 12, 0, 0, 0, time.Local)
	manager := nativeDownloads{conditionsAt: day, onWifi: true}
	job := &nativeDownloadRecord{Origin: "follow", AutoWifiOnly: true, AutoWindow: "nightOrCharging"}
	if manager.automaticAllowed(job, day) {
		t.Fatal("daytime automatic download started off charger")
	}
	manager.charging = true
	if !manager.automaticAllowed(job, day) || manager.automaticAllowed(job, day.Add(2*time.Minute)) {
		t.Fatal("charging and Wi-Fi must be fresh and active")
	}
	manager.onWifi = false
	if manager.automaticAllowed(job, day) || !manager.automaticAllowed(jobs[1], day) {
		t.Fatal("Wi-Fi gating should only block automatic downloads")
	}
}

func TestAutomaticDownloadReturnsToQueueWhenWifiDrops(t *testing.T) {
	cancelled := false
	record := &nativeDownloadRecord{
		Origin: "watch", AutoWifiOnly: true,
		nativeDownloadJob: nativeDownloadJob{ID: "active", State: "downloading"},
	}
	manager := nativeDownloads{
		root: t.TempDir(), concurrency: 1,
		jobs:   map[string]*nativeDownloadRecord{"active": record},
		active: map[string]context.CancelFunc{"active": func() { cancelled = true }},
	}
	manager.updateAutomaticConditions(false, true)
	if !cancelled || record.State != "queued" {
		t.Fatalf("Wi-Fi loss left a running task: cancelled=%v state=%s", cancelled, record.State)
	}
}

func TestDownloadRetriesOnlyTemporaryFailures(t *testing.T) {
	if !retryableDownloadError(io.ErrUnexpectedEOF) ||
		!retryableDownloadError(nativeDownloadError(503)) ||
		retryableDownloadError(nativeDownloadError(403)) ||
		retryableDownloadError(nativeDownloadError(404)) {
		t.Fatal("unexpected download retry classification")
	}
}
