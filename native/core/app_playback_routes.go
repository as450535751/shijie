package core

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"sort"
	"time"
)

type nativePlaybackChoice struct {
	source          string
	dramaID         string
	episodeIndex    int
	chapter         Chapter
	danmakuID       string
	danmakuFile     string
	danmakuCached   *nativeOfflineDanmaku
	danmakuModTime  int64
	danmakuFileSize int64
	danmakuSource   string
	danmakuSeries   string
	danmakuVideo    string
	media           []ProviderMedia
	index           int
	qualities       []int
	streamSession   string
	created         time.Time
	pinned          bool
}

var (
	errNativePlaybackCapacity = errors.New("播放会话已满，请稍后重试")
	errNativePlaybackExpired  = errors.New("播放线路已失效，请重新解析播放")
)

func nativePlaybackChoices(media ProviderMedia, quality int) nativePlaybackChoice {
	choice := nativePlaybackChoice{qualities: []int{}}
	type routeIdentity struct {
		url, referer, cencKey, hlsKey string
		transform                     MediaTransform
		credentials                   MediaCredentials
		hasCredentials                bool
	}
	seen := map[routeIdentity]bool{}
	qualities := map[int]bool{}
	for _, option := range append([]ProviderMedia{media}, media.Variants...) {
		if !IsProviderHTTPMediaURL(option.URL) {
			continue
		}
		identity := routeIdentity{
			url: option.URL, referer: option.Referer, cencKey: string(option.CENCKey),
			hlsKey: string(option.HLSKey), transform: option.MediaTransform,
		}
		if option.Credentials != nil {
			identity.hasCredentials = true
			identity.credentials = *option.Credentials
		}
		if seen[identity] {
			continue
		}
		seen[identity] = true
		option.Variants = nil
		choice.media = append(choice.media, option)
		if option.Quality > 0 {
			qualities[option.Quality] = true
		}
	}
	sort.SliceStable(choice.media, func(i, j int) bool { return choice.media[i].Quality > choice.media[j].Quality })
	for value := range qualities {
		choice.qualities = append(choice.qualities, value)
	}
	sort.Sort(sort.Reverse(sort.IntSlice(choice.qualities)))
	if quality > 0 && qualities[quality] {
		filtered := make([]ProviderMedia, 0, len(choice.media))
		for _, option := range choice.media {
			if option.Quality == quality {
				filtered = append(filtered, option)
			}
		}
		choice.media = filtered
	}
	return choice
}

func (engine *nativeEngine) streamServer() (*nativeStreamServer, error) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if engine.stream == nil {
		stream, err := newNativeStreamServer(engine.downloader)
		if err != nil {
			return nil, err
		}
		stream.videoDisk = engine.videoDisk
		engine.stream = stream
	}
	return engine.stream, nil
}

func (engine *nativeEngine) nativeOpenPlayback(ctx context.Context, choice nativePlaybackChoice) (nativePlan, error) {
	if err := ctx.Err(); err != nil {
		return nativePlan{}, err
	}
	if choice.index < 0 || choice.index >= len(choice.media) {
		return nativePlan{}, errors.New("该集没有其他可用的播放线路")
	}
	now := time.Now()
	for choice.index < len(choice.media) {
		credentials := choice.media[choice.index].Credentials
		if credentials == nil || credentials.Expires.IsZero() || now.Before(credentials.Expires) {
			break
		}
		choice.index++
	}
	if choice.index == len(choice.media) {
		return nativePlan{}, errors.New("播放凭证已过期，请重新解析播放")
	}
	media := choice.media[choice.index]
	if !IsProviderHTTPMediaURL(media.URL) {
		return nativePlan{}, errors.New("站源未返回有效的播放地址")
	}
	tokenBytes := make([]byte, 24)
	if _, err := rand.Read(tokenBytes); err != nil {
		return nativePlan{}, errors.New("无法初始化播放会话")
	}
	plan := nativePlan{
		DanmakuID: choice.danmakuVideo,
		URL:       media.URL, Headers: map[string]string{"User-Agent": UserAgent, "Referer": media.Referer},
		Key: hex.EncodeToString(media.CENCKey), Quality: media.Quality, Qualities: choice.qualities,
		RouteIndex: choice.index, RouteCount: len(choice.media), Session: hex.EncodeToString(tokenBytes),
	}
	if media.Credentials != nil && !media.Credentials.Expires.IsZero() {
		plan.ExpiresAt = media.Credentials.Expires.UnixMilli()
	}
	stream, err := engine.streamServer()
	if err != nil {
		return nativePlan{}, err
	}
	if err := stream.ensureLoopback(ctx); err != nil {
		return nativePlan{}, err
	}
	choice.pinned = !nativeIsPreload(ctx)
	plan.URL, choice.streamSession = stream.nativeOpenMedia(choice.source, media, choice.pinned)
	if choice.streamSession == "" {
		return nativePlan{}, errNativePlaybackCapacity
	}
	if len(media.CENCKey) > 0 {
		plan.DecryptedURL = plan.URL + "?decrypt=1"
	}
	choice.created = time.Now()
	if !engine.registerPlayback(plan.Session, choice) {
		stream.nativeRelease(choice.streamSession)
		return nativePlan{}, errNativePlaybackCapacity
	}
	if err := ctx.Err(); err != nil {
		engine.nativeReleasePlayback(plan.Session)
		return nativePlan{}, err
	}
	return plan, nil
}

func (engine *nativeEngine) registerPlayback(session string, choice nativePlaybackChoice) bool {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	stream := engine.stream
	if stream != nil {
		stream.mu.Lock()
		defer stream.mu.Unlock()
	}
	if choice.streamSession != "" && (stream == nil || stream.sessions[choice.streamSession] == nil) {
		return false
	}
	if engine.playbacks == nil {
		engine.playbacks = map[string]nativePlaybackChoice{}
	}
	oldest := ""
	for token, old := range engine.playbacks {
		pinned, touched := old.pinned, old.created
		if old.streamSession != "" {
			if stream == nil || stream.sessions[old.streamSession] == nil {
				delete(engine.playbacks, token)
				continue
			}
			active := stream.sessions[old.streamSession]
			pinned, touched = active.pinned, active.lastUsed
		}
		if pinned {
			continue
		}
		if time.Since(touched) > 10*time.Minute {
			engine.evictPlaybackLocked(token, "idle_expired")
			continue
		}
		if oldest == "" || old.created.Before(engine.playbacks[oldest].created) {
			oldest = token
		}
	}
	capacity := nativeStreamCapacity
	if !choice.pinned {
		capacity--
	}
	if len(engine.playbacks) >= capacity {
		if oldest == "" || len(engine.playbacks) > capacity {
			return false
		}
		engine.evictPlaybackLocked(oldest, "capacity_eviction")
	}
	engine.playbacks[session] = choice
	return true
}

func (engine *nativeEngine) evictPlaybackLocked(session, reason string) {
	if token := engine.playbacks[session].streamSession; token != "" && engine.stream != nil {
		if active := engine.stream.sessions[token]; active != nil {
			engine.stream.nativeCancel(active, reason)
			delete(engine.stream.sessions, token)
		}
	}
	delete(engine.playbacks, session)
}

func (engine *nativeEngine) nativePinPlayback(session string) error {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	choice, exists := engine.playbacks[session]
	if !exists {
		return errNativePlaybackExpired
	}
	if choice.streamSession != "" {
		stream := engine.stream
		stream.mu.Lock()
		defer stream.mu.Unlock()
		active := stream.sessions[choice.streamSession]
		if active == nil {
			return errNativePlaybackExpired
		}
		if active.credentials != nil && !active.credentials.Expires.IsZero() && !time.Now().Before(active.credentials.Expires) {
			return errNativePlaybackExpired
		}
		active.pinned = true
	}
	choice.pinned = true
	engine.playbacks[session] = choice
	return nil
}

func (engine *nativeEngine) attachLocalDecryptedStream(ctx context.Context, plan nativePlan) nativePlan {
	if !plan.Local || plan.Key == "" || plan.URL == "" {
		return plan
	}
	key, err := hex.DecodeString(plan.Key)
	if err != nil || len(key) == 0 {
		return plan
	}
	stream, err := engine.streamServer()
	if err != nil {
		return plan
	}
	if err := stream.ensureLoopback(ctx); err != nil {
		return plan
	}
	pinned := !nativeIsPreload(ctx)
	decryptedURL, streamSession := stream.nativeOpenLocalCENC(plan.URL, key, pinned)
	if streamSession == "" || !engine.registerPlayback(streamSession, nativePlaybackChoice{
		streamSession: streamSession,
		created:       time.Now(),
		pinned:        pinned,
	}) {
		if streamSession != "" {
			stream.nativeRelease(streamSession)
		}
		return plan
	}
	plan.DecryptedURL = decryptedURL
	plan.Session = streamSession
	return plan
}

func (engine *nativeEngine) attachLocalPlayback(ctx context.Context, plan nativePlan, dramaID string, index int) nativePlan {
	plan = engine.attachLocalDecryptedStream(ctx, plan)
	if !plan.Local || engine.downloads == nil {
		return plan
	}
	record, file, ok := engine.downloads.recordSnapshot(dramaID, index)
	if !ok {
		return plan
	}
	cached, modTime, fileSize, hasOffline := readOfflineDanmakuWithMeta(file)
	var danmakuSource, danmakuSeries, danmakuVideo string
	if engine.downloader != nil {
		if p, found := engine.downloader.provider(record.Drama.Source); found {
			if dm, supported := providerAs[DanmakuProvider](p); supported {
				task := Task{
					DramaID:    record.Drama.ID,
					DramaTitle: record.Drama.Title,
					Chapter:    record.Chapter,
					Index:      record.Index,
				}
				if series, video, valid := dm.DanmakuIDs(task); valid {
					danmakuSource, danmakuSeries, danmakuVideo = p.Descriptor().ID, series, video
				}
			}
		}
	}
	danmakuID := danmakuVideo
	if danmakuID == "" && hasOffline {
		danmakuID = cached.EpisodeID
	}
	if danmakuID == "" {
		return plan
	}
	localFile := ""
	var danmakuCached *nativeOfflineDanmaku
	if hasOffline {
		localFile = file
		copyCached := cached
		danmakuCached = &copyCached
	}
	if plan.Session != "" {
		engine.mu.Lock()
		if choice, exists := engine.playbacks[plan.Session]; exists {
			choice.source = record.Drama.Source
			choice.danmakuID = danmakuID
			choice.danmakuFile = localFile
			choice.danmakuCached = danmakuCached
			choice.danmakuModTime = modTime
			choice.danmakuFileSize = fileSize
			choice.danmakuSource = danmakuSource
			choice.danmakuSeries = danmakuSeries
			choice.danmakuVideo = danmakuVideo
			engine.playbacks[plan.Session] = choice
		}
		engine.mu.Unlock()
	} else {
		tokenBytes := make([]byte, 24)
		if _, err := rand.Read(tokenBytes); err != nil {
			return plan
		}
		plan.Session = hex.EncodeToString(tokenBytes)
		if !engine.registerPlayback(plan.Session, nativePlaybackChoice{
			source:          record.Drama.Source,
			danmakuID:       danmakuID,
			danmakuFile:     localFile,
			danmakuCached:   danmakuCached,
			danmakuModTime:  modTime,
			danmakuFileSize: fileSize,
			danmakuSource:   danmakuSource,
			danmakuSeries:   danmakuSeries,
			danmakuVideo:    danmakuVideo,
			created:         time.Now(),
			pinned:          true,
		}) {
			return plan
		}
	}
	plan.DanmakuID = danmakuID
	plan.DanmakuLocal = hasOffline
	return plan
}

func (engine *nativeEngine) nativeNextPlayback(ctx context.Context, session string) (nativePlan, error) {
	engine.mu.Lock()
	choice, exists := engine.playbacks[session]
	engine.mu.Unlock()
	if !exists {
		return nativePlan{}, errNativePlaybackExpired
	}
	choice.index++
	return engine.nativeOpenPlayback(ctx, choice)
}

func (engine *nativeEngine) nativeReleasePlayback(session string) {
	engine.mu.Lock()
	choice, exists := engine.playbacks[session]
	delete(engine.playbacks, session)
	stream := engine.stream
	engine.mu.Unlock()
	if exists && stream != nil && choice.streamSession != "" {
		stream.nativeRelease(choice.streamSession)
	}
}
