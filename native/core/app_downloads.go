package core

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	nativeDownloadIndexVersion = 2
	nativeDownloadIndexMaxSize = 64 << 20
	nativeDownloadMaxPending   = 5000
	nativeDownloadRestartAfter = 3
)

var errNativeLocalFile = errors.New("本地文件缺失或不完整，请重新下载或选择在线播放")

type nativeDownloadEpisode struct {
	Chapter Chapter `json:"chapter"`
	Index   int     `json:"index"`
}

type nativeDownloadJob struct {
	ID            string           `json:"id"`
	Drama         LibraryDrama     `json:"drama"`
	Chapter       Chapter          `json:"chapter"`
	Index         int              `json:"index"`
	Quality       int              `json:"quality"`
	ActualQuality int              `json:"actualQuality"`
	State         string           `json:"state"`
	Archived      bool             `json:"archived,omitempty"`
	Folder        string           `json:"folder,omitempty"`
	Bytes         int64            `json:"bytes"`
	Total         int64            `json:"total"`
	Progress      float64          `json:"progress"`
	Error         string           `json:"error,omitempty"`
	Created       int64            `json:"created"`
	Revision      int64            `json:"revision,omitempty"`
	DurationMS    int64            `json:"durationMs,omitempty"`
	DanmakuCached bool             `json:"danmakuCached,omitempty"`
	DanmakuCount  int              `json:"danmakuCount,omitempty"`
	CanRestart    bool             `json:"canRestart,omitempty"`
	Link          *nativeLinkMedia `json:"link,omitempty"`
	cachedMedia   *ProviderMedia
	cacheIdentity string
}

type nativeDownloadRecord struct {
	nativeDownloadJob
	File            string                        `json:"file,omitempty"`
	Key             string                        `json:"key,omitempty"`
	Output          string                        `json:"output,omitempty"`
	ConversionBytes int64                         `json:"conversionBytes,omitempty"`
	Origin          string                        `json:"origin,omitempty"`
	AutoWifiOnly    bool                          `json:"autoWifiOnly,omitempty"`
	AutoWindow      string                        `json:"autoWindow,omitempty"`
	RetryCount      int                           `json:"retryCount,omitempty"`
	RetryAt         int64                         `json:"retryAt,omitempty"`
	FailureCount    int                           `json:"failureCount,omitempty"`
	RestartPending  bool                          `json:"restartPending,omitempty"`
	CompletedMedia  *nativeCompletedPlaybackMedia `json:"completedMedia,omitempty"`
	HLSPlayback     *nativeHLSPlaybackRecord      `json:"hlsPlayback,omitempty"`
	cacheOwners     map[string]bool
	cacheReady      func()
}

type nativeDownloadIndexEntry struct {
	nativeDownloadRecord
	Drama   *LibraryDrama `json:"drama,omitempty"`
	DramaID string        `json:"dramaId"`
}

type nativeDownloadIndex struct {
	Version int                         `json:"version"`
	Dramas  map[string]LibraryDrama     `json:"dramas"`
	Records []*nativeDownloadIndexEntry `json:"records"`
}

func encodeNativeDownloadIndex(jobs map[string]*nativeDownloadRecord) ([]byte, error) {
	records := make([]*nativeDownloadRecord, 0, len(jobs))
	for _, job := range jobs {
		records = append(records, job)
	}
	sort.Slice(records, func(i, j int) bool {
		if records[i].Created == records[j].Created {
			return records[i].ID < records[j].ID
		}
		return records[i].Created < records[j].Created
	})
	dramas := make(map[string]LibraryDrama)
	entries := make([]*nativeDownloadIndexEntry, 0, len(records))
	for _, job := range records {
		drama := job.Drama
		if existing, ok := dramas[drama.ID]; ok {
			dramas[drama.ID] = MergeNativeDrama(existing, drama)
		} else {
			dramas[drama.ID] = drama
		}
		entries = append(entries, &nativeDownloadIndexEntry{
			nativeDownloadRecord: *job,
			DramaID:              drama.ID,
		})
	}
	return json.Marshal(nativeDownloadIndex{
		Version: nativeDownloadIndexVersion,
		Dramas:  dramas,
		Records: entries,
	})
}

func decodeNativeDownloadIndex(data []byte) ([]*nativeDownloadRecord, error) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 {
		return nil, errors.New("下载记录无法解析，原文件已保留")
	}
	if trimmed[0] == '[' {
		var records []*nativeDownloadRecord
		if json.Unmarshal(trimmed, &records) != nil || records == nil {
			return nil, errors.New("下载记录无法解析，原文件已保留")
		}
		return records, nil
	}
	if trimmed[0] != '{' {
		return nil, errors.New("下载记录无法解析，原文件已保留")
	}
	var index nativeDownloadIndex
	if json.Unmarshal(trimmed, &index) != nil || index.Version != nativeDownloadIndexVersion || index.Dramas == nil || index.Records == nil {
		return nil, errors.New("下载记录无法解析，原文件已保留")
	}
	records := make([]*nativeDownloadRecord, 0, len(index.Records))
	for _, entry := range index.Records {
		if entry == nil || entry.DramaID == "" {
			return nil, errors.New("下载记录条目无效，原索引和文件已保留")
		}
		drama, ok := index.Dramas[entry.DramaID]
		if !ok || drama.ID != entry.DramaID {
			return nil, errors.New("下载记录条目无效，原索引和文件已保留")
		}
		record := entry.nativeDownloadRecord
		record.Drama = drama
		records = append(records, &record)
	}
	return records, nil
}

type nativeDownloadResult struct {
	file    string
	key     string
	quality int
	media   *nativeCompletedPlaybackMedia
	hls     *nativeHLSPlaybackRecord
}

type providerRegistryStamp struct {
	count int
	hash  uint64
}

func currentProviderRegistryStamp() providerRegistryStamp {
	providerRegistry.RLock()
	defer providerRegistry.RUnlock()
	const (
		offset64 = 14695981039346656037
		prime64  = 1099511628211
	)
	hash := uint64(offset64)
	for _, id := range providerRegistry.order {
		for i := 0; i < len(id); i++ {
			hash ^= uint64(id[i])
			hash *= prime64
		}
		hash ^= 0xff
		hash *= prime64
		var active uint64
		if _, ok := providerRegistry.descriptors[id]; ok {
			active = 1
		}
		hash ^= active
		hash *= prime64
		hash ^= providerRegistry.revisions[id]
		hash *= prime64
	}
	return providerRegistryStamp{count: len(providerRegistry.descriptors), hash: hash}
}

type nativeDownloads struct {
	mu            sync.Mutex
	root          string
	engine        *nativeEngine
	jobs          map[string]*nativeDownloadRecord
	active        map[string]context.CancelFunc
	converting    map[string]bool
	retryTimer    *time.Timer
	conditionsAt  time.Time
	onWifi        bool
	charging      bool
	moving        bool
	loadErr       error
	workers       sync.WaitGroup
	lastSaved     time.Time
	concurrency   int
	speedLimit    int
	rate          downloadRateLimiter
	bySource      bool
	resolve       func(context.Context, nativeDownloadJob) (ProviderMedia, error)
	hlsPlayback   map[string]*nativeHLSPlaybackRecord
	version       uint64
	cachedValid   bool
	cachedVersion uint64
	cachedSources providerRegistryStamp
	cachedData    []byte
	cachedFP      string
}

func (manager *nativeDownloads) invalidateSnapshotLocked() {
	manager.version++
	manager.cachedValid = false
	manager.cachedData = nil
	manager.cachedFP = ""
}

func nativeDownloadID(drama string, episode int) string {
	hash := sha256.Sum256([]byte(drama + "\x00" + strconv.Itoa(episode)))
	return hex.EncodeToString(hash[:16])
}

func (manager *nativeDownloads) pendingCountLocked() int {
	count := 0
	for _, job := range manager.jobs {
		if job.State != "completed" && job.State != "removing" {
			count++
		}
	}
	return count
}

func newNativeDownloads(engine *nativeEngine) *nativeDownloads {
	manager := &nativeDownloads{root: nativeDownloadLocation(engine.directory, engine.defaultDownloads), engine: engine,
		jobs: map[string]*nativeDownloadRecord{}, active: map[string]context.CancelFunc{}, converting: map[string]bool{}}
	settings := engine.resourceSettings()
	manager.concurrency, manager.bySource = settings.DownloadConcurrency, settings.DownloadBySource
	manager.speedLimit = settings.DownloadSpeedLimit
	manager.rate.set(settings.DownloadSpeedLimit)
	manager.resolve = func(ctx context.Context, job nativeDownloadJob) (ProviderMedia, error) {
		return engine.downloader.resolveProviderMedia(ctx, Task{
			DramaID: job.Drama.ID, DramaTitle: job.Drama.Title, Chapter: job.Chapter, Index: job.Index})
	}
	manager.loadErr = manager.load()
	return manager
}

func (manager *nativeDownloads) load() error {
	if err := os.MkdirAll(manager.root, 0700); err != nil {
		return errors.New("无法创建下载目录，请检查存储空间和权限")
	}
	path := filepath.Join(manager.root, "index.json")
	info, err := os.Stat(path)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil || !info.Mode().IsRegular() || info.Size() > nativeDownloadIndexMaxSize {
		return errors.New("无法读取下载记录，原文件已保留")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return errors.New("下载记录无法解析，原文件已保留")
	}
	records, err := decodeNativeDownloadIndex(data)
	if err != nil {
		return err
	}
	seen := map[string]bool{}
	for _, record := range records {
		if record == nil || record.Index < 1 || record.ID != nativeDownloadID(record.Drama.ID, record.Index) || seen[record.ID] {
			return errors.New("下载记录条目无效，原索引和文件已保留")
		}
		seen[record.ID] = true
		if record.Folder != "" && record.Folder != record.Drama.Source+"/"+record.ID {
			return errors.New("下载目录记录无效，原文件已保留")
		}
		if record.File != "" && record.File != "media.mp4" && record.File != "index.m3u8" {
			return errors.New("下载记录文件信息无效，原索引和文件已保留")
		}
		if record.Output != "" && !nativeDownloadOutputValid(record.nativeDownloadJob, record.Output) {
			return errors.New("下载记录文件信息无效，原索引和文件已保留")
		}
		switch record.State {
		case "removing", "downloading", "queued", "paused", "failed", "completed", "converting":
		default:
			return errors.New("下载记录状态无效，原索引和文件已保留")
		}
	}
	manager.invalidateSnapshotLocked()
	for _, record := range records {
		record.Drama = migrateNativeDrama(record.Drama)
		if record.Origin == nativePlaybackCacheOrigin {
			if err := manager.removeFiles(*record); err != nil {
				return err
			}
			continue
		}
		if !nativeDownloadAvailable(record.nativeDownloadJob) {
			manager.jobs[record.ID] = record
			continue
		}
		switch record.State {
		case "removing":
			if err := manager.removeFiles(*record); err != nil {
				return err
			}
			continue
		case "downloading", "queued":
			record.State = "paused"
			record.Error = "上次下载已暂停，点击继续"
		case "paused", "failed", "completed", "converting":
		default:
			continue
		}
		manager.jobs[record.ID] = record
	}
	return nil
}

func nativeDownloadWrite(path string, data []byte) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".download-write-")
	if err != nil {
		return err
	}
	temporary := file.Name()
	defer os.Remove(temporary)
	if err = file.Chmod(0600); err == nil {
		_, err = file.Write(data)
	}
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(temporary, path)
}

func (manager *nativeDownloads) saveLocked() error {
	if manager.loadErr != nil {
		return manager.loadErr
	}
	manager.invalidateSnapshotLocked()
	data, err := encodeNativeDownloadIndex(manager.jobs)
	if err != nil {
		return err
	}
	if len(data) > nativeDownloadIndexMaxSize {
		return errors.New("下载记录超过保存上限，原索引已保留")
	}
	if err = nativeDownloadWrite(filepath.Join(manager.root, "index.json"), data); err != nil {
		return errors.New("保存下载记录失败，请检查剩余存储空间")
	}
	manager.lastSaved = time.Now()
	return nil
}

func sortNativeDownloadJobs(jobs []nativeDownloadJob) {
	sort.Slice(jobs, func(i, j int) bool {
		if jobs[i].Created == jobs[j].Created {
			return jobs[i].Index < jobs[j].Index
		}
		return jobs[i].Created > jobs[j].Created
	})
}

func (manager *nativeDownloads) snapshotLocked() ([]nativeDownloadJob, error) {
	if manager.loadErr != nil {
		return nil, manager.loadErr
	}
	jobs := make([]nativeDownloadJob, 0, len(manager.jobs))
	for _, record := range manager.jobs {
		if record.Origin != nativePlaybackCacheOrigin && nativeDownloadAvailable(record.nativeDownloadJob) {
			job := record.nativeDownloadJob
			job.CanRestart = record.State == "failed" && record.FailureCount >= nativeDownloadRestartAfter
			jobs = append(jobs, job)
		}
	}
	return jobs, nil
}

func (manager *nativeDownloads) snapshot() ([]nativeDownloadJob, error) {
	manager.mu.Lock()
	jobs, err := manager.snapshotLocked()
	manager.mu.Unlock()
	if err != nil {
		return nil, err
	}
	sortNativeDownloadJobs(jobs)
	return jobs, nil
}

func (manager *nativeDownloads) snapshotSince(since string) (map[string]any, error) {
	manager.mu.Lock()
	if manager.loadErr != nil {
		err := manager.loadErr
		manager.mu.Unlock()
		return nil, err
	}
	sources := currentProviderRegistryStamp()
	if manager.cachedValid && manager.cachedVersion == manager.version && manager.cachedSources == sources {
		fingerprint := manager.cachedFP
		data := manager.cachedData
		manager.mu.Unlock()
		if since == fingerprint {
			return map[string]any{"fingerprint": fingerprint}, nil
		}
		return map[string]any{"jobs": json.RawMessage(data), "fingerprint": fingerprint}, nil
	}
	version := manager.version
	jobs, err := manager.snapshotLocked()
	manager.mu.Unlock()
	if err != nil {
		return nil, err
	}
	sortNativeDownloadJobs(jobs)
	data, err := json.Marshal(jobs)
	if err != nil {
		return nil, err
	}
	hash := sha256.Sum256(data)
	fingerprint := hex.EncodeToString(hash[:8])
	manager.mu.Lock()
	if manager.loadErr == nil && manager.version == version && currentProviderRegistryStamp() == sources {
		manager.cachedValid = true
		manager.cachedVersion = version
		manager.cachedSources = sources
		manager.cachedData = data
		manager.cachedFP = fingerprint
	}
	manager.mu.Unlock()
	if since == fingerprint {
		return map[string]any{"fingerprint": fingerprint}, nil
	}
	return map[string]any{"jobs": json.RawMessage(data), "fingerprint": fingerprint}, nil
}

func (manager *nativeDownloads) enqueueContext(ctx context.Context, input nativeInput) (int, error) {
	if !nativeDramaAvailable(input.Drama) {
		return 0, errNativeBuildSource
	}
	if _, _, valid := SplitProviderDramaID(input.Drama.ID); !valid {
		return 0, errors.New("剧集信息无效")
	}
	if len(input.Entries) == 0 || len(input.Entries) > 500 {
		return 0, errors.New("请选择 1 至 500 集加入下载")
	}
	for _, entry := range input.Entries {
		if !nativeChapterAvailable(input.Drama, entry.Chapter) {
			return 0, errNativeBuildSource
		}
		if entry.Index < 1 || entry.Index > 100000 {
			return 0, errors.New("下载集数无效")
		}
	}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.moving {
		return 0, errors.New("下载目录正在迁移或队列已关闭，请稍后重试")
	}
	if manager.loadErr != nil {
		return 0, manager.loadErr
	}
	added := []string{}
	previous := map[string]nativeDownloadRecord{}
	cache := input.CacheOwner != ""
	var attached *nativeDownloadRecord
	repaired := 0
	pending := manager.pendingCountLocked()
	rollback := func() {
		for id, old := range previous {
			*manager.jobs[id] = old
		}
		for _, id := range added {
			delete(manager.jobs, id)
		}
	}
	for _, entry := range input.Entries {
		if err := ctx.Err(); err != nil {
			rollback()
			return 0, err
		}
		id := nativeDownloadID(input.Drama.ID, entry.Index)
		if existing := manager.jobs[id]; existing != nil {
			if cache {
				if existing.Drama.Source != input.Drama.Source || existing.Chapter.ID != entry.Chapter.ID {
					return 0, nil
				}
				if existing.Origin != nativePlaybackCacheOrigin {
					if input.attachHLS != nil && existing.hasCompletedHLSPlayback(input.cacheIdentity) {
						if err := manager.registerCacheOwnerLocked(existing, input.CacheOwner); err != nil {
							rollback()
							return 0, err
						}
						input.attachHLS()
						return 1, nil
					}
					if input.attachCache == nil || !existing.hasCompletedPlaybackMedia(input.cacheIdentity) {
						return 0, nil
					}
					if err := manager.registerCacheOwnerLocked(existing, input.CacheOwner); err != nil {
						rollback()
						return 0, err
					}
					input.attachCache(true)
					return 1, nil
				}
				if input.cacheIdentity != "" && existing.cacheIdentity != input.cacheIdentity {
					return 0, nil
				}
				previous[id] = *existing
				attached = existing
				if input.completion != nil {
					existing.cacheReady = input.completion
				}
				if existing.State == "paused" || existing.State == "removing" || existing.State == "failed" {
					existing.State, existing.Error = manager.resumeState(*existing), ""
					existing.RetryCount, existing.RetryAt = 0, 0
					existing.cachedMedia = input.cachedMedia
				}
				break
			}
			if existing.Origin == nativePlaybackCacheOrigin {
				previous[id] = *existing
				existing.Origin = input.DownloadOrigin
				existing.AutoWifiOnly, existing.AutoWindow = input.AutoWifiOnly, input.AutoWindow
				existing.cacheOwners, existing.cacheIdentity = nil, ""
				if existing.State == "paused" || existing.State == "removing" || existing.State == "failed" {
					existing.State, existing.Error = manager.resumeState(*existing), ""
					existing.RetryCount, existing.RetryAt = 0, 0
				}
				repaired++
				continue
			}
			upgrade := existing.State == "queued" &&
				downloadPriority(input.DownloadOrigin) > downloadPriority(existing.Origin)
			if input.Force || upgrade {
				if _, changed := previous[id]; !changed {
					previous[id] = *existing
				}
				if upgrade {
					existing.Origin = input.DownloadOrigin
					existing.AutoWifiOnly, existing.AutoWindow = input.AutoWifiOnly, input.AutoWindow
				}
				if input.Force {
					existing.Drama = MergeNativeDrama(existing.Drama, input.Drama)
				}
			}
			if input.Force && (existing.State == "failed" || existing.State == "completed" && !manager.localFilesValid(*existing)) {
				if existing.State == "completed" {
					if pending >= nativeDownloadMaxPending {
						rollback()
						return 0, errors.New("下载队列已满，请先等待完成或清理未完成任务")
					}
					pending++
				}
				repaired++
				existing.Chapter, existing.Quality = entry.Chapter, input.Quality
				existing.State, existing.Error, existing.Archived = "queued", "", false
				existing.RetryCount, existing.RetryAt = 0, 0
			}
			continue
		}
		if pending >= nativeDownloadMaxPending {
			rollback()
			return 0, errors.New("下载队列已满，请先等待完成或清理未完成任务")
		}
		job := &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{
			ID: id, Drama: input.Drama, Chapter: entry.Chapter, Index: entry.Index,
			Quality: input.Quality, State: "queued", Created: time.Now().UnixMilli(), cachedMedia: input.cachedMedia, cacheIdentity: input.cacheIdentity},
			Origin: input.DownloadOrigin, AutoWifiOnly: input.AutoWifiOnly, AutoWindow: input.AutoWindow}
		if input.completion != nil {
			job.cacheReady = input.completion
		}
		if manager.bySource {
			job.Folder = input.Drama.Source + "/" + id
		}
		manager.jobs[id] = job
		if cache {
			attached = job
		}
		added = append(added, id)
		pending++
	}
	if err := manager.saveLocked(); err != nil {
		rollback()
		return 0, err
	}
	if attached != nil {
		if attached.cacheOwners == nil {
			attached.cacheOwners = make(map[string]bool)
		}
		attached.cacheOwners[input.CacheOwner] = true
		if input.completion != nil {
			attached.cacheReady = input.completion
		}
		if input.attachHLS != nil {
			input.attachHLS()
		}
		if input.attachCache != nil {
			input.attachCache(attached.hasCompletedPlaybackMedia(input.cacheIdentity))
		}
		_ = manager.saveLocked()
	}
	manager.scheduleLocked()
	if attached != nil {
		return 1, nil
	}
	return len(added) + repaired, nil
}

func (manager *nativeDownloads) registerCacheOwnerLocked(job *nativeDownloadRecord, owner string) error {
	if job.cacheOwners == nil {
		job.cacheOwners = make(map[string]bool)
	}
	if job.cacheOwners[owner] {
		return nil
	}
	job.cacheOwners[owner] = true
	return manager.saveLocked()
}

func (manager *nativeDownloads) control(id, action string) error {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.loadErr != nil {
		return manager.loadErr
	}
	if manager.moving {
		return errors.New("下载目录正在迁移或队列已关闭，请稍后重试")
	}
	action, id = manager.normalizeControl(id, action)
	previous := map[string]nativeDownloadRecord{}
	cancelIDs := []string{}
	remember := func(job *nativeDownloadRecord) { previous[job.ID] = *job }
	switch action {
	case "pauseAll", "resumeAll", "retryAll", "pauseSource":
		for _, job := range manager.jobs {
			if job.Origin == nativePlaybackCacheOrigin || !nativeDownloadAvailable(job.nativeDownloadJob) || action == "pauseSource" && job.Drama.Source != id {
				continue
			}
			if action != "resumeAll" && action != "retryAll" && (job.State == "queued" || job.State == "downloading") {
				remember(job)
				job.State = "paused"
				cancelIDs = append(cancelIDs, job.ID)
			}
			if (action == "resumeAll" || action == "retryAll") && (job.State == "paused" || job.State == "failed") {
				remember(job)
				job.State, job.Error, job.Archived = manager.resumeState(*job), "", false
				job.RetryCount, job.RetryAt = 0, 0
			}
		}
	case "pause", "resume", "retry", "restart", "remove", "archive", "restore":
		job := manager.jobs[id]
		if job == nil || job.Origin == nativePlaybackCacheOrigin {
			return errors.New("下载任务不存在，请刷新列表")
		}
		if !nativeDownloadAvailable(job.nativeDownloadJob) {
			return errNativeBuildSource
		}
		remember(job)
		switch action {
		case "archive", "restore":
			if job.State != "completed" {
				return errors.New("只能清理已完成的下载任务，未完成的分集请先暂停或取消")
			}
			job.Archived = action == "archive"
		case "pause":
			if job.State == "queued" || job.State == "downloading" {
				job.State = "paused"
				cancelIDs = append(cancelIDs, id)
			}
		case "resume", "retry":
			if job.State == "paused" || job.State == "failed" {
				job.State, job.Error, job.Archived = manager.resumeState(*job), "", false
				job.RetryCount, job.RetryAt = 0, 0
			}
		case "restart":
			if job.State == "completed" || job.State == "removing" {
				return errors.New("已下载或正在取消的分集不能重新开始下载")
			}
			job.RestartPending = true
			job.State, job.Error, job.Archived = "queued", "", false
			job.RetryCount, job.RetryAt = 0, 0
			if manager.active[id] != nil {
				cancelIDs = append(cancelIDs, id)
			}
		case "remove":
			job.State, job.Error = "removing", ""
			cancelIDs = append(cancelIDs, id)
		}
	default:
		return errors.New("不支持的下载操作")
	}
	if err := manager.saveLocked(); err != nil {
		for key, value := range previous {
			*manager.jobs[key] = value
		}
		return err
	}
	for _, key := range cancelIDs {
		if cancel := manager.active[key]; cancel != nil {
			cancel()
		}
	}
	if action == "remove" && manager.active[id] == nil && !manager.converting[id] {
		job := manager.jobs[id]
		if err := manager.removeFiles(*job); err != nil {
			job.Error = "文件正在使用或无法删除，请退出播放后重试"
			_ = manager.saveLocked()
			return errors.New(job.Error)
		}
		delete(manager.jobs, id)
		if err := manager.saveLocked(); err != nil {
			job.Error = "文件已删除，记录尚未清理，请重试"
			manager.jobs[id] = job
			return err
		}
	}
	manager.scheduleLocked()
	return nil
}

func (manager *nativeDownloads) normalizeControl(id, action string) (string, string) {
	if id == "" && strings.HasPrefix(action, "retry") {
		switch action {
		case "retry", "retryAll", "retry failed", "retryFailed":
			if action == "retry failed" || action == "retryFailed" || action == "retryAll" {
				return "retryAll", ""
			}
			return action, ""
		}
		if fields := strings.Fields(action); len(fields) == 2 && strings.HasPrefix(fields[1], "episode=") {
			if episode, err := strconv.Atoi(strings.TrimPrefix(fields[1], "episode=")); err == nil {
				for _, job := range manager.jobs {
					if job.Index == episode {
						return "retry", job.ID
					}
				}
			}
		}
	}
	return action, id
}

func downloadPriority(origin string) int {
	switch origin {
	case nativePlaybackCacheOrigin:
		return 2
	case "watch":
		return 1
	case "follow":
		return -1
	default:
		return 0
	}
}

func higherDownloadPriority(a, b *nativeDownloadRecord) bool {
	if aPriority, bPriority := downloadPriority(a.Origin), downloadPriority(b.Origin); aPriority != bPriority {
		return aPriority > bPriority
	}
	if a.Created != b.Created {
		return a.Created < b.Created
	}
	return a.Index < b.Index
}

func (manager *nativeDownloads) updateAutomaticConditions(onWifi, charging bool) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	manager.onWifi, manager.charging = onWifi, charging
	manager.conditionsAt = time.Now()
	manager.scheduleLocked()
}

func (manager *nativeDownloads) automaticAllowed(job *nativeDownloadRecord, now time.Time) bool {
	if job.Origin == "" {
		return true
	}
	fresh := now.Sub(manager.conditionsAt) <= 90*time.Second
	if job.AutoWifiOnly && !(fresh && manager.onWifi) {
		return false
	}
	night := now.Hour() >= 23 || now.Hour() < 7
	switch job.AutoWindow {
	case "night":
		return night
	case "charging":
		return fresh && manager.charging
	case "nightOrCharging":
		return night || fresh && manager.charging
	}
	return true
}

func (manager *nativeDownloads) scheduleLocked() {
	if manager.retryTimer != nil {
		manager.retryTimer.Stop()
		manager.retryTimer = nil
	}
	if manager.moving {
		return
	}
	now := time.Now()
	var nextWake time.Time
	scheduleWake := func(at time.Time) {
		if nextWake.IsZero() || at.Before(nextWake) {
			nextWake = at
		}
	}
	deferredActive := false
	for id, cancel := range manager.active {
		job := manager.jobs[id]
		if job == nil || job.State != "downloading" ||
			job.Origin == "" || !job.AutoWifiOnly && (job.AutoWindow == "" || job.AutoWindow == "anytime") {
			continue
		}
		if manager.automaticAllowed(job, now) {
			scheduleWake(now.Add(30 * time.Second))
			continue
		}
		job.State = "queued"
		deferredActive = true
		cancel()
	}
	if deferredActive {
		_ = manager.saveLocked()
	}
	defer func() {
		if !nextWake.IsZero() {
			manager.retryTimer = time.AfterFunc(time.Until(nextWake), func() {
				manager.mu.Lock()
				defer manager.mu.Unlock()
				manager.scheduleLocked()
			})
		}
	}()
	for {
		full := len(manager.active) >= max(1, manager.concurrency)
		if len(manager.active) > max(1, manager.concurrency) {
			return
		}
		var next *nativeDownloadRecord
		for _, candidate := range manager.jobs {
			if full && candidate.Origin != nativePlaybackCacheOrigin {
				continue
			}
			if candidate.State != "queued" || manager.active[candidate.ID] != nil || manager.converting[candidate.ID] || !nativeDownloadAvailable(candidate.nativeDownloadJob) {
				continue
			}
			if !manager.automaticAllowed(candidate, now) {
				if candidate.AutoWindow != "" && candidate.AutoWindow != "anytime" {
					scheduleWake(now.Add(30 * time.Second))
				}
				continue
			}
			if candidate.RetryAt > now.UnixMilli() {
				scheduleWake(time.UnixMilli(candidate.RetryAt))
				continue
			}
			if next == nil || higherDownloadPriority(candidate, next) {
				next = candidate
			}
		}
		if next == nil {
			return
		}
		if next.Origin != "" && (next.AutoWifiOnly || next.AutoWindow != "" && next.AutoWindow != "anytime") {
			scheduleWake(now.Add(30 * time.Second))
		}
		if next.RestartPending {
			if err := os.RemoveAll(manager.jobDirectory(next.nativeDownloadJob)); err != nil {
				next.State, next.Error = "failed", "无法清除旧下载文件，请稍后重试"
				_ = manager.saveLocked()
				continue
			}
			next.RestartPending, next.FailureCount = false, 0
			next.File, next.Key, next.CompletedMedia = "", "", nil
			next.HLSPlayback, next.Output = nil, ""
			next.ConversionBytes = 0
			delete(manager.hlsPlayback, next.ID)
			if next.cacheIdentity == "" {
				next.cachedMedia = nil
			}
			next.Bytes, next.Total, next.Progress = 0, 0, 0
		}
		ctx, cancel := context.WithCancel(withProxySource(context.Background(), next.Drama.Source))
		next.State, next.Error, next.RetryAt = "downloading", "", 0
		manager.active[next.ID] = cancel
		if err := manager.saveLocked(); err != nil {
			next.State, next.Error = "failed", err.Error()
			delete(manager.active, next.ID)
			cancel()
			return
		}
		copy := next.nativeDownloadJob
		manager.workers.Add(1)
		go manager.run(ctx, copy)
	}
}

func (manager *nativeDownloads) progress(id string, downloaded, total int64, progress float64) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	job := manager.jobs[id]
	if job == nil || job.State != "downloading" {
		return
	}
	clamped := max(0, min(progress, 1))
	if job.Bytes != downloaded || job.Total != total || job.Progress != clamped {
		job.Bytes, job.Total, job.Progress = downloaded, total, clamped
		manager.invalidateSnapshotLocked()
	}
	if time.Since(manager.lastSaved) >= time.Second {
		_ = manager.saveLocked()
	}
}

func (manager *nativeDownloads) run(ctx context.Context, job nativeDownloadJob) {
	defer manager.workers.Done()
	result, err := manager.transfer(ctx, job)
	interrupted := ctx.Err() != nil
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if cancel := manager.active[job.ID]; cancel != nil {
		cancel()
	}
	delete(manager.active, job.ID)
	record := manager.jobs[job.ID]
	if record == nil {
		return
	}
	switch {
	case record.State == "removing":
		if removeErr := manager.removeFiles(*record); removeErr == nil {
			delete(manager.jobs, job.ID)
		} else {
			record.State, record.Error = "failed", "文件无法删除，请稍后重试"
		}
	case record.RestartPending:
		record.State, record.Error = "queued", ""
	case err == nil:
		record.State, record.Progress = "converting", 1
		record.File, record.Key, record.ActualQuality = result.file, result.key, result.quality
		record.ConversionBytes = 0
		record.CompletedMedia = result.media
		record.HLSPlayback = result.hls
		delete(manager.hlsPlayback, job.ID)
		record.Revision++
		record.Error = ""
		record.RetryCount, record.RetryAt = 0, 0
		if record.cacheReady != nil {
			ready := record.cacheReady
			record.cacheReady = nil
			go ready()
		}
	case record.State == "downloading" && !interrupted &&
		record.RetryCount < 3 && retryableDownloadError(err):
		delay := 5 * time.Second * time.Duration(1<<record.RetryCount)
		record.RetryCount++
		record.RetryAt = time.Now().Add(delay).UnixMilli()
		record.State, record.Error = "queued", ""
		if record.HLSPlayback == nil {
			record.HLSPlayback = manager.hlsPlaybackFromProgress(*record)
		}
	case record.State == "downloading":
		record.State = "failed"
		delete(manager.hlsPlayback, job.ID)
		if interrupted {
			record.Error = "下载已中断，点击重试可继续"
		} else {
			record.Error = PublicError(err).Error()
			record.FailureCount = min(nativeDownloadRestartAfter, record.FailureCount+1)
		}
		if record.HLSPlayback == nil {
			record.HLSPlayback = manager.hlsPlaybackFromProgress(*record)
		}
	}
	if saveErr := manager.saveLocked(); saveErr != nil && manager.jobs[job.ID] != nil {
		record.State, record.Error = "failed", saveErr.Error()
	}
	manager.scheduleLocked()
}

func (manager *nativeDownloads) transfer(ctx context.Context, job nativeDownloadJob) (nativeDownloadResult, error) {
	if job.Link != nil {
		return manager.transferMedia(ctx, job, job.Link.media())
	}
	var failure error
	if job.cachedMedia != nil {
		result, err := manager.transferMedia(ctx, job, *job.cachedMedia)
		if err == nil || job.cacheIdentity != "" || ctx.Err() != nil || retryableDownloadError(err) {
			return result, err
		}
		failure = err
	}
	media, err := manager.resolve(ctx, job)
	if err != nil {
		return nativeDownloadResult{}, err
	}
	choices := nativePlaybackChoices(media, job.Quality).media
	for _, option := range choices[:min(3, len(choices))] {
		if err := ctx.Err(); err != nil {
			return nativeDownloadResult{}, err
		}
		if job.cachedMedia != nil && option.URL == job.cachedMedia.URL && option.Quality == job.cachedMedia.Quality &&
			option.MediaTransform == job.cachedMedia.MediaTransform &&
			option.Playlist == job.cachedMedia.Playlist && option.Referer == job.cachedMedia.Referer && option.Credentials == job.cachedMedia.Credentials &&
			bytes.Equal(option.CENCKey, job.cachedMedia.CENCKey) && bytes.Equal(option.HLSKey, job.cachedMedia.HLSKey) {
			continue
		}
		result, err := manager.transferMedia(ctx, job, option)
		if err == nil || retryableDownloadError(err) {
			return result, err
		}
		if failure == nil || !errors.Is(err, errNativeDownloadMediaChanged) {
			failure = err
		}
	}
	if failure == nil {
		failure = errors.New("该集没有可用的下载地址")
	}
	return nativeDownloadResult{}, failure
}

func (manager *nativeDownloads) danmakuFile(id string) string {
	return filepath.Join(manager.root, "danmaku", id+".json")
}

func (manager *nativeDownloads) recordSnapshot(drama string, index int) (nativeDownloadRecord, string, bool) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	record := manager.jobs[nativeDownloadID(drama, index)]
	if record == nil {
		return nativeDownloadRecord{}, "", false
	}
	return *record, manager.danmakuFile(record.ID), true
}

func (manager *nativeDownloads) localPlan(drama string, index int) (nativePlan, bool, error) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	record := manager.jobs[nativeDownloadID(drama, index)]
	if record == nil || record.Origin == nativePlaybackCacheOrigin {
		return nativePlan{}, false, nil
	}
	if record.Link == nil && !nativeDramaAvailable(LibraryDrama{ID: drama}) {
		return nativePlan{}, false, errNativeBuildSource
	}
	if !nativeDownloadAvailable(record.nativeDownloadJob) {
		return nativePlan{}, false, errNativeBuildSource
	}
	if record.State != "completed" {
		if (record.File != "" || record.Output != "") && record.State != "converting" {
			return nativePlan{}, true, errNativeLocalFile
		}
		return nativePlan{}, false, nil
	}
	path := filepath.Join(manager.jobDirectory(record.nativeDownloadJob), record.File)
	if record.Output != "" {
		path = manager.outputFile(record.Output)
	}
	if !manager.localFilesValid(*record) {
		record.State, record.Error = "failed", "本地文件缺失或大小与下载记录不符，请重新下载"
		record.Archived = false
		_ = manager.saveLocked()
		return nativePlan{}, true, errNativeLocalFile
	}
	return nativePlan{URL: path, Key: record.Key, Local: true, Quality: record.ActualQuality,
		Qualities: []int{}, Headers: map[string]string{}, RouteCount: 1}, true, nil
}

type nativeDownloadError int

func (status nativeDownloadError) Error() string {
	return fmt.Sprintf("媒体服务器返回 HTTP %d，请稍后重试", int(status))
}

func retryableDownloadError(err error) bool {
	var status nativeDownloadError
	if errors.As(err, &status) {
		return status == 408 || status == 429 || status == 500 ||
			status == 502 || status == 503 || status == 504
	}
	var network net.Error
	return errors.As(err, &network) && network.Timeout() ||
		errors.Is(err, io.ErrUnexpectedEOF) || errors.Is(err, io.EOF)
}
