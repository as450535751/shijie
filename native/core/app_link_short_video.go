package core

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"regexp"
	"strings"
)

const (
	linkKuaishouReferer = "https://v.m.chenzhongtech.com/"
	linkPipixiaReferer  = "https://h5.pipix.com/"
	linkIxiguaReferer   = "https://www.ixigua.com/"
	linkWechatOrigin    = "https://channels.weixin.qq.com"
	linkWechatFeedAPI   = "https://channels.weixin.qq.com/finder-preview/api/feed/get_feed_info"
)

var (
	linkKuaishouPhotoPattern = regexp.MustCompile(`(?i)/(?:short-video|fw/photo|photo)/([0-9A-Za-z]{6,})`)
	linkKuaishouShortPattern = regexp.MustCompile(`(?i)^/([0-9A-Za-z]{6,})/?$`)
	linkPipixiaItemPattern   = regexp.MustCompile(`(?i)/item/(\d{6,})`)
	linkIxiguaGIDPattern     = regexp.MustCompile(`(?i)/(?:video/)?(\d{15,22})`)
	linkWechatShortPattern   = regexp.MustCompile(`(?i)/(?:sph|sf)/([0-9A-Za-z_-]{4,})`)
)

func linkKuaishouPhotoID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	if match := linkKuaishouPhotoPattern.FindStringSubmatch(parsed.Path); len(match) == 2 {
		return match[1]
	}
	if match := linkKuaishouShortPattern.FindStringSubmatch(parsed.Path); len(match) == 2 {
		return match[1]
	}
	return ""
}

func linkKuaishouHandled(address string) bool {
	if linkKuaishouPhotoID(address) != "" {
		return true
	}
	parsed, err := url.Parse(address)
	if err != nil {
		return false
	}
	return strings.HasPrefix(strings.ToLower(parsed.Path), "/f/")
}

func linkKuaishouPhoto(body []byte) (map[string]any, bool) {
	raw, ok := linkJSONAssignment(body, `"photo":`)
	if !ok {
		return nil, false
	}
	var photo map[string]any
	if json.Unmarshal([]byte(raw), &photo) != nil {
		return nil, false
	}
	return photo, true
}

func linkKuaishouVideoURLs(photo map[string]any) []string {
	urls := make([]string, 0, 4)
	seen := map[string]bool{}
	add := func(value string) {
		value = strings.TrimSpace(value)
		if !strings.HasPrefix(value, "http") || seen[value] || linkLooksLikeImageURL(value) {
			return
		}
		seen[value] = true
		urls = append(urls, value)
	}
	for _, key := range []string{"mainMvUrls", "photoUrls"} {
		items, _ := photo[key].([]any)
		for _, raw := range items {
			switch item := raw.(type) {
			case map[string]any:
				add(linkText(item["url"], ""))
			case string:
				add(item)
			}
		}
	}
	for _, key := range []string{"mp4Url", "playUrl", "photoUrl", "videoUrl"} {
		add(linkText(photo[key], ""))
	}
	return urls
}

func resolveKuaishouLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	final := address
	if linkKuaishouPhotoID(final) == "" {
		if resolved, err := linkResolveRedirect(ctx, client, address, linkMobileUserAgent); err == nil {
			final = resolved
		}
	}
	id := linkKuaishouPhotoID(final)
	if id == "" {
		return nil, errors.New("无法识别快手视频链接，请粘贴作品分享链接")
	}
	pageURL := "https://v.m.chenzhongtech.com/fw/photo/" + id
	probe, err := fetchLinkProbeUA(ctx, client, pageURL, linkKuaishouReferer, linkMobileUserAgent, nativeLinkPageLimit)
	if err != nil {
		return nil, err
	}
	photo, ok := linkKuaishouPhoto(probe.Body)
	if !ok {
		return nil, errors.New("快手页面解析失败，链接可能已失效")
	}
	urls := linkKuaishouVideoURLs(photo)
	if len(urls) == 0 {
		if linkKuaishouIsAtlas(photo) {
			return nil, errors.New("该快手作品是图集，暂不支持下载图片")
		}
		return nil, errors.New("快手作品没有可用的播放地址，可能需要登录或作品已下架")
	}
	title := linkText(photo["caption"], "")
	if title == "" {
		title = linkText(photo["userName"], "快手视频")
	}
	candidate := linkDirectCandidate(ctx, client, urls[0], linkKuaishouReferer, title, "mp4", pageURL)
	return []nativeLinkCandidate{candidate}, nil
}

func linkKuaishouIsAtlas(photo map[string]any) bool {
	if params, ok := photo["ext_params"].(map[string]any); ok {
		if _, atlas := params["atlas"]; atlas {
			return true
		}
	}
	if kind := strings.ToUpper(linkText(photo["photoType"], "")); kind == "ATLAS" || kind == "PHOTO" {
		return true
	}
	items, _ := photo["photoUrls"].([]any)
	return len(items) > 0
}

func linkPipixiaItemID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	if match := linkPipixiaItemPattern.FindStringSubmatch(parsed.Path); len(match) == 2 {
		return match[1]
	}
	if value := strings.TrimSpace(parsed.Query().Get("item_id")); linkDigitsPattern.MatchString(value) {
		return value
	}
	return ""
}

func linkPipixiaHandled(address string) bool {
	if linkPipixiaItemID(address) != "" {
		return true
	}
	parsed, err := url.Parse(address)
	if err != nil {
		return false
	}
	return strings.HasPrefix(strings.ToLower(parsed.Path), "/s/")
}

func resolvePipixiaLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	final := address
	if linkPipixiaItemID(final) == "" {
		if resolved, err := linkResolveRedirect(ctx, client, address, linkMobileUserAgent); err == nil {
			final = resolved
		}
	}
	id := linkPipixiaItemID(final)
	if id == "" {
		return nil, errors.New("无法识别皮皮虾视频链接，请粘贴作品分享链接")
	}
	api := "https://is.snssdk.com/bds/item/detail/?app_name=super&aid=1319&item_id=" + url.QueryEscape(id)
	payload, err := linkFetchJSON(ctx, client, api, linkPipixiaReferer, linkMobileUserAgent)
	if err != nil {
		return nil, errors.New("皮皮虾公开接口已停止返回数据，暂无法解析该链接")
	}
	outer, _ := payload["data"].(map[string]any)
	data, _ := outer["data"].(map[string]any)
	video, _ := data["video"].(map[string]any)
	fallback, _ := video["video_fallback"].(map[string]any)
	rows, _ := fallback["url_list"].([]any)
	title := ""
	if share, ok := data["share"].(map[string]any); ok {
		title = linkText(share["title"], "")
	}
	if title == "" {
		title = "皮皮虾视频"
	}
	candidates := make([]nativeLinkCandidate, 0, 1)
	for _, raw := range rows {
		row, _ := raw.(map[string]any)
		mediaURL := linkText(row["url"], "")
		if !strings.HasPrefix(mediaURL, "http") || linkLooksLikeImageURL(mediaURL) {
			continue
		}
		candidates = append(candidates, linkDirectCandidate(ctx, client, mediaURL, linkPipixiaReferer, title, "mp4", final))
		break
	}
	if len(candidates) == 0 {
		return nil, errors.New("皮皮虾公开接口没有返回播放地址，暂无法解析该链接")
	}
	return candidates, nil
}

func linkIxiguaGID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	if match := linkIxiguaGIDPattern.FindStringSubmatch(parsed.Path); len(match) == 2 {
		return match[1]
	}
	if value := strings.TrimSpace(parsed.Query().Get("group_id")); linkDigitsPattern.MatchString(value) {
		return value
	}
	if value := strings.TrimSpace(parsed.Query().Get("gid")); linkDigitsPattern.MatchString(value) {
		return value
	}
	return ""
}

func linkDecodeMediaURL(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if strings.HasPrefix(trimmed, "http://") || strings.HasPrefix(trimmed, "https://") {
		return trimmed
	}
	for _, encoding := range []*base64.Encoding{
		base64.StdEncoding,
		base64.RawStdEncoding,
		base64.URLEncoding,
		base64.RawURLEncoding,
	} {
		decoded, err := encoding.DecodeString(trimmed)
		if err != nil {
			continue
		}
		text := strings.TrimSpace(string(decoded))
		if strings.HasPrefix(text, "http://") || strings.HasPrefix(text, "https://") {
			return text
		}
	}
	return ""
}

func linkCollectIxigua(node any, title *string, urls *[]string, seen map[string]bool) {
	switch value := node.(type) {
	case map[string]any:
		if *title == "" {
			if text := linkText(value["title"], ""); text != "" {
				*title = text
			}
		}
		for _, key := range []string{"main_url", "backup_url", "mainUrl"} {
			mediaURL := linkDecodeMediaURL(linkText(value[key], ""))
			if mediaURL == "" || seen[mediaURL] || linkLooksLikeImageURL(mediaURL) {
				continue
			}
			seen[mediaURL] = true
			*urls = append(*urls, mediaURL)
		}
		for _, child := range value {
			linkCollectIxigua(child, title, urls, seen)
		}
	case []any:
		for _, child := range value {
			linkCollectIxigua(child, title, urls, seen)
		}
	}
}

func resolveIxiguaLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	gid := linkIxiguaGID(address)
	if gid == "" {
		return nil, errors.New("无法识别西瓜视频链接，请粘贴视频播放页链接")
	}
	pageURL := "https://www.ixigua.com/" + gid
	probe, err := fetchLinkProbeUA(ctx, client, pageURL, linkIxiguaReferer, nativeLinkUserAgent, nativeLinkPageLimit)
	if err != nil {
		return nil, err
	}
	raw, ok := linkJSONAssignment(probe.Body, "window._SSR_HYDRATED_DATA")
	if !ok {
		return nil, errors.New("西瓜视频网页需要签名鉴权，暂无法解析该链接")
	}
	var payload any
	if json.Unmarshal([]byte(raw), &payload) != nil {
		return nil, errors.New("西瓜视频页面数据无法解析")
	}
	title := ""
	urls := make([]string, 0, 4)
	linkCollectIxigua(payload, &title, &urls, map[string]bool{})
	if title == "" {
		title = "西瓜视频"
	}
	candidates := make([]nativeLinkCandidate, 0, 1)
	for _, mediaURL := range urls {
		candidates = append(candidates, linkDirectCandidate(ctx, client, mediaURL, linkIxiguaReferer, title, "mp4", pageURL))
		break
	}
	if len(candidates) == 0 {
		return nil, errors.New("西瓜视频页面没有可用的播放地址，暂无法解析该链接")
	}
	return candidates, nil
}

func linkWechatShortID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	if match := linkWechatShortPattern.FindStringSubmatch(parsed.Path); len(match) == 2 {
		return match[1]
	}
	for _, key := range []string{"id", "shortUri", "eid"} {
		if value := strings.TrimSpace(parsed.Query().Get(key)); value != "" {
			return value
		}
	}
	return ""
}

func linkWechatVideoURLs(info map[string]any) []string {
	urls := make([]string, 0, 2)
	seen := map[string]bool{}
	add := func(value string) {
		value = strings.TrimSpace(value)
		if !strings.HasPrefix(value, "http") || seen[value] || linkLooksLikeImageURL(value) {
			return
		}
		seen[value] = true
		urls = append(urls, value)
	}
	add(linkText(info["videoUrl"], ""))
	for _, key := range []string{"h264VideoInfo", "h265VideoInfo"} {
		if node, ok := info[key].(map[string]any); ok {
			add(linkText(node["videoUrl"], ""))
		}
	}
	return urls
}

func resolveWechatChannelLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	id := linkWechatShortID(address)
	if id == "" {
		return nil, errors.New("无法识别视频号链接，请粘贴 weixin.qq.com/sph 分享链接")
	}
	pageURL := linkWechatOrigin + "/finder-preview/pages/sph?id=" + url.QueryEscape(id)
	body, err := json.Marshal(map[string]any{
		"baseReq":  map[string]any{"generalToken": ""},
		"shortUri": id,
	})
	if err != nil {
		return nil, errors.New("视频号接口请求失败，暂无法解析该链接")
	}
	payload, err := linkPostJSON(ctx, client, linkWechatFeedAPI, pageURL, linkWechatOrigin, nativeLinkUserAgent, body)
	if err != nil {
		return nil, errors.New("视频号接口请求失败，暂无法解析该链接")
	}
	data, _ := payload["data"].(map[string]any)
	info, _ := data["feedInfo"].(map[string]any)
	urls := linkWechatVideoURLs(info)
	if len(urls) == 0 {
		return nil, errors.New("视频号预览接口不返回视频地址，需要在微信内播放，暂不支持解析下载")
	}
	title := linkText(info["description"], "视频号视频")
	candidate := linkDirectCandidate(ctx, client, urls[0], pageURL, title, "mp4", pageURL)
	return []nativeLinkCandidate{candidate}, nil
}

func resolveLinkPlatform(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, bool, error) {
	host := linkHostOf(address)
	switch {
	case host == "kuaishou.com" || strings.HasSuffix(host, ".kuaishou.com") ||
		host == "chenzhongtech.com" || strings.HasSuffix(host, ".chenzhongtech.com") ||
		host == "gifshow.com" || strings.HasSuffix(host, ".gifshow.com"):
		if !linkKuaishouHandled(address) {
			return nil, false, nil
		}
		candidates, err := resolveKuaishouLink(ctx, client, address)
		return candidates, true, err
	case host == "pipix.com" || strings.HasSuffix(host, ".pipix.com"):
		if !linkPipixiaHandled(address) {
			return nil, false, nil
		}
		candidates, err := resolvePipixiaLink(ctx, client, address)
		return candidates, true, err
	case host == "ixigua.com" || strings.HasSuffix(host, ".ixigua.com"):
		if linkIxiguaGID(address) == "" {
			return nil, false, nil
		}
		candidates, err := resolveIxiguaLink(ctx, client, address)
		return candidates, true, err
	case host == "weixin.qq.com" || host == "channels.weixin.qq.com":
		if linkWechatShortID(address) == "" {
			return nil, false, nil
		}
		candidates, err := resolveWechatChannelLink(ctx, client, address)
		return candidates, true, err
	}
	return nil, false, nil
}
