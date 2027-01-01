package core

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"mime"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"os"
	"path"
	"regexp"
	"strings"
	"time"

	xhtml "golang.org/x/net/html"
)

func linkMoveFile(source, target string) error {
	if err := os.Rename(source, target); err == nil {
		return nil
	}
	if err := os.Remove(target); err != nil && !os.IsNotExist(err) {
		return err
	}
	return os.Rename(source, target)
}

const (
	nativeLinkSourceID      = "link"
	nativeLinkProbeBytes    = 512
	nativeLinkPageLimit     = 4 << 20
	nativeLinkPlaylistLimit = 64 << 10
	nativeLinkMaxCandidates = 8
	nativeLinkMaxEmbeds     = 8
	nativeLinkMaxEmbedDepth = 2
	nativeLinkEmbedTimeout  = 6 * time.Second
	nativeLinkUserAgent     = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)

var (
	nativeLinkMediaURLPattern   = regexp.MustCompile(`https?://[^\s"'<>\\()]+?\.(?:m3u8|mpd|mp4|m4v|webm|mkv|mov|flv|ts|m4s|mp3|m4a|aac|flac|wav|opus|ogg)(?:\?[^\s"'<>\\()]*)?`)
	nativeLinkFileKeyPattern    = regexp.MustCompile(`(?i)(?:^|[\s,{])["']?(?:file|src|source|video_url|videoUrl|playUrl|play_url|play_addr|hls|hlsUrl|hls_url|m3u8|manifest|playlist|streamUrl|stream_url|mediaUrl|media_url|sourceUrl|source_url|m3u8Url|m3u8_url|mp4Url|mp4_url|dash|mp4)["']?\s*:\s*["']([^"']+)["']`)
	nativeLinkVideoJSRegex      = regexp.MustCompile(`(?s)\bvideojs\s*\(.+?\.src\s*\(\s*(\[.+?\]|\{.+?\})\s*\)\s*;`)
	nativeLinkFlashvarsRegex    = regexp.MustCompile(`flashvars:\s*['"][^'"]*?file=(https?://[^'"&]+)`)
	nativeLinkParamRegex        = regexp.MustCompile(`[^A-Za-z0-9](?:file|source)=(https?://[^'"&\s]+)`)
	nativeLinkRefreshPattern    = regexp.MustCompile(`(?i)^\s*\d*\s*;\s*url\s*=\s*['"]?([^'";\s]+)`)
	nativeLinkShareURLPattern   = regexp.MustCompile(`https?://[^\s"'<>，。；！？、【】《》\x{4e00}-\x{9fff}]+`)
	nativeLinkPlayerCallPattern = regexp.MustCompile(
		`(?is)(?:\b(?:loadSource|setSource|setSrc)\s*\(|\b(?:player|video|media)\s*\.\s*load\s*\()\s*["']((?:\\.|[^"'\\])+)["']`,
	)
	nativeLinkPlayerAssignmentPattern = regexp.MustCompile(
		`(?is)(?:\b(?:video|player|source|media|hls|stream)\s*\.\s*(?:src|url|file)|(?:\b(?:videoUrl|video_url|mediaUrl|media_url|sourceUrl|source_url|streamUrl|stream_url|m3u8Url|m3u8_url|mp4Url|mp4_url)|["'](?:videoUrl|video_url|mediaUrl|media_url|sourceUrl|source_url|streamUrl|stream_url|m3u8Url|m3u8_url|mp4Url|mp4_url)["']))\s*(?:=|:)\s*["']((?:\\.|[^"'\\])+)["']`,
	)
	nativeLinkNestedVideoURLPattern = regexp.MustCompile(
		`(?is)(?:\b(?:video|media|source|stream)|["'](?:video|media|source|stream)["'])\s*:\s*\{[^{}]{0,512}?(?:\burl|["']url["'])\s*:\s*["']((?:\\.|[^"'\\])+)["']`,
	)
	nativeLinkPlayerConfigURLPattern = regexp.MustCompile(
		`(?is)\b(?:Artplayer|XgPlayer|XGPlayer)\s*\([^)]{0,1000}?(?:\burl|["']url["'])\s*:\s*["']((?:\\.|[^"'\\])+)["']`,
	)
	nativeLinkAttributeSourcePattern = regexp.MustCompile(
		`(?is)\b(?:setAttribute|setAttributeNS)\s*\(\s*["'](?:src|data-src|data-url)["']\s*,\s*["']((?:\\.|[^"'\\])+)["']`,
	)
)

var nativeLinkMediaExtensions = map[string]string{
	".mp4": "mp4", ".m4v": "m4v", ".mov": "mov", ".mkv": "mkv", ".webm": "webm",
	".avi": "avi", ".flv": "flv", ".wmv": "wmv", ".ts": "ts", ".m2ts": "m2ts",
	".mpg": "mpg", ".mpeg": "mpeg", ".3gp": "3gp", ".m4s": "m4s", ".ogv": "ogv",
	".mp3": "mp3", ".m4a": "m4a", ".aac": "aac", ".flac": "flac", ".wav": "wav",
	".opus": "opus", ".ogg": "ogg", ".m3u8": "m3u8",
}

var nativeLinkContentTypeExtensions = map[string]string{
	"video/mp4": "mp4", "video/webm": "webm", "video/quicktime": "mov", "video/x-matroska": "mkv",
	"video/x-m4v": "m4v", "video/x-flv": "flv", "video/x-msvideo": "avi", "video/x-ms-wmv": "wmv",
	"video/mpeg": "mpeg", "video/mp2t": "ts", "video/3gpp": "3gp", "video/ogg": "ogv",
	"audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/aac": "aac", "audio/flac": "flac",
	"audio/wav": "wav", "audio/x-wav": "wav", "audio/ogg": "ogg", "audio/opus": "opus",
	"audio/webm": "webm", "application/ogg": "ogg", "application/x-mpegurl": "m3u8",
	"application/vnd.apple.mpegurl": "m3u8", "audio/x-mpegurl": "m3u8", "audio/mpegurl": "m3u8",
}

type nativeLinkMedia struct {
	URL      string `json:"url"`
	Referer  string `json:"referer,omitempty"`
	Title    string `json:"title,omitempty"`
	FileName string `json:"fileName,omitempty"`
	Kind     string `json:"kind,omitempty"`
}

func (link *nativeLinkMedia) media() ProviderMedia {
	return ProviderMedia{
		URL:         link.URL,
		Referer:     link.Referer,
		Credentials: &MediaCredentials{UserAgent: nativeLinkUserAgent, Referer: link.Referer},
	}
}

type nativeLinkCandidate struct {
	URL       string `json:"url"`
	Kind      string `json:"kind"`
	Title     string `json:"title"`
	FileName  string `json:"fileName"`
	Ext       string `json:"ext"`
	Size      int64  `json:"size"`
	Page      string `json:"page,omitempty"`
	Referer   string `json:"referer,omitempty"`
	UserAgent string `json:"userAgent,omitempty"`
	Live      bool   `json:"live,omitempty"`
}

func (candidate nativeLinkCandidate) media() nativeLinkMedia {
	return nativeLinkMedia{
		URL:      candidate.URL,
		Referer:  candidate.Referer,
		Title:    candidate.Title,
		FileName: candidate.FileName,
		Kind:     candidate.Kind,
	}
}

type nativeLinkProbe struct {
	Address     string
	FinalURL    string
	Status      int
	ContentType string
	Disposition string
	Total       int64
	Head        []byte
	Body        []byte
}

func normalizeLinkURL(raw string) (string, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "", errors.New("请输入下载链接")
	}
	if match := nativeLinkShareURLPattern.FindString(trimmed); match != "" {
		trimmed = strings.TrimRight(match, ".,;:!?)]}>")
	} else if !strings.Contains(trimmed, "://") {
		trimmed = "https://" + strings.TrimLeft(trimmed, "/")
	}
	if !IsProviderHTTPMediaURL(trimmed) {
		return "", errors.New("链接格式无效，仅支持 http/https 地址")
	}
	parsed, err := url.Parse(trimmed)
	if err != nil {
		return "", errors.New("链接格式无效，仅支持 http/https 地址")
	}
	return parsed.String(), nil
}

func (engine *nativeEngine) linkClient() *http.Client {
	client := *engine.downloader.client
	client.Timeout = 20 * time.Second
	return &client
}

func fetchLinkProbe(ctx context.Context, client *http.Client, address, referer string, limit int) (*nativeLinkProbe, error) {
	return fetchLinkProbeUA(ctx, client, address, referer, nativeLinkUserAgent, limit)
}

func fetchLinkProbeUA(ctx context.Context, client *http.Client, address, referer, userAgent string, limit int) (*nativeLinkProbe, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, errors.New("链接格式无效，仅支持 http/https 地址")
	}
	request.Header.Set("User-Agent", userAgent)
	request.Header.Set("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")
	request.Header.Set("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.8")
	request.Header.Set("Accept-Encoding", "identity")
	if referer != "" {
		request.Header.Set("Referer", referer)
	}
	if limit <= nativeLinkProbeBytes {
		request.Header.Set("Range", fmt.Sprintf("bytes=0-%d", nativeLinkProbeBytes-1))
	}
	response, err := client.Do(request)
	if err != nil {
		return nil, fmt.Errorf("链接无法访问：%w", PublicError(err))
	}
	defer response.Body.Close()
	if response.StatusCode >= 400 {
		return nil, fmt.Errorf("链接返回 HTTP %d", response.StatusCode)
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && !strings.EqualFold(encoding, "identity") {
		return nil, errors.New("链接返回了压缩响应，无法安全解析")
	}
	final := address
	if response.Request != nil && response.Request.URL != nil {
		final = response.Request.URL.String()
	}
	contentType := strings.ToLower(strings.TrimSpace(strings.Split(response.Header.Get("Content-Type"), ";")[0]))
	var body []byte
	if limit <= nativeLinkProbeBytes {
		// 有些站点忽略 Range，直接返回完整 HTML。只读 512 字节无法判断
		// 页面内容，这里先嗅探响应类型：HTML 继续读到页面上限，媒体文件
		// 只保留头部，避免把大文件整段读入内存。
		head := make([]byte, nativeLinkProbeBytes)
		count, readErr := io.ReadFull(response.Body, head)
		if readErr != nil && !errors.Is(readErr, io.ErrUnexpectedEOF) && !errors.Is(readErr, io.EOF) {
			return nil, fmt.Errorf("链接读取失败：%w", PublicError(readErr))
		}
		head = head[:count]
		body = head
		probe := &nativeLinkProbe{
			Address:     address,
			FinalURL:    final,
			Status:      response.StatusCode,
			ContentType: contentType,
			Disposition: response.Header.Get("Content-Disposition"),
			Head:        head,
			Body:        body,
			Total:       linkContentTotal(response),
		}
		if strings.Contains(contentType, "text/html") || linkLooksLikeHTML(head) {
			if response.StatusCode == http.StatusPartialContent || response.Header.Get("Content-Range") != "" {
				return fetchLinkProbeUA(ctx, client, address, referer, userAgent, nativeLinkPageLimit)
			}
			rest, restErr := io.ReadAll(io.LimitReader(response.Body, int64(nativeLinkPageLimit-len(head))+1))
			if restErr != nil {
				return nil, fmt.Errorf("链接读取失败：%w", PublicError(restErr))
			}
			if len(head)+len(rest) > nativeLinkPageLimit {
				return nil, errors.New("链接内容过大，无法解析")
			}
			probe.Body = append(head, rest...)
		}
		return probe, nil
	}
	var readErr error
	body, readErr = io.ReadAll(io.LimitReader(response.Body, int64(limit)+1))
	if readErr != nil {
		return nil, fmt.Errorf("链接读取失败：%w", PublicError(readErr))
	}
	if len(body) > limit {
		return nil, errors.New("链接内容过大，无法解析")
	}
	probe := &nativeLinkProbe{
		Address:     address,
		FinalURL:    final,
		Status:      response.StatusCode,
		ContentType: contentType,
		Disposition: response.Header.Get("Content-Disposition"),
		Head:        body[:min(len(body), nativeLinkProbeBytes)],
		Body:        body,
	}
	return probe, nil
}

func linkContentTotal(response *http.Response) int64 {
	if value := response.Header.Get("Content-Range"); value != "" {
		if _, _, total, ok := nativeDownloadRange(value); ok && total > 0 {
			return total
		}
	}
	if response.ContentLength > 0 {
		return response.ContentLength
	}
	return 0
}

func linkBodyKind(probe *nativeLinkProbe) string {
	head := bytes.TrimPrefix(probe.Head, []byte("\xef\xbb\xbf"))
	trimmed := bytes.TrimLeft(head, " \t\r\n")
	if strings.HasPrefix(probe.ContentType, "image/") || linkLooksLikeImage(trimmed) {
		return "image"
	}
	if bytes.HasPrefix(trimmed, []byte("#EXTM3U")) {
		return "hls"
	}
	if strings.Contains(probe.ContentType, "mpegurl") {
		return "hls"
	}
	if strings.Contains(probe.ContentType, "dash+xml") || linkXMLRoot(trimmed) == "MPD" {
		return "dash"
	}
	if strings.Contains(probe.ContentType, "text/html") || bytes.HasPrefix(trimmed, []byte("<")) && linkLooksLikeHTML(trimmed) {
		return "html"
	}
	if _, ok := nativeLinkContentTypeExtensions[probe.ContentType]; ok {
		return "file"
	}
	if strings.HasPrefix(probe.ContentType, "video/") || strings.HasPrefix(probe.ContentType, "audio/") {
		return "file"
	}
	if len(trimmed) > 0 && !linkLooksLikeText(trimmed) {
		return "file"
	}
	return "unknown"
}

func linkLooksLikeImage(head []byte) bool {
	if len(head) >= 3 && head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF {
		return true
	}
	if bytes.HasPrefix(head, []byte("\x89PNG\r\n\x1a\n")) {
		return true
	}
	if bytes.HasPrefix(head, []byte("GIF87a")) || bytes.HasPrefix(head, []byte("GIF89a")) {
		return true
	}
	if len(head) >= 12 && bytes.HasPrefix(head, []byte("RIFF")) && bytes.Equal(head[8:12], []byte("WEBP")) {
		return true
	}
	if bytes.HasPrefix(head, []byte("BM")) {
		return true
	}
	if len(head) >= 12 && bytes.Equal(head[4:8], []byte("ftyp")) {
		return bytes.Equal(head[8:12], []byte("avif")) || bytes.Equal(head[8:12], []byte("avis"))
	}
	return false
}

func linkLooksLikeImageURL(reference string) bool {
	parsed, err := url.Parse(reference)
	if err != nil {
		return false
	}
	switch strings.ToLower(path.Ext(parsed.Path)) {
	case ".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp", ".svg", ".ico", ".avif", ".heic", ".tiff", ".jfif":
		return true
	}
	return false
}

func linkLooksLikeHTML(head []byte) bool {
	lowered := bytes.ToLower(head)
	for _, marker := range [][]byte{[]byte("<!doctype html"), []byte("<html"), []byte("<head"), []byte("<body"), []byte("<video"), []byte("<iframe"), []byte("<embed"), []byte("<meta"), []byte("<script")} {
		if bytes.Contains(lowered, marker) {
			return true
		}
	}
	return false
}

func linkLooksLikeText(head []byte) bool {
	for _, value := range head {
		if value == 0 {
			return false
		}
	}
	return true
}

func linkXMLRoot(head []byte) string {
	text := string(head)
	for {
		start := strings.Index(text, "<")
		if start < 0 {
			return ""
		}
		text = text[start+1:]
		if text == "" {
			return ""
		}
		if text[0] == '?' || text[0] == '!' {
			end := strings.Index(text, ">")
			if end < 0 {
				return ""
			}
			text = text[end+1:]
			continue
		}
		end := strings.IndexAny(text, " \t\r\n>/")
		if end < 0 {
			return ""
		}
		name := text[:end]
		if colon := strings.LastIndex(name, ":"); colon >= 0 {
			name = name[colon+1:]
		}
		return name
	}
}

func linkMediaExtension(raw string) string {
	parsed, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	return strings.ToLower(path.Ext(parsed.Path))
}

func linkFileName(raw, disposition, title, ext string) string {
	if _, params, err := mime.ParseMediaType(disposition); err == nil {
		if name := strings.TrimSpace(params["filename*"]); name != "" {
			if index := strings.LastIndex(name, "''"); index >= 0 {
				name = name[index+2:]
			}
			if decoded, decodeErr := url.QueryUnescape(name); decodeErr == nil && decoded != "" {
				return sanitizeLinkFileName(decoded, ext)
			}
		}
		if name := strings.TrimSpace(params["filename"]); name != "" {
			return sanitizeLinkFileName(name, ext)
		}
	}
	if parsed, err := url.Parse(raw); err == nil {
		if base := path.Base(parsed.Path); base != "" && base != "/" && base != "." && strings.Contains(base, ".") {
			return sanitizeLinkFileName(base, ext)
		}
	}
	return sanitizeLinkFileName(title, ext)
}

func sanitizeLinkFileName(name, ext string) string {
	cleaned := strings.Map(func(r rune) rune {
		switch r {
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|', 0:
			return '_'
		}
		if r < 0x20 {
			return '_'
		}
		return r
	}, strings.TrimSpace(name))
	cleaned = strings.Trim(cleaned, ". ")
	if cleaned == "" {
		cleaned = "media"
	}
	if ext != "" && !strings.EqualFold(path.Ext(cleaned), "."+ext) {
		cleaned += "." + ext
	}
	if len([]rune(cleaned)) > 120 {
		cleaned = string([]rune(cleaned)[:120])
	}
	return cleaned
}

func linkResolveReference(base, reference string) string {
	cleaned := strings.TrimSpace(html.UnescapeString(reference))
	cleaned = strings.ReplaceAll(cleaned, `\/`, "/")
	if cleaned == "" || strings.HasPrefix(cleaned, "data:") || strings.HasPrefix(cleaned, "blob:") || strings.HasPrefix(cleaned, "javascript:") {
		return ""
	}
	parsed, err := url.Parse(cleaned)
	if err != nil {
		return ""
	}
	baseURL, err := url.Parse(base)
	if err != nil {
		return ""
	}
	resolved := baseURL.ResolveReference(parsed).String()
	if !IsProviderHTTPMediaURL(resolved) {
		return ""
	}
	return resolved
}

type nativeLinkPage struct {
	title     string
	base      string
	ordered   []string
	embeds    []string
	refresh   string
	ogType    string
	scripts   []nativeLinkScript
	seen      map[string]bool
	embedSeen map[string]bool
}

type nativeLinkScript struct {
	kind string
	text []byte
}

func newNativeLinkPage() *nativeLinkPage {
	return &nativeLinkPage{seen: map[string]bool{}, embedSeen: map[string]bool{}}
}

func (page *nativeLinkPage) add(reference string, front bool) {
	if reference == "" || page.seen[reference] {
		return
	}
	page.seen[reference] = true
	if front {
		page.ordered = append([]string{reference}, page.ordered...)
		return
	}
	page.ordered = append(page.ordered, reference)
}

func (page *nativeLinkPage) addEmbed(reference string) {
	if reference == "" || page.embedSeen[reference] {
		return
	}
	page.embedSeen[reference] = true
	page.embeds = append(page.embeds, reference)
}

func (page *nativeLinkPage) addSetupSources(text string) {
	var payload any
	if json.Unmarshal([]byte(strings.TrimSpace(html.UnescapeString(text))), &payload) != nil {
		return
	}
	page.collectSources(payload)
}

func (page *nativeLinkPage) collectSources(value any) {
	switch node := value.(type) {
	case map[string]any:
		for _, key := range []string{
			"src", "sources", "playlist", "file", "sourcesList", "url",
			"videoUrl", "video_url", "mediaUrl", "media_url",
			"sourceUrl", "source_url", "playUrl", "play_url",
			"streamUrl", "stream_url",
		} {
			if nested, ok := node[key]; ok {
				page.collectSources(nested)
			}
		}
	case []any:
		for _, item := range node {
			page.collectSources(item)
		}
	case string:
		if linkLooksLikeReference(node) {
			page.add(node, true)
		}
	}
}

func linkLooksLikeReference(value string) bool {
	value = strings.TrimSpace(strings.ReplaceAll(value, `\/`, "/"))
	return strings.Contains(value, "/") || nativeLinkMediaExtensions[linkMediaExtension(value)] != ""
}

func parseLinkPage(body []byte) *nativeLinkPage {
	page := newNativeLinkPage()
	tokenizer := xhtml.NewTokenizer(bytes.NewReader(body))
	var current *nativeLinkScript
	inTitle := false
	var title strings.Builder
	for {
		switch tokenizer.Next() {
		case xhtml.ErrorToken:
			if current != nil {
				page.scripts = append(page.scripts, *current)
			}
			return page
		case xhtml.StartTagToken, xhtml.SelfClosingTagToken:
			token := tokenizer.Token()
			name := strings.ToLower(token.Data)
			attributes := map[string]string{}
			for _, attribute := range token.Attr {
				attributes[strings.ToLower(attribute.Key)] = strings.TrimSpace(attribute.Val)
			}
			switch name {
			case "title":
				inTitle = true
			case "base":
				if page.base == "" {
					page.base = attributes["href"]
				}
			case "video", "audio", "source", "amp-video", "amp-audio", "dl8-video", "dl8-live-video":
				for _, key := range []string{
					"src", "data-src", "data-video-src", "data-source", "data-url",
					"data-file", "data-play", "data-play-url", "data-video",
					"data-video-url", "data-source-url", "data-m3u8", "data-hls",
					"data-hls-url", "data-mp4", "data-mp4-url", "data-playurl",
					"data-dash", "data-stream",
				} {
					if value := attributes[key]; value != "" {
						page.add(value, true)
						break
					}
				}
			case "embed", "iframe":
				for _, key := range []string{"data-src", "data-lazy-src", "src"} {
					page.addEmbed(attributes[key])
				}
			case "meta":
				key := strings.ToLower(attributes["property"])
				if key == "" {
					key = strings.ToLower(attributes["name"])
				}
				content := attributes["content"]
				switch key {
				case "og:title", "twitter:title":
					if page.title == "" {
						page.title = content
					}
				case "og:video:type":
					page.ogType = strings.ToLower(content)
				case "og:video:secure_url", "og:video", "og:video:url", "og:audio", "og:audio:secure_url":
					if !strings.Contains(page.ogType, "shockwave-flash") {
						page.add(content, false)
					}
				case "twitter:player:stream":
					page.add(content, false)
				case "twitter:player":
					page.addEmbed(content)
				}
				if strings.EqualFold(attributes["http-equiv"], "refresh") {
					if match := nativeLinkRefreshPattern.FindStringSubmatch(content); len(match) == 2 {
						page.refresh = match[1]
					}
				}
			case "script":
				kind := strings.ToLower(attributes["type"])
				current = &nativeLinkScript{kind: kind}
			}
			if setup := attributes["data-setup"]; setup != "" {
				page.addSetupSources(setup)
			}
		case xhtml.EndTagToken:
			token := tokenizer.Token()
			switch strings.ToLower(token.Data) {
			case "title":
				inTitle = false
				if page.title == "" {
					page.title = strings.TrimSpace(title.String())
				}
			case "script":
				if current != nil {
					page.scripts = append(page.scripts, *current)
					current = nil
				}
			}
		case xhtml.TextToken:
			text := tokenizer.Text()
			if inTitle {
				title.Write(text)
			}
			if current != nil {
				current.text = append(current.text, text...)
			}
		}
	}
}

func (page *nativeLinkPage) collectScripts(base string) {
	for _, script := range page.scripts {
		text := string(script.text)
		if strings.Contains(script.kind, "ld+json") {
			var payload any
			if json.Unmarshal([]byte(strings.TrimSpace(text)), &payload) == nil {
				page.addJSONLD(payload, base)
			}
			continue
		}
		page.collectPlayerSources(text, base)
		normalized := strings.ReplaceAll(text, `\/`, "/")
		for _, match := range nativeLinkVideoJSRegex.FindAllStringSubmatch(text, -1) {
			if len(match) > 1 {
				page.addSetupSources(match[1])
			}
		}
		for _, match := range nativeLinkFileKeyPattern.FindAllStringSubmatch(normalized, -1) {
			if linkLooksLikeReference(match[1]) {
				value := html.UnescapeString(linkDecodeJSONString(match[1]))
				page.add(linkResolveReference(base, value), false)
			}
		}
		for _, match := range nativeLinkMediaURLPattern.FindAllString(normalized, -1) {
			page.add(linkResolveReference(base, match), false)
		}
		for _, match := range nativeLinkFlashvarsRegex.FindAllStringSubmatch(normalized, -1) {
			if len(match) > 1 {
				page.add(linkResolveReference(base, match[1]), false)
			}
		}
		for _, match := range nativeLinkParamRegex.FindAllStringSubmatch(normalized, -1) {
			if len(match) > 1 && linkMediaExtension(match[1]) != "" {
				page.add(linkResolveReference(base, match[1]), false)
			}
		}
	}
}

func (page *nativeLinkPage) collectPlayerSources(text, base string) {
	add := func(raw string) {
		value := html.UnescapeString(linkDecodeJSONString(strings.TrimSpace(raw)))
		page.add(linkResolveReference(base, value), false)
	}
	for _, pattern := range []*regexp.Regexp{
		nativeLinkPlayerCallPattern,
		nativeLinkPlayerAssignmentPattern,
		nativeLinkNestedVideoURLPattern,
		nativeLinkPlayerConfigURLPattern,
		nativeLinkAttributeSourcePattern,
	} {
		for _, match := range pattern.FindAllStringSubmatch(text, -1) {
			if len(match) > 1 {
				add(match[1])
			}
		}
	}
}

func linkChallengePage(body []byte) bool {
	page := strings.ToLower(string(body[:min(len(body), 64<<10)]))
	if !strings.HasPrefix(strings.TrimSpace(page), "<") {
		return false
	}
	for _, marker := range []string{
		"_cf_chl_opt", "<title>just a moment", "attention required! | cloudflare",
		"cf-chl-bypass", "enable javascript and cookies to continue",
		"datadome", "ddos-guard", "px-captcha", "verify you are human",
		"人机验证", "访问验证",
	} {
		if strings.Contains(page, marker) {
			return true
		}
	}
	return false
}

func linkSessionClient(client *http.Client) *http.Client {
	session := *client
	if session.Jar == nil {
		if jar, err := cookiejar.New(nil); err == nil {
			session.Jar = jar
		}
	}
	return &session
}

func linkCollectMaccms(body []byte, page *nativeLinkPage, base string) {
	for _, marker := range []string{"player_aaaa", "mac_player", "player_data"} {
		raw, ok := linkJSONAssignment(body, marker)
		if !ok {
			continue
		}
		var payload map[string]any
		if json.Unmarshal([]byte(strings.ReplaceAll(raw, `\/`, "/")), &payload) != nil {
			continue
		}
		rawURL := linkText(payload["url"], "")
		if rawURL == "" {
			continue
		}
		// maccms 的 encrypt：0 明文、1 URL 编码、2 base64(URL 编码)。
		// 这里把几种组合都解一遍，取第一个能落成 http(s) 地址的结果。
		seen := map[string]bool{}
		candidates := make([]string, 0, 8)
		add := func(value string) {
			value = strings.TrimSpace(value)
			if value == "" || seen[value] {
				return
			}
			seen[value] = true
			candidates = append(candidates, value)
		}
		add(rawURL)
		if decoded, err := url.QueryUnescape(rawURL); err == nil {
			add(decoded)
		}
		for _, encoding := range []*base64.Encoding{
			base64.StdEncoding,
			base64.RawStdEncoding,
			base64.URLEncoding,
			base64.RawURLEncoding,
		} {
			if decoded, err := encoding.DecodeString(rawURL); err == nil {
				add(string(decoded))
			}
		}
		initial := len(candidates)
		for index := 0; index < initial; index++ {
			if decoded, err := url.QueryUnescape(candidates[index]); err == nil {
				add(decoded)
			}
		}
		for _, candidate := range candidates {
			candidate = strings.ReplaceAll(strings.TrimSpace(html.UnescapeString(candidate)), `\/`, "/")
			lowered := strings.ToLower(candidate)
			if strings.HasPrefix(lowered, "http://") || strings.HasPrefix(lowered, "https://") {
				page.add(linkResolveReference(base, candidate), true)
				break
			}
		}
	}
}

func (page *nativeLinkPage) addJSONLD(payload any, base string) {
	switch value := payload.(type) {
	case map[string]any:
		if linkJSONLDIsVideo(value["@type"]) {
			page.add(linkResolveReference(base, linkText(value["contentUrl"], "")), true)
			page.addEmbed(linkResolveReference(base, linkText(value["embedUrl"], "")))
		}
		for _, key := range []string{"@graph", "video", "subjectOf", "associatedMedia"} {
			if nested, ok := value[key]; ok {
				page.addJSONLD(nested, base)
			}
		}
	case []any:
		for _, item := range value {
			page.addJSONLD(item, base)
		}
	}
}

func linkJSONLDIsVideo(raw any) bool {
	switch kind := raw.(type) {
	case string:
		return linkJSONLDVideoType(kind)
	case []any:
		for _, item := range kind {
			if linkJSONLDVideoType(linkText(item, "")) {
				return true
			}
		}
	}
	return false
}

func linkJSONLDVideoType(value string) bool {
	kind := strings.ToLower(strings.TrimSpace(value))
	kind = strings.TrimPrefix(kind, "https://schema.org/")
	kind = strings.TrimPrefix(kind, "http://schema.org/")
	switch kind {
	case "videoobject", "movie", "clip", "mediaobject", "tvclip", "episode", "video":
		return true
	}
	return false
}

func resolveLinkCandidates(ctx context.Context, client *http.Client, raw string) ([]nativeLinkCandidate, error) {
	address, err := normalizeLinkURL(raw)
	if err != nil {
		return nil, err
	}
	if candidates, handled, siteErr := resolveLinkSite(ctx, client, address); handled {
		if siteErr != nil {
			return nil, siteErr
		}
		if len(candidates) > 0 {
			return candidates, nil
		}
	}
	if candidates, _, platformErr := resolveLinkPlatform(ctx, client, address); platformErr != nil {
		return nil, platformErr
	} else if len(candidates) > 0 {
		return candidates, nil
	}
	session := linkSessionClient(client)
	probe, err := fetchLinkProbe(ctx, session, address, "", nativeLinkProbeBytes)
	if err != nil {
		// 详情页路径可能与站点实际路由不一致（返回 404），但苹果 CMS 接口仍可用。
		if fallback, maccmsErr := resolveMaccmsAPI(ctx, client, address, ""); maccmsErr == nil && len(fallback) > 0 {
			return fallback, nil
		}
		return nil, err
	}
	switch linkBodyKind(probe) {
	case "file", "hls":
		candidate, ok := linkCandidateFromProbe(ctx, client, probe, "", "")
		if !ok {
			return nil, errors.New("链接不是可下载的媒体文件")
		}
		return []nativeLinkCandidate{candidate}, nil
	case "dash":
		return nil, errors.New("暂不支持 DASH 清单，请提供 mp4 或 m3u8 链接")
	case "image":
		return nil, errors.New("链接是图片，不是可下载的媒体文件")
	case "html":
		if linkChallengePage(probe.Body) {
			session = linkSessionClient(client)
			retry, retryErr := fetchLinkProbeUA(ctx, session, address, "", linkMobileUserAgent, nativeLinkPageLimit)
			if retryErr != nil || linkBodyKind(retry) != "html" || linkChallengePage(retry.Body) {
				return nil, errors.New("站点要求完成人机验证，请在浏览器完成验证后重试")
			}
			probe = retry
		}
		return resolveLinkPageCandidates(ctx, session, probe)
	default:
		if ext := linkMediaExtension(probe.FinalURL); nativeLinkMediaExtensions[ext] != "" {
			candidate, ok := linkCandidateFromProbe(ctx, client, probe, "", "")
			if ok {
				return []nativeLinkCandidate{candidate}, nil
			}
		}
		return nil, errors.New("链接不是可下载的媒体文件，也没有找到页面内的视频地址")
	}
}

func resolveLinkPageCandidates(ctx context.Context, client *http.Client, probe *nativeLinkProbe) ([]nativeLinkCandidate, error) {
	search := nativeLinkPageSearch{
		client:          client,
		visited:         make(map[string]bool),
		remainingEmbeds: nativeLinkMaxEmbeds,
	}
	search.visit(probe.Address)
	search.visit(probe.FinalURL)
	return search.resolvePage(ctx, probe, "", 0)
}

type nativeLinkPageSearch struct {
	client          *http.Client
	visited         map[string]bool
	remainingEmbeds int
}

func (search *nativeLinkPageSearch) visit(address string) bool {
	key, _, _ := strings.Cut(address, "#")
	if key == "" || search.visited[key] {
		return false
	}
	search.visited[key] = true
	return true
}

func (search *nativeLinkPageSearch) visitRedirect(probe *nativeLinkProbe) bool {
	address, _, _ := strings.Cut(probe.Address, "#")
	final, _, _ := strings.Cut(probe.FinalURL, "#")
	return final == address || search.visit(final)
}

func (search *nativeLinkPageSearch) resolvePage(ctx context.Context, probe *nativeLinkProbe, parentTitle string, depth int) ([]nativeLinkCandidate, error) {
	client := search.client
	page := parseLinkPage(probe.Body)
	if page.refresh != "" {
		if target := linkResolveReference(probe.FinalURL, page.refresh); search.visit(target) {
			refreshed, err := fetchLinkProbe(ctx, client, target, probe.FinalURL, nativeLinkPageLimit)
			if err == nil && search.visitRedirect(refreshed) && linkBodyKind(refreshed) == "html" {
				probe = refreshed
				page = parseLinkPage(probe.Body)
			}
		}
	}
	if linkChallengePage(probe.Body) {
		return nil, errors.New("站点要求完成人机验证，请在浏览器完成验证后重试")
	}
	title := page.title
	if title == "" {
		title = parentTitle
	}
	base := linkResolveReference(probe.FinalURL, page.base)
	if base == "" {
		base = probe.FinalURL
	}
	page.collectScripts(base)
	linkCollectMaccms(probe.Body, page, base)
	resolved := make([]string, 0, len(page.ordered))
	seen := map[string]bool{}
	for _, reference := range page.ordered {
		reference = linkResolveReference(base, reference)
		if reference == "" || seen[reference] {
			continue
		}
		seen[reference] = true
		resolved = append(resolved, reference)
	}
	for _, match := range nativeLinkMediaURLPattern.FindAllString(strings.ReplaceAll(string(probe.Body), `\/`, "/"), -1) {
		if reference := linkResolveReference(base, match); reference != "" && !seen[reference] {
			seen[reference] = true
			resolved = append(resolved, reference)
		}
	}
	candidates := make([]nativeLinkCandidate, 0, len(resolved))
	for _, reference := range resolved {
		if ctx.Err() != nil || len(candidates) >= nativeLinkMaxCandidates {
			break
		}
		ext := linkMediaExtension(reference)
		if _, ok := nativeLinkMediaExtensions[ext]; !ok && ext != "" {
			continue
		}
		media, err := fetchLinkProbe(ctx, client, reference, probe.FinalURL, nativeLinkProbeBytes)
		if err != nil {
			continue
		}
		candidate, ok := linkCandidateFromProbe(ctx, client, media, probe.FinalURL, title)
		if !ok {
			continue
		}
		candidates = append(candidates, candidate)
	}
	if depth < nativeLinkMaxEmbedDepth && len(page.embeds) > 0 {
		embedCandidates := make([]nativeLinkCandidate, 0, 2)
		for _, embed := range page.embeds {
			if search.remainingEmbeds == 0 || ctx.Err() != nil || len(embedCandidates) >= 2 {
				break
			}
			target := linkResolveReference(base, embed)
			if !search.visit(target) {
				continue
			}
			search.remainingEmbeds--
			found := search.resolveEmbed(ctx, target, probe.FinalURL, title, depth+1, len(candidates) == 0)
			embedCandidates = append(embedCandidates, found...)
		}
		candidates = append(embedCandidates, candidates...)
	}
	if len(candidates) > 0 {
		clear(seen)
		unique := candidates[:0]
		for _, candidate := range candidates {
			if seen[candidate.URL] {
				continue
			}
			seen[candidate.URL] = true
			unique = append(unique, candidate)
			if len(unique) >= nativeLinkMaxCandidates {
				break
			}
		}
		return unique, nil
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if depth == 0 {
		if fallback, err := resolveMaccmsAPI(ctx, client, probe.FinalURL, title); err == nil && len(fallback) > 0 {
			return fallback, nil
		}
	}
	return nil, errors.New("页面里没有找到可下载的视频地址")
}

func (search *nativeLinkPageSearch) resolveEmbed(ctx context.Context, address, referer, title string, depth int, allowGeneric bool) []nativeLinkCandidate {
	client := search.client
	if candidates, handled, err := resolveLinkSite(ctx, client, address); handled {
		if err == nil {
			return candidates
		}
		return nil
	}
	if candidates, handled, err := resolveLinkPlatform(ctx, client, address); handled {
		if err == nil {
			return candidates
		}
		return nil
	}
	if !allowGeneric {
		return nil
	}
	ctx, cancel := context.WithTimeout(ctx, nativeLinkEmbedTimeout)
	defer cancel()
	embedded, err := fetchLinkProbe(ctx, client, address, referer, nativeLinkProbeBytes)
	if err != nil || !search.visitRedirect(embedded) {
		return nil
	}
	kind := linkBodyKind(embedded)
	if kind == "html" {
		if linkChallengePage(embedded.Body) {
			return nil
		}
		found, _ := search.resolvePage(ctx, embedded, title, depth)
		return found
	}
	if kind != "hls" && !strings.HasPrefix(embedded.ContentType, "video/") &&
		!strings.HasPrefix(embedded.ContentType, "audio/") && nativeLinkContentTypeExtensions[embedded.ContentType] == "" &&
		nativeLinkMediaExtensions[linkMediaExtension(embedded.FinalURL)] == "" {
		return nil
	}
	if candidate, ok := linkCandidateFromProbe(ctx, client, embedded, referer, title); ok {
		return []nativeLinkCandidate{candidate}
	}
	return nil
}

func linkCandidateFromProbe(ctx context.Context, client *http.Client, probe *nativeLinkProbe, page, title string) (nativeLinkCandidate, bool) {
	kind := linkBodyKind(probe)
	if kind != "file" && kind != "hls" {
		return nativeLinkCandidate{}, false
	}
	ext := nativeLinkMediaExtensions[linkMediaExtension(probe.FinalURL)]
	if ext == "" {
		ext = nativeLinkContentTypeExtensions[probe.ContentType]
	}
	if ext == "" {
		if kind == "hls" {
			ext = "m3u8"
		} else {
			ext = "mp4"
		}
	}
	if kind == "hls" {
		ext = "m3u8"
	}
	candidate := nativeLinkCandidate{
		URL:       probe.FinalURL,
		Kind:      kind,
		Title:     strings.TrimSpace(title),
		Ext:       ext,
		Size:      probe.Total,
		Page:      page,
		Referer:   page,
		UserAgent: nativeLinkUserAgent,
		FileName:  linkFileName(probe.FinalURL, probe.Disposition, title, ext),
	}
	if candidate.Title == "" {
		candidate.Title = strings.TrimSuffix(candidate.FileName, path.Ext(candidate.FileName))
	}
	if kind == "hls" {
		candidate.Live = linkPlaylistIsLive(ctx, client, candidate)
	}
	return candidate, true
}

func linkPlaylistIsLive(ctx context.Context, client *http.Client, candidate nativeLinkCandidate) bool {
	probe, err := fetchLinkProbe(ctx, client, candidate.URL, candidate.Referer, nativeLinkPlaylistLimit)
	if err != nil {
		return false
	}
	body := string(probe.Body)
	if strings.Contains(body, "#EXT-X-STREAM-INF") {
		return false
	}
	return !strings.Contains(body, "#EXT-X-ENDLIST")
}

func nativeLinkDramaID(address string) string {
	hash := sha256.Sum256([]byte(address))
	return nativeLinkSourceID + ":" + hex.EncodeToString(hash[:16])
}

func nativeLinkDrama(drama LibraryDrama) bool {
	return drama.Source == nativeLinkSourceID ||
		strings.HasPrefix(drama.ID, nativeLinkSourceID+":")
}

func (manager *nativeDownloads) enqueueLink(ctx context.Context, link nativeLinkMedia) (int, error) {
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	if !IsProviderHTTPMediaURL(link.URL) {
		return 0, errors.New("下载地址无效")
	}
	title := strings.TrimSpace(link.Title)
	if title == "" {
		title = "链接下载"
	}
	fileName := strings.TrimSpace(link.FileName)
	if fileName == "" {
		fileName = linkFileName(link.URL, "", title, "")
	}
	dramaID := nativeLinkDramaID(link.URL)
	id := nativeDownloadID(dramaID, 1)
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.moving {
		return 0, errors.New("下载目录正在迁移或队列已关闭，请稍后重试")
	}
	if manager.loadErr != nil {
		return 0, manager.loadErr
	}
	stored := link
	stored.Title, stored.FileName = title, fileName
	if existing := manager.jobs[id]; existing != nil {
		if existing.State == "completed" {
			return 0, errors.New("这个链接已经下载完成")
		}
		previous := *existing
		existing.Link = &stored
		existing.State, existing.Error, existing.Archived = manager.resumeState(*existing), "", false
		existing.RetryCount, existing.RetryAt = 0, 0
		if err := manager.saveLocked(); err != nil {
			*manager.jobs[id] = previous
			return 0, err
		}
		manager.scheduleLocked()
		return 1, nil
	}
	if manager.pendingCountLocked() >= nativeDownloadMaxPending {
		return 0, errors.New("下载队列已满，请先等待完成或清理未完成任务")
	}
	job := &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{
		ID: id, Index: 1, State: "queued", Created: time.Now().UnixMilli(),
		Drama:   LibraryDrama{ID: dramaID, Source: nativeLinkSourceID, SourceID: dramaID, Title: title, Episodes: 1},
		Chapter: Chapter{ID: dramaID + ":1", Source: nativeLinkSourceID, Title: fileName},
		Link:    &stored,
	}}
	if manager.bySource {
		job.Folder = nativeLinkSourceID + "/" + id
	}
	manager.jobs[id] = job
	if err := manager.saveLocked(); err != nil {
		delete(manager.jobs, id)
		return 0, err
	}
	manager.scheduleLocked()
	return 1, nil
}

func (engine *nativeEngine) nativeLinkDownload(ctx context.Context, input nativeInput) (any, error) {
	switch input.Command {
	case "probe":
		candidates, err := resolveLinkCandidates(ctx, engine.linkClient(), input.URL)
		if err != nil {
			return nil, err
		}
		return map[string]any{"candidates": candidates}, nil
	case "start":
		link := nativeLinkMedia{
			URL:      strings.TrimSpace(input.URL),
			Referer:  strings.TrimSpace(input.Referer),
			Title:    strings.TrimSpace(input.Title),
			FileName: strings.TrimSpace(input.FileName),
			Kind:     strings.TrimSpace(input.Kind),
		}
		added, err := engine.downloads.enqueueLink(ctx, link)
		if err != nil {
			return nil, err
		}
		return map[string]int{"added": added}, nil
	case "play":
		link := nativeLinkMedia{
			URL:      strings.TrimSpace(input.URL),
			Referer:  strings.TrimSpace(input.Referer),
			Title:    strings.TrimSpace(input.Title),
			FileName: strings.TrimSpace(input.FileName),
			Kind:     strings.TrimSpace(input.Kind),
		}
		if !IsProviderHTTPMediaURL(link.URL) {
			return nil, errors.New("链接不是有效的媒体地址")
		}
		choice := nativePlaybackChoices(link.media(), 0)
		choice.source = nativeLinkSourceID
		choice.pinned = true
		return engine.nativeOpenPlayback(ctx, choice)
	default:
		return nil, errors.New("不支持的链接下载操作")
	}
}
