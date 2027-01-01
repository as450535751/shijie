package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
)

const (
	linkBilibiliReferer = "https://www.bilibili.com/"
	linkDouyinReferer   = "https://www.douyin.com/"
	linkXHSReferer      = "https://www.xiaohongshu.com/"
	linkMobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.6 Mobile/15E148 Safari/604.1"
)

var (
	linkBilibiliBVPattern = regexp.MustCompile(`(?i)\bBV[0-9A-Za-z]{10}\b`)
	linkBilibiliAVPattern = regexp.MustCompile(`(?i)/video/av(\d+)`)
	linkBilibiliEPPattern = regexp.MustCompile(`(?i)/bangumi/play/ep(\d+)`)
	linkDouyinIDPattern   = regexp.MustCompile(`/(?:video|note)/(\d{6,})`)
)

func linkHostOf(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	return strings.ToLower(parsed.Hostname())
}

func linkText(value any, fallback string) string {
	if text, ok := value.(string); ok {
		if trimmed := strings.TrimSpace(text); trimmed != "" {
			return trimmed
		}
	}
	return fallback
}

func linkInt(value any) int64 {
	switch number := value.(type) {
	case float64:
		return int64(number)
	case int:
		return int64(number)
	case int64:
		return number
	case json.Number:
		parsed, _ := number.Int64()
		return parsed
	case string:
		parsed, _ := strconv.ParseInt(strings.TrimSpace(number), 10, 64)
		return parsed
	}
	return 0
}

func resolveLinkSite(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, bool, error) {
	if candidates, handled, err := resolveForeignLinkSite(ctx, client, address); handled {
		return candidates, true, err
	}
	host := linkHostOf(address)
	switch {
	case linkIsCNVideoHost(host):
		candidates, err := resolveCNVideoLink(ctx, client, address)
		return candidates, true, err
	case host == "b23.tv" || host == "bilibili.com" || strings.HasSuffix(host, ".bilibili.com"):
		candidates, err := resolveBilibiliLink(ctx, client, address)
		return candidates, true, err
	case host == "v.douyin.com" || host == "douyin.com" || strings.HasSuffix(host, ".douyin.com") ||
		host == "iesdouyin.com" || strings.HasSuffix(host, ".iesdouyin.com"):
		candidates, err := resolveDouyinLink(ctx, client, address)
		return candidates, true, err
	case host == "xhslink.com" || host == "xhslink.cn" || host == "xiaohongshu.com" ||
		strings.HasSuffix(host, ".xiaohongshu.com") || host == "rednote.com" || strings.HasSuffix(host, ".rednote.com"):
		candidates, err := resolveXHSLink(ctx, client, address)
		return candidates, true, err
	case host == "music.163.com" || host == "163cn.tv":
		candidates, err := resolveNeteaseMusic(ctx, client, address)
		return candidates, true, err
	case (host == "qq.com" || strings.HasSuffix(host, ".qq.com")) && linkParseQQMid(address) != "":
		candidates, err := resolveQQMusic(ctx, client, address)
		return candidates, true, err
	case host == "kuwo.cn" || strings.HasSuffix(host, ".kuwo.cn"):
		candidates, err := resolveKuwoMusic(ctx, client, address)
		return candidates, true, err
	case host == "kugou.com" || strings.HasSuffix(host, ".kugou.com"):
		candidates, err := resolveKugouMusic(ctx, client, address)
		return candidates, true, err
	case host == "acfun.cn" || strings.HasSuffix(host, ".acfun.cn"):
		candidates, err := resolveAcfunLink(ctx, client, address)
		return candidates, true, err
	case host == "v.qq.com" || host == "m.v.qq.com" || host == "film.qq.com":
		candidates, err := resolveTencentLink(ctx, client, address)
		return candidates, true, err
	case host == "weibo.com" || strings.HasSuffix(host, ".weibo.com") ||
		host == "weibo.cn" || strings.HasSuffix(host, ".weibo.cn"):
		if linkParseWeiboID(address) == "" {
			return nil, false, nil
		}
		candidates, err := resolveWeiboLink(ctx, client, address)
		return candidates, true, err
	}
	return resolvePublicVideoLinkSite(ctx, client, address)
}

func linkResolveRedirect(ctx context.Context, client *http.Client, address, userAgent string) (string, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return "", errors.New("链接地址无效")
	}
	request.Header.Set("User-Agent", userAgent)
	request.Header.Set("Accept", "*/*")
	response, err := client.Do(request)
	if err != nil {
		return "", fmt.Errorf("链接无法访问：%w", PublicError(err))
	}
	defer response.Body.Close()
	if response.Request != nil && response.Request.URL != nil {
		return response.Request.URL.String(), nil
	}
	return address, nil
}

func linkFetchJSON(ctx context.Context, client *http.Client, address, referer, userAgent string) (map[string]any, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, errors.New("解析接口地址无效")
	}
	request.Header.Set("User-Agent", userAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept", "application/json, text/plain, */*")
	request.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
	response, err := client.Do(request)
	if err != nil {
		return nil, fmt.Errorf("解析链接失败：%w", PublicError(err))
	}
	defer response.Body.Close()
	if response.StatusCode >= 400 {
		return nil, fmt.Errorf("解析链接失败：HTTP %d", response.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(response.Body, 4<<20))
	if err != nil {
		return nil, errors.New("解析链接失败：读取响应出错")
	}
	var payload map[string]any
	if json.Unmarshal(body, &payload) != nil {
		return nil, errors.New("解析链接失败：返回内容无法解析")
	}
	return payload, nil
}

func linkJSONAssignment(body []byte, marker string) (string, bool) {
	text := string(body)
	index := strings.Index(text, marker)
	if index < 0 {
		return "", false
	}
	rest := text[index+len(marker):]
	start := strings.IndexAny(rest, "{[)")
	if start < 0 {
		return "", false
	}
	opening := rest[start]
	closing := byte('}')
	if opening == '[' {
		closing = ']'
	}
	depth := 0
	inString := false
	escaped := false
	for i := start; i < len(rest); i++ {
		ch := rest[i]
		if inString {
			if escaped {
				escaped = false
				continue
			}
			if ch == '\\' {
				escaped = true
				continue
			}
			if ch == '"' {
				inString = false
			}
			continue
		}
		switch ch {
		case '"':
			inString = true
		case opening:
			depth++
		case closing:
			depth--
			if depth == 0 {
				return rest[start : i+1], true
			}
		}
	}
	return "", false
}

func linkDirectCandidate(ctx context.Context, client *http.Client, mediaURL, referer, title, ext, pageURL string) nativeLinkCandidate {
	title = strings.TrimSpace(title)
	if title == "" {
		title = "链接视频"
	}
	candidate := nativeLinkCandidate{
		URL: mediaURL, Kind: "file", Title: title, Ext: ext,
		Referer: referer, UserAgent: nativeLinkUserAgent, Page: pageURL,
		FileName: sanitizeLinkFileName(title, ext),
	}
	if probe, err := fetchLinkProbe(ctx, client, mediaURL, referer, nativeLinkProbeBytes); err == nil {
		switch linkBodyKind(probe) {
		case "file", "hls":
			candidate.URL = probe.FinalURL
			candidate.Kind = linkBodyKind(probe)
			candidate.Size = probe.Total
			if candidate.Kind == "hls" {
				candidate.Ext = "m3u8"
				candidate.FileName = sanitizeLinkFileName(title, "m3u8")
				candidate.Live = linkPlaylistIsLive(ctx, client, candidate)
			}
		}
	}
	return candidate
}

func resolveBilibiliLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	final := address
	if linkHostOf(address) == "b23.tv" {
		if resolved, err := linkResolveRedirect(ctx, client, address, nativeLinkUserAgent); err == nil {
			final = resolved
		}
	}
	if match := linkBilibiliEPPattern.FindStringSubmatch(final); len(match) == 2 {
		if ep, err := strconv.ParseInt(match[1], 10, 64); err == nil {
			return resolveBilibiliBangumi(ctx, client, ep, address)
		}
	}
	bv := linkBilibiliBVPattern.FindString(final)
	aid := ""
	if match := linkBilibiliAVPattern.FindStringSubmatch(final); len(match) == 2 {
		aid = match[1]
	} else if parsed, err := url.Parse(final); err == nil &&
		strings.EqualFold(parsed.Hostname(), "player.bilibili.com") && parsed.Path == "/player.html" {
		if id := linkInt(parsed.Query().Get("aid")); id > 0 {
			aid = strconv.FormatInt(id, 10)
		}
	}
	if bv == "" && aid == "" {
		return nil, errors.New("无法识别 B 站视频链接，请粘贴视频播放页链接")
	}
	return resolveBilibiliVideo(ctx, client, bv, aid, address)
}

func resolveBilibiliVideo(ctx context.Context, client *http.Client, bv, aid, pageURL string) ([]nativeLinkCandidate, error) {
	query := url.Values{}
	if bv != "" {
		query.Set("bvid", bv)
	} else {
		query.Set("aid", aid)
	}
	payload, err := linkFetchJSON(ctx, client, "https://api.bilibili.com/x/web-interface/view?"+query.Encode(), linkBilibiliReferer, nativeLinkUserAgent)
	if err != nil {
		return nil, err
	}
	if code := linkInt(payload["code"]); code != 0 {
		return nil, fmt.Errorf("解析 B 站视频失败：%s", linkText(payload["message"], "视频不存在或无法访问"))
	}
	data, _ := payload["data"].(map[string]any)
	title := linkText(data["title"], "B 站视频")
	bvid := linkText(data["bvid"], bv)
	avid := linkInt(data["aid"])
	type part struct {
		cid int64
	}
	parts := []part{}
	if pages, ok := data["pages"].([]any); ok {
		for _, raw := range pages {
			page, _ := raw.(map[string]any)
			if cid := linkInt(page["cid"]); cid > 0 {
				parts = append(parts, part{cid: cid})
			}
		}
	}
	if len(parts) == 0 {
		if cid := linkInt(data["cid"]); cid > 0 {
			parts = append(parts, part{cid: cid})
		}
	}
	if len(parts) == 0 {
		return nil, errors.New("B 站视频没有可播放的分P")
	}
	candidates := make([]nativeLinkCandidate, 0, len(parts))
	for index, item := range parts {
		if len(candidates) >= nativeLinkMaxCandidates {
			break
		}
		mediaURL, err := bilibiliPlayURL(ctx, client, bvid, avid, item.cid)
		if err != nil || mediaURL == "" {
			continue
		}
		name := title
		if len(parts) > 1 {
			name = fmt.Sprintf("%s P%d", title, index+1)
		}
		candidates = append(candidates, linkDirectCandidate(ctx, client, mediaURL, linkBilibiliReferer, name, "mp4", pageURL))
	}
	if len(candidates) == 0 {
		return nil, errors.New("B 站视频没有可用的下载地址，可能需要登录或该视频受限")
	}
	return candidates, nil
}

func bilibiliPlayURL(ctx context.Context, client *http.Client, bvid string, aid, cid int64) (string, error) {
	query := url.Values{}
	query.Set("cid", strconv.FormatInt(cid, 10))
	query.Set("qn", "80")
	query.Set("fnval", "0")
	query.Set("platform", "html5")
	query.Set("high_quality", "1")
	if bvid != "" {
		query.Set("bvid", bvid)
	}
	if aid > 0 {
		query.Set("avid", strconv.FormatInt(aid, 10))
	}
	payload, err := linkFetchJSON(ctx, client, "https://api.bilibili.com/x/player/playurl?"+query.Encode(), linkBilibiliReferer, nativeLinkUserAgent)
	if err != nil {
		return "", err
	}
	if code := linkInt(payload["code"]); code != 0 {
		return "", fmt.Errorf("B 站取流失败：%s", linkText(payload["message"], "接口返回错误"))
	}
	data, _ := payload["data"].(map[string]any)
	if durl, ok := data["durl"].([]any); ok {
		for _, raw := range durl {
			entry, _ := raw.(map[string]any)
			if address := linkText(entry["url"], ""); address != "" {
				return address, nil
			}
		}
	}
	return "", errors.New("B 站未返回可用的视频地址")
}

func resolveBilibiliBangumi(ctx context.Context, client *http.Client, epID int64, pageURL string) ([]nativeLinkCandidate, error) {
	payload, err := linkFetchJSON(ctx, client, fmt.Sprintf("https://api.bilibili.com/pgc/view/web/season?ep_id=%d", epID), linkBilibiliReferer, nativeLinkUserAgent)
	if err != nil {
		return nil, err
	}
	if code := linkInt(payload["code"]); code != 0 {
		return nil, fmt.Errorf("解析 B 站番剧失败：%s", linkText(payload["message"], "剧集不存在或无法访问"))
	}
	result, _ := payload["result"].(map[string]any)
	seasonTitle := linkText(result["title"], "B 站番剧")
	cid := int64(0)
	epTitle := ""
	if episodes, ok := result["episodes"].([]any); ok {
		for _, raw := range episodes {
			episode, _ := raw.(map[string]any)
			if linkInt(episode["id"]) == epID {
				cid = linkInt(episode["cid"])
				epTitle = linkText(episode["long_title"], linkText(episode["title"], ""))
				break
			}
		}
	}
	if cid <= 0 {
		return nil, errors.New("B 站番剧剧集信息无效")
	}
	query := url.Values{}
	query.Set("ep_id", strconv.FormatInt(epID, 10))
	query.Set("cid", strconv.FormatInt(cid, 10))
	query.Set("qn", "80")
	query.Set("fnval", "0")
	query.Set("fourk", "1")
	play, err := linkFetchJSON(ctx, client, "https://api.bilibili.com/pgc/player/web/playurl?"+query.Encode(), linkBilibiliReferer, nativeLinkUserAgent)
	if err != nil {
		return nil, err
	}
	if code := linkInt(play["code"]); code != 0 {
		return nil, fmt.Errorf("B 站番剧取流失败：%s", linkText(play["message"], "可能需要登录或该剧集受限"))
	}
	resultPlay, _ := play["result"].(map[string]any)
	mediaURL := ""
	if durl, ok := resultPlay["durl"].([]any); ok {
		for _, raw := range durl {
			entry, _ := raw.(map[string]any)
			if address := linkText(entry["url"], ""); address != "" {
				mediaURL = address
				break
			}
		}
	}
	if mediaURL == "" {
		return nil, errors.New("B 站番剧没有可用的视频地址")
	}
	title := seasonTitle
	if epTitle != "" {
		title = seasonTitle + " " + epTitle
	}
	return []nativeLinkCandidate{linkDirectCandidate(ctx, client, mediaURL, linkBilibiliReferer, title, "mp4", pageURL)}, nil
}

func resolveDouyinLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	final := address
	if linkHostOf(address) == "v.douyin.com" {
		if resolved, err := linkResolveRedirect(ctx, client, address, linkMobileUserAgent); err == nil {
			final = resolved
		}
	}
	id := ""
	if match := linkDouyinIDPattern.FindStringSubmatch(final); len(match) == 2 {
		id = match[1]
	}
	if id == "" {
		if parsed, err := url.Parse(final); err == nil {
			id = parsed.Query().Get("modal_id")
		}
	}
	if id == "" {
		return nil, errors.New("无法识别抖音视频链接，请粘贴视频分享链接")
	}
	pageURL := "https://www.iesdouyin.com/share/video/" + id + "/"
	probe, err := fetchLinkProbeUA(ctx, client, pageURL, "", linkMobileUserAgent, nativeLinkPageLimit)
	if err != nil {
		return nil, err
	}
	raw, ok := linkJSONAssignment(probe.Body, "_ROUTER_DATA")
	if !ok {
		return nil, errors.New("抖音页面解析失败，链接可能已失效")
	}
	var payload any
	if json.Unmarshal([]byte(raw), &payload) != nil {
		return nil, errors.New("抖音页面解析失败")
	}
	item := linkFindDouyinItem(payload)
	if item == nil {
		return nil, errors.New("抖音视频不存在、已删除或暂时无法访问")
	}
	mediaURL := linkDouyinPlayURL(item)
	if mediaURL == "" {
		return nil, errors.New("抖音视频没有可用的播放地址")
	}
	title := linkText(item["desc"], "")
	if title == "" {
		if author, ok := item["author"].(map[string]any); ok {
			title = linkText(author["nickname"], "抖音视频")
		}
	}
	if title == "" {
		title = "抖音视频"
	}
	return []nativeLinkCandidate{linkDirectCandidate(ctx, client, mediaURL, linkDouyinReferer, title, "mp4", pageURL)}, nil
}

func linkFindDouyinItem(value any) map[string]any {
	switch node := value.(type) {
	case map[string]any:
		if res, ok := node["videoInfoRes"].(map[string]any); ok {
			if items, ok := res["item_list"].([]any); ok && len(items) > 0 {
				if item, ok := items[0].(map[string]any); ok {
					return item
				}
			}
		}
		for _, child := range node {
			if found := linkFindDouyinItem(child); found != nil {
				return found
			}
		}
	case []any:
		for _, child := range node {
			if found := linkFindDouyinItem(child); found != nil {
				return found
			}
		}
	}
	return nil
}

func linkDouyinPlayURL(item map[string]any) string {
	video, _ := item["video"].(map[string]any)
	if video == nil {
		return ""
	}
	addr, _ := video["play_addr"].(map[string]any)
	if uri := linkText(addr["uri"], ""); uri != "" {
		return "https://aweme.snssdk.com/aweme/v1/play/?line=0&ratio=720p&video_id=" + url.QueryEscape(uri)
	}
	if urls, ok := addr["url_list"].([]any); ok {
		for _, raw := range urls {
			address, _ := raw.(string)
			if address == "" {
				continue
			}
			address = strings.Replace(address, "/playwm/", "/play/", 1)
			if parsed, err := url.Parse(address); err == nil {
				query := parsed.Query()
				query.Del("logo_name")
				parsed.RawQuery = query.Encode()
				return parsed.String()
			}
			return address
		}
	}
	return ""
}

func resolveXHSLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	final := address
	host := linkHostOf(address)
	if host == "xhslink.com" || host == "xhslink.cn" {
		if resolved, err := linkResolveRedirect(ctx, client, address, linkMobileUserAgent); err == nil {
			final = resolved
		}
	}
	probe, err := fetchLinkProbeUA(ctx, client, final, "", linkMobileUserAgent, nativeLinkPageLimit)
	if err != nil {
		return nil, err
	}
	raw, ok := linkJSONAssignment(probe.Body, "__INITIAL_STATE__")
	if !ok {
		return nil, errors.New("小红书页面解析失败，链接可能需要登录或已失效")
	}
	cleaned := strings.ReplaceAll(raw, ":undefined", ":null")
	cleaned = strings.ReplaceAll(cleaned, ",undefined", ",null")
	cleaned = strings.ReplaceAll(cleaned, "[undefined", "[null")
	cleaned = strings.ReplaceAll(cleaned, "new Map([])", "[]")
	cleaned = strings.ReplaceAll(cleaned, "new Set([])", "[]")
	var payload any
	if json.Unmarshal([]byte(cleaned), &payload) != nil {
		return nil, errors.New("小红书页面解析失败，可能需要登录后重试")
	}
	note := linkFindXHSNote(payload)
	if note == nil {
		return nil, errors.New("小红书笔记不存在、需要登录或链接已失效")
	}
	mediaURL := linkXHSVideoURL(note)
	if mediaURL == "" {
		return nil, errors.New("该小红书笔记不包含可下载的视频")
	}
	title := linkText(note["title"], "")
	if title == "" {
		title = linkText(note["desc"], "")
	}
	if title == "" {
		title = "小红书视频"
	}
	return []nativeLinkCandidate{linkDirectCandidate(ctx, client, mediaURL, linkXHSReferer, title, "mp4", final)}, nil
}

func linkFindXHSNote(value any) map[string]any {
	switch node := value.(type) {
	case map[string]any:
		if video, ok := node["video"].(map[string]any); ok && video != nil {
			if _, hasID := node["noteId"]; hasID {
				return node
			}
			if _, hasTitle := node["title"]; hasTitle {
				return node
			}
		}
		for _, child := range node {
			if found := linkFindXHSNote(child); found != nil {
				return found
			}
		}
	case []any:
		for _, child := range node {
			if found := linkFindXHSNote(child); found != nil {
				return found
			}
		}
	}
	return nil
}

func linkXHSVideoURL(note map[string]any) string {
	video, _ := note["video"].(map[string]any)
	if video == nil {
		return ""
	}
	if media, ok := video["media"].(map[string]any); ok {
		if stream, ok := media["stream"].(map[string]any); ok {
			bestHeight := int64(-1)
			bestURL := ""
			for _, listValue := range stream {
				items, _ := listValue.([]any)
				for _, itemValue := range items {
					item, _ := itemValue.(map[string]any)
					address := linkText(item["masterUrl"], "")
					if address == "" {
						if backups, ok := item["backupUrls"].([]any); ok {
							for _, raw := range backups {
								if candidate, ok := raw.(string); ok && candidate != "" {
									address = candidate
									break
								}
							}
						}
					}
					if address == "" {
						continue
					}
					height := linkInt(item["height"])
					if bestURL == "" || height > bestHeight {
						bestURL, bestHeight = address, height
					}
				}
			}
			if bestURL != "" {
				return bestURL
			}
		}
	}
	if consumer, ok := video["consumer"].(map[string]any); ok {
		if key := linkText(consumer["originVideoKey"], ""); key != "" {
			return "https://sns-video-bd.xhscdn.com/" + key
		}
	}
	return ""
}
