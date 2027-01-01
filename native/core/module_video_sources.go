package core

import (
	"encoding/json"
	"errors"
	"net/url"
	"path"
	"regexp"
	"slices"
	"strings"

	"golang.org/x/net/html"
)

const (
	moduleVideoCandidateLimit = 32
	moduleVideoJSONDepth      = 16
)

var modulePlayerAssignment = regexp.MustCompile(`(?:^|[;\r\n])\s*(?:(?:var|let|const)\s+)?(?:window\.)?(?:player_aaaa|mac_player|player_data)\s*=\s*\{`)

type moduleVideoSources struct {
	URLs   []string `json:"urls"`
	Embeds []string `json:"embeds"`
}

func extractModuleVideoSources(text, pageURL string) (moduleVideoSources, error) {
	if len(text) > moduleHTMLBytes {
		return moduleVideoSources{}, errors.New("播放响应内容过大")
	}
	page, err := url.Parse(strings.TrimSpace(pageURL))
	if err != nil || !moduleVideoHTTPAddress(page) {
		return moduleVideoSources{}, errors.New("播放响应地址无效")
	}
	sources := moduleVideoSources{URLs: []string{}, Embeds: []string{}}
	text = strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(text), "\ufeff"))
	if strings.HasPrefix(text, "{") || strings.HasPrefix(text, "[") {
		sources.addJSON(text, page)
		return sources, nil
	}
	document, err := html.Parse(strings.NewReader(text))
	if err != nil {
		return moduleVideoSources{}, errors.New("播放网页无法解析")
	}
	nodes := ProviderHTMLNodes(document, func(node *html.Node) bool { return node.Type == html.ElementNode })
	base := page
	for _, node := range nodes {
		if node.Data != "base" {
			continue
		}
		href := ProviderHTMLAttr(node, "href")
		if href == "" {
			continue
		}
		if address := moduleVideoReference(page, href); address != nil {
			base = address
		}
		break
	}
	for _, node := range nodes {
		switch node.Data {
		case "video", "video-js":
			sources.addHTMLVideo(node, base)
			sources.addJSON(ProviderHTMLAttr(node, "data-setup"), base)
		case "source":
			if node.Parent != nil && (node.Parent.Data == "video" || node.Parent.Data == "video-js") {
				sources.addHTMLVideo(node, base)
			}
		case "iframe", "embed":
			for _, key := range []string{"data-src", "data-lazy-src", "src"} {
				if sources.addEmbed(base, ProviderHTMLAttr(node, key)) {
					break
				}
			}
		case "meta":
			property := strings.ToLower(ProviderHTMLAttr(node, "property"))
			switch property {
			case "og:video", "og:video:url", "og:video:secure_url":
				sources.addURL(base, ProviderHTMLAttr(node, "content"), false)
			}
		case "script":
			if node.FirstChild != nil && node.FirstChild.Type == html.TextNode {
				sources.addScript(node.FirstChild.Data, ProviderHTMLAttr(node, "type"), base)
			}
		}
	}
	return sources, nil
}

func moduleVideoHTTPAddress(address *url.URL) bool {
	return (address.Scheme == "https" || address.Scheme == "http") &&
		address.Hostname() != "" && address.User == nil
}

func moduleVideoReference(base *url.URL, raw string) *url.URL {
	ref := strings.TrimSpace(raw)
	if ref == "" || strings.HasPrefix(ref, "#") {
		return nil
	}
	address, err := base.Parse(ref)
	if err != nil || !moduleVideoHTTPAddress(address) {
		return nil
	}
	return address
}

func pushModuleVideoCandidate(items *[]string, address string) {
	if len(*items) < moduleVideoCandidateLimit && !slices.Contains(*items, address) {
		*items = append(*items, address)
	}
}

func (sources *moduleVideoSources) addURL(base *url.URL, raw string, declaredVideo bool) {
	if len(sources.URLs) >= moduleVideoCandidateLimit {
		return
	}
	address := moduleVideoReference(base, raw)
	if address == nil {
		return
	}
	switch strings.ToLower(path.Ext(address.Path)) {
	case ".m3u8", ".mp4", ".m4v", ".webm", ".mov", ".flv", ".mkv":
		pushModuleVideoCandidate(&sources.URLs, address.String())
	case "":
		if declaredVideo {
			pushModuleVideoCandidate(&sources.URLs, address.String())
		}
	}
}

func (sources *moduleVideoSources) addEmbed(base *url.URL, raw string) bool {
	address := moduleVideoReference(base, raw)
	if address == nil {
		return false
	}
	pushModuleVideoCandidate(&sources.Embeds, address.String())
	return true
}

func moduleVideoMIME(raw string) bool {
	mediaType, _, _ := strings.Cut(strings.ToLower(raw), ";")
	mediaType = strings.TrimSpace(mediaType)
	return strings.HasPrefix(mediaType, "video/") || nativeLinkContentTypeExtensions[mediaType] == "m3u8"
}

func (sources *moduleVideoSources) addHTMLVideo(node *html.Node, base *url.URL) {
	declaredVideo := moduleVideoMIME(ProviderHTMLAttr(node, "type"))
	for _, key := range []string{"src", "data-src", "data-video-src", "data-hls", "data-m3u8", "data-mp4"} {
		hinted := key == "data-hls" || key == "data-m3u8" || key == "data-mp4"
		sources.addURL(base, ProviderHTMLAttr(node, key), declaredVideo || hinted)
	}
}

func (sources *moduleVideoSources) addJSON(text string, base *url.URL) {
	if strings.TrimSpace(text) == "" {
		return
	}
	var value any
	if json.Unmarshal([]byte(text), &value) == nil {
		sources.collectJSON(base, value, 0)
	}
}

func (sources *moduleVideoSources) collectJSON(base *url.URL, value any, depth int) {
	if depth >= moduleVideoJSONDepth {
		return
	}
	switch entry := value.(type) {
	case map[string]any:
		mime, _ := entry["type"].(string)
		if mime == "" {
			mime, _ = entry["mimeType"].(string)
		}
		for _, key := range []string{"url", "src", "file", "contentUrl", "playUrl", "videoUrl", "hls", "m3u8", "mp4"} {
			if raw, ok := entry[key].(string); ok {
				hinted := key == "hls" || key == "m3u8" || key == "mp4"
				sources.addURL(base, raw, hinted || moduleVideoMIME(mime))
			}
		}
		if raw, ok := entry["embedUrl"].(string); ok {
			sources.addEmbed(base, raw)
		}
		for _, key := range []string{"data", "result", "video", "media", "sources", "variants", "playlist", "@graph"} {
			sources.collectJSON(base, entry[key], depth+1)
		}
	case []any:
		for _, item := range entry {
			sources.collectJSON(base, item, depth+1)
		}
	case string:
		sources.addURL(base, entry, false)
	}
}

func (sources *moduleVideoSources) addScript(text, scriptType string, base *url.URL) {
	scriptType, _, _ = strings.Cut(strings.ToLower(scriptType), ";")
	switch strings.TrimSpace(scriptType) {
	case "application/json", "application/ld+json":
		sources.addJSON(text, base)
	case "", "text/javascript", "application/javascript":
		for _, match := range modulePlayerAssignment.FindAllStringIndex(text, moduleVideoCandidateLimit) {
			var config struct {
				URL     string          `json:"url"`
				Encrypt json.RawMessage `json:"encrypt"`
			}
			if json.NewDecoder(strings.NewReader(text[match[1]-1:])).Decode(&config) != nil {
				continue
			}
			switch string(config.Encrypt) {
			case "", "0", `"0"`:
				sources.addURL(base, config.URL, false)
			}
		}
	}
}
