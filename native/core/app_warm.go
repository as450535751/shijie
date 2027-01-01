package core

import (
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"math"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"
)

type nativePreloadKey struct{}

const nativePreloadLimit = 4 << 20

type nativeWarmResult struct {
	PrefetchedBytes   int64   `json:"prefetchedBytes"`
	PrefetchedSeconds float64 `json:"prefetchedSeconds"`
}

func nativeIsPreload(ctx context.Context) bool {
	enabled, _ := ctx.Value(nativePreloadKey{}).(bool)
	return enabled
}

func (engine *nativeEngine) nativePreload(ctx context.Context, input nativeInput) (nativePlan, error) {
	if !input.Foreground || !input.ResolveOnly {
		ctx = context.WithValue(ctx, BackgroundCatalogKey{}, true)
		if input.ResolveOnly && input.Background {
			ctx = context.WithValue(ctx, lowPriorityRequestKey{}, true)
		}
	}
	ctx = context.WithValue(ctx, nativePreloadKey{}, true)
	plan, err := engine.nativeResolve(ctx, input)
	if err != nil {
		return plan, err
	}
	if !plan.Local && !input.ResolveOnly {
		warming, cancel := context.WithTimeout(ctx, 6*time.Second)
		warmed, _ := engine.warmPlayback(warming, plan.Session, 8, input.Quality, 8, 2)
		cancel()
		plan.PrefetchedBytes = warmed.PrefetchedBytes
		plan.PrefetchedSeconds = warmed.PrefetchedSeconds
	}
	if err := ctx.Err(); err != nil {
		engine.nativeReleasePlayback(plan.Session)
		return nativePlan{}, err
	}
	return plan, nil
}

func (engine *nativeEngine) nativeWarmPlayback(ctx context.Context, playback string, target float64) (nativeWarmResult, error) {
	if math.IsNaN(target) || math.IsInf(target, 0) || target < 0 {
		return nativeWarmResult{}, fmt.Errorf("预缓存目标时长无效")
	}
	warming, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	result, err := engine.warmPlayback(warming, playback, min(target, 1800), 0, 64, 0)
	if err == context.DeadlineExceeded && ctx.Err() == nil {
		return result, nil
	}
	return result, err
}

func (engine *nativeEngine) warmPlayback(ctx context.Context, playback string, target float64, legacyQuality, requestLimit, legacySegments int) (nativeWarmResult, error) {
	engine.mu.Lock()
	choice, exists := engine.playbacks[playback]
	stream := engine.stream
	engine.mu.Unlock()
	if !exists {
		return nativeWarmResult{}, errNativePlaybackExpired
	}
	if choice.streamSession == "" {
		return nativeWarmResult{}, ctx.Err()
	}
	if stream == nil {
		return nativeWarmResult{}, errNativePlaybackExpired
	}
	stream.mu.Lock()
	session := stream.sessions[choice.streamSession]
	if stream.prefetchSlot == nil {
		stream.prefetchSlot = make(chan struct{}, 1)
	}
	slot := stream.prefetchSlot
	stream.mu.Unlock()
	if session == nil || (session.credentials != nil && !session.credentials.Expires.IsZero() && !time.Now().Before(session.credentials.Expires)) {
		return nativeWarmResult{}, errNativePlaybackExpired
	}
	ctx, cancel := context.WithCancel(providerMediaContext(withProxySource(ctx, session.source), session.credentials))
	defer cancel()
	stop := context.AfterFunc(session.ctx, cancel)
	defer stop()
	if target == 0 || len(session.cencKey) > 0 && legacySegments == 0 {
		return session.nativeWarmProgress(), ctx.Err()
	}
	select {
	case slot <- struct{}{}:
		defer func() { <-slot }()
	case <-ctx.Done():
		return session.nativeWarmProgress(), ctx.Err()
	}
	if err := ctx.Err(); err != nil {
		return session.nativeWarmProgress(), err
	}
	previous := session.nativeWarmProgress()
	if previous.PrefetchedSeconds >= target {
		return previous, nil
	}
	session.mu.Lock()
	hls := session.hlsPlayback
	session.mu.Unlock()
	warm := nativeWarmRun{
		stream: stream, session: session, token: choice.streamSession, ctx: ctx,
		remainingBytes: nativePreloadLimit - previous.PrefetchedBytes, remainingRequests: requestLimit,
		legacyQuality: legacyQuality, legacySegments: legacySegments, hls: hls,
	}
	seconds := warm.coverage(session.entry, target, 0)
	session.mu.Lock()
	session.prefetchedSeconds = max(session.prefetchedSeconds, seconds)
	session.mu.Unlock()
	return session.nativeWarmProgress(), ctx.Err()
}

func (session *nativeStreamSession) nativeWarmProgress() nativeWarmResult {
	session.mu.Lock()
	defer session.mu.Unlock()
	return nativeWarmResult{session.prefetchedBytes, session.prefetchedSeconds}
}

type nativeWarmRun struct {
	stream            *nativeStreamServer
	session           *nativeStreamSession
	token             string
	ctx               context.Context
	remainingBytes    int64
	remainingRequests int
	legacyQuality     int
	legacySegments    int
	hls               nativePlaybackCacheBinding
}

func (warm *nativeWarmRun) asset(local string) nativeStreamAsset {
	id, ok := strings.CutPrefix(local, warm.session.origin+"/"+warm.token+"/")
	if !ok || warm.ctx.Err() != nil {
		return nativeStreamAsset{}
	}
	session := warm.session
	session.mu.Lock()
	asset, exists := session.assets[id]
	shared := session.sharedMP4
	session.mu.Unlock()
	if shared != nil && asset.kind == "media" || !exists || len(asset.data) > 0 || warm.remainingBytes <= 0 || warm.remainingRequests <= 0 || asset.localFile != "" {
		return asset
	}
	if warm.hls.downloads != nil && (asset.kind == "segment" || asset.kind == "map" || asset.kind == "key" || asset.kind == "child_playlist") {
		if info, found := warm.hls.hlsAssetInfo(asset.address, asset.cacheKind()); found {
			local := nativeStreamAsset{kind: asset.kind, address: asset.address, contentType: asset.contentType, total: info.Size, localOnly: true}
			if asset.kind == "child_playlist" {
				if content, size, ok := warm.hls.hlsAssetContent(asset.address, asset.kind); ok {
					local.data, local.total = content, size
				}
			}
			session.mu.Lock()
			session.prefetchedBytes += local.total
			session.mu.Unlock()
			return local
		}
	}
	warm.remainingRequests--
	request, err := http.NewRequestWithContext(warm.ctx, http.MethodGet, asset.address, nil)
	if err != nil {
		return asset
	}
	request.Header.Set("Referer", session.referer)
	request.Header.Set("Accept-Encoding", "identity")
	isPlaylist := strings.Contains(asset.contentType, "mpegurl")
	if asset.kind == "media" && !isPlaylist {
		request.Header.Set("Range", fmt.Sprintf("bytes=0-%d", warm.remainingBytes-1))
	}
	response, err := warm.stream.nativeVideoRequest(request, &session.videoCache, asset)
	if err != nil {
		return asset
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		return asset
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && !strings.EqualFold(encoding, "identity") {
		return asset
	}
	budget := warm.remainingBytes
	if asset.transform == "" && response.ContentLength > budget {
		return asset
	}
	var body []byte
	if asset.transform != "" {
		body, err = readTransformedHLS(warm.ctx, response, asset.transform, isPlaylist, budget)
	} else {
		body, err = io.ReadAll(io.LimitReader(response.Body, budget+1))
	}
	warm.remainingBytes -= int64(len(body))
	if err != nil || len(body) == 0 || int64(len(body)) > budget {
		return asset
	}
	if reason := catalogResponseBlockReason(response, body); reason != "" {
		return asset
	}
	fetched := asset
	fetched.data = body
	fetched.total = int64(len(body))
	if asset.transform == "" && response.StatusCode == http.StatusPartialContent {
		start, end, total, ok := nativeContentRange(response.Header.Get("Content-Range"))
		if !ok || start != 0 || end+1 != int64(len(body)) {
			return asset
		}
		fetched.total = total
	}
	if asset.transform == "" {
		fetched.etag, fetched.modified = response.Header.Get("ETag"), response.Header.Get("Last-Modified")
		if value := response.Header.Get("Content-Type"); value != "" {
			fetched.contentType = value
		}
	} else if isPlaylist {
		fetched.contentType = "application/vnd.apple.mpegurl"
	} else {
		fetched.contentType = "video/mp2t"
	}
	if response.Request != nil && response.Request.URL != nil {
		fetched.address = response.Request.URL.String()
	}
	if isPlaylist || strings.HasPrefix(nativeHLSText(body), "#EXTM3U") {
		lines := strings.Split(nativeHLSText(body), "\n")
		if !nativeWarmAssetComplete(fetched) || !strings.HasPrefix(nativeHLSText(body), "#EXTM3U") ||
			!slices.ContainsFunc(lines, nativeHLSVariant) && !nativeHLSEnded(lines) {
			return asset
		}
		fetched.contentType = "application/vnd.apple.mpegurl"
	} else if !nativeWarmAssetComplete(fetched) && (asset.kind != "media" || nativePrefixValidator(fetched) == "") {
		return asset
	} else if session.videoCache.scope != "" && (asset.kind == "media" || asset.cacheableVideoSegment()) {
		key := session.videoCache.assetKey(asset)
		if _, enabled, _ := warm.stream.videoDisk.start(key); enabled {
			fetched.warmVideo, _ = nativeVideoResponse(response, asset.cacheableVideoSegment())
			if fetched.warmVideo.id != "" {
				fetched.address = asset.address
			}
		}
	}
	if fetched.kind == "key" && len(fetched.data) != 16 {
		return asset
	}
	fetched.prefetched = true
	session.mu.Lock()
	if current := session.assets[id]; len(current.data) > 0 {
		fetched = current
	} else {
		session.assets[id] = fetched
		session.prefetchedBytes += int64(len(fetched.data))
	}
	session.mu.Unlock()
	return fetched
}

func (stream *nativeStreamServer) warmVideoCurrent(ctx context.Context, session *nativeStreamSession, asset nativeStreamAsset) bool {
	if nativeVideoCredentialsExpired(ctx) {
		return false
	}
	key := session.videoCache.assetKey(asset)
	version := session.videoCache.current(key)
	if asset.warmVideo.etag == "" {
		return version.id != "" && version.etag == "" && time.Now().Before(version.validUntil) &&
			time.Now().Before(asset.warmVideo.validUntil)
	}
	if version.id == "" || time.Now().After(version.validUntil) {
		version = stream.validateVideoVersion(ctx, &session.videoCache, key, asset.address, session.referer)
	}
	return version.id == asset.warmVideo.id
}

func (stream *nativeStreamServer) recordWarmMediaHit(request *http.Request, session *nativeStreamSession, asset nativeStreamAsset, mode string) {
	if request.Method != http.MethodGet || !asset.prefetched || (asset.kind != "media" && asset.kind != "segment") {
		return
	}
	session.warmMediaHit.Do(func() {
		stream.downloader.recordDiagnostic(diagnosticEvent{
			Event: "stream.warm_media_hit", Level: "info",
			Message: fmt.Sprintf("session=%s asset=%s mode=%s", session.diagnosticID, asset.kind, mode),
		})
	})
}

func nativeWarmAssetComplete(asset nativeStreamAsset) bool {
	return asset.localOnly && asset.total > 0 || len(asset.data) > 0 && asset.total <= int64(len(asset.data))
}

func nativeHLSText(body []byte) string {
	return strings.TrimSpace(strings.TrimPrefix(string(body), "\ufeff"))
}

func nativeHLSVariant(line string) bool {
	return strings.HasPrefix(strings.TrimSpace(line), "#EXT-X-STREAM-INF:")
}

func nativeHLSEnded(lines []string) bool {
	return slices.ContainsFunc(lines, func(line string) bool { return strings.TrimSpace(line) == "#EXT-X-ENDLIST" })
}

func (warm *nativeWarmRun) coverage(local string, target float64, depth int) float64 {
	asset := warm.asset(local)
	if !nativeWarmAssetComplete(asset) {
		return 0
	}
	if !strings.Contains(asset.contentType, "mpegurl") {
		if depth == 0 && len(warm.session.cencKey) == 0 {
			return nativeMP4Seconds(asset.data)
		}
		return 0
	}
	body := nativeHLSText(asset.data)
	if !strings.HasPrefix(body, "#EXTM3U") {
		return 0
	}
	lines := strings.Split(body, "\n")
	if slices.ContainsFunc(lines, nativeHLSVariant) {
		if depth != 0 {
			return 0
		}
		if warm.legacySegments > 0 {
			selected, _, _ := nativeHLSSelect(lines, warm.legacyQuality)
			_ = warm.masterCoverage(strings.Join(selected, "\n"), asset.address, target, depth)
			return 0
		}
		return warm.masterCoverage(body, asset.address, target, depth)
	}
	if !nativeHLSEnded(lines) || strings.Contains(body, "#EXT-X-BYTERANGE:") || strings.Contains(body, "BYTERANGE=") {
		return 0
	}
	rewritten, err := warm.stream.nativeRewrite(warm.token, warm.session, body, asset.address)
	if err != nil {
		return 0
	}
	return warm.segmentCoverage(rewritten, target)
}

func (warm *nativeWarmRun) masterCoverage(body, address string, target float64, depth int) float64 {
	rewritten, err := warm.stream.nativeRewrite(warm.token, warm.session, body, address)
	if err != nil {
		return 0
	}
	var video, audio, audioGroup string
	var audioRenditions []map[string]string
	for _, raw := range strings.Split(rewritten, "\n") {
		line := strings.TrimSpace(raw)
		switch {
		case nativeHLSVariant(line):
			if video != "" {
				return 0
			}
			audioGroup = nativeHLSAttributes(line)["AUDIO"]
		case strings.HasPrefix(line, "#EXT-X-MEDIA:"):
			attributes := nativeHLSAttributes(line)
			if attributes["TYPE"] == "AUDIO" {
				audioRenditions = append(audioRenditions, attributes)
			}
		case strings.HasPrefix(line, "#EXT-X-SESSION-KEY:"):
			return 0
		case line != "" && !strings.HasPrefix(line, "#"):
			if video != "" {
				return 0
			}
			video = line
		}
	}
	if video == "" {
		return 0
	}
	if audioGroup != "" && warm.legacySegments == 0 {
		matches := 0
		for _, attributes := range audioRenditions {
			if attributes["GROUP-ID"] == audioGroup {
				matches++
				audio = attributes["URI"]
			}
		}
		if matches != 1 {
			return 0
		}
	}
	if audio == "" {
		return warm.coverage(video, target, depth+1)
	}
	audioSeconds := warm.coverage(audio, min(target, 1), depth+1)
	if audioSeconds == 0 {
		return 0
	}
	videoSeconds := warm.coverage(video, target, depth+1)
	if audioSeconds < min(videoSeconds, target) {
		audioSeconds = warm.coverage(audio, min(videoSeconds, target), depth+1)
	}
	return min(videoSeconds, audioSeconds)
}

func (warm *nativeWarmRun) segmentCoverage(body string, target float64) float64 {
	var seconds, duration float64
	segments := 0
	for _, raw := range strings.Split(body, "\n") {
		line := strings.TrimSpace(raw)
		switch {
		case strings.HasPrefix(line, "#EXTINF:"):
			value, _, _ := strings.Cut(strings.TrimPrefix(line, "#EXTINF:"), ",")
			duration, _ = strconv.ParseFloat(value, 64)
		case strings.HasPrefix(line, "#EXT-X-KEY:"), strings.HasPrefix(line, "#EXT-X-MAP:"):
			attributes := nativeHLSAttributes(line)
			if strings.HasPrefix(line, "#EXT-X-KEY:") {
				if attributes["METHOD"] == "NONE" {
					continue
				}
				if attributes["METHOD"] != "AES-128" || attributes["KEYFORMAT"] != "" && attributes["KEYFORMAT"] != "identity" {
					return seconds
				}
			}
			uri := attributes["URI"]
			if !nativeWarmAssetComplete(warm.asset(uri)) {
				return seconds
			}
		case line == "#EXT-X-GAP", strings.HasPrefix(line, "#EXT-X-SKIP:"):
			return seconds
		case line == "" || strings.HasPrefix(line, "#"):
			continue
		default:
			if duration <= 0 || math.IsNaN(duration) || math.IsInf(duration, 0) || math.IsInf(seconds+duration, 0) || !nativeWarmAssetComplete(warm.asset(line)) {
				return seconds
			}
			seconds += duration
			duration = 0
			segments++
			if seconds >= target || warm.legacySegments > 0 && segments >= warm.legacySegments {
				return seconds
			}
		}
	}
	return seconds
}

func nativeMP4Seconds(data []byte) float64 {
	if _, ok := mp4Child(data, 0, len(data), "mdat"); !ok {
		return 0
	}
	moov, ok := mp4Child(data, 0, len(data), "moov")
	if !ok {
		return 0
	}
	if _, ok := mp4Child(data, moov.body, moov.end, "trak"); !ok {
		return 0
	}
	mvhd, ok := mp4Child(data, moov.body, moov.end, "mvhd")
	if !ok || mvhd.end-mvhd.body < 20 {
		return 0
	}
	header := data[mvhd.body:mvhd.end]
	var timescale, duration uint64
	switch {
	case header[0] == 0:
		timescale = uint64(binary.BigEndian.Uint32(header[12:16]))
		duration = uint64(binary.BigEndian.Uint32(header[16:20]))
		if duration == math.MaxUint32 {
			return 0
		}
	case header[0] == 1 && len(header) >= 32:
		timescale = uint64(binary.BigEndian.Uint32(header[20:24]))
		duration = binary.BigEndian.Uint64(header[24:32])
		if duration == math.MaxUint64 {
			return 0
		}
	}
	if timescale == 0 {
		return 0
	}
	return float64(duration) / float64(timescale)
}
