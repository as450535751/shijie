package core

import (
	"context"
	"encoding/json"
	"errors"
	"html"
	"net/http"
	"net/url"
	"regexp"
	"strings"
)

var (
	linkAcfunIDPattern     = regexp.MustCompile(`(?i)/v/ac(\d+)`)
	linkDigitsPattern      = regexp.MustCompile(`^\d+$`)
	linkTencentCoverVid    = regexp.MustCompile(`(?i)/x/cover/[^/]+/([0-9A-Za-z]+)\.html`)
	linkTencentPageVid     = regexp.MustCompile(`(?i)/x/page/([0-9A-Za-z]+)\.html`)
	linkTencentInlineVid   = regexp.MustCompile(`"vid"\s*:\s*"([0-9A-Za-z]+)"`)
	linkTencentQueryVid    = regexp.MustCompile(`^[0-9A-Za-z]{6,32}$`)
	linkWeiboStatusPattern = regexp.MustCompile(`(?i)/status/([0-9A-Za-z]+)`)
	linkWeiboPathPattern   = regexp.MustCompile(`^/(\d+)/([0-9A-Za-z]+)$`)
	linkWeiboDetailPattern = regexp.MustCompile(`(?i)/detail/([0-9A-Za-z]+)`)
	linkHTMLTagPattern     = regexp.MustCompile(`(?s)<[^>]*>`)
)

func linkParseAcfunID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if host != "acfun.cn" && !strings.HasSuffix(host, ".acfun.cn") {
		return ""
	}
	if match := linkAcfunIDPattern.FindStringSubmatch(parsed.Path); len(match) > 1 {
		return match[1]
	}
	if value := strings.TrimSpace(parsed.Query().Get("ac")); linkDigitsPattern.MatchString(value) {
		return value
	}
	return ""
}

func resolveAcfunLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	id := linkParseAcfunID(address)
	if id == "" {
		return nil, errors.New("无法识别 AcFun 视频链接")
	}
	pageURL := "https://www.acfun.cn/v/ac" + id
	probe, err := fetchLinkProbeUA(ctx, client, pageURL, "", nativeLinkUserAgent, nativeLinkPageLimit)
	if err != nil {
		return nil, err
	}
	raw, ok := linkJSONAssignment(probe.Body, "window.videoInfo")
	if !ok {
		return nil, errors.New("AcFun 页面解析失败")
	}
	var payload map[string]any
	if json.Unmarshal([]byte(raw), &payload) != nil {
		return nil, errors.New("AcFun 页面数据无法解析")
	}
	current, _ := payload["currentVideoInfo"].(map[string]any)
	title := linkText(current["title"], "")
	playText := linkText(current["ksPlayJson"], "")
	if playText == "" {
		playText = linkText(current["playJson"], "")
	}
	if playText == "" {
		return nil, errors.New("AcFun 没有找到播放地址")
	}
	var play any
	if json.Unmarshal([]byte(playText), &play) != nil {
		return nil, errors.New("AcFun 播放列表无法解析")
	}
	bestURL, bestHeight := "", int64(-1)
	var walk func(any)
	walk = func(value any) {
		switch node := value.(type) {
		case map[string]any:
			if candidate := linkText(node["url"], ""); strings.HasPrefix(candidate, "http") {
				height := linkInt(node["height"])
				if strings.Contains(candidate, ".m3u8") || strings.Contains(candidate, ".mp4") {
					if bestURL == "" || height > bestHeight {
						bestURL, bestHeight = candidate, height
					}
				}
			}
			for _, child := range node {
				walk(child)
			}
		case []any:
			for _, child := range node {
				walk(child)
			}
		}
	}
	walk(play)
	if bestURL == "" {
		return nil, errors.New("AcFun 没有可用播放地址")
	}
	if title == "" {
		title = "AcFun 视频 " + id
	}
	candidate := linkDirectCandidate(ctx, client, bestURL, "https://www.acfun.cn/", title, "m3u8", pageURL)
	return []nativeLinkCandidate{candidate}, nil
}

func linkParseTencentVid(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if host != "qq.com" && !strings.HasSuffix(host, ".qq.com") {
		return ""
	}
	if match := linkTencentCoverVid.FindStringSubmatch(parsed.Path); len(match) > 1 {
		return match[1]
	}
	if match := linkTencentPageVid.FindStringSubmatch(parsed.Path); len(match) > 1 {
		return match[1]
	}
	for _, key := range []string{"vid", "videoId"} {
		if value := strings.TrimSpace(parsed.Query().Get(key)); linkTencentQueryVid.MatchString(value) {
			return value
		}
	}
	return ""
}

func resolveTencentLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	vid := linkParseTencentVid(address)
	pageURL := address
	if vid == "" {
		probe, err := fetchLinkProbeUA(ctx, client, address, "", nativeLinkUserAgent, nativeLinkPageLimit)
		if err != nil {
			return nil, err
		}
		if match := linkTencentInlineVid.FindSubmatch(probe.Body); len(match) > 1 {
			vid = string(match[1])
		}
	}
	if vid == "" {
		return nil, errors.New("无法识别腾讯视频链接，请粘贴具体剧集页面")
	}
	infoURL := "https://vv.video.qq.com/getinfo?vids=" + url.QueryEscape(vid) + "&platform=101001&charge=0&otype=json"
	text, err := linkFetchText(ctx, client, infoURL, pageURL, nativeLinkUserAgent, 2<<20)
	if err != nil {
		return nil, err
	}
	text = strings.TrimSpace(text)
	if start := strings.Index(text, "{"); start >= 0 {
		text = text[start:]
	}
	text = strings.TrimSpace(strings.TrimSuffix(text, ";"))
	var payload map[string]any
	if json.Unmarshal([]byte(text), &payload) != nil {
		return nil, errors.New("腾讯视频接口返回无法解析")
	}
	vl, _ := payload["vl"].(map[string]any)
	rows, _ := vl["vi"].([]any)
	if len(rows) == 0 {
		return nil, errors.New("腾讯视频没有找到该剧集信息")
	}
	item, _ := rows[0].(map[string]any)
	fn := linkText(item["fn"], "")
	fvkey := linkText(item["fvkey"], "")
	mediaURL := ""
	if ul, ok := item["ul"].(map[string]any); ok {
		if ui, ok := ul["ui"].([]any); ok {
			for _, raw := range ui {
				entry, _ := raw.(map[string]any)
				base := linkText(entry["url"], "")
				if base != "" && fn != "" {
					mediaURL = strings.TrimRight(base, "/") + "/" + strings.TrimLeft(fn, "/") + "?vkey=" + url.QueryEscape(fvkey)
					break
				}
			}
		}
	}
	if mediaURL == "" || fvkey == "" {
		return nil, errors.New("腾讯视频没有可用播放地址，该视频可能需要登录或会员")
	}
	title := linkText(item["ti"], "")
	if title == "" {
		title = "腾讯视频 " + vid
	}
	ext := linkMediaExtFromName(fn)
	candidate := linkDirectCandidate(ctx, client, mediaURL, "https://v.qq.com/", title, ext, pageURL)
	return []nativeLinkCandidate{candidate}, nil
}

func linkParseWeiboID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if host != "weibo.com" && !strings.HasSuffix(host, ".weibo.com") &&
		host != "weibo.cn" && !strings.HasSuffix(host, ".weibo.cn") {
		return ""
	}
	if match := linkWeiboStatusPattern.FindStringSubmatch(parsed.Path); len(match) > 1 {
		return match[1]
	}
	if match := linkWeiboDetailPattern.FindStringSubmatch(parsed.Path); len(match) > 1 {
		return match[1]
	}
	if match := linkWeiboPathPattern.FindStringSubmatch(parsed.Path); len(match) > 2 {
		return match[2]
	}
	return ""
}

type linkWeiboVideo struct {
	url   string
	score int
}

func linkWeiboURLScore(key, value string) int {
	key = strings.ToLower(key)
	value = strings.ToLower(value)
	score := 0
	for _, marker := range []string{"1080", "720", "hd", "super"} {
		if strings.Contains(key, marker) {
			score += 20
		}
	}
	if strings.Contains(value, ".m3u8") {
		score += 10
	}
	if strings.Contains(value, "mp4_hd") || strings.Contains(value, "mp4_720") {
		score += 15
	}
	if strings.Contains(value, "mp4_sd") || strings.Contains(value, "mp4_ld") {
		score -= 5
	}
	return score
}

func linkCollectWeiboVideos(value any, key string, seen map[string]bool, out *[]linkWeiboVideo) {
	switch node := value.(type) {
	case map[string]any:
		for childKey, child := range node {
			linkCollectWeiboVideos(child, childKey, seen, out)
		}
	case []any:
		for _, child := range node {
			linkCollectWeiboVideos(child, key, seen, out)
		}
	case string:
		trimmed := strings.TrimSpace(html.UnescapeString(node))
		lower := strings.ToLower(trimmed)
		if !strings.HasPrefix(lower, "http") || seen[trimmed] {
			return
		}
		if !strings.Contains(lower, ".mp4") && !strings.Contains(lower, ".m3u8") {
			return
		}
		seen[trimmed] = true
		*out = append(*out, linkWeiboVideo{url: trimmed, score: linkWeiboURLScore(key, trimmed)})
	}
}

func linkStripHTML(text string) string {
	return strings.TrimSpace(html.UnescapeString(linkHTMLTagPattern.ReplaceAllString(text, "")))
}

func resolveWeiboLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	id := linkParseWeiboID(address)
	if id == "" {
		return nil, errors.New("无法识别微博链接")
	}
	text, err := linkFetchText(ctx, client,
		"https://m.weibo.cn/statuses/show?id="+url.QueryEscape(id),
		"https://m.weibo.cn/", linkMobileUserAgent, 2<<20)
	if err != nil {
		return nil, err
	}
	var payload map[string]any
	if json.Unmarshal([]byte(text), &payload) != nil {
		return nil, errors.New("微博接口返回无法解析")
	}
	data, _ := payload["data"].(map[string]any)
	if data == nil {
		return nil, errors.New("微博内容不存在或需要登录")
	}
	title := linkStripHTML(linkText(data["text"], ""))
	if page, ok := data["page_info"].(map[string]any); ok && title == "" {
		title = linkStripHTML(linkText(page["page_title"], ""))
	}
	if title == "" {
		title = "微博视频"
	}
	var videos []linkWeiboVideo
	seen := map[string]bool{}
	for _, key := range []string{"page_info", "mix_media_info", "video_info"} {
		if value, ok := data[key]; ok {
			linkCollectWeiboVideos(value, key, seen, &videos)
		}
	}
	if len(videos) == 0 {
		return nil, errors.New("该微博不包含可下载的视频")
	}
	sortLinkWeiboVideos(videos)
	max := len(videos)
	if max > 3 {
		max = 3
	}
	candidates := make([]nativeLinkCandidate, 0, max)
	for _, item := range videos[:max] {
		ext := "mp4"
		if strings.Contains(strings.ToLower(item.url), ".m3u8") {
			ext = "m3u8"
		}
		candidates = append(candidates, linkDirectCandidate(ctx, client, item.url, "https://m.weibo.cn/", title, ext, address))
	}
	return candidates, nil
}

func sortLinkWeiboVideos(items []linkWeiboVideo) {
	for index := 1; index < len(items); index++ {
		for cursor := index; cursor > 0 && items[cursor].score > items[cursor-1].score; cursor-- {
			items[cursor], items[cursor-1] = items[cursor-1], items[cursor]
		}
	}
}
