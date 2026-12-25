package core

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"regexp"
	"sort"
	"strings"
)

const (
	linkTwitterReferer     = "https://x.com/"
	linkYoutubeReferer     = "https://www.youtube.com/"
	linkTiktokReferer      = "https://www.tiktok.com/"
	linkInstagramReferer   = "https://www.instagram.com/"
	linkFacebookReferer    = "https://www.facebook.com/"
	linkRedditReferer      = "https://www.reddit.com/"
	linkVimeoReferer       = "https://vimeo.com/"
	linkDailymotionReferer = "https://www.dailymotion.com/"
	linkForeignJSONLimit   = 4 << 20
)

var (
	linkTwitterStatusPattern = regexp.MustCompile(`(?i)/(?:([A-Za-z0-9_]{1,20})/)?status(?:es)?/(\d{1,25})`)
	linkYoutubeIDPattern     = regexp.MustCompile(`^[0-9A-Za-z_-]{11}$`)
	linkYoutubeVisitorRegex  = regexp.MustCompile(`"visitorData":"((?:\\.|[^"\\])*)"`)
	linkYoutubeAPIKeyRegex   = regexp.MustCompile(`"INNERTUBE_API_KEY":"((?:\\.|[^"\\])*)"`)
	linkTiktokVideoPattern   = regexp.MustCompile(`(?i)/(?:video|photo)/(\d{6,25})`)
	linkTiktokIDPattern      = regexp.MustCompile(`^\d{6,25}$`)
	linkInstagramCodePattern = regexp.MustCompile(`(?i)/(?:p|reel|reels|tv)/([A-Za-z0-9_-]{5,64})`)
	linkVimeoIDPattern       = regexp.MustCompile(`/(\d{5,12})(?:/([0-9A-Za-z]+))?`)
	linkDailymotionPattern   = regexp.MustCompile(`(?i)/(?:video|embed/video)/([0-9A-Za-z]+)`)
	linkDailymotionShort     = regexp.MustCompile(`^/([0-9A-Za-z]+)/?$`)
	linkRedditJSCTokenRegex  = regexp.MustCompile(`(?is)name="jsc_token"[^>]*value="([^"]*)"`)
	linkRedditJSCTokenAlt    = regexp.MustCompile(`(?is)value="([^"]*)"[^>]*name="jsc_token"`)
	linkRedditActionRegex    = regexp.MustCompile(`(?is)<form[^>]*action="([^"]+)"`)
	linkRedditChallengeRegex = regexp.MustCompile(`\(async\s*e\s*=>\s*e\s*\+\s*e\)\("([0-9A-Za-z]{16,})"\)`)
	linkRedditTitleRegex     = regexp.MustCompile(`(?is)post-title="([^"]*)"`)
	linkRedditPlayerRegex    = regexp.MustCompile(`(?is)<shreddit-player[^>]+src="([^"]+)"`)
	linkRedditCMAFRegex      = regexp.MustCompile(`https://v\.redd\.it/[0-9A-Za-z]+/CMAF_\d+\.mp4`)
	linkJSONStringPattern    = regexp.MustCompile(`"((?:\\.|[^"\\])*)"`)
	linkMetaTagPattern       = regexp.MustCompile(`(?is)<meta[^>]+(?:property|name)=["']og:title["'][^>]*>`)
	linkMetaContentRegex     = regexp.MustCompile(`(?is)content=["']([^"']*)["']`)
	linkHTMLVideoSrcRegex    = regexp.MustCompile(`(?is)<video[^>]+src=["']([^"']+)["']`)
	linkInstagramVideoRegex  = regexp.MustCompile(`"video_url":"((?:\\.|[^"\\])*)"`)
	linkInstagramContextJSON = regexp.MustCompile(`"contextJSON":"((?:\\.|[^"\\])*)"`)
	linkFacebookURLRegexes   = []*regexp.Regexp{
		regexp.MustCompile(`"playable_url_quality_hd":"((?:\\.|[^"\\])*)"`),
		regexp.MustCompile(`"browser_native_hd_url":"((?:\\.|[^"\\])*)"`),
		regexp.MustCompile(`"playable_url":"((?:\\.|[^"\\])*)"`),
		regexp.MustCompile(`"browser_native_sd_url":"((?:\\.|[^"\\])*)"`),
		regexp.MustCompile(`"hd_src":"((?:\\.|[^"\\])*)"`),
		regexp.MustCompile(`"sd_src":"((?:\\.|[^"\\])*)"`),
		regexp.MustCompile(`hd_src:"((?:\\.|[^"\\])*)"`),
		regexp.MustCompile(`sd_src:"((?:\\.|[^"\\])*)"`),
	}
)

func linkHostMatches(host string, domains ...string) bool {
	for _, domain := range domains {
		if host == domain || strings.HasSuffix(host, "."+domain) {
			return true
		}
	}
	return false
}

func linkForeignGet(
	ctx context.Context,
	client *http.Client,
	address, referer, userAgent string,
	headers map[string]string,
	limit int64,
) ([]byte, string, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, "", errors.New("链接格式无效")
	}
	if userAgent == "" {
		userAgent = nativeLinkUserAgent
	}
	request.Header.Set("User-Agent", userAgent)
	request.Header.Set("Accept", "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8")
	request.Header.Set("Accept-Language", "en-US,en;q=0.9")
	if referer != "" {
		request.Header.Set("Referer", referer)
	}
	for name, value := range headers {
		request.Header.Set(name, value)
	}
	response, err := client.Do(request)
	if err != nil {
		return nil, "", fmt.Errorf("链接无法访问：%w", PublicError(err))
	}
	defer response.Body.Close()
	final := address
	if response.Request != nil && response.Request.URL != nil {
		final = response.Request.URL.String()
	}
	if response.StatusCode >= 400 {
		return nil, final, fmt.Errorf("链接返回 HTTP %d", response.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(response.Body, limit+1))
	if err != nil {
		return nil, final, errors.New("链接读取失败")
	}
	if int64(len(body)) > limit {
		return nil, final, errors.New("链接内容过大，无法解析")
	}
	return body, final, nil
}

func linkForeignPost(
	ctx context.Context,
	client *http.Client,
	address, referer, userAgent string,
	headers map[string]string,
	payload []byte,
	limit int64,
) ([]byte, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, address, bytes.NewReader(payload))
	if err != nil {
		return nil, errors.New("接口地址无效")
	}
	if userAgent == "" {
		userAgent = nativeLinkUserAgent
	}
	request.Header.Set("User-Agent", userAgent)
	request.Header.Set("Accept", "application/json, text/plain, */*")
	request.Header.Set("Accept-Language", "en-US,en;q=0.9")
	if referer != "" {
		request.Header.Set("Referer", referer)
	}
	for name, value := range headers {
		request.Header.Set(name, value)
	}
	response, err := client.Do(request)
	if err != nil {
		return nil, fmt.Errorf("接口无法访问：%w", PublicError(err))
	}
	defer response.Body.Close()
	if response.StatusCode >= 400 {
		return nil, fmt.Errorf("接口返回 HTTP %d", response.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(response.Body, limit+1))
	if err != nil {
		return nil, errors.New("接口读取失败")
	}
	if int64(len(body)) > limit {
		return nil, errors.New("接口返回内容过大")
	}
	return body, nil
}

func linkForeignTitle(value, fallback string) string {
	text := strings.Join(strings.Fields(strings.TrimSpace(value)), " ")
	if text == "" {
		return fallback
	}
	runes := []rune(text)
	if len(runes) > 80 {
		text = string(runes[:80])
	}
	return text
}

func linkForeignCandidate(
	ctx context.Context,
	client *http.Client,
	mediaURL, referer, title, ext, pageURL, userAgent string,
) nativeLinkCandidate {
	title = linkForeignTitle(title, "链接视频")
	if ext == "" {
		ext = "mp4"
	}
	kind := "file"
	if ext == "m3u8" {
		kind = "hls"
	}
	if userAgent == "" {
		userAgent = nativeLinkUserAgent
	}
	candidate := nativeLinkCandidate{
		URL: mediaURL, Kind: kind, Title: title, Ext: ext,
		Referer: referer, UserAgent: userAgent, Page: pageURL,
		FileName: sanitizeLinkFileName(title, ext),
	}
	if probe, err := fetchLinkProbeUA(ctx, client, mediaURL, referer, userAgent, nativeLinkProbeBytes); err == nil {
		switch linkBodyKind(probe) {
		case "file", "hls":
			candidate.URL = probe.FinalURL
			candidate.Kind = linkBodyKind(probe)
			candidate.Size = probe.Total
			if candidate.Kind == "hls" {
				candidate.Ext = "m3u8"
				candidate.FileName = sanitizeLinkFileName(title, "m3u8")
			}
		}
	}
	return candidate
}

func linkForeignAppend(
	seen map[string]bool,
	out []nativeLinkCandidate,
	candidate nativeLinkCandidate,
) []nativeLinkCandidate {
	if candidate.URL == "" || seen[candidate.URL] {
		return out
	}
	seen[candidate.URL] = true
	return append(out, candidate)
}

func linkCollectJSONStrings(value any, key string, out *[]string) {
	switch node := value.(type) {
	case map[string]any:
		for name, child := range node {
			if strings.EqualFold(name, key) {
				if text, ok := child.(string); ok && text != "" {
					*out = append(*out, text)
				}
			}
			linkCollectJSONStrings(child, key, out)
		}
	case []any:
		for _, child := range node {
			linkCollectJSONStrings(child, key, out)
		}
	}
}

func linkDecodeJSONString(raw string) string {
	var text string
	if json.Unmarshal([]byte(`"`+raw+`"`), &text) == nil {
		return text
	}
	return raw
}

func linkHTMLMeta(body []byte, property string) string {
	tag := linkMetaTagPattern.Find(body)
	if tag == nil {
		return ""
	}
	if strings.Contains(string(tag), property) {
		if match := linkMetaContentRegex.FindSubmatch(tag); len(match) > 1 {
			return html.UnescapeString(string(match[1]))
		}
	}
	return ""
}

func resolveForeignLinkSite(
	ctx context.Context,
	client *http.Client,
	address string,
) ([]nativeLinkCandidate, bool, error) {
	host := linkHostOf(address)
	switch {
	case host == "t.co":
		if resolved, err := linkResolveRedirect(ctx, client, address, nativeLinkUserAgent); err == nil {
			if linkHostMatches(linkHostOf(resolved), "x.com", "twitter.com") {
				candidates, err := resolveTwitterLink(ctx, client, resolved)
				return candidates, true, err
			}
		}
		return nil, false, nil
	case linkHostMatches(host, "x.com", "twitter.com"):
		candidates, err := resolveTwitterLink(ctx, client, address)
		return candidates, true, err
	case linkHostMatches(host, "youtube.com", "youtu.be", "youtube-nocookie.com"):
		candidates, err := resolveYoutubeLink(ctx, client, address)
		return candidates, true, err
	case linkHostMatches(host, "tiktok.com"):
		candidates, err := resolveTiktokLink(ctx, client, address)
		return candidates, true, err
	case linkHostMatches(host, "instagram.com", "instagr.am"):
		candidates, err := resolveInstagramLink(ctx, client, address)
		return candidates, true, err
	case linkHostMatches(host, "facebook.com", "fb.watch", "fb.com"):
		candidates, err := resolveFacebookLink(ctx, client, address)
		return candidates, true, err
	case linkHostMatches(host, "reddit.com", "redd.it"):
		candidates, err := resolveRedditLink(ctx, client, address)
		return candidates, true, err
	case linkHostMatches(host, "vimeo.com"):
		candidates, err := resolveVimeoLink(ctx, client, address)
		return candidates, true, err
	case linkHostMatches(host, "dailymotion.com", "dai.ly"):
		candidates, err := resolveDailymotionLink(ctx, client, address)
		return candidates, true, err
	}
	return nil, false, nil
}

// X / Twitter

func linkParseTwitter(address string) (string, string) {
	match := linkTwitterStatusPattern.FindStringSubmatch(address)
	if len(match) < 3 {
		return "", ""
	}
	return match[1], match[2]
}

func resolveTwitterLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	user, id := linkParseTwitter(address)
	if id == "" {
		return nil, errors.New("无法识别 X 推文链接")
	}
	if user == "" {
		user = "i"
	}
	api := fmt.Sprintf("https://api.fxtwitter.com/%s/status/%s", url.PathEscape(user), id)
	body, _, err := linkForeignGet(ctx, client, api, linkTwitterReferer, nativeLinkUserAgent, nil, 2<<20)
	if err == nil {
		if candidates := linkParseFxTwitter(ctx, client, body, address); len(candidates) > 0 {
			return candidates, nil
		}
	}
	fallback := fmt.Sprintf("https://api.vxtwitter.com/%s/status/%s", url.PathEscape(user), id)
	body, _, fallbackErr := linkForeignGet(ctx, client, fallback, linkTwitterReferer, nativeLinkUserAgent, nil, 2<<20)
	if fallbackErr == nil {
		if candidates := linkParseVxTwitter(ctx, client, body, address); len(candidates) > 0 {
			return candidates, nil
		}
	}
	if err != nil {
		return nil, err
	}
	return nil, errors.New("推文里没有找到可下载的视频")
}

func linkParseFxTwitter(
	ctx context.Context,
	client *http.Client,
	body []byte,
	pageURL string,
) []nativeLinkCandidate {
	var payload map[string]any
	if json.Unmarshal(body, &payload) != nil {
		return nil
	}
	tweet, _ := payload["tweet"].(map[string]any)
	if tweet == nil {
		return nil
	}
	author, _ := tweet["author"].(map[string]any)
	name := linkText(author["name"], "")
	if name == "" {
		name = linkText(author["screen_name"], "")
	}
	title := linkForeignTitle(strings.Trim(name+": "+linkText(tweet["text"], ""), ": "), "X 视频")
	media, _ := tweet["media"].(map[string]any)
	videos, _ := media["videos"].([]any)
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	for _, raw := range videos {
		video, _ := raw.(map[string]any)
		if video == nil {
			continue
		}
		address := linkTwitterBestVariant(video)
		if address == "" {
			continue
		}
		candidate := linkForeignCandidate(ctx, client, address, linkTwitterReferer, title, "mp4", pageURL, nativeLinkUserAgent)
		out = linkForeignAppend(seen, out, candidate)
	}
	return out
}

func linkTwitterBestVariant(video map[string]any) string {
	best := ""
	bestBitrate := int64(-1)
	if variants, ok := video["variants"].([]any); ok {
		for _, raw := range variants {
			variant, _ := raw.(map[string]any)
			if variant == nil {
				continue
			}
			address := linkText(variant["url"], "")
			if address == "" || strings.Contains(address, ".m3u8") {
				continue
			}
			contentType := strings.ToLower(linkText(variant["content_type"], ""))
			if contentType != "" && !strings.Contains(contentType, "mp4") {
				continue
			}
			bitrate := linkInt(variant["bitrate"])
			if best == "" || bitrate > bestBitrate {
				best, bestBitrate = address, bitrate
			}
		}
	}
	if best == "" {
		best = linkText(video["url"], "")
	}
	return best
}

func linkParseVxTwitter(
	ctx context.Context,
	client *http.Client,
	body []byte,
	pageURL string,
) []nativeLinkCandidate {
	var payload map[string]any
	if json.Unmarshal(body, &payload) != nil {
		return nil
	}
	title := linkForeignTitle(
		strings.Trim(linkText(payload["user_name"], "")+": "+linkText(payload["text"], ""), ": "),
		"X 视频",
	)
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	if urls, ok := payload["mediaURLs"].([]any); ok {
		for _, raw := range urls {
			address, _ := raw.(string)
			if address == "" || strings.Contains(address, ".m3u8") {
				continue
			}
			candidate := linkForeignCandidate(ctx, client, address, linkTwitterReferer, title, "mp4", pageURL, nativeLinkUserAgent)
			out = linkForeignAppend(seen, out, candidate)
		}
	}
	return out
}

// YouTube

func linkParseYoutubeID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if host == "youtu.be" {
		segments := strings.Split(strings.Trim(parsed.Path, "/"), "/")
		if len(segments) > 0 && linkYoutubeIDPattern.MatchString(segments[0]) {
			return segments[0]
		}
		return ""
	}
	if id := parsed.Query().Get("v"); linkYoutubeIDPattern.MatchString(id) {
		return id
	}
	for _, prefix := range []string{"/shorts/", "/embed/", "/live/", "/v/"} {
		if strings.HasPrefix(parsed.Path, prefix) {
			rest := strings.TrimPrefix(parsed.Path, prefix)
			if index := strings.IndexByte(rest, '/'); index >= 0 {
				rest = rest[:index]
			}
			if linkYoutubeIDPattern.MatchString(rest) {
				return rest
			}
		}
	}
	return ""
}

type linkYoutubeClientProfile struct {
	name     string
	version  string
	clientID string
	agent    string
	context  map[string]any
}

var linkYoutubeClients = []linkYoutubeClientProfile{
	{
		name: "ANDROID", version: "21.26.364", clientID: "3",
		agent: "com.google.android.youtube/21.26.364 (Linux; U; Android 11) gzip",
		context: map[string]any{
			"androidSdkVersion": 30,
			"osName":            "Android",
			"osVersion":         "11",
		},
	},
	{
		name: "IOS", version: "21.26.4", clientID: "5",
		agent: "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
		context: map[string]any{
			"deviceMake":  "Apple",
			"deviceModel": "iPhone16,2",
			"osName":      "iPhone",
			"osVersion":   "18.3.2.22D82",
		},
	},
	{name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER", version: "2.0", clientID: "85", agent: nativeLinkUserAgent},
	{name: "WEB", version: "2.20240726.00.00", clientID: "1", agent: nativeLinkUserAgent},
}

func resolveYoutubeLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	id := linkParseYoutubeID(address)
	if id == "" {
		return nil, errors.New("无法识别 YouTube 视频链接")
	}
	pageURL := "https://www.youtube.com/watch?v=" + id
	var lastReason string
	body, _, err := linkForeignGet(
		ctx, client,
		pageURL+"&bpctr=9999999999&has_verified=1",
		linkYoutubeReferer, nativeLinkUserAgent,
		map[string]string{
			"Accept-Language": "en-US,en;q=0.9",
			"Cookie":          "CONSENT=YES+cb",
		},
		linkForeignJSONLimit,
	)
	visitor := ""
	apiKey := ""
	if err == nil {
		if match := linkYoutubeVisitorRegex.FindSubmatch(body); len(match) > 1 {
			visitor = linkDecodeJSONString(string(match[1]))
		}
		if match := linkYoutubeAPIKeyRegex.FindSubmatch(body); len(match) > 1 {
			apiKey = linkDecodeJSONString(string(match[1]))
		}
		if payload := linkYoutubePlayerPayload(body); payload != nil {
			candidates, reason := linkYoutubeCandidates(ctx, client, payload, id, pageURL)
			if len(candidates) > 0 {
				return candidates, nil
			}
			if reason != "" {
				lastReason = reason
			}
		}
	}
	for _, profile := range linkYoutubeClients {
		for attempt := 0; attempt < 2; attempt++ {
			payload, requestErr := linkYoutubeInnerTube(ctx, client, id, visitor, apiKey, profile)
			if requestErr != nil {
				continue
			}
			candidates, reason := linkYoutubeCandidates(ctx, client, payload, id, pageURL)
			if len(candidates) > 0 {
				return candidates, nil
			}
			if reason != "" {
				lastReason = reason
			}
		}
	}
	if lastReason != "" {
		return nil, errors.New("YouTube 解析失败：" + lastReason)
	}
	return nil, errors.New("YouTube 没有返回可下载的播放地址")
}

func linkYoutubePlayerPayload(body []byte) map[string]any {
	for _, marker := range []string{
		`"ytInitialPlayerResponse":`,
		`ytInitialPlayerResponse =`,
		`ytInitialPlayerResponse=`,
	} {
		raw, ok := linkJSONAssignment(body, marker)
		if !ok {
			continue
		}
		var payload map[string]any
		if json.Unmarshal([]byte(raw), &payload) == nil {
			return payload
		}
	}
	return nil
}

func linkYoutubeInnerTube(
	ctx context.Context,
	client *http.Client,
	id, visitor, apiKey string,
	profile linkYoutubeClientProfile,
) (map[string]any, error) {
	clientContext := map[string]any{
		"clientName":    profile.name,
		"clientVersion": profile.version,
		"hl":            "en",
		"gl":            "US",
	}
	for name, value := range profile.context {
		clientContext[name] = value
	}
	if visitor != "" {
		clientContext["visitorData"] = visitor
	}
	userAgent := profile.agent
	if userAgent == "" {
		userAgent = nativeLinkUserAgent
	}
	payload, _ := json.Marshal(map[string]any{
		"context":        map[string]any{"client": clientContext},
		"videoId":        id,
		"contentCheckOk": true,
		"racyCheckOk":    true,
	})
	endpoint := "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"
	if apiKey != "" {
		endpoint += "&key=" + url.QueryEscape(apiKey)
	}
	headers := map[string]string{
		"Content-Type":             "application/json",
		"Origin":                   "https://www.youtube.com",
		"Accept-Language":          "en-US,en;q=0.9",
		"X-YouTube-Client-Name":    profile.clientID,
		"X-YouTube-Client-Version": profile.version,
	}
	if visitor != "" {
		headers["X-Goog-Visitor-Id"] = visitor
	}
	body, err := linkForeignPost(
		ctx, client, endpoint, linkYoutubeReferer, userAgent,
		headers,
		payload, linkForeignJSONLimit,
	)
	if err != nil {
		return nil, err
	}
	var result map[string]any
	if json.Unmarshal(body, &result) != nil {
		return nil, errors.New("YouTube 接口返回无法解析")
	}
	return result, nil
}

type linkYoutubeFormat struct {
	address string
	mime    string
	height  int64
	bitrate int64
	muxed   bool
}

func linkYoutubeCandidates(
	ctx context.Context,
	client *http.Client,
	payload map[string]any,
	id, pageURL string,
) ([]nativeLinkCandidate, string) {
	details, _ := payload["videoDetails"].(map[string]any)
	title := linkText(details["title"], "")
	author := linkText(details["author"], "")
	if title != "" && author != "" {
		title += " - " + author
	}
	streaming, _ := payload["streamingData"].(map[string]any)
	if streaming == nil {
		reason := ""
		if status, ok := payload["playabilityStatus"].(map[string]any); ok {
			reason = linkText(status["reason"], "")
		}
		if reason == "" {
			reason = "视频不可用或需要登录"
		}
		return nil, reason
	}
	var formats []linkYoutubeFormat
	collect := func(key string, muxed bool) {
		items, _ := streaming[key].([]any)
		for _, raw := range items {
			item, _ := raw.(map[string]any)
			if item == nil {
				continue
			}
			address := linkText(item["url"], "")
			if address == "" {
				continue
			}
			mime := linkText(item["mimeType"], "")
			if !strings.HasPrefix(mime, "video/") {
				continue
			}
			formats = append(formats, linkYoutubeFormat{
				address: address,
				mime:    mime,
				height:  linkInt(item["height"]),
				bitrate: linkInt(item["bitrate"]),
				muxed:   muxed,
			})
		}
	}
	collect("formats", true)
	collect("adaptiveFormats", false)
	hasMuxed := false
	for _, format := range formats {
		if format.muxed {
			hasMuxed = true
			break
		}
	}
	if !hasMuxed {
		if hls := linkText(streaming["hlsManifestUrl"], ""); hls != "" {
			candidate := linkForeignCandidate(
				ctx, client, hls, linkYoutubeReferer,
				linkForeignTitle(title, "YouTube 视频"), "m3u8", pageURL, nativeLinkUserAgent,
			)
			return []nativeLinkCandidate{candidate}, ""
		}
	}
	if len(formats) == 0 {
		return nil, "播放地址需要签名解密，暂时无法解析"
	}
	sort.SliceStable(formats, func(i, j int) bool {
		if formats[i].muxed != formats[j].muxed {
			return formats[i].muxed
		}
		if formats[i].height != formats[j].height {
			return formats[i].height > formats[j].height
		}
		return formats[i].bitrate > formats[j].bitrate
	})
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	for _, format := range formats {
		if len(out) >= 4 {
			break
		}
		if hasMuxed && !format.muxed {
			continue
		}
		ext := "mp4"
		if strings.Contains(format.mime, "webm") {
			ext = "webm"
		}
		formatTitle := linkForeignTitle(title, "YouTube 视频")
		if !format.muxed {
			formatTitle += "（无音轨）"
		}
		candidate := linkForeignCandidate(ctx, client, format.address, linkYoutubeReferer, formatTitle, ext, pageURL, nativeLinkUserAgent)
		out = linkForeignAppend(seen, out, candidate)
	}
	if len(out) == 0 {
		return nil, "没有可用的视频格式"
	}
	return out, ""
}

// TikTok

func linkParseTiktokID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	if match := linkTiktokVideoPattern.FindStringSubmatch(parsed.Path); len(match) > 1 {
		return match[1]
	}
	for _, key := range []string{"item_id", "video_id"} {
		if value := parsed.Query().Get(key); linkTiktokIDPattern.MatchString(value) {
			return value
		}
	}
	return ""
}

func resolveTiktokLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	final := address
	id := linkParseTiktokID(final)
	if id == "" {
		if resolved, err := linkResolveRedirect(ctx, client, address, linkMobileUserAgent); err == nil {
			final = resolved
			id = linkParseTiktokID(final)
		}
	}
	if id == "" {
		return nil, errors.New("无法识别 TikTok 视频链接")
	}
	pageURL := final
	if !strings.Contains(pageURL, "/video/") && !strings.Contains(pageURL, "/photo/") {
		pageURL = "https://www.tiktok.com/@i/video/" + id
	}
	attempts := []struct {
		userAgent string
		address   string
	}{
		{linkMobileUserAgent, pageURL},
		{nativeLinkUserAgent, pageURL},
		{nativeLinkUserAgent, "https://www.tiktok.com/embed/v2/" + id},
		{nativeLinkUserAgent, "https://www.tiktok.com/player/v1/" + id},
	}
	var pageCandidates []nativeLinkCandidate
	for _, attempt := range attempts {
		body, _, err := linkForeignGet(
			ctx, client, attempt.address, linkTiktokReferer, attempt.userAgent,
			map[string]string{"Accept-Language": "en-US,en;q=0.9"}, linkForeignJSONLimit,
		)
		if err != nil {
			continue
		}
		if candidates := linkParseTiktokPage(ctx, client, body, id, address); len(candidates) > 0 {
			if linkForeignAnyReachable(ctx, client, candidates) {
				return candidates, nil
			}
			pageCandidates = candidates
		}
	}
	if candidates := linkTiktokMirror(ctx, client, address, pageURL); len(candidates) > 0 {
		return candidates, nil
	}
	if len(pageCandidates) > 0 {
		return pageCandidates, nil
	}
	return nil, errors.New("TikTok 页面里没有找到可下载的视频")
}

func linkForeignAnyReachable(
	ctx context.Context,
	client *http.Client,
	candidates []nativeLinkCandidate,
) bool {
	for _, candidate := range candidates {
		probe, err := fetchLinkProbeUA(
			ctx, client, candidate.URL, candidate.Referer, candidate.UserAgent, nativeLinkProbeBytes,
		)
		if err != nil {
			continue
		}
		switch linkBodyKind(probe) {
		case "file", "hls":
			return true
		}
	}
	return false
}

func linkTiktokMirror(
	ctx context.Context,
	client *http.Client,
	address, pageURL string,
) []nativeLinkCandidate {
	api := "https://www.tikwm.com/api/?url=" + url.QueryEscape(address)
	body, _, err := linkForeignGet(
		ctx, client, api, linkTiktokReferer, nativeLinkUserAgent, nil, linkForeignJSONLimit,
	)
	if err != nil {
		return nil
	}
	return linkTikwmCandidates(ctx, client, body, pageURL)
}

func linkTikwmCandidates(
	ctx context.Context,
	client *http.Client,
	body []byte,
	pageURL string,
) []nativeLinkCandidate {
	var payload map[string]any
	if json.Unmarshal(body, &payload) != nil {
		return nil
	}
	if linkInt(payload["code"]) != 0 {
		return nil
	}
	data, _ := payload["data"].(map[string]any)
	if data == nil {
		return nil
	}
	title := linkForeignTitle(linkText(data["title"], ""), "TikTok 视频")
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	for _, key := range []string{"hdplay", "play", "wmplay"} {
		media := linkText(data[key], "")
		if media == "" {
			continue
		}
		candidate := linkForeignCandidate(ctx, client, media, linkTiktokReferer, title, "mp4", pageURL, nativeLinkUserAgent)
		out = linkForeignAppend(seen, out, candidate)
		if len(out) >= 3 {
			break
		}
	}
	return out
}

func linkParseTiktokPage(
	ctx context.Context,
	client *http.Client,
	body []byte,
	id, pageURL string,
) []nativeLinkCandidate {
	for _, marker := range []string{"__UNIVERSAL_DATA_FOR_REHYDRATION__", "SIGI_STATE", `"videoDetail"`} {
		raw, ok := linkJSONAssignment(body, marker)
		if !ok {
			continue
		}
		var payload map[string]any
		if json.Unmarshal([]byte(raw), &payload) != nil {
			continue
		}
		if candidates := linkTiktokCandidates(ctx, client, payload, id, pageURL); len(candidates) > 0 {
			return candidates
		}
	}
	return nil
}

func linkTiktokItem(payload map[string]any, id string) map[string]any {
	if detail, ok := payload["videoDetail"].(map[string]any); ok {
		if info, ok := detail["itemInfo"].(map[string]any); ok {
			if item, ok := info["itemStruct"].(map[string]any); ok {
				return item
			}
		}
	}
	if info, ok := payload["itemInfo"].(map[string]any); ok {
		if item, ok := info["itemStruct"].(map[string]any); ok {
			return item
		}
	}
	if scope, ok := payload["__DEFAULT_SCOPE__"].(map[string]any); ok {
		if detail, ok := scope["webapp.video-detail"].(map[string]any); ok {
			if info, ok := detail["itemInfo"].(map[string]any); ok {
				if item, ok := info["itemStruct"].(map[string]any); ok {
					return item
				}
			}
		}
	}
	if items, ok := payload["ItemModule"].(map[string]any); ok {
		if item, ok := items[id].(map[string]any); ok {
			return item
		}
		for _, raw := range items {
			if item, ok := raw.(map[string]any); ok {
				return item
			}
		}
	}
	return nil
}

func linkTiktokCandidates(
	ctx context.Context,
	client *http.Client,
	payload map[string]any,
	id, pageURL string,
) []nativeLinkCandidate {
	item := linkTiktokItem(payload, id)
	if item == nil {
		return nil
	}
	video, _ := item["video"].(map[string]any)
	if video == nil {
		return nil
	}
	title := linkForeignTitle(linkText(item["desc"], ""), "TikTok 视频")
	urls := make([]string, 0, 4)
	add := func(value string) {
		value = strings.TrimSpace(value)
		if !strings.HasPrefix(value, "http") {
			return
		}
		for _, existing := range urls {
			if existing == value {
				return
			}
		}
		urls = append(urls, value)
	}
	add(linkText(video["playAddr"], ""))
	if info, ok := video["bitrateInfo"].([]any); ok {
		type entry struct {
			url     string
			bitrate int64
		}
		var entries []entry
		for _, raw := range info {
			bitrate, _ := raw.(map[string]any)
			if bitrate == nil {
				continue
			}
			playAddr, _ := bitrate["PlayAddr"].(map[string]any)
			if playAddr == nil {
				continue
			}
			if list, ok := playAddr["UrlList"].([]any); ok {
				for _, item := range list {
					if value, ok := item.(string); ok && value != "" {
						entries = append(entries, entry{url: value, bitrate: linkInt(bitrate["Bitrate"])})
					}
				}
			}
		}
		sort.SliceStable(entries, func(i, j int) bool { return entries[i].bitrate > entries[j].bitrate })
		for _, entry := range entries {
			add(entry.url)
		}
	}
	add(linkText(video["downloadAddr"], ""))
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	for _, address := range urls {
		if len(out) >= 3 {
			break
		}
		candidate := linkForeignCandidate(ctx, client, address, linkTiktokReferer, title, "mp4", pageURL, nativeLinkUserAgent)
		out = linkForeignAppend(seen, out, candidate)
	}
	return out
}

// Instagram

func linkParseInstagram(address string) (string, string) {
	parsed, err := url.Parse(address)
	if err != nil {
		return "", ""
	}
	match := linkInstagramCodePattern.FindStringSubmatch(parsed.Path)
	if len(match) < 2 {
		return "", ""
	}
	kind := "p"
	lower := strings.ToLower(parsed.Path)
	if strings.Contains(lower, "/reel/") || strings.Contains(lower, "/reels/") {
		kind = "reel"
	}
	return kind, match[1]
}

func resolveInstagramLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	kind, code := linkParseInstagram(address)
	if code == "" {
		return nil, errors.New("无法识别 Instagram 链接")
	}
	for _, attemptKind := range []string{kind, "p"} {
		embed := fmt.Sprintf("https://www.instagram.com/%s/%s/embed/captioned/", attemptKind, code)
		body, _, err := linkForeignGet(
			ctx, client, embed, linkInstagramReferer, nativeLinkUserAgent,
			map[string]string{"Accept-Language": "en-US,en;q=0.9"}, linkForeignJSONLimit,
		)
		if err != nil {
			continue
		}
		if candidates := linkParseInstagramEmbed(ctx, client, body, address); len(candidates) > 0 {
			return candidates, nil
		}
	}
	api := fmt.Sprintf("https://www.instagram.com/%s/%s/?__a=1&__d=dis", kind, code)
	body, _, err := linkForeignGet(
		ctx, client, api, linkInstagramReferer, linkMobileUserAgent,
		map[string]string{
			"Accept-Language":  "en-US,en;q=0.9",
			"x-ig-app-id":      "936619743392459",
			"x-requested-with": "XMLHttpRequest",
		},
		linkForeignJSONLimit,
	)
	if err == nil {
		if candidates := linkParseInstagramAPI(ctx, client, body, address); len(candidates) > 0 {
			return candidates, nil
		}
	}
	return nil, errors.New("Instagram 内容没有可下载的视频（私密内容或需要登录）")
}

func linkParseInstagramEmbed(
	ctx context.Context,
	client *http.Client,
	body []byte,
	pageURL string,
) []nativeLinkCandidate {
	title := linkForeignTitle(linkHTMLMeta(body, "og:title"), "Instagram 视频")
	urls := make([]string, 0, 4)
	for _, match := range linkInstagramVideoRegex.FindAllSubmatch(body, -1) {
		if len(match) > 1 {
			value := linkDecodeJSONString(string(match[1]))
			if strings.HasPrefix(value, "http") {
				urls = append(urls, value)
			}
		}
	}
	for _, match := range linkInstagramContextJSON.FindAllSubmatch(body, -1) {
		if len(match) < 2 {
			continue
		}
		var contextPayload any
		if json.Unmarshal([]byte(linkDecodeJSONString(string(match[1]))), &contextPayload) == nil {
			var found []string
			linkCollectJSONStrings(contextPayload, "video_url", &found)
			for _, value := range found {
				if strings.HasPrefix(value, "http") {
					urls = append(urls, value)
				}
			}
		}
	}
	if len(urls) == 0 {
		for _, match := range linkHTMLVideoSrcRegex.FindAllSubmatch(body, -1) {
			if len(match) > 1 {
				value := html.UnescapeString(string(match[1]))
				if strings.HasPrefix(value, "http") {
					urls = append(urls, value)
				}
			}
		}
	}
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	for _, address := range urls {
		if len(out) >= 3 {
			break
		}
		candidate := linkForeignCandidate(ctx, client, address, linkInstagramReferer, title, "mp4", pageURL, nativeLinkUserAgent)
		out = linkForeignAppend(seen, out, candidate)
	}
	return out
}

func linkParseInstagramAPI(
	ctx context.Context,
	client *http.Client,
	body []byte,
	pageURL string,
) []nativeLinkCandidate {
	var payload map[string]any
	if json.Unmarshal(body, &payload) != nil {
		return nil
	}
	items, _ := payload["items"].([]any)
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	for _, raw := range items {
		item, _ := raw.(map[string]any)
		if item == nil {
			continue
		}
		title := "Instagram 视频"
		if user, ok := item["user"].(map[string]any); ok {
			if name := linkText(user["username"], ""); name != "" {
				title = "Instagram - " + name
			}
		}
		if caption, ok := item["caption"].(map[string]any); ok {
			if text := linkText(caption["text"], ""); text != "" {
				title = linkForeignTitle(text, title)
			}
		}
		versions, _ := item["video_versions"].([]any)
		sort.SliceStable(versions, func(i, j int) bool {
			left, _ := versions[i].(map[string]any)
			right, _ := versions[j].(map[string]any)
			return linkInt(left["width"]) > linkInt(right["width"])
		})
		for _, rawVersion := range versions {
			version, _ := rawVersion.(map[string]any)
			address := linkText(version["url"], "")
			if address == "" {
				continue
			}
			candidate := linkForeignCandidate(ctx, client, address, linkInstagramReferer, title, "mp4", pageURL, nativeLinkUserAgent)
			out = linkForeignAppend(seen, out, candidate)
			if len(out) >= 3 {
				break
			}
		}
		if len(out) >= 3 {
			break
		}
	}
	return out
}

// Facebook

func resolveFacebookLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	final := address
	if linkHostOf(address) == "fb.watch" {
		if resolved, err := linkResolveRedirect(ctx, client, address, linkMobileUserAgent); err == nil {
			final = resolved
		}
	}
	attempts := []struct {
		userAgent string
		address   string
	}{
		{nativeLinkUserAgent, final},
		{linkMobileUserAgent, final},
	}
	for _, attempt := range attempts {
		body, _, err := linkForeignGet(
			ctx, client, attempt.address, linkFacebookReferer, attempt.userAgent,
			map[string]string{"Accept-Language": "en-US,en;q=0.9"}, linkForeignJSONLimit,
		)
		if err != nil {
			continue
		}
		if candidates := linkParseFacebookPage(ctx, client, body, address); len(candidates) > 0 {
			return candidates, nil
		}
	}
	return nil, errors.New("Facebook 页面里没有找到公开视频地址（可能需要登录）")
}

func linkParseFacebookPage(
	ctx context.Context,
	client *http.Client,
	body []byte,
	pageURL string,
) []nativeLinkCandidate {
	title := linkForeignTitle(linkHTMLMeta(body, "og:title"), "Facebook 视频")
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	for _, pattern := range linkFacebookURLRegexes {
		for _, match := range pattern.FindAllSubmatch(body, -1) {
			if len(match) < 2 {
				continue
			}
			address := linkDecodeJSONString(string(match[1]))
			if !strings.HasPrefix(address, "http") || strings.Contains(address, ".m3u8") {
				continue
			}
			candidate := linkForeignCandidate(ctx, client, address, linkFacebookReferer, title, "mp4", pageURL, nativeLinkUserAgent)
			out = linkForeignAppend(seen, out, candidate)
			if len(out) >= 4 {
				return out
			}
		}
	}
	return out
}

// Reddit

func resolveRedditLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	jarClient := linkRedditClient(client)
	body, final, pageErr := linkForeignGet(
		ctx, jarClient, address, linkRedditReferer, nativeLinkUserAgent, nil, linkForeignJSONLimit,
	)
	if pageErr == nil {
		if solved, ok := linkRedditSolve(ctx, jarClient, body, final); ok {
			body = solved
		}
		if candidates := linkRedditPageCandidates(ctx, client, body, address); len(candidates) > 0 {
			return candidates, nil
		}
	}
	parsed, err := url.Parse(final)
	if err != nil {
		return nil, errors.New("Reddit 链接无效")
	}
	path := strings.TrimRight(parsed.Path, "/")
	if path == "" {
		if pageErr != nil {
			return nil, pageErr
		}
		return nil, errors.New("无法识别 Reddit 帖子链接")
	}
	if !strings.HasSuffix(path, ".json") {
		path += ".json"
	}
	api := "https://www.reddit.com" + path + "?raw_json=1&limit=1"
	apiBody, _, apiErr := linkForeignGet(ctx, client, api, linkRedditReferer, nativeLinkUserAgent, nil, linkForeignJSONLimit)
	if apiErr == nil {
		if candidates := linkRedditJSONCandidates(ctx, client, apiBody, address); len(candidates) > 0 {
			return candidates, nil
		}
	}
	if pageErr != nil {
		return nil, pageErr
	}
	if apiErr != nil {
		return nil, apiErr
	}
	return nil, errors.New("Reddit 帖子没有可下载的视频")
}

func linkRedditClient(client *http.Client) *http.Client {
	jar, err := cookiejar.New(nil)
	if err != nil {
		return client
	}
	return &http.Client{
		Transport:     client.Transport,
		Timeout:       client.Timeout,
		CheckRedirect: client.CheckRedirect,
		Jar:           jar,
	}
}

func linkRedditJSONCandidates(
	ctx context.Context,
	client *http.Client,
	body []byte,
	pageURL string,
) []nativeLinkCandidate {
	var listing []any
	if json.Unmarshal(body, &listing) != nil || len(listing) == 0 {
		return nil
	}
	root, _ := listing[0].(map[string]any)
	data, _ := root["data"].(map[string]any)
	children, _ := data["children"].([]any)
	if len(children) == 0 {
		return nil
	}
	child, _ := children[0].(map[string]any)
	post, _ := child["data"].(map[string]any)
	if post == nil {
		return nil
	}
	if candidates := linkRedditCandidates(ctx, client, post, pageURL); len(candidates) > 0 {
		return candidates
	}
	if crossposts, ok := post["crosspost_parent_list"].([]any); ok {
		for _, raw := range crossposts {
			parent, _ := raw.(map[string]any)
			if parent == nil {
				continue
			}
			if candidates := linkRedditCandidates(ctx, client, parent, pageURL); len(candidates) > 0 {
				return candidates
			}
		}
	}
	return nil
}

func linkRedditSolve(ctx context.Context, client *http.Client, body []byte, final string) ([]byte, bool) {
	token := ""
	for _, pattern := range []*regexp.Regexp{linkRedditJSCTokenRegex, linkRedditJSCTokenAlt} {
		if match := pattern.FindSubmatch(body); len(match) > 1 {
			token = html.UnescapeString(string(match[1]))
			break
		}
	}
	if token == "" {
		return nil, false
	}
	solution := ""
	if match := linkRedditChallengeRegex.FindSubmatch(body); len(match) > 1 {
		solution = string(match[1]) + string(match[1])
	}
	if solution == "" {
		return nil, false
	}
	action := ""
	if match := linkRedditActionRegex.FindSubmatch(body); len(match) > 1 {
		action = html.UnescapeString(string(match[1]))
	}
	if action == "" {
		if resolved, parseErr := url.Parse(final); parseErr == nil {
			action = resolved.Path
		}
	}
	if index := strings.IndexByte(action, '?'); index >= 0 {
		action = action[:index]
	}
	if action == "" || !strings.HasPrefix(action, "/") {
		return nil, false
	}
	target := "https://www.reddit.com" + action + "?solution=" + url.QueryEscape(solution) +
		"&js_challenge=1&jsc_token=" + url.QueryEscape(token) + "&jsc_orig_r="
	solved, _, solveErr := linkForeignGet(
		ctx, client, target, linkRedditReferer, nativeLinkUserAgent, nil, linkForeignJSONLimit,
	)
	if solveErr != nil {
		return nil, false
	}
	return solved, true
}

func linkRedditPageCandidates(
	ctx context.Context,
	client *http.Client,
	body []byte,
	pageURL string,
) []nativeLinkCandidate {
	title := "Reddit 视频"
	if match := linkRedditTitleRegex.FindSubmatch(body); len(match) > 1 {
		title = html.UnescapeString(string(match[1]))
	}
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	for _, match := range linkRedditPlayerRegex.FindAllSubmatch(body, -1) {
		if len(out) >= 4 {
			break
		}
		address := strings.TrimSpace(html.UnescapeString(string(match[1])))
		if !strings.Contains(address, "v.redd.it") || !strings.Contains(address, ".m3u8") {
			continue
		}
		candidate := linkForeignCandidate(ctx, client, address, linkRedditReferer, title, "m3u8", pageURL, nativeLinkUserAgent)
		out = linkForeignAppend(seen, out, candidate)
	}
	for _, match := range linkRedditCMAFRegex.FindAll(body, -1) {
		if len(out) >= 6 {
			break
		}
		candidate := linkForeignCandidate(ctx, client, string(match), linkRedditReferer, title, "mp4", pageURL, nativeLinkUserAgent)
		out = linkForeignAppend(seen, out, candidate)
	}
	return out
}

func linkRedditCandidates(
	ctx context.Context,
	client *http.Client,
	post map[string]any,
	pageURL string,
) []nativeLinkCandidate {
	title := linkForeignTitle(linkText(post["title"], ""), "Reddit 视频")
	var video map[string]any
	for _, holder := range []string{"secure_media", "media"} {
		media, _ := post[holder].(map[string]any)
		if media == nil {
			continue
		}
		if candidate, ok := media["reddit_video"].(map[string]any); ok {
			video = candidate
			break
		}
	}
	if video == nil {
		if preview, ok := post["preview"].(map[string]any); ok {
			if candidate, ok := preview["reddit_video_preview"].(map[string]any); ok {
				video = candidate
			}
		}
	}
	if video == nil {
		return nil
	}
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	if hls := linkText(video["hls_url"], ""); hls != "" {
		candidate := linkForeignCandidate(ctx, client, hls, linkRedditReferer, title, "m3u8", pageURL, nativeLinkUserAgent)
		out = linkForeignAppend(seen, out, candidate)
	}
	if fallback := linkText(video["fallback_url"], ""); fallback != "" {
		candidate := linkForeignCandidate(ctx, client, fallback, linkRedditReferer, title, "mp4", pageURL, nativeLinkUserAgent)
		out = linkForeignAppend(seen, out, candidate)
	}
	return out
}

// Vimeo

func linkParseVimeo(address string) (string, string) {
	parsed, err := url.Parse(address)
	if err != nil {
		return "", ""
	}
	match := linkVimeoIDPattern.FindStringSubmatch(parsed.Path)
	if len(match) < 2 {
		return "", ""
	}
	hash := parsed.Query().Get("h")
	if len(match) > 2 && match[2] != "" {
		hash = match[2]
	}
	return match[1], hash
}

func resolveVimeoLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	id, hash := linkParseVimeo(address)
	if id == "" {
		return nil, errors.New("无法识别 Vimeo 视频链接")
	}
	configURL := "https://player.vimeo.com/video/" + id + "/config"
	if hash != "" {
		configURL += "?h=" + url.QueryEscape(hash)
	}
	body, _, err := linkForeignGet(
		ctx, client, configURL, linkVimeoReferer, nativeLinkUserAgent,
		map[string]string{"Accept-Language": "en-US,en;q=0.9"}, linkForeignJSONLimit,
	)
	if err != nil {
		return nil, err
	}
	var payload map[string]any
	if json.Unmarshal(body, &payload) != nil {
		return nil, errors.New("Vimeo 返回内容无法解析")
	}
	title := "Vimeo 视频"
	if video, ok := payload["video"].(map[string]any); ok {
		if value := linkText(video["title"], ""); value != "" {
			title = linkForeignTitle(value, title)
		}
	}
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	drm := false
	request, _ := payload["request"].(map[string]any)
	files, _ := request["files"].(map[string]any)
	if progressive, ok := files["progressive"].([]any); ok {
		type entry struct {
			url    string
			height int64
		}
		var entries []entry
		for _, raw := range progressive {
			item, _ := raw.(map[string]any)
			if item == nil {
				continue
			}
			address := linkText(item["url"], "")
			if address == "" || strings.Contains(address, ".m3u8") {
				continue
			}
			entries = append(entries, entry{url: address, height: linkInt(item["height"])})
		}
		sort.SliceStable(entries, func(i, j int) bool { return entries[i].height > entries[j].height })
		for _, entry := range entries {
			if len(out) >= 3 {
				break
			}
			candidate := linkForeignCandidate(ctx, client, entry.url, linkVimeoReferer, title, "mp4", address, nativeLinkUserAgent)
			out = linkForeignAppend(seen, out, candidate)
		}
	}
	if len(out) == 0 {
		if hls, ok := files["hls"].(map[string]any); ok {
			for _, link := range linkVimeoCDNURLs(hls["cdns"]) {
				if strings.Contains(link, "/drm/") {
					drm = true
					continue
				}
				candidate := linkForeignCandidate(ctx, client, link, linkVimeoReferer, title, "m3u8", address, nativeLinkUserAgent)
				out = linkForeignAppend(seen, out, candidate)
				break
			}
		}
	}
	if len(out) == 0 {
		if drm {
			return nil, errors.New("Vimeo 视频使用 DRM 加密，暂不支持解析")
		}
		return nil, errors.New("Vimeo 视频没有可用播放地址（可能需要密码或登录）")
	}
	return out, nil
}

func linkVimeoCDNURLs(value any) []string {
	var urls []string
	collect := func(cdn map[string]any) {
		if address := linkText(cdn["url"], ""); address != "" {
			urls = append(urls, address)
		}
	}
	switch cdns := value.(type) {
	case map[string]any:
		for _, raw := range cdns {
			if cdn, ok := raw.(map[string]any); ok {
				collect(cdn)
			}
		}
	case []any:
		for _, raw := range cdns {
			if cdn, ok := raw.(map[string]any); ok {
				collect(cdn)
			}
		}
	}
	return urls
}

// Dailymotion

func linkParseDailymotion(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	if match := linkDailymotionPattern.FindStringSubmatch(parsed.Path); len(match) > 1 {
		return match[1]
	}
	if match := linkDailymotionShort.FindStringSubmatch(parsed.Path); len(match) > 1 {
		return match[1]
	}
	return ""
}

func resolveDailymotionLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	final := address
	if linkHostOf(address) == "dai.ly" {
		if resolved, err := linkResolveRedirect(ctx, client, address, nativeLinkUserAgent); err == nil {
			final = resolved
		}
	}
	id := linkParseDailymotion(final)
	if id == "" {
		return nil, errors.New("无法识别 Dailymotion 视频链接")
	}
	api := "https://www.dailymotion.com/player/metadata/video/" + id
	body, _, err := linkForeignGet(
		ctx, client, api, linkDailymotionReferer, nativeLinkUserAgent,
		map[string]string{"Accept-Language": "en-US,en;q=0.9"}, linkForeignJSONLimit,
	)
	if err != nil {
		return nil, err
	}
	var payload map[string]any
	if json.Unmarshal(body, &payload) != nil {
		return nil, errors.New("Dailymotion 返回内容无法解析")
	}
	title := linkForeignTitle(linkText(payload["title"], ""), "Dailymotion 视频")
	if failure, ok := payload["error"].(map[string]any); ok {
		if message := linkText(failure["message"], ""); message != "" {
			return nil, errors.New("Dailymotion 解析失败：" + message)
		}
	}
	qualities, _ := payload["qualities"].(map[string]any)
	items, _ := qualities["auto"].([]any)
	seen := map[string]bool{}
	var out []nativeLinkCandidate
	for _, raw := range items {
		item, _ := raw.(map[string]any)
		if item == nil {
			continue
		}
		address := linkText(item["url"], "")
		if address == "" {
			continue
		}
		ext := "mp4"
		if strings.Contains(strings.ToLower(address), ".m3u8") {
			ext = "m3u8"
		}
		candidate := linkForeignCandidate(ctx, client, address, linkDailymotionReferer, title, ext, final, nativeLinkUserAgent)
		out = linkForeignAppend(seen, out, candidate)
		if len(out) >= 4 {
			break
		}
	}
	if len(out) == 0 {
		return nil, errors.New("Dailymotion 没有可用播放地址")
	}
	return out, nil
}
