package core

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestNativeDownloadPlaybackKeepPreservesPartial(t *testing.T) {
	const content = "abcdefghijklmnop"
	const firstRange = "bytes=0-15"
	const resumedRange = "bytes=5-15"
	origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "video/mp4")
		w.Header().Set("ETag", `"video"`)
		switch r.Header.Get("Range") {
		case firstRange:
			w.Header().Set("Content-Range", "bytes 0-15/16")
			w.Header().Set("Content-Length", "16")
			w.WriteHeader(http.StatusPartialContent)
			fmt.Fprint(w, content[:5])
			w.(http.Flusher).Flush()
			<-r.Context().Done()
		case "bytes=0-0", resumedRange:
			http.ServeContent(w, r, "video.mp4", time.Time{}, bytes.NewReader([]byte(content)))
		default:
			t.Errorf("unexpected range %q", r.Header.Get("Range"))
			http.Error(w, "unexpected range", http.StatusBadRequest)
		}
	})
	const source = "playback-keep-test"
	manager := newTestDownloadManager(t, source)
	manager.engine = engine
	drama := testDownloadDrama(source, "lesson")
	media := ProviderMedia{URL: origin.URL + "/video.mp4"}
	id := nativeDownloadID(drama.ID, 1)
	input := nativeInput{Drama: drama, CacheOwner: "owner", DownloadOrigin: nativePlaybackCacheOrigin, cachedMedia: &media,
		Entries: []nativeDownloadEpisode{{Chapter: testDownloadChapter(source, "lesson", 1), Index: 1}}}
	if _, err := manager.enqueueContext(context.Background(), input); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(manager.jobDirectory(nativeDownloadJob{ID: id}), "media.mp4")
	deadline := time.Now().Add(5 * time.Second)
	for {
		if info, err := os.Stat(path + ".part0"); err == nil && info.Size() == 5 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("download did not save partial data")
		}
		time.Sleep(10 * time.Millisecond)
	}
	if state, err := manager.settlePlaybackCache(id, "owner", "hold"); state != "incomplete" || err != nil {
		t.Fatalf("hold = %q, %v", state, err)
	}
	manager.workers.Wait()
	if data, err := os.ReadFile(path + ".part0"); string(data) != content[:5] || err != nil {
		t.Fatalf("held partial = %q, %v", data, err)
	}
	if _, err := manager.settlePlaybackCache(id, "owner", "keep"); err != nil {
		t.Fatal(err)
	}
	manager.workers.Wait()
	if data, err := os.ReadFile(path); string(data) != content || err != nil {
		t.Fatalf("promoted download = %q, %v", data, err)
	}
	jobs, err := manager.snapshot()
	if err != nil || len(jobs) != 1 || jobs[0].State != "converting" || jobs[0].CanRestart {
		t.Fatalf("visible promoted task = %+v, %v", jobs, err)
	}
}

func TestNativeDownloadRestartPendingJob(t *testing.T) {
	const source = "restart-pending-job-test"
	manager := newTestDownloadManager(t, source)
	manager.resolve = func(context.Context, nativeDownloadJob) (ProviderMedia, error) {
		return ProviderMedia{}, errors.New("origin has no media")
	}
	drama := testDownloadDrama(source, "lesson")
	id := nativeDownloadID(drama.ID, 1)
	job := &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: id, Drama: drama, Index: 1, State: "downloading"}}
	manager.jobs[id] = job
	directory := manager.jobDirectory(job.nativeDownloadJob)
	if err := os.MkdirAll(directory, 0700); err != nil {
		t.Fatal(err)
	}
	partial := filepath.Join(directory, "media.mp4.part0")
	if err := os.WriteFile(partial, []byte("partial"), 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	manager.workers.Add(1)
	manager.run(ctx, job.nativeDownloadJob)
	if job.FailureCount != 0 {
		t.Fatalf("cancellation counted as failure: %d", job.FailureCount)
	}
	result, err := manager.controlBatch(context.Background(), []string{id}, "restart")
	if err != nil || len(result.Completed) != 1 || len(result.Failures) != 0 {
		t.Fatalf("batch restart = %+v, %v", result, err)
	}
	manager.workers.Wait()
	if _, err := os.Stat(partial); !os.IsNotExist(err) {
		t.Fatalf("restart left partial file: %v", err)
	}
	if job.FailureCount != 1 || job.RestartPending {
		t.Fatalf("restart did not reset failure history: %+v", job)
	}
	for state := range map[string]bool{"queued": true, "downloading": true, "paused": true, "failed": true} {
		job.State = state
		if err := manager.control(id, "restart"); err != nil {
			t.Fatalf("restart rejected for %s: %v", state, err)
		}
		manager.workers.Wait()
		if job.RestartPending {
			t.Fatalf("restart pending after %s", state)
		}
	}
	job.State = "completed"
	if err := manager.control(id, "restart"); err == nil {
		t.Fatal("restart accepted for completed job")
	}
	job.State = "failed"
	job.FailureCount = nativeDownloadRestartAfter
	if err := manager.saveLocked(); err != nil {
		t.Fatal(err)
	}
	loaded := nativeDownloads{root: manager.root, jobs: map[string]*nativeDownloadRecord{}}
	if err := loaded.load(); err != nil {
		t.Fatal(err)
	}
	jobs, err := loaded.snapshot()
	if err != nil || len(jobs) != 1 || !jobs[0].CanRestart {
		t.Fatalf("restart eligibility did not survive reload = %+v, %v", jobs, err)
	}
}

func TestNativeDownloadRestartBatchWhileConverting(t *testing.T) {
	const source = "restart-converting-test"
	manager := newTestDownloadManager(t, source)
	manager.resolve = func(context.Context, nativeDownloadJob) (ProviderMedia, error) {
		return ProviderMedia{}, errors.New("origin has no media")
	}
	drama := testDownloadDrama(source, "lesson")
	id := nativeDownloadID(drama.ID, 1)
	job := &nativeDownloadRecord{
		nativeDownloadJob: nativeDownloadJob{ID: id, Drama: drama, Index: 1, State: "converting"},
		File:              "media.mp4",
		HLSPlayback:       &nativeHLSPlaybackRecord{Identity: "old"},
	}
	manager.jobs[id] = job
	manager.converting[id] = true
	directory := manager.jobDirectory(job.nativeDownloadJob)
	if err := os.MkdirAll(directory, 0700); err != nil {
		t.Fatal(err)
	}
	temporary := filepath.Join(directory, nativeConversionFile)
	if err := os.WriteFile(temporary, []byte("converting"), 0600); err != nil {
		t.Fatal(err)
	}
	result, err := manager.controlBatch(context.Background(), []string{id}, "restart")
	if err != nil || len(result.Completed) != 1 || len(result.Failures) != 0 {
		t.Fatalf("batch restart = %+v, %v", result, err)
	}
	if job.State != "queued" || !job.RestartPending || manager.active[id] != nil {
		t.Fatalf("restart queued before conversion release: %+v", job)
	}
	if err := manager.finishConversion(id, "cancel", 0); err != nil {
		t.Fatal(err)
	}
	manager.workers.Wait()
	if job.RestartPending || job.HLSPlayback != nil || manager.converting[id] {
		t.Fatalf("restart after conversion release = %+v", job)
	}
	if _, err := os.Stat(temporary); !os.IsNotExist(err) {
		t.Fatalf("restart left conversion temporary: %v", err)
	}
}

func TestNativeDownloadDirectContinuesFromPartial(t *testing.T) {
	for _, tc := range []struct {
		name        string
		allowsRange bool
		key         []byte
	}{
		{name: "MP4_range", allowsRange: true},
		{name: "MP4_no_range"},
		{name: "CENC_MP4_range", allowsRange: true, key: bytes.Repeat([]byte{3}, 16)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			const split = 100
			body := bytes.Repeat([]byte("0123456789abcdef"), 256)
			if tc.allowsRange {
				body = append(bytes.Repeat([]byte{5}, int(nativeDownloadChunkSize)), body...)
			}
			var mu sync.Mutex
			var dataRanges []string
			origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "video/mp4")
				w.Header().Set("ETag", `"mp4"`)
				rangeHeader := r.Header.Get("Range")
				if rangeHeader != "bytes=0-0" {
					mu.Lock()
					dataRanges = append(dataRanges, rangeHeader)
					mu.Unlock()
				}
				if !tc.allowsRange {
					w.Header().Set("Content-Length", strconv.Itoa(len(body)))
					if rangeHeader == "bytes=0-0" {
						w.WriteHeader(http.StatusOK)
						return
					}
					mu.Lock()
					first := len(dataRanges) == 1
					mu.Unlock()
					if first {
						_, _ = w.Write(body[:split])
						return
					}
					_, _ = w.Write(body)
					return
				}
				if rangeHeader == fmt.Sprintf("bytes=%d-%d", nativeDownloadChunkSize, len(body)-1) {
					w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", nativeDownloadChunkSize, len(body)-1, len(body)))
					w.Header().Set("Content-Length", strconv.Itoa(len(body)-int(nativeDownloadChunkSize)))
					w.WriteHeader(http.StatusPartialContent)
					_, _ = w.Write(body[nativeDownloadChunkSize : nativeDownloadChunkSize+split])
					return
				}
				http.ServeContent(w, r, "video.mp4", time.Time{}, bytes.NewReader(body))
			})
			manager := newTestDownloadManager(t, "direct-resume-test")
			manager.engine = engine
			job := nativeDownloadJob{ID: "episode"}
			media := ProviderMedia{URL: origin.URL + "/video.mp4", CENCKey: tc.key}
			if _, err := manager.transferMedia(context.Background(), job, media); !errors.Is(err, errNativeDownloadIncomplete) {
				t.Fatalf("interrupted transfer returned %v", err)
			}
			part := "media.mp4.part0"
			if tc.allowsRange {
				part = "media.mp4.part1"
			}
			partial := filepath.Join(manager.jobDirectory(job), part)
			if info, err := os.Stat(partial); err != nil || info.Size() != split {
				t.Fatalf("partial file = %v, %v", info, err)
			}
			changed := media
			changed.URL += "?new=1"
			if _, err := manager.transferMedia(context.Background(), job, changed); !errors.Is(err, errNativeDownloadMediaChanged) {
				t.Fatalf("changed URL returned %v", err)
			}
			if info, err := os.Stat(partial); err != nil || info.Size() != split {
				t.Fatalf("changed URL modified partial = %v, %v", info, err)
			}
			result, err := manager.transferMedia(context.Background(), job, media)
			if err != nil {
				t.Fatal(err)
			}
			if result.key != fmt.Sprintf("%x", tc.key) {
				t.Fatalf("returned key = %q", result.key)
			}
			got, err := os.ReadFile(filepath.Join(manager.jobDirectory(job), result.file))
			if err != nil || !bytes.Equal(got, body) {
				t.Fatalf("final data mismatch, len=%d, err=%v", len(got), err)
			}
			want := []string{"", ""}
			if tc.allowsRange {
				want = []string{
					fmt.Sprintf("bytes=0-%d", nativeDownloadChunkSize-1),
					fmt.Sprintf("bytes=%d-%d", nativeDownloadChunkSize, len(body)-1),
					fmt.Sprintf("bytes=%d-%d", nativeDownloadChunkSize+split, len(body)-1),
				}
			}
			mu.Lock()
			defer mu.Unlock()
			if !reflect.DeepEqual(dataRanges, want) {
				t.Fatalf("data requests = %q, want %q", dataRanges, want)
			}
		})
	}
}

func TestNativeDownloadHLSContinuesByAsset(t *testing.T) {
	for _, tc := range []struct {
		name, extras, extension string
		validators              bool
	}{
		{name: "MPEG_TS", extension: ".ts", validators: true},
		{name: "fMP4", extras: "#EXT-X-MAP:URI=\"init.mp4\"\n", extension: ".m4s", validators: true},
		{name: "AES_128_no_validator", extras: "#EXT-X-KEY:METHOD=AES-128,URI=\"media.key\"\n", extension: ".ts"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			playlist := "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n" + tc.extras +
				"#EXTINF:2,\nfirst" + tc.extension + "\n#EXTINF:2,\nlast" + tc.extension + "\n#EXT-X-ENDLIST\n"
			const content = "abcdefghijklmnop"
			var first, keyOrInit atomic.Int32
			var mu sync.Mutex
			var lastRanges []string
			origin, engine := newWarmTestOrigin(t, func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/index.m3u8":
					fmt.Fprint(w, playlist)
				case "/first" + tc.extension:
					first.Add(1)
					fmt.Fprint(w, content)
				case "/init.mp4", "/media.key":
					keyOrInit.Add(1)
					fmt.Fprint(w, content)
				case "/last" + tc.extension:
					if tc.validators {
						w.Header().Set("ETag", `"hls"`)
					}
					mu.Lock()
					lastRanges = append(lastRanges, r.Header.Get("Range"))
					interrupted := len(lastRanges) == 1
					mu.Unlock()
					if interrupted {
						w.Header().Set("Content-Length", strconv.Itoa(len(content)))
						fmt.Fprint(w, content[:5])
						return
					}
					if tc.validators && r.Header.Get("If-Range") != `"hls"` {
						t.Error("resumed segment omitted If-Range")
					}
					http.ServeContent(w, r, "last"+tc.extension, time.Time{}, bytes.NewReader([]byte(content)))
				default:
					http.NotFound(w, r)
				}
			})
			manager := newTestDownloadManager(t, "hls-resume-test")
			manager.engine = engine
			job := nativeDownloadJob{ID: "episode"}
			media := ProviderMedia{URL: origin.URL + "/index.m3u8"}
			if _, err := manager.transferMedia(context.Background(), job, media); !errors.Is(err, errNativeDownloadIncomplete) {
				t.Fatalf("interrupted transfer returned %v", err)
			}
			result, err := manager.transferMedia(context.Background(), job, media)
			if err != nil || result.file != "index.m3u8" {
				t.Fatalf("resume returned %+v, %v", result, err)
			}
			if got := first.Load(); got != 1 {
				t.Fatalf("completed segment fetched %d times", got)
			}
			if tc.extras != "" && keyOrInit.Load() != 1 {
				t.Fatalf("completed key/init fetched %d times", keyOrInit.Load())
			}
			name := nativeDownloadAssetName(origin.URL+"/last"+tc.extension, tc.extension)
			got, err := os.ReadFile(filepath.Join(manager.jobDirectory(job), name))
			if err != nil || string(got) != content {
				t.Fatalf("last segment = %q, %v", got, err)
			}
			mu.Lock()
			defer mu.Unlock()
			want := []string{"", ""}
			if tc.validators {
				want[1] = "bytes=5-"
			}
			if !reflect.DeepEqual(lastRanges, want) {
				t.Fatalf("incomplete segment ranges = %q, want %q", lastRanges, want)
			}
		})
	}
}
