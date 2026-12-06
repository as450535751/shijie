package core

import (
	"context"
	"errors"
)

const nativePlaybackCacheOrigin = "playback-cache"

func (engine *nativeEngine) nativePlaybackCache(ctx context.Context, input nativeInput) (any, error) {
	if input.Command == "status" {
		return engine.nativePlaybackCacheStatus(input.PlaybackSession)
	}
	result := map[string]string{}
	if !validNativeRead(nativeInput{Session: input.CacheOwner, Sequence: 1}) || input.Index < 1 || input.Index > 100000 {
		return nil, errors.New("播放缓存标记无效")
	}
	id := nativeDownloadID(input.Drama.ID, input.Index)
	if input.Command == "start" {
		choice, stream, session, _ := engine.nativeSharedPlaybackSession(input.PlaybackSession)
		if choice.source == input.Drama.Source && choice.dramaID == input.Drama.ID && choice.episodeIndex == input.Index && choice.index >= 0 && choice.index < len(choice.media) {
			media := choice.media[choice.index]
			input.cachedMedia = &media
			if session != nil && nativeSharedMP4Exclusion(media) == "" {
				engine.nativeAttachSharedMP4(stream, session, id, media)
			}
		}
		input.Entries = []nativeDownloadEpisode{{Chapter: input.Chapter, Index: input.Index}}
		input.DownloadOrigin, input.AutoWifiOnly, input.AutoWindow = nativePlaybackCacheOrigin, false, ""
		added, err := engine.downloads.enqueueContext(ctx, input)
		if (err != nil || added == 0) && session != nil && input.cachedMedia != nil {
			session.detachSharedMP4()
		}
		if added > 0 {
			result["id"] = id
		}
		return result, err
	}
	state, err := engine.downloads.settlePlaybackCache(id, input.CacheOwner, input.Command)
	if state != "" {
		result["state"] = state
	}
	return result, err
}

func (manager *nativeDownloads) settlePlaybackCache(id, owner, command string) (string, error) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	job := manager.jobs[id]
	if job == nil || job.Origin != nativePlaybackCacheOrigin {
		return "", nil
	}
	if _, owned := job.cacheOwners[owner]; !owned {
		return "", nil
	}
	if manager.loadErr != nil {
		return "", manager.loadErr
	}
	if manager.moving && command == "keep" {
		return "", errors.New("下载目录正在迁移，请稍后重试")
	}
	previous := *job
	cancel := false
	switch command {
	case "keep":
		job.Origin = ""
		if job.State == "paused" || job.State == "failed" {
			job.State, job.Error = manager.resumeState(*job), ""
			job.RetryCount, job.RetryAt = 0, 0
		}
	case "hold", "discard":
		if command == "discard" && len(job.cacheOwners) == 1 {
			job.State, job.Error = "removing", ""
			cancel = true
		} else {
			active := false
			for other, using := range job.cacheOwners {
				if other != owner && using {
					active = true
					break
				}
			}
			if !active && (job.State == "queued" || job.State == "downloading") {
				job.State = "paused"
				cancel = true
			}
		}
	default:
		return "", errors.New("不支持的播放缓存操作")
	}
	if job.Origin != previous.Origin || job.State != previous.State {
		if err := manager.saveLocked(); err != nil {
			*job = previous
			return "", err
		}
	}
	if manager.engine != nil && job.cachedMedia != nil {
		key := nativeSharedKey(id, *job.cachedMedia)
		if command == "hold" && job.State == "paused" {
			manager.engine.holdSharedMP4(key)
		} else if command == "discard" && job.State == "removing" {
			manager.engine.endSharedMP4Hold(key)
		}
	}
	switch command {
	case "keep":
		job.cacheOwners = nil
	case "discard":
		delete(job.cacheOwners, owner)
	case "hold":
		job.cacheOwners[owner] = false
	}
	if cancel && manager.active[id] != nil {
		manager.active[id]()
	}
	if job.State == "removing" && manager.active[id] == nil {
		if err := manager.removeFiles(*job); err != nil {
			return "", err
		}
		delete(manager.jobs, id)
	}
	manager.scheduleLocked()
	if job.State == "converting" || job.State == "completed" {
		return "complete", nil
	}
	return "incomplete", nil
}
