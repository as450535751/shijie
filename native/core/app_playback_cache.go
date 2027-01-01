package core

import (
	"context"
	"errors"
	"net/url"
	"path"
	"strings"
)

const nativePlaybackCacheOrigin = "playback-cache"

func nativePlaybackMediaHLS(media ProviderMedia) bool {
	if media.MediaTransform != (MediaTransform{}) || media.Playlist != "" {
		return true
	}
	parsed, err := url.Parse(media.URL)
	return err == nil && strings.EqualFold(path.Ext(parsed.Path), ".m3u8")
}

func (engine *nativeEngine) nativePlaybackCache(ctx context.Context, input nativeInput) (any, error) {
	if input.Command == "status" {
		return engine.nativePlaybackCacheStatus(input.PlaybackSession)
	}
	result := map[string]string{}
	if !validNativeRead(nativeInput{Session: input.CacheOwner, Sequence: 1}) || input.Index < 1 || input.Index > 100000 {
		return nil, errors.New("播放缓存标记无效")
	}
	engine.playbackCacheMu.Lock()
	defer engine.playbackCacheMu.Unlock()
	id := nativeDownloadID(input.Drama.ID, input.Index)
	if input.Command == "start" {
		choice, stream, session, found := engine.nativeSharedPlaybackSession(input.PlaybackSession)
		if !found || session == nil || session.ctx.Err() != nil || choice.source != input.Drama.Source ||
			choice.dramaID != input.Drama.ID || choice.episodeIndex != input.Index || choice.chapter.ID != input.Chapter.ID ||
			choice.index < 0 || choice.index >= len(choice.media) {
			return result, errNativePlaybackExpired
		}
		media := choice.media[choice.index]
		if input.Quality != media.Quality {
			return result, errNativePlaybackExpired
		}
		input.cachedMedia = &media
		input.cacheIdentity = nativePlaybackMediaIdentity(media)
		hlsIdentity := nativeHLSProof(media).identity()
		if nativePlaybackMediaHLS(media) {
			input.cacheIdentity = hlsIdentity
		}
		binding := nativePlaybackCacheBinding{downloads: engine.downloads, id: id, owner: input.CacheOwner, identity: input.cacheIdentity, identityURL: media.URL}
		input.attachCache = func(complete bool) {
			if nativeSharedMP4Exclusion(media) == "" {
				session.mu.Lock()
				if session.ctx.Err() == nil {
					session.playbackCache = binding
				}
				session.mu.Unlock()
				if !complete {
					engine.nativeAttachSharedMP4(stream, session, id, media)
				}
			}
		}
		input.attachHLS = func() {
			session.mu.Lock()
			if session.ctx.Err() == nil && nativePlaybackMediaHLS(media) {
				session.hlsPlayback = nativePlaybackCacheBinding{downloads: engine.downloads, id: id, owner: input.CacheOwner, identity: hlsIdentity, identityURL: media.URL}
			}
			session.mu.Unlock()
		}
		input.completion = input.attachHLS
		input.Entries = []nativeDownloadEpisode{{Chapter: choice.chapter, Index: input.Index}}
		input.DownloadOrigin, input.AutoWifiOnly, input.AutoWindow = nativePlaybackCacheOrigin, false, ""
		added, err := engine.downloads.enqueueContext(ctx, input)
		if added > 0 {
			engine.detachPlaybackCache(id, input.CacheOwner, session)
			result["id"] = id
		}
		return result, err
	}
	state, err := engine.downloads.settlePlaybackCache(id, input.CacheOwner, input.Command)
	if err == nil || input.Command == "discard" || input.Command == "hold" {
		engine.detachPlaybackCache(id, input.CacheOwner, nil)
	}
	if state != "" {
		result["state"] = state
	}
	return result, err
}

func (engine *nativeEngine) detachPlaybackCache(id, owner string, except *nativeStreamSession) {
	engine.mu.Lock()
	stream := engine.stream
	engine.mu.Unlock()
	if stream == nil {
		return
	}
	stream.mu.Lock()
	defer stream.mu.Unlock()
	for _, session := range stream.sessions {
		if session == except {
			continue
		}
		session.mu.Lock()
		binding := session.playbackCache
		hlsBinding := session.hlsPlayback
		if binding.id != id || binding.owner != owner {
			binding = nativePlaybackCacheBinding{}
		}
		if hlsBinding.id != id || hlsBinding.owner != owner {
			hlsBinding = nativePlaybackCacheBinding{}
		}
		if binding.id == "" && hlsBinding.id == "" {
			session.mu.Unlock()
			continue
		}
		session.playbackCache, session.hlsPlayback = binding, hlsBinding
		session.mu.Unlock()
		session.detachSharedMP4()
	}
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
		job.Origin, job.cacheIdentity = "", ""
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
