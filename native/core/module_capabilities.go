package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/url"
	"strings"
)

type jsRecommendationPage struct {
	Items   []Drama         `json:"items"`
	Cursor  json.RawMessage `json:"cursor"`
	HasMore bool            `json:"hasMore"`
}

type jsDanmakuIDs struct {
	Series string `json:"series"`
	Video  string `json:"video"`
}

type jsMediaAuthorization struct {
	Header string `json:"header"`
	Value  string `json:"value"`
}

type jsSeason struct {
	Number int   `json:"number"`
	Drama  Drama `json:"drama"`
}

func moduleRaw(raw json.RawMessage) json.RawMessage {
	if len(raw) == 0 {
		return nil
	}
	return raw
}

func (p *jsProvider) quickCall(function string, result any, arguments ...any) error {
	ctx, cancel := context.WithTimeout(context.Background(), moduleQuickTimeout)
	defer cancel()
	return p.call(ctx, function, result, arguments...)
}

func (p *jsProvider) Suggestions(ctx context.Context, query string) ([]string, error) {
	var names []string
	return names, p.call(ctx, "suggestions", &names, query)
}

func (p *jsProvider) ValidRecommendation(genre string, cursor json.RawMessage) error {
	var ignored any
	return p.quickCall("validRecommendation", &ignored, genre, moduleRaw(cursor))
}

func (p *jsProvider) Recommendations(ctx context.Context, genre string, cursor json.RawMessage, seen []string) (RecommendationPage, error) {
	var page jsRecommendationPage
	if err := p.call(ctx, "recommendations", &page, genre, moduleRaw(cursor), seen); err != nil {
		return RecommendationPage{}, err
	}
	return RecommendationPage{Dramas: page.Items, Cursor: page.Cursor, HasMore: page.HasMore}, nil
}

func (p *jsProvider) DanmakuIDs(task Task) (string, string, bool) {
	var ids *jsDanmakuIDs
	if p.quickCall("danmakuIds", &ids, task) != nil || ids == nil || ids.Series == "" || ids.Video == "" {
		return "", "", false
	}
	return ids.Series, ids.Video, true
}

func (p *jsProvider) Danmaku(ctx context.Context, series, video string, startMS, durationMS int64) (DanmakuPage, error) {
	var page DanmakuPage
	return page, p.call(ctx, "danmaku", &page, series, video, startMS, durationMS)
}

func (p *jsProvider) Comments(ctx context.Context, drama LibraryDrama, cursor string) (CommentPage, error) {
	var page CommentPage
	return page, p.call(ctx, "comments", &page, drama, cursor)
}

func (p *jsProvider) LiveCategories(ctx context.Context) ([]LiveCategory, error) {
	var items []LiveCategory
	return items, p.call(ctx, "liveCategories", &items)
}

func (p *jsProvider) LiveRooms(ctx context.Context, category string) ([]LiveRoom, error) {
	var items []LiveRoom
	return items, p.call(ctx, "liveRooms", &items, category)
}

func (p *jsProvider) LiveMedia(ctx context.Context, room string) (LiveMedia, error) {
	var media LiveMedia
	// 模块侧的 liveMedia 接收频道对象，至少带 id 字段。
	roomObject := map[string]string{"id": room}
	return media, p.call(ctx, "liveMedia", &media, roomObject)
}

func (p *jsProvider) LiveDirectory(ctx context.Context, request LiveDirectoryRequest) (*LiveDirectoryPage, error) {
	function, key := "liveRoomsPage", request.Category
	switch {
	case request.Anchors:
		function, key = "liveSearchAnchors", request.Query
	case request.Query != "":
		function, key = "liveSearchRooms", request.Query
	case request.Recommended:
		function = "liveRecommendRooms"
	}
	var page *LiveDirectoryPage
	args := []any{key, request.Page, request.PageSize, request.Cursor}
	if request.Recommended {
		args = args[1:]
	}
	err := p.call(ctx, "?"+function, &page, args...)
	return page, err
}

func liveRoomArgument(room string) map[string]string {
	return map[string]string{"id": room}
}

func (p *jsProvider) LiveStatus(ctx context.Context, room string) (*bool, error) {
	var status *bool
	err := p.call(ctx, "?liveStatus", &status, liveRoomArgument(room))
	return status, err
}

func (p *jsProvider) LiveQualities(ctx context.Context, room string) ([]LiveQuality, error) {
	var qualities []LiveQuality
	err := p.call(ctx, "?liveQualities", &qualities, liveRoomArgument(room))
	return qualities, err
}

func (p *jsProvider) LiveMediaByQuality(ctx context.Context, room, quality string) (*LiveMedia, error) {
	var media *LiveMedia
	err := p.call(ctx, "?liveMediaByQuality", &media, liveRoomArgument(room), quality)
	return media, err
}

func (p *jsProvider) LiveMediaForRecovery(ctx context.Context, room, quality string) (*LiveMedia, error) {
	var media *LiveMedia
	err := p.call(ctx, "?liveMediaForRecovery", &media, liveRoomArgument(room), quality)
	return media, err
}

func (p *jsProvider) LiveSuperChats(ctx context.Context, room string) ([]LiveSuperChat, error) {
	var items []LiveSuperChat
	err := p.call(ctx, "?liveSuperChats", &items, liveRoomArgument(room))
	return items, err
}

func (p *jsProvider) LiveRoomDetailForRecording(ctx context.Context, room, quality string) (*LiveMedia, error) {
	var media *LiveMedia
	err := p.call(ctx, "?liveRoomDetailForRecording", &media, liveRoomArgument(room), quality)
	return media, err
}

func (p *jsProvider) Devices(ctx context.Context, register bool) (bool, error) {
	var ready bool
	return ready, p.call(ctx, "devices", &ready, register)
}

func (p *jsProvider) RankingPage(ctx context.Context, board RankingBoard, page int) (RankingPage, error) {
	var result RankingPage
	return result, p.call(ctx, "rankingPage", &result, board.ID, page)
}

func (p *jsProvider) Seasons(ctx context.Context, sourceID string) ([]Season, error) {
	var found []jsSeason
	if err := p.call(ctx, "seasons", &found, sourceID); err != nil || len(found) == 0 {
		return nil, err
	}
	seasons := make([]Season, 0, len(found))
	for _, season := range found {
		seasons = append(seasons, Season{Number: season.Number, Drama: season.Drama})
	}
	return seasons, nil
}

func (p *jsProvider) CoverAddress(ctx context.Context, drama LibraryDrama, sourceID string) (string, error) {
	var address string
	return address, p.call(ctx, "coverAddress", &address, drama, sourceID)
}

func (p *jsProvider) imageTransform(ctx context.Context, kind, address string) (*nativeImageTransform, error) {
	ctx, cancel := context.WithTimeout(ctx, moduleQuickTimeout)
	defer cancel()
	var transform *nativeImageTransform
	if err := p.call(ctx, "imageTransform", &transform, kind, address); err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, errInvalidImageTransform
	}
	return transform, nil
}

func (p *jsProvider) imageTransformRevision() [32]byte {
	return p.module.revision
}

func (p *jsProvider) allowsImageAddress(address *url.URL) bool {
	if !ValidNativeCoverURL(address) {
		return false
	}
	if p.module.allowsHost(address.Hostname()) {
		return true
	}
	if _, ok := p.grantedOrigin(address); ok {
		return true
	}
	return false
}

func (p *jsProvider) NeedsExtraMetadata(drama LibraryDrama) bool {
	var needed bool
	return p.quickCall("needsExtraMetadata", &needed, drama) == nil && needed
}

func (p *jsProvider) ExtraMetadata(ctx context.Context, drama LibraryDrama, sourceID string) (LibraryDrama, error) {
	var patch *Drama
	if err := p.call(ctx, "extraMetadata", &patch, drama, sourceID); err != nil {
		return drama, err
	}
	if patch != nil && patch.ID == drama.ID {
		drama = MergeNativeDrama(drama, NativeNormalize(*patch))
	}
	return drama, ctx.Err()
}

func (p *jsProvider) CatalogState() json.RawMessage {
	var state json.RawMessage
	if p.quickCall("catalogState", &state) != nil || string(state) == "null" {
		return nil
	}
	return state
}

func (p *jsProvider) RestoreCatalogState(raw json.RawMessage) {
	var ignored any
	_ = p.quickCall("restoreCatalogState", &ignored, moduleRaw(raw))
}

func (p *jsProvider) AuthorizesMedia(address *url.URL) bool {
	if allowed, _ := p.module.allowsURL(address); !allowed {
		return false
	}
	for _, path := range p.module.manifest.MediaAuthPaths {
		if strings.HasPrefix(address.Path, path) {
			return true
		}
	}
	return false
}

func (p *jsProvider) MediaAuthorization(ctx context.Context, address *url.URL, referer string) (string, string, error) {
	var result jsMediaAuthorization
	if err := p.call(ctx, "mediaAuthorization", &result, address.String(), referer); err != nil {
		return "", "", err
	}
	if strings.TrimSpace(result.Header) == "" || strings.ContainsAny(result.Header+result.Value, "\r\n") {
		return "", "", errors.New("模块返回的播放凭证无效")
	}
	return result.Header, result.Value, nil
}

func (p *jsProvider) RejectMediaAuthorization(address *url.URL, value string) {
	var ignored any
	_ = p.quickCall("rejectMediaAuthorization", &ignored, address.String(), value)
}
