package core

import (
	"context"
	"errors"
	"net/url"
	"slices"
	"strings"
	"time"
)

const modulePlaybackSampleLimit = 3

type modulePlaybackHealth struct {
	CheckedAt time.Time `json:"checkedAt"`
	LatencyMS int64     `json:"latencyMs"`
	Error     string    `json:"error,omitempty"`
}

func (engine *nativeEngine) probeModule(ctx context.Context, source string) (*moduleHealth, error) {
	provider, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	source = provider.Descriptor().ID
	h := &engine.health
	h.mu.Lock()
	h.initLocked(engine.directory)
	if running := h.playbackRunning[source]; running != nil {
		h.mu.Unlock()
		select {
		case <-running:
			h.mu.Lock()
			defer h.mu.Unlock()
			item := h.items[source]
			if item.Playback == nil {
				return nil, errors.New("取流检测未完成")
			}
			result := item.display(time.Now())
			return &result, nil
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	done := make(chan struct{})
	h.playbackRunning[source] = done
	h.mu.Unlock()
	defer func() {
		h.mu.Lock()
		delete(h.playbackRunning, source)
		close(done)
		h.mu.Unlock()
	}()

	started := time.Now()
	probeCtx, cancel := context.WithTimeout(withProxySource(ctx, source), 30*time.Second)
	defer cancel()
	var message string
	if live, ok := providerAs[LiveProvider](provider); ok {
		message = probeLivePlayback(probeCtx, live)
	} else {
		message = probeCatalogPlayback(probeCtx, source, provider)
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if probeCtx.Err() != nil {
		message = "取流检测超时"
	}
	checkedAt := time.Now()

	h.mu.Lock()
	defer h.mu.Unlock()
	item := h.items[source]
	item.Source = source
	item.Playback = &modulePlaybackHealth{
		CheckedAt: checkedAt, LatencyMS: checkedAt.Sub(started).Milliseconds(), Error: message,
	}
	h.items[source] = item
	h.saveLocked(engine.directory)
	result := item.display(checkedAt)
	return &result, nil
}

func probeCatalogPlayback(ctx context.Context, source string, provider Provider) string {
	items, _, catalogErr := provider.CatalogPage(ctx, 1, "")
	if len(items) == 0 && ctx.Err() == nil {
		categories, _ := provider.Categories(ctx, false)
		for _, category := range categories {
			if category.ID != "" {
				items, _, catalogErr = provider.CatalogPage(ctx, 1, category.ID)
				break
			}
		}
	}
	if len(items) == 0 {
		if errors.Is(catalogErr, ErrSourceLogin) {
			return "站源需要登录后才能取流"
		}
		if catalogErr != nil {
			return "未能读取节目列表"
		}
		return "节目列表没有可检测的条目"
	}

	message := "未能获取样本的分集信息"
	sampled := map[string]bool{}
	for _, item := range items {
		if len(sampled) == modulePlaybackSampleLimit || ctx.Err() != nil {
			break
		}
		dramaSource, id, valid := SplitProviderDramaID(item.ID)
		if !valid || dramaSource != source || sampled[id] {
			continue
		}
		sampled[id] = true
		_, chapters, err := provider.Detail(ctx, id)
		if err != nil || len(chapters) == 0 {
			continue
		}
		index := slices.IndexFunc(chapters, func(chapter Chapter) bool { return !chapter.VIP })
		index = max(0, index)
		media, err := provider.ResolveMedia(ctx, Task{
			DramaID: item.ID, DramaTitle: item.DisplayTitle(), Chapter: chapters[index], Index: index + 1,
		})
		if err == nil && len(nativePlaybackChoices(media, 0).media) > 0 {
			return ""
		}
		message = "样本未返回有效的播放链接"
	}
	return message
}

func probeLivePlayback(ctx context.Context, live LiveProvider) string {
	categories, _ := live.LiveCategories(ctx)
	category := firstLiveProbeCategory(categories)
	var rooms []LiveRoom
	if directory, ok := live.(LiveDirectoryProvider); ok {
		page, err := directory.LiveDirectory(ctx, LiveDirectoryRequest{
			Category: category, Page: 1, PageSize: modulePlaybackSampleLimit,
		})
		if err == nil && page != nil {
			rooms = page.Rooms
		}
	}
	if len(rooms) == 0 && ctx.Err() == nil {
		var err error
		rooms, err = live.LiveRooms(ctx, category)
		if err != nil && len(rooms) == 0 {
			return "未能读取直播列表"
		}
	}
	sampled := map[string]bool{}
	for _, room := range rooms {
		if len(sampled) == modulePlaybackSampleLimit || ctx.Err() != nil {
			break
		}
		if room.ID == "" || sampled[room.ID] || (room.LiveStatus != nil && !*room.LiveStatus) {
			continue
		}
		sampled[room.ID] = true
		media, err := live.LiveMedia(ctx, room.ID)
		if err == nil && (validLiveProbeStream(media.LiveStream) || slices.ContainsFunc(media.Variants, validLiveProbeStream)) {
			return ""
		}
	}
	if len(sampled) == 0 {
		return "直播列表没有可检测的房间"
	}
	return "样本未返回有效的直播链接"
}

func firstLiveProbeCategory(categories []LiveCategory) string {
	for _, category := range categories {
		if category.ID != "" {
			return category.ID
		}
		if child := firstLiveProbeCategory(category.Children); child != "" {
			return child
		}
	}
	return ""
}

func validLiveProbeStream(stream LiveStream) bool {
	if IsProviderHTTPMediaURL(stream.URL) {
		return true
	}
	parsed, err := url.Parse(strings.TrimSpace(stream.URL))
	return err == nil && (parsed.Scheme == "rtmp" || parsed.Scheme == "rtmps") && parsed.Hostname() != ""
}
